import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../lib/services/native/fluxdo_core_library.dart';
import '../../lib/services/native/generated/fluxdo_ffi.g.dart';
import '../../lib/services/native/network_event_port.dart';
import '../../lib/services/native/network_status_bridge.dart';
import '../../lib/services/native/network_upload.dart';
import 'benchmark_costs.dart';
import 'benchmark_samples.dart';

// 仅调整请求体的分块，下载响应和内存复制基准仍使用固定大小。
const _uploadBytes = int.fromEnvironment(
  'FLUXDO_BENCH_UPLOAD_BYTES',
  defaultValue: chunkBytes,
);

/// 由 benchmark.dart 在独立 AOT 进程中运行。报告带标记，与原生系统日志区分。
Future<void> main(List<String> args) async {
  final path = Platform.environment['FLUXDO_TEST_CORE'];
  if (Platform.environment['FLUTTER_TEST'] != 'true' || path == null) {
    throw StateError('请通过 mise r bridge:bench 运行');
  }
  if (args case ['--serve', final snapshot, final count]) {
    return _serve(snapshot, int.parse(count));
  }
  if (args.length != 2) throw ArgumentError('缺少回环端口或轮数');
  final rounds = int.parse(args.last);
  if (rounds <= 0) throw ArgumentError('轮数必须为正数');
  if (_uploadBytes <= 0 ||
      _uploadBytes > chunkBytes ||
      _uploadBytes % 1024 != 0) {
    throw ArgumentError('上传分块必须是 1 到 64 KiB 的整数');
  }
  final image = FluxdoCoreLibrary.resolve(
    FluxdoModule.net,
    onError: (error) => throw StateError(error),
  );
  if (image == null || image.path != path) throw StateError('未加载指定的核心');
  final ffi = image.bindings;
  if (args.first == '--costs') {
    final costs = await measureBridgeCosts(ffi, rounds);
    stdout.writeln('$reportPrefix${jsonEncode(costs)}');
    return;
  }
  final bridge = await NetworkStatusBridge.open(image);
  final report = <String, Object>{
    'schemaVersion': 2,
    'measuredAtUtc': DateTime.now().toUtc().toIso8601String(),
    'abi': Abi.current().toString(),
    'dart': Platform.version,
    'logicalProcessors': Platform.numberOfProcessors,
    'libraryBytes': File(path).lengthSync(),
    'libraryModifiedUtc': File(path)
        .lastModifiedSync()
        .toUtc()
        .toIso8601String(),
    'rounds': rounds,
    'cancelPerRound': cancellationCount,
  };
  try {
    final port = using(
      (arena) => ffi.fluxdo_net_init(
        '{"bind_addr":"127.0.0.1","bind_port":0,"enable_doh":false}'
            .toNativeUtf8(allocator: arena)
            .cast(),
      ),
    );
    if (port <= 0 || bridge.read().active?.port != port) {
      throw StateError('核心启动失败或两种接口状态不一致');
    }
    final client = _Client(ffi, int.parse(args.first));
    try {
      await _measure(client, bridge, report, rounds);
    } finally {
      client.host.close();
    }
  } finally {
    ffi.fluxdo_net_detach_host();
    bridge.dispose();
  }
  await Future<void>.delayed(const Duration(milliseconds: 500));
  final rss = report['rssBytes'] as Map<String, Object>;
  rss['afterShutdown'] = ProcessInfo.currentRss;
  rss['peak'] = ProcessInfo.maxRss;
  stdout.writeln('$reportPrefix${jsonEncode(report)}');
}

/// 由 AOT 服务端启动独立的客户端。服务端的编译和内存都不计入客户端采样。
Future<void> _serve(String snapshot, int rounds) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final chunk = payloadChunk();
  final downloads = {
    for (final s in Transfer.values)
      if (s != Transfer.upload) '/${s.name}': s.bytes,
  };
  final subscription = server.listen((request) async {
    final response = request.response;
    final size = downloads[request.uri.path];
    try {
      if (request.method == 'POST' && request.uri.path == '/upload') {
        var received = 0;
        await for (final bytes in request) {
          if (!validChunk(bytes, received)) response.statusCode = 400;
          received += bytes.length;
        }
        if (received != largeBytes) response.statusCode = 400;
        response.contentLength = 0;
      } else if (request.method == 'GET' && size != null) {
        response.contentLength = size;
        await response.addStream(
          Stream.fromIterable(
            Iterable.generate(size ~/ chunkBytes, (_) => chunk),
          ),
        );
      } else {
        response.statusCode = 400;
      }
      await response.close();
    } on IOException {
      // 取消场景会主动中断下载。普通场景由客户端检查终态与完整长度。
    }
  });
  try {
    final child = await Process.start(Platform.resolvedExecutable, [
      snapshot,
      server.port.toString(),
      rounds.toString(),
    ], mode: ProcessStartMode.inheritStdio);
    exitCode = await child.exitCode.timeout(
      Duration(seconds: 60 + 6 * rounds),
      onTimeout: () {
        child.kill();
        return 124;
      },
    );
  } finally {
    await server.close(force: true);
    await subscription.cancel();
  }
}

