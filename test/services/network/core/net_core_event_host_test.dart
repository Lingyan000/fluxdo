import 'dart:async';
import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/native/network_event_port.dart';
import 'package:fluxdo/services/network/core/net_core_bindings.dart';
import 'package:fluxdo/services/network/core/net_core_http_adapter.dart';

class _FakeBindings implements NetCoreBindings {
  int registerCalls = 0;
  bool rejectRegistration = false;
  bool throwOnRegistration = false;
  late SendPort _port;
  int _nextReceipt = 0;
  final _receipts = <int, Completer<void>>{};
  final acknowledgements = <(int, int)>[];
  int uploadAttempts = 0;
  final blocked = Completer<void>();
  final watched = <int>[];
  final written = <int, List<int>>{};
  final writable = <int>{};
  int watchResult = NetCoreBindings.writeWouldBlock;
  int uploadFinishes = 0;
  final List<int> unregisteredHosts = [];
  final List<Map<String, dynamic>> startedMeta = [];
  final List<int> cancelledRequests = [];
  int _nextHostId = 10;
  int _nextRequestId = 100;

  @override
  bool get isAvailable => true;

  @override
  String? lastInitError;

  @override
  NetworkEventPort registerEventHost(NetworkEventHandler onEvent) =>
      NetworkEventPort(
        register: (port) {
          registerCalls++;
          if (throwOnRegistration) throw StateError('测试注册异常');
          if (rejectRegistration) return 0;
          _port = port;
          return ++_nextHostId;
        },
        unregister: (hostId) {
          unregisteredHosts.add(hostId);
          for (final pending in _receipts.values) {
            pending.complete();
          }
          _receipts.clear();
        },
        acknowledge: (host, receipt) {
          acknowledgements.add((host, receipt));
          _receipts.remove(receipt)!.complete();
        },
        onEvent: onEvent,
      );

  // 用真实端口验证传输、丢弃和回执顺序。发送后立刻覆盖发送端的字节。
  Future<void> emit(int id, int kind, List<int> bytes) {
    final receipt = ++_nextReceipt;
    final ack = _receipts[receipt] = Completer<void>();
    final payload = Uint8List.fromList(bytes);
    _port.send([id, kind, receipt, payload]);
    payload.fillRange(0, payload.length, 0);
    return ack.future.timeout(const Duration(seconds: 3));
  }

  @override
  int requestWrite(int id, Uint8List chunk, int offset, int length) {
    uploadAttempts++;
    if (writable.remove(id)) {
      (written[id] ??= []).addAll(chunk.getRange(offset, offset + length));
      return 0;
    }
    return NetCoreBindings.writeWouldBlock;
  }

  @override
  int requestWatchWritable(int id) {
    watched.add(id);
    if (!blocked.isCompleted) blocked.complete();
    if (watchResult == 0) writable.add(id);
    return watchResult;
  }

  // 和原生可写事件一样不附带回执，随后用同一端口的消息确认分发完成。
  Future<void> notifyWritable(int id) {
    writable.add(id);
    _port.send([id, NetCoreEventKind.writable.code, 0, Uint8List(0)]);
    return emit(id, 255, []);
  }

  @override
  void requestFinish(int id) => uploadFinishes++;

  @override
  void requestResume(int id) {}

  @override
  int requestStart(String metaJson) {
    startedMeta.add(jsonDecode(metaJson) as Map<String, dynamic>);
    return ++_nextRequestId;
  }

