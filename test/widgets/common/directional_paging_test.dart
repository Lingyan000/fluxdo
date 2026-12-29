import 'dart:async';
import 'dart:ui' show GestureSettings;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding
    with DesktopScrollInteractionBinding {}

void main() {
  _Binding();

  final platforms = TargetPlatformVariant({
    TargetPlatform.android,
    TargetPlatform.iOS,
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  });

  Future<(ScrollController, PageController)> mount(
    WidgetTester tester, {
    bool tabs = false,
    bool blank = false,
    bool reverse = false,
    ScrollPhysics? physics,
    Widget? header,
  }) async {
    final list = ScrollController(initialScrollOffset: blank ? 0 : 100);
    final pages = PageController(initialPage: 1);
    addTearDown(list.dispose);
    addTearDown(pages.dispose);
    final children = [
      const SizedBox.expand(),
      blank
          ? const SizedBox.expand()
          : ListView(
              controller: list,
              children: [
                ?header,
                for (var i = 0; i < 50; i++)
                  SizedBox(height: 80, child: Text('row $i')),
              ],
            ),
      const SizedBox.expand(),
    ];
    await tester.pumpWidget(
      AppWindow(
        scrollBehavior: const DesktopScrollInteractionBehavior(),
        home: FluxScaffold(
          body: tabs
              ? FluxDefaultTabController(
                  length: 3,
                  initialIndex: 1,
                  child: DirectionalTabBarView(
                    physics: physics,
                    children: children,
                  ),
                )
              : DirectionalPageView(
                  controller: pages,
                  reverse: reverse,
                  physics: physics,
                  children: children,
                ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    // 在控制器销毁前卸载，覆盖拖拽／hold 的组件清理路径。
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
    return (list, pages);
  }

  double page(WidgetTester tester) {
    final scrollable = tester.state<ScrollableState>(
      find
          .descendant(
            of: find.byType(PageView),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Scrollable && widget.axis == Axis.horizontal,
            ),
          )
          .first,
    );
    return (scrollable.position as PageMetrics).page!;
  }

  for (final tabs in [false, true]) {
    testWidgets('空白分页只挂载原生滚动的手势探测器 tabs=$tabs', (tester) async {
      await mount(tester, tabs: tabs, blank: true);
      final detectors = find.descendant(
        of: find.byType(PageView),
        matching: find.byType(RawGestureDetector),
      );
      expect(detectors, findsOneWidget);
      final state = tester.state<ScrollableState>(find.byType(Scrollable));
      expect(state.notificationContext, tester.element(detectors));
      expect(
        tester
            .widget<RawGestureDetector>(detectors)
            .semanticsHorizontalDragType,
        DirectionalHorizontalDragGestureRecognizer,
      );
    });

    for (final dx in [-24.0, 24.0]) {
      testWidgets('${tabs ? '首页分页' : 'AI 分页'}：横向先过阈值但未超过纵向 2.5 倍，继续竖滑不翻页 dx=$dx', (
        tester,
      ) async {
        final (list, _) = await mount(tester, tabs: tabs);
        final before = list.offset;
        final gesture = await tester.startGesture(const Offset(400, 300));
        await gesture.moveBy(Offset(dx, -12));
        await tester.pump();
        await gesture.moveBy(Offset(dx, -35));
        await gesture.moveBy(const Offset(0, -100));
        await tester.pump();
        expect(page(tester), closeTo(1, 0.001));
        expect(list.offset, greaterThan(before + 60));
        await gesture.cancel();
        await tester.pumpAndSettle();
      }, variant: platforms);
    }

    testWidgets('${tabs ? '首页分页' : 'AI 分页'}：轻微起手偏移后明确横滑可翻页', (tester) async {
      final (list, _) = await mount(tester, tabs: tabs);
      final before = list.offset;
      final gesture = await tester.startGesture(const Offset(600, 300));
      await gesture.moveBy(const Offset(-3, -4));
      await gesture.moveBy(const Offset(-30, -6));
      await gesture.moveBy(const Offset(-450, -30));
      await tester.pump();
      expect(page(tester), greaterThan(1.5));
      expect(list.offset, before);
      await gesture.up();
      await tester.pumpAndSettle();
      expect(page(tester), closeTo(2, 0.001));
    }, variant: platforms);
  }

  testWidgets('空白页也要满足方向条件，竖滑判定后本轮不再变为横滑', (tester) async {
    await mount(tester, blank: true);
    final gesture = await tester.startGesture(const Offset(400, 300));
    await gesture.moveBy(const Offset(-24, -12));
    await gesture.moveBy(const Offset(0, -30));
    await gesture.moveBy(const Offset(-250, 0));
    await tester.pump();
    expect(page(tester), 1);
    await gesture.up();
    await tester.pumpAndSettle();
    await tester.dragFrom(
      const Offset(600, 300),
      const Offset(-500, 0),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(page(tester), 2);
  });

  testWidgets('横滑已成立后保持方向，允许反向拖回', (tester) async {
    await mount(tester);
    final gesture = await tester.startGesture(const Offset(400, 300));
    await gesture.moveBy(const Offset(-30, -5));
    await gesture.moveBy(const Offset(-150, -10));
    await tester.pump();
    expect(page(tester), greaterThan(1.1));
    await gesture.moveBy(const Offset(150, -200));
    await tester.pump();
    expect(page(tester), closeTo(1, 0.001));
    await gesture.cancel();
    await tester.pumpAndSettle();
  });

  testWidgets('禁止分页拖动时列表仍能滚动，程序化翻页继续生效', (tester) async {
    final (list, pages) = await mount(
      tester,
      physics: const NeverScrollableScrollPhysics(),
    );
    await tester.dragFrom(const Offset(400, 300), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(pages.page, 1);
    final before = list.offset;
    await tester.dragFrom(const Offset(400, 300), const Offset(0, -150));
    await tester.pumpAndSettle();
    expect(list.offset, greaterThan(before));
    unawaited(
      pages.animateToPage(
        2,
        duration: const Duration(milliseconds: 200),
        curve: Curves.linear,
      ),
    );
    await tester.pumpAndSettle();
    expect(pages.page, 2);
  });

  testWidgets('分页吸附期间再次斜向竖滑可立即接管列表', (tester) async {
    final (list, pages) = await mount(tester);
    unawaited(
      pages.animateToPage(
        2,
        duration: const Duration(seconds: 1),
        curve: Curves.linear,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final before = list.offset;
    final gesture = await tester.startGesture(const Offset(300, 300));
    await gesture.moveBy(const Offset(-24, -12));
    await gesture.moveBy(const Offset(-10, -40));
    await gesture.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(list.offset, greaterThan(before + 60));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(pages.page, 1);
  });

  for (final tabs in [false, true]) {
    testWidgets('分页内部的横向内容保持独立拖拽 tabs=$tabs', (tester) async {
      final inner = ScrollController();
      addTearDown(inner.dispose);
      await mount(
        tester,
        tabs: tabs,
        header: SizedBox(
          height: 400,
          child: SingleChildScrollView(
            controller: inner,
            scrollDirection: Axis.horizontal,
            child: const SizedBox(width: 1800, height: 400),
          ),
        ),
      );
      final gesture = await tester.startGesture(const Offset(400, 180));
      await gesture.moveBy(const Offset(-24, -12));
      await gesture.moveBy(const Offset(-120, 0));
      await tester.pump();
      expect(inner.offset, greaterThan(100));
      expect(page(tester), 1);
      await gesture.cancel();
      await tester.pumpAndSettle();
    });
  }

  testWidgets('反向分页沿用 ScrollPosition 的方向换算', (tester) async {
    final (_, pages) = await mount(tester, reverse: true);
    await tester.dragFrom(
      const Offset(200, 300),
      const Offset(500, 0),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(pages.page, 2);
  });

  testWidgets('触控板 panZoom 同样进行方向判断', (tester) async {
    final (list, pages) = await mount(tester);
    final before = list.offset;
    final gesture = await tester.startGesture(
      const Offset(400, 300),
      kind: PointerDeviceKind.trackpad,
    );
    await gesture.panZoomUpdate(
      const Offset(400, 300),
      pan: const Offset(-24, -12),
    );
    await gesture.panZoomUpdate(
      const Offset(400, 300),
      pan: const Offset(-30, -60),
    );
    await gesture.panZoomUpdate(
      const Offset(400, 300),
      pan: const Offset(-30, -160),
    );
    await tester.pump();
    expect(pages.page, 1);
    expect(list.offset, greaterThan(before + 60));
    await gesture.panZoomEnd();
    await tester.pumpAndSettle();
  });

  testWidgets('保留无障碍翻页语义，语义滚动不会受手指方向阈值限制', (tester) async {
    final semantics = tester.ensureSemantics();
    try {
      final (_, pages) = await mount(tester);
      final nodes = <SemanticsNode>[];
      void visit(SemanticsNode node) {
        if (node.getSemanticsData().hasAction(SemanticsAction.scrollLeft)) {
          nodes.add(node);
        }
        node.visitChildren((child) {
          visit(child);
          return true;
        });
      }

      final owner = tester
          .renderObject(find.byType(PageView))
          .owner!
          .semanticsOwner!;
      visit(owner.rootSemanticsNode!);
      expect(nodes, hasLength(1));
      owner.performAction(nodes.single.id, SemanticsAction.scrollLeft);
      await tester.pumpAndSettle();
      expect(pages.page, 2);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('第二根手指不会中断横滑，抬起后原手指可以继续拖动', (tester) async {
    final (_, pages) = await mount(tester);
    final first = await tester.startGesture(const Offset(500, 300), pointer: 1);
    await first.moveBy(const Offset(-30, -5));
    await first.moveBy(const Offset(-80, 0));
    await tester.pump();
    final before = pages.page!;
    final second = await tester.startGesture(
      const Offset(550, 300),
      pointer: 2,
    );
    await second.up();
    await first.moveBy(const Offset(-80, 0));
    await tester.pump();
    expect(pages.page!, greaterThan(before));
    await first.cancel();
    await tester.pumpAndSettle();
  });

  testWidgets('拖动中禁用分页会结束本次拖拽，重新启用后可以继续翻页', (tester) async {
    final enabled = ValueNotifier(true);
    final pages = PageController();
    addTearDown(enabled.dispose);
    addTearDown(pages.dispose);
    await tester.pumpWidget(
      AppWindow(
        home: ValueListenableBuilder<bool>(
          valueListenable: enabled,
          builder: (context, value, _) => DirectionalPageView(
            controller: pages,
            physics: value
                ? const ClampingScrollPhysics()
                : const NeverScrollableScrollPhysics(),
            children: const [SizedBox.expand(), SizedBox.expand()],
          ),
        ),
      ),
    );
    final gesture = await tester.startGesture(const Offset(500, 300));
    await gesture.moveBy(const Offset(-30, -5));
    await gesture.moveBy(const Offset(-80, 0));
    await tester.pump();
    expect(pages.page, greaterThan(0));
    enabled.value = false;
    await tester.pumpAndSettle();
    final stoppedAt = pages.page;
    await gesture.moveBy(const Offset(-300, 0));
    await tester.pump();
    expect(pages.page, stoppedAt);
    await gesture.up();
    enabled.value = true;
    await tester.pumpAndSettle();
    await tester.dragFrom(
      const Offset(600, 300),
      const Offset(-500, 0),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(pages.page, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('拖动中切换原生识别器会结束旧拖动，下次落指采用新规则', (tester) async {
    final directional = ValueNotifier(false);
    final pages = PageController();
    addTearDown(directional.dispose);
    addTearDown(pages.dispose);
    await tester.pumpWidget(
      AppWindow(
        home: ValueListenableBuilder<bool>(
          valueListenable: directional,
          builder: (_, value, _) => PageView(
            controller: pages,
            physics: value
                ? const HorizontalDragScrollPhysics<
                    DirectionalHorizontalDragGestureRecognizer
                  >(DirectionalHorizontalDragGestureRecognizer.new)
                : null,
            children: const [SizedBox.expand(), SizedBox.expand()],
          ),
        ),
      ),
    );
    final first = await tester.startGesture(const Offset(500, 300));
    await first.moveBy(const Offset(-24, -12));
    await first.moveBy(const Offset(-120, -60));
    expect(pages.page, greaterThan(0.1));
    directional.value = true;
    await tester.pumpAndSettle();
    final stoppedAt = pages.page;
    await first.moveBy(const Offset(-200, 0));
    expect(pages.page, stoppedAt);
    await first.up();

    pages.jumpToPage(0);
    await tester.pumpAndSettle();
    final second = await tester.startGesture(const Offset(500, 300));
    await second.moveBy(const Offset(-24, -12));
    await second.moveBy(const Offset(-120, -60));
    await second.moveBy(const Offset(-200, 0));
    expect(pages.page, 0);
    await second.up();
    await tester.dragFrom(
      const Offset(600, 300),
      const Offset(-500, 0),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(pages.page, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Android 小触摸阈值下，短距离抖动与 2~2.5 倍斜滑不翻页，明确横滑可翻页', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
    addTearDown(tester.view.reset);

    final (list, _) = await mount(tester, tabs: true);
    final before = list.offset;

    // 1. 纯横移 18dp（远超 Android 8dp slop，但低于 20dp 水平门槛）：不启动分页。
    final jitter = await tester.startGesture(const Offset(300, 400));
    await jitter.moveBy(const Offset(-18, 0));
    await tester.pump();
    expect(page(tester), closeTo(1, 0.001));
    await jitter.up();
    await tester.pumpAndSettle();
    expect(page(tester), closeTo(1, 0.001));

    // 2. 2.4:1 斜滑（过去 2:1 会误触）：纵向先过 8dp，由列表接管。
    final diagonal = await tester.startGesture(const Offset(300, 400));
    await diagonal.moveBy(const Offset(-12, -5));
    await diagonal.moveBy(const Offset(-12, -5));
    await diagonal.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(page(tester), closeTo(1, 0.001));
    expect(list.offset, greaterThan(before + 60));
    await diagonal.cancel();
    await tester.pumpAndSettle();

    // 3. 明确水平滑动（超 20dp 且 > 2.5:1）：正常跟手翻页。
    final horizontal = await tester.startGesture(const Offset(320, 400));
    await horizontal.moveBy(const Offset(-22, -4));
    await horizontal.moveBy(const Offset(-240, -10));
    await tester.pump();
    expect(page(tester), greaterThan(1.5));
    await horizontal.up();
    await tester.pumpAndSettle();
    expect(page(tester), closeTo(2, 0.001));
  });

  testWidgets('分页低速误拖松手回弹，快速轻甩正常翻页', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
    addTearDown(tester.view.reset);

    await mount(tester, tabs: true);

    // 缓慢拖出 70dp（~140px/s < 365px/s，未过半屏）：松手回弹，不翻页。
    await tester.timedDragFrom(
      const Offset(320, 400),
      const Offset(-70, 0),
      const Duration(milliseconds: 500),
    );
    await tester.pumpAndSettle();
    expect(page(tester), closeTo(1, 0.001));

    // 快速轻甩 120dp（~1200px/s > 365px/s）：顺利翻到下一页。
    await tester.timedDragFrom(
      const Offset(320, 400),
      const Offset(-120, 0),
      const Duration(milliseconds: 100),
    );
    await tester.pumpAndSettle();
    expect(page(tester), closeTo(2, 0.001));
  });

  testWidgets('DirectionalPageView.builder 同样应用方向判定与防误触', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 812);
    tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
    addTearDown(tester.view.reset);

    final pages = PageController();
    final list = ScrollController(initialScrollOffset: 100);
    addTearDown(pages.dispose);
    addTearDown(list.dispose);

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: DirectionalPageView.builder(
            controller: pages,
            itemCount: 3,
            itemBuilder: (context, index) => index == 0
                ? ListView(
                    controller: list,
                    children: [
                      for (var i = 0; i < 40; i++)
                        SizedBox(height: 60, child: Text('item $i')),
                    ],
                  )
                : Center(child: Text('page $index')),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final before = list.offset;
    final diagonal = await tester.startGesture(const Offset(300, 400));
    await diagonal.moveBy(const Offset(-20, -10));
    await diagonal.moveBy(const Offset(-10, -80));
    await tester.pump();
    expect(pages.page, closeTo(0, 0.001));
    expect(list.offset, greaterThan(before + 40));
    await diagonal.cancel();
    await tester.pumpAndSettle();

    await tester.dragFrom(
      const Offset(320, 400),
      const Offset(-280, 0),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(pages.page, closeTo(1, 0.001));
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
