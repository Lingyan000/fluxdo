// ignore_for_file: implementation_imports

import 'package:full_svg_flutter/src/animation/css_animations.dart';
import 'package:full_svg_flutter/src/animation/css_cascade.dart';
import 'package:full_svg_flutter/src/animation/smil/smil_animation.dart';
import 'package:full_svg_flutter/src/animation/smil/smil_parser.dart';
import 'package:full_svg_flutter/src/animation/svg_dom.dart';

/// 动画声明先完成 CSS 级联，再交给时间轴；上游逐条规则提取会丢失
/// 独立 class 中的 delay，并把被覆盖的 animation 重复装配。
List<SmilAnimation> parseSvgAnimations(SvgDocument document) {
  final rules = document.cssSelectorRules ?? const <CssSelectorRule>[];
  final expanded = [
    for (final rule in rules)
      CssSelectorRule(
        selector: rule.selector,
        declarations: CssParser.expandAllShorthands(rule.declarations),
      ),
  ];
  final properties = <String>{
    for (final rule in expanded)
      for (final property in rule.declarations.keys)
        if (property.startsWith('animation-')) property,
  };
  final resolver = CssCascadeResolver(cssRules: expanded);
  void visit(SvgNode node) {
    final inline = CssParser.parsePropertiesExpanded(
      node.getAttributeValue('style')?.toString() ?? '',
    );
    final names = {
      ...properties,
      for (final property in inline.keys)
        if (property.startsWith('animation-')) property,
    };
    final animation = <String, String>{
      for (final name in names) name: ?resolver.resolveOwnProperty(node, name),
    };
    if (animation.isNotEmpty) {
      inline.removeWhere((key, _) => key.startsWith('animation'));
      inline.addAll(animation);
      node.setAttribute(
        'style',
        inline.entries.map((e) => '${e.key}:${e.value}').join(';'),
      );
    }
    for (final child in node.children) {
      visit(child);
    }
  }

  if (properties.isNotEmpty) {
    visit(document.root);
    for (final rule in rules) {
      rule.declarations.removeWhere((key, _) => key.startsWith('animation'));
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
