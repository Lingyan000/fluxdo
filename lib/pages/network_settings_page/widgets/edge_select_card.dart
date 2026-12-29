import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/s.dart';
import '../../../services/network/core/net_core_service.dart';
import '../../../services/network/doh/network_settings_service.dart';
import '../../../services/network/edge_select/edge_select_models.dart';
import '../../../services/network/edge_select/edge_select_service.dart';
import '../../../services/network/proxy/proxy_settings_service.dart';
import '../../../services/toast_service.dart';
import '../../../theme/app_colors.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/time_utils.dart';
import '../../../widgets/common/app_bottom_sheet.dart';
import '../../../widgets/settings/settings_detail_guard.dart';
import '../../../widgets/settings/settings_group_page.dart';
import '../../../widgets/settings/settings_presentation.dart';
import '../../../widgets/settings/settings_section_header.dart';
import '../../../widgets/settings/settings_tiles.dart';
import 'network_setting_rows.dart';

/// Cloudflare 节点优选设置卡片：总开关、节点源子开关、运行状态与手动重新优选入口。
class EdgeSelectCard extends StatefulWidget {
  static const settingId = 'edgeSelect';

  const EdgeSelectCard({
    super.key,
    this.service,
    this.proxyActiveOverride,
    this.serverIpActiveOverride,
    this.groupedHelp = false,
  });

  /// 与 VPN 规则共用分组说明时，行内只保留当前状态和必要提示。
  final bool groupedHelp;

  /// 供测试注入隔离的 [EdgeSelectService] 实例；生产环境默认使用单例。
  final EdgeSelectService? service;

  /// 供测试显式控制代理生效提示；为 null 时跟随真实代理状态。
  final bool? proxyActiveOverride;

  /// 供测试显式控制固定服务端 IP 生效提示；为 null 时跟随真实网络设置。
  final bool? serverIpActiveOverride;

  @override
  State<EdgeSelectCard> createState() => _EdgeSelectCardState();
}

class _EdgeSelectCardState extends State<EdgeSelectCard> {
  bool _confirmingEnable = false;
  final _configFocus = FocusNode();

  EdgeSelectService get _service =>
      widget.service ?? EdgeSelectService.instance;

  @override
  void initState() {
    super.initState();
    if (_service.isSupported && _service.current.enabled) {
      unawaited(_service.refreshStatus());
    }
  }

  @override
  void dispose() {
    _configFocus.dispose();
    super.dispose();
  }

  Future<void> _openConfiguration() async {
    final service = _service;
    if (SettingsPresentation.of(context).useDetailPage) {
      await Navigator.of(context).push<void>(
        InteractionPageRoute<void>(
          builder: (_) => _EdgeSelectConfiguration(
            service: service,
            mode: _ConfigurationMode.page,
          ),
        ),
      );
    } else {
      await AppBottomSheet.show<void>(
        context: context,
        title: context.l10n.edgeSelect_configTitle,
        builder: (_) => SingleChildScrollView(
          child: _EdgeSelectConfiguration(
            service: service,
            mode: _ConfigurationMode.sheet,
          ),
        ),
      );
    }
    if (mounted &&
        ModalRoute.isCurrentOf(context) == true &&
        _configFocus.context != null) {
      _configFocus.requestFocus();
    }
  }

