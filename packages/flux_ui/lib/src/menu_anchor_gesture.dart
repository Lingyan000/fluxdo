import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 按住入口打开后沿同一指针划选；滚动区域先等待点击容差时间。
class MenuAnchorRecognizer extends OneSequenceGestureRecognizer {
  MenuAnchorRecognizer({super.debugOwner});
  Duration delay = Duration.zero;
  bool Function()? openOnDown;
  bool openOnUp = true;

  /// 分段筛选允许按下后沿纵向直接划选。普通菜单仍按约定的延时打开。
  bool openOnVerticalDrag = false;
  ValueChanged<PointerDownEvent>? onOpen;
  ValueChanged<PointerMoveEvent>? onMove;
  ValueChanged<PointerUpEvent>? onUp;
  VoidCallback? onCancel;
  PointerDownEvent? _down;
  Timer? _timer;
  bool _opened = false;
  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      _down == null &&
      event.buttons == kPrimaryButton &&
      super.isPointerAllowed(event);
  @override
  void addAllowedPointer(PointerDownEvent event) {
    _down = event;
    _opened = false;
    startTrackingPointer(event.pointer, event.transform);
    if (!(openOnDown?.call() ?? false)) return;
    if (delay == Duration.zero) {
      _open();
    } else {
      _timer = Timer(delay, _open);
    }
  }

  void _open() {
    _timer?.cancel();
    final down = _down;
    if (down == null || _opened) return;
    _opened = true;
    resolve(GestureDisposition.accepted);
    onOpen?.call(down);
  }

  @override
  void handleEvent(PointerEvent event) {
    final down = _down;
    if (down == null || down.pointer != event.pointer) return;
    if (event is PointerMoveEvent) {
      if (_opened) {
        onMove?.call(event);
      } else {
        final delta = event.position - down.position;
        final slop = computeHitSlop(event.kind, gestureSettings);
        if (delta.distance <= slop) return;
        if (openOnVerticalDrag &&
            _timer?.isActive == true &&
            delta.dy.abs() > delta.dx.abs()) {
          _open();
          onMove?.call(event);
        } else {
          resolve(GestureDisposition.rejected);
        }
      }
    } else if (event is PointerUpEvent) {
      if (!_opened && !openOnUp) {
        // 短按交还给同一入口的点击识别器，菜单只处理已接管的长按。
        resolve(GestureDisposition.rejected);
        _reset();
        return;
      }
      _open();
      onUp?.call(event);
      _reset();
    } else if (event is PointerCancelEvent) {
      if (_opened) onCancel?.call();
      resolve(GestureDisposition.rejected);
      _reset();
    }
  }

  void _reset() {
    _timer?.cancel();
    final pointer = _down?.pointer;
    _down = null;
    if (pointer != null) stopTrackingPointer(pointer);
  }

  @override
  void rejectGesture(int pointer) {
    if (_down?.pointer != pointer) return;
    if (_opened) onCancel?.call();
    _reset();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}
  @override
  String get debugDescription => 'menu anchor press';
}

// Navigator 推送路由默认取消活跃指针。先从它的记录中释放，保留已获胜的划选手势。
void carryMenuPointer(NavigatorState navigator, int? pointer) {
  if (pointer == null) return;
  final listener = navigator.context.findRenderObject();
  if (listener is RenderPointerListener) {
    listener.onPointerCancel?.call(PointerCancelEvent(pointer: pointer));
  }
}

/// 已打开的菜单：普通点按交给原行；划选与长列表滚动参加同一个手势竞争。
class MenuRowRecognizer extends OneSequenceGestureRecognizer {
  MenuRowRecognizer({super.debugOwner});
  bool Function(PointerDownEvent)? onStart;
  ValueChanged<Offset>? onMove, onEnd;
  VoidCallback? onCancel;
  int? _pointer;
  Offset? _release;
  bool _accepted = false;
  @override
  bool isPointerAllowed(PointerDownEvent event) =>
      _pointer == null &&
      event.buttons == kPrimaryButton &&
      super.isPointerAllowed(event);
  @override
  void addAllowedPointer(PointerDownEvent event) {
    if (!(onStart?.call(event) ?? false)) return;
    _pointer = event.pointer;
    _accepted = false;
    _release = null;
    startTrackingPointer(event.pointer, event.transform);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (event is PointerMoveEvent) {
      onMove?.call(event.position);
    } else if (event is PointerUpEvent) {
      _release = event.position;
      if (_accepted) {
        _finish();
      } else {
        resolve(GestureDisposition.accepted);
      }
      stopTrackingPointer(event.pointer);
    } else if (event is PointerCancelEvent) {
      resolve(GestureDisposition.rejected);
      rejectGesture(event.pointer);
    }
  }

  void _finish() {
    final release = _release;
    _pointer = null;
    _release = null;
    if (release != null) onEnd?.call(release);
  }

  @override
  void acceptGesture(int pointer) {
    if (pointer != _pointer) return;
    _accepted = true;
    if (_release != null) _finish();
  }

  @override
  void rejectGesture(int pointer) {
    stopTrackingPointer(pointer);
    if (_pointer != pointer) return;
    _pointer = null;
    _release = null;
    onCancel?.call();
  }

  @override
  void didStopTrackingLastPointer(int pointer) {}
  @override
  String get debugDescription => 'menu row selection';
}
