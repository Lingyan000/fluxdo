import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../lib/services/native/fluxdo_core_library.dart';
import '../../lib/services/native/generated/fluxdo_ffi.g.dart';
import '../../lib/services/native/network_event_port.dart';
import '../../lib/services/native/network_status_bridge.dart';
import '../../lib/services/native/network_upload.dart';

/// 桌面端用单独的 Dart 进程隔离宿主生命周期，原生调用卡住时由父进程终止。
Future<void> main(List<String> args) async {
  if (args.isEmpty && Platform.environment['FLUTTER_TEST'] == 'true') {
    final path = Platform.environment['FLUXDO_TEST_CORE'];
    if (path == null || path.isEmpty) throw StateError('必须指定测试核心');
    await runBridgeSmoke(expectedPath: path);
    stdout.writeln('[OK] 原生调用、缓冲区释放和宿主重启通过 $path');
    return;
  }
  if (args.length != 1) {
    stderr.writeln('用法：dart tool/bridge/smoke.dart <Release 动态库路径>');
    exitCode = 64;
    return;
  }
  final file = File(args.single).absolute;
  final arch = switch (Abi.current()) {
    Abi.linuxX64 || Abi.macosX64 || Abi.windowsX64 => 'x86_64',
    Abi.linuxArm64 || Abi.macosArm64 || Abi.windowsArm64 => 'arm64',
    _ => throw UnsupportedError('不支持的桌面架构 ${Abi.current()}'),
  };
  final check = await Process.start(Platform.resolvedExecutable, [
    File.fromUri(Platform.script.resolve('check_exports.dart')).path,
    Platform.operatingSystem,
    arch,
    file.path,
  ], mode: ProcessStartMode.inheritStdio);
  exitCode = await check.exitCode;
  if (exitCode != 0) return;
  final child = await Process.start(
    Platform.resolvedExecutable,
    [File.fromUri(Platform.script).path],
    environment: {'FLUTTER_TEST': 'true', 'FLUXDO_TEST_CORE': file.path},
    mode: ProcessStartMode.inheritStdio,
  );
  exitCode = await child.exitCode.timeout(
    const Duration(seconds: 60),
    onTimeout: () {
      child.kill();
      stderr.writeln('原生运行时检查超时 $file');
      return 124;
    },
  );
}

