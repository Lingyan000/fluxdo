import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:fluxdo_js_runtime/fluxdo_js_runtime.dart';

import 'preloaded_data_service.dart';
import 'discourse/discourse_service.dart';

/// Discourse 1:1 cook 服务。
///
/// 在 app 内跑 Discourse 官方 markdown-it cook 管线（与服务端 MiniRacer
/// 同一份 JS，由 tools/discourse-cook-bundle 打成 assets/cook/discourse-cook.js），
/// 把 raw markdown cook 成与服务端一致的 cooked HTML，供编辑器预览直接
/// 喂 FluxdoRender。
///
/// 失败面（web 平台 / bundle eval 失败 / 站点数据未加载 / JS 抛错）统一
/// 返回 null，由调用方降级到旧的 Dart 近似预览管线。
class DiscourseCookService {
  static final DiscourseCookService _instance =
      DiscourseCookService._internal();
  factory DiscourseCookService() => _instance;
  DiscourseCookService._internal();

  JsWorker? _engine;
  Future<bool>? _initFuture;
  bool _unavailable = false;

  /// 预热：编辑器打开时 fire-and-forget 调用，把「读 551K bundle + eval +
  /// init 站点数据」的开销挪到用户切预览之前。
  void warmUp() {
    unawaited(ensureInitialized());
  }

  /// 幂等初始化。失败后置为不可用（本次进程内不再重试 eval 大 bundle，
  /// 站点数据缺失导致的失败除外——那种情况保留重试机会）。
  Future<bool> ensureInitialized() {
    if (_unavailable) return Future.value(false);
    return _initFuture ??= _initialize().then((ok) {
      if (!ok) _initFuture = null; // 允许下次重试（如站点数据晚到）
      return ok;
    });
  }

  Future<bool> _initialize() async {
    if (!JsWorker.isSupported) {
      _unavailable = true;
      return false;
    }

    // 1. 站点数据（cook 需要 siteSettings/site/customEmoji/baseUri）
    final preloaded = PreloadedDataService();
    Map<String, dynamic>? siteSettings;
    Map<String, dynamic>? site;
    try {
      await preloaded.ensureLoaded();
      siteSettings = preloaded.siteSettingsSync;
      site = await preloaded.getSite();
    } catch (e) {
      debugPrint('[DiscourseCook] 站点数据未就绪，暂不初始化: $e');
      return false;
    }
    if (siteSettings == null || site == null) {
      debugPrint('[DiscourseCook] siteSettings/site 为空，暂不初始化');
      return false;
    }

    JsWorker? engine;
    try {
      final bundleJs = await rootBundle.loadString(
        'assets/cook/discourse-cook.js',
      );
      engine = await JsWorker.spawn(
        debugName: 'discourse-cook',
        stackLimit: 1024 * 1024,
      );
      await engine.evaluate(bundleJs, name: 'discourse-cook.js');

      // 3. 注入站点数据建 engine
      final initJson = jsonEncode({
        'baseUri': preloaded.baseUri,
        'siteSettings': siteSettings,
        'site': {
          'censored_regexp': site['censored_regexp'],
          'watched_words_replace': site['watched_words_replace'],
          'watched_words_link': site['watched_words_link'],
          'custom_emoji_translation': site['custom_emoji_translation'],
          'denied_emojis': site['denied_emojis'],
          'markdown_additional_options': site['markdown_additional_options'],
          'hashtag_configurations': site['hashtag_configurations'],
          'hashtag_icons': site['hashtag_icons'],
          'categories': site['categories'],
        },
        'customEmoji': preloaded.customEmoji,
        'tagNames': _extractTagNames(site),
      });
      final initResult = await engine.evaluateString(
        '__fluxdoCook.init(${jsonEncode(initJson)})',
        name: 'cook.init',
      );
      if (initResult != 'ok') throw StateError('cook.init 未就绪');

      _engine = engine;
      engine.onFatal = (_) {
        _engine = null;
        _initFuture = null;
        _oneboxAttempted.clear();
        _inlineOneboxAttempted.clear();
      };
      debugPrint('[DiscourseCook] 初始化完成');
      return true;
    } catch (e) {
      engine?.dispose();
      debugPrint('[DiscourseCook] 初始化异常: $e');
      _unavailable = true;
      return false;
    }
  }

