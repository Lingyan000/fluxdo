import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/rich_note_editor.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show NodeFactory;
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:flutter/widgets.dart';

import 'composer_interaction_test.dart' show pumpApp;

void main() {
  for (final desktop in [true, false]) {
    testWidgets('${desktop ? "编号旁浮层" : "移动弹框"}可直接加粗、撤销并确认脚注', (tester) async {
      await pumpApp(tester, const FluxScaffold(body: SizedBox()), desktop: desktop);
      final ctx = tester.element(find.byType(FluxScaffold));
      final original = SemanticNode(
        'doc',
        content: [
          SemanticNode(
            'paragraph',
            content: [SemanticNode('text', text: '脚注正文')],
          ),
        ],
      );
      final result = showRichNoteEditor(
        ctx,
        nodeFactory: NodeFactory(),
        initial: original,
        number: 1,
        anchor: desktop ? const Rect.fromLTWH(120, 155, 18, 16) : null,
      );
      await tester.pumpAndSettle();
      expect(find.text('${S.current.editor_footnote} [1]'), findsOneWidget);
      final editor = tester
          .widget<FluxdoEditor>(find.byType(FluxdoEditor))
          .state;
      final block = editor.blocks.first;
      editor.updateSelection(
        EditorSelection(
          base: EditorPosition(blockId: block.id, offset: 0),
          extent: EditorPosition(blockId: block.id, offset: 2),
        ),
      );
      await tester.pump();
      await tester.tap(find.byTooltip(S.current.toolPanel_bold));
      await tester.pump();
      expect(editor.exportMarkdown(), '**脚注**正文');
      editor.undo();
      expect(editor.exportMarkdown(), '脚注正文');
      editor.redo();
      await tester.pump();
      await tester.tap(find.text(S.current.common_confirm));
      await tester.pumpAndSettle();
      final note = await result;
      expect(
        const SemanticDocumentCodec().serialize(
          footnoteFragment(note!.content),
        ),
        '^[**脚注**正文]',
      );
      expect(const SemanticDocumentCodec().serialize(original), '脚注正文');
    });
  }
}