  Future<void> _handleToggleEnabled(bool value) async {
    if (!value) {
      final ok = await _service.setEnabled(false);
      if (!ok && mounted && !_service.configSaveFailed) {
        ToastService.showError(context.l10n.edgeSelect_configNotAccepted);
      }
      return;
    }
    if (_confirmingEnable) return;
    _confirmingEnable = true;
    try {
      final confirmed = await showAppDialog<_EnableConfirmResult>(
        context: context,
        builder: (dialogContext) =>
            _EdgeSelectEnableConfirmDialog(initialSettings: _service.current),
      );
      if (confirmed != null && mounted) {
        await _service.enableWithSources(
          atlasEnabled: confirmed.atlasEnabled,
          communityEnabled: confirmed.communityEnabled,
          rawAtlasUrl: confirmed.customAtlasUrl,
          updateAtlasUrl: confirmed.updateCustomAtlasUrl,
        );
      }
    } finally {
      _confirmingEnable = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;

    return AnimatedBuilder(
      animation: Listenable.merge([
        _service.settingsNotifier,
        _service.statusNotifier,
        _service.configSyncFailedNotifier,
        _service.configSaveFailedNotifier,
        ProxySettingsService.instance.notifier,
        NetworkSettingsService.instance.notifier,
        NetCoreService.instance.statusNotifier,
      ]),
      builder: (context, _) {
        final supported = _service.isSupported;
        final settings = _service.current;
        final enabled = supported && settings.enabled;
        final status = _service.status;
        final configSyncFailed = _service.configSyncFailed;
        final proxyActive =
            widget.proxyActiveOverride ??
            (ProxySettingsService.instance.current.isValid ||
                NetCoreService.instance.status.systemProxy);
        final configuredServerIp = NetworkSettingsService
            .instance
            .current
            .serverIp
            ?.trim();
        final serverIpActive =
            widget.serverIpActiveOverride ??
            (configuredServerIp != null && configuredServerIp.isNotEmpty);

        final latency = status?.winner?.rttMs;
        final String? summary;
        if (!supported || enabled && (proxyActive || serverIpActive)) {
          summary = null;
        } else if (!enabled) {
          summary = widget.groupedHelp ? null : l10n.edgeSelect_shortHint;
        } else if (status?.phase == EdgeSelectPhase.ready && latency != null) {
          summary = l10n.edgeSelect_latency(latency);
        } else {
          summary = _phaseLabel(l10n, status?.phase ?? EdgeSelectPhase.unknown);
        }
        final sources = [
          if (settings.atlasEnabled) 'Atlas',
          if (settings.communityEnabled) l10n.edgeSelect_communitySource,
        ];
        final privacy = settings.atlasEnabled
            ? l10n.edgeSelect_atlasPrivacy
            : null;

        final bypass = [
          if (enabled && proxyActive) l10n.edgeSelect_proxyBypassHint,
          if (enabled && serverIpActive) l10n.edgeSelect_serverIpBypassHint,
        ];
        final ready =
            enabled &&
            status?.phase == EdgeSelectPhase.ready &&
            latency != null;
        return NetworkSettingRows(
          children: [
            SettingsSwitchTile(
              settingId: widget.groupedHelp ? null : EdgeSelectCard.settingId,
              title: widget.groupedHelp
                  ? l10n.networkSettings_directNodes
                  : l10n.edgeSelect_title,
              description: supported && !widget.groupedHelp
                  ? l10n.edgeSelect_usageHint
                  : null,
              compactDescription: enabled && !widget.groupedHelp
                  ? l10n.edgeSelect_usageHint
                  : null,
              status: supported && summary == null && bypass.isEmpty
                  ? null
                  : Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (!supported)
                          SettingsNote(l10n.edgeSelect_unsupportedReason),
                        if (summary != null)
                          if (ready)
                            Row(
                              children: [
                                AppIcon(
                                  AppIcons.stats,
                                  fill: 1,
                                  size: 14,
                                  color: context.appColors.green,
                                ),
                                const SizedBox(width: 4),
                                Flexible(child: SettingsNote(summary)),
                              ],
                            )
                          else
                            SettingsNote(summary),
                        for (final message in bypass)
                          Text(
                            message,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.brightness == Brightness.dark
                                  ? context.appColors.orange.shade200
                                  : context.appColors.orange.shade900,
                            ),
                          ),
                      ],
                    ),
              value: enabled,
              onChanged: supported
                  ? (value) => unawaited(_handleToggleEnabled(value))
                  : null,
            ),
            if (supported && configSyncFailed)
              _buildErrorHint(
                context,
                theme,
                l10n.edgeSelect_configNotAccepted,
              ),
            if (supported && _service.configSaveFailed)
              _buildErrorHint(context, theme, l10n.edgeSelect_saveFailed),
            if (enabled && SettingsGroupPage.maybeOf(context) == null)
              _EdgeSelectConfiguration(service: _service)
            else if (enabled) ...[
              if (status?.lastError != null)
                _buildErrorHint(context, theme, status!.lastError!),
              if (settings.atlasEnabled && settings.effectiveAtlasUrl == null)
                _buildErrorHint(context, theme, l10n.edgeSelect_atlasUrlPaused),
              SettingsActionTile(
                title: l10n.edgeSelect_configTitle,
                focusNode: _configFocus,
                value: sources.isEmpty
                    ? l10n.edgeSelect_builtinOnly
                    : sources.join(' · '),
                status: privacy == null ? null : SettingsNote(privacy),
                onTap: _openConfiguration,
              ),
            ],
          ],
        );
      },
    );
  }

  Widget _buildErrorHint(
    BuildContext context,
    FluxThemeData theme,
    String message,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          AppIcon(AppIcons.error, size: 16, color: theme.colorScheme.error),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

String _phaseLabel(AppLocalizations l10n, EdgeSelectPhase phase) {
  return switch (phase) {
    EdgeSelectPhase.idle => l10n.edgeSelect_phaseIdle,
    EdgeSelectPhase.racing => l10n.edgeSelect_phaseRacing,
    EdgeSelectPhase.ready => l10n.edgeSelect_phaseReady,
    EdgeSelectPhase.failed => l10n.edgeSelect_phaseFailed,
    EdgeSelectPhase.unknown => l10n.edgeSelect_phaseUnknown,
  };
}

enum _ConfigurationMode { inline, sheet, page }

/// 列表、弹层和分栏详情复用来源开关与测速状态，仅地址编辑方式不同。
class _EdgeSelectConfiguration extends StatefulWidget {
  const _EdgeSelectConfiguration({
    required this.service,
    this.mode = _ConfigurationMode.inline,
  });
  final EdgeSelectService service;
  final _ConfigurationMode mode;
  @override
  State<_EdgeSelectConfiguration> createState() =>
      _EdgeSelectConfigurationState();
}

class _EdgeSelectConfigurationState extends State<_EdgeSelectConfiguration> {
  EdgeSelectService get _service => widget.service;
  bool _reselecting = false;
  final _editorKey = GlobalKey<_AtlasUrlEditorState>();

  Future<void> _handleToggleAtlas(bool value) async {
    final editor = _editorKey.currentState;
    if (!value && editor != null) {
      await editor.disableAtlas(() => _setAtlasEnabled(false));
      return;
    }
    await _setAtlasEnabled(value);
  }

  Future<void> _setAtlasEnabled(bool value) async {
    final ok = await _service.setAtlasEnabled(value);
    if (!ok && mounted && !_service.configSaveFailed) {
      ToastService.showError(context.l10n.edgeSelect_configRejectedToast);
    }
  }

  Future<void> _handleToggleCommunity(bool value) async {
    final ok = await _service.setCommunityEnabled(value);
    if (!ok && mounted && !_service.configSaveFailed) {
      ToastService.showError(context.l10n.edgeSelect_configRejectedToast);
    }
  }

  Future<EdgeSelectAtlasUrlResult> _saveAddress(String? url) => url == null
      ? _service.resetAtlasRoutesUrl()
      : _service.setAtlasRoutesUrl(url);

  Future<void> _showAtlasUrlDialog() => showAppDialog<void>(
    context: context,
    builder: (_) => _AtlasUrlEditor(
      initialCustomUrl: _service.current.customAtlasUrl,
      onSubmit: _saveAddress,
    ),
  );

  Future<void> _handleReselect() async {
    if (_reselecting) return;
    setState(() => _reselecting = true);
    try {
      final result = await _service.reselect();
      if (!mounted) return;
      final l10n = context.l10n;
      switch (result) {
        case EdgeSelectReselectResult.started:
          ToastService.showInfo(l10n.edgeSelect_reselectStarted);
        case EdgeSelectReselectResult.cooldown:
          ToastService.showInfo(l10n.edgeSelect_reselectCooldown);
        case EdgeSelectReselectResult.unsupported:
          ToastService.showError(l10n.edgeSelect_unsupportedReason);
        case EdgeSelectReselectResult.failed:
          ToastService.showError(l10n.edgeSelect_reselectFailed);
      }
    } finally {
      if (mounted) {
        setState(() => _reselecting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = FluxTheme.of(context);
    final page = widget.mode == _ConfigurationMode.page;
    final inset = SettingsPresentation.pageInsetOf(context);
    final configuration = AnimatedBuilder(
      animation: Listenable.merge([
        _service.settingsNotifier,
        _service.statusNotifier,
        _service.configSyncFailedNotifier,
        _service.configSaveFailedNotifier,
      ]),
      builder: (context, _) {
        final settings = _service.current;
        final rows = <Widget>[
          SettingsSwitchTile(
            title: l10n.edgeSelect_atlasTitle,
            description: l10n.edgeSelect_atlasDesc,
            compactDescription: l10n.edgeSelect_atlasPrivacy,
            value: settings.atlasEnabled,
            onChanged: _handleToggleAtlas,
          ),
          if (settings.atlasEnabled && page)
            _AtlasUrlEditor(
              key: _editorKey,
              inline: true,
              initialCustomUrl: settings.customAtlasUrl,
              onSubmit: _saveAddress,
            )
          else if (settings.atlasEnabled)
            FluxListRow(
              title: Text(l10n.edgeSelect_atlasUrlTitle),
              subtitle: Text(
                settings.isUsingDefaultAtlasUrl
                    ? l10n.edgeSelect_atlasUrlDefaultValue(
                        EdgeSelectConstants.atlasRoutesUrl,
                      )
                    : settings.effectiveAtlasUrl ??
                          l10n.edgeSelect_atlasUrlPaused,
              ),
              trailing: AppIcon(AppIcons.compose, size: 18),
              onTap: _showAtlasUrlDialog,
            ),
          SettingsSwitchTile(
            title: l10n.edgeSelect_communityTitle,
            description: l10n.edgeSelect_communityDesc,
            value: settings.communityEnabled,
            onChanged: _handleToggleCommunity,
          ),
          _buildStatusRow(context, theme, _service.status),
        ];
        final separate = widget.mode != _ConfigurationMode.inline;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (separate && _service.configSaveFailed)
              SettingsSectionNote(l10n.edgeSelect_saveFailed),
            if (separate && _service.configSyncFailed)
              SettingsSectionNote(l10n.edgeSelect_configNotAccepted),
            if (page) ...[
              FluxListGroup(children: rows),
              const SizedBox(height: 6),
              SettingsSectionNote(l10n.edgeSelect_helpPrivacyBody),
            ] else
              ...rows,
          ],
        );
      },
    );
    if (!page) return configuration;
    return SettingsScaffold(
      title: l10n.edgeSelect_configTitle,
      scrollBody: (topInset) => Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(
            maxWidth: SettingsPresentation.maxContentWidth,
          ),
          child: SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(inset, 12 + topInset, inset, 12),
            child: SettingsPresentation.withDensity(context, configuration),
          ),
        ),
      ),
    );
  }

  Widget _buildStatusRow(
    BuildContext context,
    FluxThemeData theme,
    EdgeSelectStatus? status,
  ) {
    final l10n = context.l10n;
    final mutedColor = theme.colorScheme.onSurfaceVariant;
    final phase = status?.phase ?? EdgeSelectPhase.unknown;
    final phaseColor = switch (phase) {
      EdgeSelectPhase.ready => theme.colorScheme.tertiary,
      EdgeSelectPhase.racing => context.emphasis.accent,
      EdgeSelectPhase.failed => theme.colorScheme.error,
      EdgeSelectPhase.idle || EdgeSelectPhase.unknown => mutedColor,
    };
    final phaseLabel = _phaseLabel(l10n, phase);
    final phaseText = (status != null && status.tested > 0)
        ? '$phaseLabel · ${l10n.edgeSelect_probeStats(status.passed, status.tested)}'
        : phaseLabel;

    final winner = status?.winner;
    final winnerText = winner == null
        ? l10n.edgeSelect_winnerNone
        : _formatWinner(winner);

    final lastRaceAt = status?.lastRaceAt ?? winner?.selectedAt;
    final lastRaceText = lastRaceAt != null
        ? TimeUtils.formatDetailTime(lastRaceAt)
        : l10n.edgeSelect_lastRaceNever;

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _StatusLine(
                      label: l10n.edgeSelect_statusLabel,
                      value: phaseText,
                      valueColor: phaseColor,
                      boldValue:
                          phase == EdgeSelectPhase.ready ||
                          phase == EdgeSelectPhase.failed,
                    ),
                    const SizedBox(height: 4),
                    _StatusLine(
                      label: l10n.edgeSelect_winnerLabel,
                      value: winnerText,
                    ),
                    const SizedBox(height: 4),
                    _StatusLine(
                      label: l10n.edgeSelect_lastRaceLabel,
                      value: lastRaceText,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 12),
              FluxButton(
                variant: FluxButtonVariant.outlined,
                onPressed: _reselecting ? null : _handleReselect,
                icon: AppIcon(AppIcons.reload, size: 18),
                child: Text(l10n.edgeSelect_reselect),
              ),
            ],
          ),
          if (status?.lastError != null) ...[
            const SizedBox(height: 6),
            Text(
              status!.lastError!,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.error,
              ),
            ),
          ],
        ],
      ),
    );
  }

  String _formatWinner(EdgeSelectWinner winner) {
    final parts = <String>[winner.ip];
    if (winner.rttMs != null) {
      parts.add('${winner.rttMs} ms');
    }
    return parts.join(' · ');
  }
}

