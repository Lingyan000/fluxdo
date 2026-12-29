import 'composer_chrome.dart';

import 'dart:async';
import 'dart:math';

import 'package:chat_bottom_container/chat_bottom_container.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/gestures.dart' show kSecondaryMouseButton, kTouchSlop;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../constants/composer_tool_defaults.dart';
import '../../providers/preferences_provider.dart';
import '../../services/discourse_cook_service.dart';
import '../../services/emoji_handler.dart';
import '../../services/toast_service.dart';
import '../../utils/emoji_shortcodes.dart';
import '../../utils/platform_utils.dart';
import '../keyboard_shortcut_handler.dart';
import '../mention/mention_autocomplete.dart';
import 'composer_shortcuts.dart';
import 'composer_text_context_menu.dart';
import 'composer_tool_actions.dart';
import 'composer_tool_registry.dart';
import 'source_list_edit.dart';
import 'source_autocomplete.dart';
import 'rich_composer/composer_hashtag_autocomplete.dart' show HashtagDataSource;
import '../../services/discourse/discourse_service.dart' show DiscourseService;
import 'composer_switch_fade.dart';
import 'composer_tools_panel.dart';
import 'composer_quick_panel.dart';
import 'composer_tools_anchor.dart';
import 'composer_workbench.dart';
import 'composer_panel_height.dart';
import 'emoji_popover.dart';
import 'emoji_sticker_panel.dart';
import 'markdown_renderer.dart';
import 'markdown_toolbar.dart';

import 'package:pangutext/pangutext.dart';

import '../../../../../l10n/s.dart';

final _sourceUrlLikeRe = RegExp(
  r'^(?:https?://|mailto:)\S+$',
  caseSensitive: false,
);
final _sourceMailtoRe = RegExp(
  r'^mailto:[^\s@]+@[^\s@]+\.[^\s@]+$',
  caseSensitive: false,
);
final _sourceUnsafeUrlCharRe = RegExp(r'[\x00-\x20]');

/// 源码模式「选中文字粘贴单 URL 自动包超链接」纯函数判定。
///
/// 命中条件：
/// 1. 当前存在非空单行选区；
/// 2. 选中文本不含 `[` / `]`（排除 BBCode 与既有 Markdown 链接）且自身不是 URL；
/// 3. 剪贴板文本去除首尾空白后为合法安全单 URL（`http`/`https` 含非空 host 或 `mailto:`）。
///
/// 命中返回包裹后的 `[selected](url)`，否则返回 `null`。
String? tryWrapSelectionWithUrl(TextEditingValue value, String clipboardText) {
  final selection = value.selection;
  if (!selection.isValid || selection.isCollapsed) return null;
  if (selection.start < 0 || selection.end > value.text.length) return null;
  final selected = selection.textInside(value.text);
  if (selected.trim().isEmpty ||
      selected.contains('\n') ||
      selected.contains('\r') ||
      selected.contains('[') ||
      selected.contains(']')) {
    return null;
  }
  if (_sourceUrlLikeRe.hasMatch(selected.trim())) return null;

  final url = clipboardText.trim();
  if (url.isEmpty || _sourceUnsafeUrlCharRe.hasMatch(url)) return null;
  if (_sourceMailtoRe.hasMatch(url)) {
    return '[$selected]($url)';
  }
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  final scheme = uri.scheme.toLowerCase();
  if ((scheme != 'http' && scheme != 'https') || uri.host.isEmpty) {
    return null;
  }
  return '[$selected]($url)';
}

/// 编辑器面板类型
enum EditorPanelType { none, keyboard, emoji }

/// 通用 Markdown 编辑器组件
/// 包含编辑/预览模式切换、工具栏和表情面板
class MarkdownEditor extends ConsumerStatefulWidget {
  /// 内容控制器（必需）
  final TextEditingController controller;

  /// 焦点节点（可选，不传则内部创建）
  final FocusNode? focusNode;

  /// 提示文本
  final String hintText;

  /// 最小行数（仅当 expands 为 false 时生效）
  final int minLines;

  /// 是否扩展填满可用空间
  final bool expands;

  /// 表情面板高度
  final double emojiPanelHeight;

  /// 自定义面板（表情/工具）开关状态变化回调
  final ValueChanged<bool>? onEmojiPanelChanged;

  /// 用户提及数据源（可选，不传则不启用 @用户 功能）
  final MentionDataSource? mentionDataSource;
  final HashtagDataSource? hashtagDataSource;

  /// 是否显示预览按钮
  final bool showPreviewButton;

  /// 外部预览切换回调（可选）
  /// 提供时，预览按钮将调用此回调而非内部预览切换，
  /// 同时应配合 [isPreview] 传入当前预览状态
  final VoidCallback? onTogglePreview;

  /// 外部预览状态（可选，配合 [onTogglePreview] 使用）
  final bool? isPreview;

  /// 用户点"富文本模式"按钮(源码 → 富文本切换;宿主重挂
  /// RichComposerEditor,内容经 controller 无缝衔接 + 导入门禁)。
  /// null = 不显示切换按钮(富文本开关未开/已降级不可逆场景)。
  final VoidCallback? onSwitchToRich;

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

  /// 双模切换进入时恢复的初始滚动进度（0.0~1.0）。
  final double? initialScrollFraction;

  /// 是否在挂载首帧自动聚焦正文（带键盘切入源码模式时可同帧接管输入连接）。
  final bool autofocus;

  /// 移动端双模切换期间临时锁定的键盘占位高度，防止工具岛下坠抖动。
  final double? initialHeldKeyboardHeight;

  const MarkdownEditor({
    super.key,
    required this.controller,
    this.focusNode,
    this.autofocus = false,
    this.hintText = '',
    this.minLines = 5,
    this.expands = false,
    this.emojiPanelHeight = 280.0,
    this.onEmojiPanelChanged,
    this.mentionDataSource,
    this.hashtagDataSource,
    this.showPreviewButton = true,
    this.onTogglePreview,
    this.isPreview,
    this.onSwitchToRich,
    this.header,
    this.metaBar,
    this.toolbarBanner,
    this.bodyOverlay,
    this.initialScrollFraction,
    this.initialHeldKeyboardHeight,
  });

  @override
  ConsumerState<MarkdownEditor> createState() => MarkdownEditorState();
}

class MarkdownEditorState extends ConsumerState<MarkdownEditor> {
  late FocusNode _focusNode;
  bool _ownsFocusNode = false;

  final _toolbarKey = GlobalKey<MarkdownToolbarState>();

  /// 包括失败待处理任务，供宿主发布保护使用。
  bool get hasPendingUploads =>
      _toolbarKey.currentState?.hasPendingUploads ?? false;
  final _scrollController = ScrollController();

