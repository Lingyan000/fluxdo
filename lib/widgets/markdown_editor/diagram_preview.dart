import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show CodeBlockNode;
import 'package:fluxdo_render/editor.dart' show IslandBlock;
import 'package:fluxdo_render/semantic_editor.dart'
    show SemanticEditorProjection;

import '../../l10n/s.dart';
import '../content/diagram_view.dart';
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
    this.delay = const Duration(milliseconds: 280),
  });

  final String source;
  final String? engine;
  final bool showSourceButton;
  final Duration delay;

  @override
  State<DiagramPreview> createState() => _DiagramPreviewState();
}

class _DiagramPreviewState extends State<DiagramPreview> {
  bool _sourceVisible = false;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = FluxTheme.of(context);
    final source = _sourceVisible && widget.showSourceButton;
    return FluxSurface(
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
                  FluxIconButton(
                    icon: AppIcon(
                      !source
                          ? AppIcons.sourceCode
                          : widget.engine == null
                          ? AppIcons.flowchart
                          : AppIcons.graphviz,
                    ),
                    label: source ? s.common_preview : s.editor_showSource,
                    onPressed: () => setState(() => _sourceVisible = !source),
                  ),
                ],
              ),
            ),
          _DiagramViewport(
            child: widget.source.trim().isEmpty
                ? const SizedBox.shrink()
                : IndexedStack(
                    index: source ? 1 : 0,
                    sizing: StackFit.expand,
                    children: [
                      DiagramView(
                        source: widget.source,
                        engine: widget.engine,
                        delay: widget.delay,
                        keepFrameWhileEditing: !widget.showSourceButton,
                        loading: const Center(child: FluxSpinner.standard()),
                        errorBuilder: (error, retry) => SingleChildScrollView(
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
                              FluxButton(
                                variant: FluxButtonVariant.plain,
                                icon: AppIcon(AppIcons.reload),
                                onPressed: retry,
                                child: Text(s.common_retry),
                              ),
                            ],
                          ),
                        ),
                        builder: (canvas, openViewer) => FluxTooltip(
                          message: s.common_fullscreenOpen,
                          child: FluxPressable(onTap: openViewer, child: canvas),
                        ),
                      ),
                      if (source)
                        SingleChildScrollView(
                          padding: const EdgeInsets.all(12),
                          child: FluxSelectableText(
                            widget.source,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontFamily: 'monospace',
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }
}

/// 预览占位、图片、源码和错误使用相同的约束，正文再长也只在框内滚动。
class _DiagramViewport extends StatelessWidget {
  const _DiagramViewport({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxHeight: 300),
    child: AspectRatio(aspectRatio: 16 / 9, child: child),
  );
}

/// 原地编辑包含整段围栏或 BBCode。复用正式解析器，避免把普通代码和半截标签当成图表。
class DiagramDraftPreview extends StatefulWidget {
  const DiagramDraftPreview({
    super.key,
    required this.source,
    required this.codec,
    required this.initial,
  });
  final String source;
  final SemanticComposerCodec codec;
  final CodeBlockNode initial;

  @override
  State<DiagramDraftPreview> createState() => _DiagramDraftPreviewState();
}

class _DiagramDraftPreviewState extends State<DiagramDraftPreview> {
  Timer? _timer;
  late CodeBlockNode? _node = widget.initial;

  @override
  void didUpdateWidget(DiagramDraftPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.initial.id != widget.initial.id) {
      _timer?.cancel();
      _node = widget.initial;
    } else if (oldWidget.source != widget.source) {
      _schedule();
    }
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
      setState(() => _node = diagram);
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
      return _DiagramViewport(
        child: Center(child: Text(context.l10n.editor_invalidElement)),
      );
    }
    return DiagramPreview(
      source: node.code,
      engine: node.graphvizEngine,
      showSourceButton: false,
      delay: Duration.zero,
    );
  }
}
