import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'bar_region.dart';
import 'bar_variable_blur.dart';
import 'flux_bar_surface.dart';
import 'flux_blur_surface.dart';
import 'flux_scroll_metrics.dart';

/// 自带滚动区的面板保留标题占位，渐隐跟随列表上沿，不遮住固定工具行。
class SheetScrollEdge extends StatefulWidget {
  const SheetScrollEdge({
    super.key,
    required this.enabled,
    required this.mode,
    required this.color,
    required this.child,
  });

  final bool enabled;
  final FluxBarBackground mode;
  final Color color;
  final Widget child;

  @override
  State<SheetScrollEdge> createState() => _SheetScrollEdgeState();
}

typedef _ScrollFade = ({RenderBox viewport, double strength});
const _fadeHeight = BarVariableBlur.detailSpan - BarVariableBlur.extensionBelow;

class _SheetScrollEdgeState extends State<SheetScrollEdge> {
  final _fade = ValueNotifier<_ScrollFade?>(null);

  void _update(ScrollMetrics metrics, int depth, BuildContext? source) {
    if (metrics.axisDirection != AxisDirection.down || source == null) return;
    final viewport = source.findRenderObject();
    if (viewport is! RenderBox) return;
    // 横向分页内的纵向列表也是主视口，跳过嵌在列表中的独立滚动区。
    if (depth > 0) {
      RenderObject? parent = viewport.parent;
      final body = context.findRenderObject();
      while (parent != null && parent != body) {
        if (parent is RenderViewportBase &&
            axisDirectionToAxis(parent.axisDirection) == Axis.vertical) {
          return;
        }
        parent = parent.parent;
      }
    }
    final strength = (metrics.extentAboveViewport / _fadeHeight).clamp(
      0.0,
      1.0,
    );
    if (strength > 0) {
      _fade.value = (viewport: viewport, strength: strength);
    } else if (_fade.value?.viewport == viewport) {
      _fade.value = null;
    }
  }

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final blur = widget.enabled && widget.mode.usesBlur(context);
    final sigma = blur
        ? (FluxBlurRecipe.toolbar.blurSigmaPx /
                  MediaQuery.devicePixelRatioOf(context))
              .clamp(0.0, 14.0)
        : 0.0;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) {
        _update(n.metrics, n.depth, n.context);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) {
          _update(n.metrics, n.depth, n.context);
          return false;
        },
        child: _Edge(
          fade: _fade,
          color: widget.enabled ? widget.color : null,
          sigma: sigma,
          child: widget.child,
        ),
      ),
    );
  }
}

class _Edge extends SingleChildRenderObjectWidget {
  const _Edge({
    required this.fade,
    required this.color,
    required this.sigma,
    required super.child,
  });

  final ValueNotifier<_ScrollFade?> fade;
  final Color? color;
  final double sigma;

  @override
  _RenderEdge createRenderObject(BuildContext context) =>
      _RenderEdge(fade, color, sigma);

  @override
  void updateRenderObject(BuildContext context, _RenderEdge renderObject) {
    renderObject.configure(color, sigma);
  }
}

class _RenderEdge extends RenderProxyBox {
  _RenderEdge(this.fade, this._color, this._sigma);

  final ValueNotifier<_ScrollFade?> fade;
  Color? _color;
  double _sigma;
  final _clip = LayerHandle<ClipRectLayer>();
  final _backdrop = LayerHandle<BackdropFilterLayer>();

  void configure(Color? color, double sigma) {
    if (color == _color && sigma == _sigma) return;
    _color = color;
    _sigma = sigma;
    _changed();
  }

  @override
  bool get alwaysNeedsCompositing => _sigma > 0 && fade.value != null;

  void _changed() {
    if (!alwaysNeedsCompositing) {
      _clip.layer = null;
      _backdrop.layer = null;
    }
    markNeedsCompositingBitsUpdate();
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    fade.addListener(_changed);
  }

  @override
  void detach() {
    fade.removeListener(_changed);
    super.detach();
  }

  @override
  void dispose() {
    _clip.layer = null;
    _backdrop.layer = null;
    super.dispose();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    final active = fade.value;
    final color = _color;
    if (color == null || active == null || !active.viewport.attached) return;
    final viewport = active.viewport;
    RenderObject node = viewport;
    while (node != this) {
      final parent = node.parent;
      if (parent == null || !parent.paintsChild(node)) return;
      node = parent;
    }
    final height = _sigma > 0 ? BarVariableBlur.detailSpan : _fadeHeight;
    final rect = MatrixUtils.transformRect(
      viewport.getTransformTo(this),
      Offset.zero &
          Size(viewport.size.width, viewport.size.height.clamp(0.0, height)),
    ).intersect(Offset.zero & size);
    if (rect.isEmpty || !rect.isFinite) return;
    final bounds = rect.shift(offset);
    void paintTint(Canvas canvas) {
      final gradient = ui.Gradient.linear(
        bounds.topCenter,
        bounds.bottomCenter,
        [color.withValues(alpha: active.strength), color.withValues(alpha: 0)],
      );
      canvas.drawRect(bounds, Paint()..shader = gradient);
      gradient.dispose();
    }

    if (_sigma == 0) {
      paintTint(context.canvas);
      return;
    }
    // 裁切与渐隐均在滤镜自己的绘制层内生效，不改变滚动区的布局和命中。
    final layer = _backdrop.layer ??= BackdropFilterLayer();
    final sigma = _sigma * active.strength;
    layer.filter = ui.ImageFilter.blur(
      sigmaX: sigma,
      sigmaY: sigma,
      tileMode: ui.TileMode.mirror,
    );
    _clip.layer = context.pushClipRect(true, offset, rect, (context, offset) {
      context.pushLayer(layer, (context, _) {
        BarEdgePainter.paintMask(context.canvas, bounds);
        paintTint(context.canvas);
      }, offset);
    }, oldLayer: _clip.layer);
  }
}
