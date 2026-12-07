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
