import 'dart:convert';
import 'dart:io';
import 'dart:ui' show GestureSettings;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/native/fluxdo_core_library.dart';
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/hero_image.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/lazy_image.dart';
import 'package:fluxdo/widgets/layout/immersive_insets_hold.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

void main() {
  final imageBytes = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII=',
  );
  late GlobalKey<NavigatorState> navigator;
  late List<MethodCall> systemUiCalls;

  Future<void> openViewer(
    WidgetTester tester, {
    Future<void> Function(BuildContext)? open,
    Widget? homeBody,
  }) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 34);
    tester.view.viewPadding = const FakeViewPadding(top: 24, bottom: 34);
    addTearDown(tester.view.reset);

    systemUiCalls = [];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setEnabledSystemUIMode' ||
            call.method == 'SystemChrome.setEnabledSystemUIOverlays') {
          systemUiCalls.add(call);
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    navigator = navigatorKey;
    late BuildContext homeContext;
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigator,
            builder: (context, child) => ImmersiveInsetsHoldScope(child: child!),
            home: Builder(
              builder: (context) {
                homeContext = context;
                return FluxScaffold(body: homeBody);
              },
            ),
          ),
        ),
      ),
    );
    if (open == null) {
      await tester.runAsync(
        () => precacheImage(
          ResizeImage(
            MemoryImage(imageBytes),
            width: 2400,
            height: 2400,
            policy: ResizeImagePolicy.fit,
          ),
          homeContext,
        ),
      );
      ImageViewerPage.openBytes(homeContext, imageBytes);
    } else {
      await open(homeContext);
    }
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(systemUiCalls, isEmpty);
  }

  Future<void> cacheGallery(
    WidgetTester tester,
    BuildContext context,
    List<String> urls, {
    Uint8List? longImage,
  }) async {
    // 原图与相邻预取只读本地测试缓存。
    final root = (await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('fluxdo-viewer-');
      await BlobImageCache.configureForTesting(root: dir);
      for (final url in urls) {
        await BlobImageCache.write(
          BlobImageCache.originalBucket,
          url,
          url == urls.last && longImage != null ? longImage : imageBytes,
        );
        // 先解码测试视口（长边 800）的查看器原图，帧推进只受测试时钟控制。
        if (context.mounted) {
          await precacheImage(
            ResizeImage(
              discourseImageProvider(
                url,
                bucket: BlobImageCache.originalBucket,
                staticMaxDimension: 2400,
              ),
              width: 2400,
              height: 2400,
              policy: ResizeImagePolicy.fit,
            ),
            context,
          );
        }
      }
      return dir;
    }))!;
    addTearDown(() async {
      await BlobImageCache.configureForTesting();
      // Windows 不能删除仍在读取的文件。让测试时钟处理未完成的读盘回调。
      for (var i = 0; ; i++) {
        try {
          await root.delete(recursive: true);
          break;
        } on PathAccessException catch (error) {
          if (!Platform.isWindows || error.osError?.errorCode != 32 || i >= 8) {
            rethrow;
          }
          await tester.idle();
        }
      }
    });
  }

  double controlsOpacity(WidgetTester tester, Finder control) {
    var opacity = 1.0;
    tester.element(control).visitAncestorElements((element) {
      final widget = element.widget;
      if (widget is ExtendedImageSlidePage) return false;
      if (widget is Opacity) opacity *= widget.opacity;
      if (widget is FadeTransition) opacity *= widget.opacity.value;
      return true;
    });
    return opacity;
  }

  Future<void> toggleControls(
    WidgetTester tester, {
    Offset at = const Offset(200, 400),
  }) async {
    await tester.tapAt(at);
    // 等待图片手势层区分单击与双击。
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
  }

  Future<void> startDoubleTapImage(WidgetTester tester) async {
    const point = Offset(160, 360);
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(point);
    await tester.pump();
  }

  Future<void> doubleTapImage(WidgetTester tester) async {
    await startDoubleTapImage(tester);
    await tester.pumpAndSettle();
  }

  void expectSingleRestore() {
    expect(systemUiCalls.map((call) => [call.method, call.arguments]), [
      ['SystemChrome.setEnabledSystemUIMode', 'SystemUiMode.immersiveSticky'],
      [
        'SystemChrome.setEnabledSystemUIOverlays',
        ['SystemUiOverlay.top', 'SystemUiOverlay.bottom'],
      ],
      ['SystemChrome.setEnabledSystemUIMode', 'SystemUiMode.edgeToEdge'],
    ]);
  }

  testWidgets('普通查看后点关闭，不重新切换系统栏模式', (tester) async {
    await openViewer(tester);
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pumpAndSettle();

    expect(find.byType(ImageViewerPage), findsNothing);
    expect(systemUiCalls, isEmpty, reason: '未隐藏过系统栏，退场不能触发安全区变化');
  });

  testWidgets('从顶部工具栏的空白处点按也能收起工具栏', (tester) async {
    await openViewer(tester);
    await toggleControls(tester, at: const Offset(200, 75));
    expect(systemUiCalls.map((call) => call.arguments), [
      'SystemUiMode.immersiveSticky',
    ]);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expectSingleRestore();
  });

  testWidgets('双击缩放保留工具栏显隐，放大后单击可调出工具栏并直接关闭', (tester) async {
    await openViewer(tester);
    final controller = tester
        .widget<GestureImageView>(find.byType(GestureImageView))
        .controller;
    final close = findAppIcon(AppIcons.close);
    final save = findAppIcon(AppIcons.download);

    await doubleTapImage(tester);
    expect(controller.details!.totalScale, greaterThan(1));
    expect(controlsOpacity(tester, close), 1);
    expect(save.hitTestable(), findsOneWidget);
    expect(systemUiCalls, isEmpty);

    await toggleControls(tester);
    expect(close.hitTestable(), findsNothing);
    expect(save.hitTestable(), findsNothing);
    await doubleTapImage(tester);
    expect(controller.details!.totalScale, 1);
    await doubleTapImage(tester);
    expect(controller.details!.totalScale, greaterThan(1));
    expect(controlsOpacity(tester, close), 0);
    final zoomed = controller.details!.destinationRect;
    await toggleControls(tester);
    expectSingleRestore();
    expect(controller.details!.destinationRect, zoomed);
    expect(save.hitTestable(), findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
  });

  testWidgets('画廊第二张双指放大后仍能切换页码、文件名和操作栏', (tester) async {
    const urls = ['https://example.test/a.png', 'https://example.test/b.png'];
    await openViewer(
      tester,
      homeBody: const Center(
        child: HeroImage(heroTag: 'b', child: SizedBox.square(dimension: 64)),
      ),
      open: (context) async {
        await cacheGallery(tester, context, urls);
        if (!context.mounted) return;
        ImageViewerPage.open(
          context,
          urls[1],
          initialIndex: 1,
          galleryImages: urls,
          heroTag: 'b',
          filenames: const ['a.png', 'b.png'],
        );
      },
    );
    final controller = tester
        .widget<GestureImageView>(find.byType(GestureImageView).hitTestable())
        .controller;
    final top = await tester.startGesture(const Offset(200, 340));
    final bottom = await tester.startGesture(const Offset(200, 460));
    await top.moveBy(const Offset(0, -40));
    await tester.pump();
    await bottom.moveBy(const Offset(0, 80));
    await top.moveBy(const Offset(0, -40));
    await top.up();
    await bottom.up();
    await tester.pumpAndSettle();
    expect(controller.details!.totalScale, greaterThan(1));
    final zoomed = controller.details!.destinationRect;
    void expectControls(bool visible) {
      for (final control in [
        find.text('2 / 2'),
        find.text('b.png'),
        findAppIcon(AppIcons.close),
        findAppIcon(AppIcons.download),
      ]) {
        expect(controlsOpacity(tester, control), visible ? 1 : 0);
      }
    }

    expectControls(true);
    for (final visible in [false, true]) {
      await toggleControls(tester);
      expectControls(visible);
      expect(controller.details!.destinationRect, zoomed);
    }
    await doubleTapImage(tester);
    expect(controller.details!.totalScale, 1);
    expectControls(true);
    expectSingleRestore();
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
  });

  Future<void> expectPinchRebound(
    WidgetTester tester, {
    double distance = 90,
    bool driftOnRelease = false,
    bool tapDuringRebound = false,
  }) async {
    final controller = tester
        .widget<GestureImageView>(find.byType(GestureImageView).hitTestable())
        .controller;
    final original = controller.details!.destinationRect!;
    final top = await tester.startGesture(const Offset(200, 240));
    final bottom = await tester.startGesture(const Offset(200, 560));
    // 先触发双指识别，再从识别器建立的起点向内捏合。
    await top.moveBy(const Offset(0, 40));
    await tester.pump();
    await bottom.moveBy(Offset(0, -distance));
    await top.moveBy(Offset(0, distance));
    await tester.pump();
    final released = controller.details!.totalScale!;
    expect(released, lessThan(1));
    if (distance == 90) expect(released, inInclusiveRange(0.35, 0.55));
    expect(
      controller.details!.destinationRect!.width,
      lessThan(original.width),
    );

    await top.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    if (driftOnRelease) await bottom.moveBy(const Offset(2, 0));
    await bottom.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    expect(controller.details!.totalScale, inExclusiveRange(released, 1));
    if (tapDuringRebound) await toggleControls(tester);
    await tester.pumpAndSettle();
    expect(controller.details!.totalScale, 1);
    expect(controller.details!.destinationRect, original);
    expect(controller.details!.actionType, ActionType.pan);
    expect(controller.details!.userOffset, isTrue);
  }

  testWidgets('双指捏放同时移动，原来的图像点始终位于双指中心', (tester) async {
    await openViewer(tester);
    final controller = tester
        .widget<GestureImageView>(find.byType(GestureImageView))
        .controller;
    final a = await tester.startGesture(const Offset(160, 400));
    final b = await tester.startGesture(const Offset(240, 400));
    await a.moveBy(const Offset(-40, 0));
    await tester.pump();
    await b.moveBy(const Offset(40, 0));
    await tester.pump();
    final before = controller.details!.destinationRect!;
    const focus = Offset(200, 400);
    final anchor = (focus - before.topLeft) / before.width;
    await a.moveBy(const Offset(20, 0));
    await b.moveBy(const Offset(100, 0));
    await tester.pump();
    final after = controller.details!.destinationRect!;
    expect(after.width, greaterThan(before.width));
    expect(
      (after.topLeft + anchor * after.width - const Offset(260, 400)).distance,
      lessThan(1),
    );
    await a.up();
    await b.up();
    await tester.pumpAndSettle();
  });

  testWidgets('双击后按住上下拖动连续缩放，松手不切换工具栏、不下滑关闭', (tester) async {
    await openViewer(tester);
    final controller = tester
        .widget<GestureImageView>(find.byType(GestureImageView))
        .controller;
    const point = Offset(150, 375);
    await tester.tapAt(point);
    await tester.pump(const Duration(milliseconds: 80));
    final drag = await tester.startGesture(point);
    await tester.pump(const Duration(milliseconds: 550));
    await drag.moveBy(const Offset(0, 40));
    await tester.pump(const Duration(milliseconds: 550));
    await drag.moveBy(const Offset(0, 120));
    await tester.pump();
    expect(controller.details!.totalScale, closeTo(2, 0.01));
    expect(controller.details!.destinationRect!.left, closeTo(-150, 1));
    await drag.moveBy(const Offset(0, -80));
    await tester.pump();
    final endScale = controller.details!.totalScale!;
    expect(endScale, inExclusiveRange(1, 2));
    await drag.up();
    await tester.pumpAndSettle();
    expect(controller.details!.totalScale, endScale);
    expect(controller.slideOffset, Offset.zero);
    expect(systemUiCalls, isEmpty);
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(findAppIcon(AppIcons.download).hitTestable(), findsOneWidget);
  });

  testWidgets('正文内嵌 PNG 可以点击查看原图，关闭后仍正常显示', (tester) async {
    final url = 'data:image/png;base64,${base64Encode(imageBytes)}';
    final body = ValueNotifier<Widget>(const SizedBox.shrink());
    addTearDown(body.dispose);
    await openViewer(
      tester,
      homeBody: ValueListenableBuilder(
        valueListenable: body,
        builder: (_, value, _) => value,
      ),
      open: (context) async {
        // 在真实异步环境解码两种尺寸，均从 URI 取字节，不预写缓存。
        await tester.runAsync(() async {
          for (final (bucket, w, h) in [
            (BlobImageCache.contentBucket, 80, 4096),
            (BlobImageCache.originalBucket, 2400, 2400),
          ]) {
            if (!context.mounted) return;
            await precacheImage(
              resizeContentImage(
                discourseImageProvider(url, bucket: bucket),
                width: w,
                height: h,
              ),
              context,
            );
          }
        });
        body.value = FluxdoRenderCallbacks.generic(
          heroTagNamespace: 'inline',
        ).render(cookedHtml: '<p><img src="$url" width="80" height="80"></p>');
        await tester.pumpAndSettle();
        final pixels = find.descendant(
          of: find.byType(LazyImage),
          matching: find.byType(RawImage),
        );
        expect(tester.widget<RawImage>(pixels).image, isNotNull);
        await tester.tap(find.byType(LazyImage));
      },
    );
    final viewer = tester.widget<GestureImageView>(
      find.byType(GestureImageView),
    );
    expect(viewer.controller.details?.destinationRect, isNotNull);
    expect(
      tester.widget<ImageViewerPage>(find.byType(ImageViewerPage)).imageUrl,
      url,
    );
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    expect(find.byType(LazyImage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('单图轻捏后自动回弹，回弹中轻点也能恢复初始大小', (tester) async {
    await openViewer(tester);
    await expectPinchRebound(tester, distance: 7);
    await expectPinchRebound(tester, tapDuringRebound: true);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
  });

  testWidgets('画廊第二张捏合缩小后自动回弹，松手时单指轻微横移也能归位', (tester) async {
    const urls = ['https://example.test/a.png', 'https://example.test/b.png'];
    await openViewer(
      tester,
      open: (context) async {
        await cacheGallery(tester, context, urls);
        if (context.mounted) {
          ImageViewerPage.open(
            context,
            urls[1],
            initialIndex: 1,
            galleryImages: urls,
          );
        }
      },
    );
    await expectPinchRebound(tester);
    await expectPinchRebound(tester, driftOnRelease: true);
    expect(find.text('2 / 2'), findsOneWidget);
  });

  testWidgets('未被降采样的窄长截图也能双击放大到屏幕宽度', (tester) async {
    const url = 'https://example.test/narrow.png';
    final screenshot = img.encodePng(img.Image(width: 120, height: 1800));
    await openViewer(
      tester,
      open: (context) async {
        await cacheGallery(tester, context, [url], longImage: screenshot);
        if (context.mounted) ImageViewerPage.open(context, url);
      },
    );
    await doubleTapImage(tester);
    final controller = tester
        .widget<GestureImageView>(find.byType(GestureImageView))
        .controller;
    expect(controller.details!.destinationRect!.width, closeTo(400, 1));
    expect(controller.detail, isNull);
  });

  testWidgets('双击中途接手拖动或重置页面会取消预定落点', (tester) async {
    await openViewer(tester);
    final controller = tester
        .widget<GestureImageView>(find.byType(GestureImageView))
        .controller;
    await startDoubleTapImage(tester);
    await tester.pump(const Duration(milliseconds: 48));
    final interrupted = controller.details!.totalScale!;
    expect(
      interrupted,
      inExclusiveRange(1, controller.doubleTapTarget!.totalScale!),
    );
    final touch = await tester.startGesture(const Offset(200, 400));
    expect(controller.doubleTapTarget, isNull);
    await tester.pump(const Duration(milliseconds: 120));
    expect(controller.details!.totalScale, interrupted);
    await touch.cancel();
    controller.reset();
    await tester.pumpAndSettle();

    await startDoubleTapImage(tester);
    await tester.pump(const Duration(milliseconds: 48));
    expect(controller.doubleTapTarget, isNotNull);
    controller.reset();
    await tester.pumpAndSettle();
    expect(controller.doubleTapTarget, isNull);
    expect(controller.details!.totalScale, 1);
  });

  Future<void> checkLongImage(
    WidgetTester tester,
    String format,
    Uint8List screenshot,
  ) async {
    final urls = [
      'https://example.test/normal.png',
      'https://example.test/long.$format',
    ];
    await openViewer(
      tester,
      open: (context) async {
        await cacheGallery(tester, context, urls, longImage: screenshot);
        if (!context.mounted) return;
        ImageViewerPage.open(
          context,
          urls.last,
          initialIndex: 1,
          galleryImages: urls,
        );
      },
    );
    final active = find.byType(GestureImageView).hitTestable();
    final controller = tester.widget<GestureImageView>(active).controller;
    final preview = tester.widget<RawGestureImage>(
      find.descendant(of: active, matching: find.byType(RawGestureImage)),
    );
    expect(preview.image!.height, 2400);
    expect(preview.image!.width, 80);
    expect(controller.detail, isNull);
    final native = FluxdoCoreLibrary.open(FluxdoModule.image);
    Future<void> waitDetail({Rect? before}) async {
      // 仅等真实 I/O 和解码，冻结动画时钟，确保不依赖动画结束或松手后的延迟。
      for (var i = 0; i < 80; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (controller.detail != null &&
            controller.detail!.fraction != before) {
          return;
        }
      }
      fail('未加载可见区域');
    }

    await startDoubleTapImage(tester);
    final target = controller.doubleTapTarget!.destinationRect!;
    expect(target.width, closeTo(400, 1));
    await tester.pump(const Duration(milliseconds: 64));
    if (native != null) await waitDetail();
    expect(controller.details!.destinationRect!.width, lessThan(target.width));
    final first = controller.detail;
    await tester.pumpAndSettle();
    expect(controller.doubleTapTarget, isNull);
    final landed = controller.details!.destinationRect!;
    expect(landed.width, closeTo(target.width, 0.01));
    expect(landed.top, closeTo(target.top, 0.01));
    if (native != null) {
      final detail = controller.detail!;
      expect(detail.image, same(first!.image));
      expect(detail.image.height, lessThan(600));
      expect(detail.image.width, 160);
      final pan = await tester.startGesture(const Offset(200, 650));
      await pan.moveBy(const Offset(0, -60));
      await tester.pump();
      await pan.moveBy(const Offset(0, -410));
      await tester.pump(const Duration(milliseconds: 16));
      await waitDetail(before: detail.fraction);
      expect(controller.detail!.fraction.top, greaterThan(detail.fraction.top));
      await pan.up();
      await tester.pumpAndSettle();
    }
    await doubleTapImage(tester);
    expect(controller.detail, isNull);
    expect(controller.details!.totalScale, 1);
    await startDoubleTapImage(tester);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.dragFrom(
      tester.getCenter(find.text('2 / 2')),
      const Offset(-100, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 / 2'), findsOneWidget);
    expect(controller.doubleTapTarget, isNull);
    expect(controller.details!.totalScale, 1);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    expect(controller.detail, isNull);
    expect(tester.takeException(), isNull);
  }

  testWidgets('超长截图在双击动画和拖动中补清可见区域，缩回或翻页释放高清纹理', (tester) async {
    final screenshot = img.encodePng(img.Image(width: 160, height: 4800));
    await checkLongImage(tester, 'png', screenshot);
  });

  testWidgets('有损 WebP 长图按查看器尺寸预览，放大后按原图宽度补清并随拖动更新', (tester) async {
    final screenshot = img.encodeWebP(
      img.Image(width: 160, height: 4800),
      lossless: false,
    );
    await checkLongImage(tester, 'webp', screenshot);
  });

  testWidgets('取消拖动从松手位置回弹，中途再拖可以接住图片', (tester) async {
    await openViewer(tester);
    final slide = tester.state<ExtendedImageSlidePageState>(
      find.byType(ExtendedImageSlidePage),
    );
    final image = tester.widget<GestureImageView>(
      find.byType(GestureImageView),
    );
    final controller = image.controller;
    final close = findAppIcon(AppIcons.close);
    const drag = Offset(0, 75);
    slide.slide(drag, controller: controller);
    await tester.pump();
    final releaseScale = controller.slideScale;
    expect(releaseScale, lessThan(1));
    expect(controlsOpacity(tester, close), closeTo(1 - drag.dy / 800, 0.001));

    slide.endSlide(ScaleEndDetails());
    expect(controller.slideOffset, drag, reason: '回弹启动时图片应停在松手位置');
    expect(controller.slideScale, releaseScale);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    final halfway = controller.slideOffset;
    expect(halfway.dy, inExclusiveRange(0, drag.dy));
    expect(
      controlsOpacity(tester, close),
      closeTo(1 - halfway.dy / 800, 0.001),
    );

    const more = Offset(0, 10);
    slide.slide(more, controller: controller);
    expect(controller.slideOffset, halfway + more);
    await tester.pump(const Duration(milliseconds: 50));
    expect(controller.slideOffset, halfway + more);
    slide.endSlide(ScaleEndDetails());
    await tester.pumpAndSettle();
    expect(controller.slideOffset, Offset.zero);
    expect(controller.slideScale, 1);
    expect(controlsOpacity(tester, close), 1);
    expect(slide.isSliding, isFalse);
    expect(systemUiCalls, isEmpty);
  });

  testWidgets('从顶部渐变处下滑可以直接关闭图片', (tester) async {
    await openViewer(tester);
    await tester.flingFrom(const Offset(200, 75), const Offset(0, 320), 1200);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(systemUiCalls, isEmpty);
  });

  final strip = find.byKey(const ValueKey('gallery-preview'));
  Finder thumbnail(int index) =>
      find.descendant(of: strip, matching: find.byKey(ValueKey(index)));
  final grid = find.byKey(const ValueKey('gallery-grid'));
  Finder gridCell(int index) =>
      find.descendant(of: grid, matching: find.byKey(ValueKey(index)));

  Future<void> openGallery(WidgetTester tester, int count, int initialIndex) =>
      openViewer(
        tester,
        open: (context) async {
          const url = 'https://example.test/gallery-counter.png';
          await cacheGallery(tester, context, [url]);
          if (!context.mounted) return;
          ImageViewerPage.open(
            context,
            url,
            initialIndex: initialIndex,
            galleryImages: List.filled(count, url),
            filenames: List.generate(count, (i) => 'photo-$i.png'),
          );
        },
      );

  Future<ExtendedPageController> openMiddleImage(
    WidgetTester tester, {
    Uint8List? longImage,
  }) async {
    tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
    const side = 'https://example.test/side.png';
    final middle = longImage == null
        ? 'https://example.test/middle.png'
        : 'https://example.test/tall.png';
    await openViewer(
      tester,
      open: (context) async {
        final urls = [side, middle];
        await cacheGallery(tester, context, urls, longImage: longImage);
        if (!context.mounted) return;
        ImageViewerPage.open(
          context,
          middle,
          initialIndex: 1,
          galleryImages: [side, middle, side],
        );
      },
    );
    return tester
        .widget<ExtendedImageGesturePageView>(
          find.byType(ExtendedImageGesturePageView),
        )
        .controller;
  }

  for (final (name, start, drift) in [
    ('斜向起手后下滑', const Offset(-10, 7), const Offset(-4, 11)),
    ('竖滑起手后短暂横偏', const Offset(3, 18), const Offset(6, 1)),
    ('纵向先过设备门槛后横移', const Offset(2, 9), const Offset(45, 0)),
    ('斜滑越过纵向门槛后再横移', const Offset(-24, 10), const Offset(-40, 1)),
  ]) {
    testWidgets('画廊第二张$name时只拖动关闭，不横移翻页', (tester) async {
      final pager = await openMiddleImage(tester);
      final slide = tester.state<ExtendedImageSlidePageState>(
        find.byType(ExtendedImageSlidePage),
      );
      final pixels = pager.offset;
      final drag = await tester.startGesture(const Offset(200, 320));
      for (final step in [start, drift, const Offset(-24, 62)]) {
        await drag.moveBy(step);
        await tester.pump(const Duration(milliseconds: 16));
        expect(pager.offset, pixels, reason: '拖动过程中也不能拉出相邻图片');
      }
      expect(slide.offset.dy, greaterThan(0));
      await drag.moveBy(const Offset(10, 160));
      await drag.up();
      await tester.pumpAndSettle();
      expect(find.byType(ImageViewerPage), findsNothing);
    });
  }

  testWidgets('画廊短横移不翻页，明确横滑后可反向拖回', (tester) async {
    final pager = await openMiddleImage(tester);
    final drag = await tester.startGesture(const Offset(300, 400));
    await drag.moveBy(const Offset(-18, 0));
    await tester.pump();
    expect(pager.page, 1);
    await drag.moveBy(const Offset(-8, 2));
    await drag.moveBy(const Offset(-100, 5));
    await tester.pump();
    expect(pager.page, greaterThan(1.2));
    await drag.moveBy(const Offset(100, 50));
    await tester.pump();
    expect(pager.page, closeTo(1, 0.05));
    await drag.up();
    await tester.pumpAndSettle();
    expect(pager.page, 1);
  });

  testWidgets('画廊未拖过半屏时慢拖回弹，快速轻甩可翻页', (tester) async {
    final pager = await openMiddleImage(tester);
    await tester.timedDragFrom(
      const Offset(300, 400),
      const Offset(-90, 0),
      const Duration(milliseconds: 400),
    );
    await tester.pumpAndSettle();
    expect(pager.page, 1);
    await tester.flingFrom(const Offset(300, 400), const Offset(-120, 8), 1200);
    await tester.pumpAndSettle();
    expect(pager.page, 2);
  });

  testWidgets('画廊双指捏合后剩下的一指横移不会翻页', (tester) async {
    final pager = await openMiddleImage(tester);
    final image = tester
        .widget<GestureImageView>(find.byType(GestureImageView).hitTestable())
        .controller;
    final left = await tester.startGesture(const Offset(80, 400));
    final right = await tester.startGesture(const Offset(320, 400));
    await left.moveBy(const Offset(40, 0));
    await right.moveBy(const Offset(-60, 0));
    await tester.pump();
    expect(image.details!.totalScale, lessThan(1));
    await left.up();
    await right.moveBy(const Offset(-50, 0));
    await tester.pump();
    expect(pager.page, 1);
    await right.up();
    await tester.pumpAndSettle();
    expect(image.details!.totalScale, 1);
    expect(pager.page, 1);
  });

  testWidgets('画廊长图放大到屏宽后竖滑夹杂横移仍能阅读，重新横滑可从边界翻页', (tester) async {
    final pager = await openMiddleImage(
      tester,
      longImage: img.encodePng(img.Image(width: 120, height: 1800)),
    );
    await doubleTapImage(tester);
    final image = tester
        .widget<GestureImageView>(find.byType(GestureImageView).hitTestable())
        .controller;
    final initial = image.details!.destinationRect!;
    expect(initial.width, closeTo(400, 1));
    final drag = await tester.startGesture(const Offset(150, 520));
    for (final step in [
      const Offset(3, -20),
      const Offset(6, -60),
      const Offset(32, -2),
      const Offset(9, -100),
    ]) {
      await drag.moveBy(step);
      await tester.pump(const Duration(milliseconds: 16));
      expect(pager.page, 1);
    }
    expect(image.details!.destinationRect!.top, lessThan(initial.top - 140));
    await drag.up();
    await tester.pumpAndSettle();
    await tester.flingFrom(const Offset(60, 400), const Offset(280, 0), 1000);
    await tester.pumpAndSettle();
    expect(pager.page, 0);
  });

  testWidgets('点按页码从当前行展开网格，快速反向不中断，旋转后仍在当前行', (tester) async {
    await openGallery(tester, 80, 41);
    final pager = tester
        .widget<ExtendedImageGesturePageView>(
          find.byType(ExtendedImageGesturePageView),
        )
        .controller;
    final counter = find.text('42 / 80');
    final center = tester.getCenter(counter);
    final pixels = pager.offset;
    await tester.tapAt(center);
    await tester.pump();
    expect(grid, findsOneWidget, reason: '不等待大图的双击识别超时');
    expect(strip, findsNothing);
    expect(gridCell(41), findsOneWidget);
    expect(gridCell(0), findsNothing);
    expect(gridCell(79), findsNothing);
    final list = find.descendant(of: grid, matching: find.byType(GridView));
    int columns() =>
        (tester.widget<GridView>(list).gridDelegate
                as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount;
    expect(columns(), 4);
    expect(tester.getSize(grid), const Size(368, 480));
    final element = tester.element(list);
    final clip = find.ancestor(
      of: grid,
      matching: find.byWidgetPredicate(
        (widget) => widget is ClipRSuperellipse && widget.clipper != null,
      ),
    );
    Rect visibleBounds() => tester
        .widget<ClipRSuperellipse>(clip)
        .clipper!
        .getClip(tester.getSize(grid))
        .outerRect;
    final tile = find.descendant(
      of: gridCell(41),
      matching: find.byType(Image),
    );
    final image = tester.widget<Image>(tile);
    var bounds = visibleBounds();
    var leading = tester.getRect(gridCell(32));
    final lower = tester.getRect(gridCell(48));
    for (var frame = 0; frame < 6; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(tester.getCenter(counter), center);
      expect(pager.offset, pixels);
      expect(tester.widget<Image>(tile), same(image), reason: '展开不重建缩略图');
      final nextBounds = visibleBounds();
      expect(nextBounds.height, greaterThan(bounds.height));
      expect(nextBounds.center.dx, closeTo(bounds.center.dx, 0.01));
      bounds = nextBounds;
      final next = tester.getRect(gridCell(32));
      expect(next.left, lessThan(leading.left));
      expect(next.width, greaterThan(leading.width));
      expect(tester.getRect(gridCell(48)), lower, reason: '下方各行延后展开');
      leading = next;
    }
    final opening = controlsOpacity(tester, grid);
    expect(opening, inExclusiveRange(0, 1));
    await tester.tapAt(center);
    await tester.pump();
    expect(controlsOpacity(tester, grid), closeTo(opening, 0.001));
    expect(tester.getRect(gridCell(32)), leading);
    expect(visibleBounds(), bounds);
    await tester.pump(const Duration(milliseconds: 32));
    final closing = controlsOpacity(tester, grid);
    final closingRect = tester.getRect(gridCell(32));
    expect(closing, inExclusiveRange(0, opening));
    expect(closingRect.left, greaterThan(leading.left));
    expect(visibleBounds().height, lessThan(bounds.height));
    await tester.tapAt(center);
    await tester.pump();
    expect(controlsOpacity(tester, grid), closeTo(closing, 0.001));
    expect(tester.getRect(gridCell(32)), closingRect);
    await tester.pumpAndSettle();
    expect(tester.element(list), same(element));
    expect(controlsOpacity(tester, grid), 1);
    expect(tester.widget<Semantics>(gridCell(41)).properties.selected, isTrue);
    expect(
      tester.getCenter(gridCell(41)).dy,
      closeTo(tester.getCenter(grid).dy, 0.01),
    );
    expect(pager.offset, pixels);
    expect(systemUiCalls, isEmpty);
    tester.view.physicalSize = const Size(800, 400);
    tester.view.padding = const FakeViewPadding(left: 52, right: 40);
    tester.view.viewPadding = const FakeViewPadding(left: 52, right: 40);
    await tester.pumpAndSettle();
    expect(columns(), greaterThan(4));
    expect(
      tester.getCenter(grid).dx,
      closeTo(tester.getCenter(counter).dx, 0.01),
    );
    expect(
      tester.getCenter(gridCell(41)).dy,
      closeTo(tester.getCenter(grid).dy, 0.01),
    );
    await tester.tapAt(tester.getCenter(counter));
    await tester.pumpAndSettle();
    expect(grid, findsNothing);
    expect(systemUiCalls, isEmpty);
  });

  testWidgets('网格可以独立纵滚到末行，点选直达并收起，再次展开仍能看到当前图片', (tester) async {
    await openGallery(tester, 40, 1);
    final pager = tester
        .widget<ExtendedImageGesturePageView>(
          find.byType(ExtendedImageGesturePageView),
        )
        .controller;
    await tester.tapAt(tester.getCenter(find.text('2 / 40')));
    await tester.pumpAndSettle();
    expect(gridCell(39), findsNothing);
    await tester.drag(grid, const Offset(0, -560));
    await tester.pumpAndSettle();
    expect(gridCell(39).hitTestable(), findsOneWidget);
    expect(pager.page, 1);
    await tester.tap(gridCell(39));
    await tester.pump();
    expect(pager.page, 39);
    expect(gridCell(39).hitTestable(), findsNothing);
    await tester.pumpAndSettle();
    expect(grid, findsNothing);
    expect(find.text('photo-39.png'), findsOneWidget);
    await tester.tapAt(tester.getCenter(find.text('40 / 40')));
    await tester.pumpAndSettle();
    expect(gridCell(39).hitTestable(), findsOneWidget);
    expect(tester.widget<Semantics>(gridCell(39)).properties.selected, isTrue);
    await tester.tap(gridCell(39));
    await tester.pumpAndSettle();
    expect(grid, findsNothing);
    expect(pager.page, 39);
    expect(systemUiCalls, isEmpty);
  });

  testWidgets('长按松开保留缩略图，横滚不翻大图，点选直接跳转并可连续切图', (tester) async {
    await openGallery(tester, 12, 1);
    final press = await tester.startGesture(
      tester.getCenter(find.text('2 / 12')),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(strip, findsOneWidget);
    await press.up();
    await tester.pumpAndSettle();
    expect(thumbnail(11).hitTestable(), findsNothing);
    await tester.drag(strip, const Offset(-380, 0));
    await tester.pumpAndSettle();
    expect(thumbnail(11).hitTestable(), findsOneWidget);
    expect(find.text('photo-1.png'), findsOneWidget);
    final pager = tester
        .widget<ExtendedImageGesturePageView>(
          find.byType(ExtendedImageGesturePageView),
        )
        .controller;
    await tester.tap(thumbnail(11));
    await tester.pump();
    expect(pager.page, 11);
    expect(find.text('12 / 12'), findsOneWidget);
    expect(find.text('photo-11.png'), findsOneWidget);
    await tester.tap(thumbnail(7));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    expect(find.text('8 / 12'), findsOneWidget);
    // 自动居中尚未结束时，再点另一张也只需一次。
    await tester.tapAt(tester.getCenter(thumbnail(6)));
    await tester.pumpAndSettle();
    expect(find.text('7 / 12'), findsOneWidget);
    expect(tester.widget<Semantics>(thumbnail(6)).properties.selected, isTrue);
    expect(tester.widget<Semantics>(thumbnail(7)).properties.selected, isFalse);
    expect(tester.getCenter(thumbnail(6)).dx, closeTo(200, 0.01));
    expect(systemUiCalls, isEmpty);
    await toggleControls(tester);
    expect(strip, findsNothing);
    await toggleControls(tester);
    expect(strip, findsNothing);
    expect(find.text('7 / 12'), findsOneWidget);
  });

  testWidgets('减弱动态效果时立即展开，长按横移能选图，纵拖页码仍能关闭查看器', (tester) async {
    tester.platformDispatcher.accessibilityFeaturesTestValue =
        const FakeAccessibilityFeatures(reduceMotion: true);
    addTearDown(tester.platformDispatcher.clearAccessibilityFeaturesTestValue);
    await openGallery(tester, 10, 1);
    final counter = tester.getCenter(find.text('2 / 10'));
    await tester.tapAt(counter);
    await tester.pump();
    expect(controlsOpacity(tester, grid), 1);
    final press = await tester.startGesture(counter);
    await tester.pump(const Duration(milliseconds: 600));
    expect(grid, findsNothing);
    expect(controlsOpacity(tester, strip), 1);
    await press.moveBy(const Offset(155, 0));
    await tester.pump();
    expect(find.text('10 / 10'), findsOneWidget);
    expect(find.text('photo-1.png'), findsOneWidget);
    await press.up();
    await tester.pumpAndSettle();
    expect(strip, findsNothing);
    expect(find.text('photo-9.png'), findsOneWidget);
    await tester.flingFrom(counter, const Offset(0, 320), 1200);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(systemUiCalls, isEmpty);
  });

  testWidgets('长按后滑入缩略图按实际位置预览，取消保留原图，松手才换页', (tester) async {
    await openGallery(tester, 4, 0);
    final counter = tester.getCenter(find.text('1 / 4'));
    for (final cancel in [true, false]) {
      final press = await tester.startGesture(counter);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      await press.moveTo(tester.getCenter(thumbnail(2)));
      await tester.pump();
      expect(find.text('3 / 4'), findsOneWidget);
      expect(find.text('photo-0.png'), findsOneWidget);
      if (cancel) {
        await press.cancel();
      } else {
        await press.up();
      }
      await tester.pumpAndSettle();
      expect(strip, findsNothing);
      expect(find.text(cancel ? '1 / 4' : '3 / 4'), findsOneWidget);
      expect(find.text(cancel ? 'photo-0.png' : 'photo-2.png'), findsOneWidget);
    }
    expect(systemUiCalls, isEmpty);
  });

  testWidgets('从第二张横拖页码仅预览缩略图，松手直达目标页，反向可回到首张', (tester) async {
    final urls = List.generate(7, (i) => 'https://example.test/scrub-$i.png');
    await openViewer(
      tester,
      open: (context) async {
        await cacheGallery(tester, context, urls);
        if (!context.mounted) return;
        ImageViewerPage.open(
          context,
          urls[1],
          initialIndex: 1,
          galleryImages: urls,
          filenames: List.generate(urls.length, (i) => 'photo-$i.png'),
        );
      },
    );
    expect(strip, findsNothing);
    final cancelled = await tester.startGesture(
      tester.getCenter(find.text('2 / 7')),
    );
    await cancelled.moveBy(const Offset(100, 0));
    await tester.pump();
    expect(strip, findsOneWidget);
    await cancelled.cancel();
    await tester.pumpAndSettle();
    expect(strip, findsNothing);
    expect(find.text('2 / 7'), findsOneWidget);
    final drag = await tester.startGesture(
      tester.getCenter(find.text('2 / 7')),
    );
    await drag.moveBy(const Offset(50, 0));
    await tester.pump();
    await drag.moveBy(const Offset(105, 0));
    await tester.pump();
    expect(strip, findsOneWidget);
    expect(find.text('7 / 7'), findsOneWidget);
    expect(find.text('photo-1.png'), findsOneWidget);
    await drag.up();
    await tester.pumpAndSettle();
    expect(strip, findsNothing);
    expect(find.text('photo-6.png'), findsOneWidget);
    await tester.dragFrom(
      tester.getCenter(find.text('7 / 7')),
      const Offset(-160, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('1 / 7'), findsOneWidget);
    expect(find.text('photo-0.png'), findsOneWidget);
    expect(systemUiCalls, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('短相册网格按内容收窄，文件名点按可穿透，拖动时与按钮一起淡出', (tester) async {
    const urls = [
      'https://example.test/first.png',
      'https://example.test/second.png',
    ];
    const filename = 'first.png';
    await openViewer(
      tester,
      homeBody: const Center(
        child: HeroImage(
          heroTag: 'first',
          child: SizedBox.square(dimension: 64),
        ),
      ),
      open: (context) async {
        await cacheGallery(tester, context, urls);
        if (!context.mounted) return;
        ImageViewerPage.open(
          context,
          urls.first,
          heroTag: 'first',
          galleryImages: urls,
          filenames: const [filename, 'second.png'],
          enableShare: true,
        );
      },
    );

    final counter = find.text('1 / 2');
    final caption = find.text(filename);
    final close = findAppIcon(AppIcons.close);
    final save = findAppIcon(AppIcons.download);
    final slide = tester.state<ExtendedImageSlidePageState>(
      find.byType(ExtendedImageSlidePage),
    );
    final image = tester
        .widgetList<GestureImageView>(find.byType(GestureImageView))
        .first;
    slide.slide(const Offset(0, 80), controller: image.controller);
    await tester.pump();
    for (final control in [counter, caption, close, save]) {
      expect(controlsOpacity(tester, control), closeTo(0.8, 0.001));
    }
    slide.endSlide(ScaleEndDetails());
    await tester.pumpAndSettle();
    await toggleControls(tester, at: tester.getCenter(counter));
    expect(tester.getSize(grid), const Size(189, 99.5));
    expect(tester.getCenter(grid).dx, tester.getCenter(counter).dx);
    expect(controlsOpacity(tester, close), 1);
    expect(systemUiCalls, isEmpty);
    await tester.tapAt(tester.getCenter(counter));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(controlsOpacity(tester, grid), inExclusiveRange(0, 1));
    await tester.tapAt(tester.getCenter(counter));
    await tester.pumpAndSettle();
    await toggleControls(tester);
    expect(grid, findsNothing);
    expect(controlsOpacity(tester, close), 0);
    slide.slide(const Offset(0, 60), controller: image.controller);
    slide.endSlide(ScaleEndDetails());
    await tester.pumpAndSettle();
    expect(controlsOpacity(tester, close), 0);
    await toggleControls(tester);
    await toggleControls(tester, at: tester.getCenter(caption));
    expect(controlsOpacity(tester, close), 0);
    expect(systemUiCalls.last.arguments, 'SystemUiMode.immersiveSticky');
    await toggleControls(tester);
    // 只有首图有配对缩略图。翻到普通页再翻回，工具栏始终只有一份且仍可操作。
    await tester.tapAt(tester.getCenter(counter));
    await tester.pumpAndSettle();
    await tester.flingFrom(const Offset(320, 400), const Offset(-280, 0), 1000);
    await tester.pumpAndSettle();
    expect(find.text('2 / 2'), findsOneWidget);
    expect(gridCell(1).hitTestable(), findsOneWidget);
    expect(find.text('second.png'), findsOneWidget);
    expect(close, findsOneWidget);
    await tester.flingFrom(const Offset(80, 400), const Offset(280, 0), 1000);
    await tester.pumpAndSettle();
    expect(counter, findsOneWidget);
    expect(gridCell(0).hitTestable(), findsOneWidget);
    expect(close, findsOneWidget);
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
  });

  testWidgets('直接打开第二张或滑到末张，显隐工具栏的每一帧都保持图片水平位置', (tester) async {
    const urls = [
      'https://example.test/gallery-a.png',
      'https://example.test/gallery-b.png',
      'https://example.test/gallery-c.png',
    ];
    const tags = ['a', 'b', 'c'];
    await openViewer(
      tester,
      homeBody: const Center(
        child: HeroImage(heroTag: 'b', child: SizedBox.square(dimension: 64)),
      ),
      open: (context) async {
        await cacheGallery(tester, context, urls);
        if (context.mounted) {
          ImageViewerPage.open(
            context,
            urls[1],
            initialIndex: 1,
            galleryImages: urls,
            heroTag: tags[1],
            heroTags: tags,
          );
        }
      },
    );
    final pager = tester
        .widget<ExtendedImageGesturePageView>(
          find.byType(ExtendedImageGesturePageView),
        )
        .controller;
    final close = findAppIcon(AppIcons.close);
    for (final index in [1, 2]) {
      if (index == 2) {
        await tester.flingFrom(
          const Offset(320, 400),
          const Offset(-280, 0),
          1000,
        );
        await tester.pumpAndSettle();
      }
      final image = find.descendant(
        of: find.byType(ImageViewerPage),
        matching: find.byWidgetPredicate(
          (widget) => widget is Hero && widget.tag == tags[index],
        ),
      );
      expect(find.text('${index + 1} / 3'), findsOneWidget);
      final pixels = pager.position.pixels;
      void expectAligned() {
        expect(
          tester.getTopLeft(image).dx,
          closeTo(0, 0.01),
          reason: '第 ${index + 1} 张，滚动偏移 ${pager.position.pixels}（原为 $pixels）',
        );
        expect(pager.position.pixels, closeTo(pixels, 0.01));
        expect(pager.page, closeTo(index, 0.0001));
      }

      expectAligned();

      for (final hidden in [true, false]) {
        await tester.tapAt(const Offset(200, 400));
        await tester.pump(const Duration(milliseconds: 310));
        expectAligned();
        expect(
          systemUiCalls.last.arguments,
          hidden ? 'SystemUiMode.immersiveSticky' : 'SystemUiMode.edgeToEdge',
        );
        // 原生系统栏异步改变安全区，覆盖通知到达时的第一帧与随后的动画帧。
        final padding = hidden
            ? FakeViewPadding.zero
            : const FakeViewPadding(top: 24, bottom: 34);
        tester.view.padding = padding;
        tester.view.viewPadding = padding;
        await tester.pump();
        expectAligned();
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expectAligned();
        }
        expect(controlsOpacity(tester, close), hidden ? 0 : 1);
      }
    }
    await tester.tap(close);
    await tester.pumpAndSettle();
  });

  testWidgets('横屏工具栏避开两侧安全区，关闭按钮边缘可以点按', (tester) async {
    await openViewer(tester);
    tester.view.physicalSize = const Size(800, 400);
    tester.view.padding = const FakeViewPadding(left: 52, right: 40);
    tester.view.viewPadding = const FakeViewPadding(left: 52, right: 40);
    await tester.pumpAndSettle();
    final close = findAppIconButton(AppIcons.close);
    final save = findAppIconButton(AppIcons.download);
    final closeRect = tester.getRect(close);
    expect(closeRect.width, greaterThanOrEqualTo(48));
    expect(closeRect.height, greaterThanOrEqualTo(48));
    expect(closeRect.right, lessThanOrEqualTo(800 - 40));
    expect(tester.getRect(save).left, greaterThanOrEqualTo(52));
    await tester.tapAt(Offset(closeRect.left + 1, closeRect.center.dy));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
  });

  testWidgets('普通查看后返回，不重新切换系统栏模式', (tester) async {
    await openViewer(tester);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();

    expect(find.byType(ImageViewerPage), findsNothing);
    expect(systemUiCalls, isEmpty);
  });

  testWidgets('沉浸状态退出在退场起点恢复，销毁时不重复恢复', (tester) async {
    await openViewer(tester);
    await toggleControls(tester);
    expect(systemUiCalls.single.arguments, 'SystemUiMode.immersiveSticky');

    navigator.currentState!.pop();
    await tester.pump();
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expectSingleRestore();

    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expectSingleRestore();
  });

  testWidgets('手动显示系统栏后关闭，不再次恢复', (tester) async {
    await openViewer(tester);
    await toggleControls(tester);
    await toggleControls(tester);
    expectSingleRestore();

    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expectSingleRestore();
  });

  testWidgets('移动端状态栏保护渐隐随系统栏显隐和下拉淡出，不影响点击穿透', (tester) async {
    await openViewer(tester);
    final scrim = find.byKey(const Key('image_viewer_status_bar_scrim'));
    expect(scrim, findsOneWidget);

    final rect = tester.getRect(scrim);
    expect(rect.top, 0);
    expect(rect.height, closeTo(24 + 32, 0.01));
    expect(controlsOpacity(tester, scrim), 1);

    // 下拉关闭过程中随页面透明度同步淡出。
    final slide = tester.state<ExtendedImageSlidePageState>(
      find.byType(ExtendedImageSlidePage),
    );
    final image = tester.widget<GestureImageView>(
      find.byType(GestureImageView),
    );
    slide.slide(const Offset(0, 80), controller: image.controller);
    await tester.pump();
    expect(controlsOpacity(tester, scrim), closeTo(1 - 80 / 800, 0.001));
    slide.endSlide(ScaleEndDetails());
    await tester.pumpAndSettle();
    expect(controlsOpacity(tester, scrim), 1);

    // 点击渐隐区内部应正常穿透触发沉浸隐藏，渐隐层同步淡出。
    await toggleControls(tester, at: const Offset(200, 18));
    expect(controlsOpacity(tester, scrim), 0);
    expect(systemUiCalls.last.arguments, 'SystemUiMode.immersiveSticky');

    // 再次单击恢复显示系统栏与状态栏保护渐隐。
    await toggleControls(tester);
    expect(controlsOpacity(tester, scrim), 1);
  });

  testWidgets('退场黑底淡出与下拉露底页时提前撤掉查看器浅色状态栏覆盖，取消下拉后恢复', (
    tester,
  ) async {
    await openViewer(tester);

    bool hasViewerLightStatusBar() => tester
        .widgetList<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.descendant(
            of: find.byType(ImageViewerPage),
            matching: find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
          ),
        )
        .any((r) => r.value.statusBarIconBrightness == Brightness.light);

    expect(hasViewerLightStatusBar(), isTrue);

    // 1. 下拉超过半透明阈值后撤掉状态栏覆盖，反向甩回取消下拉后恢复。
    final slide = tester.state<ExtendedImageSlidePageState>(
      find.byType(ExtendedImageSlidePage),
    );
    final image = tester.widget<GestureImageView>(
      find.byType(GestureImageView),
    );
    slide.slide(const Offset(0, 460), controller: image.controller);
    await tester.pump();
    expect(hasViewerLightStatusBar(), isFalse);

    // 反向甩回（惯性投影回落阈值内），触发回弹取消关闭而非 pop。
    slide.endSlide(
      ScaleEndDetails(velocity: const Velocity(pixelsPerSecond: Offset(0, -2600))),
    );
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(hasViewerLightStatusBar(), isTrue);

    // 2. pop 退场进行到黑底淡出阶段时，提前让渡状态栏样式给底页。
    navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 90));
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(hasViewerLightStatusBar(), isFalse);

    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
  });
}
