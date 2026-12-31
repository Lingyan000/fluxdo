import 'package:flutter/widgets.dart';

/// 顶栏只跟随正文的有效行程。越界时仍把原始位移留给回弹、刷新和分页。
extension FluxScrollMetrics on ScrollMetrics {
  /// 视口上方已有的正文长度。倒序列表的顶部对应滚动范围的末端。
  double get extentAboveViewport {
    if (!hasPixels ||
        !hasContentDimensions ||
        maxScrollExtent <= minScrollExtent) {
      return 0;
    }
    final offset = pixels.clamp(minScrollExtent, maxScrollExtent);
    return switch (axisDirection) {
      AxisDirection.down => offset - minScrollExtent,
      AxisDirection.up => maxScrollExtent - offset,
      AxisDirection.right || AxisDirection.left => 0,
    };
  }
}
