import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'benchmark_samples.dart';
import 'check_exports.dart' as exports;
import 'run_probe.dart' show buildDesktopCore;

/// 回环服务端、客户端和独立开销基准共用一次编译的 AOT 快照。
Future<void> main(List<String> args) async {
  if (args case ['--compare', final before, final after]) {
    try {
      Map<String, dynamic> read(String path) =>
          jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
      final rows = comparisonRows(read(before), read(after));
      for (final entry in rows.entries) {
        final (a, b) = entry.value;
        final delta = a == 0
            ? '—'
            : '${((b - a) * 100 / a).toStringAsFixed(2)}%';
        stdout.writeln(
          '${entry.key}  ${a.toStringAsFixed(3)} → ${b.toStringAsFixed(3)}  $delta',
        );
      }
    } catch (error) {
      stderr.writeln('无法对比基准报告 $error');
      exitCode = 64;
    }
    return;
  }
  final options = parseBenchmarkArgs(args);
  if (options == null) {
    stderr.writeln(
      '用法：mise r bridge:bench [本机 Release 动态库路径] [--rounds=20] [--upload-chunk-kib=64]',
    );
    stderr.writeln('对比：mise r bridge:bench -- --compare <基线.json> <新结果.json>');
    exitCode = args.length == 1 && args.single == '--help' ? 0 : 64;
    return;
  }
  final supplied = options.library == null
      ? null
      : File(options.library!).absolute.path;
  Directory.current = File.fromUri(Platform.script).parent.parent.parent;
  final path = supplied ?? await buildDesktopCore(release: true);
  if (path == null) return;
  final library = File(path).absolute;
  final arch = switch (Abi.current()) {
    Abi.linuxX64 || Abi.macosX64 || Abi.windowsX64 => 'x86_64',
    Abi.linuxArm64 || Abi.macosArm64 || Abi.windowsArm64 => 'arm64',
    _ => throw UnsupportedError('不支持的桌面架构 ${Abi.current()}'),
  };
  await exports.main([Platform.operatingSystem, arch, library.path]);
  if (exitCode != 0) return;

  final output = Directory('build/bridge_bench')..createSync(recursive: true);
  final temp = output.createTempSync('aot-');
  final snapshot = File('${temp.path}/benchmark.aot').absolute;
  try {
    final compiler = await Process.start(Platform.resolvedExecutable, [
      'compile',
      'aot-snapshot',
      '-DFLUXDO_BENCH_UPLOAD_BYTES=${options.uploadBytes}',
      'tool/bridge/benchmark_worker.dart',
      '-o',
      snapshot.path,
    ], mode: ProcessStartMode.inheritStdio);
    exitCode = await compiler.exitCode;
    if (exitCode != 0) return;
    final report = await _run(library, snapshot, options.rounds);
    final file = File(
      '${output.path}/${Platform.operatingSystem}-${arch}-${DateTime.now().microsecondsSinceEpoch}.json',
    );
    file.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(report)}\n',
    );
    _printResults(report);
    stdout.writeln('基准报告 ${file.path}');
  } finally {
    if (snapshot.existsSync()) snapshot.deleteSync();
    temp.deleteSync();
  }
}

Future<Map<String, dynamic>> _run(
  File library,
  File snapshot,
  int rounds,
) async {
  final bin = File(Platform.resolvedExecutable).parent;
  final runtime =
      '${bin.path}/dartaotruntime${Platform.isWindows ? '.exe' : ''}';
  Future<Map<String, dynamic>> run(List<String> args) async {
    final child = await Process.start(
      runtime,
      [snapshot.path, ...args, rounds.toString()],
      environment: {
        'FLUTTER_TEST': 'true',
        'FLUXDO_TEST_CORE': library.path,
        'RUST_LOG': '',
      },
    );
    final output = child.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .where((line) => line.startsWith(reportPrefix))
        .toList();
    final errors = child.stderr.forEach(stderr.add);
    final code = await child.exitCode;
    await errors;
    if (code != 0) throw StateError('基准进程失败，退出码 $code');
    final line = (await output).single;
    return jsonDecode(line.substring(reportPrefix.length))
        as Map<String, dynamic>;
  }

  final report = await run(['--serve', snapshot.path]);
  report['bridgeCosts'] = await run(['--costs']);
  return report;
}

