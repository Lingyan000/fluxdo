import 'dart:io';

import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../../l10n/s.dart';
import '../../cf_challenge_service.dart';
import '../../toast_service.dart';
import '../cf_channel_trace_probe.dart';
import '../doh/network_settings_service.dart';
import '../doh_proxy/windows_cert_trust_service.dart';
import 'webview_adapter_settings_service.dart';

/// 测试钩子：覆盖 Windows DoH 场景下的证书信任校验逻辑。
@visibleForTesting
Future<bool> Function(BuildContext? context)?
ensureWindowsCertTrustedForTesting;

/// 共享的在途 Windows 证书检查：并发请求共用同一次校验与安装确认弹窗。
Future<bool>? _activeWindowsCertCheck;

/// Windows：确保本地网关 MITM CA 已进入用户根信任库。
///
/// 未安装时弹对话框引导安装（certutil 用户级，系统弹框二次确认）。
/// 返回 false 表示仍未信任，调用方应放弃开启依赖网关的功能。
Future<bool> ensureWindowsCertTrustedForCompat(BuildContext? context) {
  final active = _activeWindowsCertCheck;
  if (active != null) return active;

  late final Future<bool> future;
  future = _ensureWindowsCertTrustedForCompatInternal(context).whenComplete(() {
    if (identical(_activeWindowsCertCheck, future)) {
      _activeWindowsCertCheck = null;
    }
  });
  _activeWindowsCertCheck = future;
  return future;
}

Future<bool> _ensureWindowsCertTrustedForCompatInternal(
  BuildContext? context,
) async {
  final testHook = ensureWindowsCertTrustedForTesting;
  if (testHook != null) return testHook(context);
  if (!Platform.isWindows) return true;
  final trustService = WindowsCertTrustService.instance;
  if (await trustService.isInstalled()) return true;
  final effectiveContext =
      (context != null && context.mounted)
          ? context
          : CfChallengeService().activeUiContext;
  if (effectiveContext == null || !effectiveContext.mounted) {
    ToastService.show(S.current.dohSettings_certRequired);
    return false;
  }

  final l10n = effectiveContext.l10n;
  final shouldInstall = await showInteractionDialog<bool>(
    context: effectiveContext,
    useRootNavigator: true,
    builder: (dialogContext) => FluxAlertDialog(
      title: Text(l10n.dohSettings_certDialogTitle),
      content: Text(l10n.dohSettings_certDialogDesc),
      actions: [
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => Navigator.of(dialogContext).pop(false),
          child: Text(l10n.common_cancel),
        ),
        FluxButton(
          onPressed: () => Navigator.of(dialogContext).pop(true),
          child: Text(l10n.dohSettings_certInstall),
        ),
      ],
    ),
  );
  if (shouldInstall != true) return false;

  final installed = await trustService.install();
  if (!installed) {
    ToastService.show(S.current.dohSettings_certRequired);
  }
  return installed;
}

/// 检查当前环境下开启会话级 WebView 兼容模式所需的前置条件。
///
/// Windows 开启 DoH 时先确认本地网关证书受信任，避免缺证书时停用 MITM 却误报成功。
Future<bool> canActivateSessionCompatWithCertCheck({
  BuildContext? context,
}) async {
  if (!NetworkSettingsService.instance.current.dohEnabled) return true;
  return ensureWindowsCertTrustedForCompat(context);
}

/// 统一开启「验证与主站共用出口」（零 MITM 本地主站隧道），
/// 供协议不一致与出口 IP 分裂提醒以及网络设置页共用。
Future<bool> enableSiteTunnelFromNotice() async {
  final enabled = await NetworkSettingsService.instance
      .setWebViewSiteTunnelEnabled(true);
  if (!enabled) {
    ToastService.showError(S.current.webviewAdapter_siteTunnelUnsupported);
    return false;
  }
  CfChannelTraceProbe.instance
    ..clearProtocolMismatch()
    ..clearExitIpMismatch();
  CfChallengeService()
    ..resetCooldown()
    ..resetRapidRechallengeState();
  final webview = WebViewAdapterSettingsService.instance;
  if (webview.sessionFallbackEnabled) {
    webview.disableSessionFallback();
  }
  ToastService.showSuccess(S.current.cf_protocolMismatchEnabled);
  return true;
}

/// 统一开启会话级 WebView 兼容模式（供拦截器出口提示条与网络设置页共用）。
///
/// Windows 开启 DoH 时先确认本地网关证书受信任，避免缺证书时停用 MITM 却误报成功。
Future<bool> enableSessionCompatFromExitIpNotice({
  BuildContext? context,
}) async {
  if (!await canActivateSessionCompatWithCertCheck(context: context)) {
    return false;
  }
  WebViewAdapterSettingsService.instance.enableSessionFallback();
  CfChannelTraceProbe.instance.clearExitIpMismatch();
  CfChallengeService()
    ..resetCooldown()
    ..resetRapidRechallengeState();
  ToastService.showSuccess(S.current.cf_sessionCompatEnabled);
  return true;
}