  /// top_tags 兼容新旧格式（对齐 PreloadedDataService.getTopTags）
  static List<String> _extractTagNames(Map<String, dynamic> site) {
    final topTags = site['top_tags'] as List?;
    if (topTags == null) return const [];
    return topTags
        .map((t) => t is Map<String, dynamic> ? (t['name'] as String? ?? '') : t.toString())
        .where((name) => name.isNotEmpty)
        .toList();
  }

  /// cook raw markdown → cooked HTML。任何失败返回 null（调用方降级）。
  Future<String?> cook(String raw) async {
    if (raw.trim().isEmpty) return '';
    if (!await ensureInitialized()) return null;
    final engine = _engine;
    if (engine == null) return null;

    try {
      final cooked = await engine.evaluateString(
        '__fluxdoCook.cook(${jsonEncode(raw)})',
        name: 'cook',
      );
      return postProcessCooked(cooked, baseUri: PreloadedDataService().baseUri);
    } on JsWorkerException {
      debugPrint('[DiscourseCook] cook 失败');
      return null;
    }
  }

  /// 编辑器原文导入：官方独立引擎的版本化 token DTO，不经过 HTML。
  /// 失败返回 null；日志只包含阶段，不记录用户原文或 JS 异常正文。
  Future<Map<String, dynamic>?> parseForEditor(String raw) async {
    try {
      if (!await ensureInitialized()) return null;
      final result = await _engine?.evaluateString(
        '__fluxdoCook.parseForEditor(${jsonEncode(raw)})',
        name: 'cook.parseForEditor',
      );
      if (result == null) return null;
      final data = jsonDecode(result);
      if (data is! Map<String, dynamic> ||
          data['version'] != 1 ||
          data['tokens'] is! List ||
          !(data['tokens'] as List).every(_isEditorToken)) {
        debugPrint('[DiscourseCook] 编辑 token DTO 无效');
        return null;
      }
      return data;
    } catch (_) {
      debugPrint('[DiscourseCook] 编辑 token 解析失败');
      return null;
    }
  }

  static bool _isEditorToken(dynamic value, [int depth = 0]) {
    if (depth >= 256 || value is! Map<String, dynamic>) return false;
    const fields = [
      'type', 'tag', 'nesting', 'attrs', 'content', 'markup', 'info',
      'children', 'meta', 'map', 'block', 'hidden',
    ];
    if (!fields.every(value.containsKey)) return false;
    for (final key in ['type', 'tag', 'content', 'markup', 'info']) {
      if (value[key] is! String) return false;
    }
    if (value['nesting'] is! int ||
        !const [-1, 0, 1].contains(value['nesting']) ||
        value['block'] is! bool || value['hidden'] is! bool) {
      return false;
    }
    if (value.containsKey('leading_space') && value['leading_space'] is! bool) {
      return false;
    }
    final attrs = value['attrs'];
    if (attrs != null && (attrs is! List || !attrs.every((pair) =>
        pair is List && pair.length == 2 && pair[0] is String &&
        (pair[1] is String || pair[1] is num || pair[1] is bool)))) {
      return false;
    }
    final map = value['map'];
    if (map != null && (map is! List || map.length != 2 ||
        map[0] is! int || map[1] is! int ||
        map[0] < 0 || map[1] < map[0])) {
      return false;
    }
    final children = value['children'];
    return children == null || (children is List &&
        children.every((child) => _isEditorToken(child, depth + 1)));
  }

