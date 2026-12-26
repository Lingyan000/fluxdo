// 指定 FLUXDO_TEST_CORE 指向本机核心库，所有业务流量只访问本地回环服务。
@TestOn('mac-os || linux || windows')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/network/core/net_core_http_adapter.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';

const _limit = Duration(seconds: 5);

void main() {
  final skip = (Platform.environment['FLUXDO_TEST_CORE'] ?? '').isEmpty;
  late IsolateNetCoreControlExecutor executor;
  late NetCoreService core;
  late Dio dio;
  late HttpServer server;
  final requests = <String, Completer<HttpRequest>>{};

  Future<HttpRequest> received(String path) =>
      requests.putIfAbsent(path, Completer.new).future.timeout(_limit);

  setUp(() async {
    if (skip) return;
    executor = IsolateNetCoreControlExecutor();
    core = NetCoreService.forTesting(controlExecutor: executor);
    expect(
      await core.start(const NetCoreConfig(fingerprintUserAgent: 'UA-A')),
      isTrue,
    );
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    requests.clear();
    server.listen((request) {
      final path = request.uri.path;
      final seen = requests.putIfAbsent(path, Completer.new);
      expect(seen.isCompleted, isFalse, reason: '服务端收到重复请求 $path');
      seen.complete(request);
    });
    dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:${server.port}'))
      ..httpClientAdapter = NetCoreHttpAdapter();
  });

  tearDown(() async {
    if (skip) return;
    dio.close(force: true);
    await core.stop();
    NetCoreHttpAdapter.releaseEventHost();
    await executor.dispose();
    await server.close(force: true);
  });

  Future<void> refresh([String ua = 'UA-B']) async {
    final port = core.port;
    final host = core.status.hostGeneration;
    expect(await core.refreshFingerprintUserAgent(ua).timeout(_limit), isTrue);
    expect(core.port, port);
    expect(core.status.hostGeneration, host);
  }

  Future<void> expectCancelled(Future<Response<String>> request) => expectLater(
    request,
    throwsA(
      isA<DioException>().having(
        (e) => e.type,
        'type',
        DioExceptionType.cancel,
      ),
    ),
  );

  Future<List<int>> remaining(StreamIterator<List<int>> stream) async {
    final bytes = <int>[];
    while (await stream.moveNext().timeout(_limit)) {
      bytes.addAll(stream.current);
    }
    return bytes;
  }

  Future<void> expectDrained() async {
    final timer = Stopwatch()..start();
    while (true) {
      final metrics = (await executor.readStatus()).requestMetrics!;
      if (metrics.inFlight == 0 &&
          metrics.queuedUploadBytes == 0 &&
          metrics.pendingResponseBytes == 0 &&
          metrics.responseBudgetWaiters == 0) {
        return;
      }
      if (timer.elapsed >= _limit) {
        fail(
          '请求未收尾 ${metrics.inFlight}，上传排队 ${metrics.queuedUploadBytes}，'
          '响应待确认 ${metrics.pendingResponseBytes}，等待额度 ${metrics.responseBudgetWaiters}',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  test('自动更新 UA 时，暂停的下载和已部分提交的上传均按原顺序完成一次', () async {
    final download = dio.get<ResponseBody>(
      '/download',
      options: Options(responseType: ResponseType.stream),
    );
    final response = (await received('/download')).response
      ..bufferOutput = false
      ..contentLength = 3
      ..add([1]);
    await response.flush();
    final body = StreamIterator((await download.timeout(_limit)).data!.stream);
    addTearDown(body.cancel);
    expect(await body.moveNext().timeout(_limit), isTrue);
    expect(body.current, [1]);

    final source = StreamController<Uint8List>();
    addTearDown(() => source.close());
    final upload = dio.post<String>('/upload', data: source.stream);
    source.add(Uint8List.fromList([4]));
    final post = await received('/upload');
    final input = StreamIterator(post);
    addTearDown(input.cancel);
    expect(await input.moveNext().timeout(_limit), isTrue);
    expect(input.current, [4]);
    await refresh();
    expect(core.status.requestMetrics!.inFlight, 2);

    final fresh = dio.get<String>('/fresh');
    final next = await received('/fresh');
    next.response.write('new');
    await next.response.close();
    expect((await fresh.timeout(_limit)).data, 'new');
    source.add(Uint8List.fromList([5, 6]));
    await source.close();
    expect(await remaining(input), [5, 6]);
    post.response.write('done');
    await post.response.close();
    expect((await upload.timeout(_limit)).data, 'done');
    response.add([2, 3]);
    await response.close();
    expect(await remaining(body), [2, 3]);
    await expectDrained();
  }, skip: skip);

  test('更新后可单独取消旧上传，长轮询和新请求仍然完成', () async {
    final poll = dio.get<String>('/poll');
    final waiting = await received('/poll');
    final cancelled = Completer<void>();
    final source = StreamController<Uint8List>(onCancel: cancelled.complete);
    addTearDown(() => source.close());
    final token = CancelToken();
    final aborted = expectCancelled(
      dio.post<String>('/cancel', data: source.stream, cancelToken: token),
    );
    source.add(Uint8List.fromList([7]));
    final post = await received('/cancel');
    final input = StreamIterator(post);
    addTearDown(input.cancel);
    expect(await input.moveNext().timeout(_limit), isTrue);
    await refresh();
    final fresh = dio.get<String>('/fresh');
    final next = await received('/fresh');
    token.cancel();
    await aborted.timeout(_limit);
    await cancelled.future.timeout(_limit);
    waiting.response.write('old');
    await waiting.response.close();
    next.response.write('new');
    await next.response.close();
    expect((await poll.timeout(_limit)).data, 'old');
    expect((await fresh.timeout(_limit)).data, 'new');
    await expectDrained();
    expect((await executor.readStatus()).requestMetrics!.cancelled, 1);
  }, skip: skip);

  test('重配置失败时保留原端口和在途请求，释放冲突端口后能重试', () async {
    final busy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(busy.close);
    final previous = core.lastConfig!;
    final port = core.port!;
    final revision = core.coreStartedRevision.value;
    final pending = dio.get<String>('/pending');
    final waiting = await received('/pending');
    final requested = NetCoreConfig(
      bindPort: busy.port,
      fingerprintUserAgent: 'UA-B',
    );
    expect(await core.start(requested).timeout(_limit), isFalse);
    waiting.response.write('old');
    await waiting.response.close();
    expect((await pending.timeout(_limit)).data, 'old');
    expect((await executor.readStatus()).port, port);
    expect(core.port, port);
    expect(core.lastConfig, same(previous));
    expect(core.lastStartFailure?.kind, NetCoreStartFailureKind.portInUse);
    expect(core.lastStartFailure?.stage, NetCoreStartStage.listener);
    expect(core.lastStartFailure?.retryable, isTrue);
    expect(core.lastError, contains('portInUse'));
    expect(core.coreStartedRevision.value, revision);
    final fresh = dio.get<String>('/after-failure');
    final followUp = await received('/after-failure');
    followUp.response.write('still running');
    await followUp.response.close();
    expect((await fresh.timeout(_limit)).data, 'still running');
    await busy.close();
    expect(await core.start(requested).timeout(_limit), isTrue);
    expect(core.port, requested.bindPort);
    expect(core.lastConfig, same(requested));
    expect(core.lastError, isNull);
    expect(core.lastStartFailure, isNull);
    expect(core.coreStartedRevision.value, revision + 1);
  }, skip: skip);

  test('首次启动配置无效时保持停止，已有核心拒绝无效预设后仍可更新 UA', () async {
    const invalid = NetCoreConfig(fingerprintPreset: 'missing-preset');
    await core.stop();
    expect(await core.start(invalid), isFalse);
    expect(core.isRunning, isFalse);
    expect(core.lastStartFailure?.kind, NetCoreStartFailureKind.unknownPreset);
    expect(core.lastStartFailure?.stage, NetCoreStartStage.fingerprint);
    expect(core.lastStartFailure?.retryable, isFalse);
    expect(core.lastError, isNot(contains('missing-preset')));
    expect((await executor.readStatus()).running, isFalse);
    expect(
      await core.start(const NetCoreConfig(fingerprintUserAgent: 'UA-A')),
      isTrue,
    );
    final port = core.port;
    expect(await core.start(invalid, forceRestart: true), isFalse);
    expect(core.lastStartFailure?.kind, NetCoreStartFailureKind.unknownPreset);
    expect((await executor.readStatus()).port, port);
    expect(core.port, port);
    await refresh();
    expect(core.lastConfig!.fingerprintPreset, isNull);
  }, skip: skip);

  test('连续更新 UA 后停机仍会取消各次更新前后的在途请求', () async {
    final requests = <Future<void>>[];
    for (final ua in ['UA-A', 'UA-B', 'UA-C']) {
      if (requests.isNotEmpty) await refresh(ua);
      requests.add(expectCancelled(dio.get<String>('/poll/$ua')));
      await received('/poll/$ua');
    }
    expect((await executor.readStatus()).requestMetrics!.inFlight, 3);
    await core.stop().timeout(_limit);
    await Future.wait(requests).timeout(_limit);
    expect((await executor.readStatus()).running, isFalse);
  }, skip: skip);

  test('证书配置失败和更新 UA 后 WebView 隧道保持双向可用，按站点重置仍能关闭', () async {
    final target = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(target.close);
    final upstream = target.first;
    final client = await Socket.connect(
      InternetAddress.loopbackIPv4,
      core.port!,
    );
    addTearDown(client.destroy);
    client.write('CONNECT 127.0.0.1:${target.port} HTTP/1.1\r\n\r\n');
    final peer = await upstream.timeout(_limit);
    addTearDown(peer.destroy);
    StreamIterator<String> lines(Socket socket) => StreamIterator(
      socket
          .cast<List<int>>()
          .transform(utf8.decoder)
          .transform(const LineSplitter()),
    );
    final incoming = lines(client);
    final outgoing = lines(peer);
    addTearDown(incoming.cancel);
    addTearDown(outgoing.cancel);
    expect(await incoming.moveNext().timeout(_limit), isTrue);
    expect(incoming.current, startsWith('HTTP/1.1 200'));
    expect(await incoming.moveNext().timeout(_limit), isTrue);
    expect(incoming.current, isEmpty);
    client.writeln('before');
    expect(await outgoing.moveNext().timeout(_limit), isTrue);
    expect(outgoing.current, 'before');
    final invalid = NetCoreConfig(
      bindPort: core.port!,
      webViewMitm: true,
      caCertPem: 'missing-key',
    );
    expect(await core.start(invalid), isFalse);
    expect(core.lastStartFailure?.kind, NetCoreStartFailureKind.incompleteCa);
    expect(core.lastStartFailure?.stage, NetCoreStartStage.certificate);
    expect(core.lastStartFailure?.retryable, isFalse);
    expect(core.lastError, isNot(contains('missing-key')));
    expect((await executor.readStatus()).activeWebViewTunnels, 1);
    peer.writeln('unchanged');
    expect(await incoming.moveNext().timeout(_limit), isTrue);
    expect(incoming.current, 'unchanged');
    await refresh();
    expect(core.status.activeWebViewTunnels, 1);
    peer.writeln('after');
    expect(await incoming.moveNext().timeout(_limit), isTrue);
    expect(incoming.current, 'after');
    await refresh('UA-C');
    expect(core.status.activeWebViewTunnels, 1);
    client.writeln('still alive');
    expect(await outgoing.moveNext().timeout(_limit), isTrue);
    expect(outgoing.current, 'still alive');
    core.resetHostConnections('127.0.0.1');
    expect(await incoming.moveNext().timeout(_limit), isFalse);
    expect((await executor.readStatus()).activeWebViewTunnels, 0);
  }, skip: skip);
}
