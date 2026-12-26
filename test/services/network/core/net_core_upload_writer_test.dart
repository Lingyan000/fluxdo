import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/native/generated/fluxdo_ffi.g.dart';
import 'package:fluxdo/services/native/network_upload.dart';

typedef _Fill = int Function(Pointer<Uint8>, int);

class _Bindings extends Fake implements FluxdoFfi {
  late int Function(int, int, _Fill) write;

  // 覆写生成的 C ABI 方法，名称须与原生符号一致。
  @override
  // ignore: non_constant_identifier_names
  int fluxdo_net_request_write_from(
    int id,
    int len,
    Pointer<NativeFunction<Size Function(Pointer<Uint8>, Size)>> fill,
  ) => write(id, len, fill.asFunction<_Fill>());
}

void main() {
  late _Bindings ffi;
  late Pointer<Uint8> destination;
  setUp(() {
    ffi = _Bindings();
    destination = calloc<Uint8>(8);
  });
  tearDown(() => calloc.free(destination));

  test('只填充当前视图指定的区间，返回后回调不再持有输入', () {
    final bytes = Uint8List.fromList([9, 8, 7, 6, 5, 4, 3, 2]);
    final view = Uint8List.sublistView(bytes, 2, 7).asUnmodifiableView();
    late _Fill callback;
    ffi.write = (id, length, fill) {
      callback = fill;
      expect(id, 31);
      expect(length, 3);
      expect(fill(destination, length), length);
      return 0;
    };
    expect(NetworkUploadWriter.write(ffi, 31, view, 1, 3), 0);
    bytes.fillRange(0, bytes.length, 0);
    expect(destination.asTypedList(8), [6, 5, 4, 0, 0, 0, 0, 0]);
    expect(callback(destination, 3), 0);
  });

  test('队列满时不填充，恢复后使用当前请求的数据', () {
    final bytes = Uint8List.fromList([1, 2, 3, 4]);
    ffi.write = (id, length, fill) => NetworkUploadGate.wouldBlock;
    expect(
      NetworkUploadWriter.write(ffi, 3, bytes, 0, 2),
      NetworkUploadGate.wouldBlock,
    );
    ffi.write = (id, length, fill) {
      expect(fill(destination, length), length);
      return 0;
    };
    expect(NetworkUploadWriter.write(ffi, 4, bytes, 2, 2), 0);
    expect(destination.asTypedList(2), [3, 4]);
    expect(NetworkUploadWriter.write(ffi, 3, bytes, 0, 2), 0);
    expect(destination.asTypedList(2), [1, 2]);
  });

  test('短写、同步异常和嵌套调用都不会污染后续分块', () {
    final bytes = Uint8List.fromList([1, 2, 3]);
    int write() => NetworkUploadWriter.write(ffi, 1, bytes, 1, 2);
    ffi.write = (id, length, fill) {
      expect(fill(nullptr, length), 0);
      expect(fill(destination, length + 1), 0);
      return NetworkUploadWriter.fillFailed;
    };
    expect(write, throwsStateError);
    ffi.write = (id, length, fill) => throw ArgumentError();
    expect(write, throwsArgumentError);
    ffi.write = (id, length, fill) {
      expect(
        () => NetworkUploadWriter.write(ffi, 2, bytes, 0, 1),
        throwsStateError,
      );
      expect(fill(destination, length), length);
      return 0;
    };
    expect(write(), 0);
    expect(destination.asTypedList(3), [2, 3, 0]);
  });

  test('越界或超过单块上限的写入在调用原生接口前拒绝', () {
    final bytes = Uint8List(NetworkUploadWriter.maxChunkBytes + 1);
    ffi.write = (_, _, _) => fail('无效区间不应调用原生接口');
    for (final (offset, length) in [
      (-1, 1),
      (0, -1),
      (0, bytes.length),
      (bytes.length, 1),
    ]) {
      expect(
        () => NetworkUploadWriter.write(ffi, 1, bytes, offset, length),
        throwsRangeError,
      );
    }
  });
}
