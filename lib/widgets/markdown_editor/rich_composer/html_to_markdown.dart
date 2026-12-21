/// 剪贴板 HTML → Markdown 富粘贴清洗层（纯函数 DOM 管线，零全局状态）。
///
/// 基于 `package:html` 直接在局部 DOM 上完成预清洗与序列化：
/// 1. 线性时间安全剥离 Word/Outlook 条件注释与审阅标记（防吞正文、防 ReDoS）；
/// 2. 精准 DOM 级识别代码编辑器着色 dump（不误杀带 `<style>` 或行内 `<code>` 正文）；
/// 3. 还原 Word 嵌套列表/引用、多 `<div><br></div>` 代码块、Discourse 帖子 DOM、
///    无 `<thead>` 表格与 `mailto:`，并对 `<img>`/`<a>` 执行 DOM 级 URL 安全净化。
library;

import 'dart:math' as math;

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;

final _downlevelOpenRe = RegExp(
  r'<!--\[if [^\]]*\]><!-->',
  caseSensitive: false,
);
final _downlevelCloseRe = RegExp(
  r'<!--<!\[endif\]-->',
  caseSensitive: false,
);
final _wordOpTagRe = RegExp(r'</?o:p[^>]*>', caseSensitive: false);
final _wordBareConditionalRe = RegExp(
  r'<!\[(?:if [^\]]*|endif)\]>',
  caseSensitive: false,
);
final _wordClassRe = RegExp(r'''class\s*=\s*["']?Mso''');
final _wacMarkerRe = RegExp(
  r'''class=["'][^"']*\b(?:OutlineElement|NormalTextRun|WACImageContainer)\b|data-ccp-[\w-]*=''',
);
final _monospaceFamilyRe = RegExp(
  r'(?:monospace|menlo|consolas|courier|monaco|fira\s+code|jetbrains\s+mono)',
  caseSensitive: false,
);
final _languageClassRe = RegExp(r'^lang(?:uage)?-([a-zA-Z0-9_+#.-]+)$');
final _msoLevelRe = RegExp(r'level(\d+)', caseSensitive: false);
final _msoListIdRe = RegExp(r'\blfo(\d+)\b', caseSensitive: false);
final _orderedNumberMarkerRe = RegExp(r'^(\d+)[.)]');
final _orderedAlphaMarkerRe = RegExp(r'^[a-zA-Z][.)]');
final _orderedRomanMarkerRe = RegExp(r'^[ivxlcdmIVXLCDM]+[.)]');
final _unsafeUrlCtrlRe = RegExp(r'[\x00-\x1f\x7f]');
final _dangerousSchemeRe = RegExp(
  r'^(?:javascript|vbscript|data):',
  caseSensitive: false,
);
final _schemePrefixRe = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*):');
final _whitespaceRunRe = RegExp(r'[ \t\r\n]+');
final _excessBlankLinesRe = RegExp(r'\n{3,}');

const _ignoredTags = {
  'style',
  'script',
  'title',
  'meta',
  'link',
  'noscript',
  'template',
  'head',
  'xml',
};

const _richSemanticTags = {
  'p',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'ul',
  'ol',
  'table',
  'blockquote',
  'img',
  'a',
  'hr',
  'pre',
};

const _blockTags = {
  'address',
  'article',
  'aside',
  'blockquote',
  'dd',
  'details',
  'dialog',
  'div',
  'dl',
  'dt',
  'fieldset',
  'figcaption',
  'figure',
  'footer',
  'form',
  'h1',
  'h2',
  'h3',
  'h4',
  'h5',
  'h6',
  'header',
  'hr',
  'li',
  'main',
  'nav',
  'ol',
  'p',
  'pre',
  'section',
  'table',
  'ul',
};

const _msoListClasses = {
  'MsoListParagraphCxSpFirst',
  'MsoListParagraphCxSpMiddle',
  'MsoListParagraphCxSpLast',
  'MsoListParagraph',
};

const _msoQuoteClasses = {'MsoQuote', 'MsoIntenseQuote', 'MsoBlockText'};
const _wacQuoteStyles = {'Quote', 'Intense Quote', 'Block Text'};
const _safeImageSchemes = {'http', 'https', 'upload'};
const _safeLinkSchemes = {'http', 'https', 'mailto', 'upload'};
const _ignoredCodeLangs = {'auto', 'hljs', 'nohighlight', 'undefined', 'none'};

/// 内嵌图片交由粘贴流程单独确认上传，返回值仅用于标记它在正文中的位置。
typedef EmbeddedImageMarker = String Function(String src, String alt);

/// 剪贴板 HTML 转 Markdown。转换失败或产物为空返回 null（调用方回落纯文本路径）。
String? clipboardHtmlToMarkdown(String html) =>
    parseClipboardHtml(html)?.toMarkdown();

/// 图片确认前后复用清洗后的 DOM，避免再次解析带有大段内嵌数据的 HTML。
class ClipboardHtml {
  ClipboardHtml._(this._body, this._isWord);

  final dom.Element _body;
  final bool _isWord;

  String? toMarkdown({EmbeddedImageMarker? markImage}) {
    try {
      final ctx = _ConvertContext(isWord: _isWord, markImage: markImage);
      final raw = _renderBlocks(_body.nodes, ctx);
      final cleaned = raw.replaceAll(_excessBlankLinesRe, '\n\n').trim();
      return cleaned.isEmpty ? null : cleaned;
    } catch (_) {
      return null;
    }
  }
}

ClipboardHtml? parseClipboardHtml(String html) {
  if (html.trim().isEmpty) return null;

  try {
    var src = html.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final isWord = _isWordHtml(src);
    src = _preprocessWordConditionals(src);

    final doc = html_parser.parse(src);
    final body = doc.body;
    if (body == null) return null;

    // 先移除不参与正文的标签，避免 `<style>monospace</style>` 误触发代码编辑器嗅探。
    _removeIgnoredElements(body);

    if (_isCodeEditorColorDump(body)) {
      return null;
    }

    if (isWord) {
      _transformWordLists(body);
      _transformWordQuotes(body);
      _stripWordReviewMarkup(body);
    }

    return ClipboardHtml._(body, isWord);
  } catch (_) {
    return null;
  }
}

bool _isWordHtml(String html) =>
    html.contains('mso-') ||
    html.contains('urn:schemas-microsoft-com') ||
    _wordClassRe.hasMatch(html) ||
    _wacMarkerRe.hasMatch(html);

