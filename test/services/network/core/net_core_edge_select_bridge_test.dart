import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/native/generated/frb/api.dart' as api;
import 'package:fluxdo/services/network/core/net_core_bindings.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';
import 'package:fluxdo/services/network/edge_select/edge_select_models.dart';

void main() {
  test('优选状态保留 IPv6、时间、计数和未识别的持久化字段', () {
    const selectedAt = '2026-12-23T04:05:06.123Z';
    const lastRaceAt = '2026-12-23T04:05:04Z';
    const state = {
      'probeHost': 'edge.test',
      'extra': {
        'v': [true, 1, null],
      },
    };
    final status = EdgeSelectStatus.fromNative(
      api.EdgeSelectStatus(
        enabled: true,
        phase: 'ready',
        winner: const api.EdgeSelectWinner(
          ip: '2001:db8::1',
          family: 'v6',
          rttMs: 81,
          selectedAt: selectedAt,
        ),
        tested: 16,
        passed: 3,
        lastRaceAt: lastRaceAt,
        stateJson: jsonEncode(state),
      ),
    );
    expect(status.winner!.ip, '2001:db8::1');
    expect(status.winner!.family, 'v6');
    expect(status.winner!.rttMs, 81);
    expect(status.enabled, isTrue);
    expect(status.phase, EdgeSelectPhase.ready);
    expect(
      status.winner!.selectedAt?.toUtc(),
      DateTime.utc(2026, 12, 23, 4, 5, 6, 123),
    );
    expect(status.lastRaceAt?.toUtc(), DateTime.utc(2026, 12, 23, 4, 5, 4));
    expect(status.tested, 16);
    expect(status.passed, 3);
    expect(status.state, state);
  });

  test('未知阶段不丢失错误信息，空快照不构造赢家和持久化状态', () {
    final status = EdgeSelectStatus.fromNative(
      const api.EdgeSelectStatus(
        enabled: true,
        phase: 'future',
        tested: 0,
        passed: 0,
        lastError: 'timeout',
      ),
    );
    expect(status.phase, EdgeSelectPhase.unknown);
    expect(status.lastError, 'timeout');
    expect(status.winner, isNull);
    expect(status.lastRaceAt, isNull);
    expect(status.state, isNull);
  });

  final env = Platform.environment;
  test('优选可作为首个查询，配置仍走 C，关停与停用的缓存语义不同', () async {
    final executor = IsolateNetCoreControlExecutor();
    Future<EdgeSelectStatus> read() async {
      final status = (await executor.readEdgeSelectStatus())!;
      expect(status.phase, EdgeSelectPhase.idle);
      return status;
    }

    try {
      expect((await read()).state, isNull);
      final generation = await executor.readHostGeneration();
      final started = await executor.start(
        jsonEncode({
          'bind_addr': '127.0.0.1',
          'bind_port': 0,
          'server_ip': '127.0.0.1',
          'enable_doh': false,
          '_host_generation': generation,
        }),
        forceRestart: true,
      );
      try {
        expect(started.port, greaterThan(0));
        final bindings = NetCoreBindings.instance;
        expect(bindings.initialize(), isTrue);
        expect(
          bindings.setEdgeSelect(
            jsonEncode({
              'enabled': true,
              'hosts': ['edge.test'],
              'probeHost': 'edge.test',
            }),
          ),
          0,
        );
        final enabled = await read();
        expect(enabled.enabled, isTrue);
        expect(enabled.state, containsPair('probeHost', 'edge.test'));
        expect(bindings.edgeSelectReselect('manual'), -1);
        expect(bindings.setEdgeSelect('{"enabled":false}'), 0);
        final disabled = await read();
        expect(disabled.enabled, isFalse);
        expect(disabled.state, isEmpty);
        expect((await executor.readStatus()).port, started.port);
      } finally {
        await executor.shutdown(expectedHostGeneration: generation);
      }
      expect((await read()).state, isNull);
    } finally {
      await executor.dispose();
    }
  }, skip: (env['FLUXDO_TEST_CORE'] ?? '').isEmpty);
}
