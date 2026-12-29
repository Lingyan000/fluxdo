import 'dart:math' as math;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:fluxdo/utils/avatar_url.dart';

import '../../models/topic.dart';
import '../../utils/url_helper.dart';
import '../common/radial_long_press_menu.dart';
import '../common/smart_avatar.dart';
import '../share/share_post_selection.dart';
import '../user/avatar_action_menu.dart';
import '../user/user_card.dart';
import 'nested_reading_scope.dart';

/// 嵌套帖子左侧头像（点击弹出用户卡片，长按弹出径向操作菜单）
class NestedPostAvatar extends StatefulWidget {
  final String avatarTemplate;
  final String username;
  final Post? post;
  final int? topicId;

  /// 头像直径（默认 24，时间线根回复 32，子回复 22）
  final double avatarSize;

  /// 可选描边（用于在时间线竖线上遮罩出干净的圆形轮廓）
  final BoxBorder? border;

  /// 长按菜单「@用户」回调（null = 不可回复，菜单不显示该项）
  final void Function(String username)? onMentionUser;
  static const double size = 24.0;
  static const double rootTimelineSize = 32.0;
  static const double childTimelineSize = 22.0;

  static String resolveUrl(String avatarTemplate, {int pixelSize = 48}) {
    return UrlHelper.resolveUrlWithCdn(
      AvatarUrl.resolve(avatarTemplate, size: pixelSize),
    );
  }

  const NestedPostAvatar({
    super.key,
    required this.avatarTemplate,
    required this.username,
    this.post,
    this.topicId,
    this.avatarSize = size,
    this.border,
    this.onMentionUser,
  });

  @override
  State<NestedPostAvatar> createState() => _NestedPostAvatarState();
}

class _NestedPostAvatarState extends State<NestedPostAvatar> {
  final LayerLink _link = LayerLink();

  void _openUserCard() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.hasSize) return;
    final anchorRect = box.localToGlobal(Offset.zero) & box.size;
    showUserCard(
      context: context,
      anchorRect: anchorRect,
      layerLink: _link,
      username: widget.username,
      topicId: widget.topicId,
      postNumber: widget.post?.postNumber,
      avatarFallbackUrl:
          widget.post?.getAvatarUrl(size: 144) ??
          NestedPostAvatar.resolveUrl(widget.avatarTemplate, pixelSize: 96),
      nameFallback: widget.post?.name,
      flairUrl: widget.post?.flairUrl,
      flairName: widget.post?.flairName,
      flairBgColor: widget.post?.flairBgColor,
      flairColor: widget.post?.flairColor,
    );
  }

  @override
  Widget build(BuildContext context) {
    final fetchSize = widget.avatarSize > 24 ? 96 : 48;
    final imageUrl = widget.avatarTemplate.isNotEmpty
        ? NestedPostAvatar.resolveUrl(
            widget.avatarTemplate,
            pixelSize: fetchSize,
          )
        : null;
    final avatar = RadialLongPressMenu(
      onTap: _openUserCard,
      itemsBuilder: () => buildAvatarMenuItems(
        context,
        username: widget.username,
        topicId: widget.topicId,
        postNumber: widget.post?.postNumber,
        onMentionUser: widget.onMentionUser,
      ),
      pressAreaIndicatorBuilder: (ctx, rect, opacity) => Opacity(
        opacity: opacity,
        child: SmartAvatar(
          imageUrl: imageUrl,
          radius: rect.shortestSide / 2,
          fallbackText: widget.username,
          border: Border.all(color: FluxTheme.of(ctx).colorScheme.primary, width: 2),
        ),
      ),
      child: CompositedTransformTarget(
        link: _link,
        child: SmartAvatar(
          imageUrl: imageUrl,
          radius: widget.avatarSize / 2,
          fallbackText: widget.username,
          border: widget.border,
        ),
      ),
    );
    final post = widget.post;
    if (post == null) return avatar;
    return ShareSelectableAvatar(
      topicId: widget.topicId,
      post: post,
      size: widget.avatarSize,
      child: avatar,
    );
  }
}

/// 时间线根回复头像 + 底缘紧凑楼层胶囊（如 `#2`）。
///
/// 头像与胶囊外缘都包一层页面底色遮罩，这样在长分支滚动中沿竖线粘性停靠时，
/// 能干净遮住身后的时间线，不会出现线条穿字。
class NestedRootFloorBadge extends StatelessWidget {
  final Post post;
  final int? topicId;
  final double gutterWidth;
  final void Function(String username)? onMentionUser;

