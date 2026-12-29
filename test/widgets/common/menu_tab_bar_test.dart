import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kLongPressTimeout;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

void main() {
  testWidgets('分段标签和计数常显，前景随翻页变色，回拖不移动标签', (tester) async {
    final controller = FluxTabController(length: 6, vsync: tester);
    addTearDown(controller.dispose);
    await tester.pumpWidget(_host(controller, _quick, width: 384));
    await tester.pumpAndSettle();
    final bar = tester.widget<FluxTabBar>(find.byType(FluxTabBar));
    expect(bar.tabs, hasLength(6));
    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(find.byType(FluxTab), findsNWidgets(6));
    expect(find.byType(FluxGlyph), findsNothing);
    expect(find.text('0'), findsNothing);
    expect(find.text('3'), findsOneWidget);
    final initial = tester.getCenter(find.text('私信'));
    final count = tester.getCenter(find.text('3'));
    var idleUpdates = 0;
    controller.selectionAt(2).addListener(() => idleUpdates++);

    void check(String text, double t) {
      final color = Color.lerp(bar.unselectedLabelColor, bar.labelColor, t);
      final style = DefaultTextStyle.of(tester.element(find.text(text))).style;
      expect(style.color, color);
      expect(
        style.fontWeight,
        FontWeight.lerp(FontWeight.w500, FontWeight.w600, t),
      );
    }

    for (final t in [.25, .5, .75, .25, 0.0, 1.0]) {
      controller.offset = t;
      await tester.pump();
      expect(controller.index, 0);
      check('回复', t);
      check('全部', 1 - t);
      expect(tester.getCenter(find.text('私信')), initial);
      expect(tester.getCenter(find.text('3')), count);
    }
    controller.index = 1;
    await tester.pump();
    check('回复', 1);
    expect(idleUpdates, 0);
    await tester.tap(find.text('获赞'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 75));
    final progress = controller.animation!.value - 1;
    expect(progress, inExclusiveRange(0, 1));
    check('获赞', progress);
    check('回复', 1 - progress);
    await tester.pumpAndSettle();
    check('获赞', 1);

    final drag = await tester.startGesture(tester.getCenter(find.text('获赞')));
    await drag.moveTo(tester.getCenter(find.text('书签')));
    await tester.pump();
    expect(controller.index, 2);
    await drag.up();
    await tester.pumpAndSettle();
    expect(controller.index, 4);
    expect(tester.takeException(), isNull);
  });

  testWidgets('资料页四项等分，先切换再点按打开筛选，从已选项横拖不会打开菜单', (tester) async {
    final controller = FluxTabController(length: 4, vsync: tester);
    addTearDown(controller.dispose);
    final selected = <String>[];
    await tester.pumpWidget(
      _host(controller, [
        const FluxMenuTabItem(label: '概览'),
        _filter('动态', selected.add),
        const FluxMenuTabItem(label: '徽章'),
        const FluxMenuTabItem(label: '关于'),
      ]),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<FluxGlyph>(find.byType(FluxGlyph)).kind,
      FluxGlyphKind.unfold,
    );
    expect(find.byType(SingleChildScrollView), findsNothing);
    final center = tester.getCenter(find.text('关于'));
    final activity = find.byTooltip('动态');
    await tester.tap(activity);
    await tester.pumpAndSettle();
    expect(controller.index, 1);
    expect(find.text('只看话题'), findsNothing);
    expect(
      tester.getSemantics(find.text('动态')),
      isSemantics(isSelected: true, hasTapAction: true),
    );
    final drag = await tester.startGesture(tester.getCenter(activity));
    await tester.pump(const Duration(milliseconds: 200));
    await drag.moveTo(tester.getCenter(find.text('徽章')));
    await tester.pump();
    expect(controller.index, 1);
    await drag.up();
    await tester.pumpAndSettle();
    expect(controller.index, 2);
    expect(find.text('只看话题'), findsNothing);
    expect(tester.getCenter(find.text('关于')), center);

    await tester.tap(activity);
    await tester.pumpAndSettle();
    await tester.tap(activity);
    await tester.pumpAndSettle();
    expect(find.text('只看话题'), findsOneWidget);
    await tester.tap(find.text('只看话题'));
    await tester.pumpAndSettle();
    expect(selected, ['topics']);
    expect(controller.index, 1);
    expect(find.text('只看话题'), findsNothing);
    await tester.tap(find.byTooltip('关于'));
    await tester.pumpAndSettle();
    expect(controller.index, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('筛选分段按压不越过滑块，触摸展开时当前选项对齐原分段', (tester) async {
    final controller = FluxTabController(
      length: 3,
      initialIndex: 1,
      vsync: tester,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _host(controller, [
        const FluxMenuTabItem(label: '概览'),
        FluxMenuTabItem(
          label: '动态',
          selectedValue: 'topics',
          options: const [
            FluxDropdownItem(value: 'all', label: '全部动态'),
            FluxDropdownItem(value: 'topics', label: '只看话题'),
            FluxDropdownItem(value: 'replies', label: '只看回复'),
          ],
          onSelected: (_) {},
        ),
        const FluxMenuTabItem(label: '徽章'),
      ], alignment: Alignment.center),
    );
    await tester.pumpAndSettle();
    final trigger = tester.getCenter(find.text('动态'));
    final finger = await tester.startGesture(trigger);
    await tester.pump(const Duration(milliseconds: 160));
    Rect feedback(String name) => tester.getRect(
      find
          .ancestor(of: find.text(name), matching: find.byType(DecoratedBox))
          .first,
    );
    expect(feedback('动态').height, feedback('概览').height);
    expect(
      feedback('动态').height,
      lessThan(tester.getSize(find.byType(FluxTabBar)).height),
    );
    await finger.up();
    await tester.pumpAndSettle();
    expect(tester.getCenter(find.text('只看话题')).dy, closeTo(trigger.dy, 1));
    await tester.tap(find.text('只看回复'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('动态未选中时长按直达筛选，原地松手保留菜单，取消不切页', (tester) async {
    final controller = FluxTabController(length: 4, vsync: tester);
    addTearDown(controller.dispose);
    final selected = <String>[];
    await tester.pumpWidget(
      _host(controller, [
        const FluxMenuTabItem(label: '概览'),
        _filter('动态', (filter) {
          selected.add(filter);
          controller.animateTo(1);
        }),
        const FluxMenuTabItem(label: '徽章'),
        const FluxMenuTabItem(label: '关于'),
      ]),
    );
    await tester.pumpAndSettle();
    final activity = find.text('动态');
    final topics = find.text('只看话题');

    Future<TestGesture> hold() async {
      final index = controller.index;
      final finger = await tester.startGesture(tester.getCenter(activity));
      await tester.pump(kLongPressTimeout);
      await tester.pumpAndSettle();
      expect(topics.hitTestable(), findsOneWidget);
      expect(activity, findsOneWidget);
      expect(controller.index, index);
      return finger;
    }

    final first = await hold();
    await first.up();
    await tester.pumpAndSettle();
    expect(topics.hitTestable(), findsOneWidget);
    expect(controller.index, 0);
    await tester.tapAt(const Offset(20, 500));
    await tester.pumpAndSettle();
    expect(topics, findsNothing);
    expect(selected, isEmpty);
    expect(controller.index, 0);

    // 跟顶栏菜单一样，从入口直接划入选项，抬起只提交一次。
    final second = await hold();
    await second.moveTo(tester.getCenter(topics));
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    expect(controller.index, 0);
    await second.up();
    await tester.pumpAndSettle();
    expect(selected, ['topics']);
    expect(controller.index, 1);
    expect(topics, findsNothing);

    final active = await hold();
    await active.moveTo(tester.getCenter(topics));
    await tester.pumpAndSettle();
    await active.moveTo(tester.getCenter(activity));
    await active.up();
    await tester.pumpAndSettle();
    expect(topics.hitTestable(), findsOneWidget);
    expect(selected, ['topics']);
    await tester.tap(topics);
    await tester.pumpAndSettle();
    expect(selected, ['topics', 'topics']);
    expect(controller.index, 1);
    expect(topics, findsNothing);
    expect(tester.takeException(), isNull);
  });

  Future<FluxTabController> showActivity(
    WidgetTester tester,
    FluxMenuTabItem<String> filter,
  ) async {
    final controller = FluxTabController(
      length: 3,
      initialIndex: 1,
      vsync: tester,
    );
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _host(controller, [
        const FluxMenuTabItem(label: '概览'),
        filter,
        const FluxMenuTabItem(label: '徽章'),
      ], alignment: Alignment.center),
    );
    await tester.pumpAndSettle();
    return controller;
  }

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('已选动态直接下划一行，首帧前松手也只提交一次 ${kind.name}', (tester) async {
      final selected = <String>[];
      final controller = await showActivity(
        tester,
        _filter('动态', selected.add),
      );
      final activity = find.text('动态');
      final step = FluxTheme.of(tester.element(activity)).density.minTarget;
      final press = await tester.startGesture(
        tester.getCenter(activity),
        kind: kind,
      );
      await press.moveBy(Offset(0, step));
      expect(selected, isEmpty);
      // 不等长按，也不在移动与松开之间插入布局帧。
      await press.up();
      await tester.pumpAndSettle();
      expect(selected, ['topics']);
      expect(controller.index, 1);
      expect(find.text('只看话题'), findsNothing);
    });

    testWidgets('点开动态后可从当前项划选，取消不提交 ${kind.name}', (tester) async {
      final selected = <String>[];
      final controller = await showActivity(
        tester,
        _filter('动态', selected.add),
      );
      await tester.tap(find.text('动态'), kind: kind);
      await tester.pumpAndSettle();
      final topics = find.text('只看话题');

      Future<TestGesture> drag() async {
        final press = await tester.startGesture(
          tester.getCenter(find.text('全部动态')),
          kind: kind,
        );
        await press.moveTo(tester.getCenter(topics));
        await tester.pump();
        expect(selected, isEmpty);
        return press;
      }

      final first = await drag();
      await first.cancel();
      await tester.pumpAndSettle();
      expect(selected, isEmpty);
      expect(topics.hitTestable(), findsOneWidget);
      final second = await drag();
      await second.up();
      await tester.pumpAndSettle();
      expect(selected, ['topics']);
      expect(controller.index, 1);
      expect(topics, findsNothing);
    });
  }

  testWidgets('点开动态的长菜单后竖拖仍可滚动，不提交经过的选项', (tester) async {
    final selected = <String>[];
    final controller = await showActivity(
      tester,
      FluxMenuTabItem(
        label: '动态',
        selectedValue: '0',
        options: [
          for (var i = 0; i < 80; i++)
            FluxDropdownItem(value: '$i', label: '选项$i'),
        ],
        onSelected: selected.add,
      ),
    );
    await tester.tap(find.text('动态'));
    await tester.pumpAndSettle();
    final scrollable = find.descendant(
      of: find.byType(FluxMenuPanel),
      matching: find.byType(Scrollable),
    );
    final position = tester.state<ScrollableState>(scrollable).position;
    final before = position.pixels;
    await tester.drag(find.text('选项5'), const Offset(0, -140));
    await tester.pumpAndSettle();
    expect(selected, isEmpty);
    expect(scrollable, findsOneWidget);
    expect(position.pixels, greaterThan(before));
    expect(controller.index, 1);
  });

  for (final direction in TextDirection.values) {
    testWidgets('通知历史单轨横滚，分页、回拖和切换控制器同步可见范围 ${direction.name}', (tester) async {
      final first = FluxTabController(length: 8, vsync: tester);
      final second = FluxTabController(
        length: 8,
        vsync: tester,
        initialIndex: 7,
      );
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      final selected = <String>[];
      final history = [
        _filter('全部', selected.add),
        for (final label in ['回复', '提及', '获赞', '回应', 'Boost', '编辑', '链接'])
          FluxMenuTabItem<String>(label: label),
      ];
      Future<void> show(
        FluxTabController controller, {
        double scale = 1,
      }) async {
        await tester.pumpWidget(
          _host(controller, history, scale: scale, direction: direction),
        );
        await tester.pumpAndSettle();
        expect(find.byType(FluxTab), findsNWidgets(8));
        expect(find.byType(SingleChildScrollView), findsOneWidget);
        expect(find.byType(ShaderMask), findsOneWidget);
        expect(tester.takeException(), isNull);
      }

      await show(first);
      final firstTab = find.text('全部');
      final lastTab = find.text('链接');
      final scroll = find.byType(SingleChildScrollView);
      final track = tester.getRect(scroll);
      final sign = direction == TextDirection.ltr ? 1.0 : -1.0;
      expect(firstTab.hitTestable(), findsOneWidget);
      expect(lastTab.hitTestable(), findsNothing);
      await tester.drag(firstTab, Offset(-300 * sign, 0));
      await tester.pumpAndSettle();
      expect(first.index, 0);
      expect(find.text('只看话题'), findsNothing);
      expect(lastTab.hitTestable(), findsOneWidget);
      final end = tester.getCenter(lastTab);
      await tester.tap(lastTab);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 35));
      expect(tester.getCenter(lastTab), end);
      await tester.pumpAndSettle();
      expect(first.index, 7);
      expect(tester.getRect(scroll), track);

      first.index = 3;
      await tester.pumpAndSettle();
      final initial = tester.getCenter(firstTab);
      first.offset = .5;
      await tester.pump();
      expect(
        (initial.dx - tester.getCenter(firstTab).dx) * sign,
        greaterThan(0),
      );
      first.offset = 0;
      await tester.pump();
      expect(tester.getCenter(firstTab), initial);
      await show(second, scale: 2);
      expect(lastTab.hitTestable(), findsOneWidget);
      first.index = 0;
      await tester.pumpAndSettle();
      expect(lastTab.hitTestable(), findsOneWidget);
      second.index = 0;
      await tester.pumpAndSettle();
      expect(firstTab.hitTestable(), findsOneWidget);
      await tester.tap(firstTab);
      await tester.pumpAndSettle();
      await tester.tap(find.text('只看话题'));
      await tester.pumpAndSettle();
      expect(selected, ['topics']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('动态计数上限为 99+，文字放大和窗口缩窄后当前栏仍然可见', (tester) async {
    final tabs = FluxTabController(length: 6, initialIndex: 5, vsync: tester);
    addTearDown(tabs.dispose);
    await tester.pumpWidget(_host(tabs, _quick, width: 800));
    await tester.pumpAndSettle();
    expect(find.byType(SingleChildScrollView), findsNothing);
    await tester.pumpWidget(
      _host(
        tabs,
        [
          ..._quick.take(5),
          const FluxMenuTabItem(label: '其他', badgeCount: 108),
        ],
        width: 320,
        scale: 2,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('其他').hitTestable(), findsOneWidget);
    expect(find.text('99+').hitTestable(), findsOneWidget);
    expect(tabs.index, 5);
    await tester.pumpWidget(_host(tabs, _quick, width: 800));
    await tester.pumpAndSettle();
    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(tabs.index, 5);
    expect(tester.takeException(), isNull);
  });
}

const _quick = [
  FluxMenuTabItem<String>(label: '全部'),
  FluxMenuTabItem<String>(label: '回复', badgeCount: 3),
  FluxMenuTabItem<String>(label: '获赞', badgeCount: 2),
  FluxMenuTabItem<String>(label: '私信', badgeCount: 1),
  FluxMenuTabItem<String>(label: '书签', badgeCount: 0),
  FluxMenuTabItem<String>(label: '其他'),
];

FluxMenuTabItem<String> _filter(
  String label,
  ValueChanged<String> onSelected,
) => FluxMenuTabItem(
  label: label,
  onSelected: onSelected,
  selectedValue: 'all',
  options: const [
    FluxDropdownItem(value: 'all', label: '全部动态'),
    FluxDropdownItem(value: 'topics', label: '只看话题'),
  ],
);

Widget _host(
  FluxTabController controller,
  List<FluxMenuTabItem<String>> items, {
  double width = 390,
  double scale = 1,
  TextDirection direction = TextDirection.ltr,
  Alignment alignment = Alignment.topCenter,
}) => AppWindow(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
    child: child!,
  ),
  home: FluxScaffold(
    body: Directionality(
      textDirection: direction,
      child: Align(
        alignment: alignment,
        child: SizedBox(
          width: width,
          child: FluxMenuTabBar<String>(controller: controller, items: items),
        ),
      ),
    ),
  ),
);
