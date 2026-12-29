import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../../l10n/s.dart';
import '../../../services/network/doh/network_settings_service.dart';
import '../../../services/network/doh_proxy/cert_preference_service.dart';
import '../../../services/network/doh_proxy/per_device_cert_service.dart';
import '../../../services/network/doh_proxy/windows_cert_trust_service.dart';
import '../../../services/network/vpn_auto_toggle_service.dart';
import '../../../services/toast_service.dart';
import '../../../services/windows_webview_environment_service.dart';
import '../../../settings/settings_model.dart';
import '../../../theme/app_colors.dart';
import '../../../widgets/settings/settings_tiles.dart';
import '../doh_detail_settings_page.dart';
import 'ios_cert_install_dialog.dart';
import 'network_setting_rows.dart';

/// 只有开启加密解析后才展示证书和服务器选项。
class DohSettingsCard extends StatelessWidget {
  const DohSettingsCard({super.key});

  static const settingId = 'doh';

  @override
  Widget build(BuildContext context) {
    final service = NetworkSettingsService.instance;
    final vpn = VpnAutoToggleService.instance;
    final theme = FluxTheme.of(context);
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([
        service.notifier,
        service.isApplying,
        vpn.enabledNotifier,
        vpn.vpnActiveNotifier,
        vpn.suppressionNotifier,
        WindowsWebViewEnvironmentService.instance.proxyRestartRequiredNotifier,
      ]),
      builder: (context, _) {
        final settings = service.current;
        final isApplying = service.isApplying.value || service.pendingStart;
        final managed = vpn.enabled && vpn.vpnActive;
        return NetworkSettingRows(
          children: [
            SettingsSwitchTile(
              title: l.networkSettings_encryptedDns,
              status: managed
                  ? SettingsNote(
                      vpn.isDohSuppressed
                          ? l.dohSettings_suppressedByVpn
                          : l.vpnToggle_lockedHint,
                    )
                  : null,
              // VPN 接管期间只修改断开后是否恢复的意图。
              value: managed ? vpn.isDohSuppressed : settings.dohEnabled,
              onChanged: isApplying
                  ? null
                  : (value) async {
                      if (!managed &&
                          value &&
                          Platform.isWindows &&
                          !await ensureWindowsCertTrusted(context)) {
                        return;
                      }
                      // 等待证书安装时，VPN 可能已接管网络。
                      if (vpn.enabled && vpn.vpnActive) {
                        await vpn.setDohSuppressed(value);
                      } else {
                        await service.setDohEnabled(value);
                      }
                    },
            ),

            // Windows WebView2 的代理只能在 Environment 创建时确定。
            if (Platform.isWindows &&
                WindowsWebViewEnvironmentService.instance.proxyRestartRequired)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 10, 16, 12),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppIcon(
                      AppIcons.reset,
                      size: 18,
                      color: theme.colorScheme.tertiary,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        context.l10n.dohSettings_webViewRestartRequired,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),

            if (settings.dohEnabled) ...[
              // macOS 自动将设备证书写入钥匙串。
              if (!Platform.isMacOS) _CertGuide(isApplying: isApplying),

              SettingsActionTile(
                title: l.networkSettings_dnsTitle,
                value: isApplying
                    ? l.networkStatus_applying
                    : service.servers
                              .where((s) => s.url == settings.selectedServerUrl)
                              .firstOrNull
                              ?.name ??
                          Uri.tryParse(settings.selectedServerUrl)?.host,
                enabled: !isApplying,
                onTap: () => Navigator.of(context).push(
                  InteractionPageRoute(
                    builder: (_) => const DohDetailSettingsPage(),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// Windows: 确保网关 MITM 的 CA 已进入用户根信任库
///
/// 未安装时弹对话框引导安装(certutil 用户级,系统弹框二次确认)。
/// 返回 false 表示仍未信任,调用方应放弃开启依赖网关的功能。
Future<bool> ensureWindowsCertTrusted(BuildContext context) async {
  if (!Platform.isWindows) return true;
  final trustService = WindowsCertTrustService.instance;
  if (await trustService.isInstalled()) return true;
  if (!context.mounted) return false;

  final l10n = context.l10n;
  final shouldInstall = await showInteractionDialog<bool>(
    context: context,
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
  if (!installed && context.mounted) {
    ToastService.show(context.l10n.dohSettings_certRequired);
  }
  return installed;
}

/// iOS 和 Windows 需要安装设备证书，其他支持的平台提供独立证书开关。
class _CertGuide extends StatefulWidget {
  const _CertGuide({required this.isApplying});

  final bool isApplying;

  @override
  State<_CertGuide> createState() => _CertGuideState();
}

class _CertGuideState extends State<_CertGuide> {
  bool _installed = false;
  bool _loading = true;
  bool _perDeviceEnabled = false;

  @override
  void initState() {
    super.initState();
    _loadState();
  }

  Future<void> _loadState() async {
    if (Platform.isIOS) {
      _installed = await PerDeviceCertService.instance.isCertInstalled();
    } else if (Platform.isWindows) {
      _installed = await WindowsCertTrustService.instance.isInstalled();
    } else {
      _perDeviceEnabled = await CertPreferenceService.usePerDevice();
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _installCertificate() async {
    final installed = Platform.isIOS
        ? await showIosCertInstallDialog(context)
        : await WindowsCertTrustService.instance.install();
    if (installed == true && mounted) setState(() => _installed = true);
  }

  Future<void> _togglePerDevice(bool value) async {
    await CertPreferenceService.setUsePerDevice(value);
    if (mounted) setState(() => _perDeviceEnabled = value);

    // 重启代理以应用新证书
    await NetworkSettingsService.instance.restartProxy();
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) return const SizedBox.shrink();

    final theme = FluxTheme.of(context);
    final l10n = context.l10n;

    if (Platform.isIOS || Platform.isWindows) {
      return FluxListRow(
        leading: AppIcon(
          _installed ? AppIcons.verifiedUser : AppIcons.privacy,
          color: _installed ? context.appColors.green : theme.colorScheme.error,
        ),
        title: Text(
          _installed
              ? l10n.dohSettings_certInstalled
              : l10n.dohSettings_certRequired,
        ),
        subtitle: Text(
          _installed
              ? l10n.dohSettings_certReinstallHint
              : l10n.dohSettings_certInstallHint,
        ),
        trailing: FluxButton(
          variant: _installed
              ? FluxButtonVariant.outlined
              : FluxButtonVariant.filled,
          onPressed: widget.isApplying ? null : _installCertificate,
          child: Text(
            _installed
                ? l10n.dohSettings_certReinstall
                : l10n.dohSettings_certInstall,
          ),
        ),
      );
    }

    return SettingsSwitchTile(
      title: l10n.dohSettings_perDeviceCert,
      description: _perDeviceEnabled
          ? l10n.dohSettings_perDeviceCertEnabledDesc
          : l10n.dohSettings_perDeviceCertDisabledDesc,
      descriptionMode: SettingsDescriptionMode.helpOnly,
      value: _perDeviceEnabled,
      onChanged: widget.isApplying ? null : _togglePerDevice,
    );
  }
}
