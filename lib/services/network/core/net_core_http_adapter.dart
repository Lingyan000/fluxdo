import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:fluxdo_plugin_runtime/fluxdo_plugin_runtime.dart';

import '../../native/network_event_port.dart';
import '../../native/network_upload.dart';
import '../../network_logger.dart';
import '../../log/log_policy.dart';
import 'net_core_bindings.dart';
import 'net_core_transport_error.dart';
import '../cookie/csrf_session_trace.dart';
import '../flux_request_spec.dart';
import 'network_health_monitor.dart';
import 'core_request_log_context.dart';

/// [Response.extra] 里网络核心附带的连接信息：
/// `reused` / `tlsResumed` / `connectMs` / `ttfbMs`。
const String netCoreConnectionExtraKey = 'netCoreConnection';

/// 把 dio 的请求交给网络核心，响应经事件回调流式回传。
///
/// 相比旧的本地网关少一跳回环 socket，也不再需要系统网络栈：
/// 核心按 WebView 的指纹直接出站。
class NetCoreHttpAdapter implements HttpClientAdapter {
  NetCoreHttpAdapter({
    NetCoreBindings? bindings,
    @visibleForTesting NetworkHealthMonitor? healthMonitor,
    this.pinnedOnly = false,
    this.pluginRequests = false,
  }) : assert(!pinnedOnly || !pluginRequests),
       _bindings = bindings ?? NetCoreBindings.instance,
       _healthMonitor = healthMonitor ?? NetworkHealthMonitor.instance;

  final NetCoreBindings _bindings;
  final NetworkHealthMonitor _healthMonitor;
  final bool pinnedOnly;
  final bool pluginRequests;

  /// 在途请求：核心的事件按 id 投递到这里。
  static final Map<int, _PendingRequest> _pending = {};
  static NetworkEventPort? _eventHost;

  // 核心队列按块计数（8 块），宿主限制块大小，避免单块大数据放大原生缓冲。
  static const _uploadChunkSize = NetworkUploadWriter.maxChunkBytes;

  final Set<int> _ownedRequests = {};
  bool _closed = false;

  /// 每个 isolate 注册一次独立消息端口，宿主号随请求提交。
  static int _ensureEventPort(NetCoreBindings bindings) =>
      (_eventHost ??= bindings.registerEventHost(_onEvent)).id;

  /// 关闭端口时允许丢弃尚未处理的消息，原生宿主统一回收未确认的许可。
  static void releaseEventHost() {
    final host = _eventHost;
    if (host == null) return;
    _eventHost = null;
    final pending = _pending.values.toList();
    try {
      host.close();
    } finally {
      for (final request in pending) {
        request.onError('{"kind":"cancelled","message":"事件宿主已释放"}');
      }
    }
  }

  @visibleForTesting
  static void dispatchHeadForTest(int id, String json) {
    _pending[id]?.onHead(json);
  }

  @visibleForTesting
  static void dispatchDoneForTest(int id) {
    _pending[id]?.onDone();
  }

  @visibleForTesting
  static void dispatchErrorForTest(int id, String json) {
    _pending[id]?.onError(json);
  }

