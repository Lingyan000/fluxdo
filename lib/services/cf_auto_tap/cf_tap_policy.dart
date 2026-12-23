import 'dart:math' as math;

import 'package:flutter/foundation.dart';

/// 验证页「替用户点 Turnstile 勾选框」的规则（纯函数，便于单测）。
///
/// - 只在 Turnstile 明确要人工操作（`interactiveBegin` / `interactiveTimeout`）后点；
/// - 点下去要看到效果（Turnstile 上报 `interactiveEnd`）才算数，没效果有限次重试；
/// - 点击进行中、以及点中后 [clearanceWait] 内，不按「需要人工操作」升级展示、
///   不超时放弃；
/// - 点不成（定位不到 / 送不进去 / 一直没反馈）就按原来的方式把勾选框交给用户。
class CfTapPolicy {
  const CfTapPolicy._();

  /// 定位或原生点击的单次回调上限。超时后不重试，避免重复操作。
  static const platformTimeout = Duration(seconds: 2);

  /// 点下去后等 Turnstile 反馈（`interactiveEnd`）的窗口
  static const effectWindow = Duration(milliseconds: 1800);

  /// 手动和自动勾选后检查本轮新 Cookie 的时限，跳转不重新计时。
  /// 到期后仅在原页上将自动勾选转为手动，已跳转则继续等回源。
  ///
  /// 实测点中后 1～2 s 拿到 clearance（2026-12，Android 模拟器，linux.do 真实挑战）。
  static const clearanceWait = Duration(seconds: 5);

  /// 点中后每隔这么久读一次验证页里的 cf_clearance
  static const clearancePollInterval = Duration(milliseconds: 300);

  /// 定位不到（DOM 遮罩刚撤 / 控件还没渲染出来）时的重试
  static const locateAttempts = 12;
  static const locateRetryDelay = Duration(milliseconds: 100);

  /// 勾选框出现后模拟人类视觉反应的等待区间（避免瞬时点击触发风控）
  static const reactionDelayMin = Duration(milliseconds: 420);
  static const reactionDelayMax = Duration(milliseconds: 850);

  @visibleForTesting
  static Duration? debugReactionDelayOverride;

  /// 点了没效果，隔这么久再点
  static const retryDelay = Duration(milliseconds: 600);

  /// 同一回合（一次「要人工操作」信号）最多点几次
  static const maxAttemptsPerRound = 2;

  /// 同一文档最多点几次（`interactiveTimeout` 会开新回合，这里兜住总数）
  static const maxAttemptsPerDocument = 2;

  /// 同一个验证页（含点中后 Cloudflare 重发挑战换的新文档）最多点几次。
  ///
  /// 点中、提交后 Cloudflare 不认会重发一轮挑战；结合 [maxEffectivePerPage]，
  /// 一旦已经点中提交过但被重发挑战，立即交回用户手动处理，避免连续重击把
  /// Cloudflare 打进「陷入循环？」。
  static const maxAttemptsPerPage = 2;

  /// 同一个验证页最多自动点中（收到 `interactiveEnd`）几次。
  /// 点中 1 次后若仍未回跳而被 CF 重发挑战，不再继续自动点按。
  static const maxEffectivePerPage = 1;

  /// 勾选框位置（定位脚本按这几个数算点击点）：标准控件宽 ≥ [checkboxMinWidth]、
  /// 高 ≤ [checkboxMaxHeight]，勾选框在左侧 [checkboxLeft] 处（窄一点按
  /// [checkboxLeftRatio] 缩），竖直居中。别的尺寸布局不确定，不点。
  static const checkboxMinWidth = 200.0;
  static const checkboxMaxHeight = 120.0;
  static const checkboxLeft = 32.0;
  static const checkboxLeftRatio = 0.12;

  /// closed shadow root 宿主 div 兜底的最小高度（过滤细条布局占位 div）
  static const shadowHostMinHeight = 40.0;

  /// 勾选框中心允许的随机点击微偏移半径（CSS 像素）
  static const checkboxJitter = 3.5;

  /// 本回合首次点击前的随机人类反应延迟
  static Duration reactionDelay(math.Random random) {
    final override = debugReactionDelayOverride;
    if (override != null) return override;
    final minMs = reactionDelayMin.inMilliseconds;
    final spanMs = reactionDelayMax.inMilliseconds - minMs;
    return Duration(milliseconds: minMs + random.nextInt(spanMs + 1));
  }

  /// 本页当前状态下该不该替用户点
  static bool shouldAttempt({
    required bool enabled,
    required bool interactiveSignaled,
    required bool done,
  }) => enabled && interactiveSignaled && !done;

  /// 本回合 / 本文档 / 本验证页还有没有点击余额
  static bool hasBudget({
    required int roundAttempts,
    required int documentAttempts,
    int pageAttempts = 0,
    int pageEffectiveCount = 0,
  }) =>
      roundAttempts < maxAttemptsPerRound &&
      documentAttempts < maxAttemptsPerDocument &&
      pageAttempts < maxAttemptsPerPage &&
      pageEffectiveCount < maxEffectivePerPage;

  /// 控件内勾选框的偏移；不是标准尺寸返回 null（不点）
  static ({double dx, double dy})? checkboxOffset(double width, double height) {
    if (width >= checkboxMinWidth &&
        height > 0 &&
        height <= checkboxMaxHeight) {
      return (
        dx: math.min(checkboxLeft, width * checkboxLeftRatio),
        dy: height / 2,
      );
    }
    return null;
  }
}
