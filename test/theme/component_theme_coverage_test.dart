import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/app_localizations.dart';
import 'package:fluxdo/providers/message_bus/models.dart';
import 'package:fluxdo/providers/message_bus/notification_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/shape_presets.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';
import 'package:fluxdo/widgets/common/notification_icon_button.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../helpers/app_icon_finder.dart';

ThemeData _theme(ShapePreset preset, Brightness brightness) => buildAppTheme(
  ColorScheme.fromSeed(seedColor: Colors.teal, brightness: brightness),
  AppColors.material(brightness),
  preset.shapes,
  ThemeState(mode: ThemeMode.light, seedColor: Colors.teal),
  fullscreenSwipeBack: false,
  pageBackground: false,
);

BorderRadius _radius(ShapeBorder? shape) =>
    (shape! as RoundedSuperellipseBorder).borderRadius.resolve(
      TextDirection.ltr,
    );

class _NotificationCounts extends NotificationCountNotifier {
  @override
  NotificationCountState build() => const NotificationCountState(allUnread: 3);
}

void main() {
  testWidgets('顶栏返回按钮使用自绘图标并保留返回操作', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: _theme(ShapePreset.standard, Brightness.light),
        builder: (context, child) => AppThemeBridge(child: child!),
        home: Scaffold(
          appBar: AppBar(leading: BackButton(onPressed: () => taps++)),
          body: FluxAppBar(
            leading: BackButton(onPressed: () => taps++),
            title: const Text('设置'),
          ),
        ),
      ),
    );
    final back = find.descendant(
      of: find.byType(BackButton),
      matching: findAppIcon(AppIcons.back),
    );
    expect(back, findsNWidgets(2));
    await tester.tap(back.first);
    await tester.tap(back.last);
    expect(taps, 2);
  });

  testWidgets('首页、AppBar 和侧栏的通知图标继承相同字形，保留区域颜色和徽标', (tester) async {
    const appBarButton = NotificationIconButton();
    const homeButton = NotificationIconButton(compact: true);
    const sidebarButton = NotificationIconButton(key: ValueKey('sidebar'));
    for (final brightness in Brightness.values) {
      final theme = _theme(ShapePreset.standard, brightness);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            notificationCountStateProvider.overrideWith(
              _NotificationCounts.new,
            ),
          ],
          child: TranslationProvider(
            child: MaterialApp(
              theme: theme,
              builder: (context, child) => AppThemeBridge(child: child!),
              home: Scaffold(
                appBar: AppBar(actions: const [appBarButton]),
                body: const Column(
                  children: [
                    TopBarIconScope(child: homeButton),
                    sidebarButton,
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final (button, color) in [
        (appBarButton, theme.colorScheme.primary),
        (homeButton, theme.colorScheme.primary),
        (sidebarButton, theme.colorScheme.onSurfaceVariant),
      ]) {
        final bell = find.descendant(
          of: find.byWidget(button),
          matching: findAppIcon(AppIcons.notification),
        );
        final icon = tester.widget<AppIcon>(bell);
        final inherited = IconTheme.of(tester.element(bell));
        expect(icon.color ?? inherited.color, color);
        expect(icon.size ?? inherited.size, 24);
        expect(icon.fill ?? inherited.fill, 0);
        expect(
          tester.getSize(
            find.descendant(of: bell, matching: find.byType(CustomPaint)),
          ),
          const Size.square(24),
        );
      }
      expect(find.text('3'), findsNWidgets(3));
    }
  });
  for (final preset in ShapePreset.values) {
    for (final brightness in Brightness.values) {
      for (final glass in [true, false]) {
        testWidgets('列表、玻璃、骨架、按钮组和导航跟随 $preset / $brightness / glass=$glass', (
          tester,
        ) async {
          final theme = _theme(preset, brightness);
          // 有意不更新全局 current，验证局部 Theme 和预览也能正确换角。
          final oldShapes = UiShapes.current;
          UiShapes.current = UiShapes.standard;
          addTearDown(() => UiShapes.current = oldShapes);
          await tester.pumpWidget(
            MaterialApp(
              theme: theme,
              home: GlassSettingsScope(
                settings: GlassSettings(
                  enabled: glass,
                  level: GlassEffectLevel.basic,
                ),
                child: Scaffold(
                  appBar: AppBar(
                    actions: [
                      IconButton(
                        onPressed: () {},
                        icon: const Icon(Icons.search),
                      ),
                    ],
                  ),
                  body: Column(
                    children: [
                      const SegmentedCardGroup(
                        children: [
                          ListTile(
                            leading: Icon(Icons.folder),
                            title: Text('first'),
                          ),
                          ListTile(title: Text('last')),
                        ],
                      ),
                      const SizedBox(
                        width: 200,
                        height: 48,
                        child: GlassSurfaceFrame(
                          radius: 24,
                          child: SizedBox.expand(),
                        ),
                      ),
                      const SkeletonBox(
                        width: 120,
                        height: 32,
                        borderRadius: 12,
                      ),
                      M3eButtonGroup<int>(
                        selected: 0,
                        items: const [
                          M3eButtonGroupItem(value: 0, label: Text('one')),
                          M3eButtonGroupItem(value: 1, label: Text('two')),
                        ],
                        onSelected: (_) {},
                      ),
                    ],
                  ),
                  bottomNavigationBar: M3eNavigationBar(
                    selectedIndex: 0,
                    onDestinationSelected: (_) {},
                    destinations: const [
                      NavigationDestination(
                        icon: Icon(Icons.home),
                        label: 'home',
                      ),
                      NavigationDestination(
                        icon: Icon(Icons.person),
                        label: 'user',
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final shapes = preset.shapes;
          final rows = tester
              .widgetList<Material>(
                find.descendant(
                  of: find.byType(SegmentedCardItem),
                  matching: find.byType(Material),
                ),
              )
              .toList();
          expect(_radius(rows.first.shape).topLeft, shapes.radius(20));
          expect(_radius(rows.first.shape).bottomLeft, shapes.radius(5));
          expect(_radius(rows.last.shape).bottomLeft, shapes.radius(20));
          final surface = tester.widget<GlassSurface>(
            find.byType(GlassSurface),
          );
          expect(_radius(surface.shape), shapes.borderRadius(24));
          expect(surface.fallbackBorderRadius, shapes.resolve(24));
          final clip = tester.widget<ClipRSuperellipse>(
            find
                .descendant(
                  of: find.byType(GlassSurfaceFrame),
                  matching: find.byType(ClipRSuperellipse),
                )
                .first,
          );
          expect(clip.borderRadius, shapes.borderRadius(24));
          final skeleton = tester.widget<Container>(
            find.descendant(
              of: find.byType(SkeletonBox),
              matching: find.byType(Container),
            ),
          );
          expect(
            _radius((skeleton.decoration as ShapeDecoration).shape),
            shapes.borderRadius(12),
          );
          final group = tester
              .widgetList<Material>(
                find.descendant(
                  of: find.byType(M3eButtonGroup<int>),
                  matching: find.byType(Material),
                ),
              )
              .toList();
          expect(_radius(group.first.shape).topLeft, shapes.radius(24));
          expect(_radius(group.last.shape).topLeft, shapes.radius(8));
          final indicator = tester
              .widgetList<Container>(
                find.descendant(
                  of: find.byType(M3eNavigationBar),
                  matching: find.byType(Container),
                ),
              )
              .where((c) => c.decoration is ShapeDecoration)
              .first;
          expect(
            _radius((indicator.decoration as ShapeDecoration).shape),
            shapes.borderRadius(9999),
          );
          expect(
            IconTheme.of(tester.element(find.byIcon(Icons.search))).color,
            theme.colorScheme.primary,
          );
          expect(
            IconTheme.of(tester.element(find.byIcon(Icons.folder))).color,
            theme.colorScheme.primary,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  test('已构建主题的按钮状态不被其他主题的全局圆角污染', () {
    final standard = _theme(ShapePreset.standard, Brightness.light);
    final sharp = _theme(ShapePreset.sharp, Brightness.dark);
    for (final states in [
      <WidgetState>{},
      {WidgetState.pressed},
      {WidgetState.selected},
    ]) {
      expect(
        _radius(sharp.iconButtonTheme.style!.shape!.resolve(states)).topLeft.x,
        lessThanOrEqualTo(3),
      );
      expect(
        _radius(standard.iconButtonTheme.style!.shape!.resolve(states))
            .topLeft
            .x,
        greaterThan(3),
      );
    }
  });
}
