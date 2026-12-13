import 'dart:ui' show FrameTiming;

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/frame_jank_monitor.dart';
import 'package:fluxdo/utils/scroll_frame_probe.dart';

FrameTiming _frame(
  int us, {
  int queue = 0,
  int number = -1,
  int build = 2000,
}) => FrameTiming(
  frameNumber: number,
  vsyncStart: us,
  buildStart: us + 100,
  buildFinish: us + 100 + build,
  rasterStart: us + 200 + build + queue,
  rasterFinish: us + 2200 + build + queue,
  rasterFinishWallTime: 1800000000000000,
);

const _fling = (
  gesture: 1,
  axis: Axis.vertical,
  dragging: false,
  delta: 20.0,
  firstInputUs: null,
  inputUs: null,
);

void main() {
  test('构建和光栅都只用 2ms 时能区分丢失的调度间隔和光栅排队', () {
    final probe = ScrollFrameProbe();
    expect(probe.check(_frame(0), _fling, 8333), isNull);
    expect(probe.check(_frame(8333), _fling, 8333), isNull);
    final gap = probe.check(_frame(25000), _fling, 8333);
    expect(gap, contains('纵向惯性'));
    expect(gap, contains('帧间隔 16.7ms'));
    expect(probe.check(_frame(41667), _fling, 8333), isNull);

    final queued = ScrollFrameProbe();
    queued.check(_frame(0), _fling, 8333);
    final delayed = queued.check(_frame(8333, queue: 10000), _fling, 8333);
    expect(delayed, contains('光栅完成间隔 18.3ms'));
  });

  test('空闲帧、手指停顿、切换手势和不同刷新率不误报', () {
    final probe = ScrollFrameProbe();
    ScrollMotion drag(int input, {int gesture = 1, int? first}) => (
      gesture: gesture,
      axis: Axis.horizontal,
      dragging: true,
      delta: -16,
      firstInputUs: first ?? input,
      inputUs: input,
    );
    expect(probe.check(_frame(0), _fling, 16667), isNull);
    expect(probe.check(_frame(16667), _fling, 16667), isNull);
    expect(probe.check(_frame(33334), null, 8333), isNull);
    expect(probe.check(_frame(100000), _fling, 8333), isNull);
    expect(probe.check(_frame(133333), drag(133333), 8333), isNull);
    expect(probe.check(_frame(200000), drag(200000), 8333), isNull);
    expect(probe.check(_frame(216667), drag(216667, gesture: 2), 8333), isNull);
    final gap = probe.check(_frame(233333), drag(233333, gesture: 2), 8333);
    expect(gap, contains('横向拖动'));
    expect(gap, contains('输入间隔 16.7ms'));

    final stalled = ScrollFrameProbe();
    stalled.check(_frame(0), drag(0), 8333);
    expect(
      stalled.check(_frame(58000), drag(58000, first: 4200), 8333),
      contains('帧间隔 58.0ms'),
      reason: '手指持续移动但多次输入积攒到同一帧，不能过滤成停手',
    );
  });

  test('显示信息滞后时用连续回调校验滚动周期，单个短间隔不能改写周期', () {
    final probe = ScrollFrameProbe();
    for (final us in [0, 8333, 16667, 25000]) {
      expect(probe.check(_frame(us), _fling, 16667), isNull);
    }
    final gap = probe.check(_frame(41667), _fling, 16667);
    expect(gap, contains('周期 8.3ms'));
    expect(gap, contains('帧间隔 16.7ms'));

    final isolated = ScrollFrameProbe();
    for (final us in [0, 16667, 25000, 41667, 58334]) {
      expect(isolated.check(_frame(us), _fling, 16667), isNull);
    }
    final switched = ScrollFrameProbe();
    for (final us in [0, 8333, 16667, 25000]) {
      switched.check(_frame(us), _fling, 16667);
    }
    expect(switched.check(_frame(33333), null, 16667), isNull);
    expect(switched.check(_frame(50000), _fling, 16667), isNull);
    expect(switched.check(_frame(66667), _fling, 16667), isNull);
  });

  testWidgets('半秒内的连续长间隔都进入摘要，保留最后回传的峰值帧', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final context = tester.element(find.byType(SizedBox));
    final reports = <(String, int)>[];
    final probe = ScrollFrameProbe(onSummary: (s, id) => reports.add((s, id)));
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 5000,
      pixels: 700,
      viewportDimension: 300,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1,
    );
    probe.observe(
      ScrollStartNotification(
        metrics: metrics,
        context: context,
        dragDetails: DragStartDetails(),
      ),
    );
    final frames = [
      _frame(0, number: 1),
      _frame(16667, number: 2),
      // 调度仍连续，排队使光栅完成间隔接近两个刷新周期。
      _frame(25000, number: 3, queue: 8300),
      _frame(66544, number: 4),
    ];
    final motions = <ScrollMotion?>[];
    for (final frame in frames) {
      probe.observe(
        ScrollUpdateNotification(
          metrics: metrics,
          context: context,
          scrollDelta: 20,
        ),
      );
      motions.add(probe.takeMotion(frame.frameNumber));
    }
    probe.observe(ScrollEndNotification(metrics: metrics, context: context));
    final details = [
      for (var i = 0; i < frames.length; i++)
        probe.check(frames[i], motions[i], 8333),
    ].whereType<String>();
    expect(details.single, contains('#2 '), reason: '明细仍按半秒节流');
    expect(reports.single.$1, contains('连续位移长间隔 3 次'));
    expect(reports.single.$1, contains('峰值 #4 惯性'));
    expect(reports.single.$1, contains('帧间隔 41.5ms'));
    expect(reports.single.$2, 4, reason: '定位到最长间隔对应的构建和排版记录');
  });

  testWidgets('拖动转惯性间的静止帧单列，缺失采样和反向位移不计入', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final context = tester.element(find.byType(SizedBox));
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 2000,
      pixels: 500,
      viewportDimension: 400,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1,
    );
    (String, int) report({
      int? sampledUs = 0,
      double delta = 40,
      double? firstStep,
    }) {
      final reports = <(String, int)>[];
      final probe = ScrollFrameProbe(
        onSummary: (s, id) => reports.add((s, id)),
      );
      ScrollMotion? move(int id, double distance, DragUpdateDetails? drag) {
        probe.observe(
          ScrollUpdateNotification(
            metrics: metrics,
            context: context,
            scrollDelta: distance,
            dragDetails: drag,
          ),
        );
        return probe.takeMotion(id);
      }

      final drag = move(11, 42, DragUpdateDetails(globalPosition: Offset.zero));
      final handoff = firstStep == null ? null : move(12, firstStep, null);
      final fling = move(13, delta, null);
      probe.observe(ScrollEndNotification(metrics: metrics, context: context));
      probe.check(_frame(0, number: 11), drag, 8333, semanticsUs: 11200);
      probe.check(
        _frame(8333, number: 12),
        handoff,
        8333,
        semanticsUs: sampledUs,
      );
      expect(probe.check(_frame(16666, number: 13), fling, 8333), isNull);
      return reports.single;
    }

    final (summary, focus) = report();
    expect(summary, contains('拖动转惯性 #12 无位移'));
    expect(summary, contains('语义峰值 11.2ms (#11)'));
    expect(summary, isNot(contains('连续位移长间隔')));
    expect(focus, 12);
    expect(report(sampledUs: null).$1, isNot(contains('无位移')));
    expect(report(delta: -40).$1, isNot(contains('无位移')));
    // 回弹物理模型在 t=0 也可能产生浮点抵消误差。
    expect(report(firstStep: -4.55e-13).$2, 12);
    expect(report(firstStep: 0.001).$1, isNot(contains('无位移')));
  });

  testWidgets('拖动中重复位置后收到两次连续输入，单独记录且不计入掉帧', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final context = tester.element(find.byType(SizedBox));
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 2000,
      pixels: 500,
      viewportDimension: 400,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1,
    );
    (String, int) report(
      List<int> inputs, {
      int? sampledUs = 300,
      bool repeat = false,
    }) {
      final reports = <(String, int)>[];
      final probe = ScrollFrameProbe(
        onSummary: (s, id) => reports.add((s, id)),
      );
      void move(int us) => probe.observe(
        ScrollUpdateNotification(
          metrics: metrics,
          context: context,
          scrollDelta: 30,
          dragDetails: DragUpdateDetails(
            globalPosition: Offset.zero,
            sourceTimeStamp: Duration(microseconds: us),
          ),
        ),
      );
      move(0);
      probe.check(_frame(0, number: 1), probe.takeMotion(1), 8333);
      for (var i = 0; i < (repeat ? 2 : 1); i++) {
        final id = 2 + i * 2;
        probe.check(
          _frame((id - 1) * 8333, number: id),
          null,
          8333,
          semanticsUs: sampledUs,
        );
        for (final t in inputs) {
          move(t + 16666 * i);
        }
        final frame = _frame(id * 8333, number: id + 1);
        expect(probe.check(frame, probe.takeMotion(id + 1), 8333), isNull);
      }
      probe.observe(ScrollEndNotification(metrics: metrics, context: context));
      return reports.single;
    }

    final (summary, focus) = report([8000, 17000], repeat: true);
    expect(summary, contains('拖动中 #2 无位移，下一帧合并多次输入，共 2 次'));
    expect(summary, isNot(contains('转惯性')));
    expect(summary, isNot(contains('连续位移长间隔')));
    expect(focus, 2);
    expect(report([16000]).$1, isNot(contains('无位移')));
    expect(report([15000, 17000]).$1, isNot(contains('无位移')));
    expect(report([8000, 60000]).$1, isNot(contains('无位移')));
    expect(report([8000, 17000], sampledUs: null).$1, isNot(contains('无位移')));
  });

  testWidgets('帧耗时未超预算也记录一次摘要，批量返回的手势分开归因', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final context = tester.element(find.byType(SizedBox));
    final reports = <(String, int)>[];
    final probe = ScrollFrameProbe(onSummary: (s, id) => reports.add((s, id)));
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 1000,
      pixels: 50,
      viewportDimension: 300,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1,
    );
    ScrollMotion move(int id, {bool drag = true}) {
      probe.observe(
        ScrollUpdateNotification(
          metrics: metrics,
          context: context,
          scrollDelta: 10,
          dragDetails: drag
              ? DragUpdateDetails(globalPosition: Offset.zero)
              : null,
        ),
      );
      return probe.takeMotion(id)!;
    }

    void end() => probe.observe(
      ScrollEndNotification(metrics: metrics, context: context),
    );
    // 中途打开监控，从第一条拖动更新补采。一帧无位移时仍应记下间隔。
    final first = move(1);
    final second = move(3);
    final fling = move(4, drag: false);
    end();
    final other = move(5);
    end();
    expect(reports, isEmpty);
    expect(
      probe.check(_frame(0, number: 1), first, 8333, chunkType: 'details'),
      isNull,
    );
    expect(probe.check(_frame(8333, number: 2), null, 8333), isNull);
    expect(
      probe.check(
        _frame(16666, number: 3, build: 5000),
        second,
        8333,
        chunkType: 'table',
      ),
      isNull,
    );
    expect(probe.check(_frame(24999, number: 4), fling, 8333), isNull);
    expect(probe.check(_frame(33332, number: 5), other, 8333), isNull);
    expect(reports.map((r) => r.$2), [3, 5]);
    expect(reports.first.$1, contains('拖动 2 帧，惯性 1 帧'));
    expect(reports.first.$1, contains('位移最大间隔 16.7ms'));
    expect(reports.first.$1, isNot(contains('连续位移长间隔')));
    expect(reports.first.$1, contains('UI 5.0/5.0ms'));
    expect(reports.first.$1, contains('details 1帧 2.0ms'));
    expect(reports.first.$1, contains('table 1帧 5.0ms'));
    expect(reports.first.$1, contains('无分段构建 1帧 2.0ms'));
    expect(reports.last.$1, isNot(contains('分段')));
    expect(reports.last.$1, contains('拖动 1 帧，惯性 0 帧'));

    // debug 下先收到帧耗时再抬手，无需等下一帧。
    final last = move(6);
    probe.check(_frame(41665, number: 6), last, 8333);
    expect(reports, hasLength(2));
    end();
    expect(reports.last.$2, 6);
    probe.check(_frame(50000, number: 7), null, 8333);
    expect(reports, hasLength(3));
  });

  testWidgets('真实拖动结束后回传正常帧，导出报告含分段账单且不增加掉帧数', (tester) async {
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: NotificationListener<ScrollNotification>(
          onNotification: (event) {
            FrameJankMonitor.noteScroll(event);
            return false;
          },
          child: const SingleChildScrollView(child: SizedBox(height: 5000)),
        ),
      ),
    );
    FrameJankMonitor.clear();
    FrameJankMonitor.start();
    try {
      final drag = await tester.startGesture(const Offset(120, 400));
      await drag.moveBy(const Offset(0, -40));
      await drag.moveBy(const Offset(0, -50));
      final frame = tester.platformDispatcher.frameData.frameNumber;
      FrameJankMonitor.phaseSlot(frame)!.drawFrameUs = 1900;
      FrameJankMonitor.noteBuild('chk#1:7/table[1-4/9]', chunkType: 'table');
      FrameJankMonitor.noteBuild('chk#1:8/table[5-8/9]', chunkType: 'table');
      FrameJankMonitor.noteSpan('lay:chk#1:7/table', 1200);
      await drag.cancel();
      await tester.pumpAndSettle();
      tester.platformDispatcher.onReportTimings!([_frame(0, number: frame)]);
      final report = FrameJankMonitor.exportText();
      expect(report, contains('[SCROLL] 纵向'));
      expect(report, contains('table 1帧 2.0ms'));
      expect(report, contains('chk#1:7/table[1-4/9]'));
      expect(report, contains('lay:chk#1:7/table 1.2'));
      expect(FrameJankMonitor.sessionJanks, 0);
    } finally {
      FrameJankMonitor.stop();
      FrameJankMonitor.clear();
    }
  });

  testWidgets('长拖动按窗口结算，后续帧的分段和峰值独立', (tester) async {
    await tester.pumpWidget(const SizedBox());
    final context = tester.element(find.byType(SizedBox));
    final reports = <(String, int)>[];
    final probe = ScrollFrameProbe(onSummary: (s, id) => reports.add((s, id)));
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 1000,
      pixels: 50,
      viewportDimension: 300,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1,
    );
    for (var i = 1; i <= 121; i++) {
      probe.observe(
        ScrollUpdateNotification(
          metrics: metrics,
          context: context,
          scrollDelta: 1,
          dragDetails: DragUpdateDetails(globalPosition: Offset.zero),
        ),
      );
      probe.check(
        _frame(i * 8333, number: i, build: i == 110 ? 6000 : 1000),
        probe.takeMotion(i),
        8333,
        chunkType: i <= 120 ? 'table' : 'topicHeader',
      );
    }
    expect(reports.single.$2, 110);
    expect(reports.single.$1, contains('table 120帧'));
    expect(reports.single.$1, contains('UI 1.0/6.0ms'));
    probe.observe(ScrollEndNotification(metrics: metrics, context: context));
    expect(reports.last.$2, 121);
    expect(reports.last.$1, contains('topicHeader 1帧'));
    expect(reports.last.$1, isNot(contains('table')));
  });

  testWidgets('仅采集真实拖动和相连惯性，多次输入合并，程序跳转不采样', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final probe = ScrollFrameProbe();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: NotificationListener<ScrollNotification>(
          onNotification: (event) {
            probe.observe(event);
            return false;
          },
          child: SingleChildScrollView(
            controller: scroll,
            child: const SizedBox(height: 5000),
          ),
        ),
      ),
    );
    scroll.jumpTo(400);
    await tester.pump();
    expect(probe.takeMotion(1), isNull);
    final drag = await tester.startGesture(const Offset(120, 400));
    await drag.moveBy(const Offset(0, -40));
    // 起手帧是否已经产生位移取决于滚动容器的 dragStartBehavior。
    await tester.pump();
    probe.takeMotion(2);
    final offset = scroll.offset;
    await drag.moveBy(
      const Offset(0, -30),
      timeStamp: const Duration(milliseconds: 8),
    );
    await drag.moveBy(
      const Offset(0, -20),
      timeStamp: const Duration(milliseconds: 32),
    );
    final motion = probe.takeMotion(3)!;
    expect(motion.dragging, isTrue);
    expect(motion.delta, scroll.offset - offset);
    expect(motion.firstInputUs, 8000);
    expect(motion.inputUs, 32000);
    expect(probe.takeMotion(4), isNull);
    await drag.cancel();
    await tester.pumpAndSettle();
    await tester.flingFrom(const Offset(120, 400), const Offset(0, -150), 2200);
    final finger = probe.takeMotion(5)!;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final fling = probe.takeMotion(6)!;
    expect(fling.dragging, isFalse);
    expect(fling.gesture, finger.gesture);
    expect(fling.gesture, isNot(motion.gesture));
    await tester.pumpAndSettle();
    probe.takeMotion(7);
    scroll.jumpTo(0);
    expect(probe.takeMotion(8), isNull);
  });
}
