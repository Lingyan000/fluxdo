import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import '../helpers/flux_button_finder.dart';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/forum_preferences/preference_actions.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/settings/definitions/appearance_defs.dart';
import 'package:fluxdo/widgets/markdown_editor/image_upload_dialog.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

const _testPng1x1 = <int>[
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a,
  0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4,
  0x89, 0x00, 0x00, 0x00, 0x0a, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9c, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0d, 0x0a, 0x2d, 0xb4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae,
  0x42, 0x60, 0x82,
];

Widget _wrapApp(Widget child, {TextScaler? textScaler}) {
  return TranslationProvider(
    child: AppWindow(
      navigatorKey: navigatorKey,
      builder: textScaler == null
          ? null
          : (context, inner) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: textScaler),
              child: inner!,
            ),
      home: FluxScaffold(body: child),
    ),
  );
}

Directory _createTempDir(String prefix) {
  final dir = Directory.systemTemp.createTempSync(prefix);
  addTearDown(() {
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
    try {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    } catch (_) {}
  });
  return dir;
}

Future<void> _writeSyntheticPng(
  File file, {
  required int width,
  required int height,
  required void Function(Canvas canvas, Size size) paint,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  paint(canvas, Size(width.toDouble(), height.toDouble()));
  final picture = recorder.endRecording();
  ui.Image? image;
  try {
    image = await picture.toImage(width, height);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    await file.writeAsBytes(data!.buffer.asUint8List());
  } finally {
    image?.dispose();
    picture.dispose();
  }
}

Future<void> _pumpUntilCondition(
  WidgetTester tester,
  bool Function() condition, {
  int maxSteps = 200,
  String? timeoutMessage,
}) async {
  for (var i = 0; i < maxSteps; i++) {
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump();
  }
  throw StateError(timeoutMessage ?? '等待条件超时');
}

Future<ui.Image> _waitForDecodedImage(
  WidgetTester tester,
  Finder imageFinder, {
  String? timeoutMessage,
}) async {
  ui.Image? decoded;
  await _pumpUntilCondition(
    tester,
    () {
      if (imageFinder.evaluate().isEmpty) return false;
      final rawFinder = find.descendant(
        of: imageFinder,
        matching: find.byType(RawImage),
      );
      if (rawFinder.evaluate().isEmpty) return false;
      decoded = tester.widget<RawImage>(rawFinder).image;
      return decoded != null;
    },
    timeoutMessage: timeoutMessage ?? '等待图片完成解码超时',
  );
  return decoded!;
}

Future<(int r, int g, int b, int a)> _samplePixel(
  WidgetTester tester,
  ui.Image image,
  int x,
  int y,
) async {
  final bytes = (await tester.runAsync(
    () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
  ))!;
  final offset = (y * image.width + x) * 4;
  return (
    bytes.getUint8(offset),
    bytes.getUint8(offset + 1),
    bytes.getUint8(offset + 2),
    bytes.getUint8(offset + 3),
  );
}

AdaptiveFileImage _expectAdaptiveFileImage(
  Image imageWidget, {
  required AdaptiveImageDownsampleMode mode,
  int? expectedTargetWidth,
  int? expectedTargetHeight,
  int? minTarget,
  int? maxTarget,
}) {
  expect(
    imageWidget.image,
    isA<AdaptiveFileImage>(),
    reason: '本地预览必须使用比例自适应下采样 AdaptiveFileImage',
  );
  final provider = imageWidget.image as AdaptiveFileImage;
  expect(provider.mode, mode);
  if (expectedTargetWidth != null) {
    expect(provider.targetWidth, expectedTargetWidth);
  }
  if (expectedTargetHeight != null) {
    expect(provider.targetHeight, expectedTargetHeight);
  }
  if (minTarget != null) {
    expect(provider.targetWidth, greaterThanOrEqualTo(minTarget));
    expect(provider.targetHeight, greaterThanOrEqualTo(minTarget));
  }
  if (maxTarget != null) {
    expect(provider.targetWidth, lessThanOrEqualTo(maxTarget));
    expect(provider.targetHeight, lessThanOrEqualTo(maxTarget));
  }
  return provider;
}

void main() {
  group('P-P0-5 批量选图防 OOM 与比例自适应下采样', () {
    testWidgets(
      'MultiImageUploadDialog 60 张图共享 CustomScrollView 关闭 shrinkWrap 恢复视口虚拟化',
      (tester) async {
        tester.view.physicalSize = const Size(1170, 2532);
        tester.view.devicePixelRatio = 3.0;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues(const {});
        final tempDir = _createTempDir('batch6_multi_60_');
        final paths = <String>[];
        final names = <String>[];
        await tester.runAsync(() async {
          for (var i = 0; i < 60; i++) {
            final name = 'photo_${i.toString().padLeft(2, '0')}.png';
            final file = File('${tempDir.path}/$name');
            await file.writeAsBytes(_testPng1x1);
            paths.add(file.path);
            names.add(name);
          }
        });

        await tester.pumpWidget(
          _wrapApp(
            MultiImageUploadDialog(imagePaths: paths, imageNames: names),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);

        final scrollViewFinder = find.byType(CustomScrollView);
        expect(scrollViewFinder, findsOneWidget);
        final scrollView = tester.widget<CustomScrollView>(scrollViewFinder);
        expect(
          scrollView.shrinkWrap,
          isFalse,
          reason: '必须关闭 shrinkWrap 以恢复按需视口虚拟化',
        );
        expect(find.byType(SliverGrid), findsOneWidget);

        final viewportSize = tester.getSize(scrollViewFinder);
        expect(viewportSize.height, greaterThan(0));
        expect(viewportSize.height, lessThan(844 * 0.6));

        final expectedTileExtent = (viewportSize.width - 16) / 3;
        final expectedTargetExtent = (expectedTileExtent * 3.0).round().clamp(
          64,
          1024,
        );

        final initialImages = tester
            .widgetList<Image>(find.byType(Image))
            .toList();
        expect(initialImages, isNotEmpty);
        expect(
          initialImages.length,
          lessThan(24),
          reason: '60 张图首帧仅应挂载视口及相邻缓冲内缩略图，远少于全量 60 张',
        );

        final beforePaths = <String>{};
        for (final image in initialImages) {
          final provider = _expectAdaptiveFileImage(
            image,
            mode: AdaptiveImageDownsampleMode.cover,
            expectedTargetWidth: expectedTargetExtent,
            expectedTargetHeight: expectedTargetExtent,
            minTarget: 64,
            maxTarget: 1024,
          );
          beforePaths.add(provider.file.path);
        }

        // 向下滚动后，仍保持常量级视口挂载，且按需切换到后序图片。
        await tester.drag(scrollViewFinder, const Offset(0, -600));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        final afterImages = tester
            .widgetList<Image>(find.byType(Image))
            .toList();
        expect(afterImages, isNotEmpty);
        expect(afterImages.length, lessThan(24));

        final afterPaths = <String>{};
        for (final image in afterImages) {
          final provider = _expectAdaptiveFileImage(
            image,
            mode: AdaptiveImageDownsampleMode.cover,
            expectedTargetWidth: expectedTargetExtent,
            expectedTargetHeight: expectedTargetExtent,
          );
          afterPaths.add(provider.file.path);
        }
        expect(
          afterPaths.difference(beforePaths),
          isNotEmpty,
          reason: '滚动后应按需构建新的后序缩略图',
        );
      },
    );

    testWidgets('MultiImageUploadDialog 少量图片保持单行紧凑高度且零溢出', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues(const {});
      final tempDir = _createTempDir('batch6_multi_2_');
      final paths = <String>[];
      final names = <String>[];
      await tester.runAsync(() async {
        for (var i = 0; i < 2; i++) {
          final name = 'compact_$i.png';
          final file = File('${tempDir.path}/$name');
          await file.writeAsBytes(_testPng1x1);
          paths.add(file.path);
          names.add(name);
        }
      });

      await tester.pumpWidget(
        _wrapApp(MultiImageUploadDialog(imagePaths: paths, imageNames: names)),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      final scrollViewFinder = find.byType(CustomScrollView);
      final scrollView = tester.widget<CustomScrollView>(scrollViewFinder);
      expect(scrollView.shrinkWrap, isFalse);
      expect(find.byType(Image), findsNWidgets(2));
      expect(findAppIcon(AppIcons.close), findsNWidgets(2));
      expect(find.byType(FluxSlider), findsOneWidget);

      final viewportSize = tester.getSize(scrollViewFinder);
      final tileSize = tester.getSize(find.byType(Image).first);
      final expectedRowHeight = (viewportSize.width - 16) / 3;
      expect(tileSize.height, closeTo(expectedRowHeight, 0.5));
      expect(
        viewportSize.height,
        lessThan(300),
        reason: '2 张图时弹窗高度应紧凑贴合单行网格与底部控件，绝不撑满整屏',
      );
    });

    testWidgets(
      'Blocker #2: 真实 10:1 横图、1:10 竖图与 4:3 大图在 cover/contain 下比例自适应下采样且不失真、提交保留原图',
      (tester) async {
        SharedPreferences.setMockInitialValues(const {});
        final tempDir = _createTempDir('batch6_adaptive_aspect_');
        final wideFile = File('${tempDir.path}/wide_10_1.png');
        final tallFile = File('${tempDir.path}/tall_1_10.png');
        final photoFile = File('${tempDir.path}/photo_4_3.png');

        // 构造三张带高对比度中心裁切特征的真实 PNG 文件：
        // - wide 2000×200：两侧绿，中心 200×200 上半红、下半蓝
        // - tall 200×2000：上下绿，中心 200×200 左半红、右半蓝
        // - photo 2000×1500：左红右蓝
        await tester.runAsync(() async {
          await _writeSyntheticPng(
            wideFile,
            width: 2000,
            height: 200,
            paint: (canvas, size) {
              canvas.drawRect(
                Offset.zero & size,
                Paint()..color = const Color(0xFF00FF00),
              );
              canvas.drawRect(
                const Rect.fromLTWH(900, 0, 200, 100),
                Paint()..color = const Color(0xFFFF0000),
              );
              canvas.drawRect(
                const Rect.fromLTWH(900, 100, 200, 100),
                Paint()..color = const Color(0xFF0000FF),
              );
            },
          );
          await _writeSyntheticPng(
            tallFile,
            width: 200,
            height: 2000,
            paint: (canvas, size) {
              canvas.drawRect(
                Offset.zero & size,
                Paint()..color = const Color(0xFF00FF00),
              );
              canvas.drawRect(
                const Rect.fromLTWH(0, 900, 100, 200),
                Paint()..color = const Color(0xFFFF0000),
              );
              canvas.drawRect(
                const Rect.fromLTWH(100, 900, 100, 200),
                Paint()..color = const Color(0xFF0000FF),
              );
            },
          );
          await _writeSyntheticPng(
            photoFile,
            width: 2000,
            height: 1500,
            paint: (canvas, size) {
              canvas.drawRect(
                const Rect.fromLTWH(0, 0, 1000, 1500),
                Paint()..color = const Color(0xFFFF0000),
              );
              canvas.drawRect(
                const Rect.fromLTWH(1000, 0, 1000, 1500),
                Paint()..color = const Color(0xFF0000FF),
              );
            },
          );
        });

        // 1. 多图网格（cover，2x 手机，单格目标像素约 164×164）：
        //    2000×200 缩至 1640×164（短边满格不模糊），200×2000 缩至 164×1640，2000×1500 缩至 ~219×164。
        tester.view.physicalSize = const Size(780, 1688);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          _wrapApp(
            MultiImageUploadDialog(
              imagePaths: [wideFile.path, tallFile.path, photoFile.path],
              imageNames: const [
                'wide_10_1.png',
                'tall_1_10.png',
                'photo_4_3.png',
              ],
            ),
          ),
        );
        await tester.pump();

        final multiImageFinder = find.byType(Image);
        expect(multiImageFinder, findsNWidgets(3));
        final targetGridExtent =
            (tester.getSize(multiImageFinder.first).width * 2.0)
                .round()
                .clamp(64, 1024);

        final wideGridDecoded = await _waitForDecodedImage(
          tester,
          multiImageFinder.at(0),
        );
        final tallGridDecoded = await _waitForDecodedImage(
          tester,
          multiImageFinder.at(1),
        );
        final photoGridDecoded = await _waitForDecodedImage(
          tester,
          multiImageFinder.at(2),
        );

        expect(wideGridDecoded.height, targetGridExtent);
        expect(wideGridDecoded.width, targetGridExtent * 10);
        expect(tallGridDecoded.width, targetGridExtent);
        expect(tallGridDecoded.height, targetGridExtent * 10);
        expect(photoGridDecoded.height, targetGridExtent);
        expect(
          photoGridDecoded.width,
          (2000 * targetGridExtent / 1500).round(),
        );

        // 验证 10:1 超宽图在多图 cover 裁切区中心像素清晰分明（上半纯红、下半纯蓝、左侧纯绿）。
        final wideTopPixel = await _samplePixel(
          tester,
          wideGridDecoded,
          wideGridDecoded.width ~/ 2,
          wideGridDecoded.height ~/ 4,
        );
        final wideBottomPixel = await _samplePixel(
          tester,
          wideGridDecoded,
          wideGridDecoded.width ~/ 2,
          (wideGridDecoded.height * 3) ~/ 4,
        );
        final wideLeftPixel = await _samplePixel(
          tester,
          wideGridDecoded,
          wideGridDecoded.width ~/ 8,
          wideGridDecoded.height ~/ 2,
        );
        expect(wideTopPixel.$1, greaterThan(230));
        expect(wideTopPixel.$3, lessThan(25));
        expect(wideBottomPixel.$3, greaterThan(230));
        expect(wideBottomPixel.$1, lessThan(25));
        expect(wideLeftPixel.$2, greaterThan(230));

        // 2. 背景预览行（cover，2x -> 112×112）：
        //    2000×200 -> 1120×112，200×2000 -> 112×1120，2000×1500 -> 149×112。
        for (final (file, expectedW, expectedH) in [
          (wideFile, 1120, 112),
          (tallFile, 112, 1120),
          (photoFile, 149, 112),
        ]) {
          await tester.pumpWidget(
            _wrapApp(
              BackgroundImagePreviewRow(
                key: ValueKey('bg_${file.path}'),
                imagePath: file.path,
                onChangeImage: () {},
                fileExistsChecker: (_) async => true,
              ),
            ),
          );
          await tester.pump();
          await tester.pump();
          final decoded = await _waitForDecodedImage(tester, find.byType(Image));
          expect(decoded.width, expectedW);
          expect(decoded.height, expectedH);
        }

        // 3. 头像预览（cover，1x -> 240×240）：
        //    2000×200 短边 200 <= 240 不下采样保持 2000×200（绝不被压糊）；
        //    200×2000 短边 200 <= 240 保持 200×2000；
        //    2000×1500 等比下采样为 320×240。
        tester.view.physicalSize = const Size(800, 1000);
        tester.view.devicePixelRatio = 1.0;

        for (final (file, expectedW, expectedH) in [
          (wideFile, 2000, 200),
          (tallFile, 200, 2000),
          (photoFile, 320, 240),
        ]) {
          await tester.pumpWidget(
            _wrapApp(
              AvatarPreviewDialog(
                key: ValueKey('avatar_${file.path}'),
                imagePath: file.path,
              ),
            ),
          );
          await tester.pump();
          final decoded = await _waitForDecodedImage(tester, find.byType(Image));
          expect(decoded.width, expectedW);
          expect(decoded.height, expectedH);
        }

        // 4. 单图确认弹窗（contain，1x 固定预览框 400×200）：
        //    2000×200 -> 400×40；
        //    200×2000 -> 20×200（严格约束高度，彻底防止超高图过解码）；
        //    2000×1500 -> 267×200；且点击上传提交仍传递完整原图。
        for (final (file, expectedW, expectedH) in [
          (wideFile, 400, 40),
          (tallFile, 20, 200),
          (photoFile, 267, 200),
        ]) {
          await tester.pumpWidget(
            _wrapApp(
              ImageUploadDialog(
                key: ValueKey('single_${file.path}'),
                imagePath: file.path,
                imageName: 'test.png',
              ),
            ),
          );
          await tester.pump();
          _expectAdaptiveFileImage(
            tester.widget<Image>(find.byType(Image)),
            mode: AdaptiveImageDownsampleMode.contain,
            expectedTargetWidth: 400,
            expectedTargetHeight: 200,
          );
          final decoded = await _waitForDecodedImage(tester, find.byType(Image));
          expect(decoded.width, expectedW);
          expect(decoded.height, expectedH);
        }

        // 验证单图提交仍传递完整原图路径且原图字节未受预览下采样影响。
        String? compressedInputPath;
        ImageUploadResult? submitted;
        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (ctx) => FluxButton(
                onPressed: () {
                  unawaited(
                    showInteractionDialog<ImageUploadResult>(
                      context: ctx,
                      builder: (_) => ImageUploadDialog(
                        imagePath: photoFile.path,
                        imageName: 'photo_4_3.png',
                        debugCompress: (sourcePath, _) async {
                          compressedInputPath = sourcePath;
                          return sourcePath;
                        },
                      ),
                    ).then((value) => submitted = value),
                  );
                },
                child: const Text('open_single'),
              ),
            ),
          ),
        );
        await tester.tap(find.text('open_single'));
        await tester.pumpAndSettle();
        await _waitForDecodedImage(tester, find.byType(Image));

        await tester.tap(
          findFluxButton(FluxButtonVariant.filled, S.current.common_upload),
        );
        await _pumpUntilCondition(
          tester,
          () => submitted != null,
          timeoutMessage: '单图提交超时',
        );
        expect(compressedInputPath, photoFile.path);
        expect(submitted!.path, photoFile.path);

        // 读取磁盘原图确认其固有分辨率仍为完整 2000×1500。
        final originalDims = await tester.runAsync(() async {
          final buffer = await ui.ImmutableBuffer.fromFilePath(photoFile.path);
          ui.ImageDescriptor? descriptor;
          try {
            descriptor = await ui.ImageDescriptor.encoded(buffer);
            return (descriptor.width, descriptor.height);
          } finally {
            descriptor?.dispose();
            buffer.dispose();
          }
        });
        expect(originalDims, (2000, 1500));
      },
    );

    testWidgets(
      'Blocker #4: 低高度横屏（640×320）且文件大小加载完成后零溢出，可滚动至末图与滑块并提交',
      (tester) async {
        tester.view.physicalSize = const Size(640, 320);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues(const {});
        final tempDir = _createTempDir('batch6_landscape_low_');
        final paths = <String>[];
        final names = <String>[];
        await tester.runAsync(() async {
          for (var i = 0; i < 9; i++) {
            final name = 'low_$i.png';
            final file = File('${tempDir.path}/$name');
            await file.writeAsBytes(_testPng1x1);
            paths.add(file.path);
            names.add(name);
          }
        });

        final flutterErrors = <FlutterErrorDetails>[];
        final previousOnError = FlutterError.onError;
        FlutterError.onError = flutterErrors.add;
        try {
          List<ImageUploadResult>? results;
          await tester.pumpWidget(
            _wrapApp(
              Builder(
                builder: (ctx) => FluxButton(
                  onPressed: () {
                    unawaited(
                      showInteractionDialog<List<ImageUploadResult>>(
                        context: ctx,
                        builder: (_) => MultiImageUploadDialog(
                          imagePaths: paths,
                          imageNames: names,
                          debugCompress: (sourcePath, _) async => sourcePath,
                        ),
                      ).then((value) => results = value),
                    );
                  },
                  child: const Text('open_low_landscape'),
                ),
              ),
            ),
          );

          await tester.tap(find.text('open_low_landscape'));
          await tester.pumpAndSettle();

          // 等待 _loadAllSizes() 加载全部真实文件大小。
          await _pumpUntilCondition(
            tester,
            () => find.text('${_testPng1x1.length} B').evaluate().isNotEmpty,
            timeoutMessage: '等待文件大小加载完成超时',
          );
          await tester.pumpAndSettle();

          expect(
            flutterErrors,
            isEmpty,
            reason: '低高度横屏及文件大小加载完成后绝不能触发 RenderFlex 溢出或布局异常',
          );

          final scrollViewFinder = find.byType(CustomScrollView);
          expect(scrollViewFinder, findsOneWidget);
          expect(
            tester.getSize(scrollViewFinder).height,
            greaterThan(40),
            reason: '低高度横屏下滚动视口与缩略图网格不得被压成 0',
          );

          final scrollableFinder = find.descendant(
            of: scrollViewFinder,
            matching: find.byType(Scrollable),
          );

          // 滚动到底部确认能到达末张图、质量滑块及总大小信息，并确保滑块真正进入可见视口。
          var sawLastImage = false;
          for (var step = 0; step < 30; step++) {
            for (final image in tester.widgetList<Image>(find.byType(Image))) {
              final provider = image.image;
              if (provider is AdaptiveFileImage &&
                  provider.file.path == paths.last) {
                sawLastImage = true;
              }
            }
            if (find.byType(FluxSlider).evaluate().isNotEmpty && sawLastImage) {
              break;
            }
            await tester.drag(scrollableFinder, const Offset(0, -80));
            await tester.pump();
          }
          await tester.ensureVisible(find.byType(FluxSlider));
          await tester.pumpAndSettle();

          expect(sawLastImage, isTrue, reason: '低高度横屏应能顺滑滚动看到最后一张图片');
          expect(find.byType(FluxSlider), findsOneWidget);
          expect(
            tester
                .getRect(scrollViewFinder)
                .overlaps(tester.getRect(find.byType(FluxSlider))),
            isTrue,
          );
          await tester.ensureVisible(
            findAppIcon(AppIcons.imageSize),
          );
          await tester.pumpAndSettle();
          expect(
            findAppIcon(AppIcons.imageSize),
            findsOneWidget,
          );
          expect(flutterErrors, isEmpty);

          // 点击提交并验证全部 9 张图按原 sourceIndex 完整返回。
          await tester.tap(
            find.descendant(
              of: find.byType(FluxAlertDialog),
              matching: findFluxButton(FluxButtonVariant.filled),
            ),
          );
          await _pumpUntilCondition(
            tester,
            () => results != null,
            timeoutMessage: '低高度横屏点击提交超时',
          );
          await tester.pumpAndSettle();

          expect(flutterErrors, isEmpty);
          expect(results, hasLength(9));
          expect(
            results!.map((e) => e.sourceIndex).toList(),
            List.generate(9, (i) => i),
          );
        } finally {
          FlutterError.onError = previousOnError;
        }
      },
    );

    testWidgets(
      'Blocker #4: 放大字体（1.8x）且文件大小加载完成后零溢出，可滚动操作质量滑块并提交',
      (tester) async {
        tester.view.physicalSize = const Size(390, 640);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues(const {});
        final tempDir = _createTempDir('batch6_large_font_');
        final paths = <String>[];
        final names = <String>[];
        await tester.runAsync(() async {
          for (var i = 0; i < 9; i++) {
            final name = 'font_$i.png';
            final file = File('${tempDir.path}/$name');
            await file.writeAsBytes(_testPng1x1);
            paths.add(file.path);
            names.add(name);
          }
        });

        final flutterErrors = <FlutterErrorDetails>[];
        final previousOnError = FlutterError.onError;
        FlutterError.onError = flutterErrors.add;
        try {
          List<ImageUploadResult>? results;
          int? submittedQuality;
          await tester.pumpWidget(
            _wrapApp(
              Builder(
                builder: (ctx) => FluxButton(
                  onPressed: () {
                    unawaited(
                      showInteractionDialog<List<ImageUploadResult>>(
                        context: ctx,
                        builder: (_) => MultiImageUploadDialog(
                          imagePaths: paths,
                          imageNames: names,
                          debugCompress: (sourcePath, quality) async {
                            submittedQuality = quality;
                            return sourcePath;
                          },
                        ),
                      ).then((value) => results = value),
                    );
                  },
                  child: const Text('open_large_font'),
                ),
              ),
              textScaler: const TextScaler.linear(1.8),
            ),
          );

          await tester.tap(find.text('open_large_font'));
          await tester.pumpAndSettle();

          // 等待 _loadAllSizes() 异步加载文件大小。
          await _pumpUntilCondition(
            tester,
            () => find.text('${_testPng1x1.length} B').evaluate().isNotEmpty,
            timeoutMessage: '等待大字体场景文件大小加载完成超时',
          );
          await tester.pumpAndSettle();

          expect(
            flutterErrors,
            isEmpty,
            reason: '1.8x 大字体及文件大小加载完成后不得出现纵向或横向 RenderFlex 溢出',
          );

          final scrollableFinder = find.descendant(
            of: find.byType(CustomScrollView),
            matching: find.byType(Scrollable),
          );

          // 滚动到底部显示末张图、滑块与总大小信息，并确保滑块处于可见视口可交互。
          var sawLastImage = false;
          for (var step = 0; step < 30; step++) {
            for (final image in tester.widgetList<Image>(find.byType(Image))) {
              final provider = image.image;
              if (provider is AdaptiveFileImage &&
                  provider.file.path == paths.last) {
                sawLastImage = true;
              }
            }
            if (find.byType(FluxSlider).evaluate().isNotEmpty &&
                find
                    .byIcon(Symbols.photo_size_select_large_rounded)
                    .evaluate()
                    .isNotEmpty &&
                sawLastImage) {
              break;
            }
            await tester.drag(scrollableFinder, const Offset(0, -100));
            await tester.pump();
          }
          await tester.ensureVisible(find.byType(FluxSlider));
          await tester.pumpAndSettle();

          expect(sawLastImage, isTrue);
          final sliderFinder = find.byType(FluxSlider);
          expect(sliderFinder, findsOneWidget);
          expect(
            findAppIcon(AppIcons.imageSize),
            findsOneWidget,
          );
          expect(flutterErrors, isEmpty);

          // 拖动质量滑块后再提交，验证滑块交互正常且零溢出。
          await tester.drag(sliderFinder, const Offset(-60, 0));
          await tester.pumpAndSettle();
          expect(flutterErrors, isEmpty);

          await tester.tap(
            find.descendant(
              of: find.byType(FluxAlertDialog),
              matching: findFluxButton(FluxButtonVariant.filled),
            ),
          );
          await _pumpUntilCondition(
            tester,
            () => results != null,
            timeoutMessage: '1.8x 大字体场景点击提交超时',
          );
          await tester.pumpAndSettle();

          expect(flutterErrors, isEmpty);
          expect(results, hasLength(9));
          expect(submittedQuality, isNotNull);
          expect(submittedQuality, lessThan(85));
        } finally {
          FlutterError.onError = previousOnError;
        }
      },
    );

    testWidgets(
      'Blocker #7(a): BackgroundSection exists() 挂起期间卸载后返回 false 绝不弹出选图器',
      (tester) async {
        SharedPreferences.setMockInitialValues(const {
          'bg_image_path': '/non_existent_bg_for_unmount_test.png',
          'theme_transparent': false,
        });
        final prefs = await SharedPreferences.getInstance();

        final existsCompleter = Completer<bool>();
        var existsCallCount = 0;
        var galleryImportCallCount = 0;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
            child: _wrapApp(
              BackgroundSection(
                fileExistsChecker: (_) {
                  existsCallCount++;
                  return existsCompleter.future;
                },
                importFromGallery: () async {
                  galleryImportCallCount++;
                  return '/should_never_be_called.png';
                },
              ),
            ),
          ),
        );
        await tester.pump();

        // 点击开启透明开关，进入异步 fileExistsChecker 挂起态。
        await tester.tap(find.text(S.current.appearance_styleTransparent));
        await tester.pump();
        expect(existsCallCount, 1);
        expect(galleryImportCallCount, 0);

        // 在 exists() 返回前卸载设置页。
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();

        // 随后异步 exists() 返回 false：因组件已卸载，绝不能继续弹出选图器。
        existsCompleter.complete(false);
        await tester.pump();
        await tester.pump();

        expect(
          galleryImportCallCount,
          0,
          reason: '设置页卸载后 exists() 返回 false 不得再唤起相册选图器',
        );
      },
    );

    testWidgets(
      'Blocker #7(b): BackgroundImagePreviewRow 有效背景 A 切 B 挂起帧到落地帧逐帧始终显示图像、零空白闪烁',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        final tempDir = _createTempDir('batch6_bg_no_flicker_');
        final fileA = File('${tempDir.path}/bg_a.png');
        final fileB = File('${tempDir.path}/bg_b.png');
        await tester.runAsync(() async {
          await _writeSyntheticPng(
            fileA,
            width: 112,
            height: 112,
            paint: (canvas, size) => canvas.drawRect(
              Offset.zero & size,
              Paint()..color = const Color(0xFFFF0000),
            ),
          );
          await _writeSyntheticPng(
            fileB,
            width: 112,
            height: 112,
            paint: (canvas, size) => canvas.drawRect(
              Offset.zero & size,
              Paint()..color = const Color(0xFF0000FF),
            ),
          );
        });

        final completerA = Completer<bool>();
        final completerB = Completer<bool>();

        Future<bool> checker(String path) {
          if (path == fileA.path) return completerA.future;
          if (path == fileB.path) return completerB.future;
          return Future.value(false);
        }

        // 1. 先加载有效背景 A 并等待 A 真正解码落地。
        await tester.pumpWidget(
          _wrapApp(
            BackgroundImagePreviewRow(
              imagePath: fileA.path,
              onChangeImage: () {},
              fileExistsChecker: checker,
            ),
          ),
        );
        completerA.complete(true);
        await tester.pump();
        await tester.pump();

        final decodedA = await _waitForDecodedImage(tester, find.byType(Image));
        expect(decodedA.width, 112);

        // 2. 切换为有效背景 B（completerB 挂起中）：逐帧检查绝不出现空白占位！
        await tester.pumpWidget(
          _wrapApp(
            BackgroundImagePreviewRow(
              imagePath: fileB.path,
              onChangeImage: () {},
              fileExistsChecker: checker,
            ),
          ),
        );

        for (var frame = 0; frame < 4; frame++) {
          expect(
            find.byType(Image),
            findsOneWidget,
            reason: '切图等待 B 核验期间第 $frame 帧必须保留旧图显示，不得闪烁空白占位',
          );
          final rawImage = tester.widget<RawImage>(
            find.descendant(
              of: find.byType(Image),
              matching: find.byType(RawImage),
            ),
          );
          expect(rawImage.image, isNotNull);
          expect(findAppIcon(AppIcons.imageBroken), findsNothing);
          expect(find.text(S.current.appearance_bgImage), findsOneWidget);
          await tester.pump(const Duration(milliseconds: 16));
        }

        // 3. B 核验返回 true：从切换瞬间到 B 解码落地的每一帧都始终保留有效图像帧（gaplessPlayback）。
        completerB.complete(true);
        await tester.pump();
        await tester.pump();

        ui.Image? settledImage;
        for (var step = 0; step < 100; step++) {
          expect(find.byType(Image), findsOneWidget);
          final imageWidget = tester.widget<Image>(find.byType(Image));
          final rawImage = tester.widget<RawImage>(
            find.descendant(
              of: find.byType(Image),
              matching: find.byType(RawImage),
            ),
          );
          expect(
            rawImage.image,
            isNotNull,
            reason: '经 gaplessPlayback 切换 B 解码期间每一帧都不得闪白',
          );
          expect(findAppIcon(AppIcons.imageBroken), findsNothing);
          final provider = imageWidget.image as AdaptiveFileImage;
          if (provider.file.path == fileB.path && rawImage.image != null) {
            final pixel = await _samplePixel(tester, rawImage.image!, 56, 56);
            if (pixel.$3 > 230 && pixel.$1 < 25) {
              settledImage = rawImage.image;
              break;
            }
          }
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump();
        }
        expect(settledImage, isNotNull, reason: '最终应无缝落地为蓝色背景 B');
      },
    );

    testWidgets(
      'BackgroundImagePreviewRow 异步代次隔离、重复 rebuild 零查盘与空路径/真实 File.exists() 行为',
      (tester) async {
        tester.view.physicalSize = const Size(800, 1200);
        tester.view.devicePixelRatio = 2.0;
        addTearDown(tester.view.reset);

        final tempDir = _createTempDir('batch6_bg_epoch_');
        final existingFile = File('${tempDir.path}/bg_a.png');
        await tester.runAsync(() => existingFile.writeAsBytes(_testPng1x1));
        final pathB = '${tempDir.path}/bg_b.png';
        final pathC = '${tempDir.path}/bg_c.png';
        final pathD = '${tempDir.path}/bg_d.png';

        final requestedPaths = <String>[];
        final pending = <String, List<Completer<bool>>>{};

        Future<bool> checker(String path) {
          requestedPaths.add(path);
          final completer = Completer<bool>();
          pending.putIfAbsent(path, () => <Completer<bool>>[]).add(completer);
          return completer.future;
        }

        // 1. 首帧异步核验挂起期间：不阻塞、不误闪缺失报错图标与红字。
        await tester.pumpWidget(
          _wrapApp(
            BackgroundImagePreviewRow(
              imagePath: existingFile.path,
              onChangeImage: () {},
              fileExistsChecker: checker,
            ),
          ),
        );
        expect(requestedPaths, [existingFile.path]);
        expect(find.byType(Image), findsNothing);
        expect(findAppIcon(AppIcons.imageBroken), findsNothing);
        expect(find.text(S.current.appearance_bgImage), findsOneWidget);

        // 2. 返回 true 后展示 AdaptiveFileImage(112×112, cover)。
        pending[existingFile.path]!.single.complete(true);
        await tester.pump();
        await tester.pump();
        expect(find.byType(Image), findsOneWidget);
        _expectAdaptiveFileImage(
          tester.widget<Image>(find.byType(Image)),
          mode: AdaptiveImageDownsampleMode.cover,
          expectedTargetWidth: 112,
          expectedTargetHeight: 112,
        );

        // 3. 路径未变重复 rebuild（如拖动滑块）绝不重复查盘。
        await tester.pumpWidget(
          _wrapApp(
            BackgroundImagePreviewRow(
              imagePath: existingFile.path,
              onChangeImage: () {},
              fileExistsChecker: checker,
            ),
          ),
        );
        expect(requestedPaths, [existingFile.path]);

        // 4. 快速切换路径 B -> C：先完成 C=false，后完成过期的 B=true，旧结果不得覆盖 C。
        await tester.pumpWidget(
          _wrapApp(
            BackgroundImagePreviewRow(
              imagePath: pathB,
              onChangeImage: () {},
              fileExistsChecker: checker,
            ),
          ),
        );
        await tester.pumpWidget(
          _wrapApp(
            BackgroundImagePreviewRow(
              imagePath: pathC,
              onChangeImage: () {},
              fileExistsChecker: checker,
            ),
          ),
        );
        expect(requestedPaths, [existingFile.path, pathB, pathC]);

        pending[pathC]!.single.complete(false);
        await tester.pump();
        await tester.pump();
        expect(find.byType(Image), findsNothing);
        expect(findAppIcon(AppIcons.imageBroken), findsOneWidget);
        expect(find.text(S.current.appearance_bgMissing), findsOneWidget);

        pending[pathB]!.single.complete(true);
        await tester.pump();
        await tester.pump();
        expect(find.byType(Image), findsNothing);
        expect(findAppIcon(AppIcons.imageBroken), findsOneWidget);
        expect(find.text(S.current.appearance_bgMissing), findsOneWidget);

        // 5. 反向代次隔离：快速切换 D -> existingFile，后返回的过期 D=false 不得覆盖有效预览。
        await tester.pumpWidget(
          _wrapApp(
            BackgroundImagePreviewRow(
              imagePath: pathD,
              onChangeImage: () {},
              fileExistsChecker: checker,
            ),
          ),
        );
        await tester.pumpWidget(
          _wrapApp(
            BackgroundImagePreviewRow(
              imagePath: existingFile.path,
              onChangeImage: () {},
              fileExistsChecker: checker,
            ),
          ),
        );
        pending[existingFile.path]!.last.complete(true);
        await tester.pump();
        await tester.pump();
        expect(find.byType(Image), findsOneWidget);

        pending[pathD]!.single.complete(false);
        await tester.pump();
        await tester.pump();
        expect(find.byType(Image), findsOneWidget);

        // 6. 路径置空零 I/O 直接展示缺失态。
        final countBeforeNull = requestedPaths.length;
        await tester.pumpWidget(
          _wrapApp(
            BackgroundImagePreviewRow(
              imagePath: null,
              onChangeImage: () {},
              fileExistsChecker: checker,
            ),
          ),
        );
        expect(requestedPaths.length, countBeforeNull);
        expect(findAppIcon(AppIcons.imageBroken), findsOneWidget);

        // 7. 默认真实 File.exists() 路径准确识别存在与缺失。
        await tester.pumpWidget(
          _wrapApp(
            BackgroundImagePreviewRow(
              key: const ValueKey('real_io'),
              imagePath: existingFile.path,
              onChangeImage: () {},
            ),
          ),
        );
        await _pumpUntilCondition(
          tester,
          () => find.byType(Image).evaluate().isNotEmpty,
          timeoutMessage: '默认真实 File.exists() 未在存在文件上展示背景预览',
        );

        await tester.pumpWidget(
          _wrapApp(
            BackgroundImagePreviewRow(
              key: const ValueKey('real_io'),
              imagePath: '${tempDir.path}/definitely_missing.png',
              onChangeImage: () {},
            ),
          ),
        );
        await _pumpUntilCondition(
          tester,
          () => findAppIcon(AppIcons.imageBroken).evaluate().isNotEmpty,
          timeoutMessage: '默认真实 File.exists() 未在缺失文件上回退缺失态',
        );
      },
    );

    testWidgets(
      'ImageUploadDialog 实况单图压缩产出新封面后仍完整保留 motionPath 且 ownedTempPaths 仅含新封面',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 1000);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        SharedPreferences.setMockInitialValues(const {});
        final tempDir = _createTempDir('batch6_live_motion_keep_');
        final posterFile = File('${tempDir.path}/live_poster.png');
        final motionFile = File('${tempDir.path}/live_motion.mp4');
        final compressedFile = File('${tempDir.path}/compressed_poster.png');
        await tester.runAsync(() async {
          await posterFile.writeAsBytes(_testPng1x1);
          await motionFile.writeAsBytes(const <int>[0, 1, 2, 3]);
        });

        ImageUploadResult? submitted;
        await tester.pumpWidget(
          _wrapApp(
            Builder(
              builder: (ctx) => FluxButton(
                onPressed: () {
                  unawaited(
                    showInteractionDialog<ImageUploadResult>(
                      context: ctx,
                      builder: (_) => ImageUploadDialog(
                        imagePath: posterFile.path,
                        imageName: 'live_poster.png',
                        motionPath: motionFile.path,
                        debugCompress: (sourcePath, _) async {
                          expect(sourcePath, posterFile.path);
                          await compressedFile.writeAsBytes(_testPng1x1);
                          return compressedFile.path;
                        },
                      ),
                    ).then((value) => submitted = value),
                  );
                },
                child: const Text('open_live_single'),
              ),
            ),
          ),
        );

        await tester.tap(find.text('open_live_single'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));

        await tester.tap(
          findFluxButton(FluxButtonVariant.filled, S.current.common_upload),
        );
        await _pumpUntilCondition(
          tester,
          () => submitted != null,
          timeoutMessage: '实况单图提交超时',
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));

        expect(submitted!.path, compressedFile.path);
        expect(
          submitted!.motionPath,
          motionFile.path,
          reason: '未编辑原图且保留实况上传时，压缩产生新封面不得把 motionPath 丢成 null',
        );
        expect(
          submitted!.ownedTempPaths,
          [compressedFile.path],
          reason: 'ownedTempPaths 必须精确仅包含压缩产出的新封面临时路径，绝不含原图或 motion 文件',
        );

        // 释放派生文件仅删除压缩新封面，原图 poster 与 motion 文件完好保留。
        await tester.runAsync(() => submitted!.releaseOwnedFiles());
        expect(
          await tester.runAsync(() => compressedFile.exists()),
          isFalse,
        );
        expect(await tester.runAsync(() => posterFile.exists()), isTrue);
        expect(await tester.runAsync(() => motionFile.exists()), isTrue);
      },
    );
  });
}
