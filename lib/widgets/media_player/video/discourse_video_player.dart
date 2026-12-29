import 'dart:async';

import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';

import '../../../services/app_logger.dart';
import '../../../services/dynamic_content_suspension_service.dart';
import '../../../services/media/playback_position_store.dart';
import '../../../services/media_compat_service.dart';
import '../../../services/navigation/app_route_observer.dart';
import '../controls/media_controls_overlay.dart';
import 'fullscreen_video_page.dart';
import 'video_player_session.dart';
import 'video_playback_surface.dart';

/// 帖内 inline 视频播放器(自绘控制层,六端统一)。
///
/// 控制器所有权在 [VideoPlayerSession](见其文档):本 State 只是租户,
/// initState retain / dispose release。全屏是另一个租户
/// ([FullscreenVideoPage]),宿主被 cacheExtent 回收不连坐。
class DiscourseVideoPlayer extends StatefulWidget {
  const DiscourseVideoPlayer(
    this.url, {
    required this.aspectRatio,
    this.autoResize = true,
    this.autoplay = false,
    this.errorBuilder,
    super.key,
    this.loadingBuilder,
    this.loop = false,
    this.mimeType,
    this.poster,
  });

  /// 视频源 URL
  final String url;

  /// 初始宽高比
  final double aspectRatio;

  /// 是否自动调整尺寸
  final bool autoResize;

  /// 是否自动播放
  final bool autoplay;

  /// 错误回调
  final Widget Function(BuildContext context, String url, dynamic error)?
      errorBuilder;

  /// 加载中回调
  final Widget Function(BuildContext context, String url, Widget child)?
      loadingBuilder;

  /// 是否循环播放
  final bool loop;

  /// HTML `<video>` / `<source>` 声明的 MIME。URL 后缀不可信时
  /// (例如实际是 MP4 却以 `.xz` 结尾)必须优先使用该值。
  final String? mimeType;

  /// 封面
  final Widget? poster;

  @override
  State<DiscourseVideoPlayer> createState() => _DiscourseVideoPlayerState();
}

