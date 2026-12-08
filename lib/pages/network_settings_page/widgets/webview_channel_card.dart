import 'dart:io';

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
import 'doh_settings_card.dart';

/// 构造 WebView 通道与兼容模式开关列表，供主设置页与拓扑节点弹窗共用。
List<Widget> buildWebViewChannelSwitchTiles(
  BuildContext context, {
  required WebViewAdapterSettingsService webview,
}) {
  final l10n = context.l10n;
  final enabled = webview.enabled;
  final autoFallback = webview.autoFallbackEnabled;
  final siteTunnel =
      NetworkSettingsService.instance.current.webViewSiteTunnelEnabled;
  final supportsSiteTunnel = NetworkSettingsService.supportsWebViewSiteTunnel;
  final mutedColor = Theme.of(context).colorScheme.onSurfaceVariant;

  return [
    if (supportsSiteTunnel)
      M3eSwitchListTile(
        secondary: Icon(
          Symbols.sync_alt_rounded,
          color: siteTunnel ? context.emphasis.selected : mutedColor,
        ),
        title: Text(l10n.webviewAdapter_siteTunnelTitle),
        subtitle: Text(l10n.webviewAdapter_siteTunnelDesc),
        value: siteTunnel,
        onChanged: (value) async {
          final settings = NetworkSettingsService.instance;
          final hadForceH3 = settings.current.allowUncalibratedHttp3;
          final ok = await settings.setWebViewSiteTunnelEnabled(value);
          if (value && !ok) {
            ToastService.showError(
              S.current.webviewAdapter_siteTunnelUnsupported,
            );
            return;
          }
          if (value) {
            CfChannelTraceProbe.instance.clearProtocolMismatch();
            CfChannelTraceProbe.instance.clearExitIpMismatch();
            CfChallengeService().resetCooldown();
            CfChallengeService().resetRapidRechallengeState();
            if (hadForceH3) {
              ToastService.showInfo(
                S.current.webviewAdapter_siteTunnelMutualExclusiveTip,
              );
            }
          }
        },
      ),
    M3eSwitchListTile(
      secondary: Icon(
        Symbols.language_rounded,
        fill: enabled ? 1 : 0,
        color: enabled ? context.emphasis.selected : mutedColor,
      ),
      title: Text(l10n.webviewAdapter_title),
      subtitle: Text(
        enabled
            ? l10n.webviewAdapter_enabledDesc
            : l10n.webviewAdapter_disabledDesc,
      ),
      value: enabled,
      onChanged: (value) async {
        // Windows 下 DoH 开着时 WebView 经核心 MITM，需要先装好受信任 CA
        if (value &&
            Platform.isWindows &&
            NetworkSettingsService.instance.current.dohEnabled &&
            !await ensureWindowsCertTrusted(context)) {
          return;
        }
        await webview.setEnabled(value);
        if (value) {
          CfChannelTraceProbe.instance.clearExitIpMismatch();
        }
      },
    ),
    M3eSwitchListTile(
      secondary: Icon(
        Symbols.call_split_rounded,
        color: autoFallback ? context.emphasis.selected : mutedColor,
      ),
      title: Text(l10n.webviewAdapter_autoFallbackTitle),
      subtitle: Text(l10n.webviewAdapter_autoFallbackDesc),
      value: autoFallback,
      onChanged: (value) async {
        if (value &&
            Platform.isWindows &&
            NetworkSettingsService.instance.current.dohEnabled &&
            !await ensureWindowsCertTrusted(context)) {
          return;
        }
        await webview.setAutoFallbackEnabled(value);
      },
    ),
  ];
}

/// 拓扑节点弹窗内的开关容器。
class WebViewChannelSwitches extends StatelessWidget {
  const WebViewChannelSwitches({super.key, required this.webview});

  final WebViewAdapterSettingsService webview;

  @override
  Widget build(BuildContext context) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: buildWebViewChannelSwitchTiles(context, webview: webview),
    );
  }
}

/// 设置页内嵌的 WebView 通道与兼容模式卡片（即拨即生效）。
class WebViewChannelCard extends StatelessWidget {
  const WebViewChannelCard({super.key});

  @override
  Widget build(BuildContext context) {
    final webview = WebViewAdapterSettingsService.instance;
    return AnimatedBuilder(
      animation: Listenable.merge([
        webview.notifier,
        webview.autoFallbackNotifier,
        NetworkSettingsService.instance.notifier,
      ]),
      builder: (context, _) {
        return SegmentedCardGroup(
          children: buildWebViewChannelSwitchTiles(context, webview: webview),
        );
      },
    );
  }
}
