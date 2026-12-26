import '../../native/network_status_bridge.dart';
import '../fingerprint/h3_calibration_status.dart';

/// 日志使用的只读快照；读取失败保留未知，不回退到业务状态缓存。
class NetCoreDiagnosticSnapshot {
  const NetCoreDiagnosticSnapshot._(
    this.readStatus, {
    this._running,
    this._systemProxy,
    this._mode,
    this._source,
    this._preset,
    this._template,
    this._requests,
    this._calibration,
  });

  const NetCoreDiagnosticSnapshot.failed() : this._('status_read_failed');
  const NetCoreDiagnosticSnapshot.unavailable() : this._('status_unavailable');
  const NetCoreDiagnosticSnapshot.invalid() : this._('status_invalid');

  final String readStatus;
  final bool? _running;
  final bool? _systemProxy;
  final String? _mode;
  final String? _source;
  final String? _preset;
  final Map<String, dynamic>? _template;
  final NativeRequestMetrics? _requests;
  final H3CalibrationStatus? _calibration;

  factory NetCoreDiagnosticSnapshot.fromNative(
    NativeActiveNetworkDiagnostics? active,
  ) {
    if (active == null) {
      return const NetCoreDiagnosticSnapshot._('live', running: false);
    }
    final h3 = active.template.h3;
    final Map<String, dynamic> template;
    try {
      template = active.template.toFields();
    } on FormatException {
      return const NetCoreDiagnosticSnapshot.invalid();
    } on TypeError {
      return const NetCoreDiagnosticSnapshot.invalid();
    }
    // 固定字段由桥接传输，仍需防止扩展详情意外带入采样 UA 或调试证书。
    template.remove('user_agent');
    (template['h3'] as Map<String, dynamic>).remove('probe_ca_pem');
    return NetCoreDiagnosticSnapshot._(
      'live',
      running: true,
      systemProxy: active.systemProxy,
      mode: active.templateMode,
      source: active.templateSource,
      preset: active.templatePreset,
      template: template,
      requests: active.requestMetrics,
      calibration: H3CalibrationStatus.fromFields(
        sampled: h3.enabledForTemplate,
        reason: h3.error ?? h3.reason,
      ),
    );
  }

  Map<String, dynamic> toLogFields({required bool appProxyEnabled}) {
    final systemProxy = _systemProxy;
    final h3 = _calibration ?? H3CalibrationStatus.fromJson(null);
    return {
      'coreStatusRead': readStatus,
      'coreRunning': _running,
      'coreRequestMetrics': _requests?.toFields(),
      'proxyEnabled': appProxyEnabled,
      'systemProxyEnabled': systemProxy,
      'effectiveProxyEnabled': appProxyEnabled ? true : systemProxy,
      'proxySource': appProxyEnabled
          ? 'app'
          : switch (systemProxy) {
              true => 'system',
              false => 'direct',
              null => 'unknown',
            },
      'templateMode': _mode,
      'templateSource': _source,
      'templatePreset': _preset,
      'templateDiagnostics': _template,
      'h3CalibrationState': h3.state.name,
      'h3CalibrationReason': h3.reason,
    };
  }
}
