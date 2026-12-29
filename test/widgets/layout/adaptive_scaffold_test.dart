import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fluxdo/pages/topics_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/category_provider.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/widgets/layout/adaptive_navigation.dart';
import 'package:fluxdo/widgets/layout/adaptive_scaffold.dart';
import 'package:fluxdo/modules/mini_apps/home_mini_apps_layer.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/widgets/layout/master_detail_layout.dart';
import 'package:fluxdo/widgets/topics/topics_fab.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => PlatformUtils.debugDesktopOverride = false);
  tearDown(() => PlatformUtils.debugDesktopOverride = null);

  for (final floating in [false, true]) {
    testWidgets('手机底栏将内容和 FAB 的避让高度传入主面板 floating=$floating', (tester) async {
      await tester.binding.setSurfaceSize(const Size(375, 815));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({
        'pref_bottom_nav_floating': floating,
        'pref_bottom_nav_label_mode': FluxNavigationLabelMode.never.name,
        'pref_hide_bar_on_scroll': true,
        'pref_home_refresh_button': true,
      });
      final prefs = await SharedPreferences.getInstance();
      final container = ProviderContainer(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      );
      addTearDown(container.dispose);
      MediaQueryData? contentMedia;
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: TranslationProvider(
            child: AppWindow(
              home: MediaQuery(
                data: const MediaQueryData(
                  size: Size(375, 815),
                  padding: EdgeInsets.only(bottom: 24),
                  viewPadding: EdgeInsets.only(bottom: 24),
                ),
                child: AdaptiveScaffold(
                  selectedIndex: 0,
                  onDestinationSelected: (_) {},
                  destinations: const [
                    AdaptiveDestination(
                      id: 'home',
                      icon: Icon(Symbols.home),
                      selectedIcon: Icon(Symbols.home),
                      label: '首页',
                    ),
                    AdaptiveDestination(
                      id: 'chat',
                      icon: Icon(Symbols.chat),
                      selectedIcon: Icon(Symbols.chat),
                      label: '聊天',
                    ),
                  ],
                  body: MasterDetailLayout(
                    master: Builder(
                      builder: (context) {
                        contentMedia = MediaQuery.of(context);
                        return const SizedBox.expand();
                      },
                    ),
                    masterFloatingActionButton: TopicsFab(
                      canCreate: true,
                      isActive: true,
                      onCreateTopic: () {},
                      onOpenDrafts: () {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final bar = tester.getRect(find.byType(AdaptiveBottomNavigation));
      final fab = find.byKey(const ValueKey('topics-create-menu'));
      final refresh = find.byKey(const ValueKey('topics-refresh'));
      final button = tester.getRect(fab);
      final refreshButton = tester.getRect(refresh.hitTestable());
      expect(contentMedia!.padding.bottom, closeTo(bar.height, 1));
      expect(button.bottom, closeTo(bar.top - FluxSpacing.medium, .01));
      if (floating) {
        final pill = tester.getRect(
          find
              .descendant(
                of: find.byType(AdaptiveBottomNavigation),
                matching: find.byType(ClipRSuperellipse),
              )
              .first,
        );
        expect(pill.center.dx, closeTo(375 / 2, .01));
      }
      await tester.tapAt(button.bottomCenter - const Offset(0, 3));
      await tester.pumpAndSettle();
      expect(find.byType(FluxFabMenuItems), findsOneWidget);
      await tester.tap(fab);
      await tester.pumpAndSettle();
      final bodyHeight = tester
          .getSize(find.byKey(const ValueKey('master-pane')))
          .height;
      container.read(barVisibilityProvider.notifier).state = 0;
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.byType(AdaptiveBottomNavigation)).dy,
        greaterThanOrEqualTo(815),
      );
      expect(fab.hitTestable(), findsNothing);
      expect(refresh.hitTestable(), findsNothing);
      expect(
        tester.getSize(find.byKey(const ValueKey('master-pane'))).height,
        bodyHeight,
      );
      container.read(barVisibilityProvider.notifier).state = 1;
      await tester.pumpAndSettle();
      expect(tester.getRect(find.byType(AdaptiveBottomNavigation)), bar);
      expect(tester.getRect(fab.hitTestable()), button);
      expect(tester.getRect(refresh.hitTestable()), refreshButton);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final floating in [false, true]) {
    for (final highContrast in [false, true]) {
      testWidgets(
        '描边主题仅在贴底实色时显示分隔线 floating=$floating highContrast=$highContrast',
        (tester) async {
          await tester.binding.setSurfaceSize(const Size(375, 815));
          addTearDown(() => tester.binding.setSurfaceSize(null));
          SharedPreferences.setMockInitialValues({
            'pref_bottom_nav_floating': floating,
          });
          final prefs = await SharedPreferences.getInstance();
          final container = ProviderContainer(
            overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          );
          addTearDown(container.dispose);
          await tester.pumpWidget(
            UncontrolledProviderScope(
              container: container,
              child: TranslationProvider(
                child: AppWindow(
                  theme: FluxThemeData.standard(
                    extensions: const [
                      ThemeStyle(surfaces: SurfaceStyle.outlined),
                    ],
                  ),
                  home: MediaQuery(
                    data: MediaQueryData(
                      size: const Size(375, 815),
                      highContrast: highContrast,
                    ),
                    child: AdaptiveScaffold(
                      selectedIndex: 0,
                      onDestinationSelected: (_) {},
                      destinations: const [
                        AdaptiveDestination(
                          id: 'home',
                          icon: Icon(Symbols.home),
                          selectedIcon: Icon(Symbols.home),
                          label: '首页',
                        ),
                        AdaptiveDestination(
                          id: 'chat',
                          icon: Icon(Symbols.chat),
                          selectedIcon: Icon(Symbols.chat),
                          label: '聊天',
                        ),
                      ],
                      body: const SizedBox.expand(),
                    ),
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final edges = tester
              .widgetList<DecoratedBox>(
                find.ancestor(
                  of: find.byType(AdaptiveBottomNavigation),
                  matching: find.byType(DecoratedBox),
                ),
              )
              .where(
                (box) =>
                    box.decoration is BoxDecoration &&
                    (box.decoration as BoxDecoration).border is Border &&
                    ((box.decoration as BoxDecoration).border! as Border).top !=
                        BorderSide.none,
              );
          expect(edges, !floating && highContrast ? hasLength(1) : isEmpty);
          final blur = find.descendant(
            of: find.byType(AdaptiveBottomNavigation),
            matching: find.byType(BackdropFilter),
          );
          expect(blur, highContrast ? findsNothing : findsOneWidget);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets('桌面窄窗口保留侧栏和广场入口，不挂移动端下拉层或底栏', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({
      'pref_mini_app_pull_enabled': true,
    });
    final prefs = await SharedPreferences.getInstance();
    var selected = -1;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          categoriesProvider.overrideWith((_) async => []),
        ],
        child: AppWindow(
          home: AdaptiveScaffold(
            selectedIndex: 0,
            onDestinationSelected: (index) => selected = index,
            destinations: const [
              AdaptiveDestination(
                id: 'home',
                icon: Icon(Symbols.home),
                selectedIcon: Icon(Symbols.home),
                label: '首页',
              ),
              AdaptiveDestination(
                id: 'mini_apps',
                icon: Icon(Symbols.apps),
                selectedIcon: Icon(Symbols.apps),
                label: '应用广场',
              ),
              AdaptiveDestination(
                id: 'profile',
                icon: Icon(Symbols.person),
                selectedIcon: Icon(Symbols.person),
                label: '我的',
              ),
            ],
            body: const Text('主内容区'),
          ),
        ),
      ),
    );
    expect(find.byType(HomeMiniAppsLayer), findsNothing);
    expect(find.byType(AdaptiveBottomNavigation), findsNothing);
    expect(find.byType(AdaptiveNavigationRail), findsOneWidget);
    await tester.tap(find.byTooltip('应用广场'));
    expect(selected, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('手机端 barVisibility 为 0 时将底部导航栏平移出屏', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(390, 844));

    SharedPreferences.setMockInitialValues({'pref_hide_bar_on_scroll': true});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    container.read(barVisibilityProvider.notifier).state = 0;

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: AppWindow(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(390, 844)),
            child: AdaptiveScaffold(
              selectedIndex: 1,
              onDestinationSelected: (_) {},
              destinations: const [
                AdaptiveDestination(
                  id: 'home',
                  icon: Icon(Symbols.home),
                  selectedIcon: Icon(Symbols.home),
                  label: '首页',
                ),
                AdaptiveDestination(
                  id: 'bookmarks',
                  icon: Icon(Symbols.bookmark_rounded),
                  selectedIcon: Icon(Symbols.bookmark_rounded),
                  label: '书签',
                ),
              ],
              body: const SizedBox.expand(child: Text('body')),
            ),
          ),
        ),
      ),
    );

    final bar = find.byType(FluxNavigationBar);
    expect(bar, findsOneWidget);
    expect(
      tester.getTopLeft(bar).dy,
      greaterThanOrEqualTo(844 + FluxShadow.floating.outset),
    );

    container.read(barVisibilityProvider.notifier).state = 1;
    await tester.pumpAndSettle();

    expect(tester.getBottomRight(bar).dy, closeTo(844, 0.01));
  });

  testWidgets('横屏二级平行视界隐藏全局侧栏', (tester) async {
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(1400, 900));

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: AppWindow(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(1400, 900)),
            child: AdaptiveScaffold(
              selectedIndex: 0,
              onDestinationSelected: (_) {},
              hideNavigationRail: true,
              destinations: const [
                AdaptiveDestination(
                  id: 'home',
                  icon: Icon(Symbols.home),
                  selectedIcon: Icon(Symbols.home),
                  label: '首页',
                ),
                AdaptiveDestination(
                  id: 'messages',
                  icon: Icon(Symbols.mail_outline),
                  selectedIcon: Icon(Symbols.mail),
                  label: '私信',
                ),
              ],
              body: const SizedBox.expand(child: Text('平行视界内容')),
            ),
          ),
        ),
      ),
    );

    expect(find.byType(AdaptiveNavigationRail), findsNothing);
    expect(find.byType(FluxNavigationBar), findsNothing);
    expect(find.text('平行视界内容'), findsOneWidget);
  });
}
