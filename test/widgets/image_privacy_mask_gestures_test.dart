import 'dart:ui' show GestureSettings;

import 'package:common_ui/common_ui.dart'
    show PredictiveBackCupertinoPageTransitionsBuilder;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/image_ocr_provider.dart';
import 'package:fluxdo/services/ocr/local_ocr_service.dart';
import 'package:fluxdo/services/ocr/ocr_model_store.dart';
import 'package:fluxdo/widgets/common/fullscreen_swipe_back.dart';
import 'package:fluxdo/widgets/markdown_editor/image_privacy_mask_page.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';

class _UnavailableModels extends Fake implements OcrModelStore {
  @override
  Future<bool> isReady() async => false;
}

void main() {
  testWidgets('手动打码可横向或纵向起笔画框，画布外能滑动返回', (tester) async {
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
          child: MaterialApp(
            theme: ThemeData(
              pageTransitionsTheme: const PageTransitionsTheme(
                builders: {
                  TargetPlatform.android: FullscreenSwipeBackTransitionsBuilder(
                    PredictiveBackCupertinoPageTransitionsBuilder(),
                  ),
                },
              ),
            ),
            home: Builder(
              builder: (context) => TextButton(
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
    final l10n = tester.element(canvas).l10n;
    await tester.tap(find.text(l10n.imageMask_modeManual));
    await tester.pump();
    final route = ModalRoute.of(tester.element(canvas))!;
    final start = tester.getCenter(canvas) - const Offset(60, 15);
    bool canApply() =>
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, l10n.imageMask_apply),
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
      await tester.tap(find.byTooltip(l10n.imageMask_undo));
      await tester.pump();
    }
    await tester.dragFrom(
      tester.getCenter(find.text(l10n.imageMask_title)),
      const Offset(350, 0),
    );
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
  });
}
