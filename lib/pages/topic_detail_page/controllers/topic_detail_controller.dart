import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:scroll_to_index/scroll_to_index.dart';
import 'package:positioned_sliver_list/positioned_sliver_list.dart';

import '../../../models/topic.dart';
import '../../../services/screen_track.dart';
import '../../../utils/scroll_jump.dart';
import 'topic_jump_history.dart';

/// 话题详情页滚动状态
class TopicScrollState {
  final bool showBackToTop;
  final bool showBottomBar;
  final bool hasInitialScrolled;
  final bool isPositioned;
  final int? jumpTargetPostNumber;
  final int? initialPostNumber;
  final int? viewportPostNumber;
  final int? keyboardSelectedPostNumber;

  const TopicScrollState({
    this.showBackToTop = false,
    // 底栏承载回复入口，进入话题即显示，下滑阅读时再收起
    this.showBottomBar = true,
    this.hasInitialScrolled = false,
    this.isPositioned = false,
    this.jumpTargetPostNumber,
    this.initialPostNumber,
    this.viewportPostNumber,
    this.keyboardSelectedPostNumber,
  });

  TopicScrollState copyWith({
    bool? showBackToTop,
    bool? showBottomBar,
    bool? hasInitialScrolled,
    bool? isPositioned,
    int? jumpTargetPostNumber,
    int? initialPostNumber,
    int? viewportPostNumber,
    int? keyboardSelectedPostNumber,
    bool clearJumpTarget = false,
    bool clearInitialPost = false,
    bool clearKeyboardSelected = false,
  }) {
    return TopicScrollState(
      showBackToTop: showBackToTop ?? this.showBackToTop,
      showBottomBar: showBottomBar ?? this.showBottomBar,
      hasInitialScrolled: hasInitialScrolled ?? this.hasInitialScrolled,
      isPositioned: isPositioned ?? this.isPositioned,
      jumpTargetPostNumber: clearJumpTarget
          ? null
          : (jumpTargetPostNumber ?? this.jumpTargetPostNumber),
      initialPostNumber: clearInitialPost
          ? null
          : (initialPostNumber ?? this.initialPostNumber),
      viewportPostNumber: viewportPostNumber ?? this.viewportPostNumber,
      keyboardSelectedPostNumber: clearKeyboardSelected
          ? null
          : (keyboardSelectedPostNumber ?? this.keyboardSelectedPostNumber),
    );
  }
}

typedef PostSegmentRange = ({int firstScrollIndex, int lastScrollIndex});

/// 一次远端选楼。按楼层号加载时，目标 ID 和流索引尚未知。
/// 即使两次选中同一楼，也只接收当前请求的结果。
class TopicProgressLoad {
  TopicProgressLoad({this.postId, this.streamIndex});

  final int? postId;
  final int? streamIndex;
  bool _awaitingLayout = false;
}

// 向上分页提示和话题标题各占一个稳定列表项。
const topicPostListLeadingItemCount = 2;

class _PostScrollRequest {
  _PostScrollRequest(
    this.postNumber,
    this.segmentIndex,
    this.scrollIndex,
    this.done, {
    this.confirmedStreamIndex,
    this.offset = 0,
  });

  final int postNumber;
  final int segmentIndex;
  final double offset;
  final int? confirmedStreamIndex;
  int? scrollIndex;
  Future<void> done;
}

/// 话题详情页控制器
/// 统一管理滚动状态、帖子高亮、可见性追踪
class TopicDetailController extends ChangeNotifier {
  // ============ 滚动相关 ============
  final AutoScrollController scrollController;
  final ListController postListController = ListController();
  int positionRevision = 0;
  final VoidCallback? onScrolled;
  final VoidCallback? onUserScroll;

  TopicScrollState _scrollState;
  double _accumulatedScrollDelta = 0;

  /// 底部栏显示状态
  final ValueNotifier<bool> showBottomBarNotifier = ValueNotifier<bool>(true);

