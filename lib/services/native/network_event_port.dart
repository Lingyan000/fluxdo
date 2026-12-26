import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'generated/fluxdo_ffi.g.dart';

/// 核心回传的事件类型，取值与 Rust 侧一致。
enum NetCoreEventKind {
  head(0),
  data(1),
  done(2),
  error(3),
  writable(4);

  const NetCoreEventKind(this.code);

  final int code;

  static NetCoreEventKind? fromCode(int code) {
    for (final kind in values) {
      if (kind.code == code) return kind;
    }
    return null;
  }
}

typedef NetworkEventHandler = void Function(
  int request,
  NetCoreEventKind kind,
  Uint8List bytes,
);

/// 事件与日志使用独立端口，共用注册失败、主动注销和 isolate 退出时的清理顺序。
abstract base class _NetworkHostPort implements Finalizable {
  _NetworkHostPort({
    required int Function(SendPort) register,
    required void Function(int) unregister,
    required bool keepIsolateAlive,
    NativeFinalizer? finalizer,
  }) : _unregister = unregister,
       _attached = finalizer {
    _port.keepIsolateAlive = keepIsolateAlive;
    _port.handler = (Object? message) {
      if (!_closed) _onMessage(message);
    };
    try {
      id = register(_port.sendPort);
      if (id == 0) {
        _closed = true;
        _port.close();
        return;
      }
      try {
        // id 是非零且不超过 isize::MAX 的宿主号，终结器只取数值，不解引用。
        finalizer?.attach(this, Pointer<Void>.fromAddress(id), detach: this);
      } catch (_) {
        unregister(id);
        rethrow;
      }
    } catch (_) {
      _port.close();
      rethrow;
    }
  }

  final NativeFinalizer? _attached;
  final _port = RawReceivePort();
  final void Function(int) _unregister;
  late final int id;
  bool _closed = false;

  void _onMessage(Object? message);

  void close() {
    if (_closed) return;
    _closed = true;
    try {
      _unregister(id);
      _attached?.detach(this);
    } finally {
      _port.close();
    }
  }
}

/// 每个请求 isolate 一个端口。队列中只有虚拟机拥有的数据，回执仅用于下载背压。
final class NetworkEventPort extends _NetworkHostPort {
  factory NetworkEventPort.open(FluxdoFfi ffi, NetworkEventHandler onEvent) =>
      NetworkEventPort(
        register: (port) => ffi.fluxdo_net_register_event_port(
          port.nativePort,
          NativeApi.postCObject.cast(),
        ),
        unregister: ffi.fluxdo_net_unregister_event_host,
        acknowledge: ffi.fluxdo_net_ack_event,
        onEvent: onEvent,
        finalizer: _finalizer ??= NativeFinalizer(
          ffi.addresses.fluxdo_net_finalize_event_port,
        ),
      );

  NetworkEventPort({
    required super.register,
    required super.unregister,
    required this._acknowledge,
    required this._onEvent,
    super.finalizer,
  }) : super(keepIsolateAlive: true) {
    if (id == 0) throw StateError('注册网络核心事件宿主失败');
  }

  static NativeFinalizer? _finalizer;
  final void Function(int, int) _acknowledge;
  final NetworkEventHandler _onEvent;

  @override
  void _onMessage(Object? message) {
    if (message case [int request, int kind, int receipt, Uint8List bytes]) {
      try {
        final event = NetCoreEventKind.fromCode(kind);
        if (event != null) _onEvent(request, event, bytes);
      } finally {
        // 包括已取消请求的迟到消息和无法解码的事件。注销时 Rust 已回收剩余许可。
        if (!_closed && receipt != 0) _acknowledge(id, receipt);
      }
    }
  }
}

/// 只接收当前宿主号。日志订阅不能单独阻止后台 isolate 自然退出。
final class NetworkLogPort extends _NetworkHostPort {
  static NetworkLogPort? tryOpen(FluxdoFfi ffi, void Function(int) onReady) {
    final port = NetworkLogPort._(ffi, onReady);
    return port.id == 0 ? null : port;
  }

  NetworkLogPort._(FluxdoFfi ffi, this._onReady)
    : super(
        register: (port) => ffi.fluxdo_net_register_log_port(
          port.nativePort,
          NativeApi.postCObject.cast(),
        ),
        unregister: ffi.fluxdo_net_unregister_log_host,
        keepIsolateAlive: false,
        finalizer: _finalizer ??= NativeFinalizer(
          ffi.addresses.fluxdo_net_finalize_log_port,
        ),
      );

  static NativeFinalizer? _finalizer;
  final void Function(int) _onReady;

  @override
  void _onMessage(Object? message) {
    if (message is int && message == id) _onReady(message);
  }
}
