import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/settings/definitions/reading_defs.dart';
import 'package:fluxdo/settings/settings_model.dart';
import 'package:fluxdo/settings/settings_renderer.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<List<SettingsModel>> _pumpAndCollectReadingItems(
  WidgetTester tester, {
  required Size size,
  bool? desktopOverride,
}) async {
  addTearDown(() async {
    PlatformUtils.debugDesktopOverride = null;
  });
  PlatformUtils.debugDesktopOverride = desktopOverride;

  late List<SettingsModel> items;
  await tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        locale: const Locale('zh'),
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: MediaQuery(
          data: MediaQueryData(size: size),
          child: Builder(
            builder: (context) {
              items = buildReadingGroups(context)
                  .expand((group) => group.items)
                  .where((item) {
                    if (item is PlatformConditionalModel) {
                      return item.shouldShow;
                    }
                    return true;
                  })
                  .map(
                    (item) =>
                        item is PlatformConditionalModel ? item.inner : item,
                  )
                  .toList();
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    ),
  );

  return items;
}

void main() {
  testWidgets('手机上可以在阅读设置里直接切换稍后阅读入口', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 568);
    addTearDown(tester.view.reset);
    LocaleSettings.setLocale(AppLocale.zh);
    final items = await _pumpAndCollectReadingItems(
      tester,
      size: tester.view.physicalSize,
      desktopOverride: false,
    );
    final entry = items.singleWhere((item) => item.id == 'readLaterInFeed');
    expect(entry.matchesQuery('悬浮球'), isTrue);
    expect(entry.matchesQuery('首页内嵌'), isTrue);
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
          child: AppWindow(
            home: FluxScaffold(body: SettingsRenderer(model: entry)),
          ),
        ),
      ),
    );
    await tester.tap(find.text('稍后阅读入口'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('首页内嵌').last);
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).readLaterInFeed, isTrue);
    await tester.tap(find.text('稍后阅读入口'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('悬浮球').last);
    await tester.pumpAndSettle();
    expect(container.read(preferencesProvider).readLaterInFeed, isFalse);
  });

  testWidgets('桌面宽屏显示默认打开标签页方式设置', (tester) async {
    final items = await _pumpAndCollectReadingItems(
      tester,
      size: const Size(1400, 900),
      desktopOverride: true,
    );

    final l10n = tester.element(find.byType(Navigator)).l10n;
    final bookmarks = items.singleWhere(
      (item) => item.id == 'bookmarksOpenMode',
    );
    expect(
      bookmarks.matchesQuery(l10n.reading_bookmarksOpenModeTabbedWorkspace),
      isTrue,
    );
    final gestures = items.singleWhere(
      (item) => item.id == 'progressGesturesEnabled',
    );
    expect(gestures.matchesQuery(l10n.progressGesture_dragToLocate), isTrue);
  });

  testWidgets('桌面窄屏显示默认打开标签页方式设置', (tester) async {
    final items = await _pumpAndCollectReadingItems(
      tester,
      size: const Size(900, 900),
      desktopOverride: true,
    );

    expect(items.map((item) => item.id), contains('bookmarksOpenMode'));
  });

  testWidgets('手机端显示默认打开标签页方式设置', (tester) async {
    final items = await _pumpAndCollectReadingItems(
      tester,
      size: const Size(390, 844),
      desktopOverride: false,
    );

    expect(items.map((item) => item.id), contains('bookmarksOpenMode'));
  });
}
