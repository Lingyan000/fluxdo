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
import 'package:fluxdo/widgets/browser/browser_site_row.dart';
import 'package:fluxdo/widgets/browser/browser_page_preview.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/web_history_provider.dart';
import 'package:fluxdo/services/browser_navigation.dart';
import 'package:fluxdo/services/browser_favicons.dart';
import 'package:fluxdo/services/browser_safe_area.dart';
import 'package:fluxdo/services/browser_tabs.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/browser/browser_entry_scope.dart';
import 'package:fluxdo/widgets/browser/browser_layout.dart';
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
import 'package:fluxdo/widgets/common/search_capsule.dart';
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
    Widget? webContent,
    bool desktop = false,
    Brightness brightness = Brightness.light,
    List<Map<String, String>>? history,
    FluxListMode listMode = FluxListMode.segmented,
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
      child: webContent ?? const _PreviewArticle(),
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
                extensions: [
                  FluxListGroupStyle(mode: listMode),
                  const AppRouteTransitions(
                    builders: {
                      TargetPlatform.android:
                          PredictiveBackCupertinoPageTransitionsBuilder(),
                    },
                  ),
                ],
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

  Future<List<int>> colorsAt(WidgetTester tester, List<Offset> points) async {
    return (await tester.runAsync(() async {
      final render =
          boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await render.toImage();
      try {
        final bytes = (await image.toByteData())!;
        return [
          for (final point in points)
            bytes.getUint32(
              (point.dy.floor() * image.width + point.dx.floor()) * 4,
            ),
        ];
      } finally {
        image.dispose();
      }
    }))!;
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

  Future<void> seedSnapshot(WidgetTester tester) async {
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
  }

  Future<void> prepareSnapshot(WidgetTester tester) async {
    await seedSnapshot(tester);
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

  const tabletStrip = PageStorageKey('browser-tablet-tab-strip');
  testWidgets('平板连续转屏及分屏首帧保持网页、滚动、选区和输入法连接', (tester) async {
    final h = _Harness();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await h.mount(
      tester,
      size: const Size(1194, 834),
      webContent: ListView(
        controller: scroll,
        children: const [SizedBox(height: 4000)],
      ),
    );
    expect(find.byType(BrowserBottomToolbar), findsNothing);
    expect(find.byKey(tabletStrip), findsNothing);
    final active = h.tabs.lastBrowserPage!;
    h.tabs.openInBackground(Uri.parse('https://dart.dev/'), title: 'Dart');
    await tester.pumpAndSettle();
    scroll.jumpTo(380);
    await tester.pump();
    final view = h.platform.view;
    final native = h.nativeBoundary.currentContext!.findRenderObject();
    final mounts = h.platform.mounts;
    final unmounts = h.platform.unmounts;
    const sizes = [
      Size(834, 1194),
      Size(600, 860),
      Size(599, 860),
      Size(430, 834),
      Size(768, 1024),
      Size(1194, 834),
    ];
    Future<void> resize(Size size) async {
      tester.view.physicalSize = size;
      await tester.pump();
      expect(h.tabs.lastBrowserPage, same(active));
      expect(h.platform.view, same(view));
      expect(h.platform.mounts, mounts);
      expect(h.platform.unmounts, unmounts);
      expect(h.nativeBoundary.currentContext!.findRenderObject(), same(native));
      expect(scroll.offset, 380);
      expect(h.platform.controller.loadRequests, isEmpty);
      expect(h.platform.controller.reloads, 0);
      expect(
        find.byKey(tabletStrip),
        size.width >= 600 ? findsOneWidget : findsNothing,
      );
      expect(tester.takeException(), isNull);
    }

    for (final size in sizes) {
      await resize(size);
      expect(
        find.byType(BrowserBottomToolbar),
        size.width < 600 ? findsOneWidget : findsNothing,
      );
      expect(
        tester.getRect(find.byKey(h.nativeBoundary)).height,
        greaterThan(500),
      );
    }
    await tester.tap(_display);
    await tester.pumpAndSettle();
    const query = TextEditingValue(
      text: 'flutter 平板',
      selection: TextSelection.collapsed(offset: 10),
      composing: TextRange(start: 8, end: 10),
    );
    tester.testTextInput.updateEditingValue(query);
    await tester.pump();
    final editor = tester.state<EditableTextState>(find.byType(EditableText));
    for (final expanded in [false, true]) {
      if (expanded) {
        await tester.tap(find.byKey(const ValueKey('browser-expand-address')));
        await tester.pumpAndSettle();
      }
      for (final size in sizes) {
        await resize(size);
        expect(
          tester.state<EditableTextState>(find.byType(EditableText)),
          same(editor),
        );
        expect(editor.widget.focusNode.hasFocus, isTrue);
        expect(editor.widget.controller.value, query);
      }
    }
    await h.dispose(tester);
  });

  testWidgets('平板地址栏横滑遇到分屏能取消，恢复宽屏后仍可切页，底部安全区只避让一次', (tester) async {
    final h = _Harness();
    const safe = FakeViewPadding(top: 24, bottom: 20);
    tester.view.padding = safe;
    tester.view.viewPadding = safe;
    await h.mount(tester, size: const Size(1000, 768));
    final first = h.tabs.lastBrowserPage!;
    final next = h.tabs.openInBackground(Uri.parse('https://dart.dev/'))!;
    await tester.pumpAndSettle();
    final view = find.byKey(h.nativeBoundary);
    expect(tester.getRect(view).bottom, 748);
    final tab = tester.getRect(find.byKey(ObjectKey(first)));
    final probes = [
      tab.topLeft + const Offset(24, 6),
      tab.topRight + const Offset(24, 6),
    ];
    final idle = await h.colorsAt(tester, probes);
    expect(idle.first, isNot(idle.last));
    final gesture = await tester.startGesture(tester.getCenter(_display));
    await gesture.moveBy(const Offset(-30, 0));
    await gesture.moveBy(const Offset(-245, 0));
    await tester.pump();
    expect(tester.getRect(view).left, lessThan(0));
    expect(
      await h.colorsAt(tester, probes),
      idle.reversed.toList(),
      reason: '手指仍在拖动时选中背景随网页移动',
    );
    tester.view.physicalSize = const Size(460, 768);
    await tester.pump();
    expect(tester.getRect(view).left, 0);
    expect(tester.getRect(view).bottom, 748 - browserMobileBarHeight);
    await gesture.up();
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(first));
    tester.view.physicalSize = const Size(1000, 768);
    await tester.pump();
    expect(tester.getRect(view).bottom, 748);
    expect(await h.colorsAt(tester, probes), idle);
    expect(h.platform.mounts, 1);
    expect(h.platform.unmounts, 0);
    await tester.drag(_display, const Offset(-350, 0));
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(next));
    expect(tester.takeException(), isNull);
    await h.dispose(tester);
  });

  testWidgets('平板标签长按排序、轻点切换、原位编辑和最近关闭', (tester) async {
    final h = _Harness();
    await h.mount(tester, size: const Size(1024, 768));
    final first = h.tabs.lastBrowserPage!;
    final next = h.tabs.openInBackground(
      Uri.parse('https://dart.dev/'),
      title: 'Dart',
    )!;
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byKey(tabletStrip)).dy,
      browserTabletToolbarHeight,
    );
    final from = tester.getCenter(find.byKey(ObjectKey(next)));
    final gesture = await tester.startGesture(from);
    await tester.pump(const Duration(milliseconds: 600));
    await gesture.moveBy(const Offset(-30, 0));
    await tester.pump();
    final target = tester.getCenter(find.byKey(ObjectKey(first)));
    for (var step = 1; step <= 10; step++) {
      await gesture.moveTo(
        Offset.lerp(from - const Offset(30, 0), target, step / 10)!,
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages, [next, first]);
    await tester.tap(find.byKey(ObjectKey(next)));
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(next));
    await tester.tap(_display);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-cancel-address')));
    await tester.pumpAndSettle();
    await tester.tap(_display);
    await tester.pumpAndSettle();
    expect(_address, findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('browser-cancel-address')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byKey(ObjectKey(next)),
        matching: find.byType(FluxIconButton),
      ),
    );
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(first));
    expect(h.tabs.closedBrowserPages, contains(next));
    expect(find.byKey(tabletStrip), findsNothing);
    await h.dispose(tester);
  });

  testWidgets('平板标签两端外弧连到顶栏，连续切页保留整条标签和完整起始页', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      startPage: true,
      brightness: Brightness.dark,
      size: const Size(812, 768),
    );
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byKey(const ValueKey('browser-new-page')));
      await tester.pumpAndSettle();
    }
    final tabs = h.tabs.browserPages
        .map((tab) => find.byKey(ObjectKey(tab)))
        .toList();
    final strip = tester.state(find.byKey(tabletStrip));
    final search = find.byKey(const ValueKey('browser-start-search'));
    final startRect = tester.getRect(search);
    Future<void> checkCorners(Finder active) async {
      final rect = tester.getRect(active);
      final samples = await h.colorsAt(tester, [
        Offset(rect.center.dx, rect.top - 1),
        Offset(rect.center.dx, rect.top + 1),
        Offset(rect.center.dx, rect.bottom - 3),
        for (final x in [rect.left - 2, rect.right + 1]) ...[
          Offset(x, rect.top + 1),
          Offset(x, rect.top + 11),
        ],
      ]);
      expect(samples[0], samples[1]);
      expect(samples[0], isNot(samples[2]));
      for (final i in [3, 5]) {
        expect(samples[i], samples[0], reason: '顶端外弧不能被滚动边界裁掉');
        expect(samples[i + 1], samples[2]);
      }
    }

    Future<void> switchTo(int i) async {
      await tester.tap(tabs[i]);
      await tester.pump();
      expect(tester.state(find.byKey(tabletStrip)), same(strip));
      expect(h.tabs.lastBrowserPage, h.tabs.browserPages[i]);
      expect(find.byType(BrowserPagePreview), findsNothing);
      expect(tester.getRect(search), startRect);
      for (final tab in tabs) {
        expect(tab, findsOneWidget);
      }
    }

    await checkCorners(tabs.last);
    final points = [
      for (final tab in tabs)
        tester.getRect(tab).topCenter + const Offset(0, 6),
      tester.getRect(tabs.first).topRight + const Offset(6, 6),
    ];
    final idle = await h.colorsAt(tester, points);
    final background = idle.first, selected = idle[2];
    expect(selected, isNot(background));
    await switchTo(0);
    await tester.pump(const Duration(milliseconds: 32));
    final fade = await h.colorsAt(tester, points);
    expect(fade[1], background, reason: '跨页不能扫亮中间标签');
    expect(fade[0], isNot(background));
    expect(fade[2], isNot(background));
    await tester.pumpAndSettle();
    await checkCorners(tabs.first);
    await switchTo(1);
    await tester.pump(const Duration(milliseconds: 32));
    final slide = await h.colorsAt(tester, points);
    expect(slide.last, selected, reason: '相邻切换的连体背景应滑过两枚标签的交界');
    await switchTo(0);
    expect(await h.colorsAt(tester, points), slide, reason: '反向连点的第一帧不能跳回端点');
    await tester.pumpAndSettle();
    await checkCorners(tabs.first);
    await h.dispose(tester);
  });

  testWidgets('平板减少动态时直接选中目标，网页按顺序解绑并用目标截图接回', (tester) async {
    final h = _Harness();
    await h.mount(tester, reduceMotion: true, size: const Size(980, 736));
    final first = h.tabs.lastBrowserPage!;
    final second = h.tabs.openInBackground(Uri.parse('https://dart.dev/'))!;
    await tester.pumpAndSettle();
    await h.prepareSnapshot(tester);
    final points = [
      for (final tab in [first, second])
        tester.getRect(find.byKey(ObjectKey(tab))).topCenter +
            const Offset(0, 5),
    ];
    final before = await h.colorsAt(tester, points);
    final cover = find.byKey(const ValueKey('browser-snapshot-cover'));
    final page = [
      tester.getRect(find.byKey(h.nativeBoundary)).topLeft +
          const Offset(44, 202),
    ];
    final content = await h.colorsAt(tester, page);
    for (final target in [second, first]) {
      await tester.tap(find.byKey(ObjectKey(target)));
      await tester.pump();
      expect(find.byType(BrowserPagePreview), findsNothing);
      expect(h.platform.mounts, h.platform.unmounts);
      expect(cover, findsOneWidget);
      expect(
        await h.colorsAt(tester, page),
        content,
        reason: '原生视图解绑时应保留完整画面，不能露出页面底色',
      );
      expect(await h.colorsAt(tester, points), before);
      await tester.pump();
      expect(h.tabs.lastBrowserPage, same(target));
      expect(
        await h.colorsAt(tester, points),
        target == first ? before : before.reversed.toList(),
      );
      expect(
        cover,
        target == first ? findsOneWidget : findsNothing,
        reason: '离场截图不能带入新网页',
      );
      expect(h.platform.mounts, h.platform.unmounts + 1);
      expect(h.callbacks.keepAlive, same(target.keepAlive));
      h.callbacks.onWebViewCreated!(h.platform.controller);
      await tester.pumpAndSettle();
      expect(cover, findsNothing);
    }
    await h.dispose(tester);
  });

  testWidgets('桌面点击空白网页收起建议并保留同一次网页点击', (tester) async {
    final h = _Harness();
    var clicks = 0;
    await h.mount(
      tester,
      desktop: true,
      size: const Size(1120, 760),
      webContent: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => clicks++,
        child: const SizedBox.expand(),
      ),
    );
    final suggestions = find.byKey(
      const ValueKey('browser-desktop-suggestions'),
    );
    for (final vertical in [false, true]) {
      if (vertical) {
        await tester.tap(find.byKey(const ValueKey('browser-tab-orientation')));
        await tester.pumpAndSettle();
      }
      await tester.tap(_display);
      await tester.pumpAndSettle();
      await tester.enterText(_address, '尚未提交');
      await tester.pumpAndSettle();
      expect(suggestions, findsOneWidget);
      final at =
          tester.getBottomRight(find.byKey(h.nativeBoundary)) -
          const Offset(40, 40);
      final mouse = await tester.startGesture(
        at,
        kind: PointerDeviceKind.mouse,
      );
      await tester.pump();
      expect(suggestions, findsNothing);
      expect(_address, findsNothing);
      await mouse.up();
      await mouse.removePointer();
      await tester.pumpAndSettle();
      expect(clicks, vertical ? 2 : 1);
      expect(h.platform.controller.loadRequests, isEmpty);
    }
    expect(h.platform.mounts, 1);
    expect(h.platform.unmounts, 0);
    await h.dispose(tester);
  });

  testWidgets('原生窗口直接收到网页按下事件也能收起地址建议', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(1000, 680));
    final links = h.tabs.lastBrowserPage!.desktopLinks;
    final onDown = h.platform.controller.handlers[links.pointerHandler]!;
    await tester.tap(_display);
    await tester.pumpAndSettle();
    await tester.enterText(_address, '未提交的搜索');
    await tester.pumpAndSettle();
    final menu = find.byKey(const ValueKey('browser-desktop-suggestions'));
    expect(menu, findsOneWidget);
    onDown([]);
    await tester.pumpAndSettle();
    expect(_address, findsNothing);
    expect(menu, findsNothing);
    expect(h.platform.controller.loadRequests, isEmpty);
    await h.dispose(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('桌面侧栏折叠、调宽和切换方向维持网页边界与原生实例', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(1120, 760));
    final sidebar = find.byKey(const ValueKey('browser-sidebar'));
    final orientation = find.byKey(const ValueKey('browser-tab-orientation'));
    final toggle = find.byKey(const ValueKey('browser-sidebar-collapse'));
    final web = find.byKey(h.nativeBoundary);
    final token = h.callbacks.keepAlive;
    await tester.tap(orientation);
    await tester.pumpAndSettle();
    void checkEdge() {
      expect(tester.getTopLeft(web).dx, tester.getTopRight(sidebar).dx);
      expect(tester.getBottomLeft(web).dy, tester.getBottomRight(sidebar).dy);
      expect(h.callbacks.keepAlive, same(token));
    }

    checkEdge();
    final initial = tester.getSize(sidebar).width;
    await tester.drag(
      find.byKey(const ValueKey('browser-sidebar-resize')),
      const Offset(72, 0),
    );
    await tester.pumpAndSettle();
    final resized = tester.getSize(sidebar).width;
    expect(resized, greaterThan(initial));
    checkEdge();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.getSize(sidebar).width, lessThan(initial));
    checkEdge();
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(tester.getSize(sidebar).width, resized);
    await tester.tap(orientation);
    await tester.pumpAndSettle();
    expect(sidebar, findsNothing);
    expect(tester.getTopLeft(web).dx, 0);
    expect(h.platform.mounts, 1);
    expect(h.platform.unmounts, 0);
    expect(h.platform.controller.loadRequests, isEmpty);
    await tester.tap(orientation);
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(560, 760);
    await tester.pumpAndSettle();
    expect(tester.getSize(sidebar).width, lessThan(initial));
    tester.view.physicalSize = const Size(1120, 760);
    await tester.pumpAndSettle();
    expect(tester.getSize(sidebar).width, resized);
    await tester.tap(find.byKey(const ValueKey('browser-desktop-return')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-desktop-resume')));
    await tester.pumpAndSettle();
    expect(tester.getSize(sidebar).width, resized);
    checkEdge();
    await h.dispose(tester);
  });

  testWidgets('桌面标签搜索按标题切换并保持侧栏模式', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(980, 690));
    final target = h.tabs.openInBackground(
      Uri.parse('https://dart.dev/'),
      title: '语言参考',
    )!;
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-tab-orientation')));
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    final field = find.byKey(const ValueKey('browser-tab-search'));
    expect(tester.widget(field), isA<FluxSearchBar>());
    await tester.enterText(field, '无结果');
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(of: field, matching: findAppIcon(AppIcons.cancelCircle)),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<FluxSearchBar>(field).focusNode!.hasFocus, isTrue);
    expect(tester.widget<FluxSearchBar>(field).controller!.text, isEmpty);
    await tester.enterText(field, '参考');
    await tester.pumpAndSettle();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(target));
    expect(find.byKey(const ValueKey('browser-sidebar')), findsOneWidget);
    expect(field, findsNothing);
    await h.dispose(tester);
  });

  testWidgets('桌面标签搜索用方向键跨分组定位并回车恢复，切换时滚动到选中项', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(980, 690));
    for (var index = 0; index < 14; index++) {
      h.tabs.openInBackground(Uri.parse('https://example.org/$index'));
    }
    final closed = h.tabs.openInBackground(
      Uri.parse('https://dart.dev/'),
      title: '已关闭',
    )!;
    h.tabs.closeBrowserPage(closed, remember: true);
    await tester.pumpAndSettle();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.pumpAndSettle();
    expect(find.text('已关闭').hitTestable(), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(closed));
    expect(h.tabs.closedBrowserPages, isEmpty);
    await h.dispose(tester);
  });

  testWidgets('桌面收藏快捷键和查找栏正反向回车操作当前网页', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      desktop: true,
      withToast: true,
      size: const Size(980, 690),
    );
    Future<void> shortcut(LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
    }

    await shortcut(LogicalKeyboardKey.keyD);
    expect(tester.widget<AppIcon>(findAppIcon(AppIcons.star)).fill, 1);
    await shortcut(LogicalKeyboardKey.keyF);
    await tester.enterText(
      find.byKey(const ValueKey('browser-find-input')),
      'Flux',
    );
    await tester.pump(const Duration(milliseconds: 250));
    h.platform.findController!.result(1, 3);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(h.platform.findController!.directions, [true, false]);
    expect(h.platform.findController!.queries, ['Flux']);
    await h.dispose(tester);
  });

  testWidgets('窄桌面窗口仍能从更多菜单前进', (tester) async {
    final h = _Harness();
    h.platform.controller.historyForward = true;
    await h.mount(tester, desktop: true, size: const Size(360, 680));
    expect(
      h.callbacks.initialSettings.allowsBackForwardNavigationGestures,
      isFalse,
    );
    await tester.tap(find.byKey(const ValueKey('browser-menu')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(h.navigator.currentContext!.l10n.webview_goForward),
    );
    await tester.pumpAndSettle();
    expect(h.platform.controller.forwards, 1);
    await h.dispose(tester);
  });

  testWidgets('桌面键盘选中已打开的历史建议时切换标签，保留原页', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(1120, 760));
    final original = h.tabs.lastBrowserPage!;
    final target = h.tabs.openInBackground(Uri.parse('https://dart.dev/'))!;
    await tester.pumpAndSettle();
    await tester.tap(_display);
    await tester.pumpAndSettle();
    await tester.enterText(_address, 'dart');
    await tester.pumpAndSettle();
    expect(
      find.text(h.navigator.currentContext!.l10n.webview_tabOpen),
      findsOneWidget,
    );
    for (var i = 0; i < 2; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
    }
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(target));
    expect(h.tabs.tabs, contains(original));
    await h.dispose(tester);
  });

  for (final mode in FluxListMode.values) {
    testWidgets('起始页和历史记录服从列表风格，更多菜单可另开标签（$mode）', (tester) async {
      final h = _Harness();
      await h.mount(tester, startPage: true, withToast: true, listMode: mode);
      final l = h.navigator.currentContext!.l10n;
      final original = h.tabs.lastBrowserPage!;
      final group = find.ancestor(
        of: find.text('Dart 语言指南'),
        matching: find.byType(FluxListGroup),
      );
      expect(
        tester.widget<FluxListGroup>(group).color,
        mode == FluxListMode.segmented ? isNotNull : isNull,
      );
      await tester.tap(find.text(l.webview_viewAll));
      await tester.pumpAndSettle();
      final row = find.widgetWithText(BrowserSiteRow, 'Dart 语言指南');
      expect(row, findsOneWidget);
      await tester.tap(
        find.descendant(of: row, matching: findAppIcon(AppIcons.moreHoriz)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.webview_openNewTab));
      await tester.pumpAndSettle();
      expect(h.tabs.lastBrowserPage!.url, 'https://dart.dev/');
      expect(h.tabs.tabs, contains(original));
      await h.dispose(tester);
    });
  }

  testWidgets('浏览历史侧滑可撤回，松手显示删除，点按操作不打开网页', (tester) async {
    final h = _Harness();
    await h.mount(tester, startPage: true, withToast: true);
    final l = h.navigator.currentContext!.l10n;
    final original = h.tabs.lastBrowserPage!;
    await tester.tap(find.text(l.webview_viewAll));
    await tester.pumpAndSettle();
    final row = find.widgetWithText(BrowserSiteRow, 'Dart 语言指南');
    for (final reverse in [true, false]) {
      final drag = await tester.startGesture(tester.getCenter(row));
      await drag.moveBy(const Offset(-30, 0));
      await drag.moveBy(const Offset(-60, 0));
      await tester.pump();
      if (reverse) await drag.moveBy(const Offset(58, 0));
      await tester.pump(const Duration(milliseconds: 150));
      await drag.up();
      await tester.pumpAndSettle();
      expect(
        find.text(l.myBrowser_delete),
        reverse ? findsNothing : findsOneWidget,
      );
    }
    await tester.tap(find.text(l.myBrowser_delete));
    await tester.pumpAndSettle();
    expect(find.text(l.myBrowser_historyEmpty), findsOneWidget);
    expect(h.tabs.lastBrowserPage, same(original));
    expect(h.platform.mounts, 0);
    await h.dispose(tester);
  });

  testWidgets('手机菜单清空最近关闭可以取消，确认后仍停留在原网页', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final l = h.navigator.currentContext!.l10n;
    final original = h.tabs.lastBrowserPage!;
    final closed = h.tabs.openInBackground(
      Uri.parse('https://closed.example.org'),
    )!;
    h.tabs.closeBrowserPage(closed, remember: true);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(l.common_more));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.webview_recentlyClosed));
    await tester.pumpAndSettle();
    for (final confirm in [false, true]) {
      await tester.tap(find.byTooltip(l.webview_clearClosedTabs));
      await tester.pumpAndSettle();
      await tester.tap(find.text(confirm ? l.common_clear : l.common_cancel));
      await tester.pumpAndSettle();
      expect(h.tabs.closedBrowserPages, confirm ? isEmpty : contains(closed));
    }
    expect(h.tabs.lastBrowserPage, same(original));
    expect(h.platform.mounts, 1);
    await h.dispose(tester);
  });

  for (final width in [390.0, 1024.0]) {
    testWidgets('历史页不露出社区停靠栏，返回后网页仍在原位（宽度 $width）', (tester) async {
      final h = _Harness();
      await h.mount(tester, size: Size(width, 844), withToast: true);
      h.tabs.openInBackground(Uri.parse('https://flutter.dev/'));
      await tester.pumpAndSettle();
      final native = find.byKey(h.nativeBoundary, skipOffstage: false);
      final before = tester.getRect(native);
      final l = h.navigator.currentContext!.l10n;
      await tester.tap(find.byKey(const ValueKey('browser-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.myBrowser_history));
      await tester.pumpAndSettle();
      // 停靠栏保留了退场用的卡片，隐藏后应完全移出视口且不可命中。
      final dock = find.byKey(const ValueKey('browser-dock-card'));
      expect(dock.hitTestable(), findsNothing);
      if (dock.evaluate().isNotEmpty) {
        expect(tester.getTopLeft(dock).dy, greaterThanOrEqualTo(844));
      }
      expect(h.observer.hidden.value, isTrue);
      expect(tester.getSize(native), before.size);
      await h.navigator.currentState!.maybePop();
      await tester.pumpAndSettle();
      expect(tester.getRect(native), before);
      expect(h.platform.mounts, 1);
      await h.dispose(tester);
    });
  }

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
    await tester.tap(find.text(l.webview_viewAll));
    await tester.pumpAndSettle();
    expect(find.text(l.myBrowser_history), findsOneWidget);
    expect(
      tester
          .widget<FluxEmptyState>(
            find.descendant(of: find.byType(FluxDialog), matching: empty),
          )
          .layout,
      FluxEmptyStateLayout.standard,
    );
    await h.dispose(tester);
  });

  testWidgets('桌面起始页地址栏悬停覆盖整个胶囊，上下留白都能点击编辑', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      desktop: true,
      startPage: true,
      size: const Size(1120, 760),
      brightness: Brightness.dark,
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    final shell = tester.getRect(
      find.byKey(const ValueKey('browser-address-capsule')),
    );
    expect(tester.getRect(_display), shell);
    final points = [
      shell.topCenter + const Offset(0, 3),
      shell.center,
      shell.bottomCenter - const Offset(0, 3),
    ];
    final idle = await h.colorsAt(tester, points);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: points.first);
    await tester.pumpAndSettle();
    final hover = await h.colorsAt(tester, points);
    expect(hover.first, isNot(idle.first));
    expect(hover, everyElement(hover.first));
    for (final point in [points.first, points.last]) {
      await mouse.moveTo(point);
      await mouse.down(point);
      await mouse.up();
      await tester.pumpAndSettle();
      expect(
        tester.widget<FluxTextField>(_address).focusNode!.hasFocus,
        isTrue,
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
    }
    await mouse.removePointer();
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
    expect(
      tester.getRect(_display),
      tester.getRect(find.byKey(const ValueKey('browser-address-capsule'))),
      reason: '收藏按钮不应截短地址栏悬停底色',
    );
    await tester.tap(star);
    await tester.pumpAndSettle();
    expect(tester.widget<AppIcon>(star).fill, 1);
    expect(_address, findsNothing);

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

  testWidgets('桌面连续切换起始页时每帧都保留完整页面和两个标签', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      desktop: true,
      startPage: true,
      size: const Size(1024, 720),
      brightness: Brightness.dark,
    );
    final first = h.tabs.lastBrowserPage!;
    final search = find.byKey(const ValueKey('browser-start-search'));
    final searchRect = tester.getRect(search);
    final samples = [const Offset(20, 128), searchRect.center];
    final idle = await h.colorsAt(tester, samples);
    await tester.tap(find.byKey(const ValueKey('browser-desktop-new')));
    await tester.pumpAndSettle();
    final second = h.tabs.lastBrowserPage!;
    expect(tester.widget<FluxTextField>(_address).focusNode!.hasFocus, isTrue);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    for (final target in [first, second, first, second, first]) {
      final at = tester.getCenter(find.byKey(ObjectKey(target)));
      await mouse.moveTo(at);
      await mouse.down(at);
      await tester.pump(const Duration(milliseconds: 16));
      await mouse.up();
      for (var frame = 0; frame < 3; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(find.byType(BrowserPagePreview), findsNothing);
        expect(find.byKey(ObjectKey(first)), findsOneWidget);
        expect(find.byKey(ObjectKey(second)), findsOneWidget);
        expect(tester.getRect(search), searchRect);
        expect(await h.colorsAt(tester, samples), idle);
        expect(h.tabs.lastBrowserPage, same(target));
        expect(_address, findsNothing, reason: '切回已有标签不应重新抢占地址栏焦点');
      }
    }
    expect(h.platform.mounts, 0);
    await mouse.removePointer();
    await h.dispose(tester);
  });

  testWidgets('桌面切换网页时标签不消失，原生视图按顺序解绑和接回', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(1024, 720));
    final first = h.tabs.lastBrowserPage!;
    await h.prepareSnapshot(tester);
    expect(
      first.preview,
      same(h.platform.controller.screenshot),
      reason: '桌面悬停在当前页也应有可用预览',
    );
    final other = h.tabs.openInBackground(Uri.parse('https://dart.dev/'))!;
    await tester.pumpAndSettle();
    for (final target in [other, first]) {
      await tester.tap(find.byKey(ObjectKey(target)));
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byKey(ObjectKey(first)), findsOneWidget);
      expect(find.byKey(ObjectKey(other)), findsOneWidget);
      expect(h.tabs.lastBrowserPage, same(target));
      expect(find.byType(BrowserPagePreview), findsNothing);
      expect(h.platform.mounts, h.platform.unmounts);
      if (target == first) {
        expect(
          find.byKey(const ValueKey('browser-snapshot-cover')),
          findsOneWidget,
        );
      }
      await tester.pump(const Duration(milliseconds: 16));
      expect(h.platform.mounts, h.platform.unmounts + 1);
      expect(h.callbacks.keepAlive, same(target.keepAlive));
      h.callbacks.onWebViewCreated!(h.platform.controller);
      await tester.pumpAndSettle();
    }
    expect(h.platform.controller.loadRequests, isEmpty);
    await h.dispose(tester);
  });

  testWidgets('桌面悬停覆盖整枚后台标签，激活标签内不再叠加半块背景', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      desktop: true,
      size: const Size(980, 690),
      brightness: Brightness.dark,
    );
    final active = h.tabs.lastBrowserPage!;
    final other = h.tabs.openInBackground(Uri.parse('https://dart.dev/'))!;
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    final first = tester.getRect(find.byKey(ObjectKey(active)));
    final second = tester.getRect(find.byKey(ObjectKey(other)));
    Future<List<int>> colors(Rect rect) => h.colorsAt(tester, [
      for (final x in [rect.center.dx, rect.right - 20])
        Offset(x, rect.bottom - 9),
    ]);
    final normal = await colors(first);
    final inactive = await colors(second);
    await mouse.addPointer(location: first.center);
    await tester.pump(const Duration(milliseconds: 120));
    expect(await colors(first), normal);
    await mouse.moveTo(second.center);
    await tester.pump(const Duration(milliseconds: 120));
    final hover = await colors(second);
    expect(hover.first, isNot(inactive.first));
    expect(hover.last, hover.first);
    await mouse.down(second.center);
    await mouse.up();
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(other));
    final firstTab = find.byKey(ObjectKey(active));
    final close = find.descendant(
      of: firstTab,
      matching: find.byType(FluxIconButton),
    );
    await mouse.down(tester.getCenter(close));
    await mouse.up();
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages, [other]);
    expect(h.tabs.lastBrowserPage, same(other));
    await mouse.removePointer();
    await h.dispose(tester);
  });

  testWidgets('横排标签与两侧按钮对齐，固定、挤满和滚到首尾时外弧不裁切', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(960, 700));
    final first = h.tabs.lastBrowserPage!;
    final second = h.tabs.openInBackground(Uri.parse('https://dart.dev/'))!;
    await tester.pumpAndSettle();

    final add = find.byKey(const ValueKey('browser-desktop-new'));
    Future<void> checkTabRow({bool overflow = false}) async {
      final active = find.byKey(ObjectKey(h.tabs.lastBrowserPage!));
      final tab = tester.getRect(active);
      if (!overflow || h.tabs.lastBrowserPage == h.tabs.browserPages.last) {
        final last = tester.getRect(
          find.byKey(ObjectKey(h.tabs.browserPages.last)),
        );
        final button = tester.getRect(add);
        expect(button.left, closeTo(last.right, .01));
        expect(button.width, FluxDensity.compact.minTarget);
        expect(button.center.dx - last.right, closeTo(20, .01));
      }
      if (!h.tabs.lastBrowserPage!.pinned) {
        final close = find.descendant(
          of: active,
          matching: findAppIcon(AppIcons.close),
        );
        expect(tester.getCenter(close).dy, tab.center.dy);
      }
      for (final key in [
        'browser-tab-orientation',
        'browser-tabs-button',
        'browser-desktop-new',
        if (overflow) ...[
          'browser-scroll-tabs-left',
          'browser-scroll-tabs-right',
        ],
      ]) {
        expect(
          tester.getCenter(find.byKey(ValueKey(key))).dy,
          tab.center.dy,
          reason: key,
        );
      }
      final samples = await h.colorsAt(tester, [
        Offset(tab.center.dx, tab.bottom + 1),
        Offset(tab.center.dx, tab.bottom - 1),
        for (final x in [tab.left - 2, tab.right + 1]) ...[
          Offset(x, tab.bottom - 1),
          Offset(x, tab.bottom - 10),
        ],
      ]);
      expect(samples[1], samples.first);
      for (final index in [2, 4]) {
        expect(
          samples[index],
          samples.first,
          reason: '外弧底部应与工具栏同色 $tab $index',
        );
        expect(samples[index + 1], isNot(samples.first), reason: '弧线外应露出标签栏底色');
      }
    }

    await checkTabRow();
    final button = tester.getRect(add);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    final points = [
      button.center - const Offset(12, 0),
      button.center - const Offset(16, 0),
    ];
    final idle = await h.colorsAt(tester, points);
    await mouse.addPointer(location: points.last);
    await tester.pumpAndSettle();
    final hover = await h.colorsAt(tester, points);
    expect(hover.first, isNot(idle.first));
    expect(hover.last, idle.last, reason: '热区留白也能悬停，圆底不应铺满热区');
    await mouse.removePointer();
    h.tabs.togglePinned(second);
    await tester.pumpAndSettle();
    expect(tester.getSize(find.byKey(ObjectKey(second))).width, lessThan(56));
    await checkTabRow();
    for (var i = 0; i < 10; i++) {
      h.tabs.openInBackground(Uri.parse('https://example.org/$i'));
    }
    await tester.pumpAndSettle();
    final strip = find.byKey(const PageStorageKey('browser-desktop-tab-strip'));
    final scroll = tester
        .state<ScrollableState>(
          find.descendant(of: strip, matching: find.byType(Scrollable)),
        )
        .position;
    await tester.tap(find.byKey(const ValueKey('browser-scroll-tabs-right')));
    await tester.pumpAndSettle();
    expect(scroll.pixels, greaterThan(0));
    await tester.tap(find.byKey(const ValueKey('browser-scroll-tabs-left')));
    await tester.pumpAndSettle();
    expect(scroll.pixels, 0);
    expect(h.tabs.lastBrowserPage, first);
    for (final key in [LogicalKeyboardKey.digit9, LogicalKeyboardKey.digit1]) {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pumpAndSettle();
      expect(
        h.tabs.lastBrowserPage,
        key == LogicalKeyboardKey.digit9 ? h.tabs.browserPages.last : second,
      );
      await checkTabRow(overflow: true);
    }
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
    final add = tester.getRect(
      find.byKey(const ValueKey('browser-desktop-new')),
    );
    await tester.tapAt(add.centerLeft + const Offset(2, 0));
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

  for (final startPage in [false, true]) {
    testWidgets('地址可重复唤起，取消动画中再次点按也能恢复键盘（起始页 $startPage）', (tester) async {
      final h = _Harness();
      await h.mount(tester, startPage: startPage);
      final trigger = startPage
          ? find.byKey(const ValueKey('browser-start-search'))
          : _display;
      final point = tester.getCenter(trigger);
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);
      final editor = tester.state<EditableTextState>(find.byType(EditableText));
      tester.testTextInput.hide();
      await tester.pump();
      await tester.tapAt(tester.getTopLeft(_address) + const Offset(22, 22));
      await tester.pumpAndSettle();
      expect(tester.testTextInput.isVisible, isTrue);
      expect(
        tester.state<EditableTextState>(find.byType(EditableText)),
        same(editor),
      );
      for (final delay in [250, 24, 80]) {
        await tester.tap(find.byKey(const ValueKey('browser-cancel-address')));
        await tester.pump();
        await tester.pump(Duration(milliseconds: delay));
        await tester.tapAt(point);
        await tester.pumpAndSettle();
        expect(_address, findsOneWidget, reason: '取消后 $delay 毫秒重新点按');
        expect(tester.testTextInput.isVisible, isTrue);
        expect(
          tester.widget<FluxTextField>(_address).focusNode!.hasFocus,
          isTrue,
        );
      }
      await h.dispose(tester);
    });
  }

  testWidgets('点击起始页搜索时立即聚焦，顶栏和建议连续展开，状态栏与顶栏同色', (tester) async {
    for (final brightness in Brightness.values) {
      final h = _Harness();
      await h.mount(tester, startPage: true, brightness: brightness);
      tester.view.padding = const FakeViewPadding(top: 32);
      tester.view.viewPadding = const FakeViewPadding(top: 32);
      await tester.pumpAndSettle();
      final search = find.byKey(const ValueKey('browser-start-search'));
      expect(
        find.ancestor(of: search, matching: find.byType(SearchCapsule)),
        findsOneWidget,
      );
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
      final clip = tester.renderObject<RenderClipRect>(suggestions);
      double visibleHeight() =>
          clip.describeApproximatePaintClip(clip.child!)!.height;
      expect(visibleHeight(), 0);
      final contentSize = clip.size;
      final field = find.byKey(const ValueKey('browser-address-field'));
      expect(tester.getCenter(field).dy, closeTo(rest.center.dy, 1));
      await tester.pump(const Duration(milliseconds: 40));
      final earlyAlpha = tester.widget<ModalBarrier>(scrim).color!.a;
      expect(earlyAlpha, greaterThan(0));
      expect(tester.getRect(search), rest);
      final partialHeight = visibleHeight();
      expect(tester.getCenter(field).dy, lessThan(rest.center.dy));
      await tester.pump(const Duration(milliseconds: 120));
      expect(visibleHeight(), greaterThan(partialHeight));
      expect(
        tester.getTopLeft(suggestions).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(field).dy),
        reason: '搜索框移动时也不应挡住搜索引擎或第一行建议',
      );
      await tester.pumpAndSettle();
      expect(visibleHeight(), contentSize.height);
      expect(clip.size, contentSize);
      final fieldRect = tester.getRect(field);
      final close = find.byKey(const ValueKey('browser-cancel-address'));
      final bar = tester.getRect(find.byType(BrowserToolbar));
      expect(
        fieldRect.center.dy,
        bar.top + 32 + SearchCapsule.editRowHeight / 2,
      );
      expect(fieldRect.height, SearchCapsule.editHeight);
      expect(fieldRect.left, SearchCapsule.inset);
      expect(fieldRect.width, 310);
      expect(
        tester.getSize(close),
        const Size.square(SearchCapsule.editHeight),
      );
      expect(tester.getCenter(close).dy, fieldRect.center.dy);
      expect(tester.getTopLeft(close).dx - fieldRect.right, FluxSpacing.small);
      expect(
        find.descendant(of: close, matching: findAppIcon(AppIcons.close)),
        findsOneWidget,
      );
      expect(
        find.ancestor(of: _address, matching: find.byType(SearchCapsule)),
        findsOneWidget,
      );
      expect(
        tester.widget<ModalBarrier>(scrim).color!.a,
        greaterThan(earlyAlpha),
      );
      expect(tester.getTopLeft(scrim).dy, 0);
      expect(tester.widget<ModalBarrier>(scrim).color!.a, 1);
      expect(
        tester.getTopLeft(suggestions).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(field).dy),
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
      final clear = find.descendant(
        of: field,
        matching: findAppIcon(AppIcons.cancelCircle),
      );
      expect(clear, findsNothing);
      await tester.enterText(_address, '继续搜索');
      await tester.pumpAndSettle();
      expect(tester.getRect(field), fieldRect);
      await tester.tap(clear);
      await tester.pumpAndSettle();
      expect(clear, findsNothing);
      expect(
        tester.widget<FluxTextField>(_address).focusNode!.hasFocus,
        isTrue,
      );
      expect(tester.testTextInput.isVisible, isTrue);
      expect(tester.getRect(field), fieldRect);
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(_address, findsNothing);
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
      final clip = tester.renderObject<RenderClipRect>(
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
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    expect(
      find.byKey(const ValueKey('browser-expand-address')).hitTestable(),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('browser-search-engine')).hitTestable(),
      findsOneWidget,
    );
    await tester.tapAt(tester.getTopLeft(_address) + const Offset(26, 22));
    await tester.pumpAndSettle();
    expect(tester.testTextInput.isVisible, isTrue);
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
    expect(find.text('全屏输入'), findsOneWidget);
    expect(
      tester.getTopLeft(expandButton).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(_address).dy),
    );
    await tester.enterText(_address, '正在输入');
    await tester.pumpAndSettle();
    final compact = tester.getRect(_address);
    await tester.tap(expandButton);
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 32));
      final render = editable.renderEditable;
      final caret = render.getLocalRectForCaret(controller.selection.extent);
      expect(
        render.localToGlobal(caret.center).dy,
        closeTo(compact.center.dy, 6),
        reason: '展开时首行应留在顶部，不随输入区增高先下沉再跳回',
      );
    }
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
    expect(tester.getSize(_address).height, SearchCapsule.editHeight);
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

  testWidgets(
    '长按前进后退只读取当前原生网页的访问路径，点选按原始偏移跳转',
    (tester) async {
      final h = _Harness();
      h.platform.controller.historyForward = true;
      await h.mount(tester);
      expect(
        h.callbacks.initialSettings.allowsBackForwardNavigationGestures,
        isTrue,
      );
      final controller = h.platform.controller;
      final channel = MethodChannel('fluxdo/webview/${controller.channelId}');
      final messenger = tester.binding.defaultBinaryMessenger;
      final choices = <Object?>[];
      final reads = <Object?>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'navigationHistory') {
          reads.add(call.arguments);
          final sign = call.arguments == true ? 1 : -1;
          return [
            for (final offset in [sign, sign * 2])
              {
                'offset': offset,
                'title': '访问记录 $offset',
                'url': 'https://example.org/$offset',
              },
          ];
        }
        if (call.method == 'goToHistoryEntry') {
          choices.add(call.arguments);
          return true;
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      for (final forward in [false, true]) {
        final key = forward ? 'browser-forward' : 'browser-back';
        await tester.longPress(find.byKey(ValueKey(key)));
        await tester.pumpAndSettle();
        final offset = forward ? 2 : -2;
        await tester.tap(find.text('访问记录 $offset'));
        await tester.pumpAndSettle();
        expect(choices.last, {
          'offset': offset,
          'url': 'https://example.org/$offset',
        });
      }
      expect(reads, [false, true]);
      expect(choices, hasLength(2));
      expect(controller.backs, 0);
      expect(controller.forwards, 0);
      expect(controller.loadRequests, isEmpty);
      expect(h.platform.mounts, 1);
      await h.dispose(tester);
    },
    variant: TargetPlatformVariant(const {
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('起始页再点底栏主页按钮会直接编辑地址', (tester) async {
    final h = _Harness();
    await h.mount(tester, startPage: true);
    await tester.tap(findAppIcon(AppIcons.home));
    await tester.pumpAndSettle();
    expect(tester.widget<FluxTextField>(_address).focusNode!.hasFocus, isTrue);
    expect(h.platform.mounts, 0);
    await h.dispose(tester);
  });

  testWidgets('起始页同时显示两项继续浏览与去重的历史，收藏捷径切回最近标签', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      startPage: true,
      history: [
        {
          'url': 'https://flutter.dev/',
          'title': '同一页面的历史',
          'visitedAt': '2026-11-08T10:00:00',
        },
        {
          'url': 'https://dart.dev/',
          'title': 'Dart 语言指南',
          'visitedAt': '2026-11-08T09:00:00',
        },
      ],
    );
    final initial = h.tabs.lastBrowserPage!;
    h.tabs.openInBackground(Uri.parse('https://flutter.dev/'), title: '较早的页面');
    h.tabs.openInBackground(Uri.parse('https://example.org'), title: '另一个页面');
    final last = h.tabs.openInBackground(
      Uri.parse('https://flutter.dev/'),
      title: '刚看的页面',
    );
    await tester.pumpAndSettle();
    expect(find.text('继续浏览'), findsOneWidget);
    expect(find.text('较早的页面'), findsNothing);
    expect(find.text('另一个页面'), findsOneWidget);
    expect(find.text('最近浏览'), findsOneWidget);
    expect(find.text('Dart 语言指南'), findsOneWidget);
    expect(find.text('同一页面的历史'), findsNothing);
    expect(
      tester.getTopLeft(find.text('刚看的页面')).dy,
      lessThan(tester.getTopLeft(find.text('另一个页面')).dy),
    );
    await tester.tap(find.text('Flutter 开发文档'));
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(last));
    expect(h.tabs.tabs, contains(initial));
    expect(initial.isStartPage, isTrue);
    expect(h.tabs.browserPages, hasLength(4));
    await h.dispose(tester);
  });

  testWidgets('地址建议合并已打开的收藏和历史，可填入编辑或直接切换，不改当前网页', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final initial = h.tabs.lastBrowserPage!;
    h.tabs.openInBackground(Uri.parse('https://flutter.dev/'));
    final other = h.tabs.openInBackground(Uri.parse('https://dart.dev/'));
    h.tabs.openInBackground(
      Uri.parse('https://example.org/'),
      title: '尚未访问的标签',
    );
    await tester.pumpAndSettle();
    await tester.tap(_display);
    await tester.pumpAndSettle();
    expect(find.text('已打开'), findsNWidgets(3));
    expect(find.text('尚未访问的标签'), findsOneWidget);
    expect(find.text('Dart 语言指南'), findsOneWidget);
    final history = find.ancestor(
      of: find.text('Dart 语言指南'),
      matching: find.byType(FluxListRow),
    );
    await tester.tap(
      find.descendant(of: history, matching: find.byType(FluxIconButton)),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<FluxTextField>(_address).controller!.text, other!.url);
    expect(h.tabs.lastBrowserPage, same(initial));
    expect(find.text('已打开'), findsOneWidget);
    await tester.tap(find.text('Dart 语言指南'));
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(other));
    expect(h.tabs.tabs, contains(initial));
    expect(initial.url, _url);
    expect(_address, findsNothing);
    expect(h.tabs.browserPages, hasLength(4));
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
    expect(h.platform.mounts, 1);
    expect(h.platform.unmounts, 0);
    await tester.tap(find.byTooltip('前进'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<BrowserToolbar>(find.byType(BrowserToolbar)).url,
      'https://flutter.dev/',
    );
    expect(controller.loadRequests, ['https://flutter.dev/']);
    expect(h.platform.mounts, 1);
    expect(h.platform.unmounts, 0);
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

  void expectSilentClose() {
    expect(find.text('撤销'), findsNothing);
    expect(find.text('已关闭页面'), findsNothing);
    expect(find.textContaining(RegExp(r'^已关闭 \d+ 个标签页$')), findsNothing);
  }

  Future<void> reopenOnlyRecentTab(WidgetTester tester) async {
    await tester.tap(find.byKey(const ValueKey('browser-recent-tabs')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('browser-recent-list')),
        matching: find.byType(FluxListRow),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('菜单关闭最后一页不弹提示，重新进入后可从最近关闭恢复原网页', (tester) async {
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
    expectSilentClose();
    expect(h.tabs.closedBrowserPages, [original]);
    await tester.tap(find.text('打开网页'));
    await tester.pumpAndSettle();
    final active = h.tabs.lastBrowserPage;
    final route = h.observer.currentRoute;
    await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
    await tester.pumpAndSettle();
    await reopenOnlyRecentTab(tester);
    expect(h.observer.currentRoute, same(route));
    expect(h.tabs.browserPages, [original, active]);
    expect(h.tabs.lastBrowserPage, same(original));
    expect(h.tabs.closedBrowserPages, isEmpty);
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

  testWidgets('多选模式中只选了唯一的标签，也按单页静默关闭', (tester) async {
    final h = _Harness();
    await h.mount(tester, withToast: true);
    final original = h.tabs.browserPages.single;
    await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
    await tester.pumpAndSettle();
    await tester.longPress(find.byKey(ObjectKey(original)));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-close-selected')));
    await tester.pumpAndSettle();
    expectSilentClose();
    expect(find.byType(WebViewPage), findsNothing);
    expect(h.tabs.closedBrowserPages, [original]);
    await h.dispose(tester);
  });

  testWidgets('桌面关闭后台和前台单页都不弹提示，快捷键仍可恢复', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      desktop: true,
      withToast: true,
      size: const Size(980, 690),
    );
    final original = h.tabs.browserPages.single;
    final other = h.tabs.openInBackground(
      Uri.parse('https://dart.dev/'),
      title: '参考文档',
    )!;
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('关闭「参考文档」'));
    await tester.pumpAndSettle();
    expectSilentClose();
    expect(h.tabs.lastBrowserPage, same(original));
    expect(h.tabs.closedBrowserPages, [other]);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyT);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(other));
    expect(h.tabs.closedBrowserPages, isEmpty);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyW);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    expectSilentClose();
    expect(h.tabs.lastBrowserPage, same(original));
    expect(h.tabs.closedBrowserPages, [other]);
    await h.dispose(tester);
  });

  testWidgets('菜单展开保持底栏位置，下拉撤回和关闭不改变网页尺寸', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final native = find.byKey(h.nativeBoundary);
    final rect = tester.getRect(native);
    final button = find.byKey(const ValueKey('browser-menu'));
    final at = tester.getCenter(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(tester.getCenter(button.last), at);
    expect(tester.getRect(native), rect);
    final handle = find.byKey(const ValueKey('browser-menu-handle'));
    final y = tester.getTopLeft(handle).dy;
    final finger = await tester.startGesture(tester.getCenter(handle));
    await finger.moveBy(const Offset(0, 26));
    await finger.moveBy(const Offset(0, 54));
    await tester.pump();
    expect(tester.getTopLeft(handle).dy, greaterThan(y));
    await finger.moveBy(const Offset(0, -40));
    await finger.up();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(handle).dy, closeTo(y, .1));
    final interrupted = await tester.startGesture(tester.getCenter(handle));
    await interrupted.moveBy(const Offset(0, 26));
    await interrupted.moveBy(const Offset(0, 174));
    await tester.pump();
    await interrupted.cancel();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(handle).dy, closeTo(y, .1));
    await tester.drag(handle, const Offset(0, 190));
    await tester.pump();
    final released = tester.getTopLeft(handle).dy;
    await tester.pump(const Duration(milliseconds: 32));
    expect(tester.getTopLeft(handle).dy, greaterThan(released));
    await tester.pumpAndSettle();
    expect(handle, findsNothing);
    expect(tester.getRect(native), rect);
    expect(h.platform.mounts, 1);
    await h.dispose(tester);
  });

  testWidgets('总览的多选和最近关闭优先处理返回，遮罩、拖动与取消不会切到下层网页', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final current = h.tabs.lastBrowserPage!;
    final other = h.tabs.openInBackground(Uri.parse('https://dart.dev/'))!;
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
    await tester.pumpAndSettle();
    final card = find.byKey(ObjectKey(other));
    final recent = find.byKey(const ValueKey('browser-recent-tabs'));
    final handle = find.byKey(const ValueKey('browser-recent-handle'));
    final selected = find.byKey(const ValueKey('browser-close-selected'));
    await tester.longPress(card);
    await tester.pumpAndSettle();
    expect(selected, findsOneWidget);
    await h.navigator.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(selected, findsNothing);
    expect(card, findsOneWidget);
    final rect = tester.getRect(card);
    for (var i = 0; i < 3; i++) {
      await tester.tap(recent);
      await tester.pumpAndSettle();
      expect(handle, findsOneWidget);
      expect(tester.getRect(card), rect);
      if (i == 0) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else if (i == 1) {
        await tester.tapAt(rect.center);
      } else {
        final drag = await tester.startGesture(tester.getCenter(handle));
        await drag.moveBy(const Offset(0, 54));
        await tester.pump();
        await drag.cancel();
        await tester.pumpAndSettle();
        expect(handle, findsOneWidget);
        await tester.drag(handle, const Offset(0, 88));
      }
      await tester.pumpAndSettle();
      expect(handle, findsNothing);
      expect(card, findsOneWidget);
      expect(h.tabs.lastBrowserPage, same(current));
    }
    await h.navigator.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(card, findsNothing);
    expect(h.platform.mounts, 1);
    await h.dispose(tester);
  });

  testWidgets('总览卡片斜滑先滚动列表，横滑过半仍能撤回或被系统取消', (tester) async {
    final h = _Harness();
    tester.view.gestureSettings = const ui.GestureSettings(
      physicalTouchSlop: 8,
    );
    await h.mount(tester);
    for (var i = 0; i < 9; i++) {
      h.tabs.openInBackground(Uri.parse('https://example.org/$i'));
    }
    final current = h.tabs.lastBrowserPage!;
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
    await tester.pumpAndSettle();
    final card = find.byKey(ObjectKey(current));
    final origin = tester.getCenter(card);
    final diagonal = await tester.startGesture(origin);
    await diagonal.moveBy(const Offset(26, -16));
    await diagonal.moveBy(const Offset(72, -72));
    await tester.pump();
    await diagonal.up();
    await tester.pumpAndSettle();
    expect(tester.getCenter(card).dy, lessThan(origin.dy));
    for (final cancel in [true, false]) {
      final drag = await tester.startGesture(tester.getCenter(card));
      await drag.moveBy(const Offset(26, 0));
      await drag.moveBy(const Offset(85, 0));
      await tester.pump();
      final content = find.byKey(ValueKey(current));
      expect(tester.getCenter(content).dx, greaterThan(origin.dx + 80));
      if (cancel) {
        await drag.cancel();
      } else {
        await drag.moveBy(const Offset(-100, 0));
        await drag.up();
      }
      await tester.pumpAndSettle();
      expect(h.tabs.browserPages, hasLength(10));
      expect(tester.getCenter(content).dx, closeTo(origin.dx, .1));
    }
    final grid = find.byKey(const ValueKey('browser-overview-grid'));
    final bar = find.byKey(const ValueKey('browser-recent-tabs'));
    expect(tester.getBottomLeft(grid).dy, tester.getTopLeft(bar).dy);
    final scroll = tester.widget<GridView>(grid).controller!;
    scroll.jumpTo(scroll.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final last = find.byKey(ObjectKey(h.tabs.browserPages.last));
    expect(last.hitTestable(), findsOneWidget);
    expect(tester.getBottomLeft(last).dy, lessThan(tester.getTopLeft(bar).dy));
    await h.dispose(tester);
  });

  testWidgets('标签总览跨列数保留可见项，转屏取消未完成的侧滑和旧布局动画', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    for (var i = 0; i < 25; i++) {
      h.tabs.openInBackground(Uri.parse('https://example.org/$i'));
    }
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
    await tester.pumpAndSettle();
    final grid = find.byKey(const ValueKey('browser-overview-grid'));
    final scroll = tester.widget<GridView>(grid).controller!;
    final cards = h.tabs.browserPages;
    final step =
        tester.getTopLeft(find.byKey(ObjectKey(cards[2]))).dy -
        tester.getTopLeft(find.byKey(ObjectKey(cards[0]))).dy;
    scroll.jumpTo(step * 6);
    await tester.pumpAndSettle();
    final anchor = find.byKey(ObjectKey(cards[12]));
    final drag = await tester.startGesture(tester.getCenter(anchor));
    await drag.moveBy(const Offset(30, 0));
    await drag.moveBy(const Offset(90, 0));
    await tester.pump();
    tester.view.physicalSize = const Size(1024, 768);
    await tester.pump();
    expect(anchor.hitTestable(), findsOneWidget);
    expect(
      tester.getTopLeft(anchor).dy,
      closeTo(tester.getTopLeft(grid).dy, 1),
    );
    await drag.up();
    await tester.pumpAndSettle();
    expect(h.tabs.closedBrowserPages, isEmpty);
    await tester.tap(find.byKey(const ValueKey('browser-toggle-list')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.byKey(const ValueKey('browser-moving-previews')),
      findsOneWidget,
    );
    tester.view.physicalSize = const Size(430, 834);
    await tester.pump();
    expect(find.byKey(const ValueKey('browser-moving-previews')), findsNothing);
    expect(anchor.hitTestable(), findsOneWidget);
    expect(
      find
          .descendant(of: grid, matching: find.byType(BrowserSiteRow))
          .hitTestable(),
      findsWidgets,
    );
    expect(h.platform.mounts, 1);
    await h.dispose(tester);
  });

  for (final reduced in [false, true]) {
    testWidgets('总览布局切换保留卡片位置，连续反向切换不复制网页实例（减少动画 $reduced）', (tester) async {
      final h = _Harness();
      await h.mount(tester, reduceMotion: reduced);
      final active = h.tabs.lastBrowserPage!;
      h.tabs.openInBackground(Uri.parse('https://example.org/other'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
      await tester.pumpAndSettle();
      final toggle = find.byKey(const ValueKey('browser-toggle-list'));
      final card = find.byKey(ObjectKey(active));
      final moving = find.byKey(const ValueKey('browser-moving-previews'));
      final original = tester.getRect(card);
      await tester.tap(toggle);
      await tester.pump();
      expect(tester.getSize(card).height, lessThan(original.height));
      if (reduced) {
        expect(moving, findsNothing);
      } else {
        final previews = find.descendant(
          of: moving,
          matching: find.byType(BrowserPagePreview),
        );
        final preview = previews.first;
        final start = tester.getRect(preview);
        expect(start.topLeft, original.topLeft);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 75));
        final middle = tester.getRect(preview);
        expect(middle.overlaps(tester.getRect(previews.last)), isFalse);
        expect(middle.width, lessThan(start.width));
        expect(middle.width, greaterThan(76));
        await tester.tap(toggle);
        await tester.pump();
        expect(tester.getRect(preview), middle);
      }
      if (reduced) await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(moving, findsNothing);
      expect(tester.getRect(card), original);
      expect(h.platform.mounts, 1);
      await h.dispose(tester);
    });
  }

  testWidgets('总览切换列表后可静默批量关闭，从最近关闭单独恢复指定页', (tester) async {
    final h = _Harness();
    await h.mount(tester, withToast: true);
    final active = h.tabs.browserPages.single;
    final a = h.tabs.openInBackground(
      Uri.parse('https://a.example.org'),
      title: '甲',
    )!;
    final b = h.tabs.openInBackground(
      Uri.parse('https://b.example.org'),
      after: a,
      title: '乙',
    )!;
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
    await tester.pumpAndSettle();
    final grid = find.byKey(const ValueKey('browser-overview-grid'));
    Finder card(BrowserTabSession page) =>
        find.descendant(of: grid, matching: find.byKey(ObjectKey(page)));
    final cardHeight = tester.getSize(card(a)).height;
    await tester.tap(find.byKey(const ValueKey('browser-toggle-list')));
    await tester.pumpAndSettle();
    expect(tester.getSize(card(a)).height, lessThan(cardHeight));
    await tester.longPress(card(a));
    await tester.pumpAndSettle();
    await tester.tap(card(b));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-close-selected')));
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages, [active]);
    expect(h.tabs.closedBrowserPages, [b, a]);
    expectSilentClose();
    await tester.tap(find.byKey(const ValueKey('browser-recent-tabs')));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byKey(const ValueKey('browser-recent-list')),
        matching: find.text('甲'),
      ),
    );
    await tester.pumpAndSettle();
    expect(h.tabs.lastBrowserPage, same(a));
    expect(h.tabs.browserPages, [active, a]);
    expect(h.tabs.closedBrowserPages, [b]);
    expect(grid, findsNothing);
    await h.dispose(tester);
  });

  testWidgets('桌面关闭其他标签包含当前页时静默切换到保留页', (tester) async {
    final h = _Harness();
    await h.mount(
      tester,
      desktop: true,
      withToast: true,
      size: const Size(1120, 760),
    );
    final active = h.tabs.browserPages.single;
    final keep = h.tabs.openInBackground(Uri.parse('https://dart.dev/'))!;
    final other = h.tabs.openInBackground(Uri.parse('https://flutter.dev/'))!;
    await tester.pumpAndSettle();
    final mouse = await tester.startGesture(
      tester.getCenter(find.byKey(ObjectKey(keep))),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await mouse.up();
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(h.navigator.currentContext!.l10n.webview_closeOthers),
    );
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages, [keep]);
    expect(h.tabs.lastBrowserPage, same(keep));
    expect(h.tabs.closedBrowserPages, [active, other]);
    expectSilentClose();
    await h.dispose(tester);
  });

  testWidgets('全部关闭只在操作前确认，取消保留原页，确认后不弹撤销提示', (tester) async {
    final h = _Harness();
    await h.mount(tester, withToast: true);
    final active = h.tabs.browserPages.single;
    final other = h.tabs.openInBackground(Uri.parse('https://dart.dev/'))!;
    final l10n = h.navigator.currentContext!.l10n;
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
    await tester.pumpAndSettle();

    Future<void> requestCloseAll() async {
      await tester.longPress(find.byKey(ObjectKey(active)));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.webview_selectAll));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('browser-close-selected')));
      await tester.pumpAndSettle();
      expect(find.text(l10n.webview_closeAllConfirm), findsOneWidget);
      expect(h.tabs.browserPages, [active, other]);
      expect(h.tabs.closedBrowserPages, isEmpty);
    }

    await requestCloseAll();
    await tester.tap(find.text(l10n.common_cancel));
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages, [active, other]);
    expectSilentClose();

    await requestCloseAll();
    await tester.tap(find.widgetWithText(FluxButton, l10n.webview_closeAll));
    await tester.pumpAndSettle();
    expect(find.byType(WebViewPage), findsNothing);
    expect(h.tabs.browserPages, isEmpty);
    expect(h.tabs.closedBrowserPages, [active, other]);
    expectSilentClose();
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
    expect(find.byKey(ObjectKey(first)), findsOneWidget);
    await tester.tap(find.byTooltip('新建页面'));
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
    final toolbar = find.byType(BrowserToolbar);
    final interrupted = await tester.startGesture(tester.getCenter(area));
    await interrupted.moveBy(const Offset(24, 0));
    await interrupted.moveBy(const Offset(145, 0));
    await tester.pump();
    expect(toolbar, findsNWidgets(2));
    final dx = tester.getTopLeft(find.byType(BrowserWebViewport)).dx;
    expect(dx, greaterThan(0));
    expect(tester.getTopLeft(toolbar.first).dx, dx);
    expect(tester.getTopRight(toolbar.last).dx, dx);
    expect(tester.widget<BrowserToolbar>(toolbar.last).url, _url);
    expect(tester.getTopLeft(area).dx, 0);
    await interrupted.cancel();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(toolbar).dx, 0);
    expect(tester.widget<BrowserToolbar>(toolbar).url, 'https://flutter.dev/');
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
    Finder card(BrowserTabSession page) => find.byKey(ObjectKey(page));
    await tester.drag(card(first), const Offset(-320, 0));
    await tester.pumpAndSettle();
    expect(h.tabs.browserPages, [second]);
    expect(card(second), findsOneWidget);
    expectSilentClose();
    await reopenOnlyRecentTab(tester);
    expect(h.tabs.browserPages, [first, second]);
    expect(h.tabs.lastBrowserPage, same(first));
    expect(h.tabs.closedBrowserPages, isEmpty);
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
    expect(
      find.text(h.navigator.currentContext!.l10n.webview_tabTitle),
      findsOneWidget,
    );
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
        find.descendant(of: button, matching: findAppIcon(AppIcons.tabs)),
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
    expect(input.textInputAction, TextInputAction.go);
    expect(input.keyboardType, TextInputType.webSearch);
    expect(
      find.ancestor(
        of: _address,
        matching: find.byType(SearchCapsuleInputShell),
      ),
      findsOneWidget,
    );
    expect(
      input.controller!.selection,
      TextSelection(baseOffset: _url.length, extentOffset: 0),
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
    await tester.tap(find.byKey(const ValueKey('browser-cancel-address')));
    for (var frame = 10; frame >= 0; frame--) {
      tester.view.viewInsets = FakeViewPadding(bottom: frame * 26.0);
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getRect(native), readingRect, reason: '键盘退场不应改变网页视口');
    }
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

  testWidgets('重定向刚更新地址就完成加载也能准备正确预览，地址编辑期间推迟到收起后', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(1024, 720));
    final controller = h.platform.controller;
    h.start('https://news.example/before');
    controller.currentUrl = 'https://news.example/after';
    h.callbacks.onUpdateVisitedHistory!(
      controller,
      Uri.parse(controller.currentUrl),
      false,
    );
    await h.finish(tester);
    await h.seedSnapshot(tester);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    expect(_address, findsOneWidget);
    expect(h.tabs.lastBrowserPage!.preview, isNull);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(_address, findsNothing);
    expect(h.tabs.lastBrowserPage!.preview, same(controller.screenshot));
    expect(h.tabs.lastBrowserPage!.url, controller.currentUrl);
    await h.dispose(tester);
  });

  testWidgets('视口变动后收起保留卡片缩略图，转场不把旧位置盖回网页', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await h.prepareSnapshot(tester);
    final controller = h.platform.controller;
    h.callbacks.onScrollChanged!(controller, 0, 680);
    await tester.tap(find.byTooltip('收起到底部'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final tab = h.tabs.tabs.single;
    expect(tab.preview, same(controller.screenshot));
    expect(tab.transitionPreview, isNull);
    expect(find.byKey(const ValueKey('browser-snapshot-cover')), findsNothing);
    await tester.pumpAndSettle();
    expect(tab.preview, same(controller.screenshot));
    await h.dispose(tester);
  });

  testWidgets('滚动后立刻进入总览仍有上次预览，新页面不能沿用旧图', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    final tab = h.tabs.lastBrowserPage!;
    await h.prepareSnapshot(tester);
    final image = h.platform.controller.screenshot!;
    final calls = h.platform.controller.screenshotRequests.length;
    await tester.tap(find.byKey(h.nativeBoundary));
    h.callbacks.onScrollChanged!(h.platform.controller, 0, 280);
    await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
    await tester.pumpAndSettle();
    expect(tab.preview, same(image));
    expect(h.platform.controller.screenshotRequests, hasLength(calls));
    await tester.tap(find.byKey(ObjectKey(tab)));
    await tester.pumpAndSettle();
    h.start('https://other.example/');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
    await tester.pumpAndSettle();
    expect(tab.preview, isNull);
    await h.dispose(tester);
  });

  testWidgets('首图为空时总览先打开，原生网页可截图后自动补上', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await h.seedSnapshot(tester);
    final controller = h.platform.controller;
    var attempts = 0;
    controller.screenshotCallback = () async =>
        ++attempts == 1 ? null : controller.screenshot;
    await tester.tap(find.byKey(const ValueKey('browser-tabs-button')));
    await tester.pump();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is BrowserTabOverview &&
            widget.activeTab == h.tabs.lastBrowserPage,
      ),
      findsOneWidget,
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(h.tabs.lastBrowserPage!.preview, same(controller.screenshot));
    expect(
      find.descendant(
        of: find.byType(BrowserPagePreview),
        matching: find.byType(Image),
      ),
      findsWidgets,
    );
    await h.dispose(tester);
  });

  testWidgets('上一张截图还未返回时继续滚动，空闲后仍会准备新图', (tester) async {
    final h = _Harness();
    await h.mount(tester);
    await h.seedSnapshot(tester);
    final controller = h.platform.controller;
    final previous = Completer<Uint8List?>();
    var calls = 0;
    controller.screenshotCallback = () async =>
        ++calls == 1 ? await previous.future : controller.screenshot;
    h.callbacks.onScrollChanged!(controller, 0, 80);
    await tester.pump(const Duration(milliseconds: 500));
    h.callbacks.onScrollChanged!(controller, 0, 160);
    await tester.pump(const Duration(milliseconds: 500));
    expect(calls, 1);
    previous.complete(null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
    expect(calls, 2);
    await tester.tap(find.byTooltip('收起到底部'));
    await tester.pumpAndSettle();
    expect(h.tabs.tabs.single.preview, same(controller.screenshot));
    await h.dispose(tester);
  });

  testWidgets('网页返回站点图标后更新当前标签和同源历史，切换来源不串图', (tester) async {
    final h = _Harness();
    await h.mount(tester, desktop: true, size: const Size(1024, 720));
    final bytes = await tester.runAsync(() async {
      final image = await createTestImage(width: 64, height: 64);
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      image.dispose();
      return data!.buffer.asUint8List();
    });
    const url = 'https://icons.example/article';
    final icon = BrowserFavicons.instance.lookup(url)!;
    final sources = <String>[];
    h.platform.controller.asyncScript = (_, args) async {
      sources.add(args['expectedOrigin'] as String);
      return CallAsyncJavaScriptResult(value: base64Encode(bytes!));
    };
    h.start(url);
    await h.finish(tester);
    expect(sources, ['https://icons.example']);
    expect(icon.value, orderedEquals(bytes!));
    expect(
      BrowserFavicons.instance.lookup('https://icons.example/other'),
      same(icon),
    );
    final tab = find.byKey(ObjectKey(h.tabs.lastBrowserPage!));
    final image = find.descendant(
      of: tab,
      matching: find.byWidgetPredicate(
        (w) => w is Image && w.image == MemoryImage(icon.value!),
      ),
    );
    expect(image, findsOneWidget);
    h.start('https://another.example/');
    await tester.pump();
    expect(image, findsNothing);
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
    final interrupted = await tester.startGesture(tester.getCenter(area));
    await interrupted.moveBy(const Offset(0, 24));
    await interrupted.moveBy(const Offset(0, 340));
    await tester.pump();
    await interrupted.cancel();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(surface), Offset.zero);
    expect(h.tabs.tabs, isEmpty);
    expect(h.navigator.currentState!.userGestureInProgress, isFalse);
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

    testWidgets('起始页进入普通网页，贴底栏和五个按钮原位不动，滚到底后末行仍可点', (tester) async {
      final h = _Harness();
      tester.view.padding = const FakeViewPadding(top: 36, bottom: 22);
      tester.view.viewPadding = const FakeViewPadding(top: 36, bottom: 22);
      var taps = 0;
      final last = find.byKey(const ValueKey('web-last'));
      await h.mount(
        tester,
        startPage: true,
        webContent: ListView(
          padding: EdgeInsets.zero,
          children: [
            const SizedBox(height: 1200),
            GestureDetector(
              key: const ValueKey('web-last'),
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
              child: const SizedBox(height: 48),
            ),
          ],
        ),
      );
      final bar = find.byType(BrowserActionBar);
      List<Rect> controls() => [
        tester.getRect(bar),
        for (final button
            in find
                .descendant(of: bar, matching: find.byType(FluxIconButton))
                .evaluate())
          tester.getRect(find.byWidget(button.widget)),
      ];
      final before = controls();
      expect(before, hasLength(6));
      expect(before.first, const Rect.fromLTWH(0, 770, 390, 74));
      await tester.tap(find.text('Flutter 开发文档'));
      await tester.pumpAndSettle();
      h.callbacks.onWebViewCreated!(h.platform.controller);
      await tester.pumpAndSettle();
      h.start(h.platform.controller.currentUrl);
      await h.finish(tester);
      expect(controls(), before);
      expect(page(tester, h), const Rect.fromLTRB(0, 88, 390, 770));
      expect(tester.getSize(_display).height, greaterThanOrEqualTo(48));
      expect(
        tester
            .getSize(find.byKey(const ValueKey('browser-address-capsule')))
            .height,
        40,
      );
      final native = find.byKey(h.nativeBoundary);
      await tester.drag(native, const Offset(0, -950));
      await tester.pumpAndSettle();
      expect(tester.getBottomLeft(last).dy, tester.getTopLeft(bar).dy);
      await tester.tapAt(tester.getBottomLeft(last) + const Offset(140, -2));
      await tester.pump();
      expect(taps, 1);
      await tester.tap(findAppIcon(AppIcons.home));
      await tester.pumpAndSettle();
      expect(controls(), before);
      expect(h.platform.mounts, 1);
      expect(h.platform.unmounts, 0);
      await h.dispose(tester);
    });

    testWidgets(
      '旋转与键盘切换只避让一次，网页始终在操作栏或键盘上方',
      (tester) async {
        final h = _Harness();
        const portrait = FakeViewPadding(top: 36, bottom: 24);
        tester.view.padding = portrait;
        tester.view.viewPadding = portrait;
        await h.mount(tester);
        final bar = find.byType(BrowserActionBar);
        void checkEdge(double bottom) {
          expect(tester.getTopLeft(bar).dy, bottom);
          expect(page(tester, h).bottom, bottom);
          expect(viewport(tester).unsafe.bottom, 0);
        }

        checkEdge(844 - 52 - 24);
        tester.view.physicalSize = landscape;
        tester.view.padding = notch;
        tester.view.viewPadding = notch;
        await tester.pumpAndSettle();
        checkEdge(390 - 52 - 21);
        tester.view.physicalSize = const Size(390, 844);
        tester.view.padding = portrait;
        tester.view.viewPadding = portrait;
        await tester.pumpAndSettle();
        checkEdge(844 - 52 - 24);
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        expect(page(tester, h).bottom, 544);
        tester.view.viewInsets = const FakeViewPadding();
        await tester.pumpAndSettle();
        checkEdge(844 - 52 - 24);
        expect(h.platform.mounts, 1);
        expect(h.platform.unmounts, 0);
        await h.dispose(tester);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.iOS,
      }),
    );

    testWidgets('深色主题打开浅色网站，编辑不透出网页，底栏不遮挡网页最后一行', (tester) async {
      final h = _Harness();
      tester.view.padding = const FakeViewPadding(top: 36, bottom: 22);
      tester.view.viewPadding = const FakeViewPadding(top: 36, bottom: 22);
      var taps = 0;
      await h.mount(
        tester,
        brightness: Brightness.dark,
        webContent: ColoredBox(
          color: FluxSwatches.white,
          child: Align(
            alignment: Alignment.bottomCenter,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
              child: const SizedBox(height: 36, width: double.infinity),
            ),
          ),
        ),
      );
      send(h, report(cover: false, background: [255, 255, 255, 1]));
      await tester.pumpAndSettle();
      final toolbar = tester.widget<BrowserToolbar>(
        find.byType(BrowserToolbar),
      );
      expect(
        AdaptiveSurfaceColors.brightnessOf(toolbar.background),
        Brightness.dark,
      );
      expect(viewport(tester).bottom, FluxSwatches.white);
      final original = page(tester, h);
      final bar = find.byType(BrowserBottomToolbar);
      expect(tester.getSize(bar).height, browserMobileBarHeight + 22);
      expect(original.bottom, tester.getTopLeft(bar).dy);
      await tester.tapAt(original.bottomCenter - const Offset(0, 4));
      expect(taps, 1);
      for (var i = 0; i < 2; i++) {
        await tester.tap(_display);
        await tester.pumpAndSettle();
        final scrim = find.byKey(const ValueKey('browser-address-scrim'));
        expect(
          tester.widget<ModalBarrier>(scrim).color,
          FluxTheme.of(tester.element(_address))
              .colorScheme
              .surfaceContainerLow,
        );
        expect(page(tester, h), original);
        expect(tester.testTextInput.isVisible, isTrue);
        await tester.tapAt(original.bottomCenter - const Offset(0, 4));
        await tester.pumpAndSettle();
        expect(_address, findsNothing);
        expect(taps, 1);
      }
      expect(h.platform.mounts, 1);
      await h.dispose(tester);
    });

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
      Future<List<int>> colors() =>
          h.colorsAt(tester, [inside, corner, padding]);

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
      expect(
        tester.widget<FluxTextField>(_address).focusNode!.hasFocus,
        isTrue,
      );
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
    final findFocus = tester.widget<FluxSearchBar>(input).focusNode!;
    for (final size in [
      const Size(1024, 768),
      const Size(320, 640),
      const Size(390, 844),
    ]) {
      tester.view.physicalSize = size;
      await tester.pump();
      final field = tester.widget<FluxSearchBar>(input);
      expect(field.focusNode, same(findFocus));
      expect(field.focusNode!.hasFocus, isTrue);
      expect(field.controller!.text, 'Flutter');
      expect(find.text('2/7'), findsOneWidget);
      expect(h.platform.mounts, 1);
    }
    await tester.tap(find.byTooltip('上一处'));
    await tester.tap(find.byTooltip('下一处'));
    expect(h.platform.findController!.directions, [false, true]);
    await tester.tap(
      find.descendant(of: input, matching: findAppIcon(AppIcons.cancelCircle)),
    );
    await tester.pumpAndSettle();
    expect(h.platform.findController!.clears, 1);
    expect(tester.widget<FluxSearchBar>(input).focusNode!.hasFocus, isTrue);
    expect(find.text('0/0'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(input, findsNothing);
    expect(h.platform.findController!.clears, 2);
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
        final editor = tester.state<EditableTextState>(
          find.byType(EditableText),
        );
        final first = editor.renderEditable.getLocalRectForCaret(
          const TextPosition(offset: 0),
        );
        expect(first.left, greaterThanOrEqualTo(-1), reason: '全选后保留网址开头');
        expect(tester.takeException(), isNull);
        if (layout.size.width >= 840) {
          final capsule = tester.getRect(
            find.byKey(const ValueKey('browser-address-capsule')),
          );
          final current = tester.getRect(
            find.byKey(const ValueKey('browser-current-page')),
          );
          expect(capsule.left, closeTo(current.left, .1));
          expect(capsule.right, lessThan(current.right));
          expect(
            tester
                .getRect(find.byKey(const ValueKey('browser-cancel-address')))
                .left,
            greaterThanOrEqualTo(capsule.right),
          );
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
        expect(
          tester.widget<FluxTextField>(_address).focusNode!.hasFocus,
          isTrue,
        );
        tester.view.viewInsets = const FakeViewPadding();
        await tester.tap(find.byKey(const ValueKey('browser-cancel-address')));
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
      await tester.tap(find.byTooltip('新建页面'));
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
      expect(
        tester.widget<FluxTextField>(_address).focusNode!.hasFocus,
        isTrue,
      );
      await tester.tap(find.byKey(const ValueKey('browser-cancel-address')));
      for (var step = 0; step < 9; step++) {
        await tester.pump(const Duration(milliseconds: 32));
        await captureDragFrame();
      }
      await tester.pumpAndSettle();
      await tester.tap(pages);
      await tester.pumpAndSettle();
      await h.capture(tester, '${brightness.name}-overview');
      final toggle = find.byKey(const ValueKey('browser-toggle-list'));
      await tester.tap(toggle);
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      await h.capture(tester, '${brightness.name}-layout-motion');
      await tester.pumpAndSettle();
      await h.capture(tester, '${brightness.name}-tab-list');
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      final closed = h.tabs.openInBackground(
        Uri.parse('https://dart.dev/'),
        title: 'Dart 语言指南',
      )!;
      h.tabs.closeBrowserPage(closed, remember: true);
      await tester.pumpAndSettle();
      final recent = find.byKey(const ValueKey('browser-recent-tabs'));
      await tester.tap(recent);
      await tester.pumpAndSettle();
      await h.capture(tester, '${brightness.name}-recent');
      await tester.tap(recent);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ObjectKey(h.tabs.browserPages.first)));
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
    final tablet = _Harness();
    await tablet.mount(
      tester,
      size: const Size(1024, 768),
      withToast: true,
      brightness: Brightness.dark,
    );
    tablet.tabs.openInBackground(
      Uri.parse('https://flutter.dev/'),
      title: 'Flutter 开发文档',
    );
    await tester.pumpAndSettle();
    await tablet.capture(tester, 'tablet-page');
    await tester.tap(_display);
    await tester.pumpAndSettle();
    await tablet.capture(tester, 'tablet-address');
    await tester.tap(find.byKey(const ValueKey('browser-cancel-address')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('browser-new-page')));
    await tester.pumpAndSettle();
    await tablet.capture(tester, 'tablet-start');
    await tester.tap(
      find.text(tablet.navigator.currentContext!.l10n.webview_viewAll),
    );
    await tester.pumpAndSettle();
    await tablet.capture(tester, 'tablet-history');
    await tablet.navigator.currentState!.maybePop();
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(430, 834);
    await tester.pumpAndSettle();
    await tablet.capture(tester, 'tablet-split');
    await tester.tap(
      find.text(tablet.navigator.currentContext!.l10n.webview_viewAll),
    );
    await tester.pumpAndSettle();
    await tablet.capture(tester, 'mobile-history');
    await tablet.dispose(tester);

    final desktop = _Harness();
    desktop.platform.controller.title = '让浏览更轻松';
    final previousShadows = debugDisableShadows;
    try {
      debugDisableShadows = false;
      await desktop.mount(tester, size: const Size(1200, 800), desktop: true);
      desktop.tabs.openInBackground(
        Uri.parse('https://dart.dev/'),
        title: 'Dart 语言指南',
      );
      desktop.tabs.openInBackground(
        Uri.parse('https://flutter.dev/'),
        title: 'Flutter 开发文档',
      );
      await tester.pumpAndSettle();
      await desktop.capture(tester, 'desktop-tabs');
      final active = desktop.tabs.lastBrowserPage!;
      desktop.tabs.moveBrowserPage(active, desktop.tabs.browserPages[1]);
      await tester.pumpAndSettle();
      await desktop.capture(tester, 'desktop-tabs-middle');
      desktop.tabs.moveBrowserPage(active, desktop.tabs.browserPages.first);
      await tester.pumpAndSettle();
      final orientation = find.byKey(const ValueKey('browser-tab-orientation'));
      await tester.tap(orientation);
      await tester.pumpAndSettle();
      await desktop.capture(tester, 'desktop-sidebar');
      await tester.tap(orientation);
      await tester.pumpAndSettle();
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
      final hover = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await hover.addPointer(
        location: tester.getCenter(
          find.byKey(ObjectKey(desktop.tabs.lastBrowserPage!)),
        ),
      );
      await tester.pump(const Duration(milliseconds: 125));
      await desktop.capture(tester, 'desktop-hover-active');
      await hover.moveTo(tester.getCenter(find.byKey(ObjectKey(active))));
      await tester.pump(const Duration(milliseconds: 125));
      await desktop.capture(tester, 'desktop-hover-inactive');
      await hover.removePointer();
    } finally {
      debugDisableShadows = previousShadows;
    }
    expect(tester.takeException(), isNull);
    await desktop.dispose(tester);
    final crowded = _Harness();
    crowded.platform.controller.title = '让浏览更轻松';
    await crowded.mount(
      tester,
      desktop: true,
      size: const Size(960, 680),
      brightness: Brightness.dark,
    );
    final pinned = crowded.tabs.lastBrowserPage!;
    crowded.tabs.togglePinned(pinned);
    for (final (index, title) in [
      '组件设计',
      '无障碍设置',
      'Dart 语言指南',
      '手势识别',
      'Flutter 布局',
      '动画控制',
      '页面导航',
      '主题与配色',
      '输入法与键盘',
    ].indexed) {
      crowded.tabs.openInBackground(
        Uri.parse('https://example.org/$index'),
        title: title,
      );
    }
    await tester.pumpAndSettle();
    await crowded.capture(tester, 'desktop-tabs-pinned');
    crowded.tabs.togglePinned(pinned);
    crowded.tabs.moveBrowserPage(pinned, crowded.tabs.browserPages.last);
    await tester.pumpAndSettle();
    await crowded.capture(tester, 'desktop-tabs-last');
    await crowded.dispose(tester);
    final contrast = _Harness();
    final light = FluxThemeData.standard(
      fontFamily: 'MiSans',
      colorScheme: buildSeedPalette(
        seedColor: const Color(0xff326b52),
        brightness: Brightness.light,
      ),
    );
    tester.view.padding = const FakeViewPadding(top: 40, bottom: 20);
    tester.view.viewPadding = const FakeViewPadding(top: 40, bottom: 20);
    final footer = ValueNotifier(false);
    addTearDown(footer.dispose);
    var nextTapped = false;
    await contrast.mount(
      tester,
      brightness: Brightness.dark,
      webContent: FluxTheme(
        data: light,
        child: DefaultTextStyle(
          style: light.text.body,
          child: ValueListenableBuilder<bool>(
            valueListenable: footer,
            child: const _PreviewArticle(),
            builder: (_, visible, article) => ColoredBox(
              color: light.colorScheme.surface,
              child: Column(
                children: [
                  Expanded(child: article!),
                  if (visible) ...[
                    const FluxDivider(height: 1),
                    Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 22,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          const Expanded(child: Text('第 1 篇，共 4 篇')),
                          FluxButton(
                            onPressed: () => nextTapped = true,
                            child: const Text('下一篇'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
    contrast.platform.controller.handlers[BrowserSafeAreaProbe.handlerName]!([
      {
        'cover': false,
        'env': [0, 0, 0, 0],
        'background': [
          for (final channel in [
            light.colorScheme.surface.r,
            light.colorScheme.surface.g,
            light.colorScheme.surface.b,
          ])
            (channel * 255).round(),
          1,
        ],
        'canvas': [250, 250, 250, 1],
      },
    ]);
    await tester.pumpAndSettle();
    await contrast.capture(tester, 'dark-light-site');
    footer.value = true;
    await tester.pumpAndSettle();
    await contrast.capture(tester, 'web-fixed-footer');
    await tester.tap(find.text('下一篇'));
    await tester.pumpAndSettle();
    expect(nextTapped, isTrue);
    await tester.tap(_display);
    await tester.pumpAndSettle();
    tester.view.viewInsets = const FakeViewPadding(bottom: 304);
    await tester.pumpAndSettle();
    await contrast.capture(tester, 'dark-light-address');
    await tester.enterText(_address, '');
    await tester.pumpAndSettle();
    await contrast.capture(tester, 'dark-light-cleared');
    await contrast.dispose(tester);
    tester.view.viewInsets = const FakeViewPadding();
    tester.view.padding = const FakeViewPadding();
    tester.view.viewPadding = const FakeViewPadding();
    final narrow = _Harness();
    narrow.platform.controller.title = '让浏览更轻松';
    await narrow.mount(tester, size: const Size(320, 640), textScale: 1.6);
    await tester.tap(_display);
    await tester.pumpAndSettle();
    await narrow.capture(tester, 'narrow-address');
    await tester.tap(find.byKey(const ValueKey('browser-cancel-address')));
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
