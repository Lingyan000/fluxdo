import 'package:fluxdo/widgets/markdown_editor/composer_submission_snapshot.dart';

import '../widgets/markdown_editor/uploads/upload_task_labels.dart';
import '../widgets/markdown_editor/composer_chrome.dart';
import '../widgets/markdown_editor/composer_header_actions.dart';
import '../utils/platform_utils.dart';

import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fluxdo/widgets/common/error_view.dart';
import 'package:fluxdo/widgets/common/top_fade_scrim.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_page_chrome.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_shortcuts.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_close_confirmation.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_switch_fade.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_target.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_workbench.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_view_mode_switcher.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_composer_editor.dart';
import 'package:fluxdo/models/category.dart';
import 'package:fluxdo/models/topic.dart';

import 'package:dio/dio.dart';
import 'package:fluxdo/providers/discourse_providers.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/services/app_error_handler.dart';
import 'package:fluxdo/services/composer_min_length_resolver.dart';
import 'package:fluxdo/widgets/common/character_counts_overlay.dart';
import 'package:fluxdo/services/toast_service.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_renderer.dart';
import 'package:fluxdo/widgets/topic/topic_editor_helpers.dart';

import '../l10n/s.dart';

/// 编辑话题结果
class EditTopicResult {
  final String? title;
  final int? categoryId;
  final List<String>? tags;
  final Post? updatedFirstPost;

  const EditTopicResult({
    this.title,
    this.categoryId,
    this.tags,
    this.updatedFirstPost,
  });
}

class EditTopicPage extends ConsumerStatefulWidget {
  final TopicDetail topicDetail;

  /// 首贴，可选。如果为 null 会尝试通过 firstPostId 加载
  final Post? firstPost;

  /// 首贴 ID，用于在 firstPost 为 null 时加载首贴
  final int? firstPostId;

  const EditTopicPage({
    super.key,
    required this.topicDetail,
    this.firstPost,
    this.firstPostId,
  });

  @override
  ConsumerState<EditTopicPage> createState() => _EditTopicPageState();
}

class _EditTopicPageState extends ConsumerState<EditTopicPage> {
  final _formKey = GlobalKey<FormState>();
  final _chrome = ComposerChromeController();
  double get _topChromeInset =>
      TopFadeScrim.barHeightFor(context) +
      (PlatformUtils.isDesktop &&
              MediaQuery.sizeOf(context).width <
                  ComposerPageGrid.expandedWidth &&
              !_isPrivateMessage
          ? 56
          : 0);

  final _titleController = TextEditingController();
  final _contentController = TextEditingController();
  late final Listenable _popScopeListenable = Listenable.merge([
    _titleController,
    _contentController,
  ]);
  // 双模编辑器标题与正文均各自持有独立 FocusNode：
  // 切换瞬间新节点从 false→true 触发焦点回调打开 IME 连接，无缝顶替保活客户端。
  final _richTitleFocusNode = FocusNode(debugLabel: 'EditTopicRichTitleFocus');
  final _sourceTitleFocusNode = FocusNode(
    debugLabel: 'EditTopicSourceTitleFocus',
  );
  final _richFocusNode = FocusNode(debugLabel: 'EditTopicRichFocus');
  final _sourceFocusNode = FocusNode(debugLabel: 'EditTopicSourceFocus');
  FocusNode get _contentFocusNode =>
      (ref.read(preferencesProvider).useRichComposer && !_richFallback)
      ? _richFocusNode
      : _sourceFocusNode;
  final _editorKey = GlobalKey<MarkdownEditorState>();
  final _richKey = GlobalKey<RichComposerEditorState>();
  final _switchTransition = ComposerSwitchTransitionController();
  double? _pendingSwitchScrollFraction;
  double? _pendingSwitchHeldKeyboardHeight;
  bool _pendingFocusAfterSwitch = false;
  bool _pendingTitleFocusAfterSwitch = false;
  int? _pendingSwitchToken;

  Category? _selectedCategory;
  List<String> _selectedTags = [];
  bool _isSubmitting = false;
  bool _showPreview = false;
  bool _showEmojiPanel = false;
  bool _isLoadingContent = true;

