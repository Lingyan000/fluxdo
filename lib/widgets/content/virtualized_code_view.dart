import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show BlockTextGeometry;
import 'package:material_ui/material_ui.dart';

import '../../services/highlighter_service.dart';

/// 源码行索引：一次 `O(n)` 线性扫描建出每行 UTF-16 区间、估算列宽与最宽候选行。
///
/// 保证在非换行与自动换行模式下均可按需虚拟化排版，同时精确给出总高度与任意偏移的行号定位。
class CodeLineIndex {
  CodeLineIndex._({
    required this.lineStarts,
    required this.lineEnds,
    required this.lineCols,
    required this.widestLineCandidates,
  });

  final Int32List lineStarts;
  final Int32List lineEnds;

  /// 每行估算视觉列宽（ASCII 计 1、宽字符计 2、Tab 计 4），用于换行快速路径判重。
  final Int32List lineCols;

  /// 估算视觉列宽最大的前若干行索引（最多 3 行，覆盖纯 ASCII 与含宽字符行）。
  final List<int> widestLineCandidates;

  int get lineCount => lineStarts.length;

  /// 构建源码行索引（保留精确 UTF-16 偏移，兼容 `\n` 与 `\r\n`）。
  factory CodeLineIndex.build(String code) {
    final len = code.length;
    var lines = 1;
    for (var i = 0; i < len; i++) {
      if (code.codeUnitAt(i) == 0x0A) lines++;
    }

    final starts = Int32List(lines);
    final ends = Int32List(lines);
    final cols = Int32List(lines);

    // 记录视觉列宽 Top-3 行，避免混排 CJK/ASCII 时单候选估计偏差。
    var top0Idx = 0;
    var top0Col = -1;
    var top1Idx = -1;
    var top1Col = -1;
    var top2Idx = -1;
    var top2Col = -1;

    void recordCandidate(int lineIdx, int colWidth) {
      if (colWidth > top0Col) {
        top2Idx = top1Idx;
        top2Col = top1Col;
        top1Idx = top0Idx;
        top1Col = top0Col;
        top0Idx = lineIdx;
        top0Col = colWidth;
      } else if (colWidth > top1Col) {
        top2Idx = top1Idx;
        top2Col = top1Col;
        top1Idx = lineIdx;
        top1Col = colWidth;
      } else if (colWidth > top2Col) {
        top2Idx = lineIdx;
        top2Col = colWidth;
      }
    }

    var line = 0;
    var lineStart = 0;
    var col = 0;

    for (var i = 0; i < len; i++) {
      final cu = code.codeUnitAt(i);
      if (cu == 0x0A) {
        var lineEnd = i;
        if (lineEnd > lineStart && code.codeUnitAt(lineEnd - 1) == 0x0D) {
          lineEnd--;
        }
        starts[line] = lineStart;
        ends[line] = lineEnd;
        cols[line] = col;
        recordCandidate(line, col);
        line++;
        lineStart = i + 1;
        col = 0;
      } else if (cu == 0x0D) {
        // 紧邻 `\n` 的 `\r` 不计入列宽
      } else if (cu == 0x09) {
        col += 4;
      } else if (cu >= 0x1100) {
        col += 2;
      } else {
        col += 1;
      }
    }

    starts[line] = lineStart;
    ends[line] = len;
    cols[line] = col;
    recordCandidate(line, col);

    final candidates = <int>[top0Idx];
    if (top1Idx >= 0 && top1Idx != top0Idx) candidates.add(top1Idx);
    if (top2Idx >= 0 && top2Idx != top0Idx && top2Idx != top1Idx) {
      candidates.add(top2Idx);
    }

    return CodeLineIndex._(
      lineStarts: starts,
      lineEnds: ends,
      lineCols: cols,
      widestLineCandidates: List.unmodifiable(candidates),
    );
  }

