import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/emoji.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/providers/emoji_provider.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/network/adapters/webview_http_adapter.dart';
import 'package:fluxdo/services/network/cookie/app_cookie_manager.dart';
import 'package:fluxdo/services/network/cookie/cookie_full_info.dart';
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';
import 'package:fluxdo/services/network/cookie/cookie_store_observer.dart';
import 'package:fluxdo/services/network/cookie/raw_cookie_writer.dart';
import 'package:fluxdo/services/network/cookie/raw_cookie_writer_fallback.dart';
import 'package:fluxdo/services/network/cookie/session_cookie_sentinel.dart';
import 'package:fluxdo/services/network/cookie/webview_cookie_priming.dart';
import 'package:fluxdo/services/network/webview/shared_browser_resource.dart';
import 'package:fluxdo/services/network/webview/site_webview_runtime.dart';
import 'package:fluxdo/services/topic_excerpt_service.dart';
import 'package:fluxdo/services/uploads/s3_multipart_upload.dart';
import 'package:fluxdo/services/uploads/upload_progress.dart';
import 'package:fluxdo/utils/html_to_markdown.dart';
import 'package:fluxdo/utils/url_helper.dart';
import 'package:html/parser.dart' as html_parser;

import '../support/cookie_sync_fakes.dart';

class _FakeExcerptDiscourse extends Fake implements DiscourseService {
  int calls = 0;
  Future<String?> Function(int topicId)? onFetch;

  @override
  Future<String?> getTopicFirstPostCooked(int topicId) {
    calls++;
    return onFetch?.call(topicId) ??
        Future.value('<p>完整首楼 $topicId</p><img src="/uploads/p_$topicId.jpg">');
  }
}

class _FakeEmojiDiscourse extends Fake implements DiscourseService {
  int calls = 0;
  Future<Map<String, dynamic>> Function()? onGetEmojisRaw;

  @override
  Future<Map<String, dynamic>> getEmojisRaw() {
    calls++;
    return onGetEmojisRaw?.call() ?? Future.value(const {});
  }
}

/// 包装 File 拦截真实底层 rename/writeAsString 落盘次数，并可按次注入真实写盘失败。
class _InstrumentedFile implements File {
  _InstrumentedFile(this._inner, this._metrics);

  final File _inner;
  final _DiskIoMetrics _metrics;

  @override
  Future<File> writeAsString(
    String contents, {
    FileMode mode = FileMode.write,
    Encoding encoding = utf8,
    bool flush = false,
  }) async {
    if (_metrics.failNextWrite) {
      _metrics.failNextWrite = false;
      throw FileSystemException('injected write failure', path);
    }
    _metrics.writeAsStringCalls++;
    await _inner.writeAsString(
      contents,
      mode: mode,
      encoding: encoding,
      flush: flush,
    );
    return this;
  }

  @override
  Future<File> rename(String newPath) async {
    _metrics.renameAttemptCount++;
    final hold = _metrics.holdNextRename;
    if (hold != null) {
      _metrics.holdNextRename = null;
      _metrics.onRenameHeld?.call();
      await hold.future;
    }
    if (_metrics.failNextRename ||
        _metrics.failOnRenameAttempt == _metrics.renameAttemptCount) {
      _metrics.failNextRename = false;
      _metrics.failOnRenameAttempt = null;
      throw FileSystemException('injected rename failure', path);
    }
    _metrics.renameCalls++;
    final renamed = await _inner.rename(newPath);
    return _InstrumentedFile(renamed, _metrics);
  }

  @override
  String get path => _inner.path;

  @override
  Future<bool> exists() => _inner.exists();

  @override
  bool existsSync() => _inner.existsSync();

  @override
  Future<String> readAsString({Encoding encoding = utf8}) =>
      _inner.readAsString(encoding: encoding);

  @override
  Future<FileSystemEntity> delete({bool recursive = false}) =>
      _inner.delete(recursive: recursive);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _DiskIoMetrics {
  int writeAsStringCalls = 0;
  int renameCalls = 0;
  int renameAttemptCount = 0;
  bool failNextWrite = false;
  bool failNextRename = false;
  int? failOnRenameAttempt;
  Completer<void>? holdNextRename;
  VoidCallback? onRenameHeld;
}

Future<T> _runWithDiskIoMetrics<T>(
  _DiskIoMetrics metrics,
  Future<T> Function() body,
) {
  final parentZone = Zone.current;
  return IOOverrides.runZoned(
    body,
    createFile: (path) =>
        _InstrumentedFile(parentZone.run(() => File(path)), metrics),
  );
}

class _HoldAllCookiesJar extends MemoryJar {
  Completer<void>? holdLoadAll;
  final loadAllStarted = Completer<void>();
  VoidCallback? onLoadForRequest;

  @override
  Future<List<CanonicalCookie>> loadAllCanonicalCookies() async {
    if (!loadAllStarted.isCompleted) loadAllStarted.complete();
    final gate = holdLoadAll;
    holdLoadAll = null;
    if (gate != null) await gate.future;
    return super.loadAllCanonicalCookies();
  }

  @override
  Future<List<CanonicalCookie>> loadCanonicalCookiesForRequest(Uri uri) async {
    onLoadForRequest?.call();
    return super.loadCanonicalCookiesForRequest(uri);
  }
}

class _ControllableWriter extends MemoryWriter {
  bool throwOnRead = false;
  final Map<String, List<CookieFullInfo>> cookiesByPath = {};

  @override
  Future<List<CookieFullInfo>> getAllCookieInfos(String url) async {
    reads++;
    if (throwOnRead) {
      throw StateError('simulated cookie store read failure');
    }
    final path = Uri.parse(url).path;
    if (cookiesByPath.containsKey(path)) {
      return List.of(cookiesByPath[path]!);
    }
    return List.of(cookies);
  }
}

class _FakeFallbackCookieManager implements CookieManager {
  int getCookiesCalls = 0;
  Object? errorToThrow;
  List<Cookie> cookies = const [];

