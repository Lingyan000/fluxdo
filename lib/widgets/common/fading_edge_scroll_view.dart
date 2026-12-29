import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

/// 为可滚动子组件添加边缘渐变遮罩
///
/// 自动监听子组件的滚动位置，在未到达边缘的方向显示渐隐效果。
/// 水平方向使用 [fadeLeft]/[fadeRight]；垂直方向使用 [scrollDirection]: [Axis.vertical]
/// 时，[fadeLeft] 对应顶部渐隐，[fadeRight] 对应底部渐隐。
///
/// 当两侧均不需要渐隐（内容未溢出或已滚到唯一启用的边缘）时，直接在绘制阶段
/// 短路跳过 `ShaderMaskLayer` 离屏 `saveLayer`；Widget 树结构保持恒定，切换
/// 渐隐状态不会重新挂载子组件或丢失内部 `Scrollable` 状态。
class FadingEdgeScrollView extends StatefulWidget {
  final Widget child;

  /// 是否启用起始边渐变（水平=左，垂直=上，默认关闭）
  final bool fadeLeft;

  /// 是否启用结束边渐变（水平=右，垂直=下，默认开启）
  final bool fadeRight;

  /// 渐变区域占比（0.0 ~ 1.0），默认 0.15；设置 [fadePixels] 时优先按像素计算
  final double fadeExtent;

  /// 固定像素渐隐宽度（非 null 时优先于 [fadeExtent]，避免宽区或窄区吃掉完整按钮）
  final double? fadePixels;

  /// 滚动方向（默认水平）
  final Axis scrollDirection;

  const FadingEdgeScrollView({
    super.key,
    required this.child,
    this.fadeLeft = false,
    this.fadeRight = true,
    this.fadeExtent = 0.15,
    this.fadePixels,
    this.scrollDirection = Axis.horizontal,
  });

  @override
  State<FadingEdgeScrollView> createState() => _FadingEdgeScrollViewState();
}

class _FadingEdgeScrollViewState extends State<FadingEdgeScrollView> {
  bool _showLeftFade = false;
  bool _showRightFade = false;

  void _updateFadeState(ScrollMetrics metrics) {
    if (metrics.axis != widget.scrollDirection) return;
    final before = metrics.extentBefore > 1;
    final after = metrics.extentAfter > 1;
    final reversed =
        metrics.axisDirection == AxisDirection.left ||
        metrics.axisDirection == AxisDirection.up;
    final newShowLeft = reversed ? after : before;
    final newShowRight = reversed ? before : after;
    if (newShowLeft != _showLeftFade || newShowRight != _showRightFade) {
      setState(() {
        _showLeftFade = newShowLeft;
        _showRightFade = newShowRight;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final showStart = widget.fadeLeft && _showLeftFade;
    final showEnd = widget.fadeRight && _showRightFade;
    final vertical = widget.scrollDirection == Axis.vertical;

    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0 &&
            notification.metrics.axis == widget.scrollDirection) {
          _updateFadeState(notification.metrics);
        }
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 &&
              notification.metrics.axis == widget.scrollDirection) {
            _updateFadeState(notification.metrics);
          }
          return false;
        },
        child: _ConditionalFadingEdgeMask(
          showStart: showStart,
          showEnd: showEnd,
          vertical: vertical,
          fadeExtent: widget.fadeExtent,
          fadePixels: widget.fadePixels,
          child: widget.child,
        ),
      ),
    );
  }
}

/// 保持固定树深度的条件边缘渐隐遮罩：
/// 仅在 [showStart] 或 [showEnd] 为真时开启合成并压入 [ShaderMaskLayer]，
/// 否则直接绘制子节点，零离屏 `saveLayer`、零子树重挂载。
class _ConditionalFadingEdgeMask extends SingleChildRenderObjectWidget {
  const _ConditionalFadingEdgeMask({
    required this.showStart,
    required this.showEnd,
    required this.vertical,
    required this.fadeExtent,
    required this.fadePixels,
    required super.child,
  });

  final bool showStart;
  final bool showEnd;
  final bool vertical;
  final double fadeExtent;
  final double? fadePixels;

