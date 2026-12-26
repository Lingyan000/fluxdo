import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/native/generated/frb/api.dart' as api;
import 'package:fluxdo/services/network/core/net_core_service.dart';

void main() {
  const stats = api.DnsCacheStats(
    resolverCount: 1,
    hostCount: 2,
    ipCount: 1,
    echCount: 1,
    echNegativeCount: 1,
    ipRttCount: 1,
    preferredIpCount: 1,
  );
  const records = [
    api.DnsCacheRecord(
      host: 'a.test',
      kind: 'ip',
      values: ['192.0.2.8', '2001:db8::8'],
      ttlMs: 12345,
    ),
    api.DnsCacheRecord(
      host: 'a.test',
      kind: 'ech',
      values: ['AQID'],
      ttlMs: 1 << 33,
    ),
    api.DnsCacheRecord(
      host: 'a.test',
      kind: 'preferred_ip',
      values: ['192.0.2.8'],
      ttlMs: 3000,
    ),
    api.DnsCacheRecord(
      host: 'b.test',
      kind: 'ech_negative',
      values: [],
      ttlMs: 0,
    ),
  ];

  test('结构化缓存沿用设置页计数，保留多地址、ECH、负缓存和毫秒有效期', () {
    final cache = NetCoreDnsCache.fromNative(
      const api.DnsCacheSnapshot(stats: stats, records: records),
    );
    expect(cache.entryCount, 5);
    expect(cache.records, hasLength(records.length));
    for (final (i, actual) in cache.records.indexed) {
      final expected = records[i];
      expect(actual.host, expected.host);
      expect(actual.kind, expected.kind);
      expect(actual.values, expected.values);
      expect(actual.ttl.inMilliseconds, expected.ttlMs);
    }
  });

  test('仅统计时保留条目数，不向主 isolate 发送明细', () {
    final cache = NetCoreDnsCache.fromNative(
      const api.DnsCacheSnapshot(stats: stats, records: []),
    );
    expect(cache.entryCount, 5);
    expect(cache.records, isEmpty);
  });

  final env = Platform.environment;
  test('启动前先查询 DNS，随后状态与明细复用同一桥接', () async {
    final executor = IsolateNetCoreControlExecutor();
    try {
      final summary = await executor.readDnsCache(includeRecords: false);
      expect(summary.records, isEmpty);
      final generation = await executor.readHostGeneration();
      final started = await executor.start(
        jsonEncode({
          'bind_addr': '127.0.0.1',
          'bind_port': 0,
          'enable_doh': true,
          'doh_server': 'https://127.0.0.1/dns-query',
          '_host_generation': generation,
        }),
        forceRestart: true,
      );
      try {
        expect(started.port, greaterThan(0));
        expect(started.status?.doh, isTrue);
        final full = await executor.readDnsCache(includeRecords: true);
        final current = await executor.readDnsCache(includeRecords: false);
        expect(current.entryCount, full.entryCount);
        expect(current.records, isEmpty);
        expect((await executor.readStatus()).port, started.port);
      } finally {
        await executor.shutdown(expectedHostGeneration: generation);
      }
    } finally {
      await executor.dispose();
    }
  }, skip: (env['FLUXDO_TEST_CORE'] ?? '').isEmpty);
}