  /// 二分查找包含 UTF-16 偏移 [offset] 的行号（`0..lineCount-1`）。
  int lineForOffset(int offset) {
    var lo = 0;
    var hi = lineStarts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (lineStarts[mid] <= offset) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// 在换行前缀和表 [lineTops]（长度 `lineCount + 1`）中二分查找纵坐标 [y] 对应的逻辑行号。
  static int lineForY(Float64List lineTops, double y) {
    final count = lineTops.length - 1;
    if (count <= 1 || y <= 0) return 0;
    if (y >= lineTops[count]) return count - 1;
    var lo = 0;
    var hi = count - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (lineTops[mid] <= y) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  /// 为紧凑高亮区间 `spans` 建立每行首个可能相交的 span 游标（`O(lines + spans)`）。
  ///
  /// 正确处理跨多行的高亮区间（如多行注释与多行字符串）。
  Int32List buildLineSpanIndex(Uint32List spans) {
    final result = Int32List(lineCount);
    final spanLen = spans.length;
    var k = 0;
    for (var i = 0; i < lineCount; i++) {
      final start = lineStarts[i];
      while (k + 2 < spanLen && spans[k] + spans[k + 1] <= start) {
        k += 3;
      }
      result[i] = k;
    }
    return result;
  }

  /// 计算自动换行模式下每个逻辑行的精确纵坐标前缀和（长度 `lineCount + 1`）。
  ///
  /// 短行（`lineCols[i] * charWidth < wrapWidth * 0.72`）走 `O(1)` 快速路径不建
  /// `ui.Paragraph`；仅可能折行的长行精确测量折行高度，让行号精准对齐逻辑行首行。
  Float64List computeWrapLineTops(
    String code, {
    required double wrapWidth,
    required double lineHeight,
    required double charWidth,
    required TextStyle baseStyle,
    required TextScaler textScaler,
  }) {
    final count = lineCount;
    final tops = Float64List(count + 1);
    if (count == 0 || wrapWidth <= 0) return tops;

    final safeSingleLinePx = wrapWidth * 0.72;
    const maxExactMeasurements = 600;

    ui.ParagraphStyle? wrapStyle;
    ui.TextStyle? baseUiStyle;
    var measuredLongLines = 0;

    for (var i = 0; i < count; i++) {
      final start = lineStarts[i];
      final end = lineEnds[i];
      double h = lineHeight;

      if (start < end && lineCols[i] * charWidth >= safeSingleLinePx) {
        if (measuredLongLines < maxExactMeasurements) {
          wrapStyle ??= VirtualizedCodeMetrics.buildParagraphStyle(
            baseStyle,
            textScaler,
            softWrap: true,
          );
          baseUiStyle ??= baseStyle.getTextStyle(textScaler: textScaler);
          final builder = ui.ParagraphBuilder(wrapStyle);
          builder.pushStyle(baseUiStyle);
          builder.addText(code.substring(start, end));
          builder.pop();
          final p = builder.build()
            ..layout(ui.ParagraphConstraints(width: wrapWidth));
          final visualLines = math.max(1, (p.height / lineHeight).round());
          p.dispose();
          h = visualLines * lineHeight;
          measuredLongLines++;
        } else {
          final estLines = math.max(
            1,
            (lineCols[i] * charWidth / wrapWidth).ceil(),
          );
          h = estLines * lineHeight;
        }
      }

      tops[i + 1] = tops[i] + h;
    }
    return tops;
  }
}

/// 代码与行号共用的统一行高/字宽测量（强制 `forceStrutHeight` 消除 CJK/Emoji 错行）。
class VirtualizedCodeMetrics {
  VirtualizedCodeMetrics._();

  static final Map<Object, ({double lineHeight, double charWidth})> _cache = {};

  /// 构造等高 `ui.ParagraphStyle`（`softWrap == false` 时限单行，`true` 时允许折行）。
  static ui.ParagraphStyle buildParagraphStyle(
    TextStyle baseStyle,
    TextScaler textScaler, {
    TextAlign textAlign = TextAlign.left,
    bool softWrap = false,
  }) {
    final fontSize = baseStyle.fontSize ?? 13.0;
    final scaledFontSize = textScaler.scale(fontSize);
    return ui.ParagraphStyle(
      textAlign: textAlign,
      textDirection: TextDirection.ltr,
      maxLines: softWrap ? null : 1,
      fontFamily: baseStyle.fontFamily,
      fontSize: scaledFontSize,
      height: baseStyle.height,
      strutStyle: ui.StrutStyle(
        fontFamily: baseStyle.fontFamily,
        fontFamilyFallback: baseStyle.fontFamilyFallback,
        fontSize: scaledFontSize,
        height: baseStyle.height,
        forceStrutHeight: true,
      ),
    );
  }

  static ({double lineHeight, double charWidth}) _measure(
    TextStyle baseStyle,
    TextScaler textScaler,
  ) {
    final fontSize = baseStyle.fontSize ?? 13.0;
    final scaledFontSize = textScaler.scale(fontSize);
    final key = Object.hash(
      baseStyle.fontFamily,
      baseStyle.height,
      scaledFontSize,
    );
    final cached = _cache[key];
    if (cached != null) return cached;

    final builder = ui.ParagraphBuilder(
      buildParagraphStyle(baseStyle, textScaler),
    );
    builder.pushStyle(baseStyle.getTextStyle(textScaler: textScaler));
    builder.addText('M');
    builder.pop();
    final paragraph = builder.build()
      ..layout(const ui.ParagraphConstraints(width: double.infinity));
    final h = paragraph.height;
    final w = paragraph.maxIntrinsicWidth;
    paragraph.dispose();

    final resolved = (
      lineHeight: h > 0 ? h : scaledFontSize * (baseStyle.height ?? 1.5),
      charWidth: w > 0 ? w : scaledFontSize * 0.62,
    );
    if (_cache.length >= 32) _cache.clear();
    _cache[key] = resolved;
    return resolved;
  }

  /// 测量在给定字体样式与系统缩放下的精确单行高度（结果按样式签名缓存）。
  static double measureLineHeight(TextStyle baseStyle, TextScaler textScaler) =>
      _measure(baseStyle, textScaler).lineHeight;

  /// 测量单等宽字符宽度，用于自动换行时的短行快速路径判定。
  static double measureCharWidth(TextStyle baseStyle, TextScaler textScaler) =>
      _measure(baseStyle, textScaler).charWidth;
}

typedef ViewportBoxGetter = RenderBox? Function();

/// 虚拟化直绘代码视图（实现 `BlockTextGeometry`，保留完整字符级选区）。
///
/// 无论非换行还是自动换行模式，均仅对视口可见行 + 上下缓冲行按需构建并缓存
/// 单行 `ui.Paragraph`，避免整块 `RenderParagraph` 同步全量排版导致滚动掉帧。
class VirtualizedCodeView extends StatelessWidget {
  const VirtualizedCodeView({
    super.key,
    required this.code,
    required this.lineIndex,
    required this.spans,
    required this.syntax,
    required this.baseStyle,
    required this.lineHeight,
    this.minWidth = 0.0,
    this.wrapWidth,
    this.wrapLineTops,
  });

  final String code;
  final CodeLineIndex lineIndex;
  final Uint32List? spans;
  final Map<String, TextStyle> syntax;
  final TextStyle baseStyle;
  final double lineHeight;
  final double minWidth;

  /// 非 null 时启用自动换行，并将每行排版约束在该宽度内。
  final double? wrapWidth;

  /// 自动换行模式下与 [VirtualizedLineNumberGutter] 共用的逻辑行纵坐标前缀和。
  final Float64List? wrapLineTops;

  @override
  Widget build(BuildContext context) {
    final verticalScrollable = Scrollable.maybeOf(context, axis: Axis.vertical);
    final textScaler = MediaQuery.textScalerOf(context);
    return _VirtualizedCodeLeaf(
      code: code,
      lineIndex: lineIndex,
      spans: spans,
      syntax: syntax,
      baseStyle: baseStyle,
      lineHeight: lineHeight,
      minWidth: minWidth,
      wrapWidth: wrapWidth,
      wrapLineTops: wrapLineTops,
      textScaler: textScaler,
      verticalScrollPosition: verticalScrollable?.position,
      verticalViewportBoxGetter: verticalScrollable == null
          ? null
          : () {
              if (!verticalScrollable.mounted) return null;
              final ro = verticalScrollable.context.findRenderObject();
              return ro is RenderBox ? ro : null;
            },
    );
  }
}

class _VirtualizedCodeLeaf extends LeafRenderObjectWidget {
  const _VirtualizedCodeLeaf({
    required this.code,
    required this.lineIndex,
    required this.spans,
    required this.syntax,
    required this.baseStyle,
    required this.lineHeight,
    required this.minWidth,
    required this.wrapWidth,
    required this.wrapLineTops,
    required this.textScaler,
    required this.verticalScrollPosition,
    required this.verticalViewportBoxGetter,
  });

  final String code;
  final CodeLineIndex lineIndex;
  final Uint32List? spans;
  final Map<String, TextStyle> syntax;
  final TextStyle baseStyle;
  final double lineHeight;
  final double minWidth;
  final double? wrapWidth;
  final Float64List? wrapLineTops;
  final TextScaler textScaler;
  final ScrollPosition? verticalScrollPosition;
  final ViewportBoxGetter? verticalViewportBoxGetter;

  @override
  RenderVirtualizedCode createRenderObject(BuildContext context) {
    return RenderVirtualizedCode(
      code: code,
      lineIndex: lineIndex,
      spans: spans,
      syntax: syntax,
      baseStyle: baseStyle,
      lineHeight: lineHeight,
      minWidth: minWidth,
      wrapWidth: wrapWidth,
      wrapLineTops: wrapLineTops,
      textScaler: textScaler,
      verticalScrollPosition: verticalScrollPosition,
      verticalViewportBoxGetter: verticalViewportBoxGetter,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderVirtualizedCode renderObject,
  ) {
    renderObject.update(
      code: code,
      lineIndex: lineIndex,
      spans: spans,
      syntax: syntax,
      baseStyle: baseStyle,
      lineHeight: lineHeight,
      minWidth: minWidth,
      wrapWidth: wrapWidth,
      wrapLineTops: wrapLineTops,
      textScaler: textScaler,
      verticalScrollPosition: verticalScrollPosition,
      verticalViewportBoxGetter: verticalViewportBoxGetter,
    );
  }
}

/// 虚拟化直绘代码 [RenderBox]：按需排版可见行并混入 [BlockTextGeometry] 接入选区。
class RenderVirtualizedCode extends RenderBox with BlockTextGeometry {
  RenderVirtualizedCode({
    required this._code,
    required this._lineIndex,
    required this._spans,
    required this._syntax,
    required this._baseStyle,
    required this._lineHeight,
    required this._minWidth,
    required this._wrapWidth,
    required this._wrapLineTops,
    required this._textScaler,
    required this._verticalScrollPosition,
    required this._verticalViewportBoxGetter,
  }) {
    _rebuildStyleCache();
    _rebuildSpanIndex();
  }

  /// 上下缓冲行数：滚动未越过缓冲边界时不触发重绘，既防白边又省帧。
  static const int _kOverscanLines = 14;

  /// 重绘安全余量行数：至少提前 4 行触发重绘，杜绝快速滑动露白。
  static const int _kSafetyMarginLines = 4;

  /// 单块内单行 `ui.Paragraph` LRU 上限（覆盖大屏视口 + 缓冲 + 选区端点）。
  static const int _kLineCacheCapacity = 160;

  /// 选区跨越超过该行数时仅精确计算首行 + 可见行 + 末行选区盒，防止全选卡顿。
  static const int _kFullSelectionDirectLineCap = 80;

  String _code;
  CodeLineIndex _lineIndex;
  Uint32List? _spans;
  Map<String, TextStyle> _syntax;
  TextStyle _baseStyle;
  double _lineHeight;
  double _minWidth;
  double? _wrapWidth;
  Float64List? _wrapLineTops;
  TextScaler _textScaler;
  ScrollPosition? _verticalScrollPosition;
  ViewportBoxGetter? _verticalViewportBoxGetter;

  late ui.ParagraphStyle _paragraphStyle;
  late ui.TextStyle _baseUiTextStyle;
  late List<ui.TextStyle?> _slotUiTextStyles;
  Int32List? _lineSpanIndex;

  final LinkedHashMap<int, ui.Paragraph> _lineCache = LinkedHashMap();
  double _measuredMaxWidth = 0.0;
  bool _layoutExpansionScheduled = false;
  double? _lastPaintedScrollPixels;
  int _lastVisibleFirst = 0;
  int _lastVisibleLast = 0;

  int _totalLineLayoutsForTesting = 0;

  bool get _isWrapped => _wrapWidth != null;

  /// 供测试验证当前缓存与累计排版行数，确保大代码块按需虚拟化生效。
  @visibleForTesting
  int get cachedLineCountForTesting => _lineCache.length;

  @visibleForTesting
  int get totalLineLayoutsForTesting => _totalLineLayoutsForTesting;

  double _lineTop(int line) {
    final tops = _wrapLineTops;
    if (tops != null && line < tops.length) return tops[line];
    return line * _lineHeight;
  }

  double _lineBottom(int line) {
    final tops = _wrapLineTops;
    if (tops != null && line + 1 < tops.length) return tops[line + 1];
    return (line + 1) * _lineHeight;
  }

  double get _totalHeight {
    final tops = _wrapLineTops;
    if (tops != null && tops.isNotEmpty) return tops[tops.length - 1];
    return _lineIndex.lineCount * _lineHeight;
  }

  int _lineAtY(double y) {
    final tops = _wrapLineTops;
    if (tops != null && tops.length > 1) {
      return CodeLineIndex.lineForY(tops, y);
    }
    return (y / _lineHeight).floor().clamp(0, _lineIndex.lineCount - 1);
  }

  void update({
    required String code,
    required CodeLineIndex lineIndex,
    required Uint32List? spans,
    required Map<String, TextStyle> syntax,
    required TextStyle baseStyle,
    required double lineHeight,
    required double minWidth,
    required double? wrapWidth,
    required Float64List? wrapLineTops,
    required TextScaler textScaler,
    required ScrollPosition? verticalScrollPosition,
    required ViewportBoxGetter? verticalViewportBoxGetter,
  }) {
    final codeChanged = _code != code || !identical(_lineIndex, lineIndex);
    final spansChanged = !identical(_spans, spans);
    final wrapChanged =
        _wrapWidth != wrapWidth || !identical(_wrapLineTops, wrapLineTops);
    final styleChanged =
        !identical(_syntax, syntax) ||
        _baseStyle != baseStyle ||
        _textScaler != textScaler ||
        (_wrapWidth == null) != (wrapWidth == null);
    final metricsChanged =
        _lineHeight != lineHeight || _minWidth != minWidth || wrapChanged;
    final scrollChanged = _verticalScrollPosition != verticalScrollPosition;

    _verticalViewportBoxGetter = verticalViewportBoxGetter;

    if (scrollChanged) {
      if (attached) {
        _verticalScrollPosition?.removeListener(_onVerticalScroll);
      }
      _verticalScrollPosition = verticalScrollPosition;
      if (attached) {
        _verticalScrollPosition?.addListener(_onVerticalScroll);
      }
      _lastPaintedScrollPixels = null;
      markNeedsPaint();
    }

    if (!codeChanged && !spansChanged && !styleChanged && !metricsChanged) {
      return;
    }

    _code = code;
    _lineIndex = lineIndex;
    _spans = spans;
    _syntax = syntax;
    _baseStyle = baseStyle;
    _lineHeight = lineHeight;
    _minWidth = minWidth;
    _wrapWidth = wrapWidth;
    _wrapLineTops = wrapLineTops;
    _textScaler = textScaler;

    if (styleChanged) {
      _rebuildStyleCache();
    }
    if (codeChanged || spansChanged) {
      _rebuildSpanIndex();
    }
    if (codeChanged || spansChanged || styleChanged || wrapChanged) {
      _clearLineCache();
    }
    if (codeChanged || styleChanged || metricsChanged) {
      _measuredMaxWidth = 0.0;
      _lastPaintedScrollPixels = null;
      markNeedsLayout();
    } else if (spansChanged) {
      // 高亮区间异步回填只改文字着色与粗斜体，重绘可见行即可，避免整块重排抖动。
      markNeedsPaint();
    }
  }

  void _rebuildStyleCache() {
    _paragraphStyle = VirtualizedCodeMetrics.buildParagraphStyle(
      _baseStyle,
      _textScaler,
      softWrap: _isWrapped,
    );
    _baseUiTextStyle = _baseStyle.getTextStyle(textScaler: _textScaler);
    final dartSlots = HighlighterService.instance.slotStylesFor(_syntax);
    _slotUiTextStyles = List<ui.TextStyle?>.generate(
      dartSlots.length,
      (i) => dartSlots[i]?.getTextStyle(textScaler: _textScaler),
      growable: false,
    );
  }

  void _rebuildSpanIndex() {
    final s = _spans;
    _lineSpanIndex = (s == null || s.isEmpty)
        ? null
        : _lineIndex.buildLineSpanIndex(s);
  }

  void _clearLineCache() {
    for (final p in _lineCache.values) {
      p.dispose();
    }
    _lineCache.clear();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _verticalScrollPosition?.addListener(_onVerticalScroll);
  }

  @override
  void detach() {
    _verticalScrollPosition?.removeListener(_onVerticalScroll);
    super.detach();
  }

  @override
  void dispose() {
    _verticalScrollPosition?.removeListener(_onVerticalScroll);
    _clearLineCache();
    super.dispose();
  }

  void _onVerticalScroll() {
    final pos = _verticalScrollPosition;
    if (pos == null || !pos.hasPixels) return;
    final pixels = pos.pixels;
    final threshold = (_kOverscanLines - _kSafetyMarginLines) * _lineHeight;
    if (_lastPaintedScrollPixels == null ||
        (pixels - _lastPaintedScrollPixels!).abs() >= threshold) {
      markNeedsPaint();
    }
  }

  ui.Paragraph _obtainLineParagraph(int line) {
    final cached = _lineCache.remove(line);
    if (cached != null) {
      _lineCache[line] = cached;
      return cached;
    }

    final start = _lineIndex.lineStarts[line];
    final end = _lineIndex.lineEnds[line];
    final builder = ui.ParagraphBuilder(_paragraphStyle);
    builder.pushStyle(_baseUiTextStyle);

    final spans = _spans;
    final spanIndex = _lineSpanIndex;
    if (start < end) {
      if (spans == null || spanIndex == null || spans.isEmpty) {
        builder.addText(_code.substring(start, end));
      } else {
        var cursor = start;
        var k = spanIndex[line];
        final spanLen = spans.length;
        while (k + 2 < spanLen) {
          final spanStart = spans[k];
          if (spanStart >= end) break;
          final spanEnd = spanStart + spans[k + 1];
          final slot = spans[k + 2];
          k += 3;
          if (spanEnd <= cursor) continue;

          final segStart = spanStart > cursor ? spanStart : cursor;
          final segEnd = spanEnd < end ? spanEnd : end;
          if (segEnd <= segStart) continue;

          if (segStart > cursor) {
            builder.addText(_code.substring(cursor, segStart));
          }
          final slotStyle = slot < _slotUiTextStyles.length
              ? _slotUiTextStyles[slot]
              : null;
          if (slotStyle != null) {
            builder.pushStyle(slotStyle);
            builder.addText(_code.substring(segStart, segEnd));
            builder.pop();
          } else {
            builder.addText(_code.substring(segStart, segEnd));
          }
          cursor = segEnd;
          if (cursor >= end) break;
        }
        if (cursor < end) {
          builder.addText(_code.substring(cursor, end));
        }
      }
    }

    builder.pop();
    final paragraph = builder.build()
      ..layout(ui.ParagraphConstraints(width: _wrapWidth ?? double.infinity));
    _totalLineLayoutsForTesting++;

    _lineCache[line] = paragraph;
    while (_lineCache.length > _kLineCacheCapacity) {
      final oldestKey = _lineCache.keys.first;
      _lineCache.remove(oldestKey)!.dispose();
    }
    return paragraph;
  }

  /// 计算当前在垂直视口内可见的行范围（含上下缓冲）；无垂直视口时返回全范围。
  (int first, int last)? _visibleLineRange({required int overscan}) {
    final total = _lineIndex.lineCount;
    if (total <= 0) return null;

    final viewportBox = _verticalViewportBoxGetter?.call();
    if (viewportBox == null ||
        !viewportBox.attached ||
        !viewportBox.hasSize ||
        !attached ||
        !hasSize) {
      return (0, total - 1);
    }

    final origin = localToGlobal(Offset.zero, ancestor: viewportBox);
    if (!origin.dy.isFinite) return (0, total - 1);

    final visTop = -origin.dy;
    final visBottom = viewportBox.size.height - origin.dy;
    final bufferPx = overscan * _lineHeight;

    if (visBottom + bufferPx < 0 || visTop - bufferPx > size.height) {
      return null;
    }

    final first = _lineAtY(visTop - bufferPx);
    final last = _lineAtY(visBottom + bufferPx);
    return (first, last);
  }

  @override
  void performLayout() {
    if (_isWrapped) {
      final targetWidth = math.max(_wrapWidth!, _minWidth);
      size = constraints.constrain(Size(targetWidth, _totalHeight));
      return;
    }

    var maxW = _measuredMaxWidth;
    if (maxW <= 0) {
      for (final candidate in _lineIndex.widestLineCandidates) {
        final p = _obtainLineParagraph(candidate);
        if (p.maxIntrinsicWidth > maxW) {
          maxW = p.maxIntrinsicWidth;
        }
      }
      _measuredMaxWidth = maxW;
    }

    final targetWidth = math.max(maxW.ceilToDouble() + 2.0, _minWidth);
    size = constraints.constrain(Size(targetWidth, _totalHeight));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final pos = _verticalScrollPosition;
    if (pos != null && pos.hasPixels) {
      _lastPaintedScrollPixels = pos.pixels;
    }

    final range = _visibleLineRange(overscan: _kOverscanLines);
    if (range == null) return;
    final (first, last) = range;
    _lastVisibleFirst = first;
    _lastVisibleLast = last;

    final canvas = context.canvas;
    var needsExpandWidth = false;

    for (var line = first; line <= last; line++) {
      final p = _obtainLineParagraph(line);
      if (!_isWrapped && p.maxIntrinsicWidth > _measuredMaxWidth + 1.0) {
        _measuredMaxWidth = p.maxIntrinsicWidth;
        needsExpandWidth = true;
      }
      if (_lineIndex.lineStarts[line] < _lineIndex.lineEnds[line]) {
        canvas.drawParagraph(
          p,
          Offset(offset.dx, offset.dy + _lineTop(line)),
        );
      }
    }

    if (needsExpandWidth && !_layoutExpansionScheduled) {
      _layoutExpansionScheduled = true;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        _layoutExpansionScheduled = false;
        if (attached) markNeedsLayout();
      });
    }
  }

  @override
  bool hitTestSelf(Offset position) => true;

  // ---- BlockTextGeometry ----

  @override
  RenderBox get renderBox => this;

  @override
  String get plainText => _code;

  @override
  TextPosition getPositionForOffset(Offset local) {
    if (_lineIndex.lineCount == 0) return const TextPosition(offset: 0);
    final line = _lineAtY(local.dy);
    final start = _lineIndex.lineStarts[line];
    final end = _lineIndex.lineEnds[line];
    if (start >= end) return TextPosition(offset: start);

    final p = _obtainLineParagraph(line);
    final lineTop = _lineTop(line);
    final lineH = math.max(_lineHeight, _lineBottom(line) - lineTop);
    final double localY = _isWrapped
        ? (local.dy - lineTop).clamp(0.0, math.max(0.0, lineH - 0.5)).toDouble()
        : _lineHeight * 0.5;
    final localPos = p.getPositionForOffset(
      Offset(local.dx.clamp(0.0, double.infinity), localY),
    );
    return TextPosition(
      offset: (start + localPos.offset).clamp(start, end),
      affinity: localPos.affinity,
    );
  }

  @override
  TextRange getWordBoundary(TextPosition position) {
    if (_code.isEmpty) return const TextRange.collapsed(0);
    final offset = position.offset.clamp(0, _code.length);
    final line = _lineIndex.lineForOffset(offset);
    final start = _lineIndex.lineStarts[line];
    final end = _lineIndex.lineEnds[line];
    if (start >= end || offset >= end) {
      return TextRange.collapsed(offset);
    }
    final p = _obtainLineParagraph(line);
    final r = p.getWordBoundary(
      TextPosition(offset: offset - start, affinity: position.affinity),
    );
    return TextRange(
      start: (start + r.start).clamp(start, end),
      end: (start + r.end).clamp(start, end),
    );
  }

  void _appendLineBoxes(
    List<TextBox> out,
    int line,
    int selStart,
    int selEnd,
    ui.BoxHeightStyle boxHeightStyle,
  ) {
    final lineStart = _lineIndex.lineStarts[line];
    final lineEnd = _lineIndex.lineEnds[line];
    final top = _lineTop(line);
    final bottom = _lineBottom(line);

    final localStart = (selStart - lineStart).clamp(0, lineEnd - lineStart);
    final localEnd = (selEnd - lineStart).clamp(0, lineEnd - lineStart);

    if (lineStart == lineEnd) {
      // 选区跨过空行时画一个细窄高亮盒，保持跨行视觉连贯。
      if (selStart <= lineStart && selEnd > lineStart) {
        out.add(TextBox.fromLTRBD(0, top, 6, top + _lineHeight, TextDirection.ltr));
      }
      return;
    }

    if (localEnd <= localStart) {
      return;
    }

    final p = _obtainLineParagraph(line);
    final boxes = p.getBoxesForRange(
      localStart,
      localEnd,
      boxHeightStyle: boxHeightStyle,
    );
    for (final b in boxes) {
      if (_isWrapped) {
        out.add(
          TextBox.fromLTRBD(
            b.left,
            top + b.top,
            b.right,
            top + b.bottom,
            b.direction,
          ),
        );
      } else {
        out.add(
          TextBox.fromLTRBD(
            b.left,
            top,
            b.right,
            bottom,
            b.direction,
          ),
        );
      }
    }
  }

  @override
  List<TextBox> getBoxesForSelection(
    TextSelection selection, {
    ui.BoxHeightStyle boxHeightStyle = ui.BoxHeightStyle.tight,
  }) {
    if (!selection.isValid || selection.isCollapsed || _code.isEmpty) {
      return const [];
    }
    final selStart = selection.start.clamp(0, _code.length);
    final selEnd = selection.end.clamp(0, _code.length);
    if (selEnd <= selStart) return const [];

    final startLine = _lineIndex.lineForOffset(selStart);
    final endLine = _lineIndex.lineForOffset(math.max(selStart, selEnd - 1));
    final out = <TextBox>[];

    if (endLine - startLine <= _kFullSelectionDirectLineCap) {
      for (var line = startLine; line <= endLine; line++) {
        _appendLineBoxes(out, line, selStart, selEnd, boxHeightStyle);
      }
      return out;
    }

    // 超长选区：始终精确计算首行与末行（保证拖拽手柄锚点与 bounds 准确），
    // 中间只算可见+缓冲行，保持 O(可见行) 复杂度。
    final range = _visibleLineRange(overscan: _kOverscanLines);
    final visFirst = range?.$1 ?? _lastVisibleFirst;
    final visLast = range?.$2 ?? _lastVisibleLast;

    _appendLineBoxes(out, startLine, selStart, selEnd, boxHeightStyle);

    final midStart = math.max(startLine + 1, visFirst);
    final midEnd = math.min(endLine - 1, visLast);
    for (var line = midStart; line <= midEnd; line++) {
      _appendLineBoxes(out, line, selStart, selEnd, boxHeightStyle);
    }

    if (endLine > startLine) {
      _appendLineBoxes(out, endLine, selStart, selEnd, boxHeightStyle);
    }
    return out;
  }

  @override
  Rect caretRectAt(int offset) {
    if (_lineIndex.lineCount == 0) return Rect.zero;
    final clamped = offset.clamp(0, _code.length);
    final line = _lineIndex.lineForOffset(clamped);
    final start = _lineIndex.lineStarts[line];
    final end = _lineIndex.lineEnds[line];
    final top = _lineTop(line);

    if (start >= end) {
      return Rect.fromLTWH(0, top, 0, _lineHeight);
    }

    final p = _obtainLineParagraph(line);
    final local = (clamped - start).clamp(0, end - start);
    if (local < end - start) {
      final right = p.getBoxesForRange(local, local + 1);
      if (right.isNotEmpty) {
        final b = right.first;
        return Rect.fromLTWH(
          b.left,
          _isWrapped ? top + b.top : top,
          0,
          _isWrapped ? (b.bottom - b.top) : _lineHeight,
        );
      }
    }
    if (local > 0) {
      final left = p.getBoxesForRange(local - 1, local);
      if (left.isNotEmpty) {
        final b = left.last;
        return Rect.fromLTWH(
          b.right,
          _isWrapped ? top + b.top : top,
          0,
          _isWrapped ? (b.bottom - b.top) : _lineHeight,
        );
      }
    }
    return Rect.fromLTWH(0, top, 0, _lineHeight);
  }
}

/// 虚拟化行号列：仅绘制当前视口内可见行号，兼容非换行与自动换行（折行续行留空）。
///
/// - 收起态（传 [collapsedScrollController]）：固定视口高度，直接监听代码纵滚偏移绘制；
/// - 展开态（[collapsedScrollController] 为 `null`）：按总高度占位，仅绘制外层垂直视口内可见行号。
class VirtualizedLineNumberGutter extends StatelessWidget {
  const VirtualizedLineNumberGutter({
    super.key,
    required this.lineCount,
    required this.lineHeight,
    required this.width,
    required this.textStyle,
    required this.verticalPadding,
    this.horizontalPadding = 8.0,
    this.wrapLineTops,
    this.collapsedViewportHeight,
    this.collapsedScrollController,
  });

