import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/category.dart';
import '../../utils/color_utils.dart';
import 'category_tile.dart';
import 'topic_selection_view.dart';

/// 先过滤权限，再建立层级。父项缺失或不可选时，子项提升到顶层。
class _CategoryIndex {
  _CategoryIndex(
    List<Category> categories, [
    bool Function(Category)? include,
  ]) {
    byId = {for (final item in categories) item.id: item};
    visible = include == null
        ? byId
        : {
            for (final item in byId.values)
              if (include(item)) item.id: item,
          };
    final roots = <Category>[];
    for (final item in visible.values) {
      final parent = item.parentCategoryId;
      if (parent != null && visible.containsKey(parent)) {
        (children[parent] ??= []).add(item);
      } else {
        roots.add(item);
      }
    }
    for (final root in roots) {
      (children.containsKey(root.id) ? parents : standalone).add(root);
    }
  }

  late final Map<int, Category> byId;
  late final Map<int, Category> visible;
  final children = <int, List<Category>>{};
  final standalone = <Category>[];
  final parents = <Category>[];
}

class _CategoryGroup extends StatelessWidget {
  const _CategoryGroup({
    required this.index,
    required this.parent,
    required this.selected,
    required this.onPick,
    this.multiple = false,
  });

  final _CategoryIndex index;
  final Category parent;
  final Set<int> selected;
  final ValueChanged<Category> onPick;
  final bool multiple;

  @override
  Widget build(BuildContext context) {
    final color = ColorUtils.category(parent.color, FluxTheme.of(context));
    Widget option(Category item) => CategoryTile(
      key: ValueKey(item.id),
      category: item,
      parentCategory: index.byId[item.parentCategoryId],
      selected: selected.contains(item.id),
      multiple: multiple,
      isParent: item.id == parent.id,
      onPick: () => onPick(item),
    );
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          option(parent),
          Stack(
            children: [
              // 引导线由换行后的实际高度决定，不再为整棵子树做固有尺寸测量。
              PositionedDirectional(
                start: 14,
                top: 6,
                bottom: 6,
                width: 2,
                child: ColoredBox(color: color.withValues(alpha: .24)),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 24),
                child: Wrap(
                  spacing: 5,
                  runSpacing: 2,
                  children: [
                    for (final child in index.children[parent.id]!)
                      if (index.children.containsKey(child.id))
                        _CategoryGroup(
                          index: index,
                          parent: child,
                          selected: selected,
                          multiple: multiple,
                          onPick: onPick,
                        )
                      else
                        option(child),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 发帖、筛选和订阅共用分类树，单选交给宿主处理「全部」和重复选择。
class CategorySelectionView extends StatefulWidget {
  const CategorySelectionView({
    super.key,
    required this.categories,
    required this.onPick,
    this.selectedIds = const {},
    this.include,
    this.onPickAll,
    this.scrollController,
    this.multiple = false,
  }) : assert(!multiple || onPickAll == null);

  final List<Category> categories;
  final Set<int> selectedIds;
  final bool Function(Category)? include;
  final ValueChanged<Category> onPick;
  final VoidCallback? onPickAll;
  final ScrollController? scrollController;
  final bool multiple;

  @override
  State<CategorySelectionView> createState() => _CategorySelectionViewState();
}

class _CategorySelectionViewState extends State<CategorySelectionView> {
  String _query = '';
  late _CategoryIndex _index;

  @override
  void initState() {
    super.initState();
    _index = _CategoryIndex(widget.categories, widget.include);
  }

  @override
  void didUpdateWidget(CategorySelectionView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.categories != widget.categories ||
        oldWidget.include != widget.include) {
      _index = _CategoryIndex(widget.categories, widget.include);
    }
  }

  bool _matches(Category category) {
    return category.name.toLowerCase().contains(_query) ||
        category.slug.toLowerCase().contains(_query) ||
        (category.description?.toLowerCase().contains(_query) ?? false);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final selected = widget.selectedIds;
    final picked = widget.multiple
        ? selected.map((id) => _index.byId[id]).whereType<Category>().toList()
        : const <Category>[];
    final found = _query.isEmpty
        ? null
        : _index.visible.values.where(_matches).toList();

    Widget tile(Category item) => CategoryTile(
      key: ValueKey(item.id),
      category: item,
      parentCategory: _index.byId[item.parentCategoryId],
      multiple: widget.multiple,
      selected: selected.contains(item.id),
      onPick: () => widget.onPick(item),
    );

    // 独立分类可能有数百项。分批交给懒加载列表，每批仍按名称宽度自然换行。
    const batch = 24;
    final standalone = _index.standalone;
    final pickAll = widget.onPickAll;
    final batches = standalone.isEmpty && pickAll != null
        ? 1
        : (standalone.length / batch).ceil();
    return TopicSelectionList(
      scrollController: widget.scrollController,
      hint: l10n.category_searchHint,
      onSearch: (text) => setState(() => _query = text.trim().toLowerCase()),
      empty: _query.isEmpty
          ? l10n.category_noCategories
          : l10n.category_noCategoriesFound,
      selected: [for (final category in picked) category.name],
      onRemove: (index) => widget.onPick(picked[index]),
      itemCount: found?.length ?? (batches + _index.parents.length),
      itemBuilder: (_, index) {
        if (found != null) return _line(context, found[index], index > 0);
        if (index < batches) {
          return Wrap(
            spacing: 8,
            runSpacing: 2,
            children: [
              if (index == 0 && pickAll != null)
                CategoryTile.all(
                  label: l10n.category_allCategories,
                  selected: selected.isEmpty,
                  onPick: pickAll,
                ),
              ...standalone.skip(index * batch).take(batch).map(tile),
            ],
          );
        }
        return _CategoryGroup(
          index: _index,
          parent: _index.parents[index - batches],
          selected: selected,
          onPick: widget.onPick,
          multiple: widget.multiple,
        );
      },
    );
  }

  Widget _line(BuildContext context, Category category, bool divider) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    final selected = widget.selectedIds;
    final active = selected.contains(category.id);
    final description = category.description;
    final parent = _index.byId[category.parentCategoryId];
    final row = FluxListRow(
      selected: active,
      selectedColor: colors.accent,
      gap: 12,
      minHeight: theme.density.minTarget + 8,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12),
      leading: CategoryIcon(
        category: category,
        parentCategory: parent,
        size: 20,
        color: ColorUtils.category(category.color, theme),
        showLockWhenRestricted: false,
      ),
      title: Row(
        children: [
          Flexible(
            child: Text(
              category.name,
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (category.readRestricted) ...[
            const SizedBox(width: 6),
            AppIcon(AppIcons.topicClosed, size: 14, color: colors.secondary),
          ],
        ],
      ),
      subtitle: parent != null
          ? Text(parent.name, maxLines: 1, overflow: TextOverflow.ellipsis)
          : description == null || description.isEmpty
          ? null
          : Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            ),
      trailing: active
          ? AppIcon(AppIcons.check, size: 20, color: colors.accent)
          : widget.multiple
          ? AppIcon(AppIcons.add, size: 18, color: colors.secondary)
          : null,
      onTap: () => widget.onPick(category),
    );
    return Column(
      key: ValueKey(category.id),
      children: [
        if (divider)
          FluxDivider(
            height: 1,
            thickness: .5,
            indent: 44,
            endIndent: 12,
            color: colors.border.withValues(alpha: .42),
          ),
        row,
      ],
    );
  }
}
