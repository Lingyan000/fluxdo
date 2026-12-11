import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/physics.dart';
import 'package:material_ui/material_ui.dart';

import '../../utils/platform_utils.dart';
import 'composer_island.dart';
import 'composer_tools_anchor.dart';
import '../../l10n/s.dart';
import 'composer_chrome.dart';
import 'composer_keyboard_dismiss.dart';
import 'composer_input_handoff.dart';
import 'composer_tools_panel.dart';

import 'package:flutter/services.dart';

import 'composer_tool_style.dart';
import 'composer_desktop_layout.dart';
import 'composer_switch_fade.dart';

/// 同一个工具岛：展开只增加内部工具区高度，保留原有外壳与底栏。
class ComposerWorkbench extends StatefulWidget {
  const ComposerWorkbench({
    super.key,
    this.topBanner,
    this.metadata,
    required this.controls,
    required this.tools,
    this.showFormatting = true,
    this.toolsAnchor,
    this.onExpandTools,
  });

  /// 工具岛顶部一体化内嵌横幅（如草稿恢复提示行），与工具岛共用玻璃外壳与圆角；
  /// 工具抽屉展开时平滑收起让出空间。
  final Widget? topBanner;
  final Widget? metadata;
  final List<Widget> controls;
  final Widget tools;

  /// 只有独立预览页省略格式行；编辑工具不依赖焦点或软键盘状态。
  final bool showFormatting;
  final ComposerToolsAnchor? toolsAnchor;
  final VoidCallback? onExpandTools;

  static const double _rowDividerHeight = 1.0;

  /// 工具岛上方独立悬浮横幅的推荐行高与间距（用于联动抬升正文底部留白与字数提示）。
  static const double bannerRowHeight = 58.0;
  static const double bannerGap = 8.0;
  static const double bannerOccupiedHeight = bannerRowHeight + bannerGap;

  /// 移动端第一行（分类/标签/回复上下文 + 编辑控制）行高。
  /// 无 [metadata] 时收紧为紧凑控制行高，避免回复页顶部留出大片空白。
  static double contextRowHeight(
    BuildContext context, {
    bool hasMetadata = true,
  }) => hasMetadata
      ? math.max(38, MediaQuery.textScalerOf(context).scale(14) + 18)
      : 32.0;

  /// 格式工具行高（桌面端单行、移动端第二行）。
  static double rowHeight(BuildContext context) => PlatformUtils.isDesktop
      ? math.max(42, MediaQuery.textScalerOf(context).scale(14) + 20)
      : math.max(44, MediaQuery.textScalerOf(context).scale(14) + 22);

  static double occupiedHeight(BuildContext context, {bool docked = false}) {
    final formatRow = rowHeight(context);
    final gap = docked ? 0.0 : kComposerIslandBottomGap;
    return (PlatformUtils.isDesktop
            ? formatRow + 4
            : contextRowHeight(context) +
                  _rowDividerHeight +
                  formatRow +
                  ComposerToolsHandle.height) +
        8 +
        gap;
  }

  @override
  State<ComposerWorkbench> createState() => _ComposerWorkbenchState();
}

