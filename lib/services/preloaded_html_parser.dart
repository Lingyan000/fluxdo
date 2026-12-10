import 'dart:convert';

import 'package:flutter/foundation.dart' show compute;

/// 从 Discourse 首页 HTML 中提取出的原始 `data-preloaded` 载荷。
class PreloadedHtmlPayload {
  const PreloadedHtmlPayload({
    required this.raw,
    required this.htmlEntityEncoded,
  });

  final String raw;
  final bool htmlEntityEncoded;
}

/// 统一负责 Discourse `data-preloaded` HTML 节点提取与 JSON 解码。
///
/// `WebViewHttpAdapter`（判定首页响应是否确认登录态）与 `PreloadedDataService`
/// （消费首页预加载数据）共用同一份提取与解码逻辑，并允许前者在后台 isolate
/// 解析完成后将结果透传给后者复用，避免主线程卡顿和重复解码。
class PreloadedHtmlParser {
  PreloadedHtmlParser._();

  static const Set<String> _eagerKeys = {
    'currentUser',
    'siteSettings',
    'site',
    'topicTrackingStateMeta',
    'customEmoji',
  };

  /// 这些 HTML5 rawtext/rcdata/非活动备用容器内部的内容不作为主文档活动节点解析。
  static const Set<String> _rawTextSkipTags = {
    'textarea',
    'style',
    'title',
    'xmp',
    'iframe',
    'noembed',
    'noframes',
    'noscript',
  };

  /// 在 HTML 中以 O(N) 线性扫描定位真正的 `data-preloaded` 节点。
  ///
  /// - 跳过 HTML 注释与 `<textarea>` / `<style>` / `<title>` / `<xmp>` 原始文本区；
  /// - 按 HTML 属性词法逐个解析标签属性，不把其他属性值内的 `id="data-preloaded"`
  ///   或 `data-preloaded="..."` 误判为独立属性；
  /// - 不在每个 `<script>` 上截取剩余全文，避免多脚本页面的平方级复制；
  /// - 兼容新版 `<script id="data-preloaded">...</script>` 与旧版 `data-preloaded="..."`。
  static PreloadedHtmlPayload? extractPayload(String html) {
    final lower = html.toLowerCase();
    var pos = 0;
    final len = html.length;
    PreloadedHtmlPayload? legacyFallback;

    while (pos < len) {
      final lt = html.indexOf('<', pos);
      if (lt < 0) break;

      if (lower.startsWith('<!--', lt)) {
        final commentEnd = html.indexOf('-->', lt + 4);
        if (commentEnd < 0) break;
        pos = commentEnd + 3;
        continue;
      }

      if (lt + 1 >= len) break;
      final first = lower.codeUnitAt(lt + 1);
      if (!_isAsciiLowerLetter(first)) {
        // 闭合标签、声明或普通 `<` 字符，线性跳过。
        if (first == 0x2f || first == 0x21 || first == 0x3f) {
          final end = html.indexOf('>', lt + 2);
          if (end < 0) break;
          pos = end + 1;
        } else {
          pos = lt + 1;
        }
        continue;
      }

      var nameEnd = lt + 2;
      while (nameEnd < len && _isTagNameChar(lower.codeUnitAt(nameEnd))) {
        nameEnd++;
      }
      final tagName = lower.substring(lt + 1, nameEnd);

      if (tagName == 'script') {
        final parsed = _scanOpenTag(
          html,
          lower,
          nameEnd,
          targetAttrLower: 'id',
        );
        if (parsed.tagEnd < 0) break;
        final close = _findClosingTag(lower, parsed.tagEnd + 1, 'script');
        final contentEnd = close == null ? len : close.contentEnd;
        final nextPos = close == null ? len : close.nextPos;

        final idValue = parsed.targetValue;
        if (idValue != null &&
            idValue.toLowerCase() == 'data-preloaded' &&
            contentEnd > parsed.tagEnd + 1) {
          return PreloadedHtmlPayload(
            raw: html.substring(parsed.tagEnd + 1, contentEnd),
            htmlEntityEncoded: false,
          );
        }
        pos = nextPos;
        continue;
      }

      if (tagName == 'template') {
        final parsed = _scanOpenTag(html, lower, nameEnd);
        if (parsed.tagEnd < 0) break;
        pos = _skipTemplateElement(html, lower, parsed.tagEnd + 1);
        continue;
      }

      if (_rawTextSkipTags.contains(tagName)) {
        final parsed = _scanOpenTag(html, lower, nameEnd);
        if (parsed.tagEnd < 0) break;
        final close = _findClosingTag(lower, parsed.tagEnd + 1, tagName);
        pos = close == null ? len : close.nextPos;
        continue;
      }

      final parsed = _scanOpenTag(
        html,
        lower,
        nameEnd,
        targetAttrLower: legacyFallback == null ? 'data-preloaded' : null,
      );
      if (parsed.tagEnd < 0) break;
      if (legacyFallback == null && parsed.targetValue != null) {
        legacyFallback = PreloadedHtmlPayload(
          raw: parsed.targetValue!,
          htmlEntityEncoded: true,
        );
      }
      pos = parsed.tagEnd + 1;
    }

    return legacyFallback;
  }

