import 'dart:async';
import 'dart:convert';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../constants.dart';
import '../../widgets/settings/settings_presentation.dart';
import '../../l10n/s.dart';
import '../../services/network/adapters/platform_adapter.dart';
import '../../services/network/cf_channel_trace_probe.dart';
import '../../services/network/core/net_core_service.dart';
import '../../services/network/doh/network_settings_service.dart';
import '../../services/network/fingerprint/fingerprint_presets.dart';
import '../../services/network/proxy/proxy_settings_service.dart';
import '../../services/network/system_proxy_service.dart';
import '../../services/network/vpn_auto_toggle_service.dart';
import '../../services/network/webview/session_compat_activator.dart';
import '../../services/network/webview/webview_adapter_settings_service.dart';
import '../../services/toast_service.dart';
import '../../utils/time_utils.dart';
import 'widgets/network_surface_widgets.dart';

/// 独立网络诊断工具页：双通道出口一致性检测 + 本机网络信息快照。
///
/// 界面本地直接展示明文出口 IP 便于排障；复制诊断报告与日志落盘均严格脱敏为 `ipHash`。
class NetworkDiagnosticsPage extends StatefulWidget {
  const NetworkDiagnosticsPage({super.key, this.autoRunExitCheck = false});

  final bool autoRunExitCheck;

  @override
  State<NetworkDiagnosticsPage> createState() => _NetworkDiagnosticsPageState();
}