  @override
  _RenderConditionalFadingEdgeMask createRenderObject(BuildContext context) =>
      _RenderConditionalFadingEdgeMask(
        showStart: showStart,
        showEnd: showEnd,
        vertical: vertical,
        fadeExtent: fadeExtent,
        fadePixels: fadePixels,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderConditionalFadingEdgeMask renderObject,
  ) {
    renderObject
      ..showStart = showStart
      ..showEnd = showEnd
      ..vertical = vertical
      ..fadeExtent = fadeExtent
      ..fadePixels = fadePixels;
  }
}

class _RenderConditionalFadingEdgeMask extends RenderProxyBox {
  _RenderConditionalFadingEdgeMask({
    required this._showStart,
    required this._showEnd,
    required this._vertical,
    required this._fadeExtent,
    required this._fadePixels,
  });

  bool _showStart;
  set showStart(bool value) {
    if (value == _showStart) return;
    final hadMask = _needsMask;
    _showStart = value;
    _invalidateShader();
    if (hadMask != _needsMask) {
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
  }

  bool _showEnd;
  set showEnd(bool value) {
    if (value == _showEnd) return;
    final hadMask = _needsMask;
    _showEnd = value;
    _invalidateShader();
    if (hadMask != _needsMask) {
      markNeedsCompositingBitsUpdate();
    }
    markNeedsPaint();
  }

  bool _vertical;
  set vertical(bool value) {
    if (value == _vertical) return;
    _vertical = value;
    _invalidateShader();
    markNeedsPaint();
  }

  double _fadeExtent;
  set fadeExtent(double value) {
    if (value == _fadeExtent) return;
    _fadeExtent = value;
    _invalidateShader();
    markNeedsPaint();
  }

  double? _fadePixels;
  set fadePixels(double? value) {
    if (value == _fadePixels) return;
    _fadePixels = value;
    _invalidateShader();
    markNeedsPaint();
  }

  ui.Shader? _cachedShader;
  Rect? _cachedBounds;

  bool get _needsMask => _showStart || _showEnd;

  @override
  bool get alwaysNeedsCompositing => _needsMask && child != null;

  void _invalidateShader() {
    _cachedShader = null;
    _cachedBounds = null;
  }

  ui.Shader _resolveShader(Rect bounds) {
    final cached = _cachedShader;
    if (cached != null && _cachedBounds == bounds) {
      return cached;
    }
    final span = _vertical ? bounds.height : bounds.width;
    final extent = _fadePixels != null && span > 0
        ? (_fadePixels! / span).clamp(0.0, 0.35)
        : _fadeExtent.clamp(0.0, 0.5);
    final shader = LinearGradient(
      begin: _vertical ? Alignment.topCenter : Alignment.centerLeft,
      end: _vertical ? Alignment.bottomCenter : Alignment.centerRight,
      colors: [
        if (_showStart) FluxSwatches.white.withValues(alpha: 0),
        FluxSwatches.white,
        FluxSwatches.white,
        if (_showEnd) FluxSwatches.white.withValues(alpha: 0),
      ],
      stops: [
        if (_showStart) 0.0,
        _showStart ? extent : 0.0,
        _showEnd ? 1.0 - extent : 1.0,
        if (_showEnd) 1.0,
      ],
    ).createShader(bounds);
    _cachedShader = shader;
    _cachedBounds = bounds;
    return shader;
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (child == null) {
      layer = null;
      return;
    }
    if (!_needsMask || size.isEmpty) {
      layer = null;
      super.paint(context, offset);
      return;
    }
    assert(needsCompositing);
    final maskLayer = (layer as ShaderMaskLayer?) ?? ShaderMaskLayer();
    layer = maskLayer;
    maskLayer
      ..shader = _resolveShader(Offset.zero & size)
      ..maskRect = offset & size
      ..blendMode = BlendMode.dstIn;
    context.pushLayer(maskLayer, super.paint, offset);
  }

  @override
  void dispose() {
    _invalidateShader();
    super.dispose();
  }
}