/// 仅供独立测试进程和模拟器测试宿主调用。网络核心只监听回环地址。
Future<void> runBridgeSmoke({String? expectedPath}) async {
  final selected = FluxdoCoreLibrary.resolve(
    FluxdoModule.net,
    onError: (message) => throw StateError(message),
  );
  if (selected == null) throw StateError('加载原生核心失败');
  if (!Platform.isAndroid &&
      !Platform.isIOS &&
      (expectedPath == null || selected.path != expectedPath)) {
    throw StateError('未加载指定的测试核心，实际为 ${selected.path}');
  }
  final ffi = selected.bindings;
  for (final module in FluxdoModule.values) {
    module.preflight(ffi, platform: Platform.operatingSystem);
  }
  if (Platform.isAndroid && ffi.fluxdo_net_android_ready() != 1) {
    throw StateError('Android 宿主没有通过 JNI 交接应用上下文');
  }

  final bridge = await NetworkStatusBridge.open(selected);
  int status({int? port}) => checkNetworkStatus(bridge, port: port);

  int start(int generation, int port, {bool reuse = true, bool doh = false}) =>
      using((arena) {
        final config = jsonEncode({
          'bind_addr': '127.0.0.1',
          'bind_port': port,
          'enable_doh': doh,
          if (doh) 'doh_server': 'https://127.0.0.1/dns-query',
          // 固定回环地址会禁止实际测速，允许离线验证优选配置和状态。
          if (doh) 'server_ip': '127.0.0.1',
          '_host_generation': generation,
        }).toNativeUtf8(allocator: arena).cast<Char>();
        return reuse
            ? ffi.fluxdo_net_ensure_init(config)
            : ffi.fluxdo_net_init(config);
      });

  try {
    final original = status();
    if (ffi.fluxdo_net_host_generation() != original) {
      throw StateError('控制入口和状态快照的宿主代际不一致');
    }
    checkDnsCache(bridge);
    await _checkLogBatch(ffi);
    final port = start(original, 0, reuse: false);
    if (port <= 0 ||
        start(original, 0) != port ||
        start(original, port) != port ||
        status(port: port) != original) {
      throw StateError('等价配置未能复用原监听端口');
    }
    if (bridge.readStartFailure(port) != null ||
        bridge.readStartFailure(0) != null ||
        bridge.readStartFailure(-2147483648) != null) {
      throw StateError('把端口或未知返回值误识别为启动错误');
    }
    await _checkEventPort(ffi, bridge);
    ffi.fluxdo_net_detach_host();
    final next = status();
    if (next == original ||
        ffi.fluxdo_net_host_generation() != next ||
        bridge.readStartFailure(start(original, port))?.kind !=
            NetCoreStartFailureKind.staleHost ||
        status() != next) {
      throw StateError('旧宿主仍能重启网络核心');
    }
    if (start(next, port) != port ||
        bridge.readStartFailure(start(original, port, reuse: false))?.kind !=
            NetCoreStartFailureKind.staleHost ||
        status(port: port) != next) {
      throw StateError('宿主切换后同端口重绑或代际隔离失败');
    }
    if (ffi.fluxdo_net_shutdown_if_generation(original) != -2 ||
        ffi.fluxdo_net_shutdown_if_generation(next ^ (1 << 32)) != -2 ||
        ffi.fluxdo_net_shutdown_if_generation(0) != -1 ||
        status(port: port) != next) {
      throw StateError('过期或无效代际影响了新核心');
    }
    if (ffi.fluxdo_net_shutdown_if_generation(next) != 0 || status() != next) {
      throw StateError('当前宿主条件关停失败');
    }
    ffi.fluxdo_net_shutdown();
    if (status() != next) throw StateError('重复关闭意外改变宿主代际');
    // 仅注册回环解析器，不发起域名查询。
    if (start(next, 0, doh: true) <= 0) throw StateError('无法启动 DNS 测试核心');
    using((arena) {
      Pointer<Char> arg(String text) =>
          text.toNativeUtf8(allocator: arena).cast<Char>();
      final config = jsonEncode({
        'enabled': true,
        'hosts': ['edge.test'],
        'probeHost': 'edge.test',
      });
      if (ffi.fluxdo_net_set_edge_select(arg(config)) != 0 ||
          ffi.fluxdo_net_edge_select_reselect(arg('manual')) != -1) {
        throw StateError('固定地址时应接受优选配置并禁止测速');
      }
      _checkEdgeSelect(bridge, running: true, enabled: true);
      if (ffi.fluxdo_net_set_edge_select(arg('{"enabled":false}')) != 0) {
        throw StateError('停用节点优选失败');
      }
      _checkEdgeSelect(bridge, running: true);
    });
    checkDnsCache(bridge, requireResolver: true);
    ffi.fluxdo_net_clear_dns_cache();
    checkDnsCache(bridge, requireResolver: true);
    ffi.fluxdo_net_shutdown();
    // 通过仍由 C 接口返回的字符串验证所有权和释放，不输出证书材料。
    if (_readCJson(ffi, ffi.fluxdo_net_generate_ca())['ok'] != true) {
      throw StateError('测试证书生成失败');
    }
    _render(ffi);
  } finally {
    ffi.fluxdo_net_detach_host();
    bridge.dispose();
  }
}

