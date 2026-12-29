part of '../fluxdo_webview.dart';

typedef FindResult = void Function(FindInteractionController, int, int, bool);

class FindInteractionController {
  factory FindInteractionController({
    required FindResult onFindResultReceived,
  }) => WebViewPlatform.instance.find(onFindResultReceived);
  FindInteractionController.native(this.onFindResultReceived);
  final FindResult onFindResultReceived;
  WebViewController? _controller;
  Future<void> findAll({required String find}) async =>
      _controller?._call<void>('find', find);
  Future<void> findNext({bool forward = true}) async =>
      _controller?._call<void>('findNext', forward);
  Future<void> clearMatches() async => _controller?._call<void>('clearFind');
}

typedef JavaScriptHandler = FutureOr<dynamic> Function(List<dynamic>);
typedef JavaScriptFrameHandler = FutureOr<dynamic> Function(
  JavaScriptHandlerFunctionData,
);

/// 一个控制器只指向一个原生网页，保活重挂不替换通道。
class WebViewController {
  /// 页面桥安装完成后在 window 上派发，名称与已有注入脚本兼容。
  static const bridgeReadyEvent = 'flutterInAppWebViewPlatformReady';

  WebViewController._(WebViewConfig config)
    : _id = ++_nextId,
      _options = config.initialSettings,
      _kept = config.keepAlive != null {
    _bind(config);
  }

  @visibleForTesting
  WebViewController.test() : this._(WebViewConfig());

  final int _id;
  final bool _kept;
  final WebViewOptions _options;
  int? _platformId;
  late final _channel = MethodChannel('fluxdo/webview/$_id');
  late final _bridge = _Bridge(this);
  WebViewConfig? _config;
  bool _closed = false;
  final _replies = <Completer<dynamic>>{};
  final _devTools = <String, void Function(Map<String, dynamic>)>{};
  final _cursor = ValueNotifier<String>('basic');
  StreamController<void>? _frames;

  void _bind(WebViewConfig config) {
    final previous = _config?.findInteractionController;
    if (previous?._controller == this) previous?._controller = null;
    _config = config;
    config.findInteractionController?._controller = this;
  }

  void _unbind() {
    _cancelReplies();
    final find = _config?.findInteractionController;
    if (find?._controller == this) find?._controller = null;
    _config = null;
    if (_kept && !_closed) {
      for (final name in _devTools.keys) {
        unawaited(_call<void>('unsubscribe', name).catchError(_report));
      }
    }
    _devTools.clear();
    _bridge.clear();
  }

  void _retire() {
    _closed = true;
    _channel.setMethodCallHandler(null);
    _unbind();
    _cursor.dispose();
    unawaited(_frames?.close());
  }

  // 进程退出时，原生脚本求值、截图等操作未必还会回调。只登记尚未完成的请求，
  // 让关页能立即唤醒双方。迟到的回执不持有控制器，也不能交给下一次挂载。
  Future<T?> _track<T>(Future<T?> operation) {
    final pending = _replies;
    final reply = Completer<T?>();
    if (_closed) {
      reply.complete();
    } else {
      pending.add(reply);
    }
    operation.then<void>(
      (value) {
        if (pending.remove(reply)) reply.complete(value);
      },
      onError: (Object error, StackTrace stack) {
        if (pending.remove(reply)) reply.completeError(error, stack);
      },
    );
    return reply.future;
  }

  void _cancelReplies() {
    for (final reply in _replies) {
      reply.complete();
    }
    _replies.clear();
  }

  Future<T?> _call<T>(String method, [Object? arguments]) {
    if (_closed) return Future<T?>.value();
    return _track(_channel.invokeMethod<T>(method, arguments));
  }

  Future<void> _active(bool value) async {
    try {
      await _call<void>('active', value);
    } catch (error, stack) {
      if (!_closed) _report(error, stack);
    }
  }

  Object? getViewId() => _closed
      ? null
      : _kept
      ? '$_id'
      : _platformId ?? _id;

  static Future<String> getDefaultUserAgent() async =>
      await _engine.invokeMethod<String>('userAgent') ?? '';
  static Future<void> setWebContentsDebuggingEnabled(bool enabled) =>
      _engine.invokeMethod<void>('debug', enabled);

  Future<WebViewOptions?> getSettings() async {
    _options.userAgent ??= await _call<String>('userAgent');
    return _options;
  }

  Future<Uri?> getUrl() async => _url(await _call<String>('url'));
  Future<String?> getTitle() => _call<String>('title');
  Future<int?> getProgress() => _call<int>('progress');

