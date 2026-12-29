import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'bar_menu_anchor.dart';
import 'flux_motion.dart';
import 'motion.dart';

/// 只在同一导航栈中配对相邻页面。路由出栈后仍会绘制到退场结束。
mixin FluxPageBarRoute<T> on PageRoute<T> {
  FluxPageBarRoute<dynamic>? _below;
  _RenderBarLayer? _barLayer;
  FluxPageBarRoute<dynamic>? _above;

  void _link(FluxPageBarRoute<dynamic>? below) {
    if (_below?._above == this) _below?._above = null;
    _below = below;
    below?._above = this;
  }

  @override
  void didChangePrevious(Route<dynamic>? previousRoute) {
    super.didChangePrevious(previousRoute);
    _link(previousRoute is FluxPageBarRoute ? previousRoute : null);
  }

  @override
  void dispose() {
    _link(null);
    _above = null;
    super.dispose();
  }
}

/// 当前路由的导航进度。仅传递动画本身，逐帧变化不重建页面或操作控件。
class FluxPageBarTransition extends InheritedWidget {
  FluxPageBarTransition({
    super.key,
    required this.route,
    required this.fullPage,
    required this.primary,
    required this.secondary,
    required Widget child,
    required Widget Function(Widget) pageTransition,
  }) : super(
         child: _BarLayer(
           route: route,
           primary: primary,
           secondary: secondary,
           child: pageTransition(_PageOrigin(child: child)),
         ),
       );

  final PageRoute<dynamic> route;
  final bool fullPage;
  final Animation<double> primary;
  final Animation<double> secondary;

  static FluxPageBarTransition? of(BuildContext context) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<FluxPageBarTransition>();
    // 内嵌导航器只使用自己的进度。
    return scope != null && scope.route == ModalRoute.of(context)
        ? scope
        : null;
  }

  Widget action(
    Widget child,
    BarSide side, {
    required bool sheet,
    required Widget identity,
  }) => _BarSlot(
    motion: this,
    side: side,
    sheet: sheet,
    identity: identity,
    child: child,
  );

  /// 标题留在各自的页面内，交接时先让出两侧按钮占据的位置。
  Widget heading(Widget child, {bool sheet = false}) {
    return _BarSlot(
      motion: this,
      side: BarSide.title,
      sheet: sheet,
      child: FadeTransition(
        opacity: fullPage || sheet
            ? AnimationMin(
                primary.drive(_title),
                ReverseAnimation(secondary).drive(_title),
              )
            : kAlwaysCompleteAnimation,
        alwaysIncludeSemantics: true,
        child: child,
      ),
    );
  }

  // 标题和图标的显隐区间为组件内调校。两方向共用进度，手势反向不补播。
  static const _titleStart = .38;
  static final _title = CurveTween(
    curve: const Interval(_titleStart, .94, curve: Curves.easeInOut),
  );

  @override
  bool updateShouldNotify(FluxPageBarTransition oldWidget) =>
      route != oldWidget.route ||
      fullPage != oldWidget.fullPage ||
      primary != oldWidget.primary ||
      secondary != oldWidget.secondary;
}

/// 常驻栏目切换时复用路由顶栏的绘制层，正文、焦点和滚动位置仍由宿主管理。
class FluxBarTabTransition extends StatefulWidget {
  const FluxBarTabTransition({
    super.key,
    required this.selection,
    required this.child,
  });

  final Object selection;
  final Widget child;

  @override
  State<FluxBarTabTransition> createState() => _FluxBarTabTransitionState();
}

class _FluxBarTabTransitionState extends State<FluxBarTabTransition>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(
    vsync: this,
    duration: FluxMotion.controlDuration,
  )..addListener(_tick);
  _RenderBarLayer? _layer;

  void _tick() {
    _layer?.switchTo(FluxMotion.controlCurve.transform(_controller.value));
    if (_controller.isCompleted) _layer = null;
  }

  @override
  void didUpdateWidget(FluxBarTabTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.selection == oldWidget.selection) return;
    final scope = FluxPageBarTransition.of(context);
    if (scope == null ||
        !scope.fullPage ||
        !scope.route.isCurrent ||
        isReducedMotionEnabled(context)) {
      _layer?.switchTo(1);
      _layer = null;
      return;
    }
    _layer = context.findAncestorRenderObjectOfType<_RenderBarLayer>();
    _layer?.beginSwitch();
    _controller.forward(from: 0);
  }

  @override
  Widget build(BuildContext context) => widget.child;

  @override
  void deactivate() {
    _controller.stop();
    _layer?.switchTo(1);
    _layer = null;
    super.deactivate();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }
}