  /// 已加载内容离顶超过阈值（回顶按钮显隐用）；与底栏显隐同理走独立
  /// ValueNotifier，翻转时只重建按钮定位包装
  final ValueNotifier<bool> showBackToTopNotifier = ValueNotifier<bool>(false);

  /// 定位完成状态
  final ValueNotifier<bool> isPositionedNotifier = ValueNotifier<bool>(false);

  // ============ 高亮相关 ============
  int? _highlightPostNumber;
  Timer? _highlightTimer;

  /// 高亮帖子号
  final ValueNotifier<int?> highlightNotifier = ValueNotifier<int?>(null);

  /// 当前快捷键锚点对应的帖子号（键盘选中优先，否则回退到当前视口帖子）
  final ValueNotifier<int?> selectedPostNumberNotifier = ValueNotifier<int?>(
    null,
  );

  /// 待高亮的帖子号（等待列表可见后触发）
  int? pendingHighlightPostNumber;

  /// 是否跳过下一次跳转高亮
  bool skipNextJumpHighlight = false;

  // ============ 可见性相关 ============
  final ScreenTrack screenTrack;

  final Set<int> _visiblePostNumbers = {};
  final Set<int> _readPostNumbers = {};
  int _currentVisibleStreamIndex = 1;
  Map<int, int> _postIndexToScrollIndex = const {};
  Map<int, int> _postNumberToScrollIndex = const {};
  Map<int, int> _scrollIndexToPostNumber = const {};
  Map<int, PostSegmentRange> _postSegmentRanges = const {};
  _PostScrollRequest? _pendingPostScroll;
  Completer<bool>? _positioningComplete;
  Map<int, int> _postIds = const {};

  Future<bool> get positioningComplete => isPositioned
      ? Future.value(true)
      : (_positioningComplete?.future ?? Future.value(false));

  TopicReadingPosition? captureReadingPosition() {
    final anchor = postListController.anchor;
    if (anchor == null) return null;
    var index = anchor.index;
    var offset = -anchor.offsetInItem;
    // 话题标题和分页提示也可能位于视口顶部，按首帖的相对位置保存。
    while (index < topicPostListLeadingItemCount) {
      offset += postListController.extentForIndex(index).$1;
      index++;
    }
    final scrollIndex = index - topicPostListLeadingItemCount;
    final postNumber = _scrollIndexToPostNumber[scrollIndex];
    final first = _postNumberToScrollIndex[postNumber];
    if (postNumber == null || first == null) return null;
    return TopicReadingPosition(
      postNumber: postNumber,
      postId: _postIds[postNumber],
      segmentIndex: scrollIndex - first,
      offset: offset,
    );
  }

  Future<bool> restoreReadingPosition(TopicReadingPosition position) async {
    final first = _postNumberToScrollIndex[position.postNumber];
    final range = _postSegmentRanges[position.postNumber];
    if (!postListController.isAttached || first == null || range == null) {
      return false;
    }
    final requested = first + position.segmentIndex;
    final valid =
        requested >= range.firstScrollIndex &&
        requested <= range.lastScrollIndex;
    return _jumpToMappedPost(
      position.postNumber,
      valid ? position.segmentIndex : 0,
      valid ? requested : first,
      offset: valid ? position.offset : 0,
    );
  }

  /// stream 索引
  final ValueNotifier<int> streamIndexNotifier = ValueNotifier<int>(1);

  /// 底栏专用，从 0 到总楼数，包含当前楼层内已经滚过的部分。
  final ValueNotifier<double> readingPositionNotifier = ValueNotifier(0.0);
  final progressLoad = ValueNotifier<TopicProgressLoad?>(null);
  double? _viewportReadingPosition;

  /// 视口当前帖号(eyeline 上报)的细粒度通知 —— TOC 显隐门控等用;
  /// 独立 ValueNotifier 是因为滚动期它高频变化,不能走 ChangeNotifier
  /// 的 notifyListeners(会整树 rebuild)。
  final ValueNotifier<int?> viewportPostNumberNotifier = ValueNotifier<int?>(
    null,
  );

