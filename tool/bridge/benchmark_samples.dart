import 'dart:typed_data';

const defaultRounds = 20;
const chunkBytes = 64 * 1024;
const mib = 1024 * 1024;
const largeBytes = 32 * mib;
const cancellationCount = 12;
const logBurst = 256;
const logOverflowBurst = 1024;
const reportPrefix = 'FLUXDO_BENCH ';

enum TemplateRead {
  withFixedFields('含固定字段读取'),
  withTemplateFields('含模板详情展开');

  const TemplateRead(this.label);
  final String label;
}

({String? library, int rounds, int uploadBytes})? parseBenchmarkArgs(
  List<String> args,
) {
  String? library;
  int? rounds;
  int? uploadBytes;
  for (final arg in args) {
    if (arg.startsWith('--rounds=') && rounds == null) {
      rounds = int.tryParse(arg.substring('--rounds='.length));
      if (rounds == null || rounds < 1) return null;
    } else if (arg.startsWith('--upload-chunk-kib=') && uploadBytes == null) {
      final kib = int.tryParse(
        arg.substring('--upload-chunk-kib='.length),
        radix: 10,
      );
      if (kib == null || kib < 1 || kib > chunkBytes ~/ 1024) return null;
      uploadBytes = kib * 1024;
    } else if (library == null && !arg.startsWith('-') && arg.isNotEmpty) {
      library = arg;
    } else {
      return null;
    }
  }
  return (
    library: library,
    rounds: rounds ?? defaultRounds,
    uploadBytes: uploadBytes ?? chunkBytes,
  );
}

enum Transfer {
  serial(240, 1, chunkBytes),
  parallel(240, 12, chunkBytes),
  image(48, 6, 512 * 1024),
  download(1, 1, largeBytes),
  upload(1, 1, largeBytes);

  const Transfer(this.requests, this.concurrency, this.bytes);
  final int requests;
  final int concurrency;
  final int bytes;
}

/// 两端按相同周期生成和检查字节，不为大文件分配完整缓冲。
Uint8List payloadChunk() {
  final bytes = Uint8List(chunkBytes);
  for (var i = 0; i < bytes.length; i++) {
    bytes[i] = i & 255;
  }
  return bytes;
}

/// 计时包含总长度和每块首尾字节校验。逐字节校验由冒烟测试负责。
bool validChunk(List<int> bytes, int offset) =>
    bytes.isEmpty ||
    (bytes.first == (offset & 255) &&
        bytes.last == ((offset + bytes.length - 1) & 255));

/// 采用最近秩，P95 对应排序后第 ceil(0.95 * n) 个样本。
double percentile(List<double> samples, int percent) {
  if (samples.isEmpty) throw ArgumentError('统计样本不能为空');
  RangeError.checkValueInInterval(percent, 1, 100, 'percent');
  final sorted = samples.toList()..sort();
  return sorted[(sorted.length * percent - 1) ~/ 100];
}

Map<String, num> distribution(List<double> samples) => {
  'count': samples.length,
  'p50': percentile(samples, 50),
  'p95': percentile(samples, 95),
};

typedef LogSample = ({
  double enabledUs,
  double takeUs,
  double decodeUs,
  int received,
  int dropped,
  int notifications,
});

/// 以同轮两组调用的差值估算日志生产增量。允许测量噪声导致负差值。
Map<String, Object> summarizeLogs(
  List<double> filteredUs,
  List<LogSample> samples,
  LogSample overflow,
) {
  bool invalid(double value) => !value.isFinite || value < 0;
  bool inconsistent(LogSample sample, int count) =>
      sample.received < 1 ||
      sample.dropped < 0 ||
      sample.received + sample.dropped != count ||
      sample.notifications < 1 ||
      sample.notifications > sample.received ||
      invalid(sample.enabledUs) ||
      invalid(sample.takeUs) ||
      invalid(sample.decodeUs);
  if (samples.isEmpty ||
      samples.length != filteredUs.length ||
      filteredUs.any(invalid) ||
      samples.any((s) => inconsistent(s, logBurst) || s.dropped != 0) ||
      inconsistent(overflow, logOverflowBurst)) {
    throw ArgumentError('日志基准的样本、通知或丢弃计数异常');
  }
  return {
    'recordsPerRound': logBurst,
    'notifications': samples.fold<int>(0, (n, s) => n + s.notifications),
    'filteredUs': distribution(filteredUs),
    'enabledUs': distribution([for (final s in samples) s.enabledUs]),
    'incrementUs': distribution([
      for (var i = 0; i < samples.length; i++)
        samples[i].enabledUs - filteredUs[i],
    ]),
    'takeUs': distribution([for (final s in samples) s.takeUs]),
    'decodeUs': distribution([for (final s in samples) s.decodeUs]),
    'overflow': {
      'emitted': logOverflowBurst,
      'received': overflow.received,
      'dropped': overflow.dropped,
      'notifications': overflow.notifications,
    },
  };
}

