import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show BlockNode, FluxdoTypographySpec;
import 'package:markdown/markdown.dart' as md;

import '../utils/fluxdo_render_callbacks.dart';

/// 启动提醒显示整篇，独立阅读页复用相同的渲染样式，按块显示已解析的正文。
class UpdateReleaseNotes extends StatelessWidget {
  UpdateReleaseNotes(String notes, {super.key})
    : html = md.markdownToHtml(notes),
      blocks = const [],
      index = 0;

  const UpdateReleaseNotes.block({
    super.key,
    required this.html,
    required this.blocks,
    required this.index,
  });

  final String html;
  final List<BlockNode> blocks;
  final int index;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final style = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
      height: 1.5,
      fontSize: 14,
    );
    final block = blocks.elementAtOrNull(index);
    final previous = index > 0 ? blocks[index - 1] : null;
    final next = blocks.elementAtOrNull(index + 1);
    // 同一列表的切片不引入段落间距，只保留列表项本身的间隔。
    final continued = block != null && previous?.id == block.id;
    final body = FluxdoRenderCallbacks.generic(heroTagNamespace: 'update_notes')
        .render(
          cookedHtml: html,
          baseTextStyle: style,
          selectionEnabled: false,
          parsedNodes: block == null ? null : [block],
          chunkIndex: index,
          chunkCount: block == null ? null : blocks.length,
          previousBlock: previous,
          nextBlock: next,
          trimTopMargin: continued,
          trimBottomMargin: block != null && next?.id == block.id,
        );
    if (!continued) return body;
    return Padding(
      padding: EdgeInsets.only(
        top: (style?.fontSize ?? 14) * FluxdoTypographySpec.listItemSpacingEm,
      ),
      child: body,
    );
  }
}
