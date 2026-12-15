import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show BlockNode;

import '../../l10n/s.dart';
import '../../models/nested_topic.dart';
import '../../models/nested_reading_position.dart';
import 'nested_reading_scope.dart';
import '../../models/topic.dart';
import '../../providers/nested_topic_provider.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/selected_topic_provider.dart';
import '../../providers/topic_session_provider.dart';
import '../../services/toast_service.dart';
import '../../utils/blocked_user_filter.dart';
import '../../utils/code_selection_context.dart';
import '../../utils/fluxdo_render_callbacks.dart';
import '../../utils/responsive.dart';
import '../../utils/time_utils.dart';
import '../post/post_item/quote_selection_helper.dart';
import '../post/post_item/render_parse_cache.dart';
import '../post/post_interaction_scope.dart';
import '../crypto/crypto_decrypt_sheet.dart';
import '../../services/crypto/crypto_cipher_format.dart';
import '../post/post_item/widgets/post_footer_section/post_footer_section.dart';
import '../post/post_item/widgets/post_stamp_painter.dart';
import '../post/post_signature_block.dart';
import '../post/post_typography.dart';
import '../post/small_action_item.dart';
import '../common/radial_long_press_menu.dart';
import '../common/smart_avatar.dart';
import '../share/share_post_selection.dart';
import '../user/avatar_action_menu.dart';
import 'nested_collapsed_bar.dart';
import 'nested_post_gutter.dart';
import 'nested_thread_sheet.dart';

/// 解析后的树形渲染风格（与用户配置 [NestedLineStyle] 对应）
enum _ResolvedNestedStyle {
  /// 时间线：根回复大头像 + 底缘楼层标签 + 粘性停靠 + 单路径极细圆弧支线
  timeline,

  /// 经典 L 形连接线：等大头像 + 精致圆角 L 支线
  lLine,

  /// 极简竖线：内联头像 + 超窄圆头竖线，保留最大正文宽度
  straight,
}

/// 按风格、层级与视口宽度计算的布局规格，集中收口避免各处硬编码错位。
@immutable
class _NestedLayoutMetrics {
  final _ResolvedNestedStyle style;
  final double avatarSize;
  final double gutterWidth;
  final double colGap;
  final double vGap;
  final double lineWidth;
  final double curveRadius;
  final double lineAvatarGap;
  final double trunkStartTop;
  final double headerToBodyGap;
  final double capsuleTopGap;
  final EdgeInsets rootPadding;

  const _NestedLayoutMetrics({
    required this.style,
    required this.avatarSize,
    required this.gutterWidth,
    required this.colGap,
    required this.vGap,
    required this.lineWidth,
    required this.curveRadius,
    required this.lineAvatarGap,
    required this.trunkStartTop,
    required this.headerToBodyGap,
    required this.capsuleTopGap,
    required this.rootPadding,
  });

  double get lineCenterX => gutterWidth / 2;
  double get childIndent => gutterWidth + colGap;
  double get railOffsetForChildren => gutterWidth / 2 + colGap;
  double get avatarCenterY => avatarSize / 2;
  bool get usesBranchConnector => style != _ResolvedNestedStyle.straight;

  static _NestedLayoutMetrics resolve({
    required _ResolvedNestedStyle style,
    required int depth,
    required bool isMobile,
  }) {
    final isRoot = depth == 0;
    return switch (style) {
      _ResolvedNestedStyle.timeline => _NestedLayoutMetrics(
        style: style,
        avatarSize: isRoot
            ? NestedPostAvatar.rootTimelineSize
            : NestedPostAvatar.childTimelineSize,
        gutterWidth: isRoot
            ? (isMobile ? 38.0 : 40.0)
            : NestedPostAvatar.childTimelineSize,
        colGap: isRoot ? (isMobile ? 8.0 : 10.0) : (isMobile ? 6.0 : 8.0),
        vGap: isMobile ? 12.0 : 14.0,
        lineWidth: 1.25,
        curveRadius: depth == 1 ? 11.0 : 9.0,
        lineAvatarGap: 4.0,
        // 根回复竖线从楼层胶囊底缘下方起画，子回复从 22dp 头像底缘下方起画
        trunkStartTop: isRoot ? 46.0 : 26.0,
        headerToBodyGap: isRoot ? 6.0 : 4.0,
        capsuleTopGap: 8.0,
        rootPadding: isMobile
            ? const EdgeInsets.fromLTRB(10, 16, 16, 16)
            : const EdgeInsets.fromLTRB(16, 16, 16, 16),
      ),
      _ResolvedNestedStyle.lLine => _NestedLayoutMetrics(
        style: style,
        avatarSize: NestedPostAvatar.size,
        gutterWidth: NestedPostAvatar.size,
        colGap: isMobile ? 6.0 : 8.0,
        vGap: isMobile ? 8.0 : 10.0,
        lineWidth: 1.5,
        curveRadius: 9.0,
        lineAvatarGap: 4.0,
        trunkStartTop: NestedPostAvatar.size + 4.0,
        headerToBodyGap: 3.0,
        capsuleTopGap: 8.0,
        rootPadding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
      ),
      _ResolvedNestedStyle.straight => _NestedLayoutMetrics(
        style: style,
        avatarSize: NestedPostAvatar.childTimelineSize,
        gutterWidth: 12.0,
        colGap: 6.0,
        vGap: 8.0,
        lineWidth: 1.5,
        curveRadius: 0.0,
        lineAvatarGap: 0.0,
        trunkStartTop: 4.0,
        headerToBodyGap: 4.0,
        capsuleTopGap: 8.0,
        rootPadding: const EdgeInsets.fromLTRB(12, 14, 16, 14),
      ),
    };
  }
}

