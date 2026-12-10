import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/message_bus_service.dart';

void main() {
  group('MessageBusService.extractNextChunkForTest', () {
    test('按 \\r\\n|\\r\\n 切出完整 chunk', () {
      const input = '[{"channel":"/a","message_id":1,"data":null}]\r\n|\r\n[]\r\n|\r\n';
      final first = MessageBusService.extractNextChunkForTest(input, 0)!;
      expect(first.payload, '[{"channel":"/a","message_id":1,"data":null}]');
      expect(first.endOffset, isPositive);

      final second = MessageBusService.extractNextChunkForTest(input, first.endOffset)!;
      expect(second.payload, '[]');

      expect(
        MessageBusService.extractNextChunkForTest(input, second.endOffset),
        isNull,
      );
    });

    test('内容里的 \\r\\n||\\r\\n 还原为 \\r\\n|\\r\\n,不会被当成分隔符', () {
      const escaped = 'A\r\n||\r\nB';
      final input = '$escaped\r\n|\r\n';
      final slice = MessageBusService.extractNextChunkForTest(input, 0)!;
      expect(slice.payload, 'A\r\n|\r\nB');
    });

    test('普通竖线不会被误判为分隔符', () {
      const payload = '[{"channel":"/a","data":"one|two|three"}]';
      final input = '$payload\r\n|\r\n';
      final slice = MessageBusService.extractNextChunkForTest(input, 0)!;
      expect(slice.payload, payload);
    });

    test('没有完整分隔符时返回 null', () {
      expect(
        MessageBusService.extractNextChunkForTest('partial chunk only', 0),
        isNull,
      );
    });
  });

  group('MessageBusService.computeNextDelayForTest', () {
    final bus = MessageBusService();
    final earlier = DateTime.now().subtract(const Duration(milliseconds: 500));

    test('429 时尊重 Retry-After,最小 15s', () {
      final delay = bus.computeNextDelayForTest(
        rateLimited: true,
        rateLimitedSeconds: 5,
        abortedByClient: false,
        requestFailed: false,
        gotData: false,
        inBackground: false,
        startedAt: earlier,
      );
      expect(delay, const Duration(seconds: 15));
    });

    test('429 且 Retry-After 大于 15s,使用 Retry-After 值', () {
      final delay = bus.computeNextDelayForTest(
        rateLimited: true,
        rateLimitedSeconds: 60,
        abortedByClient: false,
        requestFailed: false,
        gotData: false,
        inBackground: false,
        startedAt: earlier,
      );
      expect(delay, const Duration(seconds: 60));
    });

    test('客户端 abort 100ms 后立即重试', () {
      final delay = bus.computeNextDelayForTest(
        rateLimited: false,
        abortedByClient: true,
        requestFailed: false,
        gotData: false,
        inBackground: false,
        startedAt: earlier,
      );
      expect(delay, const Duration(milliseconds: 100));
    });

    test('long poll 收到数据 100ms 后立即继续', () {
      final delay = bus.computeNextDelayForTest(
        rateLimited: false,
        abortedByClient: false,
        requestFailed: false,
        gotData: true,
        inBackground: false,
        startedAt: earlier,
      );
      expect(delay, const Duration(milliseconds: 100));
    });

    test('无数据返回时按 callbackInterval - elapsed 补足', () {
      final startedAt = DateTime.now().subtract(const Duration(milliseconds: 500));
      final delay = bus.computeNextDelayForTest(
        rateLimited: false,
        abortedByClient: false,
        requestFailed: false,
        gotData: false,
        inBackground: false,
        startedAt: startedAt,
      );
      // 默认 callbackInterval = 3s,elapsed ~500ms,应在 2.4s~2.6s 区间
      expect(delay, greaterThan(const Duration(seconds: 2)));
      expect(delay, lessThanOrEqualTo(const Duration(seconds: 3)));
    });

    test('剩余时间小于 100ms 时退化为 100ms 下限', () {
      final startedAt = DateTime.now().subtract(const Duration(seconds: 60));
      final delay = bus.computeNextDelayForTest(
        rateLimited: false,
        abortedByClient: false,
        requestFailed: false,
        gotData: false,
        inBackground: false,
        startedAt: startedAt,
      );
      expect(delay, const Duration(milliseconds: 100));
    });

    test('后台模式使用 backgroundCallbackInterval', () {
      final startedAt = DateTime.now();
      final delay = bus.computeNextDelayForTest(
        rateLimited: false,
        abortedByClient: false,
        requestFailed: false,
        gotData: false,
        inBackground: true,
        startedAt: startedAt,
      );
      // 默认 backgroundCallbackInterval = 60s,elapsed 接近 0,应该 > 55s
      expect(delay, greaterThan(const Duration(seconds: 55)));
      expect(delay, lessThanOrEqualTo(const Duration(seconds: 60)));
    });
  });

  group('MessageBusService 流式 UTF-8 与位点推进', () {
    testWidgets('多字节中文跨 chunk 边界时流式解码完整还原', (tester) async {
      final adapter = _ChunkedTestAdapter();
      final dio = Dio(BaseOptions(baseUrl: 'https://example.test'))
        ..httpClientAdapter = adapter;
      final bus = MessageBusService.withDio(dio);
      addTearDown(() async {
        bus.dispose();
        dio.close(force: true);
        await tester.pump(Duration.zero);
      });

      final received = <MessageBusMessage>[];
      bus.subscribeWithMessageId('/topic/42', received.add, 10);
      await tester.pump(Duration.zero);

      final req = adapter.requests.single;
      expect(req.payload['/topic/42'], '10');

      final rawBytes = utf8.encode(
        '[{"channel":"/topic/42","message_id":11,"data":{"text":"你好世界🚀"}}]\r\n|\r\n',
      );
      // 故意在多字节 UTF-8 字符内部切断（每 2 字节一片）
      for (var i = 0; i < rawBytes.length; i += 2) {
        final end = i + 2 > rawBytes.length ? rawBytes.length : i + 2;
        req.body.add(Uint8List.fromList(rawBytes.sublist(i, end)));
      }
      await tester.pump(Duration.zero);

      expect(received, hasLength(1));
      expect(received.single.messageId, 11);
      expect((received.single.data as Map<String, dynamic>)['text'], '你好世界🚀');
      expect(bus.lastMessageIdFor('/topic/42'), 11);
    });

    testWidgets('advanceLastMessageId 只单调推进且不重复注册回调', (tester) async {
      final adapter = _ChunkedTestAdapter();
      final dio = Dio(BaseOptions(baseUrl: 'https://example.test'))
        ..httpClientAdapter = adapter;
      final bus = MessageBusService.withDio(dio);
      addTearDown(() async {
        bus.dispose();
        dio.close(force: true);
        await tester.pump(Duration.zero);
      });

      var calls = 0;
      bus.subscribeWithMessageId('/topic/99', (_) => calls++, 20);
      bus.advanceLastMessageId('/topic/99', 15);
      expect(bus.lastMessageIdFor('/topic/99'), 20);

      bus.advanceLastMessageId('/topic/99', 25);
      expect(bus.lastMessageIdFor('/topic/99'), 25);

      await tester.pump(Duration.zero);
      final req = adapter.requests.single;
      req.body.add(
        Uint8List.fromList(
          utf8.encode(
            '[{"channel":"/topic/99","message_id":26,"data":{"type":"created","id":500}}]\r\n|\r\n',
          ),
        ),
      );
      await tester.pump(Duration.zero);
      expect(calls, 1);
      expect(bus.lastMessageIdFor('/topic/99'), 26);
    });
  });

  group('MessageBusService Dio 生命周期与归属管理', () {
    test('外部传入的 Dio 在 configure 覆写和 dispose 时都不会被误关', () {
      final externalAdapter = _CloseTrackingAdapter();
      final externalDio = Dio()..httpClientAdapter = externalAdapter;
      final createdAdapters = <_CloseTrackingAdapter>[];

      final bus = MessageBusService.withDio(
        externalDio,
        dioFactory: ({baseUrl, sharedSessionKey}) {
          final adapter = _CloseTrackingAdapter();
          createdAdapters.add(adapter);
          return Dio(BaseOptions(baseUrl: baseUrl ?? 'https://main.test'))
            ..httpClientAdapter = adapter;
        },
      );

      // 首次 configure：外部 Dio 不应被关闭，同时建出第 1 个自建 Dio
      bus.configure(
        baseUrl: 'https://mb1.test',
        sharedSessionKey: 'key-1',
      );
      expect(externalAdapter.closeCalls, 0);
      expect(createdAdapters, hasLength(1));
      expect(createdAdapters[0].closeCalls, 0);

      // 参数未变化：不重建、不关闭
      bus.configure(
        baseUrl: 'https://mb1.test',
        sharedSessionKey: 'key-1',
      );
      expect(createdAdapters, hasLength(1));
      expect(createdAdapters[0].closeCalls, 0);

      // 切换到新域名：应以 force=false 关闭第 1 个自建 Dio，并建出第 2 个
      bus.configure(
        baseUrl: 'https://mb2.test',
        sharedSessionKey: 'key-2',
      );
      expect(externalAdapter.closeCalls, 0);
      expect(createdAdapters, hasLength(2));
      expect(createdAdapters[0].closeCalls, 1);
      expect(createdAdapters[0].lastForce, isFalse);
      expect(createdAdapters[1].closeCalls, 0);

      // 恢复主站轮询（baseUrl == null）：关闭第 2 个自建 Dio，建出第 3 个
      bus.configure(baseUrl: null, sharedSessionKey: null);
      expect(createdAdapters, hasLength(3));
      expect(createdAdapters[1].closeCalls, 1);
      expect(createdAdapters[1].lastForce, isFalse);
      expect(createdAdapters[2].closeCalls, 0);

      // dispose 关闭最后一个自建 Dio，且外部 Dio 依然未被误关
      bus.dispose();
      bus.dispose();
      expect(externalAdapter.closeCalls, 0);
      expect(createdAdapters[2].closeCalls, 1);
      expect(createdAdapters[2].lastForce, isTrue);

      // dispose 后再次 configure 不再创建新的 Dio
      bus.configure(baseUrl: 'https://mb3.test');
      expect(createdAdapters, hasLength(3));

      externalDio.close(force: true);
    });

    test('仅持有外部 Dio 时 dispose 不会关闭外部 Dio', () {
      final externalAdapter = _CloseTrackingAdapter();
      final externalDio = Dio()..httpClientAdapter = externalAdapter;
      final bus = MessageBusService.withDio(externalDio);

      bus.dispose();
      expect(externalAdapter.closeCalls, 0);

      externalDio.close(force: true);
    });

    test('自建初始 Dio 在 configure 与 dispose 时均正确关闭', () {
      final initialAdapter = _CloseTrackingAdapter();
      final initialDio = Dio()..httpClientAdapter = initialAdapter;
      final createdAdapters = <_CloseTrackingAdapter>[];

      final bus = MessageBusService.withDio(
        initialDio,
        ownsDio: true,
        dioFactory: ({baseUrl, sharedSessionKey}) {
          final adapter = _CloseTrackingAdapter();
          createdAdapters.add(adapter);
          return Dio()..httpClientAdapter = adapter;
        },
      );

      bus.configure(baseUrl: 'https://mb.test');
      expect(initialAdapter.closeCalls, 1);
      expect(initialAdapter.lastForce, isFalse);
      expect(createdAdapters, hasLength(1));
      expect(createdAdapters.single.closeCalls, 0);

      bus.dispose();
      expect(createdAdapters.single.closeCalls, 1);
      expect(createdAdapters.single.lastForce, isTrue);
    });
  });
}

class _CloseTrackingAdapter implements HttpClientAdapter {
  int closeCalls = 0;
  bool? lastForce;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString('[]', 200);
  }

  @override
  void close({bool force = false}) {
    closeCalls++;
    lastForce = force;
  }
}

class _ChunkedTestAdapter implements HttpClientAdapter {
  final requests = <_ChunkedTestRequest>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final request = _ChunkedTestRequest(options);
    requests.add(request);
    return ResponseBody(request.body.stream, 200, onClose: request.body.close);
  }

  @override
  void close({bool force = false}) {
    for (final request in requests) {
      unawaited(request.body.close());
    }
  }
}

class _ChunkedTestRequest {
  _ChunkedTestRequest(this.options);

  final RequestOptions options;
  final body = StreamController<Uint8List>();
  Map<String, String> get payload =>
      Map<String, String>.from(options.data as Map);
}
