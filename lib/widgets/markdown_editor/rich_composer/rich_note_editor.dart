import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show NodeFactory;
import 'package:fluxdo_render/semantic_editor.dart';

import '../../../l10n/s.dart';
import '../../../utils/dialog_utils.dart';
import '../composer_anchored_panel.dart';
import 'rich_editor_tools.dart';

/// 内容在独立文档里编辑。仅确认时把语义节点交还正文，取消不产生撤销记录。
Future<SemanticNode?> showRichNoteEditor(
  BuildContext context, {
  required NodeFactory nodeFactory,
  SemanticNode? initial,
  Rect? anchor,
  int? number,
  bool excerpt = false,
}) {
  final panel = _RichNoteEditor(
    initial: initial,
    number: number,
    excerpt: excerpt,
    nodeFactory: nodeFactory,
  );
  if (anchor != null && anchor.isFinite && !anchor.isEmpty) {
    return showComposerAnchoredPanel<SemanticNode>(
      context: context,
      globalAnchor: anchor,
      width: 380,
      fitBesideAnchor: true,
      builder: (_) => panel,
    );
  }
  return showAppDialog<SemanticNode>(
    context: context,
    builder: (_) => FluxDialog(child: SizedBox(width: 420, child: panel)),
  );
}

class _RichNoteEditor extends StatefulWidget {
  const _RichNoteEditor({
    required this.initial,
    required this.nodeFactory,
    required this.number,
    required this.excerpt,
  });

  final SemanticNode? initial;
  final NodeFactory nodeFactory;
  final int? number;
  final bool excerpt;

  @override
  State<_RichNoteEditor> createState() => _RichNoteEditorState();
}

class _RichNoteEditorState extends State<_RichNoteEditor> {
  late final SemanticEditorSession _session;
  final _focus = FocusNode();

  @override
  void initState() {
    super.initState();
    _session = SemanticEditorSession(
      widget.initial ??
          SemanticNode('doc', content: [SemanticNode('paragraph')]),
    );
    final editor = _session.editor;
    final last = editor.blocks.whereType<TextBlock>().last;
    editor.updateSelection(
      EditorSelection.collapsed(
        EditorPosition(blockId: last.id, offset: last.selectionLength),
      ),
    );
  }

  @override
  void dispose() {
    _focus.dispose();
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final editor = _session.editor;
    final theme = FluxTheme.of(context);
    final number = widget.number;
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.excerpt
                ? s.editor_excerpt
                : number == null
                ? s.editor_footnote
                : '${s.editor_footnote} [$number]',
            style: theme.textTheme.titleMedium,
          ),
          if (widget.excerpt) ...[
            const SizedBox(height: 4),
            Text(s.editor_excerptHint, style: theme.textTheme.bodySmall),
          ],
          ListenableBuilder(
            listenable: editor,
            builder: (context, _) {
              final snapshot = RichToolSnapshot.fromEditor(editor);
              return SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    for (final tool in selectionFormatTools)
                      if (tool.inlineMark case final mark?)
                        FluxIconButton(
                          label: tool.label,
                          selected: snapshot.has(mark),
                          onPressed: () {
                            editor.toggleMark(mark);
                            _focus.requestFocus();
                          },
                          icon: tool.leading(
                            size: 16,
                            active: snapshot.has(mark),
                          ),
                        ),
                  ],
                ),
              );
            },
          ),
          const FluxDivider.group(height: 1, indent: 0, endIndent: 0),
          Flexible(
            child: SizedBox(
              height: 136,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ListenableBuilder(
                    listenable: editor,
                    builder: (context, _) => editor.isEmptyDocument
                        ? IgnorePointer(
                            child: Text(
                              widget.excerpt
                                  ? s.editor_excerptPlaceholder
                                  : s.editor_footnoteHint,
                              style: theme.textTheme.bodyMedium?.copyWith(
                                color: theme.colors.secondary,
                              ),
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  FluxdoEditor(
                    state: editor,
                    autofocus: true,
                    focusNode: _focus,
                    nodeFactory: widget.nodeFactory,
                    excerptLabel: s.editor_excerpt,
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          OverflowBar(
            alignment: MainAxisAlignment.end,
            spacing: 8,
            children: [
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () => Navigator.of(context).pop(),
                child: Text(s.common_cancel),
              ),
              ListenableBuilder(
                listenable: editor,
                builder: (context, _) => FluxButton(
                  onPressed: editor.isEmptyDocument
                      ? null
                      : () => Navigator.of(context).pop(_session.exportTree()),
                  child: Text(s.common_confirm),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