  final int lineCount;
  final double lineHeight;
  final double width;
  final TextStyle textStyle;
  final double verticalPadding;
  final double horizontalPadding;
  final Float64List? wrapLineTops;
  final double? collapsedViewportHeight;
  final ScrollController? collapsedScrollController;

  @override
  Widget build(BuildContext context) {
    final textScaler = MediaQuery.textScalerOf(context);
    final outerScrollable = collapsedScrollController == null
        ? Scrollable.maybeOf(context, axis: Axis.vertical)
        : null;
    return _VirtualizedLineNumberLeaf(
      lineCount: lineCount,
      lineHeight: lineHeight,
      width: width,
      textStyle: textStyle,
      verticalPadding: verticalPadding,
      horizontalPadding: horizontalPadding,
      wrapLineTops: wrapLineTops,
      collapsedViewportHeight: collapsedViewportHeight,
      collapsedScrollController: collapsedScrollController,
      textScaler: textScaler,
      outerScrollPosition: outerScrollable?.position,
      outerViewportBoxGetter: outerScrollable == null
          ? null
          : () {
              if (!outerScrollable.mounted) return null;
              final ro = outerScrollable.context.findRenderObject();
              return ro is RenderBox ? ro : null;
            },
    );
  }
}

class _VirtualizedLineNumberLeaf extends LeafRenderObjectWidget {
  const _VirtualizedLineNumberLeaf({
    required this.lineCount,
    required this.lineHeight,
    required this.width,
    required this.textStyle,
    required this.verticalPadding,
    required this.horizontalPadding,
    required this.wrapLineTops,
    required this.collapsedViewportHeight,
    required this.collapsedScrollController,
    required this.textScaler,
    required this.outerScrollPosition,
    required this.outerViewportBoxGetter,
  });

