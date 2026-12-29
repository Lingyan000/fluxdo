import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/navigation/nav_action_bus.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/widgets/layout/adaptive_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const screen = Size(390, 844);
  const safeBottom = 34.0;

  Future<void> pumpBar(
    WidgetTester tester, {
    FluxNavigationLabelMode? labelMode,
    double textScale = 1.0,
    int count = 5,
    int selectedIndex = 0,
    bool floating = true,
    ValueChanged<int>? onSelected,
    TextDirection direction = TextDirection.ltr,
  }) async {
    tester.view.physicalSize = screen;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({
      'pref_bottom_nav_floating': floating,
      if (labelMode != null) 'pref_bottom_nav_label_mode': labelMode.name,
      'pref_glass_enabled': true,
    });
    final prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: AppWindow(
          home: MediaQuery(
            data: MediaQueryData(
              size: screen,
              padding: const EdgeInsets.only(bottom: safeBottom),
              textScaler: TextScaler.linear(textScale),
            ),
            child: Directionality(
              textDirection: direction,
              child: FluxScaffold(
                extendBody: true,
                bottomNavigationBar: AdaptiveBottomNavigation(
                  selectedIndex: selectedIndex,
                  onDestinationSelected: onSelected ?? (_) {},
                  destinations: [
                    for (var i = 0; i < count; i++)
                      AdaptiveDestination(
                        id: 'id$i',
                        icon: const Icon(Symbols.home),
                        selectedIcon: const Icon(Symbols.home),
                        label: '标签$i',
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  /// 胶囊本体（ClipRSuperellipse 是最外层裁切，等于胶囊可见范围）
  RenderBox capsuleOf(WidgetTester tester) => tester.renderObject<RenderBox>(
    find
        .descendant(
          of: find.byType(AdaptiveBottomNavigation),
          matching: find.byType(ClipRSuperellipse),
        )
        .first,
  );

  testWidgets('滚动进度只在跨过图标切换阈值时重建选中图标', (tester) async {
    await pumpBar(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(AdaptiveBottomNavigation)),
      listen: false,
    );
    final progress = container.read(navScrollProgressProvider('id0').notifier);
    final normal = find.byKey(const ValueKey('nav-default'));
    final action = find.byKey(const ValueKey('nav-action-scrollToTop'));
    Widget switcherFor(Finder child) => tester.widget(
      find.ancestor(of: child, matching: find.byType(AnimatedSwitcher)).first,
    );

    final initial = switcherFor(normal);
    progress.state = navScrollIconThreshold - 1;
    await tester.pump();
    expect(switcherFor(normal), same(initial));

    progress.state = navScrollIconThreshold;
    await tester.pumpAndSettle();
    expect(normal, findsNothing);
    final switched = switcherFor(action);
    progress.state = navScrollIconThreshold + 500;
    await tester.pump();
    expect(switcherFor(action), same(switched));

    progress.state = 0;
    await tester.pumpAndSettle();
    expect(normal, findsOneWidget);
    expect(action, findsNothing);
  });

  testWidgets('带字态胶囊高 56，贴屏底 8 / 距左右 12', (tester) async {
    await pumpBar(tester);
    final box = capsuleOf(tester);
    expect(find.textContaining('标签'), findsNWidgets(5));
    expect(box.size.height, 56, reason: '带字时与贴底共用图文高度');
    final topLeft = box.localToGlobal(Offset.zero);
    expect(topLeft.dx, 12, reason: '带字五项留出最小外边距');
    expect(
      screen.height - (topLeft.dy + box.size.height),
      safeBottom + 8,
      reason: '安全区之外再让 8',
    );
  });

  testWidgets('无字态胶囊高 52，五项按内容居中', (tester) async {
    await pumpBar(tester, labelMode: FluxNavigationLabelMode.never);
    expect(capsuleOf(tester).size, const Size(312, 52));
  });

  testWidgets('大字号下带字态高度上浮，不裁标签', (tester) async {
    await pumpBar(tester, textScale: 2.0);
    expect(
      capsuleOf(tester).size.height,
      greaterThan(56),
      reason: '标签行高超出基准时补偿高度',
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('无字态高度不随字号变化', (tester) async {
    await pumpBar(
      tester,
      labelMode: FluxNavigationLabelMode.never,
      textScale: 2.0,
    );
    expect(capsuleOf(tester).size.height, 52);
  });

  testWidgets('宽屏不铺满：胶囊宽度受上限约束并居中', (tester) async {
    tester.view.physicalSize = const Size(1200, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    SharedPreferences.setMockInitialValues({
      'pref_bottom_nav_floating': true,
      'pref_glass_enabled': true,
    });
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: AppWindow(
          home: MediaQuery(
            data: const MediaQueryData(size: Size(1200, 900)),
            child: FluxScaffold(
              extendBody: true,
              bottomNavigationBar: AdaptiveBottomNavigation(
                selectedIndex: 0,
                onDestinationSelected: (_) {},
                destinations: [
                  for (var i = 0; i < 5; i++)
                    AdaptiveDestination(
                      id: 'id$i',
                      icon: const Icon(Symbols.home),
                      selectedIcon: const Icon(Symbols.home),
                      label: '标签$i',
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final box = capsuleOf(tester);
    expect(box.size.width, lessThan(1200), reason: '宽屏不拉满');
    final left = box.localToGlobal(Offset.zero).dx;
    expect(left, closeTo((1200 - box.size.width) / 2, 0.5), reason: '水平居中悬浮');
  });

  testWidgets('两项只占两格，选中与否均保留完整热区和朗读名称', (tester) async {
    await pumpBar(tester, labelMode: FluxNavigationLabelMode.never, count: 2);
    expect(capsuleOf(tester).size, const Size(132, 52));
    expect(find.text('标签0'), findsNothing);
    for (final label in ['标签0', '标签1']) {
      expect(find.bySemanticsLabel(label), findsOneWidget);
    }
    final buttons = find.descendant(
      of: find.byType(AdaptiveBottomNavigation),
      matching: find.byType(FluxPressable),
    );
    expect(buttons, findsNWidgets(2));
    expect(tester.getSize(buttons.first), const Size(60, 52));
    expect(tester.getSize(buttons.last), const Size(60, 52));
  });

  for (final floating in [false, true]) {
    testWidgets('横拖越过多个入口，反向后只提交松手处 floating=$floating', (tester) async {
      final calls = <int>[];
      await pumpBar(
        tester,
        labelMode: floating
            ? FluxNavigationLabelMode.never
            : FluxNavigationLabelMode.always,
        floating: floating,
        onSelected: calls.add,
      );
      final buttons = find.descendant(
        of: find.byType(AdaptiveBottomNavigation),
        matching: find.byType(FluxPressable),
      );
      final start = tester.getCenter(buttons.first);
      final target = tester.getCenter(buttons.at(2));
      final drag = await tester.startGesture(start);
      await drag.moveBy(const Offset(28, 1));
      await drag.moveTo(tester.getCenter(buttons.last));
      await tester.pump();
      expect(calls, isEmpty);
      expect(tester.getCenter(buttons.at(2)), target);
      await drag.moveTo(target);
      await tester.pump();
      expect(calls, isEmpty);
      await drag.up();
      await tester.pumpAndSettle();
      expect(calls, [2]);

      final cancel = await tester.startGesture(start);
      await cancel.moveTo(target);
      await tester.pump();
      await cancel.cancel();
      await tester.pumpAndSettle();
      final vertical = await tester.startGesture(start);
      await vertical.moveBy(const Offset(2, -34));
      await vertical.moveTo(target);
      await vertical.up();
      await tester.pumpAndSettle();
      expect(calls, [2]);
      await tester.tap(buttons.last);
      await tester.pumpAndSettle();
      expect(calls, [2, 4]);
    });
  }

  testWidgets('两项从右向左排列时仍按实际落点选择', (tester) async {
    final calls = <int>[];
    await pumpBar(
      tester,
      labelMode: FluxNavigationLabelMode.never,
      count: 2,
      direction: TextDirection.rtl,
      onSelected: calls.add,
    );
    final buttons = find.descendant(
      of: find.byType(AdaptiveBottomNavigation),
      matching: find.byType(FluxPressable),
    );
    final start = tester.getCenter(buttons.first);
    final end = tester.getCenter(buttons.last);
    expect(start.dx, greaterThan(end.dx));
    final drag = await tester.startGesture(start);
    await drag.moveTo(end);
    await tester.pump();
    expect(calls, isEmpty);
    await drag.up();
    await tester.pumpAndSettle();
    expect(calls, [1]);
  });

  testWidgets('滑回当前入口不触发回顶，之后直接点按仍可回顶', (tester) async {
    await pumpBar(tester, labelMode: FluxNavigationLabelMode.never, count: 2);
    final nav = find.byType(AdaptiveBottomNavigation);
    final container = ProviderScope.containerOf(
      tester.element(nav),
      listen: false,
    );
    final buttons = find.descendant(
      of: nav,
      matching: find.byType(FluxPressable),
    );
    final start = tester.getCenter(buttons.first);
    final drag = await tester.startGesture(start);
    await drag.moveTo(tester.getCenter(buttons.last));
    await tester.pump();
    await drag.moveTo(start);
    await drag.up();
    await tester.pump(const Duration(milliseconds: 400));
    expect(container.read(navActionBusProvider), isNull);
    await tester.tap(buttons.first);
    await tester.pump(const Duration(milliseconds: 400));
    final action = container.read(navActionBusProvider);
    expect(action?.targetId, 'id0');
    expect(action?.action, NavAction.scrollToTop);
  });
}
