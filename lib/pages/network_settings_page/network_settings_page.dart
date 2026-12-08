import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../settings/definitions/network_defs.dart';
import '../../widgets/settings/settings_group_page.dart';

/// 网络设置页面：复用统一 [SettingsGroupPage]，并在搜索命中拓扑内具体块
/// （如 `doh` / `httpProxy` / `webviewChannel` / `fingerprintPreset`）时自动高亮对应节点。
class NetworkSettingsPage extends StatelessWidget {
  final String? highlightId;

  const NetworkSettingsPage({super.key, this.highlightId});

  @override
  Widget build(BuildContext context) {
    final nodeId = networkTopologyNodeForSetting(highlightId);
    return SettingsGroupPage(
      title: context.l10n.networkSettings_title,
      groupsBuilder: (context) =>
          buildNetworkGroups(context, highlightNodeId: nodeId),
      highlightId: nodeId != null ? 'engine' : highlightId,
      maxContentWidth: 760,
    );
  }
}
