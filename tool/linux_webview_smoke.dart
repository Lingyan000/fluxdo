// Linux 原生 WebView 冒烟验证：临时本地 HTTPS 服务，无外网、无账号。
// 运行：dart tool/flutterw.dart run -d linux -t tool/linux_webview_smoke.dart
// 需要 openssl；不安装证书。可通过 FLUXDO_SMOKE_REPORT 指定 JSON 报告路径。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:desktop_multi_window/desktop_multi_window.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart' hide Cookie;

void require(bool value, String message) {
  if (!value) throw StateError(message);
}

// 从真实页面读回结果，避免只验证发给平台的参数，漏掉重复缩放或滚轮增益。
Future<void> checkViewport(GlobalKey key, WebViewController controller) async {
  final context = key.currentContext!;
  final box = context.findRenderObject()! as RenderBox;
  final ratio = View.of(context).devicePixelRatio;
  final point = box.localToGlobal(box.size.center(Offset.zero));
  final now = Stopwatch()..start();
  final viewport = await controller.evaluateJavascript(
    source: '[innerWidth,innerHeight,devicePixelRatio]',
  ) as List;
  require(
    (viewport[0] - box.size.width).abs() <= 1 &&
        (viewport[1] - box.size.height).abs() <= 1 &&
        (viewport[2] - ratio).abs() < 0.01,
    'Viewport mismatch $viewport for ${box.size} at $ratio',
  );
  void send(PointerEvent e) => GestureBinding.instance.handlePointerEvent(e);
  const mouse = ui.PointerDeviceKind.mouse;
  send(PointerHoverEvent(kind: mouse, position: point, timeStamp: now.elapsed));
  send(
    PointerDownEvent(
      pointer: 710,
      kind: mouse,
      position: point,
      timeStamp: now.elapsed,
      buttons: kPrimaryMouseButton,
    ),
  );
  send(
    PointerUpEvent(
      pointer: 710,
      kind: mouse,
      position: point,
      timeStamp: now.elapsed,
    ),
  );
  send(
    PointerScrollEvent(
      kind: mouse,
      position: point,
      timeStamp: now.elapsed,
      scrollDelta: const Offset(32, 53),
    ),
  );
  final limit = now.elapsed + const Duration(seconds: 3);
  List? observed;
  do {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    observed = await controller.evaluateJavascript(
      source: '[window.hit, ...window.wheel, scrollX, scrollY]',
    ) as List?;
    if (observed != null && observed.length == 5 && observed.last == 53) break;
  } while (now.elapsed < limit);
  // Wayland 连续轴最小单位为 1/256，事件允许一个刻度的舍入，实际位移必须精确。
  require(
    observed != null &&
        observed.length == 5 &&
        observed.first == true &&
        (observed[1] - 32).abs() <= 2.5 / 256 &&
        (observed[2] - 53).abs() <= 2.5 / 256 &&
        observed[3] == 32 &&
        observed[4] == 53,
    'Unexpected click or wheel result $observed',
  );
  require(
    (await controller.getFrameRevision() ?? 0) > 0,
    'No frames presented',
  );
  for (final format in [CompressFormat.png, CompressFormat.jpeg]) {
    final bytes = await controller.takeScreenshot(
      screenshotConfiguration: ScreenshotConfiguration(
        rect: const Rect.fromLTWH(20, 20, 100, 50),
        snapshotWidth: 80,
        compressFormat: format,
      ),
    );
    require(bytes != null && bytes.isNotEmpty, 'Empty $format snapshot');
    final codec = await ui.instantiateImageCodec(bytes!);
    final frame = await codec.getNextFrame();
    try {
      require(
        frame.image.width == 80 && frame.image.height == 40,
        'Wrong $format snapshot size',
      );
    } finally {
      frame.image.dispose();
      codec.dispose();
    }
  }
}