  Timer? _screenTrackThrottleTimer;
  bool _trackEnabled;

  TopicDetailController({
    required this.scrollController,
    required this.screenTrack,
    required bool trackEnabled,
    this.onScrolled,
    this.onUserScroll,
    int? initialPostNumber,
  }) : _trackEnabled = trackEnabled,
       _scrollState = TopicScrollState(jumpTargetPostNumber: initialPostNumber);

  // ============ 滚动状态 Getters ============

  TopicScrollState get scrollState => _scrollState;
  bool get showBackToTop => _scrollState.showBackToTop;
  bool get showBottomBar => _scrollState.showBottomBar;
  bool get hasInitialScrolled => _scrollState.hasInitialScrolled;
  bool get isPositioned => _scrollState.isPositioned;
  bool get hasPendingPostScroll => _pendingPostScroll != null;
  int? get jumpTargetPostNumber => _scrollState.jumpTargetPostNumber;
  int? get initialPostNumber => _scrollState.initialPostNumber;
  int? get viewportPostNumber => _scrollState.viewportPostNumber;
  int? get keyboardSelectedPostNumber =>
      _scrollState.keyboardSelectedPostNumber;
  int? get effectivePostNumberForActions =>
      keyboardSelectedPostNumber ?? viewportPostNumber;

  // ============ 高亮状态 Getters ============

  int? get highlightPostNumber => _highlightPostNumber;

  // ============ 可见性状态 Getters ============

  Set<int> get visiblePostNumbers => Set.unmodifiable(_visiblePostNumbers);
  Set<int> get readPostNumbers => Set.unmodifiable(_readPostNumbers);
  int get currentVisibleStreamIndex => _currentVisibleStreamIndex;
  int get displayedPostCount => _postNumberToScrollIndex.length;

  int scrollIndexForPostIndex(int postIndex) {
    return _postIndexToScrollIndex[postIndex] ?? postIndex;
  }

  int? postNumberForScrollIndex(int scrollIndex) {
    return _scrollIndexToPostNumber[scrollIndex];
  }

  PostSegmentRange? segmentRangeForPost(int postNumber) {
    return _postSegmentRanges[postNumber];
  }

  bool get trackEnabled => _trackEnabled;
  set trackEnabled(bool value) {
    if (_trackEnabled != value) {
      _trackEnabled = value;
      if (!_trackEnabled) {
        screenTrack.stop();
      }
    }
  }

  int? get topVisiblePostNumber {
    if (_visiblePostNumbers.isEmpty) return null;
    return _visiblePostNumbers.reduce((a, b) => a < b ? a : b);
  }

  int? get bottomVisiblePostNumber {
    if (_visiblePostNumbers.isEmpty) return null;
    return _visiblePostNumbers.reduce((a, b) => a > b ? a : b);
  }

  // ============ 滚动方法 ============

  void _updateScrollState(TopicScrollState newState) {
    if (_scrollState != newState) {
      if (_scrollState.showBottomBar != newState.showBottomBar) {
        showBottomBarNotifier.value = newState.showBottomBar;
      }
      if (_scrollState.showBackToTop != newState.showBackToTop) {
        showBackToTopNotifier.value = newState.showBackToTop;
      }
      if (_scrollState.isPositioned != newState.isPositioned) {
        isPositionedNotifier.value = newState.isPositioned;
      }
      _scrollState = newState;
      notifyListeners();
    }
  }

  /// 处理滚动事件
  void handleScroll() {
    onScrolled?.call();

    // 使用列表提供的实际边界计算离顶距离。
    final shouldShowBackToTop =
        scrollController.hasClients &&
        scrollController.position.pixels -
                scrollController.position.minScrollExtent >
            300;
    if (shouldShowBackToTop != _scrollState.showBackToTop) {
      _updateScrollState(
        _scrollState.copyWith(showBackToTop: shouldShowBackToTop),
      );
    }

    // 滚动时触发进度更新（位置刷新在节流回调内执行）
    _throttledUpdateScreenTrack();
  }

