import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/shortcut_binding.dart';
import '../providers/discourse_providers.dart';
import '../models/search_filter.dart';
import '../models/search_result.dart';
import '../services/preloaded_data_service.dart';
import '../widgets/common/smart_avatar.dart';
import '../widgets/common/error_view.dart';

import 'package:m3e_ui/m3e_ui.dart';

import '../widgets/common/paged_list_footer.dart';
import '../widgets/search/search_filter_panel.dart';
import '../widgets/search/search_list_skeleton.dart';
import '../widgets/search/search_post_card.dart';
import '../widgets/search/search_preview_dialog.dart';
import '../providers/preferences_provider.dart';
import '../providers/selected_topic_provider.dart';
import '../providers/shortcut_provider.dart';
import '../widgets/layout/master_detail_layout.dart';
import '../utils/responsive.dart';
import 'topic_detail_page/topic_detail_page.dart';

import 'package:dio/dio.dart';

import '../services/app_error_handler.dart';
import '../l10n/s.dart';
import 'user_profile_page.dart';
import '../utils/dialog_utils.dart';
import '../utils/load_more_coordinator.dart';
import '../utils/blocked_user_filter.dart';
import '../utils/discourse_url_parser.dart';
import '../widgets/common/search_capsule.dart';
import '../utils/link_launcher.dart';
import 'settings_page.dart';

/// 搜索框中的站内直达链接标准化。支持完整 URL、`linux.do/...` 和相对路径；
/// 普通关键词原样返回，后续由 [isInternalUrlString] 判定后继续普通搜索。
@visibleForTesting
String normalizeDirectSearchLink(String rawValue) {
  final value = rawValue.trim();
  if (value.startsWith('/')) return value;
  if (RegExp(
    r'^(?:www\.)?linux\.do(?::\d+)?/',
    caseSensitive: false,
  ).hasMatch(value)) {
    return 'https://$value';
  }
  return value;
}

/// 搜索页面
class SearchPage extends ConsumerStatefulWidget {
  static const double parallelMasterWidth = PaneBreakpoints.wideMasterWidth;
  static const double parallelMinDetailWidth =
      PaneBreakpoints.wideMinDetailWidth;

  final String? initialQuery;
  final SearchFilter? initialFilter;

  /// 首页搜索胶囊入口：搜索框包同 tag Hero 做跨页 morph（一镜到底），
  /// 飞行过半后提前聚焦唤起键盘，与胶囊落位衔接
  final bool heroCapsule;

  const SearchPage({
    super.key,
    this.initialQuery,
    this.initialFilter,
    this.embeddedMaster = false,
    this.stackProvider,
    this.onClose,
    this.heroCapsule = false,
    this.parentActive = true,
  });

  final bool embeddedMaster;
  final SelectedTopicProvider? stackProvider;
  final VoidCallback? onClose;

  /// 宿主 tab 是否活跃(嵌入首页左栏时传入:IndexedStack 常驻页共享
  /// 根路由,非活跃 tab 的 surface 注册会截胡活跃 tab 的按键)。
  final bool parentActive;

  @visibleForTesting
  static bool canShowParallelFor(BuildContext context) {
    return MasterDetailLayout.canShowBothPanesFor(
      context,
      masterWidth: parallelMasterWidth,
      minDetailWidth: parallelMinDetailWidth,
    );
  }

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  static const double _heroFocusProgressThreshold = 0.65;
  static const Duration _recentSearchesSkeletonDelay = Duration(
    milliseconds: 300,
  );

  SelectedTopicProvider get _stackProvider =>
      widget.stackProvider ?? selectedSearchProvider;
  final _searchController = TextEditingController();
  final _focusNode = FocusNode();
  final _scrollController = ScrollController();

  /// 保活 Hero 搜索框子树：飞行期间由 placeholderBuilder 留在树中提前聚焦，
  /// 飞行结束通过 GlobalKey 无缝迁回真身，避免 EditableText 重建闪断键盘。
  final GlobalKey _heroSearchChildKey = GlobalKey();
  final LoadMoreCoordinator _loadMoreCoordinator = LoadMoreCoordinator();
  late final ShortcutSurfaceBinding _shortcutSurfaceBinding =
      ShortcutSurfaceBinding(
        ref: ref,
        id: ShortcutSurfaceIds.search,
        triggerAction: ShortcutAction.openSearch,
        kind: ShortcutSurfaceKind.route,
        repeatBehavior: ShortcutSurfaceRepeatBehavior.reveal,
        passthroughActions: ShortcutSurfaceActionSets.globalRoutePassthrough,
        // 嵌入首页左栏(embeddedMaster)时挂在 IndexedStack 常驻 tab 里,
        // 宿主不活跃则不参与分发,否则拦掉其他 tab 的按键。
        enabled: () => !widget.embeddedMaster || widget.parentActive,
      );
  ModalRoute<dynamic>? _route;

  String _currentQuery = '';
  int _currentPage = 1;
  bool _isLoadingMore = false;
  List<SearchPost> _standardPosts = []; // 标准搜索结果（原始）
  List<SearchPost> _allPosts = []; // 最终展示列表（融合后）
  List<SearchUser> _allUsers = [];
  bool _hasMorePosts = false;
  bool _hasMoreUsers = false;
  bool _hasError = false;
  Object? _searchError;
  StackTrace? _searchErrorStack;
  bool _isLoadMoreFailed = false;

  /// 首页标准搜索在途（含带初始查询打开、等转场结束才发的那一段）。
  /// 不能拿「结果为空」推断在途：真的零结果也是空，会一直显示骨架屏
  bool _isSearching = false;

