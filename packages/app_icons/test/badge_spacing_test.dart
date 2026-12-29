import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:flutter_test/flutter_test.dart';

Future<int Function(double, double)> _coverage(
  AppCustomIcon icon,
  double fill,
) async {
  const size = 96;
  final recorder = ui.PictureRecorder();
  icon
      .painterBuilder(
        color: const ui.Color(0xff000000),
        fill: fill,
        strokeWidth: 2,
      )
      .paint(ui.Canvas(recorder), const ui.Size.square(96));
  final picture = recorder.endRecording();
  final image = await picture.toImage(size, size);
  picture.dispose();
  final pixels = (await image.toByteData())!;
  image.dispose();
  return (double x, double y) =>
      pixels.getUint8(((y * 4).floor() * size + (x * 4).floor()) * 4 + 3);
}

void main() {
  testWidgets('照片角标沿笔画留白，山脊在原位镂空', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        final add = await _coverage(AppIcons.addPhoto, fill);
        final size = await _coverage(AppIcons.imageSize, fill);
        expect(add(18.46, 8.6), greaterThan(210));
        expect(add(14.84, 5.19), greaterThan(210));
        expect(size(13.61, 10.35), greaterThan(210));
        expect(size(21.36, 8.35), greaterThan(210));
        expect(size(13, 3.56), greaterThan(210));
        if (fill != .5) {
          // 右峰顶和右侧斜坡在原位反白，峰顶上方没有第二道山脊。
          for (final ink in [add, size]) {
            expect(ink(17, 13.4), closeTo((1 - fill) * 255, 5));
            expect(ink(19.5, 15.07), closeTo((1 - fill) * 255, 5));
            expect(ink(16.12, 10.95), closeTo(fill * 255, 5));
          }
        }
        expect(add(18.46, 10.2), lessThan(30));
        expect(add(13.4, 5.19), lessThan(30));
        expect(size(14.6, 7.4), lessThan(30));
        expect(size(20, 8), lessThan(30));
        if (fill == 1) {
          // 笔画附近透明，角标包围盒中的空角仍由相框填满。
          expect(add(15.72, 9.14), greaterThan(210));
          expect(size(18.5, 9.8), greaterThan(210));
        }
      }
    });
  });

  testWidgets('文件和文件夹的边线延伸到角标间隙，右下角不留碎片', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        final file = await _coverage(AppIcons.newFile, fill);
        final move = await _coverage(AppIcons.moveFile, fill);
        final folder = await _coverage(AppIcons.newFolder, fill);
        expect(file(14.8, 21.35), greaterThan(210));
        expect(file(20.05, 12.7), greaterThan(210));
        expect(file(16.5, 21.35), lessThan(30));
        expect(file(17.95, 21.35), greaterThan(210));
        expect(move(14.8, 20.28), greaterThan(210));
        expect(move(21.37, 12.3), greaterThan(210));
        expect(move(16.5, 20.28), lessThan(30));
        expect(move(17.94, 20.07), greaterThan(210));
        expect(folder(21.56, 15.4), greaterThan(210));
        expect(folder(21.56, 17.1), lessThan(30));
        expect(folder(21.56, 18.45), greaterThan(210));
        for (final ink in [file, move, folder]) {
          expect(ink(20, 20.7), lessThan(30));
        }
      }
    });
  });

  testWidgets('内容菜单的右边线延伸到省略号上方，三点保持独立', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        final ink = await _coverage(AppIcons.contentActions, fill);
        expect(ink(20, 16.5), greaterThan(210));
        for (final x in [11.5, 15.5, 19.5]) {
          expect(ink(x, 18), lessThan(30));
          expect(ink(x, 19.5), greaterThan(210));
          expect(ink(x, 21.5), lessThan(30));
        }
      }
    });
  });

  testWidgets('剪贴板切换时保留底边，箭头原位等距留白', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        final ink = await _coverage(AppIcons.clipboardGo, fill);
        // 箭杆下方仍是板身，留白只跟随箭头的三段笔画。
        expect(ink(15, 21.52), greaterThan(210));
        expect(ink(19.88, 13.7), greaterThan(210));
        expect(ink(14.92, 18.6), greaterThan(210));
        expect(ink(21.87, 18.6), greaterThan(210));
        expect(ink(15, 20.1), lessThan(30));
        expect(ink(15, 17.1), lessThan(30));
        expect(ink(17.6, 14.4), lessThan(30));
        expect(ink(17.6, 20.9), lessThan(30));
      }
    });
  });

  testWidgets('剪贴板两行文字在原位镂空，底行与箭杆分开', (tester) async {
    await tester.runAsync(() async {
      final outline = await _coverage(AppIcons.clipboardGo, 0);
      final filled = await _coverage(AppIcons.clipboardGo, 1);
      for (final x in [8.5, 10.0, 11.75, 13.6]) {
        expect(outline(x, 11.27), greaterThan(210));
        expect(outline(x, 15.55), greaterThan(210));
        expect(filled(x, 11.27), lessThan(30));
        expect(filled(x, 15.55), lessThan(30));
      }
      expect(filled(15.55, 11.27), lessThan(30));
      expect(filled(15.55, 15.55), greaterThan(210));
      expect(filled(13.6, 16.85), greaterThan(210));
    });
  });

  testWidgets('取消指派完整保留人像，减号角标沿圆弧留白', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        final ink = await _coverage(AppIcons.unassignUser, fill);
        expect(ink(6, 6), closeTo(fill * 255, 1));
        expect(ink(10.75, 13.25), closeTo(fill * 255, 1));
        if (fill != .5) {
          final portrait = fill == 0 ? greaterThan(230) : lessThan(20);
          expect(ink(10.75, 10.5), portrait);
          for (final x in [8.0, 10.75, 13.5]) {
            expect(ink(x, 16.75), portrait);
          }
        }
        expect(ink(18.17, 13), greaterThan(230));
        expect(ink(18.17, 14.1), 0);
        expect(ink(14.3, 21.12), greaterThan(230));
        expect(ink(15.55, 21.12), 0);
        expect(ink(19.13, 16.5), greaterThan(230));
        expect(ink(19.13, 20.5), greaterThan(230));
        for (final x in [17.25, 19.13, 21.0]) {
          expect(ink(x, 18.48), 0);
        }
      }
    });
  });

  testWidgets('待处理只填板身，时钟外圈和指针保持独立', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        final ink = await _coverage(AppIcons.pending, fill);
        expect(ink(8, 11), closeTo(fill * 255, 1));
        expect(ink(10.5, 16.62), 0);
        expect(ink(11.85, 16.62), greaterThan(220));
        expect(ink(14.25, 16.62), 0);
        expect(ink(16.77, 15), greaterThan(220));
      }
    });
  });

  testWidgets('关注和搜索用户同时填充头部与双肩，角标下不留孤立笔画', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        for (final icon in [
          AppIcons.followedUserTopic,
          AppIcons.followedUserReply,
          AppIcons.searchUser,
        ]) {
          final ink = await _coverage(icon, fill);
          expect(ink(9.31, 7.33), closeTo(fill * 255, 1));
          expect(ink(9.31, 17.5), closeTo(fill * 255, 1));
          expect(ink(9.31, 13), 0);
        }
        for (final icon in [AppIcons.followedUserReply, AppIcons.searchUser]) {
          final ink = await _coverage(icon, fill);
          expect(ink(16.39, 20.26), 0);
        }
      }
    });
  });

  testWidgets('气泡与群组在实心态沿角标轮廓留白', (tester) async {
    await tester.runAsync(() async {
      final read = await _coverage(AppIcons.chatRead, 1);
      expect(read(13.96, 15.98), lessThan(30));
      expect(read(13.96, 14.2), greaterThan(210));
      for (final icon in [AppIcons.groupAdd, AppIcons.groupRemove]) {
        final group = await _coverage(icon, 1);
        expect(group(14.66, 17.84), lessThan(30));
        expect(group(14.4, 16.12), greaterThan(210));
        expect(group(15.98, 17.84), greaterThan(210));
      }
    });
  });
}
