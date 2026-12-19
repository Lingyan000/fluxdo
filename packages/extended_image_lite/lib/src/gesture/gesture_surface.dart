import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/physics.dart';

import '../typedef.dart';
import '../utils.dart';
import 'double_tap_zoom.dart';
import 'gesture_controller.dart';
import 'page_view/gesture_page_view.dart';
import 'slide_page.dart';
import 'utils.dart';

/// 双击回调(新架构:回传常驻手势层 State)
typedef SurfaceDoubleTap = void Function(GestureSurfaceState state);

/// 常驻手势层 —— 查看器会话内一次挂载、终身不换的事件载体。
///
/// 替代旧架构中会随 LoadState 树切换销毁的两个载体
/// (ExtendedImageGesture / ExtendedImageSlidePageHandler):
/// 手势结果全部写入 [ImageGestureController],绘制层监听 controller
/// 重绘;载体不死,rebindSlideTarget/dispose 兜底等补丁失去存在必要。
///
/// 手势处理逻辑(缩放/平移/slide 仲裁/PageView 让渡/惯性边界)自
/// gesture.dart 的 ExtendedImageGestureState 逐段搬运,物理与仲裁
/// 数值零改动;唯一差异是状态读写从 State 字段换成 controller。
class GestureSurface extends StatefulWidget {
  const GestureSurface({
    super.key,
    required this.controller,
    required this.child,
    this.onDoubleTap,
    CanScaleImage? canScaleImage,
    this.enableSlideOutPage = false,
    this.inPageView = false,
  }) : canScaleImage = canScaleImage ?? _defaultCanScaleImage;

  final ImageGestureController controller;
  final Widget child;
  final SurfaceDoubleTap? onDoubleTap;
  final CanScaleImage canScaleImage;

  /// 是否参与祖先 ExtendedImageSlidePage 的下滑关闭
  final bool enableSlideOutPage;

  /// 是否在 ExtendedImageGesturePageView 中(需要注册仲裁)
  final bool inPageView;

  static bool _defaultCanScaleImage(GestureDetails? details) => true;

  @override
  GestureSurfaceState createState() => GestureSurfaceState();
}

