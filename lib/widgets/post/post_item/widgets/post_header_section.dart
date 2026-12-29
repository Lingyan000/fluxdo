import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../models/topic.dart';
import '../../../../providers/discourse_providers.dart';
import '../../../../providers/preferences_provider.dart';

import 'package:dio/dio.dart';

import '../../../../services/app_error_handler.dart';
import '../../../../services/discourse/discourse_service.dart';
import '../../../../utils/frame_jank_monitor.dart';
import '../../../common/relative_time_text.dart';
import '../../inline_posts_scope.dart';
import '../../post_revision/edits_indicator.dart';
import '../../post_revision/revision_modal.dart';
import '../../small_action_item.dart';
import 'post_header.dart';
import 'post_reply_history.dart';
import 'post_stamp_painter.dart';

class PostHeaderSection extends ConsumerStatefulWidget {
  final Post post;
  final int topicId;
  final bool isTopicOwner;
  final bool showStamp;
  final EdgeInsetsGeometry padding;
  final void Function(int postNumber)? onJumpToPost;

  /// 禁用回复历史（弹框内使用时，显示用户名文本替代可点击操作）
  final bool disableReplyHistory;

  /// 自定义回复指示点击回调（优先于回复历史加载）
  final void Function(int postNumber)? onReplyIndicatorTap;

  /// 隐藏回复指示的目标帖子号（回复此帖时不显示指示器）
  final int? hideReplyToPostNumber;

  /// 弹幕开关：null = 不展示；true/false = 当前是否正在显示弹幕
  final bool? danmakuActive;
  final VoidCallback? onToggleDanmaku;

  /// wiki 帖 version==1 时点击编辑指示器进入编辑器的回调(由上层 PostItem 传入)。
  final VoidCallback? onEditWiki;

  /// 头像长按菜单「@用户」回调（null = 不可回复，菜单不显示该项）
  final void Function(String username)? onMentionUser;
  const PostHeaderSection({
    super.key,
    required this.post,
    required this.topicId,
    required this.isTopicOwner,
    required this.showStamp,
    required this.padding,
    required this.onJumpToPost,
    this.disableReplyHistory = false,
    this.onReplyIndicatorTap,
    this.hideReplyToPostNumber,
    this.danmakuActive,
    this.onToggleDanmaku,
    this.onEditWiki,
    this.onMentionUser,
  });

  @override
  ConsumerState<PostHeaderSection> createState() => _PostHeaderSectionState();
}

class _PostHeaderSectionState extends ConsumerState<PostHeaderSection> {
  final DiscourseService _service = DiscourseService();
  List<Post>? _replyHistory;
  final ValueNotifier<bool> _isLoadingReplyHistoryNotifier =
      ValueNotifier<bool>(false);
  final ValueNotifier<bool> _showReplyHistoryNotifier = ValueNotifier<bool>(
    false,
  );
  final ValueNotifier<Set<int>> _unfoldedParentIdsNotifier =
      ValueNotifier<Set<int>>(const {});
  Widget? _cachedAvatarWidget;
  int? _cachedPostId;
  bool? _cachedHasMention;
  FluxThemeData? _cachedAvatarThemeRaw;
  Object? _cachedAvatarThemeKey;

  /// 父帖快照存放处(页面级),State 随 sliver 回收后靠它恢复;
  /// 不在话题页内为 null,不保留
  InlinePostsStore? _inlineStore;

  /// 快照键。异步加载完成时 State 可能已卸载,不再经 widget 取
  late final int _postId = widget.post.id;

  @override
  void initState() {
    super.initState();
    if (!widget.disableReplyHistory) {
      _inlineStore = InlinePostsScope.maybeOf(context);
    }
    final snapshot = _inlineStore?.read(InlinePostsKind.parents, _postId);
    if (snapshot != null) {
      _replyHistory = snapshot.posts;
      _showReplyHistoryNotifier.value =
          snapshot.expanded && snapshot.posts.isNotEmpty;
      _unfoldedParentIdsNotifier.value = snapshot.unfoldedPostIds;
    }
    _showReplyHistoryNotifier.addListener(_saveReplyHistorySnapshot);
    _unfoldedParentIdsNotifier.addListener(_saveReplyHistorySnapshot);
  }

