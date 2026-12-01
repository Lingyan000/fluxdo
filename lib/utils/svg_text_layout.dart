// ignore_for_file: implementation_imports

import 'dart:ui' as ui;

import 'package:full_svg_flutter/src/animation/css_cascade.dart';
import 'package:full_svg_flutter/src/animation/svg_dom.dart';

/// 连续 tspan 共享一个文字锚点。上游按每段独立居中且按未偏移宽度推进，
/// 会把金额、单位等混合字号文本拉散；这里只展开无逐字定位的水平文本。
/// 字体测量在首次绘制前执行一次，后续播放只移动父 text。
void resolveSvgTextChunks(SvgDocument document) {
  final resolver = CssCascadeResolver(
    cssRules: document.cssSelectorRules ?? [],
  );
  String? property(SvgNode node, String key) =>
      resolver.resolveProperty(node, key);
  double? number(Object? value) => double.tryParse(
    value?.toString().replaceFirst(RegExp(r'px$'), '').trim() ?? '',
  );

  for (final text in document.getElementsByTag('text')) {
    final spans = text.children;
    final anchor = property(text, 'text-anchor');
    if (spans.length < 2 ||
        (anchor != 'middle' && anchor != 'end') ||
        (text.getAttributeValue('__text')?.toString().trim().isNotEmpty ??
            false) ||
        !spans.every((s) => s.tagName == 'tspan' && s.children.isEmpty)) {
      continue;
    }
    if (property(text, 'direction') == 'rtl' ||
        (property(text, 'writing-mode') ?? 'horizontal-tb') !=
            'horizontal-tb' ||
        text.getAttribute('textLength') != null ||
        spans.any(
          (s) =>
              s.hasAnimations ||
              [
                'x',
                'y',
                'dy',
                'rotate',
                'textLength',
                'transform',
              ].any((key) => s.getAttribute(key) != null),
        )) {
      continue;
    }
    // 不把尚未支持的字体变形或相对坐标当作默认值处理。
    if (spans.any((span) {
      final size = property(span, 'font-size');
      final dx = span.getAttributeValue('dx');
      final anchor = property(span, 'text-anchor');
      return (size != null && number(size) == null) ||
          (dx != null && number(dx) == null) ||
          property(span, 'direction') == 'rtl' ||
          (anchor != null && anchor != property(text, 'text-anchor')) ||
          property(span, 'font-stretch') != null ||
          property(span, 'font-size-adjust') != null;
    })) {
      continue;
    }
    final x = number(text.getAttributeValue('x'));
    if (x == null) continue;
    final widths = <double>[];
    final offsets = <double>[];
    for (final span in spans) {
      final size = number(property(span, 'font-size')) ?? 16;
      final spacing = property(span, 'letter-spacing') ?? '0';
      final letterSpacing = spacing.endsWith('em')
          ? (double.tryParse(spacing.substring(0, spacing.length - 2)) ?? 0) *
                size
          : number(spacing) ?? 0;
      final families = (property(span, 'font-family') ?? '')
          .split(',')
          .map((f) => f.trim().replaceAll(RegExp('["\']'), ''))
          .where((f) => f.isNotEmpty)
          .expand(_painterFontFamilies)
          .toSet()
          .toList();
      final weight = property(span, 'font-weight');
      final fontWeight =
          ui.FontWeight.values[(((int.tryParse(weight ?? '') ??
                              (weight == 'bold' ? 700 : 400)) /
                          100)
                      .round() -
                  1)
              .clamp(0, 8)];
      final builder = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: size))
        ..pushStyle(
          ui.TextStyle(
            fontSize: size,
            fontWeight: fontWeight,
            fontStyle: property(span, 'font-style') == 'italic'
                ? ui.FontStyle.italic
                : ui.FontStyle.normal,
            fontFamily: families.firstOrNull,
            fontFamilyFallback: families.skip(1).toList(),
            letterSpacing: letterSpacing,
            wordSpacing: number(property(span, 'word-spacing')) ?? 0,
            fontFeatures:
                property(span, 'font-variant-numeric') == 'tabular-nums'
                ? [const ui.FontFeature.tabularFigures()]
                : null,
          ),
        )
        ..addText(span.getAttributeValue('__text')?.toString() ?? '');
      final paragraph = builder.build()
        ..layout(const ui.ParagraphConstraints(width: 1000000));
      widths.add(paragraph.maxIntrinsicWidth);
      offsets.add(number(span.getAttributeValue('dx')) ?? 0);
      paragraph.dispose();
    }
    final total =
        widths.fold(0.0, (a, b) => a + b) + offsets.fold(0.0, (a, b) => a + b);
    var cursor = x - total * (anchor == 'middle' ? .5 : 1);
    for (var i = 0; i < spans.length; i++) {
      final span = spans[i];
      cursor += offsets[i];
      span.setAttribute('x', cursor, type: SvgAttributeType.number);
      span.setAttribute('dx', 0, type: SvgAttributeType.number);
      span.setAttribute(
        'style',
        '${span.getAttributeValue('style') ?? ''};text-anchor:start!important',
      );
      cursor += widths[i];
    }
  }
}

/// 与 full_svg_flutter 1.5.4 对 CSS 通用字体族的展开一致，否则测量用
/// 系统默认字体而 painter 用其回退字体，混合字号的整行宽度会不一致。
Iterable<String> _painterFontFamilies(String family) =>
    switch (family.toLowerCase()) {
      'serif' || 'ui-serif' => const [
        'Georgia',
        'Cambria',
        'Times New Roman',
        'Times',
        'serif',
      ],
      'sans-serif' || 'ui-sans-serif' => const [
        'Roboto',
        'Segoe UI',
        'Helvetica Neue',
        'Helvetica',
        'Arial',
        'sans-serif',
      ],
      'monospace' || 'ui-monospace' => const [
        'Roboto Mono',
        'SF Mono',
        'Consolas',
        'Monaco',
        'Courier New',
        'monospace',
      ],
      'cursive' => const ['Brush Script MT', 'Segoe Script', 'cursive'],
      'fantasy' => const ['Papyrus', 'Impact', 'fantasy'],
      'system-ui' || '-apple-system' || 'blinkmacsystemfont' => const [
        'Roboto',
        'Segoe UI',
        '-apple-system',
        'BlinkMacSystemFont',
        'sans-serif',
      ],
      'ui-rounded' => const [
        'SF Pro Rounded',
        'Nunito',
        'Varela Round',
        'sans-serif',
      ],
      'math' => const [
        'Cambria Math',
        'STIX Two Math',
        'Latin Modern Math',
        'serif',
      ],
      'emoji' => [
        'Apple Color Emoji',
        'Segoe UI Emoji',
        'Noto Color Emoji',
        family,
      ],
      _ => [family],
    };
