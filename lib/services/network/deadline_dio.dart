import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

import 'flux_request_spec.dart';
import 'interceptors/session_guard_interceptor.dart';
import 'request_cancel_token.dart';
import 'request_coalescer.dart';

/// 与 OkHttp callTimeout 一样，以逻辑调用而非单次传输为边界。
/// 放在 fetch 外层，才能涵盖拦截器排队、重定向和恢复层的递归 fetch。
/// 默认前台读取单独计算 CF 验证等待时间，显式指定的时限覆盖整次调用。
class DeadlineDio extends DioForNative {
  DeadlineDio([
    super.options,
    this.defaultCallTimeout,
    this.coalescer,
    this.retryableReadConnectTimeout,
    this.retryableReadReceiveTimeout,
  ]);

  final Duration? defaultCallTimeout;
  final RequestCoalescer? coalescer;
  final _untimedRequests = Set<RequestOptions>.identity();

  /// 启用瞬态重试且有逻辑总时限的普通有限读取，若调用方未显式覆写超时，
  /// 单次尝试的建连与接收超时会被收紧到此上限，为总预算内至少留出一次重试机会。
  final Duration? retryableReadConnectTimeout;
  final Duration? retryableReadReceiveTimeout;

  static const _contextKey = '_logicalCallDeadline';
  static const _timingKey = '_logicalCallTiming';
  static const _explicitConnectTimeoutKey = '_explicitConnectTimeout';
  static const _explicitReceiveTimeoutKey = '_explicitReceiveTimeout';

  static int? elapsedMilliseconds(RequestOptions options) =>
      (options.extra[_timingKey] as _CallTiming?)?.watch.elapsedMilliseconds;

  static Duration? exceededDeadline(RequestOptions options) {
    final context = options.extra[_contextKey];
    return context is _CallDeadline ? context.expiredLimit : null;
  }

  /// 本次逻辑请求是否因等待 Cloudflare 验证窗口耗尽而超时（区别于网络/传输超时）。
  static bool exceededCfWait(RequestOptions options) {
    final context = options.extra[_contextKey];
    return context is _CallDeadline && context.expiredDuringCfWait;
  }

  /// 只有实际等待 CF 验证或 Cookie 同步的默认前台读取使用独立时限。
  static Future<T> waitForCfVerification<T>(
    RequestOptions options,
    Future<T> pending,
  ) {
    final context = options.extra[_contextKey];
    if (context is! _CallDeadline || !context.allowCfWait) return pending;
    return context.waitForCfVerification(pending);
  }

  @override
  Future<Response<T>> request<T>(
    String path, {
    Object? data,
    Map<String, dynamic>? queryParameters,
    CancelToken? cancelToken,
    Options? options,
    ProgressCallback? onSendProgress,
    ProgressCallback? onReceiveProgress,
  }) {
    // Dio 在执行第一个拦截器之前就会监听令牌，合并请求也有各自的等待者。
    // 必须在 compose 之前隔离调用方的共享令牌，以免保留每次调用的返回值。
    return super.request<T>(
      path,
      data: data,
      queryParameters: queryParameters,
      cancelToken: cancelToken == null || cancelToken.isCancelled
          ? cancelToken
          : RequestCancelToken(cancelToken),
      options: _markExplicitTimeouts(options),
      onSendProgress: onSendProgress,
      onReceiveProgress: onReceiveProgress,
    );
  }

  @override
  Future<Response<T>> requestUri<T>(
    Uri uri, {
    Object? data,
    CancelToken? cancelToken,
    Options? options,
    ProgressCallback? onSendProgress,
    ProgressCallback? onReceiveProgress,
  }) {
    return super.requestUri<T>(
      uri,
      data: data,
      cancelToken: cancelToken,
      options: _markExplicitTimeouts(options),
      onSendProgress: onSendProgress,
      onReceiveProgress: onReceiveProgress,
    );
  }

  Options? _markExplicitTimeouts(Options? options) {
    if (options == null) return null;
    final hasConnect = options.connectTimeout != null;
    final hasReceive = options.receiveTimeout != null;
    if (!hasConnect && !hasReceive) return options;
    return options.copyWith(
      extra: {
        ...?options.extra,
        if (hasConnect) _explicitConnectTimeoutKey: true,
        if (hasReceive) _explicitReceiveTimeoutKey: true,
      },
    );
  }

