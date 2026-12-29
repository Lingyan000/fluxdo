import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/s.dart';
import '../../pages/network_settings_page/network_connections_page.dart';
import '../../pages/network_settings_page/network_diagnostics_page.dart';
import '../../pages/network_settings_page/widgets/cf_verify_card.dart';
import '../../pages/network_settings_page/widgets/debug_tools_card.dart';
import '../../pages/network_settings_page/widgets/doh_settings_card.dart';
import '../../pages/network_settings_page/widgets/edge_select_card.dart';
import '../../pages/network_settings_page/widgets/http_proxy_card.dart';
import '../../pages/network_settings_page/widgets/engine_card.dart';
import '../../pages/network_settings_page/widgets/network_setting_rows.dart';
import '../../pages/network_settings_page/widgets/eruda_card.dart';
import '../../pages/network_settings_page/widgets/protocol_advanced_card.dart';
import '../../pages/network_settings_page/widgets/rate_limit_card.dart';
import '../../pages/network_settings_page/widgets/vpn_auto_toggle_card.dart';
import '../../pages/network_settings_page/widgets/webview_channel_card.dart';
import '../../services/network/doh/network_settings_service.dart';
import '../../widgets/settings/settings_group_page.dart';
import '../../widgets/settings/settings_tiles.dart';
import '../settings_catalog.g.dart' as settings;
import '../settings_model.dart';

/// 全局搜索按实际分组反查目标，新增设置项无需同步维护 ID 列表。
enum NetworkSection {
  connection,
  diagnostics,
  verification,
  advanced;

  String title(AppLocalizations l) => switch (this) {
    connection => l.networkSettings_connectionGroup,
    diagnostics => l.networkHub_toolsTitle,
    verification => l.cf_securityVerifyTitle,
    advanced => l.networkSettings_advanced,
  };

  Widget detailPage(BuildContext context, {String? highlightId}) =>
      SettingsGroupPage(
        title: title(context.l10n),
        groupsBuilder: (context) => buildNetworkGroups(context, this),
        highlightId: highlightId,
        isSubpage: true,
      );

  void open(BuildContext context, {String? highlightId}) {
    Navigator.of(context).push(
      InteractionPageRoute(
        builder: (context) => detailPage(context, highlightId: highlightId),
      ),
    );
  }
}

SettingsGroup networkStatusGroup(
  BuildContext context, {
  ValueChanged<String>? onLocate,
}) {
  final l10n = context.l10n;
  return SettingsGroup(
    title: '',
    icon: AppIcons.network,
    wrapInCard: false,
    items: [
      CustomModel(
        id: 'engine',
        title: l10n.networkSettings_status,
        subtitle: l10n.networkMap_title,
        searchTerms: [
          l10n.networkSettings_connectionGroup,
          l10n.networkStatus_restart,
        ],
        builder: (context, ref) => EngineCard(onLocate: onLocate),
      ),
    ],
  );
}

/// 同一组数据用于搜索、组头说明和列表，平台不支持的选项不会出现在任何入口。
SettingsGroup _browserAndVerification(
  AppLocalizations l,
  ActionModel verification,
) {
  final browser = [
    CustomModel(
      id: WebViewCompatibilityTile.settingId,
      title: l.webviewAdapter_title,
      subtitle: l.webviewAdapter_disabledDesc,
      searchTerms: [
        l.networkTools_channelWebView,
        l.webviewAdapter_compatSearch,
        l.networkSettings_repeatedCheck,
      ],
      builder: (_, _) => const WebViewCompatibilityTile(),
    ),
    CustomModel(
      id: WebViewCompatibilityTile.automaticId,
      title: l.webviewAdapter_autoFallbackTitle,
      subtitle: l.webviewAdapter_autoFallbackDesc,
      searchTerms: [l.networkHub_webviewChannelGroup, 'WebView'],
      builder: (_, _) => const WebViewCompatibilityTile(automatic: true),
    ),
    if (NetworkSettingsService.supportsWebViewSiteTunnel)
      CustomModel(
        id: WebViewSiteTunnelTile.settingId,
        title: l.webviewAdapter_siteTunnelTitle,
        subtitle: l.webviewAdapter_siteTunnelDesc,
        searchTerms: [l.networkTools_channelWebView, 'WebView'],
        builder: (_, _) => const WebViewSiteTunnelTile(),
      ),
  ];
  return SettingsGroup(
    title: l.networkHub_webviewChannelGroup,
    icon: AppIcons.webView,
    trailing: SettingsHelpAction(
      title: l.networkHub_webviewChannelGroup,
      data: networkHelp([
        for (final option in browser)
          if (option.subtitle case final body?) (option.title, body),
      ]),
    ),
    items: [...browser, verification],
  );
}