/// 线性时间安全清洗 Word 条件注释：
/// 1. 先剥 downlevel-revealed 开闭壳，保留其间真实正文；
/// 2. 仅当包含 `[endif]-->` 守卫时扫描条件注释块（O(N) 零 ReDoS）；
/// 3. 对 `!supportLists` 列表符号块保留标记给后续列表重建识别有序/无序，其余条件块整块移除。
String _preprocessWordConditionals(String input) {
  var src = input
      .replaceAll(_downlevelOpenRe, '')
      .replaceAll(_downlevelCloseRe, '');

  // 先处理非注释形态 `<![if !supportLists]>...<![endif]>`, 保留列表编号信息。
  src = _unwrapBareSupportLists(src);

  final lower = src.toLowerCase();
  if (lower.contains('[endif]-->')) {
    final buf = StringBuffer();
    var cursor = 0;
    while (cursor < src.length) {
      final start = lower.indexOf('<!--[if ', cursor);
      if (start < 0) {
        buf.write(src.substring(cursor));
        break;
      }
      final condEnd = src.indexOf(']>', start + 8);
      if (condEnd < 0) {
        buf.write(src.substring(cursor));
        break;
      }
      // 查找闭合：`<!--[endif]-->` 或 `<![endif]-->`
      final endTokenIdx = lower.indexOf('[endif]-->', condEnd + 2);
      if (endTokenIdx < 0) {
        buf.write(src.substring(cursor));
        break;
      }
      var closeStart = endTokenIdx;
      if (closeStart >= 4 && src.substring(closeStart - 4, closeStart) == '<!--') {
        closeStart -= 4;
      } else if (closeStart >= 2 &&
          src.substring(closeStart - 2, closeStart) == '<!') {
        closeStart -= 2;
      }
      final closeEnd = endTokenIdx + '[endif]-->'.length;
      buf.write(src.substring(cursor, start));

      final condition = lower.substring(start + 8, condEnd).trim();
      if (condition == '!supportlists') {
        var innerStart = condEnd + 2;
        if (innerStart + 2 <= closeStart &&
            src.substring(innerStart, innerStart + 2) == '--') {
          innerStart += 2;
          if (innerStart < closeStart && src[innerStart] == '>') {
            innerStart++;
          }
        }
        // `<!--[if !supportLists]-->` 的标准形式 `]-->`
        if (condEnd + 4 <= closeStart &&
            src.substring(condEnd, condEnd + 4) == ']-->') {
          innerStart = condEnd + 4;
        }
        final inner = src.substring(innerStart, closeStart);
        buf.write('<span data-fluxdo-mso-marker="1">$inner</span>');
      }
      cursor = closeEnd;
    }
    src = buf.toString();
  }

  src = src.replaceAll(_wordBareConditionalRe, '');
  src = src.replaceAll(_wordOpTagRe, '');
  return src;
}

String _unwrapBareSupportLists(String src) {
  final lower = src.toLowerCase();
  if (!lower.contains('<![if !supportlists]>')) return src;
  final buf = StringBuffer();
  var cursor = 0;
  const openTag = '<![if !supportlists]>';
  const closeTag = '<![endif]>';
  while (cursor < src.length) {
    final start = lower.indexOf(openTag, cursor);
    if (start < 0) {
      buf.write(src.substring(cursor));
      break;
    }
    final end = lower.indexOf(closeTag, start + openTag.length);
    if (end < 0) {
      buf.write(src.substring(cursor));
      break;
    }
    buf.write(src.substring(cursor, start));
    final inner = src.substring(start + openTag.length, end);
    buf.write('<span data-fluxdo-mso-marker="1">$inner</span>');
    cursor = end + closeTag.length;
  }
  return buf.toString();
}

void _removeIgnoredElements(dom.Element root) {
  final toRemove = <dom.Element>[];
  void walk(dom.Element el, {required bool inMath}) {
    final nextInMath = inMath || el.classes.contains('math');
    for (final child in el.children) {
      final isMathTexScript =
          nextInMath &&
          child.localName == 'script' &&
          (child.attributes['type']?.toLowerCase().startsWith('math/tex') ??
              false);
      if (isMathTexScript) continue;
      if (_ignoredTags.contains(child.localName)) {
        toRemove.add(child);
      } else {
        walk(child, inMath: nextInMath);
      }
    }
  }

  walk(root, inMath: false);
  for (final el in toRemove) {
    el.remove();
  }
}

/// 精准识别 VSCode / JetBrains 等编辑器复制的纯着色 `<div>` dump：
/// 仅当 body 顶层唯一有效块为声明等宽字体的 `<div>` 且内部无富文本语义标签时返回 true。
bool _isCodeEditorColorDump(dom.Element body) {
  final meaningful = <dom.Node>[
    for (final node in body.nodes)
      if (node is dom.Element ||
          (node is dom.Text && node.text.trim().isNotEmpty))
        node,
  ];
  if (meaningful.length != 1) return false;
  final root = meaningful.single;
  if (root is! dom.Element || root.localName != 'div') return false;

  final style = _parseInlineStyle(root.attributes['style']);
  final family = style['font-family'];
  if (family == null || !_monospaceFamilyRe.hasMatch(family)) return false;

  bool hasRichTag(dom.Element el) {
    for (final child in el.children) {
      if (_richSemanticTags.contains(child.localName)) return true;
      if (hasRichTag(child)) return true;
    }
    return false;
  }

  return !hasRichTag(root);
}

Map<String, String> _parseInlineStyle(String? style) {
  if (style == null || style.isEmpty) return const {};
  final map = <String, String>{};
  for (final decl in style.split(';')) {
    final colon = decl.indexOf(':');
    if (colon <= 0) continue;
    final key = decl.substring(0, colon).trim().toLowerCase();
    final value = decl.substring(colon + 1).trim();
    if (key.isNotEmpty && value.isNotEmpty) {
      map[key] = value;
    }
  }
  return map;
}

bool _isWordListParagraph(dom.Element el) {
  if (el.localName != 'p') return false;
  if (el.classes.any(_msoListClasses.contains)) return true;
  final style = _parseInlineStyle(el.attributes['style']);
  final msoList = style['mso-list'];
  return msoList != null && msoList.toLowerCase() != 'ignore';
}

