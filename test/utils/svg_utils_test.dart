// ignore_for_file: implementation_imports
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/animated_svg_document_cache.dart';
import 'package:fluxdo/utils/svg_utils.dart';
import 'package:full_svg_flutter/src/animation/animated_svg_painter.dart';
import 'package:jovial_svg/jovial_svg.dart';

void main() {
  group('SvgUtils.isSvgBytes', () {
    test('detects SVG content behind a misleading file extension', () {
      final bytes = utf8.encode('''
<?xml version="1.0"?>
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 500 500">
  <path d="M0 0h10v10z" />
</svg>
''');

      expect(SvgUtils.isSvgBytes(bytes), isTrue);
    });

    test('skips UTF-8 BOM and leading whitespace', () {
      final bytes = <int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('\n  <svg viewBox="0 0 1 1"></svg>'),
      ];

      expect(SvgUtils.isSvgBytes(bytes), isTrue);
    });

    test('does not treat arbitrary XML as SVG', () {
      final bytes = utf8.encode('<?xml version="1.0"?><rss></rss>');

      expect(SvgUtils.isSvgBytes(bytes), isFalse);
    });

    test('does not treat PNG bytes as SVG', () {
      final bytes = <int>[0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];

      expect(SvgUtils.isSvgBytes(bytes), isFalse);
    });

    test('detects SVG after XML comments, long prolog, DOCTYPE and namespace prefix', () {
      final longComment = '<!-- ${'a' * 5000} -->';
      final withCommentAndDoctype = utf8.encode(
        '$longComment\n'
        '<?xml-stylesheet type="text/css" href="s.css"?>\n'
        '<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" '
        '"http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" '
        '[<!ENTITY x "1"><!-- inner --><?pi ]> "unclosed \'quote ?>]>\n'
        '<svg xmlns="http://www.w3.org/2000/svg" width="10" height="10"/>',
      );
      expect(SvgUtils.isSvgContentBytes(withCommentAndDoctype), isTrue);
      expect(SvgUtils.isSvgBytes(withCommentAndDoctype), isTrue);

      final unclosedDoctypePi = utf8.encode(
        '<!DOCTYPE svg [<?pi ]><svg xmlns="http://www.w3.org/2000/svg"/>',
      );
      expect(SvgUtils.isSvgContentBytes(unclosedDoctypePi), isFalse);
      expect(SvgUtils.isSvgBytes(unclosedDoctypePi), isFalse);

      final namespaced = utf8.encode(
        '<!-- ns --><svg:svg xmlns:svg="http://www.w3.org/2000/svg"/>',
      );
      expect(SvgUtils.isSvgContentBytes(namespaced), isTrue);
      expect(SvgUtils.isSvgBytes(namespaced), isTrue);
    });

    test('does not misclassify HTML containing inline svg as SVG document', () {
      final html = utf8.encode(
        '<!DOCTYPE html><html><body><svg width="10" height="10"></svg></body></html>',
      );
      expect(SvgUtils.isSvgBytes(html), isFalse);
    });

    test('isSvgMime and markSvgMimeResponse honor SVG MIME without overriding raster magic or content sniff', () {
      expect(SvgUtils.isSvgMime('image/svg+xml; charset=utf-8'), isTrue);
      expect(SvgUtils.isSvgMime('IMAGE/SVG+XML'), isTrue);
      expect(SvgUtils.isSvgMime('image/png'), isFalse);

      final textErr = Uint8List.fromList(utf8.encode('<html>502</html>'));
      expect(SvgUtils.isSvgBytes(textErr), isFalse);
      expect(SvgUtils.isSvgContentBytes(textErr), isFalse);
      SvgUtils.markSvgMimeResponse(textErr);
      expect(SvgUtils.isSvgBytes(textErr), isTrue);
      // 显示层内容嗅探严格以真实正文为准，不把标记过的 MIME 错页判为 SVG。
      expect(SvgUtils.isSvgContentBytes(textErr), isFalse);

      final png = Uint8List.fromList([
        0x89,
        0x50,
        0x4E,
        0x47,
        0x0D,
        0x0A,
        0x1A,
        0x0A,
      ]);
      SvgUtils.markSvgMimeResponse(png);
      expect(SvgUtils.isSvgBytes(png), isFalse);
    });
  });

  group('SvgUtils.decodeSvgBytes', () {
    test('removes UTF-8 BOM before parsing', () {
      final bytes = <int>[
        0xEF,
        0xBB,
        0xBF,
        ...utf8.encode('<svg viewBox="0 0 1 1"></svg>'),
      ];

      expect(SvgUtils.decodeSvgBytes(bytes), startsWith('<svg'));
    });
  });

  group('SvgUtils.normalizeForAnimation', () {
    test('removes empty self-closing and paired filters without swallowing foreground nodes', () {
      const input =
          '<svg xmlns="http://www.w3.org/2000/svg" width="100" height="40">'
          '<defs>'
          '<filter id="selfClosed" data-path="a/b"/>'
          '<rect id="fgBetween" width="20" height="20" fill="#ff0000"/>'
          '<Filter id="emptyPair">  </FILTER >'
          '<filter id="keepBlur"><feGaussianBlur stdDeviation="2"/></filter>'
          '</defs>'
          '</svg>';

      final normalized = SvgUtils.normalizeForAnimation(input);
      expect(normalized, isNot(contains('selfClosed')));
      expect(normalized, isNot(contains('emptyPair')));
      expect(normalized, contains('<rect id="fgBetween" width="20" height="20" fill="#ff0000"/>'));
      expect(normalized, contains('<filter id="keepBlur"><feGaussianBlur stdDeviation="2"/></filter>'));
    });

    test('ignores filter tags inside XML comments and CDATA, and strips comment-only empty filters', () {
      const commentedTags =
          '<svg><!-- <filter> --><rect width="40" height="20"/><!-- </filter> --></svg>';
      expect(SvgUtils.normalizeForAnimation(commentedTags), commentedTags);

      const cdataTags =
          '<svg><![CDATA[<filter>]]><rect width="40" height="20"/><![CDATA[</filter>]]></svg>';
      expect(SvgUtils.normalizeForAnimation(cdataTags), cdataTags);

      const commentOnlyFilter =
          '<svg><filter id="commentOnly"><!-- <feGaussianBlur/> --></filter><rect id="ok" width="10" height="10"/></svg>';
      final normalized = SvgUtils.normalizeForAnimation(commentOnlyFilter);
      expect(normalized, isNot(contains('commentOnly')));
      expect(normalized, contains('<rect id="ok" width="10" height="10"/>'));
    });
  });

  group('SvgUtils.sanitize', () {
    test('strips real filters while preserving foreground between commented or CDATA filter tags', () {
      const commentedTags =
          '<svg xmlns="http://www.w3.org/2000/svg"><!-- <filter> --><rect width="40" height="20"/><!-- </filter> --></svg>';
      expect(
        SvgUtils.sanitize(commentedTags),
        contains('<rect width="40" height="20"/>'),
      );

      const cdataTags =
          '<svg xmlns="http://www.w3.org/2000/svg"><![CDATA[<filter>]]><rect width="40" height="20"/><![CDATA[</filter>]]></svg>';
      expect(
        SvgUtils.sanitize(cdataTags),
        contains('<rect width="40" height="20"/>'),
      );

      const realFilter =
          '<svg xmlns="http://www.w3.org/2000/svg">'
          '<defs><filter id="blur"><feGaussianBlur stdDeviation="2"/></filter></defs>'
          '<style>.a{filter:url(#blur);backdrop-filter:blur(2px);fill:red;} /* filter: none; */</style>'
          '<rect id="fg" filter="url(#blur)" style="filter: drop-shadow(0 2px 2px rgba(0,0,0,0.5)); fill: blue;" width="40" height="20"/>'
          '</svg>';
      final sanitized = SvgUtils.sanitize(realFilter);
      expect(sanitized, isNot(contains('<filter')));
      expect(sanitized, isNot(contains('feGaussianBlur')));
      expect(sanitized, isNot(contains('url(#blur)')));
      expect(sanitized, isNot(contains('drop-shadow')));
      expect(sanitized, contains('backdrop-filter:blur(2px)'));
      expect(sanitized, contains('fill:red;'));
      expect(sanitized, contains('fill: blue;'));
      expect(sanitized, contains('/* filter: none; */'));
      expect(sanitized, contains('id="fg"'));

      // 注释或 CDATA 内出现 CSS filter: 与后续 ; 时，绝不能跨注释/CDATA 删除中间可见前景节点。
      const commentedCssFilter =
          '<svg><!-- filter: none --><rect id="foreground"/><!-- ; --></svg>';
      expect(
        SvgUtils.sanitize(commentedCssFilter),
        contains('<rect id="foreground"/>'),
      );

      const cdataCssFilter =
          '<svg><![CDATA[filter: none]]><rect id="foreground"/><![CDATA[;]]></svg>';
      expect(
        SvgUtils.sanitize(cdataCssFilter),
        contains('<rect id="foreground"/>'),
      );
    });

    test('handles XML comments, PI and selector context inside <style> and remains valid XML', () {
      const styleWithComment =
          '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">'
          '<style><!-- old rule { filter: none --> .a{fill:red;filter:url(#x);}</style>'
          '<rect id="fg" class="a" width="20" height="10"/>'
          '</svg>';

      final sanitized = SvgUtils.sanitize(styleWithComment);
      expect(sanitized, contains('.a{fill:red;}'));
      expect(sanitized, isNot(contains('url(#x)')));
      expect(sanitized, contains('<rect id="fg" class="a" width="20" height="10"/>'));
      // 确认清理结果依然是完整合法 XML，可被下游 jovial_svg 正常解析。
      expect(() => ScalableImage.fromSvgString(sanitized), returnsNormally);

      // 声明块中间穿插 XML 注释或处理指令不重置 CSS 词法状态，紧随其后的 filter 声明仍被精准剥离。
      const midCommentDecl =
          '<svg xmlns="http://www.w3.org/2000/svg"><style>.a{fill:red;<!--note-->filter:url(#x);}</style><rect class="a" width="10" height="10"/></svg>';
      final cleanedMidComment = SvgUtils.sanitize(midCommentDecl);
      expect(cleanedMidComment, contains('.a{fill:red;}'));
      expect(cleanedMidComment, isNot(contains('url(#x)')));
      expect(
        () => ScalableImage.fromSvgString(cleanedMidComment),
        returnsNormally,
      );

      const midPiDecl =
          '<svg xmlns="http://www.w3.org/2000/svg"><style>.a{fill:red;<?pi x?>filter:url(#x);}</style><rect class="a" width="10" height="10"/></svg>';
      final cleanedMidPi = SvgUtils.sanitize(midPiDecl);
      expect(cleanedMidPi, contains('.a{fill:red;}'));
      expect(cleanedMidPi, isNot(contains('url(#x)')));
      expect(() => ScalableImage.fromSvgString(cleanedMidPi), returnsNormally);

      // 分组 @media 规则内以 `.filter:hover` 开头的选择器不得被误判为 filter: 声明而破坏规则。
      const mediaFilterSelector =
          '<svg xmlns="http://www.w3.org/2000/svg"><style>@media all {.filter:hover {fill:red;stroke:blue;}}</style><rect class="filter" width="10" height="10"/></svg>';
      final cleanedMediaSelector = SvgUtils.sanitize(mediaFilterSelector);
      expect(
        cleanedMediaSelector,
        contains('@media all {.filter:hover {fill:red;stroke:blue;}}'),
      );
      expect(
        () => ScalableImage.fromSvgString(cleanedMediaSelector),
        returnsNormally,
      );

      // 分组 @media 规则内层普通选择器块里的真实 filter: 声明仍被精准剥离。
      const mediaInnerFilterDecl =
          '<svg xmlns="http://www.w3.org/2000/svg"><style>@media all {.a {fill:red;filter:url(#x);stroke:blue;}}</style><rect class="a" width="10" height="10"/></svg>';
      final cleanedMediaDecl = SvgUtils.sanitize(mediaInnerFilterDecl);
      expect(cleanedMediaDecl, contains('@media all {.a {fill:red;stroke:blue;}}'));
      expect(cleanedMediaDecl, isNot(contains('url(#x)')));
      expect(
        () => ScalableImage.fromSvgString(cleanedMediaDecl),
        returnsNormally,
      );
    });

    test('strips CSS filter across CDATA boundaries while keeping output valid XML', () {
      const cases = <({String name, String style, String mustKeep, String mustDrop})>[
        (
          name: '声明内闭合 CDATA（.a{<![CDATA[filter:none]]>;fill:red}）',
          style: '.a{<![CDATA[filter:none]]>;fill:red}',
          mustKeep: 'fill:red',
          mustDrop: 'filter:none',
        ),
        (
          name: '声明内开启 CDATA、声明外闭合',
          style: '.a{filter:<![CDATA[url(#x);fill:red]]>}',
          mustKeep: 'fill:red',
          mustDrop: 'url(#x)',
        ),
        (
          name: 'filter 关键字与冒号之间闭合 CDATA',
          style: '.a{<![CDATA[filter]]>:none;fill:red}',
          mustKeep: 'fill:red',
          mustDrop: 'none',
        ),
        (
          name: '声明引号内部闭合 CDATA',
          style: '.a{<![CDATA[filter:url("x]]>y");fill:red}',
          mustKeep: 'fill:red',
          mustDrop: 'url(',
        ),
        (
          name: 'CDATA 内含字面量 <!-- 不误吞后续 filter',
          style: '.a{<![CDATA[<!--]]>;filter:url(#x);fill:red}',
          mustKeep: 'fill:red',
          mustDrop: 'url(#x)',
        ),
        (
          name: 'CDATA 跨过 CSS 注释结束符（*<![CDATA[/）后保留后续 fill:red',
          style: '.a{filter:none/*x*<![CDATA[/;fill:red}]]>',
          mustKeep: 'fill:red',
          mustDrop: 'filter:none',
        ),
        (
          name: 'CDATA 跨过 CSS 注释起始符（/<![CDATA[*）后保留后续 fill:red',
          style: '.a{filter:none/<![CDATA[*x*/;fill:red}]]>',
          mustKeep: 'fill:red',
          mustDrop: 'filter:none',
        ),
        (
          name: '主循环 CSS 注释跨过 CDATA 结束符后继续剥离后续 filter',
          style: '.a{fill:red/*a*<![CDATA[/;filter:url(#x);stroke:blue}]]>',
          mustKeep: 'stroke:blue',
          mustDrop: 'url(#x)',
        ),
      ];

      for (final c in cases) {
        final raw =
            '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">'
            '<style>${c.style}</style>'
            '<rect class="a" width="20" height="10"/>'
            '</svg>';
        // 先验证原输入本身是合法 XML。
        expect(
          () => ScalableImage.fromSvgString(raw),
          returnsNormally,
          reason: '原输入必须是合法 XML: ${c.name}',
        );
        final sanitized = SvgUtils.sanitize(raw);
        expect(sanitized, contains(c.mustKeep), reason: c.name);
        expect(sanitized, isNot(contains(c.mustDrop)), reason: c.name);
        // 清理后必须依然是完整合法 XML（绝不能吞掉 `]]>` 或 `<![CDATA[` 导致解析失败）。
        expect(
          () => ScalableImage.fromSvgString(sanitized),
          returnsNormally,
          reason: '清理后必须是合法 XML: ${c.name}, output=$sanitized',
        );
      }
    });

    testWidgets(
      'preserves rendered .a{fill:red} style semantics and strips split filter when CDATA/comments cross tokens',
      (tester) async {
        // 按 XML 规范提取 `<style>` 元素的文本节点（展开 CDATA、跳过 XML 注释与处理指令），
        // 确保测试不是只在源码子串上做弱断言，而是严格校验 XML 解析后的真实 CSS 文本。
        String extractStyleText(String svg) {
          final start = svg.indexOf('<style>');
          final end = svg.lastIndexOf('</style>');
          expect(start, greaterThanOrEqualTo(0));
          expect(end, greaterThan(start));
          final body = svg.substring(start + 7, end);
          final out = StringBuffer();
          var i = 0;
          var inCdata = false;
          while (i < body.length) {
            if (inCdata) {
              if (body.startsWith(']]>', i)) {
                inCdata = false;
                i += 3;
                continue;
              }
              out.writeCharCode(body.codeUnitAt(i));
              i++;
              continue;
            }
            if (body.startsWith('<![CDATA[', i)) {
              inCdata = true;
              i += 9;
              continue;
            }
            if (body.startsWith('<!--', i)) {
              final close = body.indexOf('-->', i + 4);
              expect(close, isNot(-1), reason: 'XML 注释必须完整闭合');
              i = close + 3;
              continue;
            }
            if (body.startsWith('<?', i)) {
              final close = body.indexOf('?>', i + 2);
              expect(close, isNot(-1), reason: 'XML 处理指令必须完整闭合');
              i = close + 2;
              continue;
            }
            out.writeCharCode(body.codeUnitAt(i));
            i++;
          }
          expect(inCdata, isFalse, reason: 'CDATA 必须严格闭合配对');
          return out.toString();
        }

        const cases = <({String name, String style})>[
          (
            name: 'CDATA 跨过 CSS 注释结束符 *<![CDATA[/',
            style: '.a{filter:none/*x*<![CDATA[/;fill:red}]]>',
          ),
          (
            name: 'CDATA 跨过 CSS 注释起始符 /<![CDATA[*',
            style: '.a{filter:none/<![CDATA[*x*/;fill:red}]]>',
          ),
          (
            name: 'filter 关键字被 CDATA 切分后仍正确剥离并保留 fill:red',
            style: '.a{fil<![CDATA[ter:none;fill:red}]]>',
          ),
          (
            name: 'filter 关键字被 XML 注释切分后仍正确剥离并保留 fill:red',
            style: '.a{f<!--split-->ilter:url(#hide);fill:red}',
          ),
        ];

        for (final c in cases) {
          final raw =
              '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 20 20">'
              '<style>${c.style}</style>'
              '<rect class="a" width="20" height="20"/>'
              '</svg>';
          // 确认原始 XML 解析出的样式文本确实包含 filter。
          expect(extractStyleText(raw), contains('filter'), reason: c.name);
          final sanitized = SvgUtils.sanitize(raw);
          // 严格校验清理后 XML 解析出的真实 `<style>` 文本仅剩 `.a{fill:red}`。
          expect(
            extractStyleText(sanitized),
            '.a{fill:red}',
            reason: '${c.name} 清理后 XML <style> 文本必须严格为 .a{fill:red}，output=$sanitized',
          );
          final si = ScalableImage.fromSvgString(sanitized);
          final rgb = await tester.runAsync(() async {
            final recorder = ui.PictureRecorder();
            final canvas = ui.Canvas(recorder);
            si.paint(canvas);
            final picture = recorder.endRecording();
            final image = await picture.toImage(20, 20);
            final data = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            picture.dispose();
            image.dispose();
            final bytes = data!.buffer.asUint8List();
            final idx = (10 * 20 + 10) * 4;
            return (r: bytes[idx], g: bytes[idx + 1], b: bytes[idx + 2]);
          });
          expect(
            rgb!.r,
            greaterThan(200),
            reason: '${c.name} 清理后必须保留 .a{fill:red} 渲染语义，output=$sanitized',
          );
          expect(rgb.g, lessThan(30), reason: c.name);
          expect(rgb.b, lessThan(30), reason: c.name);
        }
      },
    );

    testWidgets(
      'normalizeForAnimation strips CSS comments across CDATA boundaries while preserving compound selector & token separation',
      (tester) async {
        // 按 XML 规则提取 `<style>` 真实文本内容，核验删除注释后不破坏复合选择器且不粘连词元。
        String extractStyleText(String svg) {
          final start = svg.indexOf('<style>');
          final end = svg.lastIndexOf('</style>');
          expect(start, greaterThanOrEqualTo(0));
          expect(end, greaterThan(start));
          final body = svg.substring(start + 7, end);
          final out = StringBuffer();
          var i = 0;
          var inCdata = false;
          while (i < body.length) {
            if (inCdata) {
              if (body.startsWith(']]>', i)) {
                inCdata = false;
                i += 3;
                continue;
              }
              out.writeCharCode(body.codeUnitAt(i));
              i++;
              continue;
            }
            if (body.startsWith('<![CDATA[', i)) {
              inCdata = true;
              i += 9;
              continue;
            }
            if (body.startsWith('<!--', i)) {
              final close = body.indexOf('-->', i + 4);
              expect(close, isNot(-1));
              i = close + 3;
              continue;
            }
            if (body.startsWith('<?', i)) {
              final close = body.indexOf('?>', i + 2);
              expect(close, isNot(-1));
              i = close + 2;
              continue;
            }
            out.writeCharCode(body.codeUnitAt(i));
            i++;
          }
          expect(inCdata, isFalse);
          return out.toString();
        }

        // 1. 复合选择器中间夹带跨 CDATA 的 CSS 注释（.a/<![CDATA[*x*/]]>.b{fill:red}）：
        // 清理后必须保持 `.a.b{fill:red}`（绝不能误插空格变成后代选择器 `.a .b`），
        // 且经 AnimatedSvgDocumentCache.load 渲染 `<rect class="a b"/>` 中心像素必须为纯红！
        const compoundSelectorRaw =
            '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20" viewBox="0 0 40 20">'
            '<style>.a/<![CDATA[*x*/]]>.b{fill:red}</style>'
            '<rect class="a b" width="40" height="20">'
            '<animate attributeName="opacity" values="1;0.9;1" dur="2s" repeatCount="indefinite"/>'
            '</rect></svg>';
        final compoundNormalized = SvgUtils.normalizeForAnimation(
          compoundSelectorRaw,
        );
        expect(
          extractStyleText(compoundNormalized),
          '.a.b{fill:red}',
          reason: '删除复合选择器中间的 CSS 注释不得误插空格将其篡改为后代选择器',
        );
        final compoundRgb = await tester.runAsync(() async {
          final (doc, anims) = await AnimatedSvgDocumentCache.load(
            compoundSelectorRaw,
          );
          try {
            expect(anims, isNotEmpty);
            final recorder = ui.PictureRecorder();
            final canvas = ui.Canvas(recorder);
            AnimatedSvgPainter(
              document: doc,
              hasAnimations: true,
              animationTime: 0.0,
              clipToViewBox: true,
            ).paint(canvas, const ui.Size(40, 20));
            final picture = recorder.endRecording();
            final image = await picture.toImage(40, 20);
            final data = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            picture.dispose();
            image.dispose();
            final bytes = data!.buffer.asUint8List();
            final idx = (10 * 40 + 20) * 4;
            return (r: bytes[idx], g: bytes[idx + 1], b: bytes[idx + 2]);
          } finally {
            doc.dispose();
          }
        });
        expect(
          compoundRgb!.r,
          greaterThan(200),
          reason: '复合选择器 .a.b 必须命中 <rect class="a b"/> 渲染出纯红色',
        );
        expect(compoundRgb.g, lessThan(30));
        expect(compoundRgb.b, lessThan(30));

        // 2. 其他跨 CDATA 注释样例与词元粘连保护（1px/*c*/solid/*1*//*2*/red -> 1px solid red）
        const cases = <({String name, String style, String expectedStyleText})>[
          (
            name: 'CSS 注释跨 CDATA 结束符（<![CDATA[fill:red/*x]]>*/）',
            style: '.a{<![CDATA[fill:red/*x]]>*/}',
            expectedStyleText: '.a{fill:red}',
          ),
          (
            name: 'CSS 注释结束符跨 CDATA（*<![CDATA[/）',
            style: '.a{fill:red/*x*<![CDATA[/;opacity:1}]]>',
            expectedStyleText: '.a{fill:red;opacity:1}',
          ),
          (
            name: '词元相邻的 CSS 注释删除后补空格防止粘连',
            style: '.a{border:1px/*c*/solid/*1*//*2*/red}',
            expectedStyleText: '.a{border:1px solid red}',
          ),
        ];

        for (final c in cases) {
          final raw =
              '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20" viewBox="0 0 40 20">'
              '<style>${c.style}</style>'
              '<rect class="a" width="40" height="20">'
              '<animate attributeName="opacity" values="1;0.5;1" dur="2s" repeatCount="indefinite"/>'
              '</rect></svg>';
          final normalized = SvgUtils.normalizeForAnimation(raw);
          expect(
            extractStyleText(normalized),
            c.expectedStyleText,
            reason: '${c.name} output=$normalized',
          );
          expect(
            () => ScalableImage.fromSvgString(normalized),
            returnsNormally,
            reason: '${c.name} 预处理后必须是合法 XML，output=$normalized',
          );
          final loadedOk = await tester.runAsync(() async {
            final (doc, anims) = await AnimatedSvgDocumentCache.load(raw);
            try {
              return anims.isNotEmpty;
            } finally {
              doc.dispose();
            }
          });
          expect(loadedOk, isTrue, reason: '${c.name} 动画文档入口必须成功解析');
        }

        // 3. 大量连续 CSS 注释必须保持严格 O(n) 线性扫描，绝不退化为 O(n^2) 阻塞动画解析队列。
        final manyComments = '/**/' * 20000;
        final stressSvg =
            '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">'
            '<style>.a$manyComments.b{border:1px${manyComments}solid;fill:red}</style>'
            '<rect class="a b" width="40" height="20"/>'
            '</svg>';
        final sw = Stopwatch()..start();
        final stressNormalized = SvgUtils.normalizeForAnimation(stressSvg);
        sw.stop();
        expect(
          extractStyleText(stressNormalized),
          '.a.b{border:1px solid;fill:red}',
        );
        expect(
          sw.elapsedMilliseconds,
          lessThan(1000),
          reason: '20000 段连续注释必须 O(n) 线性完成，实测耗时=${sw.elapsedMilliseconds}ms',
        );

        // 4. XML 实体引号（&quot; / &apos; / &#34; / &#x22;）包裹 `/*` 时绝不能被误判为注释起点截断后续规则；
        //    同时包含真实注释时应只删真实注释、保留引号内 `/*` 及后续 `.x{fill:red}`，并经真实动画管线渲染出纯红！
        const entityQuoteCases = <({String name, String style, bool expectCommentRemoved})>[
          (
            name: 'XML &quot; 实体引号内的 /* 不截断后续 .x{fill:red}',
            style: 'text{font-family:&quot;A/*B&quot;}.x{fill:red}',
            expectCommentRemoved: false,
          ),
          (
            name: 'XML &quot; 实体引号内 /* 与真实注释并存时仅删真实注释',
            style: 'text{font-family:&quot;A/*B&quot;}/*real*/.x{fill:red}',
            expectCommentRemoved: true,
          ),
          (
            name: '十进制 &#34; 实体引号内 /* 与真实注释并存',
            style: 'text{font-family:&#34;A/*B&#34;}/*real*/.x{fill:red}',
            expectCommentRemoved: true,
          ),
          (
            name: '十六进制 &#x22; 实体引号内 /* 与实体伪装真实注释 &#47;&#42;...&#42;&#47;',
            style:
                'text{font-family:&#x22;A/*B&#x22;}&#47;&#42;real&#42;&#47;.x{fill:red}',
            expectCommentRemoved: true,
          ),
        ];

        for (final c in entityQuoteCases) {
          final raw =
              '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20" viewBox="0 0 40 20">'
              '<style>${c.style}</style>'
              '<rect class="x" width="40" height="20">'
              '<animate attributeName="opacity" values="1;0.9;1" dur="2s" repeatCount="indefinite"/>'
              '</rect></svg>';
          final normalized = SvgUtils.normalizeForAnimation(raw);
          expect(
            normalized,
            contains('.x{fill:red}'),
            reason: '${c.name} 不得截断 .x{fill:red}，output=$normalized',
          );
          if (c.expectCommentRemoved) {
            expect(
              normalized,
              isNot(contains('real')),
              reason: '${c.name} 真实注释必须被剥离，output=$normalized',
            );
          }
          expect(
            () => ScalableImage.fromSvgString(normalized),
            returnsNormally,
            reason: '${c.name} 预处理后必须是合法 XML，output=$normalized',
          );
          final rgb = await tester.runAsync(() async {
            final (doc, anims) = await AnimatedSvgDocumentCache.load(raw);
            try {
              expect(anims, isNotEmpty);
              final recorder = ui.PictureRecorder();
              final canvas = ui.Canvas(recorder);
              AnimatedSvgPainter(
                document: doc,
                hasAnimations: true,
                animationTime: 0.0,
                clipToViewBox: true,
              ).paint(canvas, const ui.Size(40, 20));
              final picture = recorder.endRecording();
              final image = await picture.toImage(40, 20);
              final data = await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              picture.dispose();
              image.dispose();
              final bytes = data!.buffer.asUint8List();
              final idx = (10 * 40 + 20) * 4;
              return (r: bytes[idx], g: bytes[idx + 1], b: bytes[idx + 2]);
            } finally {
              doc.dispose();
            }
          });
          expect(
            rgb!.r,
            greaterThan(200),
            reason: '${c.name} 必须完整保留 .x{fill:red} 并渲染纯红',
          );
          expect(rgb.g, lessThan(30), reason: c.name);
          expect(rgb.b, lessThan(30), reason: c.name);
        }

        // 5. CDATA 内字面 `&quot;` 不是 XML 引号（XML 规范铁律），后续真实 `/*real*/` 仍被精准剥离且输出合法 XML。
        const cdataLiteralEntitySvg =
            '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">'
            '<style>.a{font-family:<![CDATA[&quot;]]>/*real*/;fill:red}</style>'
            '<rect class="a" width="40" height="20"/>'
            '</svg>';
        final cdataLiteralNorm = SvgUtils.normalizeForAnimation(
          cdataLiteralEntitySvg,
        );
        expect(cdataLiteralNorm, isNot(contains('real')));
        expect(cdataLiteralNorm, contains('&amp;quot;'));
        expect(cdataLiteralNorm, contains('fill:red'));
        expect(
          () => ScalableImage.fromSvgString(cdataLiteralNorm),
          returnsNormally,
        );

        // 6. sanitize 同样经由 XML 解码后再剥离 CSS filter，免疫实体编码伪装与属性实体引号。
        const entityFilterSvg =
            '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">'
            '<style>.a{&#x66;ilter:url(#hide);fill:red}</style>'
            '<rect class="a" style="font-family:&quot;a;filter:x&quot;;&#x66;ilter:url(#b);fill:blue" width="20" height="10"/>'
            '</svg>';
        final entityFilterSanitized = SvgUtils.sanitize(entityFilterSvg);
        expect(entityFilterSanitized, isNot(contains('url(#hide)')));
        expect(entityFilterSanitized, isNot(contains('url(#b)')));
        expect(entityFilterSanitized, contains('.a{fill:red}'));
        expect(
          entityFilterSanitized,
          contains('style="font-family:&quot;a;filter:x&quot;;fill:blue"'),
        );
        expect(
          () => ScalableImage.fromSvgString(entityFilterSanitized),
          returnsNormally,
        );

        // 7. 未加引号 url(...) 含 `/*` 及合法 CSS 转义拼写（u\72l(...) / \75\72\6c(...) / \66 ilter）：
        //    sanitize 剥离 filter 时与 normalizeForAnimation 剥离注释时均绝不能把 URL 内的 `/*` 误判为注释起点截断后续规则！
        const sanitizeUnquotedUrlCases = <({String name, String style, String mustKeep, String mustDrop})>[
          (
            name: 'sanitize: filter:url(filters/*v.svg#blur) 保留 fill:red 与 .b{stroke:blue}',
            style: '.a{filter:url(filters/*v.svg#blur);fill:red}.b{stroke:blue}',
            mustKeep: '.a{fill:red}.b{stroke:blue}',
            mustDrop: 'filters/*v.svg#blur',
          ),
          (
            name: 'sanitize: filter:u\\72l(filters/*v.svg#blur) 转义拼写同样不截断后续样式',
            style: '.a{filter:u\\72l(filters/*v.svg#blur);fill:red}.b{stroke:blue}',
            mustKeep: '.a{fill:red}.b{stroke:blue}',
            mustDrop: 'filters/*v.svg#blur',
          ),
          (
            name: 'sanitize: 注释紧接未加引号 URL（none/*c*/url(...)）不误判为标识符延续',
            style: '.a{filter:none/*c*/url(filters/*v.svg#blur);fill:red}.b{stroke:blue}',
            mustKeep: '.a{fill:red}.b{stroke:blue}',
            mustDrop: 'filters/*v.svg#blur',
          ),
          (
            name: 'sanitize: 主循环未加引号 URL 内的 /* 不吞噬后续 filter 声明',
            style: '.a{background:url(paints/*v.svg#p);filter:url(#blur);fill:red}',
            mustKeep: 'background:url(paints/*v.svg#p);fill:red',
            mustDrop: 'url(#blur)',
          ),
          (
            name: 'sanitize: CSS 反斜杠转义属性名 \\66 ilter 仍被精准剥离',
            style: '.a{\\66 ilter:url(#hide);fill:red}',
            mustKeep: '.a{fill:red}',
            mustDrop: 'url(#hide)',
          ),
        ];

        for (final c in sanitizeUnquotedUrlCases) {
          final raw =
              '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20" viewBox="0 0 20 20">'
              '<style>${c.style}</style>'
              '<rect class="a" width="20" height="20"/>'
              '</svg>';
          final cleaned = SvgUtils.sanitize(raw);
          expect(cleaned, contains(c.mustKeep), reason: '${c.name} output=$cleaned');
          expect(cleaned, isNot(contains(c.mustDrop)), reason: '${c.name} output=$cleaned');
          expect(() => ScalableImage.fromSvgString(cleaned), returnsNormally, reason: c.name);
        }

        const animEscapedUrlCases = <({String name, String style, bool expectCommentRemoved})>[
          (
            name: 'normalizeForAnimation: u\\72l(paints/*v.svg#p) 不截断后续 fill:red',
            style: '.a{background:u\\72l(paints/*v.svg#p);fill:red}',
            expectCommentRemoved: false,
          ),
          (
            name: 'normalizeForAnimation: u\\72l(paints/*v.svg#p)/*real*/ 保留 URL 仅删真实注释',
            style: '.a{background:u\\72l(paints/*v.svg#p)/*real*/;fill:red}',
            expectCommentRemoved: true,
          ),
          (
            name: 'normalizeForAnimation: 全十六进制转义 \\75\\72\\6c(paints/*v.svg#p)/*real*/',
            style: '.a{background:\\75\\72\\6c(paints/*v.svg#p)/*real*/;fill:red}',
            expectCommentRemoved: true,
          ),
          (
            name: 'normalizeForAnimation: 注释后紧接转义 URL（none/*c*/u\\72l(...)）补空格并保留 fill:red',
            style: '.a{background:none/*c*/u\\72l(paints/*v.svg#p)/*real*/;fill:red}',
            expectCommentRemoved: true,
          ),
        ];

        for (final c in animEscapedUrlCases) {
          final raw =
              '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20" viewBox="0 0 40 20">'
              '<style>${c.style}</style>'
              '<rect class="a" width="40" height="20">'
              '<animate attributeName="opacity" values="1;0.9;1" dur="2s" repeatCount="indefinite"/>'
              '</rect></svg>';
          final normalized = SvgUtils.normalizeForAnimation(raw);
          expect(
            normalized,
            contains('fill:red'),
            reason: '${c.name} 不得截断 fill:red，output=$normalized',
          );
          if (c.expectCommentRemoved) {
            expect(
              normalized,
              isNot(contains('real')),
              reason: '${c.name} 真实注释必须被剥离，output=$normalized',
            );
          }
          expect(() => ScalableImage.fromSvgString(normalized), returnsNormally, reason: c.name);
          final rgb = await tester.runAsync(() async {
            final (doc, anims) = await AnimatedSvgDocumentCache.load(raw);
            try {
              expect(anims, isNotEmpty);
              final recorder = ui.PictureRecorder();
              final canvas = ui.Canvas(recorder);
              AnimatedSvgPainter(
                document: doc,
                hasAnimations: true,
                animationTime: 0.0,
                clipToViewBox: true,
              ).paint(canvas, const ui.Size(40, 20));
              final picture = recorder.endRecording();
              final image = await picture.toImage(40, 20);
              final data = await image.toByteData(
                format: ui.ImageByteFormat.rawRgba,
              );
              picture.dispose();
              image.dispose();
              final bytes = data!.buffer.asUint8List();
              final idx = (10 * 40 + 20) * 4;
              return (r: bytes[idx], g: bytes[idx + 1], b: bytes[idx + 2]);
            } finally {
              doc.dispose();
            }
          });
          expect(rgb!.r, greaterThan(200), reason: '${c.name} 必须渲染纯红');
          expect(rgb.g, lessThan(30), reason: c.name);
          expect(rgb.b, lessThan(30), reason: c.name);
        }

        // 8. 连续 20,000 个反斜杠转义串仍须保持严格 O(n) 线性扫描（不因标识符探测退化为 O(n^2)）。
        final manyEscapes = r'\a' * 20000;
        final escapeStressSvg =
            '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20">'
            '<style>.$manyEscapes{/*c*/fill:red}</style>'
            '<rect width="40" height="20"/>'
            '</svg>';
        final escSw = Stopwatch()..start();
        final escNorm = SvgUtils.normalizeForAnimation(escapeStressSvg);
        final escSan = SvgUtils.sanitize(escapeStressSvg);
        escSw.stop();
        expect(escNorm, contains('{fill:red}'));
        expect(escSan, contains('fill:red'));
        expect(
          escSw.elapsedMilliseconds,
          lessThan(1000),
          reason: '20000 段连续 CSS 转义必须 O(n) 线性完成，实测耗时=${escSw.elapsedMilliseconds}ms',
        );

        // 9. W3C CSS Syntax Level 3 §4.3.7：带引号字符串内 1–6 位十六进制转义后的实际换行
        //    （`\41\n` / `\41\r\n` / `\41\f`）属于该转义的终止空白，绝不能误判为坏字符串结尾截断后文。
        const hexEscNewlineSanitizeCases = <({String name, String style})>[
          (
            name: 'sanitize: 引号字符串内 \\41 + LF 换行不截断 fill:red 与 .b{stroke:blue}',
            style: '.a{filter:url("A\\41\nB");fill:red}.b{stroke:blue}',
          ),
          (
            name: 'sanitize: 引号字符串内 \\41 + CRLF 换行不截断后续规则',
            style: '.a{filter:url("A\\41\r\nB");fill:red}.b{stroke:blue}',
          ),
          (
            name: 'sanitize: 引号字符串内 \\41 + FF 换页符不截断后续规则',
            style: '.a{filter:url("A\\41\fB");fill:red}.b{stroke:blue}',
          ),
        ];
        for (final c in hexEscNewlineSanitizeCases) {
          final raw =
              '<svg xmlns="http://www.w3.org/2000/svg" width="20" height="20">'
              '<style>${c.style}</style>'
              '<rect class="a" width="20" height="20"/>'
              '</svg>';
          final cleaned = SvgUtils.sanitize(raw);
          expect(
            cleaned,
            contains('.a{fill:red}.b{stroke:blue}'),
            reason: '${c.name} output=$cleaned',
          );
          expect(cleaned, isNot(contains('filter:url')), reason: c.name);
        }

        const hexEscNewlineAnimRaw =
            '<svg xmlns="http://www.w3.org/2000/svg" width="40" height="20" viewBox="0 0 40 20">'
            '<style>.a{font-family:"A\\41\n/*B";fill:red}/*real*/.b{stroke:blue}</style>'
            '<rect class="a" width="40" height="20">'
            '<animate attributeName="opacity" values="1;0.9;1" dur="2s" repeatCount="indefinite"/>'
            '</rect></svg>';
        final hexEscNewlineAnimNorm = SvgUtils.normalizeForAnimation(
          hexEscNewlineAnimRaw,
        );
        expect(hexEscNewlineAnimNorm, contains('fill:red}'));
        expect(hexEscNewlineAnimNorm, contains('.b{stroke:blue}'));
        expect(hexEscNewlineAnimNorm, isNot(contains('real')));
        expect(
          () => ScalableImage.fromSvgString(hexEscNewlineAnimNorm),
          returnsNormally,
        );
        final hexEscRgb = await tester.runAsync(() async {
          final (doc, anims) = await AnimatedSvgDocumentCache.load(
            hexEscNewlineAnimRaw,
          );
          try {
            expect(anims, isNotEmpty);
            final recorder = ui.PictureRecorder();
            final canvas = ui.Canvas(recorder);
            AnimatedSvgPainter(
              document: doc,
              hasAnimations: true,
              animationTime: 0.0,
              clipToViewBox: true,
            ).paint(canvas, const ui.Size(40, 20));
            final picture = recorder.endRecording();
            final image = await picture.toImage(40, 20);
            final data = await image.toByteData(
              format: ui.ImageByteFormat.rawRgba,
            );
            picture.dispose();
            image.dispose();
            final bytes = data!.buffer.asUint8List();
            final idx = (10 * 40 + 20) * 4;
            return (r: bytes[idx], g: bytes[idx + 1], b: bytes[idx + 2]);
          } finally {
            doc.dispose();
          }
        });
        expect(hexEscRgb!.r, greaterThan(200));
        expect(hexEscRgb.g, lessThan(30));
        expect(hexEscRgb.b, lessThan(30));
      },
    );

    test('terminates immediately on malformed start tags with stray slash or equals near filter', () {
      for (final malformed in const [
        '<svg><rect / filter="url(#a)" width="10"/></svg>',
        '<svg><rect = filter="url(#a)"/></svg>',
        '<svg><rect a=/ filter="url(#a)"/></svg>',
      ]) {
        expect(SvgUtils.sanitize(malformed), isNotEmpty);
      }
    });
  });
}
