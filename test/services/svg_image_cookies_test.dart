import 'dart:async';
import 'dart:typed_data';

import 'package:cookie_jar/cookie_jar.dart';
import 'package:dio/dio.dart';
import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/services/dio_http_client.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/network/cookie/app_cookie_manager.dart';
import 'package:fluxdo/services/network/cookie/cookie_full_info.dart';
import 'package:fluxdo/services/network/interceptors/redirect_interceptor.dart';
import 'package:fluxdo/services/svg_image_cookies.dart';

CookieFullInfo cookie(
  String name, {
  String? domain = 'cards.test',
  String? path = '/',
  String? sameSite = 'None',
  String value = 'value',
  bool? secure = true,
  int? expires,
  bool? partitioned = false,
}) => CookieFullInfo(
  name: name,
  value: value,
  domain: domain,
  path: path,
  sameSite: sameSite,
  isSecure: secure,
  expiresMillis: expires,
  isPartitioned: partitioned,
);

class _RedirectingImages implements HttpClientAdapter {
  _RedirectingImages({
    this.locations = const ['https://elsewhere.test/next.svg'],
  });
  final List<String> locations;
  final requests = <RequestOptions>[];
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromBytes(
      [60, 115, 118, 103, 47, 62],
      requests.length <= locations.length ? 302 : 200,
      headers: {
        if (requests.length <= locations.length)
          'location': [locations[requests.length - 1]],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => LogWriter.resetForTesting());
  tearDownAll(() => LogWriter.resetForTesting());
  tearDown(() => SvgImageCookies.configureForTesting(null));

  Dio buildDio(_RedirectingImages adapter) {
    final dio = Dio(BaseOptions(validateStatus: (_) => true))
      ..httpClientAdapter = adapter;
    dio.interceptors.addAll([
      SvgImageCookieInterceptor(),
      RedirectInterceptor(dio),
    ]);
    addTearDown(() => dio.close(force: true));
    return dio;
  }

  Future<Response<ResponseBody>> request(
    Dio dio,
    Uri uri, {
    SvgImageCookieSnapshot? snapshot,
  }) => dio.get<ResponseBody>(
    uri.toString(),
    options: Options(
      responseType: ResponseType.stream,
      headers: {'cOoKiE': 'stale=other-host', 'Cookie2': 'stale=legacy'},
      extra: {
        SvgImageCookies.requestExtraKey: true,
        SvgImageCookies.snapshotExtraKey: ?snapshot,
      },
    ),
  );
  test('只带目标域和路径允许的跨站图片 Cookie，不带论坛或其他网站身份', () {
    expect(
      SvgImageCookies.headerFor(
        Uri.parse('https://cards.test/share/image.svg'),
        [
          cookie('session'),
          cookie('scoped', path: '/share'),
          cookie('forum', domain: 'linux.do'),
          cookie('wrong', domain: 'badcards.test'),
          cookie('path', path: '/shared'),
          cookie('lax', sameSite: 'Lax'),
          cookie('strict', sameSite: 'Strict'),
          cookie('default', sameSite: null),
          cookie('expired', expires: 1),
          cookie('partition', partitioned: true),
          cookie('insecure', secure: false),
        ],
      ),
      'scoped=value; session=value',
    );
    expect(
      SvgImageCookies.headerFor(Uri.parse('http://cards.test/share'), [
        cookie('secure'),
      ]),
      isEmpty,
    );
    expect(
      SvgImageCookies.headerFor(Uri.parse('https://sub.cards.test/share'), [
        cookie('host'),
        cookie('domain', domain: '.cards.test'),
      ]),
      isEmpty,
    );
  });

  test('精确主机隔离覆盖主域、子域、兄弟域和相似后缀，Domain 也不下放', () {
    final cookies = [
      cookie('parent', domain: 'example.test'),
      cookie('parent_domain', domain: '.example.test'),
      cookie('child', domain: 'a.example.test'),
      cookie('child_domain', domain: '.a.example.test'),
      cookie('sibling', domain: 'b.example.test'),
      cookie('suffix', domain: '.test'),
      cookie('unknown', domain: null),
    ];
    final cases = {
      'example.test': 'parent=value; parent_domain=value',
      'a.example.test': 'child=value; child_domain=value',
      'A.EXAMPLE.TEST': 'child=value; child_domain=value',
      'b.example.test': 'sibling=value',
      'deep.a.example.test': '',
      'notexample.test': '',
      'example.test.attacker.test': '',
      'example.test.': '',
    };
    for (final entry in cases.entries) {
      expect(
        SvgImageCookies.headerFor(Uri.parse('https://${entry.key}/'), cookies),
        entry.value,
        reason: entry.key,
      );
    }
  });

  test('缺失或歧义元数据不扩大作用域，非法头字段拒绝发送', () {
    final cookies = [
      cookie('allowed', path: '/share'),
      cookie('missing_path', path: null),
      cookie('empty_path', path: ''),
      cookie('relative_path', path: 'share'),
      cookie('wrong_path', path: '/shared'),
      cookie('case_path', path: '/Share'),
      cookie('unknown_secure', secure: null),
      cookie('unknown_partition', partitioned: null),
      cookie('partition', partitioned: true),
      cookie('unknown_site', sameSite: null),
      cookie('missing_domain', domain: null),
      cookie('space_domain', domain: ' cards.test'),
      cookie('dots_domain', domain: '..cards.test'),
      cookie('wildcard', domain: '*.cards.test'),
      cookie('bad name'),
      cookie('bad\n'),
      cookie('bad_value', value: 'one; injected=two'),
      cookie('control', value: 'one\n'),
      cookie('__Host-wrong', domain: '.cards.test'),
      cookie('__Host-path', path: '/share'),
    ];
    expect(
      SvgImageCookies.headerFor(
        Uri.parse('https://cards.test/share/image.svg'),
        cookies,
      ),
      'allowed=value',
    );
    expect(
      SvgImageCookies.headerFor(
        Uri.parse('https://cards.test/share%2Fimage.svg'),
        cookies,
      ),
      isEmpty,
    );
  });

  test('非 HTTPS、userinfo 和不明确主机不读取浏览器 Cookie', () async {
    var reads = 0;
    SvgImageCookies.configureForTesting((_) async {
      reads++;
      return [cookie('session')];
    });
    for (final url in [
      'http://cards.test/share.svg',
      'https://user@cards.test/share.svg',
      'https://cards.test./share.svg',
      'https://[::1]/share.svg',
      'file:///share.svg',
    ]) {
      expect(
        (await SvgImageCookies.forRequest(Uri.parse(url))).header,
        isEmpty,
      );
    }
    expect(reads, 0);
  });

  test('缓存按协议、主机、端口、路径隔离，查询参数不扩大 Cookie 范围', () async {
    final reads = <Uri>[];
    SvgImageCookies.configureForTesting((uri) async {
      reads.add(uri);
      return [cookie('session', domain: uri.host, path: '/share')];
    });
    final first = await SvgImageCookies.forRequest(
      Uri.parse('https://cards.test/share.svg?a=1'),
    );
    final samePath = await SvgImageCookies.forRequest(
      Uri.parse('https://cards.test/share.svg?a=2'),
    );
    expect(samePath, same(first));
    expect(first.header, isEmpty, reason: '/share 不匹配 /share.svg');
    for (final url in [
      'https://cards.test:8443/share/image.svg',
      'https://a.cards.test/share/image.svg',
      'https://cards.test/share/image.svg',
    ]) {
      final uri = Uri.parse(url);
      final snapshot = await SvgImageCookies.forRequest(uri);
      expect(snapshot.header, 'session=value');
      expect(first.isValidFor(uri), isFalse);
    }
    expect(reads, hasLength(4));
  });

  test('并发请求与连续读取复用 Cookie 查询，刷新和失效后重新获取', () async {
    var reads = 0;
    final gate = Completer<List<CookieFullInfo>>();
    SvgImageCookies.configureForTesting((_) {
      reads++;
      return gate.future;
    });
    final uri = Uri.parse('https://cards.test/share.svg');
    final pending = List.generate(20, (_) => SvgImageCookies.forRequest(uri));
    expect(reads, 1);
    gate.complete([cookie('session')]);
    final values = await Future.wait(pending);
    expect(values.map((s) => s.cacheKey).toSet(), hasLength(1));
    expect(await SvgImageCookies.forRequest(uri), same(values.first));
    expect(reads, 1);
    await SvgImageCookies.forRequest(uri, refresh: true);
    expect(reads, 2);
    SvgImageCookies.invalidate();
    await SvgImageCookies.forRequest(uri);
    expect(reads, 3);
  });

  test('每次重定向重新筛选域和路径，HTTPS 降级后不带任何 Cookie', () async {
    SvgImageCookies.configureForTesting(
      (_) async => [
        cookie('root', domain: 'example.test'),
        cookie('a', domain: 'a.example.test', path: '/private'),
        cookie('b', domain: 'b.example.test'),
        cookie('shared_parent', domain: '.example.test'),
      ],
    );
    final adapter = _RedirectingImages(
      locations: [
        '/public/image.svg',
        'https://b.example.test/image.svg',
        'https://example.test/image.svg',
        'http://example.test/image.svg',
      ],
    );
    final dio = buildDio(adapter);
    final response = await request(
      dio,
      Uri.parse('https://a.example.test/private/image.svg'),
    );
    await response.data!.stream.drain<void>();
    expect(adapter.requests.map((r) => r.headers['Cookie']), [
      'a=value',
      null,
      'b=value',
      'root=value; shared_parent=value',
      null,
    ]);
    for (final sent in adapter.requests) {
      expect(sent.followRedirects, isFalse);
      expect(
        sent.headers.keys.map((k) => k.toLowerCase()),
        isNot(contains('cookie2')),
      );
      expect(sent.extra[AppCookieManager.skipCookieManagerExtraKey], isTrue);
      expect(sent.extra['skipWebViewAdapter'], isTrue);
    }
  });

  test('排队前的快照不能跨域、跨路径复用，Cookie 更新和账号切换后失效', () async {
    var version = 'old';
    SvgImageCookies.configureForTesting(
      (_) async => [cookie('session', value: version, path: '/private')],
    );
    final uri = Uri.parse('https://cards.test/private/image.svg');
    final stale = await SvgImageCookies.forRequest(uri);
    final adapter = _RedirectingImages(locations: []);
    final dio = buildDio(adapter);
    for (final target in [
      'https://other.test/private/image.svg',
      'https://cards.test/public/image.svg',
    ]) {
      final response = await request(dio, Uri.parse(target), snapshot: stale);
      await response.data!.stream.drain<void>();
      expect(adapter.requests.last.headers['Cookie'], isNull);
    }
    version = 'new';
    SvgImageCookies.invalidate();
    final updated = await request(dio, uri, snapshot: stale);
    await updated.data!.stream.drain<void>();
    expect(adapter.requests.last.headers['Cookie'], 'session=new');
    final beforeLogout = await SvgImageCookies.forRequest(uri);
    version = 'next';
    AuthSession().advance();
    final next = await request(dio, uri, snapshot: beforeLogout);
    await next.data!.stream.drain<void>();
    expect(adapter.requests.last.headers['Cookie'], 'session=next');
  });

  test('Cookie 在下载排队期间过期后不能从旧快照继续发送', () async {
    final expires = DateTime.now().add(const Duration(milliseconds: 120));
    SvgImageCookies.configureForTesting(
      (_) async => [cookie('short', expires: expires.millisecondsSinceEpoch)],
    );
    final uri = Uri.parse('https://cards.test/image.svg');
    final snapshot = await SvgImageCookies.forRequest(uri);
    final remaining = expires.difference(DateTime.now());
    if (remaining > Duration.zero) await Future<void>.delayed(remaining);
    final adapter = _RedirectingImages(locations: []);
    final response = await request(buildDio(adapter), uri, snapshot: snapshot);
    await response.data!.stream.drain<void>();
    expect(adapter.requests.single.headers['Cookie'], isNull);
  });

  test('平台读取期间发生 Cookie 失效，迟到快照不发送', () async {
    final gate = Completer<List<CookieFullInfo>>();
    final started = Completer<void>();
    SvgImageCookies.configureForTesting((_) {
      started.complete();
      return gate.future;
    });
    final adapter = _RedirectingImages(locations: []);
    final pending = request(
      buildDio(adapter),
      Uri.parse('https://cards.test/image.svg'),
    );
    await started.future;
    SvgImageCookies.invalidate();
    gate.complete([cookie('old')]);
    final response = await pending;
    await response.data!.stream.drain<void>();
    expect(adapter.requests.single.headers['Cookie'], isNull);
  });

  test('主站 SVG 也经过受限管线，主站 jar 不供给子域和其他端口', () async {
    var mainReads = 0;
    final externalReads = <Uri>[];
    SvgImageCookies.configureForTesting(
      (uri) async {
        externalReads.add(uri);
        return [cookie('parent', domain: '.linux.do')];
      },
      mainReader: (uri) async {
        mainReads++;
        return [
          CanonicalCookie(
            name: 'host',
            value: 'local',
            domain: 'linux.do',
            secure: true,
            sameSite: CookieSameSite.lax,
          ),
          CanonicalCookie(
            name: 'strict',
            value: 'local',
            domain: 'linux.do',
            secure: true,
            sameSite: CookieSameSite.strict,
          ),
          CanonicalCookie(
            name: 'child',
            value: 'forbidden',
            domain: 'a.linux.do',
            secure: true,
          ),
          CanonicalCookie(
            name: 'foreign',
            value: 'forbidden',
            domain: 'elsewhere.test',
            secure: true,
          ),
          CanonicalCookie(
            name: 'scoped',
            value: 'forbidden',
            domain: 'linux.do',
            path: '/private',
            secure: true,
          ),
          CanonicalCookie(
            name: 'partition',
            value: 'forbidden',
            domain: 'linux.do',
            secure: true,
            partitioned: true,
          ),
          CanonicalCookie(
            name: 'partition_key',
            value: 'forbidden',
            domain: 'linux.do',
            secure: true,
            partitionKey: 'https://other.test',
          ),
          CanonicalCookie(
            name: 'expired',
            value: 'forbidden',
            domain: 'linux.do',
            secure: true,
            maxAge: 0,
          ),
        ];
      },
    );
    final ordinary = _RedirectingImages(locations: []);
    final guarded = _RedirectingImages(
      locations: [
        'https://a.linux.do/image.svg',
        'https://linux.do:8443/image.svg',
        'https://linux.do/image.svg',
      ],
    );
    final main = Dio()..httpClientAdapter = ordinary;
    final svg = Dio(BaseOptions(validateStatus: (_) => true))
      ..httpClientAdapter = guarded;
    final jar = CookieJar();
    await jar.saveFromResponse(Uri.parse('https://linux.do'), [
      Cookie('unexpected', 'must-not-be-added')..path = '/',
    ]);
    svg.interceptors.addAll([AppCookieManager(jar), RedirectInterceptor(svg)]);
    final client = DioHttpClient.withClients(main, svg);
    addTearDown(() {
      main.close(force: true);
      svg.close(force: true);
    });
    final uri = Uri.parse('https://linux.do/image.svg');
    await client.fetchBytes(
      uri,
      svgCookies: await SvgImageCookies.forRequest(uri),
    );
    expect(ordinary.requests, isEmpty);
    expect(guarded.requests.map((r) => r.headers['Cookie']), [
      'host=local; strict=local',
      null,
      'parent=value',
      null,
    ]);
    expect(mainReads, 1);
    expect(externalReads.map((uri) => uri.host), ['a.linux.do', 'linux.do']);
  });

  test('重定向按新域重新读取，不把源站 Cookie 发给目标站', () async {
    SvgImageCookies.configureForTesting(
      (uri) async => [cookie(uri.host, domain: uri.host)],
    );
    final adapter = _RedirectingImages();
    final dio = Dio(
      BaseOptions(followRedirects: false, validateStatus: (_) => true),
    )..httpClientAdapter = adapter;
    dio.interceptors.addAll([
      SvgImageCookieInterceptor(),
      RedirectInterceptor(dio),
    ]);
    final response = await dio.get<dynamic>(
      'https://cards.test/image.svg',
      options: Options(
        responseType: ResponseType.stream,
        extra: {SvgImageCookies.requestExtraKey: true},
      ),
    );
    expect(adapter.requests, hasLength(2));
    expect(adapter.requests.first.headers['Cookie'], 'cards.test=value');
    expect(adapter.requests.last.headers['Cookie'], 'elsewhere.test=value');
    expect(response.headers.value('cache-control'), 'no-store');
    dio.close();
  });
}
