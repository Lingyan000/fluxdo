import 'dart:collection' show LinkedHashMap;
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../models/topic.dart';
import '../../services/preloaded_data_service.dart';
import '../../services/discourse/discourse_service.dart';
import '../../utils/paged_async_notifier.dart';
import '../../utils/topic_list_updates.dart';
import '../../utils/pagination_helper.dart';
import '../core_providers.dart';
import '../category_provider.dart';
import '../pinned_categories_provider.dart';
import '../message_bus/topic_tracking_providers.dart';
import 'filter_provider.dart';
import 'sort_provider.dart';
import 'tab_state_provider.dart';

/// 话题列表 Notifier (支持分页、静默刷新和筛选)
class TopicListNotifier extends AsyncNotifier<List<Topic>>
    with PagedAsyncNotifierMixin<Topic> {
  TopicListNotifier(this._categoryId);

  final int? _categoryId;
  int _requestGeneration = 0;
  static const int _maxKnownTags = 500;
  static final Map<int?, int> _activeCategoryRefCounts = <int?, int>{};

  /// 当前已实例化且存活的话题列表分类 ID 集合（供登出清理使用）。
  static Iterable<int?> get activeCategoryIds => _activeCategoryRefCounts.keys;

  void Function()? _closeKeepAlive;
  final Map<int, Tag> _knownTags = {};
  Iterable<Tag> get knownTags => _knownTags.values;

  /// 当前列表 topicId -> 下标 O(1) 缓存，随列表快照引用变更懒重建。
  List<Topic>? _indexedTopicsSource;
  Map<int, int> _topicIndexById = const <int, int>{};

  /// 当前列表实际已加载行的分类 ID 集合（若含无分类行记 `_hasUncategorizedLoadedTopic`），
  /// 供分类预过滤按屏幕实际内容判定，避免元数据滞后回退跨分类列表时漏收 delta。
  final Set<int> _loadedCategoryIds = <int>{};
  bool _hasUncategorizedLoadedTopic = false;

  /// `loadMore()` 在途（或失败待重试期间）针对尚未入表话题到达的增量终态有界暂存，
  /// 确保超 2000 活跃池转冷被主表即时淘汰的话题在第 2 页落地或重试后仍保留最新已读游标。
  static const int _maxPendingLoadMoreStates = 2000;
  final LinkedHashMap<int, TrackedTopicState> _pendingLoadMoreStates =
      LinkedHashMap<int, TrackedTopicState>();
  int _lastConsumedDeltaVersion = 0;

  void _setLoadedCategories(List<Topic> topics) {
    _loadedCategoryIds.clear();
    _hasUncategorizedLoadedTopic = false;
    _addLoadedCategories(topics);
  }

  void _addLoadedCategories(Iterable<Topic> topics) {
    for (final topic in topics) {
      final parsed = int.tryParse(topic.categoryId);
      if (parsed == null || parsed <= 0) {
        _hasUncategorizedLoadedTopic = true;
      } else {
        _loadedCategoryIds.add(parsed);
      }
    }
  }

  void _rememberPendingLoadMoreState(int topicId, TrackedTopicState tracked) {
    final prev = _pendingLoadMoreStates.remove(topicId);
    final merged = prev == null
        ? tracked
        : _mergeTrackedMonotonic(prev, tracked);
    _pendingLoadMoreStates[topicId] = merged;
    while (_pendingLoadMoreStates.length > _maxPendingLoadMoreStates) {
      _pendingLoadMoreStates.remove(_pendingLoadMoreStates.keys.first);
    }
  }

  /// 对同一待拼页话题的在途追踪状态取单调高水位合并，防止重放旧消息把已读游标拉低。
  static TrackedTopicState _mergeTrackedMonotonic(
    TrackedTopicState prev,
    TrackedTopicState next,
  ) {
    final highest = math.max(prev.highestPostNumber, next.highestPostNumber);
    final prevRead = prev.lastReadPostNumber;
    final nextRead = next.lastReadPostNumber;
    final lastRead = prevRead == null
        ? nextRead
        : (nextRead == null ? prevRead : math.max(prevRead, nextRead));
    return next.copyWith(
      lastReadPostNumber: lastRead,
      highestPostNumber: highest,
      categoryId: next.categoryId ?? prev.categoryId,
      isSeen: prev.isSeen || next.isSeen,
    );
  }

  /// 同时校验列表请求代际与追踪状态重建代际，任一侧换代即判定为过期结果。
  bool _isCurrentGeneration(int listGen, int trackingGen) =>
      ref.mounted &&
      listGen == _requestGeneration &&
      trackingGen ==
          ref.read(topicTrackingStateProvider.notifier).buildGeneration;

  @visibleForTesting
  int debugFullScanCount = 0;

  @visibleForTesting
  int debugIncrementalSyncCount = 0;

  @visibleForTesting
  int debugIndexRebuildCount = 0;

  Map<int, int> _indexForTopics(List<Topic> topics) {
    if (identical(_indexedTopicsSource, topics)) {
      return _topicIndexById;
    }
    assert(() {
      debugIndexRebuildCount++;
      return true;
    }());
    final index = <int, int>{
      for (var i = 0; i < topics.length; i++) topics[i].id: i,
    };
    _indexedTopicsSource = topics;
    _topicIndexById = index;
    return index;
  }

  /// 更新列表数据时保留分页加载态，避免在途 `loadMore()` 被实时已读更新打断。
  void _setTopicsPreservingLoadState(List<Topic> topics) {
    if (isLoadingMore) {
      // ignore: invalid_use_of_internal_member
      state = AsyncLoading<List<Topic>>().copyWithPrevious(
        AsyncValue.data(topics),
      );
      return;
    }
    state = AsyncValue.data(topics);
  }

  void _ensureKeepAlive() {
    _closeKeepAlive ??= ref.keepAlive().close;
  }

  void _releaseKeepAlive() {
    final close = _closeKeepAlive;
    _closeKeepAlive = null;
    close?.call();
  }

  /// 登出清理：释放标签缓存并关闭保活链接，无活跃监听的分类 tab 随即被 autoDispose 回收。
  void releaseForLogout() {
    _knownTags.clear();
    _loadedCategoryIds.clear();
    _hasUncategorizedLoadedTopic = false;
    _pendingLoadMoreStates.clear();
    _releaseKeepAlive();
  }

  void _rememberTags(TopicListResponse response) {
    for (final tag in [
      ...response.tags,
      for (final topic in response.topics) ...topic.tags,
    ]) {
      final tagId = tag.id;
      if (tagId == null) continue;
      // 更新插入顺序，超限时淘汰最早记录的标签
      _knownTags.remove(tagId);
      _knownTags[tagId] = tag;
    }
    while (_knownTags.length > _maxKnownTags) {
      _knownTags.remove(_knownTags.keys.first);
    }
  }

  TopicListUpdateQuery get updateQuery => TopicListUpdateQuery(
    filter: _currentFilter,
    subset: ref.read(topicNewSubsetProvider),
    categoryId: _categoryId,
    tags: ref.read(tabTagsProvider(_categoryId)),
    order: ref.read(topicSortOrderProvider).apiValue,
    ascending: ref.read(topicSortAscendingProvider),
    newNewView:
        PreloadedDataService().currentUserSync?['new_new_view_enabled'] == true,
  );

  /// 分页助手
  static final _paginationHelper = PaginationHelpers.forTopics<Topic>(
    keyExtractor: (topic) => topic.id,
  );

  @override
  Future<List<Topic>> build() async {
    final generation = ++_requestGeneration;
    final trackingGeneration =
        ref.read(topicTrackingStateProvider.notifier).buildGeneration;
    _knownTags.clear();
    _loadedCategoryIds.clear();
    _hasUncategorizedLoadedTopic = false;
    _pendingLoadMoreStates.clear();
    _lastConsumedDeltaVersion = 0;

    // 保持当前 tab 存活以在正常 tab 切换间保留列表与滚动位置；
    // 取消置顶分类或登出时关闭保活链接，由 autoDispose 彻底回收内存与 listener。
    _closeKeepAlive = null;
    _ensureKeepAlive();
    _activeCategoryRefCounts[_categoryId] =
        (_activeCategoryRefCounts[_categoryId] ?? 0) + 1;
    ref.onDispose(() {
      _closeKeepAlive = null;
      _knownTags.clear();
      _loadedCategoryIds.clear();
      _hasUncategorizedLoadedTopic = false;
      _pendingLoadMoreStates.clear();
      _lastConsumedDeltaVersion = 0;
      _indexedTopicsSource = null;
      _topicIndexById = const <int, int>{};
      final remaining = (_activeCategoryRefCounts[_categoryId] ?? 1) - 1;
      if (remaining <= 0) {
        _activeCategoryRefCounts.remove(_categoryId);
      } else {
        _activeCategoryRefCounts[_categoryId] = remaining;
      }
    });

    final categoryId = _categoryId;
    if (categoryId != null) {
      ref.listen<bool>(
        pinnedCategoriesProvider.select((ids) => ids.contains(categoryId)),
        (previous, next) {
          if (previous == true && !next) {
            // 取消置顶分类：清理标签筛选与保活链接，待 tab 卸载后自动释放且不发多余请求。
            _knownTags.clear();
            ref.invalidate(tabTagsProvider(categoryId));
            _releaseKeepAlive();
          } else if (previous == false && next) {
            _ensureKeepAlive();
          }
        },
      );
    }

    // 话题列表里每张卡的已读状态是拉取那一刻的快照,之后只有
    // topicTrackingStateProvider(MessageBus /latest /unread /read 频道
    // 实时更新)会变,列表卡本身不会跟着刷新——来了新回复数字不涨,
    // 在网页/别的设备读完了红点也一直挂着。这里直接监听
    // topicTrackingStateProvider 并在每次提交同步读取 latestDelta：
    // - NotifierProvider.listen 100% 同步逐条触发，杜绝派生 Provider 微任务
    //   批处理导致同帧连续到达多条消息互相覆盖丢 delta；
    // - 回调内不扫整表，先按实际已加载分类预过滤，仅当变更 topicId 确实存在于
    //   当前列表（或 loadMore 在途暂存）才 O(k) 增量处理。
    ref.listen<Map<int, TrackedTopicState>>(topicTrackingStateProvider, (
      previous,
      next,
    ) {
      final delta = ref.read(topicTrackingStateProvider.notifier).latestDelta;
      if (delta == null) {
        _lastConsumedDeltaVersion = 0;
        _pendingLoadMoreStates.clear();
        return;
      }
      if (delta.version == _lastConsumedDeltaVersion) return;
      _lastConsumedDeltaVersion = delta.version;
      _syncFromTrackingDelta(delta);
    });

    // 所有参数使用 ref.read（不建立依赖），
    // 由 UI 层在参数变化时主动 invalidate provider
    final currentFilter = ref.read(topicFilterProvider);
    final tags = ref.read(tabTagsProvider(_categoryId));
    final filter = _buildFilterParams(tags);
    final sortOrder = ref.read(topicSortOrderProvider);
    final sortAscending = ref.read(topicSortAscendingProvider);

    resetPagingState();

    // 获取排序 API 参数
    final orderParam = sortOrder.apiValue;
    final ascendingParam = orderParam != null ? sortAscending : null;

    // 「新话题」子过滤
    final subset = currentFilter == TopicListFilter.newTopics
        ? ref.read(topicNewSubsetProvider).apiValue
        : null;

    // 优化：如果是 latest 列表且没有筛选条件且没有自定义排序，优先同步使用预加载数据
    // 这样可以避免显示 loading 状态
    if (currentFilter == TopicListFilter.latest &&
        filter.isEmpty &&
        orderParam == null) {
      final preloadedService = PreloadedDataService();
      final preloadedData = preloadedService.getInitialTopicListSync();
      if (preloadedData != null) {
        _rememberTags(preloadedData);
        final result = _paginationHelper.processRefresh(
          PaginationResult(
            items: _syncFirstPage(
              preloadedData.topics,
              generation: generation,
              trackingGeneration: trackingGeneration,
              filter: currentFilter,
              scoped: false,
              subset: null,
              moreUrl: preloadedData.moreTopicsUrl,
            ),
            moreUrl: preloadedData.moreTopicsUrl,
          ),
        );
        _setLoadedCategories(result.items);
        return completePagedRefresh(PagedPage.fromPagination(result));
      }
      if (preloadedService.hasInitialTopicList) {
        final asyncPreloaded = await preloadedService.getInitialTopicList();
        if (!_isCurrentGeneration(generation, trackingGeneration)) {
          return const <Topic>[];
        }
        if (asyncPreloaded != null) {
          _rememberTags(asyncPreloaded);
          final result = _paginationHelper.processRefresh(
            PaginationResult(
              items: _syncFirstPage(
                asyncPreloaded.topics,
                generation: generation,
                trackingGeneration: trackingGeneration,
                filter: currentFilter,
                scoped: false,
                subset: null,
                moreUrl: asyncPreloaded.moreTopicsUrl,
              ),
              moreUrl: asyncPreloaded.moreTopicsUrl,
            ),
          );
          _setLoadedCategories(result.items);
          return completePagedRefresh(PagedPage.fromPagination(result));
        }
      }
    }

    // 如果没有预加载数据，走正常的异步流程
    final service = ref.read(discourseServiceProvider);
    final response = await _fetchTopics(
      service,
      currentFilter,
      0,
      filter,
      order: orderParam,
      ascending: ascendingParam,
      subset: subset,
      expectedGeneration: generation,
      expectedTrackingGeneration: trackingGeneration,
    );
    if (!_isCurrentGeneration(generation, trackingGeneration)) {
      return const <Topic>[];
    }

    final result = _paginationHelper.processRefresh(
      PaginationResult(
        items: _syncFirstPage(
          response.topics,
          generation: generation,
          trackingGeneration: trackingGeneration,
          filter: currentFilter,
          scoped: filter.isNotEmpty,
          subset: subset,
          moreUrl: response.moreTopicsUrl,
        ),
        moreUrl: response.moreTopicsUrl,
      ),
    );
    _setLoadedCategories(result.items);
    return completePagedRefresh(PagedPage.fromPagination(result));
  }

  /// 第一页落地前后与追踪状态对账（对齐网页版 findTopicList 里的
  /// tracking.sync）。延迟修正就地作用于返回的列表；回灌改的是另一个
  /// provider，推到下一个事件循环：build 同步段里改别的 provider 会被
  /// Riverpod 拦下，异步 build 的结果也要等微任务才落地——推迟后回灌
  /// 触发的 _syncFromTrackingState 才会作用在新列表而不是旧列表上。
  List<Topic> _syncFirstPage(
    List<Topic> topics, {
    required int generation,
    required int trackingGeneration,
    required TopicListFilter filter,
    required bool scoped,
    required String? subset,
    required String? moreUrl,
  }) {
    if (!_isCurrentGeneration(generation, trackingGeneration)) return topics;
    final trackingNotifier = ref.read(topicTrackingStateProvider.notifier);
    final fixed = trackingNotifier.fixDelayedServerState(
      topics,
      isNewList: filter == TopicListFilter.newTopics && !scoped,
    );
    final compensate =
        !scoped &&
            subset == null &&
            moreUrl == null &&
            (filter == TopicListFilter.newTopics ||
                filter == TopicListFilter.unread)
        ? filter
        : null;
    Future(() {
      if (!_isCurrentGeneration(generation, trackingGeneration)) return;
      ref
          .read(topicTrackingStateProvider.notifier)
          .syncFromTopicList(fixed, compensate: compensate);
    });
    return fixed;
  }

  Future<TopicListResponse> _fetchTopics(
    DiscourseService service,
    TopicListFilter filter,
    int page,
    TopicFilterParams params, {
    String? order,
    bool? ascending,
    String? subset,
    int? expectedGeneration,
    int? expectedTrackingGeneration,
  }) async {
    final response = await _requestTopics(
      service,
      filter,
      page,
      params,
      order: order,
      ascending: ascending,
      subset: subset,
    );
    if (ref.mounted &&
        (expectedGeneration == null ||
            expectedGeneration == _requestGeneration) &&
        (expectedTrackingGeneration == null ||
            expectedTrackingGeneration ==
                ref
                    .read(topicTrackingStateProvider.notifier)
                    .buildGeneration)) {
      _rememberTags(response);
    }
    return response;
  }

  Future<TopicListResponse> _requestTopics(
    DiscourseService service,
    TopicListFilter filter,
    int page,
    TopicFilterParams filterParams, {
    String? order,
    bool? ascending,
    String? subset,
  }) {
    // 如果有筛选条件，使用 getFilteredTopics
    if (filterParams.isNotEmpty) {
      final filterName = _getFilterName(filter);
      return service.getFilteredTopics(
        filter: filterName,
        categoryId: filterParams.categoryId,
        categorySlug: filterParams.categorySlug,
        parentCategorySlug: filterParams.parentCategorySlug,
        tags: filterParams.tags.isNotEmpty ? filterParams.tags : null,
        period: filter.period,
        page: page,
        order: order,
        ascending: ascending,
        subset: subset,
      );
    }

    // 无筛选条件，使用原有方法
    switch (filter) {
      case TopicListFilter.latest:
        return service.getLatestTopics(
          page: page,
          order: order,
          ascending: ascending,
        );
      case TopicListFilter.newTopics:
        return service.getNewTopics(
          page: page,
          order: order,
          ascending: ascending,
          subset: subset,
        );
      case TopicListFilter.unread:
        return service.getUnreadTopics(
          page: page,
          order: order,
          ascending: ascending,
        );
      case TopicListFilter.unseen:
        return service.getUnseenTopics(
          page: page,
          order: order,
          ascending: ascending,
        );
      case TopicListFilter.top:
        return service.getTopTopics();
      case TopicListFilter.hot:
        return service.getHotTopics(
          page: page,
          order: order,
          ascending: ascending,
        );
    }
  }

  String _getFilterName(TopicListFilter filter) => filter.filterName;

  /// 根据分类 ID 和标签构建筛选参数
  TopicFilterParams _buildFilterParams(List<String> tags) {
    if (_categoryId == null && tags.isEmpty) {
      return const TopicFilterParams();
    }
    if (_categoryId != null) {
      final categoryMap = ref.read(categoryMapProvider).value ?? {};
      final category = categoryMap[_categoryId];
      String? parentSlug;
      if (category?.parentCategoryId != null) {
        parentSlug = categoryMap[category!.parentCategoryId]?.slug;
      }
      return TopicFilterParams(
        categoryId: _categoryId,
        categorySlug: category?.slug,
        categoryName: category?.name,
        parentCategorySlug: parentSlug,
        tags: tags,
      );
    }
    return TopicFilterParams(tags: tags);
  }

  /// 获取当前筛选参数（供非 build 方法使用）
  TopicFilterParams _currentFilterParams() {
    return _buildFilterParams(ref.read(tabTagsProvider(_categoryId)));
  }

  /// 获取当前筛选模式
  TopicListFilter get _currentFilter => ref.read(topicFilterProvider);

  /// 获取当前排序参数
  (String?, bool?) _currentSortParams() {
    final sortOrder = ref.read(topicSortOrderProvider);
    final orderParam = sortOrder.apiValue;
    final ascendingParam = orderParam != null
        ? ref.read(topicSortAscendingProvider)
        : null;
    return (orderParam, ascendingParam);
  }

  /// 刷新列表。
  Future<void> refresh() => _refreshTopics(silent: false);

  Future<void> silentRefresh() => _refreshTopics(silent: true);

  Future<void> _refreshTopics({required bool silent}) async {
    final generation = ++_requestGeneration;
    final trackingGeneration =
        ref.read(topicTrackingStateProvider.notifier).buildGeneration;
    final query = updateQuery;
    final filterParams = _currentFilterParams();
    if (!silent) {
      _knownTags.clear();
      _loadedCategoryIds.clear();
      _hasUncategorizedLoadedTopic = false;
      _pendingLoadMoreStates.clear();
      resetPagingState();
      state = const AsyncValue.loading();
    }
    try {
      final response = await _fetchTopics(
        ref.read(discourseServiceProvider),
        query.filter,
        0,
        filterParams,
        order: query.order,
        ascending: query.order == null ? null : query.ascending,
        subset: query.filter == TopicListFilter.newTopics
            ? query.subset.apiValue
            : null,
        expectedGeneration: generation,
        expectedTrackingGeneration: trackingGeneration,
      );
      if (!_isCurrentGeneration(generation, trackingGeneration) ||
          !query.sameRequest(updateQuery)) {
        return;
      }
      final result = _paginationHelper.processRefresh(
        PaginationResult(
          items: _syncFirstPage(
            response.topics,
            generation: generation,
            trackingGeneration: trackingGeneration,
            filter: query.filter,
            scoped: filterParams.isNotEmpty,
            subset: query.filter == TopicListFilter.newTopics
                ? query.subset.apiValue
                : null,
            moreUrl: response.moreTopicsUrl,
          ),
          moreUrl: response.moreTopicsUrl,
        ),
      );
      _pendingLoadMoreStates.clear();
      _setLoadedCategories(result.items);
      state = AsyncValue.data(
        completePagedRefresh(PagedPage.fromPagination(result)),
      );
    } catch (error, stack) {
      if (!ref.mounted || generation != _requestGeneration) return;
      if (silent) {
        debugPrint('Silent refresh failed: $error');
      } else {
        state = AsyncValue.error(error, stack);
      }
    }
  }

  /// 返回 null 表示请求已过期；失败向上传递以保留横幅。
  Future<List<int>?> loadBefore(List<int> topicIds) async {
    if (topicIds.isEmpty) return [];
    if (state.isLoading || state.value == null) return null;
    final generation = ++_requestGeneration;
    final query = updateQuery;
    final params = _currentFilterParams();
    final response = await ref
        .read(discourseServiceProvider)
        .getFilteredTopics(
          filter: query.filter.filterName,
          categoryId: params.categoryId,
          categorySlug: params.categorySlug,
          parentCategorySlug: params.parentCategorySlug,
          tags: params.tags,
          order: query.order,
          ascending: query.order == null ? null : query.ascending,
          subset: query.filter == TopicListFilter.newTopics
              ? query.subset.apiValue
              : null,
          topicIds: topicIds,
        );
    if (!ref.mounted ||
        generation != _requestGeneration ||
        !query.sameRequest(updateQuery) ||
        state.isLoading ||
        state.value == null) {
      return null;
    }
    _rememberTags(response);
    _addLoadedCategories(response.topics);
    state = AsyncValue.data(
      prependTopicUpdates(state.value!, response.topics, topicIds),
    );
    return response.topics.map((topic) => topic.id).toList();
  }

  /// 加载更多
  Future<void> loadMore() async {
    final generation = _requestGeneration;
    final trackingGeneration =
        ref.read(topicTrackingStateProvider.notifier).buildGeneration;
    var mergedPageSucceeded = false;
    await runPagedLoadMore((currentTopics, nextPage) async {
      final service = ref.read(discourseServiceProvider);
      final filterParams = _currentFilterParams();
      final (order, ascending) = _currentSortParams();
      final subset = _currentFilter == TopicListFilter.newTopics
          ? ref.read(topicNewSubsetProvider).apiValue
          : null;
      final response = await _fetchTopics(
        service,
        _currentFilter,
        nextPage,
        filterParams,
        order: order,
        ascending: ascending,
        subset: subset,
        expectedGeneration: generation,
        expectedTrackingGeneration: trackingGeneration,
      );
      if (!_isCurrentGeneration(generation, trackingGeneration)) {
        return PagedPage<Topic>(
          items: state.value ?? currentTopics,
          hasMore: false,
          advancePage: false,
        );
      }

      // 以 await 返回后的最新 state.value 作为拼页基底，保留加载期间落地到
      // 前序页的实时已读更新；同时将新拉回页与 _pendingLoadMoreStates（保留超
      // 2000 活跃池转冷淘汰的在途终态）及当前最新追踪表双单调对账合并。
      final latestTopics = state.value ?? currentTopics;
      final tracking = ref.read(topicTrackingStateProvider);
      final syncedPageTopics = _applyTrackingSnapshot(
        response.topics,
        tracking,
        pendingStates: _pendingLoadMoreStates,
      );

      final currentState = PaginationState(items: latestTopics);
      final paginationResult = _paginationHelper.processLoadMore(
        currentState,
        PaginationResult(
          items: syncedPageTopics,
          moreUrl: response.moreTopicsUrl,
        ),
      );
      _addLoadedCategories(syncedPageTopics);

      // 若前序页已有索引，增量追加新页条目，避免后续首条增量消息重扫整表。
      if (identical(_indexedTopicsSource, latestTopics)) {
        final nextItems = paginationResult.items;
        for (var i = latestTopics.length; i < nextItems.length; i++) {
          _topicIndexById[nextItems[i].id] = i;
        }
        _indexedTopicsSource = nextItems;
      }

      mergedPageSucceeded = true;
      return PagedPage.fromPagination(
        paginationResult,
        advancePage: response.topics.isNotEmpty,
      );
    });
    // 拼页成功且未过期时清空暂存；若失败则保留供紧随 retryLoadMore 继续对账。
    if (mergedPageSucceeded &&
        ref.mounted &&
        !isLoadMoreFailed &&
        generation == _requestGeneration) {
      _pendingLoadMoreStates.clear();
    }
  }

  /// 手动重试加载更多
  Future<void> retryLoadMore() {
    return retryPagedLoadMore(loadMore);
  }

  /// 刷新单条话题状态（用于 MessageBus 更新）
  Future<void> refreshTopic(int topicId) async {
    final currentTopics = state.value;
    if (currentTopics == null) return;

    final existingIndex = currentTopics.indexWhere((t) => t.id == topicId);
    if (existingIndex == -1) {
      return;
    }
    final existingTopic = currentTopics[existingIndex];

    try {
      final service = ref.read(discourseServiceProvider);
      final detail = await service.getTopicDetail(topicId);

      final updatedTopic = Topic(
        id: detail.id,
        title: detail.title,
        slug: detail.slug,
        categoryId: detail.categoryId.toString(),
        postsCount: detail.postsCount,
        replyCount: detail.postsCount > 0 ? detail.postsCount - 1 : 0,
        views: existingTopic.views,
        likeCount: existingTopic.likeCount,
        lastPostedAt: existingTopic.lastPostedAt,
        pinned: existingTopic.pinned,
        tags: detail.tags ?? existingTopic.tags,
        posters: existingTopic.posters,
        unseen: false,
        unread: 0,
        lastReadPostNumber: detail.postsCount,
        highestPostNumber: detail.postsCount,
        lastPosterUsername: detail.postStream.posts.isNotEmpty
            ? detail.postStream.posts.last.username
            : existingTopic.lastPosterUsername,
      );

      final newList = currentTopics.map((t) {
        return t.id == topicId ? updatedTopic : t;
      }).toList();

      _setLoadedCategories(newList);
      if (identical(_indexedTopicsSource, currentTopics)) {
        _indexedTopicsSource = newList;
      }
      _setTopicsPreservingLoadState(newList);
    } catch (e) {
      debugPrint('[TopicList] 刷新话题 $topicId 失败: $e');
    }
  }

  /// 忽略尚未读过的置顶话题，与分组未读计数使用同一规则。
  /// 已读过话题里的未读回复不在此操作范围内。
  Future<void> markPinnedTopicsRead(List<Topic> topics) async {
    final userId = ref.read(currentUserProvider).value?.id;
    if (userId == null) return;
    final targets = topics
        .where((topic) => topic.pinned && topic.isUnseenTopic)
        .toList();
    if (targets.isEmpty) return;
    final changedIds = await ref.read(discourseServiceProvider).dismissTopicIds(
      targets.map((topic) => topic.id).toList(),
      dismissPosts: false,
    );
    if (!ref.mounted || ref.read(currentUserProvider).value?.id != userId) {
      return;
    }
    final requested = targets.map((topic) => topic.id).toSet();
    final changed = changedIds.where(requested.contains).toSet();
    final tracking = ref.read(topicTrackingStateProvider.notifier);
    for (final topic in targets.where((topic) => changed.contains(topic.id))) {
      if (!ref.read(topicTrackingStateProvider).containsKey(topic.id)) {
        tracking.syncFromTopicList([topic]);
      }
    }
    final current = state.value;
    if (current != null) {
      state = AsyncValue.data([
        for (final topic in current)
          if (changed.contains(topic.id))
            topic.copyWith(unseen: false)
          else
            topic,
      ]);
    }
    // 只清除 NEW 标记，保留真实阅读位置及未读回复。
    tracking.dismissNewTopicIds(changed);
  }

  /// 忽略全部（新话题或未读话题）
  Future<void> dismissAll() async {
    final service = ref.read(discourseServiceProvider);
    final filter = _currentFilter;
    if (filter == TopicListFilter.newTopics) {
      final subset = ref.read(topicNewSubsetProvider);
      await service.dismissNewTopics(
        categoryId: _categoryId,
        dismissTopics: subset != NewSubset.replies,
        dismissPosts: subset != NewSubset.topics,
      );
      // 同步更新追踪状态计数（与服务端 dismiss 对齐）
      final trackingNotifier = ref.read(topicTrackingStateProvider.notifier);
      if (subset != NewSubset.replies) {
        trackingNotifier.dismissNewTopics(categoryId: _categoryId);
      }
      if (subset != NewSubset.topics) {
        trackingNotifier.dismissUnreadTopics(categoryId: _categoryId);
      }
    } else if (filter == TopicListFilter.unread) {
      await service.dismissUnreadTopics(categoryId: _categoryId);
      // 同步更新追踪状态计数
      ref
          .read(topicTrackingStateProvider.notifier)
          .dismissUnreadTopics(categoryId: _categoryId);
    }
    _loadedCategoryIds.clear();
    _hasUncategorizedLoadedTopic = false;
    _pendingLoadMoreStates.clear();
    state = AsyncValue.data(
      completePagedRefresh(
        const PagedPage<Topic>(items: <Topic>[], hasMore: false),
      ),
    );
  }

  /// 判断本批次增量变更是否有可能影响当前分类列表。
  ///
  /// 优先按屏幕上实际已加载话题的分类集合（`_loadedCategoryIds`）判定，
  /// 确保分类元数据滞后时回退加载的跨分类话题行绝不漏收增量更新；
  /// 同时在分页加载中/失败待重试期间对本分类及其子分类放行以记录在途终态，
  /// 非加载中且无关分类推送直接早退保持 `debugIndexRebuildCount == 0`。
  bool _deltaMayAffectCurrentCategory(TopicTrackingDelta delta) {
    final currentCatId = _categoryId;
    if (currentCatId == null) return true;
    if (delta.hasUnknownCategory || delta.changedCategoryIds.isEmpty) {
      return true;
    }
    if (_hasUncategorizedLoadedTopic || _loadedCategoryIds.isEmpty) {
      return true;
    }
    for (final changedCatId in delta.changedCategoryIds) {
      if (_loadedCategoryIds.contains(changedCatId)) {
        return true;
      }
    }
    if (isLoadingMore || isLoadMoreFailed) {
      if (delta.changedCategoryIds.contains(currentCatId)) {
        return true;
      }
      final categoryMap = ref.read(categoryMapProvider).value;
      if (categoryMap == null) return true;
      for (final changedCatId in delta.changedCategoryIds) {
        final category = categoryMap[changedCatId];
        if (category == null || category.parentCategoryId == currentCatId) {
          return true;
        }
      }
    }
    return false;
  }

  static List<Topic> _applyTrackingSnapshot(
    List<Topic> topics,
    Map<int, TrackedTopicState> tracking, {
    Map<int, TrackedTopicState> pendingStates =
        const <int, TrackedTopicState>{},
  }) {
    if (topics.isEmpty || (tracking.isEmpty && pendingStates.isEmpty)) {
      return topics;
    }
    List<Topic>? updated;
    for (var i = 0; i < topics.length; i++) {
      var current = topics[i];
      var changed = false;
      final pending = pendingStates[current.id];
      if (pending != null) {
        final merged = _mergeTopicWithTracked(current, pending);
        if (merged != null) {
          current = merged;
          changed = true;
        }
      }
      final tracked = tracking[current.id];
      if (tracked != null) {
        final merged = _mergeTopicWithTracked(current, tracked);
        if (merged != null) {
          current = merged;
          changed = true;
        }
      }
      if (changed) {
        updated ??= [...topics];
        updated[i] = current;
      }
    }
    return updated ?? topics;
  }

  /// 消费 [topicTrackingDeltaProvider] 的增量变更批次：
  /// - 常规增量事件先按实际已加载分类预过滤，再通过 O(1) 索引表检查
  ///   [TopicTrackingDelta.changedTopicIds] 是否存在于当前列表中，不相关话题直接跳过；
  /// - `loadMore()` 进行中或失败待重试期间，未命中当前列表的变更终态暂存至
  ///   `_pendingLoadMoreStates`，避免超 2000 活跃池转冷淘汰后第 2 页落回旧游标；
  /// - 仅在 [TopicTrackingDelta.fullSync]（异步预加载合并）时执行一次全表对账。
  void _syncFromTrackingDelta(TopicTrackingDelta delta) {
    final topics = state.value;
    if (topics == null || topics.isEmpty) return;

    final tracking = ref.read(topicTrackingStateProvider);
    if (tracking.isEmpty && delta.changedStates.isEmpty) return;

    if (delta.fullSync) {
      assert(() {
        debugFullScanCount++;
        return true;
      }());
      _syncFromTrackingState(tracking);
      return;
    }

    if (delta.changedTopicIds.isEmpty) return;
    if (!_deltaMayAffectCurrentCategory(delta)) return;

    final indexById = _indexForTopics(topics);
    final retainPending = isLoadingMore || isLoadMoreFailed;
    List<Topic>? newList;
    var matchedAny = false;
    for (final topicId in delta.changedTopicIds) {
      final index = indexById[topicId];
      final tracked = delta.changedStates[topicId] ?? tracking[topicId];
      if (index == null) {
        if (retainPending && tracked != null) {
          _rememberPendingLoadMoreState(topicId, tracked);
        }
        continue;
      }
      matchedAny = true;
      if (tracked == null) continue;
      final updated = _mergeTopicWithTracked(topics[index], tracked);
      if (updated == null) continue;
      newList ??= [...topics];
      newList[index] = updated;
    }

    if (matchedAny) {
      assert(() {
        debugIncrementalSyncCount++;
        return true;
      }());
    }
    if (newList != null) {
      // 元素 ID 与下标布局未变，直接把索引源指向新快照，省去下次重建索引。
      _indexedTopicsSource = newList;
      _setTopicsPreservingLoadState(newList);
    }
  }

  /// 用 topicTrackingStateProvider 的实时数据刷新当前列表里对应话题的
  /// 已读状态。对齐网页版 topic-tracking-state.js 的 updateTopics:双向同步——
  /// 来新回复时未读数上涨,在别端读完/忽略时红点下降或清除。
  ///
  /// 防串扰不靠"只涨不落"的整体守卫(那会把跨端已读的下降方向也挡死),
  /// 而是两个游标各自单调合并:highestPostNumber 与 lastReadPostNumber
  /// 都只取双方更前进的一侧——旧消息重放两个游标都不倒退,自然不会出现
  /// "刚读完又弹回未读";tracking 初值来自启动快照,可能落后于刚拉回的列表
  /// 数据,取 max 也堵住了未读数被旧快照算虚高的口子。
  void _syncFromTrackingState(Map<int, TrackedTopicState> tracking) {
    final topics = state.value;
    if (topics == null || tracking.isEmpty) return;

    List<Topic>? newList;
    for (var i = 0; i < topics.length; i++) {
      final topic = topics[i];
      final tracked = tracking[topic.id];
      if (tracked == null) continue;

      final updated = _mergeTopicWithTracked(topic, tracked);
      if (updated == null) continue;

      newList ??= [...topics];
      newList[i] = updated;
    }

    if (newList != null) {
      if (identical(_indexedTopicsSource, topics)) {
        _indexedTopicsSource = newList;
      }
      _setTopicsPreservingLoadState(newList);
    }
  }

  static Topic? _mergeTopicWithTracked(Topic topic, TrackedTopicState tracked) {
    final highest = math.max(tracked.highestPostNumber, topic.highestPostNumber);
    final trackedLastRead = tracked.lastReadPostNumber;
    final topicLastRead = topic.lastReadPostNumber;
    final lastRead = trackedLastRead == null
        ? topicLastRead
        : (topicLastRead == null
              ? trackedLastRead
              : math.max(trackedLastRead, topicLastRead));

    // 未读数口径对齐服务端 lib/unread.rb:没读过的话题 unread 恒为 0
    // (它走 unseen/NEW 语义,不走未读计数)
    final newUnread = lastRead == null
        ? 0
        : (highest - lastRead).clamp(0, highest);
    // 对齐网页版 updateTopics 的 unseen 回写:读过或已被忽略
    // (dismiss_new 置 isSeen)都不再算新话题
    final newUnseen = lastRead == null && !tracked.isSeen && topic.unseen;

    if (newUnread == topic.unread &&
        highest == topic.highestPostNumber &&
        lastRead == topicLastRead &&
        newUnseen == topic.unseen) {
      return null;
    }

    return topic.copyWith(
      unseen: newUnseen,
      unread: newUnread,
      lastReadPostNumber: lastRead,
      highestPostNumber: highest,
    );
  }

  void updateSeen(int topicId, int highestSeen, {bool updateTracking = true}) {
    final topics = state.value;
    if (topics == null) return;

    final index = topics.indexWhere((t) => t.id == topicId);
    if (index == -1) return;

    final topic = topics[index];
    final currentRead = topic.lastReadPostNumber ?? 0;

    if (highestSeen <= currentRead) return;

    final newUnread = (topic.highestPostNumber - highestSeen).clamp(
      0,
      topic.highestPostNumber,
    );

    final newList = [...topics];
    newList[index] = topic.copyWith(
      unseen: false,
      unread: newUnread,
      newPosts: 0,
      lastReadPostNumber: highestSeen,
    );
    if (identical(_indexedTopicsSource, topics)) {
      _indexedTopicsSource = newList;
    }
    _setTopicsPreservingLoadState(newList);

    if (updateTracking) {
      // 同步更新追踪状态计数（阅读后减少 new/unread 计数）
      ref
          .read(topicTrackingStateProvider.notifier)
          .updateTopicRead(topicId, highestSeen, topic.highestPostNumber);
    }
  }

  /// 标记话题为未读:已读游标显式回退到 highest - 1(与服务端
  /// destroy_last_for 一致)。_syncFromTrackingState 的单调合并只认
  /// 前进方向,回退必须在这里直写列表项;tracking 侧由调用方另行回退,
  /// 两头游标落到同一位置后,后续合并两边等值不会互相顶回。
  /// [all] = true 清空整个游标,回 unseen/NEW 语义(unread 恒 0,
  /// 对齐 lib/unread.rb:没读过的话题不走未读计数)。
  void markUnread(int topicId, {bool all = false}) {
    final topics = state.value;
    if (topics == null) return;

    final index = topics.indexWhere((t) => t.id == topicId);
    if (index == -1) return;

    final topic = topics[index];
    final highest = topic.highestPostNumber;
    final lastRead = all ? null : (highest > 1 ? highest - 1 : null);

    final newList = [...topics];
    newList[index] = topic.copyWith(
      unseen: all,
      unread: lastRead == null ? 0 : (highest - lastRead).clamp(0, highest),
      newPosts: 0,
      lastReadPostNumber: lastRead,
      clearLastRead: lastRead == null,
    );
    if (identical(_indexedTopicsSource, topics)) {
      _indexedTopicsSource = newList;
    }
    _setTopicsPreservingLoadState(newList);
  }
}

final topicListProvider = AsyncNotifierProvider.family
    .autoDispose<TopicListNotifier, List<Topic>, int?>(
      TopicListNotifier.new,
    );

/// 热门话题 Provider
final topTopicsProvider = FutureProvider<TopicListResponse>((ref) async {
  final service = ref.watch(discourseServiceProvider);
  return service.getTopTopics();
});
