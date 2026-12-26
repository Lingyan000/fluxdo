import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';

import '../../network_logger.dart';

/// 端口消息只携带宿主号。在短时间窗口内合并通知，队列和待取内容始终归 Rust 所有。
final class CoreLogBatchReceiver {
  CoreLogBatchReceiver(this.hostId, this._take);

  final int hostId;
  final String? Function(int hostId, bool flush) _take;
  Timer? _timer;
  bool _closed = false;

  void notify(int id) {
    if (_closed || id != hostId) return;
    _timer ??= Timer(const Duration(milliseconds: 8), () {
      _timer = null;
      _read(flush: false);
    });
  }

  /// 主动落盘不取消既有通知。它仍须确认这次唤醒，或接收落盘后到达的下一批。
  void flush() => _read(flush: true);

  void dispose() {
    if (_closed) return;
    _timer?.cancel();
    flush();
    _closed = true;
  }

  void _read({required bool flush}) {
    if (_closed) return;
    try {
      final text = _take(hostId, flush);
      if (text == null) return;
      final batch = jsonDecode(text) as Map<String, dynamic>;
      final records = batch['records'] as List;
      var lost = batch['dropped'] as int;
      for (final row in records) {
        try {
          NetworkLogger.logCore(
            level: row['level'] as int,
            target: row['target'] as String,
            message: row['message'] as String,
            timestamp: DateTime.fromMillisecondsSinceEpoch(
              row['timestampMs'] as int,
            ),
            fields: row['fields'] as Map<String, dynamic>,
          );
        } catch (_) {
          // 单条异常不能阻断同批后续记录，也不向日志暴露未脱敏的原始载荷。
          lost++;
        }
      }
      if (lost > 0) {
        NetworkLogger.logCore(
          level: 2,
          target: 'fluxdo_net::log',
          message: '核心日志未能完整投递，丢弃 $lost 条记录',
          fields: {'event': 'core_log_overflow', 'dropped': lost},
        );
      }
    } catch (error) {
      debugPrint('[NetCore] 读取核心日志批次失败 (${error.runtimeType})');
    }
  }
}
