import 'dart:async';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';
import 'package:fluxdo/services/network/doh/ech_dns_policy.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:fluxdo/services/network/proxy/proxy_settings_service.dart';
import 'package:fluxdo/services/network/vpn_auto_toggle_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/edge_select_preferences.dart';

class _Core extends Fake implements NetCoreService {
  final requests = <NetCoreConfig>[];
  Future<bool> Function(NetCoreConfig)? onStart;
  NetCoreConfig? active;

  @override
  bool get isRunning => active != null;

  @override
  int? get port => isRunning ? 18765 : null;

  @override
  NetCoreStartFailure? get lastStartFailure => null;

  @override
  bool configureEchDnsPolicy(EchDnsPolicy policy) => true;

  @override
  Future<bool> start(NetCoreConfig config, {bool forceRestart = false}) async {
    requests.add(config);
    if (onStart != null && !await onStart!(config)) return false;
    active = config;
    return true;
  }

  @override
  Future<NetCoreDnsCache> dnsCache({bool includeRecords = true}) async =>
      const NetCoreDnsCache.empty();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const restoreDoh = 'vpn_suppressed_doh';
  const restoreProxy = 'vpn_suppressed_proxy';
  const dohKey = 'doh_enabled';
  const proxyKey = 'http_proxy_enabled';
  final vpn = VpnAutoToggleService.instance;
  late _Core core;
  late NetworkSettingsService network;
  late ProxySettingsService proxy;
  late SharedPreferences prefs;

  Future<void> open({
    SharedPreferences? storage,
    NetCoreService? native,
  }) async {
    core = _Core();
    proxy = ProxySettingsService.forTesting();
    network = NetworkSettingsService.forTesting(
      coreService: native ?? core,
      proxyService: proxy,
      ensureCaReady: () async => false,
      attachListeners: true,
    );
    addTearDown(network.disposeForTesting);
    await network.initialize(
      storage ?? prefs,
      deferWebViewEnvironmentStart: true,
    );
    vpn.debugNetworkSettingsService = network;
    vpn.debugWindowsVpnActiveOverride = () async => false;
    vpn.initialize(prefs);
  }

  Future<void> start(
    Map<String, Object> values, {
    bool Function(String)? onWrite,
    NetCoreService? native,
  }) async {
    SharedPreferences.setMockInitialValues({
      NetworkSettingsService.fingerprintPresetKey: 'android-chrome149',
      'http_proxy_host': 'proxy.test',
      'http_proxy_port': 8080,
      ...values,
    });
    prefs = await SharedPreferences.getInstance();
    await open(
      storage: onWrite == null
          ? prefs
          : EdgeSelectTestPreferences(prefs, onWrite: onWrite),
      native: native,
    );
  }

  Future<void> sync(bool connected) => vpn.syncInitialState([
    connected ? ConnectivityResult.vpn : ConnectivityResult.wifi,
  ], deferWebViewEnvironment: true);

  tearDown(() {
    vpn.debugNetworkSettingsService = null;
    vpn.debugWindowsVpnActiveOverride = null;
  });

  test('恢复 DoH 被拒绝后仍保留标记，冷启动再恢复', () async {
    await start({restoreDoh: true, dohKey: false});
    core.onStart = (_) async => false;
    await sync(false);
    expect(network.lastStartFailed, isTrue);
    expect(network.current.dohEnabled, isFalse);
    await prefs.reload();
    expect(prefs.getBool(restoreDoh), isTrue);
    expect(prefs.getBool(dohKey), isFalse);
    await open();
    await sync(false);
    expect(core.active!.enableDoh, isTrue);
    await prefs.reload();
    expect(prefs.getBool(dohKey), isTrue);
    expect(prefs.containsKey(restoreDoh), isFalse);
  });

  test('自动关闭被拒绝时不留下错误的恢复标记', () async {
    await start({dohKey: true, proxyKey: true});
    core.onStart = (_) async => false;
    await sync(true);
    await prefs.reload();
    expect(prefs.getBool(restoreDoh), isNot(true));
    expect(prefs.getBool(restoreProxy), isNot(true));
    expect(prefs.getBool(dohKey), isTrue);
    expect(prefs.getBool(proxyKey), isTrue);
    expect(network.current.dohEnabled, isTrue);
    expect(proxy.current.enabled, isTrue);
    expect(core.requests, hasLength(2));
    expect(core.requests.last.enableDoh, isFalse);
    expect(core.requests.last.upstreamProxy!.enabled, isFalse);
    expect(network.lastStartFailed, isTrue);
    await sync(false);
    expect(network.lastStartFailed, isFalse);
    expect(core.requests, hasLength(2));
  });