  final int lineCount;
  final double lineHeight;
  final double width;
  final TextStyle textStyle;
  final double verticalPadding;
  final double horizontalPadding;
  final Float64List? wrapLineTops;
  final double? collapsedViewportHeight;
  final ScrollController? collapsedScrollController;
  final TextScaler textScaler;
  final ScrollPosition? outerScrollPosition;
  final ViewportBoxGetter? outerViewportBoxGetter;

  @override
  RenderVirtualizedLineNumberGutter createRenderObject(BuildContext context) {
    return RenderVirtualizedLineNumberGutter(
      lineCount: lineCount,
      lineHeight: lineHeight,
      width: width,
      textStyle: textStyle,
      verticalPadding: verticalPadding,
      horizontalPadding: horizontalPadding,
      wrapLineTops: wrapLineTops,
      collapsedViewportHeight: collapsedViewportHeight,
      collapsedScrollController: collapsedScrollController,
      textScaler: textScaler,
      outerScrollPosition: outerScrollPosition,
      outerViewportBoxGetter: outerViewportBoxGetter,
    );
  }

  @override
  void updateRenderObject(
    BuildContext context,
    RenderVirtualizedLineNumberGutter renderObject,
  ) {
    renderObject.update(
      lineCount: lineCount,
      lineHeight: lineHeight,
      width: width,
      textStyle: textStyle,
      verticalPadding: verticalPadding,
      horizontalPadding: horizontalPadding,
      wrapLineTops: wrapLineTops,
      collapsedViewportHeight: collapsedViewportHeight,
      collapsedScrollController: collapsedScrollController,
      textScaler: textScaler,
      outerScrollPosition: outerScrollPosition,
      outerViewportBoxGetter: outerViewportBoxGetter,
    );
  }
}

/// 虚拟化行号直绘 [RenderBox]。
class RenderVirtualizedLineNumberGutter extends RenderBox {
  RenderVirtualizedLineNumberGutter({
    required this._lineCount,
    required this._lineHeight,
    required this._width,
    required this._textStyle,
    required this._verticalPadding,
    required this._horizontalPadding,
    required this._wrapLineTops,
    required this._collapsedViewportHeight,
    required this._collapsedScrollController,
    required this._textScaler,
    required this._outerScrollPosition,
    required this._outerViewportBoxGetter,
  }) {
    _rebuildStyleCache();
  }

