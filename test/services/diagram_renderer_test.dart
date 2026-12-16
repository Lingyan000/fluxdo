import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/diagram_renderer.dart';
import 'package:fluxdo/services/svg_resvg_service.dart';
import 'package:mermaid_core/mermaid_core.dart' as core;
import 'package:mermaid_flutter/mermaid_flutter.dart';

Future<DiagramFrame> render(
  String source, {
  String? engine,
  bool dark = false,
  Completer<void>? cancel,
}) async {
  final token = cancel ?? Completer<void>();
  try {
    return await DiagramRenderer.render(
      source: source,
      engine: engine,
      dark: dark,
      cancelled: token.future,
    );
  } finally {
    if (!token.isCompleted) token.complete();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(SvgResvgService.debugReset);

  test('Mermaid 后台排版与 Flutter 实测字宽一致，支持中文、暗色、时序图和位图导出', () async {
    for (final source in [
      'flowchart LR\n  A[编辑正文] --> B{是否发布}\n  B --> |是| C[已发布]',
      'sequenceDiagram\n  Alice->>Bob: 你好，世界\n  Bob-->>Alice: ok',
      'flowchart LR\n  subgraph S[编辑器]\n  A-->B\n  end\n  B-->C',
    ]) {
      for (final dark in [false, true]) {
        final frame = await render(source, dark: dark) as MermaidFrame;
        final expected = core.Mermaid(
          measurer: const FlutterTextMeasurer(),
          theme: dark ? MermaidTheme.darkTheme : MermaidTheme.defaultTheme,
          appearance: MermaidAppearance.classic,
          layout: MermaidLayout.dagre,
        ).render(source);
        expect(frame.scene.size.width, expected.size.width);
        expect(frame.scene.size.height, expected.size.height);
        expect(
          core.renderSceneToSvg(frame.scene),
          core.renderSceneToSvg(expected),
        );
        final png = await frame.toPng(const ui.Color(0xff333333));
        expect(png.take(8), [137, 80, 78, 71, 13, 10, 26, 10]);
      }
    }
  });

  test('Graphviz 六种布局均经过本地原生库及 SVG 光栅化，缓存命中提供独立句柄', () async {
    const source =
        'graph { a [label="草稿"]; a -- b; b -- c; a -- c; d -- c; e -- c; e -- a; }';
    for (final engine in DiagramRenderer.graphvizEngines) {
      final frame = await render(source, engine: engine) as GraphvizFrame;
      expect(frame.image.width, greaterThan(10));
      expect(frame.image.height, greaterThan(10));
      frame.dispose();
    }
    final first = await render(source, engine: 'dot') as GraphvizFrame;
    final second = await render(source, engine: 'unsupported') as GraphvizFrame;
    expect(first.image.isCloneOf(second.image), isTrue);
    first.dispose();
    SvgResvgService.clearCache();
    expect(await second.image.toByteData(), isNotNull);
    second.dispose();
  });

  test('语法错误保留行号，拒绝过长输入，取消不影响后续排版', () async {
    final syntax = isA<FormatException>().having(
      (e) => e.message,
      'line',
      contains('line 2'),
    );
    await expectLater(render('flowchart LR\n A[未闭合 --> B'), throwsA(syntax));
    await expectLater(
      render('digraph {\n A -> ;\n}', engine: 'dot'),
      throwsA(syntax),
    );
    for (final engine in [null, 'dot']) {
      await expectLater(
        render('x' * 50001, engine: engine),
        throwsFormatException,
      );
      final cancel = Completer<void>();
      final result = render(
        engine == null ? 'flowchart LR\n A-->B' : 'digraph {a -> b}',
        engine: engine,
        cancel: cancel,
      );
      cancel.complete();
      await expectLater(result, throwsFormatException);
    }
    expect(await render('graph LR\n A-->B'), isA<MermaidFrame>());
  });
}