  /// 处理滚动通知，精确检测用户主动滚动
  bool handleScrollNotification(ScrollNotification notification) {
    if (notification.depth != 0) {
      return false;
    }

    if (notification is ScrollStartNotification &&
        notification.dragDetails != null) {
      _handleUserScroll();
    }
    if (notification is ScrollUpdateNotification &&
        notification.dragDetails != null) {
      _handleUserScroll();
      _handleBottomBarScrollDelta(notification.scrollDelta ?? 0);
    }

    if (notification is ScrollEndNotification) {
      _accumulatedScrollDelta = 0;
    }

    return false;
  }

  /// 处理桌面端鼠标滚轮/触控板滚动，避免依赖 dragDetails。
  void handlePointerScroll(double delta) {
    if (delta != 0) _handleUserScroll();
    _handleBottomBarScrollDelta(delta);
  }

  void _handleUserScroll() {
    if (hasPendingPostScroll) {
      _cancelPostScroll();
      // 用户接管后，调用方不能把取消误作映射未就绪而重新定位。
      selectKeyboardPostNumber(null);
    }
    onUserScroll?.call();
  }

  /// 主动跳转记录了返回锚点时展开底栏，让用户知道已记住来源；后续下滑会照常自动收起。
  void revealBottomBar() {
    _accumulatedScrollDelta = 0;
    if (!_scrollState.showBottomBar) {
      _scrollState = _scrollState.copyWith(showBottomBar: true);
      showBottomBarNotifier.value = true;
    }
  }

  /// 底栏是否随滚动自动隐藏（偏好开关）；关闭时立即恢复显示并常驻
  bool _autoHideBottomBar = true;
  set autoHideBottomBar(bool value) {
    if (_autoHideBottomBar == value) return;
    _autoHideBottomBar = value;
    _accumulatedScrollDelta = 0;
    if (!value && !_scrollState.showBottomBar) {
      _scrollState = _scrollState.copyWith(showBottomBar: true);
      showBottomBarNotifier.value = true;
    }
  }

  /// 快捷回复展开期间底栏必须常驻：滚动帖子不能把输入框收走
  bool _holdBottomBar = false;
  set holdBottomBar(bool value) {
    if (_holdBottomBar == value) return;
    _holdBottomBar = value;
    _accumulatedScrollDelta = 0;
    if (value && !_scrollState.showBottomBar) {
      _scrollState = _scrollState.copyWith(showBottomBar: true);
      showBottomBarNotifier.value = true;
    }
  }

  void _handleBottomBarScrollDelta(double delta) {
    if (delta == 0 || !_autoHideBottomBar || _holdBottomBar) return;

    if ((_accumulatedScrollDelta > 0 && delta < 0) ||
        (_accumulatedScrollDelta < 0 && delta > 0)) {
      _accumulatedScrollDelta = delta;
    } else {
      _accumulatedScrollDelta += delta;
    }

    const threshold = 50.0;
    if (_accumulatedScrollDelta < -threshold && !_scrollState.showBottomBar) {
      _scrollState = _scrollState.copyWith(showBottomBar: true);
      showBottomBarNotifier.value = true;
      _accumulatedScrollDelta = 0;
    } else if (_accumulatedScrollDelta > threshold &&
        _scrollState.showBottomBar) {
      _scrollState = _scrollState.copyWith(showBottomBar: false);
      showBottomBarNotifier.value = false;
      _accumulatedScrollDelta = 0;
    }
  }

  /// 找到初始定位楼层在当前加载窗口中的位置。
  int findInitialPostIndex(List<Post> posts) {
    final number = _scrollState.initialPostNumber;
    return number == null ? 0 : (postIndexAtOrAfter(posts, number) ?? 0);
  }

  /// 按票排序的回复可能不按楼号递增。目标已删除时才取其后的楼层。
  static int? postIndexAtOrAfter(List<Post> posts, int number) {
    final exact = posts.indexWhere((post) => post.postNumber == number);
    if (exact >= 0) return exact;
    final next = posts.indexWhere((post) => post.postNumber > number);
    return next >= 0 ? next : null;
  }

