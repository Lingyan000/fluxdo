import 'package:common_ui/common_ui.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_submission_snapshot.dart';

import '../widgets/markdown_editor/uploads/upload_task_labels.dart';

import 'package:fluxdo/widgets/markdown_editor/composer_draft_status.dart';

import '../widgets/markdown_editor/composer_chrome.dart';
import '../utils/platform_utils.dart';

import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/draft_store_provider.dart';

import 'package:fluxdo/widgets/common/error_view.dart';
import 'package:fluxdo/widgets/common/top_fade_scrim.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_shortcuts.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_close_confirmation.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_switch_fade.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_workbench.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_page_chrome.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_header_actions.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_view_mode_switcher.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/draft.dart';
import 'package:fluxdo/models/shortcut_binding.dart';

import 'package:fluxdo/providers/discourse_providers.dart';
import 'package:fluxdo/services/composer_min_length_resolver.dart';
import 'package:fluxdo/widgets/common/character_counts_overlay.dart';
import 'package:fluxdo/services/toast_service.dart';
import 'package:dio/dio.dart';
import 'package:fluxdo/services/ai_post_review_service.dart';
import 'package:fluxdo/services/app_error_handler.dart';
import 'package:fluxdo/services/network/exceptions/api_exception.dart';
import 'package:fluxdo/widgets/ai/ai_post_review_button.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_renderer.dart';
import 'package:fluxdo/services/draft_controller.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/providers/shortcut_provider.dart';
import 'package:fluxdo/widgets/topic/topic_editor_helpers.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;

import '../constants.dart';
import '../l10n/s.dart';
import '../theme/theme_style.dart';
import '../utils/dialog_utils.dart';
import '../utils/discourse_url_parser.dart';
import 'pending_posts_page.dart';

class CreateTopicPage extends ConsumerStatefulWidget {
  final int? initialCategoryId;
  final List<String>? initialTags;

  /// 预填标题/内容(待审内容撤回重编辑等场景);
  /// 传入任一时跳过草稿恢复提示,避免覆盖预填
  final String? initialTitle;
  final String? initialContent;
  final String draftKey;

  /// 入口提前发起的草稿预取请求，减少进入后的等待窗口。
  final Future<Draft?>? preloadedDraftFuture;

  /// 从草稿箱直接打开已有草稿时传入：首帧直接恢复并跳过恢复提示条，
  /// 后台静默与云端对齐序列号。
  final Draft? initialDraft;

  /// 为 true 时，后台加载到草稿后直接静默恢复，不弹出恢复提示条。
  final bool autoRestoreDraft;

  const CreateTopicPage({
    super.key,
    this.initialCategoryId,
    this.initialTags,
    this.initialTitle,
    this.initialContent,
    this.draftKey = Draft.newTopicKey,
    this.preloadedDraftFuture,
    this.initialDraft,
    this.autoRestoreDraft = false,
  });

  @override
  ConsumerState<CreateTopicPage> createState() => _CreateTopicPageState();
}

class _CreateTopicPageState extends ConsumerState<CreateTopicPage> {
  /// 富文本导入失败时本次会话降级纯文本
  bool _richFallback = false;
  bool _pendingRichSwitch = false;
  bool _allowClose = false;
  bool _closePending = false;
  bool _richModeEnabled = false;

