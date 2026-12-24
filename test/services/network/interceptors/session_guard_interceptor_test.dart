import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/services/network/deadline_dio.dart';
import 'package:fluxdo/services/network/interceptors/session_guard_interceptor.dart';
// Flutter 测试框架使用的垃圾回收辅助函数。
// ignore: depend_on_referenced_packages
import 'package:leak_tracker/leak_tracker.dart' show forceGC;

class _LocalAdapter implements HttpClientAdapter {
  final started = Completer<void>();
  final stream = StreamController<Uint8List>();
  int closed = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (!started.isCompleted) started.complete();
    if (options.path == '/wait') {
      await cancelFuture;
      throw options.cancelToken!.cancelError!;
    }
    if (options.responseType == ResponseType.stream) {
      return ResponseBody(stream.stream, 200, onClose: () => closed++);
    }
    return ResponseBody.fromBytes(
      Uint8List(4096),
      options.path == '/error' ? 400 : 200,
    );
  }

  @override
  void close({bool force = false}) {}
}

Future<WeakReference<Object>> _fetch(
  Dio dio,
  String path,
  CancelToken? token,
) async {
  try {
    final result = await dio.request<List<int>>(
      path,
      cancelToken: token,
      options: Options(
        method: path == '/post' ? 'POST' : 'GET',
        responseType: ResponseType.bytes,
      ),
    );
    return WeakReference(result.data!);
  } on DioException catch (e) {
    expect(e.response?.statusCode, 400);
    return WeakReference(e.response!.data as Object);
  }
}

Future<WeakReference<Object>> _directFetch(Dio dio, CancelToken shared) async {
  final options = RequestOptions(
    path: '/bytes',
    method: 'POST',
    responseType: ResponseType.bytes,
    cancelToken: shared,
  );
  shared.requestOptions = options;
  final result = await dio.fetch<List<int>>(options);
  return WeakReference(result.data!);
}

Future<void> _collect() =>
    forceGC(fullGcCycles: 3, timeout: const Duration(seconds: 15));

void main() {
  late _LocalAdapter adapter;
  late Dio dio;
  setUp(() {
    adapter = _LocalAdapter();
    dio = DeadlineDio(
      BaseOptions(baseUrl: 'https://example.test'),
      const Duration(seconds: 30),
    )..httpClientAdapter = adapter;
    dio.interceptors.add(SessionGuardInterceptor());
  });
  tearDown(() {
    dio.close(force: true);
    AuthSession().advance();
  });

  test('同一会话中，未传令牌和共用令牌的请求在成功或失败后都能回收', () async {
    final generation = AuthSession().generation;
    final shared = CancelToken();
    final refs = <WeakReference<Object>>[];
    for (var i = 0; i < 12; i++) {
      for (final path in ['/bytes', '/post', '/error']) {
        refs.add(await _fetch(dio, path, null));
        refs.add(await _fetch(dio, path, shared));
      }
    }
    await Future<void>.delayed(Duration.zero);
    await _collect();
    expect(AuthSession().generation, generation);
    expect(shared.isCancelled, isFalse);
    expect(refs.where((ref) => ref.target != null), isEmpty);
  });

  test('直接 fetch 共用令牌时，不会通过调用方的请求配置留住响应', () async {
    final shared = CancelToken();
    final refs = <WeakReference<Object>>[];
    for (var i = 0; i < 16; i++) {
      refs.add(await _directFetch(dio, shared));
    }
    await Future<void>.delayed(Duration.zero);
    await _collect();
    expect(shared.requestOptions?.cancelToken, same(shared));
    expect(refs.where((ref) => ref.target != null), isEmpty);
  });

  test('首次拦截前切换账号，旧写请求不下发，新请求仍能执行', () async {
    final old = dio.post<dynamic>('/bytes');
    AuthSession().advance();
    await expectLater(
      old,
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    expect(adapter.started.isCompleted, isFalse);
    expect((await dio.post<dynamic>('/bytes')).statusCode, 200);
  });

  test('未传令牌且无默认时限的写请求也能被会话切换中止', () async {
    final result = dio.post<dynamic>('/wait');
    final check = expectLater(
      result,
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    await adapter.started.future;
    await _collect();
    AuthSession().advance();
    await check.timeout(const Duration(seconds: 3));
  });

  test('共用令牌在清理历史请求后仍可同时取消有时限的读取和无时限的写入', () async {
    final shared = CancelToken();
    final cancelled = throwsA(
      isA<DioException>().having(
        (e) => e.type,
        'type',
        DioExceptionType.cancel,
      ),
    );
    final read = expectLater(
      dio.get<dynamic>('/wait', cancelToken: shared),
      cancelled,
    );
    await adapter.started.future;
    final write = expectLater(
      dio.post<dynamic>('/wait', cancelToken: shared),
      cancelled,
    );
    for (var i = 0; i < 36; i++) {
      await _fetch(dio, '/bytes', shared);
    }
    await _collect();
    shared.cancel();
    await Future.wait([read, write]).timeout(const Duration(seconds: 3));
    expect(AuthSession().cancelToken.isCancelled, isFalse);
  });

  for (final switchAccount in [true, false]) {
    final source = switchAccount ? '会话切换' : '调用方取消';
    test('$source 能中止在途请求，取消不会反向传播', () async {
      final parent = CancelToken();
      final result = dio.post<dynamic>('/wait', cancelToken: parent);
      final check = expectLater(
        result,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      await adapter.started.future;
      await _collect();
      if (switchAccount) {
        AuthSession().advance();
        expect(parent.isCancelled, isFalse);
      } else {
        parent.cancel();
        expect(AuthSession().cancelToken.isCancelled, isFalse);
      }
      await check.timeout(const Duration(seconds: 3));
    });

    test('$source 在收到响应头后仍能中止正在消费的流', () async {
      final parent = CancelToken();
      final response = await dio.get<ResponseBody>(
        '/stream',
        options: Options(responseType: ResponseType.stream),
        cancelToken: parent,
      );
      final check = expectLater(
        response.data!.stream.drain<void>(),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      await _collect();
      if (switchAccount) {
        AuthSession().advance();
      } else {
        parent.cancel();
      }
      await check.timeout(const Duration(seconds: 3));
      expect(adapter.closed, 1);
    });
  }
}