void _printResults(Map<String, dynamic> report) {
  String fmt(num n) => n.toStringAsFixed(3);
  for (final entry in (report['calls'] as Map).entries) {
    final stats = entry.value;
    stdout.writeln(
      '${entry.key}  P50 ${fmt(stats['p50'])}  P95 ${fmt(stats['p95'])} µs/次',
    );
    for (final mode in TemplateRead.values) {
      if (stats[mode.name] case final Map sample) {
        stdout.writeln(
          '  ${mode.label}  P50 ${fmt(sample['p50'])}'
          '  P95 ${fmt(sample['p95'])} µs/次',
        );
      }
    }
  }
  for (final entry in (report['transfers'] as Map).entries) {
    final stats = entry.value;
    stdout.writeln(
      '${entry.key}  ${fmt(stats['medianRequestsPerSecond'])} 请求/秒'
      '  ${fmt(stats['medianMiBPerSecond'])} MiB/s'
      '  P95 ${fmt(stats['requestLatencyMs']['p95'])} ms',
    );
    if (stats['response'] case final Map response) {
      final first = response['firstDataMs'];
      stdout.writeln(
        '  首块 P50 ${fmt(first['p50'])} ms  P95 ${fmt(first['p95'])} ms'
        '  ${fmt(response['eventsPerRequest'])} 次数据投递/请求'
        '  ${fmt(response['bytesPerEvent'] / 1024)} KiB/次',
      );
    }
  }
  final writeMs = report['uploadWriteMs'];
  stdout.writeln(
    '每轮同步上传写入  P50 ${fmt(writeMs['p50'])} ms  P95 ${fmt(writeMs['p95'])} ms',
  );
  final waits = report['uploadBackoff'];
  stdout.writeln(
    '上传分块 ${waits['chunkBytes'] ~/ 1024} KiB  写满 ${waits['retries']} 次  立即恢复 ${waits['immediate']} 次'
    '  可写通知 ${waits['notifications']} 次  等待 ${fmt(waits['elapsedMs'])} ms'
    '  占上传耗时 ${fmt(waits['shareOfUploadTime'] * 100)}%',
  );
  final rss = report['rssBytes'];
  stdout.writeln(
    '客户端常驻内存  预热 ${fmt(rss['warm'] / mib)}'
    '  峰值 ${fmt(rss['peak'] / mib)}  关停后 ${fmt(rss['afterShutdown'] / mib)} MiB',
  );
  final costs = report['bridgeCosts'];
  final logs = costs['logs'];
  final overflow = logs['overflow'];
  stdout.writeln(
    '每条日志 P50  生产增量 ${fmt(logs['incrementUs']['p50'])} µs'
    '  取批及 UTF-8 解码 ${fmt(logs['takeUs']['p50'])} µs'
    '  JSON 解码 ${fmt(logs['decodeUs']['p50'])} µs',
  );
  stdout.writeln(
    '常规 ${logs['recordsPerRound'] * report['rounds']} 条，通知 ${logs['notifications']} 次'
    '  突发 ${overflow['emitted']} 条，接收 ${overflow['received']} 条，丢弃 ${overflow['dropped']} 条',
  );
  final preparation = costs['logPreparation'];
  stdout.writeln(
    '每条日志脱敏及 JSONL 编码 P50  短日志 ${fmt(preparation['shortUs']['p50'])} µs'
    '  结构化日志 ${fmt(preparation['structuredUs']['p50'])} µs',
  );
  final copy = costs['copy'];
  stdout.writeln(
    '纯内存复制 ${copy['bytes'] ~/ mib} MiB P50'
    '  写入原生内存 ${fmt(copy['toNativeMs']['p50'])} ms'
    '  读出原生内存 ${fmt(copy['fromNativeMs']['p50'])} ms',
  );
}
