import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:fluxdo/services/browser_tabs.dart';
import 'package:fluxdo/services/webview/background_webview.dart';

import '../support/webview_messenger.dart';

Widget _page(WebViewConfig config) => Directionality(
  textDirection: TextDirection.ltr,
  child: WebView(config: config),
);

void main() {
  testWidgets('Android 收起的标签丢失渲染进程，恢复时用原地址新建一次', (tester) async {
    final native = WebViewMessenger(TargetPlatform.android);
    final tab = BrowserTabSession(url: 'https://example.test/current');
    Future<void> mount() async {
      await tester.pumpWidget(
        _page(
          WebViewConfig(
            keepAlive: tab.acquireWebView(),
            onWebViewCreated: (controller) {
              if (tab.initialLoadRequested) return;
              tab.initialLoadRequested = true;
              unawaited(
                controller.loadUrl(
                  urlRequest: URLRequest(url: Uri.parse(tab.url)),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
    }

    await mount();
    final original = native.id;
    await tester.pumpWidget(const SizedBox.shrink());
    await native.event('terminated', null);
    await tester.pump();
    expect(native.closed, [original]);
    expect(native.created.length, 1);
    await mount();
    expect(native.id, isNot(original));
    expect(native.calls('loadUrl').map((c) => c.arguments['url']), [
      tab.url,
      tab.url,
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tab.close();
    expect(native.closed, [original, native.id]);
  });

  for (final platform in TargetPlatform.values.where(
    (p) => p != TargetPlatform.fuchsia,
  )) {
    testWidgets('${platform.name} 后台创建中关闭，停掉事件且只释放原实例一次', (tester) async {
      final native = WebViewMessenger(platform);
      final gate = Completer<int>();
      native.create = (_) => gate.future;
      final events = <String>[];
      final session = createBackgroundWebView(
        onWebViewCreated: (_) => events.add('created'),
        onTitleChanged: (_, title) => events.add(title!),
        initialUrlRequest: URLRequest(url: Uri.https('example.test', '/')),
      );
      final launch = session.start();
      expect(session.start(), same(launch));
      await tester.pump();
      expect(native.created.length, 1);
      expect((await native.event('title', '启动')).handled, isTrue);
      final close = session.close();
      expect(session.close(), same(close));
      expect(session.controller, isNull);
      expect((await native.event('title', '迟到')).handled, isFalse);
      await tester.pump();
      expect(native.closed, isEmpty);
      gate.complete(42);
      await launch;
      await close;
      await session.close();
      expect(native.closed, [native.id]);
      expect(native.calls('loadUrl'), isEmpty);
      expect(events, ['启动']);
      expect((await native.event('title', '结束')).handled, isFalse);
    });

    testWidgets('${platform.name} 创建失败解绑事件，后续新会话可正常创建和关闭', (tester) async {
      final native = WebViewMessenger(platform);
      native.create = (_) async => throw PlatformException(code: 'start');
      final first = createBackgroundWebView();
      await expectLater(first.start(), throwsA(isA<PlatformException>()));
      final id = native.id;
      expect((await native.event('title', '迟到')).handled, isFalse);
      await tester.pump();
      expect(native.closed, [id]);
      await first.close();
      await expectLater(first.start(), throwsStateError);
      native.create = null;
      final next = createBackgroundWebView();
      await next.start();
      expect(native.id, isNot(id));
      expect((await native.event('title', '可用')).handled, isTrue);
      await next.close();
      expect(native.closed, [id, native.id]);
    });

    testWidgets('${platform.name} 首次导航提交失败时撤销已创建的保活页', (tester) async {
      final native = WebViewMessenger(platform);
      final token = WebViewKeepAlive();
      native.respond = (_, call) {
        if (call.method == 'loadUrl') throw PlatformException(code: 'load');
        return null;
      };
      await tester.pumpWidget(
        _page(
          WebViewConfig(
            keepAlive: token,
            initialUrlRequest: URLRequest(url: Uri.https('example.test', '/')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 20));
      expect(tester.takeException(), isA<PlatformException>());
      expect(native.closed, [native.id]);
      expect(token.needsReload, isTrue);
      expect((await native.event('title', '迟到')).handled, isFalse);
      await tester.pumpWidget(const SizedBox.shrink());
      await token.close();
      expect(native.closed, [native.id]);
    });

    testWidgets('${platform.name} 收起不投递标题与查找事件，恢复沿用同一网页和历史', (tester) async {
      final native = WebViewMessenger(platform);
      final token = WebViewKeepAlive();
      final events = <int>[];
      Future<void> notify() async {
        await native.event('title', '网页');
        await native.event('found', {'index': 0, 'count': 1, 'done': true});
      }

      for (final host in [1, 2]) {
        await tester.pumpWidget(
          _page(
            WebViewConfig(
              keepAlive: token,
              initialUrlRequest: URLRequest(
                url: Uri.https('example.test', '/$host'),
              ),
              onWebViewCreated: (_) => events.add(host),
              onTitleChanged: (_, _) => events.add(host),
              findInteractionController: FindInteractionController(
                onFindResultReceived: (_, _, _, _) => events.add(host),
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        await notify();
        expect(events, [host, host, host]);
        events.clear();
        await tester.pumpWidget(const SizedBox.shrink());
        await notify();
        expect(events, isEmpty);
        expect(native.closed, isEmpty);
      }
      expect(native.created.length, 1);
      expect(
        native.calls('loadUrl').single.arguments['url'],
        'https://example.test/1',
      );
      await token.close();
      await token.close();
      expect(native.closed, [native.id]);
      expect((await native.event('title', '已释放')).handled, isFalse);
    });

    testWidgets('${platform.name} 普通视图先退出再创建完成，不绑定视图、不导航', (tester) async {
      final native = WebViewMessenger(platform);
      final gate = Completer<int>();
      native.create = (_) => gate.future;
      await tester.pumpWidget(
        _page(
          WebViewConfig(
            initialData: const WebViewDocument(data: '<p>内容</p>'),
            onWebViewCreated: (_) => fail('旧宿主已退出'),
          ),
        ),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      expect(native.closed, isEmpty);
      gate.complete(41);
      await tester.pump();
      expect(native.closed, [native.id]);
      expect(native.calls('loadData'), isEmpty);
      expect(native.calls('active'), isEmpty);
    });
  }

  for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
    testWidgets('${platform.name} 创建中快速重挂只创建一次，其他标签可以独立释放', (tester) async {
      final native = WebViewMessenger(platform);
      final token = WebViewKeepAlive();
      final gate = Completer<int>();
      native.create = (_) => gate.future;
      final ready = <int>[];
      Widget host(int i) => _page(
        WebViewConfig(keepAlive: token, onWebViewCreated: (_) => ready.add(i)),
      );
      await tester.pumpWidget(host(1));
      final id = native.id;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(host(2));
      expect(native.created.keys, [id]);
      native.create = null;
      final other = createBackgroundWebView();
      await other.start();
      await other.close();
      expect(native.closed, [native.id]);
      gate.complete(42);
      await tester.pump();
      expect(ready, [2]);
      await tester.pumpWidget(const SizedBox.shrink());
      await token.close();
      expect(native.closed, [native.id, id]);
    });
  }
}
