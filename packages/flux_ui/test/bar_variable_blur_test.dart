import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flux_ui/flux_ui_testing.dart';

Future<ui.FragmentProgram> _load() async {
  try {
    return await BarVariableBlur.load();
  } on Exception {
    // 从组件包单独启动测试时，资源名没有包名前缀。
    return ui.FragmentProgram.fromAsset('shaders/bar_variable_blur.frag');
  }
}

// 以物理像素排布。左边固定黑白竖条，右边让细横线每帧上移半个像素。
class _ScrollingLines extends CustomPainter {
  _ScrollingLines(this.dpr, this.frame) : super(repaint: frame);

  final double dpr;
  final ValueNotifier<int> frame;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.scale(1 / dpr);
    final paint = Paint()..color = const Color(0xffffffff);
    final pixels = size * dpr;
    canvas.drawRect(Offset.zero & pixels, paint);
    paint.color = const Color(0xff000000);
    for (var x = 0.0; x < 408; x += 12) {
      canvas.drawRect(Rect.fromLTWH(x, 0, 6, pixels.height), paint);
    }
    for (var y = -frame.value / 2; y < pixels.height; y += 12) {
      canvas.drawRect(Rect.fromLTRB(456, y, pixels.width, y + 2), paint);
    }
  }

  @override
  bool shouldRepaint(_ScrollingLines oldDelegate) =>
      oldDelegate.dpr != dpr || oldDelegate.frame != frame;
}

// 独立验证整栏遮色，尤其是标题中心与原生视图叠层的局部起点。
double _expectedTint(double fraction) {
  const anchors = [
    (0.0, .60),
    (.25, .55),
    (.5, .48),
    (.75, .35),
    (.9, .12),
    (1.0, 0.0),
  ];
  for (var i = 1; i < anchors.length; i++) {
    final (x, alpha) = anchors[i];
    if (fraction <= x) {
      final (prev, value) = anchors[i - 1];
      return ui.lerpDouble(value, alpha, (fraction - prev) / (x - prev))!;
    }
  }
  return 0;
}

