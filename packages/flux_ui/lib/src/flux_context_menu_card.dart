import 'package:flutter/widgets.dart';

import 'flux_theme.dart';

/// 文字类上下文预览。来源的标记和标题保持在同一行，正文按可用高度截断。
/// 由上下文菜单统一裁切、投影和处理点击。
class FluxContextMenuCard extends StatelessWidget {
  const FluxContextMenuCard({
    super.key,
    required this.title,
    required this.detail,
    this.leading,
  });

  final String title;
  final String detail;
  final Widget? leading;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return ColoredBox(
      color: theme.colors.surface,
      child: Padding(
        padding: const EdgeInsets.all(FluxSpacing.medium),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 12)],
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.text.rowTitle.copyWith(
                        color: theme.colors.foreground,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (detail.isNotEmpty)
                    Flexible(
                      child: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          detail,
                          maxLines: 3,
                          overflow: TextOverflow.ellipsis,
                          style: theme.text.body.copyWith(
                            color: theme.colors.secondary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
