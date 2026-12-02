import 'dart:async';
import 'dart:collection';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/painting.dart';
import 'package:image/image.dart' as img;

import '../../models/translation_engine.dart';
import '../ai_translation_service.dart';
import '../translation_service.dart';
import 'local_ocr_service.dart';
import 'picture_text_layout.dart';

/// 图片覆盖翻译的文本块分组模式。
enum ImageTranslationGroupingMode {
  /// 智能分段：按 line2para / 几何段落聚合后整段翻译，语义连贯。
  smartParagraph,

  /// 逐行翻译：保持每个 OCR 视觉行独立，适合表格、菜单、代码与标签。
  byLine,
}

/// 待翻译的逻辑文本块（由一段或多段连续 OCR 文本行聚合而成）。
class ImageTextBlock {
  const ImageTextBlock({
    required this.bounds,
    required this.originalText,
    required this.lineCount,
    this.sourceRows = const [],
    this.textAlign = TextAlign.left,
    this.sourceFontSize,
  });

  final Rect bounds;
  final String originalText;
  final int lineCount;

  /// 构成该块的原始 OCR 行矩形列表，用于译图逐行擦除与智能字号约束。
  final List<Rect> sourceRows;

  /// 根据原文行几何分布推断出的水平对齐方式（左/中/右）。
  final TextAlign textAlign;

  /// 基于原文行高估算的参考字号（原图像素），防止短译文字号突兀放大。
  final double? sourceFontSize;
}

/// 已完成翻译并提取原图配色的覆盖渲染块（原图像素坐标系）。
class TranslatedTextBlock {
  const TranslatedTextBlock({
    required this.bounds,
    required this.originalText,
    required this.translatedText,
    required this.backgroundColor,
    required this.foregroundColor,
    required this.lineCount,
    this.textAlign = TextAlign.left,
    this.sourceRows = const [],
    this.sourceRowBackgrounds = const [],
    this.sourceFontSize,
  });

  final Rect bounds;
  final String originalText;
  final String translatedText;
  final Color backgroundColor;
  final Color foregroundColor;
  final int lineCount;
  final TextAlign textAlign;
  final List<Rect> sourceRows;
  final List<Color> sourceRowBackgrounds;
  final double? sourceFontSize;
}

/// 图片覆盖式翻译服务：
/// 1. 结合递归 XY-Cut 分区与段落几何特征聚合文本块（防多栏串行、保留表格/菜单独立性、识别首行缩进与对齐）；
/// 2. 复用应用已配置的 Google / 哔哩哔哩 / AI 翻译引擎批量翻译并 1:1 映射回原块；
/// 3. 在后台 isolate 按块与逐行提取原图背景色与文字前景色（兼容 8-bit/16-bit PNG）；
/// 4. 通过 Smart Merge 排版策略在原图上高清矢量覆盖译文（对齐还原 + 原文字号约束 + 逐行背景贴合），
///    并支持合成高清 PNG 保存。
abstract final class ImageTranslationService {
  /// 跳过无需翻译的纯数字、纯符号、IP、常见可执行文件名等。
  static final _skipPattern = RegExp(
    r'^(?:[\d\s.,:%/\\\-+_=<>()\[\]{}|@#\$^&*!?;:"' "'" r'`~]+|'
    r'(?:\d{1,3}\.){3}\d{1,3}(?::\d+)?|'
    r'[A-Za-z0-9_.\-]+\.(?:exe|dll|so|dylib|png|jpg|jpeg|webp|gif|pdf|zip|tar|gz|json|yml|yaml|md|txt|dart|js|ts|py|rs|go|sh))$',
    caseSensitive: false,
  );

  static final _listStartPattern = RegExp(
    r'^(?:[•·▪▸►◆◇●○\-–—\*]\s+|\d{1,3}[.)、．]\s*|[(（][0-9a-zA-Z一二三四五六七八九十]+[)）]\s*|[一二三四五六七八九十]+、\s*)',
  );

  static const _maxCacheEntries = 512;
  static final LinkedHashMap<String, String> _blockCache = LinkedHashMap();

  /// 清空图片翻译块级缓存（供单元测试或主动重置使用）。
  @visibleForTesting
  static void clearCache() => _blockCache.clear();

  static String? _readCache(String key) {
    final hit = _blockCache.remove(key);
    if (hit != null) _blockCache[key] = hit;
    return hit;
  }

  static void _writeCache(String key, String value) {
    _blockCache.remove(key);
    _blockCache[key] = value;
    while (_blockCache.length > _maxCacheEntries) {
      _blockCache.remove(_blockCache.keys.first);
    }
  }