class _StatusLine extends StatelessWidget {
  const _StatusLine({
    required this.label,
    required this.value,
    this.valueColor,
    this.boldValue = false,
  });

  final String label;
  final String value;
  final Color? valueColor;
  final bool boldValue;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final mutedColor = theme.colorScheme.onSurfaceVariant;
    return Text.rich(
      TextSpan(
        style: theme.textTheme.bodySmall?.copyWith(color: mutedColor),
        children: [
          TextSpan(text: '$label  '),
          TextSpan(
            text: value,
            style: TextStyle(
              color: valueColor ?? theme.colorScheme.onSurface,
              fontWeight: boldValue ? FontWeight.w500 : null,
            ),
          ),
        ],
      ),
    );
  }
}

class _EnableConfirmResult {
  const _EnableConfirmResult({
    required this.atlasEnabled,
    required this.communityEnabled,
    required this.customAtlasUrl,
    required this.updateCustomAtlasUrl,
  });

  final bool atlasEnabled;
  final bool communityEnabled;
  final String? customAtlasUrl;
  final bool updateCustomAtlasUrl;
}

/// 开启节点优选前的外部服务与流量说明确认弹窗。
///
/// 默认折叠候选来源配置，普通用户仍可一步点击「确认开启」；
/// 需要提前关闭 Atlas 或配置自建地址的用户可展开「自定义来源」完成调整后再开启。
class _EdgeSelectEnableConfirmDialog extends StatefulWidget {
  const _EdgeSelectEnableConfirmDialog({required this.initialSettings});