// 交替验证播放动画时直接关窗，以及先关闭网页再销毁 Flutter 引擎。
Future<void> runChild(WindowController window) async {
  const controls = MethodChannel('com.fluxdo/mini_app_window_controls');
  final url = Uri.parse(window.arguments);
  final session = url.fragment == 'close-page' ? WebViewKeepAlive() : null;
  final loaded = Completer<WebViewController>();
  try {
    await controls.invokeMethod<void>('show');
    runApp(
      Directionality(
        textDirection: TextDirection.ltr,
        child: WebView(
          config: WebViewConfig(
            keepAlive: session,
            initialData: WebViewDocument(
              baseUrl: url.removeFragment(),
              data: '''<!doctype html><body><script>
                requestAnimationFrame(function paint(t) {
                  document.body.style.backgroundColor = 'hsl(' + t + ',80%,50%)';
                  requestAnimationFrame(paint);
                });
              </script>''',
            ),
            onLoadStop: (c, _) {
              if (!loaded.isCompleted) loaded.complete(c);
            },
          ),
        ),
      ),
    );
    final page = await loaded.future.timeout(const Duration(seconds: 10));
    for (var i = 0; i < 100; i++) {
      if ((await page.getFrameRevision() ?? 0) > 2) {
        await page.evaluateJavascript(
          source:
              'document.cookie = "childSmoke=${window.windowId}; path=/; Secure"',
        );
        if (session != null) {
          runApp(const SizedBox.shrink());
          await WidgetsBinding.instance.endOfFrame;
          await session.close();
        }
        return;
      }
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  } finally {
    await controls.invokeMethod<void>('close');
  }
}

Future<void> checkChildWindows(Uri url, WebViewController main) async {
  // 比较相同窗口数下的共享画面缓冲区，避免把进程堆的空闲内存算成泄漏。
  int buffers() =>
      File('/proc/self/maps')
          .readAsLinesSync(encoding: latin1)
          .where((line) => line.contains('/memfd:gdk-wayland'))
          .length;
  final rounds = int.parse(Platform.environment['FLUXDO_SMOKE_WINDOWS'] ?? '4');
  require(rounds > 0, 'FLUXDO_SMOKE_WINDOWS must be positive');
  final before = buffers();
  for (var round = 0; round < rounds; round++) {
    final page = round.isOdd ? url.replace(fragment: 'close-page') : url;
    final child = await WindowController.create(
      WindowConfiguration(arguments: page.toString()),
    );
    final timer = Stopwatch()..start();
    while ((await WindowController.getAll()).any(
      (w) => w.windowId == child.windowId,
    )) {
      require(timer.elapsed.inSeconds < 15, 'Child window did not close');
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    require(
      await main.evaluateJavascript(
            source: 'document.cookie.includes("childSmoke=${child.windowId}")',
          ) ==
          true,
      'Child did not render or the shared session was lost',
    );
  }
  // 允许主窗口在换帧时多持有一块缓冲区，等最后一个窗口完成异步销毁。
  final timer = Stopwatch()..start();
  var after = buffers();
  while (after > before + 1 && timer.elapsed.inSeconds < 3) {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    after = buffers();
  }
  stdout.writeln('SMOKE windows=$rounds shared buffers=$before -> $after');
  require(after <= before + 1, 'Shared window buffers accumulated');
  await CookieManager.instance().deleteCookie(url: url, name: 'childSmoke');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final window = await WindowController.fromCurrentEngine();
  if (window.arguments.isNotEmpty) return runChild(window);
  await window.show();
  runApp(
    const AppWindow(
      home: FluxScaffold(body: Center(child: Text('Linux WebView validation'))),
    ),
  );
  final checks = <String>[];
  Directory? directory;
  HttpServer? server;
  BackgroundWebView? view;
  var exitCode = 0;
  try {
    directory = await Directory.systemTemp.createTemp('fluxdo-tls-smoke-');
    final cert = '${directory.path}/cert.pem';
    final key = '${directory.path}/key.pem';
    final issued = await Process.run('openssl', [
      'req',
      '-x509',
      '-newkey',
      'rsa:2048',
      '-nodes',
      '-days',
      '1',
      '-subj',
      '/CN=localhost',
      '-addext',
      'subjectAltName=IP:127.0.0.1,DNS:localhost',
      '-keyout',
      key,
      '-out',
      cert,
    ]);
    require(issued.exitCode == 0, 'Test certificate generation failed');
    final derResult = await Process.run('openssl', [
      'x509',
      '-in',
      cert,
      '-outform',
      'DER',
    ], stdoutEncoding: null);
    final expectedDer = (derResult.stdout as List<int>);
    final security = SecurityContext()
      ..useCertificateChain(cert)
      ..usePrivateKey(key);
    server = await HttpServer.bindSecure(
      InternetAddress.loopbackIPv4,
      0,
      security,
    );
    var requests = 0;
    server.listen((request) async {
      requests++;
      stdout.writeln('SMOKE HTTP ${request.uri}');
      request.response.headers.contentType = ContentType.html;
      request.response.cookies.add(
        Cookie('serverSmoke', 'present')
          ..path = '/'
          ..secure = true
          ..httpOnly = false,
      );
      if (request.uri.path == '/frame-redirect') {
        request.response.statusCode = HttpStatus.found;
        request.response.headers.set('Location', '/frame-redirected');
      } else if (request.uri.path.startsWith('/frame')) {
        request.response.write('''<!doctype html><title>Frame</title>
<button onclick="parent.postMessage('clicked', location.origin)">Interact</button>
<script>parent.postMessage(location.pathname, location.origin);</script>''');
      } else {
        request.response.write(
          '<!doctype html><title>FluxDO TLS smoke</title><body>HTTPS loaded</body>',
        );
      }
      await request.response.close();
    });
    final url = Uri.parse('https://127.0.0.1:${server.port}/');
    void validateChallenge(ServerTrustChallenge challenge) {
      final space = challenge;
      require(
        space.host == '127.0.0.1' && space.port == server!.port,
        'Host/port changed',
      );
      require(space.certificate?.isNotEmpty == true, "TLS certificate missing");
      require(
        listEquals(space.certificate, expectedDer),
        'DER certificate changed',
      );
    }

    final rejected = Completer<void>();
    view = WebViewPlatform.instance.background(
      WebViewConfig(
        initialUrlRequest: URLRequest(url: url),
        onReceivedServerTrustAuthRequest: (_, challenge) async {
          try {
            validateChallenge(challenge);
            if (!rejected.isCompleted) rejected.complete();
          } catch (e, s) {
            if (!rejected.isCompleted) rejected.completeError(e, s);
          }
          return ServerTrustAuthResponse.cancel;
        },
      ),
    );
    await view.start();
    await rejected.future.timeout(const Duration(seconds: 20));
    await Future<void>.delayed(const Duration(seconds: 2));
    require(requests == 0, 'CANCEL still sent an HTTP request');
    checks.add('TLS CANCEL prevents HTTPS request');
    await view.close();

    final accepted = Completer<void>();
    final loaded = Completer<WebViewController>();
    view = WebViewPlatform.instance.background(
      WebViewConfig(
        initialUrlRequest: URLRequest(url: url),
        initialSettings: WebViewOptions(javaScriptEnabled: true),
        onLoadStart: (_, url) => stdout.writeln('SMOKE START $url'),
        onReceivedError: (_, request, error) =>
            stdout.writeln('SMOKE ERROR ${request.url} $error'),
        onTitleChanged: (controller, title) {
          if (title == 'FluxDO TLS smoke' && !loaded.isCompleted) {
            loaded.complete(controller);
          }
        },
        onReceivedServerTrustAuthRequest: (_, challenge) async {
          try {
            validateChallenge(challenge);
            // Exercise the native callback after its signal-owned URI is gone.
            await Future<void>.delayed(const Duration(milliseconds: 250));
            if (!accepted.isCompleted) accepted.complete();
            return ServerTrustAuthResponse.proceed;
          } catch (e, s) {
            if (!accepted.isCompleted) accepted.completeError(e, s);
            return ServerTrustAuthResponse.cancel;
          }
        },
        onLoadStop: (controller, _) async {
          stdout.writeln(
            'SMOKE STOP title=${await controller.getTitle()} requests=$requests',
          );
          if (await controller.getTitle() == 'FluxDO TLS smoke' &&
              !loaded.isCompleted) {
            loaded.complete(controller);
          }
        },
      ),
    );
    await view.start();
    await accepted.future.timeout(const Duration(seconds: 20));
    final controller = await loaded.future.timeout(const Duration(seconds: 20));
    require(requests > 0, 'PROCEED did not load HTTPS');
    checks.add(
      'TLS PROCEED retries HTTPS after async callback; error, host and DER preserved',
    );
    final script = await controller.evaluateJavascript(
      source: "document.cookie = 'jsSmoke=present; Path=/; Secure'; JSON.stringify({title: document.title, answer: 6 * 7, cookies: document.cookie})",
    );
    final decoded = jsonDecode(script as String) as Map;
    require(
      decoded['answer'] == 42 && decoded['title'] == 'FluxDO TLS smoke',
      'JavaScript result wrong',
    );
    require(
      (decoded['cookies'] as String).contains('serverSmoke=present'),
      'Set-Cookie missing from JS',
    );
    checks.add('JavaScript execution and HTTPS Set-Cookie');
    final cookies = await CookieManager.instance().getCookies(url: url);
    require(
      cookies.any(
        (cookie) => cookie.name == 'jsSmoke' && cookie.value == 'present',
      ),
      'JS cookie missing from native cookie store',
    );
    checks.add('Native CookieManager reads JavaScript cookie');
    final visibleLoaded = Completer<void>();
    final viewport = GlobalKey();
    final childId = Completer<int>();
    final retained = WebViewKeepAlive();
    final frameResponses = <String>[];
    final blockedNavigation = Completer<void>();
    WebViewController? visibleController;
    runApp(
      AppWindow(
        home: FluxScaffold(
          body: WebView(
            key: viewport,
            config: WebViewConfig(
              initialSettings: WebViewOptions(
                disallowOverScroll: true,
                supportMultipleWindows: true,
                javaScriptCanOpenWindowsAutomatically: true,
              ),
              onCreateWindow: (_, action) async {
                if (childId.isCompleted) return false;
                childId.complete(action.windowId);
                return true;
              },
              keepAlive: retained,
              onWebViewCreated: (controller) async {
                visibleController = controller;
                try {
                  await controller.loadData(
                    data: '''<!doctype html><title>FluxDO TLS smoke</title>
<script>
window.frameMessages = [];
addEventListener('message', event => {
  if (event.origin === location.origin) frameMessages.push(event.data);
});
</script>
<style>
html{overscroll-behavior:none!important}
body{width:300vw;height:300vh}
#target{position:fixed;left:50%;top:50%;transform:translate(-50%,-50%);z-index:1}
</style>
<body>Retained mini app host
<button id="target" onclick="window.hit = true">Center</button>
<script>
window.wheel = [];
addEventListener('wheel', event => { window.wheel = [event.deltaX, event.deltaY]; });
</script>
<iframe src="/frame-unnamed"></iframe>
<iframe name="named-frame" src="/frame-redirect"></iframe>
<a id="leave" href="/outside">Leave host</a></body>''',
                    baseUrl: url,
                    historyUrl: url,
                  );
                } catch (error, stack) {
                  if (!visibleLoaded.isCompleted) {
                    visibleLoaded.completeError(error, stack);
                  }
                }
              },
              // WebKitGTK 到响应阶段才准确标识主框架，覆盖无名和重定向的 iframe。
              shouldOverrideUrlLoading: (_, action) async =>
                  {
                    'https',
                    'http',
                    'about',
                    'blob',
                    'data',
                  }.contains(action.request.url?.scheme)
                  ? NavigationActionPolicy.allow
                  : NavigationActionPolicy.cancel,
              onNavigationResponse: (_, response) async {
                final path = response.response.url?.path;
                if (response.isForMainFrame == true) {
                  if (path == '/outside' && !blockedNavigation.isCompleted) {
                    blockedNavigation.complete();
                  }
                  return NavigationResponseAction.cancel;
                }
                if (path != null) frameResponses.add(path);
                return NavigationResponseAction.allow;
              },
              onLoadStop: (controller, _) async {
                final title = await controller.evaluateJavascript(
                  source: 'document.title',
                );
                if (title == 'FluxDO TLS smoke' && !visibleLoaded.isCompleted) {
                  visibleLoaded.complete();
                }
              },
            ),
          ),
        ),
      ),
    );
    await visibleLoaded.future.timeout(const Duration(seconds: 20));
    checks.add(
      'Visible retained WebView loads HTML with HTTPS origin and receives callbacks',
    );
    require(
      await visibleController!.evaluateJavascript(source: 'location.origin') ==
          url.origin,
      'loadData lost the HTTPS origin',
    );
    require(
      frameResponses.contains('/frame-unnamed') &&
          frameResponses.contains('/frame-redirected'),
      'WebKitGTK response callback misclassified an iframe: $frameResponses',
    );
    final frameMessages = jsonDecode(
      await visibleController!.evaluateJavascript(
        source: 'JSON.stringify(window.frameMessages)',
      ) as String,
    ) as List;
    require(
      frameMessages.contains('/frame-unnamed') &&
          frameMessages.contains('/frame-redirected'),
      'Iframe scripts did not reach their host: $frameMessages',
    );
    await visibleController!.evaluateJavascript(
      source: "document.querySelector('iframe').contentDocument.querySelector('button').click()",
    );
    for (var attempt = 0; attempt < 50; attempt++) {
      if (await visibleController!.evaluateJavascript(
            source: "window.frameMessages.includes('clicked')",
          ) ==
          true) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    require(
      await visibleController!.evaluateJavascript(
            source: "window.frameMessages.includes('clicked')",
          ) ==
          true,
      'Iframe interaction did not reach the host',
    );
    checks.add(
      'Unnamed and redirected iframes load, execute and exchange messages',
    );
    await visibleController!.evaluateJavascript(
      source: "document.querySelector('#leave').click()",
    );
    await blockedNavigation.future.timeout(const Duration(seconds: 20));
    await Future<void>.delayed(const Duration(milliseconds: 200));
    require(
      await visibleController!.evaluateJavascript(
            source: "Array.isArray(window.frameMessages)",
          ) ==
          true,
      'External main-frame navigation replaced the host',
    );
    checks.add(
      'Main-frame navigation is cancelled without blocking iframe navigation',
    );
    // 子窗口在原生侧同步创建。接管前暂停首次请求，确保宿主能收到首次提交。
    await visibleController!.evaluateJavascript(
      source: "window.open('/popup', '_blank'); true",
    );
    final childReady = Completer<void>();
    final child = WebViewPlatform.instance.background(
      WebViewConfig(
        windowId: await childId.future.timeout(const Duration(seconds: 10)),
        onLoadStop: (_, uri) {
          if (uri?.path == '/popup' && !childReady.isCompleted) {
            childReady.complete();
          }
        },
      ),
    );
    try {
      await child.start();
      await childReady.future.timeout(const Duration(seconds: 10));
      require(
        await child.controller!.evaluateJavascript(source: '!!window.opener') ==
            true,
        'Popup lost its opener',
      );
    } finally {
      await child.close();
    }
    checks.add(
      'Related window keeps its opener and delivers the first navigation',
    );
    await checkViewport(viewport, visibleController!);
    checks.add('Viewport, pointer, wheel and PNG/JPEG snapshots');
    await checkChildWindows(url, visibleController!);
    checks.add(
      'Independent windows close during animation and retain shared cookies',
    );
    await visibleController!.evaluateJavascript(
      source: 'window.retainedValue = 73',
    );
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    // Let the platform-view dispose message put the native view into its cache.
    await Future<void>.delayed(const Duration(milliseconds: 200));
    final restored = Completer<WebViewController>();
    runApp(
      AppWindow(
        home: FluxScaffold(
          body: WebView(
            config: WebViewConfig(
              keepAlive: retained,
              onWebViewCreated: restored.complete,
            ),
          ),
        ),
      ),
    );
    final restoredController = await restored.future.timeout(
      const Duration(seconds: 20),
    );
    require(
      await restoredController.evaluateJavascript(
            source: 'window.retainedValue',
          ) ==
          73,
      'Retained JavaScript state lost after remount',
    );
    require(
      await restoredController.getTitle() == 'FluxDO TLS smoke',
      'Retained controller lost native channel',
    );
    checks.add(
      'Retained WebView restores its document, JavaScript state and native channel',
    );
    runApp(const SizedBox.shrink());
    await WidgetsBinding.instance.endOfFrame;
    await Future<void>.delayed(const Duration(milliseconds: 200));
    await retained.close();
    await CookieManager.instance().deleteCookie(url: url, name: 'jsSmoke');
    await CookieManager.instance().deleteCookie(url: url, name: 'serverSmoke');
    await view.close();
    view = null;
  } catch (error, stack) {
    exitCode = 1;
    checks.add('FAIL: $error\n$stack');
  } finally {
    await view?.close();
    await server?.close(force: true);
    await directory?.delete(recursive: true);
    final report = jsonEncode({'passed': exitCode == 0, 'checks': checks});
    stdout.writeln('FLUXDO_WEBVIEW_SMOKE $report');
    final reportPath = Platform.environment['FLUXDO_SMOKE_REPORT'];
    if (reportPath != null) await File(reportPath).writeAsString(report);
    exit(exitCode);
  }
}
