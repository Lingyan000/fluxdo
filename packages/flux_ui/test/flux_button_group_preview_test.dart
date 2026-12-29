import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  late List<int?> previews;
  late List<int> commits;
  setUp(() {
    previews = [];
    commits = [];
  });
  Widget sample({
    bool rtl = false,
    bool scroll = false,
    bool disabled = false,
    ScrollController? controller,
  }) {
    final group = FluxButtonGroup<int>.connected(
      selected: 0,
      scrollable: scroll,
      onPreview: previews.add,
      items: [
        for (var i = 0; i < (scroll ? 9 : 3); i++)
          FluxButtonGroupItem(
            value: i,
            label: Text('item$i'),
            enabled: !disabled || i != 1,
          ),
      ],
      onSelected: commits.add,
    );
    return WidgetsApp(
      color: testTheme.colors.surface,
      builder: (_, _) => Directionality(
        textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
        child: FluxTheme(
          data: testTheme,
          child: Center(
            child: SizedBox(
              width: 360,
              height: 160,
              child: controller == null
                  ? Center(child: group)
                  : ListView(
                      controller: controller,
                      children: [
                        const SizedBox(height: 75),
                        group,
                        const SizedBox(height: 900),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Offset at(WidgetTester tester, int n) =>
      tester.getCenter(find.text('item$n'));
  for (final rtl in [false, true]) {
    testWidgets('横拖来回按真实项目预览，仅在松开时提交一次 rtl=$rtl', (tester) async {
      await tester.pumpWidget(sample(rtl: rtl));
      final drag = await tester.startGesture(at(tester, 0));
      await drag.moveTo(at(tester, 2));
      await tester.pump();
      expect(previews.last, 2);
      await drag.moveTo(at(tester, 2) + const Offset(2, 2));
      await drag.moveTo(at(tester, 1));
      await tester.pump();
      expect(previews, [2, 1]);
      expect(commits, isEmpty);
      expect(
        tester.getSemantics(find.text('item0')),
        isSemantics(isSelected: true),
      );
      await drag.up();
      await tester.pumpAndSettle();
      expect(commits, [1]);
      expect(previews, [2, 1, null]);
      await tester.tap(find.text('item2'));
      await tester.pumpAndSettle();
      expect(commits, [1, 2]);
    });
  }

  testWidgets('移出、系统撤销、切换为禁用项都不提交', (tester) async {
    await tester.pumpWidget(sample());
    for (final reason in ['outside', 'cancel', 'disabled']) {
      final drag = await tester.startGesture(at(tester, 0));
      await drag.moveTo(at(tester, 1));
      await tester.pump();
      expect(previews.last, 1);
      if (reason == 'cancel') {
        await drag.cancel();
      } else {
        if (reason == 'outside') {
          await drag.moveTo(at(tester, 1) + const Offset(0, 100));
        }
        if (reason == 'disabled') {
          await tester.pumpWidget(sample(disabled: true));
        }
        await drag.up();
      }
      await tester.pumpAndSettle();
      expect(previews.last, isNull);
      expect(commits, isEmpty);
    }
  });

  testWidgets('禁用项不能开始或接收滑选，纵拖交给父列表', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(sample(disabled: true, controller: scroll));
    await tester.dragFrom(at(tester, 1), const Offset(120, 0));
    await tester.pumpAndSettle();
    expect(previews, isEmpty);
    final drag = await tester.startGesture(at(tester, 0));
    await drag.moveTo(at(tester, 2));
    await drag.moveTo(at(tester, 1));
    await drag.up();
    await tester.pumpAndSettle();
    expect(previews, [2, null]);
    expect(commits, isEmpty);
    await tester.dragFrom(at(tester, 0), const Offset(4, -80));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    expect(commits, isEmpty);
  });

  testWidgets('可滚动组横拖不预览不改值', (tester) async {
    await tester.pumpWidget(sample(scroll: true));
    final start = at(tester, 1);
    await tester.dragFrom(start, const Offset(-150, 0));
    await tester.pumpAndSettle();
    expect(at(tester, 1).dx, lessThan(start.dx));
    expect(previews, isEmpty);
    expect(commits, isEmpty);
  });

  testWidgets('鼠标离开撤销，键盘跳过禁用项，Esc 取消、回车提交', (tester) async {
    await tester.pumpWidget(sample(disabled: true));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    await mouse.moveTo(at(tester, 2));
    await tester.pumpAndSettle();
    expect(previews, [2]);
    await mouse.moveTo(Offset.zero);
    await tester.pumpAndSettle();
    expect(previews.last, isNull);
    await mouse.removePointer();
    Focus.of(tester.element(find.text('item0'))).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    expect(previews.last, 2);
    expect(commits, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(previews.last, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(commits, [2]);
    expect(previews.last, isNull);
  });
}
