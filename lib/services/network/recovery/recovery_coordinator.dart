import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../adapters/adapter_log_metadata.dart';
import '../adapters/webview_http_adapter.dart';
import '../cookie/app_cookie_manager.dart';
import '../webview/webview_adapter_settings_service.dart';
import '../core/net_core_transport_error.dart';
import '../flux_request_spec.dart';
import 'recovery_policy.dart';

/// 恢复层的**唯一重放引擎**。
///
/// 此前项目里有六个各自 `dio.fetch()` 重灌全链的重放入口(自愈、Cronet
/// 降级、限流重试、重定向、CF 验证 ×2),每个都要自己操心清 Cookie 头、
/// 打防环标记、绕过调度器——漏一个就是死循环。这里把重放收敛成一处:
///
/// - 策略只产出 [RecoveryDecision],不执行重放;
/// - 重放前置工作(清 Cookie 头、递增尝试计数)统一在 [_nextAttempt];
/// - 任何策略都绕不过 [AttemptBudget],防环由结构保证。
///
/// 以 Dio 拦截器形式接入:它必须是**错误链上最后一个**恢复者,前面的
/// 拦截器(CF 验证、自愈)迁入策略后即可逐个撤下(设计文档 M4/M5)。
class RecoveryCoordinator extends Interceptor {
  RecoveryCoordinator({
    required this.dio,
    required List<RecoveryPolicy> policies,
    AttemptBudget Function()? budgetFactory,
  }) : _policies = policies,
       _budgetFactory = budgetFactory ?? AttemptBudget.new;

  /// 用于重放的 Dio(通常是本拦截器所在的实例)。
  final Dio dio;

  final List<RecoveryPolicy> _policies;
  final AttemptBudget Function() _budgetFactory;

  /// 标记请求已由本协调器接管,防止重放请求再次进入恢复流程
  /// (重放走 dio.fetch 会重跑整条拦截器链)。
  static const String _managedKey = '_recoveryManaged';

  /// 请求体是否可以重放。
  ///
  /// dio 的 [FormData] 是**一次性**的:`finalize()` 把字段与文件提交成流,
  /// 二次使用直接抛 `StateError('The FormData has already been finalized')`。
  /// 上传就是这个形态 —— 若恢复层去重放它,一个本可恢复的 429 会变成硬失败。
  ///
  /// 这类请求的重试必须由调用方做(每轮重建 FormData),`_uploads.dart` 的
  /// 重试循环正是为此存在,不是历史遗留。
  ///
  /// 流式请求体同理:Stream 消费过就没法再读。
  static bool _canReplayBody(RequestOptions options) {
    final data = options.data;
    if (data is FormData) return false;
    if (data is Stream) return false;
    return true;
  }