  /// 供测试校验编辑 token DTO 结构（含可选 `leading_space` 布尔字段）。
  @visibleForTesting
  static bool isValidEditorToken(dynamic value) => _isEditorToken(value);

  /// 客户端 cook 输出的 Dart 后处理（纯函数，可单测）。
  ///
  /// mention：客户端 cook 输出 `<span class="mention">@user</span>`（服务端
  /// 的 `<a class="mention">` 是 Ruby 后处理），fluxdo_render 只识别
  /// a.mention → 这里补成锚点，href 确定性拼 {baseUri}/u/{username}。
  /// code/pre 内的同形文本已被 cook 转义成 `&lt;span`，不会误伤。
  @visibleForTesting
  static String postProcessCooked(String cooked, {required String baseUri}) {
    return cooked.replaceAllMapped(_mentionSpanRe, (m) {
      final username = m.group(1)!;
      return '<a class="mention" href="$baseUri/u/$username">@$username</a>';
    });
  }

  static final RegExp _mentionSpanRe = RegExp(
    r'<span class="mention">@([^<]+)</span>',
  );

  // -------------------------------------------------------------------
  // onebox 异步解析（对齐 web composer 预览的 loadOneboxes /
  // applyInlineOneboxes：cook 先输出占位 → 请求端点 → seed 进 JS 引擎
  // 的 oneboxer 缓存 → 重 cook 时占位替换成卡片/标题）
  // -------------------------------------------------------------------

  /// 已请求过的 URL（成功已 seed / 失败不重试），进程级 LRU 上限
  @visibleForTesting
  static const int oneboxAttemptedLimit = 512;
  @visibleForTesting
  static const int inlineOneboxAttemptedLimit = 1024;
  final LinkedHashSet<String> _oneboxAttempted = LinkedHashSet<String>();
  final LinkedHashSet<String> _inlineOneboxAttempted = LinkedHashSet<String>();

  static bool _recordAttempted(
    LinkedHashSet<String> set,
    String url,
    int limit,
  ) {
    if (set.remove(url)) {
      set.add(url);
      return false;
    }
    set.add(url);
    while (set.length > limit) {
      set.remove(set.first);
    }
    return true;
  }

  @visibleForTesting
  bool debugRecordOneboxAttempted(String url) =>
      _recordAttempted(_oneboxAttempted, url, oneboxAttemptedLimit);

  @visibleForTesting
  bool debugRecordInlineOneboxAttempted(String url) => _recordAttempted(
    _inlineOneboxAttempted,
    url,
    inlineOneboxAttemptedLimit,
  );

  @visibleForTesting
  int get debugOneboxAttemptedCount => _oneboxAttempted.length;

  @visibleForTesting
  int get debugInlineOneboxAttemptedCount => _inlineOneboxAttempted.length;

  @visibleForTesting
  bool debugHasOneboxAttempted(String url) => _oneboxAttempted.contains(url);

  @visibleForTesting
  bool debugHasInlineOneboxAttempted(String url) =>
      _inlineOneboxAttempted.contains(url);

  /// 编辑器 Onebox 成功 LRU 缓存（仅缓存成功结果，失败不缓存以支持重试）。
  static const int _kOneboxHtmlCacheLimit = 100;
  static const int _kInlineOneboxCacheLimit = 200;
  final LinkedHashMap<String, String> _oneboxHtmlCache =
      LinkedHashMap<String, String>();
  final LinkedHashMap<String, ({String title, String? cssClass})>
      _inlineOneboxCache =
      LinkedHashMap<String, ({String title, String? cssClass})>();

  Future<String?> Function(
    String url, {
    int? categoryId,
    int? topicId,
    bool refresh,
  })? _oneboxPreviewFetcherOverride;
  Future<Map<String, ({String title, String? cssClass})>> Function(
    List<String> urls, {
    int? categoryId,
    int? topicId,
  })? _inlineOneboxFetcherOverride;

