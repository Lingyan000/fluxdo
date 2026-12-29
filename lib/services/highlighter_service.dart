import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../theme/app_colors.dart';
import 'highlight/highlight_native_bindings.dart';

export 'highlight/highlight_native_bindings.dart'
    show HighlightResult, HighlightSlot;

/// 持久化后台高亮 Worker（每个 Worker 持有独立 Isolate，共享进程内 Rust 语法集）。
class _HighlightWorker {
  SendPort? _sendPort;
  Completer<void>? _readyCompleter;
  final bool warmUpOnStart;

  _HighlightWorker({required this.warmUpOnStart});

  Future<void> ensureInitialized() async {
    if (_sendPort != null) return;
    if (_readyCompleter != null) return _readyCompleter!.future;

    final completer = Completer<void>();
    _readyCompleter = completer;

    final receivePort = ReceivePort();
    try {
      await Isolate.spawn(_isolateMain, (receivePort.sendPort, warmUpOnStart));
      final port = await receivePort.first as SendPort;
      if (identical(_readyCompleter, completer)) {
        _sendPort = port;
      } else {
        // 启动过程中已关闭，不能用迟到的端口覆盖新 Worker。
        port.send(null);
      }
      completer.complete();
    } catch (e, st) {
      if (identical(_readyCompleter, completer)) _readyCompleter = null;
      completer.completeError(e, st);
      return completer.future;
    } finally {
      receivePort.close();
    }
  }

  static void _isolateMain((SendPort, bool) args) {
    final (mainSendPort, warmUpOnStart) = args;
    final receivePort = ReceivePort();
    mainSendPort.send(receivePort.sendPort);

    final bindings = HighlightNativeBindings();
    if (warmUpOnStart) {
      bindings.warmUp();
    }

    receivePort.listen((message) {
      if (message == null) {
        receivePort.close();
        Isolate.exit();
      }
      if (message is (String, String?, SendPort)) {
        final (code, language, replyPort) = message;
        final result = bindings.highlightWithLanguage(code, language: language);
        final payload = result.spans.isEmpty
            ? null
            : TransferableTypedData.fromList([result.spans]);
        // 零拷贝跨 Isolate 传递原始字节缓冲 + 实际命中的语言显示名。
        replyPort.send((payload, result.detectedLanguage));
      }
    });
  }

  Future<HighlightResult> highlight(String code, String? language) async {
    await ensureInitialized();
    final port = _sendPort;
    if (port == null) return HighlightResult.empty;

    final receivePort = ReceivePort();
    try {
      port.send((code, language, receivePort.sendPort));
      final reply = await receivePort.first;
      if (reply is (TransferableTypedData?, String?)) {
        final (data, detectedLanguage) = reply;
        return HighlightResult(
          spans: data != null
              ? data.materialize().asUint32List()
              : HighlightNativeBindings.emptySpans,
          detectedLanguage: detectedLanguage,
        );
      }
      return HighlightResult.empty;
    } finally {
      receivePort.close();
    }
  }

  void shutdown() {
    // 已提交的任务先复制结果并归还 Rust 内存，再按消息顺序退出。
    _sendPort?.send(null);
    _sendPort = null;
    _readyCompleter = null;
  }
}

/// 并发高亮 Worker 池（2 个常驻轻量 Isolate 轮询派发，避免单大块阻塞视口小块）。
class _HighlightWorkerPool {
  static const int _workerCount = 2;

  final List<_HighlightWorker> _workers = List.generate(
    _workerCount,
    (index) => _HighlightWorker(warmUpOnStart: index == 0),
    growable: false,
  );
  int _nextIndex = 0;

  Future<void> warmUp() => _workers[0].ensureInitialized();

  Future<HighlightResult> highlight(String code, String? language) {
    final worker = _workers[_nextIndex];
    _nextIndex = (_nextIndex + 1) % _workers.length;
    return worker.highlight(code, language);
  }

  void shutdown() {
    for (final worker in _workers) {
      worker.shutdown();
    }
  }
}

/// LRU 缓存键：按语言与完整源码相等性判重，避免 hashCode 碰撞。
@immutable
class _CacheKey {
  final String code;
  final String language;

  const _CacheKey(this.code, this.language);

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is _CacheKey && language == other.language && code == other.code;

  @override
  int get hashCode => Object.hash(language, code);
}

/// 单例语法高亮服务（基于 Rust `syntect` + `two-face` FFI）。
class HighlighterService {
  static HighlighterService? _instance;

  final _HighlightWorkerPool _pool = _HighlightWorkerPool();

  /// LRU 缓存（紧凑 `Uint32List` 内存占用极小，缓存 128 块）。
  final LinkedHashMap<_CacheKey, HighlightResult> _cache = LinkedHashMap();
  static const int _maxCacheSize = 128;

  /// 在途请求去重：同一段代码同时进入视口时只分词一次。
  final Map<_CacheKey, Future<HighlightResult>> _inFlight = {};

  /// 按主题 `syntax` Map 引用缓存定长语义槽样式数组，切换主题零重新分词。
  final Map<Map<String, TextStyle>, List<TextStyle?>> _slotTableCache =
      Map.identity();

