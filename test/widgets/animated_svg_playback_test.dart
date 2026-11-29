import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/content/animated_svg_view.dart';
import 'package:fluxdo/services/animated_svg_document_cache.dart';
import 'package:material_ui/material_ui.dart';
import 'package:visibility_detector/visibility_detector.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => VisibilityDetectorController.instance.updateInterval = Duration.zero,
  );
  Future<void> pump(
    WidgetTester tester,
    String source, {
    bool autoPlay = false,
  }) => tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 100,
          child: AnimatedSvgView(
            svgSource: source,
            autoPlay: autoPlay,
            cacheToDisk: false,
          ),
        ),
      ),
    ),
  );
  Future<void> waitFor(WidgetTester tester, bool Function() predicate) async {
    for (var i = 0; i < 150 && !predicate(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(predicate(), isTrue);
  }

  testWidgets('只有未使用的动画定义时不显示播放按钮，自动播放入口仍显示图片', (tester) async {
    const svg =
        '''<svg xmlns="http://www.w3.org/2000/svg" width="100" height="60">
      <style>.unused {animation: spin 1s infinite;} @keyframes spin {to {opacity:0;}}</style>
      <rect width="100" height="60" fill="red"/>
    </svg>''';
    await pump(tester, svg);
    await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    expect(find.byIcon(Symbols.play_arrow_rounded), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    // 同源码命中内存首帧时也要记住没有动画。
    await pump(tester, svg);
    expect(find.byType(RawImage), findsOneWidget);
    expect(find.byIcon(Symbols.play_arrow_rounded), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    await pump(tester, svg, autoPlay: true);
    final paint = find.descendant(
      of: find.byType(AnimatedSvgView),
      matching: find.byType(CustomPaint),
    );
    await waitFor(tester, () => paint.evaluate().isNotEmpty);
    expect(find.byIcon(Symbols.play_arrow_rounded), findsNothing);
    expect(find.byIcon(Symbols.pause_rounded), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('点击播放后画面像素随时间变化，暂停后停止变化', (tester) async {
    final parses = await tester.runAsync(AnimatedSvgDocumentCache.parseCount);
    await pump(
      tester,
      '''<svg xmlns="http://www.w3.org/2000/svg" width="100" height="60">
      <rect width="100" height="60" fill="red"/>
      <rect width="20" height="60" fill="white">
        <animate attributeName="x" values="0;80;0" dur="2s" repeatCount="indefinite"/>
      </rect>
    </svg>''',
    );
    await waitFor(
      tester,
      () => find.byIcon(Symbols.play_arrow_rounded).evaluate().isNotEmpty,
    );
    await tester.tap(find.byIcon(Symbols.play_arrow_rounded));
    await waitFor(
      tester,
      () => find.byIcon(Symbols.pause_rounded).evaluate().isNotEmpty,
    );
    expect(
      await tester.runAsync(AnimatedSvgDocumentCache.parseCount),
      parses! + 1,
    );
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
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 350)),
    );
    await tester.pump(const Duration(milliseconds: 100));
    final second = await pixels();
    expect(second, isNot(first));
    await tester.tap(find.byIcon(Symbols.pause_rounded));
    await tester.pump();
    final paused = await pixels();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 150)),
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(await pixels(), paused);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('已有首帧进入自动播放立即显示，后台复用解析结果', (tester) async {
    const svg =
        '''<svg width="80" height="60"><rect width="80" height="60" fill="blue">
      <animate attributeName="opacity" values="1;.5;1" dur="3s" repeatCount="indefinite"/>
    </rect></svg>''';
    await pump(tester, svg);
    await waitFor(tester, () => find.byType(RawImage).evaluate().isNotEmpty);
    final parses = await tester.runAsync(AnimatedSvgDocumentCache.parseCount);
    await tester.pumpWidget(const SizedBox.shrink());
    await pump(tester, svg, autoPlay: true);
    expect(find.byType(RawImage), findsOneWidget);
    await waitFor(
      tester,
      () => find.byIcon(Symbols.pause_rounded).evaluate().isNotEmpty,
    );
    expect(await tester.runAsync(AnimatedSvgDocumentCache.parseCount), parses);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('解析期间关闭自动播放，准备完成后也保持暂停', (tester) async {
    const svg = '''<svg width="80" height="60">
      <rect width="80" height="60" fill="green">
        <animate attributeName="opacity" values="1;.4;1" dur="4s" repeatCount="indefinite"/>
      </rect></svg>''';
    await pump(tester, svg, autoPlay: true);
    await pump(tester, svg);
    final paint = find.descendant(
      of: find.byType(AnimatedSvgView),
      matching: find.byType(CustomPaint),
    );
    await waitFor(tester, () => paint.evaluate().isNotEmpty);
    expect(find.byIcon(Symbols.pause_rounded), findsNothing);
    expect(find.byIcon(Symbols.play_arrow_rounded), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
