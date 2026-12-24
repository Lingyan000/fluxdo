part of 'theme_scene.dart';

/// 路由和各个遮挡层只在绘制时借用图片，不在画笔上保留可能被淘汰的句柄。
/// 缓存仅覆盖顶栏，按最近使用顺序回收缩放、分栏拖动和主题切换产生的旧尺寸。
class _SceneCache extends WidgetsBindingObserver {
  _SceneCache._() {
    WidgetsBinding.instance.addObserver(this);
  }

  static final instance = _SceneCache._();
  static const _maxPixels = 3 * 1024 * 1024; // RGBA8888 约 12 MiB
  static const _maxEntries = 12;

  final _images = <(Record, Size), ui.Image>{};
  final _paint = Paint()..filterQuality = FilterQuality.low;
  int _pixels = 0;

  bool draw(Canvas canvas, ThemeScenePainter painter, Rect band, double scale) {
    final ratio = painter.devicePixelRatio!;
    final key = (painter._configuration, band.size);
    var image = _images.remove(key);
    try {
      if (image == null) {
        final width = (band.width * ratio).ceil();
        final height = (band.height * ratio).ceil();
        final pixels = width * height;
        if (pixels > _maxPixels) return false;
        while (_images.length >= _maxEntries || _pixels + pixels > _maxPixels) {
          _evict(_images.keys.first);
        }
        final recorder = ui.PictureRecorder();
        final offscreen = Canvas(recorder)
          ..drawColor(painter.surface, BlendMode.src)
          ..scale(ratio);
        painter._paintBand(offscreen, band, scale);
        final picture = recorder.endRecording();
        try {
          image = picture.toImageSync(width, height);
        } finally {
          picture.dispose();
        }
        _pixels += pixels;
      }
      _images[key] = image;
      // 原画已在逻辑边缘裁过一次。完整取样最后一个物理像素，避免分数
      // 像素密度下再裁一次，导致云层和缩略图下缘出现一条浅线。
      final pixels = Size(image.width.toDouble(), image.height.toDouble());
      canvas.drawImageRect(
        image,
        Offset.zero & pixels,
        Offset.zero & (pixels / ratio),
        _paint,
      );
      return true;
    } on ui.PictureRasterizationException {
      // 设备纹理上限或图形上下文异常会延迟到取样时报错，本帧直接画原图。
      _evict(key);
      return false;
    }
  }

  void _evict((Record, Size) key) {
    final image = _images.remove(key);
    if (image == null) return;
    _pixels -= image.width * image.height;
    image.dispose();
  }

  @override
  void didHaveMemoryPressure() {
    for (final image in _images.values) {
      image.dispose();
    }
    _images.clear();
    _pixels = 0;
  }
}
