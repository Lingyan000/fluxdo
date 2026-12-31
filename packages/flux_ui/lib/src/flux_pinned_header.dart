import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 跟随内容测量高度的吸顶行。保留视口的定位、滚动手势和键盘避让。
class FluxPinnedHeader extends StatelessWidget {
  const FluxPinnedHeader({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) =>
      PinnedHeaderContent(sliver: PinnedHeaderSliver(child: child));
}

/// 拉伸作用于整个列表。将吸顶栏保留在原来的布局树中，仅将绘制移到
/// 拉伸层上方，避免缩放和着色器两种回弹同时改变工具栏的外观。
class PinnedHeaderHost extends SingleChildRenderObjectWidget {
  const PinnedHeaderHost({
    super.key,
    required this.position,
    required super.child,
  });

  final ScrollPosition position;

  @override
  RenderPinnedHeaderHost createRenderObject(BuildContext context) =>
      RenderPinnedHeaderHost();
}

class RenderPinnedHeaderHost extends RenderProxyBox {
  // 只有实际包含吸顶栏的视口才需要额外的合成边界。
  late final _headers = <_HeaderSliver>{};
  @override
  bool get isRepaintBoundary => _headers.isNotEmpty;

  void _register(_HeaderSliver header) {
    if (_headers.add(header) && _headers.length == 1) {
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
  }

  void _unregister(_HeaderSliver header) {
    if (_headers.remove(header) && _headers.isEmpty) {
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
  }

  // 回弹尚未结束时也要能按到栏底按钮。将触点映回原视口的命中路径，
  // 保留 Scrollable 的手势竞争和忽略点击状态。
  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    for (final header in _headers) {
      if (!header.boundsInViewport.contains(position)) continue;
      final matrix = header.viewport.getTransformTo(this);
      if (matrix.isIdentity()) break;
      return result.addWithRawTransform(
        transform: matrix,
        position: position,
        hitTest: (result, local) =>
            super.hitTestChildren(result, position: local),
      );
    }
    return super.hitTestChildren(result, position: position);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (_headers.isEmpty) return;
    context.pushClipRect(true, offset, Offset.zero & size, (context, offset) {
      for (final header in _headers) {
        final child = header.child;
        if (child == null) continue;
        final bounds = header.boundsInViewport;
        if (bounds.isFinite && bounds.overlaps(Offset.zero & size)) {
          context.paintChild(child, offset + bounds.topLeft);
        }
      }
    });
  }
}

class PinnedHeaderContent extends StatelessWidget {
  const PinnedHeaderContent({super.key, required this.sliver});
  final Widget sliver;

  @override
  Widget build(BuildContext context) {
    final scope = context.findAncestorWidgetOfExactType<PinnedHeaderHost>();
    if (scope == null ||
        scope.position != Scrollable.maybeOf(context)?.position) {
      return sliver;
    }
    final host = context
        .findAncestorRenderObjectOfType<RenderPinnedHeaderHost>()!;
    return _HeaderSlot(
      host: host,
      child: _HeaderLayer(child: sliver),
    );
  }
}

class _HeaderSlot extends SingleChildRenderObjectWidget {
  _HeaderSlot({required this.host, required super.child})
    : super(key: ObjectKey(host));
  final RenderPinnedHeaderHost host;
  @override
  _HeaderSliver createRenderObject(BuildContext context) => _HeaderSliver(host);
}

// 栏内按钮、输入框等独立刷新时不需要重绘正文。
class _HeaderLayer extends SingleChildRenderObjectWidget {
  const _HeaderLayer({required super.child});

  @override
  _RenderHeaderLayer createRenderObject(BuildContext context) =>
      _RenderHeaderLayer();
}

class _RenderHeaderLayer extends RenderProxySliver {
  @override
  bool get isRepaintBoundary => true;
}

class _HeaderSliver extends RenderProxySliver {
  _HeaderSliver(this.host);

  final RenderPinnedHeaderHost host;
  late RenderAbstractViewport viewport;
  Rect get boundsInViewport {
    if (geometry?.visible != true) return Rect.zero;
    return MatrixUtils.transformRect(getTransformTo(viewport), paintBounds);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    viewport = RenderAbstractViewport.of(this);
    host._register(this);
  }

  @override
  void detach() {
    host._unregister(this);
    super.detach();
  }

  @override
  void performLayout() {
    super.performLayout();
    // 前置内容变高时栏面会移动，即使滚动位置和栏内控件尺寸都没变。
    host.markNeedsPaint();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    // 宿主在视口绘制完毕后合成独立的栏面图层。
  }

  @override
  void applyPaintTransform(RenderSliver child, Matrix4 transform) {
    // 焦点定位和语义坐标也以未拉伸的视口为准。
    final original = getTransformTo(host);
    final local = getTransformTo(viewport);
    if (original.invert() != 0) {
      transform
        ..multiply(original)
        ..multiply(local);
    }
  }
}
