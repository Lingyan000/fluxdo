import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

Widget _host(Widget child, {bool overscroll = true}) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(size: Size(800, 600)),
    child: FluxTheme(
      data: testTheme.copyWith(platform: TargetPlatform.android),
      child: ScrollConfiguration(
        behavior: const FluxScrollBehavior().copyWith(overscroll: overscroll),
        child: Center(
          child: RepaintBoundary(key: const ValueKey('view'), child: child),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('非首项吸顶前跟随内容，触底只拉伸正文，吸顶后仍可点击和变高', (tester) async {
    final controller = ScrollController();
    final height = ValueNotifier(48.0);
    final intro = ValueNotifier(120.0);
    addTearDown(controller.dispose);
    addTearDown(height.dispose);
    addTearDown(intro.dispose);
    const header = ValueKey('header');
    const tail = ValueKey('tail');
    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 360,
          height: 420,
          child: CustomScrollView(
            controller: controller,
            slivers: [
              SliverToBoxAdapter(
                child: ValueListenableBuilder(
                  valueListenable: intro,
                  builder: (_, value, _) => SizedBox(height: value),
                ),
              ),
              FluxPinnedHeader(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => height.value = 80,
                  child: ValueListenableBuilder(
                    valueListenable: height,
                    builder: (_, value, _) => SizedBox(
                      key: header,
                      height: value,
                      child: ColoredBox(color: testTheme.colors.panel),
                    ),
                  ),
                ),
              ),
              const SliverToBoxAdapter(child: SizedBox(height: 900)),
              const SliverToBoxAdapter(child: SizedBox(key: tail, height: 60)),
            ],
          ),
        ),
      ),
    );
    final top = tester.getTopLeft(find.byType(CustomScrollView));
    Rect row() => tester.getRect(find.byKey(header));
    Rect end() => tester.getRect(find.byKey(tail));
    // 栏面由单独的图层绘制，同时核实实际像素与命中区域的下沿。
    Future<void> checkPaint() async {
      final view = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const ValueKey('view')),
      );
      final edge = (row().bottom - top.dy).round();
      await tester.runAsync(() async {
        final image = await view.toImage();
        try {
          final pixels = (await image.toByteData())!;
          int alpha(int y) =>
              pixels.getUint8((y * image.width + image.width ~/ 2) * 4 + 3);
          expect(alpha(edge - 1), 255);
          expect(alpha(edge), 0);
        } finally {
          image.dispose();
        }
      });
    }

    expect(row().topLeft, top + const Offset(0, 120));
    controller.jumpTo(72);
    await tester.pump();
    expect(row().topLeft, top + const Offset(0, 48));
    await checkPaint();
    intro.value = 150;
    await tester.pumpAndSettle();
    expect(row().topLeft, top + const Offset(0, 78));
    await checkPaint();
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final pinned = row();
    final bottom = end();
    expect(pinned, top & const Size(360, 48));
    final drag = await tester.startGesture(bottom.center);
    await drag.moveBy(const Offset(0, -48));
    await drag.moveBy(const Offset(0, -120));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    expect(end().top, lessThan(bottom.top));
    expect(row(), pinned);
    await checkPaint();
    await drag.up();
    await tester.pump(const Duration(milliseconds: 16));
    // 回弹未停时点击栏底，命中区域仍需与屏幕上的栏面重合。
    expect(end().top, lessThan(bottom.top));
    await tester.tapAt(pinned.bottomCenter - const Offset(0, 1));
    await tester.pumpAndSettle();
    expect(end(), bottom.shift(const Offset(0, 32)));
    expect(row(), top & const Size(360, 80));
    expect(controller.position.extentAfter, 32);
    await checkPaint();
  });

  testWidgets('滚动物理切换和动态增删栏面后，仍跟随同一个视口', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    const header = ValueKey('dynamic-header');
    Widget page({bool pinned = true, bool always = false}) => _host(
      CustomScrollView(
        controller: controller,
        physics: always ? const AlwaysScrollableScrollPhysics() : null,
        slivers: [
          const SliverToBoxAdapter(child: SizedBox(height: 120)),
          if (pinned)
            const FluxPinnedHeader(child: SizedBox(key: header, height: 52)),
          const SliverToBoxAdapter(child: SizedBox(height: 1200)),
        ],
      ),
    );
    await tester.pumpWidget(page(pinned: false));
    await tester.pumpWidget(page());
    final previous = controller.position;
    expect(tester.getTopLeft(find.byKey(header)).dy, 120);
    await tester.pumpWidget(page(always: true));
    expect(controller.position, isNot(same(previous)));
    controller.jumpTo(60);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(header)).dy, 60);
    await tester.pumpWidget(page(pinned: false, always: true));
    expect(find.byKey(header), findsNothing);
    controller.jumpTo(240);
    await tester.pumpWidget(page(always: true));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(header)).dy, 0);
  });

  for (final overscroll in [true, false]) {
    testWidgets('收缩视口按实际栏高布局，回弹配置 $overscroll', (tester) async {
      await tester.pumpWidget(
        _host(
          const CustomScrollView(
            shrinkWrap: true,
            slivers: [
              FluxPinnedHeader(child: SizedBox(height: 56)),
              SliverToBoxAdapter(child: SizedBox(height: 80)),
            ],
          ),
          overscroll: overscroll,
        ),
      );
      expect(tester.getSize(find.byType(CustomScrollView)).height, 136);
      expect(
        find.byType(StretchEffect),
        overscroll ? findsOneWidget : findsNothing,
      );
    });
  }
}
