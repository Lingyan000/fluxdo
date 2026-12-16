import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/diagram_renderer.dart';
import 'package:fluxdo/widgets/content/diagram_view.dart';
import 'package:mermaid_core/mermaid_core.dart' show renderSceneToSvg;

Finder mermaidWithLabel(String label) => find.byWidgetPredicate((widget) {
  if (widget case DiagramCanvas(frame: MermaidFrame(:final scene))) {
    return renderSceneToSvg(scene).contains('>$label<');
  }
  return false;
});

/// 真实排版线程要在测试时钟之外运行，单独推进模拟帧会先触发排版超时。
Future<void> waitForDiagram(WidgetTester tester, [Finder? target]) async {
  final finder = target ?? find.byType(DiagramCanvas);
  for (var i = 0; i < 180 && finder.evaluate().isEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 15)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(finder, findsWidgets);
  expect(tester.takeException(), isNull);
}
