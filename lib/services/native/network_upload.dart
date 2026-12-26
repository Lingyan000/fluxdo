import 'dart:async';
import 'dart:ffi';
import 'dart:typed_data';

import 'generated/fluxdo_ffi.g.dart';

/// Rust 取得队列空位后，在同一线程上同步回调一次，直接填充最终入队的字节。
/// 静态字段属于当前 isolate，作用域仅限一次同步 FFI 调用。
abstract final class NetworkUploadWriter {
  static const maxChunkBytes = 64 * 1024;
  static const fillFailed = -2;
  static final _callback =
      Pointer.fromFunction<Size Function(Pointer<Uint8>, Size)>(_fill, 0);
  static Uint8List? _source;
  static int _offset = 0;
  static int _length = 0;

  static int write(
    FluxdoFfi ffi,
    int id,
    Uint8List chunk,
    int offset,
    int length,
  ) {
    RangeError.checkValueInInterval(length, 0, maxChunkBytes, 'length');
    RangeError.checkValidRange(offset, offset + length, chunk.length);
    if (_source != null) throw StateError('请求体同步填充期间不能重入写入');
    _source = chunk;
    _offset = offset;
    _length = length;
    try {
      final result = ffi.fluxdo_net_request_write_from(id, length, _callback);
      if (result == fillFailed) throw StateError('请求体分块填充失败');
      return result;
    } finally {
      _source = null;
    }
  }

  static int _fill(Pointer<Uint8> destination, int length) {
    final source = _source;
    if (source == null || length != _length || destination == nullptr) return 0;
    // 只写不读，不能把这个视图带出回调。异常时 FFI 返回 0，Rust 放弃当前分块。
    destination.asTypedList(length).setRange(0, length, source, _offset);
    return length;
  }
}

/// 一个请求只允许一个上传者。端口事件在当前同步调用返回后才会分发，
/// 登记通知和建立等待之间不能插入异步操作。
final class NetworkUploadGate {
  static const wouldBlock = 1;
  Completer<bool>? _waiter;

  Future<bool> wait(int watchResult) {
    if (watchResult != wouldBlock) return Future.value(watchResult == 0);
    assert(_waiter == null);
    return (_waiter = Completer<bool>()).future;
  }

  void writable() => _complete(true);
  void stop() => _complete(false);

  void _complete(bool retry) {
    final waiter = _waiter;
    _waiter = null;
    waiter?.complete(retry);
  }
}
