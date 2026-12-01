import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart' show navigatorKey;
import 'package:fluxdo/widgets/common/image_context_menu.dart';
import 'package:fluxdo/widgets/common/image_lift_menu.dart';
import 'package:fluxdo/services/dio_http_client.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/svg_image_cookies.dart';
import 'package:fluxdo/services/navigation/app_route_observer.dart';
import 'package:fluxdo/widgets/content/discourse_image.dart';
import 'package:fluxdo/widgets/content/animated_svg_view.dart';
import 'package:fluxdo/widgets/content/image_refresh_scope.dart';
import 'package:fluxdo/widgets/content/svg_view.dart';
import 'package:jovial_svg/jovial_svg.dart';
import 'package:material_ui/material_ui.dart';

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
      child: MaterialApp(
        navigatorKey: navigator,
        navigatorObservers: [appRouteObserver, contentPageRouteObserver],
        home: Scaffold(
          body: ImageRefreshScope(revision: revision, child: child),
        ),
      ),
    ),
  );

  Future<void> waitFor(WidgetTester tester, bool Function() predicate) async {
    for (var i = 0; i < 100 && !predicate(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(predicate(), isTrue);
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

  testWidgets('同一阅读会话回看复用内容，主动刷新与重新进入后更新', (tester) async {
    const widget = DiscourseSvgView(url: 'https://cards.test/refresh.svg');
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
    await pump(tester, const SizedBox.shrink());
    revision.dispose();
    revision = ValueNotifier(0);
    await pump(tester, widget);
    await waitVersion(tester, 2);
    expect(server.requests, 3);
    server.version = 3;
    AuthSession().advance();
    await waitVersion(tester, 3);
    expect(server.requests, 4);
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
      Theme(
        data: ThemeData.dark(),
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
        press: const ImageMenuPress.longPress(),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(image(), findsNWidgets(2));
    expect(server.requests, 1);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(ImageLiftMenu.activeSource.value, isNull);
    expect(server.requests, 1);
    await finish(tester);
  });

  testWidgets('大图复用阅读会话且返回不重载，账号变化不能沿用旧图', (tester) async {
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
            child: const Scaffold(body: DiscourseSvgView(url: url)),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(server.requests, 2);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(server.requests, 2);
    SvgImageCookies.invalidate();
    server.version = 2;
    await pump(tester, const SizedBox.shrink());
    await pump(tester, const DiscourseSvgView(url: url));
    await waitVersion(tester, 2);
    expect(server.requests, 3);
    await finish(tester);
  });

  testWidgets('从浏览器返回前台、从应用内页面返回时更新动态 SVG', (tester) async {
    await pump(
      tester,
      const DiscourseSvgView(url: 'https://cards.test/return.svg'),
    );
    await waitVersion(tester, 0);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    server.version = 1;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await waitVersion(tester, 1);
    unawaited(
      navigator.currentState!.push<void>(
        InteractionPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('详情')),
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
        builder: (_) => const AlertDialog(content: Text('确认')),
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
}

Widget _broken(BuildContext context) => const Text('失败');
