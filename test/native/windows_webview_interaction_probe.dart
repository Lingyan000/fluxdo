// flutter run -d windows -t test/native/windows_webview_interaction_probe.dart
// 真实 WebView2 输入和文档生命周期检查。只加载本地回环页，使用独立配置。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show ViewFocusEvent, ViewFocusState;

import 'package:flutter/gestures.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

class _FocusLog with WidgetsBindingObserver {
  int losses = 0;

  @override
  void didChangeViewFocus(ViewFocusEvent event) {
    if (event.state == ViewFocusState.unfocused) losses++;
  }
}

void _check(bool ok, String message) {
  if (!ok) throw StateError(message);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await _verify().timeout(const Duration(seconds: 45));
    debugPrint('WebView2 输入、导航和关闭测试通过');
    exit(0);
  } catch (error, stack) {
    debugPrint('$error\n$stack');
    exit(1);
  }
}

Future<void> _verify() async {
  final profile = await Directory.systemTemp.createTemp('webview-input-');
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final entry = Uri.parse('http://127.0.0.1:${server.port}/');
  final posts = <String>[];
  var rejectedHits = 0;
  server.listen((request) async {
    final response = request.response;
    if (request.uri.path == '/cancel') rejectedHits++;
    if (request.uri.path == '/offline') {
      (await response.detachSocket(writeHeaders: false)).destroy();
      return;
    }
    if (request.method == 'POST') {
      posts.add(await utf8.decoder.bind(request).join());
    }
    if (request.uri.path == '/submit') {
      response.statusCode = HttpStatus.seeOther;
      response.headers.set(HttpHeaders.locationHeader, '/done');
    } else {
      response.headers.contentType = ContentType.html;
      response.write('''<!doctype html>
        <style>body{width:3000px;height:3000px}button{position:fixed;inset:0;width:200px;height:160px}</style>
        <button id="b">test</button><script>
          window.clicks = 0;
          window.doubles = 0;
          document.addEventListener('click', () => clicks++);
          document.addEventListener('dblclick', () => doubles++);
          b.onpointerdown = e => {
            window.pressed = e.pointerId;
            b.setPointerCapture(e.pointerId);
          };
        </script>''');
    }
    await response.close();
  });
  final observer = _FocusLog();
  WidgetsBinding.instance.addObserver(observer);
  final token = WebViewKeepAlive();
  WebViewEnvironment? environment;
  try {
    environment = await WebViewEnvironment.create(
      settings: WebViewEnvironmentSettings(userDataFolder: profile.path),
    );
    final ready = Completer<WebViewController>();
    final cancelled = Completer<void>();
    final done = Completer<void>();
    final failed = Completer<void>();
    final starts = <String>[];
    final errors = <Object>[];
    runApp(
      Directionality(
        textDirection: TextDirection.ltr,
        child: WebView(
          config: WebViewConfig(
            webViewEnvironment: environment,
            keepAlive: token,
            initialUrlRequest: URLRequest(url: entry),
            shouldOverrideUrlLoading: (_, action) {
              if (action.request.url?.path != '/cancel') {
                return NavigationActionPolicy.allow;
              }
              cancelled.complete();
              return NavigationActionPolicy.cancel;
            },
            onReceivedError: (_, request, error) {
              errors.add(error.description);
              if (request.isForMainFrame == true &&
                  request.url.path == '/offline') {
                failed.complete();
              }
            },
            onLoadStart: (_, url) => starts.add(url!.path),
            onLoadStop: (controller, url) {
              if (url == entry && !ready.isCompleted) {
                ready.complete(controller);
              }
              if (url?.path == '/done') done.complete();
            },
          ),
        ),
      ),
    );
    final controller = await ready.future;
    await WidgetsBinding.instance.endOfFrame;
    await _input(controller);
    _check(observer.losses == 0, '网页内部交接焦点导致 Flutter 失焦');

    // 网页已经开始等待的调用，不能因应用取消跳转而收到空结果。
    final pending = controller.callAsyncJavaScript(
      functionBody: """
        window.location.href = '/cancel';
        return await new Promise(resolve => window.finish = resolve);
      """,
    );
    await cancelled.future;
    await controller.evaluateJavascript(source: 'window.finish(246); void 0');
    _check((await pending)?.value == 246, '取消跳转时丢失了当前页面的异步结果');
    _check(
      rejectedHits == 0 && starts.length == 1 && errors.isEmpty,
      '取消跳转产生网络请求或加载回调',
    );

    await controller.loadUrl(
      urlRequest: URLRequest(
        url: entry.resolve('/submit'),
        method: 'POST',
        body: utf8.encode('sample=1'),
        headers: const {'Content-Type': 'application/x-www-form-urlencoded'},
      ),
    );
    await done.future;
    _check(posts.length == 1 && posts.single == 'sample=1', 'POST 被重复提交或正文丢失');
    _check(
      starts.join(',') == '/,/done' && errors.isEmpty,
      '重定向应只更换一次文档，收到 $starts $errors',
    );

    // 拦截跳转不能让真正的断网错误也被吞掉。
    await controller.loadUrl(
      urlRequest: URLRequest(url: entry.resolve('/offline')),
    );
    await failed.future;
    _check(errors.length == 1, '网络错误回调次数不符 $errors');
  } finally {
    WidgetsBinding.instance.removeObserver(observer);
    await Future.wait([token.close(), token.close()]);
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    await environment?.dispose();
    await server.close(force: true);
    for (var i = 0; await profile.exists(); i++) {
      try {
        await profile.delete(recursive: true);
      } on FileSystemException {
        if (i >= 50) rethrow;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
  }
}

Future<void> _input(WebViewController controller) async {
  const pos = Offset(70, 60);
  const mouse = PointerDeviceKind.mouse;
  final send = GestureBinding.instance.handlePointerEvent;
  Future<void> settle() =>
      Future<void>.delayed(const Duration(milliseconds: 250));

  Future<void> waitFor(String condition) async {
    for (var i = 0; i < 60; i++) {
      if (await controller.evaluateJavascript(source: condition) == true) {
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    throw StateError('网页未达到预期状态 $condition');
  }

  // WebView2 报告加载结束时，合成视图的第一帧可能还未显示。
  await settle();
  send(const PointerHoverEvent(position: pos, kind: mouse));
  await waitFor("b.matches(':hover')");
  for (final button in [
    kBackMouseButton,
    kForwardMouseButton,
    kPrimaryMouseButton,
  ]) {
    send(
      PointerDownEvent(
        pointer: button,
        position: pos,
        kind: mouse,
        buttons: button,
      ),
    );
    if (button == kPrimaryMouseButton) {
      await waitFor('window.pressed != null && b.hasPointerCapture(pressed)');
      send(PointerCancelEvent(pointer: button, position: pos, kind: mouse));
    } else {
      send(PointerUpEvent(pointer: button, position: pos, kind: mouse));
    }
  }
  await waitFor(
    "clicks === 0 && !b.matches(':active') && !b.hasPointerCapture(pressed)",
  );
  send(const PointerDownEvent(pointer: 20, position: pos, kind: mouse));
  send(const PointerUpEvent(pointer: 20, position: pos, kind: mouse));
  await waitFor('clicks === 1 && doubles === 0');
  send(const PointerScrollEvent(position: pos, scrollDelta: Offset(100, 0)));
  await settle();
  send(const PointerScrollEvent(position: pos, scrollDelta: Offset(0, 100)));
  await settle();
  final sample = await controller.evaluateJavascript(
    source: '[clicks, doubles, scrollX, scrollY]',
  ) as List;
  _check(
    sample.first == 1 &&
        sample[1] == 0 &&
        sample.skip(2).cast<num>().every((d) => d > 0 && d < 250),
    '下一次点击或横纵滚动异常 $sample',
  );
  send(const PointerPanZoomStartEvent(pointer: 21, position: pos));
  send(
    const PointerPanZoomUpdateEvent(
      pointer: 21,
      position: pos,
      pan: Offset(0, 20),
      panDelta: Offset(0, 20),
    ),
  );
  send(const PointerPanZoomEndEvent(pointer: 21, position: pos));
  await settle();
  final after = await controller.evaluateJavascript(source: 'scrollY') as num;
  _check(after > 0 && after < (sample.last as num), '触摸板方向或幅度异常 $after');
}