  static const int _kOverscanLines = 12;
  static const int _kSafetyMarginLines = 4;
  static const int _kCacheCapacity = 128;

  int _lineCount;
  double _lineHeight;
  double _width;
  TextStyle _textStyle;
  double _verticalPadding;
  double _horizontalPadding;
  Float64List? _wrapLineTops;
  double? _collapsedViewportHeight;
  ScrollController? _collapsedScrollController;
  TextScaler _textScaler;
  ScrollPosition? _outerScrollPosition;
  ViewportBoxGetter? _outerViewportBoxGetter;

  late ui.ParagraphStyle _paragraphStyle;
  late ui.TextStyle _uiTextStyle;
  final LinkedHashMap<int, ui.Paragraph> _numberCache = LinkedHashMap();
  double? _lastOuterPaintedPixels;
  bool _postFrameRepaintScheduled = false;

  int _lastPaintedLineCountForTesting = 0;

  @visibleForTesting
  int get lastPaintedLineCountForTesting => _lastPaintedLineCountForTesting;

  double _lineTop(int line) {
    final tops = _wrapLineTops;
    if (tops != null && line < tops.length) return tops[line];
    return line * _lineHeight;
  }

  double get _contentTotalHeight {
    final tops = _wrapLineTops;
    if (tops != null && tops.isNotEmpty) return tops[tops.length - 1];
    return _lineCount * _lineHeight;
  }

