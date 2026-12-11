import 'package:flutter/foundation.dart';

import '../../log/log_policy.dart';
import '../../log/log_writer.dart';
import 'net_core_transport_error.dart';

/// 只观察真实核心请求，不发起探测，也不参与重试、降级或路由选择。
/// 以 origin 聚合连续故障；成功响应、配置重建和连接重置结束当前记录。
class NetworkHealthMonitor extends ChangeNotifier {
  NetworkHealthMonitor({
    DateTime Function()? now,
    void Function(Map<String, dynamic>)? write,
  }) : _now = now ?? DateTime.now,
       _write = write ?? LogWriter.instance.write;

  static final instance = NetworkHealthMonitor();
  static const maxOrigins = 32;
  static const maxRecentRequests = 120;
  final DateTime Function() _now;
  final void Function(Map<String, dynamic>) _write;
  final Map<String, _OriginHealth> _origins = {};
  final Map<int, CoreRequestObservation> _inFlight = {};
  final List<NetworkRequestRecord> _recentRequests = [];
  int _totalReceivedBytes = 0;
  /// 最近请求与在途连接变更版本号，仅供连接监控页订阅，避免普通请求触发状态卡无谓重建。
  final ValueNotifier<int> recentRequestsVersion = ValueNotifier<int>(0);
  int _generation = 0;
  int _sequence = 0;

  /// 当前正在进行的网络核心请求（最新在前）。
  List<NetworkRequestRecord> get activeRequests =>
      _inFlight.values.toList().reversed.map(_snapshotObservation).toList();

  /// 已完成或失败的最近网络核心请求（按时间倒序，最新在前）。
  List<NetworkRequestRecord> get recentRequests =>
      List.unmodifiable(_recentRequests.reversed);

  /// 自启动/上次清空以来累计接收的响应字节数。
  int get totalReceivedBytes => _totalReceivedBytes;

  /// 仅清空连接监控页的历史记录，不影响源站故障判定状态。
  void clearRecentRequests() {
    if (_recentRequests.isEmpty && _totalReceivedBytes == 0) return;
    _recentRequests.clear();
    _totalReceivedBytes = 0;
    recentRequestsVersion.value++;
  }

  CoreRequestObservation begin(
    Uri uri, {
    String method = 'GET',
    String? traceId,
    int? requestId,
    String? requestTag,
    bool isSilent = false,
  }) {
    final obs = CoreRequestObservation._(
      uri.origin,
      uri.toString(),
      uri.host,
      uri.hasQuery ? '${uri.path}?${uri.query}' : uri.path,
      method.toUpperCase(),
      _generation,
      ++_sequence,
      _now(),
      traceId,
      requestId,
      requestTag,
      isSilent,
    );
    _inFlight[obs.sequence] = obs;
    recentRequestsVersion.value++;
    return obs;
  }

  NetworkHealthSnapshot? get problem {
    for (final state in _origins.values.toList().reversed) {
      if (state.failures > 0) return state.snapshot;
    }
    return null;
  }

  NetworkHealthSnapshot? forOrigin(Uri uri) => _origins[uri.origin]?.snapshot;

  void headers(
    CoreRequestObservation observation, {
    required int statusCode,
    String? protocol,
    int? connectMs,
    int? ttfbMs,
    int? connectionId,
    bool? reused,
    String? remoteAddr,
    bool viaProxy = false,
    String? proxyAddr,
  }) {
    if (observation._settled) return;
    observation
      ..statusCode = statusCode
      ..protocol = protocol
      ..connectMs = connectMs
      ..ttfbMs = ttfbMs
      ..connectionId = connectionId
      ..reused = reused
      ..remoteAddr = remoteAddr
      ..viaProxy = viaProxy
      ..proxyAddr = proxyAddr
      ..headersAtMs = observation.elapsed.elapsedMilliseconds;
    if (_inFlight.containsKey(observation.sequence)) {
      recentRequestsVersion.value++;
    }
    final state = _state(observation);
    if (state == null || state.failures > 0 || state.responded) return;
    state.responded = true;
    notifyListeners();
  }

