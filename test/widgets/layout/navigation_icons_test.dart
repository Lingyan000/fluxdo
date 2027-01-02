import 'dart:convert';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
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
import 'package:fluxdo/providers/preferences_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/widgets/layout/adaptive_navigation.dart';
import 'package:fluxdo/widgets/layout/navigation_preview_slots.dart';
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
  final manifest = MetaversePluginManifest.parse(
    jsonDecode(file.readAsStringSync()),
  );
  const start =
      '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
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

double _fill(WidgetTester tester, AppIconSpec spec) =>
    _iconFill(tester, _icon(spec));

double _iconFill(WidgetTester tester, Finder icon) =>
    tester.widget<AppIcon>(icon).fill ??
    IconTheme.of(tester.element(icon)).fill!;

Finder _inPreview(Finder matching) =>
    find.descendant(of: find.byType(FluxNavigationBar), matching: matching);

Finder _previewItem(String id) => find.byKey(ValueKey('preview-$id'));

FluxNavigationBar _previewBar(WidgetTester tester) =>
    tester.widget<FluxNavigationBar>(find.byType(FluxNavigationBar));

void _expectSavedOrder(WidgetTester tester, List<String> ids) {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(BottomNavSettingsPage)),
    listen: false,
  );
  expect(container.read(preferencesProvider).bottomNavIds, orderedEquals(ids));
  expect(
    container
        .read(sharedPreferencesProvider)
        .getStringList('pref_bottom_nav_ids'),
    orderedEquals(ids),
  );
}

