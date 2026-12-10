/// 富文本 composer 编辑器 —— 自研 WYSIWYG 内核(fluxdo_render/editor)的
/// 主 app 宿主。实现 MarkdownEditor 的接口面,宿主页面(reply_sheet /
/// create_topic_page)按 feature flag 二选一渲染,其余逻辑零改动。
///
/// **controller 镜像策略**:SemanticEditorSession 是唯一文档事实来源 ——
/// 编辑文档每次变更 debounce 序列化回写 controller.text,宿主的草稿保存
/// (监听 controller)/提交(controller.text → raw)/字数校验全部照旧。
/// 初始文本(草稿恢复)经 cook 链路导入;导入失败回调 onFallbackToPlain
/// 让宿主切回纯文本编辑器。
library;

import 'dart:async';
import 'dart:math' show max, min;

import 'package:app_icons/app_icons.dart';
import 'package:chat_bottom_container/chat_bottom_container.dart';
import 'package:common_ui/common_ui.dart'
    show
        SwipeDismissiblePopupMenuButton,
        UiEmphasisContext,
        UiShapesContext,
        showInteractionDialog;
import 'package:flutter/foundation.dart'
    show ValueListenable, debugPrint, kDebugMode, listEquals, visibleForTesting;
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/scheduler.dart' show SchedulerBinding, SchedulerPhase;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart'
    show Consumer, ProviderScope, ProviderSubscription;
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show
        BlockNode,
        CalloutKind,
        CodeBlockNode,
        EmojiRun,
        ImageRun,
        InlineNode,
        LinkRun,
        LocalDateRun,
        NodeFactory,
        PollNode,
        TableCellData,
        TableNode,
        VideoNode;
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../constants.dart';
import '../../../l10n/s.dart';
import '../../../providers/core_providers.dart';
import '../../../providers/preferences_provider.dart';
import '../../../services/discourse/discourse_service.dart';
import '../../../services/discourse_cook_service.dart';
import '../../../services/emoji_handler.dart';
import '../../../services/preloaded_data_service.dart';
import '../../../services/toast_service.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/fluxdo_render_callbacks.dart';
import '../../../utils/link_launcher.dart';
import '../../../utils/platform_utils.dart';
import '../../../utils/time_utils.dart';
import '../../../utils/url_helper.dart';
import '../../common/fading_edge_scroll_view.dart';
import '../../content/discourse_html_content/image_utils.dart';
import '../../crypto/crypto_encrypt_sheet.dart';
import '../../keyboard_shortcut_handler.dart';
import '../../media_player/live_photo.dart';
import '../../mention/mention_autocomplete.dart' show MentionDataSource;
import '../ai_content_block.dart';
import '../composer_anchored_panel.dart';
import '../composer_block_hover.dart';
import '../composer_chrome.dart';
import '../composer_desktop_layout.dart';
import '../composer_desktop_workbench.dart';
import '../composer_image_properties.dart';
import '../composer_object_controller.dart';
import '../composer_object_pointer_region.dart';
import '../composer_object_surface.dart';
import '../composer_object_toolbar.dart';
import '../composer_panel_height.dart';
import '../composer_quick_panel.dart';
import '../composer_shortcuts.dart' show composerShortcutHint;
import '../composer_switch_fade.dart';
import '../composer_table_panel.dart';
import '../composer_tool_style.dart';
import '../composer_tools_anchor.dart';
import '../composer_tools_panel.dart';
import '../composer_view_mode_switcher.dart';
import '../composer_workbench.dart';
import '../content_actions_button.dart';
import '../content_actions_providers.dart';
import '../cursor_swipe_control.dart';
import '../emoji_popover.dart';
import '../emoji_sticker_panel.dart';
import '../link_insert_dialog.dart';
import '../media_upload_helper.dart' show PreparedMediaUpload;
import '../poll_builder_dialog.dart';
import '../template_insert_dialog.dart';
import '../uploads/task_controller.dart';
import '../uploads/upload_task_panel.dart';
import 'block_completion_rules.dart';
import 'callout_edit_dialog.dart';
import 'composer_autocomplete_coordinator.dart';
import 'composer_context_toolbar_coordinator.dart';
import 'composer_hashtag_autocomplete.dart' show HashtagDataSource;
import 'composer_media_upload_coordinator.dart';
import 'composer_onebox_controller.dart';
import 'composer_paste_pipeline.dart';
import 'composer_raw_mirror.dart';
import 'composer_selection_format_bar.dart';
import 'insertion_bookmark.dart';
import 'local_date_edit_dialog.dart';
import 'rich_editor_tools.dart';
import 'semantic_composer_codec.dart';
import 'semantic_recovery_store.dart';

export 'composer_autocomplete_coordinator.dart'
    show
        ComposerOverlayLayout,
        SlashTriggerMatch,
        computeComposerOverlayLayout,
        matchSlashTrigger;
export 'composer_media_upload_coordinator.dart'
    show buildAttachmentSemanticFragment;
export 'composer_paste_pipeline.dart'
    show
        buildExplicitLinkSemanticFragment,
        tryPasteMultilineIntoEmptyListItem,
        tryRichPasteUrlOverSelection;

/// 链接工具栏浮层的纯函数布局结果。
typedef LinkToolbarLayout = ({
  double left,
  double right,
  double top,
  double alignX,
});

/// 计算链接工具栏定位：扣减底部软键盘与系统安全区，避免被键盘遮挡或在窄窗中越界。
LinkToolbarLayout computeLinkToolbarLayout({
  required Size screenSize,
  required EdgeInsets viewPadding,
  required EdgeInsets viewInsets,
  required Rect rangeGlobal,
  double barHeight = 40.0,
  double horizontalMargin = 12.0,
  double topSafeInset = kToolbarHeight,
}) {
  final effectiveMargin = min(horizontalMargin, screenSize.width / 2);
  final minTop = max(8.0, viewPadding.top + 8.0);
  final bottomInset = max(viewInsets.bottom, viewPadding.bottom);
  final maxTop = max(
    minTop,
    screenSize.height - bottomInset - barHeight - 8.0,
  );
  final preferAbove = rangeGlobal.top - barHeight - 6.0;
  final preferBelow = rangeGlobal.bottom + 6.0;
  final rawTop = preferAbove < max(topSafeInset, minTop)
      ? preferBelow
      : preferAbove;
  final top = rawTop.clamp(minTop, maxTop);

  final availW = screenSize.width - effectiveMargin * 2;
  final maxAnchorX = max(effectiveMargin, screenSize.width - effectiveMargin);
  final anchorX = rangeGlobal.center.dx.clamp(effectiveMargin, maxAnchorX);
  final alignX = availW <= 0
      ? 0.0
      : (((anchorX - effectiveMargin) / availW) * 2 - 1).clamp(-1.0, 1.0);
  return (
    left: effectiveMargin,
    right: effectiveMargin,
    top: top,
    alignX: alignX,
  );
}

final _visitableControlRe = RegExp(r'[\x00-\x20\x7F]');
final _visitableMailtoRe = RegExp(
  r'^mailto:[^\s@]+@[^\s@]+\.[^\s@]+$',
  caseSensitive: false,
);

/// 判断链接地址是否允许通过「访问链接」按钮打开（仅放行站内相对路径、`http`/`https`、`mailto:`）。
bool isVisitableLinkUrl(String href) {
  final trimmed = href.trim();
  if (trimmed.isEmpty || _visitableControlRe.hasMatch(trimmed)) return false;
  if (trimmed.startsWith('/') && !trimmed.startsWith('//')) return true;
  if (_visitableMailtoRe.hasMatch(trimmed)) return true;
  final uri = Uri.tryParse(trimmed);
  if (uri == null) return false;
  final scheme = uri.scheme.toLowerCase();
  return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
}

/// 孤岛渲染工厂:复用 generic callbacks 的全部 builder(emoji 缓存池/
/// 图片管线/代码高亮…),编辑器里的岛与阅读端视觉一致。
NodeFactory buildComposerNodeFactory(
  BuildContext context, {
  Widget? Function(BuildContext, BlockNode)? uploadBuilder,
}) {
  final callbacks = FluxdoRenderCallbacks.generic(
    heroTagNamespace: 'rich_composer',
  );
  return _UploadNodeFactory(
    uploadBuilder: uploadBuilder,
    emojiImageBuilder: callbacks.emojiImageBuilder,
    imageContentBuilder: callbacks.imageContentBuilder,
    codeBlockHighlighter: callbacks.codeBlockHighlighter,
    quoteAvatarBuilder: callbacks.quoteAvatarBuilder,
    oneboxBuilder: callbacks.oneboxBuilder,
    imageGridBuilder: callbacks.imageGridBuilder,
    localDateBuilder: callbacks.localDateBuilder,
    mathBlockBuilder: callbacks.mathBlockBuilder,
    mathInlineBuilder: callbacks.mathInlineBuilder,
    svgBuilder: callbacks.svgBuilder,
    videoBuilder: (context, node) =>
        node.livePhoto ? callbacks.videoBuilder(context, node) : null,
    // poll 岛:generic 场景是静态预览卡(从 rawHtml 解选项/属性),
    // 编辑器里插入投票后所见即所发,而非「接入主项目」fallback 占位
    pollBuilder: callbacks.pollBuilder,
  );
}

/// 占位只使用空节点和内存 ID，不携带本地路径或可序列化的标记。
class _UploadNodeFactory extends NodeFactory {
  _UploadNodeFactory({
    this.uploadBuilder,
    super.emojiImageBuilder,
    super.imageContentBuilder,
    super.codeBlockHighlighter,
    super.quoteAvatarBuilder,
    super.oneboxBuilder,
    super.imageGridBuilder,
    super.localDateBuilder,
    super.mathBlockBuilder,
    super.mathInlineBuilder,
    super.svgBuilder,
    super.videoBuilder,
    super.pollBuilder,
  });
  final Widget? Function(BuildContext, BlockNode)? uploadBuilder;
  @override
  Widget build(
    BuildContext context,
    BlockNode node, {
    bool trimTop = false,
    bool trimBottom = false,
  }) =>
      uploadBuilder?.call(context, node) ??
      super.build(context, node, trimTop: trimTop, trimBottom: trimBottom);
}

class RichComposerEditor extends StatefulWidget {
  const RichComposerEditor({
    super.key,
    required this.controller,
    this.focusNode,
    this.autofocus = true,
    this.hintText = '',
    this.header,
    this.metaBar,
    this.toolbarBanner,
    this.bodyOverlay,
    this.emojiPanelHeight = 280.0,
    this.onEmojiPanelChanged,
    this.mentionDataSource,
    this.hashtagDataSource,
    this.onFallbackToPlain,
    this.onSwitchToSource,
    this.initialScrollFraction,
    this.initialHeldKeyboardHeight,
    this.onReady,
    this.semanticCodec,
    this.oneboxController,
    this.categoryId,
    this.topicId,
  });

  /// 可注入编解码边界；生产默认使用 Discourse 的严格 cook 门禁。
  final SemanticComposerCodec? semanticCodec;

  /// 可注入 Onebox 控制器；生产默认按站点配置 `max_oneboxes_per_post` 自动创建。
  final ComposerOneboxController? oneboxController;

  /// 当前帖子所属分类 ID（透传给 Onebox 预览接口用于权限校验）。
  final int? categoryId;

  /// 当前帖子所属话题 ID（透传给 Onebox 预览接口）。
  final int? topicId;

  /// 对外 Markdown 镜像（宿主草稿/提交读它，不拥有文档）。
  final TextEditingController controller;

  final FocusNode? focusNode;

  /// 是否在挂载后立即聚焦正文。创建页可关闭，等待用户选择输入位置。
  final bool autofocus;
  final String hintText;

  /// 滚动头部(标题/标签等元数据区):放进编辑区滚动容器顶部,与正文
  /// 一起滚 —— 手机上写正文时头部自然滚出屏,编辑区满格(零跳变:
  /// 头部高度恒定,离场回场全由滚动驱动)。null 时无头部。
  final Widget? header;

  /// 底部属性条(编辑区与工具栏之间,如 ComposerMetaBar):
  /// 分类/标签/字数等元数据常驻可见可改,不随滚动离场。null 时无。
  final Widget? metaBar;

  /// 工具岛顶部一体化内嵌横幅（如草稿恢复提示行）。仅移动端工具岛使用，null 时无。
  final Widget? toolbarBanner;

  /// 悬浮在正文输入区右下角的覆盖层(如字数不足提示)。
  ///
  /// 只盖住可滚动的正文区,不会遮挡 [metaBar] 与底部工具栏;
  /// 键盘弹出导致正文区缩小时会跟着上移。
  final Widget? bodyOverlay;
  final double emojiPanelHeight;
  final ValueChanged<bool>? onEmojiPanelChanged;
  final MentionDataSource? mentionDataSource;

  /// `#` 分类 / 标签自动补全数据源（未传入时默认请求 `DiscourseService().searchHashtags`）。
  final HashtagDataSource? hashtagDataSource;

  /// 初始导入失败(cook 不可用/草稿含不可解析内容)时回调 —— 宿主应
  /// 切回纯文本 MarkdownEditor。
  final VoidCallback? onFallbackToPlain;

  /// 用户主动点"源码模式"按钮。调用前编辑器已 flushToController
  /// (controller.text 即最新 markdown),宿主直接换 MarkdownEditor
  /// 即可,内容无缝衔接。null 时不显示切换按钮。
  final VoidCallback? onSwitchToSource;

  /// 双模切换进入时恢复的初始滚动进度（0.0~1.0）。
  final double? initialScrollFraction;

  /// 移动端双模切换期间临时锁定的键盘占位高度，防止工具岛下坠抖动。
  final double? initialHeldKeyboardHeight;

  /// 正文文档就绪且完成首帧排版后的回调（用于切换快照揭幕与安全回焦）。
  final VoidCallback? onReady;

  @override
  State<RichComposerEditor> createState() => RichComposerEditorState();
}

class RichComposerEditorState extends State<RichComposerEditor> {
  /// 仅用于测试导出失败；生产环境保持 null。
  @visibleForTesting
  static void Function()? debugBeforeExport;

  /// 紧急恢复记录独立于 raw 草稿，归属在打开编辑器时固定。
  static const recoveryStorageKey = SemanticRecoveryStore.storageKey;
  final _recoveryStore = SemanticRecoveryStore();
  SemanticRecoveryScope? _recoveryScope;
  ProviderSubscription<dynamic>? _recoveryUserSub;
  String? _recoveryId;
  List<SemanticRecoveryRecord> _recoveries = [];
  bool _recoveryBusy = false;
  bool _recoveryFailed = false;

  SemanticRecoveryScope? _currentRecoveryScope() {
    final user = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(currentUserProvider).value;
    if (user == null || user.id <= 0) return null;
    return SemanticRecoveryScope(
      site: '${AppConstants.baseUrl}${PreloadedDataService().baseUri}',
      userId: user.id,
    );
  }

  bool _sameRecoveryScope(SemanticRecoveryScope scope) {
    final current = _currentRecoveryScope();
    return current != null &&
        current.site == scope.site &&
        current.userId == scope.userId;
  }

  Future<void> _readRecoveries() async {
    final scope = _recoveryScope;
    if (scope == null) return;
    try {
      final records = await _recoveryStore.read(scope);
      if (mounted && _sameRecoveryScope(scope)) {
        setState(() => _recoveries = records);
      }
    } catch (error) {
      debugPrint('[RichComposer] 恢复记录读取失败：$error');
    }
  }

  void _backupFailedExport() {
    final session = _session;
    final scope = _recoveryScope;
    if (session == null || scope == null) return;
    try {
      final record = SemanticRecoveryRecord(
        id: _recoveryId ??= DateTime.now().microsecondsSinceEpoch.toString(),
        scope: scope,
        savedAt: DateTime.now(),
        lastRaw: widget.controller.text,
        tree: session.exportTree(),
        description: '',
      );
      unawaited(
        _recoveryStore.save(record).catchError((Object error) {
          debugPrint('[RichComposer] 紧急恢复记录保存失败：$error');
        }),
      );
    } catch (error) {
      debugPrint('[RichComposer] 语义树快照失败：$error');
    }
  }

