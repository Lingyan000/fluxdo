import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../network_logger.dart';
import 'doh/network_settings_service.dart';
import 'system_proxy_service.dart';
import 'windows_vpn_adapter_detector.dart';

/// VPN 自动切换的判定方式。
enum VpnDetectionMode {
  automatic,
  forceActive,
  forceInactive;

  static VpnDetectionMode fromString(String? value) {
    return VpnDetectionMode.values.firstWhere(
      (mode) => mode.name == value,
      orElse: () => VpnDetectionMode.automatic,
    );
  }
}

/// VPN 自动切换服务
///
/// 检测到 VPN 开启时自动关闭 DOH 和上游代理，VPN 关闭后自动恢复。
/// 由网络设置服务统一保存开关和恢复标记。自动切换失败时保留原状态，供后续重试。
class VpnAutoToggleService {
  VpnAutoToggleService._();
  static final VpnAutoToggleService instance = VpnAutoToggleService._();

  static const _keyEnabled = 'vpn_auto_toggle_enabled';
  static const _keyDetectionMode = 'vpn_detection_mode';

  SharedPreferences? _prefs;

  /// 功能是否启用
  final enabledNotifier = ValueNotifier<bool>(false);

  /// 当前是否检测到 VPN
  final vpnActiveNotifier = ValueNotifier<bool>(false);

  /// 自动判定 / 强制视为 VPN / 强制视为非 VPN。
  final detectionModeNotifier = ValueNotifier<VpnDetectionMode>(
    VpnDetectionMode.automatic,
  );

  /// 压制标记变化通知（UI 据此刷新"VPN 断开后是否启用"的意图显示）
  final suppressionNotifier = ValueNotifier<int>(0);

  @visibleForTesting
  NetworkSettingsService? debugNetworkSettingsService;

  @visibleForTesting
  Future<bool> Function()? debugWindowsVpnActiveOverride;

  NetworkSettingsService get _networkSettingsService =>
      debugNetworkSettingsService ?? NetworkSettingsService.instance;

  /// Windows 网卡枚举是异步的。只允许最后一次网络变化的结果生效，避免较慢的
  /// 旧枚举覆盖较新的连接状态。
  int _windowsDetectionGeneration = 0;
  List<ConnectivityResult> _lastConnectivityResults = const [];
  bool _lastHasWindowsVpnAdapter = false;
  bool _shouldSuppress = false;

  /// Windows 开关 TUN 网卡 / 系统代理常常不产生 connectivity 事件,单靠事件
  /// 驱动会漏检(用户开了网卡界面却一直显示"VPN 未连接")。补两条信号:
  /// - 订阅 [SystemProxyService.version](其内部已有 10s 注册表节拍);
  /// - 低频异步兜底重检网卡。检测本身是异步枚举,不落在 UI 帧上,
  ///   与曾导致周期性卡顿的 3s 同步轮询不同。
  Timer? _windowsFallbackTimer;
  static const _windowsFallbackInterval = Duration(seconds: 15);

  void _ensureWindowsSignalWatch() {
    if (_windowsFallbackTimer != null ||
        !Platform.isWindows ||
        debugWindowsVpnActiveOverride != null) {
      return;
    }
    SystemProxyService.instance.version.addListener(_redetectWindows);
    _windowsFallbackTimer = Timer.periodic(
      _windowsFallbackInterval,
      (_) => _redetectWindows(),
    );
  }

  void _redetectWindows() {
    final generation = ++_windowsDetectionGeneration;
    unawaited(_detectWindowsVpnAndApply(_lastConnectivityResults, generation));
  }

  void _bumpSuppression() => suppressionNotifier.value++;

  bool get enabled => enabledNotifier.value;
  bool get vpnActive => vpnActiveNotifier.value;
  VpnDetectionMode get detectionMode => detectionModeNotifier.value;

  @visibleForTesting
  static bool resolveVpnActive({
    required List<ConnectivityResult> connectivityResults,
    required bool hasWindowsVpnAdapter,
    bool systemProxyEnabled = false,
  }) {
    return connectivityResults.contains(ConnectivityResult.vpn) ||
        hasWindowsVpnAdapter ||
        systemProxyEnabled;
  }

