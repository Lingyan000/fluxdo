import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 在行内或横向滚动视口里按最长项等分，普通页面直接使用可用宽度。
/// 只在宽度无上限时测量内容，有限宽度下避免额外的固有尺寸遍历。
class ButtonGroupWidth extends SingleChildRenderObjectWidget {
  const ButtonGroupWidth({super.key, required super.child});

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderGroupWidth();
}

class _RenderGroupWidth extends RenderProxyBox {
  BoxConstraints _resolve(BoxConstraints bounds) => bounds.hasBoundedWidth
      ? bounds
      : bounds.tighten(width: child!.getMaxIntrinsicWidth(bounds.maxHeight));

  @override
  Size computeDryLayout(BoxConstraints constraints) =>
      child!.getDryLayout(_resolve(constraints));

  @override
  double? computeDryBaseline(
    BoxConstraints constraints,
    TextBaseline baseline,
  ) => child!.getDryBaseline(_resolve(constraints), baseline);

  @override
  void performLayout() {
    child!.layout(_resolve(constraints), parentUsesSize: true);
    size = child!.size;
  }
}
