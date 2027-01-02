import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_input_tracker.dart';
import 'flux_theme.dart';
import 'press_feedback.dart';

/// 按钮、列表项和单选行共用的反馈层。始终占据同一块命中区域。
class FluxStateLayer extends StatelessWidget {
  const FluxStateLayer({
    super.key,
    required this.child,
    required this.states,
    this.shape,
    this.ink,
    this.overlay,
  });

  final Widget child;
  final Set<WidgetState> states;
  final OutlinedBorder? shape;
  final Color? ink;
  final Color? overlay;

  /// 需要直接在绘制层更新轮廓时，复用同一套焦点和填充反馈。
  static ({BorderSide side, Color fill}) resolve(
    BuildContext context,
    Set<WidgetState> states, {
    Color? ink,
  }) {
    final colors = FluxTheme.of(context).colors;
    final enabled = !states.contains(WidgetState.disabled);
    final focus = enabled && states.contains(WidgetState.focused);
    final alpha = !enabled
        ? 0.0
        : states.contains(WidgetState.pressed)
        ? .12
        : focus
        ? .08
        : states.contains(WidgetState.hovered)
        ? .06
        : 0.0;
    return (
      side: focus
          ? BorderSide(color: ink ?? colors.accent, width: 2)
          : BorderSide.none,
      fill: (ink ?? colors.foreground).withValues(alpha: alpha),
    );
  }

  @override
  Widget build(BuildContext context) {
    final feedback = resolve(context, states, ink: ink);
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: (shape ?? const RoundedRectangleBorder()).copyWith(
          side: feedback.side,
        ),
        color: overlay ?? feedback.fill,
      ),
      child: child,
    );
  }
}

/// 单一操作的焦点、键鼠和语义入口。拖动等专用手势由子控件处理。
class FluxActionSurface extends StatefulWidget {
  const FluxActionSurface({
    super.key,
    required this.onTap,
    required this.child,
    this.focusNode,
    this.onLongPress,
    this.onSecondaryTap,
    this.onSecondaryTapDown,
    this.onSecondaryTapUp,
    this.statesController,
    this.canRequestFocus = true,
    this.excludeFromSemantics = false,
    this.mouseCursor,
    this.checked,
    this.mixed,
    this.inMutuallyExclusiveGroup,
    this.autofocus = false,
    this.toggled,
    this.selected,
    this.semanticLabel,
    this.feedbackBuilder,
    this.pressBuilder,
  }) : assert(feedbackBuilder == null || pressBuilder == null);

  final VoidCallback? onTap;
  final Widget child;
  final FocusNode? focusNode;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final GestureTapDownCallback? onSecondaryTapDown;
  final GestureTapUpCallback? onSecondaryTapUp;
  final WidgetStatesController? statesController;
  final bool canRequestFocus;
  final bool excludeFromSemantics;
  final MouseCursor? mouseCursor;
  final bool? checked;
  final bool? mixed;
  final bool? inMutuallyExclusiveGroup;
  final bool autofocus;
  final bool? toggled;
  final bool? selected;
  final String? semanticLabel;

  /// 有形变的按钮自行安排反馈层，行控件默认在原位叠加反馈。
  final Widget Function(Set<WidgetState> states, Widget child)? feedbackBuilder;
  final Widget Function(
    Set<WidgetState> states,
    FluxPressController press,
    Widget child,
  )?
  pressBuilder;

  @override
  State<FluxActionSurface> createState() => _FluxActionSurfaceState();
}

