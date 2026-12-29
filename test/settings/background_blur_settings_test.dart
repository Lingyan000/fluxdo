import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/settings/definitions/appearance_defs.dart';
import 'package:fluxdo/settings/definitions/bottom_nav_defs.dart';
import 'package:fluxdo/settings/settings_model.dart';
import 'package:fluxdo/settings/settings_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('背景模糊只有一个开关，底栏提供入口，切换不影响壁纸', (tester) async {
    SharedPreferences.setMockInitialValues({'bg_blur': 8.0});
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
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: FluxScaffold(
              body: Builder(
                builder: (context) {
                  final items = buildAppearanceSectionGroups(
                    context,
                    AppearanceSection.background,
                  ).expand((group) => group.items);
                  final blur = items.singleWhere(
                    (item) => item.id == 'backgroundBlurEnabled',
                  );
                  expect(blur, isA<SwitchModel>());
                  expect(items.any((item) => item.id == 'dialogBlur'), isFalse);
                  final bottomItems = buildBottomNavGroups(context)
                      .expand((group) => group.items);
                  expect(
                    bottomItems.any(
                      (item) => item.id == 'bottomNavFloatingBlur',
                    ),
                    isFalse,
                  );
                  final entry = bottomItems.singleWhere(
                    (item) => item.id == 'backgroundBlurSettings',
                  );
                  expect(entry, isA<ActionModel>());
                  expect(entry.title, blur.title);
                  return SettingsRenderer(model: entry);
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l10n = tester.element(find.byType(FluxScaffold)).l10n;
    await tester.tap(find.text(l10n.appearance_bgBlur));
    await tester.pumpAndSettle();
    final toggle = find.text(l10n.appearance_bgBlur).hitTestable();
    expect(
      tester.getSemantics(toggle),
      isSemantics(hasToggledState: true, isToggled: true),
    );
    for (final enabled in [false, true]) {
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(
        container.read(preferencesProvider).backgroundBlurEnabled,
        enabled,
      );
      expect(tester.getSemantics(toggle), isSemantics(isToggled: enabled));
      expect(container.read(themeProvider).background.blurSigma, 8.0);
      expect(prefs.getDouble('bg_blur'), 8.0);
    }
    expect(tester.takeException(), isNull);
  });
}
