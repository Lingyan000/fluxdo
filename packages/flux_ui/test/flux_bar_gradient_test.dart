import 'dart:ui' as ui;

import 'package:flux_ui/flux_ui.dart';
import 'package:flux_ui/src/bar_region.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Widget _host(Widget child, {bool highContrast = false}) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: MediaQueryData(
      size: const Size(800, 600),
      highContrast: highContrast,
    ),
    child: FluxTheme(
      data: testTheme,
      child: BlurSettingsScope(
        settings: const BlurSettings(enabled: false),
        child: FluxBarTheme(
          data: const FluxBarStyle(backgroundMode: FluxBarBackground.gradient),
          child: child,
        ),
      ),
    ),
  ),
);

final _mask = find.byWidgetPredicate(
  (w) => w is CustomPaint && w.painter is BarGradientMask,
);
final _line = find.byWidgetPredicate(
  (w) =>
      w is DecoratedBox &&
      w.decoration is BoxDecoration &&
      (w.decoration as BoxDecoration).border != null,
);

void main() {
  testWidgets('倒序列表首次铺到栏后和回顶时，实色与模糊之间不透出清晰正文', (tester) async {
    final under = ValueNotifier(false);
    addTearDown(under.dispose);
    final key = GlobalKey();
    await tester.pumpWidget(
      progressHost(
        RepaintBoundary(
          key: key,
          child: SizedBox(
            width: 120,
            height: 100,
            child: Stack(
              children: [
                Row(
                  children: [
                    for (var i = 0; i < 30; i++)
                      ColoredBox(
                        color: i.isEven
                            ? testTheme.colors.foreground
                            : testTheme.colors.surface,
                        child: const SizedBox(width: 4, height: 100),
                      ),
                  ],
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: under,
                  builder: (context, active, _) => FluxBarSurface(
                    mode: FluxBarBackground.blur,
                    scrolledUnder: active,
                    fadeBottom: true,
                    child: const SizedBox(width: 120, height: 72),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    final target =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    for (final active in [true, false]) {
      under.value = active;
      for (final ms in [0, 25, 25, 25, 25]) {
        await tester.pump(Duration(milliseconds: ms));
        await tester.runAsync(() async {
          final image = await target.toImage();
          final data = (await image.toByteData())!;
          image.dispose();
          int contrast(int y) {
            final i = (y * 120 + 58) * 4;
            return (data.getUint8(i) - data.getUint8(i + 16)).abs();
          }

          expect(contrast(92), greaterThan(150));
          expect(contrast(24), lessThan(10), reason: '栏后出现原文，进入=$active');
        });
      }
    }
  });

  testWidgets('回顶从当前进度淡出，反向接续，不重建正文或影响前景', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var builds = 0;
    Future<void> show({bool reduced = false}) => tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: MediaQueryData.fromView(
            tester.view,
          ).copyWith(reduceMotion: reduced),
          child: FluxTheme(
            data: testTheme,
            child: FluxScaffold(
              appBar: const FluxPageBar(title: Text('标题')),
              scrollBody: (top) {
                builds++;
                return ListView(
                  controller: scroll,
                  padding: EdgeInsets.only(top: top),
                  children: const [SizedBox(height: 1200)],
                );
              },
            ),
          ),
        ),
      ),
    );
    final filter = find.byType(BarGradientBackdrop);
    double opacity() => tester.widget<BarGradientBackdrop>(filter).opacity;
    await show();
    await tester.pumpAndSettle();
    final count = builds;
    final title = tester.element(find.text('标题'));
    expect(filter, findsNothing);
    scroll.jumpTo(80);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(opacity(), closeTo(.5, .01));
    scroll.jumpTo(0);
    await tester.pump();
    expect(opacity(), closeTo(.5, .01));
    await tester.pump(const Duration(milliseconds: 50));
    expect(opacity(), closeTo(.25, .01));
    scroll.jumpTo(120);
    await tester.pump();
    expect(opacity(), closeTo(.25, .01));
    await tester.pumpAndSettle();
    expect(opacity(), 1);
    expect(tester.element(find.text('标题')), same(title));
    expect(builds, count);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(filter, findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
    await show(reduced: true);
    scroll.jumpTo(100);
    await tester.pump();
    expect(opacity(), 1);
    scroll.jumpTo(0);
    await tester.pump();
    expect(filter, findsNothing);
  });

  test('遮罩下缘按固定高度连续淡出，状态栏和分段器只延长上方遮挡', () async {
    Future<List<int>> alpha(int height) async {
      final recorder = ui.PictureRecorder();
      BarGradientMask(
        testTheme.colors.surface,
      ).paint(Canvas(recorder), Size(1, height.toDouble()));
      final picture = recorder.endRecording();
      final image = await picture.toImage(1, height);
      final pixels = (await image.toByteData())!;
      image.dispose();
      picture.dispose();
      return [for (var y = 0; y < height; y++) pixels.getUint8(y * 4 + 3)];
    }

    final single = await alpha(66);
    final tall = await alpha(142);
    expect(tall.sublist(tall.length - single.length), single);
    expect(single.first, closeTo(230, 1));
    expect(single[19], single.first);
    expect(single[42], closeTo(120, 3));
    expect(single.last, lessThanOrEqualTo(1));
    for (var i = 1; i < single.length; i++) {
      expect(single[i - 1] - single[i], inInclusiveRange(0, 11));
    }
  });

  for (final bar in <PreferredSizeWidget>[
    const FluxPageBar(title: Text('标题')),
    const FluxAppBar(title: Text('标题'), dividerOnScroll: true),
  ]) {
    testWidgets('${bar.runtimeType} 只在滚动后显示遮罩，不依赖模糊，也不挡住下缘点击', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      var taps = 0;
      await tester.pumpWidget(
        _host(
          FluxScaffold(
            appBar: bar,
            scrollBody: (top) => ListView(
              controller: controller,
              padding: EdgeInsets.only(top: top),
              children: [
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => taps++,
                  child: const SizedBox(height: 1000),
                ),
              ],
            ),
          ),
        ),
      );
      final initial = tester.getRect(find.byWidget(bar));
      expect(_mask, findsNothing);
      expect(tester.getTopLeft(find.byType(ListView)).dy, 0);
      controller.jumpTo(80);
      await tester.pumpAndSettle();
      expect(_mask, findsOneWidget);
      expect(tester.getBottomLeft(_mask).dy, initial.bottom + 10);
      expect(_line, findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(
        FluxBarSurface.blurActiveOf(tester.element(find.text('标题'))),
        isFalse,
      );
      await tester.tapAt(initial.centerLeft + const Offset(60, 0));
      expect(taps, 0, reason: '栏内空白不能点到被挡住的列表项');
      await tester.tapAt(initial.bottomCenter + const Offset(0, 3));
      expect(taps, 1);
      controller.jumpTo(0);
      await tester.pumpAndSettle();
      expect(_mask, findsNothing);
      expect(tester.getRect(find.byWidget(bar)), initial);
    });
  }

  testWidgets('吸顶阅读栏的遮罩在高对比度下退回实色和分隔线', (tester) async {
    for (final contrast in [false, true]) {
      await tester.pumpWidget(
        _host(
          const FluxScaffold(
            appBar: FluxPageBar(
              mode: FluxPageBarMode.pinned,
              title: Text('标题'),
            ),
          ),
          highContrast: contrast,
        ),
      );
      expect(_mask, contrast ? findsNothing : findsOneWidget);
      expect(_line, contrast ? findsOneWidget : findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);
    }
  });

  testWidgets('弹框渐变遮罩沿用上角裁切，拖柄和标题不参与淡出', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _host(
        FluxSheetScaffold(
          title: '标题',
          showCloseButton: false,
          headerBackground: FluxBarBackground.gradient,
          scrollBuilder: (_, top) => ListView(
            controller: controller,
            padding: EdgeInsets.only(top: top),
            children: const [SizedBox(height: 1600)],
          ),
        ),
      ),
    );
    final title = find.text('标题');
    final rect = tester.getRect(title);
    expect(_mask, findsNothing);
    controller.jumpTo(90);
    await tester.pumpAndSettle();
    expect(_mask, findsOneWidget);
    expect(
      find.ancestor(of: _mask, matching: find.byType(ClipRSuperellipse)),
      findsWidgets,
    );
    expect(tester.getRect(title), rect);
    expect(find.byType(BackdropFilter), findsNothing);
  });
}
