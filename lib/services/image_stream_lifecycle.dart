import 'dart:async';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter/scheduler.dart';

/// 标记 ImageCache 自己的 pending 监听，避免它被误算成仍在看图的视图。
/// ResizeImage 也使用同一缓存入口，淘汰时使用外层真实 key。
class ManagedImageCache extends ImageCache {
  final _trackedPending = <Object, CancelableImageStreamCompleter>{};
  final _trackedOwners = <Object, CancelableImageStreamCompleter>{};

  @override
  ImageStreamCompleter? putIfAbsent(
    Object key,
    ImageStreamCompleter Function() loader, {
    ImageErrorListener? onError,
  }) {
    CancelableImageStreamCompleter? created;
    try {
      return super.putIfAbsent(key, () {
        final result = loader();
        if (result is CancelableImageStreamCompleter) {
          created = result;
          result.registeringCache = true;
          _trackedPending[key] = result;
          _trackedOwners[key] = result;
          result.releaseCacheTracking = () {
            if (identical(_trackedPending[key], result)) {
              _trackedPending.remove(key);
            }
          };
          result.releaseOwnerTracking = () {
            if (identical(_trackedOwners[key], result)) {
              _trackedOwners.remove(key);
            }
          };
          result.evictPending = () {
            if (!identical(_trackedPending[key], result)) return;
            evict(key);
          };
          result.evictFromCache = () {
            if (!identical(_trackedOwners[key], result)) return;
            evict(key);
          };
        } else {
          _trackedPending.remove(key);
          _trackedOwners.remove(key);
        }
        return result;
      }, onError: onError);
    } finally {
      created?.registeringCache = false;
    }
  }

  void _syncKey(Object key) {
    final status = statusForKey(key);
    if (!status.pending) _trackedPending.remove(key);
    if (status.untracked) _trackedOwners.remove(key);
  }

  @override
  bool evict(Object key, {bool includeLive = true}) {
    final removed = super.evict(key, includeLive: includeLive);
    _syncKey(key);
    return removed;
  }

  @override
  void clear() {
    super.clear();
    _trackedOwners.keys.toList().forEach(_syncKey);
  }

  @override
  void clearLiveImages() {
    super.clearLiveImages();
    _trackedOwners.keys.toList().forEach(_syncKey);
  }
}

/// 同一 completer 的所有消费者退出后，给快速滚回留 250ms，再释放下载租约。
/// 缓存内部监听不计作消费者；其他视图、precacheImage 的监听仍计数。
/// 流持有已展示帧；播放器独占 codec 和至多一张待展示帧。恢复时替换整个
/// codec，按新资源自己的帧时长、循环次数重新计时，监听者仍留在原流。
class CancelableImageStreamCompleter extends ImageStreamCompleter {
  CancelableImageStreamCompleter({
    required Future<ui.Codec> codec,
    required this.scale,
    Stream<ImageChunkEvent>? chunkEvents,
    String? debugLabel,
    this.informationCollector,
    required this.cancellation,
    this.reloadCodec,
    this.verifyFrame,
    this.beforeEmitFrame,
    this.onFrameBlocked,
  }) {
    this.debugLabel = debugLabel;
    codec.then(_acceptCodec, onError: _handleError);
    _chunks = chunkEvents?.listen(reportImageChunkEvent, onError: _handleError);
  }

  final double scale;
  final InformationCollector? informationCollector;
  final Future<ui.Codec> Function()? reloadCodec;
  final Future<bool> Function()? verifyFrame;
  bool Function()? beforeEmitFrame;
  VoidCallback? onFrameBlocked;
  StreamSubscription<ImageChunkEvent>? _chunks;
  ui.Codec? _codec;
  ui.FrameInfo? _next;
  int? _frameCallback;
  Timer? _timer;
  Duration? _nextDue;
  int _framesShown = 0;
  int _consecutiveReloads = 0;
  bool _busy = false;
  bool _needsReload = false;
  bool _blockReplay = false;
  bool _failed = false;

  final CancelToken cancellation;
  bool registeringCache = false;
  void Function()? evictPending;
  void Function()? evictFromCache;
  void Function()? releaseCacheTracking;
  void Function()? releaseOwnerTracking;

  final _listeners =
      <
        ({
          ImageStreamListener original,
          ImageStreamListener registered,
          bool cache,
        })
      >[];
  bool get _hasConsumers => _listeners.any((entry) => !entry.cache);
  Timer? _abandon;
  bool loadComplete = false;
  bool _disposed = false;

  bool get isDisposed => _disposed;

  void _acceptCodec(ui.Codec codec) {
    if (_disposed || cancellation.isCancelled) {
      codec.dispose();
      return;
    }
    _codec = codec;
    _framesShown = 0;
    _nextDue = null;
    _advance();
  }

  void _handleError(Object error, StackTrace stack) {
    _failed = true;
    _releasePlayback();
    if (_disposed) return;
    reportError(
      context: ErrorDescription('resolving an image'),
      exception: error,
      stack: stack,
      informationCollector: informationCollector,
      silent: true,
    );
  }