  /// 同步提取并解码首页 HTML 中的 `data-preloaded`。
  static Map<String, dynamic>? parseHtml(String html) {
    final payload = extractPayload(html);
    if (payload == null) return null;
    return decodePayload(
      payload.raw,
      htmlEntityEncoded: payload.htmlEntityEncoded,
    );
  }

  /// 在后台 isolate 中提取并解码首页 HTML 中的 `data-preloaded`。
  static Future<Map<String, dynamic>?> parseHtmlInIsolate(String html) {
    return compute(_parsePreloadedHtmlInIsolate, html);
  }

  /// 解码原始 `data-preloaded` 字符串（外层与启动首屏必须同步可用的内层 key）。
  static Map<String, dynamic>? decodePayload(
    String rawJson, {
    required bool htmlEntityEncoded,
  }) {
    try {
      final unescaped = htmlEntityEncoded
          ? rawJson
                .replaceAll('&quot;', '"')
                .replaceAll('&amp;', '&')
                .replaceAll('&lt;', '<')
                .replaceAll('&gt;', '>')
                .replaceAll('&#39;', "'")
                .replaceAll('&#x27;', "'")
          : rawJson;

      final decoded = jsonDecode(unescaped);
      final Map<String, dynamic> result;
      if (decoded is Map<String, dynamic>) {
        result = decoded;
      } else if (decoded is Map) {
        result = decoded.cast<String, dynamic>();
      } else {
        return null;
      }

      for (final key in result.keys.toList()) {
        if (!_eagerKeys.contains(key)) continue;
        final value = result[key];
        if (value is String) {
          try {
            result[key] = jsonDecode(value);
          } catch (_) {
            // 非 JSON 字符串，保持原值
          }
        }
      }

      return result;
    } catch (_) {
      return null;
    }
  }

  /// 判断解码后的预加载数据是否包含有效的已登录 `currentUser`。
  static bool hasCurrentUser(Map<String, dynamic>? preloaded) {
    final user = preloaded?['currentUser'];
    return user is Map && user.isNotEmpty;
  }

  /// 线性扫描起始标签的属性区，返回闭合 `>` 位置以及目标属性的原始值（如有）。
  static ({int tagEnd, String? targetValue}) _scanOpenTag(
    String html,
    String lowerHtml,
    int start, {
    String? targetAttrLower,
  }) {
    final len = html.length;
    var i = start;
    String? foundValue;

    while (i < len) {
      // 跳过空白与多余斜杠
      while (i < len) {
        final ch = html.codeUnitAt(i);
        if (_isHtmlWhitespace(ch) || ch == 0x2f) {
          i++;
        } else {
          break;
        }
      }
      if (i >= len) return (tagEnd: -1, targetValue: foundValue);
      if (html.codeUnitAt(i) == 0x3e) {
        return (tagEnd: i, targetValue: foundValue);
      }

      // 读取属性名
      final attrStart = i;
      while (i < len) {
        final ch = html.codeUnitAt(i);
        if (_isHtmlWhitespace(ch) ||
            ch == 0x3d || // =
            ch == 0x3e || // >
            ch == 0x2f) {
          break;
        }
        i++;
      }
      final attrEnd = i;
      final matchesTarget =
          foundValue == null &&
          targetAttrLower != null &&
          (attrEnd - attrStart) == targetAttrLower.length &&
          lowerHtml.startsWith(targetAttrLower, attrStart);

      // 跳过属性名后的空白
      while (i < len && _isHtmlWhitespace(html.codeUnitAt(i))) {
        i++;
      }
      if (i >= len) return (tagEnd: -1, targetValue: foundValue);
      if (html.codeUnitAt(i) != 0x3d) {
        // 布尔属性，无 `=`，进入下一属性或闭合 `>`。
        continue;
      }

      // 跳过 `=` 和后续空白
      i++;
      while (i < len && _isHtmlWhitespace(html.codeUnitAt(i))) {
        i++;
      }
      if (i >= len) return (tagEnd: -1, targetValue: foundValue);

      final quote = html.codeUnitAt(i);
      if (quote == 0x22 || quote == 0x27) {
        final valStart = i + 1;
        final closeQuote = html.indexOf(quote == 0x22 ? '"' : "'", valStart);
        if (closeQuote < 0) return (tagEnd: -1, targetValue: foundValue);
        if (matchesTarget) {
          foundValue = html.substring(valStart, closeQuote);
        }
        i = closeQuote + 1;
      } else {
        final valStart = i;
        while (i < len) {
          final ch = html.codeUnitAt(i);
          if (_isHtmlWhitespace(ch) || ch == 0x3e) break;
          i++;
        }
        if (matchesTarget) {
          foundValue = html.substring(valStart, i);
        }
      }
    }
    return (tagEnd: -1, targetValue: foundValue);
  }