  void _saveReplyHistorySnapshot({bool? expanded}) {
    final history = _replyHistory;
    if (history == null) return;
    _inlineStore?.save(
      InlinePostsKind.parents,
      _postId,
      posts: history,
      expanded: expanded ?? _showReplyHistoryNotifier.value,
      unfoldedPostIds: _unfoldedParentIdsNotifier.value,
    );
  }

  @override
  void dispose() {
    _isLoadingReplyHistoryNotifier.dispose();
    _showReplyHistoryNotifier.dispose();
    _unfoldedParentIdsNotifier.dispose();
    super.dispose();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _rebuildAvatarIfNeeded();
  }

  @override
  void didUpdateWidget(PostHeaderSection oldWidget) {
    super.didUpdateWidget(oldWidget);
    // didChangeDependencies 不保证在普通父 build 时触发，
    // 这里兜住回调 null/非 null 切换（如登录态变化）导致的缓存过期
    _rebuildAvatarIfNeeded();
  }

  void _rebuildAvatarIfNeeded() {
    final hasMention = widget.onMentionUser != null;
    final theme = FluxTheme.of(context);
    var themeChanged = false;
    if (!identical(_cachedAvatarThemeRaw, theme)) {
      final nextKey = (
        theme.brightness,
        theme.colorScheme,
        theme.textTheme.labelSmall,
      );
      _cachedAvatarThemeRaw = theme;
      if (_cachedAvatarThemeKey != nextKey) {
        _cachedAvatarThemeKey = nextKey;
        themeChanged = true;
      }
    }
    // theme 按值指纹进失效条件:深浅色切换必重建,同时避免 Theme.of 本地化
    // 缓存被挤出后产生同值新对象导致头像缓存误失效
    if (_cachedAvatarWidget == null ||
        _cachedPostId != widget.post.id ||
        _cachedHasMention != hasMention ||
        themeChanged) {
      _cachedAvatarWidget = PostAvatar(
        key: ValueKey('avatar-${widget.post.id}'),
        post: widget.post,
        theme: theme,
        topicId: widget.topicId,
        onMentionUser: widget.onMentionUser,
      );
      _cachedPostId = widget.post.id;
      _cachedHasMention = hasMention;
    }
  }

  Future<void> _toggleReplyHistory() async {
    if (_showReplyHistoryNotifier.value) {
      _showReplyHistoryNotifier.value = false;
      return;
    }

    if (_replyHistory != null) {
      _showReplyHistoryNotifier.value = true;
      return;
    }

    if (_isLoadingReplyHistoryNotifier.value) return;

    _isLoadingReplyHistoryNotifier.value = true;
    try {
      final history = await _service.getPostReplyHistory(widget.post.id);
      _replyHistory = history;
      if (!mounted) {
        // 加载期间滑出屏幕:按用户意图记为已展开,回来时直接恢复
        _saveReplyHistorySnapshot(expanded: history.isNotEmpty);
        return;
      }
      _isLoadingReplyHistoryNotifier.value = false;
      _showReplyHistoryNotifier.value = true;
    } on DioException catch (_) {
      // 网络错误已由 ErrorInterceptor 处理
      if (mounted) {
        _isLoadingReplyHistoryNotifier.value = false;
      }
    } catch (e, s) {
      AppErrorHandler.handleUnexpected(e, s);
      if (mounted) {
        _isLoadingReplyHistoryNotifier.value = false;
      }
    }
  }

