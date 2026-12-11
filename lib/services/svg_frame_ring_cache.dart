// ignore_for_file: implementation_imports

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:full_svg_flutter/src/animation/smil/smil_animation.dart';

import '../utils/svg_animation_timeline.dart';

/// 短循环小尺寸动画 SVG 的帧环规格（纯数据推导，无硬编码白名单）。
@immutable
class SvgFrameRingSpec {
  const SvgFrameRingSpec({
    required this.period,
    required this.frameCount,
    required this.pixelWidth,
    required this.pixelHeight,
    this.sampleFps = targetFps,
  });

  /// 完整公共循环周期。
  final Duration period;

  /// 量化采样帧数。
  final int frameCount;

  /// 每帧位图物理宽度（像素）。
  final int pixelWidth;

  /// 每帧位图物理高度（像素）。
  final int pixelHeight;

  /// 按动画内容需求与 8 MiB 显存预算自动选定的采样帧率（15 / 20 / 30 FPS，均为 60Hz 整数分频）。
  final int sampleFps;

  int get bytesPerFrame => pixelWidth * pixelHeight * 4;
  int get estimatedTotalBytes => bytesPerFrame * frameCount;

  /// 单个槽位对应的时间点。
  Duration timeForSlot(int slot) {
    final normalized = slot % frameCount;
    return Duration(
      microseconds: (period.inMicroseconds * normalized) ~/ frameCount,
    );
  }

  /// 将播放经过时间映射到帧环槽位 `[0, frameCount)`。
  int slotForElapsed(Duration elapsed) {
    final periodMicros = period.inMicroseconds;
    if (periodMicros <= 0 || frameCount <= 1) return 0;
    final pos = elapsed.inMicroseconds % periodMicros;
    return ((pos * frameCount) ~/ periodMicros).clamp(0, frameCount - 1);
  }

  /// 默认采样帧率：60Hz 整数分频底线，兼顾短循环签名/徽章流畅度与总显存预算。
  static const int targetFps = 15;

  /// 允许缓存的最长公共循环周期。
  static const Duration maxPeriod = Duration(milliseconds: 4500);

  /// 帧环单帧像素限制（覆盖手机扁横幅小尾巴、徽章等短循环签名）。
  static const int maxPixelWidth = 800;
  static const int maxPixelHeight = 240;
  static const int maxPixelsPerFrame = 160000;
  static const int maxBytesPerRing = 8 << 20;

  /// 从动画列表与目标物理渲染尺寸自动推导是否适用共享帧环缓存。
  static SvgFrameRingSpec? tryCreate({
    required List<SmilAnimation> animations,
    required int pixelWidth,
    required int pixelHeight,
  }) {
    if (animations.isEmpty) return null;
    if (pixelWidth <= 0 || pixelHeight <= 0) return null;
    if (pixelWidth > maxPixelWidth || pixelHeight > maxPixelHeight) return null;
    if (pixelWidth * pixelHeight > maxPixelsPerFrame) return null;

    // 所有有效动画都必须是无事件条件的循环动画，且延迟足够短。
    final cycleMillis = <int>[];
    for (final anim in animations) {
      if (anim.isPaused || anim.dur <= Duration.zero) continue;
      if (anim.repeatCount.isFinite) return null;
      if (anim.beginConditions.isNotEmpty || anim.endConditions.isNotEmpty) {
        return null;
      }
      if (anim.begin < Duration.zero ||
          anim.begin > const Duration(milliseconds: 500)) {
        return null;
      }
      final alternating =
          anim.playbackDirection == SmilPlaybackDirection.alternate ||
          anim.playbackDirection == SmilPlaybackDirection.alternateReverse;
      final singleCycleMs =
          (anim.dur.inMicroseconds * (alternating ? 2 : 1) / 1000).round();
      if (singleCycleMs < 80 || singleCycleMs > maxPeriod.inMilliseconds) {
        return null;
      }
      // 量化到 50ms 粒度，避免浮点误差放大最小公倍数。
      final quantized = ((singleCycleMs + 25) ~/ 50) * 50;
      cycleMillis.add(math.max(50, quantized));
    }

    if (cycleMillis.isEmpty) return null;

    var commonMs = cycleMillis.first;
    for (final ms in cycleMillis.skip(1)) {
      commonMs = _lcm(commonMs, ms);
      if (commonMs > maxPeriod.inMilliseconds) {
        return null;
      }
    }

    final period = Duration(milliseconds: commonMs);
    final bytesPerFrame = pixelWidth * pixelHeight * 4;
    final demand = SvgAnimationTimeline.classifyAnimations(animations);
    // 按内容需求从高到低尝试 60Hz 整数分频采样率（30 -> 20 -> 15 FPS），
    // 确保显存预算内流畅贴屏、绝不因提帧把小徽章踢出帧环。
    final candidateFps = <int>[
      if (demand.ringFps >= 30) 30,
      if (demand.ringFps >= 20) 20,
      targetFps,
    ];
    for (final fps in candidateFps) {
      final frameCount = ((commonMs / 1000.0) * fps).round().clamp(6, 90);
      if (bytesPerFrame * frameCount <= maxBytesPerRing) {
        return SvgFrameRingSpec(
          period: period,
          frameCount: frameCount,
          pixelWidth: pixelWidth,
          pixelHeight: pixelHeight,
          sampleFps: fps,
        );
      }
    }
    return null;
  }

