import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'theme_style.dart';

/// 右下角露出第二层油墨。两色都收在原来的轮廓内，不改变命中区或挤占相邻控件。
class OverprintBorder extends RoundedSuperellipseBorder {
  const OverprintBorder({required this.ink, super.borderRadius, super.side});

  final Color ink;

  static double shift(Rect rect) => math.min(2.0, rect.shortestSide * .1);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    super.paint(canvas, rect, textDirection: textDirection);
    if (rect.shortestSide < 4 || ink.a == 0) return;
    final offset = shift(rect);
    final outer = getOuterPath(rect, textDirection: textDirection);
    final plates = Path()
      ..fillType = PathFillType.evenOdd
      ..addPath(outer, Offset.zero)
      ..addPath(outer, Offset(-offset, -offset));
    canvas.save();
    canvas.clipPath(outer);
    canvas.drawPath(plates, Paint()..color = ink);
    canvas.restore();
  }

  @override
  OverprintBorder copyWith({
    BorderSide? side,
    BorderRadiusGeometry? borderRadius,
  }) => OverprintBorder(
    ink: ink,
    borderRadius: borderRadius ?? this.borderRadius,
    side: side ?? this.side,
  );

  @override
  ShapeBorder scale(double t) => OverprintBorder(
    ink: ink.withValues(alpha: ink.a * t.clamp(0.0, 1.0)),
    borderRadius: borderRadius * t,
    side: side.scale(t),
  );

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is! RoundedSuperellipseBorder) return super.lerpFrom(a, t);
    return OverprintBorder(
      ink: Color.lerp(a is OverprintBorder ? a.ink : null, ink, t)!,
      borderRadius: BorderRadiusGeometry.lerp(a.borderRadius, borderRadius, t),
      side: BorderSide.lerp(a.side, side, t),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OverprintBorder && super == other && other.ink == ink;

  @override
  int get hashCode => Object.hash(super.hashCode, ink);
}

/// 保留原有超椭圆轮廓和命中范围，在描边内侧收一道釉色亮边。
class GlazedBorder extends RoundedSuperellipseBorder {
  const GlazedBorder({required this.glint, super.borderRadius, super.side});

  final Color glint;

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {
    super.paint(canvas, rect, textDirection: textDirection);
    if (rect.shortestSide <= 4 || glint.a == 0) return;
    final edge = borderRadius.resolve(textDirection).toRSuperellipse(rect);
    final depth = math.min(rect.height * .48, 16.0);
    canvas.drawRSuperellipse(
      edge.deflate(side.strokeInset + .5),
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [glint, glint.withValues(alpha: 0)],
        ).createShader(Rect.fromLTWH(rect.left, rect.top, rect.width, depth)),
    );
  }

  @override
  GlazedBorder copyWith({
    BorderSide? side,
    BorderRadiusGeometry? borderRadius,
  }) => GlazedBorder(
    glint: glint,
    borderRadius: borderRadius ?? this.borderRadius,
    side: side ?? this.side,
  );

  @override
  ShapeBorder scale(double t) => GlazedBorder(
    glint: glint.withValues(alpha: glint.a * t.clamp(0.0, 1.0)),
    borderRadius: borderRadius * t,
    side: side.scale(t),
  );

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is! RoundedSuperellipseBorder) return super.lerpFrom(a, t);
    return GlazedBorder(
      glint: Color.lerp(a is GlazedBorder ? a.glint : null, glint, t)!,
      borderRadius: BorderRadiusGeometry.lerp(a.borderRadius, borderRadius, t),
      side: BorderSide.lerp(a.side, side, t),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is GlazedBorder && super == other && other.glint == glint;

  @override
  int get hashCode => Object.hash(super.hashCode, glint);
}

