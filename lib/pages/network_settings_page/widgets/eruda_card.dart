import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/s.dart';
import '../../../settings/settings_model.dart';
import '../../../widgets/settings/settings_section_header.dart';
import '../../../widgets/settings/settings_tiles.dart';

import '../../../services/eruda_settings_service.dart';

/// Eruda 设备内 DevTools 开关卡片（调试用）。
///
/// 开启后, 主站 WebView 页面右下角出现 ⚙ 悬浮按钮, 可打开
/// Console / Network / Elements / Sources 面板。默认关闭。
/// 见 [ErudaSettingsService]。
class ErudaCard extends StatelessWidget {
  const ErudaCard({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final service = ErudaSettingsService.instance;

    return ValueListenableBuilder<bool>(
      valueListenable: service.notifier,
      builder: (context, enabled, _) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            FluxListGroup(
              color: enabled
                  ? theme.colorScheme.primaryContainer.withValues(alpha: 0.3)
                  : null,
              children: [
                SettingsSwitchTile(
                  title: context.l10n.networkSettings_eruda,
                  description: context.l10n.networkSettings_erudaDesc,
                  descriptionMode: SettingsDescriptionMode.helpOnly,
                  value: enabled,
                  onChanged: (value) => service.setEnabled(value),
                ),
              ],
            ),
            if (enabled) ...[
              const SizedBox(height: 6),
              SettingsSectionNote(context.l10n.networkSettings_erudaReload),
            ],
          ],
        );
      },
    );
  }
}
