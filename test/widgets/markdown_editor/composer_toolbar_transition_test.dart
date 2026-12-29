import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tools_anchor.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_tools_panel.dart';
import 'package:fluxdo/widgets/markdown_editor/composer_workbench.dart';

import 'composer_interaction_test.dart' show pumpApp;

Future<ComposerToolsAnchor> pumpToolbar(
  WidgetTester tester, {
  required Brightness brightness,
  required Size size,
  bool reducedMotion = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final anchor = ComposerToolsAnchor();
  await pumpApp(
    tester,
    Builder(
      builder: (context) => FluxTheme(
        data: FluxThemeData.standard(brightness: brightness),
        child: MediaQuery(
          data: MediaQuery.of(context).copyWith(
            disableAnimations: reducedMotion,
            textScaler: const TextScaler.linear(1.5),
          ),
          child: FluxScaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: ComposerWorkbench(
                toolsAnchor: anchor,
                controls: const [],
                onExpandTools: () => anchor.expand([
                  ComposerToolAction(
                    id: 'bold',
                    label: '粗体',
                    icon: const Icon(Symbols.format_bold),
                    run: () {},
                  ),
                ], const []),
                tools: SizedBox(
                  width: double.infinity,
                  child: ComposerCompactTools(
                    anchor: anchor,
                    child: const Icon(Symbols.format_bold),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
    desktop: false,
  );
  await tester.pumpAndSettle();
  return anchor;
}

void main() {
  for (final brightness in Brightness.values) {
    for (final size in [const Size(375, 760), const Size(760, 375)]) {
      testWidgets('背景模糊与按钮随展开进度变化，反向不中断 $brightness $size', (tester) async {
        final anchor = await pumpToolbar(
          tester,
          brightness: brightness,
          size: size,
        );
        final surface = find.byType(FluxBlurSurface);
        final originalElement = tester.element(surface);
        FluxBlurRecipe recipe() =>
            tester.widget<FluxBlurSurface>(surface).recipe;
        double compactOpacity() => tester
            .widget<Opacity>(
              find.byKey(const ValueKey('composer-compact-visibility')),
            )
            .opacity;
        expect(recipe(), same(FluxBlurRecipe.toolbar));
        await tester.tap(find.byKey(const ValueKey('composer-tools-handle')));
        await tester.pump();
        expect(recipe(), same(FluxBlurRecipe.toolbar), reason: '展开通知不能立即切换材质');
        expect(compactOpacity(), 1, reason: '按钮从原位置淡出，首帧不消失');
        await tester.pump(const Duration(milliseconds: 16));
        expect(compactOpacity(), inExclusiveRange(0, 1));
        final partial = recipe();
        expect(partial.blurSigmaPx, inExclusiveRange(32, 64));
        expect(
          partial.tintAlphaFor(brightness == Brightness.dark),
          inExclusiveRange(
            FluxBlurRecipe.toolbar.tintAlphaFor(brightness == Brightness.dark),
            FluxBlurRecipe.sheet.tintAlphaFor(brightness == Brightness.dark),
          ),
        );
        anchor.collapse();
        await tester.pump();
        expect(
          recipe().blurSigmaPx,
          partial.blurSigmaPx,
          reason: '收起从当前材质接续，不提前切回工具栏配方',
        );
        anchor.reopen();
        await tester.pump();
        expect(recipe().blurSigmaPx, partial.blurSigmaPx);
        var previous = partial.blurSigmaPx;
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(recipe().blurSigmaPx, greaterThanOrEqualTo(previous));
          previous = recipe().blurSigmaPx;
        }
        expect(recipe(), same(FluxBlurRecipe.sheet));
        expect(compactOpacity(), 0);
        anchor.collapse();
        await tester.pump();
        expect(recipe(), same(FluxBlurRecipe.sheet), reason: '收起首帧同样保持材质');
        for (var frame = 0; frame < 14; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(recipe().blurSigmaPx, lessThanOrEqualTo(previous));
          previous = recipe().blurSigmaPx;
        }
        expect(recipe(), same(FluxBlurRecipe.toolbar));
        expect(compactOpacity(), 1);
        expect(
          tester.element(surface),
          same(originalElement),
          reason: '复用单一模糊表面',
        );
        expect(anchor.presenting, isFalse);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        anchor.dispose();
      });
    }

    testWidgets('减少动态效果时直接完成展开收起 $brightness', (tester) async {
      final anchor = await pumpToolbar(
        tester,
        brightness: brightness,
        size: const Size(375, 760),
        reducedMotion: true,
      );
      await tester.tap(find.byKey(const ValueKey('composer-tools-handle')));
      await tester.pump();
      expect(
        tester.widget<FluxBlurSurface>(find.byType(FluxBlurSurface)).recipe,
        same(FluxBlurRecipe.sheet),
      );
      anchor.collapse();
      await tester.pump();
      expect(
        tester.widget<FluxBlurSurface>(find.byType(FluxBlurSurface)).recipe,
        same(FluxBlurRecipe.toolbar),
      );
      expect(anchor.presenting, isFalse);
      expect(anchor.animation, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      anchor.dispose();
    });
  }
}
