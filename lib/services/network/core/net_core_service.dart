import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:jni/jni.dart';

import '../../native/fluxdo_core_library.dart';
import '../../native/network_status_bridge.dart';
import '../../network_logger.dart';
import '../../storage/secret_store.dart';
import '../../storage/system_secret_store.dart';
import '../doh/ech_dns_policy.dart';
import '../doh/ip_preference.dart';
import '../edge_select/edge_select_models.dart';
import '../fingerprint/fingerprint_template_service.dart';
import '../proxy/proxy_settings_service.dart';
import 'net_core_bindings.dart';
import 'net_core_diagnostics.dart';
import 'network_health_monitor.dart';

export '../../native/network_status_bridge.dart'
    show NetCoreStartFailure, NetCoreStartFailureKind, NetCoreStartStage;

/// 后台控制 Isolate 启动/确保启动命令的结果快照。
final class NetCoreStartResult {
  const NetCoreStartResult({required this.port, this.status, this.failure});

  /// C 接口返回的端口或负错误码，状态查询失败也保留原始结果。
  final int port;
  final NetCoreStatus? status;
  final NetCoreStartFailure? failure;

  // 必须确认没有仍在服务的实例。状态查询失败时不能据此重放启动。
  bool get _canChangePort =>
      port < 0 &&
      status?.running == false &&
      failure?.stage == NetCoreStartStage.listener &&
      (failure?.kind == NetCoreStartFailureKind.portInUse ||
          failure?.kind == NetCoreStartFailureKind.permissionDenied);
}

/// 条件关停命令的执行结果。
enum NetCoreShutdownResult {
  /// 原生确认在匹配宿主代际下完成了关停。
  stopped,

  /// 宿主代际已推进（已被 detach 替换），原生未触碰新宿主的核心。
  staleGeneration,
}

/// 网络核心耗时同步控制 FFI 的异步执行器抽象。
///
/// 生产实现通过后台常驻控制 Isolate 调用原生控制接口和状态桥接，
/// 绝不在后台 Isolate 注册日志或事件回调；测试可注入替身或自定义 worker 入口
/// 验证串行保序、宿主代际防复活、错误真实传播与主线程非阻塞行为。
abstract class NetCoreControlExecutor {
  Future<int> readHostGeneration();

  Future<NetCoreStartResult> start(
    String configJson, {
    required bool forceRestart,
  });

  Future<NetCoreShutdownResult> shutdown({int? expectedHostGeneration});

  Future<NetCoreStatus> readStatus();

  Future<int?> readRouteKey();

  Future<NetCoreDiagnosticSnapshot> readDiagnostics();

  Future<String?> generateCa();

  Future<NetCoreDnsCache> readDnsCache({required bool includeRecords});

  Future<EdgeSelectStatus?> readEdgeSelectStatus();

  Future<void> dispose();
}

/// 后台常驻控制 Isolate 执行器：顺序执行耗时同步 FFI，不阻塞主 isolate。
@visibleForTesting
class IsolateNetCoreControlExecutor implements NetCoreControlExecutor {
  IsolateNetCoreControlExecutor({
    void Function(SendPort)? workerEntryPoint,
  }) : _workerEntryPoint = workerEntryPoint ?? _controlIsolateEntry;

  final void Function(SendPort) _workerEntryPoint;
  Future<_ControlWorkerHandle>? _workerFuture;

  Future<_ControlWorkerHandle> _ensureWorker() {
    final existing = _workerFuture;
    if (existing != null) return existing;
    late final Future<_ControlWorkerHandle> created;
    created = () async {
      try {
        return await _spawnWorker();
      } catch (_) {
        if (identical(_workerFuture, created)) {
          _workerFuture = null;
        }
        rethrow;
      }
    }();
    _workerFuture = created;
    return created;
  }

  Future<_ControlWorkerHandle> _spawnWorker() async {
    final initPort = ReceivePort();
    final exitPort = ReceivePort();
    final errorPort = ReceivePort();
    final handshake = Completer<SendPort>();

    StreamSubscription<dynamic>? initSub;
    StreamSubscription<dynamic>? exitSub;
    StreamSubscription<dynamic>? errorSub;

    void failHandshake(Object error) {
      if (!handshake.isCompleted) {
        handshake.completeError(error);
      }
    }

    initSub = initPort.listen((dynamic message) {
      if (message is SendPort && !handshake.isCompleted) {
        handshake.complete(message);
      } else {
        failHandshake(StateError('网络核心控制 Isolate 握手消息无效'));
      }
    });
    exitSub = exitPort.listen((_) {
      failHandshake(StateError('网络核心控制 Isolate 在握手前意外退出'));
    });
    errorSub = errorPort.listen((dynamic error) {
      failHandshake(StateError('网络核心控制 Isolate 启动异常: $error'));
    });

    try {
      final isolate = await Isolate.spawn<SendPort>(
        _workerEntryPoint,
        initPort.sendPort,
        onExit: exitPort.sendPort,
        onError: errorPort.sendPort,
        debugName: 'net_core_control',
      );
      final commandPort = await handshake.future;
      await initSub.cancel();
      initPort.close();

      return _ControlWorkerHandle(
        isolate: isolate,
        commandPort: commandPort,
        exitPort: exitPort,
        errorPort: errorPort,
        exitSub: exitSub,
        errorSub: errorSub,
        onClosed: (closedHandle) {
          final current = _workerFuture;
          if (current != null) {
            unawaited(
              current.then(
                (resolved) {
                  if (identical(resolved, closedHandle)) {
                    _workerFuture = null;
                  }
                },
                onError: (_) {},
              ),
            );
          }
        },
      );
    } catch (_) {
      await initSub.cancel();
      await exitSub.cancel();
      await errorSub.cancel();
      initPort.close();
      exitPort.close();
      errorPort.close();
      rethrow;
    }
  }

  Future<T> _send<T>(Map<String, Object?> payload) async {
    final worker = await _ensureWorker();
    return worker.request<T>(payload);
  }

  @override
  Future<int> readHostGeneration() async {
    final gen = await _send<int>({'op': 'hostGeneration'});
    if (gen <= 0) {
      throw StateError('读取原生宿主代际失败 (code=$gen)');
    }
    return gen;
  }

  @override
  Future<NetCoreStartResult> start(
    String configJson, {
    required bool forceRestart,
  }) async {
    final result = await _send<Map<Object?, Object?>>({
      'op': 'start',
      'configJson': configJson,
      'forceRestart': forceRestart,
    });
    return NetCoreStartResult(
      port: result['port'] as int? ?? -1,
      status: result['status'] as NetCoreStatus?,
      failure: result['failure'] as NetCoreStartFailure?,
    );
  }

