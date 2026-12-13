import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/scroll_busy_signal.dart';

void main() {
  setUp(ScrollBusySignal.reset);
  tearDown(ScrollBusySignal.reset);
  final metrics = FixedScrollMetrics(
    minScrollExtent: 0,
    maxScrollExtent: 5000,
    pixels: 500,
    viewportDimension: 400,
    axisDirection: AxisDirection.down,
    devicePixelRatio: 1,
  );

  testWidgets('列表和应用根节点收到同一次滚动时复用巡检定时器', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final context = tester.element(find.byType(SizedBox));
    void dispatch(ScrollNotification event) {
      ScrollBusySignal.onScrollNotification(event);
      ScrollBusySignal.onScrollNotification(event);
    }

    var timers = 0;
    runZoned(
      () {
        dispatch(ScrollStartNotification(metrics: metrics, context: context));
        for (var i = 0; i < 120; i++) {
          dispatch(
            ScrollUpdateNotification(
              metrics: metrics,
              context: context,
              scrollDelta: 20,
              dragDetails: i < 15
                  ? DragUpdateDetails(globalPosition: Offset.zero)
                  : null,
            ),
          );
        }
      },
      zoneSpecification: ZoneSpecification(
        createTimer: (self, parent, zone, delay, callback) {
          timers++;
          return parent.createTimer(zone, delay, callback);
        },
        createPeriodicTimer: (self, parent, zone, delay, callback) {
          timers++;
          return parent.createPeriodicTimer(zone, delay, callback);
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 850));
    expect(ScrollBusySignal.isAnimationFrozen, isTrue);
    dispatch(ScrollEndNotification(metrics: metrics, context: context));
    await tester.pump(const Duration(milliseconds: 149));
    expect(ScrollBusySignal.isAnimationFrozen, isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(ScrollBusySignal.isAnimationFrozen, isFalse);
    expect(timers, 1);
  });

  testWidgets('内层结束、外层卸载和没有开始通知的滚动都能恢复动画', (tester) async {
    await tester.pumpWidget(const Center(child: SizedBox()));
    final outer = tester.element(find.byType(Center));
    final inner = tester.element(find.byType(SizedBox));
    for (final context in [outer, inner]) {
      ScrollBusySignal.onScrollNotification(
        ScrollStartNotification(metrics: metrics, context: context),
      );
    }
    ScrollBusySignal.onScrollNotification(
      ScrollEndNotification(metrics: metrics, context: inner),
    );
    await tester.pump(const Duration(milliseconds: 450));
    expect(ScrollBusySignal.isAnimationFrozen, isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 400));
    expect(ScrollBusySignal.isAnimationFrozen, isFalse);
    expect(ScrollBusySignal.isScrolling, isFalse);

    ScrollBusySignal.onScrollNotification(
      ScrollUpdateNotification(
        metrics: metrics,
        context: tester.element(find.byType(SizedBox)),
        scrollDelta: 5,
      ),
    );
    await tester.pump(const Duration(milliseconds: 219));
    expect(ScrollBusySignal.isAnimationFrozen, isTrue);
    await tester.pump(const Duration(milliseconds: 1));
    expect(ScrollBusySignal.isAnimationFrozen, isFalse);
  });
}
