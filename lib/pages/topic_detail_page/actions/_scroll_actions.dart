part of '../topic_detail_page.dart';

// ignore_for_file: invalid_use_of_protected_member

/// 滚动和导航相关方法
extension _ScrollActions on _TopicDetailPageState {
  void _onScroll() {
    if (_isRefreshing) return;

    _scheduleCheckTitleVisibility();
    _controller.handleScroll();
    _handleScrollDeltaForJumpHistory();
    // TOC scroll-spy(内部节流;无目录时零开销)
    _tocController.scheduleSpyUpdate();
    if (_isNestedView || _controller.progressLoad.value != null) return;

    final params = _params;
    final detailAsync = ref.read(topicDetailProvider(params));

    if (detailAsync.isLoading) return;

    // 数据通知与列表重建之间可能隔一帧，先等待该批数据完成布局，
    // 再用新的视口边界判断是否需要下一页。
    final detail = detailAsync.value;
    if (detail != null &&
        _controller.displayedPostCount !=
            _filteredDetail(detail).postStream.posts.length) {
      return;
    }

    final notifier = ref.read(topicDetailProvider(params).notifier);

    if (_controller.shouldLoadPrevious(
      notifier.hasMoreBefore,
      notifier.isLoadingPrevious,
    )) {
      notifier.loadPrevious();
    }

    if (_controller.shouldLoadMore(
      notifier.hasMoreAfter,
      notifier.isLoadingMore,
    )) {
      notifier.loadMore();
    }
  }

  void _updateStreamIndexForPostNumber(int postNumber) {
    // 初始定位完成前，eyeline 上报的可能是定位途中经过的楼层，
    // 会让进度条数字从低楼层爬升、污染视口位置记录。
    // 暂存最后一次上报（TopicPostList 有去重，定位后同楼层不会重发），
    // 待定位完成由 _markInitialPositionDone 收尾处回放；定位期间的展示值
    // 由 _primeStreamIndexForInitialTarget 预置为目标楼层。
    if (!_controller.isPositioned) {
      _suppressedEyelinePostNumber = postNumber;
      return;
    }
    _suppressedEyelinePostNumber = null;

    // 记录当前浏览位置，用于布局切换时恢复
    _controller.updateViewportPostNumber(postNumber);
    _observeReadingForJumpHistory();
    final positionNotifier = ref.read(
      detailScrollPositionProvider((
        topicId: widget.topicId,
        instanceId: _instanceId,
      )).notifier,
    );
    positionNotifier.state = postNumber;

    final params = _params;
    final detail = ref.read(topicDetailProvider(params)).value;
    if (detail == null) return;

    final posts = detail.postStream.posts;
    final stream = detail.postStream.stream;

    // 迟到上报(16ms 节流/postFrame 跨帧)撞上整流刷新换窗时,postNumber
    // 可能已不在当前窗口;回退 posts.first 会把进度甩到窗口首帖,直接丢弃
    final post = posts.where((p) => p.postNumber == postNumber).firstOrNull;
    if (post == null) return;

    final streamIndex = stream.indexOf(post.id);
    if (streamIndex != -1) {
      final newIndex = streamIndex + 1;
      _controller.updateStreamIndex(newIndex);
    }
  }

  /// 解析初始定位目标（优先级：跳转目标 > 未读分割线 > 视口恢复位置）
  ///
  /// 返回 null 表示无目标（停留在窗口首帖顶部）。
  /// 与旧实现一致：跳转目标与视口位置均缺失时不定位，即使存在分割线。
  /// 初始定位与 [_primeStreamIndexForInitialTarget] 共用本方法，保证
  /// 进度条预置楼层与实际落点永远一致。
  ({int index, bool shouldHighlight})? _resolveInitialTarget(
    List<Post> posts,
    int? dividerPostIndex,
  ) {
    final jumpTarget = _controller.jumpTargetPostNumber;
    final initialPostNumber = _resolvedViewportPostNumber;

    final gate = jumpTarget ?? initialPostNumber;
    if (gate == null || gate == 0) return null;

    if (jumpTarget == null &&
        dividerPostIndex != null &&
        dividerPostIndex < posts.length) {
      return (index: dividerPostIndex, shouldHighlight: true);
    }
    final index = TopicDetailController.postIndexAtOrAfter(posts, gate);
    if (index == null) return null;
    return (
      index: index,
      shouldHighlight: jumpTarget == null || !_controller.skipNextJumpHighlight,
    );
  }

