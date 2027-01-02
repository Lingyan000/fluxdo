import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'log_policy.dart';

/// IO 队列内只取各文件的字节快照，离开队列后再解码和排序。
/// 每次读取按用途只生成一种结果，避免将整份日志拼成文本再解析。
final class LogSnapshot {
  LogSnapshot(this._files, {this._pluginId});

  final List<Uint8List> _files;
  final String? _pluginId;

  /// 页面按时间倒序展示，旧版错误记录的正文和标签在 customParameters 中。
  Future<List<Map<String, dynamic>>> entries() => Isolate.run(() {
    final rows = _ordered((_, entry) => entry);
    final entries = <Map<String, dynamic>>[];
    for (final row in rows.reversed) {
      final entry = row.value;
      if (entry == null) continue;
      entry['level'] ??= 'error';
      entry['type'] ??= 'general';
      if (entry['message'] == null) {
        final params = entry['customParameters'];
        if (params is Map) {
          entry['message'] = params['message']?.toString();
          entry['tag'] ??= params['tag']?.toString();
        }
        entry['message'] ??= entry['error']?.toString();
      }
      entries.add(entry);
    }
    return entries;
  }, debugName: 'LogSnapshot.entries');

  /// 复制保留原始行，包括应用总日志中的损坏行。
  Future<String> content() => Isolate.run(() {
    final text = StringBuffer();
    for (final row in _ordered((line, _) => line)) {
      text.writeln(row.value);
    }
    return text.toString();
  }, debugName: 'LogSnapshot.content');

  Future<Uint8List> exportBytes({
    required bool fullHistory,
    required List<Map<String, dynamic>> headers,
  }) {
    final sessionId = LogPolicy.sessionId;
    return Isolate.run(() {
      final rows = _ordered((_, entry) => entry);
      return utf8.encode(
        LogPolicy.exportRows(
          rows.map((row) => row.value),
          currentSessionId: sessionId,
          fullHistory: fullHistory,
          headers: headers,
        ),
      );
    }, debugName: 'LogSnapshot.export');
  }

  /// 排序只保留调用方需要的原文或字段，按文件分行，避免半截尾行吞掉下一份文件的首行。
  List<_LogRow<T>> _ordered<T>(
    T Function(String line, Map<String, dynamic>? entry) select,
  ) {
    final rows = <_LogRow<T>>[];
    var sorted = true;
    for (final bytes in _files) {
      final text = utf8.decode(bytes, allowMalformed: true);
      for (final line in LineSplitter.split(text)) {
        if (line.isEmpty) continue;
        final entry = LogPolicy.decodeLine(line);
        // 旧版插件记录也可能在应用文件里，必须逐条核实归属。
        if (_pluginId != null && entry?['pluginId'] != _pluginId) continue;
        final row = _LogRow(entry, rows.length, select(line, entry));
        if (sorted && rows.isNotEmpty && rows.last.compareTo(row) > 0) {
          sorted = false;
        }
        rows.add(row);
      }
    }
    if (!sorted) rows.sort();
    return rows;
  }
}

/// 排序键每条只取一次。同一时间、会话和序号的记录按原始行序排列。
final class _LogRow<T> implements Comparable<_LogRow<T>> {
  _LogRow(Map<String, dynamic>? entry, this.index, this.value)
    : timestamp = entry?['timestamp']?.toString() ?? '',
      sessionId = entry?['sessionId']?.toString() ?? '',
      seq = switch (entry?['seq']) {
        final int value => value,
        _ => 0,
      };

  final String timestamp;
  final String sessionId;
  final int seq;
  final int index;
  final T value;

  @override
  int compareTo(_LogRow<T> other) {
    var order = timestamp.compareTo(other.timestamp);
    if (order == 0) order = sessionId.compareTo(other.sessionId);
    if (order == 0) order = seq.compareTo(other.seq);
    return order == 0 ? index.compareTo(other.index) : order;
  }
}
