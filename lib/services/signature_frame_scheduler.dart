import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/scheduler.dart';

import '../utils/scroll_busy_signal.dart';

/// 动画 SVG 共享 vsync 自适应帧调度器（兼顾小尾巴与帖子流多图原位播放）。
///
/// 职责：
/// - **屏幕 vsync 精确同步**：使用 [Ticker] 贴合屏幕 `BeginFrame` 推进，全部档位
///   吸附为 60Hz 整数分频（`60 / 30 / 20 / 15 / 10 / 6 FPS`），彻底消除 `Timer`
///   错相导致的帧间距抖动（judder），无订阅或滚动冻结时停表零唤醒；
/// - **传统订阅者（`budgetManaged: false`）**：每到达档位节拍统一推进，由负载学习
///   在 `[60, 30, 20, 15, 10]` FPS 间平滑升降档；
/// - **多图原位播放订阅者（`budgetManaged: true`）**：
///   1. **内容需求驱动上限**：通过 `maxFpsProvider` / `preferredMaxFps` 接收按动画
///      属性与节奏推导的视觉需求帧率（`60 / 30 / 20 FPS`），支持同图分阶段瞬时切档；
///   2. **实测开销整除分频反压**：合并 `seek + paint` 真实微秒耗时，单图不凭空砍半，
///      仅当实测耗时超帧预算时向下吸附到下一整数分频档；多图同屏优先保证焦点图满帧、
///      边缘图平滑退档且错峰轮转不饿死；
///   3. **滚动冻结让路**：`freezeOnScroll: true` 时监听
///      [ScrollBusySignal.animationFrozenNotifier]，滚动中停表跳过，停手立即恢复。
class SignatureFrameScheduler {
  SignatureFrameScheduler._();

  static final instance = SignatureFrameScheduler._();

  /// 全局负载档位（均为 60Hz 屏幕刷新率整数分频）。
  static const _fpsTiers = <int>[60, 30, 20, 15, 10];

  /// 各负载档位对应的单帧派发时间预算（微秒）。
  static const _frameBudgetByTierMicros = <int>[8500, 6500, 5000, 3500, 2500];

  /// 单图内联播放主线程时间占比上限（45%：单帧 ≤ 7.5ms 跑满 60 FPS，8~15ms 稳跑 30 FPS）。
  static const double _singleItemCpuShare = 0.45;

  /// 多图同屏时共享的总主线程时间占比上限（55% 按阅读焦点优先级分配）。
  static const double _multiItemTotalCpuShare = 0.55;

  /// 60Hz 单帧间隔（微秒）与 vsync 抖动容差（避免 16.3ms 帧误判未到期，同时防止 120Hz 跑飞）。
  static const int _baseFrameMicros = 16667;
  static const int _vsyncSlackMicros = 3500;

  /// 单图重型矢量阈值（微秒）：估算单帧 seek + paint >= 2.2ms 的非帧环图，
  /// 同帧最多只推进 1 个，避免多张重型矢量签名在单帧叠加把 build/raster 顶爆。
  static const double _heavyItemCostMicros = 2200.0;

  /// 真实掉帧连续 3 次降一档；健康帧连续 30 帧快速回血。
  static const _pressureThreshold = 3;
  static const _healthyThreshold = 30;

  @visibleForTesting
  double? debugRefreshRateOverride;

  final Map<Object, _FrameSubscription> _subscribers = {};
  final Stopwatch _wallClock = Stopwatch()..start();

  Ticker? _ticker;
  bool _dispatching = false;
  bool _timingsAttached = false;
  bool _scrollFreezeAttached = false;
  int _tierIndex = 0;
  int _pressureStreak = 0;
  int _wakeLagStreak = 0;
  int _healthyStreak = 0;
  int _lastTickerElapsedMicros = 0;
  int _logicalMicros = 0;
  int _frozenAtWallMicros = 0;
  int _roundRobinCursor = 0;
  int _nextSubscriptionId = 0;

