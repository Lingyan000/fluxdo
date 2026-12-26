import 'dart:collection';
import 'dart:convert';

import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart'
    show ExternalLibrary;

import 'fluxdo_core_library.dart';
import 'generated/fluxdo_ffi.g.dart';
import 'generated/frb/api.dart' as api;
import 'generated/frb/frb_generated.dart';
import 'generated/frb/runtime_symbols.g.dart';

/// 每个控制 isolate 只初始化一次，使用已经选定的 C 核心。iOS 和 macOS 宿主
/// 持有的进程映像不能通过猜测路径重新加载。
interface class NetworkStatusBridge {
  NetworkStatusBridge._();

  static Future<NetworkStatusBridge> open(FluxdoCoreImage image) async {
    final path = image.path;
    final external = path == null
        ? ExternalLibrary.process(iKnowHowToUseIt: true)
        : ExternalLibrary.open(path);
    final library = external.ffiDynamicLibrary;
    final original = image.bindings;
    final other = FluxdoFfi(library);
    if (original.addresses.fluxdo_net_init.address !=
        other.addresses.fluxdo_net_init.address) {
      throw StateError('FRB 和 C ABI 加载了不同的原生核心');
    }
    // 分发、内存释放等入口按需解析，必须在发起第一笔调用前一并确认。
    for (final name in frbRuntimeExports) {
      if (!library.providesSymbol(name)) {
        throw StateError('网络核心缺少 FRB 运行时符号 $name');
      }
    }
    // 生成器版本或接口哈希不一致时，必须在启动网络核心前报错。
    await RustLib.init(externalLibrary: external);
    return NetworkStatusBridge._();
  }

  NetworkStatusSnapshot read() => api.readNetworkStatus();

  /// 解码指定启动结果，不依赖最近一次启动，也不会触发核心状态查询。
  NetCoreStartFailure? readStartFailure(int code) =>
      api.readNetworkStartFailure(code: code);

  int? readRouteKey() => api.readNetworkRouteKey();

  NativeNetworkDiagnostics readDiagnostics() => api.readNetworkDiagnostics();

  NativeDnsCacheSnapshot readDnsCache({required bool includeRecords}) =>
      api.readDnsCache(includeRecords: includeRecords);

  NativeEdgeSelectStatus readEdgeSelectStatus() => api.readEdgeSelectStatus();

  void dispose() => RustLib.dispose();
}

typedef NativeDnsCacheSnapshot = api.DnsCacheSnapshot;
typedef NativeEdgeSelectStatus = api.EdgeSelectStatus;
typedef NetCoreStartFailure = api.NetworkStartFailure;
typedef NetCoreStartFailureKind = api.NetworkStartFailureKind;
typedef NetCoreStartStage = api.NetworkStartStage;

typedef NetworkStatusSnapshot = api.NetworkStatus;
typedef NativeNetworkDiagnostics = api.NetworkDiagnostics;
typedef NativeActiveNetworkDiagnostics = api.ActiveNetworkDiagnostics;
typedef NativeRequestMetrics = api.RequestMetrics;

extension RequestMetricFields on api.RequestMetrics {
  /// 仅记录当前请求批次的汇总值，排队字节与预算分开统计。
  Map<String, int> toFields() => {
    'inFlight': inFlight,
    'cancelled': cancelled,
    'queuedUploadBytes': queuedUploadBytes,
    'peakQueuedUploadBytes': peakQueuedUploadBytes,
    'uploadWouldBlock': uploadWouldBlock,
    'pendingResponseBytes': pendingResponseBytes,
    'peakPendingResponseBytes': peakPendingResponseBytes,
    'pendingResponseBudgetBytes': pendingResponseBudgetBytes,
    'responseBudgetWaiters': responseBudgetWaiters,
    'responseBudgetWaits': responseBudgetWaits,
    'responseBudgetWaitMicros': responseBudgetWaitMicros,
  };
}

Map<String, dynamic> _decodeFields(String json) =>
    jsonDecode(json) as Map<String, dynamic>;

extension on api.H3Diagnostics {
  Map<String, dynamic> _writeFields(Map<String, dynamic> fields) => fields
    ..['enabled_for_template'] = enabledForTemplate
    ..['epoch'] = epoch
    ..['observations'] = observations
    ..['error'] = error
    ..['reason'] = reason;
}

extension TemplateDiagnosticFields on api.TemplateDiagnostics {
  /// 日志导出在控制 isolate 内完整展开，返回可独立脱敏的对象。
  Map<String, dynamic> toFields() {
    final probe = h3._writeFields(_decodeFields(h3.detailsJson));
    return _writeFields(_decodeFields(detailsJson), probe);
  }

  Map<String, dynamic> _writeFields(
    Map<String, dynamic> fields,
    Map<String, dynamic> probe,
  ) => fields
    ..['ready'] = ready
    ..['source'] = source
    ..['preset'] = preset
    ..['tls_permute_extensions'] = tlsPermuteExtensions
    ..['fetch_headers_sampled'] = fetchHeadersSampled
    ..['tls_observations'] = tlsObservations
    ..['needs_revalidation'] = needsRevalidation
    ..['cache_state'] = cacheState
    ..['cache_revision'] = cacheRevision
    ..['runtime_identity'] = runtimeIdentity
    ..['fetch_h2_priority_sampled'] = fetchH2PrioritySampled
    ..['system_proxy'] = systemProxy
    ..['h3'] = probe;
}

extension StatusTemplateFields on api.ActiveNetworkStatus {
  /// 只携带本次查询的值，跨 isolate 后展开或核心关停后读取都不再访问原生库。
  Map<String, dynamic> statusTemplateFields() =>
      _TemplateFields(diagnostics.template, sampledUserAgent);
}

/// 固定字段来自生成的类型，值为 null 时也必须覆盖同名扩展。仅在查询未知键
/// 或枚举键时解析本层 JSON，模板和 H3 不互相触发解析。
abstract class _StatusFields extends UnmodifiableMapBase<String, dynamic> {
  String get _json;
  Map<String, dynamic> _fixedFields();

  late final _fixed = _fixedFields();
  late final _extensions = _decodeFields(_json);

  @override
  dynamic operator [](Object? key) =>
      _fixed.containsKey(key) ? _fixed[key] : _extensions[key];

  @override
  bool containsKey(Object? key) =>
      _fixed.containsKey(key) || _extensions.containsKey(key);

  // 只在枚举时合并键，沿用原来的顺序，重名的固定字段只出现一次。
  @override
  late final Iterable<String> keys = (_extensions..addAll(_fixed)).keys;
}

final class _TemplateFields extends _StatusFields {
  _TemplateFields(this.template, this.sampledUserAgent);

  final api.TemplateDiagnostics template;
  final String? sampledUserAgent;

  @override
  String get _json => template.detailsJson;

  @override
  Map<String, dynamic> _fixedFields() =>
      template._writeFields({}, _H3Fields(template.h3))
        ..['user_agent'] = sampledUserAgent;
}

final class _H3Fields extends _StatusFields {
  _H3Fields(this.probe);

  final api.H3Diagnostics probe;

  @override
  String get _json => probe.detailsJson;

  @override
  Map<String, dynamic> _fixedFields() => probe._writeFields({});
}