  void _pauseClock() {
    if (_frameCallback case final id?) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(id);
      _frameCallback = null;
    }
    _timer?.cancel();
    _timer = null;
    _nextDue = null;
  }

  void _releasePlayback() {
    _pauseClock();
    _next?.image.dispose();
    _next = null;
    _codec?.dispose();
    _codec = null;
  }

  void _invalidate() {
    // 直到新帧真正派发，父类保留的仍然是旧帧，重拉期间也不能回放。
    _blockReplay = true;
    _needsReload = true;
    _pauseClock();
    onFrameBlocked?.call();
    _advance();
  }

  void _advance() {
    if (_disposed ||
        _busy ||
        _failed ||
        !hasListeners ||
        cancellation.isCancelled) {
      return;
    }
    if (_needsReload) {
      _releasePlayback();
      _needsReload = false;
      unawaited(_reload());
    } else if (_codec != null && _next == null) {
      unawaited(_decode());
    } else if (_next != null && _timer == null && _frameCallback == null) {
      if (_codec!.frameCount == 1) {
        _present(Duration.zero);
      } else {
        _frameCallback = SchedulerBinding.instance.scheduleFrameCallback(
          _present,
        );
      }
    }
  }

  Future<void> _reload() async {
    _busy = true;
    try {
      if (reloadCodec == null || ++_consecutiveReloads > 2) {
        throw StateError('图片帧交付前凭据持续失效');
      }
      _acceptCodec(await reloadCodec!());
    } catch (error, stack) {
      _handleError(error, stack);
    } finally {
      _busy = false;
    }
    _advance();
  }

  Future<void> _decode() async {
    _busy = true;
    ui.FrameInfo? frame;
    try {
      frame = await _codec!.getNextFrame();
      if (!_disposed && !_needsReload) {
        final valid = verifyFrame == null || await verifyFrame!();
        if (!_disposed && !_needsReload) {
          if (valid) {
            _next = frame;
            frame = null;
          } else {
            _invalidate();
          }
        }
      }
    } catch (error, stack) {
      _handleError(error, stack);
    } finally {
      frame?.image.dispose();
      _busy = false;
    }
    _advance();
  }

  void _present(Duration now) {
    _frameCallback = null;
    final due = _nextDue;
    if (due != null && now < due) {
      _timer = Timer((due - now) * timeDilation, () {
        _timer = null;
        _advance();
      });
      return;
    }
    final frame = _next!;
    _next = null;
    final codec = _codec!;
    _nextDue = now + frame.duration;
    _framesShown++;
    if (codec.frameCount == 1 ||
        (codec.repetitionCount >= 0 &&
            _framesShown ~/ codec.frameCount > codec.repetitionCount)) {
      _codec = null;
      codec.dispose();
    }
    setImage(
      ImageInfo(image: frame.image, scale: scale, debugLabel: debugLabel),
    );
    _advance();
  }

  @override
  void setImage(ImageInfo image) {
    if (beforeEmitFrame?.call() == false) {
      image.dispose();
      _invalidate();
      return;
    }
    _blockReplay = false;
    _consecutiveReloads = 0;
    loadComplete = true;
    _abandon?.cancel();
    releaseCacheTracking?.call();
    super.setImage(image);
  }

  @override
  void addListener(ImageStreamListener listener) {
    // 父类会在注册时回放最后一张图，即使单帧 codec 早已释放。仅截住这次回放，
    // 保留错误和进度监听，并让原 listener 仍可在回调中同步移除自身。
    final invalid =
        loadComplete && !_blockReplay && beforeEmitFrame?.call() == false;
    var attaching = true;
    final registered = _blockReplay || invalid
        ? ImageStreamListener(
            (image, sync) {
              if (attaching) {
                image.dispose();
              } else {
                listener.onImage(image, sync);
              }
            },
            onChunk: listener.onChunk,
            onError: listener.onError,
            reportErrors: listener.reportErrors,
          )
        : listener;
    _listeners.add((
      original: listener,
      registered: registered,
      cache: registeringCache,
    ));
    if (!registeringCache) {
      _abandon?.cancel();
      _abandon = null;
    }
    if (invalid) _blockReplay = true;
    super.addListener(registered);
    attaching = false;
    if (invalid && !_disposed) _invalidate();
    _advance();
  }

  @override
  void removeListener(ImageStreamListener listener) {
    final index = _listeners.indexWhere((entry) => entry.original == listener);
    if (index < 0) return;
    super.removeListener(_listeners.removeAt(index).registered);
    if (!hasListeners) _pauseClock();
    if (!_disposed &&
        !_hasConsumers &&
        !loadComplete &&
        !cancellation.isCancelled) {
      _abandon ??= Timer(const Duration(milliseconds: 250), () {
        _abandon = null;
        if (_hasConsumers || loadComplete) return;
        cancellation.cancel('No image consumers');
        evictPending?.call();
      });
    }
  }

  @override
  void reportError({
    DiagnosticsNode? context,
    required Object exception,
    StackTrace? stack,
    InformationCollector? informationCollector,
    bool silent = false,
  }) {
    final isSelfCancel =
        cancellation.isCancelled &&
        identical(exception, cancellation.cancelError);
    if (isSelfCancel) {
      // 已 dispose 的流无法再挂监听，直接吞掉避免冒泡到全局 FlutterError.onError。
      if (_disposed) return;
      // 仍存活（如被 keepAlive 保留）时通过一次性空监听屏蔽全局上报，
      // 同时走完 super.reportError 以保存 _currentError，确保后续重挂监听者能收到取消结果。
      addEphemeralErrorListener((_, _) {});
    }
    super.reportError(
      context: context,
      exception: exception,
      stack: stack,
      informationCollector: informationCollector,
      silent: silent,
    );
  }

  @override
  void onDisposed() {
    _disposed = true;
    _chunks?.cancel();
    _releasePlayback();
    _abandon?.cancel();
    releaseCacheTracking?.call();
    releaseOwnerTracking?.call();
    if (!cancellation.isCancelled) cancellation.cancel('Image stream disposed');
    super.onDisposed();
  }
}
