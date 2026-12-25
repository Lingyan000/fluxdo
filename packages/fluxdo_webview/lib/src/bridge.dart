part of '../fluxdo_webview.dart';

final _random = math.Random.secure();
String _token() =>
    base64UrlEncode(List.generate(18, (_) => _random.nextInt(256)));

class _Bridge {
  _Bridge(this.controller);
  final WebViewController controller;
  final _proof = _token();
  final handlers = <String, JavaScriptFrameHandler>{};
  final textHandlers = <String, void Function(String, String)>{};
  final _pending = <String, Completer<CallAsyncJavaScriptResult?>>{};
  final _ports = <String, WebMessageChannel>{};
  late final _origins = controller._options.javaScriptHandlersOriginAllowList
      ?.map(RegExp.new)
      .toList(growable: false);

  String source(WebViewConfig config) {
    final o = config.initialSettings;
    final android = defaultTargetPlatform == TargetPlatform.android;
    final options = {
      'token': _proof,
      'main': o.javaScriptBridgeForMainFrameOnly,
      'resources': config.onLoadResource != null,
      'scroll': !android && config.onScrollChanged != null,
      'fullscreen':
          !android &&
          (config.onEnterFullscreen != null || config.onExitFullscreen != null),
      'console': config.onConsoleMessage != null,
      'style': [
        if (!o.verticalScrollBarEnabled && !o.horizontalScrollBarEnabled)
          '::-webkit-scrollbar{display:none!important}',
        if (o.disableVerticalScroll) 'html{overflow-y:hidden!important}',
        if (o.disableHorizontalScroll) 'html{overflow-x:hidden!important}',
        if (o.disallowOverScroll) 'html{overscroll-behavior:none!important}',
      ].join(),
    };
    return '$_installBridge(${jsonEncode(options)});';
  }

  /// 信任来源只读原生回调的帧信息。网页正文不能声明来源、授予权限或选取控制器方法。
  Future<String?> receive(_Map message) async {
    final raw = message['body'] as String?;
    if (raw == null) return null;
    final split = raw.indexOf('\n');
    if (split < 0 || split > 4096) return null;
    final Object? header;
    try {
      header = jsonDecode(raw.substring(0, split));
    } on FormatException {
      return null;
    }
    if (header case [
      String proof,
      String kind,
      String reply,
      String name,
      String key,
    ]) {
      if (proof != _proof) return null;
      String? fail(String reason) =>
          reply.isEmpty ? null : jsonEncode([reply, false, reason]);
      final main = message['main'] == true;
      final options = controller._options;
      if (!main &&
          (kind != 'call' ||
              options.javaScriptBridgeForMainFrameOnly ||
              options.javaScriptHandlersForMainFrameOnly)) {
        return fail('Frame rejected');
      }
      final url = _url(message['url']) ?? Uri();
      final source = _url(message['origin']) ?? url;
      final origin =
          source.hasAuthority &&
              (source.scheme == 'http' || source.scheme == 'https')
          ? source.origin
          : 'null';
      if (kind == 'call' || kind == 'text') {
        if (_origins != null && !_origins.any((e) => e.hasMatch(origin))) {
          return fail('Origin rejected');
        }
      }
      final body = raw.substring(split + 1);
      try {
        switch (kind) {
          case 'call':
            final handler = handlers[name];
            // 页面可以发出未订阅的通知。调用方仍应收到一个已完成的空结果。
            if (handler == null) return jsonEncode([reply, true, null]);
            final result = await handler(
              JavaScriptHandlerFunctionData(
                args: jsonDecode(body) as List<dynamic>,
                isMainFrame: main,
                origin: Uri.parse(origin),
                requestUrl: url,
              ),
            );
            return jsonEncode([reply, true, result]);
          case 'text':
            textHandlers[name]?.call(key, body);
          case 'result':
            final result = jsonDecode(body) as List<dynamic>;
            if (result.length != 2) return null;
            _pending
                .remove(name)
                ?.complete(
                  CallAsyncJavaScriptResult(
                    value: result[0],
                    error: result[1]?.toString(),
                  ),
                );
          case 'port':
            portMessage(name, body);
          case 'event':
            switch (name) {
              case 'scroll' || 'resource' || 'fullscreen' || 'console':
                await controller._event(MethodCall(name, jsonDecode(body)));
            }
        }
      } catch (error) {
        return fail('Handler failed');
      }
    }
    return null;
  }

