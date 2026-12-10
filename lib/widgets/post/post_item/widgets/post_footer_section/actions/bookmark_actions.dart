// ignore_for_file: invalid_use_of_protected_member, unused_element

part of '../post_footer_section.dart';

extension _PostFooterBookmarkActions on _PostFooterSectionState {
  TopicDetail? _activeTopicDetail() {
    final params = TopicDetailNotifier.activeParamsFor(widget.topicId);
    if (params == null) return null;
    try {
      return ref.read(topicDetailProvider(params)).value;
    } catch (_) {
      return null;
    }
  }

  void _syncBookmarkToProvider(
    void Function(TopicDetailNotifier notifier) apply,
  ) {
    final params = TopicDetailNotifier.activeParamsFor(widget.topicId);
    if (params == null) return;
    try {
      apply(ref.read(topicDetailProvider(params).notifier));
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    }
  }

  /// 添加书签（成功后通过顶部 Toast 的「编辑」按钮按需打开编辑面板）
  Future<void> _addBookmark() async {
    if (_isBookmarking) return;

    HapticFeedback.lightImpact();
    final prevBookmarked = _isBookmarked;
    final prevBookmarkId = _bookmarkId;
    final prevBookmarkName = _bookmarkName;
    final prevBookmarkReminderAt = _bookmarkReminderAt;
    final prevTopicBookmarked = _activeTopicDetail()?.bookmarked ?? false;

    // 在发起论坛书签请求前固定原账号上下文，避免请求期间切号误触发新账号自动同步
    final bookmarkAccountContext = NotionBookmarkAutoSync.captureAccountContext(
      ref,
    );

    // 乐观更新：立刻点亮书签状态，接口失败再回滚
    setState(() {
      _isBookmarking = true;
      _isBookmarked = true;
      _bookmarkName = null;
      _bookmarkReminderAt = null;
    });
    _syncBookmarkToProvider(
      (notifier) => notifier.updatePost(widget.post.copyWith(bookmarked: true)),
    );

    try {
      final bookmarkId = await ref
          .read(discourseServiceProvider)
          .bookmarkPost(widget.post.id);
      if (!mounted ||
          !NotionBookmarkAutoSync.isAccountContextValid(
            ref,
            bookmarkAccountContext,
          )) {
        return;
      }

      setState(() {
        _isBookmarked = true;
        _bookmarkId = bookmarkId;
        _bookmarkName = null;
        _bookmarkReminderAt = null;
      });
      final updatedPost = widget.post.copyWith(
        bookmarked: true,
        bookmarkId: bookmarkId,
        clearBookmarkName: true,
        clearBookmarkReminderAt: true,
      );
      _syncBookmarkToProvider((notifier) => notifier.updatePost(updatedPost));

      // 写穿透:静默拉书签列表第一页,新书签立刻进本地缓存
      // (否则要等下次对账才出现在书签列表)
      unawaited(
        refreshBookmarkListCacheSilently(
          ProviderScope.containerOf(context, listen: false),
        ),
      );

      // 触发云端书签跟随同步（若用户开启）：复用当前内存中的 detail 与 post
      unawaited(
        NotionBookmarkAutoSync.tryTriggerPost(
          ref: ref,
          topicId: widget.topicId,
          postId: widget.post.id,
          detail: _activeTopicDetail(),
          post: updatedPost,
          accountContext: bookmarkAccountContext,
        ),
      );

      // 不再自动弹出编辑面板，改为顶部胶囊 Toast 带「编辑」按钮按需打开
      ToastService.show(
        S.current.common_bookmarkAdded,
        type: ToastType.success,
        actionLabel: S.current.common_edit,
        onAction: () {
          if (!mounted || !_isBookmarked || _bookmarkId != bookmarkId) return;
          unawaited(_showBookmarkSheet(bookmarkId, isEdit: true));
        },
      );
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理；仅原账号上下文仍有效时才回滚乐观状态，
      // 避免切号后用旧账号快照回滚新账号的话题/楼层书签状态。
      if (!mounted ||
          !NotionBookmarkAutoSync.isAccountContextValid(
            ref,
            bookmarkAccountContext,
          )) {
        return;
      }
      setState(() {
        _isBookmarked = prevBookmarked;
        _bookmarkId = prevBookmarkId;
        _bookmarkName = prevBookmarkName;
        _bookmarkReminderAt = prevBookmarkReminderAt;
      });
      _syncBookmarkToProvider(
        (notifier) => notifier.restorePostBookmarkLocally(
          widget.post,
          previousTopicBookmarked: prevTopicBookmarked,
        ),
      );
    } catch (e, s) {
      if (!mounted ||
          !NotionBookmarkAutoSync.isAccountContextValid(
            ref,
            bookmarkAccountContext,
          )) {
        return;
      }
      setState(() {
        _isBookmarked = prevBookmarked;
        _bookmarkId = prevBookmarkId;
        _bookmarkName = prevBookmarkName;
        _bookmarkReminderAt = prevBookmarkReminderAt;
      });
      _syncBookmarkToProvider(
        (notifier) => notifier.restorePostBookmarkLocally(
          widget.post,
          previousTopicBookmarked: prevTopicBookmarked,
        ),
      );
      AppErrorHandler.handleUnexpected(e, s);
    } finally {
      if (mounted) setState(() => _isBookmarking = false);
    }
  }

