import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import '../../services/blob_image_cache.dart';
import 'image_capture_scope.dart';

/// 只接管 Flutter 因为快滚而暂缓的静态图。正常滚动和空闲时，Image
/// 在列表预建区照常加载，缓存命中也不经过这里。
///
/// 复用 Image 自己的缓存键和监听。帧末按最新布局挑选，下一帧开始时
/// 先登记图片流，随后 ScrollAwareImageProvider 的重试会接上同一条流。
abstract final class ScrollImageLoader {
  static final _waiting = <BuildContext, _Request>{};
  static final _motion = <ScrollPosition, _Motion>{};
  // 一个首帧名额和一个前方取数名额。后者转为解码后仍占预算，直到
  // ImageCache 确认它结束，避免慢网反复换向时每帧都能启动新请求。
  static final _active = <Object>{};
  static _Download? _ahead;
  static bool _scheduled = false;

  /// 用于没有自定义占位的 Image.frameBuilder。
  static Widget frame(
    BuildContext context,
    Widget child,
    int? frame,
    bool sync,
  ) {
    if (frame == null) {
      pending(context);
      return ImageCaptureScope.placeholder(context, child);
    }
    return child;
  }

  /// 在 Image.frameBuilder 还未收到首帧时登记。只接受项目可同步取键、
  /// 可取消的图片流，避免静态预取启动原生动图播放器。
  static void pending(BuildContext context) {
    if (!Scrollable.recommendDeferredLoadingForContext(context)) return;
    final image = context.widget;
    if (image is! Image) return;
    final provider = image.image;
    final source = provider is ResizeImage ? provider.imageProvider : provider;
    if (source is! BlobImageProvider ||
        source.decodeAfter != null ||
        provider is ResizeImage && provider.useLogicalSize ||
        !TickerMode.valuesOf(context).enabled) {
      return;
    }
    final cache = PaintingBinding.instance.imageCache;
    if (cache.maximumSize == 0 || cache.maximumSizeBytes == 0) return;
    final position = Scrollable.of(context).position;
    provider.obtainKey(ImageConfiguration.empty).then((key) {
      if (!context.mounted || cache.statusForKey(key).tracked) return;
      _waiting[context] = _Request(context, position, provider, source, key);
      _schedule();
    });
  }

  static void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    // 只搭载列表和 Flutter 自己的重试帧，等待网络时不驱动额外刷新。
    WidgetsBinding.instance.addPostFrameCallback(_select);
  }

  static void _select(Duration now) {
    _scheduled = false;
    final cache = PaintingBinding.instance.imageCache;
    _active.removeWhere((key) => !cache.statusForKey(key).pending);
    final seen = <ScrollPosition>{};
    _Request? first;
    _Request? next;
    double best = double.infinity;
    double nearest = double.infinity;
    final ahead = _ahead;
    bool hold = false;
    _waiting.removeWhere((_, request) {
      final buffered = request == ahead?.request;
      if (!request.valid ||
          !buffered && cache.statusForKey(request.key).tracked) {
        return true;
      }
      final position = request.position;
      final motion = _motion.putIfAbsent(position, _Motion.new);
      if (seen.add(position)) motion.sample(position, now);
      if (!buffered &&
          _active.isNotEmpty &&
          (ahead != null || _active.length >= 2 || !motion.scanAhead)) {
        return false;
      }
      final rank = request.rank(motion);
      if (buffered) {
        // 进入近区、反向、停止或被释放时都要唤醒原图流，不能把其它
        // 同 key 消费者（例如大图查看器）卡在一个已离开的列表上。
        hold =
            rank != null &&
            rank.downloadOnly &&
            position.isScrollingNotifier.value &&
            WidgetsBinding.instance.hasScheduledFrame &&
            cache.statusForKey(request.key).pending;
        return !hold;
      }
      if (rank == null) return false;
      if (!rank.downloadOnly && rank.distance < best) {
        first = request;
        best = rank.distance;
      } else if (rank.downloadOnly && rank.distance < nearest) {
        next = request;
        nearest = rank.distance;
      }
      return false;
    });
    _motion.removeWhere((position, _) => !seen.contains(position));
    if (ahead != null && !hold) {
      ahead.ready.complete();
      _ahead = null;
      if (cache.statusForKey(ahead.request.key).pending) {
        _active.add(ahead.request.key);
      }
    }
    final visible = first;
    final upcoming = next;
    if (_active.isEmpty && visible != null) _start(visible);
    if (_ahead == null &&
        _active.length < 2 &&
        upcoming != null &&
        upcoming.key != visible?.key) {
      _start(upcoming, buffer: true);
    }
    if (_waiting.isNotEmpty) _schedule();
  }

  static void _start(_Request request, {bool buffer = false}) {
    WidgetsBinding.instance.scheduleFrameCallback((_) {
      if (_waiting[request.context] != request) return;
      final cache = PaintingBinding.instance.imageCache;
      if (!request.valid || cache.statusForKey(request.key).tracked) {
        _waiting.remove(request.context);
        return;
      }
      var provider = request.provider;
      if (buffer) {
        final ahead = _ahead = _Download(request);
        provider = request.bufferUntil(ahead.ready.future);
      } else {
        _active.add(request.key);
        _waiting.remove(request.context);
      }
      provider.resolve(ImageConfiguration.empty);
    });
  }
}

