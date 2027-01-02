import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';

import 'directional_horizontal_drag.dart';

/// 选项的横拖。按下到松手期间固定命中格，滑块与手指保留起始偏移。
/// 预览不改变语义选中项，未提交的拖动也不走各项的重复点击动作。
class ChoiceDrag extends StatefulWidget {
  const ChoiceDrag({
    super.key,
    required this.values,
    required this.selectedIndex,
    required this.onSelected,
    this.edges,
    this.enabled,
    required this.builder,
    required this.child,
  });

  final List<Object> values;
  final int selectedIndex;
  final ValueChanged<int>? onSelected;

  /// 非等宽选项从起始边算起的分界点，包括首尾两端。
  final List<double>? edges;
  final bool Function(int index)? enabled;

  /// 按下时预览目标格，手势取消后仍以宿主的选中值为准。
  final Widget Function(
    BuildContext context,
    double? position,
    int? pressedIndex,
    bool dragging,
    Widget child,
  )
  builder;
  final Widget child;

  @override
  State<ChoiceDrag> createState() => _ChoiceDragState();
}

class _ChoiceDragState extends State<ChoiceDrag> {
  double _width = 0;
  bool _rtl = false;
  double? _anchor;
  double? _position;
  int? _pressedIndex;
  bool _dragging = false;

  @override
  void didUpdateWidget(ChoiceDrag oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selectedIndex != oldWidget.selectedIndex ||
        !listEquals(oldWidget.edges, widget.edges) ||
        !listEquals(oldWidget.values, widget.values) ||
        widget.onSelected == null) {
      _reset();
    }
  }

  double _slot(double x) {
    final dx = _rtl ? _width - x : x;
    final edges = widget.edges;
    if (edges == null) return dx * widget.values.length / _width;
    final index = edges.indexWhere((edge) => edge > dx, 1);
    if (index == -1) return widget.values.length.toDouble();
    final start = edges[index - 1];
    return index - 1 + (dx - start) / (edges[index] - start);
  }

  int _hit(double slot) => slot.floor().clamp(0, widget.values.length - 1);

  void _down(DragDownDetails details) {
    _width = context.size!.width;
    _rtl = Directionality.of(context) == TextDirection.rtl;
    if (_width <= 0) return;
    final start = _slot(details.localPosition.dx);
    final index = _hit(start);
    if (!(widget.enabled?.call(index) ?? true)) return;
    _anchor = start - index;
    setState(() {
      _pressedIndex = index;
      _position = index.toDouble();
    });
  }

  void _move(double x) {
    final anchor = _anchor;
    if (anchor == null) return;
    final slot = _slot(x);
    final position = (slot - anchor).clamp(0.0, widget.values.length - 1.0);
    final index = _hit(slot);
    final pressed = widget.enabled?.call(index) == false ? null : index;
    if (!_dragging || _position != position || _pressedIndex != pressed) {
      setState(() {
        _dragging = true;
        _pressedIndex = pressed;
        _position = position;
      });
    }
  }

  void _reset() {
    _anchor = null;
    _position = null;
    _pressedIndex = null;
    _dragging = false;
  }

  void _cancel() {
    if (_position != null) {
      setState(_reset);
    } else {
      _reset();
    }
  }

  void _end(double x) {
    if (_anchor == null) return;
    final index = _hit(_slot(x));
    _cancel();
    if (index != widget.selectedIndex &&
        (widget.enabled?.call(index) ?? true)) {
      widget.onSelected?.call(index);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = MediaQuery.gestureSettingsOf(context);
    return RawGestureDetector(
      excludeFromSemantics: true,
      behavior: HitTestBehavior.opaque,
      gestures: {
        if (widget.onSelected != null && widget.values.length > 1)
          _ChoiceGesture: GestureRecognizerFactoryWithHandlers<_ChoiceGesture>(
            _ChoiceGesture.new,
            (r) => r
              ..gestureSettings = settings
              ..dragStartBehavior = DragStartBehavior.down
              ..onDown = _down
              ..onStart = ((_) => _move(r.x))
              ..onUpdate = ((_) => _move(r.x))
              ..onEnd = ((_) => _end(r.x))
              ..onCancel = _cancel,
          ),
      },
      child: widget.builder(
        context,
        _position,
        _pressedIndex,
        _dragging,
        widget.child,
      ),
    );
  }
}

/// 用主指针的实际坐标，避免丢失越过阈值前的位移。已获胜的拖动即使
/// 收到系统取消也会触发 onEnd，所以先撤销本次选择。
class _ChoiceGesture extends DirectionalHorizontalDragGestureRecognizer {
  int? _pointer;
  double x = 0;

  @override
  bool isPointerPanZoomAllowed(PointerPanZoomStartEvent event) => false;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      _pointer == null && super.isPointerAllowed(event);

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _pointer = event.pointer;
    x = event.localPosition.dx;
    super.addAllowedPointer(event);
  }

  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerCancelEvent) onCancel?.call();
    x = event.localPosition.dx;
    super.handleEvent(event);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    super.didStopTrackingLastPointer(pointer);
    _pointer = null;
  }
}
