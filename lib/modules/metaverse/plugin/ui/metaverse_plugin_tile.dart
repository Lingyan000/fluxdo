import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../metaverse_plugin_icons.dart';
import 'metaverse_plugin_icon.dart';

/// 市场、安装选择和管理列表共用插件身份与简介的展示层级。
class MetaversePluginTile extends StatelessWidget {
  const MetaversePluginTile({
    super.key,
    required this.name,
    required this.metadata,
    required this.onTap,
    this.iconAsset,
    this.description,
    this.trailing,
    this.status,
  });

  final String name;
  final MetaversePluginIconAsset? iconAsset;
  final String metadata;
  final String? description;
  final Widget? trailing;
  final Widget? status;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return FluxListRow(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      titleAlignment: FluxRowAlignment.top,
      leading: Container(
        width: 44,
        height: 44,
        decoration: ShapeDecoration(
          color: PageBackgroundScope.contentColor(
            context,
            theme.colorScheme.surfaceContainerHighest,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: context.shapes.borderRadius(12),
          ),
        ),
        child: MetaversePluginIcon(
          asset: iconAsset,
          color: context.emphasis.accent,
        ),
      ),
      title: Text(name, style: theme.textTheme.titleMedium),
      subtitle: Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (description case final description? when description.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(
                  description,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            Text(
              metadata,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            if (status != null) Padding(padding: const EdgeInsets.only(top: 8), child: status),
          ],
        ),
      ),
      trailing: trailing,
      onTap: onTap,
    );
  }
}
