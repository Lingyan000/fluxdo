import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/services.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../../../l10n/s.dart';
import '../../../constants.dart';
import '../../../services/cf_challenge_service.dart';
import '../../../services/network/adapters/core_fallback_service.dart';
import '../../../services/network/adapters/platform_adapter.dart';
import '../../../services/network/cf_channel_trace_probe.dart';
import '../../../services/network/core/net_core_service.dart';
import '../../../services/network/core/network_health_monitor.dart';
import '../../../services/network/doh/network_settings_service.dart';
import '../../../services/network/fingerprint/fingerprint_presets.dart';
import '../../../services/network/proxy/proxy_settings_service.dart';
import '../../../services/network/vpn_auto_toggle_service.dart';
import '../../../services/network/webview/session_compat_activator.dart';
import '../../../services/network/webview/webview_adapter_settings_service.dart';
import '../../../services/toast_service.dart';
import '../../../utils/dialog_utils.dart';
import '../../../widgets/settings/settings_presentation.dart';
import '../../../widgets/settings/settings_tiles.dart';
import 'fingerprint_preset_dialog.dart';
import 'doh_settings_card.dart';
import 'http_proxy_card.dart';
import 'network_connection_overview.dart';
import 'webview_channel_card.dart';

/// 网络状态卡片
///
/// 显示当前生效的网络栈与出站路径。点击状态卡可查看拓扑，
/// 启动失败、自动降级等异常就地给出原因与恢复入口。
class EngineCard extends StatelessWidget {
  const EngineCard({super.key, this.highlightNodeId});

  /// 设置搜索命中拓扑内某个具体配置块（`dns` / `webview` / `core` / `outbound`）时高亮对应节点。
  final String? highlightNodeId;

