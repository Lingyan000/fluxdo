import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../theme/app_colors.dart';
import '../../theme/color_contrast.dart';

/// 入口按用途分色。同一个图标在不同场景中不决定业务含义。
enum DirectoryRole {
  personal,
  connection,
  management;

  Color background(BuildContext context) {
    final color = switch (this) {
      personal => FluxTheme.of(context).colors.accent,
      connection => context.appColors.blue,
      management => context.appColors.blueGrey,
    };
    // 浅色强调色在深色主题中很常见，色块只调整明度，保证白色图形可辨。
    return ColorContrast.ensure(
      color,
      FluxSwatches.white,
      ColorContrast.graphic,
    );
  }
}

/// 设置和个人页的一级入口。内容、换行、热区与反馈由通用分段列表负责。
class DirectoryRow extends StatelessWidget {
  const DirectoryRow({
    super.key,
    required this.icon,
    required this.role,
    required this.title,
    required this.onTap,
    this.value,
    this.selected = false,
  });

  final AppIconSpec icon;
  final DirectoryRole role;
  final String title;
  final String? value;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colors;
    return FluxListRow(
      selected: selected,
      selectedFill: colors.tonal,
      selectedColor: colors.onTonal,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16),
      gap: 16,
      leading: DecoratedBox(
        decoration: ShapeDecoration(
          color: role.background(context),
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
        ),
        child: SizedBox.square(
          dimension: 28,
          child: Center(
            child: AppIcon(icon, size: 20, fill: 1, color: FluxSwatches.white),
          ),
        ),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w500)),
      value: value == null ? null : Text(value!),
      trailing: AppIcon(AppIcons.chevronRight, size: 18, color: colors.outline),
      onTap: onTap,
    );
  }
}
