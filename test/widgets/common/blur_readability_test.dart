import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_island.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_object_surface.dart';

const recipes = [
  FluxBlurRecipe.navigation,
  FluxBlurRecipe.toolbar,
  FluxBlurRecipe.menu,
  FluxBlurRecipe.sheet,
];
const names = ['Navigation', 'Toolbar', 'Menu', 'Panel'];

void main() {
  testWidgets('工具岛展开切换材质，保留输入和焦点', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    Future<void> pump(bool expanded) async {
      await tester.pumpWidget(
        AppWindow(
          home: BlurSettingsScope(
            settings: const BlurSettings(),
            child: Column(
              children: [
                ComposerIsland(
                  expansion: expanded ? 1 : 0,
                  child: FluxTextField(focusNode: focus),
                ),
                const ComposerObjectSurface(
                  compact: true,
                  child: SizedBox(width: 100, height: 48),
                ),
                const ComposerObjectSurface(
                  child: SizedBox(width: 100, height: 100),
                ),
              ],
            ),
          ),
        ),
      );
      await tester.pump();
    }

    await pump(false);
    expect(
      tester
          .widgetList<FluxBlurSurface>(find.byType(FluxBlurSurface))
          .map((w) => w.recipe),
      [FluxBlurRecipe.toolbar, FluxBlurRecipe.toolbar, FluxBlurRecipe.menu],
    );
    focus.requestFocus();
    await tester.pump();
    await tester.enterText(find.byType(FluxTextField), 'keep editing');
    await pump(true);
    expect(
      tester
          .widgetList<FluxBlurSurface>(find.byType(FluxBlurSurface))
          .first
          .recipe,
      FluxBlurRecipe.sheet,
    );
    expect(focus.hasFocus, isTrue);
    expect(find.text('keep editing'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  for (final dark in [false, true]) {
    for (final dpr in [1.0, 3.0]) {
      testWidgets('背景隔离逐级增强 dark=$dark dpr=$dpr', (tester) async {
        final capture = GlobalKey();
        tester.view.devicePixelRatio = dpr;
        tester.view.physicalSize = const Size(340, 740) * dpr;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          AppWindow(
            theme: FluxThemeData.standard(
              brightness: dark ? Brightness.dark : Brightness.light,
            ),
            home: BlurSettingsScope(
              settings: const BlurSettings(),
              child: RepaintBoundary(
                key: capture,
                child: FluxScaffold(
                  body: Stack(
                    children: [
                      const Positioned.fill(
                        child: CustomPaint(painter: _BusyBackground()),
                      ),
                      for (var i = 0; i < recipes.length; i++)
                        Positioned(
                          left: 20,
                          top: 12 + i * 145,
                          width: 300,
                          height: 124,
                          child: FluxBlurSurface(
                            radius: 20,
                            recipe: recipes[i],
                            child: Align(
                              alignment: Alignment.bottomLeft,
                              child: Padding(
                                padding: const EdgeInsets.all(16),
                                child: Text(
                                  names[i],
                                  style: const TextStyle(
                                    fontSize: 18,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(BackdropFilter), findsNWidgets(recipes.length));
        final deviations = <double>[];
        final contrasts = <double>[];
        final foreground = FluxTheme.of(capture.currentContext!)
            .colorScheme
            .onSurface
            .computeLuminance();
        await tester.runAsync(() async {
          final image =
              await (capture.currentContext!.findRenderObject()!
                      as RenderRepaintBoundary)
                  .toImage(pixelRatio: dpr);
          final data = (await image.toByteData(
            format: ui.ImageByteFormat.rawRgba,
          ))!;
          for (var i = 0; i < recipes.length; i++) {
            var sum = 0.0, squares = 0.0;
            var count = 0;
            var minimumContrast = double.infinity;
            // 避开标签和圆角，只测量平坦区域的底色。
            for (
              var y = ((32 + i * 145) * dpr).round();
              y < ((78 + i * 145) * dpr).round();
              y++
            ) {
              for (var x = (50 * dpr).round(); x < (290 * dpr).round(); x++) {
                final p = (y * image.width + x) * 4;
                final l =
                    data.getUint8(p) * .2126 +
                    data.getUint8(p + 1) * .7152 +
                    data.getUint8(p + 2) * .0722;
                final background = Color.fromARGB(
                  255,
                  data.getUint8(p),
                  data.getUint8(p + 1),
                  data.getUint8(p + 2),
                ).computeLuminance();
                final contrast =
                    (math.max(foreground, background) + .05) /
                    (math.min(foreground, background) + .05);
                minimumContrast = math.min(minimumContrast, contrast);
                sum += l;
                squares += l * l;
                count++;
              }
            }
            contrasts.add(minimumContrast);
            deviations.add(
              math.sqrt(
                math.max(0, squares / count - math.pow(sum / count, 2)),
              ),
            );
          }
          image.dispose();
        });
        for (var i = 1; i < deviations.length; i++) {
          expect(
            deviations[i],
            lessThan(deviations[i - 1]),
            reason: '${names[i]} 应比 ${names[i - 1]} 更隔离背景: $deviations',
          );
        }
        for (var i = 1; i < contrasts.length; i++) {
          expect(
            contrasts[i],
            greaterThanOrEqualTo(4.5),
            reason: '${names[i]} 的普通文字需保持对比度: $contrasts',
          );
        }
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}

class _BusyBackground extends CustomPainter {
  const _BusyBackground();
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = FluxSwatches.white);
    final paint = Paint()..color = const Color(0xff182335);
    for (var x = 0.0; x < size.width; x += 240) {
      canvas.drawRect(Rect.fromLTWH(x, 0, 120, size.height), paint);
    }
  }

  @override
  bool shouldRepaint(_BusyBackground oldDelegate) => false;
}
