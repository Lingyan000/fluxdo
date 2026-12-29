import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show PluginBlockKind, PluginBlockNode;

import '../../l10n/s.dart';
import '../../models/topic.dart';
import '../markdown_editor/composer_elements.dart';
import '../markdown_editor/markdown_renderer.dart';
import 'calendar/calendar_view.dart';
import 'calendar/calendar_post_scope.dart';
import 'group_timezones.dart';

/// 编辑时展示将要发布的设置。帖子中的日历和成员时区由服务端数据补全。
class PluginBlockPreview extends StatelessWidget {
  const PluginBlockPreview({
    super.key,
    required this.node,
    this.post,
    this.onEditCalendar,
  });
  final EditCalendar? onEditCalendar;

  final PluginBlockNode node;
  final Post? post;

  @override
  Widget build(BuildContext context) {
    final s = context.l10n;
    final theme = FluxTheme.of(context);
    final attrs = node.attributes;
    final details = <String>[];
    final group = node.kind == PluginBlockKind.timezones
        ? attrs['group']
        : null;
    Widget? content;
    switch (node.kind) {
      case PluginBlockKind.timezones:
        final zones = post?.calendar?.groups[group];
        if (group != null && zones != null && zones.isNotEmpty) {
          content = GroupTimezones(group: group, zones: zones);
        } else if (post == null) {
          details.add(s.editor_timezoneMembers);
        }
      case PluginBlockKind.calendar:
        // 长帖会复用 HTML 分块，回复变化时首帖源码不变，日程仍需同步。
        final latest = CalendarPostScope.forPost(context, post)?.find(1);
        return CalendarView(
          node: node,
          post: latest ?? post,
          onEdit: onEditCalendar,
        );
      case PluginBlockKind.event:
        details.addAll([
          ?attrs['name'],
          [attrs['start'], attrs['end']].nonNulls.join(' – '),
          ?attrs['timezone'],
          ?attrs['location'],
        ]);
      case PluginBlockKind.policy:
        details.addAll([
          if (attrs['groups'] case final groups?)
            groups.split(',').map((g) => '@${g.trim()}').join(' '),
          if (attrs['version'] case final version?)
            '${s.editor_policyVersion} $version',
        ]);
    }
    return FluxSurface(
      color: theme.colorScheme.surfaceContainerLow,
      borderRadius: context.shapes.borderRadius(12),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                AppIcon(node.kind.icon, size: 20, color: context.emphasis.accent),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    node.kind.label(s),
                    style: theme.textTheme.titleSmall,
                  ),
                ),
                if (group != null)
                  Flexible(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: Text(
                        '@$group',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
            if (details.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                details.where((e) => e.isNotEmpty).join(' · '),
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            ?content,
            if (node.body.trim().isNotEmpty) ...[
              const SizedBox(height: 8),
              MarkdownBody(data: node.body),
            ],
          ],
        ),
      ),
    );
  }
}
