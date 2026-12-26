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
import 'smoke.dart' show checkDnsCache, checkNetworkStatus;

/// 独立进程验证两种接口在多个 isolate 中共享同一宿主。
Future<void> main() async {
  if (Platform.environment['FLUTTER_TEST'] != 'true' ||
      (Platform.environment['FLUXDO_TEST_CORE'] ?? '').isEmpty) {
    throw StateError('请通过 mise r bridge:probe 运行，需明确指定本次构建的产物');
  }
  final (ffi, bridge) = await _initialize();
  try {
    final generation = checkNetworkStatus(bridge);
    checkDnsCache(bridge);
    final port = using((arena) {
      final config = '{"bind_port":0,"enable_doh":false}'.toNativeUtf8(
        allocator: arena,
      );
      return ffi.fluxdo_net_init(config.cast());
    });
    if (port <= 0) throw StateError('本机网络核心未能启动');
    try {
      final workerGeneration = await _workerGeneration(port);
      final current = checkNetworkStatus(bridge, port: port);
      if (current != generation || workerGeneration != current) {
        throw StateError('不同 isolate 读到了不同的宿主代际');
      }
      await _checkKilledReceiver(ffi, bridge);
      // 回环请求可能在池中保留空闲连接，这里只校验代际和监听端口。
      final after = bridge.read();
      if (after.hostGeneration != generation || after.active?.port != port) {
        throw StateError('后台端口退出影响了其他宿主');
      }
    } finally {
      ffi.fluxdo_net_shutdown();
    }
    checkNetworkStatus(bridge);
    await _checkLogPortExit(ffi);
    ffi.fluxdo_net_detach_host();
    if (checkNetworkStatus(bridge) == generation) {
      throw StateError('宿主切换后仍读到旧代际');
    }
    stdout.writeln('[OK] C ABI 与 FRB 共用原生核心，跨 isolate 网络状态、诊断、DNS 缓存和节点优选状态一致');
  } finally {
    bridge.dispose();
  }
}

