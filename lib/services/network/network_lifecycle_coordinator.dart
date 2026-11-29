import 'dart:async';

import 'package:flutter/widgets.dart' show AppLifecycleState;

/// 串行交接后台保活和前台网络；异步步骤完成后只执行当前生命周期的后续动作。
class NetworkLifecycleCoordinator {
  NetworkLifecycleCoordinator({
    required this.enterBackground,
    required this.enableBackground,
    required this.disableBackground,
    required this.restoreNetwork,
    required this.reloadSession,
    required this.suspendPolling,
    required this.foregroundReady,
    required this.onError,
    this.resumeDelay = const Duration(milliseconds: 500),
  });

  final void Function() enterBackground;
  final Future<void> Function() enableBackground;
  final Future<void> Function() disableBackground;
  final Future<void> Function() restoreNetwork;
  final Future<void> Function() reloadSession;

  /// 暂停当前轮询并保留订阅，返回可重复调用的释放函数。
  final void Function() Function() suspendPolling;
  final void Function() foregroundReady;
  final void Function(String stage, Object error, StackTrace stack) onError;
  final Duration resumeDelay;

  Future<void> _pending = Future<void>.value();
  Timer? _resumeTimer;
  void Function()? _releasePolling;
  bool _foreground = true;
  bool _disposed = false;
  int _generation = 0;

  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    switch (state) {
      // 通知栏、系统弹窗和桌面失焦不代表进了后台，不重复重建连接。
      case AppLifecycleState.inactive:
        return;
      case AppLifecycleState.resumed:
        if (_foreground) return;
        _foreground = true;
        final generation = ++_generation;
        _releasePolling ??= suspendPolling();
        _resumeTimer = Timer(resumeDelay, () {
          _resumeTimer = null;
          _enqueue(() => _resume(generation));
        });
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
      case AppLifecycleState.detached:
        if (!_foreground) return;
        _foreground = false;
        ++_generation;
        _resumeTimer?.cancel();
        _resumeTimer = null;
        enterBackground();
        _enqueue(() async {
          if (_disposed || _foreground) return;
          await _attempt('enable_background', enableBackground);
          // 旧的前台恢复可能尚在准备网络，必须等串行队列走到这里再放行。
          if (!_disposed && !_foreground) _release();
        });
    }
  }

  bool _isCurrent(int generation) =>
      !_disposed && _foreground && generation == _generation;

  void _enqueue(Future<void> Function() work) {
    _pending = _pending.then((_) => work()).catchError((
      Object error,
      StackTrace stack,
    ) {
      onError('lifecycle', error, stack);
    });
  }

  Future<void> _attempt(String stage, Future<void> Function() work) async {
    try {
      await work();
    } catch (error, stack) {
      // 平台保活或代理准备异常不能把轮询永久挂住，交回现有网络恢复策略。
      onError(stage, error, stack);
    }
  }

  Future<void> _resume(int generation) async {
    if (!_isCurrent(generation)) return;
    await _attempt('disable_background', disableBackground);
    if (!_isCurrent(generation)) return;
    await _attempt('restore_network', restoreNetwork);
    if (!_isCurrent(generation)) return;
    await _attempt('reload_session', reloadSession);
    if (!_isCurrent(generation)) return;
    try {
      foregroundReady();
    } finally {
      if (_isCurrent(generation)) _release();
    }
  }

  void _release() {
    final release = _releasePolling;
    _releasePolling = null;
    release?.call();
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    ++_generation;
    _resumeTimer?.cancel();
    _resumeTimer = null;
    // 只释放本实例的暂停权，不执行前台刷新；在途网络准备完成前仍保持暂停。
    unawaited(_pending.whenComplete(_release));
  }
}