  final EdgeSelectSettings initialSettings;

  @override
  State<_EdgeSelectEnableConfirmDialog> createState() =>
      _EdgeSelectEnableConfirmDialogState();
}

class _EdgeSelectEnableConfirmDialogState
    extends State<_EdgeSelectEnableConfirmDialog> {
  bool _customizeExpanded = false;
  late bool _atlasEnabled = widget.initialSettings.atlasEnabled;
  late bool _communityEnabled = widget.initialSettings.communityEnabled;
  late final TextEditingController _atlasUrlController = TextEditingController(
    text: widget.initialSettings.customAtlasUrl ?? '',
  );
  final ScrollController _scrollController = ScrollController();
  String? _atlasUrlError;

  @override
  void dispose() {
    _atlasUrlController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.animateTo(
        _scrollController.position.maxScrollExtent,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      );
    });
  }

  void _confirm() {
    String? customUrl;
    if (_atlasEnabled) {
      final trimmed = _atlasUrlController.text.trim();
      if (trimmed.isNotEmpty) {
        final valid = EdgeSelectConstants.parseValidAtlasUrl(trimmed);
        if (valid == null) {
          setState(() {
            _customizeExpanded = true;
            _atlasUrlError = context.l10n.edgeSelect_atlasUrlInvalid;
          });
          _scrollToBottom();
          return;
        }
        customUrl = valid;
      }
    }
    Navigator.of(context).pop(
      _EnableConfirmResult(
        atlasEnabled: _atlasEnabled,
        communityEnabled: _communityEnabled,
        customAtlasUrl: customUrl,
        updateCustomAtlasUrl: _atlasEnabled,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    final mutedColor = theme.colorScheme.onSurfaceVariant;

    return FluxAlertDialog(
      title: Text(l10n.edgeSelect_enableConfirmTitle),
      content: SingleChildScrollView(
        controller: _scrollController,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.edgeSelect_enableConfirmIntro,
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 12),
            const _EdgeNotices(),
            const SizedBox(height: 12),
            const FluxDivider(height: 1),
            const SizedBox(height: 4),
            FluxPressable(
              borderRadius: context.shapes.borderRadius(8),
              onTap: () {
                setState(() => _customizeExpanded = !_customizeExpanded);
                if (_customizeExpanded) {
                  _scrollToBottom();
                }
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  children: [
                    AppIcon(
                      AppIcons.tune,
                      size: 18,
                      color: context.emphasis.accent,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.edgeSelect_enableConfirmCustomizeSources,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w600,
                          color: context.emphasis.accent,
                        ),
                      ),
                    ),
                    AppIcon(
                      _customizeExpanded
                          ? AppIcons.chevronUp
                          : AppIcons.chevronDown,
                      size: 20,
                      color: mutedColor,
                    ),
                  ],
                ),
              ),
            ),
            if (_customizeExpanded) ...[
              FluxSwitchRow(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.edgeSelect_atlasTitle),
                value: _atlasEnabled,
                onChanged: (value) {
                  setState(() {
                    _atlasEnabled = value;
                    if (!value) _atlasUrlError = null;
                  });
                },
              ),
              if (_atlasEnabled) ...[
                Padding(
                  padding: const EdgeInsets.only(bottom: 4),
                  child: FluxTextField(
                    controller: _atlasUrlController,
                    keyboardType: TextInputType.url,
                    textInputAction: TextInputAction.done,
                    onChanged: (_) {
                      setState(() {
                        if (_atlasUrlError != null) {
                          _atlasUrlError = null;
                        }
                      });
                    },
                    decoration: FluxInputDecoration(
                      labelText: l10n.edgeSelect_atlasUrlTitle,
                      hintText: EdgeSelectConstants.atlasRoutesUrl,
                      helperText: l10n.edgeSelect_enableConfirmAtlasUrlHelper,
                      helperMaxLines: 2,
                      errorText: _atlasUrlError,
                      errorMaxLines: 2,
                    ),
                  ),
                ),
                if (_atlasUrlController.text.trim().isNotEmpty)
                  Align(
                    alignment: Alignment.centerRight,
                    child: FluxButton(
                      variant: FluxButtonVariant.plain,
                      onPressed: () {
                        setState(() {
                          _atlasUrlController.clear();
                          _atlasUrlError = null;
                        });
                      },
                      child: Text(l10n.common_restoreDefault),
                    ),
                  ),
              ],
              FluxSwitchRow(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.edgeSelect_communityTitle),
                value: _communityEnabled,
                onChanged: (value) => setState(() => _communityEnabled = value),
              ),
            ],
          ],
        ),
      ),
      actions: [
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.common_cancel),
        ),
        FluxButton(
          onPressed: _confirm,
          child: Text(l10n.edgeSelect_enableConfirmAction),
        ),
      ],
    );
  }
}

