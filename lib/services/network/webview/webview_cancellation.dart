import 'dart:async';

import 'package:flutter/foundation.dart';

/// 一个任务可以同时等待退出登录、运行时中断、关闭适配器和用户取消。
/// 共享 Future 本身无法撤销 then，故每个源只监听一次，任务结束时单独解绑。
final class WebViewCancellation {
  WebViewCancellation(Iterable<Future<void>> sources) {
    for (final source in sources) {
      add(source);
    }
  }

  static final _groups = Expando<_CancellationSource>();
  final _subscriptions = <_CancellationSource>[];
  final _cancelled = Completer<void>();
  bool _disposed = false;

  Future<void> get future => _cancelled.future;
  bool get isCancelled => _cancelled.isCompleted;

  /// 取得租约之后才知道任务实际使用哪个网页，排队时不监听旧网页的退出。
  void add(Future<void> source) {
    if (_disposed) return;
    final group = _groups[source] ??= _CancellationSource(source);
    if (group.fired) return _cancel();
    if (group.tasks.add(this)) _subscriptions.add(group);
  }

  @visibleForTesting
  static int listenerCount(Future<void> source) =>
      _groups[source]?.tasks.length ?? 0;

  void _cancel() {
    dispose();
    if (!isCancelled) _cancelled.complete();
  }

  /// 正常完成只解绑，不能触发请求中止或影响其余使用相同源的任务。
  void dispose() {
    _disposed = true;
    for (final group in _subscriptions) {
      group.tasks.remove(this);
    }
    _subscriptions.clear();
  }
}

final class _CancellationSource {
  _CancellationSource(Future<void> source) {
    unawaited(
      source.then<void>((_) => _fire(), onError: (Object _) => _fire()),
    );
  }

  final tasks = <WebViewCancellation>{};
  bool fired = false;

  void _fire() {
    fired = true;
    // 每个任务会反向解绑它的全部来源。
    for (final task in tasks.toList(growable: false)) {
      task._cancel();
    }
  }
}
