import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:m3e_ui/m3e_ui.dart' show LoadingSpinner;
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../models/topic.dart';
import '../../utils/blocked_user_filter.dart';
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
    final colors = Theme.of(context).colorScheme;
    final accent = context.emphasis.selected;
    final badge = (size * .48).clamp(14.0, 20.0);
    // 描边贴合 SmartAvatar 的真实轮廓，右上角勾选控件则跟随主题。
    final outline = BorderSide(color: accent, width: 2.5);
    final mark = ThemeData.estimateBrightnessForColor(accent) == Brightness.dark
        ? Colors.white
        : Colors.black;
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
          child: InkResponse(
            key: ValueKey('share-post-${post.id}'),
            onTap: eligible ? toggle : null,
            radius: size * .65,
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
                                ? Icon(
                                    Symbols.check_rounded,
                                    weight: 700,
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

/// 用原有顶栏的高度显示已选楼号，长距离翻页后也能直接撤销之前的选择。
class ShareSelectionBar extends StatelessWidget implements PreferredSizeWidget {
  const ShareSelectionBar({
    super.key,
    required this.selection,
    required this.onCancel,
    required this.onShareFirstPost,
    required this.onGenerate,
  });
  final SharePostSelection selection;
  final VoidCallback onCancel;
  final VoidCallback? onShareFirstPost;
  final VoidCallback onGenerate;

  @override
  Size get preferredSize => const Size.fromHeight(kToolbarHeight);

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return ListenableBuilder(
      listenable: selection,
      builder: (context, _) {
        final posts = selection.posts.toList(growable: false);
        final loading = selection.loadingFirstPost;
        final (action, label) = posts.isEmpty
            ? (
                onShareFirstPost,
                onShareFirstPost == null
                    ? l10n.share_generate
                    : l10n.share_firstPost,
              )
            : (onGenerate, '${l10n.share_generate} (${posts.length})');
        return AppBar(
          leading: IconButton(
            tooltip: l10n.common_cancel,
            onPressed: onCancel,
            icon: const Icon(Symbols.close_rounded),
          ),
          titleSpacing: 0,
          centerTitle: false,
          title: posts.isEmpty
              ? Text(
                  l10n.share_tapAvatar,
                  style: Theme.of(context).textTheme.titleSmall,
                  maxLines: 2,
                )
              : SizedBox(
                  height: 44,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: posts.length,
                    separatorBuilder: (_, _) => const SizedBox(width: 6),
                    itemBuilder: (context, index) {
                      final post = posts[posts.length - 1 - index];
                      return InputChip(
                        key: ValueKey(post.id),
                        label: Text('#${post.postNumber}'),
                        onDeleted: () => selection.toggle(post),
                        deleteIcon: const Icon(Symbols.close_rounded, size: 16),
                      );
                    },
                  ),
                ),
          actions: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: FilledButton(
                onPressed: loading ? null : action,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                ),
                child: IndexedStack(
                  alignment: Alignment.center,
                  index: loading ? 1 : 0,
                  children: [
                    Text(label),
                    if (loading)
                      Semantics(
                        label: l10n.share_loadingPost,
                        child: const LoadingSpinner(size: 18),
                      ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
