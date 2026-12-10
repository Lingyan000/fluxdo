import 'dart:ffi';

import 'package:qjs/qjs.g.dart';
import 'package:qjs/src/js_error.dart';
import 'package:qjs/src/js_runtime.dart';

/// Extension helpers on native structures.
extension QJSABIStringDataExt on QJSABIStringData {
  /// Converts the native string data to a Dart [String].
  String toDartString() {
    if (data == nullptr || length == 0) return '';
    if (is_ascii) {
      return String.fromCharCodes(
        data.cast<Uint8>().asTypedList(length),
      );
    } else {
      return String.fromCharCodes(
        data.cast<Uint16>().asTypedList(length),
      );
    }
  }
}

extension QJSABIStringDataOrErrorExt on QJSABIStringDataOrError {
  /// 复制独立拥有的 UTF-16 缓冲为 Dart [String]，随后立即释放。
  /// 转换/分配/归属失败时抛出受控异常，绝不静默退化为空字符串。
  String toDartStringAndRelease(JSRuntime rt, Pointer<QJSABIRuntime> rtPtr) {
    if (is_error) {
      rt.handleErrorCode(error);
    }
    if (data.data == nullptr) {
      throw JSNativeException('Native UTF-16 string conversion failed');
    }
    try {
      if (data.length == 0) return '';
      return data.toDartString();
    } finally {
      qjs_string_data_release(rtPtr, data);
    }
  }
}
