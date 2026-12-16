import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:isolate';
import 'dart:ui' as ui;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show WidgetsBinding, WidgetsBindingObserver;

import 'native/fluxdo_core_library.dart';

/// Rust `resvg` 光栅化结果（调用方持有 [image] 的独立 clone，负责 dispose）。
class ResvgRenderResult {
  const ResvgRenderResult({
    required this.image,
    required this.intrinsicWidth,
    required this.intrinsicHeight,
  });

  final ui.Image image;
  final double intrinsicWidth;
  final double intrinsicHeight;
}

typedef _SvgRenderRgbaNative =
    ffi.Int32 Function(
      ffi.Pointer<ffi.Uint8> svgPtr,
      ffi.Size svgLen,
      ffi.Uint32 maxWidth,
      ffi.Uint32 maxHeight,
      ffi.Pointer<ffi.Pointer<ffi.Uint8>> outBuf,
      ffi.Pointer<ffi.Size> outLen,
      ffi.Pointer<ffi.Uint32> outWidth,
      ffi.Pointer<ffi.Uint32> outHeight,
      ffi.Pointer<ffi.Float> outIntrinsicWidth,
      ffi.Pointer<ffi.Float> outIntrinsicHeight,
    );

typedef _SvgRenderRgbaDart =
    int Function(
      ffi.Pointer<ffi.Uint8> svgPtr,
      int svgLen,
      int maxWidth,
      int maxHeight,
      ffi.Pointer<ffi.Pointer<ffi.Uint8>> outBuf,
      ffi.Pointer<ffi.Size> outLen,
      ffi.Pointer<ffi.Uint32> outWidth,
      ffi.Pointer<ffi.Uint32> outHeight,
      ffi.Pointer<ffi.Float> outIntrinsicWidth,
      ffi.Pointer<ffi.Float> outIntrinsicHeight,
    );

typedef _SvgBufferFreeNative =
    ffi.Void Function(ffi.Pointer<ffi.Uint8> ptr, ffi.Size len);
typedef _SvgBufferFreeDart = void Function(ffi.Pointer<ffi.Uint8> ptr, int len);

// 以完整源码校验相等性。Dart 字符串缓存哈希，重复查询同一源码无需逐字符重算。
typedef _RasterKey = (String, int, int);

/// 复杂静态 SVG 的 Rust `resvg` 后台线程光栅化服务。
///
/// - 在长驻后台 isolate 经 [FluxdoCoreLibrary] 调用 `libfluxdo_core`（`fluxdo_svg`）
///   导出的 `fluxdo_svg_render_rgba`，利用平台系统字体（不内嵌字体文件）生成 premultiplied RGBA8888 纹理；
/// - 对 `<foreignObject>` 等不支持特性或原生库不可用场景返回 `null`，由调用方回退到
///   `jovial_svg` 矢量管线；
/// - 带分桶尺寸 LRU 内存缓存、同键并发合并与内存压力自动释放。
abstract final class SvgResvgService {
  /// 超过该源码字节/字符长度的静态 SVG 走 `resvg` 后台光栅化（避免每帧重绘上千矢量路径）。
  static const int complexSourceThreshold = 24 << 10;

  /// 图元标签数超过该阈值的静态 SVG 同样走 `resvg`。
  static const int complexPrimitiveThreshold = 64;

  /// 与 svg_core 的 MAX_DIMENSION 一致。
  static const int maxDimension = 4096;

  static const int _maxCacheEntries = 64;
  static const int _maxCacheBytes = 64 << 20;
  static const Duration _renderTimeout = Duration(seconds: 15);

  static final RegExp _foreignObjectRe = RegExp(
    r'<(?:[a-z0-9_-]+:)?foreignobject\b',
    caseSensitive: false,
  );

  /// `jovial_svg` 会丢弃或不支持、而 `resvg` 原生支持的静态特性。
  static final RegExp _resvgPreferredFeatureRe = RegExp(
    r'<filter\b|\bfilter\s*[:=]|mix-blend-mode\s*:|<mask\b',
    caseSensitive: false,
  );

