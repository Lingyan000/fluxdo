import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../settings/settings_model.dart';
import '../../../widgets/settings/settings_group_page.dart';

/// 同组的解释集中在一处，列表行只保留可操作的值和即时状态。
SettingsHelpData networkHelp(List<(String, String)> entries) => (
  summary: null,
  items: [
    for (final (title, body) in entries)
      (icon: null, title: title, body: body, note: null),
  ],
);

/// 关联设置共享一处搜索定位。列表已经提供外框，内部只分隔展开的子项。
class NetworkSettingRows extends StatelessWidget {
  const NetworkSettingRows({super.key, required this.children});

  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final group = FluxListGroup(children: children);
    if (SettingsGroupPage.maybeOf(context) == null) return group;
    return FluxListGroupStyleScope(
      style: FluxListGroupStyle.of(context).copyWith(mode: FluxListMode.flat),
      child: group,
    );
  }
}
