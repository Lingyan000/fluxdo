import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:crypto/crypto.dart' show md5;
import 'package:dio/dio.dart';
import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/services/android_avif_decoder.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart' show navigatorKey;
import 'package:fluxdo/widgets/common/image_context_menu.dart';
import 'package:fluxdo/services/dio_http_client.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/services/image_stream_lifecycle.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/network/cookie/cookie_full_info.dart';
import 'package:fluxdo/services/network/interceptors/redirect_interceptor.dart';
import 'package:fluxdo/services/svg_image_cookies.dart';
import 'package:fluxdo/services/navigation/app_route_observer.dart';
import 'package:fluxdo/utils/image_decode_gate.dart';
import 'package:fluxdo/widgets/content/discourse_image.dart';
import 'package:fluxdo/widgets/content/animated_svg_view.dart';
import 'package:fluxdo/widgets/content/image_refresh_scope.dart';
import 'package:fluxdo/widgets/content/svg_view.dart';
import 'package:jovial_svg/jovial_svg.dart';

import '../helpers/app_icon_finder.dart';

class _SvgServer implements HttpClientAdapter {
  int requests = 0;
  int version = 0;
  bool fail = false;
  bool animated = false;
  String cacheControl = 'no-store, max-age=0, private';
  Completer<void>? gate;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests++;
    await gate?.future;
    return ResponseBody.fromBytes(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" '
        'width="${80 + version}" height="60" viewBox="0 0 ${80 + version} 60">'
        '<rect width="${80 + version}" height="60" fill="red">'
        '${animated ? '<animate attributeName="opacity" values="1;0;1" dur="2s" repeatCount="indefinite"/>' : ''}'
        '</rect></svg>',
      ),
      fail ? 503 : 200,
      headers: {
        'cache-control': [cacheControl],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory directory;
  late _SvgServer server;
  late ValueNotifier<int> revision;
  final navigator = navigatorKey;

  setUpAll(() async {
    await LogWriter.resetForTesting();
    directory = await Directory.systemTemp.createTemp('fluxdo-svg-refresh-');
  });
  setUp(() async {
    SvgImageCookies.debugResetRevocationsForTesting();
    SvgImageCookies.configureForTesting((_) async => []);
    server = _SvgServer();
    revision = ValueNotifier(0);
    final dio = Dio()..httpClientAdapter = server;
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(dio, dio),
    );
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (_) async => directory.path,
        );
  });
  tearDown(() async {
    if (server.gate case final gate? when !gate.isCompleted) gate.complete();
    SvgImageCookies.debugResetRevocationsForTesting();
    await BlobImageCache.configureForTesting();
    revision.dispose();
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

  Finder image() =>
      find.byWidgetPredicate((widget) => widget is ScalableImageWidget);
  Size shown(WidgetTester tester) => tester.getSize(image());

  Future<void> pump(WidgetTester tester, Widget child) => tester.pumpWidget(
    TranslationProvider(
      child: AppWindow(
        navigatorKey: navigator,
        navigatorObservers: [appRouteObserver, contentPageRouteObserver],
        home: FluxScaffold(
          body: ImageRefreshScope(revision: revision, child: child),
        ),
      ),
    ),
  );

  Future<void> waitFor(
    WidgetTester tester,
    bool Function() predicate, {
    String Function()? reason,
  }) async {
    for (var i = 0; i < 100 && !predicate(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(predicate(), isTrue, reason: reason?.call());
  }

  Future<void> waitVersion(WidgetTester tester, int version) => waitFor(
    tester,
    () => image().evaluate().length == 1 && shown(tester).width == 80 + version,
  );

  Future<void> finish(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 3));
    var completed = false;
    unawaited(
      BlobImageCache.configureForTesting().then((_) => completed = true),
    );
    for (var i = 0; i < 100 && (!completed || i < 5); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(completed, isTrue);
    expect(tester.takeException(), isNull);
  }

  final firstPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPj/HwADBwIAMCbHYQAAAABJRU5ErkJggg==',
  );
  final secondPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAD0lEQVR4nGNgYPgPRmAKABf2A/1+6zfzAAAAAElFTkSuQmCC',
  );

  for (final mainDomain in [false, true]) {
    testWidgets('首次无后缀 no-store PNG 清除磁盘快照并驱逐外层键，主域=$mainDomain', (
      tester,
    ) async {
      final host = mainDomain ? 'linux.do' : 'cdn.example.com';
      final url = 'https://$host/first-no-store';
      const bucket = BlobImageCache.contentBucket;
      final file = File(
        '${directory.path}/$bucket/${md5.convert(utf8.encode(url))}.jpg',
      );
      final meta = File('${file.path}.http.json');
      final requests = <bool>[];
      final entered = Completer<void>();
      final release = Completer<void>();
      final adapter = _CallbackAdapter((options) async {
        final controlled =
            options.extra[SvgImageCookies.requestExtraKey] == true;
        requests.add(controlled);
        if (!entered.isCompleted) {
          entered.complete();
          await release.future;
        }
        return ResponseBody.fromBytes(
          Uint8List.fromList(controlled ? secondPng : firstPng),
          200,
          headers: {
            'cache-control': ['no-store'],
          },
        );
      });
      final dio = Dio()..httpClientAdapter = adapter;
      await tester.runAsync(
        () => BlobImageCache.configureForTesting(
          root: directory,
          client: DioHttpClient.withClients(dio, dio),
        ),
      );
      final cache = ManagedImageCache();
      final provider = ResizeImage(
        BlobImageProvider(url, bucket: bucket),
        width: 8,
        policy: ResizeImagePolicy.fit,
      );
      final key = await provider.obtainKey(ImageConfiguration.empty);
      final stream = cache.putIfAbsent(
        key,
        () => provider.loadImage(
          key,
          PaintingBinding.instance.instantiateImageCodecWithSize,
        ),
      )!;
      final widths = <int>[];
      final listener = ImageStreamListener((info, _) {
        widths.add(info.image.width);
        info.dispose();
      });
      stream.addListener(listener);
      try {
        await waitFor(tester, () => entered.isCompleted);
        await tester.runAsync(() async {
          await file.parent.create(recursive: true);
          await file.writeAsBytes([99]);
          await meta.writeAsString('{}');
        });
        release.complete();
        await waitFor(tester, () => widths.isNotEmpty);
        expect(requests, mainDomain ? [false, true] : [false]);
        expect(widths, [mainDomain ? 2 : 1]);
        expect(cache.statusForKey(key).untracked, isTrue);
        expect(await tester.runAsync(file.exists), isFalse);
        expect(await tester.runAsync(meta.exists), isFalse);
      } finally {
        if (!release.isCompleted) release.complete();
        stream.removeListener(listener);
        cache.clear();
        cache.clearLiveImages();
        await tester.pump();
      }
    });
  }

  testWidgets('普通 PNG 初次解码中销毁流会准确释放迟到的 codec', (tester) async {
    const provider = BlobImageProvider(
      'https://cdn.example.com/late-codec',
      bucket: BlobImageCache.contentBucket,
    );
    expect(
      await tester.runAsync(
        () => BlobImageCache.write(provider.bucket, provider.url, firstPng),
      ),
      isTrue,
    );
    final release = Completer<void>();
    _CountingDisposeCodec? counted;
    final stream = provider.loadImage(provider, (
      buffer, {
      getTargetSize,
    }) async {
      counted = _CountingDisposeCodec(
        await PaintingBinding.instance.instantiateImageCodecWithSize(
          buffer,
          getTargetSize: getTargetSize,
        ),
      );
      await release.future;
      return counted!;
    }) as CancelableImageStreamCompleter;
    final listener = ImageStreamListener((info, _) {
      info.dispose();
      fail('销毁后的流交付了帧');
    });
    stream.addListener(listener);
    try {
      await waitFor(tester, () => counted != null);
      stream.removeListener(listener);
      expect(stream.isDisposed, isTrue);
      expect(counted!.disposeCount, 0);
      release.complete();
      await waitFor(tester, () => counted!.disposeCount == 1);
      await tester.pump();
      expect(counted!.disposeCount, 1);
      expect(tester.takeException(), isNull);
    } finally {
      if (!release.isCompleted) release.complete();
      if (!stream.isDisposed) stream.removeListener(listener);
    }
  });

  test('旧位图导出恢复核验时保留同桶已提交的新 SVG 正文及策略', () async {
    const url = 'https://cdn.example.com/concurrent-export';
    const bucket = BlobImageCache.originalBucket;
    final newBody = utf8.encode(
      '<svg xmlns="http://www.w3.org/2000/svg" width="12" height="12"/>',
    );
    final entered = Completer<File>();
    final release = Completer<void>();
    final retryEntered = Completer<void>();
    final retryRelease = Completer<void>();
    var requests = 0;
    final dio = Dio()
      ..httpClientAdapter = _CallbackAdapter((options) async {
        requests++;
        if (requests == 3) {
          retryEntered.complete();
          await retryRelease.future;
        }
        return ResponseBody.fromBytes(
          Uint8List.fromList(requests == 1 ? firstPng : newBody),
          200,
          headers: {
            'cache-control': ['public, max-age=600'],
            'etag': ['"new"'],
          },
        );
      });
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(dio, dio),
      beforeReadVerify: (file) async {
        if (entered.isCompleted) return;
        entered.complete(file);
        await release.future;
      },
    );
    final oldExport = BlobImageCache.getFile(bucket, url);
    try {
      final path = await entered.future.timeout(const Duration(seconds: 5));
      SvgImageCookies.markKnownSvgUrl(url);
      final newExport = await BlobImageCache.getFile(bucket, url);
      expect(newExport.path, path.path);
      final meta = File('${path.path}.http.json');
      final committed = await meta.readAsString();
      expect(await path.readAsBytes(), newBody);
      release.complete();
      await retryEntered.future.timeout(const Duration(seconds: 5));
      // 重试尚未返回，文件只能来自并发任务的提交。
      expect(await path.readAsBytes(), newBody);
      expect(await meta.readAsString(), committed);
      retryRelease.complete();
      expect(await (await oldExport).readAsBytes(), newBody);
      expect(requests, 3);
    } finally {
      if (!release.isCompleted) release.complete();
      if (!retryRelease.isCompleted) retryRelease.complete();
      await oldExport;
    }
  });

  for (final situation in ['旧字节', '不同字节', '磁盘策略']) {
    test('旧导出只删除仍属于自己的无策略文件，核验时为$situation', () async {
      final url = 'https://cdn.example.com/export-guard-${situation.hashCode}';
      const bucket = BlobImageCache.originalBucket;
      late File path;
      var requests = 0;
      final dio = Dio()
        ..httpClientAdapter = _CallbackAdapter((_) async {
          if (++requests == 1) {
            return ResponseBody.fromBytes(Uint8List.fromList(firstPng), 200);
          }
          // 在重试响应有机会改写文件之前，检查独占清理的实际结果。
          expect(await path.exists(), situation != '旧字节');
          if (situation == '不同字节') {
            expect(await path.readAsBytes(), secondPng);
          }
          if (situation == '磁盘策略') {
            expect(await path.readAsBytes(), firstPng);
            expect(await File('${path.path}.http.json').readAsString(), '{}');
          }
          return ResponseBody.fromString(
            '<svg xmlns="http://www.w3.org/2000/svg" width="3" height="3"/>',
            200,
          );
        });
      await BlobImageCache.configureForTesting(
        root: directory,
        client: DioHttpClient.withClients(dio, dio),
        beforeReadVerify: (file) async {
          if (requests != 1) return;
          path = file;
          SvgImageCookies.markKnownSvgUrl(url);
          if (situation == '不同字节') await path.writeAsBytes(secondPng);
          if (situation == '磁盘策略') {
            await File('${path.path}.http.json').writeAsString('{}');
          }
        },
      );
      await BlobImageCache.getFile(bucket, url);
      expect(requests, 2);
    });
  }

  testWidgets('跨帖与同会话回看复用运行期内存，主动刷新与账号变化后更新', (tester) async {
    const widget = DiscourseSvgView(url: 'https://cards.test/refresh.svg');
    await pump(tester, widget);
    await waitVersion(tester, 0);
    expect(server.requests, 1);

    // 主动下拉刷新：立即拉取新版并写回全局池。
    server.version = 1;
    revision.value++;
    await tester.pump();
    await waitVersion(tester, 1);
    expect(server.requests, 2);

    // 同页面滚出再滚回：0 请求复用。
    await pump(tester, const SizedBox.shrink());
    server.version = 2;
    await pump(tester, widget);
    await waitVersion(tester, 1);
    expect(server.requests, 2);

    // 模拟退出帖子进入另一篇帖子（全新 ImageRefreshScope）：同一作者的 no-store 签名仍命中运行期内存池，0 请求秒开。
    await pump(tester, const SizedBox.shrink());
    revision.dispose();
    revision = ValueNotifier(0);
    await pump(tester, widget);
    await waitVersion(tester, 1);
    expect(server.requests, 2);
    expect(
      await tester.runAsync(
        () => BlobImageCache.contains(
          BlobImageCache.contentBucket,
          'https://cards.test/refresh.svg',
        ),
      ),
      isFalse,
      reason: 'no-store 响应仍严格不落盘',
    );

    // 账号切换：立即失效并重新拉取。
    server.version = 3;
    AuthSession().advance();
    await waitVersion(tester, 3);
    expect(server.requests, 3);
    await finish(tester);
  });

  testWidgets('跨帖共享 no-store 签名支持清缓存立即失效且下拉刷新同步全局池', (tester) async {
    server.cacheControl = 'no-store, no-cache, must-revalidate, max-age=0';
    const url = 'https://prompt.iwooji.com/badge?u=stevessr';
    const widget = DiscourseImage(url: url, enableLightbox: false);

    // 帖子 A 首次加载。
    await pump(tester, widget);
    await waitVersion(tester, 0);
    expect(server.requests, 1);

    // 切到帖子 B（新 session），同一作者相同无后缀 badge 签名直接秒开，0 请求。
    await pump(tester, const SizedBox.shrink());
    revision.dispose();
    revision = ValueNotifier(0);
    server.version = 1;
    await pump(tester, widget);
    await waitVersion(tester, 0);
    expect(server.requests, 1);

    // 帖子 B 主动下拉刷新后，新版同步回全局池；切到帖子 C 立刻看到新版且 0 请求。
    revision.value++;
    await tester.pump();
    await waitVersion(tester, 1);
    expect(server.requests, 2);

    await pump(tester, const SizedBox.shrink());
    revision.dispose();
    revision = ValueNotifier(0);
    server.version = 2;
    await pump(tester, widget);
    await waitVersion(tester, 1);
    expect(server.requests, 2);

    // 清空图片缓存后重新进入，必须重新拉取最新数据。
    await tester.runAsync(() => BlobImageCache.clearAll());
    await pump(tester, const SizedBox.shrink());
    await pump(tester, widget);
    await waitVersion(tester, 2);
    expect(server.requests, 3);
    await finish(tester);
  });

  testWidgets('有效期内复用渲染，主动刷新穿过稳定子树并替换内容', (tester) async {
    server.cacheControl = 'public, max-age=3600';
    const widget = DiscourseSvgView(url: 'https://cards.test/cacheable.svg');
    await pump(tester, widget);
    await waitVersion(tester, 0);
    final first = shown(tester);
    await pump(tester, const SizedBox.shrink());
    await pump(tester, widget);
    await waitVersion(tester, 0);
    expect(shown(tester), first);
    expect(server.requests, 1);
    server.version = 1;
    server.gate = Completer<void>();
    revision.value++;
    await tester.pump();
    await waitFor(tester, () => server.requests == 2);
    expect(shown(tester), first, reason: '刷新期间保留已有画面');
    server.gate!.complete();
    await waitVersion(tester, 1);
    await finish(tester);
  });

  testWidgets('相同 URL 同时展示合并请求，切主题复用源码', (tester) async {
    await pump(
      tester,
      const Column(
        children: [
          DiscourseSvgView(url: 'https://cards.test/shared.svg'),
          DiscourseSvgView(url: 'https://cards.test/shared.svg'),
        ],
      ),
    );
    await waitFor(tester, () => image().evaluate().length == 2);
    expect(server.requests, 1);
    await pump(
      tester,
      FluxTheme(
        data: FluxThemeData.standard(brightness: Brightness.dark, ),
        child: const DiscourseSvgView(url: 'https://cards.test/shared.svg'),
      ),
    );
    await waitVersion(tester, 0);
    expect(server.requests, 1);
    await finish(tester);
  });

  testWidgets('长按浮起预览继承正文会话，开关菜单不重复下载', (tester) async {
    const url = 'https://cards.test/lift.svg';
    await pump(
      tester,
      const Center(child: DiscourseSvgView(url: url)),
    );
    await waitVersion(tester, 0);
    final context = tester.element(find.byType(DiscourseSvgView));
    ImageContextMenu.show(
      context: context,
      imageUrl: url,
      lift: ImageLiftSpec(
        sourceContext: context,
        previewBuilder: (_) => const DiscourseSvgView(url: url),
        press: const FluxContextMenuPress.longPress(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(image(), findsNWidgets(2));
    expect(server.requests, 1);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(FluxContextMenu.activeSource.value, isNull);
    expect(server.requests, 1);
    await finish(tester);
  });

  testWidgets('大图复用阅读会话且返回不重载，无关 Cookie 失效不误杀，目标 Cookie 变化立即重拉', (
    tester,
  ) async {
    var domainCookies = <CookieFullInfo>[];
    SvgImageCookies.configureForTesting((_) async => domainCookies);
    const url = 'https://cards.test/presentation.svg';
    await pump(tester, const DiscourseSvgView(url: url));
    await waitVersion(tester, 0);
    server.version = 1;
    revision.value++;
    await tester.pump();
    await waitFor(tester, () => server.requests == 2);
    await waitVersion(tester, 1);
    final context = tester.element(find.byType(DiscourseSvgView));
    final session = SvgPresentationScope.of(context);
    unawaited(
      navigator.currentState!.push<void>(
        InteractionPageRoute<void>(
          settings: RouteSettings(arguments: ImagePresentationRoute()),
          builder: (_) => SvgPresentationScope(
            session: session,
            revision: revision.value,
            child: const FluxScaffold(body: DiscourseSvgView(url: url)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(server.requests, 2);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(server.requests, 2);

    // 模拟无关域名 Cookie 变动触发全局 invalidate：目标 URL 仍无 Cookie，不误杀重拉。
    SvgImageCookies.invalidate();
    server.version = 2;
    await pump(tester, const SizedBox.shrink());
    await pump(tester, const DiscourseSvgView(url: url));
    await waitVersion(tester, 1);
    expect(server.requests, 2);

    // 目标 URL 实际 Cookie 发生变化：必须立刻作废旧缓存并重拉。
    domainCookies = [
      CookieFullInfo(
        name: 'sid',
        value: 'user-b',
        domain: 'cards.test',
        path: '/',
        isSecure: true,
        sameSite: 'none',
        isPartitioned: false,
      ),
    ];
    SvgImageCookies.invalidate();
    await pump(tester, const SizedBox.shrink());
    await pump(tester, const DiscourseSvgView(url: url));
    await waitVersion(tester, 2);
    expect(server.requests, 3);
    await finish(tester);
  });

  testWidgets('普通应用内页面返回不重载，从后台或内置外部网页返回时静默更新动态 SVG', (tester) async {
    await pump(
      tester,
      const DiscourseSvgView(url: 'https://cards.test/return.svg'),
    );
    await waitVersion(tester, 0);
    final firstSize = shown(tester);

    // 打开普通应用内页面（如用户主页/另一帖子）再返回：不触发重拉。
    unawaited(
      navigator.currentState!.push<void>(
        InteractionPageRoute<void>(
          builder: (_) => const FluxScaffold(body: Text('用户主页')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    server.version = 1;
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump();
    expect(server.requests, 1);
    expect(shown(tester), firstSize);

    // 切到后台（如跳转外部浏览器）再返回前台：更新期间保留旧图不闪白，就绪后无缝替换。
    server.gate = Completer<void>();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await waitFor(tester, () => server.requests == 2);
    expect(shown(tester), firstSize, reason: '后台静默更新期间保留旧画面不闪白');
    server.gate!.complete();
    server.gate = null;
    await waitVersion(tester, 1);

    // 从内置外部网页（WebView / ExternalStateRoute）返回：静默更新动态 SVG。
    unawaited(
      navigator.currentState!.push<void>(
        InteractionPageRoute<void>(
          settings: const RouteSettings(arguments: ExternalStateRoute()),
          builder: (_) => const FluxScaffold(body: Text('内置浏览器')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    server.version = 2;
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await waitVersion(tester, 2);
    expect(server.requests, 3);
    await finish(tester);
  });

  testWidgets('关闭对话框、底部弹层及短暂失焦不重载 SVG', (tester) async {
    await pump(
      tester,
      const DiscourseSvgView(url: 'https://cards.test/dialog.svg'),
    );
    await waitVersion(tester, 0);
    final context = tester.element(find.byType(DiscourseSvgView));
    final imageBefore = shown(tester);
    unawaited(
      showInteractionDialog<void>(
        context: context,
        builder: (_) => const FluxAlertDialog(content: Text('确认')),
      ),
    );
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    unawaited(
      showInteractionBottomSheet<void>(
        context: context,
        builder: (_) => const SizedBox(height: 100, child: Text('菜单')),
      ),
    );
    await tester.pumpAndSettle();
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 80)),
    );
    await tester.pump();
    expect(server.requests, 1);
    expect(shown(tester), imageBefore);
    await finish(tester);
  });

  testWidgets('无后缀 SVG 嗅探后回看直达矢量管线，不再次下载', (tester) async {
    const widget = DiscourseImage(
      url: 'https://cards.test/badge',
      enableLightbox: false,
    );
    await pump(tester, widget);
    await waitVersion(tester, 0);
    expect(server.requests, 1);
    server.version = 1;
    revision.value++;
    await tester.pump();
    await waitVersion(tester, 1);
    expect(server.requests, 2);
    await pump(tester, const SizedBox.shrink());
    server.version = 2;
    await pump(tester, widget);
    await waitVersion(tester, 1);
    expect(server.requests, 2);
    await finish(tester);
  });

  testWidgets('刷新失败保留当前画面，后续刷新能够恢复', (tester) async {
    await pump(
      tester,
      const DiscourseSvgView(url: 'https://cards.test/recover.svg'),
    );
    await waitVersion(tester, 0);
    final first = shown(tester);
    server.fail = true;
    revision.value++;
    await tester.pump();
    await waitFor(tester, () => server.requests == 2);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    expect(shown(tester), first);
    server.fail = false;
    server.version = 1;
    revision.value++;
    await tester.pump();
    await waitVersion(tester, 1);
    expect(server.requests, 3);
    await finish(tester);
  });

  testWidgets('首次加载失败不固化为会话错误，重新打开可恢复', (tester) async {
    server.fail = true;
    const widget = DiscourseSvgView(
      url: 'https://cards.test/retry.svg',
      errorBuilder: _broken,
    );
    await pump(tester, widget);
    await waitFor(tester, () => find.text('失败').evaluate().isNotEmpty);
    await pump(tester, const SizedBox.shrink());
    server.fail = false;
    await pump(tester, widget);
    await waitVersion(tester, 0);
    expect(server.requests, 2);
    await finish(tester);
  });

  testWidgets('同 URL 静态与动画 SVG 的新内容能相互替换', (tester) async {
    await pump(
      tester,
      const DiscourseSvgView(url: 'https://cards.test/animation.svg'),
    );
    await waitVersion(tester, 0);
    server.animated = true;
    server.version = 1;
    revision.value++;
    await tester.pump();
    await waitFor(
      tester,
      () => find.byType(AnimatedSvgView).evaluate().isNotEmpty,
    );
    expect(
      tester.widget<AnimatedSvgView>(find.byType(AnimatedSvgView)).svgSource,
      contains('width="81"'),
    );
    server.animated = false;
    server.version = 2;
    revision.value++;
    await tester.pump();
    await waitVersion(tester, 2);
    expect(find.byType(AnimatedSvgView), findsNothing);
    expect(server.requests, 3);
    await finish(tester);
  });

  testWidgets('重定向入口匿名但目标站带 Cookie 的私有图在目标站换号后绝不跨帖复用', (tester) async {
    var targetCookieValue = 'user-a';
    var targetRequests = 0;
    SvgImageCookies.configureForTesting((uri) async {
      if (uri.host == 'private-cdn.test') {
        return [
          CookieFullInfo(
            name: 'sid',
            value: targetCookieValue,
            domain: 'private-cdn.test',
            path: '/',
            isSecure: true,
            sameSite: 'none',
            isPartitioned: false,
          ),
        ];
      }
      return const [];
    });

    final redirectDio = Dio();
    redirectDio.interceptors.add(RedirectInterceptor(redirectDio));
    redirectDio.httpClientAdapter = _CallbackAdapter((options) async {
      if (options.uri.host == 'entry.test') {
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['https://private-cdn.test/badge.svg'],
          },
        );
      }
      targetRequests++;
      final cookie = options.headers['Cookie']?.toString() ?? '';
      final width = cookie.contains('user-b') ? 92 : 84;
      return ResponseBody.fromBytes(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" width="$width" height="60" '
          'viewBox="0 0 $width 60"><rect width="$width" height="60" fill="blue"/></svg>',
        ),
        200,
        headers: {
          'cache-control': ['no-store'],
        },
      );
    });
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(redirectDio, redirectDio),
    );

    const url = 'https://entry.test/go.svg';
    await pump(
      tester,
      SvgPresentationScope(
        key: const ValueKey('redirect-post-1'),
        session: Object(),
        child: const DiscourseSvgView(url: url),
      ),
    );
    await waitFor(
      tester,
      () => image().evaluate().isNotEmpty && shown(tester).width == 84,
    );
    expect(targetRequests, 1);

    // 仅切换目标站 Cookie，入口站 entry.test 始终无 Cookie；跨帖打开必须重拉拿到 user-b 的图。
    targetCookieValue = 'user-b';
    SvgImageCookies.invalidate();
    await pump(
      tester,
      SvgPresentationScope(
        key: const ValueKey('redirect-post-2'),
        session: Object(),
        child: const DiscourseSvgView(url: url),
      ),
    );
    await waitFor(
      tester,
      () => image().evaluate().isNotEmpty && shown(tester).width == 92,
    );
    expect(targetRequests, 2);
    await finish(tester);
  });

  testWidgets('私有条目在目标 Cookie 自然到期或主动 invalidate 后及时失效重拉', (tester) async {
    var cookieValue = 'sess-1';
    var expiresAt = DateTime.now().add(const Duration(milliseconds: 350));
    SvgImageCookies.configureForTesting((uri) async {
      if (uri.host == 'expiring.test') {
        return [
          CookieFullInfo(
            name: 'token',
            value: cookieValue,
            domain: 'expiring.test',
            path: '/',
            isSecure: true,
            sameSite: 'none',
            isPartitioned: false,
            expiresMillis: expiresAt.millisecondsSinceEpoch,
          ),
        ];
      }
      return const [];
    });

    const url = 'https://expiring.test/card.svg';
    await pump(
      tester,
      SvgPresentationScope(
        key: const ValueKey('exp-post-1'),
        session: Object(),
        child: const DiscourseSvgView(url: url),
      ),
    );
    await waitVersion(tester, 0);
    expect(server.requests, 1);

    // 1. 不调 invalidate，等原 Cookie 自然过期后再切换新 Cookie，跨帖打开应检测到 validUntil 到期而重拉。
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 420)),
    );
    cookieValue = 'sess-2';
    expiresAt = DateTime.now().add(const Duration(minutes: 5));
    server.version = 1;
    await pump(
      tester,
      SvgPresentationScope(
        key: const ValueKey('exp-post-2'),
        session: Object(),
        child: const DiscourseSvgView(url: url),
      ),
    );
    await waitVersion(tester, 1);
    expect(server.requests, 2);

    // 2. 已挂载视图收到 SvgImageCookies.invalidate() 时，若目标 Cookie 变化应主动唤醒重拉。
    cookieValue = 'sess-3';
    server.version = 2;
    SvgImageCookies.invalidate();
    await tester.pump();
    await waitVersion(tester, 2);
    expect(server.requests, 3);
    await finish(tester);
  });

  testWidgets('多层路由栈经过登录 WebView 后逐层返回帖子仍能消费一次静默更新', (tester) async {
    const url = 'https://cards.test/nested-stack.svg';
    await pump(tester, const DiscourseSvgView(url: url));
    await waitVersion(tester, 0);
    expect(server.requests, 1);

    // 帖子 -> 普通登录页 -> 外部 WebView 登录页
    unawaited(
      navigator.currentState!.push(
        InteractionPageRoute<void>(
          builder: (_) => const FluxScaffold(body: Text('登录页')),
        ),
      ),
    );
    await tester.pumpAndSettle();
    unawaited(
      navigator.currentState!.push(
        InteractionPageRoute<void>(
          settings: const RouteSettings(arguments: ExternalStateRoute()),
          builder: (_) => const FluxScaffold(body: Text('外部登录 WebView')),
        ),
      ),
    );
    await tester.pumpAndSettle();

    server.version = 1;
    // 关闭 WebView 回到登录页（帖子此时被登录页遮挡，尚未立即拉取）
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(server.requests, 1);

    // 关闭登录页回到帖子，应自动消费该次 externalStateRevision 完成静默更新
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await waitVersion(tester, 1);
    expect(server.requests, 2);
    await finish(tester);
  });

  testWidgets('来源不明的 initialBytes 不进入跨帖共享池且内存压力后清空跨帖缓存', (tester) async {
    const url = 'https://cards.test/initial-isolated.svg';
    final injectedBytes = Uint8List.fromList(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" width="99" height="60" '
        'viewBox="0 0 99 60"><rect width="99" height="60" fill="green"/></svg>',
      ),
    );
    await pump(
      tester,
      SvgPresentationScope(
        key: const ValueKey('init-1'),
        session: Object(),
        child: DiscourseSvgView(url: url, initialBytes: injectedBytes),
      ),
    );
    await waitFor(
      tester,
      () => image().evaluate().isNotEmpty && shown(tester).width == 99,
    );
    expect(server.requests, 0);

    // 换帖打开同一 URL：不能复用来源不明的 initialBytes，必须向服务端拉取。
    server.version = 1;
    await pump(
      tester,
      SvgPresentationScope(
        key: const ValueKey('init-2'),
        session: Object(),
        child: const DiscourseSvgView(url: url),
      ),
    );
    await waitVersion(tester, 1);
    expect(server.requests, 1);

    // 触发系统内存压力：共享池应被清空，换新帖后重新加载。
    tester.binding.handleMemoryPressure();
    server.version = 2;
    await pump(
      tester,
      SvgPresentationScope(
        key: const ValueKey('init-3'),
        session: Object(),
        child: const DiscourseSvgView(url: url),
      ),
    );
    await waitVersion(tester, 2);
    expect(server.requests, 2);
    await finish(tester);
  });

  testWidgets('StaticSvgView 同 sourceKey 更新源码期间保留旧帧不闪白，切 sourceKey 立即清空', (
    tester,
  ) async {
    String complexSvg(String color) {
      final buf = StringBuffer(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 60" width="120" height="60">'
        '<defs><filter id="b"><feGaussianBlur stdDeviation="1"/></filter></defs>'
        '<rect width="120" height="60" fill="$color" filter="url(#b)"/>',
      );
      for (var i = 0; i < 12; i++) {
        buf.write('<circle cx="${10 + i * 8}" cy="30" r="4" fill="#ffffff"/>');
      }
      buf.write('</svg>');
      return buf.toString();
    }

    final src1 = complexSvg('#ef4444');
    final src2 = complexSvg('#22c55e');
    final src3 = complexSvg('#3b82f6');

    await pump(
      tester,
      StaticSvgView(svgSource: src1, sourceKey: 'https://cards.test/static.svg'),
    );
    await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    final firstImage = tester.widget<RawImage>(find.byType(RawImage)).image;
    expect(firstImage, isNotNull);

    // 同 sourceKey 更新源码：第一帧（新纹理尚在后台光栅化）必须继续保留旧 RawImage，不出现加载占位。
    await pump(
      tester,
      StaticSvgView(svgSource: src2, sourceKey: 'https://cards.test/static.svg'),
    );
    expect(find.byType(RawImage), findsOneWidget);
    expect(
      identical(tester.widget<RawImage>(find.byType(RawImage)).image, firstImage),
      isTrue,
    );
    await waitFor(
      tester,
      () =>
          find.byType(RawImage).evaluate().isNotEmpty &&
          !identical(
            tester.widget<RawImage>(find.byType(RawImage)).image,
            firstImage,
          ),
    );

    // 切换不同 sourceKey：应立即清空旧图避免串图。
    await pump(
      tester,
      StaticSvgView(svgSource: src3, sourceKey: 'https://cards.test/other.svg'),
    );
    expect(find.byType(RawImage), findsNothing);
    await finish(tester);
  });

  testWidgets('同会话不同 initialBytes 各自独立不合并，且不污染后续网络加载', (tester) async {
    const url = 'https://cards.test/distinct-initial.svg';
    final sharedSession = Object();
    final bytesA = Uint8List.fromList(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" width="91" height="60" '
        'viewBox="0 0 91 60"><rect width="91" height="60" fill="red"/></svg>',
      ),
    );
    final bytesB = Uint8List.fromList(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" width="97" height="60" '
        'viewBox="0 0 97 60"><rect width="97" height="60" fill="blue"/></svg>',
      ),
    );

    await pump(
      tester,
      SvgPresentationScope(
        session: sharedSession,
        child: Row(
          children: [
            DiscourseSvgView(
              key: const ValueKey('a'),
              url: url,
              initialBytes: bytesA,
            ),
            DiscourseSvgView(
              key: const ValueKey('b'),
              url: url,
              initialBytes: bytesB,
            ),
          ],
        ),
      ),
    );
    await waitFor(tester, () => image().evaluate().length == 2);
    final sizeA = tester.getSize(
      find.descendant(of: find.byKey(const ValueKey('a')), matching: image()),
    );
    final sizeB = tester.getSize(
      find.descendant(of: find.byKey(const ValueKey('b')), matching: image()),
    );
    expect(sizeA.width, 91);
    expect(sizeB.width, 97);
    expect(server.requests, 0);

    // 同一 session 下挂载无 initialBytes 的同 URL 视图：不能复用上面未知来源字节，必须走网络。
    server.version = 3;
    await pump(
      tester,
      SvgPresentationScope(
        session: sharedSession,
        child: const DiscourseSvgView(key: ValueKey('c'), url: url),
      ),
    );
    await waitVersion(tester, 3);
    expect(server.requests, 1);
    await finish(tester);
  });

  testWidgets('持续可见私有图自然到期 Timer 主动唤醒更新，隐藏保活期间失效在恢复可见时自动补发重拉', (tester) async {
    var cookieValue = 'tok-1';
    var expiresAt = DateTime.now().add(const Duration(milliseconds: 280));
    SvgImageCookies.configureForTesting((uri) async {
      if (uri.host == 'live-expiry.test') {
        return [
          CookieFullInfo(
            name: 'sid',
            value: cookieValue,
            domain: 'live-expiry.test',
            path: '/',
            isSecure: true,
            sameSite: 'none',
            isPartitioned: false,
            expiresMillis: expiresAt.millisecondsSinceEpoch,
          ),
        ];
      }
      return const [];
    });

    const url = 'https://live-expiry.test/profile.svg';
    final tickerNotifier = ValueNotifier<bool>(true);
    addTearDown(tickerNotifier.dispose);
    final session = Object();

    await pump(
      tester,
      ValueListenableBuilder<bool>(
        valueListenable: tickerNotifier,
        builder: (_, enabled, _) => TickerMode(
          enabled: enabled,
          child: SvgPresentationScope(
            session: session,
            child: const DiscourseSvgView(url: url),
          ),
        ),
      ),
    );
    await waitVersion(tester, 0);
    expect(server.requests, 1);

    // 1. 不卸载、不重挂，持续可见等待自然到期 Timer 唤醒并拉取新身份内容。
    cookieValue = 'tok-2';
    expiresAt = DateTime.now().add(const Duration(minutes: 5));
    server.version = 1;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 360)),
    );
    await tester.pump();
    await waitVersion(tester, 1);
    expect(server.requests, 2);

    // 2. 模拟保活标签隐藏（TickerMode=false）期间私有 Cookie 失效：应先撤图但不立刻发请求，
    // 恢复可见（TickerMode=true）后自动补发重拉，不停在占位。
    tickerNotifier.value = false;
    await tester.pump();
    cookieValue = 'tok-3';
    server.version = 2;
    SvgImageCookies.invalidate();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 40)),
    );
    await tester.pump();
    expect(image(), findsNothing);
    expect(server.requests, 2);

    tickerNotifier.value = true;
    await tester.pump();
    await waitVersion(tester, 2);
    expect(server.requests, 3);
    await finish(tester);
  });

  testWidgets('核验门闩挂起期间清缓存返回 stale 自动重拉，且内存压力释放同一保活 session 缓存', (tester) async {
    var cookieValue = 'v1';
    Completer<void>? cookieGate;
    SvgImageCookies.configureForTesting((uri) async {
      await cookieGate?.future;
      if (uri.host == 'gate.test') {
        return [
          CookieFullInfo(
            name: 'sid',
            value: cookieValue,
            domain: 'gate.test',
            path: '/',
            isSecure: true,
            sameSite: 'none',
            isPartitioned: false,
          ),
        ];
      }
      return const [];
    });

    const url = 'https://gate.test/card.svg';
    final keepAliveSession = Object();

    await pump(
      tester,
      SvgPresentationScope(
        session: keepAliveSession,
        child: const DiscourseSvgView(key: ValueKey('g1'), url: url),
      ),
    );
    await waitVersion(tester, 0);
    expect(server.requests, 1);

    // 1. 触发恢复走异步 Cookie 核验并卡在门闩；期间清缓存，放行后必须返回 stale 并重拉新版而非卡死占位。
    SvgImageCookies.invalidate();
    cookieGate = Completer<void>();
    await pump(tester, const SizedBox.shrink());
    await pump(
      tester,
      SvgPresentationScope(
        session: keepAliveSession,
        child: const DiscourseSvgView(key: ValueKey('g2'), url: url),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    server.version = 1;
    await tester.runAsync(() => BlobImageCache.clearAll());
    cookieGate.complete();
    cookieGate = null;
    await waitVersion(tester, 1);
    expect(server.requests, 2);

    // 2. 内存压力直接替换 Expando：即使继续沿用同一个保活 session token，旧映射也已被释放。
    await pump(tester, const SizedBox.shrink());
    tester.binding.handleMemoryPressure();
    server.version = 2;
    await pump(
      tester,
      SvgPresentationScope(
        session: keepAliveSession,
        child: const DiscourseSvgView(key: ValueKey('g3'), url: url),
      ),
    );
    await waitVersion(tester, 2);
    expect(server.requests, 3);
    await finish(tester);
  });

  testWidgets('逐跳核验中途再次 invalidate 会丢弃跨代次临时结果并按新身份重拉', (tester) async {
    var targetCookie = 'u1';
    var targetReqs = 0;
    Completer<void>? hop1Gate;
    SvgImageCookies.configureForTesting((uri) async {
      if (uri.host == 'hop-target.test') {
        await hop1Gate?.future;
        return [
          CookieFullInfo(
            name: 'sid',
            value: targetCookie,
            domain: 'hop-target.test',
            path: '/',
            isSecure: true,
            sameSite: 'none',
            isPartitioned: false,
          ),
        ];
      }
      return const [];
    });

    final redirectDio = Dio();
    redirectDio.interceptors.add(RedirectInterceptor(redirectDio));
    redirectDio.httpClientAdapter = _CallbackAdapter((options) async {
      if (options.uri.host == 'hop-entry.test') {
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['https://hop-target.test/badge.svg'],
          },
        );
      }
      targetReqs++;
      final cookie = options.headers['Cookie']?.toString() ?? '';
      final w = cookie.contains('u2') ? 94 : 84;
      return ResponseBody.fromBytes(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" width="$w" height="60" '
          'viewBox="0 0 $w 60"><rect width="$w" height="60" fill="purple"/></svg>',
        ),
        200,
        headers: {
          'cache-control': ['no-store'],
        },
      );
    });
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(redirectDio, redirectDio),
    );

    const url = 'https://hop-entry.test/go.svg';
    await pump(
      tester,
      SvgPresentationScope(
        key: const ValueKey('hop-1'),
        session: Object(),
        child: const DiscourseSvgView(url: url),
      ),
    );
    await waitFor(
      tester,
      () => image().evaluate().isNotEmpty && shown(tester).width == 84,
    );
    expect(targetReqs, 1);

    // 触发一次 invalidate，让恢复跨跳核验在 hop-target.test 处挂起；
    // 挂起期间再次切换身份并 invalidate，放行后绝不能返回跨代次旧结果，必须重拉拿到 u2 (94px)。
    SvgImageCookies.invalidate();
    hop1Gate = Completer<void>();
    await pump(
      tester,
      SvgPresentationScope(
        key: const ValueKey('hop-2'),
        session: Object(),
        child: const DiscourseSvgView(url: url),
      ),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    targetCookie = 'u2';
    SvgImageCookies.invalidate();
    hop1Gate.complete();
    hop1Gate = null;

    await waitFor(
      tester,
      () => image().evaluate().isNotEmpty && shown(tester).width == 94,
    );
    expect(targetReqs, 2);
    await finish(tester);
  });

  testWidgets('AnimatedSvgView 同 sourceUrl 连续 A->B->C 更新期间保留旧过渡帧并最终交付新版 C', (
    tester,
  ) async {
    String animSvg(String color, int w) =>
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 $w 40" width="$w" height="40">'
        '<rect x="0" y="0" width="$w" height="40" fill="$color">'
        '<animate attributeName="opacity" values="1;0.9;1" dur="2s" repeatCount="indefinite"/>'
        '</rect></svg>';

    const url = 'https://cards.test/anim-abc.svg';
    final srcA = animSvg('#ef4444', 80);
    final srcB = animSvg('#22c55e', 84);
    final srcC = animSvg('#3b82f6', 88);

    await pump(
      tester,
      AnimatedSvgView(
        svgSource: srcA,
        sourceUrl: url,
        inlineAutoPlay: false,
        cacheToDisk: false,
      ),
    );
    // 等待 A 首帧快照就绪并校验其像素确为红色 (#ef4444)
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 260)),
    );
    await tester.pump();
    await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    final imageA = tester.widget<RawImage>(find.byType(RawImage)).image!;
    Future<List<int>> centerRgba(ui.Image img) async {
      final data = await tester.runAsync(
        () => img.toByteData(format: ui.ImageByteFormat.rawRgba),
      );
      final bytes = data!.buffer.asUint8List();
      final cx = img.width ~/ 2;
      final cy = img.height ~/ 2;
      final offset = (cy * img.width + cx) * 4;
      return bytes.sublist(offset, offset + 4);
    }

    final rgbaA = await centerRgba(imageA);
    expect(rgbaA[0], greaterThan(200));
    expect(rgbaA[2], lessThan(80));

    // 连续触发 A -> B -> C：B 尚未就绪时继续切换到 C，期间仍保留旧过渡帧 A（不闪空白占位）。
    await pump(
      tester,
      AnimatedSvgView(
        svgSource: srcB,
        sourceUrl: url,
        inlineAutoPlay: false,
        cacheToDisk: false,
      ),
    );
    expect(find.byType(RawImage), findsOneWidget);
    await pump(
      tester,
      AnimatedSvgView(
        svgSource: srcC,
        sourceUrl: url,
        inlineAutoPlay: false,
        cacheToDisk: false,
      ),
    );
    expect(find.byType(RawImage), findsOneWidget);

    // 最终交付 C 的新首帧快照：推进 FakeAsync 时钟触发 C 的 180ms 离屏首帧 arm timer，
    // 按实际中心像素断言由红变为蓝 (#3b82f6)，不能仅靠 handle 身份。
    List<int> rgbaC = const [0, 0, 0, 0];
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 40));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump();
      if (find.byType(RawImage).evaluate().isEmpty) continue;
      final currentImg = tester.widget<RawImage>(find.byType(RawImage)).image!;
      rgbaC = await centerRgba(currentImg);
      if (rgbaC[2] > 200 && rgbaC[0] < 100) break;
    }
    expect(rgbaC[2], greaterThan(200), reason: '最终渲染像素必须为新版 C 的蓝色');
    expect(rgbaC[0], lessThan(100));
    await finish(tester);
  });

  testWidgets('已有缓存时显式传入新 initialBytes 优先展示，且私有图到期撞上失败刷新立即撤下旧图', (tester) async {
    var cookieValue = 'p1';
    var expiresAt = DateTime.now().add(const Duration(milliseconds: 260));
    SvgImageCookies.configureForTesting((uri) async {
      if (uri.host == 'race-expire.test') {
        return [
          CookieFullInfo(
            name: 'sid',
            value: cookieValue,
            domain: 'race-expire.test',
            path: '/',
            isSecure: true,
            sameSite: 'none',
            isPartitioned: false,
            expiresMillis: expiresAt.millisecondsSinceEpoch,
          ),
        ];
      }
      return const [];
    });

    // 1. 先缓存一条公开图，再在同一 session 下挂载显式传入新 initialBytes 的视图，应优先显示新字节 (96px)。
    const cachedUrl = 'https://cards.test/override-initial.svg';
    final sess = Object();
    await pump(
      tester,
      SvgPresentationScope(
        session: sess,
        child: const DiscourseSvgView(key: ValueKey('orig'), url: cachedUrl),
      ),
    );
    await waitVersion(tester, 0);
    expect(shown(tester).width, 80);

    final overrideBytes = Uint8List.fromList(
      utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" width="96" height="60" '
        'viewBox="0 0 96 60"><rect width="96" height="60" fill="teal"/></svg>',
      ),
    );
    await pump(
      tester,
      SvgPresentationScope(
        session: sess,
        child: DiscourseSvgView(
          key: const ValueKey('override'),
          url: cachedUrl,
          initialBytes: overrideBytes,
        ),
      ),
    );
    await waitFor(
      tester,
      () => image().evaluate().isNotEmpty && shown(tester).width == 96,
    );

    // 2. 私有图自然到期同时主动刷新失败：不得保留已过期私有旧图。
    const privUrl = 'https://race-expire.test/me.svg';
    await pump(
      tester,
      SvgPresentationScope(
        session: Object(),
        child: const DiscourseSvgView(url: privUrl, errorBuilder: _broken),
      ),
    );
    await waitVersion(tester, 0);

    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 320)),
    );
    cookieValue = 'p2';
    expiresAt = DateTime.now().add(const Duration(minutes: 5));
    server.fail = true;
    revision.value++;
    await tester.pump();
    await waitFor(tester, () => find.text('失败').evaluate().isNotEmpty);
    expect(image(), findsNothing);
    await finish(tester);
  });

  testWidgets('写盘挂起时遇到带 Set-Cookie 的 304 绝不把旧 200 匿名 trace 写入共享池', (
    tester,
  ) async {
    final writeStarted = Completer<void>();
    final releaseWrite = Completer<void>();
    var writeBlockedOnce = false;
    var reqCount = 0;

    final dio = Dio();
    dio.interceptors.add(RedirectInterceptor(dio));
    dio.httpClientAdapter = _CallbackAdapter((options) async {
      reqCount++;
      if (reqCount == 1) {
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
            'viewBox="0 0 80 60"><rect width="80" height="60" fill="blue"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['public, max-age=3600'],
            'etag': ['"v1"'],
          },
        );
      }
      if (reqCount == 2) {
        return ResponseBody.fromString(
          '',
          304,
          headers: {
            'cache-control': ['public, max-age=3600'],
            'set-cookie': ['sid=secret; Path=/; Secure'],
          },
        );
      }
      return ResponseBody.fromBytes(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" width="94" height="60" '
          'viewBox="0 0 94 60"><rect width="94" height="60" fill="green"/></svg>',
        ),
        200,
        headers: {
          'cache-control': ['no-store'],
        },
      );
    });

    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(dio, dio),
      beforeWrite: () async {
        if (!writeBlockedOnce) {
          writeBlockedOnce = true;
          if (!writeStarted.isCompleted) writeStarted.complete();
          await releaseWrite.future;
        }
      },
    );

    try {
      const url = 'https://pending-304.test/badge.svg';
      final post1Session = Object();
      await pump(
        tester,
        SvgPresentationScope(
          key: const ValueKey('post-pending-1'),
          session: post1Session,
          revision: 0,
          child: const DiscourseSvgView(url: url),
        ),
      );
      await waitFor(
        tester,
        () => image().evaluate().isNotEmpty && shown(tester).width == 80,
      );
      await waitFor(tester, () => writeStarted.isCompleted);
      expect(reqCount, 1);

      // 首次 200 写盘仍在挂起（BlobImageCache.read 将返回带旧 200 匿名 trace 的 pending.bytes）：
      // 此时主动刷新（revision 0 -> 1）收到带 Set-Cookie 的 304。
      final policyBefore304 = BlobImageCache.svgPolicy(
        BlobImageCache.contentBucket,
        url,
      );
      expect(policyBefore304, isNotNull);
      expect(policyBefore304!.noStore, isFalse);
      final revBefore304 = SvgImageCookies.urlRevocationOf(url);
      await pump(
        tester,
        SvgPresentationScope(
          key: const ValueKey('post-pending-1'),
          session: post1Session,
          revision: 1,
          child: const DiscourseSvgView(url: url),
        ),
      );
      await waitFor(
        tester,
        () => reqCount >= 2 && SvgImageCookies.urlRevocationOf(url) > revBefore304,
      );
      // 断言仍处于释放写盘之前的阻塞窗口（Blob 层尚未替换活动策略对象），
      // 且旧策略已随 URL 撤销代次推进实时转为 noStore。
      expect(
        identical(
          BlobImageCache.svgPolicy(BlobImageCache.contentBucket, url),
          policyBefore304,
        ),
        isTrue,
      );
      expect(policyBefore304.noStore, isTrue);

      // 就在释放写盘之前，另一帖子打开同一 URL：
      // 旧 200 共享条目必须已被 urlRevocation 同步撤销，绝不可从全局共享池恢复展示旧图。
      await pump(
        tester,
        Column(
          children: [
            SvgPresentationScope(
              key: const ValueKey('post-pending-1'),
              session: post1Session,
              revision: 1,
              child: const DiscourseSvgView(url: url),
            ),
            SvgPresentationScope(
              key: const ValueKey('post-pending-mid'),
              session: Object(),
              revision: 0,
              child: const DiscourseSvgView(url: url),
            ),
          ],
        ),
      );
      for (var i = 0; i < 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 15)),
        );
        await tester.pump(const Duration(milliseconds: 15));
      }
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('post-pending-mid')),
          matching: image(),
        ),
        findsNothing,
        reason: '不安全 304 已返回但旧 200 写盘尚未释放时，另一帖子绝不可从全局池命中旧条目',
      );

      // 现在释放写盘，等 304 彻底替换为新 noStore 策略、退出 _inflight 并完成删盘。
      releaseWrite.complete();
      await waitFor(
        tester,
        () {
          final current = BlobImageCache.svgPolicy(
            BlobImageCache.contentBucket,
            url,
          );
          return !identical(current, policyBefore304) &&
              current?.noStore == true;
        },
      );
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(
        await tester.runAsync(
          () => BlobImageCache.read(BlobImageCache.contentBucket, url),
        ),
        isNull,
      );

      // 下一帖子打开同一 URL：绝不能复用被 304 Set-Cookie 污染的旧 200 共享条目，必须发起第 3 次请求。
      await pump(
        tester,
        SvgPresentationScope(
          key: const ValueKey('post-pending-2'),
          session: Object(),
          revision: 0,
          child: const DiscourseSvgView(url: url),
        ),
      );
      await waitFor(
        tester,
        () => reqCount >= 3,
        reason: () =>
            'reqCount=$reqCount, hasImg=${image().evaluate().isNotEmpty}, '
            'width=${image().evaluate().isNotEmpty ? shown(tester).width : null}, '
            'policy=${BlobImageCache.svgPolicy(BlobImageCache.contentBucket, url)?.cacheControl}',
      );
      await waitFor(
        tester,
        () => image().evaluate().isNotEmpty && shown(tester).width == 94,
      );
      expect(reqCount, 3);
    } finally {
      if (!releaseWrite.isCompleted) releaseWrite.complete();
      await finish(tester);
    }
  });

  testWidgets('SvgSniffFallback 不把 image/svg+xml 异常页判为 SVG，且同 URL 并发嗅探受共享版本约束', (
    tester,
  ) async {
    final siblingReqStarted = Completer<void>();
    final siblingGate = Completer<void>();
    var siblingReqCount = 0;
    final dio = Dio();
    dio.httpClientAdapter = _CallbackAdapter((options) async {
      if (options.uri.host == 'mime-err-sniff.test') {
        return ResponseBody.fromBytes(
          utf8.encode('<html>502 Bad Gateway</html>'),
          200,
          headers: {
            'content-type': ['image/svg+xml'],
            'cache-control': ['public, max-age=3600'],
          },
        );
      }
      siblingReqCount++;
      if (siblingReqCount == 1) {
        if (!siblingReqStarted.isCompleted) siblingReqStarted.complete();
        await siblingGate.future;
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40"/>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
          },
        );
      }
      return ResponseBody.fromBytes(
        [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
        200,
        headers: {
          'cache-control': ['no-store'],
        },
      );
    });
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(dio, dio),
    );

    try {
      // 1. image/svg+xml MIME 错页（已被下载层 markSvgMimeResponse 标记以走 no-store 门禁）：
      // 显示层嗅探仅认真实 SVG 正文，必须落入 brokenBuilder 且绝不写入全局 _verdicts。
      const mimeErrUrl = 'https://mime-err-sniff.test/card';
      await pump(
        tester,
        SvgSniffFallback(
          url: mimeErrUrl,
          placeholderBuilder: (_) => const Text('嗅探中'),
          brokenBuilder: (_) => const Text('MIME错页破图'),
        ),
      );
      await waitFor(
        tester,
        () => find.text('MIME错页破图').evaluate().isNotEmpty,
      );
      expect(find.byType(DiscourseSvgView), findsNothing);
      await pump(tester, const SizedBox.shrink());
      await pump(
        tester,
        SvgSniffFallback(
          key: const ValueKey('mime-err-second'),
          url: mimeErrUrl,
          placeholderBuilder: (_) => const Text('嗅探中'),
          brokenBuilder: (_) => const Text('MIME错页破图'),
        ),
      );
      await waitFor(
        tester,
        () => find.text('MIME错页破图').evaluate().isNotEmpty,
      );
      expect(find.byType(DiscourseSvgView), findsNothing);

      // 2. 同 URL 两个同时挂载的 SvgSniffFallback：
      // A 的嗅探挂起且将来返回 SVG；B 传入显式 PNG initialBytes 推进同 URL 共享版本；
      // 放行 A 后，A 不得写回肯定 verdict 也不得切回 SVG，后续 C 挂载必须重新嗅探并走破图占位。
      const siblingUrl = 'https://sibling-sniff.test/asset';
      final pngBytes = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
      ]);
      await pump(
        tester,
        Column(
          children: [
            SvgSniffFallback(
              key: const ValueKey('sniff-a'),
              url: siblingUrl,
              placeholderBuilder: (_) => const Text('A嗅探中'),
              brokenBuilder: (_) => const Text('A非SVG'),
            ),
          ],
        ),
      );
      await waitFor(tester, () => siblingReqStarted.isCompleted);

      await pump(
        tester,
        Column(
          children: [
            SvgSniffFallback(
              key: const ValueKey('sniff-a'),
              url: siblingUrl,
              placeholderBuilder: (_) => const Text('A嗅探中'),
              brokenBuilder: (_) => const Text('A非SVG'),
            ),
            SvgSniffFallback(
              key: const ValueKey('sniff-b'),
              url: siblingUrl,
              initialBytes: pngBytes,
              placeholderBuilder: (_) => const Text('B嗅探中'),
              brokenBuilder: (_) => const Text('B非SVG'),
            ),
          ],
        ),
      );
      expect(find.text('B非SVG'), findsOneWidget);

      siblingGate.complete();
      await waitFor(
        tester,
        () => find.text('A非SVG').evaluate().isNotEmpty,
      );
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(DiscourseSvgView), findsNothing);

      await pump(tester, const SizedBox.shrink());
      await pump(
        tester,
        SvgSniffFallback(
          key: const ValueKey('sniff-c'),
          url: siblingUrl,
          placeholderBuilder: (_) => const Text('C嗅探中'),
          brokenBuilder: (_) => const Text('C非SVG'),
        ),
      );
      await waitFor(
        tester,
        () => siblingReqCount >= 2 && find.text('C非SVG').evaluate().isNotEmpty,
      );
      expect(find.byType(DiscourseSvgView), findsNothing);
    } finally {
      if (!siblingGate.isCompleted) siblingGate.complete();
      await finish(tester);
    }
  });

  testWidgets('过时嗅探不污染全局 verdict，且显式非 SVG 字节清除旧肯定记录', (tester) async {
    final firstReqStarted = Completer<void>();
    final sniffGate = Completer<void>();
    var reqCount = 0;
    final dio = Dio();
    dio.httpClientAdapter = _CallbackAdapter((options) async {
      reqCount++;
      if (reqCount == 1) {
        if (!firstReqStarted.isCompleted) firstReqStarted.complete();
        await sniffGate.future;
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40"/>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
          },
        );
      }
      return ResponseBody.fromBytes(
        [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A],
        200,
        headers: {
          'cache-control': ['no-store'],
        },
      );
    });
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(dio, dio),
    );

    try {
      const url = 'https://stale-sniff.test/asset';
      final pngBytes = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
      ]);

      await pump(
        tester,
        SvgSniffFallback(
          url: url,
          placeholderBuilder: (_) => const Text('加载中'),
          brokenBuilder: (_) => const Text('非SVG占位'),
        ),
      );
      await waitFor(tester, () => firstReqStarted.isCompleted);

      // 首次嗅探挂起期间传入显式非 SVG 字节 -> 切入非 SVG 占位。
      await pump(
        tester,
        SvgSniffFallback(
          url: url,
          initialBytes: pngBytes,
          placeholderBuilder: (_) => const Text('加载中'),
          brokenBuilder: (_) => const Text('非SVG占位'),
        ),
      );
      expect(find.text('非SVG占位'), findsOneWidget);

      // 放行旧嗅探（返回 SVG），等待第 1 次下载彻底完成退出 _inflight：
      // 因 revision 已过期，不得切回 SVG 也不得写入全局 _verdicts。
      sniffGate.complete();
      await waitFor(
        tester,
        () => BlobImageCache.svgPolicy(BlobImageCache.contentBucket, url) != null,
      );
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.text('非SVG占位'), findsOneWidget);
      expect(find.byType(DiscourseSvgView), findsNothing);

      // 不带字节重新挂载同一 URL：应发起第 2 次请求并按 PNG 响应走非 SVG 占位，绝不命中过时 SVG verdict。
      await pump(tester, const SizedBox.shrink());
      await pump(
        tester,
        SvgSniffFallback(
          key: const ValueKey('recheck-sniff'),
          url: url,
          placeholderBuilder: (_) => const Text('加载中'),
          brokenBuilder: (_) => const Text('非SVG占位'),
        ),
      );
      await waitFor(
        tester,
        () => reqCount >= 2 && find.text('非SVG占位').evaluate().isNotEmpty,
        reason: () =>
            'reqCount=$reqCount, hasLoading=${find.text('加载中').evaluate().isNotEmpty}, '
            'hasSvgView=${find.byType(DiscourseSvgView).evaluate().isNotEmpty}, '
            'hasImg=${image().evaluate().isNotEmpty}',
      );
      expect(find.byType(DiscourseSvgView), findsNothing);
      expect(image(), findsNothing);
    } finally {
      if (!sniffGate.isCompleted) sniffGate.complete();
      await finish(tester);
    }
  });

  testWidgets('失效重试清理旧在途句柄并发出全新请求，不复用刚判死的 Future', (tester) async {
    var reqCount = 0;
    var clearedDuringVerify = false;
    var cookieExpiry = DateTime.now().add(const Duration(minutes: 5));
    final req2Started = Completer<void>();
    final req2Gate = Completer<void>();
    final dio = Dio();
    dio.interceptors.add(RedirectInterceptor(dio));
    dio.httpClientAdapter = _CallbackAdapter((options) async {
      reqCount++;
      if (reqCount == 1) {
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
            'viewBox="0 0 80 60"><rect width="80" height="60" fill="blue"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
          },
        );
      }
      if (reqCount == 2) {
        if (!req2Started.isCompleted) req2Started.complete();
        // 挂起第 2 次响应直到真实墙钟超过短命 cookieExpiry，
        // 确保交付到 _load 时必然进入 _verifyEntryHops(entry, refresh: true)。
        await req2Gate.future;
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="88" height="60" '
            'viewBox="0 0 88 60"><rect width="88" height="60" fill="orange"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
          },
        );
      }
      return ResponseBody.fromBytes(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" width="96" height="60" '
          'viewBox="0 0 96 60"><rect width="96" height="60" fill="green"/></svg>',
        ),
        200,
        headers: {
          'cache-control': ['no-store'],
        },
      );
    });
    SvgImageCookies.configureForTesting((uri) async {
      if (uri.host != 'dead-retry.test') return const [];
      if (reqCount == 2 && !clearedDuringVerify) {
        // 在第 2 次响应交付阶段的 _verifyEntryHops 中清空缓存（不改动任何 revision/generation），
        // 使 _isEntryCurrentForDisplay(entry2) 返回 false 且递归重试前的 flightKey 100% 相同。
        clearedDuringVerify = true;
        cookieExpiry = DateTime.now().add(const Duration(minutes: 5));
        await BlobImageCache.clearAll();
      }
      return [
        CookieFullInfo(
          name: 'sid',
          value: 'tok-same',
          domain: 'dead-retry.test',
          path: '/',
          expiresMillis: cookieExpiry.millisecondsSinceEpoch,
          isSecure: true,
          sameSite: 'none',
          isPartitioned: false,
        ),
      ];
    });
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(dio, dio),
    );

    try {
      const url = 'https://dead-retry.test/badge.svg';
      await pump(
        tester,
        const DiscourseSvgView(url: url, errorBuilder: _broken),
      );
      await waitFor(
        tester,
        () => image().evaluate().isNotEmpty && shown(tester).width == 80,
      );

      // 让第 2 次请求获取的 Cookie 在 80ms 后自然到期（不改 cookieRevision/generation）。
      cookieExpiry = DateTime.now().add(const Duration(milliseconds: 80));
      revision.value++;
      await tester.pump();
      await waitFor(tester, () => req2Started.isCompleted);
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 120)),
      );
      req2Gate.complete();
      await waitFor(
        tester,
        () => image().evaluate().isNotEmpty && shown(tester).width == 96,
        reason: () =>
            'reqCount=$reqCount, cleared=$clearedDuringVerify, '
            'width=${image().evaluate().isNotEmpty ? shown(tester).width : null}',
      );
      expect(clearedDuringVerify, isTrue);
      expect(reqCount, 3);
    } finally {
      if (!req2Gate.isCompleted) req2Gate.complete();
      await finish(tester);
    }
  });

  testWidgets(
    '跨桶收到带 Set-Cookie 响应撤销 URL 后，content 桶旧磁盘条目不得恢复共享且下一帖必须重发网络请求',
    (tester) async {
      var reqCount = 0;
      final dio = Dio();
      dio.interceptors.add(SvgImageCookieInterceptor());
      dio.interceptors.add(RedirectInterceptor(dio));
      dio.httpClientAdapter = _CallbackAdapter((options) async {
        reqCount++;
        if (reqCount == 1) {
          return ResponseBody.fromBytes(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
              'viewBox="0 0 80 60"><rect width="80" height="60" fill="blue"/></svg>',
            ),
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
              'etag': ['"cross-v1"'],
            },
          );
        }
        if (reqCount == 2) {
          // original 桶请求同一 URL 收到带 Set-Cookie 响应，撤销该 URL 共享资格。
          return ResponseBody.fromBytes(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" width="88" height="60" '
              'viewBox="0 0 88 60"><rect width="88" height="60" fill="purple"/></svg>',
            ),
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
              'set-cookie': ['sid=cross-bucket; Path=/; Secure'],
            },
          );
        }
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="98" height="60" '
            'viewBox="0 0 98 60"><rect width="98" height="60" fill="green"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
          },
        );
      });
      await BlobImageCache.configureForTesting(
        root: directory,
        client: DioHttpClient.withClients(dio, dio),
      );

      try {
        const url = 'https://cross-bucket-revoke.test/badge.svg';
        // 1. 帖子 1 经 content 桶下载并落盘新鲜公开副本。
        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('cb-post-1'),
            session: Object(),
            child: const DiscourseSvgView(url: url),
          ),
        );
        await waitFor(
          tester,
          () => image().evaluate().isNotEmpty && shown(tester).width == 80,
        );
        // 推进真实 IO 与 FakeAsync 微任务直至 content 桶图片与 .http.json 均原子落盘。
        var contentFileReady = false;
        Object? contentFileError;
        unawaited(
          BlobImageCache.getFile(BlobImageCache.contentBucket, url).then(
            (_) => contentFileReady = true,
            onError: (Object err) => contentFileError = err,
          ),
        );
        await waitFor(
          tester,
          () => contentFileReady || contentFileError != null,
          reason: () => 'contentFileError=$contentFileError',
        );
        expect(contentFileError, isNull);
        expect(contentFileReady, isTrue);
        expect(reqCount, 1);

        // 2. original 桶拉取同一 URL 收到带 Set-Cookie 响应，推进 URL 撤销代次。
        final revBefore = SvgImageCookies.urlRevocationOf(url);
        var originalFetchDone = false;
        Object? originalFetchError;
        unawaited(
          BlobImageCache.fetch(BlobImageCache.originalBucket, url).then(
            (_) => originalFetchDone = true,
            onError: (Object err) => originalFetchError = err,
          ),
        );
        await waitFor(
          tester,
          () => originalFetchDone || originalFetchError != null,
          reason: () => 'originalFetchError=$originalFetchError',
        );
        expect(originalFetchError, isNull);
        expect(reqCount, 2);
        expect(SvgImageCookies.urlRevocationOf(url), greaterThan(revBefore));
        expect(
          await tester.runAsync(
            () => BlobImageCache.contains(BlobImageCache.contentBucket, url),
          ),
          isTrue,
          reason: '撤销发生时 content 桶磁盘上仍保留旧新鲜公开副本',
        );

        // 3. 帖子 2 打开同一 URL：必须强制走网络重验（发起第 3 次请求），
        // 绝不直接复用 content 桶旧磁盘副本并重新赋予当前撤销代次进入共享池。
        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('cb-post-2'),
            session: Object(),
            child: const DiscourseSvgView(url: url),
          ),
        );
        await waitFor(
          tester,
          () =>
              reqCount >= 3 &&
              image().evaluate().isNotEmpty &&
              shown(tester).width == 98,
          reason: () =>
              'reqCount=$reqCount, width=${image().evaluate().isNotEmpty ? shown(tester).width : null}',
        );
        expect(reqCount, 3);
      } finally {
        await finish(tester);
      }
    },
  );

  testWidgets('签名无显式宽高且传零高占位时，记忆尺寸命中后冷启动重进与加载期间保持终态高度不跳动', (
    tester,
  ) async {
    final gate = Completer<void>();
    var reqCount = 0;
    final dio = Dio();
    dio.interceptors.add(SvgImageCookieInterceptor());
    dio.httpClientAdapter = _CallbackAdapter((options) async {
      reqCount++;
      if (reqCount >= 2) {
        await gate.future;
      }
      return ResponseBody.fromBytes(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" width="660" height="140" '
          'viewBox="0 0 660 140"><rect width="660" height="140" fill="teal">'
          '<animate attributeName="opacity" values="1;0.5;1" dur="8s" repeatCount="indefinite"/>'
          '</rect></svg>',
        ),
        200,
        headers: {
          'cache-control': ['no-store, max-age=0'],
        },
      );
    });
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(dio, dio),
    );

    try {
      const url = 'https://sig-height-stable.test/b/hero';
      Widget buildSig(Key boxKey) => SizedBox(
        width: 330,
        child: Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 150),
            child: SizedBox(
              key: boxKey,
              child: DiscourseImage(
                url: url,
                fit: BoxFit.scaleDown,
                placeholderBuilder: (_) => const SizedBox.shrink(),
                errorBuilder: (_) => const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );

      // 1. 首次加载：落位后应按 660:140 缩放到 330x70，并把自然尺寸记入 MediaGeometryMemo。
      const key1 = ValueKey('sig-box-1');
      await pump(tester, buildSig(key1));
      await waitFor(
        tester,
        () =>
            find.byType(AnimatedSvgView).evaluate().isNotEmpty &&
            tester.getSize(find.byKey(key1)).height > 60,
      );
      final settledHeight = tester.getSize(find.byKey(key1)).height;
      expect(settledHeight, closeTo(70.0, 0.5));

      // 2. 模拟冷启动/切账号清内存后再次挂载同一签名且网络挂起：
      // 哪怕 placeholderBuilder 是 SizedBox.shrink()，加载中仍必须直接预留精确 70px 高度，零 0->70 跳动。
      await pump(tester, const SizedBox.shrink());
      AuthSession().advance();
      const key2 = ValueKey('sig-box-2');
      await pump(tester, buildSig(key2));
      await tester.pump();
      expect(
        tester.getSize(find.byKey(key2)).height,
        closeTo(settledHeight, 0.5),
        reason: '命中 MediaGeometryMemo 后，加载阶段必须预留精确终态高度避免列表跳动',
      );

      gate.complete();
      await waitFor(
        tester,
        () => find.byType(AnimatedSvgView).evaluate().isNotEmpty,
      );
      expect(
        tester.getSize(find.byKey(key2)).height,
        closeTo(settledHeight, 0.5),
      );
    } finally {
      if (!gate.isCompleted) gate.complete();
      await finish(tester);
    }
  });

  testWidgets(
    '读盘期间跨桶收到 Set-Cookie 推进撤销代次时，当前帖子绝不展示旧磁盘图并自动重发网络重验',
    (tester) async {
      final readGateEntered = Completer<void>();
      final readGateRelease = Completer<void>();
      final originalEnteredAdapter = Completer<void>();
      final originalReleaseAdapter = Completer<void>();
      var pauseNextCookieRead = false;
      SvgImageCookies.configureForTesting((_) async {
        if (pauseNextCookieRead) {
          pauseNextCookieRead = false;
          if (!readGateEntered.isCompleted) readGateEntered.complete();
          await readGateRelease.future;
        }
        return const <CookieFullInfo>[];
      });

      var reqCount = 0;
      final adapter = _CallbackAdapter((options) async {
        reqCount++;
        if (reqCount == 1) {
          // 帖子 1 经 content 桶下载并落盘新鲜公开单跳副本（width=80）。
          return ResponseBody.fromBytes(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
              'viewBox="0 0 80 60"><rect width="80" height="60" fill="blue"/></svg>',
            ),
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
            },
          );
        }
        if (reqCount == 2) {
          // original 桶在途等待，待帖子 2 进入读盘挂起后再返回带 Set-Cookie 的响应推进撤销代次。
          if (!originalEnteredAdapter.isCompleted) {
            originalEnteredAdapter.complete();
          }
          await originalReleaseAdapter.future;
          return ResponseBody.fromBytes(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" width="88" height="60" '
              'viewBox="0 0 88 60"><rect width="88" height="60" fill="purple"/></svg>',
            ),
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
              'set-cookie': ['sid=interleave-revoke; Path=/; Secure'],
            },
          );
        }
        // 帖子 2 判死旧磁盘字节后重发第 3 次网络重验，返回新图（width=98）。
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="98" height="60" '
            'viewBox="0 0 98 60"><rect width="98" height="60" fill="green"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
          },
        );
      });
      final cdnDio = Dio()..httpClientAdapter = adapter;
      final svgDio = Dio()
        ..interceptors.add(SvgImageCookieInterceptor())
        ..httpClientAdapter = adapter;
      await BlobImageCache.configureForTesting(
        root: directory,
        client: DioHttpClient.withClients(cdnDio, svgDio),
      );

      try {
        const url = 'https://cross-bucket-interleave.test/b/badge';

        // 1. 帖子 1 下载并原子落盘 content 桶新鲜公开副本。
        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('interleave-post-1'),
            session: Object(),
            child: const DiscourseSvgView(url: url),
          ),
        );
        await waitFor(
          tester,
          () => image().evaluate().isNotEmpty && shown(tester).width == 80,
        );
        var contentFileReady = false;
        Object? contentFileError;
        unawaited(
          BlobImageCache.getFile(BlobImageCache.contentBucket, url).then(
            (_) => contentFileReady = true,
            onError: (Object err) => contentFileError = err,
          ),
        );
        await waitFor(
          tester,
          () => contentFileReady || contentFileError != null,
          reason: () => 'contentFileError=$contentFileError',
        );
        expect(contentFileError, isNull);
        expect(reqCount, 1);

        // 2. 先让 original 桶的同 URL 请求发出并在网络响应处挂起，
        //    再清内存池、使帖子 2 卡在 content 桶读盘后的 Cookie 读取门闩，复现读盘期间撤销交错窗口。
        await pump(tester, const SizedBox.shrink());
        AuthSession().advance();
        final revBefore = SvgImageCookies.urlRevocationOf(url);
        var originalDone = false;
        Object? originalErr;
        unawaited(
          BlobImageCache.fetch(BlobImageCache.originalBucket, url).then(
            (_) => originalDone = true,
            onError: (Object err) => originalErr = err,
          ),
        );
        await waitFor(tester, () => originalEnteredAdapter.isCompleted);

        // 刷新 Cookie 读取缓存使帖子 2 重新进入门闩（不切 AuthSession，以免 original 在途请求按切号中止）。
        SvgImageCookies.invalidate();
        pauseNextCookieRead = true;

        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('interleave-post-2'),
            session: Object(),
            child: const DiscourseSvgView(url: url),
          ),
        );
        await waitFor(tester, () => readGateEntered.isCompleted);

        // 3. 在帖子 2 读盘挂起期间，放行 original 桶收到带 Set-Cookie 响应并立即推进撤销代次。
        originalReleaseAdapter.complete();
        await waitFor(
          tester,
          () =>
              (reqCount >= 2 &&
                  SvgImageCookies.urlRevocationOf(url) > revBefore) ||
              originalErr != null,
          reason: () =>
              'reqCount=$reqCount, rev=${SvgImageCookies.urlRevocationOf(url)}, originalErr=$originalErr',
        );
        expect(originalErr, isNull);
        expect(reqCount, 2);
        expect(SvgImageCookies.urlRevocationOf(url), greaterThan(revBefore));

        // 4. 放行帖子 2 读盘：即使 content 桶同步返回旧磁盘字节(width=80)，
        // 兜底分支保留旧撤销代次并被 _isEntryAlive 判死，绝不展示 80 而是重发第 3 次请求展示 98。
        readGateRelease.complete();
        var sawStaleWidth = false;
        await waitFor(
          tester,
          () {
            if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
              sawStaleWidth = true;
            }
            return originalDone &&
                reqCount >= 3 &&
                image().evaluate().isNotEmpty &&
                shown(tester).width == 98;
          },
          reason: () =>
              'originalDone=$originalDone, reqCount=$reqCount, width=${image().evaluate().isNotEmpty ? shown(tester).width : null}',
        );
        expect(sawStaleWidth, isFalse, reason: '读盘期间发生撤销后绝不能向当前帖子展示旧磁盘图');
        expect(reqCount, 3);
      } finally {
        if (!originalReleaseAdapter.isCompleted) {
          originalReleaseAdapter.complete();
        }
        if (!readGateRelease.isCompleted) readGateRelease.complete();
        await finish(tester);
      }
    },
  );

  testWidgets(
    '乱序完成的旧响应被拒绝时，绝不覆写 MediaGeometryMemo 中已被新响应确立的尺寸',
    (tester) async {
      var activeCookie = 'u1';
      SvgImageCookies.configureForTesting(
        (_) async => <CookieFullInfo>[
          CookieFullInfo(
            name: 'sid',
            value: activeCookie,
            domain: 'oob-memo-order.test',
            path: '/',
            isSecure: true,
            sameSite: 'none',
            isPartitioned: false,
          ),
        ],
      );

      final req1Entered = Completer<void>();
      final req1Gate = Completer<void>();
      final req3Gate = Completer<void>();
      var blockNext = false;
      var reqCount = 0;
      final dio = Dio();
      dio.interceptors.add(SvgImageCookieInterceptor());
      dio.httpClientAdapter = _CallbackAdapter((options) async {
        reqCount++;
        final seq = reqCount;
        if (seq == 1) {
          if (!req1Entered.isCompleted) req1Entered.complete();
          await req1Gate.future;
          // 迟到的旧响应：尺寸 660x140（在 330px 宽下高 70px）。
          return ResponseBody.fromBytes(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" width="660" height="140" '
              'viewBox="0 0 660 140"><rect width="660" height="140" fill="red">'
              '<animate attributeName="opacity" values="1;0.5;1" dur="8s" repeatCount="indefinite"/>'
              '</rect></svg>',
            ),
            200,
            headers: {
              'cache-control': ['no-store, max-age=0'],
            },
          );
        }
        if (blockNext) {
          await req3Gate.future;
        }
        // 新响应：尺寸 660x70（在 330px 宽下高 35px）。
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="660" height="70" '
            'viewBox="0 0 660 70"><rect width="660" height="70" fill="green">'
            '<animate attributeName="opacity" values="1;0.5;1" dur="8s" repeatCount="indefinite"/>'
            '</rect></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store, max-age=0'],
          },
        );
      });
      await BlobImageCache.configureForTesting(
        root: directory,
        client: DioHttpClient.withClients(dio, dio),
      );

      try {
        // 使用 .svg 后缀，使不同身份(u1/u2)在 BlobImageCache 生成独立 inflightKey 并发飞行。
        const url = 'https://oob-memo-order.test/b/sig.svg';
        final session1 = Object();
        final session2 = Object();

        // 1. 身份 u1 发起请求 1（返回旧尺寸 660x140），挂在 req1Gate。
        await pump(
          tester,
          Column(
            children: [
              SvgPresentationScope(
                key: const ValueKey('oob-post-1'),
                session: session1,
                child: const DiscourseSvgView(url: url),
              ),
            ],
          ),
        );
        await waitFor(tester, () => req1Entered.isCompleted);

        // 2. 保持同一 AuthSession().generation 不变，仅切换 Cookie 到 u2 并 invalidate：
        // 这样旧请求 1 放行后能顺利通过下载层 AuthSession 校验并真实进入 _parseEntry，
        // 再在 _load() 的存活/凭据核验阶段被拒绝，真正验证解析阶段不覆写 MediaGeometryMemo。
        activeCookie = 'u2';
        SvgImageCookies.invalidate();
        await pump(
          tester,
          Column(
            children: [
              SvgPresentationScope(
                key: const ValueKey('oob-post-1'),
                session: session1,
                child: const DiscourseSvgView(url: url),
              ),
              SvgPresentationScope(
                key: const ValueKey('oob-post-2'),
                session: session2,
                child: const DiscourseSvgView(url: url),
              ),
            ],
          ),
        );
        await waitFor(
          tester,
          () => reqCount >= 2 && find.byType(AnimatedSvgView).evaluate().isNotEmpty,
        );

        // 3. 放行迟到的旧请求 1，确认其真实进入并完成 _parseEntry 后被 _load() 拒绝。
        final parsedBefore = DiscourseSvgView.debugParsedEntriesCount;
        req1Gate.complete();
        await waitFor(
          tester,
          () => DiscourseSvgView.debugParsedEntriesCount > parsedBefore,
        );
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }

        // 4. 清内存池后重新以零高占位挂载，断言加载期间锁定的高度仍为新尺寸 35px，绝不被旧响应 70px 污染。
        await pump(tester, const SizedBox.shrink());
        AuthSession().advance();
        blockNext = true;
        const boxKey = ValueKey('oob-check-box');
        await pump(
          tester,
          SizedBox(
            width: 330,
            child: Align(
              alignment: Alignment.centerLeft,
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 150),
                child: SizedBox(
                  key: boxKey,
                  child: DiscourseImage(
                    url: url,
                    fit: BoxFit.scaleDown,
                    placeholderBuilder: (_) => const SizedBox.shrink(),
                    errorBuilder: (_) => const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(
          tester.getSize(find.byKey(boxKey)).height,
          closeTo(35.0, 0.5),
          reason: '被拒绝的旧响应不应在解析阶段提前覆写 MediaGeometryMemo',
        );
        // 放行并等待本次在途测试请求落定，避免 finish() 切换回默认客户端时遗留 deadline 计时器。
        req3Gate.complete();
        await waitFor(
          tester,
          () => find.byType(AnimatedSvgView).evaluate().isNotEmpty,
        );
      } finally {
        if (!req1Gate.isCompleted) req1Gate.complete();
        if (!req3Gate.isCompleted) req3Gate.complete();
        await finish(tester);
      }
    },
  );

  testWidgets(
    '网络响应正文流读完前跨桶触发 Set-Cookie 撤销时，旧响应沿用请求代次、不展示、不落盘且不进入共享池',
    (tester) async {
      SvgImageCookies.configureForTesting(
        (_) async => const <CookieFullInfo>[],
      );

      final bodyStream = StreamController<Uint8List>();
      final firstChunkSent = Completer<void>();
      var reqCount = 0;
      final dio = Dio();
      dio.interceptors.add(SvgImageCookieInterceptor());
      dio.httpClientAdapter = _CallbackAdapter((options) async {
        reqCount++;
        if (reqCount == 1) {
          // 请求 1（content 桶）：先发送 200 响应头与首块正文，停在流中途等待并发撤销。
          bodyStream.add(
            Uint8List.fromList(
              utf8.encode(
                '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
                'viewBox="0 0 80 60">',
              ),
            ),
          );
          if (!firstChunkSent.isCompleted) firstChunkSent.complete();
          return ResponseBody(
            bodyStream.stream,
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
            },
          );
        }
        if (reqCount == 2) {
          // 请求 2（original 桶）：在请求 1 正文流未读完期间返回带 Set-Cookie 的 200，推进撤销代次。
          return ResponseBody.fromBytes(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" width="88" height="60" '
              'viewBox="0 0 88 60"><rect width="88" height="60" fill="purple"/></svg>',
            ),
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
              'set-cookie': ['sid=body-race-revoke; Path=/; Secure'],
            },
          );
        }
        // 请求 3（重验）：返回带 Set-Cookie 后最新的 no-store 内容（width=98）。
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="98" height="60" '
            'viewBox="0 0 98 60"><rect width="98" height="60" fill="green"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
          },
        );
      });
      await BlobImageCache.configureForTesting(
        root: directory,
        client: DioHttpClient.withClients(dio, dio),
      );

      try {
        const url = 'https://body-stream-revoke.test/badge.svg';

        // 1. 帖子 1 发起请求 1 并停在正文流中途（此时无需切换账号）。
        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('stream-post-1'),
            session: Object(),
            child: const DiscourseSvgView(url: url),
          ),
        );
        await waitFor(tester, () => firstChunkSent.isCompleted);
        expect(reqCount, 1);

        // 2. 在请求 1 正文流仍未读完时，original 桶完成带 Set-Cookie 响应并推进撤销代次。
        final revBefore = SvgImageCookies.urlRevocationOf(url);
        var originalDone = false;
        Object? originalErr;
        unawaited(
          BlobImageCache.fetch(BlobImageCache.originalBucket, url).then(
            (_) => originalDone = true,
            onError: (Object err) => originalErr = err,
          ),
        );
        await waitFor(
          tester,
          () => originalDone || originalErr != null,
          reason: () => 'originalErr=$originalErr',
        );
        expect(originalErr, isNull);
        expect(reqCount, 2);
        expect(SvgImageCookies.urlRevocationOf(url), greaterThan(revBefore));

        // 3. 放行请求 1 的剩余正文并关闭流：旧 200 必须沿用发请求时的旧撤销代次，
        // 不得落盘、不得展示 width=80、不得进入全局共享池，并自动发起第 3 次重验展示 98。
        bodyStream.add(
          Uint8List.fromList(
            utf8.encode('<rect width="80" height="60" fill="blue"/></svg>'),
          ),
        );
        await bodyStream.close();

        var sawStaleWidth = false;
        await waitFor(
          tester,
          () {
            if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
              sawStaleWidth = true;
            }
            return reqCount >= 3 &&
                image().evaluate().isNotEmpty &&
                shown(tester).width == 98;
          },
          reason: () =>
              'reqCount=$reqCount, width=${image().evaluate().isNotEmpty ? shown(tester).width : null}',
        );
        expect(sawStaleWidth, isFalse, reason: '正文晚到的旧响应绝不能向当前帖子展示');
        expect(reqCount, 3);
        expect(
          await tester.runAsync(
            () => BlobImageCache.contains(BlobImageCache.contentBucket, url),
          ),
          isFalse,
          reason: '在途期间已被撤销的旧 200 绝不能落盘到 content 桶',
        );

        // 4. 帖子 2 打开同一 URL：旧 80 未获得共享资格，仍走新鲜第 3 轮之后状态（绝不回退 80）。
        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('stream-post-2'),
            session: Object(),
            child: const DiscourseSvgView(url: url),
          ),
        );
        await waitFor(
          tester,
          () => image().evaluate().isNotEmpty && shown(tester).width == 98,
        );
        expect(shown(tester).width, 98);
      } finally {
        if (!bodyStream.isClosed) await bodyStream.close();
        await finish(tester);
      }
    },
  );

  testWidgets(
    '跨桶收到带 Set-Cookie 200 响应头但正文阻塞及断流时，放行旧桶前已推进代次，旧桶不展示不落盘并自动重验',
    (tester) async {
      SvgImageCookies.configureForTesting(
        (_) async => const <CookieFullInfo>[],
      );

      final streamA = StreamController<Uint8List>();
      final streamB = StreamController<Uint8List>();
      final streamAStarted = Completer<void>();
      final streamBHeadSent = Completer<void>();
      var reqCount = 0;
      final dio = Dio();
      dio.interceptors.add(SvgImageCookieInterceptor());
      dio.httpClientAdapter = _CallbackAdapter((options) async {
        reqCount++;
        if (reqCount == 1) {
          // A 桶（content）：发送 200 响应头与首块正文，停在流中途。
          streamA.add(
            Uint8List.fromList(
              utf8.encode(
                '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
                'viewBox="0 0 80 60">',
              ),
            ),
          );
          if (!streamAStarted.isCompleted) streamAStarted.complete();
          return ResponseBody(
            streamA.stream,
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
            },
          );
        }
        if (reqCount == 2) {
          // B 桶（original）：返回带 Set-Cookie 的 200 响应头，但正文完全阻塞并在随后断流。
          if (!streamBHeadSent.isCompleted) streamBHeadSent.complete();
          return ResponseBody(
            streamB.stream,
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
              'set-cookie': ['sid=head-only-revoke; Path=/; Secure'],
            },
          );
        }
        // A 桶判死后发起的第 3 次重验：返回最新内容（width=98）。
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="98" height="60" '
            'viewBox="0 0 98 60"><rect width="98" height="60" fill="green"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
          },
        );
      });
      await BlobImageCache.configureForTesting(
        root: directory,
        client: DioHttpClient.withClients(dio, dio),
      );

      try {
        const url = 'https://head-revoke-abort.test/badge.svg';

        // 1. A 桶开始加载并停在正文流中途。
        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('head-revoke-post-1'),
            session: Object(),
            child: const DiscourseSvgView(url: url),
          ),
        );
        await waitFor(tester, () => streamAStarted.isCompleted);
        expect(reqCount, 1);

        // 2. B 桶发出请求并收到带 Set-Cookie 的 200 响应头，但 streamB 正文完全阻塞。
        final revBefore = SvgImageCookies.urlRevocationOf(url);
        Object? bErr;
        unawaited(
          BlobImageCache.fetch(BlobImageCache.originalBucket, url).then(
            (_) {},
            onError: (Object err) => bErr = err,
          ),
        );
        await waitFor(tester, () => streamBHeadSent.isCompleted);

        // 关键断言：在 B 桶正文仍阻塞且尚未放行 A 桶之前，响应头阶段必须已立即推进 URL 撤销代次！
        await waitFor(
          tester,
          () => SvgImageCookies.urlRevocationOf(url) > revBefore,
          reason: () =>
              'B 桶响应头到达后应立即推进撤销代次: before=$revBefore, now=${SvgImageCookies.urlRevocationOf(url)}',
        );

        // 3. 让 B 桶断流失败（验证断流后已推进的撤销代次保持生效）。
        streamB.addError(StateError('aborted body stream'));
        await streamB.close();
        await waitFor(tester, () => bErr != null);
        expect(SvgImageCookies.urlRevocationOf(url), greaterThan(revBefore));

        // 4. 现在才放行 A 桶剩余正文：旧 200 必须因代次落伍判死、绝不展示 80、不落盘，并自动重发第 3 次请求展示 98。
        streamA.add(
          Uint8List.fromList(
            utf8.encode('<rect width="80" height="60" fill="blue"/></svg>'),
          ),
        );
        await streamA.close();

        var sawStaleWidth = false;
        await waitFor(
          tester,
          () {
            if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
              sawStaleWidth = true;
            }
            return reqCount >= 3 &&
                image().evaluate().isNotEmpty &&
                shown(tester).width == 98;
          },
          reason: () =>
              'reqCount=$reqCount, width=${image().evaluate().isNotEmpty ? shown(tester).width : null}',
        );
        expect(sawStaleWidth, isFalse);
        expect(reqCount, 3);
        expect(
          await tester.runAsync(
            () => BlobImageCache.contains(BlobImageCache.contentBucket, url),
          ),
          isFalse,
        );
      } finally {
        if (!streamA.isClosed) await streamA.close();
        if (!streamB.isClosed) await streamB.close();
        await finish(tester);
      }
    },
  );

  testWidgets(
    '浅色主题加载 max-age=0 动态签名卸载后，外部返回推进代次，深色主题首次打开跨主题恢复并自动后台重验',
    (tester) async {
      SvgImageCookies.configureForTesting(
        (_) async => const <CookieFullInfo>[],
      );

      final req2Entered = Completer<void>();
      final req2Gate = Completer<void>();
      var reqCount = 0;
      final dio = Dio();
      dio.interceptors.add(SvgImageCookieInterceptor());
      dio.httpClientAdapter = _CallbackAdapter((options) async {
        reqCount++;
        if (reqCount == 1) {
          return ResponseBody.fromBytes(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
              'viewBox="0 0 80 60"><rect width="80" height="60" fill="blue"/></svg>',
            ),
            200,
            headers: {
              'cache-control': ['max-age=0'],
            },
          );
        }
        if (!req2Entered.isCompleted) req2Entered.complete();
        await req2Gate.future;
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="98" height="60" '
            'viewBox="0 0 98 60"><rect width="98" height="60" fill="green"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['max-age=0'],
          },
        );
      });
      await BlobImageCache.configureForTesting(
        root: directory,
        client: DioHttpClient.withClients(dio, dio),
      );

      try {
        const url = 'https://cross-theme-ext-rev.test/badge.svg';

        // 1. 浅色主题首次加载 max-age=0 动态签名（width=80）后卸载视图。
        await pump(
          tester,
          FluxTheme(
            data: FluxThemeData.standard(brightness: Brightness.light),
            child: SvgPresentationScope(
              key: const ValueKey('theme-light-post'),
              session: Object(),
              child: const DiscourseSvgView(url: url),
            ),
          ),
        );
        await waitFor(
          tester,
          () => image().evaluate().isNotEmpty && shown(tester).width == 80,
        );
        expect(reqCount, 1);

        // 卸载视图，随后模拟内置外部页面返回推进 externalStateRevision。
        await pump(tester, const SizedBox.shrink());
        unawaited(
          navigator.currentState!.push(
            InteractionPageRoute<void>(
              settings: const RouteSettings(arguments: ExternalStateRoute()),
              builder: (_) => const FluxScaffold(body: Text('外部页面')),
            ),
          ),
        );
        await tester.pumpAndSettle();
        navigator.currentState!.pop();
        await tester.pumpAndSettle();

        // 2. 深色主题首次打开同一 URL（仅命中浅色缓存 otherTheme）：
        // 先用浅色 rawSource 跨主题重解析展示 80 防闪白，同时自动发起第 2 次后台重验。
        await pump(
          tester,
          FluxTheme(
            data: FluxThemeData.standard(brightness: Brightness.dark),
            child: SvgPresentationScope(
              key: const ValueKey('theme-dark-post'),
              session: Object(),
              child: const DiscourseSvgView(url: url),
            ),
          ),
        );
        await waitFor(
          tester,
          () =>
              req2Entered.isCompleted &&
              image().evaluate().isNotEmpty &&
              shown(tester).width == 80,
          reason: () =>
              'req2Entered=${req2Entered.isCompleted}, reqCount=$reqCount',
        );
        expect(reqCount, 2);

        // 3. 放行后台重验，画面平滑更新为外部操作后的新版 98 图。
        req2Gate.complete();
        await waitFor(
          tester,
          () => image().evaluate().isNotEmpty && shown(tester).width == 98,
        );
        expect(reqCount, 2);
      } finally {
        if (!req2Gate.isCompleted) req2Gate.complete();
        await finish(tester);
      }
    },
  );

  testWidgets(
    '跨桶收到 302+Set-Cookie 且下一跳阻塞与失败时，放行旧桶前已推进代次，旧桶不展示不落盘并重验',
    (tester) async {
      SvgImageCookies.configureForTesting(
        (_) async => const <CookieFullInfo>[],
      );

      final streamA = StreamController<Uint8List>();
      final streamAStarted = Completer<void>();
      final hop2Entered = Completer<void>();
      final hop2Gate = Completer<void>();
      var originReqCount = 0;
      final dio = Dio();
      dio.interceptors
        ..add(SvgImageCookieInterceptor())
        ..add(RedirectInterceptor(dio));
      dio.httpClientAdapter = _CallbackAdapter((options) async {
        if (options.uri.path == '/hop2.svg') {
          if (!hop2Entered.isCompleted) hop2Entered.complete();
          await hop2Gate.future;
          // 模拟下一跳失败（B 从未进入最终 200 逻辑）。
          return ResponseBody.fromString('err', 500);
        }
        originReqCount++;
        if (originReqCount == 1) {
          // A 桶（content）：200 头 + 首块正文，停在流中途。
          streamA.add(
            Uint8List.fromList(
              utf8.encode(
                '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
                'viewBox="0 0 80 60">',
              ),
            ),
          );
          if (!streamAStarted.isCompleted) streamAStarted.complete();
          return ResponseBody(
            streamA.stream,
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
            },
          );
        }
        if (originReqCount == 2) {
          // B 桶（original）：先返回 302 + Set-Cookie，下一跳将阻塞并最终 500 失败。
          return ResponseBody.fromString(
            '',
            302,
            headers: {
              'location': ['https://redirect-head-revoke.test/hop2.svg'],
              'set-cookie': ['sid=hop1-302-revoke; Path=/; Secure'],
            },
          );
        }
        // A 桶判死后发起的第 3 次重验：返回最新内容（width=98）。
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="98" height="60" '
            'viewBox="0 0 98 60"><rect width="98" height="60" fill="green"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
          },
        );
      });
      await BlobImageCache.configureForTesting(
        root: directory,
        client: DioHttpClient.withClients(dio, dio),
      );

      try {
        const url = 'https://redirect-head-revoke.test/badge.svg';

        // 1. A 桶开始加载并停在正文流中途。
        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('r302-post-1'),
            session: Object(),
            child: const DiscourseSvgView(url: url),
          ),
        );
        await waitFor(tester, () => streamAStarted.isCompleted);
        expect(originReqCount, 1);

        // 2. B 桶收到 302 + Set-Cookie，下一跳阻塞在 hop2Gate。
        final revBefore = SvgImageCookies.urlRevocationOf(url);
        Object? bErr;
        unawaited(
          BlobImageCache.fetch(BlobImageCache.originalBucket, url).then(
            (_) {},
            onError: (Object err) => bErr = err,
          ),
        );
        await waitFor(tester, () => hop2Entered.isCompleted);

        // 关键断言：在下一跳仍阻塞且尚未放行 A 桶之前，302 响应头必须已推进 URL 撤销代次！
        expect(
          SvgImageCookies.urlRevocationOf(url),
          greaterThan(revBefore),
          reason: '302+Set-Cookie 到达后必须在发下一跳前即推进撤销代次',
        );

        // 3. 让下一跳返回 500 失败并释放，随后才放行 A 桶剩余正文。
        hop2Gate.complete();
        await waitFor(tester, () => bErr != null);
        streamA.add(
          Uint8List.fromList(
            utf8.encode('<rect width="80" height="60" fill="blue"/></svg>'),
          ),
        );
        await streamA.close();

        var sawStaleWidth = false;
        await waitFor(
          tester,
          () {
            if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
              sawStaleWidth = true;
            }
            return originReqCount >= 3 &&
                image().evaluate().isNotEmpty &&
                shown(tester).width == 98;
          },
          reason: () =>
              'originReqCount=$originReqCount, width=${image().evaluate().isNotEmpty ? shown(tester).width : null}',
        );
        expect(sawStaleWidth, isFalse);
        expect(originReqCount, 3);
        expect(
          await tester.runAsync(
            () => BlobImageCache.contains(BlobImageCache.contentBucket, url),
          ),
          isFalse,
        );
      } finally {
        if (!hop2Gate.isCompleted) hop2Gate.complete();
        if (!streamA.isClosed) await streamA.close();
        await finish(tester);
      }
    },
  );

  testWidgets(
    '冷启动首次并发无后缀无 MIME CDN URL，B 桶 200+Set-Cookie 阻塞断流时，放行 A 前代次已推进且 A 不落盘不展示',
    (tester) async {
      SvgImageCookies.configureForTesting(
        (_) async => const <CookieFullInfo>[],
      );

      final streamA = StreamController<Uint8List>();
      final streamB = StreamController<Uint8List>();
      final streamAStarted = Completer<void>();
      final streamBHeadSent = Completer<void>();
      var reqCount = 0;
      final adapter = _CallbackAdapter((options) async {
        reqCount++;
        if (reqCount == 1) {
          // A 桶（content）：无后缀无 SVG MIME，200 头 + 首块正文，停在流中途。
          streamA.add(
            Uint8List.fromList(
              utf8.encode(
                '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
                'viewBox="0 0 80 60">',
              ),
            ),
          );
          if (!streamAStarted.isCompleted) streamAStarted.complete();
          return ResponseBody(
            streamA.stream,
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
              'content-type': ['application/octet-stream'],
            },
          );
        }
        if (reqCount == 2) {
          // B 桶（original）：冷启动无后缀无 SVG MIME，200 + Set-Cookie，正文完全阻塞后断流。
          if (!streamBHeadSent.isCompleted) streamBHeadSent.complete();
          return ResponseBody(
            streamB.stream,
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
              'content-type': ['application/octet-stream'],
              'set-cookie': ['sid=cold-nosuffix-revoke; Path=/; Secure'],
            },
          );
        }
        // 第 3 次重验：返回最新内容（width=98）。
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="98" height="60" '
            'viewBox="0 0 98 60"><rect width="98" height="60" fill="green"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
            'content-type': ['application/octet-stream'],
          },
        );
      });
      // 按生产拓扑：冷启动无后缀外部 URL 走无 Cookie CDN 客户端（无 SvgImageCookieInterceptor trace）。
      final cdnDio = Dio()..httpClientAdapter = adapter;
      final svgDio = Dio()
        ..interceptors.add(SvgImageCookieInterceptor())
        ..httpClientAdapter = adapter;
      await BlobImageCache.configureForTesting(
        root: directory,
        client: DioHttpClient.withClients(cdnDio, svgDio),
      );

      try {
        // 全新冷启动无后缀 URL：两桶发请求时均未登记为 SVG，且均无 SVG MIME 与 trace。
        const url = 'https://cold-nosuffix-revoke.test/b/hero';

        // 1. A 桶开始加载并停在正文流中途。
        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('cold-nosuffix-post-1'),
            session: Object(),
            child: const DiscourseSvgView(url: url),
          ),
        );
        await waitFor(tester, () => streamAStarted.isCompleted);
        expect(reqCount, 1);

        // 2. B 桶并发请求收到 200 + Set-Cookie（无 SVG MIME），正文完全阻塞。
        final revBefore = SvgImageCookies.urlRevocationOf(url);
        Object? bErr;
        unawaited(
          BlobImageCache.fetch(BlobImageCache.originalBucket, url).then(
            (_) {},
            onError: (Object err) => bErr = err,
          ),
        );
        await waitFor(tester, () => streamBHeadSent.isCompleted);

        // 关键断言：尚未完成任何正文嗅探且放行 A 之前，B 的 Set-Cookie 响应头必须已推进撤销代次！
        await waitFor(
          tester,
          () => SvgImageCookies.urlRevocationOf(url) > revBefore,
          reason: () =>
              '冷启动无后缀无 MIME 响应收到 Set-Cookie 头即应推进撤销代次: before=$revBefore, now=${SvgImageCookies.urlRevocationOf(url)}',
        );

        // 3. B 桶断流失败后放行 A 桶剩余正文：旧 80 绝不展示、不落盘，自动重发第 3 次请求展示 98。
        streamB.addError(StateError('cold stream aborted'));
        await streamB.close();
        await waitFor(tester, () => bErr != null);

        streamA.add(
          Uint8List.fromList(
            utf8.encode('<rect width="80" height="60" fill="blue"/></svg>'),
          ),
        );
        await streamA.close();

        var sawStaleWidth = false;
        await waitFor(
          tester,
          () {
            if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
              sawStaleWidth = true;
            }
            return reqCount >= 3 &&
                image().evaluate().isNotEmpty &&
                shown(tester).width == 98;
          },
          reason: () =>
              'reqCount=$reqCount, width=${image().evaluate().isNotEmpty ? shown(tester).width : null}',
        );
        expect(sawStaleWidth, isFalse);
        expect(reqCount, 3);
        expect(
          await tester.runAsync(
            () => BlobImageCache.contains(BlobImageCache.contentBucket, url),
          ),
          isFalse,
        );
      } finally {
        if (!streamA.isClosed) await streamA.close();
        if (!streamB.isClosed) await streamB.close();
        await finish(tester);
      }
    },
  );

  testWidgets(
    '冷启动无后缀 CDN 并发请求时，B 桶直接返回 403+Set-Cookie 在抛错前即推进代次，A 桶不展示不落盘并重验',
    (tester) async {
      SvgImageCookies.configureForTesting(
        (_) async => const <CookieFullInfo>[],
      );

      final streamA = StreamController<Uint8List>();
      final streamAStarted = Completer<void>();
      final req3Started = Completer<void>();
      final allowReq3 = Completer<void>();
      var reqCount = 0;
      final adapter = _CallbackAdapter((options) async {
        reqCount++;
        if (reqCount == 1) {
          // A 桶（content）：冷启动无后缀无 MIME 200 头 + 首块正文，停在流中途。
          streamA.add(
            Uint8List.fromList(
              utf8.encode(
                '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
                'viewBox="0 0 80 60">',
              ),
            ),
          );
          if (!streamAStarted.isCompleted) streamAStarted.complete();
          return ResponseBody(
            streamA.stream,
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
              'content-type': ['application/octet-stream'],
            },
          );
        }
        if (reqCount == 2) {
          // B 桶（original）：普通 CDN 直接返回带 Set-Cookie 的 403 错误响应（无 SVG trace）。
          return ResponseBody.fromString(
            'forbidden',
            403,
            headers: {
              'set-cookie': ['sid=cdn-403-revoke; Path=/; Secure'],
            },
          );
        }
        // 第 3 次重验先挂起，确保我们在第 3 次 no-store 响应清理缓存之前就能验证磁盘无旧条目！
        if (!req3Started.isCompleted) req3Started.complete();
        await allowReq3.future;
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="98" height="60" '
            'viewBox="0 0 98 60"><rect width="98" height="60" fill="green"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
            'content-type': ['application/octet-stream'],
          },
        );
      });
      final cdnDio = Dio()..httpClientAdapter = adapter;
      final svgDio = Dio()
        ..interceptors.add(SvgImageCookieInterceptor())
        ..httpClientAdapter = adapter;
      await BlobImageCache.configureForTesting(
        root: directory,
        client: DioHttpClient.withClients(cdnDio, svgDio),
      );

      try {
        // 使用含大写主机名的冷启动 URL，覆盖 Uri 规范化与展示层 widget.url 撤销键一致性。
        const url = 'https://COLD-CDN-403-Revoke.test/b/hero';

        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('cdn403-post-1'),
            session: Object(),
            child: const DiscourseSvgView(url: url),
          ),
        );
        await waitFor(tester, () => streamAStarted.isCompleted);
        expect(reqCount, 1);

        final revBefore = SvgImageCookies.urlRevocationOf(url);
        Object? bErr;
        unawaited(
          BlobImageCache.fetch(BlobImageCache.originalBucket, url).then(
            (_) {},
            onError: (Object err) => bErr = err,
          ),
        );
        await waitFor(tester, () => bErr != null);
        expect(bErr, isA<HttpStatusException>());
        // 关键断言：403 抛出 HttpStatusException 前必须已按统一规范键推进撤销代次！
        expect(SvgImageCookies.urlRevocationOf(url), greaterThan(revBefore));
        expect(
          SvgImageCookies.urlRevocationOf(url),
          SvgImageCookies.urlRevocationOf(url.toLowerCase()),
        );

        // 放行 A 桶剩余正文：先等到第 3 次重验已发起但尚未返回 no-store 响应，
        // 在此时断言旧 80 既未展示也未落盘，避免第 3 次 no-store 掩盖旧落盘！
        streamA.add(
          Uint8List.fromList(
            utf8.encode('<rect width="80" height="60" fill="blue"/></svg>'),
          ),
        );
        await streamA.close();

        var sawStaleWidth = false;
        await waitFor(tester, () {
          if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
            sawStaleWidth = true;
          }
          return req3Started.isCompleted;
        });
        expect(sawStaleWidth, isFalse);
        expect(
          await tester.runAsync(
            () => BlobImageCache.contains(BlobImageCache.contentBucket, url),
          ),
          isFalse,
          reason: '必须在第 3 次 no-store 响应返回清理磁盘之前就确认旧条目未落盘',
        );

        allowReq3.complete();
        await waitFor(
          tester,
          () {
            if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
              sawStaleWidth = true;
            }
            return reqCount >= 3 &&
                image().evaluate().isNotEmpty &&
                shown(tester).width == 98;
          },
          reason: () =>
              'reqCount=$reqCount, width=${image().evaluate().isNotEmpty ? shown(tester).width : null}',
        );
        expect(sawStaleWidth, isFalse);
        expect(reqCount, 3);
      } finally {
        if (!allowReq3.isCompleted) allowReq3.complete();
        if (!streamA.isClosed) await streamA.close();
        await finish(tester);
      }
    },
  );

  testWidgets(
    '普通 CDN 302+Set-Cookie 在自身正文排空阻塞且目标无效时，放行旧桶前已推进代次，旧桶不展示不落盘',
    (tester) async {
      SvgImageCookies.configureForTesting(
        (_) async => const <CookieFullInfo>[],
      );

      final streamA = StreamController<Uint8List>();
      final streamB302 = StreamController<Uint8List>();
      final streamAStarted = Completer<void>();
      final streamB302HeadSent = Completer<void>();
      final req3Started = Completer<void>();
      final allowReq3 = Completer<void>();
      var reqCount = 0;
      final adapter = _CallbackAdapter((options) async {
        reqCount++;
        if (reqCount == 1) {
          streamA.add(
            Uint8List.fromList(
              utf8.encode(
                '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
                'viewBox="0 0 80 60">',
              ),
            ),
          );
          if (!streamAStarted.isCompleted) streamAStarted.complete();
          return ResponseBody(
            streamA.stream,
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
              'content-type': ['application/octet-stream'],
            },
          );
        }
        if (reqCount == 2) {
          // 模拟普通 CDN 302 + Set-Cookie + 小 content-length（触发 _discardBody 排空等待）+ 无效目标。
          if (!streamB302HeadSent.isCompleted) streamB302HeadSent.complete();
          return ResponseBody(
            streamB302.stream,
            302,
            headers: {
              'content-length': ['32'],
              'location': ['javascript:alert(1)'],
              'set-cookie': ['sid=cdn-302-discard; Path=/; Secure'],
            },
          );
        }
        if (!req3Started.isCompleted) req3Started.complete();
        await allowReq3.future;
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="98" height="60" '
            'viewBox="0 0 98 60"><rect width="98" height="60" fill="green"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
            'content-type': ['application/octet-stream'],
          },
        );
      });
      // 普通 CDN 客户端只挂 RedirectInterceptor，不挂 SvgImageCookieInterceptor。
      final cdnDio = Dio()..httpClientAdapter = adapter;
      cdnDio.interceptors.add(RedirectInterceptor(cdnDio));
      final svgDio = Dio()..httpClientAdapter = adapter;
      svgDio.interceptors
        ..add(SvgImageCookieInterceptor())
        ..add(RedirectInterceptor(svgDio));
      await BlobImageCache.configureForTesting(
        root: directory,
        client: DioHttpClient.withClients(cdnDio, svgDio),
      );

      try {
        // 使用含大写主机名的冷启动 URL，验证下载层 Uri 与展示层 widget.url 共享同一撤销键。
        const url = 'https://COLD-CDN-302-Discard.test/b/hero';

        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('cdn302-discard-post-1'),
            session: Object(),
            child: const DiscourseSvgView(url: url),
          ),
        );
        await waitFor(tester, () => streamAStarted.isCompleted);
        expect(reqCount, 1);

        final revBefore = SvgImageCookies.urlRevocationOf(url);
        Object? bErr;
        unawaited(
          BlobImageCache.fetch(BlobImageCache.originalBucket, url).then(
            (_) {},
            onError: (Object err) => bErr = err,
          ),
        );
        await waitFor(tester, () => streamB302HeadSent.isCompleted);

        // 关键断言：在 302 自身正文 streamB302 仍在 _discardBody 阻塞、且尚未放行 A 桶之前，
        // 撤销代次必须已经通过统一规范键推进！
        await waitFor(
          tester,
          () => SvgImageCookies.urlRevocationOf(url) > revBefore,
          reason: () =>
              '302 排空正文前即应推进撤销代次: before=$revBefore, now=${SvgImageCookies.urlRevocationOf(url)}',
        );
        expect(
          SvgImageCookies.urlRevocationOf(url),
          SvgImageCookies.urlRevocationOf(url.toLowerCase()),
        );
        expect(bErr, isNull, reason: '此时 302 仍停留在正文排空阶段，尚未因无效目标抛错');

        // 关闭 302 正文流使其随后因无效跳转目标失败，再放行 A 桶剩余正文。
        await streamB302.close();
        await waitFor(tester, () => bErr != null);
        expect(SvgImageCookies.urlRevocationOf(url), greaterThan(revBefore));

        streamA.add(
          Uint8List.fromList(
            utf8.encode('<rect width="80" height="60" fill="blue"/></svg>'),
          ),
        );
        await streamA.close();

        var sawStaleWidth = false;
        await waitFor(tester, () {
          if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
            sawStaleWidth = true;
          }
          return req3Started.isCompleted;
        });
        expect(sawStaleWidth, isFalse);
        expect(
          await tester.runAsync(
            () => BlobImageCache.contains(BlobImageCache.contentBucket, url),
          ),
          isFalse,
          reason: '必须在第 3 次 no-store 响应返回清理磁盘之前就确认旧条目未落盘',
        );

        allowReq3.complete();
        await waitFor(
          tester,
          () {
            if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
              sawStaleWidth = true;
            }
            return reqCount >= 3 &&
                image().evaluate().isNotEmpty &&
                shown(tester).width == 98;
          },
          reason: () =>
              'reqCount=$reqCount, width=${image().evaluate().isNotEmpty ? shown(tester).width : null}',
        );
        expect(sawStaleWidth, isFalse);
        expect(reqCount, 3);
      } finally {
        if (!allowReq3.isCompleted) allowReq3.complete();
        if (!streamA.isClosed) await streamA.close();
        if (!streamB302.isClosed) await streamB302.close();
        await finish(tester);
      }
    },
  );

  testWidgets(
    '正文读完后、写入提交前（排队等待与落盘前）遭跨桶 403/302+Set-Cookie 撤销时，绝不落盘有效公开元数据且冷重启后强制重验',
    (tester) async {
      SvgImageCookies.configureForTesting(
        (_) async => const <CookieFullInfo>[],
      );

      // 场景 1：A 完整读完 200 正文，卡在 pending.completed 写入排队期间遭 B 桶 403+Set-Cookie 撤销 ->
      // 在不触发任何第 3 次请求的前提下，旧条目直接走 noStore 分支删除磁盘且绝不落盘！
      const queuedUrl = 'https://COMMIT-QUEUE-REVOKE.test/b/queued';
      const commitUrl = 'https://BEFORE-WRITE-REVOKE.test/b/commit';
      var commitReq = 0;
      String? postRestartIfNoneMatch;

      final commitAdapter = _CallbackAdapter((options) async {
        commitReq++;
        if (commitReq == 1) {
          return ResponseBody.fromBytes(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
              'viewBox="0 0 80 60"><rect width="80" height="60" fill="blue"/></svg>',
            ),
            200,
            headers: {
              'cache-control': ['public, max-age=3600'],
              'etag': ['"stale-80-etag"'],
              'content-type': ['application/octet-stream'],
            },
          );
        }
        if (commitReq == 2) {
          return ResponseBody.fromString(
            '',
            302,
            headers: {
              'location': ['javascript:alert(1)'],
              'set-cookie': ['sid=before-write-302; Path=/; Secure'],
            },
          );
        }
        postRestartIfNoneMatch = options.headers['If-None-Match'] as String?;
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="98" height="60" '
            'viewBox="0 0 98 60"><rect width="98" height="60" fill="green"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
            'content-type': ['application/octet-stream'],
          },
        );
      });
      DioHttpClient buildCommitClient() {
        final cDio = Dio()..httpClientAdapter = commitAdapter;
        cDio.interceptors.add(RedirectInterceptor(cDio));
        final sDio = Dio()..httpClientAdapter = commitAdapter;
        sDio.interceptors
          ..add(SvgImageCookieInterceptor())
          ..add(RedirectInterceptor(sDio));
        return DioHttpClient.withClients(cDio, sDio);
      }

      // 使用独立临时子目录，避免读到前序用例留在共享 directory 中的历史 .http.json。
      final isolatedDir = await tester.runAsync(
        () => directory.createTemp('commit-revoke-'),
      );
      expect(isolatedDir, isNotNull);

      try {
        await tester.runAsync(() async {
          // 所有在真实异步区等待的 Completer 必须在 runAsync 内创建，避免绑在 FakeAsync 冻结微任务队列上死锁。
          final seedWriteBlocked = Completer<void>();
          final releaseSeedWrite = Completer<void>();
          final queuedBodyDone = Completer<void>();
          var blockSeedWrite = true;
          var queuedReq = 0;

          final queuedAdapter = _CallbackAdapter((options) async {
            queuedReq++;
            if (queuedReq == 1) {
              // 首次预热写入：会卡在 beforeWrite 占住同 key 的 _writes 队列。
              return ResponseBody.fromBytes(
                utf8.encode(
                  '<svg xmlns="http://www.w3.org/2000/svg" width="60" height="60" '
                  'viewBox="0 0 60 60"><rect width="60" height="60" fill="gray"/></svg>',
                ),
                200,
                headers: {
                  'cache-control': ['public, max-age=3600'],
                  'content-type': ['application/octet-stream'],
                },
              );
            }
            if (queuedReq == 2) {
              // A 桶（content revalidate）：完整 200 公开正文瞬间读完，随后在 onBytesReady 中排队等待 pending.completed。
              Future<void>.microtask(() {
                if (!queuedBodyDone.isCompleted) queuedBodyDone.complete();
              });
              return ResponseBody.fromBytes(
                utf8.encode(
                  '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60" '
                  'viewBox="0 0 80 60"><rect width="80" height="60" fill="blue"/></svg>',
                ),
                200,
                headers: {
                  'cache-control': ['public, max-age=3600'],
                  'etag': ['"v-queued-80"'],
                  'content-type': ['application/octet-stream'],
                },
              );
            }
            // B 桶（original）：403 + Set-Cookie 撤销该 URL。
            return ResponseBody.fromString(
              'forbidden',
              403,
              headers: {
                'set-cookie': ['sid=queue-revoke; Path=/; Secure'],
              },
            );
          });
          final queuedCdnDio = Dio()..httpClientAdapter = queuedAdapter;
          final queuedSvgDio = Dio()
            ..interceptors.add(SvgImageCookieInterceptor())
            ..httpClientAdapter = queuedAdapter;

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(queuedCdnDio, queuedSvgDio),
              beforeWrite: () async {
                if (!blockSeedWrite) return;
                blockSeedWrite = false;
                if (!seedWriteBlocked.isCompleted) seedWriteBlocked.complete();
                await releaseSeedWrite.future;
              },
            );

            final seedBytes = await BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              queuedUrl,
            );
            expect(seedBytes, isNotEmpty);
            await seedWriteBlocked.future;

            // 启动 A（revalidate），正文瞬间读完，停在 pending.completed 写入提交前。
            final fetchAFuture = BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              queuedUrl,
              revalidate: true,
            );
            await queuedBodyDone.future;
            await Future<void>.delayed(const Duration(milliseconds: 30));

            // B 桶收到 403+Set-Cookie，推进撤销代次。
            Object? bErr;
            try {
              await BlobImageCache.fetch(
                BlobImageCache.originalBucket,
                queuedUrl,
              );
            } catch (e) {
              bErr = e;
            }
            expect(bErr, isA<HttpStatusException>());

            // 放行前序写入，让 A 走到提交判定点（全程没有任何第 3 次请求清理缓存！）。
            releaseSeedWrite.complete();
            await fetchAFuture;
            await Future<void>.delayed(const Duration(milliseconds: 50));

            expect(
              await BlobImageCache.contains(
                BlobImageCache.contentBucket,
                queuedUrl,
              ),
              isFalse,
              reason: '排队提交前被撤销的 A 不得落盘，且应删除前序旧磁盘文件',
            );
            expect(
              BlobImageCache.svgPolicy(
                BlobImageCache.contentBucket,
                queuedUrl,
              )?.noStore,
              isTrue,
            );
          } finally {
            if (!releaseSeedWrite.isCompleted) releaseSeedWrite.complete();
          }

          // 场景 2：A 完整读完 200 正文并已进入 beforeWrite 落盘前阻塞，此时 B 桶收到 302+Set-Cookie 撤销 ->
          // 放行落盘后（尚未发起任何第 3 次请求）检查 .http.json 必为 verifiedSingleHopAnonymous=false + no-store；
          // 再真实模拟进程冷重启（清内存策略 + 归零 URL 撤销代次，保留同一磁盘目录），重新打开必须强制无条件重验展示 98！
          final writeGateHit = Completer<void>();
          final releaseWriteGate = Completer<void>();
          var interceptFirstWrite = true;
          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: buildCommitClient(),
              beforeWrite: () async {
                if (!interceptFirstWrite) return;
                interceptFirstWrite = false;
                if (!writeGateHit.isCompleted) writeGateHit.complete();
                await releaseWriteGate.future;
              },
            );

            final bytesA = await BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              commitUrl,
            );
            expect(bytesA, isNotEmpty);
            await writeGateHit.future;

            // 在 A 停在 write 写入提交前时，B 桶收到 302+Set-Cookie 撤销。
            Object? bErr;
            try {
              await BlobImageCache.fetch(
                BlobImageCache.originalBucket,
                commitUrl,
              );
            } catch (e) {
              bErr = e;
            }
            expect(bErr, isNotNull);

            // 放行 A 落盘，并通过 configureForTesting 排空写队列并模拟进程冷重启（清内存策略表、保留原磁盘目录）。
            releaseWriteGate.complete();
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: buildCommitClient(),
            );
            expect(commitReq, 2);

            final metaFiles = isolatedDir!
                .listSync(recursive: true)
                .whereType<File>()
                .where((f) => f.path.endsWith('.http.json'))
                .toList();
            expect(metaFiles.length, 1);
            final decoded =
                jsonDecode(await metaFiles.single.readAsString())
                    as Map<String, dynamic>;
            expect(
              decoded['verifiedSingleHopAnonymous'],
              isFalse,
              reason: '写盘前被撤销的条目绝不能落盘 verifiedSingleHopAnonymous=true',
            );
            expect(decoded['cacheControl'], 'no-store');
            expect(decoded['etag'], isNull);
          } finally {
            if (!releaseWriteGate.isCompleted) releaseWriteGate.complete();
          }
        });

        // 归零进程内 URL 撤销代次，彻底模拟冷重启后的新进程环境。
        SvgImageCookies.debugResetRevocationsForTesting();

        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('cold-restart-after-commit-revoke'),
            session: Object(),
            child: const DiscourseSvgView(url: commitUrl),
          ),
        );
        var sawStaleAfterRestart = false;
        await waitFor(tester, () {
          if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
            sawStaleAfterRestart = true;
          }
          return commitReq >= 3 &&
              image().evaluate().isNotEmpty &&
              shown(tester).width == 98;
        });
        expect(sawStaleAfterRestart, isFalse, reason: '冷重启后绝不能把撤销旧文件当新鲜公开图展示');
        expect(
          postRestartIfNoneMatch,
          isNull,
          reason: '冷重启重验绝不能携带被撤销旧条目的 ETag 发 304',
        );
        expect(commitReq, 3);
      } finally {
        await finish(tester);
        await tester.runAsync(() async {
          final dir = isolatedDir;
          if (dir != null && await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
      }
    },
  );

  testWidgets(
    '已落盘后或元数据序列化后被跨桶撤销再冷重启，首次读取均强制无条件请求且撤销后新安全缓存可正常复用',
    (tester) async {
      // 子场景 A：content 桶早已完成落盘，随后 original 桶收到 Set-Cookie 撤销，立即冷重启。
      // 子场景 B：content 桶已生成包含 verifiedSingleHopAnonymous=true 与 ETag 的序列化元数据，
      //           随后 original 桶撤销，紧接着模拟旧序列化串晚到 rename 提交磁盘，立即冷重启。
      const urlA = 'https://cdn.example/persisted-revoke-already-written.svg';
      const urlB = 'https://cdn.example/persisted-revoke-after-serialize.svg';
      Directory? isolatedDir;
      try {
        isolatedDir = await tester.runAsync(
          () => directory.createTemp('persisted-revoke-cold-restart-'),
        );

        var reqA = 0;
        String? postRestartIfNoneMatchA;
        var reqB = 0;
        String? postRestartIfNoneMatchB;

        String svgDoc(int width) =>
            '<svg xmlns="http://www.w3.org/2000/svg" width="$width" height="20" '
            'viewBox="0 0 $width 20"><rect width="$width" height="20" fill="red"/></svg>';

        DioHttpClient buildClient() {
          final adapter = _CallbackAdapter((options) async {
            final uriStr = options.uri.toString();
            if (uriStr == urlA) {
              reqA++;
              if (reqA == 1) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['public, max-age=600'],
                    'etag': ['"persisted-a-v1"'],
                  },
                );
              }
              if (reqA == 2) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(91)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'set-cookie': ['sid=secret-a; Path=/'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              postRestartIfNoneMatchA =
                  options.headers['If-None-Match'] as String?;
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(98)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=600'],
                  'etag': ['"persisted-a-v2"'],
                },
              );
            }
            if (uriStr == urlB) {
              reqB++;
              if (reqB == 1) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['public, max-age=600'],
                    'etag': ['"persisted-b-v1"'],
                  },
                );
              }
              if (reqB == 2) {
                return ResponseBody.fromBytes(
                  const <int>[],
                  302,
                  headers: {
                    'location': ['https://auth.example/sso-b'],
                    'set-cookie': ['sid=secret-b; Path=/'],
                  },
                );
              }
              postRestartIfNoneMatchB =
                  options.headers['If-None-Match'] as String?;
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(98)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=600'],
                  'etag': ['"persisted-b-v2"'],
                },
              );
            }
            return ResponseBody.fromBytes(const <int>[], 404);
          });
          final dio = Dio()..httpClientAdapter = adapter;
          dio.interceptors.add(RedirectInterceptor(dio));
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());
          svgDio.interceptors.add(RedirectInterceptor(svgDio));
          return DioHttpClient.withClients(dio, svgDio);
        }

        // ---- 子场景 A：早已落盘后跨桶撤销 -> 冷重启 ----
        await tester.runAsync(() async {
          await BlobImageCache.configureForTesting(
            root: isolatedDir,
            client: buildClient(),
          );
          final fileA = await BlobImageCache.getFile(
            BlobImageCache.contentBucket,
            urlA,
          );
          expect(await fileA.exists(), isTrue);
          final metaA = File('${fileA.path}.http.json');
          expect(await metaA.exists(), isTrue);
          final metaJsonA =
              jsonDecode(await metaA.readAsString()) as Map<String, dynamic>;
          expect(metaJsonA['verifiedSingleHopAnonymous'], isTrue);
          expect(metaJsonA['etag'], '"persisted-a-v1"');

          // original 桶收到 Set-Cookie 推进持久化撤销代次，content 桶旧磁盘文件仍在。
          await BlobImageCache.fetch(BlobImageCache.originalBucket, urlA);
          expect(reqA, 2);
          expect(await fileA.exists(), isTrue);
          expect(await metaA.exists(), isTrue);

          // 模拟进程冷重启：清空 Blob 内存缓存与 SvgImageCookies 内存撤销表（保留磁盘撤销文件）。
          await BlobImageCache.configureForTesting(
            root: isolatedDir,
            client: buildClient(),
          );
          SvgImageCookies.debugSimulateColdRestartForTesting();
        });

        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('cold-restart-already-written'),
            session: Object(),
            child: const DiscourseSvgView(url: urlA),
          ),
        );
        var sawStaleA = false;
        await waitFor(tester, () {
          if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
            sawStaleA = true;
          }
          return reqA >= 3 &&
              image().evaluate().isNotEmpty &&
              shown(tester).width == 98;
        });
        expect(sawStaleA, isFalse, reason: '早已落盘后被撤销，冷重启首次读取绝不能命中旧图 80');
        expect(
          postRestartIfNoneMatchA,
          isNull,
          reason: '冷重启后首次读取必须发起无条件请求，绝不能携带旧 ETag',
        );
        expect(reqA, 3);

        // 等待撤销后的新干净 200（width=98）完整落盘：
        // - 同进程内清 BlobImageCache 内存策略后重读磁盘 .http.json 应可直接复用（零多余请求）；
        // - 跨进程冷重启（切换 processSessionId）后不信任上一进程的磁盘缓存，必须无条件重拉。
        var cleanFileReady = false;
        Object? cleanFileErr;
        unawaited(
          BlobImageCache.getFile(BlobImageCache.contentBucket, urlA).then(
            (_) => cleanFileReady = true,
            onError: (Object err) => cleanFileErr = err,
          ),
        );
        await waitFor(
          tester,
          () => cleanFileReady || cleanFileErr != null,
          reason: () => 'cleanFileErr=$cleanFileErr',
        );
        expect(cleanFileErr, isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        var reconfigured = false;
        unawaited(
          BlobImageCache.configureForTesting(
            root: isolatedDir,
            client: buildClient(),
          ).then((_) => reconfigured = true),
        );
        await waitFor(tester, () => reconfigured);

        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('same-process-disk-reuse-after-clean-refresh'),
            session: Object(),
            child: const DiscourseSvgView(url: urlA),
          ),
        );
        await waitFor(
          tester,
          () => image().evaluate().isNotEmpty && shown(tester).width == 98,
        );
        expect(reqA, 3, reason: '撤销后落盘的新单跳匿名缓存，同进程内重读磁盘策略应可直接复用');

        // ---- 子场景 B：序列化后、rename 前被跨桶撤销 -> 晚到 rename 提交旧元数据 -> 冷重启 ----
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.runAsync(() async {
          final fileB = await BlobImageCache.getFile(
            BlobImageCache.contentBucket,
            urlB,
          );
          final metaB = File('${fileB.path}.http.json');
          // 捕获撤销前已完成序列化的元数据串（模拟 jsonEncode(policy.toJson()) 已执行完毕）。
          final preRevokeSerializedMeta = await metaB.readAsString();
          final preRevokeJson =
              jsonDecode(preRevokeSerializedMeta) as Map<String, dynamic>;
          expect(preRevokeJson['verifiedSingleHopAnonymous'], isTrue);
          expect(preRevokeJson['etag'], '"persisted-b-v1"');

          // B 桶在序列化后、rename 前收到 302+Set-Cookie 撤销 URL。
          Object? bErr;
          try {
            await BlobImageCache.fetch(BlobImageCache.originalBucket, urlB);
          } catch (e) {
            bErr = e;
          }
          expect(bErr, isNotNull);
          expect(reqB, 2);

          // 模拟 A 桶在撤销发生后才将先前生成的序列化字符串异步写入并原子 rename 落盘。
          final lateTmp = File('${metaB.path}.late.tmp');
          await lateTmp.writeAsString(preRevokeSerializedMeta, flush: true);
          await lateTmp.rename(metaB.path);
          final diskAfterLateRename =
              jsonDecode(await metaB.readAsString()) as Map<String, dynamic>;
          expect(diskAfterLateRename['verifiedSingleHopAnonymous'], isTrue);
          expect(diskAfterLateRename['etag'], '"persisted-b-v1"');

          // 立即冷重启（清内存策略与内存撤销表，保留磁盘持久化撤销文件）。
          await BlobImageCache.configureForTesting(
            root: isolatedDir,
            client: buildClient(),
          );
          SvgImageCookies.debugSimulateColdRestartForTesting();
        });

        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('cold-restart-after-serialize-revoke'),
            session: Object(),
            child: const DiscourseSvgView(url: urlB),
          ),
        );
        var sawStaleB = false;
        await waitFor(tester, () {
          if (image().evaluate().isNotEmpty && shown(tester).width == 80) {
            sawStaleB = true;
          }
          return reqB >= 3 &&
              image().evaluate().isNotEmpty &&
              shown(tester).width == 98;
        });
        expect(
          sawStaleB,
          isFalse,
          reason: '元数据序列化后被撤销并晚到 rename 提交，冷重启首次读取绝不能命中旧图 80',
        );
        expect(
          postRestartIfNoneMatchB,
          isNull,
          reason: '晚到提交旧元数据后冷重启必须发起无条件请求，绝不能携带旧 ETag',
        );
        expect(reqB, 3);
      } finally {
        await finish(tester);
        SvgImageCookies.debugResetRevocationsForTesting();
        await tester.runAsync(() async {
          final dir = isolatedDir;
          if (dir != null && await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
      }
    },
  );

  testWidgets(
    '排队等待下载槽期间遭跨通道撤销时，出队后剥离旧 ETag、关闭 304 复用并获取完整新正文',
    (tester) async {
      const targetUrl = 'https://cdn.example/queue-slot-etag-revoke.svg';
      String svgDoc(int width) =>
          '<svg xmlns="http://www.w3.org/2000/svg" width="$width" height="20" '
          'viewBox="0 0 $width 20"><rect width="$width" height="20" fill="red"/></svg>';

      Directory? isolatedDir;
      try {
        isolatedDir = await tester.runAsync(
          () => directory.createTemp('queue-slot-revoke-'),
        );

        await tester.runAsync(() async {
          final allSlotsOccupied = Completer<void>();
          final releaseBlockers = Completer<void>();
          var blockerHits = 0;
          var targetHits = 0;
          var targetOutboundHitsDuringBlock = 0;
          String? queuedOutboundIfNoneMatch;

          DioHttpClient buildClient() {
            final adapter = _CallbackAdapter((options) async {
              final uriStr = options.uri.toString();
              if (uriStr.contains('slot-blocker-')) {
                blockerHits++;
                if (blockerHits >= 6 && !allSlotsOccupied.isCompleted) {
                  allSlotsOccupied.complete();
                }
                await releaseBlockers.future;
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(40)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['no-store'],
                  },
                );
              }
              if (uriStr == targetUrl) {
                targetHits++;
                if (targetHits == 1) {
                  // 初始落盘：max-age=0 但带 ETag，使下一次 fetch 携带 If-None-Match 进入下载槽排队。
                  return ResponseBody.fromBytes(
                    utf8.encode(svgDoc(80)),
                    200,
                    headers: {
                      Headers.contentTypeHeader: ['image/svg+xml'],
                      'cache-control': ['public, max-age=0'],
                      'etag': ['"queued-slot-v1"'],
                    },
                  );
                }
                if (targetHits == 2) {
                  // 另一通道（stickerOriginalBucket）抢先返回带 Set-Cookie 的响应，推进 URL 撤销代次。
                  return ResponseBody.fromBytes(
                    utf8.encode(svgDoc(91)),
                    200,
                    headers: {
                      Headers.contentTypeHeader: ['image/svg+xml'],
                      'set-cookie': ['sid=slot-secret; Path=/'],
                      'cache-control': ['public, max-age=600'],
                    },
                  );
                }
                // 第 3 次请求即出队后的正文桶请求：若未剥离旧 ETag 便故意返回 304 暴露漏洞。
                if (!releaseBlockers.isCompleted) {
                  targetOutboundHitsDuringBlock++;
                }
                queuedOutboundIfNoneMatch =
                    options.headers['If-None-Match'] as String?;
                if (queuedOutboundIfNoneMatch == '"queued-slot-v1"') {
                  return ResponseBody.fromBytes(
                    const <int>[],
                    304,
                    headers: {
                      'cache-control': ['public, max-age=600'],
                      'etag': ['"queued-slot-v1"'],
                    },
                  );
                }
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(98)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['public, max-age=600'],
                    'etag': ['"queued-slot-v2"'],
                  },
                );
              }
              return ResponseBody.fromBytes(const <int>[], 404);
            });
            final dio = Dio()..httpClientAdapter = adapter;
            final svgDio = Dio()..httpClientAdapter = adapter;
            svgDio.interceptors.add(SvgImageCookieInterceptor());
            return DioHttpClient.withClients(dio, svgDio);
          }

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: buildClient(),
            );

            // 1. 正文桶首次下载并完整落盘（width=80，带 ETag，max-age=0）。
            final seedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              targetUrl,
            );
            expect(await seedFile.exists(), isTrue);
            expect(targetHits, 1);

            // 2. 用 high 优先级占满 DownloadChannel.content 的全部 6 个下载槽（含 reservedHighSlots: 1）。
            final blockerFutures = <Future<Uint8List>>[
              for (var k = 0; k < 6; k++)
                BlobImageCache.fetch(
                  BlobImageCache.contentBucket,
                  'https://cdn.example/slot-blocker-$k.svg',
                  priority: DownloadPriority.high,
                ),
            ];
            await allSlotsOccupied.future;

            // 3. 正文桶发起条件重验：此时已生成 If-None-Match，但在 semaphore.acquire 排队阻塞！
            final queuedFetchFuture = BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              targetUrl,
            );
            await Future<void>.delayed(const Duration(milliseconds: 30));
            expect(targetHits, 1, reason: '正文桶请求必须真实阻塞在下载槽队列中');

            // 4. 在正文桶排队期间，通过独立通道 stickerOriginalBucket 收到 Set-Cookie 推进撤销代次！
            final revBefore = SvgImageCookies.urlRevocationOf(targetUrl);
            await BlobImageCache.fetch(
              BlobImageCache.stickerOriginalBucket,
              targetUrl,
            );
            expect(targetHits, 2);
            expect(
              SvgImageCookies.urlRevocationOf(targetUrl),
              greaterThan(revBefore),
            );

            // 5. 释放下载槽，排队中的正文桶请求出队：必须剥离旧 ETag、拒绝 304 并拿到新版 width=98！
            releaseBlockers.complete();
            await Future.wait(blockerFutures);
            final resultBytes = await queuedFetchFuture;
            expect(targetOutboundHitsDuringBlock, 0);
            expect(
              queuedOutboundIfNoneMatch,
              isNull,
              reason: '排队期间发生撤销，出队时必须剥离旧 If-None-Match 防止 304 续期旧正文',
            );
            expect(utf8.decode(resultBytes), contains('width="98"'));

            // 6. 同进程清 Blob 内存重读磁盘核验磁盘中的缓存亦为新版 98 而非旧 80。
            await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              targetUrl,
            );
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: buildClient(),
            );
            final afterReloadBytes = await BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              targetUrl,
            );
            expect(utf8.decode(afterReloadBytes), contains('width="98"'));
            expect(targetHits, 3);
          } finally {
            if (!releaseBlockers.isCompleted) releaseBlockers.complete();
          }
        });
      } finally {
        await finish(tester);
        SvgImageCookies.debugResetRevocationsForTesting();
        await tester.runAsync(() async {
          final dir = isolatedDir;
          if (dir != null && await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
      }
    },
  );

  testWidgets(
    '条件请求发出在途期间遭跨通道撤销时，收到 304 绝不导出旧图而是自动无条件重取；无后缀嗅探入口同进程重读磁盘离线复用',
    (tester) async {
      const inflight304Url = 'https://cdn.example/inflight-304-getfile.svg';
      const sniffUrl = 'https://cdn.example/no-ext-sniff-reuse-badge';
      String svgDoc(int width) =>
          '<svg xmlns="http://www.w3.org/2000/svg" width="$width" height="20" '
          'viewBox="0 0 $width 20"><rect width="$width" height="20" fill="red"/></svg>';

      Directory? isolatedDir;
      try {
        isolatedDir = await tester.runAsync(
          () => directory.createTemp('inflight-304-and-sniff-'),
        );

        // ---- 1. 在途 304 遭跨通道撤销：getFile() 绝不导出已撤销的旧 80，必须无条件重取宽 98 ----
        await tester.runAsync(() async {
          final condReqDispatched = Completer<void>();
          final releaseCond304 = Completer<void>();
          var reqCount = 0;
          String? retryIfNoneMatch;

          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != inflight304Url) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=0'],
                  'etag': ['"inflight-v1"'],
                },
              );
            }
            if (reqCount == 2) {
              // 正文桶发出的条件请求已真正出队到达服务端：挂起等待跨通道撤销后再回 304。
              expect(options.headers['If-None-Match'], '"inflight-v1"');
              if (!condReqDispatched.isCompleted) condReqDispatched.complete();
              await releaseCond304.future;
              return ResponseBody.fromBytes(
                const <int>[],
                304,
                headers: {
                  'cache-control': ['public, max-age=600'],
                  'etag': ['"inflight-v1"'],
                },
              );
            }
            if (reqCount == 3) {
              // 贴纸桶在正文桶 304 返回之前收到 Set-Cookie，推进 URL 撤销代次。
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(91)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'set-cookie': ['sid=inflight-secret; Path=/'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            // 第 4 次请求应为 DioHttpClient 拦截在途 304 后自动发起的无条件 GET。
            retryIfNoneMatch = options.headers['If-None-Match'] as String?;
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['public, max-age=600'],
                'etag': ['"inflight-v2"'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dio, svgDio),
            );
            final seedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              inflight304Url,
            );
            expect(await seedFile.readAsString(), contains('width="80"'));
            expect(reqCount, 1);

            // 启动正文桶 getFile()，等待条件请求真实发出并挂起在服务端。
            final exportFuture = BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              inflight304Url,
            );
            await condReqDispatched.future;

            // 在条件请求在途期间，贴纸桶收到 Set-Cookie 撤销 URL。
            await BlobImageCache.fetch(
              BlobImageCache.stickerOriginalBucket,
              inflight304Url,
            );
            expect(reqCount, 3);

            // 放行正文桶挂起的 304：必须拦截 304 并无条件重取宽 98 导出，绝不导出旧 80！
            releaseCond304.complete();
            final exportedFile = await exportFuture;
            final exportedContent = await exportedFile.readAsString();
            expect(reqCount, 4, reason: '在途被撤销的 304 必须自动发起无条件重取');
            expect(
              retryIfNoneMatch,
              isNull,
              reason: '拦截在途 304 后的重取必须剥离旧 If-None-Match',
            );
            expect(
              exportedContent,
              contains('width="98"'),
              reason: 'getFile() 导出的文件必须是全新宽 98 而非已撤销的旧宽 80',
            );
          } finally {
            if (!releaseCond304.isCompleted) releaseCond304.complete();
          }
        });

        // ---- 1b. 匿名 304 校验通过后，在 onBytesReady 等待前次写盘（pending.completed）期间遭跨通道撤销：
        //           放行前次写盘后，下载层必须复核代次并无条件重取宽 98 导出，绝不导出已撤销的宽 80 ----
        const pending304Url = 'https://cdn.example/pending-write-304-getfile.svg';
        await tester.runAsync(() async {
          final firstWriteStarted = Completer<void>();
          final releaseFirstWrite = Completer<void>();
          var firstWriteIntercepted = false;
          var reqCount = 0;
          String? retryIfNoneMatch;

          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != pending304Url) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=0'],
                  'etag': ['"pending-304-v1"'],
                },
              );
            }
            if (reqCount == 2) {
              // getFile() 发出的条件请求正常返回匿名 304，随后在 onBytesReady 中阻塞于 pending.completed。
              expect(options.headers['If-None-Match'], '"pending-304-v1"');
              return ResponseBody.fromBytes(
                const <int>[],
                304,
                headers: {
                  'cache-control': ['public, max-age=600'],
                  'etag': ['"pending-304-v1"'],
                },
              );
            }
            if (reqCount == 3) {
              // 贴纸桶在 304 等待 pending.completed 期间返回 403 + Set-Cookie，推进 URL 撤销代次。
              return ResponseBody.fromString(
                'forbidden',
                403,
                headers: {
                  'set-cookie': ['sid=pending-304-secret; Path=/'],
                },
              );
            }
            // 第 4 次请求应为放行前次写盘后，下载层自动发起的无条件 GET。
            retryIfNoneMatch = options.headers['If-None-Match'] as String?;
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['public, max-age=600'],
                'etag': ['"pending-304-v2"'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dio, svgDio),
              beforeWrite: () async {
                if (firstWriteIntercepted) return;
                firstWriteIntercepted = true;
                if (!firstWriteStarted.isCompleted) {
                  firstWriteStarted.complete();
                }
                await releaseFirstWrite.future;
              },
            );

            // 1. 正文桶首次 fetch 宽 80（max-age=0, 带 ETag），挂起后台写盘。
            final seedBytes = await BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              pending304Url,
            );
            expect(utf8.decode(seedBytes), contains('width="80"'));
            await firstWriteStarted.future;
            expect(reqCount, 1);

            // 2. 同桶调用 getFile()：条件请求正常拿到匿名 304，并进入 onBytesReady 阻塞等待 pending.completed。
            final exportFuture = BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              pending304Url,
            );
            for (var k = 0; k < 50 && reqCount < 2; k++) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            expect(reqCount, 2);
            await Future<void>.delayed(const Duration(milliseconds: 20));

            // 3. 在 304 等待 pending.completed 期间，贴纸桶返回 403 + Set-Cookie 撤销 URL。
            Object? stickerErr;
            try {
              await BlobImageCache.fetch(
                BlobImageCache.stickerOriginalBucket,
                pending304Url,
              );
            } catch (e) {
              stickerErr = e;
            }
            expect(stickerErr, isA<HttpStatusException>());
            expect(reqCount, 3);

            // 4. 放行首次写盘：304 从 pending.completed 醒来后必须复核代次并自动无条件重取宽 98 导出！
            releaseFirstWrite.complete();
            final exportedFile = await exportFuture;
            final exportedContent = await exportedFile.readAsString();
            expect(reqCount, 4, reason: '等待写盘期间被撤销的 304 必须自动无条件重取新正文');
            expect(
              retryIfNoneMatch,
              isNull,
              reason: '自动无条件重取不得携带旧 If-None-Match',
            );
            expect(
              exportedContent,
              contains('width="98"'),
              reason: 'getFile() 绝不能导出等待写盘期间已被撤销的旧宽 80',
            );
          } finally {
            if (!releaseFirstWrite.isCompleted) releaseFirstWrite.complete();
          }
        });

        // ---- 1c. 首次 200 完整落盘后，getFile() 匿名 304 挂起在“第二次” beforeWrite（本次 304 后台写盘）期间被跨桶撤销：
        //          醒来前复核撤销状态，自动发起第 4 次无条件 GET 并导出最新宽 98（绝不交付宽 80）----
        const secondWrite304Url = 'https://cdn.example.com/svg/second-write-304.svg';
        await tester.runAsync(() async {
          final secondWriteStarted = Completer<void>();
          final releaseSecondWrite = Completer<void>();
          var writeCalls = 0;
          var reqCount = 0;
          String? retryIfNoneMatch;
          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != secondWrite304Url) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=0'],
                  'etag': ['"second-write-304-v1"'],
                },
              );
            }
            if (reqCount == 2) {
              return ResponseBody.fromBytes(
                const <int>[],
                304,
                headers: {
                  'cache-control': ['public, max-age=600'],
                  'etag': ['"second-write-304-v1"'],
                },
              );
            }
            if (reqCount == 3) {
              return ResponseBody.fromString(
                'forbidden',
                403,
                headers: {
                  'set-cookie': ['sid=second-write-revoke; Path=/'],
                },
              );
            }
            retryIfNoneMatch = options.headers['If-None-Match'] as String?;
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['public, max-age=600'],
                'etag': ['"second-write-304-v2"'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dio, svgDio),
              beforeWrite: () async {
                writeCalls++;
                // 第 1 次（首次 200）完整放行落盘，仅挂起第 2 次（本次 304 的后台写盘）。
                if (writeCalls != 2) return;
                if (!secondWriteStarted.isCompleted) {
                  secondWriteStarted.complete();
                }
                await releaseSecondWrite.future;
              },
            );

            // 1. 首次 200（宽 80、带 ETag、max-age=0）完整落盘。
            final seedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              secondWrite304Url,
            );
            expect(await seedFile.readAsString(), contains('width="80"'));
            expect(reqCount, 1);
            expect(writeCalls, 1);

            // 2. 同桶调用 getFile()：收到匿名 304 并进入本次 304 写盘等待（挂起在第 2 次 beforeWrite）。
            final exportFuture = BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              secondWrite304Url,
            );
            await secondWriteStarted.future;
            expect(reqCount, 2);
            expect(writeCalls, 2);

            // 3. 在 getFile() 等待本次 304 写盘期间，贴纸桶返回 403 + Set-Cookie 推进 URL 撤销代次。
            Object? stickerErr;
            try {
              await BlobImageCache.fetch(
                BlobImageCache.stickerOriginalBucket,
                secondWrite304Url,
              );
            } catch (e) {
              stickerErr = e;
            }
            expect(stickerErr, isA<HttpStatusException>());
            expect(reqCount, 3);

            // 4. 放行第 2 次写盘：getFile() 醒来复核撤销状态后必须拒绝宽 80，
            //    自动发起第 4 次无条件 GET 并交付最新宽 98 文件！
            releaseSecondWrite.complete();
            final exportedFile = await exportFuture;
            final exportedContent = await exportedFile.readAsString();
            expect(
              reqCount,
              4,
              reason: '等待本次 304 写盘期间被撤销的 getFile() 必须自动发起第 4 次无条件重取',
            );
            expect(
              retryIfNoneMatch,
              isNull,
              reason: '撤销后自动无条件重取绝不得携带旧 If-None-Match',
            );
            expect(
              exportedContent,
              contains('width="98"'),
              reason: 'getFile() 绝不能交付等待本次 304 写盘期间已被撤销的旧宽 80',
            );
          } finally {
            if (!releaseSecondWrite.isCompleted) releaseSecondWrite.complete();
          }
        });

        // ---- 1d. 旧宽 80 已落盘后，新 200（宽 98）在第二次 beforeWrite 写盘失败（模拟磁盘满/rename 失败）：
        //          getFile() 必须显式抛出 FileSystemException（绝不交付宽 80 旧文件），
        //          且磁盘 .http.json 绝不发布宽 98 元数据，内存不残留错配策略 ----
        const writeFailUrl = 'https://cdn.example.com/svg/write-fail-no-stale.svg';
        await tester.runAsync(() async {
          var writeCalls = 0;
          var reqCount = 0;
          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != writeFailUrl) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=0'],
                  'etag': ['"write-fail-w80"'],
                },
              );
            }
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['public, max-age=600'],
                'etag': ['"write-fail-w98"'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          await BlobImageCache.configureForTesting(
            root: isolatedDir,
            client: DioHttpClient.withClients(dio, svgDio),
            beforeWrite: () async {
              writeCalls++;
              if (writeCalls == 2) {
                throw const FileSystemException('disk full');
              }
            },
          );

          final seedFile = await BlobImageCache.getFile(
            BlobImageCache.contentBucket,
            writeFailUrl,
          );
          expect(await seedFile.readAsString(), contains('width="80"'));
          expect(reqCount, 1);

          Object? writeErr;
          try {
            await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              writeFailUrl,
            );
          } catch (e) {
            writeErr = e;
          }
          expect(
            writeErr,
            isA<FileSystemException>(),
            reason: '新响应写盘失败时 getFile() 必须向文件消费者显式报错，绝不返回旧宽 80 文件',
          );
          expect(reqCount, 2, reason: '写盘失败不得静默重发第 3 次网络请求掩盖写入失败');
          expect(
            BlobImageCache.svgPolicy(BlobImageCache.contentBucket, writeFailUrl),
            isNull,
            reason: '写盘失败后必须撤销指向未落盘宽 98 的内存策略，避免与磁盘旧文件错配',
          );
          final metaFile = File('${seedFile.path}.http.json');
          expect(await metaFile.exists(), isTrue);
          final metaJson =
              jsonDecode(await metaFile.readAsString()) as Map<String, dynamic>;
          expect(
            metaJson['etag'],
            '"write-fail-w80"',
            reason: '正文写盘失败时绝不能把宽 98 的元数据覆盖落盘',
          );
          expect(await seedFile.readAsString(), contains('width="80"'));
        });

        // ---- 1d-2. 旧图以 max-age=3600 落盘后，主动刷新收到 no-cache 但正文写盘失败：
        //            残留的旧 1 小时磁盘策略必须被屏蔽，下一次普通 fetch() 绝不得命中旧 1 小时缓存 ----
        const writeFailFreshUrl =
            'https://cdn.example.com/svg/write-fail-fresh-no-revive.svg';
        await tester.runAsync(() async {
          var writeCalls = 0;
          var reqCount = 0;
          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != writeFailFreshUrl) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=3600'],
                  'etag': ['"wf-fresh-v1"'],
                },
              );
            }
            if (reqCount == 2) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['no-cache'],
                  'etag': ['"wf-fresh-v2"'],
                },
              );
            }
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['public, max-age=600'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          await BlobImageCache.configureForTesting(
            root: isolatedDir,
            client: DioHttpClient.withClients(dio, svgDio),
            beforeWrite: () async {
              writeCalls++;
              if (writeCalls == 2) {
                throw const FileSystemException('disk full on body write');
              }
            },
          );

          final seedFile = await BlobImageCache.getFile(
            BlobImageCache.contentBucket,
            writeFailFreshUrl,
          );
          expect(await seedFile.readAsString(), contains('width="80"'));
          expect(await File('${seedFile.path}.http.json').exists(), isTrue);

          // 主动刷新收到 no-cache，但第 2 次写正文失败：旧正文与旧 1 小时 .http.json 均留在磁盘。
          await BlobImageCache.fetch(
            BlobImageCache.contentBucket,
            writeFailFreshUrl,
            revalidate: true,
          );
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(await seedFile.exists(), isTrue);
          expect(await File('${seedFile.path}.http.json').exists(), isTrue);
          expect(
            BlobImageCache.svgPolicy(
              BlobImageCache.contentBucket,
              writeFailFreshUrl,
            ),
            isNull,
          );

          // 下一次普通 fetch()（revalidate: false）必须屏蔽旧 1 小时策略并重走网络拿宽 98。
          final nextBytes = await BlobImageCache.fetch(
            BlobImageCache.contentBucket,
            writeFailFreshUrl,
          );
          expect(reqCount, 3, reason: '刷新写正文失败后普通 fetch() 绝不得重新命中旧 1 小时有效期');
          expect(utf8.decode(nextBytes), contains('width="98"'));
        });

        // ---- 1e. 304 复用磁盘正文等待第二次写盘期间，仅发生目标站点 Cookie 变化并调用
        //          SvgImageCookies.invalidate()（不改登录 generation、不推进 URL 撤销代次）：
        //          getFile() 必须检出 Cookie revision 变化并按新身份无条件重取宽 98 ----
        const cookieWait304Url =
            'https://cdn.example.com/svg/cookie-wait-304.svg';
        await tester.runAsync(() async {
          final secondWriteStarted = Completer<void>();
          final releaseSecondWrite = Completer<void>();
          var writeCalls = 0;
          var reqCount = 0;
          String? currentCookie;
          String? retryCookieHeader;
          String? retryIfNoneMatch;

          SvgImageCookies.configureForTesting((uri) async {
            final cookieValue = currentCookie;
            if (cookieValue == null) return const [];
            return [
              CookieFullInfo(
                name: 'sid',
                value: cookieValue,
                domain: 'cdn.example.com',
                path: '/',
                isSecure: true,
                sameSite: 'none',
                isPartitioned: false,
              ),
            ];
          });

          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != cookieWait304Url) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=0'],
                  'etag': ['"cookie-wait-v1"'],
                },
              );
            }
            if (reqCount == 2) {
              return ResponseBody.fromBytes(
                const <int>[],
                304,
                headers: {
                  'cache-control': ['public, max-age=600'],
                  'etag': ['"cookie-wait-v1"'],
                },
              );
            }
            retryCookieHeader = options.headers['Cookie'] as String?;
            retryIfNoneMatch = options.headers['If-None-Match'] as String?;
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['private, max-age=600'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dio, svgDio),
              beforeWrite: () async {
                writeCalls++;
                if (writeCalls != 2) return;
                if (!secondWriteStarted.isCompleted) {
                  secondWriteStarted.complete();
                }
                await releaseSecondWrite.future;
              },
            );

            final seedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              cookieWait304Url,
            );
            expect(await seedFile.readAsString(), contains('width="80"'));
            expect(reqCount, 1);

            final genBefore = AuthSession().generation;
            final revBefore = SvgImageCookies.urlRevocationOf(cookieWait304Url);
            final exportFuture = BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              cookieWait304Url,
            );
            await secondWriteStarted.future;
            expect(reqCount, 2);

            // 仅推进目标站点 Cookie 并 invalidate()（保持登录 generation 与 URL 撤销代次不变）。
            currentCookie = 'user-b-session';
            SvgImageCookies.invalidate();
            expect(AuthSession().generation, genBefore);
            expect(SvgImageCookies.urlRevocationOf(cookieWait304Url), revBefore);

            releaseSecondWrite.complete();
            final exportedFile = await exportFuture;
            expect(reqCount, 3, reason: '写盘等待期间 Cookie 变化必须触发按新身份重取');
            expect(retryIfNoneMatch, isNull, reason: '切换 Cookie 身份后绝不携带旧匿名 ETag');
            expect(
              retryCookieHeader,
              'sid=user-b-session',
              reason: '重取必须携带最新站点 Cookie',
            );
            expect(
              await exportedFile.readAsString(),
              contains('width="98"'),
              reason: '绝不能交付旧匿名身份对应的宽 80',
            );
          } finally {
            if (!releaseSecondWrite.isCompleted) releaseSecondWrite.complete();
            SvgImageCookies.configureForTesting(null);
          }
        });

        // ---- 1f. 304 + Set-Cookie 进入导出分支并在导出写盘期间发生 Cookie 变化（SvgImageCookies.invalidate()）：
        //          必须清理旧导出副本并按新身份重取宽 98 ----
        const cookieWait304ExportUrl =
            'https://cdn.example.com/svg/cookie-wait-304-export.svg';
        await tester.runAsync(() async {
          final exportWriteStarted = Completer<void>();
          final releaseExportWrite = Completer<void>();
          var writeCalls = 0;
          var reqCount = 0;
          String? currentCookie;
          String? retryCookieHeader;

          SvgImageCookies.configureForTesting((uri) async {
            final cookieValue = currentCookie;
            if (cookieValue == null) return const [];
            return [
              CookieFullInfo(
                name: 'sid',
                value: cookieValue,
                domain: 'cdn.example.com',
                path: '/',
                isSecure: true,
                sameSite: 'none',
                isPartitioned: false,
              ),
            ];
          });

          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != cookieWait304ExportUrl) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=0'],
                  'etag': ['"cookie-export-v1"'],
                },
              );
            }
            if (reqCount == 2) {
              return ResponseBody.fromBytes(
                const <int>[],
                304,
                headers: {
                  'set-cookie': ['sid=temp-304; Path=/'],
                  'etag': ['"cookie-export-v1"'],
                },
              );
            }
            retryCookieHeader = options.headers['Cookie'] as String?;
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['no-store'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dio, svgDio),
              beforeWrite: () async {
                writeCalls++;
                // 第 1 次为首次 200 落盘，第 2 次为 304 + Set-Cookie 的一次性导出副本写入。
                if (writeCalls != 2) return;
                if (!exportWriteStarted.isCompleted) {
                  exportWriteStarted.complete();
                }
                await releaseExportWrite.future;
              },
            );

            final seedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              cookieWait304ExportUrl,
            );
            expect(await seedFile.readAsString(), contains('width="80"'));

            final exportFuture = BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              cookieWait304ExportUrl,
            );
            await exportWriteStarted.future;
            expect(reqCount, 2);

            currentCookie = 'user-c-session';
            SvgImageCookies.invalidate();

            releaseExportWrite.complete();
            final exportedFile = await exportFuture;
            expect(reqCount, 3);
            expect(retryCookieHeader, 'sid=user-c-session');
            expect(await exportedFile.readAsString(), contains('width="98"'));
          } finally {
            if (!releaseExportWrite.isCompleted) releaseExportWrite.complete();
            SvgImageCookies.configureForTesting(null);
          }
        });

        // ---- 1g. 私有 SVG 导出写盘期间 Cookie 自然到期（不改 generation、不调 invalidate()、不推撤销代次）：
        //          getFile() 必须按到期后的凭据核验删除旧导出副本并重取新图 ----
        const expiringCookieUrl =
            'https://cdn.example.com/svg/expiring-cookie-export.svg';
        await tester.runAsync(() async {
          final singleHopDir = await isolatedDir!.createTemp('single-hop-exp-');
          var reqCount = 0;
          String? secondCookieHeader;
          final cookieExpiry = DateTime.now()
              .add(const Duration(milliseconds: 90))
              .millisecondsSinceEpoch;
          SvgImageCookies.configureForTesting((uri) async {
            return [
              CookieFullInfo(
                name: 'sid',
                value: 'short-lived',
                domain: 'cdn.example.com',
                path: '/',
                isSecure: true,
                sameSite: 'none',
                isPartitioned: false,
                expiresMillis: cookieExpiry,
              ),
            ];
          });

          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != expiringCookieUrl) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              expect(options.headers['Cookie'], 'sid=short-lived');
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['private, no-store'],
                },
              );
            }
            secondCookieHeader = options.headers['Cookie'] as String?;
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['public, max-age=600'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            var exportWrites = 0;
            await BlobImageCache.configureForTesting(
              root: singleHopDir,
              client: DioHttpClient.withClients(dio, svgDio),
              beforeWrite: () async {
                exportWrites++;
                if (exportWrites == 1) {
                  // 在首次导出写盘期间等待 Cookie 自然过期（全程不调用 invalidate）。
                  await Future<void>.delayed(const Duration(milliseconds: 140));
                }
              },
            );

            final revBefore = SvgImageCookies.revision;
            final genBefore = AuthSession().generation;
            final exportedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              expiringCookieUrl,
            );
            expect(SvgImageCookies.revision, revBefore);
            expect(AuthSession().generation, genBefore);
            expect(reqCount, 2, reason: '导出写盘期间 Cookie 自然到期必须触发按新凭据重取');
            expect(secondCookieHeader, isNull, reason: '到期后的重取不得再携带已过期 Cookie');
            expect(
              await exportedFile.readAsString(),
              contains('width="98"'),
              reason: '绝不能交付到期前旧身份对应的私有宽 80',
            );
            // 显式核验旧宽 80 的一次性导出副本已被清理，独立目录中仅剩最终交付文件。
            final leftoverStaleExports = singleHopDir
                .listSync(recursive: true)
                .whereType<File>()
                .where((f) => f.path.endsWith('.svg'))
                .where((f) => f.readAsStringSync().contains('width="80"'))
                .toList();
            expect(
              leftoverStaleExports,
              isEmpty,
              reason: '到期失效的旧宽 80 导出副本必须已从磁盘删除',
            );
          } finally {
            SvgImageCookies.configureForTesting(null);
            if (await singleHopDir.exists()) {
              await singleHopDir.delete(recursive: true);
            }
          }
        });

        // ---- 1g-2. 多跳重定向私有 SVG 导出：写盘期间跳 0 先到期，刷新跳 0 的异步等待期间
        //            跳 1 私有 Cookie 刚好自然到期；最后一次整链同步复核必须抓出跳 1 到期、
        //            删除旧宽 80 导出副本并重取宽 98 ----
        const multiHopEntryUrl =
            'https://edge.example.com/svg/multi-hop-expiring.svg';
        const multiHopTargetUrl =
            'https://origin.example.com/svg/multi-hop-target.svg';
        await tester.runAsync(() async {
          final multiHopDir = await isolatedDir!.createTemp('multi-hop-exp-');
          try {
            var entryRefreshCalls = 0;
            var targetRequests = 0;
            String? secondTargetCookie;
            var hop0Expiry = DateTime.now()
                .add(const Duration(milliseconds: 60))
                .millisecondsSinceEpoch;
            final hop1Expiry = DateTime.now()
                .add(const Duration(milliseconds: 115))
                .millisecondsSinceEpoch;

            SvgImageCookies.configureForTesting((uri) async {
              if (uri.host == 'edge.example.com') {
                entryRefreshCalls++;
                if (entryRefreshCalls >= 2) {
                  // 刷新跳 0 耗时 70ms，使跳 1 的私有 Cookie 在刷新跳 0 期间刚好自然到期；
                  // 跳 0 自身凭据不变且续期到 30 秒后。
                  await Future<void>.delayed(const Duration(milliseconds: 70));
                  hop0Expiry = DateTime.now()
                      .add(const Duration(seconds: 30))
                      .millisecondsSinceEpoch;
                }
                return [
                  CookieFullInfo(
                    name: 'edge_sid',
                    value: 'same-edge',
                    domain: 'edge.example.com',
                    path: '/',
                    isSecure: true,
                    sameSite: 'none',
                    isPartitioned: false,
                    expiresMillis: hop0Expiry,
                  ),
                ];
              }
              if (uri.host == 'origin.example.com') {
                return [
                  CookieFullInfo(
                    name: 'origin_sid',
                    value: 'short-origin',
                    domain: 'origin.example.com',
                    path: '/',
                    isSecure: true,
                    sameSite: 'none',
                    isPartitioned: false,
                    expiresMillis: hop1Expiry,
                  ),
                ];
              }
              return const [];
            });

            final adapter = _CallbackAdapter((options) async {
              final u = options.uri.toString();
              if (u == multiHopEntryUrl) {
                return ResponseBody.fromBytes(
                  const <int>[],
                  302,
                  headers: {
                    'location': [multiHopTargetUrl],
                  },
                );
              }
              if (u == multiHopTargetUrl) {
                targetRequests++;
                if (targetRequests == 1) {
                  expect(options.headers['Cookie'], 'origin_sid=short-origin');
                  return ResponseBody.fromBytes(
                    utf8.encode(svgDoc(80)),
                    200,
                    headers: {
                      Headers.contentTypeHeader: ['image/svg+xml'],
                      'cache-control': ['private, no-store'],
                    },
                  );
                }
                secondTargetCookie = options.headers['Cookie'] as String?;
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(98)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['private, no-store'],
                  },
                );
              }
              return ResponseBody.fromBytes(const <int>[], 404);
            });
            final dio = Dio()..httpClientAdapter = adapter;
            final svgDio = Dio()..httpClientAdapter = adapter;
            svgDio.interceptors
              ..add(SvgImageCookieInterceptor())
              ..add(RedirectInterceptor(svgDio));

            var exportWrites = 0;
            await BlobImageCache.configureForTesting(
              root: multiHopDir,
              client: DioHttpClient.withClients(dio, svgDio),
              beforeWrite: () async {
                exportWrites++;
                if (exportWrites == 1) {
                  // 挂起 75ms：此时跳 0（60ms）已到期，但跳 1（115ms）尚未到期。
                  await Future<void>.delayed(const Duration(milliseconds: 75));
                }
              },
            );

            final exportedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              multiHopEntryUrl,
            );
            expect(
              targetRequests,
              2,
              reason: '刷新跳 0 期间跳 1 私有 Cookie 到期必须被整链复核捕获并触发重取',
            );
            expect(secondTargetCookie, isNull, reason: '跳 1 私有 Cookie 到期后不得再发送');
            expect(await exportedFile.readAsString(), contains('width="98"'));
            final staleExports = multiHopDir
                .listSync(recursive: true)
                .whereType<File>()
                .where((f) => f.path.endsWith('.svg'))
                .where((f) => f.readAsStringSync().contains('width="80"'))
                .toList();
            expect(staleExports, isEmpty, reason: '多跳过期后的旧宽 80 导出副本必须已删除');
          } finally {
            SvgImageCookies.configureForTesting(null);
            if (await multiHopDir.exists()) {
              await multiHopDir.delete(recursive: true);
            }
          }
        });

        // ---- 1g-3. 重定向离开产生校验器的 URI 时剥离条件头：入口 A 与目标 B 使用相同 ETag、不同图片，
        //            A 后来 302 跳转至 B，首次访问 B 绝不得转发 A 的 If-None-Match 误得 304，直接拿到 B 的宽 98 ----
        const redirectSameEtagEntryUrl =
            'https://edge.example.com/svg/redirect-same-etag-a.svg';
        const redirectSameEtagTargetUrl =
            'https://origin.example.com/svg/redirect-same-etag-b.svg';
        await tester.runAsync(() async {
          final redirectEtagDir = await isolatedDir!.createTemp(
            'redirect-same-etag-',
          );
          try {
            var entryCalls = 0;
            var targetCalls = 0;
            String? targetIfNoneMatch;
            String? targetIfModifiedSince;

            final adapter = _CallbackAdapter((options) async {
              final u = options.uri.toString();
              if (u == redirectSameEtagEntryUrl) {
                entryCalls++;
                if (entryCalls == 1) {
                  return ResponseBody.fromBytes(
                    utf8.encode(svgDoc(80)),
                    200,
                    headers: {
                      Headers.contentTypeHeader: ['image/svg+xml'],
                      'cache-control': ['public, max-age=0'],
                      'etag': ['"shared-etag"'],
                      'last-modified': ['Wed, 21 Oct 2015 07:28:00 GMT'],
                    },
                  );
                }
                return ResponseBody.fromBytes(
                  const <int>[],
                  302,
                  headers: {
                    'location': [redirectSameEtagTargetUrl],
                  },
                );
              }
              if (u == redirectSameEtagTargetUrl) {
                targetCalls++;
                targetIfNoneMatch = options.headers['If-None-Match'] as String?;
                targetIfModifiedSince =
                    options.headers['If-Modified-Since'] as String?;
                // 模拟目标 B 恰好拥有相同的 ETag：若收到 If-None-Match 就会合法返回 304！
                if (targetIfNoneMatch == '"shared-etag"') {
                  return ResponseBody.fromBytes(
                    const <int>[],
                    304,
                    headers: {
                      'etag': ['"shared-etag"'],
                    },
                  );
                }
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(98)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['public, max-age=600'],
                    'etag': ['"shared-etag"'],
                  },
                );
              }
              return ResponseBody.fromBytes(const <int>[], 404);
            });
            final dio = Dio()..httpClientAdapter = adapter;
            final svgDio = Dio()..httpClientAdapter = adapter;
            svgDio.interceptors
              ..add(SvgImageCookieInterceptor())
              ..add(RedirectInterceptor(svgDio));

            await BlobImageCache.configureForTesting(
              root: redirectEtagDir,
              client: DioHttpClient.withClients(dio, svgDio),
            );

            final seedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              redirectSameEtagEntryUrl,
            );
            expect(await seedFile.readAsString(), contains('width="80"'));
            expect(entryCalls, 1);

            final redirectedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              redirectSameEtagEntryUrl,
            );
            expect(targetCalls, 1, reason: '首次重定向至目标 B 就应直接返回 B 的正文');
            expect(
              targetIfNoneMatch,
              isNull,
              reason: '重定向离开入口 A 后绝不得向 B 转发 A 的 If-None-Match',
            );
            expect(
              targetIfModifiedSince,
              isNull,
              reason: '重定向离开入口 A 后绝不得向 B 转发 A 的 If-Modified-Since',
            );
            expect(
              await redirectedFile.readAsString(),
              contains('width="98"'),
              reason: '必须交付目标 B 的宽 98 图片，绝不能误复用 A 的宽 80',
            );
          } finally {
            if (await redirectEtagDir.exists()) {
              await redirectEtagDir.delete(recursive: true);
            }
          }
        });

        // ---- 1g-4. 展示层 DiscourseSvgView 遇到 isIncomplete 但经来源/哈希/序号核对带实际多跳 hops 的响应：
        //            必须保留目标跳短期 Cookie 的到期定时器（同时禁止跨帖共享），目标 Cookie 到期后自动刷新界面 ----
        const incompleteMultiHopUrl =
            'https://edge.example.com/svg/incomplete-multihop-display.svg';
        const incompleteMultiHopTargetUrl =
            'https://origin.example.com/svg/incomplete-multihop-target.svg';
        var incompleteDisplayReqs = 0;
        {
          final targetExpiry = DateTime.now()
              .add(const Duration(milliseconds: 600))
              .millisecondsSinceEpoch;
          SvgImageCookies.configureForTesting((uri) async {
            if (uri.host == 'origin.example.com') {
              return [
                CookieFullInfo(
                  name: 'origin_sid',
                  value: 'short-display-hop',
                  domain: 'origin.example.com',
                  path: '/',
                  isSecure: true,
                  sameSite: 'none',
                  isPartitioned: false,
                  expiresMillis: targetExpiry,
                ),
              ];
            }
            return const [];
          });
          final targetSnap = await tester.runAsync(
            () => SvgImageCookies.forRequest(
              Uri.parse(incompleteMultiHopTargetUrl),
              refresh: true,
            ),
          );
          final incompleteBytes = Uint8List.fromList(utf8.encode(svgDoc(80)));
          final incompleteHash = md5.convert(incompleteBytes).toString();
          SvgImageCookies.attachTraceToBytes(
            incompleteBytes,
            SvgImageCredentialTrace(
              originUrl: incompleteMultiHopUrl,
              hops: [
                SvgImageCredentialHop(
                  uri: Uri.parse(incompleteMultiHopUrl),
                  isRedirectHop: false,
                  cacheKey: SvgImageCookieSnapshot.anonymousCacheKey,
                  validUntil: DateTime.now().add(const Duration(seconds: 30)),
                ),
                SvgImageCredentialHop(
                  uri: Uri.parse(incompleteMultiHopTargetUrl),
                  isRedirectHop: true,
                  cacheKey: targetSnap!.redirectCacheKey,
                  validUntil: targetSnap.validUntil,
                ),
              ],
              hasSetCookie: false,
              generation: AuthSession().generation,
              cookieRevision: SvgImageCookies.revision,
              contentHash: incompleteHash,
              isIncomplete: true,
              urlRevocation: SvgImageCookies.urlRevocationOf(
                incompleteMultiHopUrl,
              ),
            ),
          );

          final displayAdapter = _CallbackAdapter((options) async {
            if (options.uri.toString() == incompleteMultiHopUrl) {
              incompleteDisplayReqs++;
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(98)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            return ResponseBody.fromBytes(const <int>[], 404);
          });
          final dDio = Dio()..httpClientAdapter = displayAdapter;
          final dSvgDio = Dio()..httpClientAdapter = displayAdapter;
          dSvgDio.interceptors.add(SvgImageCookieInterceptor());
          await tester.runAsync(
            () => BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dDio, dSvgDio),
            ),
          );

          try {
            await pump(
              tester,
              SvgPresentationScope(
                key: const ValueKey('incomplete-multihop-expiry'),
                session: Object(),
                child: DiscourseSvgView(
                  url: incompleteMultiHopUrl,
                  initialBytes: incompleteBytes,
                ),
              ),
            );
            await waitFor(
              tester,
              () => image().evaluate().isNotEmpty && shown(tester).width == 80,
            );
            // 目标跳短期 Cookie 自然到期（入口始终匿名、不改 revision/generation）：
            // 展示层必须按保留下来的目标跳 hops 自动触发到期核验并刷新为宽 98。
            await tester.runAsync(() async {
              final waitMs =
                  targetExpiry - DateTime.now().millisecondsSinceEpoch + 60;
              if (waitMs > 0) {
                await Future<void>.delayed(Duration(milliseconds: waitMs));
              }
            });
            await waitFor(
              tester,
              () =>
                  incompleteDisplayReqs >= 1 &&
                  image().evaluate().isNotEmpty &&
                  shown(tester).width == 98,
            );
            expect(incompleteDisplayReqs, 1);
          } finally {
            await pump(tester, const SizedBox.shrink());
            SvgImageCookies.configureForTesting(null);
            // 排空 FakeAsync 区域发起的后台写盘，避免后续 runAsync 中的 configureForTesting 死锁。
            var drained = false;
            unawaited(
              BlobImageCache.configureForTesting(
                root: isolatedDir,
              ).then((_) => drained = true),
            );
            await waitFor(tester, () => drained);
          }
        }

        // ---- 1h. 写盘等待期间内存 _svgPolicies 因 256 条 LRU 淘汰移除目标策略：
        //          (1) 先落盘旧 max-age=3600 策略，主动刷新拿到同正文宽 80 + no-cache 挂起写盘，
        //              淘汰内存策略后在放行前发普通 fetch() 绝不得把旧 max-age=3600 回填进内存或命中新鲜期；
        //          (2) 放行目标写盘后，getFile() 通过校验磁盘 .http.json 正常成功交付宽 80，且后续仍按新 no-cache 重验 ----
        const lruEvictedUrl =
            'https://cdn.example.com/svg/lru-evicted-policy.svg';
        await tester.runAsync(() async {
          final targetWriteStarted = Completer<void>();
          final releaseTargetWrite = Completer<void>();
          var targetReqCount = 0;
          var writeCount = 0;
          final adapter = _CallbackAdapter((options) async {
            final u = options.uri.toString();
            if (u == lruEvictedUrl) {
              targetReqCount++;
              if (targetReqCount == 1) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['public, max-age=3600'],
                    'etag': ['"lru-v1"'],
                  },
                );
              }
              if (targetReqCount == 2) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['no-cache'],
                    'etag': ['"lru-v2"'],
                  },
                );
              }
              if (targetReqCount == 3) {
                // 在第 2 次写盘挂起且内存被 LRU 淘汰期间，普通 fetch() 必须走网络而非命中旧 1 小时缓存。
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['no-cache'],
                    'etag': ['"lru-v3"'],
                  },
                );
              }
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(98)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(64)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['no-store'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dio, svgDio),
              beforeWrite: () async {
                writeCount++;
                // 仅挂起第 2 次写入（主动刷新拿到同正文宽 80 + no-cache 的落盘）。
                if (writeCount != 2) return;
                if (!targetWriteStarted.isCompleted) {
                  targetWriteStarted.complete();
                }
                await releaseTargetWrite.future;
              },
            );

            // 1. 先完整落盘旧策略（宽 80 + max-age=3600）。
            final seedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              lruEvictedUrl,
            );
            expect(await seedFile.readAsString(), contains('width="80"'));
            expect(targetReqCount, 1);

            // 2. 主动刷新拿到同正文宽 80 + no-cache，挂起在第 2 次写盘。
            final refreshFuture = BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              lruEvictedUrl,
              revalidate: true,
            );
            await targetWriteStarted.future;
            expect(targetReqCount, 2);

            // 3. 用 260 个不同 no-store SVG 填满并淘汰 _svgPolicies 的 256 条 LRU。
            for (var k = 0; k < 260; k++) {
              await BlobImageCache.fetch(
                BlobImageCache.contentBucket,
                'https://cdn.example.com/svg/lru-filler-$k.svg',
              );
            }
            expect(
              BlobImageCache.svgPolicy(
                BlobImageCache.contentBucket,
                lruEvictedUrl,
              ),
              isNull,
            );

            // 4. 在新写盘尚未落盘时发起普通 fetch()：绝不能从磁盘回读旧 max-age=3600 写回内存或命中新鲜期！
            final concurrentNormalFetch = BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              lruEvictedUrl,
            );
            for (var w = 0; w < 50 && targetReqCount < 3; w++) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            expect(
              targetReqCount,
              3,
              reason: '写盘在途且内存策略被 LRU 淘汰时，普通 fetch() 绝不能读回旧 1 小时磁盘策略命中缓存',
            );

            // 5. 放行第 2 次写盘，等待全部完成；随后再发普通 fetch() 验证新 no-cache 策略仍生效（请求 4 拿到宽 98）。
            releaseTargetWrite.complete();
            await refreshFuture;
            await concurrentNormalFetch;
            await Future<void>.delayed(const Duration(milliseconds: 40));

            final afterCommitBytes = await BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              lruEvictedUrl,
            );
            expect(
              targetReqCount,
              4,
              reason: '新 no-cache 策略提交后，普通 fetch() 必须继续重验，绝不能被旧 1 小时策略污染',
            );
            expect(utf8.decode(afterCommitBytes), contains('width="98"'));

            // 6. 验证 256 LRU 淘汰后磁盘元数据已提交的正常 getFile() 仍可成功交付。
            for (var k = 0; k < 260; k++) {
              await BlobImageCache.fetch(
                BlobImageCache.contentBucket,
                'https://cdn.example.com/svg/lru-filler2-$k.svg',
              );
            }
            expect(
              BlobImageCache.svgPolicy(
                BlobImageCache.contentBucket,
                lruEvictedUrl,
              ),
              isNull,
            );
            final fileAfterLru = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              lruEvictedUrl,
            );
            expect(
              await fileAfterLru.readAsString(),
              contains('width="98"'),
              reason: '内存策略被 LRU 淘汰但磁盘正文和元数据已提交时，getFile() 必须正常交付',
            );
          } finally {
            if (!releaseTargetWrite.isCompleted) releaseTargetWrite.complete();
          }
        });

        // ---- 1h-2. 两个写盘槽均被占用、目标刷新尚在“等待写盘名额”队列时被 260 URL 淘汰内存策略：
        //            普通 fetch() 绝不得回读旧 max-age=3600 策略命中新鲜期；
        //            等槽位释放且新 no-cache 提交完成后，内存与磁盘均生效新 no-cache 策略 ----
        const waitingSlotUrl =
            'https://cdn.example.com/svg/waiting-slot-no-stale-policy.svg';
        const blocker1Url = 'https://cdn.example.com/svg/write-slot-blocker-1.svg';
        const blocker2Url = 'https://cdn.example.com/svg/write-slot-blocker-2.svg';
        await tester.runAsync(() async {
          final slot1Blocked = Completer<void>();
          final slot2Blocked = Completer<void>();
          final releaseSlots = Completer<void>();
          var writeIndex = 0;
          var targetReqs = 0;
          final adapter = _CallbackAdapter((options) async {
            final u = options.uri.toString();
            if (u == waitingSlotUrl) {
              targetReqs++;
              if (targetReqs == 1) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['public, max-age=3600'],
                    'etag': ['"wait-slot-v1"'],
                  },
                );
              }
              if (targetReqs == 2) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['no-cache'],
                    'etag': ['"wait-slot-v2"'],
                  },
                );
              }
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(98)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            if (u == blocker1Url || u == blocker2Url) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(60)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(64)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['no-store'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dio, svgDio),
              beforeWrite: () async {
                writeIndex++;
                if (writeIndex == 2) {
                  if (!slot1Blocked.isCompleted) slot1Blocked.complete();
                  await releaseSlots.future;
                } else if (writeIndex == 3) {
                  if (!slot2Blocked.isCompleted) slot2Blocked.complete();
                  await releaseSlots.future;
                }
              },
            );

            // 1. 先完整落盘旧宽 80 + max-age=3600。
            final seedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              waitingSlotUrl,
            );
            expect(await seedFile.readAsString(), contains('width="80"'));

            // 2. 用两个公开 SVG 占满全部 2 个写盘槽。
            await BlobImageCache.fetch(BlobImageCache.contentBucket, blocker1Url);
            await BlobImageCache.fetch(BlobImageCache.contentBucket, blocker2Url);
            await Future.wait([slot1Blocked.future, slot2Blocked.future]);

            // 3. 发起目标刷新（拿到同宽 80 + no-cache），它会停在“等待写盘名额”队列中。
            final waitingRefresh = BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              waitingSlotUrl,
              revalidate: true,
            );
            for (var k = 0; k < 50 && targetReqs < 2; k++) {
              await Future<void>.delayed(const Duration(milliseconds: 10));
            }
            expect(targetReqs, 2);
            await Future<void>.delayed(const Duration(milliseconds: 20));

            // 4. 在目标仍在等写盘名额时，用 260 个 no-store URL 挤掉内存策略。
            for (var k = 0; k < 260; k++) {
              await BlobImageCache.fetch(
                BlobImageCache.contentBucket,
                'https://cdn.example.com/svg/wait-slot-evict-$k.svg',
              );
            }
            expect(
              BlobImageCache.svgPolicy(
                BlobImageCache.contentBucket,
                waitingSlotUrl,
              ),
              isNull,
            );

            // 5. 此时发起普通 fetch()：绝不能从磁盘回读旧 max-age=3600 提前返回！
            var normalCompletedBeforeRelease = false;
            final normalFetchDuringWait = BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              waitingSlotUrl,
            ).then((bytes) {
              normalCompletedBeforeRelease = true;
              return bytes;
            });
            await Future<void>.delayed(const Duration(milliseconds: 30));
            expect(
              normalCompletedBeforeRelease,
              isFalse,
              reason: '等待写盘名额期间绝不能回读旧 max-age=3600 策略直接命中新鲜期返回',
            );

            // 6. 释放两个写盘槽，等刷新提交完成后再发普通 fetch()：新 no-cache 必须生效并拉取宽 98！
            releaseSlots.complete();
            await Future.wait([waitingRefresh, normalFetchDuringWait]);
            await Future<void>.delayed(const Duration(milliseconds: 40));

            final afterCommit = await BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              waitingSlotUrl,
            );
            expect(targetReqs, 3, reason: '提交后的新 no-cache 策略必须持续生效');
            expect(utf8.decode(afterCommit), contains('width="98"'));
          } finally {
            if (!releaseSlots.isCompleted) releaseSlots.complete();
          }
        });

        // ---- 1i. 正文相同但服务端将策略收紧为 no-cache，正文写入成功而 .http.json 元数据提交失败：
        //          即使失败前原内存策略已被 256 LRU 淘汰、且旧 .http.json 无法删除并再次经历 260 次 LRU 冲洗，
        //          独立的 URL 撤销代次仍永久阻断旧 1 小时有效期复活 ----
        const metaFailUrl = 'https://cdn.example.com/svg/meta-write-fail.svg';
        await tester.runAsync(() async {
          final secondWriteStarted = Completer<void>();
          final releaseSecondWrite = Completer<void>();
          var writeCalls = 0;
          var reqCount = 0;
          final adapter = _CallbackAdapter((options) async {
            final u = options.uri.toString();
            if (u != metaFailUrl) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(64)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['no-store'],
                },
              );
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=3600'],
                  'etag': ['"meta-v1"'],
                },
              );
            }
            if (reqCount == 2) {
              // 主动刷新返回相同宽 80 正文，但策略改为 no-cache。
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['no-cache'],
                  'etag': ['"meta-v1"'],
                },
              );
            }
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['public, max-age=600'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dio, svgDio),
              beforeWrite: () async {
                writeCalls++;
                if (writeCalls != 2) return;
                if (!secondWriteStarted.isCompleted) {
                  secondWriteStarted.complete();
                }
                await releaseSecondWrite.future;
              },
            );

            final seedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              metaFailUrl,
            );
            final metaFile = File('${seedFile.path}.http.json');
            final metaTmpDir = Directory('${metaFile.path}.tmp');
            expect(await metaFile.exists(), isTrue);
            final oldMetaBackup = await metaFile.readAsString();

            // 在 `.http.json.tmp` 路径创建目录，真实注入“正文写入成功但元数据写入失败”。
            await metaTmpDir.create(recursive: true);
            try {
              final refreshFuture = BlobImageCache.fetch(
                BlobImageCache.contentBucket,
                metaFailUrl,
                revalidate: true,
              );
              await secondWriteStarted.future;
              // 在元数据写失败前就用 260 个 URL 挤掉目标内存策略（覆盖 identical == false 路径）。
              for (var k = 0; k < 260; k++) {
                await BlobImageCache.fetch(
                  BlobImageCache.contentBucket,
                  'https://cdn.example.com/svg/meta-fail-evict-a-$k.svg',
                );
              }
              releaseSecondWrite.complete();
              await refreshFuture;
              await Future<void>.delayed(const Duration(milliseconds: 50));
              expect(
                await metaFile.exists(),
                isFalse,
                reason: '元数据写入失败后必须删除旧 .http.json，绝不能残留旧 1 小时有效期',
              );
              // 进一步模拟“旧 .http.json 因目录只读未能删除”并再次冲洗 260 项内存 LRU：
              // 独立推进的 URL 撤销代次仍须阻止旧 1 小时元数据被本进程复用！
              await metaFile.writeAsString(oldMetaBackup, flush: true);
              for (var k = 0; k < 260; k++) {
                await BlobImageCache.fetch(
                  BlobImageCache.contentBucket,
                  'https://cdn.example.com/svg/meta-fail-evict-b-$k.svg',
                );
              }
            } finally {
              if (await metaTmpDir.exists()) {
                await metaTmpDir.delete(recursive: true);
              }
            }

            // 下次普通 fetch()（revalidate: false）必须重新请求拿到宽 98，不得命中旧 1 小时缓存。
            final nextBytes = await BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              metaFailUrl,
            );
            expect(reqCount, 3, reason: '旧元数据已按独立撤销代次失效，普通 fetch() 必须重验');
            expect(utf8.decode(nextBytes), contains('width="98"'));
          } finally {
            if (!releaseSecondWrite.isCompleted) releaseSecondWrite.complete();
          }
        });

        // ---- 1j. 条件请求 304 在途期间 Cookie 变化并调 SvgImageCookies.invalidate()：
        //          下载层已自动按新身份取回 200（宽 98），getFile() 必须直接交付，绝不多发第 4 次重复 GET ----
        const inflightCookie304Url =
            'https://cdn.example.com/svg/inflight-cookie-304-no-dup.svg';
        await tester.runAsync(() async {
          var reqCount = 0;
          String? currentCookie;
          String? retryCookieHeader;
          String? retryIfNoneMatch;

          SvgImageCookies.configureForTesting((uri) async {
            final cookieValue = currentCookie;
            if (cookieValue == null) return const [];
            return [
              CookieFullInfo(
                name: 'sid',
                value: cookieValue,
                domain: 'cdn.example.com',
                path: '/',
                isSecure: true,
                sameSite: 'none',
                isPartitioned: false,
              ),
            ];
          });

          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != inflightCookie304Url) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=0'],
                  'etag': ['"inflight-304-v1"'],
                },
              );
            }
            if (reqCount == 2) {
              // 条件请求已在途：在返回 304 前站点 Cookie 变更并 invalidate()。
              currentCookie = 'user-inflight-b';
              SvgImageCookies.invalidate();
              return ResponseBody.fromBytes(
                const <int>[],
                304,
                headers: {
                  'cache-control': ['public, max-age=600'],
                  'etag': ['"inflight-304-v1"'],
                },
              );
            }
            if (reqCount == 3) {
              retryCookieHeader = options.headers['Cookie'] as String?;
              retryIfNoneMatch = options.headers['If-None-Match'] as String?;
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(98)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['private, max-age=600'],
                },
              );
            }
            // 若 getFile() 误判并多发第 4 次请求，直接抛错暴露缺陷！
            throw DioException.connectionError(
              requestOptions: options,
              reason: 'unexpected duplicate GET after 304 retry',
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dio, svgDio),
            );

            final seedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              inflightCookie304Url,
            );
            expect(await seedFile.readAsString(), contains('width="80"'));

            final exportedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              inflightCookie304Url,
            );
            expect(reqCount, 3, reason: '下载层已按新身份取回 200，getFile() 绝不得多发第 4 次重复 GET');
            expect(retryIfNoneMatch, isNull);
            expect(retryCookieHeader, 'sid=user-inflight-b');
            expect(await exportedFile.readAsString(), contains('width="98"'));
          } finally {
            SvgImageCookies.configureForTesting(null);
          }
        });

        // ---- 1k. 条件请求 304 在途期间切换登录账号（AuthSession().advance()）：
        //          (1) 切号前发起的调用者由 getFile 捕获旧 304 切号 StateError 并以新账号无条件重取；
        //          (2) 切号后才发起的同匿名 CDN 第二个调用者按登录代次隔离在途下载，绝不加入旧 304 抛错 ----
        const inflightAuth304Url =
            'https://cdn.example.com/svg/inflight-auth-304.svg';
        await tester.runAsync(() async {
          final holdOld304 = Completer<void>();
          final old304Entered = Completer<void>();
          var reqCount = 0;
          String? retryIfNoneMatch;

          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != inflightAuth304Url) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=0'],
                  'etag': ['"inflight-auth-v1"'],
                },
              );
            }
            if (reqCount == 2) {
              // 账号 A 的条件请求在途挂起，等待外部切号并由账号 B 发起第二个并发 getFile()。
              if (!old304Entered.isCompleted) old304Entered.complete();
              await holdOld304.future;
              return ResponseBody.fromBytes(
                const <int>[],
                304,
                headers: {
                  'cache-control': ['public, max-age=600'],
                  'etag': ['"inflight-auth-v1"'],
                },
              );
            }
            retryIfNoneMatch = options.headers['If-None-Match'] as String?;
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['public, max-age=600'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dio, svgDio),
            );

            final seedFile = await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              inflightAuth304Url,
            );
            expect(await seedFile.readAsString(), contains('width="80"'));

            // 1. 账号 A 发起 getFile()，条件请求 2 在途挂起。
            final accountAFuture = BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              inflightAuth304Url,
            );
            await old304Entered.future;

            // 2. 切换登录账号到 B（两账号访问同一匿名 CDN，cookieKey 均为 anonymous），
            //    并立刻以账号 B 发起第二个 getFile()：按登录代次隔离，绝不加入旧 304！
            AuthSession().advance();
            final accountBFuture = BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              inflightAuth304Url,
            );
            final fileB = await accountBFuture;
            expect(
              await fileB.readAsString(),
              contains('width="98"'),
              reason: '切号后发起的第二个调用者必须独立获取宽 98，绝不因加入旧 304 收到 StateError',
            );

            // 3. 放行账号 A 的旧 304：账号 A 捕获切号 StateError 后切换至账号 B 干净返回宽 98。
            holdOld304.complete();
            final fileA = await accountAFuture;
            expect(await fileA.readAsString(), contains('width="98"'));
            expect(retryIfNoneMatch, isNull);
          } finally {
            if (!holdOld304.isCompleted) holdOld304.complete();
          }
        });

        // ---- 1l. 匿名 200 收紧为 Cache-Control: no-store（无 Set-Cookie）时，若旧正文与旧 `.http.json`
        //          均因只读目录删不掉（跨平台通过可控 beforeDelete 注入），先确认两者均仍存在于磁盘，
        //          再冲洗 260 项内存 LRU，断言普通 fetch() 仍走网络拿宽 98（证明独立屏蔽生效）----
        const noStoreUnremovableUrl =
            'https://cdn.example.com/svg/no-store-unremovable-meta.svg';
        await tester.runAsync(() async {
          var reqCount = 0;
          var failDelete = false;
          final adapter = _CallbackAdapter((options) async {
            final u = options.uri.toString();
            if (u != noStoreUnremovableUrl) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(64)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['no-store'],
                },
              );
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=3600'],
                },
              );
            }
            if (reqCount == 2) {
              // 纯匿名 200 收紧为 no-store（无 Set-Cookie，不会触发 URL 撤销代次）。
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(91)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['no-store'],
                },
              );
            }
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['no-store'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          await BlobImageCache.configureForTesting(
            root: isolatedDir,
            client: DioHttpClient.withClients(dio, svgDio),
            beforeDelete: (file) async {
              if (failDelete) {
                throw FileSystemException('read-only fs', file.path);
              }
            },
          );

          final seedFile = await BlobImageCache.getFile(
            BlobImageCache.contentBucket,
            noStoreUnremovableUrl,
          );
          final metaFile = File('${seedFile.path}.http.json');
          expect(await seedFile.exists(), isTrue);
          expect(await metaFile.exists(), isTrue);

          // 跨平台可控注入删除失败：确保旧 SVG 正文和旧 1 小时 `.http.json` 同时保留在磁盘上。
          failDelete = true;
          final noStoreBytes = await BlobImageCache.fetch(
            BlobImageCache.contentBucket,
            noStoreUnremovableUrl,
            revalidate: true,
          );
          expect(utf8.decode(noStoreBytes), contains('width="91"'));
          expect(await seedFile.exists(), isTrue, reason: '旧 SVG 正文必须仍留在磁盘');
          expect(await seedFile.readAsString(), contains('width="80"'));
          expect(await metaFile.exists(), isTrue, reason: '旧 1 小时元数据必须仍留在磁盘');

          // 彻底冲洗 256 项 _svgPolicies LRU，确认残留的旧正文 + 旧 1 小时 `.http.json` 仍被独立屏蔽。
          for (var k = 0; k < 260; k++) {
            await BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              'https://cdn.example.com/svg/nostore-evict-$k.svg',
            );
          }
          expect(
            BlobImageCache.svgPolicy(
              BlobImageCache.contentBucket,
              noStoreUnremovableUrl,
            ),
            isNull,
          );

          final afterNoStore = await BlobImageCache.fetch(
            BlobImageCache.contentBucket,
            noStoreUnremovableUrl,
          );
          expect(
            reqCount,
            3,
            reason: '旧正文与旧 1 小时元数据同时留存磁盘时，独立屏蔽仍须阻断缓存复活',
          );
          expect(utf8.decode(afterNoStore), contains('width="98"'));
        });

        // ---- 1m. 超预算（> 8 MiB）同字节公开 SVG 仅更新响应头、正文写盘失败：
        //          oversized 在 schedule() 内同步等待并出队（pending == null），
        //          getFile() 仍必须通过弱引用失败标记显式抛 FileSystemException，绝不掩盖写入失败 ----
        const oversizedFailUrl =
            'https://cdn.example.com/svg/oversized-write-fail.svg';
        await tester.runAsync(() async {
          final padding = ' ' * (8 * 1024 * 1024 + 256);
          final bigSvgBytes = Uint8List.fromList(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="60">$padding</svg>',
            ),
          );
          var writeCalls = 0;
          var reqCount = 0;
          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != oversizedFailUrl) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                bigSvgBytes,
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['public, max-age=0'],
                  'etag': ['"big-v1"'],
                },
              );
            }
            // 同字节 200，仅响应头变更为 max-age=600 与新 ETag。
            return ResponseBody.fromBytes(
              bigSvgBytes,
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['public, max-age=600'],
                'etag': ['"big-v2"'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          await BlobImageCache.configureForTesting(
            root: isolatedDir,
            client: DioHttpClient.withClients(dio, svgDio),
            beforeWrite: () async {
              writeCalls++;
              if (writeCalls == 2) {
                throw const FileSystemException('oversized disk full');
              }
            },
          );

          final seedFile = await BlobImageCache.getFile(
            BlobImageCache.contentBucket,
            oversizedFailUrl,
          );
          expect(await seedFile.length(), bigSvgBytes.lengthInBytes);

          Object? bigErr;
          try {
            await BlobImageCache.getFile(
              BlobImageCache.contentBucket,
              oversizedFailUrl,
            );
          } catch (e) {
            bigErr = e;
          }
          expect(
            bigErr,
            isA<FileSystemException>(),
            reason: '超预算同字节写入失败时 getFile() 绝不能把旧同字节文件当作写入成功返回',
          );
          expect(reqCount, 2);
          final bigMeta = jsonDecode(
            await File('${seedFile.path}.http.json').readAsString(),
          ) as Map<String, dynamic>;
          expect(bigMeta['etag'], '"big-v1"');
        });

        // ---- 1n. 带凭据的无后缀 SVG 请求返回个性化 PNG：绝不能跳过 no-store 把私有 PNG 写入共享磁盘缓存；
        //          Cookie 到期后的第三次普通 fetch() 必须重新请求服务端，绝不返回旧登录态 PNG ----
        const extlessSvgToPngUrl =
            'https://cdn.example.com/dynamic/extless-svg-to-png';
        await tester.runAsync(() async {
          final privatePngBytes = Uint8List.fromList(<int>[
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
            0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
            0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
          ]);
          var reqCount = 0;
          String? thirdCookieHeader;
          final cookieExpiry = DateTime.now()
              .add(const Duration(milliseconds: 90))
              .millisecondsSinceEpoch;
          SvgImageCookies.configureForTesting((uri) async {
            return [
              CookieFullInfo(
                name: 'sid',
                value: 'extless-user-a',
                domain: 'cdn.example.com',
                path: '/',
                isSecure: true,
                sameSite: 'none',
                isPartitioned: false,
                expiresMillis: cookieExpiry,
              ),
            ];
          });

          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != extlessSvgToPngUrl) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (reqCount == 1) {
              // 匿名首次请求返回 SVG，触发 BlobImageCache 读取 Cookie 并补发带凭据请求。
              expect(options.headers['Cookie'], isNull);
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['application/octet-stream'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            if (reqCount == 2) {
              // 带 Cookie 重取时服务端返回个性化 PNG（即使服务端带了 max-age=600，凭据链也已标 no-store）。
              expect(options.headers['Cookie'], 'sid=extless-user-a');
              return ResponseBody.fromBytes(
                privatePngBytes,
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/png'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            // Cookie 到期后的第三次普通 fetch() 必须重新请求服务端，返回新的公开 SVG（宽 98）。
            thirdCookieHeader = options.headers['Cookie'] as String?;
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['public, max-age=600'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(dio, svgDio),
            );

            // 1. 首次 fetch：匿名拿到 SVG -> 补发带 Cookie 请求拿到个性化 PNG。
            final firstBytes = await BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              extlessSvgToPngUrl,
            );
            expect(reqCount, 2);
            expect(firstBytes, orderedEquals(privatePngBytes));
            expect(
              await BlobImageCache.contains(
                BlobImageCache.contentBucket,
                extlessSvgToPngUrl,
              ),
              isFalse,
              reason: '带凭据的无后缀请求返回个性化 PNG 绝不能写入共享磁盘缓存',
            );

            // 2. 等待短期 Cookie 自然到期（不改 generation、不调 invalidate）。
            await Future<void>.delayed(const Duration(milliseconds: 140));

            // 3. 第三次普通 fetch() 必须重新请求服务端，绝不能从磁盘返回旧登录态 PNG！
            final afterExpiryBytes = await BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              extlessSvgToPngUrl,
            );
            expect(reqCount, 3, reason: 'Cookie 到期后必须重新请求服务端');
            expect(thirdCookieHeader, isNull);
            expect(utf8.decode(afterExpiryBytes), contains('width="98"'));
          } finally {
            SvgImageCookies.configureForTesting(null);
          }
        });

        // ---- 1o. 主域无后缀 URL 在正文桶识别为 SVG 后，切到原图桶返回个性化 PNG（即使响应头带 max-age=600）：
        //          原图桶绝不写入共享磁盘缓存，且主域 Cookie 到期后原图桶重新请求服务端；
        //          同时覆盖两桶冷启动并发均走主域客户端时，后到 PNG 同样受 no-store 与导出期 Cookie 到期保护 ----
        const mainExtlessUrl = 'https://linux.do/dynamic/cross-bucket-badge';
        await tester.runAsync(() async {
          final validPng = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPj/HwADBwIAMCbHYQAAAABJRU5ErkJggg==',
          );
          var reqCount = 0;
          var phase = 0; // 0=正文桶识别 SVG，1=原图桶个性化 PNG，2=Cookie 到期后重拉
          String? lastCookieHeader;
          var mainCookieExpiry = DateTime.now().add(
            const Duration(milliseconds: 140),
          );
          SvgImageCookies.configureForTesting(
            null,
            mainReader: (uri) async => [
              CanonicalCookie(
                name: '_t',
                value: 'main-secret-token',
                domain: 'linux.do',
                path: '/',
                secure: true,
                expiresAt: mainCookieExpiry,
              ),
            ],
          );

          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != mainExtlessUrl) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            lastCookieHeader = options.headers['Cookie'] as String?;
            if (phase == 0) {
              // 正文桶识别为 SVG（兼容首次无 cookies 与带主域 Cookie 自动重试）。
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['application/octet-stream'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            if (phase == 1) {
              // 原图桶返回个性化 PNG（故意带 public, max-age=600 检验 no-store 覆盖）。
              expect(options.headers['Cookie'], '_t=main-secret-token');
              return ResponseBody.fromBytes(
                Uint8List.fromList(validPng),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/png'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/svg+xml'],
                'cache-control': ['public, max-age=600'],
              },
            );
          });
          final mainDio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());

          try {
            await BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(mainDio, svgDio),
            );

            // 1. 正文桶识别为 SVG 并登记为已知 SVG。
            final contentBytes = await BlobImageCache.fetch(
              BlobImageCache.contentBucket,
              mainExtlessUrl,
            );
            expect(utf8.decode(contentBytes), contains('width="80"'));
            expect(SvgImageCookies.isKnownSvgUrl(mainExtlessUrl), isTrue);
            final countAfterContent = reqCount;

            // 2. 切到原图桶请求同一无后缀主域 URL，服务端返回个性化 PNG：绝不能写盘！
            phase = 1;
            final origBytes = await BlobImageCache.fetch(
              BlobImageCache.originalBucket,
              mainExtlessUrl,
            );
            expect(reqCount, countAfterContent + 1);
            expect(origBytes, orderedEquals(validPng));
            expect(
              await BlobImageCache.contains(
                BlobImageCache.originalBucket,
                mainExtlessUrl,
              ),
              isFalse,
              reason: '主域无后缀已知 SVG 切到原图桶返回个性化 PNG 时绝不得写入共享磁盘',
            );
            expect(
              BlobImageCache.isKnownSvgUrl(mainExtlessUrl),
              isFalse,
              reason: '跨桶收到 PNG 后展示格式应立即切为位图',
            );

            // 3. 等待主域 Cookie 自然到期，原图桶再次普通 fetch() 必须重新请求服务端，绝不返回旧 PNG。
            await Future<void>.delayed(const Duration(milliseconds: 190));
            phase = 2;
            final afterExpiry = await BlobImageCache.fetch(
              BlobImageCache.originalBucket,
              mainExtlessUrl,
            );
            expect(reqCount, countAfterContent + 2);
            expect(lastCookieHeader, isNull);
            expect(utf8.decode(afterExpiry), contains('width="98"'));

            // 4a. 并发冷启动（PNG 响应头先到、正文桶 SVG 后到、PNG 正文最后读完）：
            //     原图桶在响应头阶段 isKnownSvgAtHead==false，正文读完时必须重新核对已知 SVG 状态，
            //     绝不把带 max-age=600 的主域 PNG 写入共享磁盘缓存，后续普通 fetch() 仍须请求服务端。
            const headFirstRaceUrl =
                'https://linux.do/dynamic/head-first-concurrent-png';
            mainCookieExpiry = DateTime.now().add(const Duration(seconds: 30));
            SvgImageCookies.invalidate();
            var hfReq = 0;
            final hfPngHeadSent = Completer<void>();
            final hfReleasePngBody = Completer<void>();
            final hfAdapter = _CallbackAdapter((options) async {
              if (options.uri.toString() != headFirstRaceUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              hfReq++;
              final seq = hfReq;
              if (seq == 1) {
                // 原图桶冷启动走 mainDio：先立刻发送 PNG 响应头（此时尚不知为 SVG），挂起正文流。
                final controller = StreamController<Uint8List>();
                if (!hfPngHeadSent.isCompleted) hfPngHeadSent.complete();
                unawaited(
                  hfReleasePngBody.future.then((_) {
                    controller.add(Uint8List.fromList(validPng));
                    controller.close();
                  }),
                );
                return ResponseBody(
                  controller.stream,
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/png'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              if (seq == 2) {
                // 正文桶随后拿到 SVG 并标记已知 SVG。
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              // 受控 svgDio 重试（带 Cookie）或后续普通 fetch()：返回 PNG/SVG。
              return ResponseBody.fromBytes(
                seq >= 4 ? utf8.encode(svgDoc(98)) : Uint8List.fromList(validPng),
                200,
                headers: {
                  Headers.contentTypeHeader: [
                    seq >= 4 ? 'image/svg+xml' : 'image/png',
                  ],
                  'cache-control': ['public, max-age=600'],
                },
              );
            });
            final hfMainDio = Dio()..httpClientAdapter = hfAdapter;
            final hfSvgDio = Dio()..httpClientAdapter = hfAdapter;
            hfSvgDio.interceptors.add(SvgImageCookieInterceptor());
            try {
              await BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(hfMainDio, hfSvgDio),
              );
              final origHeadFirstFuture = BlobImageCache.fetch(
                BlobImageCache.originalBucket,
                headFirstRaceUrl,
              );
              await hfPngHeadSent.future;
              expect(SvgImageCookies.isKnownSvgUrl(headFirstRaceUrl), isFalse);
              // 正文桶在原图桶 PNG 响应头已到达、正文未读完时完成 SVG 识别。
              await BlobImageCache.fetch(
                BlobImageCache.contentBucket,
                headFirstRaceUrl,
              );
              expect(SvgImageCookies.isKnownSvgUrl(headFirstRaceUrl), isTrue);
              hfReleasePngBody.complete();
              await origHeadFirstFuture;
              expect(
                await BlobImageCache.contains(
                  BlobImageCache.originalBucket,
                  headFirstRaceUrl,
                ),
                isFalse,
                reason: 'PNG 响应头先到、SVG 后到、PNG 正文最后读完时也绝不得写入共享磁盘',
              );
              final hfReqBeforeNext = hfReq;
              final hfNextBytes = await BlobImageCache.fetch(
                BlobImageCache.originalBucket,
                headFirstRaceUrl,
              );
              expect(hfReq, hfReqBeforeNext + 1, reason: '后续普通 fetch 必须重新请求服务端');
              expect(utf8.decode(hfNextBytes), contains('width="98"'));
            } finally {
              if (!hfReleasePngBody.isCompleted) hfReleasePngBody.complete();
            }

            // 4b. 并发冷启动（发 mainDio 请求时主域 Cookie 有效，读完 PNG 正文前主域 Cookie 已自然到期）：
            //     绝不能用正文读完后补读到的匿名快照放行旧登录态 PNG，getFile() 必须丢弃并经受控 svgDio 无 Cookie 重取！
            const expireBeforeBodyUrl =
                'https://linux.do/dynamic/expire-before-body-main-png';
            mainCookieExpiry = DateTime.now().add(
              const Duration(milliseconds: 140),
            );
            SvgImageCookies.invalidate();
            var ebReq = 0;
            String? ebLastControlledCookie;
            final ebPngHeadSent = Completer<void>();
            final ebReleasePngBody = Completer<void>();
            final ebAdapter = _CallbackAdapter((options) async {
              if (options.uri.toString() != expireBeforeBodyUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              ebReq++;
              final seq = ebReq;
              if (seq == 1) {
                // 原图桶冷启动走 mainDio（此时主域 Cookie 尚未到期）：先发响应头，正文流挂起到 Cookie 到期后。
                final controller = StreamController<Uint8List>();
                if (!ebPngHeadSent.isCompleted) ebPngHeadSent.complete();
                unawaited(
                  ebReleasePngBody.future.then((_) {
                    controller.add(Uint8List.fromList(validPng));
                    controller.close();
                  }),
                );
                return ResponseBody(
                  controller.stream,
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/png'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              if (seq == 2) {
                // 正文桶返回 SVG 标记已知 SVG。
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              ebLastControlledCookie = options.headers['Cookie'] as String?;
              final hasCookie = ebLastControlledCookie != null;
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(hasCookie ? 80 : 98)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['no-store'],
                },
              );
            });
            final ebMainDio = Dio()..httpClientAdapter = ebAdapter;
            final ebSvgDio = Dio()..httpClientAdapter = ebAdapter;
            ebSvgDio.interceptors.add(SvgImageCookieInterceptor());
            try {
              await BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(ebMainDio, ebSvgDio),
              );
              final ebOriginalFileFuture = BlobImageCache.getFile(
                BlobImageCache.originalBucket,
                expireBeforeBodyUrl,
              );
              await ebPngHeadSent.future;
              await BlobImageCache.fetch(
                BlobImageCache.contentBucket,
                expireBeforeBodyUrl,
              );
              expect(SvgImageCookies.isKnownSvgUrl(expireBeforeBodyUrl), isTrue);
              // 等主域 Cookie 在原图桶 PNG 正文读完前自然到期，再放行 mainDio PNG 正文流！
              await Future<void>.delayed(const Duration(milliseconds: 200));
              ebReleasePngBody.complete();
              final ebExportedFile = await ebOriginalFileFuture;
              expect(
                ebLastControlledCookie,
                isNull,
                reason: 'Cookie 到期后受控 svgDio 重取必须以匿名发出',
              );
              expect(
                utf8.decode(await ebExportedFile.readAsBytes()),
                contains('width="98"'),
                reason: '读完 mainDio PNG 正文前主域 Cookie 已到期时，getFile 绝不得交付过期身份 PNG',
              );
              expect(
                await BlobImageCache.contains(
                  BlobImageCache.originalBucket,
                  expireBeforeBodyUrl,
                ),
                isFalse,
              );
            } finally {
              if (!ebReleasePngBody.isCompleted) ebReleasePngBody.complete();
            }

            // 4c. 写盘槽已满时的排队等待窗口：原图桶冷启动 PNG 通过 waitPendingKey 后在写盘队列等待其他键释放槽位；
            //     排队期间正文桶将同一 URL 识别为 SVG -> 释放写盘槽后，原图桶绝不得将旧 PNG 写入共享磁盘，
            //     即使模拟冷重启清掉内存已知 SVG 记录，后续 fetch() 仍必须重新请求服务端。
            const queueFullRaceUrl =
                'https://linux.do/dynamic/write-queue-full-main-png';
            const fillerUrl1 = 'https://cdn.example.com/static/filler-1.png';
            const fillerUrl2 = 'https://cdn.example.com/static/filler-2.png';
            mainCookieExpiry = DateTime.now().add(const Duration(seconds: 30));
            SvgImageCookies.invalidate();
            var qfReq = 0;
            var qfBlockerWrites = 0;
            final qfSlotsFull = Completer<void>();
            final qfReleaseSlots = Completer<void>();
            var qfTargetStage = 0; // 0=原图桶首次 PNG，1=正文桶 SVG，2=受控重试/冷重启后新版
            final qfAdapter = _CallbackAdapter((options) async {
              final uriStr = options.uri.toString();
              if (uriStr == fillerUrl1 || uriStr == fillerUrl2) {
                return ResponseBody.fromBytes(
                  Uint8List.fromList(validPng),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/png'],
                  },
                );
              }
              if (uriStr != queueFullRaceUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              qfReq++;
              if (qfTargetStage == 0) {
                return ResponseBody.fromBytes(
                  Uint8List.fromList(validPng),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/png'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              if (qfTargetStage == 1) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(98)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['no-store'],
                },
              );
            });
            final qfMainDio = Dio()..httpClientAdapter = qfAdapter;
            final qfSvgDio = Dio()..httpClientAdapter = qfAdapter;
            qfSvgDio.interceptors.add(SvgImageCookieInterceptor());
            try {
              await BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(qfMainDio, qfSvgDio),
                beforeWrite: () async {
                  qfBlockerWrites++;
                  if (qfBlockerWrites <= 2) {
                    if (qfBlockerWrites == 2 && !qfSlotsFull.isCompleted) {
                      qfSlotsFull.complete();
                    }
                    await qfReleaseSlots.future;
                  }
                },
              );
              // 1. 占满 ImageCacheWriteQueue 的 2 个并发写盘槽。
              await BlobImageCache.fetch(
                BlobImageCache.contentBucket,
                fillerUrl1,
              );
              await BlobImageCache.fetch(
                BlobImageCache.contentBucket,
                fillerUrl2,
              );
              await qfSlotsFull.future;

              // 2. 此时写盘槽已满，原图桶冷启动拉取主域 PNG（此时不知为 SVG）会停在 _writes.schedule 队列中等待。
              final queuedOrigFuture = BlobImageCache.fetch(
                BlobImageCache.originalBucket,
                queueFullRaceUrl,
              );
              // 等待原图桶下载完成并进入写盘排队。
              for (var i = 0; i < 100 && qfReq < 1; i++) {
                await Future<void>.delayed(const Duration(milliseconds: 10));
              }
              await Future<void>.delayed(const Duration(milliseconds: 30));
              expect(qfReq, 1);

              // 3. 在原图桶 PNG 排队等写盘槽期间，正文桶识别同一 URL 为 SVG。
              qfTargetStage = 1;
              await BlobImageCache.fetch(
                BlobImageCache.contentBucket,
                queueFullRaceUrl,
              );
              expect(SvgImageCookies.isKnownSvgUrl(queueFullRaceUrl), isTrue);

              // 4. 释放前两个阻塞的写盘槽，令排队中的原图桶 PNG 出队：
              //    isWriteAllowed() 为 false -> 绝不写盘，并自动升级受控 svgDio 重取新版(98)！
              qfTargetStage = 2;
              qfReleaseSlots.complete();
              final queuedOrigResult = await queuedOrigFuture;
              expect(utf8.decode(queuedOrigResult), contains('width="98"'));
              expect(
                await BlobImageCache.contains(
                  BlobImageCache.originalBucket,
                  queueFullRaceUrl,
                ),
                isFalse,
                reason: '写盘槽满排队期间被识别为 SVG 时，绝不得把旧 PNG 提交到共享磁盘',
              );

              // 5. 模拟冷重启（清空内存已知 SVG 记录与策略表），原图桶再次普通 fetch() 必须请求服务端。
              SvgImageCookies.debugSimulateColdRestartForTesting();
              await BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(qfMainDio, qfSvgDio),
              );
              final qfReqBeforeRestart = qfReq;
              final afterRestart = await BlobImageCache.fetch(
                BlobImageCache.originalBucket,
                queueFullRaceUrl,
              );
              expect(
                qfReq,
                qfReqBeforeRestart + 2,
                reason: '冷重启后原图桶不得命中排队期间残留的旧 PNG 磁盘文件（须重新网络发现并走受控重取）',
              );
              expect(utf8.decode(afterRestart), contains('width="98"'));
            } finally {
              if (!qfReleaseSlots.isCompleted) qfReleaseSlots.complete();
            }

            // 4d. 写盘已获槽（schedule 立即返回 true）、首帧仍在 GatedImageCodec 解码排队期间，
            //     正文桶将同一 URL 识别为 SVG -> 释放解码槽后，Provider 绝不交付旧 1x1 PNG，
            //     也不得把旧 PNG 留进 ManagedImageCache/ResizeImage 缓存，而是自动受控重拉 2x2 新图！
            const writeStartedRaceUrl =
                'https://linux.do/dynamic/write-started-decode-queued-png';
            final validPng2x2Local = base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAD0lEQVR4nGNgYPgPRmAKABf2A/1+6zfzAAAAAElFTkSuQmCC',
            );
            mainCookieExpiry = DateTime.now().add(const Duration(seconds: 30));
            SvgImageCookies.invalidate();
            var wsReq = 0;
            var wsStage = 0; // 0=原图桶冷启动 1x1 PNG, 1=正文桶 SVG, 2=受控重拉 2x2 PNG
            final wsAdapter = _CallbackAdapter((options) async {
              if (options.uri.toString() != writeStartedRaceUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              wsReq++;
              if (wsStage == 0) {
                return ResponseBody.fromBytes(
                  Uint8List.fromList(validPng),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/png'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              if (wsStage == 1) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              return ResponseBody.fromBytes(
                Uint8List.fromList(validPng2x2Local),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/png'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            });
            final wsMainDio = Dio()..httpClientAdapter = wsAdapter;
            final wsSvgDio = Dio()..httpClientAdapter = wsAdapter;
            wsSvgDio.interceptors.add(SvgImageCookieInterceptor());
            final wsDecodeRelease = Completer<void>();
            final wsSlot1Entered = Completer<void>();
            final wsSlot2Entered = Completer<void>();
            final wsSlot1Done = ImageDecodeGate.run(() async {
              wsSlot1Entered.complete();
              await wsDecodeRelease.future;
            });
            final wsSlot2Done = ImageDecodeGate.run(() async {
              wsSlot2Entered.complete();
              await wsDecodeRelease.future;
            });
            final wsManagedCache = ManagedImageCache();
            try {
              await BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(wsMainDio, wsSvgDio),
              );
              await Future.wait([wsSlot1Entered.future, wsSlot2Entered.future]);
              final wsResized = ResizeImage(
                _GatedBlobImageProvider(
                  writeStartedRaceUrl,
                  bucket: BlobImageCache.originalBucket,
                ),
                width: 80,
                height: 60,
                policy: ResizeImagePolicy.fit,
              );
              final wsResizeKey = await wsResized.obtainKey(
                ImageConfiguration.empty,
              );
              final receivedWidths = <int>[];
              final wsCompleter = wsManagedCache.putIfAbsent(
                wsResizeKey,
                () => wsResized.loadImage(
                  wsResizeKey,
                  PaintingBinding.instance.instantiateImageCodecWithSize,
                ),
              )!;
              final wsListener = ImageStreamListener((info, _) {
                receivedWidths.add(info.image.width);
                info.dispose();
              });
              wsCompleter.addListener(wsListener);

              // 等待原图桶下载完成（写盘槽空闲，schedule 立即返回 true，进入 GatedImageCodec 首帧排队）。
              for (var i = 0; i < 100 && wsReq < 1; i++) {
                await Future<void>.delayed(const Duration(milliseconds: 10));
              }
              await Future<void>.delayed(const Duration(milliseconds: 30));
              expect(wsReq, 1);
              expect(receivedWidths, isEmpty);

              // 首帧仍在解码排队期间，正文桶识别同一 URL 为 SVG。
              wsStage = 1;
              await BlobImageCache.fetch(
                BlobImageCache.contentBucket,
                writeStartedRaceUrl,
              );
              expect(SvgImageCookies.isKnownSvgUrl(writeStartedRaceUrl), isTrue);

              // 释放解码槽：旧 1x1 PNG 必须被拦截销毁且移出 ManagedImageCache，自动受控重拉 2x2！
              wsStage = 2;
              wsDecodeRelease.complete();
              for (var i = 0; i < 150 && receivedWidths.isEmpty; i++) {
                await Future<void>.delayed(const Duration(milliseconds: 10));
              }
              wsCompleter.removeListener(wsListener);
              expect(
                receivedWidths,
                equals([2]),
                reason: '写盘已获槽、首帧排队期间转 SVG 时绝不得交付旧 1x1 PNG，须受控重拉 2x2',
              );
              final wsStatus = wsManagedCache.statusForKey(wsResizeKey);
              expect(
                wsStatus.keepAlive || wsStatus.pending || wsStatus.live,
                isFalse,
                reason: '转为受控资源后，外层 ResizeImage 键必须立即退出 ManagedImageCache',
              );
              expect(
                await BlobImageCache.contains(
                  BlobImageCache.originalBucket,
                  writeStartedRaceUrl,
                ),
                isFalse,
                reason: '受控重拉后磁盘原图桶不得残留旧无策略 PNG 文件',
              );
            } finally {
              wsManagedCache.clear();
              wsManagedCache.clearLiveImages();
              if (!wsDecodeRelease.isCompleted) wsDecodeRelease.complete();
              await Future.wait([wsSlot1Done, wsSlot2Done]);
            }

            // 4e. getFile() 写盘完成后进入最终读盘核验窗口（beforeReadVerify）期间，
            //     另一桶将同一无后缀 URL 识别为 SVG -> 绝不靠先前 hasPolicyContext == false
            //     短路返回旧 PNG 文件，而是清理无策略旧文件并受控重取新版(98)导出！
            const readVerifyRaceUrl =
                'https://linux.do/dynamic/getfile-read-verify-race-png';
            mainCookieExpiry = DateTime.now().add(const Duration(seconds: 30));
            SvgImageCookies.invalidate();
            var rvStage = 0; // 0=原图桶 PNG, 1=正文桶 SVG, 2=受控重取新版 98
            var rvIntercepted = false;
            final rvEntered = Completer<void>();
            final rvRelease = Completer<void>();
            final rvAdapter = _CallbackAdapter((options) async {
              if (options.uri.toString() != readVerifyRaceUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              if (rvStage == 0) {
                return ResponseBody.fromBytes(
                  Uint8List.fromList(validPng),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/png'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              if (rvStage == 1) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(98)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['no-store'],
                },
              );
            });
            final rvMainDio = Dio()..httpClientAdapter = rvAdapter;
            final rvSvgDio = Dio()..httpClientAdapter = rvAdapter;
            rvSvgDio.interceptors.add(SvgImageCookieInterceptor());
            try {
              await BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(rvMainDio, rvSvgDio),
                beforeReadVerify: (file) async {
                  if (!rvIntercepted) {
                    rvIntercepted = true;
                    if (!rvEntered.isCompleted) rvEntered.complete();
                    await rvRelease.future;
                  }
                },
              );
              final rvFileFuture = BlobImageCache.getFile(
                BlobImageCache.originalBucket,
                readVerifyRaceUrl,
              );
              await rvEntered.future;
              // 此时 getFile() 已越过写盘后检查，正停在最终 file.readAsBytes() 之前；
              // 正文桶在此窗口将 URL 识别为 SVG。
              rvStage = 1;
              await BlobImageCache.fetch(
                BlobImageCache.contentBucket,
                readVerifyRaceUrl,
              );
              expect(SvgImageCookies.isKnownSvgUrl(readVerifyRaceUrl), isTrue);

              rvStage = 2;
              rvRelease.complete();
              final rvFile = await rvFileFuture;
              expect(
                utf8.decode(await rvFile.readAsBytes()),
                contains('width="98"'),
                reason: 'getFile 最终读盘核验窗口转为受控动态资源时绝不得返回旧 PNG 文件',
              );
              expect(
                await BlobImageCache.contains(
                  BlobImageCache.originalBucket,
                  readVerifyRaceUrl,
                ),
                isFalse,
                reason: '原图桶旧无策略 PNG 磁盘文件必须被清理',
              );
            } finally {
              if (!rvRelease.isCompleted) rvRelease.complete();
              await BlobImageCache.configureForTesting(root: isolatedDir);
            }
          } finally {
            SvgImageCookies.configureForTesting(null);
          }
        });

        // ---- 1p. 可正常解码的个性化 PNG 经 ImageProvider.resolve()（默认 ImageCache）及
        //          生产 ManagedImageCache + ResizeImage 加载后立即退出 Flutter 解码缓存：
        //          1) 首帧完成后到期重解析必重发请求；
        //          2) 首请求仍在 pending 期间 Cookie 到期，第二个视图加入同一 pending 流也绝不收到旧登录态帧 ----
        const providerNoStorePngUrl =
            'https://cdn.example.com/dynamic/provider-nostore-png';
        {
          final validPng1x1 = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPj/HwADBwIAMCbHYQAAAABJRU5ErkJggg==',
          );
          final validPng2x2 = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAD0lEQVR4nGNgYPgPRmAKABf2A/1+6zfzAAAAAElFTkSuQmCC',
          );
          var reqCount = 0;
          String? lastCookieHeader;
          Completer<void>? pendingGate;
          Completer<void>? pendingEntered;
          var cookieExpiry = DateTime.now()
              .add(const Duration(milliseconds: 140))
              .millisecondsSinceEpoch;
          SvgImageCookies.configureForTesting((uri) async {
            return [
              CookieFullInfo(
                name: 'sid',
                value: 'provider-user-a',
                domain: 'cdn.example.com',
                path: '/',
                isSecure: true,
                sameSite: 'none',
                isPartitioned: false,
                expiresMillis: cookieExpiry,
              ),
            ];
          });

          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != providerNoStorePngUrl) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            lastCookieHeader = options.headers['Cookie'] as String?;
            if (reqCount == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['application/octet-stream'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            final gate = pendingGate;
            if (gate != null) {
              pendingGate = null;
              final entered = pendingEntered;
              if (entered != null && !entered.isCompleted) {
                entered.complete();
              }
              await gate.future;
            }
            // 带 Cookie 返回 1x1 旧身份 PNG，匿名返回 2x2 新匿名 PNG，用解码后尺寸精准区分交付帧来源。
            final bytes = Uint8List.fromList(
              lastCookieHeader != null ? validPng1x1 : validPng2x2,
            );
            return ResponseBody.fromBytes(
              bytes,
              200,
              headers: {
                Headers.contentTypeHeader: ['image/png'],
                'cache-control': ['public, max-age=600'],
              },
            );
          });
          final pDio = Dio()..httpClientAdapter = adapter;
          final pSvgDio = Dio()..httpClientAdapter = adapter;
          pSvgDio.interceptors.add(SvgImageCookieInterceptor());
          await tester.runAsync(
            () => BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(pDio, pSvgDio),
            ),
          );

          try {
            // 1. 裸 discourseImageProvider() 经默认 ImageCache 加载有效 PNG，随后 Cookie 到期重新 resolve。
            final provider = discourseImageProvider(providerNoStorePngUrl);
            var firstFrameWidth = 0;
            late final ImageStreamListener listener1;
            final stream1 = provider.resolve(ImageConfiguration.empty);
            listener1 = ImageStreamListener((info, _) {
              firstFrameWidth = info.image.width;
              info.dispose();
            });
            stream1.addListener(listener1);
            await waitFor(tester, () => firstFrameWidth > 0);
            stream1.removeListener(listener1);
            expect(reqCount, 2);
            expect(firstFrameWidth, 1);
            expect(lastCookieHeader, 'sid=provider-user-a');

            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 190)),
            );
            var secondFrameWidth = 0;
            late final ImageStreamListener listener2;
            final stream2 = discourseImageProvider(
              providerNoStorePngUrl,
            ).resolve(ImageConfiguration.empty);
            listener2 = ImageStreamListener((info, _) {
              secondFrameWidth = info.image.width;
              info.dispose();
            });
            stream2.addListener(listener2);
            await waitFor(tester, () => secondFrameWidth > 0);
            stream2.removeListener(listener2);
            expect(
              reqCount,
              3,
              reason: 'no-store 个性化 PNG 退出 ImageCache 后，到期重新解析必须发起第 3 次请求',
            );
            expect(secondFrameWidth, 2);
            expect(lastCookieHeader, isNull);

            // 2. 生产路径 ManagedImageCache + ResizeImage：首帧完成后移出外层 ResizeImage 缓存键，到期必重发。
            cookieExpiry = DateTime.now()
                .add(const Duration(milliseconds: 140))
                .millisecondsSinceEpoch;
            SvgImageCookies.invalidate();
            final managedCache = ManagedImageCache();
            final resized = ResizeImage(
              discourseImageProvider(providerNoStorePngUrl),
              width: 80,
              height: 60,
              policy: ResizeImagePolicy.fit,
            );
            final resizeKey = await tester.runAsync(
              () => resized.obtainKey(ImageConfiguration.empty),
            );
            var managedWidth1 = 0;
            late final ImageStreamListener mListener1;
            final mCompleter1 = managedCache.putIfAbsent(
              resizeKey!,
              () => resized.loadImage(
                resizeKey,
                PaintingBinding.instance.instantiateImageCodecWithSize,
              ),
            )!;
            mListener1 = ImageStreamListener((info, _) {
              managedWidth1 = info.image.width;
              info.dispose();
            });
            mCompleter1.addListener(mListener1);
            await waitFor(tester, () => managedWidth1 > 0);
            mCompleter1.removeListener(mListener1);
            expect(reqCount, 4);
            expect(managedWidth1, 1);
            expect(lastCookieHeader, 'sid=provider-user-a');
            final statusAfterLoad = managedCache.statusForKey(resizeKey);
            expect(statusAfterLoad.keepAlive, isFalse);
            expect(statusAfterLoad.pending, isFalse);
            expect(statusAfterLoad.live, isFalse);

            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 190)),
            );
            var managedWidth2 = 0;
            late final ImageStreamListener mListener2;
            final mCompleter2 = managedCache.putIfAbsent(
              resizeKey,
              () => resized.loadImage(
                resizeKey,
                PaintingBinding.instance.instantiateImageCodecWithSize,
              ),
            )!;
            mListener2 = ImageStreamListener((info, _) {
              managedWidth2 = info.image.width;
              info.dispose();
            });
            mCompleter2.addListener(mListener2);
            await waitFor(tester, () => managedWidth2 > 0);
            mCompleter2.removeListener(mListener2);
            expect(
              reqCount,
              5,
              reason: 'ManagedImageCache 下 ResizeImage 外层键也必须移出 no-store PNG',
            );
            expect(managedWidth2, 2);
            expect(lastCookieHeader, isNull);

            // 3. 首请求仍在 pending 期间 Cookie 自然到期，第二个视图解析相同键加入旧 pending 流：
            //    放行旧响应(1x1)后，交付前核验必须检出 Cookie 已到期并自动丢弃重拉匿名新版(2x2)，
            //    两个视图均只收到 2x2 新图，绝不收到 1x1 旧登录态帧！
            cookieExpiry = DateTime.now()
                .add(const Duration(milliseconds: 140))
                .millisecondsSinceEpoch;
            SvgImageCookies.invalidate();
            final pendingWaitEntered = Completer<void>();
            final pendingReleaseGate = Completer<void>();
            pendingEntered = pendingWaitEntered;
            pendingGate = pendingReleaseGate;
            final reqCountBeforePending = reqCount;

            var pendingView1Width = 0;
            var pendingView2Width = 0;
            try {
              final pStream1 = discourseImageProvider(
                providerNoStorePngUrl,
              ).resolve(ImageConfiguration.empty);
              final pListener1 = ImageStreamListener((info, _) {
                pendingView1Width = info.image.width;
                info.dispose();
              });
              pStream1.addListener(pListener1);
              await waitFor(tester, () => pendingWaitEntered.isCompleted);

              // 在首请求仍 pending 期间等待 Cookie 自然到期，再让视图 2 解析相同键加入旧 pending 流。
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 190)),
              );
              final pStream2 = discourseImageProvider(
                providerNoStorePngUrl,
              ).resolve(ImageConfiguration.empty);
              final pListener2 = ImageStreamListener((info, _) {
                pendingView2Width = info.image.width;
                info.dispose();
              });
              pStream2.addListener(pListener2);

              // 放行旧登录态 1x1 响应：交付前核验必须丢弃 1x1 并重拉 2x2 匿名新图。
              pendingReleaseGate.complete();
              await waitFor(
                tester,
                () => pendingView1Width > 0 && pendingView2Width > 0,
              );
              pStream1.removeListener(pListener1);
              pStream2.removeListener(pListener2);
              expect(
                reqCount,
                reqCountBeforePending + 2,
                reason: 'pending 期间 Cookie 到期必须丢弃旧登录态响应并重发匿名请求',
              );
              expect(lastCookieHeader, isNull);
              expect(
                pendingView1Width,
                2,
                reason: '视图 1 不得收到已过期身份的 1x1 旧帧',
              );
              expect(
                pendingView2Width,
                2,
                reason: 'pending 期间加入的视图 2 绝不得收到已过期身份的 1x1 旧帧',
              );
            } finally {
              if (!pendingReleaseGate.isCompleted) {
                pendingReleaseGate.complete();
              }
            }

            // 3b. 同桶新匿名响应替换策略导致 responseSeq 冲突：
            //     旧登录态 1x1 字节（带旧 responseSeq 与旧 Cookie trace）在交付核验时，
            //     即使同桶已有匿名新策略覆盖了 _svgPolicies，绝不得跳过旧 trace 核验而放行旧图！
            cookieExpiry = DateTime.now()
                .add(const Duration(milliseconds: 140))
                .millisecondsSinceEpoch;
            SvgImageCookies.invalidate();
            final seqEntered = Completer<void>();
            final seqGate = Completer<void>();
            pendingEntered = seqEntered;
            pendingGate = seqGate;
            try {
              var seqViewWidth = 0;
              final seqStream = discourseImageProvider(
                providerNoStorePngUrl,
              ).resolve(ImageConfiguration.empty);
              final seqListener = ImageStreamListener((info, _) {
                seqViewWidth = info.image.width;
                info.dispose();
              });
              seqStream.addListener(seqListener);
              await waitFor(tester, () => seqEntered.isCompleted);

              // 等待 Cookie 自然到期，同时由同桶直接发起一次匿名 fetch() 覆盖当前桶策略（推进 responseSeq）。
              await tester.runAsync(() async {
                await Future<void>.delayed(const Duration(milliseconds: 190));
                final anonBytes = await BlobImageCache.fetch(
                  BlobImageCache.contentBucket,
                  providerNoStorePngUrl,
                  revalidate: true,
                );
                expect(anonBytes, orderedEquals(validPng2x2));
              });

              // 放行旧登录态 1x1 响应：responseSeq 冲突 + 旧 trace 到期，必须丢弃 1x1 重拉 2x2。
              seqGate.complete();
              await waitFor(tester, () => seqViewWidth > 0);
              seqStream.removeListener(seqListener);
              expect(
                seqViewWidth,
                2,
                reason: '同桶新匿名策略覆盖 responseSeq 时，旧登录态字节绝不得跳过 trace 核验',
              );
              expect(lastCookieHeader, isNull);
            } finally {
              if (!seqGate.isCompleted) seqGate.complete();
            }

            // 4. 生产 GatedImageCodec 首帧解码闸门排队期间 Cookie 自然到期：
            //    占满 ImageDecodeGate 的 2 个并发槽，令使用 GatedImageCodec 的 no-store PNG 在
            //    getNextFrame() 首帧排队，两个活跃监听者均已订阅该流；等待 Cookie 在排队期间自然到期后
            //    释放解码闸门 -> _VerifiedNoStoreCodec 必须销毁旧 1x1 帧并重拉 2x2 匿名新图交付给两视图！
            cookieExpiry = DateTime.now()
                .add(const Duration(milliseconds: 180))
                .millisecondsSinceEpoch;
            SvgImageCookies.invalidate();
            final gateRelease = Completer<void>();
            final gateSlot1Entered = Completer<void>();
            final gateSlot2Entered = Completer<void>();
            final gateSlot1Done = ImageDecodeGate.run(() async {
              gateSlot1Entered.complete();
              await gateRelease.future;
            });
            final gateSlot2Done = ImageDecodeGate.run(() async {
              gateSlot2Entered.complete();
              await gateRelease.future;
            });
            try {
              await waitFor(
                tester,
                () =>
                    gateSlot1Entered.isCompleted &&
                    gateSlot2Entered.isCompleted,
              );
              final reqCountBeforeGate = reqCount;
              final gatedProvider = _GatedBlobImageProvider(
                providerNoStorePngUrl,
                bucket: BlobImageCache.contentBucket,
              );
              final gatedStream1 = gatedProvider.resolve(
                ImageConfiguration.empty,
              );
              final gatedStream2 = gatedProvider.resolve(
                ImageConfiguration.empty,
              );
              var gatedView1Width = 0;
              var gatedView2Width = 0;
              final gListener1 = ImageStreamListener((info, _) {
                gatedView1Width = info.image.width;
                info.dispose();
              });
              final gListener2 = ImageStreamListener((info, _) {
                gatedView2Width = info.image.width;
                info.dispose();
              });
              gatedStream1.addListener(gListener1);
              gatedStream2.addListener(gListener2);

              // 等待下载完成（1x1 旧图已进入 GatedImageCodec 排队，但两视图均尚未收到帧）。
              await waitFor(tester, () => reqCount >= reqCountBeforeGate + 1);
              expect(lastCookieHeader, 'sid=provider-user-a');
              expect(gatedView1Width, 0);
              expect(gatedView2Width, 0);

              // 在首帧仍在解码闸门排队期间等待 Cookie 自然到期，再释放解码闸门！
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 240)),
              );
              gateRelease.complete();
              await waitFor(
                tester,
                () => gatedView1Width > 0 && gatedView2Width > 0,
              );
              gatedStream1.removeListener(gListener1);
              gatedStream2.removeListener(gListener2);
              expect(
                reqCount,
                reqCountBeforeGate + 2,
                reason: 'GatedImageCodec 首帧排队期间 Cookie 到期必须重拉匿名新图',
              );
              expect(lastCookieHeader, isNull);
              expect(gatedView1Width, 2, reason: '首帧排队期 Cookie 到期不得交付 1x1 旧帧');
              expect(gatedView2Width, 2, reason: '同流第二个活跃监听者亦不得收到 1x1 旧帧');
            } finally {
              if (!gateRelease.isCompleted) gateRelease.complete();
              await tester.runAsync(
                () => Future.wait([gateSlot1Done, gateSlot2Done]),
              );
            }

            // 4b. 多帧 no-store 动画 GIF：第 0 帧（红色 2x2，展示时长 200ms）展示后，
            //     Flutter 已预解并缓存第 1 帧（蓝色 2x2）在 `_nextFrame` 等待时长到期；
            //     Cookie 在此等待期间自然到期 -> 推进帧时间越过 200ms 后，两个活跃监听者
            //     均绝不得收到缓存的旧蓝色第 1 帧，而是自动重拉匿名新图（1x1 PNG）！
            const multiFrameNoStoreUrl =
                'https://cdn.example.com/dynamic/multiframe-nostore-gif';
            // 构造 2 帧红/蓝 200ms 延迟动画 GIF（在标准 2 帧 50ms GIF 上将两帧 GCE delay 改为 20cs=200ms）。
            final animatedGif200ms = Uint8List.fromList(
              base64Decode(
                'R0lGODlhAgACAIAAAP8AAAAA/yH/C05FVFNDQVBFMi4wAwEAAAAh+QQEBQAAACwAAAAAAgACAAACAoRRACH5BAQFAAAALAAAAAACAAIAAAICjFMAOw==',
              ),
            );
            // 将两个 Graphic Control Extension (21 F9 04 04 <lo> <hi>) 中的 delay=0x05 改为 0x14 (200ms)。
            for (var i = 0; i + 5 < animatedGif200ms.length; i++) {
              if (animatedGif200ms[i] == 0x21 &&
                  animatedGif200ms[i + 1] == 0xF9 &&
                  animatedGif200ms[i + 2] == 0x04) {
                animatedGif200ms[i + 4] = 0x14;
                animatedGif200ms[i + 5] = 0x00;
              }
            }
            var mfReq = 0;
            String? mfLastCookie;
            cookieExpiry = DateTime.now()
                .add(const Duration(milliseconds: 140))
                .millisecondsSinceEpoch;
            SvgImageCookies.invalidate();
            final mfAdapter = _CallbackAdapter((options) async {
              if (options.uri.toString() != multiFrameNoStoreUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              mfReq++;
              mfLastCookie = options.headers['Cookie'] as String?;
              if (mfReq == 1) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['application/octet-stream'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              if (mfLastCookie != null) {
                return ResponseBody.fromBytes(
                  Uint8List.fromList(animatedGif200ms),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/gif'],
                    'cache-control': ['no-store'],
                  },
                );
              }
              return ResponseBody.fromBytes(
                Uint8List.fromList(validPng1x1),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/png'],
                  'cache-control': ['no-store'],
                },
              );
            });
            final mfDio = Dio()..httpClientAdapter = mfAdapter;
            final mfSvgDio = Dio()..httpClientAdapter = mfAdapter;
            mfSvgDio.interceptors.add(SvgImageCookieInterceptor());
            await tester.runAsync(
              () => BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(mfDio, mfSvgDio),
              ),
            );
            final view1Frames = <({int width, ui.Image image})>[];
            final view2Frames = <({int width, ui.Image image})>[];
            final mfProvider = discourseImageProvider(multiFrameNoStoreUrl);
            final mfStream1 = mfProvider.resolve(ImageConfiguration.empty);
            final mfStream2 = mfProvider.resolve(ImageConfiguration.empty);
            final mfListener1 = ImageStreamListener((info, _) {
              view1Frames.add((width: info.image.width, image: info.image.clone()));
              info.dispose();
            });
            final mfListener2 = ImageStreamListener((info, _) {
              view2Frames.add((width: info.image.width, image: info.image.clone()));
              info.dispose();
            });
            mfStream1.addListener(mfListener1);
            mfStream2.addListener(mfListener2);
            try {
              // 1. 等两个活跃视图收到第 0 帧（2x2 红色），此时 Flutter 已预解第 1 帧（2x2 蓝色）并等待 200ms。
              await waitFor(
                tester,
                () => view1Frames.isNotEmpty && view2Frames.isNotEmpty,
              );
              expect(mfReq, 2);
              expect(mfLastCookie, 'sid=provider-user-a');
              expect(view1Frames.first.width, 2);
              expect(view2Frames.first.width, 2);
              final firstFrameRgba = await tester.runAsync(
                () => view1Frames.first.image.toByteData(
                  format: ui.ImageByteFormat.rawRgba,
                ),
              );
              expect(
                firstFrameRgba!.buffer.asUint8List().sublist(0, 4),
                equals([255, 0, 0, 255]),
                reason: '首帧应为旧登录态红色帧',
              );

              // 2. 在 200ms 帧间隔尚未到达时让真实时间越过 140ms（Cookie 自然到期！）。
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 220)),
              );
              // 3. 推进 Flutter 帧时间戳越过 200ms，触发 Flutter 尝试派发缓存的旧蓝色第 1 帧！
              await tester.pump(const Duration(milliseconds: 250));
              await waitFor(
                tester,
                () =>
                    view1Frames.any((f) => f.width == 1) &&
                    view2Frames.any((f) => f.width == 1),
              );
              expect(mfLastCookie, isNull, reason: '拦截过期缓存帧后必须自动以匿名重拉');
              // 核验两个视图收到的全部帧中绝不包含旧蓝色第 1 帧 (0, 0, 255, 255)！
              for (final frames in [view1Frames, view2Frames]) {
                for (final f in frames) {
                  if (f.width == 2) {
                    final bd = await tester.runAsync(
                      () => f.image.toByteData(
                        format: ui.ImageByteFormat.rawRgba,
                      ),
                    );
                    final px = bd!.buffer.asUint8List().sublist(0, 4);
                    expect(
                      px,
                      isNot(equals([0, 0, 255, 255])),
                      reason: 'Cookie 在帧间隔等待期间到期后，活跃视图绝不得收到缓存的旧蓝色第 1 帧',
                    );
                  }
                }
              }
            } finally {
              mfStream1.removeListener(mfListener1);
              mfStream2.removeListener(mfListener2);
              for (final f in [...view1Frames, ...view2Frames]) {
                f.image.dispose();
              }
              // 恢复主测试客户端供后续子项使用。
              var mfRestored = false;
              unawaited(
                BlobImageCache.configureForTesting(
                  root: isolatedDir,
                  client: DioHttpClient.withClients(pDio, pSvgDio),
                ).then((_) => mfRestored = true),
              );
              await waitFor(tester, () => mfRestored);
            }

            // 4c. 重拉期间卸载或重拉失败销毁流时，旧底层 ui.Codec.dispose() 恰好只调用一次，绝不重复释放！
            for (final failReload in [false, true]) {
              final reloadDisposeUrl =
                  'https://cdn.example.com/dynamic/reload-dispose-once-${failReload ? 'fail' : 'dispose'}';
              var rdReq = 0;
              final rdReloadEntered = Completer<void>();
              final rdReloadRelease = Completer<void>();
              cookieExpiry = DateTime.now()
                  .add(const Duration(milliseconds: 140))
                  .millisecondsSinceEpoch;
              SvgImageCookies.invalidate();
              final rdAdapter = _CallbackAdapter((options) async {
                if (options.uri.toString() != reloadDisposeUrl) {
                  return ResponseBody.fromBytes(const <int>[], 404);
                }
                rdReq++;
                if (rdReq == 1) {
                  return ResponseBody.fromBytes(
                    utf8.encode(svgDoc(80)),
                    200,
                    headers: {
                      Headers.contentTypeHeader: ['application/octet-stream'],
                      'cache-control': ['public, max-age=600'],
                    },
                  );
                }
                if (rdReq == 2) {
                  return ResponseBody.fromBytes(
                    Uint8List.fromList(validPng1x1),
                    200,
                    headers: {
                      Headers.contentTypeHeader: ['image/png'],
                      'cache-control': ['no-store'],
                    },
                  );
                }
                if (!rdReloadEntered.isCompleted) rdReloadEntered.complete();
                await rdReloadRelease.future;
                if (failReload) {
                  return ResponseBody.fromBytes(const <int>[], 500);
                }
                return ResponseBody.fromBytes(
                  Uint8List.fromList(validPng2x2),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/png'],
                    'cache-control': ['no-store'],
                  },
                );
              });
              final rdDio = Dio()..httpClientAdapter = rdAdapter;
              final rdSvgDio = Dio()..httpClientAdapter = rdAdapter;
              rdSvgDio.interceptors.add(SvgImageCookieInterceptor());
              var rdConfigured = false;
              unawaited(
                BlobImageCache.configureForTesting(
                  root: isolatedDir,
                  client: DioHttpClient.withClients(rdDio, rdSvgDio),
                ).then((_) => rdConfigured = true),
              );
              await waitFor(tester, () => rdConfigured);
              final rdGateRelease = Completer<void>();
              final rdSlot1Entered = Completer<void>();
              final rdSlot2Entered = Completer<void>();
              final rdSlot1Done = ImageDecodeGate.run(() async {
                rdSlot1Entered.complete();
                await rdGateRelease.future;
              });
              final rdSlot2Done = ImageDecodeGate.run(() async {
                rdSlot2Entered.complete();
                await rdGateRelease.future;
              });
              final createdCodecs = <_CountingDisposeCodec>[];
              final rdCache = ManagedImageCache();
              try {
                await waitFor(
                  tester,
                  () =>
                      rdSlot1Entered.isCompleted && rdSlot2Entered.isCompleted,
                );
                final rdProvider = _CountingGatedBlobImageProvider(
                  reloadDisposeUrl,
                  bucket: BlobImageCache.contentBucket,
                  onCodecCreated: createdCodecs.add,
                );
                final rdCompleter = rdCache.putIfAbsent(
                  rdProvider,
                  () => rdProvider.loadImage(
                    rdProvider,
                    PaintingBinding.instance.instantiateImageCodecWithSize,
                  ),
                )!;
                Object? rdErr;
                final rdListener = ImageStreamListener(
                  (info, _) => info.dispose(),
                  onError: (e, _) => rdErr = e,
                );
                rdCompleter.addListener(rdListener);
                await waitFor(tester, () => createdCodecs.isNotEmpty);
                // 等待解码排队期间 Cookie 到期，然后释放闸门触发 reload() 挂在 rdReloadRelease。
                await tester.runAsync(
                  () => Future<void>.delayed(const Duration(milliseconds: 200)),
                );
                rdGateRelease.complete();
                await waitFor(tester, () => rdReloadEntered.isCompleted);

                if (failReload) {
                  // 场景 B：reload() 抛出网络错误导致流报错并随后卸载销毁。
                  rdReloadRelease.complete();
                  await waitFor(tester, () => rdErr != null);
                  rdCompleter.removeListener(rdListener);
                  rdCache.clear();
                  rdCache.clearLiveImages();
                  tester.binding.scheduleFrame();
                  await tester.pump();
                  expect(
                    (rdCompleter as CancelableImageStreamCompleter).isDisposed,
                    isTrue,
                    reason: '重拉失败卸载后必须真正触发流与包装 codec 的 dispose()',
                  );
                } else {
                  // 场景 A：reload() 尚在 await 期间立刻卸载最后一个监听者并销毁流！
                  rdCompleter.removeListener(rdListener);
                  rdCache.clear();
                  rdCache.clearLiveImages();
                  // 调度并推进一帧触发 ImageCache._LiveImage 的 PostFrameCallback 释放 keepAlive，
                  // 确保在 rdReloadRelease 放行前即真正调用 _GuardedImageCodec.dispose()！
                  tester.binding.scheduleFrame();
                  await tester.pump();
                  expect(
                    (rdCompleter as CancelableImageStreamCompleter).isDisposed,
                    isTrue,
                    reason: '必须在 await reload() 挂起期间真正触发流与包装 codec 的 dispose()',
                  );
                  rdReloadRelease.complete();
                  await tester.runAsync(
                    () => Future<void>.delayed(const Duration(milliseconds: 40)),
                  );
                  await tester.pump(const Duration(milliseconds: 40));
                }
                expect(
                  createdCodecs.first.disposeCount,
                  1,
                  reason:
                      '重拉期间卸载或重拉失败（failReload=$failReload）时旧底层 codec 仅能 dispose 一次',
                );
              } finally {
                if (!rdGateRelease.isCompleted) rdGateRelease.complete();
                if (!rdReloadRelease.isCompleted) rdReloadRelease.complete();
                rdCache.clear();
                rdCache.clearLiveImages();
                await tester.pump();
                await tester.runAsync(
                  () => Future.wait([rdSlot1Done, rdSlot2Done]),
                );
              }
            }
            var restoredMainClient = false;
            unawaited(
              BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(pDio, pSvgDio),
              ).then((_) => restoredMainClient = true),
            );
            await waitFor(tester, () => restoredMainClient);

            // 5. 404 回退到已知动态 SVG 端点返回 no-store PNG：
            //    Provider 必须按实际响应来源 fallbackUrl（而非主地址 url）核验策略与撤销代次，
            //    首轮正常渲染有效回退图不破图，Cookie 到期后重拉最新匿名回退图。
            const missingPrimaryUrl =
                'https://cdn.example.com/static/missing-primary-404.png';
            const dynamicFallbackUrl =
                'https://cdn.example.com/dynamic/fallback-svg-to-png';
            var fbReqCount = 0;
            String? fbLastCookie;
            cookieExpiry = DateTime.now()
                .add(const Duration(milliseconds: 160))
                .millisecondsSinceEpoch;
            SvgImageCookies.invalidate();
            final fbAdapter = _CallbackAdapter((options) async {
              final uriStr = options.uri.toString();
              if (uriStr == missingPrimaryUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              if (uriStr != dynamicFallbackUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              fbReqCount++;
              fbLastCookie = options.headers['Cookie'] as String?;
              if (fbReqCount == 1) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['application/octet-stream'],
                    'cache-control': ['public, max-age=600'],
                  },
                );
              }
              return ResponseBody.fromBytes(
                Uint8List.fromList(
                  fbLastCookie != null ? validPng1x1 : validPng2x2,
                ),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/png'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            });
            final fbDio = Dio()..httpClientAdapter = fbAdapter;
            final fbSvgDio = Dio()..httpClientAdapter = fbAdapter;
            fbSvgDio.interceptors.add(SvgImageCookieInterceptor());
            await tester.runAsync(
              () => BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(fbDio, fbSvgDio),
              ),
            );
            // 先让回退地址被识别为已知 SVG 并带 Cookie 推进回退地址的撤销代次（与主地址代次 0 不同）。
            var fbWidth1 = 0;
            Object? fbErr1;
            final fbStream1 = BlobImageProvider(
              missingPrimaryUrl,
              bucket: BlobImageCache.contentBucket,
              fallbackUrl: dynamicFallbackUrl,
            ).resolve(ImageConfiguration.empty);
            final fbListener1 = ImageStreamListener(
              (info, _) {
                fbWidth1 = info.image.width;
                info.dispose();
              },
              onError: (err, _) {
                fbErr1 = err;
              },
            );
            fbStream1.addListener(fbListener1);
            await waitFor(tester, () => fbWidth1 > 0 || fbErr1 != null);
            fbStream1.removeListener(fbListener1);
            expect(fbErr1, isNull, reason: '有效回退 no-store PNG 必须按 fallbackUrl 核验，不得误判破图');
            expect(fbWidth1, 1);
            expect(fbLastCookie, 'sid=provider-user-a');
            expect(
              SvgImageCookies.urlRevocationOf(dynamicFallbackUrl),
              greaterThan(SvgImageCookies.urlRevocationOf(missingPrimaryUrl)),
            );

            // Cookie 到期后再次 resolve 主地址+回退地址：不得命中 ImageCache，须重拉匿名 2x2 回退图。
            await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 220)),
            );
            var fbWidth2 = 0;
            final fbStream2 = BlobImageProvider(
              missingPrimaryUrl,
              bucket: BlobImageCache.contentBucket,
              fallbackUrl: dynamicFallbackUrl,
            ).resolve(ImageConfiguration.empty);
            final fbListener2 = ImageStreamListener((info, _) {
              fbWidth2 = info.image.width;
              info.dispose();
            });
            fbStream2.addListener(fbListener2);
            await waitFor(tester, () => fbWidth2 > 0);
            fbStream2.removeListener(fbListener2);
            expect(fbWidth2, 2);
            expect(fbLastCookie, isNull);

            managedCache.clear();
            managedCache.clearLiveImages();
          } finally {
            SvgImageCookies.configureForTesting(null);
            PaintingBinding.instance.imageCache.clear();
            PaintingBinding.instance.imageCache.clearLiveImages();
            var drained = false;
            unawaited(
              BlobImageCache.configureForTesting(
                root: isolatedDir,
              ).then((_) => drained = true),
            );
            await waitFor(tester, () => drained);
          }
        }

        // ---- 1q. 同一无后缀 URL 从 SVG 切到有效 PNG 后（不做任何预取！）：
        //          1) 重挂本身首次发现 PNG 时，当前视图（仍按旧记录进入 DiscourseSvgView）直接切换为
        //             本地 RawImage 位图渲染，绝不破图；同时更新 isKnownSvg == false 与 svgPolicy == null；
        //          2) 再次重挂直接走位图 Image 管线同样渲染 RawImage ----
        const svgToPngSwitchUrl =
            'https://cdn.example.com/dynamic/switch-svg-to-png';
        {
          final validPng2x2 = base64Decode(
            'iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAD0lEQVR4nGNgYPgPRmAKABf2A/1+6zfzAAAAAElFTkSuQmCC',
          );
          var returnPng = false;
          var reqCount = 0;
          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != svgToPngSwitchUrl) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            reqCount++;
            if (!returnPng) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/svg+xml'],
                  'cache-control': ['no-store'],
                },
              );
            }
            return ResponseBody.fromBytes(
              Uint8List.fromList(validPng2x2),
              200,
              headers: {
                Headers.contentTypeHeader: ['image/png'],
                'cache-control': ['no-store'],
              },
            );
          });
          final sDio = Dio()..httpClientAdapter = adapter;
          final sSvgDio = Dio()..httpClientAdapter = adapter;
          sSvgDio.interceptors.add(SvgImageCookieInterceptor());
          SvgImageCookies.configureForTesting((_) async => []);
          await tester.runAsync(
            () => BlobImageCache.configureForTesting(
              root: isolatedDir,
              client: DioHttpClient.withClients(sDio, sSvgDio),
            ),
          );

          try {
            // 1. 首次正文加载返回 SVG -> 走 SVG 渲染器且 isKnownSvg == true。
            await pump(
              tester,
              SvgPresentationScope(
                key: const ValueKey('switch-step-svg'),
                session: Object(),
                child: const DiscourseImage(
                  url: svgToPngSwitchUrl,
                  width: 80,
                  height: 60,
                ),
              ),
            );
            await waitFor(
              tester,
              () => image().evaluate().isNotEmpty && shown(tester).width == 80,
            );
            expect(DiscourseSvgView.isKnownSvg(svgToPngSwitchUrl), isTrue);

            // 2. 不做任何预取！模拟后台内存回收清掉运行期 SVG 视图池（不改 isKnownSvg 格式记录），
            //    服务端切换返回 2x2 PNG，直接重挂 DiscourseImage：
            //    重挂构建时 isKnownSvg 仍为 true（进入 DiscourseSvgView），本次加载本身首次收到 PNG
            //    必须当场降级为本地 RawImage 渲染（不破图、无 ScalableImageWidget），并同步更新格式记录。
            tester.binding.handleMemoryPressure();
            returnPng = true;
            await pump(
              tester,
              SvgPresentationScope(
                key: const ValueKey('switch-step-first-png'),
                session: Object(),
                child: const DiscourseImage(
                  key: ValueKey('first-remount-png'),
                  url: svgToPngSwitchUrl,
                  width: 80,
                  height: 60,
                ),
              ),
            );
            await waitFor(
              tester,
              () =>
                  reqCount >= 2 &&
                  find.byType(RawImage).evaluate().isNotEmpty,
              reason: () =>
                  'reqCount=$reqCount, raw=${find.byType(RawImage).evaluate().length}, '
                  'svg=${image().evaluate().length}, '
                  'err=${findAppIcon(AppIcons.imageBroken).evaluate().length}, '
                  'known=${DiscourseSvgView.isKnownSvg(svgToPngSwitchUrl)}',
            );
            expect(image(), findsNothing, reason: '首次收到 PNG 切换时不得再渲染 SVG');
            expect(
              findAppIcon(AppIcons.imageBroken),
              findsNothing,
              reason: '重挂本身首次发现 SVG 切为 PNG 时绝不得破图',
            );
            final firstRaw = tester.widget<RawImage>(find.byType(RawImage));
            expect(firstRaw.image?.width, 2);
            expect(
              DiscourseSvgView.isKnownSvg(svgToPngSwitchUrl),
              isFalse,
              reason: '切到 PNG 后查看器与后续正文判定必须立即为位图而非 SVG',
            );
            expect(
              BlobImageCache.svgPolicy(
                BlobImageCache.contentBucket,
                svgToPngSwitchUrl,
              ),
              isNull,
            );

            // 3. 再次重挂正文 DiscourseImage：直接走位图 Image 分支渲染 2x2 PNG，无破图。
            await pump(
              tester,
              SvgPresentationScope(
                key: const ValueKey('switch-step-second-png'),
                session: Object(),
                child: const DiscourseImage(
                  key: ValueKey('second-remount-png'),
                  url: svgToPngSwitchUrl,
                  width: 80,
                  height: 60,
                ),
              ),
            );
            await waitFor(
              tester,
              () =>
                  reqCount >= 3 &&
                  find.byType(RawImage).evaluate().isNotEmpty,
            );
            expect(image(), findsNothing);
            expect(findAppIcon(AppIcons.imageBroken), findsNothing);
            final secondRaw = tester.widget<RawImage>(find.byType(RawImage));
            expect(secondRaw.image?.width, 2);

            // 4. 首次无预取从 SVG 切到 2 帧红/蓝动画 GIF：
            //    降级渲染必须保留多帧播放（首帧红色 -> 推进时间后自动切到第 2 帧蓝色），不得停死在首帧！
            const svgToGifSwitchUrl =
                'https://cdn.example.com/dynamic/switch-svg-to-gif';
            final animatedGif2Frame = base64Decode(
              'R0lGODlhAgACAIAAAP8AAAAA/yH/C05FVFNDQVBFMi4wAwEAAAAh+QQEBQAAACwAAAAAAgACAAACAoRRACH5BAQFAAAALAAAAAACAAIAAAICjFMAOw==',
            );
            var returnGif = false;
            var gifReqs = 0;
            final gifAdapter = _CallbackAdapter((options) async {
              if (options.uri.toString() != svgToGifSwitchUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              gifReqs++;
              if (!returnGif) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['no-store'],
                  },
                );
              }
              return ResponseBody.fromBytes(
                Uint8List.fromList(animatedGif2Frame),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/gif'],
                  'cache-control': ['no-store'],
                },
              );
            });
            final gDio = Dio()..httpClientAdapter = gifAdapter;
            final gSvgDio = Dio()..httpClientAdapter = gifAdapter;
            gSvgDio.interceptors.add(SvgImageCookieInterceptor());
            await tester.runAsync(
              () => BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(gDio, gSvgDio),
              ),
            );
            await pump(
              tester,
              SvgPresentationScope(
                key: const ValueKey('gif-step-svg'),
                session: Object(),
                child: const DiscourseImage(
                  url: svgToGifSwitchUrl,
                  width: 80,
                  height: 60,
                ),
              ),
            );
            await waitFor(
              tester,
              () => image().evaluate().isNotEmpty && shown(tester).width == 80,
            );
            tester.binding.handleMemoryPressure();
            returnGif = true;
            await pump(
              tester,
              SvgPresentationScope(
                key: const ValueKey('gif-step-first-anim'),
                session: Object(),
                child: const DiscourseImage(
                  key: ValueKey('first-remount-gif'),
                  url: svgToGifSwitchUrl,
                  width: 80,
                  height: 60,
                ),
              ),
            );
            await waitFor(
              tester,
              () =>
                  gifReqs >= 2 && find.byType(RawImage).evaluate().isNotEmpty,
            );
            Future<List<int>> samplePixelRgba() async {
              final raw = tester.widget<RawImage>(find.byType(RawImage));
              final img = raw.image!;
              final byteData = await tester.runAsync(
                () => img.toByteData(format: ui.ImageByteFormat.rawRgba),
              );
              final bytes = byteData!.buffer.asUint8List();
              return [bytes[0], bytes[1], bytes[2], bytes[3]];
            }

            final firstGifPixel = await samplePixelRgba();
            expect(
              firstGifPixel,
              equals([255, 0, 0, 255]),
              reason: '动画 GIF 首次降级渲染首帧应为红色',
            );
            // 推进超过单帧 50ms 延迟，验证多帧解码定时器自动推进到第 2 帧蓝色！
            await tester.pump(const Duration(milliseconds: 80));
            var sawBlueFrame = false;
            for (var i = 0; i < 40 && !sawBlueFrame; i++) {
              final px = await samplePixelRgba();
              if (px[0] == 0 && px[1] == 0 && px[2] == 255) {
                sawBlueFrame = true;
                break;
              }
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 10)),
              );
              await tester.pump(const Duration(milliseconds: 20));
            }
            expect(
              sawBlueFrame,
              isTrue,
              reason: '首次从 SVG 切到动画 GIF 时降级渲染必须持续播放后续帧，不得停在首帧',
            );

            // 4b. 降级动图在 getNextFrame() 异步等待期间隐藏页面（TickerMode=false）绝不得提交帧，
            //     恢复可见时提交暂存帧；且在解码尚未完成前快速隐藏再恢复，绝不得重复发起第二次 getNextFrame()！
            const gifHideRaceUrl =
                'https://cdn.example.com/dynamic/switch-svg-to-gif-hide-race';
            var ghReturnGif = false;
            var ghReqs = 0;
            final ghAdapter = _CallbackAdapter((options) async {
              if (options.uri.toString() != gifHideRaceUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              ghReqs++;
              if (!ghReturnGif) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['no-store'],
                  },
                );
              }
              return ResponseBody.fromBytes(
                Uint8List.fromList(animatedGif2Frame),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/gif'],
                  'cache-control': ['no-store'],
                },
              );
            });
            final ghDio = Dio()..httpClientAdapter = ghAdapter;
            final ghSvgDio = Dio()..httpClientAdapter = ghAdapter;
            ghSvgDio.interceptors.add(SvgImageCookieInterceptor());
            var ghConfigured = false;
            unawaited(
              BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(ghDio, ghSvgDio),
              ).then((_) => ghConfigured = true),
            );
            await waitFor(tester, () => ghConfigured);
            var nextFrameCalls = 0;
            Completer<void>? frameGateEntered;
            Completer<void>? frameGateRelease;
            DiscourseSvgView.debugGetNextRasterFrameForTesting = (codec) async {
              nextFrameCalls++;
              final entered = frameGateEntered;
              final release = frameGateRelease;
              if (entered != null && !entered.isCompleted) entered.complete();
              if (release != null) {
                frameGateEntered = null;
                frameGateRelease = null;
                await release.future;
              }
              return codec.getNextFrame();
            };
            final gate1Entered = Completer<void>();
            final gate1Release = Completer<void>();
            final gate2Entered = Completer<void>();
            final gate2Release = Completer<void>();
            try {
              final ghSession = Object();
              await pump(
                tester,
                SvgPresentationScope(
                  key: const ValueKey('gh-step-svg'),
                  session: ghSession,
                  child: const DiscourseImage(
                    url: gifHideRaceUrl,
                    width: 80,
                    height: 60,
                  ),
                ),
              );
              await waitFor(
                tester,
                () => image().evaluate().isNotEmpty && shown(tester).width == 80,
              );
              tester.binding.handleMemoryPressure();
              ghReturnGif = true;
              frameGateEntered = gate1Entered;
              frameGateRelease = gate1Release;
              final ghAnimSession = Object();
              Widget buildTickerHost(bool enabled) => SvgPresentationScope(
                key: const ValueKey('gh-step-gif'),
                session: ghAnimSession,
                child: TickerMode(
                  enabled: enabled,
                  child: const DiscourseImage(
                    key: ValueKey('gh-first-remount-gif'),
                    url: gifHideRaceUrl,
                    width: 80,
                    height: 60,
                  ),
                ),
              );
              await pump(tester, buildTickerHost(true));
              await waitFor(
                tester,
                () => ghReqs >= 2 && find.byType(RawImage).evaluate().isNotEmpty,
              );
              expect(await samplePixelRgba(), equals([255, 0, 0, 255]));
              // 推进超过 50ms，触发第 2 帧 getNextFrame() 并挂在 gate1Release。
              await tester.pump(const Duration(milliseconds: 80));
              await waitFor(tester, () => gate1Entered.isCompleted);
              expect(nextFrameCalls, 1);

              // 子场景 A：解码在途期间关闭 TickerMode -> 放行解码 -> 隐藏期间绝不得提交蓝帧！
              await pump(tester, buildTickerHost(false));
              gate1Release.complete();
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 30)),
              );
              await tester.pump(const Duration(milliseconds: 20));
              expect(
                await samplePixelRgba(),
                equals([255, 0, 0, 255]),
                reason: '页面隐藏期间在途解码返回绝不得 setState 提交第 2 帧蓝色',
              );

              // 恢复可见后，立即提交暂存的蓝帧并排下一次定时！
              frameGateEntered = gate2Entered;
              frameGateRelease = gate2Release;
              await pump(tester, buildTickerHost(true));
              await tester.pump();
              expect(
                await samplePixelRgba(),
                equals([0, 0, 255, 255]),
                reason: '恢复可见后应立即提交隐藏期暂存的蓝帧',
              );

              // 子场景 B：进入下一次在途解码 -> 快速隐藏又在解码完成前恢复可见 -> 绝不得重复取帧！
              await tester.pump(const Duration(milliseconds: 80));
              await waitFor(tester, () => gate2Entered.isCompleted);
              final callsBeforeToggle = nextFrameCalls;
              await pump(tester, buildTickerHost(false));
              await pump(tester, buildTickerHost(true));
              await tester.pump(const Duration(milliseconds: 120));
              expect(
                nextFrameCalls,
                callsBeforeToggle,
                reason: '在途解码尚未结束前快速恢复可见，绝不得重复安排第二次 getNextFrame()',
              );
              gate2Release.complete();
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 30)),
              );
              await tester.pump(const Duration(milliseconds: 20));
              expect(await samplePixelRgba(), equals([255, 0, 0, 255]));
            } finally {
              DiscourseSvgView.debugGetNextRasterFrameForTesting = null;
              if (!gate1Release.isCompleted) gate1Release.complete();
              if (!gate2Release.isCompleted) gate2Release.complete();
            }

            // 5. 首次无预取从 SVG 切到 1200x6000 超高长 PNG（容器仅限宽 80）：
            //    降级解码必须严格遵守显示宽度×DPR 与 4096 高度上限，绝不按 1200x6000 原尺寸解码。
            Uint8List buildSolidPng(int w, int h) {
              int crc32(List<int> data) {
                var c = 0xFFFFFFFF;
                for (final b in data) {
                  c ^= b;
                  for (var i = 0; i < 8; i++) {
                    c = (c & 1) != 0 ? (0xEDB88320 ^ (c >>> 1)) : (c >>> 1);
                  }
                }
                return c ^ 0xFFFFFFFF;
              }

              List<int> u32(int v) => [
                (v >> 24) & 0xFF,
                (v >> 16) & 0xFF,
                (v >> 8) & 0xFF,
                v & 0xFF,
              ];
              List<int> chunk(String type, List<int> data) {
                final tb = ascii.encode(type);
                return [
                  ...u32(data.length),
                  ...tb,
                  ...data,
                  ...u32(crc32([...tb, ...data])),
                ];
              }

              final ihdr = [...u32(w), ...u32(h), 8, 2, 0, 0, 0];
              final raw = Uint8List(h * (1 + w * 3));
              final idat = zlib.encode(raw);
              return Uint8List.fromList([
                0x89,
                0x50,
                0x4E,
                0x47,
                0x0D,
                0x0A,
                0x1A,
                0x0A,
                ...chunk('IHDR', ihdr),
                ...chunk('IDAT', idat),
                ...chunk('IEND', const []),
              ]);
            }

            const svgToTallPngUrl =
                'https://cdn.example.com/dynamic/switch-svg-to-tall-png';
            final tallPng1200x6000 = buildSolidPng(1200, 6000);
            var returnTallPng = false;
            var tallReqs = 0;
            final tallAdapter = _CallbackAdapter((options) async {
              if (options.uri.toString() != svgToTallPngUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              tallReqs++;
              if (!returnTallPng) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['no-store'],
                  },
                );
              }
              return ResponseBody.fromBytes(
                Uint8List.fromList(tallPng1200x6000),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/png'],
                  'cache-control': ['no-store'],
                },
              );
            });
            final tDio = Dio()..httpClientAdapter = tallAdapter;
            final tSvgDio = Dio()..httpClientAdapter = tallAdapter;
            tSvgDio.interceptors.add(SvgImageCookieInterceptor());
            await tester.runAsync(
              () => BlobImageCache.configureForTesting(
                root: isolatedDir,
                client: DioHttpClient.withClients(tDio, tSvgDio),
              ),
            );
            await pump(
              tester,
              SvgPresentationScope(
                key: const ValueKey('tall-step-svg'),
                session: Object(),
                child: const DiscourseImage(url: svgToTallPngUrl, width: 80),
              ),
            );
            await waitFor(
              tester,
              () => image().evaluate().isNotEmpty && shown(tester).width == 80,
            );
            tester.binding.handleMemoryPressure();
            returnTallPng = true;
            await pump(
              tester,
              SvgPresentationScope(
                key: const ValueKey('tall-step-first-png'),
                session: Object(),
                child: const DiscourseImage(
                  key: ValueKey('first-remount-tall-png'),
                  url: svgToTallPngUrl,
                  width: 80,
                ),
              ),
            );
            await waitFor(
              tester,
              () =>
                  tallReqs >= 2 && find.byType(RawImage).evaluate().isNotEmpty,
            );
            final tallRaw = tester.widget<RawImage>(find.byType(RawImage));
            final dpr = tester.view.devicePixelRatio;
            final expectedMaxW = (80 * dpr).round();
            expect(
              tallRaw.image!.width,
              lessThanOrEqualTo(expectedMaxW),
              reason: '超高大图降级解码必须按显示宽度×DPR 缩放，不得按 1200 原宽解码',
            );
            expect(
              tallRaw.image!.height,
              lessThanOrEqualTo(4096),
              reason: '超高大图降级解码必须受 4096 物理像素高度上限约束',
            );
            expect(
              tallRaw.image!.height,
              lessThan(6000),
              reason: '绝不得按 6000 原高全尺寸解码',
            );

            // 同时测试无显式宽度（视口宽×DPR > 1200）时真正命中 4096 物理像素高度上限：
            // 1200x6000 必须等比缩放到高度 ≤ 4096（约 819x4096），而非按 6000 原高解码！
            returnTallPng = false;
            await pump(
              tester,
              SvgPresentationScope(
                key: const ValueKey('tall-cap-step-svg'),
                session: Object(),
                child: const DiscourseImage(
                  key: ValueKey('tall-cap-svg'),
                  url: svgToTallPngUrl,
                ),
              ),
            );
            await waitFor(
              tester,
              () =>
                  tallReqs >= 3 &&
                  image().evaluate().isNotEmpty &&
                  shown(tester).width == 80,
            );
            tester.binding.handleMemoryPressure();
            returnTallPng = true;
            await pump(
              tester,
              SvgPresentationScope(
                key: const ValueKey('tall-cap-step-png'),
                session: Object(),
                child: const SingleChildScrollView(
                  child: DiscourseImage(
                    key: ValueKey('tall-cap-first-png'),
                    url: svgToTallPngUrl,
                  ),
                ),
              ),
            );
            await waitFor(
              tester,
              () =>
                  tallReqs >= 4 && find.byType(RawImage).evaluate().isNotEmpty,
            );
            final tallCapRaw = tester.widget<RawImage>(find.byType(RawImage));
            expect(
              tallCapRaw.image!.height,
              4096,
              reason: '无显式宽度且视口宽×DPR 大于原宽时，必须精确命中 4096 物理像素高度上限',
            );
            expect(
              tallCapRaw.image!.width,
              lessThan(1200),
              reason: '命中 4096 高度上限时宽度须同步等比缩小',
            );

            // 6. Android 原生 AVIF 降级解码必须严格遵守显示宽度上限（不得因默认 maxHeight=4096 被拉成 2048）：
            //    既校验纯尺寸公式全边界，又走真实 DiscourseSvgView + MethodChannel('com.fluxdo/avif') 端到端验证。
            expect(
              DiscourseSvgView.computeRasterAvifMaxDim(
                maxWidth: 80,
                maxHeight: 4096,
                maxDisplayDim: 2048,
                intrinsicSize: (1600, 800),
              ),
              80,
              reason: '1600x800 AVIF 在 width=80, dpr=1, 未指定高度时目标长边必须为 80',
            );
            expect(
              DiscourseSvgView.computeRasterAvifMaxDim(
                maxWidth: 80,
                maxHeight: 4096,
                maxDisplayDim: 2048,
                intrinsicSize: (800, 1600),
              ),
              160,
              reason: '800x1600 竖图在 width=80 时目标尺寸 80x160，长边应为 160',
            );
            expect(
              DiscourseSvgView.computeRasterAvifMaxDim(
                maxWidth: 3000,
                maxHeight: 4096,
                maxDisplayDim: 2048,
                intrinsicSize: (1200, 6000),
              ),
              2048,
            );
            expect(
              DiscourseSvgView.computeRasterAvifMaxDim(
                maxWidth: 80,
                maxHeight: 4096,
                maxDisplayDim: 2048,
                intrinsicSize: null,
              ),
              80,
            );

            const svgToAvifUrl =
                'https://cdn.example.com/dynamic/switch-svg-to-avif';
            // 合法 ftyp(avif) + ispe(1600x800) 头部字节，供 bytesLookLikeAvif 与 avifIntrinsicSize 识别。
            final fakeAvif1600x800 = Uint8List.fromList([
              0x00, 0x00, 0x00, 0x10, // ftyp box size = 16
              0x66, 0x74, 0x79, 0x70, // 'ftyp'
              0x61, 0x76, 0x69, 0x66, // 'avif'
              0x00, 0x00, 0x00, 0x00, // minor_version
              0x00, 0x00, 0x00, 0x14, // ispe box size = 20
              0x69, 0x73, 0x70, 0x65, // 'ispe'
              0x00, 0x00, 0x00, 0x00, // version + flags
              0x00, 0x00, 0x06, 0x40, // width = 1600
              0x00, 0x00, 0x03, 0x20, // height = 800
            ]);
            var avifReturnAvif = false;
            var avifReqs = 0;
            int? receivedAvifMaxDim;
            final avifAdapter = _CallbackAdapter((options) async {
              if (options.uri.toString() != svgToAvifUrl) {
                return ResponseBody.fromBytes(const <int>[], 404);
              }
              avifReqs++;
              if (!avifReturnAvif) {
                return ResponseBody.fromBytes(
                  utf8.encode(svgDoc(80)),
                  200,
                  headers: {
                    Headers.contentTypeHeader: ['image/svg+xml'],
                    'cache-control': ['no-store'],
                  },
                );
              }
              return ResponseBody.fromBytes(
                Uint8List.fromList(fakeAvif1600x800),
                200,
                headers: {
                  Headers.contentTypeHeader: ['image/avif'],
                  'cache-control': ['no-store'],
                },
              );
            });
            final aDio = Dio()..httpClientAdapter = avifAdapter;
            final aSvgDio = Dio()..httpClientAdapter = avifAdapter;
            aSvgDio.interceptors.add(SvgImageCookieInterceptor());
            const avifChannel = MethodChannel('com.fluxdo/avif');
            AndroidAvifDecoder.debugAvailableOverride = true;
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                .setMockMethodCallHandler(avifChannel, (call) async {
                  if (call.method == 'decode') {
                    final args = call.arguments as Map<Object?, Object?>;
                    receivedAvifMaxDim = args['maxDim'] as int?;
                    final outW = receivedAvifMaxDim ?? 80;
                    final outH = (outW ~/ 2).clamp(1, 2048);
                    return <String, Object>{
                      'rgba': Uint8List(outW * outH * 4),
                      'width': outW,
                      'height': outH,
                    };
                  }
                  return null;
                });
            try {
              var avifConfigured = false;
              unawaited(
                BlobImageCache.configureForTesting(
                  root: isolatedDir,
                  client: DioHttpClient.withClients(aDio, aSvgDio),
                ).then((_) => avifConfigured = true),
              );
              await waitFor(tester, () => avifConfigured);
              await pump(
                tester,
                MediaQuery(
                  data: const MediaQueryData(
                    size: Size(800, 600),
                    devicePixelRatio: 1.0,
                  ),
                  child: SvgPresentationScope(
                    key: const ValueKey('avif-step-svg'),
                    session: Object(),
                    child: const DiscourseImage(
                      url: svgToAvifUrl,
                      width: 80,
                    ),
                  ),
                ),
              );
              await waitFor(
                tester,
                () => image().evaluate().isNotEmpty && shown(tester).width == 80,
              );
              tester.binding.handleMemoryPressure();
              avifReturnAvif = true;
              await pump(
                tester,
                MediaQuery(
                  data: const MediaQueryData(
                    size: Size(800, 600),
                    devicePixelRatio: 1.0,
                  ),
                  child: SvgPresentationScope(
                    key: const ValueKey('avif-step-first-avif'),
                    session: Object(),
                    child: const DiscourseImage(
                      key: ValueKey('first-remount-avif'),
                      url: svgToAvifUrl,
                      width: 80,
                    ),
                  ),
                ),
              );
              await waitFor(
                tester,
                () =>
                    avifReqs >= 2 &&
                    find.byType(RawImage).evaluate().isNotEmpty,
              );
              expect(
                receivedAvifMaxDim,
                80,
                reason:
                    'Android 原生 AVIF 降级解码在 1600x800、width=80、dpr=1、未指定高度时必须传入 maxDim=80，绝不得传 2048',
              );
              final avifRaw = tester.widget<RawImage>(find.byType(RawImage));
              expect(avifRaw.image!.width, 80);
              expect(avifRaw.image!.height, 40);
            } finally {
              AndroidAvifDecoder.debugAvailableOverride = null;
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
                  .setMockMethodCallHandler(avifChannel, null);
            }
          } finally {
            await pump(tester, const SizedBox.shrink());
            SvgImageCookies.configureForTesting(null);
            PaintingBinding.instance.imageCache.clear();
            PaintingBinding.instance.imageCache.clearLiveImages();
            var drained = false;
            unawaited(
              BlobImageCache.configureForTesting(
                root: isolatedDir,
              ).then((_) => drained = true),
            );
            await waitFor(tester, () => drained);
          }
        }

        // ---- 2. 无后缀 SVG 撤销后落盘新安全 200，同进程清内存重读磁盘时，
        //          SvgSniffFallback 嗅探入口直接离线复用新鲜磁盘缓存，绝不多发网络请求；
        //          跨进程冷重启后不信任上一进程缓存，无条件重拉 ----
        var sniffHits = 0;
        var sniffOffline = false;
        DioHttpClient buildSniffClient() {
          final adapter = _CallbackAdapter((options) async {
            if (options.uri.toString() != sniffUrl) {
              return ResponseBody.fromBytes(const <int>[], 404);
            }
            sniffHits++;
            if (sniffOffline) {
              throw DioException.connectionError(
                requestOptions: options,
                reason: 'offline',
              );
            }
            if (sniffHits == 1) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(80)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['application/octet-stream'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            if (sniffHits == 2) {
              return ResponseBody.fromBytes(
                utf8.encode(svgDoc(91)),
                200,
                headers: {
                  Headers.contentTypeHeader: ['application/octet-stream'],
                  'set-cookie': ['sid=sniff-secret; Path=/'],
                  'cache-control': ['public, max-age=600'],
                },
              );
            }
            return ResponseBody.fromBytes(
              utf8.encode(svgDoc(98)),
              200,
              headers: {
                Headers.contentTypeHeader: ['application/octet-stream'],
                'cache-control': ['public, max-age=600'],
              },
            );
          });
          final dio = Dio()..httpClientAdapter = adapter;
          final svgDio = Dio()..httpClientAdapter = adapter;
          svgDio.interceptors.add(SvgImageCookieInterceptor());
          return DioHttpClient.withClients(dio, svgDio);
        }

        await tester.runAsync(() async {
          await BlobImageCache.configureForTesting(
            root: isolatedDir,
            client: buildSniffClient(),
          );
          await BlobImageCache.getFile(BlobImageCache.contentBucket, sniffUrl);
          await BlobImageCache.fetch(BlobImageCache.originalBucket, sniffUrl);
          await BlobImageCache.getFile(BlobImageCache.contentBucket, sniffUrl);
          expect(sniffHits, 3);

          // 同进程清空 BlobImageCache 内存策略表（模拟内存策略 LRU 淘汰后重读磁盘），
          // 此时 urlRevocationOf(sniffUrl) > 0 且内存策略为 null。
          await BlobImageCache.configureForTesting(
            root: isolatedDir,
            client: buildSniffClient(),
          );
          expect(SvgImageCookies.urlRevocationOf(sniffUrl), greaterThan(0));
          expect(
            BlobImageCache.svgPolicy(BlobImageCache.contentBucket, sniffUrl),
            isNull,
          );
          sniffOffline = true;
        });

        await pump(
          tester,
          SvgPresentationScope(
            key: const ValueKey('sniff-offline-reuse'),
            session: Object(),
            child: SvgSniffFallback(url: sniffUrl, brokenBuilder: _broken),
          ),
        );
        await waitFor(
          tester,
          () => image().evaluate().isNotEmpty && shown(tester).width == 98,
        );
        expect(sniffHits, 3, reason: '无后缀嗅探入口同进程重读撤销后新安全缓存时不得多发请求');
        expect(find.text('失败'), findsNothing);
      } finally {
        await finish(tester);
        SvgImageCookies.debugResetRevocationsForTesting();
        await tester.runAsync(() async {
          final dir = isolatedDir;
          if (dir != null && await dir.exists()) {
            await dir.delete(recursive: true);
          }
        });
      }
    },
  );
}

