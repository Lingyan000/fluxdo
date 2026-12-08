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
