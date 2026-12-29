import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../theme/app_background.dart';
import '../../theme/neutral_ramps.dart';

/// 透明模式的页面背景：不透明底色 + 用户背景图 + 遮罩。
///
/// 每条普通页面路由独立承载，随页面一起转场，避免透出上一页内容。
/// 图片固定不滚动，内容在其上滚动。
///
/// 遮罩颜色跟随亮度（浅色盖白、深色盖黑），透明度由用户调节且
/// 明暗分开记忆——同一张图在两种亮度下都能调出可读性。
///
/// 模糊背景（`blurSigma > 0`）采用「拖动实时、静态共享」策略：
/// - 参数连续变更期间（如拖动滑块）走实时 `ImageFiltered` 保证跟手；
/// - 参数稳定后仅对确认单帧的静态图按**实际绘制尺寸**异步烘焙下采样预模糊
///   `ui.Image`，同尺寸页面背景与全部整页 `PageBackdrop` 经 `RawImage` 共享复用，
///   局部不同比例卡片按自身尺寸独立取景烘焙避免二次裁切跳变；
/// - 多帧动图（GIF / APNG / WebP 等）保持实时 `ImageFiltered` 路径持续播放，
///   避免切为静态纹理导致停播；
/// - 缓存严格有界并采用引用计数管理，淘汰、换图或退出自定义背景时
///   100% 显式释放旧 `ui.Image` 与中间 `ui.Picture`。
class AppBackgroundLayer extends StatefulWidget {
  const AppBackgroundLayer({super.key, required this.background});

  final AppBackground background;

  static const Duration _defaultBakeDebounce = Duration(milliseconds: 120);

  /// 测试用：累计 [AppBackgroundLayer] build 次数。
  @visibleForTesting
  static int debugBuildCount = 0;

  /// 测试用：累计执行预模糊离线烘焙（`Picture.toImage`）的次数。
  @visibleForTesting
  static int debugBakeCount = 0;

  /// 测试用：覆盖预模糊防抖时长（默认 120ms）。
  @visibleForTesting
  static Duration debugBakeDebounce = _defaultBakeDebounce;

  /// 测试用：当前缓存中保留的预模糊条目数。
  @visibleForTesting
  static int get debugCacheEntryCount =>
      _BlurredBackdropCache.instance.entryCount;

  /// 测试用：读取当前缓存中的预模糊 `ui.Image` 列表（从最旧到最新）。
  @visibleForTesting
  static List<ui.Image> debugCachedImages() =>
      _BlurredBackdropCache.instance.cachedImages;

  /// 测试用：当前是否存在正在执行中的异步预模糊烘焙/单帧探测任务。
  @visibleForTesting
  static bool get debugHasPendingBakes =>
      _BlurredBackdropCache.instance.hasPendingBakes;

  /// 测试用：重置预模糊缓存并释放全部缓存纹理。
  @visibleForTesting
  static void debugResetCache() {
    _BlurredBackdropCache.instance.reset();
    debugBuildCount = 0;
    debugBakeCount = 0;
    debugBakeDebounce = _defaultBakeDebounce;
  }

  @override
  State<AppBackgroundLayer> createState() => _AppBackgroundLayerState();
}

