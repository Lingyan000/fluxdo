import 'dart:async';
import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';

import 'loading_spinner.dart';
import 'm3e_flags.dart';
import 'm3e_circular_progress.dart';
import 'm3e_motion.dart';

/// Lets a containing home surface move as one sheet, including its toolbar.
class RefreshRevealNotification extends Notification {
  const RefreshRevealNotification(
    this.progress,
    this.armed,
    this.refreshing, {
    this.dragging = true,
    this.refreshArmed = false,
    this.velocity = 0,
    this.geometry,
    this.handle,
  });
  final double progress;
  final bool armed, refreshing;
  final bool dragging, refreshArmed;

  /// Physical pointer speed, before the containing surface applies resistance.
  final double velocity;
  final RefreshRevealGeometry? geometry;
  final RefreshRevealHandle? handle;
}

/// 外层接住二楼动画后，将同一手势交还发起它的刷新组件。
/// 不持有列表或页面，失效的组件会拒绝接管，实际刷新中的请求也不会被取消。
abstract interface class RefreshRevealHandle {
  bool get canResumeDrag;
  double get resumeExtent;
  void beginResumedDrag(double visibleOffset);
  double updateResumedDrag(double delta);
  void endResumedDrag(double velocity);
  void cancelResumedDrag();
}

/// One coordinate system for resistance, thresholds and the revealed surface.
/// Like two-level refresh layouts, the second floor is armed by the visible
/// header extent, not a separate, unrelated raw pointer distance.
class RefreshRevealGeometry {
  const RefreshRevealGeometry({
    required this.viewportExtent,
    required this.topInset,
    this.contentExtent = 116,
  });
  final double viewportExtent, topInset, contentExtent;
  double get refreshExtent => topInset + contentExtent;
  double get secondaryExtent => refreshExtent + 64;
  double get revealStart => refreshExtent + 16;

  // 进入第二段之前保持固定跟手比例，避免指数阻尼把开启距离越推越远。
  // 过阈值后才渐增阻力，连接处的位置和速度均连续。
  static const _tracking = .9;
  double get _remaining => math.max(viewportExtent - secondaryExtent, 120);
  double offsetFor(double distance) {
    final tracked = math.max(0, distance) * _tracking;
    if (tracked <= secondaryExtent) return tracked;
    return secondaryExtent +
        _remaining * (1 - math.exp(-(tracked - secondaryExtent) / _remaining));
  }

  double distanceFor(double offset) {
    if (offset <= secondaryExtent) return math.max(0, offset) / _tracking;
    return (secondaryExtent -
            _remaining *
                math.log(
                  1 - ((offset - secondaryExtent) / _remaining).clamp(0, .999),
                )) /
        _tracking;
  }

  double velocityFactor(double distance) =>
      _tracking *
      math.exp(
        -math.max(0, distance * _tracking - secondaryExtent) / _remaining,
      );

  // 显露跨越深拉和吸附过程，不在开启阈值附近突然亮出整页。
  double revealProgress(double offset) {
    final span = ((viewportExtent - revealStart) * .32).clamp(64.0, 180.0);
    final t = ((offset - revealStart) / span).clamp(0.0, 1.0);
    return t * t * (3 - 2 * t);
  }
}

/// Put this outside the list's usual physics when a containing surface owns
/// leading-edge overscroll. Reversing the finger retracts that surface before
/// the list starts scrolling, on both clamping and bouncing platforms.
class RefreshRevealScrollPhysics extends ScrollPhysics {
  const RefreshRevealScrollPhysics({
    required this.holdLeadingEdge,
    super.parent,
  });

  final bool Function() holdLeadingEdge;

  @override
  RefreshRevealScrollPhysics applyTo(ScrollPhysics? ancestor) =>
      RefreshRevealScrollPhysics(
        holdLeadingEdge: holdLeadingEdge,
        parent: buildParent(ancestor),
      );

