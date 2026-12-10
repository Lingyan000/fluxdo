import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/topic_list/filter_provider.dart';
import '../../providers/topic_list/sort_provider.dart';
import '../../providers/topic_list/tab_state_provider.dart';
import '../../providers/message_bus/topic_tracking_providers.dart';
import 'sort_and_tags_bar.dart';

import 'package:common_ui/common_ui.dart';

import '../../l10n/s.dart';

/// 下拉样式
enum DropdownStyle {
  /// 带背景框完整版（用于排序栏）
  normal,

  /// 紧凑版图标 + 文字（用于折叠状态）
  compact,
}

/// 筛选下拉公共组件（原 SortDropdown）
class FilterDropdown extends ConsumerWidget {
  final TopicListFilter currentFilter;
  final bool isLoggedIn;
  final ValueChanged<TopicListFilter> onFilterChanged;
  final DropdownStyle style;

  const FilterDropdown({
    super.key,
    required this.currentFilter,
    required this.isLoggedIn,
    required this.onFilterChanged,
    this.style = DropdownStyle.normal,
  });

  /// 仅供测试：观测 FilterDropdown build 次数。
  @visibleForTesting
  static VoidCallback? debugOnBuild;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    assert(() {
      debugOnBuild?.call();
      return true;
    }());
    final colorScheme = Theme.of(context).colorScheme;

    // 精准 .select 仅订阅当前按钮真实展示所需的计数；未登录或不展示计数的筛选模式不订阅。
    final needsButtonCount =
        isLoggedIn &&
        (currentFilter == TopicListFilter.newTopics ||
            currentFilter == TopicListFilter.unread);
    final categoryId = needsButtonCount
        ? ref.watch(currentTabCategoryIdProvider)
        : null;
    final buttonCount = needsButtonCount
        ? ref.watch(
            topicTrackingCountsProvider(categoryId).select(
              (counts) => _countForFilter(
                currentFilter,
                counts.newCount,
                counts.unreadCount,
              ),
            ),
          )
        : 0;

    /// 获取当前筛选按钮的显示文本（带计数）
    String buttonLabel() {
      final base = filterLabel(currentFilter);
      if (buttonCount > 0) return '$base ($buttonCount)';
      return base;
    }