  test('两个开关只重配一次，恢复遇到控制异常后可原样重试', () async {
    await start({dohKey: true, proxyKey: true});
    await sync(true);
    expect(core.requests, hasLength(2));
    expect(core.active!.enableDoh, isFalse);
    expect(core.active!.upstreamProxy!.enabled, isFalse);
    expect(network.pendingStart, isFalse);
    expect(network.isApplying.value, isFalse);
    await sync(true);
    expect(core.requests, hasLength(2));
    core.onStart = (_) async => throw StateError('控制中断');
    await sync(false);
    await prefs.reload();
    expect(prefs.getBool(restoreDoh), isTrue);
    expect(prefs.getBool(restoreProxy), isTrue);
    expect(prefs.getBool(dohKey), isFalse);
    expect(prefs.getBool(proxyKey), isFalse);
    expect(network.current.dohEnabled, isFalse);
    expect(proxy.current.enabled, isFalse);
    expect(network.lastStartFailed, isTrue);
    expect(network.lastFailureFromVpn, isTrue);
    core.onStart = null;
    await vpn.retrySwitch();
    expect(core.active!.upstreamProxy!.enabled, isTrue);
    await sync(false);
    expect(core.requests, hasLength(4));
    expect(core.active!.enableDoh, isTrue);
    expect(core.active!.upstreamProxy!.enabled, isTrue);
    expect(network.lastStartFailed, isFalse);
    expect(network.lastFailureFromVpn, isFalse);
    await prefs.reload();
    expect(prefs.containsKey(restoreDoh), isFalse);
    expect(prefs.containsKey(restoreProxy), isFalse);
  });

  test('核心等待期间不提前写入，反向切换按最新状态恢复', () async {
    await start({dohKey: true, proxyKey: true});
    final entered = Completer<void>();
    final release = Completer<bool>();
    core.onStart = (_) {
      entered.complete();
      return release.future;
    };
    final connecting = sync(true);
    await entered.future;
    expect(prefs.containsKey(restoreDoh), isFalse);
    expect(prefs.containsKey(restoreProxy), isFalse);
    expect(network.current.dohEnabled, isTrue);
    expect(proxy.current.enabled, isTrue);
    final disconnecting = sync(false);
    await Future<void>.delayed(Duration.zero);
    expect(core.requests, hasLength(2));
    core.onStart = null;
    release.complete(true);
    await Future.wait([connecting, disconnecting]);
    expect(core.requests, hasLength(3));
    expect(core.active!.enableDoh, isTrue);
    expect(core.active!.upstreamProxy!.enabled, isTrue);
    expect(vpn.isDohSuppressed, isFalse);
    expect(vpn.isProxySuppressed, isFalse);
    expect(prefs.getBool(dohKey), isTrue);
    expect(prefs.getBool(proxyKey), isTrue);
  });

  test('切换中排队的 IP 修改不能重新打开刚被关闭的开关', () async {
    await start({dohKey: true, proxyKey: true});
    final entered = Completer<void>();
    final release = Completer<bool>();
    core.onStart = (_) {
      entered.complete();
      return release.future;
    };
    final connecting = sync(true);
    await entered.future;
    await network.setServerIp('192.0.2.3');
    final editing = network.flushPendingProxySync(
      deferWebViewEnvironment: true,
    );
    core.onStart = null;
    release.complete(true);
    await Future.wait([connecting, editing]);
    expect(core.active!.serverIp, '192.0.2.3');
    expect(core.active!.enableDoh, isFalse);
    expect(core.active!.upstreamProxy!.enabled, isFalse);
    expect(vpn.isDohSuppressed, isTrue);
    expect(vpn.isProxySuppressed, isTrue);
    await sync(false);
    expect(core.active!.serverIp, '192.0.2.3');
    expect(core.active!.upstreamProxy!.enabled, isTrue);
  });

  test('接管前尚在防抖的代理开启操作只在 VPN 断开后生效', () async {
    await start({proxyKey: false});
    await proxy.setEnabled(true);
    await sync(true);
    await network.flushPendingProxySync(deferWebViewEnvironment: true);
    expect(
      core.requests.every((config) => !config.upstreamProxy!.enabled),
      isTrue,
    );
    expect(proxy.current.enabled, isFalse);
    expect(vpn.isProxySuppressed, isTrue);
    await sync(false);
    expect(core.active!.upstreamProxy!.enabled, isTrue);
    expect(vpn.isProxySuppressed, isFalse);
  });

