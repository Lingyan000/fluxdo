import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart' as webview;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:synchronized/synchronized.dart';

import '../../../constants.dart';
import '../../network_logger.dart';
import '../../log/log_writer.dart';
import '../core/net_core_service.dart';
import '../doh_proxy/cert_preference_service.dart';
import '../doh_proxy/per_device_cert_service.dart';
import '../doh_proxy/proxy_certificate.dart';
import '../doh_proxy/windows_cert_trust_service.dart';
import '../edge_select/edge_select_service.dart';
import '../fingerprint/fingerprint_template_service.dart';
import '../fingerprint/fingerprint_presets.dart';
import '../proxy/proxy_settings_service.dart';
import '../system_proxy_service.dart';
import '../webview/webview_adapter_settings_service.dart';
import '../../windows_webview_environment_service.dart';
import 'doh_resolver.dart';
import 'ech_dns_policy.dart';
import 'ip_preference.dart';

export 'ip_preference.dart' show IpPreference;

enum _WebViewProxyMode { none, mitm, siteTunnel }

typedef _VpnRestore = ({bool doh, bool proxy});

class NetworkSettings {
  const NetworkSettings({
    required this.dohEnabled,
    required this.selectedServerUrl,
    this.echServerUrl,
    required this.customServers,
    required this.proxyPort,
    this.ipPreference = IpPreference.auto,
    this.fingerprintPreset = FingerprintPreset.automatic,
    this.serverIp,
    this.echDnsPolicy = const EchDnsPolicy(),
    this.webViewSiteTunnelEnabled = false,
    this.allowUncalibratedHttp3 = false,
  });

  final bool dohEnabled;
  final String fingerprintPreset;

  /// DNS 解析服务器（A/AAAA 查询）
  final String selectedServerUrl;

  /// ECH 配置服务器（HTTPS 记录查询），null = 与 DNS 相同
  final String? echServerUrl;
  final List<DohServer> customServers;

  /// 代理端口（Rust 代理统一处理 DOH + ECH）
  final int? proxyPort;

  /// 所有核心出站连接的地址族策略
  final IpPreference ipPreference;

  /// 全局 server IP（指定后跳过 DNS 解析直接连接）
  final String? serverIp;

  final EchDnsPolicy echDnsPolicy;

  /// 仅将主站 HTTPS 经核心本地 TCP 隧道转发（不解密 TLS），使 WebView 与核心
  /// 统一使用 HTTP/2 与相同出口，缓解部分节点因 H3/H2 协议分裂导致过盾失败。
  final bool webViewSiteTunnelEnabled;

  /// 无 H3/QUIC 模板时仍允许网络核心使用默认 QUIC 参数尝试 HTTP/3（与主站协议对齐互斥）。
  final bool allowUncalibratedHttp3;

  NetworkSettings copyWith({
    bool? dohEnabled,
    String? fingerprintPreset,
    String? selectedServerUrl,
    String? Function()? echServerUrl,
    List<DohServer>? customServers,
    int? proxyPort,
    IpPreference? ipPreference,
    String? Function()? serverIp,
    EchDnsPolicy? echDnsPolicy,
    bool? webViewSiteTunnelEnabled,
    bool? allowUncalibratedHttp3,
  }) {
    return NetworkSettings(
      dohEnabled: dohEnabled ?? this.dohEnabled,
      fingerprintPreset: fingerprintPreset ?? this.fingerprintPreset,
      selectedServerUrl: selectedServerUrl ?? this.selectedServerUrl,
      echServerUrl: echServerUrl != null ? echServerUrl() : this.echServerUrl,
      customServers: customServers ?? this.customServers,
      proxyPort: proxyPort ?? this.proxyPort,
      ipPreference: ipPreference ?? this.ipPreference,
      serverIp: serverIp != null ? serverIp() : this.serverIp,
      echDnsPolicy: echDnsPolicy ?? this.echDnsPolicy,
      webViewSiteTunnelEnabled:
          webViewSiteTunnelEnabled ?? this.webViewSiteTunnelEnabled,
      allowUncalibratedHttp3:
          allowUncalibratedHttp3 ?? this.allowUncalibratedHttp3,
    );
  }
}

class DohServer {
  const DohServer({
    required this.name,
    required this.url,
    this.bootstrapIps = const [],
    this.isCustom = false,
  });

  final String name;
  final String url;

  /// Bootstrap IP 地址列表，用于直接连接 DOH 服务器（解决鸡蛋问题）
  /// Chrome 也是这样做的：预置 DOH 服务器的 IP，直接用 IP 连接
  final List<String> bootstrapIps;
  final bool isCustom;

  Map<String, dynamic> toJson() => {
    'name': name,
    'url': url,
    if (bootstrapIps.isNotEmpty) 'bootstrapIps': bootstrapIps,
  };

  static DohServer fromJson(Map<String, dynamic> json) {
    final ips = json['bootstrapIps'];
    return DohServer(
      name: json['name']?.toString() ?? '',
      url: json['url']?.toString() ?? '',
      bootstrapIps: ips is List ? ips.cast<String>() : const [],
      isCustom: true,
    );
  }
}

class NetworkSettingsService {
  NetworkSettingsService._internal()
    : _coreService = NetCoreService.instance,
      _proxyService = ProxySettingsService.instance,
      _edgeSelectService = EdgeSelectService.instance,
      _testEnsureCaReady = null {
    _proxyService.notifier.addListener(_handleProxySettingsChanged);
    SystemProxyService.instance.version.addListener(_handleSystemProxyChanged);
    AppConstants.userAgentNotifier.addListener(_handleUserAgentChanged);
    FingerprintTemplateService.instance.templateReady.addListener(
      _refreshTemplateStatus,
    );
    FingerprintTemplateService.instance.calibrationRevision.addListener(
      _refreshTemplateStatus,
    );
    WebViewAdapterSettingsService.instance.effectiveNotifier.addListener(
      _handleWebViewCompatChanged,
    );
  }

  @visibleForTesting
  NetworkSettingsService.forTesting({
    required this._coreService,
    this._edgeSelectService,
    ProxySettingsService? proxyService,
    Future<bool> Function()? ensureCaReady,
    bool attachListeners = false,
  }) : _proxyService = proxyService ?? ProxySettingsService.instance,
       _testEnsureCaReady = ensureCaReady {
    if (attachListeners) {
      _attachedTestListeners = true;
      AppConstants.userAgentNotifier.addListener(_handleUserAgentChanged);
      _proxyService.notifier.addListener(_handleProxySettingsChanged);
      FingerprintTemplateService.instance.templateReady.addListener(
        _refreshTemplateStatus,
      );
      FingerprintTemplateService.instance.calibrationRevision.addListener(
        _refreshTemplateStatus,
      );
    }
  }

  final Future<bool> Function()? _testEnsureCaReady;
  bool _attachedTestListeners = false;
  bool _startupDeferringEnvironment = false;

  bool get _isDeferringWebViewEnvironment =>
      _startupDeferringEnvironment ||
      WindowsWebViewEnvironmentService.instance.isStartupProxyDecisionPending;

  @visibleForTesting
  void disposeForTesting() {
    _applyDebounce?.cancel();
    _applyDebounce = null;
    if (_attachedTestListeners) {
      _attachedTestListeners = false;
      AppConstants.userAgentNotifier.removeListener(_handleUserAgentChanged);
      _proxyService.notifier.removeListener(_handleProxySettingsChanged);
      FingerprintTemplateService.instance.templateReady.removeListener(
        _refreshTemplateStatus,
      );
      FingerprintTemplateService.instance.calibrationRevision.removeListener(
        _refreshTemplateStatus,
      );
    }
  }