/// 嵌套帖子卡片
///
/// 布局：无 IntrinsicHeight，用 Stack 叠加时间线 / 分支线与粘性根头像。
class NestedPostCard extends ConsumerStatefulWidget {
  final NestedNode node;
  final int topicId;
  final TopicDetail detail;
  final NestedTopicParams params;
  final int depth;
  final int maxDepth;
  final int? rootPostNumber;
  final bool isLastChild;
  final bool isLoggedIn;
  final Set<String> blockedUsernames;
  final void Function(Post? replyToPost, {String? initialContent}) onReply;
  final void Function(Post post) onEdit;
  final void Function(int postId) onRefreshPost;
  final void Function(int postNumber) onJumpToPost;
  final void Function(int postId, bool accepted)? onSolutionChanged;

  /// 划词引用（与平铺视图 PostItem 同链路;null 时选区 toolbar 自动降级只留复制）
  final void Function(String selectedText, Post post)? onQuoteSelection;

  /// 父节点竖线是否高亮
  final bool parentLineHighlighted;

  /// 父节点竖线中心到当前节点左边缘的水平距离（非根节点绘制圆弧支线用）
  final double? parentRailOffset;

  /// 展开/折叠状态存储（跨滚动回收保持状态）
  final Map<int, bool>? expansionState;

  /// context 定位模式的目标楼层:命中节点短暂高亮并挂载 [highlightKey]
  final int? highlightPostNumber;

  /// 命中 [highlightPostNumber] 的节点挂载此 key,供外层 ensureVisible 滚动定位
  final GlobalKey? highlightKey;

  const NestedPostCard({
    super.key,
    required this.node,
    required this.topicId,
    required this.detail,
    required this.params,
    required this.depth,
    this.maxDepth = 10,
    this.rootPostNumber,
    this.isLastChild = false,
    required this.isLoggedIn,
    required this.blockedUsernames,
    required this.onReply,
    required this.onEdit,
    required this.onRefreshPost,
    required this.onJumpToPost,
    this.onSolutionChanged,
    this.onQuoteSelection,
    this.parentLineHighlighted = false,
    this.parentRailOffset,
    this.expansionState,
    this.highlightPostNumber,
    this.highlightKey,
  });

  @override
  ConsumerState<NestedPostCard> createState() => _NestedPostCardState();
}

class _NestedPostCardState extends ConsumerState<NestedPostCard> {
  late bool _expanded;
  late bool _collapsed;
  late List<NestedNode> _children;

  /// 解决方案盖章状态(镜像平铺 PostItem._acceptedAnswer 模式:
  /// 菜单采纳/取消后由 footer 回调即时更新,provider 同步兜底重建一致性)
  late bool _acceptedAnswer;
  bool _isLoadingMore = false;
  bool _hasMore = false;
  int _page = 0;
  bool _depthLineHovered = false;
  NestedReadingScope? _reading;
  int _visibleChildCount = 3;
  final List<NestedNode> _pendingChildren = [];

  /// 正文解析产物 + 回调缓存：解析结果走全局 [RenderParseCache.shortPost]
  /// 跨挂载复用（滑出回收再滑回零重解析/零重排），回调按当前 (post, topicId)
  /// 独立持有，避免不同帖子上下文串用。
  Post? _cachedRenderPost;
  int? _cachedRenderTopicId;
  String? _cachedPreprocessedCooked;
  List<BlockNode>? _cachedParsedNodes;
  FluxdoRenderCallbacks? _cachedRenderCallbacks;

  ({String preprocessed, List<BlockNode> nodes, FluxdoRenderCallbacks callbacks})
  _renderDataFor(Post post) {
    if (identical(_cachedRenderPost, post) &&
        _cachedRenderTopicId == widget.topicId &&
        _cachedPreprocessedCooked != null &&
        _cachedParsedNodes != null &&
        _cachedRenderCallbacks != null) {
      return (
        preprocessed: _cachedPreprocessedCooked!,
        nodes: _cachedParsedNodes!,
        callbacks: _cachedRenderCallbacks!,
      );
    }
    final parsed = RenderParseCache.shortPost(post);
    final callbacks = FluxdoRenderCallbacks.forPost(
      post: post,
      topicId: widget.topicId,
      preprocessedCooked: parsed.preprocessed,
      parsedNodes: parsed.nodes,
    );
    _cachedRenderPost = post;
    _cachedRenderTopicId = widget.topicId;
    _cachedPreprocessedCooked = parsed.preprocessed;
    _cachedParsedNodes = parsed.nodes;
    _cachedRenderCallbacks = callbacks;
    return (
      preprocessed: parsed.preprocessed,
      nodes: parsed.nodes,
      callbacks: callbacks,
    );
  }

  /// 过滤结果缓存：visibleNestedNodes 递归复制整棵子树，开销不小；
  /// _children 只在明确的变更点（insert/addAll）改动，名单变化走
  /// didUpdateWidget，两处都手动失效即可安全复用
  List<NestedNode>? _visibleChildrenCache;

  List<NestedNode> get _visibleChildren => _visibleChildrenCache ??=
      BlockedUserFilter.visibleNestedNodes(_children, widget.blockedUsernames);

  @override
  void didUpdateWidget(covariant NestedPostCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    final expanded = widget.expansionState?[widget.node.post.postNumber];
    if (expanded != null && expanded != _expanded) {
      _expanded = expanded;
      _collapsed = false;
    }
    if (!identical(oldWidget.blockedUsernames, widget.blockedUsernames) ||
        !identical(oldWidget.node, widget.node)) {
      _visibleChildrenCache = null;
    }
    // provider 同步解决方案状态后(node 换新)回填盖章
    if (!identical(oldWidget.node, widget.node)) {
      final merged = mergeNestedNode(
        widget.node.copyWith(children: _children),
        widget.node,
      );
      _children = merged.children;
      _cacheBranch();
      _acceptedAnswer = widget.node.post.acceptedAnswer;
    }
  }

