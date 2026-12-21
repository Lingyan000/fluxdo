import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/s.dart';
import '../../../services/network/core/net_core_service.dart';
import '../../../services/network/doh/network_settings_service.dart';
import '../../../services/network/edge_select/edge_select_models.dart';
import '../../../services/network/edge_select/edge_select_service.dart';
import '../../../services/network/proxy/proxy_settings_service.dart';
import '../../../services/toast_service.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/time_utils.dart';

/// Cloudflare 节点优选设置卡片：总开关、节点源子开关、运行状态与手动重新优选入口。
class EdgeSelectCard extends StatefulWidget {
  const EdgeSelectCard({
    super.key,
    this.service,
    this.proxyActiveOverride,
    this.serverIpActiveOverride,
  });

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
  bool _reselecting = false;
  bool _confirmingEnable = false;

  EdgeSelectService get _service =>
      widget.service ?? EdgeSelectService.instance;

  @override
  void initState() {
    super.initState();
    if (_service.isSupported && _service.current.enabled) {
      unawaited(_service.refreshStatus());
    }
  }

  Future<void> _handleToggleEnabled(bool value) async {
    if (!value) {
      final ok = await _service.setEnabled(false);
      if (!ok && mounted) {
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

  Future<void> _handleToggleAtlas(bool value) async {
    final ok = await _service.setAtlasEnabled(value);
    if (!ok && mounted) {
      ToastService.showError(context.l10n.edgeSelect_configRejectedToast);
    }
  }

  Future<void> _handleToggleCommunity(bool value) async {
    final ok = await _service.setCommunityEnabled(value);
    if (!ok && mounted) {
      ToastService.showError(context.l10n.edgeSelect_configRejectedToast);
    }
  }

  Future<void> _showAtlasUrlDialog() async {
    await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => _AtlasUrlDialog(
        initialCustomUrl: _service.current.customAtlasUrl,
        onSubmit: (rawUrl) => rawUrl == null
            ? _service.resetAtlasRoutesUrl()
            : _service.setAtlasRoutesUrl(rawUrl),
      ),
    );
  }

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
    final theme = Theme.of(context);
    final mutedColor = theme.colorScheme.onSurfaceVariant;
    final l10n = context.l10n;

    return AnimatedBuilder(
      animation: Listenable.merge([
        _service.settingsNotifier,
        _service.statusNotifier,
        _service.configSyncFailedNotifier,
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

        return SegmentedCardGroup(
          children: [
            M3eSwitchListTile(
              secondary: Icon(
                Symbols.speed_rounded,
                fill: enabled ? 1 : 0,
                color: enabled ? context.emphasis.selected : mutedColor,
              ),
              title: Text(l10n.edgeSelect_title),
              subtitle: Text(l10n.edgeSelect_desc),
              value: enabled,
              onChanged: supported
                  ? (value) => unawaited(_handleToggleEnabled(value))
                  : null,
            ),
            if (!supported)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 12,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Symbols.info_rounded, size: 16, color: mutedColor),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        l10n.edgeSelect_unsupportedReason,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: mutedColor,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (supported && configSyncFailed)
              _buildErrorHint(
                context,
                theme,
                l10n.edgeSelect_configNotAccepted,
              ),
            if (enabled && proxyActive)
              _buildBypassHint(context, theme, l10n.edgeSelect_proxyBypassHint),
            if (enabled && serverIpActive)
              _buildBypassHint(
                context,
                theme,
                l10n.edgeSelect_serverIpBypassHint,
              ),
            if (enabled)
              M3eSwitchListTile(
                secondary: Icon(
                  Symbols.hub_rounded,
                  color: settings.atlasEnabled
                      ? context.emphasis.selected
                      : mutedColor,
                ),
                title: Text(l10n.edgeSelect_atlasTitle),
                subtitle: Text(l10n.edgeSelect_atlasDesc),
                value: settings.atlasEnabled,
                onChanged: (value) => unawaited(_handleToggleAtlas(value)),
              ),
            if (enabled && settings.atlasEnabled)
              ListTile(
                leading: Icon(Symbols.link_rounded, color: mutedColor),
                title: Text(l10n.edgeSelect_atlasUrlTitle),
                subtitle: Text(
                  settings.isUsingDefaultAtlasUrl
                      ? l10n.edgeSelect_atlasUrlDefaultValue(
                          EdgeSelectConstants.atlasRoutesUrl,
                        )
                      : settings.effectiveAtlasUrl,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                trailing: Icon(
                  Symbols.edit_rounded,
                  size: 18,
                  color: mutedColor,
                ),
                onTap: () => unawaited(_showAtlasUrlDialog()),
              ),
            if (enabled)
              M3eSwitchListTile(
                secondary: Icon(
                  Symbols.public_rounded,
                  color: settings.communityEnabled
                      ? context.emphasis.selected
                      : mutedColor,
                ),
                title: Text(l10n.edgeSelect_communityTitle),
                subtitle: Text(l10n.edgeSelect_communityDesc),
                value: settings.communityEnabled,
                onChanged: (value) => unawaited(_handleToggleCommunity(value)),
              ),
            if (enabled) _buildStatusRow(context, theme, status),
          ],
        );
      },
    );
  }

  Widget _buildErrorHint(
    BuildContext context,
    ThemeData theme,
    String message,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Symbols.error_outline_rounded,
            size: 16,
            color: theme.colorScheme.error,
          ),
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

  Widget _buildBypassHint(
    BuildContext context,
    ThemeData theme,
    String message,
  ) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Symbols.info_rounded,
            size: 16,
            color: context.emphasis.accent,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: theme.textTheme.bodySmall?.copyWith(
                color: context.emphasis.accent,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusRow(
    BuildContext context,
    ThemeData theme,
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
              OutlinedButton.icon(
                onPressed: _reselecting ? null : _handleReselect,
                icon: const Icon(Symbols.refresh_rounded, size: 18),
                label: Text(l10n.edgeSelect_reselect),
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

  String _phaseLabel(AppLocalizations l10n, EdgeSelectPhase phase) {
    return switch (phase) {
      EdgeSelectPhase.idle => l10n.edgeSelect_phaseIdle,
      EdgeSelectPhase.racing => l10n.edgeSelect_phaseRacing,
      EdgeSelectPhase.ready => l10n.edgeSelect_phaseReady,
      EdgeSelectPhase.failed => l10n.edgeSelect_phaseFailed,
      EdgeSelectPhase.unknown => l10n.edgeSelect_phaseUnknown,
    };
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
    final theme = Theme.of(context);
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
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final mutedColor = theme.colorScheme.onSurfaceVariant;

    return AlertDialog(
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
            const SizedBox(height: 12),
            const Divider(height: 1),
            const SizedBox(height: 4),
            InkWell(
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
                    Icon(
                      Symbols.tune_rounded,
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
                    Icon(
                      _customizeExpanded
                          ? Symbols.expand_less_rounded
                          : Symbols.expand_more_rounded,
                      size: 20,
                      color: mutedColor,
                    ),
                  ],
                ),
              ),
            ),
            if (_customizeExpanded) ...[
              M3eSwitchListTile(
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
                  child: TextField(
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
                    decoration: InputDecoration(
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
                    child: TextButton(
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
              M3eSwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                title: Text(l10n.edgeSelect_communityTitle),
                value: _communityEnabled,
                onChanged: (value) =>
                    setState(() => _communityEnabled = value),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.common_cancel),
        ),
        FilledButton(
          onPressed: _confirm,
          child: Text(l10n.edgeSelect_enableConfirmAction),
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
    final theme = Theme.of(context);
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

/// Atlas 节点表自定义地址编辑弹窗：校验失败或核心拒绝时就地提示且不关闭弹窗。
class _AtlasUrlDialog extends StatefulWidget {
  const _AtlasUrlDialog({
    this.initialCustomUrl,
    required this.onSubmit,
  });

  final String? initialCustomUrl;
  final Future<EdgeSelectAtlasUrlResult> Function(String? rawUrl) onSubmit;

  @override
  State<_AtlasUrlDialog> createState() => _AtlasUrlDialogState();
}

class _AtlasUrlDialogState extends State<_AtlasUrlDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialCustomUrl ?? '',
  );
  String? _errorText;
  bool _submitting = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _submitSave() async {
    if (_submitting) return;
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _errorText = context.l10n.edgeSelect_atlasUrlInvalid);
      return;
    }
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    final result = await widget.onSubmit(trimmed);
    if (!mounted) return;
    switch (result) {
      case EdgeSelectAtlasUrlResult.saved:
        Navigator.of(context).pop(true);
      case EdgeSelectAtlasUrlResult.invalidUrl:
        setState(() {
          _submitting = false;
          _errorText = context.l10n.edgeSelect_atlasUrlInvalid;
        });
      case EdgeSelectAtlasUrlResult.coreRejected:
      case EdgeSelectAtlasUrlResult.notReady:
        setState(() {
          _submitting = false;
          _errorText = context.l10n.edgeSelect_atlasUrlCoreRejected;
        });
    }
  }

  Future<void> _submitReset() async {
    if (_submitting) return;
    setState(() {
      _submitting = true;
      _errorText = null;
    });
    final result = await widget.onSubmit(null);
    if (!mounted) return;
    if (result == EdgeSelectAtlasUrlResult.saved) {
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _submitting = false;
        _errorText = context.l10n.edgeSelect_atlasUrlCoreRejected;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.edgeSelect_atlasUrlTitle),
      content: TextField(
        controller: _controller,
        autofocus: true,
        enabled: !_submitting,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => unawaited(_submitSave()),
        onChanged: (_) {
          if (_errorText != null) {
            setState(() => _errorText = null);
          }
        },
        decoration: InputDecoration(
          labelText: l10n.edgeSelect_atlasUrlTitle,
          hintText: EdgeSelectConstants.atlasRoutesUrl,
          helperText: l10n.edgeSelect_atlasUrlHelper,
          helperMaxLines: 2,
          errorText: _errorText,
          errorMaxLines: 2,
        ),
      ),
      actions: [
        TextButton(
          onPressed: _submitting ? null : () => unawaited(_submitReset()),
          child: Text(l10n.common_restoreDefault),
        ),
        TextButton(
          onPressed: _submitting ? null : () => Navigator.of(context).pop(),
          child: Text(l10n.common_cancel),
        ),
        FilledButton(
          onPressed: _submitting ? null : () => unawaited(_submitSave()),
          child: Text(l10n.common_save),
        ),
      ],
    );
  }
}
