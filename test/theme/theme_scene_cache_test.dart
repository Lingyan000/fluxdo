import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/theme/scene/theme_scene.dart';
import 'package:fluxdo/widgets/common/theme_scene_background.dart';
import 'package:material_ui/material_ui.dart';

class _BandCanvas extends TestRecordingCanvas {
  _BandCanvas([this.clip = Rect.largest]);

  final Rect clip;

  @override
  Rect getLocalClipBounds() => clip;
}

ThemeScenePainter _painter({
  ThemeScene scene = ThemeScene.cumulus,
  ThemeSceneView view = ThemeSceneView.home,
  double ratio = 2,
  double top = 32,
  double? master,
  double leading = 0,
  bool dark = false,
  Color surface = const Color(0xffeef7ff),
}) => ThemeScenePainter(
  scene: scene,
  surface: surface,
  dark: dark,
  top: top,
  view: view,
  devicePixelRatio: ratio,
  masterEnd: master,
  leading: leading,
);

ui.Image _draw(ThemeScenePainter painter, {double width = 390}) {
  final canvas = _BandCanvas();
  painter.paint(canvas, Size(width, painter.top + ThemeScenePainter.height));
  final draw = canvas.invocations.single.invocation;
  expect(draw.memberName, #drawImageRect);
  return draw.positionalArguments.first as ui.Image;
}

void main() {
  testWidgets('首页滚动改变吸顶高度时，路由和遮挡层只生成一幅原分辨率顶栏', (tester) async {
    tester.view.devicePixelRatio = 3;
    tester.view.physicalSize = const Size(1200, 2608);
    tester.view.viewPadding = const FakeViewPadding(top: 144);
    addTearDown(tester.view.reset);
    final created = <ui.Image>[];
    final original = ui.Image.onCreate;
    ui.Image.onCreate = (image) {
      original?.call(image);
      if (image.width == 1200) created.add(image);
    };
    addTearDown(() => ui.Image.onCreate = original);
    addTearDown(tester.binding.handleMemoryPressure);

    for (final height in [144.0, 120.0, 96.0, 132.0]) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: PageBackgroundScope(
            transparentContent: false,
            backgroundBuilder: (_) => const ThemeSceneBackground(
              scene: ThemeScene.cumulus,
              scheme: ColorScheme.light(),
            ),
            child: HomeSceneScope(
              active: true,
              child: RoutePageBackground(
                child: Align(
                  alignment: Alignment.topCenter,
                  child: SizedBox(height: height, child: const PageBackdrop()),
                ),
              ),
            ),
          ),
        ),
      );
      expect(created, hasLength(1));
      expect(created.single.height, 360);
    }
    tester.binding.handleMemoryPressure();
    expect(created.single.debugDisposed, isTrue);
  });

  testWidgets('日常与节日分别复用同一画面，构图、明暗、密度和分栏变更及时换图', (tester) async {
    addTearDown(tester.binding.handleMemoryPressure);
    for (final scene in ThemeScene.values) {
      final home = _draw(_painter(scene: scene));
      final panorama = _draw(
        _painter(scene: scene, view: ThemeSceneView.panorama),
      );
      expect(panorama, isNot(same(home)));
      expect(_draw(_painter(scene: scene)), same(home));
      expect(
        _draw(_painter(scene: scene, view: ThemeSceneView.panorama)),
        same(panorama),
      );
    }

    final base = _painter();
    final original = _draw(base);
    expect(base.shouldRepaint(_painter()), isFalse);
    for (final changed in [
      _painter(scene: ThemeScene.galaxy),
      _painter(dark: true),
      _painter(surface: const Color(0xff222222)),
      _painter(master: 300),
      _painter(leading: 60),
      _painter(top: 33),
      _painter(ratio: 2.625),
    ]) {
      expect(changed.shouldRepaint(base), isTrue);
      expect(_draw(changed), isNot(same(original)));
    }
    expect(_draw(base, width: 391), isNot(same(original)));
    expect(_draw(_painter(ratio: 2.625)).width, 1024);
    expect(_draw(base), same(original));
  });

  testWidgets('底栏无需画顶栏，缩略图只缓存可见高度，淘汰后可重新绘制', (tester) async {
    addTearDown(tester.binding.handleMemoryPressure);
    final clipped = _BandCanvas(const Rect.fromLTWH(0, 700, 390, 56));
    final painter = _painter();
    painter.paint(clipped, const Size(390, 104));
    expect(clipped.invocations, isEmpty);
    final thumb = _painter(view: ThemeSceneView.thumbnail, top: 0);
    expect(_draw(thumb, width: 65).height, 24);

    final old = _draw(painter);
    for (var i = 0; i < 16; i++) {
      _draw(painter, width: 400.0 + i);
    }
    expect(old.debugDisposed, isTrue);
    final current = _draw(painter);
    expect(current.debugDisposed, isFalse);
    tester.binding.handleMemoryPressure();
    expect(current.debugDisposed, isTrue);
    expect(_draw(painter).debugDisposed, isFalse);
  });

  testWidgets('分数像素密度下完整取样顶栏末行，保持原始缩放比例', (tester) async {
    addTearDown(tester.binding.handleMemoryPressure);
    const ratio = 2.7;
    final canvas = _BandCanvas();
    _painter(ratio: ratio).paint(canvas, const Size(400, 104));
    final args = canvas.invocations.single.invocation.positionalArguments;
    final src = args[1] as Rect;
    final dst = args[2] as Rect;
    expect(src, const Rect.fromLTWH(0, 0, 1080, 281));
    expect(dst.size * ratio, src.size);
  });

  testWidgets('超大画布直接绘制，窗口缩放按像素预算优先淘汰久未使用的图片', (tester) async {
    addTearDown(tester.binding.handleMemoryPressure);
    final painter = _painter(ratio: 3);
    final first = _draw(painter, width: 900);
    final second = _draw(painter, width: 901);
    _draw(painter, width: 902);
    expect(_draw(painter, width: 900), same(first));
    _draw(painter, width: 903);
    expect(second.debugDisposed, isTrue);
    expect(first.debugDisposed, isFalse);

    final wide = _BandCanvas();
    painter.paint(wide, const Size(4000, 104));
    final calls = wide.invocations.map((call) => call.invocation.memberName);
    expect(calls, contains(#drawPath));
    expect(calls, isNot(contains(#drawImageRect)));
    expect(_draw(painter, width: 900), same(first));
  });
}
