import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show GestureSettings;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:positioned_sliver_list/positioned_sliver_list.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/app_logger.dart';
import 'package:fluxdo/services/dynamic_content_suspension_service.dart';
import 'package:fluxdo/services/eruda_settings_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';
import 'package:fluxdo/services/network/cookie/cookie_store_observer.dart';
import 'package:fluxdo/services/network/cookie/raw_cookie_writer.dart';
import 'package:fluxdo/services/network/cookie/session_cookie_sentinel.dart';
import 'package:fluxdo/services/network/cookie/webview_cookie_priming.dart';
import 'package:fluxdo/services/webview_settings.dart';
import 'package:fluxdo/widgets/common/positioned_stream_list.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/iframe_builder.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/reddit_embed.dart';

import '../support/browser_test_platform.dart';
import '../support/cookie_sync_fakes.dart';
import '../support/webview_test_resources.dart';

void main() {
  late BrowserTestPlatform platform;
  late MemoryWriter writer;
  final sentinel = SessionCookieSentinel.instance;
  final priming = WebViewCookiePriming.instance;
  setUp(() async {
    platform = BrowserTestPlatform();
    final previous = WebViewPlatform.instance;
    WebViewPlatform.instance = platform;
    addTearDown(() => WebViewPlatform.instance = previous);
    await prepareTestWebViewResources();
    writer = MemoryWriter();
    final jar = MemoryJar();
    sentinel.resetForTest();
    priming.resetForTest();
    sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
    priming.replaceDependenciesForTest(
      jar: jar,
      writer: writer,
      sentinel: sentinel,
    );
  });
  tearDown(() async {
    await sentinel.drain();
    priming.resetForTest();
    sentinel.resetForTest();
    CookieStoreObserver.instance.resetForTest();
    sentinel.replaceDependenciesForTest(
      jar: CookieJarService(),
      writer: RawCookieWriter.instance,
    );
    priming.replaceDependenciesForTest(
      jar: CookieJarService(),
      writer: RawCookieWriter.instance,
    );
  });

  Future<void> activateIfNeeded(WidgetTester tester) async {
    if (!Platform.isWindows) return;
    expect(find.byType(WebView), findsNothing);
    await tester.tap(
      find.descendant(
        of: find.byType(IframeWidget),
        matching: find.byType(FluxPressable),
      ),
    );
    await tester.pump();
  }

  Future<WebView> mount(WidgetTester tester, String url) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          home: FluxScaffold(
            body: IframeWidget(attributes: IframeAttributes(src: url)),
          ),
        ),
      ),
    );
    await activateIfNeeded(tester);
    return tester.widget<WebView>(find.byType(WebView));
  }

  testWidgets('只有独立合成的内嵌网页需要避让悬浮栏', (tester) async {
    await mount(tester, 'https://example.test/embed');
    final clip = find.ancestor(
      of: find.byType(WebView),
      matching: find.byType(FluxPlatformViewClip),
    );
    expect(clip, WebView.usesTexture ? findsNothing : findsOneWidget);
    if (!WebView.usesTexture) {
      expect(
        find.descendant(of: clip, matching: find.byType(ClipRSuperellipse)),
        findsOneWidget,
      );
    }
    expect(platform.mounts, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.all());

  testWidgets('楼层补画经过顶栏时，嵌入网页只在栏下响应且不会重新挂载', (tester) async {
    const url = 'https://example.test/embed';
    platform.content = const Listener(behavior: HitTestBehavior.opaque);
    final scroll = ScrollController();
    final list = ListController();
    addTearDown(scroll.dispose);
    addTearDown(list.dispose);
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          home: FluxScaffold(
            appBar: const PreferredSize(
              preferredSize: Size.fromHeight(56),
              child: SizedBox(height: 56),
            ),
            body: PositionedStreamList(
              scrollController: scroll,
              listController: list,
              positionKey: 1,
              initialIndex: 0,
              leadingPaintExtent: 56,
              cacheExtent: 300,
              paintItemBackgrounds: true,
              itemKeys: const ['media', 'post'],
              itemBuilder: (_, index) => index == 0
                  ? IframeWidget(
                      attributes: IframeAttributes(src: url, height: 260),
                    )
                  : const SizedBox(height: 1000),
            ),
          ),
        ),
      ),
    );
    await activateIfNeeded(tester);
    platform.view!.params.onWebViewCreated!(platform.controller);
    platform.view!.params.onLoadStop!(platform.controller, Uri.parse(url));
    await tester.pump();
    final media = find.byType(FluxPlatformViewClip);
    final box = tester.renderObject<RenderBox>(media);
    final rect = tester.getRect(media);
    final top = tester.getTopLeft(find.byType(PositionedStreamList)).dy;
    bool hits(double y) => box.hitTest(
      BoxHitTestResult(),
      position: box.globalToLocal(Offset(rect.center.dx, y)),
    );
    for (final offset in [36.0, 145.0, 18.0]) {
      scroll.jumpTo(offset);
      await tester.pump();
      expect(tester.getTopLeft(media).dy, lessThan(top - 1));
      expect(hits(top - 1), isFalse);
      expect(hits(top + 1), isTrue);
      expect(tester.getSize(media), rect.size);
      expect(platform.mounts, 1);
    }
    await tester.pumpWidget(const SizedBox.shrink());
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  test('所有嵌入共用同一策略，尺寸协议独立于来源和兼容脚本', () async {
    WebViewSettings.resetPolyfillForTesting();
    var queries = 0;
    WebViewSettings.debugWebViewVersionReader = () async {
      queries++;
      return null;
    };
    await WebViewSettings.preloadScripts();
    for (final url in [
      '/embedded',
      'https://sub.linux.do/embedded',
      'https://video.example.test/player',
      '//other.example.test/card',
      'https://linux.do.example.test/embed',
      'https://embed.reddit.com/r/example/?embed=true',
    ]) {
      final config = IframeWebViewConfig(IframeAttributes(src: url));
      expect(config.initialUserScripts, isNull, reason: url);
    }
    final card = IframeWebViewConfig(
      IframeAttributes(
        src: 'https://embed.reddit.com/r/example/?embed=true',
        classes: const {'reddit-onebox'},
      ),
    );
    expect(card.initialUserScripts!.single, same(RedditEmbed.resizeScript));
    expect(queries, 0);
  });

  test('启用调试或缓存了旧版论坛脚本均不会给嵌入追加兼容包', () async {
    final eruda = ErudaSettingsService.instance.notifier;
    final previousEruda = eruda.value;
    final previousVerbose = AppLogger.verboseNotifier.value;
    addTearDown(() {
      eruda.value = previousEruda;
      AppLogger.setVerbose(previousVerbose);
    });
    WebViewSettings.debugWebViewVersionReader = () async => null;
    AppLogger.setVerbose(true);
    await WebViewSettings.preloadScripts(discourse: true);
    expect(WebViewSettings.initialScripts(discourse: true), hasLength(3));
    for (final url in ['/embedded', 'https://video.example.test/player']) {
      final config = IframeWebViewConfig(IframeAttributes(src: url));
      expect(
        config.initialUserScripts!.single.source,
        'assets/polyfill/error-reporter.js',
      );
    }
    AppLogger.setVerbose(false);
    eruda.value = true;
    await WebViewSettings.preloadScripts();
    final card = IframeWebViewConfig(
      IframeAttributes(
        src: 'https://embed.reddit.com/r/example/?embed=true',
        classes: const {'reddit-onebox'},
      ),
    );
    expect(card.initialUserScripts!.map((s) => s.source), [
      'assets/polyfill/eruda.js',
      RedditEmbed.resizeScript.source,
    ]);
    expect(card.initialUserScripts!.last, same(RedditEmbed.resizeScript));
  });

  testWidgets('本站 iframe 在 Cookie 就绪后才导航', (tester) async {
    final release = writer.holdRead = Completer<void>();
    final view = await mount(tester, '$origin/embedded');
    expect(view.config.initialUrlRequest, isNull);
    view.config.onWebViewCreated!(platform.controller);
    await tester.pump();
    expect(platform.controller.loads, 0);
    release.complete();
    await tester.pump();
    expect(platform.controller.loadRequests, ['$origin/embedded']);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('同步失败显示加载错误并阻止本站 iframe 导航', (tester) async {
    writer.acceptWrites = false;
    final view = await mount(tester, '$origin/embedded');
    view.config.onWebViewCreated!(platform.controller);
    await tester.pump();
    expect(platform.controller.loads, 0);
    expect(find.text(S.current.common_loadFailed), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('第三方 iframe 使用自身的初始导航', (tester) async {
    final view = await mount(tester, 'https://example.test/embed');
    expect(
      view.config.initialUrlRequest?.url.toString(),
      'https://example.test/embed',
    );
    view.config.onWebViewCreated!(platform.controller);
    await tester.pump();
    expect(writer.reads, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Reddit 卡片按实际高度布局，拒绝跨页回调且调整尺寸不重建浏览器', (tester) async {
    const origin = 'https://embed.reddit.com';
    const first = '$origin/r/example/comments/abc/post/?embed=true';
    const second = '$origin/r/example/comments/def/post/?embed=true';
    final url = ValueNotifier(first);
    addTearDown(url.dispose);
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          home: FluxScaffold(
            body: SingleChildScrollView(
              child: SizedBox(
                width: 360,
                child: ValueListenableBuilder(
                  valueListenable: url,
                  builder: (_, src, _) => IframeWidget(
                    attributes: IframeAttributes(
                      src: src,
                      classes: const {'reddit-onebox'},
                      width: 640,
                      height: 500,
                      allowFullscreen: true,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await activateIfNeeded(tester);
    final web = find.byType(WebView);
    final view = platform.view!;
    expect(tester.getSize(web), const Size(360, 500));
    expect(view.params.initialUrlRequest!.url.toString(), first);
    expect(view.params.initialSettings.iframeAllowFullscreen, isTrue);
    view.params.onWebViewCreated!(platform.controller);
    final handler =
        platform.controller.handlers[RedditEmbed.handler]!
            as JavaScriptFrameHandler;
    void report(num value, {bool main = true, String source = origin}) {
      handler(
        JavaScriptHandlerFunctionData(
          isMainFrame: main,
          origin: Uri.parse(source),
          requestUrl: Uri.parse(first),
          args: [value],
        ),
      );
    }

    // 加载期间即使某个中间值持续了较长时间，也不能改动占位或覆盖缓存。
    report(450);
    await tester.pump(const Duration(milliseconds: 250));
    expect(tester.getSize(web).height, 500);
    expect(RedditEmbed.cachedHeight(first, 360), isNull);
    view.params.onLoadStop!(platform.controller, Uri.parse(first));
    // 加载结束时更新 viewport，旧尺寸即使稳定过也不应抢先上屏。
    await tester.pump(const Duration(milliseconds: 44));
    expect(tester.getSize(web).height, 500);
    report(400);
    await tester.pump(const Duration(milliseconds: 33));
    report(500);
    await tester.pump(const Duration(milliseconds: 180));
    expect(tester.getSize(web).height, 500);
    expect(RedditEmbed.cachedHeight(first, 360), isNull);

    // 已显示后连续几帧的缩小和恢复也应合并，最后回到原高时撤销待提交值。
    report(450);
    await tester.pump(const Duration(milliseconds: 44));
    expect(tester.getSize(web).height, 500);
    report(400);
    await tester.pump(const Duration(milliseconds: 33));
    expect(tester.getSize(web).height, 500);
    report(500);
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.getSize(web).height, 500);

    // 只在加载期间报过一次最终高度，加载结束后仍能采用它。
    view.params.onLoadStart!(platform.controller, Uri.parse(first));
    report(418.2);
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.getSize(web).height, 500);
    view.params.onLoadStop!(platform.controller, Uri.parse(first));
    await tester.pump(const Duration(milliseconds: 150));
    await tester.pump();
    expect(tester.getSize(web), const Size(360, 419));
    expect(RedditEmbed.cachedHeight(first, 360), 419);
    report(300, main: false);
    report(300, source: 'https://example.test');
    report(-1);
    report(double.nan);
    report(100000);
    await tester.pump();
    expect(tester.getSize(web).height, 419);
    report(555);
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.getSize(web).height, 555);
    expect(platform.view, same(view));
    expect(platform.mounts, 1);

    report(680);
    url.value = second;
    await tester.pump();
    report(900);
    await tester.pump(const Duration(milliseconds: 200));
    expect(tester.getSize(web).height, 500);
    url.value = first;
    await tester.pump();
    expect(tester.getSize(web).height, 555);
    expect(RedditEmbed.cachedHeight(first, 480), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    report(900);
  });

  testWidgets('上一楼只露出操作栏时，屏幕上方的 Reddit 卡片缩小再恢复不推移下一楼', (tester) async {
    const origin = 'https://embed.reddit.com';
    const url = '$origin/r/example/comments/previous/post/?embed=true';
    final scroll = ScrollController();
    final list = ListController();
    addTearDown(scroll.dispose);
    addTearDown(list.dispose);
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          home: FluxScaffold(
            body: PositionedStreamList(
              scrollController: scroll,
              listController: list,
              positionKey: 1,
              initialIndex: 0,
              cacheExtent: 300,
              paintItemBackgrounds: true,
              itemKeys: const ['previous', 'current', 'next'],
              itemBuilder: (_, index) {
                if (index != 0) {
                  return SizedBox(height: 700, child: Text('post-$index'));
                }
                return Column(
                  children: [
                    const SizedBox(height: 80),
                    IframeWidget(
                      attributes: IframeAttributes(
                        src: url,
                        classes: const {'reddit-onebox'},
                        height: 500,
                      ),
                    ),
                    const SizedBox(height: 100),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await activateIfNeeded(tester);
    platform.view!.params.onWebViewCreated!(platform.controller);
    platform.view!.params.onLoadStop!(platform.controller, Uri.parse(url));
    final handler =
        platform.controller.handlers[RedditEmbed.handler]!
            as JavaScriptFrameHandler;
    void report(int height) {
      handler(
        JavaScriptHandlerFunctionData(
          isMainFrame: true,
          origin: Uri.parse(origin),
          requestUrl: Uri.parse(url),
          args: [height],
        ),
      );
    }

    double currentTop() => tester.getTopLeft(find.text('post-1')).dy;
    unawaited(list.jumpToIndex(1, offset: 60));
    await tester.pump();
    expect(currentTop(), 60);
    report(460);
    await tester.pump(const Duration(milliseconds: 150));
    expect(currentTop(), 60);
    expect(tester.getSize(find.byType(WebView)).height, 460);
    report(500);
    await tester.pump(const Duration(milliseconds: 150));
    expect(currentTop(), 60);

    // 高度上报和手指移动发生在同一帧时，只保留手指的位移。
    final gesture = await tester.startGesture(const Offset(200, 300));
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    final beforeDrag = currentTop();
    report(460);
    await gesture.moveBy(const Offset(0, 10));
    await tester.pump(const Duration(milliseconds: 150));
    expect(tester.getSize(find.byType(WebView)).height, 500);
    expect(currentTop(), moreOrLessEquals(beforeDrag + 10));
    await gesture.moveBy(const Offset(0, 8));
    await tester.pump();
    expect(currentTop(), moreOrLessEquals(beforeDrag + 18));
    await gesture.cancel();
    await tester.pump();
    await tester.pump();
    expect(tester.getSize(find.byType(WebView)).height, 460);
    expect(currentTop(), moreOrLessEquals(beforeDrag + 18));

    // 显式跳楼有优先权。
    unawaited(list.jumpToIndex(1, offset: 200));
    report(500);
    await tester.pump(const Duration(milliseconds: 150));
    expect(currentTop(), 200);

    // 卡片本身可见时，保持其顶部不动，后续内容自然跟随。
    report(460);
    await tester.pump(const Duration(milliseconds: 150));
    expect(currentTop(), 160);
    expect(platform.mounts, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('加载状态变化和父级重建复用同一 WebView，换地址时重新导航', (tester) async {
    const first = 'https://example.test/first';
    const second = 'https://example.test/second';
    final url = ValueNotifier(first);
    addTearDown(url.dispose);
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          home: FluxScaffold(
            body: ValueListenableBuilder(
              valueListenable: url,
              builder: (_, src, _) =>
                  IframeWidget(attributes: IframeAttributes(src: src)),
            ),
          ),
        ),
      ),
    );
    await activateIfNeeded(tester);
    final view = platform.view!;
    final controller = platform.controller;
    view.params.onLoadStart!(controller, null);
    await tester.pump();
    expect(platform.view, same(view));
    view.params.onLoadStop!(controller, null);
    await tester.pump();
    expect(platform.view, same(view));
    tester
        .element(find.byType(ValueListenableBuilder<String>))
        .markNeedsBuild();
    await tester.pump();
    expect(platform.view, same(view));
    expect(platform.mounts, 1);
    expect(platform.unmounts, 0);

    url.value = second;
    await tester.pump();
    expect(platform.view, isNot(same(view)));
    expect(platform.view!.params.initialUrlRequest!.url.toString(), second);
    expect(platform.unmounts, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(platform.unmounts, 2);
  });

  testWidgets('Windows 挂起后重新展开不会复用已释放的 WebView', (tester) async {
    final first = await mount(tester, 'https://example.test/embed');
    final lease = DynamicContentSuspensionService.instance.acquire(
      reason: '测试挂起',
    );
    addTearDown(lease.release);
    await tester.pump();
    expect(platform.unmounts, 1);
    lease.release();
    await activateIfNeeded(tester);
    expect(platform.view!.params, isNot(same(first.config)));
    expect(platform.mounts, 2);
    await tester.pumpWidget(const SizedBox.shrink());
  }, skip: !Platform.isWindows);

  testWidgets('设备阈值更新后 iframe 横拖实时交给网页，竖拖仍滚动帖子', (tester) async {
    final pages = PageController();
    final posts = ScrollController();
    addTearDown(pages.dispose);
    addTearDown(posts.dispose);
    final input = _IframeInput();
    platform.content = Builder(
      builder: (_) => PlatformViewSurface(
        controller: input,
        hitTestBehavior: PlatformViewHitTestBehavior.opaque,
        gestureRecognizers: platform.view!.params.gestureRecognizers!,
      ),
    );
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          home: FluxScaffold(
            body: DirectionalPageView(
              controller: pages,
              children: [
                ListView(
                  controller: posts,
                  children: [
                    IframeWidget(
                      attributes: IframeAttributes(
                        src: 'https://example.test/embed',
                      ),
                    ),
                    const SizedBox(height: 1600),
                  ],
                ),
                const SizedBox.expand(),
              ],
            ),
          ),
        ),
      ),
    );
    await activateIfNeeded(tester);
    final surface = find.byType(PlatformViewSurface);
    platform.view!.params.onLoadStop!(platform.controller, null);
    await tester.pump();
    if (Platform.isMacOS) {
      await tester.tap(find.byType(IframeWidget));
      await tester.pump();
    }
    tester.view.gestureSettings = GestureSettings(
      physicalTouchSlop: 8 * tester.view.devicePixelRatio,
    );
    addTearDown(tester.view.resetGestureSettings);
    await tester.pump();
    final start = tester.getCenter(surface);
    final horizontal = await tester.startGesture(start);
    await horizontal.moveBy(const Offset(-5, 0));
    await horizontal.moveBy(const Offset(-6, 0));
    await horizontal.moveBy(const Offset(-40, 0));
    await tester.pump();
    expect(input.events.whereType<PointerMoveEvent>(), isNotEmpty);
    expect(pages.page, 0);
    await horizontal.up();
    await tester.pumpAndSettle();
    expect(input.events.last, isA<PointerUpEvent>());
    input.events.clear();
    final vertical = await tester.startGesture(start);
    await vertical.moveBy(const Offset(0, -11));
    await vertical.moveBy(const Offset(0, -60));
    await vertical.up();
    await tester.pumpAndSettle();
    expect(posts.offset, greaterThan(0));
    expect(input.events, isEmpty);
    expect(pages.page, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _IframeInput extends PlatformViewController {
  final events = <PointerEvent>[];
  @override
  int get viewId => 1;
  @override
  Future<void> dispatchPointerEvent(PointerEvent event) async =>
      events.add(event);
  @override
  Future<void> dispose() async {}
  @override
  Future<void> clearFocus() async {}
}
