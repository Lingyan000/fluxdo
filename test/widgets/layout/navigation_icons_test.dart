import 'dart:convert';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_icons.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_manifest.dart';
import 'package:fluxdo/modules/metaverse/plugin/metaverse_plugin_store.dart';
import 'package:fluxdo/modules/metaverse/plugin/providers/metaverse_plugin_providers.dart';
import 'package:fluxdo/modules/metaverse/plugin/ui/metaverse_plugin_icon.dart';
import 'package:fluxdo/navigation/nav_action_bus.dart';
import 'package:fluxdo/navigation/nav_entries_provider.dart';
import 'package:fluxdo/navigation/nav_entry_registry.dart';
import 'package:fluxdo/pages/bottom_nav_settings_page.dart';
import 'package:fluxdo/providers/chat/chat_channels_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/widgets/layout/adaptive_navigation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _User extends CurrentUserNotifier {
  @override
  Future<User?> build() async => User.fromJson({'id': 1, 'username': 'demo'});
}

class _BadgeDriver extends Fake implements MetaverseTaskDriver {
  @override
  final badges = ValueNotifier<Map<String, int>>({});
}

InstalledMetaversePlugin _plugin({bool svg = true}) {
  final file = File('test/fixtures/metaverse/ld-store/plugin.json');
  final manifest = MetaversePluginManifest.parse(jsonDecode(file.readAsStringSync()));
  const start = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
      '<circle cx="12" cy="12" r="9" ';
  return InstalledMetaversePlugin(
    manifest: manifest,
    source: 'file',
    enabled: true,
    shellIcons: MetaversePluginIconSet.parse({
      if (svg)
        manifest.icon!: {
          'svg': '${start}stroke="currentColor" fill="none"/></svg>',
          'filledSvg': '${start}fill="currentColor"/></svg>',
        },
    }),
  );
}

Finder _icon(AppIconSpec spec) =>
    find.byWidgetPredicate((w) => w is AppIcon && w.icon == spec);

double _fill(WidgetTester tester, AppIconSpec spec) {
  final icon = _icon(spec);
  return tester.widget<AppIcon>(icon).fill ??
      IconTheme.of(tester.element(icon)).fill!;
}

