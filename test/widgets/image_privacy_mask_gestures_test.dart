import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show GestureSettings;

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/image_ocr_provider.dart';
import 'package:fluxdo/services/ocr/image_mask_renderer.dart';
import 'package:fluxdo/services/ocr/local_ocr_service.dart';
import 'package:fluxdo/services/ocr/ocr_model_store.dart';
import 'package:fluxdo/widgets/common/fullscreen_swipe_back.dart';
import 'package:fluxdo/widgets/markdown_editor/app_image_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/canvas.dart';
import 'package:fluxdo/widgets/markdown_editor/image_editor/privacy.dart';
import 'package:image/image.dart' as img;

class _UnavailableModels extends Fake implements OcrModelStore {
  @override
  Future<bool> isReady() async => false;
}

class _ReadyModelStore extends Fake implements OcrModelStore {
  @override
  Future<bool> isReady() async => true;

  @override
  Future<OcrModelPaths> paths() async =>
      (detector: 'det', recognizer: 'rec', config: 'cfg');

  @override
  Future<String?> paragraphModelPathIfReady() async => null;

  @override
  Future<String?> ensureParagraphModel({Duration? waitTimeout}) async => null;
}

class _StubOcrService extends Fake implements LocalOcrService {
  int scans = 0;
  final response = Completer<OcrResult>();

  @override
  Future<bool> isSystemEngineAvailable() async => false;

  @override
  Future<OcrResult> recognizeDetailed(
    Uint8List pngBytes,
    OcrModelPaths? paths, {
    bool useSystemEngine = false,
    String? paragraphModelPath,
    CancelToken? cancelToken,
    Future<OcrRgbaImage?> Function()? loadRgba,
    void Function(OcrProgress)? onProgress,
    void Function(int imageWidth, int imageHeight, List<Rect> boxes)?
    onDetected,
    void Function(OcrResult partial)? onPartial,
    Offset? priorityPoint,
  }) async {
    scans++;
    return response.future;
  }
}

const _result = OcrResult(
  imageWidth: 320,
  imageHeight: 160,
  lines: [
    OcrTextLine(
      text: 'lin@example.com',
      bounds: Rect.fromLTWH(48, 40, 158, 20),
      charBounds: [],
      rowIndex: 0,
    ),
    OcrTextLine(
      text: '林晓',
      bounds: Rect.fromLTWH(60, 96, 40, 20),
      charBounds: [],
      rowIndex: 1,
    ),
  ],
);

Future<void> _wait(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 200 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 12)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(ready(), isTrue);
}

