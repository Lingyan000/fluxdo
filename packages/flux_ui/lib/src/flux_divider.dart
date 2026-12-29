import 'package:flutter/widgets.dart';

import 'flux_theme.dart';
import 'flux_theme_extension.dart';

@immutable
class FluxDividerStyle extends FluxThemeExtension<FluxDividerStyle> {
  const FluxDividerStyle({this.color, this.thickness, this.space});

  final Color? color;
  final double? thickness;
  final double? space;

  @override
  FluxDividerStyle copyWith({Color? color, double? thickness, double? space}) =>
      FluxDividerStyle(
        color: color ?? this.color,
        thickness: thickness ?? this.thickness,
        space: space ?? this.space,
      );

  @override
  FluxDividerStyle lerp(covariant FluxDividerStyle? other, double t) =>
      other == null
      ? this
      : FluxDividerStyle(
          color: Color.lerp(color, other.color, t),
          thickness: Tween<double>(
            begin: thickness ?? 1,
            end: other.thickness ?? 1,
          ).transform(t),
          space: Tween<double>(
            begin: space ?? 16,
            end: other.space ?? 16,
          ).transform(t),
        );

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxDividerStyle &&
          color == other.color &&
          thickness == other.thickness &&
          space == other.space;

  @override
  int get hashCode => Object.hash(color, thickness, space);
}

class FluxDivider extends StatelessWidget {
  const FluxDivider({
    super.key,
    this.height,
    this.color,
    this.thickness,
    this.indent,
    this.endIndent,
  }) : width = null,
       axis = Axis.horizontal;

  const FluxDivider.vertical({
    super.key,
    this.width,
    this.color,
    this.thickness,
    this.indent,
    this.endIndent,
  }) : height = null,
       axis = Axis.vertical;

  final Axis axis;
  final double? width;
  final double? height;
  final Color? color;
  final double? thickness;
  final double? indent;
  final double? endIndent;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final style = theme.extension<FluxDividerStyle>();
    final span = width ?? height ?? style?.space ?? 16;
    final stroke = thickness ?? style?.thickness ?? 1;
    final size = stroke == 0
        ? 1 / MediaQuery.devicePixelRatioOf(context)
        : stroke;
    final horizontal = axis == Axis.horizontal;
    return SizedBox(
      height: horizontal ? span : null,
      width: horizontal ? null : span,
      child: Center(
        child: Padding(
          padding: horizontal
              ? EdgeInsetsDirectional.only(
                  start: indent ?? 0,
                  end: endIndent ?? 0,
                )
              : EdgeInsets.only(top: indent ?? 0, bottom: endIndent ?? 0),
          child: SizedBox(
            height: horizontal ? size : double.infinity,
            width: horizontal ? double.infinity : size,
            child: ColoredBox(
              color: color ?? style?.color ?? theme.colors.border,
            ),
          ),
        ),
      ),
    );
  }
}
