import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:flutter/services.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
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

import '../../../support/browser_test_platform.dart';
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
      addTearDown(() async {
        if (!holdWrite.isCompleted) holdWrite.complete();
        await sentinel.drain();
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
      addTearDown(() async {
        if (!holdWrite.isCompleted) holdWrite.complete();
        await sentinel.drain();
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
      addTearDown(() async {
        if (!holdDelete.isCompleted) holdDelete.complete();
        await sentinel.drain();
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
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.drainTimeout = const Duration(milliseconds: 50);
      priming.replaceDependenciesForTest(
        writer: memWriter,
        jar: memJar,
        sentinel: sentinel,
      );
      sentinel.replaceDependenciesForTest(writer: memWriter, jar: memJar);
      addTearDown(() async {
        if (!holdClearShared.isCompleted) holdClearShared.complete();
        await sentinel.drain();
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

    test('后台写回调在 drain 超时后、写超时前迟到落地仍触发自愈清理旧 _t', () async {
      final jar = MemoryJar();
      final writer = MemoryWriter();
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.drainTimeout = const Duration(milliseconds: 60);
      sentinel.writeTimeout = const Duration(seconds: 5);
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      final finish = writer.holdWrite = Completer<void>();
      sentinel.scheduleSyncFromJar(origin, ['_t']);
      await writer.writeStarted.future;

      AuthSession().advance();
      await sentinel.cancelAllSweeps();
      jar.cookies.clear();
      await sentinel.drain();
      writer.cookies.clear();

      // 迟到写在 writeTimeout(5s) 之前完成，应立即触发当前空会话的补偿清理。
      finish.complete();
      await sentinel.drain();
      expect(writer.cookies, isEmpty);
    });

    test('旧会话被放弃的删除回调在新会话同步成功后迟到落地，自动恢复新会话 _t', () async {
      final jar = MemoryJar();
      final writer = MemoryWriter()
        ..cookies = [info(token('a')), info(token('b'))];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.drainTimeout = const Duration(milliseconds: 60);
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      final finish = writer.holdDelete = Completer<void>();
      final cancel = Completer<void>();
      final initial = sentinel.syncFromJar(
        origin,
        '_t',
        cancelFuture: cancel.future,
      );
      await writer.deleteStarted.future;
      cancel.complete();
      expect((await initial).status, SweepStatus.cancelled);

      AuthSession().advance();
      await sentinel.cancelAllSweeps();
      jar.cookies.clear();
      await sentinel.drain();
      writer.cookies.clear();

      AuthSession().advance();
      jar.cookies = [token('current', version: 2)];
      expect(
        (await sentinel.syncFromJar(origin, '_t')).status,
        SweepStatus.swept,
      );
      expect(writer.cookies.single.value, 'current');

      finish.complete();
      await sentinel.drain();
      expect(writer.cookies.length, 1);
      expect(writer.cookies.single.value, 'current');
    });

    test('无取消信号的普通 prime 在共享存储清理挂起时按 writeTimeout 超时释放且被追踪', () async {
      final holdClearShared = Completer<void>();
      final jar = MemoryJar();
      final writer = _HoldClearSharedWriter(holdClearShared: holdClearShared);
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.writeTimeout = const Duration(milliseconds: 80);
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() {
        if (!holdClearShared.isCompleted) holdClearShared.complete();
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      var settled = 0;
      Future<void> observe(Future<void> task) async {
        try {
          await task;
        } catch (_) {
        } finally {
          settled++;
        }
      }

      final first = observe(priming.prime(origin));
      await writer.clearSharedStarted.future;
      final second = observe(priming.prime(origin));

      expect(sentinel.inFlightAuthWriteFutures.length, 1);
      await Future<void>.delayed(const Duration(milliseconds: 180));
      expect(settled, 2);
      expect(sentinel.inFlightAuthWriteFutures.length, 1);

      // 释放后续普通 prime 不再被挂起的旧任务阻塞。
      await priming.prime(origin);
      expect(writer.cookies.single.value, jar.cookies.single.value);

      holdClearShared.complete();
      await Future.wait([first, second]);
      await sentinel.drain();
      expect(sentinel.inFlightAuthWriteFutures, isEmpty);
    });

    test('首页进入回写窗口前若有已排队的后台认证同步，退出窗口重预热后返回最新 _t', () async {
      final jar = _DeferredFinalReadJar();
      final writer = MemoryWriter()..cookies = [info(jar.cookies.single)];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        if (!jar.release.isCompleted) jar.release.complete();
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      final window = priming.primeAndEnterAuthBackSyncWindow(origin);
      await jar.sampled.future;
      jar.cookies = [token('next', version: 2)];
      sentinel.scheduleSyncFromJar(origin, ['_t']);
      jar.release.complete();

      final release = await window;
      try {
        expect(writer.cookies.single.value, 'next');
      } finally {
        release();
      }
    });

    test('首页复用共享 prime 结束瞬间有新 Jar 更新排队同步时，进入窗口后仍与最新 Jar 一致', () async {
      final jar = MemoryJar();
      final writer = MemoryWriter()..cookies = [info(jar.cookies.single)];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      final unblock = writer.holdRead = Completer<void>();
      final ordinary = priming.prime(origin).then((_) {
        jar.cookies = [token('next', version: 2)];
        sentinel.scheduleSyncFromJar(origin, ['_t']);
      });
      await writer.readStarted.future;
      final home = priming.primeAndEnterAuthBackSyncWindow(origin);
      unblock.complete();
      await ordinary;

      final release = await home;
      try {
        expect(writer.cookies.single.value, 'next');
      } finally {
        release();
      }
    });

    test('首页进入回写窗口前有已排队的显式删除时，退出窗口重放删除并使 WebView 与空 Jar 一致', () async {
      final jar = _DeferredFinalReadJar();
      final writer = MemoryWriter()..cookies = [info(jar.cookies.single)];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        if (!jar.release.isCompleted) jar.release.complete();
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      final window = priming.primeAndEnterAuthBackSyncWindow(origin);
      await jar.sampled.future;
      // 模拟原生响应显式清空 _t 并排队同步删除。
      jar.cookies = [];
      sentinel.scheduleSyncFromJar(origin, ['_t']);
      jar.release.complete();

      final release = await window;
      try {
        expect(writer.cookies, isEmpty);
        expect(writer.deletes, greaterThanOrEqualTo(1));
      } finally {
        release();
      }
    });

    test('旧 sweep(delete) 与 sweepAll 去重分支的迟到删除在新会话同步后落地，均自动恢复新会话 _forum_session', () async {
      CanonicalCookie forumSession(String value) => CanonicalCookie(
        name: '_forum_session',
        value: value,
        domain: 'linux.do',
        path: '/',
        hostOnly: true,
        secure: true,
        httpOnly: true,
      );

      for (final mode in ['explicit-delete', 'sweep-all-dedup']) {
        final jar = MemoryJar()..cookies = [];
        final writer = MemoryWriter()
          ..cookies = mode == 'explicit-delete'
              ? [info(forumSession('old_session'))]
              : [
                  info(forumSession('old_a')),
                  CookieFullInfo(
                    name: '_forum_session',
                    value: 'old_b',
                    domain: '.linux.do',
                    path: '/',
                  ),
                ];
        final priming = WebViewCookiePriming.instance;
        final sentinel = SessionCookieSentinel.instance;
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.drainTimeout = const Duration(milliseconds: 60);
        sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
        priming.replaceDependenciesForTest(
          jar: jar,
          writer: writer,
          sentinel: sentinel,
        );
        addTearDown(() async {
          priming.resetForTest();
          sentinel.resetForTest();
          sentinel.replaceDependenciesForTest(
            jar: CookieJarService(),
            writer: RawCookieWriter.instance,
          );
          priming.replaceDependenciesForTest(
            jar: CookieJarService(),
            writer: RawCookieWriter.instance,
            sentinel: SessionCookieSentinel.instance,
          );
        });

        final finish = writer.holdDelete = Completer<void>();
        final oldOp = mode == 'explicit-delete'
            ? sentinel.sweep(
                origin,
                '_forum_session',
                intent: SweepIntent.delete,
                force: true,
              )
            : sentinel.sweepAll(origin);
        await writer.deleteStarted.future;

        AuthSession().advance();
        await sentinel.cancelAllSweeps();
        jar.cookies.clear();
        await sentinel.drain();
        writer.cookies.clear();

        AuthSession().advance();
        jar.cookies = [forumSession('new_session_$mode')];
        expect(
          (await sentinel.syncFromJar(origin, '_forum_session')).status,
          SweepStatus.swept,
        );
        expect(writer.cookies.single.value, 'new_session_$mode');

        finish.complete();
        await oldOp;
        await sentinel.drain();
        expect(
          writer.cookies.map((c) => c.value).toList(),
          ['new_session_$mode'],
          reason: 'mode=$mode should restore current _forum_session',
        );
      }
    });

    test('已完成的同步不累积会话取消监听器', () async {
      final jar = MemoryJar();
      final writer = MemoryWriter()..cookies = [info(jar.cookies.single)];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() {
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      for (var i = 0; i < 100; i++) {
        final result = await sentinel.syncFromJar(origin, '_t');
        expect(result.status, SweepStatus.noop);
      }
      await sentinel.drain();
      expect(sentinel.activeCancelListenerCountForTest, 0);
    });

    test('首页请求在重放已排队显式删除期间被取消时，显式删除仍独立完成且下一次首页看到空 WebView', () async {
      final jar = _DeferredFinalReadJar();
      final writer = MemoryWriter()..cookies = [info(jar.cookies.single)];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        if (!jar.release.isCompleted) jar.release.complete();
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      final cancelHome1 = Completer<void>();
      final home1 = priming.primeAndEnterAuthBackSyncWindow(
        origin,
        cancelFuture: cancelHome1.future,
      );
      final home1Err = expectLater(
        home1,
        throwsA(isA<WebViewPrimingCancelledException>()),
      );
      await jar.sampled.future;

      // 显式清空 _t 并排队删除，随后挂住删除操作并在重放期间取消第一次首页请求。
      jar.cookies = [];
      sentinel.scheduleSyncFromJar(origin, ['_t']);
      final holdDelete = writer.holdDelete = Completer<void>();
      jar.release.complete();

      await writer.deleteStarted.future;
      cancelHome1.complete();
      await home1Err;

      // 放行后台独立删除后，第二次首页进入窗口时应看到已清空的 WebView。
      holdDelete.complete();
      final releaseHome2 = await priming.primeAndEnterAuthBackSyncWindow(
        origin,
      );
      try {
        expect(writer.cookies, isEmpty);
        expect(writer.deletes, greaterThanOrEqualTo(1));
      } finally {
        releaseHome2();
      }
    });

    test('同会话内慢速 sweep(delete) 与 sweepAll 去重写入超过 writeTimeout 仍保持正确语义不反悔', () async {
      CanonicalCookie forumSession(String value) => CanonicalCookie(
        name: '_forum_session',
        value: value,
        domain: 'linux.do',
        path: '/',
        hostOnly: true,
        secure: true,
        httpOnly: true,
      );

      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      addTearDown(() async {
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      // 1. 显式删除：Jar 仍有旧值，但删除超过 writeTimeout 后成功返回，不得被补偿写回。
      {
        final jar = MemoryJar()..cookies = [forumSession('jar_old')];
        final writer = MemoryWriter()..cookies = [info(forumSession('jar_old'))];
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.writeTimeout = const Duration(milliseconds: 60);
        sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
        priming.replaceDependenciesForTest(
          jar: jar,
          writer: writer,
          sentinel: sentinel,
        );

        final holdDelete = writer.holdDelete = Completer<void>();
        final deleting = sentinel.sweep(
          origin,
          '_forum_session',
          intent: SweepIntent.delete,
          force: true,
        );
        await writer.deleteStarted.future;
        await Future<void>.delayed(const Duration(milliseconds: 100));
        holdDelete.complete();

        expect((await deleting).status, SweepStatus.swept);
        await sentinel.drain();
        expect(writer.cookies, isEmpty);
        expect(writer.writes, 0);
      }

      // 2. 去重写入：Jar 为空、WebView 选出 winner，写入超过 writeTimeout 后成功返回，两端均保留 winner。
      {
        final jar = _WritableMemoryJar()..cookies = [];
        final writer = MemoryWriter()
          ..cookies = [
            info(forumSession('winner_long_value')),
            CookieFullInfo(
              name: '_forum_session',
              value: 'short',
              domain: '.linux.do',
              path: '/',
            ),
          ];
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.writeTimeout = const Duration(milliseconds: 60);
        sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
        priming.replaceDependenciesForTest(
          jar: jar,
          writer: writer,
          sentinel: sentinel,
        );

        final holdWrite = writer.holdWrite = Completer<void>();
        final sweeping = sentinel.sweepAll(origin);
        await writer.writeStarted.future;
        await Future<void>.delayed(const Duration(milliseconds: 100));
        holdWrite.complete();

        final results = await sweeping;
        expect(results.single.status, SweepStatus.swept);
        await sentinel.drain();
        expect(writer.cookies.single.value, 'winner_long_value');
        expect(
          (await jar.getCanonicalCookie('_forum_session'))?.value,
          'winner_long_value',
        );
      }
    });

    test('去重写入后的最终 countCookiesByName 等待期间切换会话，旧任务不覆写新 Jar', () async {
      CanonicalCookie themeCookie(String value) => CanonicalCookie(
        name: 'theme',
        value: value,
        domain: 'linux.do',
        path: '/',
        hostOnly: true,
        secure: true,
        httpOnly: false,
      );

      final jar = _WritableMemoryJar()..cookies = [];
      final writer = _SecondCountHoldWriter()
        ..cookies = [
          info(themeCookie('earlier-theme-longer')),
          CookieFullInfo(
            name: 'theme',
            value: 'old',
            domain: '.linux.do',
            path: '/',
          ),
        ];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        if (!writer.releaseSecondCount.isCompleted) {
          writer.releaseSecondCount.complete();
        }
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      final sweeping = sentinel.sweep(origin, 'theme', force: true);
      await writer.secondCountStarted.future;

      // 切换会话并更新两端的 theme，随后放行旧计数读回。
      AuthSession().advance();
      await sentinel.cancelAllSweeps();
      jar.cookies = [themeCookie('current-theme')];
      writer.cookies = [info(themeCookie('current-theme'))];
      writer.releaseSecondCount.complete();

      expect((await sweeping).status, SweepStatus.cancelled);
      expect(jar.setCookieCalls, 0);
      expect((await jar.getCanonicalCookie('theme'))?.value, 'current-theme');
      expect(writer.cookies.single.value, 'current-theme');
    });

    test('首页重放被窗口拦截的显式删除失败时拒绝继续，不放行仍携带旧 _t 的 WebView', () async {
      final jar = _DeferredFinalReadJar();
      final writer = MemoryWriter()
        ..cookies = [info(jar.cookies.single)]
        ..acceptDeletes = false;
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        if (!jar.release.isCompleted) jar.release.complete();
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      final window = priming.primeAndEnterAuthBackSyncWindow(origin);
      await jar.sampled.future;
      jar.cookies = [];
      sentinel.scheduleSyncFromJar(origin, ['_t']);
      jar.release.complete();

      await expectLater(window, throwsA(isA<WebViewPrimingException>()));
      expect(writer.cookies.length, 1);
      expect(writer.deletes, greaterThanOrEqualTo(1));

      // 并发排队其他认证 Cookie（如 _forum_session）不得掩盖 _t 的删除失败。
      sentinel.scheduleSyncFromJar(origin, ['_forum_session']);
      await expectLater(
        priming.primeAndEnterAuthBackSyncWindow(origin),
        throwsA(isA<WebViewPrimingException>()),
      );
      expect(writer.cookies.length, 1);

      // 存储恢复接受删除后，再次重试首页会继续补删先前失败的 _t 并成功进入窗口。
      writer.acceptDeletes = true;
      final deletesBeforeRetry = writer.deletes;
      final releaseAfterRetry = await priming.primeAndEnterAuthBackSyncWindow(
        origin,
      );
      try {
        expect(writer.deletes, greaterThan(deletesBeforeRetry));
        expect(writer.cookies, isEmpty);
      } finally {
        releaseAfterRetry();
      }
    });

    test('最终 Jar 读取挂起时取消首页立即响应取消，不被 Jar Future 阻塞', () async {
      final jar = _DeferredFinalReadJar();
      final writer = MemoryWriter()..cookies = [info(jar.cookies.single)];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        if (!jar.release.isCompleted) jar.release.complete();
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      final cancelHome = Completer<void>();
      final home = priming.primeAndEnterAuthBackSyncWindow(
        origin,
        cancelFuture: cancelHome.future,
      );
      final homeErr = expectLater(
        home,
        throwsA(isA<WebViewPrimingCancelledException>()),
      );
      await jar.sampled.future;

      cancelHome.complete();
      await homeErr.timeout(const Duration(milliseconds: 100));
    });

    test('同名认证 Cookie 合并排队两个路径且首路径读取期间进入首页窗口时，两路径删除均不遗漏', () async {
      final jar = MemoryJar()..cookies = [];
      final writer = _HoldFirstPathReadWriter(targetUrl: '$origin/one')
        ..cookies = [
          CookieFullInfo(
            name: '_t',
            value: 'scoped_two_old',
            domain: 'linux.do',
            path: '/two',
            isSecure: true,
            isHttpOnly: true,
          ),
        ];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        if (!writer.releaseTargetRead.isCompleted) {
          writer.releaseTargetRead.complete();
        }
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      sentinel.scheduleSyncFromJar('$origin/one', ['_t']);
      sentinel.scheduleSyncFromJar('$origin/two', ['_t']);
      await writer.targetReadStarted.future;

      final homeWindow = priming.primeAndEnterAuthBackSyncWindow(origin);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      writer.releaseTargetRead.complete();

      final release = await homeWindow;
      try {
        expect(writer.cookies, isEmpty);
        expect(writer.deletes, greaterThanOrEqualTo(1));
        expect(writer.readUrls, contains('$origin/two'));
      } finally {
        release();
      }
    });

    test('已有未决认证同步目标时，正向阻断与登录页挂起下首页仅预热一次即返回，不死循环', () async {
      for (final mode in ['forward-block', 'login-suspend']) {
        final jar = MemoryJar()..cookies = [];
        final writer = MemoryWriter()
          ..cookies = [info(token('stale_token'))]
          ..acceptDeletes = false;
        final priming = WebViewCookiePriming.instance;
        final sentinel = SessionCookieSentinel.instance;
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
        priming.replaceDependenciesForTest(
          jar: jar,
          writer: writer,
          sentinel: sentinel,
        );
        addTearDown(() async {
          await sentinel.drain();
          priming.resetForTest();
          sentinel.resetForTest();
          sentinel.replaceDependenciesForTest(
            jar: CookieJarService(),
            writer: RawCookieWriter.instance,
          );
          priming.replaceDependenciesForTest(
            jar: CookieJarService(),
            writer: RawCookieWriter.instance,
            sentinel: SessionCookieSentinel.instance,
          );
        });

        // 先制造一条未决的 _t 删除目标。
        sentinel.scheduleSyncFromJar(origin, ['_t']);
        await sentinel.drain();
        expect(sentinel.hasUnresolvedAuthSyncTarget(origin, '_t'), isTrue);

        VoidCallback? resumeLogin;
        if (mode == 'forward-block') {
          priming.blockAuthForwardSyncUntilBackSynced(AuthSession().generation);
        } else {
          resumeLogin = sentinel.suspendAuthBackSync();
        }
        try {
          final readsBefore = writer.reads;
          final release = await priming
              .primeAndEnterAuthBackSyncWindow(origin)
              .timeout(const Duration(seconds: 2));
          try {
            // 仅执行 1 次预热（未发生写入时跳过冗余二次读取，仅 1 次原生读）。
            expect(writer.reads - readsBefore, 1, reason: 'mode=$mode');
          } finally {
            release();
          }
        } finally {
          resumeLogin?.call();
        }
      }
    });

    test('首页已进入屏障排空其他认证 Cookie 期间新到显式删除时，退出重放并清空旧 _t', () async {
      final jar = MemoryJar()..cookies = [token('stale_token')];
      final writer = _HoldFirstPathReadWriter(targetUrl: '$origin/forum-hold')
        ..cookies = [info(token('stale_token'))];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        if (!writer.releaseTargetRead.isCompleted) {
          writer.releaseTargetRead.complete();
        }
        await sentinel.drain();
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      // 先启动一条挂起在读取阶段的 _forum_session 同步，让首页停在 Step 3 屏障排空处。
      sentinel.scheduleSyncFromJar('$origin/forum-hold', ['_forum_session']);
      await writer.targetReadStarted.future;

      final homeWindow = priming.primeAndEnterAuthBackSyncWindow(origin);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // 首页已在屏障内等待 _forum_session 时，新到显式删除 _t。
      jar.cookies = [];
      sentinel.scheduleSyncFromJar(origin, ['_t']);
      writer.releaseTargetRead.complete();

      final release = await homeWindow;
      try {
        expect(writer.cookies, isEmpty);
        expect(writer.deletes, greaterThanOrEqualTo(1));
      } finally {
        release();
      }
    });

    group('认证同步意图与首页屏障交错', () {
      final sentinel = SessionCookieSentinel.instance;
      final priming = WebViewCookiePriming.instance;

      void configure(MemoryJar jar, MemoryWriter writer, Completer<void> gate) {
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
        priming.replaceDependenciesForTest(
          jar: jar,
          writer: writer,
          sentinel: sentinel,
        );
        addTearDown(() async {
          if (!gate.isCompleted) gate.complete();
          await sentinel.drain();
          priming.resetForTest();
          sentinel.resetForTest();
          sentinel.replaceDependenciesForTest(
            jar: CookieJarService(),
            writer: RawCookieWriter.instance,
          );
          priming.replaceDependenciesForTest(
            jar: CookieJarService(),
            writer: RawCookieWriter.instance,
            sentinel: sentinel,
          );
        });
      }

      test('写后核对的旧快照不能清除屏障中新到的同 URL 删除', () async {
        final jar = _HoldSyncSnapshotJar(3);
        final writer = MemoryWriter();
        configure(jar, writer, jar.release);

        final syncing = sentinel.syncFromJar(origin, '_t');
        await jar.sampled.future;
        final home = priming.primeAndEnterAuthBackSyncWindow(origin);
        await Future<void>.delayed(Duration.zero);
        expect(sentinel.isInAuthBackSyncWindow, isTrue);
        jar.cookies.clear();
        sentinel.scheduleSyncFromJar(origin, ['_t']);
        jar.release.complete();
        await syncing;

        final release = await home;
        addTearDown(release);
        expect(writer.cookies, isEmpty);
        expect(sentinel.hasUnresolvedAuthSyncTarget(origin, '_t'), isFalse);
      });

      test('无需写入的旧快照不能清除刚退出窗口的同 URL 删除', () async {
        final jar = _HoldSyncSnapshotJar(1);
        final writer = MemoryWriter()..cookies = [info(jar.cookies.single)];
        configure(jar, writer, jar.release);

        final syncing = sentinel.syncFromJar(origin, '_t');
        await jar.sampled.future;
        final leave = priming.enterAuthBackSyncWindow();
        jar.cookies.clear();
        sentinel.scheduleSyncFromJar(origin, ['_t']);
        leave();
        jar.release.complete();
        await syncing;
        expect(sentinel.hasUnresolvedAuthSyncTarget(origin, '_t'), isTrue);

        final release = await priming.primeAndEnterAuthBackSyncWindow(origin);
        addTearDown(release);
        expect(writer.cookies, isEmpty);
      });

      test('写超时的原生回调在首页屏障内落地后仍按空 Jar 补删', () async {
        final jar = _DeferredFinalReadJar()..cookies = [];
        final writer = MemoryWriter();
        final writeGate = writer.holdWrite = Completer<void>();
        configure(jar, writer, writeGate);
        addTearDown(() {
          if (!jar.release.isCompleted) jar.release.complete();
        });
        sentinel.writeTimeout = const Duration(milliseconds: 100);

        final home = priming.primeAndEnterAuthBackSyncWindow(origin);
        await jar.sampled.future;
        jar.cookies = [token('late')];
        final result = await sentinel.syncFromJar(origin, '_t');
        expect(result.reason, 'write_timeout');
        jar.cookies.clear();
        await sentinel.syncFromJar(origin, '_t');
        expect(sentinel.hasUnresolvedAuthSyncTarget(origin, '_t'), isFalse);

        jar.release.complete();
        await Future<void>.delayed(Duration.zero);
        expect(sentinel.isInAuthBackSyncWindow, isTrue);
        writeGate.complete();
        final release = await home;
        addTearDown(release);
        expect(writer.cookies, isEmpty);
        expect(writer.deletes, 1);
      });

      test('屏障排空期间其他请求取消其预热，首页继续核对并放行', () async {
        final jar = MemoryJar()..cookies = [];
        final writer = MemoryWriter();
        final readGate = writer.holdRead = Completer<void>();
        configure(jar, writer, readGate);
        final cancelOther = Completer<void>();
        final other = expectLater(
          priming.prime(
            'https://linux.do:8443/other',
            cancelFuture: cancelOther.future,
          ),
          throwsA(isA<WebViewPrimingCancelledException>()),
        );
        await writer.readStarted.future;

        final home = priming.primeAndEnterAuthBackSyncWindow(origin);
        await Future<void>.delayed(Duration.zero);
        expect(sentinel.isInAuthBackSyncWindow, isTrue);
        cancelOther.complete();
        final release = await home;
        addTearDown(release);
        await other;
        expect(priming.isPrimed, isTrue);
      });

      test('同批重放结束前已解除登录挂起，首页重新核实被跳过的目标', () async {
        final jar = MemoryJar()..cookies = [];
        final writer = MemoryWriter()..cookies = [info(token('browser'))];
        final readGate = writer.holdRead = Completer<void>();
        configure(jar, writer, readGate);

        final leave = priming.enterAuthBackSyncWindow();
        sentinel.scheduleSyncFromJar(origin, ['_t']);
        leave();
        sentinel.scheduleSyncFromJar(origin, ['_t']);
        await writer.readStarted.future;
        late final VoidCallback resume;
        // 将解除挂起的回调排在首页的等待者之前。
        final resumed = sentinel
            .pendingSyncFutureFor(origin, '_t')!
            .then((_) => resume());
        final home = priming.primeAndEnterAuthBackSyncWindow(origin);
        resume = sentinel.suspendAuthBackSync();
        addTearDown(resume);
        readGate.complete();
        await resumed;
        final release = await home;
        addTearDown(release);
        expect(writer.cookies, isEmpty);
        expect(sentinel.hasUnresolvedAuthSyncTarget(origin, '_t'), isFalse);
      });

      test('重放已选定删除但仍在查路径时挂起，保留浏览器认证值', () async {
        final jar = _DeferredFinalReadJar(holdRead: 1)..cookies = [];
        final writer = MemoryWriter()..cookies = [info(token('browser'))];
        configure(jar, writer, jar.release);
        final leave = priming.enterAuthBackSyncWindow();
        sentinel.scheduleSyncFromJar(origin, ['_t']);
        leave();

        final home = priming.primeAndEnterAuthBackSyncWindow(origin);
        await jar.sampled.future;
        final resume = sentinel.suspendAuthBackSync();
        addTearDown(resume);
        jar.release.complete();
        (await home)();
        expect(writer.deletes, 0);
        expect(writer.cookies.single.value, 'browser');
        resume();
        final release = await priming.primeAndEnterAuthBackSyncWindow(origin);
        addTearDown(release);
        expect(writer.cookies, isEmpty);
      });

      test('写入首个路径期间进入正向阻断，同名后续路径延至下次首页核实', () async {
        final jar = MemoryJar()
          ..cookies = [token('root'), token('scoped', path: '/apps')];
        final writer = MemoryWriter();
        final writeGate = writer.holdWrite = Completer<void>();
        configure(jar, writer, writeGate);
        const target = '$origin/apps';
        final syncing = sentinel.syncFromJar(target, '_t');
        await writer.writeStarted.future;
        final generation = AuthSession().generation;
        priming.blockAuthForwardSyncUntilBackSynced(generation);
        addTearDown(() => priming.clearAuthForwardSyncBlock(generation));
        writeGate.complete();
        await syncing;
        expect(writer.writes, 1);
        expect(sentinel.hasUnresolvedAuthSyncTarget(target, '_t'), isTrue);

        priming.clearAuthForwardSyncBlock(generation);
        final release = await priming.primeAndEnterAuthBackSyncWindow(origin);
        addTearDown(release);
        expect(
          writer.cookies.map((c) => c.value),
          unorderedEquals(['root', 'scoped']),
        );
        expect(sentinel.hasUnresolvedAuthSyncTarget(target, '_t'), isFalse);
      });

      test('删除超时的原生回调在窗口内落地，保留补写目标直到核实', () async {
        final current = token('current');
        final jar = MemoryJar()..cookies = [];
        final writer = MemoryWriter()..cookies = [info(current)];
        final deleteGate = writer.holdDelete = Completer<void>();
        configure(jar, writer, deleteGate);
        sentinel.writeTimeout = const Duration(milliseconds: 100);
        expect(
          (await sentinel.syncFromJar(origin, '_t')).reason,
          'delete_timeout',
        );

        jar.cookies = [current];
        await sentinel.syncFromJar(origin, '_t');
        expect(sentinel.hasUnresolvedAuthSyncTarget(origin, '_t'), isFalse);
        final leave = priming.enterAuthBackSyncWindow();
        addTearDown(leave);
        deleteGate.complete();
        await sentinel.drain();
        expect(writer.cookies, isEmpty);
        expect(sentinel.hasUnresolvedAuthSyncTarget(origin, '_t'), isTrue);
        leave();
        final release = await priming.primeAndEnterAuthBackSyncWindow(origin);
        addTearDown(release);
        expect(writer.cookies.single.value, current.value);
        expect(sentinel.hasUnresolvedAuthSyncTarget(origin, '_t'), isFalse);
      });

      for (final suspendLogin in [true, false]) {
        final mode = suspendLogin ? '登录挂起' : '正向阻断';
        test('重放期间进入$mode，当前首页放行，解除后再次请求完成删除', () async {
          final jar = MemoryJar()..cookies = [];
          final writer = MemoryWriter()..cookies = [info(token('browser'))];
          final readGate = writer.holdRead = Completer<void>();
          configure(jar, writer, readGate);

          final leave = priming.enterAuthBackSyncWindow();
          sentinel.scheduleSyncFromJar(origin, ['_t']);
          leave();
          final home = priming.primeAndEnterAuthBackSyncWindow(origin);
          await writer.readStarted.future;
          final generation = AuthSession().generation;
          final VoidCallback resume;
          if (suspendLogin) {
            resume = sentinel.suspendAuthBackSync();
          } else {
            priming.blockAuthForwardSyncUntilBackSynced(generation);
            resume = () => priming.clearAuthForwardSyncBlock(generation);
          }
          addTearDown(resume);
          readGate.complete();
          final release = await home;
          release();
          expect(writer.cookies.single.value, 'browser');
          expect(writer.deletes, 0);
          expect(sentinel.hasUnresolvedAuthSyncTarget(origin, '_t'), isTrue);

          resume();
          final releaseNext = await priming.primeAndEnterAuthBackSyncWindow(
            origin,
          );
          addTearDown(releaseNext);
          expect(writer.cookies, isEmpty);
          expect(sentinel.hasUnresolvedAuthSyncTarget(origin, '_t'), isFalse);
        });
      }
    });

    test('同名多路径批次中首个路径抛出 PlatformException 时，不中断后续路径删除且保留首个未决目标', () async {
      final jar = MemoryJar()..cookies = [];
      final writer = _ThrowFirstPathClearWriter(throwUrl: '$origin/one')
        ..cookies = [
          CookieFullInfo(
            name: '_t',
            value: 'scoped_two_old',
            domain: 'linux.do',
            path: '/two',
            isSecure: true,
            isHttpOnly: true,
          ),
        ];
      final priming = WebViewCookiePriming.instance;
      final sentinel = SessionCookieSentinel.instance;
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(jar: jar, writer: writer);
      priming.replaceDependenciesForTest(
        jar: jar,
        writer: writer,
        sentinel: sentinel,
      );
      addTearDown(() async {
        await sentinel.drain();
        priming.resetForTest();
        sentinel.resetForTest();
        sentinel.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
        );
        priming.replaceDependenciesForTest(
          jar: CookieJarService(),
          writer: RawCookieWriter.instance,
          sentinel: SessionCookieSentinel.instance,
        );
      });

      sentinel.scheduleSyncFromJar('$origin/one', ['_t']);
      sentinel.scheduleSyncFromJar('$origin/two', ['_t']);
      await sentinel.drain();

      // /one 抛错后仍记为未决，/two 不被丢弃并已完成删除。
      expect(sentinel.hasUnresolvedAuthSyncTarget('$origin/one', '_t'), isTrue);
      expect(
        sentinel.hasUnresolvedAuthSyncTarget('$origin/two', '_t'),
        isFalse,
      );
      expect(writer.cookies, isEmpty);
      expect(writer.deletes, greaterThanOrEqualTo(1));

      // 存储恢复后进入首页会自动清除先前失败的 /one 未决目标。
      final release = await priming.primeAndEnterAuthBackSyncWindow(origin);
      try {
        expect(
          sentinel.hasUnresolvedAuthSyncTarget('$origin/one', '_t'),
          isFalse,
        );
      } finally {
        release();
      }
    });
  });
}

class _HungCleanupRuntime implements SiteWebViewRuntime {
  _HungCleanupRuntime() {
    // 请求结束也会触发边界同步，和脚本回执一样只访问内存中的浏览器。
    final previous = WebViewPlatform.instance;
    WebViewPlatform.instance = BrowserTestPlatform();
    addTearDown(() => WebViewPlatform.instance = previous);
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

class _HungCleanupController implements WebViewController {
  _HungCleanupController(this.runtime);

  final _HungCleanupRuntime runtime;
  bool hangCleanup = false;

  @override
  Future<dynamic> callDevToolsProtocolMethod({
    required String methodName,
    Map<String, dynamic>? parameters,
  }) async {
    expect(methodName, 'Network.getCookies');
    return <String, dynamic>{'cookies': []};
  }

  @override
  Future<dynamic> evaluateJavascript({required String source}) async {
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

class _DeferredFinalReadJar extends MemoryJar {
  _DeferredFinalReadJar({this.holdRead = 2});

  final int holdRead;
  int reads = 0;
  final sampled = Completer<void>();
  final release = Completer<void>();

  @override
  Future<List<CanonicalCookie>> loadCanonicalCookiesForRequest(Uri uri) async {
    final snapshot = await super.loadCanonicalCookiesForRequest(uri);
    if (++reads == holdRead && !sampled.isCompleted) {
      sampled.complete();
      await release.future;
    }
    return snapshot;
  }
}

class _HoldSyncSnapshotJar extends MemoryJar {
  _HoldSyncSnapshotJar(this.holdRead);
  final int holdRead;
  int reads = 0;
  final sampled = Completer<void>();
  final release = Completer<void>();

  @override
  Future<List<CanonicalCookie>> loadAllCanonicalCookies() async {
    final snapshot = await super.loadAllCanonicalCookies();
    if (++reads == holdRead) {
      sampled.complete();
      await release.future;
    }
    return snapshot;
  }
}

class _SecondCountHoldWriter extends MemoryWriter {
  int _counts = 0;
  final secondCountStarted = Completer<void>();
  final releaseSecondCount = Completer<void>();

  @override
  Future<int> countCookiesByName(String url, String name) async {
    if (++_counts == 2) {
      if (!secondCountStarted.isCompleted) secondCountStarted.complete();
      await releaseSecondCount.future;
    }
    return super.countCookiesByName(url, name);
  }
}

class _WritableMemoryJar extends MemoryJar {
  int setCookieCalls = 0;

  @override
  Future<void> setCookie(
    String name,
    String value, {
    String? url,
    String? domain,
    String? path,
    DateTime? expires,
    bool secure = true,
    bool httpOnly = false,
    bool trusted = false,
  }) async {
    setCookieCalls++;
    final effectiveDomain = domain ?? Uri.parse(url ?? origin).host;
    cookies.removeWhere((cookie) => cookie.name == name);
    cookies.add(
      CanonicalCookie(
        name: name,
        value: value,
        domain: effectiveDomain,
        path: path ?? '/',
        hostOnly: domain == null,
        secure: secure,
        httpOnly: httpOnly,
      ),
    );
  }
}

class _HoldFirstPathReadWriter extends MemoryWriter {
  _HoldFirstPathReadWriter({required this.targetUrl});

  final String targetUrl;
  final targetReadStarted = Completer<void>();
  final releaseTargetRead = Completer<void>();
  final readUrls = <String>[];
  var _held = false;

  @override
  Future<List<CookieFullInfo>> getAllCookieInfos(String url) async {
    readUrls.add(url);
    if (!_held && url == targetUrl) {
      _held = true;
      if (!targetReadStarted.isCompleted) targetReadStarted.complete();
      await releaseTargetRead.future;
    }
    return super.getAllCookieInfos(url);
  }
}

class _ThrowFirstPathClearWriter extends MemoryWriter {
  _ThrowFirstPathClearWriter({required this.throwUrl});

  final String throwUrl;
  var _threw = false;

  @override
  Future<void> clearSharedAuthCookieCopies(
    String url,
    Iterable<String> names,
  ) async {
    if (!_threw && url == throwUrl) {
      _threw = true;
      throw PlatformException(code: 'CLEAR_FAILED', message: 'transient');
    }
    return super.clearSharedAuthCookieCopies(url, names);
  }
}