Future<void> _pump(
  WidgetTester tester, {
  bool rail = false,
  bool floating = false,
  bool reducedMotion = false,
  bool editor = false,
  InstalledMetaversePlugin? plugin,
  _BadgeDriver? driver,
}) async {
  final extra = plugin == null ? null : pluginNavigationEntries([plugin]).single;
  final entries = [...NavEntryRegistry.buildAll(), ?extra];
  final ids = [
    NavEntryIds.home,
    extra?.id ?? NavEntryIds.metaverse,
    NavEntryIds.chat,
    NavEntryIds.profile,
  ];
  SharedPreferences.setMockInitialValues({
    'pref_bottom_nav_ids': ids,
    'pref_bottom_nav_floating': floating,
  });
  final prefs = await SharedPreferences.getInstance();
  final index = ValueNotifier(0);
  addTearDown(index.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        navEntriesProvider.overrideWithValue(entries),
        if (extra != null) metaverseTaskDriverProvider.overrideWithValue(driver),
        chatTotalUnreadProvider.overrideWithValue(123),
        currentUserProvider.overrideWith(_User.new),
      ],
      child: TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          home: editor
              ? const BottomNavSettingsPage()
              : ValueListenableBuilder<int>(
                  valueListenable: index,
                  builder: (context, selected, _) {
                    final destinations = [
                      for (final id in ids)
                        AdaptiveDestination.fromEntry(
                          context,
                          entries.singleWhere((entry) => entry.id == id),
                        ),
                    ];
                    void select(int value) => index.value = value;
                    return MediaQuery(
                      data: MediaQuery.of(context)
                          .copyWith(disableAnimations: reducedMotion),
                      child: rail
                          ? Scaffold(
                              body: AdaptiveNavigationRail(
                                selectedIndex: selected,
                                onDestinationSelected: select,
                                destinations: destinations,
                                topDestinationCount: 2,
                              ),
                            )
                          : Scaffold(
                              bottomNavigationBar: AdaptiveBottomNavigation(
                                selectedIndex: selected,
                                onDestinationSelected: select,
                                destinations: destinations,
                              ),
                            ),
                    );
                  },
                ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final (label, rail, floating) in [
    ('普通底栏', false, false),
    ('侧栏', true, false),
    ('悬浮底栏', false, true),
  ]) {
    testWidgets('$label 插件 SVG 服从整组填充策略，选中前后角标仍能更新', (tester) async {
      final plugin = _plugin();
      final id = pluginNavigationEntries([plugin]).single.id;
      final driver = _BadgeDriver();
      addTearDown(driver.badges.dispose);
      driver.badges.value = {id: 7};
      await _pump(
        tester,
        rail: rail,
        floating: floating,
        plugin: plugin,
        driver: driver,
      );
      final icon = find.byType(MetaversePluginIcon);
      expect(tester.widget<MetaversePluginIcon>(icon).filled, isFalse);
      expect(find.text('7'), findsOneWidget);
      await tester.tap(icon);
      await tester.pumpAndSettle();
      driver.badges.value = {id: 8};
      await tester.pump();
      expect(tester.widget<MetaversePluginIcon>(icon).filled, !floating);
      expect(find.text('8'), findsOneWidget);
      expect(find.text('7'), findsNothing);
    });

    testWidgets('$label 插件缺少 SVG 时自绘回退跟随整组填充', (tester) async {
      await _pump(
        tester,
        rail: rail,
        floating: floating,
        plugin: _plugin(svg: false),
      );
      expect(_fill(tester, AppIcons.plugin), 0);
      await tester.tap(_icon(AppIcons.plugin));
      await tester.pumpAndSettle();
      expect(_fill(tester, AppIcons.plugin), floating ? 0 : 1);
    });
  }

  for (final floating in [false, true]) {
    testWidgets('编辑器预览复用插件 SVG，悬浮模式为 $floating', (tester) async {
      await _pump(tester, editor: true, floating: floating, plugin: _plugin());
      final icon = find.byType(MetaversePluginIcon);
      expect(tester.widget<MetaversePluginIcon>(icon).filled, !floating);
      expect(IconTheme.of(tester.element(icon)).size, 22);
    });
  }

  for (final rail in [false, true]) {
    testWidgets('${rail ? '侧栏' : '普通底栏'}共用轮廓，反向切换从当前进度返回', (tester) async {
      await _pump(tester, rail: rail);
      expect(_fill(tester, AppIcons.home), 1);
      expect(_fill(tester, AppIcons.metaverse), 0);
      expect(_icon(AppIcons.profile), findsOneWidget);
      expect(find.text('99+'), findsOneWidget);
      final bounds = tester.getRect(_icon(AppIcons.metaverse));
      await tester.tap(_icon(AppIcons.metaverse));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 48));
      final progress = _fill(tester, AppIcons.metaverse);
      expect(progress, inExclusiveRange(0, 1));
      expect(tester.getRect(_icon(AppIcons.metaverse)), bounds);
      await tester.tap(_icon(AppIcons.home));
      await tester.pump();
      expect(_fill(tester, AppIcons.metaverse), closeTo(progress, 0.001));
      await tester.pumpAndSettle();
      expect(_fill(tester, AppIcons.metaverse), 0);
      await tester.tap(_icon(AppIcons.chat));
      await tester.pumpAndSettle();
      expect(_fill(tester, AppIcons.chat), 1);
      expect(find.text('99+'), findsOneWidget);
    });
  }

  testWidgets('浮动底栏选中后保持线框，使用选中色', (tester) async {
    await _pump(tester, floating: true);
    Color? color() =>
        IconTheme.of(tester.element(_icon(AppIcons.metaverse))).color;
    final initial = color();
    await tester.tap(_icon(AppIcons.metaverse));
    await tester.pumpAndSettle();
    expect(color(), isNot(initial));
    expect(_fill(tester, AppIcons.metaverse), 0);
  });

  for (final reducedMotion in [false, true]) {
    testWidgets('悬浮底栏选中背景跟随系统减少动态效果设置 $reducedMotion', (tester) async {
      await _pump(tester, floating: true, reducedMotion: reducedMotion);
      final pill = find.descendant(
        of: find.byType(FluxSelectionMotion),
        matching: find.byType(Positioned),
      );
      double left() => tester.widget<Positioned>(pill).left!;
      final slot = tester.widget<Positioned>(pill).width!;
      expect(left(), 0);
      await tester.tap(_icon(AppIcons.metaverse));
      await tester.pump();
      expect(left(), reducedMotion ? slot : 0);
      await tester.pumpAndSettle();
      expect(left(), closeTo(slot, .01));
      expect(_fill(tester, AppIcons.metaverse), 0);
    });
  }

  testWidgets('减少动态效果时直接显示选中状态', (tester) async {
    await _pump(tester, reducedMotion: true);
    await tester.tap(_icon(AppIcons.metaverse));
    await tester.pump();
    expect(_fill(tester, AppIcons.metaverse), 1);
    expect(_fill(tester, AppIcons.home), 0);
  });

  testWidgets('编辑器的悬浮底栏预览保留线框', (tester) async {
    await _pump(tester, editor: true, floating: true);
    expect(_fill(tester, AppIcons.home), 0);
  });

  testWidgets('导航编辑器预览和候选项复用注册的图标', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 840);
    addTearDown(tester.view.reset);
    await _pump(tester, editor: true);
    for (final entry in NavEntryRegistry.buildAll()) {
      expect(_icon(entry.icon), findsOneWidget, reason: entry.id);
    }
    expect(_fill(tester, AppIcons.home), 1);
    expect(_fill(tester, AppIcons.draft), 0);
    await tester.tap(_icon(AppIcons.draft));
    await tester.pumpAndSettle();
    // 第五项在预览条右侧，先将它滚入视口再检查状态。
    await tester.drag(find.byType(ReorderableListView), const Offset(-125, 0));
    await tester.pumpAndSettle();
    expect(_fill(tester, AppIcons.draft), 1);
  });
}