  /// TUN 名称识别目前仅补充状态展示，不扩大自动压制的触发范围。
  ///
  /// Windows 上部分 TUN 被报告为以太网；若仅因名称命中就立即关闭 DoH/上游
  /// 代理，会让正在使用的传输适配器在启动阶段切换，改变 Dio 的 TLS/CF 信任
  /// 上下文。先保持上游原有语义：只有 connectivity_plus 明确报告 VPN 时才
  /// 执行自动压制。
  @visibleForTesting
  static bool shouldAutoSuppress(List<ConnectivityResult> connectivityResults) {
    return connectivityResults.contains(ConnectivityResult.vpn);
  }

  @visibleForTesting
  static bool resolveDetection({
    required bool automaticValue,
    required VpnDetectionMode mode,
  }) {
    return switch (mode) {
      VpnDetectionMode.automatic => automaticValue,
      VpnDetectionMode.forceActive => true,
      VpnDetectionMode.forceInactive => false,
    };
  }

  /// DOH 是否被 VPN 压制
  bool get isDohSuppressed =>
      _prefs?.getBool(NetworkSettingsService.vpnRestoreDohKey) ?? false;

  /// 代理是否被 VPN 压制
  bool get isProxySuppressed =>
      _prefs?.getBool(NetworkSettingsService.vpnRestoreProxyKey) ?? false;

  void initialize(SharedPreferences prefs) {
    _prefs = prefs;
    // 默认开启:per-device CA/DoH 网关在 VPN 活跃时容易拖慢连接,VPN 用户
    // 不该还得手动来这页找开关。
    enabledNotifier.value = prefs.getBool(_keyEnabled) ?? true;
    detectionModeNotifier.value = VpnDetectionMode.fromString(
      prefs.getString(_keyDetectionMode),
    );
  }

  /// 开关控制
  Future<void> setEnabled(bool value) async {
    enabledNotifier.value = value;
    await _prefs?.setBool(_keyEnabled, value);

    // 开关功能时立即重检一次,不等兜底周期
    if (value && Platform.isWindows) {
      SystemProxyService.instance.refresh();
      _redetectWindows();
    }

    await _syncSettings();
  }

  Future<void> setDetectionMode(VpnDetectionMode mode) async {
    if (detectionModeNotifier.value == mode) return;
    detectionModeNotifier.value = mode;
    await _prefs?.setString(_keyDetectionMode, mode.name);
    // 先按缓存信号立即刷新 UI,再发起一次真实重检(异步),
    // 避免用户切回"自动"后要等下一个兜底周期才看到真实状态。
    await _applyLastKnownState();
    if (Platform.isWindows) {
      SystemProxyService.instance.refresh();
      _redetectWindows();
    }
  }

  /// 由 ConnectivityService 调用
  void handleConnectivityChanged(List<ConnectivityResult> results) {
    _lastConnectivityResults = results;
    if (Platform.isWindows) {
      final generation = ++_windowsDetectionGeneration;
      unawaited(_detectWindowsVpnAndApply(results, generation));
      return;
    }
    final hasVpn = results.contains(ConnectivityResult.vpn);
    unawaited(_applyVpnState(hasVpn, shouldSuppress: hasVpn));
  }

  Future<void> _detectWindowsVpnAndApply(
    List<ConnectivityResult> results,
    int generation,
  ) async {
    final adapterStatus = await WindowsVpnAdapterDetector.detect();
    if (generation != _windowsDetectionGeneration) return;
    _lastHasWindowsVpnAdapter = adapterStatus.active;
    await _applyVpnState(
      resolveVpnActive(
        connectivityResults: results,
        hasWindowsVpnAdapter: adapterStatus.active,
        systemProxyEnabled:
            SystemProxyService.instance.effectiveProxyUrl != null,
      ),
      shouldSuppress: shouldAutoSuppress(results),
    );
  }

