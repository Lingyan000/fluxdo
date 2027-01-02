import 'package:flutter/widgets.dart';

import 'action_surface.dart';
import 'flux_motion.dart';
import 'flux_shapes.dart';
import 'flux_theme.dart';
import 'motion.dart';
import 'press_feedback.dart';

/// 普通行和分段行共用的轮廓。位置只决定静止时哪些角朝向组外。
@immutable
class FluxListItemShapes {
  static const double defaultOuterRadius = 20;
  static const double defaultInnerRadius = 5;

  const FluxListItemShapes({
    required this.rest,
    required this.hovered,
    required this.active,
  });

  factory FluxListItemShapes.standard(FluxShapes shapes) => FluxListItemShapes(
    rest: shapes.borderRadius(4),
    hovered: shapes.borderRadius(12),
    active: shapes.borderRadius(16),
  );

  factory FluxListItemShapes.segmented(
    FluxShapes shapes, {
    required int index,
    required int count,
    double outerRadius = defaultOuterRadius,
    double innerRadius = defaultInnerRadius,
  }) {
    final outer = shapes.radius(outerRadius);
    final inner = shapes.radius(innerRadius);
    return FluxListItemShapes(
      rest: BorderRadius.vertical(
        top: index == 0 ? outer : inner,
        bottom: index == count - 1 ? outer : inner,
      ),
      // 悬停与激活的设计半径按 12 : 16 同步缩放，之后再应用主题上限。
      hovered: shapes.borderRadius(outerRadius * .75),
      active: BorderRadius.all(outer),
    );
  }

  final BorderRadius rest;
  final BorderRadius hovered;
  final BorderRadius active;

  BorderRadius resolve(Set<WidgetState> states, {bool selected = false}) {
    if (states.contains(WidgetState.disabled)) return rest;
    if (selected ||
        states.contains(WidgetState.pressed) ||
        states.contains(WidgetState.dragged) ||
        states.contains(WidgetState.selected) ||
        states.contains(WidgetState.focused)) {
      return active;
    }
    return states.contains(WidgetState.hovered) ? hovered : rest;
  }
}

/// 一个列表项共用一层轮廓。宿主提供底色，整行操作提供状态。
/// 容器不注册手势，静态内容和独立尾部操作不会触发整行反馈。
class FluxListItemSurface extends StatefulWidget {
  const FluxListItemSurface({
    super.key,
    required this.shapes,
    required this.child,
    this.selected = false,
    this.side = BorderSide.none,
  });

  final FluxListItemShapes shapes;
  final bool selected;
  final BorderSide side;
  final Widget child;

  /// 内嵌的列表或辅助操作独立反馈，避免把状态传给外层条目。
  static Widget independent({required Widget child}) =>
      _ItemScope(surface: null, child: child);

  @override
  State<FluxListItemSurface> createState() => _FluxListItemSurfaceState();
}

class _FluxListItemSurfaceState extends State<FluxListItemSurface>
    with SingleTickerProviderStateMixin {
  late final radius = _ListRadius(this);
  Set<WidgetState> _states = const {};
  bool _active = true;

  void _apply(Set<WidgetState> states) {
    _states = states;
    // 父表面先于行内容停用。整树卸载时只清状态，不再申请依赖 TickerMode 的动画。
    if (!_active) return;
    radius.moveTo(widget.shapes.resolve(states, selected: widget.selected));
  }

  @override
  void deactivate() {
    _active = false;
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _active = true;
  }

  @override
  void dispose() {
    radius.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    radius.reduced = isReducedMotionEnabled(context);
    _apply(_states);
    return _ItemScope(
      surface: this,
      child: CustomPaint(
        foregroundPainter: widget.side == BorderSide.none
            ? null
            : _ListOutline(radius, widget.side),
        // 只裁剪画面，保留矩形热区，避免角落的指针因轮廓收缩反复进出。
        child: ClipRSuperellipse(
          clipper: _ListClip(radius),
          child: widget.child,
        ),
      ),
    );
  }
}

class _ItemScope extends InheritedWidget {
  const _ItemScope({required this.surface, required super.child});
  final _FluxListItemSurfaceState? surface;

  static _FluxListItemSurfaceState? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ItemScope>()?.surface;

  @override
  bool updateShouldNotify(_ItemScope oldWidget) => surface != oldWidget.surface;
}

/// 行内容与外层裁剪共用一个轮廓，焦点线沿当前轮廓绘制。
class FluxListFeedback extends StatefulWidget {
  const FluxListFeedback({
    super.key,
    required this.states,
    required this.child,
    this.selection,
    this.press,
  });

  final Set<WidgetState> states;
  final Widget child;

  /// 整行选中底色的进度。无外层分组时也要沿本行轮廓绘制。
  final Animation<double>? selection;
  final FluxPressController? press;

  @override
  State<FluxListFeedback> createState() => _FluxListFeedbackState();
}

