import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:video_player/video_player.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../../l10n/s.dart';
import '../../services/app_logger.dart';
import '../../services/discourse/discourse_service.dart';
import '../../services/live_photo/live_photo_cache.dart';
import '../../services/navigation/app_route_observer.dart';
import '../../services/request_cancellation.dart';
import '../content/discourse_html_content/image_utils.dart';
import 'controls/media_overlay_style.dart';
import 'video/video_playback_surface.dart';
import 'video/video_player_session.dart';

/// 本地片段只能由选图流程显式创建，帖子里的地址始终按网络资源处理。
@immutable
class LivePhotoSource {
  const LivePhotoSource.network(this.motion) : local = false;
  const LivePhotoSource.file(this.motion) : local = true;

  final String motion;
  final bool local;

  @override
  bool operator ==(Object other) =>
      other is LivePhotoSource &&
      motion == other.motion &&
      local == other.local;

  @override
  int get hashCode => Object.hash(motion, local);
}

Future<String> resolveLivePhotoUrl(String url) async {
  final resolved = DiscourseImageUtils.isUploadUrl(url)
      ? await DiscourseImageUtils.resolveUploadUrl(url)
      : url;
  // 仅在 Live 消费时补全上传缓存中的相对地址，不改写公共缓存。
  final mediaUrl = resolved == null
      ? null
      : ResolvedUploadUrl(url: resolved).mediaUrl();
  final uri = mediaUrl == null ? null : Uri.tryParse(mediaUrl);
  if (uri == null || !(uri.isScheme('http') || uri.isScheme('https'))) {
    throw StateError('Live 图片地址无法解析');
  }
  return mediaUrl!;
}

/// 正文、上传预览和图片查看器共用的单次播放生命周期。
class LivePhotoPlayback extends StatefulWidget {
  const LivePhotoPlayback({
    super.key,
    required this.source,
    required this.builder,
    this.enabled = true,
    this.prepareOnVisible = false,
  });

  final LivePhotoSource source;
  final bool enabled;
  final bool prepareOnVisible;
  final Widget Function(BuildContext, LivePhotoPlaybackState) builder;

  @override
  State<LivePhotoPlayback> createState() => LivePhotoPlaybackState();
}

