import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/network/core/core_log_batch_receiver.dart';
import 'package:fluxdo/services/network/core/core_request_log_context.dart';

Map<String, dynamic> _row(String message, {int id = 41, int level = 3}) => {
  'target': 'fluxdo_net::client',
  'message': message,
  'level': level,
  'timestampMs': 1700000000123,
  'fields': {'coreRequestId': id, 'authorization': 'private-value'},
};

String _batch(List<dynamic> records, {int dropped = 0}) =>
    jsonEncode({'records': records, 'dropped': dropped});

void main() {
  testWidgets('只响应当前宿主的首次通知，主动落盘仍保留待确认的通知', (tester) async {
    final calls = <bool>[];
    final receiver = CoreLogBatchReceiver(42, (id, flush) {
      calls.add(flush);
      return null;
    });
    receiver.notify(1);
    await tester.pump(const Duration(milliseconds: 9));
    expect(calls, isEmpty);
    for (var i = 0; i < 500; i++) {
      receiver.notify(42);
    }
    await tester.pump(const Duration(milliseconds: 7));
    expect(calls, isEmpty);
    receiver.flush();
    await tester.pump(const Duration(milliseconds: 1));
    expect(calls, [true, false]);
    receiver.notify(42);
    receiver.dispose();
    receiver.notify(42);
    receiver.flush();
    await tester.pump(const Duration(milliseconds: 30));
    expect(calls, [true, false, true]);
  });

  group('核心批量日志落盘', () {
    late Directory directory;
    late CoreLogBatchReceiver receiver;
    late List<String> batches;
    late List<bool> reads;

    setUp(() async {
      directory = await Directory.systemTemp.createTemp('fluxdo-log-batch-');
      await LogWriter.initForTesting(directory);
      batches = [];
      reads = [];
      receiver = CoreLogBatchReceiver(1, (id, flush) {
        reads.add(flush);
        return batches.isEmpty ? null : batches.removeAt(0);
      });
      LogWriter.instance.drainCoreLogs = receiver.flush;
    });

    tearDown(() async {
      LogWriter.instance.drainCoreLogs = null;
      receiver.dispose();
      await LogWriter.resetForTesting();
      await directory.delete(recursive: true);
    });

    Future<List<Map<String, dynamic>>> read() async => const LineSplitter()
        .convert(await LogWriter.readAllContent())
        .map((line) => jsonDecode(line) as Map<String, dynamic>)
        .toList();

    test('保留产生时间和请求归属，坏记录不影响同批后续消息，汇总丢弃数', () async {
      final registry = CoreRequestLogContext.instance;
      registry.register(80123, {'traceId': 'done-before-batch'});
      registry.complete(80123);
      batches.add(
        _batch([
          _row('first', id: 80123),
          {'message': 'invalid'},
          _row('second', level: 1),
          _row('filtered', level: 4),
        ], dropped: 7),
      );
      final rows = await read();
      expect(reads, [true], reason: '错误日志触发自动落盘时不得再次取批');
      expect(rows, hasLength(3));
      expect(
        rows[0]['timestamp'],
        DateTime.fromMillisecondsSinceEpoch(1700000000123).toIso8601String(),
      );
      expect(rows[0]['traceId'], 'done-before-batch');
      expect(rows[0]['module'], 'client');
      expect(rows[1]['level'], 'error');
      expect(rows[1]['message'], contains('second'));
      expect(rows.last['event'], 'core_log_overflow');
      expect(rows.last['dropped'], 8);
      expect(jsonEncode(rows), isNot(contains('private-value')));
    });

    test('整批的订阅结果与应用及插件文件逐条一致，保留中文和转义符', () async {
      const count = 32;
      const startId = 82000;
      const pluginIndex = 15;
      const pluginRequest = startId + pluginIndex;
      final registry = CoreRequestLogContext.instance;
      registry.register(pluginRequest, {'pluginId': 'example.batch'});
      addTearDown(() => registry.complete(pluginRequest));
      final observed = <Map<String, dynamic>>[];
      final listener = LogWriter.instance.entries.listen(observed.add);
      addTearDown(listener.cancel);
      batches.add(
        _batch([
          for (var i = 0; i < count; i++)
            _row('第 $i 条\n"已连接" 🚀', id: startId + i),
        ]),
      );
      await LogWriter.instance.flushNow();
      final file = await LogWriter.getLogFile();
      final app = (await file.readAsLines()).map(jsonDecode).toList();
      final plugin = await LogWriter.readPluginContent('example.batch');
      expect(observed, hasLength(count));
      expect(observed.map((row) => row['coreRequestId']), [
        for (var i = 0; i < count; i++) startId + i,
      ]);
      expect(
        observed[pluginIndex]['message'],
        '[Core/client] 第 $pluginIndex 条\n"已连接" 🚀',
      );
      expect(jsonEncode(observed), isNot(contains('private-value')));
      expect(app, observed.where((row) => row['pluginId'] == null).toList());
      expect(const LineSplitter().convert(plugin), hasLength(1));
      expect(jsonDecode(plugin), observed[pluginIndex]);
    });

    test('清空前先取批，排队中的旧通知不能让旧日志重新出现', () async {
      batches.add(_batch([_row('before-clear')]));
      receiver.notify(1);
      await LogWriter.instance.clearAll();
      batches.add(_batch([_row('after-clear')]));
      final rows = await read();
      expect(rows.single['message'], contains('after-clear'));
    });

    test('批次格式错误也不会阻止下一次正常落盘', () async {
      batches.add('invalid');
      await LogWriter.instance.flushNow();
      batches.add(_batch([_row('recovered')]));
      expect((await read()).single['message'], contains('recovered'));
    });
  });
}
