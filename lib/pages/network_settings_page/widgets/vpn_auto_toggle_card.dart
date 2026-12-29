import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import '../../../services/network/vpn_auto_toggle_service.dart';
import '../../../settings/settings_model.dart';
import '../../../settings/settings_renderer.dart';
import '../../../widgets/settings/settings_tiles.dart';
import 'network_setting_rows.dart';

/// VPN 自动切换设置卡片
class VpnAutoToggleCard extends StatelessWidget {
  const VpnAutoToggleCard({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final service = VpnAutoToggleService.instance;

    return AnimatedBuilder(
      animation: Listenable.merge([
        service.enabledNotifier,
        service.vpnActiveNotifier,
        service.suppressionNotifier,
        service.detectionModeNotifier,
      ]),
      builder: (context, _) {
        final enabled = service.enabled;
        final suppressed = [
          if (enabled && service.isDohSuppressed) 'DoH',
          if (enabled && service.isProxySuppressed) l.vpnToggle_upstreamProxy,
        ];
        return NetworkSettingRows(
          children: [
            SettingsSwitchTile(
              settingId: 'vpnAutoToggle',
              title: l.networkSettings_vpnHint,
              status: enabled
                  ? SettingsNote(
                      [
                        service.vpnActive
                            ? l.vpnToggle_connected
                            : l.vpnToggle_disconnected,
                        if (suppressed.isNotEmpty)
                          l.networkSettings_vpnPaused(
                            suppressed.join(l.vpnToggle_and),
                          ),
                      ].join(' · '),
                    )
                  : null,
              value: enabled,
              onChanged: service.setEnabled,
            ),
            if (enabled)
              SettingsRenderer(
                model: ChoiceModel<VpnDetectionMode>(
                  id: 'vpnDetectionMode',
                  icon: AppIcons.privacy,
                  title: l.vpnToggle_detectionMode,
                  options: {
                    for (final mode in VpnDetectionMode.values)
                      mode: _detectionLabel(context, mode),
                  },
                  optionHelp: {
                    for (final mode in VpnDetectionMode.values)
                      mode: _detectionDescription(context, mode),
                  },
                  getValue: (_) => service.detectionMode,
                  onChanged: (_, value) => service.setDetectionMode(value),
                ),
              ),
          ],
        );
      },
    );
  }

  String _detectionLabel(BuildContext context, VpnDetectionMode mode) {
    return switch (mode) {
      VpnDetectionMode.automatic => context.l10n.vpnToggle_detectionAutomatic,
      VpnDetectionMode.forceActive =>
        context.l10n.vpnToggle_detectionForceActive,
      VpnDetectionMode.forceInactive =>
        context.l10n.vpnToggle_detectionForceInactive,
    };
  }

  String _detectionDescription(BuildContext context, VpnDetectionMode mode) {
    return switch (mode) {
      VpnDetectionMode.automatic =>
        context.l10n.vpnToggle_detectionAutomaticDesc,
      VpnDetectionMode.forceActive =>
        context.l10n.vpnToggle_detectionForceActiveDesc,
      VpnDetectionMode.forceInactive =>
        context.l10n.vpnToggle_detectionForceInactiveDesc,
    };
  }
}