  @override
  Future<List<Cookie>> getCookies({
    required WebUri url,
    InAppWebViewController? webViewController,
    InAppWebViewController? iosBelow11WebViewController,
  }) async {
    getCookiesCalls++;
    if (errorToThrow != null) {
      throw errorToThrow!;
    }
    return List.of(cookies);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakePort implements WebMessagePort {
  WebMessageCallback? callback;
  int closeCalls = 0;

  @override
  Future<void> setWebMessageCallback(WebMessageCallback? onMessage) async {
    callback = onMessage;
  }

  void send(Map<String, Object?> data) =>
      callback?.call(WebMessage(data: jsonEncode(data)));

  @override
  Future<void> close() async {
    closeCalls++;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeChannel implements WebMessageChannel {
  @override
  final _FakePort port1 = _FakePort();
  @override
  final _FakePort port2 = _FakePort();

  @override
  void dispose() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAdapterController implements InAppWebViewController {
  _FakeAdapterController(this.runtime);

  final _FakeAdapterRuntime runtime;
  final channels = <String, _FakeChannel>{};
  _FakeChannel? _lastChannel;
  bool autoReadyBodyPort = true;
  bool autoReadyBinaryPort = true;
  Completer<void>? holdCleanup;
  bool failCleanup = false;
  final cleanupStarted = Completer<void>();
  final bodyPortPosted = Completer<void>();
  int cleanupCalls = 0;

  // 模拟浏览器侧请求体桥状态机（对应真实 JS 安装脚本中的 transfer Map + 有界墓碑 Set）
  bool deferBodyMessageDelivery = false;
  final List<void Function()> deferredBodyDeliveries = [];
  final Map<String, WebMessagePort> browserBodyTransfers = {};
  final Set<String> browserDiscardedBodyTombstones = {};
  final List<String> installedBridgeScripts = [];

  @override
  Future<WebMessageChannel?> createWebMessageChannel() async =>
      _lastChannel = _FakeChannel();

  @override
  Future<void> postWebMessage({
    required WebMessage message,
    WebUri? targetOrigin,
  }) async {
    final data = message.data.toString();
    final id = data.split(':').last;
    final channel = _lastChannel!;
    channels[id] = channel;
    if (data.startsWith('__fluxdo:body:')) {
      final transferredPort =
          (message.ports?.first as WebMessagePort?) ?? channel.port2;
      void deliverToBrowser() {
        if (browserDiscardedBodyTombstones.remove(id)) {
          unawaited(transferredPort.close());
          return;
        }
        browserBodyTransfers[id] = transferredPort;
        if (autoReadyBodyPort) {
          channel.port1.send({'kind': 'ready', 'requestId': id});
        }
      }

      if (!bodyPortPosted.isCompleted) bodyPortPosted.complete();
      if (deferBodyMessageDelivery) {
        deferredBodyDeliveries.add(deliverToBrowser);
      } else {
        deliverToBrowser();
      }
      return;
    }
    if (data.startsWith('__fluxdo:binary-response:') && autoReadyBinaryPort) {
      channel.port1.send({'kind': 'ready', 'requestId': id});
    }
  }

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    if (source.contains('__fluxdoRequestBodyBridgeInstalled')) {
      installedBridgeScripts.add(source);
      return null;
    }
    if (source.contains('__fluxdoAbortFetch(') ||
        source.contains('__fluxdoDiscardRequestBody(')) {
      cleanupCalls++;
      final discardMatch = RegExp(
        r'__fluxdoDiscardRequestBody\("([^"]+)"\)',
      ).firstMatch(source);
      if (discardMatch != null) {
        final discardedId = discardMatch.group(1)!;
        final activePort = browserBodyTransfers.remove(discardedId);
        if (activePort != null) {
          unawaited(activePort.close());
        } else {
          browserDiscardedBodyTombstones.remove(discardedId);
          browserDiscardedBodyTombstones.add(discardedId);
          while (browserDiscardedBodyTombstones.length > 64) {
            browserDiscardedBodyTombstones.remove(
              browserDiscardedBodyTombstones.first,
            );
          }
        }
      }
      if (!cleanupStarted.isCompleted) cleanupStarted.complete();
      final gate = holdCleanup;
      holdCleanup = null;
      if (gate != null) await gate.future;
      if (failCleanup) {
        throw StateError('cleanup js failed');
      }
      return null;
    }
    final reqMatch = RegExp(r'const requestId = "(req_\d+)"').firstMatch(source);
    if (reqMatch != null) {
      final id = reqMatch.group(1)!;
      runtime.onScriptEvaluated?.call(id, channels[id]);
    }
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeAdapterRuntime implements SiteWebViewRuntime {
  _FakeAdapterRuntime() {
    controller = _FakeAdapterController(this);
    pool = SharedBrowserResource<SiteWebView>(
      create: () async {
        creations++;
        controller = _FakeAdapterController(this);
        return SiteWebView()..controller = controller;
      },
      destroy: (_) async {},
    );
  }

  late _FakeAdapterController controller;
  late final SharedBrowserResource<SiteWebView> pool;
  final callbacks = <String, void Function(String)>{};
  final _interrupted = Completer<void>();
  int creations = 0;
  int _id = 0;
  void Function(String id, _FakeChannel? channel)? onScriptEvaluated;

  @override
  Future<void> get interrupted => _interrupted.future;

  @override
  String nextRequestId() => 'req_${++_id}';

  @override
  Future<BrowserResourceLease<SiteWebView>> acquire({
    bool exclusive = false,
    Future<void>? cancelled,
  }) => pool.acquire(exclusive: exclusive, cancelled: cancelled);

  @override
  void registerResponse(String id, void Function(String) callback) {
    callbacks[id] = callback;
  }

  @override
  void removeResponse(String id) => callbacks.remove(id);

  void respondText(
    String id, {
    int status = 200,
    String body = '',
    Map<String, String> headers = const {},
  }) {
    final meta = jsonEncode({
      'ok': true,
      'status': status,
      'statusText': status == 200 ? 'OK' : 'Error',
      'headers': headers,
    });
    callbacks[id]?.call('\x1e${meta.length}:$meta$body');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MultipartFakeAdapter implements HttpClientAdapter {
  _MultipartFakeAdapter(this.handler);

  final Future<ResponseBody> Function(
    RequestOptions options,
    Stream<Uint8List>? stream,
    Future<void>? cancelFuture,
  )
  handler;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => handler(options, requestStream, cancelFuture);

  @override
  void close({bool force = false}) {}
}

ResponseBody _jsonResponse(Object data) => ResponseBody.fromString(
  jsonEncode(data),
  200,
  headers: {
    Headers.contentTypeHeader: ['application/json'],
  },
);

/// 参考实现：用于验证 HtmlToMarkdown._trimUnwanted 重构后的 100% 字节级等价性。
String _legacyTrimUnwanted(String html) {
  final body = RegExp(r'<body[^>]*>([\s\S]*?)<\/body>').firstMatch(html);
  html = body != null ? body.group(1)! : html;
  html = html.replaceAll(RegExp(r'\r|\n|&nbsp;'), ' ');
  html = html.replaceAll('\u00A0', ' ');

  RegExpMatch? match;
  while ((match = RegExp(
        r'<[^\s>]+[^>]*>\s{2,}<[^\s>]+[^>]*>',
      ).firstMatch(html)) !=
      null) {
    final original = match!.group(0)!;
    html = html.replaceFirst(
      original,
      original.replaceAll(RegExp(r'>\s{2,}<'), '> <'),
    );
  }
  return html;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // =========================================================================
  // 1. P-P1-7: TopicExcerptService 单次 DOM 解析 + 缓存 + 代理码元 + CDN 切换
  // =========================================================================
  group('P-P1-7 TopicExcerptService', () {
    final service = TopicExcerptService();
    late _FakeExcerptDiscourse api;

    setUp(() {
      service.clear();
      UrlHelper.debugClearOverrides();
      TopicExcerptService.debugDomParseCount = 0;
      api = _FakeExcerptDiscourse();
    });

    tearDown(() {
      UrlHelper.debugClearOverrides();
      service.clear();
    });

    test('cooked 首楼仅做单次 DOM 解析，缓存命中后即使带 fallback 也不再解析', () async {
      api.onFetch = (_) async =>
          '<p>首楼第一段</p>'
          '<aside class="quote"><p>被过滤引用</p><img src="/uploads/q.jpg"></aside>'
          '<div class="spoiler"><p>隐藏剧透</p><img src="/uploads/s.jpg"></div>'
          '<p>带表情<img class="emoji" alt=":smile:" src="/images/emoji/smile.png"></p>'
          '<img class="avatar" src="/uploads/avatar.png">'
          '<img src="/uploads/logo.svg?v=2">'
          '<img src="/uploads/a.jpg">'
          '<img src="/uploads/a.jpg">'
          '<img src="/uploads/b.jpg">'
          '<img src="/uploads/c.jpg">'
          '<img src="/uploads/d.jpg">'
          '<img src="/uploads/e.jpg">';

      final fetched = await service.getOrFetchExcerpt(
        100,
        fallbackRaw: '<p>列表短摘要</p><img src="/uploads/fallback.jpg">',
        fallbackImageUrl: '/uploads/cover.jpg',
        service: api,
        allowFetch: true,
      );

      expect(fetched, isNotNull);
      expect(fetched!.text, '首楼第一段\n\n带表情:smile:');
      expect(fetched.imageUrls, hasLength(4));
      expect(
        fetched.imageUrls.map((u) => Uri.parse(u).path),
        ['/uploads/a.jpg', '/uploads/b.jpg', '/uploads/c.jpg', '/uploads/d.jpg'],
      );
      expect(TopicExcerptService.debugDomParseCount, 1);

      final parsesBeforeHit = TopicExcerptService.debugDomParseCount;
      final cached1 = service.getCached(
        100,
        fallbackRaw: '<p>新的列表摘要</p><img src="/uploads/unused.jpg">',
        fallbackImageUrl: '/uploads/unused_cover.jpg',
      );
      final cached2 = await service.getOrFetchExcerpt(
        100,
        fallbackRaw: '<p>另一列表摘要</p><img src="/uploads/unused2.jpg">',
        fallbackImageUrl: '/uploads/unused_cover2.jpg',
        service: api,
        allowFetch: true,
      );

      expect(cached1?.text, fetched.text);
      expect(cached1?.imageUrls, fetched.imageUrls);
      expect(cached2?.text, fetched.text);
      expect(cached2?.imageUrls, fetched.imageUrls);
      expect(api.calls, 1);
      expect(TopicExcerptService.debugDomParseCount, parsesBeforeHit);
    });

    test('孤立 UTF-16 代理码元回退 DOM 与 html 解析器一致；合法 emoji 走快路径；HTML 实体正确解码', () {
      // 1. 合法 emoji 代理对纯文本走快路径（0 次 DOM 解析）
      TopicExcerptService.debugDomParseCount = 0;
      expect(TopicExcerptService.cleanExcerpt('你好 😀🚀 世界'), '你好 😀🚀 世界');
      expect(TopicExcerptService.debugDomParseCount, 0);

      // 2. 孤立高代理 / 孤立低代理必须回退 DOM 解析，与 html.parseFragment 等价替换为 U+FFFD
      const loneHigh = '前\uD800后';
      const loneLow = '前\uDC00后';
      const brokenPair = '前\uD83D普通字符后';
      for (final raw in [loneHigh, loneLow, brokenPair]) {
        final expected = html_parser.parseFragment(raw).text!.trim();
        TopicExcerptService.debugDomParseCount = 0;
        final actual = TopicExcerptService.cleanExcerpt(raw);
        expect(actual, expected);
        expect(actual, contains('\uFFFD'));
        expect(TopicExcerptService.debugDomParseCount, 1);
      }

      // 3. HTML 实体文本走 DOM 解码
      TopicExcerptService.debugDomParseCount = 0;
      expect(
        TopicExcerptService.cleanExcerpt('A &amp; B &lt; C &#x1F600;'),
        'A & B < C 😀',
      );
      expect(TopicExcerptService.debugDomParseCount, 1);

      // 4. maxCount <= 0 明确返回空列表
      expect(
        TopicExcerptService.extractImages(
          '<img src="/uploads/a.jpg">',
          maxCount: 0,
        ),
        isEmpty,
      );
      expect(
        TopicExcerptService.extractImages(
          '<img src="/uploads/a.jpg">',
          maxCount: -1,
        ),
        isEmpty,
      );
    });

    test('缓存命中后切换 CDN 配置立即返回最新 CDN URL 且零重复 DOM 解析', () async {
      const fallbackHtml = '<p>列表正文</p><img src="/uploads/pic.png">';
      const cookedHtml = '<p>完整正文</p><img src="/uploads/full.png">';

      UrlHelper.debugSetOverrides(cdnUrl: 'https://cdn-a.test');
      TopicExcerptService.debugDomParseCount = 0;

      // Fallback 路径
      final fbA = service.getCached(300, fallbackRaw: fallbackHtml);
      expect(fbA?.imageUrls, ['https://cdn-a.test/uploads/pic.png']);
      expect(TopicExcerptService.debugDomParseCount, 1);

      // 切换 CDN 配置，同 fallback 命中缓存零 DOM 解析但返回最新 CDN URL
      UrlHelper.debugSetOverrides(cdnUrl: 'https://cdn-b.test');
      final fbB = service.getCached(300, fallbackRaw: fallbackHtml);
      expect(fbB?.imageUrls, ['https://cdn-b.test/uploads/pic.png']);
      expect(TopicExcerptService.debugDomParseCount, 1);

      // 完整缓存路径同样随 CDN 切换即时更新
      api.onFetch = (_) async => cookedHtml;
      final fullB = await service.getOrFetchExcerpt(
        300,
        service: api,
        allowFetch: true,
      );
      expect(fullB?.imageUrls, ['https://cdn-b.test/uploads/full.png']);
      expect(TopicExcerptService.debugDomParseCount, 2);

      UrlHelper.debugSetOverrides(cdnUrl: 'https://cdn-c.test');
      final fullC = service.getCached(300);
      expect(fullC?.imageUrls, ['https://cdn-c.test/uploads/full.png']);
      expect(TopicExcerptService.debugDomParseCount, 2);
    });

    test('Blocker #7: 含大量不同图片 URL 的帖子使用 LinkedHashSet 线性保序去重且保持 4 张上限与实时 CDN', () {
      UrlHelper.debugSetOverrides(cdnUrl: 'https://cdn-many.test');
      TopicExcerptService.debugDomParseCount = 0;

      // 构造 400 张图片（含穿插重复项），验证 LinkedHashSet 保序 O(1) 查重
      final manyHtml = StringBuffer('<p>多图帖</p>');
      for (var i = 0; i < 400; i++) {
        manyHtml.write('<img src="/uploads/img_${i % 250}.jpg">');
      }
      final rawHtml = manyHtml.toString();

      final watch = Stopwatch()..start();
      final defaultData = TopicExcerptService.parseHtml(rawHtml);
      final allUnique = TopicExcerptService.extractImages(
        rawHtml,
        maxCount: 300,
      );
      watch.stop();

      expect(defaultData.imageUrls, hasLength(4));
      expect(defaultData.imageUrls, [
        'https://cdn-many.test/uploads/img_0.jpg',
        'https://cdn-many.test/uploads/img_1.jpg',
        'https://cdn-many.test/uploads/img_2.jpg',
        'https://cdn-many.test/uploads/img_3.jpg',
      ]);
      expect(allUnique, hasLength(250));
      expect(allUnique.first, 'https://cdn-many.test/uploads/img_0.jpg');
      expect(allUnique.last, 'https://cdn-many.test/uploads/img_249.jpg');
      expect(watch.elapsedMilliseconds, lessThan(500));
    });

    test('主缓存与 fallback 缓存均严格按 500 上限执行 LRU 淘汰与活跃刷新', () async {
      // 1. 主缓存 500 条 LRU 淘汰
      api.onFetch = (id) async => '<p>正文 $id</p><img src="/uploads/$id.jpg">';
      for (var id = 1; id <= 500; id++) {
        await service.getOrFetchExcerpt(id, service: api, allowFetch: true);
      }
      expect(service.getCached(1)?.text, '正文 1'); // 刷新 id=1
      await service.getOrFetchExcerpt(501, service: api, allowFetch: true);
      expect(service.getCached(1)?.text, '正文 1');
      expect(service.getCached(2), isNull);
      expect(service.getCached(501)?.text, '正文 501');

      // 2. fallback 缓存第 501 项 LRU 淘汰
      service.clear();
      TopicExcerptService.debugDomParseCount = 0;
      for (var i = 1; i <= 500; i++) {
        service.getCached(1000 + i, fallbackRaw: '<p>短摘要 $i</p>');
      }
      expect(TopicExcerptService.debugDomParseCount, 500);

      // 访问第 1 条刷新活跃度（0 次新解析），此时第 2 条最旧
      service.getCached(1001, fallbackRaw: '<p>短摘要 1</p>');
      expect(TopicExcerptService.debugDomParseCount, 500);

      // 插入第 501 条淘汰第 2 条（1 次新解析）
      service.getCached(1501, fallbackRaw: '<p>短摘要 501</p>');
      expect(TopicExcerptService.debugDomParseCount, 501);

      // 第 1 条仍在缓存中（0 次新解析）
      service.getCached(1001, fallbackRaw: '<p>短摘要 1</p>');
      expect(TopicExcerptService.debugDomParseCount, 501);

      // 第 2 条已被淘汰（重新触发 1 次 DOM 解析）
      service.getCached(1002, fallbackRaw: '<p>短摘要 2</p>');
      expect(TopicExcerptService.debugDomParseCount, 502);

      // 长文 > 2000 字符截断规则等价
      final cleaned = TopicExcerptService.cleanExcerpt('<p>${'字' * 2100}</p>');
      expect(cleaned.length, 2003);
      expect(cleaned.endsWith('...'), isTrue);
    });
  });

  // =========================================================================
  // 2. P-P1-12: WebViewCookiePriming / Sentinel / WebViewHttpAdapter
  // =========================================================================
  group('P-P1-12 WebViewCookiePriming / Sentinel / WebViewHttpAdapter', () {
    late MemoryJar jar;
    late _ControllableWriter writer;
    final sentinel = SessionCookieSentinel.instance;
    final priming = WebViewCookiePriming.instance;

    setUp(() {
      jar = MemoryJar();
      writer = _ControllableWriter();
      sentinel.resetForTest();
      priming.resetForTest();
      sentinel.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        auth: AuthSession(),
      );
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
    });

    tearDown(() async {
      await sentinel.drain();
      CookieStoreObserver.instance.resetForTest();
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(
        jar: CookieJarService(),
        writer: RawCookieWriter.instance,
      );
      priming.replaceDependenciesForTest(
        jar: CookieJarService(),
        writer: RawCookieWriter.instance,
      );
    });

    test('首次请求合并为 1 次原生枚举，热态连续请求走 isPrimed 短路 0 次枚举', () async {
      writer.cookies = [info(jar.cookies.single)];

      final first = await priming.primeForRequest('$origin/latest.json');
      expect(first.shortCircuited, isFalse);
      expect(first.snapshot, isNotNull);
      await sentinel.sweepAll(
        '$origin/latest.json',
        force: !first.shortCircuited,
        prefetchedSnapshot: first.snapshot,
      );
      expect(priming.isPrimed, isTrue);
      expect(writer.reads, 1);

      for (var i = 0; i < 5; i++) {
        final next = await priming.primeForRequest('$origin/t/$i.json');
        expect(next.shortCircuited, isTrue);
        await sentinel.sweepAll(
          '$origin/t/$i.json',
          force: !next.shortCircuited,
          prefetchedSnapshot: next.snapshot,
        );
      }
      expect(writer.reads, 1);
    });

    test('Blocker #3: 在途预热挂起期间轮换并 invalidate，旧任务与并发等待者绝不发布过期就绪态', () async {
      final holdJar = _HoldAllCookiesJar()..cookies = [token('v1', version: 1)];
      sentinel.replaceDependenciesForTest(jar: holdJar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: holdJar,
        writer: writer,
        sentinel: sentinel,
      );

      final gate = holdJar.holdLoadAll = Completer<void>();
      final firstFuture = priming.primeForRequest(origin);
      await holdJar.loadAllStarted.future;

      // 在途预热已同步完 v1、挂起在最后 loadAllCanonicalCookies 时轮换并 invalidate
      holdJar.cookies = [token('v2-rotated', version: 2)];
      priming.invalidate();
      expect(priming.isPrimed, isFalse);

      // 并发等待者进入，等待同一在途任务
      final waiterFuture = priming.primeForRequest(origin);
      await Future<void>.delayed(Duration.zero);

      // 放行旧任务：旧任务发现代次失配绝不发布 v1 为就绪，自动重新同步 v2
      gate.complete();
      await Future.wait([firstFuture, waiterFuture]);

      expect(priming.isPrimed, isTrue);
      expect(
        writer.cookies.singleWhere((c) => c.name == '_t').value,
        'v2-rotated',
      );
    });

    test('Blocker #3(b): 连续 3+ 轮失效重试耗尽显式抛 WebViewPrimingException，readOnly 绝不静默放行请求', () async {
      var loadCalls = 0;
      final churnJar = _HoldAllCookiesJar()
        ..cookies = [token('v1', version: 1)]
        ..onLoadForRequest = () {
          loadCalls++;
          // 在每轮 _primeInternal 初始读取时触发失效，模拟连续 3+ 轮失效
          priming.invalidate();
        };
      sentinel.replaceDependenciesForTest(jar: churnJar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: churnJar,
        writer: writer,
        sentinel: sentinel,
      );

      await expectLater(
        priming.primeForRequest('$origin/latest.json'),
        throwsA(isA<WebViewPrimingException>()),
        reason: '连续 3 轮失效耗尽后必须明确抛出异常而非返回正常空快照',
      );
      expect(loadCalls, greaterThanOrEqualTo(3));
      expect(priming.isPrimed, isFalse);

      // readOnly 请求必须同样被拦截，绝不能在未核对 Cookie 状态下执行浏览器 fetch
      final runtime = _FakeAdapterRuntime();
      final adapter = WebViewHttpAdapter(runtime: runtime);
      addTearDown(() {
        adapter.close(force: true);
        runtime.pool.invalidate();
      });
      var browserFetchExecuted = false;
      runtime.onScriptEvaluated = (id, _) {
        browserFetchExecuted = true;
        runtime.respondText(id, status: 200, body: '{}');
      };

      await expectLater(
        adapter.fetch(
          RequestOptions(
            path: '$origin/uploads/private.png',
            extra: {
              WebViewHttpAdapter.cookieModeExtraKey:
                  WebViewHttpAdapter.cookieModeReadOnly,
            },
          ),
          null,
          null,
        ),
        throwsA(isA<WebViewPrimingException>()),
      );
      expect(
        browserFetchExecuted,
        isFalse,
        reason: '预热重试耗尽失败后 readOnly 不得静默放行浏览器 fetch',
      );
    });

    test('Blocker #4: 快照采集后写入/不同路径/丢失业务 Cookie/枚举失败均不被错误短路或跳过', () async {
      final bizCookie = CanonicalCookie(
        name: 'linux_do_credit_session_id',
        value: 'credit-1',
        domain: '.linux.do',
        path: '/',
        hostOnly: false,
        secure: true,
        httpOnly: true,
        expiresAt: DateTime.now().toUtc().add(const Duration(days: 1)),
      );
      jar.cookies = [token('old'), bizCookie];
      writer.cookies = [info(jar.cookies.first), info(bizCookie)];

      // 1. 采集快照后立刻向存储写入/推进修订号，再把旧快照交给 sweepAll -> 必须拒绝旧快照并重新枚举
      final primed = await priming.primeForRequest('$origin/a');
      expect(primed.snapshot, isNotNull);
      final readsAfterPrime = writer.reads;

      // 模拟快照后外部写入造成重复变体并推进修订号
      writer.cookies.add(info(token('dup')));
      sentinel.bumpStoreRevision();
      await sentinel.sweepAll(
        '$origin/a',
        force: true,
        prefetchedSnapshot: primed.snapshot,
      );
      expect(
        writer.reads,
        greaterThan(readsAfterPrime),
        reason: '修订号变化后必须拒绝旧快照并重新读取',
      );

      // 2. 不同路径的快照绝不互相复用
      final snapA = await priming.primeForRequest(
        '$origin/path-a',
        skipIfPrimed: false,
      );
      final readsBeforeB = writer.reads;
      await sentinel.sweepAll(
        '$origin/path-b',
        force: true,
        prefetchedSnapshot: snapA.snapshot,
      );
      expect(
        writer.reads,
        greaterThan(readsBeforeB),
        reason: '不同路径不得复用另一路径采集的快照',
      );

      // 3. 浏览器丢失普通业务 Cookie 时，sweepAll 必须失效 priming 并将其补回
      await priming.primeForRequest(origin, skipIfPrimed: false);
      expect(priming.isPrimed, isTrue);
      writer.cookies.removeWhere((c) => c.name == 'linux_do_credit_session_id');
      await sentinel.sweepAll(origin, force: true);
      expect(priming.isPrimed, isFalse);
      expect(
        writer.cookies.any(
          (c) => c.name == 'linux_do_credit_session_id' && c.value == 'credit-1',
        ),
        isTrue,
        reason: '浏览器丢失普通业务 Cookie 必须补回',
      );

      // 4. 枚举失败绝不记入 5s 节流缓存：下一次 force=false 必须立即重试
      sentinel.invalidateSweepAllCache();
      writer.throwOnRead = true;
      await sentinel.sweepAll(origin, force: false);
      final readsAfterFail = writer.reads;

      writer.throwOnRead = false;
      await sentinel.sweepAll(origin, force: false);
      expect(
        writer.reads,
        greaterThan(readsAfterFail),
        reason: '枚举失败后不得写节流缓存，下一次必须立即重试',
      );
    });

    test('Blocker #4(a): 真实 RawCookieWriter 原生枚举抛 PlatformException 且 jar 为空时不写节流缓存', () async {
      const channel = MethodChannel('com.fluxdo/raw_cookie');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final emptyJar = MemoryJar()..cookies = [];
      final nativeWriter = RawCookieWriter.forTesting();
      sentinel.replaceDependenciesForTest(jar: emptyJar, writer: nativeWriter);
      priming.replaceDependenciesForTest(
        jar: emptyJar,
        writer: nativeWriter,
        sentinel: sentinel,
      );

      var channelCalls = 0;
      var failChannel = true;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'getAllCookieInfos') {
          channelCalls++;
          if (failChannel) {
            throw PlatformException(
              code: 'READ_FAILED',
              message: 'native store unavailable',
            );
          }
          return const <Map<String, Object?>>[];
        }
        return null;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      // 第 1 次原生枚举抛 PlatformException 且 jar 为空：绝不能被伪装为空列表写成功节流
      await sentinel.sweepAll('$origin/latest.json', force: false);
      expect(channelCalls, 1);

      // 第 2 次 force=false 必须重新触发原生枚举（未命中错误节流）
      failChannel = false;
      await sentinel.sweepAll('$origin/latest.json', force: false);
      expect(
        channelCalls,
        2,
        reason: 'PlatformException 失败绝不得写节流，恢复后下次 force=false 须立即枚举',
      );

      // 真正成功后才命中 5s 节流缓存
      await sentinel.sweepAll('$origin/latest.json', force: false);
      expect(channelCalls, 2);
    });

    test('Blocker #4(d): Windows/Linux 桌面 fallback 枚举抛错且 jar 为空时不写节流缓存，下次立即重试', () async {
      final fakeCookieManager = _FakeFallbackCookieManager()
        ..errorToThrow = StateError('desktop cookie store unavailable');
      RawCookieWriterFallback.instance.setCookieManagerForTesting(
        fakeCookieManager,
      );
      addTearDown(
        () => RawCookieWriterFallback.instance.setCookieManagerForTesting(null),
      );

      final emptyJar = MemoryJar()..cookies = [];
      final desktopWriter = RawCookieWriter.forFallbackTesting();
      sentinel.replaceDependenciesForTest(
        jar: emptyJar,
        writer: desktopWriter,
      );
      priming.replaceDependenciesForTest(
        jar: emptyJar,
        writer: desktopWriter,
        sentinel: sentinel,
      );

      // 保持旧 getAllCookieInfos 兼容契约：异常时返回空列表不抛错
      expect(
        await desktopWriter.getAllCookieInfos('$origin/compat.json'),
        isEmpty,
      );
      expect(fakeCookieManager.getCookiesCalls, 1);

      // 走桌面 fallback 路径执行 sweepAll：抛错且 jar 为空时绝不可写 5s 节流缓存
      await sentinel.sweepAll('$origin/latest.json', force: false);
      expect(fakeCookieManager.getCookiesCalls, 2);

      // 恢复正常返回空列表后，紧随其后的 force=false 必须立即重新执行桌面枚举
      fakeCookieManager.errorToThrow = null;
      await sentinel.sweepAll('$origin/latest.json', force: false);
      expect(
        fakeCookieManager.getCookiesCalls,
        3,
        reason: '桌面 fallback 枚举失败不得写入 5s 节流，恢复后必须立即重新枚举',
      );

      // 真正成功后命中 5s 节流缓存
      await sentinel.sweepAll('$origin/latest.json', force: false);
      expect(fakeCookieManager.getCookiesCalls, 3);
    });

    test('Blocker #4(b): 同名业务 Cookie 存在 / 与 /session 两作用域时丢其一立即检出并补回', () async {
      CanonicalCookie scopedBiz(String path, String value) => CanonicalCookie(
        name: 'biz_scope_cookie',
        value: value,
        domain: 'linux.do',
        path: path,
        hostOnly: true,
        secure: true,
        httpOnly: true,
        expiresAt: DateTime.now().toUtc().add(const Duration(days: 1)),
      );

      final rootBiz = scopedBiz('/', 'root-val');
      final sessionBiz = scopedBiz('/session', 'session-val');
      jar.cookies = [token('ok'), rootBiz, sessionBiz];

      // 场景 1：WV 仅剩 / 丢了 /session（按名称计数为 1 != 0，必须按作用域检出缺失）
      writer.cookies = [info(jar.cookies.first), info(rootBiz)];
      await priming.primeForRequest('$origin/session/info', skipIfPrimed: false);
      expect(priming.isPrimed, isTrue);
      // 模拟 WV 中 /session 丢失，仅剩 /
      writer.cookies.removeWhere(
        (c) => c.name == 'biz_scope_cookie' && c.path == '/session',
      );
      expect(
        writer.cookies.where((c) => c.name == 'biz_scope_cookie'),
        hasLength(1),
      );

      await sentinel.sweepAll('$origin/session/info', force: true);
      expect(priming.isPrimed, isFalse, reason: '丢失 /session 作用域必须失效 priming');
      expect(
        writer.cookies.where((c) => c.name == 'biz_scope_cookie').map((c) => c.path),
        unorderedEquals(['/', '/session']),
        reason: '必须补回 / 与 /session 两条完整作用域 Cookie',
      );

      // 场景 2：反向测试，WV 仅剩 /session 丢了 /
      await priming.primeForRequest('$origin/session/info', skipIfPrimed: false);
      writer.cookies.removeWhere(
        (c) => c.name == 'biz_scope_cookie' && c.path == '/',
      );
      await sentinel.sweepAll('$origin/session/info', force: true);
      expect(priming.isPrimed, isFalse, reason: '丢失 / 作用域同样必须失效 priming');
      expect(
        writer.cookies.where((c) => c.name == 'biz_scope_cookie').map((c) => c.path),
        unorderedEquals(['/', '/session']),
      );
    });

    test('Blocker #4(c): _resolveSweepAllScopeKey 挂起期间发生失效后旧扫描绝不写入 5s 节流缓存', () async {
      final holdJar = _HoldAllCookiesJar()..cookies = [token('v1')];
      writer.cookies = [info(holdJar.cookies.single)];
      sentinel.replaceDependenciesForTest(jar: holdJar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: holdJar,
        writer: writer,
        sentinel: sentinel,
      );

      // 挂起 sweepAll 末尾 _resolveSweepAllScopeKey 调用的 loadAllCanonicalCookies
      final gate = holdJar.holdLoadAll = Completer<void>();
      final sweepFuture = sentinel.sweepAll('$origin/latest.json', force: true);
      await holdJar.loadAllStarted.future;

      // 在挂起窗口内触发失效（推进 _storeRevision）
      sentinel.invalidateSweepAllCache();
      gate.complete();
      await sweepFuture;

      final readsAfterStaleSweep = writer.reads;
      // 紧随的下一次 force=false 绝不能命中旧扫描误写的节流缓存
      await sentinel.sweepAll('$origin/latest.json', force: false);
      expect(
        writer.reads,
        greaterThan(readsAfterStaleSweep),
        reason: '_resolveSweepAllScopeKey 挂起期间发生失效，旧扫描不得写 5s 节流缓存',
      );
    });

    test('Blocker #5: readOnly 图片 403、二进制 bytes 401、文本 discourse-logged-out 均触发下次重新预热', () async {
      writer.cookies = [info(jar.cookies.single)];
      final runtime = _FakeAdapterRuntime();
      final adapter = WebViewHttpAdapter(runtime: runtime);
      addTearDown(() {
        adapter.close(force: true);
        runtime.pool.invalidate();
      });

      // 预热一次使 priming 处于热态
      await priming.primeForRequest('$origin/latest.json');
      expect(priming.isPrimed, isTrue);
      final baseReads = writer.reads;

      // 场景 1: readOnly 图片请求返回 403（走二进制 bytes 响应）
      runtime.onScriptEvaluated = (id, channel) {
        channel!.port1.send({
          'kind': 'headers',
          'requestId': id,
          'status': 403,
          'statusText': 'Forbidden',
          'headers': <String, String>{},
        });
        channel.port1.send({'kind': 'complete', 'requestId': id});
      };
      final imgResp = await adapter.fetch(
        RequestOptions(
          path: '$origin/uploads/img.png',
          responseType: ResponseType.bytes,
          extra: {
            WebViewHttpAdapter.cookieModeExtraKey:
                WebViewHttpAdapter.cookieModeReadOnly,
          },
        ),
        null,
        null,
      );
      await imgResp.stream.drain<void>();
      expect(priming.isPrimed, isFalse, reason: 'readOnly 图片 403 必须使 priming 失效');

      // 下一次请求必重新预热
      runtime.onScriptEvaluated = (id, _) {
        runtime.respondText(id, status: 200, body: '{}');
      };
      final afterImg = await adapter.fetch(
        RequestOptions(
          path: '$origin/latest.json',
          extra: {
            WebViewHttpAdapter.cookieModeExtraKey:
                WebViewHttpAdapter.cookieModeReadOnly,
          },
        ),
        null,
        null,
      );
      await afterImg.stream.drain<void>();
      expect(writer.reads, greaterThan(baseReads));
      expect(priming.isPrimed, isTrue);

      // 场景 2: 二进制 bytes 请求返回 401
      final readsBefore401 = writer.reads;
      runtime.onScriptEvaluated = (id, channel) {
        channel!.port1.send({
          'kind': 'headers',
          'requestId': id,
          'status': 401,
          'statusText': 'Unauthorized',
          'headers': <String, String>{},
        });
        channel.port1.send({'kind': 'complete', 'requestId': id});
      };
      final bin401 = await adapter.fetch(
        RequestOptions(
          path: '$origin/uploads/private.bin',
          responseType: ResponseType.bytes,
          extra: {
            WebViewHttpAdapter.cookieModeExtraKey:
                WebViewHttpAdapter.cookieModeReadOnly,
          },
        ),
        null,
        null,
      );
      await bin401.stream.drain<void>();
      expect(priming.isPrimed, isFalse, reason: '二进制 bytes 401 必须使 priming 失效');

      // 下一次请求重新预热
      runtime.onScriptEvaluated = (id, _) {
        runtime.respondText(id, status: 200, body: '{}');
      };
      await (await adapter.fetch(
        RequestOptions(
          path: '$origin/t/1.json',
          extra: {
            WebViewHttpAdapter.cookieModeExtraKey:
                WebViewHttpAdapter.cookieModeReadOnly,
          },
        ),
        null,
        null,
      )).stream.drain<void>();
      expect(writer.reads, greaterThan(readsBefore401));
      expect(priming.isPrimed, isTrue);

      // 场景 3: 文本请求 200 但响应头含 discourse-logged-out
      final readsBeforeLogoutHeader = writer.reads;
      runtime.onScriptEvaluated = (id, _) {
        runtime.respondText(
          id,
          status: 200,
          body: '{}',
          headers: const {'discourse-logged-out': '1'},
        );
      };
      await (await adapter.fetch(
        RequestOptions(
          path: '$origin/t/2.json',
          extra: {
            WebViewHttpAdapter.cookieModeExtraKey:
                WebViewHttpAdapter.cookieModeReadOnly,
          },
        ),
        null,
        null,
      )).stream.drain<void>();
      expect(
        priming.isPrimed,
        isFalse,
        reason: 'discourse-logged-out 响应头必须使 priming 失效',
      );

      runtime.onScriptEvaluated = (id, _) {
        runtime.respondText(id, status: 200, body: '{}');
      };
      await (await adapter.fetch(
        RequestOptions(
          path: '$origin/t/3.json',
          extra: {
            WebViewHttpAdapter.cookieModeExtraKey:
                WebViewHttpAdapter.cookieModeReadOnly,
          },
        ),
        null,
        null,
      )).stream.drain<void>();
      expect(writer.reads, greaterThan(readsBeforeLogoutHeader));
    });

    test('Blocker #6: 请求体桥延迟投递取消时墓碑拦截迟到端口、等待清理完成并安全销毁未确认/清理失败租约', () async {
      // 1. 验证真实 JS 请求体桥安装脚本包含有界墓碑集（上限 64）与迟到 message 关端口拦截
      final installScript =
          WebViewHttpAdapter.requestBodyBridgeInstallScriptForTesting;
      expect(installScript, contains('__fluxdoDiscardedRequestBodies'));
      expect(installScript, contains('maxDiscardedRequestBodies = 64'));
      expect(
        installScript,
        contains('if (window.__fluxdoDiscardedRequestBodies.has(requestId))'),
      );
      expect(installScript, contains('if (port.close) port.close();'));

      // 2. postWebMessage 延迟投递、取消先触发清理完成写墓碑、迟到 message 到达后关闭端口且零泄漏状态、租约同步销毁
      {
        final runtime = _FakeAdapterRuntime();
        final adapter = WebViewHttpAdapter(runtime: runtime);
        addTearDown(() {
          adapter.close(force: true);
          runtime.pool.invalidate();
        });

        final initLease = await runtime.acquire();
        final ctrl = runtime.controller;
        ctrl.deferBodyMessageDelivery = true;
        final cleanupGate = ctrl.holdCleanup = Completer<void>();
        initLease.release();
        expect(runtime.creations, 1);

        final cancelCompleter = Completer<void>();
        final fetchFuture = adapter.fetch(
          RequestOptions(
            path: 'https://example.com/upload',
            method: 'POST',
            data: FormData(),
          ),
          Stream.value(Uint8List.fromList([1, 2, 3])),
          cancelCompleter.future,
        );
        final expectCancel = expectLater(
          fetchFuture,
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.cancel,
            ),
          ),
        );

        await ctrl.bodyPortPosted.future;
        expect(ctrl.deferredBodyDeliveries, hasLength(1));
        expect(ctrl.browserBodyTransfers, isEmpty);

        // 在浏览器收到 message 前取消，触发清理脚本先于迟到 message 执行
        cancelCompleter.complete();
        await ctrl.cleanupStarted.future;
        expect(runtime.pool.activeCount, 1, reason: '清理未完成前租约必须保持占用');

        cleanupGate.complete();
        await expectCancel;
        expect(runtime.pool.activeCount, 0);
        expect(ctrl.browserDiscardedBodyTombstones, hasLength(1));

        // 此时迟到 message 到达浏览器：命中墓碑直接关闭 port2 且不创建 transfer state
        final transferredPort = ctrl.channels.values.single.port2;
        final closesBeforeLateDelivery = transferredPort.closeCalls;
        ctrl.deferredBodyDeliveries.single();
        expect(
          transferredPort.closeCalls,
          greaterThan(closesBeforeLateDelivery),
          reason: '迟到 message 命中墓碑必须直接关闭收到的 MessagePort',
        );
        expect(
          ctrl.browserBodyTransfers,
          isEmpty,
          reason: '迟到 message 命中墓碑绝不可创建泄漏的传输状态',
        );
        expect(ctrl.browserDiscardedBodyTombstones, isEmpty);

        // 双保险：端口未确认 ready 即取消时同步销毁租约，下次获取必须重建实例
        final nextLease = await runtime.acquire();
        nextLease.release();
        expect(
          runtime.creations,
          2,
          reason: '未确认端口注册即取消必须同步销毁租约作为双保险',
        );
      }

      // 3. 端口已确认 ready 后在传输中取消：清理成功可复用同一实例；清理失败销毁租约
      for (final cleanupShouldFail in [false, true]) {
        final runtime = _FakeAdapterRuntime();
        final adapter = WebViewHttpAdapter(runtime: runtime);
        addTearDown(() {
          adapter.close(force: true);
          runtime.pool.invalidate();
        });

        final initLease = await runtime.acquire();
        final ctrl = runtime.controller;
        ctrl.autoReadyBodyPort = true;
        final cleanupGate = ctrl.holdCleanup = Completer<void>();
        ctrl.failCleanup = cleanupShouldFail;
        initLease.release();
        expect(runtime.creations, 1);

        final streamController = StreamController<Uint8List>();
        addTearDown(streamController.close);
        final cancelCompleter = Completer<void>();
        final fetchFuture = adapter.fetch(
          RequestOptions(
            path: 'https://example.com/upload',
            method: 'POST',
            data: FormData(),
          ),
          streamController.stream,
          cancelCompleter.future,
        );
        final expectCancel = expectLater(
          fetchFuture,
          throwsA(
            isA<DioException>().having(
              (e) => e.type,
              'type',
              DioExceptionType.cancel,
            ),
          ),
        );

        await ctrl.bodyPortPosted.future;
        // 等待 ready 确认并进入传输流挂起阶段后再取消
        await Future<void>.delayed(const Duration(milliseconds: 20));
        cancelCompleter.complete();
        await ctrl.cleanupStarted.future;
        expect(runtime.pool.activeCount, 1);

        cleanupGate.complete();
        await expectCancel;
        expect(runtime.pool.activeCount, 0);

        final nextLease = await runtime.acquire();
        nextLease.release();
        expect(runtime.creations, cleanupShouldFail ? 2 : 1);
      }
    });

    test('Suggestion 1: 轻量响应帧覆盖特殊元数据、空正文、截短帧与非对象 JSON 统一抛 FormatException', () {
      // 含非 ASCII 代理对、冒号、转义控制符的 metadata + 非空/空正文
      final complexMeta = jsonEncode({
        'ok': true,
        'status': 200,
        'statusText': 'OK:🚀\n\t\r"quoted"',
        'headers': {'x-custom': 'a:b:😀\u001e', 'content-type': 'text/plain'},
      });
      final emptyBodyFrame = '\x1e${complexMeta.length}:$complexMeta';
      final parsedEmpty = WebViewHttpAdapter.parseFetchResult(emptyBodyFrame);
      expect(parsedEmpty['ok'], isTrue);
      expect(parsedEmpty['statusText'], 'OK:🚀\n\t\r"quoted"');
      expect(parsedEmpty['headers'], {
        'x-custom': 'a:b:😀\u001e',
        'content-type': 'text/plain',
      });
      expect(parsedEmpty['body'], '');

      // 截短 metadata / 缺冒号 / 负长度
      expect(
        () => WebViewHttpAdapter.parseFetchResult('\x1e999:{"ok":true}'),
        throwsFormatException,
      );
      expect(
        () => WebViewHttpAdapter.parseFetchResult('\x1e12345'),
        throwsFormatException,
      );
      expect(
        () => WebViewHttpAdapter.parseFetchResult('\x1e-1:{}'),
        throwsFormatException,
      );

      // 非对象 JSON（无论帧格式还是旧格式）统一抛 FormatException
      for (final nonObj in ['[]', '123', '"hello"', 'null', 'true']) {
        expect(
          () => WebViewHttpAdapter.parseFetchResult(nonObj),
          throwsFormatException,
        );
        expect(
          () => WebViewHttpAdapter.parseFetchResult(
            '\x1e${nonObj.length}:${nonObj}body',
          ),
          throwsFormatException,
        );
      }
    });
  });

  // =========================================================================
  // 3. P-P1-13: Cookie 持久化去重、真实托管选优与删盘错误传播 + storageKey
  // =========================================================================
  group('P-P1-13 Cookie 持久化去重、托管选优与 storageKey', () {
    late Directory tempDir;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('batch7_cookie_perf_');
      WebViewCookiePriming.instance.resetForTest();
      SessionCookieSentinel.instance.resetForTest();
    });

    tearDown(() async {
      CookieJarService().setCookieJarForTesting(null);
      WebViewCookiePriming.instance.resetForTest();
      SessionCookieSentinel.instance.resetForTest();
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('真实底层落盘计数：托管主站根 _t 写入 1 次 rename、重复同值 0 次、严格 rawSetCookie==null', () async {
      final metrics = _DiskIoMetrics();
      await _runWithDiskIoMetrics(metrics, () async {
        final store = FileCookieStore(tempDir.path);
        final jar = EnhancedPersistCookieJar(store: store);
        CookieJarService().setCookieJarForTesting(jar);

        final manager = AppCookieManager(
          jar,
          scheduleWebViewSync: (_, _) {},
        );
        final req = RequestOptions(
          path: '/session',
          baseUrl: 'https://linux.do',
          method: 'POST',
        );
        const header =
            '_t=auth-token-1; Path=/; Expires=Wed, 01 Jan 2098 00:00:00 GMT; Secure; HttpOnly; SameSite=Lax';
        final resp = Response<dynamic>(
          requestOptions: req,
          statusCode: 200,
          headers: Headers.fromMap({
            HttpHeaders.setCookieHeader: [header],
          }),
        );

        await manager.saveCookies(resp);
        expect(metrics.renameCalls, 1, reason: '首次主站根认证 Cookie 仅允许 1 次真实落盘');

        final saved = (await jar.readAllCookies()).singleWhere(
          (c) => c.name == '_t',
        );
        expect(saved.rawSetCookie, isNull, reason: '认证 Cookie 严格保持 rawSetCookie==null');

        // 重复同值响应：0 次真实底层落盘
        await manager.saveCookies(resp);
        expect(metrics.renameCalls, 1, reason: '重复相同认证 Cookie 必须 0 次落盘');
      });
    });

    test('Blocker #1: 真实托管 CookieJarService 下，子域与非根路径 _t 绝不覆写既有主站根 _t', () async {
      final jar = EnhancedPersistCookieJar(
        store: FileCookieStore(tempDir.path),
      );
      CookieJarService().setCookieJarForTesting(jar);
      final manager = AppCookieManager(jar, scheduleWebViewSync: (_, _) {});

      // 1. 先存入主站根 _t
      await manager.saveCookies(
        Response<dynamic>(
          requestOptions: RequestOptions(
            path: '/session',
            baseUrl: 'https://linux.do',
            method: 'POST',
          ),
          statusCode: 200,
          headers: Headers.fromMap({
            HttpHeaders.setCookieHeader: [
              '_t=main-root-winner; Path=/; Expires=Wed, 01 Jan 2098 00:00:00 GMT; Secure; HttpOnly',
            ],
          }),
        ),
      );

      // 2. 子域 host-only _t 到达
      await manager.saveCookies(
        Response<dynamic>(
          requestOptions: RequestOptions(
            path: '/oauth/callback',
            baseUrl: 'https://connect.linux.do',
            method: 'GET',
          ),
          statusCode: 200,
          headers: Headers.fromMap({
            HttpHeaders.setCookieHeader: [
              '_t=subdomain-polluter; Path=/; Expires=Wed, 01 Jan 2099 00:00:00 GMT; Secure; HttpOnly',
            ],
          }),
        ),
      );

      // 3. 主站非根路径 /session 的 _t 到达
      await manager.saveCookies(
        Response<dynamic>(
          requestOptions: RequestOptions(
            path: '/session/login',
            baseUrl: 'https://linux.do',
            method: 'POST',
          ),
          statusCode: 200,
          headers: Headers.fromMap({
            HttpHeaders.setCookieHeader: [
              '_t=scoped-path-polluter; Path=/session; Expires=Wed, 01 Jan 2099 00:00:00 GMT; Secure; HttpOnly',
            ],
          }),
        ),
      );

      // 4. 同 storageKey 的 Domain=linux.do; Path=/ 与 Domain=.linux.do; Path=/（低优先级 domain Cookie）
      //    无论来自主站还是子域，均绝不可覆盖既有高优先级主站根 host-only _t
      await manager.saveCookies(
        Response<dynamic>(
          requestOptions: RequestOptions(
            path: '/session',
            baseUrl: 'https://linux.do',
            method: 'POST',
          ),
          statusCode: 200,
          headers: Headers.fromMap({
            HttpHeaders.setCookieHeader: [
              '_t=domain-root-polluter; Domain=linux.do; Path=/; Expires=Wed, 01 Jan 2099 00:00:00 GMT; Secure; HttpOnly',
            ],
          }),
        ),
      );
      await manager.saveCookies(
        Response<dynamic>(
          requestOptions: RequestOptions(
            path: '/oauth/callback',
            baseUrl: 'https://connect.linux.do',
            method: 'GET',
          ),
          statusCode: 200,
          headers: Headers.fromMap({
            HttpHeaders.setCookieHeader: [
              '_t=dot-domain-polluter; Domain=.linux.do; Path=/; Expires=Wed, 01 Jan 2099 00:00:00 GMT; Secure; HttpOnly',
            ],
          }),
        ),
      );

      // 5. CookieJarService.setCookie 传入子域、非根路径或 Domain=linux.do 同样不得覆写主站根 _t
      await CookieJarService().setCookie(
        '_t',
        'setcookie-sub-polluter',
        url: 'https://connect.linux.do',
        expires: DateTime.utc(2099, 1, 1),
        trusted: true,
      );
      await CookieJarService().setCookie(
        '_t',
        'setcookie-path-polluter',
        url: 'https://linux.do/session',
        path: '/session',
        expires: DateTime.utc(2099, 1, 1),
        trusted: true,
      );
      await CookieJarService().setCookie(
        '_t',
        'setcookie-domain-polluter',
        url: 'https://linux.do',
        domain: 'linux.do',
        path: '/',
        expires: DateTime.utc(2099, 1, 1),
        trusted: true,
      );

      // 重开 jar 校验磁盘持久化最终胜者仍是主站根 _t 且 rawSetCookie == null
      final reopened = EnhancedPersistCookieJar(
        store: FileCookieStore(tempDir.path),
      );
      final tCookies = (await reopened.readAllCookies())
          .where((c) => c.name == '_t')
          .toList();
      expect(tCookies, hasLength(1));
      expect(tCookies.single.value, 'main-root-winner');
      expect(tCookies.single.normalizedDomain, 'linux.do');
      expect(tCookies.single.hostOnly, isTrue);
      expect(tCookies.single.path, '/');
      expect(tCookies.single.rawSetCookie, isNull);
    });

    test('Blocker #2: 托管 jar 删除持久 _t 写盘失败向上传播且可重试；同响应普通更新与认证删除一致落盘', () async {
      final metrics = _DiskIoMetrics();
      await _runWithDiskIoMetrics(metrics, () async {
        final jar = EnhancedPersistCookieJar(
          store: FileCookieStore(tempDir.path),
        );
        CookieJarService().setCookieJarForTesting(jar);
        final manager = AppCookieManager(jar, scheduleWebViewSync: (_, _) {});

        final req = RequestOptions(
          path: '/session',
          baseUrl: 'https://linux.do',
          method: 'DELETE',
        );
        // 先持久化写入 _t
        await manager.saveCookies(
          Response<dynamic>(
            requestOptions: req,
            statusCode: 200,
            headers: Headers.fromMap({
              HttpHeaders.setCookieHeader: [
                '_t=persisted-token; Path=/; Expires=Wed, 01 Jan 2098 00:00:00 GMT; Secure; HttpOnly',
              ],
            }),
          ),
        );

        // 1. 纯认证删除写盘失败必须向上传播，且 jar 缓存已回滚与磁盘一致
        final deleteOnlyResp = Response<dynamic>(
          requestOptions: req,
          statusCode: 200,
          headers: Headers.fromMap({
            HttpHeaders.setCookieHeader: [
              '_t=del; Path=/; Max-Age=0; Secure; HttpOnly',
            ],
          }),
        );
        metrics.failNextRename = true;
        await expectLater(
          manager.saveCookies(deleteOnlyResp),
          throwsA(isA<FileSystemException>()),
          reason: '托管 jar 删除认证 Cookie 写盘失败必须向上传播，不得被吞掉',
        );
        expect(
          (await jar.readAllCookies()).where((c) => c.name == '_t'),
          hasLength(1),
          reason: '写盘失败后内存缓存须回滚，仍可见磁盘上未删除的 _t',
        );

        // 2. 同一响应同时含普通 Cookie 更新与认证 Cookie 删除：
        // 注入第 2 次 rename（即认证删除那步）失败，验证异常传播且 _t 未被静默从缓存丢失
        final mixedResp = Response<dynamic>(
          requestOptions: req,
          statusCode: 200,
          headers: Headers.fromMap({
            HttpHeaders.setCookieHeader: [
              'theme=dark; Path=/; Expires=Wed, 01 Jan 2098 00:00:00 GMT; Secure',
              '_t=del; Path=/; Max-Age=0; Secure; HttpOnly',
            ],
          }),
        );
        metrics.failOnRenameAttempt = metrics.renameAttemptCount + 2;
        await expectLater(
          manager.saveCookies(mixedResp),
          throwsA(isA<FileSystemException>()),
          reason: '同响应中普通更新落盘后认证删除写盘失败同样必须向上传播',
        );
        expect(
          (await jar.readAllCookies()).where((c) => c.name == '_t'),
          hasLength(1),
          reason: '同响应删除失败回滚后，内存中仍保留磁盘上的 _t 以保证后续重试有效',
        );

        // 3. 重试同一混合响应应成功落盘且彻底删除 _t
        await manager.saveCookies(mixedResp);
      });

      // 重开 jar 确认 _t 已从磁盘彻底删除，同时普通 Cookie theme=dark 已一致落盘
      final reopened = EnhancedPersistCookieJar(
        store: FileCookieStore(tempDir.path),
      );
      final all = await reopened.readAllCookies();
      expect(all.where((c) => c.name == '_t'), isEmpty);
      expect(all.singleWhere((c) => c.name == 'theme').value, 'dark');
    });

    test('Blocker #2(b): 并发排队下删除 rename 失败绝不向后继普通写入暴露脏缓存，内存与磁盘均保留原 _t', () async {
      final metrics = _DiskIoMetrics();
      late EnhancedPersistCookieJar jar;
      await _runWithDiskIoMetrics(metrics, () async {
        jar = EnhancedPersistCookieJar(store: FileCookieStore(tempDir.path));
        CookieJarService().setCookieJarForTesting(jar);
        final manager = AppCookieManager(jar, scheduleWebViewSync: (_, _) {});

        final req = RequestOptions(
          path: '/session',
          baseUrl: 'https://linux.do',
          method: 'POST',
        );
        // 1. 先持久化写入 _t
        await manager.saveCookies(
          Response<dynamic>(
            requestOptions: req,
            statusCode: 200,
            headers: Headers.fromMap({
              HttpHeaders.setCookieHeader: [
                '_t=persisted-concurrent-token; Path=/; Expires=Wed, 01 Jan 2098 00:00:00 GMT; Secure; HttpOnly',
              ],
            }),
          ),
        );

        // 2. 挂起即将发生的删除 rename，并在临界区内排队另一普通 Cookie 写入
        final deleteRenameHeld = Completer<void>();
        final releaseDeleteRename = Completer<void>();
        metrics.holdNextRename = releaseDeleteRename;
        metrics.onRenameHeld = () {
          if (!deleteRenameHeld.isCompleted) deleteRenameHeld.complete();
        };
        metrics.failNextRename = true;

        final deleteFuture = manager.saveCookies(
          Response<dynamic>(
            requestOptions: req,
            statusCode: 200,
            headers: Headers.fromMap({
              HttpHeaders.setCookieHeader: [
                '_t=del; Path=/; Max-Age=0; Secure; HttpOnly',
              ],
            }),
          ),
        );
        await deleteRenameHeld.future;

        // 在删除仍持有 _serial 锁且尚未释放前，立刻并发排队另一普通 Cookie 写入
        final queuedNormalWrite = manager.saveCookies(
          Response<dynamic>(
            requestOptions: req,
            statusCode: 200,
            headers: Headers.fromMap({
              HttpHeaders.setCookieHeader: [
                'theme=oled; Path=/; Expires=Wed, 01 Jan 2098 00:00:00 GMT; Secure',
              ],
            }),
          ),
        );
        await Future<void>.delayed(Duration.zero);

        // 放行删除 rename（会抛出 FileSystemException），紧接着排队的普通写入执行落盘
        releaseDeleteRename.complete();
        await expectLater(deleteFuture, throwsA(isA<FileSystemException>()));
        await queuedNormalWrite;

        // 内存缓存必须仍完好保留原 _t，同时包含后继写入的 theme=oled
        final memCookies = await jar.readAllCookies();
        expect(
          memCookies.singleWhere((c) => c.name == '_t').value,
          'persisted-concurrent-token',
          reason: '删除写盘失败不得污染内存缓存',
        );
        expect(memCookies.singleWhere((c) => c.name == 'theme').value, 'oled');
      });

      // 重开 jar 校验磁盘：普通写入没有把缺失 _t 的脏缓存写回磁盘，原 _t 完好保留
      final reopened = EnhancedPersistCookieJar(
        store: FileCookieStore(tempDir.path),
      );
      final diskCookies = await reopened.readAllCookies();
      expect(
        diskCookies.singleWhere((c) => c.name == '_t').value,
        'persisted-concurrent-token',
        reason: '并发排队普通写入绝不能把未落盘的删除结果持久化覆盖原 _t',
      );
      expect(diskCookies.singleWhere((c) => c.name == 'theme').value, 'oled');
    });

    test('CanonicalCookie.storageKey 含特殊字符与 null/空串严格无碰撞且保持去重语义', () {
      CanonicalCookie make({
        required String name,
        String? domain,
        String path = '/',
        String? partitionKey,
        bool hostOnly = true,
      }) => CanonicalCookie(
        name: name,
        value: 'v',
        domain: domain,
        path: path,
        partitionKey: partitionKey,
        hostOnly: hostOnly,
      );

      expect(
        make(name: '_t', domain: '.linux.do', hostOnly: false).storageKey,
        make(name: '_t', domain: 'linux.do', hostOnly: true).storageKey,
      );
      expect(
        make(name: 'k', domain: null, hostOnly: false).storageKey,
        make(name: 'k', domain: '', hostOnly: false).storageKey,
      );
      expect(
        make(name: 'k', domain: 'a.com', partitionKey: null).storageKey,
        isNot(make(name: 'k', domain: 'a.com', partitionKey: '').storageKey),
      );
      expect(
        make(name: 'k', domain: 'a.com', path: '/').storageKey,
        isNot(make(name: 'k', domain: 'a.com', path: '').storageKey),
      );

      final distinctCookies = <CanonicalCookie>[
        make(name: 'a|b', domain: 'c', path: '/', partitionKey: null),
        make(name: 'a', domain: 'b|c', path: '/', partitionKey: null),
        make(name: 'a:b', domain: 'c:d', path: '/e:f', partitionKey: 'g:h'),
        make(name: 'a', domain: 'b:c:d', path: '/e:f', partitionKey: 'g:h'),
        make(name: '1:a|2:b', domain: 'c', path: '/', partitionKey: '-'),
        make(name: '1:a|2:b', domain: 'c', path: '/', partitionKey: null),
        make(name: 'a', domain: '1:b|1:/', path: 'c', partitionKey: null),
        make(name: 'a', domain: 'b', path: '/|1:c', partitionKey: null),
        make(name: '表情😀', domain: 'linux.do', path: '/中文|路径:1', partitionKey: 'pk|2:x'),
        make(name: '表情😀', domain: 'linux.do', path: '/中文|路径:1', partitionKey: 'pk|2:y'),
      ];
      expect(distinctCookies.map((c) => c.storageKey).toSet().length, distinctCookies.length);
    });
  });

  // =========================================================================
  // 4. P-P1-15: emojiGroupsProvider 后台 Isolate 编解码、摘要比对与写盘代次保护
  // =========================================================================
  group('P-P1-15 emojiGroupsProvider', () {
    late Directory tempDir;
    late _FakeEmojiDiscourse api;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('batch7_emoji_provider_');
      debugEmojiSnapshotDirectoryResolver = () async => tempDir;
      debugBeforeEmojiSnapshotCommit = null;
      api = _FakeEmojiDiscourse();
    });

    tearDown(() async {
      debugBeforeEmojiSnapshotCommit = null;
      debugEmojiSnapshotDirectoryResolver = null;
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    Map<String, dynamic> sampleRaw(String emojiName) => {
      'smileys': [
        {
          'name': emojiName,
          'url': '/images/emoji/$emojiName.png',
          'group': 'smileys',
          'search_aliases': ['happy'],
        },
      ],
    };

    test('命中快照先返旧数据；摘要一致时不重发、不重写；后台失败保留旧快照', () async {
      final initial = sampleRaw('smile');
      final snapshotFile = File('${tempDir.path}/emoji_groups_snapshot.json');
      await snapshotFile.writeAsString(jsonEncode(initial), flush: true);

      final fetchCompleter = Completer<Map<String, dynamic>>();
      api.onGetEmojisRaw = () => fetchCompleter.future;

      final container = ProviderContainer(
        overrides: [discourseServiceProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);

      final emitted = <Map<String, List<Emoji>>>[];
      final sub = container.listen<AsyncValue<Map<String, List<Emoji>>>>(
        emojiGroupsProvider,
        (_, next) {
          if (next.hasValue) emitted.add(next.requireValue);
        },
        fireImmediately: true,
      );
      addTearDown(sub.close);

      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(emitted, hasLength(1));
      expect(emitted.single['smileys']!.single.name, 'smile');

      await snapshotFile.delete();
      fetchCompleter.complete(sampleRaw('smile'));
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(emitted, hasLength(1));
      expect(await snapshotFile.exists(), isFalse);
    });

    test('Blocker #9: 阻塞旧写盘，刷新完成新写入后再放行旧写入，保留新值且零残留临时文件', () async {
      final snapshotFile = File('${tempDir.path}/emoji_groups_snapshot.json');
      await snapshotFile.writeAsString(
        jsonEncode(sampleRaw('seed_v0')),
        flush: true,
      );

      final oldCommitStarted = Completer<void>();
      final releaseOldCommit = Completer<void>();
      var callIdx = 0;
      api.onGetEmojisRaw = () async {
        callIdx++;
        return sampleRaw(callIdx == 1 ? 'stale_v1' : 'fresh_v2');
      };

      int? firstGen;
      debugBeforeEmojiSnapshotCommit = (gen) async {
        firstGen ??= gen;
        if (gen == firstGen) {
          if (!oldCommitStarted.isCompleted) oldCommitStarted.complete();
          await releaseOldCommit.future;
        }
      };

      final container = ProviderContainer(
        overrides: [discourseServiceProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      final keepAlive = container.listen(emojiGroupsProvider, (_, _) {});
      addTearDown(keepAlive.close);

      // 等待旧 provider 写完独立临时文件并阻塞在提交点前
      await oldCommitStarted.future;

      // 刷新 provider：新代次拉取 fresh_v2 并完成提交
      container.invalidate(emojiGroupsProvider);
      final expectedFreshDigest = computeEmojiSnapshotDigestForTest(
        jsonEncode(sampleRaw('fresh_v2')),
      );
      for (var i = 0; i < 40; i++) {
        if (await snapshotFile.exists() &&
            computeEmojiSnapshotDigestForTest(
                  await snapshotFile.readAsString(),
                ) ==
                expectedFreshDigest) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(
        computeEmojiSnapshotDigestForTest(await snapshotFile.readAsString()),
        expectedFreshDigest,
      );

      // 放行旧写入：必须因代次过期放弃 rename 并删除自身临时文件
      releaseOldCommit.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));

      expect(
        computeEmojiSnapshotDigestForTest(await snapshotFile.readAsString()),
        expectedFreshDigest,
        reason: '旧写入放行后绝不可覆盖新快照',
      );
      final leftoverTmps = tempDir
          .listSync()
          .where((e) => e.path.endsWith('.tmp'))
          .toList();
      expect(leftoverTmps, isEmpty, reason: '过期写盘临时文件必须彻底清理，零残留');
    });

    test('快照损坏回退网络并恢复落盘；Provider 提前释放安全退出', () async {
      final snapshotFile = File('${tempDir.path}/emoji_groups_snapshot.json');
      await snapshotFile.writeAsString('{broken json', flush: true);
      api.onGetEmojisRaw = () async => sampleRaw('recovered_emoji');

      final container = ProviderContainer(
        overrides: [discourseServiceProvider.overrideWithValue(api)],
      );
      addTearDown(container.dispose);
      final sub = container.listen(emojiGroupsProvider, (_, _) {});
      addTearDown(sub.close);

      final recovered = await container.read(emojiGroupsProvider.future);
      expect(recovered['smileys']!.single.name, 'recovered_emoji');

      final expectedDigest = computeEmojiSnapshotDigestForTest(
        jsonEncode(sampleRaw('recovered_emoji')),
      );
      for (var i = 0; i < 30; i++) {
        if (await snapshotFile.exists() &&
            computeEmojiSnapshotDigestForTest(
                  await snapshotFile.readAsString(),
                ) ==
                expectedDigest) {
          break;
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(
        computeEmojiSnapshotDigestForTest(await snapshotFile.readAsString()),
        expectedDigest,
      );

      // 提前释放不落盘
      await snapshotFile.delete();
      final pending = Completer<Map<String, dynamic>>();
      api.onGetEmojisRaw = () => pending.future;
      final c2 = ProviderContainer(
        overrides: [discourseServiceProvider.overrideWithValue(api)],
      );
      final s2 = c2.listen(emojiGroupsProvider, (_, _) {});
      await Future<void>.delayed(const Duration(milliseconds: 30));
      s2.close();
      c2.dispose();
      pending.complete(sampleRaw('late_emoji'));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(await snapshotFile.exists(), isFalse);
    });
  });

  // =========================================================================
  // 5. P-P2-2: HtmlToMarkdown 预编译正则、O(n) _trimUnwanted 与占位符边界
  // =========================================================================
  group('P-P2-2 HtmlToMarkdown', () {
    test('_trimUnwanted 在全部边界与畸形标签下与旧实现 100% 字节级一致', () {
      const cases = <String>[
        '',
        'plain text   with   spaces',
        '<html><body><p>a</p>   \n\r  <p>b&nbsp;&nbsp;\u00A0c</p></body></html>',
        '<p>   <p>   <p>   <p>',
        '<p>\t\t<span>  \t </span>   <div></div>',
        '< <p>   <q>',
        '<p>   < <q>   <r>',
        '<p>  <>  <q>',
        '<a  <b>   <c>',
        '<p>  <<q>  <r>',
        '<p>  <a   <b',
        '<p>中文😀🚀</p>    <p>第二段\u3000\u3000</p>   <span>尾</span>',
        '<div><span>a</span>   text   <span>b</span></div>',
        '<ul>   <li>  <p>one</p>  </li>   <li>  <p>two</p>  </li>   </ul>',
      ];

      for (final input in cases) {
        expect(
          HtmlToMarkdown.trimUnwantedForTest(input),
          _legacyTrimUnwanted(input),
          reason: '输入不匹配: $input',
        );
      }
    });

    test('Blocker #8: 占位符还原精准处理 _01、_1/_10、重复字面标记与代码内引用后续标记', () {
      // 1. 正文含前导零 DISCOURSE_PLACEHOLDER_01 不被误改
      expect(
        HtmlToMarkdown.convert(
          '<p>DISCOURSE_PLACEHOLDER_01 <code>A</code> <code>B</code></p>',
        ),
        'DISCOURSE_PLACEHOLDER_01 `A` `B`',
      );

      // 2. _1 与 _10 边界（含 11 个代码块与正文字面 DISCOURSE_PLACEHOLDER_10）
      final codes = [for (var i = 1; i <= 11; i++) '<code>C$i</code>'].join(' ');
      final md10 = HtmlToMarkdown.convert(
        '<p>DISCOURSE_PLACEHOLDER_10 $codes DISCOURSE_PLACEHOLDER_1</p>',
      );
      expect(
        md10,
        'DISCOURSE_PLACEHOLDER_10 '
        '${[for (var i = 1; i <= 11; i++) '`C$i`'].join(' ')} '
        'DISCOURSE_PLACEHOLDER_1',
      );

      // 3. 正文含重复字面标记
      expect(
        HtmlToMarkdown.convert(
          '<p>DISCOURSE_PLACEHOLDER_1 DISCOURSE_PLACEHOLDER_1 <code>code</code></p>',
        ),
        'DISCOURSE_PLACEHOLDER_1 DISCOURSE_PLACEHOLDER_1 `code`',
      );

      // 4. 代码块内容里引用后续占位符标记不被二次替换
      expect(
        HtmlToMarkdown.convert(
          '<p><code>DISCOURSE_PLACEHOLDER_2</code> <code>SECOND</code></p>',
        ),
        '`DISCOURSE_PLACEHOLDER_2` `SECOND`',
      );

      // 5. HTML 实体解码后撞上经典占位符（DISCOURSE&#95;PLACEHOLDER_1_）与跨标签拼接
      expect(
        HtmlToMarkdown.convert(
          '<p>DISCOURSE&#95;PLACEHOLDER_1_ <code>A</code></p>',
        ),
        'DISCOURSE_PLACEHOLDER_1_ `A`',
      );
      expect(
        HtmlToMarkdown.convert(
          '<p>DISCOURSE_<span>PLACEHOLDER_1_</span> <code>A</code></p>',
        ),
        'DISCOURSE_PLACEHOLDER_1_ `A`',
      );

      // 6. 实体解码与跨标签拼接撞上内部哨兵字符（\uE000）及无 <code> 字面哨兵保留
      expect(
        HtmlToMarkdown.convert('<p>&#xE000;P0; <code>A</code></p>'),
        '\uE000P0; `A`',
      );
      expect(
        HtmlToMarkdown.convert('<p>&#xE000;<span>P0;</span> <code>A</code></p>'),
        '\uE000P0; `A`',
      );
      expect(
        HtmlToMarkdown.convert('<p><code>\uE000P1;</code> <code>REAL</code></p>'),
        '`\uE000P1;` `REAL`',
      );
      expect(
        HtmlToMarkdown.convert('<p>plain &#xE000; text</p>'),
        'plain \uE000 text',
      );

      // 7. 原文含伪造 data-fdcode 属性与大量多候选前缀文本（零试盐循环，精确无损对照）
      final manyPrefixes = [
        for (var i = 1; i <= 50; i++) 'DISCOURSE_PLACEHOLDER_${i}_',
      ].join(' ');
      expect(
        HtmlToMarkdown.convert(
          '<p>$manyPrefixes <code data-fdcode="0">REAL</code></p>',
        ),
        '$manyPrefixes `REAL`',
      );
      expect(
        HtmlToMarkdown.convert(
          '<p>before <code data-fdcode="0">A</code> after <code data-fdcode="0">',
        ),
        'before `A` after',
      );

      // 8. 属性值中字面 <code> 不得被误改，与真实 <code> 元素共存时各自精确还原
      expect(
        HtmlToMarkdown.convert(
          '<p><img src="/i" alt=\'<code>A</code>\'> <code>B</code></p>',
        ),
        '![<code>A</code>](/i) `B`',
      );
      expect(
        HtmlToMarkdown.convert(
          '<p><img src="/i" alt="<code>A</code>" title="<code>T</code>"> '
          '<code>B</code></p>',
        ),
        '![<code>A</code>](/i "<code>T</code>") `B`',
      );

      // 9. 超长 data-fdcode... 前缀与大量真实代码块共存：零 O(n²) 膨胀、精确线性输出
      final hugeAttrLike = 'data-fdcode${'x' * 10000}';
      final manyCodeHtml = StringBuffer('<p>$hugeAttrLike ');
      final expectedCodes = StringBuffer('$hugeAttrLike ');
      for (var i = 0; i < 200; i++) {
        if (i > 0) {
          manyCodeHtml.write(' ');
          expectedCodes.write(' ');
        }
        manyCodeHtml.write('<code>v_$i</code>');
        expectedCodes.write('`v_$i`');
      }
      manyCodeHtml.write('</p>');
      final watch = Stopwatch()..start();
      final manyMd = HtmlToMarkdown.convert(manyCodeHtml.toString());
      watch.stop();
      expect(manyMd, expectedCodes.toString());
      expect(watch.elapsedMilliseconds, lessThan(500));
    });

    test('convert 完整覆盖代码块、嵌套列表、链接、表格、引用与大文本线性耗时', () {
      const html = '''
      <body>
        <h2>标题 🚀</h2>
        <p>段落 <strong>加粗</strong> 与 <a href="https://linux.do">链接</a>。</p>
        <pre><code>\nconst x = 1 &lt; 2 &amp;&amp; 3 &gt; 2;\n</code></pre>
        <ol start="3">
          <li>第一项</li>
          <li>第二项</li>
          <li>第三项</li>
        </ol>
        <blockquote><p>引用正文</p></blockquote>
        <table>
          <thead><tr><th>列A</th><th>列B</th></tr></thead>
          <tbody><tr><td>值1</td><td>值2</td></tr></tbody>
        </table>
      </body>
      ''';

      final md = HtmlToMarkdown.convert(html);
      expect(md, contains('## 标题 🚀'));
      expect(md, contains('**加粗**'));
      expect(md, contains('[链接](https://linux.do)'));
      expect(md, contains('```\nconst x = 1 < 2 && 3 > 2;\n```'));
      expect(md, contains('3. 第一项'));
      expect(md, contains('4. 第二项'));
      expect(md, contains('5. 第三项'));
      expect(md, contains('> 引用正文'));
      expect(md, contains('|列A|列B|'));
      expect(md, contains('| --- | --- |'));

      final largeHtml = List.generate(
        5000,
        (i) => '<p class="line-$i">段落内容 $i</p>    \n   ',
      ).join();
      final watch = Stopwatch()..start();
      final result = HtmlToMarkdown.trimUnwantedForTest(largeHtml);
      watch.stop();
      expect(result, isNot(contains('</p>  <p')));
      expect(watch.elapsedMilliseconds, lessThan(500));
    });
  });

  // =========================================================================
  // 6. P-P2-5: S3MultipartUpload 有限并发流水线、跨片唯一字节校验与单次取消注册
  // =========================================================================
  group('P-P2-5 S3MultipartUpload 有限并发流水线', () {
    /// 生成跨片绝对唯一且随字节偏移变化的确定性测试数据（消除 256B 周期重复）。
    Future<({Directory dir, File file, Uint8List bytes})> createTempFile(
      int size,
      int partSize,
    ) async {
      final dir = await Directory.systemTemp.createTemp('batch7_s3_mp_');
      final file = File('${dir.path}/payload.bin');
      final bytes = Uint8List(size);
      for (var i = 0; i < size; i++) {
        final partIndex = i ~/ partSize;
        final offsetInPart = i % partSize;
        bytes[i] =
            ((offsetInPart * 31) ^ (i >> 8) ^ (partIndex * 53 + 17)) & 0xFF;
      }
      await file.writeAsBytes(bytes, flush: true);
      return (dir: dir, file: file, bytes: bytes);
    }

    test('Blocker #10: 跨片唯一字节逐片对齐源文件切片、并发度 3、乱序完成升序提交与进度单调', () async {
      const partSize = 1024;
      const totalSize = partSize * 5 + 333; // 6 片跨 2 批
      final fixture = await createTempFile(totalSize, partSize);
      addTearDown(() => fixture.dir.delete(recursive: true));

      // 先验证测试夹具自身前 5 片彼此两两互异，确保任何错片读取都会被立即抓出
      final distinctParts = <String>{};
      for (var n = 0; n < 5; n++) {
        distinctParts.add(
          base64Encode(
            fixture.bytes.sublist(n * partSize, (n + 1) * partSize),
          ),
        );
      }
      expect(distinctParts.length, 5, reason: '夹具各分片内容必须互不相同');

      final receivedByPart = <int, Uint8List>{};
      List<dynamic>? submittedParts;
      var activePuts = 0;
      var peakConcurrency = 0;
      var part2Attempt = 0;
      final progressEvents = <UploadProgress>[];

      final control = Dio(BaseOptions(baseUrl: 'https://forum.test'));
      addTearDown(control.close);
      control.httpClientAdapter = _MultipartFakeAdapter((o, _, _) async {
        if (o.path.contains('create-multipart')) {
          return _jsonResponse({
            'external_upload_identifier': 'ext-1',
            'unique_identifier': 'uniq-1',
          });
        }
        if (o.path.contains('batch-presign-multipart-parts')) {
          final nums = List<int>.from(o.data['part_numbers'] as List);
          return _jsonResponse({
            'presigned_urls': {
              for (final n in nums) '$n': 'https://storage.test/part/$n',
            },
          });
        }
        if (o.path.contains('complete-multipart')) {
          submittedParts = List<dynamic>.from(o.data['parts'] as List);
          return _jsonResponse({'id': 99, 'url': '/uploads/payload.bin'});
        }
        return _jsonResponse({'success': true});
      });

      final storage = Dio();
      storage.httpClientAdapter = _MultipartFakeAdapter((o, stream, _) async {
        final partNumber = int.parse(o.uri.pathSegments.last);
        activePuts++;
        if (activePuts > peakConcurrency) peakConcurrency = activePuts;
        try {
          final builder = BytesBuilder(copy: false);
          await for (final chunk in stream!) {
            builder.add(chunk);
          }
          final data = builder.takeBytes();
          await Future<void>.delayed(
            Duration(milliseconds: (7 - partNumber) * 15),
          );
          if (partNumber == 2 && ++part2Attempt == 1) {
            return ResponseBody.fromString('', 503);
          }
          receivedByPart[partNumber] = data;
          return ResponseBody.fromString(
            '',
            200,
            headers: {
              'etag': ['"etag-$partNumber"'],
            },
          );
        } finally {
          activePuts--;
        }
      });

      final uploader = S3MultipartUpload(
        control,
        storage: storage,
        maxConcurrency: 3,
        partSizeOverride: partSize,
      );
      final result = await uploader.upload(
        fixture.file,
        'payload.bin',
        onProgress: progressEvents.add,
      );

      expect(result['id'], 99);
      expect(peakConcurrency, 3);
      expect(receivedByPart.length, 6);

      // 逐片精确比对源文件对应偏移切片
      for (var n = 1; n <= 6; n++) {
        final start = (n - 1) * partSize;
        final end = (start + partSize).clamp(0, totalSize);
        expect(
          receivedByPart[n],
          orderedEquals(fixture.bytes.sublist(start, end)),
          reason: '分片 $n 字节必须与源文件 [$start, $end) 完全一致',
        );
      }

      expect(submittedParts, [
        for (var n = 1; n <= 6; n++) {'part_number': n, 'etag': '"etag-$n"'},
      ]);

      final uploadingSent = progressEvents
          .where((e) => e.phase == UploadPhase.uploading)
          .map((e) => e.sentBytes)
          .toList();
      expect(uploadingSent, isNotEmpty);
      expect(uploadingSent.last, totalSize);
      for (var i = 1; i < uploadingSent.length; i++) {
        expect(uploadingSent[i], greaterThanOrEqualTo(uploadingSent[i - 1]));
      }
      expect(progressEvents.last.phase, UploadPhase.processing);
    });

    test('任意单片失败立即中止其余在途分片与待发分片并释放句柄', () async {
      const partSize = 512;
      const totalSize = partSize * 5;
      final fixture = await createTempFile(totalSize, partSize);
      addTearDown(() => fixture.dir.delete(recursive: true));

      final actions = <String>[];
      final startedParts = <int>[];
      final cancelledSiblingParts = <int>[];
      final allThreeStarted = Completer<void>();

      final control = Dio(BaseOptions(baseUrl: 'https://forum.test'));
      addTearDown(control.close);
      control.httpClientAdapter = _MultipartFakeAdapter((o, _, _) async {
        actions.add(o.path);
        if (o.path.contains('create-multipart')) {
          return _jsonResponse({
            'external_upload_identifier': 'ext-fail',
            'unique_identifier': 'uniq-fail',
          });
        }
        if (o.path.contains('batch-presign')) {
          final nums = List<int>.from(o.data['part_numbers'] as List);
          return _jsonResponse({
            'presigned_urls': {
              for (final n in nums) '$n': 'https://storage.test/part/$n',
            },
          });
        }
        return _jsonResponse({'success': true});
      });

      final storage = Dio();
      storage.httpClientAdapter = _MultipartFakeAdapter((
        o,
        stream,
        cancelFuture,
      ) async {
        final partNumber = int.parse(o.uri.pathSegments.last);
        startedParts.add(partNumber);
        await stream!.drain<void>();
        if (startedParts.length == 3 && !allThreeStarted.isCompleted) {
          allThreeStarted.complete();
        }
        await allThreeStarted.future;

        if (partNumber == 2) {
          return ResponseBody.fromString('forbidden', 403);
        }

        final never = Completer<ResponseBody>();
        unawaited(
          cancelFuture?.then((_) => cancelledSiblingParts.add(partNumber)),
        );
        return never.future;
      });

      final uploader = S3MultipartUpload(
        control,
        storage: storage,
        maxConcurrency: 3,
        partSizeOverride: partSize,
      );

      await expectLater(
        uploader.upload(fixture.file, 'payload.bin'),
        throwsA(
          isA<DioException>().having(
            (e) => e.response?.statusCode,
            'statusCode',
            403,
          ),
        ),
      );

      expect(cancelledSiblingParts, unorderedEquals([1, 3]));
      expect(startedParts, unorderedEquals([1, 2, 3]));
      expect(actions.last, '/uploads/abort-multipart.json');
      expect(actions, isNot(contains('/uploads/complete-multipart.json')));

      await fixture.file.delete();
      expect(await fixture.file.exists(), isFalse);
    });

    test('外部 CancelToken 跨多批次取消时立即中止当前活跃批次全部分片并清理', () async {
      const partSize = 512;
      const totalSize = partSize * 8; // 第 1 批 1..5 完成，第 2 批 6..8 并发时取消
      final fixture = await createTempFile(totalSize, partSize);
      addTearDown(() => fixture.dir.delete(recursive: true));

      final token = CancelToken();
      final actions = <String>[];
      final batch2Started = <int>[];
      final batch2Cancelled = <int>[];
      final allBatch2Started = Completer<void>();

      final control = Dio(BaseOptions(baseUrl: 'https://forum.test'));
      addTearDown(control.close);
      control.httpClientAdapter = _MultipartFakeAdapter((o, _, _) async {
        actions.add(o.path);
        if (o.path.contains('create-multipart')) {
          return _jsonResponse({
            'external_upload_identifier': 'ext-cancel',
            'unique_identifier': 'uniq-cancel',
          });
        }
        if (o.path.contains('batch-presign')) {
          final nums = List<int>.from(o.data['part_numbers'] as List);
          return _jsonResponse({
            'presigned_urls': {
              for (final n in nums) '$n': 'https://storage.test/part/$n',
            },
          });
        }
        return _jsonResponse({'success': true});
      });

      final storage = Dio();
      storage.httpClientAdapter = _MultipartFakeAdapter((
        o,
        stream,
        cancelFuture,
      ) async {
        final partNumber = int.parse(o.uri.pathSegments.last);
        await stream!.drain<void>();
        if (partNumber <= 5) {
          return ResponseBody.fromString(
            '',
            200,
            headers: {
              'etag': ['"etag-$partNumber"'],
            },
          );
        }
        batch2Started.add(partNumber);
        if (batch2Started.length == 3 && !allBatch2Started.isCompleted) {
          allBatch2Started.complete();
        }
        final never = Completer<ResponseBody>();
        unawaited(
          cancelFuture?.then((_) => batch2Cancelled.add(partNumber)),
        );
        return never.future;
      });

      final uploader = S3MultipartUpload(
        control,
        storage: storage,
        maxConcurrency: 3,
        partSizeOverride: partSize,
      );

      final uploadFuture = uploader.upload(
        fixture.file,
        'payload.bin',
        cancelToken: token,
      );
      await allBatch2Started.future;
      token.cancel('第 2 批中途取消');

      await expectLater(
        uploadFuture,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(batch2Cancelled, unorderedEquals([6, 7, 8]));
      expect(actions.last, '/uploads/abort-multipart.json');
      expect(actions, isNot(contains('/uploads/complete-multipart.json')));
    });
  });
}
