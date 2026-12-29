// Android 预测式返回转场与通用 ModalRoute 预测返回接入。
//
// 设计目标：
// 1. 页面级（PageRoute）：
//    - 拖动预演期：整页微缩（1.0 → 0.90）、露出设备屏幕圆角、按 swipeEdge 顺指左右微移、
//      跟随 touchOffset.dy 上下阻尼浮动，并在卡片背后铺全屏原生暗幕遮罩（零 saveLayer，
//      对任意下层路由 100% 生效），同时下层页静态全屏铺满杜绝黑边；
//    - 松手提交（commit）：从当前微缩姿态沿同一滑动方向以 fastEaseInToSlowEaseOut 干脆
//      滑出屏幕，暗幕同步淡出至 0 点亮下层页面，零折返、零重播；
//    - 松手取消（cancel）：平滑弹回满屏，回弹期间支持再次侧滑无缝重抓；
// 2. 弹框级（BottomSheet / Dialog / Dropdown / PopupMenu）：
//    - 根据弹层的退出方式协调预演：
//      * BottomSheet（bottomSheet）：预演时面板贴底微缩，遮罩保持稳定。
//        确认后保持姿态下滑关闭，取消则沿原路径复原。
//      * Dialog / 菜单（dialog）：居中微缩、轻跟指，预演期间保持遮罩稳定。
//      * Hero / 自定义全屏页（routeAnimation）：直接驱动 route.animation，维持 Hero 跟手飞行；
// 3. 全部手势经由 PredictiveBackCoordinator 单例仲裁，严格单认领、嵌套 Navigator 防双 pop、
//    start 重入与锁屏/进后台安全复位、手势计数精确配对。

import 'dart:async';
import 'dart:ui' show clampDouble, lerpDouble;

import 'package:flutter/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flux_ui/flux_ui.dart';

import 'app_page_transitions.dart';
import 'page_transition_style.dart';
import 'predictive_back_coordinator.dart';

/// 通用 [ModalRoute]（弹框、菜单、自定义页面路由）的预测式返回表现模式。
enum PredictiveBackModalStyle {
  /// 直接驱动 `route.animation`（适用于 Hero 一镜到底、透明全屏查看器等）。
  routeAnimation,

  /// 底部面板贴底微缩，确认后顺势下滑退场。
  bottomSheet,

  /// Android M3 对话框 / 弹出菜单原生预演：居中微缩 + 轻跟指，commit 后淡出退场。
  dialog,

  /// 预演同对话框，提交时随预览返回来源，消除外层缩放和位移。
  anchoredDialog,
}

