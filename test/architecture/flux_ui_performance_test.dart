import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _progress(double? value, {bool active = true}) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(),
    child: TickerMode(
      enabled: active,
      child: Column(
        children: [
          FluxSpinner(progress: value),
          FluxCircularProgress(value: value),
          FluxLinearProgress(value: value),
        ],
      ),
    ),
  ),
);

void main() {
  testWidgets('千行分段列表按需构建，连续按压只刷新目标行，滚动回收后停帧', (tester) async {
    const count = 1000;
    const extent = 60.0;
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final built = <int>[];
    final taps = <int>[];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(),
          child: Center(
            child: SizedBox(
              width: 320,
              height: extent * 6,
              child: ListView.builder(
                controller: scroll,
                itemExtent: extent,
                itemCount: count,
                scrollCacheExtent: const ScrollCacheExtent.pixels(0),
                addRepaintBoundaries: false,
                itemBuilder: (context, index) {
                  built.add(index);
                  return RepaintBoundary(
                    key: ValueKey(index),
                    child: Padding(
                      padding: const EdgeInsets.only(
                        bottom: FluxListGroup.defaultGap,
                      ),
                      child: FluxListItemSurface(
                        shapes: FluxListItemShapes.segmented(
                          FluxTheme.of(context).shapes,
                          index: index,
                          count: count,
                        ),
                        child: FluxListRow(
                          title: Text('$index'),
                          onTap: () => taps.add(index),
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    expect(built.length, lessThanOrEqualTo(7));
    scroll.jumpTo(extent * 500);
    await tester.pumpAndSettle();
    expect(built.length, lessThanOrEqualTo(14));
    final layers = [
      for (final index in [501, 502, 503])
        tester.renderObject<RenderRepaintBoundary>(find.byKey(ValueKey(index))),
    ];
    final before = [
      for (final layer in layers) layer.debugAsymmetricPaintCount,
    ];
    built.clear();
    final target = find.text('502');
    final bounds = tester.getRect(target);
    for (var i = 0; i < 12; i++) {
      final finger = await tester.startGesture(bounds.center);
      await tester.pump(const Duration(milliseconds: 120));
      await tester.pump(const Duration(milliseconds: 24));
      if (i.isEven) {
        await finger.up();
      } else {
        await finger.cancel();
      }
      await tester.pump(const Duration(milliseconds: 8));
    }
    await tester.pumpAndSettle();
    expect(taps, List.filled(6, 502));
    expect(tester.getRect(target), bounds);
    expect(built, isEmpty);
    expect(layers.first.debugAsymmetricPaintCount, before.first);
    expect(layers.last.debugAsymmetricPaintCount, before.last);
    expect(layers[1].debugAsymmetricPaintCount, greaterThan(before[1]));
    final drag = await tester.startGesture(bounds.center);
    await tester.pump(const Duration(milliseconds: 120));
    await drag.moveBy(const Offset(0, -32));
    await drag.moveBy(const Offset(0, -300));
    await drag.up();
    await tester.pumpAndSettle();
    expect(target, findsNothing);
    expect(taps, hasLength(6));
    expect(tester.hasRunningAnimations, isFalse);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('联排按钮取消点按后持续移动不重建或重绘任何一项', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: const MediaQueryData(),
          child: Center(
            child: FluxButtonGroup<int>.connected(
              items: const [
                FluxButtonGroupItem(value: 0, label: Text('最新')),
                FluxButtonGroupItem(value: 1, label: Text('热门')),
                FluxButtonGroupItem(value: 2, label: Text('未读')),
              ],
              selected: 0,
              onSelected: (_) => fail('拖动期间不能提交选择'),
            ),
          ),
        ),
      ),
    );
    final origin = tester.getCenter(find.text('热门'));
    final gesture = await tester.startGesture(origin);
    await gesture.moveBy(const Offset(32, 0));
    await tester.pumpAndSettle();
    final layers = tester
        .renderObjectList<RenderRepaintBoundary>(
          find.descendant(
            of: find.byType(FluxButtonGroup<int>),
            matching: find.byType(RepaintBoundary),
          ),
        )
        .toList();
    expect(layers, hasLength(3));
    final before = [
      for (final layer in layers) layer.debugAsymmetricPaintCount,
    ];
    final rebuilt = <Type>{};
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      rebuilt.add(element.widget.runtimeType);
      previous?.call(element, builtOnce);
    };
    try {
      for (var frame = 0; frame < 12; frame++) {
        for (var move = 0; move < 20; move++) {
          await gesture.moveTo(origin + Offset(40 + 3 * frame + move / 20, 12));
        }
        await tester.pump(const Duration(milliseconds: 8));
      }
    } finally {
      debugOnRebuildDirtyWidget = previous;
      await gesture.cancel();
      await tester.pumpAndSettle();
    }
    expect(rebuilt, isEmpty);
    expect([
      for (final layer in layers) layer.debugAsymmetricPaintCount,
    ], before);
    expect(tester.hasRunningAnimations, isFalse);
  });

  // 设计依据见 docs/component-guidelines.md §性能预算。
  testWidgets('等待图案和进度波形只重绘活动部分，不逐帧重建', (tester) async {
    for (final value in [null, .5]) {
      await tester.pumpWidget(_progress(value));
      await tester.pump(const Duration(milliseconds: 100));
      final boundaries = tester
          .renderObjectList<RenderRepaintBoundary>(find.byType(RepaintBoundary))
          .toList();
      expect(boundaries, hasLength(value == null ? 3 : 2));
      final before = [for (final b in boundaries) b.debugAsymmetricPaintCount];
      final rebuilt = <Type>{};
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        rebuilt.add(element.widget.runtimeType);
        previous?.call(element, builtOnce);
      };
      // 模拟一秒高刷动画，只统计实际工作次数，测试机的速度不影响结果。
      const frames = 120;
      const interval = Duration(
        microseconds: Duration.microsecondsPerSecond ~/ frames,
      );
      try {
        for (var i = 0; i < frames; i++) {
          await tester.pump(interval);
        }
      } finally {
        debugOnRebuildDirtyWidget = previous;
      }
      expect(rebuilt, isEmpty);
      for (var i = 0; i < boundaries.length; i++) {
        expect(boundaries[i].debugAsymmetricPaintCount - before[i], frames);
      }
    }
  });

  testWidgets('隐藏面板暂停调度，恢复后继续，任务完成后停帧', (tester) async {
    await tester.pumpWidget(_progress(null));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpWidget(_progress(null, active: false));
    expect(tester.hasRunningAnimations, isFalse);
    await tester.pumpWidget(_progress(.5));
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpWidget(_progress(1));
    await tester.pump(const Duration(seconds: 1));
    expect(tester.hasRunningAnimations, isFalse);
  });
}
