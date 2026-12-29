import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/settings/definitions/bottom_nav_defs.dart';
import 'package:fluxdo/settings/settings_renderer.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ProviderContainer> _pumpSettings(WidgetTester tester) async {
  LocaleSettings.setLocaleSync(AppLocale.zh);
  await tester.binding.setSurfaceSize(const Size(390, 844));
  addTearDown(() => tester.binding.setSurfaceSize(null));
  SharedPreferences.setMockInitialValues({});
  final preferences = await SharedPreferences.getInstance();
  final container = ProviderContainer(
    overrides: [sharedPreferencesProvider.overrideWithValue(preferences)],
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
            body: Consumer(
              builder: (context, ref, _) {
                final group = buildBottomNavGroups(context).first;
                return ListView(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  children: [
                    FluxListGroup(
                      children: [
                        for (final item in group.items)
                          if (item.isVisible(ref))
                            SettingsRenderer(
                              key: ValueKey(item.id),
                              model: item,
                            ),
                      ],
                    ),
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
  return container;
}

void main() {
  testWidgets('底栏文字三选一可搜索，与悬浮设置独立，窄屏保留已选值', (tester) async {
    final container = await _pumpSettings(tester);
    final context = tester.element(find.byType(FluxScaffold));
    final t = context.l10n;
    final item = buildBottomNavGroups(context)
        .expand((group) => group.items)
        .singleWhere((item) => item.id == 'bottomNavLabelMode');
    final menu = find.byType(FluxDropdown<FluxNavigationLabelMode>);
    expect(menu, findsNothing);
    for (final label in [
      t.bottomNav_labelAlways,
      t.bottomNav_labelSelected,
      t.bottomNav_labelNever,
    ]) {
      expect(find.text(label), findsOneWidget);
      expect(item.matchesQuery(label), isTrue);
    }
    expect(item.matchesQuery('只显示图标'), isTrue);
    await tester.tap(find.text(t.bottomNav_labelSelected));
    await tester.pumpAndSettle();
    expect(
      container.read(preferencesProvider).bottomNavLabelMode,
      FluxNavigationLabelMode.selected,
    );
    expect(container.read(preferencesProvider).bottomNavFloating, isTrue);
    await tester.tap(find.text(t.bottomNav_floating));
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).bottomNavFloating, isFalse);
    await tester.binding.setSurfaceSize(const Size(280, 640));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FluxDropdown<FluxNavigationLabelMode>>(menu).value,
      FluxNavigationLabelMode.selected,
    );
    expect(tester.takeException(), isNull);
  });
}
