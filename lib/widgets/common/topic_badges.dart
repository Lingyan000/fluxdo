import 'package:common_ui/common_ui.dart' show UiShapesContext;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../../models/category.dart';
import '../../utils/url_helper.dart';
import '../../services/discourse_cache_manager.dart';
import '../../utils/tag_icon_list.dart';
import '../../utils/color_utils.dart';

class BadgeSize {
  final EdgeInsets padding;
  final double radius;
  final double iconSize;
  final double fontSize;

  const BadgeSize({
    required this.padding,
    required this.radius,
    required this.iconSize,
    required this.fontSize,
  });

  // Matches TopicCard tag/category badges.
  static const BadgeSize compact = BadgeSize(
    padding: EdgeInsets.symmetric(horizontal: 8, vertical: 3),
    radius: 6,
    iconSize: 10,
    fontSize: 10,
  );
}

class TagBadge extends StatelessWidget {
  final String name;
  final BadgeSize size;
  final TextStyle? textStyle;
  final Color? backgroundColor;
  final Border? border;
  final VoidCallback? onTap;

  const TagBadge({
    super.key,
    required this.name,
    this.size = BadgeSize.compact,
    this.textStyle,
    this.backgroundColor,
    this.border,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final tagInfo = TagIconList.get(name);
    final badge = TopicLabelBadge(
      label: name,
      size: size,
      textStyle: textStyle,
      backgroundColor: backgroundColor,
      border: border,
      leading: tagInfo == null
          ? null
          : FaIcon(
              tagInfo.icon,
              size: size.iconSize,
              color: ColorUtils.themed(tagInfo.color, FluxTheme.of(context)),
            ),
    );
    if (onTap == null) return badge;
    return GestureDetector(onTap: onTap, child: badge);
  }
}

/// 话题标签与私信标识共用的紧凑徽章。
class TopicLabelBadge extends StatelessWidget {
  const TopicLabelBadge({
    super.key,
    required this.label,
    this.leading,
    this.size = BadgeSize.compact,
    this.textStyle,
    this.backgroundColor,
    this.border,
  });

  final String label;
  final Widget? leading;
  final BadgeSize size;
  final TextStyle? textStyle;
  final Color? backgroundColor;
  final Border? border;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final bg =
        backgroundColor ??
        theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5);
    final text =
        textStyle ??
        theme.textTheme.labelSmall?.copyWith(
          fontSize: size.fontSize,
          color: theme.colorScheme.onSurfaceVariant,
        );

    return ClipRSuperellipse(
      borderRadius: context.shapes.borderRadius(size.radius),
      child: Container(
        padding: size.padding,
        decoration: BoxDecoration(color: bg, border: border),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 4)],
            Flexible(child: Text(label, style: text)),
          ],
        ),
      ),
    );
  }
}

/// 可删除的标签徽章
class RemovableTagBadge extends StatelessWidget {
  final String name;
  final VoidCallback onDeleted;
  final BadgeSize size;
  final double? minimumTarget;
  final Color? backgroundColor;

