import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/gestures.dart'
    show kMiddleMouseButton, kSecondaryMouseButton, PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/webview_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/web_history_provider.dart';
import 'package:fluxdo/services/browser_navigation.dart';
import 'package:fluxdo/services/browser_safe_area.dart';
import 'package:fluxdo/services/browser_tabs.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/browser/browser_entry_scope.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/navigation/browser_dock_observer.dart';
import 'package:fluxdo/services/network/cookie/cookie_store_observer.dart';
import 'package:fluxdo/services/network/cookie/webview_cookie_priming.dart';
import 'package:fluxdo/widgets/browser/browser_dock_host.dart';
import 'package:fluxdo/widgets/browser/browser_tab_overview.dart';
import 'package:fluxdo/widgets/browser/browser_toolbar.dart';
import 'package:fluxdo/widgets/browser/browser_dock_motion.dart';
import 'package:fluxdo/widgets/browser/browser_web_viewport.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';
import '../helpers/preview_fonts.dart';
import '../support/browser_test_platform.dart';
import '../support/cf_test_platform.dart';
import '../support/webview_test_resources.dart';

const _url = 'https://example.com/current';
final _address = find.byKey(const ValueKey('browser-address-input'));
final _display = find.byKey(const ValueKey('browser-address-display'));

class _Harness {
  final platform = BrowserTestPlatform();
  final tabs = BrowserTabsController();
  final observer = BrowserDockObserver();
  late final GlobalKey<NavigatorState> navigator;
  final boundary = GlobalKey();
  final nativeBoundary = GlobalKey();
  int backgroundLayouts = 0;
  late SharedPreferences preferences;

  WebViewConfig get callbacks => platform.view!.params;

