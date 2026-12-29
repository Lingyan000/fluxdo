import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Widget _host(
  Widget child, {
  TextDirection direction = TextDirection.ltr,
  FluxDensity density = FluxDensity.touch,
  FluxShapes shapes = const FluxShapes(),
  bool reduced = false,
  double scale = 1,
  double width = 330,
}) => WidgetsApp(
  color: testTheme.colors.surface,
  builder: (_, _) => Directionality(
    textDirection: direction,
    child: MediaQuery(
      data: MediaQueryData(
        reduceMotion: reduced,
        textScaler: TextScaler.linear(scale),
      ),
      child: FluxTheme(
        data: testTheme.copyWith(density: density, shapes: shapes),
        child: Center(
          child: SizedBox(width: width, child: child),
        ),
      ),
    ),
  ),
);

Widget _group({
  int selected = 1,
  ValueChanged<int>? onSelected,
  List<int> values = const [0, 1, 2],
  Set<int> disabled = const {},
  bool scrollable = false,
}) => FluxButtonGroup<int>.connected(
  items: [
    for (final value in values)
      FluxButtonGroupItem(
        value: value,
        enabled: !disabled.contains(value),
        label: Text('选项$value'),
        icon: SizedBox.square(key: ValueKey('icon-$value'), dimension: 18),
      ),
  ],
  selected: selected,
  onSelected: onSelected,
  scrollable: scrollable,
);

Finder _label(int value) => find.text('选项$value');

FocusNode _focus(WidgetTester tester, int value) =>
    Focus.of(tester.element(_label(value)));

ShapeDecoration _background(WidgetTester tester, int value) {
  final finder = find.ancestor(
    of: _label(value),
    matching: find.byWidgetPredicate(
      (w) =>
          w is DecoratedBox &&
          w.position == DecorationPosition.background &&
          w.decoration is ShapeDecoration,
    ),
  );
  return tester.widget<DecoratedBox>(finder).decoration as ShapeDecoration;
}

BorderRadius _radius(WidgetTester tester, int value) =>
    (_background(tester, value).shape as RoundedSuperellipseBorder).borderRadius
        .resolve(Directionality.of(tester.element(_label(value))));

