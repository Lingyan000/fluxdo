import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

Widget _host(
  Widget dialog, {
  double width = 400,
  double keyboard = 0,
  double scale = 1,
}) => progressHost(
  SizedBox(
    width: width,
    height: 600,
    child: MediaQuery(
      data: MediaQueryData(
        size: Size(width, 600),
        viewInsets: EdgeInsets.only(bottom: keyboard),
        textScaler: TextScaler.linear(scale),
      ),
      child: dialog,
    ),
  ),
);

void main() {
  testWidgets('跨过 400 逻辑像素时面板宽度连续，显式边距仍优先', (tester) async {
    for (final width in [399.0, 400.0, 401.0]) {
      await tester.pumpWidget(
        _host(const FluxAlertDialog(title: Text('标题')), width: width),
      );
      expect(tester.getSize(find.byType(FluxSurface)).width, width - 48);
    }
    await tester.pumpWidget(
      _host(
        const FluxAlertDialog(
          insetPadding: EdgeInsets.symmetric(horizontal: 12),
          title: Text('标题'),
        ),
      ),
    );
    expect(tester.getSize(find.byType(FluxSurface)).width, 376);
  });

  testWidgets('键盘开合逐帧避让，长正文单独滚动，操作始终可见', (tester) async {
    final dialog = FluxAlertDialog(
      scrollable: true,
      title: const Text('保存'),
      content: Builder(
        builder: (context) {
          expect(MediaQuery.viewInsetsOf(context).bottom, 0);
          return const SizedBox(height: 700);
        },
      ),
      actions: [FluxButton(onPressed: () {}, child: const Text('确定'))],
    );
    for (final inset in [0.0, 116.0, 305.0, 175.0, 0.0]) {
      await tester.pumpWidget(_host(dialog, keyboard: inset));
      expect(
        tester.getBottomLeft(find.byType(FluxSurface)).dy,
        600 - inset - 24,
      );
      expect(find.text('确定').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('大字号选择列表在可用高度缩小时仍能滚到末项，标题不移位', (tester) async {
    int? selected;
    var cancelled = false;
    await tester.pumpWidget(
      _host(
        FluxChoiceDialog(
          title: const Text('选择范围'),
          action: FluxButton(
            onPressed: () => cancelled = true,
            variant: FluxButtonVariant.tonal,
            child: const Text('取消'),
          ),
          children: [
            for (var i = 0; i < 20; i++)
              FluxDialogOption(
                onPressed: () => selected = i,
                child: Text('选项 $i'),
              ),
          ],
        ),
        width: 320,
        keyboard: 200,
        scale: 1.6,
      ),
    );
    final title = find.text('选择范围');
    final cancel = find.text('取消');
    final start = tester.getTopLeft(title);
    final actionStart = tester.getTopLeft(cancel);
    final last = find.text('选项 19');
    expect(last.hitTestable(), findsNothing);
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(title), start);
    expect(tester.getTopLeft(cancel), actionStart);
    await tester.tap(last);
    expect(selected, 19);
    await tester.tap(cancel);
    expect(cancelled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('短操作均分宽度，长操作自动换行并保留原按钮的状态和回调', (tester) async {
    var accepted = false;
    final cancel = FluxButton(
      variant: FluxButtonVariant.plain,
      onPressed: () {},
      child: const Text('取消'),
    );
    final save = FluxButton(
      onPressed: () => accepted = true,
      child: const Text('保存'),
    );
    Widget dialog(Widget primary) => FluxAlertDialog(
      title: const Text('提示'),
      content: const Text('保存修改吗？'),
      actions: [cancel, primary],
    );
    await tester.pumpWidget(_host(dialog(save)));
    final first = tester.getRect(find.byWidget(cancel));
    final second = tester.getRect(find.byWidget(save));
    expect(first.width, second.width);
    expect(first.top, second.top);
    expect(first.right, lessThan(second.left));
    await tester.tap(find.byWidget(save));
    expect(accepted, isTrue);

    const long = FluxButton(onPressed: null, child: Text('保存修改并返回上一页'));
    await tester.pumpWidget(_host(dialog(long), width: 320, scale: 1.5));
    final top = tester.getRect(find.byWidget(long));
    final bottom = tester.getRect(find.byWidget(cancel));
    expect(top.bottom, lessThan(bottom.top));
    expect(top.width, 320 - 48 - 48);
    expect(bottom.width, top.width);
    expect(tester.takeException(), isNull);
  });

  testWidgets('显式取消横排在起始侧，方向翻转等高等宽，纵排在底部且保留焦点', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    final save = FluxButton(
      onPressed: () {},
      focusNode: node,
      child: const SizedBox(width: 94, height: 38),
    );
    final cancel = FluxButton(onPressed: () {}, child: const Text('取消'));
    final dialog = FluxAlertDialog(
      actions: [
        save,
        FluxDialogAction.cancel(child: cancel),
      ],
    );
    for (final dir in TextDirection.values) {
      await tester.pumpWidget(
        _host(Directionality(textDirection: dir, child: dialog)),
      );
      final primary = tester.getRect(find.byWidget(save));
      final secondary = tester.getRect(find.byWidget(cancel));
      expect(secondary.size, primary.size);
      expect(secondary.top, primary.top);
      expect(secondary.left < primary.left, dir == TextDirection.ltr);
    }
    node.requestFocus();
    await tester.pump();
    expect(node.hasFocus, isTrue);
    final original = tester.element(find.byWidget(save));
    await tester.pumpWidget(
      _host(
        Directionality(textDirection: TextDirection.ltr, child: dialog),
        width: 300,
      ),
    );
    expect(tester.element(find.byWidget(save)), same(original));
    expect(node.hasFocus, isTrue);
    expect(
      tester.getBottomLeft(find.byWidget(save)).dy,
      lessThan(tester.getTopLeft(find.byWidget(cancel)).dy),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('三个短操作仍逐行通栏，只有显式取消调整顺序', (tester) async {
    final first = FluxButton(onPressed: () {}, child: const Text('甲'));
    final second = FluxButton(onPressed: () {}, child: const Text('乙'));
    final last = FluxButton(onPressed: () {}, child: const Text('丙'));
    await tester.pumpWidget(
      _host(
        FluxAlertDialog(
          actions: [
            first,
            FluxDialogAction.cancel(child: last),
            second,
          ],
        ),
      ),
    );
    final a = tester.getRect(find.byWidget(first));
    final b = tester.getRect(find.byWidget(second));
    final c = tester.getRect(find.byWidget(last));
    expect(a.bottom, lessThan(b.top));
    expect(b.bottom, lessThan(c.top));
    for (final rect in [a, b, c]) {
      expect(rect.width, 400 - 48 - 48);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('键盘和大字号下，正文与过长的操作区均能独立滚动到末项', (tester) async {
    var cancelled = false;
    await tester.pumpWidget(
      _host(
        FluxAlertDialog(
          scrollable: true,
          content: const Column(children: [SizedBox(height: 700), Text('末行')]),
          actions: [
            FluxDialogAction.cancel(
              child: FluxButton(
                onPressed: () => cancelled = true,
                child: const Text('取消'),
              ),
            ),
            for (var i = 0; i < 6; i++)
              FluxButton(onPressed: () {}, child: Text('操作 $i')),
          ],
        ),
        keyboard: 350,
        scale: 1.8,
      ),
    );
    final cancel = find.text('取消');
    final end = find.text('末行');
    expect(end.hitTestable(), findsNothing);
    expect(cancel.hitTestable(), findsNothing);
    await tester.ensureVisible(end);
    await tester.pumpAndSettle();
    expect(end.hitTestable(), findsOneWidget);
    expect(cancel.hitTestable(), findsNothing);
    await tester.ensureVisible(cancel);
    await tester.pumpAndSettle();
    expect(end.hitTestable(), findsOneWidget);
    await tester.tap(cancel);
    expect(cancelled, isTrue);
    expect(tester.takeException(), isNull);
  });
}
