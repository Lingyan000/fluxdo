import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/image_stream_lifecycle.dart';
import 'package:fluxdo/widgets/common/scroll_image_loader.dart';
import 'package:fluxdo/widgets/common/smart_avatar.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/image_carousel_builder.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/image_grid_builder.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/image_utils.dart';
import 'package:jovial_svg/jovial_svg.dart';

import '../support/svg_test_server.dart';

class _Binding extends AutomatedTestWidgetsFlutterBinding {
  @override
  ImageCache createImageCache() => ManagedImageCache();
}

class _ImagePhysics extends ScrollPhysics {
  const _ImagePhysics(this.deferred, {super.parent});

  final bool Function() deferred;

  @override
  _ImagePhysics applyTo(ScrollPhysics? ancestor) =>
      _ImagePhysics(deferred, parent: buildParent(ancestor));

  @override
  bool recommendDeferredLoading(
    double velocity,
    ScrollMetrics metrics,
    BuildContext context,
  ) => deferred();
}

const _url = 'https://cdn.example.org/avatar.png';

Future<void> _until(
  WidgetTester tester,
  bool Function() ready, {
  Duration step = const Duration(milliseconds: 10),
}) async {
  for (var i = 0; i < 300; i++) {
    if (ready()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(step);
  }
  fail('图片未在测试时限内完成');
}

Widget _list(
  List<String> urls, {
  required bool Function() deferred,
  ScrollController? controller,
  bool reverse = false,
  Widget Function(String url)? build,
}) => AppWindow(
  home: Center(
    child: SizedBox(
      height: 160,
      child: ListView(
        controller: controller,
        reverse: reverse,
        physics: _ImagePhysics(deferred),
        scrollCacheExtent: const ScrollCacheExtent.pixels(240),
        itemExtent: 80,
        children: [
          for (final url in urls)
            Center(
              child: build?.call(url) ?? SmartAvatar(imageUrl: url, radius: 20),
            ),
        ],
      ),
    ),
  ),
);

void main() {
  _Binding();
  late Directory root;
  late SvgTestServer server;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('fluxdo-scroll-image-');
    server = SvgTestServer()
      ..bytes = utf8.encode(
        '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><circle cx="8" cy="8" r="8"/></svg>',
      )
      ..headers = {
        'cache-control': ['no-store'],
      };
    await server.install(root);
  });
  tearDown(() async {
    await server.uninstall();
    await root.delete(recursive: true);
  });
  final vector = find.byWidgetPredicate((w) => w is ScalableImageWidget);

  testWidgets('快滑时一个名额按可见性接续加载，减速后恢复预建区加载', (tester) async {
    var deferred = true;
    final gate = server.gate = Completer<void>();
    final urls = [for (var i = 0; i < 3; i++) '$_url?index=$i'];
    await tester.pumpWidget(_list(urls, deferred: () => deferred));
    expect(find.byType(SmartAvatar, skipOffstage: false), findsNWidgets(3));
    await _until(tester, () => server.requests.isNotEmpty);
    expect(server.requests.single.uri.toString(), urls.first);
    await tester.pump(const Duration(milliseconds: 16));
    expect(server.requests, hasLength(1));
    gate.complete();
    final all = find.byWidgetPredicate(
      (w) => w is ScalableImageWidget,
      skipOffstage: false,
    );
    await _until(tester, () => all.evaluate().length == 2);
    expect(server.requests.map((r) => r.uri.toString()), urls.take(2));
    deferred = false;
    await _until(tester, () => all.evaluate().length == 3);
    expect(server.requests.map((r) => r.uri.toString()), unorderedEquals(urls));
    await tester.pumpWidget(const SizedBox());
  });

  for (final reverse in [false, true]) {
    testWidgets('先取前方一屏内的图，反向后更新顺序 reverse=$reverse', (tester) async {
      final controller = ScrollController(initialScrollOffset: 240);
      addTearDown(controller.dispose);
      final urls = [for (var i = 0; i < 9; i++) '$_url?move=$i'];
      final gate = server.gate = Completer<void>();
      await tester.pumpWidget(
        _list(
          urls,
          controller: controller,
          deferred: () => true,
          reverse: reverse,
        ),
      );
      await _until(tester, () => server.requests.isNotEmpty);
      expect(server.requests.single.uri.toString(), urls[3]);
      // 可见区从第 3、4 项移动到 4、5，下载等待中只允许第 6 项先取数据。
      controller.jumpTo(320);
      await tester.pump(const Duration(milliseconds: 10));
      await _until(tester, () => server.requests.length >= 2);
      expect(server.requests[1].uri.toString(), urls[6]);
      for (final offset in [240.0, 320.0, 240.0, 320.0]) {
        controller.jumpTo(offset);
        await tester.pump(const Duration(milliseconds: 10));
      }
      controller.jumpTo(160);
      await tester.pump(const Duration(milliseconds: 10));
      expect(server.requests, hasLength(2));
      gate.complete();
      final visible = find.descendant(
        of: find.byWidgetPredicate(
          (w) => w is SmartAvatar && w.imageUrl == urls[2],
        ),
        matching: vector,
      );
      await _until(tester, () => visible.evaluate().isNotEmpty);
      expect(
        server.requests.where((r) => r.uri.toString() == urls[2]),
        hasLength(1),
      );
      expect(
        server.requests.map((r) => r.uri.toString()),
        isNot(contains(urls[5])),
      );
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('占位换图、移除后不启动过期任务，同地址的两张图共用请求', (tester) async {
    final gate = server.gate = Completer<void>();
    const replacement = '$_url?replacement';
    await tester.pumpWidget(_list([_url, '$_url?old'], deferred: () => true));
    await _until(tester, () => server.requests.isNotEmpty);
    await tester.pumpWidget(
      _list([replacement, replacement], deferred: () => true),
    );
    gate.complete();
    await _until(tester, () => vector.evaluate().length == 2);
    expect(server.requests.map((r) => r.uri.toString()), [_url, replacement]);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(milliseconds: 300));
    expect(server.requests, hasLength(2));
  });

  testWidgets('快滚远处位图可以先落盘，减速后原图流继续解码，不重复请求', (tester) async {
    server.headers = {};
    server.bytes = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII=',
    );
    final urls = [for (var i = 0; i < 4; i++) '$_url?bitmap=$i'];
    var deferred = true;
    final controller = ScrollController();
    addTearDown(controller.dispose);
    ImageProvider provider(String url) => ResizeImage(
      BlobImageProvider(url, bucket: BlobImageCache.contentBucket),
      width: 120,
      height: 120,
      policy: ResizeImagePolicy.fit,
    );
    await tester.pumpWidget(
      _list(
        urls,
        controller: controller,
        deferred: () => deferred,
        // 中间两行留空，让下一张图在快滚期间保持在预建区。
        build: (url) => url != urls.first && url != urls.last
            ? const SizedBox()
            : Image(
                image: provider(url),
                frameBuilder: ScrollImageLoader.frame,
                width: 40,
                height: 40,
              ),
      ),
    );
    final all = find.byWidgetPredicate(
      (w) => w is RawImage && w.image != null,
      skipOffstage: false,
    );
    await _until(tester, () => all.evaluate().length == 1);
    final scroll = controller.animateTo(
      160,
      duration: const Duration(milliseconds: 160),
      curve: Curves.linear,
    );
    await tester.pump();
    // 真实时间让出给磁盘，虚拟时间每帧只前进 1ms。
    await _until(
      tester,
      () =>
          root
              .listSync(recursive: true)
              .where((f) => f.path.endsWith('.png'))
              .length ==
          2,
      step: const Duration(milliseconds: 1),
    );
    final key = await provider(urls.last).obtainKey(ImageConfiguration.empty);
    final cache = PaintingBinding.instance.imageCache;
    expect(cache.statusForKey(key).pending, isTrue);
    expect(all, findsOneWidget);
    deferred = false;
    await tester.pump(const Duration(milliseconds: 160));
    await scroll;
    await _until(tester, () => all.evaluate().length == 2);
    expect(cache.statusForKey(key).pending, isFalse);
    expect(server.requests.map((r) => r.uri.toString()), [
      urls.first,
      urls.last,
    ]);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('轮播预建不取邻图，首次绘制后从翻页方向预取，当前页交给展示组件', (tester) async {
    final urls = [for (var i = 0; i < 4; i++) '$_url?slide=$i'];
    final outer = ScrollController();
    addTearDown(outer.dispose);
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: SizedBox(
            height: 400,
            child: ListView(
              controller: outer,
              scrollCacheExtent: const ScrollCacheExtent.pixels(500),
              children: [
                const SizedBox(height: 480),
                Builder(
                  builder: (context) => buildImageCarousel(
                    context: context,
                    theme: FluxTheme.of(context),
                    images: [
                      for (final url in urls)
                        GridImageData(src: url, fullSrc: url),
                    ],
                    galleryInfo: GalleryInfo.fromImages(urls),
                    // 隔离展示组件自己的加载，只观察后台请求。
                    linkedImageBuilder: (_, _) => const SizedBox.expand(),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(
      find.byType(DirectionalPageView, skipOffstage: false),
      findsOneWidget,
    );
    expect(server.requests, isEmpty);
    outer.jumpTo(outer.position.maxScrollExtent);
    await _until(tester, () => server.requests.isNotEmpty);
    expect(server.requests.single.uri.toString(), urls[1]);
    final page = tester.widget<DirectionalPageView>(
      find.byType(DirectionalPageView),
    );
    page.controller!.jumpToPage(1);
    await _until(tester, () => server.requests.length >= 3);
    expect(server.requests.map((r) => r.uri.toString()), [
      urls[1],
      urls[2],
      urls[0],
    ]);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
  });
}
