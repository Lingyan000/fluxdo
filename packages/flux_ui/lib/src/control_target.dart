import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 为视觉控件保留独立热区。父级紧约束比目标更小时，优先压缩空白。
/// 命中、焦点和语义由外层操作控件负责。
class ControlTarget extends SingleChildRenderObjectWidget {
  const ControlTarget({
    super.key,
    required this.minimum,
    required this.expandWidth,
    required super.child,
  });

  final double minimum;
  final bool expandWidth;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      RenderControlTarget(minimum, expandWidth);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderControlTarget renderObject,
  ) {
    renderObject.update(minimum, expandWidth);
  }
}

class RenderControlTarget extends RenderShiftedBox {
  RenderControlTarget(this._minimum, this._expandWidth) : super(null);

  double _minimum;
  bool _expandWidth;

  void update(double minimum, bool expandWidth) {
    if (minimum == _minimum && expandWidth == _expandWidth) return;
    _minimum = minimum;
    _expandWidth = expandWidth;
    markNeedsLayout();
  }

  BoxConstraints _inside(BoxConstraints c) =>
      c.copyWith(minHeight: 0, minWidth: _expandWidth ? c.minWidth : 0);

  Size _outside(BoxConstraints c, Size size) => c.constrain(
    Size(math.max(size.width, _minimum), math.max(size.height, _minimum)),
  );

  @override
  double computeMinIntrinsicWidth(double height) =>
      math.max(_minimum, child!.getMinIntrinsicWidth(height));

  @override
  double computeMaxIntrinsicWidth(double height) =>
      math.max(_minimum, child!.getMaxIntrinsicWidth(height));

  @override
  double computeMinIntrinsicHeight(double width) =>
      math.max(_minimum, child!.getMinIntrinsicHeight(width));

  @override
  double computeMaxIntrinsicHeight(double width) =>
      math.max(_minimum, child!.getMaxIntrinsicHeight(width));

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      _outside(constraints, child!.getDryLayout(_inside(constraints)));

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) {
    final inside = _inside(constraints);
    final distance = child!.getDryBaseline(inside, baseline);
    if (distance == null) return null;
    final childSize = child!.getDryLayout(inside);
    return distance +
        (_outside(constraints, childSize).height - childSize.height) / 2;
  }

  @override
  void performLayout() {
    child!.layout(_inside(constraints), parentUsesSize: true);
    size = _outside(constraints, child!.size);
    final data = child!.parentData! as BoxParentData;
    data.offset = Alignment.center.alongOffset(size - child!.size as Offset);
  }
}
