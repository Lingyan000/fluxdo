import 'package:flutter/physics.dart';
import 'package:flutter/widgets.dart';

import 'motion.dart';

/// 在相邻槽位中心相距 1 的坐标系中驱动选中指示器。
/// 外层持有选中值，绘制端只需把位置和速度换算为当前布局的尺寸。
class FluxSelectionMotion extends StatefulWidget {
  const FluxSelectionMotion({
    super.key,
    required this.index,
    required this.spring,
    required this.builder,
  });

  final int index;
  final SpringDescription spring;
  final Widget Function(BuildContext context, double position, double velocity)
  builder;

  @override
  State<FluxSelectionMotion> createState() => _FluxSelectionMotionState();
}

class _FluxSelectionMotionState extends State<FluxSelectionMotion>
    with SingleTickerProviderStateMixin {
  late final _position = AnimationController.unbounded(
    vsync: this,
    value: widget.index.toDouble(),
  );
  bool _reduced = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _reduced = isReducedMotionEnabled(context);
    if (_reduced) _position.value = widget.index.toDouble();
  }

  @override
  void didUpdateWidget(FluxSelectionMotion oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.index == oldWidget.index) return;
    final target = widget.index.toDouble();
    if (_reduced) {
      _position.value = target;
    } else {
      _position.animateWith(
        SpringSimulation(
          widget.spring,
          _position.value,
          target,
          0,
          snapToEnd: true,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _position,
    builder: (context, _) =>
        widget.builder(context, _position.value, _position.velocity),
  );

  @override
  void dispose() {
    _position.dispose();
    super.dispose();
  }
}