/// 标记路由变换内的原点，按钮定位无需重算页面位移，也不会抵消导航器外的变换。
class _PageOrigin extends SingleChildRenderObjectWidget {
  const _PageOrigin({required super.child});

  @override
  _RenderPageOrigin createRenderObject(BuildContext context) =>
      _RenderPageOrigin();
}

class _RenderPageOrigin extends RenderProxyBox {}

/// 与页面同宽，但不受页面横向位移和圆角的裁切。
class _BarLayer extends SingleChildRenderObjectWidget {
  const _BarLayer({
    required this.route,
    required this.primary,
    required this.secondary,
    required super.child,
  });

  final PageRoute<dynamic> route;
  final Animation<double> primary;
  final Animation<double> secondary;

  @override
  _RenderBarLayer createRenderObject(BuildContext context) =>
      _RenderBarLayer(route, primary, secondary, Directionality.of(context));

  @override
  void updateRenderObject(BuildContext context, _RenderBarLayer renderObject) {
    renderObject.update(route, primary, secondary, Directionality.of(context));
  }
}

enum BarSide { leading, trailing, title }

/// 在按钮组原有的位置保留布局、焦点、语义和点击。只有绘制在切页期间移交。
class _BarSlot extends SingleChildRenderObjectWidget {
  const _BarSlot({
    this.identity,
    required this.motion,
    required this.side,
    required this.sheet,
    required super.child,
  });

  final FluxPageBarTransition motion;
  final BarSide side;
  final bool sheet;
  final Widget? identity;
  bool get enabled => motion.fullPage || sheet;

  @override
  _RenderBarSlot createRenderObject(BuildContext context) =>
      _RenderBarSlot(this, Visibility.of(context));
  @override
  void updateRenderObject(BuildContext context, _RenderBarSlot renderObject) {
    renderObject.visible = Visibility.of(context);
    renderObject.configuration = this;
  }
}

class _RenderBarSlot extends RenderProxyBox {
  _RenderBarSlot(this._configuration, this.visible);
  bool visible;
  _BarSlot _configuration;
  _RenderBarLayer? _host;

  set configuration(_BarSlot value) {
    _configuration = value;
    markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    RenderObject? ancestor = parent;
    while (ancestor != null && ancestor is! _RenderBarLayer) {
      ancestor = ancestor.parent;
    }
    _host = ancestor as _RenderBarLayer?;
    _host?._slots.add(this);
  }

  @override
  void detach() {
    _host?._previous?.remove(this);
    _host?._slots.remove(this);
    _host = null;
    super.detach();
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    if (!_configuration.enabled || _host?.inFlight != true) {
      super.paint(context, offset);
    }
  }
}

/// 页面照常绘制材质和正文。上层路由在两页绘制完后，把同侧操作
/// 放进一个连续变化的轮廓里。只借用这一帧实际参与绘制的控件。
class _RenderBarLayer extends RenderProxyBox {
  _RenderBarLayer(this.route, this.primary, this.secondary, this.direction);

  PageRoute<dynamic> route;
  Animation<double> primary;
  Animation<double> secondary;
  TextDirection direction;
  final _slots = <_RenderBarSlot>{};
  bool _wasInFlight = false;

  FluxPageBarRoute<dynamic>? get _page =>
      route is FluxPageBarRoute ? route as FluxPageBarRoute : null;
  bool get _entering => primary.value > 0 && primary.value < 1;

  void update(
    PageRoute<dynamic> page,
    Animation<double> incoming,
    Animation<double> outgoing,
    TextDirection textDirection,
  ) {
    if (page == route &&
        incoming == primary &&
        outgoing == secondary &&
        direction == textDirection) {
      return;
    }
    if (attached) _unbind();
    route = page;
    primary = incoming;
    secondary = outgoing;
    direction = textDirection;
    if (attached) _bind();
    markNeedsPaint();
  }

  void _bind() {
    _page?._barLayer = this;
    primary.addListener(_tick);
    secondary.addListener(_tick);
    _tick();
  }

  // 只有接管、交回这两帧需要原行重绘，其余帧由上层绘制操作组。
  void _tick() {
    final active = inFlight;
    if (_entering || active != _wasInFlight) markNeedsPaint();
    if (active == _wasInFlight) return;
    _wasInFlight = active;
    for (final slot in _slots) {
      slot.markNeedsPaint();
    }
  }

  void _unbind() {
    if (_page?._barLayer == this) _page?._barLayer = null;
    primary.removeListener(_tick);
    secondary.removeListener(_tick);
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _bind();
  }

  @override
  void detach() {
    _unbind();
    super.detach();
  }