void main() {
  testWidgets('行内工具栏按内容等分按钮，键盘仍能移动并激活', (tester) async {
    final calls = <int>[];
    final group = _group(
      selected: 0,
      values: const [0, 1],
      onSelected: calls.add,
    );
    await tester.pumpWidget(
      _host(Row(children: [group, const Spacer()]), width: 540),
    );
    expect(tester.takeException(), isNull);
    final bounds = tester.getRect(find.byType(FluxButtonGroup<int>));
    expect(bounds.width, inExclusiveRange(0, 540));
    expect(
      tester.getCenter(_label(1)).dx - tester.getCenter(_label(0)).dx,
      closeTo((bounds.width + 3) / 2, 0.1),
    );
    _focus(tester, 0).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(_focus(tester, 1).hasFocus, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(calls, [1]);
  });

  testWidgets('按下优先于已选值，内角按主题收起，取消后回到原轮廓', (tester) async {
    final requests = <int>[];
    for (final reduced in [true, false]) {
      await tester.pumpWidget(
        _host(
          _group(selected: 1, onSelected: requests.add),
          direction: TextDirection.rtl,
          shapes: const FluxShapes(scale: .75, max: 16),
          reduced: reduced,
        ),
      );
      for (var i = 0; i < 3; i++) {
        final before = _radius(tester, i);
        final labels = [for (var n = 0; n < 3; n++) tester.getRect(_label(n))];
        final press = await tester.startGesture(labels[i].center);
        await tester.pump(const Duration(milliseconds: 120));
        if (!reduced) await tester.pumpAndSettle();
        expect(_radius(tester, i).topRight.x, i == 0 ? 16 : 3);
        expect(_radius(tester, i).topLeft.x, i == 2 ? 16 : 3);
        expect(_background(tester, 1).color, testTheme.colors.selected);
        expect([for (var n = 0; n < 3; n++) tester.getRect(_label(n))], labels);
        await press.cancel();
        await tester.pumpAndSettle();
        expect(_radius(tester, i), before);
        expect(tester.hasRunningAnimations, isFalse);
      }
    }
    expect(requests, isEmpty);
  });

  testWidgets('联排轮廓随阅读方向、局部圆角和选中值变化，切换中途可以反向', (tester) async {
    Widget group(int selected, {bool reduced = false, double? max}) => _host(
      _group(selected: selected, onSelected: (_) {}),
      direction: TextDirection.rtl,
      shapes: FluxShapes(max: max),
      reduced: reduced,
    );
    await tester.pumpWidget(group(1));
    expect(_radius(tester, 0).topRight.x, 24);
    expect(_radius(tester, 0).topLeft.x, 8);
    expect(_radius(tester, 1).topLeft.x, 24);
    expect(_radius(tester, 2).topRight.x, 8);
    expect(_background(tester, 0).color, testTheme.colors.panelHigh);
    expect(_background(tester, 1).color, testTheme.colors.selected);
    await tester.pumpWidget(group(2));
    await tester.pump(const Duration(milliseconds: 70));
    final middle = _radius(tester, 2).topRight.x;
    expect(middle, inExclusiveRange(8, 24));
    await tester.pumpWidget(group(1));
    expect(_radius(tester, 2).topRight.x, closeTo(middle, .001));
    await tester.pump(const Duration(milliseconds: 30));
    expect(_radius(tester, 2).topRight.x, lessThan(middle));
    await tester.pumpWidget(group(2, reduced: true));
    expect(_radius(tester, 2).topRight.x, 24);
    expect(_radius(tester, 1).topLeft.x, 8);
    double? fill(int value) =>
        IconTheme.of(tester.element(find.byKey(ValueKey('icon-$value')))).fill;
    expect(fill(1), 0);
    expect(fill(2), 1);
    await tester.pumpWidget(group(2, reduced: true, max: 0));
    expect(_radius(tester, 0), BorderRadius.zero);
    expect(_radius(tester, 2), BorderRadius.zero);
  });

  testWidgets('各密度的热区覆盖留白，单项与整组禁用时保留读屏状态', (tester) async {
    final requests = <int>[];
    for (final density in FluxDensity.values) {
      await tester.pumpWidget(
        _host(
          _group(onSelected: requests.add, disabled: const {1}),
          density: density,
        ),
      );
      final group = tester.getRect(find.byType(FluxButtonGroup<int>));
      expect(group.height, density.minTarget);
      await tester.tapAt(Offset(tester.getCenter(_label(0)).dx, group.top + 1));
      await tester.tap(_label(1));
      await tester.pumpAndSettle();
      expect(requests, [0]);
      requests.clear();
      expect(
        tester.getSemantics(_label(1)),
        isSemantics(
          label: '选项1',
          isButton: true,
          isSelected: true,
          isInMutuallyExclusiveGroup: true,
          isEnabled: false,
          hasTapAction: false,
        ),
      );
    }
    await tester.pumpWidget(_host(_group()));
    await tester.tap(_label(0));
    await tester.pumpAndSettle();
    expect(requests, isEmpty);
    expect(_focus(tester, 0).canRequestFocus, isFalse);
    expect(
      tester.getSemantics(_label(0)),
      isSemantics(isEnabled: false, hasTapAction: false),
    );
  });

  for (final direction in TextDirection.values) {
    testWidgets('$direction 方向键跳过禁用项，空格确认，重排后焦点跟随值', (tester) async {
      final requests = <int>[];
      Widget view(List<int> values) => _host(
        _group(
          values: values,
          selected: 0,
          onSelected: requests.add,
          disabled: const {1},
        ),
        direction: direction,
      );
      await tester.pumpWidget(view([0, 1, 2, 3]));
      _focus(tester, 0).requestFocus();
      await tester.pump();
      Future<void> key(LogicalKeyboardKey key) async {
        await tester.sendKeyEvent(key);
        await tester.pump();
      }

      await key(
        direction == TextDirection.ltr
            ? LogicalKeyboardKey.arrowRight
            : LogicalKeyboardKey.arrowLeft,
      );
      expect(_focus(tester, 2).hasFocus, isTrue);
      await key(LogicalKeyboardKey.end);
      expect(_focus(tester, 3).hasFocus, isTrue);
      await key(LogicalKeyboardKey.home);
      expect(_focus(tester, 0).hasFocus, isTrue);
      expect(requests, isEmpty);
      await key(LogicalKeyboardKey.end);
      await key(LogicalKeyboardKey.space);
      expect(requests, [3]);
      expect(tester.getSemantics(_label(3)), isSemantics(isSelected: false));
      final focus = _focus(tester, 3);
      await tester.pumpWidget(view([3, 1, 0]));
      expect(_focus(tester, 3), same(focus));
      expect(focus.hasFocus, isTrue);
      await key(LogicalKeyboardKey.enter);
      expect(requests, [3, 3]);
      await tester.pumpWidget(view([1, 0]));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('窄屏大字用键盘定位首尾时只移动组内的水平视口', (tester) async {
    final outer = ScrollController(initialScrollOffset: 90);
    addTearDown(outer.dispose);
    final requests = <int>[];
    await tester.pumpWidget(
      _host(
        ListView(
          controller: outer,
          children: [
            const SizedBox(height: 180),
            _group(
              values: const [0, 1, 2, 3, 4],
              selected: 0,
              onSelected: requests.add,
              scrollable: true,
            ),
            const SizedBox(height: 850),
          ],
        ),
        width: 230,
        scale: 2,
      ),
    );
    await tester.pumpAndSettle();
    _focus(tester, 0).requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pumpAndSettle();
    expect(_focus(tester, 4).hasFocus, isTrue);
    expect(_label(4).hitTestable(), findsOneWidget);
    expect(outer.offset, 90);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(_label(0).hitTestable(), findsOneWidget);
    expect(outer.offset, 90);
    expect(requests, isEmpty);
  });
}