class _NetworkDiagnosticsPageState extends State<NetworkDiagnosticsPage> {
  bool _probing = false;
  String _userAgent = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(_refreshInfo());
      if (widget.autoRunExitCheck) {
        unawaited(_runProbe());
      }
    });
  }

  Future<void> _refreshInfo() async {
    NetCoreService.instance.refreshStatus();
    SystemProxyService.instance.refresh();
    await NetworkSettingsService.instance.refreshDnsCacheStats();
    final ua = await AppConstants.getUserAgent();
    if (mounted) setState(() => _userAgent = ua);
  }

  Future<void> _runProbe() async {
    if (_probing) return;
    setState(() => _probing = true);
    try {
      await CfChannelTraceProbe.instance.probeManually();
    } finally {
      if (mounted) setState(() => _probing = false);
    }
  }

  Future<void> _resetAndRecheck() async {
    if (_probing) return;
    NetCoreService.instance.resetConnections(
      reason: '诊断页重置连接重测',
      clearRouteHistory: true,
    );
    await _runProbe();
  }

  static String _sanitizeProxyUrl(String raw) {
    final parsed = Uri.tryParse(raw);
    if (parsed == null || parsed.host.isEmpty) return raw;
    final port = parsed.hasPort ? ':${parsed.port}' : '';
    final scheme = parsed.scheme.isNotEmpty ? '${parsed.scheme}://' : '';
    return '$scheme${parsed.host}$port';
  }

  List<({String k, String v, String sanitized})> _buildNetworkInfoRows(
    BuildContext context,
  ) {
    final l10n = context.l10n;
    final core = NetCoreService.instance;
    final status = core.status;
    final settings = NetworkSettingsService.instance;
    final current = settings.current;
    final proxy = ProxySettingsService.instance.current;
    final vpn = VpnAutoToggleService.instance;
    final effective = resolveEffectiveAdapter();
    final snapshot =
        CfChannelTraceProbe.instance.lastDisplaySnapshotNotifier.value;

    final sysProxyUrl = SystemProxyService.instance.effectiveProxyUrl;
    final sysProxyText = sysProxyUrl != null
        ? _sanitizeProxyUrl(sysProxyUrl)
        : status.systemProxy
        ? l10n.networkTools_infoDetected
        : l10n.networkTools_infoNone;
    final appProxyText = proxy.isValid
        ? '${proxy.protocol.displayName} ${proxy.host}:${proxy.port}'
        : l10n.networkTools_infoNotConfigured;
    final webViewViaCore =
        status.running &&
        (status.webViewMitm || settings.webViewSiteTunnelActive);
    final loopbackText = status.running && status.port != null
        ? '127.0.0.1:${status.port}（${webViewViaCore ? l10n.networkCenter_loopbackTunnelNote : l10n.networkCenter_loopbackDirectNote}）'
        : l10n.networkService_notRunning;
    final dohServer = settings.servers
        .where((s) => s.url == current.selectedServerUrl)
        .firstOrNull;
    final dohText = current.dohEnabled
        ? '${dohServer?.name ?? 'DoH'} · DNS ${settings.dnsCacheEntryCount}'
        : '${l10n.networkStatus_dnsSystem} · DNS ${settings.dnsCacheEntryCount}';
    final templateLabel =
        FingerprintPreset.labelFor(status.templatePreset) ??
        FingerprintPreset.labelFor(current.fingerprintPreset) ??
        l10n.fingerprintPreset_auto;
    final localExit = snapshot == null
        ? '—'
        : [
            if (snapshot.coreRawIp != null) snapshot.coreRawIp!,
            if (snapshot.report.core.colo != null) snapshot.report.core.colo!,
            if (snapshot.report.core.http != null) snapshot.report.core.http!,
          ].join(' · ');
    final sanitizedExit = snapshot == null
        ? '—'
        : [
            if (snapshot.report.core.ipHash != null)
              'ipHash=${snapshot.report.core.ipHash!}',
            if (snapshot.report.core.colo != null) snapshot.report.core.colo!,
            if (snapshot.report.core.http != null) snapshot.report.core.http!,
          ].join(' · ');

    return <({String k, String v, String sanitized})>[
      (
        k: l10n.networkTools_infoAdapter,
        v: getAdapterDisplayName(effective.type),
        sanitized: getAdapterDisplayName(effective.type),
      ),
      (
        k: l10n.networkTools_infoWebViewRoute,
        v: resolveWebViewRouteLabel(context),
        sanitized: resolveWebViewRouteLabel(context),
      ),
      (
        k: l10n.networkTools_infoAppProxy,
        v: appProxyText,
        sanitized: appProxyText,
      ),
      (
        k: l10n.networkTools_infoSystemProxy,
        v: sysProxyText,
        sanitized: sysProxyText,
      ),
      (
        k: l10n.networkTools_infoVpn,
        v: vpn.vpnActive
            ? l10n.vpnToggle_connected
            : l10n.vpnToggle_disconnected,
        sanitized: vpn.vpnActive
            ? l10n.vpnToggle_connected
            : l10n.vpnToggle_disconnected,
      ),
      (k: l10n.networkTools_infoDohEch, v: dohText, sanitized: dohText),
      (
        k: l10n.networkStatus_template,
        v: templateLabel,
        sanitized: templateLabel,
      ),
      (k: l10n.networkTools_fieldIp, v: localExit, sanitized: sanitizedExit),
      (
        k: l10n.networkCenter_loopbackLabel,
        v: loopbackText,
        sanitized: loopbackText,
      ),
      if (_userAgent.isNotEmpty)
        (k: l10n.networkTools_infoUa, v: _userAgent, sanitized: _userAgent),
    ];
  }

  /// 统一复制脱敏诊断报告（合并本机网络信息与最近一次出口一致性检测快照）。
  void _copyUnifiedSanitizedReport(BuildContext context) {
    final rows = _buildNetworkInfoRows(context);
    final snapshot =
        CfChannelTraceProbe.instance.lastDisplaySnapshotNotifier.value;
    final buf = StringBuffer();
    for (final r in rows) {
      buf.writeln('${r.k}: ${r.sanitized}');
    }
    if (snapshot != null) {
      final tracePayload = {
        'measuredAt': snapshot.measuredAt.toUtc().toIso8601String(),
        'coreLatencyMs': snapshot.coreLatencyMs,
        'webViewLatencyMs': snapshot.webViewLatencyMs,
        ...snapshot.report.toJson(),
      };
      buf
        ..writeln()
        ..writeln('[ExitTrace]')
        ..writeln(const JsonEncoder.withIndent('  ').convert(tracePayload));
    }
    Clipboard.setData(ClipboardData(text: buf.toString().trim()));
    ToastService.showSuccess(S.current.common_copiedToClipboard);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final core = NetCoreService.instance;
    final settings = NetworkSettingsService.instance;
    final proxy = ProxySettingsService.instance;
    final webview = WebViewAdapterSettingsService.instance;
    final vpn = VpnAutoToggleService.instance;
    final probe = CfChannelTraceProbe.instance;

    return Scaffold(
      appBar: SettingsPresentation.appBar(
        context,
        title: l10n.networkHub_toolsTitle,
        actions: [
          IconButton(
            tooltip: l10n.networkTools_copySanitized,
            onPressed: () => _copyUnifiedSanitizedReport(context),
            icon: AppIcon(AppIcons.copy, size: 20),
          ),
          IconButton(
            tooltip: l10n.common_refresh,
            onPressed: _refreshInfo,
            icon: AppIcon(AppIcons.reload, size: 20),
          ),
        ],
      ),
      body: SafeArea(
        top: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: AnimatedBuilder(
              animation: Listenable.merge([
                core.statusNotifier,
                settings.notifier,
                settings.dnsCacheStatsNotifier,
                proxy.notifier,
                webview.effectiveNotifier,
                vpn.enabledNotifier,
                vpn.vpnActiveNotifier,
                probe.lastDisplaySnapshotNotifier,
                probe.exitIpMismatchNotifier,
                probe.protocolMismatchNotifier,
              ]),
              builder: (context, _) {
                return ListView(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
                  children: [
                    _buildExitCheckCard(context),
                    const SizedBox(height: 12),
                    _buildNetworkInfoCard(context),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildExitCheckCard(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final probe = CfChannelTraceProbe.instance;
    final settings = NetworkSettingsService.instance;
    final webview = WebViewAdapterSettingsService.instance;

    final snapshot = probe.lastDisplaySnapshotNotifier.value;
    final report =
        snapshot?.report ??
        probe.exitIpMismatchNotifier.value ??
        probe.protocolMismatchNotifier.value;
    final hasExitMismatch = report?.hasExitIpMismatch ?? false;
    final hasProtocolMismatch = report?.hasHttpProtocolMismatch ?? false;
    final failed = report != null && (!report.core.ok || !report.webview.ok);
    final hasAlert = hasExitMismatch || hasProtocolMismatch || failed;

    final canRecommendSiteTunnel =
        NetworkSettingsService.supportsWebViewSiteTunnel &&
        !settings.current.webViewSiteTunnelEnabled &&
        !settings.webViewUsesCoreMitm;

    final subtitle = report == null
        ? l10n.networkTools_exitCheckDesc
        : failed
        ? l10n.networkTools_exitFailed
        : hasExitMismatch
        ? (canRecommendSiteTunnel
              ? l10n.cf_exitIpMismatchUseSiteTunnelHint
              : l10n.cf_exitIpMismatchHint)
        : hasProtocolMismatch
        ? l10n.cf_protocolMismatchHint(
            report.core.http ?? 'h2',
            report.webview.http ?? 'h3',
          )
        : l10n.networkTools_exitMatch;

    return NetworkSurfaceCard(
      tone: hasExitMismatch || failed
          ? NetworkTone.error
          : hasProtocolMismatch
          ? NetworkTone.warning
          : NetworkTone.neutral,
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              NetworkIconBadge(
                icon: hasAlert
                    ? AppIcons.warning
                    : report != null
                    ? AppIcons.checkCircle
                    : AppIcons.diagnose,
                tone: hasExitMismatch || failed
                    ? NetworkTone.error
                    : hasProtocolMismatch
                    ? NetworkTone.warning
                    : report != null
                    ? NetworkTone.success
                    : NetworkTone.primary,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.networkTools_exitCheckTitle,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: hasAlert
                            ? (hasProtocolMismatch
                                  ? colors.tertiary
                                  : colors.error)
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              NetworkCompactAction(
                primary: report == null,
                label: _probing
                    ? l10n.networkTools_checking
                    : report == null
                    ? l10n.networkTools_runCheck
                    : l10n.networkTools_recheck,
                onPressed: _probing ? null : _runProbe,
              ),
            ],
          ),
          if (_probing) ...[
            const SizedBox(height: 10),
            ClipRRect(
              borderRadius: context.shapes.borderRadius(4),
              child: const LinearProgressIndicator(minHeight: 3),
            ),
          ],
          if (report != null) ...[
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                final wide = constraints.maxWidth >= 460;
                final coreBox = _ChannelPanel(
                  title: l10n.networkTools_channelCore,
                  summary: report.core,
                  rawIp: snapshot?.coreRawIp,
                  latencyMs: snapshot?.coreLatencyMs,
                  warnIp: hasExitMismatch,
                  warnProto: hasProtocolMismatch,
                );
                final webBox = _ChannelPanel(
                  title: l10n.networkTools_channelWebView,
                  summary: report.webview,
                  rawIp: snapshot?.webViewRawIp,
                  latencyMs: snapshot?.webViewLatencyMs,
                  warnIp: hasExitMismatch,
                  warnProto: hasProtocolMismatch,
                );
                if (wide) {
                  return Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(child: coreBox),
                      const SizedBox(width: 8),
                      Expanded(child: webBox),
                    ],
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    coreBox,
                    const SizedBox(height: 8),
                    webBox,
                  ],
                );
              },
            ),
            if (hasAlert) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if ((hasExitMismatch || hasProtocolMismatch) &&
                      canRecommendSiteTunnel)
                    NetworkCompactAction(
                      primary: true,
                      label: l10n.cf_exitIpMismatchEnableSiteTunnelAction,
                      onPressed: () async {
                        final ok = await enableSiteTunnelFromNotice();
                        if (ok && mounted) await _runProbe();
                      },
                    ),
                  NetworkCompactAction(
                    icon: AppIcons.reload,
                    label: l10n.networkTools_resetAndRecheck,
                    onPressed: _probing ? null : _resetAndRecheck,
                  ),
                  if (hasExitMismatch && !webview.effectiveEnabled)
                    NetworkCompactAction(
                      danger: true,
                      label: l10n.cf_exitIpMismatchEnableCompatAction,
                      onPressed: () async {
                        await enableSessionCompatFromExitIpNotice(
                          context: context,
                        );
                      },
                    ),
                ],
              ),
            ],
            const SizedBox(height: 10),
            Text(
              snapshot != null
                  ? '${l10n.networkTools_ipLocalOnlyNote} · '
                        '${TimeUtils.formatDetailTime(snapshot.measuredAt)}'
                  : l10n.networkTools_ipLocalOnlyNote,
              style: theme.textTheme.labelSmall?.copyWith(
                color: colors.onSurfaceVariant,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildNetworkInfoCard(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final rows = _buildNetworkInfoRows(context);

    return NetworkSurfaceCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              NetworkIconBadge(icon: AppIcons.about),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.networkTools_infoTitle,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      l10n.networkTools_infoDesc,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          for (final r in rows)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    width: 118,
                    child: Text(
                      r.k,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SelectableText(
                      r.v,
                      style: theme.textTheme.bodySmall?.copyWith(
                        fontFamily: 'monospace',
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

class _ChannelPanel extends StatelessWidget {
  const _ChannelPanel({
    required this.title,
    required this.summary,
    required this.rawIp,
    required this.latencyMs,
    required this.warnIp,
    required this.warnProto,
  });

  final String title;
  final CfTraceChannelSummary summary;
  final String? rawIp;
  final int? latencyMs;
  final bool warnIp;
  final bool warnProto;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final statusLabel = summary.ok
        ? '${summary.statusCode ?? 200}${latencyMs != null ? ' · ${latencyMs}ms' : ''}'
        : (summary.errorType ?? 'ERR');

    return NetworkInsetPanel(
      padding: const EdgeInsets.all(11),
      radius: 13,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  title,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              NetworkStatusPill(
                label: statusLabel,
                tone: summary.ok ? NetworkTone.success : NetworkTone.error,
                showDot: false,
              ),
            ],
          ),
          const SizedBox(height: 6),
          SelectableText(
            rawIp ?? (summary.ipHash ?? '—'),
            style: theme.textTheme.titleSmall?.copyWith(
              fontFamily: 'monospace',
              fontFeatures: const [FontFeature.tabularFigures()],
              fontWeight: FontWeight.w700,
              color: warnIp ? colors.error : colors.onSurface,
            ),
          ),
          const SizedBox(height: 6),
          Wrap(
            spacing: 6,
            runSpacing: 5,
            children: [
              if (summary.colo != null)
                _InfoBadge('${l10n.networkTools_fieldColo} ${summary.colo!}'),
              if (summary.http != null)
                _InfoBadge(summary.http!, warn: warnProto),
              if (summary.tls != null) _InfoBadge(summary.tls!),
              if (summary.kex != null) _InfoBadge(summary.kex!),
            ],
          ),
        ],
      ),
    );
  }
}

class _InfoBadge extends StatelessWidget {
  const _InfoBadge(this.text, {this.warn = false});

  final String text;
  final bool warn;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: ShapeDecoration(
        color: warn
            ? colors.errorContainer.withValues(alpha: 0.7)
            : colors.surfaceContainerHighest.withValues(alpha: 0.55),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(6),
        ),
      ),
      child: Text(
        text,
        style: theme.textTheme.labelSmall?.copyWith(
          fontFamily: 'monospace',
          fontSize: 11,
          color: warn ? colors.error : colors.onSurfaceVariant,
        ),
      ),
    );
  }
}
