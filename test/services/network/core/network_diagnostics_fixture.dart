import 'package:fluxdo/services/native/generated/frb/api.dart' as api;

const sampleRequestMetrics = api.RequestMetrics(
  inFlight: 3,
  cancelled: 1 << 34,
  queuedUploadBytes: 128,
  peakQueuedUploadBytes: 8192,
  uploadWouldBlock: 7,
  pendingResponseBytes: 1025,
  peakPendingResponseBytes: 65536,
  pendingResponseBudgetBytes: 4096,
  responseBudgetWaiters: 1,
  responseBudgetWaits: 19,
  responseBudgetWaitMicros: 1 << 38,
);

/// 构造与控制 isolate 收到的同类型快照，只对动态协议详情使用 JSON。
api.ActiveNetworkDiagnostics activeDiagnostics({
  bool systemProxy = false,
  bool sampled = false,
  String? source,
  String? preset,
  String details = '{}',
  String h3Details = '{}',
}) => api.ActiveNetworkDiagnostics(
  requestMetrics: sampleRequestMetrics,
  systemProxy: systemProxy,
  templateMode: 'auto',
  templateSource: source,
  templatePreset: preset,
  template: api.TemplateDiagnostics(
    ready: true,
    fetchHeadersSampled: true,
    tlsObservations: 1,
    needsRevalidation: false,
    cacheState: 'runtime_changed',
    cacheRevision: 'test',
    fetchH2PrioritySampled: true,
    systemProxy: systemProxy,
    detailsJson: details,
    h3: api.H3Diagnostics(
      enabledForTemplate: sampled,
      epoch: 1,
      observations: 1,
      reason: sampled ? 'sampled_quic_h3_profile' : 'not_calibrated',
      detailsJson: h3Details,
    ),
  ),
);
