import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 页面主操作与阅读工具共用的悬浮按钮显隐过渡。
class FabAppearance extends StatefulWidget {
  const FabAppearance({
    super.key,
    required this.visible,
    required this.child,
    this.collapseHeight = false,
    this.visibility = 1,
    this.extraHeight = 0,
  }) : assert(visibility >= 0 && visibility <= 1),
       assert(extraHeight >= 0);

  final bool visible;
  final Widget child;

  /// 多个按钮纵向排列时同步让位，保留阴影绘制范围。
  final bool collapseHeight;

  /// 与底栏滚动共用的逐帧进度，不再叠加动画。
  final double visibility;

  /// 主按钮上方附加操作的高度，缩放原点始终落在主按钮中心。
  final double extraHeight;

  @override
  State<FabAppearance> createState() => _FabAppearanceState();
}

class _FabAppearanceState extends State<FabAppearance>
    with TickerProviderStateMixin {
  late final AnimationController _scale = AnimationController.unbounded(
    vsync: this,
  );
  late final AnimationController _alpha = AnimationController.unbounded(
    vsync: this,
  );
  late final Listenable _animation = Listenable.merge([_scale, _alpha]);
  bool _present = false;
  bool _reduceMotion = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _syncAppearance();
  }

  @override
  void didUpdateWidget(covariant FabAppearance oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible != widget.visible) _syncAppearance();
  }

  void _syncAppearance() {
    final reduceMotion = isReducedMotionEnabled(context);
    // 后台页禁用 ticker 时退场无法推进，直接复位以便返回时正常入场。
    final muted = !widget.visible && !TickerMode.valuesOf(context).enabled;
    if (!muted && _present == widget.visible && _reduceMotion == reduceMotion) {
      return;
    }
    _present = widget.visible;
    _reduceMotion = reduceMotion;
    final target = _present ? 1.0 : 0.0;
    if (reduceMotion || muted) {
      _scale.value = target;
      _alpha.value = target;
    } else {
      FluxMotion.fastSpatial.animateTo(_scale, target);
      FluxMotion.fastEffects.animateTo(_alpha, target);
    }
  }

  @override
  void dispose() {
    _scale.dispose();
    _alpha.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 退场从第一帧开始让出点击、键盘焦点和读屏操作。
    final interactive = widget.visible && widget.visibility == 1;
    return AnimatedBuilder(
      animation: _animation,
      child: IgnorePointer(
        ignoring: !interactive,
        child: ExcludeFocus(
          excluding: !interactive,
          child: ExcludeSemantics(excluding: !interactive, child: widget.child),
        ),
      ),
      builder: (context, child) {
        final opacity = _alpha.value.clamp(0.0, 1.0) * widget.visibility;
        if (!widget.visible && opacity == 0) return const SizedBox.shrink();
        final button = Opacity(
          key: const ValueKey('fab-appearance-opacity'),
          opacity: opacity,
          child: Transform.scale(
            key: const ValueKey('fab-appearance-scale'),
            scale: _reduceMotion
                ? 1
                : (0.2 + 0.8 * _scale.value) * widget.visibility,
            origin: Offset(0, widget.extraHeight / 2),
            child: child,
          ),
        );
        return widget.collapseHeight
            ? Align(widthFactor: 1, heightFactor: opacity, child: button)
            : button;
      },
    );
  }
}
