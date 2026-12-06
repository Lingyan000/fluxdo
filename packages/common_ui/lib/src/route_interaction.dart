import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'page_background.dart';
import 'predictive_back_cupertino_transitions.dart';

/// One instance per Navigator, including nested Navigators.
/// Keeps visual gesture settlement separate from ownership of new input.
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
    // The controller's ticker distinguishes an automatic settle from a live
    // drag; Animation.status alone also says "forward" during a held drag.
    if (gesture is! TransitionRoute) return false;
    // ignore: invalid_use_of_protected_member
    return gesture.controller?.isAnimating == true;
  }

  /// Called only around hit testing. Navigator absorbs new downs until its
  /// next build after navigation. A committed pop may release that one guard;
  /// an intervening push/replacement invalidates the permission.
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

/// Excludes the entire exiting route, including custom barriers and detectors.
/// isActive changes synchronously after a committed pop, before the next build.
/// A canceled predictive gesture and a consumed LocalHistoryEntry stay active.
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

/// Wrap the unmodified child supplied by ModalRoute.buildTransitions, before
/// adding transition widgets. Only its immediate framework IgnorePointer is
/// temporarily exposed; application IgnorePointers and modal barriers remain.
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

/// Shared integration for PopupRoute implementations. Overrides of transitions
/// must call super, or use RouteInputGate and RouteContentInteraction explicitly.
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

/// Decorates a theme's transitions without changing their visuals or timing.
class InterruptiblePageTransitionsBuilder extends PageTransitionsBuilder {
  const InterruptiblePageTransitionsBuilder(this.delegate);
  final PageTransitionsBuilder delegate;

  @override
  Duration get transitionDuration => delegate.transitionDuration;
  @override
  Duration get reverseTransitionDuration => delegate.reverseTransitionDuration;
  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      delegate.delegatedTransition;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is InterruptiblePageTransitionsBuilder &&
          other.delegate == delegate;

  @override
  int get hashCode => delegate.hashCode;

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => RouteInputGate(
    route: route,
    child: delegate.buildTransitions(
      route,
      context,
      animation,
      secondaryAnimation,
      // App routes add their background in buildPage (also inside custom
      // browser transitions). Framework-created routes, including home, need
      // it here, inside the transition. Keep the input guard next to child.
      route.opaque && route is! PageBackgroundRoute
          ? RoutePageBackground(
              child: RouteContentInteraction(route: route, child: child),
            )
          : RouteContentInteraction(route: route, child: child),
    ),
  );
}

/// Material dialog with the shared input policy. Keeps the standard dialog's
/// appearance, focus, theme capture, barrier and result semantics.
Future<T?> showInteractionDialog<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  bool barrierDismissible = true,
  Color? barrierColor,
  String? barrierLabel,
  bool useSafeArea = true,
  bool useRootNavigator = true,
  RouteSettings? routeSettings,
  Offset? anchorPoint,
  TraversalEdgeBehavior? traversalEdgeBehavior,
  bool? requestFocus,
  AnimationStyle? animationStyle,
  bool fullscreenDialog = false,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  return navigator.push<T>(
    _InteractionDialogRoute<T>(
      context: context,
      builder: builder,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierDismissible: barrierDismissible,
      barrierColor:
          barrierColor ??
          DialogTheme.of(context).barrierColor ??
          Theme.of(context).dialogTheme.barrierColor ??
          Colors.black54,
      barrierLabel: barrierLabel,
      useSafeArea: useSafeArea,
      settings: routeSettings,
      anchorPoint: anchorPoint,
      traversalEdgeBehavior:
          traversalEdgeBehavior ?? TraversalEdgeBehavior.closedLoop,
      requestFocus: requestFocus,
      animationStyle: animationStyle,
      fullscreenDialog: fullscreenDialog,
    ),
  );
}

class _InteractionDialogRoute<T> extends DialogRoute<T>
    with InterruptibleRoute<T> {
  _InteractionDialogRoute({
    required super.context,
    required super.builder,
    super.themes,
    super.barrierDismissible,
    super.barrierColor,
    super.barrierLabel,
    super.useSafeArea,
    super.settings,
    super.anchorPoint,
    super.traversalEdgeBehavior,
    super.requestFocus,
    super.animationStyle,
    super.fullscreenDialog,
  });

  @override
  bool get popGestureEnabled => barrierDismissible && super.popGestureEnabled;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => wrapPredictiveBackForModalRoute(
    route: this,
    style: PredictiveBackModalStyle.dialog,
    child: super.buildTransitions(
      context,
      animation,
      secondaryAnimation,
      child,
    ),
  );
}

/// Use for application pages so the framework barrier also releases input in
/// the same frame as pop. Theme decoration alone cannot wrap that barrier.
class InteractionPageRoute<T> extends MaterialPageRoute<T>
    with InterruptibleRoute<T>, PageBackgroundRoute<T> {
  InteractionPageRoute({
    required super.builder,
    super.settings,
    super.requestFocus,
    super.maintainState,
    super.fullscreenDialog,
    super.allowSnapshotting,
    super.barrierDismissible,
    super.traversalEdgeBehavior,
    super.directionalTraversalEdgeBehavior,
  });

  @override
  Duration get reverseTransitionDuration {
    final base = super.reverseTransitionDuration;
    // 无动画风格下，常规点击返回为 0ms 直切；全屏侧滑或跟随模式预测返回松手后
    // 仍保留顺滑收尾动画，避免从半途拖拽位置瞬间闪没。
    if (base == Duration.zero && popGestureInProgress) {
      return const Duration(milliseconds: 220);
    }
    return base;
  }
}