  /// Android 硬件重绘合并后的通知，仅在首个订阅到最后一个订阅期间启用。
  Stream<void> get frameChanges {
    if (defaultTargetPlatform != TargetPlatform.android || _closed) {
      return const Stream.empty();
    }
    final frames = _frames ??= StreamController<void>.broadcast(
      onListen: () => unawaited(_watchFrames(true)),
      onCancel: () => unawaited(_watchFrames(false)),
    );
    return frames.stream;
  }

  Future<void> _watchFrames(bool enabled) async {
    try {
      await _call<void>('watchFrames', enabled);
    } on MissingPluginException {
      // 不支持帧通知的平台仍可使用一次性取样。
    } on PlatformException {
      // 关闭或切换页面时原生视图可能已经释放。
    }
  }

  /// 已显示画面的版本。平台无法观测绘制时返回 null，调用方按常规频率取样。
  Future<int?> getFrameRevision() async {
    if (!WebView.usesTexture &&
        defaultTargetPlatform != TargetPlatform.android) {
      return null;
    }
    try {
      return await _call<int>('frameRevision');
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  Future<bool> canGoBack() async => await _call<bool>('canBack') ?? false;
  Future<bool> canGoForward() async => await _call<bool>('canForward') ?? false;
  Future<void> goBack() => _call<void>('back');
  Future<void> goForward() => _call<void>('forward');
  Future<void> reload() => _call<void>('reload');
  Future<void> stopLoading() => _call<void>('stop');
  Future<void> pause() => _call<void>('pause', true);
  Future<void> resume() => _call<void>('pause', false);
  Future<void> useLowMemoryTarget() => _call<void>('lowMemory');
  Future<void> setAllMediaPlaybackSuspended({required bool suspended}) =>
      _call<void>('suspendMedia', suspended);
  Future<void> setMuted({required bool muted}) => _call<void>('mute', muted);

  // 每个引擎的实际合成方式由 Flutter 确定，设备支持 Vulkan 不代表启用了 HCPP。
  late final Future<bool> _separateOverlay =
      HybridAndroidViewController.checkIfSupported().onError((_, _) => false);

  /// 顶栏只异步复制窗口。前景与网页同层时，由原生端在复制前后检查遮挡。
  Future<WebViewPixels?> captureBackground({
    required int width,
    required Rect region,
  }) async {
    if (_closed ||
        defaultTargetPlatform != TargetPlatform.android ||
        width < 1 ||
        !region.isFinite ||
        region.isEmpty) {
      return null;
    }
    return _readPixels(
      width,
      region,
      window: true,
      guardOverlay: !await _separateOverlay,
    );
  }

  /// Android 的原始取样，走当前页面的通道，不依赖保活或平台视图编号。
  /// [region] 是视口内的逻辑坐标，仅在没有同层控件遮挡时允许直接复制窗口。
  Future<WebViewPixels?> capturePixels({
    required int width,
    Rect? region,
    bool unobscured = false,
  }) async {
    if (_closed ||
        defaultTargetPlatform != TargetPlatform.android ||
        width < 1) {
      return null;
    }
    return _readPixels(
      width,
      region,
      window: unobscured || await _separateOverlay,
    );
  }

  Future<WebViewPixels?> _readPixels(
    int width,
    Rect? region, {
    required bool window,
    bool guardOverlay = false,
  }) async {
    if (_closed) return null;
    final result = await _call<Map<Object?, Object?>>('pixels', {
      'pixelWidth': width,
      'window': window,
      if (guardOverlay) 'guardOverlay': true,
      if (region != null) ...{
        'x': region.left,
        'y': region.top,
        'width': region.width,
        'height': region.height,
      },
    });
    final pixels = result?['pixels'];
    final w = result?['width'];
    final h = result?['height'];
    if (pixels is! Uint8List ||
        w is! int ||
        h is! int ||
        w <= 0 ||
        h <= 0 ||
        pixels.length != w * h * 4) {
      return null;
    }
    return (rgba: pixels, width: w, height: h);
  }

  Future<Uint8List?> takeScreenshot({
    ScreenshotConfiguration? screenshotConfiguration,
  }) async {
    final config = screenshotConfiguration ?? const ScreenshotConfiguration();
    if (defaultTargetPlatform != TargetPlatform.windows) {
      return _call<Uint8List>('screenshot', config._encode());
    }
    // 截取可见区域，先让浏览器裁剪、缩放，避免传输整张原始页面。
    final args = <String, Object>{
      'format': config.compressFormat.name,
      if (config.compressFormat == CompressFormat.jpeg)
        'quality': config.quality.clamp(0, 100),
    };
    if (config.rect != null || config.snapshotWidth != null) {
      final metrics = await callDevToolsProtocolMethod(
        methodName: 'Page.getLayoutMetrics',
      );
      if (metrics == null) return null;
      final viewport = metrics['cssVisualViewport'] as Map;
      final bounds = Rect.fromLTWH(
        0,
        0,
        (viewport['clientWidth'] as num).toDouble(),
        (viewport['clientHeight'] as num).toDouble(),
      );
      final rect = config.rect?.intersect(bounds) ?? bounds;
      if (rect.isEmpty) return null;
      args['clip'] = {
        'x': rect.left + (viewport['pageX'] as num),
        'y': rect.top + (viewport['pageY'] as num),
        'width': rect.width,
        'height': rect.height,
        'scale': (config.snapshotWidth ?? rect.width) / rect.width,
      };
    }
    final result = await callDevToolsProtocolMethod(
      methodName: 'Page.captureScreenshot',
      parameters: args,
    );
    return result == null ? null : base64Decode(result['data'] as String);
  }

  Future<void> loadUrl({required URLRequest urlRequest}) =>
      _call<void>('loadUrl', urlRequest.toMap());
  Future<void> loadData({
    required String data,
    Uri? baseUrl,
    Uri? historyUrl,
    String mimeType = 'text/html',
    String encoding = 'utf-8',
  }) => _call<void>(
    'loadData',
    WebViewDocument(
      data: data,
      baseUrl: baseUrl,
      historyUrl: historyUrl,
      mimeType: mimeType,
      encoding: encoding,
    )._encode(),
  );

  /// native 只传一次 JS 结果的 JSON。WebView2 可直接使用 ExecuteScript 的返回值。
  Future<dynamic> evaluateJavascript({required String source}) async {
    final encoded = await _call<String>('eval', source);
    return encoded == null || encoded.isEmpty || encoded == 'undefined'
        ? null
        : jsonDecode(encoded);
  }

  Future<void> injectCSSCode({required String source}) async {
    await evaluateJavascript(
      source:
          '''
      (() => {const s=document.createElement("style");
      s.textContent=${jsonEncode(source)}; (document.head || document.documentElement).appendChild(s)})()
    ''',
    );
  }

  Future<CallAsyncJavaScriptResult?> callAsyncJavaScript({
    required String functionBody,
    Map<String, dynamic> arguments = const {},
  }) => _bridge.execute(functionBody, arguments);

  void addJavaScriptHandler({
    required String handlerName,
    required JavaScriptHandler callback,
  }) => addJavaScriptFrameHandler(
    handlerName: handlerName,
    callback: (data) => callback(data.args),
  );
  void addJavaScriptFrameHandler({
    required String handlerName,
    required JavaScriptFrameHandler callback,
  }) {
    if (!_closed) _bridge.handlers[handlerName] = callback;
  }

  void removeJavaScriptHandler({required String handlerName}) =>
      _bridge.handlers.remove(handlerName);

  /// 文本单独传输，避免把整个响应体嵌进 JSON 之后再次解析和复制。
  void addJavaScriptTextHandler({
    required String handlerName,
    required void Function(String id, String body) callback,
  }) {
    if (!_closed) _bridge.textHandlers[handlerName] = callback;
  }

  Future<WebMessageChannel?> createWebMessageChannel() =>
      _bridge.createChannel();
  Future<void> postWebMessage({
    required WebMessage message,
    required Uri targetOrigin,
  }) => _bridge.transfer(message, targetOrigin);

  // 仅显式订阅时才开启对应 DevTools 域。普通页面与脚本求值不采集网络数据。
  Future<dynamic> callDevToolsProtocolMethod({
    required String methodName,
    Map<String, dynamic>? parameters,
  }) async {
    final raw = await _call<String>('cdp', {
      'method': methodName,
      'params': jsonEncode(parameters ?? {}),
    });
    return raw == null ? null : jsonDecode(raw);
  }

  Future<void> addDevToolsProtocolEventListener({
    required String eventName,
    required void Function(Map<String, dynamic>) callback,
  }) async {
    if (_closed) return;
    final previous = _devTools[eventName];
    _devTools[eventName] = callback;
    if (previous == null) {
      try {
        await _call<void>('subscribe', eventName);
      } catch (_) {
        _devTools.remove(eventName);
        rethrow;
      }
    }
  }

  Future<void> removeDevToolsProtocolEventListener({
    required String eventName,
  }) async {
    if (_devTools.remove(eventName) != null) {
      await _call<void>('unsubscribe', eventName);
    }
  }

  Future<Object?> _event(MethodCall event) async {
    final config = _config;
    if (_closed || config == null) return null;
    final a = event.arguments;
    switch (event.method) {
      case 'frameChanged':
        _frames?.add(null);
      case 'message':
        return _bridge.receive(a as _Map);
      case 'port':
        _bridge.portMessage(a['id'] as String, a['data'] as Object);
      case 'start':
        _bridge.resetDocument();
        config.onLoadStart?.call(this, _url(a));
      case 'stop':
        config.onLoadStop?.call(this, _url(a));
      case 'commit':
        config.onPageCommitVisible?.call(this, _url(a));
      case 'history':
        config.onUpdateVisitedHistory?.call(
          this,
          _url(a['url']),
          a['reload'] as bool?,
        );
      case 'title':
        config.onTitleChanged?.call(this, a as String?);
      case 'progress':
        config.onProgressChanged?.call(this, (a as num).toInt());
      case 'scroll':
        config.onScrollChanged?.call(
          this,
          (a['x'] as num).round(),
          (a['y'] as num).round(),
        );
      case 'console':
        config.onConsoleMessage?.call(this, a as String);
      case 'resource':
        config.onLoadResource?.call(
          this,
          LoadedResource(
            url: _url(a['url']),
            initiatorType: a['type'] as String?,
          ),
        );
      case 'fullscreen':
        (a == true ? config.onEnterFullscreen : config.onExitFullscreen)?.call(
          this,
        );
      case 'terminated':
        _cancelReplies();
        _bridge.resetDocument();
        config.onProcessTerminated?.call(this);
      case 'closed':
        config.onCloseWindow?.call(this);
      case 'cursor':
        _cursor.value = a as String;
      case 'found':
        final find = config.findInteractionController;
        if (find != null) {
          find.onFindResultReceived(
            find,
            a['index'] as int,
            a['count'] as int,
            a['done'] != false,
          );
        }
      case 'devtools':
        _devTools[a['name']]?.call(
          jsonDecode(a['data'] as String) as Map<String, dynamic>,
        );
      case 'trust':
        final der = a['certificate'] as Uint8List?;
        if (der == null || der.isEmpty) return null;
        final response = await config.onReceivedServerTrustAuthRequest?.call(
          this,
          ServerTrustChallenge(
            host: a['host'] as String,
            port: a['port'] as int?,
            certificate: der,
          ),
        );
        return _closed ? null : response?.name;
      case 'navigate':
        final policy = await config.shouldOverrideUrlLoading?.call(
          this,
          NavigationAction(
            request: URLRequest(
              url: _url(a['url']),
              headers: _headers(a['headers']),
            ),
            isForMainFrame: a['main'] != false,
            hasGesture: a['gesture'] as bool?,
            navigationType: a['link'] == true
                ? NavigationType.link
                : NavigationType.other,
          ),
        );
        return !_closed && policy != NavigationActionPolicy.cancel;
      case 'response':
        final policy = await config.onNavigationResponse?.call(
          this,
          NavigationResponse(
            isForMainFrame: a['main'] != false,
            canShowMIMEType: a['display'] != false,
            response: URLResponse(
              url: _url(a['url']),
              headers: _headers(a['headers']),
              statusCode: a['status'] as int?,
              expectedContentLength: a['length'] as int?,
            ),
          ),
        );
        return !_closed && policy != NavigationResponseAction.cancel;
      case 'popup':
        final opened = await config.onCreateWindow?.call(
          this,
          CreateWindowAction(
            windowId: a['windowId'] as int,
            request: URLRequest(url: _url(a['url'])),
            isForMainFrame: a['main'] != false,
            hasGesture: a['gesture'] as bool?,
          ),
        );
        return !_closed && opened == true;
      case 'download':
        final url = _url(a['url']);
        if (url != null) {
          config.onDownloadStarting?.call(
            this,
            DownloadStartRequest(
              url: url,
              mimeType: a['mimeType'] as String?,
              contentLength: a['length'] as int?,
              suggestedFilename: a['filename'] as String?,
            ),
          );
        }
      case 'intercept':
      case 'error':
      case 'httpError':
        final request = WebResourceRequest(
          url: _url(a['url']) ?? Uri(),
          method: a['method'] as String? ?? 'GET',
          headers: _headers(a['headers']),
          isForMainFrame: a['main'] as bool?,
        );
        if (event.method == 'intercept') {
          final result = await config.shouldInterceptRequest?.call(
            this,
            request,
          );
          return _closed ? null : result?._encode();
        }
        if (event.method == 'httpError') {
          config.onReceivedHttpError?.call(
            this,
            request,
            WebResourceResponse(
              statusCode: a['status'] as int?,
              reasonPhrase: a['reason'] as String?,
              headers: _headers(a['responseHeaders']),
            ),
          );
        } else {
          final type = WebResourceErrorType.values
              .where((v) => v.name == a['type'])
              .firstOrNull;
          config.onReceivedError?.call(
            this,
            request,
            WebResourceError(
              type: type ?? WebResourceErrorType.unknown,
              description: a['description'] as String? ?? '',
            ),
          );
        }
      default:
        throw MissingPluginException(event.method);
    }
    return null;
  }
}