/// 日志还在队列里且通知已发出时，后续日志不会再次唤醒该端口。
/// 此时只能由宿主结束时的清理释放订阅，不能靠下一次投递失败补救。
Future<void> _checkLogPortExit(FluxdoFfi ffi) async {
  ffi.fluxdo_net_init_logging();
  bool take(int id, {required bool flush}) {
    final batch = ffi.fluxdo_net_take_log_batch(id, flush ? 1 : 0);
    if (batch == nullptr) return false;
    ffi.fluxdo_net_free_string(batch);
    return true;
  }

  var notified = Completer<int>();
  final peer = NetworkLogPort.tryOpen(ffi, (id) => notified.complete(id));
  if (peer == null) throw StateError('主 isolate 日志端口注册失败');
  const timeout = Duration(seconds: 5);
  Future<void> readPeer() async {
    if (await notified.future.timeout(timeout) != peer.id ||
        !take(peer.id, flush: false)) {
      throw StateError('主 isolate 未收到日志通知或无法取批');
    }
    notified = Completer<int>();
  }

  try {
    for (final force in [false, true]) {
      final ready = ReceivePort();
      final exited = ReceivePort();
      Isolate? worker;
      try {
        worker = await Isolate.spawn(
          _leaveLogsPending,
          (ready.sendPort, force),
          onExit: exited.sendPort,
          onError: ready.sendPort,
        );
        final id = await ready.first.timeout(timeout);
        if (id is! int || id == peer.id) throw StateError('日志订阅异常 $id');
        await readPeer();
        if (force) worker.kill(priority: Isolate.immediate);
        await exited.first.timeout(timeout);
        worker = null;

        // 主动取批不会确认旧通知。即便终结器延后运行，也不会产生新的投递。
        final clock = Stopwatch()..start();
        while (true) {
          ffi.fluxdo_net_init(nullptr);
          final pending = take(id, flush: true);
          await readPeer();
          if (!pending) break;
          if (clock.elapsed > timeout) throw StateError('已退出的 isolate 仍持有日志队列');
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      } finally {
        worker?.kill(priority: Isolate.immediate);
        ready.close();
        exited.close();
      }
    }
    stdout.writeln('[OK] 日志订阅不阻止自然退出，强制退出也能回收未取批次，其他订阅正常');
  } finally {
    peer.close();
  }
}

Future<void> _leaveLogsPending((SendPort, bool) args) async {
  final (ready, force) = args;
  final ffi = FluxdoCoreLibrary.open(FluxdoModule.net)!;
  final notified = Completer<int>();
  final port = NetworkLogPort.tryOpen(ffi, notified.complete);
  if (port == null) throw StateError('工作 isolate 日志端口注册失败');
  ffi.fluxdo_net_init(nullptr);
  ready.send(await notified.future.timeout(const Duration(seconds: 5)));
  // 自然退出时只留下日志端口。强制退出时保持任务未结束，等主 isolate 终止。
  if (force) await Future<void>.delayed(const Duration(minutes: 1));
}

/// 在下载因回执耗尽而停读时强制退出。不能靠新请求触发投递失败来清理旧端口。
Future<void> _checkKilledReceiver(
  FluxdoFfi ffi,
  NetworkStatusBridge bridge,
) async {
  NativeRequestMetrics read() =>
      bridge.readDiagnostics().active!.requestMetrics;
  Future<void> until(
    bool Function(NativeRequestMetrics) ready,
    String error,
  ) async {
    final clock = Stopwatch()..start();
    while (!ready(read())) {
      if (clock.elapsed > const Duration(seconds: 5)) {
        throw StateError('$error ${read().toFields()}');
      }
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  final before = read();
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final ready = ReceivePort();
  final exited = ReceivePort();
  final first = Completer<NetCoreEventKind>();
  final terminal = Completer<NetCoreEventKind>();
  final received = <int>[];
  NetworkEventPort? peer;
  Isolate? worker;
  try {
    server.listen((request) async {
      final response = request.response;
      try {
        final payload = request.uri.path == '/peer'
            ? const [42]
            : Uint8List(2 * 1024 * 1024);
        response.contentLength = payload.length;
        response.add(payload);
        await response.close();
      } on IOException {
        // 终结器可能在服务端写完前取消请求。
      }
    });
    // 主 isolate 的请求已收到响应头，但尚未开始读正文。它必须跨过另一个宿主的退出。
    peer = NetworkEventPort.open(ffi, (_, kind, bytes) {
      if (!first.isCompleted) first.complete(kind);
      if (kind == NetCoreEventKind.data) received.addAll(bytes);
      if (kind == NetCoreEventKind.done || kind == NetCoreEventKind.error) {
        terminal.complete(kind);
      }
    });
    final peerId = _start(ffi, peer.id, server.port, peer: true);
    if (peerId == 0 ||
        await first.future.timeout(const Duration(seconds: 10)) !=
            NetCoreEventKind.head) {
      throw StateError('主 isolate 请求未收到响应头');
    }
    worker = await Isolate.spawn(
      _subscribe,
      (ready.sendPort, server.port),
      onExit: exited.sendPort,
      onError: ready.sendPort,
    );
    final result = await ready.first.timeout(const Duration(seconds: 10));
    if (result is! int) throw StateError('后台订阅失败 $result');
    await until(
      (m) =>
          m.inFlight == 2 &&
          m.pendingResponseBytes > 0 &&
          m.responseBudgetWaiters == 1,
      '工作 isolate 未产生下载背压',
    );
    // 两个宿主分别停在响应头和回执额度上。先拒绝错误配置，再正常更新 UA。
    final old = bridge.read();
    final port = old.active!.port;
    int reconfigure(Map<String, Object> changes) => using((arena) {
      final config = jsonEncode({
        'bind_port': port,
        'enable_doh': false,
        '_host_generation': old.hostGeneration,
        ...changes,
      }).toNativeUtf8(allocator: arena);
      return ffi.fluxdo_net_ensure_init(config.cast());
    });
    final rejected = reconfigure({
      'fingerprint_preset': 'invalid-probe-preset',
    });
    final missingKey = reconfigure({
      'webview_mitm': true,
      'ca_cert_pem': 'probe-missing-key',
    });
    // 故意按相反顺序解码，后一次失败不可覆盖前一次。
    final caError = bridge.readStartFailure(missingKey);
    final presetError = bridge.readStartFailure(rejected);
    final retained = bridge.read();
    if (caError == null ||
        caError.kind != NetCoreStartFailureKind.incompleteCa ||
        caError.stage != NetCoreStartStage.certificate ||
        caError.retryable ||
        presetError == null ||
        presetError.kind != NetCoreStartFailureKind.unknownPreset ||
        presetError.stage != NetCoreStartStage.fingerprint ||
        presetError.retryable ||
        presetError.code != rejected ||
        caError.code != missingKey ||
        retained.hostGeneration != old.hostGeneration ||
        retained.active?.port != port ||
        retained.active?.establishedConnections !=
            old.active!.establishedConnections ||
        retained.active?.diagnostics.requestMetrics !=
            old.active!.diagnostics.requestMetrics) {
      throw StateError('启动错误分类不匹配，或拒绝配置后原连接池、在途请求发生变化');
    }
    stdout.writeln('[OK] 两次失败逆序解码，指纹与证书错误独立，原实例继续服务');
    final refreshed = reconfigure({
      'fingerprint_user_agent': 'FluxDO-Bridge-Probe',
    });
    final current = bridge.read();
    final active = current.active;
    if (refreshed != port ||
        current.hostGeneration != old.hostGeneration ||
        active == null ||
        active.port != port ||
        active.establishedConnections != 0 ||
        active.diagnostics.requestMetrics.inFlight != 2 ||
        active.diagnostics.requestMetrics.pendingResponseBytes == 0 ||
        active.diagnostics.requestMetrics.responseBudgetWaiters != 1) {
      throw StateError('更新 UA 后新连接池、宿主或下载背压状态异常');
    }
    worker.kill(priority: Isolate.immediate);
    await exited.first.timeout(const Duration(seconds: 10));
    worker = null;
    await until(
      (m) =>
          m.inFlight == 1 &&
          m.cancelled == before.cancelled + 1 &&
          m.responseBudgetWaiters == 0 &&
          m.pendingResponseBytes == 0 &&
          m.pendingResponseBudgetBytes == 0,
      '工作 isolate 退出后仍占用请求资源',
    );
    // 旧请求资源已清空后只探测一次，确认旧宿主号也已失效。
    final id = _start(ffi, result, server.port);
    if (id != 0) {
      ffi.fluxdo_net_request_cancel(id);
      throw StateError('已退出的 isolate 仍可启动网络请求');
    }
    ffi.fluxdo_net_request_resume(peerId);
    if (await terminal.future.timeout(const Duration(seconds: 10)) !=
            NetCoreEventKind.done ||
        received.length != 1 ||
        received.single != 42) {
      throw StateError('其他宿主退出后主 isolate 的下载未正常完成');
    }
    await until(
      (m) =>
          m.inFlight == 0 &&
          m.pendingResponseBudgetBytes == 0 &&
          m.cancelled == before.cancelled + 1,
      '主 isolate 请求结束后资源未清空',
    );
    stdout.writeln('[OK] 拒绝无效配置和更新 UA 均保留下载背压，isolate 退出后回收资源，主 isolate 下载正常');
  } finally {
    worker?.kill(priority: Isolate.immediate);
    peer?.close();
    ready.close();
    exited.close();
    await server.close(force: true);
  }
}

void _subscribe((SendPort, int) args) {
  final (ready, port) = args;
  final ffi = FluxdoCoreLibrary.open(FluxdoModule.net)!;
  late final NetworkEventPort host;
  host = NetworkEventPort.open(ffi, (_, kind, bytes) {
    if (kind == NetCoreEventKind.head) {
      Isolate.current.pause();
      ready.send(host.id);
    }
    if (kind == NetCoreEventKind.error) ready.send(utf8.decode(bytes));
  });
  if (_start(ffi, host.id, port) == 0) throw StateError('后台请求未能启动');
}

int _start(FluxdoFfi ffi, int hostId, int port, {bool peer = false}) {
  final meta = jsonEncode({
    'host_id': hostId,
    'method': 'GET',
    'url': 'http://127.0.0.1:$port/${peer ? 'peer' : 'download'}',
    'defer_response_body': peer,
  });
  return using(
    (arena) => ffi.fluxdo_net_request_start(
      meta.toNativeUtf8(allocator: arena).cast(),
    ),
  );
}

// 单独创建闭包，只跨 isolate 传端口，避免捕获主 isolate 的动态库句柄。
Future<int> _workerGeneration(int port) =>
    Isolate.run(() => _readInWorker(port));

Future<int> _readInWorker(int port) async {
  final (ffi, bridge) = await _initialize();
  try {
    checkDnsCache(bridge);
    final generation = ffi.fluxdo_net_host_generation();
    if (ffi.fluxdo_net_shutdown_if_generation(generation ^ (1 << 32)) != -2 ||
        checkNetworkStatus(bridge, port: port) != generation) {
      throw StateError('后台 isolate 未能隔离过期宿主的关停请求');
    }
    return generation;
  } finally {
    bridge.dispose();
  }
}

Future<(FluxdoFfi, NetworkStatusBridge)> _initialize() async {
  final selected = FluxdoCoreLibrary.resolve(
    FluxdoModule.net,
    onError: stderr.writeln,
  );
  if (selected == null) throw StateError('无法加载原生核心');
  return (selected.bindings, await NetworkStatusBridge.open(selected));
}
