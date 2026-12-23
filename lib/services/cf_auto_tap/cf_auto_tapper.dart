import 'dart:async';
import 'dart:math' as math;

import 'cf_tap_policy.dart';

/// 定位脚本的结果：要么是能点的点（视口归一化坐标），要么是点不了的原因。
class CfTapLocation {
  const CfTapLocation.point({
    required double this.nx,
    required double this.ny,
    required this.source,
  }) : reason = null;

  const CfTapLocation.unavailable(String this.reason)
    : nx = null,
      ny = null,
      source = null;

  final double? nx;
  final double? ny;
  final String? source;

  /// `masked`（被验证页自己的 DOM 遮罩盖着）/ `occluded`（被别的元素挡着）/
  /// `not_found` / `not_challenge` / `odd_size` / `out_of_viewport` 等
  final String? reason;

  bool get found => reason == null;
}

/// 原生端送出点按的结果。`ok` 只代表按下与抬起都送进了目标 WebView，
/// 点没点中要看 Turnstile 的反馈。
class CfTapDispatch {
  const CfTapDispatch.ok() : ok = true, reason = null;
  const CfTapDispatch.failed(String this.reason) : ok = false;

  final bool ok;
  final String? reason;
}

enum CfTapOutcome {
  /// 点下去后 Turnstile 上报了 `interactiveEnd`
  effective,

  /// 点了，额度内一直没反馈
  noEffect,

  /// 定位不到能点的勾选框（没消耗额度）
  notLocated,

  /// 原生端没能把点按送进目标 WebView（不重试）
  dispatchFailed,

  /// 条件不满足 / 额度用完 / 文档已换 / 本回合已结束
  skipped,
}

/// 验证页替用户点 Turnstile 勾选框的流程：定位 → 送出点按 → 等反馈 → 有限重试。
///
/// 页面只负责把事件转进来（[newDocument] / [newRound] / [interactionEnded]）
/// 并在合适的时机调 [run]；何时能点由 [canTap] 决定（见 [CfTapPolicy.shouldAttempt]）。
/// 定位与点按由调用方传入，便于单测。
class CfAutoTapper {
  CfAutoTapper({
    required this._locate,
    required this._dispatch,
    required this._canTap,
    this._prepareRound,
    void Function(String message)? log,
    Future<void> Function(Duration duration)? delay,
    DateTime Function()? clock,
    math.Random? random,
  }) : _log = log ?? _noLog,
       _delay = delay ?? Future<void>.delayed,
       _clock = clock ?? DateTime.now,
       _random = random ?? math.Random();

  final Future<CfTapLocation> Function() _locate;
  final Future<CfTapDispatch> Function(double nx, double ny) _dispatch;
  final bool Function() _canTap;
  final Future<bool> Function()? _prepareRound;
  final void Function(String message) _log;
  final Future<void> Function(Duration duration) _delay;
  final DateTime Function() _clock;
  final math.Random _random;

  static void _noLog(String _) {}

  int _roundId = 0;
  int _roundAttempts = 0;
  int _documentAttempts = 0;

  /// 整个验证页点过几次，换文档也不清零（见 [CfTapPolicy.maxAttemptsPerPage]）
  int _pageAttempts = 0;

  /// 整个验证页已经点中提交过几次（收到 `interactiveEnd`），换文档不清零
  int _pageEffectiveCount = 0;
  bool _roundEnded = false;
  Completer<void>? _effect;
  Future<CfTapOutcome>? _inFlight;
  Future<CfTapDispatch>? _pendingDispatch;
  DateTime? _effectiveAt;

  int get documentAttempts => _documentAttempts;

  /// 正在定位 / 点击 / 等反馈
  bool get running => _inFlight != null;

  /// 本文档最近一次点中的时刻（换文档清空）
  DateTime? get effectiveAt => _effectiveAt;

  /// 换文档才重置文档额度，整页额度始终保留。
  void newDocument() {
    newRound();
    _documentAttempts = 0;
    _effectiveAt = null;
  }

  /// 作废本回合，不把取消当作点击反馈。已送出的原生点按仍须等它返回。
  void cancelRound() {
    _roundId++;
    _inFlight = null;
    _roundEnded = true;
    _completeEffect();
    _effect = null;
  }

  /// 开新回合，作废同一文档内迟到的点按回调。
  void newRound() {
    cancelRound();
    _roundAttempts = 0;
    _roundEnded = false;
  }

  /// Turnstile 上报 `interactiveEnd`：勾选框被点了（我们或用户），本回合不再点
  void interactionEnded() {
    _roundEnded = true;
    _completeEffect();
  }

  void _completeEffect() {
    final effect = _effect;
    if (effect != null && !effect.isCompleted) effect.complete();
  }

  /// 只在同一回合内共享流程，旧回调不能清掉新任务。
  Future<CfTapOutcome> run() {
    final round = _roundId;
    return _inFlight ??= _run(round).whenComplete(() {
      if (round == _roundId) _inFlight = null;
    });
  }