  /// 每发起一轮首页搜索加一；返回时代际已变（换了关键词/排序/筛选、清空）就丢弃，
  /// 免得慢的旧请求盖掉新结果、或把旧关键词的下一页拼进来
  int _searchGeneration = 0;

  /// 独立搜索页自己的平行视界栈，initState 时取好：dispose 里不能再用 ref
  /// （Riverpod 在卸载时直接抛 StateError）
  SelectedTopicNotifier? _ownSearchStack;

  // Hero 入场延迟聚焦与初始搜索转场监听
  bool _initialFocusRequested = false;
  Animation<double>? _focusRouteAnimation;
  Animation<double>? _initialSearchRouteAnimation;
  AnimationStatusListener? _initialSearchStatusListener;

  /// 记录冷启动历史是否异步到达，仅在首次从无到有时做轻柔淡入，已有缓存直接呈现
  bool _animateRecentSearchesReveal = false;

  // 高级过滤器
  late SearchFilter _filter;

  // AI 语义搜索
  bool _siteAiSearchAvailable = false;
  List<SearchPost> _aiPosts = []; // AI 搜索结果（原始）
  bool _isSearchingAi = false;

  @override
  void initState() {
    super.initState();
    _filter = widget.initialFilter ?? const SearchFilter();
    if (widget.stackProvider == null) {
      _ownSearchStack = ref.read(selectedSearchProvider.notifier);
    }
    PreloadedDataService().isAiSemanticSearchEnabled().then((enabled) {
      if (mounted) setState(() => _siteAiSearchAvailable = enabled);
    });
    if (widget.initialQuery != null && widget.initialQuery!.isNotEmpty) {
      _searchController.text = widget.initialQuery!;
      _currentQuery = widget.initialQuery!;
      _isSearching = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _performInitialSearchAfterTransition();
      });
    } else {
      final initialRecent = ref.read(recentSearchesProvider);
      _animateRecentSearchesReveal = !initialRecent.hasLoaded;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _requestFocusAfterTransition();
        _refreshRecentSearches();
      });
    }
    _scrollController.addListener(_onScroll);
  }

  /// 个人资料页等入口会携带初始查询打开搜索页。等待路由转场结束后再启动
  /// 普通搜索与站内 AI 搜索，避免两路结果状态更新和页面入场动画争抢帧预算。
  void _performInitialSearchAfterTransition() {
    final animation = ModalRoute.of(context)?.animation;
    if (animation == null || animation.isCompleted) {
      _performSearch();
      return;
    }

    _detachInitialSearchAnimationListener();
    void listener(AnimationStatus status) {
      if (status != AnimationStatus.completed &&
          status != AnimationStatus.dismissed) {
        return;
      }
      _detachInitialSearchAnimationListener();
      if (mounted && status == AnimationStatus.completed) {
        _performSearch();
      }
    }

    _initialSearchRouteAnimation = animation;
    _initialSearchStatusListener = listener;
    animation.addStatusListener(listener);
  }

  void _detachInitialSearchAnimationListener() {
    final animation = _initialSearchRouteAnimation;
    final listener = _initialSearchStatusListener;
    if (animation != null && listener != null) {
      animation.removeStatusListener(listener);
    }
    _initialSearchRouteAnimation = null;
    _initialSearchStatusListener = null;
  }

  /// Hero 入场时在飞行过约 65% 提前聚焦唤起键盘，利用系统键盘准备时间
  /// 与胶囊落位衔接；普通入场立即聚焦。
  void _requestFocusAfterTransition() {
    if (_initialFocusRequested) return;
    final route = ModalRoute.of(context);
    final animation = route?.animation;
    if (!widget.heroCapsule ||
        animation == null ||
        animation.isCompleted ||
        (animation.status == AnimationStatus.forward &&
            animation.value >= _heroFocusProgressThreshold)) {
      _initialFocusRequested = true;
      _focusNode.requestFocus();
      return;
    }

    _detachFocusAnimationListeners();
    _focusRouteAnimation = animation;
    animation.addListener(_onFocusRouteAnimationTick);
    animation.addStatusListener(_onFocusRouteAnimationStatus);
  }

  void _onFocusRouteAnimationTick() {
    final animation = _focusRouteAnimation;
    if (animation == null || _initialFocusRequested) return;
    if (animation.status == AnimationStatus.forward &&
        animation.value >= _heroFocusProgressThreshold) {
      _completeDeferredFocus();
    }
  }

  void _onFocusRouteAnimationStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _completeDeferredFocus();
    } else if (status == AnimationStatus.dismissed) {
      _detachFocusAnimationListeners();
    }
  }

  void _completeDeferredFocus() {
    if (_initialFocusRequested) return;
    _initialFocusRequested = true;
    _detachFocusAnimationListeners();
    if (mounted) _focusNode.requestFocus();
  }

  void _detachFocusAnimationListeners() {
    final animation = _focusRouteAnimation;
    if (animation == null) return;
    animation.removeListener(_onFocusRouteAnimationTick);
    animation.removeStatusListener(_onFocusRouteAnimationStatus);
    _focusRouteAnimation = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == null || identical(route, _route)) return;
    _route = route;
    _shortcutSurfaceBinding.registerDeferred(
      context,
      onClose: widget.onClose ?? () => Navigator.of(context).maybePop(),
      onFocus: _revealSelf,
    );
  }

  void _revealSelf() {
    final route = _route;
    final navigator = route?.navigator;
    if (route == null || navigator == null || route.isCurrent) return;
    navigator.popUntil((candidate) => identical(candidate, route));
  }

  /// 后台静默刷新最近搜索记录（不阻塞输入与键盘）
  void _refreshRecentSearches() {
    ref.read(recentSearchesProvider.notifier).refresh();
  }

  /// 清空最近搜索记录（乐观清空，失败自动回滚）
  Future<void> _clearRecentSearches() async {
    try {
      await ref.read(recentSearchesProvider.notifier).clear();
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    }
  }

  @override
  void dispose() {
    _detachFocusAnimationListeners();
    _detachInitialSearchAnimationListener();
    _shortcutSurfaceBinding.disposeDeferred();
    // 独立搜索页拥有自己的平行视界栈，退出时应清理；嵌入首页左栏时复用
    // selectedTopicProvider，搜索页被信息流/分类替换不代表右栏详情也应消失。
    // 推迟到卸载完成后再清：卸载期间改 provider 会通知到正在卸载的自己
    final ownStack = _ownSearchStack;
    if (ownStack != null) {
      Future.microtask(() {
        if (ownStack.mounted) ownStack.clear();
      });
    }
    _searchController.dispose();
    _focusNode.dispose();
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

  void _onSearch(String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    if (_tryOpenInternalLink(trimmed)) return;
    _focusNode.unfocus();
    if (trimmed != _currentQuery || _allPosts.isEmpty) {
      ref.read(recentSearchesProvider.notifier).recordSearch(trimmed);
      setState(() {
        _currentQuery = trimmed;
        _currentPage = 1;
        _standardPosts = [];
        _allPosts = [];
        _aiPosts = [];
        _allUsers = [];
        _hasMorePosts = false;
        _hasMoreUsers = false;
        _hasError = false;
        _isLoadMoreFailed = false;
      });
      _performSearch();
    }
  }

  bool _tryOpenInternalLink(String rawValue) {
    final normalized = normalizeDirectSearchLink(rawValue);
    if (!isInternalUrlString(normalized)) return false;

    final topic = DiscourseUrlParser.parseTopic(normalized);
    if (topic != null) {
      if (widget.embeddedMaster || SearchPage.canShowParallelFor(context)) {
        ref
            .read(_stackProvider.notifier)
            .select(
              topicId: topic.topicId,
              initialTitle: topic.slug,
              scrollToPostNumber: topic.postNumber,
            );
      } else {
        Navigator.push(
          context,
          InteractionPageRoute(
            builder: (_) => TopicDetailPage(
              topicId: topic.topicId,
              initialTitle: topic.slug,
              scrollToPostNumber: topic.postNumber,
            ),
          ),
        );
      }
      _focusNode.unfocus();
      return true;
    }

    final user = DiscourseUrlParser.parseUser(normalized);
    if (user == null) return false;
    if (widget.embeddedMaster || SearchPage.canShowParallelFor(context)) {
      ref.read(_stackProvider.notifier).selectProfile(user.username);
    } else {
      Navigator.push(
        context,
        InteractionPageRoute(
          builder: (_) => UserProfilePage(username: user.username),
        ),
      );
    }
    _focusNode.unfocus();
    return true;
  }

  /// 排序或筛选条件变化时重新搜索：已有结果时保留排序栏不动、下方切为骨架屏，
  /// 避免整页连同排序工具栏一起闪烁消失。
  void _reloadForConditionChange() {
    setState(() {
      _currentPage = 1;
      _aiPosts = [];
      _isSearchingAi = false;
      if (_currentQuery.isEmpty) {
        _standardPosts = [];
        _allPosts = [];
        _allUsers = [];
      }
    });
    if (_currentQuery.isNotEmpty) {
      _performSearch();
    }
  }

  void _onSortChanged(SearchSortOrder? order) {
    final currentOrder = ref.read(searchSettingsProvider).sortOrder;
    if (order != null && order != currentOrder) {
      ref.read(searchSettingsProvider.notifier).setSortOrder(order);
      _reloadForConditionChange();
    }
  }

  void _onFilterChanged(SearchFilter newFilter) {
    setState(() => _filter = newFilter);
    _reloadForConditionChange();
  }

  void _openFilterPanel() {
    showAppBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => DraggableScrollableSheet(
        initialChildSize: 0.85,
        minChildSize: 0.5,
        maxChildSize: 0.95,
        expand: false,
        builder: (context, scrollController) => SearchFilterPanel(
          filter: _filter,
          onFilterChanged: _onFilterChanged,
          hideInType: true,
        ),
      ),
    );
  }

  /// 从查询字符串中移除 order:xxx 部分，返回纯净的查询
  String _stripOrderFromQuery(String query) {
    return query
        .replaceAll(
          RegExp(r'\s*order:(relevance|latest|likes|views|latest_topic)\s*'),
          ' ',
        )
        .trim();
  }

  /// 从查询字符串中提取排序方式
  SearchSortOrder? _extractOrderFromQuery(String query) {
    final match = RegExp(r'order:(relevance|latest|likes|views|latest_topic)')
        .firstMatch(query);
    if (match == null) return null;
    final orderValue = match.group(1);
    return SearchSortOrder.values.firstWhere(
      (e) => e.value == orderValue,
      orElse: () => SearchSortOrder.relevance,
    );
  }

  /// RRF（Reciprocal Rank Fusion）算法，与 Discourse 前端一致
  /// 将标准搜索结果和 AI 搜索结果按倒数排名融合
  List<SearchPost> _mergeWithRRF(
    List<SearchPost> standard,
    List<SearchPost> ai,
  ) {
    if (ai.isEmpty) return standard;
    if (standard.isEmpty) return ai;

    const k = 5; // RRF 常数，与 Discourse 一致

    // 为每个结果计算 RRF 分数，key 为 topic_id
    final scoreMap = <int, double>{};
    final postMap = <int, SearchPost>{};

    for (var i = 0; i < standard.length; i++) {
      final topicId = standard[i].topic?.id;
      if (topicId == null) continue;
      scoreMap[topicId] = 1.0 / (i + k);
      postMap[topicId] = standard[i];
    }

    for (var i = 0; i < ai.length; i++) {
      final topicId = ai[i].topic?.id;
      if (topicId == null) continue;
      if (scoreMap.containsKey(topicId)) {
        // 两个列表都有的结果，分数累加（排名更靠前）
        scoreMap[topicId] = scoreMap[topicId]! + 1.0 / (i + k);
      } else {
        scoreMap[topicId] = 1.0 / (i + k);
        postMap[topicId] = ai[i];
      }
    }

    // 按 RRF 分数降序排列
    final sortedIds = scoreMap.keys.toList()
      ..sort((a, b) => scoreMap[b]!.compareTo(scoreMap[a]!));

    return sortedIds.map((id) => postMap[id]!).toList();
  }

  /// 根据当前 AI 开关状态重新构建展示列表
  void _rebuildDisplayPosts() {
    final settings = ref.read(searchSettingsProvider);
    final showAi =
        _siteAiSearchAvailable &&
        settings.aiSearchEnabled &&
        settings.sortOrder == SearchSortOrder.relevance &&
        _aiPosts.isNotEmpty;

    if (showAi) {
      _allPosts = _mergeWithRRF(_standardPosts, _aiPosts);
    } else {
      _allPosts = List.of(_standardPosts);
    }
  }

  bool _shouldTriggerAiSearch() {
    final sortOrder = ref.read(searchSettingsProvider).sortOrder;
    final aiEnabled = ref.read(searchSettingsProvider).aiSearchEnabled;
    return _siteAiSearchAvailable &&
        aiEnabled &&
        sortOrder == SearchSortOrder.relevance;
  }

  void _triggerAiSearch(String query) async {
    final generation = _searchGeneration;
    setState(() => _isSearchingAi = true);
    try {
      final service = ref.read(discourseServiceProvider);
      final aiResult = await service.semanticSearch(query: query);
      // 已换了一轮搜索：结果和在途标记都归新一轮管
      if (!mounted || generation != _searchGeneration) return;

      // 标记为 AI 生成
      _aiPosts = aiResult.posts
          .map((p) => p.copyWith(isAiGenerated: true))
          .toList();

      setState(() {
        _isSearchingAi = false;
        // 若标准搜索仍在途（如保留旧结果刷新期间），等标准结果返回时再统一融合，
        // 避免新 AI 结果混入上一轮旧条件的列表中。
        if (!_isSearching) {
          _rebuildDisplayPosts();
        }
      });
    } catch (e) {
      // 静默失败，404/403/429 都不影响标准搜索
      if (mounted && generation == _searchGeneration) {
        setState(() => _isSearchingAi = false);
      }
    }
  }

  Future<void> _performSearch() async {
    if (_currentQuery.isEmpty) return;

    final isLoadMore = _currentPage > 1;
    if (!isLoadMore) {
      _loadMoreCoordinator.resetCooldown();
      _searchGeneration++;
    }
    final generation = _searchGeneration;

    setState(() {
      _hasError = false;
      _isLoadMoreFailed = false;
      if (!isLoadMore) {
        _isLoadingMore = false;
        _isSearching = true;
        // 上一轮的 AI 搜索作废；这一轮要搜下面会重新置上
        _aiPosts = [];
        _isSearchingAi = false;
      }
    });

    try {
      final service = ref.read(discourseServiceProvider);
      final sortOrder = ref.read(searchSettingsProvider).sortOrder;

      // 构建查询字符串
      final cleanQuery = _stripOrderFromQuery(_currentQuery);
      String searchQuery = cleanQuery;

      // 添加过滤条件
      final filterQuery = _filter.toQueryString();
      if (filterQuery.isNotEmpty) {
        searchQuery = '$searchQuery $filterQuery';
      }

      // 添加排序
      if (sortOrder.value != null) {
        searchQuery = '$searchQuery order:${sortOrder.value}';
      }

      // 首页搜索时并行触发 AI 语义搜索
      if (_currentPage == 1 && _shouldTriggerAiSearch()) {
        _triggerAiSearch(cleanQuery);
      }

      final result = await service.search(
        query: searchQuery,
        page: _currentPage,
        typeFilter: 'topic',
      );
      if (!mounted || generation != _searchGeneration) return;

      setState(() {
        if (!isLoadMore) {
          _standardPosts = result.posts;
          _allUsers = result.users;
        } else {
          _standardPosts.addAll(result.posts);
        }
        _hasMorePosts = result.hasMorePosts && result.posts.isNotEmpty;
        _hasMoreUsers = result.hasMoreUsers;
        _isLoadingMore = false;
        _isSearching = false;
        _rebuildDisplayPosts();
      });
    } catch (e, s) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() {
        _isLoadingMore = false;
        if (isLoadMore) {
          // 加载更多失败：回退页码，显示重试
          _currentPage--;
          _isLoadMoreFailed = true;
        } else {
          // 首次搜索或条件刷新失败：清空旧结果并显示全局错误，避免展示与当前条件不符的过时结果
          _isSearching = false;
          _standardPosts = [];
          _allPosts = [];
          _aiPosts = [];
          _allUsers = [];
          _hasError = true;
          _searchError = e;
          _searchErrorStack = s;
        }
      });
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadMoreFailed) return;
    final generation = _searchGeneration;
    await _loadMoreCoordinator.loadMore(
      loadMore: _loadMorePage,
      hasMore: () => _hasMorePosts,
      // 过期分页结束后也不能用新查询的结果数量更新冷却状态。
      isActive: () => mounted && generation == _searchGeneration,
      progressCount: () => _allPosts.length,
    );
  }

  Future<void> _loadMorePage() async {
    if (_isLoadingMore || !_hasMorePosts || _isLoadMoreFailed) return;

    setState(() {
      _isLoadingMore = true;
      _currentPage++;
    });

    await _performSearch();
  }

  void _clearSearch() {
    _searchController.clear();
    _loadMoreCoordinator.resetCooldown();
    // 在途的请求回来也别再写状态
    _searchGeneration++;
    final currentRecent = ref.read(recentSearchesProvider);
    setState(() {
      _currentQuery = '';
      _standardPosts = [];
      _allPosts = [];
      _aiPosts = [];
      _allUsers = [];
      _isSearching = false;
      _isSearchingAi = false;
      _hasMorePosts = false;
      _hasMoreUsers = false;
      _hasError = false;
      _isLoadMoreFailed = false;
      _currentPage = 1;
      _animateRecentSearchesReveal = !currentRecent.hasLoaded;
    });
    _refreshRecentSearches();
    _focusNode.requestFocus();
  }

  void _clearCategory() {
    setState(() => _filter = _filter.copyWith(clearCategory: true));
    _reloadForConditionChange();
  }

  void _removeTag(String tag) {
    setState(() {
      _filter = _filter.copyWith(
        tags: _filter.tags.where((t) => t != tag).toList(),
      );
    });
    _reloadForConditionChange();
  }

  void _clearStatus() {
    setState(() => _filter = _filter.copyWith(clearStatus: true));
    _reloadForConditionChange();
  }

  void _clearDateRange() {
    setState(() => _filter = _filter.copyWith(clearDateRange: true));
    _reloadForConditionChange();
  }

  void _clearAllFilters() {
    setState(() => _filter = _filter.clear());
    _reloadForConditionChange();
  }

  void _openTopicResult(SearchPost searchPost) {
    final topic = searchPost.topic;
    if (topic == null) return;
    if (widget.embeddedMaster || SearchPage.canShowParallelFor(context)) {
      ref
          .read(_stackProvider.notifier)
          .select(
            topicId: topic.id,
            initialTitle: topic.title,
            scrollToPostNumber: searchPost.postNumber,
          );
      return;
    }
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) => TopicDetailPage(
          topicId: topic.id,
          scrollToPostNumber: searchPost.postNumber,
        ),
      ),
    );
  }

  void _openUserResult(SearchUser user) {
    if (widget.embeddedMaster || SearchPage.canShowParallelFor(context)) {
      ref.read(_stackProvider.notifier).selectProfile(user.username);
      return;
    }
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) => UserProfilePage(username: user.username),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<String?>(
      currentUserProvider.select((value) => value.value?.username),
      (previous, next) {
        if (next != null && next != previous && _currentQuery.isEmpty) {
          _animateRecentSearchesReveal = !ref
              .read(recentSearchesProvider)
              .hasLoaded;
          _refreshRecentSearches();
        }
      },
    );
    final theme = Theme.of(context);
    final selected = ref.watch(_stackProvider);
    final canShowParallel =
        widget.embeddedMaster || SearchPage.canShowParallelFor(context);

    final master = _buildSearchScaffold(theme);
    if (widget.embeddedMaster) return master;
    if (!canShowParallel) return master;

    return MasterDetailLayout(
      masterWidth: SearchPage.parallelMasterWidth,
      minDetailWidth: SearchPage.parallelMinDetailWidth,
      // 列表态与其他双栏页同语义:初始=masterWidth(440,结果卡片比首页
      // 话题卡宽一点),比例只在超大窗口放宽。旧参数(min 0.32/preferred
      // 0.4)让搜索初始就占四成屏宽,明显宽于其他页。
      maxMasterRatio: selected.isStacked ? 0.8 : 0.52,
      preferredMasterRatio: selected.isStacked ? 0.5 : null,
      // 胶片带:搜索列表也在带上,压栈被顶出左侧,倒二层格作预览。
      pinMaster: false,
      master: master,
      panes: [
        for (var i = 0; i < selected.stack.length; i++)
          KeyedSubtree(
            key: _cellKey(selected.stack[i]),
            child: _buildParallelPane(
              selected.stack[i],
              truncateOnPush: i < selected.stack.length - 1,
              // 回调内重读 provider:嵌入面板在注册 ESC 时会捕获这个闭包
              // 且不随宿主 rebuild 刷新,捕获 build 快照的 selected 会让
              // 后续按键用过期的 isStacked 判断 pop/clear。
              onBack: () {
                final notifier = ref.read(_stackProvider.notifier);
                if (ref.read(_stackProvider).isStacked) {
                  notifier.pop();
                } else {
                  notifier.clear();
                }
              },
            ),
          ),
      ],
      emptyDetail: MasterDetailEmptyState(
        icon: Symbols.preview_rounded,
        iconSize: 56,
        message: context.l10n.search_selectResultHint,
      ),
    );
  }

  Key _cellKey(PaneEntry entry) => ValueKey(
    'search_cell_${entry.kind}_'
    '${entry.instanceId ?? entry.username ?? entry.topicId}',
  );

  Widget _buildSearchScaffold(ThemeData theme) {
    final searchField = TextField(
      controller: _searchController,
      focusNode: _focusNode,
      onSubmitted: _onSearch,
      textInputAction: TextInputAction.search,
      textAlignVertical: TextAlignVertical.center,
      // 胶囊模式对齐首页胶囊 hint 的 14px（SearchCapsule 同参）
      style: widget.heroCapsule
          ? theme.textTheme.bodyMedium
          : theme.textTheme.bodyLarge,
      decoration: InputDecoration(
        // 胶囊模式 hint 自绘（下方 Stack 覆盖层）：InputDecorator 的
        // hint 垂直对齐在定高容器里不可控（isDense 偏上 / isCollapsed
        // 偏下，均已翻车），不再依赖
        hintText: widget.heroCapsule ? null : context.l10n.search_hintText,
        isDense: true,
        contentPadding: EdgeInsets.symmetric(
          horizontal: 8,
          vertical: widget.heroCapsule ? 8 : 12,
        ),
        suffixIcon: _searchController.text.isNotEmpty
            ? IconButton(
                icon: const Icon(Symbols.close_rounded, size: 20),
                onPressed: _clearSearch,
              )
            : null,
      ).withoutBorder(),
      onChanged: (value) {
        setState(() {});
      },
    );

    // Hero 入场：搜索框套胶囊容器（与首页胶囊同视觉），跨页 morph 的
    // 落点;flight 用静态胶囊（TextField 不参与飞行，避免光标闪烁）。
    // 40px 定高胶囊须钳制系统字体缩放（HyperOS 大字体档会撑破胶囊）。
    // 注意：MediaQuery.withClampedTextScaling(key: ...) 在 Flutter SDK 内
    // 并未透传 key，必须在外层显式包 KeyedSubtree(key: _heroSearchChildKey)，
    // 才能在 Hero 飞行起止切换 placeholderBuilder 时通过 GlobalKey 保活
    // EditableTextState，避免落地瞬间销毁重建直接关掉刚弹出的软键盘。
    final Widget heroCapsuleChild = KeyedSubtree(
      key: _heroSearchChildKey,
      child: MediaQuery.withClampedTextScaling(
        maxScaleFactor: 1.2,
        child: Padding(
          padding: const EdgeInsets.only(right: 4),
          // 主题的输入框边框（含聚焦高亮）画在胶囊轮廓上
          child: InputFieldShell(
            height: 40,
            padding: const EdgeInsets.only(left: 8),
            radius: 20,
            // Hero child 需要 Material 语境（飞行时脱离原位）。
            // hint 自绘覆盖层：普通 Text + Stack 居中对齐（与首页
            // 胶囊 hint 同布局方式），彻底绕开 InputDecorator 的
            // hint 垂直对齐黑盒
            child: Material(
              type: MaterialType.transparency,
              child: Stack(
                alignment: Alignment.centerLeft,
                children: [
                  if (_searchController.text.isEmpty)
                    Padding(
                      padding: const EdgeInsets.only(left: 8),
                      child: IgnorePointer(
                        child: Text(
                          context.l10n.search_hintText,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  searchField,
                ],
              ),
            ),
          ),
        ),
      ),
    );

    final Widget titleField = widget.heroCapsule
        ? Hero(
            tag: kSearchCapsuleHeroTag,
            // 预测返回(user gesture)时胶囊也要 morph 回首页
            transitionOnUserGestures: true,
            flightShuttleBuilder: searchCapsuleFlightShuttle,
            placeholderBuilder: (context, heroSize, child) => SizedBox.fromSize(
              size: heroSize,
              child: IgnorePointer(
                child: Opacity(opacity: 0, child: child),
              ),
            ),
            child: heroCapsuleChild,
          )
        : searchField;

    return Scaffold(
      resizeToAvoidBottomInset: false,
      appBar: AppBar(
        leading: widget.onClose == null
            ? null
            : IconButton(
                tooltip: context.l10n.common_close,
                icon: const Icon(Symbols.close_rounded),
                onPressed: widget.onClose,
              ),
        titleSpacing: 0,
        title: titleField,
        actions: [
          IconButton(
            icon: const Icon(Symbols.search_rounded),
            onPressed: () => _onSearch(_searchController.text),
            tooltip: context.l10n.common_search,
          ),
          // 过滤器按钮
          Stack(
            children: [
              IconButton(
                icon: const Icon(Symbols.tune_rounded),
                onPressed: _openFilterPanel,
                tooltip: context.l10n.search_advancedSearch,
              ),
              if (_filter.isNotEmpty)
                Positioned(
                  right: 8,
                  top: 8,
                  child: Container(
                    width: 8,
                    height: 8,
                    decoration: BoxDecoration(
                      color: theme.colorScheme.primary,
                      shape: BoxShape.circle,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
      body: Column(
        children: [
          // 已激活的过滤条件（始终显示，便于查看和取消）
          if (_filter.isNotEmpty)
            ActiveSearchFiltersBar(
              filter: _filter,
              onClearCategory: _clearCategory,
              onRemoveTag: _removeTag,
              onClearStatus: _clearStatus,
              onClearDateRange: _clearDateRange,
              onClearAll: _clearAllFilters,
            ),
          Expanded(
            child: _currentQuery.isEmpty
                ? _buildEmptyState(theme)
                : _buildSearchResults(theme),
          ),
        ],
      ),
    );
  }

  Widget _buildParallelPane(
    PaneEntry entry, {
    VoidCallback? onBack,
    bool truncateOnPush = false,
  }) {
    switch (entry.kind) {
      case PaneKind.topic:
        return TopicDetailPage(
          key: ValueKey('search_topic_${entry.instanceId}'),
          topicId: entry.topicId!,
          instanceId: entry.instanceId,
          initialTitle: entry.initialTitle,
          scrollToPostNumber: entry.scrollToPostNumber,
          embeddedMode: true,
          truncateOnPush: truncateOnPush,
          onEmbeddedBack: onBack,
          parentActive: true,
          stackProvider: _stackProvider,
        );
      case PaneKind.profile:
        return EmbeddedStackScope(
          stackProvider: _stackProvider,
          truncateOnPush: truncateOnPush,
          child: UserProfilePage(
            key: ValueKey('search_profile_${entry.username}'),
            username: entry.username!,
            embeddedMode: true,
            onEmbeddedBack: onBack,
            parentActive: widget.parentActive,
          ),
        );
      case PaneKind.settings:
        return EmbeddedStackScope(
          stackProvider: _stackProvider,
          truncateOnPush: truncateOnPush,
          child: SettingsPage(
            embeddedMode: true,
            onEmbeddedBack: onBack,
            parentActive: widget.parentActive,
          ),
        );
    }
  }

  Widget _buildEmptyState(ThemeData theme) {
    final recentState = ref.watch(recentSearchesProvider);
    if (!recentState.hasLoaded && !recentState.isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _currentQuery.isEmpty) {
          _refreshRecentSearches();
        }
      });
    }
    final accountIdentity =
        ref.watch(currentUserProvider.select((value) => value.value?.username)) ??
        'guest';
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final listPadding = EdgeInsets.fromLTRB(16, 16, 16, 16 + keyboardInset);

    final Widget content = recentState.items.isNotEmpty
        ? _FadeInSection(
            key: const ValueKey('recent_searches_list'),
            animate: _animateRecentSearchesReveal,
            child: ListView(
              padding: listPadding,
              children: [
                // 最近搜索标题行
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        context.l10n.search_recentSearches,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w500,
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                      GestureDetector(
                        onTap: recentState.isClearing
                            ? null
                            : _clearRecentSearches,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 2,
                          ),
                          child: Text(
                            context.l10n.common_clear,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.primary,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                // 搜索记录列表
                ...recentState.items.map(
                  (query) => _buildRecentSearchItem(query, theme),
                ),
              ],
            ),
          )
        : Padding(
            padding: EdgeInsets.only(bottom: keyboardInset),
            child: AppEmptyState(
              icon: const Icon(Symbols.search_rounded),
              title: context.l10n.search_emptyHint,
            ),
          );

    // 首次无缓存冷加载：前 300ms 保持清爽不闪骨架，慢请求才在顶部轻柔展示 3 行占位；
    // 有本地缓存或未登录时 isInitialLoading 为 false，首帧直接呈现，绝不阻塞键盘。
    return AppLoadingSwitcher(
      identity: ('recent_searches', accountIdentity),
      loading: recentState.isInitialLoading,
      delay: _recentSearchesSkeletonDelay,
      loadingBuilder: (_) => RecentSearchesSkeleton(padding: listPadding),
      child: content,
    );
  }

  /// 构建最近搜索项
  Widget _buildRecentSearchItem(String query, ThemeData theme) {
    // 提取纯净查询
    final cleanQuery = _stripOrderFromQuery(query);

    return InkWell(
      onTap: () {
        // 如果历史记录中有排序设置，恢复它
        final extractedOrder = _extractOrderFromQuery(query);
        if (extractedOrder != null) {
          ref
              .read(searchSettingsProvider.notifier)
              .setSortOrder(extractedOrder);
        }
        _searchController.text = cleanQuery;
        _onSearch(cleanQuery);
      },
      customBorder: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 8),
        child: Row(
          children: [
            Icon(
              Symbols.history_rounded,
              size: 20,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                query,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurface,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            Icon(
              Symbols.north_west_rounded,
              size: 16,
              color: theme.colorScheme.outline,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSearchResults(ThemeData theme) {
    final keyboardInset = MediaQuery.viewInsetsOf(context).bottom;
    final blockedUsernames = ref.watch(
      preferencesProvider.select((p) => p.normalizedBlockedUsernames),
    );
    final posts = _allPosts
        .where(
          (post) => !BlockedUserFilter.isBlockedUsername(
            post.username,
            blockedUsernames,
          ),
        )
        .toList(growable: false);
    final users = _allUsers
        .where(
          (user) => !BlockedUserFilter.isBlockedUsername(
            user.username,
            blockedUsernames,
          ),
        )
        .toList(growable: false);

    if (_hasError && posts.isEmpty && users.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(bottom: keyboardInset),
        child: ErrorView(
          error: _searchError ?? Exception(context.l10n.search_error),
          stackTrace: _searchErrorStack,
          onRetry: _performSearch,
        ),
      );
    }

    if (posts.isEmpty && users.isEmpty && !_isLoadingMore) {
      // 骨架屏只看首页请求是否在途：搜完是零结果、或结果全被本地屏蔽，都显示空态
      if (_isSearching) {
        return SearchListSkeleton(
          padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + keyboardInset),
        );
      }
      return _buildNoResults(keyboardInset);
    }

    return Column(
      children: [
        // 排序选项（切换排序/筛选期间保持常驻，避免工具栏闪烁）
        if (posts.isNotEmpty || users.isNotEmpty)
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Text(
                  context.l10n.search_sortLabel,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(width: 8),
                AppDropdown<SearchSortOrder>(
                  value: ref.watch(searchSettingsProvider).sortOrder,
                  compact: true,
                  items: SearchSortOrder.values
                      .map(
                        (order) =>
                            AppDropdownItem(value: order, label: order.label),
                      )
                      .toList(),
                  onChanged: _onSortChanged,
                ),
                const Spacer(),
                // AI 搜索开关（仅当站点支持时显示）
                if (_siteAiSearchAvailable) ...[
                  if (_isSearchingAi)
                    Padding(
                      padding: const EdgeInsets.only(right: 6),
                      child: LoadingSpinner(
                        size: 16,
                        color: theme.colorScheme.tertiary,
                      ),
                    ),
                  Icon(
                    Symbols.auto_awesome_rounded,
                    size: 16,
                    color:
                        ref.watch(searchSettingsProvider).sortOrder ==
                            SearchSortOrder.relevance
                        ? theme.colorScheme.tertiary
                        : theme.colorScheme.outline,
                  ),
                  SizedBox(
                    height: 32,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: M3eSwitch(
                        value:
                            ref.watch(searchSettingsProvider).aiSearchEnabled &&
                            ref.watch(searchSettingsProvider).sortOrder ==
                                SearchSortOrder.relevance,
                        onChanged:
                            ref.watch(searchSettingsProvider).sortOrder ==
                                SearchSortOrder.relevance
                            ? (value) {
                                ref
                                    .read(searchSettingsProvider.notifier)
                                    .setAiSearchEnabled(value);
                                setState(() {
                                  _rebuildDisplayPosts();
                                  // 开启时若还没有 AI 结果，触发搜索
                                  if (value &&
                                      _aiPosts.isEmpty &&
                                      _currentQuery.isNotEmpty) {
                                    final cleanQuery = _stripOrderFromQuery(
                                      _currentQuery,
                                    );
                                    _triggerAiSearch(cleanQuery);
                                  }
                                });
                              }
                            : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                ],
                if (!_isSearching)
                  Text(
                    context.l10n.search_resultCount(
                      posts.length,
                      _hasMorePosts ? '+' : '',
                    ),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: _isSearching
              ? SearchListSkeleton(
                  padding: EdgeInsets.fromLTRB(16, 16, 16, 16 + keyboardInset),
                )
              : _FadeInSection(
                  animate: true,
                  child: SearchPostPrewarmScope(
                    posts: posts,
                    child: ListView.builder(
                      controller: _scrollController,
                      addAutomaticKeepAlives: false,
                      padding: EdgeInsets.fromLTRB(
                        16,
                        16,
                        16,
                        16 + keyboardInset,
                      ),
                      itemCount:
                          posts.length +
                          (users.isNotEmpty ? users.length + 1 : 0) +
                          1,
                      itemBuilder: (context, index) {
                        // 帖子结果（标准 + AI 混合）
                        if (index < posts.length) {
                          final searchPost = posts[index];
                          final enableLongPress = ref
                              .watch(preferencesProvider)
                              .longPressPreview;

                          return SearchPostCard(
                            post: searchPost,
                            onTap: () => _openTopicResult(searchPost),
                            onLongPress: enableLongPress
                                ? (cardContext) => SearchPreviewDialog.show(
                                    context,
                                    post: searchPost,
                                    onOpen: () => _openTopicResult(searchPost),
                                    sourceContext: cardContext,
                                  )
                                : null,
                          );
                        }

                        // 用户标题
                        final userStartIndex = posts.length;
                        if (users.isNotEmpty && index == userStartIndex) {
                          return Padding(
                            padding: const EdgeInsets.only(top: 16, bottom: 8),
                            child: _buildSectionHeader(
                              context.l10n.search_users,
                              users.length,
                              _hasMoreUsers,
                            ),
                          );
                        }

                        // 用户结果
                        if (users.isNotEmpty && index > userStartIndex) {
                          final userIndex = index - userStartIndex - 1;
                          if (userIndex < users.length) {
                            return _SearchUserCard(
                              user: users[userIndex],
                              onTap: () => _openUserResult(users[userIndex]),
                            );
                          }
                        }

                        return PagedListFooter(
                          hasMore: _hasMorePosts,
                          isLoadingMore:
                              _loadMoreCoordinator.isRunning && _isLoadingMore,
                          isLoadMoreFailed: _isLoadMoreFailed,
                          onRetry: () {
                            _loadMoreCoordinator.resetCooldown();
                            setState(() => _isLoadMoreFailed = false);
                            _loadMore();
                          },
                        );
                      },
                    ),
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildNoResults(double keyboardInset) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.only(bottom: keyboardInset),
      child: AppEmptyState(
        icon: const Icon(Symbols.search_off_rounded),
        title: context.l10n.search_noResults,
        message: _isSearchingAi ? null : context.l10n.search_tryOtherKeywords,
        // 关键词搜不到时 AI 语义搜索可能还在途，结果回来会替换掉这个空态
        action: _isSearchingAi
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  LoadingSpinner(size: 16, color: theme.colorScheme.tertiary),
                  const SizedBox(width: 8),
                  Text(
                    context.l10n.search_aiSearching,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              )
            : null,
      ),
    );
  }

  Widget _buildSectionHeader(String title, int count, bool hasMore) {
    final theme = Theme.of(context);
    return Row(
      children: [
        Text(
          title,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          hasMore ? '$count+' : '$count',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
      ],
    );
  }
}

/// 首次显现的轻柔淡入包装（不滞留旧骨架，尊重系统减弱动效偏好）
class _FadeInSection extends StatelessWidget {
  const _FadeInSection({
    super.key,
    required this.animate,
    required this.child,
  });

  final bool animate;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!animate ||
        MediaQuery.disableAnimationsOf(context) ||
        MediaQuery.reduceMotionOf(context)) {
      return child;
    }
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      builder: (context, value, child) => Opacity(opacity: value, child: child),
      child: child,
    );
  }
}

/// 搜索结果用户卡片
class _SearchUserCard extends StatelessWidget {
  final SearchUser user;
  final VoidCallback? onTap;

  const _SearchUserCard({required this.user, this.onTap});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              SmartAvatar(
                imageUrl: user.getAvatarUrl().isNotEmpty
                    ? user.getAvatarUrl(size: 80)
                    : null,
                radius: 20,
                fallbackText: user.username,
                backgroundColor: theme.colorScheme.secondaryContainer,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      user.username,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    if (user.name != null && user.name!.isNotEmpty)
                      Text(
                        user.name!,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                  ],
                ),
              ),
              Icon(
                Symbols.chevron_right_rounded,
                color: theme.colorScheme.outline,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
