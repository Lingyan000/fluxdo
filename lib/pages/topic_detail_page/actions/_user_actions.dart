part of '../topic_detail_page.dart';

// ignore_for_file: invalid_use_of_protected_member

/// 用户操作相关方法
extension _UserActions on _TopicDetailPageState {
  Future<void> _handleRefresh() async {
    final params = _params;
    final detailAsync = ref.read(topicDetailProvider(params));
    if (detailAsync.isLoading) return;
    _imageRefreshRevision.value++;
    _cancelReadingJump();

    final detail = ref.read(topicDetailProvider(params)).value;
    final notifier = ref.read(topicDetailProvider(params).notifier);
    final anchorPostNumber = _controller.getRefreshAnchorPostNumber(
      _resolvedViewportPostNumber ??
          detail?.postStream.posts.firstOrNull?.postNumber,
    );

    setState(() => _isRefreshing = true);
    final applied = await notifier.refreshWithPostNumber(anchorPostNumber);

    if (!mounted) return;
    setState(() => _isRefreshing = false);

    if (!applied || _controller.progressLoad.value != null) return;
    final updatedDetail = ref.read(topicDetailProvider(params)).value;
    if (updatedDetail == null) return;

    final isFiltered =
        notifier.isSummaryMode ||
        notifier.isAuthorOnlyMode ||
        notifier.isTopLevelMode;
    final hasAnchor = updatedDetail.postStream.posts.any(
      (p) => p.postNumber == anchorPostNumber,
    );
    if (!isFiltered || hasAnchor) {
      _controller.prepareRefresh(anchorPostNumber, skipHighlight: true);
    } else {
      _controller.clearJumpTarget();
    }
  }

  /// 引用插入正在写的回复，普通预填（提及、Boost、待审原文等）尊重指定的回复对象。
  Future<void> _handleReply(
    Post? replyToPost, {
    String? initialContent,
    String? quote,
    bool forceFullEditor = false,
    ReplyEditorHandoff? handoff,
    Rect? morphFrom,
    double morphFromRadius = 0,
    Color? morphFromColor,
    VoidCallback? onHandoffComplete,
    ui.Image? morphFromSnapshot,
    VoidCallback? onHandoffStart,
  }) async {
    assert(quote == null || initialContent == null);
    if (quote != null && replyToPost?.postNumber == 1) replyToPost = null;
    if (handoff == null && _dockedComposerEnabled) {
      await _dockedComposer.open(
        target: replyToPost,
        quote: quote,
        initialContent: initialContent,
      );
      return;
    }
    if (handoff == null && _quickReplyEnabled) {
      // 页面重开后可能只有本地草稿摘要，引用应接着底栏显示的那一份写。
      if (quote != null && _replyDraftPreview.value != null) {
        replyToPost = _replySession.target;
      }
      final full =
          forceFullEditor ||
          (!_replySession.active &&
              await _prefersFullEditor(target: replyToPost, quote: quote));
      if (!mounted) return;
      if (!full || (!forceFullEditor && _replySession.active)) {
        if (quote != null) {
          await _replySession.insertQuote(quote, target: replyToPost);
        } else {
          await _replySession.open(
            target: replyToPost,
            initialContent: initialContent,
          );
        }
        return;
      }
      // 直接打开完整编辑器:从底栏回复胶囊长出;草稿在后台交接,不等保存
      handoff = await _replySession.releaseForFullEditor(
        target: replyToPost,
        quote: quote,
        initialContent: initialContent,
      );
      if (!mounted || handoff == null) return;
      final source = forceFullEditor ? null : _replyEntryMorphSource();
      morphFrom ??= source?.rect;
      if (source != null) {
        morphFromRadius = source.radius;
        morphFromColor ??= source.color;
      }
    }
    final params = _params;
    final notifier = ref.read(topicDetailProvider(params).notifier);
    final detail = ref.read(topicDetailProvider(params)).value;
    final wasAtBottom = !notifier.hasMoreAfter;

    final newPost = await showReplySheet(
      context: context,
      topicId: widget.topicId,
      categoryId: detail?.categoryId,
      replyToPost: handoff == null ? replyToPost : handoff.target,
      initialContent: handoff == null
          ? quote ?? initialContent
          : handoff.content,
      initialContentIsComplete: handoff?.complete ?? false,
      morphFrom: morphFrom,
      morphFromRadius: morphFromRadius,
      morphFromColor: morphFromColor,
      onHandoffComplete: onHandoffComplete,
      morphFromSnapshot: morphFromSnapshot,
      onHandoffStart: onHandoffStart,
      topicTitle: detail?.title,
      draftReleased: handoff?.released,
      composerMessage: handoff?.composerMessage,
      onDraftClosed: handoff == null ? null : _onReplyDraftClosed,
      isPrivateMessageTopic: detail?.isPrivateMessage ?? false,
      isPmWithNonHumanUser: detail?.pmWithNonHumanUser ?? false,
      // 回复被送审:即时挂进帖子流底部的待审块(官方同款行为)
      onEnqueued: (pending) => ref
          .read(topicDetailProvider(params).notifier)
          .addPendingPost(pending),
      shortcutSurface: ShortcutSurfaceConfig(
        id: ShortcutSurfaceIds.replyComposer,
        triggerAction: quote != null
            ? ShortcutAction.quotePost
            : ShortcutAction.replyTopic,
        repeatActions: ShortcutSurfaceActionSets.replyComposerTriggers,
      ),
    );

    if (newPost != null && mounted) _afterReplyPosted(newPost, wasAtBottom);
  }

