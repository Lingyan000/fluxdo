import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../pages/network_settings_page/network_connections_page.dart';
import '../../pages/network_settings_page/network_diagnostics_page.dart';
import '../../pages/network_settings_page/widgets/cf_verify_card.dart';
import '../../pages/network_settings_page/widgets/debug_tools_card.dart';
import '../../pages/network_settings_page/widgets/edge_select_card.dart';
import '../../pages/network_settings_page/widgets/engine_card.dart';
import '../../pages/network_settings_page/widgets/eruda_card.dart';
import '../../pages/network_settings_page/widgets/protocol_advanced_card.dart';
import '../../pages/network_settings_page/widgets/rate_limit_card.dart';
import '../../pages/network_settings_page/widgets/vpn_auto_toggle_card.dart';
import '../../pages/network_settings_page/widgets/webview_channel_card.dart';
import '../../services/network/doh/network_settings_service.dart';
import '../settings_catalog.g.dart' as settings;
import '../settings_model.dart';

/// 将全局设置搜索命中的具体节点 ID 映射到 [EngineCard] 拓扑图中的节点标识。
String? networkTopologyNodeForSetting(String? id) {
  return switch (id) {
    'doh' => 'dns',
    'webviewChannel' => 'webview',
    'httpProxy' => 'outbound',
    'fingerprintPreset' => 'core',
    _ => null,
  };
}

/// 网络设置数据声明（由 SettingsGroupPage 渲染）。
List<SettingsGroup> buildNetworkGroups(
  BuildContext context, {
  String? highlightNodeId,
}) {
  final l10n = context.l10n;
  return [
    // 概览自带连接分组标题，状态卡放在最前面。
    SettingsGroup(
      title: '',
      icon: AppIcons.network,
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'engine',
          title: l10n.networkSettings_status,
          subtitle:
              'DNS · DoH · ECH · ${l10n.httpProxy_title} · ${l10n.webviewAdapter_title}',
          searchTerms: [
            l10n.networkSettings_connectionGroup,
            l10n.networkSettings_dnsTitle,
            l10n.networkStatus_proxyApp,
            l10n.webviewAdapter_siteTunnelTitle,
          ],
          builder: (context, ref) =>
              EngineCard(highlightNodeId: highlightNodeId),
        ),
      ],
    ),

    SettingsGroup(
      title: l10n.networkSettings_optimization,
      icon: AppIcons.speed,
      items: [
        CustomModel(
          id: EdgeSelectCard.settingId,
          title: l10n.edgeSelect_title,
          subtitle: l10n.edgeSelect_desc,
          searchTerms: [
            l10n.edgeSelect_configTitle,
            l10n.edgeSelect_atlasTitle,
            l10n.edgeSelect_atlasUrlTitle,
            l10n.edgeSelect_communityTitle,
            l10n.edgeSelect_reselect,
          ],
          builder: (context, ref) => const EdgeSelectCard(),
        ),
        CustomModel(
          id: 'vpnAutoToggle',
          title: l10n.vpnToggle_title,
          subtitle: l10n.vpnToggle_subtitle,
          searchTerms: [l10n.vpnToggle_detectionMode],
          builder: (context, ref) => const VpnAutoToggleCard(),
        ),
      ],
    ),

    // 高级
    SettingsGroup(
      title: l10n.networkSettings_advanced,
      icon: AppIcons.tune,
      items: [
        CustomModel(
          id: 'rateLimit',
          title: l10n.networkSettings_rateLimitTitle,
          subtitle: l10n.networkSettings_rateLimitSubtitle,
          builder: (context, ref) => const RateLimitCard(),
        ),
        CustomModel(
          id: 'ipPreference',
          title: l10n.networkSettings_ipProtocol,
          subtitle:
              '${l10n.networkSettings_ipAuto} · ${l10n.networkSettings_ipV4} · ${l10n.networkSettings_ipV6}',
          builder: (context, ref) => const IpPreferenceCard(),
        ),
        CustomModel(
          id: 'forceHttp3',
          title: l10n.networkCore_forceHttp3Title,
          subtitle: l10n.networkCore_forceHttp3Desc,
          builder: (context, ref) => const ProtocolAdvancedCard(),
        ),
        CustomModel(
          id: 'fingerprintPreset',
          title: l10n.networkStatus_template,
          subtitle: l10n.fingerprintPreset_title,
          builder: (context, ref) => const ConnectionTemplateTile(),
        ),
        if (NetworkSettingsService.supportsWebViewSiteTunnel)
          CustomModel(
            id: 'webviewCompatibility',
            title: l10n.webviewAdapter_title,
            subtitle: l10n.webviewAdapter_autoFallbackTitle,
            builder: (context, ref) => const WebViewCompatibilityTile(),
          ),
      ],
    ),

    SettingsGroup(
      title: l10n.networkCenter_configCfSection,
      icon: AppIcons.shield,
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'cfVerify',
          title: l10n.cfVerify_title,
          subtitle: l10n.cf_securityVerifyTitle,
          builder: (context, ref) => const CfVerifyCard(),
        ),
      ],
    ),

    // 文件上传
    SettingsGroup(
      title: l10n.networkSettings_upload,
      icon: AppIcons.cloudUpload,
      items: settings.networkUpload(l10n),
    ),

    // 诊断工具（按需进入独立页，平时不打扰普通用户）
    SettingsGroup(
      title: l10n.networkHub_toolsTitle,
      icon: AppIcons.diagnose,
      items: [
        ActionModel(
          id: 'networkDiagnostics',
          title: l10n.networkTools_exitCheckTitle,
          subtitle: l10n.networkTools_infoDesc,
          icon: AppIcons.diagnose,
          onTap: (context, ref) {
            Navigator.of(context).push(
              InteractionPageRoute(
                builder: (_) => const NetworkDiagnosticsPage(),
              ),
            );
          },
        ),
        ActionModel(
          id: 'networkConnections',
          title: l10n.networkCenter_tabConnections,
          subtitle:
              '${l10n.networkService_poolHttp2} · ${l10n.networkService_dnsCache}',
          icon: AppIcons.swap,
          onTap: (context, ref) {
            Navigator.of(context).push(
              InteractionPageRoute(
                builder: (_) => const NetworkConnectionsPage(),
              ),
            );
          },
        ),
      ],
    ),

    // 调试与日志（直接复用成熟的应用日志页）
    SettingsGroup(
      title: l10n.networkSettings_debug,
      icon: AppIcons.debug,
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'debugTools',
          title: l10n.appLogs_title,
          subtitle: l10n.debugTools_networkLogsDesc,
          builder: (context, ref) => const DebugToolsCard(),
        ),
        CustomModel(
          id: 'erudaConsole',
          title: l10n.networkSettings_eruda,
          subtitle: l10n.networkSettings_erudaDesc,
          builder: (context, ref) => const ErudaCard(),
        ),
      ],
    ),
  ];
}