  /// 解析当前活跃播放器所在视图的刷新率（Hz）：
  /// 1. 优先读取活跃订阅者通过 [refreshRateProvider] 上报的 `FlutterView.display.refreshRate`
  ///    （多视图并发活跃时取最高者，确保高刷窗口不掉帧；单窗口在 60Hz 屏时不受无关 120Hz 副屏干扰）；
  /// 2. 若无订阅者提供视图回调，仅回退到主隐式视图 `implicitView?.display.refreshRate`（不遍历全部外接屏）。
  double get _displayRefreshHz {
    final override = debugRefreshRateOverride;
    if (override != null && override.isFinite && override >= 60.0) {
      return override.clamp(60.0, 240.0);
    }
    var activeBest = 0.0;
    final frozen = ScrollBusySignal.isAnimationFrozen;
    for (final sub in _subscribers.values) {
      if (frozen && sub.freezeOnScroll) continue;
      final provider = sub.refreshRateProvider;
      if (provider == null) continue;
      try {
        final hz = provider();
        if (hz != null && hz.isFinite && hz > activeBest) {
          activeBest = hz;
        }
      } catch (_) {}
    }
    if (activeBest >= 55.0) {
      return activeBest.clamp(60.0, 240.0);
    }
    try {
      final viewHz =
          ui.PlatformDispatcher.instance.implicitView?.display.refreshRate;
      if (viewHz != null && viewHz.isFinite && viewHz >= 55.0) {
        return viewHz.clamp(60.0, 240.0);
      }
    } catch (_) {}
    return 60.0;
  }

  @visibleForTesting
  double get debugActiveRefreshRateHz => _displayRefreshHz;

  /// 当前设备单帧周期（微秒）：60Hz≈16667、90Hz≈11111、120Hz≈8333。
  int get _displayFramePeriodMicros =>
      (Duration.microsecondsPerSecond / _displayRefreshHz).round();

  /// 真实掉帧判定门槛（微秒）：60Hz 维持 20ms，120Hz 自动收紧至 11ms 以便及时反压。
  int get _expensiveFrameThresholdMicros {
    final hz = _displayRefreshHz;
    if (hz <= 65.0) return 20000;
    return math.max(11000, (_displayFramePeriodMicros * 1.32).round());
  }

  /// 健康帧回血判定门槛（微秒）：60Hz 维持 14ms，120Hz 自动收紧至 ~7.9ms。
  int get _healthyFrameThresholdMicros {
    final hz = _displayRefreshHz;
    if (hz <= 65.0) return 14000;
    return math.min(14000, (_displayFramePeriodMicros * 0.95).round());
  }

  int get targetFps => _fpsTiers[_tierIndex];

  /// 滚动时固定使用最低档；滚动结束后恢复到负载学习得到的档位。
  int get effectiveFps => ScrollBusySignal.isBusy ? _fpsTiers.last : targetFps;

  /// 当前负载档位与刷新率下的单帧时间预算（微秒）：
  /// 60Hz 沿用原预算，120Hz 自动收紧至 <= 4.5ms 以给系统合成与 GPU 留足余量。
  int get frameBudgetMicros {
    final base = _frameBudgetByTierMicros[_tierIndex];
    if (_displayRefreshHz <= 65.0) return base;
    final scaledCap = math.max(2500, (_displayFramePeriodMicros * 0.54).round());
    return math.min(base, scaledCap);
  }

  int get debugSubscriberCount => _subscribers.length;

  /// 将任意计算帧率向下吸附为 60Hz 整数分频档，消除非整除帧率带来的画面顿挫。
  static double snapToVsyncFps(double fps) {
    if (fps >= 55.0) return 60.0;
    if (fps >= 28.0) return 30.0;
    if (fps >= 18.0) return 20.0;
    if (fps >= 14.0) return 15.0;
    if (fps >= 9.5) return 10.0;
    return 6.0;
  }