  @override
  double applyBoundaryConditions(ScrollMetrics position, double value) {
    if (position.pixels == position.minScrollExtent &&
        (value < position.minScrollExtent || holdLeadingEdge())) {
      return value - position.pixels;
    }
    return super.applyBoundaryConditions(position, value);
  }

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    if (position.pixels == position.minScrollExtent && holdLeadingEdge()) {
      return null;
    }
    return super.createBallisticSimulation(position, velocity);
  }
}

/// Material 3 Expressive 风格下拉刷新。
///
/// 架构:状态机整体移植自 Flutter SDK 的 refresh_indicator.dart
/// (与 pub 上 expressive_refresh 的做法相同,MIT),只替换展示层 ——
/// 拖拽/armed/snap/refresh/done 的全部状态转移、位移(SizeTransition
/// 裁剪式滑出)、退场(缩放消失)都在同一个 State 里闭环。此前
/// 「RefreshIndicator.noSpinner + onStatusChange 外挂表现层」两版
/// 均翻车:SDK 的 onStatusChange 不通知 snap→refresh 与收尾→null
/// 两个转移,外挂层必然漏状态(卡半截/闪现),该路线已废弃。
///
/// 宿主可通过 [UiDecor.refreshIndicator] 为整个刷新过程提供同一图案。
/// 默认展示层对照 Compose PullToRefreshDefaults.LoadingIndicator:
/// primaryContainer 圆形容器内的同一个形状贯穿全程 —— 下拉时确定态
/// LoadingSpinner 由圆形 morph 到 SoftBurst,越过阈值继续拉则整体旋转;
/// 松手后渐变为不定态循环 morph;结束或取消时容器滑回顶缘,形状随之
/// 退回圆形。容器随下拉从顶缘裁剪滑出,轻拉只露一条边。
///
/// M3E 开关关闭时回退原生 [RefreshIndicator];需要定制参数而走本组件时,
/// 展示层回退经典圆片 + 进度环,完成后缩放收没。
class M3eRefreshIndicator extends StatefulWidget {
  final Widget child;
  final RefreshCallback onRefresh;
  final RefreshCallback? onSecondaryAction;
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
  final RefreshIndicatorTriggerMode triggerMode;

  /// 嵌套滚动的实际刷新边缘，外层标题与内层列表都到顶时才接受下拉。
  final ScrollNotificationPredicate? edgePredicate;

  const M3eRefreshIndicator({
    super.key,
    required this.child,
    required this.onRefresh,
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
    this.triggerMode = RefreshIndicatorTriggerMode.onEdge,
    this.edgePredicate,
  }) : assert(triggerDistance == null || triggerDistance > 0);

  @override
  State<M3eRefreshIndicator> createState() => M3eRefreshIndicatorState();
}

/// 对外状态:`GlobalKey<M3eRefreshIndicatorState>` + [show] 编程式触发,
/// 开关开/关两个分支都可用。
class M3eRefreshIndicatorState extends State<M3eRefreshIndicator> {
  final GlobalKey<RefreshIndicatorState> _fallbackKey =
      GlobalKey<RefreshIndicatorState>();
  final GlobalKey<_M3eRefreshCoreState> _coreKey =
      GlobalKey<_M3eRefreshCoreState>();

  bool get isRevealing => _coreKey.currentState?._ownsLeadingEdge ?? false;

  /// 编程式触发刷新(桌面端快捷键等)。
  Future<void> show({bool atTop = true}) {
    final core = _coreKey.currentState;
    if (core != null) return core.show(atTop: atTop);
    final fallback = _fallbackKey.currentState;
    if (fallback != null) return fallback.show(atTop: atTop);
    return widget.onRefresh();
  }

