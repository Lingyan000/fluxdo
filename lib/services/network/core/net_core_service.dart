import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:jni/jni.dart';

import '../../native/fluxdo_core_library.dart';
import '../../network_logger.dart';
import '../../storage/secret_store.dart';
import '../../storage/system_secret_store.dart';
import '../doh/ech_dns_policy.dart';
import '../doh/ip_preference.dart';
import '../proxy/proxy_settings_service.dart';
import 'net_core_bindings.dart';
import 'net_core_diagnostics.dart';
import 'network_health_monitor.dart';

/// 后台控制 Isolate 启动/确保启动命令的结果快照。
typedef NetCoreStartResult = ({int port, String? statusJson});

/// 条件关停命令的执行结果。
enum NetCoreShutdownResult {
  /// 原生确认在匹配宿主代际下完成了关停。
  stopped,

  /// 宿主代际已推进（已被 detach 替换），原生未触碰新宿主的核心。
  staleGeneration,
}

/// 网络核心耗时同步控制 FFI 的异步执行器抽象。
///
/// 生产实现通过后台常驻控制 Isolate 调用现有同步 C ABI，
/// 绝不在后台 Isolate 注册日志或事件回调；测试可注入替身或自定义 worker 入口
/// 验证串行保序、宿主代际防复活、错误真实传播与主线程非阻塞行为。
abstract class NetCoreControlExecutor {
  Future<int> readHostGeneration();

  Future<NetCoreStartResult> start(
    String configJson, {
    required bool forceRestart,
  });

  Future<NetCoreShutdownResult> shutdown({int? expectedHostGeneration});

  Future<String?> statusJson();

  Future<String?> generateCa();

