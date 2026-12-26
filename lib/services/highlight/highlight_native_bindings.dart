import 'dart:convert';
import 'dart:ffi';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

import '../native/fluxdo_core_library.dart';
import '../native/generated/fluxdo_ffi.g.dart';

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
  const HighlightResult({required this.spans, this.detectedLanguage});

  static final HighlightResult empty = HighlightResult(
    spans: HighlightNativeBindings.emptySpans,
  );

  final Uint32List spans;
  final String? detectedLanguage;
}

/// 语法高亮原生 FFI 绑定（每 Isolate 独立实例，共享同一进程内的 Rust 语法集）。
///
/// 不依赖网络核心初始化流程，不绑定日志回调，可在后台 Worker Isolate 中安全加载。
class HighlightNativeBindings {
  HighlightNativeBindings();

  static final Uint32List emptySpans = Uint32List(0);

  late final FluxdoFfi? _ffi = FluxdoCoreLibrary.open(FluxdoModule.highlight);

  bool get isAvailable => _ffi != null;

  /// 预热 Rust 侧预编译语法集与 scope 匹配器。
  void warmUp() => _ffi?.fluxdo_highlight_warmup();

  /// 同步调用 Rust 高亮核心，返回紧凑区间与实际命中的语言显示名。
  HighlightResult highlightWithLanguage(String code, {String? language}) {
    if (code.isEmpty || _ffi == null) return HighlightResult.empty;

    final codeBytes = utf8.encode(code);
    final langBytes = (language != null && language.isNotEmpty)
        ? utf8.encode(language)
        : null;

    return using((arena) {
      final codePtr = arena<Uint8>(codeBytes.length);
      Pointer<Uint8> langPtr = nullptr;
      final outPtr = arena<Pointer<Uint32>>();
      final outLen = arena<Size>();
      final langOutPtr = arena<Pointer<Uint8>>();
      final langOutLen = arena<Size>();
      codePtr.asTypedList(codeBytes.length).setAll(0, codeBytes);
      if (langBytes != null && langBytes.isNotEmpty) {
        langPtr = arena<Uint8>(langBytes.length);
        langPtr.asTypedList(langBytes.length).setAll(0, langBytes);
      }

      final rc = _ffi.fluxdo_highlight_code_ex(
        codePtr,
        codeBytes.length,
        langPtr,
        langBytes?.length ?? 0,
        outPtr,
        outLen,
        langOutPtr,
        langOutLen,
      );
      if (rc != 0) return HighlightResult.empty;

      // 区间数组由 Rust 分配，先登记归还再解码借用的语言名。
      final rawPtr = outPtr.value;
      final len = outLen.value;
      if (rawPtr != nullptr && len > 0) {
        arena.onReleaseAll(() => _ffi.fluxdo_highlight_free(rawPtr, len));
      }

      String? detectedLanguage;
      final rawLangPtr = langOutPtr.value;
      final rawLangLen = langOutLen.value;
      if (rawLangPtr != nullptr && rawLangLen > 0) {
        detectedLanguage = utf8.decode(
          rawLangPtr.asTypedList(rawLangLen),
          allowMalformed: true,
        );
      }

      return HighlightResult(
        spans: rawPtr == nullptr || len == 0
            ? emptySpans
            : Uint32List.fromList(rawPtr.asTypedList(len)),
        detectedLanguage: detectedLanguage,
      );
    });
  }

  /// 同步调用 Rust 高亮核心，返回扁平 `[utf16Start, utf16Len, slotId, ...]`。
  Uint32List highlight(String code, {String? language}) =>
      highlightWithLanguage(code, language: language).spans;
}
