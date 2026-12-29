import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'flux_circular_progress.dart';
import 'flux_motion.dart';
import 'flux_theme.dart';
import 'motion.dart';
import 'refresh_reveal.dart';

enum FluxRefreshTrigger { onEdge, anywhere }

enum _RefreshPhase { drag, armed, snap, refresh, done, canceled }

/// 在滚动区域顶部下拉刷新，支持继续下拉触发二级动作。
///
/// 统一管理下拉、越过阈值、吸附、刷新与退场。
/// 取消和完成都会使指示器回到顶缘。
///
/// 进度图形可在 [FluxRefreshTheme] 中覆盖。自定义位置使用 [indicatorBuilder]。
class FluxRefreshIndicator extends StatefulWidget {
  final Widget child;

  /// 独立使用时由宿主提供当前语言下的刷新名称。
  final String? semanticLabel;
  final Future<void> Function() onRefresh;
  final Future<void> Function()? onSecondaryAction;
  final bool externalReveal;
  final double Function()? revealOffset;
  final Widget Function(BuildContext, double, bool, bool)?
  secondaryActionBuilder;

  /// 指示器顶部偏移(overlay 悬浮头部下方的列表用)。
  final double edgeOffset;

  /// 指示器悬停位(圆片顶边到 [edgeOffset] 的距离)。
  final double displacement;

  /// 到达刷新阈值所需的拖动距离，单位为逻辑像素。未指定时按视口比例计算。
  final double? triggerDistance;

  /// 宿主可用同一刷新进度拉伸封面，取消、刷新完成时连续回到零。
  final ValueChanged<double>? onPullExtentChanged;

  /// 在刷新叠层中放置指示器，传入的子节点已包含加载、淡入与退场动画。
  final Widget Function(BuildContext, Widget)? indicatorBuilder;

  final ScrollNotificationPredicate notificationPredicate;
  final FluxRefreshTrigger triggerMode;

  /// 嵌套滚动的实际刷新边缘，外层标题与内层列表都到顶时才接受下拉。
  final ScrollNotificationPredicate? edgePredicate;

  const FluxRefreshIndicator({
    super.key,
    required this.child,
    required this.onRefresh,
    this.semanticLabel,
    this.onSecondaryAction,
    this.externalReveal = false,
    this.revealOffset,
    this.secondaryActionBuilder,
    this.edgeOffset = 0.0,
    this.displacement = 40.0,
    this.triggerDistance,
    this.onPullExtentChanged,
    this.indicatorBuilder,
    this.notificationPredicate = defaultScrollNotificationPredicate,
    this.triggerMode = FluxRefreshTrigger.onEdge,
    this.edgePredicate,
  }) : assert(triggerDistance == null || triggerDistance > 0);

  @override
  State<FluxRefreshIndicator> createState() => FluxRefreshIndicatorState();
}

/// 拖满(positionController=1)所需下拉距离占视口比例,同 SDK。
const double _kDragContainerExtentPercentage = 0.25;

/// 位移因子上限:滑出行程 = (displacement+圆片) × position × 1.5,同 SDK。
const double _kDragSizeFactorLimit = 1.5;

/// 吸附与收起共用临界阻尼，按 0.01 的收敛阈值取整到 175 ms。
const Duration _kPositionDuration = Duration(milliseconds: 175);
final Curve _kPositionCurve = const FluxSpring(
  dampingRatio: 1,
  stiffness: 1500,
).curveFor(_kPositionDuration, visibilityThreshold: 0.01);

/// 容器和进度图形分别占 48 和 38。
const double _kContainedSize = 48;
const double _kContainedIndicatorSize = 38;

