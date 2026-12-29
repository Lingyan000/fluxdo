import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

/// 搜索列表中各组共用同一条左侧对齐线。
class SearchSectionTitle extends StatelessWidget {
  const SearchSectionTitle(this.label, {super.key, this.trailing});

  final String label;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Padding(
      padding: const EdgeInsetsDirectional.only(start: 8, end: 4),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 32),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text(
                  label,
                  style: theme.textTheme.labelMedium?.copyWith(
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}

/// 历史词、分类和标签均可换行排布。文字特别长时只占一行。
class SearchChip extends StatelessWidget {
  const SearchChip({
    super.key,
    required this.label,
    required this.onTap,
    this.onLongPress,
    this.icon,
    this.accent = false,
  });

  final String label;
  final VoidCallback onTap;
  final VoidCallback? onLongPress;
  final Widget? icon;
  final bool accent;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    return FluxButton(
      variant: FluxButtonVariant.plain,
      onPressed: onTap,
      onLongPress: onLongPress,
      style: FluxButtonStyle.fixed(
        minimumSize: const Size(44, 36),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
        target: FluxDensity.touch,
        density: FluxDensity.touch,
        foregroundColor: colors.onSurface,
        backgroundColor: accent
            ? colors.primaryContainer.withValues(alpha: 0.55)
            : colors.surfaceContainerHighest.withValues(alpha: 0.5),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(22),
        ),
        textStyle: theme.textTheme.bodyMedium?.copyWith(
          fontSize: icon == null ? 14 : 15,
          fontWeight: FontWeight.w400,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            IconTheme.merge(
              data: IconThemeData(
                color: accent
                    ? context.emphasis.accent
                    : colors.onSurfaceVariant,
                size: 17,
              ),
              child: icon!,
            ),
            const SizedBox(width: 7),
          ],
          Flexible(
            child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
          ),
        ],
      ),
    );
  }
}

/// 历史、直达建议和最近浏览共用的无底色列表行。
class SearchListRow extends StatelessWidget {
  const SearchListRow({
    super.key,
    required this.title,
    required this.onTap,
    this.leading,
    this.subtitle,
    this.trailing,
    this.onPreview,
  });

  final Widget title;
  final VoidCallback onTap;
  final Widget? leading;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onPreview;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    return FluxPressable(
      onTap: onTap,
      onLongPress: onPreview,
      onSecondaryTap: onPreview,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(8),
      ),
      child: Container(
        constraints: BoxConstraints(minHeight: subtitle == null ? 48 : 58),
        padding: EdgeInsetsDirectional.only(
          start: 8,
          end: trailing is FluxIconButton ? 0 : 8,
        ),
        child: Row(
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 13)],
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DefaultTextStyle(
                      style: theme.textTheme.bodyLarge!.copyWith(
                        fontSize: leading == null ? 15 : 16,
                        fontWeight: subtitle == null
                            ? FontWeight.w400
                            : FontWeight.w500,
                        color: colors.onSurface,
                        height: 1.35,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      child: title,
                    ),
                    if (subtitle != null)
                      Text(
                        subtitle!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: colors.onSurfaceVariant,
                          fontSize: 13,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            ?trailing,
          ],
        ),
      ),
    );
  }
}