class _FluxActionSurfaceState extends State<FluxActionSurface>
    with SingleTickerProviderStateMixin {
  FluxPressController? _press;
  final _states = <WidgetState>{};
  FocusManager? _focusManager;
  ValueListenable<bool>? _focusVisibility;
  bool _hovered = false;

  // 触摸过后，鼠标可以只移动而不点击。悬停根据指针进出判断，键盘焦点才
  // 受焦点高亮模式约束。只在持有焦点期间订阅，避免长列表逐行监听。
  void _onFocus(bool focused) {
    if (focused) {
      _focusManager ??= FocusManager.instance
        ..addHighlightModeListener(_highlightModeChanged);
      _focusVisibility = FluxInputTracker.focusVisibilityOf(context)
        ?..addListener(_refreshFocus);
      _refreshFocus();
    } else {
      _detachFocus();
      _update(WidgetState.focused, false);
    }
  }

  void _refreshFocus() => _highlightModeChanged(_focusManager!.highlightMode);

  void _highlightModeChanged(FocusHighlightMode mode) {
    _update(
      WidgetState.focused,
      _enabled &&
          mode == FocusHighlightMode.traditional &&
          (_focusVisibility?.value ?? true),
    );
  }

  void _detachFocus() {
    _focusVisibility?.removeListener(_refreshFocus);
    _focusVisibility = null;
    _focusManager?.removeHighlightModeListener(_highlightModeChanged);
    _focusManager = null;
  }

  void _onHover(bool hovered) {
    _hovered = hovered;
    _update(WidgetState.hovered, _enabled && hovered);
  }

  @override
  void dispose() {
    _detachFocus();
    _press?.dispose();
    super.dispose();
  }

  static const _shortcuts = <ShortcutActivator, Intent>{
    SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
        ActivateIntent(),
    SingleActivator(LogicalKeyboardKey.numpadEnter, includeRepeats: false):
        ActivateIntent(),
    SingleActivator(LogicalKeyboardKey.space, includeRepeats: false):
        ActivateIntent(),
  };

  late final _actions = <Type, Action<Intent>>{
    ActivateIntent: CallbackAction<ActivateIntent>(
      onInvoke: (_) => (widget.onTap ?? widget.onLongPress)?.call(),
    ),
  };

  bool get _enabled =>
      widget.onTap != null ||
      widget.onLongPress != null ||
      widget.onSecondaryTap != null ||
      widget.onSecondaryTapDown != null ||
      widget.onSecondaryTapUp != null;

  void _update(WidgetState state, bool active) {
    if (!mounted || _states.contains(state) == active) return;
    setState(() => active ? _states.add(state) : _states.remove(state));
    widget.statesController?.update(state, active);
  }

  @override
  void didUpdateWidget(FluxActionSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_enabled || widget.pressBuilder == null) _press?.cancel();
    if (!_enabled || widget.statesController != oldWidget.statesController) {
      for (final state in _states) {
        oldWidget.statesController?.update(state, false);
        if (_enabled) widget.statesController?.update(state, true);
      }
      if (!_enabled) _states.clear();
    }
    if (_enabled && _hovered && _states.add(WidgetState.hovered)) {
      widget.statesController?.update(WidgetState.hovered, true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final enabled = _enabled;
    final states = switch ((enabled, widget.selected)) {
      (false, true) => const {WidgetState.disabled, WidgetState.selected},
      (false, _) => const {WidgetState.disabled},
      (true, true) => {..._states, WidgetState.selected},
      _ => _states,
    };
    final detector = FluxPressFeedback.markAction(
      context,
      MouseRegion(
        cursor:
            widget.mouseCursor ??
            (enabled ? SystemMouseCursors.click : SystemMouseCursors.basic),
        onEnter: (_) => _onHover(true),
        onExit: (_) => _onHover(false),
        child: Shortcuts(
          shortcuts: enabled ? _shortcuts : const {},
          child: Actions(
            actions: enabled ? _actions : const {},
            child: Focus(
              canRequestFocus: enabled && widget.canRequestFocus,
              focusNode: widget.focusNode,
              autofocus: widget.autofocus,
              onFocusChange: _onFocus,
              child: GestureDetector(
                excludeFromSemantics: true,
                behavior: HitTestBehavior.opaque,
                onTap: widget.onTap,
                onLongPress: widget.onLongPress == null
                    ? null
                    : () {
                        if (_press?.childActive != true) {
                          widget.onLongPress?.call();
                        }
                      },
                onSecondaryTap: widget.onSecondaryTap,
                onSecondaryTapDown: widget.onSecondaryTapDown,
                onSecondaryTapUp: widget.onSecondaryTapUp,
                onTapDown: enabled
                    ? (_) {
                        if (_press?.childActive == true) return;
                        _press?.down(context);
                        _update(WidgetState.pressed, true);
                      }
                    : null,
                onTapUp: enabled
                    ? (_) {
                        _press?.up();
                        _update(WidgetState.pressed, false);
                      }
                    : null,
                onTapCancel: enabled
                    ? () {
                        _press?.cancel();
                        _update(WidgetState.pressed, false);
                      }
                    : null,
                child:
                    widget.pressBuilder?.call(
                      states,
                      _press ??= FluxPressController(this),
                      widget.child,
                    ) ??
                    widget.feedbackBuilder?.call(states, widget.child) ??
                    FluxStateLayer(states: states, child: widget.child),
              ),
            ),
          ),
        ),
      ),
    );
    if (widget.excludeFromSemantics) return detector;
    return Semantics(
      container: true,
      label: widget.semanticLabel,
      button: widget.toggled == null && widget.checked == null,
      toggled: widget.toggled,
      checked: widget.checked,
      mixed: widget.mixed,
      inMutuallyExclusiveGroup: widget.inMutuallyExclusiveGroup,
      selected: widget.selected,
      enabled: enabled,
      onTap: widget.onTap,
      onLongPress: widget.onLongPress,
      child: detector,
    );
  }
}
