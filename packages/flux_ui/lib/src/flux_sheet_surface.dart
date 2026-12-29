import 'package:flutter/widgets.dart';

import 'flux_sheet_corners.dart';
import 'flux_surface.dart';

/// 内容定高的弹层共用这层表面。可变高度的面板另由拖动进度决定边距。
class FluxSheetSurface extends StatelessWidget {
  const FluxSheetSurface({
    super.key,
    required this.color,
    this.borderRadius,
    this.maxHeightFactor,
    required this.child,
  });

  final Color color;

  /// 外层已计算边距和裁切时使用。切换全屏时保留同一棵内容子树。
  final BorderRadiusGeometry? borderRadius;

  /// 按内容定高时的占屏上限。由父级分配高度的面板沿用父级约束。
  final double? maxHeightFactor;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final corners = borderRadius == null
          ? FluxSheetCorners.of(context, width: bounds.maxWidth)
          : null;
      final gap = corners?.gap ?? 0.0;
      final surface = Padding(
        padding: EdgeInsets.fromLTRB(gap, 0, gap, gap),
        // 底色、滚动内容和磨砂标题共用最外侧的一次裁切。贴底后只有下角
        // 归零，始终沿同一条连续曲线裁切上角，拖动中也不更换内容子树。
        child: ClipPath(
          clipper: ShapeBorderClipper(
            shape: RoundedSuperellipseBorder(
              borderRadius: borderRadius ?? corners!.surface,
            ),
            textDirection: Directionality.of(context),
          ),
          clipBehavior: Clip.antiAlias,
          child: FluxSurface(color: color, child: child),
        ),
      );
      final factor = maxHeightFactor;
      if (factor == null) return surface;
      // 键盘已经从父约束中扣除。只限制最高位置，短面板上方不增加命中区。
      final available = bounds.maxHeight - FluxSheetCorners.topInsetOf(context);
      return ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: available.clamp(
            0.0,
            MediaQuery.sizeOf(context).height * factor,
          ),
        ),
        child: surface,
      );
    },
  );
}
