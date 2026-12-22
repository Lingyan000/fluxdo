import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:cupertino_ui/cupertino_ui.dart'
    show CupertinoPageTransitionsBuilder;
import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/modules/mini_apps/home_mini_apps_layer.dart';
import 'package:fluxdo/theme/app_background.dart';
import 'package:fluxdo/theme/neutral_ramps.dart';
import 'package:fluxdo/widgets/common/app_background_layer.dart';
import 'package:fluxdo/widgets/layout/master_detail_layout.dart';

const _wallpaper = Color(0xff00ff00);
const _previousPage = Color(0xffff0000);

Future<Color> _pixel(WidgetTester tester, GlobalKey key, Offset point) async =>
    (await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage();
      try {
        final bytes = (await image.toByteData(
          format: ui.ImageByteFormat.rawRgba,
        ))!;
        final offset = (point.dy.toInt() * image.width + point.dx.toInt()) * 4;
        return Color.fromARGB(
          bytes.getUint8(offset + 3),
          bytes.getUint8(offset),
          bytes.getUint8(offset + 1),
          bytes.getUint8(offset + 2),
        );
      } finally {
        image.dispose();
      }
    }))!;

void main() {
  Future<(GlobalKey<NavigatorState>, GlobalKey)> mount(
    WidgetTester tester,
  ) async {
    final nav = GlobalKey<NavigatorState>();
    final pixels = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: pixels,
        child: MaterialApp(
          navigatorKey: nav,
          theme: ThemeData(
            scaffoldBackgroundColor: Colors.transparent,
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {
                TargetPlatform.android: InterruptiblePageTransitionsBuilder(
                  CupertinoPageTransitionsBuilder(),
                ),
              },
            ),
          ),
          builder: (context, child) => PageBackgroundScope(
            backgroundBuilder: (_) => const ColoredBox(color: _wallpaper),
            child: child!,
          ),
          home: const Scaffold(
            body: ColoredBox(color: _previousPage, child: SizedBox.expand()),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (nav, pixels);
  }

  for (final kind in ['application', 'framework', 'custom']) {
    testWidgets('透明页推入和返回只透出本页壁纸，route=$kind', (tester) async {
      final (nav, pixels) = await mount(tester);
      const detail = Scaffold(
        body: Align(alignment: Alignment.topRight, child: Text('detail')),
      );
      nav.currentState!.push(
        kind == 'custom'
            ? InteractionPageRouteBuilder<void>(
                pageBuilder: (_, _, _) => detail,
                transitionDuration: const Duration(milliseconds: 400),
                reverseTransitionDuration: const Duration(milliseconds: 400),
                transitionsBuilder: (_, animation, _, child) => SlideTransition(
                  position: Tween(
                    begin: const Offset(1, 0),
                    end: Offset.zero,
                  ).animate(animation),
                  child: child,
                ),
              )
            : kind == 'framework'
            ? MaterialPageRoute<void>(builder: (_) => detail)
            : InteractionPageRoute<void>(builder: (_) => detail),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 160));
      expect(await _pixel(tester, pixels, const Offset(780, 400)), _wallpaper);
      // 已露出的上一页仍然可见，背景不能铺在整个转场之外。
      expect(
        (await _pixel(tester, pixels, const Offset(10, 400))).r,
        greaterThan(.5),
      );
      expect(
        find.byType(RoutePageBackground, skipOffstage: false),
        findsNWidgets(2),
      );
      await tester.pumpAndSettle();
      nav.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(await _pixel(tester, pixels, const Offset(780, 400)), _wallpaper);
      await tester.pumpAndSettle();
      expect(
        await _pixel(tester, pixels, const Offset(400, 400)),
        _previousPage,
      );
    });
  }

  testWidgets('应用广场拖回途中重绘，首页归位后顶栏和底栏仍取本页背景', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 842);
    addTearDown(tester.view.reset);
    final pixels = GlobalKey();
    final layer = GlobalKey<HomeMiniAppsLayerState>();
    const marker = Color(0xff3344ff);
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          home: PageBackgroundScope(
            transparentContent: false,
            backgroundBuilder: (_) => const ColoredBox(
              color: _wallpaper,
              child: Align(
                alignment: Alignment.topCenter,
                child: ColoredBox(
                  color: marker,
                  child: SizedBox(width: double.infinity, height: 72),
                ),
              ),
            ),
            child: RoutePageBackground(
              child: HomeMiniAppsLayer(
                key: layer,
                gallery: const SizedBox.expand(),
                child: RepaintBoundary(
                  key: pixels,
                  child: const Stack(
                    fit: StackFit.expand,
                    children: [
                      ColoredBox(color: _previousPage),
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        height: 120,
                        child: PageBackdrop(),
                      ),
                      Positioned(
                        bottom: 0,
                        left: 0,
                        right: 0,
                        height: 64,
                        child: PageBackdrop(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> checkBars() async {
      expect(await _pixel(tester, pixels, const Offset(180, 36)), marker);
      expect(await _pixel(tester, pixels, const Offset(180, 820)), _wallpaper);
    }

    await checkBars();
    layer.currentState!.open();
    await tester.pumpAndSettle();
    final drag = await tester.startGesture(const Offset(195, 810));
    await drag.moveBy(const Offset(0, -230));
    await tester.pump();
    // 模拟列表在半途收到新数据，此后前景只做平移，不再重绘。
    tester
        .renderObject<RenderRepaintBoundary>(find.byKey(pixels))
        .markNeedsPaint();
    await tester.pump();
    await drag.moveBy(const Offset(0, -430));
    await tester.pump();
    await checkBars();
    await drag.up();
    await tester.pumpAndSettle();
    expect(layer.currentState!.offset, 0);
    await checkBars();
  });

  testWidgets('分栏内的场景背景随新页滑入和退出，页底与吸顶条都不透出上一页', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1144, 740);
    addTearDown(tester.view.reset);
    final pixels = GlobalKey();
    final detail = GlobalKey<NavigatorState>();
    final page = GlobalKey();
    const marker = Color(0xff3344ff);
    await tester.pumpWidget(
      RepaintBoundary(
        key: pixels,
        child: MaterialApp(
          theme: ThemeData(
            platform: TargetPlatform.macOS,
            scaffoldBackgroundColor: Colors.transparent,
            pageTransitionsTheme: const PageTransitionsTheme(
              builders: {
                TargetPlatform.macOS: InterruptiblePageTransitionsBuilder(
                  CupertinoPageTransitionsBuilder(),
                ),
              },
            ),
          ),
          builder: (_, child) => PageBackgroundScope(
            transparentContent: false,
            backgroundBuilder: (_) => const Stack(
              fit: StackFit.expand,
              children: [
                ColoredBox(color: _wallpaper),
                Positioned(
                  left: 410,
                  top: 0,
                  width: 40,
                  height: 100,
                  child: ColoredBox(color: marker),
                ),
              ],
            ),
            child: child!,
          ),
          home: MasterDetailLayout(
            masterWidth: 390,
            resizableMaster: false,
            master: const SizedBox.expand(),
            detail: Navigator(
              key: detail,
              onGenerateRoute: (_) => InteractionPageRoute<void>(
                builder: (_) => const ColoredBox(color: _previousPage),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    detail.currentState!.push(
      InteractionPageRoute<void>(
        builder: (_) => Scaffold(
          key: page,
          body: const SizedBox(
            height: 48,
            width: double.infinity,
            child: PageBackdrop(),
          ),
        ),
      ),
    );

    Future<void> checkFrame() async {
      final origin = tester.getTopLeft(find.byKey(page));
      expect(origin.dx, inExclusiveRange(390, 1060));
      // 新页移动时，整窗 x=410..450 的标记应落在右栏页内 x=20..60。
      expect(
        await _pixel(tester, pixels, origin + const Offset(40, 24)),
        marker,
      );
      expect(
        await _pixel(tester, pixels, origin + const Offset(40, 72)),
        marker,
      );
      expect(await _pixel(tester, pixels, const Offset(1120, 400)), _wallpaper);
      expect(
        (await _pixel(tester, pixels, const Offset(400, 400))).r,
        greaterThan(.5),
      );
    }

    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));
    await checkFrame();
    await tester.pumpAndSettle();
    expect(await _pixel(tester, pixels, const Offset(430, 72)), marker);
    detail.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 130));
    await checkFrame();
    await tester.pumpAndSettle();
    expect(
      await _pixel(tester, pixels, const Offset(1120, 400)),
      _previousPage,
    );
  });

  testWidgets('透明查看器和弹窗保留底层页面', (tester) async {
    final (nav, pixels) = await mount(tester);
    nav.currentState!.push(
      InteractionPageRouteBuilder<void>(
        opaque: false,
        pageBuilder: (_, _, _) => const SizedBox.expand(),
      ),
    );
    await tester.pumpAndSettle();
    expect(await _pixel(tester, pixels, const Offset(400, 400)), _previousPage);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    showInteractionDialog<void>(
      context: nav.currentContext!,
      barrierColor: Colors.transparent,
      builder: (_) => const AlertDialog(content: Text('dialog')),
    );
    await tester.pumpAndSettle();
    expect(await _pixel(tester, pixels, const Offset(780, 400)), _previousPage);
  });

  testWidgets('边缘插画只透出栏底，切回通铺背景时恢复透明内容', (tester) async {
    Widget background(BuildContext context) =>
        const ColoredBox(color: _wallpaper);
    final content = Builder(
      builder: (context) {
        expect(PageBackgroundScope.isActive(context), isTrue);
        return ColoredBox(
          color: PageBackgroundScope.contentColor(context, _previousPage),
        );
      },
    );
    for (final transparent in [false, true]) {
      await tester.pumpWidget(
        PageBackgroundScope(
          backgroundBuilder: background,
          transparentContent: transparent,
          child: content,
        ),
      );
      final box = tester.widget<ColoredBox>(find.byType(ColoredBox));
      expect(box.color, transparent ? Colors.transparent : _previousPage);
    }
  });

  testWidgets('切换透明背景不重新挂载页面状态', (tester) async {
    final enabled = ValueNotifier(true);
    addTearDown(enabled.dispose);
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => ValueListenableBuilder(
          valueListenable: enabled,
          builder: (_, value, _) => PageBackgroundScope(
            backgroundBuilder: value
                ? (_) => const ColoredBox(color: _wallpaper)
                : null,
            child: child!,
          ),
        ),
        home: const RoutePageBackground(child: Scaffold(body: TextField())),
      ),
    );
    await tester.enterText(find.byType(TextField), 'keep editing');
    final state = tester.state(find.byType(TextField));
    enabled.value = false;
    await tester.pump();
    enabled.value = true;
    await tester.pump();
    expect(identical(state, tester.state(find.byType(TextField))), isTrue);
    expect(find.text('keep editing'), findsOneWidget);
  });

  for (final brightness in Brightness.values) {
    testWidgets('壁纸在解码前、透明 PNG 和文件丢失时不透页 $brightness', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(800, 600);
      addTearDown(tester.view.reset);
      final directory = Directory.systemTemp.createTempSync('page-background-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final path = '${directory.path}/transparent.png';
      File(path).writeAsBytesSync(
        base64Decode(
          'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAAC0lEQVR4nGNgAAIAAAUAAXpeqz8AAAAASUVORK5CYII=',
        ),
      );
      final pixels = GlobalKey();
      final base = brightness == Brightness.light
          ? NeutralRamp.light.surface
          : NeutralRamp.dark.surface;
      await tester.pumpWidget(const MaterialApp(home: SizedBox.expand()));
      await tester.runAsync(
        () => precacheImage(
          ResizeImage(FileImage(File(path)), width: 800),
          tester.element(find.byType(SizedBox).first),
        ),
      );
      for (final file in [path, '${directory.path}/missing.png']) {
        await tester.pumpWidget(
          MaterialApp(
            themeAnimationDuration: Duration.zero,
            theme: ThemeData(brightness: brightness),
            home: RepaintBoundary(
              key: pixels,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  const ColoredBox(color: _previousPage),
                  AppBackgroundLayer(
                    background: AppBackground(
                      imagePath: file,
                      scrimLight: 0,
                      scrimDark: 0,
                      blurSigma: 20,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        expect(await _pixel(tester, pixels, const Offset(400, 400)), base);
        await tester.pump();
        expect(await _pixel(tester, pixels, const Offset(400, 400)), base);
        expect(await _pixel(tester, pixels, const Offset(1, 1)), base);
        expect(tester.takeException(), isNull);
      }
    });
  }
}