  Widget _buildCompactBadge(
    BuildContext context,
    String text,
    Color backgroundColor,
    Color textColor,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
      decoration: ShapeDecoration(
        color: backgroundColor,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(4),
        ),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: textColor,
          fontSize: 10,
          fontWeight: FontWeight.w600,
          height: 1.1,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // 帖内构成归因:单帖首建 6~20ms 的大头在 header/footer/正文哪块,
    // 由本帧清单直接点名(监控关闭零开销)
    FrameJankMonitor.noteBuild('pHdr#${widget.post.postNumber}');
    final theme = FluxTheme.of(context);
    final post = widget.post;
    final currentUser = ref.read(currentUserProvider).value;
    final isOwnPost =
        currentUser != null && currentUser.username == post.username;
    final isWhisper = post.postType == PostTypes.whisper;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (widget.showStamp || post.canAcceptAnswer)
          Positioned(
            right: 20,
            top: 10,
            child: PostSolutionStamp(accepted: widget.showStamp),
          ),
        Padding(
          padding: widget.padding,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              PostHeader(
                post: post,
                topicId: widget.topicId,
                isTopicOwner: widget.isTopicOwner,
                isOwnPost: isOwnPost,
                isWhisper: isWhisper,
                cachedAvatarWidget: _cachedAvatarWidget!,
                isLoadingReplyHistoryNotifier: widget.disableReplyHistory
                    ? null
                    : _isLoadingReplyHistoryNotifier,
                onToggleReplyHistory: widget.disableReplyHistory
                    ? null
                    : _toggleReplyHistory,
                onReplyIndicatorTap:
                    widget.onReplyIndicatorTap != null &&
                        widget.post.replyToPostNumber > 0
                    ? () => widget.onReplyIndicatorTap!(
                        widget.post.replyToPostNumber,
                      )
                    : null,
                hideReplyIndicator:
                    widget.hideReplyToPostNumber != null &&
                    widget.post.replyToPostNumber ==
                        widget.hideReplyToPostNumber,
                danmakuActive: widget.danmakuActive,
                onToggleDanmaku: widget.onToggleDanmaku,
                buildCompactBadge: _buildCompactBadge,
                timeAndFloorWidget: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        if (post.showEditsIndicator) ...[
                          EditsIndicator(
                            post: post,
                            onShowHistory: () => showPostRevisionSheet(
                              context: context,
                              postId: post.id,
                            ),
                            onEnterEditor: widget.onEditWiki,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Stack(
                          clipBehavior: Clip.none,
                          children: [
                            RelativeTimeText(
                              dateTime: post.displayDate,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant
                                    .withValues(alpha: 0.8),
                                fontSize: 11,
                              ),
                            ),
                            Positioned(
                              right: -6,
                              top: -2,
                              child: Consumer(
                                builder: (context, ref, _) {
                                  // 只订阅"本帖是否已在会话内读过"这一位
                                  // 布尔:此前 watch 整个 session state,
                                  // 滚动阅读时 readPostNumbers 每变一次,
                                  // 所有在屏帖头的 Consumer 全部重建一次
                                  final isReadInSession = ref.watch(
                                    topicSessionProvider(widget.topicId).select(
                                      (s) => s.readPostNumbers.contains(
                                        widget.post.postNumber,
                                      ),
                                    ),
                                  );
                                  final show =
                                      !widget.post.read && !isReadInSession;

                                  return AnimatedOpacity(
                                    opacity: show ? 1.0 : 0.0,
                                    duration: const Duration(milliseconds: 500),
                                    curve: Curves.easeOut,
                                    child: Container(
                                      width: 6,
                                      height: 6,
                                      decoration: BoxDecoration(
                                        color: theme.colorScheme.primary,
                                        shape: BoxShape.circle,
                                        border: Border.all(
                                          color: theme.colorScheme.surface,
                                          width: 1,
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      '#${post.postNumber}',
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant.withValues(
                          alpha: 0.4,
                        ),
                        fontSize: 10,
                      ),
                    ),
                  ],
                ),
              ),
              ValueListenableBuilder<bool>(
                valueListenable: _showReplyHistoryNotifier,
                builder: (context, showReplyHistory, _) {
                  if (!showReplyHistory) return const SizedBox.shrink();
                  return PostReplyHistory(
                    replyHistory: _replyHistory,
                    unfoldedPostIdsNotifier: _unfoldedParentIdsNotifier,
                    onJumpToPost: widget.onJumpToPost,
                    contentFontScale: ref
                        .watch(preferencesProvider)
                        .contentFontScale,
                  );
                },
              ),
            ],
          ),
        ),
      ],
    );
  }
}
