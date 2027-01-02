import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/category.dart';
import '../../models/search_result.dart';
import '../../models/topic.dart';
import '../../providers/category_provider.dart';
import '../../providers/preferences_provider.dart';
import '../../utils/responsive.dart';
import '../../utils/search_text_runs.dart';
import '../common/emoji_text.dart';
import '../common/icon_glyph_span.dart';
import '../common/morphing_dialog_anchor.dart';
import '../topic/painted_topic_card.dart';
import '../topic/topic_card.dart';
import '../topic/topic_card_appearance.dart';
import '../topic/topic_card_layout.dart';
import '../topic/topic_card_prewarmer.dart';
import '../topic/topic_item_builder.dart'
    show kUsePaintedTopicCard, topicCardWidthFor;

/// 只收窄搜索卡片。宽屏两侧的空白仍可滚动列表。
Widget searchResultBody(
  Widget child, {
  double width = Breakpoints.maxContentWidth,
}) => Center(
  child: SizedBox(width: width, child: child),
);

/// 列表预热与挂载共用缓存标识、分类和排版宽度。
TopicCardLayout obtainSearchPostLayout(
  BuildContext context,
  SearchPost post,
  Map<int, Category>? categoryMap, {
  required double width,
}) {
  final categoryId = post.topic?.categoryId;
  return TopicCardLayout.obtainSearch(
    identity: 'search:${post.id}',
    post: post,
    width: width,
    theme: FluxTheme.of(context),
    category: categoryId == null ? null : categoryMap?[categoryId],
    emojiUrlOf: topicCardEmojiUrlResolver,
    statsAvailableWidth: TopicCardAppearance.metadataWidth(
      width,
      continuous: false,
    ),
  );
}

/// 搜索结果到达后，利用空闲时间预排版并解码头像。
class SearchPostPrewarmScope extends ConsumerWidget {
  const SearchPostPrewarmScope({
    super.key,
    required this.posts,
    required this.builder,
  });

  final List<SearchPost> posts;
  final Widget Function(double width) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final categoryMap = ref.watch(categoryMapProvider).value;
    final style = ref.watch(
      preferencesProvider.select((p) => p.topicCardStyle),
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        // 结果可能位于可拖动的分栏中，预热和实卡都要用当前栏宽。
        final width = (constraints.maxWidth - 2 * TopicCardAppearance.listInset)
            .clamp(0.0, Breakpoints.maxContentWidth)
            .toDouble();
        return CardPrewarmScope<SearchPost>(
          items: posts,
          signature: (
            identityHashCode(posts),
            TopicCardLayout.themeSignature(FluxTheme.of(context)),
            style,
            width,
            identityHashCode(categoryMap),
          ),
          warmItem: (context, post) =>
              obtainSearchPostLayout(context, post, categoryMap, width: width),
          child: builder(width),
        );
      },
    );
  }
}

/// 复用普通话题卡排版，额外呈现匹配片段、楼层及语义搜索标记。
class SearchPostCard extends ConsumerWidget {
  const SearchPostCard({
    super.key,
    required this.post,
    this.isSelected = false,
    this.availableWidth,
    this.onTap,
    this.onLongPress,
  });

