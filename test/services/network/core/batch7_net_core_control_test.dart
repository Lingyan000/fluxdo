import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/constants.dart';
import 'package:fluxdo/services/connectivity_service.dart';
import 'package:fluxdo/services/network/core/net_core_bindings.dart';
import 'package:fluxdo/services/network/core/net_core_diagnostics.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';
import 'package:fluxdo/services/network/doh/ech_dns_policy.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:fluxdo/services/network/doh_proxy/per_device_cert_service.dart';
import 'package:fluxdo/services/network/edge_select/edge_select_models.dart';
import 'package:fluxdo/services/network/fingerprint/fingerprint_template_service.dart';
import 'package:fluxdo/services/network/proxy/proxy_settings_service.dart';
import 'package:fluxdo/services/windows_webview_environment_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/edge_select_preferences.dart';
import 'network_diagnostics_fixture.dart';

class _SettingsBindings extends Fake implements NetCoreBindings {
  final policies = <String>[];

  @override
  int setEchDnsPolicy(String policyJson) {
    policies.add(policyJson);
    return 0;
  }
}

class _ControlledExecutor implements NetCoreControlExecutor {
  final List<String> events = [];
  final List<Map<String, dynamic>> startedConfigs = [];
  final List<bool> startedForceRestarts = [];
  final List<int?> shutdownExpectedGens = [];

  int hostGenerationValue = 1;
  int readHostGenCalls = 0;
  int startCalls = 0;
  int shutdownCalls = 0;
  int statusCalls = 0;
  int diagnosticCalls = 0;
  int generateCaCalls = 0;
  int dnsCacheCalls = 0;
  final dnsCacheDetails = <bool>[];
  int disposeCalls = 0;

  Future<int> Function()? onReadHostGeneration;
  Future<NetCoreStartResult> Function(
    String configJson,
    bool forceRestart,
    int callIndex,
  )?
  onStart;
  Future<NetCoreShutdownResult> Function(int? expectedHostGeneration)?
  onShutdown;
  Future<NetCoreStatus> Function()? onStatus;
  Future<NetCoreDiagnosticSnapshot> Function()? onDiagnostics;
  Future<String?> Function()? onGenerateCa;
  Future<NetCoreDnsCache> Function()? onDnsCache;

  @override
  Future<int> readHostGeneration() async {
    readHostGenCalls++;
    events.add('readHostGen#$readHostGenCalls');
    if (onReadHostGeneration != null) {
      return onReadHostGeneration!();
    }
    return hostGenerationValue;
  }

  @override
  Future<NetCoreStartResult> start(
    String configJson, {
    required bool forceRestart,
  }) async {
    final index = ++startCalls;
    final decoded = jsonDecode(configJson) as Map<String, dynamic>;
    startedConfigs.add(decoded);
    startedForceRestarts.add(forceRestart);
    events.add('start#$index(force=$forceRestart)');
    if (onStart != null) {
      return onStart!(configJson, forceRestart, index);
    }
    final requestedPort = decoded['bind_port'] as int? ?? 0;
    final port = requestedPort > 0 ? requestedPort : (18000 + index);
    return NetCoreStartResult(
      port: port,
      status: NetCoreStatus(running: true, port: port),
    );
  }

  @override
  Future<NetCoreShutdownResult> shutdown({int? expectedHostGeneration}) async {
    shutdownCalls++;
    shutdownExpectedGens.add(expectedHostGeneration);
    events.add('shutdown#$shutdownCalls(gen=$expectedHostGeneration)');
    if (onShutdown != null) {
      return onShutdown!(expectedHostGeneration);
    }
    if (expectedHostGeneration != null &&
        expectedHostGeneration != hostGenerationValue) {
      return NetCoreShutdownResult.staleGeneration;
    }
    return NetCoreShutdownResult.stopped;
  }

  @override
  Future<NetCoreStatus> readStatus() async {
    statusCalls++;
    events.add('status#$statusCalls');
    if (onStatus != null) return onStatus!();
    return const NetCoreStatus(running: true, port: 18001);
  }

  @override
  Future<NetCoreDiagnosticSnapshot> readDiagnostics() {
    diagnosticCalls++;
    return onDiagnostics!();
  }

  @override
  Future<String?> generateCa() async {
    generateCaCalls++;
    events.add('generateCa#$generateCaCalls');
    if (onGenerateCa != null) {
      return onGenerateCa!();
    }
    return jsonEncode({
      'ok': true,
      'cert': '-----BEGIN CERTIFICATE-----\nTEST-CERT\n-----END CERTIFICATE-----',
      'key': '-----BEGIN PRIVATE KEY-----\nTEST-KEY\n-----END PRIVATE KEY-----',
    });
  }

  @override
  Future<int?> readRouteKey() async => null;

  @override
  Future<EdgeSelectStatus?> readEdgeSelectStatus() async => null;

  @override
  Future<NetCoreDnsCache> readDnsCache({required bool includeRecords}) async {
    dnsCacheCalls++;
    dnsCacheDetails.add(includeRecords);
    events.add('dnsCache#$dnsCacheCalls');
    if (onDnsCache != null) return onDnsCache!();
    return const NetCoreDnsCache.empty();
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    events.add('dispose#$disposeCalls');
  }
}

/// 真实后台控制 Isolate worker：同步阻塞 200ms 模拟耗时 FFI，
/// 用于验证 `IsolateNetCoreControlExecutor` 下 start / hostGeneration / generateCa / dnsCache 均不卡主 isolate。
void _slowHealthyWorkerEntry(SendPort initPort) {
  final commandPort = ReceivePort();
  initPort.send(commandPort.sendPort);

  commandPort.listen((dynamic raw) {
    if (raw is! Map) return;
    final id = raw['id'] as int;
    final op = raw['op'] as String;
    final replyPort = raw['replyPort'] as SendPort;
    if (op == 'dispose') {
      replyPort.send({'id': id, 'ok': true, 'value': null});
      commandPort.close();
      return;
    }
    sleep(const Duration(milliseconds: 200));
    switch (op) {
      case 'hostGeneration':
        replyPort.send({'id': id, 'ok': true, 'value': 7});
      case 'start':
        replyPort.send({
          'id': id,
          'ok': true,
          'value': <String, Object?>{
            'port': 23456,
            'status': const NetCoreStatus(running: true, port: 23456),
          },
        });
      case 'shutdown':
        replyPort.send({'id': id, 'ok': true, 'value': 'stopped'});
      case 'status':
        replyPort.send({
          'id': id,
          'ok': true,
          'value': const NetCoreStatus(
            running: true,
            port: 23456,
            templateReady: true,
          ),
        });
      case 'diagnostics':
        replyPort.send({
          'id': id,
          'ok': true,
          'value': NetCoreDiagnosticSnapshot.fromNative(activeDiagnostics()),
        });
      case 'generateCa':
        replyPort.send({
          'id': id,
          'ok': true,
          'value': jsonEncode({
            'ok': true,
            'cert':
                '-----BEGIN CERTIFICATE-----\nISO\n-----END CERTIFICATE-----',
            'key':
                '-----BEGIN PRIVATE KEY-----\nISO\n-----END PRIVATE KEY-----',
          }),
        });
      case 'dnsCache':
        replyPort.send({
          'id': id,
          'ok': true,
          'value': const NetCoreDnsCache(entryCount: 3, records: []),
        });
      default:
        replyPort.send({'id': id, 'ok': false, 'error': 'unknown op'});
    }
  });
}

/// 模拟 worker 在完成握手发送 SendPort 之前异常退出的场景。
void _crashBeforeHandshakeWorkerEntry(SendPort initPort) {
  Isolate.exit();
}

/// 模拟 worker 动态库加载失败：对除 dispose 外的所有操作真实返回失败，绝不对 shutdown 伪报 ok: true。
void _loadFailureWorkerEntry(SendPort initPort) {
  final commandPort = ReceivePort();
  initPort.send(commandPort.sendPort);

  commandPort.listen((dynamic raw) {
    if (raw is! Map) return;
    final id = raw['id'] as int;
    final op = raw['op'] as String;
    final replyPort = raw['replyPort'] as SendPort;
    if (op == 'dispose') {
      replyPort.send({'id': id, 'ok': true, 'value': null});
      commandPort.close();
      return;
    }
    replyPort.send({
      'id': id,
      'ok': false,
      'error': '无法加载网络核心动态库',
    });
  });
}

/// 模拟正常启动成功，但后续 shutdown 执行时后台报错的场景。
void _shutdownFailureWorkerEntry(SendPort initPort) {
  final commandPort = ReceivePort();
  initPort.send(commandPort.sendPort);

  commandPort.listen((dynamic raw) {
    if (raw is! Map) return;
    final id = raw['id'] as int;
    final op = raw['op'] as String;
    final replyPort = raw['replyPort'] as SendPort;
    if (op == 'dispose') {
      replyPort.send({'id': id, 'ok': true, 'value': null});
      commandPort.close();
      return;
    }
    switch (op) {
      case 'hostGeneration':
        replyPort.send({'id': id, 'ok': true, 'value': 3});
      case 'start':
        replyPort.send({
          'id': id,
          'ok': true,
          'value': <String, Object?>{
            'port': 24567,
            'status': const NetCoreStatus(running: true, port: 24567),
          },
        });
      case 'shutdown':
        replyPort.send({
          'id': id,
          'ok': false,
          'error': '条件关停网络核心失败 (code=-1)',
        });
      default:
        replyPort.send({'id': id, 'ok': false, 'error': 'unsupported'});
    }
  });
}

/// 解析当前测试所用 Flutter SDK 内的 `dart` 可执行文件路径（供非 Windows 平台启动跨进程文件锁子进程）。
String _resolveSdkDartExecutable() {
  final packageConfig = File('.dart_tool/package_config.json').absolute;
  if (packageConfig.existsSync()) {
    try {
      final packages = jsonDecode(packageConfig.readAsStringSync()) as Map;
      final flutterPackage = (packages['packages'] as List)
          .cast<Map>()
          .firstWhere((package) => package['name'] == 'flutter');
      final candidate = File.fromUri(
        packageConfig.uri
            .resolve('${flutterPackage['rootUri']}/')
            .resolve(
              '../../bin/cache/dart-sdk/bin/${Platform.isWindows ? 'dart.exe' : 'dart'}',
            ),
      );
      if (candidate.existsSync()) return candidate.path;
    } catch (_) {}
  }
  return Platform.isWindows ? 'dart.exe' : 'dart';
}