  Future<CfTapOutcome> _run(int round) async {
    final startedAt = _clock();
    bool alive() => round == _roundId && !_roundEnded && _canTap();
    bool hasBudget() => CfTapPolicy.hasBudget(
      roundAttempts: _roundAttempts,
      documentAttempts: _documentAttempts,
      pageAttempts: _pageAttempts,
      pageEffectiveCount: _pageEffectiveCount,
    );

    // 定位可以作废，已经发出的原生点按要等抬手。沿用它原来的超时，
    // 超时仍无法确认是否结束时交给用户，避免在同一个 WebView 上重复点按。
    final pending = _pendingDispatch;
    if (pending != null) {
      await pending;
      if (_pendingDispatch != null) return CfTapOutcome.skipped;
    }
    if (!alive() || !hasBudget()) return CfTapOutcome.skipped;
    final prepare = _prepareRound;
    if (prepare != null && !await prepare()) return CfTapOutcome.skipped;

    int? deliveredAttempt;
    while (alive() && hasBudget()) {
      // 本回合首次定位前先等待模拟人类视觉反应时间，既避免刚出框就瞬时点按，
      // 也让页面布局撑开稳定后再取坐标。等待期间允许被交互结束或换页中止。
      if (_roundAttempts == 0) {
        final reaction = CfTapPolicy.reactionDelay(_random);
        if (reaction > Duration.zero) {
          await _delay(reaction);
          if (!alive()) break;
        }
      }

      final location = await _locateWithRetry(alive);
      if (location == null || !alive()) break;
      if (!location.found) {
        _log('[VERIFY][TAP] 没有可点的勾选框: ${location.reason}');
        return CfTapOutcome.notLocated;
      }

      final effect = _effect = Completer<void>();
      _roundAttempts++;
      _documentAttempts++;
      _pageAttempts++;
      final attempt = _documentAttempts;
      // 超时只结束等待。平台真正返回后才允许下一次点按。
      final dispatch = _dispatch(location.nx!, location.ny!)
          .whenComplete(() => _pendingDispatch = null)
          .timeout(
            CfTapPolicy.platformTimeout,
            onTimeout: () => const CfTapDispatch.failed('timeout'),
          );
      _pendingDispatch = dispatch;
      final result = await dispatch;
      if (round != _roundId) return CfTapOutcome.skipped;
      if (!result.ok) {
        _log('[VERIFY][TAP] #$attempt 送出点按失败: ${result.reason}');
        return CfTapOutcome.dispatchFailed;
      }
      deliveredAttempt = attempt;
      _log(
        '[VERIFY][TAP] #$attempt 已送出点按 (${location.source}, '
        '${location.nx!.toStringAsFixed(3)}, ${location.ny!.toStringAsFixed(3)}, '
        '+${_clock().difference(startedAt).inMilliseconds}ms)',
      );

      Future<void> waitForFeedback(Duration duration) =>
          Future.any<void>([effect.future, _delay(duration)]);
      await waitForFeedback(CfTapPolicy.effectWindow);
      if (!alive()) break;
      _log('[VERIFY][TAP] #$attempt 没等到 Turnstile 响应');
      if (!hasBudget()) return CfTapOutcome.noEffect;
      await waitForFeedback(CfTapPolicy.retryDelay);
    }

    // 反馈也可能在重试间隔或重新定位时到达。首次定位时还没点过，不能算点中。
    if (round != _roundId ||
        !_roundEnded ||
        _roundAttempts == 0 ||
        deliveredAttempt == null) {
      return CfTapOutcome.skipped;
    }
    _effectiveAt = _clock();
    _pageEffectiveCount++;
    _log('[VERIFY][TAP] #$deliveredAttempt Turnstile 已响应');
    return CfTapOutcome.effective;
  }

  /// 定位不到时隔一会儿再试（遮罩刚揭开 / widget 刚渲染）；条件失效返回 null
  Future<CfTapLocation?> _locateWithRetry(bool Function() alive) async {
    CfTapLocation? last;
    final misses = <String>[];
    for (var i = 0; i < CfTapPolicy.locateAttempts; i++) {
      if (i > 0) {
        final effect = _effect;
        await (effect == null
            ? _delay(CfTapPolicy.locateRetryDelay)
            : Future.any<void>([
                effect.future,
                _delay(CfTapPolicy.locateRetryDelay),
              ]));
      }
      if (!alive()) return null;
      try {
        last = await _locate().timeout(CfTapPolicy.platformTimeout);
      } on TimeoutException {
        return const CfTapLocation.unavailable('timeout');
      }
      if (!alive()) return null;
      if (last.found) {
        if (misses.isNotEmpty) {
          _log('[VERIFY][TAP] 定位重试 ${misses.length} 次: ${misses.join(',')}');
        }
        return last;
      }
      misses.add(last.reason ?? '?');
    }
    return last;
  }
}
