import 'package:flutter/widgets.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/browser_tabs.dart';
import 'package:fluxdo/widgets/browser/app_webview.dart';

import '../support/cf_test_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = CfTestPlatform();
  setUpAll(platform.initialize);
  setUp(platform.reset);

  testWidgets('重挂同一标签只接收新视图的回调，收起不销毁', (tester) async {
    final released = <WebViewKeepAlive>[];
    final tab = BrowserTabSession(
      url: 'https://example.test/',
      release: (token) async => released.add(token),
    );
    final token = tab.keepAlive;
    final calls = <String>[];
    final controller = platform.controller;
    Future<WebViewConfig> mount(String name) async {
      tab.attach();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: buildAppWebView(
            tab: tab,
            initialSettings: WebViewOptions(),
            onWebViewCreated: (_) => calls.add('创建$name'),
            onTitleChanged: (_, title) => calls.add('标题$name'),
            onScrollChanged: (_, x, y) => calls.add('滚动$name'),
          ),
        ),
      );
      final params = platform.webView!.params;
      expect(params.keepAlive, same(token));
      expect(params.dialogLabels?.confirm, isNotEmpty);
      expect(params.dialogLabels?.cancel, isNotEmpty);
      expect(params.shouldInterceptRequest, isNull);
      return params;
    }

    Future<void> detach() async {
      await tester.pumpWidget(const SizedBox.shrink());
      tab.detach();
    }

    final first = await mount('甲');
    first.onWebViewCreated!(controller);
    await detach();
    expect(released, isEmpty);
    final second = await mount('乙');
    for (final params in [first, second]) {
      params.onWebViewCreated!(controller);
      params.onTitleChanged!(controller, '标题');
      params.onScrollChanged!(controller, 1, 2);
    }
    final closing = tab.close();
    second.onTitleChanged!(controller, '迟到');
    expect(calls, ['创建甲', '创建乙', '标题乙', '滚动乙']);
    await detach();
    await closing;
    expect(released, [token]);
  });
}
