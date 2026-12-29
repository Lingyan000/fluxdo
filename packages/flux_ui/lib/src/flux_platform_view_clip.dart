import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'bar_variable_blur.dart';
import 'flux_swatch.dart';
import 'flux_theme.dart';
import 'flux_blur_surface.dart';

/// 原生视图可见的正文范围。浮动栏占用的区域由宿主在布局时扣除。
/// 普通 Flutter 内容仍可越过该边界，供顶栏采样。
class FluxPlatformViewRegion extends SingleChildRenderObjectWidget {
  const FluxPlatformViewRegion({
    super.key,
    this.insets = EdgeInsets.zero,
    this.topBackdropExtent = 0,
    required super.child,
  }) : assert(topBackdropExtent >= 0);

  final EdgeInsets insets;

  /// 自正文可见上沿向上补画的高度，可跨出视口。仅供模糊顶栏取样。
  final double topBackdropExtent;

  @override
  RenderProxyBox createRenderObject(BuildContext context) {
    final region = _Region();
    updateRenderObject(context, region);
    return region;
  }

  @override
  void updateRenderObject(BuildContext context, RenderProxyBox renderObject) {
    (renderObject as _Region)
      ..insets = insets
      ..backdropColor = topBackdropExtent > 0
          ? FluxTheme.of(context).colors.page
          : null
      ..sigma = topBackdropExtent > 0
          ? (FluxBlurRecipe.toolbar.blurSigmaPx /
                    MediaQuery.devicePixelRatioOf(context))
                .clamp(0.0, 14.0)
          : 0
      ..topBackdropExtent = topBackdropExtent;
  }
}

class _Region extends RenderProxyBox {
  EdgeInsets insets = EdgeInsets.zero;
  Color? backdropColor;
  double sigma = 0;
  double topBackdropExtent = 0;
}

/// 请求原生视图局部坐标内的可见画面。刷新时传入仍有效的旧图范围，
/// 调用方可以比较重叠区域，返回空值沿用旧图。图片所有权交给裁切层。
typedef FluxPlatformViewCapture =
    Future<ui.Image?> Function(Rect visible, Rect? retained);

/// 限制独立合成的嵌入视图，不改变其尺寸、焦点或播放状态。
/// 纹理和普通图片可以直接参与背景滤镜，不需要此组件。
class FluxPlatformViewClip extends SingleChildRenderObjectWidget {
  const FluxPlatformViewClip({
    super.key,
    this.capture,
    this.frameChanges,
    required super.child,
  });

  /// 只在宿主允许补画时使用。换页、隐藏或加载时传空以立即丢弃旧画面。
  final FluxPlatformViewCapture? capture;
  final Stream<void>? frameChanges;

  @override
  RenderProxyBox createRenderObject(BuildContext context) =>
      _PlatformClip()..configure(capture, frameChanges);

  @override
  void updateRenderObject(BuildContext context, RenderProxyBox renderObject) {
    (renderObject as _PlatformClip).configure(capture, frameChanges);
  }
}

class _PlatformClip extends RenderProxyBox {
  _Region? _region;
  FluxPlatformViewCapture? _capture;
  Stream<void>? _frameChanges;
  _Backdrop? _backdrop;

  void configure(FluxPlatformViewCapture? value, Stream<void>? changes) {
    if (_capture == value && _frameChanges == changes) return;
    _capture = value;
    _frameChanges = changes;
    _discardBackdrop();
    markNeedsPaint();
  }

  void _discardBackdrop() {
    _backdrop?.dispose();
    _backdrop = null;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    for (var p = parent; p != null; p = p.parent) {
      if (p is _Region) {
        _region = p;
        break;
      }
    }
  }

  @override
  void detach() {
    _discardBackdrop();
    _region = null;
    super.detach();
  }

  @override
  bool get alwaysNeedsCompositing => true;

