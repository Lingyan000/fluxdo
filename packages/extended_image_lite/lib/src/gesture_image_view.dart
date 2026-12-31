import 'dart:async' show Timer;

import 'package:flutter/widgets.dart';
import 'package:flutter/scheduler.dart';

import 'gesture/gesture_controller.dart';
import 'gesture/gesture_surface.dart';
import 'gesture/slide_page.dart';
import 'image/raw_gesture_image.dart';

typedef _SlideTransform = ({Offset offset, double scale});

/// 失败态构建(AVIF/SVG 嗅探 fallback 由主工程注入)
typedef GestureImageFailedBuilder =
    Widget Function(BuildContext context, ImageGestureController controller);

/// 仅在主图失败后提供。重试期间保留这一层，将 retry 置空直到新流返回。
typedef GestureImageRecovery =
    ({Object error, bool hasPlaceholder, VoidCallback? retry});

/// 主图加载进度构建器。[event] 为 null 表示尚未收到字节进度，或服务端
/// 没有提供可计算的总大小；调用方应回退为不定态进度。
typedef GestureImageProgressBuilder =
    Widget Function(BuildContext context, ImageChunkEvent? event);

/// 手势图片查看组件 —— 持久层栈 + 常驻手势层。
///
/// 替代旧的 `ExtendedImage(mode: gesture)` 用法。与旧架构的本质区别:
/// widget 树一次挂载后不再随 LoadState 切换 —— 缩略图层常驻,原图层
/// 首帧就绪后 150ms 淡入盖上,失败态叠加 fallback 层。两个图层消费
/// 同一 [ImageGestureController] 的 destination rect 数学,切换过程
/// 零位置跳动;进行中的手势(如下滑关闭)不会因加载完成而中断。
///
/// 层栈(自下而上):
/// 1. 缩略图层(placeholder,立即 resolve,常驻到原图淡入完成)
/// 2. 原图层(image,首帧就绪 → 150ms easeOut 淡入)
/// 3. 失败层(failedBuilder)或加载指示(loadingBuilder,无缩略图时)
class GestureImageView extends StatefulWidget {
  static const defaultProgressDelay = Duration(milliseconds: 220);

  const GestureImageView({
    super.key,
    this.image,
    required this.controller,
    this.placeholder,
    this.fit = BoxFit.contain,
    this.filterQuality = FilterQuality.medium,
    this.enableSlideOutPage = false,
    this.inPageView = false,
    this.onDoubleTap,
    this.heroBuilder,
    this.failedBuilder,
    this.contentBuilder,
    this.decodeFallbackBuilder,
    this.recoveryBuilder,
    this.loadingBuilder,
    this.progressBuilder,
    this.progressDelay = defaultProgressDelay,
    this.onImageLoaded,
  }) : assert(image != null || contentBuilder != null);

  /// 自绘内容由 [contentBuilder] 提供，无需创建或解析图片流。
  final ImageProvider? image;

  /// 缩略图 provider(占位层,通常命中帖内已解码缓存)
  final ImageProvider? placeholder;

  final ImageGestureController controller;
  final BoxFit fit;
  final FilterQuality filterQuality;
  final bool enableSlideOutPage;
  final bool inPageView;
  final SurfaceDoubleTap? onDoubleTap;

  /// Hero 包装(原 heroBuilderForSlidingPage 语义:包在图层之外、
  /// slide Transform 之内,保证 pop 飞行几何正确)
  final Widget Function(Widget child)? heroBuilder;

  /// 主图解码失败时叠加的 fallback 层(缩略图层保持在底下)
  final GestureImageFailedBuilder? failedBuilder;

  /// 已知为矢量等非位图内容时直接展示，复用外层 Hero 和手势容器。
  final GestureImageFailedBuilder? contentBuilder;

  /// 将解码异常交给宿主；异常可携带已下载内容，避免兜底重复请求。
  final Widget Function(BuildContext, ImageGestureController, Object?)?
  decodeFallbackBuilder;

  /// 宿主可在此提供原位恢复操作，优先于静态失败层。
  final Widget Function(BuildContext, GestureImageRecovery)? recoveryBuilder;

  /// 无缩略图且主图未就绪时的加载指示。
  final WidgetBuilder? loadingBuilder;