({int level, String? listId}) _extractWordListInfo(dom.Element el) {
  final style = el.attributes['style'] ?? '';
  final levelMatch = _msoLevelRe.firstMatch(style);
  final level = levelMatch != null
      ? (int.tryParse(levelMatch.group(1)!) ?? 1).clamp(1, 10)
      : 1;
  final listId = _msoListIdRe.firstMatch(style)?.group(1);
  return (level: level, listId: listId);
}

({bool isOrdered, int startNumber}) _detectWordListType(dom.Element p) {
  final markers = _findWordListMarkerElements(p);
  for (final marker in markers) {
    final text = marker.text.replaceAll('\u00a0', ' ').trim();
    if (text.isEmpty) continue;
    final numMatch = _orderedNumberMarkerRe.firstMatch(text);
    if (numMatch != null) {
      return (
        isOrdered: true,
        startNumber: int.tryParse(numMatch.group(1)!) ?? 1,
      );
    }
    if (_orderedAlphaMarkerRe.hasMatch(text) ||
        _orderedRomanMarkerRe.hasMatch(text)) {
      return (isOrdered: true, startNumber: 1);
    }
  }
  return (isOrdered: false, startNumber: 1);
}

List<dom.Element> _findWordListMarkerElements(dom.Element root) {
  final result = <dom.Element>[];
  void walk(dom.Element el) {
    for (final child in el.children) {
      final style = _parseInlineStyle(child.attributes['style']);
      final isMarker =
          child.attributes['data-fluxdo-mso-marker'] == '1' ||
          style['mso-list']?.toLowerCase() == 'ignore';
      if (isMarker) {
        result.add(child);
      } else {
        walk(child);
      }
    }
  }

  walk(root);
  return result;
}

void _transformWordLists(dom.Element root) {
  final paragraphs = <dom.Element>[];
  void collect(dom.Element el) {
    for (final child in el.children) {
      if (_isWordListParagraph(child)) {
        paragraphs.add(child);
      } else {
        collect(child);
      }
    }
  }

  collect(root);
  if (paragraphs.isEmpty) return;

  dom.Element? currentList;
  String? currentListId;
  dom.Node? currentParent;
  final stack = <({dom.Element list, int level})>[];
  var lastLevel = 0;

  for (final p in paragraphs) {
    final parent = p.parent;
    if (parent == null) continue;

    final info = _extractWordListInfo(p);
    final typeInfo = _detectWordListType(p);
    for (final marker in _findWordListMarkerElements(p)) {
      marker.remove();
    }

    final isFirst = p.classes.contains('MsoListParagraphCxSpFirst');
    final isLast = p.classes.contains('MsoListParagraphCxSpLast');
    final prevMeaningful = _previousMeaningfulSibling(p);
    final switchedList =
        currentList == null ||
        parent != currentParent ||
        !identical(prevMeaningful, currentList) ||
        isFirst ||
        (info.listId != null &&
            currentListId != null &&
            info.listId != currentListId &&
            info.level == 1);

    final li = dom.Element.tag('li');
    for (final child in List<dom.Node>.of(p.nodes)) {
      li.append(child);
    }

    if (switchedList) {
      final list = dom.Element.tag(typeInfo.isOrdered ? 'ol' : 'ul');
      if (typeInfo.isOrdered && typeInfo.startNumber != 1) {
        list.attributes['start'] = '${typeInfo.startNumber}';
      }
      final idx = parent.nodes.indexOf(p);
      parent.nodes.insert(idx, list);
      currentList = list;
      currentListId = info.listId;
      currentParent = parent;
      stack
        ..clear()
        ..add((list: list, level: 1));
      lastLevel = 1;
    }

    if (info.level > lastLevel) {
      for (var lv = lastLevel; lv < info.level; lv++) {
        final nested = dom.Element.tag(typeInfo.isOrdered ? 'ol' : 'ul');
        if (typeInfo.isOrdered && typeInfo.startNumber != 1) {
          nested.attributes['start'] = '${typeInfo.startNumber}';
        }
        final parentList = stack.last.list;
        final lastItem = parentList.children.isNotEmpty
            ? parentList.children.last
            : null;
        if (lastItem != null && lastItem.localName == 'li') {
          lastItem.append(nested);
        } else {
          parentList.append(nested);
        }
        stack.add((list: nested, level: lv + 1));
      }
    } else if (info.level < lastLevel) {
      while (stack.length > 1 && stack.last.level > info.level) {
        stack.removeLast();
      }
    }

    stack.last.list.append(li);
    lastLevel = info.level;
    p.remove();

    if (isLast) {
      currentList = null;
      currentListId = null;
      currentParent = null;
      stack.clear();
      lastLevel = 0;
    }
  }
}

bool _isWordQuoteParagraph(dom.Element el) {
  if (el.localName != 'p') return false;
  if (el.classes.any(_msoQuoteClasses.contains)) return true;
  bool hasWacQuote(dom.Element node) {
    if (_wacQuoteStyles.contains(node.attributes['data-ccp-parastyle'])) {
      return true;
    }
    return node.children.any(hasWacQuote);
  }

  return hasWacQuote(el);
}

dom.Node? _previousMeaningfulSibling(dom.Node node) {
  final parent = node.parent;
  if (parent == null) return null;
  final idx = parent.nodes.indexOf(node);
  for (var i = idx - 1; i >= 0; i--) {
    final sibling = parent.nodes[i];
    if (sibling is dom.Element) return sibling;
    if (sibling is dom.Text && sibling.text.trim().isNotEmpty) return sibling;
  }
  return null;
}

dom.Element? _nextElementSibling(dom.Node node) {
  final parent = node.parent;
  if (parent == null) return null;
  final idx = parent.nodes.indexOf(node);
  if (idx < 0) return null;
  for (var i = idx + 1; i < parent.nodes.length; i++) {
    final sibling = parent.nodes[i];
    if (sibling is dom.Element) return sibling;
    if (sibling is dom.Text && sibling.text.trim().isNotEmpty) return null;
  }
  return null;
}