  Future<void> mount(
    WidgetTester tester, {
    Size size = const Size(390, 844),
    double textScale = 1,
    bool reduceMotion = false,
    bool startPage = false,
    bool withToast = false,
    bool desktop = false,
    Brightness brightness = Brightness.light,
    List<Map<String, String>>? history,
  }) async {
    PlatformUtils.debugDesktopOverride = desktop;
    navigator = withToast ? navigatorKey : GlobalKey<NavigatorState>();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({
      'web_bookmarks': jsonEncode([
        {
          'url': 'https://flutter.dev/',
          'title': 'Flutter 开发文档',
          'createdAt': '2026-11-08T10:00:00',
        },
      ]),
      'web_history_items': jsonEncode(
        history ??
            [
              {
                'url': 'https://dart.dev/',
                'title': 'Dart 语言指南',
                'visitedAt': '2026-11-08T09:00:00',
              },
            ],
      ),
    });
    preferences = await SharedPreferences.getInstance();
    WebViewPlatform.instance = platform;
    platform.content = RepaintBoundary(
      key: nativeBoundary,
      child: const _PreviewArticle(),
    );
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: ProviderScope(
          overrides: [
            sharedPreferencesProvider.overrideWithValue(preferences),
            browserTabsProvider.overrideWithValue(tabs),
          ],
          child: TranslationProvider(
            child: AppWindow(
              debugShowCheckedModeBanner: false,
              theme: FluxThemeData.standard(
                extensions: [const AppRouteTransitions(
                  builders: {
                    TargetPlatform.android:
                        PredictiveBackCupertinoPageTransitionsBuilder(),
                  },
                )],
                fontFamily: 'MiSans',
                colorScheme: buildSeedPalette(
                  seedColor: const Color(0xff326b52),
                  brightness: brightness,
                ),
              ),
              navigatorKey: navigator,
              navigatorObservers: [observer],
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(context).copyWith(
                  textScaler: TextScaler.linear(textScale),
                  disableAnimations: reduceMotion,
                ),
                child: BrowserDockHost(
                  controller: tabs,
                  observer: observer,
                  onRestore: (session) =>
                      WebViewPage.restore(navigator.currentState!, session),
                  child: child!,
                ),
              ),
              home: FluxScaffold(
                key: const ValueKey('browser-test-background'),
                body: LayoutBuilder(
                  builder: (context, constraints) {
                    backgroundLayouts++;
                    return Center(
                      child: BrowserEntryScope.topic(
                        child: Builder(
                          builder: (context) => FluxButton(
                            variant: FluxButtonVariant.plain,
                            onPressed: () => startPage
                                ? WebViewPage.openBrowser(context)
                                : WebViewPage.open(context, _url),
                            child: const Text('打开网页'),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开网页'));
    await tester.pumpAndSettle();
    if (startPage) return;
    callbacks.onWebViewCreated!(platform.controller);
    await tester.pumpAndSettle();
    expect(platform.controller.loadRequests, [_url]);
    // 后续断言只统计打开页面之后发生的导航。
    platform.controller.loadRequests.clear();
    platform.controller.loads = 0;
    start(_url);
    await finish(tester);
  }

  void start(String url) {
    platform.controller.currentUrl = url;
    callbacks.onLoadStart!(platform.controller, Uri.parse(url));
  }

  Future<void> finish(WidgetTester tester) async {
    callbacks.onLoadStop!(
      platform.controller,
      Uri.parse(platform.controller.currentUrl),
    );
    await tester.pump();
    CookieStoreObserver.instance.resetForTest();
    await tester.pumpAndSettle();
  }

  Future<void> search(WidgetTester tester, String query) async {
    await tester.tap(_display);
    await tester.pumpAndSettle();
    await tester.enterText(_address, query);
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();
  }

  void fail({String? url, bool mainFrame = true, WebResourceErrorType? type}) {
    callbacks.onReceivedError!(
      platform.controller,
      WebResourceRequest(
        url: Uri.parse(url ?? platform.controller.currentUrl),
        isForMainFrame: mainFrame,
      ),
      WebResourceError(
        type: type ?? WebResourceErrorType.hostLookup,
        description: 'test connection failure',
      ),
    );
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    CookieStoreObserver.instance.resetForTest();
    tabs.dispose();
  }

  Future<void> capture(WidgetTester tester, String name) async {
    await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final directory = Directory(
        const String.fromEnvironment(
          'BROWSER_CAPTURE_DIR',
          defaultValue: '.artifacts/browser-motion/previews',
        ),
      )..createSync(recursive: true);
      await File('${directory.path}/$name.png')
          .writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  Future<void> prepareSnapshot(WidgetTester tester) async {
    await tester.runAsync(() async {
      final render =
          nativeBoundary.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final image = await render.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      platform.controller.screenshot = bytes!.buffer.asUint8List();
      image.dispose();
      await precacheImage(
        MemoryImage(platform.controller.screenshot!),
        nativeBoundary.currentContext!,
      );
    });
    // 预览在静止后准备，收起入口不能承担截图和解码工作。
    callbacks.onScrollChanged!(platform.controller, 0, 0);
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(prepareTestWebViewResources);
  const safeAreaChannel = MethodChannel('com.fluxdo/browser_safe_area');
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(safeAreaChannel, (_) async => true);
  });
  tearDown(() {
    PlatformUtils.debugDesktopOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(safeAreaChannel, null);
  });
  setUpAll(() async {
    final directory = await Directory(
      '.artifacts/browser-experience/test-cookies',
    ).create(recursive: true);
    await CfTestPlatform().initialize(cookieDirectory: directory.absolute.path);
    await WebViewCookiePriming.instance.prime(_url);
    CookieStoreObserver.instance.resetForTest();
  });

  testWidgets('桌面起始页最近浏览为空时仍可查看全部历史', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      desktop: true,
      startPage: true,
      size: const Size(1120, 760),
      history: const [],
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    final l = h.navigator.currentContext!.l10n;
    final empty = find.widgetWithText(FluxEmptyState, l.myBrowser_historyEmpty);
    expect(
      tester.widget<FluxEmptyState>(empty).layout,
      FluxEmptyStateLayout.compact,
    );
    final recent = find.ancestor(
      of: find.text(l.webview_recentPages),
      matching: find.byType(Row),
    ).first;
    await tester.tap(
      find.descendant(of: recent, matching: find.text(l.webview_viewAll)),
    );
    await tester.pumpAndSettle();
    expect(find.text(l.myBrowser_history), findsOneWidget);
    expect(
      tester.widget<FluxEmptyState>(empty).layout,
      FluxEmptyStateLayout.standard,
    );
    await h.dispose(tester);
  });

  testWidgets('桌面地址栏和更多菜单同步显示收藏状态，恢复标签页与浏览历史使用不同图标', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      desktop: true,
      withToast: true,
      size: const Size(1120, 760),
    );
    final l10n = h.navigator.currentContext!.l10n;
    final closed = h.tabs.openInBackground(Uri.parse('https://dart.dev/'))!;
    h.tabs.closeBrowserPage(closed, remember: true);
    await tester.pumpAndSettle();

    final star = findAppIcon(AppIcons.star);
    expect(tester.widget<AppIcon>(star).fill, 0);
    await tester.tap(star);
    await tester.pumpAndSettle();
    expect(tester.widget<AppIcon>(star).fill, 1);

    await tester.tap(find.byKey(const ValueKey('browser-menu')));
    await tester.pumpAndSettle();
    expect(tester.widgetList<AppIcon>(star).map((icon) => icon.fill), [1, 1]);
    expect(findAppIcon(AppIcons.history), findsOneWidget);
    expect(findAppIcon(AppIcons.reopenTab), findsOneWidget);
    await tester.tap(find.text(l10n.webview_removeBookmark));
    await tester.pumpAndSettle();
    expect(tester.widget<AppIcon>(star).fill, 0);
    await h.dispose(tester);
  });

  testWidgets('桌面从帖子进入后就地编辑地址，方向键选择收藏，返回与继续浏览保留网页', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(1120, 760));
    final first = h.tabs.lastBrowserPage!;
    final l10n = h.navigator.currentContext!.l10n;
    expect(find.text(l10n.webview_returnToTopic), findsOneWidget);
    expect(find.byType(BrowserBottomToolbar), findsNothing);
    expect(find.byKey(ObjectKey(first)), findsOneWidget);
    await tester.tap(_display);
    await tester.pumpAndSettle();
    final dropdown = find.byKey(const ValueKey('browser-desktop-suggestions'));
    expect(dropdown, findsOneWidget);
    expect(
      tester.getRect(dropdown).top,
      greaterThan(tester.getRect(_address).bottom),
    );
    expect(find.byKey(h.nativeBoundary), findsOneWidget);
    await tester.enterText(_address, 'Flutter');
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(h.platform.controller.loadRequests, ['https://flutter.dev/']);
    expect(dropdown, findsNothing);
    h.start('https://flutter.dev/');
    await h.finish(tester);
    final token = first.keepAlive;
    await tester.tap(find.byKey(const ValueKey('browser-desktop-return')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('browser-desktop-toolbar')), findsNothing);
    expect(find.text('打开网页'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('browser-desktop-resume')));
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage!.keepAlive, same(token));
    expect(find.text(l10n.webview_returnToTopic), findsOneWidget);
    expect(h.platform.controller.loadRequests, ['https://flutter.dev/']);
    await h.dispose(tester);
  });

  testWidgets('桌面后台链接、标签拖动、右键与中键关闭共用一条标签栏', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(1120, 760));
    final first = h.tabs.lastBrowserPage!;
    final handler =
        h.platform.controller.handlers[first.desktopLinks.handlerName]!;
    handler(['file:///']);
    handler(['https://dart.dev/']);
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages, hasLength(2));
    expect(h.tabs.lastBrowserPage, same(first));
    expect(h.platform.controller.loadRequests, isEmpty);
    final background = h.tabs.browserPages.last;
    await tester.tap(find.byKey(const ValueKey('browser-desktop-new')));
    await tester.pumpAndSettle();
    final blank = h.tabs.lastBrowserPage!;
    expect(h.tabs.browserPages, [first, blank, background]);
    expect(tester.widget<FluxTextField>(_address).focusNode!.hasFocus, isTrue);
    final start =
        tester.getCenter(find.byKey(ObjectKey(background))) -
        const Offset(18, 0);
    final end =
        tester.getCenter(find.byKey(ObjectKey(first))) - const Offset(55, 0);
    final mouse = await tester.startGesture(
      start,
      kind: PointerDeviceKind.mouse,
    );
    await mouse.moveBy(const Offset(-24, 0));
    await tester.pump();
    for (var step = 1; step <= 14; step++) {
      await mouse.moveTo(
        Offset.lerp(start - const Offset(24, 0), end, step / 14)!,
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    await mouse.up();
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages.map((page) => page.url).toList(), [
      background.url,
      first.url,
      blank.url,
    ]);
    expect(h.tabs.lastBrowserPage, same(blank));
    Future<void> click(BrowserTabSession tab, int button) async {
      final at = tester.getCenter(find.byKey(ObjectKey(tab)));
      final pointer = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
        buttons: button,
      );
      await pointer.up();
      await tester.pumpAndSettle();
    }

    await click(first, kSecondaryMouseButton);
    await tester.tap(
      find.text(h.navigator.currentContext!.l10n.webview_moveTabLeft),
    );
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages.first, same(first));
    await click(background, kMiddleMouseButton);
    expect(h.tabs.browserPages, [first, blank]);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(background));
    await h.dispose(tester);
  });

  testWidgets('桌面更多菜单和打开的页面都能从入口按住划选', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(1120, 760));
    final first = h.tabs.lastBrowserPage;
    Future<void> choose(String key, Finder option) async {
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(ValueKey(key))),
        kind: PointerDeviceKind.mouse,
      );
      await tester.pumpAndSettle();
      await gesture.moveTo(tester.getCenter(option));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      await gesture.removePointer();
    }

    await tester.tap(_display);
    await tester.pumpAndSettle();
    await choose(
      'browser-menu',
      find.widgetWithText(FluxMenuItem<String>, '新建页面'),
    );
    expect(h.tabs.browserPages, hasLength(2));
    expect(h.tabs.lastBrowserPage, isNot(same(first)));
    await choose(
      'browser-tabs-button',
      find.widgetWithText(FluxCheckedMenuItem<BrowserTabSession>, '恢复后的标题'),
    );
    expect(h.tabs.lastBrowserPage, same(first));
    await h.dispose(tester);
  });

  testWidgets('起始页下拉跟手、反拖和取消均不弹键盘，超过阈值松手后聚焦', (tester) async {
    final h = _Harness();
    await h.mount(tester, startPage: true);
    final origin = find.byKey(const ValueKey('browser-start-search'));
    final initial = tester.getRect(origin);
    final start = initial.center + const Offset(0, 80);
    expect(h.platform.mounts, 0);
    expect(find.text('Flutter 开发文档'), findsOneWidget);
    expect(find.text('Dart 语言指南'), findsOneWidget);
    Future<TestGesture> drag(double dy) async {
      final finger = await tester.startGesture(start);
      await finger.moveBy(const Offset(0, 22));
      await finger.moveBy(Offset(0, dy));
      await tester.pump();
      return finger;
    }

    final short = await drag(32);
    expect(tester.getRect(origin).top, greaterThan(initial.top));
    expect(tester.getRect(origin).width, initial.width);
    expect(
      find.byKey(const ValueKey('browser-address-suggestions')),
      findsNothing,
    );
    expect(tester.testTextInput.isVisible, isFalse);
    await short.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(origin), initial);

    final reversed = await drag(108);
    await reversed.moveBy(const Offset(0, -90));
    await reversed.up();
    await tester.pumpAndSettle();
    expect(_address, findsNothing);
    final cancelled = await drag(112);
    await cancelled.cancel();
    await tester.pumpAndSettle();
    expect(_address, findsNothing);
    final interrupted = await drag(30);
    await interrupted.up();
    await tester.pump(const Duration(milliseconds: 30));
    final resumed = await drag(42);
    await resumed.cancel();
    await tester.pumpAndSettle();
    expect(_address, findsNothing);
    expect(tester.getRect(origin), initial);
    final committed = await drag(100);
    expect(_address, findsOneWidget);
    expect(tester.widget<FluxTextField>(_address).focusNode!.hasFocus, isFalse);
    final scrim = find.byKey(const ValueKey('browser-address-scrim'));
    final previewAlpha = tester.widget<ModalBarrier>(scrim).color!.a;
    expect(previewAlpha, greaterThan(0));
    final previewField = tester.getRect(_address);
    expect(tester.testTextInput.isVisible, isFalse);
    await committed.up();
    await tester.pump();
    expect(
      tester.widget<ModalBarrier>(scrim).color!.a,
      closeTo(previewAlpha, .001),
    );
    expect(tester.getRect(_address), previewField);
    // 输入连接随松手接入，不等待首页归位动画。
    await tester.pump();
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.pumpAndSettle();
    expect(tester.getRect(origin), initial);
    expect(tester.widget<FluxTextField>(_address).focusNode!.hasFocus, isTrue);
    expect(tester.testTextInput.isVisible, isTrue);
    final config = tester.testTextInput.setClientArgs!;
    expect(config['inputType']['name'], 'TextInputType.webSearch');
    expect(config['enableSuggestions'], isTrue);
    expect(config['enableIMEPersonalizedLearning'], isFalse);
    expect(config['obscureText'], isFalse);
    expect(config['autocorrect'], isFalse);
    expect(config['inputAction'], 'TextInputAction.go');
    double caretY() {
      final render = tester
          .state<EditableTextState>(find.byType(EditableText))
          .renderEditable;
      return render
          .localToGlobal(
            render.getLocalRectForCaret(const TextPosition(offset: 0)).center,
          )
          .dy;
    }

    final emptyCaret = caretY();
    expect(emptyCaret, closeTo(tester.getCenter(_address).dy, 4));
    await tester.enterText(_address, 'F');
    await tester.pump();
    expect(caretY(), closeTo(emptyCaret, 1));
    await h.navigator.currentState!.maybePop();
    await tester.pump();
    await tester.pumpAndSettle();
    expect(_address, findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    expect(tester.testTextInput.isVisible, isFalse);
    expect(tester.getRect(origin), initial);
    expect(h.tabs.tabs, isEmpty);
    expect(h.platform.mounts, 0);
    await h.dispose(tester);
  });

  testWidgets('点击起始页搜索时立即聚焦，顶栏和建议连续展开，状态栏与顶栏同色', (tester) async {
    for (final brightness in Brightness.values) {
      final h = _Harness();
      await h.mount(tester, startPage: true, brightness: brightness);
      tester.view.padding = const FakeViewPadding(top: 32);
      tester.view.viewPadding = const FakeViewPadding(top: 32);
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('browser-start-search'));
      final rest = tester.getRect(search);
      await tester.tap(search);
      await tester.pump();
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
      final scrim = find.byKey(const ValueKey('browser-address-scrim'));
      final suggestions = find.byKey(
        const ValueKey('browser-address-panel-clip'),
      );
      expect(tester.widget<ModalBarrier>(scrim).color!.a, 0);
      final clip = tester.renderObject<RenderClipRSuperellipse>(suggestions);
      double visibleHeight() =>
          clip.describeApproximatePaintClip(clip.child!)!.height;
      expect(visibleHeight(), 0);
      final contentSize = clip.size;
      await tester.pump(const Duration(milliseconds: 40));
      final earlyAlpha = tester.widget<ModalBarrier>(scrim).color!.a;
      expect(earlyAlpha, greaterThan(0));
      expect(tester.getRect(search), rest);
      final partialHeight = visibleHeight();
      expect(partialHeight, greaterThan(0));
      await tester.pump(const Duration(milliseconds: 80));
      expect(visibleHeight(), greaterThan(partialHeight));
      await tester.pumpAndSettle();
      expect(visibleHeight(), contentSize.height);
      expect(clip.size, contentSize);
      expect(
        tester.widget<ModalBarrier>(scrim).color!.a,
        greaterThan(earlyAlpha),
      );
      expect(
        tester.getTopLeft(scrim).dy,
        tester.getBottomLeft(find.byType(BrowserToolbar)).dy,
      );
      final bars = tester
          .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
            find.descendant(
              of: find.byType(BrowserToolbar),
              matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
            ),
          )
          .value;
      expect(
        bars.statusBarIconBrightness,
        brightness == Brightness.light ? Brightness.dark : Brightness.light,
      );
      expect(bars.systemStatusBarContrastEnforced, isFalse);
      await h.dispose(tester);
    }
  });

  testWidgets('满额历史在键盘入场时只构建一次，仍能滚动和搜索旧记录', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      startPage: true,
      history: [
        for (var i = 0; i < maxWebHistoryItems; i++)
          {
            'url': 'https://example.com/article/$i',
            'title': '历史网页 $i',
            'visitedAt': '2026-11-08T09:00:00',
          },
      ],
    );
    final panel = find.byKey(const ValueKey('browser-address-panel'));
    var builds = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      previous?.call(element, builtOnce);
      if (element.widget.key == const ValueKey('browser-address-panel')) {
        builds++;
      }
    };
    try {
      await tester.tap(find.byKey(const ValueKey('browser-start-search')));
      await tester.pump();
      final clip = tester.renderObject<RenderClipRSuperellipse>(
        find.byKey(const ValueKey('browser-address-panel-clip')),
      );
      var previousHeight = 0.0;
      for (var frame = 1; frame <= 15; frame++) {
        tester.view.viewInsets = FakeViewPadding(bottom: 288 * frame / 15);
        await tester.pump(const Duration(milliseconds: 16));
        final height = clip.describeApproximatePaintClip(clip.child!)!.height;
        expect(
          height,
          greaterThanOrEqualTo(previousHeight - 1),
          reason: '历史面板不应在键盘入场时先铺满再被顶回去',
        );
        previousHeight = height;
      }
      await tester.pumpAndSettle();
    } finally {
      debugOnRebuildDirtyWidget = previous;
    }
    expect(builds, 1, reason: '键盘动画只需调整可用高度，不改变历史数据');
    final scrollable = find
        .descendant(of: panel, matching: find.byType(Scrollable))
        .first;
    expect(
      tester.state<ScrollableState>(scrollable).position.maxScrollExtent,
      greaterThan(0),
    );
    final last = find.descendant(of: panel, matching: find.text('历史网页 7'));
    await tester.scrollUntilVisible(last, 120, scrollable: scrollable);
    await tester.ensureVisible(last);
    expect(last.hitTestable(), findsOneWidget);
    await tester.enterText(_address, '历史网页 ${maxWebHistoryItems - 1}');
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: panel,
        matching: find.text('example.com/article/${maxWebHistoryItems - 1}'),
      ),
      findsOneWidget,
    );
    await h.dispose(tester);
  });

  testWidgets('编辑区在键盘、安全区和旋转变化后仍保留内容与焦点', (tester) async {
    final h = _Harness();
    await h.mount(tester, startPage: true);
    tester.view.padding = const FakeViewPadding(top: 28, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 28, bottom: 24);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-start-search')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-expand-address')));
    await tester.pumpAndSettle();
    await tester.enterText(_address, '旋转前的输入\n继续编辑');
    await tester.pump();
    final controller = tester.widget<FluxTextField>(_address).controller!;
    final before = controller.value;
    tester.view.physicalSize = const Size(844, 390);
    tester.view.padding = const FakeViewPadding(left: 28, right: 28);
    tester.view.viewPadding = const FakeViewPadding(
      left: 28,
      right: 28,
      bottom: 24,
    );
    tester.view.viewInsets = const FakeViewPadding(bottom: 220);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(controller.value, before);
    expect(tester.widget<FluxTextField>(_address).focusNode!.hasFocus, isTrue);
    final field = tester.getRect(_address);
    expect(field.left, greaterThanOrEqualTo(28));
    expect(field.right, lessThanOrEqualTo(844 - 28));
    expect(
      tester
          .getRect(find.byKey(const ValueKey('browser-expanded-submit')))
          .bottom,
      lessThanOrEqualTo(390 - 220),
    );
    await h.dispose(tester);
  });

  testWidgets('展开和收起共用输入节点，保留多行内容、选区、组合输入与键盘连接', (tester) async {
    final h = _Harness();
    await h.mount(tester, startPage: true);
    await tester.tap(find.byKey(const ValueKey('browser-start-search')));
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 280);
    await tester.pumpAndSettle();
    const value = TextEditingValue(
      text: '第一行搜索内容\n第二行正在输入',
      selection: TextSelection(baseOffset: 11, extentOffset: 15),
      composing: TextRange(start: 11, end: 15),
    );
    final editable = tester.state<EditableTextState>(find.byType(EditableText));
    final controller = tester.widget<FluxTextField>(_address).controller!;
    final connections = tester.testTextInput.log
        .where((call) => call.method == 'TextInput.setClient')
        .length;
    final expandButton = find.byKey(const ValueKey('browser-expand-address'));
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('browser-address-capsule')),
        matching: expandButton,
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('放大输入框'), findsOneWidget);
    final compact = tester.getRect(_address);
    await tester.tap(expandButton);
    await tester.pumpAndSettle();
    tester.testTextInput.updateEditingValue(value);
    await tester.pump();
    final before = controller.value;
    expect(before, value);
    expect(
      tester.state<EditableTextState>(find.byType(EditableText)),
      same(editable),
    );
    expect(controller.value, before);
    expect(tester.widget<FluxTextField>(_address).expands, isTrue);
    expect(tester.getRect(_address).height, greaterThan(compact.height * 3));
    expect(
      tester
          .getRect(find.byKey(const ValueKey('browser-expanded-submit')))
          .bottom,
      lessThanOrEqualTo(844 - 280),
    );
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(find.byKey(const ValueKey('browser-collapse-address')));
    await tester.pump();
    Rect caret() => MatrixUtils.transformRect(
      editable.renderEditable.getTransformTo(null),
      editable.renderEditable.getLocalRectForCaret(controller.selection.extent),
    );
    await tester.pump(const Duration(milliseconds: 211));
    final nearEnd = caret();
    final nearRect = tester.getRect(_address);
    await tester.pump(const Duration(milliseconds: 16));
    final atRest = caret();
    // 最后两帧允许光标跟着仍在收缩的视口移动，额外位移至多一个物理像素。
    final remaining = (nearRect.bottom - tester.getRect(_address).bottom).abs();
    final pixel = 1 / tester.view.devicePixelRatio;
    expect(
      (nearEnd.center - atRest.center).distance,
      lessThanOrEqualTo(remaining + pixel),
    );
    expect(tester.getRect(_address).inflate(1).contains(atRest.center), isTrue);
    expect(atRest.center.dy, closeTo(tester.getCenter(_address).dy, 3));
    await tester.pumpAndSettle();
    expect(caret(), atRest);
    expect(controller.value, before);
    expect(tester.getRect(_address), compact);
    expect(tester.widget<FluxTextField>(_address).focusNode!.hasFocus, isTrue);
    expect(
      tester.state<EditableTextState>(find.byType(EditableText)),
      same(editable),
    );
    expect(
      tester.testTextInput.log
          .where((call) => call.method == 'TextInput.setClient')
          .length,
      connections,
    );
    // 中途反向切换也不能重建输入连接。
    await tester.tap(find.byKey(const ValueKey('browser-expand-address')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    // 操作按钮尚未出现时，可通过系统返回反向收起。
    await h.navigator.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(controller.value, before);
    expect(
      tester.state<EditableTextState>(find.byType(EditableText)),
      same(editable),
    );
    expect(h.platform.mounts, 0);
    await h.dispose(tester);
  });

  testWidgets('展开编辑区返回先收起，清空与提交保持当前页面生命周期', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final token = h.callbacks.keepAlive;
    await tester.tap(_display);
    await tester.pumpAndSettle();
    final longUrl =
        'https://example.com/${List.filled(12, 'section').join('/')}';
    await tester.enterText(_address, longUrl);
    await tester.tap(find.byKey(const ValueKey('browser-expand-address')));
    await tester.pumpAndSettle();
    await h.navigator.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(tester.widget<FluxTextField>(_address).controller!.text, longUrl);
    expect(tester.getSize(_address).height, 48);
    final render = tester
        .state<EditableTextState>(find.byType(EditableText))
        .renderEditable;
    expect(render.maxLines, 1);
    final caret = render.getLocalRectForCaret(
      TextPosition(offset: longUrl.length),
    );
    expect(
      (Offset.zero & render.size).inflate(1).contains(caret.center),
      isTrue,
    );
    expect(tester.widget<FluxTextField>(_address).focusNode!.hasFocus, isTrue);
    await tester.tap(find.byKey(const ValueKey('browser-expand-address')));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('清除'));
    await tester.pump();
    final submit = find.byKey(const ValueKey('browser-expanded-submit'));
    expect(tester.widget<FluxButton>(submit).onPressed, isNull);
    await tester.enterText(_address, '多行搜索\n保留上下文');
    await tester.pump();
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(_address, findsNothing);
    expect(h.callbacks.keepAlive, same(token));
    expect(h.platform.mounts, 1);
    expect(
      Uri.parse(h.platform.controller.loadRequests.single).queryParameters['q'],
      '多行搜索\n保留上下文',
    );
    await h.dispose(tester);
  });

  testWidgets('减少动画时也能从起始页搜索，输入和提交前保持原生视图未创建', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      startPage: true,
      reduceMotion: true,
      size: const Size(320, 640),
      textScale: 1.6,
    );
    await tester.tap(find.byKey(const ValueKey('browser-start-search')));
    await tester.pumpAndSettle();
    await tester.enterText(_address, '搜索测试');
    expect(h.platform.mounts, 0);
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();
    expect(h.platform.mounts, 1);
    h.callbacks.onWebViewCreated!(h.platform.controller);
    await tester.pumpAndSettle();
    expect(
      Uri.parse(h.platform.controller.loadRequests.single).queryParameters['q'],
      '搜索测试',
    );
    expect(tester.takeException(), isNull);
    await h.dispose(tester);
  });

  testWidgets('从网页后退到起始页可前进，改开新网址后替换原前进分支', (tester) async {
    final h = _Harness();
    await h.mount(tester, startPage: true);
    final route = h.observer.currentRoute;
    final original = h.tabs.browserPages.single;
    await tester.tap(find.text('Flutter 开发文档'));
    await tester.pumpAndSettle();
    final controller = h.platform.controller..historyBack = false;
    h.callbacks.onWebViewCreated!(controller);
    await tester.pumpAndSettle();
    h.start(controller.currentUrl);
    await h.finish(tester);
    await h.navigator.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('browser-start-search')), findsOneWidget);
    await tester.tap(find.byTooltip('前进'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<BrowserToolbar>(find.byType(BrowserToolbar)).url,
      'https://flutter.dev/',
    );
    expect(controller.loadRequests, ['https://flutter.dev/']);
    await tester.tap(find.byTooltip('后退'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dart 语言指南'));
    await tester.pumpAndSettle();
    expect(h.observer.currentRoute, same(route));
    expect(h.tabs.browserPages.single, isNot(same(original)));
    expect(original.isClosed, isTrue);
    final next = h.platform.controller;
    h.callbacks.onWebViewCreated!(next);
    await tester.pumpAndSettle();
    expect(next.loadRequests, ['https://dart.dev/']);
    expect(tester.takeException(), isNull);
    await h.dispose(tester);
  });

  testWidgets('最后一页关闭后从页面外撤销，保留原生实例和网址', (tester) async {
    final h = _Harness();
    await h.mount(tester, withToast: true);
    final original = h.tabs.browserPages.single;
    final token = h.callbacks.keepAlive;
    await tester.tap(find.byKey(const ValueKey('browser-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭当前页'));
    await tester.pumpAndSettle();
    expect(find.byType(WebViewPage), findsNothing);
    expect(h.tabs.browserPages, isEmpty);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages.single, same(original));
    expect(h.callbacks.keepAlive, same(token));
    h.callbacks.onWebViewCreated!(h.platform.controller);
    await tester.pumpAndSettle();
    expect(h.platform.controller.loadRequests, isEmpty);
    expect(
      tester.widget<BrowserToolbar>(find.byType(BrowserToolbar)).url,
      _url,
    );
    expect(tester.takeException(), isNull);
    await h.dispose(tester);
  });

  testWidgets('关闭最后一页后已重新进入浏览器，撤销将原页加回已有总览', (tester) async {
    final h = _Harness();
    await h.mount(tester, withToast: true);
    final original = h.tabs.browserPages.single;
    await tester.tap(find.byKey(const ValueKey('browser-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('关闭当前页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('打开网页'));
    await tester.pumpAndSettle();
    final active = h.tabs.lastBrowserPage;
    final route = h.observer.currentRoute;
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(h.observer.currentRoute, same(route));
    expect(h.tabs.browserPages, [original, active]);
    expect(h.tabs.tabs, [original]);
    await h.dispose(tester);
  });

  testWidgets('总览新建、底栏横滑和关闭当前卡片保留同一路由与独立网页', (tester) async {
    final h = _Harness();
    await h.mount(tester, withToast: true);
    final first = h.tabs.browserPages.single;
    final firstController = h.platform.controller;
    final route = h.observer.currentRoute;
    final pages = find.byKey(const ValueKey('browser-tabs-button'));
    await tester.tap(pages);
    await tester.pumpAndSettle();
    expect(find.byType(Dismissible), findsOneWidget);
    await tester.tap(find.text('新建页面'));
    await tester.pumpAndSettle();
    final second = h.tabs.lastBrowserPage!;
    expect(second, isNot(same(first)));
    expect(h.tabs.browserPages, [first, second]);
    expect(h.platform.mounts, 1);
    expect(h.platform.unmounts, 1);
    await tester.tap(find.text('Flutter 开发文档'));
    await tester.pumpAndSettle();
    final secondController = h.platform.controller;
    expect(secondController, isNot(same(firstController)));
    h.callbacks.onWebViewCreated!(secondController);
    await tester.pumpAndSettle();
    expect(secondController.loadRequests, ['https://flutter.dev/']);
    h.start(secondController.currentUrl);
    await h.finish(tester);
    final area = find.byKey(const ValueKey('browser-tab-swipe-area'));
    final interrupted = await tester.startGesture(tester.getCenter(area));
    await interrupted.moveBy(const Offset(24, 0));
    await interrupted.moveBy(const Offset(145, 0));
    await tester.pump();
    await interrupted.cancel();
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(second));
    expect(h.platform.mounts, 2);
    await tester.drag(area, const Offset(156, 0));
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(first));
    expect(h.callbacks.keepAlive, same(first.keepAlive));
    expect(h.platform.controller, same(firstController));
    h.callbacks.onWebViewCreated!(firstController);
    await tester.pumpAndSettle();
    expect(firstController.loadRequests, isEmpty);
    expect(
      tester.widget<BrowserToolbar>(find.byType(BrowserToolbar)).url,
      _url,
    );
    expect(h.observer.currentRoute, same(route));

    await tester.tap(pages);
    await tester.pumpAndSettle();
    Finder card(BrowserTabSession page) => find.byWidgetPredicate(
      (widget) => widget is Dismissible && widget.key == ObjectKey(page),
    );
    await tester.drag(card(first), const Offset(-320, 0));
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages, [second]);
    expect(card(second), findsOneWidget);
    await tester.tap(find.text('撤销'));
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages, [first, second]);
    await tester.tap(card(first));
    await tester.pumpAndSettle();
    expect(h.callbacks.keepAlive, same(first.keepAlive));
    expect(h.observer.currentRoute, same(route));
    expect(tester.takeException(), isNull);
    await h.dispose(tester);
  });

  testWidgets('横滑松手后相邻页面被关闭，当前网页仍可操作', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final current = h.tabs.browserPages.single;
    final neighbor = h.tabs.openInBackground(Uri.parse('https://dart.dev/'))!;
    await tester.pump();
    await tester.drag(
      find.byKey(const ValueKey('browser-tab-swipe-area')),
      const Offset(-150, 0),
    );
    await tester.pump(const Duration(milliseconds: 40));
    h.tabs.closeBrowserPage(neighbor);
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages, [current]);
    expect(h.tabs.lastBrowserPage, same(current));
    expect(h.platform.mounts, 1);
    await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
    await tester.pumpAndSettle();
    expect(find.text('打开的页面'), findsOneWidget);
    await h.dispose(tester);
  });

  for (final reduced in [false, true]) {
    testWidgets('底栏上滑和总览下滑跟手、可撤回，网页保持原实例（减少动画 $reduced）', (tester) async {
      final h = _Harness();
      await h.mount(tester, reduceMotion: reduced);
      final route = h.observer.currentRoute;
      final page = h.tabs.lastBrowserPage;
      final toolbar = find.byKey(const ValueKey('browser-tab-swipe-area'));
      final button = find.byKey(const ValueKey('browser-tabs-button'));
      expect(
        find.descendant(
          of: button,
          matching: findAppIcon(AppIcons.tabs),
        ),
        findsOneWidget,
      );
      expect(find.byTooltip('1 个网页'), findsOneWidget);
      final overview = find.byWidgetPredicate(
        (w) => w is BrowserTabOverview && w.activeTab != null,
      );
      double progress() =>
          tester.widget<BrowserTabOverview>(overview).animation!.value;
      Future<TestGesture> drag(Finder area, double distance) async {
        final finger = await tester.startGesture(tester.getCenter(area));
        await finger.moveBy(Offset(0, 24 * distance.sign));
        await finger.moveBy(Offset(0, distance));
        await tester.pump();
        return finger;
      }

      final partial = await drag(toolbar, -70);
      final opening = progress();
      expect(opening, inExclusiveRange(0, 1));
      await partial.moveBy(const Offset(0, 44));
      await tester.pump();
      expect(progress(), lessThan(opening));
      await partial.up();
      await tester.pumpAndSettle();
      expect(overview, findsNothing);

      final aborted = await drag(toolbar, -155);
      await aborted.cancel();
      await tester.pumpAndSettle();
      expect(overview, findsNothing);

      final swipe = await drag(toolbar, -155);
      await swipe.up();
      await tester.pumpAndSettle();
      expect(progress(), 1);
      final handle = find.descendant(
        of: overview,
        matching: find.byKey(const ValueKey('browser-overview-drag-area')),
      );
      final openTop = tester.getTopLeft(handle).dy;
      final canceled = await drag(handle, 155);
      expect(progress(), inExclusiveRange(0, 1));
      expect(
        tester.getTopLeft(handle).dy,
        reduced ? closeTo(openTop, .01) : greaterThan(openTop),
      );
      await canceled.cancel();
      await tester.pumpAndSettle();
      expect(progress(), 1);

      final close = await drag(handle, 155);
      await close.up();
      await tester.pumpAndSettle();
      expect(overview, findsNothing);
      expect(h.observer.currentRoute, same(route));
      expect(h.tabs.lastBrowserPage, same(page));
      expect(h.platform.mounts, 1);
      expect(h.platform.unmounts, 0);
      expect(h.platform.controller.loadRequests, isEmpty);
      await h.dispose(tester);
    });
  }

  testWidgets('网页新窗口接过原生请求，关闭后返回原标签', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final first = h.tabs.browserPages.single;
    CreateWindowAction request(bool gesture) => CreateWindowAction(
      windowId: 42,
      isForMainFrame: true,
      hasGesture: gesture,
      request: URLRequest(
        url: Uri.parse('https://example.com/form'),
        method: 'POST',
      ),
    );
    expect(
      await h.callbacks.onCreateWindow!(h.platform.controller, request(false)),
      isFalse,
    );
    final accepted = h.callbacks.onCreateWindow!(
      h.platform.controller,
      request(true),
    );
    await tester.pumpAndSettle();
    expect(await accepted, isTrue);
    expect(h.callbacks.windowId, 42);
    h.callbacks.onWebViewCreated!(h.platform.controller);
    await tester.pumpAndSettle();
    expect(h.platform.controller.loadRequests, isEmpty);
    h.callbacks.onCloseWindow!(h.platform.controller);
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages, [first]);
    expect(h.callbacks.keepAlive, same(first.keepAlive));
    await h.dispose(tester);
  });

  testWidgets('窗口交接中退出，拒绝待接管窗口且不保留空标签', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true);
    final first = h.tabs.browserPages.single;
    final accepted = h.callbacks.onCreateWindow!(
      h.platform.controller,
      CreateWindowAction(
        windowId: 42,
        isForMainFrame: true,
        hasGesture: true,
        request: URLRequest(url: Uri.parse('https://example.test/popup')),
      ),
    );
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(await accepted, isFalse);
    expect(h.tabs.browserPages, [first]);
    expect(h.tabs.tabs, [first]);
    await h.dispose(tester);
  });

  testWidgets('地址栏就地展开、全选，取消和系统返回保留原网页', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final token = h.callbacks.keepAlive;
    final native = find.byKey(h.nativeBoundary);
    final readingRect = tester.getRect(native);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    for (var frame = 1; frame <= 10; frame++) {
      tester.view.viewInsets = FakeViewPadding(bottom: frame * 26.0);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getRect(native), readingRect);
    }
    await tester.pumpAndSettle();
    final input = tester.widget<FluxTextField>(_address);
    expect(input.focusNode!.hasFocus, isTrue);
    expect(
      input.controller!.selection,
      TextSelection(baseOffset: 0, extentOffset: _url.length),
    );
    expect(find.text('Flutter 开发文档'), findsOneWidget);
    expect(find.text('Dart 语言指南'), findsOneWidget);
    expect(find.byKey(const ValueKey('browser-current-page')), findsOneWidget);
    expect(
      find.byKey(const ValueKey('browser-navigation-suggestion')),
      findsNothing,
    );
    expect(find.text('恢复后的标题'), findsOneWidget);
    await tester.enterText(_address, '还没有提交');
    await tester.pump();
    expect(
      find.byKey(const ValueKey('browser-navigation-suggestion')),
      findsOneWidget,
    );
    expect(find.byKey(const ValueKey('browser-current-page')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('browser-leading')));
    await tester.pumpAndSettle();
    expect(_address, findsNothing);
    expect(h.platform.controller.loads, 0);
    expect(h.callbacks.keepAlive, same(token));
    await tester.tap(_display);
    await tester.pumpAndSettle();
    await h.navigator.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(_address, findsNothing);
    expect(find.byType(WebViewPage), findsOneWidget);
    await tester.tap(_display);
    await tester.pumpAndSettle();
    await tester.tap(find.text('恢复后的标题'));
    await tester.pumpAndSettle();
    expect(_address, findsNothing);
    expect(h.platform.controller.loads, 0);
    await h.dispose(tester);
  });

  testWidgets('恢复时先提交的新搜索，在原生控制器连接后加载且不被旧网址覆盖', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await tester.tap(find.byTooltip('收起到底部'));
    await tester.pumpAndSettle();
    final session = (await h.tabs.take(h.tabs.tabs.single))!;
    WebViewPage.restore(h.navigator.currentState!, session);
    await tester.pumpAndSettle();
    await h.search(tester, '恢复后新搜索');
    expect(h.platform.controller.loads, 0);
    h.callbacks.onWebViewCreated!(h.platform.controller);
    await tester.pumpAndSettle();
    final target = Uri.parse(h.platform.controller.loadRequests.single);
    expect(target.host, 'www.google.com');
    expect(target.queryParameters['q'], '恢复后新搜索');
    expect(
      tester.widget<BrowserToolbar>(find.byType(BrowserToolbar)).url,
      target.toString(),
    );
    await h.dispose(tester);
  });

  testWidgets('收起期间网页尺寸和挂载保持稳定；恢复等待原生接回后再淡出截图', (tester) async {
    final h = _Harness();
    tester.view.padding = const FakeViewPadding(top: 44, bottom: 24);
    tester.view.viewPadding = const FakeViewPadding(top: 44, bottom: 24);
    await h.mount(tester);
    await h.prepareSnapshot(tester);
    final originalSize = tester.getSize(find.byKey(h.nativeBoundary));
    expect(h.platform.mounts, 1);
    await tester.tap(find.byTooltip('收起到底部'));
    await tester.pump();
    await tester.pump();
    final surface = find.byKey(const ValueKey('browser-route-surface'));
    final cover = find.byKey(const ValueKey('browser-snapshot-cover'));
    final movingCard = find.byKey(const ValueKey('browser-moving-dock-card'));
    final background = find.byKey(
      const ValueKey('browser-test-background'),
      skipOffstage: false,
    );
    expect(cover, findsOneWidget);
    var previousTop = 0.0;
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        tester.getSize(find.byKey(h.nativeBoundary, skipOffstage: false)),
        originalSize,
      );
      expect(h.platform.mounts, 1);
      expect(h.platform.unmounts, 0);
      expect(tester.getRect(background).left, 0);
      expect(tester.getRect(background).right, 390);
      final rect = tester.getRect(surface);
      expect(rect.top, greaterThanOrEqualTo(previousTop));
      expect(rect.center.dx, closeTo(195, .01));
      final cardOpacity = tester.widget<Opacity>(movingCard).opacity;
      final pageOpacity = tester
          .widget<Opacity>(
            find.ancestor(of: surface, matching: find.byType(Opacity)).first,
          )
          .opacity;
      expect(pageOpacity + cardOpacity, closeTo(1, .001));
      previousTop = rect.top;
      final motion = BrowserDockViewport.motionOf(
        tester.element(find.byType(WebViewPage)),
      )!;
      expect(motion.active, isTrue);
    }
    await tester.pump(
      browserDockMinimizeDuration - const Duration(milliseconds: 324),
    );
    final landing = tester.getRect(movingCard);
    expect(tester.widget<Opacity>(movingCard).opacity, greaterThan(.99));
    await tester.pumpAndSettle();
    final settledCard = tester.getRect(
      find.byKey(const ValueKey('browser-dock-card')),
    );
    expect(landing.left, closeTo(settledCard.left, 1));
    expect(landing.top, closeTo(settledCard.top, 1));
    expect(landing.width, closeTo(settledCard.width, 1));
    expect(landing.height, settledCard.height);
    expect(h.platform.unmounts, 1);
    final session = (await h.tabs.take(h.tabs.tabs.single))!;
    WebViewPage.restore(h.navigator.currentState!, session);
    await tester.pump();
    expect(tester.getRect(movingCard), settledCard);
    previousTop = double.infinity;
    for (var frame = 0; frame < 22; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      // 底部展开不能触发下层页面横移，否则右侧会露出未绘制的黑色背景。
      expect(tester.getRect(background).left, 0);
      expect(tester.getRect(background).right, 390);
      final rect = tester.getRect(surface);
      expect(rect.top, greaterThan(0));
      expect(rect.top, lessThanOrEqualTo(previousTop));
      expect(rect.center.dx, closeTo(195, .01));
      previousTop = rect.top;
    }
    await tester.pumpAndSettle();
    expect(h.platform.mounts, 2);
    expect(cover, findsOneWidget);
    expect(tester.widget<AnimatedOpacity>(cover).opacity, 1);
    expect(find.byKey(h.nativeBoundary), findsOneWidget);
    expect(tester.getSize(find.byKey(h.nativeBoundary)), originalSize);
    final titleReady = Completer<String?>();
    h.platform.controller.titleCallback = () => titleReady.future;
    h.callbacks.onWebViewCreated!(h.platform.controller);
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.widget<AnimatedOpacity>(cover).opacity, 1);
    titleReady.complete('已接回');
    await tester.pump();
    expect(cover, findsOneWidget);
    await tester.pumpAndSettle();
    expect(cover, findsNothing);
    expect(h.platform.mounts, 2);
    expect(h.platform.unmounts, 1);
    expect(h.platform.controller.loads, 0);
    expect(tester.takeException(), isNull);
    await h.dispose(tester);
  });

  testWidgets('预览缓存随页内跳转和退出释放，不影响其他图片', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final cache = PaintingBinding.instance.imageCache;
    await h.prepareSnapshot(tester);
    final first = MemoryImage(h.platform.controller.screenshot!);
    final other = MemoryImage(Uint8List.fromList(first.bytes));
    await tester.runAsync(
      () => precacheImage(other, h.nativeBoundary.currentContext!),
    );
    expect(cache.containsKey(first), isTrue);
    h.callbacks.onUpdateVisitedHistory!(
      h.platform.controller,
      Uri.parse('$_url#next'),
      false,
    );
    await tester.pump();
    expect(cache.containsKey(first), isFalse);
    await h.prepareSnapshot(tester);
    final latest = MemoryImage(h.platform.controller.screenshot!);
    expect(cache.containsKey(latest), isTrue);
    await h.dispose(tester);
    expect(cache.containsKey(latest), isFalse);
    expect(cache.containsKey(other), isTrue);
    cache.evict(other);
  });

  testWidgets('预览缓存保留到收起标签真正关闭，撤销后仍可用', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await h.prepareSnapshot(tester);
    final key = MemoryImage(h.platform.controller.screenshot!);
    final cache = PaintingBinding.instance.imageCache;
    await tester.tap(find.byTooltip('收起到底部'));
    await tester.pumpAndSettle();
    final tab = h.tabs.tabs.single;
    expect(tab.preview, same(key.bytes));
    expect(cache.containsKey(key), isTrue);
    h.tabs.closeBrowserPage(tab);
    await tester.pump();
    expect(h.tabs.undoCloseBrowserPage(tab), isTrue);
    await tester.pump(BrowserTabsController.undoDuration);
    expect(cache.containsKey(key), isTrue);
    h.tabs.closeBrowserPage(tab);
    await tester.pump(BrowserTabsController.undoDuration);
    expect(tab.preview, isNull);
    expect(cache.containsKey(key), isFalse);
    await h.dispose(tester);
  });

  testWidgets('预览缓存替换时保留正在显示的图，关闭后拒绝迟到写入', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final tab = h.tabs.lastBrowserPage!;
    final cache = PaintingBinding.instance.imageCache;
    await h.prepareSnapshot(tester);
    final first = MemoryImage(h.platform.controller.screenshot!);
    tab.preview = first.bytes;
    final stream = first.resolve(ImageConfiguration.empty);
    final listener = ImageStreamListener((info, _) => info.dispose());
    stream.addListener(listener);
    await h.prepareSnapshot(tester);
    final next = MemoryImage(h.platform.controller.screenshot!);
    expect(cache.containsKey(first), isTrue);
    tab.preview = next.bytes;
    expect(cache.containsKey(first), isFalse);
    expect(cache.statusForKey(first).live, isTrue);
    stream.removeListener(listener);
    await tester.pump();
    expect(cache.statusForKey(first).live, isFalse);
    expect(cache.containsKey(next), isTrue);
    await h.dispose(tester);
    tab.preview = first.bytes;
    expect(tab.preview, isNull);
    expect(cache.containsKey(next), isFalse);
  });

  testWidgets('预览缓存不会留下滚动后才解码完成的旧图', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final cache = PaintingBinding.instance.imageCache;
    final key = MemoryImage(Uint8List(1));
    final decoded = Completer<ImageInfo>();
    cache.putIfAbsent(key, () => OneFrameImageStreamCompleter(decoded.future));
    h.platform.controller.screenshot = key.bytes;
    h.callbacks.onScrollChanged!(h.platform.controller, 0, 10);
    await tester.pump(const Duration(milliseconds: 500));
    expect(cache.statusForKey(key).pending, isTrue);
    h.callbacks.onScrollChanged!(h.platform.controller, 0, 20);
    final image = await tester.runAsync(
      () => createTestImage(width: 1, height: 1),
    );
    decoded.complete(ImageInfo(image: image!));
    await tester.pump();
    await tester.pump();
    expect(cache.containsKey(key), isFalse);
    await h.dispose(tester);
  });

  testWidgets('慢截图不阻塞点击收起，首帧开始移动，迟到结果不覆盖会话', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final screenshot = Completer<Uint8List?>();
    var requests = 0;
    h.platform.controller.screenshotCallback = () {
      requests++;
      return screenshot.future;
    };
    h.callbacks.onScrollChanged!(h.platform.controller, 0, 30);
    await tester.pump(const Duration(milliseconds: 500));
    expect(requests, 1);
    await tester.tap(find.byTooltip('收起到底部'));
    expect(h.tabs.tabs, hasLength(1));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('browser-route-surface'))).dy,
      greaterThan(0),
    );
    expect(requests, 1);
    await tester.pumpAndSettle();
    expect(h.platform.unmounts, 1);
    screenshot.complete(Uint8List.fromList([1, 2, 3]));
    await tester.pump();
    expect(h.tabs.tabs.single.preview, isNull);
    await h.dispose(tester);
  });

  testWidgets('顶部下拉跟手，反拖和取消回弹，超过距离后收起且不重载', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final surface = find.byKey(const ValueKey('browser-route-surface'));
    final area = find.byKey(const ValueKey('browser-minimize-drag-area'));
    final gesture = await tester.startGesture(tester.getCenter(area));
    await gesture.moveBy(const Offset(0, 24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 100));
    await tester.pump();
    expect(tester.getTopLeft(surface).dy, closeTo(100, 1));
    expect(
      tester
          .widget<ClipRRect>(surface)
          .borderRadius
          .resolve(TextDirection.ltr)
          .topLeft
          .x,
      greaterThan(20),
    );
    final handle = find.byKey(const ValueKey('browser-drag-handle'));
    expect(tester.widget<Opacity>(handle).opacity, 1);
    if (const bool.fromEnvironment('BROWSER_PREVIEW')) {
      await h.capture(tester, 'drag-minimize-handle');
    }
    final background = find.byKey(
      const ValueKey('browser-test-background'),
      skipOffstage: false,
    );
    final backgroundSize = tester.getSize(background);
    expect(tester.getRect(background).left, 0);
    expect(tester.getRect(background).right, 390);
    final layouts = h.backgroundLayouts;
    await gesture.moveBy(const Offset(0, -40));
    await tester.pump();
    expect(tester.getTopLeft(surface).dy, closeTo(60, 1));
    expect(tester.getSize(background), backgroundSize);
    expect(tester.getRect(background).left, 0);
    expect(tester.getRect(background).right, 390);
    expect(h.backgroundLayouts, layouts);
    expect(h.tabs.tabs, isEmpty);
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(surface), Offset.zero);
    expect(tester.widget<Opacity>(handle).opacity, 0);
    expect(h.navigator.currentState!.userGestureInProgress, isFalse);
    expect(h.platform.mounts, 1);
    final commit = await tester.startGesture(tester.getCenter(area));
    await commit.moveBy(const Offset(0, 24));
    await tester.pump();
    await commit.moveBy(const Offset(0, 320));
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.getTopLeft(surface).dy, closeTo(320, 1));
    await commit.up();
    await tester.pumpAndSettle();
    expect(h.tabs.tabs, hasLength(1));
    expect(h.platform.unmounts, 1);
    expect(h.platform.controller.loads, 0);
    expect(tester.takeException(), isNull);
    await h.dispose(tester);
  });

  testWidgets('底栏上拉跟手，可中途取消和重新展开', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await tester.tap(find.byTooltip('收起到底部'));
    await tester.pumpAndSettle();
    final session = h.tabs.tabs.single;
    final area = find.byKey(const ValueKey('browser-restore-drag-area'));
    final surface = find.byKey(const ValueKey('browser-route-surface'));
    final gesture = await tester.startGesture(tester.getCenter(area));
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -100));
    await tester.pump();
    final top = tester.getTopLeft(surface).dy;
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.getTopLeft(surface).dy, closeTo(top, .01));
    await gesture.moveBy(const Offset(0, -50));
    await tester.pump();
    expect(tester.getTopLeft(surface).dy, closeTo(top - 50, 1));
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(h.tabs.tabs, [session]);
    expect(session.isClosed, isFalse);
    expect(h.navigator.currentState!.userGestureInProgress, isFalse);
    final open = await tester.startGesture(tester.getCenter(area));
    await open.moveBy(const Offset(0, -24));
    await tester.pump();
    await open.moveBy(const Offset(0, -360));
    await tester.pump(const Duration(milliseconds: 200));
    await open.up();
    await tester.pumpAndSettle();
    expect(h.tabs.tabs, isEmpty);
    expect(tester.getTopLeft(surface), Offset.zero);
    expect(h.navigator.currentState!.userGestureInProgress, isFalse);
    expect(h.platform.controller.loads, 0);
    expect(tester.takeException(), isNull);
    await h.dispose(tester);
  });

  testWidgets('有预览时下拉取消先接回原生画面，截图不直接消失', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await h.prepareSnapshot(tester);
    final gesture = await tester.startGesture(
      tester.getCenter(
        find.byKey(const ValueKey('browser-minimize-drag-area')),
      ),
    );
    await gesture.moveBy(const Offset(0, 24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 80));
    await tester.pump();
    final cover = find.byKey(const ValueKey('browser-snapshot-cover'));
    expect(cover, findsOneWidget);
    await gesture.cancel();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 160));
    expect(cover, findsOneWidget);
    expect(tester.widget<AnimatedOpacity>(cover).opacity, 1);
    await tester.pumpAndSettle();
    expect(cover, findsNothing);
    expect(h.platform.mounts, 1);
    expect(h.platform.unmounts, 0);
    expect(h.tabs.tabs, isEmpty);
    await h.dispose(tester);
  });

  testWidgets('恢复时控制器提前就绪也等真正展开完成才撤下截图', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await h.prepareSnapshot(tester);
    await tester.tap(find.byTooltip('收起到底部'));
    await tester.pumpAndSettle();
    final session = (await h.tabs.take(h.tabs.tabs.single))!;
    WebViewPage.restore(h.navigator.currentState!, session);
    await tester.pump();
    h.callbacks.onWebViewCreated!(h.platform.controller);
    final cover = find.byKey(const ValueKey('browser-snapshot-cover'));
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(cover, findsOneWidget);
      expect(tester.widget<AnimatedOpacity>(cover).opacity, 1);
      expect(
        BrowserDockViewport.motionOf(tester.element(find.byType(WebViewPage)))!
            .active,
        isTrue,
      );
    }
    await tester.pumpAndSettle();
    expect(cover, findsNothing);
    expect(h.platform.mounts, 2);
    expect(h.platform.unmounts, 1);
    expect(h.platform.controller.loads, 0);
    expect(tester.takeException(), isNull);
    await h.dispose(tester);
  });

  testWidgets('失败时合并恢复操作，Bing 仅用于本次搜索且不改变默认 Google', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    const query = '中文 Flutter & Dart';
    await h.search(tester, query);
    expect(
      Uri.parse(h.platform.controller.loadRequests.single).host,
      'www.google.com',
    );
    h.fail();
    await tester.pumpAndSettle();
    expect(find.text('本次用 Bing 搜索'), findsOneWidget);
    expect(find.text('暂时无法搜索'), findsOneWidget);
    expect(find.byKey(const ValueKey('browser-slow-search')), findsNothing);
    expect(find.text(query), findsOneWidget);
    expect(h.preferences.getString('browser_search_engine'), isNull);
    expect(h.platform.controller.loads, 1);
    await tester.tap(find.text('本次用 Bing 搜索'));
    await tester.pumpAndSettle();
    final target = Uri.parse(h.platform.controller.loadRequests.last);
    expect(target.host, 'www.bing.com');
    expect(target.queryParameters['q'], query);
    expect(h.preferences.getString('browser_search_engine'), isNull);
    expect(find.text('本次用 Bing 搜索'), findsNothing);
    await h.finish(tester);
    await h.search(tester, '下一次搜索');
    expect(
      Uri.parse(h.platform.controller.loadRequests.last).host,
      'www.google.com',
    );
    await h.dispose(tester);
  });

  testWidgets('Google 超时才提示；成功、取消、子资源和旧导航错误不误报', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final google = BrowserSearchEngine.google.search('网络测试').toString();
    h.start(google);
    h.fail(mainFrame: false);
    h.fail(type: WebResourceErrorType.cancelled);
    h.fail(url: 'https://old.example/');
    await tester.pump(const Duration(seconds: 11));
    expect(find.text('本次用 Bing 搜索'), findsNothing);
    expect(find.text('无法加载此网页'), findsNothing);
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('本次用 Bing 搜索'), findsOneWidget);
    expect(find.text('让浏览更轻松'), findsOneWidget);
    expect(find.byKey(const ValueKey('browser-load-error')), findsNothing);
    await h.finish(tester);
    expect(find.text('本次用 Bing 搜索'), findsNothing);
    h.start(google);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('停止加载'));
    await tester.pump(const Duration(seconds: 13));
    h.fail();
    await tester.pumpAndSettle();
    expect(find.text('本次用 Bing 搜索'), findsNothing);
    expect(h.platform.controller.stops, 1);
    h.start(_url);
    h.fail();
    await tester.pumpAndSettle();
    expect(find.text('无法加载此网页'), findsOneWidget);
    expect(find.text('本次用 Bing 搜索'), findsNothing);
    await tester.tap(find.text('重试'));
    await tester.pumpAndSettle();
    expect(h.platform.controller.reloads, 1);
    await h.dispose(tester);
  });

  testWidgets('站点 HTTP 错误保留网页内容并撤下网络提示', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    for (final status in [403, 404, 500]) {
      h.start(BrowserSearchEngine.google.search('验证页面').toString());
      await tester.pump(const Duration(seconds: 13));
      expect(find.byKey(const ValueKey('browser-slow-search')), findsOneWidget);
      h.callbacks.onReceivedHttpError!(
        h.platform.controller,
        WebResourceRequest(
          url: Uri.parse(h.platform.controller.currentUrl),
          isForMainFrame: true,
        ),
        WebResourceResponse(statusCode: status),
      );
      await tester.pump(const Duration(seconds: 13));
      expect(find.byKey(const ValueKey('browser-slow-search')), findsNothing);
      expect(find.byKey(const ValueKey('browser-load-error')), findsNothing);
      expect(find.text('让浏览更轻松'), findsOneWidget);
      await h.finish(tester);
    }
    await h.dispose(tester);
  });

  group('网页安全区', () {
    const landscape = Size(844, 390);
    const notch = FakeViewPadding(left: 47, right: 47, bottom: 21);
    Map<String, Object?> report({
      required bool cover,
      List<double> env = const [0, 0, 0, 0],
      List<double>? background = const [12, 34, 56, 1],
    }) => {
      'cover': cover,
      'env': env,
      'background': background,
      'canvas': [250, 250, 250, 1],
    };
    BrowserWebViewport viewport(WidgetTester tester) =>
        tester.widget<BrowserWebViewport>(find.byType(BrowserWebViewport));
    int edgeSamples(_Harness h) =>
        h.platform.controller.pixelRequests.length +
        h.platform.controller.screenshotRequests
            .where((c) => c?.compressFormat == CompressFormat.png)
            .length;
    void send(_Harness h, Map<String, Object?> payload) =>
        h.platform.controller.handlers[BrowserSafeAreaProbe.handlerName]!([
          payload,
        ]);
    Rect page(WidgetTester tester, _Harness h) =>
        tester.getRect(find.byKey(h.nativeBoundary));

    testWidgets('原生安全区随旋转更新，恢复时重新同步同一个保活实例', (tester) async {
      const channel = MethodChannel('com.fluxdo/browser_safe_area');
      final calls = <Map<dynamic, dynamic>>[];
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        calls.add(call.arguments as Map);
        return true;
      });
      final h = _Harness();
      tester.view.padding = notch;
      await h.mount(tester, size: landscape);
      expect(calls.last, {'keepAliveId': 'browser-test'});
      send(h, report(cover: true, env: [47, 0, 47, 0]));
      await tester.pump();
      final afterAttach = calls.length;

      tester.view.physicalSize = const Size(390, 844);
      tester.view.padding = const FakeViewPadding(top: 44, bottom: 24);
      await tester.pumpAndSettle();
      expect(calls.length, afterAttach); // 几何变化由原生观察器处理，不逐帧跨通道。
      final keepAliveId = calls.last['keepAliveId'];
      await tester.tap(find.byTooltip('收起到底部'));
      await tester.pumpAndSettle();
      final session = (await h.tabs.take(h.tabs.tabs.single))!;
      final beforeRestore = calls.length;
      WebViewPage.restore(h.navigator.currentState!, session);
      await tester.pumpAndSettle();
      h.callbacks.onWebViewCreated!(h.platform.controller);
      await tester.pumpAndSettle();
      expect(calls.length, greaterThan(beforeRestore));
      expect(calls.last['keepAliveId'], keepAliveId);
      expect(keepAliveId, h.platform.controller.getViewId());
      await h.dispose(tester);
    });

    testWidgets('工具栏已避让时仍检查网页错误的上下 env', (tester) async {
      final h = _Harness();
      tester.view.padding = const FakeViewPadding(top: 44, bottom: 24);
      await h.mount(tester);
      expect(viewport(tester).unsafe, EdgeInsets.zero);
      final broken = report(cover: true, env: [0, 44, 0, 24]);
      h.platform.controller.evaluate = (source) =>
          source == BrowserSafeAreaProbe.measureSource ? broken : null;
      send(h, broken);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      expect(viewport(tester).edgeToEdge, isFalse);
      await h.dispose(tester);
    });

    testWidgets('没有 cover 的网页也检查 env，普通页面留边后的预期为零', (tester) async {
      final h = _Harness();
      tester.view.padding = notch;
      await h.mount(tester, size: landscape);
      final plain = report(cover: false);
      var reads = 0;
      h.platform.controller.evaluate = (source) {
        if (source != BrowserSafeAreaProbe.measureSource) return null;
        reads++;
        return plain;
      };
      send(h, plain);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 800));
      expect(reads, 1); // 留边已经承担刘海，不能拿外框的 47px 判定网页失败。
      expect(page(tester, h).left, 47);
      await h.dispose(tester);
    });

    testWidgets('没有 cover 但使用上下 env 的网页也能检出重复安全区', (tester) async {
      final h = _Harness();
      tester.view.padding = const FakeViewPadding(top: 44, bottom: 24);
      await h.mount(tester);
      final plain = report(cover: false, env: [0, 44, 0, 24]);
      var reads = 0;
      h.platform.controller.evaluate = (source) {
        if (source != BrowserSafeAreaProbe.measureSource) return null;
        reads++;
        return plain;
      };
      send(h, plain);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      expect(reads, 2);
      expect(viewport(tester).unsafe, EdgeInsets.zero);
      await h.dispose(tester);
    });

    testWidgets('全零样本之后网页上报非零 env 会重新检查', (tester) async {
      final h = _Harness();
      await h.mount(tester);
      var measured = report(cover: true);
      h.platform.controller.evaluate = (source) =>
          source == BrowserSafeAreaProbe.measureSource ? measured : null;
      send(h, measured);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(viewport(tester).edgeToEdge, isTrue);
      measured = report(cover: true, env: [0, 44, 0, 24]);
      send(h, measured);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      expect(viewport(tester).edgeToEdge, isFalse);
      await h.dispose(tester);
    });

    testWidgets('普通网页让出刘海，cover 网页铺满，实测 env 一致后保持', (tester) async {
      final h = _Harness();
      tester.view.padding = notch;
      await h.mount(tester, size: landscape);
      expect(page(tester, h).left, 47);
      expect(page(tester, h).right, landscape.width - 47);
      send(h, report(cover: false));
      await tester.pump();
      expect(viewport(tester).top, const Color(0xff0c2238));
      expect(viewport(tester).bottom, const Color(0xff0c2238));
      await tester.pump(const Duration(milliseconds: 400));
      expect(edgeSamples(h), 0);
      final measured = report(cover: true, env: [47, 0, 47, 0]);
      h.platform.controller.evaluate = (source) =>
          source == BrowserSafeAreaProbe.measureSource ? measured : null;
      send(h, measured);
      await tester.pump();
      expect(page(tester, h).left, 0);
      expect(page(tester, h).right, landscape.width);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(viewport(tester).edgeToEdge, isTrue);
      expect(page(tester, h).left, 0);
      await h.dispose(tester);
    });

    testWidgets('原生 env 连续两次对不上时仅在当前布局退回留边', (tester) async {
      final h = _Harness();
      tester.view.padding = notch;
      await h.mount(tester, size: landscape);
      final broken = report(cover: true);
      h.platform.controller.evaluate = (source) =>
          source == BrowserSafeAreaProbe.measureSource ? broken : null;
      send(h, broken);
      await tester.pump();
      expect(page(tester, h).left, 0);
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      expect(viewport(tester).edgeToEdge, isTrue);
      expect(page(tester, h).left, 0);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      expect(viewport(tester).edgeToEdge, isFalse);
      expect(page(tester, h).left, 47);
      send(h, report(cover: true, env: [1, 0, 1, 0]));
      await tester.pump();
      expect(page(tester, h).left, 47);
      await h.dispose(tester);
    });

    testWidgets('网页没有声明底色时才截图取色，取不到时用画布色', (tester) async {
      final h = _Harness();
      tester.view.padding = notch;
      await h.mount(tester, size: landscape);
      send(h, report(cover: false, background: null));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(edgeSamples(h), greaterThan(0));
      final reads = h.platform.controller.pixelRequests;
      expect(reads, isNotEmpty);
      expect(reads.every((r) => r.unobscured && r.width <= 48), isTrue);
      expect(
        h.platform.controller.screenshotRequests.where(
          (c) => c?.compressFormat == CompressFormat.png,
        ),
        isEmpty,
      );
      expect(viewport(tester).top, const Color(0xfffafafa));
      expect(viewport(tester).bottom, const Color(0xfffafafa));
      final sampled = edgeSamples(h);
      send(h, report(cover: true, env: [47, 0, 47, 0], background: null));
      await tester.pump();
      await tester.pump(const Duration(seconds: 13));
      expect(edgeSamples(h), sampled);
      await h.dispose(tester);
    });

    testWidgets('全屏暂停普通网页探测，退出后刷新原生绑定并重新校验', (tester) async {
      final h = _Harness();
      tester.view.padding = notch;
      await h.mount(tester, size: landscape);
      final broken = report(cover: true);
      h.platform.controller.evaluate = (source) =>
          source == BrowserSafeAreaProbe.measureSource ? broken : null;
      send(h, broken);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      h.callbacks.onEnterFullscreen!(h.platform.controller);
      await tester.pump();
      final before = h.platform.controller.evaluated
          .where((source) => source == BrowserSafeAreaProbe.measureSource)
          .length;
      await tester.pump(const Duration(seconds: 2));
      expect(viewport(tester).edgeToEdge, isTrue);
      expect(
        h.platform.controller.evaluated
            .where((source) => source == BrowserSafeAreaProbe.measureSource)
            .length,
        before,
      );
      h.callbacks.onExitFullscreen!(h.platform.controller);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      expect(viewport(tester).edgeToEdge, isFalse);
      expect(
        h.platform.controller.evaluated,
        contains(BrowserSafeAreaProbe.reportSource),
      );
      await h.dispose(tester);
    });

    testWidgets('全屏切换前尚未完成的探测结果不会污染退出后的布局', (tester) async {
      final h = _Harness();
      tester.view.padding = notch;
      await h.mount(tester, size: landscape);
      final pending = Completer<Object?>();
      var reads = 0;
      final broken = report(cover: true);
      h.platform.controller.evaluate = (source) {
        if (source != BrowserSafeAreaProbe.measureSource) return null;
        return ++reads == 1 ? pending.future : broken;
      };
      send(h, broken);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(reads, 1);
      h.callbacks.onEnterFullscreen!(h.platform.controller);
      await tester.pump();
      h.callbacks.onExitFullscreen!(h.platform.controller);
      await tester.pump();
      pending.complete(broken);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump();
      // 新布局第一次不匹配仍然允许铺满，不能累计旧布局迟到的失败。
      expect(viewport(tester).edgeToEdge, isTrue);
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      expect(viewport(tester).edgeToEdge, isFalse);
      await h.dispose(tester);
    });

    testWidgets('布局和文档变化后不沿用之前的失败结论', (tester) async {
      final h = _Harness();
      tester.view.padding = notch;
      await h.mount(tester, size: landscape);
      var measured = report(cover: true);
      h.platform.controller.evaluate = (source) =>
          source == BrowserSafeAreaProbe.measureSource ? measured : null;
      send(h, measured);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      expect(viewport(tester).edgeToEdge, isFalse);

      tester.view.physicalSize = const Size(390, 844);
      tester.view.padding = const FakeViewPadding(top: 44, bottom: 24);
      await tester.pumpAndSettle();
      expect(viewport(tester).unsafe, EdgeInsets.zero);
      expect(viewport(tester).edgeToEdge, isTrue);
      measured = report(cover: true, env: [0, 44, 0, 24]);
      send(h, measured);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.pump(const Duration(milliseconds: 800));
      await tester.pump();
      expect(viewport(tester).edgeToEdge, isFalse);

      h.start('https://example.com/next');
      await tester.pump();
      measured = report(cover: true);
      send(h, measured);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(viewport(tester).edgeToEdge, isTrue);
      await h.dispose(tester);
    });

    testWidgets('从底部恢复时沿用会话里的安全区声明', (tester) async {
      final h = _Harness();
      tester.view.padding = notch;
      await h.mount(tester, size: landscape);
      send(h, report(cover: true, env: [47, 0, 47, 0]));
      await tester.pump();
      await tester.tap(find.byTooltip('收起到底部'));
      await tester.pumpAndSettle();
      final session = (await h.tabs.take(h.tabs.tabs.single))!;
      expect(session.safeArea?.cover, isTrue);
      WebViewPage.restore(h.navigator.currentState!, session);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<BrowserWebViewport>(find.byType(BrowserWebViewport))
            .edgeToEdge,
        isTrue,
      );
      await h.dispose(tester);
    });
  });

  for (final brightness in Brightness.values) {
    testWidgets('桌面搜索引擎按钮的反馈只画在胶囊内，留白可点击，也可用键盘打开 ${brightness.name}', (
      tester,
    ) async {
      final h = _Harness();
      await h.mount(
        tester,
        desktop: true,
        size: const Size(1120, 760),
        brightness: brightness,
      );
      await tester.tap(_display);
      await tester.pumpAndSettle();
      final button = find.byKey(const ValueKey('browser-search-engine'));
      final area = tester.getRect(button);
      expect(area.height, greaterThanOrEqualTo(FluxSpacing.touchTarget));
      final inside = Offset(area.left + 5, area.center.dy);
      final corner = area.topLeft + const Offset(2, 9);
      final padding = Offset(area.center.dx, area.top + 2);

      Future<List<int>> colors() async {
        return (await tester.runAsync(() async {
          final boundary =
              h.boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary;
          final image = await boundary.toImage();
          try {
            final bytes = (await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            ))!;
            return [
              for (final point in [inside, corner, padding])
                bytes.getUint32(
                  (point.dy.floor() * image.width + point.dx.floor()) * 4,
                ),
            ];
          } finally {
            image.dispose();
          }
        }))!;
      }

      final idle = await colors();
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: area.bottomRight + const Offset(8, 8));
      await mouse.moveTo(area.center);
      await tester.pumpAndSettle();
      Future<void> expectPillFeedback() async {
        final active = await colors();
        expect(active.first, isNot(idle.first), reason: '胶囊底色应呈现交互反馈');
        expect(
          active.skip(1),
          orderedEquals(idle.skip(1)),
          reason: '圆角外和触控留白应保持面板底色',
        );
      }

      await expectPillFeedback();
      await mouse.down(padding);
      await tester.pump(const Duration(milliseconds: 48));
      await expectPillFeedback();
      await mouse.up();
      await tester.pumpAndSettle();
      final choices = find.byType(FluxCheckedMenuItem<BrowserSearchEngine>);
      expect(choices, findsNWidgets(BrowserSearchEngine.values.length));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      await mouse.removePointer();

      final label = find.descendant(of: button, matching: find.text('Google'));
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      Focus.of(tester.element(label)).requestFocus();
      await tester.pumpAndSettle();
      await expectPillFeedback();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(choices, findsNWidgets(BrowserSearchEngine.values.length));
      await tester.tapAt(tester.getCenter(find.text('DuckDuckGo').last));
      await tester.pumpAndSettle();
      expect(h.preferences.getString('browser_search_engine'), 'duckDuckGo');
      await h.dispose(tester);
    });
  }

  for (final desktop in [false, true]) {
    testWidgets('搜索引擎菜单按住入口连续划选，松手后保留地址输入（桌面 $desktop）', (tester) async {
      final h = _Harness();
      await h.mount(
        tester,
        desktop: desktop,
        size: desktop ? const Size(1120, 760) : const Size(390, 844),
      );
      await tester.tap(_display);
      await tester.pumpAndSettle();
      await tester.enterText(_address, '搜索测试');
      await tester.pumpAndSettle();
      final engine = find.byKey(const ValueKey('browser-search-engine'));
      final gesture = await tester.startGesture(
        tester.getCenter(engine),
        kind: desktop ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
      );
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      await gesture.moveTo(tester.getCenter(find.text('Bing')));
      await tester.pump();
      await gesture.moveTo(tester.getCenter(find.text('DuckDuckGo')));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect(h.preferences.getString('browser_search_engine'), 'duckDuckGo');
      expect(
        find.descendant(of: engine, matching: find.text('DuckDuckGo')),
        findsOneWidget,
      );
      expect(tester.widget<FluxTextField>(_address).controller!.text, '搜索测试');
      expect(tester.widget<FluxTextField>(_address).focusNode!.hasFocus, isTrue);
      expect(h.platform.controller.loadRequests, isEmpty);
      await gesture.removePointer();
      await h.dispose(tester);
    });
  }

  testWidgets('收藏可直接打开，历史可填入编辑，搜索引擎可手动切换', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await tester.tap(_display);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Flutter 开发文档'));
    await tester.pumpAndSettle();
    expect(h.platform.controller.loadRequests.last, 'https://flutter.dev/');
    await h.finish(tester);
    await tester.tap(_display);
    await tester.pumpAndSettle();
    final history = find.ancestor(
      of: find.text('Dart 语言指南'),
      matching: find.byType(FluxListRow),
    );
    await tester.tap(
      find.descendant(of: history, matching: find.byType(FluxIconButton)),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<FluxTextField>(_address).controller!.text,
      'https://dart.dev/',
    );
    expect(h.platform.controller.loads, 1);
    await tester.tap(find.byKey(const ValueKey('browser-search-engine')));
    await tester.pumpAndSettle();
    expect(find.text('默认搜索引擎'), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.text('DuckDuckGo').last));
    await tester.pumpAndSettle();
    expect(h.preferences.getString('browser_search_engine'), 'duckDuckGo');
    await tester.enterText(_address, 'Dart 教程');
    await tester.testTextInput.receiveAction(TextInputAction.go);
    await tester.pumpAndSettle();
    expect(
      Uri.parse(h.platform.controller.loadRequests.last).host,
      'duckduckgo.com',
    );
    await h.dispose(tester);
  });

  testWidgets('页内查找防抖、计数、前后匹配和退出后清理', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await tester.tap(find.byTooltip('更多'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('页内查找'));
    await tester.pumpAndSettle();
    final input = find.byKey(const ValueKey('browser-find-input'));
    await tester.enterText(input, 'F');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.enterText(input, 'Flutter');
    await tester.pump(const Duration(milliseconds: 219));
    expect(h.platform.findController!.queries, isEmpty);
    await tester.pump(const Duration(milliseconds: 1));
    expect(h.platform.findController!.queries, ['Flutter']);
    h.platform.findController!.result(1, 7);
    await tester.pump();
    expect(find.text('2/7'), findsOneWidget);
    await tester.tap(find.byTooltip('上一处'));
    await tester.tap(find.byTooltip('下一处'));
    expect(h.platform.findController!.directions, [false, true]);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(input, findsNothing);
    expect(h.platform.findController!.clears, 1);
    expect(find.byType(WebViewPage), findsOneWidget);
    await h.dispose(tester);
  });

  for (final layout in [
    (size: const Size(320, 640), scale: 1.6, reduceMotion: false),
    (size: const Size(390, 844), scale: 1.0, reduceMotion: true),
    (size: const Size(1200, 800), scale: 1.0, reduceMotion: false),
  ]) {
    testWidgets(
      '布局 ${layout.size} 字号 ${layout.scale} 减少动画 ${layout.reduceMotion}',
      (tester) async {
        final h = _Harness();
        await h.mount(
          tester,
          size: layout.size,
          textScale: layout.scale,
          reduceMotion: layout.reduceMotion,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.byKey(const ValueKey('browser-menu')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        h.navigator.currentState!.pop();
        await tester.pumpAndSettle();
        await tester.tap(_display);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(tester.takeException(), isNull);
        tester.view.viewInsets = const FakeViewPadding(bottom: 280);
        await tester.pumpAndSettle();
        expect(_address, findsOneWidget);
        expect(find.byType(BrowserBottomToolbar), findsNothing);
        expect(tester.takeException(), isNull);
        if (layout.size.width >= 840) {
          final capsule = tester.getRect(
            find.byKey(const ValueKey('browser-address-capsule')),
          );
          final current = tester.getRect(
            find.byKey(const ValueKey('browser-current-page')),
          );
          expect(capsule.left, closeTo(current.left, .1));
          expect(capsule.right, closeTo(current.right, .1));
        }
        await tester.tap(find.byKey(const ValueKey('browser-expand-address')));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          tester
              .getRect(find.byKey(const ValueKey('browser-expanded-submit')))
              .bottom,
          lessThanOrEqualTo(layout.size.height - 280),
        );
        await tester.tap(
          find.byKey(const ValueKey('browser-collapse-address')),
        );
        await tester.pumpAndSettle();
        expect(tester.widget<FluxTextField>(_address).focusNode!.hasFocus, isTrue);
        tester.view.viewInsets = const FakeViewPadding();
        await tester.tap(find.byKey(const ValueKey('browser-leading')));
        await tester.pumpAndSettle();
        h.start(BrowserSearchEngine.google.search('测试').toString());
        h.fail();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(find.byTooltip('收起到底部'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 160));
        expect(tester.takeException(), isNull);
        await tester.pumpAndSettle();
        expect(h.tabs.tabs.length, 1);
        await h.dispose(tester);
      },
    );
  }

  testWidgets('浏览器组件视觉预览', (tester) async {
    if (!const bool.fromEnvironment('BROWSER_PREVIEW')) return;
    await tester.runAsync(() async {
      await loadPreviewCjkFont();
      final manifest =
          jsonDecode(await rootBundle.loadString('FontManifest.json')) as List;
      for (final entry in manifest) {
        if (!(entry['family'] as String).contains('Material')) continue;
        final loader = FontLoader(entry['family'] as String);
        for (final font in entry['fonts'] as List) {
          loader.addFont(rootBundle.load(font['asset'] as String));
        }
        await loader.load();
      }
    });
    for (final brightness in [Brightness.light, Brightness.dark]) {
      final h = _Harness();
      h.platform.controller.title = '让浏览更轻松';
      await h.mount(
        tester,
        brightness: brightness,
        history: [
          for (final title in [
            'Dart 语言指南',
            'Flutter 布局',
            '输入法与键盘',
            '手势识别',
            '主题与配色',
            '导航与路由',
            '无障碍设置',
            '网页收藏',
          ])
            {
              'url': 'https://example.com/docs/${Uri.encodeComponent(title)}',
              'title': title,
              'visitedAt': '2026-11-08T09:00:00',
            },
        ],
      );
      await h.capture(tester, '${brightness.name}-page');
      await h.prepareSnapshot(tester);
      final pages = find.byKey(const ValueKey('browser-tabs-button'));
      final overviewDrag = await tester.startGesture(tester.getCenter(pages));
      var overviewFrame = 0;
      Future<void> captureOverviewFrame() async {
        if (brightness == Brightness.light) {
          await h.capture(
            tester,
            'overview-drag-${(overviewFrame++).toString().padLeft(2, '0')}',
          );
        }
      }

      await captureOverviewFrame();
      for (var step = 0; step < 9; step++) {
        await overviewDrag.moveBy(const Offset(0, -22));
        await tester.pump(const Duration(milliseconds: 32));
        await captureOverviewFrame();
        if (step == 5) {
          await h.capture(tester, '${brightness.name}-overview-swipe');
        }
      }
      await overviewDrag.up();
      for (var step = 0; step < 4; step++) {
        await tester.pump(const Duration(milliseconds: 24));
        await captureOverviewFrame();
      }
      await tester.pumpAndSettle();
      await tester.tap(find.text('新建页面'));
      await tester.pumpAndSettle();
      tester.view.padding = const FakeViewPadding(top: 32);
      tester.view.viewPadding = const FakeViewPadding(top: 32);
      await tester.pumpAndSettle();
      await h.capture(tester, '${brightness.name}-start');
      final search = find.byKey(const ValueKey('browser-start-search'));
      if (brightness == Brightness.light) {
        await h.capture(tester, 'search-tap-00');
        await tester.tap(search);
        await tester.pump();
        for (var step = 1; step <= 9; step++) {
          tester.view.viewInsets = FakeViewPadding(
            bottom: (step * 36.0).clamp(0, 288).toDouble(),
          );
          await tester.pump(const Duration(milliseconds: 30));
          await h.capture(
            tester,
            'search-tap-${step.toString().padLeft(2, '0')}',
          );
        }
        await tester.pumpAndSettle();
        await h.capture(tester, 'search-tap-10');
        await h.navigator.currentState!.maybePop();
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pumpAndSettle();
      }
      final finger = await tester.startGesture(
        tester.getCenter(search) + const Offset(0, 76),
      );
      var frame = 0;
      Future<void> captureDragFrame() async {
        if (brightness == Brightness.light) {
          await h.capture(
            tester,
            'pull-${(frame++).toString().padLeft(2, '0')}',
          );
        }
      }

      await captureDragFrame();
      await finger.moveBy(const Offset(0, 22));
      for (var step = 0; step < 10; step++) {
        await finger.moveBy(const Offset(0, 9));
        await tester.pump(const Duration(milliseconds: 32));
        await captureDragFrame();
        if (step == 6) await h.capture(tester, '${brightness.name}-start-pull');
      }
      await finger.up();
      for (var step = 0; step < 8; step++) {
        await tester.pump(const Duration(milliseconds: 32));
        await captureDragFrame();
      }
      expect(tester.widget<FluxTextField>(_address).focusNode!.hasFocus, isTrue);
      await tester.tap(find.byKey(const ValueKey('browser-leading')));
      for (var step = 0; step < 9; step++) {
        await tester.pump(const Duration(milliseconds: 32));
        await captureDragFrame();
      }
      await tester.pumpAndSettle();
      await tester.tap(pages);
      await tester.pumpAndSettle();
      await h.capture(tester, '${brightness.name}-overview');
      await tester.tap(find.byType(Dismissible).first);
      await tester.pumpAndSettle();
      h.callbacks.onWebViewCreated!(h.platform.controller);
      await tester.pumpAndSettle();
      await tester.tap(_display);
      await tester.pumpAndSettle();
      await h.capture(tester, '${brightness.name}-address');
      tester.view.viewInsets = const FakeViewPadding(bottom: 280);
      await tester.pumpAndSettle();
      await tester.enterText(_address, 'Flutter 动画');
      await tester.pumpAndSettle();
      await h.capture(tester, '${brightness.name}-keyboard-inset');
      await tester.tap(find.byKey(const ValueKey('browser-expand-address')));
      for (var step = 0; step < 8; step++) {
        await tester.pump(const Duration(milliseconds: 32));
        if (brightness == Brightness.light) {
          await h.capture(
            tester,
            'editor-expand-${step.toString().padLeft(2, '0')}',
          );
        }
      }
      await tester.pumpAndSettle();
      await tester.enterText(
        _address,
        'Flutter 中如何实现自然的浏览器交互？\n希望下拉、编辑和页面切换都能保持连续。',
      );
      await tester.pumpAndSettle();
      await h.capture(tester, '${brightness.name}-expanded-editor');
      await tester.tap(find.byKey(const ValueKey('browser-collapse-address')));
      for (var step = 0; step < 8; step++) {
        await tester.pump(const Duration(milliseconds: 32));
        if (brightness == Brightness.light) {
          await h.capture(
            tester,
            'editor-collapse-${step.toString().padLeft(2, '0')}',
          );
        }
      }
      await tester.pumpAndSettle();
      if (brightness == Brightness.light) {
        await h.capture(tester, 'editor-collapse-rest');
      }
      tester.view.viewInsets = const FakeViewPadding();
      await tester.testTextInput.receiveAction(TextInputAction.go);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 13));
      await h.capture(tester, '${brightness.name}-slow-search');
      h.fail();
      await tester.pumpAndSettle();
      await h.capture(tester, '${brightness.name}-fallback');
      h.start(_url);
      await h.finish(tester);
      await tester.tap(find.byKey(const ValueKey('browser-menu')));
      await tester.pumpAndSettle();
      await h.capture(tester, '${brightness.name}-tools');
      h.navigator.currentState!.pop();
      await tester.pumpAndSettle();
      await h.prepareSnapshot(tester);
      await tester.tap(find.byTooltip('收起到底部'));
      await tester.pump();
      await tester.pump();
      for (var frame = 0; frame < 7; frame++) {
        await tester.pump(const Duration(milliseconds: 60));
        await h.capture(tester, '${brightness.name}-minimize-$frame');
      }
      await tester.pumpAndSettle();
      final session = (await h.tabs.take(h.tabs.lastBrowserPage!))!;
      WebViewPage.restore(h.navigator.currentState!, session);
      await tester.pump();
      h.callbacks.onWebViewCreated!(h.platform.controller);
      for (var frame = 0; frame < 11; frame++) {
        await tester.pump(const Duration(milliseconds: 60));
        await h.capture(tester, '${brightness.name}-restore-$frame');
      }
      await tester.pumpAndSettle();
      await h.dispose(tester);
    }
    final desktop = _Harness();
    desktop.platform.controller.title = '让浏览更轻松';
    final previousShadows = debugDisableShadows;
    try {
      debugDisableShadows = false;
      await desktop.mount(tester, size: const Size(1200, 800), desktop: true);
      await tester.tap(_display);
      await tester.pumpAndSettle();
      await desktop.capture(tester, 'desktop-address');
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      final engine = find.byKey(const ValueKey('browser-search-engine'));
      await mouse.addPointer(location: tester.getCenter(engine));
      await tester.pumpAndSettle();
      await desktop.capture(tester, 'desktop-engine-hover');
      await mouse.down(tester.getCenter(engine));
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pumpAndSettle();
      await mouse.moveTo(tester.getCenter(find.text('Bing')));
      await tester.pumpAndSettle();
      await desktop.capture(tester, 'desktop-engine-menu');
      await mouse.up();
      await tester.pumpAndSettle();
      await mouse.removePointer();
      await tester.tap(find.byKey(const ValueKey('browser-desktop-new')));
      await tester.pumpAndSettle();
      await desktop.capture(tester, 'desktop-start');
    } finally {
      debugDisableShadows = previousShadows;
    }
    expect(tester.takeException(), isNull);
    await desktop.dispose(tester);
    final narrow = _Harness();
    narrow.platform.controller.title = '让浏览更轻松';
    await narrow.mount(tester, size: const Size(320, 640), textScale: 1.6);
    await tester.tap(_display);
    await tester.pumpAndSettle();
    await narrow.capture(tester, 'narrow-address');
    await tester.tap(find.byKey(const ValueKey('browser-leading')));
    await tester.pumpAndSettle();
    narrow.start(BrowserSearchEngine.google.search('测试搜索').toString());
    await tester.pump(const Duration(seconds: 13));
    await narrow.capture(tester, 'narrow-slow-search');
    narrow.fail();
    await tester.pumpAndSettle();
    await narrow.capture(tester, 'narrow-fallback');
    expect(tester.takeException(), isNull);
    await narrow.dispose(tester);
  });
}