  void _handleUserAgentChanged() {
    final ua = AppConstants.initializedUserAgent;
    if (_prefs == null ||
        ua == null ||
        _applied.fingerprintPreset != FingerprintPreset.automatic) {
      return;
    }
    unawaited(_refreshFingerprintUserAgent(ua));
  }

  Future<void> _refreshFingerprintUserAgent(String ua) async {
    try {
      final changed = await _coreService.refreshFingerprintUserAgent(ua);
      final port = _coreService.port;
      if (!changed ||
          port == null ||
          !_coreService.isRunning ||
          AppConstants.initializedUserAgent != ua ||
          _applied.fingerprintPreset != FingerprintPreset.automatic) {
        return;
      }
      // 端口相同时普通 ensure 会合并到旧任务，先撤销旧页面再校准新核心。
      final templates = FingerprintTemplateService.instance;
      templates.reset();
      await templates.ensure(port);
    } catch (error) {
      NetworkLogger.log(
        '[Network] WebView 身份更新后重新校准失败: $error',
        level: 'warning',
      );
    }
  }

  void _refreshTemplateStatus() {
    unawaited(_refreshTemplateStatusAsync());
  }

  Future<void> _refreshTemplateStatusAsync() async {
    await _coreService.refreshStatusAsync();
    if (!_needsWebViewMitm && _coreService.isRunning) {
      final defer = _isDeferringWebViewEnvironment;
      unawaited(
        _syncWebViewProxyState(
          waitForEnvironment: !defer,
          autoStartEnvironment: !defer,
        ),
      );
    }
    _touch();
  }

  void _handleWebViewCompatChanged() {
    if (_prefs == null || _needsWebViewMitm || !_coreService.isRunning) return;
    final defer = _isDeferringWebViewEnvironment;
    unawaited(
      _syncWebViewProxyState(
        waitForEnvironment: !defer,
        autoStartEnvironment: !defer,
      ),
    );
  }

  static final NetworkSettingsService instance =
      NetworkSettingsService._internal();

  static const _dohEnabledKey = 'doh_enabled';
  static const vpnRestoreDohKey = 'vpn_suppressed_doh';
  static const vpnRestoreProxyKey = 'vpn_suppressed_proxy';
  static const _dohSelectedKey = 'doh_selected';
  static const _dohCustomKey = 'doh_custom';
  static const _proxyPortKey = 'doh_proxy_port';
  static const _ipPreferenceKey = 'network_ip_preference';

  static Future<IpPreference> readIpPreference(SharedPreferences prefs) async {
    final stored = prefs.getString(_ipPreferenceKey);
    if (stored != null) return IpPreference.decode(stored);
    final migrated = prefs.getBool('doh_prefer_ipv6') == true
        ? IpPreference.preferIpv6
        : IpPreference.auto;
    await prefs.setString(_ipPreferenceKey, migrated.storageValue);
    return migrated;
  }
  static const _serverIpKey = 'doh_server_ip';
  static const _echServerKey = 'doh_ech_server';
  static const _echDnsPolicyKey = 'doh_ech_dns_policy';
  static const webViewSiteTunnelKey = 'webview_site_tunnel_enabled';
  static const allowUncalibratedHttp3Key = 'network_allow_uncalibrated_http3';

  /// 计算「对齐主站传输协议（H2）」与「无模板强制开启 HTTP/3」的互斥结果。
  @visibleForTesting
  static ({bool siteTunnel, bool allowUncalibratedHttp3})
  resolveMutualExclusiveProtocol({
    required bool currentSiteTunnel,
    required bool currentAllowUncalibratedHttp3,
    bool? nextSiteTunnel,
    bool? nextAllowUncalibratedHttp3,
  }) {
    var siteTunnel = nextSiteTunnel ?? currentSiteTunnel;
    var forceH3 = nextAllowUncalibratedHttp3 ?? currentAllowUncalibratedHttp3;
    if (nextSiteTunnel == true) {
      forceH3 = false;
    } else if (nextAllowUncalibratedHttp3 == true) {
      siteTunnel = false;
    } else if (siteTunnel && forceH3) {
      // 防御性归一：历史异常同时开启时保留更稳妥的主站协议对齐。
      forceH3 = false;
    }
    return (siteTunnel: siteTunnel, allowUncalibratedHttp3: forceH3);
  }

  /// 当前平台是否支持仅对主站域名启用零 MITM 的本地 TCP 隧道。
  /// Windows 使用独立的 H3 校准环境，Linux 使用 WebKitGTK 的会话代理。
  static bool get supportsWebViewSiteTunnel =>
      Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

  final ValueNotifier<NetworkSettings> notifier = ValueNotifier(
    NetworkSettings(
      dohEnabled: false,
      selectedServerUrl: _defaultServers.first.url,
      customServers: const [],
      proxyPort: null,
    ),
  );

  /// 网络核心：dio 的网络栈，同时为 WebView 提供本地监听与指纹采样
  final NetCoreService _coreService;
  final EdgeSelectService? _edgeSelectService;
  final ProxySettingsService _proxyService;

  /// DNS 缓存条目数（设置页展示）
  final ValueNotifier<int> dnsCacheStatsNotifier = ValueNotifier(0);

  late DohResolver _resolver;
  SharedPreferences? _prefs;
  // current 供界面编辑。解析、WebView 和后台刷新只使用已生效的配置。
  late NetworkSettings _applied = current;
  late ProxySettings _appliedProxy = _proxyService.current;
  _VpnRestore _vpnRestore = (doh: false, proxy: false);
  bool _publishingVpnProxy = false;
  late Map<String, Object?> _saved;
  final _applyLock = Lock();
  int _version = 0;
  int _applyDepth = 0;
  Timer? _applyDebounce;
  bool _lastStartFailed = false;
  bool _lastFailureFromVpn = false;
  NetCoreStartFailure? _lastStartFailure;
  bool _wasRunningBeforeApply = false;
  bool _pendingStart = false;

  final ValueNotifier<bool> isApplying = ValueNotifier(false);

  int get version => _version;
  DohResolver get resolver => _resolver;
  bool get lastStartFailed => _lastStartFailed;
  bool get lastFailureFromVpn => _lastFailureFromVpn;

  /// 保留本次应用设置的失败原因，后台刷新 UA 或系统代理时不会覆盖。
  NetCoreStartFailure? get lastStartFailure => _lastStartFailure;
  bool get wasRunningBeforeApply => _wasRunningBeforeApply;
  bool get pendingStart => _pendingStart;
  int get dnsCacheEntryCount => dnsCacheStatsNotifier.value;

  /// 网络核心服务（设置页展示状态用）
  NetCoreService get coreService => _coreService;

  NetworkSettings get current => notifier.value;

  /// WebView 是否经核心做 MITM（DoH 或应用内代理开启时）。
  ///
  /// 只在这种模式下 WebView 才会遇到核心签发的证书，
  /// 证书放行判断依赖它；dio 始终经核心，与此无关。
  bool get webViewUsesCoreMitm =>
      _coreService.isRunning && _coreService.status.webViewMitm;

  /// 配置上是否需要让 WebView 走核心：开了 DoH（要加密 DNS 与 ECH），
  /// 或配了应用内代理（WebView 自己不会走我们的代理）。
  bool get _needsWebViewMitm => _applied.dohEnabled || _appliedProxy.isValid;

  List<DohServer> get servers => [
    ..._defaultServers,
    ...notifier.value.customServers,
  ];

  static const fingerprintPresetKey = 'network_fingerprint_preset';