  final SearchPost post;
  final bool isSelected;
  final double? availableWidth;
  final VoidCallback? onTap;
  final ValueChanged<BuildContext>? onLongPress;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final width = availableWidth ?? topicCardWidthFor(context);
    final categoryMap = ref.watch(categoryMapProvider).value;
    ref.watch(preferencesProvider.select((p) => p.topicCardStyle));
    final layout = kUsePaintedTopicCard
        ? obtainSearchPostLayout(context, post, categoryMap, width: width)
        : null;
    final appearance =
        layout?.appearance ?? TopicCardAppearance.of(FluxTheme.of(context));
    final card = MorphingDialogAnchor(
      enabled: onLongPress != null,
      bottomGap: appearance.gap,
      builder: (cardContext) {
        final longPress = onLongPress == null
            ? null
            : () => onLongPress!(cardContext);
        if (layout != null) {
          return PaintedTopicCard(
            layout: layout,
            isSelected: isSelected,
            onTap: onTap,
            onLongPress: longPress,
          );
        }
        return _buildWidgetCard(context, categoryMap, width, longPress);
      },
    );
    return searchResultBody(card, width: width);
  }

  // 关闭自绘时仍由普通话题卡负责排版。署名、时间和点赞对应命中的帖子。
  Widget _buildWidgetCard(
    BuildContext context,
    Map<int, Category>? categoryMap,
    double width,
    VoidCallback? longPress,
  ) {
    final hit = post.topic;
    final theme = FluxTheme.of(context);
    final headline = post.topicTitleHeadline;
    final postsCount = hit?.postsCount ?? 0;
    return TopicCard(
      isSelected: isSelected,
      topic: Topic(
        id: hit?.id ?? 0,
        title: hit?.title ?? '',
        slug: hit?.slug ?? '',
        categoryId: hit?.categoryId?.toString() ?? '',
        postsCount: postsCount,
        replyCount: (postsCount - 1).clamp(0, 999999),
        views: hit?.views ?? 0,
        likeCount: post.likeCount,
        lastPosterUsername: post.username,
        lastPostedAt: post.createdAt,
        closed: hit?.closed ?? false,
        hasAcceptedAnswer: hit?.hasAcceptedAnswer ?? false,
        tags: hit?.tags ?? const [],
      ),
      categoryMap: categoryMap,
      statsAvailableWidth: TopicCardAppearance.metadataWidth(
        width,
        continuous: false,
      ),
      onTap: onTap,
      onLongPress: longPress,
      authorAvatarUrl: post.avatarTemplate.isEmpty
          ? null
          : post.getAvatarUrl(size: 128),
      titleSpans: [
        if (hit?.archived == true)
          iconGlyphSpan(
            AppIcons.archive,
            size: 15,
            color: theme.colorScheme.onSurfaceVariant,
            gap: 4,
          ),
        if (headline != null && headline.isNotEmpty)
          ..._highlightSpans(context, headline)
        else
          ...EmojiText.buildEmojiSpans(context, hit?.title ?? '', null),
      ],
      titleTrailing: post.isAiGenerated || post.postNumber > 1
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (post.isAiGenerated)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: AppIcon(
                      AppIcons.assistant,
                      size: 14,
                      color: theme.colorScheme.tertiary,
                    ),
                  ),
                if (post.postNumber > 1)
                  Container(
                    margin: const EdgeInsets.only(top: 1, left: 4),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 2,
                    ),
                    decoration: ShapeDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: context.shapes.borderRadius(10),
                      ),
                    ),
                    child: Text(
                      '#${post.postNumber}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                        fontWeight: FontWeight.w500,
                        fontSize: 10,
                      ),
                    ),
                  ),
              ],
            )
          : null,
      middleWidget: post.blurb.isEmpty
          ? null
          : Text.rich(
              TextSpan(
                children: _highlightSpans(context, post.blurb, inline: true),
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                height: 1.4,
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
    );
  }

  List<InlineSpan> _highlightSpans(
    BuildContext context,
    String html, {
    bool? inline,
  }) {
    final colors = FluxTheme.of(context).colorScheme;
    final runs = searchTextRuns('', html: html, inline: inline);
    return [
      for (final (text, highlighted, emoji) in runs)
        if (emoji != null)
          EmojiText.buildEmojiWidgetSpan(context, emoji, null)
        else if (highlighted)
          TextSpan(
            text: text,
            style: TextStyle(
              backgroundColor: colors.primaryContainer,
              color: colors.onPrimaryContainer,
              fontWeight: FontWeight.w500,
            ),
          )
        else
          TextSpan(text: text),
    ];
  }
}