  @override
  Future<NetCoreShutdownResult> shutdown({int? expectedHostGeneration}) async {
    final status = await _send<String>({
      'op': 'shutdown',
      'expectedHostGeneration': expectedHostGeneration,
    });
    return switch (status) {
      'stopped' => NetCoreShutdownResult.stopped,
      'stale' => NetCoreShutdownResult.staleGeneration,
      _ => throw StateError('未知的关停状态: $status'),
    };
  }

  @override
  Future<NetCoreStatus> readStatus() => _send<NetCoreStatus>({'op': 'status'});

  @override
  Future<int?> readRouteKey() => _send<int?>({'op': 'routeKey'});

  @override
  Future<NetCoreDiagnosticSnapshot> readDiagnostics() =>
      _send<NetCoreDiagnosticSnapshot>({'op': 'diagnostics'});

  @override
  Future<String?> generateCa() => _send<String?>({'op': 'generateCa'});

  @override
  Future<NetCoreDnsCache> readDnsCache({required bool includeRecords}) =>
      _send<NetCoreDnsCache>({
        'op': 'dnsCache',
        'includeRecords': includeRecords,
      });

  @override
  Future<EdgeSelectStatus?> readEdgeSelectStatus() =>
      _send<EdgeSelectStatus?>({'op': 'edgeSelectStatus'});

  @override
  Future<void> dispose() async {
    final pending = _workerFuture;
    _workerFuture = null;
    if (pending == null) return;
    try {
      final worker = await pending;
      await worker.dispose();
    } catch (_) {
      // worker 启动失败或已退出时直接忽略。
    }
  }
}

class _ControlWorkerHandle {
  _ControlWorkerHandle({
    required this.isolate,
    required this.commandPort,
    required this.exitPort,
    required this.errorPort,
    required this._exitSub,
    required this._errorSub,
    required this._onClosed,
  }) {
    _responseSub = _responsePort.listen(_handleResponse);
    _exitSub.onData((_) => _failAllAndClose('网络核心控制 Isolate 已退出'));
    _errorSub.onData((dynamic error) {
      _failAllAndClose('网络核心控制 Isolate 异常: $error');
    });
  }

  final Isolate isolate;
  final SendPort commandPort;
  final ReceivePort exitPort;
  final ReceivePort errorPort;
  final void Function(_ControlWorkerHandle) _onClosed;

  final ReceivePort _responsePort = ReceivePort();
  late final StreamSubscription<dynamic> _responseSub;
  final StreamSubscription<dynamic> _exitSub;
  final StreamSubscription<dynamic> _errorSub;
  final Map<int, Completer<Object?>> _inflight = {};
  int _nextId = 1;
  bool _closed = false;

  Future<T> request<T>(Map<String, Object?> payload) {
    if (_closed) {
      return Future<T>.error(StateError('网络核心控制 Isolate 已关闭'));
    }
    final id = _nextId++;
    final completer = Completer<Object?>();
    _inflight[id] = completer;
    commandPort.send({
      ...payload,
      'id': id,
      'replyPort': _responsePort.sendPort,
    });
    return completer.future.then((value) => value as T);
  }

  void _handleResponse(dynamic message) {
    if (message is! Map) return;
    final id = message['id'] as int?;
    if (id == null) return;
    final completer = _inflight.remove(id);
    if (completer == null || completer.isCompleted) return;
    if (message['ok'] == true) {
      completer.complete(message['value']);
    } else {
      completer.completeError(
        StateError(message['error']?.toString() ?? '网络核心控制命令失败'),
      );
    }
  }

  void _failAllAndClose(String reason) {
    if (_closed) return;
    _closed = true;
    _onClosed(this);
    final pending = _inflight.values.toList();
    _inflight.clear();
    for (final completer in pending) {
      if (!completer.isCompleted) {
        completer.completeError(StateError(reason));
      }
    }
    unawaited(_cleanupPorts());
  }

  Future<void> dispose() async {
    if (_closed) return;
    try {
      await request<Object?>({'op': 'dispose'}).timeout(
        const Duration(seconds: 2),
        onTimeout: () => null,
      );
    } catch (_) {
      // 忽略退出竞态错误，随后兜底关闭端口。
    } finally {
      _failAllAndClose('网络核心控制 Isolate 已释放');
    }
  }

  Future<void> _cleanupPorts() async {
    await _responseSub.cancel();
    await _exitSub.cancel();
    await _errorSub.cancel();
    _responsePort.close();
    exitPort.close();
    errorPort.close();
  }
}

/// 后台控制 Isolate 只执行控制命令与只读查询，不注册日志或事件回调。
class _ControlNativeBridge {
  _ControlNativeBridge._(this._image)
    : _control = NetCoreControlBindings(_image.bindings);

  final FluxdoCoreImage _image;
  final NetCoreControlBindings _control;
  NetworkStatusBridge? _queries;

  // 命令队列串行执行。只缓存成功初始化的实例，查询失败由业务层处理。
  Future<NetworkStatusBridge> queries() async =>
      _queries ??= await NetworkStatusBridge.open(_image);

  static _ControlNativeBridge? open() {
    final image = FluxdoCoreLibrary.resolve(
      FluxdoModule.net,
      onError: (error) => throw StateError(error),
    );
    return image == null ? null : _ControlNativeBridge._(image);
  }

  int readHostGeneration() => _control.readHostGeneration();

  int start(String configJson) => _control.start(configJson);

  int ensureStart(String configJson) => _control.ensureStart(configJson);

  /// 携带期望代际时，在 Rust `LIFECYCLE_LOCK` 同一临界区内原子校验代际并关停，
  /// 彻底消除读代际与关停之间的竞态窗口。
  String shutdown({int? expectedHostGeneration}) {
    if (expectedHostGeneration == null) {
      _control.shutdown();
      return 'stopped';
    }
    final code = _control.shutdownIfGeneration(expectedHostGeneration);
    if (code == 0) return 'stopped';
    if (code == NetCoreControlBindings.staleHostGeneration) return 'stale';
    throw StateError('条件关停网络核心失败 (code=$code)');
  }

  Future<NetCoreStatus> readStatus() async =>
      NetCoreStatus.fromNative((await queries()).read());

  Future<NetCoreDiagnosticSnapshot> readDiagnostics() async =>
      NetCoreDiagnosticSnapshot.fromNative(
        (await queries()).readDiagnostics().active,
      );

  Future<NetCoreDnsCache> readDnsCache({required bool includeRecords}) async =>
      NetCoreDnsCache.fromNative(
        (await queries()).readDnsCache(includeRecords: includeRecords),
      );

  Future<EdgeSelectStatus> readEdgeSelectStatus() async =>
      EdgeSelectStatus.fromNative((await queries()).readEdgeSelectStatus());

  void dispose() => _queries?.dispose();

  String? generateCa() => _control.generateCa();
}

