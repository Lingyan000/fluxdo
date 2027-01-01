import 'dart:async';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/dio_http_client.dart';
import 'package:fluxdo/services/discourse_cache_manager.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/share_utils.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/app_icon_finder.dart';

const _first = 'https://example.test/viewer/one.png';
const _second = 'https://example.test/viewer/two.png';

class _Images implements HttpClientAdapter {
  final original = img.encodePng(img.Image(width: 160, height: 120));
  final next = img.encodePng(img.Image(width: 90, height: 90));
  final gate = Completer<void>();
  var attempts = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.uri.toString() == _second) {
      return ResponseBody.fromBytes(next, 200);
    }
    attempts++;
    await gate.future;
    return ResponseBody.fromBytes(original, 200);
  }

  @override
  void close({bool force = false}) {}
}

Future<void> _waitFor(WidgetTester tester, bool Function() ready) async {
  for (var i = 0; i < 150 && !ready(); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 16));
  }
  expect(ready(), isTrue);
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const gal = MethodChannel('gal');
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const sharing = MethodChannel('dev.fluttercommunity.plus/share');
  late Directory directory;
  late _Images images;
  final files = <String, Uint8List>{};

  setUp(() async {
    directory = Directory.systemTemp.createTempSync('image-recovery-');
    images = _Images();
    final dio = Dio()..httpClientAdapter = images;
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(dio, dio),
    );
    files.clear();
    PlatformUtils.debugDesktopOverride = false;
    final messenger = binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(paths, (_) async => directory.path);
    messenger.setMockMethodCallHandler(gal, (call) async {
      if (call.method == 'hasPermission' ||
          call.method == 'requestPermission') {
        return true;
      }
      final file = File((call.arguments as Map)['path'] as String);
      files[file.uri.pathSegments.last] = file.readAsBytesSync();
      return null;
    });
    messenger.setMockMethodCallHandler(sharing, (call) async {
      final file = File(
        ((call.arguments as Map)['paths'] as List).single as String,
      );
      files[file.uri.pathSegments.last] = file.readAsBytesSync();
      return 'sent';
    });
  });

  tearDown(() async {
    if (!images.gate.isCompleted) images.gate.complete();
    for (final channel in [gal, paths, sharing]) {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    }
    PlatformUtils.debugDesktopOverride = null;
    await BlobImageCache.configureForTesting().timeout(
      const Duration(seconds: 4),
    );
    if (directory.existsSync()) directory.deleteSync(recursive: true);
  });

  Future<Object> imageKey(String url, {bool detectedAvif = false}) =>
      ResizeImage(
        discourseImageProvider(
          url,
          bucket: BlobImageCache.originalBucket,
          staticMaxDimension: 2400,
          detectedAvif: detectedAvif,
        ),
        width: 2400,
        height: 2400,
        policy: ResizeImagePolicy.fit,
      ).obtainKey(ImageConfiguration.empty);

  Future<void> show(
    WidgetTester tester, {
    bool gallery = false,
    ImageProvider? thumbnail,
  }) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: const FluxScaffold(),
          ),
        ),
      ),
    );
    if (gallery) {
      // 查看器命中已解码缓存，点保存或分享后才开始取原文件。
      for (final url in [_first, _second]) {
        final key = await imageKey(url);
        final pixels = (await tester.runAsync(
          () => createTestImage(cache: false),
        ))!;
        tester.binding.imageCache.putIfAbsent(
          key,
          () => OneFrameImageStreamCompleter(
            SynchronousFuture(ImageInfo(image: pixels)),
          ),
        );
        addTearDown(() => tester.binding.imageCache.evict(key));
      }
    }
    unawaited(
      ImageViewerPage.open(
        tester.element(find.byType(FluxScaffold)),
        _first,
        galleryImages: gallery ? [_first, _second] : null,
        filenames: const ['first.png', 'second.png'],
        enableShare: true,
        thumbnailProvider: thumbnail,
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('普通解码失败后按文件头切换 AVIF 主图流，保留手势且不重新下载', (tester) async {
    // 文件头用于格式识别，两次解码结果由测试控制，模拟系统不支持 AVIF。
    final header = Uint8List.fromList([
      0,
      0,
      0,
      16,
      ...'ftypavif'.codeUnits,
      0,
      0,
      0,
      0,
    ]);
    await tester.runAsync(
      () => BlobImageCache.write(BlobImageCache.originalBucket, _first, header),
    );
    final cache = tester.binding.imageCache;
    final key = await imageKey(_first);
    final avif = await imageKey(_first, detectedAvif: true);
    final original = Completer<ImageInfo>();
    cache.putIfAbsent(key, () => OneFrameImageStreamCompleter(original.future));
    final pixels = (await tester.runAsync(
      () => createTestImage(width: 80, height: 2400, cache: false),
    ))!;
    cache.putIfAbsent(
      avif,
      () => OneFrameImageStreamCompleter(
        SynchronousFuture(ImageInfo(image: pixels)),
      ),
    );
    addTearDown(() {
      cache.evict(key);
      cache.evict(avif);
    });
    await show(tester);
    final view = find.byType(GestureImageView);
    final controller = tester.widget<GestureImageView>(view).controller;
    original.completeError(Exception('不支持该图片格式'));
    await tester.pump();
    final layer = find.byType(RawGestureImage);
    await _waitFor(tester, () => layer.evaluate().isNotEmpty);
    expect(tester.widget<GestureImageView>(view).controller, same(controller));
    expect(tester.widget<RawGestureImage>(layer).image!.height, 2400);
    expect(images.attempts, 0);
    expect(find.text(S.current.common_retry), findsNothing);
  });

  for (final thumb in [true, false]) {
    testWidgets('原图失败仅用户点击才重取，缩略图=$thumb', (tester) async {
      // 仅控制图片流的首帧和报错，真实查看器负责处理点击、保留缩略图及淡入。
      final key = await imageKey(_first);
      final cache = tester.binding.imageCache;
      final original = Completer<ImageInfo>();
      cache.putIfAbsent(
        key,
        () => OneFrameImageStreamCompleter(original.future),
      );
      addTearDown(() => cache.evict(key));
      await show(tester, thumbnail: thumb ? MemoryImage(images.next) : null);
      original.completeError(Exception('offline'));
      await tester.pump();
      final retry = find.text(S.current.common_retry);
      final layer = find.byType(RawGestureImage);
      await _waitFor(
        tester,
        () =>
            retry.evaluate().isNotEmpty &&
            (!thumb || layer.evaluate().isNotEmpty),
      );
      expect(images.attempts, 0);
      expect(findAppIcon(AppIcons.imageBroken), findsNothing);
      final y = tester.getCenter(retry).dy;
      expect(y, thumb ? greaterThan(500) : closeTo(400, 20));
      expect(y, lessThan(tester.getTopLeft(find.text('first.png')).dy));
      final state = tester.state(find.byType(GestureImageView));
      cache.evict(key);
      final next = Completer<ImageInfo>();
      cache.putIfAbsent(key, () => OneFrameImageStreamCompleter(next.future));
      await tester.tap(retry);
      await tester.pump(const Duration(milliseconds: 350));
      expect(find.text(S.current.imageViewer_loadingOriginal), findsOneWidget);
      expect(layer, thumb ? findsOneWidget : findsNothing);
      final pixels = (await tester.runAsync(
        () => createTestImage(width: 160, height: 120, cache: false),
      ))!;
      next.complete(ImageInfo(image: pixels));
      await _waitFor(
        tester,
        () => tester
            .widgetList<RawGestureImage>(layer)
            .any((raw) => raw.image?.width == 160),
      );
      await tester.pump(const Duration(milliseconds: 250));
      await tester.pump(const Duration(milliseconds: 250));
      expect(tester.state(find.byType(GestureImageView)), same(state));
      expect(layer, findsOneWidget);
      expect(retry, findsNothing);
      expect(find.text(S.current.imageViewer_loadingOriginal), findsNothing);
      expect(findAppIcon(AppIcons.download), findsOneWidget);
    });
  }

  for (final share in [false, if (ShareUtils.canShareFiles) true]) {
    testWidgets('${share ? '分享' : '保存'}期间翻页，文件名和字节跟随点按时的图片', (tester) async {
      await show(tester, gallery: true);
      final action = findAppIcon(share ? AppIcons.share : AppIcons.download);
      await tester.runAsync(() => tester.tap(action));
      await _waitFor(tester, () => images.attempts > 0);
      await tester.pump();
      expect(action, findsNothing);
      await tester.dragFrom(const Offset(340, 410), const Offset(-330, 0));
      await tester.pump(const Duration(milliseconds: 450));
      await tester.pump();
      expect(find.text('second.png'), findsOneWidget);
      expect(action, findsOneWidget);
      expect(files, isEmpty);
      images.gate.complete();
      await _waitFor(tester, () => files.isNotEmpty);
      expect(files.keys.single, 'first.png');
      expect(files.values.single, images.original);
      if (!share) {
        final notice = find.text(S.current.imageViewer_gallerySaved(1));
        await _waitFor(tester, () => notice.evaluate().isNotEmpty);
        expect(find.text(S.current.share_imageSaved), findsNothing);
        await tester.pump(const Duration(seconds: 5));
      }
      await tester.pump(const Duration(milliseconds: 350));
      // 查看器预取相邻图会异步落盘，待文件流结束再离开测试时钟。
      await tester.pumpWidget(const SizedBox.shrink());
      var drained = false;
      unawaited(
        BlobImageCache.configureForTesting().then((_) => drained = true),
      );
      await _waitFor(tester, () => drained);
    });
  }
}
