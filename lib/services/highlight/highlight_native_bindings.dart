import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../native/fluxdo_core_library.dart';

/// 语义色槽编号，与 `core/highlight_core/src/lib.rs` 中 `HighlightSlot` 严格一一对应。
abstract final class HighlightSlot {
  static const int plain = 0;
  static const int keyword = 1;
  static const int type = 2;
  static const int builtin = 3;
  static const int function = 4;
  static const int string = 5;
  static const int number = 6;
  static const int comment = 7;
  static const int attr = 8;
  static const int tag = 9;
  static const int section = 10;
  static const int emphasis = 11;
  static const int strong = 12;
  static const int addition = 13;
  static const int deletion = 14;
  static const int count = 15;
}

/// 单次高亮的完整结果：紧凑 UTF-16 区间数组 + Rust 侧实际命中的语言显示名。
class HighlightResult {
  const HighlightResult({
    required this.spans,
    this.detectedLanguage,
  });

  static final HighlightResult empty = HighlightResult(
    spans: HighlightNativeBindings.emptySpans,
  );

  final Uint32List spans;
  final String? detectedLanguage;
}

typedef _HighlightWarmupNative = Void Function();
typedef _HighlightWarmupDart = void Function();

typedef _HighlightCodeNative = Int32 Function(
  Pointer<Uint8> codePtr,
  Size codeLen,
  Pointer<Uint8> langPtr,
  Size langLen,
  Pointer<Pointer<Uint32>> outPtr,
  Pointer<Size> outLen,
);
typedef _HighlightCodeDart = int Function(
  Pointer<Uint8> codePtr,
  int codeLen,
  Pointer<Uint8> langPtr,
  int langLen,
  Pointer<Pointer<Uint32>> outPtr,
  Pointer<Size> outLen,
);

typedef _HighlightCodeExNative = Int32 Function(
  Pointer<Uint8> codePtr,
  Size codeLen,
  Pointer<Uint8> langPtr,
  Size langLen,
  Pointer<Pointer<Uint32>> outPtr,
  Pointer<Size> outLen,
  Pointer<Pointer<Uint8>> langOutPtr,
  Pointer<Size> langOutLen,
);
typedef _HighlightCodeExDart = int Function(
  Pointer<Uint8> codePtr,
  int codeLen,
  Pointer<Uint8> langPtr,
  int langLen,
  Pointer<Pointer<Uint32>> outPtr,
  Pointer<Size> outLen,
  Pointer<Pointer<Uint8>> langOutPtr,
  Pointer<Size> langOutLen,
);

typedef _HighlightFreeNative = Void Function(Pointer<Uint32> ptr, Size len);
typedef _HighlightFreeDart = void Function(Pointer<Uint32> ptr, int len);

/// 语法高亮原生 FFI 绑定（每 Isolate 独立实例，共享同一进程内的 Rust 语法集）。
///
/// 不依赖网络核心初始化流程，不绑定日志回调，可在后台 Worker Isolate 中安全加载。
class HighlightNativeBindings {
  HighlightNativeBindings();

  static final Uint32List emptySpans = Uint32List(0);

  bool _attempted = false;
  bool _initialized = false;

  late final _HighlightWarmupDart _warmup;
  late final _HighlightCodeDart _highlightCode;
  _HighlightCodeExDart? _highlightCodeEx;
  late final _HighlightFreeDart _highlightFree;

  bool get isAvailable => _initialized || initialize();

  bool initialize() {
    if (_initialized) return true;
    if (_attempted) return false;
    _attempted = true;

    final lib = FluxdoCoreLibrary.open(requiredSymbol: 'fluxdo_highlight_code');
    if (lib == null) return false;

    try {
      if (!lib.providesSymbol('fluxdo_highlight_free') ||
          !lib.providesSymbol('fluxdo_highlight_warmup')) {
        return false;
      }
      _warmup = lib.lookupFunction<_HighlightWarmupNative, _HighlightWarmupDart>(
        'fluxdo_highlight_warmup',
      );
      _highlightCode =
          lib.lookupFunction<_HighlightCodeNative, _HighlightCodeDart>(
            'fluxdo_highlight_code',
          );
      if (lib.providesSymbol('fluxdo_highlight_code_ex')) {
        _highlightCodeEx =
            lib.lookupFunction<_HighlightCodeExNative, _HighlightCodeExDart>(
              'fluxdo_highlight_code_ex',
            );
      }
      _highlightFree =
          lib.lookupFunction<_HighlightFreeNative, _HighlightFreeDart>(
            'fluxdo_highlight_free',
          );
      _initialized = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  /// 预热 Rust 侧预编译语法集与 scope 匹配器。
  void warmUp() {
    if (!isAvailable) return;
    _warmup();
  }

  /// 同步调用 Rust 高亮核心，返回紧凑区间与实际命中的语言显示名。
  HighlightResult highlightWithLanguage(String code, {String? language}) {
    if (code.isEmpty || !isAvailable) return HighlightResult.empty;

    final codeBytes = utf8.encode(code);
    final langBytes =
        (language != null && language.isNotEmpty) ? utf8.encode(language) : null;

    final codePtr = malloc<Uint8>(codeBytes.length);
    Pointer<Uint8> langPtr = nullptr;
    final outPtr = calloc<Pointer<Uint32>>();
    final outLen = calloc<Size>();
    final langOutPtr = calloc<Pointer<Uint8>>();
    final langOutLen = calloc<Size>();

    try {
      codePtr.asTypedList(codeBytes.length).setAll(0, codeBytes);
      if (langBytes != null && langBytes.isNotEmpty) {
        langPtr = malloc<Uint8>(langBytes.length);
        langPtr.asTypedList(langBytes.length).setAll(0, langBytes);
      }

      final ex = _highlightCodeEx;
      final rc = ex != null
          ? ex(
              codePtr,
              codeBytes.length,
              langPtr,
              langBytes?.length ?? 0,
              outPtr,
              outLen,
              langOutPtr,
              langOutLen,
            )
          : _highlightCode(
              codePtr,
              codeBytes.length,
              langPtr,
              langBytes?.length ?? 0,
              outPtr,
              outLen,
            );
      if (rc != 0) return HighlightResult.empty;

      String? detectedLanguage;
      final rawLangPtr = langOutPtr.value;
      final rawLangLen = langOutLen.value;
      if (rawLangPtr != nullptr && rawLangLen > 0) {
        detectedLanguage = utf8.decode(
          rawLangPtr.asTypedList(rawLangLen),
          allowMalformed: true,
        );
      }

      final rawPtr = outPtr.value;
      final len = outLen.value;
      if (rawPtr == nullptr || len == 0) {
        return HighlightResult(
          spans: emptySpans,
          detectedLanguage: detectedLanguage,
        );
      }

      try {
        // 一次性整块拷贝到 Dart Uint32List，随即归还 Rust 侧堆内存。
        final spans = Uint32List.fromList(rawPtr.asTypedList(len));
        return HighlightResult(
          spans: spans,
          detectedLanguage: detectedLanguage,
        );
      } finally {
        _highlightFree(rawPtr, len);
      }
    } finally {
      malloc.free(codePtr);
      if (langPtr != nullptr) malloc.free(langPtr);
      calloc.free(outPtr);
      calloc.free(outLen);
      calloc.free(langOutPtr);
      calloc.free(langOutLen);
    }
  }

  /// 同步调用 Rust 高亮核心，返回扁平 `[utf16Start, utf16Len, slotId, ...]`。
  Uint32List highlight(String code, {String? language}) =>
      highlightWithLanguage(code, language: language).spans;
}
