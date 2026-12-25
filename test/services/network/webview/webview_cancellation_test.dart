import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/network/webview/webview_cancellation.dart';

class _Source implements Future<void> {
  final done = Completer<void>();
  int registrations = 0;

  @override
  Future<R> then<R>(
    FutureOr<R> Function(void value) onValue, {
    Function? onError,
  }) {
    registrations++;
    return done.future.then(onValue, onError: onError);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('同一来源只订阅一次，解绑后取消不会唤醒已结束的任务', () async {
    final source = _Source();
    final finished = [
      for (var i = 0; i < 500; i++) WebViewCancellation([source, source]),
    ];
    for (final task in finished) {
      task.dispose();
      task.dispose();
    }
    expect(WebViewCancellation.listenerCount(source), 0);
    final pending = WebViewCancellation([source]);
    final lateSource = _Source();
    finished.first.add(lateSource);
    expect(lateSource.registrations, 0);
    expect(source.registrations, 1);
    source.done.complete();
    await pending.future;
    pending.add(lateSource);
    expect(lateSource.registrations, 0);
    expect(finished.any((task) => task.isCancelled), isFalse);
    expect(WebViewCancellation.listenerCount(source), 0);
    expect(WebViewCancellation([source]).isCancelled, isTrue);
  });

  test('一个来源报错会解除其他订阅，不误取消其他任务', () async {
    final common = _Source();
    final local = _Source();
    final first = WebViewCancellation([common, local]);
    final second = WebViewCancellation([common]);
    local.done.completeError(StateError('取消'));
    await first.future;
    expect(second.isCancelled, isFalse);
    expect(WebViewCancellation.listenerCount(common), 1);
    common.done.complete();
    await second.future;
    expect(WebViewCancellation.listenerCount(common), 0);
  });
}
