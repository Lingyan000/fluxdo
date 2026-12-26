import 'dart:convert';
import 'dart:ffi' as ffi;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';

import 'native/fluxdo_core_library.dart';

final _bindings =
    FluxdoCoreLibrary.open(
      FluxdoModule.graphviz,
      onError: (error) => throw StateError(error),
    ) ??
    (throw StateError('原生核心缺少 Graphviz'));

/// 原生句柄由发起方持有，后台 isolate 只借用。取消仅置位，绝不提前释放结果。
Future<String> layoutGraphviz(
  String source,
  String engine,
  Future<void> cancelled,
) async {
  final task = _bindings.fluxdo_graphviz_new();
  if (task == ffi.nullptr) throw StateError('未能创建 Graphviz 任务');
  var active = true;
  try {
    cancelled.then((_) {
      if (active) _bindings.fluxdo_graphviz_cancel(task);
    });
    return await compute(_renderSvg, (
      task.address,
      source,
      engine,
    ), debugLabel: 'Graphviz');
  } finally {
    active = false;
    _bindings.fluxdo_graphviz_free(task);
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
  final status = _bindings.fluxdo_graphviz_render(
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