  bool get _covered =>
      secondary.value > 0 && _page?._above?._barLayer?._entering == true;
  bool get inFlight => _entering || _covered || _previous != null;
  Set<_RenderBarSlot>? _previous;
  double _progress = 1;

  void beginSwitch() {
    // 旧栏目仍在 IndexedStack 中且保持布局。只借用本帧可见的控件，不截屏。
    _previous = _slots
        .where((slot) => slot.visible && slot._configuration.enabled)
        .toSet();
    switchTo(0);
  }

  void switchTo(double value) {
    if (_previous == null || !attached) return;
    _progress = value;
    if (value >= 1 || _entering || _covered) _previous = null;
    markNeedsPaint();
    _tick();
  }

  // 相邻页可能是互相独立的重绘边界，先画哪一页并不固定。在布局完成后
  // 按当前树取可见控件，不依赖下层页面先执行 paint，也不借用隐藏标签页。
  _BarItem? _item(BarSide side, {bool outgoing = false}) {
    for (final slot in _slots) {
      if (!(outgoing ? _previous!.contains(slot) : slot.visible) ||
          !slot._configuration.enabled ||
          slot._configuration.side != side ||
          !slot.hasSize ||
          slot.size.isEmpty) {
        continue;
      }
      final item = _visibleItem(slot);
      if (item != null) return item;
    }
    return null;
  }

