import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 话题标题、楼层和加载占位共用底线。分隔线先画，日期标签可以覆盖它。
class PostListSurface extends StatelessWidget {
  const PostListSurface({
    super.key,
    this.color,
    this.constraints,
    this.padding = EdgeInsets.zero,
    this.showDivider = true,
    this.dividerInsets = EdgeInsets.zero,
    required this.child,
  });

  final Color? color;
  final BoxConstraints? constraints;
  final EdgeInsets padding;
  final bool showDivider;
  final EdgeInsets dividerInsets;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    // 保留楼层原有的布局高度。线宽随屏幕像素比变化时，不移动滚动锚点。
    final insets = showDivider
        ? padding + const EdgeInsets.only(bottom: 0.5)
        : padding;
    final surface = DecoratedBox(
      decoration: BoxDecoration(
        color: color,
        border: showDivider
            ? _PostDivider(FluxDivider.listSideOf(context), dividerInsets)
            : null,
      ),
      child: insets == EdgeInsets.zero
          ? child
          : Padding(padding: insets, child: child),
    );
    final bounds = constraints;
    return bounds == null
        ? surface
        : ConstrainedBox(constraints: bounds, child: surface);
  }
}

/// 仅收窄底线的绘制范围，楼层背景和正文的布局、挂载位置保持不变。
class _PostDivider extends Border {
  const _PostDivider(BorderSide side, this.insets) : super(bottom: side);

  final EdgeInsets insets;

  @override
  void paint(
    Canvas canvas,
    Rect rect, {
    TextDirection? textDirection,
    BoxShape shape = BoxShape.rectangle,
    BorderRadius? borderRadius,
  }) {
    if (rect.width <= insets.horizontal) return;
    final bounds = insets == EdgeInsets.zero ? rect : insets.deflateRect(rect);
    super.paint(
      canvas,
      bounds,
      textDirection: textDirection,
      shape: shape,
      borderRadius: borderRadius,
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _PostDivider && other.bottom == bottom && other.insets == insets;

  @override
  int get hashCode => Object.hash(bottom, insets);
}