  /// 等待键盘完全收起后再滚动到指定帖子
  void _scrollAfterKeyboardDismiss(int postNumber) {
    // 树形视图:新帖已就地插入树中(根回复 prepend/子回复自动展开),
    // 对齐 Discourse nested 的 skipJumpOnSave,不做跳转
    if (_isNestedView) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (MediaQuery.of(context).viewInsets.bottom > 0) {
        // 键盘仍在收起中，等下一帧再检查
        _scrollAfterKeyboardDismiss(postNumber);
      } else {
        _scrollToPost(postNumber, recordHistory: false);
      }
    });
  }

  /// 撤回待审核回复(带确认弹窗)。返回是否真正撤回成功。
  Future<bool> _withdrawPendingPost(
    PendingPost pending, {
    required String confirmTitle,
    required String confirmContent,
    required String confirmLabel,
  }) async {
    final params = _params;
    final confirmed = await showAppDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        bool isDeleting = false;
        return StatefulBuilder(
          builder: (dialogContext, setState) => FluxAlertDialog(
            title: Text(confirmTitle),
            content: Text(confirmContent),
            actions: [
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: isDeleting
                    ? null
                    : () => Navigator.pop(dialogContext, false),
                child: Text(dialogContext.l10n.common_cancel),
              ),
              FluxButton(
                onPressed: isDeleting
                    ? null
                    : () async {
                        setState(() => isDeleting = true);
                        try {
                          await DiscourseService().deleteReviewable(pending.id);
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext, true);
                          }
                        } catch (e) {
                          if (dialogContext.mounted) {
                            setState(() => isDeleting = false);
                            ToastService.showError(
                              S.current.review_withdrawFailed(e.toString()),
                            );
                          }
                        }
                      },
                child: isDeleting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: FluxCircularProgress(size: 36, strokeWidth: 2),
                      )
                    : Text(confirmLabel),
              ),
            ],
          ),
        );
      },
    );

    if (confirmed != true || !mounted) return false;
    ref
        .read(topicDetailProvider(params).notifier)
        .removePendingPost(pending.id);
    return true;
  }

  Future<void> _handleWithdrawPending(PendingPost pending) async {
    final withdrawn = await _withdrawPendingPost(
      pending,
      confirmTitle: S.current.review_withdrawConfirmTitle,
      confirmContent: S.current.review_withdrawConfirmContent,
      confirmLabel: S.current.review_withdraw,
    );
    if (withdrawn && mounted) {
      PendingReplyTargetRegistry.remove(pending.id);
      ToastService.showSuccess(S.current.review_withdrawn);
    }
  }

  Future<void> _handleWithdrawAndEditPending(PendingPost pending) async {
    // 回复目标只在送审当下的会话里可知(本人可见的服务端接口都不吐,
    // 见 PendingReplyTargetRegistry);冷场景提示用户会退化为直接回复话题。
    final targetKnown = PendingReplyTargetRegistry.contains(pending.id);
    final replyToPostNumber = PendingReplyTargetRegistry.lookup(pending.id);
    final confirmContent = targetKnown
        ? S.current.review_withdrawAndEditConfirmContent
        : '${S.current.review_withdrawAndEditConfirmContent}\n\n'
              '${S.current.review_replyTargetUnknownHint}';

    final withdrawn = await _withdrawPendingPost(
      pending,
      confirmTitle: S.current.review_withdrawAndEdit,
      confirmContent: confirmContent,
      confirmLabel: S.current.review_withdrawAndEdit,
    );
    if (!withdrawn || !mounted) return;
    PendingReplyTargetRegistry.remove(pending.id);

    // 恢复回复目标:优先用已加载楼层,未加载则按楼层号拉取
    Post? replyToPost;
    if (replyToPostNumber != null) {
      final detail = ref.read(topicDetailProvider(_params)).value;
      replyToPost = detail?.postStream.posts
          .where((p) => p.postNumber == replyToPostNumber)
          .firstOrNull;
      if (replyToPost == null) {
        try {
          replyToPost = await DiscourseService().getPostByNumber(
            widget.topicId,
            replyToPostNumber,
          );
        } catch (_) {
          // 目标楼层拉不到(已删除等):退化为直接回复话题并提示
          if (mounted) {
            ToastService.showInfo(S.current.review_replyTargetUnknownHint);
          }
        }
      }
    }
    if (!mounted) return;
    // 原文带回回复编辑器,重新提交后会再次进入审核队列
    await _handleReply(
      replyToPost,
      initialContent: pending.raw,
      forceFullEditor: true,
    );
  }

  Future<void> _handleEdit(Post post) async {
    final params = _params;
    final detail = ref.read(topicDetailProvider(params)).value;

    final updatedPost = await showEditSheet(
      context: context,
      topicId: widget.topicId,
      post: post,
      categoryId: detail?.categoryId,
      isPrivateMessageTopic: detail?.isPrivateMessage ?? false,
      isPmWithNonHumanUser: detail?.pmWithNonHumanUser ?? false,
      shortcutSurface: const ShortcutSurfaceConfig(
        id: ShortcutSurfaceIds.editComposer,
        triggerAction: ShortcutAction.editPost,
      ),
    );

    if (updatedPost != null && mounted) {
      ref.read(topicDetailProvider(params).notifier).updatePost(updatedPost);
    }
  }

  Future<void> _handleEditTopic() async {
    final params = _params;
    final detail = ref.read(topicDetailProvider(params)).value;
    if (detail == null) return;

    final firstPost = detail.postStream.posts
        .where((p) => p.postNumber == 1)
        .firstOrNull;
    final firstPostId = detail.postStream.stream.isNotEmpty
        ? detail.postStream.stream.first
        : null;

    final result = await Navigator.of(context).push<EditTopicResult>(
      InteractionPageRoute(
        builder: (context) => EditTopicPage(
          topicDetail: detail,
          firstPost: firstPost,
          firstPostId: firstPostId,
        ),
      ),
    );

    if (result != null && mounted) {
      ref
          .read(topicDetailProvider(params).notifier)
          .updateTopicInfo(
            title: result.title,
            categoryId: result.categoryId,
            tags: result.tags,
            firstPost: result.updatedFirstPost,
          );
    }
  }

  Future<void> _handleBookmark(
    TopicDetailNotifier notifier, {
    String? traceId,
    String source = 'topic_detail_topic',
  }) async {
    final resolvedTraceId = traceId ?? createBookmarkEditTraceId();
    final detail = ref.read(topicDetailProvider(_params)).value;
    if (detail == null) {
      writeBookmarkEditTrace(
        level: 'error',
        phase: 'detail_missing',
        traceId: resolvedTraceId,
        source: source,
        message: '编辑书签时未拿到话题详情',
        topicId: widget.topicId,
      );
      return;
    }

    writeBookmarkEditTrace(
      phase: 'handle_bookmark_enter',
      traceId: resolvedTraceId,
      source: source,
      message: '进入详情页编辑书签处理逻辑',
      topicId: widget.topicId,
      bookmarkId: detail.bookmarkId ?? _fallbackBookmarkId,
      bookmarkName: detail.bookmarkName ?? _fallbackBookmarkName,
      bookmarked: detail.bookmarked,
      hasReminder: detail.bookmarkReminderAt != null,
    );

    final editTarget = _bookmarkEditTarget(detail);
    if (editTarget != null) {
      writeBookmarkEditTrace(
        phase: 'launcher_request',
        traceId: resolvedTraceId,
        source: source,
        message: '详情页准备打开编辑书签面板',
        topicId: widget.topicId,
        postId: editTarget.postId,
        bookmarkId: editTarget.bookmarkId,
        bookmarkName: editTarget.initialName,
        initialName: editTarget.initialName,
        hasReminder: editTarget.initialReminderAt != null,
      );

      final result = await showBookmarkEditSheetWithCachedNames(
        context,
        ref,
        bookmarkId: editTarget.bookmarkId,
        initialName: editTarget.initialName,
        initialReminderAt: editTarget.initialReminderAt,
        traceId: resolvedTraceId,
        source: source,
        topicId: widget.topicId,
        postId: editTarget.postId,
      );
      if (result == null || !mounted) return;

      final prevFallbackId = _fallbackBookmarkId;
      final prevFallbackName = _fallbackBookmarkName;
      final prevFallbackReminderAt = _fallbackBookmarkReminderAt;
      final prevFallbackType = _fallbackBookmarkableType;

      if (editTarget.source == TopicBookmarkTargetSource.routeFallback) {
        // 用户在本页改/删了 fallback，标记后续 didUpdateWidget 不再用父级
        // 旧 initialBookmark* 覆盖回来。
        _userMutatedFallback = true;
        if (result.deleted) {
          _fallbackBookmarkId = null;
          _fallbackBookmarkName = null;
          _fallbackBookmarkReminderAt = null;
          _fallbackBookmarkableType = null;
        } else {
          _fallbackBookmarkId = editTarget.bookmarkId;
          _fallbackBookmarkName = result.name;
          _fallbackBookmarkReminderAt = result.reminderAt;
          _fallbackBookmarkableType = editTarget.bookmarkableType;
        }
      }

      if (editTarget.isTopicBookmark) {
        if (result.deleted) {
          final prevBookmarked = detail.bookmarked;
          final prevId = detail.bookmarkId;
          final prevName = detail.bookmarkName;
          final prevReminderAt = detail.bookmarkReminderAt;
          // 立即本地清除状态，不额外发起 reloadTopicMetadata 二次拉取
          notifier.clearTopicBookmarkLocally();
          final deleteCompleted = result.deleteCompleted;
          if (deleteCompleted != null) {
            unawaited(
              deleteCompleted.then((succeeded) {
                if (succeeded || !mounted) return;
                if (editTarget.source ==
                    TopicBookmarkTargetSource.routeFallback) {
                  _fallbackBookmarkId = prevFallbackId;
                  _fallbackBookmarkName = prevFallbackName;
                  _fallbackBookmarkReminderAt = prevFallbackReminderAt;
                  _fallbackBookmarkableType = prevFallbackType;
                }
                notifier.restoreTopicBookmarkLocally(
                  bookmarked: prevBookmarked,
                  bookmarkId: prevId,
                  bookmarkName: prevName,
                  bookmarkReminderAt: prevReminderAt,
                );
              }),
            );
          }
        } else {
          notifier.updateTopicBookmarkMeta(
            name: result.name,
            reminderAt: result.reminderAt,
          );
        }
        return;
      }

      final targetPost = editTarget.postId == null
          ? null
          : detail.postStream.posts
                .where((post) => post.id == editTarget.postId)
                .firstOrNull;
      if (result.deleted) {
        final prevTopicBookmarked = detail.bookmarked;
        final prevId = detail.bookmarkId;
        final prevName = detail.bookmarkName;
        final prevReminderAt = detail.bookmarkReminderAt;
        if (editTarget.postId != null) {
          notifier.clearPostBookmarkLocally(editTarget.postId!);
        } else {
          notifier.clearTopicBookmarkLocally();
        }
        final deleteCompleted = result.deleteCompleted;
        if (deleteCompleted != null) {
          unawaited(
            deleteCompleted.then((succeeded) {
              if (succeeded || !mounted) return;
              if (editTarget.source ==
                  TopicBookmarkTargetSource.routeFallback) {
                _fallbackBookmarkId = prevFallbackId;
                _fallbackBookmarkName = prevFallbackName;
                _fallbackBookmarkReminderAt = prevFallbackReminderAt;
                _fallbackBookmarkableType = prevFallbackType;
              }
              if (editTarget.postId != null) {
                notifier.restorePostBookmarkLocally(
                  targetPost,
                  previousTopicBookmarked: prevTopicBookmarked,
                );
              } else {
                notifier.restoreTopicBookmarkLocally(
                  bookmarked: prevTopicBookmarked,
                  bookmarkId: prevId,
                  bookmarkName: prevName,
                  bookmarkReminderAt: prevReminderAt,
                );
              }
            }),
          );
        }
      } else if (targetPost != null) {
        notifier.updatePost(
          targetPost.copyWith(
            bookmarked: true,
            bookmarkId: editTarget.bookmarkId,
            bookmarkName: result.name,
            clearBookmarkName: result.name == null,
            bookmarkReminderAt: result.reminderAt,
            clearBookmarkReminderAt: result.reminderAt == null,
          ),
        );
      } else if (editTarget.postId != null) {
        // 帖子还未加载到详情页（如长楼跨度跳转）但服务端已写入新数据，
        // 拉取最新 post 状态，保证后续滚动到该楼时显示正确。
        notifier.refreshPost(editTarget.postId!, preserveCooked: true);
      }
      return;
    }

    if (detail.bookmarked) {
      writeBookmarkEditTrace(
        level: 'error',
        phase: 'bookmark_id_missing',
        traceId: resolvedTraceId,
        source: source,
        message: '话题已书签但未解析到可编辑的书签目标',
        topicId: widget.topicId,
        bookmarkName: detail.bookmarkName,
        initialName: _fallbackBookmarkName,
        bookmarked: detail.bookmarked,
        hasReminder: detail.bookmarkReminderAt != null,
      );
      return;
    }

    // 未书签 → 防重入 + 触觉反馈 + 乐观高亮，创建书签后弹出编辑 BottomSheet
    if (_isBookmarking) return;
    _isBookmarking = true;
    HapticFeedback.lightImpact();
    // 在发起论坛书签请求前固定原账号上下文，避免请求期间切号误触发新账号自动同步
    final bookmarkAccountContext = NotionBookmarkAutoSync.captureAccountContext(
      ref,
    );

    final int newBookmarkId;
    try {
      newBookmarkId = await notifier.addTopicBookmark();
    } on DioException catch (e) {
      // 网络错误的 toast 已由 ErrorInterceptor 对 POST/PUT/DELETE 默认弹出，
      // 这里只补记 trace 方便事后排障与其它分支保持一致。
      writeBookmarkEditTrace(
        level: 'error',
        phase: 'bookmark_create_dio_error',
        traceId: resolvedTraceId,
        source: source,
        message: '详情页新建书签失败',
        topicId: detail.id,
        error: e,
      );
      return;
    } catch (e, s) {
      writeBookmarkEditTrace(
        level: 'error',
        phase: 'bookmark_create_throw',
        traceId: resolvedTraceId,
        source: source,
        message: '详情页新建书签抛出异常',
        topicId: detail.id,
        error: e,
        stackTrace: s,
      );
      if (mounted &&
          NotionBookmarkAutoSync.isAccountContextValid(
            ref,
            bookmarkAccountContext,
          )) {
        AppErrorHandler.handleUnexpected(e, s);
      }
      return;
    } finally {
      _isBookmarking = false;
    }

    if (!mounted ||
        !NotionBookmarkAutoSync.isAccountContextValid(
          ref,
          bookmarkAccountContext,
        )) {
      return;
    }

    // 触发云端书签跟随同步（若用户开启）：复用当前内存中的 detail，避免重复拉详情
    unawaited(
      NotionBookmarkAutoSync.tryTriggerTopic(
        ref: ref,
        topicId: widget.topicId,
        detail: detail,
        accountContext: bookmarkAccountContext,
      ),
    );

    writeBookmarkEditTrace(
      phase: 'bookmark_created',
      traceId: resolvedTraceId,
      source: source,
      message: '详情页已新建书签',
      topicId: widget.topicId,
      bookmarkId: newBookmarkId,
      bookmarked: true,
    );

    // 不再自动弹出编辑面板，改为顶部胶囊 Toast 带「编辑」按钮按需打开
    ToastService.show(
      S.current.common_bookmarkAdded,
      type: ToastType.success,
      actionLabel: S.current.common_edit,
      onAction: () => unawaited(
        _openCreatedTopicBookmarkSheet(
          notifier: notifier,
          bookmarkId: newBookmarkId,
          traceId: resolvedTraceId,
          source: source,
        ),
      ),
    );
  }

  Future<void> _openCreatedTopicBookmarkSheet({
    required TopicDetailNotifier notifier,
    required int bookmarkId,
    required String traceId,
    required String source,
  }) async {
    if (!mounted) return;
    final latest = ref.read(topicDetailProvider(_params)).value;
    if (latest == null || latest.bookmarkId != bookmarkId) return;

    try {
      final result = await showBookmarkEditSheetWithCachedNames(
        context,
        ref,
        bookmarkId: bookmarkId,
        initialName: latest.bookmarkName,
        initialReminderAt: latest.bookmarkReminderAt,
        traceId: traceId,
        source: source,
        topicId: widget.topicId,
      );
      if (result == null || !mounted) return;

      if (result.deleted) {
        final prevBookmarked = latest.bookmarked;
        final prevName = latest.bookmarkName;
        final prevReminderAt = latest.bookmarkReminderAt;
        notifier.clearTopicBookmarkLocally();
        final deleteCompleted = result.deleteCompleted;
        if (deleteCompleted != null) {
          unawaited(
            deleteCompleted.then((succeeded) {
              if (succeeded || !mounted) return;
              notifier.restoreTopicBookmarkLocally(
                bookmarked: prevBookmarked,
                bookmarkId: bookmarkId,
                bookmarkName: prevName,
                bookmarkReminderAt: prevReminderAt,
              );
            }),
          );
        }
      } else {
        notifier.updateTopicBookmarkMeta(
          name: result.name,
          clearName: result.name == null,
          reminderAt: result.reminderAt,
          clearReminderAt: result.reminderAt == null,
        );
      }
    } catch (e, s) {
      writeBookmarkEditTrace(
        level: 'error',
        phase: 'bookmark_create_throw',
        traceId: traceId,
        source: source,
        message: '详情页新建书签后编辑抛出异常',
        topicId: widget.topicId,
        error: e,
        stackTrace: s,
      );
      AppErrorHandler.handleUnexpected(e, s);
    }
  }

  void _handleReadLater() {
    toggleReadLater(ref, widget.topicId, _buildReadLaterItem);
  }

  ReadLaterItem _buildReadLaterItem() {
    final detail = ref.read(topicDetailProvider(_params)).value;
    final posts = detail?.postStream.posts;
    final postNumber =
        _resolvedViewportPostNumber ?? posts?.firstOrNull?.postNumber;
    // 目标楼层尚未加载时保留定位，避免把其他楼层的正文当成摘录。
    final anchor = posts?.where((p) => p.postNumber == postNumber).firstOrNull;
    return ReadLaterItem(
      topicId: widget.topicId,
      title: detail?.title ?? widget.initialTitle ?? '',
      scrollToPostNumber: postNumber,
      excerpt: anchor == null
          ? null
          : ReadLaterItem.excerptFromCooked(anchor.cooked),
      addedAt: DateTime.now(),
    );
  }

  void _handleVoteChanged(int newVoteCount, bool userVoted) {
    final params = _params;
    ref
        .read(topicDetailProvider(params).notifier)
        .updateTopicVote(newVoteCount, userVoted);
  }

  void _handleSharedIssueChanged(int newCount, bool userCreated) {
    final params = _params;
    ref
        .read(topicDetailProvider(params).notifier)
        .updateSharedIssue(newCount, userCreated);
  }

  void _handleSolutionChanged(int postId, bool accepted) {
    final params = _params;
    Post? sourcePost;
    if (_isNestedView) {
      // 树形帖子在独立 provider:同步盖章状态;帖子对象供平铺侧 banner 反查
      // (目标帖可能不在平铺加载窗口里)
      sourcePost = _findPostInNestedTree(postId);
      ref
          .read(nestedTopicProvider(_activeNestedParams).notifier)
          .updatePostSolution(postId, accepted);
    }
    sourcePost ??= ref
        .read(topicDetailProvider(params))
        .value
        ?.postStream
        .posts
        .where((p) => p.id == postId)
        .firstOrNull;
    ref
        .read(topicDetailProvider(params).notifier)
        .updatePostSolution(postId, accepted, sourcePost: sourcePost);
  }

  void _handleRefreshPost(int postId) {
    final params = _params;
    ref.read(topicDetailProvider(params).notifier).refreshPost(postId);
  }

  void _handleNotificationLevelChanged(
    TopicDetailNotifier notifier,
    TopicNotificationLevel level,
  ) async {
    try {
      await notifier.updateNotificationLevel(level);
      if (mounted) {
        ToastService.showSuccess(S.current.topicDetail_setToLevel(level.label));
      }
    } on DioException catch (e) {
      // 网络错误已由 ErrorInterceptor 处理
      debugPrint('[TopicDetail] 更新订阅级别失败: $e');
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    }
  }

  /// 标记话题为未读并退出话题页(对齐官方 deferTopic 链路:
  /// 1. abandon 阅读追踪——丢弃未上报的 timings,并抑制在途请求的
  ///    onTimingsSent 回调,否则本地积攒的阅读时间会立刻把话题标回已读;
  /// 2. DELETE /t/:id/timings(带 last=1 回退一层;[all] 时不带,
  ///    服务端删全部 PostTiming + TopicUser,话题回 NEW 态从头读);
  /// 3. 本地 tracking + 已挂载的列表 provider 两头显式回退游标
  ///    (双游标单调合并只认前进方向,回退必须直写);
  /// 4. 离开话题页(留在页内继续滚动会立即重新上报已读)。
  Future<void> _handleMarkUnread(TopicDetail detail, {bool all = false}) async {
    _screenTrack.abandon();
    try {
      await ref
          .read(discourseServiceProvider)
          .markTopicUnread(widget.topicId, all: all);
    } on DioException catch (e) {
      debugPrint('[TopicDetail] 标记未读失败: ${e.response?.statusCode}');
      // 恢复追踪,页面还在
      if (mounted && _controller.trackEnabled) {
        _screenTrack.start(widget.topicId);
      }
      return;
    } catch (e, s) {
      if (mounted && _controller.trackEnabled) {
        _screenTrack.start(widget.topicId);
      }
      AppErrorHandler.handleUnexpected(e, s);
      return;
    }

    if (!mounted) return;

    // 服务端回退基准:优先 highest_post_number(与 destroy_last_for 同
    // 口径,含小动作楼层),缺失时退回 postsCount
    final highest = detail.highestPostNumber > 0
        ? detail.highestPostNumber
        : detail.postsCount;
    final container = _providerContainer;
    container
        .read(topicTrackingStateProvider.notifier)
        .markTopicUnread(
          widget.topicId,
          highestPostNumber: highest,
          categoryId: detail.categoryId,
          notificationLevel: detail.notificationLevel.value,
          all: all,
        );
    // 只回写已挂载的列表 provider(与 onTimingsSent 同一取用纪律:
    // 绝不为本地字段更新触发未打开分类的网络初始化)
    final pinnedIds = container.read(pinnedCategoriesProvider);
    for (final categoryId in [null, ...pinnedIds]) {
      final provider = topicListProvider(categoryId);
      if (!container.exists(provider)) continue;
      container.read(provider.notifier).markUnread(widget.topicId, all: all);
    }

    ToastService.showSuccess(S.current.topicDetail_markUnreadSuccess);
    // 直接离开话题页(不走 _handleCloseShortcut:搜索态下它只退搜索)。
    // 嵌入模式语义同 ESC:压栈时 pop 一层,基础层清空右栏回空态。
    if (widget.embeddedMode) {
      widget.onEmbeddedBack?.call();
    } else {
      unawaited(Navigator.of(context).maybePop());
    }
  }

  void _shareTopic() {
    final user = ref.read(currentUserProvider).value;
    final username = user?.username ?? '';
    final prefs = ref.read(preferencesProvider);
    final url = ShareUtils.buildShareUrl(
      path: '/t/topic/${widget.topicId}',
      username: username,
      anonymousShare: prefs.anonymousShare,
    );
    SharePlus.instance.share(ShareParams(text: url));
  }

  Future<void> _openInBrowser() async {
    final user = ref.read(currentUserProvider).value;
    final username = user?.username ?? '';
    final prefs = ref.read(preferencesProvider);
    final url = ShareUtils.buildShareUrl(
      path: '/t/topic/${widget.topicId}',
      username: username,
      anonymousShare: prefs.anonymousShare,
    );

    final success = await launchInExternalBrowser(url);
    if (!success && mounted) {
      ToastService.showError(S.current.topicDetail_cannotOpenBrowser);
    }
  }

  void _shareAsImage() {
    if (_selectingForShare || !mounted) return;
    SelectionCoordinator.instance.clearActive();
    if (_isOverlayVisibleNotifier.value) _toggleExpandedHeader();
    setState(() => _selectingForShare = true);
  }

  void _sharePostAsImage(Post post) {
    if (!mounted) return;
    if (!canSharePost(
      post,
      ref.read(preferencesProvider).normalizedBlockedUsernames,
    )) {
      ToastService.showInfo(context.l10n.share_postUnavailable);
      return;
    }
    _shareAsImage();
    if (!_shareSelection.contains(post)) _shareSelection.toggle(post);
  }

  void _cancelShareSelection() {
    setState(() => _selectingForShare = false);
    _shareSelection.clear();
  }

  Future<void> _shareFirstPostAsImage() async {
    if (!_selectingForShare || _shareSelection.posts.isNotEmpty) return;
    final params = _params;
    final detail = ref.read(topicDetailProvider(params)).value;
    if (detail == null || detail.isPrivateMessage) return;

    // 筛选后列表首项未必是主帖。只按真实楼号查找，不切换阅读窗口。
    final nested = _isNestedView
        ? ref.read(nestedTopicProvider(_activeNestedParams)).value
        : null;
    var post =
        nested?.opPost ??
        detail.postStream.posts.where((p) => p.postNumber == 1).firstOrNull;
    if (post == null) {
      try {
        post = await _shareSelection.loadFirstPost(
          () => ref
              .read(discourseServiceProvider)
              .getPostByNumber(params.topicId, 1),
        );
      } catch (_) {
        if (mounted && _selectingForShare && _params == params) {
          ToastService.showError(context.l10n.share_getPostFailed);
        }
        return;
      }
      if (!mounted ||
          post == null ||
          _params != params ||
          !_selectingForShare ||
          !_isParentActive ||
          _route?.isCurrent == false) {
        return;
      }
    }
    if (post.postNumber != 1 ||
        !canSharePost(
          post,
          ref.read(preferencesProvider).normalizedBlockedUsernames,
        )) {
      ToastService.showInfo(context.l10n.share_postUnavailable);
      return;
    }
    _shareSelection.toggle(post);
    await _generateShareImage();
  }

  Future<void> _generateShareImage() async {
    final detail = ref.read(topicDetailProvider(_params)).value;
    if (detail == null) return;
    final blocked = ref.read(preferencesProvider).normalizedBlockedUsernames;
    _shareSelection.refresh(detail.postStream.posts, blocked);
    if (_isNestedView) {
      final tree = ref.read(nestedTopicProvider(_activeNestedParams)).value;
      if (tree != null) {
        Iterable<Post> loadedPosts() sync* {
          if (tree.opPost case final op?) yield op;
          final pending = [...tree.roots, ?tree.contextChain];
          while (pending.isNotEmpty) {
            final node = pending.removeLast();
            yield node.post;
            pending.addAll(node.children);
          }
        }

        _shareSelection.refresh(loadedPosts(), blocked);
      }
    }
    final posts = _shareSelection.snapshot();
    if (posts.isEmpty) {
      ToastService.showInfo(context.l10n.share_postUnavailable);
      return;
    }
    final done = await ShareImagePreview.show(context, detail, posts: posts);
    if (mounted && done == true) _cancelShareSelection();
  }

  Post? _currentShortcutPost() {
    final detail = ref.read(topicDetailProvider(_params)).value;
    final posts = detail?.postStream.posts;
    if (posts == null || posts.isEmpty) return null;

    final currentPostNumber = _resolvedShortcutPostNumber;
    if (currentPostNumber == null) return posts.first;

    Post? nearestPost;
    int? nearestDistance;
    for (final post in posts) {
      final distance = (post.postNumber - currentPostNumber).abs();
      if (nearestDistance == null || distance < nearestDistance) {
        nearestPost = post;
        nearestDistance = distance;
      }
    }

    return nearestPost ?? posts.first;
  }

  Post? _currentReplyTargetPost() {
    final post = _currentShortcutPost();
    if (post == null || post.postNumber == 1) return null;
    return post;
  }

  /// 回复发出后:并入帖子流并滚到新帖,不在当前窗口时给可跳转的提示
  void _afterReplyPosted(Post newPost, bool wasAtBottom) {
    _updateNestedViewAfterReply(newPost);
    final addedToView = ref
        .read(topicDetailProvider(_params).notifier)
        .addPost(newPost, wasAtBottom: wasAtBottom);
    if (addedToView) {
      _scrollAfterKeyboardDismiss(newPost.postNumber);
    } else {
      ToastService.show(
        S.current.post_replySent,
        type: ToastType.success,
        actionLabel: S.current.post_replySentAction,
        onAction: () => _scrollToPost(newPost.postNumber),
      );
    }
  }

  Future<void> _handleQuotePost(Post post) async {
    String markdown = '';
    final raw = await DiscourseService().getPostRaw(post.id);
    if (raw != null && raw.trim().isNotEmpty) {
      markdown = raw.trim();
    } else {
      markdown = HtmlToMarkdown.convert(post.cooked).trim();
    }

    if (markdown.isEmpty) return;
    if (!mounted) return;

    final quote = QuoteBuilder.build(
      markdown: markdown,
      displayName: post.name,
      username: post.username,
      postNumber: post.postNumber,
      topicId: widget.topicId,
    );

    await _handleReply(post, quote: quote);
  }

  Future<void> _togglePostLike(Post post) async {
    try {
      final result = await DiscourseService().toggleReaction(
        post.id,
        post.currentUserReaction?.id ?? 'heart',
      );
      if (!mounted) return;

      ref
          .read(topicDetailProvider(_params).notifier)
          .updatePostReaction(
            post.id,
            result['reactions'] as List<PostReaction>,
            result['currentUserReaction'] as PostReaction?,
          );
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    }
  }

  Future<void> _handlePostBookmark(Post post) async {
    final notifier = ref.read(topicDetailProvider(_params).notifier);
    final traceId = createBookmarkEditTraceId();

    if (post.bookmarked && post.bookmarkId != null) {
      writeBookmarkEditTrace(
        phase: 'post_bookmark_edit_request',
        traceId: traceId,
        source: 'topic_detail_post_action',
        message: '帖子级书签准备打开编辑面板',
        topicId: widget.topicId,
        postId: post.id,
        bookmarkId: post.bookmarkId,
        bookmarkName: post.bookmarkName,
        initialName: post.bookmarkName,
        bookmarked: post.bookmarked,
        hasReminder: post.bookmarkReminderAt != null,
      );
      final result = await showBookmarkEditSheetWithCachedNames(
        context,
        ref,
        bookmarkId: post.bookmarkId!,
        initialName: post.bookmarkName,
        initialReminderAt: post.bookmarkReminderAt,
        traceId: traceId,
        source: 'topic_detail_post_action',
        topicId: widget.topicId,
        postId: post.id,
      );
      if (result == null || !mounted) return;

      if (result.deleted) {
        final prevTopicBookmarked =
            ref.read(topicDetailProvider(_params)).value?.bookmarked ?? false;
        notifier.clearPostBookmarkLocally(post.id);
        final deleteCompleted = result.deleteCompleted;
        if (deleteCompleted != null) {
          unawaited(
            deleteCompleted.then((succeeded) {
              if (succeeded || !mounted) return;
              notifier.restorePostBookmarkLocally(
                post,
                previousTopicBookmarked: prevTopicBookmarked,
              );
            }),
          );
        }
      } else {
        notifier.updatePost(
          post.copyWith(
            bookmarked: true,
            bookmarkId: post.bookmarkId,
            bookmarkName: result.name,
            clearBookmarkName: result.name == null,
            bookmarkReminderAt: result.reminderAt,
            clearBookmarkReminderAt: result.reminderAt == null,
          ),
        );
      }
      return;
    }

    if (_isBookmarking) return;
    _isBookmarking = true;
    HapticFeedback.lightImpact();

    final prevTopicBookmarked =
        ref.read(topicDetailProvider(_params)).value?.bookmarked ?? false;
    final bookmarkAccountContext = NotionBookmarkAutoSync.captureAccountContext(
      ref,
    );
    notifier.updatePost(post.copyWith(bookmarked: true));

    final int bookmarkId;
    try {
      bookmarkId = await DiscourseService().bookmarkPost(post.id);
    } on DioException catch (_) {
      if (mounted &&
          NotionBookmarkAutoSync.isAccountContextValid(
            ref,
            bookmarkAccountContext,
          )) {
        notifier.restorePostBookmarkLocally(
          post,
          previousTopicBookmarked: prevTopicBookmarked,
        );
      }
      return;
    } catch (e, s) {
      if (mounted &&
          NotionBookmarkAutoSync.isAccountContextValid(
            ref,
            bookmarkAccountContext,
          )) {
        notifier.restorePostBookmarkLocally(
          post,
          previousTopicBookmarked: prevTopicBookmarked,
        );
        AppErrorHandler.handleUnexpected(e, s);
      }
      return;
    } finally {
      _isBookmarking = false;
    }

    if (!mounted ||
        !NotionBookmarkAutoSync.isAccountContextValid(
          ref,
          bookmarkAccountContext,
        )) {
      return;
    }

    final createdPost = post.copyWith(
      bookmarked: true,
      bookmarkId: bookmarkId,
      clearBookmarkName: true,
      clearBookmarkReminderAt: true,
    );
    notifier.updatePost(createdPost);

    unawaited(refreshBookmarkListCacheSilently(_providerContainer));
    unawaited(
      NotionBookmarkAutoSync.tryTriggerPost(
        ref: ref,
        topicId: widget.topicId,
        postId: post.id,
        detail: ref.read(topicDetailProvider(_params)).value,
        post: createdPost,
        accountContext: bookmarkAccountContext,
      ),
    );

    writeBookmarkEditTrace(
      phase: 'post_bookmark_created',
      traceId: traceId,
      source: 'topic_detail_post_action',
      message: '帖子级书签已创建',
      topicId: widget.topicId,
      postId: post.id,
      bookmarkId: bookmarkId,
      bookmarked: true,
    );

    ToastService.show(
      S.current.common_bookmarkAdded,
      type: ToastType.success,
      actionLabel: S.current.common_edit,
      onAction: () => unawaited(
        _openCreatedPostBookmarkSheet(
          notifier: notifier,
          postId: post.id,
          bookmarkId: bookmarkId,
          traceId: traceId,
        ),
      ),
    );
  }

  Future<void> _openCreatedPostBookmarkSheet({
    required TopicDetailNotifier notifier,
    required int postId,
    required int bookmarkId,
    required String traceId,
  }) async {
    if (!mounted) return;
    final latestDetail = ref.read(topicDetailProvider(_params)).value;
    final latestPost = latestDetail?.postStream.posts
        .where((p) => p.id == postId)
        .firstOrNull;
    if (latestPost == null || latestPost.bookmarkId != bookmarkId) return;

    try {
      final result = await showBookmarkEditSheetWithCachedNames(
        context,
        ref,
        bookmarkId: bookmarkId,
        initialName: latestPost.bookmarkName,
        initialReminderAt: latestPost.bookmarkReminderAt,
        traceId: traceId,
        source: 'topic_detail_post_action',
        topicId: widget.topicId,
        postId: postId,
      );
      if (result == null || !mounted) return;

      if (result.deleted) {
        final topicBookmarkedBeforeDelete =
            ref.read(topicDetailProvider(_params)).value?.bookmarked ?? false;
        notifier.clearPostBookmarkLocally(postId);
        final deleteCompleted = result.deleteCompleted;
        if (deleteCompleted != null) {
          unawaited(
            deleteCompleted.then((succeeded) {
              if (succeeded || !mounted) return;
              notifier.restorePostBookmarkLocally(
                latestPost,
                previousTopicBookmarked: topicBookmarkedBeforeDelete,
              );
            }),
          );
        }
      } else {
        notifier.updatePost(
          latestPost.copyWith(
            bookmarkName: result.name,
            clearBookmarkName: result.name == null,
            bookmarkReminderAt: result.reminderAt,
            clearBookmarkReminderAt: result.reminderAt == null,
          ),
        );
      }
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    }
  }

  void _sharePost(Post post) {
    final user = ref.read(currentUserProvider).value;
    final username = user?.username ?? '';
    final prefs = ref.read(preferencesProvider);
    final url = ShareUtils.buildShareUrl(
      path: '/t/topic/${widget.topicId}/${post.postNumber}',
      username: username,
      anonymousShare: prefs.anonymousShare,
    );
    SharePlus.instance.share(ShareParams(text: url));
  }

  void _showFlagPostSheet(Post post) {
    showAppBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: FluxSwatches.transparent,
      enableDrag: false, // 举报表单:禁止下滑误关丢失输入
      shortcutSurface: const ShortcutSurfaceConfig(
        id: ShortcutSurfaceIds.postFlag,
        triggerAction: ShortcutAction.flagPost,
      ),
      builder: (context) => PostFlagSheet(
        postId: post.id,
        postUsername: post.username,
        service: DiscourseService(),
        onSuccess: () => ToastService.showSuccess(S.current.post_flagSubmitted),
      ),
    );
  }

  Future<void> _showPrivateMessageMembers() async {
    final params = _params;
    final left = await showAppBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      enableDrag: false,
      backgroundColor: FluxSwatches.transparent,
      builder: (sheetContext) {
        _membersRoute = ModalRoute.of<bool>(sheetContext);
        return PrivateMessageMembersSheet(params: params);
      },
    );
    _membersRoute = null;
    if (left == true && mounted && widget.topicId == params.topicId) {
      _closeRemovedPrivateMessage();
    }
  }

  /// 归档 / 取消归档当前私信。
  ///
  /// 归档后这条私信已离开收件箱，留在页上会和列表状态打架，所以直接退回
  /// 列表（同官方 toggleArchiveMessage 的 backToInbox）；取消归档是「捞回来
  /// 继续看」，留在原页只给个提示。
  Future<void> _handleToggleArchiveMessage(
    TopicDetailNotifier notifier,
  ) async {
    if (_isTogglingArchiveMessage) return;

    final detail = ref.read(topicDetailProvider(_params)).value;
    if (detail == null || !detail.isPrivateMessage) return;

    setState(() => _isTogglingArchiveMessage = true);
    try {
      final archived = await notifier.toggleArchivePrivateMessage();
      if (!mounted) return;

      _invalidatePrivateMessageLists();
      if (archived) {
        ToastService.showSuccess(context.l10n.topicDetail_messageArchived);
        _leaveTopicPage();
      } else {
        ToastService.showSuccess(context.l10n.topicDetail_messageMovedToInbox);
      }
    } catch (error) {
      if (mounted) {
        ToastService.showError(context.l10n.common_operationFailed('$error'));
      }
    } finally {
      if (mounted) {
        setState(() => _isTogglingArchiveMessage = false);
      }
    }
  }

  Future<void> _handleDeletePost(Post post) async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      shortcutSurface: const ShortcutSurfaceConfig(
        id: ShortcutSurfaceIds.postDeleteConfirm,
        triggerAction: ShortcutAction.deletePost,
      ),
      builder: (ctx) => FluxAlertDialog(
        title: Text(context.l10n.post_deleteReplyTitle),
        content: Text(context.l10n.post_deleteReplyConfirm),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(context.l10n.common_cancel),
          ),
          FluxButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: FluxButtonStyle.fixed(
              backgroundColor: FluxTheme.of(ctx).colorScheme.error,
            ),
            child: Text(context.l10n.common_delete),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    try {
      await DiscourseService().deletePost(post.id);
      if (!mounted) return;

      ref.read(topicDetailProvider(_params).notifier).markPostDeleted(post.id);
      ToastService.showSuccess(context.l10n.common_deleted);
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    }
  }

  void _showJumpToPostDialog() {
    final detail = ref.read(topicDetailProvider(_params)).value;
    if (detail == null) return;

    final controller = TextEditingController(
      text: _resolvedShortcutPostNumber?.toString() ?? '',
    );

    showAppDialog(
      context: context,
      shortcutSurface: const ShortcutSurfaceConfig(
        id: ShortcutSurfaceIds.topicJumpToPost,
        triggerAction: ShortcutAction.jumpToPost,
        repeatBehavior: ShortcutSurfaceRepeatBehavior.toggle,
      ),
      builder: (context) => FluxAlertDialog(
        scrollable: true,
        title: Text(context.l10n.topic_jump),
        content: FluxTextField(
          controller: controller,
          autofocus: true,
          keyboardType: TextInputType.number,
          decoration: FluxInputDecoration(
            labelText: context.l10n.topic_currentFloor,
            hintText: '1 - ${detail.postsCount}',
          ),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(context),
            child: Text(context.l10n.common_cancel),
          ),
          FluxButton(
            onPressed: () {
              final postNumber = int.tryParse(controller.text.trim());
              Navigator.pop(context);
              if (postNumber != null && postNumber > 0) {
                unawaited(
                  _jumpToPostInTopic(
                    postNumber.clamp(1, detail.postsCount),
                    coalesceExplore: true,
                  ),
                );
              }
            },
            child: Text(context.l10n.topic_jump),
          ),
        ],
      ),
    );
  }

  Future<void> _jumpToUnreadPost() async {
    final detail = ref.read(topicDetailProvider(_params)).value;
    if (detail == null || detail.postsCount <= 0) return;

    var maxReadPostNumber = detail.lastReadPostNumber ?? 0;
    for (final postNumber in _lastReadPostNumbers) {
      if (postNumber > maxReadPostNumber) {
        maxReadPostNumber = postNumber;
      }
    }

    final targetLoadedPost = detail.postStream.posts
        .where((post) => post.postNumber > maxReadPostNumber)
        .firstOrNull;
    final targetPostNumber =
        targetLoadedPost?.postNumber ??
        (maxReadPostNumber < detail.postsCount ? maxReadPostNumber + 1 : null);

    if (targetPostNumber != null) {
      await _jumpToPostInTopic(targetPostNumber);
    }
  }

  void _showExportSheet() {
    final params = _params;
    final detail = ref.read(topicDetailProvider(params)).value;
    if (detail == null) return;

    ExportSheet.show(context, detail);
  }

  /// 处理划词引用
  Future<void> _handleQuoteSelection(String selectedText, Post post) async {
    final codePayload = CodeSelectionContextTracker.instance.decodePayload(
      selectedText,
    );
    final plainSelectedText = codePayload?.text ?? selectedText;

    // 尝试从 HTML 提取对应片段并转为 Markdown
    String markdown;
    final htmlFragment = HtmlTextMapper.extractHtml(
      post.cooked,
      plainSelectedText,
    );
    if (htmlFragment != null) {
      markdown = HtmlToMarkdown.convert(htmlFragment);
      // 转换失败时降级为纯文本
      if (markdown.trim().isEmpty) {
        markdown = codePayload != null
            ? CodeSelectionContextTracker.instance.toMarkdown(
                plainSelectedText,
                context: codePayload.context,
              )
            : plainSelectedText;
      }
    } else if (codePayload != null) {
      markdown = CodeSelectionContextTracker.instance.toMarkdown(
        plainSelectedText,
        context: codePayload.context,
      );
    } else {
      // 映射失败，使用纯文本
      markdown = plainSelectedText;
    }

    // 构建引用格式
    final quote = QuoteBuilder.build(
      markdown: markdown,
      displayName: post.name,
      username: post.username,
      postNumber: post.postNumber,
      topicId: widget.topicId,
    );

    await _handleReply(post, quote: quote);
  }

  /// 处理图片引用（quote 已在 ImageContextMenu 中构建好）
  Future<void> _handleImageQuote(String quote, Post post) =>
      _handleReply(post, quote: quote);

  /// 当前活跃的嵌套视图 family 参数(context 定位模式带目标楼层)
  NestedTopicParams get _activeNestedParams => NestedTopicParams(
    instanceId: _instanceId,
    topicId: widget.topicId,
    targetPostNumber: _nestedTargetPostNumber,
  );

  /// 回复成功后更新嵌套视图
  void _updateNestedViewAfterReply(Post newPost) {
    if (!_isNestedView) return;
    ref
        .read(nestedTopicProvider(_activeNestedParams).notifier)
        .addNewPost(newPost, isOwnPost: true);
  }

  /// MessageBus created 事件：获取完整帖子数据并更新嵌套视图
  Future<void> _handleNestedCreated(int postId, int? userId) async {
    final nestedParams = _activeNestedParams;
    final nestedNotifier = ref.read(nestedTopicProvider(nestedParams).notifier);

    // 去重：如果已存在（自己回复时 _updateNestedViewAfterReply 可能已处理）
    final current = ref.read(nestedTopicProvider(nestedParams)).value;
    if (current == null) return;
    if (current.roots.any((n) => n.post.id == postId)) return;

    try {
      final post = await DiscourseService().getPost(postId);
      if (!mounted) return;

      final currentUser = ref.read(currentUserProvider).value;
      final isOwnPost = userId != null && userId == currentUser?.id;
      nestedNotifier.addNewPost(post, isOwnPost: isOwnPost);
    } catch (e) {
      debugPrint('[TopicDetail] _handleNestedCreated 失败: $e');
    }
  }

  /// 批量坍缩阈值:一批里需要逐帖网络刷新的帖子数超过它时,逐条回放
  /// 已没有意义 —— 典型场景是长时间挂后台回前台,msgbus 一次 poll 吐出
  /// 全部积压(热帖几十上百条),逐条 = N 个 /posts/{id} 请求 + N 轮整
  /// 列表重建的几秒卡顿,且逐条中间态早已过时。对齐 message bus 的
  /// reset 语义:一次整流刷新直接取最终态。实时场景一批(一个微任务
  /// 窗口)不同帖的网络类更新极少超过 2~3 条,不会误伤。
  static const _batchCollapseThreshold = 8;

  /// 一批 msgbus 帖子更新的统一入口:去重 → 坍缩判定 → 逐条分发。
  /// 来源两个:频道层微任务攒批(实时/积压)、滚停回放的冻结队列。
  void _handlePostUpdateBatch(
    TopicDetailNotifier notifier,
    List<PostUpdate> updates,
  ) {
    if (updates.isEmpty) return;
    final deduped = _dedupePostUpdates(updates);

    // 统计需要逐帖发网络请求(refreshPost 系)的不同帖子数
    final networkPostIds = <int>{};
    for (final u in deduped) {
      switch (u.type) {
        case TopicMessageType.revised:
        case TopicMessageType.rebaked:
        case TopicMessageType.acted:
        case TopicMessageType.deleted:
        case TopicMessageType.recovered:
        case TopicMessageType.policyChanged:
          networkPostIds.add(u.postId);
          break;
        case TopicMessageType.liked:
        case TopicMessageType.unliked:
          // likesCount 缺失时 updatePostLikes 会退化为 refreshPost
          if (u.likesCount == null) networkPostIds.add(u.postId);
          break;
        default:
          break;
      }
    }
    if (networkPostIds.length > _batchCollapseThreshold) {
      FrameJankMonitor.logEvent(
        'MSGBUS',
        '积压批量 ${updates.length} 条(${networkPostIds.length} 帖需刷新),'
            '坍缩为一次整流刷新',
      );
      // 旧积压全部作废:整流刷新拉回的就是最终态
      _deferredPostUpdates.clear();
      _handleReloadTopic(notifier, true);
      return;
    }

    for (final u in deduped) {
      _handlePostUpdate(notifier, u);
    }
  }

  /// 同帖同类型只留最后一条;boost 是增量事件,逐条保留
  List<PostUpdate> _dedupePostUpdates(List<PostUpdate> updates) {
    final result = <PostUpdate>[];
    final indexByKey = <String, int>{};
    for (final u in updates) {
      if (u.type == TopicMessageType.boostAdded ||
          u.type == TopicMessageType.boostRemoved) {
        result.add(u);
        continue;
      }
      final key = '${u.postId}:${u.type.name}';
      final existing = indexByKey[key];
      if (existing != null) {
        result[existing] = u;
      } else {
        indexByKey[key] = result.length;
        result.add(u);
      }
    }
    return result;
  }

  /// 处理帖子级别的 MessageBus 更新
  void _handlePostUpdate(TopicDetailNotifier notifier, PostUpdate update) {
    // 汇入性能诊断时间轴,定位"message bus 更新是否引发掉帧"
    FrameJankMonitor.logEvent(
      'MSGBUS',
      '${update.type.name} post=${update.postId}',
    );
    // 滚动/惯性滚动进行中,推迟"会改变帖子高度"的更新到滚停后应用:
    // 双向列表里 before-center 区任何帖子高度变化(新 reaction 行、
    // boost 气泡、编辑后内容增减)都会让锚点下方内容整体平移,视觉上
    // 就是滚动中突然"拉一下"(SCROLL-PROBE 抓到的 36~57px 回跳与
    // msgbus/typing 活跃期同窗)。created 不受影响(追加在流末尾,
    // 不在滚动路径上方);滚停后统一放行,交互延迟无感知。
    if (_isUserScrolling && update.type != TopicMessageType.created) {
      _deferredPostUpdates.add(update);
      return;
    }
    _applyPostUpdate(notifier, update);
  }

  bool get _isUserScrolling {
    final sc = _controller.scrollController;
    if (!sc.hasClients) return false;
    return sc.position.isScrollingNotifier.value;
  }

  /// 滚动停止后回放推迟的更新(去重与积压坍缩在批入口统一处理)
  void _flushDeferredPostUpdates(TopicDetailNotifier notifier) {
    if (_deferredPostUpdates.isEmpty) return;
    final batch = List<PostUpdate>.of(_deferredPostUpdates);
    _deferredPostUpdates.clear();
    _handlePostUpdateBatch(notifier, batch);
  }

  void _applyPostUpdate(TopicDetailNotifier notifier, PostUpdate update) {
    // 日程数据只随首帖返回。修改或删除回复里的最后一个日期时，
    // 服务端会删除日程，但不会再发 calendar_change。
    if (update.type == TopicMessageType.calendarChanged ||
        update.type == TopicMessageType.revised ||
        update.type == TopicMessageType.deleted ||
        update.type == TopicMessageType.destroyed) {
      final stream = ref.read(topicDetailProvider(_params)).value?.postStream;
      final first = stream?.posts.firstOrNull;
      if (first != null && first.postNumber == 1 &&
          (update.type == TopicMessageType.calendarChanged ||
           (first.id != update.postId && first.calendar?.entries.isNotEmpty == true))) {
        notifier.refreshPost(first.id, preserveCooked: true);
      }
    }
    switch (update.type) {
      case TopicMessageType.created:
        notifier.onNewPostCreated(update.postId);
        if (_isNestedView) {
          _handleNestedCreated(update.postId, update.userId);
        }
        break;
      case TopicMessageType.revised:
      case TopicMessageType.rebaked:
        notifier.refreshPost(update.postId, updatedAt: update.updatedAt);
        break;
      case TopicMessageType.acted:
        // 对齐 Discourse 官方 triggerChangedPost：acted 也传 updatedAt 做去重
        notifier.refreshPost(
          update.postId,
          preserveCooked: true,
          updatedAt: update.updatedAt,
        );
        break;
      case TopicMessageType.deleted:
        notifier.markPostDeleted(update.postId);
        break;
      case TopicMessageType.destroyed:
        notifier.removePost(update.postId);
        break;
      case TopicMessageType.recovered:
        notifier.markPostRecovered(update.postId);
        break;
      case TopicMessageType.liked:
      case TopicMessageType.unliked:
        notifier.updatePostLikes(update.postId, likesCount: update.likesCount);
        break;
      case TopicMessageType.boostAdded:
        if (update.boostData != null) {
          notifier.addBoostToPost(update.postId, update.boostData!);
        }
        break;
      case TopicMessageType.boostRemoved:
        if (update.boostId != null) {
          notifier.removeBoostFromPost(update.postId, update.boostId!);
        }
        break;
      case TopicMessageType.policyChanged:
        // policy 接受/撤销不改 post 内容，用 preserveCooked 避免重新跑 cook。
        // 不传 updatedAt：policy_change 服务端不会更新 post.updated_at。
        notifier.refreshPost(update.postId, preserveCooked: true);
        break;
      default:
        break;
    }
  }

  /// 处理 reload_topic 消息
  void _handleReloadTopic(TopicDetailNotifier notifier, bool refreshStream) {
    final anchor = _controller.getRefreshAnchorPostNumber(
      _resolvedViewportPostNumber,
    );
    if (refreshStream) {
      unawaited(_reloadStreamKeepingViewport(notifier, anchor));
    } else {
      notifier.reloadTopicMetadata();
    }
  }

  /// 整流刷新(reload_topic refresh_stream / 积压坍缩)落地后按锚点重定位。
  ///
  /// 与手动刷新 [_handleRefresh] 对齐，替换加载窗口时发起新的首帧
  /// 索引定位。state 落地与 prepareRefresh 的标脏在同一微任务链内，
  /// 列表重建按当前阅读楼层定位，避免沿用旧窗口的像素偏移。
  Future<void> _reloadStreamKeepingViewport(
    TopicDetailNotifier notifier,
    int anchor,
  ) async {
    final applied = await notifier.refreshWithPostNumber(anchor);
    if (!mounted || !applied || _controller.progressLoad.value != null) return;
    final updated = ref.read(topicDetailProvider(_params)).value;
    if (updated == null) return;
    // 刷新在途(网络往返)期间用户可能已继续滚动:落地时重取当前位置,
    // 仍在新窗口内就按新位置重锚,避免把用户拽回刷新前的楼层。
    final currentAnchor = _controller.getRefreshAnchorPostNumber(
      _resolvedViewportPostNumber,
    );
    final posts = updated.postStream.posts;
    final effectiveAnchor =
        posts.any((p) => p.postNumber == currentAnchor) ? currentAnchor : anchor;
    if (posts.any((p) => p.postNumber == effectiveAnchor)) {
      _controller.prepareRefresh(effectiveAnchor, skipHighlight: true);
    } else {
      _controller.clearJumpTarget();
    }
  }

  /// 切换嵌套视图
  void _toggleNestedView() {
    _cancelReadingJump();
    if (_isNestedView) {
      setState(() {
        _isNestedView = false;
        _nestedReadingSession.enabled = false;
        _nestedAutoEnabled = false;
        _nestedTargetPostNumber = null;
      });
      _scheduleCheckTitleVisibility();
      return;
    }
    // 四项互斥单选：进入树形视图时清掉内容/顶层筛选，保证同时只有一项生效。
    // （树形视图走独立的 nestedTopicProvider，取消筛选只把底层流恢复成未筛选。）
    final notifier = ref.read(topicDetailProvider(_params).notifier);
    final hadFilter =
        notifier.isSummaryMode ||
        notifier.isAuthorOnlyMode ||
        notifier.isTopLevelMode;
    setState(() {
      _isNestedView = true;
      _nestedReadingSession.enabled = true;
      // 手动切到树形视图时加载完整话题，不沿用进入平铺页时的初始跳转楼层进入局部上下文模式
      _nestedTargetPostNumber = null;
      _nestedReadingSession.contextTarget = null;
      // 手动开启:失败时显示错误页可重试,不做静默回落
      _nestedAutoEnabled = false;
    });
    if (hadFilter) {
      unawaited(notifier.cancelFilter());
    }
    _scheduleCheckTitleVisibility();
  }
}
