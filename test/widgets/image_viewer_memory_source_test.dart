import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/providers/image_ocr_provider.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/navigation/app_route_observer.dart';
import 'package:fluxdo/services/ocr/ocr_model_store.dart';
import 'package:fluxdo/services/svg_image_cookies.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/share_utils.dart';
import 'package:fluxdo/widgets/layout/immersive_insets_hold.dart';
import 'package:fluxdo/widgets/common/image_live_overlay.dart';
import 'package:image/image.dart' as img;
import 'package:fluxdo/widgets/markdown_editor/app_image_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/preview_fonts.dart';
import '../helpers/app_icon_finder.dart';

class _UnavailableOcrModels extends Fake implements OcrModelStore {
  @override
  Future<bool> isReady() async => false;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  final platformCalls = <MethodCall>[];
  Uint8List? savedBytes;
  Uint8List? sharedBytes;
  String? savedPath;
  var loads = 0;
  const gal = MethodChannel('gal');
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const sharing = MethodChannel('dev.fluttercommunity.plus/share');
  final boundary = GlobalKey();

  setUpAll(() async {
    if (Platform.environment['PLUGIN_IMAGE_SNAPSHOTS'] == '1') {
      await loadPreviewCjkFont();
      await (FontLoader(
            'packages/material_symbols_icons/MaterialSymbolsRounded',
          )..addFont(
            rootBundle.load(
              'packages/material_symbols_icons/lib/fonts/MaterialSymbolsRounded.ttf',
            ),
          ))
          .load();
    }
  });

  setUp(() {
    temp = Directory.systemTemp.createTempSync('viewer-source-');
    platformCalls.clear();
    savedBytes = null;
    sharedBytes = null;
    savedPath = null;
    loads = 0;
    PlatformUtils.debugDesktopOverride = false;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      paths,
      (_) async => temp.path,
    );
    binding.defaultBinaryMessenger.setMockMethodCallHandler(gal, (call) async {
      platformCalls.add(call);
      if (call.method == 'hasPermission') return true;
      if (call.method == 'putImage') {
        savedPath = (call.arguments as Map)['path'] as String;
        savedBytes = File(savedPath!).readAsBytesSync();
      }
      return null;
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(sharing, (
      call,
    ) async {
      platformCalls.add(call);
      final file = ((call.arguments as Map)['paths'] as List).single as String;
      sharedBytes = File(file).readAsBytesSync();
      return 'test';
    });
  });

  tearDown(() {
    for (final channel in [gal, paths, sharing]) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    }
    PlatformUtils.debugDesktopOverride = null;
    temp.deleteSync(recursive: true);
  });

