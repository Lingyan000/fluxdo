import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';

import '../support/webview_messenger.dart';

void main() {
  final request = URLRequest(
    url: Uri.parse('https://example.test/post'),
    method: 'POST',
    body: Uint8List.fromList([1, 3, 5]),
    headers: const {'X-Test': 'original'},
  );

  Widget page({URLRequest? url, WebViewDocument? data, WebViewEvent? ready}) =>
      WebView(
        config: WebViewConfig(
          initialUrlRequest: url,
          initialData: data,
          onWebViewCreated: ready,
        ),
      );

  for (final scenario in ['正常', '超时', '通道异常']) {
    testWidgets('Windows 创建返回前卸载，初始空文档$scenario后只释放一次', (tester) async {
      final native = WebViewMessenger(TargetPlatform.windows);
      final created = Completer<int>();
      final blank = Completer<void>();
      native.create = (_) => created.future;
      native.respond = (_, call) async {
        if (call.method != 'waitForInitialDocument') return null;
        if (scenario == '通道异常') throw PlatformException(code: 'gone');
        await blank.future;
        return null;
      };
      await tester.pumpWidget(page(url: request));
      expect(
        native.created.values.single.containsKey('initialUrlRequest'),
        isFalse,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      created.complete(31);
      await tester.pump();
      expect(native.calls('waitForInitialDocument').length, 1);
      if (scenario != '通道异常') expect(native.closed, isEmpty);
      if (scenario == '超时') {
        await tester.pump(const Duration(seconds: 3));
        expect(native.closed, [native.id]);
      }
      blank.complete();
      await tester.pump();
      expect(native.closed, [native.id]);
      expect(native.calls('loadUrl'), isEmpty);
    });
  }

  testWidgets('Windows 挂载后只提交一次初始请求，保留 POST 头部和正文', (tester) async {
    final native = WebViewMessenger(TargetPlatform.windows);
    final order = <String>[];
    native.respond = (_, call) {
      if (call.method == 'loadUrl') order.add('loadUrl');
      return null;
    };
    await tester.pumpWidget(
      page(url: request, ready: (_) => order.add('created')),
    );
    await tester.pump();
    await tester.pumpWidget(page(url: request));
    expect(order, ['created', 'loadUrl']);
    expect(native.calls('loadUrl').single.arguments, request.toMap());
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(native.closed, [native.id]);
  });

  for (final file in [true, false]) {
    testWidgets('Windows 本地${file ? '文件' : '内容'}只加载一次', (tester) async {
      final native = WebViewMessenger(TargetPlatform.windows);
      const html = '<p>local</p>';
      final url = Uri.file('C:/test/demo.html', windows: true);
      await tester.pumpWidget(
        file
            ? page(url: URLRequest(url: url))
            : page(data: const WebViewDocument(data: html)),
      );
      await tester.pump();
      final call = native.calls(file ? 'loadUrl' : 'loadData').single;
      expect(
        call.arguments[file ? 'url' : 'data'],
        file ? url.toString() : html,
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(native.closed, [native.id]);
    });
  }
}
