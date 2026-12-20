import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../../l10n/s.dart';
import '../../models/category.dart';
import '../../models/search_filter.dart';
import '../../providers/category_provider.dart';
import '../../providers/discourse_providers.dart' show currentUserProvider;
import '../../utils/dialog_utils.dart';
import '../../utils/font_awesome_helper.dart';
import '../../utils/tag_icon_list.dart';
import '../common/tag_selection_sheet.dart';
import '../common/topic_badges.dart';
import '../../theme/app_colors.dart';
import '../../utils/color_utils.dart';

enum SearchFilterAction { tips }

/// 搜索高级过滤器面板
/// 作为 BottomSheet 显示，支持分类、标签、状态、时间范围过滤
class SearchFilterPanel extends ConsumerStatefulWidget {
  /// 当前过滤条件
  final SearchFilter filter;

  /// 过滤条件变化回调
  final ValueChanged<SearchFilter> onFilterChanged;

  /// 是否隐藏搜索范围类型（主搜索页面不需要显示）
  final bool hideInType;
  final ScrollController? scrollController;
  final bool? aiSearchEnabled;
  final ValueChanged<bool>? onAiSearchChanged;

  const SearchFilterPanel({
    super.key,
    required this.filter,
    required this.onFilterChanged,
    this.hideInType = false,
    this.scrollController,
    this.aiSearchEnabled,
    this.onAiSearchChanged,
  });

  @override
  ConsumerState<SearchFilterPanel> createState() => _SearchFilterPanelState();
}

class _SearchFilterPanelState extends ConsumerState<SearchFilterPanel> {
  late SearchFilter _localFilter;
  late bool? _aiSearchEnabled;
  bool _expandedCategories = false;

  @override
  void initState() {
    super.initState();
    _localFilter = widget.filter;
    _aiSearchEnabled = widget.aiSearchEnabled;
  }

  void _updateFilter(SearchFilter newFilter) {
    setState(() {
      _localFilter = newFilter;
    });
  }

  void _setCategory(Category? category) {
    if (category == null) {
      _updateFilter(_localFilter.copyWith(clearCategory: true));
    } else {
      // 查找父分类 slug
      String? parentSlug;
      if (category.parentCategoryId != null) {
        final categoryMap = ref.read(categoryMapProvider).value;
        if (categoryMap != null) {
          final parent = categoryMap[category.parentCategoryId];
          parentSlug = parent?.slug;
        }
      }
      _updateFilter(
        _localFilter.copyWith(
          categoryId: category.id,
          categorySlug: category.slug,
          categoryName: category.name,
          parentCategorySlug: parentSlug,
        ),
      );
    }
  }

  void _setStatus(SearchStatus? status) {
    _updateFilter(
      _localFilter.copyWith(status: status, clearStatus: status == null),
    );
  }

  void _toggleTag(String tag) {
    final currentTags = List<String>.from(_localFilter.tags);
    if (currentTags.contains(tag)) {
      currentTags.remove(tag);
    } else {
      currentTags.add(tag);
    }
    _updateFilter(_localFilter.copyWith(tags: currentTags));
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

  Future<void> _openTagSearchSheet() async {
    final tagsAsync = ref.read(tagsProvider);
    final availableTags = tagsAsync.when(
      data: (tags) => tags,
      loading: () => <String>[],
      error: (e, s) => <String>[],
    );

    final result = await showAppBottomSheet<List<String>>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (context) => TagSelectionSheet(
        availableTags: availableTags,
        selectedTags: _localFilter.tags,
        maxTags: 99,
      ),
    );

    if (result != null && mounted) {
      _setTags(result);
    }
  }

  Future<void> _selectDateRange() async {
    final now = DateTime.now();
    final initialRange = DateTimeRange(
      start: _localFilter.afterDate ?? now.subtract(const Duration(days: 30)),
      end: _localFilter.beforeDate ?? now,
    );

    final result = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2010),
      lastDate: now,
      initialDateRange: initialRange,
      locale: const Locale('zh', 'CN'),
      helpText: context.l10n.search_selectDateRange,
      cancelText: context.l10n.common_cancel,
      confirmText: context.l10n.common_confirm,
      saveText: context.l10n.common_confirm,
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

