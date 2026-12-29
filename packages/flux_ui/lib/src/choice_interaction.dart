import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 宿主确认用户请求的新值后再反馈。异步保存失败或被新请求取代时保持安静。
class ChoiceConfirmation<T> {
  T? _requested;
  bool _pending = false;
  int _serial = 0;

  Future<void> request(
    T value,
    T current,
    FutureOr<void> Function(T) commit,
  ) async {
    final serial = ++_serial;
    _requested = value;
    _pending = value != current;
    try {
      await commit(value);
    } finally {
      if (_pending && _serial == serial) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_serial == serial) _pending = false;
        });
      }
    }
  }

  void confirm(T selected) {
    if (!_pending) return;
    _pending = false;
    if (selected == _requested) HapticFeedback.selectionClick();
  }
}

/// 左右键按视觉顺序移动，跳过禁用项，首尾处不循环。
class ChoiceNavigation<T> extends StatelessWidget {
  const ChoiceNavigation({
    super.key,
    required this.values,
    required this.nodes,
    required this.enabled,
    this.onMove,
    this.onEscape,
    required this.child,
  });
  final List<T> values;
  final Map<T, FocusNode> nodes;
  final bool Function(int) enabled;
  final ValueChanged<int>? onMove;
  final VoidCallback? onEscape;
  final Widget child;

  void _move(int step, {bool fromEdge = false}) {
    int i = fromEdge
        ? (step > 0 ? -1 : values.length)
        : values.indexWhere((value) => nodes[value]?.hasFocus ?? false);
    if (!fromEdge && i < 0) return;
    for (i += step; i >= 0 && i < values.length; i += step) {
      if (!enabled(i)) continue;
      nodes[values[i]]?.requestFocus();
      onMove?.call(i);
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    final forward = Directionality.of(context) == TextDirection.ltr ? 1 : -1;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): ?onEscape,
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
            _move(-forward),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
            _move(forward),
        const SingleActivator(LogicalKeyboardKey.home): () =>
            _move(1, fromEdge: true),
        const SingleActivator(LogicalKeyboardKey.end): () =>
            _move(-1, fromEdge: true),
      },
      child: child,
    );
  }
}