  /// 成功响应也可能需要恢复。
  ///
  /// 典型场景:服务端返回 2xx 但带 `discourse-logged-out` 头(会话已失效的
  /// 弱信号)。这类结果不进错误链,若只挂 onError 就会漏掉。
  @override
  Future<void> onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) async {
    if (response.requestOptions.extra[_managedKey] == true ||
        response.requestOptions.spec.recoveryDisabled ||
        !_canReplayBody(response.requestOptions)) {
      handler.next(response);
      return;
    }

    final outcome = AttemptOutcome.success(response: response, attemptIndex: 0);
    if (_firstMatch(outcome) == null) {
      handler.next(response);
      return;
    }

    final result = await _runLoop(outcome);
    if (result.isSuccess) {
      handler.resolve(result.response!);
    } else {
      handler.reject(result.error!);
    }
  }

  @override
  Future<void> onError(
    DioException err,
    ErrorInterceptorHandler handler,
  ) async {
    // 已在恢复循环中的请求:直接透传,由外层循环处理
    if (err.requestOptions.extra[_managedKey] == true) {
      handler.next(err);
      return;
    }

    // 调用方声明不需要恢复(长轮询/后台 isolate/页面数据自己降级)
    if (err.requestOptions.spec.recoveryDisabled) {
      handler.next(err);
      return;
    }

    // 请求体不可重放(FormData/Stream):重放会抛 StateError,把可恢复的
    // 失败变成硬失败。这类请求的重试归调用方(每轮重建请求体)。
    if (!_canReplayBody(err.requestOptions)) {
      handler.next(err);
      return;
    }

    final result = await _runLoop(
      AttemptOutcome.failure(error: err, attemptIndex: 0),
    );
    if (result.isSuccess) {
      handler.resolve(result.response!);
    } else {
      handler.next(result.error!);
    }
  }

  /// 恢复主循环:策略决策 → 记账 → 重放,直到成功或放弃。
  ///
  /// 全项目唯一的重放点。返回最终结果(成功响应或最后一次失败)。
  Future<AttemptOutcome> _runLoop(AttemptOutcome initial) async {
    try {
      return await _runActiveLoop(initial);
    } on DioException catch (error) {
      return AttemptOutcome.failure(
        error: error,
        attemptIndex: initial.attemptIndex,
      );
    }
  }

  Future<AttemptOutcome> _runActiveLoop(AttemptOutcome initial) async {
    var outcome = initial;
    final budget = _budgetFactory();
    final options =
        initial.error?.requestOptions ?? initial.response!.requestOptions;

    while (true) {
      _checkCancelled(options);
      final policy = _firstMatch(outcome);
      if (policy == null) return outcome;

      final decision = await _withCancellation(policy.decide(outcome), options);
      _checkCancelled(options);
      final uri = _uriOf(outcome);

      switch (decision) {
        case RecoveryComplete():
          return outcome;

        case RecoveryFail(:final error):
          return AttemptOutcome.failure(
            error: error,
            attemptIndex: outcome.attemptIndex,
          );

        case RecoveryRetry() || RecoveryRecoverThenRetry():
          if (!budget.tryConsume(policy.name)) {
            debugPrint(
              '[Recovery] 预算耗尽 policy=${policy.name} '
              'attempts=${budget.attemptsUsed}/${budget.maxAttempts} $uri',
            );
            return outcome;
          }

          if (decision is RecoveryRecoverThenRetry) {
            // 取消本调用的等待，不取消其他调用正在共享的恢复动作。
            final ok = await _withCancellation(decision.action.run(), options);
            if (!ok) {
              debugPrint(
                '[Recovery] 恢复动作失败 action=${decision.action.name} '
                'policy=${policy.name} $uri',
              );
              return outcome;
            }
          }

          final delay = switch (decision) {
            RecoveryRetry(:final delay) => delay,
            RecoveryRecoverThenRetry(:final delay) => delay,
            _ => Duration.zero,
          };
          if (delay > Duration.zero) {
            final ready = Completer<void>();
            final timer = Timer(delay, ready.complete);
            try {
              await _withCancellation(ready.future, options);
            } finally {
              timer.cancel();
            }
          }

          _checkCancelled(options);

          debugPrint(
            '[Recovery] 重放 policy=${policy.name} '
            'attempt=${budget.attemptsUsed}/${budget.maxAttempts} $uri',
          );
          outcome = await _replay(outcome, budget.attemptsUsed - 1);
          if (outcome.isSuccess) return outcome;
      }
    }
  }

  static Future<T> _withCancellation<T>(
    Future<T> work,
    RequestOptions options,
  ) {
    final token = options.cancelToken;
    if (token == null) return work;
    return Future.any([work, token.whenCancel.then<T>((error) => throw error)]);
  }

  static void _checkCancelled(RequestOptions options) {
    final error = options.cancelToken?.cancelError;
    if (error != null) throw error;
  }

  static Uri _uriOf(AttemptOutcome outcome) =>
      (outcome.error?.requestOptions ?? outcome.response!.requestOptions).uri;

  RecoveryPolicy? _firstMatch(AttemptOutcome outcome) {
    for (final policy in _policies) {
      if (policy.canHandle(outcome)) return policy;
    }
    return null;
  }

  /// 执行一次重放。所有重放前置工作集中在此,不由策略各自操心。
  Future<AttemptOutcome> _replay(
    AttemptOutcome previous,
    int attemptIndex,
  ) async {
    final previousOptions =
        previous.error?.requestOptions ?? previous.response!.requestOptions;
    final recoveryHint = _connectionRecoveryHint(previous);
    final options = _nextAttempt(
      previousOptions,
      preferFreshConnection: recoveryHint.preferFreshConnection,
      avoidConnectionId: recoveryHint.avoidConnectionId,
    );
    try {
      final response = await dio.fetch<dynamic>(options);
      return AttemptOutcome.success(
        response: response,
        attemptIndex: attemptIndex,
      );
    } on DioException catch (e) {
      return AttemptOutcome.failure(error: e, attemptIndex: attemptIndex);
    }
  }

  /// 根据上一轮失败类型决定下一次重放的连接策略：
  /// - 单条 HTTP/2 流被重置且核心判定连接仍健康（如 `RST_STREAM(CANCEL)`）：继续复用当前连接，不触发整条连接替换；
  /// - 带具体 `connectionId` 的超时/连接故障：只避开该失败连接，若其他请求已换好新连接则直接复用；
  /// - 缺少 `connectionId` 的超时/连接故障：回退到强制建新连接。
  static ({bool preferFreshConnection, int? avoidConnectionId})
  _connectionRecoveryHint(AttemptOutcome previous) {
    final err = previous.error;
    if (err == null) {
      return (preferFreshConnection: false, avoidConnectionId: null);
    }
    final transport = err.error is NetCoreTransportError
        ? err.error! as NetCoreTransportError
        : null;
    if (transport?.isHealthyStreamOnlyReset == true) {
      return (preferFreshConnection: false, avoidConnectionId: null);
    }
    final isTransportFailure = switch (err.type) {
      DioExceptionType.receiveTimeout ||
      DioExceptionType.connectionTimeout ||
      DioExceptionType.sendTimeout ||
      DioExceptionType.connectionError => true,
      DioExceptionType.unknown => err.error is SocketException,
      _ => false,
    };
    if (!isTransportFailure) {
      return (preferFreshConnection: false, avoidConnectionId: null);
    }
    final connectionId =
        transport?.connectionId ?? err.requestOptions.spec.attemptConnectionId;
    if (connectionId != null && connectionId > 0) {
      return (preferFreshConnection: false, avoidConnectionId: connectionId);
    }
    return (preferFreshConnection: true, avoidConnectionId: null);
  }

  /// 为下一次尝试重建请求选项。
  ///
  /// 关键点:清掉残留的 Cookie 头。重放走 dio.fetch 会重跑 AppCookieManager,
  /// 但若旧头还在,某些路径下会继续发送过期值(自愈/CF 重放都曾各自处理
  /// 这件事,现在只此一处)。
  RequestOptions _nextAttempt(
    RequestOptions previous, {
    required bool preferFreshConnection,
    int? avoidConnectionId,
  }) {
    // 注意保留 authBackSyncPendingExtraKey：只要同一次逻辑请求在任一跳已向
    // WebView 派发登录态首页（浏览器可能已轮换 _t），后续重放失败或超时仍不得
    // 回退原生栈携带 Jar 旧凭据降级为匿名页。
    final extra = Map<String, dynamic>.from(previous.extra)
      ..[_managedKey] = true
      ..remove(FluxRequestKeys.attemptConnectionId)
      ..remove(networkAdapterLogExtraKey)
      ..remove(WebViewHttpAdapter.decodedPreloadedExtraKey)
      ..remove(
        WebViewAdapterSettingsService.bindSessionFallbackOnDispatchExtraKey,
      )
      ..remove(WebViewAdapterSettingsService.sessionFallbackGenerationExtraKey);
    AppCookieManager.clearWebViewAdapterMark(extra);
    if (preferFreshConnection) {
      extra[FluxRequestKeys.preferFreshConnection] = true;
    } else {
      extra.remove(FluxRequestKeys.preferFreshConnection);
    }
    if (avoidConnectionId != null) {
      extra[FluxRequestKeys.avoidConnectionId] = avoidConnectionId;
    } else {
      extra.remove(FluxRequestKeys.avoidConnectionId);
    }
    final headers = Map<String, dynamic>.from(previous.headers)
      ..remove('cookie')
      ..remove('Cookie');

    return previous.copyWith(headers: headers, extra: extra);
  }
}
