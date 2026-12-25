import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'flux_shapes.dart';
import 'flux_theme.dart';
import 'motion.dart';

enum FluxButtonVariant { filled, tonal, plain }

/// 主要、次要和轻量操作共用相同的命中范围和键盘行为。
class FluxButton extends StatelessWidget {
  static const _height = 40.0;

  const FluxButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.variant = FluxButtonVariant.filled,
    this.focusNode,
    this.semanticLabel,
  });

  final VoidCallback? onPressed;
  final Widget child;
  final FluxButtonVariant variant;
  final FocusNode? focusNode;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final enabled = onPressed != null;
    final (background, foreground) = switch (variant) {
      FluxButtonVariant.filled => (colors.accent, colors.onAccent),
      FluxButtonVariant.tonal => (colors.tonal, colors.onTonal),
      FluxButtonVariant.plain => (null, colors.accent),
    };
    final ink = enabled ? foreground : colors.disabled;
    final fill = enabled || background == null
        ? background
        : colors.foreground.withValues(alpha: .12);
    // 胶囊半径从实际可见的上限开始插值，避免按下后前几帧看不到形变。
    final radius = theme.shapes
        .resolve(FluxShapes.fullThreshold)
        .clamp(0.0, _height / 2);
    final reduced = isReducedMotionEnabled(context);
    return FluxActionSurface(
      onTap: onPressed,
      focusNode: focusNode,
      semanticLabel: semanticLabel,
      feedbackBuilder: (states, content) {
        final pressed = states.contains(WidgetState.pressed);
        // 动画只改轮廓。触控热区、文字和焦点位置不随圆角变化。
        return Padding(
          padding: EdgeInsets.symmetric(
            vertical: (theme.density.minTarget - _height) / 2,
          ),
          child: TweenAnimationBuilder<double>(
            key: ValueKey(reduced),
            duration: reduced
                ? Duration.zero
                : const Duration(milliseconds: 180),
            curve: Curves.fastOutSlowIn,
            tween: Tween(end: pressed ? 1 : 0),
            builder: (context, t, child) {
              final shape = RoundedSuperellipseBorder(
                borderRadius: BorderRadius.lerp(
                  BorderRadius.circular(radius),
                  theme.shapes.borderRadius(8),
                  t,
                )!,
              );
              return FluxStateLayer(
                shape: shape,
                states: states,
                ink: ink,
                child: DecoratedBox(
                  decoration: ShapeDecoration(shape: shape, color: fill),
                  child: child,
                ),
              );
            },
            child: content,
          ),
        );
      },
      child: Container(
        constraints: const BoxConstraints(minHeight: _height, minWidth: 64),
        padding: EdgeInsets.symmetric(
          horizontal: variant == FluxButtonVariant.plain
              ? 12
              : FluxSpacing.large,
          vertical: 10,
        ),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: IconTheme.merge(
            data: IconThemeData(size: 18, color: ink),
            child: DefaultTextStyle(
              textAlign: TextAlign.center,
              style: theme.text.label.copyWith(color: ink),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}