class _AppBackgroundLayerState extends State<AppBackgroundLayer> {
  Size _viewportSize = Size.zero;
  Size? _layoutSize;
  double _dpr = 1.0;
  _BlurredBackdropKey? _key;
  _BlurredBackdropEntry? _entry;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 仅订阅视口尺寸与像素比，避免软键盘动画修改 viewInsets 触发整页背景重建。
    _viewportSize = MediaQuery.sizeOf(context);
    _dpr = MediaQuery.devicePixelRatioOf(context);
    final layoutSize = _layoutSize;
    if (layoutSize != null && !layoutSize.isEmpty) {
      _syncSubscription(layoutSize);
    }
  }

  @override
  void didUpdateWidget(AppBackgroundLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.background.imagePath != widget.background.imagePath ||
        oldWidget.background.blurSigma != widget.background.blurSigma) {
      final layoutSize = _layoutSize;
      if (layoutSize != null && !layoutSize.isEmpty) {
        _syncSubscription(layoutSize);
      } else {
        _clearSubscription();
      }
    }
  }

  void _clearSubscription() {
    final prevKey = _key;
    final prevEntry = _entry;
    _key = null;
    _entry = null;
    if (prevKey != null) {
      _BlurredBackdropCache.instance.unsubscribe(
        prevKey,
        _handleSharedImageReady,
        prevEntry,
      );
    }
  }

  void _syncSubscription(Size targetLogicalSize) {
    final path = widget.background.imagePath;
    final nextKey = (path == null || path.isEmpty)
        ? null
        : _BlurredBackdropKey.from(
            imagePath: path,
            blurSigma: widget.background.blurSigma,
            targetLogicalSize: targetLogicalSize,
            viewportSize: _viewportSize,
            dpr: _dpr,
          );
    if (nextKey == _key) return;

    final prevKey = _key;
    final prevEntry = _entry;
    _key = nextKey;

    // 先订阅新 key 再注销旧 key，避免单实例切换参数时总订阅数短暂归零误清 LRU 缓存。
    _BlurredBackdropEntry? nextEntry;
    if (nextKey != null) {
      nextEntry = _BlurredBackdropCache.instance.subscribe(
        nextKey,
        _handleSharedImageReady,
      );
    }
    _entry = nextEntry;
    if (prevKey != null) {
      _BlurredBackdropCache.instance.unsubscribe(
        prevKey,
        _handleSharedImageReady,
        prevEntry,
      );
    }
  }

  void _handleSharedImageReady() {
    if (!mounted) return;
    final key = _key;
    if (key == null) return;
    final ready = _BlurredBackdropCache.instance.retainEntry(key);
    if (ready == null) return;
    if (identical(ready, _entry)) {
      ready.release();
      return;
    }
    final old = _entry;
    setState(() {
      _entry = ready;
    });
    old?.release();
  }

  @override
  void dispose() {
    _clearSubscription();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    assert(() {
      AppBackgroundLayer.debugBuildCount++;
      return true;
    }());

    final brightness = FluxTheme.of(context).brightness;
    final scrim = widget.background.scrimFor(brightness);
    final surfaceColor = brightness == Brightness.light
        ? NeutralRamp.light.surface
        : NeutralRamp.dark.surface;
    final imagePath = widget.background.imagePath;

    return LayoutBuilder(
      builder: (context, constraints) {
        final actualSize = constraints.biggest.isFinite
            ? constraints.biggest
            : _viewportSize;
        _layoutSize = actualSize;
        _syncSubscription(actualSize);

        Widget? image;
        if (imagePath != null && imagePath.isNotEmpty) {
          final sharedImage = _entry?.image;
          if (widget.background.blurSigma > 0 && sharedImage != null) {
            image = RawImage(
              image: sharedImage,
              fit: BoxFit.fill,
              filterQuality: FilterQuality.medium,
            );
          } else {
            // 解码尺寸限制在屏幕长边 × dpr（上限 4096），避免原图全尺寸
            // 解码造成的内存尖峰；文件本体保留原图，不做转码。
            final viewportLongEdge = math.max(
              _viewportSize.width,
              _viewportSize.height,
            );
            final fallbackLongEdge = math.max(
              actualSize.width,
              actualSize.height,
            );
            final longEdge = viewportLongEdge > 0
                ? viewportLongEdge
                : fallbackLongEdge;
            final cacheWidth = (longEdge * _dpr).clamp(0, 4096).round();

            image = Image.file(
              File(imagePath),
              fit: BoxFit.cover,
              cacheWidth: cacheWidth > 0 ? cacheWidth : null,
              // 主题重建（如切亮度）时保留上一帧，避免背景闪烁
              gaplessPlayback: true,
              // 文件被外部删除等异常：退化为不透明中性底，不留透明窟窿
              errorBuilder: (context, error, stackTrace) =>
                  ColoredBox(color: surfaceColor),
            );

            if (widget.background.blurSigma > 0) {
              image = ImageFiltered(
                imageFilter: ui.ImageFilter.blur(
                  sigmaX: widget.background.blurSigma,
                  sigmaY: widget.background.blurSigma,
                ),
                child: image,
              );
            }
          }
        }

        return Stack(
          fit: StackFit.expand,
          children: [
            // 解码前、透明 PNG 和模糊边缘也必须不透明。
            ColoredBox(color: surfaceColor),
            ?image,
            ColoredBox(
              color:
                  (brightness == Brightness.light
                          ? const Color(0xFFFFFFFF)
                          : const Color(0xFF000000))
                      .withValues(alpha: scrim),
            ),
          ],
        );
      },
    );
  }
}