  /// 仅累计核心交付的解压后字节，不逐块通知界面或记录日志。
  void received(CoreRequestObservation observation, int byteCount) {
    if (byteCount <= 0 || observation._settled) return;
    observation
      ..receivedBytes += byteCount
      ..receivedChunks += 1
      ..lastDataAtMs = observation.elapsed.elapsedMilliseconds;
  }

  /// 统一终态守卫：每个 [observation] 仅接受第一个终态（`completed`/`failed`/`discard` 互斥幂等）。
  bool _settle(CoreRequestObservation observation) {
    if (observation._settled) return false;
    observation._settled = true;
    final removed = _inFlight.remove(observation.sequence);
    if (removed != null) {
      _totalReceivedBytes += removed.receivedBytes;
    }
    return true;
  }

  /// 读完响应体才结束故障记录，避免慢响应体在每次拿到头时被误报恢复。
  void completed(CoreRequestObservation observation) {
    if (!_settle(observation)) return;
    _recordRequest(observation, failed: false);
    final state = _state(observation);
    if (state == null ||
        observation.sequence < state.lastFailureSequence ||
        observation.sequence < state.lastSuccessSequence) {
      return;
    }
    final changed = !state.responded || state.failures > 0;
    if (state.failures > 0) {
      _emit('transport_recovered', state, observation);
    }
    state
      ..lastSuccessSequence = observation.sequence
      ..responded = true
      ..failures = 0
      ..firstFailure = null;
    if (changed) notifyListeners();
  }

  /// 从在途表中移除已取消、被消费方放弃或静默超时的请求，不计入连通性故障或恢复。
  ///
  /// 幂等：每个观测仅接受第一个终态，若已由 [completed]、[failed] 或前一次 [discard] 结算则忽略。
  void discard(CoreRequestObservation observation) {
    if (!_settle(observation)) return;
    recentRequestsVersion.value++;
  }

  void failed(
    CoreRequestObservation observation, {
    required String kind,
    String? coreErrorKind,
    String? error,
  }) {
    if (!_settle(observation)) return;
    if (kind == 'cancelled') {
      recentRequestsVersion.value++;
      return;
    }
    final transport = observation.transportError;
    if (transport != null) {
      observation.remoteAddr ??= transport.remoteAddr;
      if (!observation.viaProxy && transport.viaProxy) {
        observation.viaProxy = true;
      }
      observation.proxyAddr ??= transport.proxyAddr;
      observation.connectionId ??= transport.connectionId;
      observation.protocol ??= transport.httpVersion;
      if (observation.reused == null && transport.connectionId != null) {
        observation.reused = transport.reused;
      }
    }
    observation
      ..coreErrorKind = coreErrorKind
      ..error = error == null ? null : LogPolicy.cleanText(error);
    _recordRequest(observation, failed: true, errorKind: coreErrorKind ?? kind);
    final state = _state(observation);
    if (state == null || observation.sequence < state.lastSuccessSequence) {
      return;
    }
    state.lastFailureSequence = observation.sequence > state.lastFailureSequence
        ? observation.sequence
        : state.lastFailureSequence;
    state.failures++;
    state.firstFailure ??= _now();
    state.lastKind = kind;
    state.phase = observation.statusCode == null
        ? 'before_response'
        : 'response_body';
    if (state.failures == 1) {
      _emit('transport_failure_started', state, observation);
    }
    notifyListeners();
  }

  NetworkRequestRecord _snapshotObservation(CoreRequestObservation observation) {
    return NetworkRequestRecord(
      id: observation.sequence,
      method: observation.method,
      url: observation.url,
      host: observation.host,
      path: observation.path.isEmpty ? '/' : observation.path,
      protocol: observation.protocol,
      statusCode: observation.statusCode,
      connectMs: observation.connectMs,
      ttfbMs: observation.ttfbMs,
      durationMs: observation.elapsed.elapsedMilliseconds,
      receivedBytes: observation.receivedBytes,
      connectionId: observation.connectionId,
      reused: observation.reused,
      remoteAddr: observation.remoteAddr,
      viaProxy: observation.viaProxy,
      proxyAddr: observation.proxyAddr,
      inFlight: true,
      failed: false,
      requestTag: observation.requestTag,
      startedAt: observation.startedAt,
      recordedAt: _now(),
    );
  }