  void subscribe({
    required Object owner,
    required void Function(int nowMicros) onFrame,
    double Function()? priorityProvider,
    int Function()? maxFpsProvider,
    double? Function()? refreshRateProvider,
    bool freezeOnScroll = false,
    bool budgetManaged = false,
    bool respectAdaptiveTier = true,
    int? preferredMaxFps,
    int? initialCostMicros,
  }) {
    final existing = _subscribers[owner];
    final id = existing?.id ?? _nextSubscriptionId++;
    final sub = _FrameSubscription(
      id: id,
      owner: owner,
      onFrame: onFrame,
      priorityProvider: priorityProvider,
      maxFpsProvider: maxFpsProvider,
      refreshRateProvider: refreshRateProvider,
      freezeOnScroll: freezeOnScroll,
      budgetManaged: budgetManaged,
      respectAdaptiveTier: respectAdaptiveTier,
      preferredMaxFps: preferredMaxFps,
      emaCostMicros:
          existing?.emaCostMicros ?? (initialCostMicros ?? 600).toDouble(),
      emaPaintMicros: existing?.emaPaintMicros ?? 0.0,
      hasPaintSample: existing?.hasPaintSample ?? false,
      // 为 budgetManaged 赋予初始时间戳（并按奇偶交错 1 帧相位防首帧共振）：
      // 避免首次被预算/限流跳过后 lastTickMicros 长期为 null 导致 overdueRatio 锁死在 1.0 被饿死。
      lastTickMicros: budgetManaged
          ? (existing?.lastTickMicros ??
                (_logicalMicros -
                    ((_subscribers.length % 2 == 0) ? _baseFrameMicros : 0)))
          : existing?.lastTickMicros,
    );
    _subscribers[owner] = sub;
    _attachObservers();
    _syncTickerState();
  }

  /// 上报单个动画订阅者一次真实 `CustomPainter.paint()` 耗时（微秒）。
  ///
  /// 与调度派发侧的 `seek` 耗时合并后共同驱动整除分频反压。
  void reportPaintCost(Object owner, int paintMicros) {
    final sub = _subscribers[owner];
    if (sub == null) return;
    final clamped = paintMicros.clamp(50, 100000).toDouble();
    if (!sub.hasPaintSample) {
      sub.emaPaintMicros = clamped;
      sub.hasPaintSample = true;
    } else {
      sub.emaPaintMicros = sub.emaPaintMicros * 0.7 + clamped * 0.3;
    }
  }

  void unsubscribe(Object owner) {
    if (_subscribers.remove(owner) == null) return;
    if (_subscribers.isEmpty) {
      _stopTicker();
      _detachObservers();
    } else if (!_dispatching) {
      _syncTickerState();
    }
  }

  void _attachObservers() {
    if (!_timingsAttached) {
      _timingsAttached = true;
      SchedulerBinding.instance.addTimingsCallback(_onFrameTimings);
    }
    if (!_scrollFreezeAttached) {
      _scrollFreezeAttached = true;
      ScrollBusySignal.animationFrozenNotifier.addListener(
        _onScrollFreezeChanged,
      );
    }
  }

  void _detachObservers() {
    if (_timingsAttached) {
      _timingsAttached = false;
      SchedulerBinding.instance.removeTimingsCallback(_onFrameTimings);
    }
    if (_scrollFreezeAttached) {
      _scrollFreezeAttached = false;
      ScrollBusySignal.animationFrozenNotifier.removeListener(
        _onScrollFreezeChanged,
      );
    }
  }

  void _stopTicker() {
    _ticker?.stop();
    _lastTickerElapsedMicros = 0;
  }

  void _syncTickerState() {
    if (_subscribers.isEmpty || _allSubscribersFrozen()) {
      _stopTicker();
      return;
    }
    _ticker ??= Ticker(_onVsyncTick, debugLabel: 'SignatureFrameScheduler');
    if (!_ticker!.isActive) {
      _lastTickerElapsedMicros = 0;
      _ticker!.start();
    }
  }

  void _onScrollFreezeChanged() {
    if (_subscribers.isEmpty) return;
    if (ScrollBusySignal.isAnimationFrozen) {
      _frozenAtWallMicros = _wallClock.elapsedMicroseconds;
      if (_allSubscribersFrozen()) {
        _stopTicker();
      }
      return;
    }
    // 停手解冻：补齐冻结期间流逝的逻辑时钟并立刻恢复 vsync 驱动。
    final wallSinceFreeze = _frozenAtWallMicros > 0
        ? math.max(0, _wallClock.elapsedMicroseconds - _frozenAtWallMicros)
        : 0;
    _frozenAtWallMicros = 0;
    _logicalMicros += math.max(wallSinceFreeze, _baseFrameMicros * 2);
    if (!_dispatching) {
      _syncTickerState();
    }
  }