void _transformWordQuotes(dom.Element root) {
  final paragraphs = <dom.Element>[];
  void collect(dom.Element el) {
    for (final child in el.children) {
      if (_isWordQuoteParagraph(child)) {
        paragraphs.add(child);
      } else {
        collect(child);
      }
    }
  }

  collect(root);
  if (paragraphs.isEmpty) return;

  final absorbed = Set<dom.Element>.identity();
  for (final paragraph in paragraphs) {
    if (absorbed.contains(paragraph)) continue;
    final parent = paragraph.parent;
    if (parent == null) continue;

    final blockquote = dom.Element.tag('blockquote');
    final idx = parent.nodes.indexOf(paragraph);
    parent.nodes.insert(idx, blockquote);

    dom.Element? current = paragraph;
    while (current != null && _isWordQuoteParagraph(current)) {
      final next = _nextElementSibling(current);
      absorbed.add(current);
      current.classes.removeAll(_msoQuoteClasses);
      blockquote.append(current);
      current = next;
    }
  }
}

void _stripWordReviewMarkup(dom.Element root) {
  final toRemove = <dom.Element>[];
  void walk(dom.Element el) {
    for (final child in el.children) {
      if (_isWordReviewNode(child)) {
        toRemove.add(child);
      } else {
        walk(child);
      }
    }
  }

  walk(root);
  for (final el in toRemove) {
    el.remove();
  }
}

bool _isWordReviewNode(dom.Element el) {
  final tag = el.localName;
  if (tag == 'del') return true;
  if (tag == 'a') {
    if (el.classes.contains('msocomanchor')) return true;
    final href = el.attributes['href'] ?? '';
    final name = el.attributes['name'] ?? '';
    if (href.startsWith('#_msocom') || name.startsWith('_msocom')) return true;
  }
  if (tag == 'span' && el.classes.contains('MsoCommentReference')) return true;
  if (tag == 'hr' && el.classes.contains('msocomoff')) return true;
  if (tag == 'p' &&
      (el.classes.contains('MsoCommentText') ||
          el.classes.contains('MsoCommentSubject'))) {
    return true;
  }
  final style = _parseInlineStyle(el.attributes['style']);
  if (style.containsKey('mso-comment-reference')) return true;
  if (style['mso-special-character']?.toLowerCase() == 'comment') return true;
  final msoElement = style['mso-element']?.toLowerCase();
  if (msoElement == 'comment' || msoElement == 'comment-list') return true;
  return false;
}

class _ConvertContext {
  const _ConvertContext({
    required this.isWord,
    this.markImage,
    this.inTable = false,
    this.inLink = false,
    this.listDepth = 0,
  });

  final bool isWord;
  final EmbeddedImageMarker? markImage;
  final bool inTable;
  final bool inLink;
  final int listDepth;

  String imageFallback(String src, String alt) {
    // 上传占位是独立块，不能拆开表格单元格或链接标签。
    if (inTable || inLink) return alt;
    return markImage?.call(src, alt) ?? alt;
  }

  _ConvertContext copyWith({bool? inTable, bool? inLink, int? listDepth}) =>
      _ConvertContext(
        isWord: isWord,
        markImage: markImage,
        inTable: inTable ?? this.inTable,
        inLink: inLink ?? this.inLink,
        listDepth: listDepth ?? this.listDepth,
      );
}

bool _hasBlockChild(dom.Element el) {
  for (final child in el.children) {
    if (_blockTags.contains(child.localName)) return true;
  }
  return false;
}

String _renderBlocks(List<dom.Node> nodes, _ConvertContext ctx) {
  final blocks = <String>[];
  final inlineBuffer = <dom.Node>[];

  void flushInlines() {
    if (inlineBuffer.isEmpty) return;
    final rendered = _renderInlines(inlineBuffer, ctx).trim();
    inlineBuffer.clear();
    if (rendered.isNotEmpty) blocks.add(rendered);
  }

  for (final node in nodes) {
    if (node is dom.Element && _isBlockElement(node)) {
      flushInlines();
      final rendered = _renderBlockElement(node, ctx).trim();
      if (rendered.isNotEmpty) blocks.add(rendered);
    } else {
      inlineBuffer.add(node);
    }
  }
  flushInlines();
  return blocks.join('\n\n');
}

bool _isBlockElement(dom.Element el) {
  final tag = el.localName;
  if (tag == null) return false;
  if (_blockTags.contains(tag)) return true;
  return false;
}

String _renderBlockElement(dom.Element el, _ConvertContext ctx) {
  final tag = el.localName;
  switch (tag) {
    case 'h1' || 'h2' || 'h3' || 'h4' || 'h5' || 'h6':
      final level = int.parse(tag!.substring(1));
      final text = _renderInlines(el.nodes, ctx)
          .replaceAll(RegExp(r'\s*\n+\s*'), ' ')
          .trim();
      if (text.isEmpty) return '';
      return '${'#' * level} $text';

    case 'hr':
      return '---';

    case 'pre':
      return _renderCodeBlock(el);

    case 'blockquote':
      final inner = _renderBlocks(el.nodes, ctx);
      if (inner.isEmpty) return '';
      return inner
          .split('\n')
          .map((line) => line.isEmpty ? '>' : '> $line')
          .join('\n');

    case 'ul':
      return _renderList(el, ctx, ordered: false);

    case 'ol':
      return _renderList(el, ctx, ordered: true);

    case 'table':
      return _renderTable(el, ctx);

    case 'details':
      return _renderDetails(el, ctx);

    case 'div':
      if (el.classes.contains('math')) {
        final tex = _extractMathSource(el).trim();
        if (tex.isEmpty) return '';
        return '\$\$\n$tex\n\$\$';
      }
      if (el.classes.contains('spoiler')) {
        final inner = _renderBlocks(el.nodes, ctx);
        if (inner.isEmpty) return '';
        return '[spoiler]\n$inner\n[/spoiler]';
      }
      if (_hasBlockChild(el)) {
        return _renderBlocks(el.nodes, ctx);
      }
      return _renderInlines(el.nodes, ctx).trim();

    case 'p':
      if (_hasBlockChild(el)) {
        return _renderBlocks(el.nodes, ctx);
      }
      return _renderInlines(el.nodes, ctx).trim();

    case 'li':
      return _renderBlocks(el.nodes, ctx);

    default:
      if (_hasBlockChild(el)) {
        return _renderBlocks(el.nodes, ctx);
      }
      return _renderInlines(el.nodes, ctx).trim();
  }
}

