import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../models/search_filter.dart';
import '../../providers/user_content_search_provider.dart';
import '../../utils/load_more_coordinator.dart';
import '../../utils/dialog_utils.dart';
import '../common/paged_list_footer.dart';
import '../../pages/topic_detail_page/topic_detail_page.dart';
import 'search_filter_panel.dart';
import 'search_list_skeleton.dart';
import 'search_post_card.dart';
import 'search_preview_dialog.dart';
import '../../providers/preferences_provider.dart';

/// 用户内容搜索结果视图
/// 封装通用的搜索结果展示逻辑，避免在各个页面中重复代码
class UserContentSearchView extends ConsumerStatefulWidget {
  /// 宿主实测的遮挡高度。仅手机结果列表把它作为可滚动内边距。
  final double topInset;

  /// 搜索范围类型
  final SearchInType inType;

  /// 空搜索状态的提示文字
  final String emptySearchHint;

  /// 自定义打开话题行为（如桌面工作区复用标签）
  final void Function({
    required int topicId,
    required String title,
    int? scrollToPostNumber,
  })?
  onOpenTopic;

  const UserContentSearchView({
    super.key,
    required this.topInset,
    required this.inType,
    required this.emptySearchHint,
    this.onOpenTopic,
  });

  @override
  ConsumerState<UserContentSearchView> createState() =>
      _UserContentSearchViewState();
}

class _UserContentSearchViewState extends ConsumerState<UserContentSearchView> {
  final _scrollController = ScrollController(keepScrollOffset: false);
  final LoadMoreCoordinator _loadMoreCoordinator = LoadMoreCoordinator();

  @override
  void initState() {
    super.initState();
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
    final provider = userContentSearchProvider(widget.inType);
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
        .read(userContentSearchProvider(widget.inType).notifier)
        .retryLoadMore();
  }

  void _onClearCategory() {
    final notifier = ref.read(
      userContentSearchProvider(widget.inType).notifier,
    );
    notifier.setCategory();
    _refreshIfHasQuery();
  }

  void _onRemoveTag(String tag) {
    final notifier = ref.read(
      userContentSearchProvider(widget.inType).notifier,
    );
    notifier.removeTag(tag);
    _refreshIfHasQuery();
  }

  void _onClearStatus() {
    final notifier = ref.read(
      userContentSearchProvider(widget.inType).notifier,
    );
    notifier.setStatus(null);
    _refreshIfHasQuery();
  }

  void _onClearDateRange() {
    final notifier = ref.read(
      userContentSearchProvider(widget.inType).notifier,
    );
    notifier.setDateRange();
    _refreshIfHasQuery();
  }

  void _onClearAll() {
    final notifier = ref.read(
      userContentSearchProvider(widget.inType).notifier,
    );
    notifier.clearFilters();
    _refreshIfHasQuery();
  }

  void _refreshIfHasQuery() {
    final state = ref.read(userContentSearchProvider(widget.inType));
    if (state.query.isNotEmpty) {
      ref
          .read(userContentSearchProvider(widget.inType).notifier)
          .refreshWithCurrentFilters();
    }
  }

