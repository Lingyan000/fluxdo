import 'dart:ffi';
import 'dart:io';

import 'dart:convert';

import 'package:ffi/ffi.dart';

import '../../app_logger.dart';
import '../../log/log_writer.dart';
import '../../native/fluxdo_core_library.dart';
import '../../network_logger.dart';

/// 网络核心的 FFI 绑定：加载动态库并暴露 C 接口。
///
/// 请求不经本地 socket，而是把请求交给核心、经事件回调拿回响应，
/// 因此每个平台都必须能加载到库；加载失败时宿主回退到 Dart IO 应急路径。
class NetCoreBindings {
  NetCoreBindings._();

  static final NetCoreBindings instance = NetCoreBindings._();

  bool _initialized = false;

  /// 只尝试一次：符号字段是 late final，重复赋值会抛错并盖掉首次失败的真实原因。
  bool _attempted = false;

  /// 最近一次加载失败的原因，供设置页与日志展示。
  String? lastInitError;

  bool get isAvailable => _initialized || initialize();

  int Function(Pointer<Utf8>)? _verifyWebViewCertificate;

  /// 使用运行中核心的 CA 验证，宿主不能自行指定信任根。
  bool verifyWebViewCertificate(List<int> der, String host) {
    if (der.isEmpty ||
        der.length > 65536 ||
        host.isEmpty ||
        host.length > 253 ||
        !isAvailable) {
      return false;
    }
    final verify = _verifyWebViewCertificate;
    if (verify == null) return false;
    final input = jsonEncode({"der": base64Encode(der), "host": host})
        .toNativeUtf8();
    try {
      return verify(input) == 1;
    } finally {
      calloc.free(input);
    }
  }

  late final void Function() _initLogging;
  late final void Function(Pointer<NativeFunction<NetCoreLogCallback>>)
  _setLogCallback;
  int Function(Pointer<NativeFunction<NetCoreLogCallback>>)? _registerLogHost;
  void Function(int)? _unregisterLogHost;
  late final void Function(int) _setLogLevel;

  /// 持有当前 isolate 的回调；原生宿主必须在热重启前解除它。
  NativeCallable<NetCoreLogCallback>? _logCallback;
  int _logHostId = 0;
  void Function()? _verboseListener;
  late final void Function(Pointer<NativeFunction<NetCoreEventCallback>>)
  _setEventCallback;
  int Function(Pointer<NativeFunction<NetCoreEventCallback>>)?
  _registerEventHost;
  void Function(int)? _unregisterEventHost;
  late final int Function(Pointer<Utf8>) _init;
  int Function(Pointer<Utf8>)? _ensureInit;
  late final void Function() _shutdown;
  late final Pointer<Utf8> Function() _statusJson;
  late final void Function() _resetConnections;
  void Function()? _resetNetworkState;
  int Function()? _ipv6Available;

  bool? get ipv6Available =>
      switch (isAvailable ? _ipv6Available?.call() : null) {
        0 => false,
        1 => true,
        _ => null,
      };

  void Function(Pointer<Utf8>)? _resetHostConnections;
  late final Pointer<Utf8> Function() _generateCa;
  late final void Function(Pointer<Utf8>) _freeString;
  late final void Function(Pointer<Uint8>, int) _bufferFree;
  late final Pointer<Utf8> Function() _dnsCacheJson;
  late final void Function() _clearDnsCache;
  late final int Function(Pointer<Utf8>) _setEchDnsPolicy;
  int Function(Pointer<Utf8>)? _setEdgeSelect;
  Pointer<Utf8> Function()? _edgeSelectStatusJson;
  int Function(Pointer<Utf8>)? _edgeSelectReselect;

  /// 当前原生核心是否包含 Cloudflare 节点优选所需的全部符号。
  bool get supportsEdgeSelect =>
      isAvailable &&
      _setEdgeSelect != null &&
      _edgeSelectStatusJson != null &&
      _edgeSelectReselect != null;

