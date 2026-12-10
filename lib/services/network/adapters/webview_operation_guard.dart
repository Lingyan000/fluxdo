import 'dart:async';

/// 为一次桥操作共享截止时间；迟到的原生结果不会继续推进已终止操作。
class WebViewOperationGuard {
  WebViewOperationGuard({
    required Duration timeout,
    required Object timeoutError,
    Future<void>? cancel,
    required Object cancelError,
  }) {
    _timeoutError = timeoutError;
    _cancelError = cancelError;
    _timer = Timer(timeout, () {
      final err = _timeoutError;
      if (err != null) stop(err);
    });
    cancel?.then(
      (_) {
        final err = _cancelError;
        if (err != null) stop(err);
      },
      onError: (Object _) {
        final err = _cancelError;
        if (err != null) stop(err);
      },
    );
  }

  final _stopped = Completer<Object>();
  late final Timer _timer;
  Object? _timeoutError;
  Object? _cancelError;
  Object? _error;
  bool _stoppedFlag = false;
  bool _disposed = false;

  bool get isStopped => _stoppedFlag;

  void stop(Object error) {
    if (_disposed || _stoppedFlag) return;
    _stoppedFlag = true;
    _error = error;
    _stopped.complete(error);
  }

  Future<T> run<T>(Future<T> Function() action) async {
    if (_error != null) throw _error!;
    final value = await Future.any<T>([
      Future<T>.sync(action),
      _stopped.future.then<T>((error) => throw error),
    ]);
    if (_error != null) throw _error!;
    return value;
  }

  void dispose() {
    _disposed = true;
    _timer.cancel();
    _timeoutError = null;
    _cancelError = null;
    _error = null;
  }
}
