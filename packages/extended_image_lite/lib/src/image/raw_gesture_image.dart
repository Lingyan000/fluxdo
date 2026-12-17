import 'dart:ui' as ui show Image, Picture;

import 'package:material_ui/material_ui.dart' hide Image;
import 'package:flutter/rendering.dart';

import '../gesture/gesture_controller.dart';
import '../gesture/utils.dart';
import 'painting.dart';

/// 由调用方持有的矢量绘制记录。手势只改变画布变换，无需重新执行排版和绘制回调。
typedef GesturePicture = ({ui.Picture picture, Size size});

/// 手势图层 —— 直接监听 [ImageGestureController] 的绘制叶子。
///
/// 与 ExtendedRawImage 的关键差异:
/// - 手势/滑动每帧不再走 widget 级 setState 重建,RenderObject 在
///   attach 期间监听 controller,每次通知仅 markNeedsPaint;
/// - ui.Image 的 clone 只发生在图片换代时(widget rebuild),手势帧
///   零 clone 零重建。
///
/// [opacity] 用于缩略图→原图的 crossfade(动画驱动,监听后 repaint)。
class RawGestureImage extends LeafRenderObjectWidget {
  const RawGestureImage({
    super.key,
    required this.controller,
    this.image,
    this.picture,
    this.scale = 1.0,
    this.opacity,
    this.fit,
    this.alignment = Alignment.center,
    this.filterQuality = FilterQuality.medium,
  }) : assert(picture == null || (image == null && opacity == null));

  final ImageGestureController controller;

  /// The image to display.
  final ui.Image? image;
  final GesturePicture? picture;

  /// Specifies the image's scale.
  final double scale;

  /// crossfade 透明度(与 gesture 无关,层栈淡入用)
  final Animation<double>? opacity;

  /// How to inscribe the image into the space allocated during layout.
  final BoxFit? fit;

  /// How to align the image within its bounds.
  final Alignment alignment;

  /// Used to set the filterQuality of the image.
  final FilterQuality filterQuality;

  @override
  RenderRawGestureImage createRenderObject(BuildContext context) {
    assert(
      image?.debugGetOpenHandleStackTraces()?.isNotEmpty ?? true,
      'Creator of a RawGestureImage disposed of the image when the '
      'RawGestureImage still needed it.',
    );
    return RenderRawGestureImage(
      controller: controller,
      image: image?.clone(),
      picture: picture,
      scale: scale,
      opacity: opacity,
      fit: fit,
      alignment: alignment,
      filterQuality: filterQuality,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderRawGestureImage renderObject,
  ) {
    assert(
      image?.debugGetOpenHandleStackTraces()?.isNotEmpty ?? true,
      'Creator of a RawGestureImage disposed of the image when the '
      'RawGestureImage still needed it.',
    );
    renderObject
      ..controller = controller
      ..image = image?.clone()
      ..picture = picture
      ..scale = scale
      ..opacity = opacity
      ..fit = fit
      ..alignment = alignment
      ..filterQuality = filterQuality;
  }

  @override
  void didUnmountRenderObject(RenderRawGestureImage renderObject) {
    renderObject.image = null;
  }
}

class RenderRawGestureImage extends RenderBox {
  RenderRawGestureImage({
    required ImageGestureController controller,
    ui.Image? image,
    GesturePicture? picture,
    double scale = 1.0,
    Animation<double>? opacity,
    BoxFit? fit,
    Alignment alignment = Alignment.center,
    FilterQuality filterQuality = FilterQuality.medium,
  }) : _controller = controller,
       _image = image,
       _picture = picture,
       _scale = scale,
       _opacity = opacity,
       _fit = fit,
       _alignment = alignment,
       _filterQuality = filterQuality;

  ImageGestureController _controller;
  ImageGestureController get controller => _controller;
  set controller(ImageGestureController value) {
    if (identical(value, _controller)) {
      return;
    }
    if (attached) {
      _controller.removeListener(markNeedsPaint);
      _controller.detachImageRectResolver(_imageRectIn);
    }
    _controller = value;
    if (attached) {
      _controller.addListener(markNeedsPaint);
      _controller.attachImageRectResolver(_imageRectIn);
    }
    markNeedsPaint();
  }

  ui.Image? get image => _image;
  ui.Image? _image;
  set image(ui.Image? value) {
    if (value == _image) {
      return;
    }
    // 同代 clone 直接丢弃,避免无谓换持
    if (value != null && _image != null && value.isCloneOf(_image!)) {
      value.dispose();
      return;
    }
    _image?.dispose();
    _image = value;
    markNeedsPaint();
  }

  double get scale => _scale;
  double _scale;
  set scale(double value) {
    if (value == _scale) {
      return;
    }
    _scale = value;
    markNeedsPaint();
  }

