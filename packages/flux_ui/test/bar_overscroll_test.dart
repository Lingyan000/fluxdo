import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

Widget _host(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(size: Size(800, 600)),
    child: FluxTheme(
      data: testTheme,
      child: ScrollConfiguration(
        behavior: const FluxScrollBehavior(),
        child: child,
      ),
    ),
  ),
);

void main() {
  test('顶栏从实际起点计算可滚距离，越界不超过正文总行程', () {
    double extent(double offset, AxisDirection direction) => FixedScrollMetrics(
      minScrollExtent: -30,
      maxScrollExtent: 10,
      pixels: offset,
      viewportDimension: 400,
      axisDirection: direction,
      devicePixelRatio: 1,
    ).extentAboveViewport;

    for (final (offset, normal, reverse) in [
      (-90.0, 0, 40),
      (-30.0, 0, 40),
      (0.0, 30, 10),
      (10.0, 40, 0),
      (80.0, 40, 0),
    ]) {
      expect(extent(offset, AxisDirection.down), normal);
      expect(extent(offset, AxisDirection.up), reverse);
    }
  });

  for (final reverse in [false, true]) {
    testWidgets('短列表越界期间不触发顶栏遮挡，反向排列 $reverse', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      final states = <bool>[];
      await tester.pumpWidget(
        _host(
          ScrollNotificationObserver(
            child: Column(
              children: [
                FluxScrollDivider(
                  builder: (context, scrolled, child) {
                    states.add(scrolled);
                    return child;
                  },
                  child: const SizedBox(height: 48),
                ),
                Expanded(
                  child: ListView(
                    controller: controller,
                    reverse: reverse,
                    physics: const BouncingScrollPhysics(
                      parent: AlwaysScrollableScrollPhysics(),
                    ),
                    children: const [SizedBox(height: 80)],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      expect(controller.position.maxScrollExtent, 0);
      final drag = await tester.startGesture(const Offset(320, 400));
      await drag.moveBy(const Offset(0, -48));
      await drag.moveBy(const Offset(0, -120));
      await tester.pump();
      expect(controller.position.outOfRange, isTrue);
      await drag.up();
      await tester.pumpAndSettle();
      expect(states, everyElement(isFalse));
    });
  }
}
