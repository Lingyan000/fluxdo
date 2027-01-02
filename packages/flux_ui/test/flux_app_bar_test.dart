import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Widget _host(Widget bar, {TextDirection direction = TextDirection.ltr}) =>
    Directionality(
      textDirection: direction,
      child: FluxTheme(
        data: testTheme,
        child: Center(child: SizedBox(width: 240, child: bar)),
      ),
    );

Widget _pane(Widget header, Widget body) => _host(
  MediaQuery(
    data: const MediaQueryData(),
    child: ScrollNotificationObserver(
      child: Column(
        children: [
          header,
          Expanded(child: body),
        ],
      ),
    ),
  ),
);

DecoratedBox _divider(WidgetTester tester) => tester.widget<DecoratedBox>(
  find.descendant(
    of: find.byType(FluxScrollDivider),
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.position == DecorationPosition.foreground,
    ),
  ),
);

BorderSide? _line(WidgetTester tester) {
  final decoration = _divider(tester).decoration as BoxDecoration;
  return (decoration.border as Border?)?.bottom;
}

ScrollController _controller() {
  final controller = ScrollController();
  addTearDown(controller.dispose);
  return controller;
}

void main() {
  testWidgets('显式模糊不叠滚动分隔线，回退到实色时恢复分隔线', (tester) async {
    final controller = _controller();
    for (final enabled in [true, false]) {
      await tester.pumpWidget(
        BlurSettingsScope(
          settings: BlurSettings(enabled: enabled),
          child: _pane(
            const FluxAppBar(
              title: Text('详情'),
              backgroundMode: FluxBarBackground.blur,
              dividerOnScroll: true,
            ),
            ListView(
              controller: controller,
              children: const [SizedBox(height: 1200)],
            ),
          ),
        ),
      );
      controller.jumpTo(36);
      await tester.pump();
      expect(_line(tester), enabled ? isNull : isNotNull);
      expect(
        find.byType(BackdropFilter),
        enabled ? findsOneWidget : findsNothing,
      );
      controller.jumpTo(0);
      await tester.pump();
      expect(_line(tester), isNull);
    }
  });

  testWidgets('窄栏中长标题省略，前导和尾部操作保留位置与点击区域', (tester) async {
    var taps = 0;
    const title = '一个无法在窄栏中完整显示的很长很长的标题';
    const leading = SizedBox.square(dimension: 40);
    final action = GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () => taps++,
      child: const SizedBox(width: 64, height: 40),
    );
    final bar = FluxAppBar(
      title: const Text(title),
      leading: leading,
      actions: [action],
      height: 48,
      backgroundColor: testTheme.colors.panel,
    );
    await tester.pumpWidget(_host(bar));
    final bounds = tester.getRect(find.byWidget(bar));
    expect(bounds.height, bar.preferredSize.height);
    final start = tester.getRect(find.byType(FluxBarActionGroup).first);
    expect(start.left, bounds.left + 12);
    expect(start.center, tester.getCenter(find.byWidget(leading)));
    expect(tester.getRect(find.byWidget(action)).right, bounds.right - 12);
    final text = find.text(title);
    final paragraph = tester.renderObject<RenderParagraph>(text);
    expect(paragraph.didExceedMaxLines, isTrue);
    expect(paragraph.overflow, TextOverflow.ellipsis);
    expect(
      tester.getSemantics(text),
      isSemantics(label: title, isHeader: true),
    );
    await tester.tap(find.byWidget(action));
    expect(taps, 1);
  });

  testWidgets('从右向左时边距和操作顺序跟随文字方向，组合标题使用剩余空间', (tester) async {
    const leading = SizedBox.square(dimension: 40);
    const first = SizedBox(width: 36, height: 40);
    const last = SizedBox(width: 48, height: 40);
    const title = Row(
      children: [
        Text('分类'),
        Flexible(child: Text('详情')),
      ],
    );
    const bar = FluxAppBar(
      title: title,
      leading: leading,
      actions: [first, last],
    );
    await tester.pumpWidget(_host(bar, direction: TextDirection.rtl));
    Rect rect(Widget widget) => tester.getRect(find.byWidget(widget));
    expect(rect(bar).height, 56);
    final start = tester.getRect(find.byType(FluxBarActionGroup).first);
    expect(start.right, rect(bar).right - 12);
    expect(start.center, rect(leading).center);
    expect(rect(title).right, lessThan(rect(leading).left));
    expect(rect(title).left, greaterThan(rect(first).right));
    expect(rect(first).left, rect(last).right);
    expect(rect(last).left, rect(bar).left + 12);
    expect(find.byType(FluxScrollDivider), findsNothing);
  });

  testWidgets('搜索态保留输入语义，底部栏占满宽度并按声明高度布局', (tester) async {
    const strip = PreferredSize(
      preferredSize: Size.fromHeight(36),
      child: SizedBox.shrink(),
    );
    final bar = FluxAppBar(
      title: Semantics(
        container: true,
        textField: true,
        child: const Text('搜索'),
      ),
      titleIsHeader: false,
      height: 48,
      bottom: strip,
    );
    await tester.pumpWidget(_host(bar));
    final bounds = tester.getRect(find.byWidget(bar));
    expect(bar.preferredSize.height, 84);
    expect(bounds.height, bar.preferredSize.height);
    expect(
      tester.getRect(find.byWidget(strip)),
      Rect.fromLTWH(bounds.left, bounds.top + 48, bounds.width, 36),
    );
    expect(
      tester.getSemantics(find.text('搜索')),
      isSemantics(label: '搜索', isTextField: true, isHeader: false),
    );
  });

  testWidgets('顶栏只响应本栏主列表，跨过顶部才更新底边且不改变布局', (tester) async {
    final main = _controller();
    final inner = _controller();
    final horizontal = _controller();
    final other = _controller();
    const bar = FluxAppBar(title: Text('详情'), dividerOnScroll: true);
    await tester.pumpWidget(
      _pane(
        bar,
        Column(
          children: [
            SizedBox(
              height: 60,
              child: ScrollNotificationObserver(
                child: ListView(
                  controller: other,
                  children: const [SizedBox(height: 400)],
                ),
              ),
            ),
            SizedBox(
              height: 40,
              child: ListView(
                controller: horizontal,
                scrollDirection: Axis.horizontal,
                children: const [SizedBox(width: 800)],
              ),
            ),
            Expanded(
              child: ListView(
                controller: main,
                children: [
                  SizedBox(
                    height: 100,
                    child: ListView(
                      controller: inner,
                      children: const [SizedBox(height: 400)],
                    ),
                  ),
                  const SizedBox(height: 1200),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    final bounds = tester.getRect(find.byWidget(bar));
    expect(_line(tester), isNull);
    horizontal.jumpTo(20);
    inner.jumpTo(30);
    other.jumpTo(35);
    await tester.pump();
    expect(_line(tester), isNull);
    main.jumpTo(24);
    await tester.pump();
    expect(
      _line(tester),
      FluxDivider.regionSideOf(tester.element(find.byWidget(bar))),
    );
    expect(tester.getRect(find.byWidget(bar)), bounds);
    final previous = _divider(tester);
    main.jumpTo(40);
    horizontal.jumpTo(0);
    inner.jumpTo(0);
    await tester.pump();
    expect(_divider(tester), same(previous));
    main.jumpTo(0);
    await tester.pump();
    expect(_line(tester), isNull);
  });

  testWidgets('反向列表按可视顶部判断，关闭分隔线保留搜索区', (tester) async {
    final controller = _controller();
    const search = Text('搜索');
    Widget pane(bool enabled) => _pane(
      FluxScrollDivider(enabled: enabled, child: search),
      ListView(
        reverse: true,
        controller: controller,
        children: const [SizedBox(height: 1200)],
      ),
    );
    await tester.pumpWidget(pane(true));
    final original = tester.element(find.byWidget(search));
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pump();
    expect(_line(tester), isNull);
    controller.jumpTo(0);
    await tester.pump();
    expect(_line(tester), isNotNull);
    await tester.pumpWidget(pane(false));
    expect(_line(tester), isNull);
    expect(tester.element(find.byWidget(search)), same(original));
  });
}
