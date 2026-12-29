import 'dart:math' as math;

import 'package:flutter/widgets.dart';

/// 向外层通知下拉的位移和状态，让工具栏与内容同步移动。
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

  /// 外层施加阻力前的指针速度。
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

/// 阻力、触发阈值和显露位置共用一套坐标。二楼按头部已显露的高度触发。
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

/// 外层接管列表起点的越界滚动时，将这层规则放在列表原有的滚动物理外。
/// 手指反向时先收回已显露的内容，再让列表滚动，兼容截停和回弹两种行为。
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
