import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:app_icons/app_icons.dart';
import 'package:image/image.dart' as img;
import 'package:video_player/video_player.dart';
// 测试替换播放器后端，不依赖本机解码器或网络。
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/live_photo/live_photo_cache.dart';
import 'package:fluxdo/services/request_cancellation.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/image_viewer_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/media_player/live_photo.dart';
import 'package:fluxdo/widgets/media_player/live_photo_playback.dart';
import 'package:fluxdo/widgets/media_player/live_photo_viewer_overlay.dart';
import 'package:fluxdo/services/navigation/app_route_observer.dart';
import 'package:fluxdo/utils/url_helper.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/image_utils.dart';

import '../../helpers/app_icon_finder.dart';

class _Player extends VideoPlayerPlatform {
  final events = <int, StreamController<VideoEvent>>{};
  final calls = <String>[];
  final sources = <DataSource>[];
  Size videoSize = const Size(40, 60);
  int _next = 0;
  bool delayInitialization = false;
  bool advancePosition = true;
  bool requirePaintForProgress = false;
  final paintedIds = <int>{};
  Completer<void>? seekHold;
  final playingIds = <int>{};
  void initialized(int id) => events[id]!.add(
    VideoEvent(
      eventType: VideoEventType.initialized,
      size: videoSize,
      duration: const Duration(seconds: 3),
    ),
  );
  @override
  Future<void> init() async {}
  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    calls.add('create');
    sources.add(options.dataSource);
    final id = _next++;
    events[id] = StreamController<VideoEvent>();
    if (!delayInitialization) initialized(id);
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int id) => events[id]!.stream;
  @override
  Future<void> dispose(int id) async {
    calls.add('dispose');
    await events[id]!.close();
  }

  @override
  Future<void> play(int id) async {
    calls.add('play');
    playingIds.add(id);
  }

  @override
  Future<void> pause(int id) async {
    calls.add('pause');
    playingIds.remove(id);
  }

  @override
  Future<void> seekTo(int id, Duration position) async {
    calls.add('seek:$position');
    await seekHold?.future;
  }

  @override
  Future<void> setVolume(int id, double volume) async {
    calls.add('volume:$volume');
  }

  @override
  Future<void> setLooping(int id, bool looping) async {}
  @override
  Future<void> setPlaybackSpeed(int id, double speed) async {}
  @override
  Future<void> setMixWithOthers(bool mix) async {}
  @override
  Future<Duration> getPosition(int id) async =>
      advancePosition &&
          playingIds.contains(id) &&
          (!requirePaintForProgress || paintedIds.contains(id))
      ? const Duration(milliseconds: 100)
      : Duration.zero;
  @override
  Widget buildViewWithOptions(VideoViewOptions options) => CustomPaint(
    painter: _VideoPaintProbe(() => paintedIds.add(options.playerId)),
    child: const SizedBox.expand(),
  );
}

class _VideoPaintProbe extends CustomPainter {
  _VideoPaintProbe(this.onPaint);
  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) => onPaint();

  @override
  bool shouldRepaint(_VideoPaintProbe oldDelegate) => true;
}

class _ClipCache extends LivePhotoCache {
  final requests = <String>[];
  final consumers = <CancelToken>[];
  final prefetches = <bool>[];
  Uri? playbackUri;
  Completer<void>? openHold;
  Completer<void>? fallbackHold;
  int fallbacks = 0;
  @override
  Future<LivePhotoResource> open(
    String url, {
    required CancelToken cancellation,
    bool prefetch = false,
  }) async {
    requests.add(url);
    consumers.add(cancellation);
    prefetches.add(prefetch);
    await openHold?.future;
    return LivePhotoResource(
      playbackUri ?? File('cached-motion.mp4').absolute.uri,
    );
  }

