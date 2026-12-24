import 'package:dio/dio.dart';

/// 每次调用独立拥有的取消令牌。保持上游令牌有效，反向只做弱关联，
/// 防止共享取消源通过 Dio 的 Future 持有所有已结束的请求。
class RequestCancelToken extends CancelToken {
  RequestCancelToken(this.parent) {
    final source = parent;
    if (source != null) _CancellationLinks.forward(source, this);
  }

  final CancelToken? parent;

  void linkSession(CancelToken session) {
    if (!identical(session, parent)) _CancellationLinks.forward(session, this);
  }
}

/// 每个取消源只注册一次。请求和仍在消费的响应流自己持有请求令牌，
/// 取消源不能反向持有它。重放可能跨过拦截器，流也可能晚于响应头结束。
class _CancellationLinks {
  static final _sources = Expando<_CancellationLinks>();
  final _requests = <WeakReference<CancelToken>>[];
  int _nextSweep = 32;

  static void forward(CancelToken source, CancelToken request) {
    if (source.isCancelled) {
      request.cancel(source.cancelError?.error);
      return;
    }
    final links = _sources[source] ??= _CancellationLinks(source);
    links._add(request);
  }

  _CancellationLinks(CancelToken source) {
    source.whenCancel.then(_cancel);
  }

  void _add(CancelToken request) {
    // 按存活数调整清理间隔，避免长会话积累空引用或并发时每次都全表扫描。
    if (_requests.length >= _nextSweep) {
      _requests.removeWhere((ref) => ref.target == null);
      _nextSweep = 32 + _requests.length * 2;
    }
    _requests.add(WeakReference(request));
  }

  void _cancel(DioException error) {
    for (final ref in _requests) {
      final request = ref.target;
      if (request != null && !request.isCancelled) {
        request.cancel(error.error);
      }
    }
    _requests.clear();
  }
}
