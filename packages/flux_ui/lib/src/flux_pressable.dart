import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'control_press.dart';
import 'control_target.dart';
import 'flux_list_item.dart';
import 'flux_motion.dart';
import 'flux_swatch.dart';
import 'motion.dart';
import 'press_feedback.dart';

/// 自定义布局的单个操作。按压反馈只绘制在内容上方，不依赖外部表面或水波控制器。
class FluxPressable extends StatelessWidget {
  const FluxPressable({
    super.key,
    required this.onTap,
    this.child = const SizedBox.shrink(),
    this.onLongPress,
    this.onSecondaryTap,
    this.onSecondaryTapDown,
    this.onSecondaryTapUp,
    this.borderRadius,
    this.shape,
    this.focusNode,
    this.autofocus = false,
    this.canRequestFocus = true,
    this.mouseCursor,
    this.statesController,
    this.excludeFromSemantics = false,
    this.enableFeedback = true,
    this.hoverColor,
    this.pressedColor,
    this.overlayColor,
    this.quiet = false,
    this.pressStyle = FluxPressStyle.surface,
    this.containsActions = false,
    this.cardPress = false,
    this.semanticLabel,
    this.minimumTarget,
  });

  final Widget child;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final GestureTapDownCallback? onSecondaryTapDown;
  final GestureTapUpCallback? onSecondaryTapUp;
  final BorderRadiusGeometry? borderRadius;
  final ShapeBorder? shape;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool canRequestFocus;
  final MouseCursor? mouseCursor;
  final WidgetStatesController? statesController;
  final bool excludeFromSemantics;
  final bool enableFeedback;
  final Color? hoverColor;
  final Color? pressedColor;
  final WidgetStateProperty<Color?>? overlayColor;
  final bool quiet;
  final FluxPressStyle pressStyle;

  /// 内部按钮单独反馈，点击时不带动外层表面。
  final bool containsActions;

  /// 整张卡片对应单一操作时使用。底色、预览和标签一起收缩，热区不变。
  final bool cardPress;
  final String? semanticLabel;

  /// 触控热区下限，额外留白不参与轮廓和状态层的绘制。
  final double? minimumTarget;

  @override
  Widget build(BuildContext context) => FluxActionSurface(
    semanticLabel: semanticLabel,
    onTap: enableFeedback ? Feedback.wrapForTap(onTap, context) : onTap,
    onLongPress: enableFeedback
        ? Feedback.wrapForLongPress(onLongPress, context)
        : onLongPress,
    onSecondaryTap: onSecondaryTap,
    onSecondaryTapDown: onSecondaryTapDown,
    onSecondaryTapUp: onSecondaryTapUp,
    focusNode: focusNode,
    autofocus: autofocus,
    canRequestFocus: canRequestFocus,
    mouseCursor: mouseCursor,
    statesController: statesController,
    excludeFromSemantics: excludeFromSemantics,
    pressBuilder: (states, press, child) {
      Widget face = _feedback(context, states, press, child);
      if (cardPress) {
        face = _CardPress(
          enabled: !states.contains(WidgetState.disabled),
          controller: press,
          child: face,
        );
      }
      final target = minimumTarget;
      return target == null
          ? face
          : ControlTarget(minimum: target, expandWidth: false, child: face);
    },
    child: child,
  );

  Widget _feedback(
    BuildContext context,
    Set<WidgetState> states,
    FluxPressController press,
    Widget child,
  ) {
    final idle = states.contains(WidgetState.pressed)
        ? ({...states}..remove(WidgetState.pressed))
        : states;
    final feedback = FluxStateLayer.resolve(context, idle);
    final color =
        overlayColor?.resolve(idle) ??
        (idle.contains(WidgetState.hovered) ? hoverColor : null);
    final border =
        shape ??
        RoundedSuperellipseBorder(
          borderRadius: borderRadius ?? BorderRadius.zero,
        );
    return FluxPressFeedback(
      controller: press,
      containsActions: containsActions || cardPress,
      style: pressStyle,
      shape: border is OutlinedBorder
          ? border.copyWith(side: feedback.side)
          : border,
      enabled: !states.contains(WidgetState.disabled),
      restColor: color ?? feedback.fill,
      pressedColor:
          overlayColor?.resolve({...states, WidgetState.pressed}) ??
          pressedColor ??
          (quiet ? FluxSwatches.transparent : null),
      child: child,
    );
  }
}

class _CardPress extends StatefulWidget {
  const _CardPress({
    required this.enabled,
    required this.controller,
    required this.child,
  });

  final bool enabled;
  final FluxPressController controller;
  final Widget child;

  @override
  State<_CardPress> createState() => _CardPressState();
}

class _CardPressState extends State<_CardPress>
    with SingleTickerProviderStateMixin {
  // 只在落指时读取真实尺寸。长边越长，缩小比例越低，限制大卡片边缘的位移。
  double _travel = 0;
  late final _press = ControlPress(
    this,
    spring: const FluxSpring(dampingRatio: .8, stiffness: 600),
    onStart: () {
      final ratio = (context.size!.longestSide / 160).clamp(
        1.0,
        double.infinity,
      );
      _travel = .06 * 2 / (1 + ratio);
    },
  );

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _press.reduced =
        isReducedMotionEnabled(context) ||
        !TickerMode.valuesOf(context).enabled;
    return _press.listen(
      context,
      enabled: widget.enabled,
      acceptDown: () => !widget.controller.childActive,
      child: AnimatedBuilder(
        animation: _press.motion,
        child: widget.child,
        builder: (context, child) => Transform.scale(
          scale: 1 - _press.motion.value * _travel,
          transformHitTests: false,
          child: child,
        ),
      ),
    );
  }
}

/// 自定义整行操作和标准行共用轮廓。辅助按钮在独立作用域内自行响应。
class FluxListAction extends StatelessWidget {
  const FluxListAction({
    super.key,
    required this.onTap,
    required this.child,
    this.selected = false,
    this.onLongPress,
    this.onSecondaryTap,
    this.onSecondaryTapUp,
    this.focusNode,
    this.autofocus = false,
    this.statesController,
  });

  final VoidCallback? onTap;
  final Widget child;
  final bool selected;
  final VoidCallback? onLongPress;
  final VoidCallback? onSecondaryTap;
  final GestureTapUpCallback? onSecondaryTapUp;
  final FocusNode? focusNode;
  final bool autofocus;
  final WidgetStatesController? statesController;

  @override
  Widget build(BuildContext context) => FluxActionSurface(
    onTap: onTap,
    onLongPress: onLongPress,
    onSecondaryTap: onSecondaryTap,
    onSecondaryTapUp: onSecondaryTapUp,
    focusNode: focusNode,
    autofocus: autofocus,
    selected: selected ? true : null,
    statesController: statesController,
    pressBuilder: (states, press, content) =>
        FluxListFeedback(states: states, press: press, child: content),
    child: child,
  );
}
