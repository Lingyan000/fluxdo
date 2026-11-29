import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/dio_http_client.dart';
import 'package:fluxdo/services/image_http_cache_policy.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/svg_image_cookies.dart';
import 'package:fluxdo/services/network/cookie/cookie_full_info.dart';

class _SvgServer implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  int status = 200;
  Map<String, List<String>> headers = {};
  Uint8List bytes = Uint8List.fromList(utf8.encode('<svg>旧数据</svg>'));
  Completer<void>? gate;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    await gate?.future;
    return ResponseBody.fromBytes(
      status == 304 ? [] : bytes,
      status,
      headers: headers,
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const bucket = BlobImageCache.contentBucket;
  const url = 'https://cards.test/live';
  late Directory directory;
  late _SvgServer server;
  late DioHttpClient client;

  setUpAll(() => LogWriter.resetForTesting());
  setUp(() async {
    SvgImageCookies.configureForTesting((_) async => []);
    directory = await Directory.systemTemp.createTemp('fluxdo-svg-http-');
    server = _SvgServer();
    final dio = Dio()..httpClientAdapter = server;
    client = DioHttpClient.withClients(dio, dio);
    await BlobImageCache.configureForTesting(root: directory, client: client);
  });
  tearDown(() async {
    if (server.gate case final gate? when !gate.isCompleted) gate.complete();
    await BlobImageCache.configureForTesting();
    await directory.delete(recursive: true);
  });
  tearDownAll(() => LogWriter.resetForTesting());

  Future<Uint8List> fetch({bool revalidate = false}) =>
      BlobImageCache.fetch(bucket, url, revalidate: revalidate);

  test('no-store 的动态 SVG 每次重新获取，不落盘，并清除旧版快照', () async {
    await BlobImageCache.write(
      bucket,
      url,
      Uint8List.fromList(utf8.encode('<svg>历史快照</svg>')),
    );
    server.headers = {
      'cache-control': ['no-store, max-age=0, private'],
    };
    expect(await fetch(), server.bytes);
    expect(await BlobImageCache.read(bucket, url), isNull);
    server.bytes = Uint8List.fromList(utf8.encode('<svg>剩余 2 份</svg>'));
    expect(await fetch(), server.bytes);
    expect(server.requests, hasLength(2));
    expect(await BlobImageCache.contains(bucket, url), isFalse);
    expect(server.requests.last.headers['If-None-Match'], isNull);
  });

  test('有效期内复用，重新加载磁盘策略后仍复用，主动刷新则校验', () async {
    server.headers = {
      'cache-control': ['public, max-age=3600'],
      'etag': ['"v1"'],
    };
    final first = await fetch();
    expect(await fetch(), first);
    await BlobImageCache.configureForTesting(root: directory, client: client);
    expect(await fetch(), first);
    expect(server.requests, hasLength(1));
    server.status = 304;
    expect(await fetch(revalidate: true), first);
    expect(server.requests, hasLength(2));
    expect(server.requests.last.headers['If-None-Match'], '"v1"');
    expect(await fetch(), first);
    expect(server.requests, hasLength(2));
  });

  test('no-cache 使用 ETag 和 Last-Modified，304 保留原字节并续期', () async {
    server.headers = {
      'cache-control': ['no-cache'],
      'etag': ['W/"v1"'],
      'last-modified': ['Sun, 29 Nov 2026 01:00:00 GMT'],
    };
    final first = await fetch();
    server.status = 304;
    server.headers = {
      'cache-control': ['max-age=300'],
    };
    expect(await fetch(), first);
    final request = server.requests.last;
    expect(request.headers['If-None-Match'], 'W/"v1"');
    expect(
      request.headers['If-Modified-Since'],
      'Sun, 29 Nov 2026 01:00:00 GMT',
    );
    expect(await fetch(), first);
    expect(server.requests, hasLength(2));
  });

  test('过期的同一地址返回 200 时更新内容，重启后不会读回旧版本', () async {
    server.headers = {
      'cache-control': ['max-age=0'],
      'etag': ['"v1"'],
    };
    await fetch();
    server.bytes = Uint8List.fromList(utf8.encode('<svg>新状态</svg>'));
    server.headers = {
      'cache-control': ['max-age=300'],
      'etag': ['"v2"'],
    };
    expect(await fetch(), server.bytes);
    expect(server.requests.last.headers['If-None-Match'], '"v1"');
    await BlobImageCache.configureForTesting(root: directory, client: client);
    expect(await fetch(), server.bytes);
    expect(server.requests, hasLength(2));
  });

  test('同时显示同一动态 SVG 共享在途请求', () async {
    server.headers = {
      'cache-control': ['no-store'],
    };
    server.gate = Completer<void>();
    final requests = List.generate(12, (_) => fetch());
    for (var i = 0; i < 100 && server.requests.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(server.requests, hasLength(1));
    server.gate!.complete();
    expect(await Future.wait(requests), everyElement(server.bytes));
  });

  test('字节与缓存元数据版本不匹配时重新请求，不使用旧验证标记', () async {
    server.headers = {
      'cache-control': ['max-age=3600'],
      'etag': ['"v1"'],
    };
    await fetch();
    await BlobImageCache.configureForTesting(root: directory, client: client);
    await BlobImageCache.write(
      bucket,
      url,
      Uint8List.fromList(utf8.encode('<svg>写入中断留下的不同版本</svg>')),
    );
    server.bytes = Uint8List.fromList(utf8.encode('<svg>最新版本</svg>'));
    expect(await fetch(), server.bytes);
    expect(server.requests, hasLength(2));
    expect(server.requests.last.headers['If-None-Match'], isNull);
  });

  test('错误响应不污染已有内容，后续请求能够恢复', () async {
    server.headers = {
      'cache-control': ['max-age=0'],
    };
    final first = await fetch();
    server.status = 503;
    await expectLater(fetch(), throwsA(isA<HttpStatusException>()));
    expect(await BlobImageCache.read(bucket, url), first);
    server.status = 200;
    server.bytes = Uint8List.fromList(utf8.encode('<svg>恢复</svg>'));
    expect(await fetch(), server.bytes);
  });

  test('主动保存 no-store SVG 有独立文件，不会作为下次展示缓存', () async {
    server.headers = {
      'cache-control': ['no-store'],
    };
    final file = await BlobImageCache.getFile(bucket, url);
    expect(await file.readAsBytes(), server.bytes);
    expect(await BlobImageCache.contains(bucket, url), isFalse);
    await fetch();
    expect(server.requests, hasLength(2));
  });

  test('普通位图仍按现有策略复用缓存', () async {
    var cookieReads = 0;
    SvgImageCookies.configureForTesting((_) async {
      cookieReads++;
      return [];
    });
    server.bytes = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47]);
    expect(await fetch(), server.bytes);
    expect(await fetch(), server.bytes);
    expect(server.requests, hasLength(1));
    expect(cookieReads, 0);
  });

  test('无后缀 SVG 只在发现可用会话时补一次请求，已知地址直接带 Cookie', () async {
    SvgImageCookies.configureForTesting(
      (_) async => [
        CookieFullInfo(
          name: 'session',
          value: 'alice',
          domain: 'cards.test',
          path: '/',
          isSecure: true,
          sameSite: 'None',
          isPartitioned: false,
        ),
      ],
    );
    server.headers = {
      'cache-control': ['public, max-age=3600'],
      'etag': ['"alice"'],
    };
    await fetch();
    expect(server.requests, hasLength(2));
    expect(server.requests.first.headers['Cookie'], isNull);
    expect(server.requests.last.headers['Cookie'], 'session=alice');
    expect(await BlobImageCache.read(bucket, url), isNull);
    await fetch();
    expect(server.requests, hasLength(3));
    expect(server.requests.last.headers['Cookie'], 'session=alice');
    expect(server.requests.last.headers['If-None-Match'], isNull);
  });

  test('登录与退出后不复用其他身份的 SVG 和 ETag', () async {
    server.headers = {
      'cache-control': ['max-age=3600'],
      'etag': ['"public"'],
    };
    await fetch();
    SvgImageCookies.configureForTesting(
      (_) async => [
        CookieFullInfo(
          name: 'session',
          value: 'bob',
          domain: 'cards.test',
          path: '/',
          isSecure: true,
          sameSite: 'None',
          isPartitioned: false,
        ),
      ],
    );
    server.bytes = Uint8List.fromList(utf8.encode('<svg>Bob</svg>'));
    expect(await fetch(), server.bytes);
    expect(server.requests.last.headers['If-None-Match'], isNull);
    expect(server.requests.last.headers['Cookie'], 'session=bob');
    SvgImageCookies.configureForTesting((_) async => []);
    server.bytes = Uint8List.fromList(utf8.encode('<svg>公开</svg>'));
    expect(await fetch(), server.bytes);
    expect(server.requests.last.headers['Cookie'], isNull);
    expect(server.requests.last.headers['If-None-Match'], isNull);
    expect(server.requests, hasLength(3));
  });

  test('无缓存体时不接受 304', () async {
    server.status = 304;
    await expectLater(fetch(), throwsA(isA<HttpStatusException>()));
  });

  test('SVG 地址临时返回 HTML 错误页时仍遵循缓存头，不固化错误响应', () async {
    const svgUrl = '$url.svg';
    server.headers = {
      'cache-control': ['no-store'],
    };
    server.bytes = Uint8List.fromList(utf8.encode('<html>临时错误</html>'));
    await BlobImageCache.fetch(bucket, svgUrl);
    expect(await BlobImageCache.contains(bucket, svgUrl), isFalse);
    server.bytes = Uint8List.fromList(utf8.encode('<svg>恢复</svg>'));
    expect(await BlobImageCache.fetch(bucket, svgUrl), server.bytes);
    expect(server.requests, hasLength(2));
  });

  test('缓存有效期扣除 Age 和服务器 Date，支持 Expires 与禁用缓存', () {
    final now = DateTime.utc(2026, 11, 29, 12);
    ImageHttpCachePolicy policy(Map<String, List<String>> headers) =>
        ImageHttpCachePolicy.fromResponse(
          Headers.fromMap(headers),
          receivedAt: now,
        );
    final aged = policy({
      'cache-control': ['private, max-age="60"'],
      'age': ['50'],
    });
    expect(aged.isFresh(now.add(const Duration(seconds: 9))), isTrue);
    expect(aged.isFresh(now.add(const Duration(seconds: 10))), isFalse);
    expect(
      policy({
        'cache-control': ['max-age=60'],
        'date': ['Sun, 29 Nov 2026 11:58:00 GMT'],
      }).isFresh(now),
      isFalse,
    );
    expect(
      policy({
        'date': ['Sun, 29 Nov 2026 12:00:00 GMT'],
        'expires': ['Sun, 29 Nov 2026 12:01:00 GMT'],
      }).isFresh(now),
      isTrue,
    );
    expect(
      policy({
        'cache-control': ['no-cache, max-age=3600'],
      }).isFresh(now),
      isFalse,
    );
    expect(
      policy({
        'cache-control': ['no-store, max-age=3600'],
      }).isFresh(now),
      isFalse,
    );
    expect(policy({}).isFresh(now), isFalse);
  });
}
