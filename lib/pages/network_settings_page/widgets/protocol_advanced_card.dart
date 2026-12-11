import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/s.dart';
import '../../../services/cf_challenge_service.dart';
import '../../../services/network/cf_channel_trace_probe.dart';
import '../../../services/network/doh/network_settings_service.dart';
import '../../../services/network/webview/webview_adapter_settings_service.dart';
import '../../../services/toast_service.dart';

/// 传输协议高级设置卡片：强制尝试 HTTP/3（实验性），与 WebView 主站共用出口互斥。
class ProtocolAdvancedCard extends StatelessWidget {
  const ProtocolAdvancedCard({super.key});

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mutedColor = Theme.of(context).colorScheme.onSurfaceVariant;

    return AnimatedBuilder(
      animation: NetworkSettingsService.instance.notifier,
      builder: (context, _) {
        final settings = NetworkSettingsService.instance;
        final forceH3 = settings.current.allowUncalibratedHttp3;
        return SegmentedCardGroup(
          children: [
            M3eSwitchListTile(
              secondary: Icon(
                Symbols.bolt_rounded,
                color: forceH3 ? context.emphasis.selected : mutedColor,
              ),
              title: Text(l10n.networkCore_forceHttp3Title),
              subtitle: Text(l10n.networkCore_forceHttp3Desc),
              value: forceH3,
              onChanged: (value) async {
                final hadSiteTunnel = settings.current.webViewSiteTunnelEnabled;
                await settings.setAllowUncalibratedHttp3(value);
                if (value) {
                  CfChannelTraceProbe.instance.clearProtocolMismatch();
                  CfChallengeService().resetCooldown();
                  final webview = WebViewAdapterSettingsService.instance;
                  if (webview.sessionFallbackEnabled) {
                    webview.disableSessionFallback();
                  }
                  if (hadSiteTunnel) {
                    ToastService.showInfo(
                      S.current.networkCore_forceHttp3MutualExclusiveTip,
                    );
                  }
                }
              },
            ),
          ],
        );
      },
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
      builder: (context, settings, _) => SegmentedCardGroup(
        children: [
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              ListTile(
                leading: const Icon(Symbols.language_rounded),
                title: Text(l10n.networkSettings_ipProtocol),
                subtitle: Text(switch (settings.ipPreference) {
                  IpPreference.auto => l10n.networkSettings_ipAutoDesc,
                  IpPreference.preferIpv4 => l10n.networkSettings_ipV4Desc,
                  IpPreference.preferIpv6 => l10n.networkSettings_ipV6Desc,
                }),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                child: M3eButtonGroup<IpPreference>(
                  scrollable: true,
                  selected: settings.ipPreference,
                  onSelected: service.setIpPreference,
                  items: [
                    for (final value in IpPreference.values)
                      M3eButtonGroupItem(
                        value: value,
                        label: Text(switch (value) {
                          IpPreference.auto => l10n.networkSettings_ipAuto,
                          IpPreference.preferIpv4 => l10n.networkSettings_ipV4,
                          IpPreference.preferIpv6 => l10n.networkSettings_ipV6,
                        }),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