  Future<String?> dnsCacheJson();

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
    return (
      port: result['port'] as int? ?? -1,
      statusJson: result['statusJson'] as String?,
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
  Future<String?> statusJson() => _send<String?>({'op': 'statusJson'});

  @override
  Future<String?> generateCa() => _send<String?>({'op': 'generateCa'});

  @override
  Future<String?> dnsCacheJson() => _send<String?>({'op': 'dnsCacheJson'});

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

/// 后台控制 Isolate 专用的最小 FFI 桥接：只绑定同步控制函数，绝不触碰日志/事件回调。
class _ControlNativeBridge {
  _ControlNativeBridge._(DynamicLibrary lib) {
    _init = lib.lookupFunction<
      Int32 Function(Pointer<Utf8>),
      int Function(Pointer<Utf8>)
    >('fluxdo_net_init');
    if (lib.providesSymbol('fluxdo_net_ensure_init')) {
      _ensureInit = lib.lookupFunction<
        Int32 Function(Pointer<Utf8>),
        int Function(Pointer<Utf8>)
      >('fluxdo_net_ensure_init');
    }
    _shutdown = lib.lookupFunction<Void Function(), void Function()>(
      'fluxdo_net_shutdown',
    );
    _statusJson = lib.lookupFunction<
      Pointer<Utf8> Function(),
      Pointer<Utf8> Function()
    >('fluxdo_net_status_json');
    _generateCa = lib.lookupFunction<
      Pointer<Utf8> Function(),
      Pointer<Utf8> Function()
    >('fluxdo_net_generate_ca');
    _dnsCacheJson = lib.lookupFunction<
      Pointer<Utf8> Function(),
      Pointer<Utf8> Function()
    >('fluxdo_net_dns_cache_json');
    _freeString = lib.lookupFunction<
      Void Function(Pointer<Utf8>),
      void Function(Pointer<Utf8>)
    >('fluxdo_net_free_string');
  }

  static const int _staleHostGenerationCode = -2;

  /// 控制命令 JSON 携带 `bind_port: "__control_op__"` 哨兵：
  /// - 新版原生库在反序列化 `NetConfig` 之前优先识别 `_control_op` 正常执行；
  /// - 旧版原生库直接按 `NetConfig`（`bind_port: u16`）反序列化时因类型冲突立即返回 `-1`，
  ///   绝不会忽略未知字段按默认配置误启核心或把正端口误当成宿主代际。
  static const String _hostGenerationQueryJson =
      '{"_control_op":"host_generation","bind_port":"__control_op__"}';

  static String buildConditionalShutdownPayload(int expectedHostGeneration) =>
      jsonEncode({
        '_control_op': 'shutdown_if_generation',
        '_host_generation': expectedHostGeneration,
        'bind_port': '__control_op__',
      });

  late final int Function(Pointer<Utf8>) _init;
  int Function(Pointer<Utf8>)? _ensureInit;
  late final void Function() _shutdown;
  late final Pointer<Utf8> Function() _statusJson;
  late final Pointer<Utf8> Function() _generateCa;
  late final Pointer<Utf8> Function() _dnsCacheJson;
  late final void Function(Pointer<Utf8>) _freeString;

  static _ControlNativeBridge? open() {
    final lib = FluxdoCoreLibrary.open(
      requiredSymbol: 'fluxdo_net_init',
      strictMacOsHost: true,
    );
    if (lib == null) return null;
    return _ControlNativeBridge._(lib);
  }

  int readHostGeneration() =>
      _withUtf8(_hostGenerationQueryJson, _ensureInit ?? _init);

  int start(String configJson) => _withUtf8(configJson, _init);

  int ensureStart(String configJson) =>
      _withUtf8(configJson, _ensureInit ?? _init);

  /// 携带期望代际时，在 Rust `LIFECYCLE_LOCK` 同一临界区内原子校验代际并关停，
  /// 彻底消除读代际与关停之间的竞态窗口。
  String shutdown({int? expectedHostGeneration}) {
    if (expectedHostGeneration == null) {
      _shutdown();
      return 'stopped';
    }
    final payload = buildConditionalShutdownPayload(expectedHostGeneration);
    final code = _withUtf8(payload, _ensureInit ?? _init);
    if (code == 0) return 'stopped';
    if (code == _staleHostGenerationCode) return 'stale';
    throw StateError('条件关停网络核心失败 (code=$code)');
  }

  String? statusJson() => _takeString(_statusJson());

  String? generateCa() => _takeString(_generateCa());

  String? dnsCacheJson() => _takeString(_dnsCacheJson());

  T _withUtf8<T>(String value, T Function(Pointer<Utf8>) action) {
    final ptr = value.toNativeUtf8();
    try {
      return action(ptr);
    } finally {
      calloc.free(ptr);
    }
  }

  String? _takeString(Pointer<Utf8> ptr) {
    if (ptr == nullptr) return null;
    try {
      return ptr.toDartString();
    } finally {
      _freeString(ptr);
    }
  }
}

void _controlIsolateEntry(SendPort initPort) {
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

  commandPort.listen((dynamic raw) {
    if (raw is! Map) return;
    final id = raw['id'] as int?;
    final replyPort = raw['replyPort'] as SendPort?;
    final op = raw['op'] as String?;
    if (id == null || replyPort == null || op == null) return;

    if (op == 'dispose') {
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
            return;
          }
          replyPort.send({'id': id, 'ok': true, 'value': gen});
        case 'start':
          final configJson = raw['configJson'] as String;
          final forceRestart = raw['forceRestart'] == true;
          final port = forceRestart
              ? native.start(configJson)
              : native.ensureStart(configJson);
          final statusJson = port >= 0 ? native.statusJson() : null;
          replyPort.send({
            'id': id,
            'ok': true,
            'value': <String, Object?>{'port': port, 'statusJson': statusJson},
          });
        case 'shutdown':
          final expectedGen = raw['expectedHostGeneration'] as int?;
          final result = native.shutdown(expectedHostGeneration: expectedGen);
          replyPort.send({'id': id, 'ok': true, 'value': result});
        case 'statusJson':
          replyPort.send({
            'id': id,
            'ok': true,
            'value': native.statusJson(),
          });
        case 'generateCa':
          replyPort.send({
            'id': id,
            'ok': true,
            'value': native.generateCa(),
          });
        case 'dnsCacheJson':
          replyPort.send({
            'id': id,
            'ok': true,
            'value': native.dnsCacheJson(),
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
  });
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
      _clearDnsCacheHandler = null,
      _isAvailableOverride = null,
      _supportsEdgeSelectOverride = null,
      _setEdgeSelectHandler = null,
      _edgeSelectStatusJsonHandler = null,
      _edgeSelectReselectHandler = null,
      _lastInitErrorOverride = null,
      _readHostGenerationOverride = null,
      _onHealthMonitorReset = null;

  @visibleForTesting
  NetCoreService.forTesting({
    NetCoreBindings? bindings,
    required this._controlExecutor,
    this._resetConnectionsHandler,
    this._clearDnsCacheHandler,
    bool isAvailable = true,
    bool? supportsEdgeSelect,
    this._setEdgeSelectHandler,
    this._edgeSelectStatusJsonHandler,
    this._edgeSelectReselectHandler,
    String? lastInitError,
    int? Function()? readHostGeneration,
    this._onHealthMonitorReset,
  }) : _bindings = bindings ?? NetCoreBindings.instance,
       _isAvailableOverride = isAvailable,
       _supportsEdgeSelectOverride = supportsEdgeSelect,
       _lastInitErrorOverride = lastInitError,
       _readHostGenerationOverride = readHostGeneration;

  static final NetCoreService instance = NetCoreService._();

  final NetCoreBindings _bindings;
  final NetCoreControlExecutor _controlExecutor;
  final Future<void> Function({required bool clearRouteHistory})?
  _resetConnectionsHandler;
  final Future<void> Function()? _clearDnsCacheHandler;
  final bool? _isAvailableOverride;
  final bool? _supportsEdgeSelectOverride;
  final int Function(String configJson)? _setEdgeSelectHandler;
  final String? Function()? _edgeSelectStatusJsonHandler;
  final int Function(String reason)? _edgeSelectReselectHandler;
  final String? _lastInitErrorOverride;
  final int? Function()? _readHostGenerationOverride;
  final void Function(String reason)? _onHealthMonitorReset;

  /// 串行化 start/stop，避免并发配置变更互相覆盖。
  Future<void> _pending = Future<void>.value();

  /// 宿主控制代际：detach 时递增，阻止已排队的旧 start/stop 在 detach 后复活或误关新核心。
  int _controlGeneration = 0;

  /// 本宿主周期从原生轻量控制接口绑定的 `HOST_GENERATION`（零 `status_json` 主线程开销）。
  int? _boundHostGeneration;

  /// 后台 CA 生成单飞，避免多处同时触发重复耗时生成。
  Future<({String certPem, String keyPem})?>? _inFlightGenerateCa;

  NetCoreStatus _status = const NetCoreStatus.stopped();
  String? _lastError;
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

  /// 当前运行核心是否支持 Cloudflare 节点优选符号。
  bool get supportsEdgeSelect =>
      _supportsEdgeSelectOverride ?? (isAvailable && _bindings.supportsEdgeSelect);

  String? get lastError =>
      _lastError ?? _lastInitErrorOverride ?? _bindings.lastInitError;

  /// 本地监听端口（WebView 代理与采样探针用）。
  int? get port => _status.port;

  /// 最近一次启动使用的配置快照（只读，用于诊断信息展示）。
  NetCoreConfig? get lastConfig => _lastConfig;

  /// 当前 Dart 控制面代际（主要用于测试与宿主切换排空校验）。
  @visibleForTesting
  int get controlGeneration => _controlGeneration;

  /// 经后台控制 Isolate 轻量读取当前原生宿主代际（不触发完整 `status_json` 诊断）。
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
    _publish(const NetCoreStatus.stopped());
    await _pending;
    await _controlExecutor.dispose();
  }

  /// 按配置启动核心；显式重启不受相同配置去重影响。
  Future<bool> start(NetCoreConfig config, {bool forceRestart = false}) {
    final capturedControlGen = _controlGeneration;
    final pinnedHostGen = _peekPinnedHostGeneration();
    final result = _serialize(() async {
      if (_isStaleGeneration(capturedControlGen, pinnedHostGen)) {
        return false;
      }
      if (!isAvailable) {
        _lastError = lastError ?? '网络核心不可用';
        NetworkLogger.log('[NetCore] $_lastError，改走应急路径', level: 'error');
        _publish(const NetCoreStatus.stopped());
        return false;
      }
      final expectedHostGen = await _resolveExpectedHostGeneration(
        capturedControlGen,
        pinnedHostGen,
      );
      if (_isStaleGeneration(capturedControlGen, expectedHostGen)) {
        return false;
      }
      _lastConfig = config;
      // 签名按探测后的配置算：安卓系统代理变了也要重启，否则 dio 与 WebView 出口不一致
      final resolved = await config.withDetectedSystemProxy();
      if (_isStaleGeneration(capturedControlGen, expectedHostGen)) {
        return false;
      }
      final signature = jsonEncode(resolved.toJson());
      if (!forceRestart && _status.running && signature == _configSignature) {
        return true;
      }
      final nativeConfig = resolved.toJson();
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
      final configJson = jsonEncode(nativeConfig);
      final restarting = _status.running;
      final started = DateTime.now();
      _resetHealthMonitor('core_start');
      final NetCoreStartResult startResult;
      try {
        startResult = await _controlExecutor.start(
          configJson,
          forceRestart: forceRestart,
        );
      } catch (error) {
        if (_isStaleGeneration(capturedControlGen, expectedHostGen)) {
          return false;
        }
        _lastError = '网络核心启动异常: $error';
        NetworkLogger.log('[NetCore] $_lastError', level: 'error');
        rethrow;
      }
      if (_isStaleGeneration(capturedControlGen, expectedHostGen)) {
        return false;
      }
      final port = startResult.port;
      if (port < 0) {
        // 具体原因由核心日志给出（同在网络日志里）
        _lastError = '网络核心启动失败';
        NetworkLogger.log(
          '[NetCore] $_lastError（${resolved.describe()}）',
          level: 'error',
        );
        _configSignature = null;
        _publish(const NetCoreStatus.stopped());
        return false;
      }
      _lastError = null;
      _configSignature = signature;
      if (startResult.statusJson != null) {
        _publishStatusJson(startResult.statusJson);
      } else {
        // 不再在主 isolate 同步回退 _bindings.statusJson()：统一走后台控制 worker 异步读取。
        String? asyncStatus;
        try {
          asyncStatus = await _controlExecutor.statusJson();
        } catch (error) {
          NetworkLogger.log(
            '[NetCore] 启动后异步读取状态失败: $error',
            level: 'warning',
          );
        }
        if (_isStaleGeneration(capturedControlGen, expectedHostGen)) {
          return false;
        }
        if (asyncStatus != null) {
          _publishStatusJson(asyncStatus);
        } else {
          _publish(NetCoreStatus(running: true, port: port));
        }
      }
      coreStartedRevision.value++;
      NetworkLogger.log(
        '[NetCore] ${restarting ? (forceRestart ? '已手动重启' : '已按新配置重启') : '已启动'}，'
        '端口 $port，耗时 ${DateTime.now().difference(started).inMilliseconds}ms'
        '（${resolved.describe()}）',
      );
      return true;
    });
    unawaited(
      result.then<void>((_) {}, onError: (Object _, StackTrace _) {}).whenComplete(() {
        if (!_firstStart.isCompleted) _firstStart.complete();
      }),
    );
    return result;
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
  /// 从后台恢复时调用：安卓的系统代理只在 Java 属性里可见，变化不会通知到这里。
  Future<void> refreshSystemProxy() async {
    final config = _lastConfig;
    if (config == null) return;
    await start(config);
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
      final json = await _controlExecutor.statusJson();
      if (capturedControlGen != _controlGeneration) return;
      _publishStatusJson(json);
    } catch (error) {
      NetworkLogger.log('[NetCore] 异步刷新状态失败: $error', level: 'warning');
    }
  }

  /// 导出时直接读取原生核心（保留同步接口供历史测试兼容；生产链路统一使用 [readDiagnosticsAsync]）。
  NetCoreDiagnosticSnapshot readDiagnostics() =>
      NetCoreDiagnosticSnapshot.capture(_bindings.statusJson);

  /// 经后台控制 Isolate 异步读取诊断快照；失败保留未知，不发布 stopped，也不阻塞主 isolate。
  Future<NetCoreDiagnosticSnapshot> readDiagnosticsAsync() =>
      NetCoreDiagnosticSnapshot.captureAsync(() {
        if (!isAvailable) return Future<String?>.value();
        return _controlExecutor.statusJson();
      });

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
    if (handler != null) {
      return handler(clearRouteHistory: clearRouteHistory).whenComplete(() {
        NetworkLogger.log(
          '[NetCore] 已清空连接池${clearRouteHistory ? '与路由记忆' : ''}${reason.isEmpty ? '' : '（$reason）'}',
        );
      });
    }
    _bindings.resetConnections(clearRouteHistory: clearRouteHistory);
    NetworkLogger.log(
      '[NetCore] 已清空连接池${clearRouteHistory ? '与路由记忆' : ''}${reason.isEmpty ? '' : '（$reason）'}',
    );
    return Future<void>.value();
  }

  /// 仅驱逐指定站点的池化连接，不关闭 QUIC 端点、不中断在途请求。
  void resetHostConnections(String host, {String reason = ''}) {
    if (!_status.running) return;
    final normalized = host.trim();
    if (normalized.isEmpty) return;
    final invoked = _bindings.resetHostConnections(normalized);
    if (!invoked) {
      NetworkLogger.log(
        '[NetCore] 当前原生核心缺少按站点刷新连接池接口($normalized)，已跳过${reason.isEmpty ? '' : '（$reason）'}',
        level: 'warning',
      );
      return;
    }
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
    if (!supportsEdgeSelect) return NetCoreBindings.edgeSelectUnsupported;
    final handler = _setEdgeSelectHandler;
    if (handler != null) return handler(configJson);
    return _bindings.setEdgeSelect(configJson);
  }

  /// 读取原生核心当前的 Cloudflare 节点优选状态 JSON。
  String? readEdgeSelectStatusJson() {
    if (!supportsEdgeSelect) return null;
    final handler = _edgeSelectStatusJsonHandler;
    if (handler != null) return handler();
    return _bindings.edgeSelectStatusJson();
  }

  /// 触发原生核心手动重新优选。
  int reselectEdge(String reason) {
    if (!supportsEdgeSelect) return NetCoreBindings.edgeSelectUnsupported;
    final handler = _edgeSelectReselectHandler;
    if (handler != null) return handler(reason);
    return _bindings.edgeSelectReselect(reason);
  }

  /// 在后台控制 Isolate 读取 DNS 缓存概览与明细，不阻塞主 isolate。
  Future<NetCoreDnsCache> dnsCache() async {
    if (!isAvailable) return const NetCoreDnsCache.empty();
    final String? json;
    try {
      json = await _controlExecutor.dnsCacheJson();
    } catch (e) {
      NetworkLogger.log('[NetCore] 读取 DNS 缓存失败: $e', level: 'warning');
      return const NetCoreDnsCache.empty();
    }
    if (json == null) return const NetCoreDnsCache.empty();
    try {
      return NetCoreDnsCache.fromJson(jsonDecode(json) as Map<String, dynamic>);
    } catch (e) {
      NetworkLogger.log('[NetCore] 解析 DNS 缓存失败: $e', level: 'warning');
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

  /// 控制命令 JSON 载荷（供测试核对对旧原生库的无副作用哨兵兼容）。
  @visibleForTesting
  static String get hostGenerationControlPayload =>
      _ControlNativeBridge._hostGenerationQueryJson;

  @visibleForTesting
  static String conditionalShutdownControlPayload(int expectedHostGeneration) =>
      _ControlNativeBridge.buildConditionalShutdownPayload(
        expectedHostGeneration,
      );

  void _publishStatusJson(String? json) {
    if (json == null) {
      _publish(const NetCoreStatus.stopped());
      return;
    }
    try {
      _publish(
        NetCoreStatus.fromJson(jsonDecode(json) as Map<String, dynamic>),
      );
    } catch (e) {
      NetworkLogger.log('[NetCore] 解析状态失败: $e', level: 'warning');
    }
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
    this.enableDoh = false,
    this.dohServer,
    this.dohServerEch,
    this.dohServerBootstrapIps = const [],
    this.dohServerEchBootstrapIps = const [],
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
  final bool enableDoh;
  final String? dohServer;
  final String? dohServerEch;

  /// [dohServer] 域名的备用 IP：核心直接连这些地址，不经系统 DNS 解析该域名。
  final List<String> dohServerBootstrapIps;

  /// [dohServerEch] 域名的备用 IP。
  final List<String> dohServerEchBootstrapIps;
  final EchDnsPolicy? echDnsPolicy;
  final IpPreference ipPreference;

  /// 用户在设置页配置的应用内代理。
  final ProxySettings? upstreamProxy;

  /// 宿主读到的系统代理（安卓）。苹果与 Linux 由核心自行读取。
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

  NetCoreConfig copyWith({NetCoreProxy? systemProxy}) => NetCoreConfig(
    bindPort: bindPort,
    enableDoh: enableDoh,
    dohServer: dohServer,
    dohServerEch: dohServerEch,
    dohServerBootstrapIps: dohServerBootstrapIps,
    dohServerEchBootstrapIps: dohServerEchBootstrapIps,
    echDnsPolicy: echDnsPolicy,
    ipPreference: ipPreference,
    upstreamProxy: upstreamProxy,
    systemProxy: systemProxy ?? this.systemProxy,
    serverIp: serverIp,
    webViewMitm: webViewMitm,
    fingerprintCachePath: fingerprintCachePath,
    http3CachePath: http3CachePath,
    allowUncalibratedHttp3: allowUncalibratedHttp3,
    fingerprintUserAgent: fingerprintUserAgent,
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
    if (dohServer != null && dohServerBootstrapIps.isNotEmpty)
      'doh_server_bootstrap_ips': dohServerBootstrapIps,
    if (dohServerEch != null && dohServerEchBootstrapIps.isNotEmpty)
      'doh_server_ech_bootstrap_ips': dohServerEchBootstrapIps,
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
    this.port,
    this.templateReady = false,
    this.templateSource,
    this.templatePreset,
    this.templateMode = 'auto',
    this.templateDiagnostics = const {},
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
  final int? port;

  /// 真实采样是否完成校准；不代表全部协议字段一致或站点一定接受。
  final bool templateReady;
  final String? templateSource;
  final String? templatePreset;
  final String templateMode;

  /// 核心生成的脱敏能力摘要，不含原始握手、Cookie、票据或私钥。
  final Map<String, dynamic> templateDiagnostics;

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

  factory NetCoreStatus.fromJson(Map<String, dynamic> json) {
    final pooled = json['pooled_connections'] as Map<String, dynamic>?;
    return NetCoreStatus(
      running: json['running'] == true,
      port: json['port'] as int?,
      templateReady: json['template_ready'] == true,
      templateSource: json['template_source'] as String?,
      templatePreset: json['template_preset'] as String?,
      templateMode: json['template_mode'] as String? ?? 'auto',
      templateDiagnostics: Map.unmodifiable(
        json['template_diagnostics'] as Map<String, dynamic>? ?? const {},
      ),
      userAgent: json['user_agent'] as String?,
      webViewMitm: json['webview_mitm'] == true,
      allowUncalibratedHttp3: json['allow_uncalibrated_http3'] == true,
      systemProxy: json['system_proxy'] == true,
      establishedConnections: json['established_connections'] as int? ?? 0,
      pooledHttp2: pooled?['http2'] as int? ?? 0,
      pooledHttp3: pooled?['http3'] as int? ?? 0,
      pooledHttp1Idle: pooled?['http1_idle'] as int? ?? 0,
      activeWebViewTunnels: json['active_webview_tunnels'] as int? ?? 0,
    );
  }
}

/// DNS 缓存概览与明细。
@immutable
class NetCoreDnsCache {
  const NetCoreDnsCache({required this.entryCount, required this.records});

  const NetCoreDnsCache.empty() : entryCount = 0, records = const [];

  final int entryCount;
  final List<NetCoreDnsRecord> records;

  factory NetCoreDnsCache.fromJson(Map<String, dynamic> json) {
    final stats = json['stats'] as Map<String, dynamic>? ?? const {};
    final count = ['host_count', 'ip_count', 'ech_count', 'preferred_ip_count']
        .map((key) => stats[key] as int? ?? 0)
        .fold(0, (sum, value) => sum + value);
    return NetCoreDnsCache(
      entryCount: count,
      records: (json['records'] as List<dynamic>? ?? const [])
          .map(
            (item) => NetCoreDnsRecord.fromJson(item as Map<String, dynamic>),
          )
          .toList(),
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

  factory NetCoreDnsRecord.fromJson(Map<String, dynamic> json) =>
      NetCoreDnsRecord(
        host: json['host'] as String? ?? '',
        kind: json['kind'] as String? ?? '',
        values: (json['values'] as List<dynamic>? ?? const [])
            .map((value) => value.toString())
            .toList(),
        ttl: Duration(milliseconds: json['ttl_ms'] as int? ?? 0),
      );
}