class InteractionPageRouteBuilder<T> extends PageRouteBuilder<T>
    with InterruptibleRoute<T>, PageBackgroundRoute<T> {
  InteractionPageRouteBuilder({
    required super.pageBuilder,
    super.settings,
    super.requestFocus,
    super.transitionsBuilder,
    super.transitionDuration,
    super.reverseTransitionDuration,
    super.opaque,
    super.barrierDismissible,
    super.barrierColor,
    super.barrierLabel,
    super.maintainState,
    super.fullscreenDialog,
    super.allowSnapshotting,
    this.predictiveBack = true,
    this.predictiveBackStyle = PredictiveBackModalStyle.routeAnimation,
  });

  /// 是否在 Android 上自动挂载预测式返回探测器。纯占位或返回拦截路由可显式关闭。
  final bool predictiveBack;

  /// 预测式返回视觉模式；默认 [PredictiveBackModalStyle.routeAnimation] 以保留
  /// Hero 与自定义全屏转场，底部变形弹层等可指定原生弹框样式。
  final PredictiveBackModalStyle predictiveBackStyle;

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final built = super.buildTransitions(
      context,
      animation,
      secondaryAnimation,
      child,
    );
    if (!predictiveBack) return built;
    return wrapPredictiveBackForModalRoute(
      route: this,
      style: predictiveBackStyle,
      child: built,
    );
  }
}

/// 创作/编辑类全屏模态页专用转场路由（如创建话题、编辑话题）。
///
/// 纯净无暗幕的原地轻缩放（`0.92 → 1.0`）+ 快速淡入（入场 `170ms` / 退场 `150ms`），
/// 下层页面保持完全静止不横推；Android 预测式返回期间 1:1 线性跟手微缩淡出。
class ModalComposerPageRoute<T> extends InteractionPageRouteBuilder<T> {
  ModalComposerPageRoute({
    required WidgetBuilder builder,
    super.settings,
    super.requestFocus,
    super.maintainState,
    super.allowSnapshotting,
  }) : super(
         pageBuilder: (context, _, _) => builder(context),
         transitionDuration: const Duration(milliseconds: 170),
         reverseTransitionDuration: const Duration(milliseconds: 150),
         predictiveBack: true,
         predictiveBackStyle: PredictiveBackModalStyle.routeAnimation,
         transitionsBuilder: _buildTransitions,
       );

  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) => false;

  static Widget _buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final reducedMotion =
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context);
    final route = ModalRoute.of(context);

    return AnimatedBuilder(
      animation: animation,
      child: child,
      builder: (context, inner) {
        if (reducedMotion) return inner!;
        final raw = animation.value.clamp(0.0, 1.0);
        final inGesture = route?.popGestureInProgress ?? false;
        final double t;
        if (inGesture) {
          t = raw;
        } else if (animation.status == AnimationStatus.reverse) {
          t = Curves.easeInCubic.transform(raw);
        } else {
          t = Curves.easeOutQuart.transform(raw);
        }
        final minScale = inGesture ? 0.90 : 0.92;
        final scale = minScale + (1.0 - minScale) * t;
        return Opacity(
          opacity: t >= 0.999 ? 1.0 : t,
          child: Transform.scale(scale: scale, child: inner),
        );
      },
    );
  }
}

/// 同步响应 [listenable] 变化的 [PopScope] 替代件。
///
/// 标准 [PopScope] 仅在下一帧 build 后才更新 [PopEntry.canPopNotifier]；
/// 当输入控制器在同帧发生修改并紧接着触发返回时，[PopScope] 仍持有上一帧的
/// 许可快照。本组件在 [listenable] 通知当下同步刷新 [canPopNotifier]，既无
/// 同帧竞态也避免每次输入重建子树，同时在未修改状态下释放 Android 预测式返回。
class ReactivePopScope<T> extends StatefulWidget {
  const ReactivePopScope({
    super.key,
    required this.canPop,
    required this.child,
    this.listenable,
    this.onPopInvokedWithResult,
  });

  final bool Function() canPop;
  final Listenable? listenable;
  final PopInvokedWithResultCallback<T>? onPopInvokedWithResult;
  final Widget child;

  @override
  State<ReactivePopScope<T>> createState() => _ReactivePopScopeState<T>();
}

class _ReactivePopScopeState<T> extends State<ReactivePopScope<T>>
    implements PopEntry<T> {
  ModalRoute<dynamic>? _route;

  @override
  late final ValueNotifier<bool> canPopNotifier = ValueNotifier<bool>(
    widget.canPop(),
  );

  void _syncCanPop() {
    final next = widget.canPop();
    if (canPopNotifier.value != next) {
      canPopNotifier.value = next;
    }
  }

  @override
  void initState() {
    super.initState();
    widget.listenable?.addListener(_syncCanPop);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final nextRoute = ModalRoute.of(context);
    if (!identical(nextRoute, _route)) {
      _route?.unregisterPopEntry(this);
      _route = nextRoute;
      _route?.registerPopEntry(this);
    }
    _syncCanPop();
  }

  @override
  void didUpdateWidget(ReactivePopScope<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.listenable, widget.listenable)) {
      oldWidget.listenable?.removeListener(_syncCanPop);
      widget.listenable?.addListener(_syncCanPop);
    }
    _syncCanPop();
  }

  @override
  void dispose() {
    widget.listenable?.removeListener(_syncCanPop);
    _route?.unregisterPopEntry(this);
    canPopNotifier.dispose();
    super.dispose();
  }

  @override
  void onPopInvoked(bool didPop) {
    onPopInvokedWithResult(didPop, null);
  }

  @override
  void onPopInvokedWithResult(bool didPop, T? result) {
    widget.onPopInvokedWithResult?.call(didPop, result);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
