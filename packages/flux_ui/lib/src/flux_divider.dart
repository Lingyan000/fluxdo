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
            begin: thickness ?? 0,
            end: other.thickness ?? 0,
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
  /// 普通操作组之间的总占位，菜单定位和实际绘制共用同一个值。
  static const double groupHeight = 10;

  const FluxDivider({
    super.key,
    this.height,
    this.color,
    this.thickness,
    this.indent,
    this.endIndent,
  }) : _region = false,
       width = null,
       axis = Axis.horizontal;

  const FluxDivider.vertical({
    super.key,
    this.width,
    this.color,
    this.thickness,
    this.indent,
    this.endIndent,
  }) : _region = false,
       height = null,
       axis = Axis.vertical;

  /// 连续内容之间的细线。占位与线宽分开，换屏时不改变行高。
  const FluxDivider.list({
    Key? key,
    double height = 1,
    double indent = 0,
    double endIndent = 0,
    Color? color,
  }) : this(
         key: key,
         height: height,
         indent: indent,
         endIndent: endIndent,
         color: color,
       );

  /// 相邻操作组之间留白，线段与组内内容对齐。
  const FluxDivider.group({
    Key? key,
    double height = groupHeight,
    double indent = FluxSpacing.medium,
    double endIndent = FluxSpacing.medium,
  }) : this(key: key, height: height, indent: indent, endIndent: endIndent);

  /// 独立视口的边界。默认保留一个逻辑像素的布局空间。
  const FluxDivider.region({super.key, this.axis = Axis.horizontal})
    : _region = true,
      width = axis == Axis.vertical ? 1 : null,
      height = axis == Axis.horizontal ? 1 : null,
      thickness = null,
      color = null,
      indent = null,
      endIndent = null;

  final bool _region;
  final Axis axis;
  final double? width;
  final double? height;
  final Color? color;
  final double? thickness;
  final double? indent;
  final double? endIndent;

  /// 自绘列表和装饰边框共用相同的线宽、主题色和高对比度策略。
  static BorderSide listSideOf(BuildContext context, {Color? color}) =>
      _sideOf(context, region: false, color: color);

  static BorderSide regionSideOf(BuildContext context) =>
      _sideOf(context, region: true);

  static double _pixel(BuildContext context) =>
      1 / (MediaQuery.maybeDevicePixelRatioOf(context) ?? 1);

  static BorderSide _sideOf(
    BuildContext context, {
    required bool region,
    double? thickness,
    Color? color,
  }) {
    final theme = FluxTheme.of(context);
    final style = theme.extension<FluxDividerStyle>();
    final stroke = thickness ?? style?.thickness ?? 0;
    final border = theme.colors.border;
    return BorderSide(
      width: stroke == 0 ? _pixel(context) : stroke,
      color:
          color ??
          style?.color ??
          (MediaQuery.highContrastOf(context)
              ? theme.colors.outline
              : border.withValues(alpha: border.a * (region ? .8 : .65))),
    );
  }

  @override
  Widget build(BuildContext context) {
    final span =
        width ??
        height ??
        FluxTheme.of(context).extension<FluxDividerStyle>()?.space ??
        16;
    final side = _sideOf(
      context,
      region: _region,
      color: color,
      thickness: thickness,
    );
    final horizontal = axis == Axis.horizontal;
    // 偶数像素的槽内居中一像素细线时，半像素起点会把线分摊到两行。
    // 仅补齐起点需要的半个像素，父布局给出更多空间时仍在中央。
    final pixel = _pixel(context);
    final gap = (span - side.width) / pixel;
    final bias = gap > 0 && gap.isFinite ? (gap / 2).round() * 2 - gap : 0.0;
    final before = bias > 0 ? bias * pixel : 0.0;
    final after = bias < 0 ? -bias * pixel : 0.0;
    return SizedBox(
      height: horizontal ? span : null,
      width: horizontal ? null : span,
      child: Center(
        child: Padding(
          padding: horizontal
              ? EdgeInsetsDirectional.only(
                  start: indent ?? 0,
                  end: endIndent ?? 0,
                  top: before,
                  bottom: after,
                )
              : EdgeInsets.only(
                  top: indent ?? 0,
                  bottom: endIndent ?? 0,
                  left: before,
                  right: after,
                ),
          child: SizedBox(
            height: horizontal ? side.width : double.infinity,
            width: horizontal ? double.infinity : side.width,
            child: ColoredBox(color: side.color),
          ),
        ),
      ),
    );
  }
}
