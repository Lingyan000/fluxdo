// ignore_for_file: implementation_imports

import 'package:flutter_test/flutter_test.dart';
import 'package:full_svg_flutter/src/animation/svg_parser.dart';
import 'package:fluxdo/utils/svg_animation_parser.dart';
import 'package:fluxdo/utils/svg_animation_timeline.dart';
import 'package:fluxdo/services/animated_svg_document_cache.dart';

const _opening = '''<svg width="420" height="560">
  <style>
    .rise { animation: rise .36s linear both; }
    .later { animation-delay: .86s; }
    .seal { opacity:0; animation:pop .36s linear .16s both; }
    .notice { opacity:0; animation:show .3s linear 30s forwards; }
    @keyframes rise { from {opacity:0;transform:translateY(10px)} to {opacity:1;transform:none} }
    @keyframes pop { from {opacity:1} to {opacity:0} }
    @keyframes show { to {opacity:1} }
  </style>
  <g id="seal" class="seal"><circle cx="210" cy="360" r="44"/></g>
  <text id="amount" class="rise later" x="210" y="380">+0.20</text>
  <text id="notice" class="notice">outdated</text>
</svg>''';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('不同 class 的延迟合并后金额在封口消失后出现，预览不提前展示过期提示', () {
    final doc = SvgParser.parse(_opening);
    final animations = parseSvgAnimations(doc);
    final amount = doc.getElementById('amount')!;
    expect(
      animations
          .where((a) => a.targetNode == amount)
          .every((a) => a.begin == const Duration(milliseconds: 860)),
      isTrue,
    );
    final timeline = SvgAnimationTimeline(
      animations: animations,
      rootNode: doc.root,
    );
    timeline.seek(const Duration(milliseconds: 150));
    expect(double.parse(amount.getAttributeValue('opacity').toString()), 0);
    expect(
      double.parse(
        doc.getElementById('seal')!.getAttributeValue('opacity').toString(),
      ),
      1,
    );
    timeline.seek(svgPreviewTime(animations));
    expect(double.parse(amount.getAttributeValue('opacity').toString()), 1);
    expect(
      double.parse(
        doc.getElementById('seal')!.getAttributeValue('opacity').toString(),
      ),
      0,
    );
    expect(
      double.parse(
        doc.getElementById('notice')!.getAttributeValue('opacity').toString(),
      ),
      0,
    );
  });

  test('CSS 优先级和行内声明不会产生重复时间轴', () {
    final doc = SvgParser.parse(
      '''<svg><style>
      .item {animation:fade 1s both} #a {animation-delay:2s}
      .late {animation-delay:1s}
      @keyframes fade {from {opacity:0} to {opacity:1}}
    </style><rect id="a" class="item late" style="animation-duration:.4s"/></svg>''',
    );
    final animations = parseSvgAnimations(doc);
    expect(animations.length, 1);
    expect(animations.single.begin, const Duration(seconds: 2));
    expect(animations.single.dur, const Duration(milliseconds: 400));
  });

  test('后台复用解析结果但视图间的节点、时间轴状态独立', () async {
    final before = await AnimatedSvgDocumentCache.parseCount();
    final (preview, previewAnimations) = await AnimatedSvgDocumentCache.load(
      _opening,
      preview: true,
    );
    final (player, playerAnimations) = await AnimatedSvgDocumentCache.load(
      _opening,
    );
    expect(identical(preview.root, player.root), isFalse);
    expect(
      playerAnimations.first.targetNode,
      same(player.getElementById('seal')),
    );
    preview.root.children.clear();
    SvgAnimationTimeline(
      animations: playerAnimations,
      rootNode: player.root,
    ).seek(const Duration(seconds: 2));
    final (another, _) = await AnimatedSvgDocumentCache.load(_opening);
    expect(another.getElementById('amount'), isNotNull);
    expect(
      double.parse(
        another
            .getElementById('amount')!
            .getAttributeValue('opacity')
            .toString(),
      ),
      0,
    );
    expect(previewAnimations, isNotEmpty);
    expect(await AnimatedSvgDocumentCache.parseCount(), before + 1);
  });
}