String _renderDetails(dom.Element el, _ConvertContext ctx) {
  String summaryText = '';
  final bodyNodes = <dom.Node>[];
  for (final node in el.nodes) {
    if (node is dom.Element && node.localName == 'summary' && summaryText.isEmpty) {
      summaryText = _renderInlines(node.nodes, ctx)
          .replaceAll(RegExp(r'[\r\n]+'), ' ')
          .replaceAll('"', '“')
          .trim();
    } else {
      bodyNodes.add(node);
    }
  }
  final body = _renderBlocks(bodyNodes, ctx);
  final open = el.attributes.containsKey('open') ? ' open' : '';
  final header = summaryText.isEmpty
      ? '[details$open]'
      : '[details="$summaryText"$open]';
  return body.isEmpty ? '$header\n[/details]' : '$header\n$body\n[/details]';
}

String _renderList(
  dom.Element el,
  _ConvertContext ctx, {
  required bool ordered,
}) {
  final start = ordered ? (int.tryParse(el.attributes['start'] ?? '') ?? 1) : 1;
  final items = <String>[];
  var index = 0;
  for (final child in el.children) {
    if (child.localName == 'li') {
      final marker = ordered ? '${start + index}. ' : '- ';
      index++;
      final item = _renderListItem(child, ctx, marker);
      if (item.isNotEmpty) items.add(item);
    } else if (child.localName == 'ul' || child.localName == 'ol') {
      // 容错：部分编辑器直接把子列表作为 <ul>/<ol> 子节点
      final nested = _renderList(
        child,
        ctx.copyWith(listDepth: ctx.listDepth + 1),
        ordered: child.localName == 'ol',
      );
      if (nested.isNotEmpty) {
        final indented = nested
            .split('\n')
            .map((line) => line.isEmpty ? '' : '  $line')
            .join('\n');
        items.add(indented);
      }
    }
  }
  return items.join('\n');
}

String _renderListItem(dom.Element li, _ConvertContext ctx, String marker) {
  final childCtx = ctx.copyWith(listDepth: ctx.listDepth + 1);
  final parts = <String>[];
  final inlineBuf = <dom.Node>[];

  void flushInlines() {
    if (inlineBuf.isEmpty) return;
    final text = _renderInlines(inlineBuf, childCtx).trim();
    inlineBuf.clear();
    if (text.isNotEmpty) parts.add(text);
  }

  for (final node in li.nodes) {
    if (node is dom.Element &&
        (node.localName == 'ul' || node.localName == 'ol')) {
      flushInlines();
      final nested = _renderList(
        node,
        childCtx,
        ordered: node.localName == 'ol',
      );
      if (nested.isNotEmpty) parts.add(nested);
    } else if (node is dom.Element && _isBlockElement(node)) {
      flushInlines();
      final rendered = _renderBlockElement(node, childCtx).trim();
      if (rendered.isNotEmpty) parts.add(rendered);
    } else {
      inlineBuf.add(node);
    }
  }
  flushInlines();

  if (parts.isEmpty) return '';
  final indent = ' ' * marker.length;
  final buf = StringBuffer();
  for (var i = 0; i < parts.length; i++) {
    final lines = parts[i].split('\n');
    for (var l = 0; l < lines.length; l++) {
      final line = lines[l];
      if (i == 0 && l == 0) {
        buf.write('$marker$line');
      } else {
        buf.write('\n');
        if (line.isNotEmpty) buf.write('$indent$line');
      }
    }
  }
  return buf.toString();
}

String? _detectCodeLanguage(List<dom.Element?> elements) {
  for (final el in elements) {
    if (el == null) continue;
    final dataParams = el.attributes['data-params']?.trim();
    if (dataParams != null && dataParams.isNotEmpty) {
      final token = dataParams.split(RegExp(r'\s+')).first;
      if (!_ignoredCodeLangs.contains(token.toLowerCase())) return token;
    }
    for (final cls in el.classes) {
      final match = _languageClassRe.firstMatch(cls);
      final lang = match?.group(1);
      if (lang != null && !_ignoredCodeLangs.contains(lang.toLowerCase())) {
        return lang;
      }
    }
  }
  return null;
}

String _renderCodeBlock(dom.Element pre) {
  // 优先定位直接子节点 `<code>`（兼容 `<pre><code>...</code></pre>` 与裸 `<pre>`）。
  dom.Element? codeEl;
  final meaningful = pre.nodes.where(
    (n) => n is dom.Element || (n is dom.Text && n.text.trim().isNotEmpty),
  );
  if (meaningful.length == 1 &&
      meaningful.first is dom.Element &&
      (meaningful.first as dom.Element).localName == 'code') {
    codeEl = meaningful.first as dom.Element;
  }

  final lang = _detectCodeLanguage([codeEl, pre, pre.parent]);
  final source = codeEl ?? pre;
  var text = _extractCodeBlockText(source);
  if (text.endsWith('\n')) {
    text = text.substring(0, text.length - 1);
  }

  var maxTicks = 0;
  for (final m in RegExp(r'`+').allMatches(text)) {
    if (m[0]!.length > maxTicks) maxTicks = m[0]!.length;
  }
  final fence = '`' * math.max(3, maxTicks + 1);
  final info = lang ?? '';
  if (text.isEmpty) {
    return '$fence$info\n$fence';
  }
  return '$fence$info\n$text\n$fence';
}

/// 完整提取 `<pre>` / `<code>` 内代码文本：
/// - 保留全部原始空白与缩进（NBSP 归一为空格）；
/// - 正确处理多层高亮 `<span class="hljs-...">` 与多 `<div><br></div>` 行块。
String _extractCodeBlockText(dom.Element container) {
  // 对齐 Discourse `code-block.js:270-286`：多 `<div>` 行块按行拼接，末行尾 `<br>` 不额外加空行。
  final elementChildren = container.nodes.where(
    (n) => n is dom.Element || (n is dom.Text && n.text.trim().isNotEmpty),
  ).toList();
  if (elementChildren.isNotEmpty &&
      elementChildren.every(
        (n) => n is dom.Element && n.localName == 'div',
      )) {
    final lines = <String>[];
    for (final node in elementChildren) {
      final div = node as dom.Element;
      var line = _extractPreInlineText(div.nodes);
      // 每个 <div> 末尾自带的一个 <br> 仅作本行换行符，去掉避免产生双换行
      if (div.nodes.isNotEmpty &&
          div.nodes.last is dom.Element &&
          (div.nodes.last as dom.Element).localName == 'br' &&
          line.endsWith('\n')) {
        line = line.substring(0, line.length - 1);
      }
      lines.add(line);
    }
    return lines.join('\n');
  }
  return _extractPreInlineText(container.nodes);
}

