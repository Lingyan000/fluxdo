import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/log/log_policy.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/log/logger_utils.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('log_snapshot_');
    await LogWriter.initForTesting(directory);
  });

  tearDown(() async {
    await LogWriter.resetForTesting();
    await directory.delete(recursive: true);
  });

  test('跨文件按时间、会话、序号和原行序合并，列表与原文方向相反', () async {
    const time = '2026-05-04T18:20:00.000';
    const legacy =
        '{"timestamp":"$time","sessionId":"a","seq":1,'
        '"pluginId":"one","customParameters":{"message":"旧记录","tag":"旧标签"}}';
    const sameKey =
        '{"timestamp":"$time","sessionId":"a","seq":1,"message":"同序号"}';
    const later =
        '{"timestamp":"$time","sessionId":"a","seq":2,"message":"后写"}';
    const other = '{"timestamp":"$time","sessionId":"b","message":"其他会话"}';
    await (await LogWriter.getRotatedLogFile()).writeAsString(
      '$other\r\n$legacy\n$later\n',
    );
    await (await LogWriter.getLogFile()).writeAsString(
      sameKey,
      mode: FileMode.append,
    );
    LogWriter.instance.write({
      'pluginId': 'one',
      'timestamp': '2026-05-04T18:21:00.000',
      'message': '插件新记录',
    });
    LogWriter.instance.write({
      'pluginId': 'two',
      'timestamp': '2026-05-04T18:19:00.000',
      'message': '另一插件',
    });

    final entries = await LoggerUtils.readLogEntries();
    expect(entries.map((e) => e['message']), [
      '插件新记录',
      '其他会话',
      '后写',
      '同序号',
      '旧记录',
      '另一插件',
    ]);
    final plugin = await LoggerUtils.readLogEntries(pluginId: 'one');
    expect(plugin.map((e) => e['message']), ['插件新记录', '旧记录']);
    expect(plugin.last['level'], 'error');
    expect(plugin.last['type'], 'general');
    expect(plugin.last['tag'], '旧标签');
    final content = await LogWriter.readAllContent();
    expect(content, contains('$legacy\n$sameKey\n$later\n$other\n'));
    expect(content, endsWith('\n'));
    expect(await LogWriter.readPluginContent('one'), startsWith('$legacy\n'));
  });

  test('损坏尾行不影响下一文件，后台导出用主会话筛选并对历史和头信息脱敏', () async {
    await (await LogWriter.getRotatedLogFile()).writeAsBytes([
      ...utf8.encode(
        '{"sessionId":"old","message":"旧内容","cookie":"old-secret"}\n',
      ),
      ...utf8.encode('[]\n{"message":"未写完'),
      0xff,
    ]);
    LogWriter.instance.write({'message': '新内容', 'level': 'warning'});
    final snapshot = await LogWriter.readSnapshot();
    final content = await snapshot.content();
    expect(content, contains('未写完\uFFFD\n'));
    expect((await snapshot.entries()).map((e) => e['message']), ['新内容', '旧内容']);
    expect(await LogWriter.readPluginContent('other'), isEmpty);

    const headers = [
      {'_header': 'device_info', 'username': 'device-secret'},
    ];
    for (final fullHistory in [true, false]) {
      final exported = utf8.decode(
        await snapshot.exportBytes(fullHistory: fullHistory, headers: headers),
      );
      expect(
        exported,
        LogPolicy.export(content, fullHistory: fullHistory, headers: headers),
      );
      final lines = LineSplitter.split(exported).map(jsonDecode).toList();
      expect(lines[1]['sessionId'], LogPolicy.sessionId);
      expect(lines[1]['entries'], fullHistory ? 2 : 1);
      expect(lines[1]['invalidLines'], 2);
      expect(lines.last['message'], '新内容');
      expect(exported.contains('旧内容'), fullHistory);
      expect(exported, isNot(contains('-secret')));
    }
  });

  test('完成取样后可以清空并继续写入，后台解析仍只看到取样时的记录', () async {
    LogWriter.instance.write({'message': '清空前'});
    final snapshot = await LogWriter.readSnapshot();
    await LogWriter.instance.clearAll();
    LogWriter.instance.write({'message': '清空后'});

    expect((await snapshot.entries()).single['message'], '清空前');
    expect((await LoggerUtils.readLogEntries()).single['message'], '清空后');
  });
}
