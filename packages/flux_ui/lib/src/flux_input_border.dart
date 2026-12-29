import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// 输入边框的外轮廓、描边、文字标签缺口由同一个形状计算。
abstract class FluxInputBorder extends ShapeBorder {
  const FluxInputBorder({required this.borderSide});
  final BorderSide borderSide;
  bool get isOutline;
  static const none = _NoBorder();

  FluxInputBorder copyWith({BorderSide? borderSide});

  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0,
    double gapPercentage = 0,
    TextDirection? textDirection,
  });
}

class _NoBorder extends FluxInputBorder {
  const _NoBorder() : super(borderSide: BorderSide.none);
  @override
  bool get isOutline => false;
  @override
  EdgeInsets get dimensions => EdgeInsets.zero;

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRect(rect);
  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRect(rect);

  @override
  _NoBorder copyWith({BorderSide? borderSide}) => this;
  @override
  _NoBorder scale(double t) => this;
  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0,
    double gapPercentage = 0,
    TextDirection? textDirection,
  }) {}
}

/// 底线不占用文本区域，粗细变化时输入基线不移动。
class FluxUnderlineBorder extends FluxInputBorder {
  const FluxUnderlineBorder({
    super.borderSide = const BorderSide(),
    this.borderRadius = BorderRadius.zero,
  });
  final BorderRadius borderRadius;

  @override
  bool get isOutline => false;
  @override
  EdgeInsets get dimensions => EdgeInsets.only(bottom: borderSide.width);
  @override
  FluxUnderlineBorder copyWith({
    BorderSide? borderSide,
    BorderRadius? borderRadius,
  }) => FluxUnderlineBorder(
    borderSide: borderSide ?? this.borderSide,
    borderRadius: borderRadius ?? this.borderRadius,
  );

  @override
  FluxUnderlineBorder scale(double t) => FluxUnderlineBorder(
    borderSide: borderSide.scale(t),
    borderRadius: borderRadius * t,
  );
  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is! FluxUnderlineBorder) return super.lerpFrom(a, t);
    return FluxUnderlineBorder(
      borderRadius: BorderRadius.lerp(a.borderRadius, borderRadius, t)!,
      borderSide: BorderSide.lerp(a.borderSide, borderSide, t),
    );
  }

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRRect(borderRadius.toRRect(rect));
  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      Path()..addRect(dimensions.deflateRect(rect));

  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0,
    double gapPercentage = 0,
    TextDirection? textDirection,
  }) {
    if (borderSide.style == BorderStyle.none) return;
    final y = rect.bottom - borderSide.width / 2;
    canvas.drawLine(
      Offset(rect.left, y),
      Offset(rect.right, y),
      borderSide.toPaint(),
    );
  }

  @override
  int get hashCode => Object.hash(borderRadius, borderSide);
  @override
  bool operator ==(Object other) =>
      other is FluxUnderlineBorder &&
      other.borderSide == borderSide &&
      other.borderRadius == borderRadius;
}

/// 超椭圆轮廓的输入框边框，用于与卡片、弹层、菜单等全局超椭圆形状对齐。
///
/// 保持 `isOutline == true`，支持浮动标签缺口裁切，并在 输入容器
/// 填充时自动沿超椭圆轮廓裁切底色。
class FluxOutlineBorder extends FluxInputBorder {
  const FluxOutlineBorder({
    super.borderSide = const BorderSide(),
    this.borderRadius = const BorderRadius.all(Radius.circular(12)),
    this.gapPadding = 4.0,
  }) : assert(gapPadding >= 0.0);

  final BorderRadius borderRadius;
  final double gapPadding;

  @override
  bool get isOutline => true;

  RoundedSuperellipseBorder get _shape =>
      RoundedSuperellipseBorder(borderRadius: borderRadius, side: borderSide);

  @override
  FluxOutlineBorder copyWith({
    BorderSide? borderSide,
    BorderRadius? borderRadius,
    double? gapPadding,
  }) => FluxOutlineBorder(
    borderSide: borderSide ?? this.borderSide,
    borderRadius: borderRadius ?? this.borderRadius,
    gapPadding: gapPadding ?? this.gapPadding,
  );

  @override
  EdgeInsetsGeometry get dimensions => EdgeInsets.all(borderSide.width);

  @override
  FluxOutlineBorder scale(double t) => FluxOutlineBorder(
    borderSide: borderSide.scale(t),
    borderRadius: borderRadius * t,
    gapPadding: gapPadding * t,
  );

  @override
  ShapeBorder? lerpFrom(ShapeBorder? a, double t) {
    if (a is FluxOutlineBorder) {
      return FluxOutlineBorder(
        borderSide: BorderSide.lerp(a.borderSide, borderSide, t),
        borderRadius: BorderRadius.lerp(a.borderRadius, borderRadius, t)!,
        gapPadding: a.gapPadding + (gapPadding - a.gapPadding) * t,
      );
    }
    return super.lerpFrom(a, t);
  }

  @override
  ShapeBorder? lerpTo(ShapeBorder? b, double t) {
    if (b is FluxOutlineBorder) {
      return FluxOutlineBorder(
        borderSide: BorderSide.lerp(borderSide, b.borderSide, t),
        borderRadius: BorderRadius.lerp(borderRadius, b.borderRadius, t)!,
        gapPadding: gapPadding + (b.gapPadding - gapPadding) * t,
      );
    }
    return super.lerpTo(b, t);
  }

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      _shape.getInnerPath(rect, textDirection: textDirection);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      _shape.getOuterPath(rect, textDirection: textDirection);

  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    double? gapStart,
    double gapExtent = 0.0,
    double gapPercentage = 0.0,
    TextDirection? textDirection,
  }) {
    if (borderSide.style == BorderStyle.none || borderSide.width <= 0) return;

    final double extent =
        gapStart == null || gapExtent <= 0 || gapPercentage <= 0
        ? 0.0
        : (gapExtent + gapPadding * 2) * gapPercentage.clamp(0.0, 1.0);
    if (extent <= 0.0) {
      _shape.paint(canvas, rect, textDirection: textDirection);
      return;
    }

    final double start = switch (textDirection ?? TextDirection.ltr) {
      TextDirection.ltr => gapStart! - gapPadding,
      TextDirection.rtl => gapStart! - gapExtent - gapPadding,
    };
    final double clampedLeft = math.max(rect.left, start);
    final double clampedRight = math.min(rect.right, start + extent);
    if (clampedRight <= clampedLeft) {
      _shape.paint(canvas, rect, textDirection: textDirection);
      return;
    }

    final double strokeAllowance = borderSide.width + 2.0;
    final Rect gapRect = Rect.fromLTRB(
      clampedLeft,
      rect.top - strokeAllowance,
      clampedRight,
      rect.top + strokeAllowance + 2.0,
    );
    final Path clipPath = Path.combine(
      PathOperation.difference,
      Path()..addRect(rect.inflate(strokeAllowance)),
      Path()..addRect(gapRect),
    );
    canvas.save();
    canvas.clipPath(clipPath);
    _shape.paint(canvas, rect, textDirection: textDirection);
    canvas.restore();
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is FluxOutlineBorder &&
          other.borderSide == borderSide &&
          other.borderRadius == borderRadius &&
          other.gapPadding == gapPadding;

  @override
  int get hashCode => Object.hash(borderSide, borderRadius, gapPadding);
}
