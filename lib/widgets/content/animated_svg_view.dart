// 离屏首帧管线与自持播放器通过 AnimatedSvgDocumentCache 使用 full_svg_flutter 内部实现:
// 通过 tool/package_patches/full_svg_flutter.patch 开放通用渲染扩展钩子，
// 由本仓 FluxdoSvgRenderExtension 接管渲染热点（持久化 Path 缓存、静态 CSS 预求值、
// 任意深度递归静态子树缓存、transform-origin 2D 变换缓存、CSS Filter 函数与静止帧跳过）。
// ignore_for_file: implementation_imports

import 'dart:async';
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

  @override
  State<AnimatedSvgView> createState() => _AnimatedSvgViewState();
}

/// 首帧快照缓存:内存 LRU(key=会话内容 hash) + 磁盘 PNG(key=内容摘要)。
class _SvgFirstFrameCache {
  static final Map<int, ({ui.Image image, bool hasAnimations})> _images = {};
  static final Map<int, Object> _renderer = <int, Object>{};
  static final Map<int, _BumpNotifier> _notifiers = <int, _BumpNotifier>{};
  static const int _cap = 16;
  static const int _maxBytes = 32 << 20;
  static int _bytes = 0;

  static const int _diskCap = 32;
  static Future<Directory>? _dirFuture;

  static ({ui.Image image, bool hasAnimations})? peek(int key) {
    final img = _images.remove(key);
    if (img != null) _images[key] = img;
    return img;
  }

