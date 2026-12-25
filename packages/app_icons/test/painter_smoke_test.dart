import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:app_icons/src/icon_painters.dart' show IconGlyph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  const black = Color(0xFF000000);

  // 相同前景色画到透明底，直接检查填充和镂空，不依赖实际页面配色。
  Future<List<int>> alpha(AppCustomIcon icon, double fill, int size) async {
    final recorder = ui.PictureRecorder();
    icon
        .painterBuilder(color: black, fill: fill, strokeWidth: 2)
        .paint(Canvas(recorder), Size.square(size.toDouble()));
    final picture = recorder.endRecording();
    final image = await picture.toImage(size, size);
    picture.dispose();
    final bytes = (await image.toByteData())!;
    image.dispose();
    return [for (var i = 3; i < bytes.lengthInBytes; i += 4) bytes.getUint8(i)];
  }

  test('静态描边不允许静默丢掉闭合主体的选中态', () {
    final closed = Path()..addOval(const Rect.fromLTWH(3, 3, 18, 18));
    expect(() => IconGlyph.outline(closed), throwsAssertionError);
    expect(() => IconGlyph.symbol(closed), returnsNormally);
  });

  testWidgets('图形、派生标记和独立画笔在同色下均有填充变化', (tester) async {
    expect(AppIcons.smileyOutline, same(AppIcons.smile));
    await tester.runAsync(() async {
      for (final (name, icon) in [
        ('表情', AppIcons.smile),
        ('树形视图', AppIcons.nestedView),
        ('只看顶层', AppIcons.topLevelOnly),
        ('普通标签', AppIcons.tag),
        ('未设置标签', AppIcons.tagUnset),
        ('归档', AppIcons.archive),
        ('日历完成', AppIcons.calendarDone),
        ('行内剧透', AppIcons.inlineSpoiler),
        ('整块剧透', AppIcons.blockSpoiler),
        ('引用卡片', AppIcons.quoteCard),
        ('关闭相机', AppIcons.cameraOff),
        ('添加文件夹', AppIcons.newFolder),
        ('设备', AppIcons.devices),
        ('讨论', AppIcons.discussion),
        ('扫码识字', AppIcons.scanText),
        ('打开书本', AppIcons.openBook),
        ('纸飞机', AppIcons.paperPlane),
        ('内容菜单', AppIcons.contentActions),
      ]) {
        for (final size in [16, 24, 48]) {
          final outline = await alpha(icon, 0, size);
          final filled = await alpha(icon, 1, size);
          expect(
            filled.reduce((a, b) => a + b),
            greaterThan(outline.reduce((a, b) => a + b)),
            reason: '$name · $size dp',
          );
        }
      }
    });
  });

  testWidgets('实心细节随选中进度镂空，独立的控件状态不受影响', (tester) async {
    await tester.runAsync(() async {
      final outline = await alpha(AppIcons.tag, 0, 24);
      final partial = await alpha(AppIcons.tag, .5, 24);
      final filled = await alpha(AppIcons.tag, 1, 24);
      const eyelet = 8 * 24 + 8;
      const body = 12 * 24 + 12;
      expect(outline[eyelet], greaterThan(220));
      expect(partial[eyelet], inInclusiveRange(100, 155));
      expect(filled[eyelet], lessThan(35));
      expect(outline[body], 0);
      expect(partial[body], inInclusiveRange(100, 155));
      expect(filled[body], 255);

      for (final icon in [AppIcons.boxUnchecked, AppIcons.radioButtonOff]) {
        expect(await alpha(icon, 1, 24), await alpha(icon, 0, 24));
      }
    });
  });

  for (final (name, icon) in [
    ('表情', AppIcons.smile),
    ('表情包', AppIcons.stickerOutline),
  ]) {
    testWidgets('$name 标签切换选中状态时重绘并保持尺寸和中心', (tester) async {
      for (final size in [16.0, 18.0, 48.0]) {
        CustomPainter? previous;
        for (final fill in [0.0, 1.0, 0.0]) {
          await tester.pumpWidget(
            Center(
              child: AppIcon(icon, size: size, color: black, fill: fill),
            ),
          );
          final paint = find.byType(CustomPaint);
          expect(tester.getSize(paint), Size.square(size));
          expect(
            tester.getCenter(paint),
            tester.getCenter(find.byType(Center).first),
          );
          final painter = tester.widget<CustomPaint>(paint).painter!;
          if (previous != null) {
            expect(painter.shouldRepaint(previous), isTrue);
          }
          previous = painter;
        }
      }
    });
  }
}
