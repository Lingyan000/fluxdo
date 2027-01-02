import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../theme/theme_style.dart';
import '../../utils/responsive.dart';
import 'topic_card_appearance.dart';

/// 置顶话题分组的形状：标题行与各置顶话题按分段卡片的规则逐项绘制
/// （[FluxListItem]），外观随主题的分段卡片样式切换。
abstract final class PinnedTopicsGroup {
  static const double outerRadius = TopicCardAppearance.cardRadius;
  static const double innerRadius = 0;
  static const double trailingGap = TopicCardAppearance.cardGap;

  /// 每行仍可独立懒加载。描边和平铺由 FluxListItem 自带分隔线。
  static Widget item(
    BuildContext context, {
    required int index,
    required int count,
    required Widget child,
    Color? color,
    BorderSide side = BorderSide.none,
    double dividerIndent = 12,
  }) {
    final mode = FluxListGroupStyle.of(context).mode;
    final base = mode == FluxListMode.flat
        ? FluxSwatches.transparent
        : TopicCardAppearance.of(FluxTheme.of(context)).background(context);
    return Padding(
      padding: EdgeInsets.only(bottom: index == count - 1 ? trailingGap : 0),
      child: FluxListItem(
        index: index,
        count: count,
        outerRadius: outerRadius,
        innerRadius: innerRadius,
        color: color ?? base,
        side: side,
        dividerInsets: EdgeInsetsDirectional.only(
          start: dividerIndent,
          end: 12,
        ),
        child: mode == FluxListMode.segmented && index > 0
            ? Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FluxDivider.list(indent: dividerIndent, endIndent: 12),
                  child,
                ],
              )
            : child,
      ),
    );
  }
}

/// 置顶话题分组入口，折叠时仍可查看数量并一键已读。
class PinnedTopicsHeader extends StatelessWidget {
  const PinnedTopicsHeader({
    super.key,
    required this.count,
    required this.unreadCount,
    required this.expanded,
    required this.markingRead,
    required this.onToggle,
    this.onMarkRead,
    this.followsReadLater = false,
  });

  final int count;
  final int unreadCount;
  final bool expanded;
  final bool markingRead;
  final VoidCallback onToggle;
  final VoidCallback? onMarkRead;
  final bool followsReadLater;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final index = followsReadLater ? 1 : 0;
    final segments = index + 1 + (expanded ? count : 0);
    final title = Row(
      children: [
        Flexible(
          child: ExcludeSemantics(
            child: Text(
              context.l10n.topics_pinnedTitle,
              style: context.themeStyle.detail == DetailStyle.editorial
                  ? theme.textTheme.titleMedium
                  : theme.textTheme.labelLarge,
            ),
          ),
        ),
        if (unreadCount > 0) ...[
          const SizedBox(width: 4),
          FluxBadge(
            label: Text(
              '$unreadCount',
              semanticsLabel: context.l10n.topics_viewUnreadTopics(unreadCount),
            ),
          ),
        ],
      ],
    );
    final shape = RoundedSuperellipseBorder(
      borderRadius: FluxListItem.borderRadiusOf(
        context,
        index: index,
        count: segments,
        outerRadius: PinnedTopicsGroup.outerRadius,
        innerRadius: PinnedTopicsGroup.innerRadius,
      ),
    );
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: Breakpoints.maxContentWidth,
        ),
        child: PinnedTopicsGroup.item(
          context,
          index: index,
          count: segments,
          dividerIndent: 38,
          child: Row(
            children: [
              Expanded(
                child: Semantics(
                  button: true,
                  expanded: expanded,
                  label: context.l10n.topics_pinnedCount(count),
                  child: FluxPressable(
                    key: const ValueKey('pinned-topics-toggle'),
                    onTap: onToggle,
                    shape: shape,
                    child: Container(
                      constraints: const BoxConstraints(minHeight: 48),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 8,
                      ),
                      child: Row(
                        children: [
                          AppIcon(
                            AppIcons.pin,
                            size: 17,
                            color: colors.onSurfaceVariant,
                          ),
                          const SizedBox(width: 9),
                          Expanded(child: title),
                          const SizedBox(width: 8),
                          ExcludeSemantics(
                            child: Text(
                              '$count',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                          const SizedBox(width: 4),
                          AnimatedRotation(
                            turns: expanded ? 0.5 : 0,
                            duration:
                                (MediaQuery.disableAnimationsOf(context) ||
                                    MediaQuery.reduceMotionOf(context))
                                ? Duration.zero
                                : const Duration(milliseconds: 180),
                            child: AppIcon(
                              AppIcons.chevronDown,
                              size: 20,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
              if (onMarkRead != null || markingRead)
                FluxIconButton(
                  key: const ValueKey('pinned-topics-mark-read'),
                  label: context.l10n.topics_markPinnedRead,
                  onPressed: markingRead ? null : onMarkRead,
                  constraints: const BoxConstraints(
                    minWidth: 48,
                    minHeight: 48,
                  ),
                  icon: markingRead
                      ? const FluxSpinner(size: 20)
                      : AppIcon(AppIcons.checkAll, size: 20),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