  /// 富文本降级态(导入门禁不过/用户主动切源码;可经工具栏切回)。
  bool _richFallback = false;
  bool _pendingRichSwitch = false;
  bool _allowClose = false;
  bool _closePending = false;

  Future<void> _closeWithCurrentContent(dynamic result) async {
    if (_closePending || _allowClose) return;
    _closePending = true;
    try {
      if (!_isSubmitting) {
        final ready = _richKey.currentState?.prepareToClose() ?? true;
        if (!ready || _hasUnsavedChanges) {
          final discard = await confirmComposerDiscard(
            context,
            synchronizationFailed: !ready,
          );
          if (!mounted || !discard) return;
          _richKey.currentState?.prepareForDocumentReplacement();
        }
      }
      if (!mounted) return;
      setState(() => _allowClose = true);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) Navigator.of(context).pop(result);
      });
    } finally {
      _closePending = false;
    }
  }

  bool get _hasUnsavedChanges =>
      (_canEditMetadata &&
          (_titleController.text.trim() != _originalTitle ||
              (!_isPrivateMessage &&
                  ((_selectedCategory != null &&
                          _selectedCategory!.id != _originalCategoryId) ||
                      !_listEquals(_selectedTags, _originalTags ?? []))))) ||
      (_canEditContent && _contentController.text != (_originalContent ?? ''));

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

  int _contentLength = 0;

  // 首贴（可能从 widget 传入，也可能异步加载）
  Post? _firstPost;

  // 原始值，用于检测变化
  String? _originalTitle;
  int? _originalCategoryId;
  List<String>? _originalTags;
  String? _originalContent;

  /// 是否为私信编辑
  bool get _isPrivateMessage => widget.topicDetail.isPrivateMessage;

  /// 是否可以编辑话题元数据（标题、分类、标签）
  bool get _canEditMetadata => widget.topicDetail.canEdit;

  /// 是否可以编辑首贴内容（需要有首贴且有编辑权限）
  bool get _canEditContent => _firstPost?.canEdit ?? false;

  @override
  void initState() {
    super.initState();

    // 预填充数据
    _titleController.text = widget.topicDetail.title;
    _originalTitle = widget.topicDetail.title;
    _originalCategoryId = widget.topicDetail.categoryId;
    _originalTags =
        widget.topicDetail.tags?.map((tag) => tag.name).toList() ?? [];
    _selectedTags = List.from(_originalTags!);

    // 初始化首贴
    _firstPost = widget.firstPost;

    _titleController.addListener(_updateTitleLength);
    // 预填标题在上面已写入 controller，监听器挂载时不会再触发，
    // 这里补一次初值，否则计数器会把已有标题当成 0 字
    _titleLength = _titleController.text.trim().length;

    // 加载首贴和内容
    _loadFirstPostAndContent();

    // 先按站点默认算一版；非私信在分类就位后会再刷新一次
    _refreshMinContentLength();

    // 非私信时加载分类数据
    if (!_isPrivateMessage) {
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => _loadSelectedCategory(),
      );
    }
  }

  void _loadSelectedCategory() {
    ref.listenManual(categoriesProvider, (previous, next) {
      next.whenData((categories) {
        if (!mounted) return;
        final category = categories
            .where((c) => c.id == widget.topicDetail.categoryId)
            .firstOrNull;
        if (category != null && _selectedCategory == null) {
          setState(() => _selectedCategory = category);
          // 分类就位后才能算出 warden 的按分类下限
          _refreshMinContentLength();
        }
      });
    }, fireImmediately: true);
  }

  Future<void> _loadFirstPostAndContent() async {
    final service = ref.read(discourseServiceProvider);

    try {
      // 如果没有首贴但有首贴 ID，先加载首贴
      if (_firstPost == null && widget.firstPostId != null) {
        final postStream = await service.getPosts(widget.topicDetail.id, [
          widget.firstPostId!,
        ]);
        if (mounted && postStream.posts.isNotEmpty) {
          setState(() => _firstPost = postStream.posts.first);
        }
      }

      // 加载首贴原始内容（无论是否可编辑都加载，用于显示）
      if (_firstPost != null) {
        final raw = await service.getPostRaw(_firstPost!.id);
        if (mounted && raw != null) {
          _contentController.text = raw;
          _originalContent = raw;
          _contentLength = raw.length;

          // 可编辑时添加字符计数监听器
          if (_canEditContent) {
            _contentController.addListener(_updateContentLength);
          }
        }
      }
    } catch (e) {
      if (mounted) {
        ToastService.showError(
          S.current.editTopic_loadContentFailed(
            e.toString().replaceAll('Exception: ', ''),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoadingContent = false);
    }
  }

  @override
  void dispose() {
    _switchTransition.dispose();
    _chrome.dispose();
    _titleController.dispose();
    _titleController.removeListener(_updateTitleLength);
    _contentController.dispose();
    _richTitleFocusNode.dispose();
    _sourceTitleFocusNode.dispose();
    _richFocusNode.dispose();
    _sourceFocusNode.dispose();
    super.dispose();
  }

  void _updateContentLength() {
    setState(() => _contentLength = _contentController.text.length);
  }

  /// 标题长度变化时重建（驱动标题计数器）
  int _titleLength = 0;
  void _updateTitleLength() {
    final length = _titleController.text.trim().length;
    if (length == _titleLength) return;
    setState(() => _titleLength = length);
  }

  /// 首帖最小字数（含 warden 等插件按分类的改写）
  int? _minContentLength;

  /// 解析当前分类下的首帖最小字数（本页编辑的始终是话题首楼）
  Future<void> _refreshMinContentLength() async {
    final min = await ComposerMinLengthResolver.resolve(
      category: _selectedCategory,
      isFirstPost: true,
      isPrivateMessage: _isPrivateMessage,
      isPmWithNonHumanUser: widget.topicDetail.pmWithNonHumanUser,
    );
    if (!mounted) return;
    setState(() => _minContentLength = min);
  }

  void _onCategorySelected(Category category) {
    setState(() => _selectedCategory = category);
    // 分类决定 warden 最小字数，切换后立即重算
    _refreshMinContentLength();
  }

  /// 当前视图档位（富文本/源码/预览）。见 create_topic_page 同名注释。
  ComposerViewMode get _viewMode {
    if (_showPreview) return ComposerViewMode.preview;
    final rich = ref.read(preferencesProvider).useRichComposer;
    return (rich && !_richFallback)
        ? ComposerViewMode.rich
        : ComposerViewMode.source;
  }

  bool get _hasPendingUploads =>
      (_editorKey.currentState?.hasPendingUploads ?? false) ||
      (_richKey.currentState?.hasPendingUploads ?? false);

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

    // 富文本模式:镜像 debounce 窗口内提交也不丢内容,先强制序列化
    if (!_flushRichContent()) return;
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
    if (_canEditContent) {
      // 与计数器共用同一份解析结果（含 warden 按分类改写）
      final minContentLength =
          _minContentLength ??
          await ComposerMinLengthResolver.resolve(
            category: _selectedCategory,
            isFirstPost: true,
            isPrivateMessage: _isPrivateMessage,
            isPmWithNonHumanUser: widget.topicDetail.pmWithNonHumanUser,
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
    }

    // 只有在有权限编辑元数据且不是私信时才验证分类
    if (_canEditMetadata && !_isPrivateMessage && _selectedCategory == null) {
      if (_showPreview) _togglePreview();
      ToastService.showInfo(S.current.createTopic_selectCategory);
      return;
    }

    // 只有在有权限编辑元数据时才验证标签数量
    if (_canEditMetadata &&
        !_isPrivateMessage &&
        _selectedCategory != null &&
        _selectedCategory!.minimumRequiredTags > 0 &&
        _selectedTags.length < _selectedCategory!.minimumRequiredTags) {
      if (_showPreview) _togglePreview();
      ToastService.showInfo(
        S.current.createTopic_minTags(_selectedCategory!.minimumRequiredTags),
      );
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

    try {
      final service = ref.read(discourseServiceProvider);
      final newTitle = _titleController.text.trim();
      final newContent = _contentController.text;

      // 检测话题元数据变化（仅当有权限编辑元数据时）
      final titleChanged = _canEditMetadata && newTitle != _originalTitle;
      // 私信不支持分类和标签
      final categoryChanged =
          _canEditMetadata &&
          !_isPrivateMessage &&
          _selectedCategory != null &&
          _selectedCategory!.id != _originalCategoryId;
      final tagsChanged =
          _canEditMetadata &&
          !_isPrivateMessage &&
          !_listEquals(_selectedTags, _originalTags ?? []);
      // 检测内容变化（仅当有权限编辑内容时）
      final contentChanged = _canEditContent && newContent != _originalContent;

      // 更新话题元数据（如果有变化且有权限）
      if (titleChanged || categoryChanged || tagsChanged) {
        await service.updateTopic(
          topicId: widget.topicDetail.id,
          title: titleChanged ? newTitle : null,
          categoryId: categoryChanged ? _selectedCategory!.id : null,
          tags: tagsChanged ? _selectedTags : null,
        );
      }

      // 元数据请求也可能等待网络；正文写入前不能发送等待期间的旧快照。
      if (!mounted || _allowClose) return;
      if (!approved.verify(
        synchronize: _flushRichContent,
        read: _submissionValues,
      )) {
        return;
      }

      // 更新首贴内容（如果有变化且有权限）
      Post? updatedPost;
      if (contentChanged && _firstPost != null) {
        updatedPost = await service.updatePost(
          postId: _firstPost!.id,
          raw: newContent,
        );
      }

      if (!mounted || _allowClose) return;

      // 返回编辑结果
      Navigator.of(context).pop(
        EditTopicResult(
          title: titleChanged ? newTitle : null,
          categoryId: categoryChanged ? _selectedCategory!.id : null,
          tags: tagsChanged ? _selectedTags : null,
          updatedFirstPost: updatedPost,
        ),
      );
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  bool _listEquals(List<String> a, List<String> b) {
    if (a.length != b.length) return false;
    final sortedA = List<String>.from(a)..sort();
    final sortedB = List<String>.from(b)..sort();
    for (int i = 0; i < sortedA.length; i++) {
      if (sortedA[i] != sortedB[i]) return false;
    }
    return true;
  }

  Widget? _buildPageMetadata(
    List<Category> categories,
    bool canTagTopics,
    AsyncValue<List<String>> tagsAsync,
  ) {
    if (_isPrivateMessage) return null;
    return ComposerMetaBar(
      category: _selectedCategory,
      categories: categories,
      onCategorySelected: _onCategorySelected,
      showTags: canTagTopics,
      selectedTags: _selectedTags,
      allTags: tagsAsync.value ?? const [],
      onTagsChanged: (tags) => setState(() => _selectedTags = tags),
      enabled: _canEditMetadata && !_isSubmitting,
      floating: true,
    );
  }

  @override
  Widget build(BuildContext context) {
    final categoriesAsync = ref.watch(categoriesProvider);
    final tagsAsync = ref.watch(tagsProvider);
    final canTagTopics = ref.watch(canTagTopicsProvider).value ?? false;
    final theme = Theme.of(context);

    // 获取站点配置的最小长度
    final minTitleLength = _isPrivateMessage
        ? (ref.watch(minPmTitleLengthProvider).value ?? 2)
        : (ref.watch(minTopicTitleLengthProvider).value ?? 15);

    final desktop = PlatformUtils.isDesktop;
    // 顶栏与正文的布局网格
    final grid = ComposerPageGrid.of(context);
    final inlineProperties = desktop && grid.expanded;
    final metadata = _buildPageMetadata(
      categoriesAsync.value ?? const [],
      canTagTopics,
      tagsAsync,
    );
    final richActive =
        _canEditContent &&
        ref.watch(preferencesProvider).useRichComposer &&
        !_richFallback &&
        !_showPreview;
    final page = ReactivePopScope<dynamic>(
      listenable: _popScopeListenable,
      // 非富文本且无未保存改动时同步放行，支持 Android 预测式返回；
      // 标题/正文一有变化同帧同步翻回 false，杜绝未保存修改丢失。
      canPop: () =>
          (_allowClose || (!richActive && !_hasUnsavedChanges)) &&
          !_showEmojiPanel,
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
        // 仅编辑话题属性时没有底部编辑工具栏，由 Scaffold 避让键盘。
        resizeToAvoidBottomInset: !_canEditContent,
        // 顶栏渐隐(创建页同款):AppBar 纯透明只承载功能件,
        // 遮罩由 body Stack 顶部的 TopFadeScrim 提供
        extendBodyBehindAppBar: true,
        appBar: ComposerAutoHideAppBar(
          child: AppBar(
            centerTitle: false, // 同 create_topic_page：窄屏标题让位给右侧功能件
            // 返回键与标题按网格定位（ComposerPageGrid）
            automaticallyImplyLeading: false,
            leading: grid.leading,
            leadingWidth: grid.leadingWidth,
            titleSpacing: grid.titleSpacing,
            title: Row(
              children: [
                Flexible(
                  child: ComposerBarTitle(
                    child: Text(
                      _isPrivateMessage
                          ? context.l10n.editTopic_editPm
                          : context.l10n.editTopic_editTopic,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (inlineProperties && metadata != null) ...[
                  const SizedBox(width: 20),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 390),
                      child: TextFieldTapRegion(child: metadata),
                    ),
                  ),
                ],
              ],
            ),
            bottom: desktop && !inlineProperties && metadata != null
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
                        child: TextFieldTapRegion(child: metadata),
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
                submitLabel: context.l10n.common_save,
                submitIcon: Symbols.check_rounded,
                onSubmit: (_isSubmitting || _isLoadingContent) ? null : _submit,
                submitting: _isSubmitting,
                previewing: _showPreview,
                onTogglePreview:
                    !_isSubmitting && !_isLoadingContent && _canEditContent
                    ? _togglePreview
                    : null,
              ),
            ],
          ),
        ),
        body: Stack(
          children: [
            _isPrivateMessage
                ? _buildBody(theme, [], canTagTopics, tagsAsync, minTitleLength)
                : categoriesAsync.when(
                    data: (categories) => _buildBody(
                      theme,
                      categories,
                      canTagTopics,
                      tagsAsync,
                      minTitleLength,
                    ),
                    loading: () => const Center(child: LoadingSpinner()),
                    error: (err, stack) => ErrorView(
                      error: err,
                      stackTrace: stack,
                      onRetry: () => ref.invalidate(categoriesProvider),
                    ),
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

    // Cmd/Ctrl+Enter 保存(对齐 Discourse composer):包整页,焦点在
    // 标题/标签输入框时同样生效;守卫与保存按钮一致。
    return CallbackShortcuts(
      bindings: {
        for (final activator in composerQuickPanelActivators())
          activator: _showQuickPanel,
        for (final activator in composerSubmitActivators())
          activator: () {
            if (!_isSubmitting && !_isLoadingContent) _submit();
          },
      },
      child: ComposerChromeScope(
        controller: _chrome,
        topInset: _topChromeInset,
        child: page,
      ),
    );
  }

  Widget _buildBody(
    ThemeData theme,
    List<Category> categories,
    bool canTagTopics,
    AsyncValue<List<String>> tagsAsync,
    int minTitleLength,
  ) {
    if (_isLoadingContent) {
      return const Center(child: LoadingSpinner());
    }

    // 标题输入(编辑分支 header 与无权限分支共用)
    Widget buildTitleField({FocusNode? titleFocusNode}) {
      // 标题字数提示悬浮在输入框右下角(与正文同一套做法):
      // 不占布局空间,标题为空或已达标时完全不出现
      return Stack(
        children: [
          TextFormField(
            controller: _titleController,
            focusNode: titleFocusNode,
            autofocus: _pendingTitleFocusAfterSwitch,
            enabled: _canEditMetadata,
            decoration: InputDecoration(
              hintText: context.l10n.createTopic_titleHint,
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
              color: _canEditMetadata
                  ? null
                  : theme.colorScheme.onSurfaceVariant,
            ),
            maxLines: null,
            maxLength: 200,
            // 计数改用悬浮层(见下方 Stack),这里不占位
            buildCounter: (
              context, {
              required currentLength,
              required isFocused,
              maxLength,
            }) => null,
            validator: _canEditMetadata
                ? (value) {
                    if (value == null || value.trim().isEmpty) {
                      return context.l10n.createTopic_enterTitle;
                    }
                    if (value.trim().length < minTitleLength) {
                      return context.l10n.createTopic_minTitleLength(
                        minTitleLength,
                      );
                    }
                    return null;
                  }
                : null,
            onTap: () {
              _editorKey.currentState?.closeEmojiPanel();
              _richKey.currentState?.closeEmojiPanel();
            },
          ),
          // 标题为空时同样提示（对齐 missingReplyCharacters > 0）
          if (_canEditMetadata)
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
        ],
      );
    }

    // 完整元数据编辑区(标题+分类+标签)—— 仅无内容编辑权限的
    // 纯表单分支用(该分支没有编辑器,没有底部属性条可放)
    Widget buildMetadataSection() {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          buildTitleField(),

          // 元数据区域 (分类 + 标签) - 私信不显示
          if (!_isPrivateMessage)
            IgnorePointer(
              ignoring: !_canEditMetadata,
              child: Opacity(
                opacity: _canEditMetadata ? 1.0 : 0.6,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const SizedBox(height: 16),
                    CategoryTrigger(
                      category: _selectedCategory,
                      categories: categories,
                      onSelected: _onCategorySelected,
                    ),
                    if (canTagTopics) ...[
                      const SizedBox(height: 12),
                      tagsAsync.when(
                        data: (tags) => TagsArea(
                          selectedCategory: _selectedCategory,
                          selectedTags: _selectedTags,
                          allTags: tags,
                          onTagsChanged: (newTags) =>
                              setState(() => _selectedTags = newTags),
                        ),
                        loading: () => const SizedBox.shrink(),
                        error: (e, s) => const SizedBox.shrink(),
                      ),
                    ],
                  ],
                ),
              ),
            ),

          const SizedBox(height: 20),
          Divider(
            height: 1,
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.3),
          ),
        ],
      );
    }

    // 滚动头部(编辑分支):透明 AppBar 避让 + 标题。写作流只留
    // 标题+正文,分类/标签/字数在底部 ComposerMetaBar 常驻
    Widget buildComposerHeader({required FocusNode titleFocusNode}) {
      // 首屏让出顶栏;渐隐遮罩只在内容滚到栏下时出现
      final topInset = _topChromeInset;
      return ComposerReadingPadding(
        vertical: EdgeInsets.only(
          top: topInset + ComposerChromeScope.contentGap,
          bottom: 16,
        ),
        child: buildTitleField(titleFocusNode: titleFocusNode),
      );
    }

    // 底部属性条(私信无分类/标签,不显示)
    Widget? buildMetaBar() {
      if (_isPrivateMessage) return null;
      return ComposerMetaBar(
        category: _selectedCategory,
        categories: categories,
        onCategorySelected: _onCategorySelected,
        showTags: canTagTopics,
        selectedTags: _selectedTags,
        allTags: tagsAsync.value ?? const [],
        onTagsChanged: (newTags) => setState(() => _selectedTags = newTags),
        enabled: _canEditMetadata,
      );
    }

    // 如果没有内容编辑权限，不需要 PageView，直接显示表单 + 渲染后的内容
    if (!_canEditContent) {
      final safePadding = MediaQuery.paddingOf(context);
      return Form(
        key: _formKey,
        child: ListView(
          padding: EdgeInsets.fromLTRB(
            20 + safePadding.left,
            // 透明 AppBar 避让
            _topChromeInset + ComposerChromeScope.contentGap,
            20 + safePadding.right,
            16 + safePadding.bottom,
          ),
          children: [
            buildMetadataSection(),
            const SizedBox(height: 20),
            // 直接显示渲染后的内容
            MarkdownBody(data: _contentController.text),
          ],
        ),
      );
    }

    // 编辑器常驻，预览覆盖显示，避免卸载撤销历史。
    return Stack(
      children: [
        Column(
          children: [
            Expanded(
              child: ComposerPreviewPane(
                previewing: _showPreview,
                editor: Form(
                  key: _formKey,
                  child: ComposerSwitchFade(
                    target: ComposerTarget(
                      titleController: _titleController,
                      topicId: widget.topicDetail.id,
                      topic: widget.topicDetail,
                      canHostEvent: true,
                    ),
                    controller: _switchTransition,
                    child:
                        (ref.watch(preferencesProvider).useRichComposer &&
                            !_richFallback)
                        ? (_isLoadingContent
                              ? const SizedBox.shrink()
                              : RichComposerEditor(
                                  key: _richKey,
                                  autofocus: !_pendingTitleFocusAfterSwitch,
                                  initialScrollFraction:
                                      _pendingSwitchScrollFraction,
                                  initialHeldKeyboardHeight:
                                      _pendingSwitchHeldKeyboardHeight,
                                  onReady: _handleRichEditorReady,
                                  onSwitchToSource: () =>
                                      _setViewMode(ComposerViewMode.source),
                                  header: buildComposerHeader(
                                    titleFocusNode: _richTitleFocusNode,
                                  ),
                                  metaBar: PlatformUtils.isDesktop
                                      ? null
                                      : buildMetaBar(),
                                  bodyOverlay: CharacterCountsOverlay(
                                    length: _contentLength,
                                    minimumLength: _minContentLength,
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
                                        includeGroups: !_isPrivateMessage,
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
                                              _sourceFocusNode.requestFocus();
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
                                ))
                        : MarkdownEditor(
                            key: _editorKey,
                            autofocus:
                                _pendingFocusAfterSwitch &&
                                !_pendingTitleFocusAfterSwitch,
                            initialScrollFraction: _pendingSwitchScrollFraction,
                            initialHeldKeyboardHeight:
                                _pendingSwitchHeldKeyboardHeight,
                            onSwitchToRich:
                                ref.watch(preferencesProvider).useRichComposer
                                ? () => _setViewMode(ComposerViewMode.rich)
                                : null,
                            header: buildComposerHeader(
                              titleFocusNode: _sourceTitleFocusNode,
                            ),
                            metaBar: PlatformUtils.isDesktop
                                ? null
                                : buildMetaBar(),
                            bodyOverlay: CharacterCountsOverlay(
                              length: _contentLength,
                              minimumLength: _minContentLength,
                            ),
                            controller: _contentController,
                            focusNode: _sourceFocusNode,
                            hintText: context.l10n.createTopic_contentHint,
                            expands: true,
                            emojiPanelHeight: 350,
                            // 预览入口由顶部承载。
                            showPreviewButton: false,
                            onEmojiPanelChanged: (show) {
                              setState(() => _showEmojiPanel = show);
                            },
                            mentionDataSource: (term) => ref
                                .read(discourseServiceProvider)
                                .searchUsers(
                                  term: term,
                                  categoryId: _selectedCategory?.id,
                                  includeGroups: !_isPrivateMessage,
                                ),
                          ),
                  ),
                ),
                preview: SingleChildScrollView(
                  padding: EdgeInsets.only(
                    top: _topChromeInset + ComposerChromeScope.contentGap,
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
                          style: theme.textTheme.headlineSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                            letterSpacing: 0,
                          ),
                        ),
                        const SizedBox(height: 16),
                        if (!_isPrivateMessage)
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
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          )
                        else
                          MarkdownBody(
                            data: _contentController.text,
                            calendarController: ref.read(preferencesProvider).useRichComposer && !_richFallback
                                ? null
                                : _contentController,
                            // 富文本通过图片菜单修改尺寸；直接改 raw 会使语义镜像失效。
                            onImageScaleChanged:
                                ref.read(preferencesProvider).useRichComposer &&
                                    !_richFallback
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
        ),
      ],
    );
  }
}
