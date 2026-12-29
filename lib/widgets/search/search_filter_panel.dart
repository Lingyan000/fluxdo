import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../models/category.dart';
import '../../models/search_filter.dart';
import '../../providers/category_provider.dart';
import '../../providers/core_providers.dart' show discourseServiceProvider;
import '../../providers/discourse_providers.dart' show currentUserProvider;
import '../../services/preloaded_data_service.dart';
import '../../utils/color_utils.dart';
import '../../utils/time_utils.dart';
import '../common/category_selection_view.dart';
import '../common/category_tile.dart';
import '../common/tag_selection_view.dart';
import '../common/topic_badges.dart';
import 'search_operator_selection_view.dart';

/// 在同一张面板中编辑筛选草稿。个人内容保留调用方限定的搜索范围。
class SearchFilterPanel extends ConsumerStatefulWidget {
  /// 当前过滤条件
  final SearchFilter filter;

  /// 过滤条件变化回调
  final ValueChanged<SearchFilter> onFilterChanged;

  /// 是否隐藏搜索范围类型（主搜索页面不需要显示）
  final bool hideInType;
  final bool? aiSearchEnabled;
  final ValueChanged<bool>? onAiSearchChanged;

  const SearchFilterPanel({
    super.key,
    required this.filter,
    required this.onFilterChanged,
    this.hideInType = false,
    this.aiSearchEnabled,
    this.onAiSearchChanged,
  });

  @override
  ConsumerState<SearchFilterPanel> createState() => _SearchFilterPanelState();
}

class _SearchFilterPanelState extends ConsumerState<SearchFilterPanel> {
  late SearchFilter _localFilter;
  late bool? _aiSearchEnabled;
  final _pages = InteractionSheetNavigator();
  bool _advanced = false;

  @override
  void initState() {
    super.initState();
    _localFilter = widget.filter;
    _aiSearchEnabled = widget.aiSearchEnabled;
    final filter = widget.filter;
    if (filter.categoryId != null ||
        filter.tags.isNotEmpty ||
        filter.beforeDate != null ||
        filter.afterDate != null ||
        (filter.status != null && filter.status != SearchStatus.solved)) {
      _advanced = true;
    }
  }

  void _updateFilter(SearchFilter newFilter) {
    setState(() {
      _localFilter = newFilter;
    });
  }

  Future<void> _openCategories(Map<int, Category> categories) async {
    final options = categories.values.toList(growable: false);
    final selectedId = _localFilter.categoryId;
    // 返回键不带结果；主动选择「全部分类」才会清除草稿中的分类。
    final result = await _pages.push<({Category? category})>(
      title: context.l10n.topic_selectCategory,
      builder: (page) => CategorySelectionView(
        categories: options,
        selectedIds: {?selectedId},
        onPick: (item) => Navigator.pop(page, (category: item)),
        onPickAll: () => Navigator.pop(page, (category: null)),
      ),
    );
    if (!mounted || result == null) return;
    final item = result.category;
    _updateFilter(
      _localFilter.copyWith(
        clearCategory: item == null,
        categoryId: item?.id,
        categoryName: item?.name,
        categorySlug: item?.slug,
        parentCategorySlug: categories[item?.parentCategoryId]?.slug,
      ),
    );
  }

  void _setStatus(SearchStatus? status) {
    _updateFilter(
      _localFilter.copyWith(status: status, clearStatus: status == null),
    );
  }

  void _setTags(List<String> tags) {
    _updateFilter(_localFilter.copyWith(tags: tags));
  }

  void _setDateRange({DateTime? after, DateTime? before}) {
    _updateFilter(
      _localFilter.copyWith(
        afterDate: after,
        beforeDate: before,
        clearDateRange: after == null && before == null,
      ),
    );
  }

  void _clearAll() {
    _updateFilter(_localFilter.clear());
  }

  Future<void> _openTagSearch() async {
    final searchTags = ref.read(discourseServiceProvider).searchTags;
    var draft = _localFilter.tags;
    final result = await _pages.push<List<String>>(
      title: context.l10n.search_chooseTag,
      actions: [
        FluxButton(
          variant: FluxButtonVariant.tonal,
          onPressed: () => _pages.navigator?.pop(draft),
          child: Text(context.l10n.common_confirm),
        ),
      ],
      builder: (_) => Consumer(
        builder: (_, ref, _) => TagSelectionView(
          searchTags: searchTags,
          onChanged: (tags) => draft = tags,
          availableTags: ref.watch(tagsProvider).value ?? const [],
          showAvailableOnEmpty: true,
          selectedTags: draft,
          maxTags: 99,
        ),
      ),
    );

    if (result != null && mounted) {
      _setTags(result);
    }
  }

