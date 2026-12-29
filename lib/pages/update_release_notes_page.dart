import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show BlockNode, HtmlChunker, ListNode, ParagraphParser;
import 'package:markdown/markdown.dart' as md;

import '../l10n/s.dart';
import '../services/update_service.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/update_release_notes.dart';

class UpdateReleaseNotesPage extends StatefulWidget {
  const UpdateReleaseNotesPage({
    super.key,
    required this.info,
    required this.onOpenRelease,
  });

  final UpdateInfo info;
  final VoidCallback onOpenRelease;

  @override
  State<UpdateReleaseNotesPage> createState() => _UpdateReleaseNotesPageState();
}

typedef _Document = ({String html, List<BlockNode> blocks});

_Document _parseNotes(String notes) {
  final html = md.markdownToHtml(notes);
  final blocks = <BlockNode>[];
  // 一个版本常把几十条修改合在同一列表。按列表项分组，保留嵌套内容和序号。
  const batch = 8;
  for (final node in ParagraphParser().parse(html)) {
    if (node is! ListNode || node.items.length <= batch) {
      blocks.add(node);
      continue;
    }
    for (int i = 0; i < node.items.length; i += batch) {
      blocks.add(
        ListNode(
          id: node.id,
          ordered: node.ordered,
          items: node.items.sublist(i, math.min(i + batch, node.items.length)),
          start: node.ordered ? node.start + i : node.start,
          depth: node.depth,
          loose: node.loose,
          textAlign: node.textAlign,
        ),
      );
    }
  }
  return (html: html, blocks: blocks);
}

class _UpdateReleaseNotesPageState extends State<UpdateReleaseNotesPage> {
  late final _document = _load(widget.info.releaseNotes);

  Future<_Document> _load(String notes) async {
    if (notes.length > HtmlChunker.chunkThreshold) {
      return compute(_parseNotes, notes);
    }
    return _parseNotes(notes);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return SettingsScaffold(
      title: l.update_changelog,
      isSubpage: true,
      maxContentWidth: SettingsPresentation.maxContentWidth,
      actions: [
        FluxIconButton(
          label: 'GitHub',
          icon: AppIcon(AppIcons.openInNew),
          onPressed: widget.onOpenRelease,
        ),
      ],
      scrollBody: (topInset) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: SettingsPresentation.maxContentWidth,
          ),
          child: FutureBuilder(
            future: _document,
            builder: (context, snapshot) {
              final doc = snapshot.data;
              if (doc == null && !snapshot.hasError) {
                return const Center(child: FluxSpinner.standard());
              }
              return ListView.builder(
                padding: EdgeInsets.fromLTRB(
                  28,
                  topInset + 8,
                  28,
                  MediaQuery.paddingOf(context).bottom + 24,
                ),
                itemCount: 1 + (doc?.blocks.length ?? 1),
                itemBuilder: (context, index) {
                  if (index == 0) {
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(
                        'v${widget.info.remoteVersion}',
                        style: FluxTheme.of(context).text.body.copyWith(
                          color: FluxTheme.of(context).colors.secondary,
                        ),
                      ),
                    );
                  }
                  if (doc == null) return Text(widget.info.releaseNotes);
                  return UpdateReleaseNotes.block(
                    html: doc.html,
                    blocks: doc.blocks,
                    index: index - 1,
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }
}
