import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/settings_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:fluxdo/widgets/esc_fallback_observer.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _TestPopupRoute extends PopupRoute<void> {
  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => 'test-popup';

  @override
  Duration get transitionDuration => Duration.zero;

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return const SizedBox.shrink();
  }
}

class _NestedNavigatorHost extends StatefulWidget {
  const _NestedNavigatorHost({
    super.key,
    required this.nestedObserver,
    required this.nestedNavKey,
  });

  final EscFallbackObserver nestedObserver;
  final GlobalKey<NavigatorState> nestedNavKey;

  @override
  State<_NestedNavigatorHost> createState() => _NestedNavigatorHostState();
}

class _NestedNavigatorHostState extends State<_NestedNavigatorHost> {
  bool showNested = true;

  void hideNested() => setState(() => showNested = false);

  @override
  Widget build(BuildContext context) {
    if (!showNested) {
      return const FluxScaffold(body: Text('host-only'));
    }
    return FluxScaffold(
      body: Navigator(
        key: widget.nestedNavKey,
        observers: [widget.nestedObserver],
        onGenerateRoute: (_) => InteractionPageRoute(
          builder: (_) => const FluxScaffold(body: Text('nested-root')),
        ),
      ),
    );
  }
}

void main() {
  setUp(() {
    EscFallbackObserver.debugClearForTest();
  });

  tearDown(() {
    EscFallbackObserver.debugClearForTest();
  });

  testWidgets('嵌套 Navigator 卸载不触发 didPop 时，pruneInactive 与 resolve 清理死路由', (
    tester,
  ) async {
    final nestedObserver = EscFallbackObserver();
    final nestedNavKey = GlobalKey<NavigatorState>();
    final hostKey = GlobalKey<_NestedNavigatorHostState>();

    await tester.pumpWidget(
      AppWindow(
        home: _NestedNavigatorHost(
          key: hostKey,
          nestedObserver: nestedObserver,
          nestedNavKey: nestedNavKey,
        ),
      ),
    );
    await tester.pumpAndSettle();

    final nestedNav = nestedNavKey.currentState!;
    final pageRoute = InteractionPageRoute<void>(
      builder: (_) => const FluxScaffold(body: Text('nested-child')),
    );
    final popupRoute = _TestPopupRoute();
    nestedNav.push(pageRoute);
    nestedNav.push(popupRoute);
    await tester.pumpAndSettle();

    expect(EscFallbackObserver.debugRegistryLength, 1);
    expect(EscFallbackObserver.debugPopupRegistryLength, 1);
    expect(EscFallbackObserver.resolveCurrentPopup()?.route, same(popupRoute));

    // 宿主直接卸载嵌套 Navigator（走 _forcedDisposeAllRouteEntries，不触发 didPop）
    hostKey.currentState!.hideNested();
    await tester.pumpAndSettle();

    // 卸载后在调用 resolveCurrent / resolveCurrentPopup 时自动兜底清零
    expect(EscFallbackObserver.resolveCurrent(), isNull);
    expect(EscFallbackObserver.resolveCurrentPopup(), isNull);
    expect(EscFallbackObserver.debugRegistryLength, 0);
    expect(EscFallbackObserver.debugPopupRegistryLength, 0);
  });

  testWidgets('removeAllForNavigator 与 observer.detach 只清理目标 Navigator 条目', (
    tester,
  ) async {
    final rootObserver = EscFallbackObserver();
    final nestedObserver = EscFallbackObserver();
    final rootNavKey = GlobalKey<NavigatorState>();
    final nestedNavKey = GlobalKey<NavigatorState>();

    await tester.pumpWidget(
      AppWindow(
        navigatorKey: rootNavKey,
        navigatorObservers: [rootObserver],
        home: const FluxScaffold(body: Text('root')),
      ),
    );
    await tester.pumpAndSettle();

    final hostPageRoute = InteractionPageRoute<void>(
      builder: (_) => FluxScaffold(
        body: Navigator(
          key: nestedNavKey,
          observers: [nestedObserver],
          onGenerateRoute: (_) => InteractionPageRoute(
            builder: (_) => const FluxScaffold(body: Text('nested-root')),
          ),
        ),
      ),
    );
    rootNavKey.currentState!.push(hostPageRoute);
    await tester.pumpAndSettle();

    final nestedChildRoute = InteractionPageRoute<void>(
      builder: (_) => const FluxScaffold(body: Text('nested-child')),
    );
    nestedNavKey.currentState!.push(nestedChildRoute);
    await tester.pumpAndSettle();

    expect(EscFallbackObserver.debugRegistryLength, 2);
    expect(EscFallbackObserver.resolveCurrent()?.route, same(nestedChildRoute));

    // 仅清理嵌套观察者，根栈上的 hostPageRoute 必须完好保留
    nestedObserver.detach();
    expect(EscFallbackObserver.debugRegistryLength, 1);
    expect(EscFallbackObserver.resolveCurrent()?.route, same(hostPageRoute));

    // removeAllForNavigator 按 NavigatorState 精确清理
    EscFallbackObserver.removeAllForNavigator(rootNavKey.currentState);
    expect(EscFallbackObserver.debugRegistryLength, 0);
    expect(EscFallbackObserver.resolveCurrent(), isNull);
  });

  testWidgets('SettingsPage 复用同一 EscFallbackObserver，宽窄屏切换与 dispose 均不滞留路由', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1200, 800);
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({'pref_dialog_blur': false});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    const seed = Color(0xFFB9532F);
    final theme = buildAppTheme(
      buildSeedPalette(seedColor: seed, brightness: Brightness.light),
      AppColors.material(Brightness.light),
      UiShapes.standard,
      const ThemeState(mode: FluxThemeMode.light, seedColor: seed),
      fullscreenSwipeBack: false,
      pageBackground: false,
      pageTransitionStyle: PageTransitionStyle.none,
      predictiveBackMode: PredictiveBackMode.off,
    );

    Widget buildHost({required bool parentActive}) => UncontrolledProviderScope(
      container: container,
      child: TranslationProvider(
        child: AppWindow(
          theme: theme,
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: SettingsPage(
            embeddedMode: true,
            parentActive: parentActive,
          ),
        ),
      ),
    );

    Future<void> pumpFrames() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
    }

    await tester.pumpWidget(buildHost(parentActive: true));
    await pumpFrames();

    final detailNavFinder = find.descendant(
      of: find.byType(SettingsPage),
      matching: find.byType(Navigator),
    );
    expect(detailNavFinder, findsOneWidget);

    final observerBefore = tester
        .widget<Navigator>(detailNavFinder)
        .observers
        .whereType<EscFallbackObserver>()
        .single;

    // 触发 SettingsPage rebuild，observer 必须复用同一 State 字段实例
    await tester.pumpWidget(buildHost(parentActive: false));
    await pumpFrames();

    final observerAfter = tester
        .widget<Navigator>(detailNavFinder)
        .observers
        .whereType<EscFallbackObserver>()
        .single;
    expect(observerAfter, same(observerBefore));

    // 宽屏内栏 push 子页并验证 ESC 兜底指向它
    final subRoute1 = InteractionPageRoute<void>(
      builder: (_) => const FluxScaffold(body: Text('detail-1')),
    );
    tester.state<NavigatorState>(detailNavFinder).push(subRoute1);
    await pumpFrames();
    expect(EscFallbackObserver.debugRegistryLength, 1);
    expect(EscFallbackObserver.resolveCurrent()?.route, same(subRoute1));

    // 切换到窄屏：嵌套 Navigator 卸载，登记条目立刻清理
    tester.view.physicalSize = const Size(500, 800);
    await pumpFrames();
    expect(detailNavFinder, findsNothing);
    expect(EscFallbackObserver.debugRegistryLength, 0);
    expect(EscFallbackObserver.resolveCurrent(), isNull);

    // 切回宽屏并再次 push 子页：ESC 兜底语义完好恢复
    tester.view.physicalSize = const Size(1200, 800);
    await pumpFrames();
    expect(detailNavFinder, findsOneWidget);

    final subRoute2 = InteractionPageRoute<void>(
      builder: (_) => const FluxScaffold(body: Text('detail-2')),
    );
    tester.state<NavigatorState>(detailNavFinder).push(subRoute2);
    await pumpFrames();
    expect(EscFallbackObserver.debugRegistryLength, 1);
    expect(EscFallbackObserver.resolveCurrent()?.route, same(subRoute2));

    // 销毁整页 SettingsPage：State.dispose 清理全部嵌套条目
    await tester.pumpWidget(const SizedBox.shrink());
    await pumpFrames();
    expect(EscFallbackObserver.debugRegistryLength, 0);
    expect(EscFallbackObserver.resolveCurrent(), isNull);
  });
}