  GesturePicture? _picture;
  GesturePicture? get picture => _picture;
  set picture(GesturePicture? value) {
    if (_picture == value) return;
    _picture = value;
    markNeedsPaint();
  }

  Animation<double>? get opacity => _opacity;
  Animation<double>? _opacity;
  set opacity(Animation<double>? value) {
    if (value == _opacity) {
      return;
    }
    if (attached) {
      _opacity?.removeListener(markNeedsPaint);
    }
    _opacity = value;
    if (attached) {
      value?.addListener(markNeedsPaint);
    }
    markNeedsPaint();
  }

  BoxFit? get fit => _fit;
  BoxFit? _fit;
  set fit(BoxFit? value) {
    if (value == _fit) {
      return;
    }
    _fit = value;
    markNeedsPaint();
  }

  Alignment get alignment => _alignment;
  Alignment _alignment;
  set alignment(Alignment value) {
    if (value == _alignment) {
      return;
    }
    _alignment = value;
    markNeedsPaint();
  }

  FilterQuality get filterQuality => _filterQuality;
  FilterQuality _filterQuality;
  set filterQuality(FilterQuality value) {
    if (value == _filterQuality) {
      return;
    }
    _filterQuality = value;
    markNeedsPaint();
  }

  @override
  void attach(covariant PipelineOwner owner) {
    super.attach(owner);
    _controller.addListener(markNeedsPaint);
    _controller.attachImageRectResolver(_imageRectIn);
    _opacity?.addListener(markNeedsPaint);
  }

  @override
  void detach() {
    _controller.removeListener(markNeedsPaint);
    _controller.detachImageRectResolver(_imageRectIn);
    _opacity?.removeListener(markNeedsPaint);
    super.detach();
  }

  @override
  bool hitTestSelf(Offset position) => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() {
    size = constraints.biggest;
  }

  Offset _paintOffset = Offset.zero;

  Rect? _imageRectIn(RenderBox target) {
    final image = _image;
    final natural =
        _picture?.size ??
        (image == null
            ? null
            : Size(image.width.toDouble(), image.height.toDouble()));
    if (!attached ||
        !hasSize ||
        size.isEmpty ||
        !target.attached ||
        natural == null ||
        (_opacity?.value ?? 1.0) <= 0) {
      return null;
    }

    // 手势状态中的矩形属于最近一次绘制的画布，先恢复同一坐标系计算，
    // 再用渲染树变换映射到覆盖层，不能仅减去 layoutRect 的起点。
    // 查询不能修改控制器，且要使用当前手势，避免缩放时落后绘制一帧。
    final rect = _destination(
      natural,
      _controller.details?.copy(),
    ).shift(-_paintOffset);
    final transformed = MatrixUtils.transformRect(getTransformTo(target), rect);
    return transformed.isFinite && !transformed.isEmpty ? transformed : null;
  }

  Rect _destination(Size natural, GestureDetails? details) {
    final slideOffset = details?.slidePageOffset ?? Offset.zero;
    final layout = (_paintOffset & size).shift(-slideOffset);
    final fitted = applyBoxFit(
      _fit ?? BoxFit.scaleDown,
      natural / _scale,
      size,
    );
    var rect = _alignment.inscribe(fitted.destination, layout);
    if (details != null) {
      rect = details.calculateFinalDestinationRect(layout, rect);
    }
    return rect.shift(slideOffset);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _paintOffset = offset;
    if (_picture case final picture?) {
      if (size.isEmpty || picture.size.isEmpty) return;
      final rect = _destination(picture.size, _controller.details);
      final canvas = context.canvas;
      canvas.save();
      canvas.clipRect(offset & size);
      canvas.translate(rect.left, rect.top);
      canvas.scale(
        rect.width / picture.size.width,
        rect.height / picture.size.height,
      );
      canvas.drawPicture(picture.picture);
      canvas.restore();
      return;
    }
    final ui.Image? image = _image;
    if (image == null) {
      return;
    }
    final double opacityValue = _opacity?.value ?? 1.0;
    if (opacityValue <= 0.0) {
      return;
    }
    final GestureDetails? gestureDetails = _controller.details;
    Rect rect = offset & size;
    if (gestureDetails != null && gestureDetails.slidePageOffset != null) {
      rect = rect.shift(-gestureDetails.slidePageOffset!);
    }
    paintExtendedImage(
      canvas: context.canvas,
      rect: rect,
      image: image,
      scale: _scale,
      opacity: opacityValue,
      fit: _fit,
      alignment: _alignment,
      flipHorizontally: false,
      filterQuality: _filterQuality,
      gestureDetails: gestureDetails,
      detail: _controller.detail,
    );
  }

  @override
  void dispose() {
    _image?.dispose();
    _image = null;
    super.dispose();
  }
}
