import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart' show RenderViewport, ScrollCacheExtent;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/widgets/common/positioned_stream_list.dart';
import 'package:positioned_sliver_list/positioned_sliver_list.dart';

void main() {
  testWidgets('折叠标题等短项挤在缓存区时，也能预热紧接着的表格', (tester) async {
    final scroll = ScrollController();
    final list = ListController();
    addTearDown(scroll.dispose);
    addTearDown(list.dispose);
    list.itemPositions.addListener(() {});
    final built = <int>{};
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: SizedBox(
            height: 400,
            child: PositionedStreamList(
              scrollController: scroll,
              listController: list,
              itemKeys: List.generate(40, (i) => 'chunk-$i'),
              initialIndex: 0,
              positionKey: 1,
              cacheExtent: 300,
              warmItem: (i) => i >= 7 && i <= 10,
              itemBuilder: (_, i) {
                built.add(i);
                final height = i == 0 ? 400.0 : (i < 7 ? 54.0 : 180.0);
                return SizedBox(height: height);
              },
            ),
          ),
        ),
      ),
    );
    expect(list.itemPositions.value.last.index, lessThan(4));
    expect(built, contains(6));
    expect(built, isNot(contains(7)));
    for (int i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(built, contains(9));
    expect(built, isNot(contains(10)));
    expect(scroll.offset, 0);
    final before = built.toSet();
    final gesture = await tester.startGesture(const Offset(150, 340));
    await gesture.moveBy(const Offset(0, -40));
    await gesture.moveBy(const Offset(0, -300));
    await tester.pump();
    expect(scroll.offset, greaterThanOrEqualTo(300));
    expect(built, before);
    await gesture.cancel();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('空闲逐帧预挂载，移动消耗额外窗口，内存压力清理且不改变锚点', (tester) async {
    final scroll = ScrollController();
    final list = ListController();
    addTearDown(scroll.dispose);
    addTearDown(list.dispose);
    list.itemPositions.addListener(() {});
    final built = <int>{};
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: SizedBox(
            height: 400,
            child: PositionedStreamList(
              scrollController: scroll,
              listController: list,
              itemKeys: List.generate(50, (i) => 'row-$i'),
              initialIndex: 0,
              positionKey: 1,
              cacheExtent: 100,
              warmItem: (i) => i < 15,
              itemBuilder: (_, i) {
                built.add(i);
                return const SizedBox(height: 100);
              },
            ),
          ),
        ),
      ),
    );
    final viewport = tester.renderObject<RenderViewport>(find.byType(Viewport));
    final initial = built.length;
    for (int i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(built.length, greaterThan(initial));
    expect(viewport.scrollCacheExtent, const ScrollCacheExtent.pixels(500));
    expect(scroll.offset, 0);
    scroll.jumpTo(100);
    await tester.pump();
    expect(viewport.scrollCacheExtent, const ScrollCacheExtent.pixels(400));
    expect(scroll.offset, 100);
    tester.binding.handleMemoryPressure();
    await tester.pump();
    expect(viewport.scrollCacheExtent, const ScrollCacheExtent.pixels(100));
    expect(scroll.offset, 100);
    scroll.jumpTo(3000);
    for (int i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(viewport.scrollCacheExtent, const ScrollCacheExtent.pixels(100));
    await tester.pumpWidget(const SizedBox());
  });
}
