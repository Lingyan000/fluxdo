import 'package:common_ui/common_ui.dart';
import 'package:extended_nested_scroll_view/extended_nested_scroll_view.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/utils/app_scroll_behavior.dart';

import '../../support/scroll_drag_config.dart';

const _frame = Duration(microseconds: 8333);

Widget _app(Widget child, {ScrollBehavior behavior = appScrollBehavior}) {
  return AppWindow(
    scrollBehavior: behavior,
    home: FluxScaffold(
      body: Builder(
        builder: (context) => ScrollConfiguration(
          // 首页和个人主页都会局部覆盖配置，拖动工厂仍应保留。
          behavior: ScrollConfiguration.of(context).copyWith(
            scrollbars: false,
            overscroll: false,
            physics: const ClampingScrollPhysics(),
          ),
          child: child,
        ),
      ),
    ),
  );
}

Widget _list({
  ScrollController? controller,
  ScrollPhysics? physics,
  bool reverse = false,
}) => ListView.builder(
  controller: controller,
  physics: physics,
  reverse: reverse,
  itemCount: 300,
  itemExtent: 64,
  itemBuilder: (_, _) => const SizedBox.expand(),
);

// 先越过手势门槛，再发同一绘制周期内的两次移动。比较帧前和帧后，
// 能发现未接入、重复接入、只改了控制器类型等问题。
Future<TestGesture> _start(WidgetTester tester) async {
  final gesture = await tester.startGesture(const Offset(300, 360));
  await gesture.moveBy(const Offset(0, -44), timeStamp: _frame);
  await tester.pump(_frame);
  return gesture;
}

