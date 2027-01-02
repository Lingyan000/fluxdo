import 'package:flutter/widgets.dart';

import 'control_press.dart';
import 'flux_motion.dart';
import 'motion.dart';

/// 整个悬浮按钮连同阴影一起收紧，热区和菜单锚点保留在原处。
class FabPress extends StatefulWidget {
  const FabPress({super.key, this.enabled = true, required this.child});

  final bool enabled;
  final Widget child;

  @override
  State<FabPress> createState() => _FabPressState();
}

class _FabPressState extends State<FabPress>
    with SingleTickerProviderStateMixin {
  late final _press = ControlPress(
    this,
    spring: const FluxSpring(dampingRatio: 1, stiffness: 1754.6),
    releaseSpring: const FluxSpring(dampingRatio: 1, stiffness: 438.65),
  );

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _press.reduced = isReducedMotionEnabled(context);
    return _press.listen(
      context,
      enabled: widget.enabled,
      child: AnimatedBuilder(
        animation: _press.motion,
        builder: (context, child) => Transform.scale(
          transformHitTests: false,
          scale: 1 - .1 * _press.motion.value.clamp(0.0, 1.0),
          child: child,
        ),
        child: widget.child,
      ),
    );
  }
}