  static int _gcd(int a, int b) {
    var x = a.abs();
    var y = b.abs();
    while (y != 0) {
      final t = x % y;
      x = y;
      y = t;
    }
    return x == 0 ? 1 : x;
  }

  static int _lcm(int a, int b) => (a ~/ _gcd(a, b)) * b;
}

/// 同内容同尺寸桶多实例共享的渐进式帧环条目。
class SvgFrameRingEntry extends ChangeNotifier {
  SvgFrameRingEntry({required this.key, required this.spec})
    : _frames = List<ui.Image?>.filled(spec.frameCount, null),
      _inFlight = List<bool>.filled(spec.frameCount, false);

  final String key;
  final SvgFrameRingSpec spec;
  final List<ui.Image?> _frames;
  final List<bool> _inFlight;
  int _bakedCount = 0;
  int _allocatedBytes = 0;
  int _notifyDepth = 0;
  bool _disposed = false;
  bool _superDisposed = false;

  bool get isDisposed => _disposed;
  bool get isComplete => !_disposed && _bakedCount >= spec.frameCount;
  int get bakedCount => _bakedCount;
  int get allocatedBytes => _allocatedBytes;

  /// 读取槽位帧（返回独立 clone，调用方负责 dispose）。
  ui.Image? cloneFrame(int slot) {
    if (_disposed) return null;
    final img = _frames[slot % spec.frameCount];
    return img?.clone();
  }

  /// 就近查找已烤好的回退帧（避免渐进烤制首轮出现空白闪烁）。
  ui.Image? cloneNearestFrame(int slot) {
    if (_disposed || _bakedCount == 0) return null;
    final count = spec.frameCount;
    final base = slot % count;
    final exact = _frames[base];
    if (exact != null) return exact.clone();
    for (var d = 1; d < count; d++) {
      final prev = _frames[(base - d + count) % count];
      if (prev != null) return prev.clone();
    }
    return null;
  }

  /// 申请烤制指定槽位（防止同屏多实例重复录制同一槽位）。
  bool tryClaimBake(int slot) {
    if (_disposed) return false;
    final idx = slot % spec.frameCount;
    if (_frames[idx] != null || _inFlight[idx]) return false;
    _inFlight[idx] = true;
    return true;
  }

  /// 从 [startSlot] 起按环形顺序查找并认领下一个尚未烤制且未在途的槽位；
  /// 若整环已完成、已释放或所有缺失槽位均在途，返回 `-1`。
  int tryClaimNextMissingBake(int startSlot) {
    if (_disposed || isComplete) return -1;
    final count = spec.frameCount;
    if (count <= 0) return -1;
    final base = startSlot < 0 ? 0 : startSlot % count;
    for (var offset = 0; offset < count; offset++) {
      final idx = (base + offset) % count;
      if (_frames[idx] == null && !_inFlight[idx]) {
        _inFlight[idx] = true;
        return idx;
      }
    }
    return -1;
  }

  void releaseBakeClaim(int slot) {
    if (_disposed) return;
    _inFlight[slot % spec.frameCount] = false;
  }

  /// 写入烤制完成的帧（接管 [image] 所有权）。
  void commitFrame(int slot, ui.Image image) {
    final idx = slot % spec.frameCount;
    if (_disposed) {
      image.dispose();
      return;
    }
    _inFlight[idx] = false;
    final old = _frames[idx];
    _frames[idx] = image;
    if (old != null) {
      if (!identical(old, image)) {
        old.dispose();
      }
      SvgFrameRingCache._touchEntry(this);
    } else {
      _bakedCount++;
      final delta = spec.bytesPerFrame;
      _allocatedBytes += delta;
      SvgFrameRingCache._onEntryBytesAdded(
        delta,
        protectKey: key,
        entry: this,
      );
    }
    if (_disposed) return;
    _notifyDepth++;
    try {
      notifyListeners();
    } finally {
      _notifyDepth--;
      if (_disposed && _notifyDepth == 0 && !_superDisposed) {
        _superDisposed = true;
        super.dispose();
      }
    }
  }

