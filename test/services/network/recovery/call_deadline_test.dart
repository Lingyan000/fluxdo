import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/network/deadline_dio.dart';
import 'package:fluxdo/services/network/discourse_dio.dart';
import 'package:fluxdo/services/network/flux_request_spec.dart';
import 'package:fluxdo/services/network/interceptors/request_header_interceptor.dart';
import 'package:fluxdo/services/network/recovery/policies.dart';
import 'package:fluxdo/services/network/recovery/recovery_coordinator.dart';

void main() {
  test('总时限跨越多次尝试，停止底层传输且不取消调用方共享 token', () async {
    final adapter = _Adapter((options, cancel) async {
      await Future<void>.delayed(const Duration(milliseconds: 55));
      throw DioException.connectionTimeout(
        requestOptions: options,
        timeout: const Duration(milliseconds: 55),
      );
    });
    final dio = _client(adapter, const Duration(milliseconds: 140));
    final parent = CancelToken();
    await expectLater(
      dio.get<dynamic>('https://example.test', cancelToken: parent),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          'cause',
          isA<CallDeadlineExceeded>(),
        ),
      ),
    );
    expect(adapter.calls, inInclusiveRange(2, 3));
    expect(parent.isCancelled, isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(adapter.calls, lessThan(4));
    dio.close(force: true);
  });

  test('截止包含拦截器排队，过期请求不进入适配器', () async {
    final adapter = _Adapter(
      (_, _) async => ResponseBody.fromString('{}', 200),
    );
    final dio = _client(adapter, const Duration(milliseconds: 30));
    dio.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          await Future<void>.delayed(const Duration(milliseconds: 70));
          handler.next(options);
        },
      ),
    );
    await expectLater(
      dio.get<dynamic>('https://example.test'),
      throwsA(isA<DioException>()),
    );
    await Future<void>.delayed(const Duration(milliseconds: 80));
    expect(adapter.calls, 0);
    dio.close(force: true);
  });

  testWidgets('验证后传输重新获得完整网络时限，耗尽后仍取消传输', (tester) async {
    final adapter = _Adapter((_, cancelled) async {
      await cancelled;
      return ResponseBody.fromString('{}', 200);
    });
    const limit = Duration(seconds: 30);
    final dio = _client(adapter, limit);
    addTearDown(() => dio.close(force: true));
    final verified = Completer<void>();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          await Future<void>.delayed(const Duration(seconds: 25));
          await DeadlineDio.waitForCfVerification(options, verified.future);
          handler.next(options);
        },
      ),
    );
    var expired = false;
    final request = expectLater(
      dio.get<dynamic>('https://example.test'),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          'deadline',
          isA<CallDeadlineExceeded>().having((e) => e.limit, 'limit', limit),
        ),
      ),
    ).then((_) => expired = true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 25));
    await tester.pump(const Duration(seconds: 119));
    expect(expired, isFalse);
    verified.complete();
    await tester.pump(Duration.zero);
    expect(adapter.calls, 1);
    await tester.pump(const Duration(seconds: 29));
    expect(expired, isFalse);
    await tester.pump(const Duration(seconds: 1));
    expect(expired, isTrue);
    await request;
  });

  test('取消退避立即结束，不等下一次重试', () async {
    final adapter = _Adapter((_, _) async => ResponseBody.fromString('', 503));
    final dio = DeadlineDio(BaseOptions(), const Duration(seconds: 10))
      ..httpClientAdapter = adapter;
    dio.interceptors.add(
      RecoveryCoordinator(dio: dio, policies: const [TransientRetryPolicy()]),
    );
    final token = CancelToken();
    final request = dio.get<dynamic>(
      'https://example.test',
      cancelToken: token,
    );
    final assertion = expectLater(
      request,
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 30));
    token.cancel();
    await assertion.timeout(const Duration(milliseconds: 300));
    expect(adapter.calls, 1);
    dio.close(force: true);
  });

  test('重定向的递归 fetch 不重新开始总时限', () async {
    final adapter = _Adapter((options, _) async {
      await Future<void>.delayed(const Duration(milliseconds: 60));
      return ResponseBody.fromString(
        '',
        options.uri.path == '/one' ? 302 : 200,
      );
    });
    final dio = DeadlineDio(
      BaseOptions(validateStatus: (_) => true),
      const Duration(milliseconds: 95),
    )..httpClientAdapter = adapter;
    dio.interceptors.add(
      InterceptorsWrapper(
        onResponse: (response, handler) async {
          if (response.statusCode != 302) return handler.next(response);
          try {
            handler.resolve(
              await dio.fetch<dynamic>(
                response.requestOptions.copyWith(path: '/two'),
              ),
            );
          } on DioException catch (error) {
            handler.reject(error);
          }
        },
      ),
    );
    await expectLater(
      dio.get<dynamic>('https://example.test/one'),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          'cause',
          isA<CallDeadlineExceeded>(),
        ),
      ),
    );
    expect(adapter.calls, 2);
    dio.close(force: true);
  });

  test('流式响应显式预算持续至响应体结束，并取消底层读取', () async {
    final body = StreamController<Uint8List>();
    final adapter = _Adapter((options, cancel) async {
      cancel?.then((_) {
        body.addError(
          DioException.requestCancelled(
            requestOptions: options,
            reason: 'test cancellation',
          ),
        );
        body.close();
      });
      return ResponseBody(body.stream, 200);
    });
    final dio = _client(adapter, const Duration(milliseconds: 10));
    final response = await dio.get<ResponseBody>(
      'https://example.test',
      options: Options(
        responseType: ResponseType.stream,
        extra: {FluxRequestKeys.callTimeoutMillis: 60},
      ),
    );
    await expectLater(
      response.data!.stream.drain<void>(),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          'cause',
          isA<CallDeadlineExceeded>(),
        ),
      ),
    );
    dio.close(force: true);
  });

  test('普通预算不套写操作、长轮询；显式 0 关闭读取预算', () async {
    final adapter = _Adapter((_, _) async {
      await Future<void>.delayed(const Duration(milliseconds: 35));
      return ResponseBody.fromString('{}', 200);
    });
    final dio = _client(adapter, const Duration(milliseconds: 10));
    expect((await dio.post<dynamic>('https://example.test')).statusCode, 200);
    expect(
      (await dio.get<dynamic>(
        'https://example.test',
        options: Options(extra: {'noRecovery': true}),
      )).statusCode,
      200,
    );
    expect(
      (await dio.get<dynamic>(
        'https://example.test',
        options: Options(extra: {FluxRequestKeys.callTimeoutMillis: 0}),
      )).statusCode,
      200,
    );
    dio.close(force: true);
  });

  test('成功后释放计时器，不晚到取消传输', () async {
    var cancelled = false;
    final adapter = _Adapter((_, cancel) async {
      cancel?.then((_) => cancelled = true);
      return ResponseBody.fromString('{}', 200);
    });
    final dio = _client(adapter, const Duration(milliseconds: 30));
    await dio.get<dynamic>('https://example.test');
    await Future<void>.delayed(const Duration(milliseconds: 60));
    expect(cancelled, isFalse);
    dio.close(force: true);
  });

  test('提前取消响应体订阅会取消适配器，但不取消调用方 token', () async {
    final body = StreamController<Uint8List>();
    final stopped = Completer<void>();
    final adapter = _Adapter((_, cancel) async {
      cancel?.then((_) {
        if (!stopped.isCompleted) stopped.complete();
        body.close();
      });
      return ResponseBody(body.stream, 200);
    });
    final parent = CancelToken();
    final dio = _client(adapter, const Duration(seconds: 10));
    final response = await dio.get<ResponseBody>(
      'https://example.test',
      cancelToken: parent,
      options: Options(
        responseType: ResponseType.stream,
        extra: {FluxRequestKeys.callTimeoutMillis: 10000},
      ),
    );
    final first = Completer<void>();
    final subscription = response.data!.stream.listen((_) => first.complete());
    body.add(Uint8List.fromList([1]));
    await first.future;
    await subscription.cancel();
    await stopped.future.timeout(const Duration(seconds: 1));
    expect(parent.isCancelled, isFalse);
    dio.close(force: true);
  });

  test('持续有数据到达也不能延长整次响应体时限', () async {
    final body = StreamController<Uint8List>();
    final stopped = Completer<void>();
    final ticker = Timer.periodic(const Duration(milliseconds: 10), (_) {
      body.add(Uint8List.fromList([1]));
    });
    final adapter = _Adapter((_, cancel) async {
      cancel?.then((_) {
        ticker.cancel();
        body.close();
        stopped.complete();
      });
      return ResponseBody(body.stream, 200);
    });
    final dio = _client(adapter, const Duration(milliseconds: 80));
    await expectLater(
      dio.get<List<int>>(
        'https://example.test',
        options: Options(
          responseType: ResponseType.bytes,
          receiveTimeout: const Duration(milliseconds: 60),
        ),
      ),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          'cause',
          isA<CallDeadlineExceeded>(),
        ),
      ),
    );
    await stopped.future.timeout(const Duration(seconds: 1));
    expect(ticker.isActive, isFalse);
    dio.close(force: true);
  });

  test('共享父 token 的另一个请求不受本请求截止影响', () async {
    final adapter = _Adapter((options, _) async {
      await Future<void>.delayed(const Duration(milliseconds: 80));
      return ResponseBody.fromString('{}', 200);
    });
    final dio = _client(adapter, const Duration(milliseconds: 30));
    final parent = CancelToken();
    final short = expectLater(
      dio.get<dynamic>('https://example.test/short', cancelToken: parent),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          'cause',
          isA<CallDeadlineExceeded>(),
        ),
      ),
    );
    final other = dio.get<dynamic>(
      'https://example.test/other',
      cancelToken: parent,
      options: Options(extra: {FluxRequestKeys.callTimeoutMillis: 500}),
    );
    await short;
    expect((await other).statusCode, 200);
    expect(parent.isCancelled, isFalse);
    dio.close(force: true);
  });

  testWidgets('慢 POST 保留 30s 默认超时并收到第 17 秒响应，服务端只收到一次请求', (tester) async {
    final seenConnectTimeouts = <Duration?>[];
    final seenReceiveTimeouts = <Duration?>[];
    final adapter = _Adapter((options, _) async {
      seenConnectTimeouts.add(options.connectTimeout);
      seenReceiveTimeouts.add(options.receiveTimeout);
      final receiveLimit = options.receiveTimeout!;
      const serverDelay = Duration(seconds: 17);
      if (receiveLimit < serverDelay) {
        await Future<void>.delayed(receiveLimit);
        throw DioException.receiveTimeout(
          timeout: receiveLimit,
          requestOptions: options,
        );
      }
      await Future<void>.delayed(serverDelay);
      return ResponseBody.fromString('{"id":1}', 200);
    });
    final dio = _discourseTestClient(adapter);
    addTearDown(() => dio.close(force: true));

    Response<dynamic>? response;
    final future = dio
        .post<dynamic>('/posts.json', data: {'raw': 'hello'})
        .then((value) => response = value);
    await tester.pump();
    await tester.pump(const Duration(seconds: 17));
    await future;

    expect(response?.statusCode, 200);
    expect(adapter.calls, 1);
    expect(seenConnectTimeouts, [const Duration(seconds: 30)]);
    expect(seenReceiveTimeouts, [const Duration(seconds: 30)]);
  });

  testWidgets('可重试 GET 首次等响应头超时后，在 30s 总预算内完成第二次尝试', (tester) async {
    final seenConnectTimeouts = <Duration?>[];
    final seenReceiveTimeouts = <Duration?>[];
    var attempt = 0;
    final adapter = _Adapter((options, _) async {
      attempt++;
      seenConnectTimeouts.add(options.connectTimeout);
      seenReceiveTimeouts.add(options.receiveTimeout);
      final receiveLimit = options.receiveTimeout!;
      if (attempt == 1) {
        await Future<void>.delayed(receiveLimit);
        throw DioException.receiveTimeout(
          timeout: receiveLimit,
          requestOptions: options,
        );
      }
      await Future<void>.delayed(const Duration(seconds: 2));
      return ResponseBody.fromString('{"ok":true}', 200);
    });
    final dio = _discourseTestClient(adapter);
    addTearDown(() => dio.close(force: true));

    Response<dynamic>? response;
    final future = dio.get<dynamic>('/t/1.json').then((v) => response = v);
    await tester.pump();
    // 第 1 次尝试在 15s 触发 receiveTimeout
    await tester.pump(const Duration(seconds: 15));
    // TransientRetryPolicy 第 1 次退避 1s，第 2 次尝试耗时 2s
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 2));
    await future;

    expect(response?.statusCode, 200);
    expect(adapter.calls, 2);
    expect(seenConnectTimeouts, [
      const Duration(seconds: 15),
      const Duration(seconds: 15),
    ]);
    expect(seenReceiveTimeouts, [
      const Duration(seconds: 15),
      const Duration(seconds: 15),
    ]);
  });

  test('短超时仅作用于启用重试的普通有限读取，并尊重显式超时配置', () async {
    final observed = <String, (Duration?, Duration?)>{};
    final adapter = _Adapter((options, _) async {
      observed[options.path] = (options.connectTimeout, options.receiveTimeout);
      return ResponseBody.fromString('{}', 200);
    });

    final retryDio = _discourseTestClient(adapter);

    // 默认 GET 收紧到 15s
    await retryDio.get<dynamic>('/default-get');
    // 单次请求显式指定 30s / 25s 时尊重调用方配置
    await retryDio.get<dynamic>(
      '/explicit-same-as-base',
      options: Options(
        connectTimeout: const Duration(seconds: 30),
        receiveTimeout: const Duration(seconds: 30),
      ),
    );
    await retryDio.get<dynamic>(
      '/explicit-custom',
      options: Options(
        connectTimeout: const Duration(seconds: 25),
        receiveTimeout: const Duration(seconds: 22),
      ),
    );
    // 禁用恢复或关闭总预算时保持 30s
    await retryDio.get<dynamic>(
      '/no-recovery',
      options: Options(extra: {'noRecovery': true}),
    );
    await retryDio.get<dynamic>(
      '/no-deadline',
      options: Options(extra: {FluxRequestKeys.callTimeoutMillis: 0}),
    );
    // 流式读取保持 30s
    final streamResp = await retryDio.get<ResponseBody>(
      '/stream',
      options: Options(responseType: ResponseType.stream),
    );
    await streamResp.data!.stream.drain<void>();
    retryDio.close(force: true);

    // 禁用重试的客户端保持 30s
    final noRetryDio = _discourseTestClient(adapter, enableRetry: false);
    await noRetryDio.get<dynamic>('/retry-disabled');
    noRetryDio.close(force: true);

    // 工厂显式配置超时（如 DownloadService / MessageBus）时不被覆盖
    final customFactoryDio = _discourseTestClient(
      adapter,
      receiveTimeout: const Duration(seconds: 60),
    );
    await customFactoryDio.post<dynamic>('/polling-post');
    await customFactoryDio.get<dynamic>('/custom-factory-get');
    customFactoryDio.close(force: true);

    expect(
      observed['/default-get'],
      (const Duration(seconds: 15), const Duration(seconds: 15)),
    );
    expect(
      observed['/explicit-same-as-base'],
      (const Duration(seconds: 30), const Duration(seconds: 30)),
    );
    expect(
      observed['/explicit-custom'],
      (const Duration(seconds: 25), const Duration(seconds: 22)),
    );
    expect(
      observed['/no-recovery'],
      (const Duration(seconds: 30), const Duration(seconds: 30)),
    );
    expect(
      observed['/no-deadline'],
      (const Duration(seconds: 30), const Duration(seconds: 30)),
    );
    expect(
      observed['/stream'],
      (const Duration(seconds: 30), const Duration(seconds: 30)),
    );
    expect(
      observed['/retry-disabled'],
      (const Duration(seconds: 30), const Duration(seconds: 30)),
    );
    expect(
      observed['/polling-post'],
      (const Duration(seconds: 30), const Duration(seconds: 60)),
    );
    expect(
      observed['/custom-factory-get'],
      (const Duration(seconds: 15), const Duration(seconds: 60)),
    );
  });
}

DeadlineDio _client(_Adapter adapter, Duration timeout) {
  final dio = DeadlineDio(BaseOptions(), timeout)..httpClientAdapter = adapter;
  dio.interceptors.add(
    RecoveryCoordinator(
      dio: dio,
      policies: const [
        TransientRetryPolicy(delays: [Duration.zero]),
      ],
    ),
  );
  return dio;
}

Dio _discourseTestClient(
  _Adapter adapter, {
  bool enableRetry = true,
  Duration? receiveTimeout,
}) {
  final dio = DiscourseDio.create(
    baseUrl: 'https://example.test',
    receiveTimeout: receiveTimeout,
    maxConcurrent: null,
    enableRetry: enableRetry,
    enableCookies: false,
    enableCfChallenge: false,
    enableNetworkLog: false,
    enableCoalescing: false,
  );
  dio.interceptors.removeWhere((i) => i is RequestHeaderInterceptor);
  dio.httpClientAdapter = adapter;
  return dio;
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);
  final Future<ResponseBody> Function(RequestOptions, Future<void>?) respond;
  int calls = 0;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    calls++;
    return respond(options, cancelFuture);
  }

  @override
  void close({bool force = false}) {}
}