    return SwipeDismissiblePopupMenuButton<TopicListFilter>(
      onSelected: onFilterChanged,
      offset: const Offset(0, 36),
      shape: RoundedSuperellipseBorder(borderRadius: context.shapes.borderRadius(12)),
      tooltip: S.current.topic_filterTooltip(filterLabel(currentFilter)),
      itemBuilder: (context) {
        final menuCategoryId = isLoggedIn
            ? ref.read(currentTabCategoryIdProvider)
            : null;
        final menuCounts = isLoggedIn
            ? ref.read(topicTrackingCountsProvider(menuCategoryId))
            : (newCount: 0, unreadCount: 0);

        String optionLabel(TopicListFilter filter, String baseLabel) {
          final count = _countForFilter(
            filter,
            menuCounts.newCount,
            menuCounts.unreadCount,
          );
          if (count > 0) return '$baseLabel ($count)';
          return baseLabel;
        }

        return filterOptions
            .where(
              (option) =>
                  isLoggedIn ||
                  (option.$1 != TopicListFilter.newTopics &&
                      option.$1 != TopicListFilter.unread &&
                      option.$1 != TopicListFilter.unseen),
            )
            .map(
              (option) => PopupMenuItem<TopicListFilter>(
                value: option.$1,
                child: Row(
                  children: [
                    if (option.$1 == currentFilter)
                      Icon(
                        Symbols.check_rounded,
                        size: 16,
                        color: context.emphasis.selected,
                      )
                    else
                      const SizedBox(width: 16),
                    const SizedBox(width: 8),
                    Text(optionLabel(option.$1, option.$2)),
                  ],
                ),
              ),
            )
            .toList();
      },
      child: style == DropdownStyle.compact
          ? _buildCompactChild(colorScheme, buttonLabel())
          : _buildNormalChild(colorScheme, buttonLabel()),
    );
  }

  /// 根据筛选类型返回对应计数
  static int _countForFilter(
    TopicListFilter filter,
    int newCount,
    int unreadCount,
  ) {
    switch (filter) {
      case TopicListFilter.newTopics:
        return newCount + unreadCount;
      case TopicListFilter.unread:
        return unreadCount;
      default:
        return 0;
    }
  }

  Widget _buildNormalChild(ColorScheme colorScheme, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: ShapeDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        shape: RoundedSuperellipseBorder(
          borderRadius: UiShapes.current.borderRadius(8),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: colorScheme.onSurface,
            ),
          ),
          const SizedBox(width: 2),
          Icon(
            Symbols.arrow_drop_down_rounded,
            size: 18,
            color: colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }

  Widget _buildCompactChild(ColorScheme colorScheme, String label) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Symbols.filter_list_rounded,
            size: 18,
            color: colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 2),
          Text(
            label,
            style: TextStyle(fontSize: 12, color: colorScheme.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

/// 排序下拉组件（真正的字段排序）
class OrderDropdown extends StatelessWidget {
  final TopicSortOrder currentOrder;
  final bool ascending;
  final ValueChanged<TopicSortOrder> onOrderChanged;
  final VoidCallback onToggleAscending;
  final DropdownStyle style;

  const OrderDropdown({
    super.key,
    required this.currentOrder,
    required this.ascending,
    required this.onOrderChanged,
    required this.onToggleAscending,
    this.style = DropdownStyle.normal,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isActive = currentOrder != TopicSortOrder.defaultOrder;

    return SwipeDismissiblePopupMenuButton<TopicSortOrder>(
      onSelected: (order) {
        if (order == currentOrder && order != TopicSortOrder.defaultOrder) {
          // 再次点击已选中的排序项时，切换升降序
          onToggleAscending();
        } else {
          onOrderChanged(order);
        }
      },
      offset: const Offset(0, 36),
      shape: RoundedSuperellipseBorder(borderRadius: context.shapes.borderRadius(12)),
      tooltip: S.current.topic_sortTooltip(currentOrder.label),
      itemBuilder: (context) {
        return TopicSortOrder.values.map((order) {
          final isSelected = order == currentOrder;
          return PopupMenuItem<TopicSortOrder>(
            value: order,
            child: Row(
              children: [
                if (isSelected)
                  Icon(
                    Symbols.check_rounded,
                    size: 16,
                    color: context.emphasis.selected,
                  )
                else
                  const SizedBox(width: 16),
                const SizedBox(width: 8),
                Expanded(child: Text(order.label)),
                // 当前选中的非默认项显示方向箭头
                if (isSelected && order != TopicSortOrder.defaultOrder)
                  Icon(
                    ascending
                        ? Symbols.arrow_upward_rounded
                        : Symbols.arrow_downward_rounded,
                    size: 14,
                    color: context.emphasis.selected,
                  ),
              ],
            ),
          );
        }).toList();
      },
      child: style == DropdownStyle.compact
          ? _buildCompactChild(context, colorScheme, isActive)
          : _buildNormalChild(context, colorScheme, isActive),
    );
  }

  Widget _buildNormalChild(
    BuildContext context,
    ColorScheme colorScheme,
    bool isActive,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: ShapeDecoration(
        color: isActive
            ? colorScheme.primaryContainer.withValues(alpha: 0.3)
            : colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        shape: RoundedSuperellipseBorder(
          borderRadius: UiShapes.current.borderRadius(8),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            currentOrder.label,
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: isActive ? context.emphasis.selected : colorScheme.onSurface,
            ),
          ),
          const SizedBox(width: 2),
          if (isActive)
            Icon(
              ascending
                  ? Symbols.arrow_upward_rounded
                  : Symbols.arrow_downward_rounded,
              size: 14,
              color: context.emphasis.selected,
            )
          else
            Icon(
              Symbols.arrow_drop_down_rounded,
              size: 18,
              color: colorScheme.onSurfaceVariant,
            ),
        ],
      ),
    );
  }

  Widget _buildCompactChild(
    BuildContext context,
    ColorScheme colorScheme,
    bool isActive,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            Symbols.sort_rounded,
            size: 18,
            color: isActive
                ? context.emphasis.selected
                : colorScheme.onSurfaceVariant,
          ),
          if (isActive) ...[
            const SizedBox(width: 2),
            Text(
              currentOrder.label,
              style: TextStyle(fontSize: 12, color: context.emphasis.selected),
            ),
            Icon(
              ascending
                  ? Symbols.arrow_upward_rounded
                  : Symbols.arrow_downward_rounded,
              size: 12,
              color: context.emphasis.selected,
            ),
          ],
        ],
      ),
    );
  }
}