  RequestOptions _applyRetryableReadAttemptTimeouts(
    RequestOptions requestOptions,
    Duration callLimit,
  ) {
    Duration? effectiveConnect;
    final connectCap = retryableReadConnectTimeout;
    if (connectCap != null &&
        connectCap > Duration.zero &&
        connectCap < callLimit &&
        requestOptions.extra[_explicitConnectTimeoutKey] != true &&
        (requestOptions.connectTimeout == null ||
            (requestOptions.connectTimeout == options.connectTimeout &&
                requestOptions.connectTimeout! > connectCap))) {
      effectiveConnect = connectCap;
    }

    Duration? effectiveReceive;
    final receiveCap = retryableReadReceiveTimeout;
    if (receiveCap != null &&
        receiveCap > Duration.zero &&
        receiveCap < callLimit &&
        requestOptions.extra[_explicitReceiveTimeoutKey] != true &&
        (requestOptions.receiveTimeout == null ||
            (requestOptions.receiveTimeout == options.receiveTimeout &&
                requestOptions.receiveTimeout! > receiveCap))) {
      effectiveReceive = receiveCap;
    }

    if (effectiveConnect == null && effectiveReceive == null) {
      return requestOptions;
    }
    return requestOptions.copyWith(
      connectTimeout: effectiveConnect,
      receiveTimeout: effectiveReceive,
    );
  }

  RequestOptions _prepareRequestOptions(RequestOptions requestOptions) {
    final inherited = requestOptions.extra[_contextKey];
    if (inherited is _CallDeadline && !inherited.finished) {
      return requestOptions;
    }
    final override = requestOptions.spec.callTimeout;
    final ordinaryRead = const {
      'GET',
      'HEAD',
      'OPTIONS',
    }.contains(requestOptions.method.toUpperCase());
    final eligibleOrdinaryRead =
        ordinaryRead &&
        requestOptions.responseType != ResponseType.stream &&
        !requestOptions.spec.recoveryDisabled;
    final limit =
        override ?? (eligibleOrdinaryRead ? defaultCallTimeout : null);
    if (!eligibleOrdinaryRead || limit == null || limit <= Duration.zero) {
      return requestOptions;
    }
    return _applyRetryableReadAttemptTimeouts(requestOptions, limit);
  }

  @override
  Future<Response<T>> fetch<T>(RequestOptions requestOptions) async {
    // 直接 fetch 会绕过 request，外部共享令牌也要隔离。内部重放沿用已有的
    // 独立令牌和配置，保证适配器实际派发信息能写回原请求。
    final token = requestOptions.cancelToken;
    final inherited = requestOptions.extra[_contextKey];
    if (token != null &&
        token is! RequestCancelToken &&
        !token.isCancelled &&
        (inherited is! _CallDeadline || !identical(inherited.token, token))) {
      final child = RequestCancelToken(token);
      requestOptions = requestOptions.copyWith(cancelToken: child);
      child.requestOptions = requestOptions;
    }
    // Dio 用异步任务执行拦截器，必须在第一次让出执行权前确定请求所属的会话。
    if (interceptors.any((i) => i is SessionGuardInterceptor)) {
      SessionGuardInterceptor.captureSession(requestOptions);
    }
    // 先解析有效单次尝试超时，再进入合并器，保证合并键反映真实生效的超时配置。
    final preparedOptions = _prepareRequestOptions(requestOptions);
    final activeCoalescer = coalescer;
    if (activeCoalescer != null) {
      return activeCoalescer.run<T>(
        preparedOptions,
        defaultValidateStatus: options.validateStatus,
        execute: (leaderOptions) => _fetchDirect<dynamic>(leaderOptions),
      );
    }
    return _fetchDirect<T>(preparedOptions);
  }