/// 首次请求先上传再原样返回，分别覆盖可写通知和下载回执。
Future<void> _checkEventPort(FluxdoFfi ffi, NetworkStatusBridge bridge) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final payload = Uint8List(2 * 1024 * 1024 + 13);
  for (var i = 0; i < payload.length; i++) {
    payload[i] = i % 251;
  }
  // 发送方等 Dart 消费后再发下一个字节，避免靠固定延时猜测分块边界。
  final prefix = List.generate(2, (_) => Completer<void>());
  server.listen((request) async {
    try {
      final response = request.response;
      response.contentLength = payload.length;
      if (request.method == 'POST') {
        var received = 0;
        await for (final bytes in request) {
          for (final byte in bytes) {
            if (received >= payload.length || byte != payload[received]) {
              response.statusCode = 400;
            }
            received++;
          }
        }
        if (received != payload.length) response.statusCode = 400;
        response.bufferOutput = false;
        for (var i = 0; i < prefix.length; i++) {
          response.add([payload[i]]);
          await response.flush();
          await prefix[i].future;
        }
        response.add(Uint8List.sublistView(payload, prefix.length));
      } else {
        response.add(payload);
      }
      await response.close();
    } on IOException {
      // 验证背压时会主动取消第二个请求。
    }
  });
  int start(int host, {bool upload = false}) => using((arena) {
    final meta = jsonEncode({
      'host_id': host,
      'method': upload ? 'POST' : 'GET',
      'has_body': upload,
      if (upload)
        'headers': [
          ['content-length', payload.length.toString()],
        ],
      'url': 'http://127.0.0.1:${server.port}/',
    });
    final id = ffi.fluxdo_net_request_start(
      meta.toNativeUtf8(allocator: arena).cast<Char>(),
    );
    if (id == 0) throw StateError('启动回环请求失败');
    return id;
  });
  final done = Completer<void>();
  final gate = NetworkUploadGate();
  final chunks = <Uint8List>[];
  var received = 0;
  var head = false;
  late final int requestId;
  NetworkEventPort? host;
  try {
    host = NetworkEventPort.open(ffi, (id, kind, bytes) {
      if (done.isCompleted) return;
      try {
        if (id != requestId) throw StateError('响应请求号不一致');
        switch (kind) {
          case NetCoreEventKind.writable:
            if (bytes.isNotEmpty) throw StateError('可写事件不应携带数据');
            gate.writable();
          case NetCoreEventKind.head:
            if (head || jsonDecode(utf8.decode(bytes))['status'] != 200) {
              throw StateError('响应头无效');
            }
            head = true;
          case NetCoreEventKind.data:
            if (!head) throw StateError('响应体早于响应头');
            if (bytes.isEmpty) throw StateError('响应数据块为空');
            if (received < prefix.length) {
              if (bytes.length != 1 || bytes.first != payload[received]) {
                throw StateError('逐字节发送的响应前缀不一致');
              }
              prefix[received].complete();
            }
            received += bytes.length;
            chunks.add(bytes);
          case NetCoreEventKind.done:
            if (!head || bytes.isNotEmpty || received != payload.length) {
              throw StateError('响应不完整');
            }
            done.complete();
          case NetCoreEventKind.error:
            throw StateError('回环请求失败 ${utf8.decode(bytes)}');
        }
      } catch (error, stack) {
        done.completeError(error, stack);
      } finally {
        if (done.isCompleted) gate.stop();
      }
    });
    requestId = start(host.id, upload: true);
    Future<void> send() async {
      var sent = 0;
      while (sent < payload.length) {
        final size = (payload.length - sent).clamp(
          0,
          NetworkUploadWriter.maxChunkBytes,
        );
        final code = NetworkUploadWriter.write(
          ffi,
          requestId,
          payload,
          sent,
          size,
        );
        if (code == 0) {
          sent += size;
        } else if (code != NetworkUploadGate.wouldBlock ||
            !await gate.wait(
              ffi.fluxdo_net_request_watch_writable(requestId),
            )) {
          throw StateError('回环上传中止');
        }
      }
      ffi.fluxdo_net_request_finish(requestId);
    }

    await Future.wait([
      done.future,
      send(),
    ], eagerError: true).timeout(const Duration(seconds: 15));
    final metrics = bridge.readDiagnostics().active!.requestMetrics;
    if (metrics.pendingResponseBytes != 0 ||
        metrics.pendingResponseBudgetBytes != 0 ||
        metrics.peakPendingResponseBytes == 0 ||
        metrics.queuedUploadBytes != 0 ||
        metrics.peakQueuedUploadBytes == 0) {
      throw StateError('回环请求结束后的上传队列或响应回执异常');
    }
    await _checkBackpressure(ffi, bridge, start);
  } finally {
    gate.stop();
    host?.close();
    for (final part in prefix) {
      if (!part.isCompleted) part.complete();
    }
    await server.close(force: true);
  }
  // 只保存端口交付的引用。归还全部回执并关闭宿主后，早先的数据也必须保持完整。
  var offset = 0;
  for (final chunk in chunks) {
    for (final byte in chunk) {
      if (byte != payload[offset++]) throw StateError('响应字节不一致');
    }
  }
}

