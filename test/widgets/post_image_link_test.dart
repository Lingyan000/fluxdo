import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/dio_http_client.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/svg_image_cookies.dart';
import 'package:fluxdo/services/svg_resvg_service.dart';
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/widgets/common/image_lift_menu.dart';
import 'package:fluxdo/widgets/content/animated_svg_view.dart';
import 'package:fluxdo/widgets/content/svg_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:jovial_svg/jovial_svg.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visibility_detector/visibility_detector.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../support/url_launcher_test_platform.dart';
import '../helpers/app_icon_finder.dart';

class _Images implements HttpClientAdapter {
  Completer<void>? gate;
  int requests = 0;
  bool fail = false;
  bool animated = false;
  bool filtered = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    await gate?.future;
    final defs = filtered
        ? '<defs><filter id="b"><feGaussianBlur stdDeviation="1"/></filter></defs>'
        : '';
    final filterAttr = filtered ? ' filter="url(#b)"' : '';
    return ResponseBody.fromBytes(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'width="80" height="60" viewBox="0 0 80 60">'
        '<title>${options.path}</title>$defs'
        '<rect width="80" height="60" fill="red"$filterAttr>'
        '${animated ? '<animate attributeName="opacity" values="1;.5;1" dur="2s" repeatCount="indefinite"/>' : ''}'
        '</rect></svg>',
      ),
      fail ? 404 : 200,
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late _Images adapter;
  late SharedPreferences prefs;

  setUpAll(() async {
    await LogWriter.resetForTesting();
    directory = await Directory.systemTemp.createTemp('fluxdo-image-link-');
  });

