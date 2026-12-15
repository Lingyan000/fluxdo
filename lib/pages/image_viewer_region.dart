part of 'image_viewer_page.dart';

/// 一页只持有一块高清区域，拖出该区域时先显示预览。
class _ViewerRegion {
  _ViewerRegion(this.controller, this.preview, this.pixelRatio, this.load) {
    controller.addListener(_schedule);
    _schedule();
  }

  final ImageGestureController controller;
  final Size preview;
  final double pixelRatio;
  final Future<Uint8List?> Function() load;

  Timer? _timer;
  bool _framePending = false;
  bool _busy = false;
  bool _disabled = false;
  int _generation = 0;
  GestureDetails? _observed;
  Uint8List? _data;
  Size? _sourceSize;
  int _step = 0;

  void _release() {
    _generation++;
    _data = null;
    _sourceSize = null;
    controller.replaceDetail(null);
  }

  void _schedule() {
    if (_disabled || identical(_observed, controller.details)) return;
    _observed = controller.details;
    _timer?.cancel();
    if ((_observed?.totalScale ?? 1) <= 1) {
      _release();
      return;
    }
    // 手势通知早于当帧绘制，必须等画布写回新矩形后再计时。
    // 较慢的一帧中也不能用上一次绘制的可见区域判断是否需要补清。
    if (_framePending) return;
    _framePending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _framePending = false;
      if (_disabled || (_observed?.totalScale ?? 1) <= 1) return;
      _timer?.cancel();
      _timer = Timer(const Duration(milliseconds: 90), _refresh);
    });
  }

  Rect? _visible() {
    final details = controller.details;
    final rect = details?.destinationRect;
    final layout = details?.layoutRect;
    if (rect == null ||
        layout == null ||
        rect.longestSide * pixelRatio <= preview.longestSide) {
      return null;
    }
    return ImageRegionRequest.visible(rect, layout);
  }

  Future<void> _refresh() async {
    if (_disabled || _busy) return;
    if (_visible() == null) {
      _release();
      return;
    }
    _busy = true;
    final generation = _generation;
    final gesture = _observed;
    try {
      final data = _data ?? await load();
      if (generation != _generation || data == null) return;
      final size = _sourceSize ?? await imageRegionSourceSize(data);
      if (generation != _generation) return;
      if (size == null || size.longestSide <= preview.longestSide) {
        dispose();
        return;
      }
      _sourceSize = size;
      _data = data;
      final visible = _visible();
      if (visible == null) return;
      final request = ImageRegionRequest.plan(visible, size);
      if (request == null ||
          size.longestSide / request.step <= preview.longestSide) {
        return;
      }
      final previous = controller.detail;
      if (previous != null &&
          _step <= request.step &&
          (previous.fraction == request.fraction ||
              previous.fraction.intersect(visible) == visible)) {
        return;
      }

      final image = await decodeImageRegion(data, request);
      if (generation != _generation ||
          _visible()?.overlaps(request.fraction) != true) {
        image?.dispose();
        return;
      }
      if (image == null) {
        dispose();
        return;
      }
      _step = request.step;
      controller.replaceDetail((image: image, fraction: request.fraction));
    } catch (error) {
      if (generation == _generation) {
        debugPrint('长图局部解码失败，保留预览 $error');
        dispose();
      }
    } finally {
      _busy = false;
      if (!_disabled &&
          !identical(gesture, _observed) &&
          (_observed?.totalScale ?? 1) > 1) {
        _timer?.cancel();
        _timer = Timer(const Duration(milliseconds: 90), _refresh);
      }
    }
  }

  void dispose() {
    if (_disabled) return;
    _disabled = true;
    _timer?.cancel();
    controller.removeListener(_schedule);
    _release();
  }
}