  /// 测试用：清理成功缓存与重置 fetcher override。
  @visibleForTesting
  void resetOneboxCachesForTest({
    Future<String?> Function(
      String url, {
      int? categoryId,
      int? topicId,
      bool refresh,
    })?
    oneboxPreviewFetcher,
    Future<Map<String, ({String title, String? cssClass})>> Function(
      List<String> urls, {
      int? categoryId,
      int? topicId,
    })?
    inlineOneboxFetcher,
  }) {
    _oneboxAttempted.clear();
    _inlineOneboxAttempted.clear();
    _oneboxHtmlCache.clear();
    _inlineOneboxCache.clear();
    _oneboxPreviewFetcherOverride = oneboxPreviewFetcher;
    _inlineOneboxFetcherOverride = inlineOneboxFetcher;
  }

  /// 拉取块级 Onebox HTML（带成功 LRU 缓存；失败不缓存；[refresh] 为 true 绕过缓存）。
  Future<String?> fetchOneboxHtml(
    String url, {
    bool refresh = false,
    int? categoryId,
    int? topicId,
  }) async {
    final trimmedUrl = url.trim();
    if (trimmedUrl.isEmpty) return null;

    if (!refresh) {
      final cached = _oneboxHtmlCache.remove(trimmedUrl);
      if (cached != null) {
        _oneboxHtmlCache[trimmedUrl] = cached;
        return cached;
      }
    }

    final fetcher = _oneboxPreviewFetcherOverride ??
        DiscourseService().fetchOneboxPreview;
    final html = await fetcher(
      trimmedUrl,
      categoryId: categoryId,
      topicId: topicId,
      refresh: refresh,
    );
    if (html == null || !isValidOneboxHtml(html, url: trimmedUrl)) {
      return null;
    }

    _oneboxHtmlCache.remove(trimmedUrl);
    _oneboxHtmlCache[trimmedUrl] = html;
    while (_oneboxHtmlCache.length > _kOneboxHtmlCacheLimit) {
      _oneboxHtmlCache.remove(_oneboxHtmlCache.keys.first);
    }
    return html;
  }

  /// 批量拉取行内 Onebox 标题（带成功 LRU 缓存；仅缓存非空 title 成功条目，失败不缓存）。
  Future<Map<String, ({String title, String? cssClass})>>
      fetchInlineOneboxTitles(
    List<String> urls, {
    int? categoryId,
    int? topicId,
  }) async {
    final result = <String, ({String title, String? cssClass})>{};
    if (urls.isEmpty) return result;

    final missing = <String>[];
    final seen = <String>{};
    for (final raw in urls) {
      final u = raw.trim();
      if (u.isEmpty || !seen.add(u)) continue;
      final cached = _inlineOneboxCache.remove(u);
      if (cached != null) {
        _inlineOneboxCache[u] = cached;
        result[u] = cached;
      } else {
        missing.add(u);
      }
    }

    if (missing.isEmpty) return result;

    final fetcher = _inlineOneboxFetcherOverride ??
        DiscourseService().fetchInlineOneboxes;
    final fetched = await fetcher(
      missing,
      categoryId: categoryId,
      topicId: topicId,
    );
    for (final entry in fetched.entries) {
      if (entry.value.title.isEmpty) continue;
      result[entry.key] = entry.value;
      _inlineOneboxCache.remove(entry.key);
      _inlineOneboxCache[entry.key] = entry.value;
      while (_inlineOneboxCache.length > _kInlineOneboxCacheLimit) {
        _inlineOneboxCache.remove(_inlineOneboxCache.keys.first);
      }
    }
    return result;
  }