  bool _allSubscribersFrozen() {
    if (!ScrollBusySignal.isAnimationFrozen) return false;
    for (final sub in _subscribers.values) {
      if (!sub.freezeOnScroll) return false;
    }
    return true;
  }

  double _resolveContentMaxFps(_FrameSubscription sub) {
    int? requested;
    final provider = sub.maxFpsProvider;
    if (provider != null) {
      try {
        requested = provider();
      } catch (_) {
        requested = null;
      }
    }
    requested ??= sub.preferredMaxFps;
    if (requested == null || requested <= 0) {
      return _fpsTiers.first.toDouble();
    }
    return snapToVsyncFps(
      requested.toDouble().clamp(6.0, _fpsTiers.first.toDouble()),
    );
  }

  double _desiredFpsFor(
    _FrameSubscription sub,
    double priority, {
    required int activeManagedCount,
  }) {
    if (!sub.budgetManaged) {
      return effectiveFps.toDouble();
    }
    final contentMax = _resolveContentMaxFps(sub);

    // 关闭自适应时按内容需求跑满（最高 60 FPS），保证「开启自适应永远 <= 关闭自适应」。
    if (!sub.respectAdaptiveTier) {
      return contentMax;
    }

    final clampedPriority = priority.clamp(0.0, 1.0);
    final tierCap = targetFps.toDouble();

    // 真实单帧总耗时（seek + paint）：
    // - 单图不乘位置惩罚，按 45% 主线程预算反压（<= 7.5ms 跑满 60 FPS，8~15ms 稳跑 30 FPS）；
    // - 多图同屏按焦点倾斜分配 55% 总预算，焦点图保高帧，边缘图平滑退档。
    final totalCostMicros = math.max(
      400.0,
      sub.emaCostMicros + sub.emaPaintMicros,
    );
    final double effectiveShare;
    final double focusScale;
    if (activeManagedCount <= 1) {
      effectiveShare = _singleItemCpuShare;
      focusScale = 1.0;
    } else {
      effectiveShare =
          (_multiItemTotalCpuShare *
                  (0.45 + 0.55 * clampedPriority) /
                  activeManagedCount)
              .clamp(0.08, _singleItemCpuShare);
      // 视口中心焦点图（priority >= 0.75）不降档，边缘图平滑退到 50%~100%。
      focusScale = clampedPriority >= 0.75
          ? 1.0
          : (0.5 + 0.5 * (clampedPriority / 0.75));
    }

    final costCap =
        (effectiveShare * Duration.microsecondsPerSecond / totalCostMicros)
            .clamp(6.0, _fpsTiers.first.toDouble());
    final rawFps =
        math.min(contentMax, math.min(tierCap, costCap)) * focusScale;
    return snapToVsyncFps(rawFps);
  }

  int _intervalMicrosFor(
    _FrameSubscription sub,
    double priority, {
    required int activeManagedCount,
  }) {
    final fps = _desiredFpsFor(
      sub,
      priority,
      activeManagedCount: activeManagedCount,
    );
    return (Duration.microsecondsPerSecond / fps).round();
  }

  double _safePriority(_FrameSubscription sub) {
    final provider = sub.priorityProvider;
    if (provider == null) return 1.0;
    try {
      return provider().clamp(0.0, 1.0);
    } catch (_) {
      return 0.5;
    }
  }