typedef DownloadSample = ({int events, double firstDataMs});

/// 按总字节数和数据事件总数计算平均块大小，避免把每个请求的均值再平均。
Map<String, Object> summarizeDownload(
  Transfer scenario,
  int rounds,
  List<DownloadSample> samples,
) {
  if (scenario == Transfer.upload ||
      rounds < 1 ||
      samples.length != rounds * scenario.requests ||
      samples.any(
        (s) => s.events <= 0 || !s.firstDataMs.isFinite || s.firstDataMs < 0,
      )) {
    throw ArgumentError('下载事件样本数量或用时异常');
  }
  final total = samples.fold<int>(0, (sum, s) => sum + s.events);
  return {
    'dataEvents': total,
    'eventsPerRequest': total / samples.length,
    'bytesPerEvent': scenario.bytes * samples.length / total,
    'firstDataMs': distribution([for (final s in samples) s.firstDataMs]),
  };
}

/// 整轮吞吐使用墙钟时间。并发请求的各自耗时存在重叠，不能相加作分母。
Map<String, Object> summarizeTransfer(
  Transfer scenario,
  List<double> elapsedMs,
  List<double> latenciesMs,
) {
  if (elapsedMs.isEmpty ||
      latenciesMs.length != elapsedMs.length * scenario.requests ||
      elapsedMs.any((ms) => !ms.isFinite || ms <= 0) ||
      latenciesMs.any((ms) => !ms.isFinite || ms < 0)) {
    throw ArgumentError('传输样本数量或用时异常');
  }
  final rate = percentile([
    for (final ms in elapsedMs) scenario.requests * 1000 / ms,
  ], 50);
  return {
    'concurrency': scenario.concurrency,
    'requestsPerRound': scenario.requests,
    'bytesPerRequest': scenario.bytes,
    'elapsedMsByRound': elapsedMs,
    'medianRequestsPerSecond': rate,
    'medianMiBPerSecond': rate * scenario.bytes / mib,
    'requestLatencyMs': distribution(latenciesMs),
  };
}

