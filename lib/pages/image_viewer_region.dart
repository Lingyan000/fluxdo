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

  bool _framePending = false;
  bool _busy = false;
  bool _pending = false;
  bool _disabled = false;
  int _generation = 0;
  GestureDetails? _observed;
  ImageRegionSource? _source;
  int _step = 0;

  void _release() {
    _generation++;
    _pending = false;
    _source = null;
    controller.replaceDetail(null);
  }

  void _schedule() {
    final target = controller.doubleTapTarget;
    final next = target ?? controller.details;
    if (_disabled || identical(_observed, next)) return;
    _observed = next;
    if ((_observed?.totalScale ?? 1) <= 1) {
      // 缩回时保留已有高清图直到动画结束，避免第一帧就变糊。
      if (target == null) _release();
      return;
    }
    // 双击已有准确落点，和弹簧动画同时解码，跳过中间倍率。
    if (target != null) {
      _request();
      return;
    }
    // 拖动和捏合要等画布写回新矩形，每帧合并为一次请求。
    if (_framePending) return;
    _framePending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _framePending = false;
      if (controller.doubleTapTarget == null) _request();
    });
  }

  void _request() {
    if (_disabled || (_observed?.totalScale ?? 1) <= 1) return;
    // 同时只解一块。忙时仅保留最新视口，完成后直接接着处理。
    if (_busy) {
      _pending = true;
      return;
    }
    unawaited(_refresh());
  }

  Rect? _visible() {
    final details = _observed;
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
    if (_visible() == null) {
      _release();
      return;
    }
    _busy = true;
    final generation = _generation;
    try {
      var source = _source;
      if (source == null) {
        final data = await load();
        if (generation != _generation || data == null) return;
        source = await ImageRegionSource.open(
          data,
          preview: preview,
          isCurrent: () => generation == _generation && _visible() != null,
        );
        if (generation != _generation || _visible() == null) return;
        if (source == null || source.size.longestSide <= preview.longestSide) {
          dispose();
          return;
        }
        _source = source;
      }
      final visible = _visible();
      if (visible == null) return;
      final request = source.plan(visible);
      if (request == null ||
          source.size.longestSide / request.step <= preview.longestSide) {
        return;
      }
      final previous = controller.detail;
      bool covered(Rect rect) =>
          previous != null &&
          _step <= request.step &&
          previous.fraction.intersect(rect) == rect;
      if (covered(visible) ||
          (_step <= request.step && previous?.fraction == request.fraction)) {
        return;
      }

      final image = await source.decode(request);
      // 快速反向拖动回原区域时，迟到的结果不能把仍清晰的画面换掉。
      final latest = _visible();
      if (generation != _generation ||
          latest == null ||
          !latest.overlaps(request.fraction) ||
          covered(latest)) {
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
      if (_pending) {
        _pending = false;
        _request();
      }
    }
  }

  void dispose() {
    if (_disabled) return;
    _disabled = true;
    controller.removeListener(_schedule);
    _release();
  }
}
