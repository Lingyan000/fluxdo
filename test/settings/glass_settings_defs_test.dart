import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/settings/definitions/appearance_defs.dart';
import 'package:fluxdo/settings/definitions/bottom_nav_defs.dart';
import 'package:fluxdo/settings/settings_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('外观玻璃档位可选，关闭总开关后禁用但保留选择', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TranslationProvider(
          child: MaterialApp(
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: Scaffold(
              body: Builder(
                builder: (context) {
                  final groups = buildAppearanceSearchGroups(context);
                  final group = groups.firstWhere(
                    (g) => g.items.any((i) => i.id == 'glassEnabled'),
                  );
                  expect(
                    groups
                        .expand((g) => g.items)
                        .any((i) => i.id == 'dialogBlur'),
                    isTrue,
                  );
                  final bottomItems = buildBottomNavGroups(context)
                      .expand((g) => g.items)
                      .toList();
                  expect(
                    bottomItems.any((i) => i.id == 'bottomNavFloatingBlur'),
                    isFalse,
                  );
                  expect(
                    bottomItems.any((i) => i.id == 'glassSettings'),
                    isTrue,
                  );
                  return ListView(
                    children: [
                      for (final item in group.items)
                        SettingsRenderer(model: item),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l10n = tester.element(find.byType(Scaffold)).l10n;
    final labels = [
      l10n.appearance_glassAuto,
      l10n.appearance_glassBasic,
      l10n.appearance_glassFull,
    ];
    for (final label in labels) {
      expect(
        tester.getSemantics(find.text(label)),
        isSemantics(isInMutuallyExclusiveGroup: true, hasTapAction: true),
      );
    }
    await tester.tap(find.text(l10n.appearance_glassBasic));
    await tester.pumpAndSettle();
    expect(
      container.read(preferencesProvider).glassEffectLevel,
      GlassEffectLevel.basic,
    );
    await container.read(preferencesProvider.notifier).setGlassEnabled(false);
    await tester.pumpAndSettle();
    for (final label in labels) {
      expect(
        tester.getSemantics(find.text(label)),
        isSemantics(
          isEnabled: false,
          hasTapAction: false,
          isChecked: label == l10n.appearance_glassBasic,
        ),
      );
    }
    await tester.tap(find.text(l10n.appearance_glassFull));
    await tester.pumpAndSettle();
    expect(
      container.read(preferencesProvider).glassEffectLevel,
      GlassEffectLevel.basic,
    );
    expect(tester.takeException(), isNull);
  });
}
