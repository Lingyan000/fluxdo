import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/category.dart';
import '../../models/user.dart';
import '../../models/topic.dart';
import '../../models/user_group.dart';
import '../../providers/selected_topic_provider.dart';
import '../../utils/category_navigation.dart';
import '../../utils/color_utils.dart';
import '../../utils/link_launcher.dart';
import '../../widgets/common/relative_time_text.dart';
import '../../widgets/common/smart_avatar.dart';
import '../../widgets/user/activity_post_card.dart';

/// 表头和成员行共享列宽、间距及断点，排序按钮的反馈区域留在各自列内。
class GroupMemberColumns extends StatelessWidget {
  const GroupMemberColumns({
    super.key,
    required this.children,
    this.cellPadding = defaultCellPadding,
  }) : assert(children.length == 4);

  static const defaultCellPadding = EdgeInsets.symmetric(horizontal: 8);
  final List<Widget> children;
  final EdgeInsetsGeometry cellPadding;

  static bool isWide(BuildContext context, double width) =>
      width >= 680 && MediaQuery.textScalerOf(context).scale(14) < 22;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      for (var index = 0; index < children.length; index++) ...[
        if (index > 0) const SizedBox(width: 16),
        Expanded(
          flex: index == 0 ? 3 : 1,
          child: Padding(padding: cellPadding, child: children[index]),
        ),
      ],
    ],
  );
}

class GroupMemberTile extends StatelessWidget {
  const GroupMemberTile({
    super.key,
    required this.user,
    required this.owner,
    required this.position,
    this.joinedAt,
  });

  static const _avatarSize = 40.0;
  static const _gap = 12.0;
  static const _padding = EdgeInsets.symmetric(
    horizontal: FluxSpacing.medium,
    vertical: 12,
  );
  final ({int index, int count}) position;
  final User user;
  final bool owner;
  final DateTime? joinedAt;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final dates = [
      (AppIcons.login, context.l10n.group_joinedAt, joinedAt),
      (
        AppIcons.comment,
        context.l10n.userProfile_lastPosted,
        user.lastPostedAt,
      ),
      (
        AppIcons.clock,
        context.l10n.userProfile_lastSeen,
        user.lastSeenAt,
      ),
    ];
    final identity = Row(
      children: [
        SmartAvatar(
          imageUrl: user.getAvatarUrl(size: 96),
          radius: _avatarSize / 2,
          fallbackText: user.username,
          backgroundColor: theme.colorScheme.surfaceContainerHighest,
          foregroundColor: theme.colorScheme.onSurfaceVariant,
        ),
        const SizedBox(width: _gap),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                user.name?.isNotEmpty == true ? user.name! : user.username,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.titleSmall,
              ),
              Text(
                '@${user.username}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
        if (owner)
          FluxTooltip(
            message: context.l10n.group_owner,
            child: AppIcon(
              AppIcons.verifiedUser,
              size: 20,
              color: context.emphasis.accent,
            ),
          ),
      ],
    );
    Widget content(bool wide) {
      if (wide) {
        return GroupMemberColumns(
          children: [
            identity,
            for (final (_, _, date) in dates)
              date == null
                  ? Text(
                      context.l10n.common_unknown,
                      style: theme.textTheme.bodySmall,
                    )
                  : RelativeTimeText(
                      dateTime: date,
                      style: theme.textTheme.bodySmall,
                    ),
          ],
        );
      }
      final metadata = [
        for (final (icon, label, date) in dates)
          if (date != null)
            FluxTooltip(
              message: label,
              child: Semantics(
                label: label,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AppIcon(
                      icon,
                      size: 14,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 4),
                    Flexible(
                      child: RelativeTimeText(
                        dateTime: date,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
      ];
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          identity,
          if (metadata.isNotEmpty) ...[
            const SizedBox(height: 10),
            Wrap(spacing: 16, runSpacing: 8, children: metadata),
          ],
        ],
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final wide = GroupMemberColumns.isWide(
          context,
          constraints.maxWidth - _padding.horizontal,
        );
        // 窄屏的时间信息另起一行占满正文宽度，分隔线保留同样的起点。
        final fullWidthDates = !wide && dates.any((entry) => entry.$3 != null);
        return FluxListItem(
          index: position.index,
          count: position.count,
          gap: FluxListGroup.defaultGap,
          dividerInsets: fullWidthDates
              ? FluxListGroup.defaultDividerInsets
              : FluxListGroup.dividerAfterLeading(
                  _avatarSize,
                  gap: _gap,
                  start: _padding.left +
                      (wide ? GroupMemberColumns.defaultCellPadding.left : 0),
                ),
          child: FluxListAction(
            onTap: () => EmbeddedStackScope.openProfile(context, user.username),
            child: Padding(padding: _padding, child: content(wide)),
          ),
        );
      },
    );
  }
}

class GroupPostTile extends StatelessWidget {
  const GroupPostTile({
    super.key,
    required this.post,
    required this.position,
    this.category,
    this.categories = const {},
  });

