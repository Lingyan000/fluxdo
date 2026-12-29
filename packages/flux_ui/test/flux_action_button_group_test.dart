import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Finder _button(int i) => find.byKey(ValueKey(i));

Rect _face(
  WidgetTester tester,
  int i, {
  DecorationPosition layer = DecorationPosition.background,
}) {
  final box = find.descendant(
    of: _button(i),
    matching: find.byWidgetPredicate(
      (w) =>
          w is DecoratedBox &&
          w.position == layer &&
          w.decoration is ShapeDecoration,
    ),
  );
  final d = tester.widget<DecoratedBox>(box).decoration as ShapeDecoration;
  final bounds = tester.getRect(box);
  return d.shape
      .getOuterPath(
        bounds,
        textDirection: Directionality.of(tester.element(box)),
      )
      .getBounds();
}

void main() {
  late List<int> calls;
  setUp(() => calls = []);
  Widget host({
    List<int> order = const [0, 1],
    bool rtl = false,
    bool reduce = false,
    int? disabled,
    double? inset,
    double width = 212,
    bool scrolling = false,
    ValueChanged<int>? built,
  }) {
    final group = FluxActionButtonGroup(
      children: [
        for (final i in order)
          FluxButton(
            key: ValueKey(i),
            variant: i == 0
                ? FluxButtonVariant.tonal
                : FluxButtonVariant.filled,
            onPressed: i == disabled ? null : () => calls.add(i),
            style: inset == null
                ? null
                : FluxButtonStyle.fixed(
                    padding: EdgeInsets.symmetric(
                      horizontal: inset,
                      vertical: 8,
                    ),
                  ),
            child: Builder(
              builder: (context) {
                built?.call(i);
                return Text('按钮$i');
              },
            ),
          ),
      ],
    );
    return WidgetsApp(
      color: testTheme.colors.surface,
      builder: (_, _) => Directionality(
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        child: MediaQuery(
          data: MediaQueryData(reduceMotion: reduce),
          child: FluxTheme(
            data: testTheme,
            child: Center(
              child: SizedBox(
                width: width,
                height: scrolling ? 180 : null,
                child: scrolling
                    ? ListView(
                        children: [
                          const SizedBox(height: 80),
                          group,
                          const SizedBox(height: 500),
                        ],
                      )
                    : group,
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<TestGesture> hold(WidgetTester tester, int i) async {
    final g = await tester.startGesture(tester.getCenter(_button(i)));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    return g;
  }

  for (final rtl in [false, true]) {
    testWidgets('边缘操作向内扩展，保留间距、读屏、热区与内容中心 rtl=$rtl', (tester) async {
      final builds = <int>[];
      await tester.pumpWidget(host(rtl: rtl, built: builds.add));
      final hit = tester.getRect(_button(0));
      final label = tester.getRect(find.text('按钮0'));
      final base = _face(tester, 0);
      expect(base.width, closeTo(100, .01));
      builds.clear();
      final g = await hold(tester, 0);
      final first = _face(tester, 0);
      final last = _face(tester, 1);
      expect(first.width, closeTo(112, .01));
      expect(last.width, closeTo(88, .01));
      expect(
        rtl ? first.right : first.left,
        closeTo(rtl ? base.right : base.left, .01),
      );
      expect(
        rtl ? first.left - last.right : last.left - first.right,
        closeTo(12, .01),
      );
      expect(_face(tester, 0, layer: DecorationPosition.foreground), first);
      expect(tester.getRect(_button(0)), hit);
      expect(tester.getRect(find.text('按钮0')), label);
      expect(builds, isEmpty);
      expect(
        tester.getSemantics(find.text('按钮0')),
        isSemantics(isButton: true, isEnabled: true, hasEnabledState: true),
      );
      expect(calls, isEmpty);
      await g.up();
      expect(calls, [0]);
      await tester.pumpAndSettle();
      expect(_face(tester, 0), base);
      expect(tester.hasRunningAnimations, isFalse);
    });
  }

  testWidgets('按住中间项由紧邻两项均分，取消恢复且不提交', (tester) async {
    await tester.pumpWidget(host(order: const [0, 1, 2, 3], width: 436));
    final last = _face(tester, 3);
    final g = await hold(tester, 1);
    expect(_face(tester, 1).width, closeTo(115, .01));
    expect(_face(tester, 0).width, closeTo(92.5, .01));
    expect(_face(tester, 2).width, closeTo(92.5, .01));
    expect(_face(tester, 3), last);
    await g.cancel();
    await tester.pumpAndSettle();
    expect(_face(tester, 1).width, closeTo(100, .01));
    expect(calls, isEmpty);
  });

  testWidgets('轻点立即执行，反馈完成后停帧，反向按压能从当前位置接续', (tester) async {
    await tester.pumpWidget(host());
    await tester.tap(_button(0));
    expect(calls, [0]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(_face(tester, 0).width, greaterThan(100));
    final g = await hold(tester, 1);
    expect(_face(tester, 1).width, closeTo(112, .01));
    await g.up();
    await tester.pumpAndSettle();
    expect(calls, [0, 1]);
    expect(_face(tester, 1).width, closeTo(100, .01));
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('压缩受邻项内边距限制，按住时禁用或减少动态都回到原位', (tester) async {
    await tester.pumpWidget(host(inset: 12));
    final g = await hold(tester, 1);
    expect(_face(tester, 0).width, closeTo(96, .01));
    await tester.pumpWidget(host(disabled: 1));
    await tester.pumpAndSettle();
    expect(_face(tester, 0).width, closeTo(100, .01));
    await g.up();
    await tester.tap(_button(1));
    expect(calls, isEmpty);
    await tester.pumpWidget(host(reduce: true));
    final still = await hold(tester, 0);
    expect(_face(tester, 0).width, closeTo(100, .01));
    expect(tester.hasRunningAnimations, isFalse);
    await still.up();
    expect(calls, [0]);
  });

  testWidgets('悬停及键盘聚焦不联动，空格和回车各调用一次', (tester) async {
    await tester.pumpWidget(host());
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    await mouse.moveTo(tester.getCenter(_button(0)));
    Focus.of(tester.element(find.text('按钮1'))).requestFocus();
    await tester.pumpAndSettle();
    expect(_face(tester, 0).width, closeTo(100, .01));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(calls, [1, 1]);
    await mouse.removePointer();
  });

  testWidgets('滚动获胜时不执行操作，释放动画不滞留', (tester) async {
    await tester.pumpWidget(host(scrolling: true));
    final initial = tester.getCenter(_button(1));
    final drag = await hold(tester, 1);
    await drag.moveBy(const Offset(0, -50));
    await drag.moveBy(const Offset(0, -20));
    await drag.up();
    await tester.pumpAndSettle();
    expect(tester.getCenter(_button(1)).dy, lessThan(initial.dy));
    expect(calls, isEmpty);
    expect(tester.hasRunningAnimations, isFalse);
  });
  testWidgets('两个触点按住相邻动作互不挤压，先松开的一侧恢复让位', (tester) async {
    await tester.pumpWidget(host());
    final a = await hold(tester, 0);
    final b = await hold(tester, 1);
    expect(_face(tester, 0).width, closeTo(100, .01));
    expect(_face(tester, 1).width, closeTo(100, .01));
    await a.cancel();
    await tester.pumpAndSettle();
    expect(_face(tester, 1).width, closeTo(112, .01));
    expect(
      _face(tester, 1).left,
      greaterThanOrEqualTo(tester.getRect(_button(0)).right),
    );
    await b.up();
    await tester.pumpAndSettle();
    expect(calls, [1]);
  });

  testWidgets('按压途中重排和移除动作，状态跟随键，不留运动', (tester) async {
    await tester.pumpWidget(host(order: const [0, 1, 2], width: 324));
    final g = await hold(tester, 0);
    await tester.pumpWidget(host(order: const [2, 1, 0], width: 324));
    await tester.pumpAndSettle();
    expect(_face(tester, 0).width, closeTo(112, .01));
    expect(_face(tester, 2).width, closeTo(100, .01));
    await tester.pumpWidget(host(order: const [2, 1]));
    await g.up();
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(_face(tester, 1).width, closeTo(100, .01));
    expect(tester.takeException(), isNull);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('无宽度上限的工具栏按最长按钮等分空间', (tester) async {
    await tester.pumpWidget(
      progressHost(
        Row(
          children: [
            FluxActionButtonGroup(
              children: [
                FluxButton(
                  key: const ValueKey(0),
                  onPressed: () {},
                  child: const Text('一'),
                ),
                FluxButton(
                  key: const ValueKey(1),
                  onPressed: () {},
                  child: const Text('两个'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    expect(tester.getSize(_button(0)).width, tester.getSize(_button(1)).width);
    expect(tester.takeException(), isNull);
  });
}