List<SettingsGroup> buildNetworkGroups(
  BuildContext context,
  NetworkSection section,
) {
  final l10n = context.l10n;
  ActionModel link(NetworkSection target, AppIconSpec icon) => ActionModel(
    id: 'network.${target.name}',
    title: target.title(l10n),
    icon: icon,
    onTap: (context, _) => target.open(context),
  );
  return switch (section) {
    NetworkSection.connection => [
      SettingsGroup(
        title: l10n.networkSettings_proxy,
        icon: AppIcons.network,
        trailing: ValueListenableBuilder(
          valueListenable: NetworkSettingsService.instance.notifier,
          builder: (_, config, _) => SettingsHelpAction(
            title: l10n.networkSettings_proxy,
            data: networkHelp([
              (l10n.networkSettings_encryptedDns, l10n.networkSettings_dnsHint),
              (
                l10n.networkStatus_proxyApp,
                [
                  l10n.networkSettings_appProxyHint,
                  l10n.networkSettings_proxyHint,
                  if (config.dohEnabled) l10n.httpProxy_dohProxyHint,
                ].join('\n'),
              ),
            ]),
          ),
        ),
        items: [
          CustomModel(
            id: DohSettingsCard.settingId,
            title: l10n.networkSettings_encryptedDns,
            searchTerms: [l10n.networkSettings_dnsTitle, 'DNS', 'DoH', 'ECH'],
            subtitle: l10n.networkSettings_dnsHint,
            builder: (context, ref) => const DohSettingsCard(),
          ),
          CustomModel(
            id: HttpProxyCard.settingId,
            title: l10n.networkStatus_proxyApp,
            searchTerms: [
              l10n.httpProxy_title,
              l10n.networkMap_outbound,
              l10n.networkSettings_appProxyHint,
            ],
            subtitle: l10n.networkSettings_proxyHint,
            builder: (context, ref) => const HttpProxyCard(),
          ),
        ],
      ),
      SettingsGroup(
        title: l10n.networkSettings_optimization,
        icon: AppIcons.speed,
        trailing: SettingsHelpAction(
          title: l10n.networkSettings_optimization,
          data: (
            summary: null,
            items: [
              (
                icon: AppIcons.privacy,
                title: l10n.networkSettings_vpnHint,
                body: l10n.vpnToggle_subtitle,
                note: null,
              ),
              ...settings.helpById[EdgeSelectCard.settingId]!(l10n).items,
            ],
          ),
        ),
        items: [
          CustomModel(
            id: EdgeSelectCard.settingId,
            title: l10n.networkSettings_directNodes,
            subtitle: l10n.edgeSelect_desc,
            searchTerms: [
              l10n.edgeSelect_title,
              l10n.edgeSelect_configTitle,
              l10n.edgeSelect_configSummary,
              l10n.edgeSelect_atlasTitle,
              l10n.edgeSelect_atlasUrlTitle,
              l10n.edgeSelect_communityTitle,
              l10n.edgeSelect_reselect,
            ],
            builder: (context, ref) => const EdgeSelectCard(groupedHelp: true),
          ),
          CustomModel(
            id: 'vpnAutoToggle',
            title: l10n.networkSettings_vpnHint,
            subtitle: l10n.vpnToggle_subtitle,
            searchTerms: [
              l10n.vpnToggle_title,
              l10n.vpnToggle_detectionMode,
              l10n.vpnToggle_detectionAutomaticDesc,
              l10n.vpnToggle_detectionForceActive,
              l10n.vpnToggle_detectionForceActiveDesc,
              l10n.vpnToggle_detectionForceInactive,
              l10n.vpnToggle_detectionForceInactiveDesc,
            ],
            builder: (context, ref) => const VpnAutoToggleCard(),
          ),
        ],
      ),
      _browserAndVerification(
        l10n,
        link(NetworkSection.verification, AppIcons.shield),
      ),
      SettingsGroup(
        title: '',
        icon: AppIcons.tune,
        items: [link(NetworkSection.advanced, AppIcons.tune)],
      ),
    ],
    NetworkSection.advanced => [
      // 高级
      SettingsGroup(
        title: '',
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
            searchTerms: [
              l10n.networkSettings_ipAutoDesc,
              l10n.networkSettings_ipV4Desc,
              l10n.networkSettings_ipV6Desc,
            ],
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
        ],
      ),
      // 文件上传
      SettingsGroup(
        title: l10n.networkSettings_upload,
        icon: AppIcons.cloudUpload,
        items: settings.networkUpload(l10n),
      ),
    ],
    NetworkSection.verification => [
      SettingsGroup(
        title: '',
        icon: AppIcons.shield,
        wrapInCard: false,
        items: [
          CustomModel(
            id: 'cfVerify',
            title: l10n.cfVerify_title,
            subtitle: l10n.cf_securityVerifyTitle,
            searchTerms: [
              l10n.networkCenter_configCfSection,
              l10n.cfVerify_autoTitle,
              l10n.cfVerify_autoTapTitle,
            ],
            builder: (context, ref) => const CfVerifyCard(),
          ),
        ],
      ),
    ],
    NetworkSection.diagnostics => [
      // 诊断工具（按需进入独立页，平时不打扰普通用户）
      SettingsGroup(
        title: l10n.networkSettings_checkConnection,
        icon: AppIcons.diagnose,
        items: [
          ActionModel(
            id: 'networkDiagnostics',
            title: l10n.networkTools_exitCheckTitle,
            subtitle: l10n.networkTools_infoDesc,
            icon: AppIcons.diagnose,
            descriptionMode: SettingsDescriptionMode.searchOnly,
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
            title: l10n.networkSettings_activeConnections,
            subtitle: l10n.networkService_poolHttp2,
            icon: AppIcons.swap,
            descriptionMode: SettingsDescriptionMode.searchOnly,
            onTap: (context, ref) {
              Navigator.of(context).push(
                InteractionPageRoute(
                  builder: (_) => const NetworkConnectionsPage(),
                ),
              );
            },
          ),
          ActionModel(
            id: 'networkDnsCache',
            title: l10n.networkService_dnsCache,
            icon: AppIcons.network,
            onTap: (context, ref) {
              Navigator.of(context).push(
                InteractionPageRoute(
                  builder: (_) => const NetworkConnectionsPage(
                    initialTab: NetworkConnectionsTab.dns,
                  ),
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
    ],
  };
}

List<SettingsGroup> buildNetworkSearchGroups(BuildContext context) => [
  networkStatusGroup(context),
  for (final section in NetworkSection.values)
    ...buildNetworkGroups(context, section),
];