  void _onVsyncTick(Duration elapsed) {
    if (_subscribers.isEmpty) {
      _stopTicker();
      return;
    }
    final elapsedMicros = elapsed.inMicroseconds;
    final deltaMicros = _lastTickerElapsedMicros == 0
        ? math.max(_baseFrameMicros, elapsedMicros)
        : math.max(0, elapsedMicros - _lastTickerElapsedMicros);
    _lastTickerElapsedMicros = elapsedMicros;
    _logicalMicros += deltaMicros;
    final logicalNow = _logicalMicros;
    final frozen = ScrollBusySignal.isAnimationFrozen;

    final dispatchWatch = Stopwatch()..start();
    _dispatching = true;
    var ranAny = false;
    try {
      final snapshot = _subscribers.values.toList(growable: false);
      final legacySubs = <_FrameSubscription>[];
      final dueManaged = <(_FrameSubscription, double, double)>[];
      final activeManagedTotal = snapshot
          .where((s) => s.budgetManaged && !(frozen && s.freezeOnScroll))
          .length;
      final legacyIntervalMicros =
          (Duration.microsecondsPerSecond / effectiveFps).round();

      for (final sub in snapshot) {
        if (frozen && sub.freezeOnScroll) continue;
        if (!sub.budgetManaged) {
          final lastTick = sub.lastTickMicros;
          if (lastTick == null ||
              logicalNow - lastTick >=
                  legacyIntervalMicros - _vsyncSlackMicros) {
            legacySubs.add(sub);
          }
          continue;
        }
        final priority = _safePriority(sub);
        final interval = _intervalMicrosFor(
          sub,
          priority,
          activeManagedCount: math.max(1, activeManagedTotal),
        );
        final lastTick = sub.lastTickMicros;
        final elapsedSinceLast = lastTick == null
            ? interval
            : (logicalNow - lastTick);
        if (elapsedSinceLast >= interval - _vsyncSlackMicros) {
          final overdueRatio = (elapsedSinceLast / math.max(1, interval)).clamp(
            0.0,
            8.0,
          );
          dueManaged.add((sub, priority, overdueRatio));
        }
      }

      // 1. 先执行传统订阅者（同一节拍全员推进，保持既有契约）。
      for (final sub in legacySubs) {
        if (!_subscribers.containsKey(sub.owner)) continue;
        sub.lastTickMicros = logicalNow;
        sub.onFrame(logicalNow);
        ranAny = true;
      }

      // 2. 帧预算 + 阅读焦点优先 + 错峰轮转执行多图原位订阅者。
      if (dueManaged.isNotEmpty) {
        final cursor = _roundRobinCursor++;
        dueManaged.sort((a, b) {
          final scoreA = a.$2 * 2.0 + a.$3;
          final scoreB = b.$2 * 2.0 + b.$3;
          final cmp = scoreB.compareTo(scoreA);
          if (cmp != 0) return cmp;
          final turnA = (a.$1.id - cursor) % 4096;
          final turnB = (b.$1.id - cursor) % 4096;
          return turnA.compareTo(turnB);
        });

        final budget = frameBudgetMicros;
        // 多图（>= 3）同时到期时错峰分散到相邻 vsync，单图/双图不人为限流。
        final staggerCap = activeManagedTotal >= 3
            ? math.max(2, (activeManagedTotal + 1) ~/ 2)
            : dueManaged.length;

        var executedManaged = 0;
        var executedHeavy = 0;
        for (final (sub, _, _) in dueManaged) {
          if (!_subscribers.containsKey(sub.owner)) continue;
          final spentSoFar = dispatchWatch.elapsedMicroseconds;
          final estTotalCost = sub.emaCostMicros + sub.emaPaintMicros;
          final isHeavy = estTotalCost >= _heavyItemCostMicros;
          if (executedManaged > 0 &&
              (executedManaged >= staggerCap ||
                  (isHeavy && executedHeavy >= 1) ||
                  spentSoFar >= budget ||
                  spentSoFar + estTotalCost > budget * 1.25)) {
            break;
          }

          final itemStart = dispatchWatch.elapsedMicroseconds;
          sub.lastTickMicros = logicalNow;
          sub.onFrame(logicalNow);
          final itemCost = (dispatchWatch.elapsedMicroseconds - itemStart)
              .clamp(50, 50000);
          sub.emaCostMicros = sub.emaCostMicros * 0.7 + itemCost * 0.3;
          executedManaged++;
          if (isHeavy || itemCost >= _heavyItemCostMicros) {
            executedHeavy++;
          }
          ranAny = true;
        }
      }
    } finally {
      dispatchWatch.stop();
      _dispatching = false;
      if (ranAny) {
        _recordLoad(workMicros: dispatchWatch.elapsedMicroseconds);
      }
      _syncTickerState();
    }
  }

