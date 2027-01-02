import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:common_ui/common_ui.dart';

import '../../providers/topic_list/filter_provider.dart';
import '../../providers/topic_list/sort_provider.dart';
import '../../providers/topic_list/tab_state_provider.dart';
import '../../providers/message_bus/topic_tracking_providers.dart';
import '../../l10n/s.dart';
import 'sort_and_tags_bar.dart' show filterOptions, filterLabel;

/// 忽略动作的菜单值哨兵（与筛选/排序/子过滤的枚举值区分）
const _dismissAllValue = #topicFilterMenuDismissAll;

/// 「添加标签」动作哨兵
const _selectTagsValue = #topicFilterMenuSelectTags;

/// 聚合筛选菜单：一颗按钮收编原「筛选下拉 + 新话题子过滤下拉 + 排序
/// 下拉 + 忽略按钮」四个分立控件，是首页头部三行瘦身为两行的支点。
///
/// 菜单结构：筛选模式（带计数）/「新」子过滤（仅该模式下出现）/
/// 排序级联子菜单（再选已选项切换升降序）/ 标签入口 / 上下文动作。
/// 上下箭头表示可切换当前筛选，标题模式以底色变化反馈菜单开合。
class TopicFilterMenuButton extends ConsumerStatefulWidget {
  final TopicListFilter currentFilter;
  final bool isLoggedIn;
  final ValueChanged<TopicListFilter> onFilterChanged;
  final NewSubset currentSubset;
  final ValueChanged<NewSubset> onSubsetChanged;
  final TopicSortOrder currentOrder;
  final bool ascending;
  final ValueChanged<TopicSortOrder> onOrderChanged;
  final VoidCallback onToggleAscending;

  /// 非 null 时菜单尾部出现「忽略」动作项（new/unread 筛选的上下文动作）
  final VoidCallback? onDismissAll;

  /// 非 null 时菜单出现「按标签筛选」入口（拉起 TagSelectionSheet）；
  /// 已选标签数量 > 0 时入口带计数
  final VoidCallback? onSelectTags;
  final int selectedTagCount;

  /// 首页使用标题样式，列表页使用内嵌样式。
  final bool titleStyle;

  /// 首页折叠时在筛选名称前显示当前栏目。
  final Widget? titlePrefix;

  const TopicFilterMenuButton({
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
    this.onDismissAll,
    this.onSelectTags,
    this.selectedTagCount = 0,
    this.titleStyle = false,
    this.titlePrefix,
  });

  /// 仅供测试：观测 TopicFilterMenuButton build 次数。
  @visibleForTesting
  static VoidCallback? debugOnBuild;

  @override
  ConsumerState<TopicFilterMenuButton> createState() =>
      _TopicFilterMenuButtonState();
}

class _TopicFilterMenuButtonState extends ConsumerState<TopicFilterMenuButton> {
  /// 菜单开合态用于更新筛选图标的颜色。
  bool _menuOpen = false;

  void _setMenuOpen(bool open) {
    if (_menuOpen == open || !mounted) return;
    setState(() => _menuOpen = open);
  }