  @override
  Widget build(BuildContext context) {
    final settings = NetworkSettingsService.instance;
    final webview = WebViewAdapterSettingsService.instance;
    final fallback = CoreFallbackService.instance;

    return AnimatedBuilder(
      animation: Listenable.merge([
        settings.notifier,
        settings.isApplying,
        NetCoreService.instance.statusNotifier,
        ProxySettingsService.instance.notifier,
        webview.notifier,
        webview.effectiveNotifier,
        fallback,
        NetworkHealthMonitor.instance,
        CfChannelTraceProbe.instance.protocolMismatchNotifier,
        CfChannelTraceProbe.instance.exitIpMismatchNotifier,
      ]),
      builder: (context, _) {
        final startFailed =
            settings.lastStartFailed && !settings.isApplying.value;
        final autoFellBack = fallback.hasFallenBack;
        final protocolMismatch =
            CfChannelTraceProbe.instance.protocolMismatchNotifier.value;
        final showProtocolMismatch =
            protocolMismatch != null &&
            !settings.current.webViewSiteTunnelEnabled &&
            !settings.current.allowUncalibratedHttp3 &&
            !settings.webViewUsesCoreMitm;
        final exitIpMismatch =
            CfChannelTraceProbe.instance.exitIpMismatchNotifier.value;
        final showExitIpMismatch =
            exitIpMismatch != null &&
            !webview.effectiveEnabled &&
            !autoFellBack;
        final canRecommendSiteTunnelForExitIp =
            NetworkSettingsService.supportsWebViewSiteTunnel &&
            !settings.current.webViewSiteTunnelEnabled &&
            !settings.webViewUsesCoreMitm;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _ConnectionOverview(
              status: NetCoreService.instance.status,
              applying: settings.isApplying.value || settings.pendingStart,
              highlightNodeId: highlightNodeId,
            ),
            if (startFailed ||
                autoFellBack ||
                webview.sessionFallbackEnabled ||
                showProtocolMismatch ||
                showExitIpMismatch) ...[
              const SizedBox(height: 3),
              SegmentedCardGroup(
                children: [
                  if (startFailed)
                    _StartFailedRow(running: settings.coreService.isRunning),
                  if (autoFellBack && !startFailed) const _FallbackRow(),
                  if (webview.sessionFallbackEnabled) const _SessionCompatRow(),
                  if (showProtocolMismatch)
                    _ProtocolMismatchRow(report: protocolMismatch),
                  if (showExitIpMismatch)
                    _ExitIpMismatchRow(
                      canRecommendSiteTunnel: canRecommendSiteTunnelForExitIp,
                    ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}

/// 每次服务通知都传入完整快照，避免状态卡保留旧的生效信息。
class _ConnectionOverview extends StatelessWidget {
  const _ConnectionOverview({
    required this.status,
    required this.applying,
    this.highlightNodeId,
  });

  final NetCoreStatus status;
  final bool applying;
  final String? highlightNodeId;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final service = NetworkSettingsService.instance;
    final settings = service.current;
    final effective = resolveEffectiveAdapter();
    final fallback = effective.reason == AdapterReason.fallback;
    final health = NetworkHealthMonitor.instance;
    final observed =
        health.problem ?? health.forOrigin(Uri.parse(AppConstants.baseUrl));
    final webview = WebViewAdapterSettingsService.instance;
    final useDoh =
        (!fallback || (webview.effectiveEnabled && status.webViewMitm)) &&
        settings.dohEnabled;
    final server = service.servers
        .where((server) => server.url == settings.selectedServerUrl)
        .firstOrNull;
    final dns = useDoh
        ? '${server?.name ?? Uri.tryParse(settings.selectedServerUrl)?.host ?? "DoH"} · DoH'
        : l10n.networkStatus_dnsSystem;
    // 应急适配器不使用应用代理；其出口由系统决定，不能沿用核心的标签。
    final proxy = ProxySettingsService.instance.current;
    final proxyActive = proxy.isValid;
    final coreOutbound = proxyActive
        ? l10n.networkStatus_proxyApp
        : status.systemProxy
        ? l10n.networkStatus_systemRules
        : l10n.networkStatus_direct;

    final webViewViaCore =
        status.running &&
        (status.webViewMitm || service.webViewSiteTunnelActive);
    final webViewRouteLabel = webview.effectiveEnabled
        ? (webViewViaCore
              ? l10n.networkStatus_webViewCompatViaCore
              : l10n.networkStatus_webViewCompatSystem)
        : status.running && status.webViewMitm
        ? l10n.networkStatus_webViewAllViaCore
        : status.running && service.webViewSiteTunnelActive
        ? l10n.networkStatus_webViewSiteTunnel
        : l10n.networkStatus_systemNetwork;

    final template = _connectionTemplate(context, status);

    return NetworkConnectionOverview(
      phase: applying
          ? ConnectionPhase.applying
          : fallback
          ? ConnectionPhase.fallback
          : effective.reason == AdapterReason.coreWarmingUp
          ? ConnectionPhase.warming
          : ConnectionPhase.running,
      engine: getAdapterDisplayName(effective.type),
      connectivitySummary: applying || fallback || observed == null
          ? null
          : observed.failures > 0
          ? l10n.networkStatus_recentFailure(observed.host, observed.failures)
          : observed.responded
          ? l10n.networkStatus_recentResponse(observed.host)
          : null,
      connectivityFailed: observed != null && observed.failures > 0,
      dns: dns,
      outbound: fallback ? l10n.networkStatus_systemNetwork : coreOutbound,
      proxyLabel: proxyActive
          ? proxy.protocol.displayName
          : l10n.networkMap_bypassed,
      siteTunnelTile: NetworkSettingsService.supportsWebViewSiteTunnel
          ? const WebViewSiteTunnelTile()
          : null,
      webViewOutbound: coreOutbound,
      compatibility: webview.effectiveEnabled,
      webViewViaCore: webViewViaCore,
      webViewRouteLabel: webViewRouteLabel,
      highlightedNodeId: highlightNodeId,
      onRestart: service.restartProxy,
      templateName: template.name,
      templateDetail: template.detail,
      onTemplate: () => _selectTemplate(context),
      onDns: () => _showNodeSettings(
        context,
        l10n.networkSettings_dnsTitle,
        const DohSettingsCard(),
      ),
      onProxy: () => _showNodeSettings(
        context,
        l10n.networkStatus_proxyApp,
        const HttpProxyCard(),
      ),
      onCompatibility: () => showWebViewChannelSettings(context),
    );
  }
}

/// 高级设置中的独立入口与拓扑节点共用模板名称和选择流程。
class ConnectionTemplateTile extends StatelessWidget {
  const ConnectionTemplateTile({super.key});

  @override
  Widget build(BuildContext context) {
    final service = NetworkSettingsService.instance;
    final core = NetCoreService.instance;
    return AnimatedBuilder(
      animation: Listenable.merge([
        service.notifier,
        service.isApplying,
        core.statusNotifier,
      ]),
      builder: (context, _) {
        final l10n = context.l10n;
        final applying = service.isApplying.value || service.pendingStart;
        return SettingsActionTile(
          title: l10n.networkStatus_template,
          description: l10n.fingerprintPreset_scope,
          value: applying
              ? l10n.networkStatus_applying
              : _connectionTemplate(context, core.status).name,
          enabled: !applying,
          onTap: () => _selectTemplate(context),
        );
      },
    );
  }
}

({String name, String detail}) _connectionTemplate(
  BuildContext context,
  NetCoreStatus status,
) {
  final l10n = context.l10n;
  final active =
      FingerprintPreset.labelFor(status.templatePreset) ??
      switch (status.templateSource) {
        'sampled' => l10n.fingerprintPreset_sampled,
        'cached' => l10n.fingerprintPreset_cached,
        _ => l10n.fingerprintPreset_standard,
      };
  final selected = FingerprintPreset.labelFor(
    NetworkSettingsService.instance.current.fingerprintPreset,
  );
  return (
    name:
        selected ??
        (status.running
            ? '${l10n.fingerprintPreset_auto} · $active'
            : l10n.fingerprintPreset_auto),
    detail: status.running
        ? l10n.fingerprintPreset_active(active)
        : l10n.networkStatus_fallbackScope,
  );
}

Future<void> _selectTemplate(BuildContext context) async {
  final service = NetworkSettingsService.instance;
  final l10n = context.l10n;
  final result = await showAppDialog<String>(
    context: context,
    builder: (_) =>
        FingerprintPresetDialog(selected: service.current.fingerprintPreset),
  );
  if (result == null) return;
  try {
    await service.setFingerprintPreset(result);
  } catch (_) {
    ToastService.showError(l10n.fingerprintPreset_saveFailed);
  }
}

/// 按核心实际运行状态区分首次启动失败和重配置失败。
class _StartFailedRow extends StatelessWidget {
  const _StartFailedRow({required this.running});

  final bool running;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final settings = NetworkSettingsService.instance;
    final failure = settings.lastStartFailure;
    final error = failure == null
        ? settings.coreService.lastError
        : _failureDetails(l10n, failure);
    final message = running
        ? l10n.networkStatus_reconfigureFailed
        : l10n.networkStatus_startFailed;
    return _NoticeRow(
      icon: AppIcons.error,
      isError: true,
      message: message,
      actions: [
        if (error != null)
          TextButton(
            onPressed: () => showAppDialog<void>(
              context: context,
              builder: (dialogContext) => AlertDialog(
                title: Text(message),
                content: SingleChildScrollView(child: SelectableText(error)),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(dialogContext),
                    child: Text(l10n.common_close),
                  ),
                  TextButton(
                    onPressed: () => _copy(error),
                    child: Text(l10n.common_copy),
                  ),
                ],
              ),
            ),
            child: Text(l10n.common_details),
          ),
        TextButton(
          onPressed: settings.lastFailureFromVpn
              ? VpnAutoToggleService.instance.retrySwitch
              : settings.restartProxy,
          child: Text(l10n.common_retry),
        ),
      ],
    );
  }
}

String _failureDetails(AppLocalizations l10n, NetCoreStartFailure failure) {
  final reason = switch (failure.kind) {
    NetCoreStartFailureKind.invalidConfig =>
      l10n.networkStatus_startInvalidConfig,
    NetCoreStartFailureKind.staleHost => l10n.networkStatus_startStaleHost,
    NetCoreStartFailureKind.unknownPreset =>
      l10n.networkStatus_startUnknownPreset,
    NetCoreStartFailureKind.resolver => l10n.networkStatus_startResolver,
    NetCoreStartFailureKind.incompleteCa =>
      l10n.networkStatus_startIncompleteCa,
    NetCoreStartFailureKind.invalidCa => l10n.networkStatus_startInvalidCa,
    NetCoreStartFailureKind.probe => l10n.networkStatus_startProbe,
    NetCoreStartFailureKind.portInUse => l10n.networkStatus_startPortInUse,
    NetCoreStartFailureKind.permissionDenied =>
      l10n.networkStatus_startPermissionDenied,
    NetCoreStartFailureKind.listen => l10n.networkStatus_startListen,
    NetCoreStartFailureKind.internal => l10n.networkStatus_startInternal,
  };
  return [
    reason,
    if (failure.retryable) l10n.networkStatus_startRetry,
    '',
    '${failure.stage.name} / ${failure.kind.name} (${failure.code})',
  ].join('\n');
}

/// 运行中自动降级到应急路径：查看原因、重置。
class _FallbackRow extends StatelessWidget {
  const _FallbackRow();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final service = CoreFallbackService.instance;
    final reason = service.fallbackReason;
    return _NoticeRow(
      icon: AppIcons.about,
      isError: true,
      message: l10n.networkAdapter_autoFallbackDesc,
      actions: [
        if (reason != null)
          TextButton(
            onPressed: () => _showReason(context, reason),
            child: Text(l10n.networkAdapter_viewReason),
          ),
        TextButton(
          onPressed: () => _confirmReset(context, service),
          child: Text(l10n.networkAdapter_resetFallback),
        ),
      ],
    );
  }

  Future<void> _showReason(BuildContext context, String reason) async {
    await showAppDialog(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.networkAdapter_degradeReason),
        content: SingleChildScrollView(
          child: SelectableText(
            reason,
            style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(dialogContext.l10n.common_close),
          ),
          FilledButton(
            onPressed: () => _copy(reason),
            child: Text(dialogContext.l10n.common_copy),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmReset(
    BuildContext context,
    CoreFallbackService service,
  ) async {
    final confirm = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(dialogContext.l10n.networkAdapter_resetFallback),
        content: Text(dialogContext.l10n.networkAdapter_resetFallbackDesc),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(dialogContext.l10n.common_cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(dialogContext.l10n.common_reset),
          ),
        ],
      ),
    );
    if (confirm == true) {
      await service.reset();
      ToastService.showSuccess(S.current.networkAdapter_resetSuccess);
    }
  }
}

/// CF 恢复期间临时开启的兼容模式（本次会话有效）。
class _SessionCompatRow extends StatelessWidget {
  const _SessionCompatRow();

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    return _NoticeRow(
      icon: AppIcons.routeSplit,
      message: l10n.cf_sessionCompatEnabled,
      actions: [
        TextButton(
          onPressed:
              WebViewAdapterSettingsService.instance.disableSessionFallback,
          child: Text(l10n.cf_sessionCompatDisable),
        ),
      ],
    );
  }
}

/// 检测到 Core 与 WebView 通道协议不一致时的提示行。
class _ProtocolMismatchRow extends StatelessWidget {
  const _ProtocolMismatchRow({required this.report});

