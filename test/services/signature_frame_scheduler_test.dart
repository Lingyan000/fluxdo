import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/signature_frame_scheduler.dart';
import 'package:fluxdo/utils/scroll_busy_signal.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final scheduler = SignatureFrameScheduler.instance;

  tearDown(() {
    scheduler.debugReset();
    ScrollBusySignal.reset();
  });

  test('顶档不高于关闭自适应时的内容需求帧率上限', () {
    final adaptive = Object();
    final fixed = Object();
    scheduler.subscribe(
      owner: adaptive,
      onFrame: (_) {},
      budgetManaged: true,
      respectAdaptiveTier: true,
      maxFpsProvider: () => 30,
    );
    scheduler.subscribe(
      owner: fixed,
      onFrame: (_) {},
      budgetManaged: true,
      respectAdaptiveTier: false,
      maxFpsProvider: () => 30,
    );
    expect(scheduler.targetFps, 60);
    expect(
      scheduler.debugEffectiveFpsFor(adaptive)!,
      lessThanOrEqualTo(scheduler.debugEffectiveFpsFor(fixed)!),
    );
    scheduler.unsubscribe(adaptive);
    scheduler.unsubscribe(fixed);
  });

  test('连续真实掉帧从 60 FPS 按 60Hz 整数分频平滑降至 30/20/15/10 FPS', () {
    expect(scheduler.targetFps, 60);
    for (var i = 0; i < 3; i++) {
      scheduler.debugRecordLoad(workMicros: 24000);
    }
    expect(scheduler.targetFps, 30);
    for (var i = 0; i < 3; i++) {
      scheduler.debugRecordLoad(workMicros: 24000);
    }
    expect(scheduler.targetFps, 20);
    for (var i = 0; i < 3; i++) {
      scheduler.debugRecordLoad(workMicros: 24000);
    }
    expect(scheduler.targetFps, 15);
    for (var i = 0; i < 3; i++) {
      scheduler.debugRecordLoad(workMicros: 24000);
    }
    expect(scheduler.targetFps, 10);
  });

  test('唤醒阻塞连击不被穿插的健康 UI 帧清零，且轻度波动不误降档', () {
    // 偶发 16ms（未超 20ms 真掉帧门槛）不触发降档。
    for (var i = 0; i < 5; i++) {
      scheduler.debugRecordLoad(workMicros: 16000);
    }
    expect(scheduler.targetFps, 60);

    // 显式派发阻塞连击不被穿插的健康 UI 帧清零。
    scheduler.debugRecordLoad(workMicros: 1000, wakeLagMicros: 15000);
    for (var i = 0; i < 5; i++) {
      scheduler.debugRecordLoad(workMicros: 5000);
    }
    scheduler.debugRecordLoad(workMicros: 1000, wakeLagMicros: 15000);
    expect(scheduler.targetFps, 60);
    scheduler.debugRecordLoad(workMicros: 1000, wakeLagMicros: 15000);
    expect(scheduler.targetFps, 30);
  });

  test('健康帧持续约 0.5 秒（30 帧）后快速升档回血', () {
    for (var i = 0; i < 12; i++) {
      scheduler.debugRecordLoad(workMicros: 25000);
    }
    expect(scheduler.targetFps, 10);

    for (var i = 0; i < 29; i++) {
      scheduler.debugRecordLoad(workMicros: 10000);
    }
    expect(scheduler.targetFps, 10);
    scheduler.debugRecordLoad(workMicros: 10000);
    expect(scheduler.targetFps, 15);
  });

  testWidgets('多订阅者每人每 tick 都推进一帧，不被摊薄', (tester) async {
    final a = Object();
    final b = Object();
    var callsA = 0;
    var callsB = 0;
    scheduler.subscribe(owner: a, onFrame: (_) => callsA++);
    scheduler.subscribe(owner: b, onFrame: (_) => callsB++);

    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 17));
    }

    expect(callsA, greaterThan(5));
    expect(callsA, callsB);

    scheduler.unsubscribe(a);
    scheduler.unsubscribe(b);
  });

  testWidgets('取消订阅后停止共享 vsync 调度', (tester) async {
    final owner = Object();
    var calls = 0;
    scheduler.subscribe(owner: owner, onFrame: (_) => calls++);
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 17));
    }
    expect(calls, greaterThan(0));

    scheduler.unsubscribe(owner);
    final stoppedAt = calls;
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 17));
    }
    expect(calls, stoppedAt);
    expect(scheduler.debugSubscriberCount, 0);
  });

  testWidgets('滚动期间冻结停表让路、停手后快速自动唤醒恢复', (tester) async {
    final owner = Object();
    var calls = 0;
    scheduler.subscribe(
      owner: owner,
      onFrame: (_) => calls++,
      freezeOnScroll: true,
      budgetManaged: true,
    );

    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 17));
    }
    final beforeScroll = calls;
    expect(beforeScroll, greaterThan(0));

    late BuildContext ctx;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox.shrink();
          },
        ),
      ),
    );
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 500,
      pixels: 10,
      viewportDimension: 400,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1.0,
    );

    ScrollBusySignal.onScrollNotification(
      ScrollStartNotification(metrics: metrics, context: ctx),
    );
    expect(ScrollBusySignal.isAnimationFrozen, isTrue);

    final atFreeze = calls;
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(calls, atFreeze, reason: '滚动冻结期间不应派发动画帧');

    ScrollBusySignal.onScrollNotification(
      ScrollEndNotification(metrics: metrics, context: ctx),
    );
    // 停手 150ms 后自动解冻并重新唤醒 vsync。
    for (var i = 0; i < 15; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(ScrollBusySignal.isAnimationFrozen, isFalse);
    expect(calls, greaterThan(atFreeze), reason: '停手解冻后应自动恢复派发');

    scheduler.unsubscribe(owner);
  });

  testWidgets('多图原位播放按阅读焦点优先且错峰轮转不饿死边缘图', (tester) async {
    final focusOwner = Object();
    final edge1 = Object();
    final edge2 = Object();
    final edge3 = Object();
    var focusCalls = 0;
    var edge1Calls = 0;
    var edge2Calls = 0;
    var edge3Calls = 0;

    scheduler.subscribe(
      owner: focusOwner,
      onFrame: (_) => focusCalls++,
      priorityProvider: () => 1.0,
      budgetManaged: true,
    );
    scheduler.subscribe(
      owner: edge1,
      onFrame: (_) => edge1Calls++,
      priorityProvider: () => 0.1,
      budgetManaged: true,
    );
    scheduler.subscribe(
      owner: edge2,
      onFrame: (_) => edge2Calls++,
      priorityProvider: () => 0.1,
      budgetManaged: true,
    );
    scheduler.subscribe(
      owner: edge3,
      onFrame: (_) => edge3Calls++,
      priorityProvider: () => 0.1,
      budgetManaged: true,
    );

    for (var i = 0; i < 45; i++) {
      await tester.pump(const Duration(milliseconds: 17));
    }

    expect(focusCalls, greaterThan(edge1Calls));
    expect(edge1Calls, greaterThan(0), reason: '边缘图不应被饿死');
    expect(edge2Calls, greaterThan(0), reason: '边缘图不应被饿死');
    expect(edge3Calls, greaterThan(0), reason: '边缘图不应被饿死');

    scheduler.unsubscribe(focusOwner);
    scheduler.unsubscribe(edge1);
    scheduler.unsubscribe(edge2);
    scheduler.unsubscribe(edge3);
  });

  testWidgets('滚动容器在中途卸载时 ScrollBusySignal 自动解冻，且混合冻结订阅不互相干扰', (
    tester,
  ) async {
    late BuildContext ctx;
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Builder(
          builder: (c) {
            ctx = c;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    final frozenOwner = Object();
    final activeOwner = Object();
    var frozenCalls = 0;
    var activeCalls = 0;

    scheduler.subscribe(
      owner: frozenOwner,
      onFrame: (_) => frozenCalls++,
      freezeOnScroll: true,
      budgetManaged: true,
    );
    scheduler.subscribe(
      owner: activeOwner,
      onFrame: (_) => activeCalls++,
      freezeOnScroll: false,
      budgetManaged: true,
    );

    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 500,
      pixels: 10,
      viewportDimension: 400,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1.0,
    );
    ScrollBusySignal.onScrollNotification(
      ScrollStartNotification(metrics: metrics, context: ctx),
    );
    expect(ScrollBusySignal.isAnimationFrozen, isTrue);

    final frozenAtStart = frozenCalls;
    final activeAtStart = activeCalls;
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 17));
    }
    expect(frozenCalls, frozenAtStart, reason: 'freezeOnScroll=true 订阅者在滚动中应冻结');
    expect(activeCalls, greaterThan(activeAtStart), reason: 'freezeOnScroll=false 订阅者在滚动中应继续推进');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 600));
    expect(ScrollBusySignal.isAnimationFrozen, isFalse);

    scheduler.unsubscribe(frozenOwner);
    scheduler.unsubscribe(activeOwner);
  });

  testWidgets('respectAdaptiveTier=false 在负载降档时保持内容满帧调度', (tester) async {
    final fixedOwner = Object();
    final adaptiveOwner = Object();
    var fixedCalls = 0;
    var adaptiveCalls = 0;

    // 连续真实掉帧降至 10 FPS。
    for (var i = 0; i < 12; i++) {
      scheduler.debugRecordLoad(workMicros: 25000);
    }
    expect(scheduler.targetFps, 10);

    scheduler.subscribe(
      owner: fixedOwner,
      onFrame: (_) => fixedCalls++,
      budgetManaged: true,
      respectAdaptiveTier: false,
    );
    scheduler.subscribe(
      owner: adaptiveOwner,
      onFrame: (_) => adaptiveCalls++,
      budgetManaged: true,
      respectAdaptiveTier: true,
    );

    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 17));
    }
    expect(fixedCalls, greaterThan(adaptiveCalls));

    scheduler.unsubscribe(fixedOwner);
    scheduler.unsubscribe(adaptiveOwner);
  });

  test('双维度整除分频：单图轻绘跑满 60 FPS（不受位置砍半），重绘平滑吸附至 30/20 FPS', () {
    final owner = Object();
    var dynamicDemandFps = 60;

    scheduler.subscribe(
      owner: owner,
      onFrame: (_) {},
      // 模拟单图在视口边缘（priority=0.2）：单图不凭空砍半，保持满帧丝滑。
      priorityProvider: () => 0.2,
      maxFpsProvider: () => dynamicDemandFps,
      budgetManaged: true,
      respectAdaptiveTier: true,
      initialCostMicros: 500,
    );

    // 轻绘制（0.5ms + 4.5ms = 5ms <= 7.5ms）：跑满 60 FPS。
    scheduler.reportPaintCost(owner, 4500);
    expect(scheduler.debugEffectiveFpsFor(owner), 60.0);

    // 内容进入静稳期，瞬时需求降为 20 FPS：精准切到 20 FPS。
    dynamicDemandFps = 20;
    expect(scheduler.debugEffectiveFpsFor(owner), 20.0);

    // 回到高运动期（60 FPS），但实测绘制变重（EMA 收敛到 ~12ms）：平滑吸附到 60Hz 整除档 30 FPS。
    dynamicDemandFps = 60;
    for (var i = 0; i < 20; i++) {
      scheduler.reportPaintCost(owner, 11500);
    }
    expect(scheduler.debugEffectiveFpsFor(owner), 30.0);

    // 进一步极重绘制（EMA 收敛到 ~22ms）：平滑吸附到 20 FPS。
    for (var i = 0; i < 25; i++) {
      scheduler.reportPaintCost(owner, 21500);
    }
    expect(scheduler.debugEffectiveFpsFor(owner), 20.0);

    scheduler.unsubscribe(owner);
  });

  test('120Hz 高刷屏自动收紧单帧派发预算并在 12ms 连续超帧触发降档', () {
    scheduler.debugRefreshRateOverride = 120.0;
    expect(scheduler.frameBudgetMicros, lessThanOrEqualTo(4600));
    expect(scheduler.targetFps, 60);

    // 120Hz 下 12ms 已超过 11ms 掉帧门槛，连续 3 帧立即降档反压（60Hz 下 12ms 不会降档）。
    for (var i = 0; i < 3; i++) {
      scheduler.debugRecordLoad(workMicros: 12000);
    }
    expect(scheduler.targetFps, 30);

    // 120Hz 健康帧回血线 <= 7.9ms：9ms 帧不得误回血。
    for (var i = 0; i < 35; i++) {
      scheduler.debugRecordLoad(workMicros: 9000);
    }
    expect(scheduler.targetFps, 30);

    for (var i = 0; i < 30; i++) {
      scheduler.debugRecordLoad(workMicros: 6000);
    }
    expect(scheduler.targetFps, 60);
  });

  testWidgets('高耗时非帧环重型矢量图同屏同帧最多只推进 1 个，防止单帧 paint 叠加', (tester) async {
    scheduler.debugRefreshRateOverride = 120.0;
    final heavyA = Object();
    final heavyB = Object();
    final logA = <int>[];
    final logB = <int>[];
    var frameIdx = 0;

    scheduler.subscribe(
      owner: heavyA,
      onFrame: (_) => logA.add(frameIdx),
      priorityProvider: () => 0.9,
      budgetManaged: true,
      initialCostMicros: 600,
    );
    scheduler.subscribe(
      owner: heavyB,
      onFrame: (_) => logB.add(frameIdx),
      priorityProvider: () => 0.9,
      budgetManaged: true,
      initialCostMicros: 600,
    );
    // 均上报为重型矢量图（单图 paint 3.2ms >= 2.2ms）。
    scheduler.reportPaintCost(heavyA, 3200);
    scheduler.reportPaintCost(heavyB, 3200);

    for (var i = 0; i < 20; i++) {
      frameIdx = i;
      await tester.pump(const Duration(milliseconds: 17));
    }

    expect(logA, isNotEmpty);
    expect(logB, isNotEmpty);
    // 两者绝不能在同一帧号内同时触发重绘。
    final overlap = logA.toSet().intersection(logB.toSet());
    expect(overlap, isEmpty, reason: '两张重型矢量签名必须在相邻帧错峰推进，禁止同帧叠加');

    scheduler.unsubscribe(heavyA);
    scheduler.unsubscribe(heavyB);
  });

  test('按活跃订阅者承载视图的刷新率选择预算与阈值，不受无关高刷副屏影响', () {
    final owner60 = Object();
    final owner120 = Object();

    // 仅 60Hz 视图有活跃订阅者：严格保持 60Hz 预算与 20ms 掉帧门槛。
    scheduler.subscribe(
      owner: owner60,
      onFrame: (_) {},
      refreshRateProvider: () => 60.0,
      budgetManaged: true,
    );
    expect(scheduler.debugActiveRefreshRateHz, 60.0);
    expect(scheduler.frameBudgetMicros, 8500);
    for (var i = 0; i < 3; i++) {
      scheduler.debugRecordLoad(workMicros: 12000);
    }
    expect(scheduler.targetFps, 60, reason: '60Hz 窗口下 12ms 不应触发降档');

    // 接入 120Hz 视图的活跃订阅者：自动收紧预算与 11ms 掉帧门槛。
    scheduler.subscribe(
      owner: owner120,
      onFrame: (_) {},
      refreshRateProvider: () => 120.0,
      budgetManaged: true,
    );
    expect(scheduler.debugActiveRefreshRateHz, 120.0);
    expect(scheduler.frameBudgetMicros, lessThanOrEqualTo(4600));
    for (var i = 0; i < 3; i++) {
      scheduler.debugRecordLoad(workMicros: 12000);
    }
    expect(scheduler.targetFps, 30, reason: '120Hz 活跃视图下 12ms 应触发降档');

    // 120Hz 视图退订后自动回落为剩余活跃视图的 60Hz。
    scheduler.unsubscribe(owner120);
    expect(scheduler.debugActiveRefreshRateHz, 60.0);

    scheduler.unsubscribe(owner60);
  });
}
