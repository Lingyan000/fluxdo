import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../../models/category.dart';
import '../../providers/discourse_providers.dart';
import '../../providers/pinned_categories_provider.dart';
import '../../utils/font_awesome_helper.dart';
import '../common/category_tile.dart' show categoryLogoImage;
import '../../pages/category_topics_page.dart';

import 'package:common_ui/common_ui.dart';

import '../../../../../l10n/s.dart';
import '../../utils/color_utils.dart';

// ============================================================
// 工具函数
// ============================================================

/// 构建分类图标 widget
/// [preferImage] 为 true 时图片优先（用于网格），false 时图标优先（用于 chips）
Widget _buildCategoryIcon(
  Category category,
  Color color,
  double size, {
  bool preferImage = false,
}) {
  final logoUrl = category.uploadedLogo;
  final faIcon = FontAwesomeHelper.getIcon(category.icon);

  if (preferImage) {
    // 图片优先：logo → FA 图标 → lock → 色点
    if (logoUrl != null && logoUrl.isNotEmpty) {
      return categoryLogoImage(
        logoUrl,
        size: size,
        errorBuilder: (_, e, s) {
          if (faIcon != null) {
            return FaIcon(faIcon, size: size * 0.7, color: color);
          }
          return _buildColorDot(color, size * 0.5);
        },
      );
    }
    if (faIcon != null) return FaIcon(faIcon, size: size * 0.7, color: color);
  } else {
    // 图标优先：FA 图标 → logo → lock → 色点
    if (faIcon != null) return FaIcon(faIcon, size: size * 0.7, color: color);
    if (logoUrl != null && logoUrl.isNotEmpty) {
      return categoryLogoImage(
        logoUrl,
        size: size,
        errorBuilder: (_, e, s) => _buildColorDot(color, size * 0.5),
      );
    }
  }

  if (category.readRestricted) {
    return AppIcon(AppIcons.topicClosed, size: size * 0.7, color: color);
  }

  return _buildColorDot(color, size * 0.5);
}

Widget _buildColorDot(Color color, double size) {
  return Container(
    width: size,
    height: size,
    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
  );
}