/// 仅替代测试中的原生网页内容；工具栏和动画使用真实生产组件。
class _PreviewArticle extends StatelessWidget {
  const _PreviewArticle();
  @override
  Widget build(BuildContext context) => ColoredBox(
    color: FluxTheme.of(context).colorScheme.surface,
    child: ListView(
      padding: const EdgeInsets.all(24),
      children: [
        Text('阅读 · 设计', style: FluxTheme.of(context).textTheme.labelLarge),
        const SizedBox(height: 20),
        Text('让浏览更轻松', style: FluxTheme.of(context).textTheme.headlineLarge),
        const SizedBox(height: 16),
        Text(
          '在阅读长文时，你可能想先看看引用的资料，再回到原文继续读。',
          style: FluxTheme.of(context).textTheme.bodyLarge,
        ),
        const SizedBox(height: 28),
        Container(
          height: 200,
          decoration: BoxDecoration(
            color: FluxTheme.of(context).colorScheme.secondaryContainer,
            borderRadius: BorderRadius.circular(24),
          ),
          child: Icon(
            Symbols.travel_explore_rounded,
            size: 88,
            color: FluxTheme.of(context).colorScheme.primary,
          ),
        ),
        const SizedBox(height: 28),
        Text('随时继续阅读', style: FluxTheme.of(context).textTheme.titleLarge),
        const SizedBox(height: 12),
        const Text('记下读到的位置，回来时就能接着读下去。'),
      ],
    ),
  );
}
