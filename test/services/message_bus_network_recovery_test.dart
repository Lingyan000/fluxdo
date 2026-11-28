import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/message_bus_service.dart';

void main() {
  testWidgets('恢复期间取消在途轮询并阻止新请求，放行后沿用消息序号和订阅', (tester) async {
    final harness = _PollingHarness(tester);
    final received = <int>[];
    harness.bus.subscribe('/a', (message) => received.add(message.messageId));
    await tester.pump(Duration.zero);
    final first = harness.adapter.requests.single;
    first.add('[{"channel":"/a","message_id":7,"data":null}]\r\n|\r\n');
    await tester.pump(Duration.zero);
    expect(received, [7]);

    harness.bus.enterBackgroundMode();
    final release = harness.bus.suspendForNetworkRecovery();
    expect(first.cancelled, isTrue);
    expect(harness.bus.isPolling, isFalse);
    harness.bus.subscribe('/b', (_) {});
    harness.bus.exitBackgroundMode();
    await tester.pump(const Duration(seconds: 60));
    expect(harness.adapter.requests, hasLength(1));

    release();
    await tester.pump(Duration.zero);
    expect(harness.bus.isPolling, isTrue);
    expect(harness.adapter.requests, hasLength(2));
    final resumed = harness.adapter.requests.last;
    expect(resumed.options.path, first.options.path);
    expect(resumed.payload, {'/a': '7', '/b': '-1', '__seq': '2'});
    expect(received, [7]);
  });

  testWidgets('重叠暂停只有最后一次释放才能续接，重复释放无副作用', (tester) async {
    final harness = _PollingHarness(tester);
    harness.bus.subscribe('/a', (_) {});
    await tester.pump(Duration.zero);

    final firstRelease = harness.bus.suspendForNetworkRecovery();
    final secondRelease = harness.bus.suspendForNetworkRecovery();
    firstRelease();
    firstRelease();
    await tester.pump(const Duration(seconds: 60));
    expect(harness.bus.isPolling, isFalse);
    expect(harness.adapter.requests, hasLength(1));

    secondRelease();
    secondRelease();
    await tester.pump(Duration.zero);
    expect(harness.adapter.requests, hasLength(2));
    expect(harness.bus.isPolling, isTrue);
  });

  testWidgets('立即暂停再放行，旧请求退出不能清掉新请求的取消令牌', (tester) async {
    final harness = _PollingHarness(tester);
    harness.bus.subscribe('/a', (_) {});
    await tester.pump(Duration.zero);

    final firstRelease = harness.bus.suspendForNetworkRecovery();
    firstRelease();
    await tester.pump(Duration.zero);
    expect(harness.adapter.requests, hasLength(2));
    final second = harness.adapter.requests.last;
    expect(second.cancelled, isFalse);

    final secondRelease = harness.bus.suspendForNetworkRecovery();
    expect(second.cancelled, isTrue);
    await tester.pump(Duration.zero);
    secondRelease();
    await tester.pump(Duration.zero);
    expect(harness.adapter.requests, hasLength(3));
  });

  testWidgets('等待下一轮期间暂停会取消定时等待，放行后只有一条轮询循环', (tester) async {
    final harness = _PollingHarness(tester);
    harness.bus.subscribe('/a', (_) {});
    await tester.pump(Duration.zero);
    final first = harness.adapter.requests.single;
    first.add('[]');
    unawaited(first.body.close());
    await tester.pump(Duration.zero);

    final release = harness.bus.suspendForNetworkRecovery();
    await tester.pump(const Duration(seconds: 60));
    expect(harness.adapter.requests, hasLength(1));
    release();
    await tester.pump(Duration.zero);
    expect(harness.adapter.requests, hasLength(2));
    await tester.pump(const Duration(seconds: 1));
    expect(harness.adapter.requests, hasLength(2));
  });

  testWidgets('暂停会撤销订阅刷新定时器，未订阅频道不会在恢复后被重新拉取', (tester) async {
    final harness = _PollingHarness(tester);
    harness.bus.subscribe('/a', (_) {});
    await tester.pump(Duration.zero);
    harness.bus.subscribe('/b', (_) {});
    final release = harness.bus.suspendForNetworkRecovery();
    harness.bus.unsubscribe('/a');
    release();
    await tester.pump(Duration.zero);
    expect(harness.adapter.requests, hasLength(2));
    final resumed = harness.adapter.requests.last;
    expect(resumed.payload, {'/b': '-1', '__seq': '2'});

    await tester.pump(const Duration(seconds: 1));
    expect(resumed.cancelled, isFalse);
    expect(harness.adapter.requests, hasLength(2));
  });

  testWidgets('暂停期间登出清空订阅，释放不能复活旧账号轮询', (tester) async {
    final harness = _PollingHarness(tester);
    harness.bus.subscribe('/old-user', (_) {});
    await tester.pump(Duration.zero);
    final release = harness.bus.suspendForNetworkRecovery();
    harness.bus.stopAll();
    release();
    await tester.pump(const Duration(seconds: 60));
    expect(harness.bus.isPolling, isFalse);
    expect(harness.adapter.requests, hasLength(1));

    harness.bus.subscribe('/new-user', (_) {});
    await tester.pump(Duration.zero);
    expect(harness.adapter.requests.last.payload, {
      '/new-user': '-1',
      '__seq': '2',
    });
  });

  testWidgets('服务销毁后释放暂停不能重新启动请求', (tester) async {
    final harness = _PollingHarness(tester);
    harness.bus.subscribe('/a', (_) {});
    await tester.pump(Duration.zero);
    final release = harness.bus.suspendForNetworkRecovery();
    harness.dispose();
    release();
    await tester.pump(const Duration(seconds: 60));
    expect(harness.bus.isPolling, isFalse);
    expect(harness.adapter.requests, hasLength(1));
  });
}

class _PollingHarness {
  _PollingHarness(WidgetTester tester) {
    dio = Dio(BaseOptions(baseUrl: 'https://example.test'))
      ..httpClientAdapter = adapter;
    bus = MessageBusService.withDio(dio);
    addTearDown(() async {
      dispose();
      await tester.pump(Duration.zero);
    });
  }

  final adapter = _PollingAdapter();
  late final Dio dio;
  late final MessageBusService bus;
  bool _disposed = false;

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    bus.dispose();
    dio.close(force: true);
  }
}

class _PollingAdapter implements HttpClientAdapter {
  final requests = <_PollRequest>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final request = _PollRequest(options);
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

class _PollRequest {
  _PollRequest(this.options);

  final RequestOptions options;
  final body = StreamController<Uint8List>();
  bool get cancelled => options.cancelToken!.isCancelled;
  Map<String, String> get payload =>
      Map<String, String>.from(options.data as Map);

  void add(String data) => body.add(Uint8List.fromList(utf8.encode(data)));
}