  /// 正文 TextField 定位锚。_scrollToCursor 的 RenderEditable 搜索必须
  /// 以它为根:创建帖子页 header 里有标题输入框,从编辑器整树 DFS 会
  /// 先命中**标题**的 RenderEditable —— 内容超一屏后每次光标变动都按
  /// 标题位置"纠偏"滚回顶部,与正文 EditableText 自身的 showCaretOnScreen
  /// (showOnScreen 冒泡驱动外层滚动)来回打架 = #337 顶底跳跃。
  final _bodyFieldKey = GlobalKey();
  late final _completion = SourceAutocomplete(
    fieldKey: _bodyFieldKey,
    toolbar: () => _toolbarKey.currentState,
    hashtags: (term) =>
        widget.hashtagDataSource?.call(term) ??
        DiscourseService().searchHashtags(term: term),
  );
  final _headerKey = GlobalKey();
  double? _heldSwitchKeyboardHeight;
  Timer? _switchKeyboardHoldTimer;

  /// 正文撤销历史。显式持有(而非交给 TextField 内部默认实例)才能
  /// 把 undo/redo 暴露给工具栏按钮 —— 移动端无 Ctrl/Cmd+Z。
  /// 它同时是 `ValueNotifier<UndoHistoryValue>`,canUndo/canRedo 可直接
  /// 驱动按钮置灰。
  final _undoController = UndoHistoryController();

  final _pangu = Pangu();
  bool _isApplyingPangu = false;
  Timer? _panguTimer;

  bool _showPreview = false;
  String _previousText = '';

  // 面板控制器
  final _panelController =
      ChatBottomPanelContainerController<EditorPanelType>();
  EditorPanelType _currentPanelType = EditorPanelType.none;
  bool _returningToKeyboard = false;
  final _keyboardHeightTracker = ComposerKeyboardHeightTracker();
  double? _lockedEmojiPanelHeight;
  Timer? _keyboardReturnTimer;
  Timer? _panelScrollTimer;
  bool _readOnly = false;
  // 面板意图状态：用户希望打开的自定义面板（表情/工具），
  // 用于防止焦点变化导致的面板状态竞争
  EditorPanelType _intendedPanel = EditorPanelType.none;
  bool _interactiveKeyboardActive = false;
  bool get _isBottomPanelActive =>
      _intendedPanel != EditorPanelType.none || _toolsAnchor.presenting;

  void _onInteractiveKeyboardChanged(bool active) {
    _interactiveKeyboardActive = active;
    if (active) {
      _keyboardHeightTracker.cancelPending();
    }
  }

  /// EmojiStickerPanel 实例缓存。
  ///
  /// ChatBottomPanelContainer 每次 build 都会回调 otherPanelWidget 重新生成
  /// 面板 widget;如果每次都 new 一个 EmojiStickerPanel,编辑器任何 setState
  /// (键盘动画、草稿状态、预览切换…)都会级联重建整个 emoji grid ——
  /// viewport + cacheExtent 内几百个 cell 一帧内全部 rebuild,面板必卡。
  /// 缓存同一实例后,Element.updateChild 看到 identical widget 直接跳过
  /// 整棵子树。回调闭包只捕获 state 成员(_focusNode/_toolbarKey),
  /// 生命周期内稳定,缓存安全。
  Widget? _emojiPanelChild;

  /// 桌面端表情悬浮弹层控制器(移动端为 null,走 docked 面板)
  EmojiPopoverController? _emojiPopover;
  final _toolsAnchor = ComposerToolsAnchor();

  // 正文区指针滑动与轻点区分状态（避免抽屉/表情面板展开时滑动正文误弹键盘）
  int? _bodyPointerId;
  Offset? _bodyPointerDownPos;
  bool _bodyPointerMoved = false;
  bool _bodyPointerInTextField = false;
  bool _secondaryTap = false;
  final _contextMenuKey = GlobalKey();

  void _onBodyPointerDown(PointerDownEvent event) {
    if (_bodyPointerId != null) return;
    _bodyPointerId = event.pointer;
    _secondaryTap = _isDesktop && event.buttons == kSecondaryMouseButton;
    _bodyPointerDownPos = event.position;
    _bodyPointerMoved = false;
  }

  void _onBodyPointerMove(PointerMoveEvent event) {
    if (event.pointer != _bodyPointerId || _bodyPointerDownPos == null) return;
    if (_bodyPointerMoved) return;
    final slop = MediaQuery.maybeGestureSettingsOf(context)?.touchSlop ?? kTouchSlop;
    if ((event.position - _bodyPointerDownPos!).distance > slop) {
      _bodyPointerMoved = true;
      if (_toolsAnchor.presenting) {
        _toolsAnchor.dismiss();
      }
    }
  }

  void _onBodyPointerCancel(PointerCancelEvent event) {
    if (event.pointer != _bodyPointerId) return;
    _bodyPointerId = null;
    _bodyPointerDownPos = null;
    _bodyPointerMoved = false;
    _bodyPointerInTextField = false;
  }

