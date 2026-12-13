import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/app_scroll_behavior.dart';
import 'package:fluxdo/utils/paced_scroll_drag.dart';
import 'package:scroll_to_index/scroll_to_index.dart';

const _tick = Duration(microseconds: 8333);

// 手动给出输入时钟和绘制时钟，避免宿主机负载影响断言。
class _ListDrag {
  _ListDrag(this.tester, this.controller, this.drag);
  final WidgetTester tester;
  final ScrollController controller;
  final Drag drag;
  Duration time = Duration.zero;
  double moved = 0;
  double get pixels => controller.offset;

  static Future<_ListDrag> start(
    WidgetTester tester, {
    double offset = 3000,
    ScrollController? controller,
    ScrollPhysics physics = const ClampingScrollPhysics(),
    PointerDeviceKind kind = PointerDeviceKind.touch,
    Axis axis = Axis.vertical,
    bool reverse = false,
    bool wrap = true,
    double refreshRate = 120,
  }) async {
    final list = controller ?? ScrollController(initialScrollOffset: offset);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: ListView.builder(
          controller: list,
          itemCount: 200,
          itemExtent: 100,
          physics: physics,
          reverse: reverse,
          scrollDirection: axis,
          itemBuilder: (_, _) => const SizedBox(),
        ),
      ),
    );
    await tester.pump(_tick);
    final details = DragStartDetails(
      kind: kind,
      sourceTimeStamp: Duration.zero,
    );
    // 默认构建也覆盖算法。传入业务控制器时只走应用本身的入口。
    if (controller != null) {
      final drag = appScrollBehavior.scrollViewDragFactory!(
        list.position,
        details,
        () {},
      );
      return _ListDrag(tester, list, drag);
    }
    final drag = wrap
        ? startVerticalListDrag(
            list.position,
            details,
            () {},
            pace: true,
            refreshRate: refreshRate,
          )
        : list.position.drag(details, () {});
    return _ListDrag(tester, list, drag);
  }

  void move(double distance, {Duration? interval = _tick}) {
    time += interval ?? Duration.zero;
    moved += distance;
    drag.update(
      DragUpdateDetails(
        sourceTimeStamp: interval == null ? null : time,
        primaryDelta: -distance,
        delta: Offset(0, -distance),
        globalPosition: Offset(0, -moved),
        kind: PointerDeviceKind.touch,
      ),
    );
  }

  void end([double speed = 0]) {
    drag.end(
      DragEndDetails(
        primaryVelocity: -speed,
        velocity: Velocity(pixelsPerSecond: Offset(0, -speed)),
      ),
    );
  }

  Future<void> close() async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(_tick);
    controller.dispose();
    expect(tester.binding.transientCallbackCount, 0);
  }
}

