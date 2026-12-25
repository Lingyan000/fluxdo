import 'package:material_ui/material_ui.dart';

import 'app_icon.dart';
import 'app_icons.dart';

/// 帖子操作的单次反馈。只有点击产生的新令牌触发动作，挂载和同步只呈现状态。
class AppActionIcon extends StatefulWidget {
  const AppActionIcon.like({
    super.key,
    required this.playToken,
    required this.selected,
    required this.size,
    required this.color,
  }) : _boost = false;

  const AppActionIcon.boost({
    super.key,
    required this.playToken,
    required this.size,
    required this.color,
  }) : _boost = true,
       selected = false;

  final bool _boost;
  final int playToken;
  final bool selected;
  final double size;
  final Color color;

  @override
  State<AppActionIcon> createState() => _AppActionIconState();
}

class _AppActionIconState extends State<AppActionIcon>
    with SingleTickerProviderStateMixin {
  AnimationController? _motion;
  bool _enabled = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled =
        !MediaQuery.disableAnimationsOf(context) &&
        !MediaQuery.reduceMotionOf(context) &&
        TickerMode.valuesOf(context).enabled;
    if (!_enabled) _motion?.stop();
  }

  @override
  void didUpdateWidget(AppActionIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget._boost != widget._boost ||
        (!widget._boost && !widget.selected)) {
      _motion?.stop();
      return;
    }
    if (!_enabled || oldWidget.playToken == widget.playToken) return;
    // 长列表中未点击的楼层不创建控制器。连点时不排队重播。
    final motion = _motion ??= AnimationController(vsync: this);
    if (!motion.isAnimating) {
      motion.duration = Duration(milliseconds: widget._boost ? 260 : 280);
      motion.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _motion?.dispose();
    super.dispose();
  }

  Widget _frame(double t) {
    final boost = widget._boost;
    final icon = AppIcon(
      boost ? AppIcons.boost : AppIcons.heart,
      size: widget.size,
      color: widget.color,
      fill: !widget.selected
          ? 0
          : Curves.easeOut.transform((t / .45).clamp(0, 1)),
    );
    if (t == 1) return icon;

    // 蓄力、推进、归位。Boost 打开输入框，不预先显示已发送状态。
    double move(double from, double to, double progress) =>
        from +
        (to - from) * Curves.easeOutCubic.transform(progress.clamp(0, 1));
    final peak = boost ? 1.18 : .105;
    final start = boost ? -.66 : -.075;
    final amount = t < .2
        ? move(0, start, t / .2)
        : t < .5
        ? move(start, peak, (t - .2) / .3)
        : move(peak, 0, (t - .5) / .5);
    return boost
        ? Transform.translate(
            offset: Offset(amount, -amount) * (widget.size / 24),
            child: icon,
          )
        : Transform.scale(scale: 1 + amount, child: icon);
  }

  @override
  Widget build(BuildContext context) {
    final motion = _motion;
    if (motion == null || !motion.isAnimating) return _frame(1);
    return AnimatedBuilder(
      animation: motion,
      builder: (context, _) => _frame(motion.value),
    );
  }
}
