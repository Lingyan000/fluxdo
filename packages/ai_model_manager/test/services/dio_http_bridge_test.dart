import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:ai_model_manager/services/dio_http_bridge.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

class _RecordingAdapter implements HttpClientAdapter {
  _RecordingAdapter(this._respond);

  final Future<ResponseBody> Function(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
  ) _respond;

  RequestOptions? lastOptions;
  List<int>? lastBody;
  Future<void>? lastCancelFuture;
  bool closed = false;
  int closeCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastOptions = options;
    lastCancelFuture = cancelFuture;
    if (requestStream != null) {
      final chunks = await requestStream.toList();
      lastBody = chunks.expand((c) => c).toList();
    }
    return _respond(options, requestStream);
  }

  @override
  void close({bool force = false}) {
    closed = true;
    closeCount++;
  }
}

void main() {
  group('DioBackedHttpClient', () {
    test('GET 透传 method/url/headers，并解析响应 body', () async {
      final adapter = _RecordingAdapter((options, _) async {
        return ResponseBody.fromString(
          '{"ok":true}',
          200,
          headers: {
            'content-type': ['application/json'],
            'content-length': ['11'],
          },
          statusMessage: 'OK',
        );
      });
      final client = DioBackedHttpClient(adapter);

      final response = await client.get(
        Uri.parse('https://api.example.com/v1/hello?x=1'),
        headers: {'Authorization': 'Bearer abc', 'X-Test': '1'},
      );

      expect(adapter.lastOptions!.method, 'GET');
      expect(adapter.lastOptions!.path,
          'https://api.example.com/v1/hello?x=1');
      expect(adapter.lastOptions!.headers['authorization'], 'Bearer abc');
      expect(adapter.lastOptions!.headers['x-test'], '1');
      expect(response.statusCode, 200);
      expect(response.body, '{"ok":true}');
      expect(response.headers['content-type'], 'application/json');
    });

    test('POST 把 body 流式透传到 adapter', () async {
      final adapter = _RecordingAdapter((_, __) async {
        return ResponseBody.fromString('{}', 201,
            headers: {}, statusMessage: 'Created');
      });
      final client = DioBackedHttpClient(adapter);

      await client.post(
        Uri.parse('https://api.example.com/v1/x'),
        headers: {'Content-Type': 'application/json'},
        body: '{"q":"hi"}',
      );

      expect(adapter.lastOptions!.method, 'POST');
      expect(utf8.decode(adapter.lastBody!), '{"q":"hi"}');
    });

    test('流式响应（SSE 风格）按 chunk 透传，不在桥接层缓冲', () async {
      final controller = StreamController<Uint8List>();
      final adapter = _RecordingAdapter((_, __) async {
        return ResponseBody(
          controller.stream,
          200,
          headers: {
            'content-type': ['text/event-stream'],
          },
        );
      });
      final client = DioBackedHttpClient(adapter);

      final responseFuture = client.send(
        http.Request('POST', Uri.parse('https://api.example.com/v1/stream'))
          ..body = '',
      );

      final response = await responseFuture;
      final received = <List<int>>[];
      final sub = response.stream.listen(received.add);

      controller
        ..add(Uint8List.fromList(utf8.encode('data: chunk1\n\n')))
        ..add(Uint8List.fromList(utf8.encode('data: chunk2\n\n')));
      await Future<void>.delayed(Duration.zero);

      expect(received.length, 2);
      expect(utf8.decode(received[0]), 'data: chunk1\n\n');
      expect(utf8.decode(received[1]), 'data: chunk2\n\n');

      await controller.close();
      await sub.cancel();
    });

    test('4xx 不抛错，状态码原样返回', () async {
      final adapter = _RecordingAdapter((_, __) async {
        return ResponseBody.fromString('unauthorized', 401,
            headers: {}, statusMessage: 'Unauthorized');
      });
      final client = DioBackedHttpClient(adapter);

      final response = await client.get(Uri.parse('https://api.example.com/x'));
      expect(response.statusCode, 401);
      expect(response.reasonPhrase, 'Unauthorized');
      expect(response.body, 'unauthorized');
    });

    test('多值响应头按逗号合并', () async {
      final adapter = _RecordingAdapter((_, __) async {
        return ResponseBody.fromString('ok', 200, headers: {
          'set-cookie': ['a=1', 'b=2'],
        });
      });
      final client = DioBackedHttpClient(adapter);

      final response = await client.get(Uri.parse('https://api.example.com/x'));
      expect(response.headers['set-cookie'], 'a=1, b=2');
    });

    test('DioException 转为 http.ClientException', () async {
      final adapter = _RecordingAdapter((options, _) async {
        throw DioException(
          requestOptions: options,
          message: 'connection refused',
          type: DioExceptionType.connectionError,
        );
      });
      final client = DioBackedHttpClient(adapter);

      expect(
        () => client.get(Uri.parse('https://api.example.com/x')),
        throwsA(isA<http.ClientException>()),
      );
    });

    test('close() 后再发请求抛 ClientException', () async {
      final adapter = _RecordingAdapter((_, __) async {
        return ResponseBody.fromString('', 200, headers: {});
      });
      final client = DioBackedHttpClient(adapter);
      client.close();

      expect(
        () => client.get(Uri.parse('https://api.example.com/x')),
        throwsA(isA<http.ClientException>()),
      );
      expect(adapter.closed, isTrue);
    });

    test('close() 触发透传的 cancelFuture 打断卡死请求，且重复调用幂等', () async {
      final fetchStarted = Completer<void>();
      var cancelSignaled = false;
      final adapter = _CancellableAdapter(
        onFetch: (options, cancelFuture) {
          fetchStarted.complete();
          final completer = Completer<ResponseBody>();
          cancelFuture?.whenComplete(() {
            cancelSignaled = true;
            if (!completer.isCompleted) {
              completer.completeError(
                DioException.requestCancelled(
                  requestOptions: options,
                  reason: 'client closed',
                ),
              );
            }
          });
          return completer.future;
        },
      );
      final client = DioBackedHttpClient(adapter);

      final pending = client.get(Uri.parse('https://api.example.com/stream'));
      await fetchStarted.future;
      expect(cancelSignaled, isFalse);

      client.close();
      client.close();

      await expectLater(pending, throwsA(isA<http.ClientException>()));
      expect(cancelSignaled, isTrue);
      expect(adapter.closeCount, 1);
      expect(client.activeCancelCountForTest, 0);
    });

    test('长期复用 client 连续多次请求完成后活跃取消句柄归零且各请求 cancelFuture 独立',
        () async {
      final seenCancelFutures = <Future<void>>[];
      var callIndex = 0;
      final adapter = _CancellableAdapter(
        onFetch: (options, cancelFuture) async {
          seenCancelFutures.add(cancelFuture!);
          callIndex++;
          if (callIndex == 2) {
            throw DioException.connectionError(
              requestOptions: options,
              reason: 'transient error',
            );
          }
          if (options.path.endsWith('/images/generations')) {
            return ResponseBody.fromString(
              '{"data":[],"usage":{"input_tokens_details":{}}}',
              200,
              headers: {
                'content-type': ['application/json'],
              },
            );
          }
          return ResponseBody.fromString('ok-$callIndex', 200);
        },
      );
      final client = DioBackedHttpClient(adapter);
      addTearDown(client.close);

      final r1 = await client.get(Uri.parse('https://api.example.com/v1/a'));
      expect(r1.body, 'ok-1');
      expect(client.activeCancelCountForTest, 0);

      await expectLater(
        client.get(Uri.parse('https://api.example.com/v1/fail')),
        throwsA(isA<http.ClientException>()),
      );
      expect(client.activeCancelCountForTest, 0);

      final r3 = await client.post(
        Uri.parse('https://api.example.com/v1/images/generations'),
        body: '{}',
      );
      expect(r3.statusCode, 200);
      expect(client.activeCancelCountForTest, 0);

      // 每次请求拿到彼此独立的 cancelFuture，避免长期复用累积监听
      expect(seenCancelFutures, hasLength(3));
      expect(identical(seenCancelFutures[0], seenCancelFutures[1]), isFalse);
      expect(identical(seenCancelFutures[1], seenCancelFutures[2]), isFalse);
    });

    test('流式响应进行中保留取消句柄，中途 close() 可触发取消；自然结束或取消订阅后句柄归零',
        () async {
      final stream1 = StreamController<Uint8List>();
      final stream2 = StreamController<Uint8List>();
      final stream3 = StreamController<Uint8List>();
      var stream3CancelSignaled = false;
      var seq = 0;

      final adapter = _CancellableAdapter(
        onFetch: (_, cancelFuture) async {
          seq++;
          if (seq == 1) {
            return ResponseBody(stream1.stream, 200);
          }
          if (seq == 2) {
            return ResponseBody(stream2.stream, 200);
          }
          cancelFuture?.whenComplete(() {
            stream3CancelSignaled = true;
            if (!stream3.isClosed) {
              stream3
                ..addError(Exception('aborted'))
                ..close();
            }
          });
          return ResponseBody(stream3.stream, 200);
        },
      );
      final client = DioBackedHttpClient(adapter);

      // 1. 自然消费完毕后句柄归零
      final resp1 = await client.send(
        http.Request('GET', Uri.parse('https://api.example.com/s1')),
      );
      expect(client.activeCancelCountForTest, 1);
      final done1 = resp1.stream.drain<void>();
      stream1.add(Uint8List.fromList(utf8.encode('chunk')));
      await stream1.close();
      await done1;
      expect(client.activeCancelCountForTest, 0);

      // 2. 下游主动取消订阅后句柄归零
      final resp2 = await client.send(
        http.Request('GET', Uri.parse('https://api.example.com/s2')),
      );
      expect(client.activeCancelCountForTest, 1);
      final sub2 = resp2.stream.listen((_) {});
      await sub2.cancel();
      expect(client.activeCancelCountForTest, 0);
      await stream2.close();

      // 3. 流式传输中途调用 close() 仍能触发该流对应的 cancelFuture
      final resp3 = await client.send(
        http.Request('GET', Uri.parse('https://api.example.com/s3')),
      );
      expect(client.activeCancelCountForTest, 1);
      final errors = <Object>[];
      final done3 = Completer<void>();
      resp3.stream.listen(
        (_) {},
        onError: errors.add,
        onDone: done3.complete,
      );

      client.close();
      await done3.future;

      expect(stream3CancelSignaled, isTrue);
      expect(errors, hasLength(1));
      expect(client.activeCancelCountForTest, 0);
    });

    test('响应头 Content-Length 为 -1 时视为未知长度正常透传，消费完毕后取消句柄归零', () async {
      final adapter = _CancellableAdapter(
        onFetch: (_, __) async => ResponseBody.fromString(
          'hello',
          200,
          headers: {
            'content-length': ['-1'],
          },
        ),
      );
      final client = DioBackedHttpClient(adapter);
      addTearDown(client.close);

      final response = await client.send(
        http.Request('GET', Uri.parse('https://api.example.com/unknown-len')),
      );
      expect(response.contentLength, isNull);
      expect(await response.stream.bytesToString(), 'hello');
      expect(client.activeCancelCountForTest, 0);
    });

    test('StreamedResponse 构造抛错时，send() 抛错后且 close() 前活跃取消句柄已归零并取消上游',
        () async {
      var cancelSignaled = false;
      var upstreamCancelled = false;
      final upstream = StreamController<Uint8List>(
        onCancel: () {
          upstreamCancelled = true;
        },
      );
      final adapter = _CancellableAdapter(
        onFetch: (_, cancelFuture) async {
          cancelFuture?.whenComplete(() {
            cancelSignaled = true;
          });
          // statusCode < 100 会触发 http.StreamedResponse 构造抛出 ArgumentError
          return ResponseBody(upstream.stream, 99);
        },
      );
      final client = DioBackedHttpClient(adapter);
      addTearDown(() async {
        await upstream.close();
        client.close();
      });

      await expectLater(
        client.send(
          http.Request('GET', Uri.parse('https://api.example.com/bad-status')),
        ),
        throwsArgumentError,
      );
      await Future<void>.delayed(Duration.zero);

      expect(client.activeCancelCountForTest, 0);
      expect(cancelSignaled, isTrue);
      expect(upstreamCancelled, isTrue);
    });

    test('StreamedResponse 构造抛错且上游 onCancel 异步抛错时，保留原 ArgumentError 且 Zone 零未捕获异常',
        () async {
      final zoneErrors = <Object>[];
      var cancelSignaled = false;
      var upstreamCancelCalled = false;
      Object? caughtError;
      late DioBackedHttpClient client;
      late StreamController<Uint8List> upstream;

      await runZonedGuarded<Future<void>>(
        () async {
          upstream = StreamController<Uint8List>(
            onCancel: () {
              upstreamCancelCalled = true;
              return Future<void>.error(StateError('async cancel boom'));
            },
          );
          final adapter = _CancellableAdapter(
            onFetch: (_, cancelFuture) async {
              cancelFuture?.whenComplete(() {
                cancelSignaled = true;
              });
              return ResponseBody(upstream.stream, 99);
            },
          );
          client = DioBackedHttpClient(adapter);

          try {
            await client.send(
              http.Request(
                'GET',
                Uri.parse('https://api.example.com/bad-status-async-cancel'),
              ),
            );
          } catch (e) {
            caughtError = e;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        },
        (error, _) => zoneErrors.add(error),
      );

      addTearDown(() {
        if (!upstream.isClosed) unawaited(upstream.close());
        client.close();
      });

      expect(caughtError, isA<ArgumentError>());
      expect(client.activeCancelCountForTest, 0);
      expect(cancelSignaled, isTrue);
      expect(upstreamCancelCalled, isTrue);
      expect(zoneErrors, isEmpty);
    });
  });
}

class _CancellableAdapter implements HttpClientAdapter {
  _CancellableAdapter({required this.onFetch});

  final Future<ResponseBody> Function(
    RequestOptions options,
    Future<void>? cancelFuture,
  ) onFetch;

  int closeCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) {
    return onFetch(options, cancelFuture);
  }

  @override
  void close({bool force = false}) {
    closeCount++;
  }
}