  static void _onEvent(int id, NetCoreEventKind kind, Uint8List bytes) {
    final pending = _pending[id];
    if (pending == null) return;
    pending.zone.run(() {
      try {
        switch (kind) {
          case NetCoreEventKind.head:
            pending.onHead(utf8.decode(bytes));
          case NetCoreEventKind.data:
            pending.onData(bytes);
          case NetCoreEventKind.done:
            pending.onDone();
          case NetCoreEventKind.error:
            pending.onError(utf8.decode(bytes));
          case NetCoreEventKind.writable:
            pending.onWritable();
        }
      } catch (_) {
        // 解码失败也必须终止请求，否则原生侧可能永远等不到响应体订阅。
        pending.invalidEvent();
      }
    });
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    options.extra.remove(FluxRequestKeys.attemptConnectionId);
    if (_closed) {
      throw StateError(
        "Can't establish connection after the adapter was closed.",
      );
    }
    if (!_bindings.isAvailable) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: _bindings.lastInitError ?? '网络核心不可用',
      );
    }
    final hostId = _ensureEventPort(_bindings);

    options.extra.putIfAbsent('traceId', LogPolicy.newTraceId);
    options.extra.putIfAbsent('attemptId', LogPolicy.newTraceId);
    final trace = pinnedOnly || pluginRequests
        ? null
        : CsrfSessionTrace.captureDispatch(options);
    if (trace != null) {
      trace['sentBodyBytes'] = 0;
      trace['sentBodyChunks'] = 0;
      trace['sentBodyComplete'] = requestStream == null;
      trace['bodyCountStage'] = 'core-input';
    }
    final meta = jsonEncode({
      'host_id': hostId,
      'method': options.method.toUpperCase(),
      if (pinnedOnly || pluginRequests)
        'pinned_addresses': options.extra['pinnedAddresses'],
      'url': options.uri.toString(),
      'headers': _headerPairs(options.headers),
      'has_body': requestStream != null,
      'defer_response_body': true,
      // 超时在核心里分段计：建连只算建连，接收只算等响应与块间间隔
      'connect_timeout_ms': ?options.connectTimeout?.inMilliseconds,
      'receive_timeout_ms': ?options.receiveTimeout?.inMilliseconds,
      'send_timeout_ms': ?options.sendTimeout?.inMilliseconds,
      if (options.spec.preferFreshConnection) 'fresh_connection': true,
      if (options.spec.avoidConnectionId != null)
        'avoid_connection_id': options.spec.avoidConnectionId,
    });
    final id = pluginRequests
        ? _bindings.pluginRequestStart(meta)
        : pinnedOnly
        ? _bindings.pinnedRequestStart(meta)
        : _bindings.requestStart(meta);
    options.extra['coreRequestId'] = id;
    if (id == 0) {
      throw DioException.connectionError(
        requestOptions: options,
        reason: '网络核心未就绪',
      );
    }

    CoreRequestLogContext.instance.register(id, {
      ...?PluginExecutionContext.current?.fields,
      'traceId': options.extra['traceId'].toString(),
      'attemptId': options.extra['attemptId'].toString(),
    });

    final pending = _PendingRequest(
      options,
      healthMonitor: _healthMonitor,
      onPause: () => _bindings.requestPause(id),
      onResume: () => _bindings.requestResume(id),
      // 消费方不要响应体了：连同上游请求一起中止，放掉连接上的流
      onAbandon: () => _bindings.requestCancel(id),
      onFinished: () {
        CoreRequestLogContext.instance.complete(id);
        _pending.remove(id);
        _ownedRequests.remove(id);
      },
    );
    _pending[id] = pending;
    _ownedRequests.add(id);

    // 取消贯通到核心：连接与上游请求一起中止
    cancelFuture?.whenComplete(() {
      _pending[id]?.cancelUpstream();
    });

    if (requestStream != null) {
      unawaited(_pumpRequestBody(id, requestStream, pending, trace));
    }
    return pending.head;
  }

  /// 核心写满时暂停在当前分块，等可写事件后重试同一段字节。
  Future<void> _pumpRequestBody(
    int id,
    Stream<Uint8List> stream,
    _PendingRequest pending,
    Map<String, dynamic>? trace,
  ) async {
    final options = pending.options;
    final iterator = StreamIterator(stream);
    // cancel 会使尚未完成的 moveNext 返回 false，不用等源流再发出数据。
    unawaited(
      pending.uploadStopped.then((_) async {
        try {
          await iterator.cancel();
        } catch (e) {
          NetworkLogger.log('[Core] 上传数据源取消失败: $e', level: 'warning');
        }
      }),
    );
    try {
      while (await iterator.moveNext()) {
        if (pending.isUploadStopped) return;
        final chunk = iterator.current;
        for (
          var offset = 0;
          offset < chunk.length;
          offset += _uploadChunkSize
        ) {
          final length = (chunk.length - offset).clamp(0, _uploadChunkSize);
          while (true) {
            if (pending.isUploadStopped) return;
            final result = _bindings.requestWrite(id, chunk, offset, length);
            if (result == 0) {
              if (trace != null) {
                trace['sentBodyBytes'] =
                    (trace['sentBodyBytes'] as int? ?? 0) + length;
                trace['sentBodyChunks'] =
                    (trace['sentBodyChunks'] as int? ?? 0) + 1;
              }
              break;
            }
            if (result != NetCoreBindings.writeWouldBlock) return;
            final watch = _bindings.requestWatchWritable(id);
            if (!await pending.waitForWritable(watch)) return;
          }
        }
      }
      if (!pending.isUploadStopped) {
        _bindings.requestFinish(id);
        if (trace != null) trace['sentBodyComplete'] = true;
      }
    } catch (e) {
      NetworkLogger.log(
        '[Core] 请求体写入失败 ${options.method} ${options.uri.path}: $e',
        level: 'warning',
      );
      pending.cancelUpstream();
    } finally {
      // 提前拒绝时不伪造上传 EOF：Content-Length 未写满会使 HTTP/1 关闭连接，
      // 连带丢失正在读取的错误响应。写入端由核心请求终态统一释放。
      pending.stopUpload();
    }
  }

  static List<List<String>> _headerPairs(Map<String, dynamic> headers) {
    final pairs = <List<String>>[];
    headers.forEach((name, value) {
      if (value == null) return;
      if (value is Iterable) {
        for (final item in value) {
          if (item != null) pairs.add([name, item.toString()]);
        }
      } else {
        pairs.add([name, value.toString()]);
      }
    });
    return pairs;
  }

  @override
  void close({bool force = false}) {
    _closed = true;
    if (!force) return;
    for (final id in _ownedRequests.toList()) {
      _pending[id]?.cancelUpstream();
    }
  }
}