  Future<void> _closeWithCurrentContent(dynamic result) async {
    if (_closePending || _allowClose) return;
    _closePending = true;
    try {
      if (!_submitted && !_discarded && !_isSubmitting) {
        final ready = _richKey.currentState?.prepareToClose() ?? true;
        if (!ready) {
          final discard = await confirmComposerDiscard(
            context,
            synchronizationFailed: true,
          );
          if (!mounted || !discard) return;
          _discarded = true;
          _draftController.disable();
          _richKey.currentState?.prepareForDocumentReplacement();
        }
      }
      if (!mounted) return;
      setState(() => _allowClose = true);
      // 等待 PopScope 更新许可；dispose 随后保存刚刚同步的草稿。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop(result);
      });
    } finally {
      _closePending = false;
    }
  }

  bool get _hasPendingUploads =>
      (_editorKey.currentState?.hasPendingUploads ?? false) ||
      (_richKey.currentState?.hasPendingUploads ?? false);

  /// 富文本未就绪或导出失败时，绝不能消费 controller 中的旧镜像。
  bool _flushRichContent() {
    final rich = _richKey.currentState;
    final ready = rich != null
        ? rich.flushToController()
        : (_showPreview ||
              _richFallback ||
              !ref.read(preferencesProvider).useRichComposer);
    if (!ready) {
      ToastService.showError(S.current.composer_syncFailed);
    }
    return ready;
  }

  var _richKey = GlobalKey<RichComposerEditorState>();
  final _switchTransition = ComposerSwitchTransitionController();
  double? _pendingSwitchScrollFraction;
  double? _pendingSwitchHeldKeyboardHeight;
  bool _pendingFocusAfterSwitch = false;
  bool _pendingTitleFocusAfterSwitch = false;
  int? _pendingSwitchToken;

  final _formKey = GlobalKey<FormState>();
  final _chrome = ComposerChromeController();
  double get _topChromeInset =>
      TopFadeScrim.barHeightFor(context) +
      (PlatformUtils.isDesktop &&
              MediaQuery.sizeOf(context).width < ComposerPageGrid.expandedWidth
          ? 56
          : 0);

  final _titleController = TextEditingController();
  // 标题与正文同样按模式拆分独立 FocusNode：
  // 若双模编辑器里的标题框共用同一 FocusNode，切换瞬间节点 hasFocus 恒为 true，
  // 新挂载的 EditableText 不会触发焦点变更回调打开 IME 连接，保活超时后键盘会被收起。
  final _richTitleFocusNode = FocusNode(
    debugLabel: 'CreateTopicRichTitleFocus',
  );
  final _sourceTitleFocusNode = FocusNode(
    debugLabel: 'CreateTopicSourceTitleFocus',
  );
  FocusNode get _titleFocusNode =>
      (ref.read(preferencesProvider).useRichComposer && !_richFallback)
      ? _richTitleFocusNode
      : _sourceTitleFocusNode;
  final _contentController = TextEditingController();
  // 双模编辑器各自持有独立 FocusNode，切模式时由新节点同帧直接接管焦点，
  // 无需提前 unfocus() 触发系统 TextInput.hide 导致移动端软键盘下坠抽搐。
  final _richFocusNode = FocusNode(debugLabel: 'CreateTopicRichFocus');
  final _sourceFocusNode = FocusNode(debugLabel: 'CreateTopicSourceFocus');
  FocusNode get _contentFocusNode =>
      (ref.read(preferencesProvider).useRichComposer && !_richFallback)
      ? _richFocusNode
      : _sourceFocusNode;
  var _editorKey = GlobalKey<MarkdownEditorState>();
  late final ShortcutSurfaceBinding _shortcutSurfaceBinding =
      ShortcutSurfaceBinding(
        ref: ref,
        id: ShortcutSurfaceIds.createTopic,
        triggerAction: ShortcutAction.createTopic,
        kind: ShortcutSurfaceKind.route,
        repeatBehavior: ShortcutSurfaceRepeatBehavior.reveal,
        passthroughActions: ShortcutSurfaceActionSets.globalRoutePassthrough,
      );
  ModalRoute<dynamic>? _route;

  Category? _selectedCategory;
  List<String> _selectedTags = [];
  bool _isSubmitting = false;
  bool _submitted = false; // 提交成功标志，防止 dispose 重新保存草稿
  bool _discarded = false; // 用户明确舍弃，防止 dispose 重新保存草稿
  bool _showPreview = false;
  String? _templateContent;
  bool _isLoadingDraft = false;
  Draft? _pendingRestoreDraft;
  bool _userModifiedBeforeDraftReady = false;
  bool _categoryManuallySelected = false;
  String? _pendingAutoTemplateText;
  bool _showEmojiPanel = false;
  bool _createAsPostVoting = false; // post-voting(问答)模式
  Timer? _featuredLinkDebounce;
  int _titleChangeGeneration = 0;
  bool _isResolvingFeaturedLink = false;
  bool _updatingFeaturedLinkTitle = false;

  /// 对齐官方 `autoPosted`：标题 URL 已自动搬运过一次的门闩
  bool _featuredLinkAutoPosted = false;
  String? _featuredLink;

  int _contentLength = 0;

  // 草稿控制器
  late final DraftController _draftController;
  bool _restoringDraft = false;
  bool _reloadingDraft = false;
  bool _hasRestoredDraft = false;
  int? _draftCategoryId;
  ProviderSubscription<AsyncValue<List<Category>>>? _draftCategorySubscription;
  ProviderSubscription<AsyncValue<List<Category>>>? _filterCategorySubscription;

  bool get _shouldAutoRestoreDraft =>
      widget.initialDraft != null || widget.autoRestoreDraft;

  @override
  void initState() {
    super.initState();
    _contentController.addListener(_updateContentLength);

    // 初始化草稿控制器
    _draftController = DraftController(
      draftKey: widget.draftKey,
      localStore: ref.read(localDraftStoreProvider),
      onRemoteDraftChanged: (data) {
        if (!mounted || _allowClose || _submitted || _discarded) return;
        if (_pendingRestoreDraft != null && !_reloadingDraft) {
          setState(
            () => _pendingRestoreDraft = Draft(
              draftKey: widget.draftKey,
              data: data,
            ),
          );
          return;
        }
        if (!_isLoadingDraft || _reloadingDraft) {
          _restoreDraft(Draft(draftKey: widget.draftKey, data: data));
        }
      },
      currentEditorData: () {
        if (!mounted ||
            (_isLoadingDraft && !_reloadingDraft) ||
            _pendingRestoreDraft != null) {
          return null;
        }
        if (!_flushRichContent()) return null;
        return _currentDraftData();
      },
      canAdoptRemote: () =>
          mounted &&
          !_hasPendingUploads &&
          !(_richKey.currentState?.isMirrorSyncBlocked ?? false),
    );

    // 预填标题/内容(待审内容撤回重编辑等场景):直接落 controller,
    // 并跳过草稿恢复提示,避免旧草稿覆盖预填内容
    final hasInitialPrefill =
        (widget.initialTitle?.isNotEmpty ?? false) ||
        (widget.initialContent?.isNotEmpty ?? false);
    final initialDraft = hasInitialPrefill ? null : widget.initialDraft;

    // 首帧同步装配：从草稿箱进入直接填草稿，否则乐观预填已缓存的分类/标签/模板
    if (initialDraft != null) {
      _prefillInitialDraftSynchronously(initialDraft);
    } else {
      _prefillFilterSynchronously(allowTemplate: !hasInitialPrefill);
    }
    _titleLength = _titleController.text.trim().length;
    _contentLength = _contentController.text.length;

    // 添加草稿自动保存监听
    // 标题上的三件事（featured link 解析 / 草稿 / 计数器）合并成一个监听，
    // 标题输入是热路径，不必每个按键跑三轮回调。
    _titleController.addListener(_onTitleInputChanged);
    _contentController.addListener(_onContentControllerChanged);

    if (hasInitialPrefill) {
      if (widget.initialTitle != null) {
        _titleController.text = widget.initialTitle!;
      }
      if (widget.initialContent != null) {
        _contentController.text = widget.initialContent!;
      }
    } else {
      // 后台静默核对云端/本地草稿，不阻塞首帧渲染与键盘弹起
      _isLoadingDraft = true;
      unawaited(_loadExistingDraft());
    }

    // 首帧后异步补齐尚未就绪的分类/标签，并在手机端空白新建时顺畅拉起标题键盘
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _allowClose) return;
      if (initialDraft != null) {
        if (_draftCategoryId != null && _selectedCategory == null) {
          _restoreCategoryFromDraft(_draftCategoryId!);
        }
      } else {
        _applyCurrentFilter();
      }
      if (!PlatformUtils.isDesktop &&
          !hasInitialPrefill &&
          !_hasRestoredDraft &&
          !_shouldAutoRestoreDraft &&
          !_contentFocusNode.hasFocus &&
          _titleController.text.isEmpty &&
          _bodyIsDefault()) {
        _titleFocusNode.requestFocus();
      }
    });
    // 按当前已同步命中分类（或站点默认）计算首帖最小字数，后续切换分类会再刷新
    _refreshMinContentLength();
    _draftLifecycle = AppLifecycleListener(
      onInactive: _flushDraftForLifecycle,
      onPause: _flushDraftForLifecycle,
      onResume: () => _flushDraftForLifecycle(refresh: true),
    );
  }

  /// 从草稿箱直进时，在首帧同步填入草稿内容（位于注册草稿监听之前，不触发误保存）。
  void _prefillInitialDraftSynchronously(Draft draft) {
    _hasRestoredDraft = true;
    _titleController.text = draft.data.title ?? '';
    _contentController.text = draft.data.reply ?? '';
    _selectedTags = List.of(draft.data.tags ?? const []);
    _draftCategoryId = draft.data.categoryId;

    final categoryId = _draftCategoryId;
    if (categoryId == null) return;
    final categories = ref.read(categoriesProvider).value;
    if (categories == null) return;
    final category = categories.where((c) => c.id == categoryId).firstOrNull;
    if (category != null && category.canCreateTopic) {
      _selectedCategory = category;
      if (category.onlyPostVotingInThisCategory ||
          category.createAsPostVotingDefault) {
        _createAsPostVoting = true;
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == null || identical(route, _route)) return;
    _route = route;
    _shortcutSurfaceBinding.registerDeferred(
      context,
      onClose: () => Navigator.of(context).maybePop(),
      onFocus: _revealSelf,
    );
  }

  void _revealSelf() {
    final route = _route;
    final navigator = route?.navigator;
    if (route == null || navigator == null || route.isCurrent) return;
    navigator.popUntil((candidate) => identical(candidate, route));
  }

  /// 静默把富文本内容同步到 controller，用于内部判断与补救保存，不弹失败提示，
  /// 且不主动提交正在进行中的表格/代码块原位编辑以免抢走焦点。
  void _syncRichToControllerSilently() {
    _richKey.currentState?.flushToController(commitInlineEdits: false);
  }

  /// 判断用户是否已经输入了实质内容（标题非空，或正文偏离空白/分类模板）。
  bool _hasMeaningfulUserInput() {
    return _titleController.text.trim().isNotEmpty || !_bodyIsDefault();
  }

  /// 后台静默核对现有草稿：
  /// - 从草稿箱等入口直进时直接静默对齐/恢复，不弹提示条；
  /// - 常规新建页有草稿时在底部工具岛上方轻盈浮出胶囊提示条，无草稿时不打扰。
  Future<void> _loadExistingDraft() async {
    Draft? draft;
    try {
      draft = await _draftController.loadDraft(
        preloadedDraftFuture: widget.preloadedDraftFuture,
      );
    } finally {
      if (mounted && !_allowClose) {
        if (_shouldAutoRestoreDraft) {
          // 必须先同步富文本缓冲再解除加载态，避免 800ms 镜像窗口内清空正文
          // 漏记 _userModifiedBeforeDraftReady 而被旧草稿复活。
          _syncRichToControllerSilently();
          setState(() => _isLoadingDraft = false);
          final modifiedEarly = _userModifiedBeforeDraftReady;
          _userModifiedBeforeDraftReady = false;
          if (modifiedEarly) {
            _draftController.scheduleSave(_currentDraftData());
          } else {
            final latest = _draftController.currentDraft ?? draft;
            if (latest != null &&
                latest.hasContent &&
                latest.data.contentFingerprint !=
                    _currentDraftData().contentFingerprint) {
              if (_hasPendingUploads) {
                setState(() => _pendingRestoreDraft = latest);
              } else {
                _restoreDraft(latest);
              }
            }
          }
        } else if (draft != null && draft.hasContent) {
          setState(() {
            _isLoadingDraft = false;
            _pendingRestoreDraft = draft;
          });
        } else {
          _syncRichToControllerSilently();
          setState(() => _isLoadingDraft = false);
          final shouldSaveEarlyInput =
              _userModifiedBeforeDraftReady &&
              (_hasMeaningfulUserInput() ||
                  _categoryManuallySelected ||
                  _selectedTags.isNotEmpty);
          _userModifiedBeforeDraftReady = false;
          if (shouldSaveEarlyInput || _hasMeaningfulUserInput()) {
            _draftController.scheduleSave(_currentDraftData());
          }
        }
      }
    }
  }

  /// 点击顶部草稿提示条的「恢复」
  void _acceptPendingDraft() {
    final pending = _pendingRestoreDraft;
    if (pending == null) return;
    final target = _draftController.currentDraft ?? pending;
    _pendingRestoreDraft = null;
    _userModifiedBeforeDraftReady = false;
    _categoryManuallySelected = false;
    _restoreDraft(target);
  }

  /// 点击顶部草稿提示条的「丢弃」
  void _discardPendingDraft() {
    if (_pendingRestoreDraft == null) return;
    setState(() => _pendingRestoreDraft = null);
    _syncRichToControllerSilently();
    final keepUserInput = _hasMeaningfulUserInput();
    _userModifiedBeforeDraftReady = false;
    if (keepUserInput) {
      // 用户已抢先写下新内容，丢弃旧草稿的同时保留并保存新内容。
      _draftController.scheduleSave(_currentDraftData());
    } else {
      unawaited(_draftController.deleteDraft());
    }
  }

  /// 恢复草稿内容
  void _restoreDraft(Draft draft) {
    _restoringDraft = true;
    _pendingRestoreDraft = null;
    _pendingAutoTemplateText = null;
    _richKey.currentState?.prepareForDocumentReplacement();
    _richKey = GlobalKey<RichComposerEditorState>();
    _editorKey = GlobalKey<MarkdownEditorState>();
    _hasRestoredDraft = true;
    _featuredLinkDebounce?.cancel();
    _titleChangeGeneration++;
    _draftCategorySubscription?.close();
    _filterCategorySubscription?.close();
    _filterCategorySubscription = null;
    try {
      _titleController.text = draft.data.title ?? '';
      _contentController.text = draft.data.reply ?? '';
      setState(() {
        _templateContent = null;
        _selectedTags = List.of(draft.data.tags ?? const []);
        _selectedCategory = null;
        _draftCategoryId = draft.data.categoryId;
        _featuredLink = null;
        _featuredLinkAutoPosted = false;
      });
      if (_draftCategoryId != null) {
        _restoreCategoryFromDraft(_draftCategoryId!);
      }
    } finally {
      _restoringDraft = false;
    }
  }

  /// 从草稿恢复分类
  void _restoreCategoryFromDraft(int categoryId) {
    _draftCategorySubscription = ref.listenManual(categoriesProvider, (
      previous,
      next,
    ) {
      next.whenData((categories) {
        if (!mounted || _draftCategoryId != categoryId) return;
        final category = categories
            .where((c) => c.id == categoryId)
            .firstOrNull;
        if (category != null && category.canCreateTopic) {
          setState(() => _selectedCategory = category);
        }
      });
    }, fireImmediately: true);
  }

  void _onContentControllerChanged() {
    if (_pendingAutoTemplateText != null &&
        _contentController.text == _pendingAutoTemplateText) {
      _pendingAutoTemplateText = null;
      return;
    }
    _onDraftContentChanged();
  }

  /// 草稿内容变化时触发保存
  void _onDraftContentChanged() {
    if (_restoringDraft) return;
    if (_isLoadingDraft || _pendingRestoreDraft != null) {
      // 后台核对草稿或顶部恢复提示条待决定期间，只记录用户已动手输入，
      // 绝不提前上传覆写云端草稿。
      _userModifiedBeforeDraftReady = true;
      return;
    }
    _draftController.scheduleSave(_currentDraftData());
  }

  DraftData _currentDraftData() => DraftData(
    title: _titleController.text,
    reply: _contentController.text,
    categoryId: _selectedCategory?.id ?? _draftCategoryId,
    tags: _selectedTags.isNotEmpty ? _selectedTags : null,
    action: 'createTopic',
    archetypeId: 'regular',
  );

  AppLifecycleListener? _draftLifecycle;
  void _flushDraftForLifecycle({bool refresh = false}) {
    if (!mounted ||
        _isSubmitting ||
        _isLoadingDraft ||
        _pendingRestoreDraft != null ||
        _submitted ||
        _discarded) {
      return;
    }
    if (!_flushRichContent()) return;
    if (refresh) {
      _draftController.scheduleSave(_currentDraftData());
      _draftController.retryPending();
    } else {
      _draftController.saveNow(_currentDraftData());
    }
  }

  Future<void> _reloadRemoteDraft() async {
    setState(() {
      _reloadingDraft = true;
      _isLoadingDraft = true;
    });
    try {
      if (!await _draftController.reloadFromRemote() && mounted) {
        ToastService.showError(S.current.composer_draftReloadFailed);
      }
    } finally {
      if (mounted) {
        setState(() {
          _isLoadingDraft = false;
          _reloadingDraft = false;
        });
      }
    }
  }

  bool _retryingDraft = false;
  Future<void> _retryDraftSave() async {
    if (_isSubmitting || _retryingDraft) return;
    _retryingDraft = true;
    try {
      if (!_flushRichContent()) return;
      final force = _draftController.hasConflict;
      if (force &&
          !await confirmComposerDraftOverwrite(
            context,
            onReload: _reloadRemoteDraft,
          )) {
        return;
      }
      if (!mounted) return;
      await _draftController.saveNow(_currentDraftData(), forceSave: force);
    } finally {
      _retryingDraft = false;
    }
  }

  /// 舍弃草稿
  Future<void> _discardDraft() async {
    final confirm = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.createTopic_discardPost),
        content: Text(context.l10n.createTopic_discardPostContent),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.common_cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.common_discard),
          ),
        ],
      ),
    );

    if (confirm == true && mounted) {
      _discarded = true;
      _draftController.disable();
      await _draftController.deleteDraft();
      if (mounted) Navigator.of(context).pop();
    }
  }

  /// 首帧同步装配已缓存的分类、标签与模板（在 initState 中执行，不触发草稿保存）。
  void _prefillFilterSynchronously({required bool allowTemplate}) {
    if (widget.initialTags != null &&
        widget.initialTags!.isNotEmpty &&
        _selectedTags.isEmpty) {
      _selectedTags = List.of(widget.initialTags!);
    }

    final targetCategoryId =
        widget.initialCategoryId ??
        PreloadedDataService().defaultComposerCategoryIdSync;
    if (targetCategoryId == null) return;

    final categories = ref.read(categoriesProvider).value;
    if (categories == null) return;

    final category = categories
        .where((c) => c.id == targetCategoryId)
        .firstOrNull;
    if (category == null || !category.canCreateTopic) return;

    _selectedCategory = category;
    if (category.onlyPostVotingInThisCategory ||
        category.createAsPostVotingDefault) {
      _createAsPostVoting = true;
    }
    if (allowTemplate &&
        _contentController.text.isEmpty &&
        category.topicTemplate != null &&
        category.topicTemplate!.isNotEmpty) {
      _templateContent = category.topicTemplate;
      _contentController.text = category.topicTemplate!;
    }
  }

  void _applyCurrentFilter() async {
    if (_hasRestoredDraft || _categoryManuallySelected) return;

    // 应用传入的标签
    if (widget.initialTags != null &&
        widget.initialTags!.isNotEmpty &&
        _selectedTags.isEmpty) {
      setState(() => _selectedTags = List.of(widget.initialTags!));
    }

    if (_selectedCategory != null) return;

    // 优先使用传入的分类，否则使用站点默认分类
    int? targetCategoryId =
        widget.initialCategoryId ??
        PreloadedDataService().defaultComposerCategoryIdSync;
    targetCategoryId ??= await PreloadedDataService()
        .getDefaultComposerCategoryId();
    if (!mounted ||
        _hasRestoredDraft ||
        _categoryManuallySelected ||
        _selectedCategory != null ||
        targetCategoryId == null) {
      return;
    }

    final resolvedCategoryId = targetCategoryId;
    _filterCategorySubscription?.close();
    // 监听 categories 加载完成，到达后温和补齐默认分类和模板
    _filterCategorySubscription = ref.listenManual(categoriesProvider, (
      previous,
      next,
    ) {
      next.whenData((categories) {
        if (!mounted ||
            _hasRestoredDraft ||
            _categoryManuallySelected ||
            _selectedCategory != null) {
          return;
        }
        final category = categories
            .where((c) => c.id == resolvedCategoryId)
            .firstOrNull;
        if (category != null && category.canCreateTopic) {
          _applyDefaultCategory(category);
        }
      });
    }, fireImmediately: true);
  }

  /// 异步到达的默认分类温和合并：不覆盖用户手动输入，不主动写入草稿。
  void _applyDefaultCategory(Category category) {
    _filterCategorySubscription?.close();
    _filterCategorySubscription = null;
    setState(() {
      _selectedCategory = category;
      if (category.onlyPostVotingInThisCategory ||
          category.createAsPostVotingDefault) {
        _createAsPostVoting = true;
      }
    });
    _refreshMinContentLength();
    _applyCategoryTemplate(category, isAuto: true);
  }

  @override
  void dispose() {
    final rich = _richKey.currentState;
    final currentContentSafe = rich != null
        ? rich.flushToController()
        : (_allowClose || _showPreview || _richFallback || !_richModeEnabled);
    _draftCategorySubscription?.close();
    _filterCategorySubscription?.close();
    _draftLifecycle?.dispose();
    _switchTransition.dispose();
    _chrome.dispose();
    _shortcutSurfaceBinding.disposeDeferred();
    _featuredLinkDebounce?.cancel();
    // 移除草稿监听器
    _titleController.removeListener(_onTitleInputChanged);
    _contentController.removeListener(_onContentControllerChanged);

    // 关闭时处理草稿：已提交或已舍弃则跳过；存在待恢复提示条时仅当用户已写入
    // 新内容才覆盖保存，切勿因空白直接删除原有的云端草稿。
    if (currentContentSafe && !_submitted && !_discarded && !_isLoadingDraft) {
      final hasUserInput = _hasMeaningfulUserInput();
      if (_pendingRestoreDraft != null) {
        if (hasUserInput) {
          _draftController.saveNow(_currentDraftData());
        }
      } else if (hasUserInput) {
        _draftController.saveNow(_currentDraftData());
      } else {
        // 内容为空或仅剩未修改的自动模板，删除草稿
        _draftController.deleteDraft();
      }
    }
    _draftController.dispose();

    _contentController.removeListener(_updateContentLength);
    _titleController.dispose();
    _richTitleFocusNode.dispose();
    _sourceTitleFocusNode.dispose();
    _contentController.dispose();
    _richFocusNode.dispose();
    _sourceFocusNode.dispose();
    super.dispose();
  }

  void _updateContentLength() {
    setState(() => _contentLength = _contentController.text.length);
  }

  /// 是否允许当前 composer 使用话题精选链接。
  ///
  /// 对齐官方 `Composer#canEditTopicFeaturedLink`
  /// (frontend/discourse/app/models/composer.js)：
  /// 1. 信任级别 0 的用户不允许（防垃圾链接）；
  /// 2. 站点开关 `topic_featured_link_enabled` 必须为真；
  /// 3. 当前分类需在 `topic_featured_link_allowed_category_ids` 白名单内。
  ///
  /// 预加载 blob 未就绪时 `siteSettingsSync` 为 null，取正向判定按「未开启」
  /// 处理，避免凭空发起 inline-onebox 请求并改写用户标题。
  bool get _featuredLinkEnabled {
    final preloaded = PreloadedDataService();
    if (preloaded.siteSettingsSync?['topic_featured_link_enabled'] != true) {
      return false;
    }

    // TL0 不允许精选链接（官方第一道门）
    final trustLevel = preloaded.currentUserSync?['trust_level'];
    if (trustLevel is int && trustLevel == 0) return false;

    final allowed = preloaded.topicFeaturedLinkAllowedCategoryIdsSync;
    final categoryId = _selectedCategory?.id;

    // 尚未选分类：对齐官方的特例分支——白名单已下发，且（未分类在白名单里
    // 或站点压根不允许未分类话题）时放行。linux.do 属于后者：
    // allow_uncategorized_topics=false，所以刚打开发帖页、还没选分类时
    // 也应当能粘链接——反正发布前必定会选一个合法分类。
    if (categoryId == null) {
      if (allowed == null || allowed.isEmpty) return true;
      final uncategorizedId = preloaded.uncategorizedCategoryIdSync;
      final allowUncategorized =
          preloaded.siteSettingsSync?['allow_uncategorized_topics'] == true;
      return (uncategorizedId != null && allowed.contains(uncategorizedId)) ||
          !allowUncategorized;
    }

    // 白名单未下发或为空 = 不限制（对齐官方
    // `categoryIds === undefined || !categoryIds.length`）
    if (allowed == null || allowed.isEmpty) return true;
    return allowed.contains(categoryId);
  }

  /// 正文是否仍为「默认态」（空或等于分类模板）。
  ///
  /// 官方 `bodyIsDefault()`：只有正文还没被用户动过时才自动把标题 URL 搬进
  /// 正文，否则会在用户已经写了内容的帖子末尾突兀地多出一行链接。
  bool _bodyIsDefault() {
    if (_hasPendingUploads) return false;
    final reply = _contentController.text;
    if (reply.isEmpty) return true;
    final template = _templateContent;
    if (template != null && reply.trim() == template.trim()) return true;
    return false;
  }

  /// 标题 URL 是否指向本站。
  ///
  /// 官方只把**外部**链接做成精选链接（`only feature links to external
  /// sites`），指向本站的 URL 直接不处理。
  bool _isSameSiteUrl(TitleUrlInfo candidate) {
    final siteHost = Uri.tryParse(AppConstants.baseUrl)?.host;
    if (siteHost == null || siteHost.isEmpty) return false;
    return candidate.uri.host.toLowerCase() == siteHost.toLowerCase();
  }

  /// 标题输入的单一监听入口（草稿 / 计数器 / featured link 三合一）。
  void _onTitleInputChanged() {
    _onDraftContentChanged();
    _updateTitleLength();
    if (!_restoringDraft) _onTitleChanged();
  }

  /// 对齐 Discourse composer：标题只包含一个 URL 时，异步取 onebox 标题，
  /// 并记下原 URL 作为 `featured_link`。
  ///
  /// 注意这里**只**改标题、不碰正文：正文追加统一放到提交前（见
  /// [_applyFeaturedLinkToContent]），否则与富文本编辑器的 flush 抢写。
  void _onTitleChanged() {
    // 自增必须晚于「自改标题」的早退判断：_replaceTitleWithOneboxTitle 写回
    // controller 会重入本方法，若在早退前推进 generation，就会把刚发出的那次
    // 解析判成过期，_isCurrentTitleUrl 随之永远为 false。
    if (_updatingFeaturedLinkTitle) return;

    _featuredLinkDebounce?.cancel();
    final generation = ++_titleChangeGeneration;

    // 对齐官方 `autoPosted`：标题被清空才重置自动处理资格，否则整个
    // composer 生命周期内只自动搬运一次，不会反复往正文里塞链接。
    if (_titleController.text.trim().isEmpty) {
      _featuredLinkAutoPosted = false;
    }
    if (_featuredLinkAutoPosted) return;

    final candidate = DiscourseUrlParser.parseTitleUrl(_titleController.text);
    // 对齐官方：只给外部链接做精选，且正文仍为默认态时才接管。
    if (!_featuredLinkEnabled ||
        candidate == null ||
        _isSameSiteUrl(candidate) ||
        !_bodyIsDefault()) {
      if (_isResolvingFeaturedLink || _featuredLink != null) {
        setState(() {
          _isResolvingFeaturedLink = false;
          _featuredLink = null;
        });
      }
      return;
    }

    // 同一个 URL 已经解析过时，不重复请求。
    if (_featuredLink == candidate.absoluteUrl) {
      if (_isResolvingFeaturedLink) {
        setState(() => _isResolvingFeaturedLink = false);
      }
      return;
    }

    setState(() {
      _isResolvingFeaturedLink = true;
      _featuredLink = null;
    });
    _featuredLinkDebounce = Timer(const Duration(milliseconds: 500), () {
      unawaited(_resolveFeaturedLink(candidate, generation));
    });
  }

  Future<void> _resolveFeaturedLink(
    TitleUrlInfo candidate,
    int generation,
  ) async {
    if (!_isCurrentTitleUrl(candidate, generation)) {
      if (mounted &&
          generation == _titleChangeGeneration &&
          _isResolvingFeaturedLink) {
        setState(() => _isResolvingFeaturedLink = false);
      }
      return;
    }

    String? resolvedTitle;
    try {
      final boxes = await ref
          .read(discourseServiceProvider)
          .fetchInlineOneboxes([
            candidate.absoluteUrl,
          ], categoryId: _selectedCategory?.id)
          .timeout(const Duration(seconds: 5));
      resolvedTitle = boxes[candidate.absoluteUrl]?.title.trim();
    } catch (_) {
      // fetchInlineOneboxes 已将 onebox 失败降级为空结果；这里保留 URL。
    }

    if (!mounted || !_isCurrentTitleUrl(candidate, generation)) return;

    setState(() {
      _featuredLink = candidate.absoluteUrl;
      _isResolvingFeaturedLink = false;
      _featuredLinkAutoPosted = true;
    });

    // 对齐官方：解析成功当场就把链接写进正文，用户能立即看到。
    await _applyFeaturedLinkToContent(candidate.absoluteUrl);
    if (!mounted || _closePending || _allowClose) return;

    if (resolvedTitle != null && resolvedTitle.isNotEmpty) {
      _replaceTitleWithOneboxTitle(resolvedTitle);
    }
  }

  bool _isCurrentTitleUrl(TitleUrlInfo candidate, int generation) {
    return mounted &&
        generation == _titleChangeGeneration &&
        _featuredLinkEnabled &&
        // 官方同样在真正发请求前再查一次 bodyIsDefault：debounce 窗口内
        // 用户可能已经开始写正文了。
        _bodyIsDefault() &&
        _titleController.text.trim() == candidate.url;
  }

  /// 提交时提前结束未完成的解析，把标题里的 URL 直接定为 featured link。
  ///
  /// onebox 只负责「把标题换成网页标题」这个锦上添花的步骤；用户主动点发布
  /// 就说明他接受当前标题，没必要拿一个网络请求把提交按钮卡住。
  void _settlePendingFeaturedLink() {
    _featuredLinkDebounce?.cancel();
    if (!_featuredLinkEnabled) return;

    final candidate = DiscourseUrlParser.parseTitleUrl(_titleController.text);
    if (candidate == null || _isSameSiteUrl(candidate) || !_bodyIsDefault()) {
      return;
    }
    // 推进 generation 使飞在路上的解析回调失效，避免它在提交途中改标题。
    _titleChangeGeneration++;
    _isResolvingFeaturedLink = false;
    _featuredLink = candidate.absoluteUrl;
  }

  /// 把 featured link 落进正文（对齐官方 `appendText(url, null, {block: true})`）。
  ///
  /// 富文本模式下必须走编辑器的插入 API：它持有独立的 EditorState，
  /// 且镜像是单向的（doc → controller），直接写 controller 不会显示，
  /// 还会被下一次序列化覆盖掉。
  Future<void> _applyFeaturedLinkToContent(String url) async {
    if (url.isEmpty) return;
    if (_contentController.text.contains(url)) return;

    final richEditor = _richKey.currentState;
    if (richEditor != null) {
      // 富文本：经 EditorState 插入，内部会自行镜像回 controller
      await richEditor.insertMarkdownSnippet(url);
      return;
    }

    // 纯文本：直接拼接。用 value 整体赋值并给出合法选区——text setter 会把
    // selection 置为 -1，平台以「无光标态」初始化输入连接后，IME 退格
    // 对既有文本失效。
    final trimmed = _contentController.text.trimRight();
    final next = trimmed.isEmpty ? url : '$trimmed\n\n$url';
    _contentController.value = TextEditingValue(
      text: next,
      selection: TextSelection.collapsed(offset: next.length),
    );
  }

  void _replaceTitleWithOneboxTitle(String title) {
    final resolvedTitle = title.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (resolvedTitle.isEmpty ||
        resolvedTitle == _titleController.text.trim()) {
      return;
    }

    _updatingFeaturedLinkTitle = true;
    try {
      _titleController.value = _titleController.value.copyWith(
        text: resolvedTitle,
        selection: TextSelection.collapsed(offset: resolvedTitle.length),
        composing: TextRange.empty,
      );
    } finally {
      _updatingFeaturedLinkTitle = false;
    }
  }

  /// 标题长度变化时重建（驱动标题计数器）
  int _titleLength = 0;
  void _updateTitleLength() {
    final length = _titleController.text.trim().length;
    if (length == _titleLength) return;
    setState(() => _titleLength = length);
  }

  /// 首帖最小字数（含 warden 等插件按分类的改写）；null 表示尚未解析出
  int? _minContentLength;

  /// 解析当前分类下的首帖最小字数
  ///
  /// 分类可随时切换（如从「云端资产」切到「搞七捻三」），每次切换都要重算，
  /// 计数器分母与提交校验共用该结果。
  Future<void> _refreshMinContentLength() async {
    final category = _selectedCategory;
    final min = await ComposerMinLengthResolver.resolve(
      category: category,
      isFirstPost: true,
      isPrivateMessage: false,
    );
    if (!mounted) return;
    setState(() => _minContentLength = min);
  }

  void _onCategorySelected(Category category) {
    _categoryManuallySelected = true;
    _draftCategoryId = null;
    _filterCategorySubscription?.close();
    _filterCategorySubscription = null;
    setState(() {
      _selectedCategory = category;
      // 分类联动问答默认值:强制分类锁定开;默认分类预勾选;
      // 切到普通分类保留用户当前选择
      if (category.onlyPostVotingInThisCategory ||
          category.createAsPostVotingDefault) {
        _createAsPostVoting = true;
      }
    });
    // 分类决定 warden 最小字数，切换后立即重算
    _refreshMinContentLength();
    _applyCategoryTemplate(category, isAuto: false);
    // 触发草稿保存
    _onDraftContentChanged();
  }

  /// 仅在正文为空或仍等于旧分类模板时更新模板，富文本下原地替换避免打断标题焦点。
  void _applyCategoryTemplate(Category category, {required bool isAuto}) {
    if (_hasPendingUploads) return;
    if (isAuto && _hasRestoredDraft) return;
    _syncRichToControllerSilently();
    if (!_bodyIsDefault()) return;

    final nextTemplate =
        (category.topicTemplate != null && category.topicTemplate!.isNotEmpty)
        ? category.topicTemplate!
        : '';
    _templateContent = nextTemplate.isEmpty ? null : nextTemplate;

    if (_contentController.text.trim() == nextTemplate.trim()) return;

    final rich = _richKey.currentState;
    if (rich != null) {
      if (isAuto) _pendingAutoTemplateText = nextTemplate;
      unawaited(
        rich.replaceDocumentFromRaw(nextTemplate).then((applied) {
          if (!applied && _pendingAutoTemplateText == nextTemplate) {
            _pendingAutoTemplateText = null;
          }
        }),
      );
      return;
    }

    if (isAuto) _pendingAutoTemplateText = nextTemplate;
    _contentController.value = TextEditingValue(
      text: nextTemplate,
      selection: TextSelection.collapsed(offset: nextTemplate.length),
    );
  }

  /// 标签变化时触发草稿保存
  void _onTagsChanged(List<String> newTags) {
    setState(() => _selectedTags = newTags);
    _onDraftContentChanged();
  }

  /// 当前视图档位（富文本/源码/预览）。
  ///
  /// 预览独立覆盖，富/源由 _richFallback 与偏好共同决定。
  ComposerViewMode get _viewMode {
    if (_showPreview) return ComposerViewMode.preview;
    final rich = ref.read(preferencesProvider).useRichComposer;
    return (rich && !_richFallback)
        ? ComposerViewMode.rich
        : ComposerViewMode.source;
  }

  /// 可选档位：富文本开关未开时不给「富文本」这一档。
  void _setViewMode(ComposerViewMode next) {
    if (next == _viewMode) return;
    if (next == ComposerViewMode.preview) {
      _togglePreview();
      return;
    }
    final currentEditorMode =
        (ref.read(preferencesProvider).useRichComposer && !_richFallback)
        ? ComposerViewMode.rich
        : ComposerViewMode.source;
    final switchingEditor = next != currentEditorMode;
    if (switchingEditor && _hasPendingUploads) {
      ToastService.showInfo(context.l10n.editorUploads_pendingSwitchMode);
      return;
    }
    final hadFocus = _richFocusNode.hasFocus || _sourceFocusNode.hasFocus;
    final hadTitleFocus =
        _richTitleFocusNode.hasFocus || _sourceTitleFocusNode.hasFocus;
    if (!_flushRichContent()) return;
    _editorKey.currentState?.closeEmojiPanel();
    _richKey.currentState?.closeEmojiPanel();
    final waitingRich = switchingEditor && next == ComposerViewMode.rich;
    if (switchingEditor) {
      _pendingSwitchScrollFraction = currentEditorMode == ComposerViewMode.rich
          ? _richKey.currentState?.scrollFraction
          : _editorKey.currentState?.scrollFraction;
      final currentKeyboard = MediaQuery.viewInsetsOf(context).bottom;
      final keepKeyboardAlive =
          !PlatformUtils.isDesktop &&
          (hadFocus || hadTitleFocus) &&
          currentKeyboard > 0;
      _pendingSwitchHeldKeyboardHeight = keepKeyboardAlive
          ? currentKeyboard
          : null;
      _pendingFocusAfterSwitch = hadFocus;
      _pendingTitleFocusAfterSwitch = hadTitleFocus;
      if (!_showPreview) {
        _pendingSwitchToken = _switchTransition.captureBeforeSwitch(
          waitForReady: waitingRich,
          keepKeyboardAlive: keepKeyboardAlive,
        );
      } else {
        _pendingSwitchToken = null;
        _switchTransition.cancelPending();
      }
    }
    setState(() {
      _showPreview = false;
      _pendingRichSwitch = next == ComposerViewMode.rich;
      _richFallback = next == ComposerViewMode.source;
    });
    if ((hadFocus || hadTitleFocus) && !waitingRich) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final restoreBody = _pendingFocusAfterSwitch;
        final restoreTitle = _pendingTitleFocusAfterSwitch;
        _pendingFocusAfterSwitch = false;
        _pendingTitleFocusAfterSwitch = false;
        if (restoreTitle && !_sourceTitleFocusNode.hasFocus) {
          _sourceTitleFocusNode.requestFocus();
        } else if (restoreBody && !_sourceFocusNode.hasFocus) {
          _sourceFocusNode.requestFocus();
        }
      });
    }
  }

  void _handleRichEditorReady() {
    final token = _pendingSwitchToken;
    _pendingSwitchToken = null;
    _switchTransition.markReady(token);
    final restoreBody = _pendingFocusAfterSwitch;
    final restoreTitle = _pendingTitleFocusAfterSwitch;
    _pendingFocusAfterSwitch = false;
    _pendingTitleFocusAfterSwitch = false;
    if (!mounted) return;
    if (restoreTitle && !_richTitleFocusNode.hasFocus) {
      _richTitleFocusNode.requestFocus();
    } else if (restoreBody && !_richFocusNode.hasFocus) {
      _richFocusNode.requestFocus();
    }
  }

  bool _previewHadFocus = false;

  void _togglePreview() {
    final leaving = _showPreview;
    if (!leaving) {
      _switchTransition.cancelPending();
      _pendingSwitchToken = null;
      _previewHadFocus = _contentFocusNode.hasFocus;
      if (!_flushRichContent()) return;
      _editorKey.currentState?.closeEmojiPanel();
      _richKey.currentState?.closeEmojiPanel();
      FocusScope.of(context).unfocus();
    }
    setState(() => _showPreview = !leaving);
    if (leaving && _previewHadFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _editorKey.currentState?.resumeEditing();
        _richKey.currentState?.resumeEditing();
      });
    }
  }

  void _showQuickPanel() {
    if (_showPreview) _togglePreview();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _editorKey.currentState?.showQuickPanel();
      _richKey.currentState?.showQuickPanel();
    });
  }

  List<Object?> _submissionValues() => [
    _contentController.text,
    _titleController.text,
    _selectedCategory?.id,
    ..._selectedTags,
    _featuredLink,
    _createAsPostVoting,
  ];

  bool _submissionPending = false;

  Future<void> _submit() async {
    if (_submissionPending || _isSubmitting || _closePending || _allowClose) {
      return;
    }
    _submissionPending = true;
    try {
      await _submitChecked();
    } finally {
      _submissionPending = false;
    }
  }

  Future<void> _submitChecked() async {
    if (_hasPendingUploads) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(UploadTaskLabels.of(context).pendingSubmit)),
      );
      return;
    }

    // 富文本模式:先强制序列化镜像。
    // 必须排在下面两步**之前**：它俩都要读 _contentController 判断正文是否
    // 仍为默认态，而富文本的内容在 flush 前还在 EditorState 里。
    if (!_flushRichContent()) return;
    // 标题是纯 URL 但 onebox 还在飞（或还在 debounce 窗口内）时，不阻断提交：
    // featured link 本身不依赖 onebox 结果，直接用当前标题里的 URL 定案。
    _settlePendingFeaturedLink();
    // 已解析成功的情况下链接早已写进正文，这里只是兜底：接住「没等
    // onebox 回来就点了发布」这条路径（内部已去重，不会重复追加）。
    final pendingLink = _featuredLink;
    if (pendingLink != null) {
      await _applyFeaturedLinkToContent(pendingLink);
      if (!mounted || _closePending || _allowClose) return;
      // 富文本插入后需要重新序列化，否则 controller 拿不到刚插的链接。
      if (!_flushRichContent()) return;
    }
    final approved = ComposerSubmissionSnapshot(_submissionValues());
    if (_formKey.currentState?.validate() != true) {
      // 预览模式下验证错误不可见，切回编辑模式并提示
      if (_showPreview) {
        _togglePreview();
        ToastService.showInfo(S.current.common_checkInput);
      }
      // 标题在滚动流里可能已滚出屏,拉回顶部让校验错误可见
      _richKey.currentState?.scrollToTop();
      _editorKey.currentState?.scrollToTop();
      return;
    }

    // 手动验证内容
    // 与计数器共用同一份解析结果（含 warden 按分类改写）
    final minContentLength =
        _minContentLength ??
        await ComposerMinLengthResolver.resolve(
          category: _selectedCategory,
          isFirstPost: true,
          isPrivateMessage: false,
        );
    if (!mounted || _closePending || _allowClose) return;
    final contentText = _contentController.text.trim();
    if (contentText.isEmpty) {
      if (_showPreview) _togglePreview();
      ToastService.showInfo(S.current.createTopic_enterContent);
      return;
    }
    if (contentText.length < minContentLength) {
      if (_showPreview) _togglePreview();
      ToastService.showInfo(
        S.current.createTopic_minContentLength(minContentLength),
      );
      return;
    }

    if (_selectedCategory == null) {
      if (_showPreview) _togglePreview();
      ToastService.showInfo(S.current.createTopic_selectCategory);
      return;
    }

    if (_selectedCategory!.minimumRequiredTags > 0 &&
        _selectedTags.length < _selectedCategory!.minimumRequiredTags) {
      if (_showPreview) _togglePreview();
      ToastService.showInfo(
        S.current.createTopic_minTags(_selectedCategory!.minimumRequiredTags),
      );
      return;
    }

    if (_templateContent != null &&
        _contentController.text.trim() == _templateContent!.trim()) {
      // 上方最小字数解析可能 await 过，用 context 前先确认页面还在
      if (!mounted) return;
      final confirm = await showAppDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(context.l10n.common_hint),
          content: Text(context.l10n.createTopic_templateNotModified),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(context.l10n.createTopic_continueEditing),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(context.l10n.createTopic_confirmPublish),
            ),
          ],
        ),
      );
      if (!mounted || confirm != true) return;
    }

    if (!mounted || _closePending || _allowClose) return;
    if (_draftController.hasConflict &&
        !await confirmComposerDraftOverwrite(
          context,
          onReload: _reloadRemoteDraft,
        )) {
      return;
    }
    if (!mounted || _closePending || _allowClose) return;
    if (!approved.verify(
      synchronize: _flushRichContent,
      read: _submissionValues,
    )) {
      return;
    }
    setState(() => _isSubmitting = true);
    _draftController.disable();

    try {
      final service = ref.read(discourseServiceProvider);
      final topicId = await service.createTopic(
        title: _titleController.text.trim(),
        raw: _contentController.text,
        categoryId: _selectedCategory!.id,
        tags: _selectedTags.isNotEmpty ? _selectedTags : null,
        featuredLink: _featuredLink,
        createAsPostVoting: _createAsPostVoting,
        draftKey: _draftController.draftKey,
        onDraftSequence: _draftController.syncSequence,
      );

      // 发送成功后删除草稿
      _pendingRestoreDraft = null;
      await _draftController.deleteDraft();
      _submitted = true;

      if (!mounted || _allowClose) return;
      Navigator.of(context).pop(topicId);
    } on PostEnqueuedException {
      // 审核场景：删除草稿，提示用户（带「查看」入口），关闭编辑器
      _pendingRestoreDraft = null;
      await _draftController.deleteDraft();
      _submitted = true;
      if (!mounted || _allowClose) return;
      ToastService.show(
        S.current.createTopic_pendingReview,
        type: ToastType.info,
        actionLabel: S.current.review_viewAction,
        onAction: () {
          navigatorKey.currentState?.push(
            InteractionPageRoute(builder: (_) => const PendingPostsPage()),
          );
        },
      );
      Navigator.of(context).pop();
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理
      _draftController.enable();
    } catch (e, s) {
      _draftController.enable();
      AppErrorHandler.handleUnexpected(e, s);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  /// 提取草稿单行预览：优先显示标题，无标题时取正文首句。
  String _draftPreviewText(Draft draft) {
    final title = draft.data.title?.trim() ?? '';
    if (title.isNotEmpty) return title;
    final reply = draft.data.reply ?? '';
    return reply.replaceAll(RegExp(r'\s+'), ' ').trim();
  }

  /// 独立悬浮在移动端底部工具岛上方的草稿恢复卡：与工具岛同宽（8dp 边距）并隔开 8dp，
  /// 采用与顶栏胶囊同源的无描边实色表面，按钮按标准 36dp 触控尺寸排布。
  Widget _buildIslandDraftBanner(ThemeData theme, Draft draft) {
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final shadows = context.themeStyle.shadows;
    final preview = _draftPreviewText(draft);
    final cardShape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(18),
      side: shadows
          ? BorderSide.none
          : BorderSide(
              color: colorScheme.outlineVariant.withValues(alpha: 0.45),
              width: 0.6,
            ),
    );
    final buttonShape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(9999),
    );

    return Material(
      key: const ValueKey('create-topic-draft-banner'),
      color: colorScheme.surfaceContainerHigh,
      shape: cardShape,
      elevation: shadows ? 2 : 0,
      shadowColor: Colors.black.withValues(alpha: isDark ? 0.3 : 0.12),
      clipBehavior: Clip.antiAlias,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          minHeight: ComposerWorkbench.bannerRowHeight,
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 10, 10),
          child: Row(
            children: [
              DecoratedBox(
                decoration: ShapeDecoration(
                  color: colorScheme.secondaryContainer.withValues(
                    alpha: isDark ? 0.55 : 0.85,
                  ),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(10),
                  ),
                ),
                child: SizedBox.square(
                  dimension: 34,
                  child: Icon(
                    Symbols.history_rounded,
                    size: 18,
                    color: context.emphasis.accent,
                  ),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: preview.isNotEmpty
                    ? Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            context.l10n.createTopic_draftBannerTitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                              height: 1.2,
                            ),
                          ),
                          const SizedBox(height: 1),
                          Text(
                            preview,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurface,
                              fontWeight: FontWeight.w600,
                              height: 1.25,
                            ),
                          ),
                        ],
                      )
                    : Text(
                        context.l10n.createTopic_draftBannerTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: colorScheme.onSurface,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
              ),
              const SizedBox(width: 8),
              TextButton(
                key: const ValueKey('create-topic-draft-discard'),
                style: TextButton.styleFrom(
                  foregroundColor: colorScheme.onSurfaceVariant,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 0,
                  ),
                  shape: buttonShape,
                  textStyle: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w500,
                    fontSize: 13.5,
                  ),
                ),
                onPressed: _discardPendingDraft,
                child: Text(context.l10n.common_discard),
              ),
              const SizedBox(width: 4),
              FilledButton.tonal(
                style: FilledButton.styleFrom(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  minimumSize: const Size(0, 36),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 0,
                  ),
                  shape: buttonShape,
                  textStyle: theme.textTheme.labelLarge?.copyWith(
                    fontWeight: FontWeight.w600,
                    fontSize: 13.5,
                  ),
                ),
                onPressed: _acceptPendingDraft,
                child: Text(context.l10n.common_restore),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// 桌面端底部轻悬浮草稿胶囊（桌面无移动端底部大工具岛，沿用顶栏同款无描边胶囊）。
  Widget _buildDesktopDraftPill(ThemeData theme, Draft draft) {
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final shadows = context.themeStyle.shadows;
    final preview = _draftPreviewText(draft);
    final label = preview.isNotEmpty
        ? preview
        : context.l10n.createTopic_draftBannerTitle;
    final pillShape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(9999),
      side: shadows
          ? BorderSide.none
          : BorderSide(color: colorScheme.outlineVariant, width: 0.5),
    );
    final buttonShape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(9999),
    );

    return TextFieldTapRegion(
      child: Material(
        key: const ValueKey('create-topic-draft-banner'),
        color: colorScheme.surfaceContainerHigh,
        shape: pillShape,
        elevation: shadows ? 2 : 0,
        shadowColor: Colors.black.withValues(alpha: isDark ? 0.32 : 0.14),
        clipBehavior: Clip.antiAlias,
        child: SizedBox(
          height: 36,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 4, 0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  Symbols.history_rounded,
                  size: 16,
                  color: context.emphasis.accent,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurface,
                      fontWeight: FontWeight.w500,
                      fontSize: 13,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton.tonal(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    minimumSize: const Size(0, 26),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 0,
                    ),
                    shape: buttonShape,
                    textStyle: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      fontSize: 12,
                    ),
                  ),
                  onPressed: _acceptPendingDraft,
                  child: Text(context.l10n.common_restore),
                ),
                const SizedBox(width: 2),
                IconButton(
                  key: const ValueKey('create-topic-draft-discard'),
                  tooltip: context.l10n.common_discard,
                  onPressed: _discardPendingDraft,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints.tightFor(
                    width: 28,
                    height: 28,
                  ),
                  style: IconButton.styleFrom(
                    foregroundColor: colorScheme.onSurfaceVariant,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: buttonShape,
                  ),
                  icon: const Icon(Symbols.close_rounded, size: 15),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// 滚动头部:顶部透明 AppBar 避让 + 标题输入。写作流只留标题+正文
  /// 分类/标签在顶栏或底部浮岛常驻；标题与正文同滚,
  /// 写正文时自然滚出屏,想改标题滚回顶部即可。
  Widget _buildComposerHeader(
    ThemeData theme,
    int minTitleLength, {
    required FocusNode titleFocusNode,
  }) {
    // extendBodyBehindAppBar 后滚动内容从屏顶开始,首屏让出顶栏;渐隐
    // 遮罩只在内容滚到栏下时出现,不用再让出尾巴
    final topInset = _topChromeInset;
    return ComposerReadingPadding(
      vertical: EdgeInsets.only(top: topInset + ComposerChromeScope.contentGap),
      // 标题字数提示悬浮在输入框右下角(与正文同一套做法):
      // 不占布局空间，字数达标后自动隐藏
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Stack(
            children: [
              TextFormField(
                controller: _titleController,
                focusNode: titleFocusNode,
                autofocus: _pendingTitleFocusAfterSwitch,
                decoration: InputDecoration(
                  hintMaxLines: 1,
                  // 对齐官方 `titlePlaceholder`：允许精选链接时提示可以粘链接
                  hintText: _featuredLinkEnabled
                      ? context.l10n.createTopic_titleOrLinkHint
                      : context.l10n.createTopic_titleHint,
                  hintStyle: TextStyle(
                    color: theme.colorScheme.onSurfaceVariant.withValues(
                      alpha: 0.5,
                    ),
                    fontWeight: FontWeight.normal,
                  ),
                  contentPadding: EdgeInsets.zero,
                  isDense: true,
                ).withoutBorder(),
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0,
                ),
                maxLines: null,
                // 对齐官方 `titleMaxLength`：允许精选链接时不设 maxLength，否则会
                // 把粘贴进来的长链接截断（超长交由校验提示，不靠硬截）。
                maxLength: _featuredLinkEnabled
                    ? null
                    : PreloadedDataService().maxTopicTitleLengthSync,
                // 计数改用悬浮层(见下方 Stack),这里不占位
                buildCounter: (
                  context, {
                  required currentLength,
                  required isFocused,
                  maxLength,
                }) => null,
                validator: (value) {
                  if (value == null || value.trim().isEmpty) {
                    return context.l10n.createTopic_enterTitle;
                  }
                  if (value.trim().length < minTitleLength) {
                    return context.l10n.createTopic_minTitleLength(
                      minTitleLength,
                    );
                  }
                  // 允许精选链接时不靠 maxLength 硬截，改由校验抦（对齐官方
                  // `composer.error.title_too_long`）。
                  final maxTitleLength =
                      PreloadedDataService().maxTopicTitleLengthSync;
                  if (value.trim().length > maxTitleLength) {
                    return context.l10n.createTopic_maxTitleLength(
                      maxTitleLength,
                    );
                  }
                  return null;
                },
                onTap: () {
                  _editorKey.currentState?.closeEmojiPanel();
                  _richKey.currentState?.closeEmojiPanel();
                },
              ),
              // 空白时也显示字数要求，达到门槛后由提示组件自动隐藏。
              Positioned(
                right: 0,
                bottom: 0,
                child: CharacterCountsOverlay(
                  length: _titleLength,
                  minimumLength: minTitleLength,
                  // 标题不带社区警告文案（对齐主题组件 showWarning=false）
                  showWarning: false,
                ),
              ),
              // 正在解析标题里的链接。官方是把整个 composer 置 loading 态，这里
              // 不阻断输入，只在标题右上角提示「在拿网页标题」。
              // 用 LoadingSpinner：它内部跟随 M3eFlags，M3E 开启走 Expressive
              // 形变环，关闭自动回退经典转圈（线宽按 size 等比缩放）。
              if (_isResolvingFeaturedLink)
                const Positioned(
                  right: 0,
                  top: 0,
                  child: LoadingSpinner(size: 16),
                ),
            ],
          ),
          const SizedBox(height: 16),
        ],
      ),
    );
  }

  /// 正文区右下角字数提示（移动端草稿条融进底部工具岛，此处保持纯粹；桌面端同时承载轻胶囊）。
  Widget _buildBodyOverlay(ThemeData theme, {required bool desktop}) {
    final charCount = CharacterCountsOverlay(
      length: _contentLength,
      minimumLength: _minContentLength,
    );
    if (!desktop) return charCount;

    final pendingDraft = _pendingRestoreDraft;
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Flexible(
          child: AnimatedSwitcher(
            duration: const Duration(milliseconds: 200),
            reverseDuration: const Duration(milliseconds: 140),
            switchInCurve: Curves.easeOutCubic,
            switchOutCurve: Curves.easeInCubic,
            transitionBuilder: (child, animation) => FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 0.2),
                  end: Offset.zero,
                ).animate(animation),
                child: child,
              ),
            ),
            child: pendingDraft == null
                ? const SizedBox.shrink()
                : Padding(
                    key: const ValueKey('create-topic-draft-banner-slot'),
                    padding: const EdgeInsets.only(right: 12),
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 340),
                      child: _buildDesktopDraftPill(theme, pendingDraft),
                    ),
                  ),
          ),
        ),
        charCount,
      ],
    );
  }

  /// 底部属性条:分类/标签/字数(编辑区与工具栏之间,常驻可改)
  Widget _buildMetaBar(
    List<Category> categories,
    bool canTagTopics,
    AsyncValue<List<String>> tagsAsync, {
    bool floating = false,
  }) {
    // 站点是否装 post-voting 插件:从分类 JSON 是否下发插件字段派生
    final locked = _selectedCategory?.onlyPostVotingInThisCategory ?? false;
    return ComposerMetaBar(
      category: _selectedCategory,
      categories: categories,
      onCategorySelected: _onCategorySelected,
      showTags: canTagTopics,
      selectedTags: _selectedTags,
      allTags: tagsAsync.value ?? const [],
      onTagsChanged: _onTagsChanged,
      showPostVotingToggle: false,
      postVotingEnabled: _createAsPostVoting || locked,
      postVotingLocked: locked,
      onPostVotingChanged: (v) => setState(() => _createAsPostVoting = v),
      floating: floating,
    );
  }

  Widget _buildPageTitle(bool supportsQuestions) =>
      ComposerBarTitle(child: _buildPageTitleLabel(supportsQuestions));

  Widget _buildPageTitleLabel(bool supportsQuestions) {
    if (!supportsQuestions) {
      return Text(
        context.l10n.createTopic_title,
        overflow: TextOverflow.ellipsis,
      );
    }
    return ComposerTopicKindPicker(
      question:
          _createAsPostVoting ||
          (_selectedCategory?.onlyPostVotingInThisCategory ?? false),
      enabled: !_isSubmitting,
      locked: _selectedCategory?.onlyPostVotingInThisCategory ?? false,
      onChanged: (value) {
        setState(() => _createAsPostVoting = value);
        _onDraftContentChanged();
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    _richModeEnabled = ref.watch(preferencesProvider).useRichComposer;
    final categoriesAsync = ref.watch(categoriesProvider);
    final tagsAsync = ref.watch(tagsProvider);
    final canTagTopics = ref.watch(canTagTopicsProvider).value ?? false;
    final theme = Theme.of(context);

    // 获取站点配置的最小长度
    final minTitleLength = ref.watch(minTopicTitleLengthProvider).value ?? 15;

    final desktop = PlatformUtils.isDesktop;
    // 顶栏与正文的布局网格
    final grid = ComposerPageGrid.of(context);
    final inlineProperties = desktop && grid.expanded;
    final supportsQuestions =
        categoriesAsync.value?.any((c) => c.hasPostVotingFields) ?? false;
    Widget metadata() => TextFieldTapRegion(
      child: _buildMetaBar(
        categoriesAsync.value ?? const [],
        canTagTopics,
        tagsAsync,
        floating: true,
      ),
    );

    final richActive = _richModeEnabled && !_richFallback && !_showPreview;
    final page = PopScope(
      // 非活跃富文本模式下退出由 dispose 直接保存/清理草稿，无需拦截确认，
      // 放行 canPop 以支持 Android 预测式返回。
      canPop: (_allowClose || !richActive) && !_showEmojiPanel,
      onPopInvokedWithResult: (bool didPop, dynamic result) async {
        if (didPop) return;
        if (!_showEmojiPanel) {
          _closeWithCurrentContent(result);
          return;
        }
        _editorKey.currentState?.closeEmojiPanel();
        _richKey.currentState?.closeEmojiPanel();
      },
      child: Scaffold(
        resizeToAvoidBottomInset: false,
        // 顶栏渐隐:AppBar 纯透明只承载功能件,遮罩由 body Stack 顶部的
        // TopFadeScrim 提供(从上到下渐隐到全透明,无硬下边);
        // 分类/标签/字数在底部 ComposerMetaBar
        extendBodyBehindAppBar: true,
        appBar: ComposerAutoHideAppBar(
          child: AppBar(
            centerTitle: false,
            // 返回键与标题按网格定位（ComposerPageGrid）
            automaticallyImplyLeading: false,
            leading: grid.leading,
            leadingWidth: grid.leadingWidth,
            titleSpacing: grid.titleSpacing,
            title: inlineProperties
                ? Row(
                    children: [
                      _buildPageTitle(supportsQuestions),
                      const SizedBox(width: 20),
                      Flexible(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 390),
                          child: metadata(),
                        ),
                      ),
                    ],
                  )
                : _buildPageTitle(supportsQuestions),
            bottom: desktop && !inlineProperties
                ? PreferredSize(
                    preferredSize: const Size.fromHeight(56),
                    child: Padding(
                      // 与标题、正文同一条左边
                      padding: EdgeInsets.fromLTRB(
                        grid.contentStart,
                        0,
                        grid.end,
                        12,
                      ),
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: metadata(),
                      ),
                    ),
                  )
                : null,
            backgroundColor: Colors.transparent,
            surfaceTintColor: Colors.transparent,
            elevation: 0,
            scrolledUnderElevation: 0,
            // 透明背景下 Material 推导不出状态栏图标亮暗(会给成浅色
            // 图标,浅色主题下隐形),按主题显式指定
            systemOverlayStyle: ComposerAutoHideAppBar.overlayStyle(
              theme.brightness,
            ),
            actions: [
              ComposerHeaderActions(
                availableWidth:
                    MediaQuery.sizeOf(context).width -
                    MediaQuery.paddingOf(context).horizontal,
                floating: true,
                endInset: grid.end,
                submitLabel: context.l10n.common_publish,
                onSubmit: _isSubmitting ? null : _submit,
                submitting: _isSubmitting,
                previewing: _showPreview,
                onTogglePreview: !_isSubmitting ? _togglePreview : null,
                draftStatus: _draftController.statusNotifier,
                onRetryDraft: _isSubmitting ? null : _retryDraftSave,
                showDiscard: true,
                onDiscard: _isSubmitting ? null : _discardDraft,
                reviewBuilder:
                    ref.watch(preferencesProvider).aiPostReviewEnabled
                    ? (builder) => AiPostReviewButton(
                        titleBuilder: () => _titleController.text,
                        contentBuilder: () {
                          if (!_flushRichContent()) return '';
                          return _contentController.text;
                        },
                        target: AiPostReviewTarget.topic,
                        enabled: !_isSubmitting,
                        categoryNameBuilder: () => _selectedCategory?.name,
                        categoryDescriptionBuilder: () =>
                            _selectedCategory?.description,
                        tagsBuilder: () => _selectedTags,
                        builder: (_, reviewing, trigger) =>
                            builder(reviewing, trigger),
                      )
                    : null,
              ),
            ],
          ),
        ),
        body: Stack(
          children: [
            if (categoriesAsync.hasError && !categoriesAsync.hasValue)
              ErrorView(
                error: categoriesAsync.error!,
                stackTrace: categoriesAsync.stackTrace,
                onRetry: () => ref.invalidate(categoriesProvider),
              )
            else
              Builder(
                builder: (context) {
                  final categories = categoriesAsync.value ?? const <Category>[];
                  return Column(
                    children: [
                      Expanded(
                        child: ComposerPreviewPane(
                          previewing: _showPreview,
                          editor: Form(
                            key: _formKey,
                            child: ComposerSwitchFade(
                              controller: _switchTransition,
                              child:
                                  (ref
                                          .watch(preferencesProvider)
                                          .useRichComposer &&
                                      !_richFallback)
                                  ? RichComposerEditor(
                                      key: _richKey,
                                      // 手机初次进入页面时不自动跳到文末，带键盘切模式时同帧无缝接管焦点；
                                      // 若原先光标在标题框中，不得抢走标题焦点。
                                      autofocus:
                                          (desktop &&
                                              !_pendingTitleFocusAfterSwitch) ||
                                          _pendingFocusAfterSwitch,
                                      initialScrollFraction:
                                          _pendingSwitchScrollFraction,
                                      initialHeldKeyboardHeight:
                                          _pendingSwitchHeldKeyboardHeight,
                                      onReady: _handleRichEditorReady,
                                      onSwitchToSource: () => _setViewMode(
                                        ComposerViewMode.source,
                                      ),
                                      header: _buildComposerHeader(
                                        theme,
                                        minTitleLength,
                                        titleFocusNode: _richTitleFocusNode,
                                      ),
                                      metaBar: desktop
                                          ? null
                                          : _buildMetaBar(
                                              categories,
                                              canTagTopics,
                                              tagsAsync,
                                            ),
                                      toolbarBanner:
                                          !desktop &&
                                              _pendingRestoreDraft != null
                                          ? _buildIslandDraftBanner(
                                              theme,
                                              _pendingRestoreDraft!,
                                            )
                                          : null,
                                      bodyOverlay: _buildBodyOverlay(
                                        theme,
                                        desktop: desktop,
                                      ),
                                      controller: _contentController,
                                      focusNode: _richFocusNode,
                                      hintText:
                                          context.l10n.createTopic_contentHint,
                                      emojiPanelHeight: 350,
                                      onEmojiPanelChanged: (show) {
                                        setState(() => _showEmojiPanel = show);
                                      },
                                      mentionDataSource: (term) => ref
                                          .read(discourseServiceProvider)
                                          .searchUsers(
                                            term: term,
                                            categoryId: _selectedCategory?.id,
                                            includeGroups: true,
                                          ),
                                      onFallbackToPlain: () {
                                        if (!mounted) return;
                                        final token = _pendingSwitchToken;
                                        _pendingSwitchToken = null;
                                        _switchTransition.markReady(token);
                                        final restoreFocus =
                                            _pendingFocusAfterSwitch;
                                        final restoreTitle =
                                            _pendingTitleFocusAfterSwitch;
                                        _pendingFocusAfterSwitch = false;
                                        _pendingTitleFocusAfterSwitch = false;
                                        final notify = _pendingRichSwitch;
                                        _pendingRichSwitch = false;
                                        setState(() => _richFallback = true);
                                        if (restoreTitle || restoreFocus) {
                                          WidgetsBinding.instance
                                              .addPostFrameCallback((_) {
                                                if (!mounted) return;
                                                if (restoreTitle) {
                                                  _sourceTitleFocusNode
                                                      .requestFocus();
                                                } else {
                                                  _sourceFocusNode
                                                      .requestFocus();
                                                }
                                              });
                                        }
                                        if (notify) {
                                          ToastService.showInfo(
                                            S.current.composer_richSwitchFailed,
                                          );
                                        }
                                      },
                                      // 模式切换由编辑台承载。
                                      // 工具栏不再出 MD 徽标
                                    )
                                  : MarkdownEditor(
                                      key: _editorKey,
                                      autofocus:
                                          _pendingFocusAfterSwitch &&
                                          !_pendingTitleFocusAfterSwitch,
                                      initialScrollFraction:
                                          _pendingSwitchScrollFraction,
                                      initialHeldKeyboardHeight:
                                          _pendingSwitchHeldKeyboardHeight,
                                      onSwitchToRich:
                                          ref
                                              .watch(preferencesProvider)
                                              .useRichComposer
                                          ? () => _setViewMode(
                                              ComposerViewMode.rich,
                                            )
                                          : null,
                                      header: _buildComposerHeader(
                                        theme,
                                        minTitleLength,
                                        titleFocusNode: _sourceTitleFocusNode,
                                      ),
                                      metaBar: desktop
                                          ? null
                                          : _buildMetaBar(
                                              categories,
                                              canTagTopics,
                                              tagsAsync,
                                            ),
                                      toolbarBanner:
                                          !desktop &&
                                              _pendingRestoreDraft != null
                                          ? _buildIslandDraftBanner(
                                              theme,
                                              _pendingRestoreDraft!,
                                            )
                                          : null,
                                      bodyOverlay: _buildBodyOverlay(
                                        theme,
                                        desktop: desktop,
                                      ),
                                      controller: _contentController,
                                      focusNode: _sourceFocusNode,
                                      hintText:
                                          context.l10n.createTopic_contentHint,
                                      expands: true,
                                      emojiPanelHeight: 350,
                                      // 预览入口由顶部承载。
                                      showPreviewButton: false,
                                      onEmojiPanelChanged: (show) {
                                        setState(() => _showEmojiPanel = show);
                                      },
                                      // 源码 → 富文本(开关开着即可,
                                      // 门禁降级后也允许重试)
                                      mentionDataSource: (term) => ref
                                          .read(discourseServiceProvider)
                                          .searchUsers(
                                            term: term,
                                            categoryId: _selectedCategory?.id,
                                            includeGroups: true,
                                          ),
                                    ),
                            ),
                          ),
                          preview: SingleChildScrollView(
                            padding: EdgeInsets.only(
                              top:
                                  _topChromeInset +
                                  ComposerChromeScope.contentGap,
                              bottom: MediaQuery.paddingOf(context).bottom + 80,
                            ),
                            child: ComposerReadingPadding(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _titleController.text.isEmpty
                                        ? context.l10n.createTopic_noTitle
                                        : _titleController.text,
                                    style: theme.textTheme.headlineSmall
                                        ?.copyWith(
                                          fontWeight: FontWeight.w600,
                                          letterSpacing: 0,
                                        ),
                                  ),
                                  const SizedBox(height: 16),
                                  if (!desktop)
                                    Wrap(
                                      spacing: 8,
                                      runSpacing: 8,
                                      children: [
                                        if (_selectedCategory != null)
                                          CategoryTrigger(
                                            category: _selectedCategory,
                                            categories: categories,
                                            onSelected: _onCategorySelected,
                                          ),
                                        PreviewTagsList(tags: _selectedTags),
                                      ],
                                    ),
                                  const Padding(
                                    padding: EdgeInsets.symmetric(vertical: 24),
                                    child: Divider(height: 1),
                                  ),
                                  if (_contentController.text.isEmpty)
                                    Text(
                                      context.l10n.createTopic_noContent,
                                      style: TextStyle(
                                        color:
                                            theme.colorScheme.onSurfaceVariant,
                                      ),
                                    )
                                  else
                                    MarkdownBody(
                                      data: _contentController.text,
                                      // 富文本通过图片菜单修改尺寸；直接改 raw 会使语义镜像失效。
                                      onImageScaleChanged:
                                          _richModeEnabled && !_richFallback
                                          ? null
                                          : (image, scale) {
                                              final next = applyImageScaleToRaw(
                                                _contentController.text,
                                                image,
                                                scale,
                                              );
                                              if (next != null) {
                                                _contentController.text = next;
                                                setState(() {});
                                              }
                                            },
                                    ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            // 顶栏渐隐:内容从透明 AppBar 下滚过,遮罩自上而下渐隐到
            // 全透明(尾巴伸出 AppBar 下缘)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: ComposerTopFade(
                height: _topChromeInset + TopFadeScrim.tail,
                statusBarHeight: MediaQuery.viewPaddingOf(context).top,
              ),
            ),
          ],
        ),
      ),
    );

    // Cmd/Ctrl+Enter 发布(对齐 Discourse composer):包整页,焦点在
    // 标题/标签输入框时同样生效;守卫与发布按钮一致。
    return CallbackShortcuts(
      bindings: {
        for (final activator in composerQuickPanelActivators())
          activator: _showQuickPanel,
        for (final activator in composerSubmitActivators())
          activator: () {
            if (!_isSubmitting) _submit();
          },
      },
      child: ComposerChromeScope(
        controller: _chrome,
        topInset: _topChromeInset,
        child: page,
      ),
    );
  }
}
