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
import '../../../widgets/settings/settings_connection_button.dart';
import '../../../widgets/settings/settings_presentation.dart';
import '../../../widgets/settings/settings_tiles.dart';
import 'network_setting_rows.dart';

class HttpProxyCard extends StatefulWidget {
  const HttpProxyCard({super.key});

  static const settingId = 'httpProxy';

  @override
  State<HttpProxyCard> createState() => _HttpProxyCardState();
}

enum _ProxyEditMode { enable, edit }

class _HttpProxyCardState extends State<HttpProxyCard>
    with AutomaticKeepAliveClientMixin {
  _ProxyEditMode? _editing;

  @override
  bool get wantKeepAlive => _editing != null;

  void _edit(_ProxyEditMode? mode) {
    setState(() => _editing = mode);
    updateKeepAlive();
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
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
              // 首次配置时开关仍反映实际状态，确认保存后才启用。
              value: managed ? vpn.isProxySuppressed : settings.enabled,
              onChanged: applying || testing || _editing != null
                  ? null
                  : (value) {
                      if (value && !settings.hasServer) {
                        _edit(_ProxyEditMode.enable);
                      } else {
                        _setEnabled(value);
                      }
                    },
            ),
            if (_editing != null)
              _ProxyEditor(
                initial: settings,
                busy: applying || testing,
                onCancel: () => _edit(null),
                onSave: _save,
              )
            else if (settings.hasServer || settings.enabled) ...[
              SettingsActionTile(
                title: l.httpProxy_server,
                status: SettingsNote(
                  settings.hasServer
                      ? _buildProxySummary(settings)
                      : l.common_notConfigured,
                ),
                trailing: AppIcon(AppIcons.compose, size: 20),
                enabled: !applying && !testing,
                onTap: () => _edit(_ProxyEditMode.edit),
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

  Future<bool> _save(ProxySettings draft) async {
    final enable = _editing == _ProxyEditMode.enable;
    final proxy = ProxySettingsService.instance;
    final version = proxy.version;
    await proxy.setServer(
      protocol: draft.protocol,
      host: draft.host,
      port: draft.port,
      username: draft.username,
      password: draft.password,
      cipher: draft.cipher,
    );
    // 服务尚未就绪时 setServer 不接收变更，不可继续启用或测试旧地址。
    if (proxy.version == version) return false;
    if (mounted) _edit(null);
    if (enable) {
      await _setEnabled(true, configuring: true);
    } else {
      await _runProxyTest();
    }
    return true;
  }

  Future<void> _setEnabled(bool value, {bool configuring = false}) async {
    final proxy = ProxySettingsService.instance;
    final vpn = VpnAutoToggleService.instance;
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
    final proxy = ProxySettingsService.instance;
    if (proxy.isTesting.value) return;
    final result = await proxy.testCurrentAvailability();
    if (result.success) {
      ToastService.showSuccess(_testMessage(result));
    } else {
      ToastService.showError(result.detail);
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

/// 在原有设置分组内编辑，所有输入都保存到本地草稿，确认后才写入代理服务。
class _ProxyEditor extends StatefulWidget {
  const _ProxyEditor({
    required this.initial,
    required this.busy,
    required this.onSave,
    required this.onCancel,
  });

  final ProxySettings initial;
  final bool busy;
  final Future<bool> Function(ProxySettings) onSave;
  final VoidCallback onCancel;

  @override
  State<_ProxyEditor> createState() => _ProxyEditorState();
}

class _ProxyEditorState extends State<_ProxyEditor> {
  final _form = GlobalKey<FormState>();
  late final hostController = TextEditingController(text: widget.initial.host);
  late final portController = TextEditingController(
    text: widget.initial.port > 0 ? widget.initial.port.toString() : '',
  );
  late final usernameController = TextEditingController(
    text: widget.initial.username,
  );
  late final passwordController = TextEditingController(
    text: widget.initial.password,
  );
  late var selectedProtocol = widget.initial.protocol;
  late var requireAuth =
      !widget.initial.isShadowsocks &&
      ((widget.initial.username?.isNotEmpty ?? false) ||
          (widget.initial.password?.isNotEmpty ?? false));
  late var selectedCipher = widget.initial.cipher.isNotEmpty
      ? widget.initial.cipher
      : ProxySettingsService.supportedShadowsocksCiphers[1];
  bool _saving = false;
  bool _saveFailed = false;

  bool get isShadowsocks =>
      selectedProtocol == UpstreamProxyProtocol.shadowsocks;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && Scrollable.maybeOf(context) != null) {
        SettingsPresentation.revealItem(context);
      }
    });
  }

  @override
  void dispose() {
    hostController.dispose();
    portController.dispose();
    usernameController.dispose();
    passwordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving || widget.busy || !validateSettingsForm(_form.currentState!)) {
      return;
    }
    setState(() {
      _saving = true;
      _saveFailed = false;
    });
    var saved = false;
    try {
      saved = await widget.onSave(
        ProxySettings(
          protocol: selectedProtocol,
          host: hostController.text.trim(),
          port: int.parse(portController.text.trim(), radix: 10),
          username: !isShadowsocks && requireAuth
              ? usernameController.text.trim()
              : null,
          password: isShadowsocks || requireAuth
              ? passwordController.text.trim()
              : null,
          cipher: isShadowsocks ? selectedCipher : '',
        ),
      );
    } on Exception {
      // 草稿留在表单中，避免在提示里泄漏代理凭据。
      saved = false;
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _saveFailed = !saved;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final isShadowsocks2022 = ProxySettingsService.isShadowsocks2022Cipher(
      selectedCipher,
    );
    return LocalEscapeGuard(
      canHandle: () => true,
      child: Focus(
        canRequestFocus: false,
        onKeyEvent: (_, event) {
          if (event.logicalKey != LogicalKeyboardKey.escape) {
            return KeyEventResult.ignored;
          }
          if (!hostController.value.composing.isCollapsed ||
              !portController.value.composing.isCollapsed ||
              !usernameController.value.composing.isCollapsed ||
              !passwordController.value.composing.isCollapsed) {
            return KeyEventResult.skipRemainingHandlers;
          }
          if (event is KeyDownEvent && !_saving) widget.onCancel();
          return KeyEventResult.handled;
        },
        child: Form(
          key: _form,
          autovalidateMode: AutovalidateMode.onUserInteractionIfError,
          onChanged: () {
            if (_saveFailed) setState(() => _saveFailed = false);
          },
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    l.httpProxy_configTitle,
                    style: FluxTheme.of(context).textTheme.titleSmall,
                  ),
                ),
                const SizedBox(height: 12),
                FluxDropdownFormField<UpstreamProxyProtocol>(
                  initialValue: selectedProtocol,
                  label: l.httpProxy_protocol,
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
                          context,
                        );
                        if (!mounted || imported == null) {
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
                FluxTextFormField(
                  controller: hostController,
                  autofocus:
                      SettingsPresentation.defaultContentWidthOf(context) !=
                      null,
                  autocorrect: false,
                  validator: (value) => value == null || value.trim().isEmpty
                      ? l.settings_requiredField
                      : null,
                  decoration: FluxInputDecoration(
                    floatingLabelBehavior: FluxLabelBehavior.inside,
                    labelText: l.httpProxy_serverAddress,
                    hintText: l.httpProxy_serverAddressHint,
                  ),
                  keyboardType: TextInputType.url,
                  textInputAction: TextInputAction.next,
                ),
                const SizedBox(height: 12),
                FluxTextFormField(
                  controller: portController,
                  validator: (value) {
                    final port = int.tryParse(value?.trim() ?? '', radix: 10);
                    if (port == null || port < 1 || port > 65535) {
                      return l.httpProxy_portRange;
                    }
                    return null;
                  },
                  decoration: FluxInputDecoration(
                    floatingLabelBehavior: FluxLabelBehavior.inside,
                    labelText: l.httpProxy_port,
                    hintText: l.httpProxy_portHint,
                  ),
                  keyboardType: TextInputType.number,
                  textInputAction: isShadowsocks || requireAuth
                      ? TextInputAction.next
                      : TextInputAction.done,
                  onFieldSubmitted: isShadowsocks || requireAuth
                      ? null
                      : (_) => _submit(),
                ),
                const SizedBox(height: 12),
                if (isShadowsocks) ...[
                  FluxDropdownFormField<String>(
                    initialValue: selectedCipher,
                    validator: (value) =>
                        ProxySettingsService.normalizeShadowsocksCipher(value)
                            .isEmpty
                        ? l.httpProxy_selectSsCipher
                        : null,
                    label: l.httpProxy_cipher,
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
                  FluxTextFormField(
                    controller: passwordController,
                    autocorrect: false,
                    enableSuggestions: false,
                    validator: (value) =>
                        ProxySettingsService.validateShadowsocksSecret(
                          cipher: selectedCipher,
                          secret: value?.trim(),
                        ),
                    decoration: FluxInputDecoration(
                      floatingLabelBehavior: FluxLabelBehavior.inside,
                      labelText: isShadowsocks2022
                          ? l.httpProxy_keyBase64Psk
                          : l.httpProxy_password,
                      hintText: isShadowsocks2022
                          ? l.httpProxy_base64PskHint
                          : null,
                    ),
                    obscureText: true,
                    onFieldSubmitted: (_) => _submit(),
                  ),
                ] else ...[
                  FluxCheckboxRow(
                    value: requireAuth,
                    onChanged: (value) {
                      setState(() {
                        requireAuth = value;
                      });
                    },
                    title: Text(l.httpProxy_requireAuth),
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    controlPosition: FluxControlPosition.leading,
                  ),
                  if (requireAuth) ...[
                    const SizedBox(height: 8),
                    FluxTextFormField(
                      controller: usernameController,
                      decoration: FluxInputDecoration(
                        floatingLabelBehavior: FluxLabelBehavior.inside,
                        labelText: l.httpProxy_usernameLabel,
                      ),
                      textInputAction: TextInputAction.next,
                    ),
                    const SizedBox(height: 12),
                    FluxTextFormField(
                      controller: passwordController,
                      autocorrect: false,
                      enableSuggestions: false,
                      decoration: FluxInputDecoration(
                        floatingLabelBehavior: FluxLabelBehavior.inside,
                        labelText: l.httpProxy_password,
                      ),
                      obscureText: true,
                      onFieldSubmitted: (_) => _submit(),
                    ),
                  ],
                ],
                const SizedBox(height: 8),
                SettingsNote(
                  isShadowsocks
                      ? l.httpProxy_ssConfigSaved
                      : l.httpProxy_proxyAutoTest,
                ),

                const SizedBox(height: 12),
                if (_saveFailed) SettingsConnectionError(l.settings_saveFailed),
                FluxInlineEditActions(
                  saveLabel: l.common_save,
                  cancelLabel: l.common_cancel,
                  onCancel: widget.onCancel,
                  onSave: widget.busy ? null : _submit,
                  saving: _saving,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<ShadowsocksUriConfig?> _showImportShadowsocksDialog(
    BuildContext context,
  ) async {
    final field = GlobalKey<FormFieldState<String>>();
    ShadowsocksUriConfig? imported;
    return showAppDialog<ShadowsocksUriConfig>(
      context: context,
      builder: (dialogContext) {
        return FluxAlertDialog(
          scrollable: true,
          title: Text(dialogContext.l10n.httpProxy_importSsLink),
          content: FluxTextFormField(
            key: field,
            autocorrect: false,
            enableSuggestions: false,
            autovalidateMode: AutovalidateMode.onUserInteractionIfError,
            validator: (value) {
              if (value == null || value.trim().isEmpty) {
                return dialogContext.l10n.settings_requiredField;
              }
              try {
                imported = ShadowsocksUriParser.parse(value.trim());
                return null;
              } on FormatException catch (error) {
                return error.message;
              } on ArgumentError {
                return dialogContext.l10n.proxy_ssIncomplete;
              }
            },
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
              onPressed: () {
                if (field.currentState!.validate()) {
                  Navigator.pop(dialogContext, imported);
                }
              },
              child: Text(dialogContext.l10n.common_import),
            ),
          ],
        );
      },
    );
  }
}