  Future<void> initialize(
    SharedPreferences prefs, {
    bool deferWebViewEnvironmentStart = false,
  }) async {
    await _proxyService.initialize(prefs);
    if (_prefs != null) return;
    _prefs = prefs;
    final dohEnabled = prefs.getBool(_dohEnabledKey) ?? false;
    final selected =
        prefs.getString(_dohSelectedKey) ?? _defaultServers.first.url;
    final customRaw = prefs.getString(_dohCustomKey);
    final custom = _decodeServers(customRaw);
    final proxyPort = prefs.getInt(_proxyPortKey);
    await prefs.remove('doh_multi_ip');
    final ipPreference = await readIpPreference(prefs);
    final serverIp = prefs.getString(_serverIpKey);
    final echServer = prefs.getString(_echServerKey);
    var echDnsPolicy = const EchDnsPolicy();
    try {
      final raw = prefs.getString(_echDnsPolicyKey);
      if (raw != null) {
        echDnsPolicy = EchDnsPolicy.fromJson(
          (jsonDecode(raw) as Map).cast<String, dynamic>(),
        );
      }
    } catch (_) {
      // 旧配置损坏时恢复默认规则。
    }
    final resolvedSelected = _resolveSelected(selected, custom);
    final rawSiteTunnel = prefs.getBool(webViewSiteTunnelKey) ?? false;
    final rawForceH3 = prefs.getBool(allowUncalibratedHttp3Key) ?? false;
    final resolvedProtocol = resolveMutualExclusiveProtocol(
      currentSiteTunnel: rawSiteTunnel,
      currentAllowUncalibratedHttp3: rawForceH3,
    );
    notifier.value = NetworkSettings(
      dohEnabled: dohEnabled,
      fingerprintPreset: FingerprintPreset.normalize(
        prefs.getString(fingerprintPresetKey),
      ),
      selectedServerUrl: resolvedSelected,
      echServerUrl: echServer,
      customServers: custom,
      proxyPort: proxyPort,
      ipPreference: ipPreference,
      serverIp: serverIp,
      echDnsPolicy: echDnsPolicy,
      webViewSiteTunnelEnabled: resolvedProtocol.siteTunnel,
      allowUncalibratedHttp3: resolvedProtocol.allowUncalibratedHttp3,
    );
    // 未启动时保留本地记录作为基准。历史互斥开关等核心接受修正后再写。
    _applied = current.copyWith(allowUncalibratedHttp3: rawForceH3);
    _appliedProxy = ProxySettingsService.readPreferences(prefs);
    _vpnRestore = (
      doh: prefs.getBool(vpnRestoreDohKey) ?? false,
      proxy: prefs.getBool(vpnRestoreProxyKey) ?? false,
    );
    _saved = _preferenceValues();
    _resolver = DohResolver(
      serverUrl: _applied.selectedServerUrl,
      bootstrapIps: _getBootstrapIps(_applied.selectedServerUrl),
      ipPreference: ipPreference,
      echDnsPolicy: echDnsPolicy,
    );
    _coreService.configureEchDnsPolicy(echDnsPolicy);
    await _edgeSelectService?.initialize(prefs);
    _startupDeferringEnvironment = deferWebViewEnvironmentStart;
    try {
      await _applyProxyState(
        deferWebViewEnvironment: true,
        autoStartWebViewEnvironment: !deferWebViewEnvironmentStart,
      );
      await refreshDnsCacheStats();
      _touch();
    } finally {
      _startupDeferringEnvironment = false;
    }
  }

  Future<void> setFingerprintPreset(String value) async {
    final selected = FingerprintPreset.normalize(value);
    if (_prefs == null) return;
    if (selected == current.fingerprintPreset &&
        selected == _saved[fingerprintPresetKey]) {
      return;
    }
    notifier.value = current.copyWith(fingerprintPreset: selected);
    await _applyProxyState();
    _touch();
    // 已生效但未保存时沿用设置页的写入失败提示。启动被拒由核心状态卡说明。
    if (_applied.fingerprintPreset == selected &&
        _saved[fingerprintPresetKey] != selected) {
      throw StateError('保存网络模板失败');
    }
  }

  Future<void> setDohEnabled(
    bool enabled, {
    bool deferWebViewEnvironment = false,
    bool autoStartWebViewEnvironment = true,
  }) async {
    if (_prefs == null) return;
    if (!deferWebViewEnvironment) {
      _beginApply();
    }
    notifier.value = notifier.value.copyWith(dohEnabled: enabled);
    await _applyProxyState(
      deferWebViewEnvironment: deferWebViewEnvironment,
      autoStartWebViewEnvironment: autoStartWebViewEnvironment,
    );
    _touch();
  }

  /// 开关「对齐主站传输协议」（仅对主站 HTTPS 挂零 MITM 的本地 TCP 隧道）。
  ///
  /// 与 [setAllowUncalibratedHttp3] 自动互斥：开启时若已启用强制 HTTP/3，会自动将其关闭。
  /// 返回 false 表示当前设备 WebView/系统版本不支持按域名代理覆盖，未开启。
  Future<bool> setWebViewSiteTunnelEnabled(bool enabled) async {
    if (_prefs == null) return false;
    if (enabled && !await _isSiteTunnelPlatformSupported()) {
      NetworkLogger.log(
        '[WebView] 当前平台/WebView 不支持按域名协议对齐隧道，忽略开启',
        level: 'warning',
      );
      return false;
    }
    final previousSiteTunnel = current.webViewSiteTunnelEnabled;
    final previousForceH3 = current.allowUncalibratedHttp3;
    final next = resolveMutualExclusiveProtocol(
      currentSiteTunnel: previousSiteTunnel,
      currentAllowUncalibratedHttp3: previousForceH3,
      nextSiteTunnel: enabled,
    );
    if (previousSiteTunnel == next.siteTunnel &&
        previousForceH3 == next.allowUncalibratedHttp3) {
      await _syncWebViewProxyState();
      return true;
    }
    notifier.value = current.copyWith(
      webViewSiteTunnelEnabled: next.siteTunnel,
      allowUncalibratedHttp3: next.allowUncalibratedHttp3,
    );
    if (previousForceH3 != next.allowUncalibratedHttp3 ||
        _applied.allowUncalibratedHttp3 != next.allowUncalibratedHttp3 ||
        _applyDepth > 0) {
      _beginApply();
      await _applyProxyState();
      if (_lastStartFailed) return true;
    } else {
      // 仅切换 WebView 隧道时，无须重启核心，也不能顺带保存其他草稿。
      await _applyLock.synchronized(() async {
        _applied = _applied.copyWith(webViewSiteTunnelEnabled: next.siteTunnel);
        await _saveApplied();
        await _syncWebViewProxyState();
      });
    }
    if (_coreService.isRunning) {
      final baseHost = Uri.parse(AppConstants.baseUrl).host;
      final reason = next.siteTunnel ? '开启 WebView 主站共用出口' : '关闭 WebView 主站共用出口';
      if (baseHost.isNotEmpty) {
        _coreService.resetHostConnections(baseHost, reason: reason);
      }
      for (final extraHost in siteTunnelExtraDomains) {
        if (extraHost != baseHost.toLowerCase()) {
          _coreService.resetHostConnections(extraHost, reason: reason);
        }
      }
    }
    _touch();
    return true;
  }

  /// 开关网络核心「无模板时强制开启 HTTP/3」。
  ///
  /// 与 [setWebViewSiteTunnelEnabled] 自动互斥：开启时自动关闭主站协议对齐。
  Future<void> setAllowUncalibratedHttp3(bool enabled) async {
    if (_prefs == null) return;
    final previousForceH3 = current.allowUncalibratedHttp3;
    final previousSiteTunnel = current.webViewSiteTunnelEnabled;
    final next = resolveMutualExclusiveProtocol(
      currentSiteTunnel: previousSiteTunnel,
      currentAllowUncalibratedHttp3: previousForceH3,
      nextAllowUncalibratedHttp3: enabled,
    );
    if (previousForceH3 == next.allowUncalibratedHttp3 &&
        previousSiteTunnel == next.siteTunnel) {
      return;
    }
    _beginApply();
    notifier.value = current.copyWith(
      webViewSiteTunnelEnabled: next.siteTunnel,
      allowUncalibratedHttp3: next.allowUncalibratedHttp3,
    );
    await _applyProxyState();
    _touch();
  }