  Future<void> _selectDateRange() async {
    final now = DateTime.now();
    final initialRange = (
      start: _localFilter.afterDate ?? now.subtract(const Duration(days: 30)),
      end: _localFilter.beforeDate ?? now,
    );

    final result = await _pages.push<FluxDateRange>(
      title: context.l10n.search_selectDateRange,
      builder: (page) => Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: FluxDatePickerView.range(
            onConfirm: (range) => Navigator.pop(page, range),
            firstDate: DateTime(2010),
            lastDate: now,
            initialRange: initialRange,
            labels: ControlLocalizations.datePicker(
              page,
              confirm: page.l10n.common_confirm,
            ),
          ),
        ),
      ),
    );

    if (result != null && mounted) {
      _setDateRange(after: result.start, before: result.end);
    }
  }

  void _apply() {
    if (_aiSearchEnabled != null &&
        _aiSearchEnabled != widget.aiSearchEnabled) {
      widget.onAiSearchChanged?.call(_aiSearchEnabled!);
    }
    widget.onFilterChanged(_localFilter);
    Navigator.pop(context);
  }

  void _reveal(bool open) {
    if (_advanced != open) setState(() => _advanced = open);
  }

  void _openTips() {
    _pages.push<void>(
      title: context.l10n.search_tips,
      builder: (_) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 22),
        child: SearchTipsList(
          // 选中操作符需要回到原输入框，返回按钮只退出技巧页。
          onPick: (op) => Navigator.pop(context, op),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final mainSearch = widget.hideInType;
    final loggedIn =
        mainSearch &&
        ref.watch(currentUserProvider.select((user) => user.value != null));
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    // 预览包含常用条件和两个操作入口，标题区按实际文字缩放预留。
    final quickCount = loggedIn ? 3 : 2;
    final rowHeight = theme.density.minTarget + 8;
    final gap = FluxListItem.gapOf(context, FluxListGroup.defaultGap);
    final preview = mainSearch
        ? (quickCount + 2) * rowHeight + quickCount * gap + _groupGap
        : 0.0;
    final footerInset = (16 - MediaQuery.paddingOf(context).bottom).clamp(
      0.0,
      16.0,
    );
    final footerHeight = 8 + FluxSpacing.touchTarget + footerInset;
    return FluxResizableSheet(
      navigation: _pages,
      title: mainSearch ? l10n.search_filterTopics : l10n.search_advancedSearch,
      initiallyExpanded: _advanced,
      onRevealChanged: mainSearch ? _reveal : null,
      minInitialHeight:
          FluxSheetHeader.heightOf(context, showDragHandle: true) +
          footerHeight +
          FluxSpacing.small +
          preview,
      actions: [
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: _localFilter.isNotEmpty ? _clearAll : null,
          child: Text(l10n.common_reset),
        ),
      ],
      footer: Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, footerInset),
        child: FluxButton(
          onPressed: _apply,
          style: FluxButtonStyle.fixed(
            minimumSize: const Size(0, 44),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(24),
            ),
          ),
          child: Text(l10n.search_applyFilter),
        ),
      ),
      builder: (_, expand) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: _groupGap,
        children: [
          if (mainSearch) _quickOptions(loggedIn),
          if (!mainSearch || _advanced) ...[
            _StatusChoices(status: _localFilter.status, onChanged: _setStatus),
            _DateChoices(
              filter: _localFilter,
              onChanged: _setDateRange,
              onCustom: _selectDateRange,
            ),
            _scopeOptions(),
          ],
          if (mainSearch)
            FluxListGroup(
              color: theme.colors.panel,
              children: [
                if (!_advanced)
                  FluxListRow(
                    contentPadding: _rowPadding,
                    leading: AppIcon(AppIcons.tune),
                    title: Text(l10n.search_advancedSearch),
                    trailing: AppIcon(AppIcons.chevronUp, size: 18),
                    onTap: () {
                      // 视口只能容纳一档时，仍可直接显示详细条件。
                      _reveal(true);
                      expand();
                    },
                  ),
                _PickerRow(
                  title: l10n.search_tips,
                  icon: AppIcons.idea,
                  onTap: _openTips,
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _quickOptions(bool loggedIn) {
    final l10n = context.l10n;
    final filter = _localFilter;
    Widget option(
      AppIconSpec icon,
      String label,
      bool value,
      ValueChanged<bool> onChanged,
    ) => FluxCheckboxRow(
      secondary: AppIcon(icon, size: 20, fill: value ? 1 : 0),
      contentPadding: _rowPadding,
      title: Text(label),
      value: value,
      onChanged: onChanged,
    );

    return FluxListGroup(
      color: FluxTheme.of(context).colors.panel,
      children: [
        option(
          AppIcons.magnifier,
          l10n.search_titleOnly,
          filter.titleOnly,
          (value) => _updateFilter(filter.copyWith(titleOnly: value)),
        ),
        if (loggedIn)
          option(
            AppIcons.bookmark,
            l10n.search_myBookmarks,
            filter.bookmarksOnly,
            (value) => _updateFilter(filter.copyWith(bookmarksOnly: value)),
          ),
        // 收起时回显真实状态，展开后六个互斥选项只出现一次。
        if (!_advanced)
          option(
            AppIcons.checkCircle,
            filter.status?.label ?? l10n.search_statusSolved,
            filter.status != null,
            (value) => _setStatus(value ? SearchStatus.solved : null),
          ),
        if (_advanced && _aiSearchEnabled != null)
          FluxSwitchRow(
            contentPadding: _rowPadding,
            leading: AppIcon(AppIcons.magicWand),
            title: Text(l10n.search_aiSearch),
            value: _aiSearchEnabled!,
            onChanged: (value) => setState(() => _aiSearchEnabled = value),
          ),
      ],
    );
  }

  Widget _scopeOptions() {
    final l10n = context.l10n;
    final tags = _localFilter.tags;
    final showTags =
        PreloadedDataService().siteSettingsSync?['tagging_enabled'] != false;
    return FluxListGroup(
      color: FluxTheme.of(context).colors.panel,
      children: [
        Consumer(
          builder: (_, ref, _) => ref
              .watch(categoryMapProvider)
              .when(
                data: (items) {
                  final id = _localFilter.categoryId;
                  final current = items[id];
                  return _PickerRow(
                    key: const ValueKey('search-category-picker'),
                    icon: AppIcons.layers,
                    title: l10n.search_category,
                    value: Row(
                      mainAxisSize: MainAxisSize.min,
                      spacing: 6,
                      children: [
                        if (current != null)
                          CategoryIcon(
                            category: current,
                            parentCategory: items[current.parentCategoryId],
                            size: 16,
                            color: ColorUtils.category(
                              current.color,
                              FluxTheme.of(context),
                            ),
                          ),
                        Flexible(
                          child: Text(
                            id == null
                                ? l10n.common_all
                                : current?.name ??
                                      _localFilter.categoryName ??
                                      _localFilter.categorySlug ??
                                      id.toString(),
                          ),
                        ),
                      ],
                    ),
                    onTap: () => _openCategories(items),
                  );
                },
                loading: () => FluxListRow(
                  title: Text(l10n.search_category),
                  trailing: const FluxSpinner(),
                ),
                error: (error, _) => FluxListRow(
                  title: Text(l10n.search_category),
                  subtitle: Text(l10n.search_categoryLoadFailed('$error')),
                ),
              ),
        ),
        if (showTags)
          _PickerRow(
            title: l10n.search_tags,
            icon: AppIcons.tag,
            value: Text(l10n.common_searchMore),
            onTap: _openTagSearch,
          ),
        if (tags.isNotEmpty)
          SizedBox(
            width: double.infinity,
            child: Padding(
              padding: _rowPadding,
              child: Wrap(
                spacing: 8,
                children: [
                  for (final tag in tags)
                    FluxInputChip(
                      label: Text(tag),
                      avatar: TopicTagIcon(name: tag, size: 16),
                      onDeleted: () =>
                          _setTags([..._localFilter.tags]..remove(tag)),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

const _groupGap = 14.0;
const _rowPadding = EdgeInsets.symmetric(horizontal: 14);

/// 一行只触发一次导航，值过长由列表行自动移到下一行。
class _PickerRow extends StatelessWidget {
  const _PickerRow({
    super.key,
    required this.title,
    required this.icon,
    required this.onTap,
    this.value,
  });

  final String title;
  final AppIconSpec icon;
  final VoidCallback onTap;
  final Widget? value;

  @override
  Widget build(BuildContext context) => FluxListRow(
    leading: AppIcon(icon),
    title: Text(title),
    value: value,
    contentPadding: _rowPadding,
    trailing: AppIcon(
      AppIcons.chevronRight,
      size: 18,
      color: FluxTheme.of(context).colors.secondary,
    ),
    onTap: onTap,
  );
}

class _StatusChoices extends StatelessWidget {
  const _StatusChoices({required this.status, required this.onChanged});
  final SearchStatus? status;
  final ValueChanged<SearchStatus?> onChanged;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(l10n.search_status, style: FluxTheme.of(context).text.rowTitle),
        const SizedBox(height: 4),
        FluxChoiceChipGroup<SearchStatus?>(
          values: const [null, ...SearchStatus.values],
          label: (item) => item?.label ?? l10n.common_all,
          selected: status,
          onSelected: onChanged,
        ),
      ],
    );
  }
}

enum _Period {
  unlimited(0),
  week(7),
  month(30),
  year(365);

  const _Period(this.days);
  final int days;

  String label(AppLocalizations l10n) => switch (this) {
    unlimited => l10n.search_noLimit,
    week => l10n.search_lastWeek,
    month => l10n.search_lastMonth,
    year => l10n.search_lastYear,
  };

  DateTime start(DateTime end) => DateTime(end.year, end.month, end.day - days);

  // 查询只携带日历日期。隔天打开的旧范围不能冒充截至今天的快捷条件。
  static _Period? of(SearchFilter filter, DateTime today) {
    final start = filter.afterDate;
    final end = filter.beforeDate;
    if (start == null && end == null) return unlimited;
    if (start == null || end == null || !_sameDay(end, today)) return null;
    for (final period in values) {
      if (period != unlimited && _sameDay(start, period.start(end))) {
        return period;
      }
    }
    return null;
  }

  static bool _sameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;
}

class _DateChoices extends StatelessWidget {
  const _DateChoices({
    required this.filter,
    required this.onChanged,
    required this.onCustom,
  });
  final SearchFilter filter;
  final void Function({DateTime? after, DateTime? before}) onChanged;
  final VoidCallback onCustom;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = FluxTheme.of(context);
    final period = _Period.of(filter, DateTime.now());
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Expanded(
              child: Text(l10n.search_dateRange, style: theme.text.rowTitle),
            ),
            FluxButton(
              variant: FluxButtonVariant.plain,
              icon: AppIcon(AppIcons.calendar, size: 18),
              style: FluxButtonStyle.fixed(
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              onPressed: onCustom,
              child: Text(l10n.search_custom),
            ),
          ],
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final unit = MediaQuery.textScalerOf(context).scale(13);
            return FluxButtonGroup<_Period?>.connected(
              items: [
                for (final option in _Period.values)
                  FluxButtonGroupItem(
                    value: option,
                    label: Text(option.label(l10n)),
                  ),
              ],
              selected: period,
              itemPadding: const EdgeInsets.symmetric(
                horizontal: 6,
                vertical: 10,
              ),
              scrollable:
                  constraints.maxWidth / _Period.values.length < unit * 5 + 12,
              onSelected: (value) {
                if (value == null) return;
                if (value == _Period.unlimited) return onChanged();
                final now = DateTime.now();
                onChanged(after: value.start(now), before: now);
              },
            );
          },
        ),
        if (period == null)
          FluxListRow(
            title: Text(_dateSummary(filter)),
            contentPadding: EdgeInsets.zero,
            trailing: AppIcon(AppIcons.chevronRight, size: 18),
            onTap: onCustom,
          ),
      ],
    );
  }
}

String _dateSummary(SearchFilter filter) {
  final l10n = S.current;
  final start = filter.afterDate;
  final end = filter.beforeDate;
  if (start == null && end == null) return l10n.search_dateRange;
  if (start == null) {
    return l10n.search_beforeDate(TimeUtils.formatFullDate(end));
  }
  if (end == null) {
    return l10n.search_afterDate(TimeUtils.formatFullDate(start));
  }
  final period = _Period.of(filter, DateTime.now());
  if (period != null) return period.label(l10n);
  return '${TimeUtils.formatIsoDate(start)} – ${TimeUtils.formatIsoDate(end)}';
}

/// 已激活过滤条件显示条
class ActiveSearchFiltersBar extends StatelessWidget {
  final SearchFilter filter;
  final VoidCallback? onClearCategory;
  final ValueChanged<String>? onRemoveTag;
  final VoidCallback? onClearStatus;
  final VoidCallback? onClearTitleOnly;
  final VoidCallback? onClearBookmarks;
  final VoidCallback? onClearDateRange;
  final VoidCallback? onClearAll;

  /// 页面已有筛选入口时，只显示可移除的条件和清除按钮。
  final bool compact;

  const ActiveSearchFiltersBar({
    super.key,
    required this.filter,
    this.onClearCategory,
    this.onRemoveTag,
    this.onClearStatus,
    this.onClearTitleOnly,
    this.onClearBookmarks,
    this.onClearDateRange,
    this.onClearAll,
    this.compact = false,
  });

  @override
  Widget build(BuildContext context) {
    if (compact) {
      if (filter.isEmpty) return const SizedBox.shrink();
      final target = FluxAdaptive.isPortraitPhone(context)
          ? FluxSpacing.touchTarget
          : null;
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Expanded(child: _buildChips(minimumTarget: target)),
            if (onClearAll != null && filter.activeFilterCount > 1)
              FluxIconButton(
                label: context.l10n.search_clearAll,
                onPressed: onClearAll,
                icon: AppIcon(AppIcons.filterOff, size: 20),
              ),
          ],
        ),
      );
    }
    final colorScheme = FluxTheme.of(context).colorScheme;

    return AnimatedSize(
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeInOut,
      child: filter.isEmpty
          ? const SizedBox.shrink()
          : Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              decoration: BoxDecoration(
                color: colorScheme.surfaceContainer.withValues(alpha: 0.5),
                border: Border(
                  bottom: BorderSide(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.2),
                  ),
                ),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      AppIcon(
                        AppIcons.filter,
                        size: 14,
                        color: context.emphasis.accent,
                      ),
                      const SizedBox(width: 8),
                      Text(
                        context.l10n.search_currentFilter,
                        style: TextStyle(
                          fontSize: 12,
                          color: context.emphasis.accent,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const Spacer(),
                      if (onClearAll != null)
                        FluxPressable(
                          onTap: onClearAll,
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Text(
                              context.l10n.search_clearAll,
                              style: TextStyle(
                                fontSize: 12,
                                color: colorScheme.error,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  _buildChips(),
                ],
              ),
            ),
    );
  }

  Widget _buildChips({double? minimumTarget}) => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      children: [
        if (filter.titleOnly)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _RemovableChip(
              label: S.current.search_titleOnly,
              minimumTarget: minimumTarget,
              onDeleted: onClearTitleOnly,
            ),
          ),
        if (filter.bookmarksOnly)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _RemovableChip(
              label: S.current.search_myBookmarks,
              minimumTarget: minimumTarget,
              onDeleted: onClearBookmarks,
            ),
          ),
        // 分类
        if (filter.categoryId != null && onClearCategory != null)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: RemovableCategoryBadge(
              name: filter.categoryName ?? S.current.search_category,
              minimumTarget: minimumTarget,
              onDeleted: onClearCategory!,
              size: const BadgeSize(
                padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                radius: 8,
                iconSize: 12,
                fontSize: 12,
              ),
            ),
          ),
        // 状态
        if (filter.status != null)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _RemovableChip(
              label: filter.status!.label,
              minimumTarget: minimumTarget,
              onDeleted: onClearStatus,
            ),
          ),
        // 时间范围
        if (filter.afterDate != null || filter.beforeDate != null)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _RemovableChip(
              label: _dateSummary(filter),
              minimumTarget: minimumTarget,
              icon: AppIcons.calendar,
              onDeleted: onClearDateRange,
            ),
          ),
        // 标签
        ...filter.tags.map(
          (tag) => Padding(
            padding: const EdgeInsets.only(right: 8),
            child: RemovableTagBadge(
              name: tag,
              minimumTarget: minimumTarget,
              onDeleted: () => onRemoveTag?.call(tag),
              size: const BadgeSize(
                padding: EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                radius: 8,
                iconSize: 12,
                fontSize: 12,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}

/// 可移除的 Chip
class _RemovableChip extends StatelessWidget {
  final String label;
  final AppIconSpec? icon;
  final VoidCallback? onDeleted;
  final double? minimumTarget;

  const _RemovableChip({
    required this.label,
    this.icon,
    this.onDeleted,
    this.minimumTarget,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;

    return FluxPressable(
      onTap: onDeleted,
      minimumTarget: minimumTarget,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(10),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 44),
        child: Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
            decoration: ShapeDecoration(
              color: colorScheme.primaryContainer,
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(10),
              ),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (icon != null) ...[
                  AppIcon(
                    icon!,
                    size: 14,
                    color: colorScheme.onPrimaryContainer,
                  ),
                  const SizedBox(width: 4),
                ],
                Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colorScheme.onPrimaryContainer,
                  ),
                ),
                if (onDeleted != null) ...[
                  const SizedBox(width: 6),
                  AppIcon(
                    AppIcons.close,
                    size: 14,
                    color: colorScheme.onPrimaryContainer,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
