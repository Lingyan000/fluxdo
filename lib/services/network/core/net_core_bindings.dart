import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../../app_logger.dart';
import '../../log/log_writer.dart';
import '../../native/fluxdo_core_library.dart';
import '../../native/generated/fluxdo_ffi.g.dart';
import '../../native/network_event_port.dart';
import '../../native/network_upload.dart';
import '../../network_logger.dart';
import 'core_log_batch_receiver.dart';

export '../../native/network_event_port.dart' show NetCoreEventKind;

/// 每个 isolate 分别持有控制入口。构造时不注册宿主回调，也不初始化日志。
final class NetCoreControlBindings {
  NetCoreControlBindings(this._ffi);

  final FluxdoFfi _ffi;

  /// 关停请求来自已分离的宿主，当前核心未被修改。
  static const int staleHostGeneration = -2;

  int start(String configJson) => _withUtf8(configJson, _ffi.fluxdo_net_init);
  int ensureStart(String configJson) =>
      _withUtf8(configJson, _ffi.fluxdo_net_ensure_init);
  int readHostGeneration() => _ffi.fluxdo_net_host_generation();
  int shutdownIfGeneration(int generation) =>
      _ffi.fluxdo_net_shutdown_if_generation(generation);
  void shutdown() => _ffi.fluxdo_net_shutdown();
  String? generateCa() => _takeString(_ffi.fluxdo_net_generate_ca());

  String? _takeString(Pointer<Char> ptr) {
    if (ptr == nullptr) return null;
    try {
      return ptr.cast<Utf8>().toDartString();
    } finally {
      _ffi.fluxdo_net_free_string(ptr);
    }
  }
}

T _withUtf8<T>(String value, T Function(Pointer<Char>) action) {
  final ptr = value.toNativeUtf8();
  try {
    return action(ptr.cast<Char>());
  } finally {
    malloc.free(ptr);
  }
}

typedef _LogHost = ({
  NetworkLogPort port,
  CoreLogBatchReceiver receiver,
  void Function() syncLevel,
});

/// 网络核心的 FFI 绑定：加载动态库并暴露 C 接口。
///
/// 请求不经本地 socket，而是把请求交给核心、经事件回调拿回响应，
/// 因此每个平台都必须能加载到库；加载失败时宿主回退到 Dart IO 应急路径。
class NetCoreBindings {
  NetCoreBindings._();

  static final NetCoreBindings instance = NetCoreBindings._();

  bool _initialized = false;

  /// 每个 isolate 只尝试一次，保留首次加载失败的原因。
  bool _attempted = false;

  /// 最近一次加载失败的原因，供设置页与日志展示。
  String? lastInitError;

  bool get isAvailable {
    if (!_initialized) return initialize();
    // 核心可能比日志服务先启动。仅有日志服务的 isolate 在后续访问时补绑一次。
    ensureLoggingBound();
    return true;
  }

  late final NetCoreControlBindings _control;
  FluxdoFfi get _ffi => _control._ffi;

  /// 使用运行中核心的 CA 验证，宿主不能自行指定信任根。
  bool verifyWebViewCertificate(List<int> der, String host) {
    if (der.isEmpty ||
        der.length > 65536 ||
        host.isEmpty ||
        host.length > 253 ||
        !isAvailable) {
      return false;
    }
    return _withUtf8(
          jsonEncode({"der": base64Encode(der), "host": host}),
          _ffi.fluxdo_net_verify_webview_certificate,
        ) ==
        1;
  }

  /// 端口、待取批次和详细日志开关随当前 isolate 的订阅一起释放。
  _LogHost? _logHost;

  bool? get ipv6Available =>
      switch (isAvailable ? _ffi.fluxdo_net_ipv6_available() : null) {
        0 => false,
        1 => true,
        _ => null,
      };

  bool initialize() {
    if (_initialized) return true;
    if (_attempted) return false;
    _attempted = true;
    final bindings = FluxdoCoreLibrary.open(
      FluxdoModule.net,
      onLog: NetworkLogger.log,
      onError: _recordInitError,
    );
    if (bindings == null) return false;
    try {
      _control = NetCoreControlBindings(bindings);
      // 先接好日志出口再初始化：仅在已初始化落盘日志的 isolate 绑定，
      // 避免后台短任务 isolate 重复订阅核心日志。
      _bindLoggingIfReady();
      _ffi.fluxdo_net_init_logging();
      if (Platform.isAndroid && !_initAndroidContext()) {
        releaseLogHost();
        return false;
      }
      _initialized = true;
      return true;
    } catch (e) {
      releaseLogHost();
      _recordInitError('网络核心初始化失败: $e');
      return false;
    }
  }

  /// 当前 isolate 完成 [LogWriter.init] 后补绑核心日志出口（幂等）。
  void ensureLoggingBound() {
    if (!_initialized) return;
    _bindLoggingIfReady();
  }

