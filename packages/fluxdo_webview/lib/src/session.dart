part of '../fluxdo_webview.dart';

/// 浏览器后端只提供原生操作，启动与关闭的顺序由会话保证。
abstract interface class WebViewBackend<C extends Object> {
  C? get controller;
  Future<void> start();
  Future<void> close();
}

/// 一份会话只创建一次。关闭请求立即停止投递事件，原生释放要等创建结束。
/// 调用方可以停止等待，但不能让超时跳过实际的释放操作。
final class WebViewSession<C extends Object> {
  WebViewSession(WebViewBackend<C> backend, {this._onRetire})
    : _backend = backend;
  void Function()? _onRetire;

  WebViewBackend<C>? _backend;
  Future<void>? _started;
  Future<void>? _closing;
  bool _retired = false;

  bool get acceptsEvents => _started != null && !_retired;
  C? get controller => acceptsEvents ? _backend?.controller : null;

  Future<void> start() {
    if (_retired) return Future.error(StateError('不能重新启动已结束的网页会话'));
    final pending = _started;
    if (pending != null) return pending;
    // 先登记再调用平台，允许平台在创建回调中同步请求关闭。
    final started = Completer<void>();
    _started = started.future;
    started.complete(_start());
    return started.future;
  }

  Future<void> _start() async {
    try {
      await _backend!.start();
    } catch (_) {
      // 创建后首个操作也可能失败。由会话回滚，close 会等当前 start 结束。
      if (_closing == null) unawaited(close().catchError(_report));
      rethrow;
    }
  }

  void _retire() {
    _retired = true;
    final notify = _onRetire;
    _onRetire = null;
    notify?.call();
  }

  Future<void> close() {
    final pending = _closing;
    if (pending != null) return pending;
    final closing = Completer<void>();
    _closing = closing.future;
    _retire();
    closing.complete(_release());
    return closing.future;
  }

  Future<void> _release() async {
    final started = _started;
    if (started != null) {
      try {
        await started;
      } catch (_) {
        // 启动异常由 start 的调用方处理，平台可能仍有部分资源需要回滚。
      }
      try {
        await _backend!.close();
      } catch (_) {
        // 销毁失败保留原实例供重试，不能重新接收事件或创建第二份实例。
        _closing = null;
        rethrow;
      }
    }
    _backend = null;
    _started = null;
  }
}

/// 保活令牌只拥有一个网页。旧挂载迟到的卸载不能覆盖新挂载的回调。
class WebViewKeepAlive {
  _Page? _page;
  bool _closed = false;

  /// 系统回收了原生网页。只有再次挂载时才创建替代页面，由宿主恢复导航。
  bool get needsReload => !_closed && _page?.session._retired == true;

  _Page _obtain(WebViewConfig config) {
    if (_closed) throw StateError('网页已经关闭');
    if (needsReload) _page = null;
    return _page ??= _Page(config, headless: false);
  }

  Future<void> close() async {
    _closed = true;
    await _page?.session.close();
    _page = null;
  }
}

typedef BackgroundWebView = WebViewSession<WebViewController>;

class WebViewPlatform {
  static WebViewPlatform instance = WebViewPlatform();

  Widget build(WebViewConfig config) => _Mount(config);
  Future<void> release(WebViewKeepAlive token) => token.close();
  FindInteractionController find(FindResult callback) =>
      FindInteractionController.native(callback);
  CookieManager createCookieManager(WebViewEnvironment? environment) =>
      CookieManager(environment);
  BackgroundWebView background(WebViewConfig config) =>
      _Page(config, headless: true).session;
}

/// 原生实例与 Flutter 的临时宿主分开管理。移动端挂上原生视图后才首次导航。
final class _Page implements WebViewBackend<WebViewController> {
  _Page(WebViewConfig config, {required this.headless})
    : controller = WebViewController._(config),
      _initialRequest = config.initialUrlRequest,
      _initialData = config.initialData,
      _window = config.windowId {
    _params = {
      'id': controller._id,
      'headless': headless,
      'windowId': _window,
      'env': config.webViewEnvironment?.id,
      if (defaultTargetPlatform == TargetPlatform.linux &&
          (_window != null ||
              (config.initialSettings.supportMultipleWindows &&
                  config.onCreateWindow != null)))
        'windowToken': controller._bridge._proof,
      'options': config._options,
      'scripts': [
        if (config.initialSettings.javaScriptEnabled)
          UserScript(
            source: controller._bridge.source(config),
            injectionTime: UserScriptInjectionTime.start,
            forMainFrameOnly:
                config.initialSettings.javaScriptBridgeForMainFrameOnly,
          )._encode(),
        for (final script in config.initialUserScripts) script._encode(),
      ],
    };
  }

  final bool headless;
  @override
  final WebViewController controller;
  late final session = WebViewSession(this, onRetire: controller._retire);
  Map<String, Object?>? _params;
  URLRequest? _initialRequest;
  WebViewDocument? _initialData;
  final int? _window;
  int? texture;
  Object? owner;
  bool _opened = false;

  @override
  Future<void> start() async {
    controller._channel.setMethodCallHandler((event) {
      final result = controller._event(event);
      // Android 的渲染进程消失后，系统要求永久销毁对应 WebView。
      if (event.method == 'terminated' &&
          defaultTargetPlatform == TargetPlatform.android) {
        unawaited(session.close().catchError(_report));
        return result;
      }
      return controller._track(result);
    });
    final result = _engine.invokeMethod<int>('create', _params);
    _params = null;
    texture = await result;
    if (!session.acceptsEvents) return;
    if (headless) {
      await activate();
    } else if (owner == null) {
      await controller._active(false);
    }
  }

  Future<void> activate([int? platformId]) async {
    final config = controller._config;
    if (config == null || !session.acceptsEvents) return;
    controller._platformId = platformId;
    if (!headless) unawaited(controller._active(true));
    config.onWebViewCreated?.call(controller);
    if (_opened || !session.acceptsEvents || controller._config == null) return;
    _opened = true;
    final request = _initialRequest;
    final data = _initialData;
    _initialRequest = null;
    _initialData = null;
    if (_window != null) {
      await controller._call<void>('adopt', _window);
    } else if (data != null) {
      await controller._call<void>('loadData', data._encode());
    } else if (request?.url != null) {
      await controller.loadUrl(urlRequest: request!);
    }
  }

  void detach(Object host) {
    if (!identical(owner, host)) return;
    owner = null;
    controller._unbind();
    if (texture != null && session.acceptsEvents) {
      unawaited(controller._active(false));
    }
  }

  @override
  Future<void> close() async {
    // WebView2 刚创建时立即关闭空白文档可能残留进程句柄。原生层只探测空白页，
    // 不响应或通道已失效时仍须继续释放，其他网页不受影响。
    if (defaultTargetPlatform == TargetPlatform.windows && texture != null) {
      try {
        await controller._channel
            .invokeMethod<void>('waitForInitialDocument')
            .timeout(const Duration(seconds: 2));
      } on TimeoutException {
        // 渲染进程已无响应。
      } on PlatformException {
        // 控制器不再可用。
      } on MissingPluginException {
        // 引擎已解绑。
      }
    }
    await _engine.invokeMethod<void>('close', controller._id);
  }
}