void _controlIsolateEntry(SendPort initPort) async {
  final commandPort = ReceivePort();
  initPort.send(commandPort.sendPort);

  _ControlNativeBridge? bridge;
  String? bridgeError;
  var bridgeAttempted = false;

  _ControlNativeBridge requireBridge() {
    if (!bridgeAttempted) {
      bridgeAttempted = true;
      try {
        bridge = _ControlNativeBridge.open();
        if (bridge == null) {
          bridgeError = '无法加载网络核心动态库';
        }
      } catch (error) {
        bridge = null;
        bridgeError = '加载网络核心动态库异常: $error';
      }
    }
    final native = bridge;
    if (native == null) {
      throw StateError(bridgeError ?? '网络核心动态库不可用');
    }
    return native;
  }

  // 初始化状态桥接需要 await，必须等当前命令完整返回才能取下一条命令。
  await for (final raw in commandPort) {
    if (raw is! Map) continue;
    final id = raw['id'] as int?;
    final replyPort = raw['replyPort'] as SendPort?;
    final op = raw['op'] as String?;
    if (id == null || replyPort == null || op == null) continue;

    if (op == 'dispose') {
      bridge?.dispose();
      replyPort.send({'id': id, 'ok': true, 'value': null});
      commandPort.close();
      return;
    }

    try {
      final native = requireBridge();
      switch (op) {
        case 'hostGeneration':
          final gen = native.readHostGeneration();
          if (gen <= 0) {
            replyPort.send({
              'id': id,
              'ok': false,
              'error': '读取原生宿主代际失败 (code=$gen)',
            });
            continue;
          }
          replyPort.send({'id': id, 'ok': true, 'value': gen});
        case 'start':
          final configJson = raw['configJson'] as String;
          final forceRestart = raw['forceRestart'] == true;
          // 先校验查询桥接，禁止在接口不匹配时启动或替换正在运行的核心。
          final queries = await native.queries();
          final port = forceRestart
              ? native.start(configJson)
              : native.ensureStart(configJson);
          NetCoreStartFailure? failure;
          if (port < 0) {
            try {
              failure = queries.readStartFailure(port);
            } catch (error) {
              // 只丢失分类。继续确认原实例状态，不重放启停操作。
              debugPrint('[NetCore] 读取启动错误失败 (${error.runtimeType})');
            }
          }
          NetCoreStatus? status;
          try {
            // 返回值描述本次配置是否生效，状态描述仍在运行的实例。失败时也要读取。
            status = NetCoreStatus.fromNative(queries.read());
          } catch (error) {
            // 查询失败不能重放启动，也不能据此推断原实例已停止。
            debugPrint('[NetCore] 启动后读取状态失败 (${error.runtimeType})');
          }
          replyPort.send({
            'id': id,
            'ok': true,
            'value': <String, Object?>{
              'port': port,
              'status': status,
              'failure': failure,
            },
          });
        case 'shutdown':
          final expectedGen = raw['expectedHostGeneration'] as int?;
          final result = native.shutdown(expectedHostGeneration: expectedGen);
          replyPort.send({'id': id, 'ok': true, 'value': result});
        case 'status':
          replyPort.send({
            'id': id,
            'ok': true,
            'value': await native.readStatus(),
          });
        case 'routeKey':
          final key = (await native.queries()).readRouteKey();
          replyPort.send({'id': id, 'ok': true, 'value': key});
        case 'diagnostics':
          replyPort.send({
            'id': id,
            'ok': true,
            'value': await native.readDiagnostics(),
          });
        case 'generateCa':
          replyPort.send({
            'id': id,
            'ok': true,
            'value': native.generateCa(),
          });
        case 'dnsCache':
          final cache = await native.readDnsCache(
            includeRecords: raw['includeRecords'] as bool,
          );
          replyPort.send({'id': id, 'ok': true, 'value': cache});
        case 'edgeSelectStatus':
          replyPort.send({
            'id': id,
            'ok': true,
            'value': await native.readEdgeSelectStatus(),
          });
        default:
          replyPort.send({
            'id': id,
            'ok': false,
            'error': '未知控制操作: $op',
          });
      }
    } catch (error) {
      replyPort.send({'id': id, 'ok': false, 'error': '$error'});
    }
  }
}

/// 网络核心的生命周期与配置。
///
/// 核心在所有模式下都运行：它既是 dio 的网络栈，也为 WebView 提供本地监听
/// （DoH / 代理模式下的 MITM）与指纹采样端点。配置变化时整体重启——
/// 配置项互相牵连（换 DoH 要换解析器、换代理要清连接池），整体重建比逐项同步可靠。
class NetCoreService {
  NetCoreService._()
    : _bindings = NetCoreBindings.instance,
      _controlExecutor = IsolateNetCoreControlExecutor(),
      _resetConnectionsHandler = null,
      _onNetworkReset = FingerprintTemplateService.instance.onNetworkReset,
      _clearDnsCacheHandler = null,
      _isAvailableOverride = null,
      _setEdgeSelectHandler = null,
      _edgeSelectStatusHandler = null,
      _edgeSelectReselectHandler = null,
      _lastInitErrorOverride = null,
      _readHostGenerationOverride = null,
      _onHealthMonitorReset = null;

  @visibleForTesting
  NetCoreService.forTesting({
    NetCoreBindings? bindings,
    required this._controlExecutor,
    this._resetConnectionsHandler,
    this._onNetworkReset,
    this._clearDnsCacheHandler,
    bool isAvailable = true,
    this._setEdgeSelectHandler,
    this._edgeSelectStatusHandler,
    this._edgeSelectReselectHandler,
    String? lastInitError,
    int? Function()? readHostGeneration,
    this._onHealthMonitorReset,
  }) : _bindings = bindings ?? NetCoreBindings.instance,
       _isAvailableOverride = isAvailable,
       _lastInitErrorOverride = lastInitError,
       _readHostGenerationOverride = readHostGeneration;

  static final NetCoreService instance = NetCoreService._();

  final NetCoreBindings _bindings;
  final NetCoreControlExecutor _controlExecutor;
  final Future<void> Function({required bool clearRouteHistory})?
  _resetConnectionsHandler;
  final void Function(int port)? _onNetworkReset;
  final Future<void> Function()? _clearDnsCacheHandler;
  final bool? _isAvailableOverride;
  final int Function(String configJson)? _setEdgeSelectHandler;
  final FutureOr<EdgeSelectStatus?> Function()? _edgeSelectStatusHandler;
  final int Function(String reason)? _edgeSelectReselectHandler;
  final String? _lastInitErrorOverride;
  final int? Function()? _readHostGenerationOverride;
  final void Function(String reason)? _onHealthMonitorReset;

  /// 串行化 start/stop，避免并发配置变更互相覆盖。
  Future<void> _pending = Future<void>.value();

  /// 宿主控制代际：detach 时递增，阻止已排队的旧 start/stop 在 detach 后复活或误关新核心。
  int _controlGeneration = 0;

  /// 本宿主周期从原生轻量控制接口绑定的 `HOST_GENERATION`。
  int? _boundHostGeneration;