  Rect _visible({bool painting = false}) {
    final bounds = Offset.zero & size;
    final region = _region;
    if (region == null) return bounds;
    final viewport = region.insets.deflateRect(Offset.zero & region.size);
    if (viewport.isEmpty) {
      if (painting) _discardBackdrop();
      return Rect.zero;
    }
    final transform = getTransformTo(region);
    // 常规滚动只有平移，无需每帧求逆。
    final translation = MatrixUtils.getAsTranslation(transform);
    if (painting) {
      final sample = _capture;
      final extent = region.topBackdropExtent;
      if (sample == null || extent <= 0 || translation == null) {
        _discardBackdrop();
      } else {
        final local = viewport.shift(-translation);
        final bar = Rect.fromLTRB(
          local.left,
          local.top - extent,
          local.right,
          local.top,
        );
        if (!bounds.overlaps(local) && !bounds.overlaps(bar)) {
          _discardBackdrop();
        } else {
          final backdrop = _backdrop ??= _Backdrop(this, sample, _frameChanges);
          backdrop.update(local, bar, region);
          // 只把实时画面的绘制范围延伸到渐隐段，命中范围仍以正文为准。
          return bounds.intersect(
            Rect.fromLTRB(
              local.left,
              math.max(bar.top, local.top - _Backdrop.fade),
              local.right,
              local.bottom,
            ),
          );
        }
      }
    }
    if (translation != null) {
      return bounds.intersect(viewport.shift(-translation));
    }
    if (transform.invert() == 0) return Rect.zero;
    return bounds.intersect(MatrixUtils.transformRect(transform, viewport));
  }

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      _visible().contains(position) &&
      super.hitTest(result, position: position);

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_region == null) {
      super.paint(context, offset);
      return;
    }
    context.pushLayer(_PlatformClipLayer(this, offset), super.paint, offset);
  }
}

/// 停稳后预取小图，滚动只移动已录好的画面。
class _Backdrop {
  _Backdrop(this.view, this.capture, Stream<void>? changes) {
    _subscription = changes?.listen((_) {
      final viewport = _viewport;
      if (viewport == null) return;
      _dirty = true;
      if (!_busy && _pending == null) _queue(viewport);
    });
  }

  final _PlatformClip view;
  final FluxPlatformViewCapture capture;
  StreamSubscription<void>? _subscription;
  bool _dirty = false;
  static const fade = BarVariableBlur.fadeAbove;
  ui.Gradient? _mask;
  ui.Gradient get _edgeMask => _mask ??= ui.Gradient.linear(
    Offset.zero,
    const Offset(0, fade),
    [
      FluxSwatches.white,
      FluxSwatches.white.withValues(alpha: .844),
      FluxSwatches.white.withValues(alpha: .156),
      FluxSwatches.transparent,
    ],
    const [0, .25, .75, 1],
  );
  Rect _bar = Rect.zero;
  Color? _base;
  double _feather = 0;
  ui.Picture? _picture;
  Rect? _sample;
  Size? _size;
  Rect? _viewport;
  Timer? _pending;
  bool _busy = false;

  void update(Rect viewport, Rect bar, _Region region) {
    _bar = bar;
    final feather = bar.width > view.size.width
        ? math.min(region.sigma * 2.5, view.size.shortestSide / 2)
        : 0.0;
    if (_size != view.size ||
        _base != region.backdropColor ||
        _feather != feather) {
      _picture?.dispose();
      _picture = null;
      _sample = null;
      _size = view.size;
      _viewport = null;
    }
    _base = region.backdropColor;
    _feather = feather;
    if (_viewport != viewport) {
      _viewport = viewport;
      if (!_busy && _pending == null) _queue(viewport);
    }
  }

  // 先把底图放入正文的合成面。提交原生视图后再铺底，平台会按网页
  // 的矩形拆分图层，两侧留白与网页内部就不能一起参与顶栏滤镜。
  void paintBackground(ui.SceneBuilder builder, Offset offset) {
    if (_sample == null) return;
    final pad = _feather;
    final area = _bar.intersect(
      Rect.fromLTRB(-pad, 0, view.size.width + pad, view.size.height),
    );
    if (area.isEmpty) return;
    final split = (_bar.bottom - fade).clamp(area.top, area.bottom);
    _draw(
      builder,
      offset,
      Rect.fromLTRB(area.left, area.top, area.right, split),
    );
    // 两侧透出的颜色也必须在栏底前收尽，避免露出底图的最后一行。
    if (pad > 0 && area.bottom > split) {
      _draw(
        builder,
        offset,
        Rect.fromLTRB(area.left, split, area.right, area.bottom),
        fading: true,
      );
    }
  }

