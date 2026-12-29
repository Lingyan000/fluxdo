import 'package:flutter/gestures.dart';

/// 第二根手指不能接管正在进行的拖动。
class SinglePointerDrag extends HorizontalDragGestureRecognizer {
  int? _pointer;
  bool Function(Offset position)? canStart;
  @override
  bool isPointerAllowed(PointerEvent event) =>
      _pointer == null &&
      super.isPointerAllowed(event) &&
      (canStart?.call(event.localPosition) ?? true);
  @override
  void addAllowedPointer(PointerDownEvent event) {
    _pointer = event.pointer;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerCancelEvent && event.pointer == _pointer) {
      // Flutter 的已获胜 drag 会把 PointerCancel 也交给 onEnd。
      // 先撤销展示和提交状态，避免系统取消被误当作用户松手。
      onCancel?.call();
    }
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    super.didStopTrackingLastPointer(pointer);
    _pointer = null;
  }
}
