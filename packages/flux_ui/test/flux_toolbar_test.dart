import 'dart:ui' show Tristate;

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