  const RemovableTagBadge({
    super.key,
    required this.name,
    required this.onDeleted,
    this.size = BadgeSize.compact,
    this.minimumTarget,
    this.backgroundColor,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final tagInfo = TagIconList.get(name);
    final bg =
        backgroundColor ??
        theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6);

    return FluxSurface(
      color: FluxSwatches.transparent,
      child: FluxPressable(
        onTap: onDeleted,
        minimumTarget: minimumTarget,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(size.radius),
        ),
        child: Container(
          padding: size.padding,
          decoration: ShapeDecoration(
            color: bg,
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(size.radius),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (tagInfo != null) ...[
                FaIcon(
                  tagInfo.icon,
                  size: size.iconSize,
                  color: ColorUtils.themed(tagInfo.color, FluxTheme.of(context)),
                ),
                const SizedBox(width: 4),
              ],
              Text(
                name,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: size.fontSize,
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(width: 6),
              AppIcon(
                AppIcons.close,
                size: size.iconSize + 2,
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: 0.7,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 可删除的分类徽章
class RemovableCategoryBadge extends StatelessWidget {
  final String name;
  final VoidCallback onDeleted;
  final BadgeSize size;
  final double? minimumTarget;

  const RemovableCategoryBadge({
    super.key,
    required this.name,
    required this.onDeleted,
    this.size = BadgeSize.compact,
    this.minimumTarget,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final bg = theme.colorScheme.secondaryContainer;

    return FluxSurface(
      color: FluxSwatches.transparent,
      child: FluxPressable(
        onTap: onDeleted,
        minimumTarget: minimumTarget,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(size.radius),
        ),
        child: Container(
          padding: size.padding,
          decoration: ShapeDecoration(
            color: bg,
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(size.radius),
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(
                AppIcons.layers,
                size: size.iconSize,
                color: theme.colorScheme.onSecondaryContainer,
              ),
              const SizedBox(width: 4),
              Text(
                name,
                style: theme.textTheme.labelSmall?.copyWith(
                  fontSize: size.fontSize,
                  color: theme.colorScheme.onSecondaryContainer,
                ),
              ),
              const SizedBox(width: 6),
              AppIcon(
                AppIcons.close,
                size: size.iconSize + 2,
                color: theme.colorScheme.onSecondaryContainer.withValues(
                  alpha: 0.7,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class CategoryBadge extends StatelessWidget {
  final Category category;
  final FaIconData? faIcon;
  final String? logoUrl;
  final BadgeSize size;
  final TextStyle? textStyle;
  final bool showLockWhenRestricted;
  final VoidCallback? onTap;

  const CategoryBadge({
    super.key,
    required this.category,
    this.faIcon,
    this.logoUrl,
    this.size = BadgeSize.compact,
    this.textStyle,
    this.showLockWhenRestricted = true,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final categoryColor = ColorUtils.category(
      category.color,
      FluxTheme.of(context),
    );
    final text =
        textStyle ??
        theme.textTheme.labelSmall?.copyWith(
          fontSize: size.fontSize,
          fontWeight: FontWeight.w500,
          color: theme.colorScheme.onSurface,
        );

    Widget badge = Container(
      padding: size.padding,
      decoration: ShapeDecoration(
        color: categoryColor.withValues(alpha: 0.08),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(size.radius),
          side: BorderSide(
            color: categoryColor.withValues(alpha: 0.2),
            width: 1,
          ),
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (faIcon != null)
            Padding(
              padding: const EdgeInsets.only(right: 4),
              child: FaIcon(faIcon, size: size.iconSize, color: categoryColor),
            )
          else if (logoUrl != null && logoUrl!.isNotEmpty)
            Image(
              image: discourseImageProvider(
                UrlHelper.resolveUrlWithCdn(logoUrl!),
              ),
              width: size.iconSize,
              height: size.iconSize,
              fit: BoxFit.contain,
              errorBuilder: (context, error, stackTrace) {
                return _buildCategoryDot(categoryColor);
              },
            )
          else if (showLockWhenRestricted && category.readRestricted)
            _buildCategoryLock(categoryColor)
          else
            _buildCategoryDot(categoryColor),
          const SizedBox(width: 4),
          // Flexible + ellipsis：外部限宽（如 TopicCard 单行折叠）时截断
          // 而不是 RenderFlex overflow；不限宽时仍按内容自适应。
          Flexible(
            child: Text(
              category.name,
              style: text,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ],
      ),
    );

    if (onTap != null) {
      return GestureDetector(onTap: onTap, child: badge);
    }
    return badge;
  }

  Widget _buildCategoryDot(Color color) {
    return Container(
      width: size.iconSize * 0.6,
      height: size.iconSize * 0.6,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
  }

  Widget _buildCategoryLock(Color color) {
    return AppIcon(AppIcons.topicClosed, size: size.iconSize, color: color);
  }
}
