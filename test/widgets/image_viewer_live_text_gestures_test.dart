import 'dart:async';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/providers/image_ocr_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/widgets/layout/immersive_insets_hold.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/ocr/local_ocr_service.dart';
import 'package:fluxdo/services/ocr/ocr_model_store.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/share_utils.dart';
import 'package:fluxdo/widgets/common/image_context_menu.dart';
import 'package:fluxdo/widgets/common/image_live_overlay.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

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
  _StubOcrService({this.streaming = false, this.failRecognition = false});

  final bool streaming;
  final bool failRecognition;
  final completion = Completer<OcrResult>();
  void Function(OcrResult)? publishPartial;
  int calls = 0;

  @override
  Future<bool> isSystemEngineAvailable() async => false;

  final result = OcrResult(
    imageWidth: 400,
    imageHeight: 800,
    lines: [
      for (final (row, text, top) in [(0, 'Hello', 220.0), (1, 'World', 400.0)])
        OcrTextLine(
          text: text,
          bounds: Rect.fromLTWH(50, top, 200, 20),
          charBounds: [
            for (var i = 0; i < text.length; i++)
              Rect.fromLTWH(50 + i * 40, top, 40, 20),
          ],
          rowIndex: row,
        ),
    ],
  );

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
    calls++;
    if (failRecognition) throw StateError('识别失败');
    onDetected?.call(400, 800, [for (final line in result.lines) line.bounds]);
    if (streaming) {
      publishPartial = onPartial;
      onPartial?.call(
        OcrResult(
          imageWidth: 400,
          imageHeight: 800,
          lines: [result.lines.first],
        ),
      );
      return completion.future;
    }
    onPartial?.call(result);
    return result;
  }
}

ImageLiveOverlayState _overlay(WidgetTester tester) =>
    tester.state<ImageLiveOverlayState>(find.byType(ImageLiveOverlay));

Future<void> _waitForSelection(WidgetTester tester) async {
  for (var attempt = 0; attempt < 40; attempt++) {
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    });
    await tester.pump(const Duration(milliseconds: 50));
    if (find.byType(ImageLiveOverlay).evaluate().isNotEmpty &&
        _overlay(tester).hasSelection) {
      await tester.pump(const Duration(milliseconds: 500));
      return;
    }
  }
  fail('长按后没有出现文字选区');
}

Future<_StubOcrService> _openViewer(
  WidgetTester tester, {
  required bool gallery,
  _StubOcrService? ocrService,
  int imageHeight = 800,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(400, 800);
  addTearDown(tester.view.reset);
  PlatformUtils.debugDesktopOverride = false;
  addTearDown(() => PlatformUtils.debugDesktopOverride = null);

  final png = Uint8List.fromList(
    img.encodePng(img.Image(width: 400, height: imageHeight)),
  );
  final urls = [
    'https://example.test/ocr-first-$imageHeight.png',
    'https://example.test/ocr-second-$imageHeight.png',
  ];
  final directory = Directory.systemTemp.createTempSync('fluxdo-ocr-gesture-');
  const pathChannel = MethodChannel('plugins.flutter.io/path_provider');
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    pathChannel,
    (_) async => directory.path,
  );
  await tester.runAsync(() async {
    await BlobImageCache.configureForTesting(root: directory);
    for (final url in urls) {
      await BlobImageCache.write(BlobImageCache.originalBucket, url, png);
    }
  });
  addTearDown(() async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      pathChannel,
      null,
    );
    await BlobImageCache.configureForTesting();
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });

  SharedPreferences.setMockInitialValues({'pref_dialog_blur': false});
  final prefs = await SharedPreferences.getInstance();
  final service = ocrService ?? _StubOcrService();
  String? clipboardText;
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboardText = (call.arguments as Map)['text'] as String?;
      } else if (call.method == 'Clipboard.getData') {
        return {'text': clipboardText};
      }
      return null;
    },
  );
  addTearDown(() {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      null,
    );
  });
  late BuildContext sourceContext;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        ocrModelStoreProvider.overrideWithValue(_ReadyModelStore()),
        localOcrServiceProvider.overrideWithValue(service),
      ],
      child: TranslationProvider(
        child: AppWindow(
          builder: (context, child) => ImmersiveInsetsHoldScope(child: child!),
          navigatorKey: navigatorKey,
          home: FluxScaffold(
            body: Builder(
              builder: (context) {
                sourceContext = context;
                return FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () {
                    if (gallery) {
                      ImageViewerPage.open(
                        context,
                        urls.first,
                        galleryImages: urls,
                      );
                    } else {
                      ImageViewerPage.openBytes(context, png);
                    }
                  },
                  child: const Text('打开图片'),
                );
              },
            ),
          ),
        ),
      ),
    ),
  );
  await tester.runAsync(() async {
    for (final url in urls) {
      await precacheImage(
        ResizeImage(
          discourseImageProvider(url, bucket: BlobImageCache.originalBucket),
          width: 2400,
          height: 2400,
          policy: ResizeImagePolicy.fit,
        ),
        sourceContext,
      );
    }
  });
  await tester.tap(find.text('打开图片'));
  // 等待实际显示的图片完成原生解码，避免依赖查看器内部的缓存键。
  for (var attempt = 0; attempt < 50; attempt++) {
    await tester.pump(const Duration(milliseconds: 16));
    if (find.byType(GestureImageView).evaluate().isNotEmpty) break;
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    });
  }
  final views = tester.widgetList<GestureImageView>(
    find.byType(GestureImageView),
  );
  expect(views, isNotEmpty);
  await tester.runAsync(() async {
    for (final view in views) {
      await precacheImage(view.image!, sourceContext).timeout(
        const Duration(seconds: 5),
      );
    }
  });
  await tester.pumpAndSettle();
  return service;
}

