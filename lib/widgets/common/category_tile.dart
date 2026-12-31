import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../../models/category.dart';
import '../../services/discourse_cache_manager.dart';
import '../../utils/color_utils.dart';
import '../../utils/font_awesome_helper.dart';
import '../../utils/url_helper.dart';
import 'animated_image_boundary.dart';

/// 父项和子项共用站点标识、分类色及完整名称，层级由外层布局表达。
class CategoryTile extends StatelessWidget {
  const CategoryTile({
    super.key,
    required Category this.category,
    this.parentCategory,
    required this.selected,
    required this.onPick,
    this.multiple = false,
    this.isParent = false,
  }) : label = null;

  const CategoryTile.all({
    super.key,
    required String this.label,
    required this.selected,
    required this.onPick,
  }) : category = null,
       parentCategory = null,
       isParent = false,
       multiple = false;

  final Category? category;
  final Category? parentCategory;
  final String? label;
  final bool selected;
  final VoidCallback onPick;
  final bool multiple;
  final bool isParent;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final item = category;
    final colors = theme.colors;
    final color = item == null
        ? colors.accent
        : ColorUtils.category(item.color, theme);
    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(10),
    );
    final fill = selected
        ? color.withValues(alpha: .15)
        : isParent
        ? null
        : color.withValues(alpha: .075);
    final edge = selected
        ? BorderSide(color: color)
        : isParent
        ? BorderSide.none
        : BorderSide(color: color.withValues(alpha: .16));
    final child = Semantics(
      selected: multiple ? null : selected,
      checked: multiple ? selected : null,
      inMutuallyExclusiveGroup: !multiple,
      child: FluxPressable(
        onTap: onPick,
        minimumTarget: FluxDensity.compact.minTarget,
        shape: shape,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            DecoratedBox(
              decoration: ShapeDecoration(
                color: fill,
                shape: shape.copyWith(side: edge),
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 7),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: isParent ? 8 : 4,
                  children: [
                    if (item == null)
                      AppIcon(AppIcons.infinity, size: 14, color: color)
                    else
                      CategoryIcon(
                        category: item,
                        parentCategory: parentCategory,
                        size: isParent ? 18 : 12,
                        color: color,
                      ),
                    Flexible(
                      child: Text(
                        item?.name ?? label!,
                        style: theme.text.body.copyWith(
                          fontSize: isParent ? 15 : 12,
                          height: 1.3,
                          fontWeight: isParent
                              ? FontWeight.w600
                              : FontWeight.w500,
                          color: colors.foreground,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // 选中标记不占行宽，多选时相邻分类不会在手指下换行。
            if (selected)
              PositionedDirectional(
                top: -4,
                end: -2,
                child: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: theme.colorScheme.primary,
                    shape: context.shapes.circle(),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(2),
                    child: AppIcon(
                      AppIcons.check,
                      size: 10,
                      color: theme.colorScheme.onPrimary,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
    final description = item?.description;
    return description == null || description.isEmpty
        ? child
        : FluxTooltip(message: description, child: child);
  }
}

/// 分组和搜索结果使用同一套站点图标、徽标及缺省标记。
class CategoryIcon extends StatelessWidget {
  const CategoryIcon({
    super.key,
    required this.category,
    this.parentCategory,
    required this.size,
    required this.color,
    this.showLockWhenRestricted = true,
  });

  final Category category;
  final Category? parentCategory;
  final double size;
  final Color color;
  final bool showLockWhenRestricted;

  @override
  Widget build(BuildContext context) {
    Widget marker() => showLockWhenRestricted && category.readRestricted
        ? AppIcon(AppIcons.topicClosed, size: size, color: color)
        : Center(
            child: SizedBox.square(
              dimension: size * 2 / 3,
              child: DecoratedBox(
                decoration: BoxDecoration(color: color, shape: BoxShape.circle),
              ),
            ),
          );
    // 子分类优先使用站点配置的 FA 或上传图，两者都没有时只继承父级图形。
    var glyph = FontAwesomeHelper.getIcon(category.icon);
    var logo = category.uploadedLogo;
    if (glyph == null && (logo == null || logo.isEmpty)) {
      glyph = FontAwesomeHelper.getIcon(parentCategory?.icon);
      logo = parentCategory?.uploadedLogo;
    }
    return SizedBox.square(
      dimension: size,
      child: glyph != null
          ? FittedBox(
              child: FaIcon(glyph, size: size, color: color),
            )
          : logo != null && logo.isNotEmpty
          ? categoryLogoImage(logo, errorBuilder: (_, _, _) => marker())
          : marker(),
    );
  }
}

/// 分类入口共用上传图的解码和离屏暂停逻辑，加载失败时保留各自的替代图形。
Widget categoryLogoImage(
  String url, {
  double? size,
  required ImageErrorWidgetBuilder errorBuilder,
}) => AnimatedImageBoundary.wrap(
  Image(
    image: discourseImageProvider(UrlHelper.resolveUrlWithCdn(url)),
    width: size,
    height: size,
    fit: BoxFit.contain,
    errorBuilder: errorBuilder,
  ),
);
