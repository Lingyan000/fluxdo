import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/network/exceptions/api_exception.dart';
import 'package:fluxdo/utils/chat_action_feedback.dart';

Future<AppLocalizations> _load(WidgetTester tester, String locale) async {
  await tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        navigatorKey: navigatorKey,
        locale: Locale(locale),
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: const SizedBox.expand(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return S.current;
}

DioException _failure({int? status, DioExceptionType? type, Object? cause}) {
  final request = RequestOptions(path: '/private');
  return DioException(
    requestOptions: request,
    response: Response(
      requestOptions: request,
      statusCode: status,
      data: {
        'errors': ['server detail'],
      },
    ),
    type: type ?? DioExceptionType.badResponse,
    error: cause,
  );
}

void main() {
  testWidgets('超时保留具体操作，离线单独提示', (tester) async {
    final l = await _load(tester, 'zh');
    for (final error in [
      TimeoutException('detail'),
      _failure(cause: TimeoutException('detail')),
      _failure(type: DioExceptionType.connectionTimeout),
      _failure(type: DioExceptionType.sendTimeout),
      _failure(type: DioExceptionType.receiveTimeout),
    ]) {
      expect(
        chatActionErrorMessage(error, l.chat_startFailed),
        l.chat_actionTimeout(l.chat_startFailed),
      );
    }
    expect(
      chatActionErrorMessage(
        _failure(type: DioExceptionType.connectionError),
        l.chat_startFailed,
      ),
      l.error_networkUnavailable,
    );
  });

  testWidgets('登录、权限、限流和验证优先于通用失败提示', (tester) async {
    final l = await _load(tester, 'en');
    String message(Object error) =>
        chatActionErrorMessage(error, l.chat_pinFailed);
    expect(message(_failure(status: 401)), l.network_unauthorized);
    expect(message(_failure(status: 403)), l.network_forbidden);
    expect(message(_failure(status: 429)), l.network_rateLimited);
    expect(
      message(_failure(status: 429, cause: RateLimitException(12))),
      l.network_rateLimitedWait(l.time_seconds(12)),
    );
    expect(
      message(RateLimitException(61)),
      l.network_rateLimitedWait(l.time_minutes(2)),
    );
    expect(
      message(
        _failure(status: 403, cause: CfChallengeException(cause: 'private')),
      ),
      l.cf_operationBlockedByChallenge,
    );
  });

  testWidgets('未知错误不暴露请求地址、异常类型或服务端响应', (tester) async {
    final l = await _load(tester, 'zh');
    for (final error in [
      Exception('private'),
      _failure(status: 500),
      _failure(status: 422),
    ]) {
      expect(
        chatActionErrorMessage(error, l.chat_deleteFailed),
        l.chat_deleteFailed,
      );
    }
  });

  testWidgets('未包装的限流响应按 Retry-After 统一提示与可重试时间', (tester) async {
    final l = await _load(tester, 'zh');
    final error = _failure(status: 429);
    error.response!.headers.set('Retry-After', '8');
    expect(
      chatActionErrorMessage(error, l.chat_joinChannelFailed),
      l.network_rateLimitedWait(l.time_seconds(8)),
    );
    expect(chatActionRetryDelay(error), const Duration(seconds: 8));
    expect(chatActionRetryDelay(_failure(status: 401)), isNull);
    expect(chatActionRetryDelay(_failure(status: 403)), isNull);
    expect(chatActionRetryDelay(_failure(status: 429)), isNull);
    expect(chatActionRetryDelay(TimeoutException('lost')), Duration.zero);
  });
}