/// 供全局设置搜索索引使用：把连接设置里的 DoH/ECH、WebView 通道和代理出口
/// 拆成独立可搜索条目，命中后直接高亮定位到拓扑图内对应块。
List<SettingsGroup> buildNetworkSearchGroups(BuildContext context) {
  final l10n = context.l10n;
  return [
    SettingsGroup(
      title: l10n.networkSettings_status,
      icon: AppIcons.network,
      wrapInCard: false,
      items: [
        CustomModel(
          id: 'doh',
          title: l10n.networkSettings_dnsTitle,
          searchTerms: ['DNS', 'DoH', 'ECH'],
          subtitle: l10n.networkStatus_dnsScope,
          builder: (context, ref) => const EngineCard(),
        ),
        CustomModel(
          id: 'webviewChannel',
          title: l10n.webviewAdapter_siteTunnelTitle,
          subtitle: NetworkSettingsService.supportsWebViewSiteTunnel
              ? l10n.webviewAdapter_siteTunnelDesc
              : '${l10n.webviewAdapter_title} · ${l10n.webviewAdapter_autoFallbackTitle}',
          builder: (context, ref) => const EngineCard(),
        ),
        CustomModel(
          id: 'httpProxy',
          title: l10n.networkStatus_proxyApp,
          searchTerms: [l10n.httpProxy_title],
          subtitle: l10n.networkMap_outbound,
          builder: (context, ref) => const EngineCard(),
        ),
      ],
    ),
    ...buildNetworkGroups(context),
  ];
}
