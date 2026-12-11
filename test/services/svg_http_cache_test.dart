import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show md5;
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/blob_image_cache.dart';
import 'package:fluxdo/services/dio_http_client.dart';
import 'package:fluxdo/services/image_http_cache_policy.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/network/interceptors/redirect_interceptor.dart';
import 'package:fluxdo/services/svg_image_cookies.dart';
import 'package:fluxdo/services/network/cookie/cookie_full_info.dart';
import 'package:fluxdo/utils/svg_utils.dart';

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
    SvgImageCookies.debugResetRevocationsForTesting();
    SvgImageCookies.configureForTesting((_) async => []);
    directory = await Directory.systemTemp.createTemp('fluxdo-svg-http-');
    server = _SvgServer();
    final dio = Dio()..httpClientAdapter = server;
    client = DioHttpClient.withClients(dio, dio);
    await BlobImageCache.configureForTesting(root: directory, client: client);
  });
  tearDown(() async {
    if (server.gate case final gate? when !gate.isCompleted) gate.complete();
    SvgImageCookies.debugResetRevocationsForTesting();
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

  test('同 URL 跨 bucket 乱序并发下载各自绑定独立 trace，且多跳 CDN / 302 Set-Cookie 禁落盘', () async {
    final firstInFlight = Completer<void>();
    final contentGate = Completer<void>();
    var callIdx = 0;
    final dio = Dio();
    dio.interceptors.add(RedirectInterceptor(dio));
    dio.httpClientAdapter = _CallbackAdapter((options) async {
      final host = options.uri.host;
      if (host == 'concurrent.test') {
        final idx = ++callIdx;
        if (idx == 1) {
          if (!firstInFlight.isCompleted) firstInFlight.complete();
          await contentGate.future;
          return ResponseBody.fromBytes(
            utf8.encode(
              '<svg xmlns="http://www.w3.org/2000/svg" width="81" height="40"><rect width="81" height="40" fill="red"/></svg>',
            ),
            200,
            headers: {
              'cache-control': ['no-store'],
            },
          );
        }
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="95" height="40"><rect width="95" height="40" fill="blue"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['no-store'],
          },
        );
      }
      if (host == 'hop1.test') {
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['https://hop2.test/mid'],
          },
        );
      }
      if (host == 'hop2.test') {
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['https://hop3.test/final'],
          },
        );
      }
      if (host == 'hop3.test') {
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="88" height="40"><rect width="88" height="40" fill="green"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['public, max-age=3600'],
          },
        );
      }
      if (host == 'setcookie-302.test') {
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['https://setcookie-200.test/img'],
            'set-cookie': ['sid=secret; Path=/; Secure'],
          },
        );
      }
      if (host == 'redirect-anon.test') {
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['https://redirect-target.test/badge.svg'],
          },
        );
      }
      if (host == 'notmod-sc.test') {
        if (options.headers['If-None-Match'] == '"etag-1"') {
          return ResponseBody.fromString(
            '',
            304,
            headers: {
              'cache-control': ['public, max-age=3600'],
              'set-cookie': ['sid=rotated; Path=/; Secure'],
            },
          );
        }
        return ResponseBody.fromBytes(
          utf8.encode(
            '<svg xmlns="http://www.w3.org/2000/svg" width="84" height="40"><rect width="84" height="40" fill="purple"/></svg>',
          ),
          200,
          headers: {
            'cache-control': ['public, max-age=3600'],
            'etag': ['"etag-1"'],
          },
        );
      }
      return ResponseBody.fromBytes(
        utf8.encode(
          '<svg xmlns="http://www.w3.org/2000/svg" width="86" height="40"><rect width="86" height="40" fill="orange"/></svg>',
        ),
        200,
        headers: {
          'cache-control': ['public, max-age=3600'],
        },
      );
    });
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(dio, dio),
    );

    // 1. 同 URL 跨 bucket 乱序并发下载：各自字节上的 Expando trace 严格匹配各自 contentHash。
    const concurrentUrl = 'https://concurrent.test/item.svg';
    final fContent = BlobImageCache.fetch(
      BlobImageCache.contentBucket,
      concurrentUrl,
    );
    await firstInFlight.future;
    final originalBytes = await BlobImageCache.fetch(
      BlobImageCache.originalBucket,
      concurrentUrl,
    );
    contentGate.complete();
    final contentBytes = await fContent;

    final traceOriginal = SvgImageCookies.traceForBytes(originalBytes);
    final traceContent = SvgImageCookies.traceForBytes(contentBytes);
    expect(traceOriginal, isNotNull);
    expect(traceContent, isNotNull);
    expect(traceOriginal!.contentHash, md5.convert(originalBytes).toString());
    expect(traceContent!.contentHash, md5.convert(contentBytes).toString());
    expect(traceOriginal.contentHash, isNot(traceContent.contentHash));

    // 2. 无后缀多跳 CDN（hop1 -> hop2 -> hop3）：写盘前收紧为 no-store 且标记 isIncomplete，绝不落盘。
    const multiHopUrl = 'https://hop1.test/badge';
    final multiBytes = await BlobImageCache.fetch(
      BlobImageCache.contentBucket,
      multiHopUrl,
    );
    final multiTrace = SvgImageCookies.traceForBytes(multiBytes);
    expect(multiTrace, isNotNull);
    expect(multiTrace!.isIncomplete, isTrue);
    expect(
      BlobImageCache.svgPolicy(BlobImageCache.contentBucket, multiHopUrl)?.noStore,
      isTrue,
    );
    expect(
      await BlobImageCache.read(BlobImageCache.contentBucket, multiHopUrl),
      isNull,
    );

    // 3. 无后缀单跳 302 带 Set-Cookie、200 不带 Set-Cookie：累计 hasSetCookie=true，强制 no-store 绝不落盘。
    const setCookieUrl = 'https://setcookie-302.test/badge';
    final scBytes = await BlobImageCache.fetch(
      BlobImageCache.contentBucket,
      setCookieUrl,
    );
    final scTrace = SvgImageCookies.traceForBytes(scBytes);
    expect(scTrace, isNotNull);
    expect(scTrace!.hasSetCookie, isTrue);
    expect(
      BlobImageCache.svgPolicy(BlobImageCache.contentBucket, setCookieUrl)?.noStore,
      isTrue,
    );
    expect(
      await BlobImageCache.read(BlobImageCache.contentBucket, setCookieUrl),
      isNull,
    );

    // 4. 匿名公开 SVG 发生单跳重定向也不落盘，防止磁盘元数据丢失目标站凭据链。
    const redirectAnonUrl = 'https://redirect-anon.test/badge.svg';
    final redirBytes = await BlobImageCache.fetch(
      BlobImageCache.contentBucket,
      redirectAnonUrl,
    );
    final redirTrace = SvgImageCookies.traceForBytes(redirBytes);
    expect(redirTrace, isNotNull);
    expect(redirTrace!.hops.length, 2);
    expect(
      BlobImageCache.svgPolicy(
        BlobImageCache.contentBucket,
        redirectAnonUrl,
      )?.noStore,
      isTrue,
    );
    expect(
      await BlobImageCache.read(
        BlobImageCache.contentBucket,
        redirectAnonUrl,
      ),
      isNull,
    );

    // 5. 磁盘已缓存的公开 SVG 续期遇到 304 + Set-Cookie 时必须收紧为 no-store 并清除磁盘缓存。
    const notModScUrl = 'https://notmod-sc.test/card.svg';
    final initialNotModFile = await BlobImageCache.getFile(
      BlobImageCache.contentBucket,
      notModScUrl,
    );
    final initialNotModBytes = await initialNotModFile.readAsBytes();
    expect(
      await BlobImageCache.contains(BlobImageCache.contentBucket, notModScUrl),
      isTrue,
    );
    final revalidatedBytes = await BlobImageCache.fetch(
      BlobImageCache.contentBucket,
      notModScUrl,
      revalidate: true,
    );
    expect(revalidatedBytes, initialNotModBytes);
    expect(
      BlobImageCache.svgPolicy(BlobImageCache.contentBucket, notModScUrl)?.noStore,
      isTrue,
    );
    expect(
      await BlobImageCache.read(BlobImageCache.contentBucket, notModScUrl),
      isNull,
    );
    expect(
      await BlobImageCache.contains(BlobImageCache.contentBucket, notModScUrl),
      isFalse,
    );
  });

  test('升级前缺少 verifiedSingleHopAnonymous 的旧磁盘条目（含无后缀 DTD 处理指令）无条件重拉且落盘新标记', () async {
    // 1. 标准 .svg 旧条目升级
    const legacyUrl = 'https://legacy-disk.test/badge.svg';
    final legacyBytes = Uint8List.fromList(
      utf8.encode('<svg xmlns="http://www.w3.org/2000/svg" width="70" height="30"/>'),
    );
    await BlobImageCache.write(bucket, legacyUrl, legacyBytes);
    final hash = md5.convert(legacyBytes).toString();
    final cacheDir = Directory('${directory.path}/$bucket');
    final fileName = '${md5.convert(utf8.encode(legacyUrl))}.svg';
    final legacyMeta = File('${cacheDir.path}/$fileName.http.json');
    await legacyMeta.writeAsString(
      jsonEncode({
        'freshUntil': DateTime.now()
            .add(const Duration(hours: 1))
            .millisecondsSinceEpoch,
        'cacheControl': 'public, max-age=3600',
        'etag': '"legacy-etag"',
        'contentHash': hash,
        'cookieKey': SvgImageCookieSnapshot.anonymousCacheKey,
      }),
      flush: true,
    );

    final freshBytes = Uint8List.fromList(
      utf8.encode('<svg xmlns="http://www.w3.org/2000/svg" width="90" height="30"/>'),
    );
    server.bytes = freshBytes;
    server.headers = {
      'cache-control': ['public, max-age=3600'],
      'etag': ['"new-etag"'],
    };

    final fetchedFile = await BlobImageCache.getFile(bucket, legacyUrl);
    expect(await fetchedFile.readAsBytes(), freshBytes);
    expect(server.requests, hasLength(1));
    expect(server.requests.single.headers['If-None-Match'], isNull);
    final newPolicy = BlobImageCache.svgPolicy(bucket, legacyUrl);
    expect(newPolicy, isNotNull);
    expect(newPolicy!.verifiedSingleHopAnonymous, isTrue);
    final persistedJson =
        jsonDecode(await File('${fetchedFile.path}.http.json').readAsString())
            as Map<String, dynamic>;
    expect(persistedJson['verifiedSingleHopAnonymous'], isTrue);

    // 2. 无后缀且带 DOCTYPE 内部子集处理指令的旧磁盘条目：
    // 必须被 SvgUtils 准确识别进入 _readSvgPolicy（不可当作位图直接返回），
    // 触发旧策略失效重拉，并在落盘的 .http.json 中持久化 verifiedSingleHopAnonymous=true。
    const legacyExtlessUrl = 'https://legacy-disk.test/badge';
    final legacyPiBytes = Uint8List.fromList(
      utf8.encode(
        '<!DOCTYPE svg [<?pi ]> "quote" ?>]>'
        '<svg xmlns="http://www.w3.org/2000/svg" width="70" height="30"/>',
      ),
    );
    await BlobImageCache.write(bucket, legacyExtlessUrl, legacyPiBytes);
    final extlessFileName = '${md5.convert(utf8.encode(legacyExtlessUrl))}.jpg';
    final legacyExtlessMeta = File('${cacheDir.path}/$extlessFileName.http.json');
    await legacyExtlessMeta.writeAsString(
      jsonEncode({
        'freshUntil': DateTime.now()
            .add(const Duration(hours: 1))
            .millisecondsSinceEpoch,
        'cacheControl': 'public, max-age=3600',
        'etag': '"legacy-pi-etag"',
        'contentHash': md5.convert(legacyPiBytes).toString(),
        'cookieKey': SvgImageCookieSnapshot.anonymousCacheKey,
      }),
      flush: true,
    );

    final freshPiBytes = Uint8List.fromList(
      utf8.encode(
        '<!DOCTYPE svg [<?pi ]> "fresh" ?>]>'
        '<svg xmlns="http://www.w3.org/2000/svg" width="95" height="30"/>',
      ),
    );
    server.bytes = freshPiBytes;
    server.headers = {
      'content-type': ['application/octet-stream'],
      'cache-control': ['public, max-age=3600'],
      'etag': ['"new-pi-etag"'],
    };

    final fetchedExtlessFile = await BlobImageCache.getFile(
      bucket,
      legacyExtlessUrl,
    );
    expect(await fetchedExtlessFile.readAsBytes(), freshPiBytes);
    expect(server.requests, hasLength(2));
    expect(server.requests.last.headers['If-None-Match'], isNull);
    final persistedExtlessJson =
        jsonDecode(
              await File('${fetchedExtlessFile.path}.http.json').readAsString(),
            )
            as Map<String, dynamic>;
    expect(persistedExtlessJson['verifiedSingleHopAnonymous'], isTrue);
  });

  test('无后缀 SVG（含通用 MIME + DTD 处理指令）或 image/svg+xml 异常正文（含 rawTrace 分支）均不绕过写盘门禁', () async {
    final dio = Dio();
    dio.interceptors.add(SvgImageCookieInterceptor());
    dio.interceptors.add(RedirectInterceptor(dio));
    dio.httpClientAdapter = _CallbackAdapter((options) async {
      if (options.uri.host == 'prolog-svg.test') {
        return ResponseBody.fromBytes(
          utf8.encode(
            '<!-- generated by badge -->\n'
            '<!DOCTYPE svg PUBLIC "-//W3C//DTD SVG 1.1//EN" '
            '"http://www.w3.org/Graphics/SVG/1.1/DTD/svg11.dtd" '
            '[<!ENTITY x "1"><?pi ]> "quote" ?>]>\n'
            '<svg xmlns="http://www.w3.org/2000/svg" width="80" height="20"/>',
          ),
          200,
          headers: {
            'content-type': ['application/octet-stream'],
            'cache-control': ['no-store'],
          },
        );
      }
      return ResponseBody.fromBytes(
        utf8.encode('<html>502 Bad Gateway</html>'),
        200,
        headers: {
          'content-type': ['image/svg+xml'],
          'cache-control': ['public, max-age=3600'],
        },
      );
    });
    await BlobImageCache.configureForTesting(
      root: directory,
      client: DioHttpClient.withClients(dio, dio),
    );

    // 1. 无后缀 + 通用 MIME + DOCTYPE 内部子集处理指令的 no-store SVG：首次下载必须识别并禁止落盘。
    const prologUrl = 'https://prolog-svg.test/card';
    final prologBytes = await BlobImageCache.fetch(bucket, prologUrl);
    expect(SvgUtils.isSvgContentBytes(prologBytes), isTrue);
    final prologTrace = SvgImageCookies.traceForBytes(prologBytes);
    expect(prologTrace, isNotNull);
    expect(prologTrace!.isIncomplete, isFalse);
    expect(BlobImageCache.svgPolicy(bucket, prologUrl)?.noStore, isTrue);
    expect(await BlobImageCache.read(bucket, prologUrl), isNull);

    // 2. 无后缀 + image/svg+xml + HTML 错页（无 rawTrace 分支）：禁落盘且显示层不误判为 SVG。
    const mimeErrUrl = 'https://mime-err.test/card';
    final errBytes = await BlobImageCache.fetch(bucket, mimeErrUrl);
    expect(SvgUtils.isSvgBytes(errBytes), isTrue);
    expect(SvgUtils.isSvgContentBytes(errBytes), isFalse);
    final errTrace = SvgImageCookies.traceForBytes(errBytes);
    expect(errTrace, isNotNull);
    expect(errTrace!.isIncomplete, isTrue);
    expect(BlobImageCache.svgPolicy(bucket, mimeErrUrl)?.noStore, isTrue);
    expect(await BlobImageCache.read(bucket, mimeErrUrl), isNull);

    // 3. 带 .svg 后缀（走 SvgImageCookieInterceptor 生成 rawTrace）+ image/svg+xml + HTML 错页：
    // 同样标记 isIncomplete=true、强制 no-store 禁落盘，且不污染显示层正文嗅探。
    const rawTraceMimeErrUrl = 'https://mime-err.test/card.svg';
    final rawErrBytes = await BlobImageCache.fetch(bucket, rawTraceMimeErrUrl);
    expect(SvgUtils.isSvgBytes(rawErrBytes), isTrue);
    expect(SvgUtils.isSvgContentBytes(rawErrBytes), isFalse);
    final rawErrTrace = SvgImageCookies.traceForBytes(rawErrBytes);
    expect(rawErrTrace, isNotNull);
    expect(rawErrTrace!.isIncomplete, isTrue);
    expect(
      BlobImageCache.svgPolicy(bucket, rawTraceMimeErrUrl)?.noStore,
      isTrue,
    );
    expect(await BlobImageCache.read(bucket, rawTraceMimeErrUrl), isNull);
  });
}

class _CallbackAdapter implements HttpClientAdapter {
  _CallbackAdapter(this._handler);

  final Future<ResponseBody> Function(RequestOptions options) _handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => _handler(options);

  @override
  void close({bool force = false}) {}
}