  void _recordRequest(
    CoreRequestObservation observation, {
    required bool failed,
    String? errorKind,
  }) {
    if (_recentRequests.length >= maxRecentRequests) {
      _recentRequests.removeAt(0);
    }
    _recentRequests.add(
      NetworkRequestRecord(
        id: observation.sequence,
        method: observation.method,
        url: observation.url,
        host: observation.host,
        path: observation.path.isEmpty ? '/' : observation.path,
        protocol: observation.protocol,
        statusCode: observation.statusCode,
        connectMs: observation.connectMs,
        ttfbMs: observation.ttfbMs,
        durationMs: observation.elapsed.elapsedMilliseconds,
        receivedBytes: observation.receivedBytes,
        connectionId: observation.connectionId,
        reused: observation.reused,
        remoteAddr: observation.remoteAddr,
        viaProxy: observation.viaProxy,
        proxyAddr: observation.proxyAddr,
        inFlight: false,
        failed: failed,
        errorKind: errorKind,
        error: observation.error,
        requestTag: observation.requestTag,
        startedAt: observation.startedAt,
        recordedAt: _now(),
      ),
    );
    recentRequestsVersion.value++;
  }

  /// 旧网络的迟到响应不得改写当前结果；重置本身不等于网络恢复。
  void reset({required String reason}) {
    for (final state in _origins.values.where((s) => s.failures > 0)) {
      _emit('transport_observation_reset', state, null, reason: reason);
    }
    _generation++;
    final changed = _origins.isNotEmpty;
    _origins.clear();
    if (changed) notifyListeners();
  }

  _OriginHealth? _state(CoreRequestObservation observation) {
    if (observation.generation != _generation) return null;
    final existing = _origins.remove(observation.origin);
    if (existing == null && _origins.length >= maxOrigins) {
      final evicted = _origins.remove(_origins.keys.first)!;
      if (evicted.failures > 0) {
        _emit('transport_observation_reset', evicted, null, reason: 'capacity');
      }
    }
    final state = existing ?? _OriginHealth(observation.origin);
    _origins[observation.origin] = state;
    return state;
  }

  void _emit(
    String event,
    _OriginHealth state,
    CoreRequestObservation? observation, {
    String? reason,
  }) {
    final now = _now();
    _write({
      'timestamp': now.toIso8601String(),
      'level': event == 'transport_failure_started' ? 'warning' : 'info',
      'type': 'network',
      'event': event,
      'message': '$event ${state.origin}',
      'origin': state.origin,
      'failureCount': state.failures,
      'lastErrorKind': state.lastKind,
      'failurePhase': state.phase,
      'episodeMs': state.firstFailure == null
          ? 0
          : now
                .difference(state.firstFailure!)
                .inMilliseconds
                .clamp(0, 1 << 53),
      'reason': ?reason,
      if (observation != null) ...{
        'traceId': observation.traceId,
        'coreRequestId': observation.requestId,
        'requestTag': ?observation.requestTag,
        'isSilent': observation.isSilent,
        'requestMs': observation.elapsed.elapsedMilliseconds,
        'statusCode': observation.statusCode,
        'httpVersion': observation.protocol,
        'connectMs': observation.connectMs,
        'ttfbMs': observation.ttfbMs,
        'connectionId': ?observation.connectionId,
        'connReused': ?observation.reused,
        'remoteAddr': ?observation.remoteAddr,
        if (observation.viaProxy) 'viaProxy': true,
        'receivedBytes': observation.receivedBytes,
        'receivedChunks': observation.receivedChunks,
        // 宿主侧观测的间隔包含后台挂起和消费暂停，不等同于网络接收超时。
        if (observation.headersAtMs case final int headersAtMs)
          'bodyIdleMs':
              observation.elapsed.elapsedMilliseconds -
              (observation.lastDataAtMs ?? headersAtMs),
        'coreErrorKind': ?observation.coreErrorKind,
        'error': ?observation.error,
        ...?observation.transportError?.logFields,
      },
    });
  }
}

