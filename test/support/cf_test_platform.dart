import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/cf_challenge_service.dart';
import 'package:fluxdo/services/cf_clearance_authority.dart';
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';

/// 用内存 Cookie 与可控的平台回调重放验证时序，不访问网站或本机 Cookie。
class CfTestPlatform extends TestPlatform {
  final cookies = CfTestCookieManager();
  @override
  late final CfTestController controller = CfTestController(cookies);
  CfTestWebView? webView;

  Future<void> initialize({String? cookieDirectory}) async {
    WebViewPlatform.instance = this;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => cookieDirectory,
        );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('com.fluxdo/raw_cookie'),
          (call) async {
            if (call.method == 'nukeAllVariants') {
              final args = Map<String, dynamic>.from(call.arguments as Map);
              final name = args['name'] as String?;
              if (name == null) return 0;
              final before = cookies.values.length;
              cookies.values.removeWhere((cookie) => cookie.name == name);
              return before - cookies.values.length;
            }
            return null;
          },
        );
    await CookieJarService().initialize();
    CfChallengeService().refreshRestartCooldownForTesting =
        const Duration(milliseconds: 300);
  }

  Future<void> reset() async {
    CfChallengeService()
      ..cancelPendingRefreshRestartForTesting()
      ..resetRapidRechallengeState();
    cookies.values = [];
    cookies.singleValue = null;
    cookies.readSnapshot = null;
    cookies.readValue = null;
    controller.handlers.clear();
    controller.partitionKey = null;
    controller.documentHtml = '';
    controller.documentComplete = true;
    controller.documentUrl = 'https://linux.do/challenge';
    controller.documentRead = null;
    controller.challengeInterceptor = null;
    controller.pagePaletteScripts.clear();
    controller.pointers.clear();
    controller.tapLocation = null;
    controller.viewId = 7;
    controller.locateCalls = 0;
    webView = null;
    CfClearanceAuthority.instance
      ..debugCookieReader = null
      ..reset();
    await CookieJarService().cookieJar.deleteAll();
  }

  @override
  CookieManager createCookieManager(WebViewEnvironment? environment) => cookies;

  @override
  TestView createView(WebViewConfig params) =>
      webView = CfTestWebView(params, controller.pointers.add);
}

Cookie cfTestCookie(String value) => Cookie(
  name: 'cf_clearance',
  value: value,
  domain: '.linux.do',
  path: '/',
  isSecure: true,
  isHttpOnly: true,
  expiresDate: DateTime.now()
      .add(const Duration(days: 7))
      .millisecondsSinceEpoch,
);

class CfTestCookieManager extends CookieManager {
  List<Cookie> values = [];
  String? singleValue;
  Future<List<Cookie>> Function()? readSnapshot;
  Future<Cookie?> Function(String name)? readValue;

  Future<List<Cookie>> snapshot() async =>
      readSnapshot != null ? await readSnapshot!() : [...values];

  @override
  Future<Cookie?> getCookie({required Uri url, required String name}) async {
    if (readValue != null) return readValue!(name);
    if (name == 'cf_clearance' && singleValue != null) {
      return cfTestCookie(singleValue!);
    }
    for (final cookie in values) {
      if (cookie.name == name) return cookie;
    }
    return null;
  }

  @override
  Future<List<Cookie>> getCookies({required Uri url}) => snapshot();

  @override
  Future<List<Cookie>> getAllCookies() => snapshot();

  @override
  Future<bool> deleteCookie({
    required Uri url,
    required String name,
    String path = '/',
    String? domain,
  }) async {
    values.removeWhere((cookie) => cookie.name == name);
    return true;
  }
}

class CfTestController extends TestController {
  CfTestController(this.cookies);
  final CfTestCookieManager cookies;
  final handlers = <String, Function>{};
  String? partitionKey;
  String documentHtml = '';
  bool documentComplete = true;
  String documentUrl = 'https://linux.do/challenge';
  Future<String>? documentRead;
  String? challengeInterceptor;
  final pagePaletteScripts = <String>[];
  final pointers = <Offset>[];

  /// 自动点击：勾选框定位脚本的返回值与 platform view id
  Object? tapLocation;
  Object? viewId = 7;
  int locateCalls = 0;

