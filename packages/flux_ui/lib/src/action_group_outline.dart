import 'package:flutter/widgets.dart';

/// 只移动按钮可见的边界。底色、状态层、描边和裁剪使用同一轮廓，
/// 排版和指针命中仍使用原来的矩形。
class ActionGroupOutline extends OutlinedBorder {
  ActionGroupOutline(this.base, this.bounds) : super(side: base.side);

  final OutlinedBorder base;
  final Rect Function(Rect) bounds;

  @override
  EdgeInsetsGeometry get dimensions => base.dimensions;

  @override
  ActionGroupOutline copyWith({BorderSide? side}) =>
      ActionGroupOutline(base.copyWith(side: side), bounds);

  @override
  ShapeBorder scale(double t) =>
      ActionGroupOutline(base.scale(t) as OutlinedBorder, bounds);

  @override
  Path getInnerPath(Rect rect, {TextDirection? textDirection}) =>
      base.getInnerPath(bounds(rect), textDirection: textDirection);

  @override
  Path getOuterPath(Rect rect, {TextDirection? textDirection}) =>
      base.getOuterPath(bounds(rect), textDirection: textDirection);

  @override
  void paint(Canvas canvas, Rect rect, {TextDirection? textDirection}) =>
      base.paint(canvas, bounds(rect), textDirection: textDirection);
}