  Future<void> _applyRecovery(
    SemanticRecoveryRecord record, {
    required bool restore,
  }) async {
    if (_recoveryBusy || !_sameRecoveryScope(record.scope)) return;
    setState(() {
      _recoveryBusy = true;
      _recoveryFailed = false;
    });
    SemanticEditorSession? pending;
    try {
      if (restore) {
        // lastRaw 相同也不能证明是同一篇文章，始终要求用户确认替换。
        final confirmed = await showInteractionDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text(S.current.createTopic_restoreDraft),
            content: Text(
              '${S.current.createTopic_restoreDraftContent}\n${record.preview}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(S.current.common_cancel),
              ),
              TextButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(S.current.common_confirm),
              ),
            ],
          ),
        );
        if (confirmed != true ||
            !mounted ||
            !_sameRecoveryScope(record.scope) ||
            _documentReplaced ||
            !_rawMirror.isCurrent ||
            hasPendingUploads) {
          return;
        }
        // 先验证导出及投影，失败保留原文和备份；不将旧 raw 当作恢复文本。
        final raw = _semanticCodec.export(record.tree);
        final next = pending = SemanticEditorSession(record.tree);
        final exported = _semanticCodec.export(next.exportTree());
        _installSession(next, rawText: raw, exported: exported);
        pending = null;
        if (widget.controller.text != raw || !_rawMirror.isCurrent) return;
      }
      await _recoveryStore.remove(record.scope, record.id);
      if (mounted) {
        setState(() => _recoveries.removeWhere((r) => r.id == record.id));
      }
    } catch (error) {
      pending?.dispose();
      if (mounted) setState(() => _recoveryFailed = true);
      debugPrint('[RichComposer] 恢复操作失败，保留快照：$error');
    } finally {
      if (mounted) setState(() => _recoveryBusy = false);
    }
  }

  Widget _recoveryBanner() => Consumer(
    builder: (context, ref, _) {
      ref.watch(currentUserProvider);
      if (_recoveries.isEmpty || !_sameRecoveryScope(_recoveries.first.scope)) {
        return const SizedBox.shrink();
      }
      final record = _recoveries.first;
      return MaterialBanner(
        content: Text(
          '${S.current.createTopic_restoreDraft} · ${TimeUtils.formatDetailTime(record.savedAt)}\n${record.preview}${_recoveryFailed ? '\n${S.current.common_failed}' : ''}',
        ),
        actions: [
          if (_recoveryFailed)
            TextButton(
              onPressed: _recoveryBusy
                  ? null
                  : () async {
                      await Clipboard.setData(
                        ClipboardData(text: record.tree.textContent),
                      );
                      if (!mounted) return;
                      ToastService.showSuccess(
                        S.current.common_copiedToClipboard,
                      );
                    },
              child: Text(context.l10n.editor_copyPlainText),
            ),
          TextButton(
            onPressed: _recoveryBusy
                ? null
                : () => _applyRecovery(record, restore: false),
            child: Text(S.current.common_discard),
          ),
          TextButton(
            onPressed: _recoveryBusy
                ? null
                : () => _applyRecovery(record, restore: true),
            child: Text(S.current.common_restore),
          ),
        ],
      );
    },
  );

  SemanticEditorSession? _session;
  EditorState? get _editor => _session?.editor;
  late final SemanticComposerCodec _semanticCodec =
      widget.semanticCodec ?? SemanticComposerCodec();
  static int _readMaxOneboxesPerPost() {
    final raw =
        PreloadedDataService().siteSettingsSync?['max_oneboxes_per_post'];
    if (raw is int && raw >= 0) return raw;
    if (raw is String) {
      final parsed = int.tryParse(raw.trim());
      if (parsed != null && parsed >= 0) return parsed;
    }
    return 20;
  }

  late final ComposerOneboxController _oneboxController =
      widget.oneboxController ??
      ComposerOneboxController(
        maxOneboxesPerPost: _readMaxOneboxesPerPost(),
        categoryId: widget.categoryId,
        topicId: widget.topicId,
      );
  late final bool _ownsOneboxController = widget.oneboxController == null;
  bool _pendingAutoOneboxMutation = false;
  bool _loadingLinkPreview = false;

  void _scheduleOneboxScan() {
    final session = _session;
    final editor = _editor;
    if (_disposing ||
        _importing ||
        _documentReplaced ||
        session == null ||
        editor == null ||
        editor.hasComposing) {
      return;
    }
    final epoch = _sessionEpoch;
    _oneboxController.scheduleScan(
      session: session,
      editor: editor,
      sessionEpoch: epoch,
      isSessionLive: () => _isSessionLive(epoch, editor),
      onAutoMutated: () {
        _pendingAutoOneboxMutation = true;
        scheduleMicrotask(() => _pendingAutoOneboxMutation = false);
      },
    );
  }
  bool _importing = true;
  bool _needsInitialEmptyPrefsSync = false;
  bool _didNotifyReady = false;
  int _sessionEpoch = 0;
  bool _exportFailed = false;
  bool _disposing = false;
  int _replaceDocumentGeneration = 0;

  /// 当前富文本镜像是否处于不可安全被远端草稿覆写的阻塞态。
  bool get isMirrorSyncBlocked =>
      _importing || _documentReplaced || !_rawMirror.isCurrent || _exportFailed;

  bool _isSessionLive(int epoch, EditorState editor) =>
      mounted &&
      !_documentReplaced &&
      epoch == _sessionEpoch &&
      identical(editor, _editor);

  /// 统一安装新语义会话：推进 epoch、清理旧计时器与旧浮层并延后销毁旧会话。
  void _installSession(
    SemanticEditorSession next, {
    required String rawText,
    required String exported,
    bool clearImporting = false,
  }) {
    next.editor.enterInsertsSoftBreak = _enterSoftBreakPref;
    next.editor.mode = _liveRenderPref ? EditorMode.ir : EditorMode.wysiwyg;
    _sessionEpoch++;
    _exportFailed = false;
    _recoveryId = null;
    _pendingAutoOneboxMutation = false;
    _loadingLinkPreview = false;
    _oneboxController.resetForSession();
    _serializeDebounce?.cancel();
    _serializeDebounce = null;
    _serializeDeadline?.cancel();
    _serializeDeadline = null;
    _autocomplete.dismissAll();
    _dismissLinkToolbar();
    _dismissSelectionFormatBar();
    _dismissInlineAltEditor();
    _objectSelection.dismiss();
    _toolbarCoordinator.reset();
    _tableContext.value = null;
    _tableEditVersions.clear();
    final previous = _session;
    previous?.editor.removeListener(_onDocChanged);
    _rawMirror.dispose();
    widget.controller.value = TextEditingValue(
      text: rawText,
      selection: TextSelection.collapsed(offset: rawText.length),
    );
    _rawMirror = ComposerRawMirror(
      widget.controller,
      onExternalChange: _fallbackPreservingRaw,
    )..install(exported: exported, revision: next.editor.docRevision);
    next.editor.addListener(_onDocChanged);
    setState(() {
      _session = next;
      if (clearImporting) _importing = false;
      _chromeDocRevision = next.editor.docRevision;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      previous?.dispose();
      if (mounted && !_disposing) _scheduleOneboxScan();
    });
  }
  late final ComposerMediaUploadCoordinator _mediaUploads =
      ComposerMediaUploadCoordinator(
        context: () => context,
        editor: () => _editor,
        session: () => _session,
        semanticCodec: () => _semanticCodec,
        isDocumentReplaced: () => _documentReplaced,
        sessionEpoch: () => _sessionEpoch,
        isSessionLive: _isSessionLive,
        isMounted: () => mounted,
        onStateChanged: () {
          if (mounted) setState(() {});
        },
      );

  late final ComposerPastePipeline _pastePipeline = ComposerPastePipeline(
    semanticCodec: () => _semanticCodec,
    session: () => _session,
    editor: () => _editor,
    isDocumentReplaced: () => _documentReplaced,
    sessionEpoch: () => _sessionEpoch,
    isSessionLive: _isSessionLive,
    onPastedImage: _mediaUploads.uploadPastedImage,
  );

  late final ComposerAutocompleteCoordinator _autocomplete =
      ComposerAutocompleteCoordinator(
        editor: () => _editor,
        session: () => _session,
        contentActions: _contentActions,
        sessionEpoch: () => _sessionEpoch,
        isSessionLive: _isSessionLive,
        isMounted: () => mounted,
        resumeEditing: resumeEditing,
        mentionDataSource: () => widget.mentionDataSource,
        hashtagDataSource: () =>
            widget.hashtagDataSource ??
            (term) => DiscourseService().searchHashtags(term: term),
        blockCommands: () => _blockCommands,
        onInsertEmoji: _insertEmoji,
        onOpenEmojiPanelWithQuery: _openEmojiPanelWithQuery,
        onBeforePresentNonSlashPicker: (target) {
          _dismissObject();
          _contentActions.selectObject(target);
          return _objectSelection.beginContextMenu(target)?.ticket;
        },
        onAfterNonSlashPickerDismiss: (_, {required stillSelected}) {
          _objectSelection.dismiss(clearSelection: stillSelected);
        },
        onEndNonSlashPickerContextMenu: _objectSelection.endContextMenu,
      );

  bool get hasPendingUploads => _mediaUploads.hasPendingUploads;

  @visibleForTesting
  UploadTaskController get debugUploads => _mediaUploads.uploads;

  @visibleForTesting
  Object debugBeginImageUploadBatch() => _mediaUploads.beginImageUploadBatch();

  @visibleForTesting
  void debugEndImageUploadBatch(Object batchToken) =>
      _mediaUploads.endImageUploadBatch(batchToken);

  @visibleForTesting
  EditorSelection? debugQueueUpload(
    String path,
    String name, {
    bool image = false,
    String? gridId,
    PreparedMediaUpload? media,
    EditorSelection? insertionSelection,
    Object? imageBatchToken,
    required UploadExecutor execute,
  }) => _mediaUploads.queueUpload(
    path,
    name,
    image: image,
    gridId: gridId,
    media: media,
    insertionSelection: insertionSelection,
    imageBatchToken: imageBatchToken,
    execute: execute,
  );

  /// 外部拖放/平台上传入口，同样使用语义临时节点及任务控制器。
  void queueUpload(
    String path,
    String name, {
    bool image = false,
    String? gridId,
    required UploadExecutor execute,
  }) => _mediaUploads.queueUpload(
    path,
    name,
    image: image,
    gridId: gridId,
    execute: execute,
  );

  Timer? _serializeDebounce;
  Timer? _serializeDeadline;
  bool _documentReplaced = false;
  late ComposerRawMirror _rawMirror;

  void _fallbackPreservingRaw() {
    prepareForDocumentReplacement();
    // 外部 controller 通知可能发生在宿主 build 内，延后 UI 收尾。
    scheduleMicrotask(() {
      if (!mounted) return;
      setState(() => _importing = false);
      widget.onFallbackToPlain?.call();
    });
  }

  @override
  void didUpdateWidget(covariant RichComposerEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.focusNode, widget.focusNode)) {
      final oldNode = _editorFocus;
      final oldOwned = _ownsFocus;
      oldNode.removeListener(_onEditorFocusChanged);
      _editorFocus =
          widget.focusNode ?? FocusNode(debugLabel: 'RichComposer');
      _ownsFocus = widget.focusNode == null;
      _editorFocus.addListener(_onEditorFocusChanged);
      if (oldOwned) {
        // 父级 didUpdateWidget 早于子级解绑旧 FocusNode，延后到帧后释放。
        WidgetsBinding.instance.addPostFrameCallback((_) => oldNode.dispose());
      }
    }
    if (!identical(oldWidget.controller, widget.controller)) {
      _fallbackPreservingRaw();
    }
    if (oldWidget.categoryId != widget.categoryId ||
        oldWidget.topicId != widget.topicId) {
      _oneboxController.categoryId = widget.categoryId;
      _oneboxController.topicId = widget.topicId;
    }
  }

  bool _showEmojiPanel = false;

  /// 编辑器焦点(注入 FluxdoEditor;键盘⇄表情面板联动的锚)。
  late FocusNode _editorFocus =
      widget.focusNode ?? FocusNode(debugLabel: 'RichComposer');
  late bool _ownsFocus = widget.focusNode == null;

  /// 编辑区**祖先**焦点节点(ChatBottomPanelContainer.inputFocusNode
  /// 挂它):编辑器正文/表格 cell/代码块输入等任何子输入框聚焦时它都
  /// hasFocus —— 容器不会在"编辑器 → 表格 cell"焦点切换的间隙误判
  /// 离开输入区收键盘。canRequestFocus:false 不参与实际聚焦。
  final FocusNode _editorAreaFocus = FocusNode(
    debugLabel: 'RichComposerArea',
    canRequestFocus: false,
  );

  /// 编辑区滚动(header + 正文同一容器);宿主经 [scrollToTop] 把
  /// 滚出屏的头部(标题校验失败等场景)拉回可见。
  final ScrollController _scrollController = ScrollController();
  final _headerKey = GlobalKey();
  double? _heldSwitchKeyboardHeight;
  Timer? _switchKeyboardHoldTimer;

  /// 键盘/表情面板容器(MarkdownEditor 同款:键盘态占位、表情态等高
  /// 面板、无键盘时底部安全区 —— 切换零跳变)。
  final _panelController = ChatBottomPanelContainerController<_RichPanelType>();
  _RichPanelType _currentPanel = _RichPanelType.none;
  bool _returningToKeyboard = false;
  final _keyboardHeightTracker = ComposerKeyboardHeightTracker();
  double? _lockedEmojiPanelHeight;
  Timer? _keyboardReturnTimer;

  /// 用户意图面板(防焦点竞争:表情面板打开期间焦点变化不得关面板)。
  _RichPanelType _intendedPanel = _RichPanelType.none;
  bool _interactiveKeyboardActive = false;
  bool get _isBottomPanelActive =>
      _intendedPanel != _RichPanelType.none ||
      _showEmojiPanel ||
      _toolsAnchor.presenting;

  void _onInteractiveKeyboardChanged(bool active) {
    _interactiveKeyboardActive = active;
    if (active) {
      _keyboardHeightTracker.cancelPending();
    }
  }

  bool get _isDesktop => PlatformUtils.isDesktop;

  /// EmojiStickerPanel 实例缓存(MarkdownEditor 同款:防 setState 级联
  /// 重建整个 emoji grid)。
  Widget? _emojiPanelChild;

  /// 桌面端表情悬浮弹层控制器(MarkdownEditor 同款;移动端 null)
  EmojiPopoverController? _emojiPopover;
  final _toolsAnchor = ComposerToolsAnchor();

  /// 从 `:` 浮层的「更多」进面板时带过去的搜索词(消费一次即清)。
  String? _emojiPanelInitialSearch;

  // 浮层锚点链接（滚动区根定位）
  final LayerLink _mentionLink = LayerLink();

  /// 上下文工具栏协调器：移动端归属锁原地替换主工具栏；桌面端统一登记浮条焦点域。
  final ComposerContextToolbarCoordinator _toolbarCoordinator =
      ComposerContextToolbarCoordinator();
  final Object _linkToolbarOwner = Object();
  final Object _objectToolbarOwner = Object();
  final Object _altToolbarOwner = Object();

  /// 链接工具栏焦点域（桌面端 Tab 在正文与工具条间往返时保持工具条可见）。
  final FocusScopeNode _linkToolbarFocus = FocusScopeNode(
    debugLabel: 'RichComposerLinkToolbar',
  );

  /// 对象工具栏焦点域（桌面端 `ComposerObjectToolbar` 键盘漫游使用）。
  final FocusScopeNode _objectToolbarFocus = FocusScopeNode(
    debugLabel: 'RichComposerObjectToolbar',
  );

  /// 桌面端选区悬浮格式气泡条状态与浮层槽位（移动端恒不显示）。
  ({EditorSelection selection, Rect boundsGlobal})? _selectionFormatBarInfo;
  final _selectionFormatBarSlot = ComposerOverlaySlot();

  /// 图片原位 Alt-text 编辑状态与桌面浮条槽位。
  final _altEditorSlot = ComposerOverlaySlot();
  Completer<String?>? _altEditorCompleter;

  bool get _isInlineAltEditorOpen =>
      _altEditorCompleter != null && !_altEditorCompleter!.isCompleted;

  void _dismissInlineAltEditor({
    String? result,
    bool restoreObjectToolbar = false,
  }) {
    final completer = _altEditorCompleter;
    _altEditorCompleter = null;
    if (completer != null && !completer.isCompleted) {
      completer.complete(result);
    }
    _altEditorSlot.dismiss();
    _toolbarCoordinator.clearToolbar(owner: _altToolbarOwner);
    if (restoreObjectToolbar &&
        !_isDesktop &&
        mounted &&
        !_disposing &&
        _objectSelection.value != null &&
        !_toolbarCoordinator.isReplaced) {
      _onObjectSelectionChangedForToolbar();
    }
  }

  /// 轻量原位图片 Alt-text 编辑入口：
  /// - 移动端通过 [ComposerContextToolbarCoordinator] 原地替换底部工具栏，不弹重弹窗遮挡图片；
  /// - 桌面端在选中图片旁浮出紧凑单行输入条，自动全选、Enter 保存还焦、Esc 放弃。
  Future<String?> _editImageAltInline(
    EditorObjectTarget target,
    String initialAlt,
    Rect? anchorRect,
  ) {
    _dismissInlineAltEditor();
    final completer = Completer<String?>();
    _altEditorCompleter = completer;

    void handleSave(String value) {
      _dismissInlineAltEditor(result: value, restoreObjectToolbar: true);
    }

    void handleCancel() {
      _dismissInlineAltEditor(result: null, restoreObjectToolbar: true);
      if (mounted && !_disposing) _editorFocus.requestFocus();
    }

    if (!_isDesktop) {
      _toolbarCoordinator.replaceToolbar(
        ComposerReplacedToolbarSpec(
          id: 'image-alt',
          showBackButton: true,
          backTooltip: S.current.common_back,
          onBack: () {
            if (!completer.isCompleted) completer.complete(null);
            if (identical(_altEditorCompleter, completer)) {
              _altEditorCompleter = null;
            }
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted || _disposing) return;
              if (_objectSelection.value != null &&
                  !_toolbarCoordinator.isReplaced) {
                _onObjectSelectionChangedForToolbar();
              }
              _editorFocus.requestFocus();
            });
          },
          builder: (_) => ComposerInlineAltEditorBar(
            initialText: initialAlt,
            showCancelButton: false,
            onSave: handleSave,
            onCancel: handleCancel,
          ),
        ),
        owner: _altToolbarOwner,
      );
      return completer.future;
    }

    _altEditorSlot.show(context, (overlayContext) {
      final screenSize = MediaQuery.sizeOf(overlayContext);
      final viewPadding = MediaQuery.viewPaddingOf(overlayContext);
      final viewInsets = MediaQuery.viewInsetsOf(overlayContext);
      const barHeight = 46.0;
      final preferredWidth = min(360.0, max(200.0, screenSize.width - 24.0));
      final targetRect =
          anchorRect ??
          _contentActions.objectBounds(target) ??
          _autocomplete.caretGlobalRect ??
          Rect.fromLTWH(
            (screenSize.width - preferredWidth) / 2,
            screenSize.height * 0.35,
            preferredWidth,
            40,
          );
      final layout = computeLinkToolbarLayout(
        screenSize: screenSize,
        viewPadding: viewPadding,
        viewInsets: viewInsets,
        rangeGlobal: targetRect,
        barHeight: barHeight,
      );
      return Positioned(
        left: layout.left,
        right: layout.right,
        top: layout.top,
        child: Align(
          alignment: Alignment(layout.alignX, 0),
          child: TapRegion(
            onTapOutside: (_) => handleCancel(),
            child: LocalEscapeGuard(
              canHandle: () => _altEditorSlot.isShowing,
              child: SizedBox(
                width: preferredWidth,
                child: ComposerFloatingPanel(
                  maxHeight: barHeight + 8,
                  child: ComposerInlineAltEditorBar(
                    initialText: initialAlt,
                    compact: true,
                    showCancelButton: true,
                    onSave: handleSave,
                    onCancel: handleCancel,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    });
    _syncSelectionFormatBar();
    return completer.future;
  }

  void _dismissAllFloatingOverlays() {
    _autocomplete.dismissAll();
    _dismissLinkToolbar();
    _dismissSelectionFormatBar();
    _dismissInlineAltEditor();
  }

  void _onEditorFocusChanged() {
    if (_disposing || !mounted) return;
    if (_editorFocus.hasFocus) return;
    _autocomplete.dismissTransientPopups();
    _dismissSelectionFormatBar();
    scheduleMicrotask(() {
      if (_disposing || !mounted) return;
      if (!_editorFocus.hasFocus &&
          !_toolbarCoordinator.hasDesktopToolbarFocus) {
        _dismissLinkToolbar();
      }
    });
  }

  void _onContextToolbarFocusChanged() {
    if (_disposing || !mounted) return;
    if (_toolbarCoordinator.hasDesktopToolbarFocus) return;
    scheduleMicrotask(() {
      if (_disposing || !mounted) return;
      if (!_editorFocus.hasFocus &&
          !_toolbarCoordinator.hasDesktopToolbarFocus) {
        _dismissLinkToolbar();
      }
    });
  }

  /// 岛渲染工厂:initState 建一次(build 里每帧新建会让孤岛 didUpdateWidget
  /// 判定 factory 变化 → 代码块每次打字重新高亮)。
  NodeFactory? _nodeFactory;

  /// 虚拟指针(手势光标二维形态):滑钮 pan 驱动编辑器浮动光标链。
  final _virtualPointer = FluxdoEditorVirtualPointer();

  /// 内容操作句柄(全选/撤销/恢复/复制/剪切/粘贴):工具栏的「内容操作」
  /// 按钮与三指手势共用同一套动作出口。
  final _contentActions = FluxdoEditorContentActions();

  @override
  void initState() {
    super.initState();
    _editorFocus.addListener(_onEditorFocusChanged);
    _linkToolbarFocus.addListener(_onContextToolbarFocusChanged);
    _objectToolbarFocus.addListener(_onContextToolbarFocusChanged);
    _objectSelection.addListener(_onObjectSelectionChangedForToolbar);
    _toolsAnchor.addListener(_onToolsAnchorChanged);
    _toolsAnchor.contextExtent.addListener(_tableExtentChanged);
    _rawMirror = ComposerRawMirror(
      widget.controller,
      onExternalChange: _fallbackPreservingRaw,
    );
    // 预热 cook 引擎:551K JS bundle 的同步 eval 挪到打开编辑器时,
    // 否则落在首次序列化触发预览 cook 的时刻 —— 表现为"打第一个字超卡"。
    DiscourseCookService().warmUp();
    if (_isDesktop) {
      _emojiPopover = EmojiPopoverController()
        ..addListener(_onEmojiPopoverChanged);
    }
    if (kDebugMode) EditorImeClient.debugLogging = true;
    final heldKeyboard = widget.initialHeldKeyboardHeight;
    if (!_isDesktop && heldKeyboard != null && heldKeyboard > 0) {
      _heldSwitchKeyboardHeight = heldKeyboard;
      _switchKeyboardHoldTimer = Timer(
        const Duration(milliseconds: 380),
        _releaseSwitchKeyboardHold,
      );
    }
    if (widget.semanticCodec == null &&
        _rawMirror.initialValue.text.trim().isEmpty) {
      _initEmptyDocumentSync();
    } else {
      _importInitial();
    }
  }

  /// 空文档无需走异步 cook 管线，首帧直接挂载空白会话，消除入场转圈闪屏。
  void _initEmptyDocumentSync() {
    final doc = SemanticNode('doc', content: [SemanticNode('paragraph')]);
    final session = SemanticEditorSession(doc);
    final editor = session.editor;
    _rawMirror.install(
      exported: _semanticCodec.export(session.exportTree()),
      revision: editor.docRevision,
    );
    _chromeDocRevision = editor.docRevision;
    editor.addListener(_onDocChanged);
    _session = session;
    _importing = false;
    _needsInitialEmptyPrefsSync = true;
    _scheduleContentReady();
  }

  /// 首帧正文挂载完成后先恢复滚动位置，再通知宿主揭开切换快照并安全回焦。
  void _scheduleContentReady() {
    if (_didNotifyReady) return;
    _didNotifyReady = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposing || _documentReplaced) return;
      final initialFraction = widget.initialScrollFraction;
      if (initialFraction != null &&
          initialFraction > 0 &&
          _scrollController.hasClients) {
        final position = _scrollController.position;
        if (position.hasContentDimensions && position.maxScrollExtent > 0) {
          final target =
              (position.maxScrollExtent * initialFraction.clamp(0.0, 1.0))
                  .clamp(0.0, position.maxScrollExtent);
          if (target > 0) {
            _scrollController.jumpTo(target);
          }
        }
      }
      widget.onReady?.call();
    });
  }

  /// 弹层开合同步 _showEmojiPanel(驱动工具栏表情按钮高亮)
  void _onEmojiPopoverChanged() {
    if (!mounted) return;
    final isOpen = _emojiPopover?.isOpen ?? false;
    if (_showEmojiPanel != isOpen) {
      setState(() => _showEmojiPanel = isOpen);
    }
    _syncSelectionFormatBar();
  }

  Future<void> _importInitial() async {
    // 门禁导入:序列化回写 → 二次 cook 与原 raw 的 cook 对比,不等价
    // (不可序列化岛/语法缺口)→ 回调降级纯文本,防止编辑-提交毁帖。
    // 当前导入包含原文 cook、编辑导入 cook 和回写 cook；整体预算由 codec 控制。
    SemanticEditorSession? pendingSession;
    try {
      final imported = await _semanticCodec.import(
        _rawMirror.initialValue.text,
      );
      final doc = imported.document;
      if (!mounted || _documentReplaced || !_rawMirror.isCurrent) return;
      if (doc == null) {
        _fallbackPreservingRaw();
        return;
      }
      // 投影、光标落点和历史均由语义会话持有，宿主不重建扁平文档。
      final session = pendingSession = SemanticEditorSession(doc);
      final editor = session.editor;
      // 注意:**不要**在这里预设 selection。此刻 FluxdoEditor 还没 build、
      // IME client 未 attach,抢跑的选区会让输入连接以错位状态初始化 ——
      // 实测表现为光标不渲染、按键路由失灵(Ctrl+Enter 等宿主快捷键全废)。
      // 选区交给聚焦流程正常建立;引用下方的落点由上面的逃生空段提供。
      // 回车语义(软换行 / 分段)。硬件按键链在 _interceptKeyEvent 里按
      // Shift 临时反转,IME 路径直接读这个值。
      editor.enterInsertsSoftBreak = _enterSoftBreakPref;
      // 编辑器模式:即时渲染(ir,光标处显形格式符)/ 纯所见即所得。
      // 非响应式直读,开关切换后下次打开 composer 生效。
      editor.mode = _liveRenderPref ? EditorMode.ir : EditorMode.wysiwyg;
      _rawMirror.install(
        exported: _semanticCodec.export(session.exportTree()),
        revision: editor.docRevision,
      );
      _chromeDocRevision = editor.docRevision;
      editor.addListener(_onDocChanged);
      setState(() {
        _session = session;
        _importing = false;
      });
      _scheduleContentReady();
      pendingSession = null;
      _recoveryScope ??= _currentRecoveryScope();
      await _readRecoveries();
      if (mounted && !_disposing && !_documentReplaced) {
        _scheduleOneboxScan();
      }
    } catch (error) {
      pendingSession?.dispose();
      if (!mounted || _documentReplaced) return;
      debugPrint('[RichComposer] 导入失败，保留原文：${error.runtimeType}');
      _fallbackPreservingRaw();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!TickerMode.valuesOf(context).enabled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!_disposing && mounted && !TickerMode.valuesOf(context).enabled) {
          _dismissAllFloatingOverlays();
        }
      });
    }
    final viewInsetBottom = MediaQuery.viewInsetsOf(context).bottom;
    final orientation = MediaQuery.orientationOf(context);
    final orientationChanged = _keyboardHeightTracker.observe(
      insetBottom: viewInsetBottom,
      orientation: orientation,
      panelActive: _isBottomPanelActive || _interactiveKeyboardActive,
      returningToKeyboard: _returningToKeyboard,
      pluginKeyboardHeight: _panelController.keyboardHeight,
      readLiveInset: () => MediaQuery.viewInsetsOf(context).bottom,
      isActiveForCommit: () =>
          mounted &&
          !_isBottomPanelActive &&
          !_interactiveKeyboardActive &&
          !_returningToKeyboard,
    );
    if (orientationChanged) {
      _cancelKeyboardReturnTimeout();
      _returningToKeyboard = false;
      _lockedEmojiPanelHeight = null;
    } else if (_returningToKeyboard && viewInsetBottom >= _panelHeight - 1) {
      _cancelKeyboardReturnTimeout();
      _returningToKeyboard = false;
      _lockedEmojiPanelHeight = null;
      _keyboardHeightTracker.commitSettled(
        viewInsetBottom,
        orientation: orientation,
      );
    }
    _recoveryScope ??= _currentRecoveryScope();
    _recoveryUserSub ??= ProviderScope.containerOf(context, listen: false)
        .listen(currentUserProvider, (_, next) {
          if (!mounted || _recoveryScope != null) return;
          _recoveryScope = _currentRecoveryScope();
          if (!_importing) unawaited(_readRecoveries());
        });
    _subscribePrefs();
    if (_needsInitialEmptyPrefsSync) {
      _needsInitialEmptyPrefsSync = false;
      final editor = _session?.editor;
      if (editor != null) {
        editor.enterInsertsSoftBreak = _enterSoftBreakPref;
        editor.mode = _liveRenderPref ? EditorMode.ir : EditorMode.wysiwyg;
      }
      unawaited(_readRecoveries());
    }
  }

  void _releaseSwitchKeyboardHold() {
    _switchKeyboardHoldTimer?.cancel();
    _switchKeyboardHoldTimer = null;
    if (mounted && _heldSwitchKeyboardHeight != null) {
      setState(() => _heldSwitchKeyboardHeight = null);
    }
  }

  void _cancelKeyboardReturnTimeout() {
    _keyboardReturnTimer?.cancel();
    _keyboardReturnTimer = null;
  }

  void _scheduleKeyboardReturnTimeout() {
    _cancelKeyboardReturnTimeout();
    _keyboardReturnTimer = Timer(
      const Duration(milliseconds: 900),
      _finishKeyboardHandoff,
    );
  }

  double? get _effectiveHeldKeyboardHeight {
    final returning = _returningToKeyboard ? _panelHeight : null;
    final switching = _heldSwitchKeyboardHeight;
    if (returning == null) return switching;
    if (switching == null) return returning;
    return max(returning, switching);
  }

  void _finishKeyboardHandoff() {
    _cancelKeyboardReturnTimeout();
    final previousLock = _lockedEmojiPanelHeight;
    final hadHold = _heldSwitchKeyboardHeight != null;
    if (hadHold) {
      _switchKeyboardHoldTimer?.cancel();
      _switchKeyboardHoldTimer = null;
    }
    if (mounted &&
        (_returningToKeyboard || hadHold || _lockedEmojiPanelHeight != null)) {
      setState(() {
        _returningToKeyboard = false;
        _heldSwitchKeyboardHeight = null;
        _lockedEmojiPanelHeight = null;
      });
    }
    if (mounted) {
      // 超时释放布局锁后，保留交接前锁高作为采样参考，经稳态确认再收敛偏矮高度。
      _keyboardHeightTracker.observe(
        insetBottom: MediaQuery.viewInsetsOf(context).bottom,
        orientation: MediaQuery.orientationOf(context),
        panelActive: _isBottomPanelActive || _interactiveKeyboardActive,
        returningToKeyboard: false,
        pluginKeyboardHeight: _panelController.keyboardHeight,
        referenceHeight: previousLock,
        readLiveInset: () => MediaQuery.viewInsetsOf(context).bottom,
        isActiveForCommit: () =>
            mounted &&
            !_isBottomPanelActive &&
            !_interactiveKeyboardActive &&
            !_returningToKeyboard,
      );
    }
  }

  @override
  void dispose() {
    _disposing = true;
    _pendingAutoOneboxMutation = false;
    _loadingLinkPreview = false;
    if (_ownsOneboxController) {
      _oneboxController.dispose();
    } else {
      _oneboxController.resetForSession();
    }
    _editorFocus.removeListener(_onEditorFocusChanged);
    _linkToolbarFocus.removeListener(_onContextToolbarFocusChanged);
    _objectToolbarFocus.removeListener(_onContextToolbarFocusChanged);
    _objectSelection.removeListener(_onObjectSelectionChangedForToolbar);
    _mediaUploads.dispose();
    _recoveryUserSub?.close();
    _prefsSub?.close();
    // 镜像 debounce(800ms)窗口内的最后编辑先落盘到 controller ——
    // unmount 后序遍历,子先于宿主 dispose,此刻 controller 还活着、
    // 宿主的草稿监听也还挂着;不 flush 的话宿主 dispose 里的兜底草稿
    // 保存读到旧文本(丢最后一句话)。
    flushToController();
    _rawMirror.dispose();
    _toolsAnchor.removeListener(_onToolsAnchorChanged);
    _toolsAnchor.contextExtent.removeListener(_tableExtentChanged);
    _toolsAnchor.dispose();
    _emojiPopover?.dispose();
    _serializeDebounce?.cancel();
    _serializeDeadline?.cancel();
    _switchKeyboardHoldTimer?.cancel();
    _keyboardReturnTimer?.cancel();
    _keyboardHeightTracker.dispose();
    _dismissAllFloatingOverlays();
    _autocomplete.dispose();
    _objectSelection.dispose();
    _toolbarCoordinator.reset();
    _toolbarCoordinator.dispose();
    _tableContext.dispose();
    _linkToolbarFocus.dispose();
    _objectToolbarFocus.dispose();
    if (_ownsFocus) _editorFocus.dispose();
    _editorAreaFocus.dispose();
    _scrollController.dispose();
    _editor?.removeListener(_onDocChanged);
    _session?.dispose();
    super.dispose();
  }

  /// 当前是否已有孤岛子输入框聚焦或存在待进入原位编辑的孤岛。
  bool get _hasActiveOrPendingInlineEdit =>
      _editor?.hasPendingIslandEdit == true ||
      _contentActions.hasActivePendingInlineEdit ||
      (_editorAreaFocus.hasFocus && !_editorFocus.hasPrimaryFocus);

  /// 预览返回时恢复输入连接；关闭面板留下的只读状态不能带回来。
  /// 若当前已有孤岛子输入框聚焦或正待进入原位编辑，则保留子输入框焦点，不抢回主编辑器正文。
  void resumeEditing() {
    if (!_hasActiveOrPendingInlineEdit) {
      _editorFocus.requestFocus();
    }
    if (!_isDesktop) {
      _panelController.updatePanelType(ChatBottomPanelType.keyboard);
      SystemChannels.textInput.invokeMethod('TextInput.show');
    }
  }

  bool _switchingToSource = false;

  void _switchToSource() {
    if (_switchingToSource) return;
    if (hasPendingUploads) {
      ToastService.showError(context.l10n.editorUploads_pendingSwitchMode);
      return;
    }
    if (_contentActions.hasActivePendingInlineEdit) {
      unawaited(_commitAndSwitchToSource());
      return;
    }
    _performSwitchToSource();
  }

  Future<void> _commitAndSwitchToSource() async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null) return;
    _switchingToSource = true;
    try {
      await _contentActions.commitPendingInlineEditsAsync();
    } finally {
      _switchingToSource = false;
    }
    if (!mounted || !_isSessionLive(epoch, editor)) return;
    if (hasPendingUploads) {
      ToastService.showError(context.l10n.editorUploads_pendingSwitchMode);
      return;
    }
    _performSwitchToSource();
  }

  void _performSwitchToSource() {
    _dismissAllFloatingOverlays();
    // 先落盘再切换:controller.text 即最新 markdown,
    // 宿主换 MarkdownEditor 后内容无缝衔接
    if (!flushToController()) return;
    // 关键:两编辑器共用同一 focusNode,富文本用自管 IME
    // (EditorImeClient 持全局 TextInput 连接)。unfocus 主动让富文本失焦
    // 放开连接,再延迟交棒回同一 node —— 彼时富文本已退场,挂着它的源码
    // TextField attach 即干净重连,切完立刻能打能删(不用点一下正文)。
    _editorFocus.unfocus();
    widget.onSwitchToSource?.call();
    if (!_ownsFocus) {
      final node = _editorFocus;
      final controller = widget.controller;
      // 宿主已换 KeyedSubtree 直切(无 150ms 并存窗口),
      // 80ms 只等本帧 dispose 落定
      Timer(const Duration(milliseconds: 80), () {
        // 本 State 已 dispose,不查 mounted;node/controller
        // 归宿主所有。窗口内页面整体退场会撞已 dispose 对象 —— 吞掉即可。
        try {
          if (!controller.selection.isValid) {
            controller.selection = TextSelection.collapsed(
              offset: controller.text.length,
            );
          }
          if (node.canRequestFocus) node.requestFocus();
        } catch (_) {}
      });
    }
  }

  bool _toolsOpen = false;

  Future<void>? _toolsTask;

  void _onToolsAnchorChanged() {
    if (_toolsAnchor.presenting) {
      _keyboardHeightTracker.cancelPending();
    }
    if (_toolsAnchor.expanded && !_toolsAnchor.preservesKeyboard) {
      closeEmojiPanel(dismissTools: false);
    }
  }

  Future<void> showQuickPanel() async {
    if (_toolsAnchor.presenting) {
      _toolsAnchor.collapse();
      await _toolsTask;
    }
    if (mounted) await _presentTools(quick: true);
  }

  Future<void> showTools() {
    if (_toolsAnchor.presenting) {
      if (_toolsAnchor.expanded) {
        _toolsAnchor.collapse();
      } else {
        // 收起动画尚未结束时反向再开工具：先关闭可能刚打开的表情面板并清理锁高，
        // 避免表情面板与重新展开的工具抽屉同时显示。
        closeEmojiPanel(dismissTools: false);
        _toolsAnchor.reopen();
      }
      return _toolsTask ?? Future.value();
    }
    return _toolsTask = _presentTools(quick: false);
  }

  Future<void> _presentTools({required bool quick}) async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null || _toolsOpen) return;
    setState(() => _toolsOpen = true);
    _syncSelectionFormatBar();
    final container = ProviderScope.containerOf(context, listen: false);
    final selectionBookmark = InsertionBookmark(
      editor,
      selection: editor.selection,
    );
    final toolContext = _buildToolContext(editor);
    final snapshot = _buildToolSnapshot(editor);
    final keyboardWasVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    closeEmojiPanel(dismissTools: false);
    void run(VoidCallback action) {
      if (!_isSessionLive(epoch, editor)) return;
      resumeEditing();
      if (selectionBookmark.valid &&
          editor.selection != selectionBookmark.selection) {
        editor.updateSelection(selectionBookmark.selection);
      }
      action();
    }

    void togglePin(String id) {
      final ids = List<String>.of(_richVisibleToolIds);
      if (!ids.remove(id)) ids.add(id);
      container.read(preferencesProvider.notifier).setRichToolbarTools(ids);
      _toolsAnchor.updatePinnedIds(ids);
    }

    try {
      final actions = <ComposerToolAction>[
        ComposerToolAction(
          id: 'undo',
          label: S.current.toolbar_undo,
          icon: const Icon(Icons.undo),
          enabled: _contentActions.canUndo,
          shortcut: composerShortcutHint('undo'),
          searchText: 'undo',
          group: ComposerToolGroup.editing,
          isPinned: _isDesktop
              ? null
              : () => _richVisibleToolIds.contains('undo'),
          togglePinned: _isDesktop ? null : () => togglePin('undo'),
          run: () => run(_contentActions.undo),
        ),
        ComposerToolAction(
          id: 'redo',
          label: S.current.toolbar_redo,
          icon: const Icon(Icons.redo),
          enabled: _contentActions.canRedo,
          shortcut: composerShortcutHint('redo'),
          searchText: 'redo',
          group: ComposerToolGroup.editing,
          isPinned: _isDesktop
              ? null
              : () => _richVisibleToolIds.contains('redo'),
          togglePinned: _isDesktop ? null : () => togglePin('redo'),
          run: () => run(_contentActions.redo),
        ),
        for (final tool in richEditorTools)
          ComposerToolAction(
            id: tool.id,
            label: tool.label,
            icon: (tool.iconLabelBuilder?.call(snapshot) ?? tool.iconLabel) !=
                    null
                ? _RichHeadingGlyph(
                    tool.iconLabelBuilder?.call(snapshot) ?? tool.iconLabel!,
                  )
                : FaIcon(tool.icon, size: 19),
            searchText: tool.id,
            group: tool.id == 'image' || tool.id == 'link'
                ? ComposerToolGroup.insert
                : ComposerToolGroup.format,
            shortcut: composerShortcutHint(tool.id),
            enabled: tool.isEnabled?.call(snapshot) ?? true,
            active: tool.isActive?.call(snapshot) ?? false,
            isPinned: () => _richVisibleToolIds.contains(tool.id),
            togglePinned: () => togglePin(tool.id),
            run: tool.hasMenu ? () {} : () => run(() => tool.run(toolContext)),
            children: [
              if (tool.menuOptions != null)
                for (final option in tool.menuOptions!())
                  ComposerToolAction(
                    id: '${tool.id}:${option.id}',
                    label: option.label,
                    icon: option.glyph != null
                        ? _RichHeadingGlyph(option.glyph!)
                        : FaIcon(tool.icon, size: 19),
                    searchText: option.searchText,
                    group: ComposerToolGroup.format,
                    shortcut: composerShortcutHint(option.id),
                    active: option.isActive?.call(snapshot) ?? false,
                    run: () => run(() => option.run(toolContext)),
                  ),
            ],
          ),
        for (final action in _buildInsertActions())
          ComposerToolAction(
            id: 'insert:${action.searchText}',
            label: action.label,
            quickLabel: action.quickLabel,
            icon: action.icon,
            searchText: action.searchText,
            group: ComposerToolGroup.insert,
            isPinned: () =>
                _richVisibleToolIds.contains('insert:${action.searchText}'),
            togglePinned: () => togglePin('insert:${action.searchText}'),
            run: () => run(action.run),
            children: [
              for (final child in action.children)
                ComposerToolAction(
                  id: 'insert:${child.searchText}',
                  label: child.label,
                  icon: child.icon,
                  searchText: child.searchText,
                  group: child.group,
                  run: () => run(child.run),
                ),
            ],
          ),
        if (widget.onSwitchToSource != null)
          ComposerToolAction(
            id: 'switch-mode',
            label: S.current.composerView_source,
            quickLabel:
                '${S.current.composerView_switch}: ${S.current.composerView_source}',
            icon: const Icon(Icons.swap_horiz_rounded),
            searchText: 'markdown source ${S.current.composerView_switch}',
            group: ComposerToolGroup.editing,
            run: () {
              _switchToSource();
            },
          ),
      ];
      final executed = quick
          ? await showComposerQuickPanel(context, actions)
          : await showComposerTools(
              context,
              actions,
              anchor: _toolsAnchor,
              pinnedIds: _richVisibleToolIds,
            );
      if (!executed &&
          mounted &&
          ((_isDesktop && (quick || _toolsAnchor.restoreInput)) ||
              (quick && keyboardWasVisible))) {
        resumeEditing();
      }
    } finally {
      selectionBookmark.dispose();
      if (mounted) setState(() => _toolsOpen = false);
    }
  }

  /// 当前滚动进度（0.0~1.0），用于双模切换时延续阅读位置。
  double? get scrollFraction {
    if (!_scrollController.hasClients) return null;
    final position = _scrollController.position;
    if (!position.hasContentDimensions) return null;
    final maxExtent = position.maxScrollExtent;
    if (maxExtent <= 0) return 0.0;
    return (_scrollController.offset / maxExtent).clamp(0.0, 1.0);
  }

  /// 编辑区滚回顶部(header 含标题输入,校验失败等场景需拉回可见)
  void scrollToTop() {
    if (!_scrollController.hasClients) return;
    _scrollController.animateTo(
      0,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOutCubic,
    );
  }

  // -----------------------------------------------------------------
  // doc → controller 镜像
  // -----------------------------------------------------------------

  bool _lastIsEmpty = true;
  int _chromeDocRevision = 0;

  void _onDocChanged() {
    if (_disposing) return;
    final editor = _editor;
    if (editor != null) {
      _mediaUploads.pruneDeletedGridUploads(editor);
    }
    // 占位暂时不在当前快照可能只是 undo；保留任务关联，完成/取消统一
    // resolveTransient 映射历史，禁止在监听中修改正文或清理旧扁平历史。
    final isAutoOnebox = _pendingAutoOneboxMutation;
    _pendingAutoOneboxMutation = false;
    final revision = _editor?.docRevision ?? 0;
    final documentChanged = revision != _chromeDocRevision;
    if (documentChanged && mounted) {
      _chromeDocRevision = revision;
      if (!isAutoOnebox) {
        ComposerChromeScope.maybeOf(context)?.reveal();
      }
    }
    // 只在「空 ↔ 非空」翻转时重建(hint 显隐依赖它);普通打字不 setState ——
    // FluxdoEditor 内部自己监听 state 重建,整个 composer 跟着每字全量
    // rebuild 是纯浪费(打字卡顿嫌疑之一)。
    final empty = _editor?.isEmptyDocument ?? true;
    if (empty != _lastIsEmpty && mounted) {
      setState(() => _lastIsEmpty = empty);
    }
    if (documentChanged && !isAutoOnebox) {
      _serializeDebounce?.cancel();
      // 停顿 800ms 后回写，持续输入最长等待 1 秒，兼顾镜像开销和本地快照及时性；
      // 后台定时镜像不得强制提交并退出进行中的孤岛原位编辑（表格/代码块/公式块），
      // 避免定时落盘打断输入并将焦点弹回主编辑器下一行。
      _serializeDeadline ??= Timer(
        const Duration(seconds: 1),
        () {
          if (!mounted) return;
          flushToController(commitInlineEdits: false);
        },
      );
      _serializeDebounce = Timer(const Duration(milliseconds: 800), () {
        if (!mounted) return;
        final sw = Stopwatch()..start();
        flushToController(commitInlineEdits: false);
        if (kDebugMode && sw.elapsedMilliseconds > 8) {
          debugPrint(
            '[RichComposer] serialize+mirror ${sw.elapsedMilliseconds}ms',
          );
        }
      });
    }
    if (!isAutoOnebox) {
      _scheduleOneboxScan();
    }
    _autocomplete.updateOnDocChanged(context, _editor);
    _syncSelectionFormatBar();
  }

  /// 导入期间尚未产生编辑，关闭可沿用原文；已有文档必须先回写最新内容。
  /// 提交和切换视图仍使用 flushToController，等待导入及校验完成。
  bool prepareToClose() {
    _dismissAllFloatingOverlays();
    if (_importing && !_documentReplaced && _rawMirror.isCurrent) return true;
    return flushToController();
  }

  /// 立即序列化(宿主提交前调用,确保 controller 是最新;镜像 debounce
  /// 窗口内提交也不丢内容)。
  ///
  /// [commitInlineEdits] 为 true（默认）时会先提交所有未落盘的内联孤岛编辑；
  /// 后台定时镜像传 false，仅同步当前文档快照，不打断正在进行中的原位编辑态。
  bool flushToController({bool commitInlineEdits = true}) {
    if (_documentReplaced || _importing || !_rawMirror.isCurrent) {
      _serializeDebounce?.cancel();
      _serializeDeadline?.cancel();
      _serializeDeadline = null;
      return false;
    }
    if (commitInlineEdits) {
      // 先提交所有未落盘的内联岛编辑（代码块 / 表格等），再取消计时器并导出最新语义树。
      _contentActions.commitPendingInlineEdits();
    }
    _serializeDebounce?.cancel();
    _serializeDeadline?.cancel();
    _serializeDeadline = null;
    if (_documentReplaced || _importing || !_rawMirror.isCurrent) return false;
    final editor = _editor;
    if (editor == null) return false;
    try {
      _rawMirror.flush(
        revision: editor.docRevision,
        export: () => _exportForMirror(editor),
      );
      final current = _rawMirror.isCurrent;
      if (current) {
        _exportFailed = false;
        final recoveryId = _recoveryId;
        if (recoveryId != null) {
          _recoveryId = null;
          final scope = _recoveryScope;
          if (scope != null) {
            unawaited(
              _recoveryStore.remove(scope, recoveryId).catchError((Object error) {
                debugPrint('[RichComposer] 清理已恢复备份失败：$error');
              }),
            );
          }
          if (mounted &&
              !_disposing &&
              _recoveries.any((r) => r.id == recoveryId)) {
            setState(
              () => _recoveries.removeWhere((r) => r.id == recoveryId),
            );
          }
        }
      }
      return current;
    } catch (error) {
      _exportFailed = true;
      debugPrint('[RichComposer] 导出失败，保留已有原文：${error.runtimeType}');
      // 保留当前语义树，允许重试；不能卸载后将旧镜像误当成最新正文。
      _backupFailedExport();
      return false;
    }
  }

  /// 异步提交未落盘的内联编辑（如表格异步回写）后立即序列化回写 controller。
  Future<bool> flushToControllerAsync() async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null ||
        _documentReplaced ||
        _importing ||
        !_rawMirror.isCurrent) {
      return false;
    }
    if (_contentActions.hasActivePendingInlineEdit) {
      await _contentActions.commitPendingInlineEditsAsync();
      if (!_isSessionLive(epoch, editor)) return false;
    }
    return flushToController();
  }

  String _exportForMirror(EditorState editor) {
    assert(() {
      debugBeforeExport?.call();
      return true;
    }());
    return _semanticCodec.export(_session!.exportTree());
  }

  /// 宿主已经采用另一份文档，即将重建编辑器；旧文档不能在卸载时回写。
  void prepareForDocumentReplacement() {
    _dismissAllFloatingOverlays();
    _pendingAutoOneboxMutation = false;
    _loadingLinkPreview = false;
    _oneboxController.resetForSession();
    _documentReplaced = true;
    _sessionEpoch++;
    _replaceDocumentGeneration++;
    _rawMirror.invalidate();
    _mediaUploads.clearForDocumentReplacement();
    _serializeDebounce?.cancel();
    _serializeDebounce = null;
    _serializeDeadline?.cancel();
    _serializeDeadline = null;
  }

  /// 原地替换为另一份 Markdown 文档（如异步分类模板），不销毁编辑器宿主与
  /// header，避免正在标题输入框键入时失焦或中断输入法。
  /// 若导入期间用户已改动正文，则放弃替换以保留用户输入。
  Future<bool> replaceDocumentFromRaw(String raw) async {
    if (!mounted || _documentReplaced || hasPendingUploads) return false;
    final generation = ++_replaceDocumentGeneration;
    final expectedRevision = _editor?.docRevision;
    SemanticEditorSession? pending;
    try {
      final SemanticNode? doc;
      if (raw.trim().isEmpty) {
        doc = SemanticNode('doc', content: [SemanticNode('paragraph')]);
      } else {
        final imported = await _semanticCodec.import(raw);
        doc = imported.document;
      }
      if (!mounted ||
          _documentReplaced ||
          hasPendingUploads ||
          generation != _replaceDocumentGeneration) {
        return false;
      }
      if (expectedRevision != null &&
          _editor?.docRevision != expectedRevision) {
        return false;
      }
      if (doc == null) {
        _fallbackPreservingRaw();
        return false;
      }
      final next = pending = SemanticEditorSession(doc);
      final exported = _semanticCodec.export(next.exportTree());
      _installSession(
        next,
        rawText: raw,
        exported: exported,
        clearImporting: true,
      );
      pending = null;
      return true;
    } catch (error) {
      pending?.dispose();
      if (!mounted || _documentReplaced) return false;
      debugPrint('[RichComposer] 模板文档替换失败，保留原文：${error.runtimeType}');
      _fallbackPreservingRaw();
      return false;
    }
  }

  // -----------------------------------------------------------------
  // 按键与软键盘回车仲裁（自动补全委托至 ComposerAutocompleteCoordinator）
  // -----------------------------------------------------------------

  /// 浮层按键拦截(编辑器 onKeyEvent 首先调)：块选择器与补全浮层激活时优先接管。
  bool _interceptKeyEvent(KeyEvent event) {
    // 组合输入态（IME composing）下绝不拦截硬件按键（P1-24），避免误触发快捷键或破坏拼音选词。
    if (_editor?.hasComposing == true) return false;
    if (_autocomplete.handlePickerKeyEvent(event, _editor)) {
      return true;
    }
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _isInlineAltEditorOpen) {
      _dismissInlineAltEditor(result: null, restoreObjectToolbar: true);
      _editorFocus.requestFocus();
      return true;
    }
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _objectSelection.menuOpen) {
      Navigator.of(context).pop();
      return true;
    }
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        _objectSelection.hasObjectSelection) {
      _objectSelection.dismiss();
      return true;
    }

    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    // Cmd/Ctrl+K 插入链接：可逆弹窗动作走宽松修饰键判定。
    if (!_autocomplete.isBlockPickerOpen &&
        event.logicalKey == LogicalKeyboardKey.keyK &&
        primaryModifierHeldForReversibleAction(event)) {
      _insertLink();
      return true;
    }
    // 补全浮层（@mention / :emoji / #hashtag）按键导航与确认。
    if (_autocomplete.handlePopupKeyEvent(event, _editor)) {
      return true;
    }
    // 桌面选区格式气泡条：Esc 立即收起并保留正文焦点。
    if (_selectionFormatBarSlot.isShowing &&
        event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _dismissSelectionFormatBar();
      return true;
    }
    // 上下文浮条/替换工具栏：Esc 关闭并回焦正文；桌面端裸 Tab 送焦点入当前活跃上下文浮条。
    if (event is KeyDownEvent) {
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        if (_linkToolbarSlot.isShowing ||
            (!_isDesktop &&
                _toolbarCoordinator.activeOwner == _linkToolbarOwner)) {
          _dismissLinkToolbar();
          _editorFocus.requestFocus();
          return true;
        }
      }
      if (_isDesktop &&
          event.logicalKey == LogicalKeyboardKey.tab &&
          !shiftModifierHeld() &&
          !HardwareKeyboard.instance.isAltPressed &&
          !primaryModifierHeld(event) &&
          _toolbarCoordinator.focusActiveDesktopToolbar()) {
        return true;
      }
    }
    final isEnterKey =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    final primaryEnter = isEnterKey && primaryModifierHeld(event);
    if (kDebugMode && isEnterKey) {
      debugPrint(
        '[RichComposer] enter primary=$primaryEnter shift=${shiftModifierHeld()} '
        'sel=${_editor?.selection} blocks=${_editor?.blocks.length}',
      );
    }
    if (!_autocomplete.hasActiveOverlay &&
        !primaryEnter &&
        !shiftModifierHeld() &&
        isEnterKey) {
      if (_tryEditSelectedIsland()) {
        if (kDebugMode) debugPrint('[RichComposer] enter -> editIsland');
        return true;
      }
      if (_tryBlockCompletion()) {
        if (kDebugMode) debugPrint('[RichComposer] enter -> blockCompletion');
        return true;
      }
    }
    if (!_autocomplete.hasActiveOverlay &&
        !primaryEnter &&
        isEnterKey &&
        _handleEnterAsSoftBreak(shift: shiftModifierHeld())) {
      if (kDebugMode) debugPrint('[RichComposer] enter -> softBreak');
      return true;
    }
    if (kDebugMode && isEnterKey) {
      debugPrint('[RichComposer] enter -> fallthrough(kernel splitBlock?)');
    }
    return false;
  }

  /// 移动端软键盘 IME 回车前置钩子：复用浮层确认、岛编辑与块完成规则，
  /// 返回 true 表示本次回车已被宿主消费，不再插入普通换行。
  bool _handleImeNewline() {
    final editor = _editor;
    if (editor == null || editor.hasComposing) return false;
    if (_autocomplete.handleImeNewline(editor)) return true;
    if (_tryEditSelectedIsland()) return true;
    if (_tryBlockCompletion()) return true;
    return false;
  }

  /// 将当前选区段落还原为纯正文：清除标题、列表项，并同步解除全部 QuoteFrame 引用层。
  void _convertToPlainParagraph(EditorState state) {
    state.runAtomicEdit(() {
      final sel = state.selection;
      if (sel == null) {
        state.setHeading(null);
        return;
      }
      final blockId = sel.extent.blockId;
      final block = state.textBlockById(blockId);
      if (block == null) {
        state.setHeading(null);
        return;
      }
      if (block.isHeading) {
        state.setHeading(null);
      } else if (block.isListItem) {
        state.toggleList(ordered: block.ordered);
      }
      while (state
              .textBlockById(blockId)
              ?.containers
              .any((f) => f is QuoteFrame) ??
          false) {
        state.toggleQuote();
      }
    });
  }

  /// 斜杠命令候选元数据列表（关键字集含中英文别名；[isInline] 显式声明行内插入语义）。
  List<SlashBlockCommand> get _blockCommands => [
    SlashBlockCommand(
      keywords: const ['paragraph', 'text', '正文', '段落'],
      label: '正文',
      icon: Icons.title_rounded,
      syncAction: _convertToPlainParagraph,
      run: () async => _applyBlockCommand(_convertToPlainParagraph),
    ),
    SlashBlockCommand(
      keywords: const ['h1', 'heading', '标题', 'bt'],
      label: '标题 1',
      icon: Icons.title_rounded,
      syncAction: (s) => s.setHeading(1),
      run: () async => _applyBlockCommand((s) => s.setHeading(1)),
    ),
    SlashBlockCommand(
      keywords: const ['h2', '标题2'],
      label: '标题 2',
      icon: Icons.title_rounded,
      syncAction: (s) => s.setHeading(2),
      run: () async => _applyBlockCommand((s) => s.setHeading(2)),
    ),
    SlashBlockCommand(
      keywords: const ['h3', '标题3'],
      label: '标题 3',
      icon: Icons.title_rounded,
      syncAction: (s) => s.setHeading(3),
      run: () async => _applyBlockCommand((s) => s.setHeading(3)),
    ),
    SlashBlockCommand(
      keywords: const ['h4', '标题4'],
      label: '标题 4',
      icon: Icons.title_rounded,
      syncAction: (s) => s.setHeading(4),
      run: () async => _applyBlockCommand((s) => s.setHeading(4)),
    ),
    SlashBlockCommand(
      keywords: const ['h5', '标题5'],
      label: '标题 5',
      icon: Icons.title_rounded,
      syncAction: (s) => s.setHeading(5),
      run: () async => _applyBlockCommand((s) => s.setHeading(5)),
    ),
    SlashBlockCommand(
      keywords: const ['h6', '标题6'],
      label: '标题 6',
      icon: Icons.title_rounded,
      syncAction: (s) => s.setHeading(6),
      run: () async => _applyBlockCommand((s) => s.setHeading(6)),
    ),
    SlashBlockCommand(
      keywords: const ['ul', 'list', '列表', 'lb', 'wxlb'],
      label: '无序列表',
      icon: Icons.format_list_bulleted_rounded,
      syncAction: (s) => s.toggleList(ordered: false),
      run: () async => _applyBlockCommand((s) => s.toggleList(ordered: false)),
    ),
    SlashBlockCommand(
      keywords: const ['ol', '有序', 'yxlb'],
      label: '有序列表',
      icon: Icons.format_list_numbered_rounded,
      syncAction: (s) => s.toggleList(ordered: true),
      run: () async => _applyBlockCommand((s) => s.toggleList(ordered: true)),
    ),
    SlashBlockCommand(
      keywords: const ['quote', '引用', 'yy'],
      label: '引用',
      icon: Icons.format_quote_rounded,
      syncAction: (s) => s.toggleQuote(),
      run: () async => _applyBlockCommand((s) => s.toggleQuote()),
    ),
    SlashBlockCommand(
      keywords: const ['table', '表格', 'bg'],
      label: '表格',
      icon: Icons.table_chart_outlined,
      runWithRange: ({replaceSelection, splitBeforeInsert = false}) async =>
          insertMarkdownSnippet(
            '| 列 1 | 列 2 |\n|---|---|\n| 内容 | 内容 |',
            replaceSelection: replaceSelection,
            splitBeforeInsert: splitBeforeInsert,
          ),
      run: () async =>
          insertMarkdownSnippet('| 列 1 | 列 2 |\n|---|---|\n| 内容 | 内容 |'),
    ),
    SlashBlockCommand(
      keywords: const ['code', '代码', 'dm'],
      label: '代码块',
      icon: Icons.code_rounded,
      runWithRange: ({replaceSelection, splitBeforeInsert = false}) async =>
          insertMarkdownSnippet(
            '```dart\n// 代码\n```',
            replaceSelection: replaceSelection,
            splitBeforeInsert: splitBeforeInsert,
          ),
      run: () async => insertMarkdownSnippet('```dart\n// 代码\n```'),
    ),
    for (final block in AiContentBlock.available)
      SlashBlockCommand(
        keywords: ['ai-${block.name}', 'ai', block.name],
        label: block.label(context.l10n),
        icon: block.icon,
        runWithRange: ({replaceSelection, splitBeforeInsert = false}) async =>
            insertMarkdownSnippet(
              block.markdown(context.l10n, ''),
              replaceSelection: replaceSelection,
              splitBeforeInsert: splitBeforeInsert,
            ),
        run: () => _insertAiContent(block),
      ),
    SlashBlockCommand(
      keywords: const ['math', '公式', 'gs'],
      label: '公式块',
      icon: Icons.functions_rounded,
      runWithRange: ({replaceSelection, splitBeforeInsert = false}) async =>
          insertMarkdownSnippet(
            r'$$'
            '\nE=mc^2\n'
            r'$$',
            replaceSelection: replaceSelection,
            splitBeforeInsert: splitBeforeInsert,
          ),
      run: () async => insertMarkdownSnippet(
        r'$$'
        '\nE=mc^2\n'
        r'$$',
      ),
    ),
    SlashBlockCommand(
      keywords: const ['hr', 'divider', '分隔', 'fgx'],
      label: '分隔线',
      icon: Icons.horizontal_rule_rounded,
      runWithRange: ({replaceSelection, splitBeforeInsert = false}) async =>
          insertMarkdownSnippet(
            '---',
            replaceSelection: replaceSelection,
            splitBeforeInsert: splitBeforeInsert,
          ),
      run: () async => insertMarkdownSnippet('---'),
    ),
    SlashBlockCommand(
      keywords: const ['details', '折叠', 'zd'],
      label: '折叠详情',
      icon: Icons.expand_circle_down_outlined,
      runWithRange: ({replaceSelection, splitBeforeInsert = false}) async =>
          insertMarkdownSnippet(
            '[details="点开看"]\n折叠内容\n[/details]',
            replaceSelection: replaceSelection,
            splitBeforeInsert: splitBeforeInsert,
          ),
      run: () async =>
          insertMarkdownSnippet('[details="点开看"]\n折叠内容\n[/details]'),
    ),
    SlashBlockCommand(
      keywords: const ['spoiler', '剧透', 'jt'],
      label: '剧透遮罩',
      icon: Icons.blur_on_rounded,
      runWithRange: ({replaceSelection, splitBeforeInsert = false}) async =>
          insertMarkdownSnippet(
            '[spoiler]\n剧透内容\n[/spoiler]',
            replaceSelection: replaceSelection,
            splitBeforeInsert: splitBeforeInsert,
          ),
      run: () async => insertMarkdownSnippet('[spoiler]\n剧透内容\n[/spoiler]'),
    ),
    SlashBlockCommand(
      keywords: const ['date', '日期', '时间', 'rq', 'sj'],
      label: '日期时间',
      icon: Icons.event_rounded,
      run: () async => _insertLocalDate(),
      isInline: true,
    ),
    SlashBlockCommand(
      keywords: const ['image', '图片', 'tp'],
      label: '上传图片',
      icon: Icons.image_outlined,
      run: () async => _mediaUploads.pickAndUploadImages(),
    ),
    SlashBlockCommand(
      keywords: const ['callout', '标注', 'bz', 'note'],
      label: '标注 Callout',
      icon: Icons.sticky_note_2_outlined,
      run: () async => _insertCallout(),
    ),
    SlashBlockCommand(
      keywords: const ['link', '链接', 'lj'],
      label: '插入链接',
      icon: Icons.link_rounded,
      run: () async => _insertLink(),
      isInline: true,
    ),
    SlashBlockCommand(
      keywords: const ['audio', '音频', 'yp'],
      label: '上传音频',
      icon: Icons.audiotrack_rounded,
      run: () async => _mediaUploads.pickAndInsertMedia(isAudio: true),
    ),
    SlashBlockCommand(
      keywords: const ['video', '视频', 'sp'],
      label: '上传视频',
      icon: Icons.videocam_outlined,
      run: () async => _mediaUploads.pickAndInsertMedia(isAudio: false),
    ),
    SlashBlockCommand(
      keywords: const ['voice', '语音', 'luyin'],
      label: '语音消息',
      icon: Icons.mic_rounded,
      run: () async => _mediaUploads.recordAndInsertVoice(),
    ),
    SlashBlockCommand(
      keywords: const ['poll', '投票', 'vote', 'tp2'],
      label: '投票',
      icon: Icons.poll_rounded,
      run: () async => _insertPoll(),
    ),
    SlashBlockCommand(
      keywords: const ['template', '模板', 'mb'],
      label: '我的模板',
      icon: Icons.assignment_outlined,
      run: () async => _insertTemplate(),
    ),
  ];

  Future<void> _applyBlockCommand(void Function(EditorState) command) async {
    final editor = _editor;
    if (editor != null) command(editor);
  }

  /// 回车软换行偏好。
  bool get _enterSoftBreakPref => ProviderScope.containerOf(
    context,
    listen: false,
  ).read(preferencesProvider).composerEnterSoftBreak;

  /// 外显工具 id 列表（响应式订阅，供工具栏固定偏好实时同步）。
  List<String> _richVisibleToolIds = kDefaultRichVisibleTools;
  ProviderSubscription<AppPreferences>? _prefsSub;

  void _subscribePrefs() {
    final container = ProviderScope.containerOf(context, listen: false);
    _richVisibleToolIds = normalizeRichToolbarTools(
      container.read(preferencesProvider).richToolbarTools,
    );
    _prefsSub?.close();
    _prefsSub = container.listen<AppPreferences>(preferencesProvider, (
      prev,
      next,
    ) {
      if (!mounted) return;
      if (!listEquals(prev?.richToolbarTools, next.richToolbarTools)) {
        setState(
          () => _richVisibleToolIds = normalizeRichToolbarTools(
            next.richToolbarTools,
          ),
        );
      }
    });
  }

  /// 即时渲染偏好。
  bool get _liveRenderPref => ProviderScope.containerOf(
    context,
    listen: false,
  ).read(preferencesProvider).composerLiveRender;

  /// 回车键的换行语义。返回 true 表示已按软换行接管。
  bool _handleEnterAsSoftBreak({required bool shift}) {
    final editor = _editor;
    if (editor == null || editor.hasComposing) return false;
    if (editor.selection == null) return false;
    final soft = _enterSoftBreakPref;
    if (soft == shift) return false;
    editor.sealHistory();
    if (shift) {
      // Shift+Enter 显式插入纯软换行，不触发列表/容器拆块或空软行二次转硬分段。
      editor.insertSoftBreak();
    } else {
      editor.enterInsertsSoftBreak = true;
      editor.insertNewline();
      editor.enterInsertsSoftBreak = soft;
    }
    return true;
  }

  /// 从 `:` 浮层点击「更多」：携带查询词打开表情面板。
  void _openEmojiPanelWithQuery(String query) {
    _emojiPanelInitialSearch = query;
    _emojiPanelChild = null;
    if (_intendedPanel != _RichPanelType.emoji) _toggleEmojiPanel();
  }

  // -----------------------------------------------------------------
  // emoji / sticker / 上传 / 插入
  // -----------------------------------------------------------------

  /// 表情面板开关(MarkdownEditor._togglePanel 同构:移动端经
  /// ChatBottomPanelContainer 与键盘等高互切零跳变;桌面走悬浮弹层)。
  void _toggleEmojiPanel() {
    // 桌面端:悬浮弹层,不收 IME、焦点/光标原地不动;
    // _showEmojiPanel 由 popover listener 同步(驱动按钮高亮)
    if (_isDesktop) {
      _toolsAnchor.dismiss();
      _emojiPopover!.toggle(context, panel: _ensureEmojiPanelChild());
      return;
    }
    if (_intendedPanel == _RichPanelType.emoji) {
      _toolsAnchor.dismiss();
      _intendedPanel = _RichPanelType.none;
      // 切回键盘:显式 TextInput.show —— 编辑器自管连接一直挂着且
      // 焦点从未离开,requestFocus 无事发生、syncFromState 判无变化
      // 不调平台,键盘不会自己弹(与点编辑区切回同一根因)
      _panelController.updatePanelType(ChatBottomPanelType.keyboard);
      _editorFocus.requestFocus();
      SystemChannels.textInput.invokeMethod('TextInput.show');
      if (_showEmojiPanel) {
        setState(() => _showEmojiPanel = false);
        widget.onEmojiPanelChanged?.call(false);
      }
    } else {
      // 键盘回升过渡期再次切回表情时复用已有锁高，避免被半程键盘高度覆盖而下跳。
      final previousLock =
          _returningToKeyboard ? _lockedEmojiPanelHeight : null;
      _cancelKeyboardReturnTimeout();
      _keyboardHeightTracker.cancelPending();
      _intendedPanel = _RichPanelType.emoji;
      _lockedEmojiPanelHeight = previousLock ?? _resolveCurrentPanelHeight();
      // 富文本自管 IME（不依赖 TextField.readOnly 重建），先同步切面板占位再发
      // TextInput.hide 并收起工具抽屉，避免中间空档及软键盘高度变化引起工具岛抖动。
      _panelController.updatePanelType(
        ChatBottomPanelType.other,
        data: _RichPanelType.emoji,
        forceHandleFocus: ChatBottomHandleFocus.requestFocus,
      );
      SystemChannels.textInput.invokeMethod('TextInput.hide');
      if (!_showEmojiPanel || _returningToKeyboard) {
        setState(() {
          _returningToKeyboard = false;
          _showEmojiPanel = true;
        });
        widget.onEmojiPanelChanged?.call(true);
      }
      _toolsAnchor.dismiss();
    }
  }

  /// 工具执行上下文：把需要宿主配合的动作（弹窗/上传）接上。
  RichToolContext _buildToolContext(EditorState editor) => RichToolContext(
    state: editor,
    onInsertLink: _insertLink,
    onPickImage: _mediaUploads.pickAndUploadImages,
    onToggleInlineSpoiler: () => toggleInlineSpoilerOn(editor),
    onSetHeading: (level) =>
        level == null ? editor.setHeading(null) : editor.toggleHeading(level),
  );

  /// 光标状态快照，驱动工具格子/按钮的激活态。
  RichToolSnapshot _buildToolSnapshot(EditorState editor) {
    final marks = richToolbarMarks(editor);
    final sel = editor.selection;
    final block = sel == null ? null : editor.textBlockById(sel.extent.blockId);
    return RichToolSnapshot(
      marks: marks,
      headingLevel: block?.isHeading == true ? block!.headingLevel : 0,
      isListItem: block?.isListItem ?? false,
      ordered: block?.isListItem == true && block!.ordered,
      inQuote: (block?.quoteDepth ?? 0) > 0,
    );
  }

  int? _editorAreaPointer;
  Offset? _editorAreaDownPos;
  bool _editorAreaDragged = false;

  /// 工具抽屉或表情面板展开时，在正文区按 `touchSlop` 区分滑动浏览与轻点输入（P1-25）：
  /// - 滑动超过设备 `touchSlop` → `dismiss()` 收起抽屉但不弹出键盘，不打断浏览；
  /// - 轻点抬手 → `collapse()` 并恢复键盘态编辑。
  void _onEditorAreaPointerDown(PointerDownEvent event) {
    if (!_toolsAnchor.presenting && _intendedPanel == _RichPanelType.none) {
      return;
    }
    _editorAreaPointer = event.pointer;
    _editorAreaDownPos = event.position;
    _editorAreaDragged = false;
  }

  void _onEditorAreaPointerMove(PointerMoveEvent event) {
    if (event.pointer != _editorAreaPointer ||
        _editorAreaDownPos == null ||
        _editorAreaDragged) {
      return;
    }
    final slop = MediaQuery.maybeGestureSettingsOf(context)?.touchSlop ??
        kTouchSlop;
    if ((event.position - _editorAreaDownPos!).distance <= slop) return;
    _editorAreaDragged = true;
    if (_toolsAnchor.presenting) {
      _toolsAnchor.dismiss();
    }
  }

  void _onEditorAreaPointerUp(PointerUpEvent event) {
    if (event.pointer != _editorAreaPointer) return;
    final dragged = _editorAreaDragged;
    _editorAreaPointer = null;
    _editorAreaDownPos = null;
    _editorAreaDragged = false;
    if (dragged) return;
    if (_toolsAnchor.presenting) {
      _toolsAnchor.collapse();
      resumeEditing();
    }
    if (_intendedPanel == _RichPanelType.none) return;
    _intendedPanel = _RichPanelType.none;
    _panelController.updatePanelType(ChatBottomPanelType.keyboard);
    SystemChannels.textInput.invokeMethod('TextInput.show');
    if (_showEmojiPanel) {
      setState(() => _showEmojiPanel = false);
      widget.onEmojiPanelChanged?.call(false);
    }
  }

  void _onEditorAreaPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _editorAreaPointer) return;
    _editorAreaPointer = null;
    _editorAreaDownPos = null;
    _editorAreaDragged = false;
  }

  /// 关闭表情面板(供外部调用,如返回键拦截/标题栏点击 ——
  /// MarkdownEditor.closeEmojiPanel 同构):收面板不弹键盘。
  /// 宿主页 PopScope 只认 onEmojiPanelChanged 回落 canPop,这里
  /// 直接同步状态,不等容器 onPanelTypeChange 转一圈。
  void closeEmojiPanel({bool dismissTools = true}) {
    if (dismissTools) _toolsAnchor.dismiss();
    if (_isDesktop) {
      _emojiPopover?.hide();
      return;
    }
    final wasReturningToKeyboard = _returningToKeyboard;
    final hadReturnHold =
        wasReturningToKeyboard ||
        _lockedEmojiPanelHeight != null ||
        _keyboardReturnTimer != null;
    final hadEmoji =
        _intendedPanel != _RichPanelType.none ||
        _currentPanel == _RichPanelType.emoji ||
        _showEmojiPanel;
    if (!hadReturnHold && !hadEmoji) {
      return;
    }
    _cancelKeyboardReturnTimeout();
    _intendedPanel = _RichPanelType.none;
    if (wasReturningToKeyboard) {
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
    }
    if (hadEmoji) {
      _panelController.updatePanelType(
        ChatBottomPanelType.none,
        forceHandleFocus: ChatBottomHandleFocus.none,
      );
    }
    final wasShowingEmoji = _showEmojiPanel;
    if (_returningToKeyboard ||
        _lockedEmojiPanelHeight != null ||
        _showEmojiPanel) {
      setState(() {
        _returningToKeyboard = false;
        _lockedEmojiPanelHeight = null;
        _showEmojiPanel = false;
      });
    }
    if (wasShowingEmoji) {
      widget.onEmojiPanelChanged?.call(false);
    }
  }

  double _resolveCurrentPanelHeight() {
    return _keyboardHeightTracker.resolvePanelHeight(
      liveInset: MediaQuery.viewInsetsOf(context).bottom,
      pluginKeyboardHeight: _panelController.keyboardHeight,
      fallbackHeight: widget.emojiPanelHeight,
      safeBottom: MediaQuery.viewPaddingOf(context).bottom,
    );
  }

  double get _panelHeight =>
      _lockedEmojiPanelHeight ?? _resolveCurrentPanelHeight();

  /// 构建(或复用)EmojiStickerPanel 缓存实例,docked 与桌面悬浮弹层共用
  Widget _ensureEmojiPanelChild() {
    _emojiPanelChild ??= EmojiStickerPanel(
      // 桌面悬浮弹层:搜索走内联视图,布局按小窗收紧;
      // 面板内开 Navigator 层 sheet(表情包市场)前先收弹层
      inlineSearch: _isDesktop,
      compact: _isDesktop,
      onDismissRequested: _isDesktop ? () => _emojiPopover?.hide() : null,
      onEmojiSelected: (emoji) => _insertEmoji(emoji.name),
      // sticker markdown(含 ,30% 缩放后缀)走 cook 链路整段导入
      onStickerSelected: insertMarkdownSnippet,
      // 富编辑器的 backspace 原生处理岛/容器边界,直接复用
      onBackspace: () => _editor?.backspace(),
      initialSearch: _emojiPanelInitialSearch,
    );
    _emojiPanelInitialSearch = null;
    return _emojiPanelChild!;
  }

  Widget _buildEmojiPanel() {
    return SizedBox(height: _panelHeight, child: _ensureEmojiPanelChild());
  }

  void _insertEmoji(String name) {
    final editor = _editor;
    if (editor == null) return;
    final url = EmojiHandler().getEmojiUrl(name);
    editor.insertAtom(EmojiRun(name: name, url: url));
  }

  /// 万能插入原语:markdown 片段 → cook 链路 → 富内容块,粘贴语义并入
  /// 光标处。所有"+"菜单项(表格/公式/details/…)与链接/图片全走这条 ——
  /// 插入面 = markdown 语法面,零专用代码。cook 失败/超时降级纯文本。
  // -----------------------------------------------------------------
  // 块完成规则(回车触发 → cook → 岛)
  // -----------------------------------------------------------------

  /// 回车时判定当前位置能否收尾成一个可渲染结构;命中则替换。
  ///
  /// 判定逻辑在 [detectBlockCompletion](纯函数,单测覆盖);这里只负责
  /// 前置条件与真正的替换。返回 true = 已接管这次回车。
  bool _tryBlockCompletion() {
    final editor = _editor;
    if (editor == null || editor.hasComposing) return false;
    final sel = editor.selection;
    if (sel == null || !sel.isCollapsed) return false;
    final blocks = editor.blocks;
    final i = blocks.indexWhere((b) => b.id == sel.extent.blockId);
    if (i < 0) return false;
    final cur = blocks[i];
    if (cur is! TextBlock) return false;

    // 展开成**逻辑行**再判定。软换行(回车插段内 `\n`)之后一个块可以
    // 含多行,若仍拿整块文本去匹配 `^\*\*\*$` 这类规则必然落空 ——
    // 实测回归:开了软换行后 `***`/围栏/表格全部失灵。
    final lines = <String?>[];
    final anchors = <_LineAnchor?>[];
    List<ContainerFrame>? prevContainers;
    for (var bi = 0; bi < blocks.length; bi++) {
      final b = blocks[bi];
      if (b is! TextBlock) {
        lines.add(null); // 岛:结构不透明,回溯不跨岛
        anchors.add(null);
        prevContainers = null;
        continue;
      }
      // 容器边界哨兵：相邻块容器归属变化时阻断块补全回溯，防跨容器误吞（P1-33）。
      if (prevContainers != null && !listEquals(prevContainers, b.containers)) {
        lines.add(null);
        anchors.add(null);
      }
      prevContainers = b.containers;
      final text = b.content.text;
      var start = 0;
      while (true) {
        final nl = text.indexOf('\n', start);
        final end = nl < 0 ? text.length : nl;
        lines.add(text.substring(start, end));
        anchors.add(_LineAnchor(blockIndex: bi, start: start, end: end));
        if (nl < 0) break;
        start = nl + 1;
      }
    }

    // 光标所在的那一行,且必须在**行尾**(行中回车是换行意图,不是收尾)
    final caret = sel.extent.offset;
    final lineIndex = anchors.indexWhere(
      (a) => a != null && a.blockIndex == i && a.end == caret,
    );
    if (lineIndex < 0) return false;

    final hit = detectBlockCompletion(lines, lineIndex);
    if (hit == null) return false;
    final from = anchors[hit.from]!;
    final to = anchors[hit.to]!;
    _replaceRangeWithSnippet(
      blocks[from.blockIndex].id,
      from.start,
      blocks[to.blockIndex].id,
      to.end,
      hit.markdown,
      splitAfter: hit.splitAfter,
    );
    return true;
  }

  /// 选中 [fromBlockId]:[fromOffset] → [toBlockId]:[toOffset] 这段 →
  /// 删除 → cook 插入 [markdown] 的产物。
  ///
  /// 用**精确偏移**而不是整块:软换行之后一个块可能含多行,只该替换命中
  /// 的那几行,块里其余的行必须原样留着。
  ///
  /// [splitAfter] = 插完再分段(行内 HTML 场景:回车本意仍是换行,只是
  /// 顺手把这段渲染了)。
  void _replaceRangeWithSnippet(
    String fromBlockId,
    int fromOffset,
    String toBlockId,
    int toOffset,
    String markdown, {
    bool splitAfter = false,
  }) {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null) return;
    editor.updateSelection(
      EditorSelection(
        base: EditorPosition(blockId: fromBlockId, offset: fromOffset),
        extent: EditorPosition(blockId: toBlockId, offset: toOffset),
      ),
    );
    // 保留选区到转换完成，由统一插入事务一次替换，避免先删后异步失败。
    unawaited(() async {
      final res = await insertMarkdownSnippet(markdown);
      if (!res.inserted ||
          res.userMoved ||
          !_isSessionLive(epoch, editor)) {
        return;
      }
      if (splitAfter) {
        editor.splitBlock();
      }
    }());
  }

  Future<({bool inserted, bool userMoved})> insertMarkdownSnippet(
    String markdown, {
    InsertionBookmark? insertionBookmark,
    EditorSelection? replaceSelection,
    bool splitBeforeInsert = false,
  }) => _pastePipeline.insertMarkdownSnippet(
    markdown,
    insertionBookmark: insertionBookmark,
    replaceSelection: replaceSelection,
    splitBeforeInsert: splitBeforeInsert,
  );

  /// 用户自定义模板(MD 模式「模板」同一选择器):内容为 markdown,
  /// 经 cook 导入链富内容化插入。
  Future<void> _insertTemplate() async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null) return;
    final bookmark = InsertionBookmark(editor);
    try {
      final template = await showTemplateInsertDialog(context);
      if (template == null || !_isSessionLive(epoch, editor)) return;
      if (!bookmark.valid) return;
      await insertMarkdownSnippet(
        template.content,
        insertionBookmark: bookmark,
      );
    } finally {
      bookmark.dispose();
    }
  }

  /// 插入/施加链接:选区非空 → 隐藏文本框保护选区内富格式,直接套显式 link mark;
  /// 折叠 → 对话框输入文字+URL 后直建语义链接节点(不经 Markdown 字符串拼接,
  /// 支持 `[求助] 标题` 等含方括号文本)。
  Future<void> _insertLink() async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null) return;
    final sel = editor.selection;
    final hasRange = sel != null && !sel.isCollapsed && sel.isSingleBlock;
    final norm = editor.normalizedSelection();
    if (hasRange &&
        norm != null &&
        norm.$2.offset == norm.$1.offset + 1 &&
        _displayTextBlock(editor, norm.$1.blockId)?.content.atoms[norm.$1.offset]
            is LinkRun &&
        _linkCaret != null) {
      await _editLinkAtCaret();
      return;
    }

    final bookmark = InsertionBookmark(editor, selection: sel);
    try {
      final result = await showLinkInsertDialog(
        context,
        hideTextInput: hasRange,
      );
      if (result == null || !_isSessionLive(epoch, editor)) return;
      final text = result['text'] ?? '';
      final url = result['url'] ?? '';
      if (url.isEmpty || !isSafeSemanticUrl(url, requireValidUri: true)) return;

      if (hasRange) {
        final targetSel = bookmark.valid ? bookmark.selection : editor.selection;
        if (targetSel != null &&
            !targetSel.isCollapsed &&
            targetSel.isSingleBlock) {
          if (editor.selection != targetSel) {
            editor.updateSelection(targetSel);
          }
          editor.applyLink(url);
          return;
        }
      }
      final fragment = buildExplicitLinkSemanticFragment(text, url);
      final targetSel = bookmark.valid ? bookmark.selection : editor.selection;
      try {
        _session!.insertFragmentAtSelection(fragment, selection: targetSel);
      } on EditorDocumentRejection {
        if (mounted) {
          ToastService.showError(context.l10n.editorUploads_selectionConflict);
        }
      } on SemanticEditorUnsupported {
        if (mounted) {
          ToastService.showError(context.l10n.editorUploads_selectionConflict);
        }
      }
    } finally {
      bookmark.dispose();
    }
  }

  Future<void> _insertAiContent(AiContentBlock block) async {
    final selected = _editor?.copySelectionAsMarkdown() ?? '';
    await insertMarkdownSnippet(block.markdown(context.l10n, selected));
  }

  /// "+"插入菜单:每项 = 一段模板 markdown(经 cook 变成对应块类型)。
  /// 覆盖编辑白名单外的全部常用块 —— 验证任何类型不再需要手写语法。
  List<ComposerToolAction> _buildInsertActions() {
    final entries = <(String, String, IconData)>[
      (
        '表格',
        '| 列 1 | 列 2 |\n|---|---|\n| 内容 | 内容 |',
        Icons.table_chart_outlined,
      ),
      ('代码块', '```dart\n// 代码\n```', Icons.code_rounded),
      (
        '公式块',
        r'$$'
            '\nE=mc^2\n'
            r'$$',
        Icons.functions_rounded,
      ),
      ('分隔线', '---', Icons.horizontal_rule_rounded),
      (
        '折叠详情',
        '[details="点开看"]\n折叠内容\n[/details]',
        Icons.expand_circle_down_outlined,
      ),
      ('剧透遮罩', '[spoiler]\n剧透内容\n[/spoiler]', Icons.blur_on_rounded),
      ('引用卡', '[quote]\n引用内容\n[/quote]', Icons.format_quote_rounded),
    ];

    const aliases = [
      'table',
      'code block fence',
      'math formula',
      'divider rule',
      'details collapse',
      'spoiler',
      'quote',
    ];
    return [
      ComposerToolAction(
        group: ComposerToolGroup.insert,
        label: context.l10n.editor_aiContent,
        icon: const Icon(Icons.auto_awesome_outlined),
        searchText: 'ai content',
        run: () {},
        children: [
          for (final block in AiContentBlock.available)
            ComposerToolAction(
              group: ComposerToolGroup.insert,
              label: block.label(context.l10n),
              icon: Icon(block.icon),
              searchText: 'ai ${block.name}',
              run: () => _insertAiContent(block),
            ),
        ],
      ),
      for (var i = 0; i < entries.length; i++)
        ComposerToolAction(
          group: ComposerToolGroup.insert,
          label: entries[i].$1,
          icon: Icon(entries[i].$3),
          searchText: aliases[i],
          run: () => _runInsertAction(entries[i].$2),
        ),
      ComposerToolAction(
        group: ComposerToolGroup.insert,
        label: S.current.toolPanel_callout,
        quickLabel: '标注 Callout',
        icon: const Icon(Icons.sticky_note_2_outlined),
        searchText: 'callout',
        run: () => _runInsertAction('__callout__'),
      ),
      ComposerToolAction(
        group: ComposerToolGroup.insert,
        label: '日期时间',
        icon: const Icon(Icons.event_rounded),
        searchText: 'date time',
        run: () => _runInsertAction('__date__'),
      ),
      ComposerToolAction(
        group: ComposerToolGroup.insert,
        label: '投票',
        icon: const Icon(Icons.poll_rounded),
        searchText: 'poll vote',
        run: () => _runInsertAction('__poll__'),
      ),
      ComposerToolAction(
        group: ComposerToolGroup.insert,
        label: '加密内容',
        icon: const Icon(Icons.enhanced_encryption_rounded),
        searchText: 'encrypt',
        run: () => _runInsertAction('__encrypt__'),
      ),
      ComposerToolAction(
        group: ComposerToolGroup.insert,
        label: '上传音频',
        icon: const Icon(Icons.audiotrack_rounded),
        searchText: 'audio',
        run: () => _runInsertAction('__audio__'),
      ),
      ComposerToolAction(
        group: ComposerToolGroup.insert,
        label: '上传视频',
        icon: const Icon(Icons.videocam_outlined),
        searchText: 'video',
        run: () => _runInsertAction('__video__'),
      ),
      ComposerToolAction(
        group: ComposerToolGroup.insert,
        label: '语音消息',
        icon: const Icon(Icons.mic_rounded),
        searchText: 'voice',
        run: () => _runInsertAction('__voice__'),
      ),
      ComposerToolAction(
        group: ComposerToolGroup.insert,
        label: '上传文件',
        icon: const Icon(Icons.attach_file_rounded),
        searchText: 'file attachment',
        run: () => _runInsertAction('__file__'),
      ),
      ComposerToolAction(
        group: ComposerToolGroup.insert,
        label: '我的模板',
        icon: const Icon(Icons.assignment_outlined),
        searchText: 'template',
        run: () => _runInsertAction('__template__'),
      ),
      ComposerToolAction(
        group: ComposerToolGroup.insert,
        label: 'Markdown 片段',
        icon: const Icon(Icons.data_object_rounded),
        searchText: 'markdown snippet',
        run: () => _runInsertAction('__custom__'),
      ),
    ];
  }

  Future<void> _runInsertAction(String selected) async {
    if (!mounted) return;
    if (selected == '__custom__') {
      await _insertCustomMarkdown();
    } else if (selected == '__date__') {
      await _insertLocalDate();
    } else if (selected == '__poll__') {
      await _insertPoll();
    } else if (selected == '__encrypt__') {
      await _insertEncryptedBlock();
    } else if (selected == '__audio__' || selected == '__video__') {
      await _mediaUploads.pickAndInsertMedia(isAudio: selected == '__audio__');
    } else if (selected == '__voice__') {
      await _mediaUploads.recordAndInsertVoice();
    } else if (selected == '__file__') {
      await _mediaUploads.pickAndInsertFile();
    } else if (selected == '__callout__') {
      await _insertCallout();
    } else if (selected == '__link__') {
      await _insertLink();
    } else if (selected == '__template__') {
      await _insertTemplate();
    } else {
      await insertMarkdownSnippet(selected);
    }
  }

  /// 插入日期时间:属性对话框 → date 原子插入光标处(行内语义,
  /// 对齐官方 composer 的 modal 插入)。
  Future<void> _insertLocalDate() async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null) return;
    final run = await showLocalDateEditDialog(context);
    if (run == null || !_isSessionLive(epoch, editor)) return;
    if (editor.selection == null) {
      final last = editor.blocks.last;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: last.id, offset: last.selectionLength),
        ),
      );
    }
    editor.insertAtom(run);
  }

  /// 自由 markdown 输入(兜底:poll/policy/iframe 等任意语法都能进来,
  /// 走 cook 后所见即所得 —— 相当于局部源码模式)。
  Future<void> _insertCustomMarkdown() async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null) return;
    final text = await _showMarkdownDialog(
      title: '插入 Markdown 片段',
      confirmLabel: '插入',
    );
    if (text == null || text.trim().isEmpty || !_isSessionLive(epoch, editor)) {
      return;
    }
    await insertMarkdownSnippet(text);
  }

  /// 该孤岛节点是否支持原地编辑（表格 / 普通代码块 / 公式 / Mermaid / HTML）。
  bool _supportsInlineIslandEdit(BlockNode node) =>
      isPreviewSourceIslandNode(node) ||
      node is TableNode ||
      (node is CodeBlockNode && node.language != 'mermaid');

  /// 孤岛子编辑态退出、删块或切换组件形态后将焦点归还主编辑器，
  /// 并在帧后仅针对悬空/落入路由 FocusScope 的焦点兜底拉回，避免掉入焦点黑洞。
  void _restoreFocusToEditorAfterIslandExit() {
    if (!mounted || _disposing) return;
    _editorFocus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _disposing) return;
      final primary = FocusManager.instance.primaryFocus;
      if (primary == null || primary is FocusScopeNode) {
        _editorFocus.requestFocus();
      }
    });
  }

  /// 当前选区正好整个覆盖一个岛 → 触发岛编辑。返回 true = 已接管。
  ///
  /// 支持原地编辑的岛（表格 / 普通代码块 / 公式 / Mermaid / HTML）直接通过
  /// [EditorState.requestIslandEdit] 原地进入编辑态，其余岛维持通用编辑通道。
  bool _tryEditSelectedIsland() {
    final editor = _editor;
    if (editor == null) return false;
    final sel = editor.selection;
    if (sel == null || sel.base.blockId != sel.extent.blockId) return false;
    final block = editor.blockById(sel.base.blockId);
    if (block is! IslandBlock) return false;
    if (_supportsInlineIslandEdit(block.node)) {
      editor.requestIslandEdit(block.id);
      return true;
    }
    _editIsland(block);
    return true;
  }

  /// 安全提取单个岛的 Markdown 源码（纯只读，不修改选区，可在 build 期间调用）。
  String _extractIslandSource(IslandBlock island) {
    final exported = _session?.exportObjectMarkdown(
      EditorBlockTarget(island.id),
    );
    if (exported != null) return exported;
    final editor = _editor;
    if (editor != null) {
      return editor.exportMarkdown(fragment: [island]);
    }
    return serializeIslandNode(island.node);
  }

  /// 复杂岛（公式 / Mermaid / HTML）原地源码编辑异步提交回调：
  /// - 空白提交 → 原子删除该岛；
  /// - 未变更 → 直接返回 true 切回预览态；
  /// - 有效源码 → 经语义导入原子替换该岛（带 epoch + identical 防御）。
  Future<bool> _onPreviewSourceCommit(IslandBlock island, String source) async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null || !identical(editor.blockById(island.id), island)) {
      return false;
    }
    final islandSelection = EditorSelection(
      base: EditorPosition(blockId: island.id, offset: 0),
      extent: EditorPosition(blockId: island.id, offset: 1),
    );
    if (source.trim().isEmpty) {
      editor.runAtomicEdit(() {
        editor.updateSelection(islandSelection);
        editor.deleteSelection();
      });
      _restoreFocusToEditorAfterIslandExit();
      return true;
    }
    final previous = _extractIslandSource(island);
    if (source == previous) {
      _restoreFocusToEditorAfterIslandExit();
      return true;
    }
    final fragment = (await _semanticCodec.import(source)).document;
    if (!mounted ||
        !_isSessionLive(epoch, editor) ||
        !identical(editor.blockById(island.id), island) ||
        fragment == null ||
        fragment.content.isEmpty) {
      return false;
    }
    try {
      if (fragment.content.length == 1 &&
          _session!.replaceBlockWithNode(
            island.id,
            fragment.content.single,
            recordHistory: true,
          )) {
        _restoreFocusToEditorAfterIslandExit();
        return true;
      }
      _session!.insertFragmentAtSelection(fragment, selection: islandSelection);
      _restoreFocusToEditorAfterIslandExit();
      return true;
    } on EditorDocumentRejection {
      return false;
    } on SemanticEditorUnsupported {
      return false;
    }
  }

  Future<void> _editIsland(IslandBlock island, {bool preview = false}) async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null) return;

    final media = island.node;
    if (preview && media is VideoNode && media.livePhoto && media.poster != null) {
      await LivePhoto.openViewer(
        context,
        poster: media.poster!,
        motion: media.src,
      );
      return;
    }

    if (_supportsInlineIslandEdit(island.node)) {
      editor.requestIslandEdit(island.id);
      return;
    }

    final islandSelection = EditorSelection(
      base: EditorPosition(blockId: island.id, offset: 0),
      extent: EditorPosition(blockId: island.id, offset: 1),
    );
    final source = _extractIslandSource(island);

    // poll 岛优先走表单编辑(创建同款构建器,BBCode 反解析预填);
    // 解析不了(嵌套块/ranked_choice 等表单不建模)回退源码编辑
    if (island.node is PollNode) {
      final spec = PollSpec.tryParse(source);
      if (spec != null) {
        final edited = await showPollBuilderDialog(context, initial: spec);
        if (edited == null || !_isSessionLive(epoch, editor)) return;
        final markdown = edited.toBBCode();
        if (markdown == source) return; // 没改
        final fragment = (await _semanticCodec.import(markdown)).document;
        if (fragment == null ||
            !_isSessionLive(epoch, editor) ||
            !identical(editor.blockById(island.id), island)) {
          return;
        }
        _session!.insertFragmentAtSelection(
          fragment,
          selection: islandSelection,
        );
        return;
      }
    }

    final text = await _showMarkdownDialog(
      title: '编辑源码',
      confirmLabel: '应用',
      initialText: source,
    );
    if (text == null ||
        !_isSessionLive(epoch, editor) ||
        !identical(editor.blockById(island.id), island)) {
      return;
    }
    if (text.trim().isEmpty) {
      editor.updateSelection(islandSelection);
      editor.deleteSelection();
      return;
    }
    if (text == source) return; // 没改
    final fragment = (await _semanticCodec.import(text)).document;
    if (!_isSessionLive(epoch, editor) ||
        !identical(editor.blockById(island.id), island)) {
      return;
    }
    if (fragment == null) {
      // cook 不可用:不动原岛(比替换成纯文本更安全)
      return;
    }
    _session!.insertFragmentAtSelection(fragment, selection: islandSelection);
  }

  /// 表格 cell 原位编辑确认:新表格 markdown → cook → 替换岛。
  final Map<String, int> _tableEditVersions = {};
  final _tableContext = ValueNotifier<EditorTableContext?>(null);

  void _applyTableContext(EditorTableContext? value) {
    if (!mounted) return;
    final previous = _tableContext.value;
    if (previous?.tableId == value?.tableId &&
        previous?.cell == value?.cell &&
        previous?.revision == value?.revision &&
        previous?.busy == value?.busy &&
        previous?.columnAlignment == value?.columnAlignment &&
        previous?.rows == value?.rows &&
        previous?.columns == value?.columns &&
        previous?.rowHasContent == value?.rowHasContent &&
        previous?.columnHasContent == value?.columnHasContent) {
      return;
    }
    _tableContext.value = value;
    if (value != null) {
      if (_isDesktop) {
        _toolsAnchor.dismiss();
      } else {
        _toolbarCoordinator.clearToolbar(owner: _linkToolbarOwner);
      }
    }
    _syncSelectionFormatBar();
    if (value == null && _toolsAnchor.preservesKeyboard) {
      _toolsAnchor.collapse();
    }
  }

  void _updateTableContext(EditorTableContext? value) {
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _applyTableContext(value);
      });
      return;
    }
    _applyTableContext(value);
  }

  Future<void> _showTableStructureMenu(
    String tableId,
    bool row,
    Rect anchor,
  ) async {
    final target = _tableContext.value;
    if (target == null || target.tableId != tableId) return;
    final releaseChrome = ComposerChromeScope.maybeOf(context)?.hold();
    try {
      await showComposerAnchoredPanel<void>(
        context: context,
        globalAnchor: anchor,
        requestFocus: false,
        width: 300,
        maxHeight: 360,
        builder: (menuContext) => ComposerTablePanel(
          contextListenable: _tableContext,
          row: row,
          target: target,
          onClose: () => Navigator.of(menuContext).pop(),
        ),
      );
    } finally {
      releaseChrome?.call();
    }
  }

  void _tableExtentChanged() {
    if (mounted) setState(() {});
  }

  Future<bool> _onTableEdited(IslandBlock island, String markdown) async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null) return false;
    final version = (_tableEditVersions[island.id] ?? 0) + 1;
    _tableEditVersions[island.id] = version;
    SemanticNode? fragment;
    try {
      fragment = (await _semanticCodec.import(markdown)).document;
    } catch (_) {
      return false;
    }
    if (!mounted ||
        !_isSessionLive(epoch, editor) ||
        _tableEditVersions[island.id] != version ||
        fragment == null) {
      return false;
    }
    final current = editor.blockById(island.id);
    // 撤销/删除/外部替换已改变表格时，迟到的转换结果不得复活旧内容。
    if (current is! IslandBlock || !identical(current.node, island.node)) {
      return false;
    }
    final old = current.node;
    if (old is! TableNode) return false;
    // 仅提取新单元格内容，并回填原表 rowSourceIds / cell.sourceId / isHeader /
    // alignment，防止非首块表格因独立 import 产生 semantic_0/* 来源错位而拒编。
    final tables = SemanticEditorProjection.project(fragment).blocks
        .whereType<IslandBlock>()
        .where((block) => block.node is TableNode);
    if (tables.length != 1) return false;
    final table = tables.single.node as TableNode;
    if (table.rows.isEmpty || table.columnCount <= 0) {
      return false;
    }
    // 兼容粘贴 TSV/Markdown 扩表：原范围内单元格保留原 sourceId/alignment/isHeader，
    // 新增行/列不伪造 sourceId（交由语义层新建节点），并继承原表头与已有列对齐。
    TextAlign? columnAlignment(int col) {
      if (col >= old.columnCount) return null;
      for (final row in old.rows) {
        if (col < row.length && row[col].alignment != null) {
          return row[col].alignment;
        }
      }
      return null;
    }

    final mergedRowSourceIds = old.rowSourceIds.isEmpty
        ? const <String?>[]
        : <String?>[
            for (var r = 0; r < table.rows.length; r++)
              r < old.rowSourceIds.length ? old.rowSourceIds[r] : null,
          ];
    final mergedRows = <List<TableCellData>>[
      for (var r = 0; r < table.rows.length; r++)
        [
          for (var c = 0; c < table.rows[r].length; c++)
            if (r < old.rows.length && c < old.rows[r].length)
              TableCellData(
                sourceId: old.rows[r][c].sourceId,
                alignment: old.rows[r][c].alignment,
                isHeader: old.rows[r][c].isHeader,
                children: table.rows[r][c].children,
              )
            else
              TableCellData(
                sourceId: null,
                alignment: columnAlignment(c) ?? table.rows[r][c].alignment,
                isHeader: r < old.rows.length
                    ? (old.rows[r].isNotEmpty
                          ? old.rows[r].first.isHeader
                          : (r == 0 && old.hasHeader))
                    : false,
                children: table.rows[r][c].children,
              ),
        ],
    ];
    final nextColumnCount = table.rows.fold<int>(
      table.columnCount,
      (maxCol, row) => max(maxCol, row.length),
    );
    try {
      editor.updateIslandNode(
        island.id,
        TableNode(
          id: old.id,
          rows: mergedRows,
          rowSourceIds: mergedRowSourceIds,
          columnCount: nextColumnCount,
          hasHeader: old.hasHeader,
          textAlign: old.textAlign,
        ),
      );
      return true;
    } on EditorDocumentRejection {
      if (mounted) {
        ToastService.showError(context.l10n.editor.table_changed);
      }
      return false;
    }
  }

  /// 代码块岛内编辑提交:结构化节点原位形变,不经 cook(fence 冲突由
  /// 序列化器处理:内容含 ``` 自动升 ````)。
  void _onCodeBlockEdited(IslandBlock island, String code, String? language) {
    final editor = _editor;
    if (editor == null || island.node is! CodeBlockNode) return;
    final nextNode = CodeBlockNode(
      id: island.node.id,
      code: code,
      language: language,
      aiGenerated: (island.node as CodeBlockNode).aiGenerated,
      rawHtml: (island.node as CodeBlockNode).rawHtml,
      rawMarkdown: (island.node as CodeBlockNode).rawMarkdown,
    );
    editor.updateIslandNode(island.id, nextNode);
    // 普通代码块切为 mermaid 等双态预览块时，原 EditorCodeBlock 会卸载；
    // 兜底把焦点归还主编辑器，避免掉入 _ModalScopeState 焦点黑洞。
    if (isPreviewSourceIslandNode(nextNode)) {
      _restoreFocusToEditorAfterIslandExit();
    }
  }

  // -----------------------------------------------------------------
  // 链接工具条（桌面端正文悬浮 + Tab/方向键漫游；移动端经协调器原地替换底部主工具栏）
  // -----------------------------------------------------------------

  LinkCaretInfo? _linkCaret;
  String? _dismissedLinkRangeKey;
  final _linkToolbarSlot = ComposerOverlaySlot();

  static String? _linkCaretKey(LinkCaretInfo? info) {
    if (info == null) return null;
    return '${info.blockId}:${info.start}:${info.end}:${info.href ?? ''}';
  }

  /// 显式关闭链接工具条（用户按 Esc / 失焦离开浮条 / 转换完成 / 会话切换时无条件关闭）。
  void _dismissLinkToolbar() {
    _linkCaret = null;
    _loadingLinkPreview = false;
    _dismissedLinkRangeKey = null;
    _linkToolbarSlot.dismiss();
    _toolbarCoordinator.unregisterDesktopFocusScope(
      owner: _linkToolbarOwner,
      scope: _linkToolbarFocus,
    );
    _toolbarCoordinator.clearToolbar(owner: _linkToolbarOwner);
    _syncSelectionFormatBar();
  }

  void _onLinkCaret(LinkCaretInfo? info) {
    if (info == null) {
      // 桌面端焦点正停留在链接浮条内（如 Tab 切入浮条后内核因主编辑器失焦上报 null）：
      // 保持浮条可见，绝不误拆；待焦点离开浮条时由 _onContextToolbarFocusChanged 统一关闭。
      if (_isDesktop &&
          _linkToolbarFocus.hasFocus &&
          _linkCaret != null &&
          _linkCaretAlive(_linkCaret!)) {
        return;
      }
      _dismissLinkToolbar();
      return;
    }
    _linkCaret = info;
    if (!_isDesktop) {
      // 移动端绝不在正文上方叠悬浮链接条，改由协调器原地替换底部主工具栏。
      _linkToolbarSlot.dismiss();
      final key = _linkCaretKey(info);
      if (_dismissedLinkRangeKey != null && _dismissedLinkRangeKey != key) {
        _dismissedLinkRangeKey = null;
      }
      if (_dismissedLinkRangeKey == key) return;
      _toolbarCoordinator.replaceToolbar(
        _buildMobileLinkToolbarSpec(),
        owner: _linkToolbarOwner,
      );
      return;
    }
    _toolbarCoordinator.registerDesktopFocusScope(
      _linkToolbarFocus,
      owner: _linkToolbarOwner,
    );
    if (!_linkToolbarSlot.isShowing) {
      _showLinkToolbar();
    } else {
      _linkToolbarSlot.markNeedsBuild();
    }
    _syncSelectionFormatBar();
  }

  /// 构建移动端链接/行内 Onebox 原地替换底部工具栏规格（最左侧由外壳固定 `<` 返回键）。
  ComposerReplacedToolbarSpec _buildMobileLinkToolbarSpec() {
    return ComposerReplacedToolbarSpec(
      id: 'link',
      backTooltip: S.current.common_back,
      onBack: () {
        _dismissedLinkRangeKey = _linkCaretKey(_linkCaret);
      },
      builder: (toolbarContext) {
        final info = _linkCaret;
        if (info == null || !_linkCaretAlive(info)) {
          return const SizedBox.shrink();
        }
        final scheme = Theme.of(toolbarContext).colorScheme;
        final href = info.href ?? '';
        final isOneboxInline = _isOneboxInlineCaret(info);
        final isAutoLink = !isOneboxInline && _isAutoLinkCaret(info);
        final showUnlink = !isAutoLink && !isOneboxInline;
        final showRemovePreview = isOneboxInline;
        final foldedRange = _editor == null
            ? null
            : _foldedLinkCaretRange(_editor!, info);
        final showPreview =
            isAutoLink &&
            _editor != null &&
            foldedRange != null &&
            _oneboxController.canShowLinkPreview(
              _editor!,
              blockId: info.blockId,
              start: foldedRange.start,
              end: foldedRange.end,
              href: href,
              isAutoOrAngleLink: true,
            );
        final canVisit = isVisitableLinkUrl(href);
        final showVisitLabel = !isAutoLink;
        final label = _formatLinkToolbarLabel(href);

        Widget iconAction(
          IconData icon,
          String tooltip,
          VoidCallback? onPressed,
        ) => IconButton(
          tooltip: tooltip,
          onPressed: onPressed,
          icon: Icon(icon, size: 19),
        );

        final actions = <Widget>[
          iconAction(Icons.edit_rounded, '编辑链接', _editLinkAtCaret),
          iconAction(Icons.copy_rounded, '复制链接', () {
            Clipboard.setData(ClipboardData(text: href));
            ScaffoldMessenger.maybeOf(context)?.showSnackBar(
              const SnackBar(
                content: Text('链接已复制'),
                duration: Duration(seconds: 1),
              ),
            );
          }),
          if (showUnlink)
            iconAction(Icons.link_off_rounded, '移除链接', _unlinkAtCaret),
          if (showRemovePreview)
            iconAction(
              Icons.close_fullscreen_rounded,
              '移除预览',
              _demoteInlineOneboxAtCaret,
            ),
          if (showPreview)
            _loadingLinkPreview
                ? Tooltip(
                    message: '加载预览',
                    child: SizedBox(
                      width: 38,
                      height: 36,
                      child: Center(
                        child: SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: scheme.primary,
                          ),
                        ),
                      ),
                    ),
                  )
                : iconAction(
                    Icons.expand_rounded,
                    '加载预览',
                    _convertLinkToPreview,
                  ),
        ];

        return FadingEdgeScrollView(
          fadeLeft: false,
          fadeRight: true,
          fadePixels: 12,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              key: const ValueKey('mobile-link-context-toolbar'),
              mainAxisSize: MainAxisSize.min,
              children: [
                ...actions,
                if (actions.isNotEmpty && canVisit)
                  const ComposerToolbarDivider(
                    key: ValueKey('link-toolbar-divider'),
                  ),
                if (canVisit)
                  showVisitLabel
                      ? Tooltip(
                          message: '访问链接',
                          child: TextButton.icon(
                            onPressed: () =>
                                launchContentLink(context, href),
                            style: TextButton.styleFrom(
                              foregroundColor: scheme.primary,
                              minimumSize: const Size(38, 36),
                              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              shape: RoundedSuperellipseBorder(
                                borderRadius: toolbarContext.shapes
                                    .borderRadius(10),
                              ),
                            ),
                            icon: const Icon(Icons.open_in_new_rounded, size: 16),
                            label: ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 140),
                              child: Text(
                                label,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                          ),
                        )
                      : IconButton(
                          tooltip: '访问链接',
                          onPressed: () =>
                              launchContentLink(context, href),
                          style: composerToolButtonStyle(toolbarContext)
                              .copyWith(
                                foregroundColor: WidgetStatePropertyAll(
                                  scheme.primary,
                                ),
                              ),
                          icon: const Icon(Icons.open_in_new_rounded, size: 18),
                        ),
              ],
            ),
          ),
        );
      },
    );
  }

  /// 缩略链接地址标签（剥离站内 origin、mailto: 与 https:// 前缀）。
  String _formatLinkToolbarLabel(String href) {
    var label = href;
    final origin = UrlHelper.resolveUrl('');
    if (origin.isNotEmpty && label.startsWith(origin)) {
      label = label.substring(origin.length);
      if (label.isEmpty) label = '/';
    }
    return label.replaceFirst(RegExp(r'^(mailto:|https://)'), '');
  }

  // -----------------------------------------------------------------
  // 桌面端轻量选区悬浮格式气泡条（移动端恒不显示；有其他浮层时自动让路）
  // -----------------------------------------------------------------

  bool get _shouldSuppressSelectionFormatBar =>
      !_isDesktop ||
      _editor == null ||
      _autocomplete.hasActiveOverlay ||
      _linkToolbarSlot.isShowing ||
      _isInlineAltEditorOpen ||
      _objectSelection.hasObjectSelection ||
      _objectSelection.menuOpen ||
      _toolsOpen ||
      _showEmojiPanel ||
      (_emojiPopover?.isOpen ?? false) ||
      _tableContext.value != null;

  void _onDesktopSelectionFormatBarChanged(
    ({EditorSelection selection, Rect boundsGlobal})? info,
  ) {
    if (!_isDesktop) {
      _dismissSelectionFormatBar();
      return;
    }
    _selectionFormatBarInfo = info;
    _syncSelectionFormatBar();
  }

  void _dismissSelectionFormatBar() {
    _selectionFormatBarInfo = null;
    _selectionFormatBarSlot.dismiss();
  }

  void _syncSelectionFormatBar() {
    final info = _selectionFormatBarInfo;
    final editor = _editor;
    if (info == null ||
        editor == null ||
        _shouldSuppressSelectionFormatBar ||
        info.selection.isCollapsed) {
      _selectionFormatBarSlot.dismiss();
      return;
    }
    if (!_selectionFormatBarSlot.isShowing) {
      _showSelectionFormatBar();
    } else {
      _selectionFormatBarSlot.markNeedsBuild();
    }
  }

  void _showSelectionFormatBar() {
    _selectionFormatBarSlot.show(context, (overlayContext) {
      final info = _selectionFormatBarInfo;
      final editor = _editor;
      if (info == null ||
          editor == null ||
          _shouldSuppressSelectionFormatBar ||
          info.selection.isCollapsed) {
        return const SizedBox.shrink();
      }
      final layout = computeSelectionFormatBarLayout(
        screenSize: MediaQuery.sizeOf(overlayContext),
        viewPadding: MediaQuery.viewPaddingOf(overlayContext),
        viewInsets: MediaQuery.viewInsetsOf(overlayContext),
        boundsGlobal: info.boundsGlobal,
      );
      return Positioned(
        left: layout.left,
        right: layout.right,
        top: layout.top,
        child: Align(
          alignment: Alignment(layout.alignX, 0),
          child: LocalEscapeGuard(
            canHandle: () => _selectionFormatBarSlot.isShowing,
            child: ComposerSelectionFormatBar(
              editor: editor,
              onInsertLink: () {
                _dismissSelectionFormatBar();
                _insertLink();
              },
              onAfterAction: () => _selectionFormatBarSlot.markNeedsBuild(),
            ),
          ),
        ),
      );
    });
  }

  /// 将对象选中状态同步到协调器（移动端纳入归属锁替换；桌面端登记浮条焦点域并避让选区气泡条）。
  void _onObjectSelectionChangedForToolbar() {
    if (_disposing || !mounted) return;
    final selection = _objectSelection.value;
    if (_isDesktop) {
      if (selection != null) {
        _toolbarCoordinator.registerDesktopFocusScope(
          _objectToolbarFocus,
          owner: _objectToolbarOwner,
        );
      } else {
        _toolbarCoordinator.unregisterDesktopFocusScope(
          owner: _objectToolbarOwner,
          scope: _objectToolbarFocus,
        );
      }
    } else {
      if (selection != null) {
        _toolbarCoordinator.replaceToolbar(
          ComposerReplacedToolbarSpec(
            id: 'object',
            showBackButton: true,
            backTooltip: context.l10n.editor_exitSelection,
            onBack: selection.dismiss,
            builder: (_) => ComposerObjectToolbar(
              menuAnchorKey: _objectToolbarKey,
              selection: selection,
              showDismissButton: false,
            ),
          ),
          owner: _objectToolbarOwner,
        );
      } else {
        _toolbarCoordinator.clearToolbar(owner: _objectToolbarOwner);
      }
    }
    _syncSelectionFormatBar();
  }

  /// 读取文本块当前展示态快照（IR 活跃块返回源坐标系视图，其余返回 L1 权威块）。
  TextBlock? _displayTextBlock(EditorState editor, String blockId) {
    final raw = editor.textBlockById(blockId);
    return raw == null ? null : editor.displayBlockFor(raw);
  }

  /// 将 [LinkCaretInfo] 的展示/源坐标系区间折算回 L1 折叠坐标系（供语义与 Onebox 接口消费）。
  ({int start, int end}) _foldedLinkCaretRange(
    EditorState editor,
    LinkCaretInfo info,
  ) {
    final start = editor
        .toFoldedPosition(
          EditorPosition(blockId: info.blockId, offset: info.start),
        )
        .offset;
    final end = editor
        .toFoldedPosition(
          EditorPosition(blockId: info.blockId, offset: info.end),
        )
        .offset;
    return (start: start, end: end);
  }

  /// 判断光标/原子选区是否落在行内预览卡片 `onebox_inline` 上。
  bool _isOneboxInlineCaret(LinkCaretInfo info) {
    final editor = _editor;
    if (editor == null) return false;
    final block = _displayTextBlock(editor, info.blockId);
    if (block == null || info.end != info.start + 1) return false;
    final atom = block.content.atoms[info.start];
    return atom is LinkRun && atom.isOneboxLink;
  }

  /// 判断光标所在链接是否为自动链接（裸链 `linkify` 或尖括号 `<url>` `autolink`）。
  bool _isAutoLinkCaret(LinkCaretInfo info) {
    final editor = _editor;
    if (editor == null) return false;
    final block = _displayTextBlock(editor, info.blockId);
    if (block == null) return false;
    final atom = block.content.atoms[info.start];
    if (atom is LinkRun && info.end == info.start + 1) {
      if (atom.isAttachment || atom.isOneboxLink) return false;
      return atom.editorAngleLink || atom.editorLinkSource?.isAutoLink == true;
    }
    for (final m in block.content.marks) {
      if (m.kind == MarkKind.link &&
          m.start <= info.start &&
          info.end <= m.end) {
        if (m.isAutoLink == true) return true;
        if (m.isAutoLink == false) return false;
        return block.content.isSelfLabelledLink(m);
      }
    }
    return false;
  }

  /// 浮层重建帧的陈旧 info 防御:块还在、区间仍在文本内才算活着
  /// (编辑/删除进行中先隐藏,帧后新 info 到达再现)。
  bool _linkCaretAlive(LinkCaretInfo info) {
    final editor = _editor;
    if (editor == null) return false;
    final block = _displayTextBlock(editor, info.blockId);
    if (block == null) return false;
    return info.start >= 0 &&
        info.end <= block.content.length &&
        info.start <= info.end;
  }

  void _showLinkToolbar() {
    _linkToolbarSlot.show(context, (context) {
      final info = _linkCaret;
      if (info == null || !_linkCaretAlive(info)) {
        return const SizedBox.shrink();
      }
      final scheme = Theme.of(context).colorScheme;
      final href = info.href ?? '';
      final isOneboxInline = _isOneboxInlineCaret(info);
      final isAutoLink = !isOneboxInline && _isAutoLinkCaret(info);
      final showUnlink = !isAutoLink && !isOneboxInline;
      final showRemovePreview = isOneboxInline;
      final foldedRange = _editor == null
          ? null
          : _foldedLinkCaretRange(_editor!, info);
      final showPreview =
          isAutoLink &&
          _editor != null &&
          foldedRange != null &&
          _oneboxController.canShowLinkPreview(
            _editor!,
            blockId: info.blockId,
            start: foldedRange.start,
            end: foldedRange.end,
            href: href,
            isAutoOrAngleLink: true,
          );
      final canVisit = isVisitableLinkUrl(href);
      final showVisitLabel = !isAutoLink;

      // href 缩略标签(显式链接及行内预览显示:剥站内 origin / mailto / https 前缀)
      final label = _formatLinkToolbarLabel(href);

      Widget btn(IconData icon, String tooltip, VoidCallback? onTap) => Tooltip(
        message: tooltip,
        // 桌面 hover 即弹提示 + 条重定位时残影叠字:加等待窗
        waitDuration: const Duration(milliseconds: 600),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
          child: Padding(
            padding: const EdgeInsets.all(8),
            child: Icon(icon, size: 17, color: scheme.onSurfaceVariant),
          ),
        ),
      );

      final leftButtons = <Widget>[
        btn(Icons.edit_rounded, '编辑链接', _editLinkAtCaret),
        btn(Icons.copy_rounded, '复制链接', () {
          Clipboard.setData(ClipboardData(text: href));
          ScaffoldMessenger.maybeOf(this.context)?.showSnackBar(
            const SnackBar(
              content: Text('链接已复制'),
              duration: Duration(seconds: 1),
            ),
          );
        }),
        if (showUnlink) btn(Icons.link_off_rounded, '移除链接', _unlinkAtCaret),
        if (showRemovePreview)
          btn(
            Icons.close_fullscreen_rounded,
            '移除预览',
            _demoteInlineOneboxAtCaret,
          ),
        if (showPreview)
          _loadingLinkPreview
              ? Tooltip(
                  message: '加载预览',
                  waitDuration: const Duration(milliseconds: 600),
                  child: Padding(
                    padding: const EdgeInsets.all(9),
                    child: SizedBox(
                      width: 15,
                      height: 15,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: scheme.primary,
                      ),
                    ),
                  ),
                )
              : btn(Icons.expand_rounded, '加载预览', _convertLinkToPreview),
      ];

      const barH = 40.0;
      final layout = computeLinkToolbarLayout(
        screenSize: MediaQuery.sizeOf(context),
        viewPadding: MediaQuery.viewPaddingOf(context),
        viewInsets: MediaQuery.viewInsetsOf(context),
        rangeGlobal: info.rangeGlobal,
        barHeight: barH,
      );

      return Positioned(
        left: layout.left,
        right: layout.right,
        top: layout.top,
        child: Align(
          alignment: Alignment(layout.alignX, 0),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              LocalEscapeGuard(
                canHandle: () => _linkToolbarSlot.isShowing,
                child: RovingToolbarFocusScope(
                  node: _linkToolbarFocus,
                  enabled: _isDesktop,
                  onReturnToEditor: () => _editorFocus.requestFocus(),
                  onEscape: () {
                    _dismissLinkToolbar();
                    _editorFocus.requestFocus();
                  },
                  child: ComposerFloatingPanel(
                    maxHeight: barH + 4,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ...leftButtons,
                        if (leftButtons.isNotEmpty && canVisit)
                          Container(
                            key: const ValueKey('link-toolbar-divider'),
                            width: 1,
                            height: 20,
                            color: scheme.outlineVariant.withValues(
                              alpha: Theme.of(context).brightness ==
                                      Brightness.dark
                                  ? 0.68
                                  : 0.5,
                            ),
                          ),
                        if (canVisit)
                          Tooltip(
                            message: '访问链接',
                            waitDuration: const Duration(milliseconds: 600),
                            child: InkWell(
                              onTap: () =>
                                  launchContentLink(this.context, href),
                              customBorder: RoundedSuperellipseBorder(
                                borderRadius: context.shapes.borderRadius(8),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 8,
                                  vertical: 8,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Icons.open_in_new_rounded,
                                      size: 15,
                                      color: scheme.primary,
                                    ),
                                    if (showVisitLabel) ...[
                                      const SizedBox(width: 5),
                                      ConstrainedBox(
                                        constraints: const BoxConstraints(
                                          maxWidth: 150,
                                        ),
                                        child: Text(
                                          label,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 12,
                                            color: scheme.primary,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      );
    });
  }

  /// 编辑链接:预填当前文字+href。
  /// - 若仅改 URL 未改文字，原位调用 `applyLink` 更新 `href`，保留区间内加粗/斜体等富格式；
  /// - 若同时修改文字，直建语义链接节点替换（支持含方括号文本）。
  Future<void> _editLinkAtCaret() async {
    final epoch = _sessionEpoch;
    final info = _linkCaret;
    final editor = _editor;
    if (info == null || editor == null || !_linkCaretAlive(info)) {
      return;
    }
    final result = await showLinkInsertDialog(
      context,
      initialText: info.text,
      initialUrl: info.href,
      editing: true,
    );
    if (result == null ||
        !_isSessionLive(epoch, editor) ||
        !_linkCaretAlive(info)) {
      return;
    }
    final url = result['url'] ?? '';
    if (url.isEmpty || !isSafeSemanticUrl(url, requireValidUri: true)) return;
    final text = (result['text'] ?? '').trim();
    if (editor.editLinkAtomAt(
      info.blockId,
      info.start,
      text: text.isEmpty ? url : text,
      href: url,
    )) {
      return;
    }
    final targetSel = EditorSelection(
      base: EditorPosition(blockId: info.blockId, offset: info.start),
      extent: EditorPosition(blockId: info.blockId, offset: info.end),
    );
    // 仅改 URL 未改文字 → 原位套新 href，无损保留内部加粗/斜体等富格式
    if (text.isEmpty || text == info.text.trim()) {
      editor.updateSelection(targetSel);
      editor.applyLink(url);
      final updatedLen =
          _displayTextBlock(editor, info.blockId)?.content.length ?? 0;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(
            blockId: info.blockId,
            offset: info.end.clamp(0, updatedLen),
          ),
        ),
      );
      return;
    }
    final fragment = buildExplicitLinkSemanticFragment(text, url);
    try {
      _session!.insertFragmentAtSelection(fragment, selection: targetSel);
    } on EditorDocumentRejection {
      if (mounted) {
        ToastService.showError(context.l10n.editorUploads_selectionConflict);
      }
    } on SemanticEditorUnsupported {
      if (mounted) {
        ToastService.showError(context.l10n.editorUploads_selectionConflict);
      }
    }
  }

  /// 取消链接:对链接区间 removeLink(文字保留)。
  void _unlinkAtCaret() {
    final info = _linkCaret;
    final editor = _editor;
    if (info == null || editor == null || !_linkCaretAlive(info)) {
      return;
    }
    editor.updateSelection(
      EditorSelection(
        base: EditorPosition(blockId: info.blockId, offset: info.start),
        extent: EditorPosition(blockId: info.blockId, offset: info.end),
      ),
    );
    editor.removeLink();
    // 光标落链接尾(collapsed),工具条随 onLinkCaret(null) 自动收
    final updatedLen =
        _displayTextBlock(editor, info.blockId)?.content.length ?? 0;
    editor.updateSelection(
      EditorSelection.collapsed(
        EditorPosition(
          blockId: info.blockId,
          offset: info.end.clamp(0, updatedLen),
        ),
      ),
    );
  }

  /// 行内预览 `onebox_inline` 移除预览：降级为尖括号自动链接 `<url>`，保留外层 marks。
  void _demoteInlineOneboxAtCaret() {
    final session = _session;
    final info = _linkCaret;
    final editor = _editor;
    if (session == null ||
        info == null ||
        editor == null ||
        !_linkCaretAlive(info) ||
        !_isOneboxInlineCaret(info)) {
      return;
    }
    final href = info.href?.trim() ?? '';
    if (href.isEmpty) return;
    final normalized =
        href.startsWith('/') ||
            RegExp(r'^[a-zA-Z][a-zA-Z0-9+.-]*:').hasMatch(href)
        ? href
        : 'https://$href';
    final foldedAtomOffset = editor
        .toFoldedPosition(
          EditorPosition(blockId: info.blockId, offset: info.start),
        )
        .offset;
    if (session.demoteInlineOneboxToLink(
      blockId: info.blockId,
      atomOffset: foldedAtomOffset,
      url: normalized,
      autolink: true,
      recordHistory: true,
    )) {
      _dismissLinkToolbar();
    }
  }

  /// 加载预览(对齐 Discourse `link-toolbar.js` + `onebox.js`):
  /// 走 [ComposerOneboxController.forceLoadPreview] 校验配额、跳过失败缓存并 `refresh: true` 强拉，
  /// 成功转为块级 `onebox`（文末自动补空段）或行内 `onebox_inline`，失败/超限保原链并弹提示。
  Future<void> _convertLinkToPreview() async {
    if (_loadingLinkPreview) return;
    final epoch = _sessionEpoch;
    final session = _session;
    final info = _linkCaret;
    final editor = _editor;
    if (session == null ||
        info == null ||
        editor == null ||
        !_linkCaretAlive(info)) {
      return;
    }
    final href = info.href;
    if (href == null || href.isEmpty) return;
    _loadingLinkPreview = true;
    _linkToolbarSlot.markNeedsBuild();
    _toolbarCoordinator.notifyToolbarChanged(owner: _linkToolbarOwner);
    final foldedRange = _foldedLinkCaretRange(editor, info);
    try {
      final result = await _oneboxController.forceLoadPreview(
        session: session,
        editor: editor,
        sessionEpoch: epoch,
        isSessionLive: () => _isSessionLive(epoch, editor),
        blockId: info.blockId,
        start: foldedRange.start,
        end: foldedRange.end,
        href: href,
      );
      if (!mounted || !_isSessionLive(epoch, editor)) return;
      switch (result) {
        case OneboxLoadResult.loaded:
          _dismissLinkToolbar();
        case OneboxLoadResult.limitReached:
          ToastService.showError(context.l10n.editor_linkPreviewLimitReached);
        case OneboxLoadResult.failed:
          ToastService.showError(context.l10n.editor_linkPreviewFailed);
        case OneboxLoadResult.cancelled:
          break;
      }
    } finally {
      _loadingLinkPreview = false;
      _linkToolbarSlot.markNeedsBuild();
      _toolbarCoordinator.notifyToolbarChanged(owner: _linkToolbarOwner);
    }
  }

  Widget _withBlockHover(
    double width,
    double bottomInset,
    double topInset,
    Widget child,
  ) {
    if (_editor == null || !_isDesktop) return child;
    final gutter = ComposerBlockHover.gutterFor(width, desktop: _isDesktop);
    return ComposerReadingGutter(
      leading: gutter,
      trailing: _isDesktop ? gutter : 20,
      child: ComposerBlockHover(
        editor: _editor!,
        contentActions: _contentActions,
        focusNode: _editorFocus,
        desktop: _isDesktop,
        bottomInset: bottomInset,
        topInset: topInset,
        onMenu: (target, anchor) async {
          _contentActions.selectObject(target);
          await _onObjectMenuRequested(
            EditorObjectMenuRequest(
              target: target,
              globalAnchorRect: anchor.isEmpty ? null : anchor,
              globalPosition: anchor.isEmpty ? anchor.topLeft : null,
              transient: true,
            ),
          );
        },
        onPicker: (target, anchor) =>
            _autocomplete.showBlockPicker(context, target, anchor),
        child: child,
      ),
    );
  }

  /// 语义模式下移除预览：优先走精确路径 `demoteOneboxToLink(autolink: true)`（#C6），
  /// 对 `QuoteCardNode` / `LazyVideoNode` 等非 `onebox` 语义块平滑兜底原子替换为 `<url>`，
  /// 保留外层容器且发帖不自动反弹为 Onebox。
  bool _removePreviewAsAutolink(String blockId, String url, String? title) {
    final session = _session;
    final editor = _editor;
    if (session == null ||
        editor == null ||
        !isSafeSemanticUrl(url, requireValidUri: true)) {
      return false;
    }
    try {
      if (session.demoteOneboxToLink(
        blockId,
        url: url,
        autolink: true,
        recordHistory: true,
      )) {
        return true;
      }
    } catch (_) {
      // 非 semantic onebox 节点走下方安全原子替换兜底
    }
    final block = editor.blockById(blockId);
    if (block is! IslandBlock) return false;
    final autolinkDoc = SemanticNode(
      'doc',
      content: [
        SemanticNode(
          'paragraph',
          content: [
            SemanticNode(
              'text',
              text: url,
              marks: [
                SemanticMark('link', {'href': url, 'markup': 'autolink'}),
              ],
            ),
          ],
        ),
      ],
    );
    try {
      editor.runAtomicEdit(() {
        editor.replaceIsland(blockId, [
          TextBlock(
            id: editor.nextBlockId(),
            containers: block.containers,
            content: EditableTextContent.empty,
          ),
        ]);
        session.insertFragmentAtSelection(autolinkDoc);
      });
      return true;
    } catch (_) {
      return false;
    }
  }

  bool get _hasLocalEscapeTarget =>
      _contentActions.hasLocalEscapeTarget ||
      _autocomplete.hasActiveOverlay ||
      _isInlineAltEditorOpen ||
      _linkToolbarSlot.isShowing ||
      _selectionFormatBarSlot.isShowing ||
      (!_isDesktop && _toolbarCoordinator.isReplaced) ||
      _objectSelection.hasObjectSelection ||
      _objectSelection.menuOpen;

  late final _objectSelection = ComposerObjectController(
    context: () => context,
    editor: () => _editor,
    contentActions: _contentActions,
    resumeEditing: resumeEditing,
    focusEditor: () => _editorFocus.requestFocus(),
    viewImage: (image, heroTag) => _openImageRun(image, heroTag: heroTag),
    editIsland: _editIsland,
    editContainer: _editContainerTitle,
    openLink: (url) => launchContentLink(context, url),
    requestMenu: _onObjectMenuRequested,
    exportObjectMarkdown: (target) => _session?.exportObjectMarkdown(target),
    onRemovePreview: _removePreviewAsAutolink,
    editImageAlt: _editImageAltInline,
  );
  final _objectToolbarKey = GlobalKey();

  void _dismissObject() => _objectSelection.dismiss();

  Future<void> _onObjectMenuRequested(EditorObjectMenuRequest request) async {
    if (_objectSelection.menuOpen) return;
    if (request.transient || _isDesktop) {
      final session = _objectSelection.beginContextMenu(request.target);
      if (session == null) return;
      await showComposerObjectMenu(
        context,
        session.menu,
        globalPosition: request.globalAnchorRect != null
            ? null
            : request.globalPosition ??
                  _objectSelection.interactionPositionFor(request.target),
        globalAnchorRect: request.globalAnchorRect,
        additionalActions: [
          if (request.target is EditorBlockTarget &&
              _editor?.textBlockById(request.target.blockId) != null)
            ComposerObjectAction('切换块类型', Icons.text_fields_rounded, () {
              final anchor =
                  request.globalAnchorRect ??
                  ((request.globalPosition ?? session.menu.rect.topLeft) &
                      const Size(32, 32));
              _autocomplete.showBlockPicker(context, request.target, anchor);
            }),
        ],
        onClosed: () => _objectSelection.endContextMenu(session.ticket),
      );
      return;
    }
    _showObjectMenu();
  }

  void _showObjectMenu({bool retry = true}) {
    final selection = _objectSelection.value;
    final anchor = _objectToolbarKey.currentContext;
    if (selection == null || _objectSelection.menuOpen) return;
    if (anchor == null) {
      if (retry) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _showObjectMenu(retry: false);
        });
      }
      return;
    }
    showComposerObjectMenu(anchor, selection);
  }

  /// 打开 ImageRun 的查看器(原子/grid 子选中共用):upload:// 缓存/
  /// 异步解析,missing 静默不开;await 到查看器关闭。
  Future<void> _openImageRun(ImageRun img, {required String heroTag}) async {
    final raw = img.lightboxUrl ?? img.origSrc ?? img.src;
    String resolved;
    if (DiscourseImageUtils.isUploadUrl(raw)) {
      final r =
          DiscourseImageUtils.getCachedUploadUrl(raw) ??
          await DiscourseImageUtils.resolveUploadUrl(raw);
      if (r == null || !mounted) return;
      resolved = r;
    } else {
      resolved = UrlHelper.resolveUrlWithCdn(raw);
    }
    if (!mounted) return;
    await DiscourseImageUtils.openViewer(
      context: context,
      imageUrl: DiscourseImageUtils.getOriginalUrl(resolved),
      heroTag: heroTag,
    );
  }

  /// 单击可编辑原子:date chip → 属性对话框 → replaceAtomAt。
  Future<void> _onAtomTap(String blockId, int offset, InlineNode atom) async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null || atom is! LocalDateRun) return;
    final next = await showLocalDateEditDialog(context, initial: atom);
    if (next == null || !_isSessionLive(epoch, editor)) return;
    final block = editor.textBlockById(blockId);
    if (block == null || block.content.atoms[offset] != atom) return;
    editor.replaceAtomAt(blockId, offset, next);
  }

  /// 点 details/callout 壳标题 → 弹单行输入改标题(groupId 不变,壳
  /// Element 复用,只有属性变;undo 一步)。
  Future<void> _editContainerTitle(ContainerFrame frame) async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null) return;

    // Callout:全属性原位编辑(类型/标题/折叠三态),与插入同一对话框
    if (frame is CalloutFrame) {
      final spec = await showCalloutEditDialog(
        context,
        type: frame.typeRaw,
        title: frame.title ?? '',
        foldable: frame.foldable,
      );
      if (spec == null || !_isSessionLive(epoch, editor)) return;
      final title = spec.title.trim();
      final next = CalloutFrame(
        groupId: frame.groupId,
        kind: CalloutKind.fromType(spec.type),
        typeRaw: spec.type,
        title: title.isEmpty ? null : title,
        foldable: spec.foldable,
      );
      if (next != frame) {
        editor.updateContainerFrame(frame.groupId, next);
      }
      return;
    }

    if (frame is! DetailsFrame) return;
    final text = await showAppDialog<String>(
      context: context,
      builder: (ctx) =>
          _SingleLineInputDialog(title: '折叠标题', initialText: frame.summary),
    );
    if (text == null ||
        text == frame.summary ||
        !_isSessionLive(epoch, editor)) {
      return;
    }
    editor.updateContainerFrame(
      frame.groupId,
      DetailsFrame(groupId: frame.groupId, summary: text, open: frame.open, aiGenerated: frame.aiGenerated),
    );
  }

  /// 插入 Callout:属性对话框 → Obsidian 语法经 cook 容器化。
  Future<void> _insertCallout() async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null) return;
    final spec = await showCalloutEditDialog(context);
    if (spec == null || !_isSessionLive(epoch, editor)) return;
    await insertMarkdownSnippet('> ${spec.headerMarkdown}\n> 内容');
  }

  /// 手打 `[!type] ` 触发：不弹窗，原地将当前段落转为带 [CalloutFrame] 容器的可编辑正文段落，
  /// 光标直接落入首行以便连续输入。返回 null 告知内核已由宿主原地完成，不再二次走源码导入。
  Future<String?> _onCalloutTypeTrigger(String type) async {
    final editor = _editor;
    if (editor == null || !mounted) return null;
    final sel = editor.selection;
    if (sel == null) return null;
    final block = editor.textBlockById(sel.extent.blockId);
    if (block == null) return null;

    final normalized = type.trim().toLowerCase();
    final effectiveType = normalized.isEmpty ? 'note' : normalized;
    final kind = CalloutKind.fromType(effectiveType);

    // 若用户先输入 `> ` 进入单段引用再打 `[!type] `，直接将唯一引用帧升级为 Callout，避免多余嵌套。
    final innerFrame = block.containers.isNotEmpty
        ? block.containers.last
        : null;
    final canUpgradeQuote =
        innerFrame is QuoteFrame &&
        editor.blocks
                .where(
                  (b) => b.containers.any((f) => f.groupId == innerFrame.groupId),
                )
                .length ==
            1;
    if (canUpgradeQuote) {
      editor.updateContainerFrame(
        innerFrame.groupId,
        CalloutFrame(
          groupId: innerFrame.groupId,
          kind: kind,
          typeRaw: effectiveType,
        ),
        anchorBlockId: block.id,
      );
    } else {
      editor.wrapInContainer(
        CalloutFrame(
          groupId: nextFrameGroupId(),
          kind: kind,
          typeRaw: effectiveType,
        ),
      );
    }

    final updated = editor.textBlockById(block.id);
    if (updated != null) {
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(
            blockId: updated.id,
            offset: sel.extent.offset.clamp(0, updated.content.length),
          ),
        ),
      );
    }
    return null;
  }

  /// 加解密工具箱:选区文本(若有)加密为 ```enc 代码块插入。
  ///
  /// pasteBlocks 在选区非空时先删后插 —— 恰好实现「选中内容加密替换」
  /// 语义;无选区时弹窗中手动输入明文。
  Future<void> _insertEncryptedBlock() async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null) return;
    final selectedMd = editor.copySelectionAsMarkdown();
    final ciphertext = await showCryptoEncryptSheet(
      context: context,
      initialPlaintext: selectedMd.isEmpty ? null : selectedMd,
    );
    if (ciphertext == null || !_isSessionLive(epoch, editor)) return;
    await insertMarkdownSnippet('```enc\n$ciphertext\n```');
  }

  /// 插入投票:构建对话框 → [poll] BBCode 经 cook 成岛。同帖多投票时
  /// name 必须唯一,先 flush 后按现有 raw 统计 poll 数决定 name=pollN。
  Future<void> _insertPoll() async {
    final epoch = _sessionEpoch;
    final editor = _editor;
    if (editor == null || !flushToController()) return;
    final existing = RegExp(r'\[poll[\s\]]')
        .allMatches(widget.controller.text)
        .length;
    final spec = await showPollBuilderDialog(
      context,
      existingPollCount: existing,
    );
    if (spec == null || !_isSessionLive(epoch, editor)) return;
    await insertMarkdownSnippet(spec.toBBCode(existingPollCount: existing));
  }

  /// markdown 多行输入对话框(插入片段/岛编辑共用;showAppDialog 统一
  /// app 弹窗风格)。
  Future<String?> _showMarkdownDialog({
    required String title,
    required String confirmLabel,
    String? initialText,
  }) {
    // controller 必须归对话框 State 所有(LinkInsertDialog 同款):
    // pop 后 future 立即 resolve,但退场动画还在播,外部立刻 dispose
    // 会让动画帧里的 TextField 摸已析构 controller(真机崩溃实锤,
    // 并连带触发 Element 半更新 → _dependents 断言红屏)。
    return showAppDialog<String>(
      context: context,
      builder: (ctx) => _MarkdownInputDialog(
        title: title,
        confirmLabel: confirmLabel,
        initialText: initialText,
      ),
    );
  }

  bool insertUploadedImage({
    required String shortUrl,
    String? targetGridId,
    String alt = '',
    int? width,
    int? height,
  }) => _mediaUploads.insertUploadedImage(
    shortUrl: shortUrl,
    targetGridId: targetGridId,
    alt: alt,
    width: width,
    height: height,
  );

  // -----------------------------------------------------------------
  // build
  // -----------------------------------------------------------------

  /// 双模切换异步导入等待期间的保活外壳：维持标题、字数、工具岛圆角外壳与键盘高度，
  /// 仅在正文视口内由 [ComposerBodyTransitionViewport] 覆盖旧正文快照，杜绝闪白与键盘下坠。
  Widget _buildImportingShell(BuildContext context) => ComposerEditorLayout(
    customPanelVisible: false,
    heldKeyboardHeight: _heldSwitchKeyboardHeight,
    extraToolbarHeight: !_isDesktop && widget.toolbarBanner != null
        ? ComposerWorkbench.bannerOccupiedHeight
        : 0,
    bodyBuilder: (context, bottomInset, viewportHeight) => Stack(
      children: [
        Positioned.fill(
          child: ComposerBodyTransitionViewport(
            headerKey: widget.header != null ? _headerKey : null,
            child: CustomScrollView(
              controller: _scrollController,
              slivers: [
                if (widget.header != null)
                  SliverToBoxAdapter(
                    child: KeyedSubtree(key: _headerKey, child: widget.header!),
                  ),
                if (_isDesktop && widget.metaBar != null)
                  SliverToBoxAdapter(
                    child: ComposerDesktopMetadata(child: widget.metaBar!),
                  ),
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: SizedBox(height: bottomInset),
                ),
              ],
            ),
          ),
        ),
        if (widget.bodyOverlay != null)
          Positioned(
            left: 0,
            right: 0,
            bottom: bottomInset + 8,
            child: ComposerReadingPadding(
              child: Align(
                alignment: Alignment.centerRight,
                child: widget.bodyOverlay!,
              ),
            ),
          ),
      ],
    ),
    toolbar: _isDesktop
        ? const SizedBox.shrink()
        : ComposerWorkbench(
            topBanner: widget.toolbarBanner,
            metadata: widget.metaBar,
            controls: [
              if (widget.onSwitchToSource != null)
                ComposerModeButton(rich: true, onPressed: null),
            ],
            tools: const SizedBox.shrink(),
          ),
    panel: ComposerKeyboardSpace(heldHeight: _heldSwitchKeyboardHeight),
  );

  @override
  Widget build(BuildContext context) {
    final editor = _editor;
    if (_importing || editor == null) {
      if (isComposerSwitchWaitingForReady(context)) {
        return _buildImportingShell(context);
      }
      return const Center(
        child: Padding(
          padding: EdgeInsets.all(24),
          child: LoadingSpinner(size: 24),
        ),
      );
    }

    final isEmpty = _lastIsEmpty = editor.isEmptyDocument;

    return ComposerEditorLayout(
      onResumeKeyboard: resumeEditing,
      onInteractiveKeyboardChanged: _onInteractiveKeyboardChanged,
      customPanelVisible: _showEmojiPanel,
      heldKeyboardHeight: _effectiveHeldKeyboardHeight,
      extraToolbarHeight: !_isDesktop && widget.toolbarBanner != null
          ? ComposerWorkbench.bannerOccupiedHeight
          : 0,
      bodyBuilder: (context, bottomInset, viewportHeight) {
        return Stack(
          children: [
            Positioned.fill(
              child: CompositedTransformTarget(
                link: _mentionLink,
                // 滚动结构:header(标题/标签等元数据)与编辑器同在一个
                // CustomScrollView —— 手机上写正文时头部随内容滚出屏,
                // 编辑区满格;头部高度恒定,零跳变。
                // 按实际前置内容高度分配剩余空间，短文不制造额外滚动。
                // 保留 ConstrainedBox 的点击区域，避免对自绘岛查询内在高度。
                child: LayoutBuilder(
                  builder: (context, viewport) => _withBlockHover(
                    viewport.maxWidth,
                    bottomInset,
                    ComposerChromeScope.topInsetOf(context),
                    ComposerObjectPointerRegion(
                      onPointerDown: _isDesktop
                          ? _objectSelection.rememberPointer
                          : null,
                      onScroll: _isDesktop
                          ? () {
                              _objectSelection.hideToolbarForScroll();
                              _dismissSelectionFormatBar();
                            }
                          : null,
                      child: ComposerBodyTransitionViewport(
                        headerKey: widget.header != null ? _headerKey : null,
                        child: CustomScrollView(
                          controller: _scrollController,
                          slivers: [
                            SliverToBoxAdapter(child: _recoveryBanner()),
                            if (widget.header != null)
                              SliverToBoxAdapter(
                                child: KeyedSubtree(
                                  key: _headerKey,
                                  child: widget.header!,
                                ),
                              ),
                            if (_isDesktop && widget.metaBar != null)
                              SliverToBoxAdapter(
                                child: ComposerDesktopMetadata(
                                  child: widget.metaBar!,
                                ),
                              ),
                            SliverToBoxAdapter(
                              // 撤销可能暂时移走占位；只兜底展示没有正文卡片的任务。
                              // 放在头部之后，出现时也不能把标题推离顶部安全区域。
                              child: ListenableBuilder(
                                listenable: editor,
                                builder: (context, _) => UploadTaskPanel(
                                  controller: _mediaUploads.uploads,
                                  taskFilter: _mediaUploads.needsUploadPanel,
                                ),
                              ),
                            ),
                            SliverLayoutBuilder(
                              builder: (context, sliver) => SliverToBoxAdapter(
                                // Listener:表情面板开着时点编辑区任意处 → 切回键盘态
                                // (原始 down,不进手势竞技场不干扰编辑器 tap)。
                                // 只包编辑器区不包 header:点标题不走该路径。
                                // Focus(_editorAreaFocus):编辑区**祖先**焦点 ——
                                // ChatBottomPanelContainer 的 inputFocusNode 挂它,
                                // 表格 cell/alt 输入等子输入框聚焦时祖先仍 hasFocus,
                                // 容器不误判"离开输入区"收键盘(表格 cell 键盘被
                                // 秒收的根因)。
                                // TapRegion(groupId: _toolsAnchor): 与工具抽屉共享点击域，
                                // 避免抽屉展开时点正文与外层 onTapOutside 同帧互殴（P1-25）。
                                // Listener: 按 touchSlop 区分滑动 dismiss 与轻点 collapse。
                                child: TapRegion(
                                  groupId: _toolsAnchor,
                                  child: Listener(
                                    behavior: HitTestBehavior.translucent,
                                    onPointerDown: _onEditorAreaPointerDown,
                                    onPointerMove: _onEditorAreaPointerMove,
                                    onPointerUp: _onEditorAreaPointerUp,
                                    onPointerCancel: _onEditorAreaPointerCancel,
                                    child: LocalEscapeGuard(
                                      canHandle: () => _hasLocalEscapeTarget,
                                      child: Focus(
                                        focusNode: _editorAreaFocus,
                                        canRequestFocus: false,
                                        skipTraversal: true,
                                        child: Stack(
                                          children: [
                                            ConstrainedBox(
                                              constraints: BoxConstraints(
                                                minHeight: max(
                                                  0,
                                                  sliver.viewportMainAxisExtent -
                                                      sliver.precedingScrollExtent -
                                                      bottomInset,
                                                ),
                                              ),
                                              child: ComposerBodyTransitionContent(
                                                child: ComposerReadingPadding(
                                                  vertical:
                                                      const EdgeInsets.symmetric(
                                                        vertical: 12,
                                                      ),
                                                  child: FluxdoEditor(
                                            state: editor,
                                            transientBlockBuilder:
                                                _mediaUploads
                                                    .buildTransientUploadBlock,
                                            onEditingActivity: () {
                                              if (!_isDesktop) {
                                                ComposerChromeScope.maybeOf(
                                                  context,
                                                )?.beginInput();
                                              }
                                            },
                                            objectToolbarManaged: true,
                                            // 桌面端左侧 gutter 已由 ComposerBlockHover 展示 [H1~H6] 块类型胶囊，
                                            // 隐藏重复的左挂 `#` 前缀，避免胶囊压住 `#` 造成重叠遮挡。
                                            showIrHeadingPrefix: !_isDesktop,
                                            suppressSelectionHandles:
                                                _toolsOpen ||
                                                _showEmojiPanel ||
                                                _toolsAnchor.presenting,
                                            onAddGridImages: (id) =>
                                                _mediaUploads
                                                    .pickAndUploadImages(
                                                      gridId: id,
                                                    ),
                                            addingImageGrids:
                                                _mediaUploads.addingImageGrids,
                                            gridPendingUploadsBuilder:
                                                _mediaUploads
                                                    .buildGridPendingUploads,
                                            gridControlSurfaceBuilder:
                                                (_, child) =>
                                                    ComposerObjectSurface(
                                                      compact: true,
                                                      radius: 8,
                                                      child: child,
                                                    ),
                                            caretViewportInsets: EdgeInsets.only(
                                              // 创建/编辑页的顶栏覆盖在滚动区上方；桌面端额外保留 8px 顶部呼吸余量，
                                              // 避免回焦首行大字号 H1 时字形顶缘紧贴 AppBar 下缘。
                                              top:
                                                  ComposerChromeScope.topInsetOf(
                                                    context,
                                                  ) +
                                                  (_isDesktop ? 8.0 : 0.0),
                                              bottom:
                                                  bottomInset +
                                                  _toolsAnchor
                                                      .contextExtent
                                                      .value,
                                            ),
                                            showTrailingParagraph: true,
                                            emptyParagraphHint:
                                                isEmpty &&
                                                    widget.hintText.isNotEmpty
                                                ? '${widget.hintText}，或输入 / 选择块'
                                                : '输入内容，或输入 / 选择块',
                                            emptyParagraphHintKey: isEmpty
                                                ? const ValueKey(
                                                    'rich-composer-placeholder',
                                                  )
                                                : null,
                                            onObjectSelectionChanged:
                                                _objectSelection.update,
                                            onObjectMenuRequested:
                                                _onObjectMenuRequested,
                                            autofocus: widget.autofocus,
                                            focusNode: _editorFocus,
                                            nodeFactory: _nodeFactory ??=
                                                buildComposerNodeFactory(
                                                  context,
                                                  uploadBuilder: _mediaUploads
                                                      .buildUploadPlaceholder,
                                                ),
                                            // 粘贴导入:剪贴板 markdown → cook 链路 →
                                            // 编辑块(失败/不可用时 FluxdoEditor 内部
                                            // 降级纯文本粘贴)
                                            semanticMarkdownInserter:
                                                _pastePipeline
                                                    .insertSemanticMarkdown,
                                            virtualPointer: _virtualPointer,
                                            contentActions: _contentActions,
                                            // 富粘贴:剪贴板 text/html(网页/Word)
                                            // → markdown 清洗 → 同一条 cook 导入链;
                                            // 无 html/转换落空回落上面纯文本路径
                                            semanticRichPasteInserter:
                                                _pastePipeline.importRichPaste,
                                            // 手打 `[!type] ` 原地直建 Callout 容器块不弹窗
                                            onCalloutTypeTrigger:
                                                _onCalloutTypeTrigger,
                                            // 双击岛 → 源码编辑（复杂块优先原地预览源码）
                                            onIslandEditRequest: (island) =>
                                                _editIsland(island, preview: true),
                                            // 公式 / Mermaid / HTML 原地预览源码双态接线
                                            previewSourceExtractor:
                                                _extractIslandSource,
                                            onPreviewSourceCommit:
                                                _onPreviewSourceCommit,
                                            // 桌面端鼠标拖选文本松手后浮出 6 键轻量格式气泡条（移动端恒不启用）
                                            onDesktopSelectionFormatBarChanged:
                                                _isDesktop
                                                ? _onDesktopSelectionFormatBarChanged
                                                : null,
                                            // 点 details/callout 壳标题 → 原位改标题
                                            onContainerTitleEdit:
                                                _editContainerTitle,
                                            // 表格 cell 原位编辑 → 重建 markdown 经
                                            // cook 替换
                                            onTableEdited: _onTableEdited,
                                            onTableCommit: _onTableEdited,
                                            tableStructureControlsBuilder:
                                                _isDesktop
                                                ? null
                                                : (context, cell, open) =>
                                                      ComposerTableControls(
                                                        cell: cell,
                                                        onOpen: open,
                                                      ),
                                            onTableStructureMenuRequested:
                                                _isDesktop
                                                ? null
                                                : _showTableStructureMenu,
                                            onTableContextChanged:
                                                _updateTableContext,
                                            // 代码块岛内原位编辑 → 结构化节点直换
                                            // (不经 cook)
                                            onCodeBlockEdited:
                                                _onCodeBlockEdited,
                                            // 单击 date chip → 属性编辑对话框
                                            onAtomTap: _onAtomTap,
                                            // 图片选中更新统一对象工具栏。
                                            // 鼠标双击图片 → 打开查看器；触摸使用明确按钮。
                                            onImageAtomOpenRequest:
                                                (selected) => _openImageRun(
                                                  selected.image,
                                                  heroTag:
                                                      'rich_composer_img_${selected.blockId}_${selected.offset}',
                                                ),
                                            // 网格图片与普通图片共用宿主的查看器。
                                            onGridImageOpenRequest:
                                                (selected) => _openImageRun(
                                                  selected.image,
                                                  heroTag:
                                                      'rich_composer_grid_${selected.islandId}_${selected.imageIndex}',
                                                ),
                                            // 光标全局矩形上抛(斜杠/mention 浮层锚定
                                            // 用)。矩形变化且浮层活跃 → 重建重锚定:
                                            // 浮层首建发生在文档变更回调里(同步),
                                            // 彼时矩形还是上一帧旧值,不跟随的话初始
                                            // 位置错、直到下次 markNeedsBuild(如按
                                            // 上下键)才跳到正确位置。
                                            // collapsed 光标进出链接 → 链接工具条
                                            // (编辑/复制/取消链接/预览/访问)
                                              onLinkCaret: _onLinkCaret,
                                              // 岛整选 → onebox 工具条(复制/移除
                                              // 预览/访问)
                                              onCaretRectChanged:
                                                  _autocomplete.refreshAnchors,
                                              // 浮层激活时接管上下/回车/Esc(否则被编辑
                                              // 器拿去移光标)
                                              keyEventInterceptor:
                                                  _interceptKeyEvent,
                                              // 移动端软键盘 IME 回车同样触发浮层确认与块完成
                                              onImeNewline: _handleImeNewline,
                                              // Cmd/Ctrl+Shift+V 纯字面粘贴 & Ctrl+M 切源码
                                              onPastePlainText: _pastePipeline
                                                  .pastePlainTextFromClipboard,
                                              onToggleEditorMode:
                                                  widget.onSwitchToSource ==
                                                      null
                                                  ? null
                                                  : _switchToSource,
                                                  baseTextStyle:
                                                      Theme.of(context)
                                                          .textTheme
                                                          .bodyLarge
                                                          ?.copyWith(
                                                            height: 1.5,
                                                          ),
                                                ),
                                              ),
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                          SliverToBoxAdapter(
                            child: SizedBox(height: bottomInset),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
            ),
            // 悬浮覆盖层:只盖正文区,不遮 metaBar/工具栏
            if (widget.bodyOverlay != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: bottomInset + 8,
                child: ComposerReadingPadding(
                  child: Align(
                    alignment: Alignment.centerRight,
                    child: widget.bodyOverlay!,
                  ),
                ),
              ),
          ],
        );
      },
      toolbar: _RichToolbar(
        state: editor,
        objectSelection: _objectSelection,
        tableContext: _tableContext,
        toolbarCoordinator: _toolbarCoordinator,
        objectToolbarFocus: _objectToolbarFocus,
        onReturnToEditor: () => _editorFocus.requestFocus(),
        objectToolbarKey: _objectToolbarKey,
        onResumeEditing: resumeEditing,
        topBanner: _isDesktop ? null : widget.toolbarBanner,
        metaBar: _isDesktop ? null : widget.metaBar,
        isEmojiPanelVisible: _showEmojiPanel,
        onToggleEmoji: _toggleEmojiPanel,
        // 桌面端表情按钮由弹层锚点包裹(跟随定位 + toggle 无闪烁)
        emojiPopover: _emojiPopover,
        uploading: _mediaUploads.isUploading,
        onPickImage: _mediaUploads.pickAndUploadImages,
        onInsertLink: _insertLink,
        // 手势光标(虚拟指针):幽灵光标跟手+实光标吸附+贴边自动滚;
        // 桌面有物理键盘,不占工具栏
        onPointerStart: ({required extend}) =>
            _virtualPointer.start(extend: extend),
        onPointerMove: _virtualPointer.moveBy,
        onPointerEnd: _virtualPointer.end,
        contentActions: _contentActions,
        // 两端复用同一个浮岛展开态，固定工具由现有偏好驱动。
        onToggleTools: showTools,
        onQuickSearch: showQuickPanel,
        onResetPinned: () {
          ProviderScope.containerOf(
            context,
            listen: false,
          ).read(preferencesProvider.notifier).setRichToolbarTools(
            kDefaultRichVisibleTools,
          );
          _toolsAnchor.updatePinnedIds(
            kDefaultRichVisibleTools,
            regroup: true,
          );
        },
        toolsAnchor: _toolsAnchor,
        isToolsPanelVisible: _toolsOpen,
        toolContext: _editor == null ? null : _buildToolContext(_editor!),
        visibleToolIds: _richVisibleToolIds,
        insertTools: _buildInsertActions(),
        onSwitchToSource: widget.onSwitchToSource == null
            ? null
            : _switchToSource,
      ),
      panel: ChatBottomPanelContainer<_RichPanelType>(
        controller: _panelController,
        inputFocusNode: _editorAreaFocus,
        otherPanelWidget: (type) => switch (type) {
          _RichPanelType.emoji => _buildEmojiPanel(),
          _ => const SizedBox.shrink(),
        },
        onPanelTypeChange: (panelType, data) {
          _RichPanelType next;
          switch (panelType) {
            case ChatBottomPanelType.none:
              ComposerChromeScope.maybeOf(context)?.endInput();
              next = _RichPanelType.none;
            case ChatBottomPanelType.keyboard:
              next = _RichPanelType.keyboard;
            case ChatBottomPanelType.other:
              next = data ?? _RichPanelType.none;
          }
          // 表情面板意图保持中,忽略焦点竞争引发的状态请求
          if (_intendedPanel != _RichPanelType.none && next != _intendedPanel) {
            return;
          }
          final wasCustom = _currentPanel == _RichPanelType.emoji;
          final isCustom = next == _RichPanelType.emoji;
          setState(() {
            // 表情切回键盘时同步锁住面板与外层工具岛高度，直到真实键盘接上或超时。
            if (next != _RichPanelType.keyboard) {
              _cancelKeyboardReturnTimeout();
              _returningToKeyboard = false;
              if (next == _RichPanelType.none) {
                _lockedEmojiPanelHeight = null;
              }
            } else if (wasCustom) {
              final effectiveKeyboardHeight =
                  _keyboardHeightTracker.observedHeight ??
                  _panelController.keyboardHeight;
              final expectsDockedKeyboard =
                  effectiveKeyboardHeight == 0 ||
                  isComposerDockedKeyboardHeight(effectiveKeyboardHeight);
              _returningToKeyboard =
                  MediaQuery.viewInsetsOf(context).bottom < _panelHeight - 1 &&
                  expectsDockedKeyboard;
              if (_returningToKeyboard) {
                _scheduleKeyboardReturnTimeout();
              } else {
                _cancelKeyboardReturnTimeout();
                _lockedEmojiPanelHeight = null;
              }
            }
            _currentPanel = next;
            _showEmojiPanel = next == _RichPanelType.emoji;
          });
          if (wasCustom != isCustom) {
            widget.onEmojiPanelChanged?.call(isCustom);
          }
        },
        customPanelContainer: (panelType, data) {
          final surface = Theme.of(context).colorScheme.surface;
          // 表情面板意图保持中,无论容器报什么态都续显面板
          if (_intendedPanel != _RichPanelType.none &&
              panelType != ChatBottomPanelType.other) {
            return ColoredBox(color: surface, child: _buildEmojiPanel());
          }
          switch (panelType) {
            case ChatBottomPanelType.keyboard:
              if (_returningToKeyboard &&
                  _panelController.isKeyboardHeightChangedByItself) {
                final reported = _panelController.keyboardHeight;
                if (isComposerDockedKeyboardHeight(reported)) {
                  _keyboardHeightTracker.commitSettled(
                    reported,
                    orientation: MediaQuery.orientationOf(context),
                  );
                  _lockedEmojiPanelHeight = resolveComposerPanelHeight(
                    keyboardHeight: reported,
                    fallbackHeight: widget.emojiPanelHeight,
                    safeBottom: MediaQuery.viewPaddingOf(context).bottom,
                  );
                }
              }
              return ComposerKeyboardSpace(
                heldHeight: _effectiveHeldKeyboardHeight,
                // 仅表情切回键盘走 onHandoffComplete；双模切换锁由定时自动释放，
                // 防止首帧 actualHeight == heldHeight 误判交接完成而提前解锁。
                onHandoffComplete: _returningToKeyboard
                    ? _finishKeyboardHandoff
                    : null,
              );
            case ChatBottomPanelType.other:
              if (data == _RichPanelType.emoji) {
                return ColoredBox(color: surface, child: _buildEmojiPanel());
              }
              return const SizedBox.shrink();
            case ChatBottomPanelType.none:
              return ComposerKeyboardSpace(
                heldHeight: _heldSwitchKeyboardHeight,
              );
          }
        },
      ),
    );
  }
}

/// 行内剧透:有选区 → toggle mark;折叠光标 → 插占位文字并整选
/// (官方 rich editor inputRule 同款:立即可打字覆盖占位)。
///
/// 顶层函数 —— 工具栏按钮与展开网格共用同一实现,避免两处漂移。
void toggleInlineSpoilerOn(EditorState state) {
  final sel = state.selection;
  if (sel != null && !sel.isCollapsed) {
    state.toggleMark(MarkKind.spoilerInline);
    return;
  }
  if (sel == null) return;
  final block = state.textBlockById(sel.extent.blockId);
  if (block == null) return;
  const placeholder = '剧透内容';
  final start = sel.extent.offset;
  state.insertText(placeholder);
  state.updateSelection(
    EditorSelection(
      base: EditorPosition(blockId: block.id, offset: start),
      extent: EditorPosition(
        blockId: block.id,
        offset: start + placeholder.length,
      ),
    ),
  );
  state.toggleMark(MarkKind.spoilerInline);
}

/// 富 composer 的统一底部工具栏。
///
/// 通过 ComposerWorkbench 与源码模式共用布局；区别在于命令目标：
/// 纯文本改 controller.text,这里调 EditorState 命令。
///
/// 激活态签名驱动重建(EditorToolbar 同款):纯打字签名不变零重建。
/// 富 composer 面板类型(ChatBottomPanelContainer 泛型)。
enum _RichPanelType { none, keyboard, emoji }

class _RichToolbar extends StatefulWidget {
  const _RichToolbar({
    required this.state,
    required this.objectSelection,
    required this.tableContext,
    required this.toolbarCoordinator,
    required this.objectToolbarFocus,
    required this.onReturnToEditor,
    required this.objectToolbarKey,
    required this.isEmojiPanelVisible,
    required this.onToggleEmoji,
    required this.uploading,
    required this.onPickImage,
    required this.onInsertLink,
    this.onPointerStart,
    this.onPointerMove,
    this.onPointerEnd,
    this.onSwitchToSource,
    this.onResumeEditing,
    this.emojiPopover,
    this.toolsAnchor,
    this.contentActions,
    this.onToggleTools,
    this.onQuickSearch,
    this.onResetPinned,
    this.isToolsPanelVisible = false,
    this.toolContext,
    this.visibleToolIds,
    this.insertTools = const [],
    this.topBanner,
    this.metaBar,
  });

  final Widget? topBanner;
  final Widget? metaBar;
  final EditorState state;
  final ValueListenable<ComposerObjectSelection?> objectSelection;
  final ValueListenable<EditorTableContext?> tableContext;
  final ComposerContextToolbarCoordinator toolbarCoordinator;
  final FocusScopeNode objectToolbarFocus;
  final VoidCallback onReturnToEditor;
  final GlobalKey objectToolbarKey;
  final bool isEmojiPanelVisible;
  final VoidCallback onToggleEmoji;
  final bool uploading;
  final VoidCallback onPickImage;
  final VoidCallback onInsertLink;

  /// 桌面端表情悬浮弹层控制器(非 null 时表情按钮被锚点包裹)
  final EmojiPopoverController? emojiPopover;
  final ComposerToolsAnchor? toolsAnchor;

  /// 手势光标(虚拟指针):滑钮 pan 驱动浮动光标二维漂移;
  /// [onPointerStart] null 不显示。
  final bool Function({required bool extend})? onPointerStart;
  final ValueChanged<Offset>? onPointerMove;
  final VoidCallback? onPointerEnd;

  final VoidCallback? onSwitchToSource;
  final VoidCallback? onResumeEditing;

  /// 内容操作句柄。两端共用点按操作板/长按速选，桌面空间足够时
  /// 另外外显撤销与恢复。
  final FluxdoEditorContentActions? contentActions;

  /// 展开/收起当前工具岛。
  final VoidCallback? onToggleTools;
  final VoidCallback? onQuickSearch;
  final VoidCallback? onResetPinned;
  final bool isToolsPanelVisible;

  /// 工具执行上下文(注册表驱动的中部工具需要)。
  ///
  /// 光标快照不从这里传 —— 父层 build 不随光标移动触发,传进来会是陈旧值,
  /// 激活态就永远停在上一次父层重建的瞬间。工具栏自己订阅了 state
  /// (见 [_onState]),在 build 时现算。
  final RichToolContext? toolContext;

  /// 外显工具 id 列表。两端沿用用户固定顺序；null 为显示全部的兼容默认值。
  final List<String>? visibleToolIds;
  final List<ComposerToolAction> insertTools;

  @override
  State<_RichToolbar> createState() => _RichToolbarState();
}

typedef _Sig = ({
  int marksBits,
  int kindIndex,
  int headingLevel,
  bool ordered,
  bool inQuote,
  bool canUndo,
  bool canRedo,
});

class _RichToolbarState extends State<_RichToolbar> {
  late _Sig _sig = _compute();
  final FocusNode _desktopUndoFocus = FocusNode(
    canRequestFocus: false,
    skipTraversal: true,
    debugLabel: 'DesktopToolbarUndo',
  );
  final FocusNode _desktopRedoFocus = FocusNode(
    canRequestFocus: false,
    skipTraversal: true,
    debugLabel: 'DesktopToolbarRedo',
  );

  @override
  void initState() {
    super.initState();
    widget.state.addListener(_onState);
  }

  @override
  void didUpdateWidget(covariant _RichToolbar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state != widget.state) {
      oldWidget.state.removeListener(_onState);
      widget.state.addListener(_onState);
      _sig = _compute();
    }
  }

  @override
  void dispose() {
    widget.state.removeListener(_onState);
    _desktopUndoFocus.dispose();
    _desktopRedoFocus.dispose();
    super.dispose();
  }

  void _onState() {
    final next = _compute();
    if (next != _sig && mounted) {
      setState(() => _sig = next);
    }
  }

  _Sig _compute() {
    final state = widget.state;
    final marks = richToolbarMarks(state);
    final sel = state.selection;
    final block = sel == null ? null : state.textBlockById(sel.extent.blockId);
    return (
      marksBits: marks.fold(0, (a, k) => a | (1 << k.index)),
      kindIndex: block?.kind.index ?? -1,
      headingLevel: block?.isHeading == true ? block!.headingLevel : 0,
      ordered: block?.isListItem == true && block!.ordered,
      inQuote: (block?.quoteDepth ?? 0) > 0,
      // 撤销/恢复可用性进签名:历史栈变化(首次编辑、撤到底、redo 清栈)
      // 才重建工具栏 —— 同一阵打字里 canUndo 恒为 true,签名不变零重建。
      canUndo: state.canUndo,
      canRedo: state.canRedo,
    );
  }

  /// tooltip 快捷键后缀:桌面端按平台标注(⌘B / Ctrl+B,事实源
  /// composer_shortcuts.dart);移动端无物理键盘不标。
  static String _tip(String label, String toolId) {
    if (!PlatformUtils.isDesktop) return label;
    return '$label${composerShortcutHint(toolId) ?? ''}';
  }

  Widget _buildEmojiButton(ThemeData theme, {bool compact = false}) {
    final showKeyboard = widget.isEmojiPanelVisible && widget.emojiPopover == null;
    final button = IconButton(
      icon: Icon(
        showKeyboard
            ? Symbols.keyboard_rounded
            : Symbols.sentiment_satisfied_rounded,
        size: 20,
      ),
      tooltip: showKeyboard
          ? S.current.topicDetail_quickReplyKeyboard
          : S.current.emoji_tab,
      onPressed: widget.onToggleEmoji,
      isSelected: widget.isEmojiPanelVisible,
      style: composerToolButtonStyle(
        context,
        active: widget.isEmojiPanelVisible,
        compact: compact,
      ),
    );
    final popover = widget.emojiPopover;
    return popover == null
        ? button
        : EmojiPopoverAnchor(
            controller: popover,
            preferSide:
                ComposerDesktopViewport.maybeOf(context)?.useRail ?? false,
            child: button,
          );
  }

  Widget _buildToolsButton(ThemeData theme) => ComposerToolsToggle(
    anchor: widget.toolsAnchor,
    active: widget.isToolsPanelVisible,
    compact: false,
    onPressed: widget.onToggleTools,
  );

  void _desktopAction(VoidCallback action) {
    widget.toolsAnchor?.dismiss();
    widget.onResumeEditing?.call();
    action();
  }

  void _runDesktopHistory({required bool redo, required bool inTable}) {
    widget.toolsAnchor?.dismiss();
    if (inTable) {
      // 表格单元格编辑态下直接向当前聚焦单元格派发撤销/重做意图，
      // 先撤销本轮格内输入，回到初始快照后再由表格组件贯通主撤销栈，绝不绕过误删背后正文。
      final focusCtx = FocusManager.instance.primaryFocus?.context;
      if (focusCtx != null && focusCtx.mounted) {
        final intent = redo
            ? const RedoTextIntent(SelectionChangedCause.keyboard)
            : const UndoTextIntent(SelectionChangedCause.keyboard);
        Actions.maybeInvoke(focusCtx, intent);
      }
      return;
    }
    widget.onResumeEditing?.call();
    final actions = widget.contentActions;
    if (actions != null) {
      if (redo) {
        actions.redo();
      } else {
        actions.undo();
      }
    } else {
      if (redo) {
        widget.state.redo();
      } else {
        widget.state.undo();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (PlatformUtils.isDesktop &&
        ComposerDesktopViewport.maybeOf(context) != null) {
      return ValueListenableBuilder<EditorTableContext?>(
        valueListenable: widget.tableContext,
        builder: (context, table, _) {
          final inTable = table != null;
          final canUndo =
              inTable || (widget.contentActions?.canUndo ?? widget.state.canUndo);
          final canRedo =
              inTable || (widget.contentActions?.canRedo ?? widget.state.canRedo);
          return ComposerDesktopWorkbench(
            anchor: widget.toolsAnchor,
            onExpandTools: widget.onToggleTools,
            onResetPinned: widget.onResetPinned,
            formattingDisabled: inTable,
            formattingDisabledTooltip:
                context.l10n.editor.table_format_unavailable,
            emoji: _buildEmojiButton(theme, compact: true),
            tools: _buildMiddleTools(theme, anchored: false),
            contentActions: widget.contentActions == null
                ? null
                : ContentActionsButton(
                    provider: RichContentActions(
                      widget.contentActions!,
                      tableContext: widget.tableContext,
                    ),
                    listenable: Listenable.merge([
                      widget.state,
                      widget.tableContext,
                    ]),
                    iconSize: 19,
                    width: 38,
                    height: 38,
                  ),
            history: [
              for (final redo in [false, true])
                IconButton(
                  focusNode: redo ? _desktopRedoFocus : _desktopUndoFocus,
                  tooltip: _tip(
                    redo ? S.current.toolbar_redo : S.current.toolbar_undo,
                    redo ? 'redo' : 'undo',
                  ),
                  icon: Icon(redo ? AppIcons.redo : AppIcons.undo, size: 19),
                  onPressed: (redo ? canRedo : canUndo)
                      ? () => _runDesktopHistory(redo: redo, inTable: inTable)
                      : null,
                ),
            ],
            controls: [
              if (widget.onSwitchToSource != null)
                ComposerModeButton(
                  rich: true,
                  onPressed: widget.onSwitchToSource,
                ),
            ],
          );
        },
      );
    }
    return ComposerWorkbench(
      topBanner: widget.topBanner,
      toolsAnchor: widget.toolsAnchor,
      onExpandTools: widget.onToggleTools,
      metadata: widget.metaBar,
      controls: [
        if (!PlatformUtils.isDesktop &&
            (widget.contentActions != null || widget.onPointerStart != null))
          ComposerEditingControls(
            children: [
              if (widget.contentActions != null)
                ContentActionsButton(
                  provider: RichContentActions(
                    widget.contentActions!,
                    tableContext: widget.tableContext,
                  ),
                  listenable: Listenable.merge([
                    widget.state,
                    widget.tableContext,
                  ]),
                  iconSize: 17,
                  width: 36,
                  height: 30,
                ),
              if (widget.onPointerStart != null)
                CursorSwipeControl(
                  onPointerStart: widget.onPointerStart,
                  onPointerMove: widget.onPointerMove,
                  onPointerEnd: widget.onPointerEnd,
                  onMove: widget.contentActions?.moveHorizontal,
                  onMoveVertical: widget.contentActions?.moveVertical,
                ),
            ],
          ),
        if (widget.onSwitchToSource != null)
          ComposerModeButton(rich: true, onPressed: widget.onSwitchToSource),
      ],
      tools: ValueListenableBuilder<EditorTableContext?>(
        valueListenable: widget.tableContext,
        builder: (context, table, child) => table == null
            ? child!
            : Tooltip(
                message: context.l10n.editor.table_format_unavailable,
                child: ExcludeFocus(
                  child: AbsorbPointer(
                    child: Opacity(
                      opacity: .45,
                      child: Row(
                        key: const ValueKey('table-format-tools'),
                        children: [
                          _buildEmojiButton(theme),
                          const ComposerToolbarDivider(),
                          Expanded(
                            child: SingleChildScrollView(
                              scrollDirection: Axis.horizontal,
                              child: Row(children: _buildMiddleTools(theme)),
                            ),
                          ),
                          if (widget.onToggleTools != null) ...[
                            const ComposerToolbarDivider(),
                            _buildToolsButton(theme),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
        child: ListenableBuilder(
          listenable: widget.toolbarCoordinator,
          builder: (context, child) {
            final spec = !PlatformUtils.isDesktop
                ? widget.toolbarCoordinator.activeSpec
                : null;
            final owner = widget.toolbarCoordinator.activeOwner;
            if (spec != null && owner != null) {
              return ComposerReplacedToolbarBar(
                coordinator: widget.toolbarCoordinator,
                spec: spec,
                owner: owner,
              );
            }
            return ValueListenableBuilder<ComposerObjectSelection?>(
              valueListenable: widget.objectSelection,
              builder: (context, selection, defaultTools) => selection == null
                  ? defaultTools!
                  : ComposerObjectToolbar(
                      menuAnchorKey: widget.objectToolbarKey,
                      selection: selection,
                      focusScopeNode: widget.objectToolbarFocus,
                      onReturnToEditor: widget.onReturnToEditor,
                    ),
              child: child,
            );
          },
          child: Row(
            children: [
              _buildEmojiButton(theme),
              ComposerToolbarDivider(anchor: widget.toolsAnchor),
              Expanded(
                child: ComposerCompactTools(
                  anchor: widget.toolsAnchor,
                  onSearch: widget.onQuickSearch,
                  onResetPinned: widget.onResetPinned,
                  child: FadingEdgeScrollView(
                    fadeLeft: true,
                    fadeRight: true,
                    fadePixels: 14,
                    child: SingleChildScrollView(
                      scrollDirection: Axis.horizontal,
                      child: Row(children: _buildMiddleTools(theme)),
                    ),
                  ),
                ),
              ),
              if (widget.uploading)
                const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 8),
                  child: SizedBox(
                    width: 15,
                    height: 15,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              if (widget.onToggleTools != null) ...[
                ComposerToolbarDivider(anchor: widget.toolsAnchor),
                _buildToolsButton(theme),
              ],
            ],
          ),
        ),
      ),
    );
  }

  /// 从当前 EditorState 现算光标快照(驱动工具激活态)。
  RichToolSnapshot _snapshotFromState() {
    final state = widget.state;
    final sel = state.selection;
    final block = sel == null ? null : state.textBlockById(sel.extent.blockId);
    return RichToolSnapshot(
      marks: richToolbarMarks(state),
      headingLevel: block?.isHeading == true ? block!.headingLevel : 0,
      isListItem: block?.isListItem ?? false,
      ordered: block?.isListItem == true && block!.ordered,
      inQuote: (block?.quoteDepth ?? 0) > 0,
    );
  }

  /// 两端按固定偏好渲染工具；插入动作与移动端撤销/恢复也可固定，和展开态共用同一执行出口。
  List<Widget> _buildMiddleTools(ThemeData theme, {bool anchored = true}) {
    final ctx = widget.toolContext;
    // 现算:本 State 已监听 state 变化,build 时的值一定是最新光标态
    final snap = _snapshotFromState();
    final ids = widget.visibleToolIds;
    if (ids == null) {
      return [
        if (ctx != null)
          for (final t in richEditorTools)
            _buildRichToolWidget(t, ctx, snap, anchored: anchored),
      ];
    }
    final richById = {for (final tool in richEditorTools) tool.id: tool};
    final insertById = {
      for (final action in widget.insertTools)
        'insert:${action.searchText}': action,
    };
    final actions = widget.contentActions;
    return [
      for (final id in ids.toSet())
        if (anchored && actions != null && (id == 'undo' || id == 'redo'))
          _buildPinnedHistoryButton(actions, redo: id == 'redo')
        else if (ctx != null && richById[id] != null)
          _buildRichToolWidget(richById[id]!, ctx, snap, anchored: anchored)
        else if (insertById[id] != null)
          _insertButton(insertById[id]!, anchored: anchored),
    ];
  }

  Widget _buildRichToolWidget(
    RichEditorTool tool,
    RichToolContext ctx,
    RichToolSnapshot snap, {
    required bool anchored,
  }) {
    final active = tool.isActive?.call(snap) ?? false;
    final enabled = tool.isEnabled?.call(snap) ?? true;
    final label = tool.iconLabelBuilder?.call(snap) ?? tool.iconLabel;
    if (tool.hasMenu) {
      final options = tool.menuOptions!();
      return SwipeDismissiblePopupMenuButton<RichEditorToolOption>(
        tooltip: _tip(tool.label, tool.id),
        requestFocus: PlatformUtils.isDesktop,
        padding: EdgeInsets.zero,
        style: composerToolButtonStyle(
          context,
          active: active,
          compact: !anchored,
        ),
        icon: label != null
            ? _RichHeadingGlyph(label)
            : FaIcon(tool.icon, size: 17),
        itemBuilder: (context) {
          final colors = Theme.of(context).colorScheme;
          return [
            for (final option in options)
              PopupMenuItem<RichEditorToolOption>(
                value: option,
                child: Row(
                  children: [
                    if (option.glyph != null)
                      SizedBox(
                        width: 28,
                        child: Text(
                          option.glyph!,
                          style: TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w700,
                            color: option.isActive?.call(snap) == true
                                ? colors.primary
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    Expanded(
                      child: Text(
                        option.label,
                        style: option.isActive?.call(snap) == true
                            ? TextStyle(
                                color: colors.primary,
                                fontWeight: FontWeight.w600,
                              )
                            : null,
                      ),
                    ),
                    if (option.isActive?.call(snap) == true)
                      Icon(
                        Icons.check_rounded,
                        size: 16,
                        color: context.emphasis.selected,
                      ),
                  ],
                ),
              ),
          ];
        },
        onSelected: (option) {
          void exec() => option.run(ctx);
          anchored ? exec() : _desktopAction(exec);
        },
      );
    }
    return _btn(
      tool.icon,
      _tip(tool.label, tool.id),
      iconLabel: label,
      active: active,
      enabled: enabled,
      anchored: anchored,
      onTap: () => tool.run(ctx),
    );
  }

  Widget _buildPinnedHistoryButton(
    FluxdoEditorContentActions actions, {
    required bool redo,
  }) => ListenableBuilder(
    listenable: widget.state,
    builder: (context, _) {
      final enabled = redo ? actions.canRedo : actions.canUndo;
      return IconButton(
        tooltip: redo ? S.current.toolbar_redo : S.current.toolbar_undo,
        icon: Icon(redo ? AppIcons.redo : AppIcons.undo, size: 19),
        style: composerToolButtonStyle(context),
        onPressed: enabled ? (redo ? actions.redo : actions.undo) : null,
      );
    },
  );

  Widget _insertButton(ComposerToolAction action, {required bool anchored}) {
    final icon = IconTheme.merge(
      data: const IconThemeData(size: 19),
      child: action.icon,
    );
    if (action.children.isNotEmpty) {
      return SwipeDismissiblePopupMenuButton<ComposerToolAction>(
        icon: icon,
        tooltip: action.label,
        requestFocus: PlatformUtils.isDesktop,
        itemBuilder: (_) => [
          for (final child in action.children)
            PopupMenuItem(value: child, child: Text(child.label)),
        ],
        onSelected: (child) =>
            anchored ? child.run() : _desktopAction(child.run),
        padding: EdgeInsets.zero,
        iconSize: 19,
        style: composerToolButtonStyle(context, compact: !anchored),
      );
    }
    return IconButton(
      tooltip: action.label,
      icon: icon,
      style: composerToolButtonStyle(context, compact: !anchored),
      onPressed: anchored ? action.run : () => _desktopAction(action.run),
    );
  }

  /// 标准工具按钮：FaIcon 17 与 Material 图标 19-20 光学体积对齐，H1-H3 用紧凑字标区分。
  Widget _btn(
    FaIconData icon,
    String tooltip, {
    String? iconLabel,
    bool active = false,
    bool enabled = true,
    bool anchored = true,
    required VoidCallback onTap,
  }) {
    return IconButton(
      visualDensity: VisualDensity.standard,
      isSelected: active,
      icon: iconLabel != null
          ? _RichHeadingGlyph(iconLabel)
          : FaIcon(icon, size: 17),
      onPressed: !enabled
          ? null
          : (anchored ? onTap : () => _desktopAction(onTap)),
      tooltip: tooltip,
      style: composerToolButtonStyle(
        context,
        active: active,
        compact: !anchored,
      ),
    );
  }
}

/// 富文本 H1/H2/H3 紧凑单色字标，避免三个标题按钮共用相同 H 图标难以区分。
class _RichHeadingGlyph extends StatelessWidget {
  const _RichHeadingGlyph(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final color = IconTheme.of(context).color;
    return Text(
      label,
      style: TextStyle(
        fontSize: 13,
        fontWeight: FontWeight.w800,
        height: 1.0,
        letterSpacing: -0.5,
        color: color,
      ),
    );
  }
}

/// markdown 多行输入对话框(controller 归本 State 所有 —— 退场动画期
/// 仍存活,dispose 时机正确)。
class _MarkdownInputDialog extends StatefulWidget {
  const _MarkdownInputDialog({
    required this.title,
    required this.confirmLabel,
    this.initialText,
  });

  final String title;
  final String confirmLabel;
  final String? initialText;

  @override
  State<_MarkdownInputDialog> createState() => _MarkdownInputDialogState();
}

class _MarkdownInputDialogState extends State<_MarkdownInputDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 480,
        child: TextField(
          controller: _controller,
          autofocus: true,
          maxLines: 10,
          style: const TextStyle(fontFamily: 'monospace', fontSize: 13),
          decoration: const InputDecoration(
            hintText: '任意 Discourse markdown/bbcode…',
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

/// 单行输入对话框(壳标题编辑用;controller 生命周期同上)。
class _SingleLineInputDialog extends StatefulWidget {
  const _SingleLineInputDialog({
    required this.title,
    required this.initialText,
  });

  final String title;
  final String initialText;

  @override
  State<_SingleLineInputDialog> createState() => _SingleLineInputDialogState();
}

class _SingleLineInputDialogState extends State<_SingleLineInputDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialText,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: TextField(
        controller: _controller,
        autofocus: true,
        onSubmitted: (v) => Navigator.pop(context, v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text),
          child: const Text('应用'),
        ),
      ],
    );
  }
}

/// 逻辑行在文档里的锚点:属于哪个块、在块内的起止偏移。
/// 软换行让一个块可以含多行,块完成规则按行判定就需要这个映射。
class _LineAnchor {
  const _LineAnchor({
    required this.blockIndex,
    required this.start,
    required this.end,
  });

  final int blockIndex;
  final int start;
  final int end;
}