  /// 后台 CA 生成单飞，避免多处同时触发重复耗时生成。
  Future<({String certPem, String keyPem})?>? _inFlightGenerateCa;

  NetCoreStatus _status = const NetCoreStatus.stopped();
  String? _lastError;
  NetCoreStartFailure? _lastStartFailure;
  String? _configSignature;
  NetCoreConfig? _lastConfig;

  /// 首次启动结束（无论成败）时完成。冷启动早期的请求在这里等一等，
  /// 而不是直接落到指纹最差的应急路径上去撞 CF。
  final Completer<void> _firstStart = Completer<void>();

  /// 核心当前状态。变化时通知，UI 与适配器据此切换。
  final ValueNotifier<NetCoreStatus> statusNotifier = ValueNotifier(
    const NetCoreStatus.stopped(),
  );

  /// 核心每次完成初始化或重建（`fluxdo_net_init` / `ensure_init` 成功）后递增，
  /// 供节点优选等附加策略在核心重建后重新下发。
  final ValueNotifier<int> coreStartedRevision = ValueNotifier(0);

  NetCoreStatus get status => _status;

  bool get isRunning => _status.running;

  /// 核心是否可用；不可用时 dio 回退到 Dart IO 应急路径。
  bool get isAvailable => _isAvailableOverride ?? _bindings.isAvailable;

  String? get lastError =>
      _lastError ?? _lastInitErrorOverride ?? _bindings.lastInitError;

  /// 最近一次启动被原生拒绝的原因，不含配置值或原生异常文本。
  NetCoreStartFailure? get lastStartFailure => _lastStartFailure;

  void _setStartError(String? message, [NetCoreStartFailure? failure]) {
    _lastError = message;
    _lastStartFailure = failure;
  }

  /// 本地监听端口（WebView 代理与采样探针用）。
  int? get port => _status.port;

  /// 最近一次成功启动使用的配置。系统代理和 UA 刷新只基于已生效的配置。
  NetCoreConfig? get lastConfig => _lastConfig;

  /// 当前 Dart 控制面代际（主要用于测试与宿主切换排空校验）。
  @visibleForTesting
  int get controlGeneration => _controlGeneration;

  /// 经后台控制 Isolate 轻量读取当前原生宿主代际，无需查询完整状态。
  Future<int> readHostGeneration() => _controlExecutor.readHostGeneration();

  int? _peekPinnedHostGeneration() {
    final override = _readHostGenerationOverride;
    if (override != null) return override();
    return _boundHostGeneration;
  }

  Future<int> _resolveExpectedHostGeneration(
    int capturedControlGen,
    int? pinnedHostGen,
  ) async {
    if (pinnedHostGen != null) {
      if (pinnedHostGen <= 0) {
        throw StateError('宿主代际无效 (gen=$pinnedHostGen)');
      }
      return pinnedHostGen;
    }
    if (capturedControlGen == _controlGeneration &&
        _boundHostGeneration != null) {
      return _boundHostGeneration!;
    }
    final gen = await _controlExecutor.readHostGeneration();
    if (gen <= 0) {
      throw StateError('读取宿主代际失败 (gen=$gen)');
    }
    if (capturedControlGen == _controlGeneration) {
      _boundHostGeneration ??= gen;
    }
    return gen;
  }

  bool _isStaleGeneration(int capturedControlGen, int? capturedHostGen) {
    if (capturedControlGen != _controlGeneration) return true;
    final override = _readHostGenerationOverride;
    if (override != null && capturedHostGen != null) {
      final currentHostGen = override();
      if (currentHostGen != null && currentHostGen != capturedHostGen) {
        return true;
      }
    }
    return false;
  }

  void _resetHealthMonitor(String reason) {
    final hook = _onHealthMonitorReset;
    if (hook != null) {
      hook(reason);
      return;
    }
    NetworkHealthMonitor.instance.reset(reason: reason);
  }

  /// 推进控制代际并排空/释放后台控制 Isolate。
  ///
  /// 在宿主 detach/热重启前调用：所有已排队未开始或正在等待返回的旧 `start`/`stop`
  /// 都会因代际过期被丢弃，不会在 detach 后复活旧核心或污染新宿主状态。
  Future<void> detachControlHost() async {
    _controlGeneration++;
    _boundHostGeneration = null;
    _configSignature = null;
    _setStartError(null);
    _publish(const NetCoreStatus.stopped());
    await _pending;
    await _controlExecutor.dispose();
  }

  /// 按配置启动核心；显式重启不受相同配置去重影响。
  Future<bool> start(NetCoreConfig config, {bool forceRestart = false}) {
    final result = _start(() => config, forceRestart: forceRestart);
    unawaited(
      result
          .then<void>((_) {}, onError: (Object _, StackTrace _) {})
          .whenComplete(() {
            if (!_firstStart.isCompleted) _firstStart.complete();
          }),
    );
    return result;
  }

  /// 后台确认 WebView 身份后，在控制队列内合并到最新配置。
  /// 不复活已停止的核心，不改动固定预设，保留 WebView 已绑定的监听端口。
  Future<bool> refreshFingerprintUserAgent(String userAgent) {
    return _start(() {
      final config = _lastConfig;
      final port = _status.port;
      if (!_status.running ||
          port == null ||
          config == null ||
          config.fingerprintPreset != null ||
          userAgent.isEmpty ||
          config.fingerprintUserAgent == userAgent) {
        return null;
      }
      return config.copyWith(bindPort: port, fingerprintUserAgent: userAgent);
    });
  }

