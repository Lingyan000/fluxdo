// ignore_for_file: implementation_imports

import 'package:full_svg_flutter/src/animation/css_animations.dart';
import 'package:full_svg_flutter/src/animation/css_cascade.dart';
import 'package:full_svg_flutter/src/animation/smil/smil_animation.dart';
import 'package:full_svg_flutter/src/animation/smil/smil_parser.dart';
import 'package:full_svg_flutter/src/animation/svg_dom.dart';

final RegExp _kImportantTrailingPattern = RegExp(
  r'\s*!important\s*$',
  caseSensitive: false,
);

/// 动画声明先完成 CSS 级联，再交给时间轴；上游逐条规则提取会丢失
/// 独立 class 中的 delay，并把被覆盖的 animation 重复装配。
List<SmilAnimation> parseSvgAnimations(SvgDocument document) {
  final rules = document.cssSelectorRules ?? const <CssSelectorRule>[];
  final animationRules = <CssSelectorRule>[];
  var hasImportantAnimRule = false;

  for (final rule in rules) {
    final expandedDecls = CssParser.expandAllShorthands(rule.declarations);
    Map<String, String>? animDecls;
    for (final entry in expandedDecls.entries) {
      final key = entry.key.trim().toLowerCase();
      if (!key.startsWith('animation-')) continue;
      final value = entry.value;
      if (value.toLowerCase().contains('!important')) {
        hasImportantAnimRule = true;
      }
      (animDecls ??= <String, String>{})[key] = value;
    }
    if (animDecls != null) {
      animationRules.add(
        CssSelectorRule(selector: rule.selector, declarations: animDecls),
      );
    }
  }

  if (animationRules.isNotEmpty) {
    // 仅对包含 animation-* 声明的规则子集构建级联解析器，避免对全量样式规则做 O(N*P*R) 扫描。
    final resolver = CssCascadeResolver(cssRules: animationRules);

    void visit(SvgNode node) {
      final ruleAnims = resolver.resolveAllStyleRulesOnly(node);
      final rawStyle = node.getAttributeValue('style')?.toString();
      final hasInlineAnim =
          rawStyle != null && rawStyle.toLowerCase().contains('animation');
      var hasAttrAnim = false;
      for (final key in node.attributes.keys) {
        if (key.length >= 10 && key.toLowerCase().startsWith('animation-')) {
          hasAttrAnim = true;
          break;
        }
      }

      if (ruleAnims.isNotEmpty || hasInlineAnim || hasAttrAnim) {
        if (!hasInlineAnim && !hasAttrAnim) {
          // 最常见的快速路径：节点仅有 CSS 类动画、无内联 animation 覆盖，直接拼入 style 零解析。
          final animText = ruleAnims.entries
              .map((e) => '${e.key}:${e.value}')
              .join(';');
          if (rawStyle == null || rawStyle.trim().isEmpty) {
            node.setAttribute('style', animText);
          } else {
            final trimmed = rawStyle.trimRight();
            final sep = trimmed.endsWith(';') ? '' : ';';
            node.setAttribute('style', '$trimmed$sep$animText');
          }
        } else {
          final inline = CssParser.parsePropertiesExpanded(rawStyle ?? '');
          final Map<String, String> resolved;
          if (!hasImportantAnimRule && !hasAttrAnim) {
            resolved = <String, String>{...ruleAnims};
            for (final entry in inline.entries) {
              if (!entry.key.startsWith('animation-')) continue;
              final clean = entry.value
                  .replaceFirst(_kImportantTrailingPattern, '')
                  .trim();
              if (clean.isNotEmpty) {
                resolved[entry.key] = clean;
              }
            }
          } else {
            final names = <String>{
              ...ruleAnims.keys,
              for (final key in inline.keys)
                if (key.startsWith('animation-')) key,
              if (hasAttrAnim)
                for (final key in node.attributes.keys)
                  if (key.toLowerCase().startsWith('animation-'))
                    key.toLowerCase(),
            };
            resolved = <String, String>{
              for (final name in names)
                name: ?resolver.resolveOwnProperty(node, name),
            };
          }
          if (resolved.isNotEmpty) {
            inline.removeWhere((key, _) => key.startsWith('animation'));
            inline.addAll(resolved);
            node.setAttribute(
              'style',
              inline.entries.map((e) => '${e.key}:${e.value}').join(';'),
            );
          }
        }
      }

      for (final child in node.children) {
        visit(child);
      }
    }

    visit(document.root);
    for (final rule in rules) {
      rule.declarations.removeWhere(
        (key, _) => key.trim().toLowerCase().startsWith('animation'),
      );
    }
  }
  return SmilParser.parseAnimations(document);
}

/// 预览优先取开场动画结束后的稳定画面；远期提示不参与开场采样。
/// 纯循环图仍取最短周期中点，避免起笔为空白的 SVG 没有预览。
Duration svgPreviewTime(List<SmilAnimation> animations) {
  var settled = Duration.zero;
  Duration? cycle;
  Duration? openingSample;
  for (final animation in animations) {
    if (animation.isPaused || animation.dur <= Duration.zero) continue;
    if (animation.repeatCount.isFinite &&
        animation.begin >= Duration.zero &&
        animation.begin <= const Duration(seconds: 2)) {
      final end = animation.getEffectiveEndTime();
      if (end <= const Duration(seconds: 3) && end > settled) settled = end;
      final sample =
          animation.begin +
          Duration(microseconds: animation.dur.inMicroseconds ~/ 2);
      if (openingSample == null || sample < openingSample) {
        openingSample = sample;
      }
    } else if (!animation.repeatCount.isFinite &&
        (cycle == null || animation.dur < cycle)) {
      cycle = animation.dur;
    }
  }
  if (settled > Duration.zero) return settled;
  if (cycle == null && openingSample != null) return openingSample;
  return cycle == null
      ? Duration.zero
      : Duration(microseconds: cycle.inMicroseconds ~/ 2);
}
