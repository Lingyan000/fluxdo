import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/models/category.dart';

import 'category_selection_view.dart';
import 'topic_selection_sheet.dart';

class CategorySelectionSheet extends StatelessWidget {
  final List<Category> categories;
  final Category? selectedCategory;

  const CategorySelectionSheet({
    super.key,
    required this.categories,
    this.selectedCategory,
  }) : onFilterSelected = null;

  /// 浏览筛选可选择所有传入分类，回调 null 表示选择全部分类。
  /// 回调由调用方处理弹层返回值，以区分清除筛选与取消。
  const CategorySelectionSheet.filter({
    super.key,
    required this.categories,
    this.selectedCategory,
    required ValueChanged<Category?> onSelected,
  }) : onFilterSelected = onSelected;

  final ValueChanged<Category?>? onFilterSelected;

  static bool _canPost(Category category) => category.canCreateTopic;

  @override
  Widget build(BuildContext context) {
    final filter = onFilterSelected;
    return FluxResizableSheet.scrollable(
      initialSize: 0.7,
      title: Text(context.l10n.topic_selectCategory),
      builder: (sheet, scroll) => CategorySelectionView(
        categories: categories,
        selectedIds: {?selectedCategory?.id},
        scrollController: scroll,
        include: filter == null ? _canPost : null,
        onPick: filter ?? (category) => Navigator.pop(sheet, category),
        onPickAll: filter == null ? null : () => filter(null),
      ),
    );
  }
}

/// 论坛偏好的多选分类同样支持层级搜索。保留已订阅但站点不再列出的 ID。
class CategorySubscriptionSheet extends StatelessWidget {
  const CategorySubscriptionSheet({
    super.key,
    required this.title,
    required this.categories,
    required this.selected,
  });

  final String title;
  final List<Category> categories;
  final List<int> selected;

  @override
  Widget build(BuildContext context) {
    final byId = {for (final category in categories) category.id: category};
    for (final id in selected) {
      byId.putIfAbsent(id, () => Category.fromJson({'id': id, 'name': '$id'}));
    }
    final options = byId.values.toList();
    return TopicSelectionSheet<int>(
      title: title,
      initial: selected,
      builder: (scroll, draft, change) => CategorySelectionView(
        categories: options,
        multiple: true,
        selectedIds: draft.toSet(),
        scrollController: scroll,
        onPick: (category) {
          final next = draft.toSet();
          if (!next.remove(category.id)) next.add(category.id);
          change(next.toList());
        },
      ),
    );
  }
}