  /// 按楼层号定位到已显示数据中的帖子，允许目标尚未物化。
  /// 到达目标或自然边界时返回 true；目标不可用或定位中断时返回 false。
  Future<bool> scrollToPost(
    int postNumber,
    List<Post> posts, {
    int? confirmedStreamIndex,
  }) async {
    cancelProgressLoad();
    final postIndex = posts.indexWhere((p) => p.postNumber == postNumber);
    if (postIndex == -1) return false;

    final scrollIndex =
        _postNumberToScrollIndex[postNumber] ??
        scrollIndexForPostIndex(postIndex);
    if (postListController.isAttached) {
      if (!_postNumberToScrollIndex.containsKey(postNumber)) return false;
      return _jumpToMappedPost(
        postNumber,
        0,
        scrollIndex,
        confirmedStreamIndex: confirmedStreamIndex,
      );
    }
    await scrollController.jumpToRenderedScrollIndex(scrollIndex);
    return scrollController.isIndexStateInLayoutRange(scrollIndex);
  }

  /// 滚动到长帖的指定 chunk 段（TOC 标题跳转用）。
  ///
  /// [chunkIndex] 为 null 时等同 [scrollToPost]（短帖整帖一段）;
  /// 长帖分段序为 header + chunk×N + footer,目标段 = 帖首段 + 1 + chunk。
  Future<bool> scrollToPostChunk(
    int postNumber,
    int? chunkIndex,
    List<Post> posts,
  ) async {
    cancelProgressLoad();
    final postIndex = posts.indexWhere((p) => p.postNumber == postNumber);
    if (postIndex == -1) return false;

    var scrollIndex =
        _postNumberToScrollIndex[postNumber] ??
        scrollIndexForPostIndex(postIndex);
    if (chunkIndex != null) scrollIndex += 1 + chunkIndex;
    if (postListController.isAttached) {
      if (!_postNumberToScrollIndex.containsKey(postNumber)) return false;
      return _jumpToMappedPost(
        postNumber,
        chunkIndex == null ? 0 : 1 + chunkIndex,
        scrollIndex,
      );
    }
    await scrollController.jumpToRenderedScrollIndex(scrollIndex);
    return scrollController.isIndexStateInLayoutRange(scrollIndex);
  }

  Future<bool> _jumpToMappedPost(
    int postNumber,
    int segmentIndex,
    int scrollIndex, {
    int? confirmedStreamIndex,
    double offset = 0,
  }) async {
    final request = _PostScrollRequest(
      postNumber,
      segmentIndex,
      scrollIndex,
      postListController.jumpToIndex(
        scrollIndex + topicPostListLeadingItemCount,
        offset: offset,
      ),
      confirmedStreamIndex: confirmedStreamIndex,
      offset: offset,
    );
    _setPendingPostScroll(request);
    // 分页可能在下一次布局前改变索引。等待重映射后的最终定位完成。
    while (identical(_pendingPostScroll, request)) {
      final done = request.done;
      await done;
      if (!identical(_pendingPostScroll, request)) return false;
      if (identical(done, request.done)) {
        // 底层取消也会完成 Future，成功必须由实际落点确认。
        final index = request.scrollIndex;
        final reveal = index == null
            ? null
            : scrollController.topAlignOffsetForScrollIndex(index);
        var reached = false;
        if (reveal != null) {
          final position = scrollController.position;
          // 窗口末尾不足一屏时接受自然边界，不补空白或等待分页。
          final target = (reveal - request.offset).clamp(
            position.minScrollExtent,
            position.maxScrollExtent,
          );
          reached = (target - position.pixels).abs() <= 0.5;
        }
        _setPendingPostScroll(null);
        return reached;
      }
    }
    return false;
  }

