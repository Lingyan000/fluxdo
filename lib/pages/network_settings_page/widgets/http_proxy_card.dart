import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../../l10n/s.dart';
import '../../../services/network/doh/network_settings_service.dart';
import '../../../services/network/proxy/proxy_settings_service.dart';
import '../../../services/network/proxy/shadowsocks_uri_parser.dart';
import '../../../services/network/vpn_auto_toggle_service.dart';
import '../../../services/toast_service.dart';
import '../../../utils/dialog_utils.dart';
import '../../../widgets/settings/settings_tiles.dart';
import 'network_setting_rows.dart';

class HttpProxyCard extends StatelessWidget {
  const HttpProxyCard({super.key});

  static const settingId = 'httpProxy';

  @override
  Widget build(BuildContext context) {
    final proxy = ProxySettingsService.instance;
    final network = NetworkSettingsService.instance;
    final vpn = VpnAutoToggleService.instance;
    final theme = FluxTheme.of(context);
    final l = context.l10n;
    return ListenableBuilder(
      listenable: Listenable.merge([
        proxy.notifier,
        proxy.isTesting,
        proxy.testResultNotifier,
        network.notifier,
        network.isApplying,
        vpn.enabledNotifier,
        vpn.vpnActiveNotifier,
        vpn.suppressionNotifier,
      ]),
      builder: (context, _) {
        final settings = proxy.current;
        final testing = proxy.isTesting.value;
        final result = proxy.testResultNotifier.value;
        final managed = vpn.enabled && vpn.vpnActive;
        final applying = network.isApplying.value || network.pendingStart;
        return NetworkSettingRows(
          children: [
            SettingsSwitchTile(
              title: l.networkStatus_proxyApp,
              status: managed
                  ? SettingsNote(
                      vpn.isProxySuppressed
                          ? l.httpProxy_suppressedByVpn
                          : l.vpnToggle_lockedHint,
                    )
                  : null,
              value: managed ? vpn.isProxySuppressed : settings.enabled,
              onChanged: applying
                  ? null
                  : (value) => _setEnabled(context, value),
            ),
            if (settings.hasServer || settings.enabled) ...[
              SettingsActionTile(
                title: l.httpProxy_server,
                status: SettingsNote(
                  settings.hasServer
                      ? _buildProxySummary(settings)
                      : l.common_notConfigured,
                ),
                trailing: AppIcon(AppIcons.compose, size: 20),
                enabled: !applying && !testing,
                onTap: () async {
                  if (await _showProxyConfigDialog(context, settings)) {
                    await _runProxyTest();
                  }
                },
              ),
              if (settings.hasServer)
                SettingsActionTile(
                  title: l.httpProxy_testAvailability,
                  status: testing
                      ? SettingsNote(
                          settings.isShadowsocks
                              ? l.httpProxy_testingSsConfig
                              : l.httpProxy_testingProxy,
                        )
                      : result == null
                      ? null
                      : SettingsNote(
                          '${_testMessage(result)} · ${_formatTime(result.testedAt)}',
                        ),
                  trailing: testing
                      ? const FluxSpinner(size: 18)
                      : AppIcon(
                          switch (result?.success) {
                            null => AppIcons.checklist,
                            true => AppIcons.checkCircle,
                            false => AppIcons.error,
                          },
                          color: result?.success == false
                              ? theme.colorScheme.error
                              : theme.colorScheme.primary,
                        ),
                  enabled: !applying && !testing,
                  onTap: _runProxyTest,
                ),
            ],
          ],
        );
      },
    );
  }

  Future<void> _setEnabled(BuildContext context, bool value) async {
    final proxy = ProxySettingsService.instance;
    final vpn = VpnAutoToggleService.instance;
    final configuring = value && !proxy.current.hasServer;
    if (configuring && !await _showProxyConfigDialog(context, proxy.current)) {
      return;
    }
    // 填写服务器期间 VPN 状态可能改变，保存后再判断是否只记录恢复意图。
    if (vpn.enabled && vpn.vpnActive) {
      await vpn.setProxySuppressed(value);
      if (!configuring) return;
    } else {
      await proxy.setEnabled(value);
    }
    if (!value || proxy.isTesting.value) return;
    final previous = proxy.testResultNotifier.value;
    if (previous == null ||
        !previous.success ||
        DateTime.now().difference(previous.testedAt) >
            const Duration(seconds: 30)) {
      await _runProxyTest();
    }
  }

  Future<void> _runProxyTest() async {
    final result = await ProxySettingsService.instance
        .testCurrentAvailability();
    if (result.success) {
      ToastService.showSuccess(_testMessage(result));
    } else {
      ToastService.showError(result.detail);
    }
  }

