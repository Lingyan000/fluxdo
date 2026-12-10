import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html;

import '../utils/emoji_shortcodes.dart';
import '../utils/url_helper.dart';
import 'discourse/discourse_service.dart';
import 'topic_preview_preloader.dart';

/// 话题正文摘要及媒体数据结构
class TopicExcerptData {
  final String text;
  final List<String> imageUrls;

  const TopicExcerptData({required this.text, this.imageUrls = const []});

  bool get isEmpty => text.isEmpty && imageUrls.isEmpty;
  bool get isNotEmpty => !isEmpty;
}

class _ParsedExcerptRaw {
  const _ParsedExcerptRaw({required this.text, this.rawImageSrcs = const []});

  final String text;
  final List<String> rawImageSrcs;

  bool get isEmpty => text.isEmpty && rawImageSrcs.isEmpty;
  bool get isNotEmpty => !isEmpty;

  List<String> resolveImages({
    String? coverUrl,
    int maxCount = TopicExcerptService._defaultMaxImages,
  }) {
    if (maxCount <= 0) return const [];
    final results = <String>[];
    final seen = <String>{};
    final trimmedCover = coverUrl?.trim();
    if (trimmedCover != null && trimmedCover.isNotEmpty) {
      final resolvedCover = UrlHelper.resolveUrlWithCdn(trimmedCover);
      seen.add(resolvedCover);
      results.add(resolvedCover);
      if (results.length >= maxCount) {
        return List.unmodifiable(results);
      }
    }
    for (final src in rawImageSrcs) {
      final resolved = UrlHelper.resolveUrlWithCdn(src);
      if (seen.add(resolved)) {
        results.add(resolved);
        if (results.length >= maxCount) break;
      }
    }
    return results.isEmpty ? const [] : List.unmodifiable(results);
  }

  TopicExcerptData toExcerptData({
    int maxImages = TopicExcerptService._defaultMaxImages,
  }) => TopicExcerptData(
    text: text,
    imageUrls: resolveImages(maxCount: maxImages),
  );
}

/// 话题正文摘要服务：负责 HTML 正文清洗、媒体图片提取、文本缓存与异步按需获取。
/// 适用于类似 X（推特）首页信息流的长文智能截断展示与媒体图片网格。
class TopicExcerptService {
  static final TopicExcerptService _instance = TopicExcerptService._internal();
  factory TopicExcerptService() => _instance;
  TopicExcerptService._internal();

  /// 内存 LRU 缓存：topicId -> 单次解析后的文本与原始图片 src（读取时按最新 CDN 解析）
  final Map<int, _ParsedExcerptRaw> _cache = {};
  static const int _maxCacheSize = 500;

  /// 列表短摘要单次解析 LRU 缓存：rawHtml -> 文本与原始图片 src（读取时按最新 CDN 解析）
  /// 与完整首楼缓存分离，避免覆盖完整首楼缓存或在列表摘要变化时命中旧值。
  final Map<String, _ParsedExcerptRaw> _fallbackCache = {};
  static const int _maxFallbackCacheSize = 500;

  /// 在途异步拉取任务，避免同一话题并发重复请求
  final Map<int, Future<_ParsedExcerptRaw?>> _inFlight = {};

  /// 记录加载失败的话题 ID（15 秒内不重试，避免网络错误时死循环拉取）
  final Map<int, DateTime> _failedCooldown = {};
  static const Duration _failedCooldownDuration = Duration(seconds: 15);

  /// 最大并发网络请求数
  static const int _maxConcurrent = 4;
  int _currentRunning = 0;
  final List<Future<void> Function()> _pendingQueue = [];

  static const int _defaultMaxImages = 4;
  static final RegExp _multiNewlineRegex = RegExp(r'\n{3,}');
  static const Set<String> _blockTags = {
    'p',
    'div',
    'h1',
    'h2',
    'h3',
    'h4',
    'h5',
    'h6',
    'tr',
    'li',
    'pre',
    'blockquote',
    'ul',
    'ol',
  };

