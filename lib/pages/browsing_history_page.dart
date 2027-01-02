import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../models/search_filter.dart';
import '../models/topic.dart';
import '../navigation/nav_action_bus.dart';
import '../navigation/navigation_activity_scope.dart';
import '../providers/discourse_providers.dart';
import '../providers/selected_topic_provider.dart';
import '../providers/user_content_search_provider.dart';
import '../utils/load_more_coordinator.dart';
import '../utils/blocked_user_filter.dart';
import '../widgets/common/paged_list_footer.dart';
import '../widgets/layout/master_detail_layout.dart';
import '../widgets/layout/master_detail_pane_host.dart';
import '../widgets/search/searchable_app_bar.dart';
import '../widgets/search/user_content_search_view.dart';
import '../widgets/topic/topic_card_prewarmer.dart';
import '../widgets/topic/topic_card_appearance.dart';
import '../widgets/topic/topic_item_builder.dart';
import '../widgets/topic/topic_list_skeleton.dart';
import '../providers/preferences_provider.dart';
import '../widgets/common/empty_list_view.dart';
import '../widgets/common/error_view.dart';
import '../l10n/s.dart';
import '../widgets/desktop_refresh_indicator.dart';
import 'topic_detail_page/topic_detail_page.dart';

/// 浏览历史页面
class BrowsingHistoryPage extends ConsumerStatefulWidget {
  const BrowsingHistoryPage({super.key, this.isActive = true});

  /// 是否为当前活跃的 tab（嵌入底栏时用于决定是否响应 NavActionBus）
  final bool isActive;

  @override
  ConsumerState<BrowsingHistoryPage> createState() =>
      _BrowsingHistoryPageState();
}

class _BrowsingHistoryPageState extends ConsumerState<BrowsingHistoryPage> {
  final ScrollController _scrollController = ScrollController();
  final LoadMoreCoordinator _loadMoreCoordinator = LoadMoreCoordinator();
  late final UserContentSearchNotifier _searchNotifier;

  // 仅记住当前这批历史条目的停留位置。刷新后即使话题 ID 相同也以新条目为准。
  var _positions = Expando<int>();

