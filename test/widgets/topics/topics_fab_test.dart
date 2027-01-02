import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/shortcut_binding.dart';
import 'package:fluxdo/providers/shortcut_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/style_decorations.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/keyboard_shortcut_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fluxdo/pages/topics_page.dart' show barVisibilityProvider;
import 'package:fluxdo/widgets/topics/topics_fab.dart';

import '../../helpers/app_icon_finder.dart';

void main() {
  final trigger = find.byKey(const ValueKey('topics-create-menu'));
  final refresh = find.byKey(const ValueKey('topics-refresh'));
  final panel = find.byType(FluxMenuPanel);
  final layers = find.descendant(
    of: panel,
    matching: find.byWidgetPredicate(
      (widget) => widget is FluxSurface && widget.kind == FluxSurfaceKind.panel,
    ),
  );
  final items = find.descendant(
    of: find.byType(FluxFabMenuItems),
    matching: find.byWidgetPredicate((widget) => widget is FluxMenuItem<void>),
  );
  late int createCount;
  late int draftsCount;
  late ProviderContainer container;
  late GlobalKey<NavigatorState> navigatorKey;

  setUp(() async {
    navigatorKey = GlobalKey<NavigatorState>();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    createCount = draftsCount = 0;
    container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
  });
  tearDown(() => container.dispose());

  Future<void> pumpFab(
    WidgetTester tester, {
    bool canCreate = true,
    VoidCallback? onBehind,
    bool isActive = true,
    double textScale = 1,
    bool disableAnimations = false,
    bool reduceMotion = false,
    bool highContrast = false,
    FluxThemeData? theme,
    Size screen = const Size(390, 844),
    double? paneWidth,
    bool settle = true,
    bool mimicTabTicker = false,
  }) async {
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: KeyboardShortcutHandler(
          navigatorKey: navigatorKey,
          child: TranslationProvider(
            child: AppWindow(
              navigatorKey: navigatorKey,
              theme: theme,
              home: MediaQuery(
                data: MediaQueryData(
                  size: screen,
                  padding: const EdgeInsets.only(bottom: 80),
                  viewPadding: const EdgeInsets.only(bottom: 24),
                  textScaler: TextScaler.linear(textScale),
                  disableAnimations: disableAnimations,
                  reduceMotion: reduceMotion,
                  highContrast: highContrast,
                ),
                child: FluxScaffold(
                  body: SizedBox(
                    width: paneWidth ?? screen.width,
                    height: screen.height,
                    child: Stack(
                      children: [
                        Positioned(
                          left: 20,
                          top: 20,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: onBehind,
                            child: const SizedBox(
                              width: 80,
                              height: 50,
                              child: Text('列表'),
                            ),
                          ),
                        ),
                        Positioned(
                          right: 16,
                          bottom: 40,
                          child: TickerMode(
                            enabled: !mimicTabTicker || isActive,
                            child: TopicsFab(
                              canCreate: canCreate,
                              isActive: isActive,
                              onCreateTopic: () => createCount++,
                              onOpenDrafts: () => draftsCount++,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    if (settle) await tester.pumpAndSettle();
  }

  testWidgets('底栏变化不改变主按钮功能，刷新不占用创作区', (tester) async {
    await pumpFab(tester);
    expect(items, findsNothing);
    final barrierCount = find.byType(ModalBarrier).evaluate().length;
    expect(refresh, findsNothing);
    final before = tester.getCenter(trigger);
    container.read(barVisibilityProvider.notifier).state = 0;
    await tester.pumpAndSettle();
    expect(tester.getCenter(trigger).dy - before.dy, 56);
    expect(trigger.hitTestable(), findsNothing);
    container.read(barVisibilityProvider.notifier).state = 1;
    await tester.pumpAndSettle();
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(items, findsNWidgets(2));
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.byType(ModalBarrier), findsNWidgets(barrierCount));
    expect(tester.takeException(), isNull);
  });

  testWidgets('首页单层菜单保持两行图标与入口对齐，分界两侧各触发对应操作', (tester) async {
    await LocaleSettings.setLocale(AppLocale.zh);
    await pumpFab(tester);
    final before = tester.getRect(trigger);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(tester.getRect(trigger), before);
    expect(panel, findsOneWidget);
    final bounds = tester.getRect(panel);
    expect(bounds.right, before.right);
    expect(bounds.bottom, before.top - 8);
    expect(bounds.width, 154);
    expect(layers, findsOneWidget);
    expect(tester.getRect(layers), bounds);
    expect(
      tester.getRect(items.first).top,
      bounds.top + FluxMenuStyle.verticalInset,
    );
    expect(
      tester.getRect(items.last).bottom,
      bounds.bottom - FluxMenuStyle.verticalInset,
    );
    for (final icon in [AppIcons.draft, AppIcons.compose]) {
      expect(tester.getCenter(findAppIcon(icon)).dx, before.center.dx);
    }
    for (final item in items.evaluate()) {
      final rect = tester.getRect(find.byWidget(item.widget));
      expect(rect.height, greaterThanOrEqualTo(48));
      expect(rect.right, bounds.right - FluxMenuStyle.rowInset);
      expect(rect.left, bounds.left + FluxMenuStyle.rowInset);
      expect(rect.bottom, lessThan(before.top));
    }
    final seam = tester.getRect(items.last).topCenter;
    expect(tester.getRect(items.first).bottomCenter, seam);
    await tester.tapAt(seam + const Offset(0, 1));
    await tester.pumpAndSettle();
    expect(createCount, 1);
    expect(items, findsNothing);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.tapAt(seam - const Offset(0, 1));
    await tester.pumpAndSettle();
    expect(draftsCount, 1);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.tap(findAppIcon(AppIcons.draft));
    await tester.pumpAndSettle();
    expect(draftsCount, 2);
    expect(createCount, 1);
  });

  testWidgets('切换明暗墨色主题后，主按钮保留强调色，操作面板沿用菜单主题', (tester) async {
    FluxSurface surface(Finder widget) => tester.widget<FluxSurface>(
      find.descendant(of: widget, matching: find.byType(FluxSurface)).first,
    );

    Color? iconColor(AppIconSpec icon) =>
        IconTheme.of(tester.element(findAppIcon(icon))).color;

    await pumpFab(tester);
    final material = FluxTheme.of(tester.element(trigger)).colorScheme;
    expect(surface(trigger).color, material.primary);
    expect(surface(trigger).shape, isA<FluxEdgeBorder>());
    expect(iconColor(AppIcons.add), material.onPrimary);
    await tester.tap(trigger);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));
    expect(surface(trigger).color, isNot(material.primary));
    expect(surface(trigger).color, isNot(material.surfaceContainerHigh));
    expect(surface(trigger).shape, isA<FluxEdgeBorder>());
    for (var i = 0; i < 6; i++) {
      final background = surface(trigger).color!;
      final icon = iconColor(AppIcons.close)!;
      expect(AdaptiveSurfaceColors.contrast(icon, background), greaterThan(3));
      await tester.pump(const Duration(milliseconds: 12));
    }
    await tester.pumpAndSettle();
    expect(surface(trigger).color, material.surfaceContainerHigh);
    expect(surface(trigger).shape, isA<FluxEdgeBorder>());
    expect(iconColor(AppIcons.close), material.onSurface);
    expect(
      tester.widget<FluxSurface>(layers).color,
      material.surfaceContainerLowest,
    );
    final secondary = FluxTheme.of(tester.element(panel)).colors.secondary;
    expect(iconColor(AppIcons.compose), secondary);
    expect(iconColor(AppIcons.draft), secondary);
    expect(
      find.descendant(of: items, matching: find.byType(FluxSurface)),
      findsNothing,
    );

    const seed = Color(0xff3366cc);
    for (final brightness in Brightness.values) {
      final scheme = buildSeedPalette(seedColor: seed, brightness: brightness);
      final theme = buildAppTheme(
        scheme,
        AppColors.material(brightness),
        const UiShapes(scale: 0.2, max: 3),
        const ThemeState(mode: FluxThemeMode.system, seedColor: seed),
        fullscreenSwipeBack: false,
        pageBackground: false,
        style: const ThemeStyle(controls: ControlStyle.ink, shadows: false),
      );
      await pumpFab(tester, theme: theme);
      expect(surface(trigger).color, scheme.surfaceContainerHigh);
      expect(surface(trigger).elevation, 0);
      expect(iconColor(AppIcons.close), scheme.onSurface);
      expect(tester.widget<FluxSurface>(layers).elevation, 0);
      for (final item in [items.first, items.last]) {
        final text = find.descendant(of: item, matching: find.byType(Text));
        expect(
          DefaultTextStyle.of(tester.element(text)).style.color,
          theme.colors.foreground,
        );
      }
      expect(iconColor(AppIcons.compose), theme.colors.secondary);
      expect(iconColor(AppIcons.draft), theme.colors.secondary);
      await tester.tap(trigger);
      await tester.pumpAndSettle();
      expect(surface(trigger).color, scheme.onSurface);
      expect(iconColor(AppIcons.add), scheme.surface);
      await tester.tap(trigger);
      await tester.pumpAndSettle();
    }
  });

  testWidgets('主按钮收起时恢复主题轮廓，展开后沿用中性色高光', (tester) async {
    FluxSurface face() => tester.widget<FluxSurface>(
      find.descendant(of: trigger, matching: find.byType(FluxSurface)).first,
    );

    const seed = Color(0xff3366cc);
    for (final detail in [DetailStyle.glaze, DetailStyle.overprint]) {
      final theme = buildAppTheme(
        buildSeedPalette(seedColor: seed, brightness: Brightness.light),
        AppColors.material(Brightness.light),
        const UiShapes(scale: 1),
        const ThemeState(mode: FluxThemeMode.system, seedColor: seed),
        fullscreenSwipeBack: false,
        pageBackground: false,
        style: ThemeStyle(detail: detail),
      );
      await pumpFab(tester, theme: theme);
      expect(
        face().shape,
        detail == DetailStyle.glaze
            ? isA<GlazedBorder>()
            : isA<OverprintBorder>(),
      );
      expect(face().color, theme.colors.accent);
      await tester.tap(trigger);
      await tester.pumpAndSettle();
      expect(face().shape, isA<FluxEdgeBorder>());
      expect(face().color, theme.colors.panelHigh);
      await tester.tap(trigger);
      await tester.pumpAndSettle();
      expect(face().shape, theme.floatingActionButtonTheme.shape);
      await pumpFab(tester, theme: theme, highContrast: true);
      expect((face().shape! as OutlinedBorder).side.style, BorderStyle.solid);
    }
  });

  testWidgets('大字号英文菜单按文案撑开，高对比度仍可点击图标激活整行', (tester) async {
    await tester.runAsync(() => LocaleSettings.setLocale(AppLocale.en));
    addTearDown(() => LocaleSettings.setLocale(AppLocale.zh));
    await pumpFab(tester, highContrast: true, textScale: 2);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(find.text('Create Topic'), findsOneWidget);
    expect(tester.getSize(panel).width, greaterThan(154));
    expect(tester.getRect(items.first).bottom, tester.getRect(items.last).top);
    final surface = tester.widget<FluxSurface>(layers);
    expect(surface.shape, isNot(isA<FluxEdgeBorder>()));
    expect(tester.takeException(), isNull);
    await tester.tap(findAppIcon(AppIcons.compose));
    await tester.pumpAndSettle();
    expect(createCount, 1);
    expect(draftsCount, 0);
    expect(items, findsNothing);
  });

  testWidgets('面板从右下角整块揭开，开合不重新排版或移动入口', (tester) async {
    await pumpFab(tester);
    final anchor = tester.getRect(trigger);
    await tester.tap(trigger);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    final bounds = tester.getRect(panel);
    final label = find.descendant(of: items.last, matching: find.byType(Text));
    final labelSize = tester.getSize(label);
    final entering = tester.getRect(items.last);
    expect(items.first.hitTestable(), findsNothing);
    expect(entering.width, greaterThan(0));
    expect(entering.right, lessThanOrEqualTo(anchor.right));
    expect(tester.getRect(items.first).width, closeTo(entering.width, .01));
    await tester.pumpAndSettle();
    final near = tester.getRect(items.last);
    expect(near.width, greaterThan(entering.width));
    expect(near.top, lessThan(entering.top));
    expect(tester.getSize(label), labelSize);
    expect(tester.getRect(panel), bounds);
    expect(tester.getRect(trigger), anchor);
    expect(tester.getSize(trigger), const Size.square(56));
    expect(IconTheme.of(tester.element(findAppIcon(AppIcons.close))).size, 20);

    await tester.tap(trigger);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 70));
    final leaving = tester.getRect(items.last);
    expect(leaving.width, inExclusiveRange(0, near.width));
    expect(leaving.top, greaterThan(near.top));
    expect(tester.getSize(label), labelSize);
    expect(items.hitTestable(), findsNothing);
    await tester.pumpAndSettle();
    expect(items, findsNothing);
    expect(panel, findsNothing);
  });

  testWidgets('外部点击不穿透，ESC 和返回均收起菜单', (tester) async {
    var behind = 0;
    await pumpFab(tester, onBehind: () => behind++);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(30, 30));
    await tester.pumpAndSettle();
    expect(items, findsNothing);
    expect(behind, 0);
    await tester.tapAt(const Offset(30, 30));
    expect(behind, 1);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(items, findsNothing);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    final context = tester.element(trigger);
    await Navigator.of(context).maybePop();
    await tester.pumpAndSettle();
    expect(items, findsNothing);
    expect(trigger, findsOneWidget);
  });

  testWidgets('快速开合不残留菜单，非活跃和卸载时自动清理', (tester) async {
    await pumpFab(tester);
    await tester.tap(trigger);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tap(trigger);
    await tester.pump(const Duration(milliseconds: 30));
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(items, findsNWidgets(2));
    await pumpFab(tester, isActive: false);
    expect(items, findsNothing);
    await pumpFab(tester);
    await tester.tap(trigger);
    await tester.pump(const Duration(milliseconds: 40));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('未登录无悬浮按钮，登录后大字体和减少动画仍可使用菜单', (tester) async {
    await pumpFab(tester, canCreate: false);
    expect(trigger, findsNothing);
    expect(refresh, findsNothing);
    await pumpFab(tester, textScale: 2, disableAnimations: true);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(items, findsNWidgets(2));
    for (final item in items.evaluate()) {
      final rect = tester.getRect(find.byWidget(item.widget));
      expect(rect.left, greaterThanOrEqualTo(16));
      expect(rect.top, greaterThan(0));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('系统减弱动态效果时仍可立即展开菜单并发帖', (tester) async {
    await pumpFab(tester, reduceMotion: true, settle: false);
    expect(find.byType(FluxFabMenuButton), findsOneWidget);
    await tester.tap(trigger);
    await tester.pump();
    expect(items.hitTestable(), findsNWidgets(2));
    await tester.tap(items.last);
    await tester.pump();
    expect(createCount, 1);
    expect(items, findsNothing);
  });

  testWidgets('收起途中失去发帖权限会释放创作浮层', (tester) async {
    await pumpFab(tester);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.tap(trigger);
    await tester.pump(const Duration(milliseconds: 16));
    await pumpFab(tester, canCreate: false);
    expect(items, findsNothing);
    expect(trigger, findsNothing);
    await pumpFab(tester);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(items.hitTestable(), findsNWidgets(2));
    await tester.tap(trigger);
    await tester.pumpAndSettle();
  });
  testWidgets('访客直接卸载不在 dispose 创建 ticker', (tester) async {
    await pumpFab(tester, canCreate: false);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面全局快捷键不会穿透菜单关闭详情或打开话题', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    await pumpFab(tester);
    var detailClosed = 0;
    var topicOpened = 0;
    final registry = container.read(shortcutScopeRegistryProvider.notifier);
    final owner = Object();
    registry.register(
      scope: ShortcutScope.detail,
      owner: owner,
      route: ModalRoute.of(tester.element(trigger)),
      callbacks: {
        ShortcutAction.closeOverlay: () => detailClosed++,
        ShortcutAction.openItem: () => topicOpened++,
      },
    );
    container.read(activePaneProvider.notifier).state = ActivePane.detail;
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(items, findsNothing);
    expect(detailClosed, 0);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    Focus.of(
      tester.element(
        find.text(
          Translations.of(tester.element(trigger)).topicsScreen_createTopic,
        ),
      ),
    ).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(createCount, 1);
    expect(topicOpened, 0);
    expect(items, findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(
      container.read(shortcutSurfaceRegistryProvider).registrations,
      isEmpty,
    );
  });
  double opacity(WidgetTester tester) => tester
      .widget<Opacity>(find.byKey(const ValueKey('fab-appearance-opacity')))
      .opacity;

  double scale(WidgetTester tester) => tester
      .widget<Transform>(find.byKey(const ValueKey('fab-appearance-scale')))
      .transform
      .storage[0];

  testWidgets('入场从中心缩放淡入，活跃切换反向退场且滚动不重播', (tester) async {
    await pumpFab(tester, settle: false);
    expect(opacity(tester), 0);
    expect(scale(tester), 0.2);
    final center = tester.getCenter(trigger);
    await tester.pump(const Duration(milliseconds: 50));
    expect(opacity(tester), inExclusiveRange(0, 1));
    expect(scale(tester), inExclusiveRange(0.2, 1));
    expect(tester.getCenter(trigger), center);
    await tester.pump(const Duration(milliseconds: 90));
    expect(scale(tester), greaterThan(1));
    expect(opacity(tester), lessThanOrEqualTo(1));
    await tester.pumpAndSettle();
    expect(opacity(tester), 1);
    await pumpFab(tester, isActive: false, settle: false);
    expect(trigger.hitTestable(), findsNothing);
    await tester.pump(const Duration(milliseconds: 90));
    expect(opacity(tester), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(trigger, findsNothing);
    await pumpFab(tester, settle: false);
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity(tester), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    container.read(barVisibilityProvider.notifier).state = 0.4;
    await tester.pump();
    expect(opacity(tester), closeTo(0.4, 0.001));
    expect(scale(tester), closeTo(0.4, 0.001));
    container.read(barVisibilityProvider.notifier).state = 1;
    await tester.pump();
    expect(opacity(tester), 1);
  });

  testWidgets('底栏切换禁用 ticker 后快速返回仍重播入场', (tester) async {
    await pumpFab(tester, mimicTabTicker: true);
    await pumpFab(tester, isActive: false, mimicTabTicker: true, settle: false);
    await tester.pump(const Duration(milliseconds: 20));
    await pumpFab(tester, mimicTabTicker: true, settle: false);
    expect(opacity(tester), lessThan(1));
    await tester.pump(const Duration(milliseconds: 100));
    expect(opacity(tester), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(opacity(tester), 1);
  });

  testWidgets('滚动隐藏立即清理菜单，恢复时只显示刷新和创作按钮', (tester) async {
    await container
        .read(preferencesProvider.notifier)
        .setHomeRefreshButton(true);
    await pumpFab(tester);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    container.read(barVisibilityProvider.notifier).state = 0.7;
    await tester.pumpAndSettle();
    expect(items, findsNothing);
    expect(trigger.hitTestable(), findsNothing);
    expect(
      container.read(shortcutSurfaceRegistryProvider).registrations,
      isEmpty,
    );
    container.read(barVisibilityProvider.notifier).state = 0;
    await tester.pump();
    expect(opacity(tester), 0);
    container.read(barVisibilityProvider.notifier).state = 1;
    await tester.pump();
    expect(trigger.hitTestable(), findsOneWidget);
    expect(refresh.hitTestable(), findsOneWidget);
    expect(items, findsNothing);
  });

  testWidgets('关闭滚动隐藏时与底栏同样恒显，宽屏不跟随不存在的底栏', (tester) async {
    await pumpFab(tester);
    await container
        .read(preferencesProvider.notifier)
        .setHideBarOnScroll(false);
    container.read(barVisibilityProvider.notifier).state = 0.4;
    await tester.pump();
    expect(opacity(tester), 1);
    container.read(barVisibilityProvider.notifier).state = 0;
    await tester.pump();
    expect(opacity(tester), 0);
    await pumpFab(tester, screen: const Size(1000, 800));
    expect(opacity(tester), 1);
  });

  testWidgets('访客和登录用户使用同一中性刷新按钮，展开创作面板时刷新让位', (tester) async {
    await container
        .read(preferencesProvider.notifier)
        .setHomeRefreshButton(true);
    await pumpFab(tester, canCreate: false);
    expect(refresh.hitTestable(), findsOneWidget);
    expect(trigger, findsNothing);
    final upper = find.descendant(
      of: refresh,
      matching: find.byType(FluxSurface),
    );
    final neutral = FluxTheme.of(tester.element(refresh)).colors.panelHigh;
    expect(tester.widget<FluxSurface>(upper).color, neutral);
    expect(tester.getSize(upper), const Size.square(44));
    await pumpFab(tester);
    final anchor = tester.getRect(trigger);
    final hot = tester.getRect(refresh);
    expect(hot.size, const Size.square(48));
    expect(hot.bottom, anchor.top - 8);
    expect(hot.center.dx, anchor.center.dx);
    expect(tester.getSize(upper), const Size.square(44));
    expect(tester.getRect(upper).bottom, anchor.top - 10);
    expect(tester.widget<FluxSurface>(upper).color, neutral);
    expect(tester.widget<FluxSurface>(upper).shape, isA<FluxEdgeBorder>());
    await tester.tap(trigger);
    await tester.pump();
    expect(refresh.hitTestable(), findsNothing);
    await tester.pumpAndSettle();
    expect(items, findsNWidgets(2));
    expect(refresh, findsNothing);
    expect(tester.getRect(panel).bottom, anchor.top - 8);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(tester.getRect(refresh), hot);
    await container
        .read(preferencesProvider.notifier)
        .setHomeRefreshButton(false);
    await tester.pumpAndSettle();
    expect(refresh, findsNothing);
    expect(tester.getRect(trigger), anchor);
  });

  testWidgets('减少动画直接显示与隐藏，不播放缩放', (tester) async {
    await pumpFab(tester, disableAnimations: true, settle: false);
    expect(opacity(tester), 1);
    expect(scale(tester), 1);
    await pumpFab(
      tester,
      disableAnimations: true,
      isActive: false,
      settle: false,
    );
    expect(trigger, findsNothing);
    await pumpFab(tester, disableAnimations: true, settle: false);
    expect(opacity(tester), 1);
    await tester.tap(trigger);
    await tester.pump();
    expect(items.hitTestable(), findsNWidgets(2));
    await tester.tap(trigger);
    await tester.pump();
    expect(items, findsNothing);
  });

  testWidgets('push 覆盖时退场，pop 回列表时重新入场', (tester) async {
    await pumpFab(tester);
    navigatorKey.currentState!.push(
      InteractionPageRoute<void>(
        builder: (_) => const FluxScaffold(body: Text('详情')),
      ),
    );
    await tester.pumpAndSettle();
    expect(trigger.hitTestable(), findsNothing);
    navigatorKey.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(opacity(tester), inExclusiveRange(0, 1));
    await tester.pumpAndSettle();
    expect(opacity(tester), 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('窄 master 与横屏大字体菜单不越界且可以滚动', (tester) async {
    await pumpFab(
      tester,
      screen: const Size(1000, 390),
      paneWidth: 240,
      textScale: 2,
    );
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    final scroll = find.byType(SingleChildScrollView);
    final rect = tester.getRect(scroll);
    expect(rect.left, greaterThanOrEqualTo(16));
    expect(rect.right, lessThanOrEqualTo(224));
    expect(rect.top, greaterThanOrEqualTo(16));
    await tester.drag(scroll, const Offset(0, 150));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
