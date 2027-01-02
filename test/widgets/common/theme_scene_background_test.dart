import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/theme/festival_calendar.dart';
import 'package:fluxdo/theme/scene/theme_scene.dart'
    show ThemeScenePainter, ThemeSceneView;
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/paper_texture.dart';
import 'package:fluxdo/widgets/common/theme_scene_background.dart';
import 'package:fluxdo/widgets/layout/draggable_divider.dart';
import 'package:fluxdo/widgets/layout/master_detail_layout.dart';

const _frame = ValueKey('frame');

Future<Uint32List> _capture(
  WidgetTester tester,
  Widget child,
  Size size, {
  double inset = 0,
}) async {
  tester.view.physicalSize = size;
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: MediaQuery(
        data: MediaQueryData(
          size: size,
          viewPadding: EdgeInsets.only(top: inset),
        ),
        child: RepaintBoundary(key: _frame, child: child),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return _pixels(tester);
}

Future<Uint32List> _pixels(WidgetTester tester) async {
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_frame),
  );
  return (await tester.runAsync(() async {
    final image = await boundary.toImage();
    try {
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      return Uint32List.view(
        bytes!.buffer,
        bytes.offsetInBytes,
        image.width * image.height,
      );
    } finally {
      image.dispose();
    }
  }))!;
}

