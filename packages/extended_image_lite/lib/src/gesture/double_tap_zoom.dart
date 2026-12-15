import 'dart:async';

import 'package:flutter/gestures.dart';

/// 双击和双击拖动共用第一次点按。单击超时才交还外层，避免开始缩放时
/// 误触工具栏。横滑、普通长按和双指手势仍参加原来的手势竞争。
class DoubleTapZoomGestureRecognizer extends OneSequenceGestureRecognizer {
  DoubleTapZoomGestureRecognizer()
    : super(allowedButtonsFilter: (buttons) => buttons == kPrimaryButton);

  late void Function() onDoubleTap;
  late void Function(Offset anchor) onZoomStart;
  late void Function(double distance) onZoomUpdate;
  late void Function() onZoomEnd;

  PointerDownEvent? _down;
  PointerDownEvent? _first;
  Timer? _pressTimer;
  bool _canRepeat = false;
  Timer? _timeout;
  bool _second = false;
  bool _zooming = false;

  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (_down != null) {
      if (!_zooming) _finish(GestureDisposition.rejected);
      return;
    }
    final first = _first;
    _second =
        first != null &&
        first.kind == event.kind &&
        _canRepeat &&
        (event.position - first.position).distance <= kDoubleTapSlop;
    _releaseFirst(
      _second ? GestureDisposition.accepted : GestureDisposition.rejected,
    );
    _canRepeat = false;
    _down = event;
    super.addAllowedPointer(event);
    if (_second && event.kind == PointerDeviceKind.touch) {
      // 第二次按住稍作停顿再拖，也不能被外层长按选字接管。
      _pressTimer = Timer(kPressTimeout, () {
        resolvePointer(event.pointer, GestureDisposition.accepted);
      });
    } else {
      _pressTimer = Timer(kDoubleTapMinTime, () => _canRepeat = true);
    }
  }

  void _releaseFirst(GestureDisposition disposition) {
    _timeout?.cancel();
    _pressTimer?.cancel();
    final first = _first;
    if (first == null) return;
    _first = null;
    resolvePointer(first.pointer, disposition);
    GestureBinding.instance.gestureArena.release(first.pointer);
  }

  @override
  void handleEvent(PointerEvent event) {
    final down = _down;
    if (down == null || event.pointer != down.pointer) return;
    if (event is PointerMoveEvent) {
      final delta = event.position - down.position;
      if (!_zooming) {
        if (delta.distance <= computeHitSlop(down.kind, gestureSettings)) {
          return;
        }
        if (!_second ||
            down.kind != PointerDeviceKind.touch ||
            delta.dy.abs() <= delta.dx.abs()) {
          _finish(GestureDisposition.rejected);
          return;
        }
        resolvePointer(down.pointer, GestureDisposition.accepted);
        _zooming = true;
        onZoomStart(down.position);
      }
      onZoomUpdate(delta.dy);
    } else if (event is PointerCancelEvent) {
      _finish(GestureDisposition.rejected);
    } else if (event is PointerUpEvent) {
      if (_second) {
        final tap = !_zooming;
        _finish(GestureDisposition.accepted);
        if (tap) onDoubleTap();
      } else {
        GestureBinding.instance.gestureArena.hold(down.pointer);
        _first = down;
        _down = null;
        stopTrackingPointer(down.pointer);
        _timeout = Timer(
          kDoubleTapTimeout,
          () => _releaseFirst(GestureDisposition.rejected),
        );
      }
    }
  }

  void _finish(GestureDisposition disposition) {
    final down = _down;
    if (down == null) return;
    _down = null;
    _pressTimer?.cancel();
    stopTrackingPointer(down.pointer);
    resolvePointer(down.pointer, disposition);
    if (_zooming) {
      _zooming = false;
      onZoomEnd();
    }
  }

  @override
  void rejectGesture(int pointer) {
    if (_down?.pointer == pointer) _finish(GestureDisposition.rejected);
    if (_first?.pointer == pointer) _releaseFirst(GestureDisposition.rejected);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}

  @override
  void dispose() {
    _releaseFirst(GestureDisposition.rejected);
    super.dispose();
  }

  @override
  String get debugDescription => 'double tap zoom';
}
