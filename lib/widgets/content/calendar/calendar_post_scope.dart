import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import '../../../models/topic.dart';
import '../../../services/discourse/discourse_service.dart';
import '../../../utils/dialog_utils.dart';
import '../../markdown_editor/calendar_source.dart';

/// 仅话题正文拥有写入能力。引用、分享图和普通预览不继承发布操作。
class CalendarPostScope extends InheritedWidget {
  const CalendarPostScope({
    super.key,
    required this.detail,
    required this.onJump,
    required this.onEdit,
    required this.onReply,
    required this.onSaved,
    required super.child,
  });

  final TopicDetail detail;
  final ValueChanged<int> onJump;
  final ValueChanged<Post>? onEdit;
  final ValueChanged<String>? onReply;
  final ValueChanged<Post> onSaved;

  static CalendarPostScope? forPost(BuildContext context, Post? post) {
    if (post == null || post.postNumber != 1) return null;
    final scope = context
        .dependOnInheritedWidgetOfExactType<CalendarPostScope>();
    if (scope == null ||
        scope.detail.postStream.stream.firstOrNull != post.id) {
      return null;
    }
    return scope;
  }

  Post? find(int number) =>
      detail.postStream.posts.where((p) => p.postNumber == number).firstOrNull;

  Future<void> editCalendar(
    BuildContext context,
    Post post,
    DateTime? day,
  ) async {
    if (!post.canEdit || onEdit == null) return;
    final api = DiscourseService();
    final raw = await api.getPostRaw(post.id);
    if (!context.mounted) return;
    final source = raw == null ? null : await CalendarSource.find(raw);
    if (!context.mounted) return;
    // 无法唯一定位时，交给完整编辑器，避免用局部内容覆盖整篇首帖。
    if (source == null) {
      onEdit!(post);
      return;
    }
    final next = await source.edit(context, day: day, publish: true);
    if (!context.mounted || next == null || next == source.node.source) return;
    final saved = await api.updatePost(
      postId: post.id,
      raw: source.replace(next),
      originalText: source.raw,
    );
    if (context.mounted) onSaved(saved);
  }

  /// 不为每个日程加载一次帖子。用户点开未加载的楼层时才获取其编辑权限。
  Future<void> openEntry(BuildContext context, int number) async {
    if (onEdit == null) return onJump(number);
    final post =
        find(number) ??
        await DiscourseService().getPostByNumber(detail.id, number);
    if (!context.mounted) return;
    if (!post.canEdit) return onJump(number);
    final edit = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => FluxChoiceDialog(
        children: [
          FluxDialogOption(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(ctx.l10n.editor_calendarViewPost),
          ),
          FluxDialogOption(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ctx.l10n.editor_calendarEditEvent),
          ),
        ],
      ),
    );
    if (!context.mounted || edit == null) return;
    if (edit) {
      onEdit!(post);
    } else {
      onJump(number);
    }
  }

  @override
  bool updateShouldNotify(CalendarPostScope oldWidget) =>
      !identical(detail, oldWidget.detail) ||
      (onEdit == null) != (oldWidget.onEdit == null) ||
      (onReply == null) != (oldWidget.onReply == null);
}