  Future<bool> _showProxyConfigDialog(
    BuildContext context,
    ProxySettings proxySettings,
  ) async {
    final proxyService = ProxySettingsService.instance;
    final hostController = TextEditingController(text: proxySettings.host);
    final portController = TextEditingController(
      text: proxySettings.port > 0 ? proxySettings.port.toString() : '',
    );
    final usernameController = TextEditingController(
      text: proxySettings.username ?? '',
    );
    final passwordController = TextEditingController(
      text: proxySettings.password ?? '',
    );

    var selectedProtocol = proxySettings.protocol;
    var requireAuth =
        !proxySettings.isShadowsocks &&
        ((proxySettings.username?.isNotEmpty ?? false) ||
            (proxySettings.password?.isNotEmpty ?? false));
    var selectedCipher = proxySettings.cipher.isNotEmpty
        ? proxySettings.cipher
        : ProxySettingsService.supportedShadowsocksCiphers[1];

    final result = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (dialogContext, setState) {
            final isShadowsocks =
                selectedProtocol == UpstreamProxyProtocol.shadowsocks;
            final isShadowsocks2022 =
                ProxySettingsService.isShadowsocks2022Cipher(selectedCipher);
            return FluxAlertDialog(
              title: Text(dialogContext.l10n.httpProxy_configTitle),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    FluxDropdownFormField<UpstreamProxyProtocol>(
                      initialValue: selectedProtocol,
                      label: dialogContext.l10n.httpProxy_protocol,
                      items: UpstreamProxyProtocol.values
                          .map(
                            (item) => FluxDropdownItem<UpstreamProxyProtocol>(
                              value: item,
                              label: item.displayName,
                            ),
                          )
                          .toList(),
                      onChanged: (value) {
                        if (value == null) {
                          return;
                        }
                        setState(() {
                          selectedProtocol = value;
                          if (selectedProtocol ==
                              UpstreamProxyProtocol.shadowsocks) {
                            requireAuth = false;
                            if (selectedCipher.isEmpty) {
                              selectedCipher = ProxySettingsService
                                  .supportedShadowsocksCiphers[1];
                            }
                          }
                        });
                      },
                    ),
                    if (isShadowsocks) ...[
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FluxButton(
                          variant: FluxButtonVariant.plain,
                          onPressed: () async {
                            final imported = await _showImportShadowsocksDialog(
                              dialogContext,
                            );
                            if (imported == null) {
                              return;
                            }
                            setState(() {
                              hostController.text = imported.host;
                              portController.text = imported.port.toString();
                              passwordController.text = imported.password;
                              selectedCipher = imported.cipher;
                            });
                            ToastService.showSuccess(
                              imported.remarks?.isNotEmpty == true
                                  ? S.current.httpProxy_importedNode(
                                      imported.remarks!,
                                    )
                                  : S.current.httpProxy_ssImportSuccess,
                            );
                          },
                          icon: AppIcon(AppIcons.download),
                          child: Text(S.current.httpProxy_importSsLink),
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    FluxTextField(
                      controller: hostController,
                      decoration: FluxInputDecoration(
                        labelText: dialogContext.l10n.httpProxy_serverAddress,
                        hintText:
                            dialogContext.l10n.httpProxy_serverAddressHint,
                      ),
                      keyboardType: TextInputType.url,
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: 12),
                    FluxTextField(
                      controller: portController,
                      decoration: FluxInputDecoration(
                        labelText: dialogContext.l10n.httpProxy_port,
                        hintText: dialogContext.l10n.httpProxy_portHint,
                      ),
                      keyboardType: TextInputType.number,
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: 12),
                    if (isShadowsocks) ...[
                      FluxDropdownFormField<String>(
                        initialValue: selectedCipher,
                        label: dialogContext.l10n.httpProxy_cipher,
                        items: ProxySettingsService.supportedShadowsocksCiphers
                            .map(
                              (item) => FluxDropdownItem<String>(
                                value: item,
                                label: item,
                              ),
                            )
                            .toList(),
                        onChanged: (value) {
                          if (value == null) {
                            return;
                          }
                          setState(() {
                            selectedCipher = value;
                          });
                        },
                      ),
                      const SizedBox(height: 12),
                      FluxTextField(
                        controller: passwordController,
                        decoration: FluxInputDecoration(
                          labelText: isShadowsocks2022
                              ? dialogContext.l10n.httpProxy_keyBase64Psk
                              : dialogContext.l10n.httpProxy_password,
                          hintText: isShadowsocks2022
                              ? dialogContext.l10n.httpProxy_base64PskHint
                              : null,
                        ),
                        obscureText: true,
                      ),
                    ] else ...[
                      FluxCheckboxRow(
                        value: requireAuth,
                        onChanged: (value) {
                          setState(() {
                            requireAuth = value;
                          });
                        },
                        title: Text(dialogContext.l10n.httpProxy_requireAuth),
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        controlPosition: FluxControlPosition.leading,
                      ),
                      if (requireAuth) ...[
                        const SizedBox(height: 8),
                        FluxTextField(
                          controller: usernameController,
                          decoration: FluxInputDecoration(
                            labelText:
                                dialogContext.l10n.httpProxy_usernameLabel,
                          ),
                          textInputAction: TextInputAction.next,
                        ),
                        const SizedBox(height: 12),
                        FluxTextField(
                          controller: passwordController,
                          decoration: FluxInputDecoration(
                            labelText: dialogContext.l10n.httpProxy_password,
                          ),
                          obscureText: true,
                        ),
                      ],
                    ],
                  ],
                ),
              ),
              actions: [
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () => Navigator.pop(dialogContext, false),
                  child: Text(dialogContext.l10n.common_cancel),
                ),
                FluxButton(
                  onPressed: () {
                    final host = hostController.text.trim();
                    final portText = portController.text.trim();
                    if (host.isEmpty || portText.isEmpty) {
                      ToastService.showInfo(
                        S.current.httpProxy_fillServerAndPort,
                      );
                      return;
                    }
                    final port = int.tryParse(portText);
                    if (port == null || port <= 0 || port > 65535) {
                      ToastService.showError(S.current.httpProxy_portInvalid);
                      return;
                    }
                    if (isShadowsocks) {
                      final normalizedCipher =
                          ProxySettingsService.normalizeShadowsocksCipher(
                            selectedCipher,
                          );
                      if (normalizedCipher.isEmpty) {
                        ToastService.showError(
                          S.current.httpProxy_selectSsCipher,
                        );
                        return;
                      }
                      final secretError =
                          ProxySettingsService.validateShadowsocksSecret(
                            cipher: normalizedCipher,
                            secret: passwordController.text.trim(),
                          );
                      if (secretError != null) {
                        ToastService.showError(secretError);
                        return;
                      }
                    }
                    Navigator.pop(dialogContext, true);
                  },
                  child: Text(dialogContext.l10n.common_save),
                ),
              ],
            );
          },
        );
      },
    );

    if (result == true) {
      final isShadowsocks =
          selectedProtocol == UpstreamProxyProtocol.shadowsocks;
      await proxyService.setServer(
        protocol: selectedProtocol,
        host: hostController.text.trim(),
        port: int.tryParse(portController.text.trim()) ?? 0,
        username: isShadowsocks
            ? null
            : (requireAuth ? usernameController.text.trim() : null),
        password: isShadowsocks
            ? passwordController.text.trim()
            : (requireAuth ? passwordController.text.trim() : null),
        cipher: isShadowsocks ? selectedCipher : null,
      );
    }

    hostController.dispose();
    portController.dispose();
    usernameController.dispose();
    passwordController.dispose();
    return result == true;
  }

  Future<ShadowsocksUriConfig?> _showImportShadowsocksDialog(
    BuildContext context,
  ) async {
    final linkController = TextEditingController();
    final value = await showAppDialog<String>(
      context: context,
      builder: (dialogContext) {
        return FluxAlertDialog(
          scrollable: true,
          title: Text(dialogContext.l10n.httpProxy_importSsLink),
          content: FluxTextField(
            controller: linkController,
            decoration: FluxInputDecoration(
              labelText: dialogContext.l10n.httpProxy_ssLink,
              hintText: 'ss://...',
            ),
            minLines: 2,
            maxLines: 4,
          ),
          actions: [
            FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(dialogContext.l10n.common_cancel),
            ),
            FluxButton(
              onPressed: () =>
                  Navigator.pop(dialogContext, linkController.text.trim()),
              child: Text(dialogContext.l10n.common_import),
            ),
          ],
        );
      },
    );
    linkController.dispose();

    if (value == null || value.isEmpty) {
      return null;
    }

    try {
      return ShadowsocksUriParser.parse(value);
    } on FormatException catch (error) {
      ToastService.showError(error.message.toString());
      return null;
    } catch (error) {
      ToastService.showError(error.toString());
      return null;
    }
  }

  String _buildProxySummary(ProxySettings settings) {
    if (settings.isShadowsocks) {
      final cipher = settings.cipher.trim().isEmpty
          ? S.current.httpProxy_cipherNotSet
          : settings.cipher;
      return '${settings.protocol.displayName} · ${settings.host}:${settings.port} · $cipher';
    }
    return '${settings.protocol.displayName} · ${settings.host}:${settings.port}';
  }

  String _testMessage(ProxyTestResult result) {
    final latency = result.latency;
    return latency == null
        ? result.detail
        : '${result.detail} · ${latency.inMilliseconds}ms';
  }

  String _formatTime(DateTime time) {
    final hour = time.hour.toString().padLeft(2, '0');
    final minute = time.minute.toString().padLeft(2, '0');
    final second = time.second.toString().padLeft(2, '0');
    return '$hour:$minute:$second';
  }
}
