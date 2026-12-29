import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show RenderStateSlot;

import '../../l10n/s.dart';
import '../../models/topic.dart';
import '../../pages/topic_detail_page/topic_detail_page.dart';
import '../../providers/selected_topic_provider.dart';
import '../../utils/discourse_url_parser.dart';
import '../common/emoji_text.dart';
import 'quote_navigation_scope.dart';

/// 帖子相关链接组件
///
/// 显示其他帖子引用当前帖子的入站链接（reflection links）
/// 默认折叠，点击标题栏展开/收起
class PostLinks extends StatefulWidget {
  final List<LinkCount>? linkCounts;
  final bool defaultExpanded;

  /// 最大折叠显示数量
  static const int maxCollapsedLinks = 5;

  const PostLinks({super.key, this.linkCounts, this.defaultExpanded = false});

  @override
  State<PostLinks> createState() => _PostLinksState();
}

class _PostLinksState extends State<PostLinks>
    with SingleTickerProviderStateMixin {
  static final _view = RenderStateSlot<({bool expanded, bool showAll})>();
  late bool _expanded;
  late bool _showAll;

  @override
  void initState() {
    super.initState();
    final view = _view.read(context, PostLinks);
    _expanded = view?.expanded ?? widget.defaultExpanded;
    _showAll = view?.showAll ?? false;
  }

  void _setView({bool? expanded, bool? showAll}) {
    setState(() {
      _expanded = expanded ?? _expanded;
      _showAll = showAll ?? _showAll;
      _view.write(context, PostLinks, (expanded: _expanded, showAll: _showAll));
    });
  }

  /// 获取内部入站链接（reflection links）
  List<LinkCount> get _internalLinks {
    if (widget.linkCounts == null) return [];

    // 过滤：内部链接 + reflection + 有标题
    final filtered = widget.linkCounts!
        .where(
          (l) =>
              l.internal &&
              l.reflection &&
              l.title != null &&
              l.title!.isNotEmpty,
        )
        .toList();

    // 按标题去重
    final seen = <String>{};
    final unique = <LinkCount>[];
    for (final link in filtered) {
      if (!seen.contains(link.title)) {
        seen.add(link.title!);
        unique.add(link);
      }
    }

    return unique;
  }

  List<LinkCount> get _displayedLinks {
    final links = _internalLinks;
    if (_showAll || links.length <= PostLinks.maxCollapsedLinks) {
      return links;
    }
    return links.take(PostLinks.maxCollapsedLinks).toList();
  }

  bool get _canShowMore {
    return _internalLinks.length > PostLinks.maxCollapsedLinks && !_showAll;
  }

  int get _remainingCount {
    return _internalLinks.length - PostLinks.maxCollapsedLinks;
  }

  /// 处理链接点击:平行视界面板内压当前栈(与正文内链同语义),
  /// 全屏页照旧 push。
  void _onLinkTap(LinkCount link) {
    final topicInfo = DiscourseUrlParser.parseTopic(link.url);
    if (topicInfo != null) {
      if (QuoteNavigationScope.maybeJumpToPost(
        context,
        topicInfo.topicId,
        topicInfo.postNumber,
      )) {
        return;
      }
      if (EmbeddedStackScope.maybePushTopic(
        context,
        topicId: topicInfo.topicId,
        initialTitle: link.title,
        scrollToPostNumber: topicInfo.postNumber,
      )) {
        return;
      }
      Navigator.of(context).push(
        InteractionPageRoute(
          builder: (_) => TopicDetailPage(
            topicId: topicInfo.topicId,
            initialTitle: link.title,
            scrollToPostNumber: topicInfo.postNumber,
          ),
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final links = _internalLinks;
    if (links.isEmpty) return const SizedBox.shrink();

    final theme = FluxTheme.of(context);

    return Container(
      margin: const EdgeInsets.only(top: 16),
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerLow.withValues(alpha: 0.5),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
          side: BorderSide(
            color: theme.colorScheme.outlineVariant.withValues(alpha: 0.3),
          ),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // 可点击的标题栏
          FluxPressable(
            onTap: () => _setView(expanded: !_expanded),
            shape: RoundedSuperellipseBorder(
              borderRadius: _expanded
                  ? BorderRadius.only(
                      topLeft: context.shapes.radius(12),
                      topRight: context.shapes.radius(12),
                    )
                  : context.shapes.borderRadius(12),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  AppIcon(
                    AppIcons.link,
                    size: 16,
                    color: theme.colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    context.l10n.post_relatedLinks,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 6,
                      vertical: 1,
                    ),
                    decoration: ShapeDecoration(
                      color: theme.colorScheme.primaryContainer.withValues(
                        alpha: 0.5,
                      ),
                      shape: RoundedSuperellipseBorder(
                        borderRadius: context.shapes.borderRadius(8),
                      ),
                    ),
                    child: Text(
                      '${links.length}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.primary,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  const Spacer(),
                  AnimatedRotation(
                    turns: _expanded ? 0.5 : 0,
                    duration: const Duration(milliseconds: 200),
                    child: AppIcon(
                      AppIcons.chevronDown,
                      size: 20,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ),
          // 展开的链接列表。用 AnimatedSize + 条件渲染而不是
          // AnimatedCrossFade:后者收起状态也会构建并布局整个列表
          // (楼层挂载时白付几 ms),而视觉上可感知的只有尺寸过渡。
          AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeInOut,
            alignment: Alignment.topCenter,
            child: !_expanded
                ? const SizedBox(width: double.infinity, height: 0)
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      FluxDivider(
                        height: 1,
                        thickness: 0.5,
                        color: theme.colorScheme.outlineVariant.withValues(
                          alpha: 0.3,
                        ),
                      ),
                      ..._displayedLinks.map(
                        (link) => _buildLinkItem(link, theme),
                      ),
                      if (_canShowMore)
                        FluxPressable(
                          onTap: () => _setView(showAll: true),
                          shape: RoundedSuperellipseBorder(
                            borderRadius: BorderRadius.only(
                              bottomLeft: context.shapes.radius(12),
                              bottomRight: context.shapes.radius(12),
                            ),
                          ),
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(vertical: 10),
                            child: Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                AppIcon(
                                  AppIcons.moreHoriz,
                                  size: 16,
                                  color: context.emphasis.accent,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  context.l10n.post_moreLinks(_remainingCount),
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: context.emphasis.accent,
                                  ),
                                ),
                              ],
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

  Widget _buildLinkItem(LinkCount link, FluxThemeData theme) {
    return FluxPressable(
      onTap: () => _onLinkTap(link),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            AppIcon(
              AppIcons.nestedReply,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: EmojiText(
                link.title ?? link.url,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.primary,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (link.clicks > 0) ...[
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: ShapeDecoration(
                  color: theme.colorScheme.surfaceContainerHighest,
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(8),
                  ),
                ),
                child: Text(
                  _formatClicks(link.clicks),
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 10,
                  ),
                ),
              ),
            ],
            const SizedBox(width: 4),
            AppIcon(
              AppIcons.arrowOut,
              size: 14,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
            ),
          ],
        ),
      ),
    );
  }

  /// 格式化点击数
  String _formatClicks(int count) {
    if (count >= 1000) {
      return '${(count / 1000).toStringAsFixed(1)}k';
    }
    return '$count';
  }
}
