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
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/widgets/common/image_lift_menu.dart';
import 'package:fluxdo/widgets/content/animated_svg_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:jovial_svg/jovial_svg.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:visibility_detector/visibility_detector.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

import '../support/url_launcher_test_platform.dart';

class _Images implements HttpClientAdapter {
  Completer<void>? gate;
  bool fail = false;
  bool animated = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    await gate?.future;
    return ResponseBody.fromBytes(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'width="80" height="60" viewBox="0 0 80 60">'
        '<title>${options.path}</title>'
        '<rect width="80" height="60" fill="red">'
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
    final broken = find.byIcon(Symbols.broken_image_rounded);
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
      await waitFor(tester, find.byIcon(Symbols.broken_image_rounded));
      await tester.tapAt(tester.getTopLeft(source) + const Offset(3, 3));
      expect(opened, [123, 123, 123]);
      expect(find.byType(ImageViewerPage), findsNothing);
      expect(tester.takeException(), isNull);
      await finish(tester);
    });
  }

  testWidgets('动画 SVG 主体打开链接，播放角标独立播放（含无扩展名）', (tester) async {
    for (final suffix in ['.svg', '']) {
      adapter.animated = true;
      final frames = Directory('${directory.path}/animated_svg_frames');
      final expectedFrames =
          (frames.existsSync()
              ? frames.listSync().whereType<File>().length
              : 0) +
          1;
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
      await waitFor(tester, find.byIcon(Symbols.play_arrow_rounded));
      // 首帧后台写盘也要在本用例的模拟时钟关闭前完成，Windows 不能删除打开的文件。
      bool saved() {
        if (!frames.existsSync()) return false;
        final files = frames.listSync().whereType<File>().toList();
        return files.length == expectedFrames &&
            files.every((file) => file.lengthSync() > 0);
      }

      for (var i = 0; i < 100 && !saved(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(saved(), isTrue);
      await tester.tapAt(
        tester.getTopLeft(find.byType(AnimatedSvgView)) + const Offset(3, 3),
      );
      expect(opened, [456]);
      await tester.tap(find.byIcon(Symbols.play_arrow_rounded));
      await waitFor(tester, find.byIcon(Symbols.pause_rounded));
      expect(opened, [456], reason: '播放不触发外层链接');
      await tester.tap(find.byIcon(Symbols.pause_rounded));
      await tester.pump();
      expect(find.byIcon(Symbols.play_arrow_rounded), findsOneWidget);
      expect(find.byType(ImageViewerPage), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
    }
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