  /// 仅测试用：记录实际调用 `html.parseFragment` 的次数，用于验证单次解析与缓存命中。
  @visibleForTesting
  static int debugDomParseCount = 0;

  static bool _isHiddenElement(dom.Element element) {
    final tag = element.localName;
    if (tag == 'script' || tag == 'style' || tag == 'template') return true;
    final classes = element.classes;
    if (classes.contains('spoiler')) return true;
    if (tag == 'aside' && classes.contains('quote')) return true;
    return false;
  }

  /// 检测是否存在未成对的孤立 UTF-16 代理码元（0xD800..0xDFFF）：
  /// `html` 解析器会把孤立代理替换为 U+FFFD，出现时必须回退 DOM 解析以保持 100% 等价。
  static bool _hasLoneSurrogate(String text) {
    final len = text.length;
    for (var i = 0; i < len; i++) {
      final cu = text.codeUnitAt(i);
      if (cu >= 0xD800 && cu <= 0xDBFF) {
        if (i + 1 >= len) return true;
        final next = text.codeUnitAt(i + 1);
        if (next < 0xDC00 || next > 0xDFFF) return true;
        i++;
      } else if (cu >= 0xDC00 && cu <= 0xDFFF) {
        return true;
      }
    }
    return false;
  }

  static String _normalizeExtractedText(String rawText) {
    var text = rawText
        .split('\n')
        .map((line) => line.trim())
        .join('\n');
    text = text.replaceAll(_multiNewlineRegex, '\n\n');
    text = text.trim();

    // 限制单条摘要长度，防止极端长文消耗过多排版内存
    if (text.length > 2000) {
      text = '${text.substring(0, 2000)}...';
    }
    return text;
  }

  /// 单次 DOM 解析，产出清洗后的纯文本与通过过滤的原始图片 `src` 列表（不固化 CDN）。
  static _ParsedExcerptRaw _parseHtmlRaw(
    String? raw, {
    bool extractText = true,
    bool collectImages = true,
  }) {
    if (raw == null || raw.isEmpty) {
      return const _ParsedExcerptRaw(text: '');
    }

    // 纯文本快路径：无标签、无实体、无特殊预处理字符且无孤立 UTF-16 代理码元时跳过 DOM 构建
    if (!raw.contains('<') &&
        !raw.contains('&') &&
        !raw.contains('\r') &&
        !raw.contains('\u0000') &&
        !_hasLoneSurrogate(raw)) {
      return _ParsedExcerptRaw(
        text: extractText ? _normalizeExtractedText(raw) : '',
      );
    }

    debugDomParseCount++;
    final fragment = html.parseFragment(raw);
    final buffer = extractText ? StringBuffer() : null;
    // LinkedHashSet 保持插入顺序且均摊 O(1) 查重，避免大量不同图片 URL 触发 O(n²)。
    final rawSrcs = collectImages ? <String>{} : null;

    void walk(dom.Node node) {
      if (node is dom.Text) {
        buffer?.write(node.data);
        return;
      }
      if (node is dom.Element) {
        if (_isHiddenElement(node)) return;
        final tag = node.localName;
        if (tag == 'br') {
          buffer?.writeln();
          return;
        }
        if (tag == 'img') {
          final classes = node.classes;
          if (classes.contains('emoji')) {
            if (buffer != null) {
              final label = node.attributes['alt'] ?? node.attributes['title'];
              if (label != null && emojiShortcodeRegex.hasMatch(label)) {
                buffer.write(label);
              }
            }
            return;
          }
          if (rawSrcs != null) {
            final src = node.attributes['src'] ?? '';
            if (src.isNotEmpty &&
                !classes.contains('avatar') &&
                !classes.contains('site-icon') &&
                !src.contains('/images/emoji/') &&
                !(Uri.tryParse(src)?.path.toLowerCase().endsWith('.svg') ??
                    false)) {
              rawSrcs.add(src);
            }
          }
          return;
        }
        final isBlock = buffer != null && _blockTags.contains(tag);
        if (isBlock) buffer.writeln();
        if (buffer != null && tag == 'li') buffer.write('• ');
        for (final child in node.nodes) {
          walk(child);
        }
        if (isBlock) buffer.writeln();
        return;
      }
      for (final child in node.nodes) {
        walk(child);
      }
    }

    walk(fragment);

    final text = buffer == null
        ? ''
        : _normalizeExtractedText(buffer.toString());
    return _ParsedExcerptRaw(
      text: text,
      rawImageSrcs: rawSrcs == null || rawSrcs.isEmpty
          ? const []
          : List<String>.unmodifiable(rawSrcs),
    );
  }

