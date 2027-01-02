import 'dart:ui' show lerpDouble;

import 'package:flutter/widgets.dart';

import 'fab_press.dart';
import 'flux_edge_border.dart';
import 'flux_pressable.dart';
import 'flux_shapes.dart';
import 'flux_surface.dart';
import 'flux_theme.dart';
import 'flux_tooltip.dart';
import 'flux_theme_extension.dart';
import 'motion.dart';

@immutable
class FluxFloatingButtonStyle
    extends FluxThemeExtension<FluxFloatingButtonStyle> {
  const FluxFloatingButtonStyle({
    this.shape,
    this.backgroundColor,
    this.foregroundColor,
    this.elevation,
  });
  final ShapeBorder? shape;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final double? elevation;

  @override
  FluxFloatingButtonStyle copyWith({
    ShapeBorder? shape,
    Color? backgroundColor,
    Color? foregroundColor,
    double? elevation,
  }) => FluxFloatingButtonStyle(
    shape: shape ?? this.shape,
    backgroundColor: backgroundColor ?? this.backgroundColor,
    foregroundColor: foregroundColor ?? this.foregroundColor,
    elevation: elevation ?? this.elevation,
  );

  @override
  FluxFloatingButtonStyle lerp(
    covariant FluxFloatingButtonStyle? other,
    double t,
  ) => other == null
      ? this
      : FluxFloatingButtonStyle(
          shape: ShapeBorder.lerp(shape, other.shape, t),
          backgroundColor: Color.lerp(
            backgroundColor,
            other.backgroundColor,
            t,
          ),
          foregroundColor: Color.lerp(
            foregroundColor,
            other.foregroundColor,
            t,
          ),
          elevation: lerpDouble(elevation, other.elevation, t),
        );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxFloatingButtonStyle &&
          shape == other.shape &&
          backgroundColor == other.backgroundColor &&
          foregroundColor == other.foregroundColor &&
          elevation == other.elevation;

  @override
  int get hashCode =>
      Object.hash(shape, backgroundColor, foregroundColor, elevation);
}

extension FluxFloatingButtonStyleDefaults on FluxThemeData {
  FluxFloatingButtonStyle get floatingActionButtonTheme =>
      extension<FluxFloatingButtonStyle>() ?? const FluxFloatingButtonStyle();
}

/// 浮动入口位于内容上层。仅跨页共享的操作需要设置相同的 heroTag。
class FluxFloatingButton extends StatelessWidget {
  const FluxFloatingButton({
    super.key,
    required this.onPressed,
    this.child,
    this.tooltip,
    this.heroTag,
    this.elevation,
  }) : small = false;
  const FluxFloatingButton.small({
    super.key,
    required this.onPressed,
    this.child,
    this.tooltip,
    this.heroTag,
    this.elevation,
  }) : small = true;
  final VoidCallback? onPressed;
  final Widget? child;
  final String? tooltip;
  final Object? heroTag;
  final double? elevation;
  final bool small;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final style = theme.floatingActionButtonTheme;
    final palette = theme.colorScheme;
    final background = style.backgroundColor ?? palette.primaryContainer;
    final shape =
        style.shape ??
        FluxEdgeBorder.resolve(
          context,
          borderRadius: theme.shapes.borderRadius(FluxShapes.fullThreshold),
          surface: background,
        );
    Widget button = FluxPressable(
      quiet: !isReducedMotionEnabled(context),
      semanticLabel: tooltip,
      onTap: onPressed,
      shape: shape,
      minimumTarget: small ? theme.density.minTarget : null,
      child: FluxSurface(
        shape: shape,
        elevation: onPressed == null
            ? 0
            : elevation ?? style.elevation ?? (small ? 3 : 6),
        color: background,
        child: SizedBox.square(
          dimension: small ? 40 : 56,
          child: IconTheme.merge(
            data: IconThemeData(
              color: onPressed == null
                  ? theme.colors.disabled
                  : style.foregroundColor ?? palette.onPrimaryContainer,
              size: 24,
            ),
            child: Center(child: child),
          ),
        ),
      ),
    );
    button = FabPress(enabled: onPressed != null, child: button);
    if (tooltip case final label?) {
      button = FluxTooltip(
        message: label,
        excludeFromSemantics: true,
        child: button,
      );
    }
    return heroTag == null ? button : Hero(tag: heroTag!, child: button);
  }
}