/// 模拟外部进程/独立句柄持有 `ca.json.lock` 的 `FileLock.exclusive`，返回释放回调（`unlock + close`）。
///
/// - Windows：`LockFileEx` 按句柄隔离，直接打开独立 `RandomAccessFile` 句柄触发真实 OS 内核互斥；
/// - POSIX：`fcntl` 按进程隔离，启动轻量独立 Dart 子进程持锁直至 stdin 关闭后释放退出。
Future<Future<void> Function()> _acquireExternalExclusiveFileLock(
  File lockFile,
) async {
  if (Platform.isWindows) {
    final raf = await lockFile.open(mode: FileMode.append);
    await raf.lock(FileLock.exclusive);
    return () async {
      try {
        await raf.unlock();
      } finally {
        await raf.close();
      }
    };
  }

  final scriptDir = await Directory.systemTemp.createTemp(
    'fluxdo_lock_holder_script_',
  );
  final script = File('${scriptDir.path}/hold_lock.dart');
  await script.writeAsString('''
import 'dart:io';

Future<void> main(List<String> args) async {
  final raf = File(args.first).openSync(mode: FileMode.append);
  raf.lockSync(FileLock.exclusive);
  stdout.writeln('LOCKED');
  await stdout.flush();
  await stdin.drain<void>();
  raf.unlockSync();
  raf.closeSync();
}
''');

  final proc = await Process.start(
    _resolveSdkDartExecutable(),
    [script.path, lockFile.path],
  );
  final lockedReady = Completer<void>();
  final stdoutSub = proc.stdout
      .transform(utf8.decoder)
      .transform(const LineSplitter())
      .listen((line) {
        if (line.trim() == 'LOCKED' && !lockedReady.isCompleted) {
          lockedReady.complete();
        }
      });
  final stderrBuf = StringBuffer();
  final stderrSub = proc.stderr.transform(utf8.decoder).listen(stderrBuf.write);
  unawaited(
    proc.exitCode.then((code) {
      if (!lockedReady.isCompleted) {
        lockedReady.completeError(
          StateError('外部锁子进程提前退出 (code=$code): $stderrBuf'),
        );
      }
    }),
  );

  try {
    await lockedReady.future.timeout(const Duration(seconds: 5));
  } catch (_) {
    proc.kill();
    await stdoutSub.cancel();
    await stderrSub.cancel();
    if (await scriptDir.exists()) {
      await scriptDir.delete(recursive: true);
    }
    rethrow;
  }

  return () async {
    try {
      await proc.stdin.close();
      await proc.exitCode.timeout(
        const Duration(seconds: 5),
        onTimeout: () {
          proc.kill();
          return -1;
        },
      );
    } finally {
      await stdoutSub.cancel();
      await stderrSub.cancel();
      if (await scriptDir.exists()) {
        await scriptDir.delete(recursive: true);
      }
    }
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('关闭 DoH 时切换 IP 协议会重配核心并持久化', () async {
    SharedPreferences.setMockInitialValues({
      'doh_enabled': false,
      'doh_prefer_ipv6': true,
      'network_fingerprint_preset': 'android-chrome149',
    });
    final prefs = await SharedPreferences.getInstance();
    final executor = _ControlledExecutor();
    final core = NetCoreService.forTesting(
      controlExecutor: executor,
      bindings: _SettingsBindings(),
    );
    final service = NetworkSettingsService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs, deferWebViewEnvironmentStart: true);
    expect(executor.startedConfigs.last['ip_preference'], 'prefer_ipv6');
    await service.setIpPreference(IpPreference.preferIpv4);
    await service.flushPendingProxySync(deferWebViewEnvironment: true);
    final config = executor.startedConfigs.last;
    expect(config['enable_doh'], false);
    expect(config['ip_preference'], 'prefer_ipv4');
    expect(config['prefer_ipv6'], false);
    expect(service.current.ipPreference, IpPreference.preferIpv4);
    expect(prefs.getString('network_ip_preference'), 'prefer_ipv4');
  });

  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('网络设置只在核心确认后持久化', () {
    const preset = NetworkSettingsService.fingerprintPresetKey;
    const forceH3 = NetworkSettingsService.allowUncalibratedHttp3Key;
    const tunnel = NetworkSettingsService.webViewSiteTunnelKey;
    const running = NetCoreStatus(running: true, port: 18765);
    const rejected = NetCoreStartResult(port: -8, status: running);
    const denied = NetCoreStartResult(
      port: -9,
      status: NetCoreStatus.stopped(),
      failure: NetCoreStartFailure(
        code: -9,
        kind: NetCoreStartFailureKind.permissionDenied,
        stage: NetCoreStartStage.listener,
        retryable: false,
      ),
    );

    Future<NetworkSettingsService> open(
      SharedPreferences prefs,
      _ControlledExecutor executor, {
      ProxySettingsService? proxy,
      _SettingsBindings? bindings,
    }) async {
      final service = NetworkSettingsService.forTesting(
        coreService: NetCoreService.forTesting(
          controlExecutor: executor,
          bindings: bindings ?? _SettingsBindings(),
        ),
        proxyService: proxy ?? ProxySettingsService.forTesting(),
        ensureCaReady: () async => true,
        attachListeners: proxy != null,
      );
      addTearDown(service.disposeForTesting);
      await service.initialize(prefs, deferWebViewEnvironmentStart: true);
      return service;
    }

    Future<void> flush(NetworkSettingsService service) =>
        service.flushPendingProxySync(deferWebViewEnvironment: true);

    test('缓存端口被拒绝时只改端口重试，首次启动完成后沿用并保存实际端口', () async {
      final environment = WindowsWebViewEnvironmentService.instance;
      environment.resetForTesting();
      environment.debugForceSupportedForTesting = true;
      addTearDown(environment.resetForTesting);
      SharedPreferences.setMockInitialValues({
        preset: 'android-chrome149',
        'doh_enabled': true,
        'doh_proxy_port': 18764,
      });
      final prefs = await SharedPreferences.getInstance();
      final executor = _ControlledExecutor()
        ..onStart = (_, _, index) async {
          if (index == 1) return denied;
          await Future<void>.delayed(Duration.zero);
          return const NetCoreStartResult(port: 18765, status: running);
        };
      final core = NetCoreService.forTesting(
        controlExecutor: executor,
        bindings: _SettingsBindings(),
      );
      final firstPort = core.whenFirstStarted().then((_) => core.port);
      final service = NetworkSettingsService.forTesting(
        coreService: core,
        proxyService: ProxySettingsService.forTesting(),
        ensureCaReady: () async => true,
      );
      addTearDown(service.disposeForTesting);
      await service.initialize(prefs, deferWebViewEnvironmentStart: true);
      expect(await firstPort, 18765);
      expect(executor.startedConfigs, hasLength(2));
      expect(executor.startedConfigs.first['bind_port'], 18764);
      expect(executor.startedConfigs.last, {
        ...executor.startedConfigs.first,
        'bind_port': 0,
      });
      expect(core.coreStartedRevision.value, 1);
      expect(core.lastConfig!.bindPort, 18765);
      expect(core.lastStartFailure, isNull);
      expect(service.lastStartFailed, isFalse);
      expect(service.current.proxyPort, 18765);
      expect(environment.desiredProxyUrl, 'http://127.0.0.1:18765');
      await prefs.reload();
      expect(prefs.getInt('doh_proxy_port'), 18765);
      await flush(service);
      expect(executor.startCalls, 2);
    });

    test('自动分配也失败时保留缓存并报告最后一次失败，不再重试', () async {
      SharedPreferences.setMockInitialValues({
        preset: 'android-chrome149',
        'doh_proxy_port': 18764,
      });
      final prefs = await SharedPreferences.getInstance();
      const busy = NetCoreStartResult(
        port: -8,
        status: NetCoreStatus.stopped(),
        failure: NetCoreStartFailure(
          code: -8,
          kind: NetCoreStartFailureKind.portInUse,
          stage: NetCoreStartStage.listener,
          retryable: true,
        ),
      );
      final executor = _ControlledExecutor()
        ..onStart = (_, _, index) async => index == 1 ? busy : denied;
      final service = await open(prefs, executor);
      expect(executor.startedConfigs.map((c) => c['bind_port']), [18764, 0]);
      expect(service.lastStartFailed, isTrue);
      expect(service.lastStartFailure, denied.failure);
      expect(service.coreService.lastConfig, isNull);
      await prefs.reload();
      expect(prefs.getInt('doh_proxy_port'), 18764);
    });

    test('未确认核心已停止、端口已自动分配或失败原因不明时不换端口', () async {
      const stopped = NetCoreStatus.stopped();
      const otherHost = NetCoreStatus(running: false, hostGeneration: 2);
      NetCoreStartResult refused(NetCoreStatus? status) =>
          NetCoreStartResult(port: -9, status: status, failure: denied.failure);
      for (final (port, result) in [
        (18764, refused(null)),
        (18764, refused(running)),
        (18764, refused(otherHost)),
        (18764, const NetCoreStartResult(port: -9, status: stopped)),
        (0, denied),
      ]) {
        SharedPreferences.setMockInitialValues({
          preset: 'android-chrome149',
          'doh_proxy_port': port,
        });
        final executor = _ControlledExecutor()
          ..onStart = (_, _, _) async => result;
        final prefs = await SharedPreferences.getInstance();
        final service = await open(prefs, executor);
        expect(executor.startCalls, 1);
        expect(service.lastStartFailed, isTrue);
      }
    });

    test('拒绝组合修改后冷启动仍使用上次生效的地址、代理与 ECH 策略', () async {
      const old = DohServer(name: '旧地址', url: 'https://old.test/dns-query');
      const next = DohServer(name: '新地址', url: 'https://new.test/dns-query');
      SharedPreferences.setMockInitialValues({
        preset: 'android-chrome149',
        'doh_enabled': true,
        'doh_proxy_port': 18765,
        'doh_selected': old.url,
        'doh_custom': jsonEncode([old]),
        'doh_ech_server': old.url,
        'doh_server_ip': '192.0.2.1',
        'http_proxy_enabled': true,
        'http_proxy_host': 'old.test',
        'http_proxy_port': 8080,
        'http_proxy_username': 'test-user',
        'http_proxy_password': 'test-secret',
      });
      final prefs = await SharedPreferences.getInstance();
      final executor = _ControlledExecutor();
      final proxy = ProxySettingsService.forTesting();
      final bindings = _SettingsBindings();
      final service = await open(
        prefs,
        executor,
        proxy: proxy,
        bindings: bindings,
      );
      final saved = {for (final key in prefs.getKeys()) key: prefs.get(key)};
      executor.onStart = (_, _, _) async => rejected;
      await service.updateCustomServer(old, next);
      expect(service.current.echServerUrl, next.url);
      await service.setServerIp(null);
      await service.setEchServer(null);
      await service.setEchDnsPolicy(const EchDnsPolicy(enabled: false));
      await proxy.setServer(
        protocol: UpstreamProxyProtocol.socks5,
        host: 'new.test',
        port: 1080,
      );
      await flush(service);
      expect(service.lastStartFailed, isTrue);
      expect(service.current.selectedServerUrl, next.url);
      expect(proxy.current.host, 'new.test');
      expect(bindings.policies, hasLength(1));
      await service.coreService.refreshSystemProxy(
        readProxy: () => fail('生效中的应用代理优先于系统代理'),
      );
      await prefs.reload();
      expect({for (final key in prefs.getKeys()) key: prefs.get(key)}, saved);

      final cold = _ControlledExecutor();
      await open(prefs, cold);
      final config = cold.startedConfigs.single;
      expect(config['doh_server'], old.url);
      expect(config['doh_server_ech'], old.url);
      expect(config['server_ip'], '192.0.2.1');
      expect(config['upstream_proxy']['host'], 'old.test');
      expect(config['ech_dns_policy']['enabled'], isTrue);

      executor.onStart = null;
      await flush(service);
      await prefs.reload();
      expect(bindings.policies, hasLength(2));
      expect(prefs.getString('doh_selected'), next.url);
      expect(prefs.getString('doh_custom'), jsonEncode([next]));
      expect(prefs.getString('doh_server_ip'), isNull);
      expect(prefs.getString('doh_ech_server'), isNull);
      expect(
        jsonDecode(prefs.getString('doh_ech_dns_policy')!)['enabled'],
        isFalse,
      );
      expect(prefs.getString('http_proxy_host'), 'new.test');
      expect(prefs.getInt('http_proxy_port'), 1080);
      expect(prefs.getString('upstream_proxy_protocol'), 'socks5');
      expect(prefs.getString('http_proxy_username'), isNull);
      expect(prefs.getString('http_proxy_password'), isNull);

      executor.onStart = (_, _, _) async => rejected;
      await service.removeCustomServer(next);
      expect(service.pendingStart, isTrue);
      await flush(service);
      expect(prefs.getString('doh_selected'), next.url);
      expect(prefs.getString('doh_custom'), jsonEncode([next]));
      executor.onStart = null;
      await flush(service);
      expect(
        prefs.getString('doh_selected'),
        service.current.selectedServerUrl,
      );
      expect(prefs.getString('doh_custom'), '[]');
    });

    test('上次启动仍在等待时继续编辑，保存与核心收到的快照一一对应', () async {
      SharedPreferences.setMockInitialValues({
        preset: 'android-chrome149',
        'doh_proxy_port': 18765,
      });
      final prefs = await SharedPreferences.getInstance();
      final executor = _ControlledExecutor();
      final proxy = ProxySettingsService.forTesting();
      final service = await open(prefs, executor, proxy: proxy);
      final entered = Completer<void>();
      final release = Completer<void>();
      executor.onStart = (_, _, index) async {
        if (index == 2) {
          entered.complete();
          await release.future;
          return const NetCoreStartResult(port: 18765, status: running);
        }
        return rejected;
      };
      await service.setServerIp('192.0.2.2');
      final first = flush(service);
      await entered.future;
      await service.setServerIp('192.0.2.3');
      await proxy.setServer(
        protocol: UpstreamProxyProtocol.http,
        host: 'later.test',
        port: 8080,
      );
      await proxy.setEnabled(true);
      final second = flush(service);
      release.complete();
      await Future.wait([first, second]);
      expect(service.lastStartFailed, isTrue);
      expect(service.current.serverIp, '192.0.2.3');
      expect(
        executor.startedConfigs.last['upstream_proxy']['host'],
        'later.test',
      );
      await prefs.reload();
      expect(prefs.getString('doh_server_ip'), '192.0.2.2');
      expect(prefs.getBool('http_proxy_enabled'), isNull);
      expect(prefs.getString('http_proxy_host'), isNull);
      executor.onStart = null;
      await flush(service);
      expect(prefs.getString('doh_server_ip'), '192.0.2.3');
      expect(prefs.getBool('http_proxy_enabled'), isTrue);
    });

    test('立即应用的模板、DoH 和互斥开关被拒绝后均可重试', () async {
      SharedPreferences.setMockInitialValues({
        preset: 'android-chrome149',
        tunnel: true,
        forceH3: false,
        'doh_enabled': false,
      });
      final prefs = await SharedPreferences.getInstance();
      final executor = _ControlledExecutor();
      final service = await open(prefs, executor);
      executor.onStart = (_, _, _) async => rejected;
      await service.setFingerprintPreset('ios-safari18');
      await service.setDohEnabled(true, deferWebViewEnvironment: true);
      await service.setAllowUncalibratedHttp3(true);
      await service.addCustomServer(
        const DohServer(name: '备用', url: 'https://spare.test/dns-query'),
      );
      await prefs.reload();
      expect(prefs.getString('doh_custom'), contains('spare.test'));
      expect(prefs.getString(preset), 'android-chrome149');
      expect(prefs.getBool('doh_enabled'), isFalse);
      expect(prefs.getBool(forceH3), isFalse);
      expect(prefs.getBool(tunnel), isTrue);
      executor.onStart = null;
      await flush(service);
      expect(prefs.getString(preset), 'ios-safari18');
      expect(prefs.getBool('doh_enabled'), isTrue);
      expect(prefs.getBool(forceH3), isTrue);
      expect(prefs.getBool(tunnel), isFalse);
    });

    test('启动失败时不改写历史互斥开关，也不丢失启动前编辑的代理', () async {
      SharedPreferences.setMockInitialValues({
        preset: 'android-chrome149',
        tunnel: true,
        forceH3: true,
      });
      final prefs = await SharedPreferences.getInstance();
      final proxy = ProxySettingsService.forTesting();
      await proxy.initialize(prefs);
      await proxy.setServer(
        protocol: UpstreamProxyProtocol.http,
        host: 'pending.test',
        port: 8080,
      );
      await proxy.setEnabled(true);
      final executor = _ControlledExecutor()
        ..onStart = (_, _, _) async => const NetCoreStartResult(
          port: -8,
          status: NetCoreStatus(running: false),
        );
      final service = await open(prefs, executor, proxy: proxy);
      expect(service.lastStartFailed, isTrue);
      expect(service.current.allowUncalibratedHttp3, isFalse);
      await service.addCustomServer(
        const DohServer(name: '备用', url: 'https://spare.test/dns-query'),
      );
      expect(prefs.getBool(forceH3), isTrue);
      expect(prefs.getString('http_proxy_host'), isNull);
      executor.onStart = null;
      await flush(service);
      expect(prefs.getBool(forceH3), isFalse);
      expect(prefs.getString('http_proxy_host'), 'pending.test');
      expect(prefs.getBool('http_proxy_enabled'), isTrue);
    });

    test('模板已经生效但保存失败时保留原提示，重选同一项可补写', () async {
      SharedPreferences.setMockInitialValues({preset: 'android-chrome149'});
      final prefs = await SharedPreferences.getInstance();
      var fail = true;
      final storage = EdgeSelectTestPreferences(
        prefs,
        onWrite: (key) {
          if (!fail || key != preset) return true;
          fail = false;
          return false;
        },
      );
      final executor = _ControlledExecutor();
      final service = await open(storage, executor);
      await expectLater(
        service.setFingerprintPreset('ios-safari18'),
        throwsStateError,
      );
      expect(service.lastStartFailed, isFalse);
      expect(prefs.getString(preset), 'android-chrome149');
      await service.setFingerprintPreset('ios-safari18');
      expect(prefs.getString(preset), 'ios-safari18');
      expect(executor.startCalls, 2);
    });

    test('存储在更新缓存后报错，恢复整批变更，下次同步可以重新保存', () async {
      SharedPreferences.setMockInitialValues({
        preset: 'android-chrome149',
        'doh_server_ip': '192.0.2.1',
        'network_ip_preference': 'prefer_ipv6',
      });
      final prefs = await SharedPreferences.getInstance();
      var fail = true;
      final storage = EdgeSelectTestPreferences(
        prefs,
        onWrite: (key) {
          if (!fail || key != 'network_ip_preference') return true;
          fail = false;
          return false;
        },
      );
      final executor = _ControlledExecutor();
      final service = await open(storage, executor);
      await service.setServerIp(null);
      await service.setIpPreference(IpPreference.preferIpv4);
      await flush(service);
      expect(service.lastStartFailed, isFalse);
      expect(fail, isFalse);
      await prefs.reload();
      expect(prefs.getString('doh_server_ip'), '192.0.2.1');
      expect(prefs.getString('network_ip_preference'), 'prefer_ipv6');
      await flush(service);
      expect(executor.startCalls, 2);
      expect(prefs.getString('doh_server_ip'), isNull);
      expect(prefs.getString('network_ip_preference'), 'prefer_ipv4');
    });
  });

  group('Batch 7 NetCore 控制面与完成语义回归测试', () {
    test('重配置被拒绝时保留 WebView 代理，重试成功后清除失败状态', () async {
      final environment = WindowsWebViewEnvironmentService.instance;
      environment.resetForTesting();
      environment.debugForceSupportedForTesting = true;
      addTearDown(environment.resetForTesting);
      SharedPreferences.setMockInitialValues({
        'doh_enabled': true,
        'network_fingerprint_preset': 'android-chrome149',
        'network_ip_preference': 'prefer_ipv6',
      });
      const active = NetCoreStatus(
        running: true,
        port: 18765,
        webViewMitm: true,
      );
      final executor = _ControlledExecutor();
      const failure = NetCoreStartFailure(
        code: -8,
        kind: NetCoreStartFailureKind.portInUse,
        stage: NetCoreStartStage.listener,
        retryable: true,
      );
      executor.onStart = (_, _, index) async => NetCoreStartResult(
        port: index == 2 ? failure.code : active.port!,
        status: active,
        failure: index == 2 ? failure : null,
      );
      final core = NetCoreService.forTesting(
        controlExecutor: executor,
        bindings: _SettingsBindings(),
      );
      final settings = NetworkSettingsService.forTesting(
        coreService: core,
        ensureCaReady: () async => true,
      );
      addTearDown(settings.disposeForTesting);
      final prefs = await SharedPreferences.getInstance();
      await settings.initialize(prefs, deferWebViewEnvironmentStart: true);
      expect(environment.desiredProxyUrl, 'http://127.0.0.1:18765');
      await settings.setIpPreference(IpPreference.preferIpv4);
      expect(prefs.getString('network_ip_preference'), 'prefer_ipv6');
      await settings.flushPendingProxySync(deferWebViewEnvironment: true);
      await prefs.reload();
      expect(prefs.getString('network_ip_preference'), 'prefer_ipv6');
      expect(settings.current.ipPreference, IpPreference.preferIpv4);
      expect(settings.lastStartFailed, isTrue);
      expect(settings.lastStartFailure, failure);
      expect(core.lastStartFailure, failure);
      expect(settings.webViewUsesCoreMitm, isTrue);
      expect(settings.webViewProxyOverrideRegistered, isTrue);
      expect(environment.desiredProxyUrl, 'http://127.0.0.1:18765');
      expect(core.lastConfig!.ipPreference, IpPreference.preferIpv6);
      // 后台代理检查成功不能把用户尚未解决的设置错误清掉。
      await core.refreshSystemProxy(
        readProxy: () => const NetCoreProxy(host: 'proxy.test', port: 8080),
      );
      expect(core.lastConfig!.systemProxy!.host, 'proxy.test');
      expect(core.lastConfig!.bindPort, 18765);
      expect(core.lastConfig!.ipPreference, IpPreference.preferIpv6);
      await core.refreshSystemProxy(readProxy: () => null);
      expect(executor.startedConfigs.last, isNot(contains('system_proxy')));
      expect(prefs.getString('network_ip_preference'), 'prefer_ipv6');
      expect(core.lastStartFailure, isNull);
      expect(settings.lastStartFailure, failure);
      await settings.flushPendingProxySync(deferWebViewEnvironment: true);
      expect(executor.startCalls, 5);
      expect(settings.lastStartFailed, isFalse);
      expect(settings.lastStartFailure, isNull);
      expect(core.lastConfig!.ipPreference, IpPreference.preferIpv4);
      await prefs.reload();
      expect(prefs.getString('network_ip_preference'), 'prefer_ipv4');

      executor.onStart = (_, _, _) async => throw StateError('控制中断');
      await settings.setIpPreference(IpPreference.preferIpv6);
      await expectLater(settings.restartProxy(), throwsStateError);
      await prefs.reload();
      expect(prefs.getString('network_ip_preference'), 'prefer_ipv4');
      expect(settings.pendingStart, isFalse);
      expect(settings.isApplying.value, isFalse);
      expect(settings.lastStartFailed, isTrue);
      expect(settings.lastStartFailure, isNull);
      expect(core.lastError, isNot(contains('控制中断')));
      expect(settings.webViewUsesCoreMitm, isTrue);
      expect(environment.desiredProxyUrl, 'http://127.0.0.1:18765');
      expect(core.lastConfig!.ipPreference, IpPreference.preferIpv4);
    });

    test('失败、查询不可用与控制异常均不覆盖已生效的配置或清空观测', () async {
      final executor = _ControlledExecutor();
      final resets = <String>[];
      final core = NetCoreService.forTesting(
        controlExecutor: executor,
        onHealthMonitorReset: resets.add,
      );
      const current = NetCoreConfig(bindPort: 18888, fingerprintUserAgent: 'A');
      const rejected = NetCoreConfig(
        bindPort: 18889,
        enableDoh: true,
        fingerprintPreset: 'missing',
      );
      expect(await core.start(current), isTrue);
      executor.onStart = (_, _, _) async => const NetCoreStartResult(port: -1);
      expect(await core.start(rejected), isFalse);
      expect(core.lastConfig, same(current));
      expect(core.port, current.bindPort);
      expect(core.lastError, isNotNull);
      expect(await core.start(current), isTrue);
      expect(executor.startCalls, 2);
      expect(core.lastError, isNull);

      executor.onStart = (_, _, _) async => throw StateError('控制异常');
      await expectLater(core.start(rejected), throwsStateError);
      expect(core.lastConfig, same(current));
      expect(core.isRunning, isTrue);
      expect(resets, ['core_start']);
      expect(core.coreStartedRevision.value, 1);

      executor.onStart = (_, _, index) async =>
          NetCoreStartResult(port: index == 4 ? -1 : current.bindPort);
      final attempt = core.start(rejected);
      final refresh = core.refreshFingerprintUserAgent('B');
      expect(await attempt, isFalse);
      expect(await refresh, isTrue);
      expect(executor.startedConfigs.last['enable_doh'], isFalse);
      expect(executor.startedConfigs.last['bind_port'], current.bindPort);
      expect(executor.startedConfigs.last['fingerprint_user_agent'], 'B');
      expect(
        executor.startedConfigs.last,
        isNot(contains('fingerprint_preset')),
      );
      expect(resets, ['core_start', 'core_start']);

      executor.onStart = (_, _, _) async =>
          const NetCoreStartResult(port: -1, status: NetCoreStatus.stopped());
      expect(await core.start(rejected), isFalse);
      expect(core.isRunning, isFalse);
      expect(core.lastConfig, isNull);
      expect(await core.refreshFingerprintUserAgent('C'), isFalse);
    });

    test('真实核心复用同一 UA，更新后保留监听端口并更换探针证书', () async {
      final executor = IsolateNetCoreControlExecutor();
      final core = NetCoreService.forTesting(
        controlExecutor: executor,
        onHealthMonitorReset: (_) {},
      );
      try {
        expect(
          await core.start(
            const NetCoreConfig(enableDoh: false, fingerprintUserAgent: 'UA-A'),
          ),
          isTrue,
        );
        final port = core.port;
        final host = core.status.hostGeneration;
        Set<String> probeKeys(NetCoreStatus status) {
          final pins = status.templateDiagnostics['h3']['probe_spki'] as Map;
          return pins.values.cast<String>().toSet();
        }

        final before = probeKeys(core.status);
        expect(before, hasLength(2));
        expect(await core.refreshFingerprintUserAgent('UA-A'), isFalse);
        expect(probeKeys(await executor.readStatus()), before);
        expect(await core.refreshFingerprintUserAgent('UA-B'), isTrue);
        final next = await executor.readStatus();
        expect(next.port, port);
        expect(next.hostGeneration, host);
        expect(next.templateReady, isFalse);
        expect(next.templateDiagnostics['h3']['observations'], 0);
        expect(probeKeys(next), hasLength(2));
        expect(probeKeys(next).intersection(before), isEmpty);
      } finally {
        await core.stop();
        await executor.dispose();
      }
    }, skip: (Platform.environment['FLUXDO_TEST_CORE'] ?? '').isEmpty);

    test('后台确认新 UA 时同端口更新自动模板，旧探针完成不能覆盖新状态', () async {
      AppConstants.resetUserAgentForTesting();
      final environment = WindowsWebViewEnvironmentService.instance;
      environment.beginStartupProxyDecision();
      addTearDown(environment.resetForTesting);
      const cached = 'Mozilla/5.0 Runtime/120.0';
      const fresh = 'Mozilla/5.0 Runtime/121.0';
      AppConstants.debugEnvKeyProvider = () => 'test-runtime';
      AppConstants.debugRuntimeUaFetcher = () async => fresh;
      SharedPreferences.setMockInitialValues({
        'doh_enabled': false,
        AppConstants.cachedUserAgentPrefKey: cached,
        AppConstants.cachedUserAgentEnvKey: 'test-runtime',
      });
      final prefs = await SharedPreferences.getInstance();
      expect(AppConstants.initUserAgentFromCache(prefs), isTrue);
      final executor = _ControlledExecutor();
      final core = NetCoreService.forTesting(
        controlExecutor: executor,
        bindings: _SettingsBindings(),
      );
      final settings = NetworkSettingsService.forTesting(
        coreService: core,
        attachListeners: true,
      );
      final templates = FingerprintTemplateService.instance;
      templates.reset();
      final oldStatus = Completer<Map<String, dynamic>?>();
      final reads = <int>[];
      templates.debugStatusOverride = (port) async {
        reads.add(port);
        if (reads.length == 1) return oldStatus.future;
        return {'ready': true, 'user_agent': AppConstants.userAgent};
      };
      final refreshed = Completer<void>();
      void onStarted() {
        if (executor.startCalls == 2 && !refreshed.isCompleted) {
          refreshed.complete();
        }
      }

      core.coreStartedRevision.addListener(onStarted);
      addTearDown(() {
        if (!oldStatus.isCompleted) oldStatus.complete(null);
        core.coreStartedRevision.removeListener(onStarted);
        settings.disposeForTesting();
        templates.debugStatusOverride = null;
        templates.reset();
        AppConstants.resetUserAgentForTesting();
      });
      await settings.initialize(prefs, deferWebViewEnvironmentStart: true);
      final port = core.port!;
      final revision = templates.calibrationRevision.value;
      expect(core.lastConfig!.fingerprintUserAgent, cached);
      await AppConstants.refreshUserAgentInBackground(prefs: prefs);
      await refreshed.future.timeout(const Duration(seconds: 3));
      await Future<void>.delayed(Duration.zero);
      expect(core.port, port);
      expect(core.lastConfig!.fingerprintUserAgent, AppConstants.userAgent);
      expect(reads, [port]);
      oldStatus.complete({'ready': false, 'user_agent': cached});
      await templates.ensure(port);
      expect(reads, [port, port]);
      expect(templates.templateReady.value, isTrue);
      expect(templates.calibrationRevision.value, revision + 1);
      await AppConstants.refreshUserAgentInBackground(prefs: prefs);
      expect(executor.startCalls, 2);
    });

    test('UA 更新与代理刷新按最新配置串行执行，停止与固定预设不受影响', () async {
      final executor = _ControlledExecutor();
      final core = NetCoreService.forTesting(controlExecutor: executor);
      expect(await core.refreshFingerprintUserAgent('A'), isFalse);
      expect(executor.startCalls, 0);
      expect(await core.start(const NetCoreConfig()), isTrue);
      final port = core.port!;
      final update = core.refreshFingerprintUserAgent('A');
      final detectProxy = core.refreshSystemProxy();
      expect(await update, isTrue);
      await detectProxy;
      expect(executor.startCalls, 2);
      expect(executor.startedConfigs.last['fingerprint_user_agent'], 'A');
      expect(executor.startedConfigs.last['bind_port'], port);
      expect(await core.refreshFingerprintUserAgent('A'), isFalse);
      expect(await core.refreshFingerprintUserAgent(''), isFalse);
      final reconfigure = core.start(
        NetCoreConfig(
          bindPort: port,
          enableDoh: true,
          dohServer: 'https://dns.example',
        ),
      );
      final next = core.refreshFingerprintUserAgent('B');
      expect(await reconfigure, isTrue);
      expect(await next, isTrue);
      expect(core.lastConfig!.dohServer, 'https://dns.example');
      expect(core.lastConfig!.fingerprintUserAgent, 'B');
      final stop = core.stop();
      final late = core.refreshFingerprintUserAgent('C');
      final lateProxy = core.refreshSystemProxy();
      await stop;
      expect(await late, isFalse);
      await lateProxy;
      expect(core.isRunning, isFalse);
      expect(
        await core.start(
          const NetCoreConfig(fingerprintPreset: 'windows-edge154'),
        ),
        isTrue,
      );
      expect(await core.refreshFingerprintUserAgent('D'), isFalse);
      expect(executor.startCalls, 5);
    });

    test('控制命令串行保序、等待完成后再发布状态、等价配置复用与同端口强制重绑', () async {
      final executor = _ControlledExecutor();
      final firstStartEntered = Completer<void>();
      final releaseFirstStart = Completer<void>();
      var activeControlOps = 0;
      var maxConcurrentOps = 0;

      executor.onStart = (configJson, forceRestart, index) async {
        activeControlOps++;
        if (activeControlOps > maxConcurrentOps) {
          maxConcurrentOps = activeControlOps;
        }
        try {
          if (index == 1) {
            firstStartEntered.complete();
            await releaseFirstStart.future;
          }
          final decoded = jsonDecode(configJson) as Map<String, dynamic>;
          final bindPort = decoded['bind_port'] as int? ?? 0;
          final port = bindPort > 0 ? bindPort : 19000 + index;
          return NetCoreStartResult(
            port: port,
            status: NetCoreStatus(running: true, port: port),
          );
        } finally {
          activeControlOps--;
        }
      };

      final service = NetCoreService.forTesting(
        controlExecutor: executor,
        onHealthMonitorReset: (_) {},
      );

      final publishedStatuses = <NetCoreStatus>[];
      service.statusNotifier.addListener(() {
        publishedStatuses.add(service.statusNotifier.value);
      });

      const cfgA = NetCoreConfig(enableDoh: false, bindPort: 19443);
      const cfgB = NetCoreConfig(enableDoh: true, bindPort: 19443);

      // 并发提交 start(cfgA) 与 start(cfgB)：前者未完成前状态不得提前发布为 running。
      final f1 = service.start(cfgA);
      final f2 = service.start(cfgB);

      await firstStartEntered.future;
      expect(service.isRunning, isFalse);
      expect(service.port, isNull);
      expect(executor.startCalls, 1);

      releaseFirstStart.complete();
      expect(await f1, isTrue);
      expect(await f2, isTrue);

      expect(maxConcurrentOps, 1, reason: '_serialize 必须严格串行化 start/stop');
      expect(executor.startCalls, 2);
      expect(service.isRunning, isTrue);
      expect(service.port, 19443);
      expect(publishedStatuses.length, 2);
      // 首次启动走轻量控制接口读代际并缓存，不重复读取。
      expect(executor.readHostGenCalls, 1);

      // 相同配置再次 ensureStart：等价配置复用，不重复触发底层启动。
      expect(await service.start(cfgB), isTrue);
      expect(executor.startCalls, 2);

      // forceRestart=true：不受等价配置去重影响，按相同端口强制重绑。
      expect(await service.start(cfgB, forceRestart: true), isTrue);
      expect(executor.startCalls, 3);
      expect(executor.startedForceRestarts.last, isTrue);
      expect(executor.startedConfigs.last['bind_port'], 19443);
      expect(service.port, 19443);

      await service.stop();
      expect(service.isRunning, isFalse);
      expect(executor.shutdownCalls, 1);
      expect(executor.shutdownExpectedGens.last, 1);
    });

    test('detach 推进宿主代际后，已排队的旧 start/stop 不复活旧核心也不误关新核心', () async {
      var nativeHostGen = 10;
      final executor = _ControlledExecutor()..hostGenerationValue = 10;
      final inFlightStartEntered = Completer<void>();
      final releaseInFlightStart = Completer<void>();

      executor.onReadHostGeneration = () async => nativeHostGen;
      executor.onStart = (configJson, forceRestart, index) async {
        final decoded = jsonDecode(configJson) as Map<String, dynamic>;
        final expectedGen = decoded['_host_generation'] as int?;
        if (index == 1) {
          inFlightStartEntered.complete();
          await releaseInFlightStart.future;
        }
        // 模拟 Rust ffi.rs 在 LIFECYCLE_LOCK 内外核对 _host_generation。
        if (expectedGen != null && expectedGen != nativeHostGen) {
          return const NetCoreStartResult(port: -1);
        }
        final port = 20000 + index;
        return NetCoreStartResult(
          port: port,
          status: NetCoreStatus(
            running: true,
            port: port,
            hostGeneration: nativeHostGen,
          ),
        );
      };

      final service = NetCoreService.forTesting(
        controlExecutor: executor,
        readHostGeneration: () => nativeHostGen,
        onHealthMonitorReset: (_) {},
      );

      // 旧宿主发起 start1（挂起中），并排队旧 start2 与旧 stop。
      final staleStart1 = service.start(const NetCoreConfig(enableDoh: false));
      final staleStart2 = service.start(const NetCoreConfig(enableDoh: true));
      final staleStop = service.stop();

      await inFlightStartEntered.future;
      expect(executor.startedConfigs.single['_host_generation'], 10);

      // 模拟宿主热重启/detach：原生代际推进且 Dart 推进控制代际并排空。
      nativeHostGen = 11;
      executor.hostGenerationValue = 11;
      final detachFuture = service.detachControlHost();

      // 放行旧 start1。
      releaseInFlightStart.complete();

      expect(await staleStart1, isFalse);
      expect(await staleStart2, isFalse);
      await staleStop;
      await detachFuture;

      // 排队的旧 start2 和旧 stop 全部因代际过期被丢弃，没有执行到底层。
      expect(executor.startCalls, 1);
      expect(executor.shutdownCalls, 0);
      expect(executor.disposeCalls, 1);
      expect(service.isRunning, isFalse);

      // 新宿主在代际 11 上启动正常成功，且携带新 _host_generation=11。
      expect(await service.start(const NetCoreConfig(enableDoh: true)), isTrue);
      expect(executor.startCalls, 2);
      expect(executor.startedConfigs.last['_host_generation'], 11);
      expect(service.isRunning, isTrue);
      expect(service.port, 20002);

      // 再次验证：原生在关停期间发生 detach_host 推进至 12（返回 staleGeneration）时，
      // 不得把新宿主运行状态误覆写为 stopped。
      final stopEntered = Completer<void>();
      final releaseStop = Completer<void>();
      executor.onShutdown = (expectedGen) async {
        stopEntered.complete();
        await releaseStop.future;
        return expectedGen == nativeHostGen
            ? NetCoreShutdownResult.stopped
            : NetCoreShutdownResult.staleGeneration;
      };
      final oldStop = service.stop();
      await stopEntered.future;
      expect(executor.shutdownExpectedGens.last, 11);
      nativeHostGen = 12;
      executor.hostGenerationValue = 12;
      releaseStop.complete();
      await oldStop;
      expect(service.isRunning, isTrue);
      expect(service.port, 20002);
    });

    test('真实 IsolateNetCoreControlExecutor：加载失败、启动前异常退出、shutdown 失败不误报 stopped', () async {
      // 1. 启动握手前异常退出：绝不永久挂死，且失败后自动清空 _workerFuture。
      final crashExecutor = IsolateNetCoreControlExecutor(
        workerEntryPoint: _crashBeforeHandshakeWorkerEntry,
      );
      addTearDown(crashExecutor.dispose);
      await expectLater(
        crashExecutor.readHostGeneration().timeout(const Duration(seconds: 2)),
        throwsA(isA<StateError>()),
      );
      // 第二次重试依然正常失败，不会卡在已失效的 Future 上。
      await expectLater(
        crashExecutor.readHostGeneration().timeout(const Duration(seconds: 2)),
        throwsA(isA<StateError>()),
      );

      // 2. 动态库加载失败：读取代际与受保护 start 均明确抛错，不伪报成功。
      final loadFailExecutor = IsolateNetCoreControlExecutor(
        workerEntryPoint: _loadFailureWorkerEntry,
      );
      addTearDown(loadFailExecutor.dispose);
      final loadFailService = NetCoreService.forTesting(
        controlExecutor: loadFailExecutor,
        onHealthMonitorReset: (_) {},
      );
      await expectLater(
        loadFailService.readHostGeneration(),
        throwsA(isA<StateError>()),
      );
      await expectLater(
        loadFailService.start(const NetCoreConfig()),
        throwsA(isA<StateError>()),
      );
      expect(loadFailService.isRunning, isFalse);

      // 3. shutdown 执行失败：必须真实向上抛错，且绝不误将运行中状态发布为 stopped！
      final shutdownFailExecutor = IsolateNetCoreControlExecutor(
        workerEntryPoint: _shutdownFailureWorkerEntry,
      );
      addTearDown(shutdownFailExecutor.dispose);
      final service = NetCoreService.forTesting(
        controlExecutor: shutdownFailExecutor,
        onHealthMonitorReset: (_) {},
      );
      expect(await service.start(const NetCoreConfig()), isTrue);
      expect(service.isRunning, isTrue);
      expect(service.port, 24567);

      await expectLater(service.stop(), throwsA(isA<StateError>()));
      expect(
        service.isRunning,
        isTrue,
        reason: 'shutdown 失败时绝不能把核心误标为 stopped',
      );
      expect(service.port, 24567);
    });

    test('真实后台 Isolate 慢控制与轻量代际读取期间，主 isolate UI Timer 持续推进不被卡死', () async {
      final executor = IsolateNetCoreControlExecutor(
        workerEntryPoint: _slowHealthyWorkerEntry,
      );
      final service = NetCoreService.forTesting(
        controlExecutor: executor,
        onHealthMonitorReset: (_) {},
      );

      var ticks = 0;
      final timer = Timer.periodic(const Duration(milliseconds: 15), (_) {
        ticks++;
      });

      try {
        final sw = Stopwatch()..start();
        final gen = await service.readHostGeneration();
        final started = await service.start(const NetCoreConfig());
        final ca = await service.generateCaAsync();
        final cache = await service.dnsCache();
        sw.stop();

        expect(gen, 7);
        expect(started, isTrue);
        expect(service.port, 23456);
        expect(ca, isNotNull);
        expect(cache.entryCount, 3);
        expect(sw.elapsedMilliseconds, greaterThanOrEqualTo(750));
        expect(
          ticks,
          greaterThanOrEqualTo(18),
          reason: '后台控制 Isolate 同步阻塞（含轻量代际读取）不应阻塞主 isolate 事件循环与 UI Timer',
        );
      } finally {
        timer.cancel();
        await executor.dispose();
      }
    });

    test('CA 单一串行写者：设置与安装入口并发、生成期出现损坏 bundle、生成与 reset 交错均保持内存与磁盘一致', () async {
      // 场景 1：设置入口（NetworkSettingsService.ensurePerDeviceCaReady）与证书安装入口
      //        （PerDeviceCertService.ensureCaCert）并发调用，只生成一次且内存与磁盘 100% 一致。
      final tempDir = await Directory.systemTemp.createTemp(
        'batch7_single_writer_ca_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final executor = _ControlledExecutor();
      final caStarted = Completer<void>();
      final releaseCa = Completer<void>();
      executor.onGenerateCa = () async {
        if (!caStarted.isCompleted) caStarted.complete();
        await releaseCa.future;
        return jsonEncode({
          'ok': true,
          'cert':
              '-----BEGIN CERTIFICATE-----\nSINGLE-WRITER-CA\n-----END CERTIFICATE-----',
          'key':
              '-----BEGIN PRIVATE KEY-----\nSINGLE-WRITER-KEY\n-----END PRIVATE KEY-----',
        });
      };

      final coreService = NetCoreService.forTesting(
        controlExecutor: executor,
        onHealthMonitorReset: (_) {},
      );
      final settingsService = NetworkSettingsService.forTesting(
        coreService: coreService,
      );
      final certService = PerDeviceCertService.forTesting(
        certsDirectory: () async => tempDir,
        generateCaAsync: coreService.generateCaAsync,
      );

      final concurrentResults = Future.wait<bool>([
        settingsService.ensurePerDeviceCaReady(certService: certService),
        certService.ensureCaCert(),
        settingsService.ensurePerDeviceCaReady(certService: certService),
        certService.ensureCaCert(),
      ]);

      await caStarted.future;
      expect(executor.generateCaCalls, 1);
      expect(await File('${tempDir.path}/ca.json').exists(), isFalse);

      releaseCa.complete();
      expect(await concurrentResults, everyElement(isTrue));
      expect(executor.generateCaCalls, 1);
      final persisted =
          jsonDecode(await File('${tempDir.path}/ca.json').readAsString())
              as Map<String, dynamic>;
      expect(certService.isLoaded, isTrue);
      expect(certService.certPem, persisted['certPem']);
      expect(certService.keyPem, persisted['keyPem']);
      expect(certService.certPem, contains('SINGLE-WRITER-CA'));
      // 不得残留任何临时文件或门文件，仅保留持久化 ca.json 与 ca.json.lock。
      final remainingNames = (await tempDir
              .list()
              .map((e) => e.uri.pathSegments.last)
              .toList())
        ..sort();
      expect(remainingNames, ['ca.json', 'ca.json.lock']);

      // 场景 2：异步生成期间磁盘上出现损坏的 ca.json bundle，
      //        必须保留损坏现场绝不静默覆写，且内存保持未加载状态。
      final corruptDir = await Directory.systemTemp.createTemp(
        'batch7_corrupt_mid_gen_',
      );
      addTearDown(() async {
        if (await corruptDir.exists()) {
          await corruptDir.delete(recursive: true);
        }
      });
      final midGenStarted = Completer<void>();
      final releaseMidGen = Completer<void>();
      final midCertService = PerDeviceCertService.forTesting(
        certsDirectory: () async => corruptDir,
        generateCaAsync: () async {
          midGenStarted.complete();
          await releaseMidGen.future;
          return (certPem: 'NEW-CERT', keyPem: 'NEW-KEY');
        },
      );
      final ensureFuture = settingsService.ensurePerDeviceCaReady(
        certService: midCertService,
      );
      await midGenStarted.future;
      // 模拟外部在异步生成期间写入了损坏 bundle。
      final corruptBundle = File('${corruptDir.path}/ca.json');
      await corruptBundle.writeAsString('{corrupt-mid-gen', flush: true);
      releaseMidGen.complete();

      expect(await ensureFuture, isFalse);
      expect(midCertService.isLoaded, isFalse);
      expect(await corruptBundle.readAsString(), '{corrupt-mid-gen');

      // 场景 3：异步生成与 reset() 交错，二者共享同一串行队列，内存与磁盘最终状态 100% 一致。
      final resetDir = await Directory.systemTemp.createTemp(
        'batch7_reset_interleave_',
      );
      addTearDown(() async {
        if (await resetDir.exists()) {
          await resetDir.delete(recursive: true);
        }
      });
      var genCount = 0;
      final firstGenEntered = Completer<void>();
      final releaseFirstGen = Completer<void>();
      final resetCertService = PerDeviceCertService.forTesting(
        certsDirectory: () async => resetDir,
        generateCaAsync: () async {
          genCount++;
          if (genCount == 1) {
            firstGenEntered.complete();
            await releaseFirstGen.future;
          }
          return (certPem: 'CERT-$genCount', keyPem: 'KEY-$genCount');
        },
      );
      final gen1Future = settingsService.ensurePerDeviceCaReady(
        certService: resetCertService,
      );
      await firstGenEntered.future;
      final resetFuture = resetCertService.reset();
      final gen2Future = resetCertService.ensureCaCert();
      releaseFirstGen.complete();

      expect(await gen1Future, isTrue);
      await resetFuture;
      expect(await gen2Future, isTrue);
      expect(genCount, 2);
      final finalDisk =
          jsonDecode(await File('${resetDir.path}/ca.json').readAsString())
              as Map<String, dynamic>;
      expect(resetCertService.isLoaded, isTrue);
      expect(resetCertService.certPem, 'CERT-2');
      expect(resetCertService.keyPem, 'KEY-2');
      expect(finalDisk['certPem'], resetCertService.certPem);
      expect(finalDisk['keyPem'], resetCertService.keyPem);
    });

    test('普通重置、重置失败、固定预设和旧宿主均不通知自动采样', () async {
      final ports = <int>[];
      final gate = Completer<void>();
      var reject = false;
      var delay = false;
      final service = NetCoreService.forTesting(
        controlExecutor: _ControlledExecutor(),
        onHealthMonitorReset: (_) {},
        onNetworkReset: ports.add,
        resetConnectionsHandler: ({required bool clearRouteHistory}) async {
          if (reject) throw StateError('重置失败');
          if (delay) await gate.future;
        },
      );
      await service.resetConnections(clearRouteHistory: true);
      expect(await service.start(const NetCoreConfig()), isTrue);
      await service.resetConnections();
      reject = true;
      await expectLater(
        service.resetConnections(clearRouteHistory: true),
        throwsStateError,
      );
      reject = false;
      expect(
        await service.start(
          const NetCoreConfig(fingerprintPreset: 'windows-edge154'),
        ),
        isTrue,
      );
      await service.resetConnections(clearRouteHistory: true);
      expect(await service.start(const NetCoreConfig()), isTrue);
      delay = true;
      final pending = service.resetConnections(clearRouteHistory: true);
      await service.detachControlHost();
      gate.complete();
      await pending;
      expect(ports, isEmpty);
    });

    test('切网时 ConnectivityService 严格等待连接与路由重置完成后再 ping', () async {
      final executor = _ControlledExecutor();
      final timeline = <String>[];
      final resetEntered = Completer<void>();
      final releaseReset = Completer<void>();
      bool? capturedClearRouteHistory;

      final coreService = NetCoreService.forTesting(
        controlExecutor: executor,
        onHealthMonitorReset: (_) {},
        onNetworkReset: (port) => timeline.add('recheck_$port'),
        resetConnectionsHandler: ({required bool clearRouteHistory}) async {
          capturedClearRouteHistory = clearRouteHistory;
          timeline.add('reset_start');
          resetEntered.complete();
          await releaseReset.future;
          timeline.add('reset_done');
        },
      );
      expect(await coreService.start(const NetCoreConfig()), isTrue);

      final connectivity = ConnectivityService.forTesting(
        netCoreService: coreService,
        enableServerPing: true,
        pingHandler: () async {
          timeline.add('ping_start');
          return true;
        },
        onConnectivityForVpn: (_) {},
      );
      addTearDown(connectivity.dispose);

      // 首个有网事件仅记录初始网络，不触发清池。
      await connectivity.handleConnectivityChangedForTesting(const [
        ConnectivityResult.wifi,
      ]);
      expect(timeline, ['ping_start']);
      timeline.clear();

      // 切网到蜂窝：必须等待 resetConnections(clearRouteHistory: true) 完成后再 ping。
      final switchFuture = connectivity.handleConnectivityChangedForTesting(
        const [ConnectivityResult.mobile],
      );
      await resetEntered.future;
      expect(timeline, ['reset_start']);

      releaseReset.complete();
      await switchFuture;

      expect(capturedClearRouteHistory, isTrue);
      expect(timeline, [
        'reset_start',
        'reset_done',
        'recheck_${coreService.port}',
        'ping_start',
      ]);
    });

    test('NetworkSettingsService 清空/强制刷新 DNS 缓存后等待完成点再刷新统计', () async {
      final executor = _ControlledExecutor();
      var cachedEntries = 5;
      final timeline = <String>[];
      final clearEntered = Completer<void>();
      final releaseClear = Completer<void>();

      executor.onDnsCache = () async {
        timeline.add('read_stats($cachedEntries)');
        return NetCoreDnsCache(entryCount: cachedEntries, records: const []);
      };

      final coreService = NetCoreService.forTesting(
        controlExecutor: executor,
        onHealthMonitorReset: (_) {},
        clearDnsCacheHandler: () async {
          timeline.add('clear_dns_start');
          if (!clearEntered.isCompleted) {
            clearEntered.complete();
            await releaseClear.future;
          }
          cachedEntries = 0;
          timeline.add('clear_dns_done');
        },
        resetConnectionsHandler: ({required bool clearRouteHistory}) async {
          timeline.add('reset_connections(route=$clearRouteHistory)');
        },
      );
      expect(await coreService.start(const NetCoreConfig()), isTrue);

      final settings = NetworkSettingsService.forTesting(
        coreService: coreService,
      );
      await settings.refreshDnsCacheStats();
      expect(settings.dnsCacheEntryCount, 5);
      timeline.clear();

      // clearDnsCache 未完成前不得提前刷新统计。
      final clearFuture = settings.clearDnsCache();
      await clearEntered.future;
      expect(timeline, ['clear_dns_start']);
      expect(settings.dnsCacheEntryCount, 5);

      releaseClear.complete();
      await clearFuture;
      expect(settings.dnsCacheEntryCount, 0);
      expect(timeline, [
        'clear_dns_start',
        'clear_dns_done',
        'read_stats(0)',
      ]);

      // forceRefreshDnsCache 依次等待清 DNS、清连接池+路由记忆，再刷新统计。
      cachedEntries = 3;
      timeline.clear();
      await settings.forceRefreshDnsCache();
      expect(settings.dnsCacheEntryCount, 0);
      expect(timeline, [
        'clear_dns_start',
        'clear_dns_done',
        'reset_connections(route=true)',
        'read_stats(0)',
      ]);
      expect(executor.dnsCacheDetails, everyElement(isFalse));

      executor.onDnsCache = () async => NetCoreDnsCache(
        entryCount: 5,
        records: [
          for (final (host, kind) in [
            ('b.test', 'ip'),
            ('a.test', 'ip'),
            ('a.test', 'preferred_ip'),
          ])
            NetCoreDnsRecord(
              host: host,
              kind: kind,
              values: const [],
              ttl: Duration.zero,
            ),
        ],
      );
      final records = await settings.dnsCacheRecords();
      expect(executor.dnsCacheDetails.last, isTrue);
      expect(records.map((r) => '${r.host}/${r.kind}'), [
        'a.test/preferred_ip',
        'a.test/ip',
        'b.test/ip',
      ]);
      executor.onDnsCache = () async => throw StateError('DNS 查询失败');
      expect(await settings.dnsCacheRecords(), isEmpty);
    });

    test('ensurePerDeviceCaReady 禁止绕队快路径：挂起 reset 后再调必等 reset 完成并重新生成有效 CA', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'fluxdo_ca_reset_queue_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      final resetDirEntered = Completer<void>();
      final releaseResetDir = Completer<void>();
      var dirCalls = 0;
      var generateSeq = 0;

      final certService = PerDeviceCertService.forTesting(
        certsDirectory: () async {
          dirCalls++;
          // 第 1 次为首次加载，第 2 次为 reset() 期间故意挂起。
          if (dirCalls == 2) {
            if (!resetDirEntered.isCompleted) resetDirEntered.complete();
            await releaseResetDir.future;
          }
          return tempDir;
        },
        generateCaAsync: () async {
          final id = ++generateSeq;
          return (certPem: 'CERT-GEN-$id', keyPem: 'KEY-GEN-$id');
        },
      );
      final settings = NetworkSettingsService.forTesting(
        coreService: NetCoreService.forTesting(
          controlExecutor: _ControlledExecutor(),
          onHealthMonitorReset: (_) {},
        ),
      );

      // 先让 certService 进入已加载态（isLoaded == true）。
      expect(await certService.ensureCaCert(), isTrue);
      expect(certService.isLoaded, isTrue);
      expect(certService.certPem, 'CERT-GEN-1');

      // 入队挂起 reset()：此时 reset 已在队列前端执行并清空内存后挂起在目录访问。
      final resetFuture = certService.reset();
      await resetDirEntered.future;

      // 立即通过设置入口调 ensurePerDeviceCaReady()：不得绕过串行队列直接返回空 PEM！
      final readyFuture = settings.ensurePerDeviceCaReady(
        certService: certService,
      );
      var readyFinishedEarly = false;
      unawaited(readyFuture.then((_) => readyFinishedEarly = true));
      await Future<void>.delayed(const Duration(milliseconds: 25));
      expect(
        readyFinishedEarly,
        isFalse,
        reason: 'ensurePerDeviceCaReady 必须排队等待前方 reset() 完成',
      );

      releaseResetDir.complete();
      await resetFuture;
      expect(await readyFuture, isTrue);

      // 完成后内存与磁盘必须均为新生成的有效非空 CA，绝不可是空 PEM！
      expect(certService.isLoaded, isTrue);
      expect(certService.certPem, 'CERT-GEN-2');
      expect(certService.keyPem, 'KEY-GEN-2');
      final disk =
          jsonDecode(await File('${tempDir.path}/ca.json').readAsString())
              as Map<String, dynamic>;
      expect(disk['certPem'], 'CERT-GEN-2');
      expect(disk['keyPem'], 'KEY-GEN-2');
    });

    test('两个独立 PerDeviceCertService 实例共享目录并发 ensureCaCert / reset 保持一致且零临时文件冲突', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'fluxdo_ca_cross_instance_',
      );
      addTearDown(() => tempDir.delete(recursive: true));

      var genA = 0;
      var genB = 0;
      final svcA = PerDeviceCertService.forTesting(
        certsDirectory: () async => tempDir,
        generateCaAsync: () async {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          return (certPem: 'CERT-A-${++genA}', keyPem: 'KEY-A-$genA');
        },
      );
      final svcB = PerDeviceCertService.forTesting(
        certsDirectory: () async => tempDir,
        generateCaAsync: () async {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          return (certPem: 'CERT-B-${++genB}', keyPem: 'KEY-B-$genB');
        },
      );

      // 1. 两个独立实例并发 ensureCaCert：受目录级独占锁 ca.json.lock 保护，只落盘 1 份且双方一致。
      final both = await Future.wait([
        svcA.ensureCaCert(),
        svcB.ensureCaCert(),
      ]);
      expect(both, [true, true]);
      expect(genA + genB, 1, reason: '目录互斥锁应确保共享目录首次仅生成 1 份 CA');
      expect(svcA.certPem, svcB.certPem);
      expect(svcA.keyPem, svcB.keyPem);
      final disk1 =
          jsonDecode(await File('${tempDir.path}/ca.json').readAsString())
              as Map<String, dynamic>;
      expect(disk1['certPem'], svcA.certPem);
      expect(disk1['keyPem'], svcA.keyPem);

      // 2. 两实例交错并发 reset + ensureCaCert：绝无临时文件/锁文件冲突或残留。
      await Future.wait([
        svcA.reset(),
        svcB.reset(),
      ]);
      final secondRound = await Future.wait([
        svcA.ensureCaCert(),
        svcB.ensureCaCert(),
      ]);
      expect(secondRound, [true, true]);
      expect(svcA.certPem, svcB.certPem);
      final disk2 =
          jsonDecode(await File('${tempDir.path}/ca.json').readAsString())
              as Map<String, dynamic>;
      expect(disk2['certPem'], svcA.certPem);
      expect(disk2['keyPem'], svcA.keyPem);

      final leftovers = tempDir
          .listSync()
          .where(
            (e) => e.path.endsWith('.tmp') || e.path.endsWith('.gate'),
          )
          .toList();
      expect(leftovers, isEmpty, reason: '操作结束后不得残留任何 .tmp 或 .gate 文件');
      expect(
        await File('${tempDir.path}/ca.json.lock').exists(),
        isTrue,
        reason: '持久化锁文件 ca.json.lock 永不删除',
      );
    });

    test('异步状态刷新不阻塞主 isolate、停机态切网仍透传路由重置', () async {
      // 启动返回 status == null 时与 refreshStatusAsync() 均走后台 worker 异步读取，
      //    期间主 isolate UI Timer 持续推进不被阻塞。
      final isolateExecutor = IsolateNetCoreControlExecutor(
        workerEntryPoint: _slowHealthyWorkerEntry,
      );
      final slowService = NetCoreService.forTesting(
        controlExecutor: isolateExecutor,
        onHealthMonitorReset: (_) {},
      );
      addTearDown(isolateExecutor.dispose);

      var ticks = 0;
      final timer = Timer.periodic(
        const Duration(milliseconds: 20),
        (_) => ticks++,
      );
      try {
        await slowService.refreshStatusAsync();
      } finally {
        timer.cancel();
      }
      expect(ticks, greaterThanOrEqualTo(3), reason: '异步刷新状态期间主 isolate Timer 必须持续推进');
      expect(slowService.isRunning, isTrue);
      expect(slowService.status.templateReady, isTrue);

      final fakeExecutor = _ControlledExecutor();
      fakeExecutor.onStart = (cfg, force, idx) async =>
          const NetCoreStartResult(port: 29001);
      final resetCalls = <bool>[];
      final stoppedService = NetCoreService.forTesting(
        controlExecutor: fakeExecutor,
        onHealthMonitorReset: (_) {},
        resetConnectionsHandler: ({required bool clearRouteHistory}) async {
          resetCalls.add(clearRouteHistory);
        },
      );

      // Core 停止态（!isRunning）：clearRouteHistory=false 早退跳过，
      //    clearRouteHistory=true（切网）必须依然透传以清理共享 LRU 解析器传输与路由！
      expect(stoppedService.isRunning, isFalse);
      await stoppedService.resetConnections(
        reason: '停机同网恢复',
        clearRouteHistory: false,
      );
      expect(resetCalls, isEmpty);

      await stoppedService.resetConnections(
        reason: '停机期间切网',
        clearRouteHistory: true,
      );
      expect(resetCalls, [true]);

      // 已确认启动但状态读取失败时，保留端口，不重复启动或补读。
      expect(await stoppedService.start(const NetCoreConfig()), isTrue);
      expect(fakeExecutor.startCalls, 1);
      expect(fakeExecutor.statusCalls, 0);
      expect(stoppedService.isRunning, isTrue);
      expect(stoppedService.port, 29001);
      fakeExecutor.onStatus = () async =>
          const NetCoreStatus(running: true, port: 29001, templateReady: true);
      await stoppedService.refreshStatusAsync();
      expect(stoppedService.status.templateReady, isTrue);

      // 查询异常保持已有快照，只有明确的 stopped 才关闭运行状态。
      final running = stoppedService.status;
      fakeExecutor.onStatus = () async => throw StateError('查询失败');
      await stoppedService.refreshStatusAsync();
      expect(stoppedService.status, same(running));
      fakeExecutor.onStatus = () async => const NetCoreStatus.stopped();
      await stoppedService.refreshStatusAsync();
      expect(stoppedService.isRunning, isFalse);
    });

    test('双独立实例单方重置失效缓存，且三层正交锁验证内核独占文件锁、IsolateNameServer 互斥与零句柄残留', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'fluxdo_ca_cross_reset_and_locks_',
      );
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      var genA = 0;
      var genB = 0;
      final svcA = PerDeviceCertService.forTesting(
        certsDirectory: () async => tempDir,
        generateCaAsync: () async {
          final id = ++genA;
          // 刻意让多次生成的新旧 PEM 字节长度完全一致，证明即使同毫秒同长度也能精准感知更换。
          return (certPem: 'CERT-A-$id-SAME-LEN', keyPem: 'KEY-A-$id-SAME-LEN');
        },
      );
      final svcB = PerDeviceCertService.forTesting(
        certsDirectory: () async => tempDir,
        generateCaAsync: () async {
          final id = ++genB;
          return (certPem: 'CERT-B-$id-SAME-LEN', keyPem: 'KEY-B-$id-SAME-LEN');
        },
      );

      // (a) A、B 两个独立实例都加载同一份初始 CA（双方均 isLoaded == true）。
      expect(await svcA.ensureCaCert(), isTrue);
      expect(await svcB.ensureCaCert(), isTrue);
      expect(svcA.certPem, 'CERT-A-1-SAME-LEN');
      expect(svcB.certPem, 'CERT-A-1-SAME-LEN');

      // 仅 A 执行 reset() 并重新生成新 CA（此时 B 内存中仍留着旧 CERT-A-1）。
      await svcA.reset();
      expect(await svcA.ensureCaCert(), isTrue);
      expect(svcA.certPem, 'CERT-A-2-SAME-LEN');

      // B 紧接着调 ensureCaCert()：必须检测到磁盘 ca.json 已更换、失效旧缓存并立即拿到 A 的新 CA！
      expect(await svcB.ensureCaCert(), isTrue);
      expect(
        svcB.certPem,
        'CERT-A-2-SAME-LEN',
        reason: '另一实例重置并生成新 CA 后，B 绝不可继续返回内存里的旧 PEM',
      );
      expect(svcB.keyPem, 'KEY-A-2-SAME-LEN');
      expect(genB, 0, reason: 'B 应直接从磁盘重载 A 的新 CA，无需重复生成');

      // (b) 模拟外部进程/独立句柄持有 ca.json.lock 的 FileLock.exclusive 时，
      //     另一个 PerDeviceCertService 实例必须阻塞等待直到外层 unlock()+close() 才进入并成功读写，
      //     且全程绝不删除 ca.json.lock 破坏锁。
      final kernelLockDir = await Directory.systemTemp.createTemp(
        'fluxdo_ca_kernel_lock_',
      );
      addTearDown(() async {
        if (await kernelLockDir.exists()) {
          await kernelLockDir.delete(recursive: true);
        }
      });

      final lockFile = File('${kernelLockDir.path}/ca.json.lock');
      final releaseExternalLock = await _acquireExternalExclusiveFileLock(
        lockFile,
      );
      var externalReleased = false;
      addTearDown(() async {
        if (!externalReleased) {
          externalReleased = true;
          await releaseExternalLock();
        }
      });

      var generatedAfterLock = 0;
      final svcUnderKernelLock = PerDeviceCertService.forTesting(
        certsDirectory: () async => kernelLockDir,
        generateCaAsync: () async {
          generatedAfterLock++;
          return (certPem: 'CERT-AFTER-KERNEL-LOCK', keyPem: 'KEY-AFTER-KERNEL-LOCK');
        },
      );

      final blockedEnsure = svcUnderKernelLock.ensureCaCert();
      var ensureDoneEarly = false;
      unawaited(blockedEnsure.then((_) => ensureDoneEarly = true));
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(
        ensureDoneEarly,
        isFalse,
        reason: '外部持有 ca.json.lock 独占内核锁期间，PerDeviceCertService 必须阻塞等待',
      );
      expect(
        generatedAfterLock,
        0,
        reason: '未获得内核文件锁前绝不可进入 CA 生成与读写临界区',
      );
      expect(
        await lockFile.exists(),
        isTrue,
        reason: '阻塞等待期间绝不可删除持久化锁文件 ca.json.lock',
      );
      expect(await File('${kernelLockDir.path}/ca.json').exists(), isFalse);

      // 释放外部独占锁（unlock + close）后，等待中的实例立即唤醒并完成 CA 生成与落盘。
      externalReleased = true;
      await releaseExternalLock();

      expect(await blockedEnsure, isTrue);
      expect(generatedAfterLock, 1);
      expect(svcUnderKernelLock.certPem, 'CERT-AFTER-KERNEL-LOCK');
      expect(svcUnderKernelLock.keyPem, 'KEY-AFTER-KERNEL-LOCK');
      final persistedAfterLock =
          jsonDecode(
                await File('${kernelLockDir.path}/ca.json').readAsString(),
              )
              as Map<String, dynamic>;
      expect(persistedAfterLock['certPem'], 'CERT-AFTER-KERNEL-LOCK');
      expect(persistedAfterLock['keyPem'], 'KEY-AFTER-KERNEL-LOCK');
      expect(
        await lockFile.exists(),
        isTrue,
        reason: '完成后持久化锁文件 ca.json.lock 仍保留不删',
      );
      expect(
        await File('${kernelLockDir.path}/ca.json.lock.gate').exists(),
        isFalse,
        reason: '不再产生任何 .lock.gate 门文件',
      );
      // 验证关闭句柄无泄漏：操作完成后在 Windows 上可直接删除整个目录。
      await kernelLockDir.delete(recursive: true);
      expect(await kernelLockDir.exists(), isFalse);

      // (c) 验证层 2 IsolateNameServer 同名锁映射已存在时，另一调用方严格等待至持有者释放后才进入，
      //     正常与异常退出后映射均清零，且临时目录在 Windows 上可立即干净删除无句柄残留。
      final nameServerDir = await Directory.systemTemp.createTemp(
        'fluxdo_ca_isolate_name_lock_',
      );
      addTearDown(() async {
        if (await nameServerDir.exists()) {
          await nameServerDir.delete(recursive: true);
        }
      });

      final lockName = await PerDeviceCertService.isolateLockNameForTesting(
        nameServerDir,
      );
      final holderPort = ReceivePort();
      var holderRemoved = false;
      expect(
        IsolateNameServer.registerPortWithName(holderPort.sendPort, lockName),
        isTrue,
      );
      addTearDown(() {
        if (!holderRemoved) {
          IsolateNameServer.removePortNameMapping(lockName);
          holderRemoved = true;
        }
        holderPort.close();
      });

      final svcNameServer = PerDeviceCertService.forTesting(
        certsDirectory: () async => nameServerDir,
        generateCaAsync: () async => (
          certPem: 'CERT-AFTER-NAMESERVER',
          keyPem: 'KEY-AFTER-NAMESERVER',
        ),
      );

      var enteredCritical = false;
      final waitingLockFuture = svcNameServer.withDirectoryLockForTesting(
        nameServerDir,
        () async {
          enteredCritical = true;
          return 'ok';
        },
      );

      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(
        enteredCritical,
        isFalse,
        reason: 'IsolateNameServer 同名映射已被占用时，必须阻塞等待绝不强抢进入',
      );
      expect(
        IsolateNameServer.lookupPortByName(lockName),
        isNotNull,
        reason: '等待方绝不可擅自移除他人注册的锁映射',
      );

      // 原持有者释放映射并关闭端口后，等待方立即进入并完成，结束后映射清零。
      IsolateNameServer.removePortNameMapping(lockName);
      holderRemoved = true;
      holderPort.close();

      expect(await waitingLockFuture, 'ok');
      expect(enteredCritical, isTrue);
      expect(
        IsolateNameServer.lookupPortByName(lockName),
        isNull,
        reason: '正常退出临界区后 IsolateNameServer 映射必须清零',
      );

      // 异常路径同样必须清理 IsolateNameServer 映射与关闭内核文件句柄。
      await expectLater(
        svcNameServer.withDirectoryLockForTesting(nameServerDir, () async {
          throw StateError('simulated lock body error');
        }),
        throwsA(isA<StateError>()),
      );
      expect(
        IsolateNameServer.lookupPortByName(lockName),
        isNull,
        reason: '异常退出临界区后 IsolateNameServer 映射必须清零',
      );

      // 显式验证 Windows 上无任何文件句柄残留：目录可立即递归删除。
      await nameServerDir.delete(recursive: true);
      expect(await nameServerDir.exists(), isFalse);
    });

    test('IsolateNameServer 缺失（register 恒返 false、lookup 返 null）时通过探针即时降级，且瞬时释放竞态不误降级', () async {
      // 场景 1：模拟引擎名称服务缺失（register 恒返 false、lookup 恒返 null），
      //        必须通过唯一探针立即判定不可用并降级走层 1 + 层 3，毫秒级完成 ensureCaCert（绝不自旋超时抛错）。
      final missingDir = await Directory.systemTemp.createTemp(
        'fluxdo_ca_nameserver_missing_',
      );
      addTearDown(() async {
        if (await missingDir.exists()) {
          await missingDir.delete(recursive: true);
        }
      });

      final registeredNames = <String>[];
      final removedNames = <String>[];
      final missingNameServer = (
        register: (SendPort _, String name) {
          registeredNames.add(name);
          return false;
        },
        lookup: (String _) => null,
        remove: (String name) {
          removedNames.add(name);
          return false;
        },
      );

      var genCount = 0;
      final svc1 = PerDeviceCertService.forTesting(
        certsDirectory: () async => missingDir,
        generateCaAsync: () async {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          final id = ++genCount;
          return (certPem: 'CERT-FALLBACK-$id', keyPem: 'KEY-FALLBACK-$id');
        },
        isolateNameServer: missingNameServer,
      );
      final svc2 = PerDeviceCertService.forTesting(
        certsDirectory: () async => missingDir,
        generateCaAsync: () async {
          final id = ++genCount;
          return (certPem: 'CERT-FALLBACK-$id', keyPem: 'KEY-FALLBACK-$id');
        },
        isolateNameServer: missingNameServer,
      );

      final sw = Stopwatch()..start();
      final results = await Future.wait([
        svc1.ensureCaCert(),
        svc2.ensureCaCert(),
      ]);
      sw.stop();

      expect(results, [true, true]);
      expect(
        sw.elapsedMilliseconds,
        lessThan(1000),
        reason: '名称服务缺失必须经探针立刻降级，绝不能空转 30s 超时',
      );
      expect(genCount, 1, reason: '降级跳过层 2 后，层 1 + 层 3 仍保证同目录并发仅生成 1 份 CA');
      expect(svc1.certPem, 'CERT-FALLBACK-1');
      expect(svc2.certPem, 'CERT-FALLBACK-1');
      expect(
        registeredNames.any((n) => n.startsWith('fluxdo.per_device_cert_lock.')),
        isTrue,
      );
      expect(
        registeredNames.any(
          (n) => n.startsWith('fluxdo.per_device_cert_probe.'),
        ),
        isTrue,
        reason: 'register=false 且 lookup=null 时必须发唯一探针区分缺失与瞬时释放',
      );
      expect(removedNames, isEmpty, reason: '未成功注册时绝不调用 removePortNameMapping');

      // 场景 2：瞬时释放竞态（首次 register 锁名返 false、lookup 返 null，但探针 register 返 true）：
      //        必须清理探针且判定名称服务健康，下一轮正常拿到锁名并在退出时准确移除锁名。
      final raceDir = await Directory.systemTemp.createTemp(
        'fluxdo_ca_nameserver_transient_race_',
      );
      addTearDown(() async {
        if (await raceDir.exists()) {
          await raceDir.delete(recursive: true);
        }
      });

      final lockName = await PerDeviceCertService.isolateLockNameForTesting(
        raceDir,
      );
      var lockRegisterAttempts = 0;
      String? seenProbeName;
      final raceRemoved = <String>[];
      var probeRemovedBeforeSecondLockAttempt = false;
      var lockHeldDuringGenerate = false;
      final transientRaceNameServer = (
        register: (SendPort _, String name) {
          if (name == lockName) {
            lockRegisterAttempts++;
            if (lockRegisterAttempts == 2) {
              probeRemovedBeforeSecondLockAttempt =
                  seenProbeName != null &&
                  raceRemoved.length == 1 &&
                  raceRemoved.single == seenProbeName;
            }
            // 第 1 次模拟与刚释放的持有者撞车，第 2 次成功获取。
            return lockRegisterAttempts >= 2;
          }
          if (name.startsWith('fluxdo.per_device_cert_probe.')) {
            seenProbeName = name;
            return true;
          }
          return false;
        },
        lookup: (String _) => null,
        remove: (String name) {
          raceRemoved.add(name);
          return true;
        },
      );

      final raceSvc = PerDeviceCertService.forTesting(
        certsDirectory: () async => raceDir,
        generateCaAsync: () async {
          lockHeldDuringGenerate =
              seenProbeName != null &&
              raceRemoved.length == 1 &&
              raceRemoved.single == seenProbeName;
          return (
            certPem: 'CERT-RACE-OK',
            keyPem: 'KEY-RACE-OK',
          );
        },
        isolateNameServer: transientRaceNameServer,
      );

      expect(await raceSvc.ensureCaCert(), isTrue);
      expect(raceSvc.certPem, 'CERT-RACE-OK');
      expect(lockRegisterAttempts, 2, reason: '探针证明服务健康后应继续重试并在下一轮拿到锁');
      expect(seenProbeName, isNotNull);
      expect(
        probeRemovedBeforeSecondLockAttempt,
        isTrue,
        reason: '第二次注册正式锁前必须已完成探针映射清理',
      );
      expect(
        lockHeldDuringGenerate,
        isTrue,
        reason: 'generateCaAsync 执行期间正式锁映射必须仍被持有、绝不可提前移除',
      );
      expect(
        raceRemoved,
        [seenProbeName, lockName],
        reason: '先立即清理探针映射，临界区结束后再移除正式锁映射',
      );
    });

    test('readDiagnosticsAsync 经后台控制 worker 异步采集，不触碰主 isolate 同步 FFI 且不阻塞 UI Timer', () async {
      // 1. 真实后台 Isolate 慢 worker 期间主 isolate UI Timer 持续推进，诊断快照为 live。
      final isolateExecutor = IsolateNetCoreControlExecutor(
        workerEntryPoint: _slowHealthyWorkerEntry,
      );
      final service = NetCoreService.forTesting(
        controlExecutor: isolateExecutor,
        onHealthMonitorReset: (_) {},
      );
      addTearDown(isolateExecutor.dispose);

      var ticks = 0;
      final timer = Timer.periodic(
        const Duration(milliseconds: 20),
        (_) => ticks++,
      );
      final NetCoreDiagnosticSnapshot snapshot;
      try {
        snapshot = await service.readDiagnosticsAsync();
      } finally {
        timer.cancel();
      }
      expect(ticks, greaterThanOrEqualTo(3), reason: '异步采集诊断期间主 isolate Timer 必须持续推进');
      expect(snapshot.readStatus, 'live');
      final fields = snapshot.toLogFields(appProxyEnabled: false);
      expect(fields['coreStatusRead'], 'live');
      expect(fields['coreRunning'], isTrue);

      // 2. 验证受控 executor 下各种返回分支（live / unavailable / invalid / read_failed）均经后台 worker，不走主 isolate 同步 FFI。
      final controlled = _ControlledExecutor();
      final diagService = NetCoreService.forTesting(
        controlExecutor: controlled,
        onHealthMonitorReset: (_) {},
      );
      controlled.onDiagnostics = () async =>
          const NetCoreDiagnosticSnapshot.unavailable();
      expect(
        (await diagService.readDiagnosticsAsync()).readStatus,
        'status_unavailable',
      );

      controlled.onDiagnostics = () async =>
          const NetCoreDiagnosticSnapshot.invalid();
      expect(
        (await diagService.readDiagnosticsAsync()).readStatus,
        'status_invalid',
      );

      controlled.onDiagnostics = () async => throw StateError('worker failed');
      expect(
        (await diagService.readDiagnosticsAsync()).readStatus,
        'status_read_failed',
      );
      expect(controlled.diagnosticCalls, 3);
      expect(controlled.statusCalls, 0);

      final pending = Completer<NetCoreDiagnosticSnapshot>();
      controlled.onDiagnostics = () => pending.future;
      final stale = diagService.readDiagnosticsAsync();
      await diagService.detachControlHost();
      pending.complete(
        NetCoreDiagnosticSnapshot.fromNative(activeDiagnostics()),
      );
      expect((await stale).readStatus, 'status_unavailable');
    });
  });
}
