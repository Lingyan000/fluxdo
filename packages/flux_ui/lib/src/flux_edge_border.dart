import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'flux_theme.dart';

/// 给悬浮控件的整块表面绘制方向高光。只画一条内描边，不采样背景。
class FluxEdgeBorder extends RoundedSuperellipseBorder {
  const FluxEdgeBorder({required super.side, required super.borderRadius})
    : _direction = 1;

  const FluxEdgeBorder._({
    required super.side,
    required super.borderRadius,
    required double direction,
  }) : _direction = direction;

  // 与主题实线交接时逐渐拉平明暗差，避免首帧瞬间变成等亮描边。
  final double _direction;

  /// 亮度由实际底色决定。高对比度下保留清晰的实线。
  static RoundedSuperellipseBorder resolve(
    BuildContext context, {
    required BorderRadiusGeometry borderRadius,
    Color? surface,
    double intensity = 1,
  }) {
    assert(intensity >= 0 && intensity <= 1);
    final theme = FluxTheme.of(context);
    if (MediaQuery.highContrastOf(context)) {
      return RoundedSuperellipseBorder(
        borderRadius: borderRadius,
        side: BorderSide(color: theme.colors.foreground.withValues(alpha: .7)),
      );
    }
    final darkTheme = theme.brightness == Brightness.dark;
    final dark = surface == null ? darkTheme : surface.computeLuminance() < .5;
    final light = darkTheme
        ? theme.colors.foreground
        : theme.colorScheme.surfaceContainerLowest;
    return FluxEdgeBorder(
      borderRadius: borderRadius,
      side: BorderSide(
        color: light.withValues(alpha: (dark ? .24 : .90) * intensity),
        width: .8,
      ),
    );
  }

  @override
  FluxEdgeBorder copyWith({
    BorderSide? side,
    BorderRadiusGeometry? borderRadius,
  }) => FluxEdgeBorder._(
    side: side ?? this.side,
    borderRadius: borderRadius ?? this.borderRadius,
    direction: _direction,
  );

  @override
  FluxEdgeBorder scale(double t) =>
      copyWith(side: side.scale(t), borderRadius: borderRadius * t);

  @override
  bool operator ==(Object other) =>
      other is FluxEdgeBorder &&
      super == other &&
      _direction == other._direction;

  @override
  int get hashCode => Object.hash(super.hashCode, _direction);

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is! RoundedSuperellipseBorder) return super.lerpFrom(a, t);
    final start = a is FluxEdgeBorder
        ? a._direction
        : a.side.style == BorderStyle.none
        ? 1.0
        : 0.0;
    return FluxEdgeBorder._(
      side: BorderSide.lerp(a.side, side, t),
      borderRadius: BorderRadiusGeometry.lerp(a.borderRadius, borderRadius, t)!,
      direction: ui.lerpDouble(start, _direction, t)!.clamp(0.0, 1.0),
    );
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    if (side.color.a == 0 ||
        side.style == BorderStyle.none ||
        side.width <= 0 ||
        rect.shortestSide <= side.width) {
      return;
    }
    final edge = borderRadius.resolve(textDirection).toRSuperellipse(rect);
    canvas.drawRSuperellipse(edge.deflate(side.width / 2), strokePaint(rect));
  }

  /// 自定义轮廓同样以整个表面的包围盒定位高光。
  Paint strokePaint(Rect rect) {
    final light = side.color;
    final base = light.withValues(alpha: light.a * (1 - .84 * _direction));
    final reflected = light.withValues(alpha: light.a * (1 - .43 * _direction));
    // 渐变在长、短边上的投影相同，组合胶囊变宽后高光仍停在斜对角。
    final slope = Offset(rect.height, rect.width);
    final half = slope * (rect.width * rect.height / slope.distanceSquared);
    return side.toPaint()
      ..color = light.withValues(alpha: 1)
      ..shader = ui.Gradient.linear(
        rect.center - half,
        rect.center + half,
        [light, light, base, base, reflected, reflected],
        const [0, .15, .4, .6, .85, 1],
      );
  }
}