  /// 在 build 里取（不能在点击回调里读 MediaQuery）
  bool _canShowBothPanes = false;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _searchNotifier = ref.read(
      userContentSearchProvider(SearchInType.seen).notifier,
    );
  }

  @override
  void dispose() {
    _scrollController.dispose();
    Future(_searchNotifier.exitSearchMode);
    super.dispose();
  }

  void _onScroll() {
    _publishScrollProgress();
    final distance =
        _scrollController.position.maxScrollExtent -
        _scrollController.position.pixels;
    if (_loadMoreCoordinator.shouldTriggerForDistance(distance)) {
      _loadMore();
    }
  }

  Future<void> _loadMore() async {
    final notifier = ref.read(browsingHistoryProvider.notifier);
    await _loadMoreCoordinator.loadMore(
      loadMore: notifier.loadMore,
      hasMore: () => notifier.hasMore,
      isActive: () => mounted,
      progressCount: () => ref.read(browsingHistoryProvider).value?.length ?? 0,
    );
  }

  void _publishScrollProgress() {
    if (!_scrollController.hasClients) return;
    final raw = _scrollController.offset;
    final progress = raw < 0 ? 0.0 : raw;
    final current = ref.read(navScrollProgressProvider(NavEntryIds.history));
    final atZero = progress == 0 && current != 0;
    final crossed =
        (progress >= navScrollIconThreshold) !=
        (current >= navScrollIconThreshold);
    if (!atZero && !crossed && (progress - current).abs() < 4.0) return;
    ref.read(navScrollProgressProvider(NavEntryIds.history).notifier).state =
        progress;
  }

  Future<void> _onRefresh() async {
    _loadMoreCoordinator.resetCooldown();
    await ref.read(browsingHistoryProvider.notifier).refresh();
  }

  Future<void> _onItemTap(Topic topic) async {
    // 树形视图从完整话题开始，续读楼层只用于平铺视图。
    final nested = ref.read(preferencesProvider).defaultNestedView;
    // 宽屏进右栏,窄屏全屏 push——与草稿页同一套形态
    if (_canShowBothPanes) {
      ref
          .read(selectedHistoryPaneProvider.notifier)
          .select(
            topicId: topic.id,
            initialTitle: topic.title,
            scrollToPostNumber: nested ? null : topic.lastReadPostNumber,
          );
      return;
    }
    final positions = _positions;
    final instanceId = const Uuid().v4();
    final start = nested ? null : positions[topic] ?? topic.lastReadPostNumber;
    await Navigator.push<void>(
      context,
      InteractionPageRoute<void>(
        builder: (_) => TopicDetailPage(
          topicId: topic.id,
          instanceId: instanceId,
          scrollToPostNumber: start,
        ),
      ),
    );
    if (!mounted || nested) return;
    // 详情只上报本次实例实际显示的楼层。加载中返回不应覆盖上一次位置。
    final viewport = detailScrollPositionProvider((
      topicId: topic.id,
      instanceId: instanceId,
    ));
    final position = ref.read(viewport.exists) ? ref.read(viewport) : null;
    if (position != null && position > 0) positions[topic] = position;
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(browsingAccount, (_, _) => _positions = Expando<int>());
    final historyAsync = ref.watch(browsingHistoryProvider);
    final searchState = ref.watch(userContentSearchProvider(SearchInType.seen));
    final selectedTopicId = ref.watch(
      selectedHistoryPaneProvider.select((s) => s.topicId),
    );
    final blockedUsernames = ref.watch(
      preferencesProvider.select((p) => p.normalizedBlockedUsernames),
    );
    final enableLongPress = ref.watch(
      preferencesProvider.select((p) => p.longPressPreview),
    );
    // 话题卡自绘时直接读取全局快照，样式变化后需重建。
    ref.watch(preferencesProvider.select((p) => p.topicCardStyle));
    _canShowBothPanes = MasterDetailLayout.canShowBothPanesFor(context);

    // 嵌入底栏时响应快捷动作（仅活跃 tab 响应）
    ref.listen(navActionBusProvider, (_, event) {
      if (event == null || event.targetId != NavEntryIds.history) return;
      if (!widget.isActive) return;
      switch (event.action) {
        case NavAction.scrollToTop:
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              0,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOut,
            );
          }
          break;
        case NavAction.refresh:
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              0,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOut,
            );
          }
          _onRefresh();
          ref.resetNavScrollProgress(NavEntryIds.history);
          break;
      }
    });

    final list = PopScope(
      canPop: !searchState.isSearchMode,
      onPopInvokedWithResult: (bool didPop, dynamic result) {
        if (!didPop) {
          // 搜索模式下按返回键，退出搜索而不是退出页面
          ref
              .read(userContentSearchProvider(SearchInType.seen).notifier)
              .exitSearchMode();
        }
      },
      child: FluxScaffold(
        appBar: SearchableAppBar(
          title: context.l10n.browsingHistory_title,
          centerTitle: NavigationActivityScope.isTabRoot(context)
              ? false
              : null,
          isSearchMode: searchState.isSearchMode,
          scrollResults: searchState.results.isNotEmpty,
          onSearchPressed: () => ref
              .read(userContentSearchProvider(SearchInType.seen).notifier)
              .enterSearchMode(),
          onCloseSearch: () => ref
              .read(userContentSearchProvider(SearchInType.seen).notifier)
              .exitSearchMode(),
          onSearch: _searchNotifier.search,
          onSearchChanged: _searchNotifier.updateQuery,
          filterActive: searchState.filter.isNotEmpty,
          onFilterPressed: () =>
              showSearchFilterPanel(context, ref, SearchInType.seen),
          searchHint: context.l10n.browsingHistory_searchHint,
        ),
        scrollBody: (topInset) => Stack(
          children: [
            // 使用 Offstage 保持列表存在但在搜索模式下隐藏，保留滚动位置
            Offstage(
              offstage: searchState.isSearchMode,
              child: _buildTopicList(
                historyAsync,
                topInset: topInset,
                selectedTopicId: selectedTopicId,
                blockedUsernames: blockedUsernames,
                enableLongPress: enableLongPress,
              ),
            ),
            if (searchState.isSearchMode)
              UserContentSearchView(
                topInset: topInset,
                inType: SearchInType.seen,
                emptySearchHint: context.l10n.browsingHistory_emptySearchHint,
              ),
          ],
        ),
      ),
    );

    return MasterDetailPaneHost(
      stackProvider: selectedHistoryPaneProvider,
      isActive: widget.isActive,
      master: list,
      showSelectionHint: searchState.isSearchMode
          ? searchState.results.isNotEmpty
          : historyAsync.maybeWhen(
              data: (items) => items.any(
                (item) =>
                    !BlockedUserFilter.isBlockedTopic(item, blockedUsernames),
              ),
              orElse: () => false,
            ),
    );
  }

  Widget _buildTopicList(
    AsyncValue<List<Topic>> historyAsync, {
    required double topInset,
    required int? selectedTopicId,
    required Set<String> blockedUsernames,
    required bool enableLongPress,
  }) {
    final categoryMap = ref.watch(categoryMapProvider).value;
    const inset = TopicCardAppearance.listInset;
    final listPadding = EdgeInsets.fromLTRB(inset, 12 + topInset, inset, 12);
    return DesktopRefreshIndicator(
      onRefresh: _onRefresh,
      edgeOffset: topInset,
      child: historyAsync.when(
        data: (topics) {
          final visibleTopics = BlockedUserFilter.visibleTopics(
            topics,
            blockedUsernames,
          );
          final notifier = ref.read(browsingHistoryProvider.notifier);
          // 已加载页全部被本地屏蔽时列表不可滚，滚动触发的翻页永远不会发生；
          // 主动补载下一页（coordinator 自带冷却，不会打转），footer 显示加载中
          if (visibleTopics.isEmpty && topics.isNotEmpty && notifier.hasMore) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _loadMore();
            });
          }
          if (visibleTopics.isEmpty && (topics.isEmpty || !notifier.hasMore)) {
            return EmptyListView(
              padding: EdgeInsets.only(top: topInset),
              state: FluxEmptyState(
                icon: AppEmptyIcon(AppIcons.history),
                title: context.l10n.browsingHistory_empty,
              ),
            );
          }

          return TopicCardPrewarmScope(
            topics: visibleTopics,
            categoryMap: categoryMap,
            continuous: false,
            child: ListView.builder(
              controller: _scrollController,
              // 底部让出 extendBody 注入的底栏高度
              padding: listPadding.copyWith(
                bottom:
                    listPadding.bottom + MediaQuery.paddingOf(context).bottom,
              ),
              itemCount: visibleTopics.length + 1,
              itemBuilder: (context, index) {
                if (index == visibleTopics.length) {
                  return PagedListFooter(
                    hasMore: notifier.hasMore,
                    isLoadingMore: notifier.isLoadingMore,
                    isLoadMoreFailed: notifier.isLoadMoreFailed,
                    onRetry: notifier.retryLoadMore,
                  );
                }

                final topic = visibleTopics[index];
                return buildTopicItem(
                  context: context,
                  topic: topic,
                  categoryMap: categoryMap,
                  continuous: false,
                  isSelected: _canShowBothPanes && topic.id == selectedTopicId,
                  onTap: () => _onItemTap(topic),
                  enableLongPress: enableLongPress,
                );
              },
            ),
          );
        },
        loading: () =>
            TopicListSkeleton(padding: listPadding, continuous: false),
        error: (error, stack) => Padding(
          padding: EdgeInsets.only(top: topInset),
          child: ErrorView(
            error: error,
            stackTrace: stack,
            onRetry: _onRefresh,
          ),
        ),
      ),
    );
  }
}
