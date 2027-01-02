import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../providers/topic_search_provider.dart';
import '../../utils/load_more_coordinator.dart';
import '../common/paged_list_footer.dart';
import '../../pages/topic_detail_page/topic_detail_page.dart';
import '../../providers/selected_topic_provider.dart';
import '../topic/topic_card_appearance.dart';
import 'search_list_skeleton.dart';
import 'search_no_results.dart';
import 'search_post_card.dart';
import 'search_preview_dialog.dart';
import '../../providers/preferences_provider.dart';

/// 话题内搜索结果视图
class TopicSearchView extends ConsumerStatefulWidget {
  /// 话题 ID
  final int topicId;

  /// 跳转到指定帖子的回调（用于话题内跳转）
  final void Function(int postNumber)? onJumpToPost;

  final double topInset;

  const TopicSearchView({
    super.key,
    required this.topicId,
    this.onJumpToPost,
    this.topInset = 0,
  });

  @override
  ConsumerState<TopicSearchView> createState() => _TopicSearchViewState();
}

class _TopicSearchViewState extends ConsumerState<TopicSearchView> {
  late final ScrollController _scrollController;
  final LoadMoreCoordinator _loadMoreCoordinator = LoadMoreCoordinator();

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController(
      initialScrollOffset: ref
          .read(topicSearchProvider(widget.topicId))
          .resultsOffset,
      keepScrollOffset: false,
    );
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    final distance =
        _scrollController.position.maxScrollExtent -
        _scrollController.position.pixels;
    if (_loadMoreCoordinator.shouldTriggerForDistance(distance)) {
      _loadMore();
    }
  }

  Future<void> _loadMore() async {
    final provider = topicSearchProvider(widget.topicId);
    await _loadMoreCoordinator.loadMore(
      loadMore: ref.read(provider.notifier).loadMore,
      hasMore: () => ref.read(provider).hasMore,
      isActive: () => mounted,
      progressCount: () => ref.read(provider).results.length,
    );
  }

  Future<void> _retryLoadMore() async {
    _loadMoreCoordinator.resetCooldown();
    await ref
        .read(topicSearchProvider(widget.topicId).notifier)
        .retryLoadMore();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final searchState = ref.watch(topicSearchProvider(widget.topicId));

    // 未搜索状态
    if (searchState.query.isEmpty && searchState.results.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: widget.topInset),
        child: FluxEmptyState(
          icon: AppEmptyIcon(AppIcons.magnifier),
          title: context.l10n.search_topicSearchHint,
        ),
      );
    }

    const inset = TopicCardAppearance.listInset;
    // 加载中（首次搜索）
    if (searchState.isLoading && searchState.results.isEmpty) {
      return SearchListSkeleton(
        padding: EdgeInsets.fromLTRB(inset, widget.topInset + 8, inset, 8),
      );
    }

    // 错误状态
    if (searchState.error != null && searchState.results.isEmpty) {
      return Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AppIcon(AppIcons.error, size: 48, color: theme.colorScheme.error),
            const SizedBox(height: 16),
            Text(context.l10n.search_error, style: theme.textTheme.titleMedium),
            const SizedBox(height: 8),
            Text(
              searchState.error!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    // 无结果
    if (searchState.results.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: widget.topInset),
        child: SearchNoResults(query: searchState.query),
      );
    }

    final scrollCount = widget.topInset > 0;
    final count = searchResultBody(
      Padding(
        padding: EdgeInsets.symmetric(
          horizontal: TopicCardAppearance.of(theme).horizontalPadding,
          vertical: 8,
        ),
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            context.l10n.search_resultCount(
              searchState.results.length,
              searchState.hasMore ? '+' : '',
            ),
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.outline,
            ),
          ),
        ),
      ),
    );
    final enableLongPress = ref.watch(
      preferencesProvider.select((p) => p.longPressPreview),
    );
    return Column(
      children: [
        if (!scrollCount)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: inset),
            child: count,
          ),
        Expanded(
          child: SearchPostPrewarmScope(
            posts: searchState.results,
            builder: (width) => ListView.builder(
              controller: _scrollController,
              addAutomaticKeepAlives: false,
              padding: EdgeInsets.fromLTRB(
                inset,
                scrollCount ? widget.topInset : 16,
                inset,
                16,
              ),
              itemCount: searchState.results.length + (scrollCount ? 2 : 1),
              itemBuilder: (context, row) {
                if (scrollCount && row == 0) return count;
                final index = scrollCount ? row - 1 : row;
                if (index == searchState.results.length) {
                  return PagedListFooter(
                    hasMore: searchState.hasMore,
                    isLoadingMore:
                        searchState.isLoading && searchState.results.isNotEmpty,
                    isLoadMoreFailed: searchState.isLoadMoreFailed,
                    onRetry: _retryLoadMore,
                  );
                }

                final post = searchState.results[index];
                void openPost() {
                  if (!mounted) return;
                  if (widget.onJumpToPost case final jump?) {
                    final number = ref
                        .read(topicSearchProvider(widget.topicId).notifier)
                        .openResult(
                          index,
                          resultsOffset: _scrollController.offset,
                        );
                    if (number != null) jump(number);
                    return;
                  }
                  final topic = post.topic;
                  if (topic != null) {
                    if (EmbeddedStackScope.maybePushTopic(
                      context,
                      topicId: topic.id,
                      scrollToPostNumber: post.postNumber,
                    )) {
                      return;
                    }
                    Navigator.push(
                      context,
                      InteractionPageRoute(
                        builder: (_) => TopicDetailPage(
                          topicId: topic.id,
                          scrollToPostNumber: post.postNumber,
                        ),
                      ),
                    );
                  }
                }

                return SearchPostCard(
                  post: post,
                  availableWidth: width,
                  onTap: openPost,
                  onLongPress: enableLongPress
                      ? (cardContext) => SearchPreviewDialog.show(
                          context,
                          post: post,
                          onOpen: openPost,
                          sourceContext: cardContext,
                        )
                      : null,
                );
              },
            ),
          ),
        ),
      ],
    );
  }
}