  /// 核心日志转进应用日志（type: network），级别跟随详细日志开关：
  /// 平时只收 info 及以上，开发者模式下连 debug（逐请求耗时等）一起收。
  void _bindLoggingIfReady() {
    if (_logHost != null || !LogWriter.isInitialized) return;
    late final CoreLogBatchReceiver receiver;
    final port = NetworkLogPort.tryOpen(_ffi, (id) => receiver.notify(id));
    if (port == null) return;
    receiver = CoreLogBatchReceiver(
      port.id,
      (hostId, flush) => _control._takeString(
        _ffi.fluxdo_net_take_log_batch(hostId, flush ? 1 : 0),
      ),
    );
    void syncLevel() =>
        _ffi.fluxdo_net_set_log_level(AppLogger.verboseNotifier.value ? 4 : 3);
    _logHost = (port: port, receiver: receiver, syncLevel: syncLevel);
    LogWriter.instance.drainCoreLogs = receiver.flush;
    syncLevel();
    AppLogger.verboseNotifier.addListener(syncLevel);
  }

  /// 先取走剩余日志，再注销当前订阅并关闭端口。
  void releaseLogHost() {
    final host = _logHost;
    if (host == null) return;
    AppLogger.verboseNotifier.removeListener(host.syncLevel);
    LogWriter.instance.drainCoreLogs = null;
    _logHost = null;
    try {
      host.receiver.dispose();
    } finally {
      host.port.close();
    }
  }

  void _recordInitError(String error) {
    lastInitError = '网络核心不可用，$error';
    NetworkLogger.log('[Core] $lastInitError', level: 'error');
  }

  /// Application.onCreate 中的 Kotlin 桥必须先完成系统证书校验环境初始化。
  bool _initAndroidContext() {
    try {
      if (_ffi.fluxdo_net_android_ready() != 1) {
        _recordInitError('网络核心安卓运行环境尚未就绪');
        return false;
      }
      return true;
    } catch (e) {
      _recordInitError('网络核心未能取得安卓运行环境: $e');
      return false;
    }
  }

  /// [requestWrite] 返回此值时，先调用 [requestWatchWritable] 登记通知。
  static const int writeWouldBlock = NetworkUploadGate.wouldBlock;

  /// 网络核心不可用时节点优选的约定返回值（区分核心返回的 -1 参数无效、-2 未初始化）。
  static const int edgeSelectUnsupported = -3;

  NetworkEventPort registerEventHost(NetworkEventHandler onEvent) =>
      NetworkEventPort.open(_ffi, onEvent);

  /// 启动（或强制重启）核心，返回本地监听端口；-1 表示失败。
  int start(String configJson) => _control.start(configJson);

  /// 同进程已有等价配置的核心时直接复用。
  int ensureStart(String configJson) => _control.ensureStart(configJson);

  void shutdown() => _control.shutdown();

  void resetConnections({bool clearRouteHistory = false}) {
    if (clearRouteHistory) {
      _ffi.fluxdo_net_reset_network_state();
    } else {
      _ffi.fluxdo_net_reset_connections();
    }
  }

  /// 仅驱逐指定站点的池化连接。
  void resetHostConnections(String host) =>
      _withUtf8(host, _ffi.fluxdo_net_reset_host_connections);

  String? generateCa() => _control.generateCa();
  void clearDnsCache() => _ffi.fluxdo_net_clear_dns_cache();

  int setEchDnsPolicy(String policyJson) =>
      _withUtf8(policyJson, _ffi.fluxdo_net_set_ech_dns_policy);

  int setEdgeSelect(String configJson) => isAvailable
      ? _withUtf8(configJson, _ffi.fluxdo_net_set_edge_select)
      : edgeSelectUnsupported;

  int edgeSelectReselect(String reason) => isAvailable
      ? _withUtf8(reason, _ffi.fluxdo_net_edge_select_reselect)
      : edgeSelectUnsupported;

  int requestStart(String metaJson) =>
      _withUtf8(metaJson, _ffi.fluxdo_net_request_start);

  int pinnedRequestStart(String metaJson) =>
      _withUtf8(metaJson, _ffi.fluxdo_net_pinned_request_start);

  int pluginRequestStart(String metaJson) =>
      _withUtf8(metaJson, _ffi.fluxdo_net_plugin_request_start);

  /// 仅在 Rust 已预留队列容量时同步填充，不跨异步等待持有原生内存。
  int requestWrite(int id, Uint8List chunk, int offset, int length) =>
      NetworkUploadWriter.write(_ffi, id, chunk, offset, length);

  int requestWatchWritable(int id) =>
      _ffi.fluxdo_net_request_watch_writable(id);
  void requestFinish(int id) => _ffi.fluxdo_net_request_finish(id);
  void requestCancel(int id) => _ffi.fluxdo_net_request_cancel(id);
  void requestPause(int id) => _ffi.fluxdo_net_request_pause(id);
  void requestResume(int id) => _ffi.fluxdo_net_request_resume(id);
}