  Future<bool> _start(
    NetCoreConfig? Function() resolveConfig, {
    bool forceRestart = false,
  }) {
    final capturedControlGen = _controlGeneration;
    final pinnedHostGen = _peekPinnedHostGeneration();
    return _serialize(() async {
      if (_isStaleGeneration(capturedControlGen, pinnedHostGen)) {
        return false;
      }
      final config = resolveConfig();
      if (config == null) return false;
      if (!isAvailable) {
        _setStartError(
          _lastInitErrorOverride ?? _bindings.lastInitError ?? '网络核心不可用',
        );
        NetworkLogger.log('[NetCore] $_lastError', level: 'error');
        return false;
      }
      final expectedHostGen = await _resolveExpectedHostGeneration(
        capturedControlGen,
        pinnedHostGen,
      );
      if (_isStaleGeneration(capturedControlGen, expectedHostGen)) {
        return false;
      }
      // 签名按探测后的配置算：安卓系统代理变了也要重启，否则 dio 与 WebView 出口不一致
      final resolved = await config.withDetectedSystemProxy();
      if (_isStaleGeneration(capturedControlGen, expectedHostGen)) {
        return false;
      }
      final nativeConfig = resolved.toJson();
      final signature = jsonEncode(nativeConfig);
      if (!forceRestart && _status.running && signature == _configSignature) {
        _setStartError(null);
        return true;
      }
      final cachePath = resolved.fingerprintCachePath;
      if (cachePath != null) {
        try {
          const key = SecretKey(
            namespace: 'network',
            name: 'tls_ticket_encryption',
          );
          final store = SystemSecretStore.instance;
          var secret = await store.read(key);
          if (secret == null || base64Decode(secret).length != 32) {
            final random = Random.secure();
            secret = base64Encode(
              List<int>.generate(32, (_) => random.nextInt(256)),
            );
            await store.write(key, secret);
          }
          nativeConfig['tls_session_cache_path'] = '$cachePath.sessions';
          nativeConfig['tls_session_cache_key'] = secret;
        } catch (error) {
          // 系统安全存储不可用时保留内存票据，不降级成明文文件。
          final reason = error is SecretStoreException
              ? '${error.operation}/${error.cause.runtimeType}'
              : '${error.runtimeType}';
          NetworkLogger.log('[NetCore] TLS 票据使用内存缓存（$reason）', level: 'info');
        }
      }
      if (_isStaleGeneration(capturedControlGen, expectedHostGen)) {
        return false;
      }
      // 原生 init_core 在 LIFECYCLE_LOCK 内外双检该代际，防止旧 start 在 detach 后复活核心。
      nativeConfig['_host_generation'] = expectedHostGen;
      final restarting = _status.running;
      final started = DateTime.now();
      Future<NetCoreStartResult> startNative() => _controlExecutor.start(
        jsonEncode(nativeConfig),
        forceRestart: forceRestart,
      );

      bool isStale(NetCoreStartResult result) {
        final host = result.status?.hostGeneration;
        return _isStaleGeneration(capturedControlGen, expectedHostGen) ||
            (host != null && host != expectedHostGen);
      }

      NetCoreStartResult startResult;
      try {
        startResult = await startNative();
        if (!restarting &&
            config.bindPortIsCached &&
            config.bindPort > 0 &&
            startResult._canChangePort) {
          if (isStale(startResult)) return false;
          // 缓存端口可能已被占用或被系统保留。在同一启动任务中只重试一次，
          // 让首次请求和 WebView 等到最终端口，再决定是否走应急路径。
          NetworkLogger.log('[NetCore] 缓存端口不可用，改由系统分配端口');
          nativeConfig['bind_port'] = 0;
          startResult = await startNative();
        }
      } catch (error) {
        if (_isStaleGeneration(capturedControlGen, expectedHostGen)) {
          return false;
        }
        _setStartError('网络核心启动异常（${error.runtimeType}）');
        NetworkLogger.log('[NetCore] $_lastError', level: 'error');
        rethrow;
      }
      if (isStale(startResult)) return false;
      final port = startResult.port;
      final status = startResult.status;
      if (port < 0) {
        final failure = startResult.failure;
        _setStartError(
          failure == null
              ? '网络核心启动失败（code=$port）'
              : '网络核心启动失败（${failure.stage.name}/${failure.kind.name}，'
                    'code=${failure.code}，retryable=${failure.retryable}）',
          failure,
        );
        // 只按原生确认的状态更新。读取失败时保留上次快照，不能把被拒绝的配置写回。
        if (status != null) {
          if (!status.running || status.port != _status.port) {
            _configSignature = null;
            _lastConfig = null;
          }
          _publish(status);
        }
        NetworkLogger.log(
          '[NetCore] $_lastError，核心运行中=${_status.running}',
          level: 'error',
        );
        return false;
      }
      _resetHealthMonitor('core_start');
      _setStartError(null);
      // 后续刷新与配置去重都使用实际监听端口，避免重新绑定已失效的缓存端口。
      _lastConfig = config.bindPortIsCached
          ? config.copyWith(bindPort: port)
          : config;
      _configSignature = config.bindPortIsCached && port != config.bindPort
          ? jsonEncode(resolved.copyWith(bindPort: port).toJson())
          : signature;
      _publish(status ?? NetCoreStatus(running: true, port: port));
      coreStartedRevision.value++;
      NetworkLogger.log(
        '[NetCore] ${restarting ? (forceRestart ? '已手动重启' : '已按新配置重启') : '已启动'}，'
        '端口 $port，耗时 ${DateTime.now().difference(started).inMilliseconds}ms'
        '（${resolved.describe()}）',
      );
      return true;
    });
  }

  /// 等核心首次启动结束，最多等 [timeout]。已启动过则立即返回。
  Future<void> whenFirstStarted({
    Duration timeout = const Duration(seconds: 8),
  }) {
    if (_firstStart.isCompleted) return Future<void>.value();
    return _firstStart.future.timeout(timeout, onTimeout: () {});
  }

  /// 重新探测系统代理，有变化就按上次的配置重启。
  ///
  /// 安卓在前台恢复时重新探测。Windows 注册表变化时，宿主提供最新值，
  /// 包括关闭代理时的 null。和 UA 刷新一样，只合并到队列中最近生效的配置。
  Future<void> refreshSystemProxy({NetCoreProxy? Function()? readProxy}) async {
    await _start(() {
      final config = _lastConfig;
      if (!_status.running || config == null) return null;
      if (readProxy == null) return config;
      if (config.upstreamProxy?.isValid == true) return null;
      final proxy = readProxy();
      return config.copyWith(
        bindPort: _status.port,
        systemProxy: proxy,
        clearSystemProxy: proxy == null,
      );
    });
  }

  Future<void> stop() {
    final capturedControlGen = _controlGeneration;
    final pinnedHostGen = _peekPinnedHostGeneration();
    return _serialize(() async {
      if (_isStaleGeneration(capturedControlGen, pinnedHostGen)) {
        return;
      }
      if (!_status.running) return;
      final expectedHostGen = await _resolveExpectedHostGeneration(
        capturedControlGen,
        pinnedHostGen,
      );
      if (_isStaleGeneration(capturedControlGen, expectedHostGen)) {
        return;
      }
      _resetHealthMonitor('core_stop');
      final shutdownResult = await _controlExecutor.shutdown(
        expectedHostGeneration: expectedHostGen,
      );
      if (_isStaleGeneration(capturedControlGen, expectedHostGen)) {
        return;
      }
      if (shutdownResult == NetCoreShutdownResult.staleGeneration) {
        // 原生已确认旧宿主代际过期、未关停新宿主核心，绝不将当前状态误报为 stopped。
        NetworkLogger.log(
          '[NetCore] 跳过过期代际($expectedHostGen)的停止请求，不干扰当前核心',
          level: 'info',
        );
        return;
      }
      _configSignature = null;
      _setStartError(null);
      _publish(const NetCoreStatus.stopped());
      NetworkLogger.log('[NetCore] 已停止');
    });
  }

  /// 重新读取核心状态（模板是否就绪等）。探针采样后调用。
  /// 统一在后台控制 Isolate 异步读取，绝不阻塞主 isolate。
  void refreshStatus() {
    unawaited(refreshStatusAsync());
  }