  Future<void> setSelectedServer(String url) async {
    if (_prefs == null) return;
    notifier.value = current.copyWith(selectedServerUrl: url);
    _scheduleApplyProxyState();
    _touch();
  }

  Future<void> addCustomServer(DohServer server) =>
      _setCustomServers([...current.customServers, server]);

  Future<void> updateCustomServer(DohServer oldServer, DohServer newServer) =>
      _setCustomServers(
        [
          for (final server in current.customServers)
            server.url == oldServer.url ? newServer : server,
        ],
        renamed: (from: oldServer.url, to: newServer.url),
      );

  Future<void> removeCustomServer(DohServer server) => _setCustomServers(
    current.customServers.where((s) => s.url != server.url).toList(),
  );

  Future<void> resetDefaultServers() => _setCustomServers(const []);

  Future<void> _setCustomServers(
    List<DohServer> servers, {
    ({String from, String to})? renamed,
  }) async {
    if (_prefs == null) return;
    final previous = current;
    String? resolve(String? url) {
      if (url == null) return null;
      if (renamed != null && url == renamed.from) return renamed.to;
      if (previous.customServers.any((s) => s.url == url) &&
          !servers.any((s) => s.url == url)) {
        return null;
      }
      return url;
    }

    final url =
        resolve(previous.selectedServerUrl) ?? _defaultServers.first.url;
    final ech = resolve(previous.echServerUrl);
    notifier.value = previous.copyWith(
      customServers: servers,
      selectedServerUrl: url,
      echServerUrl: () => ech,
    );
    // DNS、ECH 选中项和列表共同决定下次启动使用的地址，切换失败时一起保留。
    if (url != previous.selectedServerUrl ||
        ech != previous.echServerUrl ||
        url != _applied.selectedServerUrl ||
        ech != _applied.echServerUrl ||
        _applyDepth > 0) {
      _scheduleApplyProxyState();
    } else {
      await _applyLock.synchronized(() async {
        _applied = _applied.copyWith(customServers: servers);
        _updateResolverServer();
        await _saveApplied();
      });
    }
    _touch();
  }

  Future<void> setIpPreference(IpPreference preference) async {
    if (_prefs == null) return;
    notifier.value = current.copyWith(ipPreference: preference);
    _scheduleApplyProxyState();
    _touch();
  }

  Future<void> setServerIp(String? ip) async {
    if (_prefs == null) return;
    final trimmed = ip?.trim();
    final value = (trimmed != null && trimmed.isNotEmpty) ? trimmed : null;
    notifier.value = current.copyWith(serverIp: () => value);
    _scheduleApplyProxyState();
    _touch();
  }

  Future<void> setEchServer(String? url) async {
    if (_prefs == null) return;
    notifier.value = current.copyWith(echServerUrl: () => url);
    _scheduleApplyProxyState();
    _touch();
  }

  Future<void> setEchDnsPolicy(EchDnsPolicy policy) async {
    if (_prefs == null) return;
    final normalized = EchDnsPolicy.fromJson(policy.toJson());
    notifier.value = current.copyWith(echDnsPolicy: normalized);
    _scheduleApplyProxyState();
    _touch();
  }

  Map<String, Object?> _preferenceValues() => {
    // 自动关闭前先留下恢复依据，恢复时先写回开关，再清除依据。
    if (_vpnRestore.doh) vpnRestoreDohKey: true,
    if (_vpnRestore.proxy) vpnRestoreProxyKey: true,
    _dohCustomKey: jsonEncode(_applied.customServers),
    _dohSelectedKey: _applied.selectedServerUrl,
    _echServerKey: _applied.echServerUrl,
    _echDnsPolicyKey: jsonEncode(_applied.echDnsPolicy),
    _serverIpKey: _applied.serverIp,
    _ipPreferenceKey: _applied.ipPreference.storageValue,
    _proxyPortKey: _applied.proxyPort,
    _dohEnabledKey: _applied.dohEnabled,
    fingerprintPresetKey: _applied.fingerprintPreset,
    webViewSiteTunnelKey: _applied.webViewSiteTunnelEnabled,
    allowUncalibratedHttp3Key: _applied.allowUncalibratedHttp3,
    ...ProxySettingsService.preferenceValues(_appliedProxy),
    if (!_vpnRestore.doh) vpnRestoreDohKey: null,
    if (!_vpnRestore.proxy) vpnRestoreProxyKey: null,
  };

  Future<bool> _writePreference(String key, Object? value) async {
    final prefs = _prefs!;
    try {
      return await switch (value) {
        null => prefs.remove(key),
        bool flag => prefs.setBool(key, flag),
        int number => prefs.setInt(key, number),
        String text => prefs.setString(key, text),
        _ => throw StateError('网络设置类型错误'),
      };
    } catch (_) {
      // 存储异常可能包含代理凭据，不输出原始异常。
      return false;
    }
  }

  /// 在应用锁内只提交已生效的差异，避免后台刷新覆盖刚导入、待重启的偏好。
  Future<bool> _saveApplied() async {
    final next = _preferenceValues();
    final previous = <String, Object?>{};
    for (final MapEntry(:key, :value) in next.entries) {
      if (_saved[key] == value) continue;
      previous[key] = _prefs!.get(key);
      if (await _writePreference(key, value)) continue;
      // SharedPreferences 在底层写入前就更改内存缓存，失败的键也需要恢复。
      var restored = true;
      for (final key in previous.keys.toList().reversed) {
        if (!await _writePreference(key, previous[key])) restored = false;
      }
      NetworkLogger.log(
        restored ? '[Network] 保存设置失败，已恢复原设置' : '[Network] 保存设置失败，原设置恢复不完整',
        level: 'error',
      );
      return false;
    }
    // 保持设置审计原有范围，绝不把整份代理设置交给日志。
    void logChange(String key) {
      if (!previous.containsKey(key)) return;
      LogWriter.instance.write({
        'type': 'settings',
        'event': 'network_setting_changed',
        'setting': key,
        'previousValue': _saved[key],
        'value': next[key],
        'persistent': true,
      });
    }

    logChange(fingerprintPresetKey);
    logChange(webViewSiteTunnelKey);
    logChange(allowUncalibratedHttp3Key);
    _saved = next;
    return true;
  }

  /// VPN 接管期间的手动选择只改变恢复意图，和正在进行的切换按顺序写入。
  Future<void> setVpnRestoreIntent({bool? doh, bool? proxy}) async {
    if (_prefs == null) return;
    await _applyLock.synchronized(() async {
      final previous = _vpnRestore;
      _vpnRestore = (doh: doh ?? previous.doh, proxy: proxy ?? previous.proxy);
      if (!await _saveApplied()) _vpnRestore = previous;
    });
  }

