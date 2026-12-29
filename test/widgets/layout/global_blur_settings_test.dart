import 'dart:convert';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/theme/theme_spec.dart';
import 'package:fluxdo/widgets/common/app_blur_settings.dart';
import 'package:fluxdo/widgets/layout/adaptive_navigation.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_island.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('一个偏好同时控制真实底栏和编辑工具岛，不改变尺寸', (tester) async {
    SharedPreferences.setMockInitialValues({
      'pref_bottom_nav_floating': true,
      'pref_bottom_nav_label_mode': FluxNavigationLabelMode.never.name,
      'pref_bottom_nav_floating_blur': false,
    });
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: AppWindow(
          builder: (_, child) => AppBlurSettings(child: child!),
          home: FluxScaffold(
            body: const Center(
              child: SizedBox(
                width: 300,
                child: ComposerIsland(child: SizedBox(height: 132)),
              ),
            ),
            bottomNavigationBar: AdaptiveBottomNavigation(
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
                  id: 'profile',
                  icon: Icon(Symbols.person_outline),
                  selectedIcon: Icon(Symbols.person),
                  label: '我的',
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final nav = find.byType(AdaptiveBottomNavigation);
    final navBlur = find.descendant(
      of: nav,
      matching: find.byType(BackdropFilter),
    );
    final editor = find.byType(ComposerIsland);
    expect(navBlur, findsOneWidget);
    expect(find.byType(FluxBlurSurface), findsOneWidget);
    final editorBlur = find.descendant(
      of: editor,
      matching: find.byType(BackdropFilter),
    );
    expect(editorBlur, findsOneWidget);
    final before = (tester.getSize(nav), tester.getSize(editor));
    final notifier = container.read(preferencesProvider.notifier);
    await notifier.setBackgroundBlurEnabled(false);
    await tester.pumpAndSettle();
    expect(editorBlur, findsNothing);
    expect(navBlur, findsNothing);
    expect((tester.getSize(nav), tester.getSize(editor)), before);
    await notifier.setBottomNavFloating(false);
    await tester.pumpAndSettle();
    expect(navBlur, findsNothing);
    final docked = tester.getSize(nav);
    await notifier.setBackgroundBlurEnabled(true);
    await tester.pumpAndSettle();
    expect(editorBlur, findsOneWidget);
    expect(navBlur, findsOneWidget);
    expect(tester.getSize(nav), docked);
    await notifier.setBottomNavFloating(true);
    await tester.pumpAndSettle();
    expect(navBlur, findsOneWidget);
    expect(editorBlur, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换主题改变投影，背景模糊遵循用户开关', (tester) async {
    ThemeRegistry.setFixed([
      ThemeSpec.fromJson(
        jsonDecode(File('assets/themes/paper.json').readAsStringSync())
            as Map<String, dynamic>,
      ),
    ]);
    addTearDown(() => ThemeRegistry.setFixed(const []));
    SharedPreferences.setMockInitialValues({'theme_id': 'paper'});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    final probe = GlobalKey();
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: AppWindow(
          builder: (_, child) => AppBlurSettings(child: child!),
          home: SizedBox(key: probe),
        ),
      ),
    );
    BlurSettings settings() => BlurSettingsScope.of(probe.currentContext!);
    expect(settings().shadows, isFalse);
    expect(settings().enabled, isTrue);
    await container
        .read(preferencesProvider.notifier)
        .setBackgroundBlurEnabled(false);
    await tester.pump();
    expect(settings().enabled, isFalse);
    await container
        .read(themeProvider.notifier)
        .setThemeId(ThemeRegistry.materialId);
    await tester.pump();
    expect(settings().shadows, isTrue);
    expect(settings().enabled, isFalse);
  });
}