/// 通过 `GlobalKey<FluxRefreshIndicatorState>` 调用 [show] 触发刷新。
class FluxRefreshIndicatorState extends State<FluxRefreshIndicator>
    with SingleTickerProviderStateMixin
    implements RefreshRevealHandle {
  late final AnimationController _positionController;
  late final Animation<double> _positionFactor;
  late final Animation<double> _opacity;

  _RefreshPhase? _status;
  late Future<void> _pendingRefreshFuture;
  bool? _isIndicatorAtTop;
  double? _dragOffset;
  bool _secondaryArmed = false;
  bool _secondaryOpening = false;
  bool _resumedDrag = false;
  double? _resumedVelocity;
  double _nativeOverscroll = 0;
  double? _lastDragY;
  VelocityTracker? _velocityTracker;
  int? _primaryPointer;
  int _transition = 0;
  int _secondarySession = 0;
  Completer<void>? _refreshCompleter;
  bool _resettingMode = false;

  /// 外层下拉区域仍在展示或接管手势。
  bool get isRevealing =>
      mounted &&
      widget.externalReveal &&
      (widget.revealOffset != null
          ? widget.revealOffset!() > 0
          : (_dragOffset ?? 0) > 0 || _secondaryOpening);

  RefreshRevealGeometry? get _revealGeometry => widget.externalReveal
      ? RefreshRevealGeometry(
          viewportExtent: MediaQuery.sizeOf(context).height,
          topInset: MediaQuery.viewPaddingOf(context).top,
          contentExtent: 80 + MediaQuery.textScalerOf(context).scale(36),
        )
      : null;

  void _notifyReveal() {
    if (!widget.externalReveal || !mounted || _resettingMode) return;
    RefreshRevealNotification(
      _dragging ? (_dragOffset ?? 0) / 168 : _positionController.value,
      _secondaryArmed,
      _status == _RefreshPhase.refresh || _status == _RefreshPhase.snap,
      dragging: _dragging && !_secondaryOpening,
      refreshArmed: _status == _RefreshPhase.armed,
      velocity:
          _resumedVelocity ??
          _velocityTracker?.getVelocity().pixelsPerSecond.dy ??
          0,
      geometry: _revealGeometry,
      handle: this,
    ).dispatch(context);
  }

  @override
  bool get canResumeDrag =>
      mounted &&
      widget.externalReveal &&
      widget.onSecondaryAction != null &&
      _status != _RefreshPhase.snap &&
      _status != _RefreshPhase.refresh;

  @override
  double get resumeExtent =>
      mounted ? (_revealGeometry?.secondaryExtent ?? 0) : 0;

  @override
  void beginResumedDrag(double visibleOffset) {
    if (!canResumeDrag) return;
    // 旧二楼 Future 及刷新退场动画都失去收尾权，不能清掉新拖动。
    _secondarySession++;
    _transition++;
    _positionController.stop();
    _secondaryOpening = false;
    _secondaryArmed = false;
    _resumedDrag = true;
    _resumedVelocity = 0;
    _primaryPointer = null;
    _velocityTracker = null;
    _lastDragY = null;
    _nativeOverscroll = 0;
    _isIndicatorAtTop = true;
    _status = _RefreshPhase.drag;
    _updateTwoStageOffset(_revealGeometry!.distanceFor(visibleOffset));
  }

  @override
  double updateResumedDrag(double delta) {
    if (!canResumeDrag || !_resumedDrag) return 0;
    final next = (_dragOffset ?? 0) + delta;
    _updateTwoStageOffset(next.clamp(0.0, 1000.0));
    return math.min(0, next);
  }

  @override
  void endResumedDrag(double velocity) {
    if (!mounted || !_resumedDrag) return;
    _resumedDrag = false;
    _resumedVelocity = velocity;
    _releaseTwoStage();
  }

  @override
  void cancelResumedDrag() {
    if (!mounted || !_resumedDrag) return;
    _resumedDrag = false;
    _resumedVelocity = 0;
    _dismiss(_RefreshPhase.canceled);
  }

  bool get _dragging =>
      _status == _RefreshPhase.drag || _status == _RefreshPhase.armed;

  bool _handleTwoStageScroll(ScrollNotification notification) {
    if (!widget.notificationPredicate(notification)) return false;
    if (_resumedDrag || _secondaryOpening) return false;
    // 整页跟手时抵消列表自己的回弹，保持顶栏与内容同速。
    if (widget.externalReveal &&
        notification.metrics.axisDirection == AxisDirection.down) {
      final overscroll =
          (notification.metrics.minScrollExtent - notification.metrics.pixels)
              .clamp(0.0, double.infinity);
      if (_nativeOverscroll != overscroll) {
        setState(() => _nativeOverscroll = overscroll);
      }
    }
    if (notification is ScrollStartNotification &&
        notification.dragDetails != null &&
        notification.metrics.axisDirection == AxisDirection.down &&
        notification.metrics.extentBefore == 0 &&
        (_status == null ||
            (widget.externalReveal &&
                (_status == _RefreshPhase.canceled ||
                    _status == _RefreshPhase.done))) &&
        !_secondaryOpening) {
      _transition++;
      _positionController.stop();
      _status = null;
      _isIndicatorAtTop = null;
      _dragOffset = null;
      _secondaryArmed = false;
      _resumedVelocity = null;
      _nativeOverscroll = 0;
      _lastDragY = notification.dragDetails!.globalPosition.dy;
      _start(AxisDirection.down);
      setState(() => _status = _RefreshPhase.drag);
      _updateTwoStageOffset(_dragOffset!);
      return false;
    }
    if (!_dragging) return false;
    if (notification.metrics.axisDirection != AxisDirection.down ||
        notification.metrics.extentBefore > 0) {
      _dismiss(_RefreshPhase.canceled);
      return false;
    }
    double? delta;
    if (notification is ScrollUpdateNotification) {
      if (notification.dragDetails == null) {
        _releaseTwoStage();
        return false;
      }
      final y = notification.dragDetails!.globalPosition.dy;
      delta = y - (_lastDragY ?? y);
      _lastDragY = y;
    } else if (notification is OverscrollNotification) {
      if (notification.dragDetails == null) {
        _releaseTwoStage();
        return false;
      }
      // 同一帧可能同时收到滚动和越界通知，按屏幕指针位置只累计一次位移。
      final y = notification.dragDetails!.globalPosition.dy;
      delta = y - (_lastDragY ?? y);
      _lastDragY = y;
    } else if (notification is ScrollEndNotification) {
      _releaseTwoStage();
      return false;
    }
    if (delta != null) {
      final offset = ((_dragOffset ?? 0) + delta).clamp(0.0, 1000.0);
      _nativeOverscroll =
          (notification.metrics.minScrollExtent - notification.metrics.pixels)
              .clamp(0.0, double.infinity);
      _updateTwoStageOffset(offset);
    }
    return false;
  }

  void _updateTwoStageOffset(double offset) {
    final wasSecondary = _secondaryArmed;
    final geometry = _revealGeometry;
    final visibleOffset = geometry?.offsetFor(offset) ?? offset;
    final refreshThreshold = geometry?.refreshExtent ?? 72;
    final secondaryThreshold = geometry?.secondaryExtent ?? 168;
    setState(() {
      _dragOffset = offset;
      if (visibleOffset >= secondaryThreshold) _secondaryArmed = true;
      if (visibleOffset < secondaryThreshold - 20) _secondaryArmed = false;
      if (visibleOffset >= refreshThreshold) {
        _status = _RefreshPhase.armed;
      }
      if (visibleOffset < refreshThreshold - 16) {
        _status = _RefreshPhase.drag;
      }
      _positionController.value = (offset / 168).clamp(
        0.0,
        widget.externalReveal ? 4.0 : 1.0,
      );
    });
    _notifyReveal();
    if (!wasSecondary && _secondaryArmed) HapticFeedback.lightImpact();
  }

  void _releaseTwoStage() {
    if (!_dragging || _secondaryOpening) return;
    _notifyReveal();
    if (_secondaryArmed && widget.onSecondaryAction != null) {
      _secondaryOpening = true;
      final session = ++_secondarySession;
      // 二段操作接手当前位移，返回前保持画面，避免先收回再展开。
      // 外层已经持有当前位移，当次松手直接交接，不再延后一轮事件循环。
      unawaited(() async {
        try {
          if (!widget.externalReveal) {
            await _dismiss(_RefreshPhase.canceled);
          }
          if (mounted && session == _secondarySession) {
            await widget.onSecondaryAction?.call();
          }
        } catch (error, stack) {
          _reportError(error, stack, 'onSecondaryAction');
        } finally {
          if (mounted && session == _secondarySession) {
            if (widget.externalReveal) {
              // 页面已归位，先清空整轮手势，防止动画监听器再次发出旧位移。
              setState(() {
                _status = null;
                _dragOffset = null;
                _isIndicatorAtTop = null;
                _nativeOverscroll = 0;
                _lastDragY = null;
                _secondaryArmed = false;
              });
              _positionController.stop();
              _positionController.value = 0;
            }
            _secondaryOpening = false;
            _notifyReveal();
          }
        }
      }());
    } else if (_status == _RefreshPhase.armed) {
      _show();
    } else {
      _dismiss(_RefreshPhase.canceled);
    }
  }

  @override
  void initState() {
    super.initState();
    _positionController = AnimationController(
      vsync: this,
      // 预留二楼行程，切换单双阶段刷新时无需重建控制器或列表子树。
      upperBound: 4,
    );
    _positionController.addListener(_notifyReveal);
    _positionFactor = _positionController.drive(
      Tween<double>(begin: 0.0, end: _kDragSizeFactorLimit),
    );
    // 入场淡入:position 到达 armed 阈值(1/1.5)时不透明度拉满,
    // 对应 SDK 的 valueColor alpha 渐变。
    _opacity = Animation<double>.fromValueListenable(
      _positionController,
      transformer: (value) => (value * _kDragSizeFactorLimit).clamp(0.0, 1.0),
    );
    _positionController.addListener(_notifyPullExtent);
  }

  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduceMotion = isReducedMotionEnabled(context);
  }

  void _notifyPullExtent() {
    widget.onPullExtentChanged?.call(
      _positionFactor.value * widget.displacement,
    );
  }

  @override
  void didUpdateWidget(FluxRefreshIndicator oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.externalReveal == oldWidget.externalReveal &&
        (widget.onSecondaryAction == null) ==
            (oldWidget.onSecondaryAction == null)) {
      return;
    }
    // 切回普通刷新时保留列表子树，只清掉旧的双阶段手势与异步回调。
    _resettingMode = true;
    _transition++;
    _secondarySession++;
    _resumedDrag = false;
    _resumedVelocity = null;
    _positionController.stop();
    _status = null;
    _dragOffset = null;
    _isIndicatorAtTop = null;
    _secondaryArmed = _secondaryOpening = false;
    _nativeOverscroll = 0;
    _lastDragY = null;
    _primaryPointer = null;
    _velocityTracker = null;
    _positionController.value = 0;
    if (_refreshCompleter?.isCompleted == false) _refreshCompleter!.complete();
    _refreshCompleter = null;
    _resettingMode = false;
  }

  @override
  void dispose() {
    if (_refreshCompleter?.isCompleted == false) _refreshCompleter!.complete();
    _positionController.dispose();
    super.dispose();
  }

  bool _shouldStart(ScrollNotification notification) {
    // 连续拖动到边缘时也可接上刷新，程序滚动与惯性回弹不触发。
    final userDrag = switch (notification) {
      ScrollStartNotification(:final dragDetails) => dragDetails != null,
      ScrollUpdateNotification(:final dragDetails) ||
      OverscrollNotification(:final dragDetails) =>
        dragDetails != null &&
            widget.triggerMode == FluxRefreshTrigger.anywhere,
      _ => false,
    };
    return userDrag &&
        (widget.edgePredicate?.call(notification) ?? true) &&
        ((notification.metrics.axisDirection == AxisDirection.up &&
                notification.metrics.extentAfter == 0.0) ||
            (notification.metrics.axisDirection == AxisDirection.down &&
                notification.metrics.extentBefore == 0.0)) &&
        _status == null &&
        _start(notification.metrics.axisDirection);
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (widget.onSecondaryAction != null) {
      return _handleTwoStageScroll(notification);
    }
    if (!widget.notificationPredicate(notification)) return false;
    if (_dragging && widget.edgePredicate?.call(notification) == false) {
      // 滚动离开边缘时交还手势，并清空累计距离，下一次回到顶部可立即接续。
      _transition++;
      _positionController.stop();
      setState(() {
        _status = null;
        _dragOffset = null;
        _isIndicatorAtTop = null;
      });
      _positionController.value = 0;
      return false;
    }
    if (_shouldStart(notification)) {
      setState(() => _status = _RefreshPhase.drag);
      // 嵌套滚动可能在抵达顶部的同一帧直接报告剩余越界量。
      if (notification is! OverscrollNotification) return false;
    }
    final bool? indicatorAtTopNow =
        switch (notification.metrics.axisDirection) {
          AxisDirection.down || AxisDirection.up => true,
          AxisDirection.left || AxisDirection.right => null,
        };
    if (indicatorAtTopNow != _isIndicatorAtTop) {
      if (_status == _RefreshPhase.drag || _status == _RefreshPhase.armed) {
        _dismiss(_RefreshPhase.canceled);
      }
    } else if (notification is ScrollUpdateNotification) {
      if (_status == _RefreshPhase.drag || _status == _RefreshPhase.armed) {
        if (notification.metrics.axisDirection == AxisDirection.down) {
          _dragOffset = _dragOffset! - notification.scrollDelta!;
        } else if (notification.metrics.axisDirection == AxisDirection.up) {
          _dragOffset = _dragOffset! + notification.scrollDelta!;
        }
        _checkDragOffset(notification.metrics.viewportDimension);
      }
      if (_status == _RefreshPhase.armed && notification.dragDetails == null) {
        // 手指已离开但滚动还在 ballistic:直接进入刷新。
        _show();
      }
    } else if (notification is OverscrollNotification) {
      if (_status == _RefreshPhase.drag || _status == _RefreshPhase.armed) {
        if (notification.metrics.axisDirection == AxisDirection.down) {
          _dragOffset = _dragOffset! - notification.overscroll;
        } else if (notification.metrics.axisDirection == AxisDirection.up) {
          _dragOffset = _dragOffset! + notification.overscroll;
        }
        _checkDragOffset(notification.metrics.viewportDimension);
      }
    } else if (notification is ScrollEndNotification) {
      switch (_status) {
        case _RefreshPhase.armed:
          if (_positionController.value < 1.0 / _kDragSizeFactorLimit) {
            _dismiss(_RefreshPhase.canceled);
          } else {
            _show();
          }
        case _RefreshPhase.drag:
          _dismiss(_RefreshPhase.canceled);
        case _RefreshPhase.canceled:
        case _RefreshPhase.done:
        case _RefreshPhase.refresh:
        case _RefreshPhase.snap:
        case null:
          break;
      }
    }
    return false;
  }

  bool _handleIndicatorNotification(
    OverscrollIndicatorNotification notification,
  ) {
    if (notification.depth != 0) return false;
    // 整页接管后屏蔽两个方向的系统拉伸，避免反向拖回时再次过度滚动。
    if ((widget.externalReveal &&
            widget.onSecondaryAction != null &&
            (notification.leading || isRevealing)) ||
        (notification.leading && _status == _RefreshPhase.drag)) {
      notification.disallowIndicator();
      return true;
    }
    return false;
  }

  bool _start(AxisDirection direction) {
    assert(_status == null);
    assert(_isIndicatorAtTop == null);
    assert(_dragOffset == null);
    switch (direction) {
      case AxisDirection.down:
      case AxisDirection.up:
        _isIndicatorAtTop = true;
      case AxisDirection.left:
      case AxisDirection.right:
        _isIndicatorAtTop = null;
        return false;
    }
    _dragOffset =
        _revealGeometry?.distanceFor(widget.revealOffset?.call() ?? 0) ?? 0;
    _positionController.value = 0.0;
    return true;
  }

  void _checkDragOffset(double containerExtent) {
    assert(_status == _RefreshPhase.drag || _status == _RefreshPhase.armed);
    // 拉伸封面会压缩内层列表视口，使用刷新宿主高度避免位移反向放大。
    final viewportExtent = widget.onPullExtentChanged == null
        ? containerExtent
        : context.size?.height ?? containerExtent;
    final dragExtent = widget.triggerDistance == null
        ? viewportExtent * _kDragContainerExtentPercentage
        : widget.triggerDistance! * _kDragSizeFactorLimit;
    double newValue = _dragOffset! / dragExtent;
    if (_status == _RefreshPhase.armed) {
      newValue = newValue.clamp(1.0 / _kDragSizeFactorLimit, double.infinity);
    }
    // 带封面拉伸的宿主继续接收深拉进度，超过阈值后增加阻尼。
    if (widget.onPullExtentChanged != null && newValue > 1) {
      newValue = 1 + (newValue - 1) / (1 + (newValue - 1) / 3);
    }
    _positionController.value = newValue.clamp(
      0.0,
      widget.onPullExtentChanged == null ? 1.0 : _positionController.upperBound,
    );
    if (_status == _RefreshPhase.drag &&
        _positionController.value >= 1.0 / _kDragSizeFactorLimit) {
      _status = _RefreshPhase.armed;
      // 过阈值的"武装"时刻给一次轻触感:松手即刷新的信号。
      HapticFeedback.lightImpact();
    }
  }

  Future<void> _dismiss(_RefreshPhase newMode) async {
    final transition = ++_transition;
    await Future<void>.value();
    if (!mounted || transition != _transition) return;
    assert(newMode == _RefreshPhase.canceled || newMode == _RefreshPhase.done);
    setState(() => _status = newMode);
    _notifyReveal();
    try {
      await _positionController
          .animateTo(
            0,
            duration: _reduceMotion ? Duration.zero : _kPositionDuration,
            curve: _kPositionCurve,
          )
          .orCancel;
    } on TickerCanceled {
      return;
    }
    if (mounted && transition == _transition && _status == newMode) {
      _dragOffset = null;
      _isIndicatorAtTop = null;
      _nativeOverscroll = 0;
      _lastDragY = null;
      _secondaryArmed = false;
      setState(() => _status = null);
    }
  }

  void _show() {
    if (_status == _RefreshPhase.refresh || _status == _RefreshPhase.snap) {
      return;
    }
    final transition = ++_transition;
    _secondaryArmed = false;
    assert(_status != _RefreshPhase.refresh);
    assert(_status != _RefreshPhase.snap);
    final completer = Completer<void>();
    _refreshCompleter = completer;
    _pendingRefreshFuture = completer.future;
    _status = _RefreshPhase.snap;
    _notifyReveal();
    _positionController
        .animateTo(
          1.0 / _kDragSizeFactorLimit,
          duration: _reduceMotion ? Duration.zero : _kPositionDuration,
          curve: _kPositionCurve,
        )
        .then<void>((void value) {
          if (mounted &&
              transition == _transition &&
              _status == _RefreshPhase.snap) {
            setState(() => _status = _RefreshPhase.refresh);
            unawaited(_refresh(completer, transition));
          }
        });
  }

  Future<void> _refresh(Completer<void> completer, int transition) async {
    try {
      await widget.onRefresh();
    } catch (error, stack) {
      _reportError(error, stack, 'onRefresh');
    } finally {
      if (!completer.isCompleted) completer.complete();
      if (mounted &&
          transition == _transition &&
          _status == _RefreshPhase.refresh) {
        _dismiss(_RefreshPhase.done);
      }
    }
  }

  void _reportError(Object error, StackTrace stack, String callback) {
    FlutterError.reportError(
      FlutterErrorDetails(
        exception: error,
        stack: stack,
        library: 'flux_ui',
        context: ErrorDescription('执行 FluxRefreshIndicator.$callback 时'),
      ),
    );
  }

  /// 编程式触发刷新。吸附或刷新期间再次调用时共用同一个 Future。
  /// 回调抛出的异常通过 [FlutterError] 上报，不影响下一轮手势。
  Future<void> show({bool atTop = true}) {
    // 二段操作返回前持有本轮手势，快捷键刷新不能打断退场。
    if (_secondaryOpening) return Future<void>.value();
    if (_status != _RefreshPhase.refresh && _status != _RefreshPhase.snap) {
      if (_status == null) {
        _start(atTop ? AxisDirection.down : AxisDirection.up);
      }
      _show();
    }
    return _pendingRefreshFuture;
  }

  @override
  Widget build(BuildContext context) {
    final Widget child = Listener(
      onPointerDown: (event) {
        if (widget.onSecondaryAction == null || _primaryPointer != null) return;
        _primaryPointer = event.pointer;
        _velocityTracker = VelocityTracker.withKind(event.kind)
          ..addPosition(event.timeStamp, event.position);
      },
      onPointerMove: (event) {
        if (event.pointer == _primaryPointer) {
          _velocityTracker?.addPosition(event.timeStamp, event.position);
        }
      },
      onPointerUp: (event) {
        if (event.pointer != _primaryPointer) return;
        _velocityTracker?.addPosition(event.timeStamp, event.position);
        if (widget.onSecondaryAction != null) _releaseTwoStage();
        _primaryPointer = null;
      },
      onPointerCancel: (event) {
        if (event.pointer != _primaryPointer) return;
        _primaryPointer = null;
        _velocityTracker = null;
        if (widget.onSecondaryAction != null && _dragging) {
          _dismiss(_RefreshPhase.canceled);
        }
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: _handleScrollNotification,
        child: NotificationListener<OverscrollIndicatorNotification>(
          onNotification: _handleIndicatorNotification,
          child: widget.child,
        ),
      ),
    );
    assert(() {
      if (_status == null) {
        assert(_dragOffset == null);
        assert(_isIndicatorAtTop == null);
      } else {
        assert(_dragOffset != null);
        assert(_isIndicatorAtTop != null);
      }
      return true;
    }());

    // 与 SDK 同构:**永远**返回 Stack,指示器只是条件加入的第二个
    // child。绝不能在 _status==null 时裸返回 child —— drag 状态在
    // "列表在顶+手指拖动"就会翻转,树根形状随之改变会把整个列表
    // 子树拆掉重建(滚动位置归零、KeepAlive/GlobalKey 重挂报错)。
    return Stack(
      children: <Widget>[
        if (widget.onSecondaryAction != null &&
            widget.secondaryActionBuilder != null)
          Positioned(
            top: widget.edgeOffset,
            left: 0,
            right: 0,
            child: AnimatedBuilder(
              animation: _positionController,
              builder: (context, _) => ClipRect(
                child: Align(
                  alignment: Alignment.topCenter,
                  heightFactor: _positionController.value,
                  child: SizedBox(
                    height: 150,
                    child: widget.secondaryActionBuilder!(
                      context,
                      _positionController.value,
                      _secondaryArmed,
                      _status == _RefreshPhase.refresh ||
                          _status == _RefreshPhase.snap,
                    ),
                  ),
                ),
              ),
            ),
          ),
        // 仅二段下拉会平移正文。普通刷新保留滚动视口自己的裁切范围，
        // 允许列表在不改变滚动几何的情况下为顶栏提供背景。
        ClipRect(
          clipBehavior: widget.onSecondaryAction == null
              ? Clip.none
              : Clip.hardEdge,
          child: AnimatedBuilder(
            animation: _positionController,
            child: child,
            builder: (context, child) => Transform.translate(
              offset: Offset(
                0,
                widget.onSecondaryAction == null
                    ? 0
                    : widget.externalReveal
                    ? -_nativeOverscroll
                    : (150 * _positionController.value - _nativeOverscroll)
                          .clamp(0.0, 150.0),
              ),
              child: child,
            ),
          ),
        ),
        if (_status != null &&
            widget.onSecondaryAction == null &&
            widget.indicatorBuilder != null)
          widget.indicatorBuilder!(context, _buildIndicator()),
        if (_status != null &&
            widget.onSecondaryAction == null &&
            widget.indicatorBuilder == null)
          Positioned(
            top: _isIndicatorAtTop! ? widget.edgeOffset : null,
            bottom: !_isIndicatorAtTop! ? widget.edgeOffset : null,
            left: 0.0,
            right: 0.0,
            // SizeTransition 裁剪式揭示:轻拉只露圆片一条边,与原生同款。
            child: SizeTransition(
              alignment: AlignmentDirectional(
                -1.0,
                _isIndicatorAtTop! ? 1.0 : -1.0,
              ),
              sizeFactor: _positionFactor,
              child: Padding(
                padding: _isIndicatorAtTop!
                    ? EdgeInsets.only(top: _indicatorInset)
                    : EdgeInsets.only(bottom: _indicatorInset),
                child: Align(
                  alignment: _isIndicatorAtTop!
                      ? Alignment.topCenter
                      : Alignment.bottomCenter,
                  child: _buildIndicator(),
                ),
              ),
            ),
          ),
      ],
    );
  }

  double get _indicatorInset => widget.displacement.clamp(0.0, double.infinity);

  Widget _buildIndicator() {
    final Widget indicator = AnimatedBuilder(
      animation: _positionController,
      builder: (context, _) => _ContainedRefreshIndicator(
        semanticLabel: widget.semanticLabel,
        progress: _positionFactor.value,
        // 松手即进入加载形态,完成后在收起过程中退回确定态。
        refreshing:
            _status == _RefreshPhase.snap || _status == _RefreshPhase.refresh,
      ),
    );
    // 默认位置靠顶缘裁剪揭示;自定义容器不保证裁剪方式,保留淡入,
    // 避免浅拉时露出容器中段。
    return widget.indicatorBuilder == null
        ? indicator
        : FadeTransition(opacity: _opacity, child: indicator);
  }
}