/// 搜索栏、选中项、卡片和悬浮按钮使用同一套亮边。
RoundedSuperellipseBorder detailBorder(
  DetailStyle detail,
  FluxPalette scheme, {
  required BorderRadiusGeometry borderRadius,
  BorderSide side = BorderSide.none,
  double opacity = 1,
}) {
  if (detail != DetailStyle.glaze) {
    return RoundedSuperellipseBorder(borderRadius: borderRadius, side: side);
  }
  final light = scheme.brightness == Brightness.light;
  return GlazedBorder(
    borderRadius: borderRadius,
    side: side,
    glint: (light ? scheme.surfaceBright : scheme.onSurface).withValues(
      alpha: (light ? .93 : .2) * opacity,
    ),
  );
}

/// 中间一根主刻度，两侧各一根短刻度。保持原来未读点的占位。
Iterable<Rect> dialMarks(Rect slot) sync* {
  for (final index in [-1, 0, 1]) {
    yield Rect.fromCenter(
      center: slot.center + Offset(index * slot.width * .38, 0),
      width: slot.width * .2,
      height: slot.height * (index == 0 ? 1 : .55),
    );
  }
}

/// 标签页选中标记：标签下方居中的一小段短横。
class ShortBarTabIndicator extends Decoration {
  const ShortBarTabIndicator({
    required this.color,
    this.width = 18,
    this.thickness = 2,
    this.dial = false,
  });

  final Color color;
  final double width;
  final double thickness;
  final bool dial;

  @override
  BoxPainter createBoxPainter([VoidCallback? onChanged]) =>
      _ShortBarPainter(this);
}

class _ShortBarPainter extends BoxPainter {
  _ShortBarPainter(this.decoration);

  final ShortBarTabIndicator decoration;

  @override
  void paint(Canvas canvas, Offset offset, ImageConfiguration configuration) {
    final size = configuration.size;
    if (size == null) return;
    final w = math.min(decoration.width, size.width);
    final rect = Rect.fromLTWH(
      offset.dx + (size.width - w) / 2,
      offset.dy + size.height - decoration.thickness,
      w,
      decoration.thickness,
    );
    if (decoration.dial) {
      final paint = Paint()..color = decoration.color;
      for (final mark in dialMarks(rect)) {
        canvas.drawRect(mark, paint);
      }
      return;
    }
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, Radius.circular(decoration.thickness)),
      Paint()..color = decoration.color,
    );
  }
}

/// 导航选中标记的形状：只在指示区底部居中画一段短横（其余透明）。
///
/// 底部导航把指示器当成 `ShapeDecoration` 填充；用这个形状替换胶囊后，
/// 填充的只有短横本身，滑动动画、位置计算都不用改。
class ShortBarIndicatorShape extends OutlinedBorder {
  const ShortBarIndicatorShape({
    this.width = 16,
    this.thickness = 3,
    this.dial = false,
    super.side,
  });

  final double width;
  final double thickness;
  final bool dial;

  Rect _bar(Rect rect) {
    final w = math.min(width, rect.width);
    return Rect.fromLTWH(
      rect.center.dx - w / 2,
      rect.bottom - thickness,
      w,
      thickness,
    );
  }

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      getOuterPath(rect, textDirection: textDirection);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) {
    final path = Path();
    if (dial) {
      for (final tick in dialMarks(_bar(rect))) {
        path.addRect(tick);
      }
    } else {
      path.addRRect(
        RRect.fromRectAndRadius(_bar(rect), Radius.circular(thickness / 2)),
      );
    }
    return path;
  }

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) {}

  @override
  ShortBarIndicatorShape copyWith({BorderSide? side}) => ShortBarIndicatorShape(
    width: width,
    thickness: thickness,
    dial: dial,
    side: side ?? this.side,
  );

  @override
  ShapeBorder scale(double t) => ShortBarIndicatorShape(
    width: width * t,
    thickness: thickness * t,
    dial: dial,
    side: side.scale(t),
  );

  @override
  bool operator ==(Object other) =>
      other is ShortBarIndicatorShape &&
      other.width == width &&
      other.thickness == thickness &&
      other.dial == dial &&
      other.side == side;

  @override
  int get hashCode => Object.hash(width, thickness, side, dial);
}