  void _setPendingPostScroll(_PostScrollRequest? request) {
    final previousIndex = _pendingPostScroll?.confirmedStreamIndex;
    _pendingPostScroll = request;
    if (previousIndex != request?.confirmedStreamIndex) _syncReadingProgress();
  }

  void _cancelPostScroll({TopicProgressLoad? keepLoad}) {
    _positioningComplete?.complete(false);
    _positioningComplete = null;
    if (!identical(progressLoad.value, keepLoad)) cancelProgressLoad();
    _setPendingPostScroll(null);
    postListController.cancelPositioning();
  }

  /// 新跳转或视图切换后，旧定位不再继续驱动当前列表。
  void cancelPendingScroll() => _cancelPostScroll();

  /// 回到顶部
  Future<void> scrollToTop() async {
    if (!scrollController.hasClients) return;
    _cancelPostScroll();

    if (postListController.isAttached) {
      await postListController.scrollToIndex(
        0,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
      );
      return;
    }

    await scrollController.animateTo(
      scrollController.position.minScrollExtent,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOut,
    );
  }

  /// 检查是否需要加载更早的帖子
  bool shouldLoadPrevious(bool hasMoreBefore, bool isLoadingPrevious) {
    if (!scrollController.hasClients) return false;
    final position = scrollController.position;
    final isOverscrollingTop = position.pixels < position.minScrollExtent;
    return !isOverscrollingTop &&
        position.pixels <= position.minScrollExtent + 200 &&
        hasMoreBefore &&
        !isLoadingPrevious;
  }

  /// 检查是否需要加载更多
  bool shouldLoadMore(bool hasMoreAfter, bool isLoadingMore) {
    if (!scrollController.hasClients) return false;
    final position = scrollController.position;
    return position.pixels >= position.maxScrollExtent - 500 &&
        hasMoreAfter &&
        !isLoadingMore;
  }

  /// 准备跳转到帖子（重新加载数据）
  void prepareJumpToPost(int postNumber, {TopicProgressLoad? load}) {
    _cancelPostScroll(keepLoad: load);
    _positioningComplete = Completer<bool>();
    load?._awaitingLayout = true;
    _viewportReadingPosition = null;
    positionRevision++;
    _updateScrollState(
      TopicScrollState(
        showBackToTop: _scrollState.showBackToTop,
        showBottomBar: _scrollState.showBottomBar,
        hasInitialScrolled: false,
        isPositioned: false,
        jumpTargetPostNumber: postNumber,
        initialPostNumber: null,
        viewportPostNumber: _scrollState.viewportPostNumber,
        keyboardSelectedPostNumber: postNumber,
      ),
    );
  }

  /// 准备刷新
  void prepareRefresh(int anchorPostNumber, {bool skipHighlight = false}) {
    _cancelPostScroll();
    positionRevision++;
    _updateScrollState(
      TopicScrollState(
        showBackToTop: _scrollState.showBackToTop,
        showBottomBar: _scrollState.showBottomBar,
        hasInitialScrolled: false,
        isPositioned: _scrollState.isPositioned,
        jumpTargetPostNumber: anchorPostNumber,
        initialPostNumber: null,
        viewportPostNumber: _scrollState.viewportPostNumber,
        keyboardSelectedPostNumber: _scrollState.keyboardSelectedPostNumber,
      ),
    );
    if (skipHighlight) {
      skipNextJumpHighlight = true;
    }
  }

  /// 标记初始滚动完成
  void markInitialScrolled(int firstPostNumber) {
    if (_scrollState.initialPostNumber != null) {
      _updateScrollState(_scrollState.copyWith(hasInitialScrolled: true));
    } else {
      _updateScrollState(
        _scrollState.copyWith(
          hasInitialScrolled: true,
          initialPostNumber: firstPostNumber,
        ),
      );
    }
  }

  /// 标记定位完成
  void markPositioned() {
    if (!_scrollState.isPositioned) {
      _scrollState = _scrollState.copyWith(isPositioned: true);
      if (progressLoad.value?._awaitingLayout == true) {
        progressLoad.value = null;
      }
      _syncReadingProgress();
      isPositionedNotifier.value = true;
    }
    _positioningComplete?.complete(true);
    _positioningComplete = null;
  }

