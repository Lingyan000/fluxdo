import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_avif/flutter_avif.dart' as fa;
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:image/image.dart' as img;
import 'package:shared_preferences/shared_preferences.dart';
// 测试替换视频播放器平台后端，验证切 URL 与异步竞态释放旧 session。
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/avif_image_provider.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/discourse_cook_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/media/playback_position_store.dart';
import 'package:fluxdo/services/media_compat_service.dart';
import 'package:fluxdo/services/sticker_thumbnail_source.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/utils/image_tool_bytes.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/lazy_image.dart';
import 'package:fluxdo/widgets/media_player/video/discourse_video_player.dart';
import 'package:fluxdo/widgets/media_player/video/video_player_session.dart';
import 'package:fluxdo/widgets/post/post_signature_block.dart';

Uint8List _encodeValidPng() {
  final picture = img.Image(width: 4, height: 4);
  img.fill(picture, color: img.ColorRgb8(64, 128, 255));
  return Uint8List.fromList(img.encodePng(picture));
}

/// 带有合法 PNG 文件头但载荷损坏的字节，确保触发 ocrBytes 嗅探路径并回退 png()。
Uint8List _corruptPngBytes() => Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR header
  0x00, 0x00, 0x00, 0x04, 0x00, 0x00, 0x00, 0x04, // 4x4
  0x08, 0x02, 0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, // broken CRC & truncated
  0x00, 0x00, 0x00, 0x00, 0x49, 0x44, 0x41, 0x54, // IDAT marker
]);

/// 带有合法 JPEG SOI 魔数头但正文损坏的字节。
Uint8List _corruptJpegBytes() => Uint8List.fromList([
  0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46,
  0x49, 0x46, 0x00, 0x01, 0x01, 0x00, 0xDE, 0xAD,
]);

class _SpyCodec implements ui.Codec {
  _SpyCodec({this.delegate, this.failOnGetNextFrame = false});

  final ui.Codec? delegate;
  final bool failOnGetNextFrame;
  int disposeCount = 0;

  @override
  int get frameCount => delegate?.frameCount ?? 1;

  @override
  int get repetitionCount => delegate?.repetitionCount ?? 0;

  @override
  Future<ui.FrameInfo> getNextFrame() {
    if (failOnGetNextFrame) {
      return Future<ui.FrameInfo>.error(StateError('decode frame failed'));
    }
    return delegate!.getNextFrame();
  }

  @override
  void dispose() {
    disposeCount++;
    delegate?.dispose();
  }
}

class _SpyImageDescriptor implements ui.ImageDescriptor {
  _SpyImageDescriptor({
    this.delegate,
    this.failOnInstantiateCodec = false,
    this.failOnGetNextFrame = false,
  });

  final ui.ImageDescriptor? delegate;
  final bool failOnInstantiateCodec;
  final bool failOnGetNextFrame;
  int disposeCount = 0;
  _SpyCodec? lastCodec;

  @override
  int get width => delegate?.width ?? 16;

  @override
  int get height => delegate?.height ?? 16;

  @override
  int get bytesPerPixel => delegate?.bytesPerPixel ?? 4;

  @override
  Future<ui.Codec> instantiateCodec({
    int? targetWidth,
    int? targetHeight,
    ui.TargetPixelFormat targetFormat = ui.TargetPixelFormat.dontCare,
  }) async {
    if (failOnInstantiateCodec) {
      throw StateError('instantiateCodec failed');
    }
    final realCodec = delegate == null
        ? null
        : await delegate!.instantiateCodec(
            targetWidth: targetWidth,
            targetHeight: targetHeight,
            targetFormat: targetFormat,
          );
    final spy = _SpyCodec(
      delegate: realCodec,
      failOnGetNextFrame: failOnGetNextFrame,
    );
    lastCodec = spy;
    return spy;
  }

  @override
  void dispose() {
    disposeCount++;
    delegate?.dispose();
  }
}

Future<ui.Image> _createSolidUiImage({int width = 16, int height = 16}) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xFF336699),
  );
  final picture = recorder.endRecording();
  try {
    return await picture.toImage(width, height);
  } finally {
    picture.dispose();
  }
}

class _SpyAvifCodec implements fa.AvifCodec {
  _SpyAvifCodec({
    required this.frameCount,
    required this.nextFrameLoader,
  });

  @override
  final int frameCount;
  final Future<fa.AvifFrameInfo> Function() nextFrameLoader;
  int disposeCount = 0;
  int getNextFrameCalls = 0;

  @override
  int get durationMs => 100;

  @override
  Future<void> ready() async {}

  @override
  Future<fa.AvifFrameInfo> getNextFrame() {
    getNextFrameCalls++;
    return nextFrameLoader();
  }

  @override
  void dispose() {
    disposeCount++;
  }
}

class _FakeLookupUrlsAdapter implements HttpClientAdapter {
  _FakeLookupUrlsAdapter(this._resolver);

  final Map<String, String> Function(List<String> requestedShortUrls) _resolver;
  int postCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    postCount++;
    final List<String> requested;
    final data = options.data;
    if (data is Map && data['short_urls'] is List) {
      requested = (data['short_urls'] as List).cast<String>();
    } else if (data is String) {
      final decoded = jsonDecode(data) as Map<String, dynamic>;
      requested = (decoded['short_urls'] as List).cast<String>();
    } else if (requestStream != null) {
      final chunks = await requestStream.toList();
      final raw = utf8.decode([for (final c in chunks) ...c]);
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      requested = (decoded['short_urls'] as List).cast<String>();
    } else {
      requested = const [];
    }