class GestureSurfaceState extends State<GestureSurface>
    with TickerProviderStateMixin
    implements DoubleTapTarget, GesturePageViewArbiter {
  late Offset _normalizedOffset;
  double? _startingScale;
  late Offset _startingOffset;
  Offset? _pointerDownPosition;
  late GestureAnimation _gestureAnimation;

  ExtendedImageSlidePageState? _slidePageState;
  ExtendedImageGesturePageViewState? _pageViewState;

  ImageGestureController get controller => widget.controller;
  GestureConfig get _gestureConfig => controller.config;

  @override
  GestureDetails? get gestureDetails => controller.details;

  @override
  set gestureDetails(GestureDetails? value) {
    controller.details = value;
  }

  @override
  Offset? get pointerDownPosition => _pointerDownPosition;

  ExtendedImageSlidePageState? get extendedImageSlidePageState =>
      _slidePageState;

  @override
  void initState() {
    super.initState();
    _gestureAnimation = GestureAnimation(
      this,
      offsetCallBack: (Offset value) {
        gestureDetails = GestureDetails(
          offset: value,
          totalScale: gestureDetails!.totalScale,
          gestureDetails: gestureDetails,
        );
      },
      scaleCallBack: (double scale) {
        final atRest = scale == _gestureConfig.initialScale;
        gestureDetails = GestureDetails(
          offset: atRest ? Offset.zero : gestureDetails!.offset,
          totalScale: scale,
          gestureDetails: gestureDetails,
          actionType: atRest ? ActionType.pan : ActionType.zoom,
          userOffset: atRest,
        );
      },
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _slidePageState = null;
    if (widget.enableSlideOutPage) {
      _slidePageState =
          context.findAncestorStateOfType<ExtendedImageSlidePageState>();
    }
    _pageViewState = null;
    if (widget.inPageView) {
      _pageViewState =
          context.findAncestorStateOfType<ExtendedImageGesturePageViewState>();
      _pageViewState?.registerArbiter(this);
    }
  }

  @override
  void dispose() {
    _gestureAnimation.stop();
    _gestureAnimation.dispose();
    _doubleTapController?.dispose();
    _doubleTapController = null;
    if (_doubleTapTargetScale != null) widget.controller.endDoubleTapZoom();
    _pageViewState?.unregisterArbiter(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final quickZoom = _gestureConfig.doubleTapDragZoom;
    Widget child = widget.child;
    if (quickZoom) {
      child = RawGestureDetector(
        behavior: _gestureConfig.hitTestBehavior,
        gestures: {
          DoubleTapZoomGestureRecognizer: GestureRecognizerFactoryWithHandlers<
            DoubleTapZoomGestureRecognizer
          >(
            DoubleTapZoomGestureRecognizer.new,
            (recognizer) {
              recognizer
                ..gestureSettings = MediaQuery.maybeGestureSettingsOf(context)
                ..onDoubleTap = _handleDoubleTap
                ..onZoomStart = (anchor) {
                  handleScaleStart(ScaleStartDetails(focalPoint: anchor));
                }
                ..onZoomUpdate = _updateQuickZoom
                ..onZoomEnd = () => handleScaleEnd(ScaleEndDetails());
            },
          ),
        },
        child: child,
      );
    }
    Widget result = GestureDetector(
      onScaleStart: handleScaleStart,
      onScaleUpdate: handleScaleUpdate,
      onScaleEnd: handleScaleEnd,
      onDoubleTap: quickZoom ? null : _handleDoubleTap,
      behavior: _gestureConfig.hitTestBehavior,
      child: child,
    );

    result = Listener(
      onPointerDown: _handlePointerDown,
      onPointerSignal: _handlePointerSignal,
      behavior: _gestureConfig.hitTestBehavior,
      child: result,
    );

    return result;
  }

  void _updateQuickZoom(double dy) {
    // 每拖动 160 逻辑像素倍率翻倍或减半，始终围绕第二次按下的位置。
    final scale = (_startingScale! * math.pow(2, dy / 160))
        .clamp(_gestureConfig.minScale, _gestureConfig.maxScale);
    handleScaleUpdate(ScaleUpdateDetails(
      focalPoint: _startingOffset,
      scale: scale / _startingScale!,
    ));
  }

  // ===== DoubleTapTarget =====

  /// 双击缩放动画(unbounded,value 即缩放值)。持在手势层:与其他
  /// 动画一样被新指针落下打断,不会在真实拖拽开始后继续回灌
  /// handleScaleStart 清掉会话锚点。
  AnimationController? _doubleTapController;
  VoidCallback? _doubleTapTick;

  /// 进行中双击动画的目标(打断"缩回初始"时快进到终值用)
  double? _doubleTapTargetScale;
  Offset? _doubleTapTargetPosition;

  @override
  void animateDoubleTapZoom({
    required double targetScale,
    Offset? doubleTapPosition,
  }) {
    doubleTapPosition ??= _pointerDownPosition;
    final controller = _doubleTapController ??= AnimationController.unbounded(
      vsync: this,
    );
    if (_doubleTapTick != null) {
      controller.removeListener(_doubleTapTick!);
      _doubleTapTick = null;
    }
    controller.stop();

    final double begin =
        gestureDetails?.totalScale ?? _gestureConfig.initialScale;
    final Offset? position = doubleTapPosition;
    _doubleTapTargetScale = targetScale;
    _doubleTapTargetPosition = position;
    if (position != null) {
      widget.controller.beginDoubleTapZoom(targetScale, position);
    }
    final target = widget.controller.doubleTapTarget;
    _doubleTapTick = () {
      // 翻页重置后可能还有动画帧，不能让离场页再次放大并申请高清图。
      if (!identical(target, widget.controller.doubleTapTarget)) {
        controller.stop();
        return;
      }
      handleDoubleTap(scale: controller.value, doubleTapPosition: position);
    };
    // 临界阻尼 k=400(ω=20)+ 朝目标初速 ω·Δ:解析解退化为纯指数
    // 衰减(快起慢收,95% 行程 ~150ms);零初速起步缓,双击缩小会
    // "挂"在满宽一瞬,不利落。
    const double omega = 20.0;
    controller
      ..value = begin
      ..addListener(_doubleTapTick!);
    controller
        .animateWith(
          SpringSimulation(
            SpringDescription.withDampingRatio(
              mass: 1,
              stiffness: omega * omega,
              ratio: 1,
            ),
            begin,
            targetScale,
            omega * (targetScale - begin),
          ),
        )
        .then((_) {
          // 仅自然完成时 resolve(被打断不触发):精确落到目标值,
          // 消掉弹簧容差残差(totalScale<=1 是下滑关闭的硬前提)
          if (!mounted ||
              !identical(target, widget.controller.doubleTapTarget)) {
            return;
          }
          _doubleTapTargetScale = null;
          _doubleTapTargetPosition = null;
          handleDoubleTap(scale: targetScale, doubleTapPosition: position);
          widget.controller.endDoubleTapZoom();
        });
  }

  @override
  void handleDoubleTap({double? scale, Offset? doubleTapPosition}) {
    doubleTapPosition ??= _pointerDownPosition;
    scale ??= _gestureConfig.initialScale;
    handleScaleStart(ScaleStartDetails(focalPoint: doubleTapPosition!));
    handleScaleUpdate(
      ScaleUpdateDetails(
        focalPoint: doubleTapPosition,
        scale: scale / _startingScale!,
        focalPointDelta: Offset.zero,
      ),
    );
    // 双击落点整备(仅落点帧生效:landed≈请求值):
    // 1. 锚点公式浮点往返留 ±1ULP 残差,请求值即真值,精确覆写;
    // 2. 落在初始倍率及以下时置 actionType=pan —— 下滑关闭门控要求
    //    pan,而合成 update 的落点帧写的是 zoom;快甩只有一个 update
    //    帧,残留 zoom 会把该帧吞成无效惯性,表现为「双击缩回后
    //    快速下甩时灵时不灵」。
    final GestureDetails? current = gestureDetails;
    final double? landed = current?.totalScale;
    if (current != null && landed != null && landed.equalTo(scale)) {
      final bool armSlide = scale.lessThanOrEqualTo(
        _gestureConfig.initialScale,
      );
      if (landed != scale ||
          (armSlide && current.actionType != ActionType.pan)) {
        gestureDetails = GestureDetails(
          offset: current.offset,
          totalScale: scale,
          gestureDetails: current,
          actionType: armSlide ? ActionType.pan : ActionType.zoom,
        );
      }
    }
    if (scale < _gestureConfig.minScale || scale > _gestureConfig.maxScale) {
      handleScaleEnd(ScaleEndDetails());
    }
  }

  void _handleDoubleTap() {
    if (widget.onDoubleTap != null) {
      widget.onDoubleTap!(this);
      return;
    }
    if (!mounted) {
      return;
    }
    gestureDetails = GestureDetails(
      offset: Offset.zero,
      totalScale: _gestureConfig.initialScale,
    );
  }

  // ===== 指针事件 =====

  bool get _belowMinScale =>
      gestureDetails!.totalScale!.lessThan(_gestureConfig.minScale);

  void _handlePointerDown(PointerDownEvent pointerDownEvent) {
    _pointerDownPosition = pointerDownEvent.position;
    // 轻点不会触发缩放结束，等新手势真正开始时再打断缩小后的回弹。
    if (!_belowMinScale) _gestureAnimation.stop();
    _stopDoubleTapAnimation();
    _pageViewState?.registerArbiter(this);
  }

  /// 停掉双击缩放动画(新指针落下/新会话开始时,防止旧动画继续
  /// 回灌 handleScaleStart 清掉真实拖拽的会话锚点)。
  ///
  /// 若被打断的动画目标是「缩回 ≤ 初始倍率」,直接快进到终值:
  /// 用户此刻的意图通常是"缩回后马上下滑关闭",让 scale 停在
  /// 1.0x 段(如 1.4)会卡住 totalScale<=1 的滑动关闭门控,表现为
  /// 时灵时不灵。放大方向不快进(中断放大再拖拽是自然操作)。
  void _stopDoubleTapAnimation() {
    final controller = _doubleTapController;
    if (controller == null) {
      return;
    }
    if (_doubleTapTick != null) {
      controller.removeListener(_doubleTapTick!);
      _doubleTapTick = null;
    }
    controller.stop();
    final double? target = _doubleTapTargetScale;
    final Offset? position = _doubleTapTargetPosition;
    _doubleTapTargetScale = null;
    _doubleTapTargetPosition = null;
    widget.controller.endDoubleTapZoom();
    if (target != null &&
        position != null &&
        target.lessThanOrEqualTo(_gestureConfig.initialScale) &&
        !(gestureDetails?.totalScale ?? 1.0).equalTo(target)) {
      handleDoubleTap(scale: target, doubleTapPosition: position);
    }
  }

  void _handlePointerSignal(PointerSignalEvent event) {
    if (event is PointerScrollEvent &&
        (event.kind == PointerDeviceKind.mouse ||
            event.kind == PointerDeviceKind.trackpad)) {
      final double dy = event.scrollDelta.dy;
      final double dx = event.scrollDelta.dx;
      // 仅垂直滚轮触发缩放；忽略水平滚动，避免触控板/横向滚轮误缩放。
      if (dy == 0 || dy.abs() < dx.abs()) {
        return;
      }
      handleScaleStart(ScaleStartDetails(focalPoint: event.position));
      final double scaleFactor =
          (1.0 + _reverseIf(dy * _gestureConfig.speed / 600.0)).clamp(
            0.78,
            1.28,
          );
      handleScaleUpdate(
        ScaleUpdateDetails(
          focalPoint: event.position,
          scale: scaleFactor,
          focalPointDelta: Offset.zero,
        ),
      );
      handleScaleEnd(ScaleEndDetails());
    } else if (event is PointerScaleEvent) {
      handleScaleStart(ScaleStartDetails(focalPoint: event.position));
      handleScaleUpdate(
        ScaleUpdateDetails(
          focalPoint: event.position,
          scale: event.scale.clamp(0.5, 2.0),
          focalPointDelta: Offset.zero,
        ),
      );
      handleScaleEnd(ScaleEndDetails());
    }
  }

  double _reverseIf(double scaleDetal) {
    if (_gestureConfig.reverseMousePointerScrollDirection) {
      return -scaleDetal;
    } else {
      return scaleDetal;
    }
  }

  // ===== 缩放/平移状态机(自 ExtendedImageGestureState 逐段搬运)=====

  @override
  void handleScaleStart(ScaleStartDetails details) {
    _gestureAnimation.stop();
    _normalizedOffset =
        (details.focalPoint - gestureDetails!.offset!) /
        gestureDetails!.totalScale!;
    _startingScale = gestureDetails!.totalScale;
    _startingOffset = details.focalPoint;
  }

  @override
  void handleScaleUpdate(ScaleUpdateDetails details) {
    if (_pageViewState?.isDraging != true &&
        _slidePageState != null &&
        details.pointerCount == 1 &&
        details.scale == 1.0 &&
        (gestureDetails!.totalScale ?? 1) <= 1 &&
        gestureDetails!.userOffset &&
        gestureDetails!.actionType == ActionType.pan) {
      final Offset totalDelta = details.focalPointDelta;
      bool updateGesture = false;
      if (!_slidePageState!.isSliding) {
        final slideAxis = _slidePageState!.widget.slideAxis;
        // 水平方向主导：仅当 slideAxis 包含水平方向时才触发 slide
        if (slideAxis != SlideAxis.vertical &&
            totalDelta.dx != 0 &&
            totalDelta.dx.abs().greaterThan(totalDelta.dy.abs())) {
          if (gestureDetails!.computeHorizontalBoundary) {
            if (totalDelta.dx > 0) {
              updateGesture = gestureDetails!.boundary.left;
            } else {
              updateGesture = gestureDetails!.boundary.right;
            }
          } else {
            updateGesture = true;
          }
        }
        // 垂直方向主导：仅当 slideAxis 包含垂直方向时才触发 slide
        if (slideAxis != SlideAxis.horizontal &&
            totalDelta.dy != 0 &&
            totalDelta.dy.abs().greaterThan(totalDelta.dx.abs())) {
          if (gestureDetails!.computeVerticalBoundary) {
            if (totalDelta.dy < 0) {
              updateGesture = gestureDetails!.boundary.bottom;
            } else {
              updateGesture = gestureDetails!.boundary.top;
            }
          } else {
            updateGesture = true;
          }
        }
      } else {
        updateGesture = true;
      }
      final double delta = (details.focalPoint - _startingOffset).distance;
      if (delta.greaterThan(minGesturePageDelta) && updateGesture) {
        _slidePageState!.slide(details.focalPointDelta, controller: controller);
      }
    }

    if (_slidePageState != null && _slidePageState!.isSliding) {
      return;
    }

    // 画廊内单指横向拖拽：未放大时兜底接管（桌面鼠标首帧位移超过 2px 时
    // ScaleGestureRecognizer 会早于父级水平拖拽胜出），放大后撞边同样让渡切页。
    if (_pageViewState != null && _pageViewState!.canDragPage) {
      final ExtendedImageGesturePageViewState pageViewState = _pageViewState!;

      final Axis axis = pageViewState.widget.scrollDirection;
      final bool movePage =
          _pageViewState!.isDraging ||
          (details.pointerCount == 1 &&
              details.scale == 1 &&
              gestureDetails!.movePage(details.focalPointDelta, axis));

      if (movePage) {
        if (!pageViewState.isDraging) {
          pageViewState.onDragDown(
            DragDownDetails(globalPosition: details.focalPoint),
          );
          pageViewState.onDragStart(
            DragStartDetails(globalPosition: details.focalPoint),
          );
        }
        Offset delta = details.focalPointDelta;
        delta =
            axis == Axis.horizontal ? Offset(delta.dx, 0) : Offset(0, delta.dy);

        pageViewState.onDragUpdate(
          DragUpdateDetails(
            globalPosition: details.focalPoint,
            delta: delta,
            primaryDelta: axis == Axis.horizontal ? delta.dx : delta.dy,
          ),
        );

        return;
      }
    }
    final double? scale =
        widget.canScaleImage(gestureDetails)
            ? _clampScaleWithConfig(
              _startingScale! * details.scale * _gestureConfig.speed,
            )
            : gestureDetails!.totalScale;

    // 以当前双指中心投影起手时的图像坐标，达到倍率上限仍允许平移。
    final focus = details.scale == 1 && details.pointerCount == 1
        ? details.focalPoint * _gestureConfig.speed
        : details.focalPoint;
    final offset = focus - _normalizedOffset * scale!;

    if (mounted &&
        (offset != gestureDetails!.offset ||
            scale != gestureDetails!.totalScale)) {
      gestureDetails = GestureDetails(
        offset: offset,
        totalScale: scale,
        gestureDetails: gestureDetails,
        actionType: details.scale != 1.0 || details.pointerCount > 1
            ? ActionType.zoom
            : ActionType.pan,
      );
    }
  }

  /// 缩小时先按手指间距跟随，接近下界再逐渐增大阻力。过渡点斜率为 1。
  double _clampScaleWithConfig(double raw) {
    double result = raw;
    if (raw > _gestureConfig.maxScale) {
      result = _gestureConfig.maxScale + (raw - _gestureConfig.maxScale) * 0.05;
    } else if (raw < _gestureConfig.minScale) {
      final floor = _gestureConfig.animationMinScale;
      final band = math.min(0.2, _gestureConfig.minScale - floor);
      final distance = floor + band - raw;
      if (distance > 0) {
        result = floor + band * band / (band + distance);
      }
    }
    return clampScale(
      result,
      _gestureConfig.animationMinScale,
      _gestureConfig.animationMaxScale,
    );
  }

  @override
  void handleScaleEnd(ScaleEndDetails details) {
    final sliding = _slidePageState?.isSliding ?? false;
    final paging = _pageViewState?.isDraging ?? false;
    if (sliding) {
      _slidePageState!.endSlide(details);
    } else if (paging) {
      _pageViewState!.onDragEnd(
        DragEndDetails(
          velocity:
              _pageViewState!.widget.scrollDirection == Axis.horizontal
                  ? Velocity(
                    pixelsPerSecond: Offset(
                      details.velocity.pixelsPerSecond.dx,
                      0,
                    ),
                  )
                  : Velocity(
                    pixelsPerSecond: Offset(
                      0,
                      details.velocity.pixelsPerSecond.dy,
                    ),
                  ),
          primaryVelocity:
              _pageViewState!.widget.scrollDirection == Axis.horizontal
                  ? details.velocity.pixelsPerSecond.dx
                  : details.velocity.pixelsPerSecond.dy,
        ),
      );
    }

    // 双指先后松开时，剩下的一指可能打断回弹并接管翻页或下滑。
    // 结束拖动后仍要让图片回到允许的最小倍率。
    if (_belowMinScale) {
      _gestureAnimation.animationScaleSpring(
        gestureDetails!.totalScale!,
        _gestureConfig.minScale,
      );
      return;
    }
    if (sliding || paging) return;

    if (gestureDetails!.totalScale == _gestureConfig.initialScale &&
        gestureDetails!.actionType == ActionType.zoom) {
      // 双击拖动或捏合恰好落在适屏倍率，下一次单指下滑应当直接生效。
      gestureDetails = GestureDetails(
        offset: Offset.zero,
        totalScale: _gestureConfig.initialScale,
        gestureDetails: gestureDetails,
      );
      return;
    }

    //animate back to maxScale if gesture exceeded the maxScale specified
    if (gestureDetails!.totalScale!.greaterThan(_gestureConfig.maxScale)) {
      _gestureAnimation.animationScaleSpring(
        gestureDetails!.totalScale!,
        _gestureConfig.maxScale,
      );
      return;
    }

    // ===== 惯性滑动处理(摩擦衰减,撞边即停) =====
    if (gestureDetails!.actionType == ActionType.pan) {
      final layoutRect = gestureDetails!.layoutRect;
      final destinationRect = gestureDetails!.destinationRect;
      final currentOffset = gestureDetails!.offset;
      if (layoutRect == null || destinationRect == null || currentOffset == null) {
        return;
      }

      final double magnitude = details.velocity.pixelsPerSecond.distance;
      if (magnitude < _minInertiaVelocity) {
        return;
      }

      // 基于当前 destinationRect 与 layoutRect 的相对位置计算边界
      double minX, maxX, minY, maxY;

      if (destinationRect.width > layoutRect.width) {
        // 图片比视口宽，计算允许的滑动范围
        // 往左滑动（offset.dx 减小）的极限：图片右边与视口右边对齐
        minX = currentOffset.dx - (destinationRect.right - layoutRect.right);
        // 往右滑动（offset.dx 增大）的极限：图片左边与视口左边对齐
        maxX = currentOffset.dx + (layoutRect.left - destinationRect.left);
      } else {
        // 图片比视口窄，不允许水平滑动
        minX = currentOffset.dx;
        maxX = currentOffset.dx;
      }

      if (destinationRect.height > layoutRect.height) {
        // 图片比视口高，计算允许的滑动范围
        // 往上滑动（offset.dy 减小）的极限：图片底边与视口底边对齐
        minY = currentOffset.dy - (destinationRect.bottom - layoutRect.bottom);
        // 往下滑动（offset.dy 增大）的极限：图片顶边与视口顶边对齐
        maxY = currentOffset.dy + (layoutRect.top - destinationRect.top);
      } else {
        // 图片比视口矮，不允许垂直滑动
        minY = currentOffset.dy;
        maxY = currentOffset.dy;
      }

      _gestureAnimation.animateInertia(
        currentOffset,
        details.velocity.pixelsPerSecond,
        minX: minX,
        maxX: maxX,
        minY: minY,
        maxY: maxY,
      );
    }
  }

  /// 惯性最低启动速度(px/s)
  static const double _minInertiaVelocity = 50.0;
}