/// 预模糊共享图的缓存键。
///
/// 按图片路径、量化模糊半径、组件实际绘制物理尺寸、下采样目标尺寸与原图解码宽度索引：
/// 同尺寸整页根背景、路由背景与所有 [PageBackdrop] 命中同一条目共享复用；
/// 局部不同宽高比预览卡片独立取景烘焙，避免二次裁切跳变。
@immutable
class _BlurredBackdropKey {
  const _BlurredBackdropKey({
    required this.imagePath,
    required this.blurSigmaHundredths,
    required this.physicalWidth,
    required this.physicalHeight,
    required this.targetWidth,
    required this.targetHeight,
    required this.effectiveSigmaHundredths,
    required this.cacheWidth,
  });

  final String imagePath;
  final int blurSigmaHundredths;
  final int physicalWidth;
  final int physicalHeight;
  final int targetWidth;
  final int targetHeight;
  final int effectiveSigmaHundredths;
  final int cacheWidth;

  double get effectiveSigma => effectiveSigmaHundredths / 100.0;

  /// 模糊在预烘焙纹理上至少保留的像素数；过大浪费显存，过小出现色带。
  static const double _blurFrost = 4.0;
  static const int _maxDivisor = 4;
  static const double _maxBakedSide = 2048.0;
  static const double _linearSoftness = 0.5;