class _EdgeNotices extends StatelessWidget {
  const _EdgeNotices();
  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mutedColor = FluxTheme.of(context).colorScheme.onSurfaceVariant;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ConfirmNoticeSection(
          title: l10n.edgeSelect_enableConfirmAtlasTitle,
          body: l10n.edgeSelect_enableConfirmAtlasBody,
          mutedColor: mutedColor,
        ),
        const SizedBox(height: 10),
        _ConfirmNoticeSection(
          title: l10n.edgeSelect_enableConfirmCommunityTitle,
          body: l10n.edgeSelect_enableConfirmCommunityBody,
          mutedColor: mutedColor,
        ),
        const SizedBox(height: 10),
        _ConfirmNoticeSection(
          title: l10n.edgeSelect_enableConfirmDohTitle,
          body: l10n.edgeSelect_enableConfirmDohBody,
          mutedColor: mutedColor,
        ),
        const SizedBox(height: 10),
        _ConfirmNoticeSection(
          title: l10n.edgeSelect_enableConfirmProbeTitle,
          body: l10n.edgeSelect_enableConfirmProbeBody,
          mutedColor: mutedColor,
        ),
      ],
    );
  }
}

class _ConfirmNoticeSection extends StatelessWidget {
  const _ConfirmNoticeSection({
    required this.title,
    required this.body,
    required this.mutedColor,
  });