  Future<void> show(
    WidgetTester tester,
    Future<Uint8List> Function()? load, {
    Future<void> Function(BuildContext context)? open,
    bool dark = false,
    double scale = 1,
    Size size = const Size(360, 800),
    bool animated = false,
    bool desktop = false,
    Future<void>? closeWhen,
  }) async {
    tester.view.devicePixelRatio = 1;
    PlatformUtils.debugDesktopOverride = desktop;
    tester.view.physicalSize = size;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({'pref_dialog_blur': false});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(prefs),
          ocrModelStoreProvider.overrideWithValue(_UnavailableOcrModels()),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            navigatorObservers: [appRouteObserver, contentPageRouteObserver],
            theme: FluxThemeData.standard(
              brightness: dark ? Brightness.dark : Brightness.light,
              fontFamily: 'MiSans',
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context)
                  .copyWith(textScaler: TextScaler.linear(scale)),
              child: ImmersiveInsetsHoldScope(
                child: RepaintBoundary(key: boundary, child: child!),
              ),
            ),
            home: Builder(
              builder: (context) => FluxScaffold(
                body: FluxButton(
                  variant: FluxButtonVariant.plain,
                  child: const Text('查看图片'),
                  onPressed: () =>
                      open?.call(context) ??
                      ImageViewerPage.openWithLoader(
                        context,
                        closeWhen: closeWhen,
                        evictOnClose: closeWhen != null,
                        loadImage: () {
                          loads++;
                          return load!();
                        },
                      ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('查看图片'));
    await tester.pump();
    // 解码和 SVG 光栅化使用真实异步任务，随后才推进路由与手势动画。
    for (var i = 0; i < 100; i++) {
      final views = tester.widgetList<GestureImageView>(
        find.byType(GestureImageView),
      );
      if (views.isNotEmpty) {
        if (views.single.image == null) break;
        var decoded = false;
        unawaited(
          precacheImage(
            views.single.image!,
            tester.element(find.byType(ImageViewerPage)),
          ).then((_) => decoded = true),
        );
        for (var tick = 0; tick < 100 && !decoded; tick++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 16));
        }
        expect(decoded, isTrue, reason: '等待真实解码完成');
        break;
      }
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    if (animated) {
      await tester.pump(const Duration(milliseconds: 400));
    } else {
      await tester.pumpAndSettle();
    }
  }

  Future<void> snapshot(WidgetTester tester, String name) async {
    if (Platform.environment['PLUGIN_IMAGE_SNAPSHOTS'] != '1') return;
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    await tester.runAsync(() async {
      final image = await render.toImage();
      try {
        final data = await image.toByteData(format: ui.ImageByteFormat.png);
        final folder = Directory('build/plugin-image-ui')
          ..createSync(recursive: true);
        File('${folder.path}/$name.png')
            .writeAsBytesSync(data!.buffer.asUint8List());
      } finally {
        image.dispose();
      }
    });
  }

  Future<void> save(WidgetTester tester) async {
    savedBytes = null;
    await tester.runAsync(() async {
      await tester.tap(findAppIcon(AppIcons.download));
      for (var i = 0; i < 100 && savedBytes == null; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
    });
    await tester.pump(const Duration(milliseconds: 400));
    // 相册收到图片后，临时目录仍在异步清理。等保存按钮从忙碌状态恢复。
    final button = findAppIcon(AppIcons.download);
    for (var i = 0; i < 100 && button.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(button, findsOneWidget);
  }

  testWidgets('已解码的图在来源释放后仍能查看和保存，退场后才释放句柄', (tester) async {
    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(const Color(0xff337799), BlendMode.src);
    final picture = recorder.endRecording();
    final source = picture.toImageSync(120, 80);
    picture.dispose();
    await show(
      tester,
      null,
      open: (context) {
        final closed = ImageViewerPage.openDecoded(context, source);
        source.dispose();
        return closed;
      },
    );
    final raw = tester.widget<RawGestureImage>(find.byType(RawGestureImage));
    final handle = raw.image!;
    expect(handle.debugDisposed, isFalse);
    expect(find.byType(ExtendedImageSlidePage), findsOneWidget);
    await save(tester);
    final png = img.decodePng(savedBytes!)!;
    expect((png.width, png.height), (120, 80));
    expect(png.getPixel(5, 5).b, 0x99);
    expect(savedPath, endsWith('.png'));
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(handle.debugDisposed, isFalse);
    await tester.pumpAndSettle();
    expect(handle.debugDisposed, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('矢量图复用缩放与下滑关闭，仅首次保存时导出且不重复绘制', (tester) async {
    var paints = 0;
    var exports = 0;
    final png = img.encodePng(img.Image(width: 240, height: 120));
    await show(
      tester,
      null,
      open: (context) => ImageViewerPage.openCanvas(
        context,
        size: const Size(240, 120),
        paint: (canvas, size) {
          paints++;
          canvas.drawRect(
            Offset.zero & size,
            Paint()..color = const Color(0xff337799),
          );
        },
        exportPng: () async {
          exports++;
          return png;
        },
      ),
    );
    final raw = tester.widget<RawGestureImage>(find.byType(RawGestureImage));
    final controller = raw.controller;
    final target = tester.renderObject<RenderBox>(find.byType(RawGestureImage));
    final original = controller.imageRectIn(target)!;
    expect(original.size, const Size(360, 180));
    final center = tester.getCenter(find.byType(RawGestureImage));
    await tester.tapAt(center);
    await tester.pump(const Duration(milliseconds: 80));
    await tester.tapAt(center);
    await tester.pumpAndSettle();
    expect(controller.imageRectIn(target)!.width, greaterThan(original.width));
    controller.zoomTo(1);
    await tester.pumpAndSettle();
    expect(controller.imageRectIn(target), original);
    expect(paints, 1);
    expect(exports, 0);
    await save(tester);
    expect(savedBytes, png);
    await save(tester);
    expect(savedBytes, png);
    expect(exports, 1);
    await tester.flingFrom(center, const Offset(0, 310), 1200);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(raw.picture!.picture.debugDisposed, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('矢量图导出失败后可在当前查看器重试保存', (tester) async {
    final png = img.encodePng(img.Image(width: 20, height: 30));
    var attempts = 0;
    await show(
      tester,
      null,
      open: (context) => ImageViewerPage.openCanvas(
        context,
        size: const Size(20, 30),
        paint: (_, _) {},
        exportPng: () async {
          if (++attempts == 1) throw const FormatException();
          return png;
        },
      ),
    );
    await tester.tap(findAppIcon(AppIcons.download));
    await tester.pumpAndSettle();
    expect(attempts, 1);
    expect(savedBytes, isNull);
    await save(tester);
    expect(savedBytes, png);
    expect(attempts, 2);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('桌面受控图片复用三分区查看器并在撤权时关闭', (tester) async {
    final revoked = Completer<void>();
    final bytes = img.encodeJpg(img.Image(width: 200, height: 400));
    await show(tester, () async => bytes, desktop: true,
      size: const Size(1000, 700), closeWhen: revoked.future);
    expect(find.byType(ExtendedImageSlidePage), findsNothing);
    expect(find.text('200 × 400'), findsOneWidget);
    expect(findAppIcon(AppIcons.rotateRight), findsOneWidget);
    expect(findAppIcon(AppIcons.scanText), findsOneWidget);
    await tester.tap(findAppIcon(AppIcons.add));
    await tester.pumpAndSettle();
    expect(find.text('150%'), findsOneWidget);
    expect(loads, 1);
    revoked.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('私密来源撤销关闭所属查看器并清除解码缓存', (tester) async {
    final revoked = Completer<void>();
    final bytes = img.encodeJpg(img.Image(width: 24, height: 32));
    await show(tester, () async => bytes, closeWhen: revoked.future);
    expect(find.byType(ImageViewerPage), findsOneWidget);
    revoked.complete();
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(find.text('查看图片'), findsOneWidget);
    expect((await MemoryImage(bytes).obtainCacheStatus(configuration:ImageConfiguration.empty))?.keepAlive, isNot(true));
  });

  testWidgets('关闭受控大图更新路由可见性但不使原页 SVG 失效', (tester) async {
    final bytes = img.encodeJpg(img.Image(width: 24, height: 32));
    await show(tester, () async => bytes);
    final cookieRevision = SvgImageCookies.revision;
    final routeRevision = appRouteObserver.topRouteRevision.value;
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(appRouteObserver.topRouteRevision.value, greaterThan(routeRevision));
    expect(SvgImageCookies.revision, cookieRevision);
    expect(loads, 1);
    expect(tester.takeException(), isNull);
  });

  for (final format in ['jpeg', 'gif']) {
    testWidgets('$format 保存和分享保留原始字节与实际类型，且不重新加载', (tester) async {
      final image = img.Image(width: 240, height: 320)
        ..clear(img.ColorRgb8(65, 120, 170));
      final animated = format == 'gif';
      if (animated) {
        image.loopCount = 1;
        image.frameDuration = 200;
        image.addFrame(
          img.Image(width: 240, height: 320)
            ..clear(img.ColorRgb8(170, 120, 65)),
        );
        image.frames.last.frameDuration = 200;
      }
      final bytes = animated ? img.encodeGif(image) : img.encodeJpg(image);
      await show(tester, () async => bytes, animated: animated);
      if (ShareUtils.canShareFiles) {
        await tester.runAsync(() async {
          await tester.tap(findAppIcon(AppIcons.share));
          for (var i = 0; i < 100 && sharedBytes == null; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
          }
        });
        await tester.pump(const Duration(milliseconds: 400));
        expect(sharedBytes, bytes);
        final share = platformCalls.singleWhere((call) => call.method == 'share');
        expect((share.arguments as Map)['mimeTypes'], ['image/$format']);
      } else {
        expect(findAppIcon(AppIcons.share), findsNothing);
      }
      await save(tester);
      expect(savedBytes, bytes);
      if (animated) expect(img.decodeGif(savedBytes!)!.numFrames, 2);
      expect(savedPath, endsWith(animated ? '.gif' : '.jpg'));
      expect(loads, 1);
      await tester.tap(findAppIcon(AppIcons.close));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('SVG 作为内存图复用缩放与工具栏，不执行外链和脚本', (tester) async {
    final bytes = Uint8List.fromList(
      utf8.encode('''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 320">
  <rect width="240" height="320" fill="#4178aa"/>
  <circle cx="120" cy="120" r="65" fill="#eddbb0"/>
  <path d="M30 280L100 170L210 280Z" fill="#406348"/>
  <image href="https://not-requested.invalid/external.png" width="1" height="1"/>
  <script>fetch('https://not-requested.invalid/script')</script>
</svg>'''),
    );
    await show(
      tester,
      () async => bytes,
      dark: true,
      scale: 1.6,
      size: const Size(320, 700),
    );
    expect(find.byType(GestureImageView), findsOneWidget);
    final view = tester.widget<GestureImageView>(find.byType(GestureImageView));
    final memory = (view.image as ResizeImage).imageProvider as MemoryImage;
    expect(img.decodePng(memory.bytes), isNotNull);
    expect(loads, 1);
    await snapshot(tester, 'mobile-dark');
    await tester.flingFrom(const Offset(160, 60), const Offset(0, 310), 1200);
    await tester.pumpAndSettle();
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(find.text('查看图片'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final svg in [false, true]) {
    for (final mode in ImageLiveOverlayMode.values) {
      testWidgets('${svg ? 'SVG' : '位图'} ${mode.name} 复用受控读取器的已加载图片', (tester) async {
        final bytes = svg
            ? Uint8List.fromList(utf8.encode(
                '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 32">'
                '<rect width="24" height="32" fill="#4178aa"/></svg>',
              ))
            : img.encodeJpg(img.Image(width: 24, height: 32));
        await show(
          tester,
          () async => bytes,
          size: svg ? const Size(320, 700) : const Size(360, 800),
          scale: svg ? 1.6 : 1,
        );
        await tester.tap(
          findAppIcon(
            mode == ImageLiveOverlayMode.liveText
                ? AppIcons.scanText
                : AppIcons.translate,
          ),
        );
        await tester.pumpAndSettle();
        final overlay = tester.widget<ImageLiveOverlay>(find.byType(ImageLiveOverlay));
        expect(overlay.mode, mode);
        expect(overlay.sourceKey, 'memory');
        expect(overlay.gestureController, isNotNull);
        final png = await tester.runAsync(() => overlay.loadImage(CancelToken()));
        final decoded = img.decodeImage(png!);
        expect(decoded, isNotNull);
        expect(decoded!.width / decoded.height, closeTo(24 / 32, 0.01));
        expect(loads, 1);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      });
    }
  }

  testWidgets('受控读取器的图片可直接进入编辑器且不重复加载', (tester) async {
    await show(tester, () async => img.encodeJpg(img.Image(width: 24, height: 32)));
    await tester.tap(findAppIcon(AppIcons.moreVert));
    await tester.pumpAndSettle();
    await tester.tap(find.text(S.current.imageUpload_editImage));
    for (var i = 0; i < 100 && find.byType(AppImageEditor).evaluate().isEmpty; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AppImageEditor), findsOneWidget);
    expect(loads, 1);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('失败态可关闭且小屏大字无溢出', (tester) async {
    await show(
      tester,
      () async => throw StateError('permission_denied'),
      scale: 1.6,
      size: const Size(320, 700),
    );
    expect(find.text(S.current.common_retry), findsOneWidget);
    expect(
      tester.widget<FluxIconButton>(findAppIconButton(AppIcons.download)).onPressed,
      isNull,
    );
    for (final icon in [
      AppIcons.moreVert,
      AppIcons.compose,
      AppIcons.scanText,
      AppIcons.translate,
    ]) {
      expect(
        tester.widget<FluxIconButton>(findAppIconButton(icon)).onPressed,
        isNull,
      );
    }
    await snapshot(tester, 'error-light');
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