  /// 初始定位前预置进度条楼层
  ///
  /// 目标楼层在数据到达时即可确定，不必等定位完成后由 eyeline 上报，
  /// 否则进度条会先显示低楼层再跳到目标楼层。
  void _primeStreamIndexForInitialTarget(
    TopicDetail detail,
    List<Post> posts,
    int? dividerPostIndex,
  ) {
    final target = _resolveInitialTarget(posts, dividerPostIndex);
    if (target == null) return;
    final targetPost = posts[target.index];
    final targetPostNumber = targetPost.postNumber;

    // 预置视口位置，避免定位期间读取到空值
    _controller.updateViewportPostNumber(targetPostNumber);
    // 本方法在 build 期间调用，provider 写入需推迟到帧后
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final positionNotifier = ref.read(
        detailScrollPositionProvider((
          topicId: widget.topicId,
          instanceId: _instanceId,
        )).notifier,
      );
      positionNotifier.state = targetPostNumber;
    });

    final streamIndex = detail.postStream.stream.indexOf(targetPost.id);
    if (streamIndex != -1) {
      _controller.updateStreamIndex(streamIndex + 1);
      _controller.readingPositionNotifier.value = streamIndex.toDouble();
    }
  }

  void _updateReadPostNumbers(Set<int> readPostNumbers) {
    if (setEquals(_lastReadPostNumbers, readPostNumbers)) return;
    _lastReadPostNumbers = readPostNumbers;
    _controller.setReadPostNumbers(readPostNumbers);
  }

  void _updateVisiblePosts(Set<int> visiblePostNumbers) {
    _controller.updateVisiblePosts(visiblePostNumbers);
    _observeReadingForJumpHistory();
  }

  Future<void> _scrollToTop() async {
    await _runReadingJump((attempt) async {
      final params = _params;
      final rawDetail = ref.read(topicDetailProvider(params)).value;
      // postIndex 数学必须基于与列表渲染一致的过滤后数据
      final detail = rawDetail == null ? null : _filteredDetail(rawDetail);

      if (_isNestedView ||
          (detail != null &&
              detail.postStream.posts.isNotEmpty &&
              detail.postStream.posts.first.postNumber == 1)) {
        await _controller.scrollToTop();
        return _jumpHistory.isCurrent(attempt);
      }

      return _positionAtPost(1, attempt);
    });
  }

  /// J 键：跳到下一帖
  void _scrollToNextPost() {
    unawaited(_navigateByPostOrViewport(1));
  }

  /// K 键：跳到上一帖
  void _scrollToPreviousPost() {
    unawaited(_navigateByPostOrViewport(-1));
  }

  /// 参考 Discourse 网页端：长帖内先翻一屏，翻完后再切到相邻帖子
  Future<void> _navigateByPostOrViewport(int delta) async {
    if (!mounted || delta == 0) return;

    final rawDetail = ref.read(topicDetailProvider(_params)).value;
    if (rawDetail == null) return;
    // 用过滤后列表导航，J/K 自然跳过被屏蔽楼层
    final detail = _filteredDetail(rawDetail);

    final posts = detail.postStream.posts;
    if (posts.isEmpty) return;

    final anchorPostNumber = _resolveNavigationAnchorPostNumber(posts, delta);

    if (_tryScrollWithinCurrentPost(delta, anchorPostNumber)) {
      _controller.updateSelectedPostIndicator(anchorPostNumber);
      return;
    }

    int? targetPostNumber;
    if (delta > 0) {
      targetPostNumber = posts
          .where((post) => post.postNumber > anchorPostNumber)
          .map((post) => post.postNumber)
          .firstOrNull;
      if (targetPostNumber == null && anchorPostNumber < detail.postsCount) {
        targetPostNumber = anchorPostNumber + 1;
      }
    } else {
      targetPostNumber = posts
          .where((post) => post.postNumber < anchorPostNumber)
          .map((post) => post.postNumber)
          .lastOrNull;
      if (targetPostNumber == null && anchorPostNumber > 1) {
        targetPostNumber = anchorPostNumber - 1;
      }
    }

    if (targetPostNumber == null || targetPostNumber == anchorPostNumber) {
      return;
    }
    _controller.updateSelectedPostIndicator(targetPostNumber);
    _selectShortcutPostNumber(detail, targetPostNumber);
    await _jumpToPostInTopic(targetPostNumber, recordHistory: false);
  }

  int _resolveNavigationAnchorPostNumber(List<Post> posts, int delta) {
    final scrollController = _controller.scrollController;
    final keyboardSelectedPostNumber = _controller.keyboardSelectedPostNumber;
    final viewportPostNumber = _resolvedViewportPostNumber;
    final topVisiblePostNumber = _controller.topVisiblePostNumber;
    final bottomVisiblePostNumber = _controller.bottomVisiblePostNumber;

    if (keyboardSelectedPostNumber != null && keyboardSelectedPostNumber > 0) {
      return keyboardSelectedPostNumber;
    }

    if (viewportPostNumber != null && viewportPostNumber > 0) {
      return viewportPostNumber;
    }

    if (scrollController.hasClients) {
      final position = scrollController.position;
      final isAtTop = (position.pixels - position.minScrollExtent).abs() <= 1.0;
      final isAtBottom =
          (position.maxScrollExtent - position.pixels).abs() <= 1.0;

      if (isAtBottom) {
        return bottomVisiblePostNumber ??
            topVisiblePostNumber ??
            viewportPostNumber ??
            posts.last.postNumber;
      }

      if (isAtTop) {
        return topVisiblePostNumber ??
            bottomVisiblePostNumber ??
            viewportPostNumber ??
            posts.first.postNumber;
      }
    }

    if (delta > 0) {
      return topVisiblePostNumber ??
          bottomVisiblePostNumber ??
          viewportPostNumber ??
          posts.first.postNumber;
    }

    return bottomVisiblePostNumber ??
        topVisiblePostNumber ??
        viewportPostNumber ??
        posts.first.postNumber;
  }

  void _selectShortcutPostNumber(TopicDetail detail, int postNumber) {
    _controller.selectKeyboardPostNumber(postNumber);
    final post = detail.postStream.posts.firstWhere(
      (item) => item.postNumber == postNumber,
      orElse: () => detail.postStream.posts.first,
    );
    final streamIndex = detail.postStream.stream.indexOf(post.id);
    if (streamIndex != -1) {
      _controller.updateStreamIndex(streamIndex + 1);
    }
  }

  bool _tryScrollWithinCurrentPost(int delta, int postNumber) {
    if (!mounted || delta == 0) return false;

    final scrollController = _controller.scrollController;
    if (!scrollController.hasClients) return false;

    final segmentRange = _controller.segmentRangeForPost(postNumber);
    if (segmentRange == null) return false;

    final tagMap = scrollController.tagMap;
    double? renderedTop;
    double? renderedBottom;
    int? minRenderedScrollIndex;
    int? maxRenderedScrollIndex;

    for (final entry in tagMap.entries) {
      if (_controller.postNumberForScrollIndex(entry.key) != postNumber) {
        continue;
      }

      final ctx = entry.value.context;
      if (!ctx.mounted) continue;

      // ctx.mounted=true 不代表 element 仍 active,
      // inactive 状态下 findRenderObject 会抛,跳过即可
      final RenderBox? renderBox;
      try {
        renderBox = ctx.findRenderObject() as RenderBox?;
      } catch (_) {
        continue;
      }
      if (renderBox == null || !renderBox.hasSize || !renderBox.attached) {
        continue;
      }

      final top = renderBox.localToGlobal(Offset.zero).dy;
      if (!top.isFinite) continue;
      final bottom = top + renderBox.size.height;

      renderedTop = renderedTop == null ? top : math.min(renderedTop, top);
      renderedBottom = renderedBottom == null
          ? bottom
          : math.max(renderedBottom, bottom);
      minRenderedScrollIndex = minRenderedScrollIndex == null
          ? entry.key
          : math.min(minRenderedScrollIndex, entry.key);
      maxRenderedScrollIndex = maxRenderedScrollIndex == null
          ? entry.key
          : math.max(maxRenderedScrollIndex, entry.key);
    }

    if (renderedTop == null ||
        renderedBottom == null ||
        minRenderedScrollIndex == null ||
        maxRenderedScrollIndex == null) {
      return false;
    }

    final topBoundary = FluxPageBar.standardHeight + MediaQuery.of(context).padding.top;
    final viewportHeight = MediaQuery.of(context).size.height;
    final pageDelta = viewportHeight - 3 * topBoundary;
    if (pageDelta <= 0) return false;

    final hasMoreAboveInPost =
        minRenderedScrollIndex > segmentRange.firstScrollIndex ||
        renderedTop < topBoundary - 1;
    final hasMoreBelowInPost =
        maxRenderedScrollIndex < segmentRange.lastScrollIndex ||
        renderedBottom > viewportHeight + 1;

    double? offsetDelta;

    if (delta < 0 && hasMoreAboveInPost) {
      offsetDelta = minRenderedScrollIndex > segmentRange.firstScrollIndex
          ? -pageDelta
          : math.max(-pageDelta, renderedTop - topBoundary);

      if (postNumber == 1 &&
          minRenderedScrollIndex == segmentRange.firstScrollIndex) {
        // 1 楼顶部再往上只放行到列表最顶（露出 header）；
        // 页面滚动限制在当前列表提供的实际范围内。
        offsetDelta = math.max(
          offsetDelta,
          scrollController.position.minScrollExtent - scrollController.offset,
        );
      }
    } else if (delta > 0 && hasMoreBelowInPost) {
      offsetDelta = maxRenderedScrollIndex < segmentRange.lastScrollIndex
          ? pageDelta
          : math.min(pageDelta, renderedBottom - viewportHeight);
    }

    if (offsetDelta == null) return false;

    // 按实际滚动边界截断翻屏距离。
    final targetOffset = (scrollController.offset + offsetDelta).clamp(
      scrollController.position.minScrollExtent,
      scrollController.position.maxScrollExtent,
    );
    if ((targetOffset - scrollController.offset).abs() < 1) {
      return false;
    }

    scrollController.animateTo(
      targetOffset,
      duration: const Duration(milliseconds: 200),
      curve: Curves.easeOut,
    );
    return true;
  }

  Future<void> _scrollToPost(
    int postNumber, {
    bool recordHistory = true,
    bool coalesceExplore = false,
  }) async {
    await _runReadingJump(
      (attempt) => _positionAtPost(postNumber, attempt),
      recordHistory: recordHistory,
      coalesceExplore: coalesceExplore,
    );
  }

  Future<bool> _positionAtPost(
    int postNumber,
    TopicJumpAttempt attempt, {
    bool switchToFlat = false,
  }) async {
    final params = _params;
    final rawDetail = ref.read(topicDetailProvider(params)).value;
    if (rawDetail == null) return false;
    _controller.selectKeyboardPostNumber(postNumber);

    // 用过滤后列表确认目标存在；滚动索引按已显示快照的楼层号查找。
    final detail = _filteredDetail(rawDetail);
    final posts = detail.postStream.posts;
    final postIndex = posts.indexWhere((p) => p.postNumber == postNumber);
    final notifier = ref.read(topicDetailProvider(params).notifier);

    if (postIndex == -1) {
      // 回复、引用等入口只有楼层号，也需在网络请求前显示跳转骨架。
      final load = _controller.beginProgressLoad();
      final filter = notifier.isSummaryMode
          ? 'summary'
          : notifier.isActivityMode
          ? 'activity'
          : null;
      final username = notifier.usernameFilter;
      final topLevel = notifier.isTopLevelMode;
      final service = ref.read(discourseServiceProvider);
      var loaded = await service.getTopicDetail(
        widget.topicId,
        postNumber: postNumber,
        filter: filter,
        usernameFilters: username,
        filterTopLevelReplies: topLevel,
      );
      if (!mounted ||
          !_jumpHistory.isCurrent(attempt) ||
          _controller.progressLoad.value != load) {
        return false;
      }
      var clearFilters = false;
      if ((filter == 'summary' || username != null || topLevel) &&
          (!loaded.postStream.posts.any((p) => p.postNumber == postNumber) ||
              _shouldFallbackFilter(
                loaded,
                filter == 'summary',
                username,
                topLevel,
              ))) {
        loaded = await service.getTopicDetail(
          widget.topicId,
          postNumber: postNumber,
        );
        clearFilters = true;
      }
      if (!mounted ||
          !_jumpHistory.isCurrent(attempt) ||
          _controller.progressLoad.value != load) {
        return false;
      }
      // 筛选在请求途中发生变化时，结果不再属于当前视图。
      if ((_isNestedView && !switchToFlat) ||
          notifier.usernameFilter != username ||
          notifier.isTopLevelMode != topLevel ||
          notifier.isSummaryMode != (filter == 'summary') ||
          notifier.isActivityMode != (filter == 'activity')) {
        return false;
      }
      final visible = _filteredDetail(loaded).postStream.posts;
      final targetIndex = TopicDetailController.postIndexAtOrAfter(
        visible,
        postNumber,
      );
      final target = targetIndex == null
          ? visible.lastOrNull
          : visible[targetIndex];
      if (target == null) {
        ToastService.showInfo(context.l10n.error_notFoundOrDeleted);
        return false;
      }
      if (target.postNumber != postNumber) {
        ToastService.showInfo(context.l10n.topicDetail_returnPostUnavailable);
      }
      if (switchToFlat) {
        setState(() {
          _isNestedView = false;
          _nestedReadingSession.enabled = false;
        });
      }
      _controller.prepareJumpToPost(target.postNumber, load: load);
      _controller.skipNextJumpHighlight = false;
      notifier.replaceTopicForJump(loaded, clearFilters: clearFilters);
      return _controller.positioningComplete;
    }

    if (switchToFlat) {
      setState(() {
        _isNestedView = false;
        _nestedReadingSession.enabled = false;
      });
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted || !_jumpHistory.isCurrent(attempt)) return false;
    }
    final positionRevision = _controller.positionRevision;
    final positioned = await _controller.scrollToPost(postNumber, posts);
    if (!mounted ||
        !_jumpHistory.isCurrent(attempt) ||
        _controller.keyboardSelectedPostNumber != postNumber ||
        _controller.positionRevision != positionRevision) {
      return false;
    }
    if (!positioned) {
      final currentPosts = _positionInfo.detail?.postStream.posts;
      if (currentPosts == null ||
          !currentPosts.any((p) => p.postNumber == postNumber)) {
        return false;
      }
      _controller.jumpToPostLocally(postNumber);
      setState(() {});
      if (!await _controller.positioningComplete) return false;
    }
    if (!mounted || !_jumpHistory.isCurrent(attempt)) return false;
    _controller.triggerHighlight(postNumber);
    return true;
  }

  Future<bool> _scrollToPostById(
    int postId, {
    required int streamIndex,
    required TopicJumpAttempt attempt,
  }) async {
    final params = _params;
    final rawDetail = ref.read(topicDetailProvider(params)).value;
    if (rawDetail == null) return false;
    // 同 _scrollToPost：postIndex 与滚动映射表基于同一份过滤后列表
    final detail = _filteredDetail(rawDetail);

    final posts = detail.postStream.posts;
    final postIndex = posts.indexWhere((p) => p.id == postId);

    if (postIndex != -1) {
      final post = posts[postIndex];
      _controller.selectKeyboardPostNumber(post.postNumber);

      final positionRevision = _controller.positionRevision;
      final positioned = await _controller.scrollToPost(
        post.postNumber,
        posts,
        confirmedStreamIndex: streamIndex,
      );
      if (!mounted ||
          !_jumpHistory.isCurrent(attempt) ||
          _controller.keyboardSelectedPostNumber != post.postNumber ||
          _controller.positionRevision != positionRevision) {
        return false;
      }
      if (!positioned) {
        final currentPosts = _positionInfo.detail?.postStream.posts;
        if (currentPosts == null || !currentPosts.any((p) => p.id == postId)) {
          _controller.selectKeyboardPostNumber(null);
          return false;
        }
        _controller.jumpToPostLocally(post.postNumber);
        setState(() {});
        if (!await _controller.positioningComplete) return false;
      }
      if (!mounted || !_jumpHistory.isCurrent(attempt)) return false;
      _controller.triggerHighlight(post.postNumber);
      return true;
    }

    return _loadProgressWindow(detail, streamIndex, attempt);
  }

  Future<bool> _loadProgressWindow(
    TopicDetail detail,
    int streamIndex,
    TopicJumpAttempt attempt,
  ) async {
    final stream = detail.postStream.stream;
    final targetIndex = streamIndex - 1;
    final postId = stream[targetIndex];
    if (_controller.progressLoad.value?.postId == postId) return false;
    final load = _controller.beginProgressLoad(
      postId: postId,
      streamIndex: streamIndex,
    );
    final nested = _isNestedView;
    // 与服务端按楼号取窗口的做法一致，留四分之一页在目标前面。
    final count = math.min(TopicDetailNotifier.postPageSize, stream.length);
    final start = (targetIndex - count ~/ 4).clamp(0, stream.length - count);
    final end = start + count;
    final ids = nested ? [postId] : stream.sublist(start, end);
    final loadedIds = detail.postStream.posts.map((post) => post.id).toSet();
    final missing = ids.where((id) => !loadedIds.contains(id)).toList();
    final PostStream window;
    try {
      window = await ref
          .read(discourseServiceProvider)
          .getPosts(
            widget.topicId,
            missing,
            includeSuggested:
                !nested && end == stream.length && detail.needsFooterTopics,
          );
    } catch (error) {
      if (mounted && _controller.progressLoad.value == load) {
        _controller.cancelProgressLoad();
        ToastService.showError(context.l10n.common_loadFailedRetry);
        debugPrint('[TopicDetail] 加载目标帖子 $postId 失败: $error');
      }
      return false;
    }
    if (!mounted ||
        _isNestedView != nested ||
        _controller.progressLoad.value != load ||
        !_jumpHistory.isCurrent(attempt)) {
      return false;
    }
    final target = window.posts.where((post) => post.id == postId).firstOrNull;
    final latest = _positionInfo.detail;
    if (target == null ||
        latest == null ||
        !latest.postStream.stream.contains(postId)) {
      _controller.cancelProgressLoad();
      if (attempt.returnTarget != null) {
        return _positionAtPost(attempt.returnTarget!.postNumber, attempt);
      }
      ToastService.showInfo(context.l10n.error_notFoundOrDeleted);
      return false;
    }
    if (BlockedUserFilter.isBlockedUsername(
      target.username,
      ref.read(preferencesProvider).normalizedBlockedUsernames,
    )) {
      _controller.cancelProgressLoad();
      ToastService.showInfo(context.l10n.common_loadFailed);
      return false;
    }
    if (nested) {
      return _positionInNestedTopic(target.postNumber, attempt, load: load);
    }
    _controller.prepareJumpToPost(target.postNumber, load: load);
    _controller.skipNextJumpHighlight = false;
    ref
        .read(topicDetailProvider(_params).notifier)
        .replacePostWindow(ids, window);
    return _controller.positioningComplete;
  }

  /// 列表在布局期完成初始定位，帧后揭开内容并恢复阅读上报。
  void _finalizeInitialPosition({
    int? highlightPostNumber,
    int retryCount = 0,
  }) {
    final revision = _controller.positionRevision;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || revision != _controller.positionRevision) return;
      if (!_controller.postListController.isAttached && retryCount < 5) {
        _finalizeInitialPosition(
          highlightPostNumber: highlightPostNumber,
          retryCount: retryCount + 1,
        );
        return;
      }
      _markInitialPositionDone(highlightPostNumber: highlightPostNumber);
    });
  }

  void _markInitialPositionDone({required int? highlightPostNumber}) {
    _controller.clearJumpTarget();
    _controller.skipNextJumpHighlight = false;
    if (highlightPostNumber != null) {
      _controller.pendingHighlightPostNumber = highlightPostNumber;
    }

    final wasPositioned = _controller.isPositioned;
    _controller.markPositioned();
    // 定位是构造性的，没有滚动事件；落点可能正处于增量加载触发区
    // （如目标帖靠近窗口尾部），主动评估一次，否则要等用户滚动才补载
    _onScroll();

    if (wasPositioned) return;

    if (_controller.pendingHighlightPostNumber != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _controller.consumePendingHighlight();
        }
      });
    }
    // 回放定位期间被抑制的最后一次 eyeline 上报
    // （定位期间的上报被 TopicPostList 去重，不会重发）
    final suppressed = _suppressedEyelinePostNumber;
    if (suppressed != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _suppressedEyelinePostNumber == suppressed) {
          _updateStreamIndexForPostNumber(suppressed);
        }
      });
    }
  }
}