  /// 单次高亮最大源码长度（与 Rust `MAX_CODE_BYTES` 对齐）。
  static const int maxHighlightLength = 200000;

  /// 是否跳过高亮：空代码、超长文本或显式声明为纯文本时直接短路，省去跨线程往返。
  bool shouldSkipHighlight(String code, String? language) {
    if (code.isEmpty || code.length > maxHighlightLength) return true;
    final token = _leadingLanguageToken(language);
    return token == 'plaintext' ||
        token == 'plain' ||
        token == 'text' ||
        token == 'txt' ||
        token == 'nohighlight' ||
        token == 'none';
  }

  static String _leadingLanguageToken(String? language) {
    if (language == null) return '';
    final trimmed = language.trim();
    if (trimmed.isEmpty) return '';
    final space = trimmed.indexOf(RegExp(r'\s'));
    final first = space < 0 ? trimmed : trimmed.substring(0, space);
    var lower = first.toLowerCase();
    if (lower.startsWith('lang-')) {
      lower = lower.substring(5);
    } else if (lower.startsWith('language-')) {
      lower = lower.substring(9);
    }
    return lower;
  }

  /// 代码等宽样式：字族名与字体目录里的 Fira Code 一致，下载后自动生效，
  /// 未下载时回退系统等宽字体（不再运行时从外网拉取字体）。
  static const TextStyle _firaCodeStyle = TextStyle(
    fontFamily: 'FiraCode',
    fontFamilyFallback: ['monospace', 'Menlo', 'Courier'],
    fontSize: 13,
    height: 1.5,
  );

  HighlighterService._();

  static HighlighterService get instance {
    _instance ??= HighlighterService._();
    return _instance!;
  }

  /// 后台预热 Worker Isolate 与 Rust 预编译语法集。
  Future<void> initialize() => _pool.warmUp();

  /// 获取代码默认等宽样式。
  TextStyle get firaCodeStyle => _firaCodeStyle;

  _CacheKey _cacheKey(String code, String? language) =>
      _CacheKey(code, _leadingLanguageToken(language));

  /// 同步命中完整高亮缓存（含区间与识别出的语言名），命中时首帧直出、无闪烁。
  HighlightResult? getCachedResult(String code, {String? language}) {
    if (shouldSkipHighlight(code, language)) {
      return HighlightResult.empty;
    }
    final key = _cacheKey(code, language);
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
    }
    return cached;
  }

  /// 同步命中 LRU 缓存区间。
  Uint32List? getCachedSpans(String code, {String? language}) =>
      getCachedResult(code, language: language)?.spans;

  void _addToCache(_CacheKey key, HighlightResult result) {
    _cache.remove(key);
    if (_cache.length >= _maxCacheSize) {
      _cache.remove(_cache.keys.first);
    }
    _cache[key] = result;
  }

  /// 异步获取完整高亮结果（区间 + 实际识别语言显示名）。
  Future<HighlightResult> highlightResultAsync(
    String code, {
    String? language,
  }) {
    if (shouldSkipHighlight(code, language)) {
      return Future.value(HighlightResult.empty);
    }

    final key = _cacheKey(code, language);
    final cached = _cache.remove(key);
    if (cached != null) {
      _cache[key] = cached;
      return Future.value(cached);
    }

    final existing = _inFlight[key];
    if (existing != null) return existing;

    final future = _pool
        .highlight(code, language)
        .then((result) {
          _addToCache(key, result);
          return result;
        })
        .whenComplete(() {
          _inFlight.remove(key);
        });
    _inFlight[key] = future;
    return future;
  }

  /// 异步获取高亮区间 `[utf16Start, utf16Len, slotId, ...]`。
  Future<Uint32List> highlightAsync(String code, {String? language}) =>
      highlightResultAsync(code, language: language).then((r) => r.spans);

  /// 将语义高亮表折叠为按 [HighlightSlot] 下标索引的定长数组（按主题 Map 引用缓存）。
  List<TextStyle?> slotStylesFor(Map<String, TextStyle> syntax) {
    final existing = _slotTableCache[syntax];
    if (existing != null) return existing;

    if (_slotTableCache.length >= 16) {
      _slotTableCache.clear();
    }
    final table = List<TextStyle?>.filled(HighlightSlot.count, null);
    table[HighlightSlot.keyword] = syntax['keyword'];
    table[HighlightSlot.type] = syntax['title.class_'] ?? syntax['type'];
    table[HighlightSlot.builtin] = syntax['built_in'] ?? syntax['type'];
    table[HighlightSlot.function] =
        syntax['title.function_'] ?? syntax['title'];
    table[HighlightSlot.string] = syntax['string'];
    table[HighlightSlot.number] = syntax['number'] ?? syntax['literal'];
    table[HighlightSlot.comment] = syntax['comment'];
    table[HighlightSlot.attr] = syntax['attr'] ?? syntax['attribute'];
    table[HighlightSlot.tag] = syntax['name'] ?? syntax['selector-tag'];
    table[HighlightSlot.section] = syntax['section'];
    table[HighlightSlot.emphasis] = syntax['emphasis'];
    table[HighlightSlot.strong] = syntax['strong'];
    table[HighlightSlot.addition] = syntax['addition'];
    table[HighlightSlot.deletion] = syntax['deletion'];

    _slotTableCache[syntax] = table;
    return table;
  }

  /// 将紧凑 UTF-16 区间 `[start, len, slot, ...]` 组装为扁平 [TextSpan]。
  ///
  /// 仅做一次线性切片与定长数组查表，输出纯文本严格与 [code] 1:1 对齐。
  TextSpan spansToTextSpan(
    String code,
    Uint32List spans, {
    required Map<String, TextStyle> syntax,
    TextStyle? baseStyle,
  }) {
    final base = baseStyle ?? firaCodeStyle;
    if (spans.isEmpty || code.isEmpty) {
      return TextSpan(text: code, style: base);
    }

    final slots = slotStylesFor(syntax);
    final codeLen = code.length;
    final children = <InlineSpan>[];
    var cursor = 0;

    for (var i = 0; i + 2 < spans.length; i += 3) {
      final start = spans[i];
      final len = spans[i + 1];
      final slot = spans[i + 2];
      if (len == 0 || start < cursor || start >= codeLen) continue;
      final end = start + len > codeLen ? codeLen : start + len;
      if (end <= start) continue;

      if (start > cursor) {
        children.add(TextSpan(text: code.substring(cursor, start)));
      }
      final style = slot < slots.length ? slots[slot] : null;
      children.add(TextSpan(text: code.substring(start, end), style: style));
      cursor = end;
    }

    if (cursor < codeLen) {
      children.add(TextSpan(text: code.substring(cursor)));
    }
    if (children.isEmpty) {
      return TextSpan(text: code, style: base);
    }
    return TextSpan(style: base, children: children);
  }

  /// 构建高亮代码块 Widget。
  Widget buildHighlightView(
    String code, {
    String? language,
    Color? backgroundColor,
    EdgeInsets padding = const EdgeInsets.all(12),
    TextStyle? textStyle,
    bool showLineNumbers = false,
  }) {
    return HighlightCodeBlock(
      code: code,
      language: language,
      backgroundColor: backgroundColor,
      padding: padding,
      textStyle: textStyle,
      showLineNumbers: showLineNumbers,
    );
  }
}

