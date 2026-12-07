import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

/// 标记 ImageCache 自己的 pending 监听，避免它被误算成仍在看图的视图。
/// ResizeImage 也使用同一缓存入口，淘汰时使用外层真实 key。
class ManagedImageCache extends ImageCache {
  final _trackedPending = <Object, CancelableImageStreamCompleter>{};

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
          result.releaseCacheTracking = () {
            if (identical(_trackedPending[key], result)) {
              _trackedPending.remove(key);
            }
          };
          result.evictPending = () {
            if (!identical(_trackedPending[key], result)) return;
            _trackedPending.remove(key);
            evict(key);
          };
        } else {
          _trackedPending.remove(key);
        }
        return result;
      }, onError: onError);
    } finally {
      created?.registeringCache = false;
    }
  }

  @override
  bool evict(Object key, {bool includeLive = true}) {
    _trackedPending.remove(key);
    return super.evict(key, includeLive: includeLive);
  }

  @override
  void clear() {
    _trackedPending.clear();
    super.clear();
  }
}

/// 同一 completer 的所有消费者退出后，给快速滚回留 250ms，再释放下载租约。
/// 缓存内部监听不计作消费者；其他视图、precacheImage 的监听仍计数。
class CancelableImageStreamCompleter extends MultiFrameImageStreamCompleter {
  CancelableImageStreamCompleter({
    required super.codec,
    required super.scale,
    super.chunkEvents,
    super.debugLabel,
    super.informationCollector,
    required this.cancellation,
  });

  final CancelToken cancellation;
  bool registeringCache = false;
  void Function()? evictPending;
  void Function()? releaseCacheTracking;
  final _cacheListeners = <ImageStreamListener>[];
  final _consumers = <ImageStreamListener>[];
  Timer? _abandon;
  bool loadComplete = false;
  bool _disposed = false;

  @override
  void addListener(ImageStreamListener listener) {
    (registeringCache ? _cacheListeners : _consumers).add(listener);
    if (!registeringCache) {
      _abandon?.cancel();
      _abandon = null;
    }
    super.addListener(listener);
  }

  @override
  void removeListener(ImageStreamListener listener) {
    if (!_cacheListeners.remove(listener)) _consumers.remove(listener);
    super.removeListener(listener);
    if (!_disposed &&
        _consumers.isEmpty &&
        !loadComplete &&
        !cancellation.isCancelled) {
      _abandon ??= Timer(const Duration(milliseconds: 250), () {
        _abandon = null;
        if (_consumers.isNotEmpty || loadComplete) return;
        cancellation.cancel('No image consumers');
        evictPending?.call();
      });
    }
  }

  @override
  void setImage(ImageInfo image) {
    loadComplete = true;
    _abandon?.cancel();
    releaseCacheTracking?.call();
    super.setImage(image);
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
    // Pending cache listener normally keeps the completer alive during grace.
    // When the cache itself is cleared, there is no reason to retain the work.
    _abandon?.cancel();
    releaseCacheTracking?.call();
    if (!loadComplete) cancellation.cancel('Image stream disposed');
    super.onDisposed();
  }
}