  setUp(() async {
    SvgImageCookies.configureForTesting((_) async => []);
    adapter = _Images();
    final dio = Dio()..httpClientAdapter = adapter;
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(dio, dio),
    );
    SharedPreferences.setMockInitialValues({'pref_dialog_blur': false});
    prefs = await SharedPreferences.getInstance();
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
  });

  tearDown(() async {
    final gate = adapter.gate;
    if (gate != null && !gate.isCompleted) gate.complete();
    SvgResvgService.debugReset();
    await BlobImageCache.configureForTesting();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
  });

  tearDownAll(() async {
    await LogWriter.resetForTesting();
    expect(directory.parent.path, Directory.systemTemp.path);
    await directory.delete(recursive: true);
  });

  Future<void> pump(
    WidgetTester tester,
    FluxdoRenderCallbacks callbacks,
    String html,
  ) => tester.pumpWidget(
    ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: TranslationProvider(
        child: MaterialApp(
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: const [Locale('zh', 'CN'), Locale('en')],
          home: Scaffold(
            body: SizedBox(
              width: 240,
              child: callbacks.render(cookedHtml: html),
            ),
          ),
        ),
      ),
    ),
  );

  Future<void> waitFor(WidgetTester tester, Finder finder) async {
    for (var i = 0; i < 100 && finder.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(finder, findsOneWidget);
  }

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
    var completed = false;
    unawaited(
      BlobImageCache.configureForTesting().then((_) => completed = true),
    );
    // 尺寸备忘由前面的 3 秒 pump 触发写盘；给打开、写入、关闭的 IO 回调各留帧。
    for (var i = 0; i < 100 && (!completed || i < 5); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(completed, isTrue);
  }

  Finder scalableImage() =>
      find.byWidgetPredicate((widget) => widget is ScalableImageWidget);

  testWidgets('上传短链图片加载中和确认失效后都保留外层链接', (tester) async {
    final requests = <(RequestOptions, RequestInterceptorHandler)>[];
    final interceptor = InterceptorsWrapper(
      onRequest: (options, handler) => requests.add((options, handler)),
    );
    DiscourseService().dio.interceptors.insert(0, interceptor);
    addTearDown(() => DiscourseService().dio.interceptors.remove(interceptor));
    final opened = <int>[];
    final callbacks = FluxdoRenderCallbacks.generic(
      heroTagNamespace: 'missing-upload',
      onInternalLinkTap: (id, _, _) => opened.add(id),
    );
    await pump(
      tester,
      callbacks,
      '<p><a href="/t/topic/789"><img src="upload://missingLinkCard.png" '
      'width="80" height="60"></a></p>',
    );
    final placeholder = find.byType(CircularProgressIndicator);
    await tester.tapAt(tester.getCenter(placeholder) + const Offset(30, 20));
    expect(opened, [789]);
    await tester.pump(const Duration(milliseconds: 60));
    expect(requests, hasLength(1));
    final (options, handler) = requests.single;
    expect(options.path, '/uploads/lookup-urls');
    handler.resolve(Response(requestOptions: options, data: <dynamic>[]));
    await tester.pumpAndSettle();
    final broken = findAppIcon(AppIcons.imageBroken);
    expect(broken, findsOneWidget);
    await tester.tapAt(tester.getCenter(broken) + const Offset(30, 20));
    expect(opened, [789, 789]);
    expect(find.byType(ImageViewerPage), findsNothing);
    await finish(tester);
  });

  for (final container in ['p', 'figure', 'grid', 'carousel']) {
    testWidgets('$container 的 SVG 链接在加载中、加载后和失败时均可点击', (tester) async {
      adapter.gate = Completer<void>();
      final opened = <int>[];
      final callbacks = FluxdoRenderCallbacks.generic(
        heroTagNamespace: container,
        onInternalLinkTap: (id, _, _) => opened.add(id),
      );
      final open = switch (container) {
        'grid' => '<div class="d-image-grid">',
        'carousel' => '<div class="d-image-grid" data-mode="carousel">',
        _ => '<$container>',
      };
      final close = container == 'grid' || container == 'carousel'
          ? '</div>'
          : '</$container>';
      String html(String suffix) =>
          '$open<a href="/t/topic/123">'
          '<picture><source srcset="https://images.test/$container-$suffix.svg 1x">'
          '<img width="80" height="60"></picture></a>$close';
      await pump(tester, callbacks, html('success'));
      final source = find.byType(ImageLiftSource).first;
      // 点击边缘，验证占位内容之外的整个图片盒子也可命中。
      await tester.tapAt(tester.getTopLeft(source) + const Offset(3, 3));
      expect(opened, [123]);
      adapter.gate!.complete();
      await waitFor(tester, scalableImage());
      await tester.tapAt(
        tester.getCenter(source),
        kind: PointerDeviceKind.mouse,
      );
      expect(opened, [123, 123]);

      adapter.fail = true;
      await pump(tester, callbacks, html('failure'));
      await waitFor(tester, findAppIcon(AppIcons.imageBroken));
      await tester.tapAt(tester.getTopLeft(source) + const Offset(3, 3));
      expect(opened, [123, 123, 123]);
      expect(find.byType(ImageViewerPage), findsNothing);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });
  }

  testWidgets('动画 SVG 无常驻悬浮角标，主体打开链接，控制注册表可暂停/恢复且不触发链接（含无扩展名）', (
    tester,
  ) async {
    for (final suffix in ['.svg', '']) {
      adapter.animated = true;
      final url =
          'https://images.test/animated${suffix.isEmpty ? '-badge' : suffix}';
      final opened = <int>[];
      final callbacks = FluxdoRenderCallbacks.generic(
        heroTagNamespace: 'animated',
        onInternalLinkTap: (id, _, _) => opened.add(id),
      );
      await tester.runAsync(
        () => BlobImageCache.fetch(BlobImageCache.contentBucket, url),
      );
      await pump(
        tester,
        callbacks,
        '<p><a href="/t/topic/456"><img src="$url" width="80" height="60"></a></p>',
      );
      await waitFor(tester, find.byType(AnimatedSvgView));
      // 等待原位自动播放就绪。
      for (
        var i = 0;
        i < 120 && AnimatedSvgPlaybackRegistry.lookup(url) == null;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      final control = AnimatedSvgPlaybackRegistry.lookup(url);
      expect(control, isNotNull);
      expect(findAppIcon(AppIcons.play), findsNothing);
      expect(findAppIcon(AppIcons.pause), findsNothing);

      // 主体点击仍打开外层链接。
      await tester.tapAt(
        tester.getTopLeft(find.byType(AnimatedSvgView)) + const Offset(3, 3),
      );
      expect(opened, [456]);

      // 通过菜单关联的注册表句柄可暂停/恢复，不误触外层链接。
      final wasPlaying = control!.isPlaying;
      control.toggle();
      await tester.pump();
      expect(
        AnimatedSvgPlaybackRegistry.lookup(url)?.isPlaying,
        !wasPlaying,
      );
      expect(opened, [456], reason: '控制动画不触发外层链接');
      expect(find.byType(ImageViewerPage), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
    await finish(tester);
  });

  testWidgets('高清屏从位图和内嵌 SVG 混合的 srcset 选中 SVG，不请求备用图', (tester) async {
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.resetDevicePixelRatio);
    const svg =
        '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60">'
        '<rect width="80" height="60" fill="red"/></svg>';
    final uri = 'data:image/svg+xml;base64,${base64Encode(utf8.encode(svg))}';
    const fallback = 'https://images.test/placeholder.png';
    await pump(
      tester,
      FluxdoRenderCallbacks.generic(heroTagNamespace: 'inline-svg-srcset'),
      '<p><img src="$fallback" srcset="$fallback 1x, $uri 2x" '
      'width="80" height="60"></p>',
    );
    await waitFor(tester, scalableImage());
    expect(
      tester.widget<DiscourseSvgView>(find.byType(DiscourseSvgView)).url,
      uri,
    );
    expect(adapter.requests, 0);
    await finish(tester);
  });

  testWidgets('帖子正文无外链的静态 SVG 图片点击直接打开大图查看器', (tester) async {
    adapter.animated = false;
    adapter.filtered = false;
    final callbacks = FluxdoRenderCallbacks.generic(
      heroTagNamespace: 'plain-svg-viewer',
    );
    await pump(
      tester,
      callbacks,
      '<p><img src="https://images.test/plain-diagram.svg" width="80" height="60"></p>',
    );
    await waitFor(tester, scalableImage());
    await tester.tap(find.byType(ImageLiftSource));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('帖子正文无外链的复杂静态 SVG（走 resvg）点击直接打开大图查看器', (
    tester,
  ) async {
    adapter.animated = false;
    adapter.filtered = true;
    final callbacks = FluxdoRenderCallbacks.generic(
      heroTagNamespace: 'complex-resvg-viewer',
    );
    await pump(
      tester,
      callbacks,
      '<p><img src="https://images.test/complex-diagram.svg" width="80" height="60"></p>',
    );
    await waitFor(tester, find.byType(StaticSvgView));
    await waitFor(
      tester,
      find.descendant(
        of: find.byType(StaticSvgView),
        matching: find.byType(RawImage),
      ),
    );
    await tester.tap(find.byType(ImageLiftSource));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('帖子正文无外链的动画 SVG 点击直接打开大图查看器', (tester) async {
    adapter.animated = true;
    adapter.filtered = false;
    final callbacks = FluxdoRenderCallbacks.generic(
      heroTagNamespace: 'plain-animated-svg-viewer',
    );
    await pump(
      tester,
      callbacks,
      '<p><img src="https://images.test/plain-animated.svg" width="80" height="60"></p>',
    );
    await waitFor(tester, find.byType(AnimatedSvgView));
    await tester.tap(find.byType(ImageLiftSource));
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 80));
    }
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });

  testWidgets('红包网格保留编码 URL 并通过原有外链确认打开系统浏览器', (tester) async {
    const target = 'https://hb.lafi.sh/%F0%9F%A7%A7/%F0%9F%A5%AC';
    final launcher = TestUrlLauncher();
    final previous = UrlLauncherPlatform.instance;
    UrlLauncherPlatform.instance = launcher;
    addTearDown(() => UrlLauncherPlatform.instance = previous);
    final callbacks = FluxdoRenderCallbacks.generic(
      heroTagNamespace: 'red-packet',
    );
    await pump(
      tester,
      callbacks,
      '<div class="d-image-grid"><a href="$target"><picture>'
      '<source srcset="https://images.test/red-packet.svg 1x">'
      '<img width="80" height="60"></picture></a></div>',
    );
    await waitFor(tester, scalableImage());
    await tester.tapAt(tester.getCenter(find.byType(ImageLiftSource)));
    await tester.pumpAndSettle();
    expect(find.text('hb.lafi.sh'), findsOneWidget);
    await tester.tap(find.text(t.externalLink_openInSystemBrowser));
    await tester.pumpAndSettle();
    expect(launcher.opened, [target]);
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(tester.takeException(), isNull);
    await finish(tester);
  });
}
