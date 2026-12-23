import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/webview_render_gone.dart';
import 'package:fluxdo/services/webview_settings.dart';
import 'package:material_ui/material_ui.dart';

class _FakeController extends PlatformInAppWebViewController {
  _FakeController()
    : super.implementation(
        const PlatformInAppWebViewControllerCreationParams(id: 'fake'),
      );

  InAppWebViewController get wrapped =>
      InAppWebViewController.fromPlatform(platform: this);
}

class _HostWidget extends StatefulWidget {
  const _HostWidget({super.key, this.onDiscarded});

  final VoidCallback? onDiscarded;

  @override
  State<_HostWidget> createState() => _HostWidgetState();
}

class _HostWidgetState extends State<_HostWidget>
    with WebViewRenderGoneState<_HostWidget> {
  @override
  void onWebViewDiscarded() {
    widget.onDiscarded?.call();
  }

  @override
  Widget build(BuildContext context) {
    if (webViewRenderGone) {
      return WebViewRenderGoneView(onReload: reloadAfterRenderGone);
    }
    return Text('webview-gen-$webViewGeneration');
  }
}

Widget _wrap(Widget child) => TranslationProvider(
  child: MaterialApp(
    navigatorKey: navigatorKey,
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    supportedLocales: AppLocaleUtils.supportedLocales,
    home: Scaffold(body: child),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('WebViewSettings 预设与 WebViewRenderGone.enable 均开启 useOnRenderProcessGone', () {
    expect(WebViewSettings.visible.useOnRenderProcessGone, isTrue);
    expect(WebViewSettings.headless.useOnRenderProcessGone, isTrue);
    expect(WebViewSettings.headlessCf.useOnRenderProcessGone, isTrue);

    final custom = WebViewRenderGone.enable(
      InAppWebViewSettings(javaScriptEnabled: false),
    );
    expect(custom.useOnRenderProcessGone, isTrue);
  });

  test('WebViewRenderGone.onGone 统一触发回调', () {
    var called = 0;
    final callback = WebViewRenderGone.onGone('unit_test', () => called++);
    callback(
      _FakeController().wrapped,
      RenderProcessGoneDetail(didCrash: true),
    );
    expect(called, 1);
  });

  testWidgets('WebViewRenderGoneView 支持完整与紧凑模式及无重载按钮模式', (tester) async {
    var reloads = 0;
    await tester.pumpWidget(
      _wrap(WebViewRenderGoneView(onReload: () => reloads++)),
    );
    expect(find.text(S.current.webview_renderGoneTitle), findsOneWidget);
    expect(find.text(S.current.webview_renderGoneMessage), findsOneWidget);
    await tester.tap(find.text(S.current.webview_renderGoneReload));
    expect(reloads, 1);

    await tester.pumpWidget(
      _wrap(WebViewRenderGoneView(compact: true, onReload: () => reloads++)),
    );
    expect(find.text(S.current.webview_renderGoneTitle), findsOneWidget);
    expect(find.text(S.current.webview_renderGoneMessage), findsNothing);
    await tester.tap(find.text(S.current.webview_renderGoneReload));
    expect(reloads, 2);

    await tester.pumpWidget(_wrap(const WebViewRenderGoneView()));
    expect(find.text(S.current.webview_renderGoneTitle), findsOneWidget);
    expect(find.text(S.current.webview_renderGoneReload), findsNothing);
  });

  testWidgets('WebViewRenderGoneState 卸载失效视图、去重丢弃回调并递增代数重建', (
    tester,
  ) async {
    final key = GlobalKey<_HostWidgetState>();
    var discarded = 0;
    await tester.pumpWidget(
      _wrap(_HostWidget(key: key, onDiscarded: () => discarded++)),
    );
    expect(find.text('webview-gen-0'), findsOneWidget);

    // 连续触发两次渲染进程退出，只丢弃一次
    key.currentState!.markWebViewRenderGone();
    key.currentState!.markWebViewRenderGone();
    await tester.pump();
    expect(discarded, 1);
    expect(find.text('webview-gen-0'), findsNothing);
    expect(find.text(S.current.webview_renderGoneTitle), findsOneWidget);

    // 点击重新加载后递增代数并重新挂载
    await tester.tap(find.text(S.current.webview_renderGoneReload));
    await tester.pump();
    expect(find.text('webview-gen-1'), findsOneWidget);
  });
}
