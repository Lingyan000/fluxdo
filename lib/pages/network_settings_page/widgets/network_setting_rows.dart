import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../widgets/settings/settings_list_style.dart';

/// 关联设置共享一处搜索定位。列表已经提供外框，内部只分隔展开的子项。
class NetworkSettingRows extends StatelessWidget {
  const NetworkSettingRows({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final group = SegmentedCardGroup(children: children);
    if (SettingsListScope.maybeOf(context) == null) return group;
    return SegmentedCardStyleScope(
      style: SegmentedCardStyle.of(context)
          .copyWith(mode: SegmentedCardMode.flat),
      child: group,
    );
  }
}