  /// 只在需要切换时请求核心。若上次核心已接受但写入失败，则只需补写偏好。
  Future<bool> syncVpnSettings({
    required bool suppress,
    required bool deferWebViewEnvironment,
  }) async {
    if (_prefs == null) return false;
    final needsSwitch = suppress
        ? _applied.dohEnabled ||
              _appliedProxy.enabled ||
              _pendingProxyToggle != null
        : _vpnRestore.doh || _vpnRestore.proxy;
    if (!needsSwitch && !_applyLock.locked) {
      // 例如接管失败后 VPN 已断开，当前出口已符合目标，无需再报切换失败。
      if (_lastFailureFromVpn && _coreService.isRunning) _setStartFailed(false);
      if (_vpnRestore.doh == (_saved[vpnRestoreDohKey] == true) &&
          _vpnRestore.proxy == (_saved[vpnRestoreProxyKey] == true)) {
        return true;
      }
      return _applyLock.synchronized(_saveApplied);
    }
    final defer = deferWebViewEnvironment || _isDeferringWebViewEnvironment;
    return _applyProxyState(
      suppressForVpn: suppress,
      deferWebViewEnvironment: defer,
      autoStartWebViewEnvironment: !defer,
    );
  }

  bool? get _pendingProxyToggle =>
      _applyDebounce != null &&
          _proxyService.current.enabled != _appliedProxy.enabled
      ? _proxyService.current.enabled
      : null;

  /// 在应用锁内按最新的生效状态计算开关，避免上一次切换完成后使用过期的状态。
  Future<bool> _applyVpnSwitch({
    required bool suppress,
    required bool? pendingProxy,
    required bool deferWebViewEnvironment,
  }) {
    final doh = _applied.dohEnabled || _vpnRestore.doh;
    // 还在防抖中的开关表示用户的恢复意图，接管期间不能短暂开启代理。
    final proxy = pendingProxy ?? (_appliedProxy.enabled || _vpnRestore.proxy);
    final restore = (doh: suppress && doh, proxy: suppress && proxy);
    final enableDoh = !suppress && doh;
    final enableProxy = !suppress && proxy;
    if (pendingProxy == null &&
        _coreService.isRunning &&
        _applied.dohEnabled == enableDoh &&
        _appliedProxy.enabled == enableProxy) {
      _vpnRestore = restore;
      return _saveApplied();
    }
    return _applySnapshot(
      _applied.copyWith(dohEnabled: enableDoh),
      _appliedProxy.copyWith(enabled: enableProxy),
      vpnRestore: restore,
      forceRestart: false,
      deferWebViewEnvironment: deferWebViewEnvironment,
      autoStartWebViewEnvironment: !deferWebViewEnvironment,
    );
  }

  /// 按当前设置启动（或重启）网络核心。
  ///
  /// 核心在所有模式下都运行：它是 dio 的网络栈，同时为 WebView 提供
  /// 本地监听与指纹采样。DoH / 应用内代理开启时，WebView 额外经核心做 MITM。
  Future<bool> _applyProxyState({
    bool? suppressForVpn,
    bool forceRestart = false,
    bool deferWebViewEnvironment = false,
    bool autoStartWebViewEnvironment = true,
  }) async {
    if (suppressForVpn == null) {
      _applyDebounce?.cancel();
      _applyDebounce = null;
    }
    // 在第一次 await 前固定输入。排队期间的修改属于下一次应用。
    final settings = current;
    final proxy = _proxyService.current;
    final restoreAtRequest = _vpnRestore;
    final pendingProxy = suppressForVpn == true ? _pendingProxyToggle : null;
    final startedAt = DateTime.now();
    final first = ++_applyDepth == 1;
    if (first && !isApplying.value) {
      _wasRunningBeforeApply = _coreService.isRunning;
      isApplying.value = true;
    }
    try {
      return await _applyLock.synchronized(() async {
        if (first && !deferWebViewEnvironment) {
          // 给 UI 一帧时间渲染 Loading。
          await Future<void>.delayed(const Duration(milliseconds: 16));
        }
        if (suppressForVpn != null) {
          return _applyVpnSwitch(
            suppress: suppressForVpn,
            pendingProxy: pendingProxy,
            deferWebViewEnvironment: deferWebViewEnvironment,
          );
        }
        // 用户编辑排队时若 VPN 接管或释放了某个开关，该开关沿用最新状态。
        return _applySnapshot(
          restoreAtRequest.doh == _vpnRestore.doh
              ? settings
              : settings.copyWith(dohEnabled: _applied.dohEnabled),
          restoreAtRequest.proxy == _vpnRestore.proxy
              ? proxy
              : proxy.copyWith(enabled: _appliedProxy.enabled),
          forceRestart: forceRestart,
          deferWebViewEnvironment: deferWebViewEnvironment,
          autoStartWebViewEnvironment: autoStartWebViewEnvironment,
        );
      });
    } finally {
      _applyDepth--;
      if (_applyIdle) {
        _setPendingStart(false);
        if (!deferWebViewEnvironment) {
          final elapsed = DateTime.now().difference(startedAt);
          const minDuration = Duration(milliseconds: 400);
          if (elapsed < minDuration) {
            await Future<void>.delayed(minDuration - elapsed);
          }
        }
        if (_applyIdle) {
          isApplying.value = false;
          await refreshDnsCacheStats();
          _touch();
        }
      }
    }
  }

  bool get _applyIdle => _applyDepth == 0 && _applyDebounce == null;