class _Download {
  _Download(this.request);
  final _Request request;
  final ready = Completer<void>();
}

/// 按帧采样实际位移，手拖、惯性、反向列表都不依赖 ScrollActivity 私有状态。
class _Motion {
  Duration? time;
  double pixels = 0;
  double travel = 0;
  double? lastScan;
  bool scanAhead = false;

  void sample(ScrollPosition position, Duration now) {
    final dt = time == null ? 0 : (now - time!).inMicroseconds;
    final delta = position.pixels - pixels;
    // 只预测接下来约 100ms，限一屏。减速时目标自然收回到眼前。
    final span = position.viewportDimension;
    // 在等首帧时不用逐帧测量每个表情的位置，换向或滑过一段再找前方图。
    scanAhead =
        delta != 0 &&
        (lastScan == null ||
            delta * travel < 0 ||
            (position.pixels - lastScan!).abs() >= span / 8);
    if (scanAhead) lastScan = position.pixels;
    travel = dt <= 0 ? 0 : (delta * 100000 / dt).clamp(-span, span);
    pixels = position.pixels;
    time = now;
  }
}

class _Request {
  _Request(this.context, this.position, this.provider, this.source, this.key);

  final BuildContext context;
  final ScrollPosition position;
  final ImageProvider provider;
  final BlobImageProvider source;
  final Object key;

  bool get valid =>
      context.mounted &&
      (context.widget as Image).image == provider &&
      position.hasPixels &&
      position.hasViewportDimension &&
      TickerMode.getValuesNotifier(context).value.enabled &&
      Scrollable.recommendDeferredLoadingForContext(context);

  /// 距离以屏为单位。可见图按预计停留位置排序，其次是即将出现的图。
  /// 已滑过或超出前方一屏的组件，留给正常的 Image 生命周期。
  ({bool downloadOnly, double distance})? rank(_Motion motion) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return null;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return null;
    final rect = MatrixUtils.transformRect(
      box.getTransformTo(viewport),
      box.paintBounds,
    );
    if (!rect.isFinite || rect.isEmpty) return null;
    final vertical = position.axis == Axis.vertical;
    final span = position.viewportDimension;
    if (span <= 0 || !span.isFinite) return null;
    final start = vertical ? rect.top : rect.left;
    final end = vertical ? rect.bottom : rect.right;
    final travel = axisDirectionIsReversed(position.axisDirection)
        ? -motion.travel
        : motion.travel;
    if (end > 0 && start < span) {
      if (travel == 0) return (downloadOnly: false, distance: 0);
      final center = ((start + end) / 2).clamp(0.0, span);
      final predicted = (span / 2 + travel).clamp(0.0, span);
      return (downloadOnly: false, distance: (center - predicted).abs() / span);
    }
    if (travel == 0) return null;
    final gap = travel > 0 ? start - span : -end;
    if (gap < 0 || gap >= span) return null;
    return (
      downloadOnly: gap >= span / 2 || travel.abs() >= span / 2,
      distance: 1 + gap / span,
    );
  }

  /// decodeAfter 不参与缓存键，下载、取消、鉴权与实际的 Image 共用。
  ImageProvider bufferUntil(Future<void> ready) {
    final blob = BlobImageProvider(
      source.url,
      bucket: source.bucket,
      scale: source.scale,
      priority: source.priority,
      fallbackUrl: source.fallbackUrl,
      decodeAfter: ready,
    );
    final resize = provider;
    if (resize is! ResizeImage) return blob;
    return ResizeImage(
      blob,
      width: resize.width,
      height: resize.height,
      policy: resize.policy,
      allowUpscaling: resize.allowUpscaling,
    );
  }
}
