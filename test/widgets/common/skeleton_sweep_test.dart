import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/widgets/common/skeleton.dart';
import 'package:fluxdo/widgets/post/post_item_skeleton.dart';

Future<Map<String, int>> _pixels(
  WidgetTester tester,
  RenderRepaintBoundary boundary,
  Map<String, Offset> samples,
) async {
  final result = <String, int>{};
  await tester.runAsync(() async {
    // 两倍采样使 0.5dp 的分隔线独占一个像素，避免将其误当作背景。
    final image = await boundary.toImage(pixelRatio: 2);
    try {
      final data = (await image.toByteData(
        format: ui.ImageByteFormat.rawRgba,
      ))!;
      for (final entry in samples.entries) {
        final point = boundary.globalToLocal(entry.value) * 2;
        final pixel = point.dy.floor() * image.width + point.dx.floor();
        result[entry.key] = data.getUint32(pixel * 4);
      }
    } finally {
      image.dispose();
    }
  });
  return result;
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('话题详情扫光只经过标题和头像占位，背景、间隙和分隔线保持静止 $brightness', (tester) async {
      final key = GlobalKey();
      final theme = FluxThemeData.standard(
        brightness: brightness,
        platform: TargetPlatform.windows,
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: FluxTheme(
            data: theme,
            child: RepaintBoundary(
              key: key,
              child: ColoredBox(
                color: theme.colorScheme.surface,
                child: const PostListSkeleton(withHeader: true, itemCount: 1),
              ),
            ),
          ),
        ),
      );
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final header = tester.getRect(find.byType(TopicDetailHeaderSkeleton));
      final title = tester.getRect(find.byType(SkeletonBox).first);
      final avatar = tester.getRect(find.byType(SkeletonCircle));
      final samples = <String, Offset>{
        '标题': title.center,
        '头像': avatar.center,
        '标题背景': Offset(title.center.dx, (header.top + title.top) / 2),
        '标题行间隙': title.bottomCenter + const Offset(0, 3),
        '分隔线': header.bottomCenter - const Offset(0, .25),
        '头像外侧': avatar.topLeft + const Offset(1, 1),
      };
      final frames = {for (final name in samples.keys) name: <int>{}};
      for (var i = 0; i <= 6; i++) {
        if (i > 0) await tester.pump(const Duration(milliseconds: 175));
        final pixels = await _pixels(tester, boundary, samples);
        pixels.forEach((name, value) => frames[name]!.add(value));
      }
      expect(frames['分隔线']!.first, isNot(frames['标题背景']!.first));
      for (final name in ['标题', '头像']) {
        expect(frames[name]!.length, greaterThan(1), reason: name);
      }
      for (final name in ['标题背景', '标题行间隙', '分隔线', '头像外侧']) {
        expect(frames[name], hasLength(1), reason: name);
      }
    });
  }

  testWidgets('列表滚动后新占位沿用同一条光带，单次扫光结束还原自定义颜色', (tester) async {
    final key = GlobalKey();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    const box = SkeletonBox(width: 64, height: 20, color: Color(0x99606060));
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Center(
          child: SizedBox(
            width: 320,
            height: 144,
            child: RepaintBoundary(
              key: key,
              child: Skeleton(
                repeat: false,
                child: ListView.builder(
                  controller: scroll,
                  itemCount: 50,
                  itemExtent: 48,
                  itemBuilder: (_, i) => const Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [box, box],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final samples = {
      '左': boundary.localToGlobal(const Offset(32, 24)),
      '右': boundary.localToGlobal(const Offset(288, 24)),
    };
    final initial = await _pixels(tester, boundary, samples);
    expect(initial['左'], initial['右']);
    await tester.pump(const Duration(milliseconds: 350));
    final early = await _pixels(tester, boundary, samples);
    expect(early['左'], isNot(initial['左']));
    expect(early['右'], initial['右']);
    scroll.jumpTo(960);
    await tester.pump(const Duration(milliseconds: 700));
    final late = await _pixels(tester, boundary, samples);
    expect(late['左'], initial['左']);
    expect(late['右'], isNot(initial['右']));
    await tester.pump(const Duration(milliseconds: 400));
    expect(await _pixels(tester, boundary, samples), initial);
    expect(tester.hasRunningAnimations, isFalse);
  });
}