  int _lineAtY(double y) {
    final tops = _wrapLineTops;
    if (tops != null && tops.length > 1) {
      return CodeLineIndex.lineForY(tops, y);
    }
    return (y / _lineHeight).floor().clamp(0, _lineCount - 1);
  }

  void update({
    required int lineCount,
    required double lineHeight,
    required double width,
    required TextStyle textStyle,
    required double verticalPadding,
    required double horizontalPadding,
    required Float64List? wrapLineTops,
    required double? collapsedViewportHeight,
    required ScrollController? collapsedScrollController,
    required TextScaler textScaler,
    required ScrollPosition? outerScrollPosition,
    required ViewportBoxGetter? outerViewportBoxGetter,
  }) {
    final styleChanged = _textStyle != textStyle || _textScaler != textScaler;
    final layoutChanged =
        _lineCount != lineCount ||
        _lineHeight != lineHeight ||
        _width != width ||
        _verticalPadding != verticalPadding ||
        _horizontalPadding != horizontalPadding ||
        !identical(_wrapLineTops, wrapLineTops) ||
        _collapsedViewportHeight != collapsedViewportHeight;
    final collapsedCtrlChanged =
        _collapsedScrollController != collapsedScrollController;
    final outerPosChanged = _outerScrollPosition != outerScrollPosition;

    _outerViewportBoxGetter = outerViewportBoxGetter;

    if (collapsedCtrlChanged) {
      if (attached) {
        _collapsedScrollController?.removeListener(_onCollapsedScroll);
      }
      _collapsedScrollController = collapsedScrollController;
      if (attached) {
        _collapsedScrollController?.addListener(_onCollapsedScroll);
      }
      markNeedsPaint();
    }

    if (outerPosChanged) {
      if (attached) {
        _outerScrollPosition?.removeListener(_onOuterScroll);
      }
      _outerScrollPosition = outerScrollPosition;
      if (attached) {
        _outerScrollPosition?.addListener(_onOuterScroll);
      }
      _lastOuterPaintedPixels = null;
      markNeedsPaint();
    }

    if (!styleChanged && !layoutChanged) return;

    _lineCount = lineCount;
    _lineHeight = lineHeight;
    _width = width;
    _textStyle = textStyle;
    _verticalPadding = verticalPadding;
    _horizontalPadding = horizontalPadding;
    _wrapLineTops = wrapLineTops;
    _collapsedViewportHeight = collapsedViewportHeight;
    _textScaler = textScaler;

    if (styleChanged || layoutChanged) {
      _rebuildStyleCache();
      _clearCache();
      _lastOuterPaintedPixels = null;
      markNeedsLayout();
    }
  }