class LivePhotoPlaybackState extends State<LivePhotoPlayback>
    with WidgetsBindingObserver, RouteAware {
  final _visibilityKey = UniqueKey();
  Future<VideoPlayerController>? _initializing;
  VideoPlayerController? _controller;
  CancelToken? _resourceCancellation;
  Timer? _prepareDelay;
  Timer? _busyDelay;
  Timer? _playDeadline;
  Stopwatch? _playElapsed;
  int _intent = 0;
  int _generation = 0;
  bool _loading = false;
  bool _showLoading = false;
  bool _requestedPlay = false;
  bool _playing = false;
  bool _failed = false;
  bool _visible = true;
  bool _visibilityKnown = false;
  String? _playbackUrl;
  String _stage = 'resolve';
  String? _resolution;
  ModalRoute<dynamic>? _route;

  VideoPlayerController? get controller => _controller;
  bool get playing => _playing;
  bool get loading => _loading;
  bool get showLoading => _showLoading;
  bool get failed => _failed;

  void _log(String event, String message, {Object? error, StackTrace? stack}) {
    final fields = <String, dynamic>{
      'type': 'media',
      'event': event,
      'local': widget.source.local,
      'stage': _stage,
      if (_resolution != null) 'resolution': _resolution,
      if (!widget.source.local) 'motion': widget.source.motion,
      if (_playbackUrl != null) 'playbackUrl': _playbackUrl,
      if (error != null) ...{
        'elapsedMs': _playElapsed?.elapsedMilliseconds,
        'initialized': _controller?.value.isInitialized,
        'isPlaying': _controller?.value.isPlaying,
        'isBuffering': _controller?.value.isBuffering,
        'positionMs': _controller?.value.position.inMilliseconds,
      },
      if (event == 'live_photo_ready')
        'durationMs': _controller?.value.duration.inMilliseconds,
    };
    if (error == null) {
      AppLogger.info(message, tag: 'LivePhoto', fields: fields);
    } else {
      AppLogger.error(
        message,
        tag: 'LivePhoto',
        error: error,
        stackTrace: stack,
        fields: fields,
      );
    }
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != _route) {
      appRouteObserver.unsubscribe(this);
      _route?.animation?.removeStatusListener(_onRouteStatus);
      _route = route;
      if (route != null) appRouteObserver.subscribe(this, route);
      route?.animation?.addStatusListener(_onRouteStatus);
    }
    _schedulePreparation();
  }

  void _onRouteStatus(AnimationStatus status) {
    if (status == AnimationStatus.reverse) {
      stop();
      _release();
    } else if (status == AnimationStatus.completed) {
      _schedulePreparation();
    }
  }

  @override
  void didUpdateWidget(covariant LivePhotoPlayback oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) {
      stop();
      _release();
      _failed = false;
    } else if (!widget.enabled && oldWidget.enabled) {
      stop();
      _release();
    }
    _schedulePreparation();
  }

  void _schedulePreparation() {
    if (!widget.prepareOnVisible ||
        !widget.enabled ||
        !_visibilityKnown ||
        !_visible ||
        !(_route?.isCurrent ?? true) ||
        (_route?.animation?.status != null &&
            _route!.animation!.status != AnimationStatus.completed) ||
        WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed ||
        _initializing != null ||
        _prepareDelay != null) {
      return;
    }
    // 等当前图片落位再准备短片，快速翻页不触发下载。
    _prepareDelay = Timer(const Duration(milliseconds: 200), () {
      _prepareDelay = null;
      if (!mounted ||
          !_visible ||
          !widget.enabled ||
          !(_route?.isCurrent ?? true)) {
        return;
      }
      unawaited(_prepare());
    });
  }

  Future<void> _prepare() async {
    try {
      await (_initializing ??= _initialize(prefetch: true));
    } catch (_) {
      // 预备失败保留静态封面，用户点击时重新尝试。
    }
  }

  Future<VideoPlayerController> _initialize({bool prefetch = false}) async {
    final generation = _generation;
    final elapsed = Stopwatch()..start();
    final cancellation = _resourceCancellation = CancelToken();
    // 包含短链解析、排队和完整文件回退；分段各自超时不能约束整次准备。
    const preparationLimit = Duration(seconds: 30);
    final deadline = Timer(preparationLimit, () {
      cancellation.cancel(TimeoutException('Live 图片资源准备超时', preparationLimit));
    });
    _playbackUrl = null;
    _stage = 'resolve';
    try {
      final source = widget.source;
      _resolution = source.local
          ? 'file'
          : !DiscourseImageUtils.isUploadUrl(source.motion)
          ? 'direct'
          : DiscourseImageUtils.getCachedUploadUrl(source.motion) != null
          ? 'cache'
          : 'lookup';
      final url = source.local
          ? null
          : await _whileActive(
              resolveLivePhotoUrl(source.motion),
              cancellation,
            );
      cancellation.throwIfCancellationRequested();
      final resolveMs = elapsed.elapsedMilliseconds;
      _playbackUrl = url;
      _stage = 'download';
      _log('live_photo_load_started', 'Live 图片开始准备视频');
      final resource = source.local
          ? LivePhotoResource(File(source.motion).absolute.uri)
          : await _whileActive(
              LivePhotoCache.instance.open(
                url!,
                cancellation: cancellation,
                prefetch: prefetch && !_loading,
              ),
              cancellation,
            );
      if (!mounted || generation != _generation) throw StateError('Live 图片已关闭');
      final resourceMs = elapsed.elapsedMilliseconds - resolveMs;
      _stage = 'initialize';
      var controller = _createController(resource);
      try {
        await _initializeController(controller, cancellation);
      } catch (_) {
        // 某些后端无法消费本机 HTTP 时沿用本地文件兼容路径；已有分段复用。
        cancellation.throwIfCancellationRequested();
        if (resource.isFile) rethrow;
        controller.removeListener(_tick);
        unawaited(controller.dispose());
        _controller = null;
        _stage = 'local_fallback';
        final file = await _whileActive(
          LivePhotoCache.instance.load(
            url!,
            cancellation: cancellation,
            prefetch: prefetch,
          ),
          cancellation,
        );
        cancellation.throwIfCancellationRequested();
        controller = _createController(LivePhotoResource(file.absolute.uri));
        await _initializeController(controller, cancellation);
      }
      if (!mounted || generation != _generation) throw StateError('Live 图片已关闭');
      await _whileActive(controller.setVolume(0), cancellation);
      cancellation.throwIfCancellationRequested();
      // 静音的播放表面提前挂载，避免点击后才创建 Android 原生视图。
      if (mounted) setState(() {});
      _log('live_photo_ready', 'Live 图片视频加载完成');
      AppLogger.info(
        'Live 图片准备耗时',
        tag: 'LivePhoto',
        fields: {
          'type': 'performance',
          'event': 'live_photo_prepare_timing',
          'prefetch': prefetch,
          'progressive': !resource.isFile && _stage != 'local_fallback',
          'resolveMs': resolveMs,
          'resourceMs': resourceMs,
          'initializeMs': elapsed.elapsedMilliseconds - resolveMs - resourceMs,
          'totalMs': elapsed.elapsedMilliseconds,
        },
      );
      return controller;
    } catch (_) {
      if (generation == _generation) _release();
      rethrow;
    } finally {
      deadline.cancel();
    }
  }

  // 共享的短链解析不能由单个视图取消，但离开或超时后不再等待它的结果。
  static Future<T> _whileActive<T>(Future<T> task, CancelToken cancellation) =>
      Future.any([
        task,
        cancellation.whenCancel.then<T>((error) => throw error),
      ]);

  VideoPlayerController _createController(LivePhotoResource resource) {
    final options = VideoPlayerOptions(mixWithOthers: true);
    final viewType = videoViewTypeForPlatform(defaultTargetPlatform);
    final controller = resource.isFile
        ? VideoPlayerController.file(
            File.fromUri(resource.uri),
            viewType: viewType,
            videoPlayerOptions: options,
          )
        : VideoPlayerController.networkUrl(
            resource.uri,
            formatHint: VideoFormat.other,
            viewType: viewType,
            videoPlayerOptions: options,
          );
    _controller = controller;
    controller.addListener(_tick);
    return controller;
  }

  Future<void> _initializeController(
    VideoPlayerController controller,
    CancelToken cancellation,
  ) => Future.any([
    controller.initialize(),
    cancellation.whenCancel.then<void>((error) => throw error),
  ]).timeout(const Duration(seconds: 15));

  void _setLoading(bool loading) {
    _loading = loading;
    if (!loading) {
      _busyDelay?.cancel();
      _busyDelay = null;
      _showLoading = false;
    } else if (!_showLoading && _busyDelay == null) {
      // 缓存命中时不闪一下进度圈，真正等待时再反馈。
      _busyDelay = Timer(const Duration(milliseconds: 180), () {
        _busyDelay = null;
        if (mounted && _loading) setState(() => _showLoading = true);
      });
    }
  }

  Future<void> _play() async {
    if (!_visible || !widget.enabled) return;
    _prepareDelay?.cancel();
    _prepareDelay = null;
    if (_playbackUrl != null) LivePhotoCache.instance.prioritize(_playbackUrl!);
    final intent = ++_intent;
    _playElapsed = Stopwatch()..start();
    setState(() {
      _setLoading(true);
      _failed = false;
    });
    try {
      final controller = await (_initializing ??= _initialize());
      if (!mounted || intent != _intent) return;
      _stage = 'play';
      _armPlaybackDeadline();
      await controller.seekTo(Duration.zero);
      if (!mounted || intent != _intent) return;
      // 保持封面，等实际播放进度开始前进再淡入短片。
      // video_player 没有跨平台首帧事件，不能把 initialize 当作已出画面。
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || intent != _intent) return;
      _requestedPlay = true;
      await controller.play();
    } catch (error, stack) {
      if (!mounted || intent != _intent) return;
      _log('live_photo_failed', 'Live 图片加载失败', error: error, stack: stack);
      _release();
      setState(() {
        _setLoading(false);
        _playing = false;
        _requestedPlay = false;
        _failed = true;
      });
    }
  }

  void _tick() {
    final value = _controller?.value;
    if (value == null || !_requestedPlay) return;
    if (value.hasError ||
        (value.duration > Duration.zero && value.position >= value.duration)) {
      stop();
      if (value.hasError) {
        _stage = 'decode';
        _log(
          'live_photo_failed',
          'Live 图片加载失败',
          error: value.errorDescription ?? '视频解码失败',
        );
        _release();
        if (mounted) setState(() => _failed = true);
      }
      return;
    }
    final advancing =
        value.isPlaying && !value.isBuffering && value.position > Duration.zero;
    if (!_playing && advancing) {
      _playDeadline?.cancel();
      AppLogger.info(
        'Live 图片开始呈现动态画面',
        tag: 'LivePhoto',
        fields: {
          'type': 'performance',
          'event': 'live_photo_start_timing',
          'totalMs': _playElapsed?.elapsedMilliseconds,
          'positionMs': value.position.inMilliseconds,
        },
      );
      setState(() {
        _playing = true;
        _setLoading(false);
      });
    } else if (_playing && value.isBuffering != _loading) {
      setState(() => _setLoading(value.isBuffering));
      if (value.isBuffering) {
        _armPlaybackDeadline();
      } else {
        _playDeadline?.cancel();
      }
    }
  }

  void _armPlaybackDeadline() {
    _playDeadline?.cancel();
    _playDeadline = Timer(const Duration(seconds: 15), () {
      if (!mounted || (!_loading && !_requestedPlay)) return;
      _log(
        'live_photo_failed',
        'Live 图片等待播放超时',
        error: TimeoutException('Live 图片播放没有进展'),
      );
      stop();
      _release();
      setState(() => _failed = true);
    });
  }

  void stop() {
    _intent++;
    _requestedPlay = false;
    _playDeadline?.cancel();
    if (mounted && (_loading || _playing)) {
      setState(() {
        _setLoading(false);
        _playing = false;
      });
    }
    unawaited(_controller?.pause());
  }

  void _release({bool rebuild = true}) {
    _prepareDelay?.cancel();
    _prepareDelay = null;
    _busyDelay?.cancel();
    _busyDelay = null;
    _playDeadline?.cancel();
    _requestedPlay = false;
    _resourceCancellation?.cancel('Live 图片资源已释放');
    _resourceCancellation = null;
    _generation++;
    final controller = _controller;
    _controller = null;
    _initializing = null;
    controller?.removeListener(_tick);
    if (mounted && rebuild && controller != null) setState(() {});
    unawaited(controller?.dispose());
  }

  void toggle() {
    if (_playing || _loading) {
      final cancelPreparation = _loading && !_playing;
      stop();
      if (cancelPreparation) _release();
    } else {
      unawaited(_play());
    }
  }

  @override
  void didPushNext() {
    stop();
    _release();
  }

  @override
  void didPopNext() => _schedulePreparation();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) {
      stop();
      _release();
    } else {
      _schedulePreparation();
    }
  }

  @override
  void dispose() {
    _intent++;
    WidgetsBinding.instance.removeObserver(this);
    appRouteObserver.unsubscribe(this);
    _route?.animation?.removeStatusListener(_onRouteStatus);
    _release(rebuild: false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => VisibilityDetector(
    key: _visibilityKey,
    onVisibilityChanged: (info) {
      _visibilityKnown = true;
      _visible = info.visibleFraction > 0;
      if (!_visible) {
        stop();
        _release();
      } else {
        _schedulePreparation();
      }
    },
    child: widget.builder(context, this),
  );
}

/// 小图只显示图标，正文用角标，查看器保留清晰的文字操作入口。
enum LivePhotoControlStyle { icon, badge, viewer }

/// 视觉角标与触控范围分开，状态切换不改变控件尺寸。
class LivePhotoPlayButton extends StatelessWidget {
  const LivePhotoPlayButton({
    super.key,
    required this.playback,
    this.style = LivePhotoControlStyle.badge,
  });
  final LivePhotoPlaybackState playback;
  final LivePhotoControlStyle style;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final tooltip = playback.loading
        ? l10n.common_cancel
        : playback.playing
        ? l10n.livePhoto_stop
        : playback.failed
        ? l10n.livePhoto_playFailed
        : l10n.livePhoto_playHint;
    final viewer = style == LivePhotoControlStyle.viewer;
    final iconOnly = style == LivePhotoControlStyle.icon;
    final pill = MediaOverlayStyle.pill(context, radius: viewer ? 8 : 6);
    final foreground = playback.playing
        ? MediaOverlayStyle.accent(context)
        : MediaOverlayStyle.foreground;
    final iconSize = viewer || iconOnly ? 18.0 : 15.0;
    final background = pill.color!.withValues(alpha: viewer ? .72 : .60);
    return FluxTooltip(
      message: tooltip,
      excludeFromSemantics: true,
      child: Semantics(
        label: tooltip,
        button: true,
        onTap: playback.toggle,
        child: ExcludeSemantics(
          child: FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: playback.toggle,
            style: FluxButtonStyle.fixed(
              foregroundColor: foreground,
              backgroundColor: FluxSwatches.transparent,
              shape: (pill.shape as OutlinedBorder).copyWith(
                side: BorderSide.none,
              ),
              side: BorderSide.none,
              minimumSize: const Size(44, 44),
              padding: EdgeInsets.zero,
              target: FluxDensity.compact,
              textStyle:
                  (viewer
                          ? FluxTheme.of(context).textTheme.labelMedium
                          : FluxTheme.of(context).textTheme.labelSmall)
                      ?.copyWith(
                        fontWeight: FontWeight.w600,
                        letterSpacing: .5,
                      ),
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              padding: EdgeInsets.symmetric(
                horizontal: iconOnly
                    ? 4
                    : viewer
                    ? 10
                    : 7,
                vertical: viewer ? 6 : 4,
              ),
              decoration: ShapeDecoration(
                color: playback.playing
                    ? Color.alphaBlend(
                        foreground.withValues(alpha: .14),
                        background,
                      )
                    : background,
                shape: pill.shape,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox.square(
                    dimension: iconSize,
                    child: playback.showLoading
                        ? Padding(
                            padding: const EdgeInsets.all(1),
                            child: FluxSpinner(
                              size: iconSize - 2,
                              color: foreground,
                            ),
                          )
                        : AppIcon(
                            playback.failed
                                ? AppIcons.reload
                                : AppIcons.livePhoto,
                            size: iconSize,
                            color: foreground,
                            fill: playback.playing ? 1 : 0,
                          ),
                  ),
                  if (!iconOnly) ...[
                    const SizedBox(width: 4),
                    Text(l10n.livePhoto_label),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 原生表面按显示尺寸布局，避免视频像素与设备倍率叠加成巨大表面。
class LivePhotoVideoSurface extends StatelessWidget {
  const LivePhotoVideoSurface({
    super.key,
    required this.controller,
    this.visible = true,
  });
  final VideoPlayerController controller;
  final bool visible;

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: AnimatedOpacity(
      // Flutter 把透明度量化为 8 位 alpha，.001 会取整为 0 并跳过绘制。
      // 至少保留一个 alpha 级，才能在等待首帧时合成并绑定原生播放表面。
      opacity: visible ? 1 : 1 / 255,
      duration: const Duration(milliseconds: 120),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final size = controller.value.size;
          if (size.isEmpty) return const SizedBox.shrink();
          final scale = math.max(
            constraints.maxWidth / size.width,
            constraints.maxHeight / size.height,
          );
          return ClipRect(
            child: OverflowBox(
              minWidth: size.width * scale,
              maxWidth: size.width * scale,
              minHeight: size.height * scale,
              maxHeight: size.height * scale,
              child: VideoPlaybackSurface(controller: controller),
            ),
          );
        },
      ),
    ),
  );
}