String _extractPreInlineText(List<dom.Node> nodes) {
  final buf = StringBuffer();
  for (final node in nodes) {
    if (node is dom.Text) {
      buf.write(node.text.replaceAll('\u00a0', ' '));
    } else if (node is dom.Element) {
      if (_ignoredTags.contains(node.localName)) continue;
      if (node.localName == 'br') {
        buf.write('\n');
      } else if (node.localName == 'div' || node.localName == 'p') {
        if (buf.isNotEmpty && !buf.toString().endsWith('\n')) {
          buf.write('\n');
        }
        buf.write(_extractPreInlineText(node.nodes));
        if (!buf.toString().endsWith('\n')) {
          buf.write('\n');
        }
      } else {
        buf.write(_extractPreInlineText(node.nodes));
      }
    }
  }
  return buf.toString();
}

String _renderTable(dom.Element table, _ConvertContext ctx) {
  // 嵌套表格安全展平，避免破坏外层 Markdown 表格结构。
  if (ctx.inTable) {
    final rows = _collectDirectTableRows(table);
    final flattened = <String>[];
    for (final row in rows) {
      final cells = <String>[];
      for (final cell in row.children) {
        if (cell.localName == 'td' || cell.localName == 'th') {
          final text = _renderTableCell(cell, ctx);
          if (text.isNotEmpty) cells.add(text);
        }
      }
      if (cells.isNotEmpty) flattened.add(cells.join(' / '));
    }
    return flattened.join('<br>');
  }

  final headRows = <dom.Element>[];
  final bodyRows = <dom.Element>[];
  for (final child in table.children) {
    switch (child.localName) {
      case 'thead':
        headRows.addAll(child.children.where((c) => c.localName == 'tr'));
      case 'tbody' || 'tfoot':
        bodyRows.addAll(child.children.where((c) => c.localName == 'tr'));
      case 'tr':
        bodyRows.add(child);
    }
  }

  final allRows = [...headRows, ...bodyRows];
  if (allRows.isEmpty) return '';

  final cellCtx = ctx.copyWith(inTable: true);
  final parsedRows = <List<({String text, String? align})>>[];
  for (final tr in allRows) {
    final cells = <({String text, String? align})>[];
    for (final cell in tr.children) {
      if (cell.localName == 'th' || cell.localName == 'td') {
        cells.add((
          text: _renderTableCell(cell, cellCtx),
          align: _extractCellAlign(cell),
        ));
      }
    }
    if (cells.isNotEmpty) parsedRows.add(cells);
  }

  if (parsedRows.isEmpty) return '';
  final hasAnyContent = parsedRows.any(
    (row) => row.any((cell) => cell.text.trim().isNotEmpty),
  );
  // 跳过全空表格（对齐 Discourse table 规则）。
  if (!hasAnyContent) return '';

  final colCount = parsedRows.fold<int>(
    0,
    (maxCols, row) => math.max(maxCols, row.length),
  );
  if (colCount == 0) return '';

  // 无 <thead> 时自动将首行提升为表头；有 <thead> 时取首行作表头，其余行作为表体。
  final header = parsedRows.first;
  final body = parsedRows.skip(1).toList();

  String formatRow(List<({String text, String? align})> row) {
    final cells = [
      for (var c = 0; c < colCount; c++) c < row.length ? row[c].text : '',
    ];
    return '| ${cells.join(' | ')} |';
  }

  final sepCells = <String>[
    for (var c = 0; c < colCount; c++)
      switch (c < header.length ? header[c].align : null) {
        'left' => ':---',
        'center' => ':---:',
        'right' => '---:',
        _ => '---',
      },
  ];

  final lines = <String>[
    formatRow(header),
    '| ${sepCells.join(' | ')} |',
    for (final row in body) formatRow(row),
  ];
  return lines.join('\n');
}

List<dom.Element> _collectDirectTableRows(dom.Element table) {
  final rows = <dom.Element>[];
  for (final child in table.children) {
    if (child.localName == 'tr') {
      rows.add(child);
    } else if (child.localName == 'thead' ||
        child.localName == 'tbody' ||
        child.localName == 'tfoot') {
      rows.addAll(child.children.where((c) => c.localName == 'tr'));
    }
  }
  return rows;
}

String? _extractCellAlign(dom.Element cell) {
  final style = _parseInlineStyle(cell.attributes['style']);
  final align = (style['text-align'] ?? cell.attributes['align'])?.toLowerCase();
  if (align == 'left' || align == 'center' || align == 'right') return align;
  return null;
}

String _renderTableCell(dom.Element cell, _ConvertContext ctx) {
  final raw = _hasBlockChild(cell)
      ? _renderBlocks(cell.nodes, ctx)
      : _renderInlines(cell.nodes, ctx);
  final singleLine = raw
      .trim()
      .replaceAll(RegExp(r'\s*\n+\s*'), '<br>')
      .replaceAllMapped(
        RegExp(r'(\\*)\|'),
        (m) => m[1]!.length.isEven ? '${m[1]}\\|' : m[0]!,
      );
  return singleLine;
}

String _renderInlines(List<dom.Node> nodes, _ConvertContext ctx) {
  final buf = StringBuffer();
  for (final node in nodes) {
    if (node is dom.Text) {
      final text = _normalizeInlineText(node.text);
      buf.write(
        ctx.inLink
            ? text.replaceAllMapped(RegExp(r'[\[\]]'), (m) => '\\${m[0]}')
            : text,
      );
    } else if (node is dom.Element) {
      buf.write(_renderInlineElement(node, ctx));
    }
  }
  return buf.toString();
}

String _normalizeInlineText(String raw) {
  if (raw.isEmpty) return '';
  // 孤立 NBSP（\u00a0）还原为普通空格，折叠连续空白为单空格。
  final replaced = raw.replaceAll('\u00a0', ' ');
  return replaced.replaceAll(_whitespaceRunRe, ' ');
}

