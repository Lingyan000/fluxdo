import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/log/log_policy.dart';
import 'package:fluxdo/services/network/core/net_core_diagnostics.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';

import 'network_diagnostics_fixture.dart';

void main() {
  test('新快照反映采样变化，已导出的诊断保持不变', () {
    final before = NetCoreDiagnosticSnapshot.fromNative(activeDiagnostics());
    final after = NetCoreDiagnosticSnapshot.fromNative(
      activeDiagnostics(sampled: true),
    );
    expect(
      before.toLogFields(appProxyEnabled: false)['h3CalibrationState'],
      'notReady',
    );
    final fields = after.toLogFields(appProxyEnabled: false);
    expect(fields['coreStatusRead'], 'live');
    expect(fields['h3CalibrationState'], 'sampled');
    expect(fields['proxySource'], 'direct');
    expect(fields['effectiveProxyEnabled'], false);
    expect(fields['templateMode'], 'auto');
  });

  for (final (scenario, snapshot, expected) in [
    (
      '未加载',
      const NetCoreDiagnosticSnapshot.unavailable(),
      'status_unavailable',
    ),
    ('读取失败', const NetCoreDiagnosticSnapshot.failed(), 'status_read_failed'),
    (
      '模板详情损坏',
      NetCoreDiagnosticSnapshot.fromNative(
        activeDiagnostics(details: '{broken'),
      ),
      'status_invalid',
    ),
    (
      'H3 详情类型错误',
      NetCoreDiagnosticSnapshot.fromNative(activeDiagnostics(h3Details: '[]')),
      'status_invalid',
    ),
  ]) {
    test('$scenario 时不伪造未就绪、直连或已停止', () {
      final fields = snapshot.toLogFields(appProxyEnabled: false);
      expect(fields['coreStatusRead'], expected);
      expect(fields['coreRunning'], isNull);
      expect(fields['templateDiagnostics'], isNull);
      expect(fields['coreRequestMetrics'], isNull);
      expect(fields['h3CalibrationState'], 'unknown');
      expect(fields['h3CalibrationReason'], 'status_unavailable');
      expect(fields['systemProxyEnabled'], isNull);
      expect(fields['effectiveProxyEnabled'], isNull);
      expect(fields['proxySource'], 'unknown');
      expect(snapshot.toLogFields(appProxyEnabled: true)['proxySource'], 'app');
    });
  }

  test('诊断保留系统代理和协议扩展，导出时移除 UA 与调试证书', () {
    final snapshot = NetCoreDiagnosticSnapshot.fromNative(
      activeDiagnostics(
        systemProxy: true,
        sampled: true,
        details: '{"user_agent":"sensitive-ua","future":[1,2]}',
        h3Details: '{"probe_ca_pem":{"123":"secret-cert"},"activity":{"123":{"future_event":5}}}',
      ),
    );
    final fields = snapshot.toLogFields(appProxyEnabled: false);
    expect(fields['proxySource'], 'system');
    expect(fields['effectiveProxyEnabled'], true);
    expect(fields['h3CalibrationReason'], 'sampled_quic_h3_profile');
    final exported = LogPolicy.export(
      '',
      headers: [
        {'_header': 'device_info', ...fields},
      ],
    );
    expect(exported, isNot(contains('sensitive-ua')));
    expect(exported, isNot(contains('secret-cert')));
    final header = jsonDecode(exported.split('\n').first) as Map;
    expect(header['coreRequestMetrics'], {
      'inFlight': 3,
      'cancelled': 1 << 34,
      'queuedUploadBytes': 128,
      'peakQueuedUploadBytes': 8192,
      'uploadWouldBlock': 7,
      'pendingResponseBytes': 1025,
      'peakPendingResponseBytes': 65536,
      'pendingResponseBudgetBytes': 4096,
      'responseBudgetWaiters': 1,
      'responseBudgetWaits': 19,
      'responseBudgetWaitMicros': 1 << 38,
    });
    final template = header['templateDiagnostics'] as Map;
    expect(template['future'], [1, 2]);
    expect(template['h3']['activity']['123']['future_event'], 5);
    expect(template['h3'], isNot(contains('probe_ca_pem')));
    expect(template, isNot(contains('user_agent')));
  });

  final env = Platform.environment;
  test('诊断可以率先初始化桥接，启停和重建控制 isolate 期间与完整状态一致', () async {
    final executor = IsolateNetCoreControlExecutor();
    Future<void> check({required bool running}) async {
      final diagnostic = await executor.readDiagnostics();
      final full = await executor.readStatus();
      expect(diagnostic.readStatus, 'live');
      final fields = diagnostic.toLogFields(appProxyEnabled: false);
      expect(fields['coreRunning'], running);
      expect(full.running, running);
      if (running) {
        final metrics = fields['coreRequestMetrics'] as Map;
        expect(metrics.values, everyElement(0));
        expect(full.requestMetrics?.inFlight, 0);
        expect(full.requestMetrics?.cancelled, 0);
        expect(fields['systemProxyEnabled'], full.systemProxy);
        expect(fields['templateMode'], full.templateMode);
        expect(fields['templateSource'], full.templateSource);
        expect(fields['templatePreset'], full.templatePreset);
        final template = fields['templateDiagnostics'] as Map;
        expect(template.containsKey('user_agent'), isFalse);
        expect((template['h3'] as Map).containsKey('probe_ca_pem'), isFalse);
        expect(template['cache_revision'], isNotEmpty);
        expect(fields['h3CalibrationState'], 'notReady');
      } else {
        expect(fields['coreRequestMetrics'], isNull);
        expect(full.requestMetrics, isNull);
        expect(fields['templateDiagnostics'], isNull);
        expect(fields['proxySource'], 'unknown');
        expect(fields['h3CalibrationState'], 'unknown');
      }
    }

    try {
      await check(running: false);
      final generation = await executor.readHostGeneration();
      final started = await executor.start(
        jsonEncode({
          'bind_addr': '127.0.0.1',
          'bind_port': 0,
          'enable_doh': false,
          '_host_generation': generation,
        }),
        forceRestart: true,
      );
      try {
        expect(started.port, greaterThan(0));
        await executor.readDnsCache(includeRecords: false);
        await executor.readEdgeSelectStatus();
        await check(running: true);
      } finally {
        await executor.shutdown(expectedHostGeneration: generation);
      }
      await check(running: false);
      await executor.dispose();
      await check(running: false);
    } finally {
      await executor.dispose();
    }
  }, skip: (env['FLUXDO_TEST_CORE'] ?? '').isEmpty);
}
