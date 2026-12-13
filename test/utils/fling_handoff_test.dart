import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/app_scroll_behavior.dart';
import 'package:scroll_to_index/scroll_to_index.dart';

enum _Mode { framework, normal, indexed }

const _tick = Duration(microseconds: 8333);

void main() {
  // 在真实 Scrollable 上精确控制最后的拖动和松手是否分帧。直接给出
  // 松手速度，让两种控制器对比的是时间轴，而非设备的速度估算差异。
  Future<List<double>> fling(
    WidgetTester tester,
    _Mode mode, {
    double offset = 5000,
    Duration dragFrame = _tick,
    Duration tick = _tick,
    Axis axis = Axis.vertical,
    PointerDeviceKind kind = PointerDeviceKind.touch,
    double velocity = 4800,
    double move = 40,
    ScrollPhysics physics = const ClampingScrollPhysics(),
    bool cancel = false,
    bool hold = false,
    bool idle = false,
    bool batch = false,
    bool precedingMove = false,
    bool redraw = false,
  }) async {
    final controller = mode == _Mode.indexed
        ? AutoScrollController(initialScrollOffset: offset)
        : ScrollController(initialScrollOffset: offset);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          physics: physics,
          controller: controller,
          scrollDirection: axis,
          itemExtent: 100,
          itemCount: 200,
          itemBuilder: (_, _) => const SizedBox(),
        ),
      ),
    );
    await tester.pump(_tick);
    final details = DragStartDetails(
      kind: kind,
      sourceTimeStamp: Duration.zero,
    );
    final drag = mode == _Mode.framework
        ? controller.position.drag(details, () {})
        : appScrollBehavior.scrollViewDragFactory!(
            controller.position,
            details,
            () {},
          );
    Offset along(double d) =>
        axis == Axis.vertical ? Offset(0, d) : Offset(d, 0);
    final updates = (batch ? 2 : 1) + (precedingMove ? 1 : 0);
    for (var i = 1; i <= updates; i++) {
      drag.update(
        DragUpdateDetails(
          sourceTimeStamp: _tick * i,
          globalPosition: along(-move * i),
          delta: along(-move),
          primaryDelta: -move,
        ),
      );
      if (i == 1 && precedingMove) await tester.pump(_tick);
      if (i == 2 && redraw) await tester.pump(Duration.zero);
    }
    if (dragFrame != Duration.zero) await tester.pump(dragFrame);
    if (hold) {
      tester.binding.scheduleFrame();
      await tester.pump(tick);
    }
    if (idle) await tester.pump(tick * 2);
    final samples = [controller.offset];
    if (cancel) {
      drag.cancel();
    } else {
      drag.end(
        DragEndDetails(
          velocity: Velocity(pixelsPerSecond: along(-velocity)),
          primaryVelocity: -velocity,
        ),
      );
    }
    for (var i = 0; i < 4; i++) {
      await tester.pump(tick);
      samples.add(controller.offset);
    }
    await tester.pumpAndSettle(const Duration(milliseconds: 16));
    samples.add(controller.offset);
    await tester.pumpWidget(const SizedBox());
    controller.dispose();
    return samples;
  }

  testWidgets('独立松手帧沿用原轨迹，两个控制器的第一步和终点一致', (tester) async {
    for (final period in [_tick, const Duration(microseconds: 16667)]) {
      for (final physics in [
        const ClampingScrollPhysics(),
        const BouncingScrollPhysics(),
      ]) {
        final original = await fling(
          tester,
          _Mode.framework,
          physics: physics,
          dragFrame: period,
          tick: period,
        );
        expect(original[1], original.first);
        expect(original[2], greaterThan(original[1]));
        for (final mode in [_Mode.normal, _Mode.indexed]) {
          final actual = await fling(
            tester,
            mode,
            physics: physics,
            dragFrame: period,
            tick: period,
          );
          expect(actual.first, original.first);
          expect(actual.sublist(1, 4), original.sublist(2, 5));
          expect(actual.last, closeTo(original.last, 0.1));
        }
      }
    }
  });

  testWidgets('只有开启慢拖实验时中速松手才衔接，保留曲线和终点', (tester) async {
    const enabled = bool.fromEnvironment('FLUXDO_ANDROID_DRAG_PACING');
    for (final speed in [1500.0, -1500.0]) {
      Future<List<double>> run(_Mode c) =>
          fling(tester, c, move: speed / 120, velocity: speed);
      final original = await run(_Mode.framework);
      for (final mode in [_Mode.normal, _Mode.indexed]) {
        final actual = await run(mode);
        expect(actual.first, original.first);
        final start = enabled ? 2 : 1;
        expect(actual.sublist(1, 4), original.sublist(start, start + 3));
        expect(actual.last, closeTo(original.last, .1));
      }
    }
  });

  testWidgets('中速同帧松手、停手或反向时不额外叠加惯性', (tester) async {
    for (final run in <Future<List<double>> Function(_Mode)>[
      (c) =>
          fling(tester, c, move: 12, velocity: 1500, dragFrame: Duration.zero),
      (c) => fling(tester, c, move: 12, velocity: 1500, hold: true),
      (c) => fling(tester, c, move: 12, velocity: -1500),
    ]) {
      final original = await run(_Mode.framework);
      final actual = await run(_Mode.normal);
      // 同帧松手前可能仍有尚未画出的输入，从松手后的第一帧比较。
      expect(actual.skip(1), original.skip(1));
    }
  });

  testWidgets('中速松手时还有余量，先走完拖动再沿用原惯性', (tester) async {
    const enabled = bool.fromEnvironment('FLUXDO_ANDROID_DRAG_PACING');
    Future<List<double>> run(_Mode c) => fling(
      tester,
      c,
      precedingMove: true,
      batch: true,
      move: 12.5,
      velocity: 1500,
    );
    final original = await run(_Mode.framework);
    final actual = await run(_Mode.indexed);
    expect(original.first - actual.first, closeTo(enabled ? .5 : 0, .001));
    expect(actual.skip(1), original.skip(1));
  });

  testWidgets('无动画刷新时停手再松开也不提前惯性', (tester) async {
    addTearDown(tester.view.display.resetRefreshRate);
    for (final hz in [60.0, 120.0]) {
      tester.view.display.refreshRate = hz;
      for (final speed in [1500.0, 4800.0]) {
        Future<List<double>> run(_Mode c) =>
            fling(tester, c, move: speed / 120, velocity: speed, idle: true);
        final expected = await run(_Mode.framework);
        final actual = await run(_Mode.normal);
        expect(actual, expected);
      }
    }
  }, semanticsEnabled: false);

  testWidgets('合帧后的反向快甩按下一帧的真实间隔衔接', (tester) async {
    Future<List<double>> run(_Mode mode) => fling(
      tester,
      mode,
      dragFrame: _tick * 2,
      batch: true,
      move: -36,
      velocity: -4320,
    );
    final original = await run(_Mode.framework);
    final actual = await run(_Mode.normal);
    expect(actual[1], lessThan(actual.first));
    expect(actual.sublist(1, 4), original.sublist(2, 5));
  });

  testWidgets('同一时间戳重绘之后又有位移，松手时不叠加惯性', (tester) async {
    Future<List<double>> run(_Mode mode) => fling(
      tester,
      mode,
      precedingMove: true,
      batch: true,
      redraw: true,
      dragFrame: Duration.zero,
    );
    final original = await run(_Mode.framework);
    final actual = await run(_Mode.normal);
    expect(actual, original);
  });

  testWidgets('末次拖动积压三帧，惯性首步仍只采用一个已测周期', (tester) async {
    Future<List<double>> run(_Mode mode) => fling(
      tester,
      mode,
      precedingMove: true,
      batch: true,
      dragFrame: _tick * 3,
      tick: _tick * 2,
    );
    final original = await run(_Mode.framework);
    final actual = await run(_Mode.normal);
    final normal = await fling(tester, _Mode.framework, offset: 5080);
    expect(actual.first, original.first);
    expect(actual[1], normal[2]);
    expect(actual[2], normal[4]);
    expect(actual.last, closeTo(original.last, 0.1));
  });

  testWidgets('最后动作同帧、停手、慢拖、反向、横向或手写笔都不提前', (tester) async {
    for (final run in <Future<List<double>> Function(_Mode)>[
      (c) => fling(tester, c, dragFrame: Duration.zero),
      (c) => fling(tester, c, hold: true),
      (c) => fling(tester, c, dragFrame: const Duration(milliseconds: 60)),
      (c) => fling(tester, c, velocity: 400),
      (c) => fling(tester, c, velocity: -3500),
      (c) => fling(tester, c, axis: Axis.horizontal),
      (c) => fling(tester, c, kind: PointerDeviceKind.stylus),
      (c) => fling(tester, c, cancel: true),
    ]) {
      final original = await run(_Mode.framework);
      final actual = await run(_Mode.normal);
      expect(actual, original);
    }
  });

  testWidgets('程序滚动、跳转和新的按下可直接中断快甩', (tester) async {
    final controller = AutoScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ScrollConfiguration(
          behavior: appScrollBehavior,
          child: ListView.builder(
            controller: controller,
            itemExtent: 100,
            itemCount: 200,
            itemBuilder: (_, _) => const SizedBox(),
          ),
        ),
      ),
    );
    final gesture = await tester.startGesture(const Offset(200, 550));
    for (var i = 1; i <= 8; i++) {
      await gesture.moveBy(const Offset(0, -40), timeStamp: _tick * i);
      await tester.pump(_tick);
    }
    final last = controller.offset;
    await gesture.up(timeStamp: _tick * 9);
    await tester.pump(_tick);
    expect(controller.offset, greaterThan(last));

    final pressed = await tester.startGesture(const Offset(200, 500));
    final stopped = controller.offset;
    await tester.pump(_tick * 3);
    expect(controller.offset, stopped);
    await pressed.cancel();
    controller.jumpTo(100);
    await tester.pump(_tick);
    expect(controller.offset, 100);
    final done = controller.animateTo(
      300,
      duration: const Duration(milliseconds: 100),
      curve: Curves.linear,
    );
    await tester.pump(_tick);
    expect(controller.offset, 100);
    await tester.pump(const Duration(milliseconds: 50));
    expect(controller.offset, 200);
    await tester.pumpAndSettle();
    await done;
    expect(controller.offset, 300);
    await tester.pumpWidget(const SizedBox());
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('越界和首步可能进入边缘回弹时不提前', (tester) async {
    for (final offset in [0.0, 60.0]) {
      Future<List<double>> run(_Mode c) => fling(
        tester,
        c,
        offset: offset,
        physics: const BouncingScrollPhysics(),
        move: -40,
        velocity: -4800,
      );
      final original = await run(_Mode.framework);
      final actual = await run(_Mode.indexed);
      expect(actual, original);
    }
  });

  testWidgets('非 Android 保留系统交接时序', (tester) async {
    try {
      for (final platform in TargetPlatform.values) {
        if (platform == TargetPlatform.android) continue;
        debugDefaultTargetPlatformOverride = platform;
        final original = await fling(tester, _Mode.framework);
        expect(await fling(tester, _Mode.normal), original);
        expect(await fling(tester, _Mode.indexed), original);
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