  Future<void> _applyVpnState(
    bool hasVpn, {
    required bool shouldSuppress,
    bool deferWebViewEnvironment = false,
  }) async {
    final mode = detectionMode;
    final effectiveVpnActive = resolveDetection(
      automaticValue: hasVpn,
      mode: mode,
    );
    final effectiveShouldSuppress = resolveDetection(
      automaticValue: shouldSuppress,
      mode: mode,
    );
    vpnActiveNotifier.value = effectiveVpnActive;
    _shouldSuppress = effectiveShouldSuppress;

    await _syncSettings(deferWebViewEnvironment: deferWebViewEnvironment);
  }

  Future<void> _applyLastKnownState() {
    return _applyVpnState(
      resolveVpnActive(
        connectivityResults: _lastConnectivityResults,
        hasWindowsVpnAdapter: _lastHasWindowsVpnAdapter,
        systemProxyEnabled:
            Platform.isWindows &&
            SystemProxyService.instance.effectiveProxyUrl != null,
      ),
      shouldSuppress: shouldAutoSuppress(_lastConnectivityResults),
    );
  }

  /// 启动时同步一次 VPN 状态，避免首个请求发出后再切换网络配置。
  ///
  /// [deferWebViewEnvironment] 为 true 时（冷启动首帧前调用），透传给
  /// [NetworkSettingsService.syncVpnSettings] 避免反手阻塞在 Windows WebView2
  /// Environment 创建上。
  Future<void> syncInitialState(
    List<ConnectivityResult> results, {
    bool deferWebViewEnvironment = false,
  }) async {
    _lastConnectivityResults = results;
    _ensureWindowsSignalWatch();
    final generation = ++_windowsDetectionGeneration;
    final hasWindowsVpnAdapter = debugWindowsVpnActiveOverride != null
        ? await debugWindowsVpnActiveOverride!()
        : (Platform.isWindows
              ? (await WindowsVpnAdapterDetector.detect()).active
              : false);
    if (generation != _windowsDetectionGeneration) return;
    _lastHasWindowsVpnAdapter = hasWindowsVpnAdapter;
    final hasVpn = resolveVpnActive(
      connectivityResults: results,
      hasWindowsVpnAdapter: hasWindowsVpnAdapter,
      systemProxyEnabled:
          Platform.isWindows &&
          SystemProxyService.instance.effectiveProxyUrl != null,
    );
    await _applyVpnState(
      hasVpn,
      shouldSuppress: shouldAutoSuppress(results),
      deferWebViewEnvironment: deferWebViewEnvironment,
    );
  }

  /// 设置页重试时按当前 VPN 状态重新计算目标，避免只重启原来的出口。
  Future<void> retrySwitch() => _syncSettings();

  Future<void> _syncSettings({bool deferWebViewEnvironment = false}) async {
    if (_prefs == null) return;
    // 关闭自动切换时仍须恢复以前自动关闭的项，包括上次退出前未恢复成功的项。
    final suppress = enabled && _shouldSuppress;
    final previous = (isDohSuppressed, isProxySuppressed);
    try {
      final saved = await _networkSettingsService.syncVpnSettings(
        suppress: suppress,
        deferWebViewEnvironment: deferWebViewEnvironment,
      );
      if (!saved) {
        NetworkLogger.log('[VpnAutoToggle] 自动切换未完成，保留恢复标记', level: 'warning');
      }
    } catch (error) {
      // 连接变更可能从后台触发，后续检测仍须能继续处理。
      NetworkLogger.log(
        '[VpnAutoToggle] 自动切换失败（${error.runtimeType}）',
        level: 'warning',
      );
    } finally {
      if (previous != (isDohSuppressed, isProxySuppressed)) _bumpSuppression();
    }
  }

  /// VPN 接管期间用户拨动开关，只改变断开后是否启用的意图。
  Future<void> setDohSuppressed(bool wantEnabled) async {
    await _networkSettingsService.setVpnRestoreIntent(doh: wantEnabled);
    _bumpSuppression();
  }

  Future<void> setProxySuppressed(bool wantEnabled) async {
    await _networkSettingsService.setVpnRestoreIntent(proxy: wantEnabled);
    _bumpSuppression();
  }
}