  Future<Response<T>> _fetchDirect<T>(RequestOptions requestOptions) async {
    final previous = requestOptions.extra[_timingKey] as _CallTiming?;
    final ownsTiming = previous == null || previous.finished;
    final timing = ownsTiming ? _CallTiming() : previous;
    requestOptions.extra[_timingKey] = timing;
    try {
      final inherited = requestOptions.extra[_contextKey];
      if (inherited is _CallDeadline && !inherited.finished) {
        inherited.trackAttempt(requestOptions);
        inherited.throwIfCancelled(requestOptions);
        return await super.fetch<T>(requestOptions);
      }
      final override = requestOptions.spec.callTimeout;
      final ordinaryRead = const {
        'GET',
        'HEAD',
        'OPTIONS',
      }.contains(requestOptions.method.toUpperCase());
      final eligibleOrdinaryRead =
          ordinaryRead &&
          requestOptions.responseType != ResponseType.stream &&
          !requestOptions.spec.recoveryDisabled;
      final limit =
          override ?? (eligibleOrdinaryRead ? defaultCallTimeout : null);
      if (limit == null || limit <= Duration.zero) {
        // 没有总时限计时器时，适配器可能只在等待取消。保留在途请求到
        // fetch 结束，避免会话的弱引用提前失效。之后由响应流自行持有令牌。
        _untimedRequests.add(requestOptions);
        try {
          return await super.fetch<T>(requestOptions);
        } finally {
          _untimedRequests.remove(requestOptions);
        }
      }
      return await withDeadline(
        requestOptions,
        limit,
        (options) => super.fetch<T>(options),
        allowCfWait: override == null,
      );
    } finally {
      if (ownsTiming) {
        timing.finished = true;
        timing.watch.stop();
      }
    }
  }

  /// 下载队列也可置于同一调用边界内；内部 fetch 继承上下文，不另起预算。
  static Future<T> withDeadline<T>(
    RequestOptions requestOptions,
    Duration limit,
    Future<T> Function(RequestOptions options) run, {
    bool allowCfWait = false,
  }) async {
    final inherited = requestOptions.extra[_contextKey];
    if (inherited is _CallDeadline && !inherited.finished) {
      // 重放/重试沿用同一逻辑预算时同步当前尝试的 options，避免总时限到期后
      // 误带上一跳的适配器标记或额外字段。
      inherited.trackAttempt(requestOptions);
      inherited.throwIfCancelled(requestOptions);
      return run(requestOptions);
    }
    if (limit <= Duration.zero) return run(requestOptions);
    final context = _CallDeadline(
      limit,
      requestOptions.cancelToken,
      allowCfWait,
    );
    final options = requestOptions.copyWith(
      cancelToken: context.token,
      extra: {...requestOptions.extra, _contextKey: context},
    );
    context.trackAttempt(options);
    var streamOwnsDeadline = false;
    try {
      context.throwIfCancelled(options);
      final result = await Future.any<T>([
        run(options),
        context.token.whenCancel.then((error) => throw error),
      ]);
      context.throwIfCancelled(options);
      final body = result is Response ? result.data : null;
      if (body is ResponseBody) {
        // 流式请求的显式预算延续到 EOF/取消，而不是收到响应头就结束。
        body.stream = _withDeadline(body.stream, context, options);
        streamOwnsDeadline = true;
      }
      return result;
    } catch (_) {
      if (context.expiredLimit != null) {
        throw context.timeoutError(context.currentAttemptOptions ?? options);
      }
      rethrow;
    } finally {
      if (!streamOwnsDeadline) context.finish();
    }
  }

  static Stream<Uint8List> _withDeadline(
    Stream<Uint8List> stream,
    _CallDeadline context,
    RequestOptions options,
  ) async* {
    var complete = false;
    try {
      context.throwIfCancelled(options);
      yield* stream;
      context.throwIfCancelled(options);
      complete = true;
    } on DioException {
      if (context.expiredLimit != null) {
        throw context.timeoutError(context.currentAttemptOptions ?? options);
      }
      rethrow;
    } finally {
      // Dio 的包装流取消不一定传递到适配器；提前放弃响应体时显式
      // 取消子 token，关闭底层读取，但不影响调用方共享的父 token。
      if (!complete && !context.token.isCancelled) {
        context.token.cancel('Response body abandoned');
      }
      context.finish();
    }
  }

