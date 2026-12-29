import 'dart:async';

import 'package:flutter/widgets.dart';

/// 单击和无障碍操作仍由原按钮处理。长按胜出后接管退格，松手不补删。
class EmojiBackspaceRepeat extends StatefulWidget {
  const EmojiBackspaceRepeat({
    super.key,
    required this.onDelete,
    required this.child,
  });

  final VoidCallback? onDelete;
  final Widget child;

  @override
  State<EmojiBackspaceRepeat> createState() => _EmojiBackspaceRepeatState();
}

class _EmojiBackspaceRepeatState extends State<EmojiBackspaceRepeat>
    with WidgetsBindingObserver {
  Timer? _repeat;

  void _start(LongPressStartDetails _) {
    if (_repeat != null || widget.onDelete == null) return;
    WidgetsBinding.instance.addObserver(this);
    // 每次读取最新回调，兼容编辑器在文本变化后重建面板。
    _repeat = Timer.periodic(const Duration(milliseconds: 90), (_) {
      widget.onDelete?.call();
    });
    widget.onDelete!();
  }

  void _stop() {
    if (_repeat == null) return;
    _repeat!.cancel();
    _repeat = null;
    WidgetsBinding.instance.removeObserver(this);
  }

  @override
  void didUpdateWidget(EmojiBackspaceRepeat oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onDelete == null) _stop();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false ||
        !TickerMode.valuesOf(context).enabled) {
      _stop();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _stop();
  }

  @override
  void deactivate() {
    _stop();
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      excludeFromSemantics: true,
      onLongPressStart: widget.onDelete == null ? null : _start,
      onLongPressMoveUpdate: widget.onDelete == null
          ? null
          : (details) {
              if (!context.size!.contains(details.localPosition)) _stop();
            },
      onLongPressEnd: widget.onDelete == null ? null : (_) => _stop(),
      onLongPressCancel: widget.onDelete == null ? null : _stop,
      child: widget.child,
    );
  }
}