/// 异步高亮代码块组件（用于 GitHub Onebox 与 Mermaid 源码态）。
class HighlightCodeBlock extends StatefulWidget {
  final String code;
  final String? language;
  final Color? backgroundColor;
  final EdgeInsets padding;
  final TextStyle? textStyle;
  final bool showLineNumbers;

  const HighlightCodeBlock({
    super.key,
    required this.code,
    this.language,
    this.backgroundColor,
    this.padding = const EdgeInsets.all(12),
    this.textStyle,
    this.showLineNumbers = false,
  });

  @override
  State<HighlightCodeBlock> createState() => _HighlightCodeBlockState();
}

class _HighlightCodeBlockState extends State<HighlightCodeBlock> {
  Uint32List? _spans;
  TextSpan? _cachedTextSpan;
  Map<String, TextStyle>? _cachedSyntax;
  TextStyle? _cachedBaseStyle;

  @override
  void initState() {
    super.initState();
    _initOrLoad();
  }

  @override
  void didUpdateWidget(HighlightCodeBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.code != widget.code ||
        oldWidget.language != widget.language) {
      _cachedTextSpan = null;
      _initOrLoad();
    }
  }

  void _initOrLoad() {
    final cached = HighlighterService.instance.getCachedSpans(
      widget.code,
      language: widget.language,
    );
    if (cached != null) {
      _spans = cached;
      return;
    }
    _spans = null;
    unawaited(_loadHighlight());
  }

  Future<void> _loadHighlight() async {
    final code = widget.code;
    final language = widget.language;
    try {
      final spans = await HighlighterService.instance.highlightAsync(
        code,
        language: language,
      );
      if (mounted && widget.code == code && widget.language == language) {
        setState(() {
          _spans = spans;
          _cachedTextSpan = null;
        });
      }
    } catch (_) {
      // 高亮失败，保持显示纯文本
    }
  }

  @override
  Widget build(BuildContext context) {
    final baseStyle =
        widget.textStyle ?? HighlighterService.instance.firaCodeStyle;
    final syntax = context.appColors.syntax;

    final spans = _spans;
    final TextSpan textSpan;
    if (spans == null || spans.isEmpty) {
      textSpan = TextSpan(text: widget.code, style: baseStyle);
    } else {
      if (_cachedTextSpan == null ||
          !identical(_cachedSyntax, syntax) ||
          _cachedBaseStyle != baseStyle) {
        _cachedTextSpan = HighlighterService.instance.spansToTextSpan(
          widget.code,
          spans,
          syntax: syntax,
          baseStyle: baseStyle,
        );
        _cachedSyntax = syntax;
        _cachedBaseStyle = baseStyle;
      }
      textSpan = _cachedTextSpan!;
    }

    return Container(
      color: widget.backgroundColor,
      padding: widget.padding,
      child: FluxSelectableText.rich(textSpan),
    );
  }
}