  void _onBodyPointerUp(PointerUpEvent event) {
    if (event.pointer != _bodyPointerId) return;
    final moved = _bodyPointerMoved;
    final inTextField = _bodyPointerInTextField;
    _bodyPointerId = null;
    _bodyPointerDownPos = null;
    _bodyPointerMoved = false;
    _bodyPointerInTextField = false;
    if (moved || !inTextField) return;
    if (_secondaryTap) _prepareSecondaryTap(event.position);
    if (_toolsAnchor.presenting) {
      _toolsAnchor.collapse();
      resumeEditing();
    }
    if (_readOnly) {
      _intendedPanel = EditorPanelType.none;
      _updateReadOnly(false);
      _panelController.updatePanelType(ChatBottomPanelType.keyboard);
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.focusNode != null) {
      _focusNode = widget.focusNode!;
    } else {
      _focusNode = FocusNode();
      _ownsFocusNode = true;
    }
    if (_isDesktop) {
      _emojiPopover = EmojiPopoverController()
        ..addListener(_onEmojiPopoverChanged);
    }
    EmojiHandler().init();
    // 预热 1:1 cook 引擎(eval bundle + 注入站点数据),
    // 让首次切预览时 JS cook 已就绪
    DiscourseCookService().warmUp();
    _previousText = widget.controller.text;
    widget.controller.addListener(_handleTextChange);
    _toolsAnchor.addListener(_onToolsAnchorChanged);
    final heldKeyboard = widget.initialHeldKeyboardHeight;
    if (!_isDesktop && heldKeyboard != null && heldKeyboard > 0) {
      _heldSwitchKeyboardHeight = heldKeyboard;
      _switchKeyboardHoldTimer = Timer(
        const Duration(milliseconds: 380),
        _releaseSwitchKeyboardHold,
      );
    }
    final initialFraction = widget.initialScrollFraction;
    if (initialFraction != null && initialFraction > 0) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_scrollController.hasClients) return;
        final position = _scrollController.position;
        if (!position.hasContentDimensions || position.maxScrollExtent <= 0) {
          return;
        }
        final target =
            (position.maxScrollExtent * initialFraction.clamp(0.0, 1.0))
                .clamp(0.0, position.maxScrollExtent);
        if (target > 0) {
          _scrollController.jumpTo(target);
        }
      });
    }
  }

  @override
  void didUpdateWidget(covariant MarkdownEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, widget.controller)) {
      _completion.dismiss();
      oldWidget.controller.removeListener(_handleTextChange);
      _panguTimer?.cancel();
      _panguTimer = null;
      _previousText = widget.controller.text;
      widget.controller.addListener(_handleTextChange);
    }
    if (!identical(oldWidget.focusNode, widget.focusNode)) {
      _completion.dismiss();
      final oldNode = _focusNode;
      final oldOwned = _ownsFocusNode;
      if (widget.focusNode != null) {
        _focusNode = widget.focusNode!;
        _ownsFocusNode = false;
      } else {
        _focusNode = FocusNode();
        _ownsFocusNode = true;
      }
      if (oldOwned) {
        // 父级 didUpdateWidget 早于子级解绑旧 FocusNode，延后到帧后释放。
        WidgetsBinding.instance.addPostFrameCallback((_) => oldNode.dispose());
      }
    }
  }

  void _handleSwitchToRich() {
    if (hasPendingUploads) {
      ToastService.showError(context.l10n.editorUploads_pendingSwitchMode);
      return;
    }
    widget.onSwitchToRich?.call();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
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

  void _releaseSwitchKeyboardHold() {
    _switchKeyboardHoldTimer?.cancel();
    _switchKeyboardHoldTimer = null;
    if (mounted && _heldSwitchKeyboardHeight != null) {
      setState(() => _heldSwitchKeyboardHeight = null);
    }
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

  /// 预览返回时恢复输入连接；关闭面板留下的只读状态不能带回来。
  void resumeEditing() {
    _intendedPanel = EditorPanelType.none;
    _updateReadOnly(false);
    _focusNode.requestFocus();
    if (!_isDesktop) {
      _panelController.updatePanelType(ChatBottomPanelType.keyboard);
      SystemChannels.textInput.invokeMethod<void>('TextInput.show');
    }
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
        // 收起动画尚未结束时反向再开工具：先关闭可能刚打开的表情面板并清理锁高。
        closeEmojiPanel(dismissTools: false);
        _toolsAnchor.reopen();
      }
      return _toolsTask ?? Future.value();
    }
    return _toolsTask = _presentTools(quick: false);
  }

  Future<void> _presentTools({required bool quick}) async {
    final toolbar = _toolbarKey.currentState;
    if (toolbar == null || _toolsOpen) return;
    setState(() => _toolsOpen = true);
    final selection = widget.controller.selection;
    final keyboardWasVisible = MediaQuery.viewInsetsOf(context).bottom > 0;
    closeEmojiPanel(dismissTools: false);
    void run(VoidCallback action) {
      if (!mounted) return;
      if (selection.isValid && selection.end <= widget.controller.text.length) {
        widget.controller.selection = selection;
      }
      resumeEditing();
      action();
    }

    final actions = _buildToolActions(toolbar, run);
    try {
      final executed = quick
          ? await showComposerQuickPanel(context, actions)
          : await showComposerTools(
              context,
              actions,
              anchor: _toolsAnchor,
              pinnedIds: ref.read(preferencesProvider).editorToolbarTools,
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

  List<ComposerToolAction> _buildToolActions(
    MarkdownToolbarState toolbar,
    void Function(VoidCallback action) run,
  ) {
    void togglePin(String id) {
      final ids = List<String>.of(
        ref.read(preferencesProvider).editorToolbarTools,
      );
      if (!ids.remove(id)) ids.add(id);
      ref.read(preferencesProvider.notifier).setEditorToolbarTools(ids);
      _toolsAnchor.updatePinnedIds(ids);
    }

    return buildComposerActions(
      context: context,
      source: toolbar,
      run: run,
      desktop: _isDesktop,
      pinned: () => ref.read(preferencesProvider).editorToolbarTools,
      togglePin: togglePin,
      canUndo: _undoController.value.canUndo,
      canRedo: _undoController.value.canRedo,
      undo: _undoController.undo,
      redo: _undoController.redo,
      pangu: ref.read(preferencesProvider).autoPanguSpacing
          ? null
          : _applyPanguSpacing,
      switchMode: widget.onSwitchToRich == null ? null : _handleSwitchToRich,
    );
  }

  void _onToolsAnchorChanged() {
    if (_toolsAnchor.presenting) {
      _keyboardHeightTracker.cancelPending();
    }
    if (_toolsAnchor.expanded && !_toolsAnchor.preservesKeyboard) {
      closeEmojiPanel(dismissTools: false);
    }
  }

  void _onEmojiPopoverChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _completion.dismiss();
    _toolsAnchor.removeListener(_onToolsAnchorChanged);
    _toolsAnchor.dispose();
    _emojiPopover?.dispose();
    _undoController.dispose();
    _panguTimer?.cancel();
    _switchKeyboardHoldTimer?.cancel();
    _keyboardReturnTimer?.cancel();
    _panelScrollTimer?.cancel();
    _keyboardHeightTracker.dispose();
    widget.controller.removeListener(_handleTextChange);
    _scrollController.dispose();
    if (_ownsFocusNode) {
      _focusNode.dispose();
    }
    super.dispose();
  }

  /// 处理文本变化，实现智能列表续行
  void _handleTextChange() {
    _completion.invalidateIfMoved(widget.controller.value);
    final currentText = widget.controller.text;
    final selection = widget.controller.selection;
    // 异步上传插入不是键入换行，不续列表，也不滚动到新附件。
    if (_toolbarKey.currentState?.isInsertingUpload ?? false) {
      _previousText = currentText;
      return;
    }
    if (currentText != _previousText) {
      if (_isDesktop && _toolsAnchor.expanded) _toolsAnchor.dismiss();
      ComposerChromeScope.maybeOf(context)?.reveal();
    }

    // 外滚结构下 TextField 不自滚,EditableText 的 showCaretOnScreen
    // 管不到外层 CustomScrollView —— 打字/换行/删除后手动跟随光标
    // (视口内 no-op,越界才 animateTo)。
    if (_focusNode.hasFocus) {
      _scrollToCursor();
    }

    // 只在文本增加时处理
    if (currentText.length <= _previousText.length) {
      _panguTimer?.cancel();
      _previousText = currentText;
      return;
    }

    // 严格仅在键入单个换行符时触发智能列表续行，粘贴多行或带尾换行的列表不续行
    final isSingleNewlineInsert =
        selection.isValid &&
        selection.isCollapsed &&
        selection.start > 0 &&
        currentText.length == _previousText.length + 1 &&
        currentText[selection.start - 1] == '\n' &&
        currentText.substring(0, selection.start - 1) ==
            _previousText.substring(0, selection.start - 1) &&
        currentText.substring(selection.start) ==
            _previousText.substring(selection.start - 1);

    if (isSingleNewlineInsert) {
      // 找到上一行的开始位置
      int prevLineStart = selection.start - 2;
      if (prevLineStart < 0) {
        _previousText = currentText;
        return;
      }

      // 向前查找上一行的开始
      while (prevLineStart > 0 && currentText[prevLineStart - 1] != '\n') {
        prevLineStart--;
      }

      // 提取上一行的内容
      final prevLine = currentText.substring(
        prevLineStart,
        selection.start - 1,
      );

      if (insideCodeFence(currentText, prevLineStart)) {
        _previousText = currentText;
        return;
      }
      // 检测无序列表：- item 或 * item 或 + item
      final unorderedMatch = RegExp(r'^(\s*)([-*+])\s+(.*)$')
          .firstMatch(prevLine);
      if (unorderedMatch != null) {
        final indent = unorderedMatch.group(1)!;
        final marker = unorderedMatch.group(2)!;
        final content = unorderedMatch.group(3)!;

        if (content.isEmpty) {
          // 空列表项，移除列表标记（含前面的换行符，避免多余空行）
          final removeStart = prevLineStart > 0
              ? prevLineStart - 1
              : prevLineStart;
          final newText = currentText.replaceRange(
            removeStart,
            selection.start,
            '\n',
          );
          _previousText = newText;
          widget.controller.value = TextEditingValue(
            text: newText,
            selection: TextSelection.collapsed(offset: removeStart + 1),
          );
        } else {
          // 非空列表项，添加新的列表标记
          final prefix = '$indent$marker ';
          final newText = currentText.replaceRange(
            selection.start,
            selection.start,
            prefix,
          );
          _previousText = newText;
          widget.controller.value = TextEditingValue(
            text: newText,
            selection: TextSelection.collapsed(
              offset: selection.start + prefix.length,
            ),
          );
        }
        return;
      }

      // 检测有序列表：1. item（限制最多 9 位整数防超长数字解析异常）
      final orderedMatch = RegExp(r'^(\s*)(\d{1,9})\.\s+(.*)$')
          .firstMatch(prevLine);
      if (orderedMatch != null) {
        final indent = orderedMatch.group(1)!;
        final number = int.tryParse(orderedMatch.group(2)!);
        if (number == null) {
          _previousText = currentText;
          return;
        }
        final content = orderedMatch.group(3)!;

        if (content.isEmpty) {
          // 空列表项，移除列表标记（含前面的换行符，避免多余空行）
          final removeStart = prevLineStart > 0
              ? prevLineStart - 1
              : prevLineStart;
          final newText = currentText.replaceRange(
            removeStart,
            selection.start,
            '\n',
          );
          _previousText = newText;
          widget.controller.value = TextEditingValue(
            text: newText,
            selection: TextSelection.collapsed(offset: removeStart + 1),
          );
        } else {
          // 非空列表项，添加新的列表标记（数字递增）
          final prefix = '$indent${number + 1}. ';
          final newText = currentText.replaceRange(
            selection.start,
            selection.start,
            prefix,
          );
          _previousText = newText;
          widget.controller.value = TextEditingValue(
            text: newText,
            selection: TextSelection.collapsed(
              offset: selection.start + prefix.length,
            ),
          );
        }
        return;
      }
    }

    // 防抖执行 pangu 混排，避免在 IME 自动补全括号等多步操作中途修改 controller
    // 导致平台文本输入状态与 IME 内部状态不同步
    if (ref.read(preferencesProvider).autoPanguSpacing && !_isApplyingPangu) {
      _panguTimer?.cancel();
      _panguTimer = Timer(const Duration(milliseconds: 300), () {
        if (mounted) _applyPanguSpacing();
      });
    }

    _previousText = currentText;
  }

  /// 当前是否处于预览模式（优先使用外部状态）
  bool get _isPreview => widget.isPreview ?? _showPreview;

  void _togglePreview() {
    if (widget.onTogglePreview != null) {
      // 外部控制预览
      widget.onTogglePreview!();
    } else {
      // 内部控制预览
      setState(() {
        _showPreview = !_showPreview;
        if (_showPreview) {
          FocusScope.of(context).unfocus();
          closeEmojiPanel();
        } else {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) _focusNode.requestFocus();
          });
        }
      });
    }
  }

  /// 关闭表情/工具面板（供外部调用，如返回键拦截）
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
        _intendedPanel != EditorPanelType.none ||
        _currentPanelType == EditorPanelType.emoji;
    if (!hadReturnHold && !hadEmoji) return;
    _cancelKeyboardReturnTimeout();
    _intendedPanel = EditorPanelType.none;
    if (wasReturningToKeyboard) {
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
    }
    if (_returningToKeyboard || _lockedEmojiPanelHeight != null) {
      setState(() {
        _returningToKeyboard = false;
        _lockedEmojiPanelHeight = null;
      });
    }
    if (hadEmoji) {
      // 不解除 readOnly、不摘焦点:关闭面板 = 输入框停在"光标闪烁、
      // 键盘不弹"的待命态(同聊天输入条,TG 口径,用户点名)。要用键盘,
      // 点输入框/切换钮主动唤起。
      _panelController.updatePanelType(
        ChatBottomPanelType.none,
        forceHandleFocus: ChatBottomHandleFocus.none,
      );
    }
  }

  /// 桌面端没有软键盘
  bool get _isDesktop => PlatformUtils.isDesktop;

  /// 切换自定义面板（表情/工具）
  void _togglePanel(EditorPanelType type) {
    // 桌面端表情走悬浮弹层,不进 docked 容器
    if (_isDesktop && type == EditorPanelType.emoji) {
      _toolsAnchor.dismiss();
      _emojiPopover!.toggle(context, panel: _ensureEmojiPanelChild());
      return;
    }
    if (_intendedPanel == type) {
      _toolsAnchor.dismiss();
      // 关闭面板
      _intendedPanel = EditorPanelType.none;
      if (_isDesktop) {
        _panelController.updatePanelType(
          ChatBottomPanelType.none,
          forceHandleFocus: ChatBottomHandleFocus.none,
        );
        _focusNode.requestFocus();
      } else {
        _updateReadOnly(false);
        _panelController.updatePanelType(ChatBottomPanelType.keyboard);
      }
    } else {
      // 打开（或从另一个面板切换到）目标面板
      _cancelKeyboardReturnTimeout();
      _intendedPanel = type;
      if (!_isDesktop) {
        // 键盘回升过渡期再次切回表情时复用已有锁高，避免被半程键盘高度覆盖而下跳。
        final previousLock =
            _returningToKeyboard ? _lockedEmojiPanelHeight : null;
        _keyboardHeightTracker.cancelPending();
        _lockedEmojiPanelHeight = previousLock ?? _resolveCurrentPanelHeight();
        setState(() {
          _returningToKeyboard = false;
          _readOnly = true;
        });
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _intendedPanel != type) return;
        _panelController.updatePanelType(
          ChatBottomPanelType.other,
          data: type,
          forceHandleFocus: ChatBottomHandleFocus.requestFocus,
        );
      });
      _toolsAnchor.dismiss();
    }
  }

  /// 更新 readOnly 状态
  void _updateReadOnly(bool value) {
    if (_readOnly != value) {
      setState(() => _readOnly = value);
    }
  }

  /// 点击文末留白时复用已有空行，右键只定位到文末。
  void _onBlankAreaTap({bool continueWriting = true}) {
    if (_toolsAnchor.presenting) {
      _toolsAnchor.collapse();
      resumeEditing();
    }
    if (_readOnly) {
      _intendedPanel = EditorPanelType.none;
      _updateReadOnly(false);
      _panelController.updatePanelType(ChatBottomPanelType.keyboard);
    }
    _focusNode.requestFocus();
    final text = widget.controller.text;
    if (continueWriting &&
        text.substring(text.lastIndexOf('\n') + 1).trim().isNotEmpty) {
      // 这是在列表等内容后另起空行，不触发键入回车时的列表续写。
      _previousText = '$text\n';
      widget.controller.value = TextEditingValue(
        text: _previousText,
        selection: TextSelection.collapsed(offset: _previousText.length),
      );
    } else {
      widget.controller.selection = TextSelection.collapsed(offset: text.length);
    }
    _scrollToCursor();
  }

  EditableTextState? get _bodyEditable =>
      _focusNode.context?.findAncestorStateOfType<EditableTextState>();

  void _prepareSecondaryTap(Offset position) {
    final editable = _bodyEditable;
    if (editable == null) return;
    if (defaultTargetPlatform == TargetPlatform.macOS) {
      // 程序设置的选区可能尚未创建原生选区浮层，首次右键时补开菜单。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !editable.mounted || !_focusNode.hasPrimaryFocus ||
            _contextMenuKey.currentContext != null ||
            editable.renderEditable.lastSecondaryTapDownPosition == null) {
          return;
        }
        editable.toggleToolbar();
      });
      WidgetsBinding.instance.scheduleFrame();
      return;
    }
    final selection = widget.controller.selection;
    final hit = editable.renderEditable.getPositionForPoint(position);
    if (!selection.isValid || hit.offset < selection.start || hit.offset > selection.end) {
      widget.controller.selection = TextSelection.fromPosition(hit);
    }
  }

  void _onBlankAreaSecondaryTap(TapUpDetails details) {
    _onBlankAreaTap(continueWriting: false);
    final editable = _bodyEditable;
    if (editable == null) return;
    editable.renderEditable.handleSecondaryTapDown(
      TapDownDetails(globalPosition: details.globalPosition),
    );
    editable.hideToolbar();
    editable.toggleToolbar();
  }

  void _moveCursorVertical(int direction, {required bool extend}) {
    final selection = widget.controller.selection;
    final root = _bodyFieldKey.currentContext?.findRenderObject();
    if (!selection.isValid || root == null) return;
    RenderEditable? editable;
    void visit(RenderObject object) {
      if (object is RenderEditable) {
        editable = object;
      } else {
        object.visitChildren(visit);
      }
    }

    visit(root);
    final render = editable;
    if (render == null) return;
    final caret = render.getLocalRectForCaret(selection.extent);
    final position = render.getPositionForPoint(
      render.localToGlobal(
        caret.center + Offset(0, direction * render.preferredLineHeight),
      ),
    );
    widget.controller.selection = extend
        ? selection.copyWith(extentOffset: position.offset)
        : TextSelection.collapsed(offset: position.offset);
    _scrollToCursor();
  }

  double _floatingInset = 0;
  double _floatingViewportHeight = 0;

  void _updateFloatingInset(double value, double viewportHeight) {
    if (_floatingInset == value && _floatingViewportHeight == viewportHeight) {
      return;
    }
    _floatingInset = value;
    _floatingViewportHeight = viewportHeight;
    if (_focusNode.hasFocus) _scrollToCursor();
  }

  /// 滚动到光标位置(视口内 no-op,越界才滚)。
  /// [animated] 默认 false:文本变化的同一帧里 EditableText 自身的
  /// showCaretOnScreen 会开启滚动活动,animateTo 的动画会被它同帧
  /// 取代而失效 —— 打字跟随必须 jumpTo(每次只差一行高,无感);
  /// 表情面板展开路径(延迟 200ms 后调用,无同帧竞争)传 true 平滑滚。
  void _scrollToCursor({bool animated = false}) {
    if (!mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;

      final selection = widget.controller.selection;
      if (!selection.isValid) return;

      // 只在正文 TextField 子树内找 RenderEditable(见 _bodyFieldKey)。
      final renderObject = _bodyFieldKey.currentContext?.findRenderObject();
      if (renderObject == null) return;

      RenderEditable? editable;
      void find(RenderObject obj) {
        if (editable != null) return;
        if (obj is RenderEditable) {
          editable = obj;
        } else {
          obj.visitChildren(find);
        }
      }

      renderObject.visitChildren(find);

      if (editable == null) return;

      final caretLocal = editable!.getLocalRectForCaret(
        TextPosition(offset: selection.baseOffset),
      );

      final position = _scrollController.position;
      // 外滚结构:caret 是 RenderEditable 局部坐标,TextField 上方还有
      // header sliver —— 经全局坐标换算到滚动 viewport 局部
      // (0=视口顶部,viewportDimension=视口底部)再判越界。
      final viewportBox = position.context.storageContext.findRenderObject();
      if (viewportBox is! RenderBox || !viewportBox.attached) return;
      final topLeftGlobal = editable!.localToGlobal(caretLocal.topLeft);
      final caretTop = viewportBox.globalToLocal(topLeftGlobal).dy;
      final caretBottom = caretTop + caretLocal.height;

      double? target;
      final visibleTop = ComposerChromeScope.topInsetOf(context);
      final visibleBottom = position.viewportDimension - _floatingInset;
      if (visibleBottom <= visibleTop) return;
      // 和富文本一样扣除上下遮挡；空间紧张时先保住光标，再留滚动余量。
      final margin = min(
        24.0,
        max(0.0, (visibleBottom - visibleTop - caretLocal.height) / 2),
      );
      if (caretBottom > visibleBottom - margin) {
        // 光标在视口下方，需要向下滚
        target = position.pixels + caretBottom - visibleBottom + margin;
      } else if (caretTop < visibleTop + margin) {
        // 光标在视口上方，需要向上滚
        target = position.pixels + caretTop - visibleTop - margin;
      }

      if (target != null) {
        final clamped = target.clamp(0.0, position.maxScrollExtent);
        if (animated) {
          _scrollController.animateTo(
            clamped,
            duration: const Duration(milliseconds: 150),
            curve: Curves.easeOut,
          );
        } else {
          _scrollController.jumpTo(clamped);
        }
      }
    });
  }

  /// 请求焦点
  void requestFocus() {
    _focusNode.requestFocus();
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

  /// 当前是否显示表情面板
  bool get showEmojiPanel => _isDesktop
      ? (_emojiPopover?.isOpen ?? false)
      : _intendedPanel == EditorPanelType.emoji;

  void _applyPanguSpacing() {
    if (_isApplyingPangu) return;
    final currentText = widget.controller.text;
    final selection = widget.controller.selection;
    if (currentText.isEmpty || !selection.isValid) return;
    // 有范围选中时不处理，避免破坏工具栏插入占位符后的选中状态
    if (!selection.isCollapsed) return;
    if (widget.controller.value.composing.isValid &&
        !widget.controller.value.composing.isCollapsed) {
      return;
    }

    final spacedText = _pangu.spacingText(currentText);
    if (spacedText == currentText) return;

    _isApplyingPangu = true;
    final cursor = selection.start.clamp(0, currentText.length);
    final prefix = currentText.substring(0, cursor);
    final newCursor = _pangu.spacingText(prefix).length;
    final clampedCursor = newCursor.clamp(0, spacedText.length);
    widget.controller.value = TextEditingValue(
      text: spacedText,
      selection: TextSelection.collapsed(offset: clampedCursor),
    );
    _previousText = spacedText;
    _isApplyingPangu = false;
  }

  /// 尝试将剪贴板纯文本以 paste-to-link 套用至当前非折叠选区。
  /// 若 [fallbackPlainPaste] 为 true，未命中 URL 规则时按普通文本替换当前选区。
  Future<bool> _pasteTextOverSelection({bool fallbackPlainPaste = false}) async {
    final value = widget.controller.value;
    final selection = value.selection;
    if (!selection.isValid || selection.isCollapsed) return false;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return false;
    final pasted = data?.text;
    if (pasted == null || pasted.isEmpty) return false;
    final current = widget.controller.value;
    if (current != value) return false;
    final wrapped = tryWrapSelectionWithUrl(current, pasted);
    if (wrapped != null) {
      final nextText = current.text.replaceRange(
        selection.start,
        selection.end,
        wrapped,
      );
      widget.controller.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(
          offset: selection.start + wrapped.length,
        ),
      );
      return true;
    }
    if (fallbackPlainPaste) {
      final nextText = current.text.replaceRange(
        selection.start,
        selection.end,
        pasted,
      );
      widget.controller.value = TextEditingValue(
        text: nextText,
        selection: TextSelection.collapsed(
          offset: selection.start + pasted.length,
        ),
      );
      return true;
    }
    return false;
  }

  /// 自定义粘贴回调：优先粘贴图片，其次对非空选区尝试 paste-to-link，否则回退文本粘贴
  void _handleCustomPaste(EditableTextState editableTextState) async {
    editableTextState.hideToolbar();

    final handled = await _toolbarKey.currentState?.pasteImageFromClipboard();
    if (!mounted || handled == true) return;
    if (await _pasteTextOverSelection()) return;
    if (!mounted) return;
    // 无图片且未触发 paste-to-link，回退到默认文本粘贴
    editableTextState.pasteText(SelectionChangedCause.toolbar);
  }

  bool get _hasLocalEscapeTarget =>
      _completion.showing ||
      _toolsAnchor.presenting ||
      (_emojiPopover?.isOpen ?? false) ||
      _intendedPanel == EditorPanelType.emoji;

  KeyEventResult _handleSourceKeyEvent(FocusNode _, KeyEvent event) {
    if (_completion.handleKey(event)) return KeyEventResult.handled;
    if (event is! KeyDownEvent) return KeyEventResult.ignored;

    // 局部 Escape：优先关闭展开的工具抽屉或表情弹层
    if (event.logicalKey == LogicalKeyboardKey.escape && _hasLocalEscapeTarget) {
      if (_toolsAnchor.presenting) {
        _toolsAnchor.collapse();
        resumeEditing();
        return KeyEventResult.handled;
      }
      if (_emojiPopover?.isOpen ?? false) {
        _emojiPopover!.hide();
        resumeEditing();
        return KeyEventResult.handled;
      }
      if (_intendedPanel == EditorPanelType.emoji) {
        resumeEditing();
        return KeyEventResult.handled;
      }
    }

    // 桌面端选区粘贴：拦截 Cmd/Ctrl+V 触发源码 paste-to-link
    final isMac = defaultTargetPlatform == TargetPlatform.macOS;
    final hw = HardwareKeyboard.instance;
    final primary = isMac
        ? hw.isMetaPressed && !hw.isControlPressed
        : hw.isControlPressed && !hw.isMetaPressed;
    if (!_readOnly &&
        event.logicalKey == LogicalKeyboardKey.keyV &&
        primary &&
        !hw.isShiftPressed &&
        !hw.isAltPressed &&
        widget.controller.selection.isValid &&
        !widget.controller.selection.isCollapsed) {
      unawaited(_handleShortcutPasteOverSelection());
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  Future<void> _handleShortcutPasteOverSelection() async {
    // 剪贴板为图片时交由 MarkdownToolbar 的硬件贴图链路处理，不重复触发也不动文本。
    try {
      if (await MarkdownToolbarState.clipboardHasImage()) return;
    } catch (_) {}
    if (!mounted) return;
    await _pasteTextOverSelection(fallbackPlainPaste: true);
  }

  /// 自定义上下文菜单：替换粘贴按钮以支持图片粘贴
  Widget _buildContextMenu(
    BuildContext context,
    EditableTextState editableTextState,
  ) {
    final toolbar = _toolbarKey.currentState;
    if (_isDesktop && toolbar != null && !_readOnly) {
      final value = editableTextState.textEditingValue;
      const cause = SelectionChangedCause.toolbar;
      return ComposerTextContextMenu(
        key: _contextMenuKey,
        position: editableTextState.contextMenuAnchors.primaryAnchor,
        actions: _buildToolActions(toolbar, (action) {
          if (!mounted || !toolbar.mounted) return;
          resumeEditing();
          action();
        }),
        hasSelection: value.selection.isValid && !value.selection.isCollapsed,
        canSelectAll: value.text.isNotEmpty,
        cut: () => editableTextState.cutSelection(cause),
        copy: () => editableTextState.copySelection(cause),
        paste: () => _handleCustomPaste(editableTextState),
        pastePlainText: toolbar.pastePlainTextFromClipboard,
        selectAll: () => editableTextState.selectAll(cause),
        dismiss: editableTextState.hideToolbar,
      );
    }
    final items = editableTextState.contextMenuButtonItems.toList();

    // 找到粘贴按钮并替换
    final pasteIndex = items.indexWhere(
      (item) => item.type == ContextMenuButtonType.paste,
    );
    if (pasteIndex != -1) {
      final originalPaste = items[pasteIndex];
      items[pasteIndex] = ContextMenuButtonItem(
        label: originalPaste.label,
        type: ContextMenuButtonType.paste,
        onPressed: () => _handleCustomPaste(editableTextState),
      );
    }

    // 默认列表无粘贴按钮（剪贴板只有图片时），异步检查并补充
    if (pasteIndex == -1) {
      return FutureBuilder<bool>(
        future: MarkdownToolbarState.clipboardHasImage(),
        builder: (context, snapshot) {
          final hasImage = snapshot.data ?? false;
          final finalItems = hasImage
              ? [
                  ...items,
                  ContextMenuButtonItem(
                    label: S.current.common_paste,
                    type: ContextMenuButtonType.paste,
                    onPressed: () => _handleCustomPaste(editableTextState),
                  ),
                ]
              : items;
          return FluxSelectionToolbar.editableText(
            state: editableTextState,
            buttonItems: finalItems,
          );
        },
      );
    }

    return FluxSelectionToolbar.editableText(
      state: editableTextState,
      buttonItems: items,
    );
  }

  /// 处理 Android 输入法直接粘贴的图片内容
  Future<void> _handleContentInserted(KeyboardInsertedContent content) async {
    if (!content.hasData) return;
    final data = content.data;
    if (data == null || data.isEmpty) return;

    final ext = content.mimeType.split('/').last;
    final fileName = 'ime_paste_${DateTime.now().millisecondsSinceEpoch}.$ext';
    if (!mounted) return;
    await _toolbarKey.currentState?.uploadImageFromBytes(
      bytes: data,
      fileName: fileName,
    );
  }

  /// 构建文本编辑器（可选包含 @提及自动补全）
  Widget _buildTextEditor() {
    final textField = FluxTextField(
      key: _bodyFieldKey,
      inputFormatters: [
        _completion,
        if (composerToolAvailable(context, 'checklist'))
          const SourceTaskFormatter(),
      ],
      controller: widget.controller,
      focusNode: _focusNode,
      autofocus: widget.autofocus,
      undoController: _undoController,
      onTap: () {
        if (!_isDesktop) ComposerChromeScope.maybeOf(context)?.beginInput();
      },
      onChanged: (_) {
        _completion.update(context, widget.controller, _focusNode);
        if (!_isDesktop) ComposerChromeScope.maybeOf(context)?.beginInput();
      },
      readOnly: _readOnly,
      showCursor: true,
      // 外滚结构:TextField 自身不滚(maxLines:null 全内容展开),
      // 滚动由外层 CustomScrollView 承担 —— header(标题/元数据)
      // 才能与正文同滚。光标跟随由 _scrollToCursor 补(外滚后
      // EditableText 的 showCaretOnScreen 只作用于内部零高滚动区)。
      // expands 语义改由外层 Expanded 空白点击区提供(见 build)。
      maxLines: null,
      minLines: widget.expands ? null : widget.minLines,
      textAlignVertical: TextAlignVertical.top,
      keyboardType: TextInputType.multiline,
      contextMenuBuilder: _buildContextMenu,
      contentInsertionConfiguration: ContentInsertionConfiguration(
        allowedMimeTypes: const [
          'image/png',
          'image/jpeg',
          'image/gif',
          'image/webp',
        ],
        onContentInserted: _handleContentInserted,
      ),
      decoration: FluxInputDecoration(
        hintText: widget.hintText.isEmpty
            ? S.current.editor_hintText
            : widget.hintText,
        filled: false,
        isDense: true,
        contentPadding: const EdgeInsets.symmetric(vertical: 12),
      ).withoutBorder(),
    );

    // 标记触点落于 TextField 内，由外层正文 Listener 按 touchSlop 统一区分轻点与滑动。
    final wrappedField = Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (_) {
        if (_bodyPointerId == null) _bodyPointerInTextField = true;
      },
      // 桌面端格式化快捷键(Cmd/Ctrl+B/I/E/K 等,对齐 Discourse
      // composer;事实源 composer_shortcuts.dart):焦点在 TextField
      // 内时沿焦点链先命中本层,复用工具栏既有格式化 API。
      // 这些组合键均不在 DefaultTextEditingShortcuts 内,无冲突。
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _handleSourceKeyEvent,
        child: _isDesktop
            ? CallbackShortcuts(
                bindings: {
                  for (final spec in buildComposerShortcutSpecs())
                    if (spec.sourceAction case final action?
                        when composerToolsById[spec.toolId]?.visible(context) ??
                            true)
                      spec.activator: () {
                        final toolbar = _toolbarKey.currentState;
                        if (toolbar != null) action(toolbar);
                      },
                },
                child: textField,
              )
            : textField,
      ),
    );

    // 如果提供了 mentionDataSource，则包裹 MentionAutocomplete
    final editorField = widget.mentionDataSource != null
        ? MentionAutocomplete(
            controller: widget.controller,
            focusNode: _focusNode,
            dataSource: widget.mentionDataSource!,
            child: wrappedField,
          )
        : wrappedField;

    return LocalEscapeGuard(
      canHandle: () => _hasLocalEscapeTarget,
      child: editorField,
    );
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
    // EmojiStickerPanel 只创建一次(见 _emojiPanelChild 注释);
    // 高度变化只影响外层 SizedBox,不触达 grid 子树。
    _emojiPanelChild ??= EmojiStickerPanel(
      // 桌面悬浮弹层:搜索走内联视图,布局按小窗收紧;
      // 面板内开 Navigator 层 sheet(表情包市场)前先收弹层
      inlineSearch: _isDesktop,
      compact: _isDesktop,
      onDismissRequested: _isDesktop ? () => _emojiPopover?.hide() : null,
      onEmojiSelected: (emoji) {
        // 确保编辑器有焦点（搜索弹窗关闭后焦点可能丢失）
        if (!_focusNode.hasFocus) {
          _focusNode.requestFocus();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _toolbarKey.currentState?.insertText(':${emoji.name}:');
          });
        } else {
          _toolbarKey.currentState?.insertText(':${emoji.name}:');
        }
      },
      onStickerSelected: (markdown) {
        if (!_focusNode.hasFocus) {
          _focusNode.requestFocus();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            _toolbarKey.currentState?.insertText(markdown);
          });
        } else {
          _toolbarKey.currentState?.insertText(markdown);
        }
      },
      onBackspace: () {
        final controller = widget.controller;
        final task = composerToolAvailable(context, 'checklist')
            ? deleteSourceTaskPrefix(controller.value)
            : null;
        if (task != null) {
          controller.value = task;
        } else {
          deleteBackwardWithEmojiShortcodes(controller);
        }
      },
    );
    return _emojiPanelChild!;
  }

  /// 构建表情面板，高度与键盘一致
  Widget _buildEmojiPanel() {
    // TextFieldTapRegion 防止点击表情面板时 TextField 失焦
    return TextFieldTapRegion(
      child: SizedBox(height: _panelHeight, child: _ensureEmojiPanelChild()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);

    return ComposerEditorLayout(
      onResumeKeyboard: resumeEditing,
      onInteractiveKeyboardChanged: _onInteractiveKeyboardChanged,
      customPanelVisible: showEmojiPanel,
      heldKeyboardHeight: _effectiveHeldKeyboardHeight,
      extraToolbarHeight: widget.toolbarBanner != null
          ? ComposerWorkbench.bannerOccupiedHeight
          : 0,
      bodyBuilder: (context, bottomInset, viewportHeight) {
        _updateFloatingInset(bottomInset, viewportHeight);
        return Stack(
          children: [
            Positioned.fill(
              child: ComposerPreviewPane(
                previewing: _isPreview && widget.onTogglePreview == null,
                editor: ComposerBodyTransitionViewport(
                  headerKey: widget.header != null ? _headerKey : null,
                  child: CustomScrollView(
                    controller: _scrollController,
                    slivers: [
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
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: TapRegion(
                          groupId: _toolsAnchor,
                          child: Listener(
                            behavior: HitTestBehavior.translucent,
                            onPointerDown: _onBodyPointerDown,
                            onPointerMove: _onBodyPointerMove,
                            onPointerCancel: _onBodyPointerCancel,
                            onPointerUp: _onBodyPointerUp,
                            child: Padding(
                              padding: EdgeInsets.only(bottom: bottomInset),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  ComposerBodyTransitionContent(
                                    child: ComposerReadingPadding(
                                      child: _buildTextEditor(),
                                    ),
                                  ),
                                  // 文末留白点击续写。包
                                  // TextFieldTapRegion 防 TextField 的 onTapOutside
                                  // 先收键盘再由我们重新聚焦(闪一下)；外层 TapRegion
                                  // 共享 _toolsAnchor 防止与工具抽屉 onTapOutside 同帧互殴。
                                  Expanded(
                                    child: TextFieldTapRegion(
                                      child: MouseRegion(
                                        cursor: SystemMouseCursors.text,
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onTap: _onBlankAreaTap,
                                          onSecondaryTapUp: _isDesktop
                                              ? _onBlankAreaSecondaryTap
                                              : null,
                                          child: const SizedBox(
                                            height: FluxSpacing.touchTarget,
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
                    ],
                  ),
                ),
                preview: SingleChildScrollView(
                  padding: EdgeInsets.only(bottom: bottomInset),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.header != null) widget.header!,
                      ComposerReadingPadding(
                        vertical: const EdgeInsets.symmetric(vertical: 16),
                        child: widget.controller.text.isEmpty
                            ? Text(
                                S.current.editor_noContent,
                                style: TextStyle(
                                  color: theme.colorScheme.onSurfaceVariant,
                                ),
                              )
                            : MarkdownBody(
                                data: widget.controller.text,
                                calendarController: widget.controller,
                                // 预览里可缩放图(上传图)的 100/75/50 胶囊:
                                // 官方同款正则改 raw 的 `, N%` 后缀,预览随
                                // controller 变更自动重 cook。
                                onImageScaleChanged: (image, scale) {
                                  final next = applyImageScaleToRaw(
                                    widget.controller.text,
                                    image,
                                    scale,
                                  );
                                  if (next != null) {
                                    widget.controller.text = next;
                                    setState(() {});
                                  }
                                },
                              ),
                      ),
                    ],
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
      toolbar: TextFieldTapRegion(
        child: MarkdownToolbar(
          key: _toolbarKey,
          topBanner: widget.toolbarBanner,
          metaBar: _isDesktop ? null : widget.metaBar,
          controller: widget.controller,
          focusNode: _focusNode,
          undoController: _undoController,
          onResumeEditing: resumeEditing,
          onMoveCursorVertical: _moveCursorVertical,
          showPreviewButton: widget.showPreviewButton,
          isPreview: _isPreview,
          onTogglePreview: _togglePreview,
          onSwitchToRich: widget.onSwitchToRich,
          onApplyPangu: _applyPanguSpacing,
          showPanguButton: !ref.watch(preferencesProvider).autoPanguSpacing,
          onToggleEmoji: () => _togglePanel(EditorPanelType.emoji),
          isEmojiPanelVisible: showEmojiPanel,
          // 桌面端表情按钮由弹层锚点包裹(跟随定位 + toggle 无闪烁)
          emojiPopover: _emojiPopover,
          // 桌面更多工具使用锚定弹层；常用工具按用户固定列表显示。
          onToggleTools: showTools,
          onQuickSearch: showQuickPanel,
          onResetPinned: () {
            ref
                .read(preferencesProvider.notifier)
                .setEditorToolbarTools(kDefaultSourceVisibleTools);
            _toolsAnchor.updatePinnedIds(
              kDefaultSourceVisibleTools,
              regroup: true,
            );
          },
          toolsAnchor: _toolsAnchor,
          isToolsPanelVisible: _toolsOpen,
          // 移动端中部只显示用户自定义的外显工具（按偏好选择）
          visibleToolIds: ref.watch(preferencesProvider).editorToolbarTools,
        ),
      ),
      panel: ChatBottomPanelContainer<EditorPanelType>(
        controller: _panelController,
        inputFocusNode: _focusNode,
        // 外壳默认纯白,深色主题过渡帧闪白(聊天面板同坑同修)
        panelBgColor: FluxTheme.of(context).colorScheme.surface,
        otherPanelWidget: (type) {
          switch (type) {
            case EditorPanelType.emoji:
              return _buildEmojiPanel();
            default:
              return const SizedBox.shrink();
          }
        },
        onPanelTypeChange: (panelType, data) {
          EditorPanelType newType;
          switch (panelType) {
            case ChatBottomPanelType.none:
              ComposerChromeScope.maybeOf(context)?.endInput();
              newType = EditorPanelType.none;
            case ChatBottomPanelType.keyboard:
              newType = EditorPanelType.keyboard;
            case ChatBottomPanelType.other:
              newType = data ?? EditorPanelType.none;
          }

          // 自定义面板应保持打开时（如搜索弹窗导致的焦点变化），忽略其他状态请求
          if (_intendedPanel != EditorPanelType.none &&
              newType != _intendedPanel) {
            return;
          }

          bool isCustomPanel(EditorPanelType type) =>
              type == EditorPanelType.emoji;

          final wasCustom = isCustomPanel(_currentPanelType);
          final wasNone = _currentPanelType == EditorPanelType.none;
          final isCustom = isCustomPanel(newType);

          setState(() {
            // 表情切回键盘时同步锁住面板与外层工具岛高度，直到真实键盘接上或超时。
            if (newType != EditorPanelType.keyboard) {
              _cancelKeyboardReturnTimeout();
              _returningToKeyboard = false;
              if (newType == EditorPanelType.none) {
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
            _currentPanelType = newType;
          });

          if (wasCustom != isCustom) {
            _panelScrollTimer?.cancel();
            _panelScrollTimer = null;
            widget.onEmojiPanelChanged?.call(isCustom);
            // 面板展开后，等 AnimatedSize 动画（200ms）结束再滚动到光标位置
            if (isCustom && wasNone) {
              _panelScrollTimer = Timer(const Duration(milliseconds: 200), () {
                _panelScrollTimer = null;
                if (!mounted || _intendedPanel == EditorPanelType.none) return;
                _scrollToCursor(animated: true);
              });
            }
          }
        },
        // 自定义面板容器：键盘和自定义面板等高，切换时工具栏位置不变
        customPanelContainer: (panelType, data) {
          // 自定义面板应保持打开时，无论 panelType 如何变化都继续显示该面板
          if (_intendedPanel != EditorPanelType.none &&
              panelType != ChatBottomPanelType.other) {
            return ColoredBox(
              color: theme.colorScheme.surface,
              child: _buildEmojiPanel(),
            );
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
              if (data == EditorPanelType.emoji) {
                return ColoredBox(
                  color: theme.colorScheme.surface,
                  child: _buildEmojiPanel(),
                );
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