/// 暂不消费第二个端口，强制下载停在预算上。取消任务后，未确认的字节仍归端口持有。
Future<void> _checkBackpressure(
  FluxdoFfi ffi,
  NetworkStatusBridge bridge,
  int Function(int) start,
) async {
  NativeRequestMetrics read() =>
      bridge.readDiagnostics().active!.requestMetrics;
  Future<NativeRequestMetrics> until(
    bool Function(NativeRequestMetrics) ready,
  ) async {
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(seconds: 10)) {
      final metrics = read();
      if (ready(metrics)) return metrics;
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    throw StateError('等待请求统计超时，当前值 ${read().toFields()}');
  }

  final before = await until((m) => m.inFlight == 0);
  final port = ReceivePort();
  final host = ffi.fluxdo_net_register_event_port(
    port.sendPort.nativePort,
    NativeApi.postCObject.cast(),
  );
  try {
    if (host == 0) throw StateError('注册背压测试端口失败');
    final request = start(host);
    final waiting = await until((m) => m.responseBudgetWaiters == 1);
    if (waiting.inFlight != 1 ||
        waiting.pendingResponseBytes == 0 ||
        waiting.pendingResponseBudgetBytes < waiting.pendingResponseBytes ||
        waiting.responseBudgetWaits != before.responseBudgetWaits + 1) {
      throw StateError('下载预算耗尽时统计不符 ${waiting.toFields()}');
    }
    ffi.fluxdo_net_request_cancel(request);
    ffi.fluxdo_net_request_cancel(request);
    final cancelled = await until((m) => m.inFlight == 0);
    if (cancelled.cancelled != before.cancelled + 1 ||
        cancelled.responseBudgetWaiters != 0 ||
        cancelled.responseBudgetWaitMicros <= before.responseBudgetWaitMicros ||
        cancelled.pendingResponseBytes != waiting.pendingResponseBytes) {
      throw StateError('取消后的任务和端口统计不符 ${cancelled.toFields()}');
    }
  } finally {
    ffi.fluxdo_net_unregister_event_host(host);
    port.close();
  }
  final released = read();
  if (released.pendingResponseBytes != 0 ||
      released.pendingResponseBudgetBytes != 0 ||
      released != bridge.read().active!.diagnostics.requestMetrics) {
    throw StateError('端口注销后完整状态与日志诊断不一致 ${released.toFields()}');
  }
}

