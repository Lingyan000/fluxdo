// 在 Windows 上运行 flutter run -d windows -t test/native/windows_webview_devtools_probe.dart
// 真实 WebView2 回归测试。仅使用临时配置和回环地址，不读取应用的浏览数据。
import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

void _check(bool valid, String message) {
  if (!valid) throw StateError(message);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const SizedBox.shrink());
  try {
    await verifyWindowsDevTools().timeout(const Duration(minutes: 1));
    debugPrint('WebView2 网络事件、脚本对象与进程中断回收测试通过');
    exit(0);
  } catch (error, stack) {
    debugPrint('$error\n$stack');
    exit(1);
  }
}

Future<void> verifyWindowsDevTools() async {
  final profile = await Directory.systemTemp.createTemp('fluxdo_webview_');
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final url = Uri.parse('http://127.0.0.1:${server.port}/');
  server.listen((request) async {
    final response = request.response;
    response.headers.set(HttpHeaders.cacheControlHeader, 'no-store');
    if (request.uri.path == '/') {
      response.headers.add(HttpHeaders.setCookieHeader, 'probe=ok; Path=/');
      response.headers.contentType = ContentType.html;
      response.write('<!doctype html><title>WebView2</title>');
    } else {
      response.headers.contentType = ContentType.text;
      response.write('probe-body');
    }
    await response.close();
  });

  WebViewEnvironment? environment;
  BackgroundWebView? view;
  try {
    environment = await WebViewEnvironment.create(
      settings: WebViewEnvironmentSettings(userDataFolder: profile.path),
    );
    final ready = Completer<WebViewController>();
    final logged = Completer<void>();
    final terminated = Completer<void>();
    view = WebViewPlatform.instance.background(
      WebViewConfig(
        webViewEnvironment: environment,
        initialUrlRequest: URLRequest(url: url),
        onProcessTerminated: (_) {
          if (!terminated.isCompleted) terminated.complete();
        },
        onLoadStop: (controller, loaded) {
          if (!ready.isCompleted && loaded == url) ready.complete(controller);
        },
        onConsoleMessage: (_, message) {
          if (!logged.isCompleted && message.contains('probe-text')) {
            logged.complete();
          }
        },
      ),
    );
    await view.start();
    final controller = await ready.future.timeout(const Duration(seconds: 15));
    await _verifyNetwork(controller, url);
    await _verifyConsole(controller, logged.future);
    await _verifyExceptions(controller);

    // 仅中断临时配置下的本机测试页。绕过控制器对待处理请求的取消，
    // 直接检查渲染进程退出后 Flutter 的原生应答句柄能否被释放。
    _check(await controller.getUrl() == url, '测试页已离开回环地址');
    final channel = MethodChannel('fluxdo/webview/${controller.getViewId()}');
    final reply = channel
        .invokeMethod<String>('cdp', {'method': 'Page.crash', 'params': '{}'})
        .then<void>(
          (_) {},
          onError: (Object error) {
            if (error is! PlatformException ||
                (error.code != 'interrupted' && error.code != 'webview')) {
              throw error;
            }
          },
        );
    await terminated.future.timeout(const Duration(seconds: 10));
    await view.close();
    await reply.timeout(const Duration(seconds: 5));
  } finally {
    await view?.close();
    await environment?.dispose();
    await server.close(force: true);
    // WebView2 退出时短暂占用配置文件。
    for (var attempt = 0; await profile.exists(); attempt++) {
      try {
        await profile.delete(recursive: true);
      } on FileSystemException {
        if (attempt >= 40) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }
}

Future<void> _verifyNetwork(WebViewController controller, Uri url) async {
  final call = controller.callDevToolsProtocolMethod;
  final cookies = await call(
    methodName: 'Network.getCookies',
    parameters: {
      'urls': [url.toString()],
    },
  );
  _check(
    (cookies['cookies'] as List).any((entry) => entry['name'] == 'probe'),
    '没有订阅网络事件时也应能读取 Cookie',
  );

  const response = 'Network.responseReceived';
  const request = 'Network.requestWillBeSent';
  Future<String> fetch() async {
    final received = Completer<String>();
    await controller.addDevToolsProtocolEventListener(
      eventName: response,
      callback: (event) {
        if (!received.isCompleted &&
            event['response']['url'] == url.resolve('body').toString()) {
          received.complete(event['requestId'] as String);
        }
      },
    );
    await controller.addDevToolsProtocolEventListener(
      eventName: request,
      callback: (_) {},
    );
    await controller.removeDevToolsProtocolEventListener(eventName: request);
    final result = await controller.callAsyncJavaScript(
      functionBody: "return await (await fetch('/body')).text();",
    );
    _check(result?.value == 'probe-body', '网页未收到完整响应');
    return received.future.timeout(const Duration(seconds: 5));
  }

  Future<bool> readable(String id) async {
    try {
      final result = await call(
        methodName: 'Network.getResponseBody',
        parameters: {'requestId': id},
      );
      return result?['body'] == 'probe-body';
    } on PlatformException {
      return false;
    }
  }

  final automatic = await fetch();
  _check(await readable(automatic), '仍有网络监听时应保留响应');
  await controller.removeDevToolsProtocolEventListener(eventName: response);
  _check(!await readable(automatic), '移除最后一个自动订阅后仍保留响应');

  await call(methodName: 'Network.enable');
  final manual = await fetch();
  await controller.removeDevToolsProtocolEventListener(eventName: response);
  _check(await readable(manual), '不能关闭调用方显式开启的网络记录');
  await call(methodName: 'Network.disable');
}

Future<void> _verifyConsole(
  WebViewController controller,
  Future<void> logged,
) async {
  final call = controller.callDevToolsProtocolMethod;
  // 让旧消息离开浏览器自身的控制台缓存，再检查调试协议是否仍持有原对象。
  await controller.evaluateJavascript(
    source: '''
      (() => {
        const value = { tag: 'probe' };
        window.probeRef = new WeakRef(value);
        console.log('probe-text', value);
        for (let i = 0; i < 1200; ++i) console.log(i);
      })();
    ''',
  );
  await logged.timeout(const Duration(seconds: 5));
  await call(methodName: 'HeapProfiler.collectGarbage');
  final freed = await controller.evaluateJavascript(
    source: 'window.probeRef.deref() === undefined',
  );
  _check(freed == true, '文本回调完成后调试协议仍持有日志对象');

  const event = 'Runtime.consoleAPICalled';
  final received = Completer<String>();
  await controller.addDevToolsProtocolEventListener(
    eventName: event,
    callback: (data) {
      final args = data['args'] as List;
      if (!received.isCompleted && args.firstOrNull?['value'] == 'probe-raw') {
        received.complete(args.last['objectId'] as String);
      }
    },
  );
  await controller.evaluateJavascript(
    source: "console.log('probe-raw', { count: 42 })",
  );
  final id = await received.future.timeout(const Duration(seconds: 5));
  final properties = await call(
    methodName: 'Runtime.getProperties',
    parameters: {'objectId': id, 'ownProperties': true},
  );
  _check(
    (properties['result'] as List).any(
      (item) => item['name'] == 'count' && item['value']['value'] == 42,
    ),
    '原始控制台事件的订阅者应能继续读取对象',
  );
  await call(methodName: 'Runtime.releaseObject', parameters: {'objectId': id});
  await controller.removeDevToolsProtocolEventListener(eventName: event);
}

Future<void> _verifyExceptions(WebViewController controller) async {
  final call = controller.callDevToolsProtocolMethod;
  final evaluate = controller.evaluateJavascript;
  await evaluate(
    source: '''
      window.errors = [];
      window.failProbe = () => {
        const error = new Error("probe-error");
        window.errors.push(new WeakRef(error));
        throw error;
      };
      window.failProbe();
    ''',
  );
  final result = await controller.callAsyncJavaScript(
    functionBody: 'window.failProbe();',
  );
  _check(result?.error != null, '异步脚本异常仍应传回调用方');
  await controller.callAsyncJavaScript(
    functionBody: '''
      setTimeout(window.failProbe, 0);
      await new Promise(resolve => setTimeout(resolve, 0));
      for (let i = 0; i < 1200; ++i) console.log(i);
    ''',
  );
  await call(methodName: 'HeapProfiler.collectGarbage');
  final freed = await evaluate(
    source: '''
      window.errors.length === 3 &&
        window.errors.every(ref => ref.deref() === undefined)
    ''',
  );
  _check(freed == true, '脚本执行失败或网页未捕获的异常仍持有对象');

  const event = 'Runtime.exceptionThrown';
  final received = Completer<String>();
  await controller.addDevToolsProtocolEventListener(
    eventName: event,
    callback: (data) {
      final error = data['exceptionDetails']?['exception'];
      if (!received.isCompleted &&
          error?['description']?.toString().contains('probe-error') == true) {
        received.complete(error['objectId'] as String);
      }
    },
  );
  await evaluate(source: 'setTimeout(window.failProbe, 0)');
  final id = await received.future.timeout(const Duration(seconds: 5));
  final properties = await call(
    methodName: 'Runtime.getProperties',
    parameters: {'objectId': id, 'ownProperties': true},
  );
  _check(
    (properties['result'] as List).any(
      (item) =>
          item['name'] == 'message' && item['value']['value'] == 'probe-error',
    ),
    '原始异常事件的订阅者应能继续读取错误对象',
  );
  await call(methodName: 'Runtime.releaseObject', parameters: {'objectId': id});
  await controller.removeDevToolsProtocolEventListener(eventName: event);
}