class _ComposerWorkbenchState extends State<ComposerWorkbench>
    with TickerProviderStateMixin {
  late final _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 280),
    reverseDuration: const Duration(milliseconds: 200),
  );
  late final _visualAnimation = AnimationController(vsync: this);
  late final _toolAnimation = _ToolTransitionAnimation(
    _visualAnimation,
    () => _animation.isAnimating || _dragging,
    () => _animation.status == AnimationStatus.reverse
        ? AnimationStatus.reverse
        : AnimationStatus.forward,
  );
  ComposerInputHandoff? _input;
  final _focus = FocusNode();
  bool _dragging = false;
  ComposerKeyboardDismissController? _keyboardGesture;
  bool _dragWasExpanded = false;
  bool _expandedByDrag = false;
  bool _keyboardAppearedDuringDrag = false;
  final _bannerKey = GlobalKey();
  double _expansionHeight = 400;
  double _gestureExtent = 400;
  double? _lastDragY;
  LocalHistoryEntry? _history;
  bool _presenting = false;
  Widget? _expandedTools;

  @override
  void initState() {
    super.initState();
    widget.toolsAnchor?.addListener(_changed);
    _animation.addStatusListener(_status);
    _animation.addListener(_moveInput);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final viewport = context
        .dependOnInheritedWidgetOfExactType<_WorkbenchViewport>();
    _input = viewport?.input;
    final currentKeyboardInset = viewport?.keyboardInset ?? 0.0;
    final safeBottom = MediaQuery.viewPaddingOf(context).bottom;
    final previousInset = _lastObservedKeyboardInset;
    _lastObservedKeyboardInset = currentKeyboardInset;
    final anchor = widget.toolsAnchor;
    // 工具抽屉处于呈现态（非搜索、非保键盘面板）期间收到软键盘从关闭跃迁到打开：
    // - 拖拽进行中：记录本次跃迁，松手/取消确立展开后压制迟到键盘，防止丢失跃迁叠高；
    // - 展开交接动画尚未完成时：视为先前请求的迟到键盘，压制键盘而非撤销刚点的展开；
    // - 稳定展开态下：自动收起工具抽屉，避免二者叠高挤爆界面。
    final keyboardRose =
        previousInset != null &&
        previousInset <= safeBottom &&
        currentKeyboardInset > safeBottom;
    if (currentKeyboardInset <= safeBottom) {
      _keyboardAppearedDuringDrag = false;
    } else if (!PlatformUtils.isDesktop &&
        keyboardRose &&
        _presenting &&
        anchor != null &&
        !anchor.searching &&
        !anchor.preservesKeyboard) {
      if (_dragging) {
        _keyboardAppearedDuringDrag = true;
      } else if (anchor.expanded) {
        if (!_animation.isCompleted) {
          if (!(_input?.keyboard.active ?? false)) {
            unawaited(
              SystemChannels.textInput.invokeMethod<void>('TextInput.hide'),
            );
          }
        } else {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted ||
                !_presenting ||
                _dragging ||
                !_animation.isCompleted) {
              return;
            }
            final currentAnchor = widget.toolsAnchor;
            if (currentAnchor != null &&
                currentAnchor.expanded &&
                !currentAnchor.searching &&
                !currentAnchor.preservesKeyboard &&
                MediaQuery.viewInsetsOf(context).bottom >
                    MediaQuery.viewPaddingOf(context).bottom) {
              currentAnchor.collapse();
            }
          });
        }
      }
    }
  }

  void _moveInput() {
    if (_presenting && _input?.active == true) {
      _input!.update(_animation.value, dragging: _dragging);
    }
  }

  KeyEvent? _lastHandledEscapeEvent;

  bool _handleEscape(KeyEvent event) {
    if (!_presenting ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        identical(_lastHandledEscapeEvent, event)) {
      return false;
    }
    _lastHandledEscapeEvent = event;
    if (widget.toolsAnchor?.searching == true) {
      widget.toolsAnchor?.setSearching(false);
      return true;
    }
    widget.toolsAnchor?.collapse();
    return true;
  }

  KeyEventResult _onFocusKeyEvent(FocusNode node, KeyEvent event) {
    if (ModalRoute.of(context)?.isCurrent != true) {
      return KeyEventResult.ignored;
    }
    return _handleEscape(event)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  bool _onHardwareKey(KeyEvent event) {
    if (ModalRoute.of(context)?.isCurrent != true) return false;
    return _handleEscape(event);
  }

  bool _lastExpanded = false;
  bool _lastRestoreInput = true;
  bool _lastSearching = false;
  double? _lastObservedKeyboardInset;

  @override
  void didUpdateWidget(covariant ComposerWorkbench oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.toolsAnchor != widget.toolsAnchor) {
      oldWidget.toolsAnchor?.removeListener(_changed);
      widget.toolsAnchor?.addListener(_changed);
    }
  }

  void _changed() {
    final anchor = widget.toolsAnchor!;
    if (anchor.expanded && !_presenting) {
      _presenting = true;
      _lastExpanded = true;
      _lastRestoreInput = anchor.restoreInput;
      _lastSearching = anchor.searching;
      _expandedByDrag = _dragging;
      if (!PlatformUtils.isDesktop && !anchor.preservesKeyboard) {
        final viewport = context
            .dependOnInheritedWidgetOfExactType<_WorkbenchViewport>();
        final panelHeight = viewport?.panelHeight ?? 0;
        // 浮动键盘、外接键盘或尚未输入时没有底部输入区可接管。
        // 此时直接展开工具，也不在收起时额外请求软键盘。
        if (panelHeight > MediaQuery.viewPaddingOf(context).bottom) {
          _input?.begin(View.of(context), panelHeight);
        }
      }
      _expandedTools =
          anchor.contextPanel ??
          ComposerExpandedTools(
            anchor: anchor,
            showBottomDivider: !PlatformUtils.isDesktop,
            onCollapseStart: PlatformUtils.isDesktop ? null : _startDrag,
            onCollapseUpdate: PlatformUtils.isDesktop ? null : _dragFromPanel,
            onCollapseEnd: PlatformUtils.isDesktop ? null : _endDrag,
            onCollapseCancel: PlatformUtils.isDesktop ? null : _cancelDrag,
          );
      anchor.animation = _toolAnimation;
      _history = LocalHistoryEntry(
        impliesAppBarDismissal: false,
        onRemove: () {
          final fromSystem = _history != null;
          _history = null;
          if (fromSystem) anchor.dismiss();
        },
      );
      ModalRoute.of(context)?.addLocalHistoryEntry(_history!);
      setState(() {});
      if (!_dragging) _settle(true);
      if (!_dragging && PlatformUtils.isDesktop) _focus.requestFocus();
    } else if (_presenting) {
      // 仅在展开/收起目标或收起后的恢复意图发生变化时才触发 _settle，
      // 避免搜索输入、自定义勾选等通知重复向系统发送 TextInput.hide 把搜索键盘收起。
      final expansionChanged =
          anchor.expanded != _lastExpanded ||
          (!anchor.expanded && anchor.restoreInput != _lastRestoreInput);
      final exitedSearch = _lastSearching && !anchor.searching;
      _lastExpanded = anchor.expanded;
      _lastRestoreInput = anchor.restoreInput;
      _lastSearching = anchor.searching;
      if (expansionChanged && !anchor.expanded) {
        _expandedByDrag = false;
      }
      if (exitedSearch &&
          anchor.expanded &&
          !PlatformUtils.isDesktop &&
          !anchor.hasActiveSearchInput) {
        unawaited(
          SystemChannels.textInput.invokeMethod<void>('TextInput.hide'),
        );
      }
      if (!_dragging && expansionChanged) _settle(anchor.expanded);
      if (mounted) setState(() {});
    } else if (mounted) {
      setState(() {});
    }
  }

  void _status(AnimationStatus status) {
    if (!_dragging &&
        (status == AnimationStatus.completed ||
            status == AnimationStatus.dismissed)) {
      _input?.reachedTarget(status == AnimationStatus.completed);
    }
    if (status != AnimationStatus.dismissed || !_presenting || _dragging) {
      return;
    }
    if (_input?.active == true && !_input!.readyToFinish) return;
    _presenting = false;
    _lastExpanded = false;
    _lastRestoreInput = true;
    _lastSearching = false;
    _expandedByDrag = false;
    _keyboardAppearedDuringDrag = false;
    _expandedTools = null;
    final history = _history;
    _history = null;
    history?.remove();
    widget.toolsAnchor?.finish();
    _input?.finish();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _lastHandledEscapeEvent = null;
    widget.toolsAnchor?.removeListener(_changed);
    widget.toolsAnchor?.finish();
    _history?.remove();
    _input?.finish();
    _animation.dispose();
    _visualAnimation.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _toggle() {
    if (widget.toolsAnchor?.presenting == true) {
      _setExpansion(!widget.toolsAnchor!.expanded);
    } else {
      widget.onExpandTools?.call();
    }
  }

  void _setExpansion(bool open) {
    final anchor = widget.toolsAnchor;
    if (open && anchor?.expanded == false) {
      anchor!.reopen();
    } else if (!open && anchor?.expanded == true) {
      anchor!.collapse();
    } else {
      _settle(open);
    }
  }

  void _settle(bool open) {
    if (_input?.active == true) {
      _input!.settle(
        open,
        restoreInput: widget.toolsAnchor?.restoreInput ?? true,
      );
    }
    final target = open ? 1.0 : 0.0;
    final remaining = (target - _animation.value).abs();
    if (remaining == 0) {
      _input?.reachedTarget(open);
      if (!open) _status(AnimationStatus.dismissed);
      return;
    }
    if ((MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context))) {
      _animation.value = target;
      return;
    }
    final duration = Duration(
      milliseconds:
          ((open
                      ? 280
                      : (!PlatformUtils.isDesktop && _input?.dismissing == true
                            ? 160
                            : 200)) *
                  remaining)
              .round(),
    );
    // 轻量缓出，不叠加弹簧收尾；拖动与反向仍从当前进度接续。
    const curve = Curves.easeOutCubic;
    if (open) {
      _animation.animateTo(target, duration: duration, curve: curve);
    } else {
      _animation.animateBack(target, duration: duration, curve: curve);
    }
  }

  void _startDrag(DragStartDetails details) {
    _dragWasExpanded = widget.toolsAnchor?.expanded ?? false;
    _dragging = true;
    _keyboardAppearedDuringDrag = false;
    _lastDragY = details.globalPosition.dy;
    _gestureExtent = _input?.active == true
        ? math.max(48, _mobileLift)
        : _expansionHeight;
    _keyboardGesture = null;
    if (_presenting) _animation.stop();
  }

  void _dragUpdate(DragUpdateDetails details) {
    final y = details.globalPosition.dy;
    final delta = _lastDragY == null ? details.delta.dy : y - _lastDragY!;
    _lastDragY = y;
    _drag(delta);
  }

  void _drag(double delta) {
    if (_keyboardGesture != null) {
      _keyboardGesture!.update(delta);
      return;
    }
    if (!_presenting) {
      // 折叠态先判方向：下拖接管键盘，上拖才展开工具，不能先抢输入焦点。
      if (delta > 0) {
        final keyboard = ComposerKeyboardDismissScope.maybeOf(context);
        if (keyboard?.begin(View.of(context)) == true) {
          _keyboardGesture = keyboard;
          keyboard!.update(delta);
        }
        return;
      }
      if (delta == 0) return;
      widget.onExpandTools?.call();
      _animation.stop();
      if (_input?.active == true) _gestureExtent = math.max(48, _mobileLift);
    }
    if (!_presenting || _gestureExtent <= 0) return;
    _expandedByDrag = true;
    // value 就是几何进度，拖动不经过补间曲线，也不依赖移动控件的局部坐标。
    _animation.value = (_animation.value - delta / _gestureExtent).clamp(
      0.0,
      1.0,
    );
  }

  double _mobileLift = 96;

  double _dragFromPanel(double delta) {
    final previous = _animation.value;
    _drag(delta);
    return delta - (previous - _animation.value) * _gestureExtent;
  }

  void _consumeKeyboardAppearedDuringDrag(bool open) {
    final hadRise = _keyboardAppearedDuringDrag;
    _keyboardAppearedDuringDrag = false;
    if (!hadRise || PlatformUtils.isDesktop || !_presenting || !open) return;
    final anchor = widget.toolsAnchor;
    if (anchor == null ||
        !anchor.expanded ||
        anchor.searching ||
        anchor.preservesKeyboard) {
      return;
    }
    if (MediaQuery.viewInsetsOf(context).bottom >
            MediaQuery.viewPaddingOf(context).bottom &&
        !(_input?.keyboard.active ?? false)) {
      unawaited(SystemChannels.textInput.invokeMethod<void>('TextInput.hide'));
    }
  }

  void _cancelDrag() {
    // 轻点按钮赢得手势竞争时也会收到 cancel，此时并没有开始拖动。
    if (!_dragging) return;
    setState(() => _dragging = false);
    final keyboard = _keyboardGesture;
    _keyboardGesture = null;
    if (keyboard != null) {
      _keyboardAppearedDuringDrag = false;
      keyboard.end(0, cancel: true);
    } else if (_presenting) {
      _setExpansion(_dragWasExpanded);
      _consumeKeyboardAppearedDuringDrag(_dragWasExpanded);
    } else {
      _keyboardAppearedDuringDrag = false;
    }
  }

  void _endDrag(double velocity) {
    if (!_dragging) return;
    setState(() => _dragging = false);
    final keyboard = _keyboardGesture;
    _keyboardGesture = null;
    if (keyboard != null) {
      _keyboardAppearedDuringDrag = false;
      keyboard.end(velocity);
      return;
    }
    if (!_presenting) {
      _keyboardAppearedDuringDrag = false;
      return;
    }
    final progress = _animation.value;
    final open =
        velocity < -240 ||
        (velocity <= 240 && progress > (_dragWasExpanded ? .84 : .16));
    _setExpansion(open);
    _consumeKeyboardAppearedDuringDrag(open);
    if (open && PlatformUtils.isDesktop) _focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final desktop = PlatformUtils.isDesktop;
    final hasMetadata = widget.metadata != null;
    final hasContextRow = hasMetadata || widget.controls.isNotEmpty;
    final contextRow = hasContextRow
        ? ComposerWorkbench.contextRowHeight(context, hasMetadata: hasMetadata)
        : 0.0;
    final formatRow = ComposerWorkbench.rowHeight(context);
    final viewport = context
        .dependOnInheritedWidgetOfExactType<_WorkbenchViewport>();
    final docked = !desktop && (viewport?.docked ?? false);
    final bottomSafeInset = !desktop ? (viewport?.sheetSafeBottom ?? 0.0) : 0.0;
    final handleHeight =
        !desktop && widget.showFormatting && widget.onExpandTools != null
        ? ComposerToolsHandle.height
        : 0.0;
    final contextSectionHeight =
        !desktop && widget.showFormatting && hasContextRow
        ? contextRow + ComposerWorkbench._rowDividerHeight
        : 0.0;
    final footerHeight = desktop
        ? formatRow + 4
        : (widget.showFormatting
              ? contextSectionHeight + formatRow
              : contextRow);
    final baseHeight = footerHeight + handleHeight;
    final available = math.max(
      0.0,
      (viewport?.height ?? MediaQuery.sizeOf(context).height) - bottomSafeInset,
    );
    final searching = widget.toolsAnchor?.searching == true;
    final takeover = !desktop && _input?.active == true && !searching;
    _mobileLift = _input?.extraLift(available, baseHeight) ?? 96;
    final expansionHeight = takeover
        ? math.min(
            math.max(
                  0.0,
                  _input!.inputHeight -
                      MediaQuery.viewPaddingOf(context).bottom,
                ) +
                _mobileLift,
            math.max(
              0.0,
              available +
                  _input!.visibleHeight -
                  MediaQuery.viewPaddingOf(context).bottom -
                  baseHeight -
                  40,
            ),
          )
        : math.min(
            _dragging ? _gestureExtent : (desktop ? 360.0 : 400.0),
            math.max(0.0, available - baseHeight - 40),
          );
    _expansionHeight = expansionHeight;
    final theme = Theme.of(context);
    Widget buildFooter(double progress) => desktop
        ? SizedBox(
            key: const ValueKey('composer-format-row'),
            height: footerHeight,
            child: Row(
              children: [
                Expanded(child: widget.tools),
                if (widget.controls.isNotEmpty) ...[
                  const SizedBox(width: 4),
                  SizedBox(
                    height: 18,
                    child: VerticalDivider(
                      width: 8,
                      color: theme.colorScheme.outlineVariant,
                    ),
                  ),
                  ...widget.controls,
                ],
              ],
            ),
          )
        : Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 展开工具岛时平滑收起第一行上下文栏，将空间让给工具网格。
              if (widget.showFormatting && hasContextRow)
                ClipRect(
                  child: Align(
                    alignment: Alignment.topCenter,
                    heightFactor: (1 - progress).clamp(0.0, 1.0),
                    child: IgnorePointer(
                      ignoring: progress > 0.2,
                      child: Opacity(
                        opacity: (1 - progress * 1.4).clamp(0.0, 1.0),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              key: const ValueKey('composer-context-row'),
                              height: contextRow,
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 4,
                                ),
                                child: Row(
                                  mainAxisAlignment: hasMetadata
                                      ? MainAxisAlignment.start
                                      : MainAxisAlignment.end,
                                  children: [
                                    if (hasMetadata)
                                      Expanded(child: widget.metadata!),
                                    ...widget.controls,
                                  ],
                                ),
                              ),
                            ),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 10,
                              ),
                              child: Divider(
                                height: ComposerWorkbench._rowDividerHeight,
                                thickness: 0.6,
                                color: theme.colorScheme.outlineVariant
                                    .withValues(
                                      alpha: theme.brightness == Brightness.dark
                                          ? 0.54
                                          : 0.4,
                                    ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                )
              else if (!widget.showFormatting && hasContextRow)
                SizedBox(
                  key: const ValueKey('composer-context-row'),
                  height: contextRow,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Row(
                      mainAxisAlignment: hasMetadata
                          ? MainAxisAlignment.start
                          : MainAxisAlignment.end,
                      children: [
                        if (hasMetadata) Expanded(child: widget.metadata!),
                        ...widget.controls,
                      ],
                    ),
                  ),
                ),
              if (widget.showFormatting)
                SizedBox(
                  key: const ValueKey('composer-format-row'),
                  height: formatRow,
                  child: ComposerToolbarToolsTransition(child: widget.tools),
                ),
            ],
          );
    return TextFieldTapRegion(
      child: TapRegion(
        groupId: widget.toolsAnchor,
        onTapOutside: _presenting ? (_) => widget.toolsAnchor?.dismiss() : null,
        child: Listener(
          onPointerCancel: (_) => _cancelDrag(),
          child: Focus(
            focusNode: _focus,
            onKeyEvent: _onFocusKeyEvent,
            child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: desktop ? 640 : (docked ? double.infinity : 720),
                ),
                child: AnimatedBuilder(
                  animation: Listenable.merge([_animation, _input]),
                  builder: (context, _) {
                    // 非拖拽点按展开时，Android 尚未授予 IME 控制权前键盘一动未动，
                    // 此时不先用 _mobileLift 单独撑高空白外壳，避免出现空黑灰条闪烁；
                    // 由上拖启动的展开则在松手后延续手指拖出的高度，避免回弹一帧。
                    final waitingControl =
                        !_dragging &&
                        !_expandedByDrag &&
                        (_input?.keyboard.awaitingAndroidControl ?? false);
                    final revealed = takeover
                        ? math.min(
                            math.max(0.0, available - baseHeight - 40),
                            _input!.replacementHeight +
                                (waitingControl
                                    ? 0.0
                                    : _mobileLift * _animation.value),
                          )
                        : expansionHeight * _animation.value;
                    if (widget.toolsAnchor?.preservesKeyboard == true) {
                      final extent = widget.toolsAnchor!.contextExtent;
                      if ((extent.value - revealed).abs() > .1) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (mounted &&
                              widget.toolsAnchor?.preservesKeyboard == true) {
                            extent.value = revealed.toDouble();
                          }
                        });
                      }
                    }
                    final progress = expansionHeight > 0
                        ? (revealed / expansionHeight).clamp(0.0, 1.0)
                        : _animation.value;
                    _visualAnimation.value = progress;
                    final collapsedContext = contextSectionHeight * progress;
                    final toolsFullHeight =
                        expansionHeight + contextSectionHeight;
                    final toolsRevealedHeight = revealed + collapsedContext;
                    if (_presenting &&
                        !_dragging &&
                        _animation.isDismissed &&
                        (_input?.readyToFinish ?? true)) {
                      WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && _animation.isDismissed) {
                          _status(AnimationStatus.dismissed);
                        }
                      });
                    }
                    final reduceMotion =
                        MediaQuery.disableAnimationsOf(context) ||
                        MediaQuery.reduceMotionOf(context);
                    final bannerChild = widget.topBanner;
                    final island = ComposerIsland(
                      expansion: progress,
                      docked: docked,
                      bottomSafeInset: bottomSafeInset,
                      key: const ValueKey('composer-workbench'),
                      toolsAnchor: widget.toolsAnchor,
                      child: IconButtonTheme(
                        data: IconButtonThemeData(
                          style: composerToolButtonStyle(
                            context,
                            compact: desktop,
                          ),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(4),
                          child: SizedBox(
                            height: baseHeight + revealed,
                            child: Stack(
                              clipBehavior: Clip.hardEdge,
                              children: [
                                if (_presenting)
                                  Positioned(
                                    key: const ValueKey(
                                      'composer-tools-grid-region',
                                    ),
                                    left: 0,
                                    right: 0,
                                    top: handleHeight,
                                    height: toolsFullHeight,
                                    child: ClipRect(
                                      clipper: _ToolsRevealClipper(
                                        toolsRevealedHeight,
                                      ),
                                      child: IgnorePointer(
                                        ignoring:
                                            _toolAnimation.status !=
                                            AnimationStatus.completed,
                                        child: Opacity(
                                          opacity: const Interval(
                                            .08,
                                            .68,
                                          ).transform(progress),
                                          child: Transform.translate(
                                            offset: Offset(
                                              0,
                                              (MediaQuery.disableAnimationsOf(
                                                        context,
                                                      ) ||
                                                      MediaQuery.reduceMotionOf(
                                                        context,
                                                      ))
                                                  ? 0
                                                  : 6 * (1 - progress),
                                            ),
                                            child: _expandedTools!,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                Positioned(
                                  key: const ValueKey(
                                    'composer-toolbar-region',
                                  ),
                                  left: 0,
                                  right: 0,
                                  bottom: 0,
                                  child: GestureDetector(
                                    behavior: HitTestBehavior.translucent,
                                    onVerticalDragStart: widget.showFormatting
                                        ? _startDrag
                                        : null,
                                    onVerticalDragUpdate: widget.showFormatting
                                        ? _dragUpdate
                                        : null,
                                    onVerticalDragEnd: widget.showFormatting
                                        ? (details) => _endDrag(
                                            details.primaryVelocity ?? 0,
                                          )
                                        : null,
                                    onVerticalDragCancel: widget.showFormatting
                                        ? _cancelDrag
                                        : null,
                                    child: buildFooter(progress),
                                  ),
                                ),
                                if (handleHeight > 0)
                                  Positioned(
                                    key: const ValueKey(
                                      'composer-handle-region',
                                    ),
                                    left: 0,
                                    right: 0,
                                    top: 0,
                                    height: handleHeight,
                                    child: ComposerToolsHandle(
                                      key: const ValueKey(
                                        'composer-tools-handle',
                                      ),
                                      label:
                                          widget.toolsAnchor?.expanded == true
                                          ? S.current.composer_collapseToolbar
                                          : S.current.composer_expandToolbar,
                                      expanded:
                                          widget.toolsAnchor?.expanded ?? false,
                                      onActivate: _toggle,
                                      onDragStart: _startDrag,
                                      onDragUpdate: _dragUpdate,
                                      onDragEnd: (details) => _endDrag(
                                        details.primaryVelocity ?? 0,
                                      ),
                                      onDragCancel: _cancelDrag,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                    if (desktop) return island;
                    final bannerSlot = bannerChild == null
                        ? const SizedBox.shrink()
                        : KeyedSubtree(
                            key: _bannerKey,
                            child: ClipRect(
                              child: Align(
                                alignment: Alignment.bottomCenter,
                                heightFactor: (1 - progress).clamp(0.0, 1.0),
                                child: IgnorePointer(
                                  ignoring: progress > 0.2,
                                  child: Opacity(
                                    opacity: (1 - progress * 1.4).clamp(
                                      0.0,
                                      1.0,
                                    ),
                                    child: Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        kComposerIslandInset,
                                        0,
                                        kComposerIslandInset,
                                        ComposerWorkbench.bannerGap,
                                      ),
                                      child: bannerChild,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          );
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (reduceMotion)
                          bannerSlot
                        else
                          AnimatedSize(
                            duration: const Duration(milliseconds: 220),
                            reverseDuration: const Duration(milliseconds: 160),
                            curve: Curves.easeOutCubic,
                            alignment: Alignment.bottomCenter,
                            child: bannerSlot,
                          ),
                        island,
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
  }
}

/// 保留网格的完整布局，只显露底栏上方已经展开的区域。
class _ToolsRevealClipper extends CustomClipper<Rect> {
  const _ToolsRevealClipper(this.height);
  final double height;

  @override
  Rect getClip(Size size) => Rect.fromLTWH(0, 0, size.width, height);

  @override
  bool shouldReclip(_ToolsRevealClipper oldClipper) =>
      height != oldClipper.height;
}

/// 几何由键盘和手势共同决定，交互状态也保留当前运动方向。
class _ToolTransitionAnimation extends Animation<double>
    with AnimationWithParentMixin<double> {
  _ToolTransitionAnimation(this.parent, this.moving, this.direction);
  @override
  final Animation<double> parent;
  final bool Function() moving;
  final AnimationStatus Function() direction;
  @override
  double get value => parent.value;
  @override
  AnimationStatus get status => moving() ? direction() : parent.status;
}

class _WorkbenchViewport extends InheritedWidget {
  const _WorkbenchViewport({
    required this.height,
    required this.panelHeight,
    this.keyboardInset = 0,
    this.docked = false,
    this.sheetSafeBottom = 0,
    this.input,
    required super.child,
  });
  final double height;
  final double panelHeight;
  final double keyboardInset;
  final bool docked;
  final double sheetSafeBottom;
  final ComposerInputHandoff? input;
  @override
  bool updateShouldNotify(_WorkbenchViewport oldWidget) =>
      height != oldWidget.height ||
      panelHeight != oldWidget.panelHeight ||
      keyboardInset != oldWidget.keyboardInset ||
      docked != oldWidget.docked ||
      sheetSafeBottom != oldWidget.sheetSafeBottom ||
      input != oldWidget.input;
}

/// 正文占满画布，工具岛覆盖其底部。只有键盘/扩展面板占独立布局空间。
class ComposerEditorLayout extends StatefulWidget {
  const ComposerEditorLayout({
    super.key,
    required this.bodyBuilder,
    required this.toolbar,
    required this.panel,
    this.onResumeKeyboard,
    this.onInteractiveKeyboardChanged,
    this.customPanelVisible = false,
    this.extraToolbarHeight = 0,
    this.heldKeyboardHeight,
  });
  final Widget Function(
    BuildContext context,
    double bottomInset,
    double viewportHeight,
  )
  bodyBuilder;
  final Widget toolbar;
  final Widget panel;
  final VoidCallback? onResumeKeyboard;
  final ValueChanged<bool>? onInteractiveKeyboardChanged;
  final bool customPanelVisible;

  /// 工具岛顶部一体化横幅额外占用的高度，用于联动抬升正文底部留白与覆盖层。
  final double extraToolbarHeight;

  /// 双模切换期间临时锁定的软键盘高度，用于防止工具岛贴底样式和高度短暂回弹闪跳。
  final double? heldKeyboardHeight;

  @override
  State<ComposerEditorLayout> createState() => _ComposerEditorLayoutState();
}

class _ComposerEditorLayoutState extends State<ComposerEditorLayout>
    with TickerProviderStateMixin {
  late final _keyboard = ComposerKeyboardDismissController(vsync: this)
    ..addListener(_onKeyboardActivity);
  late final _toolsInput = ComposerInputHandoff(_keyboard, vsync: this)
    ..onResumeKeyboard = widget.onResumeKeyboard
    ..addListener(_onToolsInput);
  final _panelKey = GlobalKey();
  bool _keyboardActive = false;
  bool _active = true;
  bool _disableAnimations = false;
  double _keyboardInset = 0;
  double _safeBottom = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _disableAnimations =
        (MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context));
    _keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    _safeBottom = MediaQuery.viewPaddingOf(context).bottom;
    _toolsInput.updateMetrics(
      _keyboardInset,
      _safeBottom,
      customPanel: widget.customPanelVisible,
      disableAnimations: _disableAnimations,
    );
  }

  void _onToolsInput() {
    if (!mounted || !_active) return;
    setState(() {});
  }

  @override
  void deactivate() {
    _active = false;
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _active = true;
  }

  @override
  void didUpdateWidget(covariant ComposerEditorLayout oldWidget) {
    super.didUpdateWidget(oldWidget);
    _toolsInput.onResumeKeyboard = widget.onResumeKeyboard;
    _toolsInput.updateMetrics(
      _keyboardInset,
      _safeBottom,
      customPanel: widget.customPanelVisible,
      disableAnimations: _disableAnimations,
    );
  }

  void _onKeyboardActivity() {
    if (!mounted) return;
    if (_keyboardActive != _keyboard.active) {
      setState(() => _keyboardActive = _keyboard.active);
      widget.onInteractiveKeyboardChanged?.call(_keyboardActive);
    }
  }

  @override
  void dispose() {
    if (_keyboardActive) {
      widget.onInteractiveKeyboardChanged?.call(false);
    }
    _toolsInput.removeListener(_onToolsInput);
    _toolsInput.dispose();
    _keyboard.removeListener(_onKeyboardActivity);
    _keyboard.dispose();
    super.dispose();
  }

  Widget _desktop(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final topInset = ComposerChromeScope.topInsetOf(context);
      final layout = ComposerDesktopViewport(
        size: bounds.biggest,
        topInset: topInset,
        child: const SizedBox.shrink(),
      );
      final side = layout.useRail
          ? ComposerDesktopViewport.documentSideInset
          : 0.0;
      final targetExtraBottom = widget.extraToolbarHeight > 0
          ? math.max(
              0.0,
              layout.bannerBottomMargin +
                  widget.extraToolbarHeight -
                  layout.documentBottomInset,
            )
          : 0.0;
      return TweenAnimationBuilder<double>(
        tween: Tween(end: targetExtraBottom),
        duration: _disableAnimations
            ? Duration.zero
            : const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
        child: Positioned.fill(child: widget.toolbar),
        builder: (context, animatedExtraBottom, toolbarChild) =>
            ComposerDesktopViewport(
              size: bounds.biggest,
              topInset: topInset,
              child: Stack(
                key: const ValueKey('composer-writing-canvas'),
                fit: StackFit.expand,
                children: [
                  Positioned.fill(
                    left: side,
                    right: side,
                    child: MediaQuery(
                      data: MediaQuery.of(context).copyWith(
                        size: Size(
                          bounds.maxWidth - side * 2,
                          MediaQuery.sizeOf(context).height,
                        ),
                      ),
                      child: Builder(
                        builder: (context) => widget.bodyBuilder(
                          context,
                          layout.documentBottomInset + animatedExtraBottom,
                          bounds.maxHeight,
                        ),
                      ),
                    ),
                  ),
                  toolbarChild!,
                ],
              ),
            ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => PlatformUtils.isDesktop
      ? Column(
          children: [
            Expanded(child: _desktop(context)),
            widget.panel,
          ],
        )
      : ComposerKeyboardDismissScope(
          controller: _keyboard,
          active: _keyboardActive,
          child: AnimatedBuilder(
            animation: Listenable.merge([_keyboard, _toolsInput]),
            builder: (context, _) {
              // 键盘弹起、表情面板或工具接替键盘期间统一为全宽贴底抽屉；
              // 键盘退去后将底部安全区吸收进抽屉玻璃内部，贴满屏底消除空白条与悬空直角。
              final effectiveKeyboardInset = math.max(
                _keyboardInset,
                widget.heldKeyboardHeight ?? 0.0,
              );
              final docked =
                  effectiveKeyboardInset > _safeBottom ||
                  widget.customPanelVisible ||
                  _toolsInput.active;
              final double? spaceHeight;
              final double sheetSafeBottom;
              if (_toolsInput.active && !widget.customPanelVisible) {
                final liveHeight = _keyboard.active
                    ? _keyboard.visibleHeight
                    : (_toolsInput.visibleHeight > _safeBottom
                          ? _toolsInput.visibleHeight
                          : _keyboardInset);
                spaceHeight = liveHeight;
                sheetSafeBottom = math.max(0.0, _safeBottom - liveHeight);
              } else {
                spaceHeight = _toolsInput.active
                    ? _toolsInput.visibleHeight
                    : (_keyboard.active ? _keyboard.visibleHeight : null);
                sheetSafeBottom = 0.0;
              }
              // 正文底部可滚留白保持恒定，不随键盘开合/贴边切换产生 10dp 总高抖动。
              final occupied = ComposerWorkbench.occupiedHeight(context);
              return TweenAnimationBuilder<double>(
                tween: Tween(end: widget.extraToolbarHeight),
                duration: _disableAnimations
                    ? Duration.zero
                    : const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                builder: (context, animatedExtraHeight, _) =>
                    ComposerChromeActivity(
                      active:
                          effectiveKeyboardInset > 0 ||
                          widget.customPanelVisible ||
                          _toolsInput.active,
                      child: Column(
                        children: [
                          Expanded(
                            child: LayoutBuilder(
                              builder: (context, viewport) {
                                // Column 已先布局底部面板。只避让尚未被键盘或交接占位覆盖的手势区。
                                final panel =
                                    _panelKey.currentContext?.findRenderObject()
                                        as RenderBox?;
                                final panelHeight =
                                    panel?.size.height ?? _keyboardInset;
                                final floatingInset = docked
                                    ? 0.0
                                    : math.max(0.0, _safeBottom - panelHeight);
                                return Stack(
                                  key: const ValueKey('composer-writing-canvas'),
                                  fit: StackFit.expand,
                                  children: [
                                    Positioned.fill(
                                      bottom: math.min(
                                        _toolsInput.replacementHeight +
                                            sheetSafeBottom,
                                        viewport.maxHeight,
                                      ),
                                      child: MediaQuery(
                                        data: MediaQuery.of(context).copyWith(
                                          size: Size(
                                            viewport.maxWidth,
                                            MediaQuery.sizeOf(context).height,
                                          ),
                                        ),
                                        child: widget.bodyBuilder(
                                          context,
                                          occupied +
                                              animatedExtraHeight +
                                              floatingInset +
                                              12 +
                                              (_toolsInput.active
                                                  ? _toolsInput.extraLift(
                                                          viewport.maxHeight -
                                                              sheetSafeBottom -
                                                              ComposerChromeScope.topInsetOf(
                                                                context,
                                                              ),
                                                          occupied -
                                                              8 -
                                                              kComposerIslandBottomGap,
                                                        ) *
                                                        _toolsInput.progress
                                                  : 0),
                                          math.max(
                                            0,
                                            viewport.maxHeight -
                                                _toolsInput.replacementHeight -
                                                sheetSafeBottom,
                                          ),
                                        ),
                                      ),
                                    ),
                                    Positioned(
                                      left: 0,
                                      right: 0,
                                      bottom: floatingInset,
                                      child: Align(
                                        alignment: Alignment.bottomCenter,
                                        child: _WorkbenchViewport(
                                          docked: docked,
                                          sheetSafeBottom: sheetSafeBottom,
                                          keyboardInset: _keyboardInset,
                                          input: PlatformUtils.isDesktop
                                              ? null
                                              : _toolsInput,
                                          panelHeight: panelHeight,
                                          // 页面正文可延伸到 AppBar 后方，展开的工具岛必须避让。
                                          height: math.max(
                                            0,
                                            viewport.maxHeight -
                                                floatingInset -
                                                ComposerChromeScope.topInsetOf(
                                                  context,
                                                ),
                                          ),
                                          child: ComposerChromeVisibility(
                                            child: widget.toolbar,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                );
                              },
                            ),
                          ),
                          SizedBox(
                            key: const ValueKey('composer-keyboard-space'),
                            height: spaceHeight,
                            child: ClipRect(
                              key: _panelKey,
                              child: widget.panel,
                            ),
                          ),
                        ],
                      ),
                    ),
              );
            },
          ),
        );
}

/// 普通键盘只按当前遮挡高度占位。缓存的终态高度仅用于表情切回键盘。
class ComposerKeyboardSpace extends StatelessWidget {
  const ComposerKeyboardSpace({
    super.key,
    this.heldHeight,
    this.onHandoffComplete,
  });
  final double? heldHeight;
  final VoidCallback? onHandoffComplete;

  @override
  Widget build(BuildContext context) {
    final actualHeight = MediaQuery.viewInsetsOf(context).bottom;
    if (heldHeight != null &&
        actualHeight >= heldHeight! - 1 &&
        onHandoffComplete != null) {
      // 原生终态高度也可能晚于最后一帧到达，此时宿主不会再收到 metrics 变化。
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => onHandoffComplete?.call(),
      );
    }
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: SizedBox(
        width: double.infinity,
        height: heldHeight != null
            ? math.max(heldHeight!, actualHeight)
            : actualHeight,
      ),
    );
  }
}

/// 桌面属性属于文档头部，不进入悬浮格式工具栏。
class ComposerDesktopMetadata extends StatelessWidget {
  const ComposerDesktopMetadata({super.key, required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => TextFieldTapRegion(
    child: ComposerReadingPadding(
      key: const ValueKey('composer-document-metadata'),
      vertical: const EdgeInsets.only(top: 4, bottom: 12),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: child,
        ),
      ),
    ),
  );
}

/// 预览覆盖当前编辑器，保留其输入状态、选区和撤销历史；预览态保持纯粹查看，不挂编辑底栏。
///
/// 进入/退出预览由临界阻尼弹簧驱动光学失焦→对焦模糊过渡，并尊重系统“减弱动态效果”设置；
/// 静止时关闭 [ImageFiltered]（零离屏开销），退出动画结束后自动卸载预览子树。
class ComposerPreviewPane extends StatefulWidget {
  const ComposerPreviewPane({
    super.key,
    required this.previewing,
    required this.editor,
    required this.preview,
    this.duration = const Duration(milliseconds: 360),
    this.maxBlurSigma = 7.0,
    this.enterInitialScale = 0.985,
  });

  final bool previewing;
  final Widget editor;
  final Widget preview;
  final Duration duration;
  final double maxBlurSigma;
  final double enterInitialScale;

  @override
  State<ComposerPreviewPane> createState() => _ComposerPreviewPaneState();
}

class _ComposerPreviewPaneState extends State<ComposerPreviewPane>
    with SingleTickerProviderStateMixin {
  static const Tolerance _kTolerance = Tolerance(
    distance: 0.001,
    velocity: 0.001,
  );

  late final AnimationController _anim = AnimationController.unbounded(
    vsync: this,
    value: widget.previewing ? 1.0 : 0.0,
  )..addStatusListener(_onStatusChanged);

  bool _keepPreviewMounted = false;

  @override
  void initState() {
    super.initState();
    _keepPreviewMounted = widget.previewing;
  }

  SpringDescription get _spring {
    final response = (widget.duration.inMicroseconds / 1000000.0).clamp(
      0.12,
      1.0,
    );
    final omega = 2 * math.pi / response;
    return SpringDescription.withDampingRatio(
      mass: 1.0,
      stiffness: omega * omega,
      ratio: 1.0,
    );
  }

  @override
  void didUpdateWidget(covariant ComposerPreviewPane oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.previewing == widget.previewing) return;

    final disableAnimations =
        widget.duration == Duration.zero ||
        (mounted && isReducedMotionEnabled(context));
    final target = widget.previewing ? 1.0 : 0.0;
    if (widget.previewing) {
      _keepPreviewMounted = true;
    }
    if (disableAnimations) {
      _anim.stop();
      _anim.value = target;
      if (!widget.previewing) {
        _keepPreviewMounted = false;
      }
      return;
    }
    final velocity = _anim.velocity;
    _anim.animateWith(
      SpringSimulation(
        _spring,
        _anim.value.clamp(0.0, 1.0),
        target,
        velocity,
        tolerance: _kTolerance,
      ),
    );
  }

  void _onStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      if (!widget.previewing && _anim.value <= 0.005) {
        _anim.value = 0.0;
        if (_keepPreviewMounted) {
          setState(() => _keepPreviewMounted = false);
        }
      } else if (widget.previewing && _anim.value >= 0.995) {
        _anim.value = 1.0;
        setState(() {});
      }
    }
  }

  @override
  void dispose() {
    _anim.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduceMotion = isReducedMotionEnabled(context);
    final allowBlur = isBlurTransitionEnabled(context);
    final editorOffstage = widget.previewing && _anim.value >= 0.999;
    final showPreview = widget.previewing || _keepPreviewMounted;
    return SafeArea(
      top: false,
      bottom: false,
      child: ClipRect(
        child: Stack(
          fit: StackFit.expand,
          children: [
            Offstage(
              offstage: editorOffstage,
              child: TickerMode(
                enabled: !widget.previewing,
                child: ExcludeFocus(
                  excluding: widget.previewing,
                  child: IgnorePointer(
                    ignoring: widget.previewing,
                    child: AnimatedBuilder(
                      animation: _anim,
                      builder: (context, child) {
                        final p = _anim.value.clamp(0.0, 1.0);
                        final settling = !reduceMotion && p > 0.001 && p < 0.999;
                        final opacity = (1.0 - Curves.easeIn.transform(p)).clamp(
                          0.0,
                          1.0,
                        );
                        final sigma = allowBlur && settling
                            ? widget.maxBlurSigma * p
                            : 0.0;
                        final scale = settling
                            ? widget.enterInitialScale +
                                  (1.0 - widget.enterInitialScale) * (1.0 - p)
                            : 1.0;
                        return Transform.scale(
                          scale: scale,
                          filterQuality: settling ? FilterQuality.medium : null,
                          child: ImageFiltered(
                            enabled: sigma > kBlurTransitionDisableThreshold,
                            imageFilter: ui.ImageFilter.blur(
                              sigmaX: sigma,
                              sigmaY: sigma,
                              tileMode: ui.TileMode.clamp,
                            ),
                            child: Opacity(opacity: opacity, child: child),
                          ),
                        );
                      },
                      child: widget.editor,
                    ),
                  ),
                ),
              ),
            ),
            if (showPreview)
              IgnorePointer(
                ignoring: !widget.previewing,
                child: AnimatedBuilder(
                  animation: _anim,
                  builder: (context, child) {
                    final p = _anim.value.clamp(0.0, 1.0);
                    final settling = !reduceMotion && p > 0.001 && p < 0.999;
                    final opacity = Curves.easeOut
                        .transform((p / 0.55).clamp(0.0, 1.0))
                        .clamp(0.0, 1.0);
                    final sigma = allowBlur && settling
                        ? widget.maxBlurSigma * (1.0 - p)
                        : 0.0;
                    final scale = settling
                        ? widget.enterInitialScale +
                              (1.0 - widget.enterInitialScale) * p
                        : 1.0;
                    return Transform.scale(
                      scale: scale,
                      filterQuality: settling ? FilterQuality.medium : null,
                      child: ImageFiltered(
                        enabled: sigma > kBlurTransitionDisableThreshold,
                        imageFilter: ui.ImageFilter.blur(
                          sigmaX: sigma,
                          sigmaY: sigma,
                          tileMode: ui.TileMode.clamp,
                        ),
                        child: Opacity(opacity: opacity, child: child),
                      ),
                    );
                  },
                  child: widget.preview,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