void main() {
  final canvas = find.byType(PhotoCanvas);
  Uint8List? submitted;
  bool redacted = false;

  Future<void> open(
    WidgetTester tester, {
    _StubOcrService? ocr,
    bool desktop = false,
  }) async {
    submitted = null;
    redacted = false;
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = desktop
        ? const Size(1100, 780)
        : const Size(480, 850);
    tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
    addTearDown(tester.view.reset);
    final bytes = img.encodePng(
      img.Image(width: 320, height: 160)..clear(img.ColorRgb8(240, 240, 240)),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ocrModelStoreProvider.overrideWithValue(
            ocr == null ? _UnavailableModels() : _ReadyModelStore(),
          ),
          if (ocr != null) localOcrServiceProvider.overrideWithValue(ocr),
        ],
        child: TranslationProvider(
          child: AppWindow(
            theme: FluxThemeData.standard(
              platform: desktop
                  ? TargetPlatform.windows
                  : TargetPlatform.android,
              extensions: [
                const AppRouteTransitions(
                  builders: {
                    TargetPlatform.android:
                        FullscreenSwipeBackTransitionsBuilder(
                          PredictiveBackCupertinoPageTransitionsBuilder(),
                        ),
                  },
                ),
              ],
            ),
            home: Builder(
              builder: (context) => FluxButton(
                onPressed: () async => submitted = await showAppImageEditor(
                  context,
                  bytes: bytes,
                  onMaskApplied: () => redacted = true,
                ),
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开'));
    await _wait(tester, () => canvas.evaluate().isNotEmpty);
    await tester.pumpAndSettle();
  }

  Future<void> choose(WidgetTester tester, String label) async {
    final finder = find.text(label).first;
    if (finder.hitTestable().evaluate().isEmpty) {
      await tester.ensureVisible(finder);
    }
    await tester.tap(finder);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  (Rect, Rect) controls(WidgetTester tester) => (
    tester.getRect(find.byType(FluxSegmentedControl<MaskMode>)),
    tester.getRect(
      find.text(tester.element(canvas).l10n.imageMask_styleMosaic),
    ),
  );

  for (final (layout, desktop, largeText) in [
    ('手机', false, false),
    ('窄屏大字', false, true),
    ('桌面', true, false),
  ]) {
    testWidgets('$layout未识别到隐私时，切换模式不移动标签、提示和样式栏', (tester) async {
      final ocr = _StubOcrService();
      await open(tester, ocr: ocr, desktop: desktop);
      final s = tester.element(canvas).l10n;
      await choose(tester, s.imageEditor_maskTool);
      final privacy = tester.widget<PhotoCanvas>(canvas).privacy!;
      ocr.response.complete(
        const OcrResult(imageWidth: 320, imageHeight: 160, lines: []),
      );
      await _wait(tester, () => !privacy.scanning);
      await tester.pumpAndSettle();
      if (largeText) {
        tester.view.physicalSize = const Size(320, 700);
        tester.platformDispatcher.textScaleFactorTestValue = 1.6;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await tester.pumpAndSettle();
      }
      final initial = controls(tester);
      final hint = tester.getCenter(find.text(s.imageMask_noneSelected));
      await tester.tap(find.text(s.imageMask_modeManual));
      await tester.pump();
      expect(controls(tester), initial);
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.text(s.imageMask_hintManual)), hint);
      expect(find.text(s.imageMask_manualCount(0)), findsNothing);
      expect(find.text(s.imageMask_clearManual), findsNothing);
      await choose(tester, s.imageMask_modeAuto);
      await tester.pumpAndSettle();
      expect(controls(tester), initial);
      expect(ocr.scans, 1);
    });
  }

  testWidgets('触屏直接在同一画布框选，撤销三个样式后仍可在画布外滑动返回', (tester) async {
    await open(tester);
    final s = tester.element(canvas).l10n;
    await choose(tester, s.imageEditor_maskTool);
    final w = tester.widget<PhotoCanvas>(canvas);
    final history = w.history;
    await _wait(tester, () => !w.privacy!.scanning);
    await tester.pumpAndSettle();
    expect(find.text(s.imageMask_downloadOcrAction), findsOneWidget);
    await choose(tester, s.imageMask_modeManual);
    final route = ModalRoute.of(tester.element(canvas))!;
    final start = tester.getCenter(canvas) - const Offset(60, 15);
    for (final horizontal in [true, false]) {
      expect(history.modified, isFalse);
      final finger = await tester.startGesture(start);
      await finger.moveBy(horizontal ? const Offset(5, 0) : const Offset(0, 5));
      await finger.moveBy(horizontal ? const Offset(6, 1) : const Offset(1, 6));
      await finger.moveBy(const Offset(60, 30));
      await tester.pump();
      expect(route.navigator!.userGestureInProgress, isFalse);
      await finger.up();
      await tester.pumpAndSettle();
      expect(history.current.masks.manual, hasLength(1));
      if (horizontal) {
        expect(history.current.masks.style, PrivacyMaskStyle.mosaic);
        await choose(tester, s.imageMask_styleBlur);
        expect(history.current.masks.style, PrivacyMaskStyle.blur);
        await choose(tester, s.imageMask_styleSolid);
        expect(history.current.masks.style, PrivacyMaskStyle.solid);
        history.undo();
        expect(history.current.masks.style, PrivacyMaskStyle.blur);
        history.undo();
        expect(history.current.masks.style, PrivacyMaskStyle.mosaic);
      }
      await tester.tap(find.byTooltip(s.common_undo).first);
      await tester.pumpAndSettle();
      expect(history.current.masks.isEmpty, isTrue);
    }
    await tester.dragFrom(
      Offset(tester.getCenter(canvas).dx, 26),
      const Offset(355, 0),
      touchSlopX: 30,
    );
    await tester.pumpAndSettle();
    expect(find.text('打开'), findsOneWidget);
    expect(submitted, isNull);
    expect(redacted, isFalse);
  });

  testWidgets('识别按需启动，离开时不抢占历史，重新进入后可以选择、撤销、合并导出', (tester) async {
    final ocr = _StubOcrService();
    await open(tester, ocr: ocr, desktop: true);
    final s = tester.element(canvas).l10n;
    expect(ocr.scans, 0);
    await choose(tester, s.imageEditor_maskTool);
    final w = tester.widget<PhotoCanvas>(canvas);
    final history = w.history;
    await _wait(tester, () => ocr.scans == 1);
    await choose(tester, s.imageEditor_mark);
    ocr.response.complete(_result);
    await _wait(tester, () => !w.privacy!.scanning);
    expect(history.modified, isFalse);
    await choose(tester, s.imageEditor_maskTool);
    expect(ocr.scans, 1);
    expect(history.current.masks.detected, hasLength(1));
    expect(find.text(s.imageMask_catEmail), findsOneWidget);
    final initial = controls(tester);
    await choose(tester, s.imageMask_modeManual);
    expect(controls(tester), initial);
    await choose(tester, s.imageMask_modeAuto);
    expect(controls(tester), initial);
    expect(history.current.masks.detected, hasLength(1));
    await choose(tester, s.imageMask_catEmail);
    expect(history.modified, isFalse);
    await choose(tester, s.imageMask_selectDetected);
    final p = tester.getCenter(canvas);
    final scale = (tester.getSize(canvas).width / 320).clamp(
      0.0,
      tester.getSize(canvas).height / 160,
    );
    await tester.tapAt(p + const Offset(-80, 26) * scale);
    await tester.pumpAndSettle();
    expect(history.current.masks.manual, hasLength(1));
    await choose(tester, s.imageMask_styleSolid);
    await choose(tester, s.imageEditor_mark);
    await tester.drag(canvas, const Offset(60, 40));
    await tester.pumpAndSettle();
    expect(history.current.layers, hasLength(1));
    history.undo();
    await tester.pumpAndSettle();
    expect(history.current.layers, isEmpty);
    expect(history.current.masks.boxes, hasLength(2));
    await choose(tester, s.common_done);
    await _wait(tester, () => submitted != null);
    await tester.pumpAndSettle();
    expect(redacted, isTrue);
    final out = img.decodePng(submitted!)!;
    expect(out.getPixel(120, 50).r, lessThan(100));
    expect(out.getPixel(80, 106).r, lessThan(100));
    expect(out.getPixel(20, 120).r, 240);
  });
}
