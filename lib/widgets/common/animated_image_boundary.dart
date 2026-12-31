import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:native_animated_image/native_animated_image.dart'
    show NativeAnimatedImageProvider;

import '../../services/avif_image_provider.dart';

/// 复用图片的重绘边界观察可见性。列表缓存区仍能加载首帧，只有进屏后
/// Image 才持续监听图片流，同一张图在别处可见时仍可共享播放。
class AnimatedImageBoundary extends StatefulWidget {
  const AnimatedImageBoundary({super.key, required this.child});

  final Widget child;

  /// 以实际解码路径为准，不给静态缩略图增加可见性监听。
  static bool supports(ImageProvider provider) {
    final source = provider is ResizeImage ? provider.imageProvider : provider;
    return source is NativeAnimatedImageProvider ||
        (source is AvifImageProvider && !source.singleFrame);
  }

  static Widget wrap(Image image, {bool isolateStatic = false}) {
    if (supports(image.image)) return AnimatedImageBoundary(child: image);
    return isolateStatic ? RepaintBoundary(child: image) : image;
  }

  @override
  State<AnimatedImageBoundary> createState() => _AnimatedImageBoundaryState();
}

class _AnimatedImageBoundaryState extends State<AnimatedImageBoundary> {
  bool _visible = false;

  void _setVisible(bool visible) {
    if (mounted && visible != _visible) setState(() => _visible = visible);
  }

  @override
  Widget build(BuildContext context) => ImageVisibilityBoundary(
    onVisibilityChanged: _setVisible,
    child: TickerMode(enabled: _visible, child: widget.child),
  );
}

/// 报告图片是否参与当前画面的绘制。自带播放时钟的组件可以直接监听。
class ImageVisibilityBoundary extends RepaintBoundary {
  const ImageVisibilityBoundary({
    super.key,
    required this.onVisibilityChanged,
    required super.child,
  });

  final ValueChanged<bool> onVisibilityChanged;

  @override
  RenderRepaintBoundary createRenderObject(BuildContext context) =>
      _RenderImageBoundary(onVisibilityChanged);

  @override
  void updateRenderObject(
    BuildContext context,
    RenderRepaintBoundary renderObject,
  ) {
    (renderObject as _RenderImageBoundary).onVisibilityChanged =
        onVisibilityChanged;
  }
}

class _RenderImageBoundary extends RenderRepaintBoundary {
  _RenderImageBoundary(this.onVisibilityChanged);

  ValueChanged<bool> onVisibilityChanged;

  @override
  OffsetLayer updateCompositedLayer({required OffsetLayer? oldLayer}) =>
      oldLayer ?? _ImageLayer(this);
}

// 滚动时列表会摘下并重新挂载缓存图层，不一定重画图片。只有图片换帧时，
// 重绘边界本身留在原位，无需逐帧计算可见性或注册全树合成回调。
class _ImageLayer extends OffsetLayer {
  _ImageLayer(this.boundary);

  final _RenderImageBoundary boundary;
  bool _pending = false;

  @override
  void attach(Object owner) {
    super.attach(owner);
    _scheduleCheck();
  }

  @override
  void detach() {
    super.detach();
    _scheduleCheck();
  }

  void _scheduleCheck() {
    // 同一帧可能先摘下再挂回，只在帧末读取最终位置。
    if (_pending) return;
    _pending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pending = false;
      if (!boundary.attached) return;
      boundary.onVisibilityChanged(attached && _inClip());
    });
  }

  // 卡片部分露出时图片可能已完全被裁掉。沿合成树逐层转换到父坐标，
  // 只要还有交集就继续播放，包含横向分页和纵向列表的嵌套裁剪。
  bool _inClip() {
    Layer layer = this;
    var bounds = boundary.paintBounds.shift(offset);
    final transform = Matrix4.identity();
    while (layer.parent != null) {
      final parent = layer.parent!;
      if (parent is OpacityLayer && parent.alpha == 0) return false;
      final clip = parent.describeClipBounds();
      if (clip != null) {
        bounds = bounds.intersect(clip);
        if (bounds.isEmpty) return false;
      }
      parent.applyTransform(layer, transform..setIdentity());
      bounds = MatrixUtils.transformRect(transform, bounds);
      layer = parent;
    }
    // 根图层已应用设备像素比。允许越界绘制的容器仍受窗口范围约束。
    final view = owner;
    return !bounds.isEmpty &&
        (view is! RenderView || view.paintBounds.overlaps(bounds));
  }
}
