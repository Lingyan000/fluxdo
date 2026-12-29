import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../providers/topic_list/filter_provider.dart';
import '../../providers/topic_list/sort_provider.dart';
import '../common/topic_badges.dart';
import 'filter_dropdown.dart';
import '../../l10n/s.dart';

/// 筛选选项定义
List<(TopicListFilter, String)> get filterOptions => [
  (TopicListFilter.latest, S.current.topic_filterLatest),
  (TopicListFilter.newTopics, S.current.topic_filterNew),
  (TopicListFilter.unread, S.current.topic_filterUnread),
  (TopicListFilter.unseen, S.current.topic_filterUnseen),
  (TopicListFilter.top, S.current.topic_filterTop),
  (TopicListFilter.hot, S.current.topic_filterHot),
];

/// 获取筛选模式的显示名称
String filterLabel(TopicListFilter filter) {
  for (final option in filterOptions) {
    if (option.$1 == filter) return option.$2;
  }
  return S.current.topic_filterLatest;
}

/// 分类和标签页的筛选行，与上方标题共用 [FluxPageBar] 的背景。
class SortAndTagsBar extends StatelessWidget implements PreferredSizeWidget {
  final TopicListFilter currentFilter;
  final bool isLoggedIn;
  final ValueChanged<TopicListFilter> onFilterChanged;
  final NewSubset currentSubset;
  final ValueChanged<NewSubset> onSubsetChanged;
  final TopicSortOrder currentOrder;
  final bool ascending;
  final ValueChanged<TopicSortOrder> onOrderChanged;
  final VoidCallback onToggleAscending;
  final List<String> selectedTags;
  final ValueChanged<String> onTagRemoved;
  final VoidCallback? onAddTag;

  const SortAndTagsBar({
    super.key,
    required this.currentFilter,
    required this.isLoggedIn,
    required this.onFilterChanged,
    required this.currentSubset,
    required this.onSubsetChanged,
    required this.currentOrder,
    required this.ascending,
    required this.onOrderChanged,
    required this.onToggleAscending,
    required this.selectedTags,
    required this.onTagRemoved,
    this.onAddTag,
  });

  @override
  Size get preferredSize => const Size.fromHeight(FluxSpacing.touchTarget);

  @override
  Widget build(BuildContext context) {
    final colorScheme = FluxTheme.of(context).colorScheme;

    // 新话题子筛选、计数和长标签同时出现时，窄屏仍可滑到末端操作。
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: FluxBarActionGroup.inset),
      child: Row(
        children: [
          FilterDropdown(
            currentFilter: currentFilter,
            isLoggedIn: isLoggedIn,
            onFilterChanged: onFilterChanged,
          ),
          if (currentFilter == TopicListFilter.newTopics) ...[
            const SizedBox(width: 4),
            NewSubsetDropdown(
              currentSubset: currentSubset,
              onSubsetChanged: onSubsetChanged,
            ),
          ],
          const SizedBox(width: 4),
          OrderDropdown(
            currentOrder: currentOrder,
            ascending: ascending,
            onOrderChanged: onOrderChanged,
            onToggleAscending: onToggleAscending,
          ),
          const SizedBox(width: 8),
          for (final tag in selectedTags)
            Padding(
              padding: const EdgeInsetsDirectional.only(end: 6),
              child: RemovableTagBadge(
                name: tag,
                onDeleted: () => onTagRemoved(tag),
                size: const BadgeSize(
                  padding: EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  radius: 6,
                  iconSize: 12,
                  fontSize: 12,
                ),
              ),
            ),
          if (onAddTag != null)
            _AddTagButton(colorScheme: colorScheme, onTap: onAddTag!),
        ],
      ),
    );
  }
}

class _AddTagButton extends StatelessWidget {
  final FluxPalette colorScheme;
  final VoidCallback onTap;

  const _AddTagButton({required this.colorScheme, required this.onTap});

  @override
  Widget build(BuildContext context) {
    return FluxPressable(
      onTap: onTap,
      semanticLabel: context.l10n.topic_addTags,
      minimumTarget: FluxTheme.of(context).density.minTarget,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(6),
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: ShapeDecoration(
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(6),
            side: BorderSide(
              color: colorScheme.outlineVariant.withValues(alpha: 0.5),
            ),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon(
              AppIcons.add,
              size: 14,
              color: colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 2),
            AppIcon(
              AppIcons.tag,
              size: 14,
              color: colorScheme.onSurfaceVariant,
            ),
          ],
        ),
      ),
    );
  }
}