  /// 头像底缘为楼层胶囊留出的底部偏移，胶囊仅轻触头像底缘不遮挡主体，整体高度约 42dp
  static const double pillOverlapBottom = 10.0;

  const NestedRootFloorBadge({
    super.key,
    required this.post,
    this.topicId,
    required this.gutterWidth,
    this.onMentionUser,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final surface = theme.colorScheme.surface;
    final maskColor = PageBackgroundScope.isActive(context)
        ? Color.alphaBlend(
            PageBackgroundScope.contentColor(context, surface),
            surface,
          )
        : surface;
    final pillShape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(9999),
    );

    return SizedBox(
      width: gutterWidth,
      child: Stack(
        alignment: Alignment.bottomCenter,
        clipBehavior: Clip.none,
        children: [
          Padding(
            padding: const EdgeInsets.only(bottom: pillOverlapBottom),
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: maskColor,
                shape: pillShape,
              ),
              child: Padding(
                padding: const EdgeInsets.all(1.5),
                child: NestedPostAvatar(
                  avatarTemplate: post.avatarTemplate,
                  username: post.username,
                  post: post,
                  topicId: topicId,
                  avatarSize: NestedPostAvatar.rootTimelineSize,
                  border: Border.all(
                    color: theme.colorScheme.outlineVariant.withValues(
                      alpha: 0.35,
                    ),
                    width: 0.75,
                  ),
                  onMentionUser: onMentionUser,
                ),
              ),
            ),
          ),
          IgnorePointer(
            child: DecoratedBox(
              decoration: ShapeDecoration(color: maskColor, shape: pillShape),
              child: Padding(
                padding: const EdgeInsets.all(1.5),
                child: ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: math.max(24, gutterWidth - 4),
                  ),
                  child: DecoratedBox(
                    decoration: ShapeDecoration(
                      color: theme.colorScheme.surfaceContainerHighest,
                      shape: pillShape,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1.5,
                      ),
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        child: Text(
                          '#${post.postNumber}',
                          maxLines: 1,
                          style: theme.textTheme.labelSmall?.copyWith(
                            fontSize: 10.5,
                            height: 1.15,
                            fontWeight: FontWeight.w600,
                            color: theme.colorScheme.onSurfaceVariant
                                .withValues(alpha: 0.92),
                            fontFeatures: const [FontFeature.tabularFigures()],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 根分支左侧的粘性头像容器：长楼层或展开子回复滚过视口顶边时，
/// 头像与楼层标签停靠在顶边下方 [stickTop] 处，直到本分支末尾将其推走。
///
/// 滚动期间只触发轻量重绘，不触发 widget rebuild 或重新布局，同时同步更新
/// hitTest 与 paintTransform，确保粘性状态下点击头像弹出的用户卡片定位准确。
class NestedStickyGutterBadge extends StatefulWidget {
  final Widget child;
  final double stickTop;
  final double bottomGap;

  const NestedStickyGutterBadge({
    super.key,
    required this.child,
    this.stickTop = 8.0,
    this.bottomGap = 12.0,
  });

  @override
  State<NestedStickyGutterBadge> createState() =>
      _NestedStickyGutterBadgeState();
}

class _NestedStickyGutterBadgeState extends State<NestedStickyGutterBadge> {
  ScrollableState? _scrollable;
  NestedReadingScope? _reading;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _scrollable = Scrollable.maybeOf(context);
    _reading = NestedReadingScope.maybeOf(context);
  }

  RenderBox? _resolveViewport() {
    final scoped = _reading?.controller.viewportKey.currentContext
        ?.findRenderObject();
    if (scoped is RenderBox) return scoped;
    final scrollableObj = _scrollable?.context.findRenderObject();
    return scrollableObj is RenderBox ? scrollableObj : null;
  }

  @override
  Widget build(BuildContext context) {
    return _StickyGutterRenderWidget(
      scrollListenable: _scrollable?.position,
      viewportResolver: _resolveViewport,
      stickTop: widget.stickTop,
      bottomGap: widget.bottomGap,
      child: widget.child,
    );
  }
}

class _StickyGutterRenderWidget extends SingleChildRenderObjectWidget {
  const _StickyGutterRenderWidget({
    required this.scrollListenable,
    required this.viewportResolver,
    required this.stickTop,
    required this.bottomGap,
    required super.child,
  });

  final Listenable? scrollListenable;
  final RenderBox? Function() viewportResolver;
  final double stickTop;
  final double bottomGap;

  @override
  _RenderStickyGutterBox createRenderObject(BuildContext context) {
    return _RenderStickyGutterBox(
      scrollListenable,
      viewportResolver,
      stickTop,
      bottomGap,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderStickyGutterBox renderObject,
  ) {
    renderObject
      ..scrollListenable = scrollListenable
      ..viewportResolver = viewportResolver
      ..stickTop = stickTop
      ..bottomGap = bottomGap;
  }
}

class _RenderStickyGutterBox extends RenderShiftedBox {
  _RenderStickyGutterBox(
    this._scrollListenable,
    this._viewportResolver,
    this._stickTop,
    this._bottomGap,
  ) : super(null);

  Listenable? _scrollListenable;
  set scrollListenable(Listenable? value) {
    if (identical(_scrollListenable, value)) return;
    if (attached) _scrollListenable?.removeListener(_onScroll);
    _scrollListenable = value;
    if (attached) _scrollListenable?.addListener(_onScroll);
    markNeedsPaint();
  }

  RenderBox? Function() _viewportResolver;
  set viewportResolver(RenderBox? Function() value) {
    _viewportResolver = value;
    markNeedsPaint();
  }

  double _stickTop;
  set stickTop(double value) {
    if (_stickTop == value) return;
    _stickTop = value;
    markNeedsPaint();
  }

  double _bottomGap;
  set bottomGap(double value) {
    if (_bottomGap == value) return;
    _bottomGap = value;
    markNeedsPaint();
  }

  void _onScroll() {
    if (attached) markNeedsPaint();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _scrollListenable?.addListener(_onScroll);
  }

  @override
  void detach() {
    _scrollListenable?.removeListener(_onScroll);
    super.detach();
  }

  @override
  void performLayout() {
    size = constraints.biggest;
    final child = this.child;
    if (child == null) return;
    child.layout(
      BoxConstraints(
        minWidth: 0,
        maxWidth: constraints.maxWidth,
        minHeight: 0,
        maxHeight: constraints.maxHeight,
      ),
      parentUsesSize: true,
    );
    final childParentData = child.parentData! as BoxParentData;
    childParentData.offset = Offset((size.width - child.size.width) / 2, 0);
  }

  static bool _isAncestor(RenderObject ancestor, RenderObject node) {
    RenderObject? current = node.parent;
    while (current != null) {
      if (identical(current, ancestor)) return true;
      current = current.parent;
    }
    return false;
  }

  double _computeOffsetY() {
    final child = this.child;
    if (child == null || !attached || !hasSize) return 0.0;
    final viewport = _viewportResolver();
    if (viewport == null || !viewport.attached || !viewport.hasSize) {
      return 0.0;
    }
    if (!_isAncestor(viewport, this)) return 0.0;
    final topInViewport = localToGlobal(Offset.zero, ancestor: viewport).dy;
    final maxOffset = math.max(
      0.0,
      size.height - child.size.height - _bottomGap,
    );
    if (maxOffset <= 0.0) return 0.0;
    return (_stickTop - topInViewport).clamp(0.0, maxOffset);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    final childParentData = child.parentData! as BoxParentData;
    final dy = _computeOffsetY();
    context.paintChild(child, offset + childParentData.offset + Offset(0, dy));
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) return false;
    final childParentData = child.parentData! as BoxParentData;
    final dy = _computeOffsetY();
    final childOffset = childParentData.offset + Offset(0, dy);
    return result.addWithPaintOffset(
      offset: childOffset,
      position: position,
      hitTest: (BoxHitTestResult result, Offset transformed) {
        return child.hitTest(result, position: transformed);
      },
    );
  }

  @override
  void applyPaintTransform(RenderObject child, Matrix4 transform) {
    final childParentData = child.parentData! as BoxParentData;
    final dy = _computeOffsetY();
    transform.multiply(
      Matrix4.translationValues(
        childParentData.offset.dx,
        childParentData.offset.dy + dy,
        0,
      ),
    );
  }
}
