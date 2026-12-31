import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 直接进入正文中段或从搜索恢复时，首帧即使用当前标题状态。
class CompactTitleTransition extends StatefulWidget {
  const CompactTitleTransition({
    super.key,
    required this.visible,
    required this.child,
  });

  final bool visible;
  final Widget child;

  @override
  State<CompactTitleTransition> createState() => _CompactTitleTransitionState();
}

class _CompactTitleTransitionState extends State<CompactTitleTransition>
    with SingleTickerProviderStateMixin {
  late final _controller = FluxCompactTitleController(
    vsync: this,
    visible: widget.visible,
  );

  @override
  void didUpdateWidget(CompactTitleTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.visible != oldWidget.visible) {
      _controller.setVisible(
        widget.visible,
        reduced: isReducedMotionEnabled(context),
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _controller.transition(context, widget.child);
}
