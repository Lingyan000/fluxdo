import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/native/fluxdo_core_library.dart';
import 'package:fluxdo/services/native/generated/frb/api.dart' as api;
import 'package:fluxdo/services/network/core/net_core_diagnostics.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';

import 'network_diagnostics_fixture.dart';

NetCoreStatus _statusWithDetails(String details, String h3Details) =>
    NetCoreStatus.fromNative(
      api.NetworkStatus(
        hostGeneration: 3,
        active: api.ActiveNetworkStatus(
          establishedConnections: 42,
          pooledHttp2: 1,
          pooledHttp3: 0,
          pooledHttp1Idle: 2,
          activeWebviewTunnels: 0,
          templateReady: true,
          diagnostics: activeDiagnostics(
            details: details,
            h3Details: h3Details,
          ),
          webviewMitm: false,
          allowUncalibratedHttp3: false,
          doh: false,
        ),
      ),
    );

void main() {
  test('跨 isolate 后读取固定字段不解析模板或 H3 扩展', () async {
    final status = await Isolate.run(() => _statusWithDetails('{', '[]'));
    expect(status.establishedConnections, 42);
    expect(status.templateReady, isTrue);
    expect(status.requestMetrics?.inFlight, 3);
    final fields = status.templateDiagnostics;
    expect(fields.containsKey('user_agent'), isTrue);
    expect(fields['user_agent'], isNull);
    expect(fields['cache_state'], 'runtime_changed');
    final h3 = fields['h3'] as Map;
    expect(h3.containsKey('error'), isTrue);
    expect(h3['error'], isNull);
    expect(h3['epoch'], 1);
    expect(() => fields['coverage'], throwsFormatException);
    expect(() => h3.keys.toList(), throwsA(isA<TypeError>()));
    expect(fields['ready'], isTrue);
    expect(() => h3.clear(), throwsUnsupportedError);
  });

  test('模板与 H3 各自按需解码并复用同一快照的扩展对象', () {
    final fields = _statusWithDetails(
      '{"extra":[1],"user_agent":"stale","source":"stale"}',
      '{',
    ).templateDiagnostics;
    expect(fields.keys, contains('extra'));
    expect(fields['extra'], [1]);
    expect(fields['extra'], same(fields['extra']));
    expect(fields.keys.where((key) => key == 'source'), hasLength(1));
    expect(fields['source'], isNull);
    expect(fields['user_agent'], isNull);
    expect(() => fields['h3']['activity'], throwsFormatException);

    final other = _statusWithDetails(
      '{',
      '{"activity":{"123":{"tcp_requests":7}},"epoch":99}',
    ).templateDiagnostics;
    final probe = other['h3'] as Map;
    expect(probe['activity']['123']['tcp_requests'], 7);
    expect(probe['activity'], same(other['h3']['activity']));
    expect(probe['epoch'], 1);
    expect(probe.keys.where((key) => key == 'epoch'), hasLength(1));
    expect(probe['epoch'], 1);
    expect(() => other.keys.toList(), throwsFormatException);
  });

  test('类型化状态保留连接计数、配置和模板详情，诊断不带原始 UA', () {
    const active = api.ActiveNetworkDiagnostics(
      requestMetrics: sampleRequestMetrics,
      templateSource: 'preset',
      templateMode: 'fixed',
      templatePreset: 'sample',
      systemProxy: true,
      template: api.TemplateDiagnostics(
        ready: false,
        fetchHeadersSampled: true,
        tlsObservations: 1 << 35,
        needsRevalidation: false,
        cacheState: 'runtime_changed',
        cacheRevision: 'test',
        fetchH2PrioritySampled: true,
        systemProxy: false,
        detailsJson: '{"extra":[1,"future"],"ready":true,"h3":"stale"}',
        h3: api.H3Diagnostics(
          enabledForTemplate: false,
          epoch: 1 << 33,
          observations: 1,
          error: 'sample failed',
          reason: 'not calibrated',
          detailsJson:
              '{"epoch":0,"activity":{"123":{"tcp_requests":3}},'
              '"probe_ca_pem":{"123":"private-debug-cert"}}',
        ),
      ),
    );
    final status = NetCoreStatus.fromNative(
      const api.NetworkStatus(
        hostGeneration: 8,
        active: api.ActiveNetworkStatus(
          port: 3456,
          establishedConnections: 1 << 36,
          pooledHttp2: 2,
          pooledHttp3: 3,
          pooledHttp1Idle: 4,
          activeWebviewTunnels: 5,
          templateReady: true,
          diagnostics: active,
          sampledUserAgent: 'sampled-agent',
          userAgent: 'test-agent',
          webviewMitm: true,
          allowUncalibratedHttp3: true,
          doh: true,
        ),
      ),
    );
    expect(status.running, isTrue);
    expect(status.hostGeneration, 8);
    expect(status.port, 3456);
    expect(status.establishedConnections, 1 << 36);
    expect(status.pooledHttp2, 2);
    expect(status.pooledHttp3, 3);
    expect(status.pooledHttp1Idle, 4);
    expect(status.activeWebViewTunnels, 5);
    expect(status.requestMetrics, sampleRequestMetrics);
    expect(status.templateReady, isTrue);
    final details = status.templateDiagnostics;
    expect(details['ready'], isFalse);
    expect(details['user_agent'], 'sampled-agent');
    expect(details['system_proxy'], isFalse);
    expect(details['tls_observations'], 1 << 35);
    expect(details['cache_state'], 'runtime_changed');
    expect(details['extra'], [1, 'future']);
    expect(details['h3']['epoch'], 1 << 33);
    expect(details['h3']['probe_ca_pem']['123'], 'private-debug-cert');
    final encoded = jsonDecode(jsonEncode(details)) as Map;
    expect(encoded['extra'], [1, 'future']);
    expect(encoded['ready'], isFalse);
    expect(encoded['h3']['epoch'], 1 << 33);
    expect(encoded['h3']['activity']['123']['tcp_requests'], 3);
    expect(() => status.templateDiagnostics.clear(), throwsUnsupportedError);
    expect(status.userAgent, 'test-agent');
    expect(status.webViewMitm, isTrue);
    expect(status.allowUncalibratedHttp3, isTrue);
    expect(status.doh, isTrue);
    expect(status.systemProxy, isTrue);
    final fields = NetCoreDiagnosticSnapshot.fromNative(active)
        .toLogFields(appProxyEnabled: false);
    expect(fields['coreStatusRead'], 'live');
    expect(fields['coreRunning'], true);
    expect(fields['proxySource'], 'system');
    expect(fields['templateMode'], 'fixed');
    expect(fields['templateSource'], 'preset');
    expect(fields['templatePreset'], 'sample');
    expect(fields['h3CalibrationState'], 'notReady');
    expect(fields['h3CalibrationReason'], 'sample failed');
    expect(fields['templateDiagnostics']['extra'], [1, 'future']);
    expect(details['h3']['probe_ca_pem']['123'], 'private-debug-cert');
    expect(details['user_agent'], 'sampled-agent');
    expect(fields['templateDiagnostics']['h3']['activity'], {
      '123': {'tcp_requests': 3},
    });
    expect(jsonEncode(fields), isNot(contains('test-agent')));
    expect(jsonEncode(fields), isNot(contains('sampled-agent')));
    expect(jsonEncode(fields), isNot(contains('private-debug-cert')));
  });

  test('未启动时保留宿主代际，代理和模板配置保持未知', () {
    final stopped = NetCoreStatus.fromNative(
      const api.NetworkStatus(hostGeneration: 9),
    );
    expect(stopped.hostGeneration, 9);
    expect(stopped.running, isFalse);
    expect(stopped.requestMetrics, isNull);
    final fields = NetCoreDiagnosticSnapshot.fromNative(null)
        .toLogFields(appProxyEnabled: false);
    expect(fields['proxySource'], 'unknown');
    expect(fields['coreRequestMetrics'], isNull);
    expect(fields['templateMode'], isNull);
    expect(fields['templateDiagnostics'], isNull);
  });

  final env = Platform.environment;
  test('Flutter 后台 isolate 加载指定的网络核心', () async {
    final path = await Isolate.run(
      () => FluxdoCoreLibrary.resolve(FluxdoModule.net, onError: fail)?.path,
    );
    expect(path, File(env['FLUXDO_TEST_CORE']!).absolute.path);
  }, skip: (env['FLUXDO_TEST_CORE'] ?? '').isEmpty);

  test('出口查询可先于启动，不依赖活跃核心也不改变宿主代际', () async {
    final executor = IsolateNetCoreControlExecutor();
    addTearDown(executor.dispose);
    final generation = await executor.readHostGeneration();
    await executor.readRouteKey();
    final status = await executor.readStatus();
    expect(status.running, isFalse);
    expect(status.hostGeneration, generation);
  }, skip: (env['FLUXDO_TEST_CORE'] ?? '').isEmpty);

  test('控制 isolate 首次初始化期间仍顺序处理启动、查询和条件关停', () async {
    final executor = IsolateNetCoreControlExecutor();
    final generation = await executor.readHostGeneration();
    late final NetCoreStatus snapshot;
    try {
      final start = executor.start(
        jsonEncode({
          'bind_addr': '127.0.0.1',
          'bind_port': 0,
          'enable_doh': false,
          '_host_generation': generation,
        }),
        forceRestart: true,
      );
      final reading = executor.readStatus();
      final stopping = executor.shutdown(expectedHostGeneration: generation);
      final started = await start;
      snapshot = await reading;
      expect(await stopping, NetCoreShutdownResult.stopped);
      expect(started.port, greaterThan(0));
      expect(started.status?.port, started.port);
      expect(snapshot.port, started.port);
      expect(snapshot.hostGeneration, generation);
      expect(snapshot.doh, false);
      final stopped = await executor.readStatus();
      expect(stopped.running, false);
      expect(stopped.hostGeneration, generation);
    } finally {
      await executor.dispose();
    }
    // 关停并销毁控制 isolate 后才首次读取，两段详情仍来自关停前的快照。
    final fields = snapshot.templateDiagnostics;
    expect(fields['verification_scope']['cf_acceptance'], 'not_verified');
    expect(fields['h3']['probe_ports'], isA<List>());
  }, skip: (env['FLUXDO_TEST_CORE'] ?? '').isEmpty);

  test('并发控制 isolate 独立接收启动错误，运行状态与错误原因互不覆盖', () async {
    final first = IsolateNetCoreControlExecutor();
    final second = IsolateNetCoreControlExecutor();
    final generation = await first.readHostGeneration();
    try {
      final started = await first.start('{}', forceRestart: true);
      expect(started.port, greaterThan(0));
      expect(started.failure, isNull);
      final cases = [
        (
          '{"bind_port":"private-value"}',
          NetCoreStartFailureKind.invalidConfig,
        ),
        (
          '{"fingerprint_preset":"missing"}',
          NetCoreStartFailureKind.unknownPreset,
        ),
        (
          '{"webview_mitm":true,"ca_cert_pem":"bad","ca_key_pem":"bad"}',
          NetCoreStartFailureKind.invalidCa,
        ),
        (
          jsonEncode({'_host_generation': generation ^ (1 << 32)}),
          NetCoreStartFailureKind.staleHost,
        ),
      ];
      final results = await Future.wait([
        for (final (i, entry) in cases.indexed)
          (i.isEven ? first : second).start(entry.$1, forceRestart: i < 2),
      ]);
      for (final (i, result) in results.indexed) {
        expect(result.port, isNegative);
        expect(result.failure?.code, result.port);
        expect(result.failure?.kind, cases[i].$2);
        expect(result.failure?.retryable, isFalse);
        expect(result.status?.port, started.port);
        expect(result.status?.hostGeneration, generation);
      }
      expect((await first.start('{}', forceRestart: false)).failure, isNull);
    } finally {
      await first.shutdown(expectedHostGeneration: generation);
      await Future.wait([first.dispose(), second.dispose()]);
    }
  }, skip: (env['FLUXDO_TEST_CORE'] ?? '').isEmpty);

  test('条件关停保留代际高位，无效和过期代际均不影响运行中的核心', () async {
    final executor = IsolateNetCoreControlExecutor();
    final generation = await executor.readHostGeneration();
    try {
      final started = await executor.start(
        jsonEncode({
          'bind_addr': '127.0.0.1',
          'bind_port': 0,
          '_host_generation': generation,
        }),
        forceRestart: true,
      );
      expect(started.port, greaterThan(0));
      await expectLater(
        executor.shutdown(expectedHostGeneration: 0),
        throwsStateError,
      );
      expect(
        await executor.shutdown(expectedHostGeneration: generation ^ (1 << 32)),
        NetCoreShutdownResult.staleGeneration,
      );
      expect((await executor.readStatus()).port, started.port);
      expect(await executor.readHostGeneration(), generation);
      expect(
        await executor.shutdown(expectedHostGeneration: generation),
        NetCoreShutdownResult.stopped,
      );
      expect((await executor.readStatus()).running, isFalse);
    } finally {
      await executor.dispose();
    }
  }, skip: (env['FLUXDO_TEST_CORE'] ?? '').isEmpty);
}
