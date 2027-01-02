import 'dart:ui' show PointerDeviceKind, Tristate;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Widget _host(
  Widget body, {
  bool reduced = true,
  double scale = 1,
  FluxDensity density = FluxDensity.touch,
  TextDirection direction = TextDirection.ltr,
}) => WidgetsApp(
  color: testTheme.colors.surface,
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(
      context,
    ).copyWith(reduceMotion: reduced, textScaler: TextScaler.linear(scale)),
    child: FluxTheme(
      data: testTheme.copyWith(density: density),
      child: FluxControlLabels(
        back: '返回',
        close: '关闭',
        delete: '删除',
        dismiss: '取消',
        menu: '菜单',
        showMenu: '打开菜单',
        dismissMenu: '关闭菜单',
        child: child!,
      ),
    ),
  ),
  home: Directionality(
    textDirection: direction,
    child: Center(child: body),
  ),
);

void main() {
  Widget options(
    Set<int> values,
    ValueChanged<Set<int>>? onChanged, {
    bool rtl = false,
  }) => _host(
    SizedBox(
      width: 240,
      child: FluxMultiButtonGroup<int>(
        selected: values,
        onChanged: onChanged,
        items: [
          for (var i = 0; i < 3; i++)
            FluxButtonGroupItem(value: i, label: Text('格式$i'), enabled: i != 1),
        ],
      ),
    ),
    direction: rtl ? TextDirection.rtl : TextDirection.ltr,
  );
  testWidgets('多选受宿主控制，允许空集合，禁用项不响应且语义独立', (tester) async {
    final received = <Set<int>>[];
    const initial = {0};
    await tester.pumpWidget(options(initial, received.add));
    final first = find.text('格式0');
    final last = find.text('格式2');
    final disabled = find.text('格式1');
    final start = tester.getRect(last);
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(received, [
      {0, 2},
    ]);
    expect(
      tester.getSemantics(last).flagsCollection.isToggled,
      Tristate.isFalse,
    );
    await tester.pumpWidget(options(received.last, received.add));
    await tester.pumpAndSettle();
    for (final button in [first, last]) {
      final flags = tester.getSemantics(button).flagsCollection;
      expect(flags.isToggled, Tristate.isTrue);
      expect(flags.isInMutuallyExclusiveGroup, isFalse);
    }
    expect(tester.getRect(last), start);
    await tester.tap(disabled);
    expect(received.length, 1);
    await tester.tap(first);
    expect(received.last, {2});
    await tester.pumpWidget(options(received.last, received.add));
    await tester.tap(last);
    expect(received.last, isEmpty);
    await tester.pumpWidget(options(initial, null));
    await tester.tap(last);
    expect(received.length, 3);
    expect(initial, {0});
  });

  testWidgets('反向布局按视觉顺序移动，跳过禁用项，回车只触发一次', (tester) async {
    final received = <Set<int>>[];
    await tester.pumpWidget(options({0}, received.add, rtl: true));
    Focus.of(tester.element(find.text('格式0'))).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('格式2'))).hasFocus, isTrue);
    expect(received, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(received, [
      {0, 2},
    ]);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('格式0'))).hasFocus, isTrue);
  });

  testWidgets('按实际热区收纳溢出项，菜单保留开关状态和禁用条件', (tester) async {
    final calls = <int>[];
    Widget sample(FluxDensity density, double width) => _host(
      SizedBox(
        width: width,
        child: FluxOverflowActions(
          moreLabel: '更多',
          actions: [
            for (var i = 0; i < 4; i++)
              FluxToolbarAction(
                icon: const SizedBox.square(dimension: 16),
                key: ValueKey(i),
                label: '操作$i',
                selected: i == 2 ? true : null,
                onPressed: i == 3 ? null : () => calls.add(i),
              ),
          ],
        ),
      ),
      density: density,
    );
    await tester.pumpWidget(sample(FluxDensity.touch, 160));
    expect(find.byKey(const ValueKey(1)), findsOneWidget);
    expect(find.byKey(const ValueKey(2)), findsNothing);
    await tester.tap(find.byType(FluxMenuButton<FluxToolbarAction>));
    await tester.pumpAndSettle();
    expect(find.text('操作2'), findsOneWidget);
    final checked = tester.widget<FluxCheckedMenuItem<FluxToolbarAction>>(
      find.byType(FluxCheckedMenuItem<FluxToolbarAction>),
    );
    expect(checked.checked, isTrue);
    await tester.tap(find.text('操作3'));
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.tap(find.text('操作2'));
    await tester.pumpAndSettle();
    expect(calls, [2]);
    await tester.pumpWidget(sample(FluxDensity.compact, 160));
    expect(find.byKey(const ValueKey(3)), findsOneWidget);
    expect(find.byType(FluxMenuButton<FluxToolbarAction>), findsNothing);
    for (final width in [48.0, 44.0]) {
      await tester.pumpWidget(sample(FluxDensity.touch, width));
      expect(find.byKey(const ValueKey(0)), findsNothing);
      final more = find.byType(FluxMenuButton<FluxToolbarAction>);
      expect(tester.getSize(more), Size(width, 48));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('极窄容器可以横向滚动到更多操作，不截掉常驻工具', (tester) async {
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 116,
          child: FluxFloatingToolbar(
            leading: const SizedBox(width: 150, child: Text('常驻')),
            actions: [
              for (final name in ['居中', '清除'])
                FluxToolbarAction(
                  label: name,
                  icon: const SizedBox.square(dimension: 16),
                  onPressed: () {},
                ),
            ],
            moreLabel: '更多',
          ),
        ),
      ),
    );
    expect(find.text('常驻'), findsOneWidget);
    final more = find.byType(FluxMenuButton<FluxToolbarAction>);
    expect(more.hitTestable(), findsNothing);
    await tester.drag(find.byType(FluxFloatingToolbar), const Offset(-160, 0));
    await tester.pumpAndSettle();
    expect(more.hitTestable(), findsOneWidget);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text('居中'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('图文工具栏同一热区只朗读一次，键盘和触控保留选中与禁用状态', (tester) async {
    var calls = 0;
    final actions = [
      FluxToolbarAction(
        key: const ValueKey(0),
        label: '分享',
        icon: const SizedBox(key: ValueKey('分享图标')),
        onPressed: () => calls++,
        selected: true,
      ),
      const FluxToolbarAction(
        key: ValueKey(1),
        label: '删除',
        icon: SizedBox(),
        onPressed: null,
      ),
    ];
    final toolbar = find.byType(FluxFloatingToolbar);
    await tester.pumpWidget(
      _host(FluxFloatingToolbar(actions: actions, moreLabel: '更多')),
    );
    expect(find.text('分享'), findsNothing);
    expect(tester.getSize(toolbar), const Size(116, 60));
    expect(find.byType(BackdropFilter), findsNothing);
    await tester.pumpWidget(
      _host(
        FluxFloatingToolbar(
          actions: actions,
          moreLabel: '更多',
          showLabels: true,
        ),
        direction: TextDirection.rtl,
      ),
    );
    final share = find.byKey(const ValueKey(0));
    final delete = find.byKey(const ValueKey(1));
    expect(tester.getSize(toolbar), const Size(180, 54));
    expect(tester.getSize(share), const Size(82, 54));
    expect(
      tester.getTopLeft(delete) - tester.getTopLeft(toolbar),
      const Offset(8, 0),
    );
    expect(
      tester.getCenter(share).dx,
      greaterThan(tester.getCenter(delete).dx),
    );
    expect(
      tester.getBottomLeft(find.byKey(const ValueKey('分享图标'))).dy,
      tester.getTopLeft(find.text('分享')).dy,
    );
    expect(
      find.semantics.byLabel('分享').evaluate().single,
      isSemantics(
        label: '分享',
        isSelected: true,
        isButton: true,
        hasTapAction: true,
      ),
    );
    expect(
      find.semantics.byLabel('删除').evaluate().single,
      isSemantics(label: '删除', isEnabled: false, hasTapAction: false),
    );
    await tester.tap(find.text('删除'));
    await tester.tap(find.text('分享'));
    expect(calls, 1);
    Focus.of(tester.element(find.text('分享'))).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(calls, 2);
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 108,
          child: FluxFloatingToolbar(
            actions: actions,
            moreLabel: '更多',
            showLabels: true,
          ),
        ),
      ),
    );
    expect(tester.getSize(share), const Size(48, 54));
    expect(tester.getSize(delete), const Size(48, 54));
    expect(find.text('更多'), findsNothing);
  });

  testWidgets('减少动态时胶囊直接缩至九成，外扩处仍由相邻项响应', (tester) async {
    final calls = <String>[];
    final bar = find.byType(FluxFloatingToolbar);
    final share = find.byKey(const ValueKey('分享'));
    final indicator = find.descendant(
      of: bar,
      matching: find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is ShapeDecoration &&
            (w.decoration as ShapeDecoration).color ==
                testTheme.colors.selected.withValues(alpha: .16),
      ),
    );
    for (final direction in TextDirection.values) {
      calls.clear();
      await tester.pumpWidget(
        _host(
          FluxFloatingToolbar(
            showLabels: true,
            moreLabel: '更多',
            actions: [
              for (final label in ['分享', '删除'])
                FluxToolbarAction(
                  key: ValueKey(label),
                  label: label,
                  icon: const SizedBox(),
                  onPressed: () => calls.add(label),
                ),
            ],
          ),
          direction: direction,
        ),
      );
      final slot = tester.getRect(share);
      final label = tester.getRect(find.text('分享'));
      final point = slot.center.translate(0, -25);
      final touch = await tester.startGesture(point);
      await tester.pump();
      final rect = tester.getRect(indicator);
      expect(tester.getSize(indicator), const Size(92, 48));
      expect(rect.width, closeTo(92 * .9, .001));
      expect(rect.height, closeTo(48 * .9, .001));
      expect(rect.center, offsetMoreOrLessEquals(slot.center));
      expect(rect.contains(point), isFalse);
      expect(tester.getRect(find.text('分享')), label);
      expect(tester.getRect(share), slot);
      expect(
        find.ancestor(
          of: find.text('分享'),
          matching: find.byWidgetPredicate(
            (w) => w is FadeTransition && w.opacity.value == .6,
          ),
        ),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.getRect(indicator), rect);
      await touch.cancel();
      await tester.pumpAndSettle();
      expect(indicator, findsNothing);
      expect(calls, isEmpty);
      final other = tester
          .getCenter(bar)
          .translate(direction == TextDirection.ltr ? .2 : -.2, 0);
      expect(rect.contains(other), isTrue);
      await tester.tapAt(other);
      expect(calls, ['删除']);
    }
  });

  Finder visibleCapsule(Finder slot) => find.descendant(
    of: slot,
    matching: find.byWidgetPredicate(
      (w) =>
          w is DecoratedBox &&
          w.decoration is ShapeDecoration &&
          ((w.decoration as ShapeDecoration).color?.a ?? 0) > 0,
    ),
  );

  testWidgets('图文工具栏悬停四周等距，移到相邻热区立即换项', (tester) async {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    addTearDown(mouse.removePointer);
    final bar = find.byType(FluxFloatingToolbar);
    final share = find.byKey(const ValueKey('分享'));
    Rect paintedBounds(Finder slot) {
      final feedback = visibleCapsule(slot);
      final box = tester.widget<DecoratedBox>(feedback);
      final shape = (box.decoration as ShapeDecoration).shape;
      return shape.getOuterPath(tester.getRect(feedback)).getBounds();
    }

    for (final (width, overflow) in [(180.0, false), (84.0, true)]) {
      await tester.pumpWidget(
        _host(
          SizedBox(
            width: width,
            child: FluxFloatingToolbar(
              showLabels: true,
              moreLabel: '更多',
              actions: [
                for (final label in ['分享', '删除', if (overflow) '移动'])
                  FluxToolbarAction(
                    key: ValueKey(label),
                    label: label,
                    icon: const SizedBox(),
                    onPressed: () {},
                  ),
              ],
            ),
          ),
          density: FluxDensity.compact,
          reduced: false,
        ),
      );
      final frame = tester.getRect(bar);
      final slot = tester.getRect(share);
      final label = tester.getRect(find.text('分享'));
      await mouse.moveTo(slot.center);
      await tester.pumpAndSettle();
      final capsule = paintedBounds(share);
      expect(
        capsule.topLeft,
        offsetMoreOrLessEquals(frame.topLeft + const Offset(3, 3)),
      );
      expect(capsule.center, offsetMoreOrLessEquals(slot.center));
      expect(tester.getRect(share), slot);
      expect(tester.getRect(find.text('分享')), label);
      await mouse.moveTo(frame.center + const Offset(1, 0));
      await tester.pumpAndSettle();
      expect(visibleCapsule(share), findsNothing);
      final last = overflow
          ? find.byType(FluxMenuButton<FluxToolbarAction>)
          : find.byKey(const ValueKey('删除'));
      expect(
        paintedBounds(last).bottomRight,
        offsetMoreOrLessEquals(frame.bottomRight - const Offset(3, 3)),
      );
      await mouse.moveTo(Offset.zero);
      await tester.pumpAndSettle();
      expect(visibleCapsule(bar), findsNothing);
    }
  });

  testWidgets('图文操作胶囊按底栏时序收紧和复位，图文与热区保持原位', (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(
      _host(
        FluxFloatingToolbar(
          showLabels: true,
          moreLabel: '更多',
          actions: [
            for (final label in ['分享', '删除'])
              FluxToolbarAction(
                key: ValueKey(label),
                label: label,
                icon: SizedBox(key: ValueKey('图标$label')),
                onPressed: () => calls.add(label),
              ),
          ],
        ),
        reduced: false,
      ),
    );
    final share = find.byKey(const ValueKey('分享'));
    double opacity() => tester
        .widget<FadeTransition>(
          find
              .descendant(of: share, matching: find.byType(FadeTransition))
              .first,
        )
        .opacity
        .value;
    double fill() {
      final colors = tester
          .widgetList<DecoratedBox>(
            find.descendant(of: share, matching: find.byType(DecoratedBox)),
          )
          .map((w) => w.decoration)
          .whereType<ShapeDecoration>();
      return colors
          .map((d) => d.color?.a ?? 0.0)
          .fold(0.0, (a, b) => a > b ? a : b);
    }

    final slot = tester.getRect(share);
    final label = tester.getRect(find.text('分享'));
    final icon = find.byKey(const ValueKey('图标分享'));
    final iconRect = tester.getRect(icon);
    final neighbor = tester.getRect(find.text('删除'));
    final indicator = visibleCapsule(share);
    void checkScale(double scale) {
      final rect = tester.getRect(indicator);
      expect(rect.width, closeTo(92 * scale, .01));
      expect(rect.height, closeTo(48 * scale, .01));
      expect(rect.center, offsetMoreOrLessEquals(slot.center));
      expect(tester.getRect(share), slot);
      expect(tester.getRect(icon), iconRect);
      expect(tester.getRect(find.text('分享')), label);
      expect(tester.getRect(find.text('删除')), neighbor);
    }

    final touch = await tester.startGesture(slot.center.translate(0, -25));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 45));
    checkScale(1 - .1 * Curves.easeOutCubic.transform(.5));
    await tester.pump(const Duration(milliseconds: 30));
    expect(opacity(), closeTo(.8, .03));
    expect(fill(), inExclusiveRange(0, .16));
    await tester.pump(const Duration(milliseconds: 15));
    checkScale(.9);
    await tester.pump(const Duration(milliseconds: 60));
    expect(opacity(), closeTo(.6, .01));
    await tester.pumpAndSettle();
    checkScale(.9);
    expect(fill(), closeTo(.16, .001));
    await touch.up();
    await tester.pump();
    expect(calls, ['分享']);
    await tester.pump(const Duration(milliseconds: 80));
    checkScale(.9 + .1 * Curves.easeOutCubic.transform(.5));
    await tester.pump(const Duration(milliseconds: 70));
    expect(opacity(), 1);
    expect(fill(), inExclusiveRange(0, .16));
    await tester.pump(const Duration(milliseconds: 10));
    checkScale(1);
    await tester.pumpAndSettle();
    expect(fill(), 0);
  });

  testWidgets('图文工具栏快点立即提交，反向按下和拖离不会跳帧或误触邻项', (tester) async {
    final calls = <String>[];
    await tester.pumpWidget(
      _host(
        FluxFloatingToolbar(
          showLabels: true,
          moreLabel: '更多',
          actions: [
            for (final label in ['分享', '删除'])
              FluxToolbarAction(
                key: ValueKey(label),
                label: label,
                icon: const SizedBox(),
                onPressed: () => calls.add(label),
              ),
          ],
        ),
        reduced: false,
      ),
    );
    final share = find.byKey(const ValueKey('分享'));
    final delete = find.byKey(const ValueKey('删除'));
    final indicator = visibleCapsule(share);
    await tester.tap(share);
    expect(calls, ['分享']);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getRect(indicator).width, inExclusiveRange(82.8, 92));
    await tester.pump(const Duration(milliseconds: 45));
    await tester.pump(const Duration(milliseconds: 40));
    final returning = tester.getRect(indicator);
    expect(returning.width, inExclusiveRange(82.8, 92));
    final touch = await tester.startGesture(tester.getCenter(share));
    await tester.pump();
    expect(tester.getRect(indicator).width, closeTo(returning.width, .01));
    await tester.pump(const Duration(milliseconds: 90));
    expect(tester.getRect(indicator).width, closeTo(82.8, .01));
    await touch.moveTo(tester.getCenter(delete));
    await tester.pumpAndSettle();
    expect(indicator, findsNothing);
    expect(visibleCapsule(delete), findsNothing);
    await touch.up();
    await tester.pumpAndSettle();
    expect(calls, ['分享']);
  });

  testWidgets('悬浮按钮连同菜单开关按下缩至九成，保持热区并遵守减少动态', (tester) async {
    for (final reduced in [false, true]) {
      for (final menu in [false, true]) {
        var calls = 0;
        const key = ValueKey('悬浮按钮');
        await tester.pumpWidget(
          _host(
            menu
                ? FluxFabMenuButton(
                    key: key,
                    expanded: false,
                    onPressed: () => calls++,
                    icon: const SizedBox(),
                    closeIcon: const SizedBox(),
                  )
                : FluxFloatingButton(key: key, onPressed: () => calls++),
            reduced: reduced,
          ),
        );
        final button = find.byKey(key);
        final target = tester.getRect(button);
        final face = find
            .descendant(of: button, matching: find.byType(FluxSurface))
            .first;
        double width() =>
            tester.getTopRight(face).dx - tester.getTopLeft(face).dx;
        final down = await tester.startGesture(
          target.centerRight - const Offset(1, 0),
        );
        await tester.pumpAndSettle();
        expect(width(), closeTo(56 * (reduced ? 1 : .9), .01));
        expect(tester.getRect(button), target);
        await down.up();
        await tester.pumpAndSettle();
        expect(width(), 56);
        expect(calls, 1);
      }
    }
  });

  testWidgets('图文操作和悬浮导航使用同一套分格和字号，长译名仅撑高栏体', (tester) async {
    for (final scale in [1.0, 1.6]) {
      for (final count in [1, 2, 3, 4, 5]) {
        await tester.pumpWidget(
          _host(
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                FluxFloatingToolbar(
                  showLabels: true,
                  moreLabel: '更多',
                  actions: [
                    for (var i = 0; i < count; i++)
                      FluxToolbarAction(
                        key: ValueKey(i),
                        label: '分享',
                        icon: const SizedBox(),
                        onPressed: () {},
                      ),
                  ],
                ),
                FluxNavigationBar(
                  floating: true,
                  selectedIndex: 0,
                  onDestinationSelected: (_) {},
                  destinations: [
                    for (var i = 0; i < count; i++)
                      FluxDestination(
                        label: '入口',
                        id: i,
                        icon: const SizedBox(),
                      ),
                  ],
                ),
              ],
            ),
            scale: scale,
          ),
        );
        final size = tester.getSize(find.byType(FluxFloatingToolbar));
        final slot = tester.getSize(find.byKey(const ValueKey(0)));
        expect(slot, tester.getSize(find.byType(FluxPressable).first));
        expect(size.width, count > 4 ? 344 : count * 82 + 16);
        expect(size.height, scale == 1 ? 54 : 60);
        for (final label in ['分享', '入口']) {
          expect(
            tester.widget<Text>(find.text(label).first).style!.fontSize,
            scale == 1 ? 11 : 16,
          );
        }
      }
    }

    await tester.pumpWidget(
      _host(
        FluxFloatingToolbar(
          showLabels: true,
          moreLabel: '更多',
          actions: [
            for (final label in ['保存到本地相册', '删除'])
              FluxToolbarAction(
                key: ValueKey(label),
                label: label,
                icon: const SizedBox(),
                onPressed: () {},
              ),
          ],
        ),
      ),
    );
    final size = tester.getSize(find.byType(FluxFloatingToolbar));
    expect(size.width, 180);
    expect(size.height, greaterThan(54));
    expect(
      tester.getSize(find.byKey(const ValueKey('删除'))),
      Size(82, size.height),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('放大文字按实际宽度收纳长标签，更多可调用原操作', (tester) async {
    final calls = <int>[];
    Widget sample(double scale) => _host(
      ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 192),
        child: FluxFloatingToolbar(
          showLabels: true,
          moreLabel: '更多',
          actions: [
            for (final (index, label) in ['分享', '保存到本地', '删除'].indexed)
              FluxToolbarAction(
                icon: const SizedBox(),
                label: label,
                onPressed: () => calls.add(index),
              ),
          ],
        ),
      ),
      scale: scale,
    );
    await tester.pumpWidget(sample(1));
    expect(find.text('删除'), findsOneWidget);
    expect(find.text('更多'), findsNothing);
    final toolbar = find.byType(FluxFloatingToolbar);
    final initialHeight = tester.getSize(toolbar).height;
    await tester.pumpWidget(sample(2));
    expect(tester.getSize(toolbar).height, greaterThan(initialHeight));
    expect(find.text('分享'), findsOneWidget);
    expect(find.text('保存到本地'), findsNothing);
    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存到本地'));
    await tester.pumpAndSettle();
    expect(calls, [1]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('竖排按高度分配常驻工具和更多，极小窗口不会溢出', (tester) async {
    final actions = [
      for (final name in ['分享', '复制', '删除'])
        FluxToolbarAction(
          label: name,
          icon: const SizedBox(),
          onPressed: () {},
        ),
    ];
    Widget sample(Size size) => _host(
      SizedBox.fromSize(
        size: size,
        child: FluxFloatingToolbar(
          axis: Axis.vertical,
          leading: const SizedBox.square(dimension: 40, child: Text('首项')),
          actions: actions,
          moreLabel: '更多',
          showLabels: true,
        ),
      ),
      density: FluxDensity.compact,
    );
    await tester.pumpWidget(sample(const Size(100, 176)));
    expect(
      tester.getCenter(find.text('首项')).dy,
      lessThan(tester.getCenter(find.text('分享')).dy),
    );
    expect(
      tester.getCenter(find.text('分享')).dy,
      lessThan(tester.getCenter(find.text('更多')).dy),
    );
    expect(find.text('复制'), findsNothing);
    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    expect(find.text('复制'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.pumpWidget(sample(const Size(38, 72)));
    expect(tester.takeException(), isNull);
  });

  testWidgets('自定义内容切换材质保持焦点，整条共用一层滤镜并服从无障碍偏好', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    Widget sample(bool blurred, {bool enabled = true, bool contrast = false}) =>
        _host(
          Builder(
            builder: (context) => MediaQuery(
              data: MediaQuery.of(context).copyWith(highContrast: contrast),
              child: BlurSettingsScope(
                settings: BlurSettings(enabled: enabled),
                child: FluxFloatingToolbar.custom(
                  blurred: blurred,
                  child: FluxButton(
                    focusNode: node,
                    onPressed: () {},
                    child: const Text('完成'),
                  ),
                ),
              ),
            ),
          ),
        );
    await tester.pumpWidget(sample(false));
    node.requestFocus();
    await tester.pumpAndSettle();
    await tester.pumpWidget(sample(true));
    expect(node.hasFocus, isTrue);
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(
      tester.widget<FluxBlurSurface>(find.byType(FluxBlurSurface)).recipe,
      FluxBlurRecipe.toolbar,
    );
    await tester.pumpWidget(sample(true, enabled: false));
    expect(find.byType(BackdropFilter), findsNothing);
    await tester.pumpWidget(sample(true, contrast: true));
    expect(find.byType(BackdropFilter), findsNothing);
    expect(node.hasFocus, isTrue);
  });

  testWidgets('退场立即停止交互并在结束时归零，反向继续且减少动态直接完成', (tester) async {
    var calls = 0;
    Widget sample(bool visible, {bool reduced = false}) => _host(
      FluxFloatingToolbar(
        visible: visible,
        blurred: true,
        showLabels: true,
        moreLabel: '更多',
        actions: [
          FluxToolbarAction(
            label: '复制',
            icon: const SizedBox(),
            onPressed: () => calls++,
          ),
        ],
      ),
      reduced: reduced,
    );
    final toolbar = find.byType(FluxFloatingToolbar);
    await tester.pumpWidget(sample(true));
    final shown = tester.getSize(toolbar);
    final center = tester.getCenter(toolbar);
    await tester.pumpWidget(sample(false));
    await tester.pump(const Duration(milliseconds: 36));
    expect(find.text('复制'), findsOneWidget);
    expect(find.semantics.byLabel('复制'), findsNothing);
    await tester.tapAt(center);
    expect(calls, 0);
    await tester.pumpWidget(sample(true));
    await tester.pumpAndSettle();
    expect(tester.getSize(toolbar), shown);
    await tester.tapAt(center);
    expect(calls, 1);
    await tester.pumpWidget(sample(false));
    await tester.pumpAndSettle();
    expect(tester.getSize(toolbar), Size.zero);
    expect(find.byType(BackdropFilter), findsNothing);
    await tester.pumpWidget(sample(true, reduced: true));
    expect(tester.getSize(toolbar), shown);
    await tester.pumpWidget(sample(false, reduced: true));
    expect(tester.getSize(toolbar), Size.zero);
  });

  testWidgets('分裂按钮两侧各自激活，菜单取消复位，减少动态不等待旋转', (tester) async {
    final actions = <int>[];
    Widget group({bool disabled = false}) => _host(
      FluxSplitButton<int>(
        onPressed: disabled ? null : () => actions.add(0),
        menuLabel: '另存选项',
        itemBuilder: (_) => [
          const FluxMenuItem<int>(value: 1, child: Text('另存为')),
        ],
        onSelected: disabled ? null : actions.add,
        child: const Text('保存'),
      ),
    );
    await tester.pumpWidget(group());
    final menu = find.byType(FluxMenuButton<int>);
    final button = find.text('保存');
    final bounds = tester.getRect(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(actions, [0]);
    final icon = find.descendant(
      of: menu,
      matching: find.byType(AnimatedRotation),
    );
    final opener = Focus.of(tester.element(icon));
    opener.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedRotation>(icon).turns, .5);
    expect(tester.widget<AnimatedRotation>(icon).duration, Duration.zero);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('另存为'), findsNothing);
    expect(actions, [0]);
    expect(tester.widget<AnimatedRotation>(icon).turns, 0);
    expect(opener.hasFocus, isTrue);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(actions, [0, 1]);
    expect(tester.getRect(button), bounds);
    await tester.pumpWidget(group(disabled: true));
    await tester.tap(button);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(actions, [0, 1]);
    expect(find.text('另存为'), findsNothing);
  });
}
