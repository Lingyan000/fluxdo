// 离屏首帧管线与自持播放器通过 AnimatedSvgDocumentCache 使用 full_svg_flutter 内部实现:
// 通过 tool/package_patches/full_svg_flutter.patch 开放通用渲染扩展钩子，
// 由本仓 FluxdoSvgRenderExtension 接管渲染热点（持久化 Path 缓存、静态 CSS 预求值、
// 任意深度递归静态子树缓存、transform-origin 2D 变换缓存、CSS Filter 函数与静止帧跳过）。
// ignore_for_file: implementation_imports

import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:full_svg_flutter/full_svg_flutter.dart';
import 'package:full_svg_flutter/src/animation/animated_svg_painter.dart';
import 'package:full_svg_flutter/src/animation/smil/smil_animation.dart';
import 'package:full_svg_flutter/src/animation/svg_dom.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../l10n/s.dart';
import '../../providers/preferences_provider.dart';
import '../../services/animated_svg_document_cache.dart';
import '../../services/dynamic_content_suspension_service.dart';
import '../../services/signature_frame_scheduler.dart';
import '../../services/svg_frame_ring_cache.dart';
import '../../services/svg_render_hooks.dart';
import '../../utils/scroll_busy_signal.dart';
import '../../utils/svg_animation_parser.dart';
import '../../utils/svg_animation_timeline.dart';
import '../../utils/svg_text_layout.dart';
import '../../utils/svg_utils.dart';
import '../common/app_bottom_sheet.dart';
import 'signature_animation_scope.dart';

/// 单个 [AnimatedSvgView] 的外部播放控制句柄（不遮挡画面的菜单/测试控制用）。
class AnimatedSvgPlaybackController extends ChangeNotifier {
  _AnimatedSvgViewState? _state;
  bool _disposed = false;

  bool get isAttached => _state != null;
  bool get hasAnimations => _state?._hasAnimations ?? false;
  bool get isPlaying => _state?._isPlaying ?? false;
  bool get isUserPaused => _state?._userPlayOverride == false;

  @visibleForTesting
  bool get debugHasPlayerDoc => _state?._playerMounted ?? false;

  void play() => _state?._setUserPlayOverride(true);
  void pause() => _state?._setUserPlayOverride(false);
  void toggle() => _state?._toggleUserPlayback();

  void _attach(_AnimatedSvgViewState state) {
    _state = state;
    if (!_disposed) notifyListeners();
  }

  void _detach(_AnimatedSvgViewState state) {
    if (identical(_state, state)) {
      _state = null;
      // 父组件常先于子组件执行 dispose()，已释放后绝不能再调 notifyListeners()。
      if (!_disposed && hasListeners) notifyListeners();
    }
  }

  void _notifyStateChanged() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _state = null;
    super.dispose();
  }
}

/// 活跃动画 SVG 的按 URL 控制注册表，供图片长按/右键菜单提供不遮挡的
/// 「暂停动画 / 播放动画」控制项。
abstract final class AnimatedSvgPlaybackRegistry {
  static final Map<String, Set<_AnimatedSvgViewState>> _byUrl = {};

  static void _register(String url, _AnimatedSvgViewState state) {
    (_byUrl[url] ??= <_AnimatedSvgViewState>{}).add(state);
  }

  static void _unregister(String url, _AnimatedSvgViewState state) {
    final set = _byUrl[url];
    if (set == null) return;
    set.remove(state);
    if (set.isEmpty) _byUrl.remove(url);
  }

  /// 查询给定图片 URL 是否存在当前活跃且含动画的 SVG 视图。
  static ({bool isPlaying, VoidCallback toggle})? lookup(
    String url, {
    String? fallbackUrl,
  }) {
    final states = < _AnimatedSvgViewState >[
      ...?_byUrl[url],
      if (fallbackUrl != null && fallbackUrl != url) ...?_byUrl[fallbackUrl],
    ].where((s) => s.mounted && s._hasAnimations).toList(growable: false);
    if (states.isEmpty) return null;

    final anyPlaying = states.any((s) => s._isPlaying || s._pendingPlay);
    return (
      isPlaying: anyPlaying,
      toggle: () {
        final targetPlay = !anyPlaying;
        for (final s in states) {
          if (s.mounted) {
            s._setUserPlayOverride(targetPlay);
          }
        }
      },
    );
  }
}

/// 动画 SVG 视图（CSS @keyframes / SMIL / filter 等 jovial_svg 不支持的特性）。
///
/// 交互与性能契约：
/// - **无常驻悬浮按钮遮挡画面**：遵循阅读设置「自动播放动画 SVG」，在视口内原位
///   自动播放；通过长按/右键上下文菜单或阅读设置控制暂停/播放；
/// - **同屏多图流畅并发**：取消全局单播放抢占，配合 [SignatureFrameScheduler]
///   的滚动冻结让路、停手快速恢复、阅读焦点优先与帧预算错峰轮转调度；
/// - **短循环小尺寸共享帧环**：符合短周期小尺寸条件的签名/徽章自动渐进烤制并
///   多实例共享帧环位图（烤完释放 DOM），每帧切换开销降至接近零；
/// - **底层内核优化**：后台解析即预热静态 CSS 与任意深度静态子树缓存标记，
///   绘制复用持久化 `ui.Path` 与 `transform-origin` 2D 变换矩阵，静止帧自动跳过；
/// - **安全契约**：进入活体渲染的源码一律先 [SvgUtils.stripActiveContent]。
class AnimatedSvgView extends StatefulWidget {
  final String svgSource;
  final BoxFit fit;

  /// 画面在可用空间内的对齐(帖子流左对齐,查看器居中)。
  final Alignment alignment;

  /// 强制高优自动播放（用于全屏查看器等用户主动聚焦单图的场景；
  /// 不受帖子列表滚动冻结与全局动态内容挂起闸门影响）。
  final bool autoPlay;

  /// 显式覆盖内联自动播放开关；为 null 时跟随全局阅读设置
  /// (`preferencesProvider.autoPlayAnimatedSvg`，默认 true)。
  final bool? inlineAutoPlay;

  /// no-store 或个性化网络响应不持久化首帧。
  final bool cacheToDisk;

  /// 关联的图片 URL，用于与外层图片长按/右键菜单联动暂停/播放。
  final String? sourceUrl;

  /// 可选外部控制器（用于菜单、查看器或单测无浮标控制播放状态）。
  final AnimatedSvgPlaybackController? controller;

  /// 是否自带长按/右键动画控制菜单（供无外层图片菜单的内联 `<svg>` 使用）。
  final bool enableContextMenu;

  const AnimatedSvgView({
    super.key,
    required this.svgSource,
    this.fit = BoxFit.contain,
    this.alignment = Alignment.centerLeft,
    this.autoPlay = false,
    this.inlineAutoPlay,
    this.cacheToDisk = true,
    this.sourceUrl,
    this.controller,
    this.enableContextMenu = false,
  });

  /// 该 SVG 源码是否含动画(CSS animation/SMIL),
  /// 用于调用方在静态管线与本组件之间路由。
  static bool hasAnimations(String svgSource) =>
      AnimationDetector.hasAnimations(svgSource);

  /// 根 `<svg>` 标签几何:供管线记入尺寸备忘,
  /// 让占位在加载前就能预留精确高度。
  static ({double aspect, double? naturalW, double? naturalH, bool stretch})
  rootGeometryOf(String svgSource) =>
      _AnimatedSvgViewState._rootGeometryOf(svgSource);

  @visibleForTesting
  static void debugClearFirstFrameCache() => _SvgFirstFrameCache.clear();

  @visibleForTesting
  static int get debugFirstFrameCacheCount => _SvgFirstFrameCache._images.length;

  @visibleForTesting
  static int get debugLiveLeaseCount => _InlineLiveSvgLeasePool.grantedCount;

  @visibleForTesting
  static void debugResetLiveLeases() => _InlineLiveSvgLeasePool.debugReset();

  @visibleForTesting
  static bool debugForceOffscreenFailure = false;

  @visibleForTesting
  static int debugCaptureExecutions = 0;

  @visibleForTesting
  static int debugCaptureFrozenDeferrals = 0;

  @visibleForTesting
  static int debugDiscardedStaleMountCount = 0;

  @visibleForTesting
  static int debugMountPlayerStarts = 0;

  @visibleForTesting
  static Future<void> Function(int slot)? debugBeforeRingCommit;

  @visibleForTesting
  static Future<void> Function()? debugBeforeScrollHoldCommit;

  @override
  State<AnimatedSvgView> createState() => _AnimatedSvgViewState();
}

/// 首帧快照缓存:内存 LRU(key=会话内容 hash) + 磁盘 PNG(key=内容摘要)。
class _SvgFirstFrameCache {
  static final Map<int, ({ui.Image image, bool hasAnimations})> _images = {};
  static final Map<int, Object> _renderer = <int, Object>{};
  static final Map<int, _BumpNotifier> _notifiers = <int, _BumpNotifier>{};
  static final Set<int> _captureFailed = <int>{};
  static const int _cap = 48;
  static const int _captureFailedCap = 64;
  static const int _maxBytes = 64 << 20;
  static int _bytes = 0;
  static int generation = 0;

  static const int _diskCap = 32;
  static Future<Directory>? _dirFuture;

  static ({ui.Image image, bool hasAnimations})? peek(int key) {
    final img = _images.remove(key);
    if (img != null) _images[key] = img;
    return img;
  }

  static bool isCaptureFailed(int key) => _captureFailed.contains(key);

  static bool tryElect(int key, Object token) {
    if (_images.containsKey(key) || _captureFailed.contains(key)) return false;
    final cur = _renderer[key];
    if (cur == null) {
      _renderer[key] = token;
      return true;
    }
    return identical(cur, token);
  }

  static void markCaptureFailed(int key, Object token) {
    // 仅允许当前仍合法持有选举权的当选者广播失败，防止已卸载旧当选者的延迟异常误伤接手的新实例。
    if (!identical(_renderer[key], token)) return;
    _renderer.remove(key);
    if (_images.containsKey(key)) return;
    _captureFailed.remove(key);
    _captureFailed.add(key);
    while (_captureFailed.length > _captureFailedCap) {
      _captureFailed.remove(_captureFailed.first);
    }
    scheduleMicrotask(() => _notifiers[key]?.bump());
  }

  static void resign(int key, Object token) {
    if (identical(_renderer[key], token)) {
      _renderer.remove(key);
      // resign 常在 State.dispose / finalizeTree 中同步调用；延迟到微任务再通知，
      // 避免在同帧批量卸载树时同步回调到正在销毁的同源兄弟节点触发 setState 断言。
      scheduleMicrotask(() => _notifiers[key]?.bump());
    }
  }

  static void put(int key, ui.Image master, {required bool hasAnimations}) {
    _renderer.remove(key);
    _captureFailed.remove(key);
    final previous = _images.remove(key);
    if (previous != null) {
      _bytes -= previous.image.width * previous.image.height * 4;
      previous.image.dispose();
    }
    _images[key] = (image: master, hasAnimations: hasAnimations);
    _bytes += master.width * master.height * 4;
    while (_images.length > 1 &&
        (_images.length > _cap || _bytes > _maxBytes)) {
      final evictKey = _images.keys.first;
      final image = _images.remove(evictKey)!.image;
      _bytes -= image.width * image.height * 4;
      image.dispose();
    }
    _notifiers[key]?.bump();
  }

  static _BumpNotifier notifierFor(int key) =>
      _notifiers[key] ??= _BumpNotifier();

  static void releaseNotifier(int key, VoidCallback listener) {
    final notifier = _notifiers[key];
    notifier?.removeListener(listener);
    if (notifier != null && !notifier.isObserved) {
      _notifiers.remove(key);
      notifier.dispose();
    }
  }

  static void clear() {
    generation++;
    for (final entry in _images.values) {
      entry.image.dispose();
    }
    _images.clear();
    _captureFailed.clear();
    _bytes = 0;
  }

  static Future<Directory> _dir() => _dirFuture ??= () async {
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}/animated_svg_frames');
    await dir.create(recursive: true);
    return dir;
  }();

  static Future<File> _fileFor(String digest, bool hasAnimations) async => File(
    '${(await _dir()).path}/$digest.${hasAnimations ? 'animated' : 'static'}.png',
  );

  static Future<({ui.Image image, bool hasAnimations})?> loadFromDisk(
    String digest,
  ) async {
    try {
      var file = await _fileFor(digest, true);
      final hasAnimations = await file.exists();
      if (!hasAnimations) file = await _fileFor(digest, false);
      if (!await file.exists()) return null;
      final bytes = await file.readAsBytes();
      unawaited(
        file.setLastModified(DateTime.now()).then((_) {}, onError: (_) {}),
      );
      final codec = await ui.instantiateImageCodec(bytes);
      final frame = await codec.getNextFrame();
      codec.dispose();
      return (image: frame.image, hasAnimations: hasAnimations);
    } catch (_) {
      return null;
    }
  }

  static Future<void> saveToDisk(
    String digest,
    ui.Image master, {
    required bool hasAnimations,
  }) async {
    try {
      final data = await master.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) return;
      final file = await _fileFor(digest, hasAnimations);
      await file.writeAsBytes(data.buffer.asUint8List(), flush: false);
      unawaited(_prune());
    } catch (_) {
      // 磁盘失败不影响功能,内存层仍在
    } finally {
      master.dispose();
    }
  }

  static Future<void> _prune() async {
    try {
      final dir = await _dir();
      final files = <(File, DateTime)>[];
      await for (final e in dir.list()) {
        if (e is File && e.path.endsWith('.png')) {
          files.add((e, (await e.stat()).modified));
        }
      }
      if (files.length <= _diskCap) return;
      files.sort((a, b) => b.$2.compareTo(a.$2));
      for (final (f, _) in files.skip(_diskCap)) {
        unawaited(f.delete().then((_) {}, onError: (_) {}));
      }
    } catch (_) {}
  }
}

class _BumpNotifier extends ChangeNotifier {
  int _notifyDepth = 0;
  bool _pendingDispose = false;
  bool _disposed = false;

  void bump() {
    if (_disposed || _pendingDispose) return;
    _notifyDepth++;
    try {
      notifyListeners();
    } finally {
      _notifyDepth--;
      if (_pendingDispose && _notifyDepth == 0 && !_disposed) {
        _disposed = true;
        super.dispose();
      }
    }
  }

  bool get isObserved => !_disposed && !_pendingDispose && hasListeners;

  @override
  void dispose() {
    if (_disposed) return;
    if (_notifyDepth > 0) {
      _pendingDispose = true;
      return;
    }
    _disposed = true;
    super.dispose();
  }
}

