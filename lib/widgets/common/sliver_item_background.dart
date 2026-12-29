import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 在列表绘制子项之前铺好各项的底色，让相邻项的阴影可以自然跨过边界。
/// 只处理显式使用 [SliverItemBackground] 的行，不参与布局和滚动定位。
class SliverItemBackgrounds extends SingleChildRenderObjectWidget {
  const SliverItemBackgrounds({
    super.key,
    required SliverMultiBoxAdaptorWidget sliver,
    this.leadingPaintExtent = 0,
  }) : super(child: sliver);

  final double leadingPaintExtent;

  @override
  RenderProxySliver createRenderObject(BuildContext context) =>
      _RenderSliverItemBackgrounds()..leadingPaintExtent = leadingPaintExtent;

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderProxySliver renderObject,
  ) {
    (renderObject as _RenderSliverItemBackgrounds).leadingPaintExtent =
        leadingPaintExtent;
  }
}

class _RenderSliverItemBackgrounds extends RenderProxySliver {
  double _leadingPaintExtent = 0;
  set leadingPaintExtent(double value) {
    if (value == _leadingPaintExtent) return;
    _leadingPaintExtent = value;
    markNeedsPaint();
  }

  final _items = <RenderBox, RenderItemBackground>{};
  final _paint = Paint()..isAntiAlias = false;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_items.isNotEmpty) {
      final list = child! as RenderSliverMultiBoxAdaptor;
      // 仅遍历当前布局的行，保活区里的表格不参与绘制。
      for (var row = list.firstChild; row != null; row = list.childAfter(row)) {
        final item = _items[row];
        if (item == null || item.color.a == 0) continue;
        final start = list.childMainAxisPosition(row);
        if (start >= constraints.remainingPaintExtent) break;
        final extent = constraints.axis == Axis.vertical
            ? row.size.height
            : row.size.width;
        if (start + extent <= -_leadingPaintExtent) continue;
        // 取实际内容范围，避开宽屏两侧留白以及同一行内的额外标题。
        final origin = item.localToGlobal(Offset.zero, ancestor: this);
        context.canvas.drawRect(
          (offset + origin) & item.size,
          _paint..color = item.color,
        );
      }
    }
    // 视口只绘制与正文有交集的行。补画完全越过上沿、仍与栏相交的缓存行，
    // 避免最后一个像素滚出时，整块颜色从栏后突然消失。不补建、不重复绘制。
    if (_leadingPaintExtent > 0 &&
        constraints.axisDirection == AxisDirection.down) {
      final list = child! as RenderSliverMultiBoxAdaptor;
      for (var row = list.firstChild; row != null; row = list.childAfter(row)) {
        final start = list.childMainAxisPosition(row);
        final end = start + row.size.height;
        if (end > 0) break;
        if (end > -_leadingPaintExtent) {
          context.paintChild(row, offset + Offset(0, start));
        }
      }
    }
    super.paint(context, offset);
  }
}

/// 每行一个底色，颜色和尺寸由内容本身决定。脱离列表时仍在本地绘制。
class SliverItemBackground extends SingleChildRenderObjectWidget {
  const SliverItemBackground({
    super.key,
    required this.color,
    required super.child,
  });

  final Color color;

  @override
  RenderItemBackground createRenderObject(BuildContext context) =>
      RenderItemBackground(color);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderItemBackground renderObject,
  ) {
    renderObject.color = color;
  }
}

class RenderItemBackground extends RenderProxyBox {
  RenderItemBackground(this._color);

  _RenderSliverItemBackgrounds? _host;
  RenderBox? _row;
  Color _color;
  Color get color => _color;

  set color(Color value) {
    if (_color == value) return;
    _color = value;
    (_host ?? this).markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    // 以列表实际持有的行注册，前插分页或重排后无需同步索引。
    RenderBox row = this;
    var list = row.parent;
    while (list is RenderBox) {
      row = list;
      list = row.parent;
    }
    if (list is! RenderSliverMultiBoxAdaptor) return;
    final host = list.parent;
    if (host is! _RenderSliverItemBackgrounds) return;
    _host = host;
    _row = row;
    assert(!host._items.containsKey(row));
    host._items[row] = this;
    host.markNeedsPaint();
  }

  @override
  void detach() {
    _host?._items.remove(_row);
    _host?.markNeedsPaint();
    _host = null;
    _row = null;
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_host == null) {
      context.canvas.drawRect(offset & size, Paint()..color = color);
    }
    super.paint(context, offset);
  }
}