  Future<CallAsyncJavaScriptResult?> execute(
    String body,
    Map<String, dynamic> args,
  ) async {
    if (controller._closed || controller._config == null) return null;
    if (args.keys.any((key) => !RegExp(r'^[a-zA-Z_$][\w$]*$').hasMatch(key))) {
      throw ArgumentError('参数名必须是有效的 JavaScript 标识符');
    }
    final token = _token();
    final pending = Completer<CallAsyncJavaScriptResult?>();
    final replies = _pending;
    replies[token] = pending;
    final timer = Timer(const Duration(seconds: 60), () {
      replies
          .remove(token)
          ?.complete(const CallAsyncJavaScriptResult(error: 'timeout'));
    });
    try {
      // 异步脚本已有自己的回执。即使原生求值回调丢失，超时和导航仍能完成请求。
      final script =
          '''
        (() => {
          const bridge=window.__fluxdo;
          if (!bridge) return false;
          (async function(${args.keys.join(',')}) {
            $body
          })(...${jsonEncode(args.values.toList())}).then(
            v=>bridge.result("$token",v,null),e=>bridge.result("$token",null,String(e)));
          return true;
        })()
      ''';
      unawaited(
        controller._channel
            .invokeMethod<String>('eval', script)
            .then<void>(
              (ok) {
                if (ok != 'true') {
                  replies
                      .remove(token)
                      ?.complete(
                        const CallAsyncJavaScriptResult(
                          error: 'JavaScript unavailable',
                        ),
                      );
                }
              },
              onError: (Object error, StackTrace stack) {
                replies.remove(token)?.completeError(error, stack);
              },
            ),
      );
      return await pending.future;
    } finally {
      _pending.remove(token);
      timer.cancel();
    }
  }

  void resetDocument() {
    for (final pending in _pending.values) {
      pending.complete(null);
    }
    _pending.clear();
    for (final channel in _ports.values.toList()) {
      channel.dispose();
    }
  }

  void clear() {
    handlers.clear();
    textHandlers.clear();
    resetDocument();
  }

  // Android 支持原生 ArrayBuffer，其余平台在网页内转交 MessagePort，传递字符串。
  Future<WebMessageChannel?> createChannel() async {
    if (controller._closed) return null;
    final id = _token();
    final channel = WebMessageChannel._(this, id);
    _ports[id] = channel;
    try {
      if (defaultTargetPlatform == TargetPlatform.android) {
        // 与 createPort 共用有序通道。等待回执时即使卸载，也要向原生端发送关闭。
        channel._nativeBinary = false;
        channel._nativeBinary = await controller._call<bool>('createPort', id);
      }
      return _ports[id];
    } catch (_) {
      channel.dispose();
      rethrow;
    }
  }

  void portMessage(String id, Object value) {
    _ports[id]?.port1._callback?.call(WebMessage(data: value));
  }

  Future<void> transfer(WebMessage message, Uri target) async {
    final port = message.ports.single;
    final channel = port._channel;
    if (!identical(channel.port2, port) ||
        channel._transferred ||
        _ports[channel._id] != channel ||
        target.origin != target.toString()) {
      throw StateError('端口已释放、已转交或目标来源无效');
    }
    channel._transferred = true;
    return channel._send('transfer', message.data, target.origin);
  }
}

typedef WebMessageCallback = void Function(WebMessage message);

class WebMessage {
  const WebMessage({required this.data, this.ports = const []});
  final Object data;
  final List<WebMessagePort> ports;
}

class WebMessageChannel {
  WebMessageChannel._(this._bridge, this._id);
  final _Bridge _bridge;
  final String _id;
  late final port1 = WebMessagePort._(this);
  late final port2 = WebMessagePort._(this);
  // null 表示网页内的字符串端口，原生端口由创建回执决定传输能力。
  bool? _nativeBinary;
  bool get supportsArrayBuffer => _nativeBinary == true;
  bool _transferred = false;
  Future<void>? _closing;

  Future<void> _send(String op, [Object? data, String? origin]) async {
    final controller = _bridge.controller;
    if (data != null &&
        data is! String &&
        !(op == 'send' && supportsArrayBuffer && data is Uint8List)) {
      throw ArgumentError('消息类型与端口能力不匹配');
    }
    if (_nativeBinary != null) {
      await controller._call<void>('port', {
        'op': op,
        'id': _id,
        'data': data,
        'origin': origin,
      });
    } else {
      await controller.evaluateJavascript(
        source:
            'window.__fluxdo?.$op("$_id",${jsonEncode(data)},${jsonEncode(origin)})',
      );
    }
  }

  Future<void> _close() async {
    _bridge._ports.remove(_id);
    port1._callback = null;
    port2._callback = null;
    if (_transferred || _nativeBinary != null) await _send('close');
  }

  void dispose() => unawaited(port1.close().catchError((Object _) {}));
}

class WebMessagePort {
  WebMessagePort._(this._channel);
  final WebMessageChannel _channel;
  WebMessageCallback? _callback;
  Future<void> setWebMessageCallback(WebMessageCallback? callback) async {
    if (_channel._closing == null) _callback = callback;
  }

  Future<void> postMessage(WebMessage message) {
    if (_channel._closing != null ||
        _channel.port1 != this ||
        !_channel._transferred) {
      throw StateError('端口不可用');
    }
    return _channel._send('send', message.data);
  }

  Future<void> close() => _channel._closing ??= _channel._close();
}
