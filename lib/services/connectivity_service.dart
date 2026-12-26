import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus_platform_interface/connectivity_plus_platform_interface.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import 'network/core/net_core_service.dart';
import 'network/discourse_dio.dart';
import 'network/vpn_auto_toggle_service.dart';

/// 网络连通性检测服务
///
/// 参考 Discourse `NetworkConnectivity` 服务：
/// - 监听设备网络状态变化（WiFi/移动数据断开/恢复）
/// - 可选通过 ping `/srv/status` 验证服务器可达性
/// - 断开时定时重试，恢复后通知订阅者
class ConnectivityService {
  static final ConnectivityService _instance = ConnectivityService._internal();
  factory ConnectivityService() => _instance;
  ConnectivityService._internal()
    : _netCoreService = NetCoreService.instance,
      _serverPingEnabled = enableServerPing,
      _pingHandler = null,
      _vpnConnectivityHandler =
          VpnAutoToggleService.instance.handleConnectivityChanged;

  @visibleForTesting
  ConnectivityService.forTesting({
    required this._netCoreService,
    bool enableServerPing = ConnectivityService.enableServerPing,
    this._pingHandler,
    void Function(List<ConnectivityResult>)? onConnectivityForVpn,
  }) : _serverPingEnabled = enableServerPing,
       _vpnConnectivityHandler = onConnectivityForVpn;

  final NetCoreService _netCoreService;
  final bool _serverPingEnabled;
  final Future<bool> Function()? _pingHandler;
  final void Function(List<ConnectivityResult>)? _vpnConnectivityHandler;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Future<void> _eventQueue = Future<void>.value();
  Timer? _retryTimer;
  Timer? _disconnectDebounce;
  int _retryBackoffSeconds = 1;
  static const int _maxRetryBackoffSeconds = 30;

  bool _isConnected = true;
  bool _initialized = false;
  final _controller = StreamController<bool>.broadcast();

  /// 是否启用服务器 ping 验证，false 时仅依赖本地网络状态检测
  static const bool enableServerPing = false;

  /// 连接状态流（true = 已连接，false = 已断开）
  Stream<bool> get connectionStream => _controller.stream;

  /// 当前是否已连接
  bool get isConnected => _isConnected;

  /// 使用项目统一 Dio（含平台适配器、Cookie 等），
  /// 但关闭重试、CF 验证、并发限制，避免 ping 请求被干扰或排队
  late final Dio _pingDio = DiscourseDio.create(
    connectTimeout: const Duration(seconds: 5),
    receiveTimeout: const Duration(seconds: 5),
    maxConcurrent: null,
    enableRetry: false,
    enableCfChallenge: false,
  );

  static bool get _isFlatpakSandbox =>
      Platform.isLinux && Platform.environment.containsKey('FLATPAK_ID');

  static bool get _hasSystemBusSocket =>
      File('/var/run/dbus/system_bus_socket').existsSync();

  static bool get _canUseConnectivityPlugin =>
      !_isFlatpakSandbox || _hasSystemBusSocket;

  static Future<List<ConnectivityResult>?> _readConnectivity() async {
    if (!_canUseConnectivityPlugin) return null;
    try {
      return await ConnectivityPlatform.instance.checkConnectivity().timeout(
        const Duration(seconds: 2),
      );
    } catch (error) {
      debugPrint('[Connectivity] 读取网络状态失败 (${error.runtimeType})');
      return null;
    }
  }

  /// 冷启动调用方优先尝试联网。监听服务本身区分读取失败和真实的 other 类型。
  static Future<List<ConnectivityResult>> safeCheckConnectivity() async =>
      await _readConnectivity() ?? const [ConnectivityResult.other];

  void init() {
    if (_initialized || _controller.isClosed) return;
    _initialized = true;
    if (!_canUseConnectivityPlugin) return;

    // Connectivity.onConnectivityChanged 会按网络类型去重，丢掉同类型换网。
    // 使用同一个平台插件的原始通知，在拿到出口后再去重。
    _connectivitySub = ConnectivityPlatform.instance.onConnectivityChanged
        .listen(
          (results) => unawaited(_enqueueConnectivityChanged(results)),
          onError: (Object error, StackTrace stackTrace) {
            debugPrint('[Connectivity] 监听网络状态失败 (${error.runtimeType})');
          },
        );
    unawaited(check());
  }

  int _revision = 0;
  String? _lastNetworkSignature;
  int? _lastRouteKey;
  int _disconnects = 0;
  int _handledDisconnects = 0;
  // 如果系统通知取代前台检查，由最终生效的那次采样处理前台恢复。
  Duration? _pendingResume;

  // 和 Rust 连接池的 HTTP1_IDLE_TIMEOUT 对齐。长时间挂起后即使出口相同，
  // 原连接也可能已被系统或网关回收，此时仅更新连接，保留路由记忆。
  static const _idleTimeout = Duration(seconds: 90);

  /// 连续的无网络通知从第一次起算。收到联网信号后立即撤销，不能等出口查询完成。
  void _scheduleDisconnect() {
    _disconnectDebounce ??= Timer(const Duration(milliseconds: 500), () {
      ++_disconnects;
      _vpnConnectivityHandler?.call(const [ConnectivityResult.none]);
      _setConnected(false);
    });
  }