  Future<bool> _applySnapshot(
    NetworkSettings settings,
    ProxySettings proxy, {
    _VpnRestore? vpnRestore,
    required bool forceRestart,
    required bool deferWebViewEnvironment,
    required bool autoStartWebViewEnvironment,
  }) async {
    // VPN 使用生效配置切换出口，不能据此认定上次被拒绝的用户编辑已修正。
    final keepEditFailure =
        vpnRestore != null &&
        _lastStartFailed &&
        !_lastFailureFromVpn &&
        _coreService.isRunning;
    var started = false;
    NetCoreStartFailure? failure;
    try {
      var webViewMitm = settings.dohEnabled || proxy.isValid;
      if (webViewMitm && !await _webViewMitmCaReady()) {
        // CA 没装好就做 MITM 只会换来证书失败重试风暴：WebView 不拦，
        // 核心照常启动——它是 dio 的网络栈，不能跟着 WebView 的条件一起停
        webViewMitm = false;
      }

      // per-device CA：iOS/macOS 用设备各自的 CA，其他平台可选
      String? caCertPem;
      String? caKeyPem;
      if (webViewMitm && _testEnsureCaReady != null) {
        if (!await _testEnsureCaReady()) {
          webViewMitm = false;
        }
      } else if (webViewMitm && await CertPreferenceService.usePerDevice()) {
        final certService = PerDeviceCertService.instance;
        if (await ensurePerDeviceCaReady(certService: certService)) {
          caCertPem = certService.certPem;
          caKeyPem = certService.keyPem;
        } else {
          // 设备身份不可用时关闭拦截，不能让两个空字段触发内置 CA 兜底。
          webViewMitm = false;
          NetworkLogger.log(
            '[NetCore] 设备 CA 不可用，WebView 不走 MITM',
            level: 'warning',
          );
        }
      }

      final fingerprintCachePath = await _fingerprintCachePath();
      final fingerprintUserAgent = Platform.isWindows
          ? AppConstants.initializedUserAgent
          : await AppConstants.getUserAgent();
      // WebView2 已创建的环境和运行中的核心都依赖原端口，只有上次保存的端口可以替换。
      final fixedPort =
          WindowsWebViewEnvironmentService.instance.activeLocalProxyPort ??
          _coreService.port;
      started = await _coreService.start(
        NetCoreConfig(
          bindPort: fixedPort ?? settings.proxyPort ?? 0,
          bindPortIsCached: fixedPort == null && settings.proxyPort != null,
          enableDoh: settings.dohEnabled,
          dohServer: settings.dohEnabled ? settings.selectedServerUrl : null,
          dohServerEch: settings.dohEnabled ? settings.echServerUrl : null,
          echDnsPolicy: settings.echDnsPolicy,
          ipPreference: settings.ipPreference,
          upstreamProxy: proxy,
          // Windows 的系统代理由宿主读注册表；苹果与 Linux 由核心自行读取
          systemProxy: Platform.isWindows ? _windowsSystemProxy() : null,
          serverIp: settings.serverIp,
          webViewMitm: webViewMitm,
          fingerprintCachePath: fingerprintCachePath,
          http3CachePath: fingerprintCachePath == null
              ? null
              : '${File(fingerprintCachePath).parent.path}/http3_services.json',
          allowUncalibratedHttp3: settings.allowUncalibratedHttp3,
          // Windows 的 UA 读取需要本次代理对应的 Environment。
          // 核心先启动并确定代理地址，随后由现有采样流程核对真实 UA。
          fingerprintUserAgent: fingerprintUserAgent,
          fingerprintPreset:
              settings.fingerprintPreset == FingerprintPreset.automatic
              ? null
              : settings.fingerprintPreset,
          caCertPem: caCertPem,
          caKeyPem: caKeyPem,
        ),
        forceRestart: forceRestart,
      );

      if (!started) {
        failure = _coreService.lastStartFailure;
        // 重配置被拒绝时，已生效的 WebView 出口仍由原核心提供。
        if (_coreService.isRunning) return false;
        await _clearWebViewProxy(
          waitForEnvironment: !deferWebViewEnvironment,
          autoStartEnvironment: autoStartWebViewEnvironment,
        );
        return false;
      }
      final port = _coreService.port;
      final previous = _applied;
      final previousProxy = _appliedProxy;
      _applied = settings.copyWith(proxyPort: port);
      _appliedProxy = proxy;
      if (vpnRestore != null) {
        _vpnRestore = vpnRestore;
        if (previous.dohEnabled != settings.dohEnabled) {
          notifier.value = current.copyWith(dohEnabled: settings.dohEnabled);
        }
        if ((previousProxy.enabled != proxy.enabled || vpnRestore.proxy) &&
            _proxyService.current.enabled != proxy.enabled) {
          _publishingVpnProxy = true;
          try {
            await _proxyService.setEnabled(proxy.enabled);
          } finally {
            _publishingVpnProxy = false;
          }
        }
      }
      _updateResolverServer();
      _resolver.ipPreference = settings.ipPreference;
      if (previous.echDnsPolicy != settings.echDnsPolicy) {
        _resolver.echDnsPolicy = settings.echDnsPolicy;
        _coreService.configureEchDnsPolicy(settings.echDnsPolicy);
      }
      if (previous.fingerprintPreset != settings.fingerprintPreset) {
        FingerprintTemplateService.instance.reset();
      }
      if (!keepEditFailure) _setStartFailed(false);
      if (port != null && current.proxyPort != port) {
        notifier.value = current.copyWith(proxyPort: port);
        _touch();
      }
      final saved = await _saveApplied();

      // WebView：需要 MITM 时全量指向核心；直连模式下若开启主站协议对齐则仅对主站挂零 MITM 隧道
      await _syncWebViewProxyState(
        webViewMitmOverride: webViewMitm,
        waitForEnvironment: !deferWebViewEnvironment,
        autoStartEnvironment: autoStartWebViewEnvironment,
      );
      // 直连模式下 WebView 不经过核心，指纹只能靠探针采样
      if (port != null &&
          settings.fingerprintPreset == FingerprintPreset.automatic) {
        final validation = FingerprintTemplateService.instance.ensure(
          port,
          waitForH3: false,
        );
        if (Platform.isWindows &&
            fingerprintUserAgent == null &&
            !deferWebViewEnvironment) {
          // 运行期切换配置且尚未缓存真实 UA 时，复用同一次采样任务核对模板。
          // 冷启动首帧前不阻塞 runApp()，改由后台异步完成。
          await validation;
        } else {
          unawaited(validation);
        }
      }
      return saved;
    } finally {
      // 准备配置或调用控制端抛异常时，也要结束等待并允许重试。
      if (!started && !keepEditFailure) {
        _setStartFailed(true, failure: failure, fromVpn: vpnRestore != null);
      }
    }
  }

  /// WebView MITM 的前置条件：Windows 要装好受信任 CA，macOS 要钥匙串信任。
  Future<bool> _webViewMitmCaReady() async {
    final testEnsureCaReady = _testEnsureCaReady;
    if (testEnsureCaReady != null) {
      return testEnsureCaReady();
    }
    if (Platform.isWindows &&
        !await WindowsCertTrustService.instance.isInstalled()) {
      NetworkLogger.log(
        '[NetCore] Windows 缺少受信任 CA，WebView 不走 MITM',
        level: 'warning',
      );
      return false;
    }
    if (Platform.isMacOS && !await ProxyCertificate.ensureKeychainTrust()) {
      NetworkLogger.log(
        '[NetCore] macOS CA 未被钥匙串信任，WebView 不走 MITM',
        level: 'warning',
      );
      return false;
    }
    return true;
  }

  /// Windows 的系统代理：注册表里读到的地址直接作为核心的上游。
  NetCoreProxy? _windowsSystemProxy() {
    final url = SystemProxyService.instance.effectiveProxyUrl;
    if (url == null) return null;
    final parsed = Uri.tryParse(url);
    if (parsed == null || parsed.host.isEmpty || parsed.port == 0) return null;
    return NetCoreProxy(
      host: parsed.host,
      port: parsed.port,
      protocol: parsed.scheme.startsWith('socks') ? 'socks5' : 'http',
    );
  }

  /// 确保 per-device CA 已落盘并加载就绪。
  ///
  /// 统一委派给 [PerDeviceCertService.ensureCaCert] 的单一串行队列，
  /// 不绕过队列读取 `isLoaded`，避免紧随 `reset()` 之后读到已清空的 PEM，
  /// 由队列在后台控制 Isolate 异步生成并原子发布，杜绝双写者竞态导致内存与磁盘 CA 分裂。
  @visibleForTesting
  Future<bool> ensurePerDeviceCaReady({PerDeviceCertService? certService}) {
    final service = certService ?? PerDeviceCertService.instance;
    return service.ensureCaCert();
  }

  /// 指纹模板缓存文件：冷启动即可按模板出站，不必等 WebView 再经过一次。
  Future<String?> _fingerprintCachePath() async {
    try {
      final dir = await getApplicationSupportDirectory();
      final core = Directory('${dir.path}/net_core');
      if (!await core.exists()) {
        await core.create(recursive: true);
      }
      return '${core.path}/fingerprint_template.json';
    } catch (e) {
      NetworkLogger.log('[NetCore] 指纹缓存目录不可用: $e', level: 'warning');
      return null;
    }
  }

  void _setStartFailed(
    bool value, {
    NetCoreStartFailure? failure,
    bool fromVpn = false,
  }) {
    _lastFailureFromVpn = fromVpn;
    if (_lastStartFailed == value && _lastStartFailure == failure) return;
    _lastStartFailed = value;
    _lastStartFailure = failure;
    _touch();
  }

  void _setPendingStart(bool value) {
    if (_pendingStart == value) return;
    _pendingStart = value;
    _touch();
  }

  Future<void> restartProxy() async {
    if (_prefs == null) return;
    _beginApply();
    await _applyProxyState(forceRestart: true);
    _touch();
  }

  /// 检查核心是否仍然存活，若已意外停止则自动重启。
  ///
  /// 前台恢复已由连通性服务核对出口并按需重置连接，这里只处理核心与系统代理。
  Future<void> ensureProxyAlive() async {
    if (!_coreService.isRunning) {
      await restartProxy();
      return;
    }
    // 挂起期间系统代理可能变了（安卓的变化不会通知过来），有变化会触发重启
    await _coreService.refreshSystemProxy();
  }

