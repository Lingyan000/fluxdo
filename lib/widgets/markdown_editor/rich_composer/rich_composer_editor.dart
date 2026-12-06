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

import 'insertion_bookmark.dart';

import '../composer_chrome.dart';
import '../composer_panel_height.dart';

import 'dart:async';

import 'semantic_recovery_store.dart';
import '../../../providers/core_providers.dart';
import '../../../services/preloaded_data_service.dart';
import '../../../utils/time_utils.dart';

import 'dart:io' show File;
import 'dart:math' show max;

import 'package:chat_bottom_container/chat_bottom_container.dart';
import 'package:flutter/foundation.dart'
    show
        Uint8List,
        ValueListenable,
        debugPrint,
        kDebugMode,
        listEquals,
        visibleForTesting;
import 'package:material_ui/material_ui.dart';
import 'package:common_ui/common_ui.dart'
    show
        showInteractionDialog,
        SwipeDismissiblePopupMenuButton,
        UiShapesContext,
        UiEmphasisContext;
import 'package:flutter/services.dart';
import 'package:app_icons/app_icons.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show
        BlockNode,
        ImageGridNode,
        TableNode,
        CalloutKind,
        CodeBlockNode,
        PollNode,
        VideoNode,
        EmojiRun,
        ImageRun,
        InlineNode,
        LocalDateRun,
        LinkRun,
        MentionRun,
        NodeFactory;
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:file_picker/file_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:super_clipboard/super_clipboard.dart';
import 'package:m3e_ui/m3e_ui.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart'
    show Consumer, ProviderScope, ProviderSubscription;