  @override
  void initState() {
    super.initState();
    _children = List.from(widget.node.children);
    _hasMore = widget.node.hasMoreChildren;
    _acceptedAnswer = widget.node.post.acceptedAnswer;
    // 从状态存储恢复，否则有预加载子节点就展开；收起时保留父帖并折叠成回复胶囊
    final cached = widget.expansionState?[widget.node.post.postNumber];
    if (cached != null) {
      _expanded = cached;
      _collapsed = false;
    } else {
      _expanded = _visibleChildren.isNotEmpty;
      _collapsed = false;
    }

    _listenChildCreated();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final reading = NestedReadingScope.maybeOf(context);
    if (identical(reading, _reading)) return;
    _reading = reading;
    final cached = reading?.session.branches[widget.node.post.postNumber];
    if (cached != null) {
      _children = mergeNestedNode(
        widget.node.copyWith(children: cached.children),
        widget.node,
      ).children;
      _hasMore = cached.hasMore;
      _page = cached.page;
      _visibleChildCount = cached.visibleCount;
      _pendingChildren
        ..clear()
        ..addAll(cached.pendingChildren);
      _visibleChildrenCache = null;
    }
    _cacheBranch();
  }

  void _cacheBranch() {
    _reading?.session.branches[widget.node.post.postNumber] = NestedBranchState(
      children: List.of(_children),
      hasMore: _hasMore,
      page: _page,
      visibleCount: _visibleChildCount,
      pendingChildren: List.of(_pendingChildren),
    );
  }

  void _listenChildCreated() {
    ref.listenManual(
      nestedTopicProvider(widget.params)
          .select((s) => s.value?.lastChildCreated),
      (previous, next) {
        if (next == null || next == previous) return;
        if (next.parentPostNumber != widget.node.post.postNumber) return;

        // 去重
        if (_children.any((n) => n.post.id == next.post.id)) return;

        if (!next.isOwnPost) {
          if (!_pendingChildren.any((node) => node.post.id == next.post.id)) {
            setState(() {
              _pendingChildren.add(NestedNode(post: next.post));
              _cacheBranch();
            });
          }
          return;
        }
        setState(() {
          if (_reading?.session.sort == 'new') {
            _children.insert(0, NestedNode(post: next.post));
          } else {
            _children.add(NestedNode(post: next.post));
          }
          _visibleChildCount = _children.length;
          _visibleChildrenCache = null;
          _expanded = true;
          _collapsed = false;
          widget.expansionState?[widget.node.post.postNumber] = true;
          _cacheBranch();
        });
      },
    );
  }

  bool get _hasReplies =>
      widget.node.directReplyCount > 0 || _visibleChildren.isNotEmpty;

  bool get _containsHighlight {
    bool contains(NestedNode node) =>
        node.post.postNumber == widget.highlightPostNumber ||
        node.children.any(contains);
    return widget.highlightPostNumber != null && contains(widget.node);
  }

  bool get _atMaxDepth =>
      !_containsHighlight && widget.depth >= widget.maxDepth;

  int get _replyCount {
    final c = widget.node.totalDescendantCount > 0
        ? widget.node.totalDescendantCount
        : widget.node.directReplyCount;
    return c > 0 ? c : _visibleChildren.length;
  }

  /// 收集前 3 位不重复的回复者头像，用于折叠回复胶囊。
  List<NestedReplierAvatar> _collectReplierAvatars() {
    final seen = <String>{};
    final result = <NestedReplierAvatar>[];
    void visit(List<NestedNode> nodes) {
      for (final child in nodes) {
        if (result.length >= 3) return;
        if (!child.isDeletedPlaceholder &&
            child.post.username.isNotEmpty &&
            seen.add(child.post.username)) {
          result.add((
            username: child.post.username,
            avatarTemplate: child.post.avatarTemplate,
          ));
        }
      }
      if (result.length < 3) {
        for (final child in nodes) {
          if (result.length >= 3) return;
          visit(child.children);
        }
      }
    }

    visit(_visibleChildren);
    return result;
  }

  void _expandReplies() {
    setState(() {
      _expanded = true;
      _collapsed = false;
      widget.expansionState?[widget.node.post.postNumber] = true;
    });
    if (_visibleChildren.isEmpty && widget.node.directReplyCount > 0) {
      _loadChildren();
    }
  }