  final ({int index, int count}) position;
  final GroupActivityPost post;
  final Category? category;
  final Map<int, Category> categories;

  @override
  Widget build(BuildContext context) => ActivityPostCard(
    position: position,
    inset: false,
    title: post.title,
    author: TopicUser(
      id: post.user.id,
      username: post.user.username,
      name: post.user.name,
      avatarTemplate: post.user.avatarTemplate ?? '',
    ),
    actionLabel: post.postNumber == 1
        ? context.l10n.userProfile_actionCreatedTopic
        : context.l10n.common_reply,
    actionIcon: post.postNumber == 1 ? AppIcons.article : AppIcons.reply,
    occurredAt: post.createdAt,
    postNumber: post.postNumber,
    excerpt: post.excerpt,
    bodyFirst: post.postNumber > 1,
    categoryId: post.categoryId,
    categories: {...categories, ?category?.id: ?category},
    onTap: () =>
        launchContentLink(context, '/t/${post.topicId}/${post.postNumber}'),
  );
}

class GroupCategoryLabel extends StatelessWidget {
  const GroupCategoryLabel({super.key, required this.category});
  final Category category;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      AppIcon(
        AppIcons.dot,
        size: 8,
        color: ColorUtils.category(category.color, FluxTheme.of(context)),
      ),
      const SizedBox(width: 8),
      Flexible(
        child: Text(
          category.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: FluxTheme.of(context).textTheme.labelLarge,
        ),
      ),
    ],
  );
}

class GroupPermissionTile extends StatelessWidget {
  const GroupPermissionTile({
    super.key,
    required this.permission,
    required this.position,
  });
  final ({int index, int count}) position;
  final GroupCategoryPermission permission;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final label = switch (permission.type) {
      1 => context.l10n.group_permissionFull,
      2 => context.l10n.group_permissionReply,
      3 => context.l10n.group_permissionRead,
      _ => context.l10n.group_permissionOther,
    };
    final icon = switch (permission.type) {
      1 => AppIcons.editNote,
      2 => AppIcons.discussion,
      3 => AppIcons.preview,
      _ => AppIcons.folderOpen,
    };
    return FluxListAction(
      onTap: () => openCategoryPage(
        context,
        permission.category.id,
        useWorkspace: false,
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final wide =
                constraints.maxWidth >= 680 &&
                MediaQuery.textScalerOf(context).scale(14) < 22;
            return Row(
              children: [
                AppIcon(icon, size: 24, color: theme.colorScheme.onSurfaceVariant),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      GroupCategoryLabel(category: permission.category),
                      if (!wide) ...[
                        const SizedBox(height: 6),
                        Text(
                          label,
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
                if (wide) ...[
                  const SizedBox(width: 24),
                  Text(
                    label,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                const SizedBox(width: 12),
                AppIcon(AppIcons.chevronRight, size: 20),
              ],
            );
          },
        ),
      ),
    );
  }
}
