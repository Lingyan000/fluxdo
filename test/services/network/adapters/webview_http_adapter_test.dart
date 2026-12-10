import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/constants.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/services/network/adapters/webview_http_adapter.dart';
import 'package:fluxdo/services/network/adapters/webview_operation_guard.dart';
import 'package:fluxdo/services/network/cookie/cookie_full_info.dart';
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';
import 'package:fluxdo/services/network/cookie/raw_cookie_writer.dart';
import 'package:fluxdo/services/network/cookie/session_cookie_sentinel.dart';
import 'package:fluxdo/services/network/cookie/webview_cookie_priming.dart';
import 'package:fluxdo/services/network/webview/shared_browser_resource.dart';
import 'package:fluxdo/services/network/webview/site_webview_runtime.dart';
import 'package:fluxdo/services/preloaded_html_parser.dart';

import '../../../support/cookie_sync_fakes.dart';

void main() {
  for (final immutable in [false, true]) {
    test('字符串日志映射可安全追加耗时和布尔字段 immutable=$immutable', () {
      final original = immutable
          ? Map<String, String>.unmodifiable({'uploadTraceId': 'upload-test'})
          : <String, String>{'uploadTraceId': 'upload-test'};
      final options = RequestOptions(
        path: '/uploads/create-multipart.json',
        extra: {'_networkLogFields': original},
      );
      WebViewHttpAdapter.setNetworkLogField(options, 'webViewTotalMs', 547);
      WebViewHttpAdapter.setNetworkLogField(
        options,
        'webViewBinaryStream',
        true,
      );
      expect(options.extra['_networkLogFields'], {
        'uploadTraceId': 'upload-test',
        'webViewTotalMs': 547,
        'webViewBinaryStream': true,
      });
      expect(original, {'uploadTraceId': 'upload-test'});
    });
  }

  group('WebViewHttpAdapter.resolveFetchCacheMode', () {
    RequestOptions buildOptions(String method, {Map<String, dynamic>? extra}) {
      return RequestOptions(
        path: '/latest.json',
        baseUrl: 'https://linux.do',
        method: method,
        extra: extra ?? <String, dynamic>{},
      );
    }

    test('GET 请求默认禁用浏览器缓存', () {
      final options = buildOptions('GET');

      expect(
        WebViewHttpAdapter.resolveFetchCacheMode(options),
        WebViewHttpAdapter.defaultApiFetchCacheMode,
      );
    });

    test('HEAD 请求默认禁用浏览器缓存', () {
      final options = buildOptions('HEAD');

      expect(
        WebViewHttpAdapter.resolveFetchCacheMode(options),
        WebViewHttpAdapter.defaultApiFetchCacheMode,
      );
    });

    test('非 GET/HEAD 请求默认不设置 cache 模式', () {
      final options = buildOptions('POST');

      expect(WebViewHttpAdapter.resolveFetchCacheMode(options), isNull);
    });

    test('支持通过 extra 覆盖 fetch cache 模式', () {
      final options = buildOptions(
        'GET',
        extra: {WebViewHttpAdapter.fetchCacheModeExtraKey: 'reload'},
      );

      expect(WebViewHttpAdapter.resolveFetchCacheMode(options), 'reload');
    });

    test('不支持的 cache 模式会回退到默认策略', () {
      final options = buildOptions(
        'GET',
        extra: {WebViewHttpAdapter.fetchCacheModeExtraKey: 'invalid-mode'},
      );

      expect(
        WebViewHttpAdapter.resolveFetchCacheMode(options),
        WebViewHttpAdapter.defaultApiFetchCacheMode,
      );
    });
  });

  group('WebViewHttpAdapter 浏览器安全请求头过滤', () {
    test('过滤 Sec-Fetch-*、Sec-CH-UA* 与 Upgrade-Insecure-Requests，保留常规头', () {
      final safe = WebViewHttpAdapter.buildBrowserSafeHeadersForTesting({
        'Accept':
            'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9',
        'User-Agent': 'Mozilla/5.0',
        'Sec-Fetch-Dest': 'document',
        'Sec-Fetch-Mode': 'navigate',
        'Sec-Fetch-Site': 'none',
        'Sec-Fetch-User': '?1',
        'Sec-CH-UA': '"Chromium";v="114"',
        'Upgrade-Insecure-Requests': '1',
        'X-Requested-With': 'XMLHttpRequest',
      });

      expect(safe.keys, containsAll(['Accept', 'Accept-Language', 'X-Requested-With']));
      expect(safe.keys, isNot(contains('User-Agent')));
      expect(safe.keys, isNot(contains('Sec-Fetch-Dest')));
      expect(safe.keys, isNot(contains('Sec-Fetch-Mode')));
      expect(safe.keys, isNot(contains('Sec-Fetch-Site')));
      expect(safe.keys, isNot(contains('Sec-Fetch-User')));
      expect(safe.keys, isNot(contains('Sec-CH-UA')));
      expect(safe.keys, isNot(contains('Upgrade-Insecure-Requests')));
    });
  });

  group('WebViewHttpAdapter.trustsWebViewSessionFromResponse', () {
    RequestOptions htmlOptions() => RequestOptions(
      path: '/',
      baseUrl: 'https://linux.do',
      extra: {
        WebViewHttpAdapter.resourceKindExtraKey:
            WebViewHttpAdapter.resourceKindHtml,
      },
    );

    test('首页 HTML 包含非空 currentUser（新版 script 与旧版属性）时信任会话回写', () {
      const modernHtml =
          '<script type="application/json" id="data-preloaded">'
          '{"currentUser":"{\\"id\\":42,\\"username\\":\\"alice\\"}",'
          '"siteSettings":"{\\"title\\":\\"FluxDO\\"}"}</script>';
      const legacyHtml =
          '<div id="data-preloaded" data-preloaded="{&quot;currentUser&quot;:'
          '&quot;{\\&quot;id\\&quot;:42}&quot;}"></div>';

      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          htmlOptions(),
          200,
          const {},
          bodyContent: modernHtml,
        ),
        isTrue,
      );
      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          htmlOptions(),
          200,
          const {},
          bodyContent: legacyHtml,
        ),
        isTrue,
      );
    });

    test('匿名首页、空 currentUser、登出头或非 2xx/3xx 响应不信任会话回写', () {
      const anonHtml =
          '<script id="data-preloaded">{"siteSettings":"{}"}</script>';
      const nullUserHtml =
          '<script id="data-preloaded">{"currentUser":null}</script>';
      const emptyUserHtml =
          '<script id="data-preloaded">{"currentUser":"{}"}</script>';
      const loggedInHtml =
          '<script id="data-preloaded">'
          '{"currentUser":"{\\"id\\":42}"}</script>';

      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          htmlOptions(),
          200,
          const {},
          bodyContent: anonHtml,
        ),
        isFalse,
      );
      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          htmlOptions(),
          200,
          const {},
          bodyContent: nullUserHtml,
        ),
        isFalse,
      );
      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          htmlOptions(),
          200,
          const {},
          bodyContent: emptyUserHtml,
        ),
        isFalse,
      );
      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          htmlOptions(),
          200,
          const {
            'discourse-logged-out': ['1'],
          },
          bodyContent: loggedInHtml,
        ),
        isFalse,
      );
      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          htmlOptions(),
          403,
          const {},
          bodyContent: loggedInHtml,
        ),
        isFalse,
      );
      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          RequestOptions(path: '/latest.json', baseUrl: 'https://linux.do'),
          200,
          const {},
          bodyContent: loggedInHtml,
        ),
        isFalse,
      );
    });

    test('首页 HTML 提取兼容等号空格、大写闭合、单引号旧属性及正文注释字面量，并忽略 HTML 注释和 data-id 假节点', () {
      const spacedUpperScript =
          '<SCRIPT type="application/json" id = \'data-preloaded\'>'
          '{"currentUser":"{\\"id\\":42}","note":"<!-- not a comment -->"}'
          '</SCRIPT>';
      const singleQuotedLegacy =
          "<div data-preloaded = '{&quot;currentUser&quot;:&quot;{\\&quot;id\\&quot;:42}&quot;}'></div>";
      const commentedOutScript =
          '<!-- <script id="data-preloaded">{"currentUser":"{\\"id\\":42}"}</script> -->'
          '<script id="data-preloaded">{"siteSettings":"{}"}</script>';
      const fakeDataIdScript =
          '<script data-id="data-preloaded">{"currentUser":"{\\"id\\":42}"}</script>';

      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          htmlOptions(),
          200,
          const {},
          bodyContent: spacedUpperScript,
        ),
        isTrue,
      );
      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          htmlOptions(),
          200,
          const {},
          bodyContent: singleQuotedLegacy,
        ),
        isTrue,
      );
      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          htmlOptions(),
          200,
          const {},
          bodyContent: commentedOutScript,
        ),
        isFalse,
      );
      expect(
        WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
          htmlOptions(),
          200,
          const {},
          bodyContent: fakeDataIdScript,
        ),
        isFalse,
      );
    });

    test('忽略其他属性值内或 textarea 中的伪造 data-preloaded，正常提取后续真实节点', () {
      const htmlWithAttrAndTextarea =
          '<script data-example=\'id="data-preloaded"\'>console.log(1)</script>'
          '<textarea><script id="data-preloaded">{"fake":true}</script></textarea>'
          '<div title=\'data-preloaded="{}"\'></div>'
          '<script id="data-preloaded" type="application/json">'
          '{"currentUser":"{\\"id\\":99}","site":"{\\"categories\\":[]}",'
          '"siteSettings":"{\\"title\\":\\"FluxDO\\"}"}</script>';

      final parsed = PreloadedHtmlParser.parseHtml(htmlWithAttrAndTextarea);
      expect(parsed, isNotNull);
      expect(PreloadedHtmlParser.hasCurrentUser(parsed), isTrue);
      expect((parsed!['currentUser'] as Map)['id'], 99);
      expect((parsed['siteSettings'] as Map)['title'], 'FluxDO');
    });

    test('忽略 iframe / noembed / noframes / 嵌套 template 中的示例脚本，不误判登录态', () {
      const htmlWithInactiveContainers =
          '<iframe><script id="data-preloaded">{"currentUser":"{\\"id\\":1}"}</script></iframe>'
          '<noembed><script id="data-preloaded">{"currentUser":"{\\"id\\":2}"}</script></noembed>'
          '<noframes><script id="data-preloaded">{"currentUser":"{\\"id\\":3}"}</script></noframes>'
          '<template><template>inner</template>'
          '<script id="data-preloaded">{"currentUser":"{\\"id\\":4}"}</script></template>'
          '<script id="data-preloaded" type="application/json">'
          '{"siteSettings":"{\\"title\\":\\"Anon\\"}"}</script>';

      final parsed = PreloadedHtmlParser.parseHtml(htmlWithInactiveContainers);
      expect(parsed, isNotNull);
      expect(PreloadedHtmlParser.hasCurrentUser(parsed), isFalse);
      expect((parsed!['siteSettings'] as Map)['title'], 'Anon');
    });

    test('主站 HTML 独占请求派发脚本挂起或清理挂起时，取消释放租约且排队请求在新实例继续完成', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final memJar = MemoryJar();
      final memWriter = MemoryWriter();
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      priming.replaceDependenciesForTest(
        jar: memJar,
        writer: memWriter,
        sentinel: sentinel,
      );
      sentinel.replaceDependenciesForTest(jar: memJar, writer: memWriter);
      addTearDown(() async {
        await sentinel.drain();
        priming.resetForTest();
        sentinel.resetForTest();
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
      });

      final runtime = _HungCleanupRuntime()..hangNextDispatch = true;
      final adapter = WebViewHttpAdapter(runtime: runtime)
        ..cleanupTimeout = const Duration(milliseconds: 50);
      addTearDown(() => adapter.close(force: true));

      final cancelToken = CancelToken();
      final homeOptions = RequestOptions(
        path: AppConstants.baseUrl,
        cancelToken: cancelToken,
        extra: {
          WebViewHttpAdapter.resourceKindExtraKey:
              WebViewHttpAdapter.resourceKindHtml,
        },
      );
      final first = adapter.fetch(
        homeOptions,
        null,
        cancelToken.whenCancel.then<void>((_) {}),
      );
      final firstError = expectLater(first, throwsA(isA<DioException>()));
      await runtime.firstDispatchEntered.future;

      // 首页持有独占租约，此时排入第二个同站请求，确认处于真实排队状态。
      final second = adapter.fetch(
        RequestOptions(path: '${AppConstants.baseUrl}/latest.json'),
        null,
        null,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(runtime.pool.activeCount, 1);
      expect(runtime.pool.waitingCount, 1);

      // 同时挂起清理回调并取消首页请求：脚本派发应被取消唤醒、清理超时后
      // 仅淘汰旧实例（failWaiters: false），排队中的第二个请求在新实例完成。
      runtime.controller.hangCleanup = true;
      cancelToken.cancel('timeout');
      await firstError;

      await runtime.secondDispatchEntered.future.timeout(
        const Duration(seconds: 2),
      );
      expect(runtime.creations, 2);
      runtime.respond('req_2', 'ok-on-rebuilt-instance');
      final response = await second;
      expect(
        await utf8.decodeStream(response.stream),
        'ok-on-rebuilt-instance',
      );
      expect(runtime.pool.activeCount, 0);
    });

    test('HTML 解析器跳过 noscript 备用节点，选中后续活动 data-preloaded 节点', () {
      const html =
          '<html><body>'
          '<noscript><script id="data-preloaded" type="application/json">'
          '{"siteSettings":"{\\"title\\":\\"FallbackNoScript\\"}"}'
          '</script></noscript>'
          '<script id="data-preloaded" type="application/json">'
          '{"siteSettings":"{\\"title\\":\\"ActiveScript\\"}"}'
          '</script>'
          '</body></html>';
      final parsed = PreloadedHtmlParser.parseHtml(html);
      expect(parsed, isNotNull);
      expect(
        (parsed!['siteSettings'] as Map<String, dynamic>)['title'],
        'ActiveScript',
      );
    });

    test('首页已派发 fetch 且响应头轮换 Cookie 后正文未返回时取消，阻断后续 prime 覆写新值', () async {
      final memJar = MemoryJar()..cookies = [token('old_jar_token')];
      final memWriter = MemoryWriter()
        ..cookies = [info(token('old_jar_token'))];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.replaceDependenciesForTest(
        writer: memWriter,
        jar: memJar,
        sentinel: sentinel,
      );
      sentinel.replaceDependenciesForTest(writer: memWriter, jar: memJar);
      addTearDown(() {
        priming.resetForTest();
        sentinel.resetForTest();
        priming.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
          sentinel: SessionCookieSentinel.instance,
        );
        sentinel.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
        );
      });

      final runtime = _HungCleanupRuntime();
      final adapter = WebViewHttpAdapter(runtime: runtime);
      addTearDown(() => adapter.close(force: true));

      final cancelToken = CancelToken();
      final homeOptions = RequestOptions(
        path: '${AppConstants.baseUrl}/',
        cancelToken: cancelToken,
        extra: {
          WebViewHttpAdapter.resourceKindExtraKey:
              WebViewHttpAdapter.resourceKindHtml,
        },
      );
      final homeFuture = adapter.fetch(
        homeOptions,
        null,
        cancelToken.whenCancel.then<void>((_) {}),
      );
      final homeError = expectLater(homeFuture, throwsA(isA<DioException>()));
      await runtime.firstDispatchEntered.future;

      // 模拟响应头已落地把浏览器 _t 轮换为新值，而 response.text() 仍在流式读取中。
      memWriter.cookies = [info(token('rotated_browser_token'))];

      // 首页仍在回写窗口内时，外部原生响应触发的 scheduleSyncFromJar 也不得
      // 把 Jar 旧 _t 回灌覆盖浏览器新值。
      sentinel.scheduleSyncFromJar(AppConstants.baseUrl, const ['_t']);
      await sentinel.drain();
      expect(
        memWriter.cookies.where((c) => c.name == '_t').map((c) => c.value),
        ['rotated_browser_token'],
      );

      // 此时取消首页请求：必须在释放屏障前阻断正向认证同步。
      cancelToken.cancel('user_canceled_mid_body');
      await homeError;
      expect(priming.isAuthForwardSyncBlocked, isTrue);

      // 后续普通请求触发 prime('/latest')，浏览器内的新 _t 不得被 Jar 旧值覆写。
      await priming.prime('${AppConstants.baseUrl}/latest');
      expect(
        memWriter.cookies.where((c) => c.name == '_t').map((c) => c.value),
        ['rotated_browser_token'],
      );
    });

    test('正向阻断生效且浏览器含两个同名 _t 变体时，普通请求的 prime + sweepAll 不会用 Jar 旧值覆盖', () async {
      final memJar = MemoryJar()..cookies = [token('old_jar_token')];
      final memWriter = MemoryWriter()
        ..cookies = [
          info(token('old_jar_token')),
          CookieFullInfo(
            name: '_t',
            value: 'rotated_new_token',
            domain: '.linux.do',
            path: '/',
            isSecure: true,
            isHttpOnly: true,
          ),
        ];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.replaceDependenciesForTest(
        writer: memWriter,
        jar: memJar,
        sentinel: sentinel,
      );
      sentinel.replaceDependenciesForTest(writer: memWriter, jar: memJar);
      addTearDown(() {
        priming.resetForTest();
        sentinel.resetForTest();
        priming.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
          sentinel: SessionCookieSentinel.instance,
        );
        sentinel.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
        );
      });

      priming.blockAuthForwardSyncUntilBackSynced(AuthSession().generation);

      final runtime = _HungCleanupRuntime();
      final adapter = WebViewHttpAdapter(runtime: runtime);
      addTearDown(() => adapter.close(force: true));

      final nextReq = adapter.fetch(
        RequestOptions(path: '${AppConstants.baseUrl}/latest.json'),
        null,
        null,
      );
      await runtime.firstDispatchEntered.future;

      // 普通请求已经过 prime() 与 sweepAll() 准备阶段，浏览器中新值仍完整保留。
      expect(
        memWriter.cookies.where((c) => c.name == '_t').map((c) => c.value),
        contains('rotated_new_token'),
      );
      runtime.respond('req_1', '{"ok":true}');
      await nextReq;
    });

    test('Cookie 预热原生写回调挂起时取消首页，独占租约立即释放且后续排队请求可继续完成', () async {
      final memJar = MemoryJar()..cookies = [token('jar_token')];
      final holdWrite = Completer<void>();
      final memWriter = MemoryWriter()
        ..cookies = []
        ..holdWrite = holdWrite;
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.replaceDependenciesForTest(
        writer: memWriter,
        jar: memJar,
        sentinel: sentinel,
      );
      sentinel.replaceDependenciesForTest(writer: memWriter, jar: memJar);
      addTearDown(() {
        if (!holdWrite.isCompleted) holdWrite.complete();
        priming.resetForTest();
        sentinel.resetForTest();
        priming.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
          sentinel: SessionCookieSentinel.instance,
        );
        sentinel.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
        );
      });

      final runtime = _HungCleanupRuntime();
      final adapter = WebViewHttpAdapter(runtime: runtime);
      addTearDown(() => adapter.close(force: true));

      final cancelToken = CancelToken();
      final homeOptions = RequestOptions(
        path: '${AppConstants.baseUrl}/',
        cancelToken: cancelToken,
        extra: {
          WebViewHttpAdapter.resourceKindExtraKey:
              WebViewHttpAdapter.resourceKindHtml,
        },
      );
      final homeFuture = adapter.fetch(
        homeOptions,
        null,
        cancelToken.whenCancel.then<void>((_) {}),
      );
      final homeError = expectLater(
        homeFuture,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            '取消类型',
            DioExceptionType.cancel,
          ),
        ),
      );
      await memWriter.writeStarted.future;

      // 首页此时持有独占租约且卡在原生 Cookie 写回调；排入一个默认 Cookie 模式的同源请求。
      final second = adapter.fetch(
        RequestOptions(path: '${AppConstants.baseUrl}/latest.json'),
        null,
        null,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(runtime.pool.activeCount, 1);
      expect(runtime.pool.waitingCount, 1);

      // 不放行挂起的原生写回调，直接取消首页：独占租约与同源预热任务及锁必须立即释放，
      // 默认 Cookie 模式的同源后续请求直接完成预热并派发成功。
      cancelToken.cancel('priming_hung');
      await homeError;
      await runtime.secondDispatchEntered.future.timeout(
        const Duration(seconds: 2),
      );
      runtime.respond('req_2', 'ok-after-priming-cancel');
      final response = await second;
      expect(
        await utf8.decodeStream(response.stream),
        'ok-after-priming-cancel',
      );
      expect(runtime.pool.activeCount, 0);

      // 若此前被放弃的旧写回调迟到落地并写回旧值，而 Jar 已更新到新值，
      // 迟到写入后应自动触发对齐恢复到最新 Jar 值。
      memJar.cookies = [token('newer_jar_token')];
      holdWrite.complete();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      await sentinel.drain();
      expect(
        memWriter.cookies.where((c) => c.name == '_t').map((c) => c.value),
        ['newer_jar_token'],
      );
    });

    test('取消第一次首页后挂起的旧认证写会被下一次首页回写窗口排空，不得跨过轮换窗口覆盖新 _t', () async {
      final memJar = MemoryJar()..cookies = [token('old_jar_token')];
      final holdWrite = Completer<void>();
      final memWriter = MemoryWriter()
        ..cookies = []
        ..holdWrite = holdWrite;
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.replaceDependenciesForTest(
        writer: memWriter,
        jar: memJar,
        sentinel: sentinel,
      );
      sentinel.replaceDependenciesForTest(writer: memWriter, jar: memJar);
      addTearDown(() {
        if (!holdWrite.isCompleted) holdWrite.complete();
        priming.resetForTest();
        sentinel.resetForTest();
        priming.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
          sentinel: SessionCookieSentinel.instance,
        );
        sentinel.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
        );
      });

      final runtime = _HungCleanupRuntime();
      final adapter = WebViewHttpAdapter(runtime: runtime);
      addTearDown(() => adapter.close(force: true));

      final cancel1 = CancelToken();
      final home1 = adapter.fetch(
        RequestOptions(
          path: '${AppConstants.baseUrl}/',
          cancelToken: cancel1,
          extra: {
            WebViewHttpAdapter.resourceKindExtraKey:
                WebViewHttpAdapter.resourceKindHtml,
          },
        ),
        null,
        cancel1.whenCancel.then<void>((_) {}),
      );
      final home1Err = expectLater(home1, throwsA(isA<DioException>()));
      await memWriter.writeStarted.future;

      // 取消第一次首页，但旧原生写仍未落地；随后 Jar 已更新为新凭据。
      cancel1.cancel('cancel_home_1');
      await home1Err;
      memJar.cookies = [token('new_jar_token')];

      // 发起第二次首页请求：必须先排空第一次尚未落地的旧认证写，再执行预热对齐到
      // 最新 Jar 凭据，然后才派发 fetch。
      final home2 = adapter.fetch(
        RequestOptions(
          path: '${AppConstants.baseUrl}/',
          extra: {
            WebViewHttpAdapter.resourceKindExtraKey:
                WebViewHttpAdapter.resourceKindHtml,
          },
        ),
        null,
        null,
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(runtime.started, isEmpty);

      // 放行旧原生写，第二次首页在旧写落地后再完成预热并派发 fetch：
      // 派发瞬间浏览器已持有最新 new_jar_token，而非被旧写覆盖回 old_jar_token。
      holdWrite.complete();
      await runtime.secondDispatchEntered.future.timeout(
        const Duration(seconds: 2),
      );
      expect(
        memWriter.cookies.where((c) => c.name == '_t').map((c) => c.value),
        ['new_jar_token'],
      );
      memWriter.cookies = [info(token('rotated_v2'))];
      runtime.respond('req_2', '<html>ok</html>');
      await home2;
      expect(
        memWriter.cookies.where((c) => c.name == '_t').map((c) => c.value),
        ['rotated_v2'],
      );
    });

    test('双变体预热原生删除回调挂起时取消首页，立即释放同名锁且后续默认 Cookie 同源请求正常派发', () async {
      final memJar = MemoryJar()..cookies = [token('jar_token')];
      final holdDelete = Completer<void>();
      final memWriter = MemoryWriter()
        ..cookies = [
          info(token('stale_1')),
          CookieFullInfo(
            name: '_t',
            value: 'stale_2',
            domain: '.linux.do',
            path: '/',
            isSecure: true,
            isHttpOnly: true,
          ),
        ]
        ..holdDelete = holdDelete;
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.replaceDependenciesForTest(
        writer: memWriter,
        jar: memJar,
        sentinel: sentinel,
      );
      sentinel.replaceDependenciesForTest(writer: memWriter, jar: memJar);
      addTearDown(() {
        if (!holdDelete.isCompleted) holdDelete.complete();
        priming.resetForTest();
        sentinel.resetForTest();
        priming.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
          sentinel: SessionCookieSentinel.instance,
        );
        sentinel.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
        );
      });

      final runtime = _HungCleanupRuntime();
      final adapter = WebViewHttpAdapter(runtime: runtime);
      addTearDown(() => adapter.close(force: true));

      final cancelToken = CancelToken();
      final homeFuture = adapter.fetch(
        RequestOptions(
          path: '${AppConstants.baseUrl}/',
          cancelToken: cancelToken,
          extra: {
            WebViewHttpAdapter.resourceKindExtraKey:
                WebViewHttpAdapter.resourceKindHtml,
          },
        ),
        null,
        cancelToken.whenCancel.then<void>((_) {}),
      );
      final homeError = expectLater(homeFuture, throwsA(isA<DioException>()));
      await memWriter.deleteStarted.future;

      final second = adapter.fetch(
        RequestOptions(path: '${AppConstants.baseUrl}/latest.json'),
        null,
        null,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(runtime.pool.activeCount, 1);
      expect(runtime.pool.waitingCount, 1);

      // 不放行挂起的原生删除回调，取消首页后独占租约与 _t 同名锁必须立即释放。
      cancelToken.cancel('delete_hung');
      await homeError;
      await runtime.secondDispatchEntered.future.timeout(
        const Duration(seconds: 2),
      );
      runtime.respond('req_2', 'ok-after-delete-cancel');
      final response = await second;
      expect(
        await utf8.decodeStream(response.stream),
        'ok-after-delete-cancel',
      );
      expect(runtime.pool.activeCount, 0);
    });

    test('WebViewOperationGuard.dispose() 释放错误对象后仍保留 isStopped 状态', () {
      final guard = WebViewOperationGuard(
        timeout: const Duration(seconds: 5),
        timeoutError: StateError('timeout'),
        cancelError: StateError('cancel'),
      );
      expect(guard.isStopped, isFalse);
      guard.stop(StateError('stopped'));
      expect(guard.isStopped, isTrue);
      guard.dispose();
      expect(guard.isStopped, isTrue);
    });

    test('共享存储清理挂起时取消首页立即释放同名锁，且 drain 超时不卡死登出并在迟到写后纠正', () async {
      final holdClearShared = Completer<void>();
      final memJar = MemoryJar()..cookies = [token('old_session_token')];
      final memWriter = _HoldClearSharedWriter(holdClearShared: holdClearShared)
        ..cookies = [];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      sentinel.drainTimeout = const Duration(milliseconds: 50);
      priming.replaceDependenciesForTest(
        writer: memWriter,
        jar: memJar,
        sentinel: sentinel,
      );
      sentinel.replaceDependenciesForTest(writer: memWriter, jar: memJar);
      addTearDown(() {
        if (!holdClearShared.isCompleted) holdClearShared.complete();
        priming.resetForTest();
        sentinel.resetForTest();
        priming.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
          sentinel: SessionCookieSentinel.instance,
        );
        sentinel.replaceDependenciesForTest(
          writer: RawCookieWriter.instance,
          jar: CookieJarService(),
        );
      });

      final runtime = _HungCleanupRuntime();
      final adapter = WebViewHttpAdapter(runtime: runtime);
      addTearDown(() => adapter.close(force: true));

      final cancelToken = CancelToken();
      final home = adapter.fetch(
        RequestOptions(
          path: '${AppConstants.baseUrl}/',
          cancelToken: cancelToken,
          extra: {
            WebViewHttpAdapter.resourceKindExtraKey:
                WebViewHttpAdapter.resourceKindHtml,
          },
        ),
        null,
        cancelToken.whenCancel.then<void>((_) {}),
      );
      final homeErr = expectLater(home, throwsA(isA<DioException>()));
      await memWriter.clearSharedStarted.future;

      final second = adapter.fetch(
        RequestOptions(path: '${AppConstants.baseUrl}/latest.json'),
        null,
        null,
      );
      await Future<void>.delayed(const Duration(milliseconds: 10));
      cancelToken.cancel('clear_shared_hung');
      await homeErr;

      // 放开后续请求不需要等旧 clearSharedAuthCookieCopies 返回即可取得锁并派发。
      await runtime.secondDispatchEntered.future.timeout(
        const Duration(seconds: 2),
      );
      runtime.respond('req_2', 'ok-after-clear-shared-cancel');
      final response = await second;
      expect(
        await utf8.decodeStream(response.stream),
        'ok-after-clear-shared-cancel',
      );

      // 模拟登出：即使未返回的原生写仍在 _inFlightAuthWrites，drain() 也在上限内返回不卡死。
      final holdWrite = Completer<void>();
      memWriter.holdWrite = holdWrite;
      memWriter.cookies = [];
      final cancelWrite = CancelToken();
      final hungPrime = priming.prime(
        '${AppConstants.baseUrl}/drain-test',
        cancelFuture: cancelWrite.whenCancel.then<void>((_) {}),
      );
      final hungPrimeErr = expectLater(
        hungPrime,
        throwsA(isA<WebViewPrimingCancelledException>()),
      );
      await memWriter.writeStarted.future;
      cancelWrite.cancel('logout_before_write');
      await hungPrimeErr;

      AuthSession().advance();
      memJar.cookies = [];
      await sentinel.drain().timeout(const Duration(milliseconds: 500));

      // 若旧会话写回调随后迟到落地，Sentinel 自动按当前空 Jar 清理残留旧 _t。
      holdWrite.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      await sentinel.drain();
      expect(memWriter.cookies.where((c) => c.name == '_t'), isEmpty);
    });
  });
}