  /// 立即冲刷代理变更的防抖队列（如冷启动 VPN 恢复/压制上游代理后），
  /// 消除 350ms 防抖窗口，保证最终代理在创建 Windows WebView2 Environment 前已落定。
  Future<void> flushPendingProxySync({
    bool deferWebViewEnvironment = false,
  }) async {
    if (_prefs == null) return;
    final defer = deferWebViewEnvironment || _isDeferringWebViewEnvironment;
    await _applyProxyState(
      deferWebViewEnvironment: defer,
      autoStartWebViewEnvironment: !defer,
    );
    _touch();
  }

  void _scheduleApplyProxyState() {
    if (!_isDeferringWebViewEnvironment) {
      _beginApply();
    }
    _applyDebounce?.cancel();
    _applyDebounce = Timer(const Duration(milliseconds: 350), () async {
      final defer = _isDeferringWebViewEnvironment;
      await _applyProxyState(
        deferWebViewEnvironment: defer,
        autoStartWebViewEnvironment: !defer,
      );
      _touch();
    });
  }

  void _beginApply() {
    _wasRunningBeforeApply = _coreService.isRunning;
    _setPendingStart(true);
    if (!isApplying.value) {
      isApplying.value = true;
    }
  }

  _WebViewProxyMode _webViewProxyMode = _WebViewProxyMode.none;

  /// 已向 WebView 登记本地代理覆盖（含全量 MITM 或主站零 MITM 隧道）。
  /// 供日志区分核心提供 MITM 与平台实际接受代理设置这两个阶段。
  bool get webViewProxyOverrideRegistered =>
      _webViewProxyMode != _WebViewProxyMode.none;

  /// 当前是否仅对主站域名启用了零 MITM 的本地 TCP 隧道。
  bool get webViewSiteTunnelActive =>
      _webViewProxyMode == _WebViewProxyMode.siteTunnel;

  bool get _shouldUseWebViewSiteTunnel =>
      supportsWebViewSiteTunnel &&
      _applied.webViewSiteTunnelEnabled &&
      !_needsWebViewMitm &&
      !WebViewAdapterSettingsService.instance.effectiveEnabled;

  Future<bool> _isSiteTunnelPlatformSupported() async {
    if (Platform.isAndroid) {
      final hasOverride = await webview.WebViewFeature.isFeatureSupported(
        webview.WebViewFeature.proxyOverride,
      );
      if (!hasOverride) return false;
      return webview.WebViewFeature.isFeatureSupported(
        webview.WebViewFeature.reverseBypass,
      );
    }
    if (Platform.isIOS) return _isiOS17OrAbove();
    if (Platform.isMacOS) return _isMacOS14OrAbove();
    return false;
  }

  /// 零 MITM 主站共用出口额外覆盖的挑战验证域名，确保验证脚本与主站走同一代理出口。
  static const List<String> siteTunnelExtraDomains = [
    'challenges.cloudflare.com',
  ];

  /// 构造仅限主站及 CF 挑战域名的零 MITM TCP 隧道代理规则。
  @visibleForTesting
  static webview.ProxySettings buildSiteTunnelProxySettings({
    required int port,
    required String baseHost,
    required bool isAndroid,
  }) {
    final host = baseHost.toLowerCase();
    final domains = <String>{host, ...siteTunnelExtraDomains}.toList();
    if (isAndroid) {
      return webview.ProxySettings(
        proxyRules: [
          webview.ProxyRule(
            url: 'http://127.0.0.1:$port',
            schemeFilter: webview.ProxySchemeFilter.https,
          ),
        ],
        bypassRules: [
          for (final domain in domains) ...[domain, '*.$domain'],
        ],
        // 必须移除隐式规则（localhost / 127.0.0.1），否则 reverseBypass 会把本地探针反向卷入代理。
        removeImplicitRules: true,
        reverseBypassEnabled: true,
      );
    }
    return webview.ProxySettings(
      proxyRules: [
        webview.ProxyRule(url: 'http://127.0.0.1:$port', matchDomains: domains),
      ],
    );
  }

  Future<void> _syncWebViewProxyState({
    bool? webViewMitmOverride,
    bool waitForEnvironment = true,
    bool autoStartEnvironment = true,
  }) async {
    final useMitm = webViewMitmOverride ?? webViewUsesCoreMitm;
    if (useMitm) {
      await _applyWebViewProxy(
        waitForEnvironment: waitForEnvironment,
        autoStartEnvironment: autoStartEnvironment,
      );
    } else if (_coreService.isRunning && _shouldUseWebViewSiteTunnel) {
      await _applySiteTunnelWebViewProxy();
    } else {
      await _clearWebViewProxy(
        waitForEnvironment: waitForEnvironment,
        autoStartEnvironment: autoStartEnvironment,
      );
    }
  }

  Future<void> _applySiteTunnelWebViewProxy() async {
    final port = _coreService.port;
    if (port == null) return;
    if (!await _isSiteTunnelPlatformSupported()) {
      await _clearWebViewProxy();
      return;
    }
    final baseHost = Uri.parse(AppConstants.baseUrl).host;
    if (baseHost.isEmpty) return;
    try {
      await webview.ProxyController.instance().setProxyOverride(
        settings: buildSiteTunnelProxySettings(
          port: port,
          baseHost: baseHost,
          isAndroid: Platform.isAndroid,
        ),
      );
      _webViewProxyMode = _WebViewProxyMode.siteTunnel;
      NetworkLogger.log(
        '[WebView] 主站协议对齐隧道已启用 -> 127.0.0.1:$port (domain=$baseHost, 零 MITM)',
      );
    } catch (e) {
      NetworkLogger.log('[WebView] 主站协议对齐隧道设置失败: $e', level: 'error');
    }
  }

  Future<void> _applyWebViewProxy({
    bool waitForEnvironment = true,
    bool autoStartEnvironment = true,
  }) async {
    final port = _coreService.port;
    if (port == null) return;

    if (WindowsWebViewEnvironmentService.instance.isSupported) {
      try {
        final applied = await WindowsWebViewEnvironmentService.instance
            .setProxy(
              'http://127.0.0.1:$port',
              waitForEnvironment: waitForEnvironment,
              autoStartEnvironment: autoStartEnvironment,
            );
        _webViewProxyMode = _WebViewProxyMode.mitm;
        NetworkLogger.log(
          applied
              ? '[WebView] WebView2 代理已设置 -> 127.0.0.1:$port'
              : '[WebView] WebView2 代理已登记，重启应用后生效 -> '
                    '127.0.0.1:$port',
        );
      } catch (e) {
        NetworkLogger.log('[WebView] WebView2 代理设置失败: $e', level: 'error');
      }
      return;
    }

    // macOS 14 以下 / iOS 17 以下调用 setProxyOverride 可能报错
    if (!Platform.isAndroid &&
        !await _isMacOS14OrAbove() &&
        !await _isiOS17OrAbove()) {
      NetworkLogger.log(
        '[WebView] 系统版本不支持代理设置（需 macOS 14 / iOS 17），WebView 不经核心',
        level: 'warning',
      );
      return;
    }

    try {
      await webview.ProxyController.instance().setProxyOverride(
        settings: webview.ProxySettings(
          proxyRules: [webview.ProxyRule(url: 'http://127.0.0.1:$port')],
        ),
      );
      _webViewProxyMode = _WebViewProxyMode.mitm;
      NetworkLogger.log('[WebView] 代理已设置 -> 127.0.0.1:$port');
    } catch (e) {
      NetworkLogger.log('[WebView] 代理设置失败: $e', level: 'error');
    }
  }

