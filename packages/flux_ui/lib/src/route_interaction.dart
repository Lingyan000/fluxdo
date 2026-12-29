import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// 每个导航器独立记录手势和输入归属，嵌套导航器互不影响。
class RouteInteractionObserver extends NavigatorObserver {
  static final _observers = Expando<RouteInteractionObserver>();
  static final _handoffs = <NavigatorState, Route<dynamic>>{};
  Route<dynamic>? _gestureRoute;

  void _register() {
    final nav = navigator;
    if (nav != null) _observers[nav] = this;
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _register();
    _handoffs.remove(navigator);
  }

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _register();
    final nav = navigator;
    if (nav == null || previousRoute == null) return;
    _handoffs[nav] = previousRoute;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (identical(_handoffs[nav], previousRoute)) _handoffs.remove(nav);
    });
  }

  @override
  void didRemove(Route<dynamic> route, Route<dynamic>? previousRoute) {
    _handoffs.remove(navigator);
  }

  @override
  void didReplace({Route<dynamic>? newRoute, Route<dynamic>? oldRoute}) {
    _handoffs.remove(navigator);
  }

  @override
  void didStartUserGesture(
    Route<dynamic> route,
    Route<dynamic>? previousRoute,
  ) {
    _register();
    _gestureRoute = route;
  }

  @override
  void didStopUserGesture() => _gestureRoute = null;

  static bool _isSettling(ModalRoute<dynamic> route) {
    final nav = route.navigator;
    if (nav == null || !nav.userGestureInProgress || !route.isCurrent) {
      return false;
    }
    final gesture = _observers[nav]?._gestureRoute;
    // 手指按住和自动回弹时状态都可能为 forward，只有后者由时钟驱动。
    if (gesture is! TransitionRoute) return false;
    // ignore: invalid_use_of_protected_member
    return gesture.controller?.isAnimating == true;
  }

  /// 仅在命中测试时短暂放行已返回页面的输入。期间若有新页面入栈则取消放行。
  static void hitTestAfterPop(VoidCallback hitTest) {
    final guards = <RenderAbsorbPointer>[];
    for (final entry in _handoffs.entries.toList()) {
      final nav = entry.key;
      if (!nav.mounted || !entry.value.isCurrent) continue;
      final guard = nav.overlay?.context
          .findAncestorRenderObjectOfType<RenderAbsorbPointer>();
      if (guard?.absorbing == true) {
        guard!.absorbing = false;
        guards.add(guard);
      }
    }
    try {
      hitTest();
    } finally {
      for (final guard in guards) {
        if (guard.attached) guard.absorbing = true;
      }
    }
  }
}

/// 路由确认退出时立即释放输入，包括遮罩区域。取消返回和页内历史不改变归属。
class RouteInputGate extends SingleChildRenderObjectWidget {
  const RouteInputGate({super.key, required this.route, required super.child});
  final ModalRoute<dynamic> route;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RouteInputRender(route);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RouteInputRender).route = route;
  }
}

class _RouteInputRender extends RenderProxyBox {
  _RouteInputRender(this.route);
  ModalRoute<dynamic> route;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      route.isActive && super.hitTest(result, position: position);
}

/// 包在路由过渡的原始子树外，只调整框架直接持有的输入屏障。
class RouteContentInteraction extends SingleChildRenderObjectWidget {
  const RouteContentInteraction({
    super.key,
    required this.route,
    required super.child,
  });
  final ModalRoute<dynamic> route;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RouteContentRender(route);

  @override
  void updateRenderObject(BuildContext context, RenderObject renderObject) {
    (renderObject as _RouteContentRender).route = route;
  }
}

class _RouteContentRender extends RenderProxyBox {
  _RouteContentRender(this.route);
  ModalRoute<dynamic> route;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    final guard = child;
    if (guard is! RenderIgnorePointer ||
        !guard.ignoring ||
        !RouteInteractionObserver._isSettling(route)) {
      return super.hitTest(result, position: position);
    }
    guard.ignoring = false;
    try {
      return super.hitTest(result, position: position);
    } finally {
      guard.ignoring = true;
    }
  }
}

/// 自定义弹层在覆盖过渡时需调用父类实现，或者显式添加输入门控。
mixin InterruptibleRoute<T> on ModalRoute<T> {
  @override
  Widget buildModalBarrier() =>
      RouteInputGate(route: this, child: super.buildModalBarrier());

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => RouteInputGate(
    route: this,
    child: super.buildTransitions(
      context,
      animation,
      secondaryAnimation,
      RouteContentInteraction(route: this, child: child),
    ),
  );
}

/// 应用可在导航器之上接管弹层的系统返回过渡。控件保留自己的锚点与开合动画。
class FluxPopupTransitions extends InheritedWidget {
  const FluxPopupTransitions({
    super.key,
    required this.builder,
    required super.child,
  });

  final Widget Function(
    ModalRoute<dynamic> route,
    Alignment alignment,
    Widget child,
  )
  builder;

  static Widget wrapRoute(
    BuildContext context, {
    required ModalRoute<dynamic> route,
    required Alignment alignment,
    required Widget child,
  }) {
    final host = context
        .dependOnInheritedWidgetOfExactType<FluxPopupTransitions>();
    return host?.builder(route, alignment, child) ?? child;
  }

  @override
  bool updateShouldNotify(FluxPopupTransitions oldWidget) =>
      builder != oldWidget.builder;
}