/// 连续提交两次无效配置，验证通知、取批和释放，不创建监听或发起网络请求。
Future<void> _checkLogBatch(FluxdoFfi ffi) async {
  ffi.fluxdo_net_init_logging();
  // 端口先于原生宿主消失时，首次投递失败必须立即摘除该订阅。
  final closed = RawReceivePort();
  final int staleHost;
  try {
    final nativePort = closed.sendPort.nativePort;
    if (ffi.fluxdo_net_register_log_port(0, NativeApi.postCObject.cast()) !=
            0 ||
        ffi.fluxdo_net_register_log_port(nativePort, nullptr) != 0) {
      throw StateError('无效日志端口被接受');
    }
    staleHost = ffi.fluxdo_net_register_log_port(
      nativePort,
      NativeApi.postCObject.cast(),
    );
  } finally {
    closed.close();
  }
  if (staleHost == 0) throw StateError('日志测试端口注册失败');
  NetworkLogPort? port;
  try {
    final ready = Completer<int>();
    port = NetworkLogPort.tryOpen(ffi, ready.complete);
    if (port == null) throw StateError('日志宿主注册失败');
    final host = port.id;
    for (var i = 0; i < 2; i++) {
      if (ffi.fluxdo_net_init(nullptr) != -1) throw StateError('错误配置未被拒绝');
    }
    if (await ready.future.timeout(const Duration(seconds: 5)) != host) {
      throw StateError('日志通知投递给了错误的宿主');
    }
    final batch = _readCJson(ffi, ffi.fluxdo_net_take_log_batch(host, 0));
    final warnings = (batch['records'] as List).where(
      (row) =>
          row['level'] == 2 &&
          row['timestampMs'] is int &&
          row['target'] == 'fluxdo_net::ffi' &&
          row['fields'] is Map,
    );
    if (batch['dropped'] != 0 || warnings.length < 2) {
      throw StateError('日志批次未包含预期的配置警告');
    }
    _checkNoLogBatch(ffi, staleHost);
    // 留下尚未消费的通知与日志，确保注销后没有残留，重复关闭也无副作用。
    ffi.fluxdo_net_init(nullptr);
    port.close();
    _checkNoLogBatch(ffi, host);
  } finally {
    ffi.fluxdo_net_unregister_log_host(staleHost);
    port?.close();
  }
}

void _checkNoLogBatch(FluxdoFfi ffi, int host) {
  final stale = ffi.fluxdo_net_take_log_batch(host, 1);
  if (stale != nullptr) {
    ffi.fluxdo_net_free_string(stale);
    throw StateError('已注销的日志宿主仍能取批');
  }
}

/// 校验 C 接口启动的回环核心与 FRB 查询的端口、代际和诊断一致。
int checkNetworkStatus(NetworkStatusBridge bridge, {int? port}) {
  // 离线宿主允许返回未知，调用本身必须在启动前、运行中和停机后都可用。
  bridge.readRouteKey();
  final native = bridge.read();
  final active = native.active;
  final generation = native.hostGeneration;
  if (generation <= 0 ||
      (active != null) != (port != null) ||
      active?.port != port ||
      active?.doh == true) {
    throw StateError('核心状态与预期不一致，预期端口 $port');
  }
  if (active != null &&
      (active.establishedConnections != 0 ||
          active.pooledHttp1Idle != 0 ||
          active.pooledHttp2 != 0 ||
          active.pooledHttp3 != 0 ||
          active.activeWebviewTunnels != 0)) {
    throw StateError('独立测试核心启动后应无在用连接');
  }
  _checkDiagnostics(native, bridge.readDiagnostics());
  _checkEdgeSelect(bridge, running: active != null);
  return generation;
}

/// 独立诊断和完整状态取自同一宿主，日志不应携带采样 UA 和调试探针证书。
void _checkDiagnostics(
  NetworkStatusSnapshot status,
  NativeNetworkDiagnostics diagnostic,
) {
  final active = diagnostic.active;
  final full = status.active?.diagnostics;
  if (diagnostic.hostGeneration != status.hostGeneration ||
      (active == null) != (full == null)) {
    throw StateError('诊断对应的宿主或启停状态不一致');
  }
  if (active == null || full == null) return;
  if (active.requestMetrics != full.requestMetrics ||
      active.requestMetrics.toFields().values.any((value) => value != 0)) {
    throw StateError('新启动的核心保留了旧请求统计');
  }
  final expected = full.template.toFields()..remove('user_agent');
  (expected['h3'] as Map).remove('probe_ca_pem');
  if (active.systemProxy != full.systemProxy ||
      active.templateMode != full.templateMode ||
      active.templatePreset != full.templatePreset ||
      active.templateSource != full.templateSource ||
      !_equal(active.template.toFields(), expected)) {
    throw StateError('独立诊断与完整状态的模板字段不一致');
  }
}

