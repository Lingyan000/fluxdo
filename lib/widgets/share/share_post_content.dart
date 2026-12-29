import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart';

import '../../models/topic.dart';
import '../../utils/fluxdo_render_callbacks.dart';
import '../post/post_item/render_parse_cache.dart';

/// 一楼只准备一次正文。切版式和配色时保留解析结果与回调，沿用阅读页的预处理。
FluxdoRender buildSharePostContent(Post post) {
  final parsed = RenderParseCache.shortPost(post);
  final callbacks = FluxdoRenderCallbacks.forPost(
    post: post,
    heroTagNamespace: 'share_${post.id}',
    preprocessedCooked: parsed.preprocessed,
    parsedNodes: parsed.nodes,
  );
  return FluxdoRender(
    cookedHtml: parsed.preprocessed,
    parsedNodes: parsed.nodes,
    selectionEnabled: false,
    screenshotMode: true,
    factory: _ShareNodeFactory(callbacks),
  );
}

/// 静态图不能横滑或播放。轮播逐张铺开，影音和嵌入页用渲染包的静态卡片，
/// 保留正文、代码高亮、引用、脚注、投票等阅读页能力。
class _ShareNodeFactory extends NodeFactory {
  _ShareNodeFactory(FluxdoRenderCallbacks callbacks)
    : super(
        screenshotMode: true,
        emojiImageBuilder: callbacks.emojiImageBuilder,
        imageContentBuilder: callbacks.imageContentBuilder,
        codeBlockHighlighter: callbacks.codeBlockHighlighter,
        codeBlockBuilder: callbacks.codeBlockBuilder,
        pluginBlockBuilder: callbacks.pluginBlockBuilder,
        codeBlockCardBuilder: callbacks.codeBlockCardBuilder,
        quoteAvatarBuilder: callbacks.quoteAvatarBuilder,
        localDateBuilder: callbacks.localDateBuilder,
        mathBlockBuilder: (context, node) {
          final formula = callbacks.mathBlockBuilder(context, node);
          return formula == null
              ? null
              : FittedBox(fit: BoxFit.scaleDown, child: formula);
        },
        mathInlineBuilder: callbacks.mathInlineBuilder,
        oneboxBuilder: callbacks.oneboxBuilder,
        policyBuilder: callbacks.policyBuilder,
        pollBuilder: callbacks.pollBuilder,
        chatTranscriptBuilder: callbacks.chatTranscriptBuilder,
        svgBuilder: callbacks.svgBuilder,
      );

  @override
  Widget buildImageGrid(BuildContext context, ImageGridNode node) {
    // 采用渲染包的单列回退，保留每张图的完整比例。
    return super.buildImageGrid(
      context,
      ImageGridNode(
        id: node.id,
        images: node.images,
        mode: ImageGridMode.carousel,
      ),
    );
  }

  @override
  Widget buildTable(BuildContext context, TableNode node) {
    if (node.columnCount == 0) return const SizedBox.shrink();
    final theme = FluxTheme.of(context);
    final cellFactory = withBaseTextStyle(theme.textTheme.bodySmall);
    final headerFactory = withBaseTextStyle(theme.textTheme.labelMedium);
    // 按实际可用宽度分组，每组保留标识行的首列。单元格沿用富文本换行，
    // 宽表不裁掉右侧列，也不把整张表压成一行小字。
    return LayoutBuilder(
      builder: (context, constraints) {
        // 每列至少容纳四个汉字和两侧内边距，短表尽量在一张表里读完。
        final minWidth = (theme.textTheme.bodySmall?.fontSize ?? 12) * 4 + 12;
        final columns = math.max(2, (constraints.maxWidth / minWidth).floor());
        final tables = <Widget>[];
        for (var start = 0; start < node.columnCount;) {
          final available = start == 0 ? columns : columns - 1;
          final end = math.min(start + available, node.columnCount);
          final indices = [
            if (start > 0) 0,
            for (var i = start; i < end; i++) i,
          ];
          if (start > 0) tables.add(const SizedBox(height: 12));
          tables.add(
            Table(
              border: TableBorder.all(
                color: theme.colorScheme.onSurface.withValues(alpha: .22),
              ),
              children: [
                for (final (index, row) in node.rows.indexed)
                  TableRow(
                    decoration: index == 0 && node.hasHeader
                        ? BoxDecoration(
                            color: theme.colorScheme.onSurface.withValues(
                              alpha: .065,
                            ),
                          )
                        : null,
                    children: [
                      for (final i in indices)
                        Padding(
                          padding: const EdgeInsets.all(6),
                          child: i >= row.length
                              ? const SizedBox.shrink()
                              : (row[i].isHeader ? headerFactory : cellFactory)
                                    .buildBlockList(context, row[i].children),
                        ),
                    ],
                  ),
              ],
            ),
          );
          start = end;
        }
        return Column(mainAxisSize: MainAxisSize.min, children: tables);
      },
    );
  }
}