/// 帖子内联重型动画 SVG（未命中完成态共享帧环）的视口中心活体租约仲裁器。
///
/// 在 Impeller 管线下，活体矢量 `CustomPaint` 内部的无界 `saveLayer(null)` / `clipPath`
/// 会带来持续 GPU 离屏合成开销。同屏优先保留最靠近视口中心的 [maxConcurrentLive] 个
/// 重型动画保持活体播放，更边缘的超额实例暂以共享位图快照展示，随滚动进入中心区自动接力；
/// 全屏查看器与已完成烤制的共享帧环（纯单纹理 `RawImage`）不受此限额约束。
abstract final class _InlineLiveSvgLeasePool {
  static const int maxConcurrentLive = 2;
  static const double _hysteresisBonus = 0.08;

  static final Set<_AnimatedSvgViewState> _candidates = {};
  static final Set<_AnimatedSvgViewState> _granted = {};
  static bool _rebalanceScheduled = false;
  static bool _postFrameRebalanceScheduled = false;
  static bool _forceReorderPending = false;
  static bool _observingScroll = false;

  static int get grantedCount => _granted.length;

  static void _ensureScrollObserver() {
    if (_observingScroll) return;
    _observingScroll = true;
    ScrollBusySignal.animationFrozenNotifier.addListener(_onScrollFrozenChanged);
  }

  static void _onScrollFrozenChanged() {
    if (!ScrollBusySignal.isAnimationFrozen && _candidates.isNotEmpty) {
      scheduleRebalance(forceReorder: true);
    }
  }

  static bool isGranted(_AnimatedSvgViewState state) => _granted.contains(state);

  static void register(_AnimatedSvgViewState state) {
    _ensureScrollObserver();
    final added = _candidates.add(state);
    if (added &&
        !ScrollBusySignal.isAnimationFrozen &&
        _granted.length < maxConcurrentLive) {
      _granted.add(state);
    }
    if (ScrollBusySignal.isAnimationFrozen) return;
    scheduleRebalance();
    if (added) {
      // 首帧挂载时 RenderBox 尚无布局几何，布局完成后的帧尾按真实视口中心距离重排一次。
      _schedulePostFrameRebalance();
    }
  }

  static void unregister(_AnimatedSvgViewState state) {
    final removedCand = _candidates.remove(state);
    final removedGrant = _granted.remove(state);
    if (removedCand || removedGrant) {
      scheduleRebalance();
    }
  }

  static void _schedulePostFrameRebalance() {
    if (_postFrameRebalanceScheduled) return;
    _postFrameRebalanceScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _postFrameRebalanceScheduled = false;
      if (_candidates.length > maxConcurrentLive) {
        scheduleRebalance(forceReorder: true);
      }
    });
  }

  static void scheduleRebalance({bool forceReorder = false}) {
    if (forceReorder) _forceReorderPending = true;
    if (_rebalanceScheduled) return;
    _rebalanceScheduled = true;
    scheduleMicrotask(_rebalanceNow);
  }

  static void _rebalanceNow() {
    _rebalanceScheduled = false;
    final forceReorder = _forceReorderPending;
    _forceReorderPending = false;

    _candidates.removeWhere((s) => !s.mounted);
    _granted.removeWhere((s) => !s.mounted || !_candidates.contains(s));
    // 滚动冻结期间所有活体均已切为静态快照，避免滚动中途反复重排租约触发 setState 与烤制。
    if (ScrollBusySignal.isAnimationFrozen || _candidates.isEmpty) return;

    final scored = <(_AnimatedSvgViewState, double)>[];
    for (final s in _candidates) {
      var score = s._computeLeasePriority();
      if (!forceReorder && _granted.contains(s) && score >= 0.25) {
        score += _hysteresisBonus;
      }
      scored.add((s, score));
    }
    scored.sort((a, b) {
      final cmp = b.$2.compareTo(a.$2);
      if (cmp != 0) return cmp;
      return a.$1._leaseOrder.compareTo(b.$1._leaseOrder);
    });

    final nextGranted = <_AnimatedSvgViewState>{};
    for (var i = 0; i < scored.length && i < maxConcurrentLive; i++) {
      nextGranted.add(scored[i].$1);
    }

    final revoked = _granted.difference(nextGranted);
    final newlyGranted = nextGranted.difference(_granted);
    _granted
      ..clear()
      ..addAll(nextGranted);

    for (final s in revoked) {
      if (s.mounted) s._onLiveLeaseChanged(false);
    }
    for (final s in newlyGranted) {
      if (s.mounted) s._onLiveLeaseChanged(true);
    }
  }

  static void debugReset() {
    _candidates.clear();
    _granted.clear();
    _rebalanceScheduled = false;
    _postFrameRebalanceScheduled = false;
    _forceReorderPending = false;
  }
}

/// UI 线程快照录制与 GPU `toImage` 纹理上传的帧级单槽门控：
/// 避免停手瞬间多张未缓存签名同帧并发 `toImage` 造成光栅上传尖峰。
abstract final class _SvgSnapshotBakeGate {
  static bool _busy = false;
  static final Queue<Completer<void>> _waiters = Queue<Completer<void>>();

  static Future<void> acquire() {
    if (!_busy) {
      _busy = true;
      return Future<void>.value();
    }
    final completer = Completer<void>();
    _waiters.addLast(completer);
    return completer.future;
  }

  static void release() {
    if (_waiters.isEmpty) {
      _busy = false;
      return;
    }
    final next = _waiters.removeFirst();
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!next.isCompleted) next.complete();
    });
    SchedulerBinding.instance.scheduleFrame();
  }
}