/// 计时器只在每批调用前后读取，短调用也能获得足够精度。
Map<String, Object> _calls(int count, int expected, int Function() call) {
  double batch() {
    final time = Stopwatch()..start();
    for (var i = 0; i < count; i++) {
      if (call() != expected) throw StateError('读取到不同的宿主代际');
    }
    time.stop();
    return time.elapsedTicks * 1e6 / time.frequency / count;
  }

  batch();
  final samples = List.generate(51, (_) => batch());
  return {
    'callsPerBatch': count,
    'unit': 'us/call',
    ...distribution(samples),
    'samples': samples,
  };
}

Future<void> _measure(
  _Client client,
  NetworkStatusBridge bridge,
  Map<String, Object> report,
  int rounds,
) async {
  final generation = client.ffi.fluxdo_net_host_generation();
  report['calls'] = {
    'hostGeneration': _calls(
      10000,
      generation,
      client.ffi.fluxdo_net_host_generation,
    ),
    'readDiagnostics': {
      ..._calls(16, generation, () => bridge.readDiagnostics().hostGeneration),
      TemplateRead.withTemplateFields.name: _calls(16, generation, () {
        final snapshot = bridge.readDiagnostics();
        final template = snapshot.active!.template;
        final fields = template.toFields();
        if (fields['h3']['epoch'] != template.h3.epoch) {
          throw StateError('展开后的 H3 校准代际与快照不一致');
        }
        return snapshot.hostGeneration;
      }),
    },
    'readStatus': {
      ..._calls(16, generation, () => bridge.read().hostGeneration),
      for (final mode in TemplateRead.values)
        mode.name: _calls(16, generation, () {
          final snapshot = bridge.read();
          final active = snapshot.active!;
          final template = active.diagnostics.template;
          final fields = active.statusTemplateFields();
          final h3 = fields['h3'] as Map;
          if (fields['ready'] != template.ready ||
              h3['epoch'] != template.h3.epoch) {
            throw StateError('状态固定字段与原生快照不一致');
          }
          if (mode == TemplateRead.withTemplateFields &&
              (fields['verification_scope'] is! Map ||
                  h3['activity'] is! Map)) {
            throw StateError('状态缺少协议审计或 H3 探针详情');
          }
          return snapshot.hostGeneration;
        }),
    },
  };
  // 预热连接池、服务端和传输缓冲区，预热流量不计入吞吐和延迟。
  for (final scenario in Transfer.values) {
    await client.batch(scenario, warm: true);
  }
  final warm = await _settled(bridge, 0);
  await Future<void>.delayed(const Duration(milliseconds: 250));
  final rss = <int>[];
  report['rssBytes'] = <String, Object>{
    'warm': ProcessInfo.currentRss,
    'afterRounds': rss,
  };
  final times = {for (final scenario in Transfer.values) scenario: <double>[]};
  final latency = {
    for (final scenario in Transfer.values) scenario: <double>[],
  };
  final metrics = [warm.toFields()];
  final writeMs = <double>[];
  final waits = <Map<String, num>>[];
  for (var i = 0; i < rounds; i++) {
    client.uploadWrite.reset();
    client.uploadWait.reset();
    client.notifications = 0;
    client.immediate = 0;
    client.retries = 0;
    // 交替执行顺序，减少总是由同一场景承担启动和热变化的偏差。
    final order = i.isEven ? Transfer.values : Transfer.values.reversed;
    for (final scenario in order) {
      final (elapsed, requests) = await client.batch(scenario);
      times[scenario]!.add(elapsed);
      latency[scenario]!.addAll(requests);
    }
    await Future.wait(
      List.generate(
        cancellationCount,
        (_) => client.request(Transfer.download, cancel: true),
      ),
    );
    final snapshot = await _settled(bridge, (i + 1) * cancellationCount);
    if (snapshot.uploadWouldBlock - metrics.last['uploadWouldBlock']! !=
            client.retries ||
        client.immediate + client.notifications != client.retries) {
      throw StateError('上传队列满次数与立即恢复、收到可写通知的次数不一致');
    }
    writeMs.add(
      client.uploadWrite.elapsedTicks * 1000 / client.uploadWrite.frequency,
    );
    waits.add({
      'retries': client.retries,
      'immediate': client.immediate,
      'notifications': client.notifications,
      'elapsedMs':
          client.uploadWait.elapsedTicks * 1000 / client.uploadWait.frequency,
    });
    metrics.add(snapshot.toFields());
    await Future<void>.delayed(const Duration(milliseconds: 250));
    rss.add(ProcessInfo.currentRss);
    if ((i + 1) % 5 == 0 || i + 1 == rounds) {
      stderr.writeln(
        '第 ${i + 1}/$rounds 轮完成，队列已清空，累计取消 ${snapshot.cancelled} 次',
      );
    }
  }
  report['transfers'] = {
    for (final scenario in Transfer.values)
      scenario.name: {
        ...summarizeTransfer(scenario, times[scenario]!, latency[scenario]!),
        if (scenario != Transfer.upload)
          'response': summarizeDownload(
            scenario,
            rounds,
            client.downloads[scenario]!,
          ),
      },
  };
  report['metricsAfterWarmupAndRounds'] = metrics;
  report['uploadWriteMs'] = {...distribution(writeMs), 'byRound': writeMs};
  final totalUploadMs = times[Transfer.upload]!.reduce((a, b) => a + b);
  final actual = waits.fold<num>(0, (sum, row) => sum + row['elapsedMs']!);
  report['uploadBackoff'] = {
    'mode': 'writable',
    'chunkBytes': _uploadBytes,
    'byRound': waits,
    'retries': waits.fold<num>(0, (sum, row) => sum + row['retries']!),
    'immediate': waits.fold<num>(0, (sum, row) => sum + row['immediate']!),
    'notifications': waits.fold<num>(
      0,
      (sum, row) => sum + row['notifications']!,
    ),
    'elapsedMs': actual,
    'shareOfUploadTime': actual / totalUploadMs,
  };
}

