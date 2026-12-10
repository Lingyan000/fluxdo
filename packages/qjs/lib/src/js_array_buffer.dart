import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:meta/meta.dart';
import 'package:qjs/qjs.g.dart';
import 'package:qjs/src/js_error.dart';
import 'package:qjs/src/js_object.dart';
import 'package:qjs/src/js_pointer.dart';
import 'package:qjs/src/js_runtime.dart';
import 'package:qjs/src/js_value.dart';

final Map<int, void Function()> _bufferReleaseRegistry = {};
int _nextBufferId = 1;

/// Represents a JavaScript `ArrayBuffer`.
///
/// Create a buffer with [JSArrayBuffer.create] or [JSArrayBuffer.fromBytes],
/// or access one created in JavaScript via [JSValue.asArrayBuffer].
///
/// The [data] getter returns an independent [Uint8List] copy of the buffer
/// bytes, and [writeBytes] copies Dart bytes back into the underlying buffer.
///
/// Example:
/// ```dart
/// // Create an empty buffer and write bytes into it.
/// final ab = JSArrayBuffer.create(rt, 16);
/// ab.writeBytes(Uint8List.fromList([1, 2, 3]), offset: 0);
///
/// // Create from existing bytes (copies data in).
/// final ab2 = JSArrayBuffer.fromBytes(rt, Uint8List.fromList([1, 2, 3]));
///
/// // Access a buffer created in JS.
/// final ab3 = rt.evaluateJavascript('new ArrayBuffer(16)').asArrayBuffer;
/// print(ab3.byteLength); // 16
/// print(ab3.data[0]);
/// ```
extension type JSArrayBuffer(JSPointer jsPointer) implements Finalizable {
  /// Creates a new `ArrayBuffer` of [size] bytes, initialized to zero.
  ///
  /// Memory is allocated and freed automatically.
  ///
  /// Example:
  /// ```dart
  /// final ab = JSArrayBuffer.create(rt, 1024);
  /// ab.data[0] = 42;
  /// ab.data.fillRange(0, 1024, 0xFF);
  /// ```
  factory JSArrayBuffer.create(JSRuntime rt, int size) {
    final rtPtr = rt.ptr;
    RangeError.checkNotNegative(size, 'size');
    return _createOwned(rt, rtPtr, nullptr, size);
  }

  /// Creates a new `ArrayBuffer` from a [Uint8List], copying the data into
  /// native memory.
  ///
  /// Example:
  /// ```dart
  /// final bytes = Uint8List.fromList([1, 2, 3, 4]);
  /// final ab = JSArrayBuffer.fromBytes(rt, bytes);
  /// print(ab.data); // [1, 2, 3, 4]
  /// ```
  factory JSArrayBuffer.fromBytes(JSRuntime rt, Uint8List bytes) {
    final rtPtr = rt.ptr;
    final size = bytes.length;
    if (size == 0) {
      return _createOwned(rt, rtPtr, nullptr, 0);
    }
    final tempPtr = malloc<Uint8>(size);
    try {
      tempPtr.asTypedList(size).setAll(0, bytes);
      return _createOwned(rt, rtPtr, tempPtr, size);
    } finally {
      malloc.free(tempPtr);
    }
  }

  static JSArrayBuffer _createOwned(
    JSRuntime rt,
    Pointer<QJSABIRuntime> rtPtr,
    Pointer<Uint8> data,
    int size,
  ) {
    final result = qjs_arraybuffer_create_copy(rtPtr, data, size);
    final handle = rt.unwrapManagedPtr(result.ptr_or_error);
    try {
      return JSArrayBuffer(
        JSPointer(rt, handle, externalSize: size + 128),
      );
    } catch (_) {
      qjs_pointer_release(handle);
      rethrow;
    }
  }

