import 'package:app_icons/app_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/mermaid_viewer_page.dart';
import 'package:fluxdo/services/diagram_renderer.dart';
import 'package:fluxdo/services/svg_resvg_service.dart';
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/widgets/common/image_capture_scope.dart';
import 'package:fluxdo/widgets/content/diagram_view.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_element_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_elements.dart';
import 'package:fluxdo/widgets/markdown_editor/diagram_preview.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show CodeBlockNode, ScreenshotMode;
import 'package:material_ui/material_ui.dart';

import 'composer_interaction_test.dart' show pumpApp;
import 'diagram_test_utils.dart';

void main() {
  tearDown(SvgResvgService.debugReset);

  testWidgets('图表重排保留上一帧，清空、换行、报错和恢复均不移动输入框和按钮', (tester) async {
    tester.view.physicalSize = const Size(920, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await pumpApp(tester, const Scaffold(body: SizedBox()));
    final result = composeElement(
      tester.element(find.byType(Scaffold)),
      ComposerElement.mermaid,
      'flowchart LR\n A-->B',
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 250));
    final field = find.byType(TextField);
    final preview = find.byType(DiagramPreview);
    final confirm = find.text(S.current.common_confirm);
    final geometry = [field, preview, confirm].map(tester.getRect).toList();
    void stable() =>
        expect([field, preview, confirm].map(tester.getRect), geometry);
    await waitForDiagram(tester, mermaidWithLabel('A'));
    stable();
    await tester.enterText(
      field,
      'flowchart TD\n X-->Y\n Y-->Z\n Z-->P\n P-->Q\n Q-->R',
    );
    await tester.pump();
    expect(mermaidWithLabel('A'), findsOneWidget);
    stable();
    await waitForDiagram(tester, mermaidWithLabel('R'));
    expect(mermaidWithLabel('A'), findsNothing);
    stable();
    await tester.enterText(field, 'flowchart LR\n A[未闭合 --> B');
    await tester.pump();
    await waitForDiagram(tester, find.text(S.current.editor_diagramFailed));
    expect(find.byType(DiagramCanvas), findsNothing);
    stable();
    await tester.enterText(field, '');
    await tester.pump();
    stable();
    await tester.enterText(field, 'flowchart LR\n M-->N');
    await tester.pump();
    await waitForDiagram(tester, mermaidWithLabel('N'));
    stable();
    await tester.tap(confirm);
    await tester.pumpAndSettle();
    expect(await result, contains('M-->N'));
  });

  testWidgets('Mermaid 在启动期间超时也会释放排版队列，随后重试可正常出图', (tester) async {
    await pumpApp(
      tester,
      const Scaffold(body: DiagramPreview(source: 'flowchart LR\n A-->B')),
    );
    // 暂不让后台 isolate 回传消息，直接推进模拟时钟越过超时。
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(seconds: 13));
    await tester.pump();
    expect(find.text(S.current.editor_diagramFailed), findsOneWidget);
    await tester.tap(find.text(S.current.common_retry));
    await waitForDiagram(tester, mermaidWithLabel('B'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('编辑器丢弃旧排版，支持查看源码、缩放和错误重试', (tester) async {
    final input = ValueNotifier('flowchart LR\n A-->B');
    addTearDown(input.dispose);
    await pumpApp(
      tester,
      Scaffold(
        body: ValueListenableBuilder(
          valueListenable: input,
          builder: (_, source, _) => DiagramPreview(source: source),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 281));
    input.value = 'flowchart LR\n A[未闭合 --> B';
    await tester.pump();
    await waitForDiagram(tester, find.textContaining('line 2'));
    expect(find.byType(DiagramCanvas), findsNothing);
    await tester.tap(find.text(S.current.common_retry));
    await tester.pump();
    expect(find.textContaining('line 2'), findsNothing);
    input.value = 'flowchart LR\n  A[草稿] --> B[发布]';
    await tester.pump();
    await waitForDiagram(tester);
    expect(
      tester.widget<DiagramCanvas>(find.byType(DiagramCanvas)).frame,
      isA<MermaidFrame>(),
    );
    await tester.tap(find.byType(DiagramCanvas));
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.tap(find.byType(CloseButton));
    await tester.pumpAndSettle();
    final before = tester.getRect(find.byType(DiagramPreview));
    await tester.tap(find.byTooltip(S.current.editor_showSource));
    await tester.pump();
    expect(find.text(input.value), findsOneWidget);
    expect(tester.getRect(find.byType(DiagramPreview)), before);
    await tester.tap(find.byTooltip(S.current.common_preview));
    await tester.pump();
    expect(find.byType(DiagramCanvas), findsOneWidget);
    expect(tester.getRect(find.byType(DiagramPreview)), before);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('正文 Mermaid 离屏截图会等本地矢量图，高清查看不依赖网络', (tester) async {
    final callbacks = FluxdoRenderCallbacks.generic(
      heroTagNamespace: 'diagram-test',
    );
    const node = CodeBlockNode(
      id: 'post-diagram',
      language: 'mermaid',
      code: 'graph TD\n A --> B',
    );
    final capture = ImageCaptureController();
    await pumpApp(
      tester,
      Scaffold(
        body: ImageCaptureScope(
          controller: capture,
          child: ScreenshotMode(
            enabled: true,
            child: Builder(
              builder: (context) => callbacks.codeBlockBuilder(context, node)!,
            ),
          ),
        ),
      ),
    );
    await waitForDiagram(tester);
    final ready = capture.waitForPaint();
    await tester.pump();
    expect(await ready, isTrue);
    final before = tester.getSize(find.byType(AspectRatio).first);
    await tester.tap(find.byIcon(Symbols.pan_zoom_rounded));
    await tester.pump();
    await waitForDiagram(
      tester,
      find.descendant(
        of: find.byType(MermaidViewerPage),
        matching: find.byType(DiagramCanvas),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(InteractiveViewer), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.codeBlock_code));
    await tester.pumpAndSettle();
    expect(find.text(S.current.codeBlock_chart), findsOneWidget);
    expect(tester.getSize(find.byType(AspectRatio).first), before);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('正文 Graphviz 使用本地像素，普通 dot 围栏仍显示代码', (tester) async {
    final callbacks = FluxdoRenderCallbacks.generic(
      heroTagNamespace: 'graphviz-test',
    );
    const dot = 'digraph {a -> b}';
    await pumpApp(
      tester,
      Scaffold(
        body: Builder(
          builder: (context) {
            expect(
              callbacks.codeBlockBuilder(
                context,
                const CodeBlockNode(id: 'plain', language: 'dot', code: dot),
              ),
              isNull,
            );
            return callbacks.codeBlockBuilder(
              context,
              const CodeBlockNode(
                id: 'graphviz',
                graphvizEngine: 'circo',
                code: dot,
              ),
            )!;
          },
        ),
      ),
    );
    await waitForDiagram(tester);
    final graph = tester
        .widget<DiagramCanvas>(find.byType(DiagramCanvas))
        .frame;
    expect(graph, isA<GraphvizFrame>());
    await tester.pumpWidget(const SizedBox());
    expect((graph as GraphvizFrame).image.debugDisposed, isTrue);
  });
}
