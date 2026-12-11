import 'dart:async';
import 'dart:typed_data';

/// 已完成下载的字节只在有预算时交给后台落盘。
/// 调用方等待 admission 时必须保留下载槽，避免慢磁盘积压下载结果。
class ImageCacheWriteQueue {
  ImageCacheWriteQueue({this.maxCount = 2, this.maxBytes = 8 << 20})
    : assert(maxCount > 0),
      assert(maxBytes > 0);

  final int maxCount;
  final int maxBytes;
  final _active = <String, PendingImageWrite>{};
  final _waiting = <Object>[];
  final _waitingKeys = <String, int>{};
  final _cleaning = <String, Completer<void>>{};
  int _bytes = 0;
  Completer<void> _changed = Completer<void>();

  PendingImageWrite? operator [](String key) => _active[key];

  /// 只要 [key] 已申请写盘（无论仍在等待写盘名额，还是已进入后台写盘），均返回 true。
  bool isPending(String key) =>
      _active.containsKey(key) || (_waitingKeys[key] ?? 0) > 0;

  /// 等待调用时已排队或正在执行的同 [key] 写盘任务全部结束。
  Future<void> waitPendingKey(String key) async {
    while (isPending(key) || _cleaning.containsKey(key)) {
      final active = _active[key];
      if (active != null) {
        await active.completed;
      } else {
        await _changed.future;
      }
    }
  }

  /// 与同键写盘互斥。清理不占全局写入槽，等待清理的写入也不挡住其他键。
  Future<void> cleanWhenIdle(String key, Future<void> Function() clean) async {
    while (isPending(key) || _cleaning.containsKey(key)) {
      await _changed.future;
    }
    final done = _cleaning[key] = Completer<void>();
    try {
      await clean();
    } finally {
      _cleaning.remove(key);
      done.complete();
      _notify();
    }
  }

  /// 小文件返回时已开始写入；超预算先等待，单个超大文件独占且等写完。
  /// 字节直接共享原 Uint8List，不额外复制。返回本次调度（或超预算同步写入）是否成功。
  Future<bool> schedule(
    String key,
    Uint8List bytes,
    Future<void> Function() write, {
    bool Function()? isCurrent,
  }) async {
    final ticket = Object();
    _waitingKeys[key] = (_waitingKeys[key] ?? 0) + 1;
    try {
      while (_cleaning.containsKey(key)) {
        await _changed.future;
      }
      _waiting.add(ticket);
      while (true) {
        if (isCurrent != null && !isCurrent()) return false;
        final existing = _active[key];
        if (existing != null) return true;
        final oversized = bytes.lengthInBytes > maxBytes;
        final fits =
            identical(_waiting.first, ticket) &&
            _active.length < maxCount &&
            (oversized
                ? _active.isEmpty
                : _bytes + bytes.lengthInBytes <= maxBytes);
        if (fits) {
          final pending = PendingImageWrite(bytes);
          _active[key] = pending;
          _bytes += bytes.lengthInBytes;
          unawaited(_run(key, pending, write));
          if (oversized) return await pending.completed;
          return true;
        }
        await _changed.future;
      }
    } finally {
      _waiting.remove(ticket);
      final remaining = (_waitingKeys[key] ?? 1) - 1;
      if (remaining <= 0) {
        _waitingKeys.remove(key);
      } else {
        _waitingKeys[key] = remaining;
      }
      _notify();
    }
  }

  void _notify() {
    final changed = _changed;
    _changed = Completer<void>();
    changed.complete();
  }

  Future<void> _run(
    String key,
    PendingImageWrite pending,
    Future<void> Function() write,
  ) async {
    var success = false;
    try {
      await write();
      success = true;
    } catch (_) {
      // 后台错误不能变成未处理异常；文件消费者会检查最终文件是否存在。
    } finally {
      _active.remove(key);
      _bytes -= pending.bytes.lengthInBytes;
      pending._completed.complete(success);
      _notify();
    }
  }

  /// 等待调用时已开始的写入；用于文件消费者、缓存清理与测试收尾。
  Future<void> finishWhere(bool Function(String) predicate) async {
    await Future.wait([
      for (final entry in _active.entries)
        if (predicate(entry.key)) entry.value.completed,
      for (final entry in _cleaning.entries)
        if (predicate(entry.key)) entry.value.future,
    ]);
  }
}

class PendingImageWrite {
  PendingImageWrite(this.bytes);
  final Uint8List bytes;
  final _completed = Completer<bool>();
  Future<bool> get completed => _completed.future;
}