  /// 线性跳过 `<template>...</template>` 惰性片段（支持嵌套 `<template>` 及注释/rawtext）。
  static int _skipTemplateElement(String html, String lowerHtml, int start) {
    final len = html.length;
    var pos = start;
    var depth = 1;
    while (pos < len && depth > 0) {
      final lt = html.indexOf('<', pos);
      if (lt < 0) return len;
      if (lowerHtml.startsWith('<!--', lt)) {
        final commentEnd = html.indexOf('-->', lt + 4);
        if (commentEnd < 0) return len;
        pos = commentEnd + 3;
        continue;
      }
      if (lt + 1 >= len) return len;
      final first = lowerHtml.codeUnitAt(lt + 1);
      if (first == 0x2f) {
        // 闭合标签 `</...>`
        var nameStart = lt + 2;
        var nameEnd = nameStart;
        while (nameEnd < len && _isTagNameChar(lowerHtml.codeUnitAt(nameEnd))) {
          nameEnd++;
        }
        final closeEnd = html.indexOf('>', nameEnd);
        if (closeEnd < 0) return len;
        if (nameEnd - nameStart == 8 &&
            lowerHtml.startsWith('template', nameStart)) {
          depth--;
        }
        pos = closeEnd + 1;
        continue;
      }
      if (!_isAsciiLowerLetter(first)) {
        pos = lt + 1;
        continue;
      }
      var nameEnd = lt + 2;
      while (nameEnd < len && _isTagNameChar(lowerHtml.codeUnitAt(nameEnd))) {
        nameEnd++;
      }
      final tagName = lowerHtml.substring(lt + 1, nameEnd);
      final parsed = _scanOpenTag(html, lowerHtml, nameEnd);
      if (parsed.tagEnd < 0) return len;
      if (tagName == 'template') {
        depth++;
        pos = parsed.tagEnd + 1;
      } else if (tagName == 'script' || _rawTextSkipTags.contains(tagName)) {
        final close = _findClosingTag(lowerHtml, parsed.tagEnd + 1, tagName);
        pos = close == null ? len : close.nextPos;
      } else {
        pos = parsed.tagEnd + 1;
      }
    }
    return pos;
  }

  /// 无拷贝定位 `</tagName ...>` 闭合标签。
  static ({int contentEnd, int nextPos})? _findClosingTag(
    String lowerHtml,
    int from,
    String tagNameLower,
  ) {
    final marker = '</$tagNameLower';
    final len = lowerHtml.length;
    var search = from;
    while (search < len) {
      final idx = lowerHtml.indexOf(marker, search);
      if (idx < 0) return null;
      var cursor = idx + marker.length;
      while (cursor < len && _isHtmlWhitespace(lowerHtml.codeUnitAt(cursor))) {
        cursor++;
      }
      if (cursor < len && lowerHtml.codeUnitAt(cursor) == 0x3e) {
        return (contentEnd: idx, nextPos: cursor + 1);
      }
      search = idx + marker.length;
    }
    return null;
  }

  static bool _isAsciiLowerLetter(int ch) => ch >= 0x61 && ch <= 0x7a;

  static bool _isTagNameChar(int ch) =>
      (ch >= 0x61 && ch <= 0x7a) ||
      (ch >= 0x30 && ch <= 0x39) ||
      ch == 0x2d ||
      ch == 0x3a;

  static bool _isHtmlWhitespace(int ch) =>
      ch == 0x20 || ch == 0x09 || ch == 0x0a || ch == 0x0d || ch == 0x0c;
}

Map<String, dynamic>? _parsePreloadedHtmlInIsolate(String html) =>
    PreloadedHtmlParser.parseHtml(html);