  // 首页的常用条件直接可用，展开高级设置后才读取分类和热门标签。
  Widget _buildQuickFilters(BuildContext context) {
    final l10n = context.l10n;
    final loggedIn = ref.watch(
      currentUserProvider.select((user) => user.value != null),
    );
    final filter = _localFilter;
    final advanced =
        filter.categoryId != null ||
        filter.tags.isNotEmpty ||
        filter.beforeDate != null ||
        filter.afterDate != null ||
        (filter.status != null && filter.status != SearchStatus.solved);
    Widget option(
      IconData icon,
      String label,
      bool value,
      VoidCallback toggle,
    ) => CheckboxListTile(
      secondary: Icon(icon, size: 20),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      title: Text(label),
      value: value,
      onChanged: (_) => toggle(),
    );
    return AppSheetScaffold(
      title: l10n.search_filterTopics,
      actions: [
        if (filter.isNotEmpty)
          TextButton(onPressed: _clearAll, child: Text(l10n.common_reset)),
      ],
      contentPadding: const EdgeInsets.symmetric(horizontal: 8),
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: FilledButton(
          onPressed: _apply,
          style: FilledButton.styleFrom(
            minimumSize: const Size(0, 44),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(24),
            ),
          ),
          child: Text(l10n.search_applyFilter),
        ),
      ),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            option(
              Symbols.search_rounded,
              l10n.search_titleOnly,
              filter.titleOnly,
              () =>
                  _updateFilter(filter.copyWith(titleOnly: !filter.titleOnly)),
            ),
            option(
              Symbols.check_circle_rounded,
              l10n.search_statusSolved,
              filter.status == SearchStatus.solved,
              () => _setStatus(
                filter.status == SearchStatus.solved
                    ? null
                    : SearchStatus.solved,
              ),
            ),
            if (loggedIn)
              option(
                Symbols.bookmark_border_rounded,
                l10n.search_myBookmarks,
                filter.bookmarksOnly,
                () => _updateFilter(
                  filter.copyWith(bookmarksOnly: !filter.bookmarksOnly),
                ),
              ),
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 12),
              leading: const Icon(Symbols.lightbulb_rounded, size: 20),
              title: Text(l10n.search_tips),
              trailing: const Icon(Symbols.chevron_right_rounded, size: 18),
              onTap: () => Navigator.pop(context, SearchFilterAction.tips),
            ),
            ExpansionTile(
              initiallyExpanded: advanced,
              tilePadding: const EdgeInsets.symmetric(horizontal: 12),
              childrenPadding: const EdgeInsets.fromLTRB(8, 8, 8, 12),
              leading: const Icon(Symbols.tune_rounded, size: 20),
              title: Text(l10n.search_advancedSearch),
              children: [
                Consumer(
                  builder: (_, ref, _) => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: _advancedOptions(ref),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.hideInType) return _buildQuickFilters(context);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Material(
      color: colorScheme.surface,
      shape: RoundedSuperellipseBorder(
        borderRadius: BorderRadius.vertical(top: context.shapes.radius(20)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // 顶部拖动柄
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 12),
              width: 32,
              height: 4,
              decoration: ShapeDecoration(
                color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(2),
                ),
              ),
            ),
          ),

          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    context.l10n.search_advancedSearch,
                    style: theme.textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                Visibility(
                  visible: _localFilter.isNotEmpty,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: TextButton(
                    onPressed: _localFilter.isNotEmpty ? _clearAll : null,
                    style: TextButton.styleFrom(
                      foregroundColor: colorScheme.error,
                      visualDensity: VisualDensity.compact,
                    ),
                    child: Text(context.l10n.common_reset),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 1),

          // 内容区域
          Expanded(
            child: ListView(
              controller: widget.scrollController,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 20),
              children: _advancedOptions(ref),
            ),
          ),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: FilledButton(
                onPressed: _apply,
                style: FilledButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(12),
                  ),
                ),
                child: Text(
                  context.l10n.search_applyFilter,
                  style: const TextStyle(fontSize: 16),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  List<Widget> _advancedOptions(WidgetRef ref) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final categoriesAsync = ref.watch(categoriesProvider);
    final tagsAsync = ref.watch(tagsProvider);
    final categories = categoriesAsync.when(
      data: (items) => widget.hideInType
          ? _globalCategories(items)
          : _buildCategoryGrid(context, items, _localFilter.categoryId),
      loading: () => const Center(child: LoadingSpinner()),
      error: (error, _) =>
          Text(context.l10n.search_categoryLoadFailed('$error')),
    );

    return [
      if (widget.hideInType) ...[
        _section(context.l10n.search_category, categories),
        _section(context.l10n.search_dateRange, _buildDateRangeSection(theme)),
        _section(context.l10n.search_status, _buildStatusSection(theme)),
      ] else ...[
        _section(context.l10n.search_status, _buildStatusSection(theme)),
        _section(context.l10n.search_dateRange, _buildDateRangeSection(theme)),
        _section(context.l10n.search_category, categories),
      ],
      // 标签选择
      Row(
        children: [
          Text(
            context.l10n.search_tags,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
          const Spacer(),
          TextButton.icon(
            onPressed: _openTagSearchSheet,
            icon: const Icon(Symbols.search_rounded, size: 18),
            label: Text(context.l10n.common_searchMore),
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
            ),
          ),
        ],
      ),
      const SizedBox(height: 12),
      tagsAsync.when(
        data: (hotTags) {
          // 找出已选但不在热门中的标签
          final extraSelectedTags = _localFilter.tags
              .where((t) => !hotTags.contains(t))
              .toList();

          if (hotTags.isEmpty && extraSelectedTags.isEmpty) {
            return Text(
              context.l10n.search_noPopularTags,
              style: TextStyle(color: colorScheme.outline),
            );
          }

          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 已选的非热门标签
              if (extraSelectedTags.isNotEmpty) ...[
                Text(
                  context.l10n.search_selectedTags,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                _buildTagWrap(extraSelectedTags, theme),
                const SizedBox(height: 16),
              ],
              // 热门标签
              if (hotTags.isNotEmpty) ...[
                Text(
                  context.l10n.search_popularTags,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 8),
                _buildTagWrap(hotTags, theme),
              ],
            ],
          );
        },
        loading: () => const Center(child: LoadingSpinner()),
        error: (e, _) => Text(context.l10n.search_tagsLoadFailed('$e')),
      ),
      if (_aiSearchEnabled != null)
        M3eSwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(context.l10n.search_aiSearch),
          value: _aiSearchEnabled!,
          onChanged: (value) => setState(() => _aiSearchEnabled = value),
        ),
    ];
  }

  Widget _section(String title, Widget choices) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: widget.hideInType
              ? theme.textTheme.titleSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                )
              : theme.textTheme.titleMedium,
        ),
        SizedBox(height: widget.hideInType ? 8 : 12),
        choices,
        SizedBox(height: widget.hideInType ? 16 : 24),
      ],
    );
  }

  // 大量分类时，先让时间和状态也能在首屏内触达，展开后使用完整父子分类树。
  Widget _globalCategories(List<Category> categories) {
    final selectedId = _localFilter.categoryId;
    final top = categories.where((c) => c.parentCategoryId == null);
    final shown = top.take(5).toList();
    final selected = categories.where((c) => c.id == selectedId).firstOrNull;
    if (selected != null && !shown.contains(selected)) {
      shown.insert(0, selected);
    }
    if (_expandedCategories) {
      return _buildCategoryGrid(context, categories, selectedId);
    }
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _FilterChip(
          label: context.l10n.common_all,
          isSelected: selectedId == null,
          onTap: () => _setCategory(null),
        ),
        for (final category in shown)
          _FilterChip(
            label: category.name,
            isSelected: selectedId == category.id,
            onTap: () =>
                _setCategory(selectedId == category.id ? null : category),
          ),
        if (categories.length > shown.length)
          _FilterChip(
            label: context.l10n.common_more,
            isSelected: false,
            onTap: () => setState(() => _expandedCategories = true),
          ),
      ],
    );
  }

  Widget _buildStatusSection(ThemeData theme) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        // 全部选项
        _FilterChip(
          label: context.l10n.common_all,
          isSelected: _localFilter.status == null,
          onTap: () => _setStatus(null),
        ),
        // 状态选项
        for (final status in SearchStatus.values)
          if (!widget.hideInType || status != SearchStatus.solved)
            _FilterChip(
              label: status.label,
              isSelected: _localFilter.status == status,
              onTap: () =>
                  _setStatus(_localFilter.status == status ? null : status),
            ),
      ],
    );
  }

  Widget _buildDateRangeSection(ThemeData theme) {
    final hasDateRange =
        _localFilter.afterDate != null || _localFilter.beforeDate != null;

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        // 不限
        _FilterChip(
          label: context.l10n.search_noLimit,
          isSelected: !hasDateRange,
          onTap: () => _setDateRange(),
        ),
        // 快捷选项
        _FilterChip(
          label: context.l10n.search_lastWeek,
          isSelected: false,
          onTap: () {
            final now = DateTime.now();
            _setDateRange(
              after: now.subtract(const Duration(days: 7)),
              before: now,
            );
          },
        ),
        _FilterChip(
          label: context.l10n.search_lastMonth,
          isSelected: false,
          onTap: () {
            final now = DateTime.now();
            _setDateRange(
              after: now.subtract(const Duration(days: 30)),
              before: now,
            );
          },
        ),
        _FilterChip(
          label: context.l10n.search_lastYear,
          isSelected: false,
          onTap: () {
            final now = DateTime.now();
            _setDateRange(
              after: now.subtract(const Duration(days: 365)),
              before: now,
            );
          },
        ),
        // 自定义
        _FilterChip(
          label: hasDateRange ? _formatDateRange() : context.l10n.search_custom,
          isSelected: hasDateRange,
          onTap: _selectDateRange,
          icon: Symbols.calendar_today_rounded,
        ),
      ],
    );
  }

  String _formatDateRange() {
    final l10n = S.current;
    final after = _localFilter.afterDate;
    final before = _localFilter.beforeDate;
    if (after != null && before != null) {
      return '${_formatShortDate(after)} - ${_formatShortDate(before)}';
    } else if (after != null) {
      return l10n.search_afterDate(_formatShortDate(after));
    } else if (before != null) {
      return l10n.search_beforeDate(_formatShortDate(before));
    }
    return l10n.search_custom;
  }

  String _formatShortDate(DateTime date) {
    return '${date.month}/${date.day}';
  }

  Widget _buildCategoryGrid(
    BuildContext context,
    List<Category> categories,
    int? selectedId,
  ) {
    // 顶级分类
    final topCategories = categories
        .where((c) => c.parentCategoryId == null)
        .toList();

    // 父类ID -> 子类列表 映射
    final Map<int, List<Category>> subcategoryMap = {};
    for (final category in categories) {
      if (category.parentCategoryId != null) {
        subcategoryMap.putIfAbsent(category.parentCategoryId!, () => []);
        subcategoryMap[category.parentCategoryId]!.add(category);
      }
    }

    // 分离孤立父类和组合父类
    final List<Category> isolatedParents = [];
    final List<Category> groupParents = [];

    for (final parent in topCategories) {
      if (subcategoryMap.containsKey(parent.id) &&
          subcategoryMap[parent.id]!.isNotEmpty) {
        groupParents.add(parent);
      } else {
        isolatedParents.add(parent);
      }
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // 顶部区域："全部" + 孤立父类
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            // "全部" 选项
            _CategoryFilterItem(
              name: S.current.common_all,
              color: context.appColors.grey,
              isSelected: selectedId == null,
              onTap: () => _setCategory(null),
              isAll: true,
            ),
            ...isolatedParents.map((category) {
              final isSelected = selectedId == category.id;
              final categoryColor = ColorUtils.category(
                category.color,
                Theme.of(context),
                fallback: context.appColors.grey,
              );
              return _CategoryFilterItem(
                name: category.name,
                color: categoryColor,
                isSelected: isSelected,
                category: category,
                onTap: () => _setCategory(isSelected ? null : category),
              );
            }),
          ],
        ),

        if (groupParents.isNotEmpty) const SizedBox(height: 16),

        // 分组区域
        ...groupParents.map((parent) {
          final subcategories = subcategoryMap[parent.id]!;
          final isParentSelected = selectedId == parent.id;
          final parentColor = ColorUtils.category(
            parent.color,
            Theme.of(context),
            fallback: context.appColors.grey,
          );

          return Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 父分类标题
                _CategoryFilterItem(
                  name: parent.name,
                  color: parentColor,
                  isSelected: isParentSelected,
                  category: parent,
                  onTap: () => _setCategory(isParentSelected ? null : parent),
                ),
                const SizedBox(height: 8),

                // 子分类列表
                IntrinsicHeight(
                  child: Row(
                    children: [
                      // 左侧引导线
                      Container(
                        width: 2,
                        margin: const EdgeInsets.only(
                          left: 12,
                          right: 12,
                          top: 4,
                          bottom: 4,
                        ),
                        decoration: ShapeDecoration(
                          color: parentColor.withValues(alpha: 0.3),
                          shape: RoundedSuperellipseBorder(
                            borderRadius: context.shapes.borderRadius(1),
                          ),
                        ),
                      ),
                      // 子分类 Wrap
                      Expanded(
                        child: Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: subcategories.map((sub) {
                            final isSubSelected = selectedId == sub.id;
                            final subColor = ColorUtils.category(
                              sub.color,
                              Theme.of(context),
                              fallback: context.appColors.grey,
                            );
                            return _CategoryFilterItem(
                              name: sub.name,
                              color: subColor,
                              isSelected: isSubSelected,
                              category: sub,
                              isSubcategory: true,
                              onTap: () =>
                                  _setCategory(isSubSelected ? null : sub),
                            );
                          }).toList(),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  Widget _buildTagWrap(List<String> tags, ThemeData theme) {
    final colorScheme = theme.colorScheme;

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: tags.map((tag) {
        final isSelected = _localFilter.tags.contains(tag);
        final tagInfo = TagIconList.get(tag);

        return Material(
          color: Colors.transparent,
          child: InkWell(
            onTap: () => _toggleTag(tag),
            customBorder: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(8),
            ),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 200),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
              decoration: ShapeDecoration(
                color: isSelected
                    ? colorScheme.primaryContainer
                    : colorScheme.surfaceContainerHighest.withValues(
                        alpha: 0.5,
                      ),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(8),
                  side: BorderSide(
                    color: isSelected
                        ? colorScheme.primary.withValues(alpha: 0.5)
                        : Colors.transparent,
                    width: 1,
                  ),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (tagInfo != null || isSelected)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: SizedBox(
                        width: 14,
                        height: 14,
                        child: Center(
                          child: isSelected
                              ? Icon(
                                  Symbols.check_rounded,
                                  size: 14,
                                  color: context.emphasis.selected,
                                )
                              : FaIcon(
                                  tagInfo!.icon,
                                  size: 12,
                                  color: ColorUtils.themed(
                                    tagInfo.color,
                                    Theme.of(context),
                                  ),
                                ),
                        ),
                      ),
                    ),
                  Text(
                    tag,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: isSelected
                          ? colorScheme.primary
                          : colorScheme.onSurfaceVariant,
                      fontWeight: isSelected
                          ? FontWeight.w600
                          : FontWeight.normal,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      }).toList(),
    );
  }
}

/// 过滤器选项 Chip
class _FilterChip extends StatelessWidget {
  final String label;
  final bool isSelected;
  final VoidCallback onTap;
  final IconData? icon;

  const _FilterChip({
    required this.label,
    required this.isSelected,
    required this.onTap,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        customBorder: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          decoration: ShapeDecoration(
            color: isSelected
                ? colorScheme.primaryContainer
                : colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(8),
              side: BorderSide(
                color: isSelected
                    ? colorScheme.primary.withValues(alpha: 0.5)
                    : Colors.transparent,
                width: 1,
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(
                  icon,
                  size: 14,
                  color: isSelected
                      ? colorScheme.primary
                      : colorScheme.onSurfaceVariant,
                ),
                const SizedBox(width: 4),
              ],
              Text(
                label,
                style: theme.textTheme.labelMedium?.copyWith(
                  color: isSelected
                      ? context.emphasis.selected
                      : colorScheme.onSurfaceVariant,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
              if (isSelected) ...[
                const SizedBox(width: 4),
                Icon(
                  Symbols.check_rounded,
                  size: 14,
                  color: context.emphasis.selected,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 分类过滤项
class _CategoryFilterItem extends StatelessWidget {
  final String name;
  final Color color;
  final bool isSelected;
  final VoidCallback onTap;
  final bool isAll;
  final Category? category;
  final bool isSubcategory;

  const _CategoryFilterItem({
    required this.name,
    required this.color,
    required this.isSelected,
    required this.onTap,
    this.isAll = false,
    this.category,
    this.isSubcategory = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    // 图标逻辑
    FaIconData? faIcon;

    if (category != null) {
      faIcon = FontAwesomeHelper.getIcon(category!.icon);
    }

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        customBorder: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(6),
        ),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 200),
          padding: EdgeInsets.only(
            left: isSubcategory ? 6 : 10,
            right: 10,
            top: 6,
            bottom: 6,
          ),
          decoration: ShapeDecoration(
            color: isSelected
                ? color.withValues(alpha: 0.15)
                : color.withValues(alpha: 0.08),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(6),
              side: BorderSide(
                color: isSelected ? color : color.withValues(alpha: 0.2),
                width: 1,
              ),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (isAll)
                Icon(
                  Symbols.all_inclusive_rounded,
                  size: 12,
                  color: theme.colorScheme.onSurface,
                )
              else if (faIcon != null)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: FaIcon(faIcon, size: 12, color: color),
                )
              else if (category?.readRestricted ?? false)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: Icon(Symbols.lock_rounded, size: 12, color: color),
                )
              else
                _buildDot(),

              if (!isAll &&
                  faIcon == null &&
                  !(category?.readRestricted ?? false))
                const SizedBox(width: 6)
              else if (isAll)
                const SizedBox(width: 6),

              Text(
                name,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
                  color: theme.colorScheme.onSurface,
                  fontSize: isSubcategory ? 12 : null,
                ),
              ),
              if (isSelected) ...[
                const SizedBox(width: 6),
                Icon(Symbols.check_rounded, size: 14, color: color),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildDot() {
    return Container(
      width: 8,
      height: 8,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }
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
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Row(
          children: [
            Expanded(child: _buildChips()),
            if (onClearAll != null && filter.activeFilterCount > 1)
              IconButton(
                tooltip: context.l10n.search_clearAll,
                onPressed: onClearAll,
                icon: const Icon(Symbols.filter_list_off_rounded, size: 20),
              ),
          ],
        ),
      );
    }
    final colorScheme = Theme.of(context).colorScheme;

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
                      Icon(
                        Symbols.filter_list_rounded,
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
                        InkWell(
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

  Widget _buildChips() => SingleChildScrollView(
    scrollDirection: Axis.horizontal,
    child: Row(
      children: [
        if (filter.titleOnly)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _RemovableChip(
              label: S.current.search_titleOnly,
              onDeleted: onClearTitleOnly,
            ),
          ),
        if (filter.bookmarksOnly)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _RemovableChip(
              label: S.current.search_myBookmarks,
              onDeleted: onClearBookmarks,
            ),
          ),
        // 分类
        if (filter.categoryId != null && onClearCategory != null)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: RemovableCategoryBadge(
              name: filter.categoryName ?? S.current.search_category,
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
              onDeleted: onClearStatus,
            ),
          ),
        // 时间范围
        if (filter.afterDate != null || filter.beforeDate != null)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: _RemovableChip(
              label: _formatDateRange(filter.afterDate, filter.beforeDate),
              icon: Symbols.calendar_today_rounded,
              onDeleted: onClearDateRange,
            ),
          ),
        // 标签
        ...filter.tags.map(
          (tag) => Padding(
            padding: const EdgeInsets.only(right: 8),
            child: RemovableTagBadge(
              name: tag,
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

  String _formatDateRange(DateTime? after, DateTime? before) {
    final l10n = S.current;
    if (after != null && before != null) {
      return '${_formatShortDate(after)} - ${_formatShortDate(before)}';
    } else if (after != null) {
      return l10n.search_afterDate(_formatShortDate(after));
    } else if (before != null) {
      return l10n.search_beforeDate(_formatShortDate(before));
    }
    return l10n.search_dateRange;
  }

  String _formatShortDate(DateTime date) {
    return '${date.month}/${date.day}';
  }
}

/// 可移除的 Chip
class _RemovableChip extends StatelessWidget {
  final String label;
  final IconData? icon;
  final VoidCallback? onDeleted;

  const _RemovableChip({required this.label, this.icon, this.onDeleted});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;

    return InkWell(
      onTap: onDeleted,
      customBorder: RoundedSuperellipseBorder(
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
                  Icon(icon, size: 14, color: colorScheme.onPrimaryContainer),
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
                  Icon(
                    Symbols.close_rounded,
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
