import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import 'route_interaction.dart';

/// 每个步骤拥有自己的导航栏和正文，路由动画同时作用到两者。
/// 拖柄、安全区、遮罩和面板高度始终由外层管理。
class InteractionSheetNavigator extends NavigatorObserver
    implements FluxSheetNavigation {
  @override
  bool get canGoBack => navigator?.canPop() ?? false;

  void back() => navigator?.maybePop();

  /// 只有在本面板中推入的前景页需要单独裁切，底页仍铺满外壳。
  static BorderRadius? transitionCornersOf(
    BuildContext context,
    PageRoute<dynamic> route,
  ) {
    if (route.isFirst) return null;
    final host = context.dependOnInheritedWidgetOfExactType<_SheetRoot>();
    return host != null && host.navigation.navigator == route.navigator
        ? host.borderRadius
        : null;
  }

  Future<T?> push<T>({
    required String title,
    required WidgetBuilder builder,
    List<Widget> actions = const [],
  }) {
    final nav = navigator!;
    final settings = RouteSettings(name: title);
    // 外壳在拖动和键盘切换时会更新，页面内容只订阅自己的依赖。
    final body = Builder(builder: builder);
    Widget page(BuildContext context) {
      final host = context.dependOnInheritedWidgetOfExactType<_SheetRoot>()!;
      return host.buildPage(
        title: title,
        actions: actions,
        onBack: back,
        child: body,
      );
    }

    if (isReducedMotionEnabled(nav.context)) {
      return nav.push<T>(
        InteractionPageRouteBuilder<T>(
          settings: settings,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (context, _, _) => page(context),
        ),
      );
    }
    return nav.push<T>(
      InteractionPageRoute<T>(settings: settings, builder: page),
    );
  }

  @override
  Widget buildPages(
    Widget root,
    FluxSheetPageBuilder buildPage, {
    required BorderRadius borderRadius,
  }) => _SheetRoot(
    navigation: this,
    borderRadius: borderRadius,
    content: root,
    buildPage: buildPage,
    child: NavigatorPopHandler<Object?>(
      onPopWithResult: (_) => back(),
      child: HeroControllerScope.none(
        child: Navigator(
          observers: [this],
          onGenerateRoute: (_) => InteractionPageRoute<void>(
            builder: (context) => context
                .dependOnInheritedWidgetOfExactType<_SheetRoot>()!
                .content,
          ),
        ),
      ),
    ),
  );
}

/// 首屏随筛选数据和窗口约束更新，保留导航栈及离屏的滚动位置。
class _SheetRoot extends InheritedWidget {
  const _SheetRoot({
    required this.navigation,
    required this.borderRadius,
    required this.content,
    required this.buildPage,
    required super.child,
  });

  final InteractionSheetNavigator navigation;
  final BorderRadius borderRadius;
  final Widget content;
  final FluxSheetPageBuilder buildPage;

  @override
  bool updateShouldNotify(_SheetRoot oldWidget) =>
      oldWidget.borderRadius != borderRadius ||
      oldWidget.navigation != navigation ||
      oldWidget.content != content ||
      oldWidget.buildPage != buildPage;
}