  /// 清除跳转目标
  void clearJumpTarget() {
    _updateScrollState(_scrollState.copyWith(clearJumpTarget: true));
  }

  void updateScrollIndexMapping(Map<int, int> mapping, List<Post> posts) {
    _postIds = {for (final post in posts) post.postNumber: post.id};
    _postIndexToScrollIndex = Map.unmodifiable(mapping);
    _postNumberToScrollIndex = {
      for (final entry in mapping.entries)
        posts[entry.key].postNumber: entry.value,
    };
    final request = _pendingPostScroll;
    if (request == null) return;
    final postIndex = _postNumberToScrollIndex[request.postNumber];
    if (postIndex == null) {
      // 映射在列表构建中更新。先停止定位，待请求完成后再通知底栏。
      request.scrollIndex = null;
      postListController.cancelPositioning();
      return;
    }
    final scrollIndex = postIndex + request.segmentIndex;
    if (scrollIndex != request.scrollIndex) {
      request.scrollIndex = scrollIndex;
      request.done = postListController.jumpToIndex(
        scrollIndex + topicPostListLeadingItemCount,
        offset: request.offset,
      );
    }
  }

  /// 当前列表尚未应用目标帖子时，发起一次新的首帧定位。
  void jumpToPostLocally(int postNumber) {
    _cancelPostScroll();
    _positioningComplete = Completer<bool>();
    _viewportReadingPosition = null;
    positionRevision++;
    // 重置可见性数据
    resetVisibility();

    _updateScrollState(
      _scrollState.copyWith(
        hasInitialScrolled: false,
        isPositioned: false,
        jumpTargetPostNumber: postNumber,
        initialPostNumber: postNumber,
        keyboardSelectedPostNumber: postNumber,
      ),
    );
  }

  // ============ 高亮方法 ============

