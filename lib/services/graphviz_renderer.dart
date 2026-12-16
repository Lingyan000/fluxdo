import 'dart:convert';
import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'native/fluxdo_core_library.dart';

typedef _Task = ffi.Pointer<ffi.Void>;
typedef _RenderNative = ffi.Int32 Function(
  _Task,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Uint8>,
  ffi.Size,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
  ffi.Pointer<ffi.Size>,
);
typedef _RenderDart = int Function(
  _Task,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Uint8>,
  int,
  ffi.Pointer<ffi.Pointer<ffi.Uint8>>,
  ffi.Pointer<ffi.Size>,
);

class _GraphvizBindings {
  _GraphvizBindings(ffi.DynamicLibrary lib)
    : create = lib.lookupFunction<_Task Function(), _Task Function()>(
        'fluxdo_graphviz_new',
      ),
      cancel = lib
          .lookupFunction<ffi.Void Function(_Task), void Function(_Task)>(
            'fluxdo_graphviz_cancel',
          ),
      free = lib.lookupFunction<ffi.Void Function(_Task), void Function(_Task)>(
        'fluxdo_graphviz_free',
      ),
      render = lib.lookupFunction<_RenderNative, _RenderDart>(
        'fluxdo_graphviz_render',
      );

  final _Task Function() create;
  final void Function(_Task) cancel;
  final void Function(_Task) free;
  final _RenderDart render;

  static final instance = _GraphvizBindings(
    FluxdoCoreLibrary.open(requiredSymbol: 'fluxdo_graphviz_render') ??
        (throw StateError('原生核心缺少 Graphviz')),
  );
}

/// 原生句柄由发起方持有，后台 isolate 只借用。取消仅置位，绝不提前释放结果。
Future<String> layoutGraphviz(
  String source,
  String engine,
  Future<void> cancelled,
) async {
  final bindings = _GraphvizBindings.instance;
  final task = bindings.create();
  var active = true;
  cancelled.then((_) {
    if (active) bindings.cancel(task);
  });
  try {
    return await compute(_renderSvg, (
      task.address,
      source,
      engine,
    ), debugLabel: 'Graphviz');
  } finally {
    active = false;
    bindings.free(task);
  }
}

String _renderSvg((int, String, String) job) => using((arena) {
  final (address, source, engine) = job;
  final bytes = utf8.encode(source);
  final name = utf8.encode(engine);
  final input = arena<ffi.Uint8>(bytes.length);
  final layout = arena<ffi.Uint8>(name.length);
  input.asTypedList(bytes.length).setAll(0, bytes);
  layout.asTypedList(name.length).setAll(0, name);
  final out = arena<ffi.Pointer<ffi.Uint8>>();
  final len = arena<ffi.Size>();
  final status = _GraphvizBindings.instance.render(
    ffi.Pointer.fromAddress(address),
    input,
    bytes.length,
    layout,
    name.length,
    out,
    len,
  );
  if (status < 0 || out.value == ffi.nullptr) {
    throw StateError('Graphviz 排版失败');
  }
  final result = utf8.decode(out.value.asTypedList(len.value));
  if (status != 0) throw FormatException(result);
  return result;
});