  final CfChannelTraceReport report;

  Future<void> _confirmForceHttp3(BuildContext context) async {
    final l10n = context.l10n;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(l10n.cf_protocolMismatchForceH3ConfirmTitle),
        content: Text(l10n.cf_protocolMismatchForceH3ConfirmDesc),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.common_cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.cf_protocolMismatchForceH3Action),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    await NetworkSettingsService.instance.setAllowUncalibratedHttp3(true);
    CfChannelTraceProbe.instance.clearProtocolMismatch();
    CfChallengeService().resetCooldown();
    final webview = WebViewAdapterSettingsService.instance;
    if (webview.sessionFallbackEnabled) {
      webview.disableSessionFallback();
    }
    ToastService.showSuccess(S.current.cf_protocolMismatchForceH3Enabled);
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    final supportsSiteTunnel = NetworkSettingsService.supportsWebViewSiteTunnel;
    return _NoticeRow(
      icon: AppIcons.swap,
      message: l10n.cf_protocolMismatchHint(
        report.core.http ?? 'http/2',
        report.webview.http ?? 'http/3',
      ),
      actions: [
        // 弱化备选：允许用户显式在无模板场景强制尝试 HTTP/3（带二次确认）
        TextButton(
          style: TextButton.styleFrom(foregroundColor: muted),
          onPressed: () => _confirmForceHttp3(context),
          child: Text(l10n.cf_protocolMismatchForceH3Action),
        ),
        if (supportsSiteTunnel)
          TextButton(
            onPressed: enableSiteTunnelFromNotice,
            child: Text(l10n.cf_protocolMismatchEnableAction),
          ),
      ],
    );
  }
}

