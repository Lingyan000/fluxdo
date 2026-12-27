import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:qjs/qjs.dart';

import '../../support/webview_messenger.dart';

extension on WebViewMessenger {
  String get bridgeSource => created[id]!['scripts'].first['source'] as String;
  String get proof =>
      RegExp(r'"token":"([^"]+)"').firstMatch(bridgeSource)![1]!;

  Future<Object?> post(
    String type,
    String name,
    String body, {
    String? token,
    bool main = true,
    String origin = 'https://example.test',
    String key = '',
  }) async {
    final header = jsonEncode([token ?? proof, type, 'reply', name, key]);
    final response = await event('message', {
      'body': '$header\n$body',
      'main': main,
      'origin': origin,
      'url': 'https://example.test/path',
    });
    return response.result == null
        ? null
        : jsonDecode(response.result as String);
  }
}

void main() {
  testWidgets('普通页面可全屏，直接承载 iframe 时尊重显式权限，弹窗沿用宿主文案', (tester) async {
    final native = WebViewMessenger(TargetPlatform.linux);
    for (final allow in [null, false, true]) {
      final page = WebViewPlatform.instance.background(
        WebViewConfig(
          initialSettings: WebViewOptions(iframeAllowFullscreen: allow),
          dialogLabels: (confirm: '确定', cancel: '取消'),
        ),
      );
      await page.start();
      final options = native.created[native.id]!['options'] as Map;
      expect(options['elementFullscreen'], allow ?? true);
      expect(options['confirmLabel'], '确定');
      expect(options['cancelLabel'], '取消');
      await page.close();
    }
  });

  testWidgets('页面桥安装后只通知一次，监听器可立即向原生端发消息', (tester) async {
    final native = WebViewMessenger(TargetPlatform.android);
    final page = WebViewPlatform.instance.background(WebViewConfig());
    await page.start();
    final source = native.bridgeSource;
    await page.close();
    final runtime = JSRuntime.create();
    addTearDown(runtime.release);
    runtime.evaluateJavascript('''
      const window = globalThis, top = window, sent = [];
      const crypto = {getRandomValues: value => value};
      class Event { constructor(type) { this.type = type; } }
      window.fluxdoNative = {postMessage: value => sent.push(value)};
      window.dispatchEvent = event => {
        if (event.type === 'flutterInAppWebViewPlatformReady') {
          window.flutter_inappwebview.postText('ready', 1, 'ok');
        }
      };
      $source
      $source
      if (sent.length !== 1 || !sent[0].endsWith('\\nok')) throw Error('bridge not ready');
    ''').release();
  });

  testWidgets('原生的帧、来源和该页面的凭证共同约束桥调用', (tester) async {
    final native = WebViewMessenger(TargetPlatform.android);
    final page = WebViewPlatform.instance.background(
      WebViewConfig(
        initialSettings: WebViewOptions(
          javaScriptHandlersForMainFrameOnly: true,
          javaScriptHandlersOriginAllowList: {r'^https://example\.test$'},
        ),
      ),
    );
    await page.start();
    final calls = <JavaScriptHandlerFunctionData>[];
    final texts = <String, String>{};
    final c = page.controller!;
    c.addJavaScriptFrameHandler(
      handlerName: 'check',
      callback: (data) {
        calls.add(data);
        return data.args;
      },
    );
    c.addJavaScriptTextHandler(
      handlerName: 'text',
      callback: (key, body) {
        texts[key] = body;
      },
    );
    expect(await native.post('call', 'check', '[]', token: 'other'), isNull);
    expect(await native.post('call', 'check', '[{"main":true}]', main: false), [
      'reply',
      false,
      'Frame rejected',
    ]);
    expect(
      await native.post(
        'call',
        'check',
        '[]',
        origin: 'https://example.test.evil',
      ),
      ['reply', false, 'Origin rejected'],
    );
    expect(await native.post('text', 'text', 'body', origin: 'null'), [
      'reply',
      false,
      'Origin rejected',
    ]);
    expect(calls, isEmpty);
    expect(texts, isEmpty);
    expect(await native.post('call', 'check', '[7,"文本"]'), [
      'reply',
      true,
      [7, '文本'],
    ]);
    expect(calls.single.requestUrl.path, '/path');
    expect(calls.single.origin, Uri.https('example.test'));
    final body = '多行\n${'x' * (192 * 1024)}\n结束';
    await native.post('text', 'text', body, key: 'key');
    expect(texts['key'], body);
    expect(await native.post('call', 'unused', '[]'), ['reply', true, null]);
    c.addJavaScriptHandler(
      handlerName: 'broken',
      callback: (_) => throw StateError('私有异常'),
    );
    expect(await native.post('call', 'broken', '[]'), [
      'reply',
      false,
      'Handler failed',
    ]);
    await page.close();
  });

  testWidgets('导航后旧脚本、畸形结果和重复回执不影响新文档', (tester) async {
    final native = WebViewMessenger(TargetPlatform.iOS);
    native.respond = (_, call) => call.method == 'eval' ? 'true' : null;
    final page = WebViewPlatform.instance.background(WebViewConfig());
    await page.start();
    final c = page.controller!;
    Future<CallAsyncJavaScriptResult?> run() =>
        c.callAsyncJavaScript(functionBody: 'return 7');
    String token() =>
        RegExp(r'bridge\.result\("([^"]+)"')
            .firstMatch(native.calls('eval').last.arguments as String)![1]!;
    final previous = run();
    await tester.pump();
    final old = token();
    await native.event('start', 'https://example.test/next');
    expect(await previous, isNull);
    final next = run();
    await tester.pump();
    final fresh = token();
    expect(fresh, isNot(old));
    await native.post('result', old, '[4,null]');
    await native.post('result', fresh, '[]');
    await native.post('result', fresh, '[7,null]');
    await native.post('result', fresh, '[8,null]');
    expect((await next)?.value, 7);
    final lost = Completer<String>();
    native.respond = (_, call) => lost.future;
    final wait = run();
    await tester.pump(const Duration(seconds: 61));
    expect((await wait)?.error, 'timeout');
    lost.complete('true');
    await page.close();
  });

  testWidgets('端口只能转交一次，导航后移除旧端口和回调', (tester) async {
    final native = WebViewMessenger(TargetPlatform.android);
    native.respond = (_, call) => call.method == 'createPort' ? true : null;
    final page = WebViewPlatform.instance.background(WebViewConfig());
    await page.start();
    final c = page.controller!;
    final channel = (await c.createWebMessageChannel())!;
    final target = Uri.https('example.test');
    final data = <Object>[];
    await channel.port1.setWebMessageCallback(
      (message) => data.add(message.data),
    );
    Future<void> transfer() => c.postWebMessage(
      message: WebMessage(data: 'ready', ports: [channel.port2]),
      targetOrigin: target,
    );
    await transfer();
    await expectLater(transfer(), throwsStateError);
    final id = native.calls('createPort').single.arguments;
    await native.event('port', {'id': id, 'data': 'first'});
    await channel.port1.postMessage(
      WebMessage(data: Uint8List.fromList([1, 2])),
    );
    await native.event('start', 'https://example.test/next');
    await native.event('port', {'id': id, 'data': 'stale'});
    channel.dispose();
    await channel.port1.close();
    await channel.port2.close();
    expect(data, ['first']);
    expect(native.calls('port').map((c) => c.arguments['op']), [
      'transfer',
      'send',
      'close',
    ]);
    expect(
      () => channel.port1.postMessage(const WebMessage(data: 'late')),
      throwsStateError,
    );
    await page.close();
  });

  testWidgets('创建端口的原生回执晚于导航，仍然释放旧端口', (tester) async {
    final native = WebViewMessenger(TargetPlatform.android);
    final created = Completer<bool>();
    native.respond = (_, call) =>
        call.method == 'createPort' ? created.future : null;
    final page = WebViewPlatform.instance.background(WebViewConfig());
    await page.start();
    final pending = page.controller!.createWebMessageChannel();
    await tester.pump();
    final id = native.calls('createPort').single.arguments;
    await native.event('start', 'https://example.test/next');
    created.complete(true);
    expect(await pending, isNull);
    await tester.pump();
    final closed = native.calls('port').single.arguments;
    expect(closed['op'], 'close');
    expect(closed['id'], id);
    await page.close();
  });

  for (final platform in TargetPlatform.values.where(
    (p) => p != TargetPlatform.fuchsia,
  )) {
    testWidgets('${platform.name} 只将完整证书挑战交给应用，必须明确同意才能放行', (tester) async {
      final native = WebViewMessenger(platform);
      final received = <ServerTrustChallenge>[];
      ServerTrustAuthResponse? policy;
      final page = WebViewPlatform.instance.background(
        WebViewConfig(
          onReceivedServerTrustAuthRequest: (_, challenge) {
            received.add(challenge);
            return policy;
          },
        ),
      );
      await page.start();
      final certificate = Uint8List.fromList([48, 1, 3]);
      Future<Object?> challenge(Uint8List? der) async => (await native.event(
        'trust',
        {'host': 'example.test', 'port': 8443, 'certificate': der},
      )).result;
      expect(await challenge(null), isNull);
      expect(await challenge(Uint8List(0)), isNull);
      expect(received, isEmpty);
      expect(await challenge(certificate), isNull);
      expect(received.single.host, 'example.test');
      expect(received.single.port, 8443);
      expect(received.single.certificate, certificate);
      policy = ServerTrustAuthResponse.cancel;
      expect(await challenge(certificate), 'cancel');
      policy = ServerTrustAuthResponse.proceed;
      expect(await challenge(certificate), 'proceed');
      await page.close();
    });

    testWidgets('${platform.name} 关闭时中断双向等待，晚到的脚本和导航结果被丢弃', (tester) async {
      final native = WebViewMessenger(platform);
      final decision = Completer<NavigationActionPolicy>();
      final eval = Completer<String>();
      native.respond = (_, call) => call.method == 'eval' ? eval.future : null;
      final page = WebViewPlatform.instance.background(
        WebViewConfig(shouldOverrideUrlLoading: (_, _) => decision.future),
      );
      await page.start();
      final c = page.controller!;
      final first = c.evaluateJavascript(source: '1');
      final second = c.callAsyncJavaScript(functionBody: 'return 2');
      final request = native.event('navigate', {
        'url': 'https://example.test/',
      });
      await tester.pump();
      await page.close();
      expect(await first, isNull);
      expect(await second, isNull);
      expect((await request).result, isNull);
      expect(c.getViewId(), isNull);
      decision.complete(NavigationActionPolicy.allow);
      eval.complete('true');
      await tester.pump();
      expect(native.closed, [native.id]);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Android 渲染进程退出后，自动回收并拒收旧页面事件', (tester) async {
    final native = WebViewMessenger(TargetPlatform.android);
    var count = 0;
    final page = WebViewPlatform.instance.background(
      WebViewConfig(onProcessTerminated: (_) => count++),
    );
    await page.start();
    final c = page.controller!;
    await native.event('terminated', null);
    await tester.pump();
    expect(page.acceptsEvents, isFalse);
    expect(native.closed, [native.id]);
    expect(await c.getTitle(), isNull);
    expect((await native.event('terminated', null)).handled, isFalse);
    await page.close();
    expect(native.closed, [native.id]);
    expect(count, 1);
  });
}
