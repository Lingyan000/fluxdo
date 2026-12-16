import 'dart:async';
import 'dart:typed_data';

import 'package:common_ui/common_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show CodeBlockNode;
import 'package:fluxdo_render/editor.dart' show IslandBlock;
import 'package:fluxdo_render/semantic_editor.dart'
    show SemanticEditorProjection;
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../services/diagram_renderer.dart';
import '../../utils/dialog_utils.dart';
import 'rich_composer/semantic_composer_codec.dart';

Widget? buildDiagramPreview(BuildContext context, CodeBlockNode node) =>
    node.isDiagram
    ? DiagramPreview(source: node.code, engine: node.graphvizEngine)
    : null;

/// 同一份图表源码在插入、富文本和帖子预览中共用本地渲染路径。
class DiagramPreview extends StatefulWidget {
  const DiagramPreview({
    super.key,
    required this.source,
    this.engine,
    this.showSourceButton = true,
  });

  final String source;
  final String? engine;
  final bool showSourceButton;

  @override
  State<DiagramPreview> createState() => _DiagramPreviewState();
}

class _DiagramPreviewState extends State<DiagramPreview> {
  Timer? _timer;
  Completer<void>? _cancel;
  Uint8List? _image;
  String? _error;
  bool _sourceVisible = false;
  bool? _dark;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (dark != _dark) {
      _dark = dark;
      _schedule();
    }
  }

  @override
  void didUpdateWidget(DiagramPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source ||
        oldWidget.engine != widget.engine) {
      _schedule();
    }
  }

  void _schedule() {
    _timer?.cancel();
    _cancel?.complete();
    _image = null;
    _error = null;
    final cancel = _cancel = Completer<void>();
    if (widget.source.trim().isEmpty) return;
    _timer = Timer(const Duration(milliseconds: 280), () async {
      try {
        final image = await DiagramRenderer.render(
          source: widget.source,
          engine: widget.engine,
          dark: _dark!,
          cancelled: cancel.future,
        );
        if (!cancel.isCompleted) setState(() => _image = image);
      } catch (e) {
        if (!cancel.isCompleted) {
          setState(() => _error = e is FormatException ? e.message : '');
        }
      }
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    _cancel?.complete();
    super.dispose();
  }

  void _zoom(Uint8List image) {
    showAppDialog<void>(
      context: context,
      builder: (context) => Dialog.fullscreen(
        child: Stack(
          fit: StackFit.expand,
          children: [
            InteractiveViewer(
              maxScale: 10,
              child: Image.memory(image, fit: BoxFit.contain),
            ),
            const Align(alignment: Alignment.topRight, child: CloseButton()),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.source.trim().isEmpty) return const SizedBox.shrink();
    final s = context.l10n;
    final theme = Theme.of(context);
    final image = _image;
    final error = _error;
    final source = _sourceVisible && widget.showSourceButton;
    return Material(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: context.shapes.borderRadius(12),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.showSourceButton)
            Padding(
              padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      widget.engine == null
                          ? 'Mermaid'
                          : 'Graphviz · ${widget.engine}',
                      style: theme.textTheme.labelMedium,
                    ),
                  ),
                  IconButton(
                    icon: Icon(
                      source ? Icons.account_tree_outlined : Icons.code_rounded,
                    ),
                    tooltip: source ? s.common_preview : s.editor_showSource,
                    onPressed: () => setState(() => _sourceVisible = !source),
                  ),
                ],
              ),
            ),
          if (source)
            Padding(
              padding: const EdgeInsets.all(12),
              child: SelectableText(
                widget.source,
                style: theme.textTheme.bodySmall?.copyWith(
                  fontFamily: 'monospace',
                ),
              ),
            )
          else if (error != null)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    s.editor_diagramFailed,
                    style: theme.textTheme.titleSmall,
                  ),
                  if (error.isNotEmpty)
                    Text(error, style: theme.textTheme.bodySmall),
                  TextButton.icon(
                    icon: const Icon(Icons.refresh_rounded),
                    label: Text(s.common_retry),
                    onPressed: () => setState(_schedule),
                  ),
                ],
              ),
            )
          else if (image != null)
            Tooltip(
              message: s.common_fullscreenOpen,
              child: InkWell(
                onTap: () => _zoom(image),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 300),
                  child: Image.memory(image, fit: BoxFit.contain),
                ),
              ),
            )
          else
            const SizedBox(
              height: 96,
              child: Center(child: LoadingSpinner.standard()),
            ),
        ],
      ),
    );
  }
}

/// 原地编辑包含整段围栏或 BBCode。复用正式解析器，避免把普通代码和半截标签当成图表。
class DiagramDraftPreview extends StatefulWidget {
  const DiagramDraftPreview({
    super.key,
    required this.source,
    required this.codec,
  });
  final String source;
  final SemanticComposerCodec codec;

  @override
  State<DiagramDraftPreview> createState() => _DiagramDraftPreviewState();
}

class _DiagramDraftPreviewState extends State<DiagramDraftPreview> {
  Timer? _timer;
  CodeBlockNode? _node;
  bool _invalid = false;

  @override
  void initState() {
    super.initState();
    _schedule();
  }

  @override
  void didUpdateWidget(DiagramDraftPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    final source = widget.source;
    _timer = Timer(const Duration(milliseconds: 180), () async {
      CodeBlockNode? diagram;
      try {
        final document = (await widget.codec.import(
          source,
          guarded: false,
        )).document;
        if (document != null && document.content.length == 1) {
          final blocks = SemanticEditorProjection.project(document).blocks;
          final node = blocks.whereType<IslandBlock>().firstOrNull?.node;
          if (node is CodeBlockNode && node.isDiagram) {
            diagram = node;
          }
        }
      } catch (_) {
        // 未完成的源码暂时没有可预览节点，不触发正文替换。
      }
      if (!mounted || widget.source != source) return;
      setState(() {
        _node = diagram;
        _invalid = diagram == null;
      });
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final node = _node;
    if (node == null) {
      return _invalid
          ? Text(context.l10n.editor_invalidElement)
          : const SizedBox.shrink();
    }
    return DiagramPreview(
      source: node.code,
      engine: node.graphvizEngine,
      showSourceButton: false,
    );
  }
}
