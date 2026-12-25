import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';

/// 分组标题只标识内容，右侧操作保留自己的交互色。
class SettingsSectionHeader extends StatelessWidget {
  const SettingsSectionHeader({
    super.key,
    required this.title,
    required this.icon,
    this.trailing,
    this.fontWeight = FontWeight.w500,
  });

  final String title;
  final AppIconSpec icon;
  final Widget? trailing;
  final FontWeight fontWeight;

  @override
  Widget build(BuildContext context) {
    final colors = FluxThemeBridge.of(context).colors;
    return Row(
      children: [
        AppIcon(icon, size: 18, color: colors.secondary),
        const SizedBox(width: 8),
        Expanded(
          child: Semantics(
            header: true,
            child: Text(
              title,
              style: Theme.of(context).textTheme.titleSmall
                  ?.copyWith(fontWeight: fontWeight, color: colors.foreground),
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }
}
