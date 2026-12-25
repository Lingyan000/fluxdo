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
import '../../../widgets/settings/settings_presentation.dart';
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

/// 主站共用出口与拓扑图中的开关共用同一套互斥与异常恢复逻辑。
class WebViewSiteTunnelTile extends StatelessWidget {
  const WebViewSiteTunnelTile({super.key});

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return ValueListenableBuilder(
      valueListenable: NetworkSettingsService.instance.notifier,
      builder: (context, settings, _) => SettingsSwitchTile(
        title: l.webviewAdapter_siteTunnelTitle,
        description: l.webviewAdapter_siteTunnelDesc,
        value: settings.webViewSiteTunnelEnabled,
        onChanged: _setSiteTunnel,
      ),
    );
  }
}

/// 构造 WebView 通道与兼容模式开关列表，供主设置页与拓扑节点弹窗共用。
List<Widget> _channelSwitches(
  BuildContext context, {
  required WebViewAdapterSettingsService webview,
  required bool includeSiteTunnel,
}) {
  final l10n = context.l10n;
  final enabled = webview.enabled;
  final autoFallback = webview.autoFallbackEnabled;
  final siteTunnel =
      NetworkSettingsService.instance.current.webViewSiteTunnelEnabled;
  final supportsSiteTunnel = NetworkSettingsService.supportsWebViewSiteTunnel;
  final mutedColor = Theme.of(context).colorScheme.onSurfaceVariant;

  return [
    if (includeSiteTunnel && supportsSiteTunnel)
      M3eSwitchListTile(
        secondary: AppIcon(
          AppIcons.swap,
          color: siteTunnel ? context.emphasis.selected : mutedColor,
        ),
        title: Text(l10n.webviewAdapter_siteTunnelTitle),
        subtitle: Text(l10n.webviewAdapter_siteTunnelDesc),
        value: siteTunnel,
        onChanged: _setSiteTunnel,
      ),
    M3eSwitchListTile(
      secondary: AppIcon(
        AppIcons.network,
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
      secondary: AppIcon(
        AppIcons.routeSplit,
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

/// 从拓扑进入时展示完整通道；高级设置中只需配置兼容策略。
Future<void> showWebViewChannelSettings(
  BuildContext context, {
  bool includeSiteTunnel = true,
}) {
  final webview = WebViewAdapterSettingsService.instance;
  return SettingsPresentation.showPanel<void>(
    context: context,
    title: context.l10n.webviewAdapter_title,
    builder: (context) => SingleChildScrollView(
      child: ListenableBuilder(
        listenable: Listenable.merge([
          webview.notifier,
          webview.autoFallbackNotifier,
          NetworkSettingsService.instance.notifier,
        ]),
        builder: (context, _) => SegmentedCardGroup(
          children: _channelSwitches(
            context,
            webview: webview,
            includeSiteTunnel: includeSiteTunnel,
          ),
        ),
      ),
    ),
  );
}

/// 支持主站共用出口的平台将独立的兼容策略放到高级设置中。
class WebViewCompatibilityTile extends StatelessWidget {
  const WebViewCompatibilityTile({super.key});

  @override
  Widget build(BuildContext context) {
    final webview = WebViewAdapterSettingsService.instance;
    final l = context.l10n;
    return ValueListenableBuilder(
      // 本次会话的临时回退由状态卡提示，设置行展示用户保存的选择。
      valueListenable: webview.notifier,
      builder: (context, enabled, _) => SettingsActionTile(
        title: l.webviewAdapter_title,
        description: enabled
            ? l.webviewAdapter_enabledDesc
            : l.webviewAdapter_disabledDesc,
        value: enabled ? l.networkSettings_enabled : l.networkMap_bypassed,
        onTap: () =>
            showWebViewChannelSettings(context, includeSiteTunnel: false),
      ),
    );
  }
}