  void _collapseReplies() {
    // 若收起超长分支时父帖顶部已经滚出视口上方，平滑带回父帖顶部避免迷路
    final top = _reading?.controller.topOf(widget.node.post.postNumber);
    if (top != null && top < 0) {
      final scrollable = Scrollable.maybeOf(context);
      if (scrollable != null && scrollable.position.hasPixels) {
        final target = (scrollable.position.pixels + top - 12).clamp(
          scrollable.position.minScrollExtent,
          scrollable.position.maxScrollExtent,
        );
        scrollable.position.animateTo(
          target,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      }
    }
    setState(() {
      _expanded = false;
      _collapsed = false;
      _depthLineHovered = false;
      widget.expansionState?[widget.node.post.postNumber] = false;
    });
  }

  void _toggleExpanded() {
    if (_expanded) {
      _collapseReplies();
    } else {
      _expandReplies();
    }
  }

  Future<void> _loadChildren() async {
    if (_isLoadingMore) return;
    setState(() => _isLoadingMore = true);
    try {
      final notifier = ref.read(nestedTopicProvider(widget.params).notifier);
      final response = await notifier.loadChildren(
        widget.node.post.postNumber,
        page: _page,
        depth: widget.depth + 1,
      );
      if (!mounted) return;
      setState(() {
        final ids = _children.map((node) => node.post.id).toSet();
        _children.addAll(
          response.children.where((node) => !ids.contains(node.post.id)),
        );
        _visibleChildCount = _children.length;
        _visibleChildrenCache = null;
        _hasMore = response.hasMore;
        _page = response.page + 1;
        _isLoadingMore = false;
        _cacheBranch();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _isLoadingMore = false);
    }
  }

  Color _resolveLineColor(
    ThemeData theme,
    _ResolvedNestedStyle style, {
    required bool highlighted,
  }) {
    if (highlighted) return context.emphasis.accent;
    final isDark = theme.brightness == Brightness.dark;
    return switch (style) {
      _ResolvedNestedStyle.timeline => theme.colorScheme.onSurface.withValues(
        alpha: isDark ? 0.18 : 0.14,
      ),
      _ResolvedNestedStyle.lLine => theme.colorScheme.outlineVariant.withValues(
        alpha: isDark ? 0.72 : 0.65,
      ),
      _ResolvedNestedStyle.straight => theme.colorScheme.onSurface.withValues(
        alpha: math.max(0.10, (isDark ? 0.24 : 0.20) - widget.depth * 0.025),
      ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final post = widget.node.post;
    final isRoot = widget.depth == 0;
    final lineStyle = ref.watch(
      preferencesProvider.select((p) => p.nestedLineStyle),
    );
    final isMobileViewport = Responsive.isMobile(context);
    final style = switch (lineStyle) {
      NestedLineStyle.auto => _ResolvedNestedStyle.timeline,
      NestedLineStyle.timeline => _ResolvedNestedStyle.timeline,
      NestedLineStyle.lLine => _ResolvedNestedStyle.lLine,
      NestedLineStyle.straight => _ResolvedNestedStyle.straight,
    };
    final metrics = _NestedLayoutMetrics.resolve(
      style: style,
      depth: widget.depth,
      isMobile: isMobileViewport,
    );

    final depthLineColor = _resolveLineColor(
      theme,
      style,
      highlighted: _depthLineHovered,
    );
    final connectorColor = _resolveLineColor(
      theme,
      style,
      highlighted: widget.parentLineHighlighted,
    );

    final bool isDeletedPlaceholder = widget.node.isDeletedPlaceholder;
    final bool isSmallAction =
        !isDeletedPlaceholder &&
        (post.postType == PostTypes.smallAction ||
            (post.actionCode?.isNotEmpty ?? false));

    final bool showContinueThread = _atMaxDepth && _hasReplies;
    final bool showChildren =
        !_atMaxDepth &&
        _expanded &&
        !_collapsed &&
        (_visibleChildren.isNotEmpty ||
            _isLoadingMore ||
            _hasMore ||
            _pendingChildren.isNotEmpty);
    final bool showExpandCapsule =
        !_atMaxDepth && !_expanded && !_collapsed && _hasReplies;
    // 只有真正展开了可见子节点时，才从当前头像下方引出主干竖线
    final bool showDepthLine =
        showChildren && _visibleChildren.isNotEmpty && !isDeletedPlaceholder;

    final bool useStickyRootBadge =
        isRoot &&
        style == _ResolvedNestedStyle.timeline &&
        !isDeletedPlaceholder &&
        !_collapsed;

    // 文章列在 Expanded 内取得扣除根卡片内边距与头像栏后的宽度。
    final Widget contentColumn = isDeletedPlaceholder
        ? _buildDeletedLabel(theme)
        : _collapsed
        ? NestedCollapsedBar(
            username: post.username,
            replyCount: _replyCount,
            onTap: _toggleExpanded,
          )
        : isSmallAction
        ? SmallActionItem(
            post: post,
            topicId: widget.topicId,
            onEdit: widget.isLoggedIn && post.canEdit
                ? () => widget.onEdit(post)
                : null,
          )
        : PostTypographyScope(
            child: Consumer(
              builder: (context, ref, _) => _buildArticle(
                context,
                theme,
                post,
                style: style,
                metrics: metrics,
                contentFontScale: ref.watch(
                  preferencesProvider.select((p) => p.contentFontScale),
                ),
                showInlineFloorNumber: !useStickyRootBadge,
              ),
            ),
          );

    // 主体行
    Widget mainRow;
    if (style == _ResolvedNestedStyle.straight) {
      // 极简竖线：窄竖线 gutter + 内联头像在 header
      mainRow = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (isDeletedPlaceholder)
            SizedBox(
              width: metrics.gutterWidth,
              child: Icon(
                Symbols.delete_rounded,
                size: 14,
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: 0.4,
                ),
              ),
            )
          else
            SizedBox(width: metrics.gutterWidth),
          SizedBox(width: metrics.colGap),
          Expanded(child: contentColumn),
        ],
      );
    } else {
      // 时间线 / 经典 L 形线：左侧头像列
      final Widget leadingGutter;
      if (isDeletedPlaceholder) {
        leadingGutter = SizedBox(
          width: metrics.gutterWidth,
          height: metrics.avatarSize,
          child: Center(
            child: Icon(
              Symbols.delete_rounded,
              size: 18,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
            ),
          ),
        );
      } else if (useStickyRootBadge) {
        // 粘性根头像画在 mainRow 的 Stack 上，此处留出等宽及最小高度槽位防短帖裁切
        leadingGutter = SizedBox(width: metrics.gutterWidth, height: 46);
      } else {
        leadingGutter = SizedBox(
          width: metrics.gutterWidth,
          child: Align(
            alignment: Alignment.topCenter,
            child: NestedPostAvatar(
              avatarTemplate: post.avatarTemplate,
              username: post.username,
              post: post,
              topicId: widget.topicId,
              avatarSize: metrics.avatarSize,
              onMentionUser: widget.isLoggedIn
                  ? (u) => widget.onReply(null, initialContent: '@$u ')
                  : null,
            ),
          ),
        );
      }

      mainRow = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          leadingGutter,
          SizedBox(width: metrics.colGap),
          Expanded(child: contentColumn),
        ],
      );

      // 主干竖线与粘性根头像均限定在 mainRow 区域：
      // - 竖线精确接到第一个子节点的圆弧起点，零叠色；
      // - 粘性根头像只在根回复正文滚过顶边时停靠，绝不会在正文滚走后的空白左侧悬空。
      if (showDepthLine || useStickyRootBadge) {
        mainRow = Stack(
          clipBehavior: Clip.none,
          children: [
            mainRow,
            if (showDepthLine)
              Positioned(
                left: metrics.lineCenterX - metrics.lineWidth / 2,
                top: metrics.trunkStartTop,
                bottom: 0,
                width: metrics.lineWidth,
                child: IgnorePointer(child: ColoredBox(color: depthLineColor)),
              ),
            if (useStickyRootBadge)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                width: metrics.gutterWidth,
                child: NestedStickyGutterBadge(
                  bottomGap: 4,
                  child: NestedRootFloorBadge(
                    post: post,
                    topicId: widget.topicId,
                    gutterWidth: metrics.gutterWidth,
                    onMentionUser: widget.isLoggedIn
                        ? (u) => widget.onReply(null, initialContent: '@$u ')
                        : null,
                  ),
                ),
              ),
          ],
        );
      }
    }

    final reading = _reading;
    if (reading != null) {
      mainRow = NestedPostAnchor(
        controller: reading.controller,
        postNumber: post.postNumber,
        rootPostNumber: widget.rootPostNumber ?? post.postNumber,
        trackRead: !_collapsed && !isDeletedPlaceholder,
        child: mainRow,
      );
    }

    Widget branchContent = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        mainRow,
        if (!showChildren && _pendingChildren.isNotEmpty)
          Padding(
            padding: EdgeInsets.only(left: metrics.childIndent, top: 4),
            child: _buildPendingChildrenButton(theme),
          ),
        if (showChildren)
          Padding(
            padding: EdgeInsets.only(left: metrics.childIndent),
            child: _buildChildren(theme, metrics: metrics),
          ),
        if (showExpandCapsule)
          Padding(
            padding: EdgeInsets.only(
              left: metrics.childIndent,
              top: metrics.capsuleTopGap,
            ),
            child: NestedRepliesCapsule(
              repliers: _collectReplierAvatars(),
              replyCount: _replyCount,
              isLoading: _isLoadingMore,
              onTap: _expandReplies,
            ),
          ),
        if (showContinueThread)
          Padding(
            padding: EdgeInsets.only(
              left: metrics.childIndent,
              top: metrics.capsuleTopGap,
            ),
            child: _buildContinueThread(theme),
          ),
      ],
    );

    final bool hasTargetBanner =
        widget.highlightPostNumber == post.postNumber &&
        reading?.targetBanner != null;
    final double railOffset =
        widget.parentRailOffset ?? metrics.railOffsetForChildren;

    if (style == _ResolvedNestedStyle.straight) {
      // 极简竖线：圆头柔化竖线贯穿展开态分支，留出上下微距避免粘连
      if (showDepthLine) {
        branchContent = Stack(
          children: [
            branchContent,
            Positioned(
              left: metrics.lineCenterX - metrics.lineWidth / 2,
              top: metrics.trunkStartTop,
              bottom: 4,
              width: metrics.lineWidth,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: depthLineColor,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(9999),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              child: MouseRegion(
                onEnter: (_) => setState(() => _depthLineHovered = true),
                onExit: (_) => setState(() => _depthLineHovered = false),
                cursor: SystemMouseCursors.click,
                child: GestureDetector(
                  onTap: _collapseReplies,
                  behavior: HitTestBehavior.translucent,
                  child: SizedBox(width: metrics.gutterWidth + metrics.colGap),
                ),
              ),
            ),
          ],
        );
      }
    } else {
      // 时间线 / 经典 L 形线：单路径圆弧支线 + 竖线点击收起区
      final bool needsStack = showDepthLine || !isRoot;
      if (needsStack) {
        final branchWidth = math.max(
          metrics.lineWidth,
          railOffset - metrics.lineAvatarGap + metrics.lineWidth / 2,
        );
        // 上方插有上下文提示条时，提示条段负责桥接 -vGap..0 的竖线，此处从 0 接续弯向子头像
        final double branchTopInset = hasTargetBanner ? 0.0 : metrics.vGap;
        branchContent = Stack(
          clipBehavior: Clip.none,
          children: [
            branchContent,
            if (showDepthLine)
              Positioned(
                left: 0,
                top: metrics.trunkStartTop,
                bottom: 0,
                child: MouseRegion(
                  onEnter: (_) => setState(() => _depthLineHovered = true),
                  onExit: (_) => setState(() => _depthLineHovered = false),
                  cursor: SystemMouseCursors.click,
                  child: GestureDetector(
                    onTap: _collapseReplies,
                    behavior: HitTestBehavior.translucent,
                    child: SizedBox(
                      width: metrics.gutterWidth + metrics.colGap,
                    ),
                  ),
                ),
              ),
            if (!isRoot)
              Positioned(
                left: -railOffset - metrics.lineWidth / 2,
                top: -branchTopInset,
                bottom: 0,
                width: branchWidth,
                child: IgnorePointer(
                  child: CustomPaint(
                    painter: _TreeBranchPainter(
                      color: connectorColor,
                      strokeWidth: metrics.lineWidth,
                      targetY: branchTopInset + metrics.avatarCenterY,
                      radius: metrics.curveRadius,
                      continueDown: !widget.isLastChild,
                    ),
                  ),
                ),
              ),
          ],
        );
      }
    }

    Widget card;
    if (hasTargetBanner) {
      Widget banner = reading!.targetBanner!;
      if (!isRoot && style != _ResolvedNestedStyle.straight) {
        // 补齐上下文提示条左侧的延续竖线，避免父主干到子分支之间出现断层
        banner = Stack(
          clipBehavior: Clip.none,
          children: [
            banner,
            Positioned(
              left: -railOffset - metrics.lineWidth / 2,
              top: -metrics.vGap,
              bottom: 0,
              width: metrics.lineWidth,
              child: IgnorePointer(child: ColoredBox(color: connectorColor)),
            ),
          ],
        );
      }
      card = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [banner, branchContent],
      );
    } else {
      card = branchContent;
    }

    // 非根帖子添加顶部间距
    if (!isRoot) {
      card = Padding(
        padding: EdgeInsets.only(top: metrics.vGap),
        child: card,
      );
    }

    // 根帖子外边距与柔和底部分隔（时间线靠倍增留白自然分组，仅附极淡发丝线）
    if (isRoot) {
      final dividerAlpha = style == _ResolvedNestedStyle.timeline ? 0.24 : 0.38;
      card = Container(
        padding: metrics.rootPadding,
        decoration: widget.isLastChild
            ? null
            : BoxDecoration(
                border: Border(
                  bottom: BorderSide(
                    color: theme.colorScheme.outlineVariant.withValues(
                      alpha: dividerAlpha,
                    ),
                    width: 0.5,
                  ),
                ),
              ),
        child: card,
      );
    }

    // context 定位:命中目标楼层短暂底色高亮(渐隐),并挂 key 供滚动定位
    if (widget.highlightPostNumber == post.postNumber) {
      card = KeyedSubtree(
        key: widget.highlightKey,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: 1.0, end: 0.0),
          duration: const Duration(milliseconds: 2500),
          curve: Curves.easeOut,
          builder: (context, value, child) => DecoratedBox(
            decoration: ShapeDecoration(
              color: theme.colorScheme.primaryContainer.withValues(
                alpha: 0.35 * value,
              ),
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(8),
              ),
            ),
            child: child,
          ),
          child: card,
        ),
      );
    }

    return PostInteractionScope(post: post, child: card);
  }

  /// 帖子文章区
  Widget _buildArticle(
    BuildContext context,
    ThemeData theme,
    Post post, {
    required _ResolvedNestedStyle style,
    required _NestedLayoutMetrics metrics,
    required double contentFontScale,
    required bool showInlineFloorNumber,
  }) {
    final isOp = widget.detail.createdBy?.username == post.username;
    final showStamp = _acceptedAnswer || post.canAcceptAnswer;
    final renderData = _renderDataFor(post);
    return Stack(
      clipBehavior: Clip.none,
      children: [
        if (showStamp)
          Positioned(
            right: 20,
            top: 10,
            child: PostSolutionStamp(accepted: _acceptedAnswer),
          ),
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildHeader(
              theme,
              post,
              isOp,
              showInlineAvatar: style == _ResolvedNestedStyle.straight,
              metrics: metrics,
            ),
            SizedBox(height: metrics.headerToBodyGap),
            // 正文（自研逻辑选区,与平铺 PostItem 同链路）
            Listener(
              behavior: HitTestBehavior.translucent,
              onPointerDown: (_) =>
                  CodeSelectionContextTracker.instance.clear(),
              child: renderData.callbacks.render(
                cookedHtml: renderData.preprocessed,
                interactionState: PostInteractionScope.forPost(context, post),
                parsedNodes: renderData.nodes,
                baseTextStyle: PostTypography.resolveBodyStyle(
                  context,
                  contentFontScale: contentFontScale,
                ),
                selectionEnabled: true,
                selectionScopeId: post.id,
                trimTopMargin: true,
                trimBottomMargin: true,
                onQuoteRequest: widget.onQuoteSelection == null
                    ? null
                    : (plainText) => widget.onQuoteSelection!(plainText, post),
                onCopyQuoteRequest: (plainText) =>
                    QuoteSelectionHelper.copyQuoteToClipboard(
                      selectedText: plainText,
                      post: post,
                      topicId: widget.topicId,
                    ),
                onCopyToast: () => ToastService.showSuccess(
                  context.l10n.common_copiedToClipboard,
                ),
                onDecryptRequest: (plainText) => showCryptoDecryptSheet(
                  context: context,
                  initialCiphertext: plainText,
                  onQuoteReply: widget.onQuoteSelection == null
                      ? null
                      : (plaintext) =>
                            widget.onQuoteSelection!(plaintext, post),
                ),
                decryptTextDetector: isDecryptableText,
              ),
            ),
            if (PostSignatureBlock.shouldRender(
              ref,
              post,
              categoryId: widget.detail.categoryId,
            ))
              PostSignatureBlock(
                post: post,
                categoryId: widget.detail.categoryId,
                fontSize: 11,
                spacing: 6,
              ),
            PostFooterSection(
              post: post,
              topicId: widget.topicId,
              topicHasAcceptedAnswer: widget.detail.hasAcceptedAnswer,
              acceptedAnswers: widget.detail.acceptedAnswers,
              // 透明图标热区自带上下留白（移动端 36px 含约 9px 透明内边距），此处零额外上边距即可贴合正文
              padding: EdgeInsets.zero,
              compactActions: true,
              actionMetaSlot: _buildMetaInfo(
                theme,
                post,
                showFloorNumber: showInlineFloorNumber,
              ),
              onReply: widget.isLoggedIn
                  ? ({initialContent}) => widget.onReply(
                      post.postNumber == 1 ? null : post,
                      initialContent: initialContent,
                    )
                  : null,
              onEdit: widget.isLoggedIn && post.canEdit
                  ? () => widget.onEdit(post)
                  : null,
              onShareAsImage: ShareSelectionScope.entry(
                context,
                widget.topicId,
                post,
              ),
              onRefreshPost: widget.onRefreshPost,
              onJumpToPost: widget.onJumpToPost,
              onSolutionChanged: widget.onSolutionChanged,
              onAcceptedAnswerChanged: (accepted) {
                setState(() => _acceptedAnswer = accepted);
              },
              topicTitle: widget.detail.title,
              isPrivateMessageTopic: widget.detail.isPrivateMessage,
              isPmWithNonHumanUser: widget.detail.pmWithNonHumanUser,
              hideRepliesButton: true,
            ),
          ],
        ),
      ],
    );
  }

  /// 已删除帖子标签（图标已在头像位置，这里只显示文字）
  Widget _buildDeletedLabel(ThemeData theme) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(
        context.l10n.common_deleted,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.5),
          fontStyle: FontStyle.italic,
        ),
      ),
    );
  }

  Widget _buildHeader(
    ThemeData theme,
    Post post,
    bool isOp, {
    required bool showInlineAvatar,
    required _NestedLayoutMetrics metrics,
  }) {
    final isRoot = widget.depth == 0;
    final alignWithChildAvatar = !isRoot && !showInlineAvatar;
    final headerRow = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        if (showInlineAvatar) ...[
          ShareSelectableAvatar(
            topicId: widget.topicId,
            post: post,
            size: metrics.avatarSize,
            child: RadialLongPressMenu(
              onTap: () =>
                  EmbeddedStackScope.openProfile(context, post.username),
              itemsBuilder: () => buildAvatarMenuItems(
                context,
                username: post.username,
                topicId: widget.topicId,
                postNumber: post.postNumber,
                onMentionUser: widget.isLoggedIn
                    ? (u) => widget.onReply(null, initialContent: '@$u ')
                    : null,
              ),
              pressAreaIndicatorBuilder: (ctx, rect, opacity) => Opacity(
                opacity: opacity,
                child: SmartAvatar(
                  imageUrl: post.avatarTemplate.isNotEmpty
                      ? NestedPostAvatar.resolveUrl(post.avatarTemplate)
                      : null,
                  radius: rect.shortestSide / 2,
                  fallbackText: post.username,
                  border: Border.all(
                    color: Theme.of(ctx).colorScheme.primary,
                    width: 2,
                  ),
                ),
              ),
              child: SmartAvatar(
                imageUrl: post.avatarTemplate.isNotEmpty
                    ? NestedPostAvatar.resolveUrl(post.avatarTemplate)
                    : null,
                radius: metrics.avatarSize / 2,
                backgroundColor: theme.colorScheme.surfaceContainerHighest,
                fallbackText: post.username,
              ),
            ),
          ),
          const SizedBox(width: 6),
        ],
        Flexible(
          child: GestureDetector(
            onTap: () => EmbeddedStackScope.openProfile(context, post.username),
            child: Text(
              post.username,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                fontSize: isRoot ? 14 : 13.5,
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.onSurface,
              ),
            ),
          ),
        ),
        if (isOp) ...[
          const SizedBox(width: 5),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: ShapeDecoration(
              color: theme.colorScheme.primaryContainer,
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(4),
              ),
            ),
            child: Text(
              'OP',
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w600,
                color: theme.colorScheme.onPrimaryContainer,
              ),
            ),
          ),
        ],
        if (post.replyToPostNumber > 0 && post.replyToUser != null) ...[
          const SizedBox(width: 4),
          Icon(
            Symbols.subdirectory_arrow_right_rounded,
            size: 13,
            color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.55),
          ),
          const SizedBox(width: 2),
          Flexible(
            child: Text(
              post.replyToUser!.username,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                fontSize: 12,
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: 0.68,
                ),
              ),
            ),
          ),
        ],
      ],
    );

    if (alignWithChildAvatar) {
      return ConstrainedBox(
        constraints: BoxConstraints(minHeight: metrics.avatarSize),
        child: Align(alignment: Alignment.centerLeft, child: headerRow),
      );
    }
    return Padding(padding: const EdgeInsets.only(top: 1), child: headerRow);
  }

  /// 紧凑操作栏左侧的元信息：时间 + 可选楼层号 + 未读圆点
  Widget _buildMetaInfo(
    ThemeData theme,
    Post post, {
    required bool showFloorNumber,
  }) {
    return Consumer(
      builder: (context, ref, _) {
        final sessionState = ref.watch(topicSessionProvider(widget.topicId));
        final isNew = !post.read;
        final isReadInSession = sessionState.readPostNumbers.contains(
          post.postNumber,
        );
        final showDot = isNew && !isReadInSession;
        final metaStyle = theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.68),
          fontSize: 11.5,
          fontFeatures: const [FontFeature.tabularFigures()],
        );

        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                showFloorNumber
                    ? '${TimeUtils.formatRelativeTime(post.createdAt)} · #${post.postNumber}'
                    : TimeUtils.formatRelativeTime(post.createdAt),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: metaStyle,
              ),
            ),
            if (showDot) ...[
              const SizedBox(width: 6),
              AnimatedOpacity(
                opacity: 1.0,
                duration: const Duration(milliseconds: 500),
                curve: Curves.easeOut,
                child: Container(
                  width: 6,
                  height: 6,
                  decoration: BoxDecoration(
                    color: theme.colorScheme.primary,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildChildren(
    ThemeData theme, {
    required _NestedLayoutMetrics metrics,
  }) {
    final allChildren = _visibleChildren;
    // 定位路径与显式恢复的展开状态必须能直接看到目标，不受预览条数限制。
    final showAll =
        widget.highlightPostNumber != null ||
        widget.expansionState?[widget.node.post.postNumber] == true;
    final children = showAll
        ? allChildren
        : allChildren.take(_visibleChildCount).toList();
    final remainingLocal = allChildren.length - children.length;
    // 仅在根回复（depth == 0）底部展示「收起」，避免多层线性回复在右下角叠出一串「收起」；
    // 内层分支仍可通过点击左侧竖线单独折叠。
    final canCollapseHere = widget.depth == 0 && children.isNotEmpty;
    final showFooterRow =
        remainingLocal > 0 ||
        (_hasMore && children.length == allChildren.length) ||
        canCollapseHere;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < children.length; i++)
          NestedPostCard(
            key: ValueKey(children[i].post.id),
            node: children[i],
            topicId: widget.topicId,
            detail: widget.detail,
            params: widget.params,
            rootPostNumber:
                widget.rootPostNumber ?? widget.node.post.postNumber,
            depth: widget.depth >= widget.maxDepth && _containsHighlight
                ? 0
                : widget.depth + 1,
            maxDepth: widget.maxDepth,
            // 支线仅连向真实子回复，底部操作行独立对齐在子回复下方，避免弯线指向纯文字
            isLastChild: i == children.length - 1,
            isLoggedIn: widget.isLoggedIn,
            blockedUsernames: widget.blockedUsernames,
            onReply: widget.onReply,
            onEdit: widget.onEdit,
            onRefreshPost: widget.onRefreshPost,
            onJumpToPost: widget.onJumpToPost,
            onSolutionChanged: widget.onSolutionChanged,
            onQuoteSelection: widget.onQuoteSelection,
            parentLineHighlighted: _depthLineHovered,
            parentRailOffset: metrics.railOffsetForChildren,
            expansionState: widget.expansionState,
            highlightPostNumber: widget.highlightPostNumber,
            highlightKey: widget.highlightKey,
          ),
        if (_pendingChildren.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: _buildPendingChildrenButton(theme),
          ),
        if (showFooterRow)
          _buildChildrenFooter(
            theme,
            remainingLocal: remainingLocal,
            canLoadMoreRemote:
                _hasMore && children.length == allChildren.length,
            canCollapse: canCollapseHere,
          ),
      ],
    );
  }

  /// 子回复底部的轻量操作行：左侧「展开其余 N 条 / 加载更多」，右侧「收起」。
  Widget _buildChildrenFooter(
    ThemeData theme, {
    required int remainingLocal,
    required bool canLoadMoreRemote,
    required bool canCollapse,
  }) {
    Widget? leftAction;
    if (remainingLocal > 0) {
      leftAction = _InlineTextAction(
        label: context.l10n.nested_showMoreReplies(remainingLocal),
        color: context.emphasis.accent,
        fontWeight: FontWeight.w600,
        onTap: () => setState(() {
          _visibleChildCount += 10;
          _cacheBranch();
        }),
      );
    } else if (canLoadMoreRemote) {
      leftAction = _isLoadingMore
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            )
          : _InlineTextAction(
              label: context.l10n.nested_loadMoreReplies,
              color: context.emphasis.accent,
              fontWeight: FontWeight.w600,
              onTap: _loadChildren,
            );
    }

    if (leftAction == null && !canCollapse) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Row(
        children: [
          ?leftAction,
          const Spacer(),
          if (canCollapse)
            _InlineTextAction(
              label: context.l10n.nested_collapseReplies,
              color: theme.colorScheme.onSurfaceVariant,
              fontWeight: FontWeight.w500,
              onTap: _collapseReplies,
            ),
        ],
      ),
    );
  }

  Widget _buildPendingChildrenButton(ThemeData theme) {
    return _InlineTextAction(
      label: context.l10n.nested_newReplies(_pendingChildren.length),
      color: context.emphasis.accent,
      fontWeight: FontWeight.w600,
      onTap: () => setState(() {
        final incoming = _pendingChildren
            .where(
              (node) =>
                  !_children.any((child) => child.post.id == node.post.id),
            )
            .toList();
        if (_reading?.session.sort == 'new') {
          _children.insertAll(0, incoming.reversed);
        } else {
          _children.addAll(incoming);
        }
        _pendingChildren.clear();
        _visibleChildrenCache = null;
        _visibleChildCount = _children.length;
        _expanded = true;
        _collapsed = false;
        widget.expansionState?[widget.node.post.postNumber] = true;
        _cacheBranch();
      }),
    );
  }

  Widget _buildContinueThread(ThemeData theme) {
    final pillShape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(9999),
    );
    return Material(
      color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
      shape: pillShape,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        customBorder: pillShape,
        onTap: () => showNestedThreadSheet(
          context: context,
          node: widget.node,
          topicId: widget.topicId,
          detail: widget.detail,
          params: widget.params,
          maxDepth: widget.maxDepth,
          rootPostNumber: widget.rootPostNumber ?? widget.node.post.postNumber,
          isLoggedIn: widget.isLoggedIn,
          onReply: widget.onReply,
          onEdit: widget.onEdit,
          onRefreshPost: widget.onRefreshPost,
          onJumpToPost: widget.onJumpToPost,
          onSolutionChanged: widget.onSolutionChanged,
          onQuoteSelection: widget.onQuoteSelection,
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Symbols.subdirectory_arrow_right_rounded,
                size: 14,
                color: context.emphasis.accent,
              ),
              const SizedBox(width: 4),
              Text(
                context.l10n.nested_continueThread,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: context.emphasis.accent,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 轻量文字操作（带舒适热区，不撑高行间距）
class _InlineTextAction extends StatelessWidget {
  final String label;
  final Color color;
  final FontWeight fontWeight;
  final VoidCallback onTap;

  const _InlineTextAction({
    required this.label,
    required this.color,
    required this.fontWeight,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(6),
    );
    return Material(
      type: MaterialType.transparency,
      child: InkWell(
        onTap: onTap,
        customBorder: shape,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelSmall?.copyWith(
              color: color,
              fontWeight: fontWeight,
            ),
          ),
        ),
      ),
    );
  }
}