class _DiscourseVideoPlayerState extends State<DiscourseVideoPlayer>
    with RouteAware {
  VideoSessionLease? _sessionLease;
  CancelToken? _fallbackCancel;
  Timer? _initTimeoutTimer;
  Completer<void>? _initWaiter;
  Object? _error;
  int _initGeneration = 0;
  bool _loopUpdatedDuringInit = false;

  /// 展示用宽高比:构建期 = 记忆值 ?? widget.aspectRatio;autoResize
  /// 时初始化完成后在静止帧更新为实测值
  late double _displayAspectRatio;

  /// 等待滚停再展开真实比例的一次性监听(见 [_maybeApplyRealAspectRatio])
  ValueListenable<bool>? _scrollIdleNotifier;
  VoidCallback? _scrollIdleListener;

  /// 上层路由(对话框/BottomSheet)弹出时自动暂停视频,
  /// 避免 BackdropFilter 对视频纹理每帧重做高斯模糊造成卡顿。
  /// 只有在被我们主动暂停时才在路由返回后恢复播放。
  bool _pausedByRouteOverlay = false;
  bool _pausedByDynamicSuspension = false;

  VideoPlayerSession? get _session => _sessionLease?.session;
  VideoPlayerController? get _controller => _session?.controller;

  @override
  void initState() {
    super.initState();
    DynamicContentSuspensionService.instance.addListener(
      _handleDynamicContentSuspension,
    );
    _displayAspectRatio = _initialDisplayAspectRatio();
    unawaited(_initSession(++_initGeneration, fromLifecycle: true));
  }

  double _initialDisplayAspectRatio() => widget.autoResize
      ? (VideoSessionRegistry.knownAspectRatios[widget.url] ??
            widget.aspectRatio)
      : widget.aspectRatio;

  @override
  void didUpdateWidget(DiscourseVideoPlayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final sourceChanged =
        oldWidget.url != widget.url || oldWidget.mimeType != widget.mimeType;
    if (sourceChanged) {
      final nextGen = ++_initGeneration;
      _resetForSourceChange();
      unawaited(_initSession(nextGen, fromLifecycle: true));
      return;
    }

    if (oldWidget.autoResize != widget.autoResize ||
        oldWidget.aspectRatio != widget.aspectRatio) {
      final real = _controller?.value.isInitialized == true
          ? _controller!.value.aspectRatio
          : null;
      _displayAspectRatio = widget.autoResize
          ? (real != null && real > 0
                ? real
                : (VideoSessionRegistry.knownAspectRatios[widget.url] ??
                      widget.aspectRatio))
          : widget.aspectRatio;
    }

    if (oldWidget.loop != widget.loop) {
      final controller = _controller;
      if (controller != null && controller.value.isInitialized) {
        _loopUpdatedDuringInit = false;
        unawaited(controller.setLooping(widget.loop));
      } else {
        _loopUpdatedDuringInit = true;
      }
    }

    if (!oldWidget.autoplay && widget.autoplay) {
      final controller = _controller;
      if (controller != null &&
          controller.value.isInitialized &&
          !controller.value.isPlaying &&
          !_pausedByRouteOverlay &&
          !_pausedByDynamicSuspension) {
        unawaited(controller.play());
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null) {
      appRouteObserver.subscribe(this, route);
    }
  }

  @override
  void didPushNext() {
    // 全屏路由是自己人(同一 session 的另一个租户),不算「上层弹窗」
    if (_session?.isFullscreen ?? false) return;
    // 上层 push 了对话框/BottomSheet:暂停播放以省掉 BackdropFilter 的代价
    final controller = _controller;
    if (controller != null && controller.value.isPlaying) {
      controller.pause();
      _pausedByRouteOverlay = true;
    }
  }

  @override
  void didPopNext() {
    if (!_pausedByRouteOverlay) return;
    _pausedByRouteOverlay = false;
    if (!_pausedByDynamicSuspension) _controller?.play();
  }

  void _handleDynamicContentSuspension() {
    final suspended = DynamicContentSuspensionService.instance.suspended;
    final controller = _controller;
    if (suspended) {
      if (controller != null && controller.value.isPlaying) {
        _pausedByDynamicSuspension = true;
        controller.pause();
      }
    } else if (_pausedByDynamicSuspension) {
      _pausedByDynamicSuspension = false;
      if (!_pausedByRouteOverlay) controller?.play();
    }
  }

  @override
  void dispose() {
    ++_initGeneration;
    _cancelPendingInitWait();
    DynamicContentSuspensionService.instance.removeListener(
      _handleDynamicContentSuspension,
    );
    appRouteObserver.unsubscribe(this);
    _clearScrollIdleListener();
    _cancelFallback('video-player-disposed');
    _detachSession();
    super.dispose();
  }

  void _cancelPendingInitWait() {
    _initTimeoutTimer?.cancel();
    _initTimeoutTimer = null;
    final waiter = _initWaiter;
    _initWaiter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.complete();
    }
  }

  void _clearScrollIdleListener() {
    if (_scrollIdleListener != null) {
      _scrollIdleNotifier?.removeListener(_scrollIdleListener!);
      _scrollIdleListener = null;
      _scrollIdleNotifier = null;
    }
  }

  void _cancelFallback(String reason) {
    final cancel = _fallbackCancel;
    _fallbackCancel = null;
    if (cancel != null && !cancel.isCancelled) {
      cancel.cancel(reason);
    }
  }

  void _resetForSourceChange() {
    _cancelPendingInitWait();
    _clearScrollIdleListener();
    _cancelFallback('video-player-source-changed');
    _detachSession();
    _error = null;
    _lastFingerprint = 0;
    _loopUpdatedDuringInit = false;
    _pausedByRouteOverlay = false;
    _pausedByDynamicSuspension = false;
    _displayAspectRatio = _initialDisplayAspectRatio();
  }

  bool _isCurrentInit(int gen, [VideoSessionLease? expectedLease]) =>
      mounted &&
      gen == _initGeneration &&
      (expectedLease == null ||
          (!expectedLease.isReleased &&
              identical(_sessionLease, expectedLease)));

  VideoSessionLease _attachSession({
    required String url,
    required String? mimeType,
    Uri? playableUri,
    Future<void> Function()? onRelease,
  }) {
    _detachSession();
    final session = VideoSessionRegistry.obtain(
      url,
      playableUri: playableUri,
      mimeType: mimeType,
      onRelease: onRelease,
    );
    final lease = session.acquireLease();
    _sessionLease = lease;
    _lastFingerprint = _buildFingerprint();
    session.controller.addListener(_onSessionTick);
    session.fullscreenNotifier.addListener(_onFullscreenChanged);
    return lease;
  }

  void _detachSession() {
    final lease = _sessionLease;
    if (lease == null) return;
    _sessionLease = null;
    final session = lease.session;
    session.controller.removeListener(_onSessionTick);
    session.fullscreenNotifier.removeListener(_onFullscreenChanged);
    lease.release();
  }

  /// 仅解绑属于本次代际的租约：若仍是当前租约则走完整解绑，
  /// 否则只幂等归还该旧租约自身，绝不误伤共享同一 session 的新代际租约。
  void _detachSpecificLease(VideoSessionLease lease) {
    if (identical(_sessionLease, lease)) {
      _detachSession();
    } else {
      lease.release();
    }
  }

  /// 可显式取消的初始化超时等待。
  ///
  /// 若直接对 `controller.initialize()` 调用 `.timeout(15s)`，在切源或组件卸载
  /// 提前 dispose 控制器后，`initialize()` 内部的 `initializingCompleter` 永不完成，
  /// 会残留一个 15 秒未取消的 Timer 并在长生命周期挂住当前异步栈帧。
  Future<void> _awaitControllerInitialize(VideoPlayerSession session) async {
    _cancelPendingInitWait();
    final waiter = Completer<void>();
    _initWaiter = waiter;
    final timer = Timer(const Duration(seconds: 15), () {
      if (identical(_initWaiter, waiter)) {
        _initTimeoutTimer = null;
        _initWaiter = null;
      }
      if (!waiter.isCompleted) {
        waiter.completeError(
          TimeoutException(
            'VideoPlayerController.initialize timed out',
            const Duration(seconds: 15),
          ),
        );
      }
    });
    _initTimeoutTimer = timer;

    final initFuture = session.ensureInitialized();
    unawaited(
      initFuture.then(
        (_) {
          if (!waiter.isCompleted) {
            waiter.complete();
          }
        },
        onError: (Object error, StackTrace stackTrace) {
          if (!waiter.isCompleted) {
            waiter.completeError(error, stackTrace);
          }
        },
      ),
    );

    try {
      await waiter.future;
    } finally {
      timer.cancel();
      if (identical(_initTimeoutTimer, timer)) {
        _initTimeoutTimer = null;
      }
      if (identical(_initWaiter, waiter)) {
        _initWaiter = null;
      }
    }
  }

  Future<void> _applyLatestLoopPreference(
    VideoSessionLease lease,
    int gen,
  ) async {
    final controller = lease.session.controller;
    final desiredLoop = widget.loop;
    final shouldApply =
        controller.value.isLooping != desiredLoop &&
        (desiredLoop || _loopUpdatedDuringInit);
    _loopUpdatedDuringInit = false;
    if (shouldApply) {
      await controller.setLooping(desiredLoop);
    }
    if (_isCurrentInit(gen, lease) &&
        _loopUpdatedDuringInit &&
        controller.value.isLooping != widget.loop) {
      _loopUpdatedDuringInit = false;
      await controller.setLooping(widget.loop);
    }
  }

  Future<void> _prepareController(
    VideoSessionLease lease,
    int gen, {
    required String url,
  }) async {
    final session = lease.session;
    await _awaitControllerInitialize(session);
    if (!_isCurrentInit(gen, lease)) {
      _detachSpecificLease(lease);
      return;
    }
    // 始终读取当前最新 widget.loop / widget.autoplay，避免初始化挂起期间
    // 父组件更新属性被旧局部值吞掉。
    await _applyLatestLoopPreference(lease, gen);
    if (!_isCurrentInit(gen, lease)) {
      _detachSpecificLease(lease);
      return;
    }
    // 位置记忆:初始化完成即静默 seek,封面帧直接停在续播点;
    // 「已从 xx:xx 继续播放」提示留给用户首次点播放时(控制层)
    final resumed = await PlaybackPositionStore.instance.restore(url);
    if (!_isCurrentInit(gen, lease)) {
      _detachSpecificLease(lease);
      return;
    }
    if (resumed != null) {
      session.resumedPosition = resumed;
      await session.controller.seekTo(resumed);
    }
    if (!_isCurrentInit(gen, lease)) {
      _detachSpecificLease(lease);
      return;
    }
    if (_loopUpdatedDuringInit) {
      await _applyLatestLoopPreference(lease, gen);
      if (!_isCurrentInit(gen, lease)) {
        _detachSpecificLease(lease);
        return;
      }
    }
    if (widget.autoplay &&
        !session.controller.value.isPlaying &&
        !_pausedByRouteOverlay &&
        !_pausedByDynamicSuspension) {
      unawaited(session.controller.play());
    }
  }

  Future<void> _initSession(int gen, {bool fromLifecycle = false}) async {
    if (!_isCurrentInit(gen)) return;
    final url = widget.url;
    final mimeType = widget.mimeType;

    final compat = MediaCompatService.instance;
    final cachedUri = compat.cachedFallbackFileUri(url);
    final lease = _attachSession(
      url: url,
      mimeType: mimeType,
      playableUri: cachedUri,
    );
    final session = lease.session;

    if (session.isInitialized) {
      // 命中现存 session(滚出滚回/全屏期间重建/切回已缓存视频):直接可用
      if (session.controller.value.isLooping != widget.loop) {
        _loopUpdatedDuringInit = false;
        unawaited(session.controller.setLooping(widget.loop));
      }
      if (widget.autoplay &&
          !session.controller.value.isPlaying &&
          !_pausedByRouteOverlay &&
          !_pausedByDynamicSuspension) {
        unawaited(session.controller.play());
      }
      if (widget.autoResize) {
        final real = session.controller.value.aspectRatio;
        if (real > 0) {
          VideoSessionRegistry.knownAspectRatios[url] = real;
          if (fromLifecycle) {
            _displayAspectRatio = real;
          }
        }
      }
      if (!fromLifecycle && _isCurrentInit(gen, lease)) {
        setState(() {});
        _maybeApplyRealAspectRatio();
      }
      return;
    }

    try {
      await _prepareController(lease, gen, url: url);
    } catch (error, stackTrace) {
      if (!_isCurrentInit(gen, lease)) {
        _detachSpecificLease(lease);
        return;
      }
      // AVFoundation 平台直连失败时，按需探测服务端是否不支持 HTTP Byte-Range；
      // 确认为 200 OK 媒体流时切到本机回环流式 Range 代理重试一次。
      var leaseDetachedForFallback = false;
      if (cachedUri == null && compat.canFallbackNoRange(url)) {
        final httpHeaders = session.controller.httpHeaders;
        VideoSessionRegistry.evict(session);
        _detachSpecificLease(lease);
        leaseDetachedForFallback = true;
        final cancel = _fallbackCancel = CancelToken();
        final fallback = await compat.resolveNoRangeFallback(
          url,
          httpHeaders: httpHeaders,
          cancelToken: cancel,
        );
        if (identical(_fallbackCancel, cancel)) {
          _fallbackCancel = null;
        }
        if (!_isCurrentInit(gen)) {
          unawaited(fallback?.dispose());
          return;
        }
        if (fallback != null) {
          final retryLease = _attachSession(
            url: url,
            mimeType: mimeType,
            playableUri: fallback.uri,
            onRelease: fallback.dispose,
          );
          final retrySession = retryLease.session;
          try {
            if (!retrySession.isInitialized) {
              await _prepareController(retryLease, gen, url: url);
            } else {
              await _applyLatestLoopPreference(retryLease, gen);
              if (_isCurrentInit(gen, retryLease) &&
                  widget.autoplay &&
                  !retrySession.controller.value.isPlaying &&
                  !_pausedByRouteOverlay &&
                  !_pausedByDynamicSuspension) {
                unawaited(retrySession.controller.play());
              }
            }
            if (!_isCurrentInit(gen, retryLease)) {
              _detachSpecificLease(retryLease);
              return;
            }
            setState(() {});
            _maybeApplyRealAspectRatio();
            return;
          } catch (fallbackError, fallbackStackTrace) {
            if (!_isCurrentInit(gen, retryLease)) {
              _detachSpecificLease(retryLease);
              return;
            }
            VideoSessionRegistry.evict(retrySession);
            _detachSpecificLease(retryLease);
            AppLogger.error(
              '无 Range 回退初始化仍失败',
              tag: 'Video',
              error: fallbackError,
              stackTrace: fallbackStackTrace,
              fields: {
                'event': 'video_init_fallback_failed',
                'url': url,
                'fallbackUrl': fallback.uri.toString(),
                'mime': ?mimeType,
              },
            );
            setState(() => _error = fallbackError);
            return;
          }
        }
      }

      if (leaseDetachedForFallback) {
        // 已主动释放旧 lease 进入无 Range 探测且返回 null（例如服务端支持 206）：
        // 仅校验仍在当前代际，不再比对已释放的旧 lease，确保原始错误正常交由 errorBuilder 展示。
        if (!_isCurrentInit(gen)) {
          return;
        }
      } else {
        if (!_isCurrentInit(gen, lease)) {
          _detachSpecificLease(lease);
          return;
        }
        VideoSessionRegistry.evict(session);
      }

      // 平台差异排查的关键线索:AVFoundation(iOS/macOS)对签名 URL、
      // Content-Type、容器细节远比 ExoPlayer/mpv 挑剔,失败原因只在这里可见
      AppLogger.error(
        '视频初始化失败',
        tag: 'Video',
        error: error,
        stackTrace: stackTrace,
        fields: {
          'event': 'video_init_failed',
          'url': url,
          'mime': ?mimeType,
        },
      );
      setState(() => _error = error);
      return;
    }

    if (!_isCurrentInit(gen, lease)) {
      _detachSpecificLease(lease);
      return;
    }
    setState(() {});
    _maybeApplyRealAspectRatio();
  }

  /// inline build 实际消费的 controller 状态指纹。播放中 controller 每
  /// ~500ms tick 一次(position 变化),但 inline 结构只依赖这几个字段
  /// (进度/时长归控制条自己的 ValueListenableBuilder 管)—— 指纹不变
  /// 就跳过 setState,滚动路径上不为无关 tick 重建整棵播放器子树。
  int _buildFingerprint() {
    final value = _session?.controller.value;
    if (value == null) return 0;
    final posterVisible =
        !value.isPlaying && value.position == Duration.zero;
    return Object.hash(value.isInitialized, value.isPlaying, posterVisible,
        value.aspectRatio);
  }

  int _lastFingerprint = 0;

  /// controller 状态驱动的重建(session 可能被其他租户操作,如全屏页
  /// 改播放态,inline 的封面/占位判断要跟上)。带指纹短路。
  void _onSessionTick() {
    if (!mounted) return;
    final fingerprint = _buildFingerprint();
    if (fingerprint == _lastFingerprint) return;
    _lastFingerprint = fingerprint;
    setState(() {});
  }

  /// 全屏进/出各重建一次(Texture ↔ 占位切换)。暂停态没有 controller
  /// tick,必须显式监听,否则退出全屏后 inline 卡在占位。
  void _onFullscreenChanged() {
    if (mounted) setState(() {});
  }

  /// 初始化完成后把展示比例安全地展开为实测比例。
  ///
  /// - 记忆命中(比例差 < 1%):零布局变化,什么都不用做;
  /// - 静止:更新为实测比例，由列表引擎处理阅读位置;
  /// - 滚动中:保持占位比例(视频暂以 letterbox 居中显示,不变形),
  ///   滚停后下一帧再更新，避免在滚动通知期间触发布局。
  void _maybeApplyRealAspectRatio() {
    if (!widget.autoResize || !mounted) return;
    final real = _controller?.value.aspectRatio;
    if (real == null || real <= 0) return;
    VideoSessionRegistry.knownAspectRatios[widget.url] = real;
    if ((real - _displayAspectRatio).abs() < 0.01) return;

    final position = Scrollable.maybeOf(context)?.position;
    final notifier = position?.isScrollingNotifier;
    if (notifier == null || !notifier.value) {
      _applyRealAspectRatio();
      return;
    }

    if (_scrollIdleListener != null) return; // 已在等滚停
    final scheduledGen = _initGeneration;
    void listener() {
      if (notifier.value) return;
      notifier.removeListener(listener);
      _scrollIdleListener = null;
      _scrollIdleNotifier = null;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && scheduledGen == _initGeneration) {
          _applyRealAspectRatio();
        }
      });
    }

    _scrollIdleNotifier = notifier;
    _scrollIdleListener = listener;
    notifier.addListener(listener);
  }

  void _applyRealAspectRatio() {
    final real = _controller?.value.aspectRatio;
    if (real == null || real <= 0) return;
    if ((real - _displayAspectRatio).abs() < 0.01) return;
    setState(() => _displayAspectRatio = real);
  }

  Widget? get _placeholder =>
      widget.poster != null ? Center(child: widget.poster) : null;

  @override
  Widget build(BuildContext context) {
    final session = _session;

    Widget? child;
    if (_error != null) {
      final errorBuilder = widget.errorBuilder;
      if (errorBuilder != null) {
        child = errorBuilder(context, widget.url, _error);
      }
    } else if (session != null && session.isInitialized) {
      if (session.isFullscreen) {
        // 全屏路由在场:inline 不画 Texture(单附着最稳),只留封面/黑底
        child = ColoredBox(
          color: FluxSwatches.black,
          child: _placeholder ?? const SizedBox.expand(),
        );
      } else {
        child = Stack(
          fit: StackFit.expand,
          children: [
            const ColoredBox(color: FluxSwatches.black),
            Center(
              child: AspectRatio(
                aspectRatio: session.controller.value.aspectRatio,
                child: VideoPlaybackSurface(controller: session.controller),
              ),
            ),
            // 出画前露封面,播放/seek 过即淡出(硬切会闪一帧)
            if (widget.poster != null)
              IgnorePointer(
                child: AnimatedOpacity(
                  opacity: (!session.controller.value.isPlaying &&
                          session.controller.value.position ==
                              Duration.zero)
                      ? 1
                      : 0,
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeOut,
                  child: _placeholder,
                ),
              ),
            MediaControlsOverlay(
              session: session,
              isFullscreen: false,
              onFullscreenToggle: () {
                unawaited(FullscreenVideoPage.open(context, session));
              },
            ),
          ],
        );
      }
    } else {
      child = _placeholder;

      final loadingBuilder = widget.loadingBuilder;
      if (loadingBuilder != null) {
        child = loadingBuilder(
          context,
          widget.url,
          child ?? const SizedBox.shrink(),
        );
      }
    }

    // 展示比例由 [_displayAspectRatio] 统一供给:初始 = 记忆值/占位值,
    // 真实比例由 [_maybeApplyRealAspectRatio] 在滚动结束后应用。
    return AspectRatio(aspectRatio: _displayAspectRatio, child: child);
  }
}
