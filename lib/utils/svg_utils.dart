import 'dart:convert';
import 'dart:typed_data';

/// SVG 处理工具类
///
/// 提供 SVG 内容清理功能，移除 jovial_svg 不支持的元素。
///
/// jovial_svg 原生支持 CSS `<style>`、`<text>`、`<clipPath>`、`<mask>` 等，
/// 因此只需移除少量不支持的特性：
/// - SMIL 动画元素
/// - `<filter>` 元素和 filter 属性
/// - 嵌套 SVG 标签
class SvgUtils {
  SvgUtils._();

  // 根标签几何提取只看根 <svg>，不受内部嵌套 viewBox 影响。
  static final RegExp _rootSvgTagRe = RegExp(r'<svg\b[^>]*>');
  static final RegExp _attrViewBoxRe = RegExp(
    r'viewBox\s*=\s*"[\d.eE+-]+[\s,]+[\d.eE+-]+[\s,]+([\d.eE+-]+)[\s,]+([\d.eE+-]+)"',
  );
  static final RegExp _attrWidthRe = RegExp(
    r'\swidth\s*=\s*"([\d.]+)(?:px)?\s*"',
  );
  static final RegExp _attrHeightRe = RegExp(
    r'\sheight\s*=\s*"([\d.]+)(?:px)?\s*"',
  );
  static final RegExp _parNoneRe = RegExp(
    r'preserveAspectRatio\s*=\s*"\s*none\s*"',
  );

  /// 布局只认显式尺寸。离屏输出没有父布局，可用 viewBox 估计光栅化所需分辨率。
  static ({double aspect, double? naturalW, double? naturalH, bool stretch})
  rootGeometryOf(String src, {bool useViewBoxSize = false}) {
    final tag = _rootSvgTagRe.firstMatch(src)?.group(0);
    if (tag == null) {
      return (aspect: 16 / 9, naturalW: null, naturalH: null, stretch: false);
    }

    final w = double.tryParse(_attrWidthRe.firstMatch(tag)?.group(1) ?? '');
    final h = double.tryParse(_attrHeightRe.firstMatch(tag)?.group(1) ?? '');
    var naturalW = (w != null && w > 0) ? w : null;
    var naturalH = (h != null && h > 0) ? h : null;

    double aspect = 16 / 9;
    final vb = _attrViewBoxRe.firstMatch(tag);
    if (vb != null) {
      final vw = double.tryParse(vb.group(1)!);
      final vh = double.tryParse(vb.group(2)!);
      if (vw != null && vh != null && vw > 0 && vh > 0) {
        aspect = vw / vh;
        if (useViewBoxSize && naturalW == null && naturalH == null) {
          naturalW = vw;
          naturalH = vh;
        }
      }
    } else if (naturalW != null && naturalH != null) {
      aspect = naturalW / naturalH;
    }
    return (
      aspect: aspect,
      naturalW: naturalW,
      naturalH: naturalH,
      stretch: _parNoneRe.hasMatch(tag),
    );
  }

  /// 由下载层为携带 `Content-Type: image/svg+xml` 的响应字节实例打标，
  /// 使下载层与 Blob 缓存层共用同一 SVG 响应判定而不污染位图魔数。
  static final Expando<bool> _svgMimeResponses = Expando<bool>(
    'SvgUtilsMimeResponses',
  );

  /// 响应 `Content-Type` 是否声明为 SVG（`image/svg+xml`）。
  static bool isSvgMime(String? contentType) {
    if (contentType == null || contentType.isEmpty) return false;
    final semi = contentType.indexOf(';');
    final mediaType = (semi == -1 ? contentType : contentType.substring(0, semi))
        .trim()
        .toLowerCase();
    return mediaType == 'image/svg+xml';
  }

  /// 为声明 `Content-Type: image/svg+xml` 且非已知位图魔数的响应字节实例打标。
  static void markSvgMimeResponse(Uint8List bytes) {
    if (bytes.isEmpty || hasKnownRasterMagic(bytes)) return;
    _svgMimeResponses[bytes] = true;
  }

