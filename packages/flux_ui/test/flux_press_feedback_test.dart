import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

void main() {
  const key = ValueKey('卡片内容');
  const action = ValueKey('内部图标');
  final card = find.byKey(key);
  final icon = find.byKey(action);
  late int taps, actions, previews;

  setUp(() {
    taps = actions = previews = 0;
  });

  Widget host({
    bool reduced = false,
    bool enabled = true,
    ScrollController? scroll,
  }) {
    final surface = FluxPressable(
      onTap: enabled ? () => taps++ : null,
      onLongPress: enabled ? () => previews++ : null,
      pressStyle: FluxPressStyle.content,
      child: SizedBox(
        key: key,
        width: 360,
        height: 96,
        child: Align(
          alignment: Alignment.centerRight,
          child: FluxPressable(
            onTap: () => actions++,
            pressStyle: FluxPressStyle.icon,
            child: const SizedBox.square(key: action, dimension: 40),
          ),
        ),
      ),
    );
    return progressHost(
      MediaQuery(
        data: MediaQueryData(reduceMotion: reduced),
        child: scroll == null
            ? surface
            : SingleChildScrollView(
                controller: scroll,
                child: Column(
                  children: [surface, const SizedBox(height: 1200)],
                ),
              ),
      ),
    );
  }

  double progress(WidgetTester tester, FluxPressStyle style) => tester
      .widgetList<FluxPressFeedback>(find.byType(FluxPressFeedback))
      .singleWhere((w) => w.style == style)
      .controller
      .value;

  testWidgets('卡片快点立即执行，松手仍有反馈，内收不改变点击范围', (tester) async {
    await tester.pumpWidget(host());
    final bounds = tester.getRect(card);
    await tester.tap(card);
    expect(taps, 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 52));
    final pressed = tester.getRect(card);
    expect(pressed.width, inInclusiveRange(356, 359.9));
    expect(pressed.center, offsetMoreOrLessEquals(bounds.center));
    expect(tester.getSize(card), bounds.size);
    await tester.pumpAndSettle();
    expect(tester.getRect(card), bounds);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('内部操作按下后只有自身减淡，不牵动卡片、不触发预览', (tester) async {
    await tester.pumpWidget(host());
    final bounds = tester.getRect(card);
    final finger = await tester.startGesture(tester.getCenter(icon));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 110));
    expect(progress(tester, FluxPressStyle.content), 0);
    expect(progress(tester, FluxPressStyle.icon), greaterThan(.9));
    expect(tester.getRect(card), bounds);
    await tester.pump(const Duration(milliseconds: 500));
    await finger.up();
    await tester.pumpAndSettle();
    expect(previews, 0);
    expect(taps, 0);
    final before = actions;
    await tester.tap(icon);
    await tester.pumpAndSettle();
    expect(actions, before + 1);
    expect(taps, 0);
    await tester.longPress(card);
    await tester.pumpAndSettle();
    expect(previews, 1);
    expect(progress(tester, FluxPressStyle.content), 0);
  });

  for (final isCard in [false, true]) {
    testWidgets('${isCard ? "预览卡片" : "列表行"}内点独立图标，外层保持原位且不高亮', (tester) async {
      final states = WidgetStatesController();
      addTearDown(states.dispose);
      final content = SizedBox(
        key: key,
        width: 250,
        height: 80,
        child: Align(
          alignment: Alignment.centerRight,
          child: FluxIconButton(
            icon: const SizedBox.square(key: action, dimension: 20),
            onPressed: () => actions++,
          ),
        ),
      );
      await tester.pumpWidget(
        progressHost(
          isCard
              ? FluxPressable(
                  cardPress: true,
                  onTap: () => taps++,
                  statesController: states,
                  child: content,
                )
              : FluxListAction(
                  onTap: () => taps++,
                  statesController: states,
                  child: content,
                ),
        ),
      );
      final bounds = tester.getRect(card);
      final finger = await tester.startGesture(tester.getCenter(icon));
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 110));
      expect(progress(tester, FluxPressStyle.icon), greaterThan(.9));
      expect(states.value, isNot(contains(WidgetState.pressed)));
      expect(tester.getRect(card), bounds);
      await finger.up();
      await tester.pumpAndSettle();
      expect(actions, 1);
      expect(taps, 0);
      await tester.tap(card);
      await tester.pumpAndSettle();
      expect(taps, 1);
    });
  }

  testWidgets('滚动获胜或操作禁用时撤掉反馈，不补播点击', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(host(scroll: scroll));
    final finger = await tester.startGesture(tester.getCenter(card));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 70));
    expect(progress(tester, FluxPressStyle.content), greaterThan(0));
    await finger.moveBy(const Offset(0, -30));
    await finger.moveBy(const Offset(0, -20));
    await tester.pump();
    expect(scroll.offset, greaterThan(0));
    expect(progress(tester, FluxPressStyle.content), 0);
    await finger.up();
    await tester.pumpAndSettle();
    await tester.pumpWidget(host());
    final down = await tester.startGesture(tester.getCenter(card));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 60));
    await tester.pumpWidget(host(enabled: false));
    expect(progress(tester, FluxPressStyle.content), 0);
    await down.up();
    await tester.pumpAndSettle();
    expect(taps, 0);
  });

  testWidgets('减少动态仍有静态反馈，取消不残留', (tester) async {
    await tester.pumpWidget(host(reduced: true));
    final bounds = tester.getRect(card);
    final finger = await tester.startGesture(bounds.center);
    await tester.pump(const Duration(milliseconds: 120));
    expect(progress(tester, FluxPressStyle.content), 1);
    expect(tester.getRect(card), bounds);
    await finger.cancel();
    await tester.pump();
    expect(progress(tester, FluxPressStyle.content), 0);
    expect(tester.binding.transientCallbackCount, 0);
  });
}
