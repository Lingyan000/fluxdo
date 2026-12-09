import 'dart:typed_data';
import 'dart:ui' show Brightness;

import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/highlight/highlight_native_bindings.dart';
import 'package:fluxdo/services/highlighter_service.dart';
import 'package:fluxdo/theme/app_colors.dart';

void main() {
  group('HighlightNativeBindings & HighlighterService', () {
    test('原生 Rust 高亮核心可加载并保持 UTF-16 字符偏移严格对齐', () async {
      final bindings = HighlightNativeBindings();
      expect(
        bindings.isAvailable,
        isTrue,
        reason: '本地应能加载 core/ 编译出的 libfluxdo_core',
      );

      const code =
          '// 中文注释 🚀\n'
          'pub fn greet(name: &str) -> usize {\n'
          '  let msg = "你好🎉";\n'
          '  42\n'
          '}\n';

      final spans = await HighlighterService.instance.highlightAsync(
        code,
        language: 'rust',
      );
      expect(spans, isNotEmpty);
      expect(spans.length % 3, 0);

      // 二次查询应同步命中 LRU 缓存
      final cached = HighlighterService.instance.getCachedSpans(
        code,
        language: 'rust',
      );
      expect(cached, isNotNull);
      expect(cached, orderedEquals(spans));

      final light = AppColors.material(Brightness.light);
      final dark = AppColors.material(Brightness.dark);

      final lightSpan = HighlighterService.instance.spansToTextSpan(
        code,
        spans,
        syntax: light.syntax,
      );
      final darkSpan = HighlighterService.instance.spansToTextSpan(
        code,
        spans,
        syntax: dark.syntax,
      );

      // 选区投影依赖渲染文本与原文 1:1 对齐
      expect(lightSpan.toPlainText(), code);
      expect(darkSpan.toPlainText(), code);
      expect(lightSpan.children, isNotEmpty);
      expect(darkSpan.children, isNotEmpty);

      // 确认切换主题时同批 spans 映射出对应主题色
      TextStyle? styleFor(TextSpan root, String needle) {
        for (final child in root.children ?? const <InlineSpan>[]) {
          if (child is TextSpan && child.text == needle) {
            return child.style;
          }
        }
        return null;
      }

      expect(styleFor(lightSpan, 'fn')?.color, light.syntax['keyword']!.color);
      expect(styleFor(darkSpan, 'fn')?.color, dark.syntax['keyword']!.color);
      expect(styleFor(lightSpan, '42')?.color, light.syntax['number']!.color);
    });

    test('JSON 键与值、Diff 增删行、自动探测均能正常高亮', () async {
      final service = HighlighterService.instance;
      final light = AppColors.material(Brightness.light);

      const jsonCode = '{\n  "key": "value",\n  "n": 1\n}';
      final jsonSpans = await service.highlightAsync(jsonCode, language: 'json');
      expect(jsonSpans, isNotEmpty);
      final jsonRich = service.spansToTextSpan(
        jsonCode,
        jsonSpans,
        syntax: light.syntax,
      );
      expect(jsonRich.toPlainText(), jsonCode);

      const diffCode = '--- a/x\n+++ b/x\n-old\n+new\n';
      final diffSpans = await service.highlightAsync(diffCode, language: 'diff');
      expect(diffSpans, isNotEmpty);
      final diffRich = service.spansToTextSpan(
        diffCode,
        diffSpans,
        syntax: light.syntax,
      );
      expect(diffRich.toPlainText(), diffCode);

      const autoPy = '#!/usr/bin/env python3\ndef f(): return 1\n';
      final autoSpans = await service.highlightAsync(autoPy, language: 'auto');
      expect(autoSpans, isNotEmpty);

      const userScript =
          '// ==UserScript==\n'
          '// @name Demo\n'
          '// ==/UserScript==\n'
          '(function () {\n'
          "  'use strict';\n"
          '  var x = document.querySelector("#a");\n'
          '  console.log(x);\n'
          '})();\n';
      final jsAutoResult = await service.highlightResultAsync(
        userScript,
        language: 'auto',
      );
      expect(jsAutoResult.spans, isNotEmpty);
      expect(
        jsAutoResult.detectedLanguage,
        anyOf('JavaScript', 'TypeScript'),
      );
      expect(
        service
            .spansToTextSpan(
              userScript,
              jsAutoResult.spans,
              syntax: light.syntax,
            )
            .toPlainText(),
        userScript,
      );

      final bashResult = await service.highlightResultAsync(
        '#!/usr/bin/env bash\necho "hi"\n',
        language: 'bash',
      );
      expect(bashResult.detectedLanguage, 'Bash');
    });

    test('显式纯文本与超长文本直接短路跳过高亮', () async {
      final service = HighlighterService.instance;
      expect(service.shouldSkipHighlight('', 'dart'), isTrue);
      expect(service.shouldSkipHighlight('int x = 1;', 'plaintext'), isTrue);
      expect(service.shouldSkipHighlight('int x = 1;', 'text'), isTrue);
      expect(
        service.shouldSkipHighlight(
          'a' * (HighlighterService.maxHighlightLength + 1),
          'dart',
        ),
        isTrue,
      );
      expect(service.shouldSkipHighlight('int x = 1;', 'dart'), isFalse);

      final plainSpans = await service.highlightAsync(
        'int x = 1;',
        language: 'plaintext',
      );
      expect(plainSpans, isEmpty);
    });

    test('spansToTextSpan 对异常越界区间安全兜底且保持原文完整', () {
      const code = 'hello';
      final malformed = Uint32List.fromList([
        0, 2, HighlightSlot.keyword,
        1, 2, HighlightSlot.string, // 重叠区间应被忽略
        3, 99, HighlightSlot.number, // 越界长度应被裁剪到 code.length
      ]);
      final span = HighlighterService.instance.spansToTextSpan(
        code,
        malformed,
        syntax: AppColors.material(Brightness.light).syntax,
      );
      expect(span.toPlainText(), code);
    });
  });
}