  @internal
  factory JSArrayBuffer.fromPointer(
    JSRuntime rt,
    Pointer<Uint8> data,
    int size, {
    void Function()? onRelease,
  }) {
    late final Pointer<QJSABIRuntime> rtPtr;
    try {
      rtPtr = rt.ptr;
      RangeError.checkNotNegative(size, 'size');
      if (data == nullptr && size > 0) {
        throw ArgumentError.value(
          data,
          'data',
          'External ArrayBuffer pointer cannot be null when size > 0',
        );
      }
    } catch (_) {
      onRelease?.call();
      rethrow;
    }

    Pointer<Void> userData = nullptr;

    if (onRelease != null) {
      final id = _nextBufferId++;
      _bufferReleaseRegistry[id] = onRelease;
      userData = Pointer.fromAddress(id);
    }

    // 进入 C 入口后，外部缓冲区的释放责任即移交给 C 与异步 release listener；
    // 失败时 C 会同步触发 release_cb，Dart 侧绝不可再次调用 onRelease 防止 double-free。
    final result = qjs_arraybuffer_create_from_external_data(
      rtPtr,
      data,
      size,
      userData,
      onRelease != null ? _bufferReleaseCallable.nativeFunction : nullptr,
    );

    final handle = rt.unwrapManagedPtr(result.ptr_or_error);
    try {
      return JSArrayBuffer(
        JSPointer(rt, handle, externalSize: size + 128),
      );
    } catch (_) {
      qjs_pointer_release(handle);
      rethrow;
    }
  }

  QJSABIArrayBuffer get ptr => jsPointer.asArrayBuffer;

  JSRuntime get _rt => jsPointer.rt;

  StateError _arrayBufferError(int errorCode) {
    if (errorCode == QJSABIErrorCode.QJSABIErrorCodeNativeException.value) {
      final msg = _rt.getAndClearNativeExceptionMessage();
      return StateError(msg.isEmpty ? 'ArrayBuffer is detached.' : msg);
    }
    final jsErr = _rt.getAndClearJSErrorValue();
    try {
      return StateError(JSException(jsErr).toString());
    } finally {
      jsErr.release();
    }
  }

  /// The length of the buffer in bytes.
  ///
  /// Throws [StateError] if the handle/runtime has been released or the
  /// underlying `ArrayBuffer` has been detached.
  int get byteLength {
    final result = qjs_arraybuffer_get_size(_rt.ptr, ptr);

    if (result.is_error) {
      throw _arrayBufferError(result.data.error);
    }

    return result.data.val;
  }

  /// Returns an independent [Uint8List] copy of the buffer contents.
  ///
  /// Throws [StateError] if the handle/runtime has been released or the
  /// underlying `ArrayBuffer` has been detached.
  Uint8List get data {
    final rtPtr = _rt.ptr;
    final abPtr = ptr;
    final size = byteLength;
    final result = qjs_arraybuffer_get_data(rtPtr, abPtr);

    if (result.is_error) {
      throw _arrayBufferError(result.data.error);
    }

    if (size == 0) return Uint8List(0);
    final copy = Uint8List(size);
    copy.setAll(0, result.data.val.asTypedList(size));
    return copy;
  }

  /// Synchronously writes [bytes] into the underlying `ArrayBuffer` starting
  /// at [offset].
  ///
  /// Throws [StateError] if the handle/runtime has been released or the
  /// underlying `ArrayBuffer` has been detached, or [RangeError] if
  /// `[offset, offset + bytes.length)` exceeds [byteLength].
  void writeBytes(Uint8List bytes, {int offset = 0}) {
    final rtPtr = _rt.ptr;
    final abPtr = ptr;
    RangeError.checkNotNegative(offset, 'offset');
    final currentLength = byteLength;
    final length = bytes.length;
    if (offset > currentLength || length > currentLength - offset) {
      throw RangeError.range(
        offset + length,
        0,
        currentLength,
        'offset + bytes.length',
      );
    }
    if (length == 0) return;

    final tempPtr = malloc<Uint8>(length);
    try {
      tempPtr.asTypedList(length).setAll(0, bytes);
      final result = qjs_arraybuffer_write_bytes(
        rtPtr,
        abPtr,
        offset,
        tempPtr,
        length,
      );
      if ((result.void_or_error & 1) != 0) {
        throw _arrayBufferError(result.void_or_error >> 2);
      }
    } finally {
      malloc.free(tempPtr);
    }
  }

  JSObject get asObject => JSObject(jsPointer);

  JSValue get asValue => JSValue.fromObject(asObject);

  /// Increments the native reference count and returns a new handle to the
  /// same `ArrayBuffer`.
  JSArrayBuffer retain() {
    return JSArrayBuffer(jsPointer.clone());
  }
}

extension JSPointerArrayBufferExt on JSPointer {
  QJSABIArrayBuffer get asArrayBuffer => Struct.create()..pointer = handle;
}

final _bufferReleaseCallable =
    NativeCallable<QJSABIMutableBufferReleaseFunction>.listener(
      (Pointer<Void> userData) {
        final id = userData.address;
        final onRelease = _bufferReleaseRegistry.remove(id);
        onRelease?.call();
      },
    )..keepIsolateAlive = false;
