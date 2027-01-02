import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/shortcut_binding.dart';
import '../providers/discourse_providers.dart';
import '../models/search_filter.dart';
import '../models/search_result.dart';
import '../models/topic.dart';
import '../widgets/topic/topic_card.dart' show TopicCardInteractiveSurface;
import '../widgets/topic/topic_card_appearance.dart';
import '../widgets/topic/topic_preview_dialog.dart';
import '../services/toast_service.dart';
import '../services/preloaded_data_service.dart';
import '../widgets/common/smart_avatar.dart';
import '../widgets/common/emoji_text.dart';
import '../widgets/common/error_view.dart';
import '../widgets/common/paged_list_footer.dart';
import '../widgets/common/fullscreen_swipe_back.dart';
import '../widgets/search/search_filter_panel.dart';
import '../widgets/search/search_list_row.dart';
import '../widgets/search/search_list_skeleton.dart';
import '../widgets/search/search_no_results.dart';
import '../widgets/search/search_post_card.dart';
import '../widgets/search/search_preview_dialog.dart';
import '../widgets/search/search_query_assistant.dart';
import '../providers/preferences_provider.dart';
import '../providers/selected_topic_provider.dart';
import '../providers/shortcut_provider.dart';
import '../widgets/layout/master_detail_layout.dart';
import '../utils/platform_utils.dart';
import '../utils/responsive.dart';
import '../utils/search_query.dart';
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

/// 各部分共用路由时钟。交互返回时跳过时间曲线，所有元素直接跟手。
class SearchCapsuleRoute extends InteractionPageRouteBuilder<void> {
  SearchCapsuleRoute(
    BuildContext context, {
    required this.origin,
    SearchFilter? initialFilter,
  }) : super(
         transitionDuration: isReducedMotionEnabled(context)
             ? Duration.zero
             : duration,
         reverseTransitionDuration: isReducedMotionEnabled(context)
             ? Duration.zero
             : duration,
         pageBuilder: (_, _, _) => SearchPage(initialFilter: initialFilter),
       );

  static const _totalMs = 285;
  static const duration = Duration(milliseconds: _totalMs);
  static const _iconFocusProgress = 100 / _totalMs;

  final SearchCapsuleOrigin origin;
  Animation<double> get clock => controller!.view;
  late final CurvedAnimation progress;
  late final Animation<double> reveal;
  late final Animation<double> results;
  late final Animation<double> back;

  @override
  bool canTransitionFrom(TransitionRoute<dynamic> previousRoute) => false;

  @override
  void install() {
    super.install();
    // 首帧路由离屏测量时会把 animation 临时置为 1，取真实时钟以免跳帧。
    final motion = origin.capsule.dockProgress == 1
        ? const Cubic(.36, .15, .24, 1)
        : const Cubic(0.22, 0.48, 0.24, 1);
    progress = CurvedAnimation(
      parent: clock,
      curve: _SearchCurve(navigator!, motion),
      reverseCurve: _SearchCurve(navigator!, motion).flipped,
    );

    // 右侧关闭按钮等原入口淡出后再出现。
    Animation<double> phase(double start, double end) => progress.drive(
      CurveTween(curve: Interval(start, end, curve: Curves.easeInOut)),
    );
    final collapsed = origin.capsule.isIcon;
    reveal = origin.capsule.dockProgress == 1
        ? progress.drive(CurveTween(curve: SearchCapsule.release))
        : phase(0, collapsed ? 0.38 : 0.56);
    results = phase(collapsed ? 0.14 : 0.26, 1);
    back = phase(0.58, 1);
  }

  @override
  bool didPop(void result) {
    // 交互返回已在起手时记录起点，提交时沿同一进度继续收回。
    if (!navigator!.userGestureInProgress) {
      origin.prepareReturn(progress: progress.value);
    }
    return super.didPop(result);
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    final page = super.buildPage(context, animation, secondaryAnimation);
    final wallpaper = PageBackgroundScope.maybeOf(context)?.backgroundBuilder;
    Widget backdrop(Widget background) =>
        FadeTransition(opacity: reveal, child: background);
    // 页面背景保持原尺寸和坐标，前景中的搜索框单独运动。
    if (wallpaper != null) {
      return PageBackgroundScope(
        backgroundBuilder: (context) => backdrop(wallpaper(context)),
        child: page,
      );
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        backdrop(ColoredBox(color: FluxTheme.of(context).colors.page)),
        page,
      ],
    );
  }

  @override
  void dispose() {
    progress.dispose();
    super.dispose();
  }
}

class _SearchCurve extends Curve {
  const _SearchCurve(this.navigator, this.curve);

  final NavigatorState navigator;
  final Curve curve;

  @override
  double transformInternal(double t) =>
      navigator.userGestureInProgress ? t : curve.transform(t);
}

/// 搜索页面
class SearchPage extends ConsumerStatefulWidget {
  static const double parallelMasterWidth = PaneBreakpoints.wideMasterWidth;
  static const double parallelMinDetailWidth =
      PaneBreakpoints.wideMinDetailWidth;

  final String? initialQuery;
  final SearchFilter? initialFilter;