  /// 快速判断单个文本块是否已经属于目标语言（用于混合语言截图跳过无效送翻）。
  static bool isAlreadyTargetLanguage(String text, String targetCode) {
    var han = 0;
    var kana = 0;
    var hangul = 0;
    var cyrillic = 0;
    var latin = 0;

    for (final unit in text.codeUnits) {
      if ((unit >= 0x4E00 && unit <= 0x9FFF) ||
          (unit >= 0x3400 && unit <= 0x4DBF)) {
        han++;
      } else if ((unit >= 0x3040 && unit <= 0x30FF) ||
          (unit >= 0x31F0 && unit <= 0x31FF)) {
        kana++;
      } else if ((unit >= 0xAC00 && unit <= 0xD7AF) ||
          (unit >= 0x1100 && unit <= 0x11FF)) {
        hangul++;
      } else if (unit >= 0x0400 && unit <= 0x04FF) {
        cyrillic++;
      } else if ((unit >= 0x41 && unit <= 0x5A) ||
          (unit >= 0x61 && unit <= 0x7A) ||
          (unit >= 0xC0 && unit <= 0x024F)) {
        latin++;
      }
    }
    final letters = han + kana + hangul + cyrillic + latin;
    if (letters == 0) return true;

    switch (targetCode) {
      case 'zh-CN':
      case 'zh-TW':
        return han > 0 &&
            kana == 0 &&
            hangul == 0 &&
            cyrillic == 0 &&
            latin / letters < 0.35;
      case 'en':
        return latin > 0 &&
            han == 0 &&
            kana == 0 &&
            hangul == 0 &&
            cyrillic == 0;
      case 'ja':
        return kana > 0 &&
            hangul == 0 &&
            cyrillic == 0 &&
            latin / letters < 0.35;
      case 'ko':
        return hangul > 0 &&
            kana == 0 &&
            cyrillic == 0 &&
            latin / letters < 0.35;
      case 'ru':
        return cyrillic > 0 &&
            han == 0 &&
            kana == 0 &&
            hangul == 0 &&
            latin / letters < 0.35;
      default:
        return false;
    }
  }

  /// 将 OCR 行聚合成适合原位翻译的区块：
  /// - [ImageTranslationGroupingMode.smartParagraph]：优先复用 line2para 视觉段落分组，未就绪时回退本地几何排版；
  /// - [ImageTranslationGroupingMode.byLine]：按阅读顺序逐行独立翻译（适合表格、菜单、代码）。
  static List<ImageTextBlock> groupBlocks(
    OcrResult ocr, {
    ImageTranslationGroupingMode groupingMode =
        ImageTranslationGroupingMode.smartParagraph,
  }) {
    if (ocr.isEmpty) return const [];
    if (groupingMode == ImageTranslationGroupingMode.byLine) {
      final layout = PictureTextLayout.fromOcr(ocr);
      final blocks = <ImageTextBlock>[];
      for (final line in layout.lines) {
        final text = line.text.trim();
        if (text.isEmpty || _skipPattern.hasMatch(text)) continue;
        blocks.add(
          ImageTextBlock(
            bounds: line.bounds,
            originalText: text,
            lineCount: 1,
            sourceRows: [line.bounds],
            textAlign: TextAlign.left,
            sourceFontSize: line.bounds.height * 0.85,
          ),
        );
      }
      return blocks;
    }
    if (ocr.paragraphGroups != null && ocr.paragraphGroups!.isNotEmpty) {
      final layout = PictureTextLayout.fromOcr(ocr);
      if (layout.paragraphs.isNotEmpty) {
        final blocks = <ImageTextBlock>[];
        for (final para in layout.paragraphs) {
          final text = para.text.trim();
          if (text.isEmpty || _skipPattern.hasMatch(text)) continue;
          final sourceRows = [for (final l in para.lines) l.bounds];
          final rowHeights = [for (final l in para.lines) l.bounds.height]
            ..sort();
          final medianRowH = rowHeights[rowHeights.length ~/ 2];
          blocks.add(
            ImageTextBlock(
              bounds: para.bounds,
              originalText: text,
              lineCount: para.lines.length,
              sourceRows: sourceRows,
              textAlign: para.alignment,
              sourceFontSize: medianRowH * 0.85,
            ),
          );
        }
        return blocks;
      }
    }
    final regions = PictureTextLayout.orderRegions(ocr.lines);
    final blocks = <ImageTextBlock>[];

    for (final region in regions) {
      if (region.isEmpty) continue;
      var regionBounds = region.first.bounds;
      for (var i = 1; i < region.length; i++) {
        regionBounds = regionBounds.expandToInclude(region[i].bounds);
      }

      // 标记同一水平行存在多个独立文本框的行（例如表格多列、带标签徽章的下拉菜单项），
      // 这类结构化列表项保持逐行独立，不合并为大段落。
      final multiColIndices = <int>{};
      for (var i = 0; i < region.length; i++) {
        for (var j = i + 1; j < region.length; j++) {
          if (_sharesHorizontalRow(region[i], region[j])) {
            multiColIndices.add(i);
            multiColIndices.add(j);
          }
        }
      }

      final clusters = <List<OcrTextLine>>[];
      final clusterLocked = <bool>[];
      for (var i = 0; i < region.length; i++) {
        final line = region[i];
        final isStructuredRow = multiColIndices.contains(i);
        List<OcrTextLine>? target;
        if (!isStructuredRow) {
          for (var c = 0; c < clusters.length; c++) {
            if (clusterLocked[c]) continue;
            if (_shouldMergeIntoParagraph(
              clusters[c].last,
              line,
              clusterFirst: clusters[c].first,
            )) {
              target = clusters[c];
              break;
            }
          }
        }
        if (target != null) {
          target.add(line);
        } else {
          clusters.add([line]);
          clusterLocked.add(isStructuredRow);
        }
      }

      for (final cluster in clusters) {
        var bounds = cluster.first.bounds;
        final sourceRows = <Rect>[];
        final rowHeights = <double>[];
        final textBuffer = StringBuffer();
        for (var i = 0; i < cluster.length; i++) {
          final item = cluster[i];
          bounds = bounds.expandToInclude(item.bounds);
          sourceRows.add(item.bounds);
          rowHeights.add(item.bounds.height);
          var text = item.text.trim();
          if (i > 0) {
            final prevText = cluster[i - 1].text.trimRight();
            final softHyphen =
                prevText.length >= 2 &&
                prevText.endsWith('-') &&
                !prevText.endsWith('--') &&
                _isAsciiAlpha(prevText.codeUnitAt(prevText.length - 2)) &&
                text.isNotEmpty &&
                _isAsciiLower(text.codeUnitAt(0));
            if (!softHyphen) {
              final needSpace =
                  prevText.isNotEmpty &&
                  text.isNotEmpty &&
                  _isAsciiAlphaNum(prevText.codeUnitAt(prevText.length - 1)) &&
                  _isAsciiAlphaNum(text.codeUnitAt(0));
              if (needSpace) textBuffer.write(' ');
            }
          }
          if (i + 1 < cluster.length &&
              text.length >= 2 &&
              text.endsWith('-') &&
              !text.endsWith('--') &&
              _isAsciiAlpha(text.codeUnitAt(text.length - 2))) {
            final nextText = cluster[i + 1].text.trimLeft();
            if (nextText.isNotEmpty && _isAsciiLower(nextText.codeUnitAt(0))) {
              text = text.substring(0, text.length - 1);
            }
          }
          textBuffer.write(text);
        }
        final text = textBuffer.toString().trim();
        if (text.isEmpty || _skipPattern.hasMatch(text)) continue;

        rowHeights.sort();
        final medianRowH = rowHeights[rowHeights.length ~/ 2];
        final textAlign = PictureTextLayout.detectParagraphAlignment(
          cluster,
          regionLeft: regionBounds.left,
          regionRight: regionBounds.right,
        );

        blocks.add(
          ImageTextBlock(
            bounds: bounds,
            originalText: text,
            lineCount: cluster.length,
            sourceRows: sourceRows,
            textAlign: textAlign,
            sourceFontSize: medianRowH * 0.85,
          ),
        );
      }
    }
    return blocks;
  }