  static final RegExp _primitiveTagRe = RegExp(
    r'<(?:path|circle|rect|polygon|polyline|ellipse|line|use|text)\b',
    caseSensitive: false,
  );

  static final _cache = <_RasterKey, _ResvgCacheEntry>{};
  static final _pendingWaiters =
      <_RasterKey, List<Completer<ResvgRenderResult?>>>{};
  static final _inflightReplies = <ReceivePort, Completer<Object?>>{};
  static int _cacheBytes = 0;

  static Future<SendPort?>? _workerFuture;
  static SendPort? _workerPort;
  static Isolate? _workerIsolate;
  static ReceivePort? _workerExitPort;
  static ReceivePort? _workerErrorPort;
  static bool _nativeUnavailable = false;
  static bool _observingMemory = false;
  static final _memoryObserver = _ResvgMemoryObserver();

  @visibleForTesting
  static bool debugForceFallback = false;

  /// 后台预处理使用调用端的可用性，避免读取另一个 isolate 的运行状态。
  static bool get available =>
      !kIsWeb && !debugForceFallback && !_nativeUnavailable;

  /// 检测源码是否包含 `<foreignObject>`（`resvg` 不渲染 HTML foreignObject）。
  static bool hasForeignObject(String svgSource) {
    if (!svgSource.contains('foreign') && !svgSource.contains('FOREIGN') &&
        !svgSource.contains('Foreign')) {
      return false;
    }
    final withoutComments = svgSource.contains('<!--')
        ? svgSource.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '')
        : svgSource;
    return _foreignObjectRe.hasMatch(withoutComments);
  }

  /// 判定静态 SVG 是否应当交给 Rust `resvg` 后台光栅化。
  ///
  /// 轻小简单的纯矢量图标继续走 `jovial_svg`（零额外纹理内存、任意缩放清晰）；
  /// 复杂插画（大源码、高图元数）或含 `<filter>` / `mix-blend-mode` / `<mask>`
  /// 的静态 SVG 交由 `resvg` 后台光栅化；含 `<foreignObject>` 则直接返回 `false` 回退。
  static bool shouldUseResvg(String svgSource) {
    if (!available) return false;
    if (svgSource.isEmpty || hasForeignObject(svgSource)) return false;
    if (svgSource.length >= complexSourceThreshold) return true;
    if (_resvgPreferredFeatureRe.hasMatch(svgSource)) return true;

    var count = 0;
    for (final _ in _primitiveTagRe.allMatches(svgSource)) {
      count++;
      if (count >= complexPrimitiveThreshold) return true;
    }
    return false;
  }

  /// 将请求目标像素尺寸归并到离散分辨率桶，减少布局微调触发的重复光栅化。
  ///
  /// [highResolution]（大图查看器缩放场景）上限 4096；常规场景上限 3072
  /// （兼顾超长竖图信息图清晰度，Rust 侧另以 16M 总像素兜底保护内存）。
  static int bucketDimension(int pixels, {bool highResolution = false}) {
    final cap = highResolution ? maxDimension : 3072;
    final clamped = pixels.clamp(64, cap);
    const buckets = <int>[256, 512, 768, 1024, 1536, 2048, 2560, 3072, 4096];
    for (final b in buckets) {
      if (b >= clamped && b <= cap) return b;
    }
    return cap;
  }

  /// 同步命中检查（返回独立 clone，调用方负责 dispose）。
  static ResvgRenderResult? peek(
    String svgSource, {
    required int maxWidth,
    required int maxHeight,
    bool highResolution = false,
  }) {
    if (!available) return null;
    final bw = bucketDimension(maxWidth, highResolution: highResolution);
    final bh = bucketDimension(maxHeight, highResolution: highResolution);
    final key = (svgSource, bw, bh);
    final entry = _touch(key);
    return entry?.tryCloneResult();
  }

  /// 后台光栅化静态 SVG。不支持或失败时返回 `null`，调用方回退到矢量管线。
  static Future<ResvgRenderResult?> render(
    String svgSource, {
    required int maxWidth,
    required int maxHeight,
    bool highResolution = false,
  }) => renderWithinBounds(
    svgSource,
    maxWidth: bucketDimension(maxWidth, highResolution: highResolution),
    maxHeight: bucketDimension(maxHeight, highResolution: highResolution),
  );

  /// 来源已有固定像素预算时不再向上分桶，仍复用同一套缓存和后台线程。
  static Future<ResvgRenderResult?> renderWithinBounds(
    String svgSource, {
    required int maxWidth,
    required int maxHeight,
  }) async {
    if (!available) return null;
    if (svgSource.isEmpty) return null;

    _ensureMemoryObserver();

    final bw = maxWidth.clamp(1, maxDimension);
    final bh = maxHeight.clamp(1, maxDimension);
    final key = (svgSource, bw, bh);

    final cached = _touch(key)?.tryCloneResult();
    if (cached != null) {
      return cached;
    }

    // 同键并发合并：使用 Completer 列表在放入缓存的同一同步 turn 内为每个等待者
    // 分发独立 clone，杜绝 await 间隙被 clearCache/LRU dispose 导致的悬空崩溃。
    final completer = Completer<ResvgRenderResult?>();
    final existingWaiters = _pendingWaiters[key];
    if (existingWaiters != null) {
      existingWaiters.add(completer);
      return completer.future;
    }

    final waiters = <Completer<ResvgRenderResult?>>[completer];
    _pendingWaiters[key] = waiters;
    unawaited(_renderAndDispatch(key, svgSource, bw, bh, waiters));
    return completer.future;
  }

  static Future<void> _renderAndDispatch(
    _RasterKey key,
    String svgSource,
    int maxWidth,
    int maxHeight,
    List<Completer<ResvgRenderResult?>> waiters,
  ) async {
    _ResvgCacheEntry? entry;
    try {
      entry = await _renderUncached(svgSource, maxWidth, maxHeight);
      if (entry != null) {
        // 先为所有等待者同步分发独立 clone，再移交 master 所有权给 LRU 缓存，
        // 即使单图触发淘汰或紧接着内存压力清缓存也绝不影响已派发的 clone。
        final pending = _pendingWaiters.remove(key) ?? waiters;
        for (final w in pending) {
          if (!w.isCompleted) {
            w.complete(entry.tryCloneResult());
          }
        }
        _put(key, entry);
        return;
      }
    } catch (_) {
      entry?.dispose();
    }

    final pending = _pendingWaiters.remove(key) ?? waiters;
    for (final w in pending) {
      if (!w.isCompleted) {
        w.complete(null);
      }
    }
  }

  static Future<_ResvgCacheEntry?> _renderUncached(
    String svgSource,
    int maxWidth,
    int maxHeight,
  ) async {
    try {
      final port = _workerPort ?? await (_workerFuture ??= _startWorker());
      if (port == null) return null;

      // 同组 isolate 可共享不可变字符串，UTF-8 编码和 FFI 入参复制均留在后台。
      final reply = ReceivePort();
      final replyCompleter = Completer<Object?>();
      _inflightReplies[reply] = replyCompleter;
      reply.listen((msg) {
        if (!replyCompleter.isCompleted) replyCompleter.complete(msg);
      });
      port.send((svgSource, maxWidth, maxHeight, reply.sendPort));

      final Object? response;
      try {
        response = await replyCompleter.future.timeout(_renderTimeout);
      } on TimeoutException {
        _resetWorker();
        return null;
      } finally {
        _inflightReplies.remove(reply);
        reply.close();
      }

      if (response is! (int, int, double, double, TransferableTypedData)) {
        return null;
      }

      final (width, height, intrinsicW, intrinsicH, pixelData) = response;
      final pixels = pixelData.materialize().asUint8List();
      if (width <= 0 || height <= 0 || pixels.length != width * height * 4) {
        return null;
      }

      final image = await _decodeRgbaImage(pixels, width, height);
      return _ResvgCacheEntry(
        image: image,
        intrinsicWidth: intrinsicW,
        intrinsicHeight: intrinsicH,
        // 键也持有源码，按 UTF-16 上界计入预算。
        bytes: width * height * 4 + svgSource.length * 2,
      );
    } catch (_) {
      return null;
    }
  }

  static Future<ui.Image> _decodeRgbaImage(
    Uint8List pixels,
    int width,
    int height,
  ) {
    final completer = Completer<ui.Image>();
    ui.decodeImageFromPixels(
      pixels,
      width,
      height,
      ui.PixelFormat.rgba8888,
      completer.complete,
    );
    return completer.future;
  }

  static Future<SendPort?> _startWorker() async {
    final ready = ReceivePort();
    final exitPort = ReceivePort();
    final errorPort = ReceivePort();
    _workerExitPort?.close();
    _workerErrorPort?.close();
    _workerExitPort = exitPort;
    _workerErrorPort = errorPort;
    try {
      final completer = Completer<SendPort?>();
      void completeOnce(SendPort? port) {
        if (!completer.isCompleted) completer.complete(port);
      }

      ready.listen((msg) => completeOnce(msg is SendPort ? msg : null));
      errorPort.listen((_) {
        completeOnce(null);
        // Worker 异常崩溃时立刻唤醒全部排队请求，防止各自干等 15s 超时。
        if (identical(_workerErrorPort, errorPort)) {
          _resetWorker();
        }
      });
      exitPort.listen((_) {
        completeOnce(null);
        if (identical(_workerExitPort, exitPort)) {
          _resetWorker();
        }
      });

      _workerIsolate = await Isolate.spawn(
        _workerMain,
        ready.sendPort,
        onError: errorPort.sendPort,
        onExit: exitPort.sendPort,
        debugName: 'fluxdo-resvg-worker',
      );
      final port = await completer.future.timeout(
        const Duration(seconds: 5),
        onTimeout: () => null,
      );
      _workerPort = port;
      if (port == null) {
        _nativeUnavailable = true;
        _resetWorker();
      }
      return port;
    } catch (_) {
      _resetWorker();
      return null;
    } finally {
      ready.close();
    }
  }

  static void _resetWorker() {
    final iso = _workerIsolate;
    _workerIsolate = null;
    _workerPort = null;
    _workerFuture = null;
    _workerExitPort?.close();
    _workerExitPort = null;
    _workerErrorPort?.close();
    _workerErrorPort = null;
    iso?.kill(priority: Isolate.immediate);

    // 立即终止所有指向旧 Worker 的排队等待，避免超时雪崩。
    if (_inflightReplies.isNotEmpty) {
      final entries = _inflightReplies.entries.toList(growable: false);
      _inflightReplies.clear();
      for (final entry in entries) {
        entry.key.close();
        if (!entry.value.isCompleted) {
          entry.value.complete(null);
        }
      }
    }
  }

  static void _workerMain(SendPort ready) {
    final ffi.DynamicLibrary? lib;
    try {
      lib = FluxdoCoreLibrary.open(
        requiredSymbol: 'fluxdo_svg_render_rgba',
      );
      if (lib == null ||
          !lib.providesSymbol('fluxdo_svg_render_rgba') ||
          !lib.providesSymbol('fluxdo_svg_buffer_free')) {
        ready.send(null);
        return;
      }
    } catch (_) {
      ready.send(null);
      return;
    }

    final renderFn = lib
        .lookupFunction<_SvgRenderRgbaNative, _SvgRenderRgbaDart>(
          'fluxdo_svg_render_rgba',
        );
    final freeFn = lib.lookupFunction<_SvgBufferFreeNative, _SvgBufferFreeDart>(
      'fluxdo_svg_buffer_free',
    );

    final requests = ReceivePort();
    ready.send(requests.sendPort);

    final queue = Queue<(String, int, int, SendPort)>();
    var scheduled = false;

    void drain() {
      if (queue.isEmpty) {
        scheduled = false;
        return;
      }
      final (payload, maxW, maxH, reply) = queue.removeFirst();
      try {
        if (hasForeignObject(payload)) {
          reply.send(null);
          Timer.run(drain);
          return;
        }
        final bytes = utf8.encode(payload);
        final inPtr = calloc<ffi.Uint8>(bytes.length);
        final outBufPtr = calloc<ffi.Pointer<ffi.Uint8>>();
        final outLenPtr = calloc<ffi.Size>();
        final outWPtr = calloc<ffi.Uint32>();
        final outHPtr = calloc<ffi.Uint32>();
        final outIwPtr = calloc<ffi.Float>();
        final outIhPtr = calloc<ffi.Float>();

        try {
          inPtr.asTypedList(bytes.length).setAll(0, bytes);
          final status = renderFn(
            inPtr,
            bytes.length,
            maxW,
            maxH,
            outBufPtr,
            outLenPtr,
            outWPtr,
            outHPtr,
            outIwPtr,
            outIhPtr,
          );
          if (status != 0) {
            reply.send(null);
          } else {
            final buf = outBufPtr.value;
            final len = outLenPtr.value;
            final w = outWPtr.value;
            final h = outHPtr.value;
            final iw = outIwPtr.value;
            final ih = outIhPtr.value;
            try {
              if (buf == ffi.nullptr || len == 0 || w == 0 || h == 0) {
                reply.send(null);
              } else {
                // 拷贝至 TransferableTypedData 后立即释放 Rust 缓冲区，零原生泄漏。
                final transferable = TransferableTypedData.fromList([
                  buf.asTypedList(len),
                ]);
                reply.send((w, h, iw, ih, transferable));
              }
            } finally {
              if (buf != ffi.nullptr && len > 0) {
                freeFn(buf, len);
              }
            }
          }
        } finally {
          calloc.free(inPtr);
          calloc.free(outBufPtr);
          calloc.free(outLenPtr);
          calloc.free(outWPtr);
          calloc.free(outHPtr);
          calloc.free(outIwPtr);
          calloc.free(outIhPtr);
        }
      } catch (_) {
        reply.send(null);
      }
      Timer.run(drain);
    }

    requests.listen((message) {
      if (message is (String, int, int, SendPort)) {
        queue.addLast(message);
        if (!scheduled) {
          scheduled = true;
          Timer.run(drain);
        }
      }
    });
  }

  static void _ensureMemoryObserver() {
    if (_observingMemory) return;
    _observingMemory = true;
    WidgetsBinding.instance.addObserver(_memoryObserver);
  }

  static _ResvgCacheEntry? _touch(_RasterKey key) {
    final entry = _cache.remove(key);
    if (entry != null) _cache[key] = entry;
    return entry;
  }

  static void _put(_RasterKey key, _ResvgCacheEntry entry) {
    if (entry.bytes > _maxCacheBytes) {
      entry.dispose();
      return;
    }
    final previous = _cache.remove(key);
    if (previous != null) {
      _cacheBytes -= previous.bytes;
      previous.dispose();
    }
    _cache[key] = entry;
    _cacheBytes += entry.bytes;
    while (_cache.length > 1 &&
        (_cache.length > _maxCacheEntries || _cacheBytes > _maxCacheBytes)) {
      final evictKey = _cache.keys.first;
      final evicted = _cache.remove(evictKey)!;
      _cacheBytes -= evicted.bytes;
      evicted.dispose();
    }
  }

  static void clearCache() {
    for (final entry in _cache.values) {
      entry.dispose();
    }
    _cache.clear();
    _cacheBytes = 0;
  }

  @visibleForTesting
  static void debugReset() {
    clearCache();
    for (final waiters in _pendingWaiters.values) {
      for (final w in waiters) {
        if (!w.isCompleted) w.complete(null);
      }
    }
    _pendingWaiters.clear();
    _nativeUnavailable = false;
    debugForceFallback = false;
    _resetWorker();
  }
}

class _ResvgCacheEntry {
  _ResvgCacheEntry({
    required this.image,
    required this.intrinsicWidth,
    required this.intrinsicHeight,
    required this.bytes,
  });

  final ui.Image image;
  final double intrinsicWidth;
  final double intrinsicHeight;
  final int bytes;
  bool _disposed = false;

  ResvgRenderResult? tryCloneResult() {
    if (_disposed) return null;
    return ResvgRenderResult(
      image: image.clone(),
      intrinsicWidth: intrinsicWidth,
      intrinsicHeight: intrinsicHeight,
    );
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    image.dispose();
  }
}

class _ResvgMemoryObserver extends WidgetsBindingObserver {
  @override
  void didHaveMemoryPressure() => SvgResvgService.clearCache();
}
