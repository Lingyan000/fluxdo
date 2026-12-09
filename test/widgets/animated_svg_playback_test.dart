import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/animated_svg_document_cache.dart';
import 'package:fluxdo/services/signature_frame_scheduler.dart';
import 'package:fluxdo/services/svg_frame_ring_cache.dart';
import 'package:fluxdo/utils/scroll_busy_signal.dart';
import 'package:fluxdo/widgets/content/animated_svg_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:visibility_detector/visibility_detector.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    ScrollBusySignal.reset();
    SignatureFrameScheduler.instance.debugReset();
    SvgFrameRingCache.clear();
  });

  tearDown(() {
    ScrollBusySignal.reset();
    SignatureFrameScheduler.instance.debugReset();
    SvgFrameRingCache.clear();
  });

  Future<void> pump(
    WidgetTester tester,
    String source, {
    bool autoPlay = false,
    bool? inlineAutoPlay,
    AnimatedSvgPlaybackController? controller,
    String? sourceUrl,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 100,
          child: AnimatedSvgView(
            svgSource: source,
            autoPlay: autoPlay,
            inlineAutoPlay: inlineAutoPlay,
            controller: controller,
            sourceUrl: sourceUrl,
            cacheToDisk: false,
          ),
        ),
      ),
    ),
  );

  Future<void> waitFor(WidgetTester tester, bool Function() predicate) async {
    for (var i = 0; i < 180 && !predicate(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(predicate(), isTrue);
  }

  testWidgets('画面上无常驻悬浮播放按钮遮挡，且未使用的动画定义不进入播放态', (tester) async {
    const svg =
        '''<svg xmlns="http://www.w3.org/2000/svg" width="100" height="60">
      <style>.unused {animation: spin 1s infinite;} @keyframes spin {to {opacity:0;}}</style>
      <rect width="100" height="60" fill="red"/>
    </svg>''';
    final controller = AnimatedSvgPlaybackController();
    addTearDown(controller.dispose);

    await pump(tester, svg, inlineAutoPlay: false, controller: controller);
    await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    expect(find.byIcon(Symbols.play_arrow_rounded), findsNothing);
    expect(find.byIcon(Symbols.pause_rounded), findsNothing);
    expect(controller.hasAnimations, isFalse);
    expect(controller.isPlaying, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    // 同源码命中内存首帧时也要记住没有动画。
    await pump(tester, svg, inlineAutoPlay: false, controller: controller);
    expect(find.byType(RawImage), findsOneWidget);
    expect(find.byIcon(Symbols.play_arrow_rounded), findsNothing);
    expect(controller.hasAnimations, isFalse);
    expect(controller.isPlaying, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await pump(tester, svg, autoPlay: true, controller: controller);
    final paint = find.descendant(
      of: find.byType(AnimatedSvgView),
      matching: find.byType(CustomPaint),
    );
    await waitFor(tester, () => paint.evaluate().isNotEmpty);
    expect(find.byIcon(Symbols.play_arrow_rounded), findsNothing);
    expect(find.byIcon(Symbols.pause_rounded), findsNothing);
    expect(controller.isPlaying, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('原位自动播放时无悬浮角标且像素随时间变化，通过控制器暂停后停止变化', (
    tester,
  ) async {
    // 周期 6s > 帧环上限，直接覆盖优化后的矢量自持播放器路径。
    const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="100" height="60">
      <rect width="100" height="60" fill="red"/>
      <rect width="20" height="60" fill="white">
        <animate attributeName="x" values="0;80;0" dur="6s" repeatCount="indefinite"/>
      </rect>
    </svg>''';
    final controller = AnimatedSvgPlaybackController();
    addTearDown(controller.dispose);

    await pump(
      tester,
      svg,
      inlineAutoPlay: true,
      controller: controller,
      sourceUrl: 'https://images.test/inline-auto.svg',
    );
    await waitFor(tester, () => controller.isPlaying);
    // 绝不出现常驻悬浮按钮遮挡画面。
    expect(find.byIcon(Symbols.play_arrow_rounded), findsNothing);
    expect(find.byIcon(Symbols.pause_rounded), findsNothing);

    final registryEntry = AnimatedSvgPlaybackRegistry.lookup(
      'https://images.test/inline-auto.svg',
    );
    expect(registryEntry, isNotNull);
    expect(registryEntry!.isPlaying, isTrue);

    final boundaryFinder = find.descendant(
      of: find.byType(AnimatedSvgView),
      matching: find.byType(RepaintBoundary),
    );
    Future<List<int>> pixels() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        boundaryFinder.first,
      );
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data!.buffer.asUint8List();
      }))!;
    }

    final first = await pixels();
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 35)),
      );
      await tester.pump(const Duration(milliseconds: 35));
    }
    final second = await pixels();
    expect(second, isNot(first));

    // 通过不遮挡的控制通道暂停后像素停止变化。
    controller.pause();
    await tester.pump();
    expect(controller.isPlaying, isFalse);
    final paused = await pixels();
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 35)),
      );
      await tester.pump(const Duration(milliseconds: 35));
    }
    expect(await pixels(), paused);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('同屏多张动画 SVG 同时原位自动播放，互不抢占暂停', (tester) async {
    const svgA = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40">
      <rect width="80" height="40" fill="blue"/>
      <rect width="16" height="40" fill="white">
        <animate attributeName="x" values="0;64;0" dur="6s" repeatCount="indefinite"/>
      </rect>
    </svg>''';
    const svgB = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40">
      <rect width="80" height="40" fill="green"/>
      <rect width="16" height="40" fill="yellow">
        <animate attributeName="x" values="64;0;64" dur="7s" repeatCount="indefinite"/>
      </rect>
    </svg>''';

    final ctrlA = AnimatedSvgPlaybackController();
    final ctrlB = AnimatedSvgPlaybackController();
    addTearDown(ctrlA.dispose);
    addTearDown(ctrlB.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              SizedBox(
                width: 80,
                child: AnimatedSvgView(
                  svgSource: svgA,
                  inlineAutoPlay: true,
                  controller: ctrlA,
                  cacheToDisk: false,
                ),
              ),
              SizedBox(
                width: 80,
                child: AnimatedSvgView(
                  svgSource: svgB,
                  inlineAutoPlay: true,
                  controller: ctrlB,
                  cacheToDisk: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    await waitFor(tester, () => ctrlA.isPlaying && ctrlB.isPlaying);
    expect(ctrlA.isPlaying, isTrue);
    expect(ctrlB.isPlaying, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('已有首帧进入查看器自动播放立即显示，后台复用解析结果', (tester) async {
    const svg =
        '''<svg width="80" height="60"><rect width="80" height="60" fill="blue">
      <animate attributeName="opacity" values="1;.5;1" dur="6s" repeatCount="indefinite"/>
    </rect></svg>''';
    final controller = AnimatedSvgPlaybackController();
    addTearDown(controller.dispose);

    await pump(tester, svg, inlineAutoPlay: false);
    await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    final parses = await tester.runAsync(AnimatedSvgDocumentCache.parseCount);
    await tester.pumpWidget(const SizedBox.shrink());

    await pump(tester, svg, autoPlay: true, controller: controller);
    expect(find.byType(RawImage), findsOneWidget);
    await waitFor(tester, () => controller.isPlaying);
    expect(await tester.runAsync(AnimatedSvgDocumentCache.parseCount), parses);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('解析期间关闭自动播放，准备完成后也保持暂停', (tester) async {
    const svg = '''<svg width="80" height="60">
      <rect width="80" height="60" fill="green">
        <animate attributeName="opacity" values="1;.4;1" dur="6s" repeatCount="indefinite"/>
      </rect></svg>''';
    final controller = AnimatedSvgPlaybackController();
    addTearDown(controller.dispose);

    await pump(tester, svg, autoPlay: true, controller: controller);
    await pump(
      tester,
      svg,
      autoPlay: false,
      inlineAutoPlay: false,
      controller: controller,
    );
    final paint = find.descendant(
      of: find.byType(AnimatedSvgView),
      matching: find.byType(CustomPaint),
    );
    await waitFor(tester, () => paint.evaluate().isNotEmpty);
    expect(controller.isPlaying, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('短循环小尺寸动画 SVG 同屏多实例共享帧环缓存并走 RawImage 零重复绘制播放', (
    tester,
  ) async {
    // 1.0s 短周期 + 80x40 小尺寸，命中 SvgFrameRingSpec 自动帧环共享策略。
    const badgeSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40">
      <rect width="80" height="40" fill="#1e88e5"/>
      <rect width="16" height="40" fill="#ffffff">
        <animate attributeName="x" values="0;64;0" dur="1s" repeatCount="indefinite"/>
      </rect>
    </svg>''';
    final ctrl1 = AnimatedSvgPlaybackController();
    final ctrl2 = AnimatedSvgPlaybackController();
    addTearDown(ctrl1.dispose);
    addTearDown(ctrl2.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              SizedBox(
                width: 80,
                child: AnimatedSvgView(
                  svgSource: badgeSvg,
                  inlineAutoPlay: true,
                  controller: ctrl1,
                  cacheToDisk: false,
                ),
              ),
              SizedBox(
                width: 80,
                child: AnimatedSvgView(
                  svgSource: badgeSvg,
                  inlineAutoPlay: true,
                  controller: ctrl2,
                  cacheToDisk: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    await waitFor(
      tester,
      () =>
          ctrl1.isPlaying &&
          ctrl2.isPlaying &&
          SvgFrameRingCache.debugEntryCount == 1 &&
          SvgFrameRingCache.debugTotalBytes > 0,
    );

    // 推进足够轮次，确认共享帧环保持 1 份且两个实例均以 RawImage 正常播放。
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }

    expect(SvgFrameRingCache.debugEntryCount, 1);
    expect(find.byType(RawImage), findsAtLeastNWidgets(1));
    expect(ctrl1.isPlaying, isTrue);
    expect(ctrl2.isPlaying, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('动态渐变 stop-color 动画在原位播放时像素随时间真实变化，不卡死第 0 帧', (
    tester,
  ) async {
    const gradSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40" viewBox="0 0 80 40">
      <defs>
        <linearGradient id="g" x1="0" y1="0" x2="1" y2="0">
          <stop offset="0%" stop-color="#ff0000">
            <animate attributeName="stop-color" values="#ff0000;#0000ff;#ff0000" dur="6s" repeatCount="indefinite"/>
          </stop>
          <stop offset="100%" stop-color="#ff0000">
            <animate attributeName="stop-color" values="#ff0000;#0000ff;#ff0000" dur="6s" repeatCount="indefinite"/>
          </stop>
        </linearGradient>
      </defs>
      <rect width="80" height="40" fill="url(#g)"/>
    </svg>''';
    final controller = AnimatedSvgPlaybackController();
    addTearDown(controller.dispose);

    await pump(
      tester,
      gradSvg,
      inlineAutoPlay: true,
      controller: controller,
    );
    await waitFor(tester, () => controller.isPlaying);

    final boundaryFinder = find.descendant(
      of: find.byType(AnimatedSvgView),
      matching: find.byType(RepaintBoundary),
    );
    Future<List<int>> centerPixel() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        boundaryFinder.first,
      );
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        final w = image.width;
        final h = image.height;
        image.dispose();
        final bytes = data!.buffer.asUint8List();
        final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
        return bytes.sublist(idx, idx + 4);
      }))!;
    }

    final first = await centerPixel();
    for (var i = 0; i < 14; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 40)),
      );
      await tester.pump(const Duration(milliseconds: 40));
    }
    final second = await centerPixel();
    expect(second, isNot(first));

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('短循环 80x20 徽章帧环严格保持 4:1 比例，且内存压力清空帧环后自动重建恢复播放不僵死', (
    tester,
  ) async {
    const badgeSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="20" viewBox="0 0 80 20">
      <rect width="80" height="20" fill="#1e88e5"/>
      <rect width="12" height="20" fill="#ffffff">
        <animate attributeName="x" values="0;68;0" dur="1s" repeatCount="indefinite"/>
      </rect>
    </svg>''';
    final ctrl = AnimatedSvgPlaybackController();
    var disposed = false;
    addTearDown(() {
      if (!disposed) ctrl.dispose();
    });

    await pump(tester, badgeSvg, inlineAutoPlay: true, controller: ctrl);
    await waitFor(
      tester,
      () =>
          ctrl.isPlaying &&
          SvgFrameRingCache.debugEntryCount == 1 &&
          find.byType(RawImage).evaluate().isNotEmpty,
    );

    final raw = tester.widget<RawImage>(find.byType(RawImage).first);
    final img = raw.image!;
    expect(img.width / img.height, closeTo(4.0, 0.1));

    // 模拟系统内存压力淘汰全部帧环缓存：组件必须安全脱离并继续以矢量或重建帧环播放，
    // 不抛出 disposed image 异常且画面像素继续推进。
    SvgFrameRingCache.clear();
    expect(SvgFrameRingCache.debugEntryCount, 0);

    await waitFor(
      tester,
      () =>
          ctrl.isPlaying &&
          (find
                  .descendant(
                    of: find.byType(AnimatedSvgView),
                    matching: find.byType(CustomPaint),
                  )
                  .evaluate()
                  .isNotEmpty ||
              SvgFrameRingCache.debugEntryCount == 1),
    );
    expect(ctrl.isPlaying, isTrue);

    final boundaryFinder = find.descendant(
      of: find.byType(AnimatedSvgView),
      matching: find.byType(RepaintBoundary),
    );
    Future<List<int>> snapshotPixels() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        boundaryFinder.first,
      );
      return (await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data!.buffer.asUint8List();
      }))!;
    }

    final afterClear1 = await snapshotPixels();
    for (var i = 0; i < 12; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 30));
    }
    final afterClear2 = await snapshotPixels();
    expect(afterClear2, isNot(afterClear1), reason: '帧环被清空后动画必须继续推进不僵死');

    // 显式先 dispose 控制器再卸载 widget（模拟父 State.dispose 先于子 State.dispose），不应抛异常。
    disposed = true;
    ctrl.dispose();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
