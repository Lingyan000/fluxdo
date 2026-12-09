import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/media/media_range_proxy.dart';

Uint8List _patternBytes(int length) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = (i * 31 + 17) & 0xFF;
  }
  return out;
}

Future<({int status, HttpHeaders headers, Uint8List body})> _httpGet(
  Uri uri, {
  String? range,
  String method = 'GET',
}) async {
  final client = HttpClient();
  try {
    final req = await client.openUrl(method, uri);
    if (range != null) {
      req.headers.set(HttpHeaders.rangeHeader, range);
    }
    final resp = await req.close();
    final builder = BytesBuilder(copy: false);
    await for (final chunk in resp) {
      builder.add(chunk);
    }
    return (
      status: resp.statusCode,
      headers: resp.headers,
      body: builder.takeBytes(),
    );
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('MediaByteRange.parse', () {
    test('parses standard, open-ended, suffix and null ranges', () {
      final full = MediaByteRange.parse(null, 100)!;
      expect(full.start, 0);
      expect(full.end, 99);

      final probe = MediaByteRange.parse('bytes=0-1', 100)!;
      expect(probe.start, 0);
      expect(probe.end, 1);
      expect(probe.length, 2);

      final clamped = MediaByteRange.parse('bytes=50-999', 100)!;
      expect(clamped.start, 50);
      expect(clamped.end, 99);

      final openEnd = MediaByteRange.parse('bytes=10-', 100)!;
      expect(openEnd.start, 10);
      expect(openEnd.end, 99);

      final suffix = MediaByteRange.parse('bytes=-10', 100)!;
      expect(suffix.start, 90);
      expect(suffix.end, 99);

      final hugeSuffix = MediaByteRange.parse('bytes=-999', 100)!;
      expect(hugeSuffix.start, 0);
      expect(hugeSuffix.end, 99);
    });

    test('rejects invalid or unsatisfiable ranges', () {
      expect(MediaByteRange.parse('bytes=100-120', 100), isNull);
      expect(MediaByteRange.parse('bytes=20-10', 100), isNull);
      expect(MediaByteRange.parse('bytes=-', 100), isNull);
      expect(MediaByteRange.parse('bytes=-0', 100), isNull);
      expect(MediaByteRange.parse('items=0-1', 100), isNull);
      expect(MediaByteRange.parse('bytes=0-1', 0), isNull);
    });
  });

  group('MediaRangeProxySession', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('media_range_proxy_test_');
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('serves immediate 206 bytes=0-1 and waits progressively for later ranges', () async {
      const total = 16384;
      final payload = _patternBytes(total);
      final controller = StreamController<Uint8List>();
      File? persistedFile;

      final session = await MediaRangeProxySession.start(
        initialUpstream: MediaUpstreamStream(
          stream: controller.stream,
          cancel: () => unawaited(controller.close()),
        ),
        initialBytes: Uint8List.sublistView(payload, 0, 512),
        totalBytes: total,
        mimeType: 'video/mp4',
        extension: 'mp4',
        tempFile: File('${tempDir.path}/a.part'),
        persistTarget: File('${tempDir.path}/a.mp4'),
        onPersisted: (file) => persistedFile = file,
      );

      addTearDown(session.close);

      // AVFoundation 首包 Range: bytes=0-1 探测必须立刻返回 206 + 精确 2 字节。
      final probe = await _httpGet(session.uri, range: 'bytes=0-1');
      expect(probe.status, HttpStatus.partialContent);
      expect(probe.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
      expect(probe.headers.value(HttpHeaders.contentRangeHeader), 'bytes 0-1/$total');
      expect(probe.headers.contentLength, 2);
      expect(probe.headers.value(HttpHeaders.contentTypeHeader), 'video/mp4');
      expect(probe.body, payload.sublist(0, 2));

      // HEAD 仅返回响应头。
      final head = await _httpGet(session.uri, method: 'HEAD');
      expect(head.status, HttpStatus.ok);
      expect(head.headers.contentLength, total);
      expect(head.headers.value(HttpHeaders.acceptRangesHeader), 'bytes');
      expect(head.body, isEmpty);

      // 安全路径与协议守卫。
      final wrongPath = await _httpGet(session.uri.replace(path: '/wrong/media.mp4'));
      expect(wrongPath.status, HttpStatus.notFound);
      final badRange = await _httpGet(session.uri, range: 'bytes=99999-100000');
      expect(badRange.status, HttpStatus.requestedRangeNotSatisfiable);
      expect(badRange.headers.value(HttpHeaders.contentRangeHeader), 'bytes */$total');
      final badMethod = await _httpGet(session.uri, method: 'POST');
      expect(badMethod.status, HttpStatus.methodNotAllowed);

      // 请求尚未到达的后半段，随后上游分块到达并完成持久化。
      final tailFuture = _httpGet(session.uri, range: 'bytes=8192-16383');
      controller.add(Uint8List.sublistView(payload, 512, 8192));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      controller.add(Uint8List.sublistView(payload, 8192, total));
      await controller.close();

      final tail = await tailFuture;
      expect(tail.status, HttpStatus.partialContent);
      expect(tail.headers.value(HttpHeaders.contentRangeHeader), 'bytes 8192-16383/$total');
      expect(tail.body, payload.sublist(8192, total));

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(session.isCompleted, isTrue);
      expect(persistedFile, isNotNull);
      expect(await persistedFile!.exists(), isTrue);
      expect(await persistedFile!.readAsBytes(), payload);
    });

    test('applies sliding read-ahead backpressure and resumes on playback progress', () async {
      const total = 64 * 1024;
      const chunkSize = 2048;
      final payload = _patternBytes(total);
      var produced = 512;
      var paused = false;
      late final StreamController<Uint8List> controller;

      void pump() {
        while (!paused && !controller.isClosed && produced < total) {
          final next = (produced + chunkSize).clamp(0, total);
          controller.add(Uint8List.sublistView(payload, produced, next));
          produced = next;
          // 每次只推一块，让微任务处理背压 pause。
          break;
        }
        if (produced >= total && !controller.isClosed) {
          unawaited(controller.close());
        }
      }

      controller = StreamController<Uint8List>(
        onListen: () => Timer.periodic(const Duration(milliseconds: 2), (t) {
          if (controller.isClosed) {
            t.cancel();
            return;
          }
          if (!paused) pump();
        }),
        onPause: () => paused = true,
        onResume: () {
          paused = false;
          pump();
        },
      );

      final session = await MediaRangeProxySession.start(
        initialUpstream: MediaUpstreamStream(
          stream: controller.stream,
          cancel: () => unawaited(controller.close()),
        ),
        initialBytes: Uint8List.sublistView(payload, 0, 512),
        totalBytes: total,
        mimeType: 'video/mp4',
        extension: 'mp4',
        tempFile: File('${tempDir.path}/bp.part'),
        persistTarget: null, // 模拟超出持久化上限的大文件，仅会话级临时缓冲。
        initialBufferBytes: 4096,
        readAheadBytes: 4096,
      );

      // 仅做首包探测后等待片刻：应在 ~4-8 KiB 附近触发背压暂停，绝不拉完 64 KiB。
      final probe = await _httpGet(session.uri, range: 'bytes=0-1');
      expect(probe.status, HttpStatus.partialContent);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(session.isPausedByBackpressure, isTrue);
      expect(session.downloadedBytes, lessThan(16 * 1024));

      // 播放器继续读取直到末尾，背压解除并完整拿到所有数据。
      final full = await _httpGet(session.uri, range: 'bytes=0-${total - 1}');
      expect(full.status, HttpStatus.partialContent);
      expect(full.body, payload);
      expect(session.isCompleted, isTrue);

      // 无 persistTarget 时，关闭会话应删除临时 .part 文件。
      await session.close();
      expect(await File('${tempDir.path}/bp.part').exists(), isFalse);
    });

    test('reconnects and skips already buffered prefix when upstream drops mid-stream', () async {
      const total = 24 * 1024;
      final payload = _patternBytes(total);
      final firstController = StreamController<Uint8List>();
      var reconnectCalls = 0;

      final session = await MediaRangeProxySession.start(
        initialUpstream: MediaUpstreamStream(
          stream: firstController.stream,
          cancel: () => unawaited(firstController.close()),
        ),
        initialBytes: Uint8List.sublistView(payload, 0, 512),
        totalBytes: total,
        mimeType: 'video/mp4',
        extension: 'mp4',
        tempFile: File('${tempDir.path}/rc.part'),
        persistTarget: File('${tempDir.path}/rc.mp4'),
        reconnect: () async {
          reconnectCalls++;
          // 重连后从头（字节 0）吐出完整 200 OK 流，代理必须精准跳过已落盘前缀。
          final c = StreamController<Uint8List>();
          Future<void>.microtask(() async {
            for (var i = 0; i < total; i += 4096) {
              c.add(Uint8List.sublistView(payload, i, (i + 4096).clamp(0, total)));
              await Future<void>.delayed(const Duration(milliseconds: 2));
            }
            await c.close();
          });
          return MediaUpstreamStream(
            stream: c.stream,
            cancel: () => unawaited(c.close()),
          );
        },
      );
      addTearDown(session.close);

      // 第一条流只写到 8 KiB 就意外断开。
      firstController.add(Uint8List.sublistView(payload, 512, 8192));
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await firstController.close();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(session.downloadedBytes, 8192);
      expect(session.isCompleted, isFalse);

      // 播放器继续请求后半段：自动重连并无缝续接。
      final res = await _httpGet(session.uri, range: 'bytes=12288-${total - 1}');
      expect(res.status, HttpStatus.partialContent);
      expect(res.body, payload.sublist(12288, total));
      expect(reconnectCalls, 1);
      expect(session.reconnectCount, 1);

      // 整文件校验：无重复字节、无错位。
      final verifyAll = await _httpGet(session.uri);
      expect(verifyAll.status, HttpStatus.ok);
      expect(verifyAll.body, payload);
    });
  });
}
