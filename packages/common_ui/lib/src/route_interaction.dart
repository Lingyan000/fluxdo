import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'control_localizations.dart';
import 'app_page_transitions.dart';
import 'predictive_back_cupertino_transitions.dart';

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

/// 模态路由保留外层主题、焦点循环和返回手势。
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
      builder: builder,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      barrierDismissible: barrierDismissible,
      barrierColor: barrierColor ?? FluxTheme.of(context).dialogBarrierColor,
      barrierLabel:
          barrierLabel ??
          ControlLocalizations.of(context).modalBarrierDismissLabel,
      useSafeArea: useSafeArea,
      settings: routeSettings,
      anchorPoint: anchorPoint,
      traversalEdgeBehavior:
          traversalEdgeBehavior ?? TraversalEdgeBehavior.closedLoop,
      requestFocus: requestFocus,
      animationStyle: isReducedMotionEnabled(context)
          ? AnimationStyle.noAnimation
          : animationStyle,
      fullscreenDialog: fullscreenDialog,
    ),
  );
}

class _InteractionDialogRoute<T> extends RawDialogRoute<T>
    with InterruptibleRoute<T> {
  _InteractionDialogRoute({
    required WidgetBuilder builder,
    required CapturedThemes themes,
    super.barrierDismissible,
    super.barrierColor,
    super.barrierLabel,
    required bool useSafeArea,
    super.settings,
    super.anchorPoint,
    super.traversalEdgeBehavior,
    super.requestFocus,
    AnimationStyle? animationStyle,
    super.fullscreenDialog,
  }) : _reverseDuration = animationStyle?.reverseDuration,
       super(
         transitionDuration:
             animationStyle?.duration ?? const Duration(milliseconds: 150),
         pageBuilder: (context, _, _) {
           final content = themes.wrap(Builder(builder: builder));
           return useSafeArea ? SafeArea(child: content) : content;
         },
         transitionBuilder: (context, animation, _, child) {
           final curve = animation.status == AnimationStatus.reverse
               ? animationStyle?.reverseCurve ?? animationStyle?.curve
               : animationStyle?.curve;
           return FadeTransition(
             opacity: animation.drive(
               CurveTween(curve: curve ?? Curves.easeOutCubic),
             ),
             child: child,
           );
         },
       );

  final Duration? _reverseDuration;

  @override
  Duration get reverseTransitionDuration =>
      _reverseDuration ?? transitionDuration;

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

/// 同一窗口的普通页面共用平台转场，独立窗口可在主题内单独覆盖。
@immutable
class AppRouteTransitions extends FluxThemeExtension<AppRouteTransitions> {
  const AppRouteTransitions({this.builders = const {}});

  final Map<TargetPlatform, PageTransitionsBuilder> builders;

  static PageTransitionsBuilder resolve(FluxThemeData? theme) =>
      theme?.extension<AppRouteTransitions>()?.builders[theme.platform] ??
      const AppPageTransitionsBuilder();

  @override
  AppRouteTransitions copyWith({
    Map<TargetPlatform, PageTransitionsBuilder>? builders,
  }) => AppRouteTransitions(builders: builders ?? this.builders);

  @override
  AppRouteTransitions lerp(covariant AppRouteTransitions? other, double t) =>
      other == null || t < .5 ? this : other;

  @override
  bool operator ==(Object other) =>
      other is AppRouteTransitions && mapEquals(builders, other.builders);

  @override
  int get hashCode => Object.hashAllUnordered(
    builders.entries.map((entry) => Object.hash(entry.key, entry.value)),
  );
}

/// 时间参数在控制器创建时读取。转场外观在页面构建时订阅局部主题。
class _AppPage<T> extends PageRoute<T> with FluxPageBarRoute<T> {
  _AppPage({
    required this.builder,
    super.settings,
    super.requestFocus,
    this.maintainState = true,
    super.fullscreenDialog,
    super.allowSnapshotting,
    super.barrierDismissible,
    super.traversalEdgeBehavior,
    super.directionalTraversalEdgeBehavior,
  });

  final WidgetBuilder builder;

  @override
  final bool maintainState;

  @override
  Color? get barrierColor => null;

  @override
  String? get barrierLabel => null;

  PageTransitionsBuilder get _transitions => AppRouteTransitions.resolve(
    navigator?.context.getInheritedWidgetOfExactType<FluxTheme>()?.data,
  );

  @override
  Duration get transitionDuration => _transitions.transitionDuration;

  @override
  Duration get reverseTransitionDuration =>
      _transitions.reverseTransitionDuration;

  @override
  DelegatedTransitionBuilder? get delegatedTransition =>
      _transitions.delegatedTransition;

  @override
  bool canTransitionTo(TransitionRoute<dynamic> nextRoute) =>
      nextRoute is PageRoute &&
      !nextRoute.fullscreenDialog &&
      (nextRoute is _AppPage || nextRoute.delegatedTransition != null);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => Semantics(
    scopesRoute: true,
    explicitChildNodes: true,
    child: builder(context),
  );

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) => AppRouteTransitions.resolve(
    FluxTheme.of(context),
  ).buildTransitions(this, context, animation, secondaryAnimation, child);
}

/// 返回时内容和路由屏障在同帧交还输入。页面背景留在转场内部。
class InteractionPageRoute<T> extends _AppPage<T>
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