  @override
  Widget build(BuildContext context) {
    assert(() {
      TopicFilterMenuButton.debugOnBuild?.call();
      return true;
    }());
    final colorScheme = FluxTheme.of(context).colorScheme;

    // 精准 .select 仅订阅当前按钮真实展示所需的计数；未登录或不展示计数的筛选模式不订阅。
    final needsButtonCount =
        widget.isLoggedIn &&
        (widget.currentFilter == TopicListFilter.newTopics ||
            widget.currentFilter == TopicListFilter.unread);
    final categoryId = needsButtonCount
        ? ref.watch(currentTabCategoryIdProvider)
        : null;
    final buttonCount = needsButtonCount
        ? ref.watch(
            topicTrackingCountsProvider(categoryId).select(
              (counts) => _countForFilter(
                widget.currentFilter,
                counts.newCount,
                counts.unreadCount,
              ),
            ),
          )
        : 0;

    String buttonLabel() {
      final base = filterLabel(widget.currentFilter);
      return buttonCount > 0 ? '$base ($buttonCount)' : base;
    }

    final orderActive = widget.currentOrder != TopicSortOrder.defaultOrder;

    return FluxMenuButton<Object>(
      onOpened: () => _setMenuOpen(true),
      onCanceled: () => _setMenuOpen(false),
      onSelected: (value) {
        _setMenuOpen(false);
        if (value is TopicListFilter) {
          widget.onFilterChanged(value);
        } else if (value is NewSubset) {
          widget.onSubsetChanged(value);
        } else if (value is TopicSortOrder) {
          // 再选已选中的非默认排序 = 切换升降序（原 OrderDropdown 交互）
          if (value == widget.currentOrder &&
              value != TopicSortOrder.defaultOrder) {
            widget.onToggleAscending();
          } else {
            widget.onOrderChanged(value);
          }
        } else if (value == _dismissAllValue) {
          widget.onDismissAll?.call();
        } else if (value == _selectTagsValue) {
          widget.onSelectTags?.call();
        }
      },
      offset: const Offset(0, 36),
      tooltip: S.current.topic_filterTooltip(filterLabel(widget.currentFilter)),
      itemBuilder: (context) {
        final menuCategoryId = widget.isLoggedIn
            ? ref.read(currentTabCategoryIdProvider)
            : null;
        final menuCounts = widget.isLoggedIn
            ? ref.read(topicTrackingCountsProvider(menuCategoryId))
            : (newCount: 0, unreadCount: 0);

        String optionLabel(TopicListFilter filter, String baseLabel) {
          final count = _countForFilter(
            filter,
            menuCounts.newCount,
            menuCounts.unreadCount,
          );
          return count > 0 ? '$baseLabel ($count)' : baseLabel;
        }

        final items = <FluxMenuEntry<Object>>[];

        // —— 筛选模式 ——
        final visibleFilters = filterOptions.where(
          (option) =>
              widget.isLoggedIn ||
              (option.$1 != TopicListFilter.newTopics &&
                  option.$1 != TopicListFilter.unread &&
                  option.$1 != TopicListFilter.unseen),
        );
        for (final option in visibleFilters) {
          items.add(
            FluxCheckedMenuItem<Object>(
              value: option.$1,
              checked: option.$1 == widget.currentFilter,
              child: Text(optionLabel(option.$1, option.$2)),
            ),
          );
        }

        // ——「新」子过滤（仅该模式下展示，缩进呈现从属关系）——
        if (widget.currentFilter == TopicListFilter.newTopics) {
          items.add(const FluxMenuDivider());
          for (final subset in NewSubset.values) {
            items.add(
              FluxCheckedMenuItem<Object>(
                value: subset,
                checked: subset == widget.currentSubset,
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(start: 16),
                  child: Text(
                    _subsetLabel(subset),
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ),
            );
          }
        }

        // —— 排序（级联子菜单；选中项带方向箭头）——
        items.add(const FluxMenuDivider());
        items.add(
          FluxSubmenuEntry<Object>(
            icon: AppIcon(AppIcons.sort),
            label: S.current.topic_sortTooltip(widget.currentOrder.label),
            iconColor: orderActive ? context.emphasis.selected : null,
            labelColor: orderActive ? colorScheme.primary : null,
            children: [
              for (final order in TopicSortOrder.values)
                FluxSubmenuItem<Object>(
                  value: order,
                  icon: AppIcon(_orderIcon(order)),
                  label:
                      order == widget.currentOrder &&
                          order != TopicSortOrder.defaultOrder
                      ? '${order.label} ${widget.ascending ? '↑' : '↓'}'
                      : order.label,
                  selected: order == widget.currentOrder,
                ),
            ],
          ),
        );

        // —— 按标签筛选（拉起 TagSelectionSheet）——
        if (widget.onSelectTags != null) {
          items.add(const FluxMenuDivider());
          items.add(
            FluxMenuItem<Object>(
              value: _selectTagsValue,
              child: Row(
                children: [
                  AppIcon(
                    AppIcons.tag,
                    fill: widget.selectedTagCount > 0 ? 1 : 0,
                    size: 16,
                    color: widget.selectedTagCount > 0
                        ? colorScheme.primary
                        : colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Text(
                    widget.selectedTagCount > 0
                        ? '${S.current.topic_addTags} (${widget.selectedTagCount})'
                        : S.current.topic_addTags,
                    style: widget.selectedTagCount > 0
                        ? TextStyle(color: colorScheme.primary)
                        : null,
                  ),
                ],
              ),
            ),
          );
        }

        // —— 上下文动作：忽略（全部已读）——
        if (widget.onDismissAll != null) {
          items.add(const FluxMenuDivider());
          items.add(
            FluxMenuItem<Object>(
              value: _dismissAllValue,
              child: Row(
                children: [
                  AppIcon(
                    AppIcons.checkAll,
                    size: 16,
                    color: colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(width: 8),
                  Text(S.current.topics_dismiss),
                ],
              ),
            ),
          );
        }

        return items;
      },
      child: widget.titleStyle
          ? Padding(
              padding: const EdgeInsetsDirectional.only(start: 8, end: 4),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  minHeight: FluxTheme.of(context).density.minTarget,
                ),
                child: LayoutBuilder(
                  builder: (context, constraints) {
                    // 筛选词优先，折叠的分类前缀只占剩余宽度。
                    final labelWidth =
                        (constraints.maxWidth - 26 - (orderActive ? 10 : 0))
                            .clamp(0.0, double.infinity);
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // 前缀是弹性项：窄面板空间不足时先于筛选名让步
                        // （内部文本省略号收缩），刚性并排会撑破工具栏
                        if (widget.titlePrefix != null)
                          Flexible(child: widget.titlePrefix!),
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: labelWidth),
                          child: Text(
                            buttonLabel(),
                            style: FluxBarTheme.titleOf(context),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        if (orderActive)
                          Container(
                            width: 5,
                            height: 5,
                            margin: const EdgeInsets.only(left: 5),
                            decoration: BoxDecoration(
                              color: colorScheme.primary,
                              shape: BoxShape.circle,
                            ),
                          ),
                        const SizedBox(width: 6),
                        AnimatedContainer(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOut,
                          width: 20,
                          height: 20,
                          decoration: ShapeDecoration(
                            color: _menuOpen
                                ? colorScheme.secondaryContainer
                                : colorScheme.surfaceContainerHighest
                                      .withValues(alpha: 0.6),
                            shape: context.shapes.circle(),
                          ),
                          child: AppIcon(
                            AppIcons.unfold,
                            size: 15,
                            strokeWidth: 2.2,
                            color: _menuOpen
                                ? colorScheme.onSecondaryContainer
                                : FluxBarTheme.titleOf(context).color,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            )
          : Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: ShapeDecoration(
                color: colorScheme.surfaceContainerHighest.withValues(
                  alpha: 0.5,
                ),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(8),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    buttonLabel(),
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      color: colorScheme.onSurface,
                    ),
                  ),
                  if (orderActive)
                    Container(
                      width: 4,
                      height: 4,
                      margin: const EdgeInsets.only(left: 4),
                      decoration: BoxDecoration(
                        color: colorScheme.primary,
                        shape: BoxShape.circle,
                      ),
                    ),
                  const SizedBox(width: 2),
                  AppIcon(
                    AppIcons.unfold,
                    size: 18,
                    color: colorScheme.onSurfaceVariant,
                  ),
                ],
              ),
            ),
    );
  }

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

  static String _subsetLabel(NewSubset subset) {
    switch (subset) {
      case NewSubset.all:
        return S.current.topic_filterNewAllShort;
      case NewSubset.topics:
        return S.current.topic_filterNewTopicsShort;
      case NewSubset.replies:
        return S.current.topic_filterNewRepliesShort;
    }
  }

  static AppIconSpec _orderIcon(TopicSortOrder order) {
    switch (order) {
      case TopicSortOrder.defaultOrder:
        return AppIcons.sort;
      case TopicSortOrder.activity:
        return AppIcons.update;
      case TopicSortOrder.created:
        return AppIcons.calendar;
      case TopicSortOrder.views:
        return AppIcons.preview;
      case TopicSortOrder.posts:
        return AppIcons.comment;
      case TopicSortOrder.likes:
        return AppIcons.heart;
      case TopicSortOrder.posters:
        return AppIcons.people;
    }
  }
}
