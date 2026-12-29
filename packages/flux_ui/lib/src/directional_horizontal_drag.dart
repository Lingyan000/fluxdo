import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart'
    show AxisDirection, HorizontalDragScrollPhysics;

/// 连续横滚和分页共用起手判定。表格等连续视口保留平台的惯性、回弹和甩速。
const directionalHorizontalScrollPhysics =
    HorizontalDragScrollPhysics<DirectionalHorizontalDragGestureRecognizer>(
      DirectionalHorizontalDragGestureRecognizer.new,
    );

/// 起手方向未定时继续采样，确定后保持到本次拖动结束。
enum HorizontalDragIntent { pending, accepted, rejected }

/// 横向位移超过纵向 2.5 倍且达到触摸水平门槛才接管；起手已明确竖滑时退出本轮竞争。
///
/// 判断发生在竞技场获胜之前，获胜后仍允许反向拖动和取消。
/// [startDirection] 只限制起手方向，适用于全屏返回、侧滑操作等；分页保持双向。
class DirectionalHorizontalDragGestureRecognizer
    extends HorizontalDragGestureRecognizer {
  DirectionalHorizontalDragGestureRecognizer({
    super.debugOwner,
    super.supportedDevices,
  }) {
    // 没有其他识别器时，竞技场会默认判胜，也必须等方向条件成立。
    onlyAcceptDragOnThreshold = true;
  }

  static const double directionRatio = 2.5;

  /// 触摸类指针横向接管最小距离（逻辑像素）。
  /// Android 设备 touchSlop 仅 8dp，单独沿用容易在落指微抖或拇指弧线起手时误触，
  /// 抬升至 20dp 后与 8dp 纵向退出线正好形成 2.5:1 的不对称保护窗口。
  static const double minTouchHorizontalSlop = 20.0;

  /// 触摸类指针横向接管上限（常规设备下避免高 slop 机型起步过粘）。
  static const double maxTouchHorizontalSlop = 24.0;

  AxisDirection? startDirection;

  final Map<int, Offset> _origins = {};
  HorizontalDragIntent _intent = HorizontalDragIntent.pending;
  bool _directionConfirmed = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _origins[event.pointer] = event.position;
    super.addAllowedPointer(event);
  }

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    _origins[event.pointer] = Offset.zero;
    super.addAllowedPointerPanZoom(event);
  }

  /// 使用落指以来的累计位移，供需要同时处理平移和缩放的组件复用。
  static HorizontalDragIntent classify(
    Offset offset,
    PointerDeviceKind kind,
    DeviceGestureSettings? gestureSettings, {
    AxisDirection? startDirection,
  }) {
    final matchesDirection = switch (startDirection) {
      AxisDirection.right => offset.dx > 0,
      AxisDirection.left => offset.dx < 0,
      null => true,
      _ => false,
    };
    final slop = computeHitSlop(kind, gestureSettings);
    final horizontalSlop = kind == PointerDeviceKind.mouse
        ? slop
        : math.max(
            slop,
            (slop * 2).clamp(minTouchHorizontalSlop, maxTouchHorizontalSlop),
          );
    final dx = offset.dx.abs();
    final dy = offset.dy.abs();
    if (matchesDirection && dx > horizontalSlop && dx > dy * directionRatio) {
      return HorizontalDragIntent.accepted;
    }
    if (dy > slop || (!matchesDirection && dx > slop)) {
      return HorizontalDragIntent.rejected;
    }
    return HorizontalDragIntent.pending;
  }

  @override
  void handleEvent(PointerEvent event) {
    final origin = _origins[event.pointer];
    if (origin == null) return;
    if (!_directionConfirmed &&
        (event is PointerMoveEvent || event is PointerPanZoomUpdateEvent)) {
      _intent = classify(
        event is PointerPanZoomUpdateEvent
            ? event.pan
            : event.position - origin,
        event.kind,
        gestureSettings,
        startDirection: startDirection,
      );
      if (_intent == HorizontalDragIntent.rejected) {
        resolvePointer(event.pointer, GestureDisposition.rejected);
        // 独占竞技场时可能已经默认判胜，仍需主动停止跟踪并通知取消。
        if (_origins.containsKey(event.pointer)) rejectGesture(event.pointer);
        return;
      }
    }
    super.handleEvent(event);
    if (event is PointerUpEvent ||
        event is PointerCancelEvent ||
        event is PointerPanZoomEndEvent) {
      _origins.remove(event.pointer);
    }
  }

  @override
  bool hasSufficientGlobalDistanceToAccept(
    PointerDeviceKind pointerDeviceKind,
    double? deviceTouchSlop,
  ) {
    final accepted =
        _intent == HorizontalDragIntent.accepted &&
        super.hasSufficientGlobalDistanceToAccept(
          pointerDeviceKind,
          deviceTouchSlop,
        );
    if (accepted) _directionConfirmed = true;
    return accepted;
  }

  @override
  void rejectGesture(int pointer) {
    _origins.remove(pointer);
    super.rejectGesture(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    super.didStopTrackingLastPointer(pointer);
    _origins.clear();
    _intent = HorizontalDragIntent.pending;
    _directionConfirmed = false;
  }
}