  static bool tryElect(int key, Object token) {
    if (_images.containsKey(key)) return false;
    final cur = _renderer[key];
    if (cur == null) {
      _renderer[key] = token;
      return true;
    }
    return identical(cur, token);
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
    for (final entry in _images.values) {
      entry.image.dispose();
    }
    _images.clear();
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
  void bump() => notifyListeners();
  bool get isObserved => hasListeners;
}

class _AnimatedSvgViewState extends State<AnimatedSvgView>
    with WidgetsBindingObserver {
  /// 大字符串门槛:超过则 hash/剥离等全量扫描挪 isolate。
  static const int _bigSourceBytes = 256 << 10;

  /// 查看器直驱播放兜底帧率（贴屏 vsync，按内容需求在 60 / 30 / 20 FPS 整除分频）。
  static const int _viewerFallbackFps = 60;
  static const int _viewerVsyncSlackMicros = 3500;

  /// 离开视口后延迟释放活体 DOM，保留首帧快照/帧环。
  static const Duration _offscreenReleaseDelay = Duration(seconds: 5);

  final Object _token = Object();
  final Object _schedulerOwner = Object();
  final GlobalKey _boundaryKey = GlobalKey();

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
  final _BumpNotifier _frameBump = _BumpNotifier();
  bool get _playerMounted => _playerDoc != null;

  // ---- 短循环小尺寸共享帧环 ----
  SvgFrameRingEntry? _frameRing;
  ui.Image? _ringFrameImage;
  final ValueNotifier<ui.Image?> _ringImageNotifier = ValueNotifier<ui.Image?>(
    null,
  );
  int _lastRingSlot = -1;
  bool _bakingRingSlot = false;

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

  bool get _canRunPlaybackNow {
    if (!mounted) return false;
    if (!_wantsPlay) return false;
    if (!_tickerEnabled || !_isAppForeground) return false;
    if (_isSuspendedByGate) return false;
    if (!widget.autoPlay && _visibleFraction < 0.1) return false;
    if (_hasKnownAnimationVerdict && !_hasAnimations) return false;
    return true;
  }

  @override
  void initState() {
    super.initState();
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
          _reconcilePlayback();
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

  @override
  void didHaveMemoryPressure() {
    _SvgFirstFrameCache.clear();
    if (!_isPlaying && _playerMounted) {
      _releaseLivePlayer();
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
    if (!mounted || widget.autoPlay || !_isPlaying) return;
    // 滚动冻结时同步停表、停手时续表，确保画面从原位平滑衔接不跳帧。
    if (ScrollBusySignal.isAnimationFrozen) {
      _playClock.stop();
    } else if (_canRunPlaybackNow) {
      _playClock.start();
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
    }

    if (widget.autoPlay) {
      _pendingPlay = true;
      unawaited(_mountPlayer());
      return;
    }

    if (master == null) {
      _listenForSnapshot();
      if (widget.cacheToDisk) unawaited(_loadFromDiskFlow());
      // 若明确关闭内联自动播放，直接走离屏首帧管线；开启自动播放时避免在 180ms 同时双跑
      // 离屏首帧与活体播放器，改由 60ms 直接挂载播放器以消除首屏卡顿与重复解码。
      if (widget.inlineAutoPlay == false) {
        _scheduleArm(const Duration(milliseconds: 180));
      }
    }
    _scheduleAutoPlayIfNeeded(
      master != null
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
      // 自动播放被全局设置/用户关闭且尚无首帧快照与活体播放器时，补挂离屏首帧管线。
      if (!widget.autoPlay &&
          !_wantsPlay &&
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
      _reconcilePlayback();
    } else {
      _autoPlayTimer?.cancel();
      _autoPlayTimer = null;
      _pauseInternal(keepUserOverride: true);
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
      setState(() => _isPlaying = true);
      _startPlaybackClock();
      widget.controller?._notifyStateChanged();
      return;
    }

    _pendingPlay = true;
    unawaited(_mountPlayer());
    widget.controller?._notifyStateChanged();
  }

  Future<void> _loadFromDiskFlow() async {
    final key = _cacheKey;
    final digest = await _computeDigest();
    if (!mounted || key != _cacheKey) return;
    _digest = digest;
    final cached = await _SvgFirstFrameCache.loadFromDisk(digest);
    if (cached == null) return;
    final img = cached.image;
    if (!mounted || key != _cacheKey || _liveMounted || _snapshot != null) {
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
      if (!mounted || _snapshot != null || _electArmed) return;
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

  void _onCacheBump() {
    if (!mounted || _liveMounted) return;
    final master = _SvgFirstFrameCache.peek(_cacheKey);
    if (master != null) {
      if (_snapshot == null) {
        setState(() {
          _snapshot = master.image.clone();
          _hasAnimations = master.hasAnimations;
          _hasKnownAnimationVerdict = true;
        });
        _reconcilePlayback();
      }
    } else if (_electArmed &&
        !_offscreenRunning &&
        !_offscreenFailed &&
        _SvgFirstFrameCache.tryElect(_cacheKey, _token)) {
      unawaited(_runOffscreenPipeline());
    } else {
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
    }
    if (!identical(oldWidget.svgSource, widget.svgSource) &&
        oldWidget.svgSource != widget.svgSource) {
      _teardownSource();
      _initSource();
    } else if (oldWidget.autoPlay != widget.autoPlay ||
        oldWidget.inlineAutoPlay != widget.inlineAutoPlay) {
      _syncGlobalAutoPlaySubscription();
      _reconcilePlayback();
    }
  }

  void _detachFrameRing() {
    _frameRing?.removeListener(_onRingUpdated);
    _frameRing = null;
    _ringImageNotifier.value = null;
    _ringFrameImage?.dispose();
    _ringFrameImage = null;
    _lastRingSlot = -1;
    _bakingRingSlot = false;
  }

  void _releaseLivePlayer() {
    _playerDoc?.dispose();
    _playerDoc = null;
    _playerTimeline = null;
  }

  void _teardownSource() {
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
    _playClock.reset();
    _releaseLivePlayer();
    _detachFrameRing();
    _snapshot?.dispose();
    _snapshot = null;
    _strippedSource = null;
    _digest = null;
    _controller = null;
    _liveMounted = false;
    _isPlaying = false;
    _pendingPlay = false;
    _hasAnimations = false;
    _hasKnownAnimationVerdict = false;
    _userPlayOverride = null;
    _electArmed = false;
    _offscreenRunning = false;
    _offscreenFailed = false;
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
      if (!mounted || key != _cacheKey || _snapshot != null || _liveMounted) {
        return;
      }

      final size = svgIntrinsicSize(doc);
      if (size.width <= 0 || size.height <= 0) {
        throw StateError('invalid intrinsic size');
      }
      final dpr = MediaQuery.of(context).devicePixelRatio;
      final box = context.findRenderObject();
      final width = box is RenderBox && box.hasSize
          ? box.size.width.clamp(1.0, size.width)
          : size.width;
      final wanted = (width / size.width * dpr).clamp(1.0, dpr.clamp(1.0, 8.0));
      final scale = wanted.clamp(
        0.01,
        (2048 / size.longestSide).clamp(0.01, wanted),
      );
      final recorder = ui.PictureRecorder();
      final canvas = ui.Canvas(recorder)..scale(scale);
      AnimatedSvgPainter(
        document: doc,
        hasAnimations: hasAnims,
        animationTime: 0.0,
        // 单次离屏截帧无需建子树 Picture 缓存
        renderExtension: FluxdoSvgRenderExtension.withoutSubtreeCache,
      ).paint(canvas, size);
      final picture = recorder.endRecording();
      try {
        final master = await picture.toImage(
          (size.width * scale).round().clamp(1, 4096),
          (size.height * scale).round().clamp(1, 4096),
        );
        if (!mounted || key != _cacheKey) {
          master.dispose();
          return;
        }
        _SvgFirstFrameCache.put(key, master, hasAnimations: hasAnims);
        unawaited(_persistSnapshot(master.clone(), hasAnimations: hasAnims));
      } finally {
        picture.dispose();
      }
    } catch (_) {
      if (mounted && key == _cacheKey) {
        setState(() => _offscreenFailed = true);
      }
    } finally {
      parsedDocument?.dispose();
      if (key == _cacheKey) _offscreenRunning = false;
    }
  }

  void _scheduleCapture() {
    if (_captureScheduled) return;
    _captureScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _captureScheduled = false;
      unawaited(_capture());
    });
  }

  Future<void> _capture() async {
    if (!mounted || _snapshot != null) return;
    final key = _cacheKey;
    final boundary =
        _boundaryKey.currentContext?.findRenderObject()
            as RenderRepaintBoundary?;
    var needsPaint = false;
    assert(() {
      needsPaint = boundary?.debugNeedsPaint ?? true;
      return true;
    }());
    if (boundary == null || boundary.size.isEmpty || needsPaint) {
      if (_captureRetries++ < 5) _scheduleCapture();
      return;
    }
    try {
      final dpr = MediaQuery.of(context).devicePixelRatio;
      final longest = boundary.size.longestSide <= 0
          ? 1.0
          : boundary.size.longestSide;
      final ratio = dpr.clamp(1.0, 2048 / longest);
      final master = await boundary.toImage(pixelRatio: ratio.toDouble());
      if (!mounted || key != _cacheKey) {
        master.dispose();
        return;
      }
      _SvgFirstFrameCache.put(_cacheKey, master, hasAnimations: _hasAnimations);
      unawaited(
        _persistSnapshot(master.clone(), hasAnimations: _hasAnimations),
      );
      if (!_liveMounted) {
        setState(() => _snapshot = master.clone());
      } else {
        _snapshot = master.clone();
      }
    } catch (_) {
      // 截帧失败保持活体显示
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
      freezeOnScroll: true,
      budgetManaged: true,
      respectAdaptiveTier: _adaptiveFrameRate,
      initialCostMicros: usingRing && _frameRing!.isComplete ? 150 : 600,
    );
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

  void _tickPlayer() {
    // 1. 短循环小尺寸共享帧环路径（零重复路径绘制，同屏多实例零成本共享）
    final ring = _frameRing;
    if (ring != null) {
      if (!ring.isDisposed) {
        _tickFrameRing(ring);
        return;
      }
      // 共享帧环因内存压力或 LRU 被淘汰：必须在 setState 中脱离帧环，
      // 防止 RawImage 继续引用已 dispose 的 _ringFrameImage，并按需重挂播放器。
      if (_playerDoc == null || _playerTimeline == null) {
        _stopPlaybackClock();
        if (mounted) {
          final shouldRemount = _canRunPlaybackNow && !_pendingPlay;
          setState(() {
            _detachFrameRing();
            _isPlaying = false;
            if (shouldRemount) _pendingPlay = true;
          });
          if (shouldRemount) {
            unawaited(_mountPlayer());
          }
          widget.controller?._notifyStateChanged();
        } else {
          _detachFrameRing();
          _isPlaying = false;
        }
        return;
      }
      if (mounted) {
        setState(_detachFrameRing);
      } else {
        _detachFrameRing();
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

    // 全部有限动画播完停驻终态：自动退订调度器，彻底零开销。
    if (timeline.isSettled) {
      _stopPlaybackClock();
      if (mounted) {
        setState(() => _isPlaying = false);
      } else {
        _isPlaying = false;
      }
      widget.controller?._notifyStateChanged();
    }
  }

  void _tickFrameRing(SvgFrameRingEntry ring) {
    final slot = ring.spec.slotForElapsed(_playClock.elapsed);
    if (slot == _lastRingSlot && _ringFrameImage != null) {
      return;
    }
    final cachedFrame = ring.cloneFrame(slot);
    if (cachedFrame != null) {
      _lastRingSlot = slot;
      _replaceRingFrame(cachedFrame);
      if (ring.isComplete && _playerDoc != null) {
        // 整套帧环烤制完毕，立刻释放沉重的 DOM 树！
        _releaseLivePlayer();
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

      final img = await picture.toImage(
        ring.spec.pixelWidth,
        ring.spec.pixelHeight,
      );
      ring.commitFrame(slot, img);

      if (mounted && identical(_frameRing, ring)) {
        final cloned = ring.cloneFrame(slot);
        if (cloned != null) {
          _lastRingSlot = slot;
          _replaceRingFrame(cloned);
        }
        if (ring.isComplete && _playerDoc != null) {
          _releaseLivePlayer();
        }
      }
    } catch (_) {
      ring.releaseBakeClaim(slot);
    } finally {
      picture?.dispose();
      _bakingRingSlot = false;
    }
  }

  void _onRingUpdated() {
    if (!mounted) return;
    final ring = _frameRing;
    if (ring == null) return;
    if (ring.isDisposed) {
      setState(_detachFrameRing);
      return;
    }
    final slot = ring.spec.slotForElapsed(_playClock.elapsed);
    final frame = ring.cloneFrame(slot) ?? ring.cloneNearestFrame(slot);
    if (frame != null) {
      _lastRingSlot = slot;
      _replaceRingFrame(frame);
    }
    if (ring.isComplete && _playerDoc != null) {
      _releaseLivePlayer();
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

  void _tryAttachFrameRing(SvgDocument doc, List<SmilAnimation> anims) {
    if (widget.autoPlay || !mounted) return;
    final intrinsic = svgIntrinsicSize(doc);
    if (intrinsic.width <= 0 || intrinsic.height <= 0) return;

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
      logicalW = intrinsic.width;
      logicalH = intrinsic.height;
    }

    // 仅将宽度按 16px 分桶（提升多实例共享命中率），高度严格按固有宽高比推导，
    // 绝不对宽、高各自独立取整导致画面被拉伸/压扁变形。
    final intrinsicAspect = intrinsic.width / intrinsic.height;
    var fittedLogicalW = logicalW > 0 ? logicalW : intrinsic.width;
    if (logicalH > 0) {
      final widthFromHeight = logicalH * intrinsicAspect;
      if (widthFromHeight < fittedLogicalW) {
        fittedLogicalW = widthFromHeight;
      }
    }
    final rawPixelW = (fittedLogicalW * dpr).round().clamp(16, 2048);
    final pixelW = ((rawPixelW + 15) ~/ 16) * 16;
    final pixelH = (pixelW / intrinsicAspect).round().clamp(1, 2048);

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
    final first = ring.cloneNearestFrame(0);
    if (first != null) {
      _ringFrameImage = first;
      _ringImageNotifier.value = first;
      _lastRingSlot = 0;
    }
    if (ring.isComplete) {
      // 共享帧环已被同屏其他实例完全烤好：当前实例直接释放 DOM！
      _releaseLivePlayer();
    }
  }

  Future<void> _mountPlayer() async {
    final key = _cacheKey;
    try {
      final (doc, anims) = await AnimatedSvgDocumentCache.load(
        widget.svgSource,
      );
      if (!mounted || key != _cacheKey) {
        doc.dispose();
        return;
      }
      resolveSvgTextChunks(doc);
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

      final shouldPlay = hasAnims && _canRunPlaybackNow;
      setState(() {
        _pendingPlay = false;
        _isPlaying = shouldPlay;
      });
      if (shouldPlay) {
        _startPlaybackClock();
        // 立刻触发首帧帧环烤制（若启用了共享帧环）
        if (_frameRing != null && !_frameRing!.isComplete) {
          _tickFrameRing(_frameRing!);
        }
      }
      widget.controller?._notifyStateChanged();
    } catch (_) {
      if (!mounted || key != _cacheKey) return;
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

    if (_ringFrameImage != null) {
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
    } else if (_playerMounted) {
      body = _buildPlayer();
    } else if (_liveMounted) {
      body = _buildLive();
    } else if (_snapshot != null) {
      body = RawImage(
        image: _snapshot,
        fit: _stretchContent ? BoxFit.fill : BoxFit.contain,
        filterQuality: FilterQuality.medium,
      );
    } else if (_electArmed &&
        _offscreenFailed &&
        _SvgFirstFrameCache.tryElect(_cacheKey, _token)) {
      _scheduleCapture();
      body = _buildLive();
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
        _visibleFraction = info.visibleFraction;
        if (widget.autoPlay) return;
        if (info.visibleFraction < 0.1) {
          _pauseInternal(keepUserOverride: true);
          // 长时间离屏释放活体 DOM（保留首帧快照/帧环缓存）
          if (_playerMounted && _offscreenReleaseTimer == null) {
            _offscreenReleaseTimer = Timer(_offscreenReleaseDelay, () {
              _offscreenReleaseTimer = null;
              if (mounted &&
                  _visibleFraction < 0.1 &&
                  !_isPlaying &&
                  (_snapshot != null || _wantsPlay)) {
                setState(_releaseLivePlayer);
              }
            });
          }
        } else {
          _offscreenReleaseTimer?.cancel();
          _offscreenReleaseTimer = null;
          _reconcilePlayback();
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
  const salt = 0x76342e; // 'v4.'：CSS 级联、稳定预览与连续文字锚点。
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
