import 'dart:async';
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/services/animated_svg_document_cache.dart';
import 'package:fluxdo/services/signature_frame_scheduler.dart';
import 'package:fluxdo/services/svg_frame_ring_cache.dart';
import 'package:fluxdo/utils/scroll_busy_signal.dart';
import 'package:fluxdo/widgets/content/animated_svg_view.dart';
import 'package:visibility_detector/visibility_detector.dart';

import '../helpers/app_icon_finder.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
    ScrollBusySignal.reset();
    SignatureFrameScheduler.instance.debugReset();
    SvgFrameRingCache.clear();
    AnimatedSvgView.debugClearFirstFrameCache();
    AnimatedSvgView.debugResetLiveLeases();
    AnimatedSvgView.debugForceOffscreenFailure = false;
    AnimatedSvgView.debugCaptureExecutions = 0;
    AnimatedSvgView.debugCaptureFrozenDeferrals = 0;
    AnimatedSvgView.debugDiscardedStaleMountCount = 0;
    AnimatedSvgView.debugMountPlayerStarts = 0;
    AnimatedSvgView.debugBeforeRingCommit = null;
    AnimatedSvgView.debugBeforeScrollHoldCommit = null;
  });

  tearDown(() {
    ScrollBusySignal.reset();
    SignatureFrameScheduler.instance.debugReset();
    SvgFrameRingCache.clear();
    AnimatedSvgView.debugClearFirstFrameCache();
    AnimatedSvgView.debugResetLiveLeases();
    AnimatedSvgView.debugForceOffscreenFailure = false;
    AnimatedSvgView.debugCaptureExecutions = 0;
    AnimatedSvgView.debugCaptureFrozenDeferrals = 0;
    AnimatedSvgView.debugDiscardedStaleMountCount = 0;
    AnimatedSvgView.debugMountPlayerStarts = 0;
    AnimatedSvgView.debugBeforeRingCommit = null;
    AnimatedSvgView.debugBeforeScrollHoldCommit = null;
  });

  Future<void> pump(
    WidgetTester tester,
    String source, {
    bool autoPlay = false,
    bool? inlineAutoPlay,
    AnimatedSvgPlaybackController? controller,
    String? sourceUrl,
  }) => tester.pumpWidget(
    AppWindow(
      home: FluxScaffold(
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
    for (var i = 0; i < 260 && !predicate(); i++) {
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
    expect(findAppIcon(AppIcons.play), findsNothing);
    expect(findAppIcon(AppIcons.pause), findsNothing);
    expect(controller.hasAnimations, isFalse);
    expect(controller.isPlaying, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    // 同源码命中内存首帧时也要记住没有动画。
    await pump(tester, svg, inlineAutoPlay: false, controller: controller);
    expect(find.byType(RawImage), findsOneWidget);
    expect(findAppIcon(AppIcons.play), findsNothing);
    expect(controller.hasAnimations, isFalse);
    expect(controller.isPlaying, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await pump(tester, svg, autoPlay: true, controller: controller);
    final paint = find.descendant(
      of: find.byType(AnimatedSvgView),
      matching: find.byType(CustomPaint),
    );
    await waitFor(tester, () => paint.evaluate().isNotEmpty);
    expect(findAppIcon(AppIcons.play), findsNothing);
    expect(findAppIcon(AppIcons.pause), findsNothing);
    expect(controller.isPlaying, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('缓存区预建的 SVG 在首次可见前不占播放名额，进屏后自动播放', (tester) async {
    final controller = AnimatedSvgPlaybackController();
    final scroll = ScrollController();
    addTearDown(controller.dispose);
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      AppWindow(
        home: Center(
          child: SizedBox.square(
            dimension: 100,
            child: ListView(
              controller: scroll,
              children: [
                const SizedBox(height: 150),
                AnimatedSvgView(
                  svgSource: '''<svg xmlns="http://www.w3.org/2000/svg" width="100" height="60">
                    <rect width="20" height="60" fill="red">
                      <animate attributeName="x" values="0;80;0" dur="6s" repeatCount="indefinite"/>
                    </rect>
                  </svg>''',
                  inlineAutoPlay: true,
                  cacheToDisk: false,
                  controller: controller,
                ),
                const SizedBox(height: 200),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(AnimatedSvgView, skipOffstage: false), findsOneWidget);
    expect(AnimatedSvgView.debugLiveLeaseCount, 0);
    expect(AnimatedSvgView.debugMountPlayerStarts, 0);
    scroll.jumpTo(140);
    await waitFor(tester, () => controller.isPlaying);
    scroll.jumpTo(0);
    await waitFor(tester, () => !controller.isPlaying);
    await tester.pumpWidget(const SizedBox.shrink());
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
    expect(findAppIcon(AppIcons.play), findsNothing);
    expect(findAppIcon(AppIcons.pause), findsNothing);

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
      AppWindow(
        home: FluxScaffold(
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
      AppWindow(
        home: FluxScaffold(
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
    // 明确等待整套短循环帧环全部烤制完毕（释放 DOM 并退出重型活体租约池）。
    await waitFor(
      tester,
      () =>
          ctrl.isPlaying &&
          SvgFrameRingCache.debugEntryCount == 1 &&
          SvgFrameRingCache.debugHasCompleteEntry &&
          AnimatedSvgView.debugLiveLeaseCount == 0 &&
          find.byType(RawImage).evaluate().isNotEmpty,
    );

    final raw = tester.widget<RawImage>(find.byType(RawImage).first);
    final img = raw.image!;
    expect(img.width / img.height, closeTo(4.0, 0.1));

    // 模拟系统内存压力淘汰全部帧环缓存：组件必须保留过渡快照、重新参选租约并重建恢复播放，
    // 不停在静态占位、不抛出 disposed image 异常且画面像素继续推进。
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

  testWidgets('自动播放自动写入共享快照：滚动冻结切 RawImage 卸载矢量重绘，滚动中滑回第 0 帧秒出零灰框', (
    tester,
  ) async {
    const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="40" viewBox="0 0 120 40">
      <defs>
        <pattern id="grid" width="8" height="8" patternUnits="userSpaceOnUse">
          <rect width="4" height="4" fill="#334155"/>
        </pattern>
      </defs>
      <rect width="120" height="40" fill="url(#grid)"/>
      <g opacity="0.8">
        <rect width="20" height="40" fill="#22c55e">
          <animate attributeName="x" values="0;100;0" dur="6s" repeatCount="indefinite"/>
        </rect>
      </g>
    </svg>''';
    final ctrl1 = AnimatedSvgPlaybackController();
    final ctrl2 = AnimatedSvgPlaybackController();
    addTearDown(ctrl1.dispose);
    addTearDown(ctrl2.dispose);

    late BuildContext scrollCtx;
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Builder(
            builder: (ctx) {
              scrollCtx = ctx;
              return SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('live-1'),
                  svgSource: svg,
                  inlineAutoPlay: true,
                  controller: ctrl1,
                  cacheToDisk: false,
                ),
              );
            },
          ),
        ),
      ),
    );

    final paintFinder = find.descendant(
      of: find.byType(AnimatedSvgView),
      matching: find.byType(CustomPaint),
    );
    await waitFor(
      tester,
      () =>
          ctrl1.isPlaying &&
          paintFinder.evaluate().isNotEmpty &&
          AnimatedSvgView.debugFirstFrameCacheCount >= 1,
    );

    // 模拟开始滚动：0ms 起手原地定格（绝不闪回首帧），持续滚动超过 80ms 后无缝升级为当前帧 RawImage 卸载矢量重绘。
    final metrics = FixedScrollMetrics(
      minScrollExtent: 0,
      maxScrollExtent: 800,
      pixels: 100,
      viewportDimension: 600,
      axisDirection: AxisDirection.down,
      devicePixelRatio: 1.0,
    );
    ScrollBusySignal.onScrollNotification(
      ScrollStartNotification(metrics: metrics, context: scrollCtx),
    );
    await tester.pump();
    expect(paintFinder, findsOneWidget, reason: '起手滚动 0ms 应原地定格不闪回首帧');
    await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    expect(find.byType(RawImage), findsOneWidget);
    expect(paintFinder, findsNothing, reason: '持续滚动冻结期必须把活体矢量 CustomPaint 撤出合成树');

    // 模拟楼层滑出销毁后，在滚动冻结期间再次滑回重建：
    // 必须第 0 帧即同步命中共享快照展示 RawImage，零灰框、不挂载活体矢量。
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Builder(
            builder: (ctx) {
              scrollCtx = ctx;
              return const SizedBox.shrink();
            },
          ),
        ),
      ),
    );
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Builder(
            builder: (ctx) {
              scrollCtx = ctx;
              return SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('live-2'),
                  svgSource: svg,
                  inlineAutoPlay: true,
                  controller: ctrl2,
                  cacheToDisk: false,
                ),
              );
            },
          ),
        ),
      ),
    );
    expect(find.byType(RawImage), findsOneWidget, reason: '滑回重建第 0 帧必须同步直出快照');
    expect(paintFinder, findsNothing);

    // 停手解冻后迅速无缝切回活体播放。
    ScrollBusySignal.onScrollNotification(
      ScrollEndNotification(metrics: metrics, context: scrollCtx),
    );
    await waitFor(
      tester,
      () =>
          !ScrollBusySignal.isAnimationFrozen &&
          ctrl2.isPlaying &&
          paintFinder.evaluate().isNotEmpty,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('同屏 4 个长周期重型动画 SVG 仅视口中心 2 个活体播放，边缘 2 个显示快照且支持手动点播接力', (
    tester,
  ) async {
    String heavySvg(String fill, int durSec) =>
        '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="40" viewBox="0 0 120 40">
      <rect width="120" height="40" fill="$fill"/>
      <rect width="18" height="40" fill="white">
        <animate attributeName="x" values="0;102;0" dur="${durSec}s" repeatCount="indefinite"/>
      </rect>
    </svg>''';

    final ctrlTop = AnimatedSvgPlaybackController();
    final ctrlMid1 = AnimatedSvgPlaybackController();
    final ctrlMid2 = AnimatedSvgPlaybackController();
    final ctrlBot = AnimatedSvgPlaybackController();
    addTearDown(ctrlTop.dispose);
    addTearDown(ctrlMid1.dispose);
    addTearDown(ctrlMid2.dispose);
    addTearDown(ctrlBot.dispose);

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('slot-top'),
                  svgSource: heavySvg('#ef4444', 6),
                  inlineAutoPlay: true,
                  controller: ctrlTop,
                  cacheToDisk: false,
                ),
              ),
              SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('slot-mid-1'),
                  svgSource: heavySvg('#22c55e', 7),
                  inlineAutoPlay: true,
                  controller: ctrlMid1,
                  cacheToDisk: false,
                ),
              ),
              SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('slot-mid-2'),
                  svgSource: heavySvg('#3b82f6', 8),
                  inlineAutoPlay: true,
                  controller: ctrlMid2,
                  cacheToDisk: false,
                ),
              ),
              SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('slot-bot'),
                  svgSource: heavySvg('#a855f7', 9),
                  inlineAutoPlay: true,
                  controller: ctrlBot,
                  cacheToDisk: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    // 等中心 2 个起播，且边缘 2 个通过离屏首帧渲染出 RawImage（绝不留灰框）。
    await waitFor(
      tester,
      () =>
          AnimatedSvgView.debugLiveLeaseCount == 2 &&
          ctrlMid1.isPlaying &&
          ctrlMid2.isPlaying &&
          find
              .descendant(
                of: find.byKey(const ValueKey('slot-top')),
                matching: find.byType(RawImage),
              )
              .evaluate()
              .isNotEmpty &&
          find
              .descendant(
                of: find.byKey(const ValueKey('slot-bot')),
                matching: find.byType(RawImage),
              )
              .evaluate()
              .isNotEmpty,
    );

    expect(ctrlTop.isPlaying, isFalse);
    expect(ctrlBot.isPlaying, isFalse);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('slot-top')),
        matching: find.byType(CustomPaint),
      ),
      findsNothing,
    );
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('slot-bot')),
        matching: find.byType(CustomPaint),
      ),
      findsNothing,
    );

    // 用户手动点播顶部边缘签名：必须立即抢占活体租约起播，同时总活体数严格封顶 2 个。
    ctrlTop.play();
    await waitFor(tester, () => ctrlTop.isPlaying);
    expect(AnimatedSvgView.debugLiveLeaseCount, 2);
    final playingCount = [
      ctrlTop,
      ctrlMid1,
      ctrlMid2,
      ctrlBot,
    ].where((c) => c.isPlaying).length;
    expect(playingCount, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('已持有快照的实例在共享主图清空且同源实例解析期卸载后不会循环参选重解析', (tester) async {
    const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="90" height="40" viewBox="0 0 90 40">
      <rect width="90" height="40" fill="#0ea5e9"/>
      <rect width="12" height="40" fill="#ffffff">
        <animate attributeName="x" values="0;78;0" dur="6s" repeatCount="indefinite"/>
      </rect>
    </svg>''';

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Column(
            children: const [
              SizedBox(
                width: 90,
                child: AnimatedSvgView(
                  key: ValueKey('snap-owner-a'),
                  svgSource: svg,
                  inlineAutoPlay: false,
                  cacheToDisk: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);

    // 清空共享首帧主图与后台 DOM 缓存（模拟内存压力），此时 A 仍持有自己的 _snapshot clone。
    AnimatedSvgView.debugClearFirstFrameCache();
    AnimatedSvgDocumentCache.clear();

    // 挂载同源实例 B 进入离屏首帧参选，随后在解析期卸载 B 触发 resign 通知。
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Column(
            children: const [
              SizedBox(
                width: 90,
                child: AnimatedSvgView(
                  key: ValueKey('snap-owner-a'),
                  svgSource: svg,
                  inlineAutoPlay: false,
                  cacheToDisk: false,
                ),
              ),
              SizedBox(
                width: 90,
                child: AnimatedSvgView(
                  key: ValueKey('snap-owner-b'),
                  svgSource: svg,
                  inlineAutoPlay: false,
                  cacheToDisk: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Column(
            children: const [
              SizedBox(
                width: 90,
                child: AnimatedSvgView(
                  key: ValueKey('snap-owner-a'),
                  svgSource: svg,
                  inlineAutoPlay: false,
                  cacheToDisk: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );

    // 推进几帧让 B 卸载的 resign 微任务充分执行后记录解析计数，再继续推进多轮；
    // A 已持有快照且已解除等待，绝不能触发「当选 -> 早退 -> 辞任」循环导致解析计数持续增长。
    for (var i = 0; i < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }
    final parsesSettled = await tester.runAsync(
      AnimatedSvgDocumentCache.parseCount,
    );
    AnimatedSvgDocumentCache.clear();
    for (var i = 0; i < 10; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }
    final parsesLater = await tester.runAsync(
      AnimatedSvgDocumentCache.parseCount,
    );
    expect(parsesLater, parsesSettled, reason: '已持有快照的实例不得循环参选触发后台解析');
    expect(find.byType(RawImage), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('两张长周期签名占满活体租约时，新挂载命中同尺寸完整共享帧环的第三张仍直接播放', (
    tester,
  ) async {
    const ringSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="20" viewBox="0 0 80 20">
      <rect width="80" height="20" fill="#1e88e5"/>
      <rect width="12" height="20" fill="#ffffff">
        <animate attributeName="x" values="0;68;0" dur="1s" repeatCount="indefinite"/>
      </rect>
    </svg>''';
    String heavySvg(String fill, int durSec) =>
        '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="40" viewBox="0 0 120 40">
      <rect width="120" height="40" fill="$fill"/>
      <rect width="18" height="40" fill="white">
        <animate attributeName="x" values="0;102;0" dur="${durSec}s" repeatCount="indefinite"/>
      </rect>
    </svg>''';

    // 1. 先烤完短循环共享帧环并卸载，使其完整帧环留在缓存中。
    final warmCtrl = AnimatedSvgPlaybackController();
    addTearDown(warmCtrl.dispose);
    await pump(tester, ringSvg, inlineAutoPlay: true, controller: warmCtrl);
    await waitFor(
      tester,
      () =>
          SvgFrameRingCache.debugEntryCount == 1 &&
          SvgFrameRingCache.debugHasCompleteEntry,
    );
    await tester.pumpWidget(const SizedBox.shrink());

    // 2. 挂载 2 张居中长周期签名占满全部 2 个活体租约。
    final ctrlMid1 = AnimatedSvgPlaybackController();
    final ctrlMid2 = AnimatedSvgPlaybackController();
    final ctrlEdgeRing = AnimatedSvgPlaybackController();
    addTearDown(ctrlMid1.dispose);
    addTearDown(ctrlMid2.dispose);
    addTearDown(ctrlEdgeRing.dispose);

    Widget buildScene({required bool includeThird}) => AppWindow(
      home: FluxScaffold(
        body: Column(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            includeThird
                ? SizedBox(
                    width: 80,
                    child: AnimatedSvgView(
                      key: const ValueKey('edge-complete-ring'),
                      svgSource: ringSvg,
                      inlineAutoPlay: true,
                      controller: ctrlEdgeRing,
                      cacheToDisk: false,
                    ),
                  )
                : const SizedBox(height: 20),
            SizedBox(
              width: 120,
              child: AnimatedSvgView(
                key: const ValueKey('heavy-mid-1'),
                svgSource: heavySvg('#22c55e', 7),
                inlineAutoPlay: true,
                controller: ctrlMid1,
                cacheToDisk: false,
              ),
            ),
            SizedBox(
              width: 120,
              child: AnimatedSvgView(
                key: const ValueKey('heavy-mid-2'),
                svgSource: heavySvg('#3b82f6', 8),
                inlineAutoPlay: true,
                controller: ctrlMid2,
                cacheToDisk: false,
              ),
            ),
            const SizedBox(height: 20),
          ],
        ),
      ),
    );

    await tester.pumpWidget(buildScene(includeThird: false));
    await waitFor(
      tester,
      () =>
          AnimatedSvgView.debugLiveLeaseCount == 2 &&
          ctrlMid1.isPlaying &&
          ctrlMid2.isPlaying,
    );

    // 3. 在 2 份活体租约已满的前提下挂载边缘短循环签名：必须直接命中完整共享帧环起播。
    await tester.pumpWidget(buildScene(includeThird: true));
    await waitFor(
      tester,
      () => ctrlMid1.isPlaying && ctrlMid2.isPlaying && ctrlEdgeRing.isPlaying,
    );
    expect(AnimatedSvgView.debugLiveLeaseCount, 2);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('edge-complete-ring')),
        matching: find.byType(RawImage),
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('两张居中有限动画播完自然释放活体租约，边缘循环动画自动接棒播放且有限动画支持手动重播', (
    tester,
  ) async {
    String finiteSvg(String fill) =>
        '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="40" viewBox="0 0 120 40">
      <rect width="120" height="40" fill="$fill"/>
      <rect width="18" height="40" fill="white">
        <animate attributeName="x" from="0" to="102" dur="120ms" repeatCount="1" fill="freeze"/>
      </rect>
    </svg>''';
    const loopSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="40" viewBox="0 0 120 40">
      <rect width="120" height="40" fill="#a855f7"/>
      <rect width="18" height="40" fill="yellow">
        <animate attributeName="x" values="0;102;0" dur="6s" repeatCount="indefinite"/>
      </rect>
    </svg>''';

    final ctrlLoopEdge = AnimatedSvgPlaybackController();
    final ctrlFin1 = AnimatedSvgPlaybackController();
    final ctrlFin2 = AnimatedSvgPlaybackController();
    addTearDown(ctrlLoopEdge.dispose);
    addTearDown(ctrlFin1.dispose);
    addTearDown(ctrlFin2.dispose);

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('edge-loop'),
                  svgSource: loopSvg,
                  inlineAutoPlay: true,
                  controller: ctrlLoopEdge,
                  cacheToDisk: false,
                ),
              ),
              SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('center-finite-1'),
                  svgSource: finiteSvg('#ef4444'),
                  inlineAutoPlay: true,
                  controller: ctrlFin1,
                  cacheToDisk: false,
                ),
              ),
              SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('center-finite-2'),
                  svgSource: finiteSvg('#22c55e'),
                  inlineAutoPlay: true,
                  controller: ctrlFin2,
                  cacheToDisk: false,
                ),
              ),
              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );

    // 等两张居中有限动画播完停驻终态：必须自动释放租约，让边缘循环动画拿到租约起播。
    await waitFor(
      tester,
      () => !ctrlFin1.isPlaying && !ctrlFin2.isPlaying && ctrlLoopEdge.isPlaying,
    );
    expect(AnimatedSvgView.debugLiveLeaseCount, 1);

    // 用户对已结束的有限动画主动点播：重新参选进入播放态。
    ctrlFin1.play();
    await waitFor(tester, () => ctrlFin1.isPlaying);
    expect(AnimatedSvgView.debugLiveLeaseCount, lessThanOrEqualTo(2));

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '含 CSS drop-shadow 与空 filter 的长周期动画在滚动冻结切快照后前景完整不退化为纯背景',
    (tester) async {
      const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <style>
    #scene { filter: drop-shadow(0 4px 8px rgba(0,0,0,0.4)); }
    .mover { animation: sway 12s ease-in-out infinite; }
    @keyframes sway { 0%,100% { transform: translateX(0); } 50% { transform: translateX(6px); } }
  </style>
  <defs>
    <filter id="emptyFilter" x="-25%" y="-25%" width="150%" height="150%"></filter>
  </defs>
  <rect width="120" height="80" fill="#101820"/>
  <g id="scene">
    <rect class="mover" x="12" y="16" width="44" height="48" fill="#ff3b30"/>
    <rect filter="url(#emptyFilter)" x="64" y="16" width="44" height="48" fill="#34c759"/>
  </g>
</svg>''';

      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: 120,
                  child: AnimatedSvgView(
                    svgSource: svg,
                    inlineAutoPlay: true,
                    controller: ctrl,
                    cacheToDisk: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await waitFor(
        tester,
        () => ctrl.isPlaying && AnimatedSvgView.debugFirstFrameCacheCount > 0,
      );

      // 触发持续滚动冻结切到当前帧 RawImage 快照，抽检左右两个前景块中心像素必须仍是红/绿而非背景色。
      ScrollBusySignal.animationFrozenNotifier.value = true;
      await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
      expect(find.byType(RawImage), findsOneWidget);

      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final rgba = await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1.0);
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        final w = image.width;
        final h = image.height;
        image.dispose();
        return (bytes: bytes!.buffer.asUint8List(), w: w, h: h);
      });
      final data = rgba!.bytes;
      final w = rgba.w;
      final h = rgba.h;
      int pixelAt(int x, int y) {
        final idx = (y * w + x) * 4;
        return (data[idx] << 16) | (data[idx + 1] << 8) | data[idx + 2];
      }

      final leftRgb = pixelAt((w * 0.28).round(), h ~/ 2);
      final rightRgb = pixelAt((w * 0.72).round(), h ~/ 2);
      // 左侧红色块（drop-shadow 组内）：R 远大于 G/B；右侧绿色块（空 filter 节点）：G 远大于 R/B。
      expect((leftRgb >> 16) & 0xFF, greaterThan(180));
      expect((leftRgb >> 8) & 0xFF, lessThan(100));
      expect((rightRgb >> 8) & 0xFF, greaterThan(150));
      expect((rightRgb >> 16) & 0xFF, lessThan(100));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '开场全透明淡入动画在活体启动后抓拍的滚动快照仍采样预览时刻而非空白开场帧',
    (tester) async {
      // 前景方块 0..1.2s 从 opacity 0 淡入到 1 并 freeze，背景为深蓝。
      const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#0b1020"/>
  <rect x="20" y="15" width="80" height="50" fill="#ffcc00" opacity="0">
    <animate attributeName="opacity" from="0" to="1" dur="1.2s" repeatCount="1" fill="freeze"/>
  </rect>
</svg>''';

      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: 120,
                  child: AnimatedSvgView(
                    svgSource: svg,
                    inlineAutoPlay: true,
                    controller: ctrl,
                    cacheToDisk: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await waitFor(
        tester,
        () => ctrl.isPlaying && AnimatedSvgView.debugFirstFrameCacheCount > 0,
      );

      // 销毁活体并模拟楼层在滚动冻结期复滑重建（复用刚刚由活体后台烤入的共享预览快照）：
      // 必须第 0 帧直接展示预览时刻（1.2s 亮黄）RawImage 而非 0s 空白深蓝背景。
      ScrollBusySignal.animationFrozenNotifier.value = true;
      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: 120,
                  child: AnimatedSvgView(
                    key: const ValueKey('reused-preview-snapshot'),
                    svgSource: svg,
                    inlineAutoPlay: false,
                    cacheToDisk: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);

      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final center = await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1.0);
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        final w = image.width;
        final h = image.height;
        image.dispose();
        final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
        final u8 = bytes!.buffer.asUint8List();
        return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
      });
      // 预览时刻（1.2s 终态）中央应为亮黄色 (#ffcc00)，而非 0s 空白深蓝背景 (#0b1020)。
      expect(center!.r, greaterThan(200));
      expect(center.g, greaterThan(160));
      expect(center.b, lessThan(60));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('滚动冻结期间新挂载未缓存签名不争租约也不触发离屏烤制，停手解冻后自动补齐活体与边缘快照', (
    tester,
  ) async {
    String heavySvg(String fill, int durSec) =>
        '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="40" viewBox="0 0 120 40">
      <rect width="120" height="40" fill="$fill"/>
      <rect width="18" height="40" fill="white">
        <animate attributeName="x" values="0;102;0" dur="${durSec}s" repeatCount="indefinite"/>
      </rect>
    </svg>''';

    final c1 = AnimatedSvgPlaybackController();
    final c2 = AnimatedSvgPlaybackController();
    final c3 = AnimatedSvgPlaybackController();
    addTearDown(c1.dispose);
    addTearDown(c2.dispose);
    addTearDown(c3.dispose);

    // 模拟处于持续滚动冻结态时，3 张全新未缓存重型签名滑入视口。
    ScrollBusySignal.animationFrozenNotifier.value = true;
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: Column(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('scroll-new-1'),
                  svgSource: heavySvg('#e11d48', 7),
                  inlineAutoPlay: true,
                  controller: c1,
                  cacheToDisk: false,
                ),
              ),
              SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('scroll-new-2'),
                  svgSource: heavySvg('#16a34a', 8),
                  inlineAutoPlay: true,
                  controller: c2,
                  cacheToDisk: false,
                ),
              ),
              SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  key: const ValueKey('scroll-new-3'),
                  svgSource: heavySvg('#2563eb', 9),
                  inlineAutoPlay: true,
                  controller: c3,
                  cacheToDisk: false,
                ),
              ),
            ],
          ),
        ),
      ),
    );
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 25)),
      );
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(AnimatedSvgView.debugLiveLeaseCount, 0);
    expect(AnimatedSvgView.debugFirstFrameCacheCount, 0);
    expect(c1.isPlaying || c2.isPlaying || c3.isPlaying, isFalse);

    // 停手解冻：必须自动按中心优先授出 2 份活体租约起播，并经帧级单槽门控补齐全部 3 张共享快照。
    ScrollBusySignal.animationFrozenNotifier.value = false;
    await waitFor(
      tester,
      () =>
          AnimatedSvgView.debugLiveLeaseCount == 2 &&
          AnimatedSvgView.debugFirstFrameCacheCount == 3 &&
          [c1.isPlaying, c2.isPlaying, c3.isPlaying].where((p) => p).length ==
              2,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    '自闭合空 filter 与成对空 filter 之间夹有可见前景时，滚动冻结切快照后夹层前景完整保留',
    (tester) async {
      const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#101820"/>
  <filter id="selfClosedEmpty"/>
  <rect x="20" y="15" width="80" height="50" fill="#ff3b30">
    <animate attributeName="opacity" values="1;0.95;1" dur="10s" repeatCount="indefinite"/>
  </rect>
  <filter id="pairedEmpty"></filter>
</svg>''';

      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: 120,
                  child: AnimatedSvgView(
                    svgSource: svg,
                    inlineAutoPlay: true,
                    controller: ctrl,
                    cacheToDisk: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await waitFor(
        tester,
        () => ctrl.isPlaying && AnimatedSvgView.debugFirstFrameCacheCount > 0,
      );

      ScrollBusySignal.animationFrozenNotifier.value = true;
      await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
      expect(find.byType(RawImage), findsOneWidget);

      final boundary =
          boundaryKey.currentContext!.findRenderObject()!
              as RenderRepaintBoundary;
      final center = await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 1.0);
        final bytes = await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        final w = image.width;
        final h = image.height;
        image.dispose();
        final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
        final u8 = bytes!.buffer.asUint8List();
        return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
      });
      // 夹在自闭合空 filter 与成对空 filter 之间的红色前景块必须完整保留。
      expect(center!.r, greaterThan(180));
      expect(center.g, lessThan(100));
      expect(center.b, lessThan(100));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '滚动冻结期间离屏首帧生成者卸载，同源已就绪等待者在停手解冻后自动接手生成快照',
    (tester) async {
      const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="50" viewBox="0 0 120 50">
  <rect width="120" height="50" fill="#0f766e"/>
  <rect x="0" y="10" width="24" height="30" fill="#facc15">
    <animate attributeName="x" values="0;96;0" dur="9s" repeatCount="indefinite"/>
  </rect>
</svg>''';

      // key 必须挂在 Column 直接子项上，确保删除 A 后 B 复用原 State 而非重建。
      const keyA = ValueKey('frozen-producer-a');
      const keyB = ValueKey('frozen-waiter-b');
      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Column(
              children: const [
                SizedBox(
                  key: keyA,
                  width: 120,
                  child: AnimatedSvgView(
                    svgSource: svg,
                    inlineAutoPlay: false,
                    cacheToDisk: false,
                  ),
                ),
                SizedBox(
                  key: keyB,
                  width: 120,
                  child: AnimatedSvgView(
                    svgSource: svg,
                    inlineAutoPlay: false,
                    cacheToDisk: false,
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      final waiterStateBefore = tester.state(
        find.descendant(
          of: find.byKey(keyB),
          matching: find.byType(AnimatedSvgView),
        ),
      );

      // 推进 FakeAsync 过 180ms arm 延迟：A 当选并启动后台解析，B 竞选落空但已进入 _electArmed=true；
      // 未进入真实事件循环前 A 尚未写入共享首帧。
      await tester.pump(const Duration(milliseconds: 200));
      expect(AnimatedSvgView.debugFirstFrameCacheCount, 0);

      // 进入滚动冻结并卸载原生成者 A，仅保留同源等待者 B；A 的 resign 通知在冻结期到达 B。
      ScrollBusySignal.animationFrozenNotifier.value = true;
      await tester.pumpWidget(
        const AppWindow(
          home: FluxScaffold(
            body: Column(
              children: [
                SizedBox(
                  key: keyB,
                  width: 120,
                  child: AnimatedSvgView(
                    svgSource: svg,
                    inlineAutoPlay: false,
                    cacheToDisk: false,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      final waiterStateAfter = tester.state(
        find.descendant(
          of: find.byKey(keyB),
          matching: find.byType(AnimatedSvgView),
        ),
      );
      expect(
        identical(waiterStateAfter, waiterStateBefore),
        isTrue,
        reason: '卸载生成者 A 后必须复用原等待者 B 的同一 State 实例',
      );
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(AnimatedSvgView.debugFirstFrameCacheCount, 0);
      expect(find.byType(RawImage), findsNothing);

      // 停手解冻：原 B 必须立刻从 _electArmed 等待态唤醒接手生成并展示 RawImage，绝不永久灰框。
      ScrollBusySignal.animationFrozenNotifier.value = false;
      await waitFor(
        tester,
        () =>
            AnimatedSvgView.debugFirstFrameCacheCount == 1 &&
            find.byType(RawImage).evaluate().isNotEmpty,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '有限动画自然播完停驻终态后，滚动冻结再解冻必须恢复终态画面而非停留在预览快照',
    (tester) async {
      // 第一段 0..100ms 将 svgPreviewTime 锚定在 100ms（红色预览快照）；
      // 第二段 begin=2.1s（>2s 不参与开场预览采样）在 2.15s 时让顶层绿块淡入并 freeze 停驻绿色终态。
      const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#101820"/>
  <rect x="15" y="15" width="90" height="50" fill="#ff2222">
    <animate attributeName="fill-opacity" from="1" to="1" begin="0ms" dur="100ms" repeatCount="1" fill="freeze"/>
  </rect>
  <rect x="15" y="15" width="90" height="50" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" from="0" to="1" begin="2100ms" dur="50ms" repeatCount="1" fill="freeze"/>
  </rect>
</svg>''';

      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      Future<({int r, int g, int b})> sampleCenter() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: 120,
                  child: AnimatedSvgView(
                    svgSource: svg,
                    inlineAutoPlay: true,
                    controller: ctrl,
                    cacheToDisk: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      // 等待开场快照生成并继续推进直到有限动画自然停驻终态。
      await waitFor(
        tester,
        () => ctrl.isPlaying && AnimatedSvgView.debugFirstFrameCacheCount > 0,
      );
      await waitFor(tester, () => !ctrl.isPlaying);
      await tester.pump(const Duration(milliseconds: 16));

      final settledRgb = await sampleCenter();
      expect(settledRgb.g, greaterThan(150), reason: '终态画面应为亮绿色');
      expect(settledRgb.r, lessThan(100));

      // 滚动冻结起手（0ms）：原地定格绿色终态，绝不闪回开场红色首帧！
      ScrollBusySignal.animationFrozenNotifier.value = true;
      await tester.pump();
      final instantFrozenRgb = await sampleCenter();
      expect(instantFrozenRgb.g, greaterThan(150), reason: '起手滑动不得闪回开场红色首帧');
      expect(instantFrozenRgb.r, lessThan(100));

      // 持续滚动超过 80ms：无缝升级为当前终态（绿色）单纹理 RawImage 卸载矢量重绘，依然保持亮绿！
      await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
      expect(find.byType(RawImage), findsOneWidget);
      final frozenRgb = await sampleCenter();
      expect(frozenRgb.g, greaterThan(150), reason: '持续滚动降维为单纹理 RawImage 后仍必须保持绿色终态');
      expect(frozenRgb.r, lessThan(100));

      // 停手解冻：全程保持绿色终态，绝不退回开场红色首帧。
      ScrollBusySignal.animationFrozenNotifier.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final restoredRgb = await sampleCenter();
      expect(restoredRgb.g, greaterThan(150), reason: '解冻后必须保持绿色终态画面');
      expect(restoredRgb.r, lessThan(100));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '离屏管线失败回退 _capture 路径在滚动冻结期间推迟截帧，停手解冻后恢复截帧且无异常',
    (tester) async {
      // 确定性强制离屏管线抛错，进入 _offscreenFailed -> _capture() 回退截帧路径。
      AnimatedSvgView.debugForceOffscreenFailure = true;
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" width="120" height="60" viewBox="0 0 120 60">'
          '<rect width="120" height="60" fill="#2563eb"/>'
          '</svg>';

      await tester.pumpWidget(
        const AppWindow(
          home: FluxScaffold(
            body: Center(
              child: SizedBox(
                width: 120,
                child: AnimatedSvgView(
                  svgSource: svg,
                  inlineAutoPlay: false,
                  cacheToDisk: false,
                ),
              ),
            ),
          ),
        ),
      );

      // 1. 先切入滚动冻结再推进 arm，使 _runOffscreenPipeline 确定性失败并进入 _capture() 回退分支；
      // 显式等待并断言 _capture() 已实际命中冻结早退分支（非解析尚未返回所致）。
      await tester.pump(const Duration(milliseconds: 200));
      ScrollBusySignal.animationFrozenNotifier.value = true;
      await waitFor(
        tester,
        () => AnimatedSvgView.debugCaptureFrozenDeferrals >= 1,
      );
      // 冻结期间 _capture() 必须推迟，绝不绕过冻结把快照写进缓存。
      expect(AnimatedSvgView.debugCaptureExecutions, 0);
      expect(AnimatedSvgView.debugFirstFrameCacheCount, 0);

      // 2. 停手解冻：_onScrollFrozenChanged 触发恢复截帧，确认真实走过 _capture() 并展示 RawImage。
      ScrollBusySignal.animationFrozenNotifier.value = false;
      await waitFor(
        tester,
        () =>
            AnimatedSvgView.debugCaptureExecutions == 1 &&
            AnimatedSvgView.debugFirstFrameCacheCount == 1 &&
            find.byType(RawImage).evaluate().isNotEmpty,
      );

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '用户手动暂停在区别于预览帧的时刻后，滚动冻结再解冻必须恢复暂停帧且时钟保持停止',
    (tester) async {
      // 4s 长循环（不走短循环帧环）：svgPreviewTime 取中点 2s（绿块 opacity=1 纯绿）；
      // 开场 0..1.2s 绿块 opacity=0 显示底层红块（纯红）。
      const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#101820"/>
  <rect x="15" y="15" width="90" height="50" fill="#ff2222"/>
  <rect x="15" y="15" width="90" height="50" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0;0" keyTimes="0;0.3;0.35;0.7;0.75;1" dur="4s" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      Future<({int r, int g, int b})> sampleCenter() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Center(
              child: RepaintBoundary(
                key: boundaryKey,
                child: SizedBox(
                  width: 120,
                  child: AnimatedSvgView(
                    svgSource: svg,
                    inlineAutoPlay: true,
                    controller: ctrl,
                    cacheToDisk: false,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      // 等待活体起播并烤出预览快照（2s 中点 = 纯绿），趁开场仍在红色阶段立即手动暂停。
      await waitFor(
        tester,
        () => ctrl.isPlaying && AnimatedSvgView.debugFirstFrameCacheCount > 0,
      );
      ctrl.pause();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(ctrl.isPlaying, isFalse);

      final pausedRgb = await sampleCenter();
      expect(pausedRgb.r, greaterThan(180), reason: '用户暂停帧应为开场纯红色');
      expect(pausedRgb.g, lessThan(100));

      // 滚动冻结起手（0ms）：原地定格暂停红帧，绝不闪回 2s 绿色预览快照！
      ScrollBusySignal.animationFrozenNotifier.value = true;
      await tester.pump();
      final instantFrozenRgb = await sampleCenter();
      expect(instantFrozenRgb.r, greaterThan(180), reason: '手动暂停后起手滑动绝不得闪回预览绿帧');
      expect(instantFrozenRgb.g, lessThan(100));

      // 持续滚动超过 80ms：无缝升级为当前暂停帧（纯红）RawImage，依然严格保持纯红！
      await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
      expect(find.byType(RawImage), findsOneWidget);
      final frozenRgb = await sampleCenter();
      expect(frozenRgb.r, greaterThan(180), reason: '持续滚动降维后仍必须保持用户暂停的纯红色帧');
      expect(frozenRgb.g, lessThan(100));

      // 停手解冻：保持用户暂停的纯红画面且时钟保持停止。
      ScrollBusySignal.animationFrozenNotifier.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(ctrl.isPlaying, isFalse);
      final restoredRgb = await sampleCenter();
      expect(restoredRgb.r, greaterThan(180), reason: '解冻后必须保持用户暂停的红色帧');
      expect(restoredRgb.g, lessThan(100));

      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(ctrl.isPlaying, isFalse, reason: '解冻不应重新启动已手动暂停的播放时钟');

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '活体租约在解析挂载期间快速收回再授予时不重复挂载，且换源时过期挂载结果立即释放',
    (tester) async {
      const svgA = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="50" viewBox="0 0 120 50">
  <rect width="120" height="50" fill="#1e293b"/>
  <rect x="0" y="10" width="24" height="30" fill="#38bdf8">
    <animate attributeName="x" values="0;96;0" dur="8s" repeatCount="indefinite"/>
  </rect>
</svg>''';
      const svgB = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="50" viewBox="0 0 120 50">
  <rect width="120" height="50" fill="#0f766e"/>
  <rect x="0" y="10" width="24" height="30" fill="#fbbf24">
    <animate attributeName="x" values="0;96;0" dur="7s" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      Widget buildView(String source) => AppWindow(
        home: FluxScaffold(
          body: Center(
            child: SizedBox(
              width: 120,
              child: AnimatedSvgView(
                key: const ValueKey('lease-bounce-view'),
                svgSource: source,
                inlineAutoPlay: true,
                controller: ctrl,
                cacheToDisk: false,
              ),
            ),
          ),
        ),
      );

      // 1. 租约授予后触发首次 _mountPlayer() 并挂起在后台解析；
      // 期间快速收回租约再重新授予，必须复用在途挂载、绝不启动第二次并发挂载。
      await tester.pumpWidget(buildView(svgA));
      await tester.pump(const Duration(milliseconds: 140));
      expect(AnimatedSvgView.debugMountPlayerStarts, 1);
      expect(ctrl.isPlaying, isFalse);

      ctrl.pause();
      ctrl.play();
      await tester.pump(const Duration(milliseconds: 140));
      expect(
        AnimatedSvgView.debugMountPlayerStarts,
        1,
        reason: '同源挂载在途时，租约快速收回再授予不得启动第二次重复挂载',
      );
      await waitFor(tester, () => ctrl.isPlaying);
      expect(AnimatedSvgView.debugMountPlayerStarts, 1);

      // 2. 切到新源并触发挂载在途时再次切换（验证 _mountEpoch 显式 dispose 过期文档）。
      await tester.pumpWidget(const SizedBox.shrink());
      AnimatedSvgView.debugMountPlayerStarts = 0;
      AnimatedSvgView.debugDiscardedStaleMountCount = 0;
      await tester.pumpWidget(buildView(svgA));
      await tester.pump(const Duration(milliseconds: 140));
      expect(AnimatedSvgView.debugMountPlayerStarts, 1);
      await tester.pumpWidget(buildView(svgB));
      await waitFor(
        tester,
        () =>
            ctrl.isPlaying &&
            AnimatedSvgView.debugDiscardedStaleMountCount >= 1,
      );
      expect(AnimatedSvgView.debugDiscardedStaleMountCount, 1);

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '用户手动暂停在区别于预览帧的时刻后，同一 State 离屏超过 5 秒释放 DOM 再滚回仍保留暂停帧且保持暂停',
    (tester) async {
      // 4s 长循环：预览快照（2s 中点）为纯绿；开场 0..1.2s 为纯红。
      const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#101820"/>
  <rect x="15" y="15" width="90" height="50" fill="#ff2222"/>
  <rect x="15" y="15" width="90" height="50" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0;0" keyTimes="0;0.3;0.35;0.7;0.75;1" dur="4s" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final scrollController = ScrollController();
      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(scrollController.dispose);
      addTearDown(ctrl.dispose);

      Future<({int r, int g, int b})> sampleCenter() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: SingleChildScrollView(
              controller: scrollController,
              child: Column(
                children: [
                  RepaintBoundary(
                    key: boundaryKey,
                    child: SizedBox(
                      width: 120,
                      child: AnimatedSvgView(
                        key: const ValueKey('offscreen-paused-svg'),
                        svgSource: svg,
                        inlineAutoPlay: true,
                        controller: ctrl,
                        cacheToDisk: false,
                      ),
                    ),
                  ),
                  const SizedBox(height: 2000),
                ],
              ),
            ),
          ),
        ),
      );

      await waitFor(
        tester,
        () => ctrl.isPlaying && AnimatedSvgView.debugFirstFrameCacheCount > 0,
      );
      ctrl.pause();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(ctrl.isPlaying, isFalse);

      final stateBefore = tester.state(find.byType(AnimatedSvgView));
      final pausedRgb = await sampleCenter();
      expect(pausedRgb.r, greaterThan(180), reason: '离屏前暂停帧应为纯红');
      expect(pausedRgb.g, lessThan(100));

      // 滚出视口超过 5 秒，触发离屏释放定时器（抓拍暂停红帧私有快照并释放活体 DOM）。
      scrollController.jumpTo(1500);
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }

      // 滚回顶部可见，确认仍是同一 State、DOM 已切为私有暂停快照（RawImage）且中心像素保持纯红而非绿预览帧。
      ScrollBusySignal.animationFrozenNotifier.value = true;
      scrollController.jumpTo(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      ScrollBusySignal.animationFrozenNotifier.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      final stateAfter = tester.state(find.byType(AnimatedSvgView));
      expect(identical(stateAfter, stateBefore), isTrue);
      expect(ctrl.isPlaying, isFalse);
      expect(find.byType(RawImage), findsOneWidget);

      final returnedRgb = await sampleCenter();
      expect(returnedRgb.r, greaterThan(180), reason: '离屏释放后滚回必须保留用户暂停的红帧');
      expect(returnedRgb.g, lessThan(100));

      // 真实派发系统内存压力并显式强制同一 Element 重新执行 build()：
      // 仅依赖冻结/解冻在 DOM 已释放时可能跳过 setState，必须强制标记脏节点重建才能证明 build() 仍选中红色暂停快照。
      tester.binding.handleMemoryPressure();
      expect(AnimatedSvgView.debugFirstFrameCacheCount, 0);
      expect(ctrl.debugHasPlayerDoc, isFalse);
      final svgElement = tester.element(find.byType(AnimatedSvgView));
      svgElement.markNeedsBuild();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        identical(tester.state(find.byType(AnimatedSvgView)), stateBefore),
        isTrue,
      );
      expect(ctrl.isPlaying, isFalse);
      expect(find.byType(RawImage), findsOneWidget);
      final afterMemPressureRgb = await sampleCenter();
      expect(
        afterMemPressureRgb.r,
        greaterThan(180),
        reason: '系统内存压力后强制重建同一 State，私有暂停红帧必须保留不得退回绿色预览帧',
      );
      expect(afterMemPressureRgb.g, lessThan(100));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '未烤完的短循环帧环在手动暂停且无共享快照时，离屏超过 5 秒必须释放 DOM 并在滚回后保留暂停帧像素',
    (tester) async {
      // 80x20、1.6s 短循环自动走帧环路径（跳过共享 _snapshot 抓拍）：开场红，后半段绿。
      const badgeSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="20" viewBox="0 0 80 20">
  <rect width="80" height="20" fill="#ff2222"/>
  <rect width="80" height="20" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0" keyTimes="0;0.45;0.5;0.9;1" dur="1.6s" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final scrollController = ScrollController();
      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(scrollController.dispose);
      addTearDown(ctrl.dispose);

      Future<({int r, int g, int b})> sampleCenter() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: SingleChildScrollView(
              controller: scrollController,
              child: Column(
                children: [
                  RepaintBoundary(
                    key: boundaryKey,
                    child: SizedBox(
                      width: 80,
                      child: AnimatedSvgView(
                        key: const ValueKey('offscreen-paused-ring-svg'),
                        svgSource: badgeSvg,
                        inlineAutoPlay: true,
                        controller: ctrl,
                        cacheToDisk: false,
                      ),
                    ),
                  ),
                  const SizedBox(height: 2000),
                ],
              ),
            ),
          ),
        ),
      );

      // 等帧环首帧刚出、整环尚未烤完且 DOM 仍驻留时立即手动暂停（此时无共享 _snapshot）。
      await waitFor(
        tester,
        () =>
            ctrl.isPlaying &&
            ctrl.debugHasPlayerDoc &&
            find.byType(RawImage).evaluate().isNotEmpty &&
            !SvgFrameRingCache.debugHasCompleteEntry,
      );
      ctrl.pause();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(ctrl.isPlaying, isFalse);
      expect(AnimatedSvgView.debugFirstFrameCacheCount, 0);
      expect(ctrl.debugHasPlayerDoc, isTrue);

      final stateBefore = tester.state(find.byType(AnimatedSvgView));
      final pausedRgb = await sampleCenter();
      expect(pausedRgb.r, greaterThan(180), reason: '暂停前帧环首帧应为纯红');
      expect(pausedRgb.g, lessThan(100));

      // 滚出视口超过 5 秒：即使没有共享 _snapshot 且 _wantsPlay == false，也必须克隆保留暂停帧并释放 DOM。
      scrollController.jumpTo(1500);
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(
        ctrl.debugHasPlayerDoc,
        isFalse,
        reason: '未烤完帧环手动暂停离屏超过 5 秒后必须释放重型 DOM',
      );

      // 滚回顶部可见，确认仍是同一 State、DOM 已释放、保持暂停且中心像素为暂停时的红帧。
      scrollController.jumpTo(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(identical(tester.state(find.byType(AnimatedSvgView)), stateBefore), isTrue);
      expect(ctrl.debugHasPlayerDoc, isFalse);
      expect(ctrl.isPlaying, isFalse);

      final returnedRgb = await sampleCenter();
      expect(returnedRgb.r, greaterThan(180), reason: '滚回后必须保留暂停红帧');
      expect(returnedRgb.g, lessThan(100));

      // 即使帧环随后被内存压力淘汰，私有 _pausedSnapshot 仍能兜底保持红帧不闪灰。
      SvgFrameRingCache.clear();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      final afterRingEvictRgb = await sampleCenter();
      expect(afterRingEvictRgb.r, greaterThan(180));
      expect(afterRingEvictRgb.g, lessThan(100));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '双实例共享帧环时，实例 1 手动暂停后即使实例 2 补齐不同颜色槽位且实例 1 离屏滚回，暂停像素仍不被替换',
    (tester) async {
      // 80x20、600ms 短循环帧环（仅 12 槽，快速烤满）：开场 0..45% 纯红，后半段 50..95% 纯绿。
      const badgeSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="20" viewBox="0 0 80 20">
  <rect width="80" height="20" fill="#ff2222"/>
  <rect width="80" height="20" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0" keyTimes="0;0.45;0.5;0.95;1" dur="600ms" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final scrollController = ScrollController();
      final boundaryKey1 = GlobalKey();
      final boundaryKey2 = GlobalKey();
      final ctrl1 = AnimatedSvgPlaybackController();
      final ctrl2 = AnimatedSvgPlaybackController();
      addTearDown(scrollController.dispose);
      addTearDown(ctrl1.dispose);
      addTearDown(ctrl2.dispose);

      Future<({int r, int g, int b})> sampleCenter(GlobalKey key) async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Column(
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    controller: scrollController,
                    child: Column(
                      children: [
                        RepaintBoundary(
                          key: boundaryKey1,
                          child: SizedBox(
                            width: 80,
                            child: AnimatedSvgView(
                              key: const ValueKey('shared-ring-inst-1'),
                              svgSource: badgeSvg,
                              inlineAutoPlay: true,
                              controller: ctrl1,
                              cacheToDisk: false,
                            ),
                          ),
                        ),
                        const SizedBox(height: 2000),
                      ],
                    ),
                  ),
                ),
                // 实例 2 始终保持可见并继续播放，负责在实例 1 暂停后补齐共享帧环含绿色在内的所有槽位。
                RepaintBoundary(
                  key: boundaryKey2,
                  child: SizedBox(
                    width: 80,
                    child: AnimatedSvgView(
                      key: const ValueKey('shared-ring-inst-2'),
                      svgSource: badgeSvg,
                      inlineAutoPlay: true,
                      controller: ctrl2,
                      cacheToDisk: false,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );

      // 1. 等待实例 1 首帧（纯红）出现、整套帧环尚未烤完时立刻手动暂停实例 1。
      await waitFor(
        tester,
        () =>
            ctrl1.isPlaying &&
            find
                .descendant(
                  of: find.byKey(boundaryKey1),
                  matching: find.byType(RawImage),
                )
                .evaluate()
                .isNotEmpty &&
            !SvgFrameRingCache.debugHasCompleteEntry,
      );
      ctrl1.pause();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(ctrl1.isPlaying, isFalse);

      final state1Before = tester.state(
        find.byKey(const ValueKey('shared-ring-inst-1')),
      );
      final pausedRgb = await sampleCenter(boundaryKey1);
      expect(pausedRgb.r, greaterThan(180), reason: '实例 1 暂停瞬间应为纯红');
      expect(pausedRgb.g, lessThan(100));

      // 2. 让持续播放的实例 2 烤满共享帧环（明确观察到实例 2 展示绿色槽位且整环完成）。
      var inst2SawGreen = false;
      for (var i = 0; i < 260 && !(inst2SawGreen && SvgFrameRingCache.debugHasCompleteEntry); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 16)),
        );
        await tester.pump(const Duration(milliseconds: 16));
        if (!inst2SawGreen &&
            find
                .descendant(
                  of: find.byKey(boundaryKey2),
                  matching: find.byType(RawImage),
                )
                .evaluate()
                .isNotEmpty) {
          final rgb2 = await sampleCenter(boundaryKey2);
          if (rgb2.g > 150 && rgb2.r < 100) {
            inst2SawGreen = true;
          }
        }
      }
      expect(ctrl2.isPlaying, isTrue);
      expect(SvgFrameRingCache.debugHasCompleteEntry, isTrue);
      expect(inst2SawGreen, isTrue, reason: '实例 2 应已烤出并展示绿色槽位');
      expect(ctrl1.isPlaying, isFalse);

      final afterInst2BakedRgb = await sampleCenter(boundaryKey1);
      expect(
        afterInst2BakedRgb.r,
        greaterThan(180),
        reason: '实例 2 补齐绿色槽位并广播后，实例 1 暂停画面不得被替换',
      );
      expect(afterInst2BakedRgb.g, lessThan(100));

      // 3. 将实例 1 滚离视口超过 5 秒再滚回，同一 State 仍严格保持红帧且 DOM 已释放。
      scrollController.jumpTo(1500);
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      await tester.pump();
      expect(ctrl1.debugHasPlayerDoc, isFalse);

      scrollController.jumpTo(0);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(
        identical(
          tester.state(find.byKey(const ValueKey('shared-ring-inst-1'))),
          state1Before,
        ),
        isTrue,
      );
      expect(ctrl1.isPlaying, isFalse);
      final afterReturnRgb = await sampleCenter(boundaryKey1);
      expect(afterReturnRgb.r, greaterThan(180), reason: '离屏滚回后仍必须保持暂停时的红帧');
      expect(afterReturnRgb.g, lessThan(100));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '双实例帧环在首个位图尚未就绪前手动暂停实例 1，待实例 2 烤满释放 DOM 后实例 1 仍精确保留暂停红帧不退回占位',
    (tester) async {
      const badgeSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="20" viewBox="0 0 80 20">
  <rect width="80" height="20" fill="#ff2222"/>
  <rect width="80" height="20" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0" keyTimes="0;0.45;0.5;0.95;1" dur="600ms" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final boundaryKey1 = GlobalKey();
      final ctrl1 = AnimatedSvgPlaybackController();
      final ctrl2 = AnimatedSvgPlaybackController();
      addTearDown(ctrl1.dispose);
      addTearDown(ctrl2.dispose);

      Future<({int r, int g, int b})> sampleCenter(GlobalKey key) async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Column(
              children: [
                RepaintBoundary(
                  key: boundaryKey1,
                  child: SizedBox(
                    width: 80,
                    child: AnimatedSvgView(
                      key: const ValueKey('pre-ring-pause-inst-1'),
                      svgSource: badgeSvg,
                      inlineAutoPlay: true,
                      controller: ctrl1,
                      cacheToDisk: false,
                    ),
                  ),
                ),
                SizedBox(
                  width: 80,
                  child: AnimatedSvgView(
                    key: const ValueKey('pre-ring-pause-inst-2'),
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

      // 1. 监听 controller 状态变化：在 _mountPlayer() 刚进入 isPlaying 且刚提交首个异步 toImage
      // （尚未返回、_ringFrameImage 仍为空）的同一同步时机立即暂停实例 1！
      var pausedBeforeFirstRingImage = false;
      void onCtrl1Changed() {
        if (!pausedBeforeFirstRingImage &&
            ctrl1.isPlaying &&
            ctrl1.debugHasPlayerDoc) {
          pausedBeforeFirstRingImage = true;
          ctrl1.pause();
        }
      }
      ctrl1.addListener(onCtrl1Changed);
      addTearDown(() => ctrl1.removeListener(onCtrl1Changed));

      await waitFor(tester, () => pausedBeforeFirstRingImage);
      final rawImage1 = find.descendant(
        of: find.byKey(boundaryKey1),
        matching: find.byType(RawImage),
      );
      expect(
        rawImage1,
        findsNothing,
        reason: '必须在首个帧环位图 toImage 尚未返回前触发暂停以覆盖该竞态窗口',
      );
      expect(ctrl1.isPlaying, isFalse);

      // 2. 等待实例 2 持续播放并将共享帧环全部槽位烤满（触发实例 1 释放 DOM）。
      await waitFor(
        tester,
        () => ctrl2.isPlaying && SvgFrameRingCache.debugHasCompleteEntry,
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));

      // 3. 实例 1 已释放重型 DOM，且绝不退回灰框占位：自动从完整帧环提取暂停时刻红帧锁入 RawImage。
      expect(ctrl1.isPlaying, isFalse);
      expect(ctrl1.debugHasPlayerDoc, isFalse);
      expect(rawImage1, findsOneWidget);
      final rgb1 = await sampleCenter(boundaryKey1);
      expect(rgb1.r, greaterThan(180), reason: '整环完成后实例 1 必须精确保留暂停红帧，绝不退回占位或变绿');
      expect(rgb1.g, lessThan(100));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '晚到的前台帧环烤帧提交时由监听器按当前播放时刻选帧，绝不把已走到绿槽的画面倒拨回旧红槽',
    (tester) async {
      // 2000ms 周期短循环帧环：前 360ms 为纯红，440ms~1920ms 为宽达 1.48s 的纯绿窗口。
      const badgeSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="20" viewBox="0 0 80 20">
  <rect width="80" height="20" fill="#ff2222"/>
  <rect width="80" height="20" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0" keyTimes="0;0.18;0.22;0.96;1" dur="2000ms" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final boundaryKey1 = GlobalKey();
      final ctrl1 = AnimatedSvgPlaybackController();
      final ctrl2 = AnimatedSvgPlaybackController();
      addTearDown(ctrl1.dispose);
      addTearDown(ctrl2.dispose);

      final slot0Hooked = Completer<void>();
      final releaseLateSlot0 = Completer<void>();
      var interceptedSlot0 = false;
      AnimatedSvgView.debugBeforeRingCommit = (int slot) async {
        if (slot == 0 && !interceptedSlot0) {
          interceptedSlot0 = true;
          if (!slot0Hooked.isCompleted) slot0Hooked.complete();
          await releaseLateSlot0.future;
        }
      };

      Future<({int r, int g, int b})> sampleCenter(GlobalKey key) async {
        final boundary =
            key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      try {
        await tester.pumpWidget(
          AppWindow(
            home: FluxScaffold(
              body: Column(
                children: [
                  RepaintBoundary(
                    key: boundaryKey1,
                    child: SizedBox(
                      width: 80,
                      child: AnimatedSvgView(
                        key: const ValueKey('late-bake-inst-1'),
                        svgSource: badgeSvg,
                        inlineAutoPlay: true,
                        controller: ctrl1,
                        cacheToDisk: false,
                      ),
                    ),
                  ),
                  SizedBox(
                    width: 80,
                    child: AnimatedSvgView(
                      key: const ValueKey('late-bake-inst-2'),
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

        // 1. 确认实例 1 发起的 slot 0（红帧）已在 toImage 后、commitFrame 前被挂起。
        await waitFor(tester, () => slot0Hooked.isCompleted);

        // 2. 推进至纯绿窗口（> 500ms）且实例 1 已显示共享帧环中的纯绿槽位。
        var inst1ShowingGreen = false;
        for (var i = 0; i < 160 && !inst1ShowingGreen; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (find
              .descendant(
                of: find.byKey(boundaryKey1),
                matching: find.byType(RawImage),
              )
              .evaluate()
              .isNotEmpty) {
            final rgb = await sampleCenter(boundaryKey1);
            if (rgb.g > 150 && rgb.r < 100) {
              inst1ShowingGreen = true;
            }
          }
        }
        expect(inst1ShowingGreen, isTrue, reason: '放行晚到的红槽前，实例 1 必须已进入并展示绿色槽位');

        // 3. 放行晚到的 slot 0（红帧）commitFrame，画面必须由 _onRingUpdated 按当前时刻保留绿槽。
        releaseLateSlot0.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
        final afterLateCommitRgb = await sampleCenter(boundaryKey1);
        expect(
          afterLateCommitRgb.g,
          greaterThan(150),
          reason: '晚到的 slot 0 红帧提交不得把当前绿色画面倒拨回旧槽位',
        );
        expect(afterLateCommitRgb.r, lessThan(100));
      } finally {
        if (!releaseLateSlot0.isCompleted) releaseLateSlot0.complete();
        AnimatedSvgView.debugBeforeRingCommit = null;
      }

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '系统内存压力清理预览与 DOM 仅保留暂停快照后，同 URL 刷新过渡帧保留暂停红帧不闪回占位',
    (tester) async {
      const redSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#ff2222"/>
  <rect width="120" height="80" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1" keyTimes="0;0.1;0.2;1" dur="6s" repeatCount="indefinite"/>
  </rect>
</svg>''';
      const blueSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#2244ff"/>
  <rect width="120" height="80" fill="#2244ff" opacity="0.5">
    <animate attributeName="opacity" values="0.5;1;0.5" dur="6s" repeatCount="indefinite"/>
  </rect>
</svg>''';

      const sharedUrl = 'https://example.test/mem-pressure-same-url-refresh.svg';
      final scrollController = ScrollController();
      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(scrollController.dispose);
      addTearDown(ctrl.dispose);

      var activeSource = redSvg;
      var activeInlineAutoPlay = true;
      late StateSetter updateTree;

      Future<({int r, int g, int b})> sampleCenter() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                updateTree = setState;
                return SingleChildScrollView(
                  controller: scrollController,
                  child: Column(
                    children: [
                      RepaintBoundary(
                        key: boundaryKey,
                        child: SizedBox(
                          width: 120,
                          child: AnimatedSvgView(
                            key: const ValueKey('mem-refresh-svg'),
                            svgSource: activeSource,
                            sourceUrl: sharedUrl,
                            inlineAutoPlay: activeInlineAutoPlay,
                            controller: ctrl,
                            cacheToDisk: false,
                          ),
                        ),
                      ),
                      const SizedBox(height: 2000),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );

      await waitFor(
        tester,
        () => ctrl.isPlaying && AnimatedSvgView.debugFirstFrameCacheCount > 0,
      );
      ctrl.pause();
      await tester.pump();
      scrollController.jumpTo(1500);
      await tester.pump();
      await tester.pump(const Duration(seconds: 6));
      for (var i = 0; i < 6; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      scrollController.jumpTo(0);
      await tester.pump();
      expect(ctrl.debugHasPlayerDoc, isFalse);

      // 派发真实系统内存压力：仅保留 _pausedSnapshot 红帧。
      tester.binding.handleMemoryPressure();
      expect(AnimatedSvgView.debugFirstFrameCacheCount, 0);
      expect(ctrl.debugHasPlayerDoc, isFalse);

      // 同 sourceUrl 更新 svgSource：过渡帧必须优先克隆 _pausedSnapshot 红帧，绝不闪回灰框占位！
      updateTree(() {
        activeSource = blueSvg;
        activeInlineAutoPlay = false;
      });
      await tester.pump();
      expect(
        find.byType(RawImage),
        findsOneWidget,
        reason: '内存压力后同 URL 刷新过渡帧必须保留原暂停快照，绝不闪回灰框占位',
      );
      final transitionRgb = await sampleCenter();
      expect(transitionRgb.r, greaterThan(180));
      expect(transitionRgb.g, lessThan(100));
      expect(transitionRgb.b, lessThan(100));

      // 待新源首帧就绪后切为蓝色新图。
      await waitFor(
        tester,
        () => AnimatedSvgView.debugFirstFrameCacheCount > 0,
      );
      await tester.pump();
      final finalRgb = await sampleCenter();
      expect(finalRgb.b, greaterThan(180), reason: '新源首帧就绪后应平滑切换为新版本蓝图');
      expect(finalRgb.r, lessThan(100));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '活体播到非首帧后，起手滑动、持续滚动升级单纹理、松手续播全程不闪回预览快照；关闭自动播放后反复滑动纹丝不动',
    (tester) async {
      // 6s 长周期（不走帧环）：
      // - 0..0.15s 纯红，0.24..2.2s 纯绿，2.5..6s（含 svgPreviewTime=3s）纯蓝！
      // 因此共享预览快照 _snapshot 为纯蓝，进入纯绿阶段后若滑动错切 _snapshot 会立刻暴露为蓝色。
      const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#ff2222"/>
  <rect width="120" height="80" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0;0" keyTimes="0;0.03;0.04;0.38;0.40;1" dur="6s" repeatCount="indefinite"/>
  </rect>
  <rect width="120" height="80" fill="#2244ff" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1" keyTimes="0;0.40;0.42;1" dur="6s" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      var autoPlayEnabled = true;
      late StateSetter updateAutoPlay;

      Future<({int r, int g, int b})> sampleCenter() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) {
                  updateAutoPlay = setState;
                  return RepaintBoundary(
                    key: boundaryKey,
                    child: SizedBox(
                      width: 120,
                      child: AnimatedSvgView(
                        key: const ValueKey('no-flicker-scroll-svg'),
                        svgSource: svg,
                        inlineAutoPlay: autoPlayEnabled,
                        controller: ctrl,
                        cacheToDisk: false,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );

      // 1. 先让活体播到纯绿阶段（> 300ms），确认预览快照已写入且当前画面为纯绿。
      var enteredGreen = false;
      for (var i = 0; i < 80 && !enteredGreen; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (ctrl.isPlaying && AnimatedSvgView.debugFirstFrameCacheCount > 0) {
          final rgb = await sampleCenter();
          if (rgb.g > 150 && rgb.r < 100) {
            enteredGreen = true;
          }
        }
      }
      expect(enteredGreen, isTrue, reason: '活体播放应进入纯绿阶段');

      // 2. 起手滑动（0ms）：原地定格绿帧，不闪回红帧；持续滚动 >80ms 升级为绿色单纹理 RawImage。
      ScrollBusySignal.animationFrozenNotifier.value = true;
      await tester.pump();
      final instantRgb = await sampleCenter();
      expect(instantRgb.g, greaterThan(150), reason: '起手滑动必须原地定格在当前绿帧，绝不闪回首帧');
      expect(instantRgb.r, lessThan(100));

      await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
      final holdRgb = await sampleCenter();
      expect(holdRgb.g, greaterThan(150), reason: '持续滚动升级为单纹理 RawImage 仍须严格保持当前绿帧');
      expect(holdRgb.r, lessThan(100));

      // 3. 松手解冻：无缝恢复活体续播（仍为绿帧，且释放临时 RawImage 切回 CustomPaint）。
      ScrollBusySignal.animationFrozenNotifier.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
      expect(find.byType(RawImage), findsNothing);
      expect(ctrl.isPlaying, isTrue);
      final resumedRgb = await sampleCenter();
      expect(resumedRgb.g, greaterThan(150));
      expect(resumedRgb.r, lessThan(100));

      // 4. 在前台关闭自动播放：先抓当前绿帧定格并释放重型 DOM，此后反复多次滑动冻结/解冻全程纹丝不动！
      updateAutoPlay(() => autoPlayEnabled = false);
      await tester.pump();
      await waitFor(
        tester,
        () =>
            !ctrl.isPlaying &&
            !ctrl.debugHasPlayerDoc &&
            find.byType(RawImage).evaluate().isNotEmpty,
      );
      for (var round = 0; round < 3; round++) {
        ScrollBusySignal.animationFrozenNotifier.value = true;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        final whileScrollRgb = await sampleCenter();
        expect(whileScrollRgb.g, greaterThan(150), reason: '关闭自动播放后滑动中不得闪回首帧');
        expect(whileScrollRgb.r, lessThan(100));
        expect(ctrl.isPlaying, isFalse);

        ScrollBusySignal.animationFrozenNotifier.value = false;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 20));
        final afterScrollRgb = await sampleCenter();
        expect(afterScrollRgb.g, greaterThan(150), reason: '关闭自动播放后停手不得跳帧或恢复播放');
        expect(afterScrollRgb.r, lessThan(100));
        expect(ctrl.isPlaying, isFalse);
      }

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '旧滚动定格截图挂起期间解冻并立即关闭自播，过期任务收尾自动接力释放重型 DOM 且无需再次滚动',
    (tester) async {
      // 6s 三色素材（不走帧环）：0.24..2.2s 纯绿，3s 预览快照为纯蓝。
      const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#ff2222"/>
  <rect width="120" height="80" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0;0" keyTimes="0;0.03;0.04;0.38;0.40;1" dur="6s" repeatCount="indefinite"/>
  </rect>
  <rect width="120" height="80" fill="#2244ff" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1" keyTimes="0;0.40;0.42;1" dur="6s" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      var autoPlayEnabled = true;
      late StateSetter updateTree;

      final firstCaptureHooked = Completer<void>();
      final releaseFirstCapture = Completer<void>();
      var captureCalls = 0;
      AnimatedSvgView.debugBeforeScrollHoldCommit = () async {
        captureCalls++;
        if (captureCalls == 1) {
          if (!firstCaptureHooked.isCompleted) firstCaptureHooked.complete();
          await releaseFirstCapture.future;
        }
      };

      Future<({int r, int g, int b})> sampleCenter() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      try {
        await tester.pumpWidget(
          AppWindow(
            home: FluxScaffold(
              body: Center(
                child: StatefulBuilder(
                  builder: (context, setState) {
                    updateTree = setState;
                    return RepaintBoundary(
                      key: boundaryKey,
                      child: SizedBox(
                        width: 120,
                        child: AnimatedSvgView(
                          key: const ValueKey('stale-hold-capture-race'),
                          svgSource: svg,
                          inlineAutoPlay: autoPlayEnabled,
                          controller: ctrl,
                          cacheToDisk: false,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );

        // 1. 等活体进入纯绿阶段且共享预览（纯蓝）已就绪。
        var inGreen = false;
        for (var i = 0; i < 80 && !inGreen; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (ctrl.isPlaying && ctrl.debugHasPlayerDoc) {
            final rgb = await sampleCenter();
            if (rgb.g > 150 && rgb.r < 100 && rgb.b < 100) inGreen = true;
          }
        }
        expect(inGreen, isTrue);

        // 2. 持续滚动 >80ms 触发旧定格截图，并确认其已挂起在 debugBeforeScrollHoldCommit。
        ScrollBusySignal.animationFrozenNotifier.value = true;
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        await waitFor(tester, () => firstCaptureHooked.isCompleted);
        expect(captureCalls, 1);

        // 3. 在旧截图尚未返回前：先解冻推进 _scrollHoldEpoch，紧接着立即关闭自动播放！
        ScrollBusySignal.animationFrozenNotifier.value = false;
        await tester.pump();
        updateTree(() => autoPlayEnabled = false);
        await tester.pump();
        expect(ctrl.isPlaying, isFalse);
        expect(ctrl.debugHasPlayerDoc, isTrue, reason: '旧截图仍在途，新释放请求尚待接力');

        // 4. 放行旧截图（不再发起任何滚动）：旧任务过期丢弃后，必须自动接力启动新一轮截图并释放重型 DOM！
        releaseFirstCapture.complete();
        await waitFor(
          tester,
          () =>
              captureCalls >= 2 &&
              !ctrl.debugHasPlayerDoc &&
              find.byType(RawImage).evaluate().isNotEmpty,
        );
        final settledRgb = await sampleCenter();
        expect(settledRgb.g, greaterThan(150), reason: '接力定格截图必须保留停播时的纯绿画面');
        expect(settledRgb.r, lessThan(100));
        expect(settledRgb.b, lessThan(100));
        expect(ctrl.isPlaying, isFalse);
        expect(ctrl.debugHasPlayerDoc, isFalse);
      } finally {
        if (!releaseFirstCapture.isCompleted) releaseFirstCapture.complete();
        AnimatedSvgView.debugBeforeScrollHoldCommit = null;
      }

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '单实例短循环帧环尚未烤满时关闭自播，立即释放重型 DOM 并保持当前位图不变，重开自播可恢复播放',
    (tester) async {
      // 2000ms 短循环小尺寸动画（启用共享帧环）：前 360ms 纯红，后续纯绿。
      const ringSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="20" viewBox="0 0 80 20">
  <rect width="80" height="20" fill="#ff2222"/>
  <rect width="80" height="20" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0" keyTimes="0;0.18;0.22;0.96;1" dur="2000ms" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      var autoPlayEnabled = true;
      late StateSetter updateTree;

      var commitCount = 0;
      final secondSlotBlocked = Completer<void>();
      final releaseSecondSlot = Completer<void>();
      AnimatedSvgView.debugBeforeRingCommit = (int slot) async {
        commitCount++;
        // 仅放行首张位图，拦截第 2 张烤帧，确定性保证整环尚未烤满且 DOM 仍在挂载中。
        if (commitCount == 2) {
          if (!secondSlotBlocked.isCompleted) secondSlotBlocked.complete();
          await releaseSecondSlot.future;
        }
      };

      Future<({int r, int g, int b})> sampleCenter() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      try {
        await tester.pumpWidget(
          AppWindow(
            home: FluxScaffold(
              body: Center(
                child: StatefulBuilder(
                  builder: (context, setState) {
                    updateTree = setState;
                    return RepaintBoundary(
                      key: boundaryKey,
                      child: SizedBox(
                        width: 80,
                        child: AnimatedSvgView(
                          key: const ValueKey('partial-ring-disable-autoplay'),
                          svgSource: ringSvg,
                          inlineAutoPlay: autoPlayEnabled,
                          controller: ctrl,
                          cacheToDisk: false,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );

        // 1. 等首张帧环位图（RawImage）上屏，且第 2 槽被拦住确认整环未烤满、DOM 仍在。
        await waitFor(
          tester,
          () =>
              find.byType(RawImage).evaluate().isNotEmpty &&
              secondSlotBlocked.isCompleted,
        );
        expect(ctrl.isPlaying, isTrue);
        expect(ctrl.debugHasPlayerDoc, isTrue, reason: '整环尚未烤满时 DOM 仍在负责烤制');
        final beforeDisableRgb = await sampleCenter();

        // 2. 立即关闭自动播放：已有定格帧环位图，必须立刻释放重型 DOM 且画面纹丝不动！
        updateTree(() => autoPlayEnabled = false);
        await tester.pump();
        expect(ctrl.isPlaying, isFalse);
        expect(
          ctrl.debugHasPlayerDoc,
          isFalse,
          reason: '未烤满短循环帧环关闭自播后已有定格位图，不得继续长期占用 DOM',
        );
        expect(find.byType(RawImage), findsOneWidget);
        final afterDisableRgb = await sampleCenter();
        expect(afterDisableRgb.r, closeTo(beforeDisableRgb.r, 5));
        expect(afterDisableRgb.g, closeTo(beforeDisableRgb.g, 5));
        expect(afterDisableRgb.b, closeTo(beforeDisableRgb.b, 5));

        // 3. 放行被拦截的第 2 槽提交，停播状态下画面仍不得改变且不重挂 DOM。
        releaseSecondSlot.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        expect(ctrl.isPlaying, isFalse);
        expect(ctrl.debugHasPlayerDoc, isFalse);

        // 4. 重新开启自动播放：自动按需重挂 DOM 恢复播放。
        AnimatedSvgView.debugBeforeRingCommit = null;
        updateTree(() => autoPlayEnabled = true);
        await tester.pump();
        await waitFor(tester, () => ctrl.isPlaying);
        expect(ctrl.isPlaying, isTrue);
      } finally {
        if (!releaseSecondSlot.isCompleted) releaseSecondSlot.complete();
        AnimatedSvgView.debugBeforeRingCommit = null;
      }

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '帧环在滚动冻结期间即使对应当前时刻的新槽位到达提交也不得换帧，解冻后再平滑切换',
    (tester) async {
      // 2000ms 短循环帧环（按真实 spec.timeForSlot 判定红绿区间，兼容 15/20/30 FPS）：
      // - 0..440ms（keyTimes 0..0.22）100% 纯红；
      // - 442..1960ms（keyTimes 0.221..0.98）100% 纯绿；
      // 放行纯红期槽位，拦截首个进入纯绿窗口的槽位，确保冻结前 100% 为纯红、冻结时刻槽位 100% 为纯绿。
      const badgeSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="80" height="20" viewBox="0 0 80 20">
  <rect width="80" height="20" fill="#ff2222"/>
  <rect width="80" height="20" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0" keyTimes="0;0.22;0.221;0.98;1" dur="2000ms" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      bool isGreenSlot(SvgFrameRingSpec spec, int slot) {
        final t = spec.timeForSlot(slot);
        return t >= const Duration(milliseconds: 445) &&
            t <= const Duration(milliseconds: 1940);
      }

      final greenSlotHooked = Completer<void>();
      final releaseGreenSlot = Completer<void>();
      int? hookedGreenSlot;
      AnimatedSvgView.debugBeforeRingCommit = (int slot) async {
        final entries = SvgFrameRingCache.debugEntries;
        if (entries.isEmpty) return;
        final spec = entries.single.spec;
        if (isGreenSlot(spec, slot) && !releaseGreenSlot.isCompleted) {
          hookedGreenSlot ??= slot;
          if (!greenSlotHooked.isCompleted) greenSlotHooked.complete();
          await releaseGreenSlot.future;
        }
      };

      Future<({int r, int g, int b})> sampleCenter() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      try {
        await tester.pumpWidget(
          AppWindow(
            home: FluxScaffold(
              body: Center(
                child: RepaintBoundary(
                  key: boundaryKey,
                  child: SizedBox(
                    width: 80,
                    child: AnimatedSvgView(
                      key: const ValueKey('ring-no-swap-while-frozen'),
                      svgSource: badgeSvg,
                      inlineAutoPlay: true,
                      controller: ctrl,
                      cacheToDisk: false,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );

        // 1. 先让红帧上屏，等首个绿槽到达 debugBeforeRingCommit 挂起，并推进真实时钟确保
        // _playClock 确已走入纯绿窗口（> 580ms，对应槽位必在 8..28 之间），而屏上仍停留在红槽。
        await waitFor(
          tester,
          () =>
              ctrl.isPlaying &&
              find.byType(RawImage).evaluate().isNotEmpty &&
              greenSlotHooked.isCompleted,
        );
        final elapsedWatch = Stopwatch()..start();
        while (elapsedWatch.elapsed < const Duration(milliseconds: 620)) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
        final beforeFreezeRgb = await sampleCenter();
        expect(beforeFreezeRgb.r, greaterThan(150), reason: '冻结前屏上应仍停留在红槽');
        expect(beforeFreezeRgb.g, lessThan(120));

        // 2. 在放行绿槽提交之前开启滚动冻结：此时 _playClock 冻结在纯绿窗口内的某个槽位！
        ScrollBusySignal.animationFrozenNotifier.value = true;
        await tester.pump();

        // 3. 放行真实烤制的绿槽 commitFrame，并同步将该真实绿帧填入全部绿窗槽位 8..28，
        // 确保精确命中当前冻结时刻对应的槽位并触发 _onRingUpdated()：冻结期间画面严禁中途换绿！
        releaseGreenSlot.complete();
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        final ring = SvgFrameRingCache.debugEntries.single;
        final committedGreen = ring.cloneFrame(hookedGreenSlot!);
        expect(committedGreen, isNotNull, reason: '放行后真实绿槽必须已提交入环');
        try {
          for (var s = 0; s < ring.spec.frameCount; s++) {
            if (s == hookedGreenSlot || !isGreenSlot(ring.spec, s)) continue;
            ring.commitFrame(s, committedGreen!.clone());
          }
        } finally {
          committedGreen?.dispose();
        }
        await tester.pump();
        final whileFrozenRgb = await sampleCenter();
        expect(
          whileFrozenRgb.r,
          greaterThan(150),
          reason: '滚动冻结期间即使冻结时刻对应槽位到达提交，也不得在滚动中途换帧',
        );
        expect(whileFrozenRgb.g, lessThan(120));

        // 4. 停止滚动解冻：立即平滑切换至已就绪的绿槽！
        ScrollBusySignal.animationFrozenNotifier.value = false;
        await tester.pump();
        final afterUnfreezeRgb = await sampleCenter();
        expect(
          afterUnfreezeRgb.g,
          greaterThan(150),
          reason: '解冻后应立刻切到已提交的绿色槽位',
        );
        expect(afterUnfreezeRgb.r, lessThan(100));
      } finally {
        if (!releaseGreenSlot.isCompleted) releaseGreenSlot.complete();
        AnimatedSvgView.debugBeforeRingCommit = null;
      }

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '日常活体播放（_playerDoc 与共享预览 _snapshot 共存）时同 URL 刷新，过渡画面保留当前绿帧绝不闪回蓝色预览快照',
    (tester) async {
      // 6s 三色素材（不走帧环）：0..0.15s 纯红，0.24..2.2s 纯绿，2.5..6s（含 3s 预览时刻）纯蓝！
      // 因此 _snapshot 必为纯蓝，活体播放到纯绿时刷新，若误选 _snapshot 立刻暴露蓝色。
      const v1Svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#ff2222"/>
  <rect width="120" height="80" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0;0" keyTimes="0;0.03;0.04;0.38;0.40;1" dur="6s" repeatCount="indefinite"/>
  </rect>
  <rect width="120" height="80" fill="#2244ff" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1" keyTimes="0;0.40;0.42;1" dur="6s" repeatCount="indefinite"/>
  </rect>
</svg>''';
      const v2RedSvg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#ff2222"/>
  <rect width="120" height="80" fill="#ff2222" opacity="0.6">
    <animate attributeName="opacity" values="0.6;1;0.6" dur="6s" repeatCount="indefinite"/>
  </rect>
</svg>''';

      const sharedUrl = 'https://example.test/live-playing-same-url-refresh.svg';
      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      var activeSource = v1Svg;
      var activeInlineAutoPlay = true;
      late StateSetter updateTree;

      Future<({int r, int g, int b})> sampleCenter() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) {
                  updateTree = setState;
                  return RepaintBoundary(
                    key: boundaryKey,
                    child: SizedBox(
                      width: 120,
                      child: AnimatedSvgView(
                        key: const ValueKey('live-same-url-refresh-svg'),
                        svgSource: activeSource,
                        sourceUrl: sharedUrl,
                        inlineAutoPlay: activeInlineAutoPlay,
                        controller: ctrl,
                        cacheToDisk: false,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      );

      // 1. 等活体播放进入纯绿阶段，同时确认共享预览快照（纯蓝）已生成并入缓存，且当前 _playerDoc 在播。
      var readyInGreen = false;
      for (var i = 0; i < 80 && !readyInGreen; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
        if (ctrl.isPlaying &&
            ctrl.debugHasPlayerDoc &&
            AnimatedSvgView.debugFirstFrameCacheCount > 0) {
          final rgb = await sampleCenter();
          if (rgb.g > 150 && rgb.r < 100 && rgb.b < 100) {
            readyInGreen = true;
          }
        }
      }
      expect(
        readyInGreen,
        isTrue,
        reason: '刷新前必须同时满足 _playerDoc 在播纯绿画面与 _snapshot 预览已生成',
      );

      // 2. 同 sourceUrl 更新为新版 v2RedSvg（在新版首帧尚未就绪的过渡期）：
      // 必须保留当前正在显示的绿帧（_transitionPlayerDoc），绝不闪回旧蓝色预览快照 _snapshot！
      final prevCacheCount = AnimatedSvgView.debugFirstFrameCacheCount;
      updateTree(() {
        activeSource = v2RedSvg;
        activeInlineAutoPlay = false;
      });
      await tester.pump();
      expect(
        find.byType(RawImage),
        findsNothing,
        reason: '过渡帧应由原活体 _transitionPlayerDoc 承接，不得切回旧 _snapshot RawImage',
      );
      final transitionRgb = await sampleCenter();
      expect(
        transitionRgb.g,
        greaterThan(150),
        reason: '同 URL 刷新过渡画面必须保持当前绿帧，绝不闪回蓝色预览快照',
      );
      expect(transitionRgb.b, lessThan(100));
      expect(transitionRgb.r, lessThan(100));

      // 3. 等新版首帧就绪后切换为纯红新图。
      await waitFor(
        tester,
        () =>
            AnimatedSvgView.debugFirstFrameCacheCount > prevCacheCount &&
            find.byType(RawImage).evaluate().isNotEmpty,
      );
      await tester.pump();
      final finalRgb = await sampleCenter();
      expect(finalRgb.r, greaterThan(180), reason: '新源首帧就绪后应平滑切换为新版纯红图');
      expect(finalRgb.g, lessThan(100));

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    '关闭自播后定格截图挂起期间触发系统内存压力，仍保持当前绿帧绝不退回蓝色预览快照且最终释放 DOM',
    (tester) async {
      // 6s 三色素材：0.24..2.2s 纯绿，3s 共享预览快照 _snapshot 为纯蓝。
      const svg = '''<svg xmlns="http://www.w3.org/2000/svg" width="120" height="80" viewBox="0 0 120 80">
  <rect width="120" height="80" fill="#ff2222"/>
  <rect width="120" height="80" fill="#22cc44" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1;0;0" keyTimes="0;0.03;0.04;0.38;0.40;1" dur="6s" repeatCount="indefinite"/>
  </rect>
  <rect width="120" height="80" fill="#2244ff" opacity="0">
    <animate attributeName="opacity" values="0;0;1;1" keyTimes="0;0.40;0.42;1" dur="6s" repeatCount="indefinite"/>
  </rect>
</svg>''';

      final boundaryKey = GlobalKey();
      final ctrl = AnimatedSvgPlaybackController();
      addTearDown(ctrl.dispose);

      var autoPlayEnabled = true;
      late StateSetter updateTree;

      final captureHooked = Completer<void>();
      final releaseCapture = Completer<void>();
      AnimatedSvgView.debugBeforeScrollHoldCommit = () async {
        if (!captureHooked.isCompleted) captureHooked.complete();
        await releaseCapture.future;
      };

      Future<({int r, int g, int b})> sampleCenter() async {
        final boundary =
            boundaryKey.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final rgb = await tester.runAsync(() async {
          final image = await boundary.toImage(pixelRatio: 1.0);
          final bytes = await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          );
          final w = image.width;
          final h = image.height;
          image.dispose();
          final idx = ((h ~/ 2) * w + (w ~/ 2)) * 4;
          final u8 = bytes!.buffer.asUint8List();
          return (r: u8[idx], g: u8[idx + 1], b: u8[idx + 2]);
        });
        return rgb!;
      }

      try {
        await tester.pumpWidget(
          AppWindow(
            home: FluxScaffold(
              body: Center(
                child: StatefulBuilder(
                  builder: (context, setState) {
                    updateTree = setState;
                    return RepaintBoundary(
                      key: boundaryKey,
                      child: SizedBox(
                        width: 120,
                        child: AnimatedSvgView(
                          key: const ValueKey('mem-pressure-disable-autoplay'),
                          svgSource: svg,
                          inlineAutoPlay: autoPlayEnabled,
                          controller: ctrl,
                          cacheToDisk: false,
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        );

        // 1. 等活体播放进入纯绿阶段且蓝色预览快照已缓存。
        var readyInGreen = false;
        for (var i = 0; i < 80 && !readyInGreen; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
          if (ctrl.isPlaying &&
              ctrl.debugHasPlayerDoc &&
              AnimatedSvgView.debugFirstFrameCacheCount > 0) {
            final rgb = await sampleCenter();
            if (rgb.g > 150 && rgb.r < 100 && rgb.b < 100) {
              readyInGreen = true;
            }
          }
        }
        expect(readyInGreen, isTrue);

        // 2. 关闭自动播放触发定格截图，挂起在 debugBeforeScrollHoldCommit。
        updateTree(() => autoPlayEnabled = false);
        await tester.pump();
        await waitFor(tester, () => captureHooked.isCompleted);
        expect(ctrl.isPlaying, isFalse);
        expect(ctrl.debugHasPlayerDoc, isTrue);

        // 3. 在定格截图提交前触发系统内存压力：必须优先丢弃可重建的蓝色预览，
        // 保留负责显示的绿帧 DOM，画面严禁退回蓝色预览！
        tester.binding.handleMemoryPressure();
        await tester.pump();
        final duringPressureRgb = await sampleCenter();
        expect(
          duringPressureRgb.g,
          greaterThan(150),
          reason: '内存压力期间必须保留当前绿帧，绝不退回蓝色预览快照',
        );
        expect(duringPressureRgb.b, lessThan(100));
        expect(duringPressureRgb.r, lessThan(100));
        expect(ctrl.debugHasPlayerDoc, isTrue);

        // 4. 放行在途绿帧定格截图：顺利提交 RawImage 并释放重型 DOM！
        releaseCapture.complete();
        await waitFor(
          tester,
          () =>
              !ctrl.debugHasPlayerDoc &&
              find.byType(RawImage).evaluate().isNotEmpty,
        );
        final finalRgb = await sampleCenter();
        expect(finalRgb.g, greaterThan(150), reason: '定格截图提交后应继续保持纯绿画面');
        expect(finalRgb.b, lessThan(100));
        expect(finalRgb.r, lessThan(100));
        expect(ctrl.debugHasPlayerDoc, isFalse);
      } finally {
        if (!releaseCapture.isCompleted) releaseCapture.complete();
        AnimatedSvgView.debugBeforeScrollHoldCommit = null;
      }

      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    },
  );
}