/// 「新话题」子过滤下拉组件
class NewSubsetDropdown extends StatelessWidget {
  final NewSubset currentSubset;
  final ValueChanged<NewSubset> onSubsetChanged;
  final bool compact;

  const NewSubsetDropdown({
    super.key,
    required this.currentSubset,
    required this.onSubsetChanged,
    this.compact = false,
  });

  String _shortLabel(NewSubset subset) {
    switch (subset) {
      case NewSubset.all:
        return S.current.topic_filterNewAllShort;
      case NewSubset.topics:
        return S.current.topic_filterNewTopicsShort;
      case NewSubset.replies:
        return S.current.topic_filterNewRepliesShort;
    }
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final isActive = currentSubset != NewSubset.all;

    return SwipeDismissiblePopupMenuButton<NewSubset>(
      onSelected: onSubsetChanged,
      offset: const Offset(0, 36),
      shape: RoundedSuperellipseBorder(borderRadius: context.shapes.borderRadius(12)),
      tooltip: _shortLabel(currentSubset),
      itemBuilder: (context) {
        return NewSubset.values.map((subset) {
          final isSelected = subset == currentSubset;
          return PopupMenuItem<NewSubset>(
            value: subset,
            child: Row(
              children: [
                if (isSelected)
                  Icon(
                    Symbols.check_rounded,
                    size: 16,
                    color: context.emphasis.selected,
                  )
                else
                  const SizedBox(width: 16),
                const SizedBox(width: 8),
                Text(_shortLabel(subset)),
              ],
            ),
          );
        }).toList();
      },
      child: compact
          ? _buildCompactChild(context, colorScheme, isActive)
          : _buildNormalChild(context, colorScheme, isActive),
    );
  }

  Widget _buildNormalChild(
    BuildContext context,
    ColorScheme colorScheme,
    bool isActive,
  ) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: ShapeDecoration(
        color: isActive
            ? colorScheme.primaryContainer.withValues(alpha: 0.3)
            : colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        shape: RoundedSuperellipseBorder(
          borderRadius: UiShapes.current.borderRadius(8),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            _shortLabel(currentSubset),
            style: TextStyle(
              fontSize: 13,
              fontWeight: FontWeight.w500,
              color: isActive ? colorScheme.primary : colorScheme.onSurface,
            ),
          ),
          const SizedBox(width: 2),
          Icon(
            Symbols.arrow_drop_down_rounded,
            size: 18,
            color: colorScheme.onSurfaceVariant,
          ),
        ],
      ),
    );
  }

  Widget _buildCompactChild(
    BuildContext context,
    ColorScheme colorScheme,
    bool isActive,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            isActive ? Symbols.filter_alt_rounded : Symbols.filter_list_rounded,
            size: 18,
            color: isActive
                ? colorScheme.primary
                : colorScheme.onSurfaceVariant,
          ),
          if (isActive)
            Text(
              _shortLabel(currentSubset),
              style: TextStyle(fontSize: 11, color: colorScheme.primary),
            ),
        ],
      ),
    );
  }
}