/// 响应终态可能先于任务退表，必须等到所有回执和等待者也清空。
Future<NativeRequestMetrics> _settled(
  NetworkStatusBridge bridge,
  int cancelled,
) async {
  final time = Stopwatch()..start();
  while (true) {
    final m = bridge.readDiagnostics().active!.requestMetrics;
    if (m.inFlight == 0 &&
        m.queuedUploadBytes == 0 &&
        m.pendingResponseBytes == 0 &&
        m.pendingResponseBudgetBytes == 0 &&
        m.responseBudgetWaiters == 0 &&
        m.cancelled == cancelled) {
      return m;
    }
    if (time.elapsed > const Duration(seconds: 3)) {
      throw StateError('请求资源未回收或取消数量不符，预期 $cancelled，实际 ${m.toFields()}');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

class _Pending {
  _Pending(this.expected, this.cancel);
  final int expected;
  final bool cancel;
  final done = Completer<void>();
  NetworkUploadGate? upload;
  bool head = false;
  int received = 0;
  int events = 0;
  int? firstDataTicks;
}

class _Client {
  _Client(this.ffi, this.port) {
    host = NetworkEventPort.open(ffi, _onEvent);
  }

  final FluxdoFfi ffi;
  final int port;
  late final NetworkEventPort host;
  final _pending = <int, _Pending>{};
  final _chunk = payloadChunk();
  final _clock = Stopwatch()..start();
  final downloads = {
    for (final s in Transfer.values)
      if (s != Transfer.upload) s: <DownloadSample>[],
  };
  final uploadWait = Stopwatch();
  final uploadWrite = Stopwatch();
  int immediate = 0;
  int notifications = 0;
  int retries = 0;

  Future<(double, List<double>)> batch(
    Transfer scenario, {
    bool warm = false,
  }) async {
    final count = warm ? scenario.concurrency : scenario.requests;
    final latencies = <double>[];
    var next = 0;
    final batchStart = _clock.elapsedTicks;
    Future<void> run() async {
      while (next++ < count) {
        final start = _clock.elapsedTicks;
        final completed = await request(scenario);
        latencies.add((_clock.elapsedTicks - start) * 1000 / _clock.frequency);
        if (!warm && scenario != Transfer.upload) {
          downloads[scenario]!.add((
            events: completed.events,
            firstDataMs:
                (completed.firstDataTicks! - start) * 1000 / _clock.frequency,
          ));
        }
      }
    }

    await Future.wait(List.generate(scenario.concurrency, (_) => run()));
    return (
      (_clock.elapsedTicks - batchStart) * 1000 / _clock.frequency,
      latencies,
    );
  }

  Future<_Pending> request(Transfer scenario, {bool cancel = false}) async {
    final upload = scenario == Transfer.upload;
    final meta = jsonEncode({
      'host_id': host.id,
      'method': upload ? 'POST' : 'GET',
      'url': 'http://127.0.0.1:$port/${scenario.name}',
      'has_body': upload,
      'defer_response_body': true,
      'connect_timeout_ms': 5000,
      'receive_timeout_ms': 15000,
      if (upload)
        'headers': [
          ['content-length', scenario.bytes.toString()],
        ],
    });
    final id = using(
      (arena) => ffi.fluxdo_net_request_start(
        meta.toNativeUtf8(allocator: arena).cast(),
      ),
    );
    if (id == 0) throw StateError('回环请求未能启动');
    final pending = _pending[id] = _Pending(
      upload ? 0 : scenario.bytes,
      cancel,
    );
    try {
      if (upload) {
        await Future.wait([
          pending.done.future,
          _upload(id, pending),
        ], eagerError: true);
      } else {
        await pending.done.future;
      }
    } catch (_) {
      ffi.fluxdo_net_request_cancel(id);
      rethrow;
    } finally {
      _pending.remove(id);
      pending.upload?.stop();
    }
    return pending;
  }

  Future<void> _upload(int id, _Pending pending) async {
    final gate = pending.upload = NetworkUploadGate();
    for (var sent = 0; sent < largeBytes;) {
      if (pending.done.isCompleted) throw StateError('上传尚未写完就收到终态');
      // 样本按 256 字节重复，任意整 KiB 都可从头取，最后一块只写剩余字节。
      final length = (largeBytes - sent).clamp(0, _uploadBytes);
      // 只累计同步写入调用，包括写满返回的尝试，不把等待可写事件计入。
      uploadWrite.start();
      final code = NetworkUploadWriter.write(ffi, id, _chunk, 0, length);
      uploadWrite.stop();
      if (code == 0) {
        sent += length;
      } else if (code == NetworkUploadGate.wouldBlock) {
        retries++;
        uploadWait.start();
        final watch = ffi.fluxdo_net_request_watch_writable(id);
        if (watch == 0) immediate++;
        final ready = await gate.wait(watch);
        uploadWait.stop();
        if (!ready) throw StateError('等待可写事件时上传中止');
      } else {
        throw StateError('上传失败，返回码 $code');
      }
    }
    ffi.fluxdo_net_request_finish(id);
  }

  void _onEvent(int id, NetCoreEventKind kind, Uint8List bytes) {
    final pending = _pending[id];
    if (pending == null || pending.done.isCompleted) return;
    try {
      switch (kind) {
        case NetCoreEventKind.writable:
          if (pending.upload == null || bytes.isNotEmpty) {
            throw StateError('可写通知无效');
          }
          notifications++;
          pending.upload!.writable();
        case NetCoreEventKind.head:
          if (pending.head || jsonDecode(utf8.decode(bytes))['status'] != 200) {
            throw StateError('回环响应头无效');
          }
          pending.head = true;
          ffi.fluxdo_net_request_resume(id);
        case NetCoreEventKind.data:
          if (!pending.head ||
              bytes.isEmpty ||
              !validChunk(bytes, pending.received)) {
            throw StateError('回环响应分块无效');
          }
          pending.firstDataTicks ??= _clock.elapsedTicks;
          pending.events++;
          pending.received += bytes.length;
          if (pending.cancel && pending.events == 1)
            ffi.fluxdo_net_request_cancel(id);
        case NetCoreEventKind.done:
          if (!pending.head ||
              pending.cancel ||
              pending.received != pending.expected) {
            throw StateError('回环响应长度或终态不符');
          }
          pending.upload?.stop();
          pending.done.complete();
        case NetCoreEventKind.error:
          final error = utf8.decode(bytes);
          if (!pending.cancel ||
              pending.received == 0 ||
              jsonDecode(error)['kind'] != 'cancelled') {
            throw StateError('回环请求出错 $error');
          }
          pending.done.complete();
      }
    } catch (error, stack) {
      pending.done.completeError(error, stack);
    }
  }
}
