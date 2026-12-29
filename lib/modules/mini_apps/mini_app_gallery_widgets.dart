import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../utils/platform_utils.dart';
import 'mini_app.dart';
import 'mini_app_icon.dart';
import 'mini_app_metadata.dart';

/// 发现与收藏筛选同一份目录，排序在切换时保持不变。
class MiniAppDirectoryFilters extends StatelessWidget {
  const MiniAppDirectoryFilters({
    super.key,
    required this.favorites,
    required this.onFavoritesChanged,
    required this.total,
    required this.sort,
    required this.onSort,
  });

  final bool favorites;
  final ValueChanged<bool>? onFavoritesChanged;
  final int total;
  final String sort;
  final ValueChanged<String> onSort;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return Padding(
      padding: const EdgeInsetsDirectional.fromSTEB(16, 4, 12, 8),
      child: LayoutBuilder(
        builder: (context, constraints) => Row(
          children: [
            Expanded(
              child: onFavoritesChanged == null
                  ? Text(
                      l.miniApp_count(total),
                      style: FluxTheme.of(context).textTheme.titleSmall,
                    )
                  : FluxSegmentedControl<bool>(
                      desktopAlignment: AlignmentDirectional.centerStart,
                      selected: favorites,
                      onSelected: onFavoritesChanged,
                      items: [
                        FluxSegment(value: false, label: l.miniApp_discover),
                        FluxSegment(value: true, label: l.miniApp_favorites),
                      ],
                    ),
            ),
            const SizedBox(width: FluxSpacing.small),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .48),
              child: FluxDropdown<String>(
                key: const ValueKey('mini-app-sort-menu'),
                tooltip: l.miniApp_sort,
                compact: true,
                isDense: true,
                menuMinWidth: 148,
                value: sort,
                items: [
                  FluxDropdownItem(value: 'latest', label: l.miniApp_latest),
                  FluxDropdownItem(value: 'hot', label: l.miniApp_hot),
                  FluxDropdownItem(value: 'rating', label: l.miniApp_rating),
                  FluxDropdownItem(value: 'used', label: l.miniApp_used),
                ],
                onChanged: (value) {
                  if (value != null && value != sort) onSort(value);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 单列和多列共用内容、按压反馈及详情入口，外层负责列表分组。
class MiniAppDiscoveryRow extends StatelessWidget {
  const MiniAppDiscoveryRow({
    super.key,
    required this.app,
    required this.onOpen,
    required this.onInfo,
    this.opening = false,
  });
  final MiniApp app;
  final VoidCallback onOpen, onInfo;
  final bool opening;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final secondary = theme.colorScheme.onSurfaceVariant;
    final description = app.description.trim().replaceAll(RegExp(r'\s+'), ' ');
    final author = app.author.isNotEmpty || app.authorUsername.isNotEmpty;
    return FluxListAction(
      key: ValueKey('mini-app-launch-${app.id}'),
      onTap: opening ? null : onOpen,
      onSecondaryTap: opening ? null : onInfo,
      onLongPress: opening || PlatformUtils.isDesktop ? null : onInfo,
      child: Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(16, 16, 4, 16),
        child: Row(
          children: [
            Stack(
              alignment: Alignment.center,
              children: [
                MiniAppIcon(app, size: 48),
                if (opening) const FluxSpinner(size: 24),
              ],
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          app.name,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (app.favorited) ...[
                        const SizedBox(width: 6),
                        AppIcon(
                          AppIcons.bookmark,
                          size: 16,
                          fill: 1,
                          color: context.emphasis.selected,
                          semanticLabel: context.l10n.miniApp_favorites,
                        ),
                      ],
                    ],
                  ),
                  if (description.isNotEmpty) ...[
                    const SizedBox(height: 2),
                    Text(
                      description,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: secondary,
                      ),
                      overflow: TextOverflow.ellipsis,
                      maxLines: 1,
                    ),
                  ],
                  if (author || app.ratingCount > 0 || app.usageCount > 0) ...[
                    const SizedBox(height: 6),
                    DefaultTextStyle(
                      style: theme.textTheme.bodySmall!.copyWith(
                        color: secondary,
                      ),
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 2,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (author) MiniAppDeveloper(app: app),
                          if (app.ratingCount > 0)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                AppIcon(
                                  AppIcons.star,
                                  fill: 1,
                                  size: 13,
                                  color: context.emphasis.selected,
                                ),
                                const SizedBox(width: 3),
                                Text(
                                  app.rating.toStringAsFixed(1),
                                  semanticsLabel: miniAppRating(context, app),
                                ),
                              ],
                            ),
                          if (app.usageCount > 0)
                            Text(context.l10n.miniApp_usage(app.usageCount)),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            FluxIconButton(
              label: context.l10n.miniApp_info,
              icon: AppIcon(AppIcons.about, size: 20),
              onPressed: opening ? null : onInfo,
              color: secondary,
            ),
          ],
        ),
      ),
    );
  }
}

class MiniAppDirectoryEmpty extends StatelessWidget {
  const MiniAppDirectoryEmpty({
    super.key,
    required this.favorites,
    required this.onDiscover,
  });
  final bool favorites;
  final VoidCallback onDiscover;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return FluxEmptyState(
      icon: AppEmptyIcon(favorites ? AppIcons.bookmark : AppIcons.searchEmpty),
      title: favorites ? l.miniApp_noFavorites : l.miniApp_empty,
      message: favorites ? l.miniApp_favoritesHint : l.miniApp_emptyHint,
      action: FluxButton(
        variant: FluxButtonVariant.plain,
        onPressed: onDiscover,
        child: Text(l.miniApp_discover),
      ),
    );
  }
}
