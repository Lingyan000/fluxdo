import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:positioned_sliver_list/positioned_sliver_list.dart';

import '../../l10n/s.dart';
import '../../utils/dialog_utils.dart';
import '../../models/topic.dart';
import '../../providers/discourse_providers.dart';
import '../../services/app_error_handler.dart';
import '../../services/discourse/discourse_service.dart';
import '../../services/screen_track.dart';
import '../../services/toast_service.dart';
import '../../utils/code_selection_context.dart';
import '../../utils/html_text_mapper.dart';
import '../../utils/html_to_markdown.dart';
import '../../utils/quote_builder.dart';
import '../common/positioned_stream_list.dart';


import '../../utils/fluxdo_render_callbacks.dart';
import 'post_item/quote_selection_helper.dart';
import 'post_item/render_parse_cache.dart';
import '../crypto/crypto_decrypt_sheet.dart';
import '../../services/crypto/crypto_cipher_format.dart';
import 'post_item/widgets/post_footer_section/post_footer_section.dart';
import 'post_item/widgets/post_header_section.dart';
import 'reply_sheet.dart';
import 'quote_navigation_scope.dart';
import 'small_action_item.dart';

typedef PostRepliesHandler = void Function(
  BuildContext sheetContext,
  Post? target, {
  String? initialContent,
  String? quote,
});

/// 弹层经由不同的楼层控件打开，在入栈前捕获所属话题的回复入口。
class TopicReplyScope extends InheritedWidget {
  const TopicReplyScope({
    super.key,
    required this.topicId,
    required this.onReply,
    required super.child,
  });

  final int topicId;
  final PostRepliesHandler onReply;

  @override
  bool updateShouldNotify(TopicReplyScope oldWidget) =>
      topicId != oldWidget.topicId || onReply != oldWidget.onReply;
}

/// 打开帖子递归回复弹框
void showPostRepliesSheet({
  required BuildContext context,
  required Post post,
  required int topicId,
  String? topicTitle,
  bool isPrivateMessageTopic = false,
  bool isPmWithNonHumanUser = false,
  void Function(int postNumber)? onJumpToPost,
}) {
  final scope = context.getInheritedWidgetOfExactType<TopicReplyScope>();
  showAppBottomSheet(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    backgroundColor: FluxSwatches.transparent,
    builder: (context) => _PostRepliesSheetContent(
      post: post,
      topicId: topicId,
      topicTitle: topicTitle,
      isPrivateMessageTopic: isPrivateMessageTopic,
      isPmWithNonHumanUser: isPmWithNonHumanUser,
      onJumpToPost: onJumpToPost,
      onReply: scope?.topicId == topicId ? scope?.onReply : null,
    ),
  );
}

class _PostRepliesSheetContent extends ConsumerStatefulWidget {
  final Post post;
  final int topicId;
  final String? topicTitle;
  final bool isPrivateMessageTopic;
  final bool isPmWithNonHumanUser;
  final void Function(int postNumber)? onJumpToPost;
  final PostRepliesHandler? onReply;

  const _PostRepliesSheetContent({
    required this.post,
    required this.topicId,
    this.topicTitle,
    this.isPrivateMessageTopic = false,
    this.isPmWithNonHumanUser = false,
    this.onJumpToPost,
    this.onReply,
  });

  @override
  ConsumerState<_PostRepliesSheetContent> createState() =>
      _PostRepliesSheetContentState();
}

