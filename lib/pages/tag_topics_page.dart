import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../models/topic.dart';
import '../providers/discourse_providers.dart';
import '../providers/selected_topic_provider.dart';
import '../providers/preferences_provider.dart';
import '../utils/load_more_coordinator.dart';
import '../utils/pagination_helper.dart';
import '../utils/topic_keyword_filter.dart';
import '../widgets/common/paged_list_footer.dart';
import '../widgets/topic/keyword_filter_hint_bar.dart';
import '../widgets/topic/topic_list_update_banner.dart';
import '../widgets/topic/topic_list_updates_mixin.dart';
import '../widgets/topic/topic_list_skeleton.dart';
import '../widgets/topic/sort_and_tags_bar.dart';
import '../widgets/topic/tag_notification_button.dart';
import '../widgets/topic/topic_card_prewarmer.dart';
import '../widgets/topic/topic_item_builder.dart';
import '../widgets/common/error_view.dart';
import 'topic_detail_page/topic_detail_page.dart';
import 'search_page.dart';
import '../models/search_filter.dart';
import 'package:dio/dio.dart';
import '../services/app_error_handler.dart';
import '../l10n/s.dart';
import '../widgets/desktop_refresh_indicator.dart';
import '../widgets/layout/master_detail_layout.dart';
import '../widgets/layout/master_detail_pane_host.dart';

/// 标签话题列表页面
class TagTopicsPage extends ConsumerStatefulWidget {
  final String tagName;

  const TagTopicsPage({super.key, required this.tagName});

  @override
  ConsumerState<TagTopicsPage> createState() => _TagTopicsPageState();
}