import '../../../constants.dart';
import '../../../l10n/s.dart';
import '../ai_content_block.dart';
import '../../../providers/preferences_provider.dart';
import '../../../services/discourse_cache_manager.dart';
import '../../../models/mention_user.dart';
import '../../../services/app_error_handler.dart';
import '../../../services/discourse/discourse_service.dart';
import '../../../services/discourse_cook_service.dart';
import '../../../services/emoji_alias_service.dart';
import '../../../services/emoji_handler.dart';
import '../../../utils/clipboard_image_native.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/fluxdo_render_callbacks.dart';
import '../../../utils/link_launcher.dart';
import '../../../utils/platform_utils.dart';
import '../../../utils/url_helper.dart';
import '../../common/fading_edge_scroll_view.dart';
import '../../common/smart_avatar.dart';
import '../../content/discourse_html_content/image_utils.dart';
import '../../mention/mention_autocomplete.dart';
import '../../mention/mention_candidate_list.dart';
import '../composer_workbench.dart';
import '../composer_table_panel.dart';
import '../composer_anchored_panel.dart';
import '../composer_tool_style.dart';
import '../composer_object_toolbar.dart';
import '../composer_object_surface.dart';
import '../composer_block_picker.dart';
import '../composer_block_hover.dart';
import '../composer_object_controller.dart';
import '../composer_object_pointer_region.dart';
import '../composer_desktop_layout.dart';
import '../composer_desktop_workbench.dart';
import '../composer_tools_panel.dart';
import '../composer_quick_panel.dart';
import '../composer_tools_anchor.dart';
import '../composer_view_mode_switcher.dart';
import '../content_actions_button.dart';
import '../content_actions_providers.dart';
import '../emoji_popover.dart';
import '../emoji_sticker_panel.dart';
import '../image_upload_dialog.dart';
import '../uploads/task_controller.dart';
import '../uploads/upload_task_panel.dart';
import '../link_insert_dialog.dart';
import '../poll_builder_dialog.dart';
import '../template_insert_dialog.dart';
import '../composer_shortcuts.dart' show composerShortcutHint;
import '../markdown_toolbar.dart' show MarkdownToolbarState;
import '../../crypto/crypto_encrypt_sheet.dart';
import 'callout_edit_dialog.dart';
import 'block_completion_rules.dart';
import 'composer_raw_mirror.dart';
import 'semantic_composer_codec.dart';
import 'rich_editor_tools.dart';
import 'html_to_markdown.dart';
import 'local_date_edit_dialog.dart';
import '../media_upload_helper.dart';
import '../live_photo_upload.dart';
import '../../media_player/live_photo.dart';
import '../../../services/live_photo/live_photo_picker.dart';
import '../../../services/toast_service.dart';
import '../cursor_swipe_control.dart';
import '../voice_recorder_sheet.dart';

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
    this.onFallbackToPlain,
    this.onSwitchToSource,
    this.semanticCodec,
  });

  /// 可注入编解码边界；生产默认使用 Discourse 的严格 cook 门禁。
  final SemanticComposerCodec? semanticCodec;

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

  /// 初始导入失败(cook 不可用/草稿含不可解析内容)时回调 —— 宿主应
  /// 切回纯文本 MarkdownEditor。
  final VoidCallback? onFallbackToPlain;

  /// 用户主动点"源码模式"按钮。调用前编辑器已 flushToController
  /// (controller.text 即最新 markdown),宿主直接换 MarkdownEditor
  /// 即可,内容无缝衔接。null 时不显示切换按钮。
  final VoidCallback? onSwitchToSource;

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
        next.editor.enterInsertsSoftBreak = _enterSoftBreakPref;
        next.editor.mode = _liveRenderPref ? EditorMode.ir : EditorMode.wysiwyg;
        _serializeDebounce?.cancel();
        _serializeDeadline?.cancel();
        final previous = _session;
        previous?.editor.removeListener(_onDocChanged);
        _rawMirror.dispose();
        widget.controller.value = TextEditingValue(
          text: raw,
          selection: TextSelection.collapsed(offset: raw.length),
        );
        _rawMirror = ComposerRawMirror(
          widget.controller,
          onExternalChange: _fallbackPreservingRaw,
        )..install(exported: exported, revision: next.editor.docRevision);
        next.editor.addListener(_onDocChanged);
        setState(() {
          _session = next;
          _chromeDocRevision = next.editor.docRevision;
        });
        pending = null;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => previous?.dispose(),
        );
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
  bool _importing = true;
  bool _needsInitialEmptyPrefsSync = false;
  int _replaceDocumentGeneration = 0;
  late final _uploads = UploadTaskController(onCompleted: _completeUpload);
  final Map<String, String> _uploadBlocks = {};
  final Map<String, String?> _uploadGrids = {};
  final Set<String> _placeholderNodes = {};
  final Map<String, PreparedMediaUpload> _uploadMedia = {};
  bool get hasPendingUploads =>
      _uploads.hasPending ||
      _uploadBlocks.keys.any(
        (id) => _uploads.tasks.any(
          (task) => task.id == id && task.phase == UploadTaskPhase.succeeded,
        ),
      ) ||
      _uploadingCount > 0;

  /// 外部拖放/平台上传入口，同样使用语义临时节点及任务控制器。
  void queueUpload(
    String path,
    String name, {
    bool image = false,
    required UploadExecutor execute,
  }) => _queueUpload(path, name, image: image, execute: execute);

  void _queueUpload(
    String path,
    String name, {
    bool image = false,
    String? gridId,
    PreparedMediaUpload? media,
    EditorSelection? insertionSelection,
    UploadExecutor? execute,
  }) {
    final editor = _editor;
    if (editor == null || _documentReplaced) return;
    if (gridId != null) {
      final index = editor.indexOfBlock(gridId);
      if (index < 0 ||
          editor.blocks[index] is! IslandBlock ||
          (editor.blocks[index] as IslandBlock).node is! ImageGridNode) {
        return;
      }
    }
    final ids = _uploads.addBatch([
      UploadTaskRequest(
        path: path,
        name: name,
        isImage: image,
        execute:
            execute ??
            media?.execute ??
            ((token, progress) => image
                ? DiscourseService().uploadImage(
                    path,
                    cancelToken: token,
                    onProgress: progress,
                  )
                : DiscourseService().uploadFile(
                    path,
                    cancelToken: token,
                    onProgress: progress,
                  )),
      ),
    ]);
    final id = ids.single;
    if (gridId != null) {
      _uploadGrids[id] = gridId;
      setState(() {});
      return;
    }
    if (media != null) _uploadMedia[id] = media;
    final selection =
        insertionSelection ??
        editor.selection ??
        EditorSelection.collapsed(
          EditorPosition(
            blockId: editor.blocks.last.id,
            offset: editor.blocks.last.selectionLength,
          ),
        );
    final current = insertionSelection != null && editor.selection != selection
        ? InsertionBookmark(editor)
        : null;
    try {
      _session!.insertTransientAtSelection(
        id,
        SemanticNode('pending_upload'),
        selection: selection,
      );
      if (current != null && current.valid) {
        editor.updateSelection(current.selection);
      }
    } finally {
      current?.dispose();
    }
    final blockId = _session!.transientBlockIds(id).single;
    _placeholderNodes.add(blockId);
    _uploadBlocks[id] = blockId;
    _uploadGrids[id] = gridId;
    setState(() {});
  }

  void _onUploadsChanged() {
    scheduleMicrotask(() {
      if (!mounted || _documentReplaced) return;
      final ids = _uploads.tasks.map((task) => task.id).toSet();
      for (final id in {..._uploadBlocks.keys, ..._uploadGrids.keys}.toList()) {
        if (!ids.contains(id)) _removeUpload(id);
      }
      setState(() {});
    });
  }

  Widget? _buildUploadPlaceholder(BuildContext context, BlockNode node) {
    if (!_placeholderNodes.contains(node.id)) return null;
    final taskId = _uploadBlocks.entries
        .where((entry) => entry.value == node.id)
        .firstOrNull
        ?.key;
    if (taskId == null) return const SizedBox.shrink();
    final tasks = _uploads.tasks.where((task) => task.id == taskId);
    if (tasks.isEmpty) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: _uploads,
      builder: (context, _) {
        final current = _uploads.tasks.where((item) => item.id == taskId);
        if (current.isEmpty) return const SizedBox.shrink();
        return UploadTaskCard(controller: _uploads, task: current.single);
      },
    );
  }

  bool _needsUploadPanel(UploadTask task) {
    if (task.phase == UploadTaskPhase.succeeded) return false;
    final editor = _editor;
    if (editor == null) return true;
    final blockId = _uploadBlocks[task.id];
    if (blockId != null &&
        _placeholderNodes.contains(blockId) &&
        editor.indexOfBlock(blockId) >= 0) {
      return false;
    }
    final gridId = _uploadGrids[task.id];
    final gridIndex = gridId == null ? -1 : editor.indexOfBlock(gridId);
    if (gridIndex >= 0) {
      final block = editor.blocks[gridIndex];
      if (block is IslandBlock && block.node is ImageGridNode) return false;
    }
    return true;
  }

  void _removeUpload(String id) {
    final block = _uploadBlocks.remove(id);
    _uploadGrids.remove(id);
    _uploads.remove(id);
    _uploadMedia.remove(id);
    if (_session == null || block == null) return;
    // 同时清理当前、撤销和重做来源，不能用旧历史补丁复活上传。
    _session!.resolveTransient(id);
    _placeholderNodes.remove(block);
  }

  Future<void> _completeUpload(UploadTask task, UploadResult result) async {
    final editor = _editor;
    final targetGrid = _uploadGrids[task.id];
    if (mounted && !_documentReplaced && editor != null && targetGrid != null) {
      final index = editor.indexOfBlock(targetGrid);
      if (index < 0) return;
      final block = editor.blocks[index];
      if (block is! IslandBlock || block.node is! ImageGridNode) return;
      final node = block.node as ImageGridNode;
      final selection = editor.selection;
      editor.replaceBlockRange(index, index, [
        IslandBlock(
          id: block.id,
          node: ImageGridNode(
            id: node.id,
            columns: node.columns,
            mode: node.mode,
            images: [
              ...node.images,
              ImageRun(
                src: result.shortUrl,
                alt: task.name,
                width: result.width?.toDouble(),
                height: result.height?.toDouble(),
              ),
            ],
          ),
        ),
      ], selection: selection);
      _uploadGrids.remove(task.id);
      if (result.url != null) {
        DiscourseImageUtils.seedUploadUrl(result.shortUrl, result.url!);
      }
      return;
    }
    final blockId = _uploadBlocks[task.id];
    if (!mounted || _documentReplaced || editor == null || blockId == null) {
      return;
    }
    final session = _session!;
    final size = result.humanFilesize;
    final fragment = task.isImage && !_uploadMedia.containsKey(task.id)
        ? SemanticNode(
            'doc',
            content: [
              SemanticNode(
                'paragraph',
                content: [
                  SemanticNode(
                    'image',
                    attrs: {
                      'src': result.shortUrl,
                      'alt': task.name,
                      if (result.width != null) 'width': result.width,
                      if (result.height != null) 'height': result.height,
                    },
                  ),
                ],
              ),
            ],
          )
        : (await _semanticCodec.import(
            _uploadMedia[task.id]?.markdown(result) ??
                '[${result.originalFilename}|attachment](${result.shortUrl})'
                    '${size == null ? '' : ' ($size)'}',
          )).document;
    if (!mounted ||
        _documentReplaced ||
        !identical(session, _session) ||
        _uploadBlocks[task.id] != blockId) {
      return;
    }
    if (fragment == null) {
      // 失败保留发布门禁，不能静默丢失已经上传的附件。
      throw StateError('附件正文转换失败');
    }
    // 即使占位已撤销也清理 redo，但不会在当前文档重新插入。
    session.resolveTransientFragment(task.id, fragment);
    _uploadBlocks.remove(task.id);
    _uploadGrids.remove(task.id);
    _uploadMedia.remove(task.id);
    _placeholderNodes.remove(blockId);
    if (result.url != null) {
      DiscourseImageUtils.seedUploadUrl(result.shortUrl, result.url!);
    }
  }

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
    if (!identical(oldWidget.controller, widget.controller)) {
      _fallbackPreservingRaw();
    }
  }

  bool _showEmojiPanel = false;

  /// 编辑器焦点(注入 FluxdoEditor;键盘⇄表情面板联动的锚)。
  late final FocusNode _editorFocus =
      widget.focusNode ?? FocusNode(debugLabel: 'RichComposer');
  bool get _ownsFocus => widget.focusNode == null;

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

  /// 键盘/表情面板容器(MarkdownEditor 同款:键盘态占位、表情态等高
  /// 面板、无键盘时底部安全区 —— 切换零跳变)。
  final _panelController = ChatBottomPanelContainerController<_RichPanelType>();
  _RichPanelType _currentPanel = _RichPanelType.none;
  bool _returningToKeyboard = false;

  /// 用户意图面板(防焦点竞争:表情面板打开期间焦点变化不得关面板)。
  _RichPanelType _intendedPanel = _RichPanelType.none;

  bool get _isDesktop => PlatformUtils.isDesktop;

  /// EmojiStickerPanel 实例缓存(MarkdownEditor 同款:防 setState 级联
  /// 重建整个 emoji grid)。
  Widget? _emojiPanelChild;

  /// 桌面端表情悬浮弹层控制器(MarkdownEditor 同款;移动端 null)
  EmojiPopoverController? _emojiPopover;
  final _toolsAnchor = ComposerToolsAnchor();

  /// 从 `:` 浮层的「更多」进面板时带过去的搜索词(消费一次即清)。
  String? _emojiPanelInitialSearch;

  // mention 补全状态
  final LayerLink _mentionLink = LayerLink();
  OverlayEntry? _mentionOverlay;
  List<MentionItem> _mentionCandidates = const [];

  /// mention 浮层的键盘选中项(回车/Tab 确认;候选刷新时归零)。
  int _mentionSelected = 0;
  String _mentionQuery = '';
  String? _mentionActiveBlockId;
  int? _mentionActiveStart;
  int? _mentionPendingSpaceStart;
  Timer? _mentionDebounce;

  // `:` emoji 补全状态(与 mention 同构,但候选来自本地别名索引,不防抖 ——
  // 索引在会话开始时一次性拉好,之后每次按键都是内存里过滤)
  OverlayEntry? _emojiOverlay;
  List<EmojiAliasHit> _emojiCandidates = const [];

  /// 选中项。取值 0..N-1 为候选,== N 为末行「更多」。
  int _emojiSelected = 0;
  String? _emojiQuery;

  /// 浮层里最多几条真候选(第 6 行固定是「更多」)。
  static const int _emojiCandidateLimit = 5;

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
    _toolsAnchor.contextExtent.addListener(_tableExtentChanged);
    _rawMirror = ComposerRawMirror(
      widget.controller,
      onExternalChange: _fallbackPreservingRaw,
    );
    _uploads.addListener(_onUploadsChanged);
    // 预热 cook 引擎:551K JS bundle 的同步 eval 挪到打开编辑器时,
    // 否则落在首次序列化触发预览 cook 的时刻 —— 表现为"打第一个字超卡"。
    DiscourseCookService().warmUp();
    if (_isDesktop) {
      _emojiPopover = EmojiPopoverController()
        ..addListener(_onEmojiPopoverChanged);
    }
    if (kDebugMode) EditorImeClient.debugLogging = true;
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
  }

  /// 弹层开合同步 _showEmojiPanel(驱动工具栏表情按钮高亮)
  void _onEmojiPopoverChanged() {
    if (!mounted) return;
    final isOpen = _emojiPopover?.isOpen ?? false;
    if (_showEmojiPanel != isOpen) {
      setState(() => _showEmojiPanel = isOpen);
    }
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
      pendingSession = null;
      _recoveryScope ??= _currentRecoveryScope();
      await _readRecoveries();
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
    if (_returningToKeyboard &&
        MediaQuery.viewInsetsOf(context).bottom >= _panelHeight - 1) {
      _returningToKeyboard = false;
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

  void _finishKeyboardHandoff() {
    if (mounted && _returningToKeyboard) {
      setState(() => _returningToKeyboard = false);
    }
  }

  @override
  void dispose() {
    _uploads.dispose();
    _recoveryUserSub?.close();
    _prefsSub?.close();
    // 镜像 debounce(800ms)窗口内的最后编辑先落盘到 controller ——
    // unmount 后序遍历,子先于宿主 dispose,此刻 controller 还活着、
    // 宿主的草稿监听也还挂着;不 flush 的话宿主 dispose 里的兜底草稿
    // 保存读到旧文本(丢最后一句话)。
    flushToController();
    _rawMirror.dispose();
    _toolsAnchor.contextExtent.removeListener(_tableExtentChanged);
    _toolsAnchor.dispose();
    _emojiPopover?.dispose();
    _serializeDebounce?.cancel();
    _mentionDebounce?.cancel();
    _removeMentionOverlay();
    _removeEmojiOverlay();
    EmojiAliasService().invalidate();
    _linkToolbarOverlay?.remove();
    _removeBlockPicker();
    _objectSelection.dispose();
    _tableContext.dispose();
    if (_ownsFocus) _editorFocus.dispose();
    _editorAreaFocus.dispose();
    _scrollController.dispose();
    _editor?.removeListener(_onDocChanged);
    _session?.dispose();
    super.dispose();
  }

  /// 预览返回时恢复输入连接；关闭面板留下的只读状态不能带回来。
  void resumeEditing() {
    _editorFocus.requestFocus();
    if (!_isDesktop) {
      _panelController.updatePanelType(ChatBottomPanelType.keyboard);
      SystemChannels.textInput.invokeMethod('TextInput.show');
    }
  }

  void _switchToSource() {
    if (hasPendingUploads) {
      ToastService.showError(UploadTaskLabels.of(context).pendingSubmit);
      return;
    }
    if (!flushToController()) return;
    widget.onSwitchToSource?.call();
  }

  bool _toolsOpen = false;

  Future<void>? _toolsTask;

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
        _toolsAnchor.reopen();
      }
      return _toolsTask ?? Future.value();
    }
    return _toolsTask = _presentTools(quick: false);
  }

  Future<void> _presentTools({required bool quick}) async {
    final editor = _editor;
    if (editor == null || _toolsOpen) return;
    setState(() => _toolsOpen = true);
    final container = ProviderScope.containerOf(context, listen: false);
    final selection = editor.selection;
    final toolContext = _buildToolContext(editor);
    final snapshot = _buildToolSnapshot(editor);
    final keyboardWasVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    closeEmojiPanel();
    void run(VoidCallback action) {
      if (!mounted) return;
      if (selection != null) editor.updateSelection(selection);
      resumeEditing();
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
      if (mounted) setState(() => _toolsOpen = false);
    }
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
    for (final entry in _uploadGrids.entries.toList()) {
      if (entry.value == null) continue;
      final index = _editor!.indexOfBlock(entry.value!);
      if (index < 0 ||
          _editor!.blocks[index] is! IslandBlock ||
          (_editor!.blocks[index] as IslandBlock).node is! ImageGridNode) {
        _uploadGrids.remove(entry.key);
        _uploads.remove(entry.key);
      }
    }
    // 占位暂时不在当前快照可能只是 undo；保留任务关联，完成/取消统一
    // resolveTransient 映射历史，禁止在监听中修改正文或清理旧扁平历史。
    final revision = _editor?.docRevision ?? 0;
    final documentChanged = revision != _chromeDocRevision;
    if (documentChanged && mounted) {
      _chromeDocRevision = revision;
      ComposerChromeScope.maybeOf(context)?.reveal();
    }
    // 只在「空 ↔ 非空」翻转时重建(hint 显隐依赖它);普通打字不 setState ——
    // FluxdoEditor 内部自己监听 state 重建,整个 composer 跟着每字全量
    // rebuild 是纯浪费(打字卡顿嫌疑之一)。
    final empty = _editor?.isEmptyDocument ?? true;
    if (empty != _lastIsEmpty && mounted) {
      setState(() => _lastIsEmpty = empty);
    }
    if (documentChanged) {
      _serializeDebounce?.cancel();
      // 停顿 800ms 后回写，持续输入最长等待 1 秒，兼顾镜像开销和本地快照及时性。
      _serializeDeadline ??= Timer(
        const Duration(seconds: 1),
        flushToController,
      );
      _serializeDebounce = Timer(const Duration(milliseconds: 800), () {
        if (!mounted) return;
        final sw = Stopwatch()..start();
        flushToController();
        if (kDebugMode && sw.elapsedMilliseconds > 8) {
          debugPrint(
            '[RichComposer] serialize+mirror ${sw.elapsedMilliseconds}ms',
          );
        }
      });
    }
    _updateSlashQuery();
    if (_blockPicker != null) {
      _dismissMention();
      _dismissEmoji();
    } else {
      _updateMentionQuery();
      _updateEmojiQuery();
    }
  }

  /// 导入期间尚未产生编辑，关闭可沿用原文；已有文档必须先回写最新内容。
  /// 提交和切换视图仍使用 flushToController，等待导入及校验完成。
  bool prepareToClose() {
    if (_importing && !_documentReplaced && _rawMirror.isCurrent) return true;
    return flushToController();
  }

  /// 立即序列化(宿主提交前调用,确保 controller 是最新;镜像 debounce
  /// 窗口内提交也不丢内容)。
  bool flushToController() {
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
      return _rawMirror.isCurrent;
    } catch (error) {
      debugPrint('[RichComposer] 导出失败，保留已有原文：${error.runtimeType}');
      // 保留当前语义树，允许重试；不能卸载后将旧镜像误当成最新正文。
      _backupFailedExport();
      return false;
    }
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
    _documentReplaced = true;
    _replaceDocumentGeneration++;
    _rawMirror.invalidate();
    for (final task in _uploads.tasks.toList()) {
      _uploads.remove(task.id);
    }
    _uploadBlocks.clear();
    _uploadGrids.clear();
    _serializeDebounce?.cancel();
    _serializeDeadline?.cancel();
  }

  /// 原地替换为另一份 Markdown 文档（如异步分类模板），不销毁编辑器宿主与
  /// header，避免正在标题输入框键入时失焦或中断输入法。
  /// 若导入期间用户已改动正文，则放弃替换以保留用户输入。
  Future<bool> replaceDocumentFromRaw(String raw) async {
    if (!mounted || _documentReplaced) return false;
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
      next.editor.enterInsertsSoftBreak = _enterSoftBreakPref;
      next.editor.mode = _liveRenderPref ? EditorMode.ir : EditorMode.wysiwyg;
      _serializeDebounce?.cancel();
      _serializeDeadline?.cancel();
      _serializeDeadline = null;
      final previous = _session;
      previous?.editor.removeListener(_onDocChanged);
      _rawMirror.dispose();
      widget.controller.value = TextEditingValue(
        text: raw,
        selection: TextSelection.collapsed(offset: raw.length),
      );
      _rawMirror = ComposerRawMirror(
        widget.controller,
        onExternalChange: _fallbackPreservingRaw,
      )..install(exported: exported, revision: next.editor.docRevision);
      next.editor.addListener(_onDocChanged);
      setState(() {
        _session = next;
        _importing = false;
        _chromeDocRevision = next.editor.docRevision;
      });
      pending = null;
      WidgetsBinding.instance.addPostFrameCallback((_) => previous?.dispose());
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
  // 斜杠菜单(段首 `/` 唤起块插入 —— 类 Notion)
  // -----------------------------------------------------------------

  ComposerBlockPickerController? _blockPicker;
  bool _pickerFromSlash = false;
  String? _pickerBlockId;
  String _slashPrefix = '';
  int _slashLineStart = 0;
  (String, int, String)? _dismissedSlash;
  bool _executingBlockCommand = false;

  /// 光标全局矩形(FluxdoEditor 帧后上抛;斜杠/mention 浮层锚定用)。
  Rect? _caretGlobalRect;

  /// 浮层按键拦截(编辑器 onKeyEvent 首先调):斜杠菜单激活时接管
  /// 上下/回车/Tab/Esc。
  bool _interceptKeyEvent(KeyEvent event) {
    if (_editor?.hasComposing != true &&
        _blockPicker?.handleKey(event) == true) {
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
      _dismissObject();
      return true;
    }

    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    // Cmd/Ctrl+K 插入链接(对齐 Discourse composer;内核不处理 keyK,
    // 弹窗动作属宿主层 —— 与剪贴板三键同理不进纯状态层)。可逆动作
    // (弹窗可取消)→ 用宽松版判定,与内核格式快捷键同口径。
    if (_blockPicker == null &&
        event.logicalKey == LogicalKeyboardKey.keyK &&
        primaryModifierHeldForReversibleAction(event)) {
      _insertLink();
      return true;
    }
    // mention 浮层的键盘导航(此前完全没接 —— 回车会穿透到编辑器变成
    // 分段,选不中候选人)。放在 slash 之前:两者不会同时开。
    if (_mentionOverlay != null && _mentionCandidates.isNotEmpty) {
      final n = _mentionCandidates.length;
      switch (event.logicalKey) {
        case LogicalKeyboardKey.arrowDown:
          setState(() => _mentionSelected = (_mentionSelected + 1) % n);
          _mentionOverlay!.markNeedsBuild();
          return true;
        case LogicalKeyboardKey.arrowUp:
          setState(() => _mentionSelected = (_mentionSelected - 1 + n) % n);
          _mentionOverlay!.markNeedsBuild();
          return true;
        case LogicalKeyboardKey.enter:
        case LogicalKeyboardKey.numpadEnter:
        case LogicalKeyboardKey.tab:
          _insertMention(_mentionCandidates[_mentionSelected.clamp(0, n - 1)]);
          return true;
        case LogicalKeyboardKey.escape:
          _dismissMention();
          return true;
      }
    }
    // emoji 浮层键盘导航。可选项 = 候选数 + 1(末行「更多」)。
    if (_emojiOverlay != null && _emojiCandidates.isNotEmpty) {
      final n = _emojiCandidates.length + 1;
      switch (event.logicalKey) {
        case LogicalKeyboardKey.arrowDown:
          setState(() => _emojiSelected = (_emojiSelected + 1) % n);
          _emojiOverlay!.markNeedsBuild();
          return true;
        case LogicalKeyboardKey.arrowUp:
          setState(() => _emojiSelected = (_emojiSelected - 1 + n) % n);
          _emojiOverlay!.markNeedsBuild();
          return true;
        case LogicalKeyboardKey.enter:
        case LogicalKeyboardKey.numpadEnter:
        case LogicalKeyboardKey.tab:
          if (_emojiSelected >= _emojiCandidates.length) {
            _openEmojiPanelWithQuery();
          } else {
            _commitEmoji(_emojiCandidates[_emojiSelected].name);
          }
          return true;
        case LogicalKeyboardKey.escape:
          _dismissEmoji();
          return true;
      }
    }
    // 回车 = 软换行(默认)。放在块完成规则**之后**判定,见下面那段:
    // ```围栏 / 表格这类收尾仍然要吃掉回车。
    // 块完成规则(回车触发):```围栏 / $$公式 / |表格| / 成对 HTML。
    // 这些结构的收尾时机天然是回车 —— 其余块级规则(`# `/`- `/`> `)
    // 敲空格即可判定,围栏后面还要打语言名,不能一见第三个反引号就转。
    final isEnterKey =
        event.logicalKey == LogicalKeyboardKey.enter ||
        event.logicalKey == LogicalKeyboardKey.numpadEnter;
    // Cmd/Ctrl+Enter 是宿主的**发送**快捷键,这里一个字节都不能碰 ——
    // 内核的回车分支本来就有 `when !primary` 放行它冒泡,宿主拦截层
    // 漏掉同一守卫会把发送吞掉(实测回归:加软换行后 Ctrl+Enter 失灵)。
    // 用内核的 primaryModifierHeld:发送类判定只认 HardwareKeyboard
    // 真实状态(不吃补偿窗口,杜绝 Ctrl 假抬起后纯回车误发帖);内核
    // Enter 路由等可逆操作才吃补偿。两边口径由内核统一拆分。
    final primaryEnter = isEnterKey && primaryModifierHeld(event);
    if (kDebugMode && isEnterKey) {
      debugPrint(
        '[RichComposer] enter primary=$primaryEnter shift=${shiftModifierHeld()} '
        'sel=${_editor?.selection} blocks=${_editor?.blocks.length}',
      );
    }
    if (_mentionOverlay == null &&
        _blockPicker == null &&
        _emojiOverlay == null &&
        !primaryEnter &&
        !shiftModifierHeld() &&
        isEnterKey) {
      // 左右方向键走到岛(分割线/表格/代码块…)上时,内核会把整个岛
      // 选中 —— 此时回车 = 进去改它的源码。岛是只读块,没有这条键盘
      // 路径就只剩双击一种入口,纯键盘操作根本改不了已插入的 `***`。
      if (_tryEditSelectedIsland()) {
        if (kDebugMode) debugPrint('[RichComposer] enter -> editIsland');
        return true;
      }
      if (_tryBlockCompletion()) {
        if (kDebugMode) debugPrint('[RichComposer] enter -> blockCompletion');
        return true;
      }
    }
    // 软换行:回车插 `\n`(cook 成 <br>,与 Discourse 网页版 composer 一致),
    // Shift+回车才新建段落;设置关掉时两者互换。块完成规则已在上面吃掉了
    // 它该吃的回车,走到这里的就是纯粹的换行意图。
    if (_mentionOverlay == null &&
        _blockPicker == null &&
        _emojiOverlay == null &&
        !primaryEnter &&
        isEnterKey &&
        // 用内核权威判定:直接读 HardwareKeyboard 时,输入法切中英文
        // 吞掉的 Shift key-up 会让「回车=软换行」被反转成分段。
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
    if (_blockPicker != null) {
      return _blockPicker!.handleLogicalKey(LogicalKeyboardKey.enter);
    }
    if (_mentionOverlay != null && _mentionCandidates.isNotEmpty) {
      final n = _mentionCandidates.length;
      _insertMention(_mentionCandidates[_mentionSelected.clamp(0, n - 1)]);
      return true;
    }
    if (_emojiOverlay != null && _emojiCandidates.isNotEmpty) {
      if (_emojiSelected >= _emojiCandidates.length) {
        _openEmojiPanelWithQuery();
      } else {
        _commitEmoji(_emojiCandidates[_emojiSelected].name);
      }
      return true;
    }
    if (_tryEditSelectedIsland()) return true;
    if (_tryBlockCompletion()) return true;
    return false;
  }

  /// 候选:(关键字集, 标签, 图标, 动作)。关键字含中文与英文别名。
  List<(List<String>, String, IconData, Future<void> Function())>
  get _blockCommands => [
    (
      ['paragraph', 'text', '正文', '段落'],
      '正文',
      Icons.title_rounded,
      () async => _applyBlockCommand((s) => s.setHeading(null)),
    ),
    (
      ['h1', 'heading', '标题', 'bt'],
      '标题 1',
      Icons.title_rounded,
      () async => _applyBlockCommand((s) => s.setHeading(1)),
    ),
    (
      ['h2', '标题2'],
      '标题 2',
      Icons.title_rounded,
      () async => _applyBlockCommand((s) => s.setHeading(2)),
    ),
    (
      ['h3', '标题3'],
      '标题 3',
      Icons.title_rounded,
      () async => _applyBlockCommand((s) => s.setHeading(3)),
    ),
    (
      ['h4', '标题4'],
      '标题 4',
      Icons.title_rounded,
      () async => _applyBlockCommand((s) => s.setHeading(4)),
    ),
    (
      ['h5', '标题5'],
      '标题 5',
      Icons.title_rounded,
      () async => _applyBlockCommand((s) => s.setHeading(5)),
    ),
    (
      ['h6', '标题6'],
      '标题 6',
      Icons.title_rounded,
      () async => _applyBlockCommand((s) => s.setHeading(6)),
    ),
    (
      ['ul', 'list', '列表', 'lb', 'wxlb'],
      '无序列表',
      Icons.format_list_bulleted_rounded,
      () async => _applyBlockCommand((s) => s.toggleList(ordered: false)),
    ),
    (
      ['ol', '有序', 'yxlb'],
      '有序列表',
      Icons.format_list_numbered_rounded,
      () async => _applyBlockCommand((s) => s.toggleList(ordered: true)),
    ),
    (
      ['quote', '引用', 'yy'],
      '引用',
      Icons.format_quote_rounded,
      () async => _applyBlockCommand((s) => s.toggleQuote()),
    ),
    (
      ['table', '表格', 'bg'],
      '表格',
      Icons.table_chart_outlined,
      () async =>
          insertMarkdownSnippet('| 列 1 | 列 2 |\n|---|---|\n| 内容 | 内容 |'),
    ),
    (
      ['code', '代码', 'dm'],
      '代码块',
      Icons.code_rounded,
      () async => insertMarkdownSnippet('```dart\n// 代码\n```'),
    ),
    for (final block in AiContentBlock.available)
      (
        ['ai-${block.name}', 'ai', block.name],
        block.label(context.l10n),
        block.icon,
        () => _insertAiContent(block),
      ),
    (
      ['math', '公式', 'gs'],
      '公式块',
      Icons.functions_rounded,
      () async => insertMarkdownSnippet(
        r'$$'
        '\nE=mc^2\n'
        r'$$',
      ),
    ),
    (
      ['hr', 'divider', '分隔', 'fgx'],
      '分隔线',
      Icons.horizontal_rule_rounded,
      () async => insertMarkdownSnippet('---'),
    ),
    (
      ['details', '折叠', 'zd'],
      '折叠详情',
      Icons.expand_circle_down_outlined,
      () async => insertMarkdownSnippet('[details="点开看"]\n折叠内容\n[/details]'),
    ),
    (
      ['spoiler', '剧透', 'jt'],
      '剧透遮罩',
      Icons.blur_on_rounded,
      () async => insertMarkdownSnippet('[spoiler]\n剧透内容\n[/spoiler]'),
    ),
    (
      ['date', '日期', '时间', 'rq', 'sj'],
      '日期时间',
      Icons.event_rounded,
      () async => _insertLocalDate(),
    ),
    (
      ['image', '图片', 'tp'],
      '上传图片',
      Icons.image_outlined,
      () async => _pickAndUploadImages(),
    ),
    (
      ['callout', '标注', 'bz', 'note'],
      '标注 Callout',
      Icons.sticky_note_2_outlined,
      () async => _insertCallout(),
    ),
    (
      ['link', '链接', 'lj'],
      '插入链接',
      Icons.link_rounded,
      () async => _insertLink(),
    ),
    (
      ['audio', '音频', 'yp'],
      '上传音频',
      Icons.audiotrack_rounded,
      () async => _pickAndInsertMedia(isAudio: true),
    ),
    (
      ['video', '视频', 'sp'],
      '上传视频',
      Icons.videocam_outlined,
      () async => _pickAndInsertMedia(isAudio: false),
    ),
    (
      ['voice', '语音', 'luyin'],
      '语音消息',
      Icons.mic_rounded,
      () async => _recordAndInsertVoice(),
    ),
    (
      ['poll', '投票', 'vote', 'tp2'],
      '投票',
      Icons.poll_rounded,
      () async => _insertPoll(),
    ),
    (
      ['template', '模板', 'mb'],
      '我的模板',
      Icons.assignment_outlined,
      () async => _insertTemplate(),
    ),
  ];

  static final _slashQueryRe = RegExp(r'^/([^/\n]*)$');

  void _updateSlashQuery() {
    final editor = _editor;
    if (editor == null || _executingBlockCommand) return;
    if (_blockPicker != null &&
        (!_pickerFromSlash || _blockPicker!.searchFocus.hasFocus)) {
      return;
    }
    if (editor.hasComposing) return;
    final selection = editor.selection;
    final block = selection == null || !selection.isCollapsed
        ? null
        : editor.textBlockById(selection.extent.blockId);
    final caret = block == null
        ? 0
        : selection!.extent.offset.clamp(0, block.content.length);
    final lineStart = block == null || caret == 0
        ? 0
        : block.content.text.lastIndexOf('\n', caret - 1) + 1;
    final prefix = block == null
        ? ''
        : block.content.text.substring(lineStart, caret);
    final match = _slashQueryRe.firstMatch(prefix);
    if (block == null || match == null) {
      _dismissSlash(restoreFocus: false, suppressReopen: false);
      _dismissedSlash = null;
      return;
    }
    if (_dismissedSlash == (block.id, lineStart, prefix)) return;
    _dismissedSlash = null;
    // A new valid prefix may arrive before the old close animation ends.
    // Retire that session immediately so it cannot swallow the new trigger.
    if (_blockPicker?.isClosing == true) _removeBlockPicker();
    if (_blockPicker != null &&
        _pickerBlockId == block.id &&
        _slashLineStart == lineStart) {
      _slashPrefix = prefix;
      _blockPicker!.updateQuery(match.group(1)!);
      _blockPicker!.refreshAnchor();
      return;
    }
    _removeBlockPicker();
    unawaited(
      _presentBlockPicker(
        EditorBlockTarget(block.id),
        anchor:
            _caretGlobalRect ??
            _contentActions.objectBounds(EditorBlockTarget(block.id)) ??
            Rect.zero,
        fromSlash: true,
        prefix: prefix,
        lineStart: lineStart,
      ),
    );
  }

  Future<void> _applyBlockCommand(void Function(EditorState) command) async {
    final editor = _editor;
    if (editor != null) command(editor);
  }

  void _dismissSlash({bool restoreFocus = true, bool suppressReopen = true}) {
    if (_pickerFromSlash) {
      _blockPicker?.dismiss(
        restoreFocus: restoreFocus,
        suppressReopen: suppressReopen,
      );
    }
  }

  void _removeBlockPicker() {
    final picker = _blockPicker;
    _blockPicker = null;
    _pickerFromSlash = false;
    picker?.dismiss(restoreFocus: false, immediate: true);
  }

  // -----------------------------------------------------------------
  // mention 补全(监听光标前缀 @word)
  // -----------------------------------------------------------------

  void _updateMentionQuery() {
    final dataSource = widget.mentionDataSource;
    final editor = _editor;
    if (dataSource == null || editor == null) return;
    final sel = editor.selection;
    if (sel == null || !sel.isCollapsed) {
      _dismissMention();
      return;
    }
    final block = editor.textBlockById(sel.extent.blockId);
    if (block == null) {
      _dismissMention();
      return;
    }
    final before = block.content.text.substring(0, sel.extent.offset);
    final sameBlock = _mentionActiveBlockId == block.id;
    final allowSpace =
        sameBlock &&
        (_mentionActiveStart != null || _mentionPendingSpaceStart != null);
    final m = matchMentionTrigger(before, allowSingleSpace: allowSpace);
    if (m == null) {
      _dismissMention();
      return;
    }
    final sameSession =
        sameBlock &&
        (m.start == _mentionActiveStart ||
            m.start == _mentionPendingSpaceStart);
    if (m.trailingSpace) {
      if (sameSession) {
        // 敲下单个空格时先收起弹窗，保留 @ 起点以待继续输入含空格昵称
        _mentionActiveStart = null;
        _mentionPendingSpaceStart = m.start;
        _mentionQuery = '';
        _mentionSelected = 0;
        _mentionCandidates = const [];
        _mentionDebounce?.cancel();
        _removeMentionOverlay();
      } else {
        _dismissMention();
      }
      return;
    }
    if (m.query.contains(' ') && !sameSession) {
      _dismissMention();
      return;
    }

    final query = m.query;
    _mentionActiveBlockId = block.id;
    _mentionActiveStart = m.start;
    _mentionPendingSpaceStart = null;
    if (query == _mentionQuery && _mentionOverlay != null) return;
    _mentionQuery = query;
    _mentionDebounce?.cancel();
    _mentionDebounce = Timer(const Duration(milliseconds: 300), () async {
      if (!mounted) return;
      try {
        final result = await dataSource(query);
        if (!mounted ||
            _mentionQuery != query ||
            _mentionActiveBlockId != block.id ||
            _mentionActiveStart != m.start) {
          return;
        }
        _mentionCandidates = result.items;
        _mentionSelected = 0;
        if (_mentionCandidates.isEmpty) {
          // 保留活跃会话起点，避免用户继续补全空格昵称或退格时断链
          _removeMentionOverlay();
        } else {
          _showMentionOverlay();
        }
      } catch (_) {
        _removeMentionOverlay();
      }
    });
  }

  void _showMentionOverlay() {
    _removeMentionOverlay();
    _mentionOverlay = OverlayEntry(
      builder: (context) {
        // 锚定光标(斜杠菜单同款):下方优先;上翻时高度按光标上方
        // 空间收缩(不顶进状态栏)
        final caret = _caretGlobalRect;
        final screen = MediaQuery.sizeOf(context);
        final safeTop = MediaQuery.viewPaddingOf(context).top + 8;
        final safeBottom =
            screen.height - MediaQuery.viewInsetsOf(context).bottom - 8;
        const menuWidth = 260.0;
        var menuMaxHeight = 220.0;
        double left;
        double? top;
        double? bottom;
        if (caret != null) {
          left = caret.left.clamp(8.0, screen.width - menuWidth - 8);
          final below = safeBottom - caret.bottom;
          final above = caret.top - safeTop;
          if (below >= menuMaxHeight + 16 || below >= above) {
            top = caret.bottom + 4;
            menuMaxHeight = (below - 12).clamp(0.0, 220.0);
          } else {
            bottom = screen.height - caret.top + 4;
            menuMaxHeight = (above - 12).clamp(0.0, 220.0);
          }
        } else {
          left = 16;
          bottom = screen.height - safeBottom + 80;
        }
        return Positioned(
          left: left,
          top: top,
          bottom: bottom,
          width: menuWidth,
          child: _FloatingPanel(
            maxHeight: menuMaxHeight,
            child: MentionCandidateList(
              selectedIndex: _mentionSelected,
              padding: const EdgeInsets.all(4),
              children: [
                for (final (index, item) in _mentionCandidates.indexed)
                  _MentionRow(
                    item: item,
                    selected: index == _mentionSelected,
                    onTap: () => _insertMention(item),
                  ),
              ],
            ),
          ),
        );
      },
    );
    Overlay.of(context).insert(_mentionOverlay!);
  }

  void _insertMention(MentionItem item) {
    final editor = _editor;
    if (editor == null) return;
    final sel = editor.selection;
    if (sel == null) return;
    final block = editor.textBlockById(sel.extent.blockId);
    if (block == null) return;
    final before = block.content.text.substring(0, sel.extent.offset);
    final m = matchMentionTrigger(before, allowSingleSpace: true);
    if (m == null) return;
    // 删掉 @query 前缀,插入 mention 原子 + 空格（合并为一次原子撤销）
    editor.runAtomicEdit(() {
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: block.id, offset: m.start),
          extent: EditorPosition(blockId: block.id, offset: sel.extent.offset),
        ),
      );
      editor.deleteSelection();
      editor.insertAtom(
        MentionRun(
          username: item.mentionName,
          href: item.isGroup
              ? '/g/${item.mentionName}'
              : '/u/${item.mentionName}',
        ),
      );
      editor.insertText(' ');
    });
    _dismissMention();
  }

  void _dismissMention() {
    _mentionQuery = '';
    _mentionSelected = 0;
    _mentionCandidates = const [];
    _mentionActiveBlockId = null;
    _mentionActiveStart = null;
    _mentionPendingSpaceStart = null;
    _mentionDebounce?.cancel();
    _removeMentionOverlay();
  }

  void _removeMentionOverlay() {
    _mentionOverlay?.remove();
    _mentionOverlay = null;
  }

  /// 回车软换行偏好。本 State 不是 ConsumerState(改继承会牵动整个
  /// 编辑器),按项目既有做法从容器直读,不订阅重建 —— 这个值只在建
  /// EditorState 和按下回车的瞬间用到,不需要响应式。
  bool get _enterSoftBreakPref => ProviderScope.containerOf(
    context,
    listen: false,
  ).read(preferencesProvider).composerEnterSoftBreak;

  /// 外显工具 id 列表。**必须响应式** —— 用户在浮岛展开态中固定/取消固定
  /// 之后工具栏要立刻反映,不能像其它偏好那样只读一次。
  /// 本 State 非 ConsumerState(改继承牵动整个编辑器),故手动订阅。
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

  /// 即时渲染偏好。与 [_enterSoftBreakPref] 同理非响应式直读:只在建
  /// EditorState 时用一次,切换开关后下次打开 composer 生效。
  bool get _liveRenderPref => ProviderScope.containerOf(
    context,
    listen: false,
  ).read(preferencesProvider).composerLiveRender;

  /// 回车键的换行语义。返回 true = 已接管。
  ///
  /// 背景(实测):富文本编辑器此前每次回车都新建块,序列化时块间用
  /// `\n\n` 连接 → cook 成两个 `<p>`,行距比别人明显大;而 Discourse
  /// 网页版 composer 的回车插的是单个 `\n` → `<p>a<br>b</p>`。这里对齐
  /// 后者,并保留 Shift 反转与关闭开关的退路。
  bool _handleEnterAsSoftBreak({required bool shift}) {
    final editor = _editor;
    if (editor == null || editor.hasComposing) return false;
    if (editor.selection == null) return false;
    final soft = _enterSoftBreakPref;
    // 开关决定「不按 Shift」时的语义,Shift 永远取反。软换行不成立时
    // 返回 false 让内核走默认 splitBlock。
    if (soft == shift) return false;
    editor.sealHistory();
    // 列表项/标题的例外判定在内核里(与 IME 路径共用同一套)
    editor.enterInsertsSoftBreak = true;
    editor.insertNewline();
    editor.enterInsertsSoftBreak = soft;
    return true;
  }

  /// 浮层锚定:下方优先,上翻时高度按光标上方空间收缩(不顶进状态栏)。
  /// mention / emoji 两个浮层同一套算法。
  ({double left, double? top, double? bottom, double maxHeight}) _overlayAnchor(
    BuildContext context, {
    required double menuWidth,
    required double maxHeight,
  }) {
    final caret = _caretGlobalRect;
    final screen = MediaQuery.sizeOf(context);
    final safeTop = MediaQuery.viewPaddingOf(context).top + 8;
    final safeBottom =
        screen.height - MediaQuery.viewInsetsOf(context).bottom - 8;
    if (caret == null) {
      return (
        left: 16,
        top: null,
        bottom: screen.height - safeBottom + 80,
        maxHeight: maxHeight,
      );
    }
    final left = caret.left.clamp(8.0, screen.width - menuWidth - 8);
    final below = safeBottom - caret.bottom;
    final above = caret.top - safeTop;
    if (below >= maxHeight + 16 || below >= above) {
      return (
        left: left,
        top: caret.bottom + 4,
        bottom: null,
        maxHeight: (below - 12).clamp(120.0, maxHeight),
      );
    }
    return (
      left: left,
      top: null,
      bottom: screen.height - caret.top + 4,
      maxHeight: (above - 12).clamp(120.0, maxHeight),
    );
  }

  // -----------------------------------------------------------------
  // `:` emoji 补全(监听光标前缀 `:word`)
  // -----------------------------------------------------------------

  /// 触发前缀:`:` 后跟 emoji 短名允许的字符。
  ///
  /// 前面必须是行首或非单词字符 —— 否则 `http://` 的冒号、中文里的
  /// `12:30` 都会把浮层顶出来。
  static final _emojiTriggerRe = RegExp(r'(?:^|[^\w:])[:]([\w+-]*)$');

  /// 打完整的 `:name:`(含收尾冒号)直接转 emoji 原子。
  ///
  /// 这是"`:rofl:` 打出来不渲染"的根因修复 —— 此前既没有行内规则、
  /// 回车也不收尾,只能靠面板点。返回 true = 已转换。
  /// 完整 `:name:` 正则。经 `_updateEmojiQuery` 每次文档变更都会跑到,
  /// 提到 static 免去现编。
  static final _emojiCompleteRe = RegExp(r'(?:^|[^\w:]):([\w+-]+):$');

  bool _tryCompleteEmojiShortcode() {
    final editor = _editor;
    if (editor == null || editor.hasComposing) return false;
    final sel = editor.selection;
    if (sel == null || !sel.isCollapsed) return false;
    final block = editor.textBlockById(sel.extent.blockId);
    if (block == null) return false;
    final before = block.content.text.substring(0, sel.extent.offset);
    final m = _emojiCompleteRe.firstMatch(before);
    if (m == null) return false;
    final name = m.group(1)!;
    // 合法性必须校验:否则 `12:30:` / `a:b:` 都会变成裂图
    if (!EmojiAliasService().isKnownEmoji(name)) return false;

    final start = sel.extent.offset - (name.length + 2);
    if (start < 0) return false;
    editor.updateSelection(
      EditorSelection(
        base: EditorPosition(blockId: block.id, offset: start),
        extent: EditorPosition(blockId: block.id, offset: sel.extent.offset),
      ),
    );
    editor.deleteSelection();
    _insertEmoji(name);
    return true;
  }

  void _updateEmojiQuery() {
    final editor = _editor;
    if (editor == null) return;
    // 先看是不是刚打完收尾冒号 —— 命中就转原子,浮层无事可做
    if (_tryCompleteEmojiShortcode()) {
      _dismissEmoji();
      return;
    }
    final sel = editor.selection;
    if (sel == null || !sel.isCollapsed) {
      _dismissEmoji();
      return;
    }
    final block = editor.textBlockById(sel.extent.blockId);
    if (block == null) {
      _dismissEmoji();
      return;
    }
    final before = block.content.text.substring(0, sel.extent.offset);
    final m = _emojiTriggerRe.firstMatch(before);
    if (m == null) {
      _dismissEmoji();
      return;
    }
    final query = m.group(1)!;
    if (query == _emojiQuery) return;
    final isNewSession = _emojiQuery == null;
    _emojiQuery = query;

    final service = EmojiAliasService();
    if (isNewSession && !service.isLoaded) {
      // 本次 `:` 输入会话的唯一一次请求;回来后按当时的查询词重算。
      service.ensureLoaded().then((_) {
        if (!mounted || _emojiQuery == null) return;
        _refreshEmojiCandidates();
      });
      return;
    }
    _refreshEmojiCandidates();
  }

  void _refreshEmojiCandidates() {
    final query = _emojiQuery;
    if (query == null) return;
    _emojiCandidates = EmojiAliasService().search(
      query,
      limit: _emojiCandidateLimit,
    );
    _emojiSelected = 0;
    if (_emojiCandidates.isEmpty) {
      // 没有候选就不留「更多」孤零零一行 —— 那既选不出东西也挡视线。
      _removeEmojiOverlay();
    } else {
      _showEmojiOverlay();
    }
  }

  void _showEmojiOverlay() {
    if (_emojiOverlay != null) {
      _emojiOverlay!.markNeedsBuild();
      return;
    }
    _emojiOverlay = OverlayEntry(
      builder: (context) {
        final anchor = _overlayAnchor(context, menuWidth: 260, maxHeight: 240);
        return Positioned(
          left: anchor.left,
          top: anchor.top,
          bottom: anchor.bottom,
          width: 260,
          child: _FloatingPanel(
            maxHeight: anchor.maxHeight,
            child: ListView.builder(
              shrinkWrap: true,
              padding: const EdgeInsets.all(4),
              // +1 = 末行「更多」
              itemCount: _emojiCandidates.length + 1,
              itemBuilder: (context, i) {
                if (i == _emojiCandidates.length) {
                  return _EmojiMoreRow(
                    selected: i == _emojiSelected,
                    onTap: _openEmojiPanelWithQuery,
                  );
                }
                final hit = _emojiCandidates[i];
                return _EmojiCandidateRow(
                  hit: hit,
                  selected: i == _emojiSelected,
                  onTap: () => _commitEmoji(hit.name),
                );
              },
            ),
          ),
        );
      },
    );
    Overlay.of(context).insert(_emojiOverlay!);
  }

  /// 选中候选:删掉 `:query` 前缀,插入 emoji 原子。
  void _commitEmoji(String name) {
    final editor = _editor;
    if (editor == null) return;
    final sel = editor.selection;
    if (sel == null) return;
    final block = editor.textBlockById(sel.extent.blockId);
    if (block == null) return;
    final before = block.content.text.substring(0, sel.extent.offset);
    final m = _emojiTriggerRe.firstMatch(before);
    if (m == null) return;
    // group(0) 可能含前置的那个非单词字符,冒号位置要按 `:` 本身算
    final colonAt = before.lastIndexOf(':');
    if (colonAt < 0) return;
    editor.updateSelection(
      EditorSelection(
        base: EditorPosition(blockId: block.id, offset: colonAt),
        extent: EditorPosition(blockId: block.id, offset: sel.extent.offset),
      ),
    );
    editor.deleteSelection();
    _insertEmoji(name);
    _dismissEmoji();
  }

  /// 「更多」:把已打的 `:query` 从正文里撤掉,再开表情面板并带上搜索词。
  ///
  /// 撤掉是必须的 —— 用户是去面板里挑,挑完插入的是 emoji 原子,残留
  /// 半截 `:rof` 就成了脏文本。
  void _openEmojiPanelWithQuery() {
    final query = _emojiQuery ?? '';
    _deleteEmojiTriggerText();
    _dismissEmoji();
    _emojiPanelInitialSearch = query;
    // 面板子树是缓存的,搜索词变了必须重建,否则带不进去
    _emojiPanelChild = null;
    if (_intendedPanel != _RichPanelType.emoji) _toggleEmojiPanel();
  }

  /// 删掉光标前那段 `:query` 触发文本。
  void _deleteEmojiTriggerText() {
    final editor = _editor;
    if (editor == null) return;
    final sel = editor.selection;
    if (sel == null || !sel.isCollapsed) return;
    final block = editor.textBlockById(sel.extent.blockId);
    if (block == null) return;
    final before = block.content.text.substring(0, sel.extent.offset);
    if (_emojiTriggerRe.firstMatch(before) == null) return;
    final colonAt = before.lastIndexOf(':');
    if (colonAt < 0) return;
    editor.updateSelection(
      EditorSelection(
        base: EditorPosition(blockId: block.id, offset: colonAt),
        extent: EditorPosition(blockId: block.id, offset: sel.extent.offset),
      ),
    );
    editor.deleteSelection();
  }

  void _dismissEmoji() {
    if (_emojiQuery == null && _emojiOverlay == null) return;
    _emojiQuery = null;
    _emojiSelected = 0;
    _emojiCandidates = const [];
    // 一次输入会话结束 → 丢缓存,下次敲 `:` 重新拉最新别名表
    EmojiAliasService().invalidate();
    _removeEmojiOverlay();
  }

  void _removeEmojiOverlay() {
    _emojiOverlay?.remove();
    _emojiOverlay = null;
  }

  // -----------------------------------------------------------------
  // emoji / sticker / 上传 / 插入
  // -----------------------------------------------------------------

  /// 表情面板开关(MarkdownEditor._togglePanel 同构:移动端经
  /// ChatBottomPanelContainer 与键盘等高互切零跳变;桌面走悬浮弹层)。
  void _toggleEmojiPanel() {
    _toolsAnchor.dismiss();
    // 桌面端:悬浮弹层,不收 IME、焦点/光标原地不动;
    // _showEmojiPanel 由 popover listener 同步(驱动按钮高亮)
    if (_isDesktop) {
      _emojiPopover!.toggle(context, panel: _ensureEmojiPanelChild());
      return;
    }
    if (_intendedPanel == _RichPanelType.emoji) {
      _intendedPanel = _RichPanelType.none;
      // 切回键盘:显式 TextInput.show —— 编辑器自管连接一直挂着且
      // 焦点从未离开,requestFocus 无事发生、syncFromState 判无变化
      // 不调平台,键盘不会自己弹(与点编辑区切回同一根因)
      _panelController.updatePanelType(ChatBottomPanelType.keyboard);
      _editorFocus.requestFocus();
      SystemChannels.textInput.invokeMethod('TextInput.show');
      setState(() => _showEmojiPanel = false);
      widget.onEmojiPanelChanged?.call(false);
    } else {
      _intendedPanel = _RichPanelType.emoji;
      // 编辑器自管 IME(非 TextField):面板打开时显式收软键盘 ——
      // 连接保持(硬件键盘仍可打),焦点/光标不丢;容器的
      // forceHandleFocus 只管 TextField 场景,对自管连接不作为。
      SystemChannels.textInput.invokeMethod('TextInput.hide');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _panelController.updatePanelType(
          ChatBottomPanelType.other,
          data: _RichPanelType.emoji,
          forceHandleFocus: ChatBottomHandleFocus.requestFocus,
        );
      });
      setState(() => _showEmojiPanel = true);
      widget.onEmojiPanelChanged?.call(true);
    }
  }

  /// 工具执行上下文：把需要宿主配合的动作（弹窗/上传）接上。
  RichToolContext _buildToolContext(EditorState editor) => RichToolContext(
    state: editor,
    onInsertLink: _insertLink,
    onPickImage: _pickAndUploadImages,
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

  /// 表情面板开着时点编辑区 → 切回键盘态(MarkdownEditor 的 readOnly
  /// Listener 同构:面板意图保持逻辑会拦掉容器自动切换,必须显式收)。
  /// 显式 TextInput.show:编辑器自管连接一直挂着,tap 落同位置时
  /// selection 不变、syncFromState 不触发平台调用 → 键盘不出来
  /// ("关了面板但键盘没弹"的根因);连接在,show 幂等安全。
  void _onEditorAreaPointerDown() {
    if (_toolsAnchor.presenting) {
      _toolsAnchor.collapse();
      resumeEditing();
    }
    if (_intendedPanel == _RichPanelType.none) return;
    _intendedPanel = _RichPanelType.none;
    _panelController.updatePanelType(ChatBottomPanelType.keyboard);
    SystemChannels.textInput.invokeMethod('TextInput.show');
    setState(() => _showEmojiPanel = false);
    widget.onEmojiPanelChanged?.call(false);
  }

  /// 关闭表情面板(供外部调用,如返回键拦截/标题栏点击 ——
  /// MarkdownEditor.closeEmojiPanel 同构):收面板不弹键盘。
  /// 宿主页 PopScope 只认 onEmojiPanelChanged 回落 canPop,这里
  /// 直接同步状态,不等容器 onPanelTypeChange 转一圈。
  void closeEmojiPanel() {
    _toolsAnchor.dismiss();
    if (_isDesktop) {
      _emojiPopover?.hide();
      return;
    }
    if (_intendedPanel == _RichPanelType.none &&
        _currentPanel != _RichPanelType.emoji) {
      return;
    }
    _intendedPanel = _RichPanelType.none;
    _panelController.updatePanelType(
      ChatBottomPanelType.none,
      forceHandleFocus: ChatBottomHandleFocus.none,
    );
    if (_showEmojiPanel) {
      setState(() => _showEmojiPanel = false);
      widget.onEmojiPanelChanged?.call(false);
    }
  }

  double get _panelHeight => resolveComposerPanelHeight(
    keyboardHeight: _panelController.keyboardHeight,
    fallbackHeight: widget.emojiPanelHeight,
    safeBottom: MediaQuery.viewPaddingOf(context).bottom,
  );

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
    for (var bi = 0; bi < blocks.length; bi++) {
      final b = blocks[bi];
      if (b is! TextBlock) {
        lines.add(null); // 岛:结构不透明,回溯不跨岛
        anchors.add(null);
        continue;
      }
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
      final before = editor.blocks.map((b) => b.id).toSet();
      await insertMarkdownSnippet(markdown);
      if (!mounted) return;
      if (splitAfter) {
        _editor?.splitBlock();
        return;
      }
      // 新插入的岛:请求自动进入编辑态,光标落进代码框/公式框 ——
      // 否则打完 ``` 回车光标停在岛外面,还得再点一下才能写代码。
      final ed = _editor;
      if (ed == null) return;
      for (final b in ed.blocks) {
        if (b is IslandBlock && !before.contains(b.id)) {
          ed.requestIslandEdit(b.id);
          break;
        }
      }
    }());
  }

  /// 将 Markdown 按顶层空行拆段（避开围栏代码块与多行 HTML 注释内部），
  /// 供 [insertMarkdownSnippet] 在整段导入失败时逐块导入并局部降级。
  static List<String> _splitTopLevelMarkdownChunks(String markdown) {
    final normalized = markdown.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final lines = normalized.split('\n');
    final chunks = <String>[];
    final buf = <String>[];
    String? fenceChar;
    var fenceLen = 0;
    var inHtmlComment = false;

    void flush() {
      if (buf.isEmpty) return;
      final text = buf.join('\n').trim();
      if (text.isNotEmpty) chunks.add(text);
      buf.clear();
    }

    for (final line in lines) {
      final trimmed = line.trimLeft();
      if (!inHtmlComment) {
        if (fenceChar == null) {
          final open = RegExp(r'^(`{3,}|~{3,})').firstMatch(trimmed);
          if (open != null) {
            fenceChar = open.group(1)![0];
            fenceLen = open.group(1)!.length;
          }
        } else if (RegExp('^$fenceChar{$fenceLen,}\\s*\$').hasMatch(trimmed)) {
          fenceChar = null;
          fenceLen = 0;
        }
      }
      if (fenceChar == null) {
        if (!inHtmlComment &&
            trimmed.contains('<!--') &&
            !trimmed.contains('-->')) {
          inHtmlComment = true;
        } else if (inHtmlComment && trimmed.contains('-->')) {
          inHtmlComment = false;
        }
      }

      if (fenceChar == null && !inHtmlComment && line.trim().isEmpty) {
        flush();
      } else {
        buf.add(line);
      }
    }
    flush();
    return chunks;
  }

  /// 将不支持语义导入的单个局部块转为纯文本段落节点（保留软换行）。
  static SemanticNode _plainTextParagraph(String raw) {
    final lines = raw.split('\n');
    final content = <SemanticNode>[];
    for (var i = 0; i < lines.length; i++) {
      if (i > 0) {
        content.add(SemanticNode('hard_break', attrs: {'soft': true}));
      }
      if (lines[i].isNotEmpty) {
        content.add(SemanticNode('text', text: lines[i]));
      }
    }
    return SemanticNode('paragraph', content: content);
  }

  Future<void> insertMarkdownSnippet(
    String markdown, {
    InsertionBookmark? insertionBookmark,
  }) async {
    final editor = _editor;
    if (editor == null || markdown.isEmpty) return;
    // 从未聚焦过(选区 null)→ 落到文档末尾,插入不静默丢
    if (editor.selection == null) {
      final last = editor.blocks.last;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: last.id, offset: last.selectionLength),
        ),
      );
    }
    final bookmark = insertionBookmark ?? InsertionBookmark(editor);
    final originalSelection = bookmark.selection;
    try {
      final imported = await _semanticCodec.import(markdown);
      var fragment = imported.document;
      // 整段导入失败时按顶层空行逐块尝试：仅对个别不支持的块降级纯文本，
      // 避免单处语法导致整份模板的标题、列表与分割线一起降级。
      if (fragment == null) {
        final chunks = _splitTopLevelMarkdownChunks(markdown);
        if (chunks.length > 1) {
          final merged = <SemanticNode>[];
          var anyImported = false;
          for (final chunk in chunks) {
            final res = await _semanticCodec.import(chunk);
            if (!mounted ||
                !identical(editor, _editor) ||
                _documentReplaced ||
                !bookmark.valid) {
              return;
            }
            if (res.document != null && res.document!.content.isNotEmpty) {
              anyImported = true;
              merged.addAll(res.document!.content);
            } else {
              merged.add(_plainTextParagraph(chunk));
            }
          }
          if (anyImported && merged.isNotEmpty) {
            fragment = SemanticNode('doc', content: merged);
          }
        }
      }
      if (!mounted ||
          !identical(editor, _editor) ||
          _documentReplaced ||
          !bookmark.valid) {
        return;
      }
      final currentSelection = editor.selection;
      final moved = currentSelection != originalSelection;
      // 用户已移动光标时，插入后映射其新位置，不能把光标拉回旧位置。
      final currentBookmark = moved ? InsertionBookmark(editor) : null;
      try {
        final target = bookmark.selection;
        bookmark.dispose();
        final previousIds = editor.blocks.map((block) => block.id).toSet();
        editor.updateSelection(target);
        if (fragment != null) {
          _session!.insertFragmentAtSelection(fragment);
        } else {
          // 不支持的语法保留为文字，不借旧扁平转换丢失来源。
          editor.pastePlainText(markdown);
        }
        if (currentBookmark != null && currentBookmark.valid) {
          editor.updateSelection(currentBookmark.selection);
        } else if (!moved) {
          final inserted = editor.blocks.where(
            (block) => !previousIds.contains(block.id),
          );
          final editableIsland = inserted
              .whereType<IslandBlock>()
              .where(
                (block) =>
                    block.node is TableNode || block.node is CodeBlockNode,
              )
              .firstOrNull;
          if (editableIsland != null) {
            editor.requestIslandEdit(editableIsland.id);
          }
        }
      } finally {
        currentBookmark?.dispose();
      }
    } finally {
      bookmark.dispose();
    }
  }

  /// 上传图片(选图 → 确认框 → 上传 → 插图片岛;单图流程,多图循环单图)。
  Future<void> _pickAndUploadImages({String? gridId}) async {
    final editor = _editor;
    if (editor == null ||
        (gridId != null && _addingImageGrids.contains(gridId))) {
      return;
    }
    final bookmark = InsertionBookmark(editor);
    setState(() => _uploadingCount++);
    if (gridId != null) setState(() => _addingImageGrids.add(gridId));
    try {
      final images = await LivePhotoPicker.pickImages();
      if (images.isEmpty || !mounted || !identical(editor, _editor)) return;
      for (final img in images) {
        if (!mounted || !identical(editor, _editor)) return;
        final confirmed = await showImageUploadDialog(
          context,
          imagePath: img.path,
          imageName: img.name,
          motionPath: img.motionPath,
          allowMotion: gridId == null,
        );
        if (confirmed == null) continue;
        if (!mounted || !identical(editor, _editor)) return;
        if (gridId != null && editor.indexOfBlock(gridId) < 0) {
          ToastService.showError('图片组已被移除，无法添加图片');
          return;
        }
        if (!bookmark.valid) return;
        final live = confirmed.motionPath == null
            ? null
            : await prepareLivePhotoUpload(context, confirmed);
        if (!mounted || !identical(editor, _editor) || !bookmark.valid) return;
        if (confirmed.motionPath != null && live == null) continue;
        _queueUpload(
          confirmed.path,
          confirmed.originalName,
          image: true,
          gridId: gridId,
          media: live,
          insertionSelection: bookmark.selection,
        );
        bookmark.moveTo(editor.selection);
      }
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    } finally {
      bookmark.dispose();
      if (mounted) setState(() => _uploadingCount--);
      if (mounted && gridId != null) {
        setState(() => _addingImageGrids.remove(gridId));
      }
    }
  }

  int _uploadingCount = 0;
  final Set<String> _addingImageGrids = {};

  /// 音视频上传插入(插入菜单):file_picker 选 → .xz 改名上传 →
  /// <audio>/<video> 标签经 cook 岛化插入。
  Future<void> _pickAndInsertMedia({required bool isAudio}) async {
    final editor = _editor;
    if (editor == null) return;
    final bookmark = InsertionBookmark(editor);
    try {
      final file = await FilePicker.pickFile(
        type: isAudio ? FileType.audio : FileType.video,
      );
      final path = file?.path;
      if (file == null || path == null || !mounted) return;
      setState(() => _uploadingCount++);
      try {
        final prepared = await prepareMediaUpload(
          context,
          path: path,
          name: file.name,
          isAudio: isAudio,
        );
        if (prepared == null || !mounted) return;
        if (!bookmark.valid || !identical(editor, _editor)) return;
        _queueUpload(
          prepared.path,
          prepared.name,
          media: prepared,
          insertionSelection: bookmark.selection,
        );
      } finally {
        if (mounted) setState(() => _uploadingCount--);
      }
    } finally {
      bookmark.dispose();
    }
  }

  /// 通用文件上传(插入菜单「上传文件」):不限类型,走通用
  /// `uploadFile` 接口(不做 4MB 音视频前置检查/改名,站点扩展名白名单
  /// 内的常见文档/压缩包直接原名上传),插入 Discourse 标准附件链接
  /// 语法 `[文件名|attachment](upload://...) (大小)`,cook 后渲染成
  /// 网页端同款的附件下载条。
  Future<void> _pickAndInsertFile() async {
    final editor = _editor;
    if (editor == null) return;
    final bookmark = InsertionBookmark(editor);
    try {
      // 白名单从站点配置动态派生(staff 名单叠加);null = 站点通配或
      // 配置未加载,不设限让服务端裁决。
      final allowed = attachmentAllowedExtensions();
      final file = await FilePicker.pickFile(
        type: allowed == null ? FileType.any : FileType.custom,
        allowedExtensions: allowed,
      );
      final path = file?.path;
      if (file == null || path == null || !mounted) return;
      if (!bookmark.valid || !identical(editor, _editor)) return;
      _queueUpload(path, file.name, insertionSelection: bookmark.selection);
    } finally {
      bookmark.dispose();
    }
  }

  /// 语音消息:录音面板 → 上传([wrap=voice] 语音条标签)→ 插入。
  Future<void> _recordAndInsertVoice() async {
    final editor = _editor;
    if (editor == null) return;
    final bookmark = InsertionBookmark(editor);
    try {
      final path = await showVoiceRecorderSheet(context);
      if (path == null || !mounted) return;
      setState(() => _uploadingCount++);
      try {
        final prepared = await prepareMediaUpload(
          context,
          path: path,
          name: path.split('/').last,
          isAudio: true,
          voice: true,
        );
        if (prepared == null || !mounted) return;
        if (!bookmark.valid || !identical(editor, _editor)) return;
        _queueUpload(
          prepared.path,
          prepared.name,
          media: prepared,
          insertionSelection: bookmark.selection,
        );
      } finally {
        if (mounted) setState(() => _uploadingCount--);
      }
    } finally {
      bookmark.dispose();
    }
  }

  /// 用户自定义模板(MD 模式「模板」同一选择器):内容为 markdown,
  /// 经 cook 导入链富内容化插入。
  Future<void> _insertTemplate() async {
    final editor = _editor;
    if (editor == null) return;
    final bookmark = InsertionBookmark(editor);
    try {
      final template = await showTemplateInsertDialog(context);
      if (template == null || !mounted) return;
      if (!bookmark.valid || !identical(editor, _editor)) return;
      await insertMarkdownSnippet(
        template.content,
        insertionBookmark: bookmark,
      );
    } finally {
      bookmark.dispose();
    }
  }

  /// 插入/施加链接:选区非空 → 对选中文字加 link mark(文字保留);
  /// 折叠 → 对话框输入文字+URL 后插入(经 cook)。
  Future<void> _insertLink() async {
    final editor = _editor;
    if (editor == null) return;
    final sel = editor.selection;
    final hasRange = sel != null && !sel.isCollapsed && sel.isSingleBlock;
    final norm = editor.normalizedSelection();
    if (hasRange &&
        norm != null &&
        norm.$2.offset == norm.$1.offset + 1 &&
        editor.textBlockById(norm.$1.blockId)?.content.atoms[norm.$1.offset]
            is LinkRun &&
        _linkCaret != null) {
      await _editLinkAtCaret();
      return;
    }

    final result = await showLinkInsertDialog(context);
    if (result == null || !mounted) return;
    final text = result['text'] ?? '';
    final url = result['url'] ?? '';
    if (url.isEmpty) return;

    if (hasRange && editor.selection == sel) {
      editor.applyLink(url);
      return;
    }
    await insertMarkdownSnippet('[${text.isEmpty ? url : text}]($url)');
  }

  Future<void> _insertAiContent(AiContentBlock block) {
    final selected = _editor?.copySelectionAsMarkdown() ?? '';
    return insertMarkdownSnippet(block.markdown(context.l10n, selected));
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
      await _pickAndInsertMedia(isAudio: selected == '__audio__');
    } else if (selected == '__voice__') {
      await _recordAndInsertVoice();
    } else if (selected == '__file__') {
      await _pickAndInsertFile();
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
    final editor = _editor;
    if (editor == null) return;
    final run = await showLocalDateEditDialog(context);
    if (run == null || !mounted) return;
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
    final text = await _showMarkdownDialog(
      title: '插入 Markdown 片段',
      confirmLabel: '插入',
    );
    if (text == null || text.trim().isEmpty || !mounted) return;
    await insertMarkdownSnippet(text);
  }

  /// 岛源码编辑:双击岛 → 对话框(初值 = 岛的 markdown)→ 确认后重
  /// cook 替换。一次覆盖所有岛类型 —— 岛内 WYSIWYG 前的通用编辑通道。
  /// 清空 = 删岛。(表格不走这:cell 原位编辑见 [_onTableEdited]。)
  /// 当前选区正好整个覆盖一个岛 → 打开源码编辑框。返回 true = 已接管。
  ///
  /// 内核 `_selectIsland` 的表示就是 base/extent 同在岛块、offset 0→1。
  bool _tryEditSelectedIsland() {
    final editor = _editor;
    if (editor == null) return false;
    final sel = editor.selection;
    if (sel == null || sel.base.blockId != sel.extent.blockId) return false;
    final block = editor.blockById(sel.base.blockId);
    if (block is! IslandBlock) return false;
    _editIsland(block);
    return true;
  }

  Future<void> _editIsland(IslandBlock island, {bool preview = false}) async {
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

    final islandSelection = EditorSelection(
      base: EditorPosition(blockId: island.id, offset: 0),
      extent: EditorPosition(blockId: island.id, offset: 1),
    );
    final savedSelection = editor.selection;
    editor.updateSelection(islandSelection);
    final source = editor.copySelectionAsMarkdown();
    if (savedSelection != null) editor.updateSelection(savedSelection);

    // poll 岛优先走表单编辑(创建同款构建器,BBCode 反解析预填);
    // 解析不了(嵌套块/ranked_choice 等表单不建模)回退源码编辑
    if (island.node is PollNode) {
      final spec = PollSpec.tryParse(source);
      if (spec != null) {
        final edited = await showPollBuilderDialog(context, initial: spec);
        if (edited == null || !mounted) return;
        final markdown = edited.toBBCode();
        if (markdown == source) return; // 没改
        final fragment = (await _semanticCodec.import(markdown)).document;
        if (!mounted ||
            fragment == null ||
            _documentReplaced ||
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
        !mounted ||
        _documentReplaced ||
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
    if (!mounted ||
        _documentReplaced ||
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

  void _updateTableContext(EditorTableContext? value) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final previous = _tableContext.value;
      if (previous?.tableId == value?.tableId &&
          previous?.cell == value?.cell &&
          previous?.revision == value?.revision &&
          previous?.busy == value?.busy) {
        return;
      }
      _tableContext.value = value;
      if (value == null && _toolsAnchor.preservesKeyboard) {
        _toolsAnchor.collapse();
      }
    });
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
    final editor = _editor;
    if (editor == null) return false;
    final version = (_tableEditVersions[island.id] ?? 0) + 1;
    _tableEditVersions[island.id] = version;
    final fragment = (await _semanticCodec.import(markdown)).document;
    if (!mounted ||
        !identical(editor, _editor) ||
        _documentReplaced ||
        _tableEditVersions[island.id] != version ||
        fragment == null) {
      return false;
    }
    final current = editor.blockById(island.id);
    // 撤销/删除/外部替换已改变表格时，迟到的转换结果不得复活旧内容。
    if (current is! IslandBlock || !identical(current.node, island.node)) {
      return false;
    }
    // 仅提取新单元格字段，原表 attrs 由会话绑定局部合并，不替换来源。
    final tables = SemanticEditorProjection.project(fragment).blocks
        .whereType<IslandBlock>()
        .where((block) => block.node is TableNode);
    if (tables.length != 1) return false;
    final table = tables.single.node as TableNode;
    editor.updateIslandNode(
      island.id,
      TableNode(
        id: island.node.id,
        rows: table.rows,
        columnCount: table.columnCount,
        hasHeader: table.hasHeader,
        textAlign: (island.node as TableNode).textAlign,
      ),
    );
    return true;
  }

  /// 代码块岛内编辑提交:结构化节点原位形变,不经 cook(fence 冲突由
  /// 序列化器处理:内容含 ``` 自动升 ````)。
  void _onCodeBlockEdited(IslandBlock island, String code, String? language) {
    final editor = _editor;
    if (editor == null || island.node is! CodeBlockNode) return;
    editor.updateIslandNode(
      island.id,
      CodeBlockNode(
        id: island.node.id,
        code: code,
        language: language,
        aiGenerated: (island.node as CodeBlockNode).aiGenerated,
        rawHtml: (island.node as CodeBlockNode).rawHtml,
        rawMarkdown: (island.node as CodeBlockNode).rawMarkdown,
      ),
    );
  }

  /// 剪贴板富格式粘贴,优先级:text/html → 纯位图 → (回落)纯文本。
  ///
  /// - html(网页/Word 复制):→ markdown 清洗 → cook 导入链。结构
  ///   保留,网页图走外链不吃上传流量(官方 composer 同取舍);
  /// - 纯位图(截图 Cmd+V,无 html 无文本):上传站内 → 图原子。
  ///   确认框+上传是长流程,fire-and-forget 不占粘贴调用 —— 插入由
  ///   [insertUploadedImage] 在上传完成时按彼时光标位执行;
  /// - 位图 + 文本并存(Excel 单元格等):文本优先(返回 null 回落),
  ///   避免双插。
  ///
  /// 任一步落空返回 null,FluxdoEditor 回落纯文本路径 —— 内容不丢。
  Future<bool> _insertSemanticMarkdown(
    String markdown,
    EditorSelection? selection,
  ) async {
    final editor = _editor;
    if (editor == null || _documentReplaced) return false;
    final bookmark = InsertionBookmark(editor, selection: selection);
    try {
      final fragment = (await _semanticCodec.import(markdown)).document;
      if (!mounted ||
          _documentReplaced ||
          !identical(editor, _editor) ||
          !bookmark.valid) {
        return true;
      }
      if (fragment == null) return false;
      final moved = editor.selection != selection;
      final current = moved ? InsertionBookmark(editor) : null;
      try {
        _session!.insertFragmentAtSelection(
          fragment,
          selection: bookmark.selection,
        );
        if (current != null && current.valid) {
          editor.updateSelection(current.selection);
        }
      } finally {
        current?.dispose();
      }
      return true;
    } finally {
      bookmark.dispose();
    }
  }

  Future<bool> _importRichPaste(EditorSelection? selection) async {
    final clipboard = SystemClipboard.instance;
    if (clipboard == null) return false; // 平台无系统剪贴板访问
    final reader = await clipboard.read();
    if (reader.canProvide(Formats.htmlText)) {
      final html = await reader.readValue(Formats.htmlText);
      if (html != null && html.trim().isNotEmpty) {
        final md = clipboardHtmlToMarkdown(html);
        if (md != null) return _insertSemanticMarkdown(md, selection);
      }
      // html 存在但转换落空 → 文本回落。不碰位图:带 html 的位图多是
      // 网页复制附带的渲染快照,上传它反而错。
      return false;
    }
    if (!reader.canProvide(Formats.plainText)) {
      final img = await MarkdownToolbarState.readImageFromReader(reader);
      if (img != null) {
        unawaited(_uploadPastedImage(img.$1, img.$2));
        return true;
      }
      // 原生兜底(Windows):剪贴板历史(Win+V)放的 OLE data object 只在
      // OLE 层声明标记类格式,位图挂在原始 Win32 剪贴板上,super_clipboard
      // 枚举不到 —— 表现为「Win+V 粘贴图片没反应」。探针实测原生能拿到
      // CF_DIB 并成功转出 PNG,见 clipboard_image_native.dart。
      final native = readClipboardImageNative();
      if (native != null) {
        unawaited(_uploadPastedImage(native, 'png'));
        return true;
      }
    }
    return false;
  }

  /// 粘贴位图上传:临时文件 → 确认框(与选图插入同 UX,可改名/取消误粘)
  /// → 上传 → 图原子插入。与 [_pickAndUploadImages] 单图流程同构。
  Future<void> _uploadPastedImage(Uint8List bytes, String ext) async {
    final editor = _editor;
    if (editor == null) return;
    final bookmark = InsertionBookmark(editor);
    try {
      final tempDir = await getTemporaryDirectory();
      final fileName = 'paste_${DateTime.now().millisecondsSinceEpoch}.$ext';
      final tempFile = File(p.join(tempDir.path, fileName));
      await tempFile.writeAsBytes(bytes);
      if (!mounted) return;
      final confirmed = await showImageUploadDialog(
        context,
        imagePath: tempFile.path,
        imageName: fileName,
      );
      if (confirmed == null) return;
      if (!mounted) return;
      if (_documentReplaced || !identical(editor, _editor) || !bookmark.valid) {
        return;
      }
      _queueUpload(
        confirmed.path,
        confirmed.originalName,
        image: true,
        insertionSelection: bookmark.selection,
      );
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    } finally {
      bookmark.dispose();
    }
  }

  // -----------------------------------------------------------------
  // 对象选择：手机复用格式行，桌面在正文可见区域内定位操作条
  // -----------------------------------------------------------------

  // -----------------------------------------------------------------
  // 链接工具条(官方 link-toolbar 对齐:光标进链接浮出
  // [编辑|复制|取消链接|加载预览|访问])
  // -----------------------------------------------------------------

  LinkCaretInfo? _linkCaret;
  OverlayEntry? _linkToolbarOverlay;

  void _onLinkCaret(LinkCaretInfo? info) {
    _linkCaret = info;
    if (info == null) {
      _linkToolbarOverlay?.remove();
      _linkToolbarOverlay = null;
      return;
    }
    if (_linkToolbarOverlay == null) {
      _showLinkToolbar();
    } else {
      _linkToolbarOverlay!.markNeedsBuild();
    }
  }

  /// 链接是否独占一段(加载预览仅此时可用:替换整段为裸 URL 经 cook
  /// 成 onebox —— 官方 show-preview 对行内链接同样隐藏)。
  bool _linkIsWholeParagraph(LinkCaretInfo info) {
    final editor = _editor;
    if (editor == null) return false;
    final block = editor.textBlockById(info.blockId);
    if (block == null || !block.isParagraph || block.containers.isNotEmpty) {
      return false;
    }
    final t = block.content.text;
    // info 可能是上一帧的(onLinkCaret 帧后上抛):删除中 end 会大于
    // 已变短的文本,substring 直接 RangeError 红屏刷屏 —— 陈旧即 false
    if (info.start < 0 || info.end > t.length || info.start > info.end) {
      return false;
    }
    return t.substring(0, info.start).trim().isEmpty &&
        t.substring(info.end).trim().isEmpty;
  }

  /// 浮层重建帧的陈旧 info 防御:块还在、区间仍在文本内才算活着
  /// (编辑/删除进行中先隐藏,帧后新 info 到达再现)。
  bool _linkCaretAlive(LinkCaretInfo info) {
    final editor = _editor;
    if (editor == null) return false;
    final block = editor.textBlockById(info.blockId);
    if (block == null) return false;
    return info.start >= 0 &&
        info.end <= block.content.length &&
        info.start <= info.end;
  }

  void _showLinkToolbar() {
    _linkToolbarOverlay = OverlayEntry(
      builder: (context) {
        final info = _linkCaret;
        if (info == null || !_linkCaretAlive(info)) {
          return const SizedBox.shrink();
        }
        final scheme = Theme.of(context).colorScheme;
        final screen = MediaQuery.sizeOf(context);
        final href = info.href ?? '';

        // href 缩略标签(官方 visit 按钮的 translatedLabel 同款:剥站内
        // origin / mailto / https 前缀)
        var label = href;
        final origin = UrlHelper.resolveUrl('');
        if (origin.isNotEmpty && label.startsWith(origin)) {
          label = label.substring(origin.length);
          if (label.isEmpty) label = '/';
        }
        label = label.replaceFirst(RegExp(r'^(mailto:|https://)'), '');

        Widget btn(IconData icon, String tooltip, VoidCallback onTap) =>
            Tooltip(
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

        const barH = 40.0;
        final top = info.rangeGlobal.top - barH - 6 < kToolbarHeight
            ? info.rangeGlobal.bottom + 6
            : info.rangeGlobal.top - barH - 6;

        // 水平锚定链接(此前居中屏幕,链接在左条飘中间):Align 比例
        // 定位 —— 链接中心在可用宽的比例映射到 -1..1,免测条宽且天然
        // 不越屏(官方 float-kit placement bottom + fallback 的近似)。
        final availW = screen.width - 24;
        final anchorX = info.rangeGlobal.center.dx.clamp(
          12.0,
          screen.width - 12.0,
        );
        final alignX = availW <= 0 ? 0.0 : (((anchorX - 12) / availW) * 2 - 1);

        return Positioned(
          left: 12,
          right: 12,
          top: top.clamp(8.0, screen.height - barH - 8),
          child: Align(
            alignment: Alignment(alignX.clamp(-1.0, 1.0), 0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TapRegion(
                  // 与编辑器同组:点工具条不收光标态
                  groupId: 'rich-composer-link-toolbar',
                  child: _FloatingPanel(
                    maxHeight: barH + 4,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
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
                        btn(Icons.link_off_rounded, '移除链接', _unlinkAtCaret),
                        if (_linkIsWholeParagraph(info))
                          btn(
                            Icons.expand_rounded,
                            '加载预览',
                            _convertLinkToPreview,
                          ),
                        Container(
                          width: 1,
                          height: 20,
                          color: scheme.outlineVariant.withValues(alpha: 0.5),
                        ),
                        // 访问:图标 + href 缩略标签
                        Tooltip(
                          message: '访问链接',
                          child: InkWell(
                            onTap: href.isEmpty
                                ? null
                                : () => launchContentLink(this.context, href),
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
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
    Overlay.of(context).insert(_linkToolbarOverlay!);
  }

  /// 编辑链接:预填当前文字+href,提交 = 选中原区间 → 删 → 插新
  /// [text](url)(insertMarkdownSnippet 同 cook 链,官方 replaceText
  /// 同语义)。
  Future<void> _editLinkAtCaret() async {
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
    if (result == null || !mounted || !_linkCaretAlive(info)) return;
    final url = result['url'] ?? '';
    if (url.isEmpty) return;
    final text = (result['text'] ?? '').trim();
    if (editor.editLinkAtomAt(
      info.blockId,
      info.start,
      text: text.isEmpty ? url : text,
      href: url,
    )) {
      return;
    }
    editor.updateSelection(
      EditorSelection(
        base: EditorPosition(blockId: info.blockId, offset: info.start),
        extent: EditorPosition(blockId: info.blockId, offset: info.end),
      ),
    );
    await insertMarkdownSnippet('[${text.isEmpty ? url : text}]($url)');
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
    editor.updateSelection(
      EditorSelection.collapsed(
        EditorPosition(blockId: info.blockId, offset: info.end),
      ),
    );
  }

  /// 加载预览(官方 show-preview):链接独占段 → 先取 onebox 数据种进
  /// cook 引擎(不种的话裸 URL 再 cook 仍是 loading 态链接,出不了
  /// 卡片),再整段替换为裸 URL 经 cook → onebox 岛。
  Future<void> _convertLinkToPreview() async {
    final info = _linkCaret;
    final editor = _editor;
    if (info == null || editor == null || !_linkCaretAlive(info)) {
      return;
    }
    final href = info.href;
    if (href == null || href.isEmpty) return;
    if (!_linkIsWholeParagraph(info)) return;
    final block = editor.textBlockById(info.blockId);
    if (block == null) return;

    final cookService = DiscourseCookService();
    final cooked = await cookService.cook(href);
    if (cooked != null) {
      // 取回 onebox HTML 种进引擎(内部去重,失败静默 —— 拿不到数据
      // 时下面的插入产物仍是可编辑裸链接,无损)
      await cookService.resolveOneboxes(cooked);
    }
    if (!mounted) return;

    // 选中整段内容(含链接前后空白)→ 粘贴语义替换为 onebox 岛
    editor.updateSelection(
      EditorSelection(
        base: EditorPosition(blockId: info.blockId, offset: 0),
        extent: EditorPosition(
          blockId: info.blockId,
          offset: block.content.length,
        ),
      ),
    );
    await insertMarkdownSnippet(href);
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
        onPicker: _showBlockPicker,
        child: child,
      ),
    );
  }

  Future<void> _showBlockPicker(EditorObjectTarget target, Rect anchor) {
    _removeBlockPicker();
    return _presentBlockPicker(target, anchor: anchor);
  }

  List<ComposerBlockChoice> _blockChoices({required bool transformOnly}) {
    final order = [
      'paragraph',
      'h1',
      'h2',
      'image',
      'table',
      'ul',
      'ol',
      'quote',
      'h3',
      'h4',
      'h5',
      'h6',
      'code',
      'hr',
      'details',
      for (final block in AiContentBlock.values) 'ai-${block.name}',
      'callout',
      'spoiler',
      'math',
      'date',
      'link',
      'video',
      'audio',
      'voice',
      'poll',
      'template',
    ];
    final choices = [
      for (final item in _blockCommands)
        if (!transformOnly ||
            ComposerBlockPicker.formatIds.contains(item.$1.first) ||
            item.$1.first == 'quote')
          ComposerBlockChoice(
            id: item.$1.first,
            label: item.$2,
            icon: item.$3,
            keywords: item.$1,
            glyph: item.$1.first == 'paragraph'
                ? 'T'
                : RegExp(r'^h[1-6]$').hasMatch(item.$1.first)
                ? item.$1.first.toUpperCase()
                : null,
            group: order.indexOf(item.$1.first) < 8 ? '常用' : '更多',
            description: switch (item.$1.first) {
              'image' => '上传并插入图片',
              'table' => '用行和列整理内容',
              'code' => '带语法高亮的代码',
              'details' => '可以展开和收起的内容',
              'callout' => '突出提示或重点',
              _ => null,
            },
          ),
    ];
    choices.sort((a, b) => order.indexOf(a.id).compareTo(order.indexOf(b.id)));
    return choices;
  }

  Future<void> _presentBlockPicker(
    EditorObjectTarget target, {
    required Rect anchor,
    bool fromSlash = false,
    String prefix = '',
    int lineStart = 0,
  }) async {
    final editor = _editor;
    final block = editor?.textBlockById(target.blockId);
    if (editor == null || block == null) return;
    final previous = editor.selection;
    final offset = previous?.extent.blockId == block.id
        ? previous!.extent.offset
        : 0;
    final selected = block.isHeading
        ? 'h${block.headingLevel}'
        : block.isListItem
        ? (block.ordered ? 'ol' : 'ul')
        : 'paragraph';
    final picker = ComposerBlockPickerController(
      choices: _blockChoices(
        transformOnly: !fromSlash && block.content.length > 0,
      ),
      selectedId: selected,
      query: fromSlash ? prefix.substring(1) : '',
      autofocusSearch: !fromSlash,
    );
    _blockPicker = picker;
    _pickerFromSlash = fromSlash;
    _pickerBlockId = block.id;
    _slashPrefix = prefix;
    _slashLineStart = lineStart;
    var committedPrefix = prefix;
    picker.onClosing = () {
      if (fromSlash) {
        committedPrefix = _slashPrefix;
        _dismissedSlash = picker.suppressReopen
            ? (block.id, lineStart, committedPrefix)
            : null;
      }
    };
    if (!fromSlash) {
      _dismissObject();
      _contentActions.selectObject(target);
      _objectSelection.beginContextMenu(target);
    }
    try {
      final chosen = await picker.show(
        context: context,
        anchor: () {
          if (!fromSlash) return anchor;
          final bounds = _contentActions.objectBounds(target);
          final caret = _caretGlobalRect ?? anchor;
          return Rect.fromLTWH(
            bounds?.left ?? caret.left,
            caret.top,
            2,
            caret.height,
          );
        },
        viewport: _contentActions.visibleViewportRect,
      );
      if (!mounted ||
          !identical(editor, _editor) ||
          !identical(picker, _blockPicker)) {
        return;
      }
      _blockPicker = null;
      _pickerFromSlash = false;
      final current = editor.textBlockById(block.id);
      if (current == null) return;
      _executingBlockCommand = true;
      try {
        if (fromSlash) {
          if (chosen != null) {
            // Only remove this session's slash prefix at its soft line start;
            // never consume adjacent text or a later edit after the pointer moved.
            if (lineStart > current.content.length ||
                !current.content.text.startsWith(committedPrefix, lineStart)) {
              return;
            }
            editor.updateSelection(
              EditorSelection(
                base: EditorPosition(blockId: block.id, offset: lineStart),
                extent: EditorPosition(
                  blockId: block.id,
                  offset: lineStart + committedPrefix.length,
                ),
              ),
            );
            editor.deleteSelection();
          }
        } else {
          final stillSelected =
              _contentActions.objectSelection?.target == target;
          _objectSelection.dismiss(clearSelection: stillSelected);
          if (chosen != null || stillSelected) {
            editor.updateSelection(
              EditorSelection.collapsed(
                EditorPosition(
                  blockId: block.id,
                  offset: offset.clamp(0, current.content.length),
                ),
              ),
            );
          }
        }
        if (chosen != null && (fromSlash || chosen.id != selected)) {
          await _blockCommands
              .firstWhere((item) => item.$1.first == chosen.id)
              .$4();
        }
      } finally {
        _executingBlockCommand = false;
      }
      if (mounted && picker.restoreFocus) resumeEditing();
    } finally {
      WidgetsBinding.instance.addPostFrameCallback((_) => picker.dispose());
    }
  }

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
  );
  final _objectToolbarKey = GlobalKey();

  void _dismissObject() => _objectSelection.dismiss();

  Future<void> _onObjectMenuRequested(EditorObjectMenuRequest request) async {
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
              _showBlockPicker(request.target, anchor);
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
    final editor = _editor;
    if (editor == null || atom is! LocalDateRun) return;
    final next = await showLocalDateEditDialog(context, initial: atom);
    if (next == null || !mounted) return;
    editor.replaceAtomAt(blockId, offset, next);
  }

  /// 点 details/callout 壳标题 → 弹单行输入改标题(groupId 不变,壳
  /// Element 复用,只有属性变;undo 一步)。
  Future<void> _editContainerTitle(ContainerFrame frame) async {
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
      if (spec == null || !mounted) return;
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
    if (text == null || text == frame.summary || !mounted) return;
    editor.updateContainerFrame(
      frame.groupId,
      DetailsFrame(groupId: frame.groupId, summary: text, open: frame.open, aiGenerated: frame.aiGenerated),
    );
  }

  /// 插入 Callout:属性对话框 → Obsidian 语法经 cook 容器化。
  Future<void> _insertCallout() async {
    final spec = await showCalloutEditDialog(context);
    if (spec == null || !mounted) return;
    await insertMarkdownSnippet('> ${spec.headerMarkdown}\n> 内容');
  }

  /// 手打 `[!type] ` 触发：复用同一 Callout 对话框预填类型并返回完整 markdown。
  Future<String?> _onCalloutTypeTrigger(String type) async {
    final spec = await showCalloutEditDialog(context, type: type);
    if (spec == null || !mounted) return null;
    return '> ${spec.headerMarkdown}\n> 内容';
  }

  /// 加解密工具箱:选区文本(若有)加密为 ```enc 代码块插入。
  ///
  /// pasteBlocks 在选区非空时先删后插 —— 恰好实现「选中内容加密替换」
  /// 语义;无选区时弹窗中手动输入明文。
  Future<void> _insertEncryptedBlock() async {
    final editor = _editor;
    if (editor == null) return;
    final selectedMd = editor.copySelectionAsMarkdown();
    final ciphertext = await showCryptoEncryptSheet(
      context: context,
      initialPlaintext: selectedMd.isEmpty ? null : selectedMd,
    );
    if (ciphertext == null || !mounted) return;
    await insertMarkdownSnippet('```enc\n$ciphertext\n```');
  }

  /// 插入投票:构建对话框 → [poll] BBCode 经 cook 成岛。同帖多投票时
  /// name 必须唯一,先 flush 后按现有 raw 统计 poll 数决定 name=pollN。
  Future<void> _insertPoll() async {
    if (!flushToController()) return;
    final existing = RegExp(r'\[poll[\s\]]')
        .allMatches(widget.controller.text)
        .length;
    final spec = await showPollBuilderDialog(
      context,
      existingPollCount: existing,
    );
    if (spec == null || !mounted) return;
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

  /// 上传完成后在光标处插入图片原子(官方 inline image 同语义;渲染层
  /// data-orig-src 异步解析)。scale 留 null(=100 档,序列化不写后缀,
  /// raw 形态与官方上传一致);选中图后工具条可缩放。
  bool insertUploadedImage({
    required String shortUrl,
    String? targetGridId,
    String alt = '',
    int? width,
    int? height,
  }) {
    final editor = _editor;
    if (editor == null) return false;
    if (targetGridId != null) {
      return appendImagesToGrid(editor, targetGridId, [
        ImageRun(
          src: shortUrl,
          alt: alt,
          width: width?.toDouble(),
          height: height?.toDouble(),
        ),
      ]);
    }
    final sel = editor.selection;
    // 从未聚焦 / 光标停在岛上(整选态):落到最后一个文本块尾
    if (sel == null || editor.textBlockById(sel.extent.blockId) == null) {
      final lastText = editor.blocks.lastWhere(
        (b) => b is TextBlock,
        orElse: () => editor.blocks.last,
      );
      if (lastText is! TextBlock) return false;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(
            blockId: lastText.id,
            offset: lastText.selectionLength,
          ),
        ),
      );
    }
    editor.insertAtom(
      ImageRun(
        src: shortUrl,
        alt: alt,
        width: width?.toDouble(),
        height: height?.toDouble(),
      ),
    );
    // 图后自动换行:图片几乎总是独占一行,插完把光标送到下一行,省得
    // 每次手动敲回车(继续打字就直接接在图后面了)。
    //
    // 这里**必须分块**,不能走 insertNewline 的软换行(哪怕用户把回车
    // 设成软换行)。软换行序列化成行尾两空格 = `<br>`,而图片本身在
    // cook 后就自成一块、独占一行,再叠一个 `<br>` 就变成**两行**;
    // 退出重进草稿时 cook 往返又把它归一掉,于是表现为「打完字回车
    // 偶尔换两行,重开草稿就好了」(实测复现)。分块后结构与往返结果
    // 一致,不再有多余的 `<br>`。
    editor.splitBlock();
    return true;
  }

  // -----------------------------------------------------------------
  // build
  // -----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final editor = _editor;
    if (_importing || editor == null) {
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
      customPanelVisible: _showEmojiPanel,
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
                          ? _objectSelection.hideToolbarForScroll
                          : null,
                      child: CustomScrollView(
                        controller: _scrollController,
                        slivers: [
                          SliverToBoxAdapter(child: _recoveryBanner()),
                          if (widget.header != null)
                            SliverToBoxAdapter(child: widget.header),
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
                                controller: _uploads,
                                taskFilter: _needsUploadPanel,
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
                              child: Listener(
                                behavior: HitTestBehavior.translucent,
                                onPointerDown: (_) =>
                                    _onEditorAreaPointerDown(),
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
                                        child: ComposerReadingPadding(
                                          vertical: const EdgeInsets.symmetric(
                                            vertical: 12,
                                          ),
                                          child: FluxdoEditor(
                                            state: editor,
                                            transientBlockBuilder:
                                                (context, block) {
                                                  if (!_placeholderNodes
                                                      .contains(block.id)) {
                                                    return null;
                                                  }
                                                  final taskId = _uploadBlocks
                                                      .entries
                                                      .where(
                                                        (entry) =>
                                                            entry.value ==
                                                            block.id,
                                                      )
                                                      .firstOrNull
                                                      ?.key;
                                                  final task = _uploads.tasks
                                                      .where(
                                                        (task) =>
                                                            task.id == taskId,
                                                      )
                                                      .firstOrNull;
                                                  return task == null
                                                      ? const SizedBox.shrink()
                                                      : UploadTaskCard(
                                                          controller: _uploads,
                                                          task: task,
                                                        );
                                                },
                                            onEditingActivity: () {
                                              if (!_isDesktop) {
                                                ComposerChromeScope.maybeOf(
                                                  context,
                                                )?.beginInput();
                                              }
                                            },
                                            objectToolbarManaged: true,
                                            suppressSelectionHandles:
                                                _toolsOpen ||
                                                _showEmojiPanel ||
                                                _toolsAnchor.presenting,
                                            onAddGridImages: (id) =>
                                                _pickAndUploadImages(
                                                  gridId: id,
                                                ),
                                            addingImageGrids: _addingImageGrids,
                                            gridPendingUploadsBuilder:
                                                (context, id) => [
                                                  for (final task
                                                      in _uploads.tasks)
                                                    if (_uploadGrids[task.id] ==
                                                        id)
                                                      UploadGridTile(
                                                        controller: _uploads,
                                                        task: task,
                                                      ),
                                                ],
                                            gridControlSurfaceBuilder:
                                                (_, child) =>
                                                    ComposerObjectSurface(
                                                      compact: true,
                                                      radius: 8,
                                                      child: child,
                                                    ),
                                            caretViewportInsets: EdgeInsets.only(
                                              // 创建/编辑页的顶栏覆盖在滚动区上方。
                                              top:
                                                  ComposerChromeScope.topInsetOf(
                                                    context,
                                                  ),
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
                                                  uploadBuilder:
                                                      _buildUploadPlaceholder,
                                                ),
                                            // 粘贴导入:剪贴板 markdown → cook 链路 →
                                            // 编辑块(失败/不可用时 FluxdoEditor 内部
                                            // 降级纯文本粘贴)
                                            semanticMarkdownInserter:
                                                _insertSemanticMarkdown,
                                            virtualPointer: _virtualPointer,
                                            contentActions: _contentActions,
                                            // 富粘贴:剪贴板 text/html(网页/Word)
                                            // → markdown 清洗 → 同一条 cook 导入链;
                                            // 无 html/转换落空回落上面纯文本路径
                                            semanticRichPasteInserter:
                                                _importRichPaste,
                                            // 手打 `[!type] ` 触发完整 Callout 对话框
                                            onCalloutTypeTrigger:
                                                _onCalloutTypeTrigger,
                                            // 双击岛 → 源码编辑对话框
                                            onIslandEditRequest: (island) =>
                                                _editIsland(island, preview: true),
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
                                            onTableContextChanged: _isDesktop
                                                ? null
                                                : _updateTableContext,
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
                                            onCaretRectChanged: (r) {
                                              if (r == _caretGlobalRect) return;
                                              _caretGlobalRect = r;
                                              _blockPicker?.refreshAnchor();
                                              _mentionOverlay?.markNeedsBuild();
                                              _emojiOverlay?.markNeedsBuild();
                                            },
                                            // 浮层激活时接管上下/回车/Esc(否则被编辑
                                            // 器拿去移光标)
                                            keyEventInterceptor:
                                                _interceptKeyEvent,
                                            // 移动端软键盘 IME 回车同样触发浮层确认与块完成
                                            onImeNewline: _handleImeNewline,
                                            baseTextStyle: Theme.of(context)
                                                .textTheme
                                                .bodyLarge
                                                ?.copyWith(height: 1.5),
                                          ),
                                        ),
                                      ),
                                    ],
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
        objectToolbarKey: _objectToolbarKey,
        onResumeEditing: resumeEditing,
        topBanner: _isDesktop ? null : widget.toolbarBanner,
        metaBar: _isDesktop ? null : widget.metaBar,
        isEmojiPanelVisible: _showEmojiPanel,
        onToggleEmoji: _toggleEmojiPanel,
        // 桌面端表情按钮由弹层锚点包裹(跟随定位 + toggle 无闪烁)
        emojiPopover: _emojiPopover,
        uploading: _uploadingCount > 0,
        onPickImage: _pickAndUploadImages,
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
            : () {
                // 先落盘再切换:controller.text 即最新 markdown,
                // 宿主换 MarkdownEditor 后内容无缝衔接
                if (!flushToController()) return;
                // 关键:两编辑器共用同一 focusNode,富文本用自管 IME
                // (EditorImeClient 持全局 TextInput 连接)。切换是
                // AnimatedSwitcher 150ms 动画,期间富↔源并存;焦点始终
                // 停在同一 focusNode(hasFocus 不变)→ 富文本 _ime.detach
                // (只在失焦时触发)不会跑 → 源码 TextField 抢不到有效
                // 连接 = 切过去无法输入/删除。unfocus 主动让富文本失焦
                // 放开连接,再延迟交棒回同一 node —— 彼时富文本已
                // 退场,挂着它的源码 TextField attach 即干净重连,
                // 切完立刻能打能删(不用点一下正文)。
                _editorFocus.unfocus();
                _switchToSource();
                if (!_ownsFocus) {
                  final node = _editorFocus;
                  final controller = widget.controller;
                  // 宿主已换 KeyedSubtree 直切(无 150ms 并存窗口),
                  // 80ms 只等本帧 dispose 落定
                  Timer(const Duration(milliseconds: 80), () {
                    // 本 State 已 dispose,不查 mounted;node/controller
                    // 归宿主所有。220ms 内页面整体退场会撞已 dispose
                    // 对象 —— fire-and-forget 场景,吞掉即可。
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
              },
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
            // 表情切回键盘时保留格式行，直到真实键盘高度接上。
            if (next != _RichPanelType.keyboard) {
              _returningToKeyboard = false;
            } else if (wasCustom) {
              _returningToKeyboard =
                  MediaQuery.viewInsetsOf(context).bottom == 0 &&
                  (_panelController.keyboardHeight == 0 ||
                      isComposerDockedKeyboardHeight(
                        _panelController.keyboardHeight,
                      ));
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
              return ComposerKeyboardSpace(
                heldHeight: _returningToKeyboard ? _panelHeight : null,
                onHandoffComplete: _finishKeyboardHandoff,
              );
            case ChatBottomPanelType.other:
              if (data == _RichPanelType.emoji) {
                return ColoredBox(color: surface, child: _buildEmojiPanel());
              }
              return const SizedBox.shrink();
            case ChatBottomPanelType.none:
              return const ComposerKeyboardSpace();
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

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (PlatformUtils.isDesktop &&
        ComposerDesktopViewport.maybeOf(context) != null) {
      return ComposerDesktopWorkbench(
        anchor: widget.toolsAnchor,
        onExpandTools: widget.onToggleTools,
        onResetPinned: widget.onResetPinned,
        emoji: _buildEmojiButton(theme, compact: true),
        tools: _buildMiddleTools(theme, anchored: false),
        contentActions: widget.contentActions == null
            ? null
            : ContentActionsButton(
                provider: RichContentActions(widget.contentActions!),
                listenable: widget.state,
                iconSize: 19,
                width: 38,
                height: 38,
              ),
        history: [
          for (final redo in [false, true])
            IconButton(
              tooltip: _tip(
                redo ? S.current.toolbar_redo : S.current.toolbar_undo,
                redo ? 'redo' : 'undo',
              ),
              icon: Icon(redo ? AppIcons.redo : AppIcons.undo, size: 19),
              onPressed: (redo ? widget.state.canRedo : widget.state.canUndo)
                  ? () => _desktopAction(
                      redo ? widget.state.redo : widget.state.undo,
                    )
                  : null,
            ),
        ],
        controls: [
          if (widget.onSwitchToSource != null)
            ComposerModeButton(rich: true, onPressed: widget.onSwitchToSource),
        ],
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
                  provider: RichContentActions(widget.contentActions!),
                  listenable: widget.state,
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
        child: ValueListenableBuilder<ComposerObjectSelection?>(
          valueListenable: widget.objectSelection,
          builder: (context, selection, child) => selection == null
              ? child!
              : ComposerObjectToolbar(
                  menuAnchorKey: widget.objectToolbarKey,
                  selection: selection,
                ),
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

/// 编辑器辅助浮层容器(mention /链接面板):圆角 12 + 细边框 +
/// 柔和投影 + surface 底 —— 对齐 app 弹层视觉,替代裸 Material elevation。
class _FloatingPanel extends StatelessWidget {
  const _FloatingPanel({required this.maxHeight, required this.child});

  final double maxHeight;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: ShapeDecoration(
        color: scheme.surfaceContainerLow,
        shadows: [
          BoxShadow(
            color: Colors.black.withValues(alpha: 0.18),
            blurRadius: 24,
            offset: const Offset(0, 8),
          ),
        ],
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
          side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.5)),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      // Material 祖先:面板内容常含 InkWell/TextField(图片工具条按钮、
      // alt 输入条),OverlayEntry 不在页面 Material 树下,缺它直接
      // "No Material widget found" 红屏。transparency 不遮 Container 装饰。
      child: Material(
        type: MaterialType.transparency,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: child,
        ),
      ),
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

/// mention 候选行:头像/群组首字母 + @用户名/显示名 + 群组徽标
/// (纯文本编辑器 mention 面板同视觉语言)。
class _MentionRow extends StatelessWidget {
  const _MentionRow({
    required this.item,
    required this.onTap,
    this.selected = false,
  });

  final MentionItem item;
  final VoidCallback onTap;

  /// 键盘选中项(回车确认的目标),画一层底色。
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final mentionName = item.mentionName;
    final displayName = item.displayName;
    final showName = displayName.isNotEmpty && displayName != mentionName;
    final avatarUrl = item.isUser
        ? item.user?.getAvatarUrl(AppConstants.baseUrl, size: 48)
        : null;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.12)
            : Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                if (avatarUrl != null && avatarUrl.isNotEmpty)
                  SmartAvatar(
                    imageUrl: avatarUrl,
                    radius: 12,
                    fallbackText: mentionName,
                  )
                else
                  CircleAvatar(
                    radius: 12,
                    backgroundColor: item.isGroup
                        ? scheme.secondaryContainer
                        : scheme.primaryContainer,
                    child: Text(
                      mentionName.isEmpty
                          ? '?'
                          : mentionName[0].toUpperCase(),
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                        color: item.isGroup
                            ? scheme.onSecondaryContainer
                            : scheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '@$mentionName',
                        style: const TextStyle(
                          fontSize: 13,
                          fontWeight: FontWeight.w500,
                        ),
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (showName)
                        Text(
                          displayName,
                          style: TextStyle(
                            fontSize: 11,
                            color: scheme.onSurfaceVariant,
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                    ],
                  ),
                ),
                if (item.isGroup) ...[
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: ShapeDecoration(
                      color: scheme.secondaryContainer,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: context.shapes.borderRadius(4),
                      ),
                    ),
                    child: Text(
                      S.current.mention_group,
                      style: TextStyle(
                        fontSize: 10,
                        color: scheme.onSecondaryContainer,
                      ),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// emoji 候选行:图片 + `:name:`,靠别名命中时把命中的那个别名也标出来
/// (搜"笑死"出来一排脸,不标就不知道为什么是它们)。
class _EmojiCandidateRow extends StatelessWidget {
  const _EmojiCandidateRow({
    required this.hit,
    required this.onTap,
    this.selected = false,
  });

  final EmojiAliasHit hit;
  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.12)
            : Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                Image(
                  image: emojiImageProvider(
                    EmojiHandler().getEmojiUrl(hit.name),
                  ),
                  width: 20,
                  height: 20,
                  errorBuilder: (_, _, _) => const SizedBox(width: 20),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    ':${hit.name}:',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                if (hit.matchedAlias != null) ...[
                  const SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      hit.matchedAlias!,
                      style: TextStyle(
                        fontSize: 11,
                        color: scheme.onSurfaceVariant,
                      ),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// emoji 浮层末行「更多」:跳去表情面板接着搜。
class _EmojiMoreRow extends StatelessWidget {
  const _EmojiMoreRow({required this.onTap, this.selected = false});

  final VoidCallback onTap;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
      child: Material(
        color: selected
            ? scheme.primary.withValues(alpha: 0.12)
            : Colors.transparent,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Row(
              children: [
                Icon(
                  Symbols.more_horiz_rounded,
                  size: 20,
                  color: context.emphasis.accent,
                ),
                const SizedBox(width: 8),
                Text(
                  S.current.emoji_more,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: context.emphasis.accent,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
