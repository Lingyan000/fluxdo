import 'package:dio/dio.dart';

import '../../auth_session.dart';
import '../request_cancel_token.dart';

/// 会话代守卫拦截器
/// - onRequest: 将当前 generation 戳入请求 extra + 合并 CancelToken
/// - onResponse: 检查 generation 是否仍有效，过期则丢弃
/// - onError: 同上
class SessionGuardInterceptor extends Interceptor {
  static const _generationKey = '_sessionGeneration';

  /// 重试和重定向沿用原会话，普通 Dio 也可以在 onRequest 首次登记。
  static int captureSession(RequestOptions options) =>
      options.extra[_generationKey] ??= AuthSession().generation;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final session = AuthSession();
    final generation = captureSession(options);
    if (!session.isValid(generation)) {
      handler.reject(
        DioException.requestCancelled(
          requestOptions: options,
          reason: '会话已过期 (gen=$generation)',
          stackTrace: StackTrace.current,
        ),
        true,
      );
      return;
    }

    // Dio 在令牌上等待拦截器、传输和响应流的取消。即便调用方没有传令牌，
    // 也必须隔离这些等待，否则会话会持有每次已完成的请求和返回值。
    final existing = options.cancelToken;
    if (existing != null && existing.isCancelled) {
      handler.reject(existing.cancelError!, true);
      return;
    }
    final request =
        existing is RequestCancelToken &&
            identical(existing.requestOptions, options)
        ? existing
        : (RequestCancelToken(existing)..requestOptions = options);
    request.linkSession(session.cancelToken);
    options.cancelToken = request;

    handler.next(options);
  }

  @override
  void onResponse(Response response, ResponseInterceptorHandler handler) {
    final gen = response.requestOptions.extra[_generationKey] as int?;
    if (gen != null && !AuthSession().isValid(gen)) {
      // 丢弃过期会话的响应
      handler.reject(
        DioException(
          requestOptions: response.requestOptions,
          type: DioExceptionType.cancel,
          error: '会话已过期 (gen=$gen, current=${AuthSession().generation})',
        ),
        true,
      );
      return;
    }
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    // 过期会话的错误转为 cancel 类型，但仍需通过 next 传播，
    // 确保后续拦截器（如 RequestSchedulerInterceptor）能正常释放资源
    final gen = err.requestOptions.extra[_generationKey] as int?;
    if (gen != null && !AuthSession().isValid(gen)) {
      handler.next(
        DioException(
          requestOptions: err.requestOptions,
          type: DioExceptionType.cancel,
          error: '会话已过期 (gen=$gen)',
        ),
      );
      return;
    }
    handler.next(err);
  }
}