  /// 触发高亮效果
  void triggerHighlight(int postNumber) {
    _highlightPostNumber = postNumber;
    highlightNotifier.value = postNumber;

    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      _highlightPostNumber = null;
      highlightNotifier.value = null;
    });
  }

  /// 清除高亮
  void clearHighlight() {
    _highlightTimer?.cancel();
    _highlightPostNumber = null;
    pendingHighlightPostNumber = null;
    highlightNotifier.value = null;
  }

  /// 消费待高亮帖子号并触发高亮
  void consumePendingHighlight() {
    if (pendingHighlightPostNumber != null) {
      final target = pendingHighlightPostNumber!;
      pendingHighlightPostNumber = null;
      skipNextJumpHighlight = false;
      triggerHighlight(target);
    }
  }

  // ============ 可见性方法 ============

  /// 更新可见帖子集合（由 SliverViewObserver 驱动）
  void updateVisiblePosts(Set<int> visiblePostNumbers) {
    if (setEquals(_visiblePostNumbers, visiblePostNumbers)) return;
    _visiblePostNumbers
      ..clear()
      ..addAll(visiblePostNumbers);
    _throttledUpdateScreenTrack();
  }

  void setReadPostNumbers(Set<int> readPostNumbers) {
    if (setEquals(_readPostNumbers, readPostNumbers)) return;
    _readPostNumbers
      ..clear()
      ..addAll(readPostNumbers);
    _throttledUpdateScreenTrack();
  }

  void _throttledUpdateScreenTrack() {
    if (_screenTrackThrottleTimer?.isActive ?? false) return;
    _screenTrackThrottleTimer = Timer(const Duration(milliseconds: 16), () {
      if (_trackEnabled) {
        final readOnscreen = _visiblePostNumbers.intersection(_readPostNumbers);
        screenTrack.setOnscreen(
          _visiblePostNumbers,
          readOnscreen: readOnscreen,
        );
      }
    });
  }

  /// 更新当前视口帖子（由 eyeline 可见性变化驱动）
  void updateViewportPostNumber(int postNumber) {
    if (_scrollState.viewportPostNumber != postNumber) {
      _scrollState = _scrollState.copyWith(viewportPostNumber: postNumber);
      viewportPostNumberNotifier.value = postNumber;
    }
  }

  /// 更新键盘当前选中的帖子（J/K 导航锚点）
  void selectKeyboardPostNumber(int? postNumber) {
    if (_scrollState.keyboardSelectedPostNumber == postNumber) {
      return;
    }

    _scrollState = postNumber == null
        ? _scrollState.copyWith(clearKeyboardSelected: true)
        : _scrollState.copyWith(keyboardSelectedPostNumber: postNumber);
  }

  /// 更新“键盘选中帖”的可视标识。
  ///
  /// 该标识只在 J/K 等键盘移动选择时显示，不跟随普通滚动或非快捷键跳转。
  void updateSelectedPostIndicator(int? postNumber) {
    if (selectedPostNumberNotifier.value == postNumber) return;
    selectedPostNumberNotifier.value = postNumber;
  }

  /// 更新 stream 索引
  void updateStreamIndex(int newIndex) {
    _currentVisibleStreamIndex = newIndex;
    _syncReadingProgress();
  }

  void updateReadingPosition(double floorsRead) {
    _viewportReadingPosition = floorsRead;
    _syncReadingProgress();
  }

  void _syncReadingProgress() {
    // 松手时先显示选中的楼层，等待请求和布局期间继续记录真实位置。
    final confirmed =
        progressLoad.value?.streamIndex ??
        _pendingPostScroll?.confirmedStreamIndex;
    streamIndexNotifier.value = confirmed ?? _currentVisibleStreamIndex;
    if (confirmed != null) {
      readingPositionNotifier.value = (confirmed - 1).toDouble();
    } else if (isPositioned) {
      readingPositionNotifier.value =
          _viewportReadingPosition ??
          (_currentVisibleStreamIndex - 1).toDouble();
    }
  }

  TopicProgressLoad beginProgressLoad({int? postId, int? streamIndex}) {
    final load = TopicProgressLoad(postId: postId, streamIndex: streamIndex);
    progressLoad.value = load;
    _syncReadingProgress();
    return load;
  }

  void cancelProgressLoad() {
    if (progressLoad.value == null) return;
    progressLoad.value = null;
    _syncReadingProgress();
  }

  /// 更新滚动索引到帖子号的映射（长帖子分段导航使用）
  void updateScrollIndexToPostNumber(Map<int, int> mapping) {
    _scrollIndexToPostNumber = mapping;
  }

  /// 更新帖子对应的 segment 范围（长帖子分段导航使用）
  void updatePostSegmentRanges(Map<int, PostSegmentRange> ranges) {
    _postSegmentRanges = ranges;
  }

  /// 获取刷新时的锚点帖子号
  int getRefreshAnchorPostNumber(int? fallbackPostNumber) {
    if (_visiblePostNumbers.isNotEmpty) {
      return _visiblePostNumbers.reduce((a, b) => a < b ? a : b);
    }
    return viewportPostNumber ?? fallbackPostNumber ?? 1;
  }

  /// 重置可见性数据
  void resetVisibility() {
    _visiblePostNumbers.clear();
    _screenTrackThrottleTimer?.cancel();
  }

  @override
  void dispose() {
    _cancelPostScroll();
    // 滚动相关
    showBottomBarNotifier.dispose();
    showBackToTopNotifier.dispose();
    isPositionedNotifier.dispose();
    postListController.dispose();
    scrollController.dispose();

    // 高亮相关
    _highlightTimer?.cancel();
    highlightNotifier.dispose();
    selectedPostNumberNotifier.dispose();

    // 可见性相关
    _screenTrackThrottleTimer?.cancel();
    streamIndexNotifier.dispose();
    readingPositionNotifier.dispose();
    progressLoad.dispose();
    viewportPostNumberNotifier.dispose();

    super.dispose();
  }
}
