import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/s.dart';
import '../../../services/cf_challenge_service.dart';
import '../../../services/network/cf_channel_trace_probe.dart';
import '../../../services/network/doh/network_settings_service.dart';
import '../../../services/network/webview/webview_adapter_settings_service.dart';
import '../../../services/toast_service.dart';
import '../../../settings/settings_model.dart';
import '../../../settings/settings_renderer.dart';
import '../../../widgets/settings/settings_tiles.dart';

/// 强制尝试 HTTP/3 与 WebView 主站共用出口互斥。
class ProtocolAdvancedCard extends StatelessWidget {
  const ProtocolAdvancedCard({super.key});

  @override
  Widget build(BuildContext context) {
    final service = NetworkSettingsService.instance;
    final l10n = context.l10n;
    return ValueListenableBuilder(
      valueListenable: service.notifier,
      builder: (context, settings, _) => SettingsSwitchTile(
        settingId: 'forceHttp3',
        title: l10n.networkCore_forceHttp3Title,
        description: l10n.networkCore_forceHttp3Desc,
        compactDescription: l10n.networkSettings_protocolHint,
        value: settings.allowUncalibratedHttp3,
        onChanged: (value) async {
          final hadSiteTunnel = service.current.webViewSiteTunnelEnabled;
          await service.setAllowUncalibratedHttp3(value);
          if (!value) return;
          CfChannelTraceProbe.instance.clearProtocolMismatch();
          CfChallengeService().resetCooldown();
          final webview = WebViewAdapterSettingsService.instance;
          if (webview.sessionFallbackEnabled) {
            webview.disableSessionFallback();
          }
          if (hadSiteTunnel) {
            ToastService.showInfo(
              l10n.networkCore_forceHttp3MutualExclusiveTip,
            );
          }
        },
      ),
    );
  }
}

/// 全局 IP 协议偏好在系统 DNS 和 DoH 模式下均可调整。
class IpPreferenceCard extends StatelessWidget {
  const IpPreferenceCard({super.key});

  @override
  Widget build(BuildContext context) {
    final service = NetworkSettingsService.instance;
    final l10n = context.l10n;
    return ValueListenableBuilder(
      valueListenable: service.notifier,
      builder: (context, settings, _) => SettingsRenderer(
        model: ChoiceModel<IpPreference>(
          id: 'ipPreference',
          icon: AppIcons.network,
          title: l10n.networkSettings_ipProtocol,
          subtitle: switch (settings.ipPreference) {
            IpPreference.auto => l10n.networkSettings_ipAutoDesc,
            IpPreference.preferIpv4 => l10n.networkSettings_ipV4Desc,
            IpPreference.preferIpv6 => l10n.networkSettings_ipV6Desc,
          },
          options: {
            IpPreference.auto: l10n.networkSettings_ipAuto,
            IpPreference.preferIpv4: l10n.networkSettings_ipV4,
            IpPreference.preferIpv6: l10n.networkSettings_ipV6,
          },
          getValue: (_) => settings.ipPreference,
          onChanged: (_, value) => service.setIpPreference(value),
        ),
      ),
    );
  }
}