Future<void> _checkDrag(
  WidgetTester tester,
  ScrollPosition position, {
  bool paced = expectAndroidDragPacing,
}) async {
  final gesture = await _start(tester);
  final sign = position.axisDirection == AxisDirection.up ? -1 : 1;
  final before = position.pixels;
  await gesture.moveBy(const Offset(0, -2), timeStamp: _frame * 2);
  await gesture.moveBy(const Offset(0, -2), timeStamp: _frame * 3);
  expect(position.pixels, before + (paced ? 0 : 4 * sign));
  await tester.pump(_frame);
  expect(position.pixels, before + 4 * sign);
  await gesture.moveBy(const Offset(0, -2), timeStamp: _frame * 4);
  // 已经赢得手势的识别器在指针取消时也会估算速度。在惯性开始前检查位移。
  await gesture.cancel(timeStamp: _frame * 5);
  expect(position.pixels, before + 6 * sign);
  position.jumpTo(position.pixels);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('折叠列表拉到边界只拉伸当前列表，仍向外传递滚动通知', (tester) async {
    var overscrolls = 0;
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      AppWindow(
        scrollBehavior: appScrollBehavior,
        home: FluxScaffold(
          body: NotificationListener<OverscrollNotification>(
            onNotification: (event) {
              overscrolls++;
              return false;
            },
            child: ListView(
              shrinkWrap: true,
              children: [
                FluxExpansionRow(
                  title: const Text('详情'),
                  children: [
                    SizedBox(
                      height: 160,
                      child: ScrollConfiguration(
                        behavior: appScrollBehavior.copyWith(scrollbars: false),
                        child: _list(controller: controller),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 800),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('详情'));
    await tester.pumpAndSettle();
    final effects = find.byType(StretchEffect);
    double strength(Finder finder) =>
        tester.widget<StretchEffect>(finder).stretchStrength.abs();

    Future<TestGesture> pull(Offset from) async {
      final gesture = await tester.startGesture(from);
      for (var i = 0; i < 8; i++) {
        await gesture.moveBy(const Offset(0, 16));
        await tester.pump(const Duration(milliseconds: 20));
      }
      return gesture;
    }

    final inner = await pull(tester.getCenter(find.byType(ListView).last));
    expect(overscrolls, greaterThan(0));
    expect(strength(effects.last), greaterThan(0));
    expect(strength(effects.first), 0);
    await inner.up();
    await tester.pumpAndSettle();

    final outer = await pull(const Offset(300, 300));
    expect(strength(effects.first), greaterThan(0));
    expect(strength(effects.last), 0);
    await outer.up();
    await tester.pumpAndSettle();
  });

  testWidgets('默认、显式和反向列表以及网格、单列内容都使用公共拖动配置', (tester) async {
    final controller = ScrollController(initialScrollOffset: 600);
    addTearDown(controller.dispose);
    for (final view in [
      _list(),
      _list(controller: controller),
      _list(reverse: true),
      const CustomScrollView(
        slivers: [SliverToBoxAdapter(child: SizedBox(height: 3000))],
      ),
      GridView.count(
        crossAxisCount: 2,
        children: List.filled(16, const SizedBox.expand()),
      ),
      const SingleChildScrollView(child: SizedBox(width: 800, height: 3000)),
    ]) {
      await tester.pumpWidget(_app(view));
      await tester.pumpAndSettle();
      final position = tester
          .state<ScrollableState>(find.byType(Scrollable))
          .position;
      if (controller.hasClients) {
        expect(controller.position, same(position));
        expect(controller.offset, 600);
      }
      position.jumpTo(500);
      await tester.pump(_frame);
      await _checkDrag(tester, position);
      await tester.pumpWidget(const SizedBox());
    }
  });

  testWidgets('拖动中替换滚动物理时保留已收位移，新位置不沿用旧的绘制记录', (tester) async {
    final controller = ScrollController(initialScrollOffset: 500);
    addTearDown(controller.dispose);
    await tester.pumpWidget(_app(_list(controller: controller)));
    await tester.pumpAndSettle();
    final gesture = await _start(tester);
    final old = controller.position;
    final before = old.pixels;
    await gesture.moveBy(const Offset(0, -2), timeStamp: _frame * 2);
    await gesture.moveBy(const Offset(0, -2), timeStamp: _frame * 3);
    await tester.pumpWidget(
      _app(
        _list(
          controller: controller,
          physics: const AlwaysScrollableScrollPhysics(),
        ),
      ),
      duration: _frame,
    );
    expect(controller.position, isNot(same(old)));
    expect(controller.offset, before + 4);
    await gesture.moveBy(const Offset(0, -2), timeStamp: _frame * 4);
    expect(controller.offset, before + 6);
    await gesture.cancel();
    controller.jumpTo(500);
    await tester.pumpAndSettle();
    await _checkDrag(tester, controller.position);
    await tester.pumpWidget(const SizedBox());
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('跳转或销毁时未交付的位移不会写进下一张列表', (tester) async {
    final controller = ScrollController(initialScrollOffset: 500);
    addTearDown(controller.dispose);
    await tester.pumpWidget(_app(_list(controller: controller)));
    await tester.pumpAndSettle();
    final gesture = await _start(tester);
    await gesture.moveBy(const Offset(0, -2), timeStamp: _frame * 2);
    controller.jumpTo(120);
    await tester.pump(_frame);
    expect(controller.offset, 120);
    await gesture.up();
    await tester.pumpAndSettle();
    final next = await _start(tester);
    await next.moveBy(const Offset(0, -3), timeStamp: _frame * 2);
    await tester.pumpWidget(const SizedBox(), duration: _frame);
    await next.cancel();
    expect(controller.hasClients, isFalse);
    await tester.pumpWidget(_app(_list(controller: controller)));
    await tester.pumpAndSettle();
    expect(controller.offset, 500);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('个人主页的嵌套滚动保留头部联动，内层接入平滑和快甩衔接', (tester) async {
    final key = GlobalKey<ExtendedNestedScrollViewState>();
    await tester.pumpWidget(
      _app(
        ExtendedNestedScrollView(
          key: key,
          onlyOneScrollInBody: true,
          headerSliverBuilder: (_, _) => const [
            SliverToBoxAdapter(child: SizedBox(height: 160)),
          ],
          body: _list(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final outer = key.currentState!.outerController;
    final inner = key.currentState!.innerController;
    final drag = await _start(tester);
    await drag.moveBy(const Offset(0, -240), timeStamp: _frame * 2);
    await tester.pump(_frame);
    expect(outer.offset, 160);
    expect(inner.offset, 80);
    await drag.cancel(timeStamp: _frame * 3);
    inner.jumpTo(inner.offset);
    await tester.pumpAndSettle();
    await _checkDrag(tester, inner.position);
    final fling = await _start(tester);
    for (var i = 2; i <= 7; i++) {
      await fling.moveBy(const Offset(0, -32), timeStamp: _frame * i);
      await tester.pump(_frame);
    }
    final before = inner.offset;
    await fling.up(timeStamp: _frame * 8);
    await tester.pump(_frame);
    expect(inner.offset, greaterThan(before));
    expect(outer.offset, 160);
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('可拖拽弹层保留自己的拖动位置和即时位移', (tester) async {
    late ScrollController controller;
    await tester.pumpWidget(
      _app(
        DraggableScrollableSheet(
          initialChildSize: 1,
          builder: (context, scroll) {
            controller = scroll;
            return _list(controller: scroll);
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    controller.jumpTo(500);
    await tester.pump(_frame);
    await _checkDrag(tester, controller.position, paced: false);
  });

  testWidgets('嵌套快甩只判定一次松手，内外层仍使用各自的时钟', (tester) async {
    final velocities = <double>[];
    final sources = <TickerProvider>{};
    final behavior = DesktopScrollInteractionBehavior(
      scrollViewDragFactory: (position, details, onCanceled) {
        final drag = position.drag(details, onCanceled) as ScrollDragController;
        drag.onBallisticStart = (velocity) {
          velocities.add(velocity);
          return (source) {
            sources.add(source);
            return source;
          };
        };
        return drag;
      },
    );
    await tester.pumpWidget(
      _app(
        NestedScrollView(
          headerSliverBuilder: (_, _) => const [
            SliverToBoxAdapter(child: SizedBox(height: 260)),
          ],
          body: _list(),
        ),
        behavior: behavior,
      ),
    );
    await tester.pumpAndSettle();
    final gesture = await _start(tester);
    for (var i = 2; i <= 7; i++) {
      await gesture.moveBy(const Offset(0, -32), timeStamp: _frame * i);
      await tester.pump(_frame);
    }
    expect(velocities, isEmpty);
    await gesture.up(timeStamp: _frame * 8);
    expect(velocities.single, greaterThan(0));
    expect(sources, hasLength(2));
    await tester.pumpAndSettle();
    expect(velocities, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('编辑器、纵向分页和滚轮不调用列表拖动工厂', (tester) async {
    var starts = 0;
    final behavior = DesktopScrollInteractionBehavior(
      scrollViewDragFactory: (position, details, onCanceled) {
        starts++;
        return position.drag(details, onCanceled);
      },
    );
    final editing = TextEditingController(text: '内容\n' * 120);
    addTearDown(editing.dispose);
    for (final child in [
      FluxTextField(controller: editing, expands: true, maxLines: null),
      PageView(
        scrollDirection: Axis.vertical,
        children: const [SizedBox(), SizedBox()],
      ),
      ListWheelScrollView(
        itemExtent: 60,
        children: List.filled(40, const SizedBox.expand()),
      ),
      _list(),
    ]) {
      await tester.pumpWidget(_app(child, behavior: behavior));
      await tester.pumpAndSettle();
      final gesture = await _start(tester);
      await gesture.moveBy(const Offset(0, -40), timeStamp: _frame * 2);
      await tester.pump(_frame);
      expect(starts, child is ListView ? 1 : 0);
      await gesture.cancel();
      await tester.pumpWidget(const SizedBox());
    }
  });
}