Future<void> _pump(
  WidgetTester tester, {
  bool rail = false,
  bool floating = false,
  bool reducedMotion = false,
  FluxNavigationLabelMode? labelMode,
  bool editor = false,
  InstalledMetaversePlugin? plugin,
  _BadgeDriver? driver,
}) async {
  if (editor) {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 840);
    addTearDown(tester.view.reset);
  }
  final extra = plugin == null
      ? null
      : pluginNavigationEntries([plugin]).single;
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
    if (labelMode != null) 'pref_bottom_nav_label_mode': labelMode.name,
  });
  final prefs = await SharedPreferences.getInstance();
  final index = ValueNotifier(0);
  addTearDown(index.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        navEntriesProvider.overrideWithValue(entries),
        if (extra != null)
          metaverseTaskDriverProvider.overrideWithValue(driver),
        chatTotalUnreadProvider.overrideWithValue(123),
        currentUserProvider.overrideWith(_User.new),
      ],
      child: TranslationProvider(
        child: AppWindow(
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
                          ? FluxScaffold(
                              body: AdaptiveNavigationRail(
                                selectedIndex: selected,
                                onDestinationSelected: select,
                                destinations: destinations,
                                topDestinationCount: 2,
                              ),
                            )
                          : FluxScaffold(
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
      expect(tester.widget<MetaversePluginIcon>(icon).filled, isTrue);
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
      expect(_fill(tester, AppIcons.plugin), 1);
    });
  }

  for (final floating in [false, true]) {
    testWidgets('编辑器预览复用插件 SVG，悬浮模式为 $floating', (tester) async {
      final plugin = _plugin();
      final id = pluginNavigationEntries([plugin]).single.id;
      await _pump(tester, editor: true, floating: floating, plugin: plugin);
      final icon = _inPreview(find.byType(MetaversePluginIcon));
      final home = _inPreview(_icon(AppIcons.home));
      expect(_previewBar(tester).floating, floating);
      expect(_previewBar(tester).selectedIndex, 0);
      expect(_iconFill(tester, home), 1);
      expect(tester.widget<MetaversePluginIcon>(icon).filled, isFalse);
      expect(IconTheme.of(tester.element(icon)).fill, 0);
      expect(IconTheme.of(tester.element(icon)).size, floating ? 25 : 26);
      await tester.tap(_previewItem(id));
      await tester.pumpAndSettle();
      expect(find.byType(BottomNavSettingsPage), findsOneWidget);
      expect(_previewBar(tester).selectedIndex, 1);
      expect(_iconFill(tester, home), 0);
      expect(tester.widget<MetaversePluginIcon>(icon).filled, isTrue);
      expect(IconTheme.of(tester.element(icon)).fill, 1);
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

  testWidgets('悬浮底栏选中后切换填充和选中色', (tester) async {
    await _pump(tester, floating: true);
    Color? color() =>
        IconTheme.of(tester.element(_icon(AppIcons.metaverse))).color;
    final initial = color();
    await tester.tap(_icon(AppIcons.metaverse));
    await tester.pumpAndSettle();
    expect(color(), isNot(initial));
    expect(_fill(tester, AppIcons.metaverse), 1);
  });

  for (final floating in [false, true]) {
    for (final reducedMotion in [false, true]) {
      testWidgets(
        '仅选中时显示文字，松手后切换且底栏不跳动 floating=$floating reduced=$reducedMotion',
        (tester) async {
          await _pump(
            tester,
            floating: floating,
            reducedMotion: reducedMotion,
            labelMode: FluxNavigationLabelMode.selected,
          );
          final bar = find.byType(FluxNavigationBar);
          final bounds = tester.getRect(bar);
          final items = tester.widget<FluxNavigationBar>(bar).destinations;
          final first = _icon(AppIcons.home);
          final last = _icon(AppIcons.profile);
          final from = tester.getCenter(first);
          final to = tester.getCenter(last);
          expect(from.dy, lessThan(to.dy));
          expect(find.text(items.first.label), findsOneWidget);
          expect(find.text(items.last.label), findsNothing);
          expect(find.bySemanticsLabel(items.last.label), findsOneWidget);
          final drag = await tester.startGesture(from);
          await drag.moveTo(to);
          await tester.pump();
          expect(find.text(items.first.label), findsOneWidget);
          expect(find.text(items.last.label), findsNothing);
          await drag.up();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 48));
          expect(tester.getRect(bar), bounds);
          expect(tester.getCenter(last).dx, to.dx);
          if (reducedMotion) {
            expect(tester.getCenter(last).dy, closeTo(from.dy, .01));
            expect(find.text(items.first.label), findsNothing);
          } else {
            expect(tester.getCenter(last).dy, inExclusiveRange(from.dy, to.dy));
            expect(
              tester.getTopLeft(find.text(items.last.label)).dy,
              greaterThanOrEqualTo(tester.getBottomLeft(last).dy),
              reason: '过渡时整行文字仍在图标下方',
            );
          }
          await tester.pumpAndSettle();
          expect(find.text(items.first.label), findsNothing);
          expect(find.text(items.last.label), findsOneWidget);
          expect(tester.getCenter(last).dy, closeTo(from.dy, .01));
          expect(tester.getCenter(first).dy, closeTo(to.dy, .01));
          expect(tester.getRect(bar), bounds);
        },
      );
    }
  }

  for (final floating in [false, true]) {
    testWidgets('底栏拖动期间保留当前图标和未读数，松手才提交 floating=$floating', (tester) async {
      await _pump(tester, floating: floating);
      final home = _icon(AppIcons.home);
      final profile = _icon(AppIcons.profile);
      final drag = await tester.startGesture(tester.getCenter(home));
      await drag.moveTo(tester.getCenter(_icon(AppIcons.chat)));
      await tester.pump();
      expect(_fill(tester, AppIcons.home), 1);
      expect(_fill(tester, AppIcons.chat), 0);
      expect(find.text('99+'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('123')), findsOneWidget);
      await drag.moveTo(tester.getCenter(profile));
      await tester.pump();
      expect(_fill(tester, AppIcons.profile), 0);
      await drag.up();
      await tester.pumpAndSettle();
      expect(_fill(tester, AppIcons.profile), 1);
      expect(_fill(tester, AppIcons.home), 0);
    });
  }

  for (final reducedMotion in [false, true]) {
    testWidgets('悬浮底栏切换填充时位置不变，减少动态效果 $reducedMotion', (tester) async {
      await _pump(tester, floating: true, reducedMotion: reducedMotion);
      final icon = _icon(AppIcons.metaverse);
      final bounds = tester.getRect(icon);
      await tester.tap(icon);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 55));
      expect(
        _fill(tester, AppIcons.metaverse),
        reducedMotion ? equals(1) : inExclusiveRange(0, 1),
      );
      expect(tester.getRect(icon), bounds);
      await tester.pumpAndSettle();
      expect(tester.getRect(icon), bounds);
      expect(_fill(tester, AppIcons.metaverse), 1);
      expect(find.byType(FluxSelectionMotion), findsNothing);
    });
  }

  testWidgets('减少动态效果时直接显示选中状态', (tester) async {
    await _pump(tester, reducedMotion: true);
    await tester.tap(_icon(AppIcons.metaverse));
    await tester.pump();
    expect(_fill(tester, AppIcons.metaverse), 1);
    expect(_fill(tester, AppIcons.home), 0);
  });

  const original = [
    NavEntryIds.home,
    NavEntryIds.metaverse,
    NavEntryIds.chat,
    NavEntryIds.profile,
  ];

  for (final floating in [false, true]) {
    testWidgets('短按选择预览，按住其他入口直接提起并显示选中图文，取消后恢复，悬浮 $floating', (tester) async {
      await _pump(
        tester,
        editor: true,
        floating: floating,
        labelMode: FluxNavigationLabelMode.selected,
      );
      final profile = _previewItem(NavEntryIds.profile);
      final chat = _previewItem(NavEntryIds.chat);
      final chatLabel = find.descendant(
        of: chat,
        matching: find.text(_previewBar(tester).destinations[2].label),
      );
      final chatIcon = find.descendant(
        of: chat,
        matching: _icon(AppIcons.chat),
      );
      await tester.tap(profile);
      await tester.pumpAndSettle();
      expect(_previewBar(tester).selectedIndex, 3);
      expect(chatLabel, findsNothing);
      expect(_iconFill(tester, chatIcon), 0);

      final second = tester.getCenter(_previewItem(NavEntryIds.metaverse));
      final third = tester.getCenter(chat);
      final drag = await tester.startGesture(third);
      await tester.pump(const Duration(milliseconds: 300));
      expect(_previewBar(tester).showIndicator, isFalse);
      expect(_previewBar(tester).selectedIndex, 2);
      await tester.pumpAndSettle();
      // 只检查拖动项内的文字，避免命中底栏下方同名的操作提示。
      expect(chatLabel, findsOneWidget);
      expect(_iconFill(tester, chatIcon), 1);
      await drag.moveTo(second);
      await tester.pumpAndSettle();
      final neighbor = _inPreview(_icon(AppIcons.metaverse));
      expect(tester.getCenter(neighbor).dx, closeTo(third.dx, 1));
      _expectSavedOrder(tester, original);

      await drag.cancel();
      await tester.pumpAndSettle();
      expect(_previewBar(tester).showIndicator, isTrue);
      expect(_previewBar(tester).selectedIndex, 3);
      expect(tester.getCenter(neighbor).dx, closeTo(second.dx, 1));
      expect(tester.getCenter(chat).dx, closeTo(third.dx, 1));
      expect(chatLabel, findsNothing);
      expect(_iconFill(tester, chatIcon), 0);
      _expectSavedOrder(tester, original);
    });

    testWidgets('编辑预览横拖直接换位，松手才保存且首页固定，悬浮 $floating', (tester) async {
      await _pump(tester, editor: true, floating: floating);
      final home = _previewItem(NavEntryIds.home);
      final second = _previewItem(NavEntryIds.metaverse);
      final firstSlot = tester.getCenter(home);
      final secondSlot = tester.getCenter(second);
      final thirdSlot = tester.getCenter(_previewItem(NavEntryIds.chat));
      final lastSlot = tester.getCenter(_previewItem(NavEntryIds.profile));
      double iconX(AppIconSpec spec) =>
          tester.getCenter(_inPreview(_icon(spec))).dx;
      final fixed = await tester.startGesture(firstSlot);
      await fixed.moveBy(const Offset(30, 0));
      await tester.pump();
      await fixed.moveTo(lastSlot);
      await tester.pumpAndSettle();
      expect(iconX(AppIcons.home), closeTo(firstSlot.dx, 1));
      await fixed.up();
      await tester.pumpAndSettle();
      _expectSavedOrder(tester, original);

      // 不等待长按。跨过相邻格后，聊天先让位，末尾入口保持原位。
      final drag = await tester.startGesture(secondSlot);
      await drag.moveBy(const Offset(30, 0));
      await tester.pump();
      await drag.moveTo(Offset.lerp(secondSlot, thirdSlot, .8)!);
      await tester.pump();
      await drag.moveTo(thirdSlot);
      await tester.pumpAndSettle();
      expect(iconX(AppIcons.chat), closeTo(secondSlot.dx, 1));
      expect(iconX(AppIcons.profile), closeTo(lastSlot.dx, 1));
      _expectSavedOrder(tester, original);
      await drag.moveTo(Offset.lerp(thirdSlot, lastSlot, .8)!);
      await tester.pump();
      await drag.moveTo(lastSlot);
      await tester.pumpAndSettle();
      expect(iconX(AppIcons.profile), closeTo(thirdSlot.dx, 1));
      _expectSavedOrder(tester, original);
      await drag.up();
      await tester.pumpAndSettle();
      expect(iconX(AppIcons.metaverse), closeTo(lastSlot.dx, 1));
      _expectSavedOrder(tester, const [
        NavEntryIds.home,
        NavEntryIds.chat,
        NavEntryIds.profile,
        NavEntryIds.metaverse,
      ]);

      final back = await tester.startGesture(tester.getCenter(second));
      await back.moveBy(const Offset(-30, 0));
      await tester.pump();
      await back.moveTo(firstSlot);
      await tester.pumpAndSettle();
      expect(iconX(AppIcons.home), closeTo(firstSlot.dx, 1));
      await back.up();
      await tester.pumpAndSettle();
      expect(iconX(AppIcons.metaverse), closeTo(secondSlot.dx, 1));
      _expectSavedOrder(tester, original);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('从图标边缘快速拖动不丢起手位移，手指反向后当帧跟随', (tester) async {
    await _pump(tester, editor: true, floating: true);
    final item = _previewItem(NavEntryIds.metaverse);
    final center = tester.getCenter(item);
    final touch = await tester.startGesture(center.translate(12, 0));
    var expected = center.dx;
    for (final dx in [31.0, 18.0, -9.0, 68.0]) {
      await touch.moveBy(Offset(dx, 0));
      await tester.pump(const Duration(milliseconds: 8));
      expected += dx;
      expect(tester.getCenter(item).dx, closeTo(expected, .1));
    }
    await touch.cancel();
    await tester.pumpAndSettle();
    _expectSavedOrder(tester, original);
  });

  testWidgets('窄窗口横拖先滚动，按住拖至边缘可以排到屏外的末项', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    (int, int)? saved;
    await tester.pumpWidget(
      AppWindow(
        home: Center(
          child: SizedBox(
            width: 200,
            height: 56,
            child: SingleChildScrollView(
              controller: scroll,
              scrollDirection: Axis.horizontal,
              child: SizedBox(
                width: 336,
                child: NavigationPreviewSlots(
                  ids: [for (var i = 0; i < 6; i++) 'item-$i'],
                  onDragChanged: (_) {},
                  onReorder: (from, to) => saved = (from, to),
                  scrollable: true,
                  children: [for (var i = 0; i < 6; i++) Text('$i')],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final second = _previewItem('item-1');
    await tester.drag(second, const Offset(-65, 0));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    expect(saved, isNull);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    final touch = await tester.startGesture(tester.getCenter(second));
    await tester.pump(const Duration(milliseconds: 300));
    await touch.moveBy(const Offset(110, 0));
    await tester.pumpAndSettle();
    expect(scroll.offset, scroll.position.maxScrollExtent);
    expect(saved, isNull);
    await touch.up();
    await tester.pumpAndSettle();
    expect(saved, (1, 5));
  });

  testWidgets('拖动中更换预览布局时自动取消，下一次点选和排序仍然可用', (tester) async {
    await _pump(tester, editor: true, floating: true);
    final source = _previewItem(NavEntryIds.metaverse);
    final dest = _previewItem(NavEntryIds.chat);
    final container = ProviderScope.containerOf(
      tester.element(source),
      listen: false,
    );
    final drag = await tester.startGesture(tester.getCenter(source));
    await tester.pump(const Duration(milliseconds: 300));
    await drag.moveTo(tester.getCenter(dest));
    await tester.pumpAndSettle();
    expect(_previewBar(tester).showIndicator, isFalse);
    await container
        .read(preferencesProvider.notifier)
        .setBottomNavFloating(false);
    await tester.pumpAndSettle();
    await drag.up();
    await tester.pumpAndSettle();
    expect(_previewBar(tester).floating, isFalse);
    expect(_previewBar(tester).showIndicator, isTrue);
    expect(_previewBar(tester).selectedIndex, 0);
    _expectSavedOrder(tester, original);
    await tester.tap(dest);
    await tester.pumpAndSettle();
    expect(_previewBar(tester).selectedIndex, 2);
    await tester.drag(
      source,
      tester.getCenter(dest) - tester.getCenter(source),
    );
    await tester.pumpAndSettle();
    _expectSavedOrder(tester, const [
      NavEntryIds.home,
      NavEntryIds.chat,
      NavEntryIds.metaverse,
      NavEntryIds.profile,
    ]);
  });

  testWidgets('预览拖过相邻槽仅反馈一次，分界处轻微抖动不重复反馈', (tester) async {
    await _pump(tester, editor: true, floating: true);
    final messenger = tester.binding.defaultBinaryMessenger;
    var clicks = 0;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate' &&
          call.arguments == 'HapticFeedbackType.selectionClick') {
        clicks++;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final from = tester.getCenter(_previewItem(NavEntryIds.metaverse));
    final to = tester.getCenter(_previewItem(NavEntryIds.chat));
    final boundary = Offset.lerp(from, to, .5)!;
    final drag = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 300));
    clicks = 0;
    await drag.moveTo(to);
    await tester.pumpAndSettle();
    expect(clicks, 1);
    for (final dx in [1.0, -1.0, 1.0, -1.0]) {
      await drag.moveTo(boundary.translate(dx, 0));
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(clicks, 1);
    await drag.moveTo(from);
    await tester.pumpAndSettle();
    expect(clicks, 2);
    await drag.up();
    await tester.pumpAndSettle();
    expect(clicks, 2);
    _expectSavedOrder(tester, original);
  });

  testWidgets('取消横拖或拖回原位时恢复选中标记，不保存新顺序', (tester) async {
    await _pump(tester, editor: true, floating: true);
    final second = _previewItem(NavEntryIds.metaverse);
    for (final cancel in [true, false]) {
      final start = tester.getCenter(second);
      final gesture = await tester.startGesture(start);
      await gesture.moveBy(const Offset(26, 0));
      await tester.pump();
      await gesture.moveBy(const Offset(35, 0));
      await tester.pumpAndSettle();
      expect(_previewBar(tester).showIndicator, isFalse);
      if (cancel) {
        await gesture.cancel();
      } else {
        await gesture.moveTo(start);
        await tester.pump();
        await gesture.up();
      }
      await tester.pumpAndSettle();
      expect(_previewBar(tester).showIndicator, isTrue);
      _expectSavedOrder(tester, original);
    }
  });

  testWidgets('从底栏预览上下拖动滚动设置列表，不调整入口顺序', (tester) async {
    await _pump(tester, editor: true);
    final item = _previewItem(NavEntryIds.metaverse);
    final scroll = Scrollable.of(tester.element(item), axis: Axis.vertical);
    final drag = await tester.startGesture(tester.getCenter(item));
    await drag.moveBy(const Offset(3, -26));
    await tester.pump();
    // 先收起设置页的大标题，继续上移才会滚动正文。
    await drag.moveBy(const Offset(8, -114));
    await tester.pump();
    final up = scroll.position.pixels;
    expect(up, greaterThan(0));
    await drag.moveBy(const Offset(-4, 56));
    await tester.pump();
    expect(scroll.position.pixels, lessThan(up));
    await drag.up();
    await tester.pumpAndSettle();
    _expectSavedOrder(tester, original);
    expect(tester.takeException(), isNull);
  });

  testWidgets('底栏编辑只显示一份首页入口，切换操作时设置项不跳动', (tester) async {
    await _pump(tester, editor: true, floating: true);
    final labels = tester.element(find.byType(FluxNavigationBar)).l10n;
    final appearance = find.text(labels.bottomNav_labelMode);
    final originalPosition = tester.getTopLeft(appearance);
    expect(find.text(labels.bottomNav_editorTitle), findsNothing);
    expect(find.text('4 / 5'), findsOneWidget);
    for (final heading in [
      labels.bottomNav_appearanceGroup,
      labels.bottomNav_editorAvailable,
    ]) {
      expect(tester.getTopLeft(find.text(heading)).dx, originalPosition.dx);
    }
    expect(
      find.text(_previewBar(tester).destinations.first.label),
      findsOneWidget,
    );
    expect(_icon(AppIcons.home), findsOneWidget);
    expect(find.text(labels.bottomNav_editorPreviewHint), findsOneWidget);
    expect(find.text(labels.common_remove), findsNothing);
    await tester.tap(_previewItem(NavEntryIds.chat));
    await tester.pumpAndSettle();
    expect(find.text(labels.common_remove).hitTestable(), findsOneWidget);
    expect(tester.getTopLeft(appearance), originalPosition);
    await tester.tap(_previewItem(NavEntryIds.profile));
    await tester.pumpAndSettle();
    expect(find.text(labels.bottomNav_editorLockedHint), findsOneWidget);
    expect(find.text(labels.common_remove), findsNothing);
    expect(tester.getTopLeft(appearance), originalPosition);
  });

  testWidgets('编辑预览跟随文字与悬浮设置，切换选中入口不离开设置页', (tester) async {
    await _pump(tester, editor: true);
    final page = tester.element(find.byType(FluxNavigationBar));
    final labels = page.l10n;
    final scroll = Scrollable.of(page, axis: Axis.vertical);
    expect(_previewBar(tester).labelMode, FluxNavigationLabelMode.always);
    expect(_previewBar(tester).floating, isFalse);
    scroll.position.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    for (final label in [
      labels.bottomNav_labelSelected,
      labels.bottomNav_floating,
    ]) {
      final setting = find.text(label);
      await Scrollable.ensureVisible(tester.element(setting), alignment: .4);
      await tester.pumpAndSettle();
      await tester.tap(setting);
      await tester.pumpAndSettle();
    }
    scroll.position.jumpTo(0);
    await tester.pumpAndSettle();
    final bar = _previewBar(tester);
    expect(bar.labelMode, FluxNavigationLabelMode.selected);
    expect(bar.floating, isTrue);
    final home = _inPreview(find.text(bar.destinations.first.label));
    final chat = _inPreview(find.text(bar.destinations[2].label));
    expect(home, findsOneWidget);
    expect(chat, findsNothing);
    await tester.tap(_previewItem(NavEntryIds.chat));
    await tester.pumpAndSettle();
    expect(home, findsNothing);
    expect(chat, findsOneWidget);
    _expectSavedOrder(tester, original);
    expect(tester.takeException(), isNull);
  });

  testWidgets('编辑器预览可直接点选第五项，移除后图标回到候选列表', (tester) async {
    await _pump(tester, editor: true);
    for (final entry in NavEntryRegistry.buildAll()) {
      final icon = _icon(entry.icon);
      expect(
        original.contains(entry.id) ? _inPreview(icon) : icon,
        findsOneWidget,
        reason: entry.id,
      );
    }
    expect(_iconFill(tester, _inPreview(_icon(AppIcons.home))), 1);
    expect(_fill(tester, AppIcons.draft), 0);
    await tester.tap(_icon(AppIcons.draft));
    await tester.pumpAndSettle();
    _expectSavedOrder(tester, [...original, NavEntryIds.drafts]);
    expect(_previewBar(tester).destinations, hasLength(5));
    tester.view.physicalSize = const Size(320, 800);
    await tester.pumpAndSettle();
    for (final id in [...original, NavEntryIds.drafts]) {
      expect(_previewItem(id).hitTestable(), findsOneWidget);
    }
    final draft = _previewItem(NavEntryIds.drafts);
    expect(draft.hitTestable(), findsOneWidget);
    await tester.tap(draft);
    await tester.pumpAndSettle();
    expect(_iconFill(tester, _inPreview(_icon(AppIcons.draft))), 1);
    await tester.tap(find.text(S.current.common_remove));
    await tester.pumpAndSettle();
    _expectSavedOrder(tester, original);
    expect(draft, findsNothing);
    expect(_fill(tester, AppIcons.draft), 0);
  });
}