  /// 在后台控制 Isolate 异步刷新核心状态快照，供监听者显式等待刷新完成。
  Future<void> refreshStatusAsync() async {
    if (!isAvailable) return;
    final capturedControlGen = _controlGeneration;
    try {
      final status = await _controlExecutor.readStatus();
      if (capturedControlGen == _controlGeneration) _publish(status);
    } catch (error) {
      NetworkLogger.log(
        '[NetCore] 异步刷新状态失败 (${error.runtimeType})',
        level: 'warning',
      );
    }
  }

  /// 经后台控制 Isolate 异步读取诊断快照；失败保留未知，不发布 stopped，也不阻塞主 isolate。
  Future<NetCoreDiagnosticSnapshot> readDiagnosticsAsync() async {
    if (!isAvailable) return const NetCoreDiagnosticSnapshot.unavailable();
    final generation = _controlGeneration;
    try {
      final snapshot = await _controlExecutor.readDiagnostics();
      return generation == _controlGeneration
          ? snapshot
          : const NetCoreDiagnosticSnapshot.unavailable();
    } catch (_) {
      return const NetCoreDiagnosticSnapshot.failed();
    }
  }

  /// 只比较本进程内的出口。控制宿主切换或采样失败时保留未知。
  Future<int?> readRouteKey() async {
    if (!isAvailable) return null;
    final generation = _controlGeneration;
    try {
      final key = await _controlExecutor.readRouteKey();
      return generation == _controlGeneration ? key : null;
    } catch (_) {
      return null;
    }
  }

  /// 丢弃所有池化连接。网络切换后调用：旧连接绑在旧网络的源地址上，
  /// 不主动丢弃会一直等到 NAT 超时才失败。
  ///
  /// [clearRouteHistory] 为 true 时一并失效系统 DNS 路由偏好与失败降权记录
  /// （用于切网、断网重连与用户手动重置）；同一网络前后台恢复保持 false 以沿用已验证地址。
  /// Core 停止期间若 [clearRouteHistory] 为 true，只要原生库可用仍透传清理共享注册表
  /// LRU 中缓存的 DoH 解析器传输连接与路由记忆（按 TTL 保留有效 DNS 答案）。
  ///
  /// 生产路径在返回前即经原生同步逻辑失效完成旧池/旧代际剥离；返回 [Future] 便于
  /// 切网 ping、强制刷新 DNS 等调用方显式等待完成点。
  Future<void> resetConnections({
    String reason = '',
    bool clearRouteHistory = false,
  }) {
    if (!_status.running && !clearRouteHistory) return Future<void>.value();
    final handler = _resetConnectionsHandler;
    if (!_status.running && handler == null && !isAvailable) {
      return Future<void>.value();
    }
    _resetHealthMonitor(reason);
    final config = _lastConfig;
    final generation = _controlGeneration;
    final port = _status.port;
    void afterReset() {
      // 只通知完成重置的自动采样核心。后台复查不阻塞切网后的 ping。
      if (clearRouteHistory &&
          port != null &&
          _status.running &&
          _status.port == port &&
          _controlGeneration == generation &&
          identical(config, _lastConfig) &&
          config?.fingerprintPreset == null) {
        _onNetworkReset?.call(port);
      }
      NetworkLogger.log(
        '[NetCore] 已清空连接池${clearRouteHistory ? '与路由记忆' : ''}${reason.isEmpty ? '' : '（$reason）'}',
      );
    }

    if (handler != null) {
      return handler(clearRouteHistory: clearRouteHistory)
          .then((_) => afterReset());
    }
    _bindings.resetConnections(clearRouteHistory: clearRouteHistory);
    afterReset();
    return Future<void>.value();
  }

  /// 仅驱逐指定站点的池化连接，不关闭 QUIC 端点、不中断在途请求。
  void resetHostConnections(String host, {String reason = ''}) {
    if (!_status.running) return;
    final normalized = host.trim();
    if (normalized.isEmpty) return;
    _bindings.resetHostConnections(normalized);
    NetworkLogger.log(
      '[NetCore] 已刷新站点连接池($normalized)${reason.isEmpty ? '' : '（$reason）'}',
    );
  }

  /// 同步生成一份新的 CA（保留供既有同步调用点兼容）。
  ({String certPem, String keyPem})? generateCa() {
    if (!isAvailable) return null;
    return _decodeCaJson(_bindings.generateCa());
  }

  /// 在后台控制 Isolate 生成一份新的 CA（带并发单飞，不阻塞主 isolate）。
  Future<({String certPem, String keyPem})?> generateCaAsync() {
    if (!isAvailable) return Future<({String certPem, String keyPem})?>.value();
    final inflight = _inFlightGenerateCa;
    if (inflight != null) return inflight;
    final future = () async {
      try {
        final json = await _controlExecutor.generateCa();
        return _decodeCaJson(json);
      } catch (error) {
        NetworkLogger.log('[NetCore] 后台生成 CA 异常: $error', level: 'error');
        return null;
      }
    }();
    _inFlightGenerateCa = future;
    future.whenComplete(() {
      if (identical(_inFlightGenerateCa, future)) {
        _inFlightGenerateCa = null;
      }
    });
    return future;
  }

  ({String certPem, String keyPem})? _decodeCaJson(String? json) {
    if (json == null) return null;
    try {
      final decoded = jsonDecode(json) as Map<String, dynamic>;
      if (decoded['ok'] != true) {
        NetworkLogger.log(
          '[NetCore] 生成 CA 失败: ${decoded['error']}',
          level: 'error',
        );
        return null;
      }
      return (
        certPem: decoded['cert'] as String,
        keyPem: decoded['key'] as String,
      );
    } catch (error) {
      NetworkLogger.log('[NetCore] 解析 CA 生成结果失败: $error', level: 'error');
      return null;
    }
  }

  /// 设置公共 ECH 入口策略。
  bool configureEchDnsPolicy(EchDnsPolicy policy) {
    if (!isAvailable) return false;
    return _bindings.setEchDnsPolicy(jsonEncode(policy.toJson())) == 0;
  }

  /// 下发 Cloudflare 节点优选配置到原生核心。
  int setEdgeSelect(String configJson) {
    if (!isAvailable) return NetCoreBindings.edgeSelectUnsupported;
    final handler = _setEdgeSelectHandler;
    if (handler != null) return handler(configJson);
    return _bindings.setEdgeSelect(configJson);
  }

  /// 读取节点优选状态，忽略宿主已分离的旧核心返回的快照。
  Future<EdgeSelectStatus?> readEdgeSelectStatus() async {
    if (!isAvailable) return null;
    final generation = _controlGeneration;
    final handler = _edgeSelectStatusHandler;
    try {
      final status = handler == null
          ? await _controlExecutor.readEdgeSelectStatus()
          : await handler();
      return generation == _controlGeneration ? status : null;
    } catch (error) {
      NetworkLogger.log(
        '[NetCore] 读取节点优选状态失败 (${error.runtimeType})',
        level: 'warning',
      );
      return null;
    }
  }

