import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/services/svg_resvg_service.dart';
import 'package:fluxdo/widgets/content/svg_view.dart';
import 'package:jovial_svg/jovial_svg.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  tearDown(SvgResvgService.debugReset);

  group('SvgResvgService 复杂度分流与安全判定', () {
    test('轻小简单静态 SVG 不走 resvg，保持矢量管线', () {
      const simple =
          '<svg xmlns="http://www.w3.org/2000/svg" width="24" height="24">'
          '<circle cx="12" cy="12" r="10" fill="#ff0000"/></svg>';
      expect(SvgResvgService.shouldUseResvg(simple), isFalse);
    });

    test('大体积、高图元数或含 filter/mask 的静态 SVG 路由到 resvg', () {
      final large =
          '<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">'
          '<rect width="200" height="200" fill="#fff"/>'
          '<!-- ${'a' * (SvgResvgService.complexSourceThreshold + 64)} -->'
          '</svg>';
      expect(SvgResvgService.shouldUseResvg(large), isTrue);

      final manyPaths = StringBuffer(
        '<svg xmlns="http://www.w3.org/2000/svg" width="200" height="200">',
      );
      for (var i = 0; i < SvgResvgService.complexPrimitiveThreshold + 5; i++) {
        manyPaths.write('<path d="M0 $i L10 $i"/>');
      }
      manyPaths.write('</svg>');
      expect(SvgResvgService.shouldUseResvg(manyPaths.toString()), isTrue);

      const filtered =
          '<svg xmlns="http://www.w3.org/2000/svg" width="100" height="50">'
          '<defs><filter id="b"><feGaussianBlur stdDeviation="2"/></filter></defs>'
          '<rect width="100" height="50" fill="blue" filter="url(#b)"/></svg>';
      expect(SvgResvgService.shouldUseResvg(filtered), isTrue);
    });

    test('含 foreignObject 返回 false 回退，但注释中的 foreignObject 不误判', () {
      const withForeign =
          '<svg xmlns="http://www.w3.org/2000/svg" width="100" height="50">'
          '<filter id="f"><feGaussianBlur stdDeviation="1"/></filter>'
          '<foreignObject width="100" height="50"><div>hi</div></foreignObject>'
          '</svg>';
      expect(SvgResvgService.hasForeignObject(withForeign), isTrue);
      expect(SvgResvgService.shouldUseResvg(withForeign), isFalse);

      const commented =
          '<svg xmlns="http://www.w3.org/2000/svg" width="100" height="50">'
          '<!-- <foreignObject>ignored</foreignObject> -->'
          '<defs><filter id="f"><feGaussianBlur stdDeviation="1"/></filter></defs>'
          '<rect width="100" height="50" fill="red" filter="url(#f)"/></svg>';
      expect(SvgResvgService.hasForeignObject(commented), isFalse);
      expect(SvgResvgService.shouldUseResvg(commented), isTrue);
    });

    test('bucketDimension 正确分桶并遵循分辨率上限', () {
      expect(SvgResvgService.bucketDimension(120), 256);
      expect(SvgResvgService.bucketDimension(600), 768);
      expect(SvgResvgService.bucketDimension(5000), 3072);
      expect(SvgResvgService.bucketDimension(5000, highResolution: true), 4096);
    });
  });

  group('SvgResvgService Rust FFI 端到端光栅化', () {
    testWidgets('启动或渲染中重置后，旧任务不会抢走同键新请求的回复', (tester) async {
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" width="64" height="32">'
          '<rect width="64" height="32" fill="#123456"/></svg>';
      await tester.runAsync(() async {
        for (final size in [128, 256]) {
          Future<ResvgRenderResult?> render() =>
              SvgResvgService.renderWithinBounds(
                svg,
                maxWidth: size,
                maxHeight: size,
              );
          final old = render();
          SvgResvgService.debugReset();
          final next = render();
          expect(await old, isNull);
          final result = await next;
          expect(result, isNotNull);
          result!.image.dispose();
        }
      });
    });

    testWidgets('通过本机 libfluxdo_core 动态库完成复杂静态 SVG 光栅化并命中内存缓存', (tester) async {
      const svg = '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 60" width="120" height="60">
  <defs>
    <filter id="soft"><feGaussianBlur stdDeviation="1"/></filter>
  </defs>
  <rect x="0" y="0" width="120" height="60" fill="#e53935" filter="url(#soft)"/>
  <text x="12" y="38" font-size="20" font-family="sans-serif" fill="#ffffff">测试SVG</text>
</svg>''';

      final result = await tester.runAsync(
        () => SvgResvgService.render(svg, maxWidth: 240, maxHeight: 120),
      );
      expect(
        result,
        isNotNull,
        reason: '应加载本地构建的 libfluxdo_core 原生库完成 resvg 光栅化',
      );
      addTearDown(result!.image.dispose);

      expect(result.image.width, greaterThan(0));
      expect(result.image.height, greaterThan(0));
      expect(result.intrinsicWidth, closeTo(120, 0.5));
      expect(result.intrinsicHeight, closeTo(60, 0.5));

      final pixels = await tester.runAsync(() async {
        final data = await result.image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        );
        return data!.buffer.asUint8List();
      });
      final opaqueCount = [
        for (var i = 3; i < pixels!.length; i += 4)
          if (pixels[i] > 200) 1,
      ].length;
      expect(opaqueCount, greaterThan(500));

      // 二次同步 peek 命中同一分辨率桶缓存。
      final hit = SvgResvgService.peek(svg, maxWidth: 240, maxHeight: 120);
      expect(hit, isNotNull);
      hit!.image.dispose();
    });

    testWidgets('包含 foreignObject 或非法输入时返回 null 触发回退', (tester) async {
      const foreign =
          '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="40">'
          '<foreignObject width="80" height="40"><div>x</div></foreignObject></svg>';
      expect(
        await tester.runAsync(
          () => SvgResvgService.render(foreign, maxWidth: 160, maxHeight: 80),
        ),
        isNull,
      );
      expect(
        await tester.runAsync(
          () => SvgResvgService.render('<broken', maxWidth: 160, maxHeight: 80),
        ),
        isNull,
      );
    });

    testWidgets('StaticSvgView 正常走 resvg 输出 RawImage，强制回退时切回 jovial_svg', (
      tester,
    ) async {
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50" width="100" height="50">'
          '<defs><filter id="b"><feGaussianBlur stdDeviation="1"/></filter></defs>'
          '<rect width="100" height="50" fill="#2196f3" filter="url(#b)"/></svg>';

      await tester.pumpWidget(
        const AppWindow(
          home: FluxScaffold(
            body: SizedBox(
              width: 200,
              height: 100,
              child: StaticSvgView(svgSource: svg, width: 200, height: 100),
            ),
          ),
        ),
      );
      for (
        var i = 0;
        i < 100 && find.byType(RawImage).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      Finder scalableImage() =>
          find.byWidgetPredicate((widget) => widget is ScalableImageWidget);

      expect(find.byType(RawImage), findsOneWidget);
      expect(scalableImage(), findsNothing);

      // 切换到回退模式：自动退回 jovial_svg ScalableImageWidget。
      SvgResvgService.debugForceFallback = true;
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        const AppWindow(
          home: FluxScaffold(
            body: SizedBox(
              width: 200,
              height: 100,
              child: StaticSvgView(
                key: ValueKey('fallback'),
                svgSource: svg,
                width: 200,
                height: 100,
              ),
            ),
          ),
        ),
      );
      for (var i = 0; i < 100 && scalableImage().evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(scalableImage(), findsOneWidget);
    });

    testWidgets('StaticSvgView 无显式宽高加载 1600x1400 宽图在窄屏滚动列中等比适配不撑出高度空白', (
      tester,
    ) async {
      const wideSvg =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1600 1400" width="1600" height="1400">'
          '<defs><filter id="b"><feGaussianBlur stdDeviation="1"/></filter></defs>'
          '<rect width="1600" height="1400" fill="#1e88e5" filter="url(#b)"/></svg>';

      await tester.pumpWidget(
        const AppWindow(
          home: FluxScaffold(
            body: SingleChildScrollView(
              child: SizedBox(
                width: 360,
                child: StaticSvgView(svgSource: wideSvg),
              ),
            ),
          ),
        ),
      );
      for (
        var i = 0;
        i < 100 && find.byType(RawImage).evaluate().isEmpty;
        i++
      ) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 20));
      }
      expect(find.byType(RawImage), findsOneWidget);
      final size = tester.getSize(find.byType(StaticSvgView));
      // 360 / (1600 / 1400) = 315，绝不撑出 1400 高度空白。
      expect(size.width, closeTo(360, 1.0));
      expect(size.height, closeTo(315, 2.0));
    });

    testWidgets('并发同键 render 请求安全分发独立 clone 且中途 clearCache 不崩溃', (
      tester,
    ) async {
      const svg =
          '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 50" width="100" height="50">'
          '<defs><filter id="f"><feGaussianBlur stdDeviation="1"/></filter></defs>'
          '<rect width="100" height="50" fill="#43a047" filter="url(#f)"/></svg>';

      final results = await tester.runAsync(() async {
        final f1 = SvgResvgService.render(svg, maxWidth: 256, maxHeight: 128);
        final f2 = SvgResvgService.render(svg, maxWidth: 256, maxHeight: 128);
        final list = await Future.wait([f1, f2]);
        // 立刻清空全局缓存，已派发给调用方的独立 clone 必须仍可正常使用与释放。
        SvgResvgService.clearCache();
        return list;
      });
      expect(results, isNotNull);
      expect(results![0], isNotNull);
      expect(results[1], isNotNull);
      expect(results[0]!.image.width, greaterThan(0));
      expect(results[1]!.image.width, greaterThan(0));
      results[0]!.image.dispose();
      results[1]!.image.dispose();
    });
  });
}
