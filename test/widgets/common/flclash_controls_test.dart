import 'dart:io';
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../helpers/button_group_finder.dart';

const _items = [
  FluxButtonGroupItem(
    value: 0,
    label: Text('发现应用'),
    icon: Icon(Symbols.explore_rounded),
  ),
  FluxButtonGroupItem(
    value: 1,
    label: Text('已收藏'),
    icon: Icon(Symbols.bookmark_rounded),
  ),
];

void main() {
  Widget host(
    Widget child, {
    bool reduced = false,
    TextDirection direction = TextDirection.ltr,
    double scale = 1,
  }) => AppWindow(
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        disableAnimations: reduced,
        textScaler: TextScaler.linear(scale),
      ),
      child: Directionality(textDirection: direction, child: child!),
    ),
    home: FluxScaffold(body: Center(child: child)),
  );

  Finder buttons() => buttonGroupSurfaces(find.byType(FluxButtonGroup<int>));

  Future<void> dragControlInPager(
    WidgetTester tester,
    Widget control,
    Finder target, {
    bool allowPageDrag = false,
  }) async {
    tester.view.gestureSettings = ui.GestureSettings(
      physicalTouchSlop: 8 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetGestureSettings);
    final pages = PageController();
    addTearDown(pages.dispose);
    await tester.pumpWidget(
      host(
        DirectionalPageView(
          controller: pages,
          children: [
            Center(child: control),
            const SizedBox.expand(),
          ],
        ),
      ),
    );
    final drag = await tester.startGesture(tester.getCenter(target));
    await drag.moveBy(const Offset(-5, 0));
    await drag.moveBy(const Offset(-6, 0));
    await drag.moveBy(const Offset(-40, 0));
    if (allowPageDrag) await drag.moveBy(const Offset(-80, 0));
    await tester.pump();
    expect(pages.page, allowPageDrag ? greaterThan(0) : equals(0));
    await drag.up();
    await tester.pumpAndSettle();
    expect(pages.page, 0);
  }

  testWidgets('小触摸阈值下慢拖开关只切换开关', (tester) async {
    final changes = <bool>[];
    await dragControlInPager(
      tester,
      FluxSwitch(value: true, onChanged: changes.add),
      find.byType(FluxSwitch),
    );
    expect(changes, [false]);
  });

  testWidgets('小触摸阈值下慢拖固定按钮组交给分页，短拖回落后仍可点选', (tester) async {
    final selections = <int>[];
    await dragControlInPager(
      tester,
      FluxButtonGroup<int>.connected(
        minTargetHeight: 0,
        items: _items,
        selected: 0,
        onSelected: selections.add,
      ),
      find.text('已收藏'),
      allowPageDrag: true,
    );
    expect(selections, isEmpty);
    await tester.tap(find.text('已收藏'));
    await tester.pumpAndSettle();
    expect(selections, [1]);
  });

  testWidgets('独立按钮形变不重复激活，保留长按和起手滚动', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var taps = 0, holds = 0;
    await tester.pumpWidget(
      host(
        ListView(
          controller: scroll,
          children: [
            const SizedBox(height: 80),
            Center(
              child: FluxElasticPress(
                child: FluxButton(
                  variant: FluxButtonVariant.tonal,
                  onPressed: () => taps++,
                  onLongPress: () => holds++,
                  child: const Text('Action'),
                ),
              ),
            ),
            const SizedBox(height: 1000),
          ],
        ),
      ),
    );
    final button = find.text('Action');
    final idle = tester.getRect(button);
    final gesture = await tester.startGesture(idle.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
    expect(tester.getRect(button).width, greaterThan(idle.width));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(button), idle);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.longPress(button);
    await tester.pumpAndSettle();
    await tester.drag(button, const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(20));
    expect([taps, holds], [1, 1]);
  });

  testWidgets('联排按钮选中时渐变颜色与圆角，按压只收内角，取消后复原', (tester) async {
    var selected = 0;
    var calls = 0;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, update) => SizedBox(
            width: 358,
            child: FluxButtonGroup<int>.connected(
              minTargetHeight: 0,
              items: _items,
              selected: selected,
              onSelected: (value) => update(() {
                selected = value;
                calls++;
              }),
            ),
          ),
        ),
      ),
    );
    final originalSize = tester.getSize(find.byType(FluxButtonGroup<int>));
    expect(originalSize.height, lessThanOrEqualTo(42));
    final before = tester.getRect(buttons().last);
    final neighbor = tester.getRect(buttons().first);
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('已收藏')),
    );
    await tester.pump(kPressTimeout);
    await tester.pump(const Duration(milliseconds: 160));
    expect(tester.getRect(buttons().last), before);
    final pressed = buttonGroupDecoration(tester, buttons().last);
    final corners = (pressed.shape as RoundedSuperellipseBorder).borderRadius
        .resolve(TextDirection.ltr);
    expect(corners.topLeft.x, inInclusiveRange(4, 5));
    expect(corners.topRight.x, 24);
    expect(tester.getRect(buttons().first), neighbor);
    expect(tester.getSize(find.byType(FluxButtonGroup<int>)), originalSize);
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(calls, 0);
    expect(tester.getRect(buttons().last).width, closeTo(before.width, .05));

    final initial = buttonGroupDecoration(tester, buttons().last).color!;
    await tester.tap(find.text('已收藏'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final middle = buttonGroupDecoration(tester, buttons().last);
    final scheme = FluxTheme.of(tester.element(buttons().last)).colorScheme;
    expect(middle.color, isNot(initial));
    expect(middle.color, isNot(scheme.primary));
    final middleShape = middle.shape as RoundedSuperellipseBorder;
    expect(
      middleShape.borderRadius.resolve(TextDirection.ltr).topLeft.x,
      greaterThan(8),
    );
    await tester.pumpAndSettle();
    expect(buttonGroupDecoration(tester, buttons().last).color, scheme.primary);
    expect(calls, 1);
    expect(tester.getSize(find.byType(FluxButtonGroup<int>)), originalSize);
  });

  testWidgets('联排按钮保留键盘激活和选中语义，RTL、大字体和关闭动效不溢出', (tester) async {
    final semantics = tester.ensureSemantics();
    var selected = 0;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, update) => SizedBox(
            width: 260,
            child: FluxButtonGroup<int>.connected(
              minTargetHeight: 0,
              items: _items,
              selected: selected,
              onSelected: (value) => update(() => selected = value),
            ),
          ),
        ),
        reduced: true,
        direction: TextDirection.rtl,
        scale: 2,
      ),
    );
    final focus = Focus.of(tester.element(find.text('已收藏')));
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(selected, 1);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is Semantics && widget.properties.selected == true,
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
    semantics.dispose();
  });

  testWidgets('联排按钮触摸或鼠标拖动时保持原位，反向拖回也不误触', (tester) async {
    for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
      var calls = 0;
      await tester.pumpWidget(
        host(
          SizedBox(
            width: 358,
            child: FluxButtonGroup<int>.connected(
              minTargetHeight: 0,
              items: _items,
              selected: 0,
              onSelected: (_) => calls++,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final rest = tester.getRect(buttons().last);
      final neighbor = tester.getRect(buttons().first);
      final groupSize = tester.getSize(find.byType(FluxButtonGroup<int>));
      final gesture = await tester.startGesture(rest.center, kind: kind);
      await tester.pumpAndSettle();
      for (final offset in const [
        Offset(60, 0),
        Offset(-60, 32),
        Offset(1000, 1000),
        Offset.zero,
      ]) {
        await gesture.moveTo(rest.center + offset);
        await tester.pump(const Duration(milliseconds: 32));
        expect(tester.getRect(buttons().last), rest);
        await tester.pumpAndSettle();
        expect(tester.getRect(buttons().last), rest);
        expect(tester.getRect(buttons().first), neighbor);
        expect(tester.getSize(find.byType(FluxButtonGroup<int>)), groupSize);
        expect(calls, 0);
      }
      await gesture.up();
      await tester.pumpAndSettle();
      expect(tester.getRect(buttons().last), rest);
      expect(calls, 0);
      await gesture.removePointer();
      // 拖动取消点击后，下一次正常点击仍只触发一次。
      await tester.tap(find.text('已收藏'));
      await tester.pumpAndSettle();
      expect(calls, 1);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('三项按钮组逐项拖过邻项时均不形变，LTR 与 RTL 一致', (tester) async {
    for (final direction in TextDirection.values) {
      var calls = 0;
      await tester.pumpWidget(
        host(
          SizedBox(
            width: 358,
            child: FluxButtonGroup<int>.connected(
              minTargetHeight: 0,
              items: const [
                FluxButtonGroupItem(value: 0, label: Text('规则')),
                FluxButtonGroupItem(value: 1, label: Text('全局')),
                FluxButtonGroupItem(value: 2, label: Text('直连')),
              ],
              selected: 0,
              onSelected: (_) => calls++,
            ),
          ),
          direction: direction,
        ),
      );
      await tester.pumpAndSettle();
      final group = find.byType(FluxButtonGroup<int>);
      final bounds = tester.getRect(group);
      final resting = [
        for (var i = 0; i < 3; i++) tester.getRect(buttons().at(i)),
      ];
      for (var active = 0; active < 3; active++) {
        final gesture = await tester.startGesture(resting[active].center);
        await tester.pumpAndSettle();
        for (final dx in [140.0, -140.0]) {
          await gesture.moveTo(resting[active].center + Offset(dx, 25));
          await tester.pumpAndSettle();
          expect(tester.getRect(group), bounds);
          for (var i = 0; i < 3; i++) {
            expect(tester.getRect(buttons().at(i)), resting[i]);
          }
        }
        await gesture.up();
        await tester.pumpAndSettle();
        for (var i = 0; i < 3; i++) {
          expect(tester.getRect(buttons().at(i)), resting[i]);
        }
        expect(calls, active);
        await tester.tap(buttons().at(active));
        await tester.pumpAndSettle();
        expect(calls, active + 1);
      }
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('多指、鼠标副键和减少动画下拖动保持原位且不误选', (tester) async {
    var calls = 0;
    var reduced = false;
    late StateSetter updateHost;
    await tester.pumpWidget(
      StatefulBuilder(
        builder: (context, update) {
          updateHost = update;
          return host(
            SizedBox(
              width: 358,
              child: FluxButtonGroup<int>.connected(
                minTargetHeight: 0,
                items: _items,
                selected: 0,
                onSelected: (_) => calls++,
              ),
            ),
            reduced: reduced,
            direction: TextDirection.rtl,
          );
        },
      ),
    );
    final rest = tester.getRect(buttons().last);
    final gesture = await tester.startGesture(rest.center, pointer: 21);
    await gesture.moveBy(const Offset(60, 0));
    await tester.pumpAndSettle();
    expect(tester.getRect(buttons().last), rest);
    final second = await tester.startGesture(rest.center, pointer: 22);
    await second.moveBy(const Offset(-80, -80));
    await second.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(buttons().last), rest);
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(buttons().last), rest);
    expect(calls, 0);

    final active = await tester.startGesture(rest.center, pointer: 23);
    await active.moveBy(const Offset(-60, 30));
    await tester.pumpAndSettle();
    updateHost(() => reduced = true);
    await tester.pump();
    expect(tester.getRect(buttons().last), rest);
    await active.moveBy(const Offset(120, 0));
    await active.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(buttons().last), rest);
    expect(calls, 0);

    updateHost(() => reduced = false);
    await tester.pump();
    final secondary = await tester.startGesture(
      rest.center,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await secondary.moveBy(const Offset(60, 20));
    await tester.pumpAndSettle();
    expect(tester.getRect(buttons().last), rest);
    await secondary.up();
    await secondary.removePointer();
    expect(calls, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('在固定按钮上纵拖可滚动外层列表，松手不选择', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var calls = 0;
    await tester.pumpWidget(
      host(
        ListView(
          controller: scroll,
          children: [
            const SizedBox(height: 200),
            FluxButtonGroup<int>.connected(
              minTargetHeight: 0,
              items: _items,
              selected: 0,
              onSelected: (_) => calls++,
            ),
            const SizedBox(height: 1200),
          ],
        ),
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.text('已收藏')),
    );
    await gesture.moveBy(const Offset(0, -30));
    await tester.pump(const Duration(milliseconds: 16));
    await gesture.moveBy(const Offset(0, -100));
    await tester.pump(const Duration(milliseconds: 16));
    expect(scroll.offset, greaterThan(50));
    expect(calls, 0);
    await gesture.up();
    await tester.pumpAndSettle();
    await tester.tap(find.text('已收藏'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    final removed = await tester.startGesture(
      tester.getCenter(find.text('已收藏')),
    );
    await removed.moveBy(const Offset(60, 0));
    await tester.pumpWidget(const SizedBox());
    await removed.moveBy(const Offset(0, -20));
    await removed.up();
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('高频拖动交给父级，不误触按钮或父级点击、长按', (tester) async {
    var selected = 0;
    var parentEvents = 0;
    var dragUpdates = 0;
    await tester.pumpWidget(
      host(
        GestureDetector(
          onTap: () => parentEvents++,
          onLongPress: () => parentEvents++,
          onPanUpdate: (_) => dragUpdates++,
          child: SizedBox(
            width: 358,
            child: FluxButtonGroup<int>.connected(
              minTargetHeight: 0,
              items: _items,
              selected: 0,
              onSelected: (_) => selected++,
            ),
          ),
        ),
      ),
    );
    final origin = tester.getCenter(find.text('已收藏'));
    final gesture = await tester.startGesture(origin);
    await gesture.moveBy(const Offset(30, 0));
    for (var frame = 0; frame < 12; frame++) {
      for (var event = 0; event < 20; event++) {
        await gesture.moveTo(origin + Offset(30 + frame * 3 + event / 20, 12));
      }
      await tester.pump(const Duration(milliseconds: 16));
    }
    await tester.pump(const Duration(milliseconds: 600));
    expect(dragUpdates, greaterThan(0));
    expect(selected, 0);
    expect(parentEvents, 0);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(selected, 0);
    expect(parentEvents, 0);
    await tester.tap(find.text('已收藏'));
    await tester.pumpAndSettle();
    expect(selected, 1);
    expect(parentEvents, 0);
  });

  testWidgets('菜单形变中内容保持文字比例，选项回调及禁用状态保持原语义', (tester) async {
    var selected = 0;
    var tapped = 0;
    await tester.pumpWidget(
      host(
        Align(
          alignment: Alignment.bottomRight,
          child: FluxMenuButton<int>(
            position: FluxMenuPosition.under,
            itemBuilder: (_) => [
              FluxMenuItem(
                value: 1,
                onTap: () => tapped++,
                child: const Text('Newest'),
              ),
              const FluxMenuItem(
                value: 2,
                enabled: false,
                child: Text('Disabled'),
              ),
            ],
            onSelected: (value) => selected = value,
            child: const Padding(
              padding: EdgeInsets.all(12),
              child: Text('Sort'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Sort'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    final movingText = tester.getRect(find.text('Newest'));
    await tester.pumpAndSettle();
    final finalText = tester.getRect(find.text('Newest'));
    expect(movingText.width / finalText.width, lessThan(.95));
    expect(
      movingText.height / movingText.width,
      closeTo(finalText.height / finalText.width, .01),
    );
    expect(movingText.top, isNot(closeTo(finalText.top, 1)));
    await tester.tap(find.text('Disabled'));
    await tester.pumpAndSettle();
    expect(selected, 0);
    await tester.tap(find.text('Newest'));
    await tester.pumpAndSettle();
    expect(selected, 1);
    expect(tapped, 1);
    expect(find.text('Newest'), findsNothing);
  });

  testWidgets('菜单展开中返回再打开不残留，减少动画时开关均立即完成', (tester) async {
    for (final reduced in [false, true]) {
      final navigator = GlobalKey<NavigatorState>();
      await tester.pumpWidget(
        AppWindow(
          navigatorKey: navigator,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
            child: child!,
          ),
          home: FluxScaffold(
            body: FluxMenuButton<int>(
              itemBuilder: (_) => const [
                FluxMenuItem(value: 1, child: Text('One')),
              ],
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      final beforeReverse = tester.getRect(find.text('One'));
      final route =
          ModalRoute.of(tester.element(find.text('One'))) as TransitionRoute;
      if (reduced) {
        expect(route.transitionDuration, Duration.zero);
        expect(route.reverseTransitionDuration, Duration.zero);
      }
      await navigator.currentState!.maybePop();
      await tester.pump();
      if (!reduced) {
        final afterReverse = tester.getRect(find.text('One'));
        expect(afterReverse.left, closeTo(beforeReverse.left, .1));
        expect(afterReverse.top, closeTo(beforeReverse.top, .1));
      }
      await tester.pumpAndSettle();
      expect(find.text('One'), findsNothing);
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('One').hitTestable(), findsOneWidget);
      await tester.tap(find.text('One'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('菜单子项选中关闭整链，自定义外壳与指定 Navigator 保持兼容', (tester) async {
    final nested = GlobalKey<NavigatorState>();
    var selected = 0;
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Row(
            children: [
              Builder(
                builder: (context) => FluxMenuButton<int>(
                  menuNavigatorKey: nested,
                  itemBuilder: (_) => const [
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
                  onSelected: (value) => selected = value,
                  child: const Text('Open'),
                ),
              ),
              Expanded(
                child: Navigator(
                  key: nested,
                  onGenerateRoute: (_) => InteractionPageRoute<void>(
                    builder: (_) => const SizedBox.expand(),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Child'));
    await tester.pumpAndSettle();
    expect(selected, 7);
    expect(find.text('More'), findsNothing);
    expect(nested.currentState!.canPop(), isFalse);

    final context = tester.element(find.text('Open'));
    final result = showFluxMenu<int>(
      context: context,
      position: const RelativeRect.fromLTRB(30, 60, 300, 300),
      animationAnchorRect: const Rect.fromLTWH(30, 30, 60, 30),
      surfaceBuilder: (_, child) => FluxSurface(
        key: const ValueKey('custom-menu-surface'),
        color: FluxSwatches.teal,
        child: child,
      ),
      items: const [FluxMenuItem(value: 9, child: Text('Custom'))],
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('custom-menu-surface')), findsOneWidget);
    await tester.tap(find.text('Custom'));
    await tester.pumpAndSettle();
    expect(await result, 9);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实公共组件的亮暗主题和交互帧预览', (tester) async {
    const directory = String.fromEnvironment('SHARED_CONTROL_PREVIEW_DIR');
    if (directory.isEmpty) return;
    final originalShadows = debugDisableShadows;
    debugDisableShadows = false;
    addTearDown(() => debugDisableShadows = originalShadows);
    await (FontLoader(
      'MaterialIcons',
    )..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'))).load();
    await (FontLoader(
      'MiSans',
    )..addFont(rootBundle.load('assets/fonts/MiSansVF.ttf'))).load();
    await (FontLoader(
          'packages/material_symbols_icons/${Symbols.apps_rounded.fontFamily}',
        )..addFont(
          rootBundle.load(
            'packages/material_symbols_icons/lib/fonts/MaterialSymbolsRounded.ttf',
          ),
        ))
        .load();
    tester.view.physicalSize = const Size(390, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final boundary = GlobalKey();
    final dragPointer = ValueNotifier<Offset?>(null);
    addTearDown(dragPointer.dispose);
    Future<void> capture(String name) async {
      await tester.runAsync(() async {
        final render =
            boundary.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final image = await render.toImage(pixelRatio: 2);
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        await Directory(directory).create(recursive: true);
        await File('$directory/$name.png')
            .writeAsBytes(data!.buffer.asUint8List());
        image.dispose();
      });
    }

    for (final brightness in Brightness.values) {
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      var selected = 0;
      await tester.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: AppWindow(
            debugShowCheckedModeBanner: false,
            builder: (context, child) => Stack(
              children: [
                child!,
                ValueListenableBuilder<Offset?>(
                  valueListenable: dragPointer,
                  builder: (context, position, _) => position == null
                      ? const SizedBox.shrink()
                      : Positioned(
                          left: position.dx - 7,
                          top: position.dy - 7,
                          child: IgnorePointer(
                            child: Container(
                              width: 14,
                              height: 14,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: FluxSwatches.white.withValues(alpha: .8),
                                border: Border.all(
                                  color: FluxSwatches.black54,
                                  width: 2,
                                ),
                              ),
                            ),
                          ),
                        ),
                ),
              ],
            ),
            theme: FluxThemeData.standard(
              fontFamily: 'MiSans',
              colorScheme: buildSeedPalette(
                seedColor: const Color(0xff74612c),
                brightness: brightness,
              ),
            ),
            home: FluxScaffold(
              body: Padding(
                padding: const EdgeInsets.fromLTRB(16, 32, 16, 16),
                child: StatefulBuilder(
                  builder: (context, update) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '公共组件预览',
                        style: FluxTheme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 24),
                      Text(
                        '联排选择按钮',
                        style: FluxTheme.of(context).textTheme.titleMedium,
                      ),
                      const SizedBox(height: 12),
                      FluxButtonGroup<int>.connected(
                        minTargetHeight: 0,
                        items: _items,
                        selected: selected,
                        onSelected: (value) => update(() => selected = value),
                      ),
                      const SizedBox(height: 20),
                      FluxButtonGroup<int>.connected(
                        minTargetHeight: 0,
                        items: const [
                          FluxButtonGroupItem(
                            value: 0,
                            label: Text('规则'),
                            icon: Icon(Symbols.rule_rounded),
                          ),
                          FluxButtonGroupItem(
                            value: 1,
                            label: Text('全局'),
                            icon: Icon(Symbols.language_rounded),
                          ),
                          FluxButtonGroupItem(
                            value: 2,
                            label: Text('直连'),
                            icon: Icon(Symbols.adjust_rounded),
                          ),
                        ],
                        selected: selected,
                        onSelected: (value) => update(() => selected = value),
                      ),
                      const SizedBox(height: 36),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text(
                            '下拉菜单',
                            style: FluxTheme.of(context).textTheme.titleMedium,
                          ),
                          FluxMenuButton<int>(
                            initialValue: 0,
                            position: FluxMenuPosition.under,
                            shape: RoundedSuperellipseBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                            itemBuilder: (_) => const [
                              FluxCheckedMenuItem(
                                value: 0,
                                checked: true,
                                child: Text('最新上线'),
                              ),
                              FluxCheckedMenuItem(
                                value: 1,
                                checked: false,
                                child: Text('最多使用'),
                              ),
                              FluxCheckedMenuItem(
                                value: 2,
                                checked: false,
                                child: Text('评分最高'),
                              ),
                              FluxSubmenuEntry<int>(
                                icon: AppIcon(Symbols.tune),
                                label: '更多排序',
                                children: [
                                  FluxSubmenuItem(
                                    value: 3,
                                    icon: AppIcon(Symbols.favorite),
                                    label: '收藏最多',
                                  ),
                                  FluxSubmenuItem(
                                    value: 4,
                                    icon: AppIcon(Symbols.update),
                                    label: '最近更新',
                                  ),
                                ],
                              ),
                            ],
                            child: const Padding(
                              padding: EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              child: Row(
                                children: [
                                  Text('最新上线'),
                                  SizedBox(width: 6),
                                  Icon(Symbols.sort_rounded, size: 20),
                                ],
                              ),
                            ),
                          ),
                        ],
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
      await capture('${brightness.name}-rest');
      final gesture = await tester.startGesture(
        tester.getCenter(find.text('已收藏')),
      );
      await tester.pump(kPressTimeout);
      await tester.pump(const Duration(milliseconds: 160));
      await capture('${brightness.name}-pressed');
      await gesture.up();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await capture('${brightness.name}-switching');
      await tester.pumpAndSettle();
      var dragFrame = 0;
      Future<void> captureDrag() => capture(
        '${brightness.name}-drag-${(dragFrame++).toString().padLeft(2, '0')}',
      );
      await captureDrag();
      final origin = tester.getCenter(find.text('全局'));
      dragPointer.value = origin;
      final drag = await tester.startGesture(origin);
      for (var frame = 0; frame < 5; frame++) {
        await tester.pump(const Duration(milliseconds: 40));
        await captureDrag();
      }
      for (var frame = 1; frame <= 6; frame++) {
        final position = origin + Offset(frame * 10, 0);
        dragPointer.value = position;
        await drag.moveTo(position);
        await tester.pump(const Duration(milliseconds: 40));
        await captureDrag();
      }
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 40));
        await captureDrag();
      }
      for (var frame = 1; frame <= 12; frame++) {
        final position = origin + Offset(60 - frame * 10, -frame.toDouble());
        dragPointer.value = position;
        await drag.moveTo(position);
        await tester.pump(const Duration(milliseconds: 40));
        await captureDrag();
      }
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 40));
        await captureDrag();
      }
      dragPointer.value = null;
      await drag.up();
      for (var frame = 0; frame < 15; frame++) {
        await tester.pump(const Duration(milliseconds: 40));
        await captureDrag();
      }
      await tester.pumpAndSettle();
      var menuFrame = 0;
      Future<void> captureMenuPress() => capture(
        '${brightness.name}-menu-press-${(menuFrame++).toString().padLeft(2, '0')}',
      );
      await captureMenuPress();
      final menuOrigin = tester.getCenter(find.text('最新上线'));
      dragPointer.value = menuOrigin;
      final menuPress = await tester.startGesture(menuOrigin);
      await tester.pump();
      for (var frame = 0; frame < 7; frame++) {
        await tester.pump(const Duration(milliseconds: 40));
        await captureMenuPress();
      }
      Future<void> slideMenu(String label) async {
        final start = dragPointer.value!;
        final end = tester.getCenter(find.text(label));
        for (var frame = 1; frame <= 6; frame++) {
          final position = Offset.lerp(start, end, frame / 6)!;
          dragPointer.value = position;
          await menuPress.moveTo(position);
          await tester.pump(const Duration(milliseconds: 40));
          await captureMenuPress();
        }
      }

      await slideMenu('最多使用');
      await slideMenu('更多排序');
      for (var frame = 0; frame < 18; frame++) {
        await tester.pump(const Duration(milliseconds: 40));
        await captureMenuPress();
      }
      await slideMenu('最近更新');
      dragPointer.value = null;
      await menuPress.up();
      for (var frame = 0; frame < 9; frame++) {
        await tester.pump(const Duration(milliseconds: 40));
        await captureMenuPress();
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('最新上线'));
      await tester.pump();
      await capture('${brightness.name}-menu-frame-00');
      for (var frame = 1; frame <= 7; frame++) {
        await tester.pump(const Duration(milliseconds: 40));
        await capture('${brightness.name}-menu-frame-0$frame');
      }
      await tester.pumpAndSettle();
      final menuContext = tester.element(find.text('最多使用'));
      Navigator.of(menuContext).pop();
      await tester.pump();
      for (var frame = 8; frame <= 13; frame++) {
        await tester.pump(const Duration(milliseconds: 40));
        await capture(
          '${brightness.name}-menu-frame-${frame.toString().padLeft(2, '0')}',
        );
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('最新上线'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 60));
      await capture('${brightness.name}-menu-opening');
      await tester.pumpAndSettle();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.text('最多使用')));
      await tester.pumpAndSettle();
      await capture('${brightness.name}-menu-open');
      await mouse.removePointer();
      expect(tester.takeException(), isNull);
    }
    debugDisableShadows = originalShadows;
  });
}