  @override
  Widget build(BuildContext context) {
    if (!M3eFlags.of(context).enabled &&
        widget.onSecondaryAction == null &&
        widget.onPullExtentChanged == null &&
        widget.indicatorBuilder == null &&
        widget.triggerDistance == null &&
        widget.edgePredicate == null) {
      return RefreshIndicator(
        key: _fallbackKey,
        onRefresh: widget.onRefresh,
        edgeOffset: widget.edgeOffset,
        displacement: widget.displacement,
        notificationPredicate: widget.notificationPredicate,
        triggerMode: widget.triggerMode,
        child: widget.child,
      );
    }
    return _M3eRefreshCore(
      key: _coreKey,
      onRefresh: widget.onRefresh,
      edgeOffset: widget.edgeOffset,
      displacement: widget.displacement,
      triggerDistance: widget.triggerDistance,
      onPullExtentChanged: widget.onPullExtentChanged,
      indicatorBuilder: widget.indicatorBuilder,
      notificationPredicate: widget.notificationPredicate,
      triggerMode: widget.triggerMode,
      edgePredicate: widget.edgePredicate,
      onSecondaryAction: widget.onSecondaryAction,
      externalReveal: widget.externalReveal,
      revealOffset: widget.revealOffset,
      secondaryActionBuilder: widget.secondaryActionBuilder,
      child: widget.child,
    );
  }
}

// ---- 以下为 SDK refresh_indicator.dart 的状态机移植(展示层已替换)----

/// 拖满(positionController=1)所需下拉距离占视口比例,同 SDK。
const double _kDragContainerExtentPercentage = 0.25;

/// 位移因子上限:滑出行程 = (displacement+圆片) × position × 1.5,同 SDK。
const double _kDragSizeFactorLimit = 1.5;

const Duration _kIndicatorSnapDuration = Duration(milliseconds: 150);
const Duration _kIndicatorScaleDuration = Duration(milliseconds: 200);

/// M3E 吸附与收起对照 Compose PullToRefreshState 的 animateTo:
/// Animatable 默认弹簧(临界阻尼、StiffnessMedium 1500,阈值 0.01),
/// 约 171ms 收敛,时长取收敛点,结束即触发刷新。
const Duration _kM3ePositionDuration = Duration(milliseconds: 175);
final Curve _kM3ePositionCurve = const M3eSpring(
  dampingRatio: 1,
  stiffness: 1500,
).curveFor(_kM3ePositionDuration, visibilityThreshold: 0.01);

/// 经典圆片直径。
const double _kBadgeSize = 44;

/// M3E 容器与形状尺寸,对照 LoadingIndicatorTokens:容器 48、形状 38。
const double _kContainedSize = 48;
const double _kContainedIndicatorSize = 38;

/// 圆片四周的阴影留白。elevation 阴影画在布局边界之外,而入场用的
/// SizeTransition 内部是 ClipRect,按布局尺寸硬裁——悬停态 sizeFactor
/// 恰好为 1.0,裁剪框底边压在圆片底边上,不留白阴影会被切出一条直线。
/// 同原生 RefreshProgressIndicator.indicatorMargin(4dp)的用途,
/// 这里 elevation 3 阴影更重,留 6dp。
const double _kBadgeShadowMargin = 6;

class _M3eRefreshCore extends StatefulWidget {
  final bool externalReveal;
  final double Function()? revealOffset;
  final Widget child;
  final RefreshCallback onRefresh;
  final double edgeOffset;
  final double displacement;
  final double? triggerDistance;

  final ValueChanged<double>? onPullExtentChanged;
  final Widget Function(BuildContext, Widget)? indicatorBuilder;
  final ScrollNotificationPredicate notificationPredicate;
  final RefreshIndicatorTriggerMode triggerMode;
  final ScrollNotificationPredicate? edgePredicate;
  final RefreshCallback? onSecondaryAction;
  final Widget Function(BuildContext, double, bool, bool)?
  secondaryActionBuilder;

