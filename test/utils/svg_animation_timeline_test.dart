// ignore_for_file: implementation_imports
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/svg_animation_timeline.dart';
import 'package:full_svg_flutter/src/animation/animated_svg_painter.dart';
import 'package:full_svg_flutter/src/animation/smil/smil_parser.dart';
import 'package:full_svg_flutter/src/animation/svg_parser.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('延迟显示后保留结果，后续隐藏不会提前清除（支持反向 seek）', () {
    final document = SvgParser.parse('''<svg width="100" height="60">
      <style>.soft { opacity:0; animation: show .3s linear 10s forwards, hide .3s linear 30s forwards; }
      @keyframes show { to { opacity:1; } } @keyframes hide { to { opacity:0; } }</style>
      <rect id="hint" class="soft" width="40" height="40" fill="red"/>
    </svg>''');
    final animations = SmilParser.parseAnimations(document);
    final timeline = SvgAnimationTimeline(
      animations: animations,
      rootNode: document.root,
    );
    for (final (seconds, opacity) in [
      (0, 0),
      (11, 1),
      (29, 1),
      (31, 0),
      (11, 1),
      (0, 0),
    ]) {
      timeline.seek(Duration(seconds: seconds));
      expect(
        double.parse(
          animations.first.targetNode.getAttributeValue('opacity').toString(),
        ),
        opacity,
      );
    }
  });

  test('真实扫光时间参数能生成不同像素，非运动偏好媒体块不吞掉普通动画', () async {
    final document = SvgParser.parse(
      '''<svg width="100" height="60" viewBox="0 0 100 60">
      <style>.sheen { animation: sheen 6.4s ease-in-out 1.2s infinite; transform: translateX(-130px); }
      @keyframes sheen { 0%,72% { transform:translateX(-130px); } 92%,100% { transform:translateX(130px); } }
      @media (prefers-reduced-motion:reduce) { .sheen { animation:none; opacity:0; } }</style>
      <rect width="100" height="60" fill="red"/><rect class="sheen" x="40" width="20" height="60" fill="white"/>
    </svg>''',
    );
    final animations = SmilParser.parseAnimations(document);
    expect(animations, hasLength(1));
    final timeline = SvgAnimationTimeline(
      animations: animations,
      rootNode: document.root,
    );
    Future<List<int>> frame(int millis) async {
      timeline.seek(Duration(milliseconds: millis));
      final recorder = ui.PictureRecorder();
      AnimatedSvgPainter(
        document: document,
        hasAnimations: true,
        animationTime: millis.toDouble(),
      ).paint(ui.Canvas(recorder), const ui.Size(100, 60));
      final picture = recorder.endRecording();
      final image = await picture.toImage(100, 60);
      final data = await image.toByteData();
      image.dispose();
      picture.dispose();
      return data!.buffer.asUint8List();
    }

    final start = await frame(2000);
    expect(await frame(5000), start, reason: '原图确实包含较长静止段');
    expect(await frame(6500), isNot(start));
  });
}