void _checkEdgeSelect(
  NetworkStatusBridge bridge, {
  required bool running,
  bool enabled = false,
}) {
  final native = bridge.readEdgeSelectStatus();
  final raw = native.stateJson;
  final state = raw == null ? null : jsonDecode(raw);
  if (native.enabled != enabled ||
      native.phase != 'idle' ||
      native.winner != null ||
      native.tested != 0 ||
      native.passed != 0 ||
      native.lastRaceAt != null ||
      (enabled
          ? state is! Map || state['probeHost'] != 'edge.test'
          : !_equal(state, running ? {} : null))) {
    throw StateError('节点优选的启停状态或持久化语义有误');
  }
}

/// 仅在无外部写入的独立测试进程对照统计与完整查询。
void checkDnsCache(NetworkStatusBridge bridge, {bool requireResolver = false}) {
  final summary = bridge.readDnsCache(includeRecords: false);
  final full = bridge.readDnsCache(includeRecords: true);
  final stats = full.stats;
  if (summary.records.isNotEmpty ||
      summary.stats != stats ||
      (requireResolver && stats.resolverCount == 0)) {
    throw StateError('DNS 统计与明细查询不一致');
  }
  for (final record in full.records) {
    if (record.host.isEmpty || record.kind.isEmpty || record.ttlMs < 0) {
      throw StateError('DNS 明细字段无效');
    }
  }
}

bool _equal(Object? left, Object? right) {
  if (left is Map && right is Map) {
    return left.length == right.length &&
        left.keys.every(
          (key) => right.containsKey(key) && _equal(left[key], right[key]),
        );
  }
  if (left is List && right is List) {
    return left.length == right.length &&
        left.asMap().entries.every((e) => _equal(e.value, right[e.key]));
  }
  return left == right;
}

Map<String, dynamic> _readCJson(FluxdoFfi ffi, Pointer<Char> ptr) {
  if (ptr == nullptr) throw StateError('核心未返回 JSON');
  try {
    return jsonDecode(ptr.cast<Utf8>().toDartString()) as Map<String, dynamic>;
  } finally {
    ffi.fluxdo_net_free_string(ptr);
  }
}

/// 跨 FFI 验证指针层数、size_t、像素布局及原生分配的缓冲区归还路径。
void _render(FluxdoFfi ffi) => using((arena) {
  const svg =
      '<svg xmlns="http://www.w3.org/2000/svg" width="2" height="1">'
      '<rect width="2" height="1" fill="#123456"/></svg>';
  final source = svg.toNativeUtf8(allocator: arena);
  final pixels = arena<Pointer<Uint8>>();
  final length = arena<Size>();
  final width = arena<Uint32>();
  final height = arena<Uint32>();
  final code = ffi.fluxdo_svg_render_rgba(
    source.cast(),
    source.length,
    2,
    1,
    pixels,
    length,
    width,
    height,
    nullptr,
    nullptr,
  );
  if (code != 0 || pixels.value == nullptr)
    throw StateError('SVG 光栅化失败，返回 $code');
  try {
    if (length.value != 8 ||
        width.value != 2 ||
        height.value != 1 ||
        pixels.value[0] != 0x12 ||
        pixels.value[1] != 0x34 ||
        pixels.value[2] != 0x56 ||
        pixels.value[3] != 0xff) {
      throw StateError('SVG 像素数据异常');
    }
  } finally {
    ffi.fluxdo_svg_buffer_free(pixels.value, length.value);
  }
});