  /// 删除书签
  Future<void> _removeBookmark() async {
    if (_isBookmarking) return;

    final bookmarkId = _bookmarkId ?? widget.post.bookmarkId;
    if (bookmarkId == null) return;

    HapticFeedback.lightImpact();
    final prevBookmarked = _isBookmarked;
    final prevBookmarkId = _bookmarkId;
    final prevBookmarkName = _bookmarkName;
    final prevBookmarkReminderAt = _bookmarkReminderAt;
    final prevTopicBookmarked = _activeTopicDetail()?.bookmarked ?? false;
    final prevPost = widget.post.copyWith(
      bookmarked: prevBookmarked,
      bookmarkId: bookmarkId,
      bookmarkName: prevBookmarkName,
      clearBookmarkName: prevBookmarkName == null,
      bookmarkReminderAt: prevBookmarkReminderAt,
      clearBookmarkReminderAt: prevBookmarkReminderAt == null,
    );

    // 乐观删除：立刻熄灭本地与 provider 状态，失败再回滚
    setState(() {
      _isBookmarking = true;
      _isBookmarked = false;
      _bookmarkId = null;
      _bookmarkName = null;
      _bookmarkReminderAt = null;
    });
    _syncBookmarkToProvider(
      (notifier) => notifier.clearPostBookmarkLocally(widget.post.id),
    );

    try {
      await _service.deleteBookmark(bookmarkId);
      if (mounted) {
        // 写穿透:书签列表的 Hive 缓存同步删除(否则等对账才消失)
        unawaited(
          purgeBookmarkFromLocalCache(
            ProviderScope.containerOf(context, listen: false),
            bookmarkId,
          ),
        );
        ToastService.showSuccess(S.current.common_bookmarkRemoved);
      }
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理；回滚乐观状态
      if (mounted) {
        setState(() {
          _isBookmarked = prevBookmarked;
          _bookmarkId = prevBookmarkId;
          _bookmarkName = prevBookmarkName;
          _bookmarkReminderAt = prevBookmarkReminderAt;
        });
      }
      _syncBookmarkToProvider(
        (notifier) => notifier.restorePostBookmarkLocally(
          prevPost,
          previousTopicBookmarked: prevTopicBookmarked,
        ),
      );
    } catch (e, s) {
      if (mounted) {
        setState(() {
          _isBookmarked = prevBookmarked;
          _bookmarkId = prevBookmarkId;
          _bookmarkName = prevBookmarkName;
          _bookmarkReminderAt = prevBookmarkReminderAt;
        });
      }
      _syncBookmarkToProvider(
        (notifier) => notifier.restorePostBookmarkLocally(
          prevPost,
          previousTopicBookmarked: prevTopicBookmarked,
        ),
      );
      AppErrorHandler.handleUnexpected(e, s);
    } finally {
      if (mounted) setState(() => _isBookmarking = false);
    }
  }

