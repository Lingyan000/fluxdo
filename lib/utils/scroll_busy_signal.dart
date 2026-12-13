import 'dart:async';

import 'package:flutter/widgets.dart';

/// 全局滚动繁忙信号:近期是否有列表在滚动。
///
/// 由 app 根部的 NotificationListener 喂入(见 main.dart 的
/// MaterialApp.builder),后台维护类任务动手前查询让路 —— 典型是
/// cf_clearance 的 WebView cookie 兜底轮询:一趟平台主线程 IPC,与
/// vsync 分发/触摸事件同线程,滚动中执行会直接顶出掉帧(诊断时间轴
/// "[STALL] 平台主线程阻塞"的来源之一)。周期任务跳过本轮即可,
/// 下一轮自然补上;不适用于用户正在等结果的前台请求。
class ScrollBusySignal {
  ScrollBusySignal._();

  static DateTime _lastScrollAt = DateTime.fromMillisecondsSinceEpoch(0);
  static final Set<BuildContext> _activeScrollContexts = {};

  /// 滚动静默判定窗口:最后一次滚动通知后 1s 内视为繁忙
  /// (覆盖惯性滚动的整个衰减尾巴)
  static const _busyWindow = Duration(seconds: 1);

  /// 动画停手恢复窗口:滚动结束后短防抖再解冻动画，兼顾跟手与快速恢复。
  static const _animationResumeDelay = Duration(milliseconds: 150);

  /// 无成对 ScrollEnd 通知场景（如鼠标滚轮/键盘步进）的兜底解冻窗口。
  static const _animationFallbackResumeDelay = Duration(milliseconds: 220);

  /// 滚动容器在未触发 ScrollEnd 即被卸载（如滑行中途切页）时的看门狗巡检间隔。
  static const _activeScrollWatchdogInterval = Duration(milliseconds: 400);

  /// 供动画 SVG 调度器监听的滚动冻结信号（滚动中 true，停手后迅速恢复 false）。
  static final ValueNotifier<bool> animationFrozenNotifier =
      ValueNotifier<bool>(false);

  static Timer? _animationResumeTimer;
  static Timer? _activeScrollWatchdog;

  static bool get isAnimationFrozen => animationFrozenNotifier.value;

  /// 滚动通知到达时调用(赋值级开销,每帧多次调用无碍)
  static void touch() => _lastScrollAt = DateTime.now();

  /// 统一接入 ScrollNotification:同时维护实时滚动态([isScrolling])、
  /// 动画冻结信号([isAnimationFrozen])与 1s 静默窗口([isBusy])。
  /// 按滚动容器 context 追踪，兼容嵌套滚动。
  static void onScrollNotification(ScrollNotification notification) {
    final ctx = notification.context;
    if (notification is ScrollStartNotification) {
      touch();
      if (ctx != null) _activeScrollContexts.add(ctx);
      _freezeAnimations(fallbackOnly: false);
    } else if (notification is ScrollUpdateNotification) {
      touch();
      // 列表和根节点都可能收到同一通知。已跟踪的容器继续滚动时，
      // 只更新时间，避免每帧遍历所有容器、重置动画计时。
      if (ctx != null &&
          ctx.mounted &&
          _activeScrollContexts.contains(ctx) &&
          isAnimationFrozen &&
          _activeScrollWatchdog != null) {
        return;
      }
      if (notification.dragDetails != null && ctx != null) {
        _activeScrollContexts.add(ctx);
      }
      _freezeAnimations(fallbackOnly: !isScrolling);
    } else if (notification is ScrollEndNotification) {
      touch();
      if (ctx != null) _activeScrollContexts.remove(ctx);
      if (!isScrolling) {
        _activeScrollWatchdog?.cancel();
        _activeScrollWatchdog = null;
        _scheduleAnimationResume(_animationResumeDelay);
      }
    }
  }

  static void _freezeAnimations({required bool fallbackOnly}) {
    _animationResumeTimer?.cancel();
    _animationResumeTimer = null;
    if (!animationFrozenNotifier.value) {
      animationFrozenNotifier.value = true;
    }
    if (fallbackOnly) {
      _activeScrollWatchdog?.cancel();
      _activeScrollWatchdog = null;
      _scheduleAnimationResume(_animationFallbackResumeDelay);
    } else {
      _scheduleActiveScrollWatchdog();
    }
  }

  static void _scheduleActiveScrollWatchdog() {
    // 所有滚动容器共享一次巡检。最后一个正常结束时立即取消，
    // 容器中途卸载、没有 ScrollEnd 时由巡检解冻。
    _activeScrollWatchdog ??= Timer.periodic(_activeScrollWatchdogInterval, (
      timer,
    ) {
      if (isAnimationFrozen && isScrolling) return;
      timer.cancel();
      _activeScrollWatchdog = null;
      animationFrozenNotifier.value = false;
    });
  }

  static void _scheduleAnimationResume(Duration delay) {
    _animationResumeTimer?.cancel();
    _animationResumeTimer = Timer(delay, () {
      _animationResumeTimer = null;
      if (!isScrolling && animationFrozenNotifier.value) {
        animationFrozenNotifier.value = false;
      }
    });
  }

  /// 当前是否存在尚未结束的滚动会话（含拖动与惯性滑行）。
  static bool get isScrolling {
    if (_activeScrollContexts.isEmpty) return false;
    _activeScrollContexts.removeWhere((ctx) => !ctx.mounted);
    return _activeScrollContexts.isNotEmpty;
  }

  static bool get isBusy =>
      isScrolling || DateTime.now().difference(_lastScrollAt) < _busyWindow;

  @visibleForTesting
  static void reset() {
    _animationResumeTimer?.cancel();
    _animationResumeTimer = null;
    _activeScrollWatchdog?.cancel();
    _activeScrollWatchdog = null;
    _activeScrollContexts.clear();
    _lastScrollAt = DateTime.fromMillisecondsSinceEpoch(0);
    if (animationFrozenNotifier.value) {
      animationFrozenNotifier.value = false;
    }
  }
}
