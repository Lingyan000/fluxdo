import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/webview_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/browser_tabs.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/services/navigation/browser_dock_observer.dart';
import 'package:fluxdo/widgets/browser/browser_dock_host.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/browser_test_platform.dart';
import '../support/webview_test_resources.dart';

void main() {
  setUp(prepareTestWebViewResources);

  testWidgets('真实浏览器路由收起与恢复共用 token、不重载，并在显式关闭后释放', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    const safeAreaChannel = MethodChannel('com.fluxdo/browser_safe_area');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      safeAreaChannel,
      (_) async => true,
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        safeAreaChannel,
        null,
      );
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final preferences = await SharedPreferences.getInstance();
    final platform = BrowserTestPlatform();
    final previous = WebViewPlatform.instance;
    WebViewPlatform.instance = platform;
    addTearDown(() => WebViewPlatform.instance = previous);
    final tabs = BrowserTabsController();
    final saved = BrowserTabSession(url: platform.controller.currentUrl)
      ..hasWebView = true
      ..initialLoadRequested = true;
    tabs.registerBrowserPage(saved);
    tabs.minimize(saved);
    final observer = BrowserDockObserver();
    final navigator = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(preferences),
          browserTabsProvider.overrideWithValue(tabs),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigator,
            navigatorObservers: [observer],
            builder: (context, child) => BrowserDockHost(
              controller: tabs,
              observer: observer,
              onRestore: (session) =>
                  WebViewPage.restore(navigator.currentState!, session),
              child: child!,
            ),
            home: Navigator(
              onGenerateRoute: (_) => InteractionPageRoute<void>(
                builder: (context) => FluxScaffold(
                  body: FluxButton(
                    variant: FluxButtonVariant.plain,
                    onPressed: () => WebViewPage.openBrowser(context),
                    child: const Text('打开网页'),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开网页'));
    await tester.pumpAndSettle();
    expect(navigator.currentState!.canPop(), isTrue);
    final firstParams = platform.view!.params;
    final token = firstParams.keepAlive;
    firstParams.onWebViewCreated!(platform.controller);
    await tester.pumpAndSettle();
    firstParams.onTitleChanged!(platform.controller, '原页面');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('收起到底部'));
    // 在退出动画尚未完成时尝试恢复，不能再次挂载原生页面。
    await tester.pump();
    expect(tabs.tabs.length, 1);
    var taken = false;
    final pending = tabs.take(tabs.tabs.single).then((session) {
      taken = true;
      return session;
    });
    expect(taken, isFalse);
    // 截图先覆盖一帧，下一帧才启动路由退场。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    final shrinking = tester.getRect(
      find.byKey(const ValueKey('browser-route-surface')),
    );
    expect(shrinking.top, greaterThan(0));
    // 无截图的真实网页平移收起，同恢复一样保留原生视口尺寸。
    expect(shrinking.size, const Size(390, 844));
    await tester.pumpAndSettle();
    final session = (await pending)!;
    expect(platform.controller.released, isEmpty);
    WebViewPage.restore(navigator.currentState!, session);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final expanding = tester.getRect(
      find.byKey(const ValueKey('browser-route-surface')),
    );
    // 没有截图时保持原生网页全尺寸向上展开，方向不因截图失败改变。
    expect(expanding.top, greaterThan(0));
    expect(expanding.left, 0);
    expect(expanding.height, closeTo(844, .001));
    await tester.pumpAndSettle();
    final secondParams = platform.view!.params;
    expect(secondParams.keepAlive, same(token));
    secondParams.onWebViewCreated!(platform.controller);
    await tester.pumpAndSettle();
    expect(platform.controller.loads, 0);
    // 阅读时地址栏显示域名，长按可查看恢复后的完整标题。
    expect(find.byTooltip('恢复后的标题'), findsOneWidget);
    // 后台页面可在收起期间改变标题和历史；恢复后应重新读取这些状态。
    expect(
      tester
          .widget<FluxIconButton>(
            find.ancestor(
              of: find.byTooltip('后退'),
              matching: find.byType(FluxIconButton),
            ),
          )
          .onPressed,
      isNotNull,
    );
    await tester.tap(find.byKey(const ValueKey('browser-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭当前页'));
    await tester.pump();
    expect(
      tester.getSize(find.byKey(const ValueKey('browser-route-surface'))),
      const Size(390, 844),
    );
    await tester.pumpAndSettle();
    expect(tabs.browserPages, isEmpty);
    expect(platform.controller.released, isEmpty);
    await tester.pump(BrowserTabsController.undoDuration);
    expect(platform.controller.released, [token]);
    expect(platform.controller.defaultDisposals, 0);
    // 已卸载的旧回调不会 setState after dispose。
    firstParams.onTitleChanged!(platform.controller, '迟到的标题');
    firstParams.onProgressChanged!(platform.controller, 90);
    await tester.pump();
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    tabs.dispose();
  });
}
