// ignore_for_file: implementation_imports

import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:full_svg_flutter/src/animation/animated_svg_painter.dart';
import 'package:full_svg_flutter/src/animation/svg_parser.dart';
import 'package:fluxdo/utils/svg_animation_parser.dart';
import 'package:fluxdo/utils/svg_text_layout.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('金额和单位作为一个文字块居中，保持原字号与间距', () async {
    final doc = SvgParser.parse(
      '''<svg width="420" height="100" viewBox="0 0 420 100">
      <style>text {text-anchor:middle;font-family:Ahem}
      .amount {font-size:56px;fill:#00ff00}
      .unit {font-size:20px;fill:#ff0000}</style>
      <text x="210" y="70" class="amount"><tspan>+0.20</tspan><tspan class="unit" dx="6">LDC</tspan></text>
    </svg>''',
    );
    parseSvgAnimations(doc);
    resolveSvgTextChunks(doc);
    final recorder = ui.PictureRecorder();
    AnimatedSvgPainter(document: doc)
        .paint(ui.Canvas(recorder), const ui.Size(420, 100));
    final picture = recorder.endRecording();
    final image = await picture.toImage(420, 100);
    final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!
        .buffer
        .asUint8List();
    var greenLeft = 420, greenRight = 0, redLeft = 420, redRight = 0;
    var greenTop = 100, redTop = 100;
    for (var y = 0; y < 100; y++) {
      for (var x = 0; x < 420; x++) {
        final offset = (y * 420 + x) * 4;
        if (data[offset + 3] < 128) continue;
        if (data[offset + 1] > 128) {
          if (x < greenLeft) greenLeft = x;
          if (x > greenRight) greenRight = x;
          if (y < greenTop) greenTop = y;
        } else if (data[offset] > 128) {
          if (x < redLeft) redLeft = x;
          if (x > redRight) redRight = x;
          if (y < redTop) redTop = y;
        }
      }
    }
    expect((greenLeft + redRight + 1) / 2, closeTo(210, 2));
    expect(redLeft - greenRight - 1, closeTo(6, 2));
    expect(greenTop, lessThan(redTop), reason: '金额保留 56px，单位保留 20px');
    image.dispose();
    picture.dispose();
    doc.dispose();
  });
}