  /// 单次 DOM 解析，同时产出清洗后的纯文本与按当前 CDN 解析的媒体图片链接列表。
  /// 跳过引用与未揭示 spoiler/script/style/template 子树，保持与原规则等价。
  static TopicExcerptData parseHtml(
    String? raw, {
    int maxImages = _defaultMaxImages,
    bool extractText = true,
    bool collectImages = true,
  }) {
    final parsed = _parseHtmlRaw(
      raw,
      extractText: extractText,
      collectImages: collectImages && maxImages > 0,
    );
    return parsed.toExcerptData(maxImages: maxImages);
  }

  /// 清洗 Discourse 的 HTML/Cooked 内容为适合推特式信息流阅读的纯文本
  static String cleanExcerpt(String? raw) {
    return _parseHtmlRaw(raw, collectImages: false).text;
  }

  /// 从 Cooked/HTML 内容中提取媒体图片链接（最多 4 张，过滤 emoji 与小图标）。
  /// `maxCount <= 0` 时返回空列表。
  static List<String> extractImages(
    String? rawHtml, {
    int maxCount = _defaultMaxImages,
  }) {
    if (rawHtml == null || rawHtml.isEmpty || maxCount <= 0) return const [];
    return _parseHtmlRaw(
      rawHtml,
      extractText: false,
    ).resolveImages(maxCount: maxCount);
  }

  _ParsedExcerptRaw _parseFallbackCached(String fallbackRaw) {
    final cached = _fallbackCache.remove(fallbackRaw);
    if (cached != null) {
      _fallbackCache[fallbackRaw] = cached;
      return cached;
    }
    final parsed = _parseHtmlRaw(fallbackRaw);
    if (_fallbackCache.length >= _maxFallbackCacheSize) {
      _fallbackCache.remove(_fallbackCache.keys.first);
    }
    _fallbackCache[fallbackRaw] = parsed;
    return parsed;
  }

  /// 完整首楼优先；缺少文字或图片时按需回退列表内容，列表数据不写入主缓存。
  /// 所有缓存条目仅存原始图片 `src`，读取时按最新 CDN 配置解析，避免切换 CDN 后返回旧链接。
  TopicExcerptData? _withListData(
    _ParsedExcerptRaw? data, {
    String? fallbackRaw,
    String? fallbackImageUrl,
  }) {
    final hasDataText = data != null && data.text.isNotEmpty;
    final dataImages = data != null && data.rawImageSrcs.isNotEmpty
        ? data.resolveImages()
        : const <String>[];
    final hasDataImages = dataImages.isNotEmpty;

    // 完整首楼缓存文字与图片均齐全时直接返回，避免无意义解析列表内容
    if (hasDataText && hasDataImages) {
      return TopicExcerptData(text: data.text, imageUrls: dataImages);
    }

    _ParsedExcerptRaw? parsedFallback;
    if (fallbackRaw != null && fallbackRaw.isNotEmpty) {
      parsedFallback = _parseFallbackCached(fallbackRaw);
    }

    final List<String> images;
    if (hasDataImages) {
      images = dataImages;
    } else if (parsedFallback != null) {
      images = parsedFallback.resolveImages(coverUrl: fallbackImageUrl);
    } else {
      final cover = fallbackImageUrl?.trim();
      images = (cover != null && cover.isNotEmpty)
          ? List.unmodifiable([UrlHelper.resolveUrlWithCdn(cover)])
          : const <String>[];
    }

    final text = hasDataText ? data.text : (parsedFallback?.text ?? '');
    if (text.isEmpty && images.isEmpty) return null;
    return TopicExcerptData(text: text, imageUrls: images);
  }

