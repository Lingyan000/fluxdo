import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/native/network_event_port.dart';
import 'package:fluxdo/services/network/core/net_core_bindings.dart';
import 'package:fluxdo/services/network/core/net_core_http_adapter.dart';
import 'package:fluxdo/services/network/core/network_health_monitor.dart';
import 'package:fluxdo/services/network/flux_request_spec.dart';

void main() {
  late NetworkHealthMonitor monitor;
  late List<Map<String, dynamic>> events;
  late DateTime now;
  final forum = Uri.parse('https://forum.test/topic?token=secret');

  setUp(() {
    now = DateTime.utc(2026, 11, 9);
    events = [];
    monitor = NetworkHealthMonitor(now: () => now, write: events.add);
  });
  tearDown(() => monitor.dispose());

  test('并发故障只记开始和恢复汇总，403 也证明传输已响应', () {
    final attempts = List.generate(12, (_) => monitor.begin(forum));
    for (final attempt in attempts.reversed) {
      monitor.failed(attempt, kind: 'connectionTimeout');
    }
    expect(events, hasLength(1));
    expect(monitor.problem?.failures, 12);
    now = now.add(const Duration(seconds: 20));
    final next = monitor.begin(forum, traceId: 'trace', requestId: 42);
    monitor.headers(next, statusCode: 403, protocol: 'HTTP/2', connectMs: 50);
    expect(monitor.problem?.failures, 12);
    monitor.completed(next);
    expect(monitor.problem, isNull);
    expect(monitor.forOrigin(forum)?.responded, isTrue);
    expect(events.last['event'], 'transport_recovered');
    expect(events.last['failureCount'], 12);
    expect(events.last['episodeMs'], 20000);
    expect(events.last['statusCode'], 403);
    expect(events.last['coreRequestId'], 42);
    expect(events.toString(), isNot(contains('secret')));
    expect(events.toString(), isNot(contains('/topic')));
  });

  test('切网清空观测，旧请求不能重报故障或伪报恢复', () {
    final old = monitor.begin(forum);
    monitor.failed(old, kind: 'connectionError');
    monitor.reset(reason: 'network_changed');
    monitor.completed(old);
    monitor.failed(old, kind: 'connectionError');
    expect(monitor.forOrigin(forum), isNull);
    expect(events.map((e) => e['event']), [
      'transport_failure_started',
      'transport_observation_reset',
    ]);
  });

  test('迟到的旧成功不覆盖新失败，迟到旧失败也不覆盖新成功', () {
    final old = monitor.begin(forum);
    final newer = monitor.begin(forum);
    monitor.failed(newer, kind: 'connectionTimeout');
    monitor.completed(old);
    expect(monitor.problem, isNotNull);
    final latest = monitor.begin(forum);
    monitor.completed(latest);
    monitor.completed(old);
    monitor.failed(newer, kind: 'connectionTimeout');
    expect(monitor.problem, isNull);
    expect(events, hasLength(2));
  });

  test('响应体故障单独标记，不把收到头当作下载已恢复', () {
    final old = monitor.begin(forum);
    monitor.headers(old, statusCode: 200);
    monitor.failed(old, kind: 'receiveTimeout');
    expect(events.single['failurePhase'], 'response_body');
    final next = monitor.begin(forum);
    monitor.headers(next, statusCode: 200);
    expect(monitor.problem, isNotNull);
    monitor.completed(next);
    expect(monitor.problem, isNull);
  });

  test('长轮询中断保留连接、接收进度和脱敏原因，数据块不伪报恢复', () {
    monitor.failed(monitor.begin(forum), kind: 'connectionError');
    final polling = monitor.begin(
      forum,
      requestId: 38,
      requestTag: 'message-bus',
      isSilent: true,
    );
    monitor.headers(
      polling,
      statusCode: 200,
      protocol: '2.0',
      connectionId: 7,
      reused: true,
      connectMs: 0,
      ttfbMs: 252,
    );
    var notifications = 0;
    monitor.addListener(() => notifications++);
    monitor.received(polling, 12);
    monitor.received(polling, 0);
    monitor.received(polling, 8);
    expect(notifications, 0);
    expect(monitor.problem?.failures, 1);
    expect(events, hasLength(1));
    monitor.completed(polling);
    expect(monitor.problem, isNull);

    final next = monitor.begin(
      forum,
      requestId: 39,
      requestTag: 'message-bus',
      isSilent: true,
    );
    monitor.headers(next, statusCode: 200, connectionId: 7, reused: true);
    monitor.received(next, 20);
    monitor.failed(
      next,
      kind: 'connectionError',
      coreErrorKind: 'io',
      error: 'stream reset https://forum.test/poll?token=secret',
    );
    final failure = events.last;
    expect(failure['coreErrorKind'], 'io');
    expect(failure['error'], 'stream reset https://forum.test/poll');
    expect(failure['connectionId'], 7);
    expect(failure['connReused'], isTrue);
    expect(failure['requestTag'], 'message-bus');
    expect(failure['isSilent'], isTrue);
    expect(failure['receivedBytes'], 20);
    expect(failure['receivedChunks'], 1);
    expect(failure['bodyIdleMs'], greaterThanOrEqualTo(0));
    expect(events.toString(), isNot(contains('secret')));
  });

  test('响应体还未收到数据时同样记录等待时间，建连错误不带正文计时', () {
    monitor.failed(monitor.begin(forum), kind: 'connectionError');
    expect(events.single.containsKey('bodyIdleMs'), isFalse);
    monitor.reset(reason: 'test');
    final observation = monitor.begin(forum);
    monitor.headers(observation, statusCode: 200);
    monitor.failed(observation, kind: 'receiveTimeout');
    expect(events.last['receivedBytes'], 0);
    expect(events.last['receivedChunks'], 0);
    expect(events.last['bodyIdleMs'], greaterThanOrEqualTo(0));
  });

  test('正常请求不重复通知和记日志，用户取消不报故障', () {
    var notifications = 0;
    monitor.addListener(() => notifications++);
    for (var i = 0; i < 1000; i++) {
      final observation = monitor.begin(forum);
      monitor.headers(observation, statusCode: 200);
      monitor.completed(observation);
    }
    monitor.failed(monitor.begin(forum), kind: 'cancelled');
    expect(notifications, 1);
    expect(events, isEmpty);
    expect(monitor.problem, isNull);
  });

  test('观测存储有界，端口隔离，淘汰只结束记录不声称恢复', () {
    monitor.failed(monitor.begin(forum), kind: 'connectionError');
    for (var i = 0; i < NetworkHealthMonitor.maxOrigins; i++) {
      monitor.completed(monitor.begin(Uri.parse('https://host$i.test/')));
    }
    expect(monitor.forOrigin(forum), isNull);
    expect(events.last['event'], 'transport_observation_reset');
    expect(events.last['reason'], 'capacity');
    monitor.failed(monitor.begin(forum), kind: 'badCertificate');
    monitor.completed(monitor.begin(Uri.parse('https://forum.test:8443/')));
    expect(monitor.forOrigin(forum)?.failures, 1);
  });

  test('discard() 从在途表移除且不计故障不误报恢复，重复调用幂等', () {
    var notifications = 0;
    monitor.addListener(() => notifications++);
    final versionBefore = monitor.recentRequestsVersion.value;

    final obs = monitor.begin(forum, requestTag: 'message-bus', isSilent: true);
    monitor.received(obs, 128);
    expect(monitor.activeRequests, hasLength(1));

    monitor.discard(obs);
    expect(monitor.activeRequests, isEmpty);
    expect(monitor.totalReceivedBytes, 128);
    expect(monitor.recentRequests, isEmpty);
    expect(monitor.problem, isNull);
    expect(events, isEmpty);
    expect(notifications, 0);
    final versionAfterDiscard = monitor.recentRequestsVersion.value;
    expect(versionAfterDiscard, greaterThan(versionBefore));

    // 重复调用 discard 不再重复累加字节或递增版本号
    monitor.discard(obs);
    expect(monitor.totalReceivedBytes, 128);
    expect(monitor.recentRequestsVersion.value, versionAfterDiscard);
  });

  test('每个 observation 仅接受第一个终态（completed/failed/discard 交叉顺序互斥幂等）', () {
    // 1. discard 在前，后续 completed / failed 均被忽略
    final discarded = monitor.begin(forum);
    monitor.received(discarded, 64);
    monitor.discard(discarded);
    final versionAfterDiscard = monitor.recentRequestsVersion.value;
    monitor.completed(discarded);
    monitor.failed(discarded, kind: 'connectionError');
    expect(monitor.activeRequests, isEmpty);
    expect(monitor.recentRequests, isEmpty);
    expect(monitor.totalReceivedBytes, 64);
    expect(monitor.problem, isNull);
    expect(events, isEmpty);
    expect(monitor.recentRequestsVersion.value, versionAfterDiscard);

    // 2. completed 在前，后续 failed / discard / received 均被忽略
    final succeeded = monitor.begin(forum);
    monitor.received(succeeded, 100);
    monitor.completed(succeeded);
    final versionAfterComplete = monitor.recentRequestsVersion.value;
    monitor.received(succeeded, 50);
    monitor.failed(succeeded, kind: 'receiveTimeout');
    monitor.discard(succeeded);
    expect(monitor.activeRequests, isEmpty);
    expect(monitor.recentRequests, hasLength(1));
    expect(monitor.recentRequests.single.failed, isFalse);
    expect(monitor.totalReceivedBytes, 164);
    expect(monitor.problem, isNull);
    expect(events, isEmpty);
    expect(monitor.recentRequestsVersion.value, versionAfterComplete);

    // 3. failed 在前，后续 completed / discard / headers 均被忽略（不伪报恢复、不重复写历史）
    final failedObs = monitor.begin(forum);
    monitor.received(failedObs, 36);
    monitor.failed(failedObs, kind: 'connectionError');
    final versionAfterFail = monitor.recentRequestsVersion.value;
    monitor.headers(failedObs, statusCode: 200);
    monitor.completed(failedObs);
    monitor.discard(failedObs);
    expect(monitor.activeRequests, isEmpty);
    expect(monitor.recentRequests, hasLength(2));
    expect(monitor.recentRequests.first.failed, isTrue);
    expect(monitor.totalReceivedBytes, 200);
    expect(monitor.problem?.failures, 1);
    expect(events.map((e) => e['event']), ['transport_failure_started']);
    expect(monitor.recentRequestsVersion.value, versionAfterFail);
  });

  group('NetCoreHttpAdapter 在途观测清理', () {
    late _FakeNetCoreBindings fakeBindings;
    late NetCoreHttpAdapter adapter;

    setUp(() {
      fakeBindings = _FakeNetCoreBindings();
      adapter = NetCoreHttpAdapter(
        bindings: fakeBindings,
        healthMonitor: monitor,
      );
    });

    tearDown(() {
      NetCoreHttpAdapter.releaseEventHost();
    });

    test('取消错误从 _inFlight 移除且不计为连通性故障', () async {
      final options = RequestOptions(path: 'https://forum.test/topics');
      final headFuture = adapter.fetch(options, null, null);
      final id = options.extra['coreRequestId'] as int;
      expect(monitor.activeRequests, hasLength(1));

      NetCoreHttpAdapter.dispatchErrorForTest(
        id,
        '{"kind":"cancelled","message":"aborted by caller"}',
      );
      await expectLater(
        headFuture,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );

      expect(monitor.activeRequests, isEmpty);
      expect(monitor.problem, isNull);
      expect(events, isEmpty);
    });

    test('长轮询静默 receiveTimeout 从 _inFlight 移除且不计为连通性故障', () async {
      final options = RequestOptions(
        path: 'https://forum.test/message-bus/abc/poll',
        extra: {FluxRequestKeys.isSilent: true},
      );
      final headFuture = adapter.fetch(options, null, null);
      final id = options.extra['coreRequestId'] as int;
      expect(monitor.activeRequests, hasLength(1));

      NetCoreHttpAdapter.dispatchErrorForTest(
        id,
        '{"kind":"receive_timeout","message":"poll timeout"}',
      );
      await expectLater(
        headFuture,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.receiveTimeout,
          ),
        ),
      );

      expect(monitor.activeRequests, isEmpty);
      expect(monitor.problem, isNull);
      expect(events, isEmpty);
    });

    test('普通非静默 receiveTimeout 移出 _inFlight 并正常记录连通性故障', () async {
      final options = RequestOptions(path: 'https://forum.test/latest.json');
      final headFuture = adapter.fetch(options, null, null);
      final id = options.extra['coreRequestId'] as int;
      expect(monitor.activeRequests, hasLength(1));

      NetCoreHttpAdapter.dispatchErrorForTest(
        id,
        '{"kind":"receive_timeout","message":"read timeout"}',
      );
      await expectLater(headFuture, throwsA(isA<DioException>()));

      expect(monitor.activeRequests, isEmpty);
      expect(monitor.problem?.failures, 1);
      expect(monitor.recentRequests.single.failed, isTrue);
    });

    test('消费方放弃响应体（abandon）时取消核心请求并从 _inFlight 移除', () async {
      // 先记一次已有故障，确认 abandon 既不会增加故障也不会误报恢复
      monitor.failed(monitor.begin(forum), kind: 'connectionError');
      expect(monitor.problem?.failures, 1);

      final options = RequestOptions(path: 'https://forum.test/stream');
      final headFuture = adapter.fetch(options, null, null);
      final id = options.extra['coreRequestId'] as int;
      expect(monitor.activeRequests, hasLength(1));

      NetCoreHttpAdapter.dispatchHeadForTest(
        id,
        '{"status":200,"headers":[["content-type","text/event-stream"]]}',
      );
      final body = await headFuture;
      final sub = body.stream.listen((_) {});
      await sub.cancel();

      expect(fakeBindings.cancelledIds, contains(id));
      expect(monitor.activeRequests, isEmpty);
      expect(monitor.problem?.failures, 1);
    });

    test('releaseEventHost 释放全部在途请求时均移出 _inFlight 且不误报故障', () async {
      final options = RequestOptions(path: 'https://forum.test/pending');
      final headFuture = adapter.fetch(options, null, null);
      expect(monitor.activeRequests, hasLength(1));

      NetCoreHttpAdapter.releaseEventHost();
      await expectLater(headFuture, throwsA(isA<DioException>()));

      expect(monitor.activeRequests, isEmpty);
      expect(monitor.problem, isNull);
    });
  });
}

class _FakeNetCoreBindings implements NetCoreBindings {
  int _nextId = 0;
  final List<int> cancelledIds = [];

  @override
  bool get isAvailable => true;

  @override
  NetworkEventPort registerEventHost(NetworkEventHandler onEvent) =>
      NetworkEventPort(
        register: (_) => 1,
        unregister: (_) {},
        acknowledge: (_, _) {},
        onEvent: onEvent,
      );

  @override
  int requestStart(String metaJson) => ++_nextId;

  @override
  void requestCancel(int id) {
    cancelledIds.add(id);
  }

  @override
  void requestPause(int id) {}

  @override
  void requestResume(int id) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