  _BarItem? _visibleItem(_RenderBarSlot slot) {
    RenderObject current = slot;
    while (current is! _RenderPageOrigin) {
      final parent = current.parent;
      if (parent == null || !parent.paintsChild(current)) return null;
      current = parent;
    }
    final box = slot.child!;
    final anchor = box is RenderBarMenuAnchor ? box : null;
    if (anchor?.isFollowing == true) return null;
    final origin = slot.localToGlobal(Offset.zero, ancestor: current);
    if (!origin.isFinite) return null;
    return _BarItem(
      anchor?.surfaceRect.shift(origin) ?? (origin & slot.size),
      anchor?.surface,
      box,
      slot._configuration.identity,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    super.paint(context, offset);
    if (_covered) return;
    final switching = !_entering && _previous != null;
    if (!_entering && !switching) return;
    final previous = _page?._below?._barLayer;
    final below = previous?._covered == true && previous?._page?._above == route
        ? previous
        : null;
    final t = switching ? _progress : primary.value;
    _BarItem? outgoing(BarSide side) =>
        switching ? _item(side, outgoing: true) : below?._item(side);
    // 单侧按钮与另一页的标题分时使用同一块空间。栏目在同一点交接；
    // 路由两页的标题反向淡入，按钮必须在对面标题开始显现前让出裁切区。
    const tabHandoff = .4;
    const titleStart = FluxPageBarTransition._titleStart;
    final outProgress = switching
        ? const Interval(0, tabHandoff).transform(t)
        : const Interval(0, titleStart).transform(t);
    final inProgress = switching
        ? const Interval(tabHandoff, 1).transform(t)
        : const Interval(1 - titleStart, 1).transform(t);
    var left = 0.0;
    var right = size.width;
    final rtl = direction == TextDirection.rtl;
    for (final side in const [BarSide.leading, BarSide.trailing]) {
      final from = outgoing(side);
      final to = _item(side);
      if (from == null && to == null) continue;
      final single = from == null || to == null;
      final isLeft = (side == BarSide.leading) != rtl;
      final opacity = from == null ? inProgress : 1 - outProgress;
      if (single && opacity == 0) continue;
      // 操作增加时先让出空间再显现，减少时先淡出再收拢。
      final resize = switching && !single && from.frame.width != to.frame.width;
      final growing = resize && from.frame.width < to.frame.width;
      final extent = resize ? (growing ? outProgress : inProgress) : t;
      final frame = single
          ? (from ?? to)!.frame
          : Rect.lerp(from.frame, to.frame, extent)!;
      if (isLeft) {
        left = frame.right;
      } else {
        right = frame.left;
      }
      if (single) {
        final group = (from ?? to)!;
        group.draw(
          context,
          offset,
          frame,
          opacity,
          1 + .12 * (1 - opacity),
          whole: true,
        );
        continue;
      }
      final a = from.surface;
      final b = to.surface;
      if (a != null || b != null) {
        final surface = a != null && b != null
            ? ShapeDecoration.lerp(a, b, t)!
            : (a ?? b)!;
        final alpha = a == null
            ? t
            : b == null
            ? 1.0 - t
            : 1.0;
        _paintSurface(context, offset, frame, surface, alpha);
      }
      if (from.identity == to.identity) {
        to.draw(context, offset, frame, 1, 1);
        continue;
      }
      if (resize) {
        // 前景锚定外沿，公共操作不会因整组缩放产生重影。
        final edge = isLeft ? Alignment.centerLeft : Alignment.centerRight;
        final fade = growing ? inProgress : outProgress;
        from.draw(
          context,
          offset,
          edge.inscribe(from.frame.size, frame),
          1 - fade,
          1,
        );
        to.draw(context, offset, edge.inscribe(to.frame.size, frame), fade, 1);
        continue;
      }
      final out = const Interval(0, .64).transform(t);
      final enter = const Interval(.36, 1).transform(t);
      from.draw(context, offset, frame, 1 - out, 1 - .35 * out);
      to.draw(context, offset, frame, enter, .65 + .35 * enter);
    }
    if (left >= right) return;
    final sign = rtl ? -1.0 : 1.0;
    void drawTitle(_BarItem? item, double travel, double opacity) {
      if (item == null) return;
      if (!switching) {
        _title(context, offset, item, left, right, travel);
      } else if (opacity > 0) {
        context.pushOpacity(offset, (255 * opacity).round(), (context, offset) {
          _title(context, offset, item, left, right, travel * .16);
        });
      }
    }

    drawTitle(outgoing(BarSide.title), -sign * t, 1 - outProgress);
    drawTitle(_item(BarSide.title), sign * (1 - t), inProgress);
  }

  // 标题只在两组操作之间交接。窄屏、长标题、两侧宽度变化时都不能穿过胶囊。
  void _title(
    PaintingContext context,
    Offset offset,
    _BarItem? item,
    double left,
    double right,
    double travel,
  ) {
    if (item == null) return;
    final frame = item.frame;
    final room = travel < 0 ? frame.left - left : right - frame.right;
    final distance = (room - 4).clamp(0.0, size.width * .30);
    final position = frame.topLeft.translate(distance * travel, 0);
    void paint(PaintingContext context, Offset offset) =>
        context.paintChild(item.actions, offset + position);
    if (frame.left >= left && frame.right <= right) {
      paint(context, offset);
    } else {
      context.pushClipRect(
        true,
        offset,
        Rect.fromLTRB(left, 0, right, size.height),
        paint,
      );
    }
  }

  void _paintSurface(
    PaintingContext context,
    Offset offset,
    Rect frame,
    ShapeDecoration surface,
    double opacity,
  ) {
    final shape = surface.shape;
    final rect = frame.shift(offset);
    if (surface.color case final color?) {
      final paint = Paint()..color = color.withValues(alpha: color.a * opacity);
      if (shape.preferPaintInterior) {
        shape.paintInterior(
          context.canvas,
          rect,
          paint,
          textDirection: direction,
        );
      } else {
        context.canvas.drawPath(
          shape.getOuterPath(rect, textDirection: direction),
          paint,
        );
      }
    }
    if (shape is OutlinedBorder && opacity < 1) {
      final color = shape.side.color;
      shape
          .copyWith(
            side: shape.side.copyWith(
              color: color.withValues(alpha: color.a * opacity),
            ),
          )
          .paint(context.canvas, rect, textDirection: direction);
    } else {
      shape.paint(context.canvas, rect, textDirection: direction);
    }
  }
}

class _BarItem {
  const _BarItem(this.frame, this.surface, this.actions, this.identity);
  final Widget? identity;
  final Rect frame;
  final ShapeDecoration? surface;
  final RenderBox actions;

  void draw(
    PaintingContext context,
    Offset offset,
    Rect target,
    double opacity,
    double scale, {
    bool whole = false,
  }) {
    if (opacity <= 0) return;
    if (!whole && scale * frame.width > target.width) {
      scale = target.width / frame.width;
    }
    final box = actions;
    final content = !whole && box is RenderBarMenuAnchor ? box.child! : box;
    if (opacity == 1 && scale == 1) {
      context.paintChild(
        content,
        offset + target.center - actions.size.center(Offset.zero),
      );
      return;
    }
    final origin = target.center - actions.size.center(Offset.zero) * scale;
    final transform = Matrix4.identity()
      ..translateByDouble(origin.dx, origin.dy, 0, 1)
      ..scaleByDouble(scale, scale, 1, 1);
    context.pushTransform(true, offset, transform, (context, offset) {
      void paint(PaintingContext context, Offset offset) {
        context.paintChild(content, offset);
      }

      if (opacity >= 1) {
        paint(context, offset);
      } else {
        context.pushOpacity(offset, (255 * opacity).round(), paint);
      }
    });
  }
}
