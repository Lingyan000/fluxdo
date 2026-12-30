import 'dart:async';

import 'package:dio/dio.dart';

import '../l10n/s.dart';
import '../services/network/exceptions/api_exception.dart';
import '../services/network/recovery/retry_after.dart';
import '../services/toast_service.dart';

int? _retryAfterSeconds(Object error) {
  final response = error is DioException ? error.response : null;
  final cause = error is DioException ? error.error : error;
  if (cause is RateLimitException) {
    return cause.retryAfterSeconds ??
        extractRetryAfterSeconds(response ?? cause.response);
  }
  return extractRetryAfterSeconds(response);
}

/// 可立即重试时返回零。登录、权限或未知等待时长要等列表重新加载。
Duration? chatActionRetryDelay(Object error) {
  final cause = error is DioException ? error.error : error;
  final status = error is DioException ? error.response?.statusCode : null;
  if (cause is RateLimitException || status == 429) {
    final seconds = _retryAfterSeconds(error);
    return seconds != null && seconds > 0 ? Duration(seconds: seconds) : null;
  }
  if (cause is! CfChallengeException && (status == 401 || status == 403)) {
    return null;
  }
  return Duration.zero;
}

/// 操作失败时只展示可执行的提示，网络日志保留诊断细节。
String chatActionErrorMessage(
  Object error,
  String fallback, {
  String? timeoutMessage,
}) {
  final l = S.current;
  final cause = error is DioException ? error.error : error;
  if (cause is CfChallengeException) {
    if (cause.autoVerifyDisabled) return l.cf_autoVerifyDisabled;
    if (cause.userCancelled) return l.cf_userCancelled;
    return l.cf_operationBlockedByChallenge;
  }
  if (cause is RateLimitException ||
      error is DioException && error.response?.statusCode == 429) {
    final seconds = _retryAfterSeconds(error);
    if (seconds == null || seconds <= 0) return l.network_rateLimited;
    final wait = seconds >= 60
        ? l.time_minutes((seconds / 60).ceil())
        : l.time_seconds(seconds);
    return l.network_rateLimitedWait(wait);
  }
  if (cause is TimeoutException) {
    return timeoutMessage ?? l.chat_actionTimeout(fallback);
  }
  if (error is! DioException) return fallback;
  switch (error.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
      return timeoutMessage ?? l.chat_actionTimeout(fallback);
    case DioExceptionType.connectionError:
      return l.error_networkUnavailable;
    default:
      return switch (error.response?.statusCode) {
        401 => l.network_unauthorized,
        403 => l.network_forbidden,
        _ => fallback,
      };
  }
}

void showChatActionError(Object error, String fallback) {
  // 验证进行中或用户主动取消时不打扰。聊天请求关闭了默认操作提示，
  // 验证失败或处于冷却期时，仍需说明操作没有完成。
  final cause = error is DioException ? error.error : error;
  if (error is DioException && error.type == DioExceptionType.cancel ||
      cause is CfChallengeException &&
          (cause.silentBlockedDuringChallenge || cause.userCancelled)) {
    return;
  }
  ToastService.showError(chatActionErrorMessage(error, fallback));
}