  @override
  Dio clone({
    BaseOptions? options,
    Interceptors? interceptors,
    HttpClientAdapter? httpClientAdapter,
    Transformer? transformer,
  }) {
    final dio = DeadlineDio(
      options ?? this.options,
      defaultCallTimeout,
      coalescer != null ? RequestCoalescer() : null,
      retryableReadConnectTimeout,
      retryableReadReceiveTimeout,
    );
    dio.interceptors.removeImplyContentTypeInterceptor();
    dio.interceptors.addAll(interceptors ?? this.interceptors);
    dio.httpClientAdapter = httpClientAdapter ?? this.httpClientAdapter;
    dio.transformer = transformer ?? this.transformer;
    return dio;
  }
}

/// 总时限不同于 connect/receiveTimeout，不应再次进入瞬态重试。
class CallDeadlineExceeded implements Exception {
  const CallDeadlineExceeded(this.limit);
  final Duration limit;

  @override
  String toString() => 'Call deadline exceeded (${limit.inMilliseconds}ms)';
}

class _CallDeadline {
  _CallDeadline(this.limit, this._parent, this.allowCfWait) {
    final parent = _parent;
    if (parent?.isCancelled == true) {
      token.cancel(parent!.cancelError?.error);
    } else if (parent != null) {
      // 调用方可以长期共享 token，不能让其未完成 Future 强引用所有历史调用。
      final weak = WeakReference(this);
      parent.whenCancel.then((error) {
        final current = weak.target;
        if (current != null &&
            !current.finished &&
            !current.token.isCancelled) {
          current.token.cancel(error.error);
        }
      });
    }
    _startNetworkTimer();
  }

  static const _cfWaitLimit = Duration(minutes: 2);
  final Duration limit;
  final bool allowCfWait;
  final CancelToken token = CancelToken();
  // 请求入口的子令牌只由本次调用持有，计时期间不能提前丢弃。
  CancelToken? _parent;
  late Timer _networkTimer;
  Timer? _cfWindow;
  int _cfWaiters = 0;
  Duration? expiredLimit;
  bool expiredDuringCfWait = false;
  bool finished = false;
  RequestOptions? currentAttemptOptions;

  void trackAttempt(RequestOptions options) {
    currentAttemptOptions = options;
    token.requestOptions = options;
  }

  void _startNetworkTimer() {
    _networkTimer = Timer(limit, () => _expire(limit));
  }

  void _expire(Duration duration, {bool duringCfWait = false}) {
    if (finished || token.isCancelled) return;
    expiredLimit = duration;
    expiredDuringCfWait = duringCfWait;
    token.cancel(CallDeadlineExceeded(duration));
  }

  Future<T> waitForCfVerification<T>(Future<T> pending) async {
    if (finished || token.isCancelled) return pending;
    _networkTimer.cancel();
    _cfWaiters++;
    // 同一逻辑请求从首次等待起共用一个窗口，页面关闭、Cookie 落库和
    // 再次进入调度器都不能续期。窗口结束时已恢复的传输仍按网络时限执行。
    final window = _cfWindow ??= Timer(_cfWaitLimit, () {
      if (_cfWaiters > 0) _expire(_cfWaitLimit, duringCfWait: true);
    });
    if (!window.isActive) _expire(_cfWaitLimit, duringCfWait: true);
    try {
      return await pending;
    } finally {
      _cfWaiters--;
      if (_cfWaiters == 0 && !finished && !token.isCancelled) {
        _startNetworkTimer();
      }
    }
  }

  void throwIfCancelled(RequestOptions options) {
    if (expiredLimit != null) throw timeoutError(options);
    if (token.isCancelled) throw token.cancelError!;
  }

  DioException timeoutError(RequestOptions options) => DioException(
    requestOptions: options,
    error: CallDeadlineExceeded(expiredLimit!),
    message: '逻辑请求总时限已耗尽',
  );

  void finish() {
    finished = true;
    _parent = null;
    _networkTimer.cancel();
    _cfWindow?.cancel();
  }
}

class _CallTiming {
  final Stopwatch watch = Stopwatch()..start();
  bool finished = false;
}