class _TagTopicsPageState extends ConsumerState<TagTopicsPage>
    with TopicListUpdatesMixin<TagTopicsPage> {
  final ScrollController _scrollController = ScrollController();
  final TopicLoadMoreCoordinator _loadMoreCoordinator =
      TopicLoadMoreCoordinator();
  List<Topic> _topics = [];
  bool _isLoading = true;
  bool _isLoadingMore = false;
  bool _isLoadMoreFailed = false;
  bool _hasMore = true;
  int _page = 0;
  Object? _error;

  // 本地筛选、排序状态（初始值从持久化偏好读取）
  late TopicListFilter _currentFilter;
  late NewSubset _currentSubset;
  TopicSortOrder _currentOrder = TopicSortOrder.defaultOrder;
  bool _ascending = false;
  List<String> _lastAutoLoadKeywords = const [];
  Set<String> _lastAutoLoadBlockedUsernames = const <String>{};
  bool? _lastAutoLoadWholeWord;

  TopicListUpdateQuery get _topicUpdatesQuery => TopicListUpdateQuery(
    filter: _currentFilter,
    subset: _currentSubset,
    tags: [widget.tagName],
    order: _currentOrder.apiValue,
    ascending: _ascending,
    newNewView: newNewViewEnabled,
  );

  Future<void> _showTopicUpdates() async {
    final inserted = await loadTopicUpdates((ids) async {
      if (_isLoading || _isLoadingMore) return null;
      final generation = topicUpdates.generation;
      final query = _topicUpdatesQuery;
      final response = await ref
          .read(discourseServiceProvider)
          .getFilteredTopics(
            filter: query.filter.filterName,
            tags: query.tags,
            order: query.order,
            ascending: query.order == null ? null : query.ascending,
            subset: query.filter == TopicListFilter.newTopics
                ? query.subset.apiValue
                : null,
            topicIds: ids,
          );
      if (!isCurrentTopicUpdatesRefresh(generation) ||
          !query.sameRequest(_topicUpdatesQuery) ||
          _isLoading ||
          _isLoadingMore) {
        return null;
      }
      completeTopicUpdatesRefresh(const {}, response);
      setState(
        () => _topics = prependTopicUpdates(_topics, response.topics, ids),
      );
      return response.topics.map((topic) => topic.id).toList();
    });
    if (mounted && inserted.isNotEmpty && _scrollController.hasClients) {
      _scrollController.animateTo(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
    }
  }

  static final _paginationHelper = PaginationHelpers.forTopics<Topic>(
    keyExtractor: (topic) => topic.id,
  );

  @override
  void initState() {
    super.initState();
    _currentFilter = ref.read(topicFilterProvider);
    _currentSubset = ref.read(topicNewSubsetProvider);
    _currentOrder = ref.read(topicSortOrderProvider);
    _ascending = ref.read(topicSortAscendingProvider);
    _scrollController.addListener(_onScroll);
    _loadTopics();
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
      _loadMoreWithAutoContinue();
    }
  }

  /// 触发 loadMore；若关键词命中率高、可见增量不足，自动续加载至多 3 次。
  Future<void> _loadMoreWithAutoContinue() async {
    final prefs = ref.read(preferencesProvider);
    final keywords = prefs.normalizedFilterKeywords;
    final wholeWord = prefs.topicFilterWholeWord;
    final blockedUsernames = prefs.normalizedBlockedUsernames;

    int visibleItemCount() {
      final (visible, _, _) = TopicKeywordFilter.apply(
        _topics,
        normalizedKeywords: keywords,
        wholeWord: wholeWord,
        blockedUsernames: blockedUsernames,
      );
      return visible.length;
    }

    await _loadMoreCoordinator.loadTopicPage(
      loadMore: _loadMore,
      hasMore: () => _hasMore,
      isActive: () => mounted,
      itemCount: () => _topics.length,
      visibleItemCount: visibleItemCount,
      hasKeywordFilter: keywords.isNotEmpty || blockedUsernames.isNotEmpty,
    );
  }

  Future<void> _loadTopics() async {
    final ticket = beginTopicUpdatesRefresh(_topicUpdatesQuery);
    setState(() {
      _isLoading = true;
      _isLoadingMore = false;
      _isLoadMoreFailed = false;
      _error = null;
    });
    // 筛选后会用骨架替换列表，先让顶栏收到原视口的回顶通知。
    if (_scrollController.hasClients && _scrollController.offset > 0) {
      _scrollController.jumpTo(0);
    }

    try {
      final service = ref.read(discourseServiceProvider);
      final response = await service.getFilteredTopics(
        filter: _currentFilter.filterName,
        tags: [widget.tagName],
        period: _currentFilter.period,
        page: 0,
        order: _currentOrder.apiValue,
        ascending: _currentOrder != TopicSortOrder.defaultOrder
            ? _ascending
            : null,
        subset: _currentFilter == TopicListFilter.newTopics
            ? _currentSubset.apiValue
            : null,
      );

      if (!isCurrentTopicUpdatesRefresh(ticket.generation)) return;
      completeTopicUpdatesRefresh(ticket.snapshot, response);
      final result = _paginationHelper.processRefresh(
        PaginationResult(
          items: syncFirstPageWithTracking(response.topics),
          moreUrl: response.moreTopicsUrl,
        ),
      );

      if (isCurrentTopicUpdatesRefresh(ticket.generation)) {
        setState(() {
          _topics = result.items;
          _hasMore = result.hasMore;
          _page = 0;
          _isLoading = false;
        });
        _loadMoreCoordinator.resetCooldown();
      }
    } catch (e) {
      if (isCurrentTopicUpdatesRefresh(ticket.generation)) {
        setState(() {
          _error = e;
          _isLoading = false;
        });
      }
    }
  }

  /// 静默同步已加载话题的状态(已读进度、回帖数等):拉第一页后按 id
  /// 原地合并,不整表替换。整表替换会把已 load more 的多页数据截断回
  /// 第一页,列表变短后滚动位置被 clamp 到第一页底部。
  Future<void> _silentSyncTopics() async {
    final generation = topicUpdates.generation;
    try {
      final service = ref.read(discourseServiceProvider);
      final response = await service.getFilteredTopics(
        filter: _currentFilter.filterName,
        tags: [widget.tagName],
        period: _currentFilter.period,
        page: 0,
        order: _currentOrder.apiValue,
        ascending: _currentOrder != TopicSortOrder.defaultOrder
            ? _ascending
            : null,
        subset: _currentFilter == TopicListFilter.newTopics
            ? _currentSubset.apiValue
            : null,
      );

      if (!isCurrentTopicUpdatesRefresh(generation)) return;
      final updates = {
        for (final t in syncFirstPageWithTracking(response.topics)) t.id: t,
      };
      setState(() {
        _topics = [for (final t in _topics) updates[t.id] ?? t];
      });
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    }
  }

  Future<void> _loadMore() async {
    final generation = topicUpdates.generation;
    if (_isLoadMoreFailed) return;
    if (!_hasMore || _isLoadingMore || _isLoading) return;

    setState(() => _isLoadingMore = true);

    try {
      final service = ref.read(discourseServiceProvider);
      final nextPage = _page + 1;
      final response = await service.getFilteredTopics(
        filter: _currentFilter.filterName,
        tags: [widget.tagName],
        period: _currentFilter.period,
        page: nextPage,
        order: _currentOrder.apiValue,
        ascending: _currentOrder != TopicSortOrder.defaultOrder
            ? _ascending
            : null,
        subset: _currentFilter == TopicListFilter.newTopics
            ? _currentSubset.apiValue
            : null,
      );

      if (!isCurrentTopicUpdatesRefresh(generation)) return;
      final currentState = PaginationState(items: _topics);
      final result = _paginationHelper.processLoadMore(
        currentState,
        PaginationResult(
          items: response.topics,
          moreUrl: response.moreTopicsUrl,
        ),
      );

      if (isCurrentTopicUpdatesRefresh(generation)) {
        setState(() {
          _hasMore = result.hasMore;
          if (response.topics.isEmpty) {
            _hasMore = false;
          } else {
            _page = nextPage;
          }
          _topics = result.items;
          _isLoadingMore = false;
        });
      }
    } catch (e) {
      if (isCurrentTopicUpdatesRefresh(generation)) {
        setState(() {
          _isLoadingMore = false;
          _isLoadMoreFailed = true;
        });
      }
    }
  }

  void _setFilter(TopicListFilter filter) {
    if (filter == _currentFilter) return;
    setState(() => _currentFilter = filter);
    ref.read(topicFilterProvider.notifier).setFilter(filter);
    _loadMoreCoordinator.resetCooldown();
    _loadTopics();
  }

  void _setSubset(NewSubset subset) {
    if (subset == _currentSubset) return;
    setState(() => _currentSubset = subset);
    ref.read(topicNewSubsetProvider.notifier).setSubset(subset);
    _loadMoreCoordinator.resetCooldown();
    _loadTopics();
  }

  void _setOrder(TopicSortOrder order) {
    if (order == _currentOrder) return;
    setState(() => _currentOrder = order);
    _loadMoreCoordinator.resetCooldown();
    _loadTopics();
  }

  void _toggleAscending() {
    setState(() => _ascending = !_ascending);
    _loadMoreCoordinator.resetCooldown();
    _loadTopics();
  }

  void _syncAutoLoadFilter(
    List<String> keywords,
    bool wholeWord,
    Set<String> blockedUsernames,
  ) {
    if (listEquals(_lastAutoLoadKeywords, keywords) &&
        _lastAutoLoadWholeWord == wholeWord &&
        setEquals(_lastAutoLoadBlockedUsernames, blockedUsernames)) {
      return;
    }
    _lastAutoLoadKeywords = List.unmodifiable(keywords);
    _lastAutoLoadWholeWord = wholeWord;
    _lastAutoLoadBlockedUsernames = Set.unmodifiable(blockedUsernames);
    _loadMoreCoordinator.resetCooldown();
  }

  /// 本页专属平行视界栈(按 tagName family 隔离)。
  SelectedTopicProvider get _paneProvider =>
      selectedTagPaneProvider(widget.tagName);

  Future<void> _openTopic(Topic topic) async {
    // 树形视图从完整话题开始，续读楼层只用于平铺视图。
    final scrollToPostNumber = ref.read(preferencesProvider).defaultNestedView
        ? null
        : topic.lastReadPostNumber;
    // 宽屏进右栏(本页自己是平行视界宿主),窄屏全屏 push。
    if (MasterDetailLayout.canShowBothPanesFor(context)) {
      ref.read(_paneProvider.notifier).select(
            topicId: topic.id,
            initialTitle: topic.title,
            scrollToPostNumber: scrollToPostNumber,
          );
      return;
    }
    await Navigator.of(context).push(
      InteractionPageRoute(
        builder: (_) => TopicDetailPage(
          topicId: topic.id,
          initialTitle: topic.title,
          scrollToPostNumber: scrollToPostNumber,
        ),
      ),
    );

    // 从话题详情返回后,静默同步已读状态等。按 id 原地合并而非整表
    // 刷新,保住已 load more 的数据和滚动位置
    if (mounted) {
      _silentSyncTopics();
    }
  }

  @override
  Widget build(BuildContext context) {
    // 高亮"正在右栏的那条":watch 本页自己的栈(旧代码误 watch 首页栈)。
    final selectedTopicId = ref.watch(_paneProvider).topicId;
    final currentUser = ref.watch(currentUserProvider).value;
    final isLoggedIn = currentUser != null;

    final list = FluxScaffold(
      appBar: FluxPageBar(
        title: Text('#${widget.tagName}'),
        actions: [
          if (currentUser != null)
            TagNotificationButton(
              key: ValueKey(currentUser.id),
              tagName: widget.tagName,
            ),
          FluxIconButton(
            icon: AppIcon(AppIcons.magnifier),
            onPressed: () => Navigator.push(
              context,
              InteractionPageRoute(
                builder: (_) => SearchPage(
                  initialFilter: SearchFilter(tags: [widget.tagName]),
                ),
              ),
            ),
            label: context.l10n.common_search,
          ),
        ],
        bottom: SortAndTagsBar(
          currentFilter: _currentFilter,
          isLoggedIn: isLoggedIn,
          onFilterChanged: _setFilter,
          currentSubset: _currentSubset,
          onSubsetChanged: _setSubset,
          currentOrder: _currentOrder,
          ascending: _ascending,
          onOrderChanged: _setOrder,
          onToggleAscending: _toggleAscending,
          selectedTags: const [],
          onTagRemoved: (_) {},
        ),
      ),
      scrollBody: _buildScrollBody(selectedTopicId),
    );

    return MasterDetailPaneHost(
      stackProvider: _paneProvider,
      master: list,
    );
  }

  // 在页面构建时订阅话题更新，布局回调只接收顶栏的实测高度。
  Widget Function(double) _buildScrollBody(int? selectedTopicId) {
    watchTopicUpdates(_topicUpdatesQuery);
    final updateCount = topicUpdateSnapshot.length;
    final updateOffset = updateCount > 0 || isLoadingTopicUpdates ? 1 : 0;
    EdgeInsets listPadding(double top) =>
        EdgeInsets.fromLTRB(12, top + 12, 12, 12);
    if (_isLoading) {
      return (top) => TopicListSkeleton(padding: listPadding(top));
    }

    if (_error case final error?) {
      return (top) => Padding(
        padding: EdgeInsets.only(top: top),
        child: ErrorView(error: error, onRetry: _loadTopics),
      );
    }

    final enableLongPress = ref.watch(
      preferencesProvider.select((p) => p.longPressPreview),
    );
    final keywords = ref.watch(
      preferencesProvider.select((p) => p.normalizedFilterKeywords),
    );
    final wholeWord = ref.watch(
      preferencesProvider.select((p) => p.topicFilterWholeWord),
    );
    final blockedUsernames = ref.watch(
      preferencesProvider.select((p) => p.normalizedBlockedUsernames),
    );
    final showFilterHint = ref.watch(
      preferencesProvider.select((p) => p.showFilterHint),
    );
    // 话题卡自定义样式:改设置触发 rebuild(自绘排版直读全局快照)
    ref.watch(preferencesProvider.select((p) => p.topicCardStyle));
    _syncAutoLoadFilter(keywords, wholeWord, blockedUsernames);
    final (visible, hidden, hiddenByBlocked) = TopicKeywordFilter.apply(
      _topics,
      normalizedKeywords: keywords,
      wholeWord: wholeWord,
      blockedUsernames: blockedUsernames,
    );
    final hintOffset = (showFilterHint && hidden > 0) ? 1 : 0;

    return (top) => TopicCardPrewarmScope(
      topics: visible,
      compactPinned: true,
      child: DesktopRefreshIndicator(
      onRefresh: _loadTopics,
      edgeOffset: top,
      child: ListView.builder(
        controller: _scrollController,
        physics: const AlwaysScrollableScrollPhysics(),
        padding: listPadding(top),
        itemCount: visible.length + updateOffset + hintOffset + 1,
        itemBuilder: (context, index) {
          if (updateOffset > 0 && index == 0) {
            return TopicListUpdateBanner(
              count: updateCount, filter: _currentFilter,
              newNewView: newNewViewEnabled, loading: isLoadingTopicUpdates,
              onTap: _showTopicUpdates,
            );
          }
          if (hintOffset > 0 && index == updateOffset) {
            return KeywordFilterHintBar(
              hiddenCount: hidden,
              hiddenByBlocked: hiddenByBlocked,
            );
          }
          final topicIndex = index - hintOffset - updateOffset;
          if (topicIndex >= visible.length) {
            if (visible.isEmpty && !_hasMore) {
              return Padding(
                padding: const EdgeInsets.symmetric(vertical: 100),
                child: Center(child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIcon(AppIcons.inbox, size: 48,
                      color: FluxTheme.of(context).colorScheme.outline),
                    const SizedBox(height: 12),
                    Text(context.l10n.tagTopics_empty),
                  ],
                )),
              );
            }
            return PagedListFooter(
              hasMore: _hasMore,
              isLoadingMore: _isLoadingMore,
              isLoadMoreFailed: _isLoadMoreFailed,
              onRetry: () {
                setState(() => _isLoadMoreFailed = false);
                _loadMore();
              },
            );
          }

          final topic = visible[topicIndex];

          return buildTopicItem(
            context: context,
            topic: topic,
            style: topic.pinned
                ? TopicItemStyle.compact
                : TopicItemStyle.standard,
            isSelected: topic.id == selectedTopicId,
            onTap: () => _openTopic(topic),
            enableLongPress: enableLongPress,
          );
        },
      ),
      ),
    );
  }
}
