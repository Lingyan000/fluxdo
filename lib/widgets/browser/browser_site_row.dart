import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../services/browser_navigation.dart';
import 'browser_page_preview.dart';

/// 浏览器面板本身已是容器底色。只为分段样式补上与面板有层次的行底色。
Color? browserGroupColor(BuildContext context) =>
    FluxListGroupStyle.of(context).mode == FluxListMode.segmented
    ? FluxTheme.of(context).colorScheme.surface
    : null;

/// 浏览器站点行共用相同的图标、标题和辅助信息布局。
class BrowserSiteRow extends StatelessWidget {
  const BrowserSiteRow({
    super.key,
    required this.url,
    required this.title,
    this.detail,
    this.annotation,
    this.leading,
    this.trailing,
    this.selected = false,
    this.onTap,
    this.onLongPress,
  });

  final String url;
  final String title;
  final String? detail;
  final String? annotation;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final host = browserDisplayHost(url);
    final label = title.isEmpty ? (host.isEmpty ? url : host) : title;
    final secondary = detail ?? host;
    final showDetail = secondary.isNotEmpty && secondary != label;
    return FluxListRow(
      gap: 12,
      contentPadding: const EdgeInsetsDirectional.fromSTEB(16, 0, 12, 0),
      selected: selected,
      selectedFill: theme.colorScheme.secondaryContainer,
      leading:
          leading ??
          BrowserSiteMark(
            url: url,
            small: true,
            dimension: theme.density == FluxDensity.compact ? 32 : 36,
          ),
      title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      subtitle: annotation == null
          ? (showDetail ? _detail(secondary) : null)
          : LayoutBuilder(
              builder: (context, bounds) => Row(
                children: [
                  if (showDetail) ...[
                    Flexible(child: _detail(secondary)),
                    const SizedBox(width: 8),
                  ],
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxWidth: bounds.maxWidth * (showDetail ? .48 : 1),
                    ),
                    child: Text(
                      annotation!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
      trailing: trailing ?? (onTap == null ? null : const FluxListChevron()),
      onTap: onTap,
      onLongPress: onLongPress,
    );
  }

  Widget _detail(String value) => Text(
    value,
    textDirection: TextDirection.ltr,
    maxLines: 1,
    overflow: TextOverflow.ellipsis,
  );
}
