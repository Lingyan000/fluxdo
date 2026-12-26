import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/network_logger.dart';
import 'package:fluxdo/services/network/core/core_request_log_context.dart';
import 'package:fluxdo_plugin_runtime/fluxdo_plugin_runtime.dart';

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('log_writer_test');
  });

  tearDown(() async {
    await LogWriter.resetForTesting();
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<List<Map<String, dynamic>>> readEntries(File file) async {
    if (!file.existsSync()) return [];
    final content = await file.readAsString();
    return content
        .split('\n')
        .where((l) => l.trim().isNotEmpty)
        .map((l) => jsonDecode(l) as Map<String, dynamic>)
        .toList();
  }

  test('队列满时溢出摘要不挤掉额外记录，丢弃数在本批结清', () async {
    await LogWriter.initForTesting(tempDir);
    for (var i = 0; i < 503; i++) {
      LogWriter.instance.write({'coreRequestId': i, 'message': 'row'});
    }
    await LogWriter.instance.flushNow();
    await LogWriter.instance.flushNow();
    final rows = await readEntries(await LogWriter.getLogFile());
    expect(rows.where((row) => row['event'] == 'log_overflow'), hasLength(1));
    expect(rows.last['dropped'], 3);
    expect(rows.take(500).map((row) => row['coreRequestId']), [
      for (var i = 3; i < 503; i++) i,
    ]);
  });

  test('缓冲区按 UTF-8 实际字节淘汰最旧记录', () async {
    await LogWriter.initForTesting(tempDir);
    final text = '汉' * 4000;
    for (var i = 0; i < 50; i++) {
      LogWriter.instance.write({'coreRequestId': i, 'message': text});
    }
    await LogWriter.instance.flushNow();
    final rows = await readEntries(await LogWriter.getLogFile());
    final summary = rows.removeLast();
    expect(summary['event'], 'log_overflow');
    expect(summary['dropped'], 50 - rows.length);
    expect(rows.first['coreRequestId'], summary['dropped']);
    expect(rows.last['coreRequestId'], 49);
    final size = rows.fold<int>(
      0,
      (total, row) => total + utf8.encode(jsonEncode(row)).length + 1,
    );
    expect(size, lessThanOrEqualTo(512 * 1024));
    expect(size + utf8.encode(text).length, greaterThan(512 * 1024));
  });

  test('重复无关联事件汇总，请求身份不同则保留', () async {
    await LogWriter.initForTesting(tempDir);
    for (var i = 0; i < 100; i++) {
      LogWriter.instance.write({'level': 'warning', 'message': 'same'});
    }
    LogWriter.instance.write({
      'level': 'info',
      'message': 'request',
      'coreRequestId': 1,
    });
    LogWriter.instance.write({
      'level': 'info',
      'message': 'request',
      'coreRequestId': 2,
    });
    await LogWriter.instance.flushNow();
    final rows = await readEntries(await LogWriter.getLogFile());
    expect(
      rows.where(
        (e) => e['message'] == 'same' && e['event'] != 'repeat_summary',
      ),
      hasLength(1),
    );
    expect(
      rows.singleWhere((e) => e['event'] == 'repeat_summary')['suppressed'],
      99,
    );
    expect(rows.where((e) => e['coreRequestId'] != null), hasLength(2));
  });

  test('插件上下文贯穿异步调用并覆盖伪造归属', () async {
    await LogWriter.initForTesting(tempDir);
    await const PluginExecutionContext(
      pluginId: 'example.one', pluginVersion: '1.0.0', runtimeId: 'run-one',
    ).run(() async {
      await Future<void>.delayed(Duration.zero);
      LogWriter.instance.write({'pluginId': 'spoofed', 'message': 'request'});
    });
    final rows = const LineSplitter().convert(await LogWriter.readPluginContent('example.one'));
    expect(rows, hasLength(1));
    expect(jsonDecode(rows.single)['emitter'], 'framework');
    expect(await LogWriter.readPluginContent('spoofed'), isEmpty);
  });

  test('核心回调按请求号归属，共享监听器上下文不会串到其他请求', () async {
    await LogWriter.initForTesting(tempDir);
    final registry = CoreRequestLogContext.instance;
    registry.register(99101, {
      ...const PluginExecutionContext(
        pluginId: 'example.one',
        pluginVersion: '2.0.0',
        runtimeId: 'run-one',
        surfaceId: 'details',
      ).fields,
      'traceId': 'request-trace',
    });
    registry.complete(99101);
    const PluginExecutionContext(
      pluginId: 'example.wrong',
      pluginVersion: '1.0.0',
      runtimeId: 'run-wrong',
    ).run(() {
      NetworkLogger.logCore(
        level: 3,
        target: 'fluxdo_net::ffi',
        message: 'done',
        fields: {'coreRequestId': 99101},
      );
      NetworkLogger.logCore(
        level: 3,
        target: 'fluxdo_net::pool',
        message: 'shared',
      );
    });
    final pluginRows = const LineSplitter().convert(
      await LogWriter.readPluginContent('example.one'),
    );
    final row = jsonDecode(pluginRows.single) as Map;
    expect(row['pluginVersion'], '2.0.0');
    expect(row['runtimeId'], 'run-one');
    expect(row['surfaceId'], 'details');
    expect(row['traceId'], 'request-trace');
    expect(row['emitter'], 'framework');
    expect(await LogWriter.readPluginContent('example.wrong'), isEmpty);
    await LogWriter.instance.clearPlugin('example.one');
    expect(await LogWriter.readPluginContent('example.one'), isEmpty);
    final remaining = await readEntries(await LogWriter.getLogFile());
    expect(remaining.single['message'], '[Core/pool] shared');
    expect(remaining.single.containsKey('pluginId'), isFalse);
  });

  test('清空插件覆盖轮转缓冲和重复摘要并保留后续记录', () async {
    await LogWriter.initForTesting(tempDir);
    LogWriter.maxFileSizeForTesting = 1024;
    for (var i = 0; i < 12; i++) {
      LogWriter.instance.write({'pluginId': 'example.one', 'message': 'old-$i'});
    }
    await LogWriter.instance.flushNow();
    for (var i = 0; i < 3; i++) {
      LogWriter.instance.write({'pluginId': 'example.one', 'message': 'repeated'});
    }
    LogWriter.instance.write({'pluginId': 'example.two', 'message': 'preserved'});
    final clearing = LogWriter.instance.clearPlugin('example.one');
    LogWriter.instance.write({'pluginId': 'example.one', 'message': 'new'});
    await clearing;
    final content = await LogWriter.readPluginContent('example.one');
    expect(const LineSplitter().convert(content), hasLength(1));
    expect(jsonDecode(content.trim())['message'], 'new');
    expect(await LogWriter.readPluginContent('example.two'), contains('preserved'));
  });

  test('write 进缓冲，flushNow 后落盘并注入 appVersion', () async {
    await LogWriter.initForTesting(tempDir, appVersion: '1.0.0+1');

    LogWriter.instance.write({
      'timestamp': '2026-06-13T00:00:00.000',
      'level': 'info',
      'type': 'general',
      'message': 'hello',
    });

    final file = await LogWriter.getLogFile();
    // 缓冲尚未落盘
    expect(
      !file.existsSync() || (await file.readAsString()).isEmpty,
      isTrue,
      reason: 'info 级日志应先进缓冲',
    );

    await LogWriter.instance.flushNow();
    final entries = await readEntries(file);
    expect(entries, hasLength(1));
    expect(entries.single['message'], 'hello');
    expect(entries.single['appVersion'], '1.0.0+1');
  });

  test('error 级日志立即落盘', () async {
    await LogWriter.initForTesting(tempDir);

    LogWriter.instance.write({
      'timestamp': '2026-06-13T00:00:00.000',
      'level': 'error',
      'type': 'general',
      'message': 'boom',
    });
    // error 触发的 flush 是异步排队的，等待 io 链完成
    await LogWriter.instance.flushNow();

    final entries = await readEntries(await LogWriter.getLogFile());
    expect(entries, hasLength(1));
    expect(entries.single['level'], 'error');
  });

  test('debug 级日志默认不落盘，verbose 开启后落盘', () async {
    await LogWriter.initForTesting(tempDir);

    LogWriter.instance.write({'level': 'debug', 'message': 'noisy'});
    await LogWriter.instance.flushNow();
    expect(await readEntries(await LogWriter.getLogFile()), isEmpty);

    LogWriter.verboseEnabled = true;
    LogWriter.instance.write({'level': 'debug', 'message': 'noisy'});
    await LogWriter.instance.flushNow();
    final entries = await readEntries(await LogWriter.getLogFile());
    expect(entries, hasLength(1));
    expect(entries.single['message'], 'noisy');
  });

  test('超过大小上限时轮换为 .1 文件且不丢日志', () async {
    await LogWriter.initForTesting(tempDir);
    LogWriter.maxFileSizeForTesting = 1024;

    // 每条约 120 字节，写到触发至少一次轮换
    for (var i = 0; i < 30; i++) {
      LogWriter.instance.write({
        'level': 'info',
        'message': 'entry-$i-${'x' * 80}',
      });
      await LogWriter.instance.flushNow();
    }

    final current = await LogWriter.getLogFile();
    final rotated = await LogWriter.getRotatedLogFile();
    expect(rotated.existsSync(), isTrue, reason: '应产生轮换文件');
    expect(await current.length(), lessThan(1024 + 200));

    // readAllContent 拼接两代，最后一条一定在
    final all = await LogWriter.readAllContent();
    expect(all, contains('entry-29'));
  });

  test('clearAll 清空两代文件后可继续写入', () async {
    await LogWriter.initForTesting(tempDir);
    LogWriter.maxFileSizeForTesting = 512;

    for (var i = 0; i < 10; i++) {
      LogWriter.instance.write({
        'level': 'info',
        'message': 'old-$i-${'y' * 80}',
      });
      await LogWriter.instance.flushNow();
    }
    await LogWriter.instance.clearAll();

    expect(await LogWriter.readAllContent(), isEmpty);

    LogWriter.instance.write({'level': 'info', 'message': 'fresh'});
    await LogWriter.instance.flushNow();
    expect(await LogWriter.readAllContent(), contains('fresh'));
  });

  test('readContentSafely 容忍非法 utf-8 字节', () async {
    final file = File('${tempDir.path}/bad.jsonl');
    await file.writeAsBytes([
      ...utf8.encode('{"message":"ok"}\n'),
      0xFF,
      0xFE,
      ...utf8.encode('\n{"message":"after"}\n'),
    ]);

    final content = await LogWriter.readContentSafely(file);
    expect(content, contains('"ok"'));
    expect(content, contains('"after"'));
  });
}