/// Android 预测式返回 + 可切换高跟手页面转场构建器。
class PredictiveBackCupertinoPageTransitionsBuilder
    extends PageTransitionsBuilder {
  const PredictiveBackCupertinoPageTransitionsBuilder({
    this.style = PageTransitionStyle.slideParallax,
    this.predictiveBackMode = PredictiveBackMode.nativeCard,
  });

  final PageTransitionStyle style;
  final PredictiveBackMode predictiveBackMode;

  @override
  Duration get transitionDuration => pageTransitionDurationFor(style);

  @override
  Duration get reverseTransitionDuration =>
      pageReverseTransitionDurationFor(style);

  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      delegatedTransitionFor(style);

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final enableDetector = predictiveBackMode.isEnabled;
    final enableCardVisual =
        !route.fullscreenDialog &&
        predictiveBackMode == PredictiveBackMode.nativeCard;
    return _PredictiveBackGestureDetector(
      route: route,
      enabled: enableDetector,
      enableCardVisual: enableCardVisual,
      applySettleCurveOnCommit: true,
      builder: (BuildContext context, _PredictiveBackVisualSnapshot? visual) {
        if (route.fullscreenDialog) {
          return AppFullscreenTransition(
            primaryRouteAnimation: animation,
            secondaryRouteAnimation: secondaryAnimation,
            linearTransition: route.popGestureInProgress,
            child: child,
          );
        }
        return _PredictiveBackPageShell(
          route: route,
          style: style,
          animation: animation,
          secondaryAnimation: secondaryAnimation,
          visual: visual,
          child: child,
        );
      },
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is PredictiveBackCupertinoPageTransitionsBuilder &&
          other.style == style &&
          other.predictiveBackMode == predictiveBackMode;

  @override
  int get hashCode => Object.hash(style, predictiveBackMode);
}

enum _PredictiveBackPhase { idle, start, update, commit, cancel }

/// 传递给视觉层的预测式返回实时状态快照。
class _PredictiveBackVisualSnapshot {
  const _PredictiveBackVisualSnapshot({
    required this.active,
    required this.phase,
    required this.swipeEdge,
    required this.startTouchY,
    required this.currentTouchY,
    required this.commitStartAnimation,
  });

  final bool active;
  final _PredictiveBackPhase phase;
  final SwipeEdge swipeEdge;
  final double? startTouchY;
  final double? currentTouchY;
  final double commitStartAnimation;
}

/// 保持恒定子树拓扑的页面壳：常规导航走所选 [PageTransitionStyle]，原生卡片预测返回期
/// 在卡片背后铺全屏暗幕并呈现微缩圆角卡片 + 张力曲线 + 贴边偏移 + 轻盈上下跟手 + 干脆
/// 顺向飞出；作为下层页时静态铺满屏幕，杜绝右缘黑边。
class _PredictiveBackPageShell extends StatelessWidget {
  const _PredictiveBackPageShell({
    required this.route,
    required this.style,
    required this.animation,
    required this.secondaryAnimation,
    required this.visual,
    required this.child,
  });

  final PageRoute<dynamic> route;
  final PageTransitionStyle style;
  final Animation<double> animation;
  final Animation<double> secondaryAnimation;
  final _PredictiveBackVisualSnapshot? visual;
  final Widget child;

  // AOSP 原生预测返回进度张力曲线：前段灵敏起势，后段柔和阻尼张力。
  static const Curve _kProgressCurve = Cubic(0.1, 0.1, 0.0, 1.0);
  static const double _kMinScale = 0.88;
  static const double _kFallbackCornerRadius = 28.0;
  static const double _kEdgeMargin = 8.0;

  // Android 原生跨页预测返回暗幕深度（浅色柔和压暗、深色略深以拉开卡片层次）。
  static const double _kLightScrimAlpha = 0.28;
  static const double _kDarkScrimAlpha = 0.40;

  @override
  Widget build(BuildContext context) {
    final cardActive = visual?.active == true;
    final coordinator = PredictiveBackCoordinator.instance;

    return ValueListenableBuilder<int>(
      valueListenable: coordinator.visualListenable,
      child: child,
      builder: (context, _, content) {
        final underPredictiveBack = coordinator.isUnderPredictiveBack(route);

        return AppPageTransitionShell(
          route: route,
          style: style,
          primaryAnimation: animation,
          secondaryAnimation: secondaryAnimation,
          suppressPrimary: cardActive,
          suppressSecondary: underPredictiveBack,
          child: _buildCardAndScrim(context, content!),
        );
      },
    );
  }

  Widget _buildCardAndScrim(BuildContext context, Widget content) {
    final snapshot = visual;
    final active = snapshot?.active == true;
    final isDark = FluxTheme.of(context).brightness == Brightness.dark;
    final maxScrimAlpha = isDark ? _kDarkScrimAlpha : _kLightScrimAlpha;

    return AnimatedBuilder(
      animation: active ? animation : kAlwaysCompleteAnimation,
      child: content,
      builder: (context, inner) {
        if (!active || snapshot == null) {
          return Stack(
            fit: StackFit.expand,
            children: <Widget>[
              const SizedBox.shrink(),
              Transform.translate(
                offset: Offset.zero,
                child: Transform.scale(
                  scale: 1.0,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(),
                    child: ClipRRect(
                      borderRadius: BorderRadius.zero,
                      clipBehavior: Clip.none,
                      child: inner,
                    ),
                  ),
                ),
              ),
            ],
          );
        }

        final screenSize = MediaQuery.sizeOf(context);
        final deviceRadii = MediaQuery.displayCornerRadiiOf(context);
        final targetRadii =
            deviceRadii ?? BorderRadius.circular(_kFallbackCornerRadius);

        final dir = snapshot.swipeEdge == SwipeEdge.right ? -1.0 : 1.0;
        // 卡片推至距滑向侧屏幕边缘仅留 _kEdgeMargin，另一侧充分露出 ~10% 屏宽下层页。
        final xShiftMax =
            (screenSize.width * (1.0 - _kMinScale) / 2.0 - _kEdgeMargin).clamp(
              12.0,
              26.0,
            );
        // 纵轴留足捏卡悬浮行程，使单手拇指微抬/微压即有明显轻盈跟手。
        final yShiftMax =
            (screenSize.height * (1.0 - _kMinScale) / 2.0 - _kEdgeMargin).clamp(
              24.0,
              68.0,
            );

        final rawY =
            (snapshot.currentTouchY != null && snapshot.startTouchY != null)
            ? snapshot.currentTouchY! - snapshot.startTouchY!
            : 0.0;

        double computePreviewDy(double previewP) {
          if (rawY == 0.0 || screenSize.height <= 0) return 0.0;
          final normalized = clampDouble(
            rawY.abs() / (screenSize.height * 0.45),
            0.0,
            1.0,
          );
          final eased = Curves.easeOut.transform(normalized) * rawY.sign;
          final envelope = Curves.easeOut.transform(
            clampDouble(previewP / 0.18, 0.0, 1.0),
          );
          return clampDouble(
            eased * yShiftMax * envelope,
            -yShiftMax,
            yShiftMax,
          );
        }

        BorderRadius computePreviewRadius(double previewP) {
          final t = Curves.easeOut.transform(
            clampDouble(previewP / 0.25, 0.0, 1.0),
          );
          return BorderRadius.lerp(BorderRadius.zero, targetRadii, t)!;
        }

        // 原生暗幕曲线：起手快速建立（无首帧黑闪），预演全程保持扎实压暗衬托卡片，
        // commit 随滑出淡至 0 点亮下层页面，cancel 随回弹归 0。
        double computePreviewScrimAlpha(double previewP) {
          if (previewP <= 0.001) return 0.0;
          final ramp = Curves.easeOut.transform(
            clampDouble(previewP / 0.14, 0.0, 1.0),
          );
          final hold = lerpDouble(1.0, 0.68, previewP)!;
          return maxScrimAlpha * ramp * hold;
        }

        final double scale;
        final double dx;
        final double dy;
        final BorderRadius borderRadius;
        final double shadowFactor;
        final double scrimAlpha;

        if (snapshot.phase == _PredictiveBackPhase.commit) {
          final releaseAnim = snapshot.commitStartAnimation.clamp(0.001, 1.0);
          final releaseRawP = (1.0 - releaseAnim).clamp(0.0, 1.0);
          final releaseP = _kProgressCurve.transform(releaseRawP);
          final releaseScale = lerpDouble(1.0, _kMinScale, releaseP)!;
          final releaseDx = dir * xShiftMax * releaseP;
          final releaseDy = computePreviewDy(releaseP);
          final releaseRadius = computePreviewRadius(releaseP);
          final releaseScrim = computePreviewScrimAlpha(releaseP);

          // 无论左缘还是右缘起手，commit 退场统一向逻辑右侧（RTL 为左侧）滑出，
          // 与页面入栈方向保持一致，从左到右掀开露出下层页面。
          final exitDir = Directionality.of(context) == TextDirection.rtl
              ? -1.0
              : 1.0;
          final t = (1.0 - animation.value / releaseAnim).clamp(0.0, 1.0);
          scale = releaseScale;
          dx = lerpDouble(releaseDx, exitDir * screenSize.width, t)!;
          dy = lerpDouble(releaseDy, releaseDy * 0.55, t)!;
          borderRadius = releaseRadius;
          shadowFactor = (releaseP.clamp(0.25, 1.0)) * (1.0 - t * 0.5);
          scrimAlpha = releaseScrim * (1.0 - t);
        } else {
          final rawP = (1.0 - animation.value).clamp(0.0, 1.0);
          final p = _kProgressCurve.transform(rawP);
          scale = lerpDouble(1.0, _kMinScale, p)!;
          dx = dir * xShiftMax * p;
          dy = computePreviewDy(p);
          borderRadius = computePreviewRadius(p);
          shadowFactor = p;
          scrimAlpha = computePreviewScrimAlpha(p);
        }

        final hasRadius = borderRadius != BorderRadius.zero;
        return Stack(
          fit: StackFit.expand,
          children: <Widget>[
            scrimAlpha > 0.001
                ? IgnorePointer(
                    child: ColoredBox(
                      key: const ValueKey('predictive-back-page-scrim'),
                      color: FluxSwatches.black.withValues(alpha: scrimAlpha),
                    ),
                  )
                : const SizedBox.shrink(),
            Transform.translate(
              offset: Offset(dx, dy),
              child: Transform.scale(
                scale: scale,
                child: DecoratedBox(
                  decoration: shadowFactor > 0.005
                      ? BoxDecoration(
                          borderRadius: borderRadius,
                          boxShadow: <BoxShadow>[
                            BoxShadow(
                              color: FluxSwatches.black.withValues(
                                alpha: 0.18 * shadowFactor.clamp(0.0, 1.0),
                              ),
                              blurRadius: 26,
                              spreadRadius: 1,
                            ),
                          ],
                        )
                      : const BoxDecoration(),
                  child: ClipRRect(
                    borderRadius: borderRadius,
                    clipBehavior: hasRadius ? Clip.antiAlias : Clip.none,
                    child: inner,
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

typedef _PredictiveBackGestureDetectorWidgetBuilder =
    Widget Function(
      BuildContext context,
      _PredictiveBackVisualSnapshot? visual,
    );

class _PredictiveBackGestureDetector extends StatefulWidget {
  const _PredictiveBackGestureDetector({
    required this.route,
    required this.builder,
    this.enabled = true,
    this.enableCardVisual = false,
    this.applySettleCurveOnCommit = false,
  });

  final _PredictiveBackGestureDetectorWidgetBuilder builder;
  final ModalRoute<dynamic> route;
  final bool enabled;
  final bool enableCardVisual;
  final bool applySettleCurveOnCommit;

  @override
  State<_PredictiveBackGestureDetector> createState() =>
      _PredictiveBackGestureDetectorState();
}

class _PredictiveBackGestureDetectorState
    extends State<_PredictiveBackGestureDetector> {
  static const Curve _kSettleCurve = Curves.fastEaseInToSlowEaseOut;

  _PredictiveBackPhase _phase = _PredictiveBackPhase.idle;
  bool _visualActive = false;
  SwipeEdge _swipeEdge = SwipeEdge.left;
  double? _startTouchY;
  double? _currentTouchY;
  double _commitStartAnimation = 1.0;

  NavigatorState? _gestureNavigator;
  Animation<double>? _settlingAnimation;
  AnimationStatusListener? _settlingListener;
  bool _registered = false;

  late final PredictiveBackParticipant _participant = PredictiveBackParticipant(
    priority: PredictiveBackPriority.route,
    route: widget.route,
    canResume: _canResumeGesture,
    canClaim: _canClaimFreshGesture,
    onStart: _handleStartBackGesture,
    onUpdate: _handleUpdateBackGestureProgress,
    onCancel: _handleCancelBackGesture,
    onCommit: _handleCommitBackGesture,
    onForceCancel: _handleForceCancelBackGesture,
  );

  bool get _isDragging =>
      _phase == _PredictiveBackPhase.start ||
      _phase == _PredictiveBackPhase.update;

  bool get _isEnabled =>
      widget.route.isCurrent && widget.route.popGestureEnabled;

  bool _canResumeGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent) return false;
    final route = widget.route;
    if (_isDragging) {
      return route.isCurrent;
    }
    if (_phase == _PredictiveBackPhase.cancel && _gestureNavigator != null) {
      return _canStartIgnoringAnimationCompleted(route);
    }
    return false;
  }

  bool _canClaimFreshGesture(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent) return false;
    return _isEnabled;
  }

  static bool _canStartIgnoringAnimationCompleted(ModalRoute<dynamic> route) {
    if (!route.isCurrent || route.isFirst || route.willHandlePopInternally) {
      return false;
    }
    // ignore: deprecated_member_use, invalid_use_of_protected_member
    if (route.hasScopedWillPopCallback ||
        route.popDisposition == RoutePopDisposition.doNotPop) {
      return false;
    }
    return true;
  }

  double _routeProgressFromBackEvent(PredictiveBackEvent backEvent) {
    final raw = (1.0 - backEvent.progress).clamp(0.0, 1.0);
    if (!widget.enableCardVisual) return raw;
    return raw.clamp(0.001, 0.9999);
  }

  bool _handleStartBackGesture(PredictiveBackEvent backEvent) {
    final route = widget.route;

    if (_isDragging) {
      if (!backEvent.isButtonEvent && route.isCurrent) {
        _phase = _PredictiveBackPhase.start;
        _swipeEdge = backEvent.swipeEdge;
        _startTouchY ??= backEvent.touchOffset?.dy;
        _currentTouchY = backEvent.touchOffset?.dy ?? _currentTouchY;
        route.handleUpdateBackGestureProgress(
          progress: _routeProgressFromBackEvent(backEvent),
        );
        _markVisualDirty();
        return true;
      }
      _phase = _PredictiveBackPhase.cancel;
      _cancelAndSettle();
      return false;
    }

    if (_phase == _PredictiveBackPhase.cancel &&
        _gestureNavigator != null &&
        _canStartIgnoringAnimationCompleted(route)) {
      _detachSettlingListener();
      // ignore: invalid_use_of_protected_member
      route.controller?.stop();
      _phase = _PredictiveBackPhase.start;
      _swipeEdge = backEvent.swipeEdge;
      _startTouchY = backEvent.touchOffset?.dy;
      _currentTouchY = backEvent.touchOffset?.dy;
      if (backEvent.progress > 0) {
        route.handleUpdateBackGestureProgress(
          progress: _routeProgressFromBackEvent(backEvent),
        );
      }
      _markVisualDirty();
      return true;
    }

    if (backEvent.isButtonEvent || !_isEnabled) {
      return false;
    }

    final navigator = route.navigator;
    if (navigator == null) return false;

    _phase = _PredictiveBackPhase.start;
    _swipeEdge = backEvent.swipeEdge;
    _startTouchY = backEvent.touchOffset?.dy;
    _currentTouchY = backEvent.touchOffset?.dy;
    _gestureNavigator = navigator;
    if (widget.enableCardVisual) {
      _visualActive = true;
      PredictiveBackCoordinator.instance.beginVisualRoute(navigator, route);
    }
    route.handleStartBackGesture(
      progress: _routeProgressFromBackEvent(backEvent),
    );
    _markVisualDirty();
    return true;
  }

  void _handleUpdateBackGestureProgress(PredictiveBackEvent backEvent) {
    if (!_isDragging) return;
    _phase = _PredictiveBackPhase.update;
    _swipeEdge = backEvent.swipeEdge;
    _startTouchY ??= backEvent.touchOffset?.dy;
    if (backEvent.touchOffset != null) {
      _currentTouchY = backEvent.touchOffset!.dy;
    }
    widget.route.handleUpdateBackGestureProgress(
      progress: _routeProgressFromBackEvent(backEvent),
    );
    _markVisualDirty();
  }

  void _handleCancelBackGesture() {
    if (!_isDragging) return;
    _phase = _PredictiveBackPhase.cancel;
    _cancelAndSettle();
  }

  void _handleForceCancelBackGesture() {
    if (!_isDragging) return;
    _phase = _PredictiveBackPhase.cancel;
    _cancelAndSettle();
  }

  void _handleCommitBackGesture() {
    if (!_isDragging) return;
    _commitStartAnimation = (widget.route.animation?.value ?? 1.0).clamp(
      0.001,
      1.0,
    );
    _phase = _PredictiveBackPhase.commit;
    _markVisualDirty();
    _commitWithoutReplay();
  }

  static Duration _commitDuration(double remainingValue) {
    final clamped = remainingValue.clamp(0.0, 1.0);
    return Duration(milliseconds: (160 + 60 * clamped).round());
  }

  static Duration _cancelDuration(double distance) {
    final clamped = distance.clamp(0.0, 1.0);
    return Duration(milliseconds: (130 + 130 * clamped).round());
  }

  void _commitWithoutReplay() {
    final route = widget.route;
    final navigator = _gestureNavigator;
    if (navigator == null) return;
    try {
      if (route.isCurrent) {
        navigator.pop();
        if (widget.applySettleCurveOnCommit) {
          // ignore: invalid_use_of_protected_member
          final controller = route.controller;
          if (controller != null && controller.isAnimating) {
            controller.animateBack(
              0.0,
              duration: _commitDuration(controller.value),
              curve: _kSettleCurve,
            );
          }
        }
      }
    } finally {
      _finishUserGestureWhenSettled(route.animation);
    }
  }

  void _cancelAndSettle() {
    final route = widget.route;
    try {
      if (route.isCurrent) {
        // ignore: invalid_use_of_protected_member
        final controller = route.controller;
        if (controller != null && !controller.isCompleted) {
          controller.animateTo(
            1.0,
            duration: _cancelDuration(1.0 - controller.value),
            curve: _kSettleCurve,
          );
        }
      }
    } finally {
      _markVisualDirty();
      _finishUserGestureWhenSettled(route.animation);
    }
  }

  void _finishUserGestureWhenSettled(Animation<double>? animation) {
    if (_gestureNavigator == null) return;
    if (animation == null || !animation.isAnimating) {
      _finishUserGesture();
      return;
    }
    if (_settlingListener != null) return;
    late final AnimationStatusListener listener;
    listener = (AnimationStatus status) {
      if (status == AnimationStatus.completed ||
          status == AnimationStatus.dismissed) {
        _finishUserGesture();
      }
    };
    _settlingAnimation = animation;
    _settlingListener = listener;
    animation.addStatusListener(listener);
  }

  void _detachSettlingListener() {
    final listener = _settlingListener;
    if (listener != null) {
      _settlingAnimation?.removeStatusListener(listener);
    }
    _settlingAnimation = null;
    _settlingListener = null;
  }

  void _finishUserGesture({bool deferred = false}) {
    final navigator = _gestureNavigator;
    final hadVisual = _visualActive;
    _detachSettlingListener();
    _phase = _PredictiveBackPhase.idle;
    _startTouchY = null;
    _currentTouchY = null;
    _visualActive = false;

    if (hadVisual) {
      void endVisual() {
        PredictiveBackCoordinator.instance.endVisualRoute(
          navigator,
          widget.route,
        );
      }

      if (deferred) {
        scheduleMicrotask(endVisual);
      } else {
        endVisual();
      }
    }

    if (navigator == null) {
      if (!deferred) _markVisualDirty();
      return;
    }
    _gestureNavigator = null;

    void stop() {
      if (navigator.mounted) navigator.didStopUserGesture();
    }

    if (deferred) {
      scheduleMicrotask(stop);
    } else {
      stop();
      _markVisualDirty();
    }
  }

  void _markVisualDirty() {
    if (widget.enableCardVisual && mounted) {
      setState(() {});
    }
  }

  void _syncRegistration() {
    if (!PredictiveBackCoordinator.isSupportedPlatform || !widget.enabled) {
      if (_registered) {
        PredictiveBackCoordinator.instance.unregister(_participant);
        _registered = false;
      }
      if (_isDragging) {
        _phase = _PredictiveBackPhase.cancel;
        _cancelAndSettle();
      }
      return;
    }
    if (!_registered) {
      PredictiveBackCoordinator.instance.register(_participant);
      _registered = true;
    }
  }

  @override
  void initState() {
    super.initState();
    _syncRegistration();
  }

  @override
  void didUpdateWidget(_PredictiveBackGestureDetector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.enabled != widget.enabled) {
      _syncRegistration();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncRegistration();
  }

  @override
  void dispose() {
    if (_registered) {
      PredictiveBackCoordinator.instance.unregister(_participant);
      _registered = false;
    }
    _finishUserGesture(deferred: true);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final snapshot = widget.enableCardVisual
        ? _PredictiveBackVisualSnapshot(
            active: _visualActive,
            phase: _phase,
            swipeEdge: _swipeEdge,
            startTouchY: _startTouchY,
            currentTouchY: _currentTouchY,
            commitStartAnimation: _commitStartAnimation,
          )
        : null;
    return widget.builder(context, snapshot);
  }
}

/// 弹框预演和路由进度分开，避免预演带动遮罩和入场动画。
/// 确认时从当前姿态退场，取消时沿原路径恢复，期间可以再次接手。
class _NativeModalPredictiveBack extends StatefulWidget {
  const _NativeModalPredictiveBack({
    required this.route,
    required this.style,
    required this.child,
    this.alignment,
  });

  final ModalRoute<dynamic> route;
  final PredictiveBackModalStyle style;
  final AlignmentGeometry? alignment;
  final Widget child;

  @override
  State<_NativeModalPredictiveBack> createState() =>
      _NativeModalPredictiveBackState();
}

class _NativeModalPredictiveBackState extends State<_NativeModalPredictiveBack>
    with SingleTickerProviderStateMixin {
  static const Curve _kCancelCurve = Curves.fastEaseInToSlowEaseOut;

  // M3 Dialog 原生居中微缩 + 轻跟指参数。
  static const double _kDialogScaleDelta = 0.10; // 1.0 → 0.90
  static const double _kDialogMaxShiftX = 14.0;
  static const double _kDialogMaxShiftY = 12.0;

  late final AnimationController _preview = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );

  _PredictiveBackPhase _phase = _PredictiveBackPhase.idle;
  SwipeEdge _swipeEdge = SwipeEdge.left;
  double? _startTouchY;
  double? _currentTouchY;
  NavigatorState? _gestureNavigator;
  Animation<double>? _exitAnimation;
  AnimationStatusListener? _exitListener;
  bool _registered = false;

  late final PredictiveBackParticipant _participant = PredictiveBackParticipant(
    priority: PredictiveBackPriority.route,
    route: widget.route,
    canResume: _canResume,
    canClaim: _canClaim,
    onStart: _handleStart,
    onUpdate: _handleUpdate,
    onCancel: _handleCancel,
    onCommit: _handleCommit,
    onForceCancel: _handleCancel,
  );

  bool get _isDragging =>
      _phase == _PredictiveBackPhase.start ||
      _phase == _PredictiveBackPhase.update;

  bool _canResume(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent) return false;
    if (_isDragging) return widget.route.isCurrent;
    if (_phase == _PredictiveBackPhase.cancel && _preview.isAnimating) {
      return widget.route.isCurrent && widget.route.popGestureEnabled;
    }
    return false;
  }

  bool _canClaim(PredictiveBackEvent backEvent) {
    if (backEvent.isButtonEvent) return false;
    return widget.route.isCurrent && widget.route.popGestureEnabled;
  }

  bool _handleStart(PredictiveBackEvent backEvent) {
    final route = widget.route;
    if (_isDragging) {
      if (!backEvent.isButtonEvent && route.isCurrent) {
        _phase = _PredictiveBackPhase.start;
        _swipeEdge = backEvent.swipeEdge;
        _startTouchY ??= backEvent.touchOffset?.dy;
        _currentTouchY = backEvent.touchOffset?.dy ?? _currentTouchY;
        _preview.value = backEvent.progress.clamp(0.0, 1.0);
        return true;
      }
      _handleCancel();
      return false;
    }

    if (_phase == _PredictiveBackPhase.cancel &&
        _preview.isAnimating &&
        route.isCurrent &&
        route.popGestureEnabled) {
      final navigator = route.navigator;
      if (navigator == null) return false;
      _preview.stop();
      _phase = _PredictiveBackPhase.start;
      _swipeEdge = backEvent.swipeEdge;
      _startTouchY = backEvent.touchOffset?.dy;
      _currentTouchY = backEvent.touchOffset?.dy;
      if (_gestureNavigator == null) {
        _gestureNavigator = navigator;
        navigator.didStartUserGesture();
      }
      if (backEvent.progress > 0) {
        _preview.value = backEvent.progress.clamp(0.0, 1.0);
      }
      return true;
    }

    if (backEvent.isButtonEvent ||
        !route.isCurrent ||
        !route.popGestureEnabled) {
      return false;
    }
    final navigator = route.navigator;
    if (navigator == null) return false;

    _phase = _PredictiveBackPhase.start;
    _swipeEdge = backEvent.swipeEdge;
    _startTouchY = backEvent.touchOffset?.dy;
    _currentTouchY = backEvent.touchOffset?.dy;
    _gestureNavigator = navigator;
    navigator.didStartUserGesture();
    _preview.value = backEvent.progress.clamp(0.0, 1.0);
    return true;
  }

  void _handleUpdate(PredictiveBackEvent backEvent) {
    if (!_isDragging) return;
    _phase = _PredictiveBackPhase.update;
    _swipeEdge = backEvent.swipeEdge;
    _startTouchY ??= backEvent.touchOffset?.dy;
    if (backEvent.touchOffset != null) {
      _currentTouchY = backEvent.touchOffset!.dy;
    }
    _preview.value = backEvent.progress.clamp(0.0, 1.0);
  }

  void _handleCancel() {
    if (!_isDragging) return;
    _phase = _PredictiveBackPhase.cancel;
    // 立即释放手势计数，恢复期间也允许点击或滚动内容。
    _releaseUserGesture();
    final distance = _preview.value;
    if (distance <= 0.001) {
      _preview.value = 0.0;
      _phase = _PredictiveBackPhase.idle;
      return;
    }
    _preview
        .animateBack(
          0.0,
          duration: Duration(milliseconds: (120 + 100 * distance).round()),
          curve: _kCancelCurve,
        )
        .then((_) {
          if (mounted && _phase == _PredictiveBackPhase.cancel) {
            _phase = _PredictiveBackPhase.idle;
            _startTouchY = null;
            _currentTouchY = null;
          }
        }, onError: (_) {});
  }

  void _handleCommit() {
    if (!_isDragging) return;
    final route = widget.route;
    final navigator = _gestureNavigator;
    if (navigator == null || !route.isCurrent) {
      _handleCancel();
      return;
    }
    // 预演中可能开始录音或出现未保存内容，松手时再次检查退出保护。
    if (route.popDisposition == RoutePopDisposition.doNotPop) {
      _handleCancel();
      route.onPopInvokedWithResult(false, null);
      return;
    }
    _phase = _PredictiveBackPhase.commit;
    try {
      navigator.pop();
    } finally {
      if (route.isActive && route.animation?.isAnimating != true) {
        _preview.value = 0.0;
        _phase = _PredictiveBackPhase.idle;
      }
      _releaseUserGestureWhenExited(route.animation);
    }
  }

  void _releaseUserGestureWhenExited(Animation<double>? animation) {
    if (_gestureNavigator == null) return;
    if (animation == null || !animation.isAnimating) {
      _releaseUserGesture();
      return;
    }
    if (_exitListener != null) return;
    late final AnimationStatusListener listener;
    listener = (AnimationStatus status) {
      if (status == AnimationStatus.completed ||
          status == AnimationStatus.dismissed) {
        _releaseUserGesture();
      }
    };
    _exitAnimation = animation;
    _exitListener = listener;
    animation.addStatusListener(listener);
  }

  void _detachExitListener() {
    final listener = _exitListener;
    if (listener != null) {
      _exitAnimation?.removeStatusListener(listener);
    }
    _exitAnimation = null;
    _exitListener = null;
  }

  void _releaseUserGesture({bool deferred = false}) {
    _detachExitListener();
    final navigator = _gestureNavigator;
    if (navigator == null) return;
    _gestureNavigator = null;
    void stop() {
      if (navigator.mounted) navigator.didStopUserGesture();
    }

    if (deferred) {
      scheduleMicrotask(stop);
    } else {
      stop();
    }
  }

  void _syncRegistration() {
    if (!PredictiveBackCoordinator.isSupportedPlatform) {
      if (_registered) {
        PredictiveBackCoordinator.instance.unregister(_participant);
        _registered = false;
      }
      return;
    }
    if (!_registered) {
      PredictiveBackCoordinator.instance.register(_participant);
      _registered = true;
    }
  }

  @override
  void initState() {
    super.initState();
    _syncRegistration();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncRegistration();
  }

  @override
  void dispose() {
    if (_registered) {
      PredictiveBackCoordinator.instance.unregister(_participant);
      _registered = false;
    }
    _releaseUserGesture(deferred: true);
    _preview.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _preview,
      child: widget.child,
      builder: (context, child) {
        final raw = _preview.value.clamp(0.0, 1.0);
        var eased = raw == 0.0 ? 0.0 : Curves.easeOutCubic.transform(raw);
        if (widget.style == PredictiveBackModalStyle.anchoredDialog &&
            _phase == _PredictiveBackPhase.commit) {
          // 路由每帧重建转场。按返程剩余比例释放跟手姿态，落点才能对齐屏幕锚点。
          eased *= const FlippedCurve(
            Curves.fastOutSlowIn,
          ).transform(widget.route.animation!.value);
        }

        if (widget.style == PredictiveBackModalStyle.bottomSheet) {
          // 仅改变面板本身，取消与提交都保持底页原有的位置。
          final width = MediaQuery.sizeOf(context).width;
          final scale = isReducedMotionEnabled(context) || width <= 0
              ? 1.0
              : 1 - (2 * FluxSpacing.small / width).clamp(0.0, .08) * eased;
          return Transform.scale(
            scale: scale,
            alignment: widget.alignment ?? Alignment.bottomCenter,
            child: child,
          );
        }

        // dialog / menu：居中（或按触发锚点原地）微缩 + 顺指微移 + 轻上下跟手。
        final scale = 1.0 - _kDialogScaleDelta * eased;
        final dir = _swipeEdge == SwipeEdge.right ? -1.0 : 1.0;
        final dx = dir * _kDialogMaxShiftX * eased;
        final screenHeight = MediaQuery.sizeOf(context).height;
        final rawY = (_currentTouchY != null && _startTouchY != null)
            ? _currentTouchY! - _startTouchY!
            : 0.0;
        final dy = (rawY != 0.0 && screenHeight > 0 && eased > 0.0)
            ? Curves.easeOut.transform(
                    clampDouble(rawY.abs() / screenHeight, 0.0, 1.0),
                  ) *
                  rawY.sign *
                  _kDialogMaxShiftY *
                  eased
            : 0.0;

        return Transform.translate(
          offset: Offset(dx, dy),
          child: Transform.scale(
            scale: scale,
            alignment: widget.alignment ?? Alignment.center,
            child: child,
          ),
        );
      },
    );
  }
}

/// 给 [PageRouteBuilder] 自定义转场补挂 Android 预测式返回手势。
///
/// 仅驱动路由动画进度，视觉完全由 [transitionBuilder] 决定（Hero 飞行与自定义淡入保持一致）。
/// 非 Android 平台不挂探测器，零额外开销。
Widget buildPredictiveBackPageTransitions(
  BuildContext context,
  Animation<double> animation,
  Animation<double> secondaryAnimation,
  Widget child, {
  required Widget Function(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  )
  transitionBuilder,
}) {
  final route = ModalRoute.of(context);
  if (route == null) {
    return transitionBuilder(context, animation, secondaryAnimation, child);
  }

  Widget buildContent(BuildContext ctx) => transitionBuilder(
    ctx,
    animation,
    secondaryAnimation,
    RouteContentInteraction(route: route, child: child),
  );

  return RouteInputGate(
    route: route,
    child: PredictiveBackCoordinator.isSupportedPlatform
        ? _PredictiveBackGestureDetector(
            route: route,
            builder: (ctx, _) => buildContent(ctx),
          )
        : Builder(builder: buildContent),
  );
}

/// 给底部弹框、对话框、弹出菜单、自定义 [PageRouteBuilder] 等 [ModalRoute]
/// 补挂 Android 预测返回手势。
///
/// 通过 [style] 区分：
/// - [PredictiveBackModalStyle.bottomSheet]：面板贴底等比微缩。
/// - [PredictiveBackModalStyle.dialog]：M3 居中微缩 + 轻跟指；
/// - [PredictiveBackModalStyle.anchoredDialog]：提交后消除跟手变换，归位到来源；
/// - [PredictiveBackModalStyle.routeAnimation]：直驱路由动画（Hero/自定义页）。
///
/// 只在 Android 生效；其它平台原样返回 [child]。
Widget wrapPredictiveBackForModalRoute({
  required ModalRoute<dynamic> route,
  required Widget child,
  PredictiveBackModalStyle style = PredictiveBackModalStyle.routeAnimation,
  AlignmentGeometry? alignment,
}) {
  if (!PredictiveBackCoordinator.isSupportedPlatform) return child;
  if (style == PredictiveBackModalStyle.routeAnimation) {
    return _PredictiveBackGestureDetector(
      route: route,
      builder: (BuildContext context, _) => child,
    );
  }
  return _NativeModalPredictiveBack(
    route: route,
    style: style,
    alignment: alignment,
    child: child,
  );
}