  final String title;
  final String body;
  final Color mutedColor;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          body,
          style: theme.textTheme.bodySmall?.copyWith(color: mutedColor),
        ),
      ],
    );
  }
}

/// 弹窗和详情页共用地址校验及提交。详情页预填当前地址，修改后显式保存。
class _AtlasUrlEditor extends StatefulWidget {
  const _AtlasUrlEditor({
    super.key,
    this.inline = false,
    this.initialCustomUrl,
    required this.onSubmit,
  });

  final bool inline;
  final String? initialCustomUrl;
  final Future<EdgeSelectAtlasUrlResult> Function(String? rawUrl) onSubmit;

  @override
  State<_AtlasUrlEditor> createState() => _AtlasUrlEditorState();
}

class _AtlasUrlEditorState extends State<_AtlasUrlEditor> {
  String get _initial =>
      widget.initialCustomUrl ??
      (widget.inline ? EdgeSelectConstants.atlasRoutesUrl : '');
  late final _controller = TextEditingController(text: _initial);
  bool get _dirty => _controller.text != _initial;
  String? _errorText;
  bool _submitting = false;
  bool _confirming = false;

  // 在别处修改了服务地址时跟随已保存值，保留正在编辑的草稿。
  @override
  void didUpdateWidget(_AtlasUrlEditor oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.inline &&
        widget.initialCustomUrl != oldWidget.initialCustomUrl &&
        _controller.text ==
            (oldWidget.initialCustomUrl ??
                EdgeSelectConstants.atlasRoutesUrl)) {
      _controller.text = _initial;
      _errorText = null;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<bool> _confirmDiscard() async {
    if (_submitting || _confirming) return false;
    if (!_dirty) return true;
    _confirming = true;
    try {
      return await showAppDialog<bool>(
            context: context,
            builder: (ctx) => FluxAlertDialog(
              title: Text(ctx.l10n.forumPrefs_leaveTitle),
              content: Text(ctx.l10n.edgeSelect_atlasUrlTitle),
              actions: [
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () => Navigator.of(ctx).pop(false),
                  child: Text(ctx.l10n.common_cancel),
                ),
                FluxButton(
                  onPressed: () => Navigator.of(ctx).pop(true),
                  child: Text(ctx.l10n.common_discard),
                ),
              ],
            ),
          ) ??
          false;
    } finally {
      _confirming = false;
    }
  }