/// 下拉过程中 progress 可超过 1，刷新时由宿主选择等待图形。
typedef FluxRefreshBuilder =
    Widget Function(
      BuildContext context, {
      required double progress,
      required bool refreshing,
      required double size,
      required Color color,
    });

/// 只覆盖刷新图案，不接管滚动、触发阈值或刷新生命周期。
class FluxRefreshTheme extends InheritedTheme {
  const FluxRefreshTheme({
    super.key,
    required this.builder,
    required super.child,
  });

  final FluxRefreshBuilder builder;

  static FluxRefreshBuilder? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<FluxRefreshTheme>()?.builder;

  @override
  bool updateShouldNotify(FluxRefreshTheme oldWidget) =>
      builder != oldWidget.builder;

  @override
  Widget wrap(BuildContext context, Widget child) =>
      FluxRefreshTheme(builder: builder, child: child);
}

class _ContainedRefreshIndicator extends StatelessWidget {
  const _ContainedRefreshIndicator({
    required this.progress,
    required this.refreshing,
    required this.semanticLabel,
  });

  final double progress;
  final bool refreshing;
  final String? semanticLabel;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;
    final builder = FluxRefreshTheme.maybeOf(context);
    final content =
        builder?.call(
          context,
          progress: progress,
          refreshing: refreshing,
          size: _kContainedIndicatorSize,
          color: scheme.onPrimaryContainer,
        ) ??
        FluxCircularProgress(
          value: refreshing ? null : progress.clamp(0.0, 1.0),
          size: _kContainedIndicatorSize,
          color: scheme.onPrimaryContainer,
        );
    return SizedBox.square(
      dimension: _kContainedSize,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: theme.shapes.circle(),
          color: scheme.primaryContainer,
        ),
        child: Center(
          child: semanticLabel == null
              ? content
              : Semantics(label: semanticLabel, child: content),
        ),
      ),
    );
  }
}