  /// 触发原生核心手动重新优选。
  int reselectEdge(String reason) {
    if (!isAvailable) return NetCoreBindings.edgeSelectUnsupported;
    final handler = _edgeSelectReselectHandler;
    if (handler != null) return handler(reason);
    return _bindings.edgeSelectReselect(reason);
  }

  /// 仅刷新条目数时，原生核心跳过明细构造和传输。
  Future<NetCoreDnsCache> dnsCache({bool includeRecords = true}) async {
    if (!isAvailable) return const NetCoreDnsCache.empty();
    try {
      return await _controlExecutor.readDnsCache(
        includeRecords: includeRecords,
      );
    } catch (error) {
      // 解析异常可能携带含域名、地址的原始片段。
      NetworkLogger.log(
        '[NetCore] 读取 DNS 缓存失败 (${error.runtimeType})',
        level: 'warning',
      );
      return const NetCoreDnsCache.empty();
    }
  }

  /// 清空共享 DNS 缓存。生产路径在返回前同步推进清理代数并清理存活解析器。
  Future<void> clearDnsCache() {
    if (!isAvailable) return Future<void>.value();
    final handler = _clearDnsCacheHandler;
    if (handler != null) {
      return handler();
    }
    _bindings.clearDnsCache();
    return Future<void>.value();
  }

  void _publish(NetCoreStatus status) {
    _status = status;
    statusNotifier.value = status;
  }

  Future<T> _serialize<T>(Future<T> Function() action) {
    final result = _pending.then((_) => action());
    _pending = result.then((_) {}, onError: (_) {});
    return result;
  }
}

/// 核心配置。字段名与 Rust 侧 `NetConfig` 的 serde 名对应。
@immutable
class NetCoreConfig {
  const NetCoreConfig({
    this.bindPort = 0,
    this.bindPortIsCached = false,
    this.enableDoh = false,
    this.dohServer,
    this.dohServerEch,
    this.echDnsPolicy,
    this.ipPreference = IpPreference.auto,
    this.upstreamProxy,
    this.systemProxy,
    this.serverIp,
    this.webViewMitm = false,
    this.fingerprintCachePath,
    this.http3CachePath,
    this.allowUncalibratedHttp3 = false,
    this.fingerprintUserAgent,
    this.fingerprintPreset,
    this.caCertPem,
    this.caKeyPem,
  });

  final int bindPort;

  /// 仅供宿主辨别可替换的历史端口，不提交给原生核心。
  final bool bindPortIsCached;
  final bool enableDoh;
  final String? dohServer;
  final String? dohServerEch;
  final EchDnsPolicy? echDnsPolicy;
  final IpPreference ipPreference;

  /// 用户在设置页配置的应用内代理。
  final ProxySettings? upstreamProxy;

  /// 宿主读到的系统代理（安卓、Windows）。苹果与 Linux 由核心自行读取。
  final NetCoreProxy? systemProxy;
  final String? serverIp;

  /// WebView 是否经本地监听做 MITM（DoH / 代理模式）。
  final bool webViewMitm;
  final String? fingerprintCachePath;
  final String? http3CachePath;
  final bool allowUncalibratedHttp3;
  final String? fingerprintUserAgent;
  final String? fingerprintPreset;
  final String? caCertPem;
  final String? caKeyPem;

  /// 补齐宿主负责探测的系统代理。
  ///
  /// 安卓的系统代理（Wi-Fi 代理、全局代理、PAC 转出的本机代理）只在 Java
  /// 系统属性里可见，核心读不到，由这里读出后随配置下发。
  Future<NetCoreConfig> withDetectedSystemProxy() async {
    if (!Platform.isAndroid || systemProxy != null) return this;
    final detected = _androidSystemProxy();
    return detected == null ? this : copyWith(systemProxy: detected);
  }

  NetCoreConfig copyWith({
    int? bindPort,
    NetCoreProxy? systemProxy,
    bool clearSystemProxy = false,
    String? fingerprintUserAgent,
  }) => NetCoreConfig(
    bindPort: bindPort ?? this.bindPort,
    bindPortIsCached: bindPort == null && bindPortIsCached,
    enableDoh: enableDoh,
    dohServer: dohServer,
    dohServerEch: dohServerEch,
    echDnsPolicy: echDnsPolicy,
    ipPreference: ipPreference,
    upstreamProxy: upstreamProxy,
    systemProxy: clearSystemProxy ? null : systemProxy ?? this.systemProxy,
    serverIp: serverIp,
    webViewMitm: webViewMitm,
    fingerprintCachePath: fingerprintCachePath,
    http3CachePath: http3CachePath,
    allowUncalibratedHttp3: allowUncalibratedHttp3,
    fingerprintUserAgent: fingerprintUserAgent ?? this.fingerprintUserAgent,
    fingerprintPreset: fingerprintPreset,
    caCertPem: caCertPem,
    caKeyPem: caKeyPem,
  );

  Map<String, dynamic> toJson() => {
    'bind_addr': '127.0.0.1',
    'bind_port': bindPort,
    'enable_doh': enableDoh,
    if (dohServer != null) 'doh_server': dohServer,
    if (dohServerEch != null) 'doh_server_ech': dohServerEch,
    if (echDnsPolicy != null) 'ech_dns_policy': echDnsPolicy!.toJson(),
    'ip_preference': ipPreference.storageValue,
    'prefer_ipv6': ipPreference == IpPreference.preferIpv6,
    'timeout_secs': 30,
    if (upstreamProxy != null && upstreamProxy!.isValid)
      'upstream_proxy': _proxyJson(upstreamProxy!),
    if (systemProxy != null) 'system_proxy': systemProxy!.toJson(),
    if (serverIp != null && serverIp!.isNotEmpty) 'server_ip': serverIp,
    'webview_mitm': webViewMitm,
    'fingerprint_platform': Platform.operatingSystem,
    // iOS 等平台的 UA 系统版本可能冻结；使用真实宿主版本校验缓存，
    // 不将系统版本拼成浏览器版本，也不读取设备唯一标识。
    'fingerprint_runtime_identity': jsonEncode([
      Platform.operatingSystem,
      Platform.operatingSystemVersion,
    ]),
    if (fingerprintPreset != null) 'fingerprint_preset': fingerprintPreset,
    if (fingerprintUserAgent != null)
      'fingerprint_user_agent': fingerprintUserAgent,
    if (fingerprintCachePath != null)
      'fingerprint_cache_path': fingerprintCachePath,
    if (http3CachePath != null) 'http3_cache_path': http3CachePath,
    'allow_uncalibrated_http3': allowUncalibratedHttp3,
    if (caCertPem != null) 'ca_cert_pem': caCertPem,
    if (caKeyPem != null) 'ca_key_pem': caKeyPem,
  };