  @override
  Future<File> load(
    String url, {
    required CancelToken cancellation,
    bool prefetch = false,
  }) async {
    fallbacks++;
    await fallbackHold?.future;
    return File('cached-motion.mp4').absolute;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final coverBytes = img.encodePng(img.Image(width: 4, height: 6));
  late _Player player;
  late VideoPlayerPlatform original;
  late _ClipCache cache;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    PlatformUtils.debugDesktopOverride = false;
    WidgetsBinding.instance.handleAppLifecycleStateChanged(
      AppLifecycleState.resumed,
    );
    original = VideoPlayerPlatform.instance;
    VideoPlayerPlatform.instance = player = _Player();
    LivePhotoCache.debugInstance = cache = _ClipCache();
    // 封面从内存返回，播放器生命周期测试无需文件缓存和异步磁盘清理。
    final key = await ResizeImage(
      const BlobImageProvider(
        'https://example.test/cover.png',
        bucket: BlobImageCache.contentBucket,
      ),
      width: 800,
    ).obtainKey(ImageConfiguration.empty);
    PaintingBinding.instance.imageCache.putIfAbsent(
      key,
      () =>
          MemoryImage(coverBytes).resolve(ImageConfiguration.empty).completer!,
    );
    for (final url in [
      'https://example.test/cover.png',
      'https://example.test/still.png',
    ]) {
      final viewerKey = await ResizeImage(
        BlobImageProvider(url, bucket: BlobImageCache.originalBucket),
        width: 2400,
        height: 2400,
        policy: ResizeImagePolicy.fit,
      ).obtainKey(ImageConfiguration.empty);
      PaintingBinding.instance.imageCache.putIfAbsent(
        viewerKey,
        () =>
            MemoryImage(coverBytes)
                .resolve(ImageConfiguration.empty)
                .completer!,
      );
    }
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });
  tearDown(() async {
    VideoPlayerPlatform.instance = original;
    LivePhotoCache.debugInstance = null;
    PlatformUtils.debugDesktopOverride = null;
    UrlHelper.debugClearOverrides();
    PaintingBinding.instance.imageCache.clear();
    PaintingBinding.instance.imageCache.clearLiveImages();
  });

  Future<void> mount(WidgetTester tester, {LivePhoto? photo}) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(800, 600);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sharedPreferencesProvider.overrideWithValue(
            await SharedPreferences.getInstance(),
          ),
        ],
        child: TranslationProvider(
          child: AppWindow(
            navigatorObservers: [appRouteObserver],
            home: FluxScaffold(
              body: SizedBox(
                width: 240,
                child:
                    photo ??
                    const LivePhoto(
                      poster: 'https://example.test/cover.png',
                      motion: 'https://example.test/motion.mp4',
                      width: 400,
                      height: 600,
                    ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
  }

  testWidgets('Live 编辑预览可播放缓存中的相对地址，保持公共缓存原值', (tester) async {
    UrlHelper.debugSetOverrides(cdnUrl: 'https://example.test');
    const poster = '/uploads/short-url/liveEditorCover.png';
    const motion = '/uploads/short-url/liveEditorMotion.xz';
    DiscourseImageUtils.seedUploadUrl(poster, '//example.test/cover.png');
    DiscourseImageUtils.seedUploadUrl(motion, '/motion.xz');
    await mount(
      tester,
      photo: const LivePhoto(poster: poster, motion: motion),
    );
    expect(find.byType(LivePhotoPlayButton), findsOneWidget);
    expect(player.calls, isEmpty);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    await tester.pump();
    expect(player.calls, contains('play'));
    expect(cache.requests, ['https://example.test/motion.xz']);
    expect(player.sources.single.sourceType, DataSourceType.file);
    expect(
      DiscourseImageUtils.getCachedUploadUrl(poster),
      '//example.test/cover.png',
    );
    expect(DiscourseImageUtils.getCachedUploadUrl(motion), '/motion.xz');
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
  });

  for (final local in [true, false]) {
    testWidgets('${local ? '上传前' : '上传后'}播放表面按显示尺寸布局，不能按视频像素创建', (
      tester,
    ) async {
      // 对应手机上的 880×1920 片段；旧布局会按原始尺寸创建原生表面，
      // 在 3 倍屏幕上膨胀到 2640×5760，再依赖绘制变换缩小。
      player.videoSize = const Size(880, 1920);
      final cover = File('live-photo-cover.png').absolute;
      final motion = File('live-photo-motion.mp4').absolute;
      if (local) {
        PaintingBinding.instance.imageCache.putIfAbsent(
          FileImage(cover),
          () =>
              MemoryImage(coverBytes)
                  .resolve(ImageConfiguration.empty)
                  .completer!,
        );
      }
      await mount(
        tester,
        photo: local
            ? LivePhoto.file(
                poster: cover.path,
                motion: motion.path,
                width: 880,
                height: 1920,
                maxHeight: 240,
              )
            : const LivePhoto(
                poster: 'https://example.test/cover.png',
                motion: 'https://example.test/motion.mp4',
                width: 880,
                height: 1920,
                maxHeight: 240,
              ),
      );
      expect(player.calls, isEmpty);
      await tester.tap(find.byType(LivePhotoPlayButton));
      await tester.pump();
      await tester.pump();
      expect(player.calls, contains('play'));
      expect(player.sources.single.sourceType, DataSourceType.file);
      final size = tester.getSize(find.byType(VideoPlayer));
      expect(size.width, closeTo(110, 0.01));
      expect(size.height, closeTo(240, 0.01));
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
    });
  }

  testWidgets('封面不加载视频，按钮播放一次，退到后台停止并释放资源', (tester) async {
    await mount(tester);
    expect(player.calls, isEmpty);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    await tester.pump();
    expect(player.calls, containsAll(['create', 'volume:0.0', 'play']));
    expect(find.byType(VideoPlayer), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(player.calls.last, 'pause');
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byType(VideoPlayer), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(find.byType(LivePhoto), findsNothing);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(player.calls, contains('dispose'));
  });

  testWidgets('初始化期间取消播放，迟到初始化不会自动播放', (tester) async {
    player.delayInitialization = true;
    await mount(tester);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    expect(player.calls, contains('create'));
    await tester.tap(find.byType(LivePhotoPlayButton));
    player.initialized(0);
    await tester.pump();
    expect(player.calls, isNot(contains('play')));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(find.byType(LivePhoto), findsNothing);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(player.calls, contains('dispose'));
  });

  testWidgets('长按不会播放，按钮可停止和从头重播', (tester) async {
    await mount(tester);
    final gesture = await tester.startGesture(
      tester.getTopLeft(find.byType(LivePhoto)) + const Offset(180, 120),
    );
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump();
    expect(player.calls, isEmpty);
    await gesture.cancel();
    await tester.pump();
    expect(find.byType(VideoPlayer), findsNothing);
    final button = find.byType(LivePhotoPlayButton);
    final size = tester.getSize(button);
    final visual = find.descendant(
      of: button,
      matching: find.byType(AnimatedContainer),
    );
    expect(tester.getSize(visual).height, lessThan(size.height));
    expect(size.height, greaterThanOrEqualTo(44));
    expect(findAppIcon(AppIcons.play), findsNothing);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 120));
    expect(player.calls, contains('play'));
    expect(find.byType(ImageViewerPage), findsNothing);
    expect(tester.getSize(button), size);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    expect(
      tester
          .widget<LivePhotoVideoSurface>(find.byType(LivePhotoVideoSurface))
          .visible,
      isFalse,
    );
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    player.events[0]!.add(VideoEvent(eventType: VideoEventType.completed));
    await tester.pump();
    expect(
      tester
          .widget<LivePhotoVideoSurface>(find.byType(LivePhotoVideoSurface))
          .visible,
      isFalse,
    );
    final before = player.calls.where((call) => call == 'play').length;
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    expect(player.calls.where((call) => call == 'play').length, before + 1);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(player.calls, contains('dispose'));
  });

  testWidgets('小图使用圆环角标，关闭动态预览会停止播放', (tester) async {
    final cover = File('live-photo-cover.png').absolute;
    PaintingBinding.instance.imageCache.putIfAbsent(
      FileImage(cover),
      () =>
          MemoryImage(coverBytes).resolve(ImageConfiguration.empty).completer!,
    );
    var enabled = true;
    late StateSetter update;
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          home: FluxScaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return LivePhoto.file(
                  poster: cover.path,
                  motion: 'motion.mp4',
                  width: 90,
                  height: 200,
                  maxHeight: 200,
                  motionEnabled: enabled,
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    final button = find.byType(LivePhotoPlayButton);
    expect(
      tester.widget<LivePhotoPlayButton>(button).style,
      LivePhotoControlStyle.icon,
    );
    expect(
      find.text(tester.element(button).l10n.livePhoto_label),
      findsNothing,
    );
    final rect = tester.getRect(find.byType(Image).first);
    await tester.tap(button);
    await tester.pump();
    expect(player.calls, contains('play'));
    update(() => enabled = false);
    await tester.pump();
    expect(player.calls.last, 'pause');
    expect(button, findsNothing);
    expect(find.byType(VideoPlayer), findsNothing);
    expect(tester.getRect(find.byType(Image).first), rect);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
  });

  testWidgets('播放失败后释放控制器，重试创建新的播放器', (tester) async {
    await mount(tester);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    player.events[0]!.addError(
      PlatformException(code: 'VideoError', message: '解码失败'),
    );
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.byType(VideoPlayer), findsNothing);
    expect(player.calls, contains('dispose'));
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    expect(player.calls.where((call) => call == 'create'), hasLength(2));
    expect(find.byType(VideoPlayer), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
  });

  for (final desktop in [false, true]) {
    testWidgets('${desktop ? '桌面' : '移动'}端复用图片查看器，缩放保持视频对齐并可关闭', (
      tester,
    ) async {
      PlatformUtils.debugDesktopOverride = desktop;
      await mount(tester);
      final before = tester.getSize(find.byType(Image));
      expect(before.width / before.height, closeTo(2 / 3, 0.001));
      expect(before.height, lessThanOrEqualTo(390));
      await tester.tapAt(tester.getCenter(find.byType(Image)));
      await tester.pumpAndSettle();
      final viewer = tester.widget<ImageViewerPage>(
        find.byType(ImageViewerPage),
      );
      expect(
        viewer.livePhotos['https://example.test/cover.png']!.motion,
        'https://example.test/motion.mp4',
      );
      expect(find.byType(LivePhotoViewerOverlay), findsOneWidget);
      expect(findAppIcon(AppIcons.compose), findsOneWidget);
      expect(findAppIcon(AppIcons.download), findsOneWidget);
      expect(findAppIcon(AppIcons.close), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 250));
      expect(player.calls.where((call) => call == 'create'), hasLength(1));
      expect(player.calls, isNot(contains('play')));
      expect(cache.prefetches, [true]);
      final button = find.descendant(
        of: find.byType(ImageViewerPage),
        matching: find.byType(LivePhotoPlayButton),
      );
      await tester.tap(button);
      await tester.pump();
      await tester.pump();
      expect(player.calls, contains('play'));
      expect(find.byType(VideoPlayer), findsOneWidget);
      final image = tester.widget<GestureImageView>(
        find.byType(GestureImageView),
      );
      final surfaceBefore = tester.getRect(find.byType(LivePhotoVideoSurface));
      expect(surfaceBefore.isEmpty, isFalse);
      image.controller.zoomTo(1.5);
      await tester.pump();
      final surfaceAfter = tester.getRect(find.byType(LivePhotoVideoSurface));
      expect(surfaceAfter.width / surfaceBefore.width, closeTo(1.5, .01));
      expect(surfaceAfter.height / surfaceBefore.height, closeTo(1.5, .01));
      expect(button.hitTestable(), findsOneWidget);
      image.controller.reset();
      await tester.pump();
      if (desktop) {
        await tester.tap(findAppIcon(AppIcons.rotateRight));
        await tester.pump();
        final rotated = tester.getRect(find.byType(LivePhotoVideoSurface));
        expect(rotated.width / rotated.height, closeTo(3 / 2, .01));
        await tester.tap(findAppIcon(AppIcons.rotateLeft));
        await tester.pump();
      } else {
        final drag = await tester.startGesture(surfaceBefore.center);
        await drag.moveBy(const Offset(0, 24));
        await tester.pump();
        await drag.moveBy(const Offset(0, 50));
        await tester.pump();
        final dragged = tester.getRect(find.byType(LivePhotoVideoSurface));
        expect(dragged.center.dy, greaterThan(surfaceBefore.center.dy));
        double opacityAbove(Finder target) => tester
            .widgetList<Opacity>(
              find.ancestor(of: target, matching: find.byType(Opacity)),
            )
            .fold(1, (result, widget) => result * widget.opacity);
        final liveOpacity = opacityAbove(button);
        final toolbarOpacity = opacityAbove(findAppIcon(AppIcons.close));
        expect(liveOpacity, lessThan(1));
        expect(
          liveOpacity,
          closeTo(toolbarOpacity, .001),
          reason: '下滑时 Live 角标与原工具栏共用同一透明度',
        );
        expect(player.calls.where((call) => call == 'play'), hasLength(1));
        await drag.cancel();
        await tester.pumpAndSettle();
      }
      await tester.tap(findAppIcon(AppIcons.close));
      await tester.pumpAndSettle();
      expect(
        tester.widget<LivePhoto>(find.byType(LivePhoto)).expandOnTap,
        isTrue,
      );
      expect(find.byType(VideoPlayer), findsNothing);
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(() async {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(player.calls, contains('dispose'));
    });
  }

  testWidgets('画廊切到普通图片后移除 Live 控件并释放播放器', (tester) async {
    await mount(tester);
    unawaited(
      ImageViewerPage.open(
        tester.element(find.byType(LivePhoto)),
        'https://example.test/cover.png',
        galleryImages: const [
          'https://example.test/cover.png',
          'https://example.test/still.png',
        ],
        livePhotos: const {
          'https://example.test/cover.png': LivePhotoSource.network(
            'https://example.test/motion.mp4',
          ),
        },
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(ImageViewerPage),
        matching: find.byType(LivePhotoPlayButton),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(player.calls, contains('play'));
    final gallery = tester.widget<ExtendedImageGesturePageView>(
      find.byType(ExtendedImageGesturePageView),
    );
    gallery.controller.jumpToPage(1);
    await tester.pumpAndSettle();
    expect(find.byType(LivePhotoViewerOverlay), findsNothing);
    expect(find.byType(VideoPlayer), findsNothing);
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    expect(player.calls, contains('dispose'));
    Navigator.of(tester.element(find.byType(ImageViewerPage))).pop();
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('查看器提前准备但不自动播放，离开时取消准备和释放播放器', (tester) async {
    player.delayInitialization = true;
    await mount(tester);
    expect(cache.requests, isEmpty);
    await tester.tapAt(tester.getCenter(find.byType(Image)));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 250));
    expect(cache.requests, hasLength(1));
    expect(player.calls.where((call) => call == 'create'), hasLength(1));
    expect(player.calls, isNot(contains('play')));
    final button = find.descendant(
      of: find.byType(ImageViewerPage),
      matching: find.byType(LivePhotoPlayButton),
    );
    await tester.tap(button);
    await tester.pump();
    expect(cache.requests, hasLength(1), reason: '点击复用正在准备的任务');
    await tester.tap(findAppIcon(AppIcons.close));
    await tester.pump();
    expect(cache.consumers.single.isCancelled, isTrue);
    player.initialized(0);
    await tester.pumpAndSettle();
    expect(player.calls, isNot(contains('play')));
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(player.calls, contains('dispose'));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('查看器只预备未播放时，切后台也移除已挂载表面', (tester) async {
    await mount(tester);
    await tester.tapAt(tester.getCenter(find.byType(Image)));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 250));
    await tester.pump();
    expect(find.byType(VideoPlayer), findsOneWidget);
    expect(player.calls, isNot(contains('play')));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    expect(cache.consumers.single.isCancelled, isTrue);
    final prepared = tester.state<LivePhotoPlaybackState>(
      find.descendant(
        of: find.byType(ImageViewerPage),
        matching: find.byType(LivePhotoPlayback),
      ),
    );
    expect(prepared.controller, isNull);
    // paused 时 Flutter 停止绘帧，恢复后的第一帧应卸载旧表面。
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(find.byType(VideoPlayer), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('首次网络播放使用分段入口，准备好且进度前进后才显示短片', (tester) async {
    cache.playbackUri = Uri.parse('http://127.0.0.1:32100/session/clip.mp4');
    player.advancePosition = false;
    await mount(tester);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    await tester.pump();
    expect(player.sources.single.sourceType, DataSourceType.network);
    expect(player.sources.single.uri, cache.playbackUri.toString());
    expect(player.sources.single.formatHint, VideoFormat.other);
    final state = tester.state<LivePhotoPlaybackState>(
      find.byType(LivePhotoPlayback),
    );
    expect(state.loading, isTrue);
    expect(state.showLoading, isFalse, reason: '瞬时等待不闪进度圈');
    expect(state.playing, isFalse);
    expect(find.byType(VideoPlayer), findsOneWidget, reason: '表面提前挂载');
    expect(
      tester
          .widget<LivePhotoVideoSurface>(find.byType(LivePhotoVideoSurface))
          .visible,
      isFalse,
    );
    await tester.pump(const Duration(milliseconds: 200));
    expect(state.showLoading, isTrue);
    player.advancePosition = true;
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(state.playing, isTrue);
    expect(state.loading, isFalse);
    expect(
      tester
          .widget<LivePhotoVideoSurface>(find.byType(LivePhotoVideoSurface))
          .visible,
      isTrue,
    );
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    expect(state.playing, isFalse);
    expect(player.calls.where((call) => call == 'create'), hasLength(1));
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    expect(
      player.calls.where((call) => call == 'create'),
      hasLength(1),
      reason: '重播复用控制器',
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('等待首帧时实际绘制播放表面，停止后重播仍能出帧', (tester) async {
    player.requirePaintForProgress = true;
    await mount(tester);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    await tester.pump();
    final state = tester.state<LivePhotoPlaybackState>(
      find.byType(LivePhotoPlayback),
    );
    expect(state.playing, isFalse);
    expect(find.byType(VideoPlayer), findsOneWidget);
    expect(player.paintedIds, contains(0), reason: '不能只挂组件而跳过绘制');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(state.playing, isTrue);
    expect(state.loading, isFalse);
    await tester.pump(const Duration(milliseconds: 150));
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(state.playing, isFalse);
    expect(find.byType(VideoPlayer), findsOneWidget);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(state.playing, isTrue);
    expect(player.sources, hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('分段入口初始化失败时只回退一次本地文件，关闭后不继续回退', (tester) async {
    cache.playbackUri = Uri.parse('http://127.0.0.1:32100/session/clip.mp4');
    player.delayInitialization = true;
    await mount(tester);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    player.delayInitialization = false;
    player.events[0]!.addError(
      PlatformException(code: 'VideoError', message: '网络源不可用'),
    );
    await tester.pump();
    await tester.pump();
    expect(cache.fallbacks, 1);
    expect(player.sources.map((source) => source.sourceType), [
      DataSourceType.network,
      DataSourceType.file,
    ]);
    expect(player.calls, contains('play'));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    expect(cache.fallbacks, 1);
  });

  testWidgets('缓存缓冲中允许取消，播放长时间无进展可重试', (tester) async {
    player.advancePosition = false;
    await mount(tester);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    final state = tester.state<LivePhotoPlaybackState>(
      find.byType(LivePhotoPlayback),
    );
    expect(state.failed, isTrue);
    expect(state.loading, isFalse);
    expect(find.byType(VideoPlayer), findsNothing);
    player.advancePosition = true;
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(state.failed, isFalse);
    expect(state.playing, isTrue);
    player.events[1]!.add(VideoEvent(eventType: VideoEventType.bufferingStart));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(state.showLoading, isTrue);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    expect(state.playing, isFalse);
    expect(state.loading, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('资源准备超时结束 loading，旧结果不影响重试', (tester) async {
    final held = cache.openHold = Completer<void>();
    await mount(tester);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    final state = tester.state<LivePhotoPlaybackState>(
      find.byType(LivePhotoPlayback),
    );
    expect(state.loading, isTrue);
    await tester.pump(const Duration(seconds: 31));
    await tester.pump();
    expect(state.loading, isFalse);
    expect(state.failed, isTrue);
    expect(cache.consumers.single.isCancelled, isTrue);
    expect(player.sources, isEmpty);
    cache.openHold = null;
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump();
    expect(state.playing, isTrue);
    held.complete();
    await tester.pump();
    expect(state.playing, isTrue);
    expect(player.sources, hasLength(1));
    expect(cache.consumers.last.isCancelled, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('网络初始化失败后，本地补齐也受整次准备时限约束', (tester) async {
    cache.playbackUri = Uri.parse('http://127.0.0.1:32100/session/clip.mp4');
    final held = cache.fallbackHold = Completer<void>();
    player.delayInitialization = true;
    await mount(tester);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    player.events[0]!.addError(
      PlatformException(code: 'VideoError', message: '网络源不可用'),
    );
    await tester.pump();
    expect(cache.fallbacks, 1);
    await tester.pump(const Duration(seconds: 31));
    await tester.pump();
    final state = tester.state<LivePhotoPlaybackState>(
      find.byType(LivePhotoPlayback),
    );
    expect(state.loading, isFalse);
    expect(state.failed, isTrue);
    expect(cache.consumers.single.isCancelled, isTrue);
    held.complete();
    await tester.pump();
    expect(player.sources, hasLength(1));
    expect(player.calls, isNot(contains('play')));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('从头定位一直未返回也会超时，迟到返回不会播放', (tester) async {
    final held = player.seekHold = Completer<void>();
    await mount(tester);
    await tester.tap(find.byType(LivePhotoPlayButton));
    await tester.pump();
    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    final state = tester.state<LivePhotoPlaybackState>(
      find.byType(LivePhotoPlayback),
    );
    expect(state.failed, isTrue);
    expect(state.loading, isFalse);
    expect(cache.consumers.single.isCancelled, isTrue);
    held.complete();
    await tester.pump();
    expect(player.calls, isNot(contains('play')));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}