void main() {
  testWidgets('编译开关只控制 Android 列表的纵向触摸，保留原控制器', (tester) async {
    const enabled = bool.fromEnvironment('FLUXDO_ANDROID_DRAG_PACING');
    for (final platform in TargetPlatform.values) {
      debugDefaultTargetPlatformOverride = platform;
      try {
        for (final (kind, axis) in [
          (PointerDeviceKind.touch, Axis.vertical),
          (PointerDeviceKind.touch, Axis.horizontal),
          (PointerDeviceKind.mouse, Axis.vertical),
          (PointerDeviceKind.trackpad, Axis.vertical),
          (PointerDeviceKind.stylus, Axis.vertical),
        ]) {
          for (final controller in [
            ScrollController(initialScrollOffset: 400),
            AutoScrollController(initialScrollOffset: 400),
          ]) {
            final s = await _ListDrag.start(
              tester,
              controller: controller,
              kind: kind,
              axis: axis,
            );
            final paced =
                enabled &&
                platform == TargetPlatform.android &&
                kind == PointerDeviceKind.touch &&
                axis == Axis.vertical;
            // 先跨过不同平台的起拖门槛，再比较同一段正常位移。
            s.move(30);
            await tester.pump(_tick);
            final before = s.pixels;
            s.move(3);
            expect(s.pixels, before + (paced ? 0 : 3));
            await tester.pump(_tick);
            expect(s.pixels, before + 3);
            s.drag.cancel();
            await s.close();
          }
        }
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }
  });

  testWidgets('稳定步幅不滞后，合并的位移分到下一帧，重复坐标不会提前结清', (tester) async {
    final s = await _ListDrag.start(tester);
    for (final ms in [8, 8, 9, 8, 9, 8]) {
      s.move(1, interval: Duration(milliseconds: ms));
      await tester.pump(_tick);
      expect(s.pixels, 3000 + s.moved);
    }
    for (var i = 0; i < 6; i++) {
      final old = s.pixels;
      s.move(1);
      s.move(1);
      s.move(0, interval: const Duration(milliseconds: 1));
      await tester.pump(_tick);
      // 两帧合计 2 像素。既不能预支，也不能在第一帧全部用完。
      expect(s.pixels - old, inInclusiveRange(1, 1.5));
      await tester.pump(_tick);
      expect(s.pixels, closeTo(old + 2, .0001));
    }
    expect(tester.binding.transientCallbackCount, 0);
    s.end();
    await s.close();
  });

  testWidgets('没有余量时不空转，外部绘制的空帧会打断连续步幅', (tester) async {
    final s = await _ListDrag.start(tester);
    s.move(1);
    await tester.pump(_tick);
    expect(s.pixels, 3001);
    expect(tester.binding.transientCallbackCount, 0);

    // 另一个动画仍在刷新。两次等量移动之间实际隔了一帧。
    tester.binding.scheduleFrame();
    await tester.pump(_tick);
    s.move(.5);
    s.move(.5);
    await tester.pump(_tick);
    expect(s.pixels, inExclusiveRange(3001, 3002));
    expect(tester.binding.transientCallbackCount, 1);
    await tester.pump(_tick);
    expect(s.pixels, closeTo(3002, .0001));
    expect(tester.binding.transientCallbackCount, 0);
    s.end();
    await s.close();
  });

  testWidgets('长帧恢复后同样的位移只用一半时间，允许下帧接续', (tester) async {
    final s = await _ListDrag.start(tester);
    const sample = Duration(microseconds: 5556);
    for (final duration in [_tick * 2, _tick]) {
      s.move(.5, interval: sample);
      s.move(.5, interval: sample);
      await tester.pump(duration);
    }
    final before = s.pixels;
    expect(before, inExclusiveRange(3001, 3002));
    await tester.pump(_tick);
    expect(s.pixels, closeTo(3002, .0001));
    expect(tester.binding.transientCallbackCount, 0);
    s.end();
    await s.close();
  });

  // 语义开启时 ScrollMetricsNotification 也会请求下一帧，另测完全空闲的情况。
  testWidgets('没有其他动画时，只扣除输入到来前的空闲时间', (tester) async {
    for (final hz in [60, 90, 120, 144]) {
      final tick = Duration(microseconds: (1000000 / hz).round());
      for (final idle in [true, false]) {
        final s = await _ListDrag.start(tester, refreshRate: hz.toDouble());
        for (var i = 0; i < 3; i++) {
          s.move(1, interval: tick);
          await tester.pump(tick);
        }
        // 两次绘制都相隔两拍。一个先空闲再收到输入，另一个输入已到但绘制推迟。
        final frame = tester.binding.currentSystemFrameTimeStamp;
        if (idle) {
          await tester.pump(tick);
          expect(tester.binding.currentSystemFrameTimeStamp, frame);
        }
        s.move(1, interval: tick);
        s.move(1, interval: tick);
        await tester.pump(idle ? tick : tick * 2);
        if (idle) {
          expect(s.pixels, greaterThanOrEqualTo(3004));
          expect(s.pixels, lessThan(3005));
          await tester.pump(tick);
        }
        expect(s.pixels, closeTo(3005, .0001));
        expect(tester.binding.transientCallbackCount, 0);
        s.end();
        await s.close();
      }
    }
  }, semanticsEnabled: false);

  testWidgets('多种刷新率下持续合帧再反向，位移不累积也不空转', (tester) async {
    const enabled = bool.fromEnvironment('FLUXDO_ANDROID_DRAG_PACING');
    addTearDown(tester.view.display.resetRefreshRate);
    for (final hz in [60, 90, 120, 144]) {
      tester.view.display.refreshRate = hz.toDouble();
      final tick = Duration(microseconds: (1000000 / hz).round());
      final s = await _ListDrag.start(
        tester,
        controller: ScrollController(initialScrollOffset: 3000),
      );
      for (final direction in [1.0, -1.0]) {
        for (var cycle = 0; cycle < 8; cycle++) {
          // 每拍平均一个输入，偶尔两次输入合到同一帧，下一帧没有新输入。
          for (final samples in [1, 1, 2, 0, 1, 2, 0, 1]) {
            final before = s.pixels;
            for (var i = 0; i < samples; i++) {
              s.move(direction, interval: tick);
            }
            await tester.pump(tick);
            final progress = (s.pixels - before) * direction;
            final lag = (3000 + s.moved - s.pixels) * direction;
            expect(progress, enabled ? greaterThan(0) : equals(samples));
            expect(lag, inInclusiveRange(-.0001, 1.0001));
          }
        }
      }
      s.end();
      await tester.pump(tick);
      expect(s.pixels, closeTo(3000, .0001));
      expect(tester.binding.transientCallbackCount, 0);
      await s.close();
    }
  }, semanticsEnabled: false);

  testWidgets('匀速时即使触摸时间交替取整，也不制造快慢交替', (tester) async {
    final s = await _ListDrag.start(tester);
    for (final ms in [4, 12, 5, 12, 4, 13]) {
      s.move(.5, interval: Duration(milliseconds: ms));
      await tester.pump(_tick);
      expect(s.pixels, closeTo(3000 + s.moved, .0001));
      expect(tester.binding.transientCallbackCount, 0);
    }
    s.end();
    await s.close();
  });

  testWidgets('中速合帧的预留上限随速度下降，达到快甩速度立即跟手', (tester) async {
    for (final screens in [2.0, 2.5, 3.0]) {
      final s = await _ListDrag.start(tester);
      const dt = Duration(milliseconds: 10);
      final distance = screens * s.controller.position.viewportDimension / 100;
      s.move(distance, interval: dt);
      await tester.pump(dt);
      s.move(distance, interval: dt);
      s.move(distance, interval: dt);
      if (screens == 3) {
        expect(s.pixels, closeTo(3000 + s.moved, .0001));
      }
      await tester.pump(dt);
      expect(3000 + s.moved - s.pixels, closeTo(3 - screens, .0001));
      s.end();
      expect(s.pixels, closeTo(3000 + s.moved, .0001));
      await s.close();
    }
  });

  testWidgets('快速甩动最后一步很小时，已绘制的移动仍能衔接惯性', (tester) async {
    for (final framesBeforeRelease in [0, 1, 2]) {
      final s = await _ListDrag.start(
        tester,
        controller: AutoScrollController(initialScrollOffset: 3000),
      );
      for (final d in [40.0, 36.0, 32.0]) {
        s.move(d);
        await tester.pump(_tick);
      }
      s.move(2);
      for (var i = 0; i < framesBeforeRelease; i++) {
        tester.binding.scheduleFrame();
        await tester.pump(_tick);
      }
      s.end(2800);
      expect(s.pixels, 3110);
      await tester.pump(_tick);
      // 最后一步尚未画出或停留一帧再松手时，不提前惯性。
      expect(
        s.pixels,
        framesBeforeRelease == 1 ? greaterThan(3110) : equals(3110),
      );
      await s.close();
    }
  });

  testWidgets('框架已经开启触摸重采样时不会叠加处理', (tester) async {
    final binding = GestureBinding.instance;
    final previous = binding.resamplingEnabled;
    addTearDown(() => binding.resamplingEnabled = previous);
    binding.resamplingEnabled = true;
    final s = await _ListDrag.start(tester, controller: ScrollController());
    expect(s.drag, isA<ScrollDragController>());
    s.drag.cancel();
    await s.close();
  });

  testWidgets('一次合帧后恢复匀速，位置差逐帧缩小直至消失', (tester) async {
    final s = await _ListDrag.start(tester);
    s.move(1);
    await tester.pump(_tick);
    s.move(1);
    s.move(1);
    await tester.pump(_tick);
    var lag = 3000 + s.moved - s.pixels;
    expect(lag, greaterThan(.5));
    for (var i = 0; i < 20; i++) {
      s.move(2, interval: Duration(milliseconds: i % 3 == 0 ? 9 : 8));
      await tester.pump(_tick);
      final next = 3000 + s.moved - s.pixels;
      expect(next, inInclusiveRange(-.0001, lag + .0001));
      expect(lag - next, lessThan(.1));
      lag = next;
    }
    expect(lag, closeTo(0, .0001));
    s.end();
    await s.close();
  });

  testWidgets('变速与反向不预测，松手或取消前还原原始位移', (tester) async {
    for (final reverse in [false, true]) {
      for (final cancel in [false, true]) {
        final s = await _ListDrag.start(tester, reverse: reverse);
        final sign = reverse ? -1 : 1;
        for (final d in [1.5, 2.0, 4.0, 5.0, -1.0, -3.0, -4.0, -2.5]) {
          s.move(d);
          s.move(d / 2);
          await tester.pump(_tick);
          final lag = s.moved - (s.pixels - 3000) * sign;
          expect(lag * d.sign, inInclusiveRange(-.0001, 1.0001));
        }
        s.move(-.5);
        if (cancel) {
          s.drag.cancel();
        } else {
          s.end();
        }
        expect(s.pixels, closeTo(3000 + s.moved * sign, .0001));
        await s.close();
      }
    }
  });

  testWidgets('快甩与无效时钟立即跟随，跳转和销毁不会带出旧的位移', (tester) async {
    for (final jump in [false, true]) {
      final s = await _ListDrag.start(tester);
      s.move(1);
      await tester.pump(_tick);
      s.move(2);
      s.move(2);
      await tester.pump(_tick);
      expect(s.pixels, lessThan(3005));
      s.move(40);
      expect(s.pixels, closeTo(3045, .0001));
      for (final dt in [
        Duration.zero,
        null,
        const Duration(milliseconds: 60),
      ]) {
        s.move(1);
        s.move(1, interval: dt);
        expect(s.pixels, closeTo(3000 + s.moved, .0001));
      }
      s.move(1);
      s.move(2);
      if (jump) {
        s.controller.jumpTo(100);
        await tester.pump(_tick);
        expect(s.pixels, 100);
      }
      await s.close();
    }
  });

  testWidgets('回弹起拖门槛、暂停、边缘阻尼与松手轨迹保持不变', (tester) async {
    Future<List<double>> run(bool wrap, ScrollPhysics physics) async {
      final s = await _ListDrag.start(
        tester,
        wrap: wrap,
        physics: physics,
        offset: 5,
      );
      final points = <double>[];
      for (final d in [
        1.0,
        1.0,
        1.0,
        1.0,
        1.0,
        0.0,
        -2.0,
        -2.0,
        -2.0,
        -3.0,
        -9.0,
        -8.0,
        3.0,
      ]) {
        s.move(d, interval: d == 0 ? const Duration(milliseconds: 80) : _tick);
        await tester.pump(_tick);
        points.add(s.pixels);
      }
      s.end(-500);
      for (var i = 0; i < 8; i++) {
        await tester.pump(_tick);
        points.add(s.pixels);
      }
      await s.close();
      return points;
    }

    for (final physics in [
      const BouncingScrollPhysics(),
      const ClampingScrollPhysics(),
    ]) {
      expect(await run(true, physics), await run(false, physics));
    }
  });
}
