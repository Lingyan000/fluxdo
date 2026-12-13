import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final boundary = GlobalKey();

  /// 红底上放一块玻璃；[opacity] 小于 1 时玻璃在淡入淡出中
  Future<void> pumpScene(
    WidgetTester tester, {
    GlassEffectLevel level = GlassEffectLevel.full,
    double opacity = 1,
    Color background = const Color(0xFFE53935),
    bool host = true,
  }) async {
    Widget scene = Stack(
      children: [
        Positioned.fill(child: ColoredBox(color: background)),
        Positioned(
          left: 40,
          top: 100,
          width: 200,
          height: 48,
          child: Opacity(
            opacity: opacity,
            child: const GlassSurfaceFrame(
              radius: 24,
              child: SizedBox.expand(),
            ),
          ),
        ),
      ],
    );
    if (host) scene = GlassCaptureHost(enabled: true, child: scene);
    await tester.pumpWidget(
      MaterialApp(
        home: GlassSettingsScope(
          settings: GlassSettings(level: level),
          child: RepaintBoundary(key: boundary, child: scene),
        ),
      ),
    );
    // 折射 shader 是真实异步加载，等它就绪再看最终路径
    for (var i = 0; i < 50; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
      final optical = find.byWidgetPredicate(
        (widget) => widget is GlassBackdrop && widget.program != null,
      );
      if (level == GlassEffectLevel.basic || optical.evaluate().isNotEmpty) {
        break;
      }
    }
  }

  Future<Color> glassCenter(WidgetTester tester) async {
    late Color color;
    await tester.runAsync(() async {
      final image =
          await (boundary.currentContext!.findRenderObject()!
                  as RenderRepaintBoundary)
              .toImage();
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      // 玻璃中心（避开圆角与边缘光）
      final p = (124 * image.width + 140) * 4;
      color = Color.fromARGB(
        data.getUint8(p + 3),
        data.getUint8(p),
        data.getUint8(p + 1),
        data.getUint8(p + 2),
      );
      image.dispose();
    });
    return color;
  }

  testWidgets('普通列表滚动不扫描玻璃，嵌套宿主的玻璃移出再返回仍能截取', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      MaterialApp(
        home: GlassCaptureHost(
          enabled: true,
          child: ListView.builder(
            controller: scroll,
            itemExtent: 100,
            itemCount: 100,
            itemBuilder: (_, i) => i == 30
                ? const GlassCaptureHost(
                    enabled: true,
                    child: GlassBackdrop(blurSigma: 6),
                  )
                : const SizedBox.expand(),
          ),
        ),
      ),
    );

    Future<void> moveTo(double offset) async {
      scroll.jumpTo(offset);
      await tester.pump();
      expect(scroll.offset, offset);
    }

    final before = GlassCaptureHost.debugCaptures;
    for (var i = 1; i <= 20; i++) {
      await moveTo(i * 60.0);
    }
    expect(GlassCaptureHost.debugCaptures, before);
    await moveTo(2800);
    expect(GlassCaptureHost.debugCaptures, before + 1);
    expect(GlassCaptureHost.debugLastCapture, (snapshots: 1, panes: 1));

    await moveTo(4200);
    expect(GlassCaptureHost.debugLastCapture, (snapshots: 0, panes: 0));
    final after = GlassCaptureHost.debugCaptures;
    await moveTo(4300);
    expect(GlassCaptureHost.debugCaptures, after);
    await moveTo(2800);
    expect(GlassCaptureHost.debugCaptures, after + 1);
    expect(GlassCaptureHost.debugLastCapture, (snapshots: 1, panes: 1));
  });

  for (final level in [GlassEffectLevel.basic, GlassEffectLevel.full]) {
    testWidgets('${level.name} 档：玻璃从宿主的截取里取到背后的内容', (tester) async {
      await pumpScene(tester, level: level);
      final color = await glassCenter(tester);
      // 浅色色罩叠在红色背景上：仍明显偏红，而不是取到空白
      expect(color.r, greaterThan(color.g + 0.1));
      expect(color.r, greaterThan(color.b + 0.1));
      expect(GlassCaptureHost.debugLastCapture?.panes, 1);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('画面不变时沿用上一张截取，背景变化才重新截取', (tester) async {
    await pumpScene(tester);
    await tester.pump();
    expect(GlassCaptureHost.debugLastCapture?.snapshots, 0);

    await pumpScene(tester, background: const Color(0xFF1E88E5));
    expect(GlassCaptureHost.debugLastCapture?.snapshots, 1);
    final color = await glassCenter(tester);
    expect(color.b, greaterThan(color.r + 0.1));
  });

  testWidgets('淡入淡出中的玻璃仍读页面，随透明度一起淡化', (tester) async {
    await pumpScene(tester, opacity: 0.5);
    final color = await glassCenter(tester);
    expect(color.r, greaterThan(color.g + 0.1));
    expect(GlassCaptureHost.debugLastCapture?.panes, 1);
  });

  testWidgets('宿主之外的玻璃退回背景模糊，不报错', (tester) async {
    await pumpScene(tester, host: false);
    final color = await glassCenter(tester);
    expect(color.r, greaterThan(color.g + 0.1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('_GlassPaneLayer 降级纯模糊或切换 FragmentProgram 时立即释放旧 shader', (
    tester,
  ) async {
    late ui.FragmentProgram glassProgram;
    late ui.FragmentProgram altProgram;
    await tester.runAsync(() async {
      glassProgram = await ui.FragmentProgram.fromAsset(
        'packages/common_ui/shaders/glass_surface.frag',
      );
      altProgram = await ui.FragmentProgram.fromAsset(
        'packages/paper_shaders/shaders/grain_gradient.frag',
      );
    });
    expect(identical(glassProgram, altProgram), isFalse);

    Future<void> pumpBackdrop({
      required ui.FragmentProgram? program,
      List<double> Function(Size size)? uniforms,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: GlassCaptureHost(
            enabled: true,
            child: Stack(
              children: [
                const Positioned.fill(child: ColoredBox(color: Color(0xFFE53935))),
                Positioned(
                  left: 40,
                  top: 100,
                  width: 200,
                  height: 48,
                  child: GlassBackdrop(
                    blurSigma: 8,
                    program: program,
                    opticalUniforms: uniforms,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    // 1. 初始使用 glass_surface.frag（25 个光学 uniform，与内置 14 个凑足 39 个 float）
    await pumpBackdrop(
      program: glassProgram,
      uniforms: (size) => List<double>.filled(25, 1.0),
    );
    final backdropRo = tester.renderObject(find.byType(GlassBackdrop));
    final shader1 = GlassCaptureHost.debugShaderOf(backdropRo);
    expect(shader1, isNotNull);
    expect(shader1!.debugDisposed, isFalse);
    expect(
      identical(GlassCaptureHost.debugShaderProgramOf(backdropRo), glassProgram),
      isTrue,
    );

    // 2. 切换到另一个 FragmentProgram：旧 shader1 必须立即释放，新建 shader2
    await pumpBackdrop(
      program: altProgram,
      uniforms: (_) => const [],
    );
    expect(
      shader1.debugDisposed,
      isTrue,
      reason: '切换 FragmentProgram 时必须释放旧 FragmentShader',
    );
    final shader2 = GlassCaptureHost.debugShaderOf(backdropRo);
    expect(shader2, isNotNull);
    expect(identical(shader2, shader1), isFalse);
    expect(shader2!.debugDisposed, isFalse);
    expect(
      identical(GlassCaptureHost.debugShaderProgramOf(backdropRo), altProgram),
      isTrue,
    );

    // 3. 降级为纯模糊（program == null）：旧 shader2 必须立即释放且置空
    await pumpBackdrop(program: null);
    expect(
      shader2.debugDisposed,
      isTrue,
      reason: '从光学模式降级纯模糊时必须释放旧 FragmentShader',
    );
    expect(GlassCaptureHost.debugShaderOf(backdropRo), isNull);
    expect(GlassCaptureHost.debugShaderProgramOf(backdropRo), isNull);

    // 4. 重新升回光学模式并卸载组件：卸载时也应释放 shader3
    await pumpBackdrop(
      program: glassProgram,
      uniforms: (size) => List<double>.filled(25, 1.0),
    );
    final shader3 = GlassCaptureHost.debugShaderOf(backdropRo);
    expect(shader3, isNotNull);
    expect(shader3!.debugDisposed, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(shader3.debugDisposed, isTrue);
    expect(tester.takeException(), isNull);
  });
}