String _renderInlineElement(dom.Element el, _ConvertContext ctx) {
  final tag = el.localName;
  if (tag == null || _ignoredTags.contains(tag)) return '';

  switch (tag) {
    case 'br':
      return ctx.inTable ? '<br>' : '  \n';

    case 'code':
      return _renderInlineCode(el);

    case 'img':
      return _renderImage(el, ctx);

    case 'a':
      return _renderLink(el, ctx);

    case 'input':
      if (el.attributes['type']?.toLowerCase() == 'checkbox') {
        return el.attributes.containsKey('checked') ? '[x] ' : '[ ] ';
      }
      return '';

    case 'strong':
      return _wrapFormatted(_renderInlines(el.nodes, ctx), '**', '**');

    case 'b':
      final style = _parseInlineStyle(el.attributes['style']);
      final content = _renderInlines(el.nodes, ctx);
      if (style['font-weight']?.toLowerCase() == 'normal' ||
          style['font-weight'] == '400') {
        return content;
      }
      return _wrapFormatted(content, '**', '**');

    case 'em' || 'i':
      return _wrapFormatted(_renderInlines(el.nodes, ctx), '*', '*');

    case 's' || 'strike':
      return _wrapFormatted(_renderInlines(el.nodes, ctx), '~~', '~~');

    case 'del':
      if (ctx.isWord) return '';
      return _wrapFormatted(_renderInlines(el.nodes, ctx), '~~', '~~');

    case 'u':
      return _wrapFormatted(_renderInlines(el.nodes, ctx), '[u]', '[/u]');

    case 'span':
      return _renderSpan(el, ctx);

    case 'table':
      return _renderTable(el, ctx);

    case 'pre':
      return _renderCodeBlock(el);

    default:
      final inner = _renderInlines(el.nodes, ctx);
      return _applyInlineStyleMarks(el, inner);
  }
}

String _renderSpan(dom.Element el, _ConvertContext ctx) {
  // MathJax 渲染副本跳过，避免与源 span.math 重复
  if (el.classes.contains('mathjax-math')) return '';
  if (el.classes.contains('math')) {
    final tex = _extractMathSource(el).trim();
    return tex.isEmpty ? '' : '\$$tex\$';
  }
  if (el.classes.contains('asciimath')) {
    final ascii = el.text.trim();
    return ascii.isEmpty ? '' : '%$ascii%';
  }
  if (el.classes.contains('hashtag-raw')) {
    final raw = el.text.trim();
    if (raw.startsWith('#') && raw.length > 1) return raw;
  }
  if (el.classes.contains('spoiler')) {
    return _wrapFormatted(_renderInlines(el.nodes, ctx), '[spoiler]', '[/spoiler]');
  }
  final inner = _renderInlines(el.nodes, ctx);
  return _applyInlineStyleMarks(el, inner);
}

String _extractMathSource(dom.Element el) {
  final script = el.querySelector('script[type^="math/tex"]');
  if (script != null) return script.text;
  final annotation = el.querySelector('annotation[encoding="application/x-tex"]');
  if (annotation != null) return annotation.text;
  return el.text;
}

String _applyInlineStyleMarks(dom.Element el, String content) {
  if (content.trim().isEmpty) return content;
  final style = _parseInlineStyle(el.attributes['style']);
  if (style.isEmpty) return content;

  var out = content;
  final weight = style['font-weight'];
  if (weight != null && _isBoldFontWeight(weight)) {
    out = _wrapFormatted(out, '**', '**');
  }
  final fontStyle = style['font-style']?.toLowerCase();
  if (fontStyle == 'italic' || fontStyle == 'oblique') {
    out = _wrapFormatted(out, '*', '*');
  }
  final decoration =
      (style['text-decoration'] ?? style['text-decoration-line'])?.toLowerCase();
  if (decoration != null && decoration.contains('line-through')) {
    out = _wrapFormatted(out, '~~', '~~');
  }
  return out;
}

/// 对齐 Discourse `strong.ts:24-28`：仅 `bold`/`bolder` 或数值 `600..1000` 视为粗体，忽略 `500` 中等字重。
bool _isBoldFontWeight(String value) {
  final v = value.trim().toLowerCase();
  if (v == 'bold' || v == 'bolder') return true;
  final numeric = double.tryParse(v);
  return numeric != null && numeric >= 600 && numeric <= 1000;
}

String _wrapFormatted(String text, String open, String close) {
  if (text.trim().isEmpty) return text;
  final leadMatch = RegExp(r'^\s+').firstMatch(text);
  final trailMatch = RegExp(r'\s+$').firstMatch(text);
  final leading = leadMatch?.group(0) ?? '';
  final trailing = trailMatch?.group(0) ?? '';
  final core = text.substring(leading.length, text.length - trailing.length);
  if (core.isEmpty) return text;
  return '$leading$open$core$close$trailing';
}

String _renderInlineCode(dom.Element el) {
  final text = el.text.replaceAll('\u00a0', ' ').replaceAll('\n', ' ');
  if (text.isEmpty) return '';
  var maxTicks = 0;
  for (final m in RegExp(r'`+').allMatches(text)) {
    if (m[0]!.length > maxTicks) maxTicks = m[0]!.length;
  }
  final ticks = '`' * (maxTicks + 1);
  final needsSpace =
      text.startsWith('`') ||
      text.endsWith('`') ||
      (text.startsWith(' ') && text.endsWith(' ') && text.trim().isNotEmpty);
  return needsSpace ? '$ticks $text $ticks' : '$ticks$text$ticks';
}

String _renderImage(dom.Element img, _ConvertContext ctx) {
  // Discourse 表情 img.emoji → :name:
  if (img.classes.contains('emoji')) {
    final rawName =
        (img.attributes['alt'] ?? img.attributes['title'] ?? '').trim();
    final name = rawName.replaceAll(':', '').trim();
    if (name.isNotEmpty) return ':$name:';
  }
  // Discourse 忽略头像图占位
  if (img.classes.contains('avatar') || img.classes.contains('user-status')) {
    return '';
  }

  final alt = (img.attributes['alt'] ?? '')
      .replaceAll('\u00a0', ' ')
      .replaceAll(RegExp(r'[\r\n]+'), ' ')
      .trim();
  final rawSrc =
      (img.attributes['data-orig-src'] ?? img.attributes['src'] ?? '').trim();
  final safeSrc = _sanitizeImageUrl(rawSrc);
  if (safeSrc == null) return ctx.imageFallback(rawSrc, alt);

  final escapedAlt = alt.replaceAllMapped(
    RegExp(r'([\\[\]`|])'),
    (m) => '\\${m[1]}',
  );
  final width = img.attributes['width']?.trim();
  final height = img.attributes['height']?.trim();
  final dims =
      width != null &&
          height != null &&
          RegExp(r'^\d+$').hasMatch(width) &&
          RegExp(r'^\d+$').hasMatch(height)
      ? '|$width'
            'x$height'
      : '';
  final title = (img.attributes['title'] ?? '')
      .replaceAll(RegExp(r'[\r\n]+'), ' ')
      .trim();
  final titlePart = title.isEmpty ? '' : ' "${title.replaceAll('"', '\\"')}"';
  return '![$escapedAlt$dims](${_escapeLinkDestination(safeSrc)}$titlePart)';
}