class CoreRequestObservation {
  CoreRequestObservation._(
    this.origin,
    this.url,
    this.host,
    this.path,
    this.method,
    this.generation,
    this.sequence,
    this.startedAt,
    this.traceId,
    this.requestId,
    this.requestTag,
    this.isSilent,
  );
  final String origin;
  final String url;
  final String host;
  final String path;
  final String method;
  final int generation, sequence;
  final DateTime startedAt;
  final String? traceId;
  final int? requestId;
  final String? requestTag;
  final bool isSilent;
  final Stopwatch elapsed = Stopwatch()..start();
  int? statusCode, connectMs, ttfbMs;
  int? connectionId, headersAtMs, lastDataAtMs;
  int receivedBytes = 0, receivedChunks = 0;
  bool? reused;
  bool viaProxy = false;
  String? protocol, coreErrorKind, error, remoteAddr, proxyAddr;
  NetCoreTransportError? transportError;
  bool _settled = false;
}

@immutable
class NetworkRequestRecord {
  const NetworkRequestRecord({
    required this.id,
    required this.method,
    required this.url,
    required this.host,
    required this.path,
    required this.durationMs,
    required this.receivedBytes,
    required this.inFlight,
    required this.failed,
    required this.startedAt,
    required this.recordedAt,
    this.protocol,
    this.statusCode,
    this.connectMs,
    this.ttfbMs,
    this.connectionId,
    this.reused,
    this.remoteAddr,
    this.viaProxy = false,
    this.proxyAddr,
    this.errorKind,
    this.error,
    this.requestTag,
  });

  final int id;
  final String method;
  final String url;
  final String host;
  final String path;
  final String? protocol;
  final int? statusCode;
  final int? connectMs;
  final int? ttfbMs;
  final int durationMs;
  final int receivedBytes;
  final int? connectionId;
  final bool? reused;
  final String? remoteAddr;
  final bool viaProxy;
  final String? proxyAddr;
  final bool inFlight;
  final bool failed;
  final String? errorKind;
  final String? error;
  final String? requestTag;
  final DateTime startedAt;
  final DateTime recordedAt;

  /// 判断形如 `IP:Port` 或 `[IPv6]:Port` 的地址所属协议族。
  static String ipFamilyOf(String address) {
    if (address.startsWith('[')) return 'IPv6';
    final firstColon = address.indexOf(':');
    final lastColon = address.lastIndexOf(':');
    return firstColon != lastColon ? 'IPv6' : 'IPv4';
  }

  /// 列表行使用的轻量协议族/出口标识（`IPv6` / `IPv4` / `代理`）。
  String? get addressFamilyLabel {
    if (viaProxy) return '代理';
    final addr = remoteAddr;
    if (addr == null || addr.isEmpty) return null;
    return ipFamilyOf(addr);
  }

  /// 详情弹窗展示的完整远端/代理地址。
  String? get remoteDisplay {
    final addr = remoteAddr;
    final proxy = proxyAddr;
    if (viaProxy) {
      if (proxy != null && proxy.isNotEmpty && addr != null && addr.isNotEmpty) {
        return '经代理 $proxy → $addr (${ipFamilyOf(addr)})';
      }
      if (proxy != null && proxy.isNotEmpty) {
        return '经代理 $proxy';
      }
      if (addr != null && addr.isNotEmpty) {
        return '经代理 → $addr (${ipFamilyOf(addr)})';
      }
      return '经代理';
    }
    if (addr == null || addr.isEmpty) return null;
    return '$addr (${ipFamilyOf(addr)})';
  }
}

@immutable
class NetworkHealthSnapshot {
  const NetworkHealthSnapshot({
    required this.origin,
    required this.responded,
    required this.failures,
  });
  final String origin;
  final bool responded;
  final int failures;
  String get host => Uri.parse(origin).host;
}

class _OriginHealth {
  _OriginHealth(this.origin);
  final String origin;
  bool responded = false;
  int lastSuccessSequence = 0, lastFailureSequence = 0, failures = 0;
  DateTime? firstFailure;
  String? lastKind, phase;
  NetworkHealthSnapshot get snapshot => NetworkHealthSnapshot(
    origin: origin,
    responded: responded,
    failures: failures,
  );
}
