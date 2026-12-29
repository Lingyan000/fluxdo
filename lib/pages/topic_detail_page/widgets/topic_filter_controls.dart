import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../../l10n/s.dart';

/// 帖子筛选的当前状态与切换入口（底栏、宽屏阅读栏共用）
@immutable
class TopicFilterControls {
  const TopicFilterControls({
    this.hasSummary = false,
    this.isPostVoting = false,
    this.isSummaryMode = false,
    this.isActivityMode = false,
    this.isAuthorOnlyMode = false,
    this.usernameFilter,
    this.isOtherUserFilter = false,
    this.isTopLevelMode = false,
    this.isNestedMode = false,
    this.isLoading = false,
    this.onShowTopReplies,
    this.onShowByActivity,
    this.onShowAuthorOnly,
    this.onShowTopLevelReplies,
    this.onCancelFilter,
    this.onShowNestedView,
  });

  final bool hasSummary;
  final bool isPostVoting;
  final bool isSummaryMode;
  final bool isActivityMode;
  final bool isAuthorOnlyMode;
  final String? usernameFilter;
  final bool isOtherUserFilter;
  final bool isTopLevelMode;
  final bool isNestedMode;
  final bool isLoading;
  final VoidCallback? onShowTopReplies;
  final VoidCallback? onShowByActivity;
  final VoidCallback? onShowAuthorOnly;
  final VoidCallback? onShowTopLevelReplies;
  final VoidCallback? onCancelFilter;
  final VoidCallback? onShowNestedView;

  bool get hasActiveFilter =>
      isSummaryMode ||
      isActivityMode ||
      isAuthorOnlyMode ||
      isTopLevelMode ||
      isNestedMode;

  (AppIconSpec, String) active(BuildContext context) {
    final l10n = context.l10n;
    if (isSummaryMode) {
      return (AppIcons.hot, l10n.topicDetail_hotOnly);
    }
    if (isActivityMode) {
      return (AppIcons.history, l10n.topicDetail_sortByActivity);
    }
    if (isAuthorOnlyMode) {
      if (isOtherUserFilter &&
          usernameFilter != null &&
          usernameFilter!.isNotEmpty) {
        return (
          AppIcons.searchUser,
          l10n.topicDetail_userOnly(usernameFilter!),
        );
      }
      return (AppIcons.profile, l10n.topicDetail_authorOnly);
    }
    if (isTopLevelMode) {
      return (AppIcons.topLevelOnly, l10n.topicDetail_topLevelOnly);
    }
    if (isNestedMode) return (AppIcons.nestedView, l10n.nested_title);
    return (AppIcons.filter, l10n.topicDetail_filter);
  }
}

/// 筛选按钮：未激活时弹出筛选菜单，激活时高亮当前模式、点按取消。
/// 传入 [onOpenPanel] 时改为在底栏原地展开宫格面板（激活态同样打开面板以
/// 支持切换或取消）。
/// [showLabel] 为 true 时带文字（宽屏阅读栏），否则只有图标（底栏）。
class TopicFilterButton extends StatelessWidget {
  const TopicFilterButton({
    super.key,
    required this.controls,
    this.showLabel = false,
    this.openOnPress = true,
    this.onOpenPanel,
  });

  final TopicFilterControls controls;
  final bool showLabel;
  final bool openOnPress;
  final VoidCallback? onOpenPanel;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final c = controls;
    if (onOpenPanel != null && !showLabel) {
      final (icon, label) = c.active(context);
      return FluxIconButton(
        onPressed: onOpenPanel,
        label: c.hasActiveFilter
            ? label
            : context.l10n.topicDetail_moreOptions,
        icon: AppIcon(
          icon,
          fill: c.hasActiveFilter ? 1 : 0,
          color: c.hasActiveFilter ? context.emphasis.accent : null,
        ),
        style: c.hasActiveFilter
            ? FluxButtonStyle.fixed(
                backgroundColor: theme.colorScheme.primaryContainer,
              )
            : null,
        density: FluxDensity.compact,
      );
    }
    if (c.hasActiveFilter) {
      final (icon, label) = c.active(context);
      final onPressed = c.isLoading ? null : c.onCancelFilter;
      if (showLabel) {
        return FluxButton(
          variant: FluxButtonVariant.tonal,
          onPressed: onPressed,
          icon: AppIcon(icon, size: 18, fill: 1),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(child: Text(label, overflow: TextOverflow.ellipsis)),
              const SizedBox(width: 6),
              AppIcon(AppIcons.close, size: 16),
            ],
          ),
        );
      }
      return FluxIconButton(
        onPressed: onPressed,
        label: label,
        icon: AppIcon(icon, fill: 1, color: context.emphasis.accent),
        style: FluxButtonStyle.fixed(
          backgroundColor: theme.colorScheme.primaryContainer,
        ),
        density: FluxDensity.compact,
      );
    }

    return FluxMenuButton<String>(
      openOnPress: openOnPress,
      enabled: !c.isLoading,
      style: FluxButtonStyle.fixed(density: FluxDensity.compact),
      icon: showLabel ? null : AppIcon(AppIcons.filter),
      iconColor: theme.colorScheme.onSurfaceVariant,
      tooltip: context.l10n.topicDetail_filter,
      onSelected: (value) {
        switch (value) {
          case 'hot':
            c.onShowTopReplies?.call();
          case 'activity':
            c.onShowByActivity?.call();
          case 'author':
            c.onShowAuthorOnly?.call();
          case 'top_level':
            c.onShowTopLevelReplies?.call();
          case 'nested':
            c.onShowNestedView?.call();
        }
      },
      itemBuilder: (context) => [
        if (c.isPostVoting)
          _menuItem(
            theme,
            'activity',
            AppIcons.history,
            context.l10n.topicDetail_sortByActivity,
          ),
        if (c.hasSummary)
          _menuItem(
            theme,
            'hot',
            AppIcons.hot,
            context.l10n.topicDetail_hotOnly,
          ),
        _menuItem(
          theme,
          'author',
          AppIcons.profile,
          context.l10n.topicDetail_authorOnly,
        ),
        _menuItem(
          theme,
          'top_level',
          AppIcons.topLevelOnly,
          context.l10n.topicDetail_topLevelOnly,
        ),
        const FluxMenuDivider(),
        _menuItem(
          theme,
          'nested',
          AppIcons.nestedView,
          context.l10n.nested_title,
        ),
      ],
      child: showLabel
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  AppIcon(
                    AppIcons.filter,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    context.l10n.topicDetail_filter,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            )
          : null,
    );
  }

  FluxMenuItem<String> _menuItem(
    FluxThemeData theme,
    String value,
    AppIconSpec icon,
    String label,
  ) {
    return FluxMenuItem(
      value: value,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          AppIcon(icon, size: 20, color: theme.colorScheme.onSurface),
          const SizedBox(width: 12),
          Text(label),
        ],
      ),
    );
  }
}