  /// 持久化完成前不能再次编辑。关闭失败时保留原草稿供重试。
  Future<void> disableAtlas(Future<void> Function() disable) async {
    if (!await _confirmDiscard() || !mounted) return;
    setState(() => _submitting = true);
    try {
      await disable();
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _replaceDraft(String value) async {
    if (!await _confirmDiscard() || !mounted) return;
    setState(() {
      _controller.text = value;
      _errorText = null;
    });
  }

  Future<void> _submit({bool reset = false}) async {
    if (_submitting || (widget.inline && !_dirty)) return;
    final trimmed = reset ? null : _controller.text.trim();
    if (trimmed != null && trimmed.isEmpty) {
      setState(() => _errorText = context.l10n.edgeSelect_atlasUrlInvalid);
      return;
    }
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    final result = await widget.onSubmit(trimmed);
    if (!mounted) return;
    if (result == EdgeSelectAtlasUrlResult.saved) {
      if (widget.inline) {
        setState(() {
          _controller.text =
              EdgeSelectConstants.parseValidAtlasUrl(trimmed) ??
              EdgeSelectConstants.atlasRoutesUrl;
          _submitting = false;
        });
      } else {
        Navigator.of(context).pop();
      }
    } else {
      setState(() {
        _submitting = false;
        _errorText = switch (result) {
          EdgeSelectAtlasUrlResult.invalidUrl =>
            context.l10n.edgeSelect_atlasUrlInvalid,
          EdgeSelectAtlasUrlResult.saveFailed =>
            context.l10n.edgeSelect_saveFailed,
          _ => context.l10n.edgeSelect_atlasUrlCoreRejected,
        };
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final field = FluxTextField(
      controller: _controller,
      autofocus: !widget.inline,
      enabled: !_submitting,
      keyboardType: TextInputType.url,
      textInputAction: TextInputAction.done,
      onSubmitted: (_) => unawaited(_submit()),
      onChanged: (_) {
        if (widget.inline || _errorText != null) {
          setState(() => _errorText = null);
        }
      },
      decoration: FluxInputDecoration(
        labelText: widget.inline ? null : l10n.edgeSelect_atlasUrlTitle,
        hintText: EdgeSelectConstants.atlasRoutesUrl,
        helperText: widget.inline ? null : l10n.edgeSelect_atlasUrlHelper,
        helperMaxLines: 2,
        errorText: widget.inline ? null : _errorText,
        errorMaxLines: 2,
      ),
    );
    if (widget.inline) return _inlineField(context, field);
    return FluxAlertDialog(
      scrollable: true,
      title: Text(l10n.edgeSelect_atlasUrlTitle),
      content: field,
      actions: [
        FluxButton(
          onPressed: _submitting ? null : () => unawaited(_submit()),
          child: Text(l10n.common_save),
        ),
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: _submitting ? null : () => unawaited(_submit(reset: true)),
          child: Text(l10n.common_restoreDefault),
        ),
        FluxDialogAction.cancel(
          child: FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: _submitting ? null : () => Navigator.of(context).pop(),
            child: Text(l10n.common_cancel),
          ),
        ),
      ],
    );
  }

  Widget _inlineField(BuildContext context, Widget field) {
    final l10n = context.l10n;
    final theme = FluxTheme.of(context);
    final canSubmit = !_submitting && _dirty;
    final invalid =
        _errorText ??
        (!_dirty && EdgeSelectConstants.parseValidAtlasUrl(_initial) == null
            ? l10n.edgeSelect_atlasUrlPaused
            : null);
    return SettingsDetailGuard(
      onWillLeave: _confirmDiscard,
      child: PopScope<void>(
        canPop: !_dirty && !_submitting,
        onPopInvokedWithResult: (didPop, _) async {
          if (!didPop &&
              await _confirmDiscard() &&
              context.mounted &&
              ModalRoute.isCurrentOf(context) == true) {
            Navigator.of(context).pop();
          }
        },
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                l10n.edgeSelect_atlasUrlTitle,
                style: theme.textTheme.titleSmall,
              ),
              const SizedBox(height: 8),
              FluxInputShell(
                hasError: invalid != null,
                color: theme.colorScheme.surface,
                child: Semantics(
                  label: l10n.edgeSelect_atlasUrlTitle,
                  child: field,
                ),
              ),
              const SizedBox(height: 6),
              if (invalid != null)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    invalid,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.error,
                    ),
                  ),
                )
              else
                SettingsNote(l10n.edgeSelect_atlasUrlHelper),
              const SizedBox(height: 8),
              OverflowBar(
                alignment: MainAxisAlignment.end,
                spacing: 8,
                overflowSpacing: 4,
                children: [
                  FluxButton(
                    variant: FluxButtonVariant.plain,
                    onPressed:
                        _submitting ||
                            _controller.text ==
                                EdgeSelectConstants.atlasRoutesUrl
                        ? null
                        : () =>
                              _replaceDraft(EdgeSelectConstants.atlasRoutesUrl),
                    child: Text(l10n.common_restoreDefault),
                  ),
                  FluxButton(
                    variant: FluxButtonVariant.tonal,
                    onPressed: canSubmit ? () => _replaceDraft(_initial) : null,
                    child: Text(l10n.common_cancel),
                  ),
                  FluxButton(
                    onPressed: canSubmit ? _submit : null,
                    child: Text(l10n.common_save),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