  const SearchPage({
    super.key,
    this.initialQuery,
    this.initialFilter,
    this.embeddedMaster = false,
    this.stackProvider,
    this.onClose,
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

enum _MoreUsers { available, loading, failed }

typedef _VisibleResults = ({List<SearchPost> posts, List<SearchUser> users});

class _SearchPageState extends ConsumerState<SearchPage> {
  static const Duration _recentSearchesSkeletonDelay = Duration(
    milliseconds: 300,
  );

  SelectedTopicProvider get _stackProvider =>
      widget.stackProvider ?? selectedSearchProvider;
  final _searchController = TextEditingController();
  final _focusNode = FocusNode();
  final _scrollController = ScrollController();
  final _resultsUnderBar = ValueNotifier(false);

  var _loadMoreCoordinator = LoadMoreCoordinator();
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
  SearchCapsuleRoute? _capsuleRoute;
  ValueNotifier<bool>? _backGesture;
  bool _wasEditingBeforeBack = false;

  // null 表示尚未提交，空串表示只有筛选条件的完整搜索。
  String? _currentQuery;
  CancelToken? _searchRequest;
  int _currentPage = 1;
  bool _isLoadingMore = false;
  List<SearchPost> _standardPosts = []; // 标准搜索结果（原始）
  List<SearchPost> _allPosts = []; // 最终展示列表（融合后）
  List<SearchUser> _allUsers = [];
  bool _hasMorePosts = false;
  _MoreUsers? _moreUsers;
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

  // 入场延迟聚焦与初始搜索转场监听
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
    _searchController.addListener(_onDraftChanged);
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

  /// 点输入框立即进入编辑。折叠图标需要先让出位置，再唤起键盘。
  void _requestFocusAfterTransition() {
    final route = _capsuleRoute;
    if (route == null || !route.origin.capsule.isIcon) {
      if (_route?.isCurrent ?? true) _focusNode.requestFocus();
      return;
    }
    _focusRouteAnimation = route.clock;
    _focusRouteAnimation!.addListener(_onFocusRouteAnimationTick);
    _onFocusRouteAnimationTick();
  }

  void _onFocusRouteAnimationTick() {
    final animation = _focusRouteAnimation!;
    if (_route?.isCurrent != true ||
        animation.status == AnimationStatus.reverse) {
      _detachFocusAnimationListeners();
    } else if (animation.isCompleted ||
        animation.value >= SearchCapsuleRoute._iconFocusProgress) {
      _detachFocusAnimationListeners();
      _focusNode.requestFocus();
    }
  }

  void _detachFocusAnimationListeners() {
    _focusRouteAnimation?.removeListener(_onFocusRouteAnimationTick);
    _focusRouteAnimation = null;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == null || identical(route, _route)) return;
    _route = route;
    _capsuleRoute = route is SearchCapsuleRoute ? route : null;
    _backGesture?.removeListener(_onBackGestureChanged);
    _backGesture = _capsuleRoute == null
        ? null
        : route.navigator?.userGestureInProgressNotifier;
    _backGesture?.addListener(_onBackGestureChanged);
    _shortcutSurfaceBinding.registerDeferred(
      context,
      onClose: _closeSearch,
      onFocus: _revealSelf,
    );
  }

  void _closeSearch() {
    final close = widget.onClose;
    if (close != null) {
      close();
    } else {
      Navigator.of(context).maybePop();
    }
  }

  void _onBackGestureChanged() {
    final route = _route!;
    if (_backGesture!.value) {
      if (route.isCurrent) _capsuleRoute?.origin.prepareReturn();
      _wasEditingBeforeBack = route.isCurrent && _focusNode.hasPrimaryFocus;
      return;
    }
    if (!_wasEditingBeforeBack) return;
    _wasEditingBeforeBack = false;
    // 手势期间路由会临时禁止聚焦，取消后等下一次布局恢复焦点域。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && route.isCurrent && _focusNode.canRequestFocus) {
        _focusNode.requestFocus();
      }
    });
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
    const undoWindow = Duration(milliseconds: 4600);
    final recent = ref.read(recentSearchesProvider.notifier);
    try {
      final done = recent.clear(undoWindow: undoWindow);
      ToastService.showUndo(
        context.l10n.search_historyCleared,
        group: recent,
        duration: undoWindow,
        actionLabel: context.l10n.common_undo,
        onUndo: recent.undoClear,
      );
      await done;
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    }
  }

  @override
  void dispose() {
    _searchRequest?.cancel();
    _backGesture?.removeListener(_onBackGestureChanged);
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
    _resultsUnderBar.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_isSearching ||
        _searchController.text.trim() != _currentQuery ||
        !_scrollController.hasClients) {
      return;
    }
    _resultsUnderBar.value =
        _scrollController.position.extentAboveViewport > 0;
    final distance =
        _scrollController.position.maxScrollExtent -
        _scrollController.position.pixels;
    if (_loadMoreCoordinator.shouldTriggerForDistance(distance)) {
      _loadMore();
    }
  }

  // 编辑时保留已提交的列表和滚动位置，删空关键词后才回到历史。
  void _onDraftChanged() {
    final value = _searchController.value;
    // 联想列表会盖住保活的结果列表，只有原词恢复时才沿用其滚动深度。
    _resultsUnderBar.value =
        value.text.trim() == _currentQuery &&
        _scrollController.hasClients &&
        _scrollController.position.extentAboveViewport > 0;
    if (_currentQuery?.isNotEmpty == true &&
        value.text.trim().isEmpty &&
        value.composing.isCollapsed) {
      _resetResults();
    }
  }

  void _submitFromKeyboard(String text) {
    _onSearch(text);
    if (PlatformUtils.isDesktop &&
        _searchController.text.trim() == _currentQuery) {
      _focusNode.requestFocus();
    }
  }

  void _onSearch(String query) {
    if (query.trim().isEmpty) {
      if (_filter.titleOnly) {
        _focusNode.requestFocus();
      } else if (_filter.isNotEmpty) {
        _submitQuery('', '');
      }
      return;
    }
    if (_tryOpenInternalLink(query.trim())) return;
    final parsed = SearchQuery(query);
    final trimmed = parsed.withoutOrder;
    final incomplete = parsed.incompleteOffset;
    if (incomplete != null ||
        parsed.needsKeyword ||
        (_filter.titleOnly && !parsed.hasKeyword)) {
      _searchController.selection = TextSelection.collapsed(
        offset: incomplete ?? _searchController.text.length,
      );
      _focusNode.requestFocus();
      return;
    }
    final order = parsed.order;
    final orderChanged =
        order != null && order != ref.read(searchSettingsProvider).sortOrder;
    if (order != null) {
      if (orderChanged) {
        ref.read(searchSettingsProvider.notifier).setSortOrder(order);
      }
      _searchController.text = trimmed;
    }
    _submitQuery(trimmed, query.trim(), refresh: orderChanged);
  }

  void _submitQuery(String trimmed, String original, {bool refresh = false}) {
    _focusNode.unfocus();
    if (_currentQuery == trimmed && !refresh) {
      if (_hasError && !_isSearching) _performSearch();
      return;
    }
    _detachInitialSearchAnimationListener();
    if (original.isNotEmpty && trimmed != _currentQuery) {
      ref.read(recentSearchesProvider.notifier).recordSearch(original);
    }
    setState(() {
      _currentQuery = trimmed;
      _currentPage = 1;
      _standardPosts = [];
      _allPosts = [];
      _allUsers = [];
      _hasMorePosts = false;
      _moreUsers = null;
    });
    _performSearch();
  }

  bool _isDirectLink(String text) {
    final url = normalizeDirectSearchLink(text);
    return isInternalUrlString(url) &&
        (DiscourseUrlParser.parseTopic(url) != null ||
            DiscourseUrlParser.parseUser(url) != null);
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
    final draft = _searchController.text.trim();
    if ((draft.isEmpty && _filter.isEmpty) ||
        draft != _currentQuery ||
        (_filter.titleOnly && !SearchQuery(draft).hasKeyword)) {
      if (_currentQuery != null) _resetResults();
      return;
    }
    _submitQuery(draft, draft, refresh: true);
  }

  void _onSortChanged(SearchSortOrder? order) {
    final currentOrder = ref.read(searchSettingsProvider).sortOrder;
    if (order != null && order != currentOrder) {
      ref.read(searchSettingsProvider.notifier).setSortOrder(order);
      _reloadForConditionChange();
    }
  }

  void _onFilterChanged(SearchFilterResult result) {
    final newFilter = result.filter;
    final aiSearchEnabled = result.aiSearchChange;
    final editing = result.tip != null;
    if (editing && newFilter == _filter && aiSearchEnabled == null) return;
    final draft = _searchController.text.trim();
    if (aiSearchEnabled != null) {
      ref
          .read(searchSettingsProvider.notifier)
          .setAiSearchEnabled(aiSearchEnabled);
      // 单独切换语义搜索时复用当前结果，避免整页重新加载。
      if (!editing && newFilter == _filter && _currentQuery == draft) {
        setState(_rebuildDisplayPosts);
        if (_shouldTriggerAiSearch() && _aiPosts.isEmpty && !_isSearchingAi) {
          _triggerAiSearch(_filteredQuery);
        }
        return;
      }
    }
    setState(() => _filter = newFilter);
    // 选技巧后继续补全。条件已变时，删掉操作符也不能复用旧条件的结果。
    if (editing || (_filter.titleOnly && !SearchQuery(draft).hasKeyword)) {
      if (_currentQuery != null) _resetResults();
      if (!editing) _focusNode.requestFocus();
      return;
    }
    // 应用筛选是一次明确的提交，包括只用条件检索。
    if (draft != _currentQuery &&
        (draft.isNotEmpty || _filter.isNotEmpty) &&
        !isInternalUrlString(normalizeDirectSearchLink(draft))) {
      if (_currentQuery != null) _resetResults();
      _onSearch(_searchController.text);
      return;
    }
    _reloadForConditionChange();
  }

  Future<void> _openFilterPanel() async {
    final settings = ref.read(searchSettingsProvider);
    final draft = _searchController.value;
    final resume = _focusNode.hasFocus;
    _focusNode.unfocus();
    final result = await showAppBottomSheet<SearchFilterResult>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false, // 交给面板统一分配展开、内容滚动和下拉关闭。
      backgroundColor: FluxSwatches.transparent,
      builder: (context) => SearchFilterPanel(
        filter: _filter,
        aiSearchEnabled:
            _siteAiSearchAvailable &&
                settings.sortOrder == SearchSortOrder.relevance
            ? settings.aiSearchEnabled
            : null,
        hideInType: true,
      ),
    );
    if (!mounted || !widget.parentActive || !(_route?.isCurrent ?? true)) {
      return;
    }
    if (result == null) {
      if (resume) _focusNode.requestFocus();
      return;
    }
    final tip = result.tip;
    if (tip != null && _searchController.text != draft.text) return;
    _onFilterChanged(result);
    if (tip != null) {
      _searchController.value = SearchToken.insert(draft, tip);
      _focusNode.requestFocus();
    }
  }

  String get _filteredQuery =>
      SearchQuery(_currentQuery ?? '').withFilters(_filter.toQueryString());

  // 语义搜索从主帖取候选，无法保证标题匹配，也不能返回回复。
  bool get _supportsAi {
    final query = SearchQuery(_currentQuery ?? '');
    return query.hasKeyword &&
        !_filter.titleOnly &&
        !query.titleOnly &&
        !query.repliesOnly;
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
        _supportsAi &&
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
    final filtered = _filteredQuery;
    if (_currentQuery == null || filtered.isEmpty) return;

    final isLoadMore = _currentPage > 1;
    if (!isLoadMore) {
      _searchRequest?.cancel();
      // 新查询可以独立翻页，不等旧分页请求退出。
      _loadMoreCoordinator = LoadMoreCoordinator();
      _searchGeneration++;
    }
    final generation = _searchGeneration;
    final cancelToken = CancelToken();
    _searchRequest = cancelToken;

    setState(() {
      _hasError = false;
      _isLoadMoreFailed = false;
      if (!isLoadMore) {
        _isLoadingMore = false;
        _isSearching = true;
        _moreUsers = null;
        // 上一轮的 AI 搜索作废；这一轮要搜下面会重新置上
        _aiPosts = [];
        _isSearchingAi = false;
      }
    });

    if (!isLoadMore) {
      _resultsUnderBar.value = false;
      // 标记为正在搜索后再回顶，避免滚动监听误触发旧列表的分页。
      if (_scrollController.hasClients && _scrollController.offset != 0) {
        _scrollController.jumpTo(0);
      }
    }

    try {
      final service = ref.read(discourseServiceProvider);
      final sortOrder = ref.read(searchSettingsProvider).sortOrder;

      final searchQuery = sortOrder.value == null
          ? filtered
          : '$filtered order:${sortOrder.value}';

      if (!isLoadMore && _shouldTriggerAiSearch()) {
        _triggerAiSearch(filtered);
      }

      final result = await service.searchTopics(
        query: searchQuery,
        page: _currentPage,
        cancelToken: cancelToken,
      );
      if (!mounted || generation != _searchGeneration) return;
      _searchRequest = null;

      setState(() {
        if (!isLoadMore) {
          _standardPosts = result.posts;
          _allUsers = result.users;
          if (result.hasMoreUsers &&
              SearchQuery(_currentQuery!).userTerm.isNotEmpty) {
            _moreUsers = _MoreUsers.available;
          }
        } else {
          _standardPosts.addAll(result.posts);
        }
        _hasMorePosts =
            _currentPage < SearchResult.pageLimit &&
            result.hasMorePosts &&
            result.posts.isNotEmpty;
        _isLoadingMore = false;
        _isSearching = false;
        _rebuildDisplayPosts();
      });
      // 大屏或屏蔽部分作者后，列表可能不足一屏，无法靠滚动触发翻页。
      if (_hasMorePosts) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || generation != _searchGeneration) return;
          if (_scrollController.hasClients &&
              _scrollController.position.maxScrollExtent <= 0) {
            _onScroll();
          }
        });
      }
    } catch (e, s) {
      if (!mounted || generation != _searchGeneration) return;
      _searchRequest = null;
      setState(() {
        _isLoadingMore = false;
        if (isLoadMore) {
          // 加载更多失败：回退页码，显示重试
          _currentPage--;
          _isLoadMoreFailed = true;
        } else {
          // 首次搜索或条件刷新失败，丢弃同轮尚未返回的语义结果。
          _searchGeneration++;
          _isSearching = false;
          _isSearchingAi = false;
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

  /// 话题翻页不会继续返回用户，按用户检索的上限单独补查一次。
  Future<void> _loadMoreUsers() async {
    if (_moreUsers == null || _moreUsers == _MoreUsers.loading) return;
    final generation = _searchGeneration;
    final term = SearchQuery(_currentQuery!).userTerm;
    setState(() => _moreUsers = _MoreUsers.loading);
    try {
      final result = await ref
          .read(discourseServiceProvider)
          .searchUsers(
            term: term,
            includeGroups: false,
            throwOnError: true,
            limit: 50,
          );
      if (!mounted || generation != _searchGeneration) return;
      final seen = _allUsers.map((u) => u.username.toLowerCase()).toSet();
      setState(() {
        _allUsers = [
          ..._allUsers,
          for (final user in result.users)
            if (user.username.isNotEmpty &&
                seen.add(user.username.toLowerCase()))
              SearchUser(
                id: user.id ?? 0,
                username: user.username,
                name: user.name,
                avatarTemplate: user.avatarTemplate ?? '',
              ),
        ];
        _moreUsers = null;
      });
    } catch (_) {
      if (!mounted || generation != _searchGeneration) return;
      setState(() => _moreUsers = _MoreUsers.failed);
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
    _focusNode.requestFocus();
  }

  void _resetResults() {
    _detachInitialSearchAnimationListener();
    _searchRequest?.cancel();
    _searchRequest = null;
    _searchGeneration++;
    final currentRecent = ref.read(recentSearchesProvider);
    setState(() {
      _currentQuery = null;
      _resultsUnderBar.value = false;
      _standardPosts = [];
      _allPosts = [];
      _aiPosts = [];
      _allUsers = [];
      _isSearching = false;
      _isLoadingMore = false;
      _isSearchingAi = false;
      _hasMorePosts = false;
      _moreUsers = null;
      _hasError = false;
      _isLoadMoreFailed = false;
      _currentPage = 1;
      _animateRecentSearchesReveal = !currentRecent.hasLoaded;
    });
    if (!currentRecent.hasLoaded) _refreshRecentSearches();
  }

  void _removeFilter(SearchFilter updated) {
    setState(() => _filter = updated);
    _reloadForConditionChange();
  }

  void _removeTag(String tag) {
    _removeFilter(
      _filter.copyWith(tags: _filter.tags.where((t) => t != tag).toList()),
    );
  }

  void _clearAllFilters() {
    _removeFilter(_filter.clear());
  }

  void _openTopicResult(SearchPost searchPost) {
    final topic = searchPost.topic;
    if (topic == null) return;
    _focusNode.unfocus();
    _openTopic(topic.id, topic.title, searchPost.postNumber);
  }

  void _openViewedTopic(Topic topic) {
    _focusNode.unfocus();
    _openTopic(
      topic.id,
      topic.title,
      ref.read(preferencesProvider).defaultNestedView
          ? null
          : topic.lastReadPostNumber,
    );
  }

  void _openTopic(int id, String title, int? postNumber) {
    if (widget.embeddedMaster || SearchPage.canShowParallelFor(context)) {
      ref
          .read(_stackProvider.notifier)
          .select(
            topicId: id,
            initialTitle: title,
            scrollToPostNumber: postNumber,
          );
      return;
    }
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) =>
            TopicDetailPage(topicId: id, scrollToPostNumber: postNumber),
      ),
    );
  }

  void _openUserResult(SearchUser user) {
    _focusNode.unfocus();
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
        if (next != null && next != previous && _currentQuery == null) {
          _animateRecentSearchesReveal = !ref
              .read(recentSearchesProvider)
              .hasLoaded;
          _refreshRecentSearches();
        }
      },
    );
    final theme = FluxTheme.of(context);
    final selected = ref.watch(_stackProvider);
    final canShowParallel =
        widget.embeddedMaster || SearchPage.canShowParallelFor(context);

    final results = _currentQuery == null ? null : _visibleResults();
    final master = _buildSearchScaffold(theme, results);
    if (widget.embeddedMaster) return master;
    if (!canShowParallel) return master;

    // 空结果、被屏蔽的内容和没有对应话题的帖子都不能打开右栏。
    final canOpen =
        results != null &&
        (results.users.isNotEmpty ||
            results.posts.any((post) => post.topic != null));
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
      emptyDetail: canOpen
          ? ValueListenableBuilder<TextEditingValue>(
              valueListenable: _searchController,
              child: MasterDetailEmptyState(
                icon: AppIcons.preview,
                message: context.l10n.search_selectResultHint,
              ),
              builder: (_, value, child) => value.text.trim() == _currentQuery
                  ? child!
                  : const SizedBox.shrink(),
            )
          : const SizedBox.shrink(),
    );
  }

  Key _cellKey(PaneEntry entry) => ValueKey(
    'search_cell_${entry.kind}_'
    '${entry.instanceId ?? entry.username ?? entry.topicId}',
  );

  bool get _canClose =>
      widget.onClose != null || (_route?.impliesAppBarDismissal ?? false);

  Widget _searchClose(SearchCapsuleRoute? route) {
    final close = FluxIconButton(
      icon: AppIcon(AppIcons.close),
      label: context.l10n.common_close,
      onPressed: _closeSearch,
    );
    if (route == null) return close;
    // 完整入口先占满整行。关闭键连同底板一起跟着输入框尾缘移动，
    // 收回和手势反向时也给框内的清空按钮留出同样的间距。
    final travel = FluxTheme.of(context).density.minTarget + FluxSpacing.small;
    final dx = Directionality.of(context) == TextDirection.rtl
        ? -travel
        : travel;
    return AnimatedBuilder(
      animation: route.progress,
      child: FluxBarActionGroup(child: close),
      builder: (_, child) => Transform.translate(
        offset: Offset(dx * (1 - route.progress.value), 0),
        child: Transform.scale(
          scale: .72 + .28 * route.back.value,
          child: child,
        ),
      ),
    );
  }

  Widget _buildSearchScaffold(FluxThemeData theme, _VisibleResults? visible) {
    final route = _capsuleRoute;
    final mobile = FluxAdaptive.isPortraitPhone(context);
    final movingClose = mobile && route != null && _canClose;
    final results =
        mobile &&
        _currentQuery != null &&
        (_allPosts.isNotEmpty || _allUsers.isNotEmpty);
    final material =
        FluxBarTheme.of(context).backgroundMode ?? FluxBarBackground.blur;
    final behind = results && material.showsContentBehind(context);
    final field = SearchCapsuleEditor(
      key: route?.origin.editorKey,
      origin: route?.origin.capsule,
      controller: _searchController,
      focusNode: _focusNode,
      onSubmitted: _submitFromKeyboard,
      onClear: _clearSearch,
      progress: route?.progress ?? kAlwaysCompleteAnimation,
    );
    return FluxScaffold(
      backgroundColor: route != null ? FluxSwatches.transparent : null,
      resizeToAvoidBottomInset: false,
      extendBodyBehindAppBar: behind,
      appBar: FluxPageBar(
        mode: FluxPageBarMode.search,
        scrolledUnder: _resultsUnderBar,
        backgroundMode: results
            ? material
            : route == null
            ? FluxBarBackground.solid
            : null,
        backgroundColor: route != null && !results
            ? FluxSwatches.transparent
            : null,
        clipBehavior: route != null ? Clip.none : Clip.hardEdge,
        automaticallyImplyLeading: false,
        toolbarHeight: SearchCapsule.editRowHeight,
        leading: !mobile && _canClose
            ? AppBackButton(onPressed: _closeSearch)
            : null,
        leadingOpacity: mobile ? null : route?.back,
        groupActions: !movingClose,
        toolbarBuilder: movingClose
            ? (_, bar) => Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: SearchCapsule.inset,
                ),
                child: bar,
              )
            : null,
        actions: [if (mobile && _canClose) _searchClose(route)],
        actionsOpacity: mobile ? route?.back : null,
        title: route == null
            ? ValueListenableBuilder<TextEditingValue>(
                valueListenable: _searchController,
                child: field,
                builder: (context, value, child) => SizedBox(
                  height: SearchCapsule.editHeight,
                  child: SearchCapsule(
                    hintOpacity: value.text.isEmpty ? 1 : 0,
                    editProgress: 1,
                    editor: child,
                  ),
                ),
              )
            : SearchCapsuleField(
                origin: route.origin,
                safePadding: MediaQuery.paddingOf(context),
                progress: route.progress,
                closeAtEnd: mobile,
                controller: _searchController,
                child: field,
              ),
      ),
      body: _buildSearchBody(
        theme,
        visible == null
            ? _buildEmptyState()
            : _buildSearchResults(theme, visible, behind: behind),
      ),
    );
  }

  Widget _buildSearchBody(FluxThemeData theme, Widget body) {
    final route = _capsuleRoute;
    if (route == null) return body;
    // 胶囊下缘距最终位置的实际距离。折叠入口只有横向展开，列表不额外跳动。
    final travel =
        (route.origin.bounds.bottom -
                MediaQuery.paddingOf(context).top -
                (SearchCapsule.editRowHeight + SearchCapsule.editHeight) / 2)
            .clamp(0.0, SearchCapsule.rowHeight);
    final content = FadeTransition(
      opacity: route.results,
      child: AnimatedBuilder(
        animation: route.progress,
        builder: (_, child) => IgnorePointer(
          ignoring: route.progress.value < 0.7,
          child: Transform.translate(
            offset: Offset(0, travel * (1 - route.progress.value)),
            child: child,
          ),
        ),
        child: body,
      ),
    );
    // 自定义路由不会经过主题里的返回手势。仅在内容区接入，给输入框保留选词拖动。
    final ios = theme.platform == TargetPlatform.iOS;
    if (!ios && theme.platform != TargetPlatform.android) return content;
    final full = ref.watch(
      preferencesProvider.select((p) => p.fullscreenSwipeBack),
    );
    if (!ios && !full) return content;
    return FullscreenBackGestureDetector<void>(
      route: route,
      edgeOnly: !full,
      child: content,
    );
  }

  Widget _withSearchTools({Widget? leading, required Widget child}) {
    return SearchQueryAssistant(
      controller: _searchController,
      focusNode: _focusNode,
      currentQuery: _currentQuery,
      isDirectLink: _isDirectLink,
      historyItem: _buildRecentSearchItem,
      onOpenUser: _openUserResult,
      filterCount: _filter.activeFilterCount,
      titleOnly: _filter.titleOnly,
      leading: leading,
      onSearch: _onSearch,
      onFilter: _openFilterPanel,
      filters: _filter.isEmpty
          ? null
          : ActiveSearchFiltersBar(
              filter: _filter,
              compact: true,
              onClearCategory: () =>
                  _removeFilter(_filter.copyWith(clearCategory: true)),
              onRemoveTag: _removeTag,
              onClearStatus: () =>
                  _removeFilter(_filter.copyWith(clearStatus: true)),
              onClearTitleOnly: () =>
                  _removeFilter(_filter.copyWith(titleOnly: false)),
              onClearBookmarks: () =>
                  _removeFilter(_filter.copyWith(bookmarksOnly: false)),
              onClearDateRange: () =>
                  _removeFilter(_filter.copyWith(clearDateRange: true)),
              onClearAll: _clearAllFilters,
            ),
      child: child,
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

  Widget _buildEmptyState() {
    final recentState = ref.watch(recentSearchesProvider);
    if (!recentState.hasLoaded && !recentState.isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _currentQuery == null) {
          _refreshRecentSearches();
        }
      });
    }
    final username = ref.watch(
      currentUserProvider.select((value) => value.value?.username),
    );
    final history = ref.watch(recentlyViewedTopicsProvider);
    final viewed = BlockedUserFilter.visibleTopics(
      history,
      ref.watch(
        preferencesProvider.select((p) => p.normalizedBlockedUsernames),
      ),
    ).take(3).toList(growable: false);
    final longPress =
        viewed.isNotEmpty &&
        ref.watch(preferencesProvider.select((p) => p.longPressPreview));
    const listPadding = EdgeInsets.fromLTRB(12, 4, 12, 16);
    final hasRecent = recentState.items.isNotEmpty;
    // 历史记录尚未返回时沿用骨架，输入后的建议和筛选仍由搜索工具区负责。
    if (recentState.hasLoaded && !hasRecent && viewed.isEmpty) {
      return _withSearchTools(
        child: FluxEmptyState(
          icon: AppEmptyIcon(AppIcons.magnifier),
          title: context.l10n.search_emptyHint,
        ),
      );
    }
    return _withSearchTools(
      child: FluxLoadingSwitcher(
        identity: ('recent_searches', username),
        loading: recentState.isInitialLoading && viewed.isEmpty,
        delay: _recentSearchesSkeletonDelay,
        loadingBuilder: (_) => RecentSearchesSkeleton(padding: listPadding),
        child: _FadeInSection(
          key: const ValueKey('recent_searches_list'),
          animate: _animateRecentSearchesReveal && viewed.isEmpty,
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: listPadding,
            children: [
              if (hasRecent) ...[
                SearchSectionTitle(
                  context.l10n.search_recentSearches,
                  trailing: FluxTooltip(
                    message: context.l10n.search_clearHistory,
                    child: FluxButton(
                      variant: FluxButtonVariant.plain,
                      style: FluxButtonStyle.fixed(
                        foregroundColor: FluxTheme.of(context)
                            .colorScheme
                            .onSurfaceVariant,
                        textStyle: FluxTheme.of(context).textTheme.labelMedium
                            ?.copyWith(fontSize: 13),
                        minimumSize: const Size(44, 44),
                        padding: const EdgeInsets.symmetric(horizontal: 6),
                      ),
                      onPressed: recentState.isClearing
                          ? null
                          : _clearRecentSearches,
                      child: Text(context.l10n.search_clearRecent),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Wrap(
                    spacing: 8,
                    children: [
                      for (final query in recentState.items)
                        SearchChip(
                          label: query,
                          onTap: () => _runRecentSearch(query),
                          onLongPress: () =>
                              _editQuery(SearchQuery(query).withoutOrder),
                        ),
                    ],
                  ),
                ),
              ],
              if (viewed.isNotEmpty) ...[
                if (hasRecent) const SizedBox(height: 16),
                SearchSectionTitle(context.l10n.search_recentlyViewed),
              ],
              for (final topic in viewed)
                SearchListRow(
                  key: ValueKey('search_recent_topic_${topic.id}'),
                  title: EmojiText(
                    topic.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  onTap: () => _openViewedTopic(topic),
                  onPreview: longPress
                      ? () => TopicPreviewDialog.show(
                          context,
                          topic: topic,
                          onOpen: () => _openViewedTopic(topic),
                        )
                      : null,
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _editQuery(String query) {
    _searchController.value = TextEditingValue(
      text: query,
      selection: TextSelection.collapsed(offset: query.length),
    );
    _focusNode.requestFocus();
  }

  void _runRecentSearch(String query) {
    _searchController.text = query;
    _onSearch(query);
  }

  Widget _buildRecentSearchItem(String query) {
    final draft = _searchController.text.trim();
    final match = RegExp(
      RegExp.escape(draft),
      caseSensitive: false,
    ).firstMatch(query);
    return SearchListRow(
      leading: AppIcon(
        AppIcons.history,
        size: 20,
        color: FluxTheme.of(context).colorScheme.onSurfaceVariant,
        semanticLabel: context.l10n.search_recentSearches,
      ),
      title: match == null
          ? Text(query)
          : Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: query.substring(0, match.start)),
                  TextSpan(
                    text: match[0],
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  TextSpan(text: query.substring(match.end)),
                ],
              ),
            ),
      onTap: () => _runRecentSearch(query),
      trailing: FluxIconButton(
        label: context.l10n.common_edit,
        icon: AppIcon(AppIcons.useSearchTerm, size: 18),
        onPressed: () => _editQuery(SearchQuery(query).withoutOrder),
      ),
    );
  }

  _VisibleResults _visibleResults() {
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

    return (posts: posts, users: users);
  }

  Widget _buildSearchResults(
    FluxThemeData theme,
    _VisibleResults visible, {
    required bool behind,
  }) {
    final keyboardInset = FluxAdaptive.isPortraitPhone(context)
        ? 0.0
        : MediaQuery.viewInsetsOf(context).bottom;
    final loading = _isSearching && _allPosts.isEmpty && _allUsers.isEmpty;
    final (:posts, :users) = visible;
    final settings = ref.watch(searchSettingsProvider);
    final tools = LayoutBuilder(
      builder: (context, constraints) {
        // 排序优先。给四字排序项、下拉箭头和结果数留够空间后再显示计数。
        final showCount =
            !loading &&
            posts.isNotEmpty &&
            constraints.maxWidth >= MediaQuery.textScalerOf(context).scale(160);
        return Row(
          children: [
            Flexible(
              flex: 3,
              child: FluxDropdown<SearchSortOrder>(
                tooltip: context.l10n.search_sortLabel,
                value: settings.sortOrder,
                compact: true,
                items: SearchSortOrder.values
                    .map(
                      (order) => FluxDropdownItem(
                        value: order,
                        label: order.label(context.l10n),
                      ),
                    )
                    .toList(),
                onChanged: _onSortChanged,
              ),
            ),
            if (showCount)
              Flexible(
                flex: 2,
                child: Text(
                  context.l10n.search_resultCount(
                    posts.length,
                    _hasMorePosts ? '+' : '',
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.outline,
                  ),
                ),
              ),
          ],
        );
      },
    );

    if (_hasError && posts.isEmpty && users.isEmpty) {
      return _withSearchTools(
        leading: tools,
        child: Padding(
          padding: EdgeInsets.only(bottom: keyboardInset),
          child: ErrorView(
            error: _searchError ?? Exception(context.l10n.search_error),
            stackTrace: _searchErrorStack,
            onRetry: _performSearch,
          ),
        ),
      );
    }

    final showUsers = users.isNotEmpty || _moreUsers != null;
    if (posts.isEmpty && !showUsers && !_hasMorePosts && !loading) {
      return _withSearchTools(
        leading: tools,
        child: Padding(
          padding: EdgeInsets.only(bottom: keyboardInset),
          child: SearchNoResults(
            query: _currentQuery ?? '',
            onClearFilters: _filter.isNotEmpty ? _clearAllFilters : null,
            waitingForAi: _isSearchingAi && _shouldTriggerAiSearch(),
          ),
        ),
      );
    }

    final top = behind
        ? MediaQuery.paddingOf(context).top + SearchCapsule.editRowHeight
        : 0.0;
    final listPadding = EdgeInsets.fromLTRB(
      TopicCardAppearance.listInset,
      4 + top,
      TopicCardAppearance.listInset,
      16 + keyboardInset,
    );
    final enableLongPress = ref.watch(
      preferencesProvider.select((p) => p.longPressPreview),
    );
    return _withSearchTools(
      leading: tools,
      child: loading
          ? SearchListSkeleton(padding: listPadding)
          : _FadeInSection(
              animate: true,
              child: SearchPostPrewarmScope(
                posts: posts,
                builder: (width) => ListView.builder(
                  key: ValueKey(_currentQuery),
                  controller: _scrollController,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  addAutomaticKeepAlives: false,
                  padding: listPadding,
                  itemCount:
                      posts.length +
                      (showUsers ? users.length + 1 : 0) +
                      1,
                  itemBuilder: (context, index) {
                    // 帖子结果（标准 + AI 混合）
                    if (index < posts.length) {
                      final searchPost = posts[index];
                      return SearchPostCard(
                        post: searchPost,
                        availableWidth: width,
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
                    if (showUsers && index == userStartIndex) {
                      final inset = TopicCardAppearance.of(
                        theme,
                      ).horizontalPadding;
                      return searchResultBody(
                        Padding(
                          padding: EdgeInsets.fromLTRB(inset, 16, inset, 8),
                          child: _buildUsersHeader(users.length),
                        ),
                        width: width,
                      );
                    }

                    // 用户结果
                    if (users.isNotEmpty && index > userStartIndex) {
                      final userIndex = index - userStartIndex - 1;
                      if (userIndex < users.length) {
                        final user = users[userIndex];
                        return searchResultBody(
                          FeedCardFrame(
                            inset: false,
                            first: userIndex == 0,
                            leadingWidth: _SearchUserCard.leadingWidth,
                            interactive: (face) => TopicCardInteractiveSurface(
                              borderRadius: context.shapes.borderRadius(
                                TopicCardAppearance.of(
                                  FluxTheme.of(context),
                                ).radius,
                              ),
                              onTap: () => _openUserResult(user),
                              child: face,
                            ),
                            child: _SearchUserCard(user: user),
                          ),
                          width: width,
                        );
                      }
                    }

                    if (_isSearching || !_hasMorePosts) {
                      return const SizedBox.shrink();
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
    );
  }

  Widget _buildUsersHeader(int count) {
    final theme = FluxTheme.of(context);
    return Row(
      children: [
        Text(
          context.l10n.search_users,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(width: 8),
        Text(
          '$count',
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.outline,
          ),
        ),
        if (_moreUsers case final action?)
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: action == _MoreUsers.loading ? null : _loadMoreUsers,
                child: switch (action) {
                  _MoreUsers.available => Text(context.l10n.search_moreUsers),
                  _MoreUsers.loading => const FluxSpinner(size: 16),
                  _MoreUsers.failed => Text(context.l10n.common_retry),
                },
              ),
            ),
          ),
      ],
    );
  }
}

/// 首次显现的轻柔淡入包装（不滞留旧骨架，尊重系统减弱动效偏好）
class _FadeInSection extends StatelessWidget {
  const _FadeInSection({super.key, required this.animate, required this.child});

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
  static const _avatarSize = 40.0;
  static const _avatarGap = 12.0;
  static const leadingWidth = _avatarSize + _avatarGap;

  final SearchUser user;

  const _SearchUserCard({required this.user});

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Row(
      children: [
        SmartAvatar(
          imageUrl: user.getAvatarUrl().isNotEmpty
              ? user.getAvatarUrl(size: 80)
              : null,
          radius: _avatarSize / 2,
          fallbackText: user.username,
          backgroundColor: theme.colorScheme.secondaryContainer,
        ),
        const SizedBox(width: _avatarGap),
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
        AppIcon(AppIcons.chevronRight, color: theme.colorScheme.outline),
      ],
    );
  }
}
