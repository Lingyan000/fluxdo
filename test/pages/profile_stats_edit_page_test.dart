import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/profile_stats_config.dart';
import 'package:fluxdo/pages/profile_stats_edit_page.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/profile_stats_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('个人统计布局分段对齐，切换滚动后返回网格仍保留每行数量', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    LocaleSettings.setLocale(AppLocale.zh);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          userSummaryProvider.overrideWithBuild((_, _) => null),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const ProfileStatsEditPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final mode = find.byType(FluxSegmentedControl<StatsLayoutMode>);
    final count = find.byType(FluxSegmentedControl<int>);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ProfileStatsEditPage)),
    );
    final l10n = tester.element(mode).l10n;
    await tester.ensureVisible(count);
    await tester.pumpAndSettle();
    expect(tester.getRect(count).left, tester.getRect(mode).left);
    expect(tester.getRect(count).right, tester.getRect(mode).right);
    await tester.tap(find.descendant(of: count, matching: find.text('3')));
    await tester.pumpAndSettle();
    expect(container.read(profileStatsConfigProvider).columnsPerRow, 3);
    await tester.tap(find.text(l10n.profileStats_layoutScroll));
    await tester.pumpAndSettle();
    expect(
      container.read(profileStatsConfigProvider).layoutMode,
      StatsLayoutMode.scroll,
    );
    expect(count, findsNothing);
    await tester.tap(find.text(l10n.profileStats_layoutGrid));
    await tester.pumpAndSettle();
    expect(tester.widget<FluxSegmentedControl<int>>(count).selected, 3);
    await tester.pump(const Duration(milliseconds: 300));

    tester.view.physicalSize = const Size(320, 780);
    tester.platformDispatcher.textScaleFactorTestValue = 1.75;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView).first, const Offset(0, -1100));
    await tester.pumpAndSettle();
    await tester.ensureVisible(count);
    await tester.pumpAndSettle();
    expect(tester.widget<FluxSegmentedControl<int>>(count).selected, 3);
    expect(
      tester
          .getRect(mode)
          .overlaps(tester.getRect(find.text(l10n.profileStats_layoutMode))),
      isFalse,
    );
    expect(tester.takeException(), isNull);
  });
}