/// 弹出子分类选择菜单（浏览模式：导航到分类话题页）
Future<void> _showSubcategoryMenu({
  required BuildContext context,
  required Offset tapPosition,
  required Category parent,
  required List<Category> subcategories,
  required Color parentColor,
  required VoidCallback onDone,
}) async {
  final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
  final result = await showFluxMenu<Category>(
    context: context,
    position: RelativeRect.fromRect(
      Rect.fromCenter(center: tapPosition, width: 0, height: 0),
      Offset.zero & overlay.size,
    ),
    elevation: 6,
    items: [
      // "全部"
      FluxMenuItem<Category>(
        value: parent,
        child: Row(
          children: [
            _buildCategoryIcon(parent, parentColor, 20),
            const SizedBox(width: 10),
            Text(
              S.current.common_all,
              style: const TextStyle(fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
      // 子分类
      ...subcategories.map((sub) {
        final subColor = ColorUtils.category(sub.color, FluxTheme.of(context));
        return FluxMenuItem<Category>(
          value: sub,
          child: Row(
            children: [
              _buildCategoryIcon(sub, subColor, 20),
              const SizedBox(width: 10),
              Expanded(child: Text(sub.name, overflow: TextOverflow.ellipsis)),
            ],
          ),
        );
      }),
    ],
  );

  if (result != null && context.mounted) {
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) => CategoryTopicsPage(category: result),
      ),
    );
  }
}

// ============================================================
// 分类浏览 BottomSheet（一级页面）
// ============================================================

class CategoryTabManagerSheet extends ConsumerWidget {
  const CategoryTabManagerSheet({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pinnedIds = ref.watch(pinnedCategoriesProvider);
    final categoriesAsync = ref.watch(categoriesProvider);
    final categoryMapAsync = ref.watch(categoryMapProvider);

    return FluxSheetScaffold(
      title: S.current.category_browse,
      showCloseButton: false,
      contentPadding: EdgeInsets.zero,
      child: categoriesAsync.when(
        data: (categories) {
          final categoryMap = categoryMapAsync.value ?? {};
          return _BrowseContent(
            pinnedIds: pinnedIds,
            categories: categories,
            categoryMap: categoryMap,
          );
        },
        loading: () => const Center(child: FluxSpinner()),
        error: (e, _) =>
            Center(child: Text(S.current.category_loadFailed(e.toString()))),
      ),
    );
  }
}

class _BrowseContent extends ConsumerWidget {
  final List<int> pinnedIds;
  final List<Category> categories;
  final Map<int, Category> categoryMap;

  const _BrowseContent({
    required this.pinnedIds,
    required this.categories,
    required this.categoryMap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;

    final pinnedCategories = pinnedIds
        .map((id) => categoryMap[id])
        .whereType<Category>()
        .toList();

    // 所有顶级分类
    final topCategories = categories
        .where((c) => c.parentCategoryId == null)
        .toList();

    // 父→子映射
    final Map<int, List<Category>> subcategoryMap = {};
    for (final c in categories) {
      if (c.parentCategoryId != null) {
        subcategoryMap.putIfAbsent(c.parentCategoryId!, () => []);
        subcategoryMap[c.parentCategoryId]!.add(c);
      }
    }

    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
      children: [
        // ---- 我的分类 ----
        Row(
          children: [
            Text(
              S.current.category_myCategories,
              style: theme.textTheme.labelMedium?.copyWith(
                fontWeight: FontWeight.w500,
                color: colorScheme.outline,
                letterSpacing: 0.5,
              ),
            ),
            const Spacer(),
            FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () {
                Navigator.push(
                  context,
                  InteractionPageRoute(
                    builder: (_) => const PinnedCategoryEditPage(),
                  ),
                );
              },
              icon: AppIcon(AppIcons.compose, size: 14),
              style: FluxButtonStyle.fixed(
                density: FluxDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 8),
                textStyle: const TextStyle(fontSize: 13),
              ),
              child: Text(S.current.common_edit),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (pinnedCategories.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Text(
              S.current.category_editHint,
              style: TextStyle(color: colorScheme.outline, fontSize: 13),
            ),
          )
        else
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Wrap(
              spacing: 8,
              runSpacing: 8,
              children: pinnedCategories.map((category) {
                final color = ColorUtils.category(
                  category.color,
                  FluxTheme.of(context),
                );
                return _buildQuickChip(context, category, color);
              }).toList(),
            ),
          ),

        const SizedBox(height: 4),

        // ---- 全部分类（网格） ----
        Text(
          S.current.category_allCategories,
          style: theme.textTheme.labelMedium?.copyWith(
            fontWeight: FontWeight.w500,
            color: colorScheme.outline,
            letterSpacing: 0.5,
          ),
        ),
        const SizedBox(height: 12),

        // 网格：全部 + 顶级分类
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 88,
            childAspectRatio: 0.9,
            crossAxisSpacing: 8,
            mainAxisSpacing: 4,
          ),
          itemCount: topCategories.length,
          itemBuilder: (context, index) {
            final category = topCategories[index];
            final color = ColorUtils.category(
              category.color,
              FluxTheme.of(context),
            );
            final subs = subcategoryMap[category.id];
            final hasSubs = subs != null && subs.isNotEmpty;

            return _CategoryGridItem(
              label: category.name,
              color: color,
              isSelected: false,
              hasSubs: hasSubs,
              iconWidget: _buildCategoryIcon(
                category,
                color,
                24,
                preferImage: true,
              ),
              onTapUp: (details) {
                if (hasSubs) {
                  _showSubcategoryMenu(
                    context: context,
                    tapPosition: details.globalPosition,
                    parent: category,
                    subcategories: subs,
                    parentColor: color,
                    onDone: () => Navigator.pop(context),
                  );
                } else {
                  Navigator.push(
                    context,
                    InteractionPageRoute(
                      builder: (_) => CategoryTopicsPage(category: category),
                    ),
                  );
                }
              },
            );
          },
        ),
      ],
    );
  }

  /// 我的分类区域的快捷 Chip（切换到对应 Tab）
  Widget _buildQuickChip(BuildContext context, Category category, Color color) {
    return FluxPressable(
      borderRadius: context.shapes.borderRadius(6),
      onTap: () {
        // 返回 category ID，TopicsPage 负责切换到对应 Tab
        Navigator.pop(context, category.id);
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: ShapeDecoration(
          color: color.withValues(alpha: 0.08),
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(6),
            side: BorderSide(color: color.withValues(alpha: 0.2)),
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _buildCategoryIcon(category, color, 14),
            const SizedBox(width: 6),
            Text(
              category.name,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// 网格项
// ============================================================

class _CategoryGridItem extends StatefulWidget {
  final String label;
  final Color color;
  final bool isSelected;
  final bool hasSubs;
  final Widget? iconWidget;
  final GestureTapUpCallback? onTapUp;

  const _CategoryGridItem({
    required this.label,
    required this.color,
    required this.isSelected,
    this.hasSubs = false,
    this.iconWidget,
    this.onTapUp,
  });

  @override
  State<_CategoryGridItem> createState() => _CategoryGridItemState();
}

class _CategoryGridItemState extends State<_CategoryGridItem>
    with SingleTickerProviderStateMixin {
  late final _press = FluxPressController(this);

  @override
  void dispose() {
    _press.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final colorScheme = FluxTheme.of(context).colorScheme;
    final isSelected = widget.isSelected;
    final color = widget.color;
    final activate = widget.onTapUp;
    // 子分类菜单按松手位置定位，保留原有的指针坐标。
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTapDown: activate == null ? null : (_) => _press.down(context),
      onTapCancel: activate == null ? null : _press.cancel,
      onTapUp: activate == null
          ? null
          : (details) {
              _press.up();
              activate(details);
            },
      child: FluxPressFeedback(
        controller: _press,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
        ),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // 圆形图标容器
            Container(
              width: 48,
              height: 48,
              decoration: ShapeDecoration(
                color: isSelected
                    ? color.withValues(alpha: 0.2)
                    : colorScheme.surfaceContainerHighest.withValues(
                        alpha: 0.6,
                      ),
                shape: context.shapes.circle(
                  side: isSelected
                      ? BorderSide(color: color, width: 2)
                      : BorderSide.none,
                ),
              ),
              child: Center(
                child: widget.iconWidget ?? const SizedBox.shrink(),
              ),
            ),
            const SizedBox(height: 6),
            // 名称 + 子分类箭头
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    widget.label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: isSelected
                          ? FontWeight.w600
                          : FontWeight.normal,
                      color: isSelected ? color : colorScheme.onSurface,
                    ),
                  ),
                ),
                if (widget.hasSubs)
                  AppIcon(
                    AppIcons.chevronDown,
                    size: 14,
                    color: colorScheme.outline,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

// ============================================================
// 二级页面：编辑固定分类
// ============================================================

class PinnedCategoryEditPage extends ConsumerWidget {
  const PinnedCategoryEditPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pinnedIds = ref.watch(pinnedCategoriesProvider);
    final categoriesAsync = ref.watch(categoriesProvider);
    final categoryMapAsync = ref.watch(categoryMapProvider);
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;

    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(S.current.category_editMyCategories),
      ),
      scrollBody: (topInset) => categoriesAsync.when(
        data: (categories) {
          final categoryMap = categoryMapAsync.value ?? {};
          return _EditContent(
            topInset: topInset,
            pinnedIds: pinnedIds,
            categories: categories,
            categoryMap: categoryMap,
            theme: theme,
            colorScheme: colorScheme,
          );
        },
        loading: () => Padding(
          padding: EdgeInsets.only(top: topInset),
          child: const Center(child: FluxSpinner()),
        ),
        error: (e, _) => Padding(
          padding: EdgeInsets.only(top: topInset),
          child: Center(
            child: Text(S.current.category_loadFailed(e.toString())),
          ),
        ),
      ),
    );
  }
}

class _EditContent extends ConsumerWidget {
  final double topInset;
  final List<int> pinnedIds;
  final List<Category> categories;
  final Map<int, Category> categoryMap;
  final FluxThemeData theme;
  final FluxPalette colorScheme;

  const _EditContent({
    required this.topInset,
    required this.pinnedIds,
    required this.categories,
    required this.categoryMap,
    required this.theme,
    required this.colorScheme,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pinnedCategories = pinnedIds
        .map((id) => categoryMap[id])
        .whereType<Category>()
        .toList();

    // 未 pin 的顶级分类
    final topLevel = categories
        .where((c) => c.parentCategoryId == null && !pinnedIds.contains(c.id))
        .toList();

    // 未 pin 的子分类映射
    final Map<int, List<Category>> subMap = {};
    for (final c in categories) {
      if (c.parentCategoryId != null && !pinnedIds.contains(c.id)) {
        subMap.putIfAbsent(c.parentCategoryId!, () => []);
        subMap[c.parentCategoryId]!.add(c);
      }
    }

    return ListView(
      padding: EdgeInsets.fromLTRB(16, topInset + 12, 16, 12),
      children: [
        // ---- 已添加 ----
        Text(
          S.current.common_added,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w500,
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          S.current.category_dragHint,
          style: TextStyle(color: colorScheme.outline, fontSize: 12),
        ),
        const SizedBox(height: 8),
        if (pinnedCategories.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 16),
            child: Center(
              child: Text(
                S.current.category_addHint,
                style: TextStyle(color: colorScheme.outline, fontSize: 13),
              ),
            ),
          )
        else
          ReorderableList(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: pinnedCategories.length,
            onReorderItem: (oldIndex, newIndex) {
              ref
                  .read(pinnedCategoriesProvider.notifier)
                  .reorder(oldIndex, newIndex);
            },
            proxyDecorator: (child, index, animation) {
              return FluxSurface(
                elevation: 2,
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(8),
                ),
                child: child,
              );
            },
            itemBuilder: (context, index) {
              final category = pinnedCategories[index];
              final color = ColorUtils.category(
                category.color,
                FluxTheme.of(context),
              );
              return _PinnedCategoryTile(
                key: ValueKey(category.id),
                category: category,
                color: color,
                categoryMap: categoryMap,
                index: index,
                onRemove: () {
                  ref
                      .read(pinnedCategoriesProvider.notifier)
                      .remove(category.id);
                },
              );
            },
          ),

        const SizedBox(height: 20),
        const FluxDivider.list(),
        const SizedBox(height: 12),

        // ---- 可添加（网格） ----
        Text(
          S.current.category_available,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w500,
            color: colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 8),

        // 网格展示可添加的顶级分类
        GridView.builder(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 88,
            childAspectRatio: 0.9,
            crossAxisSpacing: 8,
            mainAxisSpacing: 4,
          ),
          itemCount: topLevel.length,
          itemBuilder: (context, index) {
            final category = topLevel[index];
            final color = ColorUtils.category(
              category.color,
              FluxTheme.of(context),
            );
            final subs = subMap[category.id];
            final hasSubs = subs != null && subs.isNotEmpty;

            return _CategoryGridItem(
              label: category.name,
              color: color,
              isSelected: false,
              hasSubs: hasSubs,
              iconWidget: _buildCategoryIcon(
                category,
                color,
                24,
                preferImage: true,
              ),
              onTapUp: (details) {
                if (hasSubs) {
                  _showAddSubcategoryMenu(
                    context: context,
                    ref: ref,
                    tapPosition: details.globalPosition,
                    parent: category,
                    subcategories: subs,
                    parentColor: color,
                  );
                } else {
                  ref.read(pinnedCategoriesProvider.notifier).add(category.id);
                }
              },
            );
          },
        ),
      ],
    );
  }

  /// 弹出子分类菜单（添加模式：选择添加哪个）
  Future<void> _showAddSubcategoryMenu({
    required BuildContext context,
    required WidgetRef ref,
    required Offset tapPosition,
    required Category parent,
    required List<Category> subcategories,
    required Color parentColor,
  }) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final allItems = [parent, ...subcategories];

    final result = await showFluxMenu<Category>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromCenter(center: tapPosition, width: 0, height: 0),
        Offset.zero & overlay.size,
      ),
      elevation: 6,
      items: allItems.map((cat) {
        final color = ColorUtils.category(cat.color, FluxTheme.of(context));
        final isParent = cat.id == parent.id;
        return FluxMenuItem<Category>(
          value: cat,
          child: Row(
            children: [
              _buildCategoryIcon(cat, color, 20),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  isParent ? S.current.category_parentAll(cat.name) : cat.name,
                  style: TextStyle(
                    fontWeight: isParent ? FontWeight.w500 : FontWeight.normal,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        );
      }).toList(),
    );

    if (result != null && context.mounted) {
      ref.read(pinnedCategoriesProvider.notifier).add(result.id);
    }
  }
}

// ============================================================
// 已固定分类行（编辑页）
// ============================================================

class _PinnedCategoryTile extends StatelessWidget {
  final Category category;
  final Color color;
  final Map<int, Category> categoryMap;
  final VoidCallback onRemove;
  final int index;

  const _PinnedCategoryTile({
    super.key,
    required this.category,
    required this.color,
    required this.categoryMap,
    required this.onRemove,
    required this.index,
  });

  @override
  Widget build(BuildContext context) {
    final colorScheme = FluxTheme.of(context).colorScheme;
    final parentName = category.parentCategoryId != null
        ? categoryMap[category.parentCategoryId]?.name
        : null;

    return Container(
      margin: const EdgeInsets.only(bottom: 4),
      decoration: ShapeDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.3),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            _buildCategoryIcon(category, color, 20),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    category.name,
                    style: const TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (parentName != null)
                    Text(
                      parentName,
                      style: TextStyle(
                        fontSize: 12,
                        color: colorScheme.outline,
                      ),
                    ),
                ],
              ),
            ),
            FluxPressable(
              pressStyle: FluxPressStyle.icon,
              shape: context.shapes.circle(),
              onTap: onRemove,
              child: AppIcon(
                AppIcons.minusCircle,
                size: 20,
                color: colorScheme.error,
              ),
            ),
            const SizedBox(width: 12),
            ReorderableDragStartListener(
              index: index,
              child: AppIcon(
                AppIcons.dragHandle,
                size: 20,
                color: colorScheme.outline,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