/// 一个在途请求的 Dart 侧状态：把事件序列拼成 dio 的 [ResponseBody]。
class _PendingRequest {
  _PendingRequest(
    this.options, {
    required this.healthMonitor,
    required VoidCallback onPause,
    required VoidCallback onResume,
    required this.onAbandon,
    required this.onFinished,
  }) {
    observation = healthMonitor.begin(
      options.uri,
      method: options.method,
      traceId: options.extra['traceId']?.toString(),
      requestId: options.extra['coreRequestId'] as int?,
      requestTag: options.spec.requestTag,
      isSilent: options.spec.isSilent,
    );
    // 订阅、暂停、恢复转给核心；异步回调在途的数据另由 Rust 字节预算约束。
    _body = StreamController<Uint8List>(
      onListen: onResume,
      onPause: onPause,
      onResume: onResume,
      onCancel: abandon,
    );
  }

  final RequestOptions options;
  final NetworkHealthMonitor healthMonitor;
  final Zone zone = Zone.current;
  late final CoreRequestObservation observation;

  /// 终态（完成、出错、被放弃）时调用一次，用于移出在途表。
  final VoidCallback onFinished;
  final VoidCallback onAbandon;
  final Completer<ResponseBody> _head = Completer<ResponseBody>();
  final Completer<void> _uploadStopped = Completer<void>();
  NetworkUploadGate? _uploadGate;
  late final StreamController<Uint8List> _body;
  bool _bodyCancelled = false;
  bool _finished = false;
  bool _released = false;
  bool _cancelSent = false;

  Future<ResponseBody> get head => _head.future;

  bool get isDone => _finished || _bodyCancelled;
  bool get isUploadStopped => _uploadStopped.isCompleted;
  Future<void> get uploadStopped => _uploadStopped.future;

  Future<bool> waitForWritable(int watch) =>
      (_uploadGate ??= NetworkUploadGate()).wait(watch);

  void onWritable() => _uploadGate?.writable();

  void stopUpload() {
    _uploadGate?.stop();
    if (!_uploadStopped.isCompleted) _uploadStopped.complete();
  }

  void cancelUpstream() {
    if (_cancelSent || _finished) return;
    _cancelSent = true;
    stopUpload();
    onAbandon();
  }

  void invalidEvent() {
    if (isDone) return;
    try {
      cancelUpstream();
    } finally {
      onError('{"kind":"internal","message":"原生响应事件无效"}');
    }
  }

  void abandon() {
    if (_bodyCancelled || _finished) return;
    _bodyCancelled = true;
    try {
      cancelUpstream();
    } finally {
      _finish();
      if (!_body.isClosed) unawaited(_body.close());
    }
  }

  /// 只在终态事件里移出在途表，不挂在 StreamController.done 上——
  /// 响应头前就出错时流不会被订阅，done 永远不完成。
  void _finish() {
    if (_released) return;
    _released = true;
    stopUpload();
    // 兜底移出监控在途表：若 onDone / onError 已先调用 completed / failed / discard，
    // 这里为 O(1) 幂等空操作；abandon() 等未走 completed / failed 的路径由此确保不泄漏。
    healthMonitor.discard(observation);
    onFinished();
  }