  Future<void> widgetEvent(
    String event, {
    Object? code,
    String? frameUrl,
    bool isMainFrame = true,
  }) async {
    final url = Uri.parse(frameUrl ?? documentUrl);
    await handlers['onChallengeWidgetEvent']!(
      JavaScriptHandlerFunctionData(
        isMainFrame: isMainFrame,
        origin: Uri.parse(url.origin),
        requestUrl: url,
        args: [event, code],
      ),
    );
  }

  @override
  void addJavaScriptFrameHandler({
    required String handlerName,
    required JavaScriptFrameHandler callback,
  }) {
    handlers[handlerName] = callback;
  }

  @override
  void addJavaScriptHandler({
    required String handlerName,
    required Function callback,
  }) {
    handlers[handlerName] = callback;
  }

  @override
  Future<dynamic> evaluateJavascript({required String source}) async {
    if (source.contains('onChallengeComplete')) {
      challengeInterceptor = source;
    }
    if (source.contains('document.elementFromPoint')) {
      locateCalls++;
      return tapLocation;
    }
    if (source.contains('window.__fluxdoSetCfPagePalette(')) {
      pagePaletteScripts.add(source);
      return true;
    }
    if (source.contains('JSON.stringify({url: location.href')) {
      return documentRead ??
          jsonEncode({
            'url': documentUrl,
            'ready': documentComplete,
            'html':
                source.contains('ready: document.readyState') ||
                    documentComplete
                ? documentHtml
                : '',
          });
    }
    if (source.contains('document.readyState')) {
      return documentComplete ? documentHtml : '';
    }
    if (source.startsWith('document.documentElement') ||
        source.startsWith('document.body')) {
      return documentHtml;
    }
    return '';
  }

  @override
  Future<Uri?> getUrl() async => Uri.parse(documentUrl);

  @override
  Object? getViewId() => viewId;

  @override
  Future<void> reload() async {}

  @override
  Future<dynamic> callDevToolsProtocolMethod({
    required String methodName,
    Map<String, dynamic>? parameters,
  }) async {
    if (methodName != 'Network.getCookies') return <String, dynamic>{};
    return <String, dynamic>{
      'cookies': [
        for (final cookie in await cookies.snapshot())
          {
            'name': cookie.name,
            'value': cookie.value,
            'domain': cookie.domain,
            'path': cookie.path,
            'secure': cookie.isSecure,
            'httpOnly': cookie.isHttpOnly,
            'expires': cookie.expiresDate! / 1000,
            if (partitionKey != null) 'partitionKey': partitionKey,
          },
      ],
    };
  }
}

class CfTestWebView extends TestView {
  CfTestWebView(super.params, this.onPointer);

  final ValueChanged<Offset> onPointer;

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.opaque,
    onPointerDown: (event) => onPointer(event.localPosition),
    child: const SizedBox.expand(),
  );
}

/// 测试替身只模拟一段真实的挂载生命周期，回调仍然来自应用构造的配置。
abstract class TestPlatform extends WebViewPlatform {
  TestController get controller;
  TestView createView(WebViewConfig params);
  @override
  Widget build(WebViewConfig config) => _Host(this, config);
  @override
  Future<void> release(WebViewKeepAlive token) =>
      controller.disposeKeepAlive(token);
}

abstract class TestController extends WebViewController {
  TestController() : super.test();
  @override
  Future<int?> getFrameRevision() async => null;
  @override
  Future<void> useLowMemoryTarget() async {}
  Future<void> disposeKeepAlive(WebViewKeepAlive keepAlive) async {}
  void dispose({bool isKeepAlive = false}) {}
}

abstract class TestView {
  TestView(this.params);
  final WebViewConfig params;
  Widget build(BuildContext context);
  void dispose() {}
}

class _Host extends StatefulWidget {
  _Host(this.platform, this.config) : super(key: ObjectKey(config.keepAlive));
  final TestPlatform platform;
  final WebViewConfig config;
  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  late final view = widget.platform.createView(widget.config);

  @override
  Widget build(BuildContext context) => view.build(context);
  @override
  void dispose() {
    view.dispose();
    super.dispose();
  }
}
