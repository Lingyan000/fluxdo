import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_theme.dart';

/// 按钮、列表项和单选行共用的反馈层。始终占据同一块命中区域。
class FluxStateLayer extends StatelessWidget {
  const FluxStateLayer({
    super.key,
    required this.child,
    required this.states,
    this.shape,
    this.ink,
  });

  final Widget child;
  final Set<WidgetState> states;
  final OutlinedBorder? shape;
  final Color? ink;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colors;
    final enabled = !states.contains(WidgetState.disabled);
    final focus = enabled && states.contains(WidgetState.focused);
    final alpha = !enabled
        ? 0.0
        : states.contains(WidgetState.pressed)
        ? .12
        : states.contains(WidgetState.hovered)
        ? .06
        : 0.0;
    return DecoratedBox(
      position: DecorationPosition.foreground,
      decoration: ShapeDecoration(
        shape: (shape ?? const RoundedRectangleBorder()).copyWith(
          side: focus
              ? BorderSide(color: ink ?? colors.accent, width: 2)
              : BorderSide.none,
        ),
        color: (ink ?? colors.foreground).withValues(alpha: alpha),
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
    this.autofocus = false,
    this.toggled,
    this.semanticLabel,
    this.feedbackBuilder,
  });

  final VoidCallback? onTap;
  final Widget child;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool? toggled;
  final String? semanticLabel;

  /// 有形变的按钮自行安排反馈层，行控件默认在原位叠加反馈。
  final Widget Function(Set<WidgetState> states, Widget child)? feedbackBuilder;

  @override
  State<FluxActionSurface> createState() => _FluxActionSurfaceState();
}

class _FluxActionSurfaceState extends State<FluxActionSurface> {
  final _states = <WidgetState>{};

  void _update(WidgetState state, bool active) {
    if (!mounted || _states.contains(state) == active) return;
    setState(() => active ? _states.add(state) : _states.remove(state));
  }

  @override
  void didUpdateWidget(FluxActionSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onTap == null) _states.clear();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onTap != null;
    return Semantics(
      container: true,
      label: widget.semanticLabel,
      button: widget.toggled == null,
      toggled: widget.toggled,
      enabled: enabled,
      onTap: widget.onTap,
      child: FocusableActionDetector(
        enabled: enabled,
        focusNode: widget.focusNode,
        autofocus: widget.autofocus,
        mouseCursor: enabled
            ? SystemMouseCursors.click
            : SystemMouseCursors.basic,
        onShowFocusHighlight: (v) => _update(WidgetState.focused, v),
        onShowHoverHighlight: (v) => _update(WidgetState.hovered, v),
        shortcuts: const {
          SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
              ActivateIntent(),
          SingleActivator(
            LogicalKeyboardKey.numpadEnter,
            includeRepeats: false,
          ): ActivateIntent(),
          SingleActivator(LogicalKeyboardKey.space, includeRepeats: false):
              ActivateIntent(),
        },
        actions: {
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) => widget.onTap?.call(),
          ),
        },
        child: GestureDetector(
          excludeFromSemantics: true,
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          onTapDown: enabled ? (_) => _update(WidgetState.pressed, true) : null,
          onTapUp: enabled ? (_) => _update(WidgetState.pressed, false) : null,
          onTapCancel: enabled
              ? () => _update(WidgetState.pressed, false)
              : null,
          child:
              widget.feedbackBuilder?.call(_states, widget.child) ??
              FluxStateLayer(states: _states, child: widget.child),
        ),
      ),
    );
  }
}
