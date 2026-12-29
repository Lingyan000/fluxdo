import 'dart:async';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/providers/image_ocr_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/ocr/ocr_model_store.dart';
import 'package:fluxdo/utils/hero_visibility_controller.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/hero_image.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

class _NotReadyModelStore extends Fake implements OcrModelStore {
  @override
  Future<bool> isReady() async => false;
}

class _PendingImageProvider extends ImageProvider<_PendingImageProvider> {
  const _PendingImageProvider();

  @override
  Future<_PendingImageProvider> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture<_PendingImageProvider>(this);

  @override
  ImageStreamCompleter loadImage(
    _PendingImageProvider key,
    ImageDecoderCallback decode,
  ) => OneFrameImageStreamCompleter(Completer<ImageInfo>().future);
}

Future<void> _decodeVisible(WidgetTester tester) async {
  for (var attempt = 0; attempt < 50; attempt++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (find.byType(GestureImageView).evaluate().isNotEmpty) break;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
  }
  final views = tester.widgetList<GestureImageView>(find.byType(GestureImageView));
  expect(views, isNotEmpty);
  await tester.runAsync(() async {
    for (final view in views) {
      await precacheImage(view.image!, tester.element(find.byType(ImageViewerPage)))
          .timeout(const Duration(seconds: 5));
    }
  });
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('桌面端三分区布局：无下拉关闭、放大后工具栏与关闭常驻、支持旋转/1:1/适配宽度与点暗幕关闭', (
    tester,
  ) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 700);
    addTearDown(tester.view.reset);

    // 生成一张 200x400 的竖图（在 1000x~600 画布中左右有大片空白暗幕，且 1:1 / 适配宽度均有明确缩放效果）
    final png = Uint8List.fromList(
      img.encodePng(img.Image(width: 200, height: 400)),
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    late BuildContext hostContext;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          ocrModelStoreProvider.overrideWithValue(_NotReadyModelStore()),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: Builder(
              builder: (context) {
                hostContext = context;
                return FluxScaffold(
                  body: Center(
                    child: FluxButton(
                      variant: FluxButtonVariant.plain,
                      onPressed: () => ImageViewerPage.openBytes(context, png),
                      child: const Text('打开'),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await precacheImage(MemoryImage(png), hostContext);
    });

    await tester.tap(find.text('打开'));
    await _decodeVisible(tester);

    expect(find.byType(ImageViewerPage), findsOneWidget);
    // 桌面端不使用下滑关闭容器
    expect(find.byType(ExtendedImageSlidePage), findsNothing);
    // 顶部显示图片像素尺寸，底部有直接复制/旋转/1:1/适配宽度按钮
    expect(find.text('200 × 400'), findsOneWidget);
    expect(findAppIcon(AppIcons.copy), findsOneWidget);
    expect(findAppIcon(AppIcons.rotateRight), findsOneWidget);
    expect(findAppIcon(AppIcons.rotateLeft), findsOneWidget);
    expect(find.text('1:1'), findsOneWidget);
    expect(findAppIcon(AppIcons.fitWidth), findsOneWidget);

    // 放大到 150%：工具栏和关闭按钮依然保持可见
    await tester.tap(findAppIcon(AppIcons.add));
    await tester.pumpAndSettle();
    expect(find.text('150%'), findsOneWidget);
    expect(findAppIcon(AppIcons.close), findsOneWidget);
    expect(findAppIcon(AppIcons.copy), findsOneWidget);

    // 点击百分比复原 100%
    await tester.tap(find.text('150%'));
    await tester.pumpAndSettle();
    expect(find.text('100%'), findsOneWidget);

    // 顺时针旋转 90°
    await tester.tap(findAppIcon(AppIcons.rotateRight));
    await tester.pumpAndSettle();
    final rotated = tester.widget<RotatedBox>(find.byType(RotatedBox));
    expect(rotated.quarterTurns, 1);

    // 逆时针转回 0°
    await tester.tap(findAppIcon(AppIcons.rotateLeft));
    await tester.pumpAndSettle();
    expect(tester.widget<RotatedBox>(find.byType(RotatedBox)).quarterTurns, 0);

    // 点击图片正中央不应关闭查看器
    await tester.tapAt(const Offset(500, 350));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);

    // 点击图片左侧空白暗幕应关闭查看器
    await tester.tapAt(const Offset(60, 350));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面端多图画廊展示底部缩略图条并支持直接点击切图', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 700);
    addTearDown(tester.view.reset);

    final urls = [
      'https://example.test/desktop-1.png',
      'https://example.test/desktop-2.png',
      'https://example.test/desktop-3.png',
    ];
    final png = Uint8List.fromList(
      img.encodePng(img.Image(width: 120, height: 90)),
    );
    final dir = Directory.systemTemp.createTempSync('fluxdo-desktop-viewer-');
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathChannel,
      (_) async => dir.path,
    );
    await tester.runAsync(() async {
      await BlobImageCache.configureForTesting(root: dir);
      for (final u in urls) {
        await BlobImageCache.write(BlobImageCache.originalBucket, u, png);
        await BlobImageCache.write(BlobImageCache.contentBucket, u, png);
      }
    });
    addTearDown(() async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathChannel,
        null,
      );
      await BlobImageCache.configureForTesting();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    late BuildContext hostContext;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          ocrModelStoreProvider.overrideWithValue(_NotReadyModelStore()),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: Builder(
              builder: (context) {
                hostContext = context;
                return FluxScaffold(
                  body: Center(
                    child: FluxButton(
                      variant: FluxButtonVariant.plain,
                      onPressed: () => ImageViewerPage.open(
                        context,
                        urls.first,
                        galleryImages: urls,
                        filenames: const ['photo-1.png', 'photo-2.png', 'photo-3.png'],
                        initialIndex: 0,
                      ),
                      child: const Text('打开画廊'),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      for (final u in urls) {
        await precacheImage(
          ResizeImage(
            discourseImageProvider(u, bucket: BlobImageCache.originalBucket),
            width: 3000,
            height: 3000,
            policy: ResizeImagePolicy.fit,
          ),
          hostContext,
        );
        await precacheImage(
          discourseImageProvider(u, bucket: BlobImageCache.contentBucket),
          hostContext,
        );
      }
    });

    await tester.tap(find.text('打开画廊'));
    await _decodeVisible(tester);

    expect(find.text('1 / 3'), findsOneWidget);
    // 顶部有文件名时，关闭按钮仍紧贴顶栏最右侧（不被 Flexible + Spacer 挤到中间偏右）
    final closeRect = tester.getRect(findAppIconButton(AppIcons.close));
    expect(closeRect.right, closeTo(1000 - 12, 1));
    // 底部 3 张缩略图全部渲染
    final thumbImages = find.descendant(
      of: find.byType(ImageViewerPage),
      matching: find.byType(Image),
    );
    expect(thumbImages, findsNWidgets(3));

    // 左右切换按钮位于底部缩略图条两侧，不悬浮遮挡中间画布
    final canvasRect = tester.getRect(
      find
          .descendant(
            of: find.byType(ImageViewerPage),
            matching: find.byType(ClipRect),
          )
          .first,
    );
    final prevBtn = findAppIconButton(AppIcons.chevronLeft);
    final nextBtn = findAppIconButton(AppIcons.chevronRight);
    expect(prevBtn, findsOneWidget);
    expect(nextBtn, findsOneWidget);
    expect(tester.getRect(prevBtn).top, greaterThanOrEqualTo(canvasRect.bottom));
    expect(tester.getRect(nextBtn).top, greaterThanOrEqualTo(canvasRect.bottom));

    // 通过底部下一张/上一张按钮切换图片
    await tester.tap(nextBtn);
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);
    await tester.tap(prevBtn);
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);

    // 点击第 3 张缩略图直接跳到 3 / 3
    await tester.tap(thumbImages.at(2));
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面端宽图上下暗幕单击立即关闭（不因顶栏偏移误判，也不受双击竞争与拖拽干扰）', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 700);
    addTearDown(tester.view.reset);

    // 宽图 800x200：在 1000x~604 画布中居中渲染高度 250px，上下各有 ~177px 空白暗幕
    final png = Uint8List.fromList(
      img.encodePng(img.Image(width: 800, height: 200)),
    );
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    late BuildContext hostContext;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          ocrModelStoreProvider.overrideWithValue(_NotReadyModelStore()),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: Builder(
              builder: (context) {
                hostContext = context;
                return FluxScaffold(
                  body: Center(
                    child: FluxButton(
                      variant: FluxButtonVariant.plain,
                      onPressed: () => ImageViewerPage.openBytes(context, png),
                      child: const Text('打开宽图'),
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await precacheImage(MemoryImage(png), hostContext);
    });

    await tester.tap(find.text('打开宽图'));
    await _decodeVisible(tester);
    expect(find.byType(ImageViewerPage), findsOneWidget);

    // 在下方暗幕拖拽（模拟滑动切图手势），不应误关
    await tester.dragFrom(const Offset(500, 560), const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);

    // 在紧贴图片底部的下方暗幕单击（原 48px 顶栏坐标偏移 bug 覆盖的区域）：
    // 抬手瞬间即触发 pop，无需等待 300ms 双击超时
    final canvasRect = tester.getRect(
      find
          .descendant(
            of: find.byType(ImageViewerPage),
            matching: find.byType(ClipRect),
          )
          .first,
    );
    final imageBottomY = canvasRect.center.dy + 125; // 1000 * (200/800) / 2
    await tester.tapAt(Offset(500, imageBottomY + 20));
    await tester.pump(const Duration(milliseconds: 50));
    // 仅 50ms（远小于 300ms 双击超时）路由就已开始退场
    expect(Navigator.of(hostContext).canPop(), isFalse);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('GestureImageView 有缩略图占位时延迟显露进度环，避免本地解码瞬间闪黑圈', (
    tester,
  ) async {
    final png = Uint8List.fromList(
      img.encodePng(img.Image(width: 40, height: 40)),
    );
    final controller = ImageGestureController(config: GestureConfig());
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: GestureImageView(
            image: const _PendingImageProvider(),
            placeholder: MemoryImage(png),
            controller: controller,
            progressDelay: const Duration(milliseconds: 220),
            progressBuilder: (_, _) =>
                const SizedBox(key: Key('delayed-progress')),
          ),
        ),
      ),
    );

    // 打开初期（< 220ms）不闪出进度环
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byKey(const Key('delayed-progress')), findsNothing);

    // 超过 220ms 仍未加载完成时再平滑显露进度环
    await tester.pump(const Duration(milliseconds: 150));
    expect(find.byKey(const Key('delayed-progress')), findsOneWidget);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击打开图片首帧 Hero 未起飞前源图保持可见，不出现一帧黑洞闪烁', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1000, 700);
    addTearDown(tester.view.reset);

    const url = 'https://example.test/hero-no-flash.png';
    const heroTag = 'hero-no-flash-tag';
    final png = Uint8List.fromList(
      img.encodePng(img.Image(width: 240, height: 120)),
    );
    final dir = Directory.systemTemp.createTempSync('fluxdo-hero-no-flash-');
    const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathChannel,
      (_) async => dir.path,
    );
    await tester.runAsync(() async {
      await BlobImageCache.configureForTesting(root: dir);
      await BlobImageCache.write(BlobImageCache.originalBucket, url, png);
      await BlobImageCache.write(BlobImageCache.contentBucket, url, png);
    });
    addTearDown(() async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        pathChannel,
        null,
      );
      await BlobImageCache.configureForTesting();
      if (dir.existsSync()) dir.deleteSync(recursive: true);
    });

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    final showSource = ValueNotifier(false);
    addTearDown(showSource.dispose);
    late BuildContext hostContext;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          ocrModelStoreProvider.overrideWithValue(_NotReadyModelStore()),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: Builder(
              builder: (context) {
                hostContext = context;
                // 订阅 ModalRoute，模拟真实帖子页在 push 首帧因 isCurrent 变化触发重建
                ModalRoute.of(context);
                return FluxScaffold(
                  body: Center(
                    child: ValueListenableBuilder<bool>(
                      valueListenable: showSource,
                      builder: (context, ready, _) {
                        if (!ready) return const SizedBox.shrink();
                        return SizedBox(
                          width: 240,
                          height: 120,
                          child: HeroImage(
                            heroTag: heroTag,
                            onTap: () => ImageViewerPage.open(
                              context,
                              url,
                              heroTag: heroTag,
                              thumbnailUrl: url,
                            ),
                            child: Image(
                              image: discourseImageProvider(
                                url,
                                bucket: BlobImageCache.contentBucket,
                              ),
                              fit: BoxFit.contain,
                            ),
                          ),
                        );
                      },
                    ),
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.runAsync(() async {
      await precacheImage(
        ResizeImage(
          discourseImageProvider(url, bucket: BlobImageCache.originalBucket),
          width: 3000,
          height: 3000,
          policy: ResizeImagePolicy.fit,
        ),
        hostContext,
      );
      await precacheImage(
        discourseImageProvider(url, bucket: BlobImageCache.contentBucket),
        hostContext,
      );
    });
    showSource.value = true;
    await tester.pump();

    await tester.tap(find.byType(HeroImage));
    // 首帧（HeroController 尚未在 post-frame 挂出飞行体之前）：源图 Opacity 必须仍为 1.0
    await tester.pump();
    final frame0Opacity = tester.widget<Opacity>(
      find.descendant(
        of: find.byType(HeroImage),
        matching: find.byType(Opacity),
      ),
    );
    expect(
      frame0Opacity.opacity,
      1.0,
      reason: 'push 首帧飞行体尚未挂出，源图不能提前变透明闪出黑洞',
    );

    // 下一帧起飞后，源端才标记隐藏并交由飞行体接管
    await tester.pump(const Duration(milliseconds: 16));
    expect(HeroVisibilityController.instance.hiddenHeroTag, heroTag);

    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
