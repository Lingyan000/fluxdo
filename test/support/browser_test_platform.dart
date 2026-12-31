import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

import 'cf_test_platform.dart'
    show CfTestCookieManager, TestView, TestPlatform, TestController;

class BrowserTestPlatform extends TestPlatform {
  final _controllers = <WebViewKeepAlive, BrowserTestController>{};
  final _first = BrowserTestController();
  @override
  BrowserTestController get controller =>
      _controllers[view?.params.keepAlive] ?? _first;
  BrowserTestView? view;
  BrowserTestFindController? findController;
  final cookies = CfTestCookieManager();
  Widget content = const SizedBox.expand();
  int mounts = 0;
  int unmounts = 0;

  @override
  CookieManager createCookieManager(WebViewEnvironment? environment) => cookies;

  @override
  FindInteractionController find(FindResult callback) =>
      findController = BrowserTestFindController(callback);

  @override
  TestView createView(WebViewConfig params) {
    final token = params.keepAlive;
    if (token != null) {
      _controllers.putIfAbsent(
        token,
        () => _controllers.isEmpty ? _first : BrowserTestController(),
      );
    }
    return view = BrowserTestView(
      params,
      child: _MountProbe(platform: this, child: content),
    );
  }
}

class BrowserTestView extends TestView {
  BrowserTestView(super.params, {required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => child;
}

class BrowserTestController extends TestController {
  final released = <WebViewKeepAlive>[];
  final loadRequests = <String>[];
  int loads = 0;
  int defaultDisposals = 0;
  int reloads = 0;
  int stops = 0;
  int backs = 0;
  int forwards = 0;
  bool historyBack = true;
  bool historyForward = false;
  Uint8List? screenshot;
  Future<Uint8List?> Function()? screenshotCallback;
  Future<String?> Function()? titleCallback;
  String currentUrl = 'https://example.com/current';
  String title = '恢复后的标题';
  final handlers = <String, Function>{};
  final evaluated = <String>[];
  Object? Function(String source)? evaluate;
  Future<CallAsyncJavaScriptResult?> Function(String, Map<String, dynamic>)?
  asyncScript;

  @override
  Future<CallAsyncJavaScriptResult?> callAsyncJavaScript({
    required String functionBody,
    Map<String, dynamic> arguments = const {},
  }) async => asyncScript?.call(functionBody, arguments);

  Object get channelId => super.getViewId()!;
  @override
  Object getViewId() => 'browser-test';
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

  final pixelRequests = <({Rect? region, int width, bool unobscured})>[];
  @override
  Future<WebViewPixels?> capturePixels({
    required int width,
    Rect? region,
    bool unobscured = false,
  }) async {
    pixelRequests.add((region: region, width: width, unobscured: unobscured));
    return null;
  }

  final screenshotRequests = <ScreenshotConfiguration?>[];
  @override
  Future<Uint8List?> takeScreenshot({
    ScreenshotConfiguration? screenshotConfiguration,
  }) async {
    screenshotRequests.add(screenshotConfiguration);
    return screenshotCallback != null
        ? await screenshotCallback!()
        : screenshot;
  }

  @override
  Future<Uri?> getUrl() async => Uri.parse(currentUrl);
  @override
  Future<String?> getTitle() async =>
      titleCallback != null ? await titleCallback!() : title;
  @override
  Future<bool> canGoBack() async => historyBack;
  @override
  Future<bool> canGoForward() async => historyForward;
  @override
  Future<int?> getProgress() async => 100;
  @override
  Future<void> loadUrl({
    required URLRequest urlRequest,
    Uri? allowingReadAccessTo,
    Uri? iosAllowingReadAccessTo,
  }) async {
    loads++;
    currentUrl = urlRequest.url.toString();
    loadRequests.add(currentUrl);
  }

  @override
  Future<void> reload() async {
    reloads++;
  }

  @override
  Future<void> stopLoading() async {
    stops++;
  }

  @override
  Future<void> goBack() async {
    backs++;
  }

  @override
  Future<void> goForward() async {
    forwards++;
  }

  @override
  Future<dynamic> evaluateJavascript({required String source}) async {
    evaluated.add(source);
    return evaluate?.call(source);
  }

  @override
  Future<void> disposeKeepAlive(WebViewKeepAlive keepAlive) async {
    released.add(keepAlive);
  }

  @override
  void dispose({bool isKeepAlive = false}) {
    if (!isKeepAlive) defaultDisposals++;
  }
}

class _MountProbe extends StatefulWidget {
  const _MountProbe({required this.platform, required this.child});
  final BrowserTestPlatform platform;
  final Widget child;
  @override
  State<_MountProbe> createState() => _MountProbeState();
}

class _MountProbeState extends State<_MountProbe> {
  @override
  void initState() {
    super.initState();
    widget.platform.mounts++;
  }

  @override
  void dispose() {
    widget.platform.unmounts++;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

class BrowserTestFindController extends FindInteractionController {
  BrowserTestFindController(super.onFindResultReceived) : super.native();
  final queries = <String?>[];
  final directions = <bool>[];
  int clears = 0;
  @override
  Future<void> findAll({String? find}) async {
    queries.add(find);
  }

  @override
  Future<void> findNext({bool forward = true}) async {
    directions.add(forward);
  }

  @override
  Future<void> clearMatches() async {
    clears++;
  }

  void result(int index, int count) =>
      onFindResultReceived(this, index, count, true);
}
