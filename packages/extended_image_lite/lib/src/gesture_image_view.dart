import 'dart:async' show Timer;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';

import 'gesture/gesture_controller.dart';
import 'gesture/gesture_surface.dart';
import 'image/raw_gesture_image.dart';

/// 失败态构建(AVIF/SVG 嗅探 fallback 由主工程注入)
typedef GestureImageFailedBuilder =
    Widget Function(BuildContext context, ImageGestureController controller);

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
  const GestureImageView({
    super.key,
    required this.image,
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
    this.loadingBuilder,
    this.progressBuilder,
    this.progressDelay = const Duration(milliseconds: 220),
    this.onImageLoaded,
  });

  /// 主图 provider
  final ImageProvider image;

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
  ImageChunkEvent? _mainChunkEvent;
  bool _mainFailed = false;
  Object? _mainError;
  bool _mainFirstFrameNotified = false;
  Timer? _progressDelayTimer;
  bool _progressRevealed = false;

  ImageStream? _placeholderStream;
  ImageStreamListener? _placeholderListener;
  ImageInfo? _placeholderInfo;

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
    _fadeController.addStatusListener((status) {
      if (status == AnimationStatus.completed && mounted) {
        // 淡入结束,收掉缩略图层(一次性 rebuild)
        setState(() {});
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.contentBuilder == null) _resolveStreams();
  }

  @override
  void didUpdateWidget(GestureImageView oldWidget) {
    super.didUpdateWidget(oldWidget);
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
        _mainChunkEvent = null;
        _cancelProgressReveal();
        _fadeController.value = 0.0;
        _replaceMainInfo(null);
      }
      if (widget.contentBuilder == null) {
        _resolveStreams();
      } else {
        _detachMainStream();
        _detachPlaceholderStream();
      }
    }
  }

  void _cancelProgressReveal() {
    _progressDelayTimer?.cancel();
    _progressDelayTimer = null;
    _progressRevealed = false;
  }

  void _armProgressRevealIfNeeded() {
    if (_mainInfo != null || _mainFailed || widget.progressBuilder == null) {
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

    final ImageStream newMainStream = widget.image.resolve(configuration);
    if (newMainStream.key != _mainStream?.key) {
      _detachMainStream();
      _mainStream = newMainStream;
      _mainListener = ImageStreamListener(
        _handleMainFrame,
        onChunk: _handleMainChunk,
        onError: _handleMainError,
      );
      newMainStream.addListener(_mainListener!);
    }

    final ImageProvider? placeholder = widget.placeholder;
    if (placeholder != null) {
      final ImageStream newPlaceholderStream = placeholder.resolve(
        configuration,
      );
      if (newPlaceholderStream.key != _placeholderStream?.key) {
        _detachPlaceholderStream();
        _placeholderStream = newPlaceholderStream;
        _placeholderListener = ImageStreamListener(
          _handlePlaceholderFrame,
          // 缩略图失败静默:主图路径不受影响
          onError: (Object exception, StackTrace? stackTrace) {},
        );
        newPlaceholderStream.addListener(_placeholderListener!);
      }
    } else {
      _detachPlaceholderStream();
      _replacePlaceholderInfo(null);
    }
    _armProgressRevealIfNeeded();
  }

  void _handleMainFrame(ImageInfo info, bool synchronousCall) {
    _cancelProgressReveal();
    _replaceMainInfo(info);
    _mainChunkEvent = null;
    _mainFailed = false;
    if (!_mainFirstFrameNotified) {
      _mainFirstFrameNotified = true;
      widget.onImageLoaded?.call(info);
      // 首帧就绪后下一帧再起淡入:让首帧完成光栅化/纹理上传,
      // 上传卡顿藏在缩略图仍然全量显示的时刻
      if (synchronousCall) {
        // 同步命中缓存(如返回复看):无需淡入,直接就绪
        _fadeController.value = 1.0;
      } else {
        SchedulerBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            _fadeController.forward();
          }
        });
      }
    }
    if (mounted) {
      setState(() {});
    }
  }

  void _handleMainChunk(ImageChunkEvent event) {
    _mainChunkEvent = event;
    if (mounted) {
      setState(() {});
    }
  }

  void _handleMainError(Object exception, StackTrace? stackTrace) {
    _mainError = exception;
    _cancelProgressReveal();
    _mainChunkEvent = null;
    _mainFailed = true;
    if (mounted) {
      setState(() {});
    }
  }

  void _handlePlaceholderFrame(ImageInfo info, bool synchronousCall) {
    _replacePlaceholderInfo(info);
    if (mounted && !synchronousCall) {
      setState(() {});
    }
  }

  void _replaceMainInfo(ImageInfo? info) {
    if (identical(info, _mainInfo)) {
      return;
    }
    _retireInfo(_mainInfo);
    _mainInfo = info;
  }

  void _replacePlaceholderInfo(ImageInfo? info) {
    if (identical(info, _placeholderInfo)) {
      return;
    }
    _retireInfo(_placeholderInfo);
    _placeholderInfo = info;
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
    // 两级 post-frame = 至少隔一整帧
    SchedulerBinding.instance.addPostFrameCallback((_) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _retireFlushScheduled = false;
        if (!mounted) {
          // dispose 已清场,这里只兜底
          for (final info in _retiredInfos) {
            info.dispose();
          }
          _retiredInfos.clear();
          return;
        }
        for (final info in _retiredInfos) {
          info.dispose();
        }
        _retiredInfos.clear();
        // 窗口期内又有新退役帧入列则续排
        _scheduleRetireFlush();
      });
      // 期间可能有新帧入列,由外层标志防重复排程
    });
  }

  void _detachMainStream() {
    if (_mainListener != null) {
      _mainStream?.removeListener(_mainListener!);
    }
    _mainStream = null;
    _mainListener = null;
  }

  void _detachPlaceholderStream() {
    if (_placeholderListener != null) {
      _placeholderStream?.removeListener(_placeholderListener!);
    }
    _placeholderStream = null;
    _placeholderListener = null;
  }

  @override
  void dispose() {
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
    _fadeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final ImageGestureController controller = widget.controller;
    final bool showFailed =
        _mainFailed &&
        (widget.failedBuilder != null || widget.decodeFallbackBuilder != null);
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
        // 缩略图层:常驻到原图淡入完成(失败态也保底显示)
        if (_placeholderInfo != null && (!_placeholderRetired || showFailed))
          RawGestureImage(
            controller: controller,
            image: _placeholderInfo!.image,
            scale: _placeholderInfo!.scale,
            fit: widget.fit,
            filterQuality: widget.filterQuality,
          ),
        // 原图层:首帧就绪后淡入
        if (_mainInfo != null && !showFailed)
          RawGestureImage(
            controller: controller,
            image: _mainInfo!.image,
            scale: _mainInfo!.scale,
            opacity: _fadeAnimation,
            fit: widget.fit,
            filterQuality: widget.filterQuality,
          ),
        if (widget.contentBuilder != null)
          widget.contentBuilder!(context, controller)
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
            child: widget.progressBuilder!(context, _mainChunkEvent),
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

    // 下滑关闭位移:监听 controller,仅重建 Transform 包装
    // (child 身份稳定,层栈与 Hero 不重建)
    if (widget.enableSlideOutPage) {
      final Widget child = layers;
      layers = ListenableBuilder(
        listenable: controller,
        builder: (context, _) {
          return Transform.translate(
            offset: controller.slideOffset,
            child: Transform.scale(scale: controller.slideScale, child: child),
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