class _GatedBlobImageProvider extends BlobImageProvider {
  const _GatedBlobImageProvider(super.url, {required super.bucket});

  @override
  ImageStreamCompleter loadImage(
    BlobImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return super.loadImage(key, (
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      final inner = await decode(buffer, getTargetSize: getTargetSize);
      return GatedImageCodec(inner, estimatedBytes: 4 << 20);
    });
  }
}

class _CountingDisposeCodec implements ui.Codec {
  _CountingDisposeCodec(this._inner);

  final ui.Codec _inner;
  int disposeCount = 0;

  @override
  int get frameCount => _inner.frameCount;

  @override
  int get repetitionCount => _inner.repetitionCount;

  @override
  Future<ui.FrameInfo> getNextFrame() => _inner.getNextFrame();

  @override
  void dispose() {
    disposeCount++;
    _inner.dispose();
  }
}

class _CountingGatedBlobImageProvider extends BlobImageProvider {
  const _CountingGatedBlobImageProvider(
    super.url, {
    required super.bucket,
    required this.onCodecCreated,
  });

  final void Function(_CountingDisposeCodec codec) onCodecCreated;

  @override
  ImageStreamCompleter loadImage(
    BlobImageProvider key,
    ImageDecoderCallback decode,
  ) {
    return super.loadImage(key, (
      ui.ImmutableBuffer buffer, {
      ui.TargetImageSizeCallback? getTargetSize,
    }) async {
      final inner = await decode(buffer, getTargetSize: getTargetSize);
      final counted = _CountingDisposeCodec(inner);
      onCodecCreated(counted);
      return GatedImageCodec(counted, estimatedBytes: 4 << 20);
    });
  }
}

class _CallbackAdapter implements HttpClientAdapter {
  _CallbackAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => _handler(options);

  @override
  void close({bool force = false}) {}
}

Widget _broken(BuildContext context) => const Text('失败');
