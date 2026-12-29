import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/hero_image.dart';
import 'package:fluxdo/widgets/common/image_viewer_pill.dart';
import 'package:fluxdo/widgets/layout/immersive_insets_hold.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

void main() {
  const url = 'https://example.test/portrait.png';
  const size = Size(200, 400);
  const tag = 'portrait';
  late GlobalKey boundary;

  Future<void> open(
    WidgetTester tester, {
    bool cover = false,
    bool filename = true,
    bool blur = true,
    int count = 1,
    int initialIndex = 0,
  }) async {
    final gallery = count > 1;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = gallery ? const Size(390, 844) : size;
    addTearDown(tester.view.reset);
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);

    // 同一张纯白竖图同时填入缩略图与原图缓存，排除解码时序和图片内容的影响。
    final thumb = discourseImageProvider(url);
    final side = (tester.view.physicalSize.longestSide * 3)
        .clamp(2048, 8192)
        .round();
    final original = ResizeImage(
      discourseImageProvider(url, bucket: BlobImageCache.originalBucket),
      width: side,
      height: side,
      policy: ResizeImagePolicy.fit,
    );
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(FluxSwatches.white, BlendMode.src);
    final picture = recorder.endRecording();
    final white = picture.toImageSync(20, 40);
    picture.dispose();
    for (final provider in [
      thumb,
      original,
      if (gallery)
        // 390 宽视口下缩略图条和四列网格的单格解码尺寸。
        for (final extent in [48, 81])
          ResizeImage(
            original.imageProvider,
            width: extent,
            height: extent,
            policy: ResizeImagePolicy.fit,
          ),
    ]) {
      final key = await provider.obtainKey(ImageConfiguration.empty);
      PaintingBinding.instance.imageCache.putIfAbsent(
        key,
        () => OneFrameImageStreamCompleter(
          SynchronousFuture(ImageInfo(image: white.clone())),
        ),
      );
    }
    white.dispose();

    boundary = GlobalKey();
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: RepaintBoundary(
            key: boundary,
            child: AppWindow(
              navigatorKey: navigatorKey,
              builder: (_, child) => BlurSettingsScope(
                settings: BlurSettings(enabled: blur),
                child: ImmersiveInsetsHoldScope(child: child!),
              ),
              home: Builder(
                builder: (context) => FluxScaffold(
                  body: Center(
                    child: HeroImage(
                      heroTag: tag,
                      coverFlight: cover,
                      flightImage: thumb,
                      onTap: () => ImageViewerPage.open(
                        context,
                        url,
                        heroTag: tag,
                        thumbnailUrl: url,
                        initialIndex: initialIndex,
                        galleryImages: gallery ? List.filled(count, url) : null,
                        heroTags: gallery
                            ? List.generate(
                                count,
                                (i) => i == initialIndex ? tag : 'other-$i',
                              )
                            : null,
                        thumbnailUrls: gallery ? List.filled(count, url) : null,
                        filenames: filename ? const ['portrait.png'] : null,
                        heroSourceFit: cover ? BoxFit.cover : null,
                      ),
                      child: SizedBox(
                        width: 64,
                        height: 128,
                        child: Image(
                          image: thumb,
                          fit: cover ? BoxFit.cover : BoxFit.contain,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.byType(HeroImage));
    await tester.pump();
  }

  // 从包含 Navigator 和飞行图片的整帧取样。
  Future<List<int>> brightness(WidgetTester tester, List<Offset> points) async {
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    return (await tester.runAsync(() async {
      final image = await render.toImage();
      try {
        final pixels = (await image.toByteData())!;
        return [
          for (final p in points)
            pixels.getUint8((p.dy.floor() * image.width + p.dx.floor()) * 4),
        ];
      } finally {
        image.dispose();
      }
    }))!;
  }

  // 两点避开图标和文字，中点确认是在白图上。
  Future<List<int>> edgeBrightness(WidgetTester tester) async {
    final sample = await brightness(tester, const [
      Offset(70, 18),
      Offset(70, 391),
      Offset(70, 200),
    ]);
    expect(sample.last, 255, reason: '视口中央应为白色图片');
    return sample.sublist(0, 2);
  }

  void expectContinuous(List<int> before, List<int> after) {
    for (var i = 0; i < 2; i++) {
      expect(after[i], closeTo(before[i], 12), reason: '$before → $after');
    }
  }

  testWidgets('网格淡入和收起跨过不透明帧时，面板底色保持连续', (tester) async {
    await open(tester, count: 68, initialIndex: 33);
    await tester.pumpAndSettle();
    final counter = tester.getCenter(find.text('34 / 68'));
    await tester.tapAt(counter);
    await tester.pump();
    final grid = tester.getRect(find.byKey(const ValueKey('gallery-grid')));
    // 两列之间始终露出面板底色，避开渐隐边缘和缩放中的缩略图。
    final gap = Offset(grid.center.dx, grid.top + 107);
    Future<int> brightnessAfter(int milliseconds) async {
      await tester.pump(Duration(milliseconds: milliseconds));
      return (await brightness(tester, [gap])).single;
    }

    // 进度到 42% 时透明度到顶，展开和收起分别跨过这一帧。
    final opening = await brightnessAfter(136);
    expect(opening, lessThan(160));
    expect(await brightnessAfter(10), closeTo(opening, 4));
    await tester.pumpAndSettle();
    await tester.tapAt(counter);
    await tester.pump();
    final closing = await brightnessAfter(134);
    expect(await brightnessAfter(10), closeTo(closing, 4));
    await tester.pumpAndSettle();
  });

  for (final vertical in [false, true]) {
    testWidgets('${vertical ? '网格上下' : '缩略图条左右'}只在还有图片的方向渐隐，首尾完整显示', (
      tester,
    ) async {
      final count = vertical ? 68 : 15;
      final index = vertical ? 33 : 7;
      await open(tester, count: count, initialIndex: index);
      await tester.pumpAndSettle();
      final counter = tester.getCenter(find.text('${index + 1} / $count'));
      if (vertical) {
        await tester.tapAt(counter);
      } else {
        await tester.longPressAt(counter);
      }
      await tester.pumpAndSettle();
      final panel = find.byKey(
        ValueKey(vertical ? 'gallery-grid' : 'gallery-preview'),
      );
      final bounds = tester.getRect(panel);
      final controller = tester
          .widget<BoxScrollView>(
            find.descendant(
              of: panel,
              matching: find.byType(vertical ? GridView : ListView),
            ),
          )
          .controller!;

      // 各端都在同一张白色缩略图的中线取两点，避开圆角和图片间距。
      Future<(int, int)> falloff() async {
        Offset at(double position) => vertical
            ? Offset(bounds.left + 48, position)
            : Offset(position, bounds.center.dy);
        final start = vertical ? bounds.top : bounds.left;
        final end = vertical ? bounds.bottom : bounds.right;
        final near = vertical ? 13.0 : 10.0;
        final far = vertical ? 26.0 : 30.0;
        final sample = await brightness(tester, [
          at(start + far),
          at(start + near),
          at(end - far),
          at(end - near),
        ]);
        return (sample[0] - sample[1], sample[2] - sample[3]);
      }

      final middle = await falloff();
      expect(middle.$1, greaterThan(25));
      expect(middle.$2, greaterThan(25));
      controller.jumpTo(0);
      await tester.pumpAndSettle();
      expect((await falloff()).$1.abs(), lessThan(5));
      controller.jumpTo(controller.position.maxScrollExtent);
      await tester.pumpAndSettle();
      expect((await falloff()).$2.abs(), lessThan(5));
    });
  }

  testWidgets('工具栏淡入时暂停背景滤镜，完全显示的同一帧恢复局部模糊', (tester) async {
    await open(tester, count: 2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    final flight = find.byType(CoverContainFlightImage);
    final start = tester.getRect(flight);
    expect(find.byType(ImageViewerPill), findsNWidgets(3));
    expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
    final close = tester.element(findAppIcon(AppIcons.close));
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
    }
    expect(tester.getRect(flight), isNot(start));

    // 按住关闭按钮跨过滤镜切换点，切换时不能丢失当前手势。
    final press = await tester.startGesture(
      tester.getCenter(findAppIcon(AppIcons.close)),
    );
    // 工具栏比图片先落位，Hero 尚未结束时已经能模糊背后的图片。
    await tester.pump(const Duration(milliseconds: 40));
    expect(flight, findsOneWidget);
    expect(tester.layers.whereType<BackdropFilterLayer>(), hasLength(3));
    expect(tester.element(findAppIcon(AppIcons.close)), same(close));
    await press.up();
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
  });

  testWidgets('工具栏淡入时可以点关闭，返回后不残留背景滤镜', (tester) async {
    await open(tester);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    expect(find.byType(ImageViewerPill), findsNWidgets(2));
    expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(find.byType(ImageViewerPill), findsNothing);
    expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
  });

  for (final (highContrast, blur) in [(true, true), (false, false)]) {
    testWidgets('${highContrast ? '高对比度' : '关闭模糊'}时工具栏使用实色背景', (tester) async {
      if (highContrast) {
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(highContrast: true);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );
      }
      await open(tester, blur: blur);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 64));
      expect(find.byType(CoverContainFlightImage), findsOneWidget);
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
      await tester.pumpAndSettle();
      expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
      final pills = find.byType(ImageViewerPill);
      expect(pills, findsNWidgets(2));
      for (final pill in [pills.first, pills.last]) {
        final surface = find.descendant(
          of: pill,
          matching: find.byWidgetPredicate(
            (widget) =>
                widget is DecoratedBox &&
                widget.decoration is ShapeDecoration &&
                (widget.decoration as ShapeDecoration).color?.a == 1,
          ),
        );
        expect(surface, findsOneWidget);
      }
    });
  }

  testWidgets('点开时，飞行末帧和落位后的画面边缘亮度连续', (tester) async {
    await open(tester);
    await tester.pump();
    final route = ModalRoute.of(tester.element(find.byType(ImageViewerPage)))!;
    await tester.pump(
      route.transitionDuration - const Duration(milliseconds: 16),
    );
    expect(find.byType(CoverContainFlightImage), findsOneWidget);
    final before = await edgeBrightness(tester);
    await tester.pumpAndSettle();
    final after = await edgeBrightness(tester);
    expect(after, [255, 255]);
    expectContinuous(before, after);
  });

  testWidgets('点关闭时，图片开始缩回的首帧保持画面边缘亮度', (tester) async {
    await open(tester);
    await tester.pumpAndSettle();
    expect(tester.layers.whereType<BackdropFilterLayer>(), hasLength(2));
    final before = await edgeBrightness(tester);
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 8));
    expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
    final after = await edgeBrightness(tester);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expectContinuous(before, after);
  });

  testWidgets('打开途中立即关闭，画面边缘亮度在换向时连续', (tester) async {
    await open(tester);
    await tester.pump();
    final route = ModalRoute.of(tester.element(find.byType(ImageViewerPage)))!;
    await tester.pump(
      route.transitionDuration - const Duration(milliseconds: 46),
    );
    expect(find.byType(CoverContainFlightImage), findsOneWidget);
    final before = await edgeBrightness(tester);
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pump();
    final after = await edgeBrightness(tester);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(before, [255, 255]);
    expectContinuous(before, after);
  });

  testWidgets('取消交互式返回，画面和关闭按钮都交回查看器', (tester) async {
    Future<void> backGesture(String method, [double? progress]) =>
        tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          'flutter/backgesture',
          const StandardMethodCodec().encodeMethodCall(
            MethodCall(
              method,
              progress == null
                  ? null
                  : {
                      'touchOffset': <double>[5, 200],
                      'progress': progress,
                      'swipeEdge': 0,
                    },
            ),
          ),
          (_) {},
        );
    await open(tester, cover: true);
    await tester.pumpAndSettle();
    final route = ModalRoute.of(tester.element(find.byType(ImageViewerPage)))!;
    final before = await edgeBrightness(tester);
    await backGesture('startBackGesture', 0);
    await tester.pump();
    await backGesture('updateBackGestureProgress', 0.02);
    await tester.pump();
    expect(route.navigator!.userGestureInProgress, isTrue);
    expect(find.byType(CoverContainFlightImage), findsOneWidget);
    expectContinuous(before, await edgeBrightness(tester));
    await backGesture('cancelBackGesture');
    await tester.pumpAndSettle();
    expect(await edgeBrightness(tester), before);
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('无文件名的图片返回裁剪缩略图时保持边缘原亮度', (tester) async {
    await open(tester, cover: true, filename: false);
    await tester.pumpAndSettle();
    final before = await edgeBrightness(tester);
    expect(before.first, 255);
    expect(before.last, 255);
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 8));
    expect(find.byType(CoverContainFlightImage), findsOneWidget);
    expectContinuous(before, await edgeBrightness(tester));
    await tester.pumpAndSettle();
  });

  testWidgets('点图隐藏工具栏后，返回首帧不会出现额外遮罩', (tester) async {
    await open(tester);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(70, 18));
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
    expect(await edgeBrightness(tester), [255, 255]);
    Navigator.of(tester.element(find.byType(ImageViewerPage))).pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 8));
    expect(await edgeBrightness(tester), [255, 255]);
    await tester.pumpAndSettle();
  });
}