  void _rebuildStyleCache() {
    _paragraphStyle = VirtualizedCodeMetrics.buildParagraphStyle(
      _textStyle,
      _textScaler,
      textAlign: TextAlign.right,
    );
    _uiTextStyle = _textStyle.getTextStyle(textScaler: _textScaler);
  }

  void _clearCache() {
    for (final p in _numberCache.values) {
      p.dispose();
    }
    _numberCache.clear();
  }

  void _onCollapsedScroll() {
    markNeedsPaint();
  }

  void _onOuterScroll() {
    final pos = _outerScrollPosition;
    if (pos == null || !pos.hasPixels) return;
    final pixels = pos.pixels;
    final threshold = (_kOverscanLines - _kSafetyMarginLines) * _lineHeight;
    if (_lastOuterPaintedPixels == null ||
        (pixels - _lastOuterPaintedPixels!).abs() >= threshold) {
      markNeedsPaint();
    }
  }

  void _schedulePostFrameRepaint() {
    if (_postFrameRepaintScheduled) return;
    _postFrameRepaintScheduled = true;
    SchedulerBinding.instance.addPostFrameCallback((_) {
      _postFrameRepaintScheduled = false;
      if (attached) markNeedsPaint();
    });
  }

  /// 安全读取收起态纵向滚动偏移：防御同帧新旧 ScrollPosition 交替期 `positions.length > 1`。
  double _readCollapsedScrollOffset(ScrollController ctrl) {
    final positions = ctrl.positions;
    if (positions.isEmpty) {
      _schedulePostFrameRepaint();
      return 0.0;
    }
    if (positions.length > 1) {
      _schedulePostFrameRepaint();
    }
    final pos = positions.last;
    return pos.hasPixels ? pos.pixels : 0.0;
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _collapsedScrollController?.addListener(_onCollapsedScroll);
    _outerScrollPosition?.addListener(_onOuterScroll);
  }

