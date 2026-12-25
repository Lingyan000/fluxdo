import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

import '../../../constants.dart';
import '../../../utils/frame_jank_monitor.dart';
import '../../auth_session.dart';
import '../../webview/background_webview.dart';
import '../../webview_settings.dart';
import '../../windows_webview_environment_service.dart';
import '../cookie/webview_cookie_priming.dart';
import 'shared_browser_resource.dart';

/// 同源后台任务的唯一实例所有者。业务服务仅持有任务租约。
/// 设计依据: docs/shared-webview-runtime.md §接入规则。
class SiteWebViewRuntime {
  SiteWebViewRuntime._() {
    _resources = SharedBrowserResource<SiteWebView>(
      create: _create,
      destroy: (view) => view.dispose(),
    );
    AuthSession().generationChanges.addListener(_resources.invalidate);
  }

  static final instance = SiteWebViewRuntime._();
  late final SharedBrowserResource<SiteWebView> _resources;
  final _responses = <String, void Function(String)>{};
  int _nextRequestId = 0;
  int _created = 0;
  Completer<void> _interrupted = Completer<void>();

  Future<void> get interrupted => _interrupted.future;

  Future<void> suspendAndDrain() {
    if (!_interrupted.isCompleted) _interrupted.complete();
    return _resources.suspendAndDrain();
  }

  void resume() {
    _interrupted = Completer<void>();
    _resources.resume();
  }

  String nextRequestId() => 'site_${++_nextRequestId}';

  void registerResponse(String id, void Function(String) callback) {
    _responses[id] = callback;
  }

  void removeResponse(String id) => _responses.remove(id);

  Future<BrowserResourceLease<SiteWebView>> acquire({
    bool exclusive = false,
    Future<void>? cancelled,
  }) => _resources.acquire(exclusive: exclusive, cancelled: cancelled);

  /// 同源请求使用自有空白文档。无需运行论坛启动脚本，仍须等 Windows 独立环境就绪。
  @visibleForTesting
  Future<({
    WebViewEnvironment? environment,
    UnmodifiableListView<UserScript> userScripts,
  })> prepareCreateResourcesForTesting({bool? isWindowsOverride}) async {
    final winEnv = WindowsWebViewEnvironmentService.instance;
    final useWindowsEnv = isWindowsOverride ?? winEnv.isSupported;
    await Future.wait([
      WebViewSettings.preloadScripts(),
      if (useWindowsEnv) winEnv.initialize(),
    ]);
    final environment = useWindowsEnv ? winEnv.environment : null;
    if (useWindowsEnv && environment == null) {
      throw StateError(
        'Windows WebView2 Environment 未就绪，拒绝在默认 profile 创建后台 WebView',
      );
    }
    return (
      environment: environment,
      userScripts: WebViewSettings.initialScripts(),
    );
  }

  Future<SiteWebView> _create() async {
    final prepared = await prepareCreateResourcesForTesting();
    final view = SiteWebView(
      onTerminated: () => _resources.invalidate(failWaiters: false),
    );
    view._session = createBackgroundWebView(
      webViewEnvironment: prepared.environment,
      initialSettings: WebViewSettings.headless,
      initialUserScripts: prepared.userScripts,
      onReceivedServerTrustAuthRequest: (_, challenge) =>
          WebViewSettings.handleServerTrustAuthRequest(challenge),
      onWebViewCreated: (controller) {
        view.controller = controller;
        WebViewSettings.applyWindowsHeadlessMemoryTarget(controller);
        WebViewSettings.registerJsErrorReporter(controller);
        controller.addJavaScriptTextHandler(
          handlerName: 'fetchResult',
          callback: (id, body) => _responses[id]?.call(body),
        );
        controller.addJavaScriptHandler(
          handlerName: 'fetchResult',
          callback: (args) {
            if (args.isNotEmpty && args.first is Map) {
              final data = args.first as Map;
              final id = data['requestId']?.toString();
              if (id != null) {
                _responses[id]?.call(data['result']?.toString() ?? '');
              }
            }
          },
        );
      },
      onLoadStop: (_, url) => view.didLoad(url),
      onProcessTerminated: (_) => view.didTerminate(),
      onReceivedError: (_, request, error) {
        if (request.isForMainFrame == true) {
          view.didFail(StateError('后台页面加载失败: ${error.type}'));
        }
      },
    );
    try {
      FrameJankMonitor.logEvent('WEBVIEW', 'SiteRuntime create #${++_created}');
      await view._session.start();
      try {
        await WebViewCookiePriming.instance.prime(AppConstants.baseUrl);
      } catch (error) {
        debugPrint('[SiteRuntime] Cookie priming 失败，继续初始化: $error');
      }
      await view.resetDocument();
      return view;
    } catch (_) {
      await view.dispose();
      rethrow;
    }
  }
}

/// 仅独占租约可以导航；共享租约只允许在既有文档内执行脚本。
class SiteWebView {
  SiteWebView({this._onTerminated});
  final VoidCallback? _onTerminated;
  final _terminated = Completer<void>();
  Future<void> get terminated => _terminated.future;

  late final BackgroundWebView _session;
  late final WebViewController controller;
  Completer<void>? _load;

  void didTerminate() {
    if (_terminated.isCompleted) return;
    _terminated.complete();
    didFail(StateError('后台网页进程已退出'));
    _onTerminated?.call();
  }

  void didLoad(Uri? url) {
    // run() 的初始 about:blank 事件不能完成后续同源页面的加载等待。
    if (url == null || url.host != Uri.parse(AppConstants.baseUrl).host) return;
    final load = _load;
    if (load != null && !load.isCompleted) load.complete();
  }

  void didFail(Object error) {
    final load = _load;
    if (load != null && !load.isCompleted) load.completeError(error);
  }

  Future<void> load(Future<void> Function() navigate) async {
    if (_terminated.isCompleted) throw StateError('后台网页进程已退出');
    final load = Completer<void>();
    _load = load;
    unawaited(load.future.then<void>((_) {}, onError: (Object _) {}));
    try {
      await navigate();
      await load.future.timeout(const Duration(seconds: 30));
    } finally {
      if (identical(_load, load)) _load = null;
    }
  }

  /// 建立新的同源文档，清掉旧定时器、脚本和桥状态，保留原生实例与 Cookie。
  Future<void> resetDocument() async {
    const html =
        '<!DOCTYPE html><html><head><meta charset="utf-8">'
        '<link rel="icon" href="data:,"></head>'
        '<body></body></html>';
    await load(
      () => controller.loadData(
        data: html,
        baseUrl: Uri.parse(AppConstants.baseUrl),
      ),
    );
  }

  Future<void> dispose() async {
    await _session.close();
    FrameJankMonitor.logEvent('WEBVIEW', 'SiteRuntime dispose');
    debugPrint('[SiteRuntime] 后台实例已回收');
  }
}
