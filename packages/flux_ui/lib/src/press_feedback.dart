import 'package:flutter/widgets.dart';

import 'control_press.dart';
import 'flux_motion.dart';
import 'flux_theme.dart';
import 'motion.dart';

/// 操作行保持排版，图标减淡，阅读卡片仅沿长边轻微内收。
/// 设计依据: docs/component-guidelines.md §反馈层级
enum FluxPressStyle { surface, icon, content }

/// 让自带手势识别器的控件复用按压反馈。只在首次触发时分配动画。
/// 普通点击使用 FluxPressable。拖选、长按预览等接管时调用 [cancel]。
class FluxPressController extends ChangeNotifier {
  FluxPressController(this._vsync);

  final TickerProvider _vsync;
  ControlPress? _control;
  double _inset = 0;
  int? _childPointer;
  bool _childActive = false;

  /// 子操作先命中时，卡面不再为该指针启动预览。
  bool get childActive => _childActive;
  double get value => (_control?.motion.value ?? 0).clamp(0.0, 1.0);

  /// 卡片或行内的操作先接收落指事件。外层用同一指针判断是否让出反馈。
  Widget withChildActions(Widget child) {
    return Listener(
      behavior: HitTestBehavior.translucent,
      onPointerDown: (event) {
        _childActive = _childPointer == event.pointer;
        _childPointer = null;
      },
      child: _CardOwner(controller: this, child: child),
    );
  }

  void down(BuildContext context) {
    if (_childActive || !TickerMode.valuesOf(context).enabled) return;
    final reduced = isReducedMotionEnabled(context);
    final control = _control ??= ControlPress(
      _vsync,
      spring: FluxMotion.fastEffects,
      releaseSpring: FluxMotion.defaultEffects,
      feedbackWhenReduced: true,
    )..motion.addListener(notifyListeners);
    control.reduced = reduced;
    // 每边至多内收 2dp，宽屏卡片和长摘要不会随尺寸放大位移。
    final length = context.size?.longestSide ?? 0;
    _inset = reduced || length == 0 ? 0 : (4 / length).clamp(0.0, .016);
    control.setPressed(true);
  }

  void up() => _control?.setPressed(false);
  void cancel() => _control?.reset();

  @override
  void dispose() {
    _control?.dispose();
    super.dispose();
  }
}

/// 只绘制反馈，不增加手势、焦点、语义或命中区域。由外层识别器决定交接时机。
class FluxPressFeedback extends StatelessWidget {
  const FluxPressFeedback({
    super.key,
    required this.controller,
    required this.shape,
    required this.child,
    this.style = FluxPressStyle.surface,
    this.restColor,
    this.pressedColor,
    this.enabled = true,
    this.containsActions = false,
  });

  final FluxPressController controller;
  final ShapeBorder shape;
  final Widget child;
  final FluxPressStyle style;
  final Color? restColor;
  final Color? pressedColor;
  final bool enabled;
  final bool containsActions;

  /// 命中路径按内到外派发。仅在有独立子操作的卡片内标记当前指针，
  /// 不接管子操作，也不影响外层滚动手势。
  static Widget markAction(BuildContext context, Widget child) {
    final owner = context.dependOnInheritedWidgetOfExactType<_CardOwner>();
    if (owner == null) return child;
    return Listener(
      onPointerDown: (event) => owner.controller._childPointer = event.pointer,
      child: child,
    );
  }

  static const double iconOpacity = .8;

  static Color colorOf(BuildContext context, {Color? ink}) {
    final theme = FluxTheme.of(context);
    return (ink ?? theme.colors.foreground).withValues(
      alpha: theme.brightness == Brightness.dark ? 36 / 255 : 20 / 255,
    );
  }

  @override
  Widget build(BuildContext context) {
    final down = pressedColor ?? colorOf(context);
    final reduced = isReducedMotionEnabled(context);
    return ListenableBuilder(
      listenable: controller,
      child: containsActions || style == FluxPressStyle.content
          ? controller.withChildActions(child)
          : child,
      builder: (_, child) {
        final t = enabled ? controller.value : 0.0;
        final face = DecoratedBox(
          position: DecorationPosition.foreground,
          decoration: ShapeDecoration(
            color: Color.lerp(restColor, down, t),
            shape: shape,
          ),
          child: style == FluxPressStyle.icon
              ? Opacity(opacity: 1 - (1 - iconOpacity) * t, child: child)
              : child,
        );
        return style == FluxPressStyle.content
            ? Transform.scale(
                scale: reduced ? 1 : 1 - controller._inset * t,
                transformHitTests: false,
                child: face,
              )
            : face;
      },
    );
  }
}

class _CardOwner extends InheritedWidget {
  const _CardOwner({required this.controller, required super.child});
  final FluxPressController controller;

  @override
  bool updateShouldNotify(_CardOwner oldWidget) =>
      controller != oldWidget.controller;
}