class _AnimatedSvgViewState extends State<AnimatedSvgView>
    with WidgetsBindingObserver {
  static int _nextLeaseOrder = 0;
  /// 大字符串门槛:超过则 hash/剥离等全量扫描挪 isolate。
  static const int _bigSourceBytes = 64 << 10;

  /// 查看器直驱播放兜底帧率（贴屏 vsync，按内容需求在 60 / 30 / 20 FPS 整除分频）。
  static const int _viewerFallbackFps = 60;
  static const int _viewerVsyncSlackMicros = 3500;

  /// 离开视口后延迟释放活体 DOM，保留首帧快照/帧环。
  static const Duration _offscreenReleaseDelay = Duration(seconds: 5);

  /// 连续滚动冻结超过此时长后，将屏幕内最多 2 个活体异步无缝升级为当前时刻单纹理位图，
  /// 兼顾轻滑起手零截图抖动与长距离甩动 120Hz 零矢量重绘（全程不跳回首帧）。
  static const Duration _scrollHoldCaptureDelay = Duration(milliseconds: 80);

  final Object _token = Object();
  final Object _schedulerOwner = Object();
  final GlobalKey _boundaryKey = GlobalKey();
  late final int _leaseOrder = _nextLeaseOrder++;

  late int _cacheKey;
  late double _aspect;
  double? _naturalWidth;
  double? _naturalHeight;
  bool _stretchContent = false;
  String? _strippedSource;
  String? _digest;

  ui.Image? _snapshot;
  bool _liveMounted = false;
  bool _isPlaying = false;
  bool _pendingPlay = false;
  bool _hasAnimations = false;
  bool _hasKnownAnimationVerdict = false;
  bool _electArmed = false;
  bool _offscreenRunning = false;
  bool _offscreenFailed = false;
  bool _scrollFrozen = false;
  bool _liveSnapshotPending = false;
  Timer? _armTimer;
  Timer? _autoPlayTimer;
  Timer? _offscreenReleaseTimer;
  bool _captureScheduled = false;
  int _captureRetries = 0;
  AnimatedSvgController? _controller;
  _BumpNotifier? _waitNotifier;

  /// 全局设置：是否允许内联自动播放动画 SVG（无 ProviderScope 时默认 true）。
  bool _globalAutoPlay = true;
  ProviderSubscription<bool>? _autoPlayPrefSub;

  /// 用户通过长按/右键菜单或控制器对该单图手动覆盖的播放意图（null = 跟随设置）。
  bool? _userPlayOverride;

  /// 当前在视口内的可见比例（初始按可见 1.0，由 VisibilityDetector 实时更新）。
  double _visibleFraction = 1.0;

  bool _adaptiveFrameRate = false;
  bool _tickerEnabled = true;

  // ---- 自持矢量播放器 ----
  SvgDocument? _playerDoc;
  SvgAnimationTimeline? _playerTimeline;
  int _frameRevision = 0;
  int _mountEpoch = 0;
  bool _mountingPlayer = false;
  final _BumpNotifier _frameBump = _BumpNotifier();
  bool get _playerMounted => _playerDoc != null;

  // ---- 短循环小尺寸共享帧环 ----
  SvgFrameRingEntry? _frameRing;
  ui.Image? _ringFrameImage;
  final ValueNotifier<ui.Image?> _ringImageNotifier = ValueNotifier<ui.Image?>(
    null,
  );
  int _lastRingSlot = -1;
  bool _lastRingSlotExact = false;
  bool _bakingRingSlot = false;

  // 同 URL 静默刷新期间保留的上一帧过渡画面（新首帧或新播放器就绪后立即释放，防闪白）。
  ui.Image? _transitionSnapshot;
  SvgDocument? _transitionPlayerDoc;
  int _transitionFrameRevision = 0;
  double? _transitionAnimationSeconds;
  bool _transitionHasAnimations = false;

  // 用户手动暂停态离屏释放 DOM 前抓拍的暂停时刻私密快照，滚回可见时精确恢复暂停帧。
  ui.Image? _pausedSnapshot;
  bool _capturingPausedSnapshot = false;

  // 持续滚动冻结、边缘让出活体租约或前台关闭自动播放时抓拍的「当前停顿时刻」单纹理位图：
  // 像素级承接停顿帧（0 闪烁不回首帧），同时卸载 Impeller 活体矢量重绘。
  ui.Image? _scrollHoldSnapshot;
  bool _capturingScrollHold = false;
  bool _pendingScrollHoldRetry = false;
  bool _pendingScrollHoldReleasePlayer = false;
  bool _pendingScrollHoldIdleRelease = false;
  int _scrollHoldEpoch = 0;
  Timer? _scrollHoldTimer;

  Ticker? _viewerTicker;
  int _viewerLastTickMicros = 0;
  double _viewerEmaSeekMicros = 0.0;
  double _viewerEmaPaintMicros = 0.0;
  final Stopwatch _playClock = Stopwatch();

  String get _safeSource =>
      _strippedSource ??= SvgUtils.normalizeForAnimation(widget.svgSource);

  bool get _isAppForeground {
    final state = WidgetsBinding.instance.lifecycleState;
    return state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden;
  }

  bool get _isSuspendedByGate =>
      !widget.autoPlay && DynamicContentSuspensionService.instance.suspended;

  bool get _wantsPlay {
    if (_userPlayOverride != null) return _userPlayOverride!;
    if (widget.autoPlay) return true;
    return widget.inlineAutoPlay ?? _globalAutoPlay;
  }

  bool get _usesCompletedFrameRing =>
      _frameRing != null && !_frameRing!.isDisposed && _frameRing!.isComplete;

  /// 有限动画是否已自然播完停驻终态（此时应释放活体租约，用户主动重播时再重新参选）。
  bool get _isSettledFinite => _playerTimeline?.isSettled == true;

  /// 基本播放资格（未含同屏活体租约限制）。
  bool get _eligibleForPlayback {
    if (!mounted) return false;
    if (!_wantsPlay) return false;
    if (!_tickerEnabled || !_isAppForeground) return false;
    if (_isSuspendedByGate) return false;
    if (!widget.autoPlay && _visibleFraction < 0.1) return false;
    if (_hasKnownAnimationVerdict && !_hasAnimations) return false;
    if (_isSettledFinite) return false;
    return true;
  }

  /// 是否需要竞争“视口中心重型活体矢量租约”。
  /// 全屏查看器与已完成烤制的共享帧环（单纹理 RawImage）不受同屏活体数限制。
  bool get _needsInlineLiveLease =>
      !widget.autoPlay && _eligibleForPlayback && !_usesCompletedFrameRing;

  bool get _hasLiveLease =>
      widget.autoPlay ||
      _usesCompletedFrameRing ||
      _InlineLiveSvgLeasePool.isGranted(this);

  bool get _canRunPlaybackNow => _eligibleForPlayback && _hasLiveLease;

  /// 活体租约优先级：用户手动点播置顶；其余按视口中心距离与可见比例排序。
  double _computeLeasePriority() {
    final focus = _computeFocusPriority();
    if (_userPlayOverride == true) return focus + 2.0;
    return focus;
  }

  void _syncLeaseRegistration() {
    if (_needsInlineLiveLease) {
      _InlineLiveSvgLeasePool.register(this);
    } else {
      _InlineLiveSvgLeasePool.unregister(this);
    }
  }

  void _scheduleLivePlayerReleaseIfIdle() {
    if (_offscreenReleaseTimer != null || !_playerMounted) return;
    _offscreenReleaseTimer = Timer(_offscreenReleaseDelay, () {
      _offscreenReleaseTimer = null;
      if (mounted &&
          !_hasLiveLease &&
          !_isPlaying &&
          (_scrollHoldSnapshot != null || _snapshot != null)) {
        setState(_releaseLivePlayer);
      }
    });
  }

  void _onLiveLeaseChanged(bool granted) {
    if (!mounted || widget.autoPlay) return;
    if (granted) {
      _offscreenReleaseTimer?.cancel();
      _offscreenReleaseTimer = null;
      _scrollHoldTimer?.cancel();
      _scrollHoldTimer = null;
      if (!_electArmed && _armTimer != null) {
        _armTimer!.cancel();
        _armTimer = null;
      }
      _reconcilePlayback();
      if (_playerMounted && !_scrollFrozen) {
        final hadHold = _scrollHoldSnapshot != null;
        if (_isPlaying) {
          _clearScrollHoldSnapshot();
        }
        if (hadHold || _isPlaying) {
          setState(() {});
        }
      }
      return;
    }

    // 让出活体租约：停止时钟；若已处于活体态，异步抓取「当前时刻」位图无缝承接
    //（绝不闪回首帧 _snapshot），抓完再排期释放空闲 DOM；尚未播过的边缘图走共享首帧防灰框。
    _autoPlayTimer?.cancel();
    _autoPlayTimer = null;
    _scrollHoldTimer?.cancel();
    _scrollHoldTimer = null;
    _pauseInternal(keepUserOverride: true);
    if (_playerMounted && _playerDoc != null && _ringFrameImage == null) {
      if (_scrollHoldSnapshot != null) {
        if (mounted) setState(() {});
        _scheduleLivePlayerReleaseIfIdle();
      } else {
        unawaited(
          _captureScrollHoldSnapshot(
            releasePlayerOnDone: false,
            scheduleIdleRelease: true,
          ),
        );
      }
    } else if (_snapshot != null) {
      if (_playerMounted) {
        setState(() {});
        _scheduleLivePlayerReleaseIfIdle();
      }
    } else if (!_liveMounted && !_electArmed && _armTimer == null) {
      // 首次挂载即排在边缘：走轻量离屏首帧生成快照，避免停留在灰框占位。
      _listenForSnapshot();
      _scheduleArm(const Duration(milliseconds: 80));
    }
  }

  @override
  void initState() {
    super.initState();
    _scrollFrozen = ScrollBusySignal.isAnimationFrozen;
    WidgetsBinding.instance.addObserver(this);
    DynamicContentSuspensionService.instance.addListener(_onSuspensionChanged);
    ScrollBusySignal.animationFrozenNotifier.addListener(
      _onScrollFrozenChanged,
    );
    widget.controller?._attach(this);
    if (widget.sourceUrl != null) {
      AnimatedSvgPlaybackRegistry._register(widget.sourceUrl!, this);
    }
    _initSource();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncGlobalAutoPlaySubscription();

    final tickerEnabled = TickerMode.valuesOf(context).enabled;
    final adaptive =
        !widget.autoPlay &&
        SignatureAnimationScope.adaptiveFrameRateOf(context);

    final tickerChanged = _tickerEnabled != tickerEnabled;
    final adaptiveChanged = _adaptiveFrameRate != adaptive;
    _tickerEnabled = tickerEnabled;
    _adaptiveFrameRate = adaptive;

    if (tickerChanged) {
      if (!tickerEnabled) {
        _pauseInternal(keepUserOverride: true);
      } else {
        _reconcilePlayback();
      }
    } else if (adaptiveChanged && _isPlaying) {
      _stopPlaybackClock();
      _startPlaybackClock();
    } else {
      _reconcilePlayback();
    }
  }

  void _syncGlobalAutoPlaySubscription() {
    if (widget.autoPlay || widget.inlineAutoPlay != null) {
      _autoPlayPrefSub?.close();
      _autoPlayPrefSub = null;
      return;
    }
    if (_autoPlayPrefSub != null) return;
    try {
      final container = ProviderScope.containerOf(context, listen: false);
      _globalAutoPlay = container.read(
        preferencesProvider.select((p) => p.autoPlayAnimatedSvg),
      );
      _autoPlayPrefSub = container.listen<bool>(
        preferencesProvider.select((p) => p.autoPlayAnimatedSvg),
        (_, next) {
          if (_globalAutoPlay == next) return;
          _globalAutoPlay = next;
          // 切换全局设置时清除局部覆盖，让用户开关立即全局生效。
          _userPlayOverride = null;
          _clearPausedSnapshot();
          if (!next) {
            _handleAutoPlayDisabled();
          } else {
            _reconcilePlayback();
          }
        },
      );
    } catch (_) {
      // 无 ProviderScope（如隔离 widget 测试）时默认允许自动播放。
      _globalAutoPlay = true;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      _pauseInternal(keepUserOverride: true);
    } else if (state == AppLifecycleState.resumed) {
      _reconcilePlayback();
    }
  }

  void _handleAutoPlayDisabled() {
    _autoPlayTimer?.cancel();
    _autoPlayTimer = null;
    _scrollHoldTimer?.cancel();
    _scrollHoldTimer = null;
    _offscreenReleaseTimer?.cancel();
    _offscreenReleaseTimer = null;
    _pauseInternal(keepUserOverride: true);
    _syncLeaseRegistration();
    if (_ringFrameImage != null) {
      // 共享帧环已有可定格位图：即使整环尚未烤满，也立即释放沉重 DOM 避免停播后长期滞留；
      // 日后重新开启自动播放时由 _startOrResumePlayback 按需重挂 DOM 继续补烤剩余槽位。
      if (_playerMounted) {
        if (mounted) {
          setState(_releaseLivePlayer);
        } else {
          _releaseLivePlayer();
        }
        _syncLeaseRegistration();
      }
      _reconcilePlayback();
      return;
    }
    if (!_playerMounted) {
      _reconcilePlayback();
      return;
    }
    if (!_tickerEnabled || _visibleFraction < 0.1) {
      // 在后台页面（如设置页）关闭全局自动播放：直接释放重型 DOM 省内存并归位静态快照，
      // 回到帖子页后彻底静止，滑动时绝不发生首帧与停播帧之间的跳变。
      _clearScrollHoldSnapshot();
      if (mounted) {
        setState(_releaseLivePlayer);
      } else {
        _releaseLivePlayer();
      }
      _reconcilePlayback();
      return;
    }
    // 在当前前台关闭自动播放：抓拍当前停顿时刻位图并释放重型 DOM，既不跳回首帧也不再因滚动抖动。
    if (_scrollHoldSnapshot != null) {
      if (mounted) {
        setState(_releaseLivePlayer);
      } else {
        _releaseLivePlayer();
      }
      return;
    }
    unawaited(_captureScrollHoldSnapshot(releasePlayerOnDone: true));
  }

  @override
  void didHaveMemoryPressure() {
    _SvgFirstFrameCache.clear();
    if (_userPlayOverride == false) {
      // 手动暂停期间保留唯一负责显示的暂停画面（_pausedSnapshot / _scrollHoldSnapshot / 在屏 _playerDoc），
      // 优先释放可重建的共享预览快照与多余 DOM，防止暂停画面突变为预览帧。
      if (_pausedSnapshot != null) {
        _snapshot?.dispose();
        _snapshot = null;
        _clearScrollHoldSnapshot();
        if (_playerMounted && mounted) {
          setState(_releaseLivePlayer);
        }
      } else if (_scrollHoldSnapshot != null) {
        _snapshot?.dispose();
        _snapshot = null;
        if (_playerMounted && mounted) {
          setState(_releaseLivePlayer);
        }
      }
      return;
    }
    _clearPausedSnapshot();
    if (_playerMounted) {
      if (!_isPlaying && !_wantsPlay) {
        // 关闭自动播放后正以 _scrollHoldSnapshot 或在途定格截图承接当前停顿帧：
        // 优先丢弃可重建的共享预览快照，绝不破坏当前停顿画面使其闪回预览帧。
        _snapshot?.dispose();
        _snapshot = null;
        if (_scrollHoldSnapshot != null) {
          if (mounted) setState(_releaseLivePlayer);
        } else if (!(_capturingScrollHold && _pendingScrollHoldReleasePlayer)) {
          _clearScrollHoldSnapshot();
        }
        return;
      }
      final hadHold = _scrollHoldSnapshot != null;
      _clearScrollHoldSnapshot();
      if (!_isPlaying && _snapshot != null && !_hasLiveLease) {
        if (mounted) setState(_releaseLivePlayer);
      } else if (hadHold && mounted) {
        setState(() {});
      }
    } else if (_scrollHoldSnapshot != null) {
      // DOM 已释放且仅剩当前定格帧负责展示：保留定格帧，仅清可重建的共享预览快照。
      _snapshot?.dispose();
      _snapshot = null;
    }
  }

  void _onSuspensionChanged() {
    if (!mounted || widget.autoPlay) return;
    if (DynamicContentSuspensionService.instance.suspended) {
      _pauseInternal(keepUserOverride: true);
    } else {
      _reconcilePlayback();
    }
  }

  void _onScrollFrozenChanged() {
    if (!mounted || widget.autoPlay) return;
    final frozen = ScrollBusySignal.isAnimationFrozen;
    _scrollFrozen = frozen;

    if (frozen) {
      _playClock.stop();
      // 滑动起手原地定格在当前帧（绝不闪回首帧 _snapshot！）；
      // 若连续滚动超过 _scrollHoldCaptureDelay，再将活体异步无缝升级为当前时刻单纹理位图，
      // 兼顾轻滑起手零抖动与长距离 120Hz 甩动零矢量重绘。
      if (_playerMounted &&
          _ringFrameImage == null &&
          _scrollHoldSnapshot == null &&
          !(_userPlayOverride == false && _pausedSnapshot != null) &&
          _scrollHoldTimer == null) {
        _scrollHoldTimer = Timer(_scrollHoldCaptureDelay, () {
          _scrollHoldTimer = null;
          if (mounted &&
              _scrollFrozen &&
              _playerMounted &&
              _ringFrameImage == null &&
              _scrollHoldSnapshot == null) {
            unawaited(_captureScrollHoldSnapshot(releasePlayerOnDone: false));
          }
        });
      }
      return;
    }

    _scrollHoldTimer?.cancel();
    _scrollHoldTimer = null;

    // 停手解冻：仅当确实需要恢复活体播放时释放临时滚动定格帧并切回 _buildPlayer()；
    // 处于手动暂停、终态或关闭自动播放态时原地保持当前帧（绝不在首帧与停播帧间反复跳动）。
    if (_isPlaying && _canRunPlaybackNow) {
      final hadHold = _scrollHoldSnapshot != null;
      _clearScrollHoldSnapshot();
      _playClock.start();
      if (_frameRing != null && !_frameRing!.isDisposed) {
        _onRingUpdated();
      }
      if (hadHold) {
        setState(() {});
      }
    } else if (_canRunPlaybackNow && !_isPlaying && !_pendingPlay) {
      _autoPlayTimer?.cancel();
      _autoPlayTimer = null;
      if (_playerMounted || _frameRing != null) {
        _startOrResumePlayback();
      } else {
        _scheduleAutoPlayIfNeeded(const Duration(milliseconds: 24));
      }
    } else if (!_canRunPlaybackNow &&
        _snapshot == null &&
        _scrollHoldSnapshot == null &&
        !_playerMounted &&
        !_liveMounted &&
        !_offscreenRunning) {
      if (_offscreenFailed && _electArmed) {
        // 冻结期被推迟的回退截图：解冻后恢复截帧。
        if (!_SvgFirstFrameCache.isCaptureFailed(_cacheKey)) {
          setState(() {});
        }
      } else if (_electArmed) {
        // 冻结期间原生成者卸载导致本同源等待者错过参选：解冻后立即重新核对或接手生成。
        if (_SvgFirstFrameCache.peek(_cacheKey) != null) {
          _onCacheBump();
        } else if (_SvgFirstFrameCache.tryElect(_cacheKey, _token)) {
          unawaited(_runOffscreenPipeline());
        }
      } else if (_armTimer == null && (_visibleFraction >= 0.1 || !_wantsPlay)) {
        // 滚动期间延后的边缘未缓存签名，停手后迅速补出静态快照防灰框。
        _listenForSnapshot();
        _scheduleArm(const Duration(milliseconds: 40));
      }
    }
    if (_playerMounted &&
        _snapshot == null &&
        !_liveSnapshotPending &&
        (_frameRing == null || _frameRing!.isDisposed)) {
      final previewTime = _playerTimeline != null
          ? svgPreviewTime(_playerTimeline!.animations)
          : Duration.zero;
      _listenForSnapshot();
      _scheduleLiveSnapshotBake(_cacheKey, previewTime);
    }
  }

  void _initSource() {
    final src = widget.svgSource;
    _cacheKey = Object.hash(src.length, src.hashCode);
    final geo = _rootGeometryOf(src);
    _aspect = geo.aspect;
    _naturalWidth =
        geo.naturalW ??
        (geo.naturalH != null ? geo.naturalH! * geo.aspect : null);
    _naturalHeight =
        geo.naturalH ??
        (geo.naturalW != null ? geo.naturalW! / geo.aspect : null);
    _stretchContent = geo.stretch;

    final master = _SvgFirstFrameCache.peek(_cacheKey);
    if (master != null) {
      _snapshot = master.image.clone();
      _hasAnimations = master.hasAnimations;
      _hasKnownAnimationVerdict = true;
    } else {
      // 同步回退查共享帧环首帧：短循环签名在滑回 initState 尚无布局尺寸时也能第 0 帧直出。
      final ringFirst = SvgFrameRingCache.peekFirstFrameForContent(_cacheKey);
      if (ringFirst != null) {
        _snapshot = ringFirst;
        _hasAnimations = true;
        _hasKnownAnimationVerdict = true;
      }
    }

    if (widget.autoPlay) {
      _pendingPlay = true;
      _mountingPlayer = true;
      unawaited(_mountPlayer());
      return;
    }

    _syncLeaseRegistration();

    if (_snapshot == null) {
      _listenForSnapshot();
      if (widget.cacheToDisk) unawaited(_loadFromDiskFlow());
      // 若关闭自动播放、或首屏即排在视口边缘未获活体租约，走离屏首帧生成位图防灰框；
      // 拿到活体租约的实例由 60ms 直接挂载播放器并在就绪后抓拍共享快照，避免双跑解码。
      if (widget.inlineAutoPlay == false || !_hasLiveLease) {
        _scheduleArm(
          widget.inlineAutoPlay == false
              ? const Duration(milliseconds: 180)
              : const Duration(milliseconds: 80),
        );
      }
    }
    // 首帧布局拿到物理尺寸桶后，优先直接绑定已烤完的同尺寸共享帧环（零 DOM 解析、不等活体租约）。
    final initKey = _cacheKey;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted || initKey != _cacheKey || widget.autoPlay) return;
      if (_frameRing == null && _tryAttachCompletedFrameRingFromCache()) {
        _reconcilePlayback();
      }
    });
    _scheduleAutoPlayIfNeeded(
      _snapshot != null
          ? const Duration(milliseconds: 40)
          : const Duration(milliseconds: 60),
    );
  }

  void _scheduleAutoPlayIfNeeded(Duration delay) {
    _autoPlayTimer?.cancel();
    if (!_canRunPlaybackNow || _isPlaying || _pendingPlay) return;
    _autoPlayTimer = Timer(delay, () {
      _autoPlayTimer = null;
      if (!_canRunPlaybackNow || _isPlaying || _pendingPlay) return;
      if (!widget.autoPlay &&
          (ScrollBusySignal.isAnimationFrozen ||
              Scrollable.recommendDeferredLoadingForContext(context))) {
        _scheduleAutoPlayIfNeeded(const Duration(milliseconds: 160));
        return;
      }
      _startOrResumePlayback();
    });
  }

  void _reconcilePlayback() {
    if (!mounted) return;
    if (!widget.autoPlay && _frameRing == null && _wantsPlay) {
      _tryAttachCompletedFrameRingFromCache();
    }
    _syncLeaseRegistration();
    if (_canRunPlaybackNow) {
      _offscreenReleaseTimer?.cancel();
      _offscreenReleaseTimer = null;
      if (!_isPlaying && !_pendingPlay) {
        if (widget.autoPlay || _playerMounted || _frameRing != null) {
          _startOrResumePlayback();
        } else {
          _scheduleAutoPlayIfNeeded(const Duration(milliseconds: 120));
        }
      }
    } else {
      _autoPlayTimer?.cancel();
      _autoPlayTimer = null;
      _pauseInternal(keepUserOverride: true);
      // 关闭自动播放或未获得活体租约的边缘签名，若尚无快照与活体，补挂离屏首帧防灰框。
      if (!widget.autoPlay &&
          (!_wantsPlay || (_eligibleForPlayback && !_hasLiveLease)) &&
          _snapshot == null &&
          !_playerMounted &&
          !_liveMounted &&
          !_electArmed &&
          _armTimer == null) {
        _listenForSnapshot();
        _scheduleArm(const Duration(milliseconds: 80));
      }
    }
  }

  void _setUserPlayOverride(bool play) {
    _userPlayOverride = play;
    if (play) {
      _clearPausedSnapshot();
      // 有限动画自然结束后用户主动重播：先复位时间轴使 _isSettledFinite 解除，再重新参选租约。
      if (_playerTimeline?.isSettled == true) {
        _playClock.reset();
        _playerTimeline!.reset();
        _playerTimeline!.seekAndDetectChange(Duration.zero);
        _frameRevision++;
        _frameBump.bump();
      }
      _syncLeaseRegistration();
      if (_needsInlineLiveLease) {
        _InlineLiveSvgLeasePool.scheduleRebalance(forceReorder: true);
      }
      _reconcilePlayback();
    } else {
      _autoPlayTimer?.cancel();
      _autoPlayTimer = null;
      // 手动暂停帧环动画时立刻锁定当前实际显示的位图，防止在途烤帧回调或共享帧环通知替换画面。
      if (_ringFrameImage != null) {
        final frozen = _ringFrameImage!.clone();
        _pausedSnapshot?.dispose();
        _pausedSnapshot = frozen;
      }
      _pauseInternal(keepUserOverride: true);
      _syncLeaseRegistration();
      if (_pausedSnapshot != null && mounted) {
        setState(() {});
      }
    }
    widget.controller?._notifyStateChanged();
  }

  void _toggleUserPlayback() {
    if (_isPlaying || _pendingPlay) {
      _setUserPlayOverride(false);
    } else {
      _setUserPlayOverride(true);
    }
  }

  void _startOrResumePlayback() {
    if (!_canRunPlaybackNow || _isPlaying || _pendingPlay) return;

    // 共享帧环已就绪（哪怕 DOM 已释放），直接零解析恢复播放！
    if (_frameRing != null && !_frameRing!.isDisposed) {
      if (_frameRing!.isComplete || _playerMounted) {
        setState(() => _isPlaying = true);
        _startPlaybackClock();
        widget.controller?._notifyStateChanged();
        return;
      }
    }

    if (_playerMounted || _liveMounted) {
      if (_playerTimeline?.isSettled == true) {
        // 有限动画到达终态后，若用户主动重新播放则从头重放。
        if (_userPlayOverride == true) {
          _playClock.reset();
          _playerTimeline!.reset();
          _playerTimeline!.seekAndDetectChange(Duration.zero);
          _frameRevision++;
          _frameBump.bump();
        } else {
          return;
        }
      }
      _scrollHoldTimer?.cancel();
      _scrollHoldTimer = null;
      _clearScrollHoldSnapshot();
      setState(() => _isPlaying = true);
      _startPlaybackClock();
      widget.controller?._notifyStateChanged();
      return;
    }

    _pendingPlay = true;
    if (!_mountingPlayer) {
      _mountingPlayer = true;
      unawaited(_mountPlayer());
    }
    widget.controller?._notifyStateChanged();
  }

  Future<void> _loadFromDiskFlow() async {
    final key = _cacheKey;
    final startGen = _SvgFirstFrameCache.generation;
    final digest = await _computeDigest();
    if (!mounted || key != _cacheKey) return;
    _digest = digest;
    final cached = await _SvgFirstFrameCache.loadFromDisk(digest);
    if (cached == null) return;
    final img = cached.image;
    if (!mounted ||
        key != _cacheKey ||
        startGen != _SvgFirstFrameCache.generation ||
        _liveMounted ||
        _snapshot != null) {
      img.dispose();
      return;
    }
    _SvgFirstFrameCache.put(key, img, hasAnimations: cached.hasAnimations);
  }

  Future<String> _computeDigest() async {
    final src = widget.svgSource;
    if (_digest != null) return _digest!;
    return src.length > _bigSourceBytes
        ? await compute(_contentDigestTask, src)
        : _contentDigestTask(src);
  }

  void _scheduleArm(Duration delay) {
    _armTimer?.cancel();
    _armTimer = Timer(delay, () {
      _armTimer = null;
      if (!mounted || _snapshot != null || _electArmed) return;
      if (!widget.autoPlay && ScrollBusySignal.isAnimationFrozen) {
        // 滚动冻结期不触发离屏矢量绘制与 GPU 上传，由停手解冻回调统一唤醒补齐。
        return;
      }
      if (Scrollable.recommendDeferredLoadingForContext(context)) {
        _scheduleArm(const Duration(milliseconds: 200));
        return;
      }
      if (_SvgFirstFrameCache.tryElect(_cacheKey, _token)) {
        unawaited(_runOffscreenPipeline());
      }
      setState(() => _electArmed = true);
    });
  }

  void _listenForSnapshot() {
    _waitNotifier ??= _SvgFirstFrameCache.notifierFor(_cacheKey)
      ..addListener(_onCacheBump);
  }

  void _releaseSnapshotWaiter() {
    _electArmed = false;
    _armTimer?.cancel();
    _armTimer = null;
    if (_waitNotifier != null) {
      _SvgFirstFrameCache.releaseNotifier(_cacheKey, _onCacheBump);
      _waitNotifier = null;
    }
  }

  void _onCacheBump() {
    if (!mounted || _liveMounted) return;
    final master = _SvgFirstFrameCache.peek(_cacheKey);
    if (master != null) {
      if (_snapshot == null) {
        _clearTransitionFrame(immediate: false);
        _snapshot = master.image.clone();
        _hasAnimations = master.hasAnimations;
        _hasKnownAnimationVerdict = true;
        // 拿到快照后立即解除离屏等待态与通知监听，防止共享主图日后清空时反复参选空转。
        _releaseSnapshotWaiter();
        // 仅在尚未挂载活体/定格帧时刷新切入共享首帧快照；已有活体时静默入缓存供复滑秒出，绝不闪回首帧。
        if (!_playerMounted && _scrollHoldSnapshot == null) {
          setState(() {});
        }
        _reconcilePlayback();
      }
    } else if (_SvgFirstFrameCache.isCaptureFailed(_cacheKey)) {
      if (_transitionSnapshot != null || _transitionPlayerDoc != null) {
        _clearTransitionFrame(immediate: false);
      }
      setState(() {});
    } else if (_snapshot == null &&
        !_playerMounted &&
        _electArmed &&
        !_offscreenRunning &&
        !_offscreenFailed &&
        (widget.autoPlay || !ScrollBusySignal.isAnimationFrozen) &&
        _SvgFirstFrameCache.tryElect(_cacheKey, _token)) {
      unawaited(_runOffscreenPipeline());
    } else if (_snapshot == null) {
      setState(() {});
    }
  }

  @override
  void didUpdateWidget(covariant AnimatedSvgView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller?._detach(this);
      widget.controller?._attach(this);
    }
    if (oldWidget.sourceUrl != widget.sourceUrl) {
      if (oldWidget.sourceUrl != null) {
        AnimatedSvgPlaybackRegistry._unregister(oldWidget.sourceUrl!, this);
      }
      if (widget.sourceUrl != null) {
        AnimatedSvgPlaybackRegistry._register(widget.sourceUrl!, this);
      }
      _clearTransitionFrame(immediate: false);
    }
    if (!identical(oldWidget.svgSource, widget.svgSource) &&
        oldWidget.svgSource != widget.svgSource) {
      final sameSourceUrl =
          oldWidget.sourceUrl != null &&
          oldWidget.sourceUrl == widget.sourceUrl;
      ui.Image? retainedImage;
      SvgDocument? retainedDoc;
      var retainedRevision = 0;
      double? retainedAnimationSeconds;
      var retainedHasAnimations = false;
      if (sameSourceUrl) {
        // 严格按 build() 实际显示分支优先级截取当前在屏画面作为过渡帧，
        // 避免日常活体播放（_playerDoc 与 _snapshot 共存）时刷新先闪回旧预览快照；
        // 若连续 A->B->C 刷新时 B 尚未就绪，则沿用仍在显示的旧过渡帧 A。
        final scrollHoldActive =
            !oldWidget.autoPlay &&
            _scrollHoldSnapshot != null &&
            (_scrollFrozen || !_isPlaying);
        if (_userPlayOverride == false && _pausedSnapshot != null) {
          retainedImage = _pausedSnapshot!.clone();
        } else if (_ringFrameImage != null) {
          retainedImage = _ringFrameImage!.clone();
        } else if (scrollHoldActive) {
          retainedImage = _scrollHoldSnapshot!.clone();
        } else if (_playerDoc != null) {
          retainedDoc = _playerDoc;
          retainedRevision = _frameRevision;
          retainedAnimationSeconds = _currentAnimationSeconds;
          retainedHasAnimations = _hasAnimations || _playerTimeline != null;
          _playerDoc = null;
          _playerTimeline = null;
        } else if (_snapshot != null) {
          retainedImage = _snapshot!.clone();
        } else if (_transitionSnapshot != null) {
          retainedImage = _transitionSnapshot;
          _transitionSnapshot = null;
        } else if (_transitionPlayerDoc != null) {
          retainedDoc = _transitionPlayerDoc;
          retainedRevision = _transitionFrameRevision;
          retainedAnimationSeconds = _transitionAnimationSeconds;
          retainedHasAnimations = _transitionHasAnimations;
          _transitionPlayerDoc = null;
        }
      }
      _teardownSource();
      _clearTransitionFrame(immediate: false);
      _transitionSnapshot = retainedImage;
      _transitionPlayerDoc = retainedDoc;
      _transitionFrameRevision = retainedRevision;
      _transitionAnimationSeconds = retainedAnimationSeconds;
      _transitionHasAnimations = retainedHasAnimations;
      _initSource();
      if (_ringFrameImage != null ||
          _playerMounted ||
          _liveMounted ||
          _snapshot != null ||
          _SvgFirstFrameCache.isCaptureFailed(_cacheKey)) {
        _clearTransitionFrame(immediate: false);
      }
    } else if (oldWidget.autoPlay != widget.autoPlay ||
        oldWidget.inlineAutoPlay != widget.inlineAutoPlay) {
      _syncGlobalAutoPlaySubscription();
      if (!widget.autoPlay && widget.inlineAutoPlay == false && !_wantsPlay) {
        _handleAutoPlayDisabled();
      } else {
        _reconcilePlayback();
      }
    }
  }

  void _detachFrameRing() {
    _frameRing?.removeListener(_onRingUpdated);
    _frameRing = null;
    _ringImageNotifier.value = null;
    _ringFrameImage?.dispose();
    _ringFrameImage = null;
    _lastRingSlot = -1;
    _lastRingSlotExact = false;
    _bakingRingSlot = false;
  }

  void _clearTransitionFrame({required bool immediate}) {
    final oldImage = _transitionSnapshot;
    final oldDoc = _transitionPlayerDoc;
    _transitionSnapshot = null;
    _transitionPlayerDoc = null;
    _transitionFrameRevision = 0;
    _transitionAnimationSeconds = null;
    _transitionHasAnimations = false;
    if (oldImage == null && oldDoc == null) return;
    if (immediate) {
      oldImage?.dispose();
      oldDoc?.dispose();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        oldImage?.dispose();
        oldDoc?.dispose();
      });
    }
  }

  void _releaseLivePlayer() {
    _playerDoc?.dispose();
    _playerDoc = null;
    _playerTimeline = null;
  }

  void _clearPausedSnapshot() {
    _pausedSnapshot?.dispose();
    _pausedSnapshot = null;
  }

  void _clearScrollHoldSnapshot() {
    _scrollHoldEpoch++;
    _pendingScrollHoldRetry = false;
    _pendingScrollHoldReleasePlayer = false;
    _pendingScrollHoldIdleRelease = false;
    _scrollHoldSnapshot?.dispose();
    _scrollHoldSnapshot = null;
  }

  double get _currentAnimationSeconds =>
      (_playerTimeline != null
          ? _playerTimeline!.currentTime.inMicroseconds
          : _playClock.elapsed.inMicroseconds) /
      1000000.0;

  /// 按当前真实停顿时刻抓取单纹理位图，像素级承接活体停顿帧（绝不闪回首帧 `_snapshot`）：
  /// - 持续滚动冻结 >80ms：卸载 Impeller 活体矢量重绘，保留 DOM 以便停手秒续播；
  /// - 边缘让出活体租约：卸载矢量重绘并延后释放空闲 DOM；
  /// - 前台关闭全局自动播放：抓取当前帧并立即释放重型 DOM，后续任意滚动纹丝不动。
  Future<void> _captureScrollHoldSnapshot({
    required bool releasePlayerOnDone,
    bool scheduleIdleRelease = false,
  }) async {
    if (releasePlayerOnDone) _pendingScrollHoldReleasePlayer = true;
    if (scheduleIdleRelease) _pendingScrollHoldIdleRelease = true;
    if (_capturingScrollHold) {
      _pendingScrollHoldRetry = true;
      return;
    }
    _capturingScrollHold = true;
    _pendingScrollHoldRetry = false;
    final key = _cacheKey;
    final epoch = _scrollHoldEpoch;
    var gateHeld = false;
    var committed = false;
    ui.Picture? picture;
    ui.Image? img;
    try {
      await _SvgSnapshotBakeGate.acquire();
      gateHeld = true;
      if (!mounted || key != _cacheKey || epoch != _scrollHoldEpoch) {
        return;
      }
      if (!_scrollFrozen && _isPlaying && !_pendingScrollHoldReleasePlayer) {
        return;
      }
      final doc = _playerDoc;
      if (doc == null) return;
      if (_ringFrameImage != null) {
        if (_pendingScrollHoldReleasePlayer && !_wantsPlay) {
          committed = true;
          _pendingScrollHoldReleasePlayer = false;
          _pendingScrollHoldIdleRelease = false;
          _pendingScrollHoldRetry = false;
          setState(_releaseLivePlayer);
          _syncLeaseRegistration();
        }
        return;
      }
      final size = svgIntrinsicSize(doc);
      if (size.width <= 0 || size.height <= 0) return;

      final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
      final box = context.findRenderObject();
      final wantedDpr = box is RenderBox && box.hasSize && !box.size.isEmpty
          ? math.min(dpr, math.max(1.0, box.size.width / size.width * dpr))
          : dpr;
      final scale = _computeSnapshotScale(size, wantedDpr);
      if (!scale.isFinite || scale <= 0) return;
      final outW = math.max(
        1,
        math.min(_maxSnapshotSide.toInt(), (size.width * scale).round()),
      );
      final outH = math.max(
        1,
        math.min(_maxSnapshotSide.toInt(), (size.height * scale).round()),
      );

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder)..scale(scale);
      AnimatedSvgPainter(
        document: doc,
        hasAnimations: _hasAnimations,
        animationTime: _currentAnimationSeconds,
        clipToViewBox: true,
        renderExtension: FluxdoSvgRenderExtension.withoutSubtreeCache,
      ).paint(canvas, size);
      picture = recorder.endRecording();

      img = await picture.toImage(outW, outH);
      final beforeCommit = AnimatedSvgView.debugBeforeScrollHoldCommit;
      if (beforeCommit != null) {
        await beforeCommit();
      }
      final isCurrentRound =
          mounted && key == _cacheKey && epoch == _scrollHoldEpoch;
      final shouldReleaseNow =
          isCurrentRound && _pendingScrollHoldReleasePlayer && !_wantsPlay;
      final stillNeedsHold =
          isCurrentRound &&
          _ringFrameImage == null &&
          (shouldReleaseNow || _scrollFrozen || !_isPlaying);
      if (!stillNeedsHold) {
        return;
      }
      final shouldScheduleIdle =
          !shouldReleaseNow && _pendingScrollHoldIdleRelease && !_hasLiveLease;
      final captured = img;
      img = null;
      committed = true;
      _pendingScrollHoldReleasePlayer = false;
      _pendingScrollHoldIdleRelease = false;
      _pendingScrollHoldRetry = false;
      setState(() {
        _scrollHoldSnapshot?.dispose();
        _scrollHoldSnapshot = captured;
        if (shouldReleaseNow) {
          _releaseLivePlayer();
        }
      });
      if (shouldScheduleIdle) {
        _scheduleLivePlayerReleaseIfIdle();
      }
    } catch (_) {
      // 抓拍失败时保留原地定格的 DOM，绝不闪回首帧或灰框。
    } finally {
      img?.dispose();
      picture?.dispose();
      if (gateHeld) _SvgSnapshotBakeGate.release();
      _capturingScrollHold = false;
      final isSameRound =
          mounted && key == _cacheKey && epoch == _scrollHoldEpoch;
      if (isSameRound && !committed && !_pendingScrollHoldRetry) {
        _pendingScrollHoldReleasePlayer = false;
        _pendingScrollHoldIdleRelease = false;
      } else if (_pendingScrollHoldRetry && mounted) {
        final retryRelease = _pendingScrollHoldReleasePlayer;
        final retryIdle = _pendingScrollHoldIdleRelease;
        _pendingScrollHoldRetry = false;
        if (_playerMounted &&
            _ringFrameImage == null &&
            _scrollHoldSnapshot == null &&
            (retryRelease || retryIdle || _scrollFrozen || !_isPlaying)) {
          unawaited(
            _captureScrollHoldSnapshot(
              releasePlayerOnDone: retryRelease,
              scheduleIdleRelease: retryIdle,
            ),
          );
        } else if (_playerMounted &&
            retryRelease &&
            !_wantsPlay &&
            (_scrollHoldSnapshot != null || _ringFrameImage != null)) {
          _pendingScrollHoldReleasePlayer = false;
          _pendingScrollHoldIdleRelease = false;
          setState(_releaseLivePlayer);
        } else {
          _pendingScrollHoldReleasePlayer = false;
          _pendingScrollHoldIdleRelease = false;
        }
      }
    }
  }

  /// 用户手动暂停后长时间离屏：释放重型 DOM 前先按当前暂停时刻抓拍私有位图快照，
  /// 既节省离屏内存，又保证滚回视口时精确恢复用户暂停的那一帧而非退回共享预览帧。
  Future<void> _capturePausedSnapshotAndRelease() async {
    if (_capturingPausedSnapshot) return;
    _capturingPausedSnapshot = true;
    final key = _cacheKey;
    ui.Picture? picture;
    try {
      if (!mounted ||
          key != _cacheKey ||
          _visibleFraction >= 0.1 ||
          _isPlaying ||
          _userPlayOverride != false) {
        return;
      }
      final doc = _playerDoc;
      if (doc == null) return;
      final size = svgIntrinsicSize(doc);
      if (size.width <= 0 || size.height <= 0) return;

      final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
      final box = context.findRenderObject();
      final wantedDpr = box is RenderBox && box.hasSize && !box.size.isEmpty
          ? math.min(dpr, math.max(1.0, box.size.width / size.width * dpr))
          : dpr;
      final scale = _computeSnapshotScale(size, wantedDpr);
      if (!scale.isFinite || scale <= 0) return;
      final outW = math.max(
        1,
        math.min(_maxSnapshotSide.toInt(), (size.width * scale).round()),
      );
      final outH = math.max(
        1,
        math.min(_maxSnapshotSide.toInt(), (size.height * scale).round()),
      );

      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder)..scale(scale);
      AnimatedSvgPainter(
        document: doc,
        hasAnimations: _hasAnimations,
        animationTime: _currentAnimationSeconds,
        clipToViewBox: true,
        renderExtension: FluxdoSvgRenderExtension.withoutSubtreeCache,
      ).paint(canvas, size);
      picture = recorder.endRecording();

      final img = await picture.toImage(outW, outH);
      if (!mounted ||
          key != _cacheKey ||
          _visibleFraction >= 0.1 ||
          _isPlaying ||
          _userPlayOverride != false) {
        img.dispose();
        return;
      }
      setState(() {
        _pausedSnapshot?.dispose();
        _pausedSnapshot = img;
        _clearScrollHoldSnapshot();
        _releaseLivePlayer();
      });
    } catch (_) {
      // 抓拍失败时保留当前 DOM，避免丢失用户暂停画面。
    } finally {
      picture?.dispose();
      _capturingPausedSnapshot = false;
    }
  }

  void _teardownSource() {
    _InlineLiveSvgLeasePool.unregister(this);
    _stopPlaybackClock();
    _viewerLastTickMicros = 0;
    _viewerEmaSeekMicros = 0.0;
    _viewerEmaPaintMicros = 0.0;
    _SvgFirstFrameCache.releaseNotifier(_cacheKey, _onCacheBump);
    _SvgFirstFrameCache.resign(_cacheKey, _token);
    _waitNotifier = null;
    _armTimer?.cancel();
    _armTimer = null;
    _autoPlayTimer?.cancel();
    _autoPlayTimer = null;
    _offscreenReleaseTimer?.cancel();
    _offscreenReleaseTimer = null;
    _scrollHoldTimer?.cancel();
    _scrollHoldTimer = null;
    _playClock.reset();
    _releaseLivePlayer();
    _clearPausedSnapshot();
    _clearScrollHoldSnapshot();
    _capturingPausedSnapshot = false;
    _capturingScrollHold = false;
    _detachFrameRing();
    _snapshot?.dispose();
    _snapshot = null;
    _strippedSource = null;
    _digest = null;
    _controller = null;
    _liveMounted = false;
    _isPlaying = false;
    _pendingPlay = false;
    _mountingPlayer = false;
    _mountEpoch++;
    _hasAnimations = false;
    _hasKnownAnimationVerdict = false;
    _userPlayOverride = null;
    _electArmed = false;
    _offscreenRunning = false;
    _offscreenFailed = false;
    _liveSnapshotPending = false;
    _captureScheduled = false;
    _captureRetries = 0;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    DynamicContentSuspensionService.instance.removeListener(
      _onSuspensionChanged,
    );
    ScrollBusySignal.animationFrozenNotifier.removeListener(
      _onScrollFrozenChanged,
    );
    _autoPlayPrefSub?.close();
    _autoPlayPrefSub = null;
    widget.controller?._detach(this);
    if (widget.sourceUrl != null) {
      AnimatedSvgPlaybackRegistry._unregister(widget.sourceUrl!, this);
    }
    _teardownSource();
    _clearTransitionFrame(immediate: true);
    _viewerTicker?.dispose();
    _viewerTicker = null;
    _ringImageNotifier.dispose();
    _frameBump.dispose();
    super.dispose();
  }

  Future<void> _runOffscreenPipeline() async {
    if (_offscreenRunning) return;
    _offscreenRunning = true;
    final key = _cacheKey;
    SvgDocument? parsedDocument;
    try {
      final (doc, animations) = await AnimatedSvgDocumentCache.load(
        widget.svgSource,
        preview: true,
      );
      parsedDocument = doc;
      if (AnimatedSvgView.debugForceOffscreenFailure) {
        throw StateError('forced offscreen failure');
      }
      final hasAnims = animations.isNotEmpty;
      if (!mounted || key != _cacheKey || _snapshot != null || _liveMounted) {
        return;
      }
      _hasAnimations = hasAnims;
      _hasKnownAnimationVerdict = true;
      resolveSvgTextChunks(doc);

      var guard = 0;
      while (mounted &&
          guard++ < 8 &&
          Scrollable.recommendDeferredLoadingForContext(context)) {
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
      if (!mounted ||
          key != _cacheKey ||
          _snapshot != null ||
          _liveMounted ||
          (!widget.autoPlay && ScrollBusySignal.isAnimationFrozen)) {
        if (mounted &&
            key == _cacheKey &&
            !widget.autoPlay &&
            ScrollBusySignal.isAnimationFrozen) {
          _electArmed = false;
        }
        return;
      }

      var gateHeld = false;
      try {
        await _SvgSnapshotBakeGate.acquire();
        gateHeld = true;
        if (!mounted ||
            key != _cacheKey ||
            _snapshot != null ||
            _liveMounted ||
            (!widget.autoPlay && ScrollBusySignal.isAnimationFrozen)) {
          if (mounted &&
              key == _cacheKey &&
              !widget.autoPlay &&
              ScrollBusySignal.isAnimationFrozen) {
            _electArmed = false;
          }
          return;
        }

        final size = svgIntrinsicSize(doc);
        if (size.width <= 0 || size.height <= 0) {
          throw StateError('invalid intrinsic size');
        }
        final dpr = MediaQuery.of(context).devicePixelRatio;
        final box = context.findRenderObject();
        final wantedDpr = box is RenderBox && box.hasSize
            ? math.min(dpr, math.max(1.0, box.size.width / size.width * dpr))
            : dpr;
        final scale = _computeSnapshotScale(size, wantedDpr);
        if (!scale.isFinite || scale <= 0) {
          throw StateError('invalid snapshot scale');
        }
        final outW = math.max(
          1,
          math.min(_maxSnapshotSide.toInt(), (size.width * scale).round()),
        );
        final outH = math.max(
          1,
          math.min(_maxSnapshotSide.toInt(), (size.height * scale).round()),
        );
        final previewTime = svgPreviewTime(animations);
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder)..scale(scale);
        AnimatedSvgPainter(
          document: doc,
          hasAnimations: hasAnims,
          animationTime: previewTime.inMicroseconds / 1000000.0,
          clipToViewBox: true,
          // 单次离屏截帧无需建子树 Picture 缓存
          renderExtension: FluxdoSvgRenderExtension.withoutSubtreeCache,
        ).paint(canvas, size);
        final picture = recorder.endRecording();
        final startGen = _SvgFirstFrameCache.generation;
        try {
          final master = await picture.toImage(outW, outH);
          if (!mounted ||
              key != _cacheKey ||
              startGen != _SvgFirstFrameCache.generation) {
            master.dispose();
            return;
          }
          _SvgFirstFrameCache.put(key, master, hasAnimations: hasAnims);
          unawaited(_persistSnapshot(master.clone(), hasAnimations: hasAnims));
        } finally {
          picture.dispose();
        }
      } finally {
        if (gateHeld) _SvgSnapshotBakeGate.release();
      }
    } catch (_) {
      if (mounted && key == _cacheKey) {
        setState(() => _offscreenFailed = true);
      }
    } finally {
      parsedDocument?.dispose();
      _SvgFirstFrameCache.resign(key, _token);
      if (key == _cacheKey) _offscreenRunning = false;
    }
  }

  /// 活体播放器挂载就绪后，安排在空闲帧尾用已解析 DOM 抓拍 1 张共享位图快照写入
  /// [_SvgFirstFrameCache]：既供滚动冻结瞬间降维切 `RawImage`，也让列表滑回重建第 0 帧秒开。
  void _scheduleLiveSnapshotBake(int key, Duration previewTime) {
    if (_liveSnapshotPending ||
        _snapshot != null ||
        (!widget.autoPlay && ScrollBusySignal.isAnimationFrozen) ||
        _SvgFirstFrameCache.peek(key) != null) {
      return;
    }
    if (!_SvgFirstFrameCache.tryElect(key, _token)) return;
    _liveSnapshotPending = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      unawaited(_bakeLiveSnapshot(key, previewTime));
    });
  }

  Future<void> _bakeLiveSnapshot(int key, Duration previewTime) async {
    var gateHeld = false;
    ui.Picture? picture;
    try {
      if (!mounted ||
          key != _cacheKey ||
          _snapshot != null ||
          (!widget.autoPlay && ScrollBusySignal.isAnimationFrozen) ||
          _SvgFirstFrameCache.peek(key) != null) {
        return;
      }
      await _SvgSnapshotBakeGate.acquire();
      gateHeld = true;
      if (!mounted ||
          key != _cacheKey ||
          _snapshot != null ||
          (!widget.autoPlay && ScrollBusySignal.isAnimationFrozen) ||
          _SvgFirstFrameCache.peek(key) != null) {
        return;
      }
      final doc = _playerDoc;
      final timeline = _playerTimeline;
      if (doc == null) return;

      final size = svgIntrinsicSize(doc);
      if (size.width <= 0 || size.height <= 0) return;

      final dpr = MediaQuery.maybeDevicePixelRatioOf(context) ?? 1.0;
      final box = context.findRenderObject();
      final wantedDpr = box is RenderBox && box.hasSize && !box.size.isEmpty
          ? math.min(dpr, math.max(1.0, box.size.width / size.width * dpr))
          : dpr;
      final scale = _computeSnapshotScale(size, wantedDpr);
      if (!scale.isFinite || scale <= 0) return;
      final outW = math.max(
        1,
        math.min(_maxSnapshotSide.toInt(), (size.width * scale).round()),
      );
      final outH = math.max(
        1,
        math.min(_maxSnapshotSide.toInt(), (size.height * scale).round()),
      );

      // 活体刚挂载后 _playClock 可能已前进数毫秒，仍在开场窗口且无时序依赖时临时 seek 到
      // previewTime 录完不可变 Picture 再还原，避免淡入/延迟显现动画把空白开场帧存为快照。
      final restoreElapsed = _playClock.elapsed;
      final hasTimingDeps =
          timeline != null &&
          timeline.animations.any(
            (a) => a.beginConditions.isNotEmpty || a.endConditions.isNotEmpty,
          );
      final usePreview =
          timeline != null &&
          !hasTimingDeps &&
          previewTime > Duration.zero &&
          restoreElapsed < previewTime &&
          restoreElapsed <= const Duration(milliseconds: 300);
      final sampleTime = usePreview ? previewTime : restoreElapsed;
      if (usePreview) {
        timeline.seek(previewTime);
      }

      try {
        final recorder = ui.PictureRecorder();
        final canvas = ui.Canvas(recorder)..scale(scale);
        AnimatedSvgPainter(
          document: doc,
          hasAnimations: _hasAnimations,
          animationTime: sampleTime.inMicroseconds / 1000000.0,
          clipToViewBox: true,
          renderExtension: FluxdoSvgRenderExtension.withoutSubtreeCache,
        ).paint(canvas, size);
        picture = recorder.endRecording();
      } finally {
        if (usePreview) {
          timeline.seek(restoreElapsed);
        }
      }

      final startGen = _SvgFirstFrameCache.generation;
      final hasAnims = _hasAnimations;
      final allowDisk = widget.cacheToDisk;
      final master = await picture.toImage(outW, outH);
      if (startGen != _SvgFirstFrameCache.generation ||
          _SvgFirstFrameCache.peek(key) != null) {
        master.dispose();
        return;
      }
      final selfClone = mounted && key == _cacheKey && _snapshot == null
          ? master.clone()
          : null;
      final diskClone = mounted && key == _cacheKey && allowDisk
          ? master.clone()
          : null;
      _SvgFirstFrameCache.put(key, master, hasAnimations: hasAnims);
      if (selfClone != null) {
        if (mounted && key == _cacheKey && _snapshot == null) {
          _snapshot = selfClone;
          _releaseSnapshotWaiter();
          // 仅在尚未挂载活体/定格帧时刷新切入共享首帧快照，绝不把正在定格或播放的活体闪回首帧。
          if (!_playerMounted && _scrollHoldSnapshot == null) {
            setState(() {});
          }
        } else {
          selfClone.dispose();
        }
      }
      if (diskClone != null) {
        unawaited(_persistSnapshot(diskClone, hasAnimations: hasAnims));
      }
    } catch (_) {
      // 活体播放器正常可用，快照失败仅归还选举权，不广播截帧失败。
    } finally {
      picture?.dispose();
      if (gateHeld) _SvgSnapshotBakeGate.release();
      _SvgFirstFrameCache.resign(key, _token);
      if (key == _cacheKey) {
        _liveSnapshotPending = false;
      }
    }
  }

  static const double _maxSnapshotSide = 2048.0;

  /// 两条截帧路径（离屏首帧 & 活体回退）共用的比例计算：
  /// 严格限制输出长边不超过 [_maxSnapshotSide]（不设固定下限），且比例不超过 `min(dpr, 3.0)`，
  /// 保证绘制缩放与输出像素尺寸一致、超大图不突破内存预算也不发生裁切。
  static double _computeSnapshotScale(Size size, double dpr) {
    final longest = size.longestSide;
    if (!longest.isFinite || longest <= 0) return 0.0;
    final clampedDpr = dpr.isFinite && dpr > 0 ? math.min(dpr, 3.0) : 1.0;
    return math.min(clampedDpr, _maxSnapshotSide / longest);
  }

  void _scheduleCapture() {
    if (_captureScheduled) return;
    _captureScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      unawaited(_capture());
    });
    // 静止页面不会主动产帧；显式请求一帧确保截帧重试能够持续推进直至成功或耗尽广播。
    SchedulerBinding.instance.scheduleFrame();
  }

  Future<void> _capture() async {
    if (!mounted || _snapshot != null) return;
    if (!widget.autoPlay && ScrollBusySignal.isAnimationFrozen) {
      // 滚动冻结期间推迟回退截图，停手解冻后由 _onScrollFrozenChanged 重新触发。
      AnimatedSvgView.debugCaptureFrozenDeferrals++;
      return;
    }
    final key = _cacheKey;
    var gateHeld = false;
    try {
      await _SvgSnapshotBakeGate.acquire();
      gateHeld = true;
      if (!mounted || key != _cacheKey || _snapshot != null) return;
      if (!widget.autoPlay && ScrollBusySignal.isAnimationFrozen) {
        AnimatedSvgView.debugCaptureFrozenDeferrals++;
        return;
      }

      final boundary =
          _boundaryKey.currentContext?.findRenderObject()
              as RenderRepaintBoundary?;
      var needsPaint = false;
      assert(() {
        needsPaint = boundary?.debugNeedsPaint ?? true;
        return true;
      }());
      if (boundary == null || boundary.size.isEmpty || needsPaint) {
        if (_captureRetries++ < 5) {
          _scheduleCapture();
        } else {
          // 截帧重试耗尽：向同源全部实例广播终止状态，撤下旧过渡层并显示新版活体。
          _SvgFirstFrameCache.markCaptureFailed(key, _token);
          if (_transitionSnapshot != null || _transitionPlayerDoc != null) {
            _clearTransitionFrame(immediate: false);
          }
          setState(() {});
        }
        return;
      }

      final dpr = MediaQuery.of(context).devicePixelRatio;
      final ratio = _computeSnapshotScale(boundary.size, dpr);
      if (!ratio.isFinite || ratio <= 0) {
        _SvgFirstFrameCache.markCaptureFailed(key, _token);
        if (_transitionSnapshot != null || _transitionPlayerDoc != null) {
          _clearTransitionFrame(immediate: false);
        }
        setState(() {});
        return;
      }
      final startGen = _SvgFirstFrameCache.generation;
      final hasAnims = _hasAnimations;
      final allowDisk = widget.cacheToDisk;
      final master = await boundary.toImage(pixelRatio: ratio);
      if (!mounted ||
          key != _cacheKey ||
          startGen != _SvgFirstFrameCache.generation) {
        master.dispose();
        _SvgFirstFrameCache.resign(key, _token);
        return;
      }
      // 先克隆两份备用句柄，避免 put() 同步触发 _onCacheBump() 写入 _snapshot 后再次覆写泄漏。
      final selfClone = master.clone();
      final diskClone = allowDisk ? master.clone() : null;
      final hadTransition =
          _transitionSnapshot != null || _transitionPlayerDoc != null;
      AnimatedSvgView.debugCaptureExecutions++;
      _SvgFirstFrameCache.put(key, master, hasAnimations: hasAnims);
      if (mounted && key == _cacheKey) {
        if (hadTransition) {
          _clearTransitionFrame(immediate: false);
        }
        _releaseSnapshotWaiter();
        if (_snapshot == null) {
          if (!_liveMounted || hadTransition) {
            setState(() => _snapshot = selfClone);
          } else {
            _snapshot = selfClone;
          }
        } else {
          // _onCacheBump() 已同步克隆接管 _snapshot，立即释放冗余句柄保持单一所有权。
          selfClone.dispose();
          if (hadTransition) {
            setState(() {});
          }
        }
      } else {
        selfClone.dispose();
      }
      if (diskClone != null) {
        unawaited(_persistSnapshot(diskClone, hasAnimations: hasAnims));
      }
    } catch (_) {
      // 截帧失败时广播终止状态，让自身及同源等待实例一并撤下旧过渡层并露出新版活体。
      _SvgFirstFrameCache.markCaptureFailed(key, _token);
      if (mounted && key == _cacheKey) {
        if (_transitionSnapshot != null || _transitionPlayerDoc != null) {
          _clearTransitionFrame(immediate: false);
        }
        setState(() {});
      }
    } finally {
      if (gateHeld) _SvgSnapshotBakeGate.release();
    }
  }

  Future<void> _persistSnapshot(
    ui.Image img, {
    required bool hasAnimations,
  }) async {
    if (!widget.cacheToDisk) {
      img.dispose();
      return;
    }
    final String digest;
    try {
      digest = _digest ??= await _computeDigest();
    } catch (_) {
      img.dispose();
      return;
    }
    await _SvgFirstFrameCache.saveToDisk(
      digest,
      img,
      hasAnimations: hasAnimations,
    );
  }

  // ---- 播放调度、帧环共享与时钟控制 ----

  double _computeFocusPriority() {
    if (widget.autoPlay) return 1.0;
    if (!mounted) return 0.0;
    final renderObj = context.findRenderObject();
    if (renderObj is! RenderBox || !renderObj.hasSize || !renderObj.attached) {
      return _visibleFraction.clamp(0.0, 1.0);
    }
    final media = MediaQuery.maybeOf(context);
    final viewportHeight = media?.size.height ?? 800.0;
    if (viewportHeight <= 0) return _visibleFraction.clamp(0.0, 1.0);

    final centerY = renderObj
        .localToGlobal(renderObj.size.center(Offset.zero))
        .dy;
    final distRatio = ((centerY - viewportHeight * 0.5).abs() /
            (viewportHeight * 0.65))
        .clamp(0.0, 1.0);
    final centerWeight = 1.0 - distRatio;
    return (centerWeight * 0.7 + _visibleFraction * 0.3).clamp(0.0, 1.0);
  }

  int _currentInlineMaxFps() {
    final ring = _frameRing;
    if (ring != null && !ring.isDisposed) {
      return ring.spec.sampleFps;
    }
    return _playerTimeline?.currentMotionDemand.inlineFps ??
        SvgMotionDemand.medium.inlineFps;
  }

  void _onPainterCostMeasured(int paintMicros) {
    if (widget.autoPlay) {
      final clamped = paintMicros.clamp(50, 100000).toDouble();
      _viewerEmaPaintMicros = _viewerEmaPaintMicros <= 0
          ? clamped
          : (_viewerEmaPaintMicros * 0.7 + clamped * 0.3);
      return;
    }
    SignatureFrameScheduler.instance.reportPaintCost(
      _schedulerOwner,
      paintMicros,
    );
  }

  void _onViewerVsyncTick(Duration elapsed) {
    if (!mounted || !_isPlaying || !widget.autoPlay) {
      _viewerTicker?.stop();
      return;
    }

    final ring = _frameRing;
    final demandFps = (ring != null && !ring.isDisposed)
        ? ring.spec.sampleFps.toDouble()
        : (_playerTimeline?.currentMotionDemand.viewerFps ?? _viewerFallbackFps)
              .toDouble();

    // 若实测单帧耗时明显吃紧（超过目标帧周期 70%），向下吸附为 60Hz 整数分频，避免积压卡顿。
    final estCostMicros = _viewerEmaSeekMicros + _viewerEmaPaintMicros;
    final effectiveFps = estCostMicros > 500
        ? SignatureFrameScheduler.snapToVsyncFps(
            math.min(
              demandFps,
              0.70 * Duration.microsecondsPerSecond / estCostMicros,
            ),
          )
        : SignatureFrameScheduler.snapToVsyncFps(demandFps);

    final intervalMicros = (Duration.microsecondsPerSecond / effectiveFps)
        .round();
    final elapsedMicros = elapsed.inMicroseconds;
    if (_viewerLastTickMicros > 0 &&
        elapsedMicros - _viewerLastTickMicros <
            intervalMicros - _viewerVsyncSlackMicros) {
      return;
    }
    _viewerLastTickMicros = elapsedMicros;

    final sw = Stopwatch()..start();
    _tickPlayer();
    sw.stop();
    final seekSample = sw.elapsedMicroseconds.clamp(50, 100000).toDouble();
    _viewerEmaSeekMicros = _viewerEmaSeekMicros <= 0
        ? seekSample
        : (_viewerEmaSeekMicros * 0.7 + seekSample * 0.3);
  }

  void _startPlaybackClock() {
    _viewerTicker?.stop();
    _viewerLastTickMicros = 0;
    SignatureFrameScheduler.instance.unsubscribe(_schedulerOwner);

    if (widget.autoPlay || !ScrollBusySignal.isAnimationFrozen) {
      _playClock.start();
    }

    if (widget.autoPlay) {
      _viewerTicker ??= Ticker(
        _onViewerVsyncTick,
        debugLabel: 'AnimatedSvgViewer',
      );
      if (!_viewerTicker!.isActive) {
        _viewerTicker!.start();
      }
      return;
    }

    final usingRing = _frameRing != null && !_frameRing!.isDisposed;
    SignatureFrameScheduler.instance.subscribe(
      owner: _schedulerOwner,
      onFrame: _onScheduledFrame,
      priorityProvider: _computeFocusPriority,
      maxFpsProvider: _currentInlineMaxFps,
      refreshRateProvider: _currentViewRefreshRate,
      freezeOnScroll: true,
      budgetManaged: true,
      respectAdaptiveTier: _adaptiveFrameRate,
      initialCostMicros: usingRing && _frameRing!.isComplete ? 150 : 600,
    );
  }

  double? _currentViewRefreshRate() {
    if (!mounted) return null;
    final rate = View.maybeOf(context)?.display.refreshRate;
    return (rate != null && rate.isFinite && rate >= 55.0) ? rate : null;
  }

  void _stopPlaybackClock() {
    _viewerTicker?.stop();
    _viewerLastTickMicros = 0;
    SignatureFrameScheduler.instance.unsubscribe(_schedulerOwner);
    _playClock.stop();
  }

  void _onScheduledFrame(int _) {
    if (!mounted || !_isPlaying) {
      SignatureFrameScheduler.instance.unsubscribe(_schedulerOwner);
      return;
    }
    if (ScrollBusySignal.isAnimationFrozen ||
        Scrollable.recommendDeferredLoadingForContext(context)) {
      return;
    }
    _tickPlayer();
  }

  void _handleFrameRingDisposed() {
    final ring = _frameRing;
    if (ring == null || !ring.isDisposed) return;
    // 脱离前保留当前正在显示的最后有效帧作快照兜底，防止淘汰瞬间闪白/退回灰框。
    if (_snapshot == null && _ringFrameImage != null) {
      _snapshot = _ringFrameImage!.clone();
    }
    final hadPlayer = _playerDoc != null && _playerTimeline != null;
    if (!hadPlayer) {
      _stopPlaybackClock();
    } else {
      // 退回 DOM 绘制前将时间轴对齐到当前真实播放进度，避免曾后台补烤非当前槽位造成画面闪跳。
      _playerTimeline!.seek(_playClock.elapsed);
      _frameRevision++;
    }
    if (mounted) {
      setState(() {
        _detachFrameRing();
        if (!hadPlayer) _isPlaying = false;
      });
    } else {
      _detachFrameRing();
      if (!hadPlayer) _isPlaying = false;
    }
    if (!hadPlayer) {
      widget.controller?._notifyStateChanged();
      if (mounted) {
        // 先脱离失效帧环，再重新参选活体租约并按当前条件重挂播放，
        // 避免完整帧环阶段曾退出租约池导致淘汰后永久停播。
        _reconcilePlayback();
      }
    } else {
      _syncLeaseRegistration();
    }
  }

  void _tickPlayer() {
    // 1. 短循环小尺寸共享帧环路径（零重复路径绘制，同屏多实例零成本共享）
    final ring = _frameRing;
    if (ring != null) {
      if (!ring.isDisposed) {
        _tickFrameRing(ring);
        return;
      }
      _handleFrameRingDisposed();
      if (_playerDoc == null || _playerTimeline == null) {
        return;
      }
    }

    // 2. 自持矢量播放器路径（底层内核优化 + 静止帧跳过）
    final timeline = _playerTimeline;
    final doc = _playerDoc;
    if (timeline == null || doc == null) {
      _controller?.seek(_playClock.elapsed);
      return;
    }

    final changed = timeline.seekAndDetectChange(_playClock.elapsed);
    if (changed) {
      _frameRevision++;
      _frameBump.bump();
    }

    // 全部有限动画播完停驻终态：退订调度器并释放活体租约让给其他可见动画，同时保留终态画面。
    if (timeline.isSettled) {
      if (_userPlayOverride == true) {
        _userPlayOverride = null;
      }
      _stopPlaybackClock();
      if (mounted) {
        setState(() => _isPlaying = false);
      } else {
        _isPlaying = false;
      }
      _syncLeaseRegistration();
      widget.controller?._notifyStateChanged();
    }
  }

  void _tickFrameRing(SvgFrameRingEntry ring) {
    final slot = ring.spec.slotForElapsed(_playClock.elapsed);
    if (slot == _lastRingSlot && _lastRingSlotExact && _ringFrameImage != null) {
      if (ring.isComplete) {
        if (_playerDoc != null) {
          _releaseDomAfterRingComplete(ring);
        }
        return;
      }
      _tryBakeNextMissingRingSlot(ring, slot + 1);
      return;
    }
    final cachedFrame = ring.cloneFrame(slot);
    if (cachedFrame != null) {
      _lastRingSlot = slot;
      _lastRingSlotExact = true;
      _replaceRingFrame(cachedFrame);
      if (ring.isComplete && _playerDoc != null) {
        // 整套帧环烤制完毕，立刻释放沉重的 DOM 树并让出重型活体租约！
        _releaseDomAfterRingComplete(ring);
      } else if (!ring.isComplete) {
        // 当前槽位已命中缓存但整环仍有缺失槽位（例如降档/丢帧步长与周期共振跳槽）：
        // 利用空闲拍后台补烤下一个缺失槽，确保整环确定性烤满并释放重型 DOM。
        _tryBakeNextMissingRingSlot(ring, slot + 1);
      }
      return;
    }
    // 槽位尚未烤好：申请单次渐进录制（同一槽位多实例不重复录制）
    if (!_bakingRingSlot &&
        _playerDoc != null &&
        _playerTimeline != null &&
        ring.tryClaimBake(slot)) {
      unawaited(_bakeRingSlot(ring, slot));
    }
  }

  void _tryBakeNextMissingRingSlot(SvgFrameRingEntry ring, int startSlot) {
    if (_bakingRingSlot || _playerDoc == null || _playerTimeline == null) {
      return;
    }
    final missingSlot = ring.tryClaimNextMissingBake(startSlot);
    if (missingSlot >= 0) {
      unawaited(_bakeRingSlot(ring, missingSlot));
    }
  }

  /// 共享帧环全部槽位烤制完成时释放沉重 DOM；
  /// 若当前实例处于手动暂停且尚未锁定暂停位图（例如在首个帧环位图就绪前即暂停），
  /// 必须先按暂停时刻从完整帧环中提取对应暂停帧锁入 `_pausedSnapshot` 再释放 DOM，避免退回占位。
  void _releaseDomAfterRingComplete(SvgFrameRingEntry ring) {
    if (_playerDoc == null) return;
    if (_userPlayOverride == false && _pausedSnapshot == null) {
      final pausedSlot = ring.spec.slotForElapsed(_playClock.elapsed);
      final pausedFrame = ring.cloneFrame(pausedSlot);
      if (pausedFrame == null) return;
      if (mounted) {
        setState(() {
          _pausedSnapshot = pausedFrame;
          _releaseLivePlayer();
        });
      } else {
        pausedFrame.dispose();
        _releaseLivePlayer();
      }
      _syncLeaseRegistration();
      return;
    }
    _releaseLivePlayer();
    _syncLeaseRegistration();
  }

  Future<void> _bakeRingSlot(SvgFrameRingEntry ring, int slot) async {
    if (_bakingRingSlot || !mounted) {
      ring.releaseBakeClaim(slot);
      return;
    }
    _bakingRingSlot = true;
    final doc = _playerDoc;
    final timeline = _playerTimeline;
    if (doc == null || timeline == null) {
      _bakingRingSlot = false;
      ring.releaseBakeClaim(slot);
      return;
    }

    ui.Picture? picture;
    ui.Image? img;
    try {
      final intrinsic = svgIntrinsicSize(doc);
      if (intrinsic.width <= 0 || intrinsic.height <= 0) {
        ring.releaseBakeClaim(slot);
        return;
      }
      final slotTime = ring.spec.timeForSlot(slot);
      timeline.seek(slotTime);

      final scaleX = ring.spec.pixelWidth / intrinsic.width;
      final scaleY = ring.spec.pixelHeight / intrinsic.height;
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder)..scale(scaleX, scaleY);
      AnimatedSvgPainter(
        document: doc,
        hasAnimations: true,
        animationTime: slotTime.inMicroseconds / 1000000.0,
        clipToViewBox: true,
        renderExtension: FluxdoSvgRenderExtension.instance,
      ).paint(canvas, intrinsic);
      picture = recorder.endRecording();

      img = await picture.toImage(
        ring.spec.pixelWidth,
        ring.spec.pixelHeight,
      );
      final beforeCommit = AnimatedSvgView.debugBeforeRingCommit;
      if (beforeCommit != null) {
        await beforeCommit(slot);
      }
      final committed = img;
      img = null;
      // 统一交由 commitFrame 同步通知的 _onRingUpdated 按当前播放时刻选帧与释放 DOM，
      // 绝不按发起烤制时的旧 slot 覆写画面，防止晚到的异步烤帧把画面拨回旧槽位。
      ring.commitFrame(slot, committed);
    } catch (_) {
      ring.releaseBakeClaim(slot);
    } finally {
      img?.dispose();
      picture?.dispose();
      _bakingRingSlot = false;
    }
  }

  void _onRingUpdated() {
    if (!mounted) return;
    final ring = _frameRing;
    if (ring == null) return;
    if (ring.isDisposed) {
      _handleFrameRingDisposed();
      return;
    }
    if (_userPlayOverride != false &&
        !_scrollFrozen &&
        (_isPlaying || (_wantsPlay && _ringFrameImage == null))) {
      final currentSlot = ring.spec.slotForElapsed(_playClock.elapsed);
      final exactFrame = ring.cloneFrame(currentSlot);
      if (exactFrame != null) {
        if (_ringFrameImage == null ||
            _lastRingSlot != currentSlot ||
            !_lastRingSlotExact) {
          _lastRingSlot = currentSlot;
          _lastRingSlotExact = true;
          _replaceRingFrame(exactFrame);
        } else {
          exactFrame.dispose();
        }
      } else if (_ringFrameImage == null) {
        // 尚无任何帧环画面时允许就近补帧，避免首帧空白；已有画面时绝不因他槽就绪倒拨画面。
        final nearest = ring.cloneNearestFrame(currentSlot);
        if (nearest != null) {
          _lastRingSlot = currentSlot;
          _lastRingSlotExact = false;
          _replaceRingFrame(nearest);
        }
      }
    }
    if (ring.isComplete && _playerDoc != null) {
      _releaseDomAfterRingComplete(ring);
    }
  }

  void _replaceRingFrame(ui.Image next) {
    final old = _ringFrameImage;
    final wasNull = old == null;
    _ringFrameImage = next;
    // 先把局部 notifier 切到新帧，再释放旧帧；仅首次切入帧环分支时触发整组件 setState。
    _ringImageNotifier.value = next;
    old?.dispose();
    if (wasNull && mounted) {
      setState(() {});
    }
  }

  (int pixelW, int pixelH)? _computeFrameRingPixels({
    required double intrinsicWidth,
    required double intrinsicHeight,
  }) {
    if (!mounted || intrinsicWidth <= 0 || intrinsicHeight <= 0) return null;
    final dpr = MediaQuery.maybeOf(context)?.devicePixelRatio ?? 1.0;
    final box = context.findRenderObject();
    double logicalW;
    double logicalH;
    if (box is RenderBox && box.hasSize && !box.size.isEmpty) {
      logicalW = box.size.width;
      logicalH = box.size.height;
    } else if (_naturalWidth != null && _naturalHeight != null) {
      logicalW = _naturalWidth!;
      logicalH = _naturalHeight!;
    } else {
      logicalW = intrinsicWidth;
      logicalH = intrinsicHeight;
    }

    // 仅将宽度按 16px 分桶（提升多实例共享命中率），高度严格按固有宽高比推导，
    // 绝不对宽、高各自独立取整导致画面被拉伸/压扁变形。
    final intrinsicAspect = intrinsicWidth / intrinsicHeight;
    var fittedLogicalW = logicalW > 0 ? logicalW : intrinsicWidth;
    if (logicalH > 0) {
      final widthFromHeight = logicalH * intrinsicAspect;
      if (widthFromHeight < fittedLogicalW) {
        fittedLogicalW = widthFromHeight;
      }
    }
    final rawPixelW = (fittedLogicalW * dpr).round().clamp(16, 2048);
    final pixelW = ((rawPixelW + 15) ~/ 16) * 16;
    final pixelH = (pixelW / intrinsicAspect).round().clamp(1, 2048);
    return (pixelW, pixelH);
  }

  /// 无需解析 DOM 或争夺活体租约：若同内容同物理尺寸桶的完整共享帧环已就绪，直接绑定并释放租约。
  bool _tryAttachCompletedFrameRingFromCache() {
    if (widget.autoPlay || !mounted || _frameRing != null) return false;
    final intrinsicW = _naturalWidth ?? _aspect;
    final intrinsicH = _naturalHeight ?? 1.0;
    final pixels = _computeFrameRingPixels(
      intrinsicWidth: intrinsicW,
      intrinsicHeight: intrinsicH,
    );
    if (pixels == null) return false;
    final (pixelW, pixelH) = pixels;
    final ringKey = SvgFrameRingCache.keyFor(_cacheKey, pixelW, pixelH);
    final ring = SvgFrameRingCache.peekComplete(ringKey);
    if (ring == null) return false;

    _detachFrameRing();
    _frameRing = ring..addListener(_onRingUpdated);
    final targetSlot = ring.spec.slotForElapsed(_playClock.elapsed);
    final exactFirst = ring.cloneFrame(targetSlot);
    final first = exactFirst ?? ring.cloneNearestFrame(targetSlot);
    if (first != null) {
      _ringFrameImage = first;
      _ringImageNotifier.value = first;
      _lastRingSlot = targetSlot;
      _lastRingSlotExact = exactFirst != null;
    }
    _hasAnimations = true;
    _hasKnownAnimationVerdict = true;
    _releaseSnapshotWaiter();
    _clearScrollHoldSnapshot();
    _releaseLivePlayer();
    _syncLeaseRegistration();
    if (mounted) {
      setState(() {});
    }
    return true;
  }

  void _tryAttachFrameRing(SvgDocument doc, List<SmilAnimation> anims) {
    if (widget.autoPlay || !mounted) return;
    final intrinsic = svgIntrinsicSize(doc);
    final pixels = _computeFrameRingPixels(
      intrinsicWidth: intrinsic.width,
      intrinsicHeight: intrinsic.height,
    );
    if (pixels == null) return;
    final (pixelW, pixelH) = pixels;

    final spec = SvgFrameRingSpec.tryCreate(
      animations: anims,
      pixelWidth: pixelW,
      pixelHeight: pixelH,
    );
    if (spec == null) return;

    final ringKey = SvgFrameRingCache.keyFor(_cacheKey, pixelW, pixelH);
    final ring = SvgFrameRingCache.obtain(ringKey, spec);
    _detachFrameRing();
    _frameRing = ring..addListener(_onRingUpdated);
    final targetSlot = ring.spec.slotForElapsed(_playClock.elapsed);
    final exactFirst = ring.cloneFrame(targetSlot);
    final first = exactFirst ?? ring.cloneNearestFrame(targetSlot);
    if (first != null) {
      _ringFrameImage = first;
      _ringImageNotifier.value = first;
      _lastRingSlot = targetSlot;
      _lastRingSlotExact = exactFirst != null;
    }
    if (ring.isComplete) {
      // 共享帧环已被同屏其他实例完全烤好：当前实例直接释放 DOM！
      _releaseLivePlayer();
    }
  }

  Future<void> _mountPlayer() async {
    final key = _cacheKey;
    final mountEpoch = ++_mountEpoch;
    AnimatedSvgView.debugMountPlayerStarts++;
    try {
      final (doc, anims) = await AnimatedSvgDocumentCache.load(
        widget.svgSource,
      );
      if (!mounted || key != _cacheKey || mountEpoch != _mountEpoch) {
        doc.dispose();
        if (mountEpoch != _mountEpoch) {
          AnimatedSvgView.debugDiscardedStaleMountCount++;
        }
        return;
      }
      _mountingPlayer = false;
      resolveSvgTextChunks(doc);
      _releaseLivePlayer();
      _playerDoc = doc;
      _playerTimeline = SvgAnimationTimeline(
        animations: anims,
        rootNode: doc.root,
      );
      _playerTimeline!.seekAndDetectChange(_playClock.elapsed);
      _frameRevision++;

      final hasAnims = anims.isNotEmpty;
      _hasAnimations = hasAnims;
      _hasKnownAnimationVerdict = true;

      if (hasAnims) {
        _tryAttachFrameRing(doc, anims);
      }
      _syncLeaseRegistration();

      final shouldPlay = hasAnims && _canRunPlaybackNow;
      final releaseRedundantDom =
          !shouldPlay && !_wantsPlay && _ringFrameImage != null;
      setState(() {
        _pendingPlay = false;
        _isPlaying = shouldPlay;
        if (shouldPlay) {
          _clearPausedSnapshot();
          _clearScrollHoldSnapshot();
        } else if (releaseRedundantDom) {
          _releaseLivePlayer();
        }
      });
      if (releaseRedundantDom) {
        _syncLeaseRegistration();
      }
      if (shouldPlay) {
        _startPlaybackClock();
        // 立刻触发首帧帧环烤制（若启用了共享帧环且当前未处于滚动冻结）
        if (_frameRing != null &&
            !_frameRing!.isComplete &&
            (widget.autoPlay || !ScrollBusySignal.isAnimationFrozen)) {
          _tickFrameRing(_frameRing!);
        }
      }
      // 非完整帧环的内联活体就绪后，抓拍 1 张共享位图快照：
      // 滚动冻结时立刻切为 RawImage 卸载 GPU 重负，且列表滑回重建第 0 帧秒出。
      if (!widget.autoPlay &&
          _snapshot == null &&
          (_frameRing == null || _frameRing!.isDisposed)) {
        _listenForSnapshot();
        _scheduleLiveSnapshotBake(key, svgPreviewTime(anims));
      }
      if (!shouldPlay &&
          !widget.autoPlay &&
          _playerMounted &&
          !_hasLiveLease) {
        _scheduleLivePlayerReleaseIfIdle();
      }
      widget.controller?._notifyStateChanged();
    } catch (_) {
      if (!mounted || key != _cacheKey || mountEpoch != _mountEpoch) return;
      _mountingPlayer = false;
      setState(() {
        _pendingPlay = false;
        _isPlaying = false;
      });
      widget.controller?._notifyStateChanged();
      if (_snapshot == null) {
        _listenForSnapshot();
        _scheduleArm(Duration.zero);
      }
    }
  }

  void _pauseInternal({required bool keepUserOverride}) {
    if (!keepUserOverride) {
      _userPlayOverride = false;
    }
    final wasActive = _isPlaying || _pendingPlay;
    _pendingPlay = false;
    _stopPlaybackClock();
    if (!_isPlaying) {
      if (wasActive) widget.controller?._notifyStateChanged();
      return;
    }
    if (mounted) {
      setState(() => _isPlaying = false);
    } else {
      _isPlaying = false;
    }
    widget.controller?._notifyStateChanged();
  }

  // ---- 内联独立右键/长按菜单（仅当 enableContextMenu == true 且有动画） ----

  void _showInlineMenu(BuildContext context, {Offset? pointer}) {
    if (!_hasAnimations) return;
    final playing = _isPlaying || _pendingPlay;
    final icon = playing
        ? Symbols.pause_circle_rounded
        : Symbols.play_circle_rounded;
    final label = playing
        ? S.current.image_pauseAnimation
        : S.current.image_playAnimation;

    if (pointer != null) {
      final overlay = Overlay.maybeOf(context)?.context.findRenderObject();
      if (overlay is RenderBox && overlay.hasSize) {
        final anchor = overlay.globalToLocal(pointer);
        showSwipeDismissibleMenu<bool>(
          context: context,
          position: RelativeRect.fromRect(
            anchor & Size.zero,
            Offset.zero & overlay.size,
          ),
          items: [
            PopupMenuItem<bool>(
              value: true,
              child: Row(
                children: [
                  Icon(icon, size: 20),
                  const SizedBox(width: 12),
                  Text(label),
                ],
              ),
            ),
          ],
        ).then((selected) {
          if (selected == true && mounted) _toggleUserPlayback();
        });
        return;
      }
    }

    AppBottomSheet.show(
      context: context,
      contentPadding: EdgeInsets.zero,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: Icon(icon),
            title: Text(label),
            onTap: () {
              Navigator.pop(ctx);
              if (mounted) _toggleUserPlayback();
            },
          ),
        ],
      ),
    );
  }

  // ---- build ----

  Widget _buildLive() {
    return RepaintBoundary(
      key: _boundaryKey,
      child: ClipRect(
        child: AnimatedSvgPicture.string(
          _safeSource,
          fit: BoxFit.contain,
          alignment: Alignment.center,
          autoPlay: false,
          controller: _controller,
          clipToViewBox: true,
        ),
      ),
    );
  }

  Widget _buildPlayer() {
    return RepaintBoundary(
      child: ClipRect(
        child: CustomPaint(
          painter: _SelfDrivenSvgPainter(
            document: _playerDoc!,
            timeline: _playerTimeline,
            frameRevisionProvider: () => _frameRevision,
            onPaintCostMicros: _onPainterCostMeasured,
            repaint: _frameBump,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    Widget body;

    final activeHoldSnapshot =
        (_userPlayOverride == false && _pausedSnapshot != null)
        ? _pausedSnapshot
        : _scrollHoldSnapshot;

    if (_userPlayOverride == false && _pausedSnapshot != null) {
      _clearTransitionFrame(immediate: false);
      // 手动暂停锁定帧优先级高于共享帧环与共享预览快照，确保暂停期间画面绝不被其他实例烤帧替换。
      body = RepaintBoundary(
        child: RawImage(
          image: _pausedSnapshot,
          fit: _stretchContent ? BoxFit.fill : BoxFit.contain,
          filterQuality: FilterQuality.medium,
        ),
      );
    } else if (_ringFrameImage != null) {
      _clearTransitionFrame(immediate: false);
      // 共享帧环直出：局部 ValueListenableBuilder 刷新 RawImage，切帧零整树 setState 重建。
      body = RepaintBoundary(
        child: ValueListenableBuilder<ui.Image?>(
          valueListenable: _ringImageNotifier,
          builder: (_, image, _) => RawImage(
            image: image ?? _ringFrameImage,
            fit: _stretchContent ? BoxFit.fill : BoxFit.contain,
            filterQuality: FilterQuality.medium,
          ),
        ),
      );
    } else if (!widget.autoPlay &&
        activeHoldSnapshot != null &&
        (_scrollFrozen || !_isPlaying)) {
      _clearTransitionFrame(immediate: false);
      // 持续滚动冻结、边缘让出活体租约或关闭自动播放后的「当前停顿时刻」单纹理位图：
      // 像素级承接停顿帧（0 闪烁不回首帧），同时卸载 Impeller 活体矢量重绘。
      body = RepaintBoundary(
        child: RawImage(
          image: activeHoldSnapshot,
          fit: _stretchContent ? BoxFit.fill : BoxFit.contain,
          filterQuality: FilterQuality.medium,
        ),
      );
    } else if (_playerMounted) {
      _clearTransitionFrame(immediate: false);
      body = _buildPlayer();
    } else if (_liveMounted) {
      _clearTransitionFrame(immediate: false);
      body = _buildLive();
    } else if (_snapshot != null) {
      _clearTransitionFrame(immediate: false);
      body = RepaintBoundary(
        child: RawImage(
          image: _snapshot,
          fit: _stretchContent ? BoxFit.fill : BoxFit.contain,
          filterQuality: FilterQuality.medium,
        ),
      );
    } else {
      Widget? transitionOverlay;
      if (_transitionSnapshot != null) {
        transitionOverlay = RawImage(
          image: _transitionSnapshot,
          fit: _stretchContent ? BoxFit.fill : BoxFit.contain,
          filterQuality: FilterQuality.medium,
        );
      } else if (_transitionPlayerDoc != null) {
        transitionOverlay = RepaintBoundary(
          child: ClipRect(
            child: CustomPaint(
              painter: AnimatedSvgPainter(
                document: _transitionPlayerDoc!,
                hasAnimations: _transitionHasAnimations,
                animationTime: _transitionAnimationSeconds,
                frameRevision: _transitionFrameRevision,
                clipToViewBox: true,
                renderExtension: FluxdoSvgRenderExtension.instance,
              ),
              size: Size.infinite,
            ),
          ),
        );
      }

      if (_SvgFirstFrameCache.isCaptureFailed(_cacheKey)) {
        // 同源截帧已终止：跳过旧过渡层，直接展示新版活体。
        body = _buildLive();
      } else if (_electArmed &&
          _offscreenFailed &&
          _SvgFirstFrameCache.tryElect(_cacheKey, _token)) {
        // 即使有旧过渡帧，也必须挂载 _buildLive() 并推进截图，避免过渡帧遮死离屏失败回退路径。
        _scheduleCapture();
        final live = _buildLive();
        body = transitionOverlay != null
            ? Stack(
                fit: StackFit.passthrough,
                children: [
                  live,
                  Positioned.fill(child: transitionOverlay),
                ],
              )
            : live;
      } else if (transitionOverlay != null) {
        body = transitionOverlay;
      } else {
        body = DecoratedBox(
          decoration: ShapeDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.3,
            ),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(4),
            ),
          ),
        );
      }
    }

    Widget framed = AspectRatio(
      aspectRatio: (_naturalWidth != null && _naturalHeight != null)
          ? _naturalWidth! / _naturalHeight!
          : _aspect,
      child: body,
    );
    if (_naturalWidth != null) {
      framed = ConstrainedBox(
        constraints: BoxConstraints(maxWidth: _naturalWidth!),
        child: framed,
      );
    }
    framed = Align(
      alignment: widget.alignment,
      heightFactor: 1.0,
      child: framed,
    );

    if (widget.enableContextMenu) {
      framed = GestureDetector(
        behavior: HitTestBehavior.translucent,
        onLongPress: () => _showInlineMenu(context),
        onSecondaryTapUp: (details) =>
            _showInlineMenu(context, pointer: details.globalPosition),
        child: framed,
      );
    }

    return VisibilityDetector(
      key: ValueKey('animated-svg-$hashCode'),
      onVisibilityChanged: (info) {
        final prevVisible = _visibleFraction;
        _visibleFraction = info.visibleFraction;
        if (widget.autoPlay) return;
        if (info.visibleFraction < 0.1) {
          _pauseInternal(keepUserOverride: true);
          _syncLeaseRegistration();
          // 长时间离屏释放活体 DOM（保留首帧快照/帧环缓存；用户手动暂停态优先留存暂停帧并释放 DOM，
          // 即使短循环帧环尚未烤完且尚无共享 _snapshot 也不长期滞留 DOM）
          if (_playerMounted && _offscreenReleaseTimer == null) {
            _offscreenReleaseTimer = Timer(_offscreenReleaseDelay, () {
              _offscreenReleaseTimer = null;
              if (mounted && _visibleFraction < 0.1 && !_isPlaying) {
                if (_userPlayOverride == false && _playerDoc != null) {
                  if (_pausedSnapshot != null) {
                    setState(_releaseLivePlayer);
                  } else if (_scrollHoldSnapshot != null) {
                    setState(() {
                      _pausedSnapshot = _scrollHoldSnapshot;
                      _scrollHoldSnapshot = null;
                      _releaseLivePlayer();
                    });
                  } else if (_ringFrameImage != null) {
                    setState(() {
                      _pausedSnapshot = _ringFrameImage!.clone();
                      _releaseLivePlayer();
                    });
                  } else {
                    unawaited(_capturePausedSnapshotAndRelease());
                  }
                } else if (_scrollHoldSnapshot != null ||
                    _snapshot != null ||
                    _wantsPlay) {
                  setState(_releaseLivePlayer);
                }
              }
            });
          }
        } else {
          _offscreenReleaseTimer?.cancel();
          _offscreenReleaseTimer = null;
          if (!ScrollBusySignal.isAnimationFrozen) {
            _reconcilePlayback();
            if ((_visibleFraction - prevVisible).abs() >= 0.1 &&
                _needsInlineLiveLease) {
              _InlineLiveSvgLeasePool.scheduleRebalance();
            }
          } else {
            _syncLeaseRegistration();
          }
        }
      },
      child: framed,
    );
  }

  // ---- 根标签几何提取(只看根 <svg> 的属性,内层 viewBox 不参与) ----

  static final RegExp _rootSvgTagRe = RegExp(r'<svg\b[^>]*>');
  static final RegExp _attrViewBoxRe = RegExp(
    r'viewBox\s*=\s*"[\d.eE+-]+[\s,]+[\d.eE+-]+[\s,]+([\d.eE+-]+)[\s,]+([\d.eE+-]+)"',
  );
  static final RegExp _attrWidthRe = RegExp(
    r'\swidth\s*=\s*"([\d.]+)(?:px)?\s*"',
  );
  static final RegExp _attrHeightRe = RegExp(
    r'\sheight\s*=\s*"([\d.]+)(?:px)?\s*"',
  );
  static final RegExp _parNoneRe = RegExp(
    r'preserveAspectRatio\s*=\s*"\s*none\s*"',
  );

  static ({double aspect, double? naturalW, double? naturalH, bool stretch})
  _rootGeometryOf(String src) {
    final tag = _rootSvgTagRe.firstMatch(src)?.group(0);
    if (tag == null) {
      return (aspect: 16 / 9, naturalW: null, naturalH: null, stretch: false);
    }

    final w = double.tryParse(_attrWidthRe.firstMatch(tag)?.group(1) ?? '');
    final h = double.tryParse(_attrHeightRe.firstMatch(tag)?.group(1) ?? '');
    final naturalW = (w != null && w > 0) ? w : null;
    final naturalH = (h != null && h > 0) ? h : null;

    double aspect = 16 / 9;
    final vb = _attrViewBoxRe.firstMatch(tag);
    if (vb != null) {
      final vw = double.tryParse(vb.group(1)!);
      final vh = double.tryParse(vb.group(2)!);
      if (vw != null && vh != null && vw > 0 && vh > 0) aspect = vw / vh;
    } else if (naturalW != null && naturalH != null) {
      aspect = naturalW / naturalH;
    }
    return (
      aspect: aspect,
      naturalW: naturalW,
      naturalH: naturalH,
      stretch: _parNoneRe.hasMatch(tag),
    );
  }
}

