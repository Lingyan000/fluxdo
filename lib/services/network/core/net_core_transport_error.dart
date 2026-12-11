import 'package:dio/dio.dart';

/// 核心通过 FFI 提供的传输故障；旧核心缺少结构化字段时仍保留分类和文本。
class NetCoreTransportError {
  NetCoreTransportError({
    required this.kind,
    required this.message,
    this.connectionId,
    this.httpVersion,
    this.reused,
    this.connectionEvicted,
    this.remoteAddr,
    this.viaProxy = false,
    this.proxyAddr,
    this.http2Kind,
    this.http2ReasonCode,
    this.http2Reason,
    this.http2Initiator,
    this.http2StreamId,
    this.http2LastStreamId,
  });

  factory NetCoreTransportError.fromJson(Map<String, dynamic> json) {
    final transport = json['transport'];
    final details = transport is Map ? transport : const {};
    final h2 = details['http2'];
    final http2 = h2 is Map ? h2 : const {};
    final rawConnId = details['connection_id'];
    final rawHttpVersion = details['http_version'];
    final rawRemoteAddr = details['remote_addr'];
    final rawProxyAddr = details['proxy_addr'];
    return NetCoreTransportError(
      kind: json['kind'] is String ? json['kind'] as String : 'unknown',
      message: json['message'] is String ? json['message'] as String : '',
      connectionId: rawConnId is int && rawConnId > 0 ? rawConnId : null,
      httpVersion: rawHttpVersion is String && rawHttpVersion.isNotEmpty
          ? rawHttpVersion
          : null,
      reused: details['reused'] is bool ? details['reused'] as bool : null,
      connectionEvicted: details['connection_evicted'] is bool
          ? details['connection_evicted'] as bool
          : null,
      remoteAddr: rawRemoteAddr is String && rawRemoteAddr.isNotEmpty
          ? rawRemoteAddr
          : null,
      viaProxy: details['via_proxy'] == true,
      proxyAddr: rawProxyAddr is String && rawProxyAddr.isNotEmpty
          ? rawProxyAddr
          : null,
      http2Kind: http2['kind'] is String ? http2['kind'] as String : null,
      http2ReasonCode: http2['reason_code'] is int
          ? http2['reason_code'] as int
          : null,
      http2Reason: http2['reason'] is String ? http2['reason'] as String : null,
      http2Initiator: http2['initiator'] is String
          ? http2['initiator'] as String
          : null,
      http2StreamId: http2['stream_id'] is int
          ? http2['stream_id'] as int
          : null,
      http2LastStreamId: http2['last_stream_id'] is int
          ? http2['last_stream_id'] as int
          : null,
    );
  }

  final String kind, message;
  final int? connectionId;
  final String? httpVersion;
  final bool? reused, connectionEvicted;
  final String? remoteAddr, proxyAddr;
  final bool viaProxy;
  final String? http2Kind, http2Reason, http2Initiator;
  final int? http2ReasonCode;
  final int? http2StreamId, http2LastStreamId;

  /// 单条 HTTP/2 流被重置且底层连接仍健康可用（核心未将其驱逐出池）。
  bool get isHealthyStreamOnlyReset =>
      (kind == 'h2_reset' || http2Kind == 'rst_stream') &&
      connectionEvicted == false;

  /// h2 的远端 CANCEL 仍是传输失败，只有宿主主动取消才映射为 cancel。
  DioException toDioException(RequestOptions options) => switch (kind) {
    'timeout' => DioException.connectionTimeout(
      timeout: options.connectTimeout ?? Duration.zero,
      requestOptions: options,
      error: this,
    ),
    'send_timeout' => DioException.sendTimeout(
      timeout: options.sendTimeout ?? Duration.zero,
      requestOptions: options,
    ),
    'receive_timeout' => DioException.receiveTimeout(
      timeout: options.receiveTimeout ?? Duration.zero,
      requestOptions: options,
      error: this,
    ),
    'cancelled' => DioException.requestCancelled(
      requestOptions: options,
      reason: message,
    ),
    'certificate' => DioException.badCertificate(
      requestOptions: options,
      error: this,
    ),
    _ => DioException.connectionError(
      requestOptions: options,
      reason: message,
      error: this,
    ),
  };

  Map<String, dynamic> get logFields => {
    'connectionId': ?connectionId,
    'httpVersion': ?httpVersion,
    'connReused': ?reused,
    'connectionEvicted': ?connectionEvicted,
    'remoteAddr': ?remoteAddr,
    if (viaProxy) 'viaProxy': true,
    'h2ErrorKind': ?http2Kind,
    'h2ReasonCode': ?http2ReasonCode,
    'h2Reason': ?http2Reason,
    'h2Initiator': ?http2Initiator,
    'h2StreamId': ?http2StreamId,
    'h2LastStreamId': ?http2LastStreamId,
  };

  @override
  String toString() => message;
}