  static bool _sharesHorizontalRow(OcrTextLine a, OcrTextLine b) {
    final vOverlap =
        math.min(a.bounds.bottom, b.bounds.bottom) -
        math.max(a.bounds.top, b.bounds.top);
    final minH = math.min(a.bounds.height, b.bounds.height);
    return minH > 0 && vOverlap >= minH * 0.45;
  }

  static bool _shouldMergeIntoParagraph(
    OcrTextLine prev,
    OcrTextLine next, {
    required OcrTextLine clusterFirst,
  }) {
    // 同一水平行不合并。
    final vOverlap =
        math.min(prev.bounds.bottom, next.bounds.bottom) -
        math.max(prev.bounds.top, next.bounds.top);
    final minH = math.min(prev.bounds.height, next.bounds.height);
    if (minH <= 0 || vOverlap > minH * 0.25) return false;

    final gap = next.bounds.top - prev.bounds.bottom;
    if (gap < -minH * 0.15 || gap > minH * 0.65) return false;

    final heightRatio = prev.bounds.height / next.bounds.height;
    if (heightRatio < 0.78 || heightRatio > 1.28) return false;

    final prevTrim = prev.text.trimRight();
    final nextTrim = next.text.trimLeft();
    if (nextTrim.isNotEmpty && _listStartPattern.hasMatch(nextTrim)) {
      return false;
    }

    // 短行菜单/列表项（宽度不足 7.5 倍行高，或上一行已以句末标点结尾）不强行合并成段落。
    if (prev.bounds.width < minH * 7.5) return false;
    if (prevTrim.isNotEmpty &&
        RegExp(r'[。！？.!?…]$').hasMatch(prevTrim)) {
      return false;
    }

    final hOverlap =
        math.min(prev.bounds.right, next.bounds.right) -
        math.max(prev.bounds.left, next.bounds.left);
    final minW = math.min(prev.bounds.width, next.bounds.width);
    if (minW <= 0 || hOverlap < minW * 0.55) return false;

    // 1. 常规左对齐。
    final leftDiff = (next.bounds.left - prev.bounds.left).abs();
    if (leftDiff <= minH * 0.85) return true;

    // 2. 中文首行缩进（首行比次行缩进 1~3.2 倍行高且右侧基本齐平）。
    final indent = prev.bounds.left - next.bounds.left;
    if (identical(prev, clusterFirst) &&
        indent > minH * 0.85 &&
        indent <= minH * 3.2 &&
        (prev.bounds.right - next.bounds.right).abs() <= minH * 2.5) {
      return true;
    }

    // 3. 居中对齐多行标题/段落。
    if ((prev.bounds.center.dx - next.bounds.center.dx).abs() <= minH * 0.85) {
      return true;
    }

    return false;
  }

  static bool _isAsciiAlpha(int u) =>
      (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A);

  static bool _isAsciiLower(int u) => u >= 0x61 && u <= 0x7A;

  static bool _isAsciiAlphaNum(int u) =>
      (u >= 0x30 && u <= 0x39) || _isAsciiAlpha(u);

  /// 在后台 isolate 提取每个文本块的背景色（主色）和文字前景色（对比色）。
  static Future<List<({Color bg, Color fg})>> sampleBlockColors(
    Uint8List imageBytes,
    List<Rect> boundsList,
  ) async {
    if (boundsList.isEmpty) return const [];
    final rawRects = [
      for (final r in boundsList) [r.left, r.top, r.right, r.bottom],
    ];
    final pairs = await Isolate.run(
      () => _sampleColorsInIsolate(imageBytes, rawRects),
    );
    return [
      for (final p in pairs) (bg: Color(p[0]), fg: Color(p[1])),
    ];
  }