  // 实时网页覆盖底图的部分单独混合，避免换帧时出现横向色带。
  void paintEdge(ui.SceneBuilder builder, Offset offset) {
    final edge = Rect.fromLTWH(0, _bar.bottom - fade, view.size.width, fade);
    final area = _bar.intersect(edge).intersect(Offset.zero & view.size);
    _draw(builder, offset, area, fading: true);
  }

  void _draw(
    ui.SceneBuilder builder,
    Offset offset,
    Rect area, {
    bool fading = false,
  }) {
    if (area.isEmpty) return;
    final clip = builder.pushClipRect(
      area.shift(offset),
      clipBehavior: Clip.hardEdge,
    );
    final mask = fading
        ? builder.pushShaderMask(
            _edgeMask,
            Rect.fromLTWH(
              area.left,
              _bar.bottom - fade,
              area.width,
              fade,
            ).shift(offset),
            BlendMode.dstIn,
          )
        : null;
    builder.addPicture(offset, _picture ??= _pageFill());
    if (mask != null) {
      builder.pop();
      mask.dispose();
    }
    builder.pop();
    clip.dispose();
  }

  ui.Picture _pageFill() {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawRect(Offset.zero & view.size, Paint()..color = _base!);
    return recorder.endRecording();
  }

  // 小图已包含网页内部的模糊。按同一半径模拟竖直边缘两侧的高斯覆盖率，
  // 把两侧留白也纳入底图。只录制一次，滚动期间不再取样或添加背景滤镜。
  ui.Picture _project(ui.Image image, Rect source) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final width = source.width;
    final pad = _feather;
    final area = Rect.fromLTRB(-pad, 0, width + pad, source.bottom);
    // 局部截图从栏下开始。让首行取样色覆盖完整的细节恢复区，
    // 再往上逐渐回到页面色，避免与实时网页交接时叠两次暗色。
    final missing = source.top - BarVariableBlur.extensionBelow;
    final solidFrom = missing - BarVariableBlur.detailSpan;
    final blendFrom = solidFrom - 2 * BarVariableBlur.detailSpan;
    final start = math.max(0.0, blendFrom);
    if (start > 0) {
      canvas.drawRect(
        Rect.fromLTWH(0, 0, width, start),
        Paint()..color = _base!,
      );
    }
    final mapping = Matrix4.identity()
      ..translateByDouble(0, source.top, 0, 1)
      ..scaleByDouble(width / image.width, source.height / image.height, 1, 1);
    final texture = ui.ImageShader(
      image,
      TileMode.clamp,
      TileMode.clamp,
      mapping.storage,
      filterQuality: FilterQuality.low,
    );
    canvas.drawRect(
      Rect.fromLTRB(area.left, start, area.right, area.bottom),
      Paint()..shader = texture,
    );
    texture.dispose();
    if (pad > 0 || solidFrom > 0) {
      final base = _base!;
      final colors = [
        for (final a in const [1.0, .93, .69, .31, .07, 0.0])
          base.withValues(alpha: a),
      ];
      void soften(Rect strip, Offset from, Offset to) {
        final target = area.intersect(strip);
        if (target.isEmpty) return;
        final gradient = ui.Gradient.linear(from, to, colors, const [
          0.0,
          .2,
          .4,
          .6,
          .8,
          1.0,
        ]);
        canvas.drawRect(target, Paint()..shader = gradient);
        gradient.dispose();
      }

      if (solidFrom > 0) {
        soften(
          Rect.fromLTRB(area.left, start, area.right, solidFrom),
          Offset(0, blendFrom),
          Offset(0, solidFrom),
        );
      }
      // 上下方向不覆盖相邻正文，边界保留少量颜色与栏内的卷积衔接。
      final h = view.size.height;
      final vertical = pad / 2;
      soften(
        Rect.fromLTRB(area.left, 0, area.right, pad),
        Offset(0, -vertical),
        Offset(0, pad),
      );
      soften(
        Rect.fromLTRB(area.left, h - pad, area.right, h),
        Offset(0, h + vertical),
        Offset(0, h - pad),
      );
      soften(
        Rect.fromLTRB(area.left, 0, pad, h),
        Offset(area.left, 0),
        Offset(pad, 0),
      );
      soften(
        Rect.fromLTRB(width - pad, 0, area.right, h),
        Offset(area.right, 0),
        Offset(width - pad, 0),
      );
    }
    return recorder.endRecording();
  }

  // 长距离滚动期间最多保留一个待办，停下前不发平台消息。
  void _queue(Rect viewport) {
    _pending = Timer(const Duration(milliseconds: 100), () async {
      _pending = null;
      final current = _viewport;
      if (current == null) return;
      if (current != viewport) return _queue(current);
      final bounds = Offset.zero & view.size;
      final visible = viewport.intersect(bounds);
      if (visible.width != bounds.width || visible.height < 8) return;
      // 普通混合合成的窗口还包含栏外渐隐带，不能把它再次采入背景。
      final top = math.max(0.0, viewport.top + BarVariableBlur.extensionBelow);
      if (visible.bottom - top < 8) return;
      final source = Rect.fromLTWH(
        0,
        top,
        visible.width,
        math.min(visible.bottom - top, visible.width),
      );
      // 同一帧可以随视图移动。若收到重绘通知，交给采样方判断内容是否改变。
      final previous = _sample;
      final covered =
          previous != null &&
          top >= previous.top &&
          (top == 0 ? previous.bottom >= source.bottom : top < previous.bottom);
      if (covered && !_dirty) return;
      _dirty = false;
      _busy = true;
      ui.Image? image;
      try {
        image = await capture(source, covered ? previous : null);
        if (_viewport != viewport || _size != bounds.size) {
          // 重绘和滚动撞在一起时不能吞掉更新，等新位置停稳后再核对。
          _dirty = true;
          return;
        }
        if (image == null) return;
        final picture = _project(image, source);
        _picture?.dispose();
        _picture = picture;
        _sample = source;
        view.markNeedsPaint();
      } on Exception {
        // 原生视图可能已离开窗口，取样失败时沿用原生裁切。
      } finally {
        image?.dispose();
        _busy = false;
        final next = _viewport;
        if (next != null &&
            (next != viewport || _size != bounds.size || _dirty)) {
          _queue(next);
        }
      }
    });
  }

  void dispose() {
    _viewport = null;
    _pending?.cancel();
    unawaited(_subscription?.cancel());
    _mask?.dispose();
    _picture?.dispose();
    _picture = null;
  }
}

/// 列表滚动只会移动保留的图层，嵌入视图不一定重绘。按当前帧的相对
/// 位置裁切，不监听滚动或在下一帧重建视图。
class _PlatformClipLayer extends ContainerLayer {
  _PlatformClipLayer(this.view, this.offset);

  final _PlatformClip view;
  final Offset offset;

  @override
  bool get alwaysNeedsAddToScene => true;

  @override
  void addToScene(ui.SceneBuilder builder) {
    if (!view.attached || !view.hasSize) return;
    final clip = view._visible(painting: true);
    view._backdrop?.paintBackground(builder, offset);
    if (clip == (Offset.zero & view.size)) {
      super.addToScene(builder);
    } else if (!clip.isEmpty) {
      final layer = builder.pushClipRect(
        clip.shift(offset),
        clipBehavior: Clip.hardEdge,
      );
      try {
        super.addToScene(builder);
      } finally {
        builder.pop();
        layer.dispose();
      }
    }
    view._backdrop?.paintEdge(builder, offset);
  }
}