  /// 采样、重置和 ping 串行执行。合并排队中的重复通知，避免旧采样覆盖较新的网络。
  Future<void> _enqueueConnectivityChanged(List<ConnectivityResult> results) {
    if (_controller.isClosed) return Future.value();
    final revision = ++_revision;
    final networks = results.toSet()..remove(ConnectivityResult.none);
    if (networks.isEmpty) {
      _scheduleDisconnect();
      return _eventQueue;
    }
    _disconnectDebounce?.cancel();
    _disconnectDebounce = null;
    final next = _eventQueue.then((_) async {
      if (revision != _revision) return;
      final routeKey = await _netCoreService.readRouteKey().timeout(
        const Duration(seconds: 2),
        onTimeout: () => null,
      );
      if (revision != _revision) return;
      final signature = (networks.map((r) => r.name).toList()..sort()).join(
        '+',
      );
      final previous = _lastNetworkSignature;
      final resume = _pendingResume;
      _pendingResume = null;
      final disconnects = _disconnects;
      final reconnected = disconnects != _handledDisconnects;
      final comparable = routeKey != null && _lastRouteKey != null;
      final routeChanged = comparable && routeKey != _lastRouteKey;
      final changed =
          previous != null &&
          (reconnected || signature != previous || routeChanged);
      if (previous == null || changed) {
        _vpnConnectivityHandler?.call(networks.toList());
      }

      if (changed) {
        final reason = reconnected
            ? '网络重连 $previous → $signature'
            : signature != previous
            ? '网络切换 $previous → $signature'
            : '网络出口变化 $signature';
        await _netCoreService.resetConnections(
          reason: reason,
          clearRouteHistory: true,
        );
      } else if (resume != null && (!comparable || resume >= _idleTimeout)) {
        await _netCoreService.resetConnections(
          reason: comparable ? '长时间后台挂起' : '恢复时网络出口未知',
        );
      }

      // 仅在重置成功后提交。同一网络偶发采样失败时沿用上一次有效值。
      _lastNetworkSignature = signature;
      if (changed || routeKey != null) _lastRouteKey = routeKey;
      // 重置期间可能再次断网，本次只消费开始处理时已确认的断开。
      _handledDisconnects = disconnects;
      if (revision != _revision) return;
      final reachable = !_serverPingEnabled || await pingServer();
      if (revision == _revision) _setConnected(reachable);
    });
    _eventQueue = next.catchError((Object error, StackTrace stack) {
      debugPrint('[Connectivity] 应用网络变化失败 (${error.runtimeType})');
    });
    return _eventQueue;
  }

  @visibleForTesting
  Future<void> handleConnectivityChangedForTesting(
    List<ConnectivityResult> results,
  ) => _enqueueConnectivityChanged(results);

  /// ping 服务器验证可达性
  /// 返回 true 表示服务器可达
  ///
  /// 参考 Discourse 实现：响应状态码为 200 且内容为 "ok" 才算可达。
  Future<bool> pingServer() async {
    final customPing = _pingHandler;
    if (customPing != null) return customPing();
    try {
      final response = await _pingDio.get(
        '/srv/status',
        options: Options(validateStatus: (_) => true),
      );
      return response.statusCode == 200 &&
          response.data?.toString().trim() == 'ok';
    } on DioException catch (e) {
      if (e.response != null) {
        return e.response!.statusCode == 200 &&
            e.response!.data?.toString().trim() == 'ok';
      }
      debugPrint('[Connectivity] ping 失败: ${e.type}');
      return false;
    } catch (e) {
      debugPrint('[Connectivity] ping 异常: $e');
      return false;
    }
  }

  void _setConnected(bool connected) {
    if (_isConnected == connected) return;
    _isConnected = connected;
    _controller.add(connected);
    debugPrint('[Connectivity] 连接状态变更: ${connected ? "已连接" : "已断开"}');

    if (!connected) {
      _startRetry();
    } else {
      _stopRetry();
    }
  }

  /// 断开时使用指数退避检查设备网络状态（1s → 2s → 4s → ... → 30s）
  void _startRetry() {
    _stopRetry();
    _retryBackoffSeconds = 1;
    _scheduleNextRetry();
  }

  void _scheduleNextRetry() {
    _retryTimer = Timer(Duration(seconds: _retryBackoffSeconds), () async {
      if (_isConnected) return;
      final active = _retryTimer;
      await check();
      if (identical(_retryTimer, active) &&
          !_isConnected &&
          !_controller.isClosed) {
        _retryBackoffSeconds = (_retryBackoffSeconds * 2).clamp(
          1,
          _maxRetryBackoffSeconds,
        );
        _scheduleNextRetry();
      }
    });
  }

  void _stopRetry() {
    _retryTimer?.cancel();
    _retryTimer = null;
    _retryBackoffSeconds = 1;
  }

  /// 初始检查、手动检查、恢复和断线重试均经过同一套切网判定。
  Future<void> check({Duration? backgroundDuration}) async {
    if (_controller.isClosed) return;
    if (backgroundDuration != null) _pendingResume = backgroundDuration;
    final revision = _revision;
    final result = await _readConnectivity();
    // 读取期间到达的系统通知更新，不能用迟到的初始快照覆盖它。
    if (revision == _revision && result != null) {
      await _enqueueConnectivityChanged(result);
    }
    if (backgroundDuration == null) return;

    // 若排队途中又有更新，必须等待最新一次重置，才能放行消息轮询。
    Future<void> pending;
    do {
      pending = _eventQueue;
      await pending;
    } while (!identical(pending, _eventQueue));
    if (result == null && revision == _revision && _pendingResume != null) {
      _pendingResume = null;
      await _netCoreService.resetConnections(reason: '恢复时无法读取网络状态');
    }
  }

  void dispose() {
    if (_controller.isClosed) return;
    ++_revision;
    _connectivitySub?.cancel();
    _disconnectDebounce?.cancel();
    _stopRetry();
    _controller.close();
    _initialized = false;
  }
}
