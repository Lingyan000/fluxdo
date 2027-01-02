import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/topic.dart';
import '../../utils/blocked_user_filter.dart';
import '../common/fading_edge_scroll_view.dart';
import '../common/smart_avatar.dart' show isSquareAvatarUrl;
import '../post/small_action_item.dart' show PostTypes;

/// 手动勾选和快捷分享主帖共用同一套可见性检查。
bool canSharePost(Post post, Set<String> blocked) =>
    !BlockedUserFilter.isBlockedUsername(post.username, blocked) &&
    post.postNumber > 0 &&
    !post.isDeleted &&
    !post.userDeleted &&
    !post.hidden &&
    !post.cookedHidden &&
    post.postType != PostTypes.smallAction &&
    post.postType != PostTypes.whisper &&
    (post.actionCode?.isEmpty ?? true) &&
    post.cooked.trim().isNotEmpty;

/// 跟随当前阅读页实例。滚动回收、跳楼或分页替换窗口时保留之前选过的楼层。
class SharePostSelection extends ChangeNotifier {
  final _posts = <int, Post>{};
  Object? _firstPostRequest;

  Iterable<Post> get posts => _posts.values;
  bool contains(Post post) => _posts.containsKey(post.id);
  bool get loadingFirstPost => _firstPostRequest != null;

  /// 只在用户主动分享主帖时补取。改选、退出或重进选楼后，旧请求不再弹出预览。
  Future<Post?> loadFirstPost(Future<Post> Function() load) async {
    if (_posts.isNotEmpty || loadingFirstPost) return null;
    final request = _firstPostRequest = Object();
    notifyListeners();
    try {
      final post = await load();
      return _firstPostRequest == request ? post : null;
    } catch (_) {
      if (_firstPostRequest != request) return null;
      rethrow;
    } finally {
      if (_firstPostRequest == request) {
        _firstPostRequest = null;
        notifyListeners();
      }
    }
  }

  void toggle(Post post) {
    _firstPostRequest = null;
    if (_posts.remove(post.id) == null) _posts[post.id] = post;
    notifyListeners();
  }

  void clear() {
    if (_posts.isEmpty && !loadingFirstPost) return;
    _firstPostRequest = null;
    _posts.clear();
    notifyListeners();
  }

  @override
  void dispose() {
    _firstPostRequest = null;
    super.dispose();
  }

  /// 消息总线可能在选楼过程中更新正文、删除楼层，优先使用最新内容。
  void refresh(Iterable<Post> loaded, Set<String> blocked) {
    if (_posts.isEmpty) return;
    final count = _posts.length;
    for (final post in loaded) {
      final previous = _posts[post.id];
      if (previous == null) continue;
      // 平铺和树形窗口的版本可能不同，旧正文不能覆盖刚选中的新版本。
      if (post.version >= previous.version || !canSharePost(post, blocked)) {
        _posts[post.id] = post;
      }
    }
    _posts.removeWhere((_, post) => !canSharePost(post, blocked));
    if (_posts.length != count) notifyListeners();
  }

  List<Post> snapshot() =>
      posts.toList()..sort((a, b) => a.postNumber.compareTo(b.postNumber));
}

/// 在正文列表外保持稳定层级。进入和退出仅切换模式，勾选只更新头像和顶栏。
class ShareSelectionScope extends InheritedWidget {
  const ShareSelectionScope({
    super.key,
    required this.topicId,
    required this.selection,
    required this.onStart,
    required this.blocked,
    required super.child,
  });

  final int topicId;
  final SharePostSelection? selection;
  final ValueChanged<Post> onStart;
  final Set<String> blocked;

  static ShareSelectionScope? of(BuildContext context, int? topicId) {
    final scope = context
        .dependOnInheritedWidgetOfExactType<ShareSelectionScope>();
    return scope?.topicId == topicId ? scope : null;
  }

  static VoidCallback? entry(BuildContext context, int topicId, Post post) {
    final scope = of(context, topicId);
    if (scope == null || !canSharePost(post, scope.blocked)) return null;
    return () => scope.onStart(post);
  }

  @override
  bool updateShouldNotify(ShareSelectionScope oldWidget) =>
      selection != oldWidget.selection ||
      topicId != oldWidget.topicId ||
      blocked != oldWidget.blocked;
}

