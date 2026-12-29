import 'dart:io';
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/theme/app_background.dart';
import 'package:fluxdo/widgets/common/app_background_layer.dart';
import 'package:fluxdo/widgets/common/fading_edge_scroll_view.dart';

int _countLayers<T extends Layer>(Layer? root) {
  if (root == null) return 0;
  var count = root is T ? 1 : 0;
  if (root is ContainerLayer) {
    for (var child = root.firstChild; child != null; child = child.nextSibling) {
      count += _countLayers<T>(child);
    }
  }
  return count;
}

Future<Color> _samplePixel(
  WidgetTester tester,
  GlobalKey boundaryKey,
  Offset point,
) async {
  late Color color;
  await tester.runAsync(() async {
    final boundary =
        boundaryKey.currentContext!.findRenderObject()!
            as RenderRepaintBoundary;
    final image = await boundary.toImage();
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      final offset = (point.dy.toInt() * image.width + point.dx.toInt()) * 4;
      color = Color.fromARGB(
        data.getUint8(offset + 3),
        data.getUint8(offset),
        data.getUint8(offset + 1),
        data.getUint8(offset + 2),
      );
    } finally {
      image.dispose();
    }
  });
  return color;
}

Future<String> _createTestPng(
  WidgetTester tester,
  Directory dir,
  String fileName,
  Color color,
) async {
  final path = '${dir.path}/$fileName';
  await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawRect(
      const Rect.fromLTWH(0, 0, 32, 32),
      Paint()..color = color,
    );
    final picture = recorder.endRecording();
    final image = await picture.toImage(32, 32);
    picture.dispose();
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      File(path).writeAsBytesSync(byteData!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
  return path;
}

Future<String> _createLandmarkStripesPng(
  WidgetTester tester,
  Directory dir,
  String fileName,
) async {
  final path = '${dir.path}/$fileName';
  await tester.runAsync(() async {
    // 300×100 三色竖条地标图：左红 / 中绿 / 右蓝。
    // 竖屏 300×600 cover 取景仅见中绿，横向 300×100 卡片 cover 取景可见完整左红中绿右蓝。
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas
      ..drawRect(
        const Rect.fromLTWH(0, 0, 100, 100),
        Paint()..color = const Color(0xFFFF0000),
      )
      ..drawRect(
        const Rect.fromLTWH(100, 0, 100, 100),
        Paint()..color = const Color(0xFF00FF00),
      )
      ..drawRect(
        const Rect.fromLTWH(200, 0, 100, 100),
        Paint()..color = const Color(0xFF0000FF),
      );
    final picture = recorder.endRecording();
    final image = await picture.toImage(300, 100);
    picture.dispose();
    try {
      final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
      File(path).writeAsBytesSync(byteData!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
  return path;
}

/// 最小有效 GIF89a 两帧循环动图（1×1，帧 1 纯红 / 帧 2 纯蓝，每帧延迟 100ms）。
const List<int> _twoFrameRedBlueGifBytes = <int>[
  // Header: GIF89a
  0x47, 0x49, 0x46, 0x38, 0x39, 0x61,
  // Logical Screen Descriptor: 1x1, GCT flag=1, colorRes=7, GCT size=0 (2 colors)
  0x01, 0x00, 0x01, 0x00, 0xF0, 0x00, 0x00,
  // Global Color Table: index 0 = #FF0000, index 1 = #0000FF
  0xFF, 0x00, 0x00, 0x00, 0x00, 0xFF,
  // NETSCAPE2.0 Application Extension (infinite loop)
  0x21, 0xFF, 0x0B,
  0x4E, 0x45, 0x54, 0x53, 0x43, 0x41, 0x50, 0x45, 0x32, 0x2E, 0x30,
  0x03, 0x01, 0x00, 0x00, 0x00,
  // Frame 1 Graphic Control Extension: delay = 10 (100ms)
  0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
  // Frame 1 Image Descriptor: (0,0) 1x1
  0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  // Frame 1 LZW data: minCodeSize=2, Clear(4), Index(0), EOI(5) -> 0x44, 0x01
  0x02, 0x02, 0x44, 0x01, 0x00,
  // Frame 2 Graphic Control Extension: delay = 10 (100ms)
  0x21, 0xF9, 0x04, 0x04, 0x0A, 0x00, 0x00, 0x00,
  // Frame 2 Image Descriptor: (0,0) 1x1
  0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00,
  // Frame 2 LZW data: minCodeSize=2, Clear(4), Index(1), EOI(5) -> 0x4C, 0x01
  0x02, 0x02, 0x4C, 0x01, 0x00,
  // GIF Trailer
  0x3B,
];

Future<void> _settleBackgroundBake(WidgetTester tester) async {
  // 先在 FakeAsync 中推进超过防抖时长触发烘焙调度，再以短间隔轮询
  // 真实事件循环 + FakeAsync pump 冲刷微任务，避免在 runAsync 内 await
  // 绑定于 FakeAsync Zone 的 Future 造成死锁。
  await tester.pump(const Duration(milliseconds: 150));
  for (var i = 0; i < 100 && AppBackgroundLayer.debugHasPendingBakes; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  await tester.pump();
}

void main() {
  group('P-P0-13: AppBackgroundLayer 与 PageBackdrop 预模糊共享缓存', () {
    setUp(AppBackgroundLayer.debugResetCache);
    tearDown(AppBackgroundLayer.debugResetCache);

    testWidgets('AppBackgroundLayer 仅改变 MediaQuery.viewInsets 不触发重建', (
      tester,
    ) async {
      final dir = Directory.systemTemp.createTempSync('batch5-bg-insets-');
      addTearDown(() => dir.deleteSync(recursive: true));
      final bgPath = await _createTestPng(
        tester,
        dir,
        'bg.png',
        const Color(0xFF3949AB),
      );

      final mqNotifier = ValueNotifier<MediaQueryData>(
        const MediaQueryData(
          size: Size(400, 800),
          devicePixelRatio: 2,
          viewInsets: EdgeInsets.zero,
        ),
      );
      addTearDown(mqNotifier.dispose);

      final bgWidget = AppBackgroundLayer(
        background: AppBackground(imagePath: bgPath, blurSigma: 10),
      );

      await tester.pumpWidget(
        AppWindow(
          home: ValueListenableBuilder<MediaQueryData>(
            valueListenable: mqNotifier,
            builder: (_, data, child) => MediaQuery(data: data, child: child!),
            child: bgWidget,
          ),
        ),
      );
      await _settleBackgroundBake(tester);

      final buildsBefore = AppBackgroundLayer.debugBuildCount;
      for (final bottom in [60.0, 200.0, 320.0, 0.0]) {
        mqNotifier.value = mqNotifier.value.copyWith(
          viewInsets: EdgeInsets.only(bottom: bottom),
        );
        await tester.pump();
      }
      expect(
        AppBackgroundLayer.debugBuildCount,
        buildsBefore,
        reason: '仅改变 viewInsets 不应触发 AppBackgroundLayer 重建',
      );

      // 改变视口尺寸应正常重建
      mqNotifier.value = mqNotifier.value.copyWith(size: const Size(500, 800));
      await tester.pump();
      expect(
        AppBackgroundLayer.debugBuildCount,
        greaterThan(buildsBefore),
        reason: '视口尺寸变化时应正常重建背景层',
      );

      // 卸载以清理防抖定时器与缓存
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      '拖动连续修改 blurSigma 走实时 ImageFiltered；稳定后单次预模糊供全部 PageBackdrop 共享',
      (tester) async {
        tester.view.devicePixelRatio = 2;
        tester.view.physicalSize = const Size(800, 1200);
        addTearDown(tester.view.reset);

        final dir = Directory.systemTemp.createTempSync('batch5-bg-share-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final bgPath = await _createTestPng(
          tester,
          dir,
          'wallpaper.png',
          const Color(0xFF00897B),
        );

        final bgNotifier = ValueNotifier<AppBackground>(
          AppBackground(imagePath: bgPath, blurSigma: 6),
        );
        addTearDown(bgNotifier.dispose);

        await tester.pumpWidget(
          AppWindow(
            home: ValueListenableBuilder<AppBackground>(
              valueListenable: bgNotifier,
              builder: (_, bg, child) => PageBackgroundScope(
                backgroundBuilder: (_) => AppBackgroundLayer(background: bg),
                child: child!,
              ),
              child: const RoutePageBackground(
                child: Column(
                  children: [
                    SizedBox(
                      height: 56,
                      width: double.infinity,
                      child: PageBackdrop(child: SizedBox.expand()),
                    ),
                    SizedBox(
                      height: 44,
                      width: double.infinity,
                      child: PageBackdrop(child: SizedBox.expand()),
                    ),
                    Expanded(child: SizedBox.expand()),
                    SizedBox(
                      height: 64,
                      width: double.infinity,
                      child: PageBackdrop(child: SizedBox.expand()),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );

        // 模拟拖动滑块连续快速改变 blurSigma（每次间隔 40ms < 120ms 防抖）
        for (final sigma in [8.0, 10.0, 12.0, 14.0]) {
          await tester.pump(const Duration(milliseconds: 40));
          bgNotifier.value = AppBackground(imagePath: bgPath, blurSigma: sigma);
          await tester.pump();
          expect(
            AppBackgroundLayer.debugBakeCount,
            0,
            reason: '滑块连续拖动期间不应提前执行离屏烘焙',
          );
          expect(
            find.byType(ImageFiltered),
            findsNWidgets(4),
            reason: '拖动期间 1 个路由背景 + 3 个 PageBackdrop 应走实时 ImageFiltered 保证跟手',
          );
        }

        // 松手后参数稳定超过防抖窗口 -> 仅烘焙 1 次，全部 4 处共享同一张预模糊 ui.Image
        await _settleBackgroundBake(tester);

        expect(
          AppBackgroundLayer.debugBakeCount,
          1,
          reason: '4 个同参数背景层只应触发 1 次离线预模糊烘焙',
        );
        expect(AppBackgroundLayer.debugCacheEntryCount, 1);
        expect(
          find.byType(ImageFiltered),
          findsNothing,
          reason: '静态稳定后应彻底移除全部整页实时 ImageFiltered 模糊层',
        );
        final rawImages = tester
            .widgetList<RawImage>(find.byType(RawImage))
            .toList();
        expect(rawImages, hasLength(4));
        final sharedImage = rawImages.first.image;
        expect(sharedImage, isNotNull);
        expect(sharedImage!.debugDisposed, isFalse);
        for (final raw in rawImages.skip(1)) {
          expect(
            identical(raw.image, sharedImage),
            isTrue,
            reason: 'RoutePageBackground 与所有 PageBackdrop 必须共享同一张 ui.Image',
          );
        }

        // 仅调节遮罩透明度（scrimLight）不应重新触发烘焙，继续复用同一张图
        bgNotifier.value = AppBackground(
          imagePath: bgPath,
          blurSigma: 14.0,
          scrimLight: 0.7,
        );
        await tester.pump(const Duration(milliseconds: 150));
        expect(AppBackgroundLayer.debugBakeCount, 1);
        expect(
          identical(
            tester.widgetList<RawImage>(find.byType(RawImage)).first.image,
            sharedImage,
          ),
          isTrue,
        );

        await tester.pumpWidget(const SizedBox.shrink());
        expect(sharedImage.debugDisposed, isTrue);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '预模糊共享缓存有界淘汰、换图与退出自定义背景时均精确 dispose 旧 ui.Image',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(400, 600);
        addTearDown(tester.view.reset);

        final dir = Directory.systemTemp.createTempSync('batch5-bg-dispose-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final pathA = await _createTestPng(
          tester,
          dir,
          'bg_a.png',
          const Color(0xFFD81B60),
        );
        final pathB = await _createTestPng(
          tester,
          dir,
          'bg_b.png',
          const Color(0xFF1E88E5),
        );

        final bgNotifier = ValueNotifier<AppBackground>(
          AppBackground(imagePath: pathA, blurSigma: 6),
        );
        addTearDown(bgNotifier.dispose);

        await tester.pumpWidget(
          AppWindow(
            home: ValueListenableBuilder<AppBackground>(
              valueListenable: bgNotifier,
              builder: (_, bg, _) => AppBackgroundLayer(background: bg),
            ),
          ),
        );

        // 1. 生成第 1 张预模糊图 (sigma=6)
        await _settleBackgroundBake(tester);
        expect(AppBackgroundLayer.debugCacheEntryCount, 1);
        final img1 = tester.widget<RawImage>(find.byType(RawImage)).image!;
        expect(img1.debugDisposed, isFalse);

        // 2. 生成第 2 张预模糊图 (sigma=12)，达到容量上限 2
        bgNotifier.value = AppBackground(imagePath: pathA, blurSigma: 12);
        await tester.pump();
        await _settleBackgroundBake(tester);
        expect(AppBackgroundLayer.debugCacheEntryCount, 2);
        final img2 = tester.widget<RawImage>(find.byType(RawImage)).image!;
        expect(identical(img1, img2), isFalse);
        expect(img1.debugDisposed, isFalse);
        expect(img2.debugDisposed, isFalse);

        // 3. 生成第 3 张预模糊图 (sigma=18)，触发 LRU 淘汰并显式 dispose 最旧的 img1
        bgNotifier.value = AppBackground(imagePath: pathA, blurSigma: 18);
        await tester.pump();
        await _settleBackgroundBake(tester);
        expect(AppBackgroundLayer.debugCacheEntryCount, 2);
        final img3 = tester.widget<RawImage>(find.byType(RawImage)).image!;
        expect(
          img1.debugDisposed,
          isTrue,
          reason: '超出缓存上限被淘汰的旧预模糊 ui.Image 必须立即 dispose',
        );
        expect(img2.debugDisposed, isFalse);
        expect(img3.debugDisposed, isFalse);

        // 4. 切换图片 A -> B：旧图 A 的全部缓存条目（img2/img3）必须立即淘汰并 dispose
        bgNotifier.value = AppBackground(imagePath: pathB, blurSigma: 10);
        await tester.pump();
        expect(
          img2.debugDisposed,
          isTrue,
          reason: '切换背景图片后旧图缓存条目必须立即释放',
        );
        expect(
          img3.debugDisposed,
          isTrue,
          reason: '切换背景图片后旧图当前条目必须立即释放',
        );

        await _settleBackgroundBake(tester);
        expect(AppBackgroundLayer.debugCacheEntryCount, 1);
        final imgB = tester.widget<RawImage>(find.byType(RawImage)).image!;
        expect(imgB.debugDisposed, isFalse);

        // 5. 退出自定义背景（卸载所有 AppBackgroundLayer）：剩余缓存纹理 100% 释放
        await tester.pumpWidget(const SizedBox.shrink());
        expect(
          imgB.debugDisposed,
          isTrue,
          reason: '退出自定义背景时必须显式 dispose 所有缓存的 ui.Image',
        );
        expect(AppBackgroundLayer.debugCacheEntryCount, 0);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '竖向全屏背景与横向局部卡片各自按实际绘制尺寸预模糊，左右地标无二次裁切跳变',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(300, 600);
        addTearDown(tester.view.reset);

        final dir = Directory.systemTemp.createTempSync('batch5-bg-landmark-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final landmarkPath = await _createLandmarkStripesPng(
          tester,
          dir,
          'landmark_300x100.png',
        );

        final boundaryKey = GlobalKey();
        final bg = AppBackground(
          imagePath: landmarkPath,
          scrimLight: 0,
          scrimDark: 0,
          blurSigma: 4,
        );

        await tester.pumpWidget(
          AppWindow(
            home: RepaintBoundary(
              key: boundaryKey,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  // 1. 竖向全屏背景 300×600：300×100 三色图按 cover 仅见中间绿色
                  AppBackgroundLayer(background: bg),
                  // 2. 横向局部预览卡片 300×100：应完整保留左红 / 中绿 / 右蓝地标
                  Positioned(
                    left: 0,
                    top: 0,
                    width: 300,
                    height: 100,
                    child: AppBackgroundLayer(background: bg),
                  ),
                ],
              ),
            ),
          ),
        );

        // 等待实时 Image.file 首帧解码完成（保持 FakeAsync 时钟在 0ms，未触发防抖烘焙）
        for (var i = 0; i < 50; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
          final cardLeft = await _samplePixel(
            tester,
            boundaryKey,
            const Offset(25, 50),
          );
          if (cardLeft.r > cardLeft.g + 0.3) break;
        }

        expect(AppBackgroundLayer.debugBakeCount, 0);
        expect(find.byType(ImageFiltered), findsNWidgets(2));

        // 记录防抖前实时取景像素：全屏取中绿，横向卡片取左红/中绿/右蓝
        final liveFullCenter = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(150, 450),
        );
        final liveCardLeft = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(25, 50),
        );
        final liveCardCenter = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(150, 50),
        );
        final liveCardRight = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(275, 50),
        );
        expect(liveFullCenter.g, greaterThan(liveFullCenter.r + 0.3));
        expect(liveFullCenter.g, greaterThan(liveFullCenter.b + 0.3));
        expect(liveCardLeft.r, greaterThan(liveCardLeft.g + 0.3));
        expect(liveCardCenter.g, greaterThan(liveCardCenter.r + 0.3));
        expect(liveCardRight.b, greaterThan(liveCardRight.g + 0.3));

        // 稳定后完成离线烘焙：两个不同尺寸各自独立烘焙，无二次裁切跳变
        await _settleBackgroundBake(tester);
        expect(find.byType(ImageFiltered), findsNothing);
        expect(find.byType(RawImage), findsNWidgets(2));
        expect(AppBackgroundLayer.debugCacheEntryCount, 2);

        final bakedImages = tester
            .widgetList<RawImage>(find.byType(RawImage))
            .map((w) => w.image!)
            .toList();
        expect(identical(bakedImages[0], bakedImages[1]), isFalse);

        final bakedFullCenter = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(150, 450),
        );
        final bakedCardLeft = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(25, 50),
        );
        final bakedCardCenter = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(150, 50),
        );
        final bakedCardRight = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(275, 50),
        );
        expect(
          bakedFullCenter.g,
          greaterThan(bakedFullCenter.r + 0.3),
          reason: '竖向全屏预模糊后仍应保持中绿取景',
        );
        expect(
          bakedCardLeft.r,
          greaterThan(bakedCardLeft.g + 0.3),
          reason: '横向局部卡片预模糊后左侧红色地标必须保留，不能被竖屏裁切吞掉',
        );
        expect(
          bakedCardCenter.g,
          greaterThan(bakedCardCenter.r + 0.3),
          reason: '横向局部卡片预模糊后中间绿色地标必须保留',
        );
        expect(
          bakedCardRight.b,
          greaterThan(bakedCardRight.g + 0.3),
          reason: '横向局部卡片预模糊后右侧蓝色地标必须保留，不能被竖屏裁切吞掉',
        );
        expect((bakedCardLeft.r - liveCardLeft.r).abs(), lessThan(0.1));
        expect((bakedCardCenter.g - liveCardCenter.g).abs(), lessThan(0.1));
        expect((bakedCardRight.b - liveCardRight.b).abs(), lessThan(0.1));
        expect((bakedFullCenter.g - liveFullCenter.g).abs(), lessThan(0.1));

        await tester.pumpWidget(const SizedBox.shrink());
        for (final img in bakedImages) {
          expect(img.debugDisposed, isTrue);
        }
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '多帧动图背景（2 帧红蓝 GIF）在模糊稳定后不切静态 RawImage，持续播放变色且卸载零泄漏',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(100, 100);
        addTearDown(tester.view.reset);

        final dir = Directory.systemTemp.createTempSync('batch5-bg-gif-');
        addTearDown(() => dir.deleteSync(recursive: true));
        final gifPath = '${dir.path}/two_frame.gif';
        File(gifPath).writeAsBytesSync(_twoFrameRedBlueGifBytes);

        final boundaryKey = GlobalKey();
        await tester.pumpWidget(
          AppWindow(
            home: RepaintBoundary(
              key: boundaryKey,
              child: AppBackgroundLayer(
                background: AppBackground(
                  imagePath: gifPath,
                  scrimLight: 0,
                  scrimDark: 0,
                  blurSigma: 8,
                ),
              ),
            ),
          ),
        );

        // 等待防抖与单帧探测彻底结束
        await _settleBackgroundBake(tester);

        expect(
          AppBackgroundLayer.debugBakeCount,
          0,
          reason: '多帧动图检测到 frameCount > 1 后绝不能走静态离线预模糊烘焙',
        );
        expect(AppBackgroundLayer.debugCacheEntryCount, 0);
        // Image.file 内部本身会渲染 fit=cover 的 RawImage，因此断言无 fit=fill 的静态预模糊共享 RawImage，
        // 且外层仍保持 Image + ImageFiltered 实时播放路径。
        expect(find.byType(Image), findsOneWidget);
        expect(find.byType(ImageFiltered), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (widget) => widget is RawImage && widget.fit == BoxFit.fill,
          ),
          findsNothing,
          reason: '多帧动图不应切换为预模糊共享 RawImage',
        );

        // 推进动画帧时间，验证动图持续播放：红帧与蓝帧均真实呈现
        var sawRed = false;
        var sawBlue = false;
        for (var step = 0; step < 20 && !(sawRed && sawBlue); step++) {
          final color = await _samplePixel(
            tester,
            boundaryKey,
            const Offset(50, 50),
          );
          if (color.r > color.b + 0.4) sawRed = true;
          if (color.b > color.r + 0.4) sawBlue = true;
          if (sawRed && sawBlue) break;
          await tester.pump(const Duration(milliseconds: 60));
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 15)),
          );
          await tester.pump();
        }
        expect(
          sawRed,
          isTrue,
          reason: '动图背景应正常渲染红色帧',
        );
        expect(
          sawBlue,
          isTrue,
          reason: '动图背景在防抖与烘焙探测后必须持续播放切到蓝色帧，不能定格停播',
        );

        await tester.pumpWidget(const SizedBox.shrink());
        expect(AppBackgroundLayer.debugCacheEntryCount, 0);
        expect(AppBackgroundLayer.debugHasPendingBakes, isFalse);
        expect(tester.takeException(), isNull);
      },
    );
  });

  group('P-P1-3: FadingEdgeScrollView 条件遮罩短路与子 State 保护', () {
    testWidgets(
      '无渐隐时不压入 ShaderMaskLayer，溢出开启/关闭渐隐全程不丢失子 ScrollController 与 State',
      (tester) async {
        final controller = ScrollController();
        final contentWidth = ValueNotifier<double>(200);
        var probeMountCount = 0;
        addTearDown(controller.dispose);
        addTearDown(contentWidth.dispose);

        await tester.pumpWidget(
          AppWindow(
            home: Center(
              child: SizedBox(
                width: 300,
                height: 48,
                child: FadingEdgeScrollView(
                  fadeLeft: false,
                  fadeRight: true,
                  child: SingleChildScrollView(
                    controller: controller,
                    scrollDirection: Axis.horizontal,
                    child: ValueListenableBuilder<double>(
                      valueListenable: contentWidth,
                      builder: (_, width, _) => _StatefulSizeProbe(
                        width: width,
                        onMount: () => probeMountCount++,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. 内容宽 200 < 视口宽 300：无溢出、无需渐隐，Layer 树中 0 个 ShaderMaskLayer
        expect(
          _countLayers<ShaderMaskLayer>(
            tester.binding.renderViews.first.debugLayer,
          ),
          0,
          reason: '内容未溢出时必须短路跳过离屏 ShaderMaskLayer',
        );
        final initialScrollableState = tester.state(find.byType(Scrollable));
        final initialProbeState = tester.state(find.byType(_StatefulSizeProbe));
        expect(probeMountCount, 1);

        // 2. 动态增长内容至 600（溢出）：压入 ShaderMaskLayer，且子 Scrollable 与无 Key 子 State 不重建
        contentWidth.value = 600;
        await tester.pumpAndSettle();
        expect(
          _countLayers<ShaderMaskLayer>(
            tester.binding.renderViews.first.debugLayer,
          ),
          1,
          reason: '内容溢出且右侧需渐隐时必须压入 ShaderMaskLayer',
        );
        expect(
          identical(
            tester.state(find.byType(Scrollable)),
            initialScrollableState,
          ),
          isTrue,
          reason: '无渐隐切到有渐隐不能重建子 Scrollable State',
        );
        expect(
          identical(
            tester.state(find.byType(_StatefulSizeProbe)),
            initialProbeState,
          ),
          isTrue,
          reason: '无渐隐切到有渐隐不能重新挂载子 StatefulWidget',
        );
        expect(probeMountCount, 1);

        // 3. 滚动到中段并保持偏移，渐隐仍开启
        controller.jumpTo(120);
        await tester.pump();
        expect(controller.offset, closeTo(120, 0.01));
        expect(
          _countLayers<ShaderMaskLayer>(
            tester.binding.renderViews.first.debugLayer,
          ),
          1,
        );

        // 4. 滚到最右端（fadeLeft=false，此时两侧均无需渐隐）：自动撤除 ShaderMaskLayer 且保留滚动偏移与 State
        final maxExtent = controller.position.maxScrollExtent;
        controller.jumpTo(maxExtent);
        await tester.pump();
        expect(
          _countLayers<ShaderMaskLayer>(
            tester.binding.renderViews.first.debugLayer,
          ),
          0,
          reason: '滚到末端且无启用的渐隐方向时应撤除 ShaderMaskLayer',
        );
        expect(controller.offset, closeTo(maxExtent, 0.01));
        expect(
          identical(
            tester.state(find.byType(Scrollable)),
            initialScrollableState,
          ),
          isTrue,
        );
        expect(probeMountCount, 1);

        // 5. 往回滚动再次开启渐隐，偏移与 State 仍保持连续
        controller.jumpTo(50);
        await tester.pump();
        expect(
          _countLayers<ShaderMaskLayer>(
            tester.binding.renderViews.first.debugLayer,
          ),
          1,
        );
        expect(controller.offset, closeTo(50, 0.01));
        expect(probeMountCount, 1);
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets('垂直溢出启用右侧（底部）渐隐时边缘像素确实平滑淡出', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(200, 200);
      addTearDown(tester.view.reset);

      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        AppWindow(
          home: ColoredBox(
            color: const Color(0xFF000000),
            child: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: 100,
                  height: 100,
                  child: FadingEdgeScrollView(
                    scrollDirection: Axis.vertical,
                    fadeLeft: false,
                    fadeRight: true,
                    fadePixels: 20,
                    child: SingleChildScrollView(
                      child: Container(
                        width: 100,
                        height: 300,
                        color: const Color(0xFFFFFFFF),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(
        _countLayers<ShaderMaskLayer>(
          tester.binding.renderViews.first.debugLayer,
        ),
        1,
      );
      // 顶部区域完全不透明（白色），最底边缘被 dstIn 渐变淡出为透明
      final topPixel = await _samplePixel(
        tester,
        boundaryKey,
        const Offset(50, 10),
      );
      final bottomEdgePixel = await _samplePixel(
        tester,
        boundaryKey,
        const Offset(50, 99),
      );
      expect(topPixel.a, closeTo(1.0, 0.02));
      expect(bottomEdgePixel.a, lessThan(0.15));
      expect(tester.takeException(), isNull);
    });
  });
}

class _StatefulSizeProbe extends StatefulWidget {
  const _StatefulSizeProbe({required this.width, required this.onMount});

  final double width;
  final VoidCallback onMount;

  @override
  State<_StatefulSizeProbe> createState() => _StatefulSizeProbeState();
}

class _StatefulSizeProbeState extends State<_StatefulSizeProbe> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) =>
      SizedBox(width: widget.width, height: 48);
}