  late final int Function(Pointer<Utf8>) _requestStart;
  int Function(Pointer<Utf8>)? _pinnedRequestStart;
  bool get supportsPinnedRequests => isAvailable && _pinnedRequestStart != null;
  int Function(Pointer<Utf8>)? _pluginRequestStart;
  bool get supportsPluginRequests => isAvailable && _pluginRequestStart != null;
  late final int Function(int, Pointer<Uint8>, int) _requestWrite;
  late final void Function(int) _requestFinish;
  late final void Function(int) _requestCancel;
  late final void Function(int) _requestPause;
  late final void Function(int) _requestResume;

  bool initialize() {
    if (_initialized) return true;
    if (_attempted) return false;
    _attempted = true;
    final lib = _loadLibrary();
    if (lib == null) return false;
    try {
      try {
        _verifyWebViewCertificate = lib
            .lookupFunction<
              Int32 Function(Pointer<Utf8>),
              int Function(Pointer<Utf8>)
            >('fluxdo_net_verify_webview_certificate');
      } catch (_) {
        /* 旧核心无校验接口时不放行证书。 */
      }
      _initLogging = lib.lookupFunction<Void Function(), void Function()>(
        'fluxdo_net_init_logging',
      );
      _setLogCallback = lib
          .lookupFunction<
            Void Function(Pointer<NativeFunction<NetCoreLogCallback>>),
            void Function(Pointer<NativeFunction<NetCoreLogCallback>>)
          >('fluxdo_net_set_log_callback');
      if (lib.providesSymbol('fluxdo_net_register_log_host') &&
          lib.providesSymbol('fluxdo_net_unregister_log_host')) {
        _registerLogHost = lib
            .lookupFunction<
              Uint64 Function(Pointer<NativeFunction<NetCoreLogCallback>>),
              int Function(Pointer<NativeFunction<NetCoreLogCallback>>)
            >('fluxdo_net_register_log_host');
        _unregisterLogHost = lib
            .lookupFunction<Void Function(Uint64), void Function(int)>(
              'fluxdo_net_unregister_log_host',
            );
      }
      _setLogLevel = lib
          .lookupFunction<Void Function(Uint8), void Function(int)>(
            'fluxdo_net_set_log_level',
          );
      _setEventCallback = lib
          .lookupFunction<
            Void Function(Pointer<NativeFunction<NetCoreEventCallback>>),
            void Function(Pointer<NativeFunction<NetCoreEventCallback>>)
          >('fluxdo_net_set_event_callback');
      if (lib.providesSymbol('fluxdo_net_register_event_host') &&
          lib.providesSymbol('fluxdo_net_unregister_event_host')) {
        _registerEventHost = lib
            .lookupFunction<
              Uint64 Function(Pointer<NativeFunction<NetCoreEventCallback>>),
              int Function(Pointer<NativeFunction<NetCoreEventCallback>>)
            >('fluxdo_net_register_event_host');
        _unregisterEventHost = lib
            .lookupFunction<Void Function(Uint64), void Function(int)>(
              'fluxdo_net_unregister_event_host',
            );
      }
      _init = lib
          .lookupFunction<
            Int32 Function(Pointer<Utf8>),
            int Function(Pointer<Utf8>)
          >('fluxdo_net_init');
      if (lib.providesSymbol('fluxdo_net_ensure_init')) {
        _ensureInit = lib
            .lookupFunction<
              Int32 Function(Pointer<Utf8>),
              int Function(Pointer<Utf8>)
            >('fluxdo_net_ensure_init');
      }
      _shutdown = lib.lookupFunction<Void Function(), void Function()>(
        'fluxdo_net_shutdown',
      );
      _statusJson = lib
          .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
            'fluxdo_net_status_json',
          );
      _resetConnections = lib.lookupFunction<Void Function(), void Function()>(
        'fluxdo_net_reset_connections',
      );
      if (lib.providesSymbol('fluxdo_net_ipv6_available')) {
        _ipv6Available = lib.lookupFunction<Int32 Function(), int Function()>(
          'fluxdo_net_ipv6_available',
        );
      }
      if (lib.providesSymbol('fluxdo_net_reset_network_state')) {
        _resetNetworkState = lib
            .lookupFunction<Void Function(), void Function()>(
              'fluxdo_net_reset_network_state',
            );
      }
      if (lib.providesSymbol('fluxdo_net_reset_host_connections')) {
        _resetHostConnections = lib
            .lookupFunction<
              Void Function(Pointer<Utf8>),
              void Function(Pointer<Utf8>)
            >('fluxdo_net_reset_host_connections');
      }
      _generateCa = lib
          .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
            'fluxdo_net_generate_ca',
          );
      _freeString = lib
          .lookupFunction<
            Void Function(Pointer<Utf8>),
            void Function(Pointer<Utf8>)
          >('fluxdo_net_free_string');
      _bufferFree = lib
          .lookupFunction<
            Void Function(Pointer<Uint8>, Size),
            void Function(Pointer<Uint8>, int)
          >('fluxdo_net_buffer_free');
      _dnsCacheJson = lib
          .lookupFunction<Pointer<Utf8> Function(), Pointer<Utf8> Function()>(
            'fluxdo_net_dns_cache_json',
          );
      _clearDnsCache = lib.lookupFunction<Void Function(), void Function()>(
        'fluxdo_net_clear_dns_cache',
      );
      _setEchDnsPolicy = lib
          .lookupFunction<
            Int32 Function(Pointer<Utf8>),
            int Function(Pointer<Utf8>)
          >('fluxdo_net_set_ech_dns_policy');
      try {
        if (lib.providesSymbol('fluxdo_net_set_edge_select') &&
            lib.providesSymbol('fluxdo_net_edge_select_status_json') &&
            lib.providesSymbol('fluxdo_net_edge_select_reselect')) {
          _setEdgeSelect = lib
              .lookupFunction<
                Int32 Function(Pointer<Utf8>),
                int Function(Pointer<Utf8>)
              >('fluxdo_net_set_edge_select');
          _edgeSelectStatusJson = lib
              .lookupFunction<
                Pointer<Utf8> Function(),
                Pointer<Utf8> Function()
              >('fluxdo_net_edge_select_status_json');
          _edgeSelectReselect = lib
              .lookupFunction<
                Int32 Function(Pointer<Utf8>),
                int Function(Pointer<Utf8>)
              >('fluxdo_net_edge_select_reselect');
        }
      } catch (_) {
        // 旧核心尚无节点优选符号时视为不支持，不影响其余网络能力。
        _setEdgeSelect = null;
        _edgeSelectStatusJson = null;
        _edgeSelectReselect = null;
      }
      _requestStart = lib
          .lookupFunction<
            Uint64 Function(Pointer<Utf8>),
            int Function(Pointer<Utf8>)
          >('fluxdo_net_request_start');
      if (lib.providesSymbol('fluxdo_net_pinned_request_start')) {
        _pinnedRequestStart = lib
            .lookupFunction<
              Uint64 Function(Pointer<Utf8>),
              int Function(Pointer<Utf8>)
            >('fluxdo_net_pinned_request_start');
      }
      if (lib.providesSymbol('fluxdo_net_plugin_request_start')) {
        _pluginRequestStart = lib
            .lookupFunction<
              Uint64 Function(Pointer<Utf8>),
              int Function(Pointer<Utf8>)
            >('fluxdo_net_plugin_request_start');
      }
      _requestWrite = lib
          .lookupFunction<
            Int32 Function(Uint64, Pointer<Uint8>, Size),
            int Function(int, Pointer<Uint8>, int)
          >('fluxdo_net_request_write');
      _requestFinish = lib
          .lookupFunction<Void Function(Uint64), void Function(int)>(
            'fluxdo_net_request_finish',
          );
      _requestCancel = lib
          .lookupFunction<Void Function(Uint64), void Function(int)>(
            'fluxdo_net_request_cancel',
          );
      _requestPause = lib
          .lookupFunction<Void Function(Uint64), void Function(int)>(
            'fluxdo_net_request_pause',
          );
      _requestResume = lib
          .lookupFunction<Void Function(Uint64), void Function(int)>(
            'fluxdo_net_request_resume',
          );
      // 先接好日志出口再初始化：仅在已初始化落盘日志的 isolate 绑定，
      // 避免后台短任务 isolate 抢占日志回调或在退出后遗留死回调。
      _bindLoggingIfReady();
      _initLogging();
      if (Platform.isAndroid && !_initAndroidContext(lib)) {
        return false;
      }
      _initialized = true;
      return true;
    } catch (e) {
      _recordInitError('网络核心符号缺失: $e');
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
    if (_logCallback != null || !LogWriter.isInitialized) return;
    final callback = NativeCallable<NetCoreLogCallback>.listener(_onLog);
    final registerLogHost = _registerLogHost;
    if (registerLogHost != null) {
      final hostId = registerLogHost(callback.nativeFunction);
      if (hostId == 0) {
        callback.close();
        return;
      }
      _logHostId = hostId;
    } else {
      _logHostId = 0;
      _setLogCallback(callback.nativeFunction);
    }
    _logCallback = callback;
    void syncLevel() => _setLogLevel(AppLogger.verboseNotifier.value ? 4 : 3);
    _verboseListener = syncLevel;
    syncLevel();
    AppLogger.verboseNotifier.addListener(syncLevel);
  }

  /// 释放当前 isolate 注册的核心日志回调，不影响同进程其他 isolate。
  void releaseLogHost() {
    final callback = _logCallback;
    final hostId = _logHostId;
    final listener = _verboseListener;
    if (listener != null) {
      AppLogger.verboseNotifier.removeListener(listener);
      _verboseListener = null;
    }
    if (callback == null) return;
    _logCallback = null;
    _logHostId = 0;
    if (hostId != 0 && _unregisterLogHost != null) {
      _unregisterLogHost!(hostId);
    }
    callback.close();
  }

  static void _onLog(int level, Pointer<Uint8> ptr, int length) {
    String target = '';
    Map<String, dynamic>? fields;
    String message;
    try {
      final payload = utf8.decode(
        ptr.asTypedList(length),
        allowMalformed: true,
      );
      try {
        final decoded = jsonDecode(payload) as Map<String, dynamic>;
        fields = (decoded['fields'] as Map?)?.cast<String, dynamic>();
        target = decoded['target'] as String? ?? '';
        message = decoded['message'] as String? ?? payload;
      } catch (_) {
        message = payload;
      }
    } finally {
      instance._bufferFree(ptr, length);
    }
    NetworkLogger.logCore(
      level: level,
      target: target,
      message: message,
      fields: fields,
    );
  }

  void _recordInitError(String error) {
    lastInitError = error;
    NetworkLogger.log('[Core] $error', level: 'error');
  }

  /// Application.onCreate 中的 Kotlin 桥必须先完成系统证书校验环境初始化。
  bool _initAndroidContext(DynamicLibrary lib) {
    try {
      final ready = lib.lookupFunction<Int32 Function(), int Function()>(
        'fluxdo_net_android_ready',
      );
      if (ready() != 1) {
        _recordInitError('网络核心安卓运行环境尚未就绪');
        return false;
      }
      return true;
    } catch (e) {
      _recordInitError('网络核心未能取得安卓运行环境: $e');
      return false;
    }
  }

  /// [requestWrite] 的返回值：核心的请求体缓冲已满，稍后重试。
  static const int writeWouldBlock = 1;

  /// 原生核心缺少节点优选符号时的约定返回值（区分核心返回的 -1 参数无效、-2 未初始化）。
  static const int edgeSelectUnsupported = -3;

  bool get supportsEventHosts =>
      isAvailable && _registerEventHost != null && _unregisterEventHost != null;

  int registerEventHost(
    Pointer<NativeFunction<NetCoreEventCallback>> callback,
  ) {
    final register = _registerEventHost;
    return register == null ? 0 : register(callback);
  }

  void unregisterEventHost(int hostId) {
    if (hostId == 0) return;
    _unregisterEventHost?.call(hostId);
  }

  void setEventCallback(
    Pointer<NativeFunction<NetCoreEventCallback>> callback,
  ) => _setEventCallback(callback);

  /// 启动（或强制重启）核心，返回本地监听端口；-1 表示失败。
  int start(String configJson) => _withUtf8(configJson, _init);

  /// 确保核心按给定配置运行；同进程已有等价配置的核心在运行时直接复用。
  int ensureStart(String configJson) =>
      _withUtf8(configJson, _ensureInit ?? _init);

  void shutdown() => _shutdown();

  void resetConnections({bool clearRouteHistory = false}) {
    if (clearRouteHistory) {
      final resetNetworkState = _resetNetworkState;
      if (resetNetworkState != null) {
        resetNetworkState();
        return;
      }
    }
    _resetConnections();
  }

  /// 仅驱逐指定站点的池化连接；若旧版原生库尚无此符号则返回 false（不退化为全局清池）。
  bool resetHostConnections(String host) {
    final reset = _resetHostConnections;
    if (reset == null) return false;
    _withUtf8(host, reset);
    return true;
  }

  String? statusJson() => _takeString(_statusJson());

  String? generateCa() => _takeString(_generateCa());

  String? dnsCacheJson() => _takeString(_dnsCacheJson());

  void clearDnsCache() => _clearDnsCache();

  int setEchDnsPolicy(String policyJson) =>
      _withUtf8(policyJson, _setEchDnsPolicy);

  int setEdgeSelect(String configJson) {
    if (!supportsEdgeSelect) return edgeSelectUnsupported;
    return _withUtf8(configJson, _setEdgeSelect!);
  }

  String? edgeSelectStatusJson() {
    if (!supportsEdgeSelect) return null;
    return _takeString(_edgeSelectStatusJson!());
  }

  int edgeSelectReselect(String reason) {
    if (!supportsEdgeSelect) return edgeSelectUnsupported;
    return _withUtf8(reason, _edgeSelectReselect!);
  }

  int requestStart(String metaJson) => _withUtf8(metaJson, _requestStart);

  int pinnedRequestStart(String metaJson) {
    final start = _pinnedRequestStart;
    return start == null ? 0 : _withUtf8(metaJson, start);
  }

  int pluginRequestStart(String metaJson) {
    final start = _pluginRequestStart;
    return start == null ? 0 : _withUtf8(metaJson, start);
  }

  int requestWrite(int id, Pointer<Uint8> data, int length) =>
      _requestWrite(id, data, length);

  void requestFinish(int id) => _requestFinish(id);

  void requestCancel(int id) => _requestCancel(id);

  void requestPause(int id) => _requestPause(id);

  void requestResume(int id) => _requestResume(id);

  void bufferFree(Pointer<Uint8> ptr, int length) => _bufferFree(ptr, length);

  T _withUtf8<T>(String value, T Function(Pointer<Utf8>) action) {
    final ptr = value.toNativeUtf8();
    try {
      return action(ptr);
    } finally {
      calloc.free(ptr);
    }
  }

  /// 读取核心返回的字符串并归还其内存。
  String? _takeString(Pointer<Utf8> ptr) {
    if (ptr == nullptr) return null;
    try {
      return ptr.toDartString();
    } finally {
      _freeString(ptr);
    }
  }

  DynamicLibrary? _loadLibrary() {
    return FluxdoCoreLibrary.open(
      requiredSymbol: 'fluxdo_net_init',
      strictMacOsHost: true,
      onLog: NetworkLogger.log,
      onError: _recordInitError,
    );
  }
}

/// 日志回调的原生签名：`(级别, 载荷指针, 载荷长度)`。
/// 级别 1 error、2 warn、3 info、4 debug；载荷为 `{"target","message"}` JSON。
typedef NetCoreLogCallback = Void Function(Uint8, Pointer<Uint8>, Size);

/// 事件回调的原生签名：`(请求 id, 事件类型, 载荷指针, 载荷长度)`。
typedef NetCoreEventCallback = Void Function(
  Uint64,
  Uint8,
  Pointer<Uint8>,
  Size,
);

/// 核心回传的事件类型，取值与 Rust 侧一致。
enum NetCoreEventKind {
  head(0),
  data(1),
  done(2),
  error(3);

  const NetCoreEventKind(this.code);

  final int code;

  static NetCoreEventKind? fromCode(int code) {
    for (final kind in values) {
      if (kind.code == code) return kind;
    }
    return null;
  }
}