class _PostRepliesSheetContentState
    extends ConsumerState<_PostRepliesSheetContent> {
  static const int _batchSize = 20;

  late final DiscourseService _service = ref.read(discourseServiceProvider);
  final ListController _listController = ListController();
  final List<Post> _replies = [];
  List<int> _allReplyIds = [];
  bool _isLoading = true;
  bool _isLoadingMore = false;
  String? _error;

  // 弹框内跳转高亮
  int? _highlightPostNumber;
  Timer? _highlightTimer;

  // 阅读时长上报
  late final ScreenTrack _screenTrack;
  final Set<int> _visiblePostNumbers = {};

  bool get _canLoadMore => _replies.length < _allReplyIds.length;
  bool get _isLoggedIn => ref.read(currentUserProvider).value != null;

  @override
  void initState() {
    super.initState();
    _screenTrack = ScreenTrack(
      _service,
      onTimingsSent: (topicId, postNumbers, highestSeen) {
        if (!mounted) return;
        // 更新会话已读状态，消除蓝点
        ref
            .read(topicSessionProvider(topicId).notifier)
            .markAsRead(postNumbers);
      },
    );
    if (_isLoggedIn) {
      _screenTrack.start(widget.topicId);
    }
    _loadInitial();
  }

  @override
  void dispose() {
    _screenTrack.stop();
    _highlightTimer?.cancel();
    _listController.dispose();
    super.dispose();
  }

  Future<void> _loadInitial() async {
    try {
      _allReplyIds = await _service.getPostReplyIds(widget.post.id);

      if (_allReplyIds.isEmpty) {
        final replies = await _service.getPostReplies(widget.post.id, after: 1);
        if (mounted) {
          setState(() {
            _replies.addAll(replies);
            _allReplyIds = replies.map((r) => r.id).toList();
            _isLoading = false;
          });
          _reportVisiblePosts();
        }
        return;
      }

      final firstBatch = _allReplyIds.take(_batchSize).toList();
      final postStream = await _service.getPosts(widget.topicId, firstBatch);
      if (mounted) {
        setState(() {
          _replies.addAll(postStream.posts);
          _isLoading = false;
        });
        _reportVisiblePosts();
      }
    } on DioException catch (_) {
      if (mounted) {
        setState(() {
          _error = S.current.error_networkRequestFailed;
          _isLoading = false;
        });
      }
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
      if (mounted) {
        setState(() {
          _error = e.toString();
          _isLoading = false;
        });
      }
    }
  }

  Future<void> _loadMore() async {
    if (_isLoadingMore || !_canLoadMore) return;
    setState(() => _isLoadingMore = true);
    try {
      final nextBatch = _allReplyIds
          .skip(_replies.length)
          .take(_batchSize)
          .toList();
      if (nextBatch.isNotEmpty) {
        final postStream = await _service.getPosts(widget.topicId, nextBatch);
        if (mounted) setState(() => _replies.addAll(postStream.posts));
      }
    } on DioException catch (_) {
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
    } finally {
      if (mounted) setState(() => _isLoadingMore = false);
    }
  }

  bool _isDirectReply(Post reply) {
    return reply.replyToPostNumber == widget.post.postNumber ||
        reply.replyToPostNumber == 0;
  }

  void _jumpToPost(int postNumber) {
    Navigator.of(context).pop();
    widget.onJumpToPost?.call(postNumber);
  }

  Future<void> _scrollToAndHighlight(int postNumber) async {
    if (!_listController.isAttached) return;
    final replyIndex = _replies.indexWhere(
      (post) => post.postNumber == postNumber,
    );
    if (postNumber != widget.post.postNumber && replyIndex < 0) return;
    await _listController.scrollToIndex(
      postNumber == widget.post.postNumber ? 0 : replyIndex + 2,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
    if (!mounted) return;
    _highlightTimer?.cancel();
    setState(() => _highlightPostNumber = postNumber);
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightPostNumber = null);
    });
  }

  void _handleReply(Post? post, {String? initialContent, String? quote}) {
    final replyToPost = post?.postNumber == 1 ? null : post;
    final onReply = widget.onReply;
    if (onReply != null) {
      onReply(
        context,
        replyToPost,
        initialContent: initialContent,
        quote: quote,
      );
      return;
    }
    showReplySheet(
      context: context,
      topicId: widget.topicId,
      replyToPost: replyToPost,
      initialContent: quote ?? initialContent,
      topicTitle: widget.topicTitle,
      isPrivateMessageTopic: widget.isPrivateMessageTopic,
      isPmWithNonHumanUser: widget.isPmWithNonHumanUser,
    );
  }

  /// 头像长按菜单「@用户」：新回复（不针对该楼）+ 预填 @username
  void _handleMention(String username) {
    _handleReply(null, initialContent: '@$username ');
  }

  void _handleQuoteSelection(String selectedText, Post post) {
    final codePayload = CodeSelectionContextTracker.instance.decodePayload(
      selectedText,
    );
    final plainSelectedText = codePayload?.text ?? selectedText;

    // 从 HTML 提取并转为 Markdown
    String markdown;
    final htmlFragment = HtmlTextMapper.extractHtml(
      post.cooked,
      plainSelectedText,
    );
    if (htmlFragment != null) {
      markdown = HtmlToMarkdown.convert(htmlFragment);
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
      markdown = plainSelectedText;
    }

    // 构建 Discourse 引用格式
    final quote = QuoteBuilder.build(
      markdown: markdown,
      displayName: (post.name?.isNotEmpty ?? false)
          ? post.name!
          : post.username,
      username: post.username,
      postNumber: post.postNumber,
      topicId: widget.topicId,
    );

    _handleReply(post, quote: quote);
  }

  /// 上报可见帖子用于阅读时长统计
  void _reportVisiblePosts() {
    if (!_isLoggedIn) return;
    final postNumbers = <int>{widget.post.postNumber};
    for (final reply in _replies) {
      postNumbers.add(reply.postNumber);
    }
    _visiblePostNumbers
      ..clear()
      ..addAll(postNumbers);
    _screenTrack.setOnscreen(_visiblePostNumbers);
    _screenTrack.scrolled();
  }

  bool _handleScrollNotification(ScrollNotification notification) {
    if (notification is ScrollUpdateNotification && _isLoggedIn) {
      _screenTrack.scrolled();
      _reportVisiblePosts();
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);

    return FluxResizableSheet.scrollable(
      initialSize: 0.7,
      showTitleDivider: true,
      title: Text('#${widget.post.postNumber} ${context.l10n.post_detail}'),
      builder: (context, scrollController) => widget.onJumpToPost == null
          ? _buildContent(context, theme, scrollController)
          : QuoteNavigationScope(
              topicId: widget.topicId,
              onJump: _jumpToPost,
              child: _buildContent(context, theme, scrollController),
            ),
    );
  }

  Widget _buildContent(
    BuildContext context,
    FluxThemeData theme,
    ScrollController scrollController,
  ) {
    if (_isLoading) {
      return FluxSheetPlaceholder(
        controller: scrollController,
        child: const FluxSpinner(),
      );
    }

    if (_error != null) {
      return FluxSheetPlaceholder(
        controller: scrollController,
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(_error!, style: theme.textTheme.bodyMedium),
              const SizedBox(height: 12),
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () {
                  setState(() {
                    _isLoading = true;
                    _error = null;
                  });
                  _loadInitial();
                },
                child: Text(S.current.common_retry),
              ),
            ],
          ),
        ),
      );
    }

    final hasReplies = _replies.isNotEmpty;
    // 帖子本身 + (有回复时: 分隔标题 + 回复列表 + 可能的加载更多)
    final itemCount =
        1 + (hasReplies ? 1 + _replies.length + (_canLoadMore ? 1 : 0) : 0);

    return NotificationListener<ScrollNotification>(
      onNotification: _handleScrollNotification,
      child: PositionedStreamList(
        scrollController: scrollController,
        listController: _listController,
        positionKey: widget.post.id,
        initialIndex: null,
        cacheExtent: 300,
        physics: const ScrollPhysics(),
        itemKeys: [
          'post-${widget.post.id}',
          if (hasReplies) ...[
            'replies-divider',
            for (final reply in _replies) 'post-${reply.id}',
            if (_canLoadMore) 'load-more',
          ],
        ],
        itemBuilder: (context, index) {
          final Widget child;
          if (index == 0) {
            child = _buildPostCard(theme, widget.post);
          } else if (index == 1) {
            child = _buildRepliesDivider(theme);
          } else if (index - 2 == _replies.length) {
            child = _buildLoadMore(theme);
          } else {
            final reply = _replies[index - 2];
            child = _isDirectReply(reply)
                ? _buildPostCard(theme, reply)
                : _buildNestedReplyCard(theme, reply);
          }
          return Padding(
            padding: EdgeInsets.fromLTRB(
              12,
              index == 0 ? 8 : 0,
              12,
              index == itemCount - 1 ? 16 : 0,
            ),
            child: child,
          );
        },
      ),
    );
  }

  /// 回复分隔标题
  Widget _buildRepliesDivider(FluxThemeData theme) {
    final totalCount = _allReplyIds.isNotEmpty
        ? _allReplyIds.length
        : widget.post.replyCount;
    return Padding(
      padding: const EdgeInsets.only(left: 4, top: 4, bottom: 8),
      child: Row(
        children: [
          Container(
            width: 3,
            height: 14,
            decoration: ShapeDecoration(
              color: theme.colorScheme.primary,
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(1.5),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text(
            S.current.post_relatedRepliesCount(totalCount),
            style: theme.textTheme.labelLarge?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
    );
  }

  /// 帖子卡片（当前帖子 & 直接回复共用）
  Widget _buildPostCard(FluxThemeData theme, Post post) {
    final isHighlighted = _highlightPostNumber == post.postNumber;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 300),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: ShapeDecoration(
        color: isHighlighted
            ? theme.colorScheme.primaryContainer.withValues(alpha: 0.3)
            : theme.colorScheme.surface,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
        ),
      ),
      child: _buildPostContent(post),
    );
  }

  /// 嵌套回复卡片（回复的回复，缩进 + 左边框）
  Widget _buildNestedReplyCard(FluxThemeData theme, Post reply) {
    final isHighlighted = _highlightPostNumber == reply.postNumber;
    return Padding(
      padding: const EdgeInsets.only(left: 20),
      child: ClipRSuperellipse(
        borderRadius: context.shapes.borderRadius(12),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 300),
          margin: const EdgeInsets.only(bottom: 8),
          padding: const EdgeInsets.symmetric(vertical: 8),
          decoration: BoxDecoration(
            color: isHighlighted
                ? theme.colorScheme.primaryContainer.withValues(alpha: 0.3)
                : theme.colorScheme.surface,
            border: Border(
              left: BorderSide(
                color: theme.colorScheme.primary.withValues(alpha: 0.3),
                width: 3,
              ),
            ),
          ),
          child: _buildPostContent(reply),
        ),
      ),
    );
  }

  /// 帖子内容：头部 + 正文（可引用） + 操作栏
  Widget _buildPostContent(Post post) {
    // 跟 post_item.dart / nested_post_card.dart 是各自独立的第三套渲染
    // 管线,同样的指定/取消指定等系统帖判断这里也要补一份,否则这个"查看
    // 回复"面板里系统帖照样会被当成能点赞/回复的普通帖子。
    if (post.postType == PostTypes.smallAction ||
        (post.actionCode?.isNotEmpty ?? false)) {
      return SmallActionItem(post: post, topicId: widget.topicId);
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        PostHeaderSection(
          post: post,
          topicId: widget.topicId,
          isTopicOwner: false,
          showStamp: false,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          onJumpToPost: _jumpToPost,
          disableReplyHistory: true,
          onReplyIndicatorTap: _scrollToAndHighlight,
          hideReplyToPostNumber: widget.post.postNumber,
          onMentionUser: _isLoggedIn ? _handleMention : null,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
          child: () {
            final parsed = RenderParseCache.shortPost(post);
            return FluxdoRenderCallbacks.forPost(
              post: post,
              topicId: widget.topicId,
              preprocessedCooked: parsed.preprocessed,
              parsedNodes: parsed.nodes,
            ).render(
              cookedHtml: parsed.preprocessed,
              parsedNodes: parsed.nodes,
              baseTextStyle: FluxTheme.of(context).textTheme.bodySmall
                  ?.copyWith(fontSize: 14, height: 1.5),
              compact: true,
              selectionEnabled: _isLoggedIn,
              onQuoteRequest: _isLoggedIn
                  ? (plainText) => _handleQuoteSelection(plainText, post)
                  : null,
              onCopyQuoteRequest: (plainText) =>
                  QuoteSelectionHelper.copyQuoteToClipboard(
                    selectedText: plainText,
                    post: post,
                    topicId: widget.topicId,
                  ),
              onCopyToast: () => ToastService.showSuccess(
                S.current.common_copiedToClipboard,
              ),
              onDecryptRequest: (plainText) => showCryptoDecryptSheet(
                context: context,
                initialCiphertext: plainText,
                onQuoteReply: _isLoggedIn
                    ? (plaintext) => _handleQuoteSelection(plaintext, post)
                    : null,
              ),
              decryptTextDetector: isDecryptableText,
            );
          }(),
        ),
        PostFooterSection(
          post: post,
          topicId: widget.topicId,
          topicHasAcceptedAnswer: false,
          acceptedAnswers: const [],
          padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
          // 楼层弹层里的回复统一进入完整编辑器。
          onReply: _isLoggedIn
              ? ({initialContent, forceFullEditor = false}) =>
                    _handleReply(post, initialContent: initialContent)
              : null,
          onEdit: null,
          onShareAsImage: null,
          onRefreshPost: null,
          onJumpToPost: _jumpToPost,
          onSolutionChanged: null,
          topicTitle: widget.topicTitle,
          isPrivateMessageTopic: widget.isPrivateMessageTopic,
          isPmWithNonHumanUser: widget.isPmWithNonHumanUser,
          hideRepliesButton: true,
          onShowPostDetail: () => _jumpToPost(post.postNumber),
          postDetailLabel: S.current.topic_jump,
        ),
      ],
    );
  }

  Widget _buildLoadMore(FluxThemeData theme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Center(
        child: FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: _isLoadingMore ? null : _loadMore,
          icon: _isLoadingMore
              ? const SizedBox(
                  width: 12,
                  height: 12,
                  child: FluxCircularProgress(size: 36, strokeWidth: 2),
                )
              : AppIcon(AppIcons.chevronDown, size: 16),
          style: FluxButtonStyle.fixed(density: FluxDensity.compact),
          child: Text(S.current.post_loadMoreReplies),
        ),
      ),
    );
  }
}