  static List<List<int>> _sampleColorsInIsolate(
    Uint8List imageBytes,
    List<List<double>> rawRects,
  ) {
    var image = img.decodeImage(imageBytes);
    if (image == null) {
      return List.filled(rawRects.length, [0xFF1F2126, 0xFFFFFFFF]);
    }
    if (image.format != img.Format.uint8 || image.hasPalette) {
      image = image.convert(
        format: img.Format.uint8,
        numChannels: image.hasAlpha ? 4 : 3,
      );
    }

    final results = <List<int>>[];
    for (final raw in rawRects) {
      final x1 = raw[0].floor().clamp(0, image.width - 1);
      final y1 = raw[1].floor().clamp(0, image.height - 1);
      final x2 = raw[2].ceil().clamp(x1 + 1, image.width);
      final y2 = raw[3].ceil().clamp(y1 + 1, image.height);

      // 1. 统计外沿 2px 边框环 + 区域内量化直方图，外沿权重更高以精准锁定背景色。
      final bgBuckets = <int, _ColorBucket>{};
      final allBuckets = <int, _ColorBucket>{};

      void accumulate(Map<int, _ColorBucket> map, int px, int py, int weight) {
        if (px < 0 || py < 0 || px >= image!.width || py >= image.height) return;
        final p = image.getPixel(px, py);
        final r = p.r.toInt();
        final g = p.g.toInt();
        final b = p.b.toInt();
        final key = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4);
        final bucket = map.putIfAbsent(key, _ColorBucket.new);
        bucket.rSum += r * weight;
        bucket.gSum += g * weight;
        bucket.bSum += b * weight;
        bucket.weight += weight;
      }

      // 外沿边框环采样（上下左右各向外 1~2px）
      final stepBorderX = math.max(1, (x2 - x1) ~/ 32);
      for (var x = x1; x < x2; x += stepBorderX) {
        accumulate(bgBuckets, x, y1 - 1, 3);
        accumulate(bgBuckets, x, y1 - 2, 2);
        accumulate(bgBuckets, x, y2, 3);
        accumulate(bgBuckets, x, y2 + 1, 2);
      }
      final stepBorderY = math.max(1, (y2 - y1) ~/ 16);
      for (var y = y1; y < y2; y += stepBorderY) {
        accumulate(bgBuckets, x1 - 1, y, 3);
        accumulate(bgBuckets, x2, y, 3);
      }

      // 区域内部均匀采样
      final stepX = math.max(1, (x2 - x1) ~/ 48);
      final stepY = math.max(1, (y2 - y1) ~/ 24);
      for (var y = y1; y < y2; y += stepY) {
        for (var x = x1; x < x2; x += stepX) {
          accumulate(allBuckets, x, y, 1);
          accumulate(bgBuckets, x, y, 1);
        }
      }

      final sortedBg = bgBuckets.values.toList()
        ..sort((a, b) => b.weight.compareTo(a.weight));
      final bgRgb = sortedBg.isNotEmpty
          ? sortedBg.first.average
          : (r: 255, g: 255, b: 255);
      final bgLuma = _luma(bgRgb.r, bgRgb.g, bgRgb.b);

      // 2. 在内部直方图中寻找与背景亮度对比显著的最常见文字前景色。
      final sortedAll = allBuckets.values.toList()
        ..sort((a, b) => b.weight.compareTo(a.weight));
      ({int r, int g, int b})? fgRgb;
      for (final bucket in sortedAll) {
        final avg = bucket.average;
        if ((_luma(avg.r, avg.g, avg.b) - bgLuma).abs() >= 65) {
          fgRgb = avg;
          break;
        }
      }
      fgRgb ??= bgLuma > 135
          ? (r: 24, g: 26, b: 32)
          : (r: 250, g: 250, b: 252);

      results.add([
        _argb(255, bgRgb.r, bgRgb.g, bgRgb.b),
        _argb(255, fgRgb.r, fgRgb.g, fgRgb.b),
      ]);
    }
    return results;
  }

  static double _luma(int r, int g, int b) =>
      0.299 * r + 0.587 * g + 0.114 * b;

  static int _argb(int a, int r, int g, int b) =>
      ((a & 0xFF) << 24) | ((r & 0xFF) << 16) | ((g & 0xFF) << 8) | (b & 0xFF);

  /// 批量翻译所有文本块并合并配色，返回可直接用于覆盖绘制的 [TranslatedTextBlock] 列表。
  ///
  /// 性能优化：
  /// - 混合语言截图自动跳过已是目标语言的块（若全图皆为中文则保留，兼容繁简互转）；
  /// - 命中块级 LRU 缓存的文本 0ms 即时返回；
  /// - 多批次最多 3 路并发，且支持通过 [onPartialBlocks] 随批次或流式逐行渐进绘制译文。
  static Future<List<TranslatedTextBlock>> translateImage({
    required Uint8List imageBytes,
    required OcrResult ocr,
    required TranslationEngine engine,
    required String targetCode,
    required String targetName,
    required TranslationService translationService,
    AiTranslationService? aiTranslationService,
    ({AiProvider provider, AiModel model})? aiModel,
    String? apiKey,
    required CancelToken cancelToken,
    ImageTranslationGroupingMode groupingMode =
        ImageTranslationGroupingMode.smartParagraph,
    void Function(List<TranslatedTextBlock> partialBlocks)? onPartialBlocks,
  }) async {
    final blocks = groupBlocks(ocr, groupingMode: groupingMode);
    if (blocks.isEmpty) return const [];

    // 1. 过滤已是目标语言的块：
    //    若目标为中/简/繁且整张图全部都是中文（用户刻意做繁简转换），则不过滤；
    //    在社区常见的中英/中日混排截图中，直接跳过已是目标语言的块可省去 40%~70% 翻译量。
    final targetMatch = [
      for (final b in blocks)
        isAlreadyTargetLanguage(b.originalText, targetCode),
    ];
    final isChineseTarget = targetCode == 'zh-CN' || targetCode == 'zh-TW';
    final skipSameLanguage =
        !(isChineseTarget && targetMatch.every((matched) => matched));

    final candidateIndices = <int>[
      for (var i = 0; i < blocks.length; i++)
        if (!skipSameLanguage || !targetMatch[i]) i,
    ];
    if (candidateIndices.isEmpty) return const [];

    // 2. 一次后台解码同时采样全部候选块及多行块内各原行的背景色。
    final allRects = <Rect>[for (final i in candidateIndices) blocks[i].bounds];
    final rowRanges = <({int start, int count})>[];
    for (final i in candidateIndices) {
      final b = blocks[i];
      if (b.sourceRows.length > 1) {
        rowRanges.add((start: allRects.length, count: b.sourceRows.length));
        allRects.addAll(b.sourceRows);
      } else {
        rowRanges.add((start: -1, count: 0));
      }
    }

    final colorsFuture = sampleBlockColors(imageBytes, allRects);
    List<({Color bg, Color fg})>? resolvedColors;
    unawaited(
      colorsFuture.then((c) {
        resolvedColors = c;
      }).catchError((Object _) {}),
    );

    final cachePrefix = engine == TranslationEngine.ai && aiModel != null
        ? '${engine.name}:${aiModel.model.id}:$targetCode:'
        : '${engine.name}:$targetCode:';
    final outputs = List<String>.filled(candidateIndices.length, '');
    final uncachedPositions = <int>[];

    for (var pos = 0; pos < candidateIndices.length; pos++) {
      final original = blocks[candidateIndices[pos]].originalText.trim();
      final hit = _readCache('$cachePrefix$original');
      if (hit != null) {
        outputs[pos] = hit;
      } else {
        uncachedPositions.add(pos);
      }
    }

    List<TranslatedTextBlock> assemble(List<({Color bg, Color fg})> colors) {
      final result = <TranslatedTextBlock>[];
      for (var pos = 0; pos < candidateIndices.length; pos++) {
        final translated = outputs[pos].trim();
        if (translated.isEmpty) continue;
        final block = blocks[candidateIndices[pos]];
        // 译文与原文完全一致（如软件名、命令、已是目标语言）时保留原图高清字样。
        if (translated.toLowerCase() ==
            block.originalText.trim().toLowerCase()) {
          continue;
        }
        final palette = colors[pos];
        final range = rowRanges[pos];
        final rowBgs = range.start >= 0
            ? [
                for (var r = 0; r < range.count; r++)
                  colors[range.start + r].bg,
              ]
            : const <Color>[];
        result.add(
          TranslatedTextBlock(
            bounds: block.bounds,
            originalText: block.originalText,
            translatedText: translated,
            backgroundColor: palette.bg,
            foregroundColor: palette.fg,
            lineCount: block.lineCount,
            textAlign: block.textAlign,
            sourceRows: block.sourceRows,
            sourceRowBackgrounds: rowBgs,
            sourceFontSize: block.sourceFontSize,
          ),
        );
      }
      return result;
    }

    void emitPartialIfReady() {
      if (onPartialBlocks == null || cancelToken.isCancelled) return;
      final colors = resolvedColors;
      if (colors == null) return;
      final built = assemble(colors);
      if (built.isNotEmpty) {
        onPartialBlocks(built);
      }
    }

    // 命中缓存的块待配色就绪后立刻先行渲染。
    if (onPartialBlocks != null &&
        uncachedPositions.length < candidateIndices.length) {
      unawaited(
        colorsFuture.then((colors) {
          resolvedColors = colors;
          emitPartialIfReady();
        }).catchError((Object _) {}),
      );
    }

    if (uncachedPositions.isNotEmpty) {
      await _translateBlocksConcurrent(
        blocks: blocks,
        candidateIndices: candidateIndices,
        uncachedPositions: uncachedPositions,
        outputs: outputs,
        cachePrefix: cachePrefix,
        engine: engine,
        targetCode: targetCode,
        targetName: targetName,
        translationService: translationService,
        aiTranslationService: aiTranslationService,
        aiModel: aiModel,
        apiKey: apiKey,
        cancelToken: cancelToken,
        onUpdated: emitPartialIfReady,
      );
    }

    final colors = resolvedColors ?? await colorsFuture;
    return assemble(colors);
  }

  static Future<void> _translateBlocksConcurrent({
    required List<ImageTextBlock> blocks,
    required List<int> candidateIndices,
    required List<int> uncachedPositions,
    required List<String> outputs,
    required String cachePrefix,
    required TranslationEngine engine,
    required String targetCode,
    required String targetName,
    required TranslationService translationService,
    AiTranslationService? aiTranslationService,
    ({AiProvider provider, AiModel model})? aiModel,
    String? apiKey,
    required CancelToken cancelToken,
    required VoidCallback onUpdated,
  }) async {
    final (maxBatchChars, maxBatchBlocks) = switch (engine) {
      TranslationEngine.google => (2200, 30),
      // 必应网页端单次硬上限 1000 字且长包易走慢速 LLM，小批次 + 并发更快。
      TranslationEngine.bing => (560, 14),
      TranslationEngine.bilibili => (1800, 25),
      TranslationEngine.ai => (2200, 25),
    };

    final batches = <List<int>>[];
    var start = 0;
    while (start < uncachedPositions.length) {
      final batch = <int>[];
      var chars = 0;
      while (start < uncachedPositions.length) {
        final pos = uncachedPositions[start];
        final len = blocks[candidateIndices[pos]].originalText.length + 12;
        if (batch.isNotEmpty &&
            (chars + len > maxBatchChars || batch.length >= maxBatchBlocks)) {
          break;
        }
        batch.add(pos);
        chars += len;
        start++;
      }
      batches.add(batch);
    }

    final isStreaming =
        engine == TranslationEngine.ai || engine == TranslationEngine.bilibili;

    Future<void> runBatch(List<int> batch) async {
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
      final payload = StringBuffer();
      for (final pos in batch) {
        final sanitized = blocks[candidateIndices[pos]].originalText.replaceAll(
          '\n',
          ' ',
        );
        payload.writeln('[$pos] $sanitized');
      }
      final expectedSet = batch.toSet();
      final marker = RegExp(r'^\s*[\[【]\s*(\d+)\s*[\]】]\s*(.*)$');
      final fullBuffer = StringBuffer();
      var parsedCursor = 0;

      void absorbStreamingLines() {
        if (!isStreaming) return;
        final raw = fullBuffer.toString();
        final lastNl = raw.lastIndexOf('\n');
        if (lastNl <= parsedCursor) return;
        final slice = raw.substring(parsedCursor, lastNl);
        parsedCursor = lastNl + 1;
        var changed = false;
        for (final line in slice.split('\n')) {
          final m = marker.firstMatch(line.trim());
          if (m == null) continue;
          final pos = int.tryParse(m.group(1)!);
          final text = m.group(2)!.trim();
          if (pos != null && expectedSet.contains(pos) && text.isNotEmpty) {
            outputs[pos] = text;
            _writeCache(
              '$cachePrefix${blocks[candidateIndices[pos]].originalText.trim()}',
              text,
            );
            changed = true;
          }
        }
        if (changed) onUpdated();
      }

      await _streamSingleBatch(
        engine: engine,
        payload: payload.toString().trim(),
        targetCode: targetCode,
        targetName: targetName,
        translationService: translationService,
        aiTranslationService: aiTranslationService,
        aiModel: aiModel,
        apiKey: apiKey,
        cancelToken: cancelToken,
        onChunk: (delta) {
          fullBuffer.write(delta);
          absorbStreamingLines();
        },
      );

      final parsed = parseIndexedTranslations(fullBuffer.toString(), batch);
      var changed = false;
      for (final entry in parsed.entries) {
        if (outputs[entry.key] != entry.value) {
          outputs[entry.key] = entry.value;
          changed = true;
        }
        _writeCache(
          '$cachePrefix${blocks[candidateIndices[entry.key]].originalText.trim()}',
          entry.value,
        );
      }
      if (changed) onUpdated();
    }

    const maxConcurrency = 3;
    if (batches.length <= 1) {
      for (final batch in batches) {
        await runBatch(batch);
      }
      return;
    }

    var nextIdx = 0;
    Object? firstError;
    StackTrace? firstStack;
    final workerCount = math.min(maxConcurrency, batches.length);

    Future<void> worker() async {
      while (true) {
        if (firstError != null || cancelToken.isCancelled) return;
        if (nextIdx >= batches.length) return;
        final batch = batches[nextIdx++];
        try {
          await runBatch(batch);
        } catch (error, stackTrace) {
          if (firstError == null) {
            firstError = error;
            firstStack = stackTrace;
          }
          return;
        }
      }
    }

    await Future.wait([for (var i = 0; i < workerCount; i++) worker()]);
    if (cancelToken.isCancelled) throw cancelToken.cancelError!;
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStack!);
    }
  }

  static Future<void> _streamSingleBatch({
    required TranslationEngine engine,
    required String payload,
    required String targetCode,
    required String targetName,
    required TranslationService translationService,
    AiTranslationService? aiTranslationService,
    ({AiProvider provider, AiModel model})? aiModel,
    String? apiKey,
    required CancelToken cancelToken,
    required void Function(String chunk) onChunk,
  }) async {
    if (engine == TranslationEngine.ai) {
      if (aiTranslationService == null ||
          aiModel == null ||
          apiKey == null ||
          apiKey.trim().isEmpty) {
        throw const TranslationException(TranslationFailure.unavailable);
      }
      await for (final delta in aiTranslationService.translateStream(
        provider: aiModel.provider,
        model: aiModel.model,
        apiKey: apiKey.trim(),
        text:
            '请逐行将下面带编号 [数字] 的图片文本翻译为$targetName，严格保留每行开头的 [数字] 编号，不要合并或遗漏行，不要添加解释：\n\n$payload',
        targetLanguage: targetName,
      )) {
        if (cancelToken.isCancelled) throw cancelToken.cancelError!;
        onChunk(delta);
      }
      return;
    }

    await for (final chunk in translationService.translate(
      engine: engine,
      text: payload,
      targetCode: targetCode,
      targetName: targetName,
      cancelToken: cancelToken,
    )) {
      if (cancelToken.isCancelled) throw cancelToken.cancelError!;
      onChunk(chunk);
    }
  }

  /// 解析带 `[index]` 编号的批量译文，兼容全角括号 `【index】` 和行序回退。
  static Map<int, String> parseIndexedTranslations(
    String raw,
    List<int> expectedIndices,
  ) {
    final result = <int, String>{};
    final expectedSet = expectedIndices.toSet();
    final marker = RegExp(r'^\s*[\[【]\s*(\d+)\s*[\]】]\s*(.*)$');
    final lines = raw
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty)
        .toList();

    for (final line in lines) {
      final m = marker.firstMatch(line);
      if (m != null) {
        final idx = int.tryParse(m.group(1)!);
        final text = m.group(2)!.trim();
        if (idx != null && expectedSet.contains(idx) && text.isNotEmpty) {
          result[idx] = text;
        }
      }
    }

    // 若翻译引擎丢掉了编号标记，但返回行数与批次完全一致，按顺序回退对齐。
    if (result.isEmpty && lines.length == expectedIndices.length) {
      for (var i = 0; i < expectedIndices.length; i++) {
        result[expectedIndices[i]] = lines[i];
      }
    }
    return result;
  }

  /// 仅供测试统计文本排版触发次数，验证下滑/缩放期间命中缓存不重复排版。
  @visibleForTesting
  static int debugTextLayoutCount = 0;

  /// 将覆盖式译文按 [canvasSize] 预先录制为矢量 [ui.Picture]。
  /// 调用方负责在替换或销毁时调用 `picture.dispose()`。
  static ui.Picture recordTranslatedBlocksPicture({
    required Size canvasSize,
    required Size imageSize,
    required List<TranslatedTextBlock> blocks,
    double opacity = 1.0,
  }) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    paintTranslatedBlocks(
      canvas,
      displayRect: Offset.zero & canvasSize,
      imageSize: imageSize,
      blocks: blocks,
      opacity: opacity,
    );
    return recorder.endRecording();
  }

  /// 在任意画布上高清矢量绘制覆盖式译文（Smart Merge：逐行背景擦除 + 原文字号约束 + 对齐还原）。
  static void paintTranslatedBlocks(
    Canvas canvas, {
    required Rect displayRect,
    required Size imageSize,
    required List<TranslatedTextBlock> blocks,
    double opacity = 1.0,
  }) {
    if (blocks.isEmpty ||
        displayRect.isEmpty ||
        imageSize.isEmpty ||
        opacity <= 0) {
      return;
    }
    final scaleX = displayRect.width / imageSize.width;
    final scaleY = displayRect.height / imageSize.height;

    Rect mapToDisplay(Rect r) => Rect.fromLTRB(
      displayRect.left + r.left * scaleX,
      displayRect.top + r.top * scaleY,
      displayRect.left + r.right * scaleX,
      displayRect.top + r.bottom * scaleY,
    );

    for (final block in blocks) {
      final raw = mapToDisplay(block.bounds);
      // 轻微扩边覆盖原字边缘抗锯齿毛边，同时保持克制避免盖住邻近图标。
      final padX = math.max(1.5, raw.height * 0.05);
      final padY = math.max(1.5, raw.height * 0.05);
      final fillRect = Rect.fromLTRB(
        math.max(displayRect.left, raw.left - padX),
        math.max(displayRect.top, raw.top - padY),
        math.min(displayRect.right, raw.right + padX),
        math.min(displayRect.bottom, raw.bottom + padY),
      );
      if (fillRect.width < 4 || fillRect.height < 4) continue;

      final radius = math.min(4.0, fillRect.height * 0.16);
      final rrect = RRect.fromRectAndRadius(fillRect, Radius.circular(radius));

      // 1. 先按原文字号上限二分排版译文，精确获取重排后每行译文的实际占位。
      final availW = math.max(4.0, fillRect.width - 4.0);
      final availH = math.max(4.0, fillRect.height - 1.0);
      final fontCap = block.sourceFontSize != null
          ? block.sourceFontSize! * scaleY * 1.08
          : null;
      final painter = _fitTextPainter(
        text: block.translatedText,
        color: block.foregroundColor.withValues(alpha: opacity),
        maxWidth: availW,
        maxHeight: availH,
        lineCountHint: block.lineCount,
        textAlign: block.textAlign,
        maxFontCap: fontCap,
      );

      try {
        final double dx;
        switch (block.textAlign) {
          case TextAlign.center:
            dx =
                fillRect.left +
                2.0 +
                math.max(0.0, (availW - painter.width) / 2);
          case TextAlign.right:
          case TextAlign.end:
            dx = fillRect.left + 2.0 + math.max(0.0, availW - painter.width);
          default:
            dx = fillRect.left + 2.0;
        }
        final dy =
            fillRect.top + math.max(0.0, (fillRect.height - painter.height) / 2);

        // 2. 精准擦除原文与承载译文：
        //    - 多行段落先按原每行实际位置逐行涂底擦除原文，再仅在重排后译文行实际落点下补底色，
        //      避免把末行右侧、首行缩进左侧的空白区域或邻近图标盖成一整块大矩形；
        //    - 单行块保持整洁圆角胶囊覆底。
        if (block.sourceRows.length > 1) {
          final dispRows = <Rect>[];
          final dispColors = <Color>[];
          for (var r = 0; r < block.sourceRows.length; r++) {
            final rowDisp = mapToDisplay(block.sourceRows[r]);
            final rPadX = math.max(1.5, rowDisp.height * 0.08);
            final rPadY = math.max(1.5, rowDisp.height * 0.12);
            final rowFill = Rect.fromLTRB(
              math.max(displayRect.left, rowDisp.left - rPadX),
              math.max(displayRect.top, rowDisp.top - rPadY),
              math.min(displayRect.right, rowDisp.right + rPadX),
              math.min(displayRect.bottom, rowDisp.bottom + rPadY),
            );
            final rowColor = r < block.sourceRowBackgrounds.length
                ? block.sourceRowBackgrounds[r]
                : block.backgroundColor;
            dispRows.add(rowFill);
            dispColors.add(rowColor);
            final rowRadius = math.min(3.5, rowFill.height * 0.18);
            canvas.drawRRect(
              RRect.fromRectAndRadius(rowFill, Radius.circular(rowRadius)),
              Paint()..color = rowColor.withValues(alpha: opacity),
            );
          }

          Color nearestRowColor(double centerY) {
            var bestIdx = 0;
            var bestDist = double.infinity;
            for (var r = 0; r < dispRows.length; r++) {
              final d = (dispRows[r].center.dy - centerY).abs();
              if (d < bestDist) {
                bestDist = d;
                bestIdx = r;
              }
            }
            return dispColors[bestIdx];
          }

          final lineMetrics = painter.computeLineMetrics();
          if (lineMetrics.isNotEmpty) {
            for (final m in lineMetrics) {
              if (m.width <= 0 || m.height <= 0) continue;
              final lineTop = dy + m.baseline - m.ascent;
              final lineBottom = dy + m.baseline + m.descent;
              final lineLeft = dx + m.left;
              final lineRight = lineLeft + m.width;
              final lPadX = math.max(2.0, m.height * 0.1);
              final lPadY = math.max(1.5, m.height * 0.12);
              final lineFill = Rect.fromLTRB(
                math.max(fillRect.left, lineLeft - lPadX),
                math.max(fillRect.top, lineTop - lPadY),
                math.min(fillRect.right, lineRight + lPadX),
                math.min(fillRect.bottom, lineBottom + lPadY),
              );
              if (lineFill.width <= 0 || lineFill.height <= 0) continue;
              final bgColor = nearestRowColor(lineFill.center.dy);
              final lineRadius = math.min(3.5, lineFill.height * 0.18);
              canvas.drawRRect(
                RRect.fromRectAndRadius(lineFill, Radius.circular(lineRadius)),
                Paint()..color = bgColor.withValues(alpha: opacity),
              );
            }
          } else {
            canvas.drawRRect(
              rrect,
              Paint()..color = block.backgroundColor.withValues(alpha: opacity),
            );
          }
        } else {
          canvas.drawRRect(
            rrect,
            Paint()..color = block.backgroundColor.withValues(alpha: opacity),
          );
        }

        // 3. 按原文对齐方式高清矢量绘制译文。
        canvas.save();
        canvas.clipRRect(rrect);
        painter.paint(canvas, Offset(dx, dy));
        canvas.restore();
      } finally {
        painter.dispose();
      }
    }
  }

  static TextPainter _fitTextPainter({
    required String text,
    required Color color,
    required double maxWidth,
    required double maxHeight,
    required int lineCountHint,
    required TextAlign textAlign,
    double? maxFontCap,
  }) {
    final minFont = math.min(8.0, maxHeight * 0.7);
    final rawMax = math.min(
      maxHeight / math.max(1, lineCountHint) * 0.94,
      64.0,
    );
    final cappedMax = maxFontCap != null && maxFontCap.isFinite && maxFontCap > 0
        ? math.min(rawMax, maxFontCap)
        : rawMax;
    final maxFont = math.max(minFont, cappedMax);
    final lineHeight = lineCountHint > 1 ? 1.18 : 1.08;

    TextPainter build(double fontSize) {
      debugTextLayoutCount++;
      final tp = TextPainter(
        text: TextSpan(
          text: text,
          style: TextStyle(
            color: color,
            fontSize: fontSize,
            height: lineHeight,
            fontWeight: FontWeight.w500,
          ),
        ),
        textDirection: TextDirection.ltr,
        textAlign: textAlign,
      )..layout(maxWidth: maxWidth);
      return tp;
    }

    var lo = minFont;
    var hi = maxFont;
    var best = build(lo);
    for (var iter = 0; iter < 9; iter++) {
      final mid = (lo + hi) / 2;
      final candidate = build(mid);
      if (candidate.height <= maxHeight && candidate.width <= maxWidth + 0.5) {
        best.dispose();
        best = candidate;
        lo = mid;
      } else {
        candidate.dispose();
        hi = mid;
      }
    }
    return best;
  }

  /// 将原图与矢量译文层光栅化合成为一张高清 PNG，供「保存译图」使用。
  static Future<Uint8List> renderTranslatedPng(
    ui.Image baseImage,
    List<TranslatedTextBlock> blocks,
  ) async {
    final w = baseImage.width;
    final h = baseImage.height;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    final rect = Rect.fromLTWH(0, 0, w.toDouble(), h.toDouble());
    canvas.drawImage(baseImage, Offset.zero, Paint());
    paintTranslatedBlocks(
      canvas,
      displayRect: rect,
      imageSize: Size(w.toDouble(), h.toDouble()),
      blocks: blocks,
    );
    final picture = recorder.endRecording();
    final rendered = await picture.toImage(w, h);
    picture.dispose();
    try {
      final data = await rendered.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw const FormatException('无法编码译图 PNG');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      rendered.dispose();
    }
  }
}

class _ColorBucket {
  int rSum = 0;
  int gSum = 0;
  int bSum = 0;
  int weight = 0;

  ({int r, int g, int b}) get average => weight == 0
      ? (r: 255, g: 255, b: 255)
      : (
          r: (rSum ~/ weight).clamp(0, 255),
          g: (gSum ~/ weight).clamp(0, 255),
          b: (bSum ~/ weight).clamp(0, 255),
        );
}
