import 'dart:async';

import '../helpers/flux_button_finder.dart';
import 'package:common_ui/common_ui.dart';
import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/utils/hero_visibility_controller.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/hero_image.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/image_grid_builder.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/image_utils.dart';
import 'package:fluxdo/widgets/content/lazy_load_scope.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show ImageRun;
import 'package:html/parser.dart' show parseFragment;
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const thumb = 'https://example.test/small.png';
  const full = 'https://example.test/original/photo.png';
  const screen = Size(400, 800);

  Future<void> cache(WidgetTester tester, ImageProvider provider) async {
    final key = await provider.obtainKey(ImageConfiguration.empty);
    final pixels = (await tester.runAsync(
      () => createTestImage(width: 80, height: 60, cache: false),
    ))!;
    tester.binding.imageCache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: pixels)),
      ),
    );
    addTearDown(() => tester.binding.imageCache.evict(key));
  }

  Future<void> pumpSource(
    WidgetTester tester,
    WidgetBuilder builder, {
    bool desktop = false,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = screen;
    addTearDown(tester.view.reset);
    PlatformUtils.debugDesktopOverride = desktop;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await cache(
      tester,
      ResizeImage(
        discourseImageProvider(full, bucket: BlobImageCache.originalBucket),
        width: 2400,
        height: 2400,
        policy: ResizeImagePolicy.fit,
      ),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: FluxScaffold(
              body: LazyLoadScope(child: Builder(builder: builder)),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void>? decodeDelay(WidgetTester tester) {
    final view = tester.widget<GestureImageView>(find.byType(GestureImageView));
    final image = view.image as ResizeImage;
    return (image.imageProvider as BlobImageProvider).decodeAfter;
  }

  testWidgets('长网格只挂载视口附近的图片，翻到远端时按空格子定位返回目标', (tester) async {
    const count = 60;
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final render = FluxdoRenderCallbacks.generic(heroTagNamespace: 'grid');
    final images = StringBuffer();
    final keys = <Object>[];
    for (var i = 0; i < count; i++) {
      final url = 'https://example.test/grid-$i.png';
      images.write('<img src="$url" width="690" height="690">');
      final provider = resizeContentImage(
        discourseImageProvider(url),
        width: 183,
        height: 4096,
      );
      keys.add(await provider.obtainKey(ImageConfiguration.empty));
      await cache(tester, provider);
    }
    await pumpSource(
      tester,
      (_) => SizedBox(
        width: 372,
        height: 480,
        child: SingleChildScrollView(
          controller: controller,
          child: render.render(
            cookedHtml: '<div class="d-image-grid">$images</div>',
          ),
        ),
      ),
    );
    final extent = controller.position.maxScrollExtent;
    final heroes = find.byType(HeroImage, skipOffstage: false);
    List<String> tags() => tester
        .widgetList<HeroImage>(heroes)
        .map((hero) => hero.heroTag)
        .toList();
    final first = tags().first;
    final last = 'grid_img_${count - 1}';
    final active = keys.where(
      (key) => tester.binding.imageCache.statusForKey(key).live,
    );
    // 两列、每格 183，视口 480 高，前三行可见，再提前加载一行。
    expect(active, orderedEquals(keys.take(8)));
    expect(tags().length, 8);
    expect(tags(), isNot(contains(last)));
    for (final tag in [last, first]) {
      await HeroVisibilityController.instance.ensureSourceVisible(tag);
      await tester.pumpAndSettle();
      expect(tags(), contains(tag));
      expect(tags().length, lessThan(14));
      expect(active.length, tags().length);
      expect(controller.position.maxScrollExtent, extent);
      final hero = find.byWidgetPredicate(
        (w) => w is HeroImage && w.heroTag == tag,
      );
      expect(tester.getCenter(hero).dy, inInclusiveRange(0, 480));
    }
    expect(controller.offset, 0);
  });

  testWidgets('轮播翻页释放远端图片流，查看器跨页关闭前恢复对应的轮播页', (tester) async {
    final urls = List.generate(12, (i) => 'https://example.test/slide-$i.png');
    final keys = <Object>[];
    for (final url in urls) {
      final provider = resizeContentImage(
        discourseImageProvider(url),
        width: 400,
        height: 300,
      );
      keys.add(await provider.obtainKey(ImageConfiguration.empty));
      await cache(tester, provider);
    }
    final images = urls
        .map((url) => '<img src="$url" width="400" height="300">')
        .join();
    final render = FluxdoRenderCallbacks.generic(heroTagNamespace: 'slides');
    await pumpSource(
      tester,
      (_) => render.render(
        cookedHtml:
            '<div class="d-image-grid" data-mode="carousel">$images</div>',
      ),
    );
    final controller = tester
        .widget<PageView>(find.byType(PageView))
        .controller!;
    for (var i = 1; i < urls.length; i++) {
      controller.jumpToPage(i);
      await tester.pumpAndSettle();
      final active = keys.where(
        (key) => tester.binding.imageCache.statusForKey(key).live,
      );
      expect(active, contains(keys[i]));
      expect(active, everyElement(isIn(keys.skip(i - 1).take(3))));
      expect(active.length, lessThanOrEqualTo(3));
    }
    for (final url in [urls.first, urls.last]) {
      await cache(
        tester,
        ResizeImage(
          discourseImageProvider(url, bucket: BlobImageCache.originalBucket),
          width: 2400,
          height: 2400,
          policy: ResizeImagePolicy.fit,
        ),
      );
    }
    await tester.tap(find.byType(HeroImage).hitTestable());
    await tester.pumpAndSettle();
    final gallery = tester.widget<ExtendedImageGesturePageView>(
      find.byType(ExtendedImageGesturePageView),
    );
    expect(gallery.controller.page, urls.length - 1);
    gallery.controller.jumpToPage(0);
    await tester.pumpAndSettle();
    expect(controller.page, 0);
    expect(tester.binding.imageCache.statusForKey(keys.first).live, isTrue);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
  });

  testWidgets('打开和翻页只重建显隐有变化的缩略图', (tester) async {
    final visibility = HeroVisibilityController.instance;
    addTearDown(visibility.clear);
    await tester.pumpWidget(
      const AppWindow(
        home: Row(
          children: [
            HeroImage(heroTag: 'first', child: SizedBox.square(dimension: 50)),
            HeroImage(heroTag: 'second', child: SizedBox.square(dimension: 50)),
            HeroImage(heroTag: 'third', child: SizedBox.square(dimension: 50)),
          ],
        ),
      ),
    );
    Hero hero(int index) => tester.widget<Hero>(find.byType(Hero).at(index));
    double opacity(int index) => tester
        .widget<Opacity>(
          find.descendant(
            of: find.byType(HeroImage).at(index),
            matching: find.byType(Opacity),
          ),
        )
        .opacity;
    final other = hero(2);
    for (final tag in ['first', 'second']) {
      visibility.setHiddenTag(tag);
      await tester.pump();
      await tester.pump();
      expect(opacity(0), tag == 'first' ? 0 : 1);
      expect(opacity(1), tag == 'second' ? 0 : 1);
      expect(hero(2), same(other));
    }
    visibility.startPopping();
    await tester.pump();
    expect(opacity(1), 1);
    expect(hero(2), same(other));
  });

  testWidgets('从偏离屏幕中心的正文图打开，飞行矩形四边按相同进度前进', (tester) async {
    final provider = discourseImageProvider(thumb);
    await cache(tester, provider);
    await pumpSource(
      tester,
      (context) => Align(
        alignment: const Alignment(-0.8, 0.6),
        child: HeroImage(
          heroTag: 'photo',
          flightImage: provider,
          onTap: () => ImageViewerPage.open(
            context,
            full,
            heroTag: 'photo',
            thumbnailUrl: thumb,
            thumbnailProvider: provider,
          ),
          child: Image(image: provider, width: 80, height: 60),
        ),
      ),
    );
    final source = tester.getRect(find.byType(HeroImage));
    await tester.tap(find.byType(HeroImage));
    await tester.pump();
    await tester.pump();
    final route = ModalRoute.of(tester.element(find.byType(ImageViewerPage)))!;
    final target = find.descendant(
      of: find.byType(ImageViewerPage),
      matching: find.byType(Hero),
    );
    final curve = tester.widget<Hero>(target).curve;
    final end = tester.getRect(target);
    var decodeAllowed = false;
    unawaited(decodeDelay(tester)!.then((_) => decodeAllowed = true));
    for (var i = 0; i < 14; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      final rect = tester.getRect(find.byType(CoverContainFlightImage));
      final t = curve.transform(route.animation!.value);
      expect(rect, rectMoreOrLessEquals(Rect.lerp(source, end, t)!));
      expect(decodeAllowed, isFalse);
    }
    await tester.pumpAndSettle();
    expect(decodeAllowed, isTrue);
    expect(find.byType(RawGestureImage), findsOneWidget);
  });

  testWidgets('缩略图仍在加载时，原图解码不用等打开动画结束', (tester) async {
    final provider = discourseImageProvider(thumb);
    final key = await provider.obtainKey(ImageConfiguration.empty);
    tester.binding.imageCache.putIfAbsent(
      key,
      () => OneFrameImageStreamCompleter(Completer<ImageInfo>().future),
    );
    addTearDown(() => tester.binding.imageCache.evict(key));
    await pumpSource(
      tester,
      (context) => Center(
        child: HeroImage(
          heroTag: 'pending',
          flightImage: provider,
          onTap: () => ImageViewerPage.open(
            context,
            full,
            heroTag: 'pending',
            thumbnailProvider: provider,
          ),
          child: Image(image: provider, width: 80, height: 60),
        ),
      ),
    );
    await tester.tap(find.byType(HeroImage));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    var allowed = false;
    unawaited(decodeDelay(tester)!.then((_) => allowed = true));
    await tester.pump();
    expect(allowed, isTrue);
    expect(
      tester
          .widget<GestureImageView>(find.byType(GestureImageView))
          .placeholder,
      same(provider),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('同一张图以不同大小出现，点击时使用对应正文图的解码规格', (tester) async {
    final render = FluxdoRenderCallbacks.generic(heroTagNamespace: 'post');
    for (final width in [80, 160]) {
      await cache(
        tester,
        ResizeImage(
          discourseImageProvider(thumb),
          width: width,
          height: 4096,
          policy: ResizeImagePolicy.fit,
        ),
      );
    }
    await pumpSource(
      tester,
      (context) => Column(
        children: [
          for (final i in [1, 2])
            render.imageContentBuilder(
              context,
              ImageRun(
                src: thumb,
                lightboxUrl: full,
                indexInPost: i,
                width: 80.0 * i,
                height: 60.0 * i,
              ),
              2,
            ),
        ],
      ),
    );
    final source = tester.widget<Image>(find.byType(Image).first).image;
    await tester.tap(find.byType(HeroImage).first);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(
      tester
          .widget<GestureImageView>(find.byType(GestureImageView))
          .placeholder,
      same(source),
    );
    expect(
      tester
          .widget<CoverContainFlightImage>(find.byType(CoverContainFlightImage))
          .image,
      same(source),
    );
    var released = false;
    unawaited(decodeDelay(tester)!.then((_) => released = true));
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
    expect(released, isTrue, reason: '打开中途退出也要释放共享图片流');
    expect(find.byType(ImageViewerPage), findsNothing);
  });

  testWidgets('网格缩略图和原图地址不同，飞行和占位都沿用已显示的缩略图', (tester) async {
    final gallery = GalleryInfo.fromImages([full]);
    final element = parseFragment(
      '<div data-columns="1"><a class="lightbox" href="$full">'
      '<img src="$thumb" width="80" height="60"></a></div>',
    ).children.single;
    await cache(
      tester,
      ResizeImage(
        discourseImageProvider(thumb),
        width: 400,
        height: 400,
        policy: ResizeImagePolicy.fit,
      ),
    );
    await pumpSource(tester, (context) {
      LazyLoadScope.markLoaded(context, 'grid_tile_${gallery.heroTags.single}');
      return buildImageGrid(
        context: context,
        theme: FluxTheme.of(context),
        element: element,
        galleryInfo: gallery,
      )!;
    });
    final source = tester.widget<Image>(find.byType(Image)).image;
    await tester.tap(find.byType(HeroImage));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    final viewer = tester.widget<ImageViewerPage>(find.byType(ImageViewerPage));
    expect(viewer.imageUrl, full);
    expect(viewer.thumbnailUrl, thumb);
    expect(
      tester
          .widget<GestureImageView>(find.byType(GestureImageView))
          .placeholder,
      same(source),
    );
    expect(
      tester
          .widget<CoverContainFlightImage>(find.byType(CoverContainFlightImage))
          .image,
      same(source),
    );
    await tester.pumpAndSettle();
  });

  testWidgets('桌面长画廊从中间打开时只创建视口附近的缩略图，直接显示当前项', (tester) async {
    const count = 120;
    const index = 97;
    const strip = 'https://example.test/strip.png';
    const selected = 'https://example.test/selected.png';
    await cache(tester, discourseImageProvider(strip));
    await cache(tester, discourseImageProvider(selected));
    await pumpSource(
      tester,
      (context) => FluxButton(
        variant: FluxButtonVariant.plain,
        onPressed: () => ImageViewerPage.open(
          context,
          full,
          galleryImages: List.filled(count, full),
          thumbnailUrls: List.filled(count, strip),
          thumbnailUrl: selected,
          initialIndex: index,
        ),
        child: const Text('打开'),
      ),
      desktop: true,
    );
    await tester.tap(findFluxButton(FluxButtonVariant.plain));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    expect(decodeDelay(tester), isNull, reason: '没有 Hero 时原图不等待飞行');
    final thumbnails = find.descendant(
      of: find.byType(ImageViewerPage),
      matching: find.byType(Image),
    );
    expect(thumbnails.evaluate().length, lessThan(count ~/ 2));
    final current = find.image(discourseImageProvider(selected));
    expect(current, findsOneWidget);
    expect(tester.getCenter(current).dx, closeTo(screen.width / 2, 1));
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();
  });
}