  const _M3eRefreshCore({
    super.key,
    required this.child,
    required this.onRefresh,
    required this.edgeOffset,
    required this.displacement,
    this.triggerDistance,
    this.onPullExtentChanged,
    this.indicatorBuilder,
    required this.notificationPredicate,
    required this.triggerMode,
    this.edgePredicate,
    this.onSecondaryAction,
    this.externalReveal = false,
    this.revealOffset,
    this.secondaryActionBuilder,
  });

  @override
  State<_M3eRefreshCore> createState() => _M3eRefreshCoreState();
}

class _M3eRefreshCoreState extends State<_M3eRefreshCore>
    with TickerProviderStateMixin
    implements RefreshRevealHandle {
  late final AnimationController _positionController;
  late final AnimationController _scaleController;
  late final Animation<double> _positionFactor;
  late final Animation<double> _scaleFactor;
  late final Animation<double> _opacity;

  RefreshIndicatorStatus? _status;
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
  bool get _ownsLeadingEdge =>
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
      _status == RefreshIndicatorStatus.refresh ||
          _status == RefreshIndicatorStatus.snap,
      dragging: _dragging && !_secondaryOpening,
      refreshArmed: _status == RefreshIndicatorStatus.armed,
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
      _status != RefreshIndicatorStatus.snap &&
      _status != RefreshIndicatorStatus.refresh;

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
    _scaleController.stop();
    _secondaryOpening = false;
    _secondaryArmed = false;
    _resumedDrag = true;
    _resumedVelocity = 0;
    _primaryPointer = null;
    _velocityTracker = null;
    _lastDragY = null;
    _nativeOverscroll = 0;
    _isIndicatorAtTop = true;
    _status = RefreshIndicatorStatus.drag;
    _scaleController.value = 0;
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
    _dismiss(RefreshIndicatorStatus.canceled);
  }

  bool get _dragging =>
      _status == RefreshIndicatorStatus.drag ||
      _status == RefreshIndicatorStatus.armed;

  bool _handleTwoStageScroll(ScrollNotification notification) {
    if (!widget.notificationPredicate(notification)) return false;
    if (_resumedDrag || _secondaryOpening) return false;
    // The outer sheet moves the entire page. Cancel the list's own bounce so
    // the toolbar and content travel together, including ballistic recovery.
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
                (_status == RefreshIndicatorStatus.canceled ||
                    _status == RefreshIndicatorStatus.done))) &&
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
      setState(() => _status = RefreshIndicatorStatus.drag);
      _updateTwoStageOffset(_dragOffset!);
      return false;
    }
    if (!_dragging) return false;
    if (notification.metrics.axisDirection != AxisDirection.down ||
        notification.metrics.extentBefore > 0) {
      _dismiss(RefreshIndicatorStatus.canceled);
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
      // A clamping scroll can emit both update and overscroll for one pointer
      // move. Global pointer position counts that move once, and keeps physical
      // pull thresholds identical under clamping and bouncing physics.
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
        _status = RefreshIndicatorStatus.armed;
      }
      if (visibleOffset < refreshThreshold - 16) {
        _status = RefreshIndicatorStatus.drag;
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
      // The parent continues from the current drag position. Keep this frame
      // held until it returns, instead of retracting before opening a route.
      // 外层已经持有当前位移，当次松手直接交接，不再延后一轮事件循环。
      unawaited(() async {
        try {
          if (!widget.externalReveal) {
            await _dismiss(RefreshIndicatorStatus.canceled);
          }
          if (mounted) await widget.onSecondaryAction?.call();
        } finally {
          if (mounted && session == _secondarySession) {
            if (widget.externalReveal) {
              // The parent has already returned its surface to zero. Clear the
              // entire gesture before changing the animation value: its listener
              // must never publish the old deep-pull distance as a new drag.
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
    } else if (_status == RefreshIndicatorStatus.armed) {
      _show();
    } else {
      _dismiss(RefreshIndicatorStatus.canceled);
    }
  }

  @override
  void initState() {
    super.initState();
    _positionController = AnimationController(
      vsync: this,
      // 预留二楼行程，开关变化时无需重建控制器或列表子树。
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
    _scaleController = AnimationController(vsync: this);
    _scaleFactor = _scaleController.drive(Tween<double>(begin: 1.0, end: 0.0));
    _positionController.addListener(_notifyPullExtent);
    _scaleController.addListener(_notifyPullExtent);
  }

  void _notifyPullExtent() {
    widget.onPullExtentChanged?.call(
      _positionFactor.value * widget.displacement * _scaleFactor.value,
    );
  }

  @override
  void didUpdateWidget(_M3eRefreshCore oldWidget) {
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
    _scaleController.stop();
    _status = null;
    _dragOffset = null;
    _isIndicatorAtTop = null;
    _secondaryArmed = _secondaryOpening = false;
    _nativeOverscroll = 0;
    _lastDragY = null;
    _primaryPointer = null;
    _velocityTracker = null;
    _positionController.value = 0;
    _scaleController.value = 0;
    if (_refreshCompleter?.isCompleted == false) _refreshCompleter!.complete();
    _refreshCompleter = null;
    _resettingMode = false;
  }

  @override
  void dispose() {
    if (_refreshCompleter?.isCompleted == false) _refreshCompleter!.complete();
    _positionController.dispose();
    _scaleController.dispose();
    super.dispose();
  }

  bool _shouldStart(ScrollNotification notification) {
    // 连续拖动到边缘时也可接上刷新，程序滚动与惯性回弹不触发。
    final userDrag = switch (notification) {
      ScrollStartNotification(:final dragDetails) => dragDetails != null,
      ScrollUpdateNotification(:final dragDetails) ||
      OverscrollNotification(:final dragDetails) =>
        dragDetails != null &&
            widget.triggerMode == RefreshIndicatorTriggerMode.anywhere,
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
      setState(() => _status = RefreshIndicatorStatus.drag);
      // 嵌套滚动可能在抵达顶部的同一帧直接报告剩余越界量。
      if (notification is! OverscrollNotification) return false;
    }
    final bool? indicatorAtTopNow =
        switch (notification.metrics.axisDirection) {
          AxisDirection.down || AxisDirection.up => true,
          AxisDirection.left || AxisDirection.right => null,
        };
    if (indicatorAtTopNow != _isIndicatorAtTop) {
      if (_status == RefreshIndicatorStatus.drag ||
          _status == RefreshIndicatorStatus.armed) {
        _dismiss(RefreshIndicatorStatus.canceled);
      }
    } else if (notification is ScrollUpdateNotification) {
      if (_status == RefreshIndicatorStatus.drag ||
          _status == RefreshIndicatorStatus.armed) {
        if (notification.metrics.axisDirection == AxisDirection.down) {
          _dragOffset = _dragOffset! - notification.scrollDelta!;
        } else if (notification.metrics.axisDirection == AxisDirection.up) {
          _dragOffset = _dragOffset! + notification.scrollDelta!;
        }
        _checkDragOffset(notification.metrics.viewportDimension);
      }
      if (_status == RefreshIndicatorStatus.armed &&
          notification.dragDetails == null) {
        // 手指已离开但滚动还在 ballistic:直接进入刷新。
        _show();
      }
    } else if (notification is OverscrollNotification) {
      if (_status == RefreshIndicatorStatus.drag ||
          _status == RefreshIndicatorStatus.armed) {
        if (notification.metrics.axisDirection == AxisDirection.down) {
          _dragOffset = _dragOffset! - notification.overscroll;
        } else if (notification.metrics.axisDirection == AxisDirection.up) {
          _dragOffset = _dragOffset! + notification.overscroll;
        }
        _checkDragOffset(notification.metrics.viewportDimension);
      }
    } else if (notification is ScrollEndNotification) {
      switch (_status) {
        case RefreshIndicatorStatus.armed:
          if (_positionController.value < 1.0 / _kDragSizeFactorLimit) {
            _dismiss(RefreshIndicatorStatus.canceled);
          } else {
            _show();
          }
        case RefreshIndicatorStatus.drag:
          _dismiss(RefreshIndicatorStatus.canceled);
        case RefreshIndicatorStatus.canceled:
        case RefreshIndicatorStatus.done:
        case RefreshIndicatorStatus.refresh:
        case RefreshIndicatorStatus.snap:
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
    // A held reverse drag reports positive overscroll even at the leading
    // edge. Suppress both platform stretch directions while the sheet owns it.
    if ((widget.externalReveal &&
            widget.onSecondaryAction != null &&
            (notification.leading || _ownsLeadingEdge)) ||
        (notification.leading && _status == RefreshIndicatorStatus.drag)) {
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
    _scaleController.value = 0.0;
    _positionController.value = 0.0;
    return true;
  }

  void _checkDragOffset(double containerExtent) {
    assert(
      _status == RefreshIndicatorStatus.drag ||
          _status == RefreshIndicatorStatus.armed,
    );
    // 拉伸封面会压缩内层列表视口，使用刷新宿主高度避免位移反向放大。
    final viewportExtent = widget.onPullExtentChanged == null
        ? containerExtent
        : context.size?.height ?? containerExtent;
    final dragExtent = widget.triggerDistance == null
        ? viewportExtent * _kDragContainerExtentPercentage
        : widget.triggerDistance! * _kDragSizeFactorLimit;
    double newValue = _dragOffset! / dragExtent;
    if (_status == RefreshIndicatorStatus.armed) {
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
    if (_status == RefreshIndicatorStatus.drag &&
        _positionController.value >= 1.0 / _kDragSizeFactorLimit) {
      _status = RefreshIndicatorStatus.armed;
      // 过阈值的"武装"时刻给一次轻触感:松手即刷新的信号。
      HapticFeedback.lightImpact();
    }
  }

  Future<void> _dismiss(RefreshIndicatorStatus newMode) async {
    final transition = ++_transition;
    await Future<void>.value();
    if (!mounted || transition != _transition) return;
    assert(
      newMode == RefreshIndicatorStatus.canceled ||
          newMode == RefreshIndicatorStatus.done,
    );
    setState(() => _status = newMode);
    _notifyReveal();
    try {
      final expressive = M3eFlags.of(context).enabled;
      // M3E 完成与取消同样滑回顶缘,经典样式完成时缩放收没。
      final scaleOut =
          newMode == RefreshIndicatorStatus.done &&
          !widget.externalReveal &&
          !expressive;
      await (scaleOut
              ? _scaleController.animateTo(
                  1,
                  duration: _kIndicatorScaleDuration,
                )
              : expressive
              ? _positionController.animateTo(
                  0,
                  duration: _kM3ePositionDuration,
                  curve: _kM3ePositionCurve,
                )
              : _positionController.animateTo(
                  0,
                  duration: _kIndicatorScaleDuration,
                ))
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
    if (_status == RefreshIndicatorStatus.refresh ||
        _status == RefreshIndicatorStatus.snap) {
      return;
    }
    final transition = ++_transition;
    _secondaryArmed = false;
    assert(_status != RefreshIndicatorStatus.refresh);
    assert(_status != RefreshIndicatorStatus.snap);
    final completer = Completer<void>();
    _refreshCompleter = completer;
    _pendingRefreshFuture = completer.future;
    _status = RefreshIndicatorStatus.snap;
    _notifyReveal();
    final expressive = M3eFlags.of(context).enabled;
    _positionController
        .animateTo(
          1.0 / _kDragSizeFactorLimit,
          duration: expressive
              ? _kM3ePositionDuration
              : _kIndicatorSnapDuration,
          curve: expressive ? _kM3ePositionCurve : Curves.linear,
        )
        .then<void>((void value) {
          if (mounted &&
              transition == _transition &&
              _status == RefreshIndicatorStatus.snap) {
            setState(() => _status = RefreshIndicatorStatus.refresh);
            final refreshResult = widget.onRefresh();
            refreshResult.whenComplete(() {
              if (!completer.isCompleted) completer.complete();
              if (mounted &&
                  transition == _transition &&
                  _status == RefreshIndicatorStatus.refresh) {
                _dismiss(RefreshIndicatorStatus.done);
              }
            });
          }
        });
  }

  Future<void> show({bool atTop = true}) {
    // A committed secondary action owns this gesture until its route returns.
    // Do not interrupt its dismissal animation with a shortcut refresh.
    if (_secondaryOpening) return Future<void>.value();
    if (_status != RefreshIndicatorStatus.refresh &&
        _status != RefreshIndicatorStatus.snap) {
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
          _dismiss(RefreshIndicatorStatus.canceled);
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
                      _status == RefreshIndicatorStatus.refresh ||
                          _status == RefreshIndicatorStatus.snap,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ClipRect(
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
                // 扣掉圆片自带的阴影留白,保持"圆片顶边距 edgeOffset 为
                // displacement"的语义不变。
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

  /// M3E 容器无阴影,不需要扣除阴影留白。
  double get _indicatorInset =>
      (widget.displacement -
              (M3eFlags.of(context).enabled ? 0 : _kBadgeShadowMargin))
          .clamp(0.0, double.infinity);

  Widget _buildIndicator() {
    if (M3eFlags.of(context).enabled) {
      final Widget indicator = AnimatedBuilder(
        animation: _positionController,
        builder: (context, _) => _ContainedRefreshIndicator(
          progress: _positionFactor.value,
          // 松手即进入加载形态,完成后在收起过程中退回确定态。
          refreshing:
              _status == RefreshIndicatorStatus.snap ||
              _status == RefreshIndicatorStatus.refresh,
        ),
      );
      // 默认位置靠顶缘裁剪揭示;自定义容器不保证裁剪方式,保留淡入,
      // 避免浅拉时露出容器中段。
      return widget.indicatorBuilder == null
          ? indicator
          : FadeTransition(opacity: _opacity, child: indicator);
    }
    return ScaleTransition(
      scale: _scaleFactor,
      child: FadeTransition(
        opacity: _opacity,
        child: AnimatedBuilder(
          animation: _positionController,
          builder: (context, _) {
            final dragging =
                _dragging || _status == RefreshIndicatorStatus.canceled;
            return _SpinnerBadge(
              size: _kBadgeSize,
              child: M3eRefreshProgress(
                progress: _positionFactor.value,
                armed: _status == RefreshIndicatorStatus.armed,
                refreshing: !dragging,
              ),
            );
          },
        ),
      ),
    );
  }
}

/// 刷新阶段的统一图案，供普通圆片和自定义下拉容器共同使用。
///
/// M3E 开启时下拉进度由手势驱动，超过阈值的部分转换为整体旋转。
/// 宿主图案直接从手势切换为循环，默认 [LoadingSpinner] 在两种形状间渐变。
/// 关闭时为经典进度环,到达阈值轻微放大。
class M3eRefreshProgress extends StatelessWidget {
  const M3eRefreshProgress({
    super.key,
    required this.progress,
    required this.armed,
    required this.refreshing,
    this.size = 26,
    this.color,
  });

  final double progress;
  final bool armed;
  final bool refreshing;
  final double size;

  /// 形状颜色,默认 primary。
  final Color? color;

  /// 确定态与不定态之间的渐变,对照 Compose Crossfade 的
  /// MotionSchemeKeyTokens.DefaultEffects(阈值 0.01,约 166ms 收敛)。
  static const _crossfadeDuration = Duration(milliseconds: 170);
  static final Curve _crossfadeCurve = M3eMotion.defaultEffects.curveFor(
    _crossfadeDuration,
    visibilityThreshold: 0.01,
  );

  @override
  Widget build(BuildContext context) {
    if (!M3eFlags.of(context).enabled) return _buildClassic(context);
    final decor = UiDecor.maybeOf(context);
    final indicator = decor?.refreshIndicator;
    final Widget child;
    if (refreshing && indicator == null) {
      child = LoadingSpinner(size: size, color: color);
    } else {
      // 拉过阈值后默认逆时针旋转，带方向的图案在吸附期间也保持直立。
      final overPull = decor?.rotateRefreshOnOverpull == false
          ? 0.0
          : math.max(0.0, progress - 1);
      final value = progress.clamp(0.0, 1.0);
      child = Transform.rotate(
        angle: -overPull * math.pi,
        child: Semantics(
          label: MaterialLocalizations.of(
            context,
          ).refreshIndicatorSemanticLabel,
          child: indicator != null
              ? indicator(
                  context,
                  size,
                  color: color,
                  pullProgress: refreshing ? null : value,
                )
              : LoadingSpinner(
                  key: const ValueKey('refresh-pull-progress'),
                  progress: value,
                  size: size,
                  color: color,
                ),
        ),
      );
    }
    // 宿主图案跨阶段保留 State，避免淡入淡出时出现两根重叠的弧线。
    if (indicator != null) return SizedBox.square(dimension: size, child: child);
    return SizedBox.square(
      dimension: size,
      child: AnimatedSwitcher(
        duration: _crossfadeDuration,
        switchInCurve: _crossfadeCurve,
        switchOutCurve: _crossfadeCurve.flipped,
        child: KeyedSubtree(key: ValueKey(refreshing), child: child),
      ),
    );
  }

  Widget _buildClassic(BuildContext context) {
    if (refreshing) {
      return LoadingSpinner(size: size, color: color);
    }
    const transition = Duration(milliseconds: 160);
    return AnimatedScale(
      scale: armed ? 1.12 : 1,
      duration: transition,
      curve: M3eMotion.fastSpatial.curveFor(transition),
      child: Semantics(
        label: MaterialLocalizations.of(context).refreshIndicatorSemanticLabel,
        child: M3eCircularProgress(
          key: const ValueKey('refresh-pull-progress'),
          value: progress.clamp(0.0, 1.0),
          size: size,
          strokeWidth: size * 2.5 / 26,
          color: color,
        ),
      ),
    );
  }
}

/// M3E 刷新容器,对照 ContainedLoadingIndicator:primaryContainer 圆形、
/// 无阴影,形状使用 onPrimaryContainer。
class _ContainedRefreshIndicator extends StatelessWidget {
  const _ContainedRefreshIndicator({
    required this.progress,
    required this.refreshing,
  });

  final double progress;
  final bool refreshing;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return SizedBox.square(
      dimension: _kContainedSize,
      child: DecoratedBox(
        decoration: ShapeDecoration(
          shape: context.shapes.circle(),
          color: scheme.primaryContainer,
        ),
        child: Center(
          child: M3eRefreshProgress(
            progress: progress,
            armed: progress >= 1,
            refreshing: refreshing,
            size: _kContainedIndicatorSize,
            color: scheme.onPrimaryContainer,
          ),
        ),
      ),
    );
  }
}

/// 加载器托底容器:surfaceContainerHigh 圆片 + 阴影,任意内容上可读。
/// 四周留 [_kBadgeShadowMargin] 吸收阴影,布局尺寸为
/// size + 2 × [_kBadgeShadowMargin]。
class _SpinnerBadge extends StatelessWidget {
  final double size;
  final Widget child;

  const _SpinnerBadge({required this.size, required this.child});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(_kBadgeShadowMargin),
      child: Material(
        elevation: 3,
        shape: context.shapes.circle(),
        color: scheme.surfaceContainerHigh,
        shadowColor: scheme.shadow.withValues(alpha: 0.6),
        child: SizedBox(
          width: size,
          height: size,
          child: Center(child: child),
        ),
      ),
    );
  }
}
