import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:common_ui/common_ui.dart';

void main() {
  testWidgets('第一行移除与清空时没有残留间隙，再插入只挂载一份', (tester) async {
    final items = ValueNotifier([0, 1, 2]);
    addTearDown(items.dispose);
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: SingleChildScrollView(
            child: ValueListenableBuilder<List<int>>(
              valueListenable: items,
              builder: (_, values, _) => FluxListGroup(
                children: [
                  for (final value in values)
                    SizedBox(
                      key: ValueKey(value),
                      height: 50,
                      child: Text('row $value'),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    const gap = FluxListGroup.defaultGap;
    expect(tester.getSize(find.byType(FluxListGroup)).height, 150 + 2 * gap);
    items.value = [1, 2];
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(FluxListGroup)).height, 100 + gap);
    items.value = [];
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(FluxListGroup)).height, 0);
    items.value = [1];
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byType(FluxListGroup)).height, 50);
    expect(find.text('row 1'), findsOneWidget);
  });
  testWidgets('快速显隐保持行 State，减少动态效果时立即完成', (tester) async {
    final visible = ValueNotifier(true);
    addTearDown(visible.dispose);
    final focus = FocusNode();
    addTearDown(focus.dispose);
    final controller = TextEditingController(text: 'draft');
    addTearDown(controller.dispose);
    Widget host(bool reduced) => AppWindow(
      home: MediaQuery(
        data: MediaQueryData(reduceMotion: reduced),
        child: FluxScaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: visible,
            builder: (_, show, _) => FluxListGroup(
              children: [
                const SizedBox(key: ValueKey('first'), height: 48),
                if (show)
                  FluxTextField(
                    key: const ValueKey('input'),
                    controller: controller,
                    focusNode: focus,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpWidget(host(false));
    final element = tester.element(find.byType(FluxTextField));
    focus.requestFocus();
    await tester.pump();
    visible.value = false;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(focus.hasFocus, isFalse);
    visible.value = true;
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(FluxTextField)), same(element));
    expect(controller.text, 'draft');
    await tester.pumpWidget(host(true));
    visible.value = false;
    await tester.pump();
    expect(find.byType(FluxTextField), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