/// 检测到 Core 与 WebView 出口 IP 不一致时的提示行。
class _ExitIpMismatchRow extends StatelessWidget {
  const _ExitIpMismatchRow({required this.canRecommendSiteTunnel});

  final bool canRecommendSiteTunnel;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final muted = Theme.of(context).colorScheme.onSurfaceVariant;
    return _NoticeRow(
      icon: canRecommendSiteTunnel ? AppIcons.swap : AppIcons.routeSplit,
      message: canRecommendSiteTunnel
          ? l10n.cf_exitIpMismatchUseSiteTunnelHint
          : l10n.cf_exitIpMismatchHint,
      actions: [
        if (canRecommendSiteTunnel) ...[
          TextButton(
            style: TextButton.styleFrom(foregroundColor: muted),
            onPressed: () async {
              await enableSessionCompatFromExitIpNotice(context: context);
            },
            child: Text(l10n.cf_exitIpMismatchEnableCompatAction),
          ),
          TextButton(
            onPressed: enableSiteTunnelFromNotice,
            child: Text(l10n.cf_exitIpMismatchEnableSiteTunnelAction),
          ),
        ] else
          TextButton(
            onPressed: () async {
              await enableSessionCompatFromExitIpNotice(context: context);
            },
            child: Text(l10n.cf_exitIpMismatchEnableCompatAction),
          ),
      ],
    );
  }
}

/// 卡片内的提示行：图标 + 说明（可带详情）+ 操作按钮。
class _NoticeRow extends StatelessWidget {
  const _NoticeRow({
    required this.icon,
    required this.message,
    this.isError = false,
    this.actions = const [],
  });

  final AppIconSpec icon;
  final String message;
  final bool isError;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final accent = isError ? colors.error : colors.tertiary;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                AppIcon(icon, size: 18, color: accent),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        message,
                        style: theme.textTheme.bodyMedium?.copyWith(
                          color: accent,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (actions.isNotEmpty)
            Align(
              alignment: Alignment.centerRight,
              child: Wrap(spacing: 4, children: actions),
            ),
        ],
      ),
    );
  }
}

void _copy(String text) {
  Clipboard.setData(ClipboardData(text: text));
  ToastService.showSuccess(S.current.common_copiedToClipboard);
}

/// 配置复用原有控件与保存流程；小屏底部面板，大屏居中面板。
Future<void> _showNodeSettings(
  BuildContext context,
  String title,
  Widget child,
) => SettingsPresentation.showPanel<void>(
  context: context,
  title: title,
  builder: (_) => SingleChildScrollView(child: child),
);