  Future<bool> _clearWebViewProxy({
    bool waitForEnvironment = true,
    bool autoStartEnvironment = true,
  }) async {
    if (WindowsWebViewEnvironmentService.instance.isSupported) {
      try {
        final applied = await WindowsWebViewEnvironmentService.instance
            .setProxy(
              null,
              waitForEnvironment: waitForEnvironment,
              autoStartEnvironment: autoStartEnvironment,
            );
        _webViewProxyMode = _WebViewProxyMode.none;
        NetworkLogger.log(
          applied
              ? '[WebView] WebView2 代理已清除'
              : '[WebView] WebView2 代理清除已登记，重启应用后生效',
        );
        return applied;
      } catch (e) {
        NetworkLogger.log('[WebView] WebView2 代理清除失败: $e', level: 'error');
        return false;
      }
    }

    if (_webViewProxyMode == _WebViewProxyMode.none) return true;

    if (!Platform.isAndroid &&
        !await _isMacOS14OrAbove() &&
        !await _isiOS17OrAbove()) {
      return true;
    }
    try {
      await webview.ProxyController.instance().clearProxyOverride();
      _webViewProxyMode = _WebViewProxyMode.none;
      NetworkLogger.log('[WebView] 代理已清除');
      return true;
    } catch (e) {
      NetworkLogger.log('[WebView] 代理清除失败: $e', level: 'error');
      return false;
    }
  }

  static bool? _isMacOS14OrAboveCache;

  Future<bool> _isMacOS14OrAbove() async {
    if (!Platform.isMacOS) return false;
    if (_isMacOS14OrAboveCache != null) return _isMacOS14OrAboveCache!;
    final info = await DeviceInfoPlugin().macOsInfo;
    // 修复：majorVersion 对应 macOS 大版本，如 macOS 14 (Sonoma) => majorVersion == 14 ≠ Darwin 23
    _isMacOS14OrAboveCache = info.majorVersion >= 14;
    return _isMacOS14OrAboveCache!;
  }

  static bool? _isiOS17OrAboveCache;

  Future<bool> _isiOS17OrAbove() async {
    if (!Platform.isIOS) return false;
    if (_isiOS17OrAboveCache != null) return _isiOS17OrAboveCache!;
    final info = await DeviceInfoPlugin().iosInfo;
    final major = int.tryParse(info.systemVersion.split('.').first) ?? 0;
    _isiOS17OrAboveCache = major >= 17;
    return _isiOS17OrAboveCache!;
  }

  void _touch() {
    _version++;
    // 通过重新赋值触发监听器更新
    notifier.value = notifier.value.copyWith();
  }

  void _handleProxySettingsChanged() {
    if (_prefs == null) return;
    if (_publishingVpnProxy) {
      // 只跳过本次同步发出的通知，期间用户继续编辑仍要进入防抖队列。
      _publishingVpnProxy = false;
      return;
    }
    _scheduleApplyProxyState();
    _touch();
  }

  Future<void> _handleSystemProxyChanged() async {
    if (_prefs == null || !Platform.isWindows || !_coreService.isRunning) {
      return;
    }
    // 注册表变化不应重试被拒绝的草稿，也不能取消正在防抖的用户编辑。
    try {
      await _coreService.refreshSystemProxy(readProxy: _windowsSystemProxy);
      _touch();
    } catch (error) {
      NetworkLogger.log(
        '[Network] 更新系统代理失败（${error.runtimeType}）',
        level: 'warning',
      );
    }
  }

  /// 刷新 DNS 缓存条目数（设置页展示）。
  Future<void> refreshDnsCacheStats() async {
    final cache = await _coreService.dnsCache(includeRecords: false);
    dnsCacheStatsNotifier.value = cache.entryCount;
  }

  /// DNS 缓存明细，按域名、类型排序。
  Future<List<NetCoreDnsRecord>> dnsCacheRecords() async {
    final records = [...(await _coreService.dnsCache()).records];
    records.sort((a, b) {
      final hostOrder = a.host.compareTo(b.host);
      if (hostOrder != 0) return hostOrder;
      return _dnsCacheRecordKindOrder(a.kind)
          .compareTo(_dnsCacheRecordKindOrder(b.kind));
    });
    return records;
  }

  Future<void> clearDnsCache() async {
    await _coreService.clearDnsCache();
    await refreshDnsCacheStats();
  }

  /// 清空缓存并丢弃连接池，下次请求重新解析。返回预热的域名数（核心按需解析，不预热）。
  Future<int> forceRefreshDnsCache() async {
    await _coreService.clearDnsCache();
    await _coreService.resetConnections(
      reason: '手动刷新 DNS 缓存',
      clearRouteHistory: true,
    );
    await refreshDnsCacheStats();
    return 0;
  }

  int _dnsCacheRecordKindOrder(String kind) {
    switch (kind) {
      case 'preferred_ip':
        return 0;
      case 'ip':
        return 1;
      case 'ech':
        return 2;
      case 'ech_negative':
        return 3;
      default:
        return 4;
    }
  }

  String _resolveSelected(String selected, List<DohServer> customServers) {
    final allServers = [..._defaultServers, ...customServers];
    final found = allServers.any((s) => s.url == selected);
    return found ? selected : _defaultServers.first.url;
  }

  void _updateResolverServer() {
    final url = _applied.selectedServerUrl;
    _resolver.updateServer(url, bootstrapIps: _getBootstrapIps(url));
  }

  /// 获取选中服务器的 Bootstrap IP
  List<String> _getBootstrapIps(String url) {
    for (final server in _defaultServers.followedBy(_applied.customServers)) {
      if (server.url == url) return server.bootstrapIps;
    }
    return const [];
  }

  List<DohServer> _decodeServers(String? raw) {
    if (raw == null || raw.isEmpty) return const [];
    try {
      final list = jsonDecode(raw);
      if (list is List) {
        return list
            .whereType<Map>()
            .map((e) => DohServer.fromJson(e.cast<String, dynamic>()))
            .toList();
      }
    } catch (_) {}
    return const [];
  }

  String get testHost {
    final baseUri = Uri.tryParse(AppConstants.baseUrl);
    return baseUri?.host ?? 'example.com';
  }
}

/// 默认 DOH 服务器列表
/// Bootstrap IP 来源：各 DNS 提供商官方文档
/// Chrome 也是这样实现的：预置 IP 地址，直接连接，不需要先 DNS 解析
const List<DohServer> _defaultServers = [
  DohServer(
    name: 'DNSPod',
    url: 'https://doh.pub/dns-query',
    bootstrapIps: ['1.12.12.12', '120.53.53.53'],
  ),
  DohServer(
    name: '腾讯 DNS',
    url: 'https://dns.pub/dns-query',
    bootstrapIps: ['119.29.29.29', '119.28.28.28'],
  ),
  DohServer(
    name: 'Cloudflare',
    url: 'https://cloudflare-dns.com/dns-query',
    bootstrapIps: [
      '1.1.1.1',
      '1.0.0.1',
      '2606:4700:4700::1111',
      '2606:4700:4700::1001',
    ],
  ),
  DohServer(
    name: 'Canadian Shield',
    url: 'https://private.canadianshield.cira.ca/dns-query',
  ),
  DohServer(
    name: '阿里 DNS',
    url: 'https://dns.alidns.com/dns-query',
    bootstrapIps: [
      '223.5.5.5',
      '223.6.6.6',
      '2400:3200::1',
      '2400:3200:baba::1',
    ],
  ),
  DohServer(
    name: 'Quad9',
    url: 'https://dns.quad9.net/dns-query',
    bootstrapIps: ['9.9.9.9', '149.112.112.112', '2620:fe::fe', '2620:fe::9'],
  ),
  DohServer(
    name: 'Google',
    url: 'https://dns.google/dns-query',
    bootstrapIps: [
      '8.8.8.8',
      '8.8.4.4',
      '2001:4860:4860::8888',
      '2001:4860:4860::8844',
    ],
  ),
];
