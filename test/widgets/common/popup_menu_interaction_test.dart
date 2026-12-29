import 'dart:ui' show GestureSettings;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Widget host(Widget child, {bool reduced = false}) => AppWindow(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
      child: child!,
    ),
    home: FluxScaffold(
      body: Align(
        alignment: Alignment.topCenter,
        child: Padding(padding: const EdgeInsets.only(top: 60), child: child),
      ),
    ),
  );

  Widget menu({
    ValueChanged<int>? onSelected,
    VoidCallback? onTap,
    bool feedback = true,
    List<FluxMenuEntry<int>>? items,
  }) => FluxMenuButton<int>(
    enableFeedback: feedback,
    position: FluxMenuPosition.under,
    itemBuilder: (_) =>
        items ??
        [
          FluxMenuItem(value: 1, onTap: onTap, child: const Text('One')),
          const FluxMenuItem(value: 2, enabled: false, child: Text('Disabled')),
          FluxMenuItem(value: 3, onTap: onTap, child: const Text('Three')),
        ],
    onSelected: onSelected,
    child: const Padding(padding: EdgeInsets.all(12), child: Text('Open')),
  );

  testWidgets('图标入口与菜单联动，选中或取消均等退场结束再复位', (tester) async {
    await tester.pumpWidget(
      host(
        FluxMenuButton<int>(
          icon: AppIcon(AppIcons.moreVert),
          position: FluxMenuPosition.under,
          itemBuilder: (_) => const [
            FluxMenuItem(value: 1, child: Text('One')),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final icon = find.byType(FluxIconButton);
    final bounds = tester.getRect(icon);
    void expectOpen(bool expanded) {
      expect(tester.getRect(icon), bounds);
      expect(tester.widget<FluxIconButton>(icon).selected == true, expanded);
      expect(
        find.ancestor(
          of: icon,
          matching: find.byWidgetPredicate(
            (w) => w is Semantics && w.properties.expanded == expanded,
          ),
        ),
        findsOneWidget,
      );
    }

    for (final select in [true, false]) {
      expectOpen(false);
      await tester.tap(icon);
      await tester.pumpAndSettle();
      expectOpen(true);
      if (select) {
        await tester.tap(find.text('One'));
      } else {
        await tester.binding.handlePopRoute();
      }
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      expectOpen(true);
      await tester.pumpAndSettle();
      expectOpen(false);
    }
  });

  Widget toolbarMenu(List<int> values) => Padding(
    padding: const EdgeInsetsDirectional.only(end: 12),
    child: Align(
      alignment: AlignmentDirectional.topEnd,
      child: FluxBarActionGroup.actions([
        FluxIconButton(
          icon: AppIcon(AppIcons.search, key: const ValueKey('tool-search')),
          onPressed: () {},
        ),
        FluxMenuButton<int>(
          icon: AppIcon(AppIcons.moreVert, key: const ValueKey('tool-more')),
          headerActions: [
            for (final i in [1, 2, 3])
              FluxMenuAction(
                icon: AppIcon(AppIcons.bookmark, key: ValueKey(i)),
                onTap: () => values.add(i),
              ),
          ],
          itemBuilder: (_) => const [
            FluxMenuItem(value: 4, child: Text('Read')),
          ],
          onSelected: values.add,
        ),
      ]),
    ),
  );

  testWidgets('同一工具栏按实际输入展开，触摸从按钮原位展开，鼠标保留原入口', (tester) async {
    final calls = <int>[];
    final button = find.byType(FluxMenuButton<int>);
    final group = find.byType(FluxBarActionGroup);
    await tester.pumpWidget(host(toolbarMenu(calls)));
    await tester.pumpAndSettle();
    final rect = tester.getRect(group);
    final origin = tester.getCenter(button);
    final first = find.byKey(const ValueKey(1));
    final last = find.byKey(const ValueKey(3));
    for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
      final gesture = await tester.startGesture(origin, kind: kind);
      await tester.pumpAndSettle();
      expect(tester.getRect(group), rect);
      expect(tester.getCenter(first).dx, lessThan(rect.left));
      if (kind == PointerDeviceKind.touch) {
        expect(tester.getCenter(last).dy, lessThan(rect.bottom));
        expect(tester.getRect(last).inflate(10).contains(origin), isTrue);
      } else {
        expect(tester.getCenter(last).dy, greaterThan(rect.bottom));
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      await tester.tap(last);
      await tester.pumpAndSettle();
      expect(calls, [3]);
      calls.clear();
      expect(tester.getRect(group), rect);
      expect(button.hitTestable(), findsOneWidget);
    }
  });

  testWidgets('第二次按下跨过退场结束，抬手仍从整组展开且只打开一次', (tester) async {
    final calls = <int>[];
    await tester.pumpWidget(host(toolbarMenu(calls)));
    await tester.pumpAndSettle();
    final button = find.byType(FluxMenuButton<int>);
    final origin = tester.getCenter(button);
    final group = tester.getRect(find.byType(FluxBarActionGroup));
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Read'), findsOneWidget);
    final next = await tester.startGesture(origin);
    await tester.pumpAndSettle();
    await next.up();
    await tester.pumpAndSettle();
    expect(find.text('Read'), findsOneWidget);
    final last = find.byKey(const ValueKey(3));
    expect(tester.getCenter(last).dy, lessThan(group.bottom));
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(calls, [3]);
    expect(find.text('Read'), findsNothing);
  });

  testWidgets('菜单接管整颗胶囊绘制，原按钮布局保持稳定，收回后恢复命中', (tester) async {
    await tester.pumpWidget(host(toolbarMenu([])));
    await tester.pumpAndSettle();
    final group = find.byType(FluxBarActionGroup);
    final search = find.byKey(const ValueKey('tool-search'));
    final more = find.byKey(const ValueKey('tool-more'));
    final button = find.byType(FluxMenuButton<int>);
    final hitBounds = tester.getRect(group);
    // 触控格是 48，菜单首帧从实际绘制的 44 高胶囊展开。
    expect(hitBounds.height, 48);
    final origin = hitBounds.deflate(2);
    final left = tester.getRect(search);
    final right = tester.getRect(more);
    final items = find.byType(SingleChildScrollView);

    void expectInFlight() {
      expect(tester.getRect(group), hitBounds);
      expect(tester.getRect(search), left);
      expect(tester.getRect(more), right);
      final frame = tester.getRect(items);
      expect(frame.width, greaterThan(origin.width));
      expect(frame.top, inInclusiveRange(origin.top, origin.center.dy));
      final first = tester.getRect(find.byKey(const ValueKey(1)));
      expect(first.top, greaterThanOrEqualTo(origin.top));
    }

    await tester.tap(button);
    await tester.pump();
    final trigger = find.descendant(
      of: button,
      matching: find.byType(FluxIconButton),
    );
    expect(tester.widget<FluxIconButton>(trigger).selected, isNull);
    expect(tester.getRect(items).top, closeTo(origin.top, .01));
    expect(tester.getRect(items).width, closeTo(origin.width, .01));
    expect(tester.getCenter(items).dx, closeTo(origin.center.dx, .01));
    await tester.pump(const Duration(milliseconds: 36));
    expectInFlight();
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    expectInFlight();
    // 路由值到达零后，下一帧释放浮层。
    await tester.pump(const Duration(milliseconds: 96));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump();
    expect(find.text('Read'), findsNothing, reason: '退场结束时应立即把命中还给原按钮');
    await tester.pumpAndSettle();
    expect(tester.getRect(search), left);
    expect(tester.getRect(more), right);
    expect(button.hitTestable(), findsOneWidget);
  });

  testWidgets('首次拖选滑回入口不误触，二次点击和跨格拖选仍然有效', (tester) async {
    tester.view.gestureSettings = GestureSettings(
      physicalTouchSlop: 6 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetGestureSettings);
    for (final reduced in [false, true]) {
      final calls = <int>[];
      await tester.pumpWidget(host(toolbarMenu(calls), reduced: reduced));
      await tester.pumpAndSettle();
      final origin = tester.getCenter(find.byType(FluxMenuButton<int>));
      final first = find.byKey(const ValueKey(1));
      final press = await tester.startGesture(origin);
      await tester.pumpAndSettle();
      await press.moveBy(const Offset(-10, 8));
      await tester.pumpAndSettle();
      await press.moveTo(tester.getCenter(first));
      await tester.pumpAndSettle();
      await press.moveTo(origin + const Offset(-8, 10));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 450));
      await press.up();
      await tester.pumpAndSettle();
      expect(calls, isEmpty);
      expect(find.text('Read'), findsOneWidget);
      await tester.tapAt(origin + const Offset(-8, 10));
      await tester.pumpAndSettle();
      expect(calls, [3]);
      final drag = await tester.startGesture(origin);
      await tester.pumpAndSettle();
      await drag.moveTo(tester.getCenter(first));
      await tester.pumpAndSettle();
      await drag.up();
      await tester.pumpAndSettle();
      expect(calls, [3, 1]);
      expect(find.text('Read'), findsNothing);
    }
  });

  testWidgets('工具栏展开中返回不跳到终态，移除入口也可安全完成退场', (tester) async {
    final calls = <int>[];
    final show = ValueNotifier(true);
    addTearDown(show.dispose);
    await tester.pumpWidget(
      host(
        ValueListenableBuilder<bool>(
          valueListenable: show,
          builder: (_, shown, _) =>
              shown ? toolbarMenu(calls) : const SizedBox(),
        ),
      ),
    );
    final button = find.byType(FluxMenuButton<int>);
    final first = find.byKey(const ValueKey(1));
    for (final remove in [false, true]) {
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 110));
      final before = tester.getRect(first);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(tester.getRect(first), before);
      if (remove) show.value = false;
      await tester.pumpAndSettle();
      expect(first, findsNothing);
      expect(calls, isEmpty);
      expect(tester.takeException(), isNull);
      if (!remove) expect(button.hitTestable(), findsOneWidget);
    }
  });

  testWidgets('触摸与鼠标从入口连续划选，回调只执行一次，触觉反馈可关闭', (tester) async {
    var haptics = 0;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'HapticFeedback.vibrate') haptics++;
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
      final values = <int>[];
      var taps = 0;
      await tester.pumpWidget(
        host(
          menu(
            onSelected: values.add,
            onTap: () => taps++,
            feedback: kind == PointerDeviceKind.touch,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final beforeHaptics = haptics;
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Open')),
        kind: kind,
      );
      await tester.pumpAndSettle();
      expect(find.text('One'), findsOneWidget);
      await gesture.moveTo(tester.getCenter(find.text('One')));
      await tester.pumpAndSettle();
      final pressed = tester.getRect(find.text('One'));
      await gesture.moveTo(tester.getCenter(find.text('Three')));
      await tester.pumpAndSettle();
      expect(
        tester.getRect(find.text('One')).top,
        isNot(closeTo(pressed.top, .1)),
      );
      await gesture.up();
      await tester.pumpAndSettle();
      expect(values, [3]);
      expect(taps, 1);
      expect(find.text('Three'), findsNothing);
      expect(
        haptics - beforeHaptics,
        kind == PointerDeviceKind.touch ? greaterThan(0) : 0,
      );
      await gesture.removePointer();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('菜单内跨行划选只激活落点，禁用项、分隔线和滑出不会误选', (tester) async {
    final values = <int>[];
    await tester.pumpWidget(host(menu(onSelected: values.add)));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    var gesture = await tester.startGesture(tester.getCenter(find.text('One')));
    await gesture.moveTo(tester.getCenter(find.text('Disabled')));
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(values, isEmpty);
    expect(find.text('Three'), findsOneWidget);
    gesture = await tester.startGesture(tester.getCenter(find.text('One')));
    await gesture.moveTo(const Offset(20, 550));
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(values, isEmpty);
    gesture = await tester.startGesture(tester.getCenter(find.text('One')));
    await gesture.moveTo(tester.getCenter(find.text('Three')));
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(values, [3]);
  });

  testWidgets('按住入口停留展开子菜单，再划入子项，整条菜单链只选择一次', (tester) async {
    final values = <int>[];
    await tester.pumpWidget(
      host(
        menu(
          onSelected: values.add,
          items: const [
            FluxMenuItem(value: 1, child: Text('One')),
            FluxSubmenuEntry<int>(
              icon: AppIcon(Symbols.settings),
              label: 'More',
              children: [
                FluxSubmenuItem(
                  value: 8,
                  icon: AppIcon(Symbols.check),
                  label: 'Child A',
                ),
                FluxSubmenuItem(
                  value: 9,
                  icon: AppIcon(Symbols.star),
                  label: 'Child B',
                ),
              ],
            ),
          ],
        ),
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Open')),
    );
    await tester.pumpAndSettle();
    await gesture.moveTo(tester.getCenter(find.text('More')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(find.text('Child B'), findsOneWidget);
    expect(values, isEmpty);
    await gesture.moveTo(tester.getCenter(find.text('Child B')));
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(values, [9]);
    expect(find.text('Child B'), findsNothing);
    expect(find.text('More'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('菜单内部长列表仍能滚动，不触发划选；入口上的快速滚动不打开菜单', (tester) async {
    tester.view.gestureSettings = GestureSettings(
      physicalTouchSlop: 8 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetGestureSettings);
    var calls = 0;
    final pageScroll = ScrollController();
    addTearDown(pageScroll.dispose);
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 300,
          child: ListView(
            controller: pageScroll,
            children: [
              menu(onSelected: (_) => calls++),
              const SizedBox(height: 1500),
            ],
          ),
        ),
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Open')),
    );
    // 斜移已超过点击容差，纵向列表还在等起手。
    await gesture.moveBy(const Offset(7, -7));
    await tester.pump(kPressTimeout);
    await tester.pump();
    expect(find.text('One'), findsNothing);
    await gesture.moveBy(const Offset(0, -23));
    await gesture.moveBy(const Offset(0, -100));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(pageScroll.offset, greaterThan(40));
    expect(find.text('One'), findsNothing);
    await tester.pumpWidget(
      host(
        menu(
          onSelected: (_) => calls++,
          items: [
            for (var i = 0; i < 30; i++)
              FluxMenuItem(value: i, child: Text('Item $i')),
          ],
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final scroller = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(SingleChildScrollView),
            matching: find.byType(Scrollable),
          )
          .last,
    );
    await tester.drag(find.text('Item 4'), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(scroller.position.pixels, greaterThan(60));
    expect(calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('取消按压不执行选项，关闭减少动画与移除入口后可安全收起', (tester) async {
    var calls = 0;
    final showSource = ValueNotifier(true);
    addTearDown(showSource.dispose);
    for (final reduced in [false, true]) {
      showSource.value = true;
      await tester.pumpWidget(
        host(
          ValueListenableBuilder<bool>(
            valueListenable: showSource,
            builder: (_, shown, _) =>
                shown ? menu(onSelected: (_) => calls++) : const SizedBox(),
          ),
          reduced: reduced,
        ),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('Open')),
      );
      await tester.pumpAndSettle();
      await gesture.moveTo(tester.getCenter(find.text('Three')));
      await tester.pumpAndSettle();
      await gesture.cancel();
      await tester.pumpAndSettle();
      expect(calls, 0);
      final route =
          ModalRoute.of(tester.element(find.text('One'))) as TransitionRoute;
      if (reduced) expect(route.transitionDuration, Duration.zero);
      showSource.value = false;
      await tester.pump();
      Navigator.of(tester.element(find.text('One'))).pop();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('入口保留键盘激活，收回期间不重复打开，完成后可以再次打开', (tester) async {
    await tester.pumpWidget(host(menu()));
    await tester.pumpAndSettle();
    final focus = Focus.of(tester.element(find.text('Open')));
    focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('One'), findsOneWidget);
    Navigator.of(tester.element(find.text('One'))).pop();
    await tester.pump();
    final sourceInk = tester.widget<FluxPressable>(
      find.descendant(
        of: find.byType(FluxMenuButton<int>),
        matching: find.byType(FluxPressable),
      ),
    );
    sourceInk.onTap!();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(find.text('One'), findsNothing);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('One'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('已打开菜单里按住子菜单入口也能连续选择，原行不重复打开子菜单', (tester) async {
    var calls = 0;
    await tester.pumpWidget(
      host(
        menu(
          onSelected: (_) => calls++,
          items: const [
            FluxSubmenuEntry<int>(
              icon: AppIcon(Symbols.settings),
              label: 'More',
              children: [
                FluxSubmenuItem(
                  value: 7,
                  icon: AppIcon(Symbols.check),
                  label: 'Child',
                ),
              ],
            ),
          ],
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('More')),
    );
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
    expect(find.text('Child'), findsOneWidget);
    await gesture.moveTo(tester.getCenter(find.text('Child')));
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('Child'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('划选期间第二根手指不会触发另一项，原指针取消后恢复', (tester) async {
    final values = <int>[];
    await tester.pumpWidget(host(menu(onSelected: values.add)));
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('Open')),
      pointer: 11,
    );
    await tester.pumpAndSettle();
    await gesture.moveTo(tester.getCenter(find.text('One')));
    await tester.pumpAndSettle();
    final second = await tester.startGesture(
      tester.getCenter(find.text('Three')),
      pointer: 12,
    );
    await second.up();
    await tester.pumpAndSettle();
    expect(values, isEmpty);
    await gesture.cancel();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Three'));
    await tester.pumpAndSettle();
    expect(values, [3]);
  });
}
