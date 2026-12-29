import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo/theme/seed_palette.dart';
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

import '../helpers/app_icon_finder.dart';
import '../helpers/button_group_finder.dart';

FluxThemeData _theme(ShapePreset preset, Brightness brightness) =>
    buildAppTheme(
      buildSeedPalette(seedColor: FluxSwatches.teal, brightness: brightness),
      AppColors.material(brightness),
      preset.shapes,
      ThemeState(mode: FluxThemeMode.light, seedColor: FluxSwatches.teal),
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
  testWidgets('联排按钮在明暗主题切换选项时，文字与图标不淡入底色', (tester) async {
    for (final brightness in Brightness.values) {
      final selected = ValueNotifier<int>(0);
      addTearDown(selected.dispose);
      await tester.pumpWidget(
        AppWindow(
          key: ValueKey(brightness),
          theme: _theme(ShapePreset.standard, brightness),
          home: Center(
            child: ValueListenableBuilder<int>(
              valueListenable: selected,
              builder: (_, value, _) => FluxButtonGroup<int>.connected(
                minTargetHeight: 0,
                selected: value,
                onSelected: (next) => selected.value = next,
                items: [
                  for (var i = 0; i < 2; i++)
                    FluxButtonGroupItem(
                      value: i,
                      label: Text('选项$i'),
                      icon: SizedBox.square(
                        key: ValueKey('icon-$i'),
                        dimension: 18,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      final surfaces = buttonGroupSurfaces(find.byType(FluxButtonGroup<int>));
      await tester.tap(find.text('选项1'));
      await tester.pump();
      for (var frame = 0; frame <= 16; frame++) {
        for (var i = 0; i < 2; i++) {
          final label = tester.element(find.text('选项$i'));
          final ink = DefaultTextStyle.of(label).style.color!;
          final fill = buttonGroupDecoration(tester, surfaces.at(i)).color!;
          final icon = tester.element(find.byKey(ValueKey('icon-$i')));
          expect(IconTheme.of(icon).color, ink);
          expect(
            AdaptiveSurfaceColors.contrast(ink, fill),
            greaterThanOrEqualTo(3),
            reason: '$brightness 第 $frame 帧，选项 $i',
          );
        }
        await tester.pump(const Duration(milliseconds: 15));
      }
      await tester.pumpAndSettle();
    }
  });

  testWidgets('顶栏返回按钮使用自绘图标并保留返回操作', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      AppWindow(
        theme: _theme(ShapePreset.standard, Brightness.light),
        builder: (context, child) => AppThemeBridge(child: child!),
        home: FluxScaffold(
          appBar: FluxPageBar(leading: AppBackButton(onPressed: () => taps++)),
          body: FluxAppBar(
            leading: AppBackButton(onPressed: () => taps++),
            title: const Text('设置'),
          ),
        ),
      ),
    );
    final back = find.descendant(
      of: find.byType(AppBackButton),
      matching: findAppIcon(AppIcons.back),
    );
    expect(back, findsNWidgets(2));
    await tester.tap(back.first);
    await tester.tap(back.last);
    expect(taps, 2);
  });

  testWidgets('首页、AppBar 和侧栏的通知图标继承相同字形，保留区域颜色和徽标', (tester) async {
    const appBarButton = NotificationIconButton();
    const homeButton = NotificationIconButton(key: ValueKey('home'));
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
            child: AppWindow(
              theme: theme,
              builder: (context, child) => AppThemeBridge(child: child!),
              home: FluxScaffold(
                appBar: FluxPageBar(actions: const [appBarButton]),
                body: const Column(
                  children: [
                    FluxPageBar(
                      primary: false,
                      centerTitle: false,
                      actions: [homeButton],
                    ),
                    sidebarButton,
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      for (final (button, color, size) in [
        (appBarButton, theme.colorScheme.primary, 22.0),
        (homeButton, theme.colorScheme.primary, 22.0),
        (sidebarButton, theme.colorScheme.onSurfaceVariant, 24.0),
      ]) {
        final bell = find.descendant(
          of: find.byWidget(button),
          matching: findAppIcon(AppIcons.notification),
        );
        final icon = tester.widget<AppIcon>(bell);
        final inherited = IconTheme.of(tester.element(bell));
        expect(icon.color ?? inherited.color, color);
        expect(icon.size ?? inherited.size, size);
        expect(icon.fill ?? inherited.fill, 0);
        expect(
          tester.getSize(
            find.descendant(of: bell, matching: find.byType(CustomPaint)),
          ),
          Size.square(size),
        );
      }
      expect(find.text('3'), findsNWidgets(3));
    }
  });
  for (final preset in ShapePreset.values) {
    for (final brightness in Brightness.values) {
      for (final blur in [true, false]) {
        testWidgets('列表、浮层、骨架、按钮组和导航跟随 $preset / $brightness / blur=$blur', (
          tester,
        ) async {
          final theme = _theme(preset, brightness);
          // 有意不更新全局 current，验证局部 Theme 和预览也能正确换角。
          final oldShapes = UiShapes.current;
          UiShapes.current = UiShapes.standard;
          addTearDown(() => UiShapes.current = oldShapes);
          await tester.pumpWidget(
            AppWindow(
              theme: theme,
              builder: (_, child) => AppThemeBridge(child: child!),
              home: BlurSettingsScope(
                settings: BlurSettings(enabled: blur),
                child: FluxScaffold(
                  appBar: FluxPageBar(
                    actions: [
                      FluxIconButton(
                        onPressed: () {},
                        icon: const Icon(Symbols.search),
                      ),
                    ],
                  ),
                  body: Column(
                    children: [
                      const FluxListGroup(
                        children: [
                          FluxListRow(
                            leading: Icon(Symbols.folder),
                            title: Text('first'),
                          ),
                          FluxListRow(title: Text('last')),
                        ],
                      ),
                      const SizedBox(
                        width: 200,
                        height: 48,
                        child: FluxBlurSurface(
                          key: ValueKey('blur-surface'),
                          radius: 24,
                          child: SizedBox.expand(),
                        ),
                      ),
                      const SkeletonBox(
                        width: 120,
                        height: 32,
                        borderRadius: 12,
                      ),
                      FluxButtonGroup<int>.connected(
                        minTargetHeight: 0,
                        selected: 0,
                        items: const [
                          FluxButtonGroupItem(value: 0, label: Text('one')),
                          FluxButtonGroupItem(value: 1, label: Text('two')),
                        ],
                        onSelected: (_) {},
                      ),
                    ],
                  ),
                  bottomNavigationBar: FluxNavigationBar(
                    floating: true,
                    selectedIndex: 0,
                    onDestinationSelected: (_) {},
                    destinations: const [
                      FluxDestination(icon: Icon(Symbols.home), label: 'home'),
                      FluxDestination(
                        icon: Icon(Symbols.person),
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
          final rowClips = tester
              .widgetList<ClipRSuperellipse>(
                find.descendant(
                  of: find.byType(FluxListItem),
                  matching: find.byType(ClipRSuperellipse),
                ),
              )
              .toList();
          final rowSize = tester.getSize(find.byType(FluxListItem).first);
          final first = rowClips.first.clipper!.getClip(rowSize);
          final last = rowClips.last.clipper!.getClip(rowSize);
          expect(first.tlRadius, shapes.radius(20));
          expect(first.blRadius, shapes.radius(5));
          expect(last.blRadius, shapes.radius(20));
          final surface = find.byKey(const ValueKey('blur-surface'));
          final clip = tester.widget<ClipRSuperellipse>(
            find.descendant(
              of: surface,
              matching: find.byType(ClipRSuperellipse),
            ),
          );
          expect(clip.borderRadius, shapes.borderRadius(24));
          final edge = tester.widget<DecoratedBox>(
            find.descendant(
              of: surface,
              matching: find.byWidgetPredicate(
                (w) =>
                    w is DecoratedBox &&
                    w.position == DecorationPosition.foreground,
              ),
            ),
          );
          expect(
            _radius((edge.decoration as ShapeDecoration).shape),
            shapes.borderRadius(24),
          );
          expect(
            find.descendant(of: surface, matching: find.byType(BackdropFilter)),
            blur ? findsOneWidget : findsNothing,
          );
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
          final group = buttonGroupSurfaces(find.byType(FluxButtonGroup<int>));
          expect(group, findsNWidgets(2));
          expect(
            _radius(buttonGroupDecoration(tester, group.first).shape).topLeft,
            shapes.radius(24),
          );
          expect(
            _radius(buttonGroupDecoration(tester, group.last).shape).topLeft,
            shapes.radius(8),
          );
          final capsule = tester.widget<ClipRSuperellipse>(
            find
                .descendant(
                  of: find.byType(FluxNavigationBar),
                  matching: find.byType(ClipRSuperellipse),
                )
                .first,
          );
          expect(
            capsule.borderRadius,
            shapes.borderRadius(FluxShapes.fullThreshold),
          );
          expect(
            IconTheme.of(tester.element(find.byIcon(Symbols.search))).color,
            theme.colorScheme.primary,
          );
          expect(
            IconTheme.of(tester.element(find.byIcon(Symbols.folder))).color,
            theme.colorScheme.primary,
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  testWidgets('独立主题的图标轮廓在默认、选中和按下时互不污染', (tester) async {
    final standard = _theme(ShapePreset.standard, Brightness.light);
    final sharp = _theme(ShapePreset.sharp, Brightness.dark);
    for (final selected in [false, true]) {
      await tester.pumpWidget(
        AppWindow(
          home: Row(
            children: [
              for (final theme in [standard, sharp])
                FluxTheme(
                  data: theme,
                  child: FluxIconButton(
                    selected: selected,
                    onPressed: () {},
                    icon: const Icon(Symbols.search),
                  ),
                ),
            ],
          ),
        ),
      );
      await tester.pumpAndSettle();
      final buttons = find.byType(FluxIconButton);
      double corner(Finder button) {
        final face = tester
            .widgetList<DecoratedBox>(
              find.descendant(of: button, matching: find.byType(DecoratedBox)),
            )
            .map((w) => w.decoration)
            .whereType<ShapeDecoration>()
            .first;
        return _radius(face.shape).topLeft.x;
      }

      expect(corner(buttons.first), selected ? 12 : 20);
      expect(corner(buttons.last), lessThanOrEqualTo(3));
      final left = await tester.startGesture(
        tester.getCenter(buttons.first),
        pointer: 1,
      );
      final right = await tester.startGesture(
        tester.getCenter(buttons.last),
        pointer: 2,
      );
      await tester.pumpAndSettle();
      expect(corner(buttons.first), 8);
      expect(corner(buttons.last), lessThanOrEqualTo(3));
      await left.cancel();
      await right.cancel();
      await tester.pumpAndSettle();
    }
  });
}