String _renderLink(dom.Element a, _ConvertContext ctx) {
  // 1. Discourse a.lightbox 还原为 Markdown 图片
  if (a.classes.contains('lightbox')) {
    final img = a.querySelector('img');
    if (img != null) {
      final rawSrc =
          (img.attributes['data-orig-src'] ??
                  a.attributes['href'] ??
                  img.attributes['src'] ??
                  '')
              .trim();
      final safeSrc = _sanitizeImageUrl(rawSrc);
      final alt = (a.attributes['title'] ?? img.attributes['alt'] ?? '')
          .replaceAll('\u00a0', ' ')
          .replaceAll(RegExp(r'[\r\n]+'), ' ')
          .trim();
      if (safeSrc != null) {
        final escapedAlt = alt.replaceAllMapped(
          RegExp(r'([\\[\]`|])'),
          (m) => '\\${m[1]}',
        );
        final width = img.attributes['width']?.trim();
        final height = img.attributes['height']?.trim();
        final dims =
            width != null &&
                height != null &&
                RegExp(r'^\d+$').hasMatch(width) &&
                RegExp(r'^\d+$').hasMatch(height)
            ? '|$width'
                  'x$height'
            : '';
        return '![$escapedAlt$dims](${_escapeLinkDestination(safeSrc)})';
      }
      return ctx.imageFallback(rawSrc, alt);
    }
  }

  // 2. Discourse @mention 还原
  if (a.classes.contains('mention') || a.classes.contains('mention-group')) {
    final dataName = a.attributes['data-name']?.trim();
    if (dataName != null && dataName.isNotEmpty) return '@$dataName';
    final text = _extractTextWithoutStatusImg(a).trim();
    if (text.startsWith('@') && text.length > 1) return text;
    if (text.isNotEmpty) return '@$text';
  }

  // 3. Discourse #hashtag 还原
  if (a.classes.contains('hashtag-cooked') || a.classes.contains('hashtag')) {
    final ref =
        (a.attributes['data-ref'] ??
                a.attributes['data-name'] ??
                a.attributes['data-slug'] ??
                '')
            .trim();
    if (ref.isNotEmpty) return '#$ref';
    final text = a.text.trim();
    if (text.startsWith('#') && text.length > 1) return text;
  }

  // 4. Discourse 附件链接 a.attachment
  if (a.classes.contains('attachment')) {
    final rawHref =
        (a.attributes['data-orig-href'] ?? a.attributes['href'] ?? '').trim();
    final safeHref = _sanitizeLinkUrl(rawHref);
    final label = _renderInlines(a.nodes, ctx.copyWith(inLink: true)).trim();
    if (safeHref != null && label.isNotEmpty) {
      return '[$label|attachment](${_escapeLinkDestination(safeHref)})';
    }
    return label;
  }

  // 5. 常规链接（含 mailto: 与链接包图片）
  final rawHref = (a.attributes['href'] ?? '').trim();
  final safeHref = _sanitizeLinkUrl(rawHref);
  if (safeHref == null) return _renderInlines(a.nodes, ctx);
  final inner = _renderInlines(a.nodes, ctx.copyWith(inLink: true));
  final trimmedInner = inner.trim();
  if (trimmedInner.isEmpty) return '';

  final leadMatch = RegExp(r'^\s+').firstMatch(inner);
  final trailMatch = RegExp(r'\s+$').firstMatch(inner);
  final leading = leadMatch?.group(0) ?? '';
  final trailing = trailMatch?.group(0) ?? '';
  final title = (a.attributes['title'] ?? '')
      .replaceAll(RegExp(r'[\r\n]+'), ' ')
      .trim();
  final titlePart = title.isEmpty ? '' : ' "${title.replaceAll('"', '\\"')}"';
  return '$leading[$trimmedInner](${_escapeLinkDestination(safeHref)}$titlePart)$trailing';
}

String _extractTextWithoutStatusImg(dom.Element el) {
  final buf = StringBuffer();
  for (final node in el.nodes) {
    if (node is dom.Text) {
      buf.write(node.text);
    } else if (node is dom.Element &&
        !(node.localName == 'img' && node.classes.contains('user-status'))) {
      buf.write(_extractTextWithoutStatusImg(node));
    }
  }
  return buf.toString();
}

String? _sanitizeImageUrl(String raw) {
  if (raw.isEmpty) return null;
  if (_unsafeUrlCtrlRe.hasMatch(raw)) return null;
  if (_dangerousSchemeRe.hasMatch(raw)) return null;
  final schemeMatch = _schemePrefixRe.firstMatch(raw);
  // 图片仅放行明确白名单协议 http / https / upload（拒绝相对本地路径/file/blob/cid/webkit-fake-url）
  if (schemeMatch == null) return null;
  if (!_safeImageSchemes.contains(schemeMatch.group(1)!.toLowerCase())) {
    return null;
  }
  return raw.replaceAll(' ', '%20');
}

String? _sanitizeLinkUrl(String raw) {
  if (raw.isEmpty) return null;
  final stripped = raw.replaceAll(_unsafeUrlCtrlRe, '').trim();
  if (stripped.isEmpty) return null;
  if (_dangerousSchemeRe.hasMatch(stripped)) return null;
  final schemeMatch = _schemePrefixRe.firstMatch(stripped);
  if (schemeMatch != null &&
      !_safeLinkSchemes.contains(schemeMatch.group(1)!.toLowerCase())) {
    return null;
  }
  return stripped.replaceAll(' ', '%20');
}

String _escapeLinkDestination(String url) =>
    url.replaceAllMapped(RegExp(r'[()"]'), (m) => '\\${m[0]}');
