import 'package:flutter_test/flutter_test.dart';

import '../../tool/bridge/benchmark_samples.dart';

void main() {
  LogSample logSample({
    double enabledUs = 2,
    int dropped = 0,
    int notifications = 8,
  }) => (
    enabledUs: enabledUs,
    takeUs: 0.5,
    decodeUs: 0.25,
    received: logBurst,
    dropped: dropped,
    notifications: notifications,
  );
  final overflow = logSample(dropped: logOverflowBurst - logBurst);

  test('日志生产开销按轮相减，保留负样本，溢出场景单独计数', () {
    final result = summarizeLogs(
      [3, 1, 10],
      [logSample(), logSample(enabledUs: 5), logSample(enabledUs: 11)],
      overflow,
    );
    expect(result['incrementUs'], distribution([-1, 4, 1]));
    expect(result['notifications'], 24);
    expect(result['takeUs'], distribution([0.5, 0.5, 0.5]));
    expect(result['overflow'], {
      'emitted': logOverflowBurst,
      'received': logBurst,
      'dropped': logOverflowBurst - logBurst,
      'notifications': 8,
    });
    expect(() => summarizeLogs([], [], overflow), throwsArgumentError);
    expect(
      () => summarizeLogs([1], [logSample()], logSample()),
      throwsArgumentError,
    );
    for (final bad in [
      logSample(enabledUs: double.nan),
      logSample(notifications: 0),
      logSample(notifications: logBurst + 1),
      logSample(dropped: 1),
    ]) {
      expect(() => summarizeLogs([1], [bad], overflow), throwsArgumentError);
    }
  });

  test('默认用工作区 Release 库，指定路径与轮数互不干扰', () {
    expect(parseBenchmarkArgs([]), (
      library: null,
      rounds: defaultRounds,
      uploadBytes: chunkBytes,
    ));
    const path = 'build with spaces/fluxdo_core.dll';
    for (final args in [
      ['--rounds=100', path],
      [path, '--rounds=100'],
    ]) {
      expect(parseBenchmarkArgs(args), (
        library: path,
        rounds: 100,
        uploadBytes: chunkBytes,
      ));
      expect(parseBenchmarkArgs([...args, '--upload-chunk-kib=3']), (
        library: path,
        rounds: 100,
        uploadBytes: 3072,
      ));
    }
    for (final invalid in [
      ['--rounds=0'],
      ['--rounds=-1'],
      ['--rounds=abc'],
      ['--rounds=2', '--rounds=3'],
      ['--upload-chunk-kib=0'],
      ['--upload-chunk-kib=65'],
      ['--upload-chunk-kib=4.5'],
      ['--upload-chunk-kib=4', '--upload-chunk-kib=4'],
      ['a', 'b'],
      ['--debug'],
    ]) {
      expect(parseBenchmarkArgs(invalid), isNull);
    }
  });

  test('最近秩分位数保留原采样顺序，20 次的 P95 排除最慢一次', () {
    final samples = List.generate(20, (i) => 20.0 - i);
    expect(distribution(samples), {'count': 20, 'p50': 10, 'p95': 19});
    expect(samples.first, 20);
    expect(percentile([3], 95), 3);
    expect(() => percentile([], 50), throwsArgumentError);
    expect(() => percentile(samples, 0), throwsRangeError);
  });

  test('并发吞吐按每轮实际经过时间计算，延迟按所有完成请求计算', () {
    const scenario = Transfer.parallel;
    final requests = List<double>.filled(scenario.requests * 3, 50);
    final stats = summarizeTransfer(scenario, [1250, 1000, 2000], requests);
    expect(stats['medianRequestsPerSecond'], 192);
    expect(stats['medianMiBPerSecond'], 12);
    expect(stats['requestLatencyMs'], {'count': 720, 'p50': 50, 'p95': 50});
    expect(
      () => summarizeTransfer(scenario, [1250], requests),
      throwsArgumentError,
    );
    expect(
      () => summarizeTransfer(Transfer.upload, [0], [0]),
      throwsArgumentError,
    );
    expect(
      () => summarizeTransfer(Transfer.download, [1], [double.nan]),
      throwsArgumentError,
    );
  });

  test('下载按事件总数计算平均块大小，首块耗时按请求统计', () {
    const samples = [
      (events: 128, firstDataMs: 3.5),
      (events: 256, firstDataMs: 1.0),
    ];
    final stats = summarizeDownload(Transfer.download, 2, samples);
    expect(stats['dataEvents'], 384);
    expect(stats['eventsPerRequest'], 192);
    expect(stats['bytesPerEvent'], 64 * mib / 384);
    expect(stats['firstDataMs'], {'count': 2, 'p50': 1, 'p95': 3.5});
    expect(
      () => summarizeDownload(Transfer.download, 1, samples),
      throwsArgumentError,
    );
    expect(
      () => summarizeDownload(Transfer.upload, 2, samples),
      throwsArgumentError,
    );
    for (final invalid in [
      (events: 0, firstDataMs: 1.0),
      (events: 1, firstDataMs: double.nan),
      (events: 1, firstDataMs: -1.0),
    ]) {
      expect(
        () => summarizeDownload(Transfer.download, 1, [invalid]),
        throwsArgumentError,
      );
    }
  });

  test('传输内容检查接受任意拆包和跨块拼接，首尾字节错误会被拒绝', () {
    final bytes = payloadChunk();
    for (final scenario in Transfer.values) {
      expect(scenario.bytes % chunkBytes, 0);
    }
    expect(validChunk(bytes, 0), isTrue);
    expect(validChunk(bytes.sublist(129), 129), isTrue);
    expect(validChunk([254, 255, 0, 1], chunkBytes - 2), isTrue);
    expect(validChunk([255, 0], 0), isFalse);
    expect(validChunk([0, 2], 0), isFalse);
  });

  test('同口径报告可以对比，切换并发数、平台或样本规模后拒绝比较', () {
    Map<String, dynamic> report(int ms) => {
      'schemaVersion': 1,
      'abi': 'windows_x64',
      'dart': 'test',
      'logicalProcessors': 8,
      'rounds': 1,
      'cancelPerRound': cancellationCount,
      'calls': {
        'readStatus': {
          'unit': 'us/call',
          'callsPerBatch': 16,
          ...distribution([1]),
        },
        'readDiagnostics': {
          'unit': 'us/call',
          'callsPerBatch': 16,
          ...distribution([1]),
        },
      },
      'transfers': {
        'download': summarizeTransfer(
          Transfer.download,
          [ms.toDouble()],
          [ms.toDouble()],
        ),
      },
      'uploadBackoff': {'elapsedMs': 0},
      'rssBytes': {'peak': 3 * mib},
    };
    final before = report(1000);
    final after = report(500);
    final rows = comparisonRows(before, after);
    expect(rows['download MiB/s'], (32, 64));
    expect(rows['download P95 ms'], (1000, 500));
    expect(rows['峰值 RSS MiB'], (3, 3));
    Map<String, Object> expanded(double us) => {
      'unit': 'us/call',
      'callsPerBatch': 16,
      ...distribution([us]),
    };

    after['calls']['readDiagnostics']['withTemplateFields'] = expanded(2);
    expect(comparisonRows(before, after), rows);
    before['calls']['readDiagnostics']['withTemplateFields'] = expanded(5);
    final withFields = comparisonRows(before, after);
    expect(withFields['readDiagnostics 含模板详情展开 P50 µs'], (5, 2));
    expect(withFields['readDiagnostics 含模板详情展开 P95 µs'], (5, 2));
    after['calls']['readDiagnostics']['withTemplateFields']['callsPerBatch'] =
        8;
    expect(() => comparisonRows(before, after), throwsFormatException);
    before['calls']['readDiagnostics'].remove('withTemplateFields');
    after['calls']['readDiagnostics'].remove('withTemplateFields');
    final previous = before['calls']['readStatus'] as Map;
    final current = after['calls']['readStatus'] as Map;
    current['withFixedFields'] = expanded(2);
    current['withTemplateFields'] = expanded(6);
    expect(comparisonRows(before, after), rows);
    previous['withFixedFields'] = expanded(4);
    previous['withTemplateFields'] = expanded(7);
    final status = comparisonRows(before, after);
    expect(status['readStatus 含固定字段读取 P50 µs'], (4, 2));
    expect(status['readStatus 含模板详情展开 P95 µs'], (7, 6));
    current['withFixedFields']['unit'] = 'ms/call';
    expect(() => comparisonRows(before, after), throwsFormatException);
    for (final mode in TemplateRead.values) {
      previous.remove(mode.name);
      current.remove(mode.name);
    }
    after['uploadWriteMs'] = distribution([2]);
    expect(comparisonRows(before, after), rows);
    after['uploadBackoff']['chunkBytes'] = chunkBytes;
    expect(comparisonRows(before, after), rows);
    after['uploadBackoff']['chunkBytes'] = 4096;
    expect(() => comparisonRows(before, after), throwsFormatException);
    before['uploadBackoff']['chunkBytes'] = 4096;
    before['uploadBackoff']['notifications'] = 81;
    after['uploadBackoff']['notifications'] = 23;
    expect(comparisonRows(before, after)['上传可写通知次数'], (81, 23));
    before['uploadWriteMs'] = distribution([5]);
    expect(comparisonRows(before, after)['同步上传写入 P50 ms'], (5, 2));
    for (final (report, events, first) in [
      (before, 256, 3.0),
      (after, 128, 2.0),
    ]) {
      report['transfers']['download']['response'] = summarizeDownload(
        Transfer.download,
        1,
        [(events: events, firstDataMs: first)],
      );
    }
    final download = comparisonRows(before, after);
    expect(download['download 数据事件/请求'], (256, 128));
    expect(download['download KiB/事件'], (128, 256));
    expect(download['download 首块 P50 ms'], (3, 2));
    expect(download['download 首块 P95 ms'], (3, 2));
    Map<String, Object> costs(double us) => {
      'logs': summarizeLogs([1], [logSample(enabledUs: us)], overflow),
      'copy': {
        'bytes': largeBytes,
        'chunkBytes': chunkBytes,
        'toNativeMs': distribution([1.0]),
        'fromNativeMs': distribution([2.0]),
      },
    };
    before['bridgeCosts'] = costs(3);
    expect(comparisonRows(before, after), download);
    after['bridgeCosts'] = costs(2);
    final bridge = comparisonRows(before, after);
    expect(bridge['日志生产增量 µs/条 P50'], (2, 1));
    expect(bridge['写入原生内存 ms P95'], (1, 1));
    expect(bridge['读出原生内存 ms P50'], (2, 2));
    Map<String, Object> preparation(double us) => {
      'recordsPerRound': 32,
      'shortUs': distribution([us]),
      'structuredUs': distribution([us * 2]),
    };
    after['bridgeCosts']['logPreparation'] = preparation(3);
    expect(comparisonRows(before, after), bridge);
    before['bridgeCosts']['logPreparation'] = preparation(4);
    final preparationRows = comparisonRows(before, after);
    expect(preparationRows['短日志脱敏及编码 µs/条 P50'], (4, 3));
    expect(preparationRows['结构化日志脱敏及编码 µs/条 P95'], (8, 6));
    after['bridgeCosts']['logPreparation']['recordsPerRound'] = 64;
    expect(() => comparisonRows(before, after), throwsFormatException);
    after['bridgeCosts'] = costs(2);
    after['bridgeCosts']['copy']['chunkBytes'] = 4096;
    expect(() => comparisonRows(before, after), throwsFormatException);
    after['bridgeCosts'] = costs(2);
    after['bridgeCosts']['logs']['recordsPerRound'] = 1;
    expect(() => comparisonRows(before, after), throwsFormatException);
    after['bridgeCosts'] = costs(2);
    expect(
      () => comparisonRows(before, {...after, 'abi': 'linux_x64'}),
      throwsFormatException,
    );
    expect(
      () => comparisonRows(before, {...after, 'rounds': 10}),
      throwsFormatException,
    );
    after['transfers']['download']['concurrency'] = 8;
    expect(() => comparisonRows(before, after), throwsFormatException);
  });
}