void main() {
  testWidgets('通知面板的标题与分段器共用一次局部取样，换到首屏分页后释放', (tester) async {
    if (!ui.ImageFilter.isShaderFilterSupported) {
      markTestSkipped('需要开启 Impeller 才能验证面板的局部合成');
      return;
    }
    tester.view.devicePixelRatio = 2.625;
    tester.view.physicalSize = const Size(1080, 2340);
    addTearDown(tester.view.reset);
    final tabs = FluxTabController(length: 2, vsync: tester);
    addTearDown(tabs.dispose);
    final program = await tester.runAsync(_load);
    late ScrollController first;
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xff111111),
        builder: (context, _) => FluxTheme(
          data: FluxThemeData.standard(brightness: Brightness.dark),
          child: BarBlurScope(
            program: program,
            child: FluxResizableSheet.scrollable(
              initialSize: 1,
              title: const Text('通知'),
              headerBottom: FluxTabBar.segmented(
                controller: tabs,
                tabs: const [
                  FluxTab(text: '全部'),
                  FluxTab(text: '回复'),
                ],
              ),
              scrollBody: (context, scroll, topInset) {
                first = scroll;
                return DirectionalTabBarView(
                  controller: tabs,
                  children: [
                    for (var i = 0; i < 2; i++)
                      ListView(
                        controller: i == 0 ? scroll : null,
                        padding: EdgeInsets.only(top: topInset),
                        children: const [SizedBox(height: 1600)],
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(BarVariableBlur), findsNothing);
    first.jumpTo(180);
    await tester.pumpAndSettle();
    expect(
      tester.layers.whereType<BarRegionLayer>().single.variableSampled,
      isTrue,
    );
    expect(
      tester.getBottomLeft(find.byType(BarVariableBlur)).dy,
      closeTo(tester.getBottomLeft(find.byType(FluxTabBar)).dy, .01),
    );
    tabs.animateTo(1);
    await tester.pumpAndSettle();
    expect(find.byType(BarVariableBlur), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('内缩的圆角面板按自身原点取样，缩放时回退并在恢复后重新接管', (tester) async {
    if (!ui.ImageFilter.isShaderFilterSupported) {
      markTestSkipped('需要开启 Impeller 才能验证面板的局部合成');
      return;
    }
    const dpr = 3.0;
    tester.view.devicePixelRatio = dpr;
    tester.view.physicalSize = const Size(390, 780) * dpr;
    addTearDown(tester.view.reset);
    final program = await tester.runAsync(_load);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final scale = ValueNotifier(1.0);
    addTearDown(scale.dispose);
    final frame = ValueNotifier(0);
    addTearDown(frame.dispose);
    final key = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: MediaQueryData.fromView(tester.view),
          child: FluxTheme(
            data: FluxThemeData.standard(brightness: Brightness.dark),
            child: BarBlurScope(
              program: program,
              child: RepaintBoundary(
                key: key,
                child: Align(
                  alignment: Alignment.center,
                  child: ValueListenableBuilder(
                    valueListenable: scale,
                    builder: (_, value, child) =>
                        Transform.scale(scale: value, child: child),
                    child: SizedBox(
                      width: 330,
                      height: 450,
                      child: FluxSheetScaffold(
                        title: '通知',
                        expandToFill: true,
                        showCloseButton: false,
                        contentPadding: EdgeInsets.zero,
                        scrollBuilder: (_, top) => ListView(
                          controller: scroll,
                          padding: EdgeInsets.only(top: top),
                          children: [
                            CustomPaint(
                              painter: _ScrollingLines(dpr, frame),
                              size: const Size(330, 1200),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    scroll.jumpTo(180);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    BarRegionLayer region() => tester.layers.whereType<BarRegionLayer>().single;
    expect(region().variableSampled, isTrue);
    final area = tester.getRect(find.byType(BarVariableBlur));
    expect(area.left, greaterThan(0));
    expect(area.top, greaterThan(0));
    expect(area.width, lessThan(390));
    expect(
      find.descendant(
        of: find.byType(BarVariableBlur),
        matching: find.byType(ClipRSuperellipse),
      ),
      findsOneWidget,
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    Future<ByteData?> capture() => tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: dpr);
      final bytes = await image.toByteData();
      image.dispose();
      return bytes!;
    });
    var data = (await capture())!;
    final width = (boundary.size.width * dpr).round();
    int pixel(double x, double y, int component) => data.getUint8(
      ((y * dpr).floor() * width + (x * dpr).floor()) * 4 + component,
    );
    int contrast(double y) {
      final values = [
        for (var i = 0; i < 48; i++) pixel(area.left + 70 + i / dpr, y, 0),
      ];
      return values.reduce(math.max) - values.reduce(math.min);
    }

    expect(contrast(area.bottom - 20), inExclusiveRange(45, 210));
    await tester.pumpAndSettle();
    data = (await capture())!;
    expect(pixel(area.left + 1, area.top + 1, 3), 0);
    expect(pixel(area.left + 70, area.top + 20, 3), 255);
    expect(contrast(area.bottom - 20), lessThan(30));
    expect(contrast(area.bottom + 12), greaterThan(220));
    scale.value = .95;
    await tester.pump();
    expect(region().sampled, isFalse);
    expect(
      tester.layers.whereType<BarBackdropLayer>().single.variable,
      isFalse,
    );
    scale.value = 1;
    await tester.pump();
    expect(region().variableSampled, isTrue);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.byType(BarVariableBlur), findsNothing);
    expect(tester.binding.hasScheduledFrame, isFalse);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  test('按可变半径缩短局部取样，覆盖矮栏、分数密度与每一行的完整采样核', () {
    for (final dpr in [1.0, 1.5, 2.0, 2.625, 2.75, 3.0, 3.5, 4.0, 5.0]) {
      for (final height in [20.0, 48.0, 56.0, 84.0, 91.25, 104.0, 162.0]) {
        final end = (height + BarVariableBlur.extensionBelow) * dpr;
        final peak = math.min(32.0, 14.0 * dpr);
        final span = math.min(end, 112 * dpr);
        final ratio = span / (56 * dpr);
        var needed = end.ceil();
        for (var y = 0; y < end; y++) {
          final t = ((end - y - .5) / span).clamp(0.0, 1.0);
          final r = t * (ratio * (1 - t) + t);
          final u = 1 - (1 - r) * (1 - r);
          final sigma = peak * u * u * (3 - 2 * u);
          needed = math.max(needed, y + 1 + (2.75 * sigma).ceil());
        }
        final rows = BarVariableBlur.sampleRows(height, dpr);
        expect(
          rows,
          inInclusiveRange(needed, needed + 3),
          reason: '$height @ $dpr',
        );
      }
    }
  });

  testWidgets('顶栏预热与回退即时切换局部取样高度，固定核保留完整余量', (tester) async {
    if (!ui.ImageFilter.isShaderFilterSupported) {
      markTestSkipped('需要开启 Impeller 才能验证局部取样');
      return;
    }
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(1170, 2532);
    addTearDown(tester.view.reset);
    final program = await tester.runAsync(_load);
    final scroll = ScrollController(initialScrollOffset: 120);
    addTearDown(scroll.dispose);
    for (final active in [false, true, false]) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData.fromView(
              tester.view,
            ).copyWith(padding: const EdgeInsets.only(top: 28)),
            child: FluxTheme(
              data: FluxThemeData.standard(brightness: Brightness.dark),
              child: BarBlurScope(
                program: active ? program : null,
                child: FluxScaffold(
                  appBar: const FluxPageBar(
                    title: Text('标题'),
                    backgroundMode: FluxBarBackground.blur,
                  ),
                  scrollBody: (top) => ListView(
                    controller: scroll,
                    padding: EdgeInsets.only(top: top),
                    children: const [SizedBox(height: 1800)],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final layer = tester.layers.whereType<BarRegionLayer>().single;
      expect(layer.sampled, isTrue);
      expect(layer.variableSampled, active);
      expect(layer.sample.height * 3, active ? 279 : 372);
    }
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final variable in [false, true]) {
    testWidgets('暗线滚过屏幕首行不闪，栏底提前透色，可变半径 $variable', (tester) async {
      if (variable && !ui.ImageFilter.isShaderFilterSupported) {
        markTestSkipped('需要开启 Impeller 才能验证自定义模糊滤镜');
        return;
      }
      const dpr = 3.0;
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = const Size(320, 180) * dpr;
      addTearDown(tester.view.reset);
      final key = GlobalKey();
      final program = variable ? await tester.runAsync(_load) : null;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData.fromView(tester.view),
            child: FluxTheme(
              data: FluxThemeData.standard(brightness: Brightness.dark),
              child: BarBlurScope(
                program: program,
                child: RepaintBoundary(
                  key: key,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      const ColoredBox(color: Color(0xffffffff)),
                      // 左右两条等宽暗线分别贴顶和离开首行一个物理像素。
                      for (final i in [0, 1])
                        Positioned(
                          left: i * 160.0,
                          width: 160,
                          height: 3,
                          top: i / dpr,
                          child: const ColoredBox(color: Color(0xff141416)),
                        ),
                      // 等宽细条贯穿渐隐段。相邻黑白条的对比度只应逐渐恢复，
                      // 遮色变浅不代表模糊仍然有效。
                      for (var x = 120; x < 200; x += 4)
                        Positioned(
                          left: x.toDouble(),
                          width: 2,
                          top: 48,
                          bottom: 0,
                          child: const ColoredBox(color: Color(0xff000000)),
                        ),
                      const Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: 104,
                        child: FluxBarSurface(
                          mode: FluxBarBackground.blur,
                          child: SizedBox.expand(),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: dpr);
        try {
          final bytes = (await image.toByteData())!;
          int red(int x, int y) => bytes.getUint8(4 * (y * image.width + x));
          for (final y in [0, 6, 15, 30, 45]) {
            expect(red(240, y), closeTo(red(720, y), 3), reason: '首屏第 $y 行');
          }
          expect(red(240, 252), greaterThan(red(240, 210) + 8));
          expect(red(240, 252), lessThan(red(240, 292)));
          int contrast(int y) => red(489, y) - red(483, y);
          const edge = 312; // 104 dp，三倍屏。
          final end = edge + (BarVariableBlur.extensionBelow * dpr).round();
          expect(contrast(edge - 12), inInclusiveRange(40, 100));
          expect(contrast(edge), inInclusiveRange(110, 175));
          expect(contrast(end), closeTo(255, 1));
          for (var y = edge - 24; y <= end; y++) {
            expect(
              contrast(y) - contrast(y - 1),
              inInclusiveRange(-3, 16),
              reason: '第 $y 行不应有突然变暗或变清晰的横带',
            );
          }
        } finally {
          image.dispose();
        }
      });
    });
  }
  testWidgets('奇数宽度下逐行恢复对比度，细线半像素滚动时没有横带', (tester) async {
    if (!ui.ImageFilter.isShaderFilterSupported) {
      markTestSkipped('需要开启 Impeller 才能验证自定义模糊滤镜');
      return;
    }
    const dpr = 2.625;
    const height = 104.0;
    const width = 328.0;
    tester.view.devicePixelRatio = dpr;
    tester.view.physicalSize = const Size(width, 160) * dpr;
    addTearDown(tester.view.reset);
    final program = await tester.runAsync(_load);
    final frame = ValueNotifier(0);
    addTearDown(frame.dispose);
    final key = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: MediaQuery(
          data: MediaQueryData.fromView(tester.view),
          child: FluxTheme(
            data: FluxThemeData.standard(brightness: Brightness.dark),
            child: RepaintBoundary(
              key: key,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  CustomPaint(painter: _ScrollingLines(dpr, frame)),
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    height: height,
                    child: BarVariableBlur(
                      height: height,
                      width: width,
                      program: program!,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    final end = ((height + BarVariableBlur.extensionBelow) * dpr).ceil();
    final rows = <List<int>>[];
    for (var step = 0; step <= 8; step++) {
      frame.value = step;
      await tester.pump();
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: dpr);
        try {
          expect(image.width, 861);
          final bytes = (await image.toByteData())!;
          int red(int x, int y) => bytes.getUint8(4 * (y * image.width + x));
          if (step == 0) {
            int contrast(int y) => red(189, y) - red(183, y);
            expect(contrast(0), closeTo(0, 3));
            expect(contrast(end), closeTo(255, 1));
            for (var y = 1; y <= end; y++) {
              expect(
                contrast(y) - contrast(y - 1),
                inInclusiveRange(-3, 16),
                reason: '第 $y 行的黑白竖条对比度突变',
              );
            }
          }
          rows.add([for (var y = 0; y <= end + 12; y++) red(660, y)]);
        } finally {
          image.dispose();
        }
      });
    }
    // 固定屏幕位置的滤镜应对前后两帧的等权混合保持线性。先在栏外
    // 验证确实发生了移动，再逐行检查栏内，避免静态截图也能通过。
    final line = (end / 12).ceil() * 12;
    expect(rows.first[line], closeTo(0, 1));
    expect(rows.last[line], closeTo(255, 1));
    final edge = (height * dpr / 12).ceil() * 12;
    expect(
      rows.last[edge] - rows.first[edge],
      greaterThan(80),
      reason: '栏底必须跟随内容移动',
    );
    for (var i = 1; i < rows.length; i += 2) {
      for (var y = 0; y <= end; y++) {
        final mid = (rows[i - 1][y] + rows[i + 1][y]) / 2;
        expect(rows[i][y], closeTo(mid, 3), reason: '第 $i 帧第 $y 行出现亮度跳变');
      }
    }
  });

  testWidgets('原生视图局部叠层从不同高度开始时，遮色仍在同一行退尽', (tester) async {
    if (!ui.ImageFilter.isShaderFilterSupported) {
      markTestSkipped('需要开启 Impeller 才能验证自定义模糊滤镜');
      return;
    }
    const dpr = 2.0;
    const height = 104.0;
    const end = height + BarVariableBlur.extensionBelow;
    tester.view.devicePixelRatio = dpr;
    tester.view.physicalSize = const Size(368, 124) * dpr;
    addTearDown(tester.view.reset);
    final program = await tester.runAsync(_load);
    final key = GlobalKey();
    // 普通混合合成会把与原生视图相交的部分平移到局部画布原点。
    // 模拟这块透明叠层，保留顶栏的原始约束，只改变画布位置。
    for (final top in [0.0, 35.0, 80.0, 98.0]) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery.fromView(
            view: tester.view,
            child: FluxTheme(
              data: FluxThemeData.standard(brightness: Brightness.dark),
              child: RepaintBoundary(
                key: key,
                child: Stack(
                  children: [
                    Positioned(
                      left: -16,
                      top: -top,
                      width: 400,
                      height: height,
                      child: BarVariableBlur(
                        width: 400,
                        height: height,
                        program: program!,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(key),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: dpr);
        try {
          final bytes = (await image.toByteData())!;
          final last = ((end - top) * dpr).round();
          for (int y = 0; y <= last; y++) {
            final expected = 255 * _expectedTint((top + (y + .5) / dpr) / end);
            final a = bytes.getUint8((y * image.width + 80) * 4 + 3);
            expect(a, closeTo(expected, 3), reason: '起点 $top，第 $y 行');
          }
        } finally {
          image.dispose();
        }
      });
    }
  });

  for (final dpr in [2.0, 2.625, 3.0]) {
    testWidgets('渐隐段保留原生叠层的透明度和正文亮度，像素比 $dpr', (tester) async {
      if (!ui.ImageFilter.isShaderFilterSupported) {
        markTestSkipped('需要开启 Impeller 才能验证自定义模糊滤镜');
        return;
      }
      final program = await tester.runAsync(_load);
      const width = 320.0;
      const height = 104.0;
      tester.view.devicePixelRatio = dpr;
      tester.view.physicalSize = const Size(width, 184) * dpr;
      addTearDown(tester.view.reset);
      final theme = FluxThemeData.standard(brightness: Brightness.dark);
      const frame = ValueKey('frame');
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData.fromView(tester.view),
            child: FluxTheme(
              data: theme,
              child: RepaintBoundary(
                key: frame,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    // 左侧模拟独立合成层的透明窗口，右侧模拟不透明的正文。
                    const Positioned.fill(
                      left: 120,
                      child: ColoredBox(color: Color(0xffffffff)),
                    ),
                    // 黑底上的细亮线模拟滑杆手柄，靠近栏底时应能逐渐看清轮廓。
                    const Positioned.fill(
                      left: 120,
                      right: width - 180,
                      child: ColoredBox(color: Color(0xff000000)),
                    ),
                    const Positioned.fill(
                      left: 148,
                      right: width - 152,
                      child: ColoredBox(color: Color(0xffffffff)),
                    ),
                    // 竖条沿高度不变，能分辨两种卷积的交界是否多出水平亮线。
                    const Positioned.fill(
                      left: 210,
                      right: width - 228,
                      child: ColoredBox(color: Color(0xff000000)),
                    ),
                    Positioned(
                      left: 0,
                      right: 0,
                      top: 0,
                      height: height,
                      child: BarVariableBlur(
                        height: height,
                        width: width,
                        program: program!,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(frame),
      );
      await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: dpr);
        try {
          final pixels = (await image.toByteData())!;
          final left = (24 * dpr).round();
          final right = image.width - left;
          final start = (height - BarVariableBlur.fadeAbove) * dpr;
          final end = (height + BarVariableBlur.extensionBelow) * dpr;
          final red = theme.colors.blurTint.r;
          for (final x in [209, 213, 219, 225, 229]) {
            final seam = start.round() * image.width + (x * dpr).floor();
            // 渐变对相邻像素交错抖动，按水平方向的平均亮度判断整行跳变。
            double sample(int dy) {
              final row = seam + dy * image.width;
              var sum = 0;
              for (var dx = -4; dx < 4; dx++) {
                sum += pixels.getUint8(4 * (row + dx));
              }
              return sum / 8;
            }

            final slope = (sample(3) - sample(-4)) / 7;
            expect(
              sample(0) - sample(-1),
              closeTo(slope, 1),
              reason: '竖条第 $x 列在交界处应当连续',
            );
          }
          // 附近两条细线仍可分辨，但栏底不能提早混回一条锐利的原图边。
          final edge =
              (height * dpr).round() * image.width + (210 * dpr).round();
          final jump =
              pixels.getUint8(4 * (edge - 1)) - pixels.getUint8(4 * edge);
          expect(jump, inInclusiveRange(15, 75), reason: '栏底竖条边缘应保留小半径模糊');
          final row = ((height - 2) * dpr).floor() * image.width;
          int level(int x) => pixels.getUint8((row + (x * dpr).floor()) * 4);
          expect(
            level(151) - level(153),
            greaterThan(90),
            reason: '手柄在栏下沿仍需保留边界',
          );
          for (int y = 0; y < end; y++) {
            final offset = y * image.width;
            final shade = _expectedTint((y + .5) / end);
            final alpha = pixels.getUint8(4 * (offset + left) + 3);
            final light = pixels.getUint8(4 * (offset + right));
            expect(alpha, closeTo(255 * shade, 6), reason: '透明区第 $y 行');
            expect(
              light,
              closeTo(255 * (1 - shade * (1 - red)), 6),
              reason: '正文第 $y 行',
            );
          }
        } finally {
          image.dispose();
        }
      });
    });
  }
}