void main() {
  testWidgets('适屏留白长按立即打开图片菜单，不启动识字', (tester) async {
    final service = await _openViewer(tester, gallery: false, imageHeight: 400);
    await tester.longPressAt(const Offset(160, 120));
    await tester.pumpAndSettle();
    expect(find.text(S.current.image_copyImage), findsOneWidget);
    expect(find.text(S.current.imageUpload_editImage), findsOneWidget);
    expect(find.text(S.current.imageViewer_recognizeText), findsOneWidget);
    expect(find.text(S.current.imageViewer_directTextSelect), findsNothing);
    expect(find.byType(ImageLiveOverlay), findsNothing);
    expect(service.calls, 0);
  });

  testWidgets('工具栏隐藏时长按选字，轻点文字也能调出完整菜单入口', (tester) async {
    await _openViewer(tester, gallery: true);
    await tester.tapAt(const Offset(320, 600));
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
    await tester.longPressAt(const Offset(140, 230));
    await _waitForSelection(tester);
    final more = findAppIcon(AppIcons.moreVert);
    expect(more.hitTestable(), findsNothing);
    await tester.tapAt(const Offset(140, 410));
    await tester.pumpAndSettle(const Duration(milliseconds: 350));
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(find.text(S.current.image_copyLink), findsOneWidget);
    expect(_overlay(tester).hasSelection, isTrue);
  });

  for (final gallery in [true, false]) {
    testWidgets('选字后${gallery ? '画廊' : '内存图'}更多面板保留完整分组', (tester) async {
      ShareUtils.debugPlatformOverride = TargetPlatform.android;
      addTearDown(() => ShareUtils.debugPlatformOverride = null);
      await _openViewer(tester, gallery: gallery);
      await tester.longPressAt(const Offset(140, 230));
      await _waitForSelection(tester);
      await tester.tap(findAppIcon(AppIcons.moreVert));
      await tester.pumpAndSettle();

      final labels = S.current;
      final quick = tester.widget<FluxQuickActionGroup>(
        find.byType(FluxQuickActionGroup),
      );
      expect(quick.actions.map((action) => action.label), [
        labels.image_copyImage,
        if (gallery) labels.image_copyLink,
        labels.common_shareImage,
      ]);

      Element groupOf(String label) =>
          tester.element(find.widgetWithText(FluxListGroup, label));
      final tools = groupOf(labels.imageUpload_editImage);
      expect(groupOf(labels.imageViewer_recognizeText), same(tools));
      expect(groupOf(labels.imageViewer_translateImage), same(tools));
      final saves = groupOf(labels.share_saveToGallery);
      expect(saves, isNot(same(tools)));
      if (gallery) {
        expect(groupOf(labels.sticker_saveImageAsSticker), same(saves));
        expect(groupOf(labels.common_exitPreview), isNot(same(saves)));
      } else {
        expect(find.text(labels.image_copyLink), findsNothing);
        expect(find.text(labels.sticker_saveImageAsSticker), findsNothing);
      }
      expect(find.text(labels.imageViewer_directTextSelect), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byType(FluxQuickActionGroup), findsNothing);
      expect(_overlay(tester).hasSelection, isTrue);
    });
  }

  testWidgets('动图完整菜单保留编辑并回复提示，点击只执行一次且不退出看图', (tester) async {
    await _openViewer(tester, gallery: true);
    final labels = S.current;
    var edits = 0;
    ImageContextMenu.show(
      context: tester.element(find.byType(ImageViewerPage)),
      imageUrl: 'https://example.test/reply.gif',
      showViewFullImage: false,
      editLabel: labels.imageViewer_editReply,
      editHint: labels.imageViewer_editFrameHint,
      onEdit: () => edits++,
    );
    await tester.pumpAndSettle();
    final edit = find.widgetWithText(FluxListRow, labels.imageViewer_editReply);
    expect(
      find.descendant(
        of: edit,
        matching: find.text(labels.imageViewer_editFrameHint),
      ),
      findsOneWidget,
    );
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(edits, 1);
    expect(edit, findsNothing);
    expect(find.byType(ImageViewerPage), findsOneWidget);
  });

  testWidgets('普通看图和选字时都能从更多复制链接，选字时保留完整图片操作', (tester) async {
    final service = await _openViewer(tester, gallery: true);
    for (final selected in [false, true]) {
      if (selected) {
        await tester.longPressAt(const Offset(140, 230));
        await _waitForSelection(tester);
      }
      await tester.tap(findAppIcon(AppIcons.moreVert));
      await tester.pumpAndSettle();
      expect(find.text(S.current.image_copyLink), findsOneWidget);
      expect(find.text(S.current.sticker_saveImageAsSticker), findsOneWidget);
      expect(find.text(S.current.imageViewer_directTextSelect), findsOneWidget);
      if (selected) {
        expect(find.text(S.current.imageViewer_translateImage), findsOneWidget);
        expect(find.text(S.current.imageUpload_editImage), findsOneWidget);
      }
      await tester.tap(find.text(S.current.image_copyLink));
      await tester.pumpAndSettle();
      expect(
        (await Clipboard.getData('text/plain'))?.text,
        'https://example.test/ocr-first-800.png',
      );
      if (selected) expect(_overlay(tester).hasSelection, isTrue);
    }
    expect(service.calls, 1);
  });

  Future<void> expectImageMenu(WidgetTester tester) async {
    for (
      var i = 0;
      i < 40 && find.text(S.current.image_copyImage).evaluate().isEmpty;
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pumpAndSettle();
    expect(find.byType(ImageLiveOverlay), findsNothing);
    expect(find.text(S.current.image_copyImage), findsOneWidget);
    expect(
      find.widgetWithText(FluxListGroup, S.current.imageViewer_recognizeText),
      findsOneWidget,
    );
    expect(find.text(S.current.imageViewer_directTextSelect), findsNothing);
  }

  testWidgets('长按行间留白不会被附近文字吸附，内存图片菜单仍能复制图片', (tester) async {
    await _openViewer(tester, gallery: false);
    await tester.longPressAt(const Offset(140, 246));
    await expectImageMenu(tester);
  });

  testWidgets('长按文字时识别失败也能使用完整的图片菜单', (tester) async {
    final service = _StubOcrService(failRecognition: true);
    await _openViewer(tester, gallery: true, ocrService: service);
    await tester.longPressAt(const Offset(140, 230));
    await expectImageMenu(tester);
    expect(service.calls, 1);
    expect(find.text(S.current.image_copyLink), findsOneWidget);
    expect(find.text(S.current.sticker_saveImageAsSticker), findsOneWidget);
  });

  for (final gallery in [false, true]) {
    testWidgets('${gallery ? '画廊' : '内存图片'}复制后可以再次长按其他行，无需重新识别', (
      tester,
    ) async {
      final service = await _openViewer(tester, gallery: gallery);
      for (final (point, expected) in [
        (const Offset(140, 230), 'Hello'),
        (const Offset(140, 410), 'World'),
        (const Offset(140, 230), 'Hello'),
      ]) {
        await tester.longPressAt(point);
        await _waitForSelection(tester);
        expect(await _overlay(tester).copySelectionIfAny(), isTrue);
        expect((await Clipboard.getData('text/plain'))?.text, expected);
        await tester.pump();
        expect(_overlay(tester).hasSelection, isFalse);
      }
      expect(service.calls, 1);
      await tester.pumpWidget(const SizedBox.shrink());
      expect(tester.takeException(), isNull);
    });
  }

  for (final start in [const Offset(140, 230), const Offset(300, 600)]) {
    testWidgets('识字模式从${start.dy == 230 ? '文字' : '空白'}处横滑直接切图，下一张仍可长按', (
      tester,
    ) async {
      final service = await _openViewer(tester, gallery: true);
      await tester.longPressAt(const Offset(140, 230));
      await _waitForSelection(tester);

      await tester.dragFrom(start, const Offset(-300, 0));
      await tester.pumpAndSettle();
      expect(find.text('2 / 2'), findsOneWidget);
      expect(find.byType(ImageViewerPage), findsOneWidget);
      expect(find.byType(ImageLiveOverlay), findsNothing);

      await tester.longPressAt(const Offset(140, 410));
      await _waitForSelection(tester);
      expect(service.calls, 2);
      await tester.dragFrom(const Offset(300, 600), const Offset(300, 0));
      await tester.pumpAndSettle();
      expect(find.text('1 / 2'), findsOneWidget);
      expect(find.byType(ImageViewerPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('识别中再次长按新行不受缩放影响，复制后不会被后续结果重新选中', (tester) async {
    final service = _StubOcrService(streaming: true);
    await _openViewer(tester, gallery: false, ocrService: service);
    await tester.longPressAt(const Offset(140, 230));
    await _waitForSelection(tester);

    await tester.longPressAt(const Offset(140, 410));
    tester
        .widget<GestureImageView>(find.byType(GestureImageView))
        .controller
        .zoomTo(2, focalPoint: Offset.zero);
    await tester.pump();
    service.publishPartial!(service.result);
    await tester.pump();
    expect(await _overlay(tester).copySelectionIfAny(), isTrue);
    expect((await Clipboard.getData('text/plain'))?.text, 'World');

    service.publishPartial!(service.result);
    await tester.pump();
    expect(_overlay(tester).hasSelection, isFalse);
    service.completion.complete(service.result);
    await tester.pump();
    expect(_overlay(tester).hasSelection, isFalse);
    expect(service.calls, 1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('已有选区时长按空白打开菜单，继续移动不会修改原选区', (tester) async {
    await _openViewer(tester, gallery: false);
    await tester.longPressAt(const Offset(140, 230));
    await _waitForSelection(tester);

    final hold = await tester.startGesture(const Offset(300, 600));
    await tester.pump(const Duration(milliseconds: 600));
    await hold.moveTo(const Offset(240, 425));
    await hold.up();
    await tester.pumpAndSettle();
    expect(await _overlay(tester).copySelectionIfAny(), isTrue);
    expect((await Clipboard.getData('text/plain'))?.text, 'Hello');
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  testWidgets('首次长按可不抬手跨行划选，随后仍可拖手柄调整选区', (tester) async {
    await _openViewer(tester, gallery: true);
    final hold = await tester.startGesture(const Offset(140, 230));
    await tester.pump(const Duration(milliseconds: 600));
    await _waitForSelection(tester);
    await hold.moveTo(const Offset(240, 425));
    await tester.pump();
    await hold.up();
    await tester.pump();
    expect(await _overlay(tester).copySelectionIfAny(), isTrue);
    final copied = (await Clipboard.getData('text/plain'))!.text!;
    expect(copied, contains('Hello'));
    expect(copied, contains('World'));

    await tester.longPressAt(const Offset(140, 230));
    await _waitForSelection(tester);
    await tester.dragFrom(const Offset(250, 230), const Offset(-10, 195));
    await tester.pump(const Duration(milliseconds: 100));
    expect(await _overlay(tester).copySelectionIfAny(), isTrue);
    expect((await Clipboard.getData('text/plain'))?.text, copied);
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });
}
