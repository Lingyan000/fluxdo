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
      await _service.setEnabled(false);
      return;
    }
    if (_confirmingEnable) return;
    _confirmingEnable = true;
    try {
      final confirmed = await showAppDialog<bool>(
        context: context,
        builder: (dialogContext) => const _EdgeSelectEnableConfirmDialog(),
      );
      if (confirmed == true && mounted) {
        await _service.setEnabled(true);
      }
    } finally {
      _confirmingEnable = false;
    }
  }

  Future<void> _showAtlasUrlDialog() async {
    final result = await showAppDialog<_AtlasUrlDialogResult>(
      context: context,
      builder: (dialogContext) =>
          _AtlasUrlDialog(initialCustomUrl: _service.current.customAtlasUrl),
    );
    if (!mounted || result == null) return;
    if (result.reset) {
      await _service.resetAtlasRoutesUrl();
    } else if (result.url != null) {
      await _service.setAtlasRoutesUrl(result.url);
    }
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
        ProxySettingsService.instance.notifier,
        NetworkSettingsService.instance.notifier,
        NetCoreService.instance.statusNotifier,
      ]),
      builder: (context, _) {
        final supported = _service.isSupported;
        final settings = _service.current;
        final enabled = supported && settings.enabled;
        final status = _service.status;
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
                onChanged: (value) => unawaited(_service.setAtlasEnabled(value)),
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
                onChanged: (value) =>
                    unawaited(_service.setCommunityEnabled(value)),
              ),
            if (enabled) _buildStatusRow(context, theme, status),
          ],
        );
      },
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

/// 开启节点优选前的外部服务与流量说明确认弹窗。
class _EdgeSelectEnableConfirmDialog extends StatelessWidget {
  const _EdgeSelectEnableConfirmDialog();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final mutedColor = theme.colorScheme.onSurfaceVariant;

    return AlertDialog(
      title: Text(l10n.edgeSelect_enableConfirmTitle),
      content: SingleChildScrollView(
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
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.common_cancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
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

class _AtlasUrlDialogResult {
  const _AtlasUrlDialogResult.save(this.url) : reset = false;
  const _AtlasUrlDialogResult.reset() : url = null, reset = true;

  final String? url;
  final bool reset;
}

/// Atlas 节点表自定义地址编辑弹窗：持有独立输入控制器并在就地校验失败时阻止保存。
class _AtlasUrlDialog extends StatefulWidget {
  const _AtlasUrlDialog({this.initialCustomUrl});

  final String? initialCustomUrl;

  @override
  State<_AtlasUrlDialog> createState() => _AtlasUrlDialogState();
}

class _AtlasUrlDialogState extends State<_AtlasUrlDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialCustomUrl ?? '',
  );
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final valid = EdgeSelectConstants.parseValidAtlasUrl(_controller.text);
    if (valid == null) {
      setState(() => _errorText = context.l10n.edgeSelect_atlasUrlInvalid);
      return;
    }
    Navigator.of(context).pop(_AtlasUrlDialogResult.save(valid));
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return AlertDialog(
      title: Text(l10n.edgeSelect_atlasUrlTitle),
      content: TextField(
        controller: _controller,
        autofocus: true,
        keyboardType: TextInputType.url,
        textInputAction: TextInputAction.done,
        onSubmitted: (_) => _submit(),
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
          onPressed: () =>
              Navigator.of(context).pop(const _AtlasUrlDialogResult.reset()),
          child: Text(l10n.common_restoreDefault),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.common_cancel),
        ),
        FilledButton(
          onPressed: _submit,
          child: Text(l10n.common_save),
        ),
      ],
    );
  }
}