    final resolved = _resolver(requested);
    final payload = [
      for (final entry in resolved.entries)
        {
          'short_url': entry.key,
          'url': entry.value,
          'short_path': '/uploads/short/${entry.key.hashCode}',
        },
    ];
    return ResponseBody.fromString(
      jsonEncode(payload),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _Probe206HttpAdapter implements HttpClientAdapter {
  _Probe206HttpAdapter({this.onRequest, this.gate});

  final VoidCallback? onRequest;
  final Completer<void>? gate;
  int requestCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requestCount++;
    onRequest?.call();
    final pendingGate = gate;
    if (pendingGate != null) {
      await pendingGate.future;
    }
    final streamController = StreamController<Uint8List>(
      onCancel: () => Future<void>.value(),
    );
    streamController.add(Uint8List.fromList(const [0, 0]));
    unawaited(streamController.close());
    return ResponseBody(
      streamController.stream,
      HttpStatus.partialContent,
      headers: const {
        'content-range': ['bytes 0-1/1024'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ControllableVideoPlatform extends VideoPlayerPlatform {
  final Map<int, StreamController<VideoEvent>> events = {};
  final Map<int, String> playerIdToUri = {};
  final Map<String, int> uriToPlayerId = {};
  final Map<String, int> createCallCounts = {};
  final List<int> disposedPlayerIds = [];
  final List<int> playedPlayerIds = [];
  final Map<String, Completer<void>> createGates = {};
  final Map<String, Completer<void>> initGates = {};
  final Set<String> failInitUris = {};
  final Map<String, PlatformException> lastInitErrors = {};
  final Map<int, bool> loopingStates = {};
  int _nextId = 1;

  void emitInitialized(String uri) {
    final id = uriToPlayerId[uri];
    if (id == null) return;
    final controller = events[id];
    if (controller == null || controller.isClosed) return;
    controller.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        size: const Size(1280, 720),
        duration: const Duration(seconds: 30),
      ),
    );
  }

  void emitInitError(String uri, String message) {
    final id = uriToPlayerId[uri];
    if (id == null) return;
    final controller = events[id];
    if (controller == null || controller.isClosed) return;
    final error = PlatformException(code: 'VideoError', message: message);
    lastInitErrors[uri] = error;
    controller.addError(error);
  }

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final uri = options.dataSource.uri ?? '';
    createCallCounts[uri] = (createCallCounts[uri] ?? 0) + 1;
    final createGate = createGates[uri];
    if (createGate != null) {
      await createGate.future;
    }
    final id = _nextId++;
    // 指定 onCancel 返回当前 Zone 的 Future，避免无 onCancel 时 cancel() 返回绑定在
    // _rootZone 的 Future._nullFuture，导致 FakeAsync 的 tester.pump() 无法推进
    // VideoPlayerController.dispose() 中 await _eventSubscription?.cancel() 之后的续体。
    final controller = StreamController<VideoEvent>(
      onCancel: () => Future<void>.value(),
    );
    events[id] = controller;
    playerIdToUri[id] = uri;
    uriToPlayerId[uri] = id;

    final gate = initGates[uri];
    if (gate != null) {
      unawaited(
        gate.future.then((_) {
          if (failInitUris.contains(uri)) {
            emitInitError(uri, 'gated init error for $uri');
          } else {
            emitInitialized(uri);
          }
        }),
      );
    } else if (failInitUris.contains(uri)) {
      emitInitError(uri, 'init error for $uri');
    } else {
      emitInitialized(uri);
    }
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) =>
      events[playerId]?.stream ?? const Stream<VideoEvent>.empty();

  @override
  Future<void> dispose(int playerId) async {
    disposedPlayerIds.add(playerId);
    final controller = events.remove(playerId);
    if (controller != null && !controller.isClosed) {
      await controller.close();
    }
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {
    loopingStates[playerId] = looping;
  }

  @override
  Future<void> play(int playerId) async {
    playedPlayerIds.add(playerId);
  }

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      SizedBox(key: ValueKey('video-view-${options.playerId}'));
}

class _VideoTestHost extends StatelessWidget {
  const _VideoTestHost({required this.slot});

  final ValueNotifier<Widget> slot;

  @override
  Widget build(BuildContext context) {
    final scheme = buildSeedPalette(
      seedColor: const Color(0xFF4C8DFF),
      brightness: Brightness.dark,
    );
    return TranslationProvider(
      child: AppWindow(
        navigatorKey: navigatorKey,
        theme: FluxThemeData.standard(
          colorScheme: scheme,
          extensions: [
            UiShapes.standard,
            FluxEmphasis(accent: scheme.primary, selected: scheme.primary),
            ThemeStyle.material,
          ],
        ),
        home: FluxScaffold(
          body: Center(
            child: SizedBox(
              width: 320,
              child: ValueListenableBuilder<Widget>(
                valueListenable: slot,
                builder: (_, child, _) => child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('ImageToolBytes 原生缓冲与描述符释放 (L-P2-8)', () {
    tearDown(ImageToolBytes.debugResetHooks);

    test('畸形 PNG / JPEG 经 png() 与 ocrBytes() 回退路径均释放全部 ImmutableBuffer', () async {
      final createdBuffers = <ui.ImmutableBuffer>[];
      ImageToolBytes.debugOnBufferCreated = createdBuffers.add;

      await expectLater(
        ImageToolBytes.png(_corruptPngBytes()),
        throwsA(anything),
      );
      expect(createdBuffers, hasLength(1));
      expect(createdBuffers.single.debugDisposed, isTrue);

      createdBuffers.clear();
      // ocrBytes 先头嗅探失败并吞异常，再回退到 png() 再次失败：两次缓冲必须全部释放
      await expectLater(
        ImageToolBytes.ocrBytes(_corruptJpegBytes()),
        throwsA(anything),
      );
      expect(createdBuffers, hasLength(2));
      for (final buffer in createdBuffers) {
        expect(buffer.debugDisposed, isTrue);
      }
    });

    test('instantiateCodec 与 getNextFrame 异常时释放 ImmutableBuffer / ImageDescriptor / Codec', () async {
      final createdBuffers = <ui.ImmutableBuffer>[];
      final createdDescriptors = <_SpyImageDescriptor>[];
      ImageToolBytes.debugOnBufferCreated = createdBuffers.add;
      ImageToolBytes.debugDescriptorLoader = (buffer) async {
        final spy = _SpyImageDescriptor(failOnInstantiateCodec: true);
        createdDescriptors.add(spy);
        return spy;
      };

      await expectLater(
        ImageToolBytes.png(_encodeValidPng()),
        throwsA(isA<StateError>()),
      );
      expect(createdBuffers, hasLength(1));
      expect(createdBuffers.single.debugDisposed, isTrue);
      expect(createdDescriptors.single.disposeCount, 1);

      createdBuffers.clear();
      createdDescriptors.clear();
      ImageToolBytes.debugDescriptorLoader = (buffer) async {
        final spy = _SpyImageDescriptor(failOnGetNextFrame: true);
        createdDescriptors.add(spy);
        return spy;
      };

      await expectLater(
        ImageToolBytes.png(_encodeValidPng()),
        throwsA(isA<StateError>()),
      );
      expect(createdBuffers, hasLength(1));
      expect(createdBuffers.single.debugDisposed, isTrue);
      expect(createdDescriptors.single.disposeCount, 1);
      expect(createdDescriptors.single.lastCodec?.disposeCount, 1);
    });

    test('合法 PNG 正常通过 ocrBytes() 与 png() 时不泄漏原生资源', () async {
      final pngBytes = _encodeValidPng();
      final createdBuffers = <ui.ImmutableBuffer>[];
      final createdDescriptors = <_SpyImageDescriptor>[];
      ImageToolBytes.debugOnBufferCreated = createdBuffers.add;
      ImageToolBytes.debugDescriptorLoader = (buffer) async {
        final real = await ui.ImageDescriptor.encoded(buffer);
        final spy = _SpyImageDescriptor(delegate: real);
        createdDescriptors.add(spy);
        return spy;
      };

      final fast = await ImageToolBytes.ocrBytes(pngBytes);
      expect(fast, same(pngBytes));
      expect(createdBuffers, hasLength(1));
      expect(createdBuffers.single.debugDisposed, isTrue);
      expect(createdDescriptors.single.disposeCount, 1);

      createdBuffers.clear();
      createdDescriptors.clear();
      final reencoded = await ImageToolBytes.png(pngBytes);
      expect(reencoded, isNotEmpty);
      expect(createdBuffers, hasLength(1));
      expect(createdBuffers.single.debugDisposed, isTrue);
      expect(createdDescriptors.single.disposeCount, 1);
      expect(createdDescriptors.single.lastCodec?.disposeCount, 1);
    });
  });

  group('AvifImageProvider 缩略图解码资源释放与 LRU 上限 (L-P2-3)', () {
    tearDown(AvifImageProvider.debugClearKnownThumbnailKeys);

    test('_decodeThumbnailBytes 正常与异常路径均释放 ImmutableBuffer、ImageDescriptor 与 Codec', () async {
      final validPng = _encodeValidPng();
      final createdBuffers = <ui.ImmutableBuffer>[];
      _SpyImageDescriptor? spyDescriptor;

      final info = await AvifImageProvider.debugDecodeThumbnailBytes(
        validPng,
        onBufferCreated: createdBuffers.add,
        descriptorLoader: (buffer) async {
          final real = await ui.ImageDescriptor.encoded(buffer);
          return spyDescriptor = _SpyImageDescriptor(delegate: real);
        },
      );
      expect(createdBuffers.single.debugDisposed, isTrue);
      expect(spyDescriptor?.disposeCount, 1);
      expect(spyDescriptor?.lastCodec?.disposeCount, 1);
      info.dispose();

      // 畸形字节导致 ImageDescriptor.encoded 抛错时，ImmutableBuffer 必须释放
      createdBuffers.clear();
      await expectLater(
        AvifImageProvider.debugDecodeThumbnailBytes(
          _corruptPngBytes(),
          onBufferCreated: createdBuffers.add,
        ),
        throwsA(anything),
      );
      expect(createdBuffers.single.debugDisposed, isTrue);

      // instantiateCodec 抛错时，ImmutableBuffer 与 ImageDescriptor 必须全部释放
      createdBuffers.clear();
      spyDescriptor = null;
      await expectLater(
        AvifImageProvider.debugDecodeThumbnailBytes(
          validPng,
          onBufferCreated: createdBuffers.add,
          descriptorLoader: (_) async =>
              spyDescriptor = _SpyImageDescriptor(failOnInstantiateCodec: true),
        ),
        throwsA(isA<StateError>()),
      );
      expect(createdBuffers.single.debugDisposed, isTrue);
      expect(spyDescriptor?.disposeCount, 1);

      // codec.getNextFrame() 抛错时，ImmutableBuffer、ImageDescriptor 与 Codec 必须全部释放
      createdBuffers.clear();
      spyDescriptor = null;
      await expectLater(
        AvifImageProvider.debugDecodeThumbnailBytes(
          validPng,
          onBufferCreated: createdBuffers.add,
          descriptorLoader: (_) async =>
              spyDescriptor = _SpyImageDescriptor(failOnGetNextFrame: true),
        ),
        throwsA(isA<StateError>()),
      );
      expect(createdBuffers.single.debugDisposed, isTrue);
      expect(spyDescriptor?.disposeCount, 1);
      expect(spyDescriptor?.lastCodec?.disposeCount, 1);
    });

    test('已预热缩略图 key 集合按 LRU 上限淘汰最久未用项', () {
      AvifImageProvider.debugClearKnownThumbnailKeys();
      const limit = AvifImageProvider.maxKnownThumbnailKeys;
      for (var i = 0; i < limit; i++) {
        AvifImageProvider.debugRememberKnownThumbnailKey('k$i');
      }
      // 刷新 k0 使其成为最新，再写入 1 条，应淘汰 k1 而保留 k0
      expect(AvifImageProvider.debugHasKnownThumbnailKey('k0'), isTrue);
      AvifImageProvider.debugRememberKnownThumbnailKey('k_extra');

      expect(AvifImageProvider.debugKnownThumbnailKeyCount, limit);
      expect(AvifImageProvider.debugHasKnownThumbnailKey('k0'), isTrue);
      expect(AvifImageProvider.debugHasKnownThumbnailKey('k1'), isFalse);
      expect(AvifImageProvider.debugHasKnownThumbnailKey('k_extra'), isTrue);
    });

    test('首帧回调中同步退订不重复 dispose 单帧 codec 且暂停后不再为动图排定时器，缩放异常不漏源图', () async {
      // 1. 单帧 AVIF：最后一个监听者在首帧回调中同步 removeListener（模拟 TickerMode 关闭）
      final singleFrameGate = Completer<fa.AvifFrameInfo>();
      final singleCodec = _SpyAvifCodec(
        frameCount: 1,
        nextFrameLoader: () => singleFrameGate.future,
      );
      final singleCompleter = AvifImageProvider.debugCreateAnimatedCompleter(
        codecFactory: () async => singleCodec,
      );
      late final ImageStreamListener singleListener;
      var singleReceived = 0;
      singleListener = ImageStreamListener((info, _) {
        singleReceived++;
        singleCompleter.removeListener(singleListener);
        info.dispose();
      });
      singleCompleter.addListener(singleListener);
      await Future<void>.delayed(Duration.zero);

      final singleImage = await _createSolidUiImage();
      singleFrameGate.complete(
        fa.AvifFrameInfo(image: singleImage, duration: Duration.zero),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(singleReceived, 1);
      expect(singleCodec.disposeCount, 1);
      expect(
        AvifImageProvider.debugHasActiveAnimationTimer(singleCompleter),
        isFalse,
      );

      // 2. 多帧动图 AVIF：首帧回调中同步退订后立即释放 codec，且不得继续排定时器触发后续解码
      final multiFrameGate = Completer<fa.AvifFrameInfo>();
      final multiCodec = _SpyAvifCodec(
        frameCount: 3,
        nextFrameLoader: () => multiFrameGate.future,
      );
      final multiCompleter = AvifImageProvider.debugCreateAnimatedCompleter(
        codecFactory: () async => multiCodec,
      );
      late final ImageStreamListener multiListener;
      var multiReceived = 0;
      multiListener = ImageStreamListener((info, _) {
        multiReceived++;
        multiCompleter.removeListener(multiListener);
        info.dispose();
      });
      multiCompleter.addListener(multiListener);
      await Future<void>.delayed(Duration.zero);

      final multiImage = await _createSolidUiImage();
      multiFrameGate.complete(
        fa.AvifFrameInfo(
          image: multiImage,
          duration: const Duration(milliseconds: 30),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(multiReceived, 1);
      expect(multiCodec.disposeCount, 1);
      expect(multiCodec.getNextFrameCalls, 1);
      expect(
        AvifImageProvider.debugHasActiveAnimationTimer(multiCompleter),
        isFalse,
      );

      // 3. 动图超限帧缩放抛错：源 frame.image 必须在 finally 中释放
      final oversizedSource = await _createSolidUiImage(width: 32, height: 32);
      final resizeCodec = _SpyAvifCodec(
        frameCount: 2,
        nextFrameLoader: () async => fa.AvifFrameInfo(
          image: oversizedSource,
          duration: const Duration(milliseconds: 50),
        ),
      );
      final resizeCompleter = AvifImageProvider.debugCreateAnimatedCompleter(
        codecFactory: () async => resizeCodec,
        maxDimension: 8,
        resizeImage: (_, _) async => throw StateError('resize failed'),
      );
      Object? capturedError;
      final resizeListener = ImageStreamListener(
        (info, _) => info.dispose(),
        onError: (error, _) {
          capturedError = error;
        },
      );
      resizeCompleter.addListener(resizeListener);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(capturedError, isA<StateError>());
      expect(oversizedSource.debugDisposed, isTrue);
      resizeCompleter.removeListener(resizeListener);
      expect(resizeCodec.disposeCount, 1);
      expect(
        AvifImageProvider.debugHasActiveAnimationTimer(resizeCompleter),
        isFalse,
      );
    });

    test('AVIF 大图预览只提高静图分辨率，动图仍限制每帧尺寸', () async {
      final image = await _createSolidUiImage(width: 16, height: 64);
      addTearDown(image.dispose);
      for (final count in [1, 3]) {
        final codec = _SpyAvifCodec(
          frameCount: count,
          nextFrameLoader: () async => fa.AvifFrameInfo(
            image: image.clone(),
            duration: const Duration(milliseconds: 40),
          ),
        );
        final stream = AvifImageProvider.debugCreateAnimatedCompleter(
          codecFactory: () async => codec,
          maxDimension: 16,
          staticMaxDimension: 48,
        );
        final first = Completer<ImageInfo>();
        final listener = ImageStreamListener(
          (info, _) => first.complete(info),
          onError: first.completeError,
        );
        stream.addListener(listener);
        final info = await first.future;
        stream.removeListener(listener);
        addTearDown(info.dispose);
        expect(info.image.height, count == 1 ? 48 : 16);
        expect(codec.disposeCount, 1);
        expect(AvifImageProvider.debugHasActiveAnimationTimer(stream), isFalse);
      }
    });

    test('AVIF 回放保活帧时，静图或已同步退订的动图不重建解码器', () async {
      final image = await _createSolidUiImage();
      addTearDown(image.dispose);
      for (final count in [1, 3]) {
        var starts = 0;
        final stream = AvifImageProvider.debugCreateAnimatedCompleter(
          codecFactory: () async {
            starts++;
            return _SpyAvifCodec(
              frameCount: count,
              nextFrameLoader: () async => fa.AvifFrameInfo(
                image: image.clone(),
                duration: const Duration(milliseconds: 40),
              ),
            );
          },
        );
        final handle = stream.keepAlive();
        final first = ImageStreamListener((info, _) => info.dispose());
        stream.addListener(first);
        await Future<void>.delayed(Duration.zero);
        stream.removeListener(first);

        var received = 0;
        late final ImageStreamListener replay;
        replay = ImageStreamListener((info, sync) {
          received++;
          info.dispose();
          if (count > 1) stream.removeListener(replay);
        });
        stream.addListener(replay);
        await Future<void>.delayed(Duration.zero);
        if (count == 1) stream.removeListener(replay);
        handle.dispose();
        expect(starts, 1);
        expect(received, 1);
      }
    });

    testWidgets('AVIF 动图在应用隐藏时停止解码，回前台接续，退订时撤销等待', (tester) async {
      const delay = Duration(milliseconds: 40);
      final binding = tester.binding;
      final image = (await tester.runAsync(_createSolidUiImage))!;
      final codec = _SpyAvifCodec(
        frameCount: 3,
        nextFrameLoader: () async =>
            fa.AvifFrameInfo(image: image.clone(), duration: delay),
      );
      final stream = AvifImageProvider.debugCreateAnimatedCompleter(
        codecFactory: () async => codec,
      );
      final listener = ImageStreamListener((info, _) => info.dispose());
      stream.addListener(listener);
      try {
        await tester.pump();
        expect(codec.getNextFrameCalls, 1);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        await tester.pump(delay);
        expect(codec.getNextFrameCalls, 2);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump(delay * 5);
        expect(codec.getNextFrameCalls, 2);
        expect(AvifImageProvider.debugHasActiveAnimationTimer(stream), isFalse);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();
        await tester.pump(delay);
        expect(codec.getNextFrameCalls, 4);
        expect(codec.disposeCount, 0);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        await tester.pump(delay);
        expect(binding.transientCallbackCount, 1);
      } finally {
        stream.removeListener(listener);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        image.dispose();
      }
      expect(binding.transientCallbackCount, 0);
      await tester.pump(delay * 5);
      expect(codec.getNextFrameCalls, 4);
      expect(codec.disposeCount, 1);
    });

    test('保活 completer 快速暂停再恢复时，旧挂起工厂不阻塞新一代启动，旧 codec 释放一次且新监听收到后续帧', () async {
      final img0 = await _createSolidUiImage(width: 8, height: 8);
      final imgB1 = await _createSolidUiImage(width: 12, height: 12);
      final imgB2 = await _createSolidUiImage(width: 16, height: 16);
      final imgB3 = await _createSolidUiImage(width: 16, height: 16);
      addTearDown(() {
        for (final img in [img0, imgB1, imgB2, imgB3]) {
          if (!img.debugDisposed) img.dispose();
        }
      });

      final codec0 = _SpyAvifCodec(
        frameCount: 3,
        nextFrameLoader: () async => fa.AvifFrameInfo(
          image: img0.clone(),
          duration: const Duration(milliseconds: 200),
        ),
      );
      final codecA = _SpyAvifCodec(
        frameCount: 3,
        nextFrameLoader: () async => fa.AvifFrameInfo(
          image: img0.clone(),
          duration: const Duration(milliseconds: 200),
        ),
      );
      var bFrameSeq = 0;
      final codecB = _SpyAvifCodec(
        frameCount: 3,
        nextFrameLoader: () async {
          final frameImage = switch (bFrameSeq++) {
            0 => imgB1.clone(),
            1 => imgB2.clone(),
            _ => imgB3.clone(),
          };
          return fa.AvifFrameInfo(
            image: frameImage,
            duration: const Duration(milliseconds: 25),
          );
        },
      );

      final factoryAGate = Completer<fa.AvifCodec>();
      final factoryBGate = Completer<fa.AvifCodec>();
      var factoryCalls = 0;

      final completer = AvifImageProvider.debugCreateAnimatedCompleter(
        codecFactory: () {
          factoryCalls++;
          return switch (factoryCalls) {
            1 => Future<fa.AvifCodec>.value(codec0),
            2 => factoryAGate.future,
            _ => factoryBGate.future,
          };
        },
      );
      final keepAlive = completer.keepAlive();
      addTearDown(keepAlive.dispose);

      // 1. 首轮拿到静帧后暂停（模拟已有静帧且 TickerMode 停用保活 completer）
      final firstFrameReceived = Completer<void>();
      final l0 = ImageStreamListener((info, _) {
        if (!firstFrameReceived.isCompleted) firstFrameReceived.complete();
        info.dispose();
      });
      completer.addListener(l0);
      await firstFrameReceived.future;
      completer.removeListener(l0);
      expect(codec0.disposeCount, 1);

      // 2. 恢复启动工厂 A（挂起中） -> 再次暂停 -> 立即恢复启动工厂 B
      final l1 = ImageStreamListener((info, _) => info.dispose());
      completer.addListener(l1);
      expect(factoryCalls, 2);

      completer.removeListener(l1);

      final receivedWidths = <int>[];
      final l2 = ImageStreamListener((info, synchronousCall) {
        // 跳过同步回放的旧静帧，仅记录新解码器交付的异步动画帧
        if (!synchronousCall) {
          receivedWidths.add(info.image.width);
        }
        info.dispose();
      });
      completer.addListener(l2);
      // 关键断言：不能被旧代际挂起中的工厂 A 阻塞，必须立即发起工厂 B
      expect(factoryCalls, 3);

      // 3. 放行旧工厂 A 与新工厂 B：旧 codec A 恰好释放 1 次，新监听 l2 收到后续动画帧
      factoryAGate.complete(codecA);
      await Future<void>.delayed(Duration.zero);
      expect(codecA.disposeCount, 1);

      factoryBGate.complete(codecB);
      await Future<void>.delayed(const Duration(milliseconds: 60));

      expect(receivedWidths, containsAllInOrder([12, 16]));
      expect(codecA.disposeCount, 1);

      completer.removeListener(l2);
      expect(codecB.disposeCount, 1);
      expect(
        AvifImageProvider.debugHasActiveAnimationTimer(completer),
        isFalse,
      );
    });
  });

  group('静态与单例缓存集合 LRU 上限淘汰 (L-P2-2 & L-P2-3)', () {
    tearDown(() async {
      LazyImage.debugClearKnownAspectRatios();
      PostSignatureBlock.debugClearKnownBrokenSignatures();
      VideoSessionRegistry.knownAspectRatios.clear();
      DiscourseService().debugClearUrlCache();
      DiscourseCookService().resetOneboxCachesForTest();
      StickerThumbnailSource.resetForTesting();
      await BlobImageCache.configureForTesting();
    });

    test('LazyImage 宽高比静态缓存遵守 LRU 上限', () {
      const limit = LazyImage.maxKnownAspectRatios;
      for (var i = 0; i < limit; i++) {
        LazyImage.debugRememberAspectRatio('img-$i', 1.5);
      }
      expect(LazyImage.debugLookupAspectRatio('img-0'), 1.5);
      LazyImage.debugRememberAspectRatio('img-overflow', 2.0);

      expect(LazyImage.debugKnownAspectRatioCount, limit);
      expect(LazyImage.debugLookupAspectRatio('img-0'), 1.5);
      expect(LazyImage.debugLookupAspectRatio('img-1'), isNull);
      expect(LazyImage.debugLookupAspectRatio('img-overflow'), 2.0);
    });

    test('PostSignatureBlock 已知失败签名 URL 集合遵守 LRU 上限', () {
      const limit = PostSignatureBlock.maxKnownBrokenSignatures;
      for (var i = 0; i < limit; i++) {
        PostSignatureBlock.debugMarkKnownBrokenSignature('https://sig.test/$i');
      }
      expect(
        PostSignatureBlock.debugIsKnownBrokenSignature('https://sig.test/0'),
        isTrue,
      );
      PostSignatureBlock.debugMarkKnownBrokenSignature('https://sig.test/new');

      expect(PostSignatureBlock.debugKnownBrokenSignatureCount, limit);
      expect(
        PostSignatureBlock.debugIsKnownBrokenSignature('https://sig.test/0'),
        isTrue,
      );
      expect(
        PostSignatureBlock.debugIsKnownBrokenSignature('https://sig.test/1'),
        isFalse,
      );
    });

    test('VideoSessionRegistry.knownAspectRatios 与 _sessions 遵守 LRU 上限', () async {
      const ratioLimit = VideoSessionRegistry.maxKnownAspectRatios;
      for (var i = 0; i < ratioLimit; i++) {
        VideoSessionRegistry.knownAspectRatios['https://v.test/$i.mp4'] = 1.6;
      }
      expect(
        VideoSessionRegistry.knownAspectRatios['https://v.test/0.mp4'],
        1.6,
      );
      VideoSessionRegistry.knownAspectRatios['https://v.test/new.mp4'] = 1.8;
      expect(VideoSessionRegistry.knownAspectRatios.length, ratioLimit);
      expect(
        VideoSessionRegistry.knownAspectRatios.containsKey(
          'https://v.test/0.mp4',
        ),
        isTrue,
      );
      expect(
        VideoSessionRegistry.knownAspectRatios.containsKey(
          'https://v.test/1.mp4',
        ),
        isFalse,
      );

      final originalPlatform = VideoPlayerPlatform.instance;
      final fakePlatform = _ControllableVideoPlatform();
      VideoPlayerPlatform.instance = fakePlatform;
      addTearDown(() {
        VideoPlayerPlatform.instance = originalPlatform;
      });

      var releasedOldest = false;
      final retainedSessions = <VideoPlayerSession>[];
      const sessionLimit = VideoSessionRegistry.maxSessions;
      // 第 0 个不 retain（模拟孤儿），淘汰时应同步触发 onRelease
      VideoSessionRegistry.obtain(
        'https://v.test/s0.mp4',
        onRelease: () async {
          releasedOldest = true;
        },
      );
      for (var i = 1; i <= sessionLimit; i++) {
        final s = VideoSessionRegistry.obtain('https://v.test/s$i.mp4')
          ..retain();
        retainedSessions.add(s);
      }

      expect(VideoSessionRegistry.debugSessionCount, sessionLimit);
      expect(
        VideoSessionRegistry.debugContainsSession('https://v.test/s0.mp4'),
        isFalse,
      );
      expect(releasedOldest, isTrue);

      for (final s in retainedSessions) {
        s.release();
      }
      expect(VideoSessionRegistry.debugSessionCount, 0);
    });

    test('DiscourseService._urlCache 遵守 LRU 上限并支持命中刷新', () {
      final service = DiscourseService();
      service.debugClearUrlCache();
      const limit = DiscourseService.maxUrlCacheEntries;
      for (var i = 0; i < limit; i++) {
        service.debugPutUrlCache(
          'upload://u$i.png',
          ResolvedUploadUrl(url: 'https://cdn.test/u$i.png'),
        );
      }
      expect(service.debugGetUrlCache('upload://u0.png')?.url, isNotNull);
      service.debugPutUrlCache(
        'upload://overflow.png',
        const ResolvedUploadUrl(url: 'https://cdn.test/overflow.png'),
      );

      expect(service.debugUrlCacheLength, limit);
      expect(service.debugGetUrlCache('upload://u0.png'), isNotNull);
      expect(service.debugGetUrlCache('upload://u1.png'), isNull);
      expect(service.debugGetUrlCache('upload://overflow.png'), isNotNull);
    });

    test('单次微批解析超过 LRU 上限(513 成功 + 1 缺失)时所有成功等待者均拿到各自 URL 且不被误标 missing', () async {
      final service = DiscourseService();
      service.debugClearUrlCache();

      final dio = service.dio;
      final savedAdapter = dio.httpClientAdapter;
      final savedInterceptors = List<Interceptor>.from(dio.interceptors);
      const missingShortUrl = 'upload://genuinely-missing.png';
      final fakeAdapter = _FakeLookupUrlsAdapter((requested) {
        final map = <String, String>{};
        for (final shortUrl in requested) {
          if (shortUrl == missingShortUrl) continue;
          final suffix = shortUrl.substring('upload://'.length);
          map[shortUrl] = 'https://cdn.example.test/resolved/$suffix';
        }
        return map;
      });
      dio.interceptors.clear();
      dio.httpClientAdapter = fakeAdapter;
      addTearDown(() {
        service.debugClearUrlCache();
        dio.httpClientAdapter = savedAdapter;
        dio.interceptors
          ..clear()
          ..addAll(savedInterceptors);
      });

      const totalSuccess = DiscourseService.maxUrlCacheEntries + 1;
      final successShortUrls = List<String>.generate(
        totalSuccess,
        (i) => 'upload://batch_$i.png',
      );

      final futures = <Future<ResolvedUploadUrl?>>[
        for (final shortUrl in successShortUrls)
          service.resolveShortUpload(shortUrl),
        service.resolveShortUpload(missingShortUrl),
      ];
      final results = await Future.wait(futures);

      expect(fakeAdapter.postCount, 1);
      for (var i = 0; i < totalSuccess; i++) {
        final resolved = results[i];
        expect(resolved, isNotNull, reason: '第 $i 条成功短链不能因 LRU 淘汰返回 null');
        expect(resolved!.isMissing, isFalse, reason: '第 $i 条成功短链不能被误标 missing');
        expect(resolved.url, 'https://cdn.example.test/resolved/batch_$i.png');
      }

      final missingResolved = results.last;
      expect(missingResolved, isNotNull);
      expect(missingResolved!.isMissing, isTrue);

      // 确认第 0 条虽被 LRU 挤出全局缓存，但绝未被误写为 missing 负缓存；
      // 而真正缺失的短链已命中负缓存，后续 resolveShortUrl 直接返回 null 不发新请求。
      expect(service.debugUrlCacheLength, DiscourseService.maxUrlCacheEntries);
      expect(service.debugGetUrlCache(successShortUrls.first), isNull);
      expect(await service.resolveShortUrl(missingShortUrl), isNull);
      expect(fakeAdapter.postCount, 1);
    });

    test('DiscourseCookService attempted 集合遵守 LRU 上限', () {
      final cook = DiscourseCookService();
      cook.resetOneboxCachesForTest();
      const blockLimit = DiscourseCookService.oneboxAttemptedLimit;
      for (var i = 0; i < blockLimit; i++) {
        expect(cook.debugRecordOneboxAttempted('https://b.test/$i'), isTrue);
      }
      // 重复记录返回 false 并刷新 LRU
      expect(cook.debugRecordOneboxAttempted('https://b.test/0'), isFalse);
      expect(cook.debugRecordOneboxAttempted('https://b.test/extra'), isTrue);
      expect(cook.debugOneboxAttemptedCount, blockLimit);
      expect(cook.debugHasOneboxAttempted('https://b.test/0'), isTrue);
      expect(cook.debugHasOneboxAttempted('https://b.test/1'), isFalse);

      const inlineLimit = DiscourseCookService.inlineOneboxAttemptedLimit;
      for (var i = 0; i < inlineLimit; i++) {
        expect(
          cook.debugRecordInlineOneboxAttempted('https://i.test/$i'),
          isTrue,
        );
      }
      expect(cook.debugRecordInlineOneboxAttempted('https://i.test/0'), isFalse);
      expect(
        cook.debugRecordInlineOneboxAttempted('https://i.test/extra'),
        isTrue,
      );
      expect(cook.debugInlineOneboxAttemptedCount, inlineLimit);
      expect(cook.debugHasInlineOneboxAttempted('https://i.test/0'), isTrue);
      expect(cook.debugHasInlineOneboxAttempted('https://i.test/1'), isFalse);
    });

    test('BlobImageCache _touched 与 _missingPrimaries 遵守 LRU 上限', () {
      const touchedLimit = BlobImageCache.maxTouchedEntries;
      for (var i = 0; i < touchedLimit; i++) {
        BlobImageCache.debugRecordTouchedPath('/tmp/blob-$i.jpg');
      }
      BlobImageCache.debugRecordTouchedPath('/tmp/blob-0.jpg');
      BlobImageCache.debugRecordTouchedPath('/tmp/blob-extra.jpg');

      expect(BlobImageCache.debugTouchedCount, touchedLimit);
      expect(BlobImageCache.debugContainsTouchedPath('/tmp/blob-0.jpg'), isTrue);
      expect(
        BlobImageCache.debugContainsTouchedPath('/tmp/blob-1.jpg'),
        isFalse,
      );

      const missingLimit = BlobImageCache.maxMissingPrimaries;
      for (var i = 0; i < missingLimit; i++) {
        BlobImageCache.debugRememberMissingPrimary('emoji|0|0|u$i');
      }
      BlobImageCache.debugRememberMissingPrimary('emoji|0|0|u0');
      BlobImageCache.debugRememberMissingPrimary('emoji|0|0|extra');

      expect(BlobImageCache.debugMissingPrimariesCount, missingLimit);
      expect(BlobImageCache.debugHasMissingPrimary('emoji|0|0|u0'), isTrue);
      expect(BlobImageCache.debugHasMissingPrimary('emoji|0|0|u1'), isFalse);
    });

    test('StickerThumbnailSource _proxyFailedUrls 遵守 LRU 上限', () {
      StickerThumbnailSource.resetForTesting();
      const limit = StickerThumbnailSource.maxProxyFailedUrls;
      for (var i = 0; i < limit; i++) {
        StickerThumbnailSource.debugMarkProxyFailedUrl(
          'https://sticker.test/$i.avif',
        );
      }
      StickerThumbnailSource.debugMarkProxyFailedUrl(
        'https://sticker.test/0.avif',
      );
      StickerThumbnailSource.debugMarkProxyFailedUrl(
        'https://sticker.test/extra.avif',
      );

      expect(StickerThumbnailSource.debugProxyFailedUrlCount, limit);
      expect(
        StickerThumbnailSource.debugIsProxyFailedUrl(
          'https://sticker.test/0.avif',
        ),
        isTrue,
      );
      expect(
        StickerThumbnailSource.debugIsProxyFailedUrl(
          'https://sticker.test/1.avif',
        ),
        isFalse,
      );
    });
  });

  group('DiscourseVideoPlayer didUpdateWidget 与异步竞态释放 (L-P2-4)', () {
    late VideoPlayerPlatform originalPlatform;
    late _ControllableVideoPlatform fakePlatform;

    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      // 提前在根 Zone 完成 PlaybackPositionStore 懒加载，
      // 避免 _loading Future 落在首个 testWidgets 已销毁的 FakeAsync Zone 中，
      // 导致后续 testWidgets 在 await PlaybackPositionStore.instance.restore() 时永不唤醒。
      await PlaybackPositionStore.instance.restore(
        'https://video.example.test/warmup.mp4',
      );
    });

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      MediaCompatService.instance.resetForTesting();
      MediaCompatService.debugAvPlatformOverride = false;
      originalPlatform = VideoPlayerPlatform.instance;
      fakePlatform = _ControllableVideoPlatform();
      VideoPlayerPlatform.instance = fakePlatform;
    });

    tearDown(() {
      VideoPlayerPlatform.instance = originalPlatform;
      MediaCompatService.debugAvPlatformOverride = null;
      MediaCompatService.instance.resetForTesting();
      VideoSessionRegistry.knownAspectRatios.clear();
    });

    testWidgets('切换 URL 时释放旧 VideoPlayerSession 并加载新视频', (tester) async {
      const urlA = 'https://video.example.test/a.mp4';
      const urlB = 'https://video.example.test/b.mp4';
      final slot = ValueNotifier<Widget>(
        const DiscourseVideoPlayer(urlA, aspectRatio: 16 / 9),
      );
      addTearDown(slot.dispose);

      await tester.pumpWidget(_VideoTestHost(slot: slot));
      await tester.pump();
      await tester.pump();

      final stateBefore = tester.state(find.byType(DiscourseVideoPlayer));
      final idA = fakePlatform.uriToPlayerId[urlA]!;
      expect(find.byKey(ValueKey('video-view-$idA')), findsOneWidget);
      expect(VideoSessionRegistry.debugContainsSession(urlA), isTrue);

      // 原地切换 URL，保持同一 State 走 didUpdateWidget，释放旧 session 并加载新 session
      slot.value = const DiscourseVideoPlayer(
        urlB,
        aspectRatio: 16 / 9,
        loop: true,
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();

      final idB = fakePlatform.uriToPlayerId[urlB]!;
      expect(tester.state(find.byType(DiscourseVideoPlayer)), same(stateBefore));
      expect(VideoSessionRegistry.debugContainsSession(urlA), isFalse);
      expect(VideoSessionRegistry.debugContainsSession(urlB), isTrue);
      expect(fakePlatform.disposedPlayerIds, contains(idA));
      expect(find.byKey(ValueKey('video-view-$idB')), findsOneWidget);
      expect(fakePlatform.loopingStates[idB], isTrue);

      slot.value = const SizedBox.shrink();
      await tester.pump();
      await tester.pump();
      expect(fakePlatform.disposedPlayerIds, contains(idB));
      expect(VideoSessionRegistry.debugSessionCount, 0);
    });

    testWidgets('旧初始化挂起期间切换 URL，旧结果晚到或失败不污染新视频且不泄漏', (
      tester,
    ) async {
      const urlSlow = 'https://video.example.test/slow.mp4';
      const urlFast = 'https://video.example.test/fast.mp4';
      final slowGate = Completer<void>();
      fakePlatform.initGates[urlSlow] = slowGate;
      fakePlatform.failInitUris.add(urlSlow);

      final slot = ValueNotifier<Widget>(
        DiscourseVideoPlayer(
          urlSlow,
          aspectRatio: 16 / 9,
          errorBuilder: (_, url, e) => Text('ERROR:$url:$e'),
        ),
      );
      addTearDown(slot.dispose);

      await tester.pumpWidget(_VideoTestHost(slot: slot));
      await tester.pump();
      final stateBefore = tester.state(find.byType(DiscourseVideoPlayer));
      final slowId = fakePlatform.uriToPlayerId[urlSlow]!;
      expect(fakePlatform.disposedPlayerIds, isNot(contains(slowId)));

      // 在 urlSlow 尚未完成初始化前直接切换到 urlFast
      slot.value = DiscourseVideoPlayer(
        urlFast,
        aspectRatio: 16 / 9,
        errorBuilder: (_, url, e) => Text('ERROR:$url:$e'),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump();

      final fastId = fakePlatform.uriToPlayerId[urlFast]!;
      expect(tester.state(find.byType(DiscourseVideoPlayer)), same(stateBefore));
      expect(VideoSessionRegistry.debugContainsSession(urlSlow), isFalse);
      expect(fakePlatform.disposedPlayerIds, contains(slowId));
      expect(find.byKey(ValueKey('video-view-$fastId')), findsOneWidget);

      // 放行旧请求的失败回调：不能把新视频覆写成 error，也不能误释放 fastId
      slowGate.complete();
      await tester.pump();
      await tester.pump();

      expect(find.textContaining('ERROR:'), findsNothing);
      expect(find.byKey(ValueKey('video-view-$fastId')), findsOneWidget);
      expect(fakePlatform.disposedPlayerIds, isNot(contains(fastId)));

      slot.value = const SizedBox.shrink();
      await tester.pump();
      await tester.pump();
      expect(fakePlatform.disposedPlayerIds, contains(fastId));
      expect(VideoSessionRegistry.debugSessionCount, 0);
    });

    testWidgets('createWithOptions 异步挂起期间卸载组件，晚返 playerId 立即释放且不继续配置', (
      tester,
    ) async {
      const urlPending = 'https://video.example.test/pending-create.mp4';
      final createGate = Completer<void>();
      fakePlatform.createGates[urlPending] = createGate;

      final slot = ValueNotifier<Widget>(
        const DiscourseVideoPlayer(
          urlPending,
          aspectRatio: 16 / 9,
          loop: true,
        ),
      );
      addTearDown(slot.dispose);

      await tester.pumpWidget(_VideoTestHost(slot: slot));
      await tester.pump();
      expect(fakePlatform.uriToPlayerId[urlPending], isNull);

      // 底层创建尚未返回时卸载播放器
      slot.value = const SizedBox.shrink();
      await tester.pump();
      await tester.pump();

      // 放行底层创建，旧代际必须释放新建 playerId 且不再调用 setLooping
      createGate.complete();
      await tester.pump();
      await tester.pump();

      final pendingId = fakePlatform.uriToPlayerId[urlPending]!;
      expect(fakePlatform.disposedPlayerIds, contains(pendingId));
      expect(fakePlatform.loopingStates.containsKey(pendingId), isFalse);
      expect(VideoSessionRegistry.debugSessionCount, 0);
    });

    testWidgets('同 URL 双播放器并发初始化只创建一次底层播放器，挂起期改 mimeType/loop/autoplay 生效且不误解绑新租约', (
      tester,
    ) async {
      const sharedUrl = 'https://video.example.test/shared-concurrent.mp4';
      final initGate = Completer<void>();
      fakePlatform.initGates[sharedUrl] = initGate;

      Widget buildPair({
        String? firstMimeType,
        bool firstLoop = false,
        bool firstAutoplay = false,
        bool showFirst = true,
        bool showSecond = true,
      }) {
        return Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (showFirst)
              DiscourseVideoPlayer(
                sharedUrl,
                key: const ValueKey('shared-player-1'),
                aspectRatio: 16 / 9,
                mimeType: firstMimeType,
                loop: firstLoop,
                autoplay: firstAutoplay,
              ),
            if (showSecond)
              const DiscourseVideoPlayer(
                sharedUrl,
                key: ValueKey('shared-player-2'),
                aspectRatio: 16 / 9,
              ),
          ],
        );
      }

      final slot = ValueNotifier<Widget>(buildPair());
      addTearDown(slot.dispose);

      await tester.pumpWidget(_VideoTestHost(slot: slot));
      await tester.pump();
      await tester.pump();

      // 两个同 URL 播放器并发挂载，底层 createWithOptions 必须只调用一次
      expect(fakePlatform.createCallCounts[sharedUrl], 1);
      final sharedId = fakePlatform.uriToPlayerId[sharedUrl]!;

      // 初始化仍挂起期间：修改播放器 1 的 mimeType（触发同 session 重租新 lease）以及 loop/autoplay
      slot.value = buildPair(
        firstMimeType: 'video/mp4',
        firstLoop: true,
        firstAutoplay: true,
      );
      await tester.pump();
      await tester.pump();
      expect(fakePlatform.createCallCounts[sharedUrl], 1);

      // 放行初始化：旧代际不得误解绑播放器 1 的新租约，双播放器均渲染且最新 loop/autoplay 生效
      initGate.complete();
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      await tester.pump();

      expect(fakePlatform.createCallCounts[sharedUrl], 1);
      expect(fakePlatform.disposedPlayerIds, isNot(contains(sharedId)));
      expect(find.byKey(ValueKey('video-view-$sharedId')), findsNWidgets(2));
      expect(fakePlatform.loopingStates[sharedId], isTrue);
      expect(fakePlatform.playedPlayerIds, contains(sharedId));

      // 先卸载播放器 1：播放器 2 仍持有效租约，底层控制器不得提前 dispose
      slot.value = buildPair(showFirst: false, showSecond: true);
      await tester.pump();
      await tester.pump();
      expect(fakePlatform.disposedPlayerIds, isNot(contains(sharedId)));
      expect(find.byKey(ValueKey('video-view-$sharedId')), findsOneWidget);

      // 再卸载播放器 2：引用计数归零，底层控制器立即释放
      slot.value = const SizedBox.shrink();
      await tester.pump();
      await tester.pump();
      expect(fakePlatform.disposedPlayerIds, contains(sharedId));
      expect(VideoSessionRegistry.debugSessionCount, 0);
    });

    testWidgets('初始化挂起期间仅更新 loop 与 autoplay 属性（不换源），初始化完成后应用最新配置', (
      tester,
    ) async {
      const url = 'https://video.example.test/update-props-while-init.mp4';
      final initGate = Completer<void>();
      fakePlatform.initGates[url] = initGate;

      final slot = ValueNotifier<Widget>(
        const DiscourseVideoPlayer(
          url,
          key: ValueKey('prop-update-player'),
          aspectRatio: 16 / 9,
          loop: false,
          autoplay: false,
        ),
      );
      addTearDown(slot.dispose);

      await tester.pumpWidget(_VideoTestHost(slot: slot));
      await tester.pump();
      final id = fakePlatform.uriToPlayerId[url]!;
      expect(fakePlatform.loopingStates.containsKey(id), isFalse);
      expect(fakePlatform.playedPlayerIds, isNot(contains(id)));

      // 初始化完成前更新 loop/autoplay 为 true
      slot.value = const DiscourseVideoPlayer(
        url,
        key: ValueKey('prop-update-player'),
        aspectRatio: 16 / 9,
        loop: true,
        autoplay: true,
      );
      await tester.pump();

      initGate.complete();
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();
      await tester.pump();

      expect(fakePlatform.createCallCounts[url], 1);
      expect(fakePlatform.loopingStates[id], isTrue);
      expect(fakePlatform.playedPlayerIds, contains(id));

      slot.value = const SizedBox.shrink();
      await tester.pump();
      await tester.pump();
      expect(fakePlatform.disposedPlayerIds, contains(id));
      expect(VideoSessionRegistry.debugSessionCount, 0);
    });

    testWidgets('Apple 平台首次初始化失败且 Range 探测返回 206 时，当前代际正常进入 errorBuilder 显示原错误', (
      tester,
    ) async {
      const url206 = 'https://video.example.test/apple-206-error.mp4';
      final tempCacheDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('media_compat_206_a_'),
      );
      final adapter206 = _Probe206HttpAdapter();
      final mockDio = Dio(
        BaseOptions(validateStatus: (s) => s != null && s >= 200 && s < 400),
      )..httpClientAdapter = adapter206;
      MediaCompatService.debugAvPlatformOverride = true;
      MediaCompatService.debugCacheDirOverride = () async => tempCacheDir!;
      MediaCompatService.debugStreamDioOverride = mockDio;
      addTearDown(() async {
        MediaCompatService.debugCacheDirOverride = null;
        MediaCompatService.debugStreamDioOverride = null;
        mockDio.close(force: true);
        if (tempCacheDir != null && tempCacheDir.existsSync()) {
          await tempCacheDir.delete(recursive: true);
        }
      });

      fakePlatform.failInitUris.add(url206);
      Object? capturedError;
      final slot = ValueNotifier<Widget>(
        DiscourseVideoPlayer(
          url206,
          aspectRatio: 16 / 9,
          errorBuilder: (_, url, error) {
            capturedError = error;
            return Text('ERROR:$url:$error');
          },
        ),
      );
      addTearDown(slot.dispose);

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await tester.runAsync(() async {
          await tester.pumpWidget(_VideoTestHost(slot: slot));
          for (var i = 0; i < 40; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump();
            if (find.textContaining('ERROR:$url206:').evaluate().isNotEmpty) {
              break;
            }
          }
        });

        final failedId = fakePlatform.uriToPlayerId[url206]!;
        final expectedError = fakePlatform.lastInitErrors[url206];
        expect(adapter206.requestCount, 1);
        expect(find.textContaining('ERROR:$url206:'), findsOneWidget);
        expect(capturedError, isA<PlatformException>());
        expect(capturedError, same(expectedError));
        final capturedPlatformError = capturedError as PlatformException;
        expect(capturedPlatformError.code, 'VideoError');
        expect(capturedPlatformError.message, 'init error for $url206');
        expect(fakePlatform.disposedPlayerIds, contains(failedId));
        expect(VideoSessionRegistry.debugSessionCount, 0);

        await tester.runAsync(() async {
          slot.value = const SizedBox.shrink();
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 10));
          await tester.pump();
        });
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('Apple 平台 Range 206 探测挂起期间切换到新视频，旧 206 返回不把错误显示到新视频上', (
      tester,
    ) async {
      const url206 = 'https://video.example.test/apple-206-race.mp4';
      const urlHealthy = 'https://video.example.test/apple-healthy-next.mp4';
      final tempCacheDir = await tester.runAsync(
        () => Directory.systemTemp.createTemp('media_compat_206_b_'),
      );
      final probeEntered = Completer<void>();
      final probeGate = Completer<void>();
      final adapter206 = _Probe206HttpAdapter(
        onRequest: () {
          if (!probeEntered.isCompleted) probeEntered.complete();
        },
        gate: probeGate,
      );
      final mockDio = Dio(
        BaseOptions(validateStatus: (s) => s != null && s >= 200 && s < 400),
      )..httpClientAdapter = adapter206;
      MediaCompatService.debugAvPlatformOverride = true;
      MediaCompatService.debugCacheDirOverride = () async => tempCacheDir!;
      MediaCompatService.debugStreamDioOverride = mockDio;
      addTearDown(() async {
        if (!probeGate.isCompleted) probeGate.complete();
        MediaCompatService.debugCacheDirOverride = null;
        MediaCompatService.debugStreamDioOverride = null;
        mockDio.close(force: true);
        if (tempCacheDir != null && tempCacheDir.existsSync()) {
          await tempCacheDir.delete(recursive: true);
        }
      });

      fakePlatform.failInitUris.add(url206);
      final slot = ValueNotifier<Widget>(
        DiscourseVideoPlayer(
          url206,
          aspectRatio: 16 / 9,
          errorBuilder: (_, url, error) => Text('ERROR:$url:$error'),
        ),
      );
      addTearDown(slot.dispose);

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        await tester.runAsync(() async {
          await tester.pumpWidget(_VideoTestHost(slot: slot));
          for (var i = 0; i < 40 && !probeEntered.isCompleted; i++) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            await tester.pump();
          }
          expect(probeEntered.isCompleted, isTrue);
          expect(adapter206.requestCount, 1);

          // 探测挂起期间切换到健康新视频
          slot.value = DiscourseVideoPlayer(
            urlHealthy,
            aspectRatio: 16 / 9,
            errorBuilder: (_, url, error) => Text('ERROR:$url:$error'),
          );
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();

          final healthyId = fakePlatform.uriToPlayerId[urlHealthy]!;
          expect(find.byKey(ValueKey('video-view-$healthyId')), findsOneWidget);
          expect(find.textContaining('ERROR:'), findsNothing);

          // 放行旧 206 探测返回：绝不能污染新视频的错误态或误释新视频句柄
          probeGate.complete();
          await Future<void>.delayed(const Duration(milliseconds: 40));
          await tester.pump();

          expect(find.byKey(ValueKey('video-view-$healthyId')), findsOneWidget);
          expect(find.textContaining('ERROR:'), findsNothing);
          expect(fakePlatform.disposedPlayerIds, isNot(contains(healthyId)));

          slot.value = const SizedBox.shrink();
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
          expect(fakePlatform.disposedPlayerIds, contains(healthyId));
          expect(VideoSessionRegistry.debugSessionCount, 0);
        });
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
