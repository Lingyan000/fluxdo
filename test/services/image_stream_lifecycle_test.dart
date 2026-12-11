import 'dart:async';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/image_stream_lifecycle.dart';
import 'package:fluxdo/utils/image_decode_gate.dart';

void main() {
  testWidgets('缓存监听不保活下载，两个真实消费者均离开后才取消', (tester) async {
    final cache = ManagedImageCache();
    final token = CancelToken();
    final stream = CancelableImageStreamCompleter(
      codec: Completer<ui.Codec>().future,
      scale: 1,
      cancellation: token,
    );
    final key = Object();
    cache.putIfAbsent(key, () => stream);
    final a = ImageStreamListener((_, _) {});
    final b = ImageStreamListener((_, _) {});
    stream.addListener(a);
    stream.addListener(b);
    stream.removeListener(a);
    await tester.pump(const Duration(milliseconds: 300));
    expect(token.isCancelled, isFalse);
    stream.removeListener(b);
    await tester.pump(const Duration(milliseconds: 200));
    stream.addListener(b);
    await tester.pump(const Duration(milliseconds: 100));
    expect(token.isCancelled, isFalse);
    stream.removeListener(b);
    await tester.pump(const Duration(milliseconds: 300));
    expect(token.isCancelled, isTrue);
    expect(cache.containsKey(key), isFalse);
  });

  testWidgets('无消费者主动取消不触发 FlutterError，但真实错误仍正常上报', (tester) async {
    final reported = <FlutterErrorDetails>[];
    final previousOnError = FlutterError.onError;
    FlutterError.onError = reported.add;
    addTearDown(() => FlutterError.onError = previousOnError);

    final cache = ManagedImageCache();
    final cancelToken = CancelToken();
    final cancelCodec = Completer<ui.Codec>();
    cancelToken.whenCancel.then((error) {
      if (!cancelCodec.isCompleted) cancelCodec.completeError(error);
    });
    final cancelStream = CancelableImageStreamCompleter(
      codec: cancelCodec.future,
      scale: 1,
      cancellation: cancelToken,
    );
    cache.putIfAbsent(Object(), () => cancelStream);
    // 默认 reportErrors=true 的消费者离场触发 No image consumers
    final listener = ImageStreamListener((_, _) {});
    cancelStream.addListener(listener);
    cancelStream.removeListener(listener);
    await tester.pump(const Duration(milliseconds: 300));
    expect(cancelToken.isCancelled, isTrue);
    expect(reported, isEmpty);

    // 真实失败（非自身取消）仍必须上报给监听者/FlutterError
    final failToken = CancelToken();
    final failCodec = Completer<ui.Codec>();
    final failStream = CancelableImageStreamCompleter(
      codec: failCodec.future,
      scale: 1,
      cancellation: failToken,
    );
    cache.putIfAbsent(Object(), () => failStream);
    failStream.addListener(ImageStreamListener((_, _) {}));
    failCodec.completeError(StateError('real decode error'));
    await tester.pump();
    expect(reported, hasLength(1));
    expect(reported.single.exception, isA<StateError>());
  });

  testWidgets('keepAlive 保留的原流取消后重新监听可收到取消错误且不触发全局上报', (tester) async {
    final reported = <FlutterErrorDetails>[];
    final previousOnError = FlutterError.onError;
    FlutterError.onError = reported.add;
    addTearDown(() => FlutterError.onError = previousOnError);

    final cache = ManagedImageCache();
    final token = CancelToken();
    final codec = Completer<ui.Codec>();
    token.whenCancel.then((error) {
      if (!codec.isCompleted) codec.completeError(error);
    });
    final stream = CancelableImageStreamCompleter(
      codec: codec.future,
      scale: 1,
      cancellation: token,
    );
    cache.putIfAbsent(Object(), () => stream);
    final handle = stream.keepAlive();
    addTearDown(handle.dispose);

    final firstListener = ImageStreamListener((_, _) {});
    stream.addListener(firstListener);
    stream.removeListener(firstListener);
    await tester.pump(const Duration(milliseconds: 260));
    expect(token.isCancelled, isTrue);
    expect(reported, isEmpty);

    final receivedErrors = <Object>[];
    final reattached = ImageStreamListener(
      (_, _) {},
      onError: (error, _) => receivedErrors.add(error),
    );
    stream.addListener(reattached);
    addTearDown(() => stream.removeListener(reattached));
    expect(receivedErrors, [same(token.cancelError)]);
    expect(reported, isEmpty);
  });

  testWidgets('旧图片流取消定时器不会误删同一缓存键下的新流', (tester) async {
    final cache = ManagedImageCache();
    final key = Object();

    final tokenA = CancelToken();
    final streamA = CancelableImageStreamCompleter(
      codec: Completer<ui.Codec>().future,
      scale: 1,
      cancellation: tokenA,
    );
    cache.putIfAbsent(key, () => streamA);
    final handleA = streamA.keepAlive();
    addTearDown(handleA.dispose);
    final listenerA = ImageStreamListener((_, _) {});
    streamA.addListener(listenerA);

    cache.evict(key);
    final tokenB = CancelToken();
    final streamB = CancelableImageStreamCompleter(
      codec: Completer<ui.Codec>().future,
      scale: 1,
      cancellation: tokenB,
    );
    cache.putIfAbsent(key, () => streamB);
    final listenerB = ImageStreamListener((_, _) {});
    streamB.addListener(listenerB);
    addTearDown(() => streamB.removeListener(listenerB));

    streamA.removeListener(listenerA);
    await tester.pump(const Duration(milliseconds: 260));
    expect(tokenA.isCancelled, isTrue);
    expect(tokenB.isCancelled, isFalse);
    expect(cache.containsKey(key), isTrue);
    expect(
      cache.putIfAbsent(key, () => throw StateError('unexpected loader')),
      same(streamB),
    );
  });

  for (final frameCount in [1, 2]) {
    testWidgets('$frameCount 帧旧资源重挂拒绝同步回放，所有保留监听收到替换动画', (tester) async {
      var valid = true;
      var reloads = 0;
      final replacement = Completer<ui.Codec>();
      final old = _Frames(1, frameCount);
      final animation = _Frames(10, 2, repetitions: 1);
      final stream = CancelableImageStreamCompleter(
        codec: Future.value(old),
        scale: 1,
        cancellation: CancelToken(),
        beforeEmitFrame: () => valid,
        reloadCodec: () {
          reloads++;
          return replacement.future;
        },
      );
      final handle = stream.keepAlive();
      final first = <int>[];
      final joined = <int>[];
      final removed = <int>[];
      final a = _record(first);
      final b = _record(joined);
      final c = _record(removed);
      stream.addListener(a);
      await tester.pump();
      await tester.pump();
      expect(first, [1]);
      if (frameCount == 1) expect(old.disposals, 1);
      valid = false;
      stream.addListener(c);
      stream.removeListener(c);
      expect(removed, isEmpty);
      expect(reloads, 1);
      valid = true; // 新凭据已取得，但新帧尚未交付。
      stream.addListener(b);
      expect(joined, isEmpty);
      replacement.complete(animation);
      await tester.pump();
      await tester.pump();
      expect(first, [1, 10]);
      expect(joined, [10]);
      await tester.pump(const Duration(milliseconds: 20));
      expect(joined, [10]);
      stream.removeListener(a);
      stream.removeListener(b);
      await tester.pump(const Duration(seconds: 1));
      expect(joined, [10]);
      stream.addListener(b);
      expect(joined, [10, 10]);
      await tester.pump();
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
      expect(joined, [10, 10, 11, 10, 11]);
      expect(removed, isEmpty);
      expect(first, [1, 10]);
      expect(reloads, 1);
      expect(old.disposals, 1);
      expect(animation.disposals, 1);
      stream.removeListener(b);
      handle.dispose();
      expect(stream.isDisposed, isTrue);
      expect(
        [...old.images, ...animation.images].every((i) => i.debugDisposed),
        isTrue,
      );
    });
  }

  testWidgets('单帧首次派发被拦后按替换动画的时钟播放，再次失效可切回单帧', (tester) async {
    final png = _Frames(1, 1);
    final gif = _Frames(10, 2);
    final latest = _Frames(20, 1);
    final replacements = [gif, latest];
    var reloads = 0;
    var valid = false;
    final widths = <int>[];
    final listener = _record(widths);
    final stream = CancelableImageStreamCompleter(
      codec: Future.value(png),
      scale: 1,
      cancellation: CancelToken(),
      beforeEmitFrame: () => valid,
      reloadCodec: () async {
        valid = true;
        return replacements[reloads++];
      },
    );
    stream.addListener(listener);
    await tester.pump();
    await tester.pump();
    expect(widths, [10]);
    await tester.pump(const Duration(milliseconds: 49));
    expect(widths, [10]);
    await tester.pump(const Duration(milliseconds: 1));
    expect(widths, [10, 11]);
    valid = false;
    await tester.pump(const Duration(milliseconds: 50));
    expect(widths, [10, 11, 20]);
    expect(reloads, 2);
    stream.removeListener(listener);
    for (final codec in [png, gif, latest]) {
      expect(codec.disposals, 1);
      expect(codec.images.every((image) => image.debugDisposed), isTrue);
    }
  });

  testWidgets('持续可见的动图在三次独立失效后逐轮交付新身份并继续播放', (tester) async {
    var generation = 0;
    var loaded = 0;
    final frames = <int>[];
    final listener = _record(frames);
    final stream = CancelableImageStreamCompleter(
      codec: Future.value(_Frames(1, 2)),
      scale: 1,
      cancellation: CancelToken(),
      beforeEmitFrame: () => loaded == generation,
      reloadCodec: () async {
        loaded = generation;
        return _Frames(10 * loaded, 2);
      },
    );
    stream.addListener(listener);
    await tester.pump();
    await tester.pump();
    expect(frames, [1]);
    for (generation = 1; generation <= 3; generation++) {
      final start = frames.length;
      await tester.pump(const Duration(milliseconds: 50));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(frames.sublist(start), [10 * generation, 10 * generation + 1]);
    }
    stream.removeListener(listener);
    expect(stream.isDisposed, isTrue);
  });

  for (final operation in ['clear', 'clearLiveImages', 'evict']) {
    for (final pending in [false, true]) {
      testWidgets('$operation 后仍被 Flutter 跟踪的外层键可以由原流驱逐，pending=$pending', (
        tester,
      ) async {
        final cache = ManagedImageCache();
        final key = Object();
        final codec = Completer<ui.Codec>();
        final stream = CancelableImageStreamCompleter(
          codec: codec.future,
          scale: 1,
          cancellation: CancelToken(),
        );
        cache.putIfAbsent(key, () => stream);
        final listener = _record([]);
        stream.addListener(listener);
        if (!pending) {
          codec.complete(_Frames(1, 1));
          await tester.pump();
        }
        switch (operation) {
          case 'clear':
            cache.clear();
          case 'clearLiveImages':
            cache.clearLiveImages();
          case 'evict':
            cache.evict(key, includeLive: false);
        }
        final status = cache.statusForKey(key);
        expect(status.live, operation != 'clearLiveImages');
        expect(status.pending, pending && operation == 'clearLiveImages');
        expect(status.keepAlive, !pending && operation == 'clearLiveImages');
        stream.evictFromCache!();
        expect(cache.statusForKey(key).untracked, isTrue);
        stream.removeListener(listener);
        await tester.pump();
      });
    }
  }

  test('解码字节预算让超大图独占且 FIFO 防止饿死', () async {
    final first = Completer<void>();
    final large = Completer<void>();
    final started = <String>[];
    final a = ImageDecodeGate.run(() async {
      started.add('a');
      await first.future;
    }, estimatedBytes: 24 << 20);
    final b = ImageDecodeGate.run(() async {
      started.add('b');
      await large.future;
    }, estimatedBytes: 40 << 20);
    final c = ImageDecodeGate.run(() async {
      started.add('c');
    }, estimatedBytes: 1 << 20);
    await Future<void>.delayed(Duration.zero);
    expect(started, ['a']);
    first.complete();
    await a;
    await Future<void>.delayed(Duration.zero);
    expect(started, ['a', 'b']);
    large.complete();
    await Future.wait([b, c]);
    expect(started, ['a', 'b', 'c']);
  });
}

ImageStreamListener _record(List<int> widths) =>
    ImageStreamListener((image, _) {
      widths.add(image.image.width);
      image.dispose();
    });

class _Frames implements ui.Codec {
  _Frames(this.width, this.frameCount, {this.repetitions = -1});
  final int width;
  final int repetitions;
  @override
  final int frameCount;
  @override
  int get repetitionCount => repetitions;
  final images = <ui.Image>[];
  int disposals = 0;
  @override
  Future<ui.FrameInfo> getNextFrame() async {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder);
    final picture = recorder.endRecording();
    final image = picture.toImageSync(width + images.length % frameCount, 1);
    picture.dispose();
    images.add(image);
    return _Frame(image);
  }

  @override
  void dispose() => disposals++;
}

class _Frame implements ui.FrameInfo {
  _Frame(this.image);
  @override
  final ui.Image image;
  @override
  Duration get duration => const Duration(milliseconds: 50);
}
