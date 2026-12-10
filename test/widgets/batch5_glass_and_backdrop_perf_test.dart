import 'dart:io';
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/theme/app_background.dart';
import 'package:fluxdo/widgets/common/app_background_layer.dart';
import 'package:fluxdo/widgets/common/fading_edge_scroll_view.dart';
import 'package:material_ui/material_ui.dart';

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

Future<void> _waitForOpticalShader(WidgetTester tester) async {
  for (var i = 0; i < 50; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
    final optical = find.byWidgetPredicate(
      (widget) => widget is GlassBackdrop && widget.program != null,
    );
    if (optical.evaluate().isNotEmpty) {
      return;
    }
  }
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

void _configureSolidGrainShader(
  ui.FragmentShader shader,
  ui.Image noiseTexture,
  double r,
  double g,
  double b,
) {
  shader.setImageSampler(0, noiseTexture);
  shader
    ..setFloat(0, 200.0) // u_resolution.x
    ..setFloat(1, 200.0) // u_resolution.y
    ..setFloat(2, 0.0) // u_time
    ..setFloat(3, 1.0) // u_pixelRatio
    ..setFloat(4, 1.0) // u_scale
    ..setFloat(5, 0.0) // u_rotation
    ..setFloat(6, 0.0) // u_offsetX
    ..setFloat(7, 0.0) // u_offsetY
    ..setFloat(8, 0.0) // u_softness
    ..setFloat(9, 0.0) // u_intensity
    ..setFloat(10, 0.0) // u_noise
    ..setFloat(11, 1.0) // u_shape
    ..setFloat(12, 1.0) // u_colorsCount
    // u_colorBack
    ..setFloat(13, r)
    ..setFloat(14, g)
    ..setFloat(15, b)
    ..setFloat(16, 1.0)
    // u_color0
    ..setFloat(17, r)
    ..setFloat(18, g)
    ..setFloat(19, b)
    ..setFloat(20, 1.0);
  for (var i = 21; i <= 44; i++) {
    shader.setFloat(i, 0.0);
  }
}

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

GlassRecipe _cloneNavigationRecipe() => const GlassRecipe(
  blurSigmaPx: 14,
  tintAlpha: 0.32,
  saturation: 1.1025,
  brightness: 0.0,
  contrast: 1.0,
  refractionHeight: 12,
  refractionAmount: 8,
  depthEffect: 0.60,
  chromaticAberration: 0.45,
  highlightAlpha: 0.95,
  darkHighlightMultiplier: 0.20,
  noise: 0.012,
  fallbackEdgeWidth: 0.5,
  fallbackLightAlpha: 0.46,
  fallbackDarkAlpha: 0.08,
);

void main() {
  group('P-P0-11: GlassSurface 与 GlassCaptureHost 性能回归', () {
    testWidgets('GlassSurface 仅改变 MediaQuery.viewInsets 不触发重建，改变 highContrast 正常响应', (
      tester,
    ) async {
      final mqNotifier = ValueNotifier<MediaQueryData>(
        const MediaQueryData(
          size: Size(400, 800),
          devicePixelRatio: 2,
          viewInsets: EdgeInsets.zero,
        ),
      );
      addTearDown(mqNotifier.dispose);

      const stableChild = Center(
        child: SizedBox(
          width: 200,
          height: 48,
          child: GlassSurface(
            recipe: GlassRecipe.navigation,
            shape: StadiumBorder(),
            child: SizedBox.expand(),
          ),
        ),
      );

      await tester.pumpWidget(
        MaterialApp(
          home: ValueListenableBuilder<MediaQueryData>(
            valueListenable: mqNotifier,
            builder: (_, data, child) => MediaQuery(data: data, child: child!),
            child: stableChild,
          ),
        ),
      );
      await _waitForOpticalShader(tester);
      await tester.pump();

      final buildsBeforeKeyboard = GlassSurface.debugBuildCount;

      // 模拟软键盘弹起与收起连续改变 viewInsets
      for (final bottom in [80.0, 180.0, 300.0, 150.0, 0.0]) {
        mqNotifier.value = mqNotifier.value.copyWith(
          viewInsets: EdgeInsets.only(bottom: bottom),
        );
        await tester.pump();
      }

      expect(
        GlassSurface.debugBuildCount,
        buildsBeforeKeyboard,
        reason: '仅变更 MediaQuery.viewInsets 不应触发 GlassSurface 重建',
      );
      expect(find.byType(GlassBackdrop), findsOneWidget);

      // 验证 highContrast 局部订阅仍然生效
      mqNotifier.value = mqNotifier.value.copyWith(highContrast: true);
      await tester.pump();
      expect(
        GlassSurface.debugBuildCount,
        greaterThan(buildsBeforeKeyboard),
        reason: 'highContrast 变化时应正常重建并关闭模糊',
      );
      expect(find.byType(GlassBackdrop), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('GlassSurface 稳态同值 uniform 配置不触发 RenderGlassBackdrop 重绘', (
      tester,
    ) async {
      final rebuildTick = ValueNotifier<int>(0);
      final useDialogRecipe = ValueNotifier<bool>(false);
      addTearDown(rebuildTick.dispose);
      addTearDown(useDialogRecipe.dispose);

      await tester.pumpWidget(
        MaterialApp(
          home: GlassCaptureHost(
            enabled: true,
            child: Stack(
              children: [
                const Positioned.fill(
                  child: ColoredBox(color: Color(0xFFE53935)),
                ),
                Positioned(
                  left: 40,
                  top: 100,
                  width: 200,
                  height: 48,
                  child: ValueListenableBuilder<int>(
                    valueListenable: rebuildTick,
                    builder: (_, _, _) => ValueListenableBuilder<bool>(
                      valueListenable: useDialogRecipe,
                      builder: (_, dialogMode, _) => GlassSurface(
                        // 刻意每次构造值相等的非 const 实例，验证值相等对象跳过重绘
                        recipe: dialogMode
                            ? GlassRecipe.dialog
                            : _cloneNavigationRecipe(),
                        shape: RoundedSuperellipseBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                        child: const SizedBox.expand(),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      await _waitForOpticalShader(tester);
      await tester.pump();

      final backdropRo = tester.renderObject(find.byType(GlassBackdrop));
      final buildsBefore = GlassSurface.debugBuildCount;
      final paintsBefore = GlassCaptureHost.debugPaintCountOf(backdropRo);

      // 连续触发 3 次父级重建，但传入同值光学配置
      for (var i = 1; i <= 3; i++) {
        rebuildTick.value = i;
        await tester.pump();
      }

      expect(
        GlassSurface.debugBuildCount,
        greaterThanOrEqualTo(buildsBefore + 3),
        reason: '测试前置：GlassSurface 确实经历了多次 build',
      );
      expect(
        GlassCaptureHost.debugPaintCountOf(backdropRo),
        paintsBefore,
        reason: '稳态同值 uniform 配置不应触发 RenderGlassBackdrop 强制重绘',
      );

      // 真实改变光学配方参数时，必须正常重绘
      useDialogRecipe.value = true;
      await tester.pump();
      expect(
        GlassCaptureHost.debugPaintCountOf(backdropRo),
        greaterThan(paintsBefore),
        reason: '光学配置实际变更时应正常触发 RenderGlassBackdrop 重绘',
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets(
      'GlassCaptureHost 缓存前置命中跳过 PictureRecorder 重放，背景变化立即失效无残影',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(800, 600);
        addTearDown(tester.view.reset);

        final boundaryKey = GlobalKey();
        final bgColor = ValueNotifier<Color>(const Color(0xFFE53935));
        final cornerColor = ValueNotifier<Color>(const Color(0xFF43A047));
        addTearDown(bgColor.dispose);
        addTearDown(cornerColor.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: RepaintBoundary(
              key: boundaryKey,
              child: GlassCaptureHost(
                enabled: true,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: RepaintBoundary(
                        child: ValueListenableBuilder<Color>(
                          valueListenable: bgColor,
                          builder: (_, color, _) => ColoredBox(color: color),
                        ),
                      ),
                    ),
                    // 玻璃覆盖范围外的独立重绘区域，用于驱动宿主重新执行 addToScene
                    Positioned(
                      right: 8,
                      top: 8,
                      width: 24,
                      height: 24,
                      child: RepaintBoundary(
                        child: ValueListenableBuilder<Color>(
                          valueListenable: cornerColor,
                          builder: (_, color, _) => ColoredBox(color: color),
                        ),
                      ),
                    ),
                    const Positioned(
                      left: 40,
                      top: 200,
                      width: 200,
                      height: 48,
                      child: GlassSurfaceFrame(
                        radius: 24,
                        child: SizedBox.expand(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await _waitForOpticalShader(tester);
        await tester.pump();

        final initialColor = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(140, 224),
        );
        expect(initialColor.r, greaterThan(initialColor.b + 0.1));

        final capturesBefore = GlassCaptureHost.debugCaptures;
        final recordingsBefore = GlassCaptureHost.debugPictureRecordings;

        // 仅修改玻璃区域外的独立图层：宿主重新合成，但缓存前置命中，0 次 PictureRecorder 录制
        cornerColor.value = const Color(0xFFFFB300);
        await tester.pump();
        cornerColor.value = const Color(0xFF8E24AA);
        await tester.pump();

        expect(
          GlassCaptureHost.debugCaptures,
          greaterThan(capturesBefore),
          reason: '场景重合成时 _capture 应被调用',
        );
        expect(GlassCaptureHost.debugLastCapture?.snapshots, 0);
        expect(
          GlassCaptureHost.debugPictureRecordings,
          recordingsBefore,
          reason: '签名缓存命中时必须跳过 PictureRecorder 重放与 toImageSync',
        );

        // 真实改变玻璃背后的背景色：缓存必须立即失效并更新画面，绝不留红底残影
        bgColor.value = const Color(0xFF1E88E5);
        await tester.pump();

        expect(GlassCaptureHost.debugLastCapture?.snapshots, 1);
        expect(
          GlassCaptureHost.debugPictureRecordings,
          recordingsBefore + 1,
          reason: '底层内容变化时必须重新录制并生成新快照',
        );
        final updatedColor = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(140, 224),
        );
        expect(
          updatedColor.b,
          greaterThan(updatedColor.r + 0.1),
          reason: '玻璃背后换蓝后，玻璃内采样必须同步变蓝，不能出现旧图残影',
        );
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '玻璃前 ShaderMaskLayer 使用同一 FragmentShader 修改 uniform 后采样同步更新无残影',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(200, 200);
        addTearDown(tester.view.reset);

        late ui.FragmentProgram program;
        late ui.Image noiseImage;
        await tester.runAsync(() async {
          program = await ui.FragmentProgram.fromAsset(
            'packages/paper_shaders/shaders/grain_gradient.frag',
          );
          final recorder = ui.PictureRecorder();
          final canvas = Canvas(recorder);
          canvas.drawRect(
            const Rect.fromLTWH(0, 0, 1, 1),
            Paint()..color = const Color(0xFF808080),
          );
          final pic = recorder.endRecording();
          noiseImage = await pic.toImage(1, 1);
          pic.dispose();
        });
        final mutableShader = program.fragmentShader();
        addTearDown(() {
          mutableShader.dispose();
          noiseImage.dispose();
        });
        _configureSolidGrainShader(mutableShader, noiseImage, 1.0, 0.0, 0.0);

        final boundaryKey = GlobalKey();
        final maskTick = ValueNotifier<int>(0);
        addTearDown(maskTick.dispose);

        // 子 Picture 固定为 const RepaintBoundary，确保全程引用不变；
        // shaderCallback 始终返回同一个 FragmentShader 对象引用。
        const fixedMaskChild = RepaintBoundary(
          child: ColoredBox(color: Color(0xFFFFFFFF)),
        );

        await tester.pumpWidget(
          MaterialApp(
            home: RepaintBoundary(
              key: boundaryKey,
              child: GlassCaptureHost(
                enabled: true,
                child: Stack(
                  children: [
                    Positioned.fill(
                      child: ValueListenableBuilder<int>(
                        valueListenable: maskTick,
                        builder: (_, _, child) => ShaderMask(
                          blendMode: BlendMode.src,
                          shaderCallback: (_) => mutableShader,
                          child: child!,
                        ),
                        child: fixedMaskChild,
                      ),
                    ),
                    const Positioned(
                      left: 20,
                      top: 60,
                      width: 160,
                      height: 80,
                      child: GlassBackdrop(blurSigma: 6),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        final firstColor = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(100, 100),
        );
        expect(
          firstColor.r,
          greaterThan(firstColor.b + 0.5),
          reason: '初始 FragmentShader uniform 为红色，玻璃内采样应偏红',
        );

        // 原地改写同一个 FragmentShader 实例的 uniform 为蓝色并触发重绘
        _configureSolidGrainShader(mutableShader, noiseImage, 0.0, 0.0, 1.0);
        maskTick.value = 1;
        await tester.pump();

        final secondColor = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(100, 100),
        );
        expect(
          secondColor.b,
          greaterThan(secondColor.r + 0.5),
          reason: '原地修改 FragmentShader uniform 后必须绕过旧缓存同步变蓝，不能残留红色残影',
        );
        await tester.pumpWidget(const SizedBox.shrink());
        expect(tester.takeException(), isNull);
      },
    );

    testWidgets(
      '贴近宿主边界的纯模糊玻璃扩宽后，即使 atlas 与映射不变新扩出条带也正确模糊',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(200, 120);
        addTearDown(tester.view.reset);

        final boundaryKey = GlobalKey();
        final glassWidth = ValueNotifier<double>(80);
        addTearDown(glassWidth.dispose);

        await tester.pumpWidget(
          MaterialApp(
            home: RepaintBoundary(
              key: boundaryKey,
              child: GlassCaptureHost(
                enabled: true,
                child: Stack(
                  children: [
                    // 固定不变的高频红/蓝 4px 竖条纹背景
                    const Positioned.fill(
                      child: RepaintBoundary(
                        child: CustomPaint(painter: _RedBlueStripesPainter()),
                      ),
                    ),
                    ValueListenableBuilder<double>(
                      valueListenable: glassWidth,
                      builder: (_, width, child) => Positioned(
                        left: 0,
                        top: 0,
                        width: width,
                        height: 120,
                        child: child!,
                      ),
                      child: const GlassBackdrop(blurSigma: 40),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        await tester.pump();

        // 扩宽前：右侧未覆盖区 [128,144) 纯红、[112,128) 纯蓝，确认背景未模糊
        final unblurredRed = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(136, 60),
        );
        final unblurredBlue = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(120, 60),
        );
        expect(unblurredRed.r, greaterThan(0.85));
        expect(unblurredRed.b, lessThan(0.15));
        expect(unblurredBlue.b, greaterThan(0.85));
        expect(unblurredBlue.r, lessThan(0.15));

        // 扩宽玻璃 80 -> 180（blurSigma=40 外扩早已顶满整个 200×120 宿主，atlas 与 mapping 不变）
        glassWidth.value = 180;
        await tester.pump();

        expect(
          GlassCaptureHost.debugLastCapture?.snapshots,
          0,
          reason: '验证命中 atlas 与采样映射均未变化的扩宽边界条件',
        );

        final blurredAtRedStripe = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(136, 60),
        );
        final blurredAtBlueStripe = await _samplePixel(
          tester,
          boundaryKey,
          const Offset(120, 60),
        );
        expect(
          blurredAtRedStripe.r,
          greaterThan(0.3),
          reason: '新扩出区域必须绘制模糊后的混合色，不能缺失或残留尖锐条纹',
        );
        expect(
          blurredAtRedStripe.b,
          greaterThan(0.3),
          reason: '新扩出红条处应混入邻近蓝色条纹（真实模糊），不能残留纯红未模糊像素',
        );
        expect(
          (blurredAtRedStripe.r - blurredAtRedStripe.b).abs(),
          lessThan(0.25),
        );
        expect(blurredAtBlueStripe.r, greaterThan(0.3));
        expect(blurredAtBlueStripe.b, greaterThan(0.3));
        expect(
          (blurredAtBlueStripe.r - blurredAtBlueStripe.b).abs(),
          lessThan(0.25),
        );
        expect(tester.takeException(), isNull);
      },
    );
  });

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
        MaterialApp(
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
          MaterialApp(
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
          MaterialApp(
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
          MaterialApp(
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
          MaterialApp(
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
          MaterialApp(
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
        MaterialApp(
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

class _RedBlueStripesPainter extends CustomPainter {
  const _RedBlueStripesPainter();

  @override
  void paint(Canvas canvas, Size size) {
    // 16px 宽条纹（对应 divisor=8 下的 2 个完整 texel），避免与下采样步长产生混叠。
    for (var x = 0.0; x < size.width; x += 16) {
      final isRed = (x ~/ 16).isEven;
      canvas.drawRect(
        Rect.fromLTWH(x, 0, 16, size.height),
        Paint()
          ..color = isRed
              ? const Color(0xFFFF0000)
              : const Color(0xFF0000FF),
      );
    }
  }

  @override
  bool shouldRepaint(_RedBlueStripesPainter oldDelegate) => false;
}