class _HungCleanupRuntime implements SiteWebViewRuntime {
  _HungCleanupRuntime() {
    pool = SharedBrowserResource<SiteWebView>(
      create: () async {
        creations++;
        controller = _HungCleanupController(this);
        return SiteWebView()..controller = controller;
      },
      destroy: (_) async {},
    );
  }

  late _HungCleanupController controller;
  late final SharedBrowserResource<SiteWebView> pool;
  final callbacks = <String, void Function(String)>{};
  final started = <String>[];
  final _interrupted = Completer<void>();
  final firstDispatchEntered = Completer<void>();
  final secondDispatchEntered = Completer<void>();
  bool hangNextDispatch = false;
  int creations = 0;
  int _id = 0;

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

  void respond(String id, String body) => callbacks[id]?.call(
    jsonEncode({
      'ok': true,
      'status': 200,
      'body': body,
      'headers': <String, String>{},
    }),
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HungCleanupController implements InAppWebViewController {
  _HungCleanupController(this.runtime);

  final _HungCleanupRuntime runtime;
  bool hangCleanup = false;

  @override
  Future<dynamic> evaluateJavascript({
    required String source,
    ContentWorld? contentWorld,
  }) async {
    final request = RegExp(r'const requestId = "(req_\d+)"').firstMatch(source);
    if (request != null) {
      final id = request.group(1)!;
      runtime.started.add(id);
      if (id == 'req_1' && !runtime.firstDispatchEntered.isCompleted) {
        runtime.firstDispatchEntered.complete();
        if (runtime.hangNextDispatch) {
          runtime.hangNextDispatch = false;
          return Completer<dynamic>().future;
        }
      }
      if (id == 'req_2' && !runtime.secondDispatchEntered.isCompleted) {
        runtime.secondDispatchEntered.complete();
      }
      return null;
    }
    if (hangCleanup &&
        (source.contains('__fluxdoAbortFetch') ||
            source.contains('__fluxdoDiscardRequestBody'))) {
      return Completer<dynamic>().future;
    }
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _HoldClearSharedWriter extends MemoryWriter {
  _HoldClearSharedWriter({required this.holdClearShared});

  Completer<void>? holdClearShared;
  final clearSharedStarted = Completer<void>();

  @override
  Future<void> clearSharedAuthCookieCopies(
    String url,
    Iterable<String> names,
  ) async {
    if (!clearSharedStarted.isCompleted) clearSharedStarted.complete();
    final wait = holdClearShared;
    holdClearShared = null;
    await wait?.future;
  }
}