  /// 解析 [cooked] 中的未完成 onebox 占位。
  ///
  /// 有任何新结果 seed 进引擎时返回 true（调用方应重 cook 刷新预览）；
  /// 无占位/全部请求过/全部失败返回 false。块级 onebox 串行请求
  /// （服务端限制每用户同时只允许 1 个预览）；行内每批 ≤10。
  Future<bool> resolveOneboxes(String cooked) async {
    final engine = _engine;
    if (engine == null) return false;

    final targets = extractOneboxTargets(cooked);
    var seeded = false;
    final service = DiscourseService();

    // 块级：串行
    for (final url in targets.blockUrls) {
      if (!identical(engine, _engine)) return false;
      if (!_recordAttempted(_oneboxAttempted, url, oneboxAttemptedLimit)) {
        continue;
      }
      final html = await service.fetchOneboxPreview(url);
      if (html == null) continue;
      try {
        await engine.evaluate(
          '__fluxdoCook.seedOnebox(${jsonEncode(url)}, ${jsonEncode(html)})',
          name: 'cook.seedOnebox',
        );
        seeded = true;
      } on JsWorkerException {
        debugPrint('[DiscourseCook] seedOnebox 失败');
      }
    }

    // 行内：分批
    if (!identical(engine, _engine)) return false;
    final pendingInline = targets.inlineUrls
        .where(
          (url) => _recordAttempted(
            _inlineOneboxAttempted,
            url,
            inlineOneboxAttemptedLimit,
          ),
        )
        .toList();
    for (var i = 0; i < pendingInline.length; i += 10) {
      if (!identical(engine, _engine)) return false;
      final batch = pendingInline.sublist(
        i,
        i + 10 > pendingInline.length ? pendingInline.length : i + 10,
      );
      final boxes = await service.fetchInlineOneboxes(batch);
      for (final entry in boxes.entries) {
        try {
          await engine.evaluate(
            '__fluxdoCook.seedInlineOnebox(${jsonEncode(entry.key)}, '
            '${jsonEncode(entry.value.title)}, '
            '${jsonEncode(entry.value.cssClass)})',
            name: 'cook.seedInlineOnebox',
          );
          seeded = true;
        } on JsWorkerException {
          debugPrint('[DiscourseCook] seedInlineOnebox 失败');
        }
      }
    }

    return seeded;
  }

  /// 从 cooked HTML 提取待解析的 onebox 链接（纯函数，可单测）。
  ///
  /// 块级占位：`<a class="onebox">`（cook 时无缓存的裸链接独行）；
  /// 行内占位：`<a class="inline-onebox-loading">`。class 按空白拆 token
  /// 精确匹配，避免 `inline-onebox` 误入块级组。href 做 HTML 实体解码
  /// （引擎缓存键是未转义 URL）。
  @visibleForTesting
  static ({List<String> blockUrls, List<String> inlineUrls})
  extractOneboxTargets(String cooked) {
    final blockUrls = <String>[];
    final inlineUrls = <String>[];
    for (final m in _anchorTagRe.allMatches(cooked)) {
      final attrs = m.group(1)!;
      final classAttr = _classAttrRe.firstMatch(attrs)?.group(1);
      if (classAttr == null) continue;
      final classes = classAttr.split(RegExp(r'\s+'));
      final href = _hrefAttrRe.firstMatch(attrs)?.group(1);
      if (href == null || href.isEmpty) continue;
      final url = _unescapeHtml(href);
      if (classes.contains('onebox')) {
        if (!blockUrls.contains(url)) blockUrls.add(url);
      } else if (classes.contains('inline-onebox-loading')) {
        if (!inlineUrls.contains(url)) inlineUrls.add(url);
      }
    }
    return (blockUrls: blockUrls, inlineUrls: inlineUrls);
  }

  static final RegExp _anchorTagRe = RegExp(r'<a\b([^>]*)>');
  static final RegExp _classAttrRe = RegExp(r'class="([^"]*)"');
  static final RegExp _hrefAttrRe = RegExp(r'href="([^"]*)"');

  static String _unescapeHtml(String text) {
    return text
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'");
  }
}