  TopicExcerptData? getCached(
    int topicId, {
    String? fallbackRaw,
    String? fallbackImageUrl,
  }) {
    final cached = _cache.remove(topicId);
    if (cached != null) {
      _cache[topicId] = cached;
      return _withListData(
        cached,
        fallbackRaw: fallbackRaw,
        fallbackImageUrl: fallbackImageUrl,
      );
    }

    return _withListData(
      null,
      fallbackRaw: fallbackRaw,
      fallbackImageUrl: fallbackImageUrl,
    );
  }

  /// 异步获取话题正文摘要与图片：
  /// 1. 优先读取内存缓存
  /// 默认只使用已有内容；显式允许后才请求首楼，失败时保留列表摘要。
  Future<TopicExcerptData?> getOrFetchExcerpt(
    int topicId, {
    String? fallbackRaw,
    String? fallbackImageUrl,
    DiscourseService? service,
    bool allowFetch = false,
  }) async {
    final cached = _cache[topicId];
    TopicExcerptData? withFallback(_ParsedExcerptRaw? data) => _withListData(
      data,
      fallbackRaw: fallbackRaw,
      fallbackImageUrl: fallbackImageUrl,
    );
    if (cached != null) {
      return getCached(
        topicId,
        fallbackRaw: fallbackRaw,
        fallbackImageUrl: fallbackImageUrl,
      );
    }

    if (!allowFetch || service == null) return withFallback(null);

    // 冷却检查：近期请求失败过则暂不重试
    final failedAt = _failedCooldown[topicId];
    if (failedAt != null &&
        DateTime.now().difference(failedAt) < _failedCooldownDuration) {
      return withFallback(null);
    }

    // 优先复用正在进行的网络任务
    if (_inFlight.containsKey(topicId)) {
      return withFallback(await _inFlight[topicId]);
    }

    final completer = Completer<_ParsedExcerptRaw?>();
    _inFlight[topicId] = completer.future;

    _scheduleFetch(() async {
      try {
        // 先检查是否有在途的预加载任务
        final cooked =
            await (TopicPreviewPreloader.take(topicId) ??
                service.getTopicFirstPostCooked(topicId));

        if (cooked != null && cooked.isNotEmpty) {
          final parsed = _parseHtmlRaw(cooked);
          if (parsed.isNotEmpty) {
            _putCache(topicId, parsed);
            _failedCooldown.remove(topicId);
            completer.complete(parsed);
            return;
          }
        }
        _failedCooldown[topicId] = DateTime.now();
        completer.complete(null);
      } catch (e) {
        _failedCooldown[topicId] = DateTime.now();
        completer.complete(null);
      } finally {
        _inFlight.remove(topicId);
      }
    });

    return withFallback(await completer.future);
  }

  void _scheduleFetch(Future<void> Function() task) {
    if (_currentRunning < _maxConcurrent) {
      _currentRunning++;
      _runTask(task);
    } else {
      _pendingQueue.add(task);
    }
  }

  Future<void> _runTask(Future<void> Function() task) async {
    try {
      await task();
    } finally {
      _currentRunning--;
      if (_pendingQueue.isNotEmpty && _currentRunning < _maxConcurrent) {
        final next = _pendingQueue.removeAt(0);
        _currentRunning++;
        _runTask(next);
      }
    }
  }

  void _putCache(int topicId, _ParsedExcerptRaw data) {
    _cache.remove(topicId);
    if (_cache.length >= _maxCacheSize) {
      _cache.remove(_cache.keys.first);
    }
    _cache[topicId] = data;
  }

  /// 清除缓存
  void clear() {
    _cache.clear();
    _fallbackCache.clear();
    _inFlight.clear();
    _failedCooldown.clear();
  }
}
