import 'dart:ui' show GestureSettings;

import '../helpers/flux_button_finder.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/image_ocr_provider.dart';
import 'package:fluxdo/services/ocr/local_ocr_service.dart';
import 'package:fluxdo/services/ocr/ocr_model_store.dart';
import 'package:fluxdo/widgets/common/fullscreen_swipe_back.dart';
import 'package:fluxdo/widgets/markdown_editor/image_privacy_mask_page.dart';
import 'package:image/image.dart' as img;

class _UnavailableModels extends Fake implements OcrModelStore {
  @override
  Future<bool> isReady() async => false;
}

void main() {
  testWidgets('手动画框可预览和撤销三种打码样式，画布外能滑动返回', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(480, 850);
    tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
    addTearDown(tester.view.reset);
    final bytes = img.encodePng(img.Image(width: 320, height: 160));
    final ocr = LocalOcrService(systemAvailabilityCheck: () async => false);
    addTearDown(ocr.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ocrModelStoreProvider.overrideWithValue(_UnavailableModels()),
          localOcrServiceProvider.overrideWithValue(ocr),
        ],
        child: TranslationProvider(
          child: AppWindow(
            theme: FluxThemeData.standard(
              extensions: [const AppRouteTransitions(
                builders: {
                  TargetPlatform.android: FullscreenSwipeBackTransitionsBuilder(
                    PredictiveBackCupertinoPageTransitionsBuilder(),
                  ),
                },
              )],
            ),
            home: Builder(
              builder: (context) => FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () =>
                    showImagePrivacyMaskPage(context, bytes: bytes),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    final canvas = find.descendant(
      of: find.byType(InteractiveViewer),
      matching: find.byType(RawImage),
    );
    for (var i = 0; i < 60 && canvas.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(canvas, findsOneWidget);
    final overlay = find.descendant(
      of: find.byType(InteractiveViewer),
      matching: find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter != null,
      ),
    );
    Future<void> expectTexture(FilterQuality quality) async {
      final painted = paintsExactlyCountTimes(#drawImageRect, 1);
      for (var i = 0; i < 60 && !painted.matches(overlay, {}); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(
        overlay,
        paints..something(
          (method, args) =>
              method == #drawImageRect &&
              (args.last as Paint).filterQuality == quality,
        ),
      );
    }

    final l10n = tester.element(canvas).l10n;
    await tester.tap(find.text(l10n.imageMask_modeManual));
    await tester.pump();
    final route = ModalRoute.of(tester.element(canvas))!;
    final start = tester.getCenter(canvas) - const Offset(60, 15);
    bool canApply() =>
        tester
            .widget<FluxButton>(
              findFluxButton(FluxButtonVariant.filled, l10n.imageMask_apply),
            )
            .onPressed !=
        null;
    for (final horizontal in [true, false]) {
      expect(canApply(), isFalse);
      final finger = await tester.startGesture(start);
      await finger.moveBy(horizontal ? const Offset(5, 0) : const Offset(0, 5));
      await finger.moveBy(horizontal ? const Offset(6, 1) : const Offset(1, 6));
      await finger.moveBy(const Offset(60, 30));
      await tester.pump();
      expect(route.navigator!.userGestureInProgress, isFalse);
      await finger.up();
      await tester.pump();
      expect(canApply(), isTrue);
      if (horizontal) {
        await expectTexture(FilterQuality.none);
        await tester.tap(find.text(l10n.imageMask_styleBlur));
        await tester.pump();
        await expectTexture(FilterQuality.low);
        await tester.tap(find.text(l10n.imageMask_styleSolid));
        await tester.pump();
        expect(overlay, paintsExactlyCountTimes(#drawImageRect, 0));
        expect(overlay, paintsExactlyCountTimes(#drawRRect, 0));
        expect(
          overlay,
          paints..something(
            (method, args) =>
                method == #drawRect &&
                (args.last as Paint).style == PaintingStyle.fill &&
                !(args.last as Paint).isAntiAlias,
          ),
        );
      }
      await tester.tap(find.byTooltip(l10n.imageMask_undo));
      await tester.pump();
      expect(overlay, paintsExactlyCountTimes(#drawImageRect, 0));
      expect(overlay, paintsExactlyCountTimes(#drawRect, 0));
    }
    await tester.dragFrom(
      tester.getCenter(find.text(l10n.imageMask_title)),
      const Offset(350, 0),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
  });
}