  test('接管时手动改为只恢复代理，不提前改变核心', () async {
    await start({dohKey: true, proxyKey: false});
    await sync(true);
    await vpn.setDohSuppressed(false);
    await vpn.setProxySuppressed(true);
    await sync(true);
    expect(core.requests, hasLength(2));
    expect(network.current.dohEnabled, isFalse);
    expect(proxy.current.enabled, isFalse);
    await prefs.reload();
    await open();
    await sync(false);
    expect(core.active!.enableDoh, isFalse);
    expect(core.active!.upstreamProxy!.enabled, isTrue);
    expect(prefs.getBool(proxyKey), isTrue);
    expect(prefs.getBool(dohKey), isFalse);
    expect(prefs.containsKey(restoreProxy), isFalse);
  });

  test('关闭自动切换时恢复被拒，重启后即使检测到 VPN 也会补恢复', () async {
    await start({proxyKey: false, restoreProxy: true});
    await sync(true);
    core.onStart = (_) async => false;
    await vpn.setEnabled(false);
    await prefs.reload();
    expect(prefs.getBool('vpn_auto_toggle_enabled'), isFalse);
    expect(prefs.getBool(restoreProxy), isTrue);
    expect(prefs.getBool(proxyKey), isFalse);
    await open();
    await sync(true);
    expect(vpn.enabled, isFalse);
    expect(proxy.current.enabled, isTrue);
    expect(prefs.getBool(proxyKey), isTrue);
    expect(prefs.containsKey(restoreProxy), isFalse);
  });

  for (final suppress in [true, false]) {
    test('${suppress ? '关闭' : '恢复'}时存储半途失败，整批恢复后只补写偏好', () async {
      var fail = true;
      final writes = <String>[];
      await start(
        {
          dohKey: suppress,
          proxyKey: suppress,
          if (!suppress) restoreDoh: true,
          if (!suppress) restoreProxy: true,
        },
        onWrite: (key) {
          writes.add(key);
          if (!fail || key != (suppress ? proxyKey : restoreProxy)) return true;
          fail = false;
          return false;
        },
      );
      writes.clear();
      await sync(suppress);
      expect(fail, isFalse);
      expect(core.active!.enableDoh, !suppress);
      expect(core.active!.upstreamProxy!.enabled, !suppress);
      expect(writes.first, suppress ? restoreDoh : dohKey);
      await prefs.reload();
      expect(prefs.getBool(dohKey), suppress);
      expect(prefs.getBool(proxyKey), suppress);
      expect(vpn.isDohSuppressed, !suppress);
      expect(vpn.isProxySuppressed, !suppress);
      await sync(suppress);
      await prefs.reload();
      expect(core.requests, hasLength(2));
      expect(prefs.getBool(dohKey), !suppress);
      expect(prefs.getBool(proxyKey), !suppress);
      expect(vpn.isDohSuppressed, suppress);
      expect(vpn.isProxySuppressed, suppress);
    });
  }

  test('自动切换不重放被拒绝的编辑，保留输入供用户修正', () async {
    await start({dohKey: true, 'doh_server_ip': '192.0.2.1'});
    core.onStart = (_) async => false;
    await network.setServerIp('192.0.2.2');
    await network.flushPendingProxySync(deferWebViewEnvironment: true);
    expect(network.lastStartFailed, isTrue);
    core.onStart = null;
    await sync(true);
    expect(network.current.serverIp, '192.0.2.2');
    expect(core.active!.serverIp, '192.0.2.1');
    expect(prefs.getString('doh_server_ip'), '192.0.2.1');
    expect(network.lastStartFailed, isTrue);
    expect(network.lastFailureFromVpn, isFalse);
    await network.setServerIp('192.0.2.3');
    await network.flushPendingProxySync(deferWebViewEnvironment: true);
    expect(network.lastStartFailed, isFalse);
    expect(prefs.getString('doh_server_ip'), '192.0.2.3');
  });

  test('真实核心冷启动避开被占用的缓存端口，恢复 DoH 时沿用新端口', () async {
    final busy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final native = NetCoreService.instance;
    addTearDown(() async {
      await busy.close();
      await native.stop();
      await native.detachControlHost();
    });
    await start({
      'doh_proxy_port': busy.port,
      restoreDoh: true,
      dohKey: false,
    }, native: native);
    expect(native.isRunning, isTrue);
    final port = native.port!;
    expect(port, isNot(busy.port));
    expect(network.current.proxyPort, port);
    expect(network.lastStartFailed, isFalse);
    await prefs.reload();
    expect(prefs.getInt('doh_proxy_port'), port);
    expect(prefs.getBool(restoreDoh), isTrue);
    expect(prefs.getBool(dohKey), isFalse);
    await sync(false);
    expect(native.port, port);
    expect(native.lastConfig!.enableDoh, isTrue);
    await prefs.reload();
    expect(prefs.getBool(dohKey), isTrue);
    expect(prefs.containsKey(restoreDoh), isFalse);
  }, skip: (Platform.environment['FLUXDO_TEST_CORE'] ?? '').isEmpty);
}