  @override
  void detach() {
    _collapsedScrollController?.removeListener(_onCollapsedScroll);
    _outerScrollPosition?.removeListener(_onOuterScroll);
    super.detach();
  }

  @override
  void dispose() {
    _collapsedScrollController?.removeListener(_onCollapsedScroll);
    _outerScrollPosition?.removeListener(_onOuterScroll);
    _clearCache();
    super.dispose();
  }

  ui.Paragraph _obtainNumberParagraph(int lineNumber, double contentWidth) {
    final cached = _numberCache.remove(lineNumber);
    if (cached != null) {
      _numberCache[lineNumber] = cached;
      return cached;
    }

    final builder = ui.ParagraphBuilder(_paragraphStyle);
    builder.pushStyle(_uiTextStyle);
    builder.addText(lineNumber.toString());
    builder.pop();
    final paragraph = builder.build()
      ..layout(ui.ParagraphConstraints(width: contentWidth));

    _numberCache[lineNumber] = paragraph;
    while (_numberCache.length > _kCacheCapacity) {
      final oldest = _numberCache.keys.first;
      _numberCache.remove(oldest)!.dispose();
    }
    return paragraph;
  }

  @override
  void performLayout() {
    final height =
        _collapsedViewportHeight ?? (_contentTotalHeight + _verticalPadding * 2);
    size = constraints.constrain(Size(_width, height));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    _lastPaintedLineCountForTesting = 0;
    if (_lineCount <= 0) return;
    final contentWidth = math.max(0.0, size.width - _horizontalPadding * 2);
    if (contentWidth <= 0) return;

    final canvas = context.canvas;
    final collapsedCtrl = _collapsedScrollController;

    if (collapsedCtrl != null) {
      final scrollOffset = _readCollapsedScrollOffset(collapsedCtrl);
      final first = _lineAtY(scrollOffset - _verticalPadding);
      final last = _lineAtY(scrollOffset - _verticalPadding + size.height);

      canvas.save();
      canvas.clipRect(offset & size);
      for (var i = first; i <= last; i++) {
        final y = offset.dy + _verticalPadding + _lineTop(i) - scrollOffset;
        final p = _obtainNumberParagraph(i + 1, contentWidth);
        canvas.drawParagraph(p, Offset(offset.dx + _horizontalPadding, y));
        _lastPaintedLineCountForTesting++;
      }
      canvas.restore();
      return;
    }

    // 展开态：仅绘制外层垂直视口内的可见行号
    final pos = _outerScrollPosition;
    if (pos != null && pos.hasPixels) {
      _lastOuterPaintedPixels = pos.pixels;
    }

    var first = 0;
    var last = _lineCount - 1;
    final viewportBox = _outerViewportBoxGetter?.call();
    if (viewportBox != null &&
        viewportBox.attached &&
        viewportBox.hasSize &&
        attached &&
        hasSize) {
      final origin = localToGlobal(Offset.zero, ancestor: viewportBox);
      if (origin.dy.isFinite) {
        final visTop = -origin.dy;
        final visBottom = viewportBox.size.height - origin.dy;
        final bufferPx = _kOverscanLines * _lineHeight;
        if (visBottom + bufferPx < 0 || visTop - bufferPx > size.height) {
          return;
        }
        first = _lineAtY(visTop - bufferPx - _verticalPadding);
        last = _lineAtY(visBottom + bufferPx - _verticalPadding);
      }
    }

    for (var i = first; i <= last; i++) {
      final y = offset.dy + _verticalPadding + _lineTop(i);
      final p = _obtainNumberParagraph(i + 1, contentWidth);
      canvas.drawParagraph(p, Offset(offset.dx + _horizontalPadding, y));
      _lastPaintedLineCountForTesting++;
    }
  }
}
