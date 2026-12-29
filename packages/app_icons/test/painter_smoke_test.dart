import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:app_icons/src/icon_painters.dart' show IconGlyph;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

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

  testWidgets('提及符号在切换选中状态时始终保留内圈', (tester) async {
    await tester.runAsync(() async {
      for (final size in [16, 22, 24, 66]) {
        final outline = await alpha(AppIcons.mention, 0, size);
        final center = (size ~/ 2) * size + size ~/ 2;
        expect(outline[center], 0);
        expect(outline, contains(greaterThan(160)));
        for (final fill in [.5, 1.0]) {
          final selected = await alpha(AppIcons.mention, fill, size);
          expect(selected[center], 0, reason: '尺寸 $size，选中进度 $fill');
          expect(selected, outline);
        }
      }
    });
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

  testWidgets('线框转实心时，勾画、文字和孔洞不会整片消失', (tester) async {
    await tester.runAsync(() async {
      for (final (name, icon) in [
        ('勾选', AppIcons.checkCircle),
        ('帮助', AppIcons.help),
        ('网络', AppIcons.network),
        ('日历', AppIcons.calendar),
        ('笑脸', AppIcons.smile),
        ('剪贴板', AppIcons.clipboardGo),
        ('新建文件', AppIcons.newFile),
        ('内容操作', AppIcons.contentActions),
        ('添加图片', AppIcons.addPhoto),
        ('图片尺寸', AppIcons.imageSize),
      ]) {
        for (final size in [20, 24, 48]) {
          final outline = await alpha(icon, 0, size);
          final filled = await alpha(icon, 1, size);
          // 20px 图标的细线常落在两个像素之间，纳入覆盖率超过一半的内纹。
          final detail = [
            for (int i = 0; i < outline.length; i++)
              if (outline[i] > 135 && filled[i] < 120) i,
          ];
          expect(detail, isNotEmpty, reason: '$name，尺寸 $size');
          for (final progress in [.35, .45, .5, .55, .65]) {
            final frame = await alpha(icon, progress, size);
            final visible = detail.where(
              (i) => (frame[i] - 255 * progress).abs() > 48,
            );
            expect(
              visible.length,
              greaterThan(detail.length * .5),
              reason: '$name，尺寸 $size，填充进度 $progress',
            );
          }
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
      expect((partial[eyelet] - partial[body]).abs(), greaterThan(85));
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