  @override
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    SvgFrameRingCache._detachEntry(this);
    for (var i = 0; i < _frames.length; i++) {
      _frames[i]?.dispose();
      _frames[i] = null;
    }
    _inFlight.fillRange(0, _inFlight.length, false);
    _bakedCount = 0;
    _allocatedBytes = 0;
    if (_notifyDepth == 0 && !_superDisposed) {
      _superDisposed = true;
      super.dispose();
    }
  }
}

/// 全局短循环小尺寸动画 SVG 共享帧环缓存（总显存预算 24MB，LRU 淘汰 + 内存压力清理）。
abstract final class SvgFrameRingCache {
  static const int _maxEntries = 16;
  static const int _maxTotalBytes = 24 << 20;

  static final Map<String, SvgFrameRingEntry> _entries =
      <String, SvgFrameRingEntry>{};
  static int _totalBytes = 0;
  static bool _observingMemory = false;
  static final _memoryObserver = _FrameRingMemoryObserver();

  static String keyFor(int contentHash, int pixelWidth, int pixelHeight) =>
      '$contentHash|${pixelWidth}x$pixelHeight';

  static SvgFrameRingEntry? peek(String key) {
    final entry = _entries.remove(key);
    if (entry != null) _entries[key] = entry;
    return entry;
  }

  /// 查找指定内容与物理尺寸桶的完整帧环（已全部烤制完毕且未释放，可零 DOM 解析直接绑定播放）。
  static SvgFrameRingEntry? peekComplete(String key) {
    final entry = peek(key);
    if (entry == null || entry.isDisposed || !entry.isComplete) return null;
    return entry;
  }

  /// 按内容哈希查找任意尺寸桶中最近使用的已烤制首帧（用于列表滑回 initState 尚无布局尺寸时同步直出）。
  static ui.Image? peekFirstFrameForContent(int contentHash) {
    final prefix = '$contentHash|';
    SvgFrameRingEntry? matched;
    for (final entry in _entries.values) {
      if (!entry.isDisposed && entry.key.startsWith(prefix)) {
        matched = entry;
      }
    }
    return matched?.cloneNearestFrame(0);
  }

  static SvgFrameRingEntry obtain(String key, SvgFrameRingSpec spec) {
    _ensureMemoryObserver();
    final existing = _entries.remove(key);
    if (existing != null) {
      _entries[key] = existing;
      return existing;
    }
    final created = SvgFrameRingEntry(key: key, spec: spec);
    _entries[key] = created;
    _evictIfNeeded(protectKey: key);
    return created;
  }

  static void _touchEntry(SvgFrameRingEntry entry) {
    if (!identical(_entries[entry.key], entry)) return;
    final current = _entries.remove(entry.key);
    if (current != null) _entries[entry.key] = current;
  }

  static void _detachEntry(SvgFrameRingEntry entry) {
    if (!identical(_entries[entry.key], entry)) return;
    _entries.remove(entry.key);
    _totalBytes -= entry.allocatedBytes;
    if (_totalBytes < 0) _totalBytes = 0;
  }

  static void _onEntryBytesAdded(
    int delta, {
    String? protectKey,
    SvgFrameRingEntry? entry,
  }) {
    if (entry != null &&
        (protectKey == null || !identical(_entries[protectKey], entry))) {
      return;
    }
    _totalBytes += delta;
    if (protectKey != null) {
      final current = _entries.remove(protectKey);
      if (current != null) _entries[protectKey] = current;
    }
    _evictIfNeeded(protectKey: protectKey);
  }

  static void _evictIfNeeded({String? protectKey}) {
    while (_entries.length > 1 &&
        (_entries.length > _maxEntries || _totalBytes > _maxTotalBytes)) {
      final victimKey = _entries.keys.firstWhere(
        (k) => k != protectKey,
        orElse: () => _entries.keys.first,
      );
      if (victimKey == protectKey) break;
      final victim = _entries.remove(victimKey)!;
      _totalBytes -= victim.allocatedBytes;
      if (_totalBytes < 0) _totalBytes = 0;
      victim.dispose();
    }
  }

  static void _ensureMemoryObserver() {
    if (_observingMemory) return;
    _observingMemory = true;
    WidgetsBinding.instance.addObserver(_memoryObserver);
  }

  static void clear() {
    final entries = _entries.values.toList(growable: false);
    _entries.clear();
    _totalBytes = 0;
    for (final entry in entries) {
      entry.dispose();
    }
  }

  @visibleForTesting
  static int get debugEntryCount => _entries.length;

  @visibleForTesting
  static int get debugTotalBytes => _totalBytes;

  @visibleForTesting
  static bool get debugHasCompleteEntry =>
      _entries.values.any((e) => !e.isDisposed && e.isComplete);

  @visibleForTesting
  static List<SvgFrameRingEntry> get debugEntries =>
      _entries.values.toList(growable: false);
}

class _FrameRingMemoryObserver extends WidgetsBindingObserver {
  @override
  void didHaveMemoryPressure() => SvgFrameRingCache.clear();
}