  /// 日志用的配置摘要：不含设备名称、解析/代理地址、账号密码与证书。
  String describe() {
    final parts = <String>[
      enableDoh ? 'DoH 开' : 'DoH 关',
      if (upstreamProxy != null && upstreamProxy!.isValid)
        '应用代理 ${upstreamProxy!.protocol.storageValue}',
      if (systemProxy != null) '系统代理 开',
      if (serverIp != null && serverIp!.isNotEmpty) '指定 IP $serverIp',
      'IP 协议 ${ipPreference.storageValue}',
      if (allowUncalibratedHttp3) '无模板强制 HTTP/3',
      webViewMitm ? 'WebView 经核心' : 'WebView 直连',
      if (caCertPem != null) '设备证书',
    ];
    return parts.join('，');
  }

  static Map<String, dynamic> _proxyJson(ProxySettings proxy) => {
    'protocol': proxy.protocol.storageValue,
    'host': proxy.host,
    'port': proxy.port,
    if (proxy.username?.isNotEmpty ?? false) 'username': proxy.username,
    if (proxy.password?.isNotEmpty ?? false) 'password': proxy.password,
    if (proxy.cipher.isNotEmpty) 'cipher': proxy.cipher,
  };

  /// 读安卓的系统代理设置。系统会把 PAC 自动配置转成本机代理，一并覆盖。
  static NetCoreProxy? _androidSystemProxy() {
    try {
      final system = JClass.forName('java/lang/System');
      try {
        final getProperty = system.staticMethodId(
          'getProperty',
          '(Ljava/lang/String;)Ljava/lang/String;',
        );
        String? read(String key) {
          final name = key.toJString();
          final value = getProperty.callNullable(system, JString.type, [name]);
          name.release();
          return value?.toDartString(releaseOriginal: true);
        }

        final host = read('https.proxyHost') ?? read('http.proxyHost');
        if (host == null || host.isEmpty) return null;
        final port =
            int.tryParse(read('https.proxyPort') ?? '') ??
            int.tryParse(read('http.proxyPort') ?? '') ??
            0;
        if (port == 0) return null;
        return NetCoreProxy(host: host, port: port);
      } finally {
        system.release();
      }
    } catch (e) {
      NetworkLogger.log('[NetCore] 读取安卓系统代理失败: $e', level: 'warning');
      return null;
    }
  }
}

/// 下发给核心的代理端点。
@immutable
class NetCoreProxy {
  const NetCoreProxy({
    required this.host,
    required this.port,
    this.protocol = 'http',
  });

  final String host;
  final int port;
  final String protocol;

  Map<String, dynamic> toJson() => {
    'protocol': protocol,
    'host': host,
    'port': port,
  };
}

/// 核心状态快照。
@immutable
class NetCoreStatus {
  const NetCoreStatus({
    required this.running,
    this.hostGeneration,
    this.doh,
    this.port,
    this.templateReady = false,
    this.templateSource,
    this.templatePreset,
    this.templateMode = 'auto',
    this.templateDiagnostics = const {},
    this.requestMetrics,
    this.userAgent,
    this.webViewMitm = false,
    this.allowUncalibratedHttp3 = false,
    this.systemProxy = false,
    this.establishedConnections = 0,
    this.pooledHttp2 = 0,
    this.pooledHttp3 = 0,
    this.pooledHttp1Idle = 0,
    this.activeWebViewTunnels = 0,
  });

  const NetCoreStatus.stopped() : this(running: false);

  final bool running;
  final int? hostGeneration;
  final bool? doh;
  final int? port;

  /// 真实采样是否完成校准；不代表全部协议字段一致或站点一定接受。
  final bool templateReady;
  final String? templateSource;
  final String? templatePreset;
  final String templateMode;

  /// 本次采样的只读视图。扩展字段按需解析，包含采样 UA，日志脱敏另走诊断查询。
  final Map<String, dynamic> templateDiagnostics;

  /// 宿主请求的实时队列、背压和取消统计。停止或尚未取得完整快照时为空。
  final NativeRequestMetrics? requestMetrics;

  /// 采样时 WebView 的 UA；与当前 UA 不符说明 WebView 升级过，需要重采。
  final String? userAgent;
  final bool webViewMitm;
  final bool allowUncalibratedHttp3;
  final bool systemProxy;

  /// 自启动以来新建的连接数
  final int establishedConnections;

  /// 池中的 HTTP/2 共享连接、HTTP/3 连接、空闲 HTTP/1.1 连接与活跃 WebView 隧道
  final int pooledHttp2;
  final int pooledHttp3;
  final int pooledHttp1Idle;
  final int activeWebViewTunnels;

  factory NetCoreStatus.fromNative(NetworkStatusSnapshot snapshot) {
    final active = snapshot.active;
    final generation = snapshot.hostGeneration;
    if (active == null) {
      return NetCoreStatus(running: false, hostGeneration: generation);
    }
    return NetCoreStatus(
      running: true,
      hostGeneration: generation,
      port: active.port,
      establishedConnections: active.establishedConnections,
      pooledHttp2: active.pooledHttp2,
      pooledHttp3: active.pooledHttp3,
      pooledHttp1Idle: active.pooledHttp1Idle,
      activeWebViewTunnels: active.activeWebviewTunnels,
      templateReady: active.templateReady,
      templateSource: active.diagnostics.templateSource,
      templatePreset: active.diagnostics.templatePreset,
      templateMode: active.diagnostics.templateMode,
      templateDiagnostics: active.statusTemplateFields(),
      requestMetrics: active.diagnostics.requestMetrics,
      userAgent: active.userAgent,
      webViewMitm: active.webviewMitm,
      allowUncalibratedHttp3: active.allowUncalibratedHttp3,
      doh: active.doh,
      systemProxy: active.diagnostics.systemProxy,
    );
  }
}

/// DNS 缓存概览与明细。
@immutable
class NetCoreDnsCache {
  const NetCoreDnsCache({required this.entryCount, required this.records});

  const NetCoreDnsCache.empty() : this(entryCount: 0, records: const []);

  final int entryCount;
  final List<NetCoreDnsRecord> records;

  factory NetCoreDnsCache.fromNative(NativeDnsCacheSnapshot cache) {
    final stats = cache.stats;
    return NetCoreDnsCache(
      // ECH 负缓存和 RTT 不单独计入设置页条目数。
      entryCount:
          stats.hostCount +
          stats.ipCount +
          stats.echCount +
          stats.preferredIpCount,
      records: [
        for (final record in cache.records)
          NetCoreDnsRecord(
            host: record.host,
            kind: record.kind,
            values: record.values,
            ttl: Duration(milliseconds: record.ttlMs),
          ),
      ],
    );
  }
}

@immutable
class NetCoreDnsRecord {
  const NetCoreDnsRecord({
    required this.host,
    required this.kind,
    required this.values,
    required this.ttl,
  });

  final String host;
  final String kind;
  final List<String> values;
  final Duration ttl;
}