void main() {
  test('内置日常纹理及节日日历与顶栏场景一一对应', () {
    final festivals = FestivalCalendar.parse(
      File(FestivalCalendar.assetPath).readAsStringSync(),
    );
    expect(
      ThemeScene.festivals.keys,
      unorderedEquals(festivals.map((f) => f.id)),
    );
    expect(
      TextureStyle.values.map((t) => t.scene).whereType<ThemeScene>(),
      unorderedEquals(ThemeScene.values.where((s) => !s.isFestival)),
    );
  });

  testWidgets('纸张和胶片在同一背景上切换时复用各自的纹理', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const size = Size(100, 100);
    for (final brightness in Brightness.values) {
      final theme = FluxThemeData.standard(brightness: brightness);
      Future<Uint32List> capture(bool grain) async {
        final image = await tester.runAsync(
          () => PaperTexture.obtain(brightness, grain: grain),
        );
        expect(image, isNotNull);
        expect(PaperTexture.cached(brightness, grain: grain), same(image));
        return _capture(
          tester,
          FluxTheme(
            data: theme,
            child: PaperBackground(
              color: theme.colorScheme.surface,
              grain: grain,
            ),
          ),
          size,
        );
      }

      final paper = await capture(false);
      final film = await capture(true);
      expect(film.toSet().length, greaterThan(1));
      expect(listEquals(paper, film), isFalse);
      expect(listEquals(await capture(false), paper), isTrue);
    }
  });

  testWidgets('每种明暗场景均有独立静态顶栏，安全区以下的正文和底部保持原色', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const size = Size(390, 170);
    const top = 32.0;
    for (final scheme in [
      FluxPalette.light,
      FluxPalette.dark,
    ]) {
      final plain = await _capture(
        tester,
        ColoredBox(color: scheme.surface),
        size,
      );
      final results = <Uint32List>[];
      for (final scene in ThemeScene.values) {
        for (final home in [true, false]) {
          final label = '${scene.name} 首页=$home ${scheme.brightness}';
          final pixels = await _capture(
            tester,
            PageBackgroundScope(
              transparentContent: false,
              backgroundBuilder: (_) =>
                  ThemeSceneBackground(scene: scene, scheme: scheme),
              child: HomeSceneScope(
                active: home,
                child: const RoutePageBackground(child: SizedBox.expand()),
              ),
            ),
            size,
            inset: top,
          );
          final start =
              (top + ThemeScenePainter.height).toInt() * size.width.toInt();
          expect(
            pixels.skip(start).every((pixel) => pixel == plain.first),
            isTrue,
            reason: label,
          );
          expect(
            pixels.take(start).any((pixel) => pixel != plain.first),
            isTrue,
            reason: label,
          );
          expect(
            results.any((previous) => listEquals(previous, pixels)),
            isFalse,
            reason: label,
          );
          results.add(pixels);
          expect(find.byType(Image), findsNothing);
          expect(tester.binding.transientCallbackCount, 0);
        }
      }
    }
  });

  testWidgets('桌面首页缩窄时侧栏下的路由背景与标题栏仍共用原画', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(500, 720);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppWindow(
        builder: (_, child) => PageBackgroundScope(
          transparentContent: false,
          backgroundBuilder: (_) => ThemeSceneBackground(
            scene: ThemeScene.winter,
            scheme: FluxPalette.light,
          ),
          child: child!,
        ),
        // AppWindow 的页面路由已经提供了一层 RoutePageBackground。
        home: const HomeSceneScope(active: true, child: PageBackdrop()),
      ),
    );
    final views = tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<ThemeScenePainter>()
        .map((p) => p.view);
    expect(views, [ThemeSceneView.home, ThemeSceneView.home]);
  });

  testWidgets('缩略图按自身宽度缩放，不沿用窗口的安全区或分栏', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final size in [const Size(60, 108), const Size(200, 56)]) {
      final pixels = await _capture(
        tester,
        ThemeSceneLayout(
          width: 1200,
          masterWidth: 400,
          child: ThemeSceneBackground(
            scene: ThemeScene.cumulus,
            scheme: FluxPalette.dark,
            thumbnail: true,
          ),
        ),
        size,
        inset: 44,
      );
      final end =
          (size.width * ThemeScenePainter.height / 390).ceil() *
          size.width.toInt();
      expect(pixels.take(end).any((v) => v != pixels.last), isTrue);
      expect(pixels.skip(end).every((v) => v == pixels.last), isTrue);
    }
  });

  testWidgets('桌面插画顶栏在拖动分隔线前后均与整幅画面对齐', (tester) async {
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const size = Size(1360, 144);
    const rail = 62.0;
    const master = ValueKey('master');
    for (final scene in [
      ThemeScene.galaxy,
      ThemeScene.cumulus,
      ThemeScene.winter,
    ]) {
      final theme = FluxThemeData.standard(
        brightness: scene == ThemeScene.galaxy
            ? Brightness.dark
            : Brightness.light,
        platform: TargetPlatform.windows,
      );
      Widget sky(BuildContext _) =>
          ThemeSceneBackground(scene: scene, scheme: theme.colorScheme);
      final before = await _capture(
        tester,
        FluxAdaptiveScope(
          platform: TargetPlatform.windows,
          input: FluxInput.desktop,
          child: FluxTheme(
            data: theme,
            child: PageBackgroundScope(
              transparentContent: false,
              backgroundBuilder: sky,
              child: Overlay.wrap(
                child: const RoutePageBackground(
                  child: FluxPageBarScene(
                    enabled: true,
                    child: Padding(
                      padding: EdgeInsets.only(left: rail),
                      child: MasterDetailLayout(
                        masterWidth: 320,
                        showBothPanes: true,
                        showDivider: false,
                        animatePanes: false,
                        master: FluxScaffold(
                          key: master,
                          appBar: FluxPageBar(
                            automaticallyImplyLeading: false,
                            backgroundMode: FluxBarBackground.solid,
                          ),
                        ),
                        detail: RoutePageBackground(
                          child: FluxScaffold(
                            appBar: FluxPageBar(
                              automaticallyImplyLeading: false,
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
        ),
        size,
      );
      final start = tester.getSize(find.byKey(master)).width;
      await tester.drag(
        find.byType(DraggableDivider),
        const Offset(48, 0),
      );
      await tester.pumpAndSettle();
      final end = tester.getSize(find.byKey(master)).width;
      expect(end, greaterThan(start));
      final after = await _pixels(tester);
      for (final (width, pixels) in [(start, before), (end, after)]) {
        final reference = await _capture(
          tester,
          ThemeSceneLayout(
            width: size.width - rail,
            masterWidth: width,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Builder(builder: sky),
                Positioned(
                  top: 0,
                  left: 0,
                  right: 0,
                  height: FluxPageBar.standardHeight,
                  child: ColoredBox(
                    color: theme.colorScheme.surface.withValues(alpha: .22),
                  ),
                ),
              ],
            ),
          ),
          size,
        );
        var changed = 0;
        for (var y = 0; y < FluxPageBar.standardHeight; y++) {
          for (var x = rail.toInt(); x < size.width; x++) {
            final i = y * size.width.toInt() + x;
            if (pixels[i] != reference[i]) changed++;
          }
        }
        expect(
          changed,
          lessThan(size.width * FluxPageBar.standardHeight * .002),
          reason: '${scene.name} @ $width',
        );
      }
    }
  });

  testWidgets('右栏路由和吸顶遮挡层与整页顶栏对齐，宽屏不重复主景', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final (width, master) in [
      (1144.0, 390.0),
      (1920.0, 524.0),
      (3440.0, 860.0),
    ]) {
      final size = Size(width, 128);
      for (final scene in ThemeScene.values) {
        Widget sky(BuildContext _) => ThemeSceneBackground(
          scene: scene,
          scheme: FluxPalette.dark,
        );
        final reference = await _capture(
          tester,
          ThemeSceneLayout(
            width: width,
            masterWidth: master,
            child: Builder(builder: sky),
          ),
          size,
        );
        final split = await _capture(
          tester,
          PageBackgroundScope(
            transparentContent: false,
            backgroundBuilder: sky,
            child: RoutePageBackground(
              child: MasterDetailLayout(
                masterWidth: master,
                resizableMaster: false,
                showDivider: false,
                animatePanes: false,
                master: const SizedBox.expand(),
                detail: const RoutePageBackground(
                  child: Column(
                    children: [
                      SizedBox(
                        height: 32,
                        width: double.infinity,
                        child: PageBackdrop(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          size,
        );
        expect(find.byType(RoutePageBackground), findsNWidgets(2));
        // 模糊和抗锯齿在分栏裁剪处会有少许舍入误差。限制有差异的像素
        // 总量和单通道差值，防止右栏自起原点或重复绘制主景。
        var changed = 0;
        var largestDelta = 0;
        for (var i = 0; i < reference.length; i++) {
          if (reference[i] == split[i]) continue;
          changed++;
          for (final shift in const [0, 8, 16, 24]) {
            final a = (reference[i] >> shift) & 255;
            final b = (split[i] >> shift) & 255;
            final delta = (a - b).abs();
            if (delta > largestDelta) largestDelta = delta;
          }
        }
        final label = '${scene.name} @ $width';
        expect(changed, lessThan(reference.length * .002), reason: label);
        expect(largestDelta, lessThanOrEqualTo(8), reason: label);
      }
    }
  });
}