/// 比较相同测试条件下两次报告的实测值。不同核心产物可以比较，样本口径必须一致。
Map<String, (num, num)> comparisonRows(
  Map<String, dynamic> before,
  Map<String, dynamic> after,
) {
  final rows = <String, (num, num)>{};
  void check(Map a, Map b, String key) {
    if (a[key] == null || a[key] != b[key]) {
      throw FormatException('两份报告的 $key 缺失或不同');
    }
  }

  for (final key in [
    'schemaVersion',
    'abi',
    'dart',
    'logicalProcessors',
    'rounds',
    'cancelPerRound',
  ]) {
    check(before, after, key);
  }
  for (final group in ['calls', 'transfers']) {
    final old = before[group] as Map;
    final current = after[group] as Map;
    if (old.isEmpty ||
        old.length != current.length ||
        !old.keys.every(current.containsKey)) {
      throw FormatException('两份报告的 $group 场景不一致');
    }
    for (final name in old.keys) {
      final a = old[name] as Map;
      final b = current[name] as Map;
      if (group == 'calls') {
        check(a, b, 'callsPerBatch');
        check(a, b, 'unit');
        check(a, b, 'count');
        rows['$name P50 µs'] = (a['p50'], b['p50']);
        for (final mode in TemplateRead.values) {
          if ((a[mode.name], b[mode.name]) case (final Map x, final Map y)) {
            check(x, y, 'callsPerBatch');
            check(x, y, 'unit');
            check(x, y, 'count');
            for (final key in ['p50', 'p95']) {
              rows['$name ${mode.label} ${key.toUpperCase()} µs'] = (
                x[key],
                y[key],
              );
            }
          }
        }
      } else {
        check(a, b, 'bytesPerRequest');
        check(a, b, 'requestsPerRound');
        check(a, b, 'concurrency');
        rows['$name MiB/s'] = (
          a['medianMiBPerSecond'],
          b['medianMiBPerSecond'],
        );
        rows['$name P95 ms'] = (
          a['requestLatencyMs']['p95'],
          b['requestLatencyMs']['p95'],
        );
        if ((a['response'], b['response']) case (final Map x, final Map y)) {
          check(x['firstDataMs'], y['firstDataMs'], 'count');
          rows['$name 数据事件/请求'] = (
            x['eventsPerRequest'],
            y['eventsPerRequest'],
          );
          rows['$name KiB/事件'] = (
            x['bytesPerEvent'] / 1024,
            y['bytesPerEvent'] / 1024,
          );
          for (final key in ['p50', 'p95']) {
            rows['$name 首块 ${key.toUpperCase()} ms'] = (
              x['firstDataMs'][key],
              y['firstDataMs'][key],
            );
          }
        }
      }
    }
  }
  if (before['uploadWriteMs'] case final Map previous) {
    if (after['uploadWriteMs'] case final Map current) {
      check(previous, current, 'count');
      rows['同步上传写入 P50 ms'] = (previous['p50'], current['p50']);
      rows['同步上传写入 P95 ms'] = (previous['p95'], current['p95']);
    }
  }
  if ((before['bridgeCosts'], after['bridgeCosts']) case (
    final Map old,
    final Map current,
  )) {
    void compare(Map a, Map b, String key, String label) {
      check(a[key], b[key], 'count');
      for (final p in ['p50', 'p95']) {
        rows['$label ${p.toUpperCase()}'] = (a[key][p], b[key][p]);
      }
    }

    final a = old['logs'] as Map, b = current['logs'] as Map;
    check(a, b, 'recordsPerRound');
    check(a['overflow'], b['overflow'], 'emitted');
    compare(a, b, 'incrementUs', '日志生产增量 µs/条');
    compare(a, b, 'takeUs', '取批及 UTF-8 解码 µs/条');
    compare(a, b, 'decodeUs', '日志 JSON 解码 µs/条');
    rows['日志通知次数'] = (a['notifications'], b['notifications']);
    rows['突发丢弃条数'] = (a['overflow']['dropped'], b['overflow']['dropped']);
    if ((old['logPreparation'], current['logPreparation']) case (
      final Map p,
      final Map q,
    )) {
      check(p, q, 'recordsPerRound');
      compare(p, q, 'shortUs', '短日志脱敏及编码 µs/条');
      compare(p, q, 'structuredUs', '结构化日志脱敏及编码 µs/条');
    }
    final x = old['copy'] as Map, y = current['copy'] as Map;
    check(x, y, 'bytes');
    check(x, y, 'chunkBytes');
    compare(x, y, 'toNativeMs', '写入原生内存 ms');
    compare(x, y, 'fromNativeMs', '读出原生内存 ms');
  }
  final oldUpload = before['uploadBackoff'] as Map;
  final newUpload = after['uploadBackoff'] as Map;
  // 没有记录分块大小的报告固定使用 64 KiB。
  if ((oldUpload['chunkBytes'] ?? chunkBytes) !=
      (newUpload['chunkBytes'] ?? chunkBytes)) {
    throw const FormatException('两份报告的上传分块大小不同');
  }
  rows['上传累计等待 ms'] = (oldUpload['elapsedMs'], newUpload['elapsedMs']);
  if ((oldUpload['notifications'], newUpload['notifications']) case (
    final num a,
    final num b,
  )) {
    rows['上传可写通知次数'] = (a, b);
  }
  rows['峰值 RSS MiB'] = (
    before['rssBytes']['peak'] / mib,
    after['rssBytes']['peak'] / mib,
  );
  return rows;
}