/// 单路径分支连接线：主干延续线与四分之一圆弧支线合在一条 [Path] 内绘制，
/// 半透明笔触在拐点处不会重复叠加变深。
class _TreeBranchPainter extends CustomPainter {
  final Color color;
  final double strokeWidth;
  final double targetY;
  final double radius;
  final bool continueDown;

  const _TreeBranchPainter({
    required this.color,
    required this.strokeWidth,
    required this.targetY,
    required this.radius,
    required this.continueDown,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.butt;

    final x = strokeWidth / 2;
    final endX = size.width;
    final maxR = math.max(0.0, math.min(endX - x, targetY));
    final r = radius.clamp(0.0, maxR);
    final curveStartY = targetY - r;

    final path = Path()
      ..moveTo(x, 0)
      ..lineTo(x, curveStartY);

    if (continueDown && size.height > curveStartY) {
      path
        ..lineTo(x, size.height)
        ..moveTo(x, curveStartY);
    }

    if (r > 0) {
      path.arcToPoint(
        Offset(x + r, targetY),
        radius: Radius.circular(r),
        clockwise: false,
      );
    }
    if (endX > x + r) {
      path.lineTo(endX, targetY);
    }

    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(_TreeBranchPainter old) =>
      color != old.color ||
      strokeWidth != old.strokeWidth ||
      targetY != old.targetY ||
      radius != old.radius ||
      continueDown != old.continueDown;
}
