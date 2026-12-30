import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// 将 24 单位画布上的坐标换算到实际像素，只看透明度，避免依赖主题底色。
Future<int Function(double, double)> _coverage(
  AppCustomIcon icon,
  double fill,
  int size,
) async {
  final recorder = ui.PictureRecorder();
  icon
      .painterBuilder(
        color: const Color(0xff000000),
        fill: fill,
        strokeWidth: 2,
      )
      .paint(Canvas(recorder), Size.square(size.toDouble()));
  final picture = recorder.endRecording();
  final image = await picture.toImage(size, size);
  picture.dispose();
  final data = (await image.toByteData())!;
  image.dispose();
  int pixel(double v) => (v * size / 24).floor();
  return (x, y) => data.getUint8((pixel(y) * size + pixel(x)) * 4 + 3);
}

void main() {
  testWidgets('滤镜三圆由空心过渡到实心，交叠处保留透底的镜片轮廓', (tester) async {
    await tester.runAsync(() async {
      for (final size in [20, 24, 26, 52]) {
        final outline = await _coverage(AppIcons.photoFilter, 0, size);
        final filled = await _coverage(AppIcons.photoFilter, 1, size);
        for (final (x, y) in [(12.0, 7.6), (7.6, 15.6), (16.4, 15.6)]) {
          expect(outline(x, y), 0);
          expect(filled(x, y), greaterThan(240));
        }
        for (final (x, y) in [(9.8, 11.6), (14.2, 11.6), (12.0, 15.6)]) {
          expect(filled(x, y), lessThan(100), reason: '$size 像素下 ($x, $y)');
        }
      }
    });
  });

  testWidgets('云下载填色时箭杆与箭尖连续，云身不侵入箭头两侧', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        final ink = await _coverage(AppIcons.cloudDownload, fill, 96);
        for (final y in [11.0, 14.0, 18.5, 20.5]) {
          expect(ink(12, y), greaterThan(230));
        }
        for (final x in [10.5, 13.5]) {
          expect(ink(x, 12), 0);
        }
        expect(ink(8.25, 17), greaterThan(230));
        expect(ink(15.75, 17), greaterThan(230));
        expect(ink(8.25, 15.65), 0);
        expect(ink(15.75, 15.65), 0);
        expect(ink(8, 12), closeTo(fill * 255, 1));
      }
    });
  });

  testWidgets('更新只填内侧表盘，回转箭头保持独立，指针原位镂空', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        final ink = await _coverage(AppIcons.update, fill, 96);
        expect(ink(12, 2.34), greaterThan(230));
        for (final x in [16.32, 18.0, 20.26]) {
          expect(ink(x, 6.88), greaterThan(230));
        }
        expect(ink(20.26, 2.73), greaterThan(230));
        expect(ink(16.32, 8.5), 0);
        expect(ink(12, 4), 0);
        expect(ink(4, 12), 0);
        expect(ink(12, 20), 0);
        for (final x in [7.0, 9.0, 17.0]) {
          expect(ink(x, 12), closeTo(fill * 255, 1));
        }
        if (fill != .5) {
          for (final (x, y) in [(12.0, 8.68), (12.0, 12.0), (14.79, 13.63)]) {
            expect(ink(x, y), fill == 0 ? greaterThan(230) : lessThan(20));
          }
        }
      }
    });
  });

  testWidgets('历史的箭头朝左，时针和分针与更新保持同向', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        final ink = await _coverage(AppIcons.history, fill, 96);
        expect(ink(3.74, 2.73), greaterThan(230));
        expect(ink(7.68, 6.88), greaterThan(230));
        expect(ink(7.68, 8.5), 0);
        expect(ink(9.21, 13.63), closeTo(fill * 255, 1));
        if (fill != .5) {
          expect(ink(14.79, 13.63), closeTo((1 - fill) * 255, 5));
        }
      }
    });
  });

  testWidgets('动态共用信号源，填充只改变圆点', (tester) async {
    expect(AppIcons.feed, same(AppIcons.followingFeed));
    await tester.runAsync(() async {
      final outline = await _coverage(AppIcons.feed, 0, 96);
      for (final fill in [.5, 1.0]) {
        final ink = await _coverage(AppIcons.feed, fill, 96);
        expect(ink(5.95, 18.05), closeTo(fill * 255, 1));
        for (var x = 3.0; x < 22; x += .25) {
          expect(ink(x, 12), outline(x, 12));
        }
      }
    });
  });

  testWidgets('火箭填充后保留舷窗和两侧尾翼的接缝', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, 1.0]) {
        final ink = await _coverage(AppIcons.boost, fill, 96);
        expect(ink(15.15, 8.85), 0);
        expect(ink(10.5, 13.5), closeTo(fill * 255, 1));
        for (final (x, y) in [(7.1, 10.9), (13.1, 16.8)]) {
          expect(ink(x, y), closeTo((1 - fill) * 255, 5));
        }
      }
    });
  });

  testWidgets('电源和无线信号保留开口，超时提醒不切断表盘', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        final power = await _coverage(AppIcons.power, fill, 96);
        expect(power(12, 8), greaterThan(230));
        expect(power(13.1, 8), 0);
        expect(power(12, 15), 0);
        final wifi = await _coverage(AppIcons.wifiOff, fill, 96);
        expect(wifi(14, 5.7), greaterThan(230));
        expect(wifi(14, 8.3), 0);
        final timeout = await _coverage(AppIcons.timeout, fill, 96);
        expect(timeout(20, 10.2), greaterThan(230));
        expect(timeout(17.94, 14.1), 0);
        expect(timeout(19.39, 14.1), greaterThan(230));
      }
    });
  });

  testWidgets('角标按笔画留白，文件右下角不残留碎片', (tester) async {
    await tester.runAsync(() async {
      for (final icon in [AppIcons.newFile, AppIcons.newFolder]) {
        final ink = await _coverage(icon, 1, 96);
        expect(ink(14.3, 14.5), greaterThan(230));
        expect(ink(20, 20.7), 0);
      }
      final file = await _coverage(AppIcons.fileOpen, 1, 96);
      expect(file(19.2, 19.2), 0);
      final move = await _coverage(AppIcons.moveFile, 1, 96);
      expect(move(21, 20), 0);
    });
  });

  testWidgets('空心和实心内纹不同时，选中过程不瞬切或重复叠色', (tester) async {
    await tester.runAsync(() async {
      for (final icon in [AppIcons.react, AppIcons.restoreTrash]) {
        final start = await _coverage(icon, 0, 96);
        final end = await _coverage(icon, 1, 96);
        for (final fill in [.01, .5, .99]) {
          final frame = await _coverage(icon, fill, 96);
          // 离屏合成的抗锯齿边界会有取整差异。整张检查平均误差，
          // 纯色或透明的内部像素逐个检查，防止局部笔画在第一帧跳变。
          var total = 0.0;
          var count = 0;
          for (var x = 1.125; x < 23; x += 1) {
            for (var y = 1.125; y < 23; y += 1) {
              final a = start(x, y);
              final b = end(x, y);
              final error = (frame(x, y) - (a * (1 - fill) + b * fill)).abs();
              if ((a == 0 || a == 255) && (b == 0 || b == 255)) {
                expect(error, lessThan(3));
              }
              total += error;
              count++;
            }
          }
          expect(total / count, lessThan(1));
        }
      }
    });
  });

  testWidgets('剪刀只加厚两个指环，切换过程中指孔保持透明', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        for (final size in [16, 24, 48, 96]) {
          final ink = await _coverage(AppIcons.scissors, fill, size);
          for (final y in [6.33, 17.67]) {
            expect(ink(5.97, y), lessThan(75), reason: '$size 像素 · 进度 $fill');
            if (size == 96) {
              expect(ink(7.75, y), closeTo(fill * 255, 1));
            }
          }
          expect(ink(12, 12), greaterThan(100));
        }
      }
    });
  });

  testWidgets('投票上下折线不被填成三角形', (tester) async {
    await tester.runAsync(() async {
      for (final fill in [0.0, .5, 1.0]) {
        for (final size in [16, 24, 48]) {
          final ink = await _coverage(AppIcons.votes, fill, size);
          expect(ink(6.66, 7.75), lessThan(60));
          expect(ink(6.66, 16.25), lessThan(60));
          expect(ink(6.66, 4.71), greaterThan(100));
          expect(ink(6.66, 19.29), greaterThan(100));
        }
      }
    });
  });
}
