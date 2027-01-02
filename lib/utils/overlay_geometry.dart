import 'package:flutter/widgets.dart';

/// 以实际接收浮层的 Overlay 为准。桌面标题栏和分栏导航都可能改变它的原点。
extension OverlayGeometry on OverlayState {
  RenderBox get overlayBox => context.findRenderObject()! as RenderBox;

  /// 把点击时记录的窗口坐标转换成浮层内的坐标。
  Rect globalToLocalRect(Rect globalRect) {
    final box = overlayBox;
    return Rect.fromPoints(
      box.globalToLocal(globalRect.topLeft),
      box.globalToLocal(globalRect.bottomRight),
    );
  }

  /// 从仍在树上的目标直接取得浮层内的边界，包含中间的缩放和平移。
  Rect boundsOf(RenderBox target) => MatrixUtils.transformRect(
    target.getTransformTo(overlayBox),
    Offset.zero & target.size,
  );
}
