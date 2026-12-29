import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/app_localizations.dart';
import '../../../theme/app_colors.dart';
import '../../../widgets/settings/settings_tiles.dart';
import 'network_setting_rows.dart';
import 'network_status_banner.dart';

enum ConnectionPhase {
  running,
  warming,
  applying,
  fallback;

  String label(AppLocalizations l) => switch (this) {
    running => l.networkStatus_running,
    warming => l.networkStatus_warming,
    applying => l.networkStatus_applying,
    fallback => l.networkStatus_backup,
  };

  Color dotColor(BuildContext context) => switch (this) {
    running => context.appColors.green,
    fallback => FluxTheme.of(context).colorScheme.error,
    _ => context.emphasis.accent,
  };
}

/// 连接详情只展示当前快照，各项共用设置页的配置入口。
class NetworkConnectionOverview extends StatefulWidget {
  const NetworkConnectionOverview({
    super.key,
    required this.phase,
    required this.engine,
    required this.dns,
    required this.outbound,
    required this.webViewOutbound,
    required this.compatibility,
    required this.webViewViaCore,
    required this.templateName,
    required this.templateDetail,
    required this.onTemplate,
    required this.onDns,
    required this.onProxy,
    required this.onCompatibility,
    required this.onRestart,
    this.webViewRouteLabel,
    this.connectivitySummary,
    this.connectivityFailed = false,
  });

  final ConnectionPhase phase;
  final String? connectivitySummary;
  final bool connectivityFailed;
  final String engine, dns, outbound, webViewOutbound;
  final String? webViewRouteLabel;
  final String templateName, templateDetail;
  final bool compatibility, webViewViaCore;
  final VoidCallback onTemplate, onDns, onProxy, onCompatibility;
  final FutureOr<void> Function() onRestart;

  @override
  State<NetworkConnectionOverview> createState() =>
      _NetworkConnectionOverviewState();
}

class _NetworkConnectionOverviewState extends State<NetworkConnectionOverview> {
  bool _restarting = false;

  Future<void> _restart() async {
    if (_restarting || widget.phase == ConnectionPhase.applying) return;
    setState(() => _restarting = true);
    try {
      await widget.onRestart();
    } finally {
      if (mounted) setState(() => _restarting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = Translations.of(context);
    final applying = _restarting || widget.phase == ConnectionPhase.applying;
    final fallback = widget.phase == ConnectionPhase.fallback;
    final summary = fallback ? widget.engine : widget.connectivitySummary;

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            NetworkStatusBanner(
              title: _restarting
                  ? l.networkMap_restarting
                  : widget.phase.label(l),
              dotColor: applying
                  ? context.emphasis.accent
                  : widget.phase.dotColor(context),
              summary: applying || widget.connectivityFailed ? null : summary,
              connectivity: applying ? null : widget.connectivitySummary,
              failed: widget.connectivityFailed,
              actions: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!applying)
                    SettingsHelpAction(
                      title: l.networkMap_title,
                      data: networkHelp([
                        (l.networkStatus_template, widget.templateDetail),
                        (l.networkSettings_dnsTitle, l.networkStatus_dnsScope),
                        (
                          l.networkMap_outbound,
                          fallback
                              ? l.networkStatus_fallbackScope
                              : l.networkStatus_routeNote,
                        ),
                        (
                          l.networkTools_channelWebView,
                          l.networkStatus_splitNote,
                        ),
                      ]),
                    ),
                  FluxIconButton(
                    variant: FluxButtonVariant.tonal,
                    label: l.networkStatus_restart,
                    onPressed: applying ? null : _restart,
                    icon: AppIcon(AppIcons.reload, size: 20),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            // 重启时保留列表占位，隐藏尚未生效的路径及其操作。
            Stack(
              alignment: Alignment.center,
              children: [
                if (!applying || _restarting)
                  Visibility(
                    visible: !_restarting,
                    maintainState: true,
                    maintainAnimation: true,
                    maintainSize: true,
                    child: _settings(l, fallback),
                  ),
                if (applying) Text(l.networkStatus_updatingRoutes),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _settings(AppLocalizations l, bool fallback) {
    final webViewLabel =
        widget.webViewRouteLabel ??
        (widget.compatibility
            ? (widget.webViewViaCore
                  ? l.networkStatus_webViewViaCore
                  : l.networkStatus_systemNetwork)
            : l.networkMap_bypassed);
    return FluxListGroup(
      animateChanges: false,
      children: [
        SettingsActionTile(
          key: const ValueKey('network-detail-core'),
          title: l.networkStatus_template,
          value: widget.templateName,
          onTap: widget.onTemplate,
        ),
        SettingsActionTile(
          key: const ValueKey('network-detail-dns'),
          title: l.networkSettings_dnsTitle,
          value: widget.dns,
          onTap: widget.onDns,
        ),
        SettingsActionTile(
          key: const ValueKey('network-detail-outbound'),
          title: l.networkMap_outbound,
          value: widget.outbound,
          onTap: widget.onProxy,
        ),
        SettingsActionTile(
          key: const ValueKey('network-detail-webview'),
          title: l.networkTools_channelWebView,
          // 应用回退到系统网络后，内置浏览器仍可能单独使用核心的出口。
          value: fallback && widget.webViewViaCore
              ? '$webViewLabel · ${widget.webViewOutbound}'
              : webViewLabel,
          onTap: widget.onCompatibility,
        ),
      ],
    );
  }
}
