import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flux_ui/flux_ui_testing.dart';

import 'support.dart';

const _ink = Color(0xff234567);
final _paper = testTheme.colors.page;
const _capture = ValueKey('capture');
const _upper = Color(0xffdf6257);
const _lower = Color(0xff237f64);

// 故意用分辨率较低、上下不同色的画面，区分随视图移动和固定贴在顶栏的效果。
ui.Image _snapshot({Color upper = _upper, Color lower = _lower}) {
  final recorder = ui.PictureRecorder();
  Canvas(recorder)
    ..drawRect(const Rect.fromLTWH(0, 0, 18, 6), Paint()..color = upper)
    ..drawRect(const Rect.fromLTWH(0, 6, 18, 6), Paint()..color = lower);
  final picture = recorder.endRecording();
  try {
    return picture.toImageSync(18, 12);
  } finally {
    picture.dispose();
  }
}

Widget _preview(
  ScrollController scroll, {
  required FluxPlatformViewCapture? capture,
  Stream<void>? changes,
  double extent = 48,
  double height = 120,
  double before = 0,
  double inset = 0,
  bool underBar = false,
  VoidCallback? onTap,
}) => progressHost(
  RepaintBoundary(
    key: _capture,
    child: SizedBox(
      width: 180,
      height: 260,
      child: ColoredBox(
        color: _paper,
        child: Padding(
          padding: EdgeInsets.only(top: underBar ? 0 : 48),
          child: FluxPlatformViewRegion(
            insets: EdgeInsets.only(top: underBar ? 48 : 0),
            topBackdropExtent: extent,
            child: ListView(
              controller: scroll,
              clipBehavior: Clip.none,
              padding: EdgeInsets.only(top: underBar ? 48 : 0),
              children: [
                // 一条帖子除嵌入内容外还有正文，视频完全滑入栏下后仍在绘制。
                Column(
                  children: [
                    if (before > 0) SizedBox(height: before),
                    Padding(
                      padding: EdgeInsets.symmetric(horizontal: inset),
                      child: SizedBox(
                        height: height,
                        width: double.infinity,
                        child: RepaintBoundary(
                          child: FluxPlatformViewClip(
                            capture: capture,
                            frameChanges: changes,
                            child: GestureDetector(
                              onTap: onTap,
                              child: const ColoredBox(color: _ink),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 500),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  ),
);

Future<Color Function(int, int)> _read(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_capture),
  );
  final pixels = (await tester.runAsync<ByteData>(() async {
    final image = await boundary.toImage();
    try {
      return (await image.toByteData())!;
    } finally {
      image.dispose();
    }
  }))!;
  final width = boundary.size.width.toInt();
  return (x, y) {
    final offset = (y * width + x) * 4;
    return Color.fromARGB(
      pixels.getUint8(offset + 3),
      pixels.getUint8(offset),
      pixels.getUint8(offset + 1),
      pixels.getUint8(offset + 2),
    );
  };
}

// 一条窄带内从缓存（或底色）过渡到实时内容，任何相邻行都不能硬切。
void _expectBlend(Color Function(int, int) pixel, Color from) {
  expect(pixel(60, 30).r, closeTo(from.r, .03));
  expect(pixel(60, 39).r, closeTo((from.r + _ink.r) / 2, .06));
  for (int y = 30; y <= 48; y++) {
    final delta = pixel(60, y - 1).r - pixel(60, y).r;
    expect(delta, inInclusiveRange(-.005, .1), reason: '渐隐带第 $y 行');
  }
  expect(pixel(60, 48), _ink);
}

void main() {
  for (final variable in [false, true]) {
    testWidgets('网页缓存、实时内容与同色正文只叠一次顶栏遮色，可变半径 $variable', (tester) async {
      if (variable && !ui.ImageFilter.isShaderFilterSupported) {
        markTestSkipped('需要开启 Impeller 才能验证自定义模糊滤镜');
        return;
      }
      final program = variable
          ? await tester.runAsync(() async {
              try {
                return await BarVariableBlur.load();
              } on Exception {
                return ui.FragmentProgram.fromAsset(
                  'shaders/bar_variable_blur.frag',
                );
              }
            })
          : null;
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 400);
      addTearDown(tester.view.reset);
      final theme = FluxThemeData.standard(brightness: Brightness.dark);
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      const white = Color(0xffffffff);
      final requests = <Rect>[];
      final content = FluxPlatformViewRegion(
        insets: const EdgeInsets.only(top: 104),
        topBackdropExtent: 104,
        child: ListView(
          controller: scroll,
          padding: const EdgeInsets.fromLTRB(150, 128, 150, 0),
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  height: 240,
                  child: FluxPlatformViewClip(
                    capture: (rect, _) async {
                      requests.add(rect);
                      return _snapshot(upper: white, lower: white);
                    },
                    child: const ColoredBox(color: white),
                  ),
                ),
                const SizedBox(height: 500),
              ],
            ),
          ],
        ),
      );
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery.fromView(
            view: tester.view,
            child: FluxTheme(
              data: theme,
              child: BarBlurScope(
                program: program,
                child: RepaintBoundary(
                  key: _capture,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(color: theme.colors.page),
                      // 左侧正文与中间网页同为纯白，右侧保留页面底色作对照。
                      const Positioned.fill(
                        right: 504,
                        child: ColoredBox(color: white),
                      ),
                      content,
                      const Positioned(
                        left: 0,
                        top: 0,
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
      await tester.pump(const Duration(milliseconds: 150));
      expect(requests.single, const Rect.fromLTWH(0, 0, 300, 240));
      scroll.jumpTo(188);
      await tester.pump();
      final pixel = await _read(tester);
      if (variable) {
        expect(
          tester.layers.whereType<BarBackdropLayer>().single.variable,
          isTrue,
        );
      }
      // 覆盖原生视图裁切线、缓存交接点、栏底和向外延伸的整段。
      for (var y = 0; y <= 112; y++) {
        expect(
          pixel(300, y).r,
          closeTo(pixel(48, y).r, .018),
          reason: '网页第 $y 行',
        );
      }
      const stops = {0: .60, 28: .55, 56: .48, 84: .35, 101: .12, 112: .0};
      for (final MapEntry(key: y, value: alpha) in stops.entries) {
        final tint = theme.colors.blurTint.withValues(alpha: alpha);
        expect(
          pixel(300, y).r,
          closeTo(Color.alphaBlend(tint, white).r, .018),
          reason: '网页第 $y 行',
        );
        expect(
          pixel(552, y).r,
          closeTo(Color.alphaBlend(tint, theme.colors.page).r, .018),
          reason: '留白第 $y 行',
        );
      }
      // 完整离屏丢弃缓存，再从只有底部可见的位置返回。
      scroll.jumpTo(scroll.position.maxScrollExtent);
      await tester.pump();
      scroll.jumpTo(188);
      await tester.pump();
      final waiting = await _read(tester);
      await tester.pump(const Duration(milliseconds: 150));
      final partial = await _read(tester);
      expect(requests.last, const Rect.fromLTWH(0, 172, 300, 68));
      expect(waiting(300, 112), white);
      // 纯白网页的局部取样仍为白色。缺失部分不能在渐隐带再叠一层页面底色。
      for (final y in [84, 86, 95, 101, 104, 112]) {
        expect(
          partial(300, y).r,
          closeTo(pixel(48, y).r, .035),
          reason: '离屏返回后仅有局部取样，第 $y 行',
        );
      }
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  for (final underBar in [false, true]) {
    testWidgets('仅栏后补画随滚动移动，原生内容和点击范围不变，正文延伸 $underBar', (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      final requests = <Rect>[];
      var taps = 0;
      await tester.pumpWidget(
        _preview(
          scroll,
          underBar: underBar,
          capture: (rect, _) async {
            requests.add(rect);
            return _snapshot();
          },
          onTap: () => taps++,
        ),
      );
      await tester.pump(const Duration(milliseconds: 150));
      expect(requests, [const Rect.fromLTWH(0, 8, 180, 112)]);
      final origin = tester.getTopLeft(find.byKey(_capture));
      final view = tester.renderObject(find.byType(FluxPlatformViewClip));
      scroll.jumpTo(24);
      await tester.pump();
      var pixel = await _read(tester);
      expect(pixel(60, 22), _paper);
      expect(pixel(60, 28), _upper);
      _expectBlend(pixel, _upper);
      await tester.tapAt(origin + const Offset(60, 32));
      expect(taps, 0);
      await tester.tapAt(origin + const Offset(60, 60));
      expect(taps, 1);
      scroll.jumpTo(94);
      await tester.pump();
      pixel = await _read(tester);
      expect(pixel(60, 8), _upper);
      expect(pixel(60, 28), _lower);
      expect(pixel(60, 48), _ink);
      scroll.jumpTo(128);
      await tester.pump();
      pixel = await _read(tester);
      expect(pixel(60, 20), _lower);
      expect(pixel(60, 48), _paper);
      scroll.jumpTo(24);
      await tester.pump();
      expect((await _read(tester))(60, 28), _upper);
      expect(
        tester.renderObject(find.byType(FluxPlatformViewClip)),
        same(view),
      );
      expect(requests, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('内嵌视频两侧只在顶栏内渐变，原画和点击区域不扩张', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var taps = 0;
    await tester.pumpWidget(
      _preview(
        scroll,
        inset: 36,
        before: 40,
        capture: (_, _) async => _snapshot(),
        onTap: () => taps++,
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));
    scroll.jumpTo(104);
    await tester.pump();
    final pixel = await _read(tester);
    expect(pixel(90, 24), _upper);
    for (final left in [true, false]) {
      int x(int i) => left ? i : 179 - i;
      expect(pixel(x(0), 24), _paper);
      expect(pixel(x(24), 24).g, inExclusiveRange(_upper.g, _paper.g));
      for (int i = 1; i <= 71; i++) {
        final delta = pixel(x(i - 1), 24).g - pixel(x(i), 24).g;
        expect(delta, inInclusiveRange(-.016, .035), reason: '第 ${x(i)} 列');
      }
      expect(pixel(x(35), 58), _paper);
      expect(pixel(x(36), 58), _ink);
      // 页面留白中的补色也需要在栏底前收干净。
      for (int y = 30; y <= 48; y++) {
        final delta = pixel(x(35), y).g - pixel(x(35), y - 1).g;
        expect(delta.abs(), lessThan(.05), reason: '栏外第 $y 行');
      }
    }
    final origin = tester.getTopLeft(find.byKey(_capture));
    await tester.tapAt(origin + const Offset(32, 58));
    await tester.tapAt(origin + const Offset(44, 24));
    expect(taps, 0);
    await tester.tapAt(origin + const Offset(44, 58));
    expect(taps, 1);
    scroll.jumpTo(76);
    await tester.pump();
    final partial = await _read(tester);
    expect(partial(90, 11), _paper);
    // 顶部第一行只带少量取样色，与顶栏滤镜在网页外侧的扩散相接。
    expect(partial(90, 12).g, closeTo(.75 * _paper.g + .25 * _upper.g, .03));
    expect(partial(90, 26).g, lessThan(partial(90, 12).g));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('长网页只在越过缓存范围并停稳后更新一次小图', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final requests = <Rect>[];
    await tester.pumpWidget(
      _preview(
        scroll,
        height: 600,
        capture: (rect, _) async {
          requests.add(rect);
          return _snapshot();
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));
    expect(requests.single, const Rect.fromLTWH(0, 8, 180, 180));
    for (final offset in [80.0, 140.0, 215.0]) {
      scroll.jumpTo(offset);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(requests, hasLength(2));
    expect(requests.last, const Rect.fromLTWH(0, 223, 180, 180));
    scroll.jumpTo(80);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(requests, hasLength(3));
    expect(requests.last, const Rect.fromLTWH(0, 88, 180, 180));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('整张封面进入顶栏，停手与往返滚动不丢失上下层次', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final requests = <Rect>[];
    await tester.pumpWidget(
      _preview(
        scroll,
        before: 40,
        capture: (rect, _) async {
          requests.add(rect);
          return _snapshot();
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 150));
    for (final offset in [134.0, 104.0, 134.0]) {
      scroll.jumpTo(offset);
      await tester.pump();
      final moving = await _read(tester);
      expect(moving(60, 8), _upper);
      expect(moving(60, 28), offset == 134 ? _lower : _upper);
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump(const Duration(seconds: 2));
      final stopped = await _read(tester);
      for (var y = 0; y < 48; y++) {
        expect(stopped(60, y), moving(60, y), reason: '偏移 $offset 第 $y 行');
      }
    }
    expect(requests, [const Rect.fromLTWH(0, 0, 180, 120)]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('网页变更合并为一次补画，比较时保留整张封面，离屏后取消监听', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final changes = StreamController<void>.broadcast();
    addTearDown(changes.close);
    final requests = <(Rect, Rect?)>[];
    final refresh = Completer<ui.Image?>();
    await tester.pumpWidget(
      _preview(
        scroll,
        before: 40,
        changes: changes.stream,
        capture: (rect, previous) {
          requests.add((rect, previous));
          if (requests.length == 2) return refresh.future;
          return Future.value(requests.length == 1 ? _snapshot() : null);
        },
      ),
    );
    await tester.pump(const Duration(milliseconds: 160));
    expect(changes.hasListener, isTrue);
    const full = Rect.fromLTWH(0, 0, 180, 120);
    expect(requests.single, (full, null));
    scroll.jumpTo(104);
    await tester.pump();
    changes
      ..add(null)
      ..add(null)
      ..add(null);
    await tester.pump(const Duration(milliseconds: 150));
    expect(requests, hasLength(2));
    expect(requests.last, (const Rect.fromLTWH(0, 72, 180, 48), full));
    expect((await _read(tester))(60, 8), _upper);
    changes.add(null);
    await tester.pump();
    refresh.complete(null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(requests, hasLength(3));
    expect(requests.last.$2, full);
    expect((await _read(tester))(60, 8), _upper);
    scroll.jumpTo(260);
    await tester.pump();
    expect(changes.hasListener, isFalse);
    changes.add(null);
    await tester.pump(const Duration(seconds: 3));
    expect(requests, hasLength(3));
  });

  testWidgets('顶栏允许补画时才采样，首次加载已遮住上沿时使用可见边缘', (tester) async {
    final scroll = ScrollController(initialScrollOffset: 36);
    addTearDown(scroll.dispose);
    final requests = <Rect>[];
    Future<ui.Image?> capture(Rect rect, Rect? retained) async {
      requests.add(rect);
      return _snapshot();
    }

    await tester.pumpWidget(_preview(scroll, capture: capture, extent: 0));
    await tester.pump(const Duration(milliseconds: 160));
    expect(requests, isEmpty);
    expect((await _read(tester))(60, 30), _paper);
    await tester.pumpWidget(_preview(scroll, capture: capture, extent: 24));
    await tester.pump(const Duration(milliseconds: 160));
    expect(requests, [const Rect.fromLTWH(0, 44, 180, 76)]);
    final pixel = await _read(tester);
    expect(pixel(60, 23), _paper);
    // 只补画允许的 24dp，交接区沿用已取到的边缘色。
    expect(pixel(60, 28), _upper);
    expect(pixel(60, 36).g, lessThan(_paper.g));
    expect(pixel(60, 48), _ink);
    await tester.pumpWidget(_preview(scroll, capture: capture));
    expect((await _read(tester))(60, 20).g, closeTo(_upper.g, .025));
    await tester.pump(const Duration(seconds: 2));
    expect(requests, hasLength(1));
    scroll.jumpTo(74);
    await tester.pump();
    expect((await _read(tester))(60, 20), _upper);
    await tester.pumpWidget(_preview(scroll, capture: capture, extent: 0));
    expect((await _read(tester))(60, 30), _paper);
    expect(requests, hasLength(1));
  });

  testWidgets('滚动中合并取样，视口改变丢弃旧帧，取样失败时渐隐到底色', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final pending = Completer<ui.Image?>();
    final requests = <Rect>[];
    await tester.pumpWidget(
      _preview(
        scroll,
        capture: (rect, _) {
          requests.add(rect);
          if (requests.length == 1) return pending.future;
          throw Exception('网页暂不可读');
        },
      ),
    );
    for (final offset in [12.0, 24.0, 36.0, 48.0]) {
      scroll.jumpTo(offset);
      await tester.pump(const Duration(milliseconds: 38));
    }
    expect(requests, isEmpty);
    await tester.pump(const Duration(milliseconds: 250));
    expect(requests, [const Rect.fromLTWH(0, 56, 180, 64)]);
    scroll.jumpTo(24);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(requests, hasLength(1));
    final image = _snapshot();
    pending.complete(image);
    await tester.pump();
    expect(image.debugDisposed, isTrue);
    await tester.pump(const Duration(milliseconds: 150));
    expect(requests, hasLength(2));
    expect(requests.last, const Rect.fromLTWH(0, 32, 180, 88));
    final pixel = await _read(tester);
    expect(pixel(60, 26), _paper);
    _expectBlend(pixel, testTheme.colors.page);
    expect(tester.takeException(), isNull);
  });

  testWidgets('换页禁用或移除后，晚到的画面立即释放且不补画', (tester) async {
    final scroll = ScrollController(initialScrollOffset: 24);
    addTearDown(scroll.dispose);
    for (final remove in [false, true]) {
      final pending = Completer<ui.Image?>();
      var started = false;
      await tester.pumpWidget(
        _preview(
          scroll,
          capture: (_, _) {
            started = true;
            return pending.future;
          },
        ),
      );
      await tester.pump(const Duration(milliseconds: 160));
      expect(started, isTrue);
      await tester.pumpWidget(
        remove ? const SizedBox.shrink() : _preview(scroll, capture: null),
      );
      final image = _snapshot();
      pending.complete(image);
      await tester.pump();
      expect(image.debugDisposed, isTrue);
      if (!remove) expect((await _read(tester))(60, 30), _paper);
      expect(tester.takeException(), isNull);
    }
  });

  for (final extend in [false, true]) {
    testWidgets('原生内容不能越过顶栏，旁边的普通内容继续补画，扩展正文 $extend', (tester) async {
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        progressHost(
          RepaintBoundary(
            key: _capture,
            child: SizedBox(
              width: 240,
              height: 360,
              child: FluxScaffold(
                backgroundColor: _paper,
                extendBodyBehindAppBar: extend,
                appBar: const PreferredSize(
                  preferredSize: Size.fromHeight(56),
                  child: SizedBox(height: 56),
                ),
                body: ListView(
                  clipBehavior: Clip.none,
                  padding: EdgeInsets.only(top: extend ? 56 : 0),
                  controller: scroll,
                  children: const [
                    SizedBox(
                      height: 156,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(child: ColoredBox(color: _ink)),
                          Expanded(
                            child: FluxPlatformViewClip(
                              child: ColoredBox(color: _ink),
                            ),
                          ),
                        ],
                      ),
                    ),
                    SizedBox(height: 700),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      final view = tester.renderObject(find.byType(FluxPlatformViewClip));
      for (final delta in [24.0, 80.0, 150.0, 48.0, 0.0]) {
        scroll.jumpTo(delta);
        await tester.pump();
        final pixel = await _read(tester);
        expect(pixel(32, 55), delta == 0 ? _paper : _ink);
        expect(pixel(184, 55), _paper);
        expect(pixel(184, 56), _ink);
        expect(
          tester.renderObject(find.byType(FluxPlatformViewClip)),
          same(view),
        );
        expect(
          tester.getSize(find.byType(FluxPlatformViewClip)),
          const Size(120, 156),
        );
      }
    });
  }

  testWidgets('聊天输入条变高和整块移出时，裁切与命中区域同帧变化', (tester) async {
    var taps = 0;
    final media = RepaintBoundary(
      child: FluxPlatformViewClip(
        child: GestureDetector(
          onTap: () => taps++,
          child: const ColoredBox(color: _ink),
        ),
      ),
    );
    Future<void> show(double bottom) => tester.pumpWidget(
      progressHost(
        RepaintBoundary(
          key: _capture,
          child: SizedBox(
            width: 240,
            height: 200,
            child: ColoredBox(
              color: _paper,
              child: FluxPlatformViewRegion(
                insets: EdgeInsets.only(top: 32, bottom: bottom),
                child: media,
              ),
            ),
          ),
        ),
      ),
    );
    await show(48);
    final origin = tester.getTopLeft(find.byKey(_capture));
    expect((await _read(tester))(36, 140), _ink);
    await tester.tapAt(origin + const Offset(36, 140));
    expect(taps, 1);
    await show(80);
    final pixel = await _read(tester);
    expect(pixel(36, 31), _paper);
    expect(pixel(36, 32), _ink);
    expect(pixel(36, 119), _ink);
    expect(pixel(36, 120), _paper);
    await tester.tapAt(origin + const Offset(36, 140));
    expect(taps, 1);
    await show(180);
    expect((await _read(tester))(36, 80), _paper);
    await show(48);
    expect((await _read(tester))(36, 140), _ink);
  });
}
