import 'package:flutter/widgets.dart';

import 'flux_theme.dart';
import 'motion.dart';

/// 复用平台的悬停、长按和互斥逻辑。标签已由按钮提供时不会重复朗读。
class FluxTooltip extends StatelessWidget {
  const FluxTooltip({
    super.key,
    required this.message,
    required this.child,
    this.waitDuration,
    this.preferBelow,
    this.excludeFromSemantics = false,
    this.onTriggered,
    this.triggerMode = TooltipTriggerMode.longPress,
  });

  final String message;
  final Widget child;
  final Duration? waitDuration;
  final bool? preferBelow;
  final bool excludeFromSemantics;
  final TooltipTriggeredCallback? onTriggered;

  /// 已有触摸预览的控件可关闭长按触发，保留鼠标悬停和读屏名称。
  final TooltipTriggerMode triggerMode;

  @override
  Widget build(BuildContext context) {
    if (message.isEmpty) return child;
    if (Overlay.maybeOf(context) == null) {
      return excludeFromSemantics
          ? child
          : Semantics(tooltip: message, child: child);
    }
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final reduced = isReducedMotionEnabled(context);
    final scope = context
        .dependOnInheritedWidgetOfExactType<FluxTooltipTheme>();
    return RawTooltip(
      semanticsTooltip: excludeFromSemantics ? null : message,
      hoverDelay:
          waitDuration ??
          scope?.waitDuration ??
          const Duration(milliseconds: 500),
      onTriggered: onTriggered,
      triggerMode: triggerMode,
      positionDelegate: (position) => positionDependentBox(
        size: position.overlaySize,
        childSize: position.tooltipSize,
        target: position.target,
        verticalOffset: position.targetSize.height / 2 + 6,
        preferBelow: preferBelow ?? scope?.preferBelow ?? true,
      ),
      animationStyle: reduced
          ? AnimationStyle.noAnimation
          : const AnimationStyle(),
      tooltipBuilder: (_, animation) => FadeTransition(
        opacity: animation,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.inverseSurface,
            borderRadius: theme.shapes.borderRadius(8),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            child: ExcludeSemantics(
              child: Text(
                message,
                style: theme.text.detail.copyWith(
                  color: colors.onInverseSurface,
                ),
              ),
            ),
          ),
        ),
      ),
      child: child,
    );
  }
}

class FluxTooltipTheme extends InheritedTheme {
  const FluxTooltipTheme({
    super.key,
    this.waitDuration,
    this.preferBelow,
    required super.child,
  });

  final Duration? waitDuration;
  final bool? preferBelow;

  @override
  Widget wrap(BuildContext context, Widget child) => FluxTooltipTheme(
    waitDuration: waitDuration,
    preferBelow: preferBelow,
    child: child,
  );

  @override
  bool updateShouldNotify(FluxTooltipTheme oldWidget) =>
      oldWidget.waitDuration != waitDuration ||
      oldWidget.preferBelow != preferBelow;
}