  /// 通过文件头魔数判断字节是否为常见光栅位图（PNG/JPEG/GIF/WebP/AVIF/HEIF/BMP）。
  static bool hasKnownRasterMagic(List<int> bytes) {
    final len = bytes.length;
    // PNG
    if (len >= 8 &&
        bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47 &&
        bytes[4] == 0x0D &&
        bytes[5] == 0x0A &&
        bytes[6] == 0x1A &&
        bytes[7] == 0x0A) {
      return true;
    }
    // JPEG
    if (len >= 3 && bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) {
      return true;
    }
    // GIF87a / GIF89a
    if (len >= 6 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38 &&
        (bytes[4] == 0x37 || bytes[4] == 0x39) &&
        bytes[5] == 0x61) {
      return true;
    }
    // WebP (RIFF....WEBP)
    if (len >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    // ISO BMFF (AVIF/HEIF: ....ftyp)
    if (len >= 12 &&
        bytes[4] == 0x66 &&
        bytes[5] == 0x74 &&
        bytes[6] == 0x79 &&
        bytes[7] == 0x70) {
      return true;
    }
    // BMP
    if (len >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4D) {
      return true;
    }
    return false;
  }

  /// 通过文件内容（及下载层附着的 SVG MIME 标记）判断是否为 SVG，而不是依赖 URL 后缀。
  ///
  /// Blob 缓存层调用本方法，从而在响应携带 `Content-Type: image/svg+xml` 时把异常错页也
  /// 同步纳入 SVG `no-store` 写盘门禁；显示层内容嗅探应调用 [isSvgContentBytes]。
  static bool isSvgBytes(List<int> bytes) {
    if (bytes.isEmpty) return false;
    if (bytes is Uint8List && _svgMimeResponses[bytes] == true) {
      return true;
    }
    return isSvgContentBytes(bytes);
  }

  /// 仅按字节内容判断是否为合法 SVG 文档（不读取 HTTP MIME 标记）。
  ///
  /// 严格按 XML 1.0 Prolog 跳过可选 UTF-8 BOM、空白、任意长度的 `<?...?>` 处理指令、
  /// `<!-- ... -->` 注释与 `<!DOCTYPE ...>`（含内部 `[...]` 子集内的注释与处理指令）后，
  /// 校验根元素是否为 `<svg`（或 `<prefix:svg`），避免把含内联 `<svg>` 的 HTML 误判为 SVG。
  static bool isSvgContentBytes(List<int> bytes) {
    if (bytes.isEmpty) return false;

    final len = bytes.length;
    var i = 0;
    if (len >= 3 && bytes[0] == 0xEF && bytes[1] == 0xBB && bytes[2] == 0xBF) {
      i = 3;
    }

    int skipWs(int pos) {
      while (pos < len) {
        final b = bytes[pos];
        if (b == 0x20 || b == 0x09 || b == 0x0A || b == 0x0D) {
          pos++;
        } else {
          break;
        }
      }
      return pos;
    }

    bool matchAsciiIgnoreCase(int pos, String token) {
      if (pos + token.length > len) return false;
      for (var k = 0; k < token.length; k++) {
        var b = bytes[pos + k];
        if (b >= 0x41 && b <= 0x5A) b += 32;
        if (b != token.codeUnitAt(k)) return false;
      }
      return true;
    }

    bool isTagDelimiter(int b) =>
        b == 0x20 ||
        b == 0x09 ||
        b == 0x0A ||
        b == 0x0D ||
        b == 0x3E || // '>'
        b == 0x2F; // '/'

    bool isXmlNameChar(int b) =>
        (b >= 0x41 && b <= 0x5A) ||
        (b >= 0x61 && b <= 0x7A) ||
        (b >= 0x30 && b <= 0x39) ||
        b == 0x5F || // '_'
        b == 0x2D || // '-'
        b == 0x2E; // '.'

    while (true) {
      i = skipWs(i);
      if (i >= len || bytes[i] != 0x3C) return false; // '<'

      // 1. XML 声明 / 处理指令：<? ... ?>
      if (i + 1 < len && bytes[i + 1] == 0x3F) {
        i += 2;
        var closed = false;
        while (i + 1 < len) {
          if (bytes[i] == 0x3F && bytes[i + 1] == 0x3E) {
            i += 2;
            closed = true;
            break;
          }
          i++;
        }
        if (!closed) return false;
        continue;
      }

      // 2. XML 注释：<!-- ... -->
      if (i + 3 < len &&
          bytes[i + 1] == 0x21 &&
          bytes[i + 2] == 0x2D &&
          bytes[i + 3] == 0x2D) {
        i += 4;
        var closed = false;
        while (i + 2 < len) {
          if (bytes[i] == 0x2D &&
              bytes[i + 1] == 0x2D &&
              bytes[i + 2] == 0x3E) {
            i += 3;
            closed = true;
            break;
          }
          i++;
        }
        if (!closed) return false;
        continue;
      }

      // 3. DOCTYPE 声明：<!DOCTYPE ... [ ... ] >
      if (matchAsciiIgnoreCase(i, '<!doctype')) {
        i += 9;
        var bracketDepth = 0;
        var quote = 0;
        var closed = false;
        while (i < len) {
          final b = bytes[i];
          if (quote != 0) {
            if (b == quote) quote = 0;
            i++;
            continue;
          }
          if (b == 0x22 || b == 0x27) {
            quote = b;
            i++;
            continue;
          }
          // 跳过内部子集里的注释 <!-- ... -->
          if (bracketDepth > 0 &&
              i + 3 < len &&
              b == 0x3C &&
              bytes[i + 1] == 0x21 &&
              bytes[i + 2] == 0x2D &&
              bytes[i + 3] == 0x2D) {
            i += 4;
            var commentClosed = false;
            while (i + 2 < len) {
              if (bytes[i] == 0x2D &&
                  bytes[i + 1] == 0x2D &&
                  bytes[i + 2] == 0x3E) {
                i += 3;
                commentClosed = true;
                break;
              }
              i++;
            }
            if (!commentClosed) return false;
            continue;
          }
          // 跳过内部子集里的处理指令 <? ... ?>（避免正文里的 ] 或引号破坏 DTD 结构）
          if (bracketDepth > 0 &&
              i + 1 < len &&
              b == 0x3C &&
              bytes[i + 1] == 0x3F) {
            i += 2;
            var piClosed = false;
            while (i + 1 < len) {
              if (bytes[i] == 0x3F && bytes[i + 1] == 0x3E) {
                i += 2;
                piClosed = true;
                break;
              }
              i++;
            }
            if (!piClosed) return false;
            continue;
          }
          if (b == 0x5B) {
            bracketDepth++;
          } else if (b == 0x5D && bracketDepth > 0) {
            bracketDepth--;
          } else if (b == 0x3E && bracketDepth == 0) {
            i++;
            closed = true;
            break;
          }
          i++;
        }
        if (!closed) return false;
        continue;
      }

      // 4. 根元素开始标签：仅接受 <svg 或 <prefix:svg（后接空白 / '>' / '/'）
      if (matchAsciiIgnoreCase(i, '<svg')) {
        final next = i + 4;
        if (next < len && isTagDelimiter(bytes[next])) {
          return true;
        }
      }
      // 带命名空间前缀的根标签，如 <svg:svg ...>
      var p = i + 1;
      while (p < len && isXmlNameChar(bytes[p])) {
        p++;
      }
      if (p > i + 1 && p < len && bytes[p] == 0x3A) {
        if (matchAsciiIgnoreCase(p + 1, 'svg')) {
          final next = p + 4;
          return next < len && isTagDelimiter(bytes[next]);
        }
      }
      return false;
    }
  }

  /// 将 SVG 字节按 UTF-8 解码。
  static String decodeSvgBytes(List<int> bytes) {
    final svg = utf8.decode(bytes, allowMalformed: true);
    return svg.startsWith('\uFEFF') ? svg.substring(1) : svg;
  }

  /// 清理 SVG 内容，移除渲染引擎不支持的元素
  static String sanitize(String svg) {
    String result = svg;

    // 1. 移除 `<filter>` 元素和 filter 属性引用
    result = _removeFilters(result);

    // 2. 移除 SMIL 动画标签
    result = _removeAnimations(result);

    // 3. 处理嵌套的 SVG 标签
    result = _flattenNestedSvg(result);

    return result;
  }

  /// 移除不可信 SVG 中的主动内容（防注入）。
  ///
  /// full_svg_flutter 会真实执行 `<script>`（QuickJS），包括拉取并执行
  /// src 指向的外部脚本；`<image href="file://...">` 会读本地文件。
  /// 论坛签名/帖子里的 SVG 是不可信输入，进动画渲染管线前必须剥除：
  /// - `<script>` 元素（含外链 src 变体）
  /// - `on*` 事件属性（onload/onclick/...，会接进 JS 事件注册表）
  /// - `file:` / `javascript:` 协议的 href/xlink:href
  ///
  /// 有意保留 `<style>`/filter/动画（这正是走 full_svg_flutter 的原因）。
  static String stripActiveContent(String svg) {
    var result = svg.replaceAll(_scriptPattern, '');
    result = result.replaceAll(_eventAttrPattern, '');
    result = result.replaceAll(_dangerousHrefPattern, '');
    return result;
  }

  /// 动画 SVG 送入 `full_svg_flutter` 解析前的轻量规范化预处理：
  /// 1. 剥离 `<style>` 块内的 `/* ... */` CSS 注释（保留引号内文本），避免上游
  ///    选择器解析器被前置注释污染导致 `transform-box`/`transform-origin`/`animation-delay`
  ///    丢失或退化为全树复杂选择器扫描；
  /// 2. 清理无任何 `<fe*>` 基元的空 `<filter>` 标签（如服务端 SVG 净化器剥离
  ///    `<feDropShadow>` 后残留的空标签），配合渲染扩展对未定义 `url(#id)` 透传，
  ///    避免整个子树被渲染成透明。
  static String normalizeForAnimation(String svg) {
    var result = stripActiveContent(svg);
    if (_hasStyleTagPattern.hasMatch(result) &&
        (result.contains('/*') || _hasXmlSpecialOrEntity(result))) {
      result = _stripCommentsInStyleBlocks(result);
    }
    if (_hasFilterTagPattern.hasMatch(result)) {
      result = _stripFilters(result, onlyEmpty: true);
    }
    return result;
  }

  static final RegExp _hasStyleTagPattern = RegExp(
    r'<style\b',
    caseSensitive: false,
  );

  static bool _hasXmlSpecialOrEntity(String s) =>
      s.contains('<![CDATA[') ||
      s.contains('<!--') ||
      s.contains('<?') ||
      s.contains('&');

  static final RegExp _hasFilterTagPattern = RegExp(
    r'<filter\b',
    caseSensitive: false,
  );

  /// 词法级清理真实 `<filter>` 元素（[onlyEmpty] 为 true 时仅清理不含真实 `<fe*>` 基元的空滤镜，
  /// 为 false 时清理全部真实 `<filter>` 元素供静态 `sanitize()` 使用）。
  /// 顺序跳过 XML 注释（`<!--...-->`）、CDATA（`<![CDATA[...]]>`）与处理指令（`<?...?>`），
  /// 避免注释/CDATA 内伪标签跨界吞噬中间的可见前景节点。
  static String _stripFilters(String svg, {required bool onlyEmpty}) {
    final out = StringBuffer();
    final len = svg.length;
    var i = 0;

    bool isAsciiLetter(int c) =>
        (c >= 0x41 && c <= 0x5A) || (c >= 0x61 && c <= 0x7A);
    bool isTagBoundary(int idx) {
      if (idx >= len) return true;
      final c = svg.codeUnitAt(idx);
      return c == 0x20 ||
          c == 0x09 ||
          c == 0x0A ||
          c == 0x0D ||
          c == 0x2F /* / */ ||
          c == 0x3E /* > */;
    }

    bool matchesIgnoreCase(int pos, String lowerLiteral) {
      if (pos + lowerLiteral.length > len) return false;
      for (var k = 0; k < lowerLiteral.length; k++) {
        var c = svg.codeUnitAt(pos + k);
        if (c >= 0x41 && c <= 0x5A) c += 32;
        if (c != lowerLiteral.codeUnitAt(k)) return false;
      }
      return true;
    }

    /// 跳过从 `pos`（指向 `<`）开始的起始/结束标签至 `>` 之后；返回 `(-1, false)` 表示未闭合。
    (int next, bool selfClosing) scanTagEnd(int pos) {
      var p = pos + 1;
      int? quote;
      while (p < len) {
        final c = svg.codeUnitAt(p);
        if (quote != null) {
          if (c == quote) quote = null;
          p++;
          continue;
        }
        if (c == 0x22 /* " */ || c == 0x27 /* ' */) {
          quote = c;
          p++;
          continue;
        }
        if (c == 0x3E /* > */) {
          var back = p - 1;
          while (back > pos &&
              (svg.codeUnitAt(back) == 0x20 ||
                  svg.codeUnitAt(back) == 0x09 ||
                  svg.codeUnitAt(back) == 0x0A ||
                  svg.codeUnitAt(back) == 0x0D)) {
            back--;
          }
          return (p + 1, back > pos && svg.codeUnitAt(back) == 0x2F /* / */);
        }
        p++;
      }
      return (-1, false);
    }

    /// 若 `pos` 处是注释 / CDATA / 处理指令，返回跳过后的新下标，否则返回 -1。
    int skipXmlSpecial(int pos) {
      if (svg.startsWith('<!--', pos)) {
        final close = svg.indexOf('-->', pos + 4);
        return close == -1 ? len : close + 3;
      }
      if (svg.startsWith('<![CDATA[', pos)) {
        final close = svg.indexOf(']]>', pos + 9);
        return close == -1 ? len : close + 3;
      }
      if (svg.startsWith('<?', pos)) {
        final close = svg.indexOf('?>', pos + 2);
        return close == -1 ? len : close + 2;
      }
      return -1;
    }

    while (i < len) {
      final lt = svg.indexOf('<', i);
      if (lt == -1) {
        out.write(svg.substring(i));
        break;
      }
      if (lt > i) {
        out.write(svg.substring(i, lt));
      }
      final specialEnd = skipXmlSpecial(lt);
      if (specialEnd != -1) {
        out.write(svg.substring(lt, specialEnd));
        i = specialEnd;
        continue;
      }
      if (matchesIgnoreCase(lt, '<filter') && isTagBoundary(lt + 7)) {
        final (openEnd, selfClosing) = scanTagEnd(lt);
        if (openEnd == -1) {
          out.write(svg.substring(lt));
          break;
        }
        if (selfClosing) {
          // 自闭合空 <filter .../>：直接清理。
          i = openEnd;
          continue;
        }
        // 成对 <filter ...>...</filter>：扫描内部跳过注释/CDATA/引号，检测真实 <fe*> 基元。
        var j = openEnd;
        var hasPrimitive = false;
        var closeEnd = -1;
        var malformed = false;
        while (j < len) {
          final innerLt = svg.indexOf('<', j);
          if (innerLt == -1) {
            malformed = true;
            break;
          }
          final innerSpecial = skipXmlSpecial(innerLt);
          if (innerSpecial != -1) {
            j = innerSpecial;
            continue;
          }
          if (matchesIgnoreCase(innerLt, '</filter')) {
            var p = innerLt + 8;
            while (p < len &&
                (svg.codeUnitAt(p) == 0x20 ||
                    svg.codeUnitAt(p) == 0x09 ||
                    svg.codeUnitAt(p) == 0x0A ||
                    svg.codeUnitAt(p) == 0x0D)) {
              p++;
            }
            if (p < len && svg.codeUnitAt(p) == 0x3E /* > */) {
              closeEnd = p + 1;
              break;
            }
          }
          if (matchesIgnoreCase(innerLt, '<filter') &&
              isTagBoundary(innerLt + 7)) {
            // 畸形嵌套或未闭合的 <filter>：保守原样输出避免跨元素误删。
            malformed = true;
            break;
          }
          if (matchesIgnoreCase(innerLt, '<fe') &&
              innerLt + 3 < len &&
              isAsciiLetter(svg.codeUnitAt(innerLt + 3))) {
            hasPrimitive = true;
          }
          final (tagEnd, _) = scanTagEnd(innerLt);
          if (tagEnd == -1) {
            malformed = true;
            break;
          }
          j = tagEnd;
        }
        if (malformed || closeEnd == -1) {
          out.write(svg.substring(lt, openEnd));
          i = openEnd;
          continue;
        }
        if (onlyEmpty && hasPrimitive) {
          out.write(svg.substring(lt, closeEnd));
        }
        i = closeEnd;
        continue;
      }
      out.writeCharCode(0x3C /* < */);
      i = lt + 1;
    }
    return out.toString();
  }

  /// 在真实 XML `<style>...</style>` 块内剥离 CSS 块注释 `/* ... */`：
  /// 1. 外层词法级跳过 XML 注释、CDATA 与处理指令，不误匹配注释/CDATA 内的伪 `<style>` 标签；
  /// 2. 内层复用跨 XML/CDATA 界标词法原语，支持跨界 `/*` / `*/` 与引号转义，并在删除注释体时
  ///    严格保活途经的 `<![CDATA[` / `]]>` 界标，绝不破坏合法 XML 结构。
  static String _stripCommentsInStyleBlocks(String svg) {
    final out = StringBuffer();
    final len = svg.length;
    var i = 0;

    bool matchesIgnoreCase(int pos, String lowerLiteral) {
      if (pos + lowerLiteral.length > len) return false;
      for (var k = 0; k < lowerLiteral.length; k++) {
        var c = svg.codeUnitAt(pos + k);
        if (c >= 0x41 && c <= 0x5A) c += 32;
        if (c != lowerLiteral.codeUnitAt(k)) return false;
      }
      return true;
    }

    int skipXmlSpecial(int pos) {
      if (svg.startsWith('<!--', pos)) {
        final close = svg.indexOf('-->', pos + 4);
        return close == -1 ? len : close + 3;
      }
      if (svg.startsWith('<![CDATA[', pos)) {
        final close = svg.indexOf(']]>', pos + 9);
        return close == -1 ? len : close + 3;
      }
      if (svg.startsWith('<?', pos)) {
        final close = svg.indexOf('?>', pos + 2);
        return close == -1 ? len : close + 2;
      }
      return -1;
    }

    while (i < len) {
      final lt = svg.indexOf('<', i);
      if (lt == -1) {
        out.write(svg.substring(i));
        break;
      }
      if (lt > i) {
        out.write(svg.substring(i, lt));
      }
      final specialEnd = skipXmlSpecial(lt);
      if (specialEnd != -1) {
        out.write(svg.substring(lt, specialEnd));
        i = specialEnd;
        continue;
      }
      if (matchesIgnoreCase(lt, '<style') &&
          lt + 6 < len &&
          (_isXmlSpace(svg.codeUnitAt(lt + 6)) ||
              svg.codeUnitAt(lt + 6) == 0x3E /* > */ ||
              svg.codeUnitAt(lt + 6) == 0x2F /* / */)) {
        var p = lt + 6;
        int? quote;
        var selfClosing = false;
        var openEnd = -1;
        while (p < len) {
          final ch = svg.codeUnitAt(p);
          if (quote != null) {
            if (ch == quote) quote = null;
            p++;
            continue;
          }
          if (ch == 0x22 || ch == 0x27) {
            quote = ch;
            p++;
            continue;
          }
          if (ch == 0x2F && p + 1 < len && svg.codeUnitAt(p + 1) == 0x3E) {
            selfClosing = true;
            openEnd = p + 2;
            break;
          }
          if (ch == 0x3E) {
            openEnd = p + 1;
            break;
          }
          p++;
        }
        if (openEnd == -1) {
          out.write(svg.substring(lt));
          break;
        }
        out.write(svg.substring(lt, openEnd));
        i = openEnd;
        if (selfClosing) continue;

        var j = i;
        var closeStart = -1;
        var closeEnd = -1;
        while (j < len) {
          final nextLt = svg.indexOf('<', j);
          if (nextLt == -1) break;
          final innerSpecial = skipXmlSpecial(nextLt);
          if (innerSpecial != -1) {
            j = innerSpecial;
            continue;
          }
          if (matchesIgnoreCase(nextLt, '</style')) {
            var k = nextLt + 7;
            while (k < len && _isXmlSpace(svg.codeUnitAt(k))) {
              k++;
            }
            if (k < len && svg.codeUnitAt(k) == 0x3E) {
              closeStart = nextLt;
              closeEnd = k + 1;
              break;
            }
          }
          j = nextLt + 1;
        }
        if (closeStart != -1) {
          out
            ..write(_stripCssComments(svg.substring(i, closeStart)))
            ..write(svg.substring(closeStart, closeEnd));
          i = closeEnd;
        } else {
          out.write(_stripCssComments(svg.substring(i)));
          i = len;
        }
        continue;
      }
      out.writeCharCode(0x3C);
      i = lt + 1;
    }
    return out.toString();
  }

  /// W3C XML 1.0 `[2] Char` 合法 Unicode 码点校验，排除 NUL、非法控制字符及孤立代理码点。
  static bool _isValidXmlChar(int cp) =>
      cp == 0x09 ||
      cp == 0x0A ||
      cp == 0x0D ||
      (cp >= 0x20 && cp <= 0xD7FF) ||
      (cp >= 0xE000 && cp <= 0xFFFD) ||
      (cp >= 0x10000 && cp <= 0x10FFFF);

  /// 按 W3C XML 1.0 规范单遍 O(n) 解码 `<style>` 文本节点或 `style="..."` 属性值：
  /// - 非属性（`<style>` 块）：展开 `<![CDATA[...]]>`（内部字节逐字保留，绝不解码实体）、
  ///   丢弃 XML 注释（`<!--...-->`）与处理指令（`<?...?>`）；
  /// - 非 CDATA 文本与属性值：解码 5 个预定义实体（`&quot;` `&apos;` `&lt;` `&gt;` `&amp;`）
  ///   及合法数字字符引用（`&#DDD;` / `&#xHHH;`）；属性值内按 XML 1.0 §3.3.3 将字面空白规范化为空格；
  /// - 遇未闭合构造、自定义 DOCTYPE 实体或非法字符引用时返回 `null`，由调用方原样保留原文。
  static String? _decodeXmlText(String raw, {required bool isAttribute}) {
    final out = StringBuffer();
    final len = raw.length;
    var i = 0;

    while (i < len) {
      final c = raw.codeUnitAt(i);
      if (!isAttribute && c == 0x3C /* < */) {
        if (raw.startsWith('<![CDATA[', i)) {
          final close = raw.indexOf(']]>', i + 9);
          if (close == -1) return null;
          out.write(raw.substring(i + 9, close));
          i = close + 3;
          continue;
        }
        if (raw.startsWith('<!--', i)) {
          final close = raw.indexOf('-->', i + 4);
          if (close == -1) return null;
          i = close + 3;
          continue;
        }
        if (raw.startsWith('<?', i)) {
          final close = raw.indexOf('?>', i + 2);
          if (close == -1) return null;
          i = close + 2;
          continue;
        }
      }
      if (c == 0x26 /* & */) {
        if (i + 1 < len && raw.codeUnitAt(i + 1) == 0x23 /* # */) {
          var p = i + 2;
          final isHex = p < len && raw.codeUnitAt(p) == 0x78 /* x */;
          if (isHex) p++;
          final digitsStart = p;
          var cp = 0;
          var overflow = false;
          while (p < len) {
            final ch = raw.codeUnitAt(p);
            int? digit;
            if (ch >= 0x30 && ch <= 0x39) {
              digit = ch - 0x30;
            } else if (isHex && ch >= 0x41 && ch <= 0x46) {
              digit = ch - 0x41 + 10;
            } else if (isHex && ch >= 0x61 && ch <= 0x66) {
              digit = ch - 0x61 + 10;
            }
            if (digit == null) break;
            if (!overflow) {
              cp = cp * (isHex ? 16 : 10) + digit;
              if (cp > 0x10FFFF) overflow = true;
            }
            p++;
          }
          if (p > digitsStart &&
              p < len &&
              raw.codeUnitAt(p) == 0x3B /* ; */ &&
              !overflow &&
              _isValidXmlChar(cp)) {
            out.writeCharCode(cp);
            i = p + 1;
            continue;
          }
          return null;
        }
        if (raw.startsWith('quot;', i + 1)) {
          out.writeCharCode(0x22);
          i += 6;
          continue;
        }
        if (raw.startsWith('apos;', i + 1)) {
          out.writeCharCode(0x27);
          i += 6;
          continue;
        }
        if (raw.startsWith('lt;', i + 1)) {
          out.writeCharCode(0x3C);
          i += 4;
          continue;
        }
        if (raw.startsWith('gt;', i + 1)) {
          out.writeCharCode(0x3E);
          i += 4;
          continue;
        }
        if (raw.startsWith('amp;', i + 1)) {
          out.writeCharCode(0x26);
          i += 5;
          continue;
        }
        // 未知命名实体（如 DOCTYPE 自定义实体）或畸形 `&`：保守放弃改写，避免破坏原语义。
        return null;
      }
      if (isAttribute && (c == 0x09 || c == 0x0A || c == 0x0D)) {
        if (c == 0x0D && i + 1 < len && raw.codeUnitAt(i + 1) == 0x0A) {
          i++;
        }
        out.writeCharCode(0x20);
        i++;
        continue;
      }
      out.writeCharCode(c);
      i++;
    }
    return out.toString();
  }

  /// 将纯文本安全编码回 XML 文本节点或属性值（[attrQuote] 为外层引号码点 `"` 或 `'`）。
  /// 同时转义 `>` 防止意外出现非法 CharData 序列 `]]>`；属性值内额外保留解码自数字引用的制表/换行。
  static String _encodeXmlText(String text, {int? attrQuote}) {
    final out = StringBuffer();
    for (var i = 0; i < text.length; i++) {
      final c = text.codeUnitAt(i);
      switch (c) {
        case 0x26: // &
          out.write('&amp;');
        case 0x3C: // <
          out.write('&lt;');
        case 0x3E: // >
          out.write('&gt;');
        case 0x22: // "
          if (attrQuote == 0x22) {
            out.write('&quot;');
          } else {
            out.writeCharCode(c);
          }
        case 0x27: // '
          if (attrQuote == 0x27) {
            out.write('&apos;');
          } else {
            out.writeCharCode(c);
          }
        case 0x09:
          if (attrQuote != null) {
            out.write('&#9;');
          } else {
            out.writeCharCode(c);
          }
        case 0x0A:
          if (attrQuote != null) {
            out.write('&#10;');
          } else {
            out.writeCharCode(c);
          }
        case 0x0D:
          if (attrQuote != null) {
            out.write('&#13;');
          } else {
            out.writeCharCode(c);
          }
        default:
          out.writeCharCode(c);
      }
    }
    return out.toString();
  }

  /// 统一在「XML 解码 → 纯 CSS 变换 → XML 安全重编码」三段式管线中处理样式文本，
  /// 彻底免疫 CDATA / XML 注释 / 处理指令 / 命名与数字实体对 CSS 词法分析的一切混淆。
  /// 若纯 CSS 变换未产生变化（或 XML 含无法安全重写的畸形/自定义实体），直接返回原始 [raw]。
  static String _rewriteCssInXml(
    String raw, {
    required bool isAttribute,
    int? attrQuote,
    required String Function(String css) transform,
  }) {
    final decoded = _decodeXmlText(raw, isAttribute: isAttribute);
    if (decoded == null) return raw;
    final cleaned = transform(decoded);
    if (cleaned == decoded) return raw;
    return _encodeXmlText(cleaned, attrQuote: attrQuote);
  }

  /// 在纯 CSS 文本中消费一段引号字符串（严格按 W3C CSS Syntax Level 3 §4.3.5 与 §4.3.7 处理：
  /// 支持反斜杠续行转义及 1–6 位十六进制转义后的单个终止换行/空白，未转义换行终止坏字符串）。
  static int _consumePureCssString(
    String css,
    int pos,
    StringBuffer? sink, {
    StringBuffer? preludeSink,
  }) {
    final len = css.length;
    final quote = css.codeUnitAt(pos);
    sink?.writeCharCode(quote);
    preludeSink?.writeCharCode(quote);
    var p = pos + 1;
    while (p < len) {
      final ch = css.codeUnitAt(p);
      if (ch == 0x5C /* \ */) {
        if (p + 1 >= len) {
          sink?.writeCharCode(ch);
          preludeSink?.writeCharCode(ch);
          p++;
          break;
        }
        final next = css.codeUnitAt(p + 1);
        final int nextP;
        if (next == 0x0A || next == 0x0D || next == 0x0C) {
          // §4.3.5：反斜杠紧接换行（续行转义），消费 \r\n 或单个换行符。
          nextP =
              (next == 0x0D && p + 2 < len && css.codeUnitAt(p + 2) == 0x0A)
              ? p + 3
              : p + 2;
        } else {
          // §4.3.7：完整消费反斜杠转义（含 1–6 位十六进制及可选单个终止空白/换行）。
          final (escapedEnd, _) = _consumeCssEscape(css, p);
          nextP = escapedEnd;
        }
        if (sink != null || preludeSink != null) {
          final segment = css.substring(p, nextP);
          sink?.write(segment);
          preludeSink?.write(segment);
        }
        p = nextP;
        continue;
      }
      if (ch == 0x0A || ch == 0x0D || ch == 0x0C) {
        // CSS Syntax Level 3 §4.3.5：未转义换行直接终止坏字符串，不吞噬下一行规则。
        break;
      }
      sink?.writeCharCode(ch);
      preludeSink?.writeCharCode(ch);
      p++;
      if (ch == quote) break;
    }
    return p;
  }

  static bool _isCssSpace(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D || c == 0x0C;

  static bool _isCssIdentContinuation(int c) =>
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      (c >= 0x30 && c <= 0x39) ||
      c == 0x2D /* - */ ||
      c == 0x5F /* _ */ ||
      c >= 0x80;

  static bool _isValidCssEscape(String css, int pos) {
    if (pos + 1 >= css.length || css.codeUnitAt(pos) != 0x5C /* \ */) {
      return false;
    }
    final next = css.codeUnitAt(pos + 1);
    return next != 0x0A && next != 0x0D && next != 0x0C;
  }

  /// 按 W3C CSS Syntax Level 3 §4.3.7 消费从 [pos]（指向 `\`）开始的单个 CSS 转义序列，
  /// 返回 `(nextPos, decodedCodePoint)`。
  static (int nextPos, int codePoint) _consumeCssEscape(String css, int pos) {
    final len = css.length;
    var p = pos + 1;
    if (p >= len) return (len, 0xFFFD);
    final first = css.codeUnitAt(p);
    int hexVal(int c) {
      if (c >= 0x30 && c <= 0x39) return c - 0x30;
      if (c >= 0x41 && c <= 0x46) return c - 0x41 + 10;
      if (c >= 0x61 && c <= 0x66) return c - 0x61 + 10;
      return -1;
    }

    final firstHex = hexVal(first);
    if (firstHex != -1) {
      var cp = firstHex;
      p++;
      var count = 1;
      while (p < len && count < 6) {
        final d = hexVal(css.codeUnitAt(p));
        if (d == -1) break;
        cp = (cp << 4) | d;
        p++;
        count++;
      }
      if (p < len && _isCssSpace(css.codeUnitAt(p))) {
        if (css.codeUnitAt(p) == 0x0D &&
            p + 1 < len &&
            css.codeUnitAt(p + 1) == 0x0A) {
          p += 2;
        } else {
          p++;
        }
      }
      if (cp == 0 || (cp >= 0xD800 && cp <= 0xDFFF) || cp > 0x10FFFF) {
        cp = 0xFFFD;
      }
      return (p, cp);
    }
    return (p + 1, first);
  }

  /// 按 W3C CSS Syntax Level 3 规则从 [pos] 读取单个可含反斜杠/十六进制转义的 CSS 标识符，
  /// 返回 `(endPos, lowerDecoded)`；一旦解码长度超过 [maxDecodedLen] 立即提前中止（保证 O(1) 探测）。
  static (int endPos, String lowerDecoded) _tryReadCssIdent(
    String css,
    int pos, {
    required int maxDecodedLen,
  }) {
    final len = css.length;
    var p = pos;
    final out = StringBuffer();
    var decodedCount = 0;

    while (p < len) {
      final ch = css.codeUnitAt(p);
      if (_isValidCssEscape(css, p)) {
        if (decodedCount >= maxDecodedLen) return (-1, '');
        final (nextP, cp) = _consumeCssEscape(css, p);
        out.writeCharCode(cp >= 0x41 && cp <= 0x5A ? cp + 32 : cp);
        decodedCount++;
        p = nextP;
        continue;
      }
      if (_isCssIdentContinuation(ch)) {
        if (decodedCount >= maxDecodedLen) return (-1, '');
        out.writeCharCode(ch >= 0x41 && ch <= 0x5A ? ch + 32 : ch);
        decodedCount++;
        p++;
        continue;
      }
      break;
    }
    if (decodedCount == 0) return (-1, '');
    return (p, out.toString());
  }

  /// 按 W3C CSS Syntax Level 3 §4.3.6 与 §4.3.14 消费未加引号的 `<url-token>`
  /// （支持 `url(...)`、`URL(...)` 及 `u\72l(...)` / `\75\72\6c(...)` 等合法 CSS 转义拼写），
  /// 防止未加引号 URL 中的 `/*`、`;`、`{` 等字符被误判为注释起点或声明边界。
  /// 若 `url(` 后跳过空白遇到引号（`"` / `'`），返回 `-1` 交回主循环按普通函数与引号字符串处理。
  static int _tryConsumePureCssUnquotedUrl(
    String css,
    int pos,
    int prevCssChar,
    StringBuffer? sink, {
    StringBuffer? preludeSink,
  }) {
    if (prevCssChar != -1 && _isCssIdentContinuation(prevCssChar)) return -1;
    final len = css.length;
    final (identEnd, lowerName) = _tryReadCssIdent(css, pos, maxDecodedLen: 3);
    if (identEnd == -1 ||
        lowerName != 'url' ||
        identEnd >= len ||
        css.codeUnitAt(identEnd) != 0x28 /* ( */) {
      return -1;
    }
    var p = identEnd + 1;
    while (p < len && _isCssSpace(css.codeUnitAt(p))) {
      p++;
    }
    if (p < len) {
      final first = css.codeUnitAt(p);
      if (first == 0x22 /* " */ || first == 0x27 /* ' */) return -1;
    }

    /// W3C CSS Syntax Level 3 §4.3.14：bad-url 恢复，消耗至下一个未转义 `)` 或 EOF。
    int consumeBadUrl(int start) {
      var q = start;
      while (q < len) {
        final ch = css.codeUnitAt(q);
        if (ch == 0x29 /* ) */) return q + 1;
        if (_isValidCssEscape(css, q)) {
          final (nextQ, _) = _consumeCssEscape(css, q);
          q = nextQ;
          continue;
        }
        q++;
      }
      return q;
    }

    while (p < len) {
      final ch = css.codeUnitAt(p);
      if (ch == 0x29 /* ) */) {
        p++;
        break;
      }
      if (_isCssSpace(ch)) {
        while (p < len && _isCssSpace(css.codeUnitAt(p))) {
          p++;
        }
        if (p >= len) break;
        if (css.codeUnitAt(p) == 0x29 /* ) */) {
          p++;
          break;
        }
        p = consumeBadUrl(p);
        break;
      }
      if (ch == 0x5C /* \ */) {
        if (_isValidCssEscape(css, p)) {
          final (nextP, _) = _consumeCssEscape(css, p);
          p = nextP;
          continue;
        }
        p = consumeBadUrl(p + 1);
        break;
      }
      if (ch == 0x22 ||
          ch == 0x27 ||
          ch == 0x28 ||
          ch <= 0x08 ||
          ch == 0x0B ||
          (ch >= 0x0E && ch <= 0x1F) ||
          ch == 0x7F) {
        p = consumeBadUrl(p + 1);
        break;
      }
      p++;
    }
    if (sink != null || preludeSink != null) {
      final segment = css.substring(pos, p);
      sink?.write(segment);
      preludeSink?.write(segment);
    }
    return p;
  }

  static bool _isCssTokenJoinChar(int c) =>
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      (c >= 0x30 && c <= 0x39) ||
      c == 0x2D /* - */ ||
      c == 0x5F /* _ */ ||
      c == 0x25 /* % */ ||
      c == 0x5C /* \ */ ||
      c >= 0x80;

  /// 在已解码的纯 CSS 文本上剥离块注释 `/* ... */`，严格 O(n) 单遍扫描（不前瞻），
  /// 跳过引号字符串、引号外反斜杠转义与未加引号 `url(...)`（含转义拼写 `u\72l(...)`）；
  /// 仅当一组连续注释的前后字符均为词元粘连字符（如 `1px/*1*//*2*/solid`）时才补空格，
  /// 避免在复合选择器（如 `.a/**//**/.b`）中间误插空格将其篡改为后代选择器 `.a .b`。
  static String _stripCssCommentsPure(String css) {
    if (!css.contains('/*')) return css;
    final buf = StringBuffer();
    final len = css.length;
    var i = 0;
    var prevCssChar = -1;
    var pendingCommentGap = false;

    while (i < len) {
      final c = css.codeUnitAt(i);
      if (c == 0x2F /* / */ &&
          i + 1 < len &&
          css.codeUnitAt(i + 1) == 0x2A /* * */) {
        final close = css.indexOf('*/', i + 2);
        pendingCommentGap = true;
        i = close == -1 ? len : close + 2;
        continue;
      }
      if (pendingCommentGap) {
        if (prevCssChar != -1 &&
            _isCssTokenJoinChar(prevCssChar) &&
            _isCssTokenJoinChar(c)) {
          buf.writeCharCode(0x20);
        }
        // CSS 注释本身总是词元边界，注释后的首字符绝不是前一个标识符的延续。
        prevCssChar = -1;
        pendingCommentGap = false;
      }
      if (c == 0x75 /* u */ || c == 0x55 /* U */ || c == 0x5C /* \ */) {
        final urlEnd = _tryConsumePureCssUnquotedUrl(css, i, prevCssChar, buf);
        if (urlEnd != -1) {
          prevCssChar = css.codeUnitAt(urlEnd - 1);
          i = urlEnd;
          continue;
        }
      }
      if (_isValidCssEscape(css, i)) {
        // 引号外 CSS 反斜杠转义（如 `.a\"b/*c*/`），按规范完整消费避免误开引号或注释。
        final (nextI, _) = _consumeCssEscape(css, i);
        buf.write(css.substring(i, nextI));
        prevCssChar = 0x61; // 转义后属于标识符字符
        i = nextI;
        continue;
      }
      if (c == 0x22 /* " */ || c == 0x27 /* ' */) {
        i = _consumePureCssString(css, i, buf);
        prevCssChar = c;
        continue;
      }
      buf.writeCharCode(c);
      prevCssChar = c;
      i++;
    }
    return buf.toString();
  }

  /// 剥离 `<style>` 块内的 CSS 块注释 `/* ... */`：先按 XML 1.0 完整解码（展开 CDATA、解码
  /// `&quot;` / `&#34;` 等实体），再执行纯 CSS 单遍注释剥离，有改动时安全重编码回 XML。
  static String _stripCssComments(String raw) {
    if (!raw.contains('/*') && !_hasXmlSpecialOrEntity(raw)) return raw;
    return _rewriteCssInXml(
      raw,
      isAttribute: false,
      transform: _stripCssCommentsPure,
    );
  }

  static final RegExp _scriptPattern = RegExp(
    r'<script\b[^>]*>.*?</script>|<script\b[^>]*/>',
    caseSensitive: false,
    dotAll: true,
  );

  static final RegExp _eventAttrPattern = RegExp(
    '''\\son[a-z]+\\s*=\\s*("[^"]*"|'[^']*')''',
    caseSensitive: false,
  );

  static final RegExp _dangerousHrefPattern = RegExp(
    '''\\s(?:xlink:)?href\\s*=\\s*("\\s*(?:file|javascript)\\s*:[^"]*"'''
    """|'\\s*(?:file|javascript)\\s*:[^']*')""",
    caseSensitive: false,
  );

  /// 按目标主题求值 `@media (prefers-color-scheme: ...)` 块。
  ///
  /// 渲染引擎(jovial / full_svg_flutter)都不求值媒询——暗色规则整块
  /// 被丢,SVG 永远渲染成亮色。此变换在喂给引擎前做浏览器同款求值:
  /// 命中当前主题的块**展开**为普通规则(参与正常级联),不命中的块
  /// **删除**。花括号配平扫描,块内嵌套规则安全。
  static String resolveColorSchemeMedia(String svg, {required bool dark}) {
    final mediaOpen = RegExp(r'@media\s*([^{]*)\{', caseSensitive: false);
    final scheme = RegExp(r'prefers-color-scheme\s*:\s*(dark|light)');
    StringBuffer? buf;
    var pos = 0;
    for (final m in mediaOpen.allMatches(svg)) {
      if (m.start < pos) continue; // 已被前一个块消费
      final schemeMatch = scheme.firstMatch(m.group(1)!.toLowerCase());
      if (schemeMatch == null) continue; // 非主题媒询,原样保留
      // 花括号配平找块尾
      var depth = 1;
      var i = m.end;
      while (i < svg.length && depth > 0) {
        final c = svg.codeUnitAt(i);
        if (c == 0x7B) {
          depth++;
        } else if (c == 0x7D) {
          depth--;
        }
        i++;
      }
      buf ??= StringBuffer();
      buf.write(svg.substring(pos, m.start));
      if ((schemeMatch.group(1) == 'dark') == dark) {
        buf.write(svg.substring(m.end, i - 1)); // 展开块内规则
      }
      pos = i;
    }
    if (buf == null) return svg;
    buf.write(svg.substring(pos));
    return buf.toString();
  }

  /// 移除 `<filter>` 元素和相关属性引用
  static String _removeFilters(String content) {
    String result = content;

    // 1. 词法级移除全部真实 <filter> 元素，跳过 XML 注释与 CDATA 避免误删前景节点。
    if (_hasFilterTagPattern.hasMatch(result)) {
      result = _stripFilters(result, onlyEmpty: false);
    }

    // 2. 词法级移除真实起始标签中的 filter 属性，以及 style 属性 / <style> 块中的 CSS filter 声明，
    // 绝不在整份 XML 上裸跑正则避免跨注释/CDATA 误删前景节点；
    // 若含 XML 特殊构造、实体或 CSS 反斜杠转义（如 `fil<![CDATA[ter`、`&#x66;ilter`、`\66 ilter`），同样进入扫描器避免漏检。
    if (_hasFilterWordPattern.hasMatch(result) ||
        _hasXmlSpecialOrEntity(result) ||
        result.contains('\\')) {
      result = _stripFilterReferences(result);
    }

    return result;
  }

  static final RegExp _hasFilterWordPattern = RegExp(
    r'filter',
    caseSensitive: false,
  );

  static bool _isXmlSpace(int c) =>
      c == 0x20 || c == 0x09 || c == 0x0A || c == 0x0D;

  static bool _isCssIdentChar(int c) =>
      (c >= 0x41 && c <= 0x5A) ||
      (c >= 0x61 && c <= 0x7A) ||
      (c >= 0x30 && c <= 0x39) ||
      c == 0x2D /* - */ ||
      c == 0x5F /* _ */;

  /// 从已解码的纯 CSS 文本中剥离 `filter: ...` 声明：
  /// - [inlineStyle] 为 true 时按内联声明列表处理（顶层即声明上下文）；
  /// - [inlineStyle] 为 false 时按完整 `<style>` 样式表处理：维护规则块栈（区分 `@media`/
  ///   `@supports`/`@keyframes` 等分组规则列表与普通选择器声明块），对选择器上下文
  ///   （如 `.filter:hover` 或嵌套选择器）绝不误删，且跳过引号字符串、未加引号 `url(...)`、
  ///   注释与反斜杠转义（同时识别 `\66 ilter` 等转义属性名）。
  static String _stripCssFilterDeclarationsPure(
    String css, {
    required bool inlineStyle,
  }) {
    if (!_hasFilterWordPattern.hasMatch(css) && !css.contains('\\')) return css;
    final out = StringBuffer();
    final len = css.length;
    var i = 0;
    // true = 当前 `{...}` 是分组规则列表（内部装子选择器规则，如 @media/@supports/@keyframes）；
    // false = 当前 `{...}` 是声明列表（内部装 CSS 声明）。
    final blockIsRuleList = <bool>[];
    final preludeBuf = StringBuffer();
    var canStartDecl = inlineStyle;
    var prevCssChar = -1;

    bool inDeclarationContext() =>
        inlineStyle || (blockIsRuleList.isNotEmpty && !blockIsRuleList.last);

    bool isGroupingAtRulePrelude(String rawPrelude) {
      final trimmed = rawPrelude.trimLeft().toLowerCase();
      if (!trimmed.startsWith('@')) return false;
      // 仅直接承载声明块的 @-rule（如 @font-face / @page / @property）进入声明列表，
      // 其余分组 @-rule（@media / @supports / @keyframes / @layer / @container / @scope 等）进入规则列表。
      var k = 1;
      while (k < trimmed.length && _isCssIdentChar(trimmed.codeUnitAt(k))) {
        k++;
      }
      final name = trimmed.substring(1, k);
      return name != 'font-face' && name != 'page' && name != 'property';
    }

    while (i < len) {
      final c = css.codeUnitAt(i);
      // 跳过 CSS 块注释 /* ... */（原样保留）
      if (c == 0x2F /* / */ &&
          i + 1 < len &&
          css.codeUnitAt(i + 1) == 0x2A /* * */) {
        final close = css.indexOf('*/', i + 2);
        final end = close == -1 ? len : close + 2;
        out.write(css.substring(i, end));
        prevCssChar = -1;
        i = end;
        continue;
      }
      if (inDeclarationContext() &&
          canStartDecl &&
          (c == 0x66 /* f */ || c == 0x46 /* F */ || c == 0x5C /* \ */)) {
        final (nameEnd, lowerName) = _tryReadCssIdent(
          css,
          i,
          maxDecodedLen: 6,
        );
        if (nameEnd != -1 && lowerName == 'filter') {
          var p = nameEnd;
          // 跳过 `filter` 与 `:` 之间的空白和 CSS 注释。
          while (p < len) {
            final ch = css.codeUnitAt(p);
            if (_isCssSpace(ch)) {
              p++;
              continue;
            }
            if (ch == 0x2F && p + 1 < len && css.codeUnitAt(p + 1) == 0x2A) {
              final close = css.indexOf('*/', p + 2);
              p = close == -1 ? len : close + 2;
              continue;
            }
            break;
          }
          if (p < len && css.codeUnitAt(p) == 0x3A /* : */) {
            // 扫描至声明尾 `;` 或块尾 `}`（保留 `}`），跳过未加引号 `url(...)`、引号、注释、转义与括号；
            // 若在分号或 `}` 之前遇到 `{`（例如 CSS 嵌套伪类选择器 `filter:hover { ... }`），
            // 说明不是声明而是选择器，立即放弃删除并按普通文本处理。
            p++;
            var parenDepth = 0;
            var sawOpenBrace = false;
            var valPrevChar = 0x3A /* : */;
            while (p < len) {
              final ch = css.codeUnitAt(p);
              if (ch == 0x2F && p + 1 < len && css.codeUnitAt(p + 1) == 0x2A) {
                final close = css.indexOf('*/', p + 2);
                valPrevChar = -1;
                p = close == -1 ? len : close + 2;
                continue;
              }
              if (ch == 0x75 /* u */ ||
                  ch == 0x55 /* U */ ||
                  ch == 0x5C /* \ */) {
                final urlEnd = _tryConsumePureCssUnquotedUrl(
                  css,
                  p,
                  valPrevChar,
                  null,
                );
                if (urlEnd != -1) {
                  valPrevChar = css.codeUnitAt(urlEnd - 1);
                  p = urlEnd;
                  continue;
                }
              }
              if (_isValidCssEscape(css, p)) {
                final (nextP, _) = _consumeCssEscape(css, p);
                valPrevChar = 0x61;
                p = nextP;
                continue;
              }
              if (ch == 0x22 || ch == 0x27) {
                p = _consumePureCssString(css, p, null);
                valPrevChar = ch;
                continue;
              }
              if (ch == 0x28 /* ( */) {
                parenDepth++;
                valPrevChar = ch;
                p++;
                continue;
              }
              if (ch == 0x29 /* ) */) {
                if (parenDepth > 0) parenDepth--;
                valPrevChar = ch;
                p++;
                continue;
              }
              if (parenDepth == 0 && ch == 0x7B /* { */) {
                sawOpenBrace = true;
                break;
              }
              if (parenDepth == 0 && ch == 0x3B /* ; */) {
                p++;
                break;
              }
              if (parenDepth == 0 && ch == 0x7D /* } */) {
                break;
              }
              valPrevChar = ch;
              p++;
            }
            if (!sawOpenBrace) {
              i = p;
              prevCssChar = 0x3B;
              canStartDecl = inDeclarationContext();
              continue;
            }
          }
        }
      }
      // 跳过未加引号 `url(...)`（含转义拼写 `u\72l(...)`），防止 URL 内的 `/*` 吞噬后续 filter 声明。
      if (c == 0x75 /* u */ || c == 0x55 /* U */ || c == 0x5C /* \ */) {
        final urlEnd = _tryConsumePureCssUnquotedUrl(
          css,
          i,
          prevCssChar,
          out,
          preludeSink: (!inlineStyle && !inDeclarationContext())
              ? preludeBuf
              : null,
        );
        if (urlEnd != -1) {
          prevCssChar = css.codeUnitAt(urlEnd - 1);
          canStartDecl = false;
          i = urlEnd;
          continue;
        }
      }
      // 引号外反斜杠转义，按 W3C CSS 规范完整消费避免误开引号或误判边界字符。
      if (_isValidCssEscape(css, i)) {
        final (nextI, _) = _consumeCssEscape(css, i);
        final escapedSeg = css.substring(i, nextI);
        out.write(escapedSeg);
        if (!inlineStyle && !inDeclarationContext()) {
          preludeBuf.write(escapedSeg);
        }
        prevCssChar = 0x61;
        canStartDecl = false;
        i = nextI;
        continue;
      }
      // 跳过引号字符串
      if (c == 0x22 /* " */ || c == 0x27 /* ' */) {
        i = _consumePureCssString(
          css,
          i,
          out,
          preludeSink: (!inlineStyle && !inDeclarationContext())
              ? preludeBuf
              : null,
        );
        prevCssChar = c;
        canStartDecl = false;
        continue;
      }
      out.writeCharCode(c);
      prevCssChar = c;
      if (c == 0x7B /* { */) {
        if (!inlineStyle) {
          blockIsRuleList.add(isGroupingAtRulePrelude(preludeBuf.toString()));
          preludeBuf.clear();
        }
        canStartDecl = inDeclarationContext();
      } else if (c == 0x7D /* } */) {
        if (!inlineStyle) {
          if (blockIsRuleList.isNotEmpty) blockIsRuleList.removeLast();
          preludeBuf.clear();
        }
        canStartDecl = inDeclarationContext();
      } else if (c == 0x3B /* ; */) {
        if (!inlineStyle) preludeBuf.clear();
        canStartDecl = inDeclarationContext();
      } else if (!_isCssSpace(c)) {
        if (!inlineStyle && !inDeclarationContext()) {
          preludeBuf.writeCharCode(c);
        }
        // 声明名开头之前只允许空白与注释，遇到任意其他字符（如 `.`、`#`、`[` 等）即退出声明起手态。
        canStartDecl = false;
      } else if (!inlineStyle && !inDeclarationContext()) {
        preludeBuf.writeCharCode(c);
      }
      i++;
    }
    return out.toString();
  }

  /// 从 XML `<style>` 块正文或 `style="..."` 属性值中剥离 `filter: ...` 声明：
  /// 统一经由「XML 1.0 解码 → 纯 CSS 声明剥离 → XML 安全重编码」管线，彻底覆盖
  /// CDATA / XML 注释 / 处理指令 / 命名与数字实体及 CSS 反斜杠转义全部混淆变体。
  static String _stripCssFilterDeclarations(
    String raw, {
    required bool inlineStyle,
    int? attrQuote,
  }) {
    if (!_hasFilterWordPattern.hasMatch(raw) &&
        !_hasXmlSpecialOrEntity(raw) &&
        !raw.contains('\\')) {
      return raw;
    }
    return _rewriteCssInXml(
      raw,
      isAttribute: inlineStyle,
      attrQuote: attrQuote,
      transform: (css) =>
          _stripCssFilterDeclarationsPure(css, inlineStyle: inlineStyle),
    );
  }

  /// 仅在真实 XML 起始标签的属性和真实 `<style>` 块中清理 `filter` 属性与 CSS `filter:` 声明，
  /// 原样跳过 XML 注释（`<!--...-->`）、CDATA（`<![CDATA[...]]>`）与处理指令（`<?...?>`）。
  static String _stripFilterReferences(String svg) {
    final out = StringBuffer();
    final len = svg.length;
    var i = 0;

    bool matchesIgnoreCase(int pos, String lowerLiteral) {
      if (pos + lowerLiteral.length > len) return false;
      for (var k = 0; k < lowerLiteral.length; k++) {
        var c = svg.codeUnitAt(pos + k);
        if (c >= 0x41 && c <= 0x5A) c += 32;
        if (c != lowerLiteral.codeUnitAt(k)) return false;
      }
      return true;
    }

    int skipXmlSpecial(int pos) {
      if (svg.startsWith('<!--', pos)) {
        final close = svg.indexOf('-->', pos + 4);
        return close == -1 ? len : close + 3;
      }
      if (svg.startsWith('<![CDATA[', pos)) {
        final close = svg.indexOf(']]>', pos + 9);
        return close == -1 ? len : close + 3;
      }
      if (svg.startsWith('<?', pos)) {
        final close = svg.indexOf('?>', pos + 2);
        return close == -1 ? len : close + 2;
      }
      return -1;
    }

    /// 扫描起始标签 `<tag ...>`，移除 `filter` 属性并清理 `style` 属性内的 `filter:` 声明。
    /// 返回 `(endIndex, isStyleOpenNotSelfClosing)`；若标签未闭合返回 `(-1, false)`。
    (int end, bool isStyleOpen) rewriteStartTag(int start) {
      var p = start + 1;
      final nameStart = p;
      while (p < len &&
          !_isXmlSpace(svg.codeUnitAt(p)) &&
          svg.codeUnitAt(p) != 0x3E &&
          svg.codeUnitAt(p) != 0x2F) {
        p++;
      }
      final tagName = svg.substring(nameStart, p).toLowerCase();
      final tagBuf = StringBuffer()..write(svg.substring(start, p));
      var selfClosing = false;

      while (p < len) {
        final wsStart = p;
        while (p < len && _isXmlSpace(svg.codeUnitAt(p))) {
          p++;
        }
        if (p >= len) return (-1, false);
        final ch = svg.codeUnitAt(p);
        if (ch == 0x3E /* > */) {
          tagBuf.write(svg.substring(wsStart, p + 1));
          out.write(tagBuf);
          return (p + 1, tagName == 'style' && !selfClosing);
        }
        if (ch == 0x2F /* / */ &&
            p + 1 < len &&
            svg.codeUnitAt(p + 1) == 0x3E /* > */) {
          selfClosing = true;
          tagBuf.write(svg.substring(wsStart, p + 2));
          out.write(tagBuf);
          return (p + 2, false);
        }

        // 读取属性名
        final attrNameStart = p;
        while (p < len &&
            !_isXmlSpace(svg.codeUnitAt(p)) &&
            svg.codeUnitAt(p) != 0x3D /* = */ &&
            svg.codeUnitAt(p) != 0x3E &&
            svg.codeUnitAt(p) != 0x2F) {
          p++;
        }
        if (p == attrNameStart) {
          // 畸形起始标签（例如孤立 `/` 或非法 `=`）：立即终止该标签清理，
          // 保证循环严格单调前进不卡死，并交由下游 XML 解析器按无效文档处理。
          return (-1, false);
        }
        final attrName = svg.substring(attrNameStart, p).toLowerCase();
        var afterName = p;
        while (afterName < len && _isXmlSpace(svg.codeUnitAt(afterName))) {
          afterName++;
        }
        if (afterName >= len || svg.codeUnitAt(afterName) != 0x3D /* = */) {
          // 布尔/无值属性
          if (attrName != 'filter') {
            tagBuf.write(svg.substring(wsStart, p));
          }
          continue;
        }
        var valPos = afterName + 1;
        while (valPos < len && _isXmlSpace(svg.codeUnitAt(valPos))) {
          valPos++;
        }
        if (valPos >= len) return (-1, false);
        final q = svg.codeUnitAt(valPos);
        if (q == 0x22 /* " */ || q == 0x27 /* ' */) {
          final closeQ = svg.indexOf(String.fromCharCode(q), valPos + 1);
          if (closeQ == -1) return (-1, false);
          final attrEnd = closeQ + 1;
          if (attrName == 'filter') {
            // 丢弃整个 filter="..." 属性
          } else if (attrName == 'style') {
            final rawVal = svg.substring(valPos + 1, closeQ);
            final cleanedVal = _stripCssFilterDeclarations(
              rawVal,
              inlineStyle: true,
              attrQuote: q,
            );
            tagBuf
              ..write(svg.substring(wsStart, valPos + 1))
              ..write(cleanedVal)
              ..writeCharCode(q);
          } else {
            tagBuf.write(svg.substring(wsStart, attrEnd));
          }
          p = attrEnd;
        } else {
          // 非引号属性值（容错）
          var valEnd = valPos;
          while (valEnd < len &&
              !_isXmlSpace(svg.codeUnitAt(valEnd)) &&
              svg.codeUnitAt(valEnd) != 0x3E &&
              svg.codeUnitAt(valEnd) != 0x2F) {
            valEnd++;
          }
          if (valEnd == valPos) return (-1, false);
          if (attrName != 'filter') {
            tagBuf.write(svg.substring(wsStart, valEnd));
          }
          p = valEnd;
        }
      }
      return (-1, false);
    }

    while (i < len) {
      final lt = svg.indexOf('<', i);
      if (lt == -1) {
        out.write(svg.substring(i));
        break;
      }
      if (lt > i) {
        out.write(svg.substring(i, lt));
      }
      final specialEnd = skipXmlSpecial(lt);
      if (specialEnd != -1) {
        out.write(svg.substring(lt, specialEnd));
        i = specialEnd;
        continue;
      }
      if (lt + 1 < len) {
        final next = svg.codeUnitAt(lt + 1);
        if (next == 0x2F /* / */ || next == 0x21 /* ! */) {
          // 闭合标签或 DOCTYPE 等声明：原样拷贝至 `>`。
          final close = svg.indexOf('>', lt + 2);
          final end = close == -1 ? len : close + 1;
          out.write(svg.substring(lt, end));
          i = end;
          continue;
        }
        final (tagEnd, isStyleOpen) = rewriteStartTag(lt);
        if (tagEnd == -1) {
          out.write(svg.substring(lt));
          break;
        }
        i = tagEnd;
        if (isStyleOpen) {
          // 定位真实闭合 `</style>`（跳过 XML 注释、处理指令与 CDATA），将整段样式表正文
          // 一次性交给连续状态机 `_stripCssFilterDeclarations(..., inlineStyle: false)`，
          // 避免规则体内穿插注释或处理指令时重置花括号/规则块状态。
          var j = i;
          var closeStart = -1;
          var closeEnd = -1;
          while (j < len) {
            final nextLt = svg.indexOf('<', j);
            if (nextLt == -1) break;
            final innerSpecial = skipXmlSpecial(nextLt);
            if (innerSpecial != -1) {
              j = innerSpecial;
              continue;
            }
            if (matchesIgnoreCase(nextLt, '</style')) {
              var k = nextLt + 7;
              while (k < len && _isXmlSpace(svg.codeUnitAt(k))) {
                k++;
              }
              if (k < len && svg.codeUnitAt(k) == 0x3E /* > */) {
                closeStart = nextLt;
                closeEnd = k + 1;
                break;
              }
            }
            j = nextLt + 1;
          }
          if (closeStart != -1) {
            out
              ..write(
                _stripCssFilterDeclarations(
                  svg.substring(i, closeStart),
                  inlineStyle: false,
                ),
              )
              ..write(svg.substring(closeStart, closeEnd));
            i = closeEnd;
          } else {
            out.write(
              _stripCssFilterDeclarations(
                svg.substring(i),
                inlineStyle: false,
              ),
            );
            i = len;
          }
        }
        continue;
      }
      out.writeCharCode(0x3C);
      i = lt + 1;
    }
    return out.toString();
  }

  /// 移除 SMIL 动画标签
  static String _removeAnimations(String content) {
    final smilPattern = RegExp(
      r'<(animate|animateTransform|animateMotion|animateColor|set)\b[^>]*(?:/>|>.*?</\1>)',
      caseSensitive: false,
      dotAll: true,
    );
    return content.replaceAll(smilPattern, '');
  }

  /// 处理嵌套的 SVG 标签 - 提取内层 SVG 的内容合并到外层
  static String _flattenNestedSvg(String content) {
    String result = content;

    final nestedSvgPattern = RegExp(
      r'(<svg\b[^>]*>)\s*<svg\b[^>]*>(.*?)</svg>\s*(</svg>)',
      caseSensitive: false,
      dotAll: true,
    );

    while (nestedSvgPattern.hasMatch(result)) {
      result = result.replaceFirstMapped(nestedSvgPattern, (match) {
        final outerStart = match.group(1)!;
        final innerContent = match.group(2)!;
        final outerEnd = match.group(3)!;
        return '$outerStart$innerContent$outerEnd';
      });
    }

    return result;
  }
}