/// 头像仍按原尺寸占位，勾选标记放在右上角，避开底部徽章与树形楼号。
class ShareSelectableAvatar extends StatelessWidget {
  const ShareSelectableAvatar({
    super.key,
    required this.topicId,
    required this.post,
    required this.child,
    this.size = 40,
  });

  final int? topicId;
  final Post post;
  final Widget child;
  final double size;

  @override
  Widget build(BuildContext context) {
    final scope = ShareSelectionScope.of(context, topicId);
    final selection = scope?.selection;
    if (selection == null) return child;
    final eligible = canSharePost(post, scope!.blocked);
    final colors = FluxTheme.of(context).colorScheme;
    final accent = FluxTheme.of(context).colors.selected;
    final badge = (size * .48).clamp(14.0, 20.0);
    // 描边贴合 SmartAvatar 的真实轮廓，右上角勾选控件则跟随主题。
    final outline = BorderSide(color: accent, width: 2.5);
    final mark = AdaptiveSurfaceColors.brightnessOf(accent) == Brightness.dark
        ? FluxSwatches.white
        : FluxSwatches.black;
    return ListenableBuilder(
      listenable: selection,
      child: IgnorePointer(child: child),
      builder: (context, avatar) {
        final checked = eligible && selection.contains(post);
        void toggle() => selection.toggle(post);
        return Semantics(
          label: '#${post.postNumber} @${post.username}',
          checked: checked,
          enabled: eligible,
          excludeSemantics: true,
          onTap: eligible ? toggle : null,
          child: FluxPressable(
            shape: const CircleBorder(),
            key: ValueKey('share-post-${post.id}'),
            onTap: eligible ? toggle : null,
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                avatar!,
                if (checked)
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: ShapeDecoration(
                        shape: isSquareAvatarUrl(post.avatarTemplate)
                            ? RoundedSuperellipseBorder(
                                borderRadius: BorderRadius.circular(size * .1),
                                side: outline,
                              )
                            : CircleBorder(side: outline),
                      ),
                    ),
                  ),
                if (eligible)
                  Positioned(
                    top: -3,
                    right: -4,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: ShapeDecoration(
                          shape: context.shapes.circle(),
                          color: colors.surface,
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(1.5),
                          child: Container(
                            width: badge - 3,
                            height: badge - 3,
                            decoration: ShapeDecoration(
                              shape: context.shapes.circle(
                                side: checked
                                    ? BorderSide.none
                                    : BorderSide(
                                        color: colors.outline,
                                        width: 1.5,
                                      ),
                              ),
                              color: checked ? accent : colors.surface,
                            ),
                            child: checked
                                ? AppIcon(
                                    AppIcons.check,
                                    strokeWidth: 2.2,
                                    size: badge - 5,
                                    color: mark,
                                  )
                                : null,
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 只构建选择模式的工具行。退场使用最后一次选择的快照，清空操作不影响退场内容。
class ShareSelectionBar extends StatelessWidget {
  ShareSelectionBar({
    super.key,
    required SharePostSelection selection,
    required this.onCancel,
    required this.onShareFirstPost,
    required this.onGenerate,
  }) : posts = selection.posts.toList(growable: false),
       loading = selection.loadingFirstPost,
       onRemove = selection.toggle;

  final List<Post> posts;
  final bool loading;
  final ValueChanged<Post> onRemove;
  final VoidCallback onCancel;
  final VoidCallback? onShareFirstPost;
  final VoidCallback onGenerate;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final (action, label) = posts.isEmpty
        ? (
            onShareFirstPost,
            onShareFirstPost == null
                ? l10n.share_generate
                : l10n.share_firstPost,
          )
        : (onGenerate, '${l10n.share_generate} (${posts.length})');
    return FluxAppBar(
      backgroundColor: FluxSwatches.transparent,
      leading: FluxIconButton(
        label: l10n.common_cancel,
        onPressed: onCancel,
        icon: AppIcon(AppIcons.close),
      ),
      title: AnimatedSize(
        duration: isReducedMotionEnabled(context)
            ? Duration.zero
            : FluxMotion.controlDuration,
        curve: FluxMotion.controlCurve,
        child: _ShareLabel(
          child: posts.isEmpty
              ? Text(
                  l10n.share_tapAvatar,
                  key: const ValueKey(true),
                  maxLines: 2,
                  softWrap: true,
                  overflow: TextOverflow.ellipsis,
                )
              : SizedBox(
                  key: const ValueKey(false),
                  height: 44,
                  child: _SelectedFloors(posts: posts, onRemove: onRemove),
                ),
        ),
      ),
      actions: [
        // 直接交给顶栏识别主操作，按钮本身提供底色和轮廓。
        FluxButton(
          onPressed: loading ? null : action,
          style: FluxButtonStyle.fixed(
            padding: const EdgeInsets.symmetric(horizontal: 16),
          ),
          child: AnimatedSize(
            duration: isReducedMotionEnabled(context)
                ? Duration.zero
                : FluxMotion.controlDuration,
            curve: FluxMotion.controlCurve,
            child: Stack(
              alignment: Alignment.center,
              children: [
                // 加载时保留实际文案占位，操作区宽度不随进度指示器变化。
                Visibility(
                  visible: !loading,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: _ShareLabel(
                    child: Text(
                      label,
                      key: ValueKey(posts.isEmpty),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ),
                if (loading)
                  Semantics(
                    label: l10n.share_loadingPost,
                    child: const FluxSpinner(size: 18),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

/// 仅在提示与楼号列表、快捷分享与生成之间交接，不按选中数量重建滚动视图。
class _ShareLabel extends StatelessWidget {
  const _ShareLabel({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (isReducedMotionEnabled(context)) return child;
    return AnimatedSwitcher(
      duration: const Duration(milliseconds: 180),
      reverseDuration: const Duration(milliseconds: 80),
      switchInCurve: const Interval(.44, 1, curve: Curves.easeOutCubic),
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.center,
        children: [
          if (previous.isNotEmpty)
            Positioned.fill(
              child: ExcludeSemantics(
                child: ExcludeFocus(
                  child: IgnorePointer(child: Center(child: previous.last)),
                ),
              ),
            ),
          ?current,
        ],
      ),
      child: child,
    );
  }
}

class _SelectedFloors extends StatefulWidget {
  const _SelectedFloors({required this.posts, required this.onRemove});

  final List<Post> posts;
  final ValueChanged<Post> onRemove;

  @override
  State<_SelectedFloors> createState() => _SelectedFloorsState();
}

class _SelectedFloorsState extends State<_SelectedFloors> {
  final _list = GlobalKey<AnimatedListState>();

  @override
  void didUpdateWidget(_SelectedFloors oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.posts;
    final after = widget.posts;
    if (before.length == after.length) return;
    final duration = isReducedMotionEnabled(context)
        ? Duration.zero
        : FluxMotion.controlDuration;
    // 选择按加入顺序保存，横排从最新一项开始。批量移除按显示索引倒序处理。
    final remaining = {for (final post in after) post.id};
    var inserted = after.length - before.length;
    for (var i = 0; i < before.length; i++) {
      final post = before[i];
      if (remaining.contains(post.id)) continue;
      inserted++;
      _list.currentState!.removeItem(
        before.length - 1 - i,
        (_, animation) => ExcludeSemantics(
          child: ExcludeFocus(
            child: IgnorePointer(child: _chip(post, animation)),
          ),
        ),
        duration: duration,
      );
    }
    if (inserted > 0) {
      _list.currentState!.insertAllItems(0, inserted, duration: duration);
    }
  }

  Widget _chip(Post post, Animation<double> animation) {
    // 先为楼号让出空间再显示字形，移除时先淡出再收拢。
    return SizeTransition(
      axis: Axis.horizontal,
      sizeFactor: animation.drive(
        CurveTween(curve: const Interval(0, .78, curve: Curves.easeInOutCubic)),
      ),
      child: FadeTransition(
        opacity: animation.drive(
          CurveTween(curve: const Interval(.48, .95, curve: Curves.easeOut)),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(end: 4),
          child: FluxInputChip(
            key: ValueKey(post.id),
            label: Text('#${post.postNumber}'),
            padding: const EdgeInsetsDirectional.only(start: 8),
            onDeleted: () => widget.onRemove(post),
            deleteIcon: AppIcon(AppIcons.close, size: 16),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => FadingEdgeScrollView(
    fadeLeft: true,
    fadePixels: 16,
    child: AnimatedList(
      key: _list,
      scrollDirection: Axis.horizontal,
      initialItemCount: widget.posts.length,
      itemBuilder: (_, index, animation) =>
          _chip(widget.posts[widget.posts.length - 1 - index], animation),
    ),
  );
}