  /// 主图未就绪时的下载进度层。与 [loadingBuilder] 不同，即使缩略图已
  /// 显示也会叠加，适合在缩略图上表达原图下载进度。
  final GestureImageProgressBuilder? progressBuilder;

  /// 有缩略图占位时延迟显露进度指示器的时长：本地磁盘缓存解码（通常 15~60ms）
  /// 在此窗口内出首帧，避免每次点开图片正中央闪一下黑圈菊花。
  final Duration progressDelay;

  /// 主图首帧就绪回调(供 viewer 缓存尺寸做智能双击缩放)
  final void Function(ImageInfo info)? onImageLoaded;

  @override
  State<GestureImageView> createState() => _GestureImageViewState();
}

class _GestureImageViewState extends State<GestureImageView>
    with SingleTickerProviderStateMixin {
  ImageStream? _mainStream;
  ImageStreamListener? _mainListener;
  ImageInfo? _mainInfo;
  // 下载可能每帧上报多次。进度环出现前只记录最新值，出现后只更新进度层。
  final _mainChunkEvent = ValueNotifier<ImageChunkEvent?>(null);
  bool _mainFailed = false;
  Object? _mainError;
  bool _mainFirstFrameNotified = false;
  Timer? _progressDelayTimer;
  bool _progressRevealed = false;

  ImageStream? _placeholderStream;
  ImageStreamListener? _placeholderListener;
  ImageInfo? _placeholderInfo;
  ImageStreamCompleterHandle? _mainKeepAliveHandle;
  ImageStreamCompleterHandle? _placeholderKeepAliveHandle;

  /// 局部驱动原图/缩略图层重绘，避免动图逐帧回调触发整棵 GestureImageView 子树 rebuild。
  final ValueNotifier<ImageInfo?> _mainInfoNotifier = ValueNotifier<ImageInfo?>(
    null,
  );
  final ValueNotifier<ImageInfo?> _placeholderInfoNotifier =
      ValueNotifier<ImageInfo?>(null);

  /// 仅当 slideOffset / slideScale 实际变化时才通知，隔离纯缩放/平移手势的无效重建。
  late final ValueNotifier<_SlideTransform> _slideTransform =
      ValueNotifier<_SlideTransform>((
        offset: widget.controller.slideOffset,
        scale: widget.controller.slideScale,
      ));
  ImageGestureController? _observedSlideController;
  ExtendedImageSlidePageState? _slidePageState;
  bool _tickerEnabled = true;
  bool _inLifecycleResolve = false;

  late final AnimationController _fadeController = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 150),
  );
  late final Animation<double> _fadeAnimation = _fadeController.drive(
    CurveTween(curve: Curves.easeOut),
  );

  /// 淡入完成后不再绘制缩略图层
  bool get _placeholderRetired =>
      _fadeController.isCompleted && _mainInfo != null;

  @override
  void initState() {
    super.initState();
    _syncSlideObserver();
    _fadeController.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        // 淡入结束,立即退订并释放缩略图流与位图句柄,再一次性收掉缩略图层
        _retirePlaceholderIfDone();
        if (!_inLifecycleResolve) {
          setState(() {});
        }
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final prevSlidePage = _slidePageState;
    _slidePageState = widget.enableSlideOutPage
        ? context.findAncestorStateOfType<ExtendedImageSlidePageState>()
        : null;
    if (prevSlidePage != null && !identical(prevSlidePage, _slidePageState)) {
      _observedSlideController?.removeListener(_handleSlideControllerChanged);
      _observedSlideController = null;
      prevSlidePage.detachGestureController(widget.controller);
      _syncSlideObserver();
    }
    _tickerEnabled = TickerMode.valuesOf(context).enabled;
    if (widget.contentBuilder == null) _resolveStreams();
  }

  @override
  void didUpdateWidget(GestureImageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller ||
        oldWidget.enableSlideOutPage != widget.enableSlideOutPage) {
      if (oldWidget.controller != widget.controller ||
          (oldWidget.enableSlideOutPage && !widget.enableSlideOutPage)) {
        // 先解除对旧控制器的监听，再触发 SlidePage 复位旧控制器，避免更新期收到旧回调。
        _observedSlideController?.removeListener(_handleSlideControllerChanged);
        _observedSlideController = null;
        _slidePageState?.detachGestureController(oldWidget.controller);
      }
      if (oldWidget.enableSlideOutPage != widget.enableSlideOutPage) {
        _slidePageState = widget.enableSlideOutPage
            ? context.findAncestorStateOfType<ExtendedImageSlidePageState>()
            : null;
      }
      _syncSlideObserver();
    }

    if (widget.image != oldWidget.image ||
        (widget.contentBuilder == null) != (oldWidget.contentBuilder == null) ||
        widget.placeholder != oldWidget.placeholder) {
      if (widget.image != oldWidget.image ||
          (widget.contentBuilder == null) !=
              (oldWidget.contentBuilder == null)) {
        // 主图换代:回到未就绪状态重新淡入
        _mainFailed = false;
        _mainError = null;
        _mainFirstFrameNotified = false;
        _mainChunkEvent.value = null;
        _cancelProgressReveal();
        _fadeController.value = 0.0;
        _replaceMainInfo(null);
      }
      if (widget.contentBuilder == null) {
        _resolveStreams();
      } else {
        _detachMainStream();
        _detachPlaceholderStream();
        _replaceMainInfo(null);
        _replacePlaceholderInfo(null);
      }
    }
  }

  void _retryMain() {
    if (!mounted || !_mainFailed) return;
    setState(() {
      // 只换主图流，保留当前缩略图、缩放和正在进行的手势。
      _detachMainStream();
      _mainFailed = false;
      _mainFirstFrameNotified = false;
      _replaceMainInfo(null);
      _fadeController.value = 0;
      _resolveStreams();
    });
  }

  void _syncSlideObserver() {
    final target = widget.enableSlideOutPage ? widget.controller : null;
    if (!identical(_observedSlideController, target)) {
      _observedSlideController?.removeListener(_handleSlideControllerChanged);
      _observedSlideController = target;
      _observedSlideController?.addListener(_handleSlideControllerChanged);
    }
    final next = target == null
        ? (offset: Offset.zero, scale: 1.0)
        : (offset: target.slideOffset, scale: target.slideScale);
    if (_slideTransform.value != next) {
      _slideTransform.value = next;
    }
  }

  void _handleSlideControllerChanged() {
    final controller = _observedSlideController;
    if (controller == null) return;
    final next = (offset: controller.slideOffset, scale: controller.slideScale);
    if (_slideTransform.value != next) {
      _slideTransform.value = next;
    }
  }

  void _retirePlaceholderIfDone() {
    if (!_placeholderRetired || _mainFailed) return;
    _detachPlaceholderStream();
    _replacePlaceholderInfo(null);
  }

  void _cancelProgressReveal() {
    _progressDelayTimer?.cancel();
    _progressDelayTimer = null;
    _progressRevealed = false;
  }

  void _armProgressRevealIfNeeded() {
    if (_mainInfo != null ||
        _mainFailed ||
        (_mainError != null && widget.recoveryBuilder != null) ||
        widget.progressBuilder == null) {
      _cancelProgressReveal();
      return;
    }
    if (_progressRevealed || _progressDelayTimer != null) return;
    final delay = widget.placeholder != null
        ? widget.progressDelay
        : (widget.progressDelay > const Duration(milliseconds: 80)
              ? const Duration(milliseconds: 80)
              : widget.progressDelay);
    if (delay <= Duration.zero) {
      _progressRevealed = true;
      return;
    }
    _progressDelayTimer = Timer(delay, () {
      _progressDelayTimer = null;
      if (!mounted || _mainInfo != null || _mainFailed) return;
      setState(() => _progressRevealed = true);
    });
  }

  void _resolveStreams() {
    final ImageConfiguration configuration = createLocalImageConfiguration(
      context,
    );
    _inLifecycleResolve = true;
    try {
      if (!_tickerEnabled && _mainInfo != null) {
        // TickerMode 停用且已有当前静帧：保活 completer 后退订流，暂停动图解码与逐帧刷新。
        _pauseMainStream();
      } else {
        final ImageStream newMainStream = widget.image!.resolve(configuration);
        final previousMainKeepAlive = _mainKeepAliveHandle;
        _mainKeepAliveHandle = null;
        try {
          if (newMainStream.key != _mainStream?.key) {
            _detachMainStream(releaseKeepAlive: false);
            _mainStream = newMainStream;
            _mainListener = ImageStreamListener(
              _handleMainFrame,
              onChunk: _handleMainChunk,
              onError: _handleMainError,
            );
            newMainStream.addListener(_mainListener!);
          }
          if (!_tickerEnabled && _mainInfo != null) {
            _pauseMainStream();
          }
        } finally {
          previousMainKeepAlive?.dispose();
        }
      }

      final ImageProvider? placeholder = widget.placeholder;
      if (placeholder == null || (_placeholderRetired && !_mainFailed)) {
        _detachPlaceholderStream();
        _replacePlaceholderInfo(null);
      } else if (!_tickerEnabled && _placeholderInfo != null) {
        _pausePlaceholderStream();
      } else {
        final ImageStream newPlaceholderStream = placeholder.resolve(
          configuration,
        );
        final previousPlaceholderKeepAlive = _placeholderKeepAliveHandle;
        _placeholderKeepAliveHandle = null;
        try {
          if (newPlaceholderStream.key != _placeholderStream?.key) {
            _detachPlaceholderStream(releaseKeepAlive: false);
            _placeholderStream = newPlaceholderStream;
            _placeholderListener = ImageStreamListener(
              _handlePlaceholderFrame,
              // 缩略图失败静默:主图路径不受影响
              onError: (Object exception, StackTrace? stackTrace) {},
            );
            newPlaceholderStream.addListener(_placeholderListener!);
          }
          if (!_tickerEnabled && _placeholderInfo != null) {
            _pausePlaceholderStream();
          }
        } finally {
          previousPlaceholderKeepAlive?.dispose();
        }
      }
      _armProgressRevealIfNeeded();
    } finally {
      _inLifecycleResolve = false;
    }
  }

  void _handleMainFrame(ImageInfo info, bool synchronousCall) {
    final wasMainNull = _mainInfo == null;
    final wasFailed = _mainFailed;
    final wasProgressRevealed = _progressRevealed;

    _cancelProgressReveal();
    _replaceMainInfo(info);
    _mainChunkEvent.value = null;
    _mainFailed = false;
    _mainError = null;
    if (!_mainFirstFrameNotified) {
      _mainFirstFrameNotified = true;
      widget.onImageLoaded?.call(info);
      // 首帧就绪后下一帧再起淡入:让首帧完成光栅化/纹理上传,
      // 上传卡顿藏在缩略图仍然全量显示的时刻
      if (synchronousCall) {
        // 同步命中缓存(如返回复看):无需淡入,直接就绪并释放缩略图
        _fadeController.value = 1.0;
        _retirePlaceholderIfDone();
      } else {
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (mounted &&
              _mainInfo != null &&
              widget.contentBuilder == null &&
              !_mainFailed) {
            _fadeController.forward();
          }
        });
      }
    } else if (synchronousCall && _placeholderRetired) {
      _retirePlaceholderIfDone();
    }

    if (!_tickerEnabled && !synchronousCall) {
      _pauseMainStream();
    }

    final needsOuterRebuild = wasMainNull || wasFailed || wasProgressRevealed;
    if (mounted &&
        !synchronousCall &&
        !_inLifecycleResolve &&
        needsOuterRebuild) {
      setState(() {});
    }
  }

  void _handleMainChunk(ImageChunkEvent event) {
    if (_mainInfo == null && !_mainFailed) _mainChunkEvent.value = event;
  }

  void _handleMainError(Object exception, StackTrace? stackTrace) {
    _mainError = exception;
    _cancelProgressReveal();
    _mainChunkEvent.value = null;
    _mainFailed = true;
    if (mounted && !_inLifecycleResolve) {
      setState(() {});
    }
  }

  void _handlePlaceholderFrame(ImageInfo info, bool synchronousCall) {
    final wasPlaceholderNull = _placeholderInfo == null;
    _replacePlaceholderInfo(info);
    if (!_tickerEnabled && !synchronousCall) {
      _pausePlaceholderStream();
    }
    final needsOuterRebuild =
        wasPlaceholderNull &&
        _mainInfo == null &&
        ((_mainError != null && widget.recoveryBuilder != null) ||
            (!_mainFailed &&
                widget.progressBuilder == null &&
                widget.loadingBuilder != null));
    if (mounted &&
        !synchronousCall &&
        !_inLifecycleResolve &&
        needsOuterRebuild) {
      setState(() {});
    }
  }

  void _replaceMainInfo(ImageInfo? info) {
    if (identical(info, _mainInfo)) {
      return;
    }
    final old = _mainInfo;
    _mainInfo = info;
    _mainInfoNotifier.value = info;
    _retireInfo(old);
  }

  void _replacePlaceholderInfo(ImageInfo? info) {
    if (identical(info, _placeholderInfo)) {
      return;
    }
    final old = _placeholderInfo;
    _placeholderInfo = info;
    _placeholderInfoNotifier.value = info;
    _retireInfo(old);
  }

  /// 已建 widget 中仍被引用的退役帧(动图逐帧替换时产生)
  final List<ImageInfo> _retiredInfos = [];
  bool _retireFlushScheduled = false;

  /// 延迟两帧再 dispose 被替换的 ImageInfo:widget 配置里传的是裸
  /// ui.Image 句柄,Hero 飞行 shuttle 捕获的旧 widget 树可能晚一两帧
  /// 才挂载(createRenderObject 时 clone)—— 立即 dispose 会在动图
  /// (逐帧替换)+ 开合飞行的组合下命中 "Cannot clone a disposed
  /// image"。挂载后 RenderObject 持有自己的 clone,不受影响。
  void _retireInfo(ImageInfo? info) {
    if (info == null) {
      return;
    }
    _retiredInfos.add(info);
    _scheduleRetireFlush();
  }

  void _scheduleRetireFlush() {
    if (_retireFlushScheduled || _retiredInfos.isEmpty) {
      return;
    }
    _retireFlushScheduled = true;
    final scheduler = SchedulerBinding.instance;
    // 两级 post-frame = 至少隔一整帧；显式 ensureVisualUpdate 防止淡入结束或
    // 切换内容后界面进入静态空闲不再排帧，导致退役缩略图/旧帧句柄长期滞留。
    scheduler.addPostFrameCallback((_) {
      if (_retiredInfos.isEmpty) {
        _retireFlushScheduled = false;
        return;
      }
      scheduler.addPostFrameCallback((_) {
        _retireFlushScheduled = false;
        for (final info in _retiredInfos) {
          info.dispose();
        }
        _retiredInfos.clear();
      });
      scheduler.ensureVisualUpdate();
    });
    scheduler.ensureVisualUpdate();
  }

  void _pauseMainStream() {
    if (_mainListener == null) return;
    final completer = _mainStream?.completer;
    if (completer != null && _mainKeepAliveHandle == null) {
      _mainKeepAliveHandle = completer.keepAlive();
    }
    _mainStream?.removeListener(_mainListener!);
    _mainStream = null;
    _mainListener = null;
  }

  void _releaseMainKeepAlive() {
    _mainKeepAliveHandle?.dispose();
    _mainKeepAliveHandle = null;
  }

  void _detachMainStream({bool releaseKeepAlive = true}) {
    if (_mainListener != null) {
      _mainStream?.removeListener(_mainListener!);
    }
    _mainStream = null;
    _mainListener = null;
    if (releaseKeepAlive) {
      _releaseMainKeepAlive();
    }
  }

  void _pausePlaceholderStream() {
    if (_placeholderListener == null) return;
    final completer = _placeholderStream?.completer;
    if (completer != null && _placeholderKeepAliveHandle == null) {
      _placeholderKeepAliveHandle = completer.keepAlive();
    }
    _placeholderStream?.removeListener(_placeholderListener!);
    _placeholderStream = null;
    _placeholderListener = null;
  }

  void _releasePlaceholderKeepAlive() {
    _placeholderKeepAliveHandle?.dispose();
    _placeholderKeepAliveHandle = null;
  }

  void _detachPlaceholderStream({bool releaseKeepAlive = true}) {
    if (_placeholderListener != null) {
      _placeholderStream?.removeListener(_placeholderListener!);
    }
    _placeholderStream = null;
    _placeholderListener = null;
    if (releaseKeepAlive) {
      _releasePlaceholderKeepAlive();
    }
  }

  @override
  void dispose() {
    _observedSlideController?.removeListener(_handleSlideControllerChanged);
    _observedSlideController = null;
    _slidePageState?.detachGestureController(widget.controller);
    _slidePageState = null;
    _cancelProgressReveal();
    _detachMainStream();
    _detachPlaceholderStream();
    _mainInfo?.dispose();
    _mainInfo = null;
    _placeholderInfo?.dispose();
    _placeholderInfo = null;
    for (final info in _retiredInfos) {
      info.dispose();
    }
    _retiredInfos.clear();
    _mainInfoNotifier.dispose();
    _placeholderInfoNotifier.dispose();
    _mainChunkEvent.dispose();
    _slideTransform.dispose();
    _fadeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ImageGestureController controller = widget.controller;
    final showRecovery = _mainError != null && widget.recoveryBuilder != null;
    final bool showFailed =
        showRecovery ||
        (_mainFailed &&
            (widget.failedBuilder != null ||
                widget.decodeFallbackBuilder != null));
    final bool isLoading =
        widget.contentBuilder == null &&
        !showFailed &&
        _mainInfo == null &&
        !_mainFailed;
    final bool showProgress =
        isLoading && widget.progressBuilder != null && _progressRevealed;
    final bool showLoading =
        isLoading &&
        widget.progressBuilder == null &&
        _placeholderInfo == null &&
        widget.loadingBuilder != null;

    Widget layers = Stack(
      fit: StackFit.expand,
      children: [
        // 缩略图层:常驻到原图淡入完成(失败态也保底显示); 局部监听避免动图帧重建整树
        if (widget.contentBuilder == null && (!_placeholderRetired || showFailed))
          ValueListenableBuilder<ImageInfo?>(
            valueListenable: _placeholderInfoNotifier,
            builder: (context, info, _) {
              if (info == null) return const SizedBox.shrink();
              return RawGestureImage(
                controller: controller,
                image: info.image,
                scale: info.scale,
                fit: widget.fit,
                filterQuality: widget.filterQuality,
              );
            },
          ),
        // 原图层:首帧就绪后淡入; 动图逐帧刷新仅局部更新本层
        if (widget.contentBuilder == null && !showFailed)
          ValueListenableBuilder<ImageInfo?>(
            valueListenable: _mainInfoNotifier,
            builder: (context, info, _) {
              if (info == null) return const SizedBox.shrink();
              return RawGestureImage(
                controller: controller,
                image: info.image,
                scale: info.scale,
                opacity: _fadeAnimation,
                fit: widget.fit,
                filterQuality: widget.filterQuality,
              );
            },
          ),
        if (widget.contentBuilder != null)
          widget.contentBuilder!(context, controller)
        else if (showRecovery)
          widget.recoveryBuilder!(context, (
            error: _mainError!,
            hasPlaceholder: _placeholderInfo != null,
            retry: _mainFailed ? _retryMain : null,
          ))
        else if (showFailed)
          widget.decodeFallbackBuilder?.call(context, controller, _mainError) ??
              widget.failedBuilder!(context, controller),
        if (showProgress)
          TweenAnimationBuilder<double>(
            tween: Tween(begin: 0.0, end: 1.0),
            duration: const Duration(milliseconds: 120),
            curve: Curves.easeOut,
            builder: (context, opacity, child) =>
                Opacity(opacity: opacity, child: child),
            child: ValueListenableBuilder<ImageChunkEvent?>(
              valueListenable: _mainChunkEvent,
              builder: (context, event, _) =>
                  widget.progressBuilder!(context, event),
            ),
          )
        else if (showLoading)
          widget.loadingBuilder!(context),
      ],
    );

    // Hero 必须包在 slide Transform 之内(pop 飞行几何依赖,
    // 语义同旧 heroBuilderForSlidingPage)
    if (widget.heroBuilder != null) {
      layers = widget.heroBuilder!(layers);
    }

    // 下滑关闭位移:仅监听 slideOffset/slideScale 投影，隔离纯缩放/平移手势，
    // 避免缩放每帧触发无关 Transform 重建(child 身份稳定,层栈与 Hero 不重建)
    if (widget.enableSlideOutPage) {
      layers = ValueListenableBuilder<_SlideTransform>(
        valueListenable: _slideTransform,
        child: layers,
        builder: (context, slide, child) {
          return Transform.translate(
            offset: slide.offset,
            child: Transform.scale(scale: slide.scale, child: child),
          );
        },
      );
    }

    return GestureSurface(
      controller: controller,
      onDoubleTap: widget.onDoubleTap,
      enableSlideOutPage: widget.enableSlideOutPage,
      inPageView: widget.inPageView,
      child: layers,
    );
  }
}