  void _openTopic({
    required int topicId,
    required String title,
    int? scrollToPostNumber,
  }) {
    final customHandler = widget.onOpenTopic;
    if (customHandler != null) {
      customHandler(
        topicId: topicId,
        title: title,
        scrollToPostNumber: scrollToPostNumber,
      );
      return;
    }
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) => TopicDetailPage(
          topicId: topicId,
          initialTitle: title,
          scrollToPostNumber: scrollToPostNumber,
        ),
      ),
    );
  }

  List<Widget> _buildTools(
    UserContentSearchState state,
    FluxThemeData theme,
    bool phone,
  ) {
    final filters = state.filter.isEmpty
        ? null
        : ActiveSearchFiltersBar(
            filter: state.filter,
            compact: phone,
            onClearCategory: _onClearCategory,
            onRemoveTag: _onRemoveTag,
            onClearStatus: _onClearStatus,
            onClearDateRange: _onClearDateRange,
            onClearAll: _onClearAll,
          );
    final count = state.results.isEmpty
        ? null
        : Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: Text(
                context.l10n.search_resultCount(
                  state.results.length,
                  state.hasMore ? '+' : '',
                ),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ),
          );
    if (!phone) return [?filters, ?count];
    // 筛选入口固定在右侧，条件较多时只横滑左侧，计数另起一行。
    return [
      Padding(
        padding: const EdgeInsetsDirectional.only(end: 12),
        child: Row(
          children: [
            Expanded(child: filters ?? count ?? const SizedBox.shrink()),
            ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: MediaQuery.sizeOf(context).width / 2,
              ),
              child: Semantics(
                selected: filters != null,
                child: FluxButton(
                  variant: filters == null
                      ? FluxButtonVariant.tonal
                      : FluxButtonVariant.filled,
                  style: FluxButtonStyle.fixed(
                    density: FluxDensity.compact,
                    target: FluxDensity.touch,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 6,
                    ),
                  ),
                  icon: AppIcon(AppIcons.tune, size: 16),
                  onPressed: () =>
                      showSearchFilterPanel(context, ref, widget.inType),
                  child: Text(context.l10n.common_filter),
                ),
              ),
            ),
          ],
        ),
      ),
      if (filters != null && count != null) count,
    ];
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final provider = userContentSearchProvider(widget.inType);
    final searchState = ref.watch(provider);
    // 命中缓存时，清空和新结果可在同一帧内到达，旧列表未必有机会卸载。
    ref.listen(provider, (previous, next) {
      if (next.isSearchMode &&
          previous?.results.isNotEmpty == true &&
          next.results.isEmpty &&
          _scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    });
    final phone = FluxAdaptive.isPortraitPhone(context);
    final tools = _buildTools(searchState, theme, phone);
    final scrollResults = phone && searchState.results.isNotEmpty;
    // 只有一个筛选操作时也放在底部尾端。提交、加载或清空时保持同一落点。
    Widget layout(Widget content) => Column(
      children: [
        if (!scrollResults) SizedBox(height: widget.topInset),
        if (!phone) ...tools,
        Expanded(child: content),
        if (phone)
          SafeArea(
            top: false,
            child: Column(mainAxisSize: MainAxisSize.min, children: tools),
          ),
      ],
    );

    // 未搜索状态
    if (searchState.query.isEmpty && searchState.results.isEmpty) {
      return layout(
        Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AppIcon(
                AppIcons.magnifier,
                size: 64,
                color: theme.colorScheme.outline,
              ),
              const SizedBox(height: 16),
              Text(
                widget.emptySearchHint,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 加载中（首次搜索）
    if (searchState.isLoading && searchState.results.isEmpty) {
      return layout(
        const SearchListSkeleton(
          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        ),
      );
    }

    // 错误状态
    if (searchState.error != null && searchState.results.isEmpty) {
      return layout(
        Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AppIcon(AppIcons.error, size: 48, color: theme.colorScheme.error),
              const SizedBox(height: 16),
              Text(
                context.l10n.search_error,
                style: theme.textTheme.titleMedium,
              ),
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
        ),
      );
    }

    // 无结果
    if (searchState.results.isEmpty) {
      return layout(
        Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AppIcon(
                AppIcons.searchEmpty,
                size: 64,
                color: theme.colorScheme.outline,
              ),
              const SizedBox(height: 16),
              Text(
                context.l10n.search_noResults,
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                context.l10n.search_tryOtherKeywords,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.outline,
                ),
              ),
            ],
          ),
        ),
      );
    }

    // 搜索结果
    return layout(
      SearchPostPrewarmScope(
        posts: searchState.results,
        child: ListView.builder(
          controller: _scrollController,
          addAutomaticKeepAlives: false,
          padding: EdgeInsets.fromLTRB(
            16,
            16 + (scrollResults ? widget.topInset : 0),
            16,
            16,
          ),
          itemCount: searchState.results.length + 1,
          itemBuilder: (context, index) {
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
            final enableLongPress = ref
                .watch(preferencesProvider)
                .longPressPreview;

            return SearchPostCard(
              post: post,
              onTap: () {
                final topic = post.topic;
                if (topic != null) {
                  _openTopic(
                    topicId: topic.id,
                    title: topic.title,
                    scrollToPostNumber: post.postNumber,
                  );
                }
              },
              onLongPress: enableLongPress
                  ? (cardContext) => SearchPreviewDialog.show(
                      context,
                      post: post,
                      onOpen: () {
                        final topic = post.topic;
                        if (topic != null) {
                          _openTopic(
                            topicId: topic.id,
                            title: topic.title,
                            scrollToPostNumber: post.postNumber,
                          );
                        }
                      },
                      sourceContext: cardContext,
                    )
                  : null,
            );
          },
        ),
      ),
    );
  }
}

/// 打开搜索过滤器面板的便捷方法
void showSearchFilterPanel(
  BuildContext context,
  WidgetRef ref,
  SearchInType inType,
) {
  final searchState = ref.read(userContentSearchProvider(inType));
  showAppBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    backgroundColor: FluxSwatches.transparent,
    builder: (context) => SearchFilterPanel(
      filter: searchState.filter,
      onFilterChanged: (newFilter) {
        final notifier = ref.read(userContentSearchProvider(inType).notifier);
        notifier.setTags(newFilter.tags);
        if (newFilter.categoryId != null) {
          notifier.setCategory(
            categoryId: newFilter.categoryId,
            categorySlug: newFilter.categorySlug,
            categoryName: newFilter.categoryName,
            parentCategorySlug: newFilter.parentCategorySlug,
          );
        } else {
          notifier.setCategory();
        }
        notifier.setStatus(newFilter.status);
        notifier.setDateRange(
          after: newFilter.afterDate,
          before: newFilter.beforeDate,
        );
        // 如果有搜索词，重新搜索
        if (searchState.query.isNotEmpty) {
          notifier.refreshWithCurrentFilters();
        }
      },
    ),
  );
}