  @override
  void requestCancel(int id) {
    cancelledRequests.add(id);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  tearDown(NetCoreHttpAdapter.releaseEventHost);

  test('当前 isolate 只注册一次，释放后取消在途请求并使用新宿主', () async {
    final bindings = _FakeBindings();

    final adapter = NetCoreHttpAdapter(bindings: bindings);
    final req1 = adapter.fetch(
      RequestOptions(path: 'https://linux.do/'),
      null,
      null,
    );
    final req2 = adapter.fetch(
      RequestOptions(path: 'https://linux.do/latest.json'),
      null,
      null,
    );

    expect(bindings.registerCalls, 1);
    expect(bindings.startedMeta, hasLength(2));
    expect(bindings.startedMeta[0]['host_id'], 11);
    expect(bindings.startedMeta[1]['host_id'], 11);

    NetCoreHttpAdapter.releaseEventHost();
    expect(bindings.unregisteredHosts, [11]);

    await expectLater(
      req1,
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    await expectLater(
      req2,
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );

    // 释放后再次发起请求会重新注册新 host_id，不复用已注销宿主。
    final req3 = adapter.fetch(
      RequestOptions(path: 'https://linux.do/categories.json'),
      null,
      null,
    );
    expect(bindings.registerCalls, 2);
    expect(bindings.startedMeta[2]['host_id'], 12);

    NetCoreHttpAdapter.releaseEventHost();
    await expectLater(req3, throwsA(isA<DioException>()));
  });

  test('注册失败或抛错不启动请求，也不缓存无效宿主', () async {
    final bindings = _FakeBindings()..rejectRegistration = true;
    final adapter = NetCoreHttpAdapter(bindings: bindings);
    Future<ResponseBody> send() =>
        adapter.fetch(RequestOptions(path: 'https://forum.test/'), null, null);

    await expectLater(send(), throwsStateError);
    bindings
      ..rejectRegistration = false
      ..throwOnRegistration = true;
    await expectLater(send(), throwsStateError);
    NetCoreHttpAdapter.releaseEventHost();
    expect(bindings.startedMeta, isEmpty);
    expect(bindings.unregisteredHosts, isEmpty);

    bindings.throwOnRegistration = false;
    final request = send();
    expect(bindings.registerCalls, 3);
    expect(bindings.startedMeta.single['host_id'], 11);
    NetCoreHttpAdapter.releaseEventHost();
    NetCoreHttpAdapter.releaseEventHost();
    expect(bindings.unregisteredHosts, [11]);
    await expectLater(request, throwsA(isA<DioException>()));
  });

  test('响应、未知和迟到事件的回执各归还一次，流持有独立字节', () async {
    final bindings = _FakeBindings();
    final adapter = NetCoreHttpAdapter(bindings: bindings);
    final options = RequestOptions(path: 'https://forum.test/');
    final request = adapter.fetch(options, null, null);
    final id = options.extra['coreRequestId'] as int;
    final head = utf8.encode('{"status":200,"headers":[]}');
    await bindings.emit(id, NetCoreEventKind.head.code, head);
    final response = await request;
    await bindings.emit(id, 255, [9]);
    await bindings.emit(id, NetCoreEventKind.data.code, [1, 2, 3]);
    NetCoreHttpAdapter.dispatchDoneForTest(id);
    await bindings.emit(id, NetCoreEventKind.data.code, [4, 5]);
    expect(bindings.acknowledgements, [(11, 1), (11, 2), (11, 3), (11, 4)]);
    expect(await response.stream.single, [1, 2, 3]);
  });

  test('注销时仍在队列中的消息由宿主回收，不能影响重新注册的端口', () async {
    final bindings = _FakeBindings();
    final adapter = NetCoreHttpAdapter(bindings: bindings);
    final options = RequestOptions(path: 'https://forum.test/');
    final request = adapter.fetch(options, null, null);
    final failure = expectLater(request, throwsA(isA<DioException>()));
    final queued = bindings.emit(
      options.extra['coreRequestId'] as int,
      NetCoreEventKind.head.code,
      utf8.encode('{"status":200}'),
    );
    NetCoreHttpAdapter.releaseEventHost();
    final next = RequestOptions(path: 'https://forum.test/new');
    final response = adapter.fetch(next, null, null);
    final id = next.extra['coreRequestId'] as int;
    await queued;
    await failure;
    await bindings.emit(
      id,
      NetCoreEventKind.head.code,
      utf8.encode('{"status":201}'),
    );
    await bindings.emit(id, NetCoreEventKind.done.code, []);
    expect((await response).statusCode, 201);
    expect(bindings.unregisteredHosts, [11]);
    expect(bindings.acknowledgements, [(12, 2), (12, 3)]);
    expect(bindings._receipts, isEmpty);
  });

  test('响应异常或缺少头部时主动取消、完成等待并回收回执', () async {
    final bindings = _FakeBindings();
    final adapter = NetCoreHttpAdapter(bindings: bindings);
    for (final (kind, bytes) in [
      (NetCoreEventKind.head, [0xff]),
      (NetCoreEventKind.head, utf8.encode('{"status":"错误"}')),
      (NetCoreEventKind.data, [7]),
      (NetCoreEventKind.done, <int>[]),
    ]) {
      final options = RequestOptions(path: 'https://forum.test/');
      final failure = expectLater(
        adapter.fetch(options, null, null),
        throwsA(isA<DioException>()),
      );
      final id = options.extra['coreRequestId'] as int;
      await bindings.emit(id, kind.code, bytes);
      await failure;
      await bindings.emit(id, NetCoreEventKind.done.code, []);
      expect(bindings.cancelledRequests.where((v) => v == id), hasLength(1));
    }
    expect(bindings._receipts, isEmpty);
    expect(bindings.acknowledgements, hasLength(8));
  });

  test('写满后只由本请求的可写事件唤醒，每个分块只交付一次', () async {
    final bindings = _FakeBindings();
    final adapter = NetCoreHttpAdapter(bindings: bindings);
    final bytes = Uint8List.fromList(List.generate(65539, (i) => i % 251));
    final options = RequestOptions(path: 'https://forum.test/upload');
    final request = adapter.fetch(options, Stream.value(bytes), null);
    final id = options.extra['coreRequestId'] as int;
    await bindings.blocked.future.timeout(const Duration(seconds: 3));
    await bindings.notifyWritable(id + 1);
    await Future<void>.delayed(const Duration(milliseconds: 65));
    expect(bindings.uploadAttempts, 1);
    expect(bindings.watched, [id]);
    await bindings.notifyWritable(id);
    expect(bindings.written[id], bytes.sublist(0, 65536));
    expect(bindings.watched, [id, id]);
    expect(bindings.uploadFinishes, 0);
    await bindings.notifyWritable(id);
    expect(bindings.written[id], bytes);
    expect(bindings.uploadAttempts, 4);
    expect(bindings.uploadFinishes, 1);
    await bindings.notifyWritable(id);
    expect(bindings.uploadAttempts, 4);
    expect(bindings.acknowledgements, hasLength(4));
    NetCoreHttpAdapter.dispatchHeadForTest(id, '{"status":200}');
    NetCoreHttpAdapter.dispatchDoneForTest(id);
    expect((await request).statusCode, 200);
  });

  test('同一端口两个请求同时写满，后发的请求可先独立恢复并完成', () async {
    final bindings = _FakeBindings();
    final adapter = NetCoreHttpAdapter(bindings: bindings);
    (int, Future<ResponseBody>) start(int byte) {
      final options = RequestOptions(path: 'https://forum.test/upload/$byte');
      final request = adapter.fetch(
        options,
        Stream.value(Uint8List.fromList([byte])),
        null,
      );
      return (options.extra['coreRequestId'] as int, request);
    }

    final first = start(1);
    final second = start(2);
    await bindings.emit(first.$1, 255, []);
    expect(bindings.watched, unorderedEquals([first.$1, second.$1]));
    expect(bindings.registerCalls, 1);
    for (final (id, response) in [second, first]) {
      await bindings.notifyWritable(id);
      if (id == second.$1) {
        expect(bindings.written, {
          id: [2],
        });
        expect(bindings.uploadFinishes, 1);
      }
      NetCoreHttpAdapter.dispatchHeadForTest(id, '{"status":200}');
      NetCoreHttpAdapter.dispatchDoneForTest(id);
      expect((await response).statusCode, 200);
    }
    expect(bindings.written, {
      first.$1: [1],
      second.$1: [2],
    });
    expect(bindings.uploadAttempts, 4);
    expect(bindings.uploadFinishes, 2);
  });

  test('登记时已有空位立即续写，写入端已关闭时停止源流并保留服务器响应', () async {
    for (final watch in [0, -1]) {
      final bindings = _FakeBindings()..watchResult = watch;
      final adapter = NetCoreHttpAdapter(bindings: bindings);
      final options = RequestOptions(path: 'https://forum.test/upload');
      final cancelled = Completer<void>();
      final source = StreamController<Uint8List>(
        onCancel: () => cancelled.complete(),
      )..add(Uint8List.fromList([4, 5]));
      if (watch == 0) unawaited(source.close());
      final request = adapter.fetch(options, source.stream, null);
      final id = options.extra['coreRequestId'] as int;
      await cancelled.future.timeout(const Duration(seconds: 3));
      await bindings.emit(id, 255, []);
      expect(bindings.watched, [id]);
      expect(bindings.written[id], watch == 0 ? [4, 5] : null);
      expect(bindings.uploadFinishes, watch == 0 ? 1 : 0);
      final status = watch == 0 ? 200 : 413;
      NetCoreHttpAdapter.dispatchHeadForTest(id, '{"status":$status}');
      NetCoreHttpAdapter.dispatchDoneForTest(id);
      expect((await request).statusCode, status);
      expect(bindings.cancelledRequests, isEmpty);
      await source.close();
      NetCoreHttpAdapter.releaseEventHost();
    }
  });

  test('等待可写期间收到提前拒绝或宿主释放，停止源流且不补发 EOF', () async {
    for (final release in [false, true]) {
      final bindings = _FakeBindings();
      final adapter = NetCoreHttpAdapter(bindings: bindings);
      final options = RequestOptions(path: 'https://forum.test/upload');
      final stopped = Completer<void>();
      final stream = StreamController<Uint8List>(
        onCancel: () => stopped.complete(),
      )..add(Uint8List(1));
      final request = adapter.fetch(options, stream.stream, null);
      final id = options.extra['coreRequestId'] as int;
      await bindings.blocked.future.timeout(const Duration(seconds: 3));
      if (release) {
        final failure = expectLater(request, throwsA(isA<DioException>()));
        NetCoreHttpAdapter.releaseEventHost();
        await failure;
      } else {
        NetCoreHttpAdapter.dispatchHeadForTest(id, '{"status":413}');
        await bindings.notifyWritable(id);
        NetCoreHttpAdapter.dispatchDoneForTest(id);
        expect((await request).statusCode, 413);
      }
      await stopped.future.timeout(const Duration(seconds: 3));
      await stream.close();
      expect(bindings.uploadAttempts, 1);
      expect(bindings.uploadFinishes, 0);
      NetCoreHttpAdapter.releaseEventHost();
    }
  });

  test('上传等待写入时重复取消和强制关闭只取消一次，不重试也不补发结束', () async {
    final bindings = _FakeBindings();
    final adapter = NetCoreHttpAdapter(bindings: bindings);
    final options = RequestOptions(path: 'https://forum.test/upload');
    final cancel = Completer<void>();
    final request = adapter.fetch(
      options,
      Stream.value(Uint8List(128 * 1024)),
      cancel.future,
    );
    final failure = expectLater(request, throwsA(isA<DioException>()));
    await bindings.blocked.future.timeout(const Duration(seconds: 3));
    cancel.complete();
    adapter.close(force: true);
    adapter.close(force: true);
    final id = options.extra['coreRequestId'] as int;
    await bindings.notifyWritable(id);
    await bindings.emit(
      id,
      NetCoreEventKind.error.code,
      utf8.encode('{"kind":"cancelled"}'),
    );
    await failure;
    expect(bindings.cancelledRequests, [id]);
    expect(bindings.uploadAttempts, 1);
    expect(bindings.uploadFinishes, 0);
  });
}