  void onHead(String json) {
    if (_head.isCompleted) return;
    final decoded = jsonDecode(json) as Map<String, dynamic>;
    final connectionId = decoded['connection_id'];
    if (connectionId is int && connectionId > 0) {
      options.extra[FluxRequestKeys.attemptConnectionId] = connectionId;
    }
    final remoteAddr = decoded['remote_addr'] is String
        ? decoded['remote_addr'] as String
        : null;
    final viaProxy = decoded['via_proxy'] == true;
    final proxyAddr = decoded['proxy_addr'] is String
        ? decoded['proxy_addr'] as String
        : null;
    healthMonitor.headers(
      observation,
      statusCode: decoded['status'] as int,
      protocol: decoded['http_version'] as String?,
      connectMs: decoded['connect_ms'] as int?,
      ttfbMs: decoded['ttfb_ms'] as int?,
      connectionId: connectionId as int?,
      reused: decoded['reused'] as bool?,
      remoteAddr: remoteAddr,
      viaProxy: viaProxy,
      proxyAddr: proxyAddr,
    );
    if ((decoded['status'] as int) >= 400) stopUpload();
    final trace = options.extra[CsrfSessionTrace.extraKey];
    if (trace is Map && decoded['request_trace'] is Map) {
      trace['corePreparedRequest'] = decoded['request_trace'];
    }
    final headers = <String, List<String>>{};
    for (final pair in (decoded['headers'] as List<dynamic>? ?? [])) {
      final entry = (pair as List<dynamic>).cast<String>();
      headers.putIfAbsent(entry[0].toLowerCase(), () => []).add(entry[1]);
    }
    final body = ResponseBody(
      _body.stream,
      decoded['status'] as int,
      headers: headers,
      isRedirect: false,
      statusMessage: null,
      onClose: abandon,
    );
    // 连接信息随 Response.extra 透出，请求日志据此记录协议、是否复用与耗时
    final httpVersion = decoded['http_version'] as String?;
    if (httpVersion != null) {
      body.extra[HttpClientAdapter.extraKeyHttpVersion] = httpVersion;
    }
    body.extra[netCoreConnectionExtraKey] = {
      'connectionId': decoded['connection_id'],
      'reused': decoded['reused'],
      'tlsResumed': decoded['tls_resumed'],
      'echApplied': decoded['ech_applied'],
      'echAccepted': decoded['ech_accepted'],
      'connectMs': decoded['connect_ms'],
      'ttfbMs': decoded['ttfb_ms'],
      'remoteAddr': ?remoteAddr,
      if (viaProxy) 'viaProxy': true,
      'proxyAddr': ?proxyAddr,
    };
    _head.complete(body);
  }

  void onData(Uint8List chunk) {
    if (isDone || _body.isClosed) return;
    if (!_head.isCompleted) return invalidEvent();
    healthMonitor.received(observation, chunk.length);
    _body.add(chunk);
  }

  void onDone() {
    if (_finished) return;
    if (!_head.isCompleted) return invalidEvent();
    _finished = true;
    healthMonitor.completed(observation);
    _finish();
    if (!_body.isClosed) _body.close();
  }

  void onError(String json) {
    if (_finished) return;
    _finished = true;
    final error = _toDioException(json);
    // 用户取消和长轮询的正常等待截止不作为连通性故障，但必须从在途表移出避免泄漏。
    if (error.type != DioExceptionType.cancel &&
        !(options.spec.isSilent &&
            error.type == DioExceptionType.receiveTimeout)) {
      healthMonitor.failed(
        observation,
        kind: error.type.name,
        coreErrorKind: observation.coreErrorKind,
        error: error.error?.toString() ?? error.message,
      );
    } else {
      healthMonitor.discard(observation);
    }
    _finish();
    if (!_head.isCompleted) {
      _head.completeError(error);
      // 头都没拿到，响应体流不会被订阅，直接关掉避免悬挂
      if (!_body.isClosed) _body.close();
      return;
    }
    if (!_body.isClosed) {
      _body
        ..addError(error)
        ..close();
    }
  }

  /// 核心的错误分类 → dio 异常类型，不靠解析错误文本。
  DioException _toDioException(String json) {
    var details = NetCoreTransportError(kind: 'unknown', message: json);
    try {
      final decoded = jsonDecode(json) as Map<String, dynamic>;
      details = NetCoreTransportError.fromJson(decoded);
    } catch (_) {
      // 载荷不是预期 JSON 时按未知错误处理，保留原文便于排查
    }
    observation
      ..coreErrorKind = details.kind
      ..transportError = details;
    return details.toDioException(options);
  }
}
