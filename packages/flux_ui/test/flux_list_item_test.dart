import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  testWidgets('插入和移除未标记的说明行时保留其他行的键盘焦点', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    Widget group(bool hint) => progressHost(
      FluxListGroup(
        children: [
          if (hint) const Text('说明'),
          Focus(
            key: const ValueKey('entry'),
            focusNode: focus,
            child: const Text('内容'),
          ),
        ],
      ),
    );
    await tester.pumpWidget(group(false));
    final original = tester.element(find.text('内容'));
    focus.requestFocus();
    await tester.pump();
    for (final hint in [true, false]) {
      await tester.pumpWidget(group(hint));
      expect(tester.element(find.text('内容')), same(original));
      expect(focus.hasFocus, isTrue);
      // 首尾位置改变会更新轮廓，未标记的说明不应让原有行收起。
      final transition = tester.widget<SizeTransition>(
        find.byType(SizeTransition),
      );
      expect(transition.sizeFactor.value, 1);
      await tester.pumpAndSettle();
      expect(tester.hasRunningAnimations, isFalse);
    }
  });

  testWidgets('首帧已经选中时整组离开组件树，不创建复位动画', (tester) async {
    await tester.pumpWidget(
      progressHost(
        RadioGroup<int>(
          groupValue: 0,
          onChanged: (_) {},
          child: const FluxListGroup(
            children: [
              FluxRadioRow(value: 0, title: Text('已选中')),
              FluxRadioRow(value: 1, title: Text('未选中')),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('分组直接挂在 Widgets 树，静态行不分配增删动画，行距由位置决定', (tester) async {
    await tester.pumpWidget(
      progressHost(
        const FluxListGroup(
          children: [
            SizedBox(height: 40, width: 120),
            SizedBox(height: 50, width: 120),
            SizedBox(height: 60, width: 120),
          ],
        ),
      ),
    );
    final items = find.byType(FluxListItemSurface);
    expect(items, findsNWidgets(3));
    expect(find.byType(SizeTransition), findsNothing);
    expect(tester.getSize(find.byType(FluxListGroup)).height, 154);
    expect(
      tester.getTopLeft(items.at(1)).dy - tester.getBottomLeft(items.first).dy,
      2,
    );
    expect(
      tester.widget<FluxListItemSurface>(items.first).shapes.rest.topLeft.x,
      20,
    );
    expect(
      tester.widget<FluxListItemSurface>(items.last).shapes.rest.topLeft.x,
      5,
    );
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('分段列表保留显式指定的行间距', (tester) async {
    await tester.pumpWidget(
      progressHost(
        const FluxListGroup(
          gap: 3,
          children: [
            SizedBox(height: 40, width: 120),
            SizedBox(height: 50, width: 120),
          ],
        ),
      ),
    );
    final items = find.byType(FluxListItemSurface);
    expect(
      tester.getTopLeft(items.last).dy - tester.getBottomLeft(items.first).dy,
      3,
    );
  });

  testWidgets('带稳定标识的条目快速移除再插入时复用内容且不重播其他行', (tester) async {
    const twoRows = 80 + FluxListGroup.defaultGap;
    const threeRows = 120 + 2 * FluxListGroup.defaultGap;
    Widget host(List<int> ids) => progressHost(
      FluxListGroup(
        children: [
          for (final id in ids)
            SizedBox(
              key: ValueKey(id),
              width: 120,
              height: 40,
              child: Text('$id'),
            ),
        ],
      ),
    );
    await tester.pumpWidget(host([0, 1, 2]));
    final original = tester.element(find.text('1'));
    await tester.pumpWidget(host([0, 2]));
    await tester.pump(const Duration(milliseconds: 60));
    expect(
      tester.getSize(find.byType(FluxListGroup)).height,
      inExclusiveRange(twoRows, threeRows),
    );
    await tester.pumpWidget(host([2, 1, 0]));
    await tester.pumpAndSettle();
    expect(tester.element(find.text('1')), same(original));
    expect(tester.getSize(find.byType(FluxListGroup)).height, threeRows);
    expect(tester.hasRunningAnimations, isFalse);
  });

  test('分段只改静止轮廓，交互时四角统一，选中和聚焦优先于悬停', () {
    const shapes = FluxShapes();
    final small = shapes.radius(4);
    final large = shapes.radius(16);
    for (final (index, count, top, bottom) in [
      (0, 1, large, large),
      (0, 3, large, small),
      (1, 3, small, small),
      (2, 3, small, large),
    ]) {
      final item = FluxListItemShapes.segmented(
        shapes,
        index: index,
        count: count,
        outerRadius: 16,
        innerRadius: 4,
      );
      expect(item.resolve({}), BorderRadius.vertical(top: top, bottom: bottom));
      expect(item.resolve({WidgetState.hovered}), shapes.borderRadius(12));
      for (final state in [
        WidgetState.pressed,
        WidgetState.focused,
        WidgetState.selected,
        WidgetState.dragged,
      ]) {
        expect(
          item.resolve({state, WidgetState.hovered}),
          shapes.borderRadius(16),
        );
        expect(item.resolve({state, WidgetState.disabled}), item.rest);
      }
    }
  });

  test('主题分别限制三档圆角，方角主题没有额外形变', () {
    FluxListItemShapes item(FluxShapes shapes) =>
        FluxListItemShapes.segmented(shapes, index: 1, count: 3);
    final scaled = item(const FluxShapes(scale: .5, max: 8));
    expect(scaled.rest, BorderRadius.circular(2.5));
    expect(scaled.hovered, BorderRadius.circular(7.5));
    expect(scaled.active, BorderRadius.circular(8));
    final sharp = item(const FluxShapes(max: 0));
    expect(sharp.rest, BorderRadius.zero);
    expect(sharp.hovered, BorderRadius.zero);
    expect(sharp.active, BorderRadius.zero);
  });

  testWidgets('普通行只改变反馈层，按下时可中断悬停，取消后回到指针状态', (tester) async {
    var count = 0;
    await tester.pumpWidget(
      progressHost(FluxListRow(title: const Text('操作'), onTap: () => count++)),
    );
    final row = find.byType(FluxListRow);
    final bounds = tester.getRect(row);
    void expectRadius(Matcher matcher) {
      expect(
        row,
        paints..something(
          (method, args) =>
              method == #drawRSuperellipse &&
              matcher.matches((args.first as RSuperellipse).tlRadiusX, {}),
        ),
      );
    }

    expect(row, paintsExactlyCountTimes(#drawRSuperellipse, 0));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(bounds.center);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expectRadius(inExclusiveRange(4, 12));
    await mouse.down(bounds.center);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expectRadius(equals(16));
    await mouse.cancel();
    await tester.pumpAndSettle();
    expectRadius(equals(12));
    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(row, paintsExactlyCountTimes(#drawRSuperellipse, 0));
    expect(tester.getRect(row), bounds);
    expect(count, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
