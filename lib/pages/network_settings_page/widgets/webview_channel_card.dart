import 'dart:io';

import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import '../../../services/cf_challenge_service.dart';
import '../../../services/network/cf_channel_trace_probe.dart';
import '../../../services/network/doh/network_settings_service.dart';
import '../../../services/network/webview/webview_adapter_settings_service.dart';
import '../../../services/toast_service.dart';
import '../../../widgets/settings/settings_tiles.dart';
import 'doh_settings_card.dart';

Future<void> _setSiteTunnel(bool value) async {
  final settings = NetworkSettingsService.instance;
  final hadForceH3 = settings.current.allowUncalibratedHttp3;
  final ok = await settings.setWebViewSiteTunnelEnabled(value);
  if (value && !ok) {
    ToastService.showError(S.current.webviewAdapter_siteTunnelUnsupported);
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
}

/// 主站网页借用应用出口。保留用户的开关选择，并说明当前由谁处理连接。
class WebViewSiteTunnelTile extends StatelessWidget {
  const WebViewSiteTunnelTile({super.key});

  static const settingId = 'webviewChannel';

  @override
  Widget build(BuildContext context) {
    final settings = NetworkSettingsService.instance;
    final webview = WebViewAdapterSettingsService.instance;
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([
        settings.notifier,
        settings.isApplying,
        settings.coreService.statusNotifier,
        webview.effectiveNotifier,
      ]),
      builder: (context, _) {
        final enabled = settings.current.webViewSiteTunnelEnabled;
        final busy = settings.isApplying.value || settings.pendingStart;
        final status = !enabled || busy
            ? null
            : settings.webViewUsesCoreMitm
            ? l.webviewAdapter_siteTunnelManaged
            : webview.effectiveEnabled
            ? l.webviewAdapter_siteTunnelPaused
            : null;
        return SettingsSwitchTile(
          title: l.webviewAdapter_siteTunnelTitle,
          status: status == null ? null : SettingsNote(status),
          value: enabled,
          onChanged: busy ? null : _setSiteTunnel,
        );
      },
    );
  }
}

/// 手动启用和验证受阻时的自动切换分别保存。临时切换只在状态栏提示。
class WebViewCompatibilityTile extends StatelessWidget {
  const WebViewCompatibilityTile({super.key, this.automatic = false});

  static const settingId = 'webviewCompatibility';
  static const automaticId = 'webviewAutoFallback';

  final bool automatic;

  @override
  Widget build(BuildContext context) {
    final settings = NetworkSettingsService.instance;
    final webview = WebViewAdapterSettingsService.instance;
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([
        settings.notifier,
        settings.isApplying,
        automatic ? webview.autoFallbackNotifier : webview.notifier,
      ]),
      builder: (context, _) {
        final busy = settings.isApplying.value || settings.pendingStart;
        return SettingsSwitchTile(
          title: automatic
              ? l.webviewAdapter_autoFallbackTitle
              : l.webviewAdapter_title,
          value: automatic ? webview.autoFallbackEnabled : webview.enabled,
          onChanged: busy
              ? null
              : (value) async {
                  // Windows 开启加密 DNS 时，两种兼容策略都需要受信任的证书。
                  if (value &&
                      Platform.isWindows &&
                      settings.current.dohEnabled &&
                      !await ensureWindowsCertTrusted(context)) {
                    return;
                  }
                  if (automatic) {
                    await webview.setAutoFallbackEnabled(value);
                  } else {
                    await webview.setEnabled(value);
                    if (value) {
                      CfChannelTraceProbe.instance.clearExitIpMismatch();
                    }
                  }
                },
        );
      },
    );
  }
}