/// 内容摘要(双基 FNV-1a 32 → 16 hex):磁盘快照寻址用。
String _contentDigestTask(String s) {
  const salt = 0x76352e; // 'v5.'：CSS filter/空滤镜透传、clipToViewBox 与预览时刻对齐。
  var h1 = 0x811c9dc5 ^ salt;
  var h2 = 0x01935c1f ^ salt;
  for (var i = 0; i < s.length; i++) {
    final c = s.codeUnitAt(i);
    h1 = ((h1 ^ c) * 0x01000193) & 0xFFFFFFFF;
    h2 = ((h2 ^ c) * 0x01000193) & 0xFFFFFFFF;
  }
  return '${h1.toRadixString(16).padLeft(8, '0')}'
      '${h2.toRadixString(16).padLeft(8, '0')}'
      '-${s.length}';
}

/// 自持播放器的 painter:包装优化后的 AnimatedSvgPainter,重绘由外部
/// repaint listenable 驱动 —— 播放帧不经过 setState/build,只走 paint。
class _SelfDrivenSvgPainter extends CustomPainter {
  _SelfDrivenSvgPainter({
    required this.document,
    required this.timeline,
    required this.frameRevisionProvider,
    this.onPaintCostMicros,
    required Listenable repaint,
  }) : super(repaint: repaint);

  final SvgDocument document;
  final SvgAnimationTimeline? timeline;
  final int Function() frameRevisionProvider;
  final void Function(int paintMicros)? onPaintCostMicros;

  @override
  void paint(ui.Canvas canvas, ui.Size size) {
    final currentSeconds = timeline != null
        ? timeline!.currentTime.inMicroseconds / 1000000.0
        : null;
    final sw = onPaintCostMicros != null ? (Stopwatch()..start()) : null;
    AnimatedSvgPainter(
      document: document,
      hasAnimations: true,
      animationTime: currentSeconds,
      frameRevision: frameRevisionProvider(),
      clipToViewBox: true,
      renderExtension: FluxdoSvgRenderExtension.instance,
    ).paint(canvas, size);
    if (sw != null) {
      sw.stop();
      onPaintCostMicros!(sw.elapsedMicroseconds);
    }
  }

  @override
  bool shouldRepaint(_SelfDrivenSvgPainter oldDelegate) =>
      !identical(oldDelegate.document, document) ||
      !identical(oldDelegate.timeline, timeline);
}
