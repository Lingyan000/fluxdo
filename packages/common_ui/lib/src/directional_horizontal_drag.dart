import 'package:flutter/gestures.dart';
import 'package:flutter/painting.dart' show AxisDirection;

/// 横向位移超过纵向两倍才接管；起手已明确竖滑时退出本轮竞争。
///
/// 判断发生在竞技场获胜之前，获胜后仍允许反向拖动和取消。
/// [startDirection] 只限制起手方向，适用于全屏返回；分页保持双向。
class DirectionalHorizontalDragGestureRecognizer
    extends HorizontalDragGestureRecognizer {
  DirectionalHorizontalDragGestureRecognizer({
    super.debugOwner,
    super.supportedDevices,
  }) {
    // 没有其他识别器时，竞技场会默认判胜，也必须等方向条件成立。
    onlyAcceptDragOnThreshold = true;
  }

  static const double directionRatio = 2;

  AxisDirection? startDirection;

  final Map<int, Offset> _origins = {};
  Offset _pendingOffset = Offset.zero;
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

  bool get _matchesStartDirection => switch (startDirection) {
    AxisDirection.right => _pendingOffset.dx > 0,
    AxisDirection.left => _pendingOffset.dx < 0,
    null => true,
    _ => false,
  };

  bool _hasHorizontalIntent(PointerDeviceKind kind) =>
      _pendingOffset.dx.abs() > computeHitSlop(kind, gestureSettings) &&
      _pendingOffset.dx.abs() > _pendingOffset.dy.abs() * directionRatio &&
      _matchesStartDirection;

  @override
  void handleEvent(PointerEvent event) {
    final origin = _origins[event.pointer];
    if (origin == null) return;
    if (!_directionConfirmed &&
        (event is PointerMoveEvent || event is PointerPanZoomUpdateEvent)) {
      _pendingOffset = event is PointerPanZoomUpdateEvent
          ? event.pan - origin
          : event.position - origin;
      final slop = computeHitSlop(event.kind, gestureSettings);
      if (!_hasHorizontalIntent(event.kind) &&
          (_pendingOffset.dy.abs() > slop ||
              (!_matchesStartDirection && _pendingOffset.dx.abs() > slop))) {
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
        _hasHorizontalIntent(pointerDeviceKind) &&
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
    _pendingOffset = Offset.zero;
    _directionConfirmed = false;
  }
}