class _FluxListFeedbackState extends State<FluxListFeedback>
    with SingleTickerProviderStateMixin {
  _ListRadius? _local;
  _FluxListItemSurfaceState? _surface;
  bool _hovered = false;

  @override
  void deactivate() {
    _surface?._apply(const {});
    _surface = null;
    _hovered = false;
    super.deactivate();
  }

  @override
  void dispose() {
    _local?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // 混合输入设备刚用过触屏时，键盘高亮模式可能仍为 touch。
    // 按实际指针进出显示悬停，不改变系统的焦点显示策略。
    final enabled = !widget.states.contains(WidgetState.disabled);
    final states = _hovered && enabled
        ? {...widget.states, WidgetState.hovered}
        : widget.states;
    final surface = _surface = _ItemScope.maybeOf(context);
    final _ListRadius radius;
    if (surface == null) {
      radius = _local ??= _ListRadius(this);
      radius.reduced = isReducedMotionEnabled(context);
      radius.moveTo(
        FluxListItemShapes.standard(
          FluxTheme.of(context).shapes,
        ).resolve(states),
      );
    } else {
      radius = surface.radius;
      surface._apply(states);
    }
    final press = enabled ? widget.press : null;
    final idle = press != null && states.contains(WidgetState.pressed)
        ? ({...states}..remove(WidgetState.pressed))
        : states;
    final feedback = FluxStateLayer.resolve(context, idle);
    final selection = widget.selection;
    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: CustomPaint(
        painter: selection == null
            ? null
            : _ListOutline(
                radius,
                BorderSide.none,
                fill: FluxTheme.of(
                  context,
                ).colors.selected.withValues(alpha: .09),
                opacity: selection,
              ),
        foregroundPainter: _ListOutline(
          radius,
          feedback.side,
          fill: feedback.fill,
          press: press,
          pressedColor: press == null
              ? null
              : FluxPressFeedback.colorOf(context),
        ),
        child: FluxListItemSurface.independent(
          child: widget.press?.withChildActions(widget.child) ?? widget.child,
        ),
      ),
    );
  }
}

/// 首次绘制直接采用当前值。后续换目标只通知裁剪和绘制，不重建行或重排列表。
class _ListRadius extends ChangeNotifier {
  _ListRadius(this._vsync);
  final TickerProvider _vsync;
  AnimationController? _progress;
  BorderRadius _from = BorderRadius.zero;
  BorderRadius _target = BorderRadius.zero;
  bool _painted = false;
  bool reduced = false;

  BorderRadius get value {
    _painted = true;
    final progress = _progress;
    if (progress == null || !progress.isAnimating) return _target;
    return BorderRadius.lerp(_from, _target, progress.value)!;
  }

  void moveTo(BorderRadius target) {
    if (reduced || !_painted) {
      if (target == _target && !(_progress?.isAnimating ?? false)) return;
      _progress?.stop();
      _target = target;
      notifyListeners();
      return;
    }
    if (target == _target) return;
    _from = value;
    _target = target;
    final progress = _progress ??= AnimationController(vsync: _vsync)
      ..addListener(notifyListeners);
    progress.value = 0;
    FluxMotion.fastSpatial.animateTo(progress, 1);
  }

  @override
  void dispose() {
    _progress?.dispose();
    super.dispose();
  }
}

class _ListClip extends CustomClipper<RSuperellipse> {
  _ListClip(this.radius) : super(reclip: radius);
  final _ListRadius radius;

  @override
  RSuperellipse getClip(Size size) =>
      radius.value.toRSuperellipse(Offset.zero & size);

  @override
  bool shouldReclip(_ListClip oldClipper) => radius != oldClipper.radius;
}

class _ListOutline extends CustomPainter {
  _ListOutline(
    this.radius,
    this.side, {
    this.fill,
    this.opacity,
    this.press,
    this.pressedColor,
  }) : super(
         repaint: opacity == null && press == null
             ? radius
             : Listenable.merge([radius, opacity, press]),
       );
  final _ListRadius radius;
  final BorderSide side;
  final Color? fill;
  final Animation<double>? opacity;
  final FluxPressController? press;
  final Color? pressedColor;

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final corners = radius.value;
    final progress = press?.value ?? 0;
    final color = progress == 0
        ? fill
        : Color.lerp(fill, pressedColor, progress);
    final alpha = opacity?.value ?? 1.0;
    if (color != null && color.a > 0 && alpha > 0) {
      canvas.drawRSuperellipse(
        corners.toRSuperellipse(rect),
        Paint()
          ..color = alpha == 1
              ? color
              : color.withValues(alpha: color.a * alpha),
      );
    }
    if (side != BorderSide.none) {
      RoundedSuperellipseBorder(
        borderRadius: corners,
        side: side,
      ).paint(canvas, rect);
    }
  }

  @override
  bool shouldRepaint(_ListOutline oldDelegate) =>
      radius != oldDelegate.radius ||
      side != oldDelegate.side ||
      fill != oldDelegate.fill ||
      press != oldDelegate.press ||
      pressedColor != oldDelegate.pressedColor ||
      opacity != oldDelegate.opacity;
}