  void _onFrameTimings(List<FrameTiming> timings) {
    for (final timing in timings) {
      _recordLoad(
        workMicros:
            timing.buildDuration.inMicroseconds +
            timing.rasterDuration.inMicroseconds,
      );
    }
  }

  /// [wakeLagMicros] 仅用于显式传入的派发阻塞样本（常规 UI 帧样本传 null）。
  void _recordLoad({required int workMicros, int? wakeLagMicros}) {
    if (wakeLagMicros != null) {
      if (wakeLagMicros >= 12000) {
        _healthyStreak = 0;
        _wakeLagStreak++;
        if (_wakeLagStreak >= _pressureThreshold &&
            _tierIndex < _fpsTiers.length - 1) {
          _wakeLagStreak = 0;
          _tierIndex++;
          return;
        }
      } else {
        _wakeLagStreak = 0;
      }
    }

    // 按当前设备刷新率推导真实掉帧与健康回血门槛（60Hz: 20ms/14ms，120Hz: 11ms/7.9ms）。
    final expensive = workMicros >= _expensiveFrameThresholdMicros;
    if (expensive) {
      _healthyStreak = 0;
      _pressureStreak++;
      if (_pressureStreak >= _pressureThreshold &&
          _tierIndex < _fpsTiers.length - 1) {
        _pressureStreak = 0;
        _tierIndex++;
      }
      return;
    }

    _pressureStreak = 0;
    if (workMicros <= _healthyFrameThresholdMicros &&
        (wakeLagMicros == null || wakeLagMicros < 4000) &&
        _tierIndex > 0) {
      _healthyStreak++;
      if (_healthyStreak >= _healthyThreshold) {
        _healthyStreak = 0;
        _tierIndex--;
      }
    } else {
      _healthyStreak = 0;
    }
  }

  /// 单元测试使用：喂入确定性负载样本。
  /// [wakeLagMicros] 非 null 表示派发阻塞样本，null 表示 UI 帧样本。
  void debugRecordLoad({required int workMicros, int? wakeLagMicros}) {
    _recordLoad(workMicros: workMicros, wakeLagMicros: wakeLagMicros);
  }

  /// 单元测试使用：查询指定订阅者当前经双维度折算后的有效目标帧率。
  double? debugEffectiveFpsFor(Object owner) {
    final sub = _subscribers[owner];
    if (sub == null) return null;
    final activeManagedCount = _subscribers.values
        .where(
          (s) =>
              s.budgetManaged &&
              (!s.freezeOnScroll || !ScrollBusySignal.isAnimationFrozen),
        )
        .length;
    return _desiredFpsFor(
      sub,
      _safePriority(sub),
      activeManagedCount: math.max(1, activeManagedCount),
    );
  }

  /// 单元测试使用：清理单例状态。
  void debugReset() {
    debugRefreshRateOverride = null;
    _ticker?.dispose();
    _ticker = null;
    _subscribers.clear();
    _dispatching = false;
    _detachObservers();
    _tierIndex = 0;
    _pressureStreak = 0;
    _wakeLagStreak = 0;
    _healthyStreak = 0;
    _lastTickerElapsedMicros = 0;
    _logicalMicros = 0;
    _frozenAtWallMicros = 0;
    _roundRobinCursor = 0;
    _nextSubscriptionId = 0;
  }
}

class _FrameSubscription {
  _FrameSubscription({
    required this.id,
    required this.owner,
    required this.onFrame,
    required this.priorityProvider,
    required this.maxFpsProvider,
    required this.refreshRateProvider,
    required this.freezeOnScroll,
    required this.budgetManaged,
    required this.respectAdaptiveTier,
    required this.preferredMaxFps,
    required this.emaCostMicros,
    required this.emaPaintMicros,
    required this.hasPaintSample,
    required this.lastTickMicros,
  });

  final int id;
  final Object owner;
  final void Function(int nowMicros) onFrame;
  final double Function()? priorityProvider;
  final int Function()? maxFpsProvider;
  final double? Function()? refreshRateProvider;
  final bool freezeOnScroll;
  final bool budgetManaged;
  final bool respectAdaptiveTier;
  final int? preferredMaxFps;
  double emaCostMicros;
  double emaPaintMicros;
  bool hasPaintSample;
  int? lastTickMicros;
}