  /// 编辑已有书签
  Future<void> _editBookmark() async {
    final bookmarkId = _bookmarkId ?? widget.post.bookmarkId;
    if (bookmarkId == null) return;
    _showBookmarkSheet(bookmarkId, isEdit: true);
  }

  /// 弹出书签编辑 BottomSheet
  Future<void> _showBookmarkSheet(int bookmarkId, {bool isEdit = false}) async {
    final traceId = createBookmarkEditTraceId();
    writeBookmarkEditTrace(
      phase: 'post_footer_bookmark_sheet_request',
      traceId: traceId,
      source: 'post_footer_bookmark_action',
      message: isEdit ? '帖子 footer 准备打开编辑书签面板' : '帖子 footer 准备打开新建书签编辑面板',
      topicId: widget.topicId,
      postId: widget.post.id,
      bookmarkId: bookmarkId,
      bookmarkName: _bookmarkName ?? widget.post.bookmarkName,
      initialName: isEdit ? (_bookmarkName ?? widget.post.bookmarkName) : null,
      bookmarked: _isBookmarked,
      hasReminder: isEdit
          ? ((_bookmarkReminderAt ?? widget.post.bookmarkReminderAt) != null)
          : false,
    );
    final result = await showBookmarkEditSheetWithCachedNames(
      context,
      ref,
      bookmarkId: bookmarkId,
      initialName: isEdit ? (_bookmarkName ?? widget.post.bookmarkName) : null,
      initialReminderAt: isEdit
          ? (_bookmarkReminderAt ?? widget.post.bookmarkReminderAt)
          : null,
      traceId: traceId,
      source: 'post_footer_bookmark_action',
      topicId: widget.topicId,
      postId: widget.post.id,
    );

    if (result == null || !mounted) return;

    if (result.deleted) {
      final prevBookmarked = _isBookmarked;
      final prevBookmarkId = _bookmarkId ?? bookmarkId;
      final prevBookmarkName = _bookmarkName;
      final prevBookmarkReminderAt = _bookmarkReminderAt;
      final prevTopicBookmarked = _activeTopicDetail()?.bookmarked ?? false;
      final prevPost = widget.post.copyWith(
        bookmarked: true,
        bookmarkId: prevBookmarkId,
        bookmarkName: prevBookmarkName,
        clearBookmarkName: prevBookmarkName == null,
        bookmarkReminderAt: prevBookmarkReminderAt,
        clearBookmarkReminderAt: prevBookmarkReminderAt == null,
      );

      setState(() {
        _isBookmarked = false;
        _bookmarkId = null;
        _bookmarkName = null;
        _bookmarkReminderAt = null;
      });
      _syncBookmarkToProvider(
        (notifier) => notifier.clearPostBookmarkLocally(widget.post.id),
      );

      final deleteCompleted = result.deleteCompleted;
      if (deleteCompleted != null) {
        unawaited(
          deleteCompleted.then((succeeded) {
            if (succeeded) return;
            if (mounted) {
              setState(() {
                _isBookmarked = prevBookmarked;
                _bookmarkId = prevBookmarkId;
                _bookmarkName = prevBookmarkName;
                _bookmarkReminderAt = prevBookmarkReminderAt;
              });
            }
            _syncBookmarkToProvider(
              (notifier) => notifier.restorePostBookmarkLocally(
                prevPost,
                previousTopicBookmarked: prevTopicBookmarked,
              ),
            );
          }),
        );
      }
    } else {
      setState(() {
        _bookmarkName = result.name;
        _bookmarkReminderAt = result.reminderAt;
      });
      _syncBookmarkToProvider(
        (notifier) => notifier.updatePost(
          widget.post.copyWith(
            bookmarked: true,
            bookmarkId: bookmarkId,
            bookmarkName: result.name,
            clearBookmarkName: result.name == null,
            bookmarkReminderAt: result.reminderAt,
            clearBookmarkReminderAt: result.reminderAt == null,
          ),
        ),
      );
    }
  }
}
