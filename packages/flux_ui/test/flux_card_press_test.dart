import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _face = ValueKey('选项预览');
const _neighbor = ValueKey('相邻选项');

Widget _host(
  VoidCallback? onTap, {
  double width = 144,
  bool cardPress = true,
  bool reduceMotion = false,
  ScrollController? scroll,
}) {
  final cards = Column(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (scroll != null) const SizedBox(height: 160),
      FluxPressable(
        cardPress: cardPress,
        onTap: onTap,
        child: ColoredBox(
          key: _face,
          color: testTheme.colors.panel,
          child: SizedBox(width: width, height: 96),
        ),
      ),
      const SizedBox(height: 8),
      const SizedBox.square(key: _neighbor, dimension: 96),
      if (scroll != null) const SizedBox(height: 800),
    ],
  );
  return progressHost(
    MediaQuery(
      data: MediaQueryData(reduceMotion: reduceMotion),
      child: scroll == null
          ? cards
          : SingleChildScrollView(controller: scroll, child: cards),
    ),
  );
}

void main() {
  final face = find.byKey(_face);
  final neighbor = find.byKey(_neighbor);

  testWidgets('快点立即提交一次，松手后仍能看到卡片按下并复位', (tester) async {
    var taps = 0;
    await tester.pumpWidget(_host(() => taps++));
    final initial = tester.getRect(face);
    await tester.tap(face);
    expect(taps, 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(tester.getRect(face).width, lessThan(initial.width - 1));
    await tester.pumpAndSettle();
    expect(tester.getRect(face), initial);
    expect(taps, 1);
  });

  testWidgets('小卡和宽卡按长边缩放，原边缘仍可命中，相邻项不动', (tester) async {
    var taps = 0;
    for (final (width, scale) in [(144.0, .94), (320.0, .96)]) {
      await tester.pumpWidget(_host(() => taps++, width: width));
      final initial = tester.getRect(face);
      final adjacent = tester.getRect(neighbor);
      final edge = initial.centerLeft + const Offset(1, 0);
      final press = await tester.startGesture(edge);
      await tester.pumpAndSettle();
      final pressed = tester.getRect(face);
      expect(pressed.width / width, closeTo(scale, .001));
      expect(pressed.height / initial.height, closeTo(scale, .001));
      expect(pressed.center, offsetMoreOrLessEquals(initial.center));
      expect(tester.getSize(face), initial.size);
      expect(tester.getRect(neighbor), adjacent);
      expect(pressed.contains(edge), isFalse);
      expect(
        tester.hitTestOnBinding(edge).path.map((entry) => entry.target),
        contains(tester.renderObject(face)),
      );
      await press.cancel();
      await tester.pumpAndSettle();
      expect(tester.getRect(face), initial);
      expect(taps, 0);
    }
  });

  testWidgets('手指转为滚动时立即让出手势，停下不抬手也能复位', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var taps = 0;
    await tester.pumpWidget(_host(() => taps++, scroll: scroll));
    final width = tester.getRect(face).width;
    final press = await tester.startGesture(tester.getCenter(face));
    await tester.pumpAndSettle();
    expect(tester.getRect(face).width, lessThan(width));
    await press.moveBy(const Offset(0, -30));
    await press.moveBy(const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    expect(tester.getRect(face).width, width);
    await press.up();
    await tester.pumpAndSettle();
    expect(taps, 0);
  });

  testWidgets('禁用、减少动态和普通操作保持原尺寸，只有启用项能提交', (tester) async {
    var taps = 0;
    for (final host in [
      _host(null),
      _host(() => taps++, reduceMotion: true),
      _host(() => taps++, cardPress: false),
    ]) {
      await tester.pumpWidget(host);
      final initial = tester.getRect(face);
      final press = await tester.startGesture(initial.center);
      await tester.pumpAndSettle();
      expect(tester.getRect(face), initial);
      await press.up();
      await tester.pumpAndSettle();
    }
    expect(taps, 2);
  });
}