  static _BlurredBackdropKey? from({
    required String imagePath,
    required double blurSigma,
    required Size targetLogicalSize,
    required Size viewportSize,
    required double dpr,
  }) {
    if (blurSigma <= 0 || targetLogicalSize.isEmpty || dpr <= 0) return null;
    final physicalW = (targetLogicalSize.width * dpr).round().clamp(1, 16384);
    final physicalH = (targetLogicalSize.height * dpr).round().clamp(1, 16384);

    final viewportLongEdge = math.max(viewportSize.width, viewportSize.height);
    final fallbackLongEdge = math.max(
      targetLogicalSize.width,
      targetLogicalSize.height,
    );
    final effectiveLongEdge = viewportLongEdge > 0
        ? viewportLongEdge
        : fallbackLongEdge;
    final cacheWidth = (effectiveLongEdge * dpr).clamp(1, 4096).round();

    final blurDivisor = (blurSigma * dpr / _blurFrost).floor().clamp(
      1,
      _maxDivisor,
    );
    final sideDivisor = (math.max(physicalW, physicalH) / _maxBakedSide)
        .ceil()
        .clamp(1, 8);
    final divisor = math.max(blurDivisor, sideDivisor);
    final scale = dpr / divisor;

    final targetWidth = math.max(1, (physicalW / divisor).round());
    final targetHeight = math.max(1, (physicalH / divisor).round());
    final frost = blurSigma * scale;
    final softness = divisor > 1 ? _linearSoftness : 0.0;
    final effectiveSigma = frost > softness
        ? math.sqrt(frost * frost - softness * softness)
        : 0.0;

    return _BlurredBackdropKey(
      imagePath: imagePath,
      blurSigmaHundredths: (blurSigma * 100).round(),
      physicalWidth: physicalW,
      physicalHeight: physicalH,
      targetWidth: targetWidth,
      targetHeight: targetHeight,
      effectiveSigmaHundredths: (effectiveSigma * 100).round(),
      cacheWidth: cacheWidth,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _BlurredBackdropKey &&
          other.imagePath == imagePath &&
          other.blurSigmaHundredths == blurSigmaHundredths &&
          other.physicalWidth == physicalWidth &&
          other.physicalHeight == physicalHeight &&
          other.targetWidth == targetWidth &&
          other.targetHeight == targetHeight &&
          other.effectiveSigmaHundredths == effectiveSigmaHundredths &&
          other.cacheWidth == cacheWidth;

  @override
  int get hashCode => Object.hash(
    imagePath,
    blurSigmaHundredths,
    physicalWidth,
    physicalHeight,
    targetWidth,
    targetHeight,
    effectiveSigmaHundredths,
    cacheWidth,
  );
}

/// 引用计数托管的预模糊 `ui.Image` 条目。
///
/// 正在被 [RawImage] 绘制时绝不提前释放；一旦从缓存淘汰且引用计数归零，
/// 立即同步调用 `image.dispose()` 释放 GPU 纹理。
class _BlurredBackdropEntry {
  _BlurredBackdropEntry(this.key, this.image);

  final _BlurredBackdropKey key;
  final ui.Image image;

  int _refCount = 0;
  bool _evicted = false;
  bool _disposed = false;

  bool get isInUse => _refCount > 0;

  void retain() {
    assert(!_disposed, 'Cannot retain a disposed blurred backdrop image.');
    _refCount++;
  }

  void release() {
    assert(_refCount > 0);
    _refCount--;
    if (_refCount == 0 && _evicted) {
      _disposeNow();
    }
  }

  void markEvicted() {
    _evicted = true;
    if (_refCount == 0) {
      _disposeNow();
    }
  }

  void _disposeNow() {
    if (_disposed) return;
    _disposed = true;
    image.dispose();
  }
}

class _PendingBake {
  _PendingBake(this.key);

  final _BlurredBackdropKey key;
  bool canceled = false;
  VoidCallback? _cancelStream;

  void cancel() {
    canceled = true;
    final cancelStream = _cancelStream;
    _cancelStream = null;
    cancelStream?.call();
  }
}

/// 全局有界预模糊背景图缓存（最多保留 [maxEntries] 张）。
class _BlurredBackdropCache {
  _BlurredBackdropCache._();

  static final _BlurredBackdropCache instance = _BlurredBackdropCache._();

  /// 缓存上限：足以同时容纳全屏背景与设置页局部预览卡（或横竖屏切换），
  /// 同时严格约束 GPU 显存占用。
  static const int maxEntries = 2;

  final Map<_BlurredBackdropKey, _BlurredBackdropEntry> _entries = {};
  final Map<_BlurredBackdropKey, Set<VoidCallback>> _subscribers = {};
  final Map<_BlurredBackdropKey, Timer> _debounceTimers = {};
  final Map<_BlurredBackdropKey, _PendingBake> _pendingBakes = {};
  final Set<_BlurredBackdropKey> _failedKeys = {};
  final Map<String, bool> _singleFrameByPath = {};

  int get entryCount => _entries.length;

  List<ui.Image> get cachedImages => [
    for (final entry in _entries.values) entry.image,
  ];

  bool get hasPendingBakes => _pendingBakes.isNotEmpty;

  /// 订阅指定 [key] 的预模糊图；缓存命中时同步返回并增加引用计数，
  /// 未命中时按防抖节奏异步调度单次烘焙并返回 null。
  _BlurredBackdropEntry? subscribe(
    _BlurredBackdropKey key,
    VoidCallback onReady,
  ) {
    _subscribers.putIfAbsent(key, () => <VoidCallback>{}).add(onReady);

    final cached = _entries.remove(key);
    if (cached != null) {
      // 命中后移至末尾维护 LRU 顺序。
      _entries[key] = cached;
      cached.retain();
      return cached;
    }

    // 已知为多帧动图或加载失败的资源，保持实时 ImageFiltered 路径不再调度烘焙。
    if (_singleFrameByPath[key.imagePath] == false ||
        _failedKeys.contains(key) ||
        _debounceTimers.containsKey(key) ||
        _pendingBakes.containsKey(key)) {
      return null;
    }

    _debounceTimers[key] = Timer(AppBackgroundLayer.debugBakeDebounce, () {
      _debounceTimers.remove(key);
      _startBake(key);
    });
    return null;
  }

  /// 在异步烘焙完成后获取已缓存条目并增加引用计数。
  _BlurredBackdropEntry? retainEntry(_BlurredBackdropKey key) {
    final cached = _entries.remove(key);
    if (cached == null) return null;
    _entries[key] = cached;
    cached.retain();
    return cached;
  }

  /// 取消订阅并释放持有的条目引用；在换图或退出自定义背景时及时淘汰并释放旧纹理。
  void unsubscribe(
    _BlurredBackdropKey key,
    VoidCallback onReady,
    _BlurredBackdropEntry? heldEntry,
  ) {
    heldEntry?.release();

    final listeners = _subscribers[key];
    if (listeners != null) {
      listeners.remove(onReady);
      if (listeners.isEmpty) {
        _subscribers.remove(key);
        _debounceTimers.remove(key)?.cancel();
        _pendingBakes.remove(key)?.cancel();
        _failedKeys.remove(key);
      }
    }

    if (_subscribers.isEmpty) {
      // 所有模糊背景实例均已卸载或关闭模糊：立即取消在途任务并释放全部缓存纹理。
      _clearAll();
      return;
    }

    // 若已无任何活跃实例使用旧图片路径（用户更换背景图），立即淘汰并释放该旧图的全部缓存。
    final pathStillActive = _subscribers.keys.any(
      (activeKey) => activeKey.imagePath == key.imagePath,
    );
    if (!pathStillActive) {
      _evictByImagePath(key.imagePath);
    }
  }

  void _startBake(_BlurredBackdropKey key) {
    if (!_subscribers.containsKey(key) ||
        _entries.containsKey(key) ||
        _pendingBakes.containsKey(key)) {
      return;
    }
    final pending = _PendingBake(key);
    _pendingBakes[key] = pending;
    unawaited(_runBake(pending));
  }

  Future<void> _runBake(_PendingBake pending) async {
    final key = pending.key;
    try {
      // 仅对确认单帧的静态图启用离线预模糊烘焙；多帧动图（GIF/APNG/WebP）
      // 保持实时 ImageFiltered 路径，避免切换静态 RawImage 导致动画停播。
      var isSingleFrame = _singleFrameByPath[key.imagePath];
      if (isSingleFrame == null) {
        final probe = await _probeIsSingleFrameImage(key.imagePath);
        if (pending.canceled) return;
        if (probe == null) {
          _failedKeys.add(key);
          return;
        }
        isSingleFrame = probe;
        _singleFrameByPath[key.imagePath] = isSingleFrame;
      }
      if (!isSingleFrame) {
        return;
      }

      final provider = ResizeImage.resizeIfNeeded(
        key.cacheWidth,
        null,
        FileImage(File(key.imagePath)),
      );
      final info = await _loadImageInfo(provider, pending);
      if (info == null) {
        if (!pending.canceled) {
          _failedKeys.add(key);
        }
        return;
      }

      final ui.Image baked;
      try {
        if (pending.canceled) return;
        baked = await _bakeBlurredImage(
          sourceImage: info.image,
          targetWidth: key.targetWidth,
          targetHeight: key.targetHeight,
          effectiveSigma: key.effectiveSigma,
        );
      } finally {
        info.dispose();
      }

      if (pending.canceled ||
          !_subscribers.containsKey(key) ||
          _entries.containsKey(key)) {
        baked.dispose();
        return;
      }

      final entry = _BlurredBackdropEntry(key, baked);
      _entries[key] = entry;
      _evictOverflow();

      final listeners = List<VoidCallback>.of(_subscribers[key] ?? const {});
      for (final listener in listeners) {
        listener();
      }
    } on Exception {
      if (!pending.canceled) {
        _failedKeys.add(key);
      }
    } finally {
      if (identical(_pendingBakes[key], pending)) {
        _pendingBakes.remove(key);
      }
    }
  }

  Future<bool?> _probeIsSingleFrameImage(String imagePath) async {
    ui.ImmutableBuffer? buffer;
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    try {
      final bytes = await File(imagePath).readAsBytes();
      buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      codec = await descriptor.instantiateCodec();
      return codec.frameCount <= 1;
    } on Exception {
      return null;
    } finally {
      codec?.dispose();
      descriptor?.dispose();
      buffer?.dispose();
    }
  }

  Future<ImageInfo?> _loadImageInfo(
    ImageProvider provider,
    _PendingBake pending,
  ) {
    final completer = Completer<ImageInfo?>();
    final stream = provider.resolve(ImageConfiguration.empty);
    var removed = false;
    late final ImageStreamListener listener;

    void detach() {
      if (removed) return;
      removed = true;
      stream.removeListener(listener);
    }

    listener = ImageStreamListener(
      (ImageInfo info, bool synchronousCall) {
        detach();
        pending._cancelStream = null;
        if (pending.canceled || completer.isCompleted) {
          info.dispose();
          if (!completer.isCompleted) completer.complete(null);
          return;
        }
        completer.complete(info);
      },
      onError: (Object error, StackTrace? stackTrace) {
        detach();
        pending._cancelStream = null;
        if (!completer.isCompleted) {
          completer.complete(null);
        }
      },
    );

    pending._cancelStream = () {
      detach();
      if (!completer.isCompleted) {
        completer.complete(null);
      }
    };
    stream.addListener(listener);
    return completer.future;
  }

  Future<ui.Image> _bakeBlurredImage({
    required ui.Image sourceImage,
    required int targetWidth,
    required int targetHeight,
    required double effectiveSigma,
  }) async {
    assert(() {
      AppBackgroundLayer.debugBakeCount++;
      return true;
    }());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final targetSize = Size(targetWidth.toDouble(), targetHeight.toDouble());
    final targetRect = Offset.zero & targetSize;
    final srcSize = Size(
      sourceImage.width.toDouble(),
      sourceImage.height.toDouble(),
    );
    final fitted = applyBoxFit(BoxFit.cover, srcSize, targetSize);
    final inputSubrect = Alignment.center.inscribe(
      fitted.source,
      Offset.zero & srcSize,
    );
    final outputSubrect = Alignment.center.inscribe(
      fitted.destination,
      targetRect,
    );

    if (effectiveSigma > 0) {
      canvas.saveLayer(
        targetRect,
        Paint()
          ..imageFilter = ui.ImageFilter.blur(
            sigmaX: effectiveSigma,
            sigmaY: effectiveSigma,
          ),
      );
    }
    canvas.drawImageRect(
      sourceImage,
      inputSubrect,
      outputSubrect,
      Paint()..filterQuality = FilterQuality.medium,
    );
    if (effectiveSigma > 0) {
      canvas.restore();
    }

    final picture = recorder.endRecording();
    try {
      return await picture.toImage(targetWidth, targetHeight);
    } finally {
      picture.dispose();
    }
  }

  void _evictOverflow() {
    while (_entries.length > maxEntries) {
      _BlurredBackdropKey? victim;
      for (final entry in _entries.entries) {
        if (!entry.value.isInUse && !_subscribers.containsKey(entry.key)) {
          victim = entry.key;
          break;
        }
      }
      victim ??= _entries.keys.first;
      _entries.remove(victim)?.markEvicted();
    }
  }

  void _evictByImagePath(String imagePath) {
    final keysToRemove = [
      for (final key in _entries.keys)
        if (key.imagePath == imagePath) key,
    ];
    for (final key in keysToRemove) {
      _entries.remove(key)?.markEvicted();
    }
    _failedKeys.removeWhere((key) => key.imagePath == imagePath);
    _singleFrameByPath.remove(imagePath);
  }

  void _clearAll() {
    for (final timer in _debounceTimers.values) {
      timer.cancel();
    }
    _debounceTimers.clear();
    for (final pending in _pendingBakes.values) {
      pending.cancel();
    }
    _pendingBakes.clear();
    _failedKeys.clear();
    _singleFrameByPath.clear();
    for (final entry in _entries.values) {
      entry.markEvicted();
    }
    _entries.clear();
  }

  void reset() {
    _subscribers.clear();
    _clearAll();
  }
}
