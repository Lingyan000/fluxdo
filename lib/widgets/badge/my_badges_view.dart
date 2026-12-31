import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/badge.dart';
import '../../utils/time_utils.dart';
import '../content/collapsed_html_content.dart';
import 'badge_medallion.dart';
import 'badge_ui_utils.dart';

class MyBadgesView extends StatelessWidget {
  const MyBadgesView({
    super.key,
    required this.username,
    required this.groups,
    required this.list,
    required this.columns,
    required this.topInset,
    required this.onOpen,
  });

  final String username;
  final Map<BadgeType, List<UserBadge>> groups;
  final bool list;
  final int columns;
  final double topInset;
  final ValueChanged<Badge> onOpen;

  @override
  Widget build(BuildContext context) => CustomScrollView(
    // 两种布局高度不同，切回时各自恢复阅读位置。
    key: PageStorageKey((username, list)),
    physics: const AlwaysScrollableScrollPhysics(),
    slivers: [
      SliverPadding(padding: EdgeInsets.only(top: topInset)),
      if (groups.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: FluxEmptyState(
            icon: AppEmptyIcon(AppIcons.medal),
            title: context.l10n.myBadges_empty,
          ),
        )
      else
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 10, 16, 32),
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(child: _Totals(groups)),
              for (final type in BadgeType.values)
                if (groups[type] case final badges?) ...[
                  SliverToBoxAdapter(child: _Heading(type)),
                  if (list)
                    SliverList.builder(
                      itemCount: badges.length,
                      itemBuilder: (context, index) => FluxListItem(
                        index: index,
                        count: badges.length,
                        gap: 2,
                        child: _BadgeRow(entry: badges[index], onOpen: onOpen),
                      ),
                    )
                  else
                    // 每行按最长名称自然撑高，避免固定宽高比裁切大字号。
                    SliverList.builder(
                      itemCount: (badges.length / columns).ceil(),
                      itemBuilder: (context, row) => Padding(
                        padding: EdgeInsets.only(top: row == 0 ? 0 : 20),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            for (
                              var i = row * columns;
                              i < (row + 1) * columns;
                              i++
                            )
                              Expanded(
                                child: i < badges.length
                                    ? _BadgeTile(
                                        entry: badges[i],
                                        onOpen: onOpen,
                                      )
                                    : const SizedBox.shrink(),
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
            ],
          ),
        ),
    ],
  );
}

class _Totals extends StatelessWidget {
  const _Totals(this.groups);
  final Map<BadgeType, List<UserBadge>> groups;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final label = theme.textTheme.labelMedium?.copyWith(
      color: theme.colors.secondary,
      fontWeight: FontWeight.w400,
      fontSize: 13,
    );
    final number = theme.textTheme.titleLarge?.copyWith(
      fontSize: 23,
      fontWeight: FontWeight.w600,
      height: 1.15,
    );
    final total = groups.values.fold(0, (sum, entries) => sum + entries.length);
    final caption = Text(
      context.l10n.myBadges_totalEarned,
      style: label,
      textAlign: TextAlign.center,
    );
    final amount = Text(
      '$total',
      style: number?.copyWith(fontSize: 26, color: theme.colors.accent),
    );
    final grades = [
      for (final type in BadgeType.values)
        Expanded(
          flex: 10,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(minHeight: 43),
                child: Center(
                  child: Text('${groups[type]?.length ?? 0}', style: number),
                ),
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  BadgeTypeDot(badgeMetal(context, type)),
                  const SizedBox(width: 5),
                  Flexible(
                    child: Text(
                      type.label,
                      style: label,
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
    ];

    return Container(
      padding: const EdgeInsets.fromLTRB(5, 10, 8, 15),
      decoration: ShapeDecoration(
        color: PageBackgroundScope.contentColor(
          context,
          theme.cardTheme.color ?? theme.colorScheme.surfaceContainerLow,
        ),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(20),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
          if (constraints.maxWidth < 290 * scale ||
              scale > 1.3 ||
              total >= 100) {
            return Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Wrap(
                  alignment: WrapAlignment.center,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 14,
                  children: [caption, amount],
                ),
                const SizedBox(height: 6),
                Row(children: grades),
              ],
            );
          }
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                flex: 13,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      height: 43,
                      child: Center(
                        child: CustomPaint(
                          painter: BadgeLaurel(
                            Color.lerp(
                              theme.colors.surface,
                              theme.colors.accent,
                              .65,
                            )!,
                          ),
                          child: SizedBox(
                            width: 80 * scale,
                            height: 37,
                            child: Center(child: amount),
                          ),
                        ),
                      ),
                    ),
                    caption,
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 10),
                child: Container(
                  width: 1,
                  height: 38,
                  color: theme.colorScheme.outlineVariant.withValues(
                    alpha: .46,
                  ),
                ),
              ),
              ...grades,
            ],
          );
        },
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.type);
  final BadgeType type;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 22, 4, 13),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth - 14),
              child: Semantics(
                header: true,
                child: Text(
                  BadgeUIUtils.getBadgeTypeName(type),
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    fontSize: 16,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: FluxDivider(
                height: 1,
                color: theme.colorScheme.outlineVariant.withValues(alpha: .46),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BadgeTile extends StatelessWidget {
  const _BadgeTile({required this.entry, required this.onOpen});
  final UserBadge entry;
  final ValueChanged<Badge> onOpen;

  @override
  Widget build(BuildContext context) {
    final badge = entry.badge!;
    // 角标过宽时移到名称后，留出完整的站点图案。
    final inline =
        entry.count > 1 &&
        (entry.count >= 100 || MediaQuery.textScalerOf(context).scale(14) > 21);
    return FluxPressable(
      onTap: () => onOpen(badge),
      borderRadius: context.shapes.borderRadius(16),
      child: Padding(
        padding: const EdgeInsets.all(3),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            BadgeMedallion(
              badge: badge,
              size: 61,
              count: inline ? 1 : entry.count,
            ),
            const SizedBox(height: 9),
            Text(
              inline ? '${badge.name} ×${entry.count}' : badge.name,
              textAlign: TextAlign.center,
              style: FluxTheme.of(context).textTheme.titleSmall
                  ?.copyWith(height: 1.4, fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
    );
  }
}

class _BadgeRow extends StatelessWidget {
  const _BadgeRow({required this.entry, required this.onOpen});
  final UserBadge entry;
  final ValueChanged<Badge> onOpen;

  @override
  Widget build(BuildContext context) {
    final badge = entry.badge!;
    final theme = FluxTheme.of(context);
    return FluxListRow(
      onTap: () => onOpen(badge),
      contentPadding: const EdgeInsets.symmetric(horizontal: 14),
      gap: 13,
      leading: BadgeMedallion(badge: badge, size: 43, ribbon: false),
      title: Wrap(
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Text(
            badge.name,
            style: theme.textTheme.titleMedium?.copyWith(
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          if (entry.count > 1)
            BadgeCount(
              count: entry.count,
              metal: badgeMetal(context, badge.badgeType),
            ),
        ],
      ),
      value: Text(
        TimeUtils.formatSmartDate(entry.grantedAt),
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colors.secondary,
        ),
      ),
      subtitle: badge.description.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 4),
              child: CollapsedHtmlContent(
                html: badge.description,
                textStyle: theme.textTheme.bodyMedium?.copyWith(
                  fontSize: 13.5,
                  color: theme.colors.secondary,
                ),
              ),
            ),
    );
  }
}
