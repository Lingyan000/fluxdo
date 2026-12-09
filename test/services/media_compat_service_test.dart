import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/media_compat_service.dart';

Uint8List _bytes(List<int> head) => Uint8List.fromList([
      ...head,
      ...List.filled(64, 0),
    ]);

/// mp4 (ftyp isom) 头,linux.do 实测「.xz 装 mp4」帖子的真实头部形态
final _ftypIsom = _bytes([
  0x00, 0x00, 0x00, 0x20, 0x66, 0x74, 0x79, 0x70, // ....ftyp
  0x69, 0x73, 0x6F, 0x6D, // isom
]);

final _ftypQt = _bytes([
  0x00, 0x00, 0x00, 0x14, 0x66, 0x74, 0x79, 0x70, // ....ftyp
  0x71, 0x74, 0x20, 0x20, // 'qt  '
]);

final _id3Mp3 = _bytes([0x49, 0x44, 0x33, 0x04, 0x00]); // ID3v2

final _xzMagic = _bytes([0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00]); // 真 xz

void main() {
  setUp(() => MediaCompatService.debugAvPlatformOverride = true);
  tearDown(() => MediaCompatService.debugAvPlatformOverride = null);

  group('needsProbe', () {
    final svc = MediaCompatService.instance;

    test('known media extensions skip probing', () {
      expect(svc.needsProbe('https://cdn.example.com/a.mp4'), isFalse);
      expect(svc.needsProbe('https://cdn.example.com/a.mov'), isFalse);
      expect(svc.needsProbe('https://cdn.example.com/a.mp3'), isFalse);
      expect(svc.needsProbe('https://cdn.example.com/a.webm'), isFalse);
    });

    test('unknown/non-media extensions need probing', () {
      expect(svc.needsProbe('https://cdn.example.com/a.xz'), isTrue);
      expect(svc.needsProbe('https://cdn.example.com/a.bin'), isTrue);
      expect(svc.needsProbe('https://cdn.example.com/noext'), isTrue);
    });

    test('non-http and non-AV-platform skip probing', () {
      expect(svc.needsProbe('file:///tmp/a.xz'), isFalse);
      MediaCompatService.debugAvPlatformOverride = false;
      expect(svc.needsProbe('https://cdn.example.com/a.xz'), isFalse);
    });
  });

  group('sniffMime', () {
    test('detects mp4 renamed to .xz (real-world header)', () {
      expect(
        MediaCompatService.sniffMime('https://c.example.com/a.xz', _ftypIsom),
        'video/mp4',
      );
    });

    test('detects quicktime brand via ftyp fallback', () {
      expect(
        MediaCompatService.sniffMime('https://c.example.com/a.xz', _ftypQt),
        'video/quicktime',
      );
    });

    test('detects M4A brand via ftyp fallback (real-world header)', () {
      // linux.do 「.xz 装 m4a」帖子的真实头部形态(ftyp M4A )
      final header = _bytes([
        0x00, 0x00, 0x00, 0x1C, 0x66, 0x74, 0x79, 0x70, // ....ftyp
        0x4D, 0x34, 0x41, 0x20, // 'M4A '
      ]);
      expect(
        MediaCompatService.sniffMime('https://c.example.com/a.xz', header),
        'audio/mp4',
      );
    });

    test('detects mp3 (ID3) renamed to .xz', () {
      expect(
        MediaCompatService.sniffMime('https://c.example.com/a.xz', _id3Mp3),
        'audio/mpeg',
      );
    });

    test('real xz archive is not media', () {
      expect(
        MediaCompatService.sniffMime('https://c.example.com/a.xz', _xzMagic),
        isNot(startsWith('video/')),
      );
    });
  });

  group('extensionForMimeType', () {
    test('maps to player-friendly extensions', () {
      expect(MediaCompatService.extensionForMimeType('video/mp4'), 'mp4');
      expect(
          MediaCompatService.extensionForMimeType('video/quicktime'), 'mov');
      expect(MediaCompatService.extensionForMimeType('audio/mpeg'), 'mp3');
      expect(MediaCompatService.extensionForMimeType('audio/mp4'), 'm4a');
      expect(MediaCompatService.extensionForMimeType('audio/x-m4a'), 'm4a');
      expect(MediaCompatService.extensionForMimeType('audio/wav'), 'wav');
      expect(MediaCompatService.extensionForMimeType('audio/flac'), 'flac');
      expect(MediaCompatService.extensionForMimeType('x/unknown'), 'bin');
    });
  });

  group('canFallbackNoRange & detectNoRangeMediaMime', () {
    test('checks platform, scheme and loopback guard', () {
      final svc = MediaCompatService.instance;
      svc.resetForTesting();

      expect(svc.canFallbackNoRange('https://cdn.example.com/a.mp4'), isTrue);
      expect(svc.canFallbackNoRange('http://cdn.example.com/a.mp3'), isTrue);
      expect(svc.canFallbackNoRange('file:///tmp/a.mp4'), isFalse);
      expect(svc.canFallbackNoRange('http://127.0.0.1:8080/a.mp4'), isFalse);
      expect(svc.canFallbackNoRange('http://localhost:8080/a.mp4'), isFalse);

      MediaCompatService.debugAvPlatformOverride = false;
      expect(svc.canFallbackNoRange('https://cdn.example.com/a.mp4'), isFalse);
    });

    test('rejects HTML error pages disguised under .mp4 URL and unsupported containers', () {
      final html = Uint8List.fromList('<!doctype html><html>error</html>'.codeUnits);
      expect(
        MediaCompatService.detectNoRangeMediaMime(html, 'text/html'),
        isNull,
      );
      expect(
        MediaCompatService.detectNoRangeMediaMime(html, 'video/mp4'),
        isNull,
      );

      final webm = _bytes([0x1A, 0x45, 0xDF, 0xA3]);
      expect(
        MediaCompatService.detectNoRangeMediaMime(webm, 'video/webm'),
        isNull,
      );
      expect(
        MediaCompatService.detectNoRangeMediaMime(_ftypIsom, 'video/mp4'),
        'video/mp4',
      );
      expect(
        MediaCompatService.detectNoRangeMediaMime(_id3Mp3, 'audio/mpeg'),
        'audio/mpeg',
      );
    });
  });

  group('resolveNoRangeFallback', () {
    late HttpServer upstream;
    late Directory cacheDir;
    late Dio mockDio;
    var upstreamHits = 0;

    Uint8List buildMp4Payload(int totalBytes) {
      final out = Uint8List(totalBytes);
      out.setRange(0, _ftypIsom.length, _ftypIsom);
      for (var i = _ftypIsom.length; i < totalBytes; i++) {
        out[i] = (i * 13 + 7) & 0xFF;
      }
      return out;
    }

    Future<({int status, HttpHeaders headers, Uint8List body})> fetchLocal(
      Uri uri, {
      String? range,
    }) async {
      final client = HttpClient();
      try {
        final req = await client.getUrl(uri);
        if (range != null) req.headers.set(HttpHeaders.rangeHeader, range);
        final resp = await req.close();
        final buf = BytesBuilder(copy: false);
        await for (final chunk in resp) {
          buf.add(chunk);
        }
        return (status: resp.statusCode, headers: resp.headers, body: buf.takeBytes());
      } finally {
        client.close(force: true);
      }
    }

    setUp(() async {
      upstreamHits = 0;
      cacheDir = await Directory.systemTemp.createTemp('media_compat_no_range_');
      upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      mockDio = Dio(
        BaseOptions(
          validateStatus: (s) => s != null && s >= 200 && s < 400,
        ),
      );
      mockDio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            // 测试把外网域名透明路由到本机 mock 源站，保留 127.0.0.1 循环防线。
            final u = options.uri;
            if (u.host == 'mock.example.test') {
              options.path = u
                  .replace(scheme: 'http', host: '127.0.0.1', port: upstream.port)
                  .toString();
            }
            handler.next(options);
          },
        ),
      );

      MediaCompatService.instance.resetForTesting();
      MediaCompatService.debugAvPlatformOverride = true;
      MediaCompatService.debugStreamDioOverride = mockDio;
      MediaCompatService.debugCacheDirOverride = () async => cacheDir;
    });

    tearDown(() async {
      MediaCompatService.debugStreamDioOverride = null;
      MediaCompatService.debugCacheDirOverride = null;
      MediaCompatService.debugInitialBufferBytesOverride = null;
      MediaCompatService.debugReadAheadBytesOverride = null;
      MediaCompatService.debugMaxPersistBytesOverride = null;
      MediaCompatService.debugMaxSessionBytesOverride = null;
      MediaCompatService.instance.resetForTesting();
      mockDio.close(force: true);
      await upstream.close(force: true);
      if (await cacheDir.exists()) {
        await cacheDir.delete(recursive: true);
      }
    });

    test('proxies 200 OK no-range mp4 as 206 and persists for subsequent file:// hits', () async {
      final payload = buildMp4Payload(12 * 1024);
      upstream.listen((req) async {
        upstreamHits++;
        // 模拟服务端无视 Range，始终返回 200 OK + Content-Length。
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        req.response.headers.set(HttpHeaders.etagHeader, '"abc123"');
        req.response.contentLength = payload.length;
        for (var i = 0; i < payload.length; i += 2048) {
          req.response.add(payload.sublist(i, (i + 2048).clamp(0, payload.length)));
          await req.response.flush();
          await Future<void>.delayed(const Duration(milliseconds: 2));
        }
        await req.response.close();
      });

      const url = 'https://mock.example.test/media/afterglow.mp4';
      final fallback = await MediaCompatService.instance.resolveNoRangeFallback(url);
      expect(fallback, isNotNull);
      expect(fallback!.isFile, isFalse);
      expect(fallback.uri.host, '127.0.0.1');

      // AVFoundation 首包 0-1 探测拿到规范 206。
      final probe = await fetchLocal(fallback.uri, range: 'bytes=0-1');
      expect(probe.status, HttpStatus.partialContent);
      expect(
        probe.headers.value(HttpHeaders.contentRangeHeader),
        'bytes 0-1/${payload.length}',
      );
      expect(probe.body, payload.sublist(0, 2));

      // 读完整内容，触发落盘持久化。
      final full = await fetchLocal(fallback.uri, range: 'bytes=0-${payload.length - 1}');
      expect(full.status, HttpStatus.partialContent);
      expect(full.body, payload);
      await fallback.dispose();

      // 二次调用直接命中已落盘的 file://，不再回源。
      final hitsBeforeReuse = upstreamHits;
      final cachedUri = MediaCompatService.instance.cachedFallbackFileUri(url);
      expect(cachedUri, isNotNull);
      expect(cachedUri!.isScheme('file'), isTrue);

      final second = await MediaCompatService.instance.resolveNoRangeFallback(url);
      expect(second, isNotNull);
      expect(second!.isFile, isTrue);
      expect(upstreamHits, hitsBeforeReuse);
      expect(await File.fromUri(second.uri).readAsBytes(), payload);
      await second.dispose();
    });

    test('returns null and caches negative result when server already returns 206', () async {
      final payload = buildMp4Payload(4096);
      upstream.listen((req) async {
        upstreamHits++;
        req.response.statusCode = HttpStatus.partialContent;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        req.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 0-1/${payload.length}',
        );
        req.response.contentLength = 2;
        req.response.add(payload.sublist(0, 2));
        await req.response.close();
      });

      const url = 'https://mock.example.test/media/supports_range.mp4';
      expect(await MediaCompatService.instance.resolveNoRangeFallback(url), isNull);
      expect(upstreamHits, 1);
      // 命中负缓存后不再重复发探测请求。
      expect(MediaCompatService.instance.canFallbackNoRange(url), isFalse);
      expect(await MediaCompatService.instance.resolveNoRangeFallback(url), isNull);
      expect(upstreamHits, 1);
    });

    test('falls back to file:// for chunked 200 OK without Content-Length', () async {
      final payload = buildMp4Payload(8192);
      upstream.listen((req) async {
        upstreamHits++;
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        // 不设 contentLength → HTTP chunked 响应。
        for (var i = 0; i < payload.length; i += 2048) {
          req.response.add(payload.sublist(i, (i + 2048).clamp(0, payload.length)));
          await req.response.flush();
        }
        await req.response.close();
      });

      const url = 'https://mock.example.test/media/chunked.mp4';
      final fallback = await MediaCompatService.instance.resolveNoRangeFallback(url);
      expect(fallback, isNotNull);
      expect(fallback!.isFile, isTrue);
      expect(await File.fromUri(fallback.uri).readAsBytes(), payload);
      await fallback.dispose();
    });

    test('streams session-only files above persist cap and rejects above session cap', () async {
      MediaCompatService.debugMaxPersistBytesOverride = 8 * 1024;
      MediaCompatService.debugMaxSessionBytesOverride = 32 * 1024;
      MediaCompatService.debugInitialBufferBytesOverride = 4 * 1024;
      MediaCompatService.debugReadAheadBytesOverride = 4 * 1024;

      final medium = buildMp4Payload(24 * 1024);
      final tooLarge = buildMp4Payload(40 * 1024);

      upstream.listen((req) async {
        upstreamHits++;
        final data = req.uri.path.contains('huge') ? tooLarge : medium;
        req.response.bufferOutput = false;
        req.response.statusCode = HttpStatus.ok;
        req.response.headers.set(HttpHeaders.contentTypeHeader, 'video/mp4');
        req.response.contentLength = data.length;
        // 分块慢吐，保证进入回环流式代理路径且不与首包探测互等。
        req.response.add(data.sublist(0, 1024));
        await req.response.flush();
        if (!req.uri.path.contains('huge')) {
          for (var i = 1024; i < data.length; i += 2048) {
            await Future<void>.delayed(const Duration(milliseconds: 10));
            try {
              req.response.add(
                data.sublist(i, (i + 2048).clamp(0, data.length)),
              );
              await req.response.flush();
            } catch (_) {
              break;
            }
          }
        }
        try {
          await req.response.close();
        } catch (_) {}
      });

      // 24 KiB 介于持久化上限(8 KiB)和会话上限(32 KiB)之间：可流式播，但不持久化。
      const mediumUrl = 'https://mock.example.test/media/medium.mp4';
      final mediumFallback =
          await MediaCompatService.instance.resolveNoRangeFallback(mediumUrl);
      expect(mediumFallback, isNotNull);
      expect(mediumFallback!.isFile, isFalse);

      final body = await fetchLocal(
        mediumFallback.uri,
        range: 'bytes=0-${medium.length - 1}',
      );
      expect(body.body, medium);
      await mediumFallback.dispose();

      // 关闭会话后不保留磁盘缓存文件。
      expect(MediaCompatService.instance.cachedFallbackFileUri(mediumUrl), isNull);
      expect(await cacheDir.list().toList(), isEmpty);

      // 40 KiB 超过会话上限(32 KiB)：直接拒绝。
      const hugeUrl = 'https://mock.example.test/media/huge.mp4';
      expect(
        await MediaCompatService.instance.resolveNoRangeFallback(hugeUrl),
        isNull,
      );
      expect(MediaCompatService.instance.canFallbackNoRange(hugeUrl), isFalse);
    });
  });
}
