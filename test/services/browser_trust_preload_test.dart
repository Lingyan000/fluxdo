import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/constants.dart';
import 'package:fluxdo/pages/webview_login_page.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/services/browser_trust_coordinator.dart';
import 'package:fluxdo/services/cf_challenge_service.dart';
import 'package:fluxdo/services/cf_clearance_refresh_service.dart';
import 'package:fluxdo/services/network/adapters/adapter_log_metadata.dart';
import 'package:fluxdo/services/network/adapters/platform_adapter.dart';
import 'package:fluxdo/services/network/adapters/webview_http_adapter.dart';
import 'package:fluxdo/services/network/cookie/boundary_sync_service.dart';
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';
import 'package:fluxdo/services/network/cookie/csrf_token_service.dart';
import 'package:fluxdo/services/network/cookie/raw_cookie_writer.dart';
import 'package:fluxdo/services/network/cookie/session_cookie_sentinel.dart';
import 'package:fluxdo/services/network/cookie/webview_cookie_priming.dart';
import 'package:fluxdo/services/network/deadline_dio.dart';
import 'package:fluxdo/services/network/exceptions/api_exception.dart';
import 'package:fluxdo/services/network/flux_request_spec.dart';
import 'package:fluxdo/services/network/recovery/policies.dart';
import 'package:fluxdo/services/network/recovery/recovery_coordinator.dart';
import 'package:fluxdo/services/network/recovery/recovery_policy.dart';
import 'package:fluxdo/services/network/request_scheduler_config.dart';
import 'package:fluxdo/services/network/system_proxy_service.dart';
import 'package:fluxdo/services/network/webview/shared_browser_resource.dart';
import 'package:fluxdo/services/network/webview/site_webview_runtime.dart';
import 'package:fluxdo/services/network/webview/webview_adapter_settings_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cf_test_platform.dart';
import '../support/cookie_sync_fakes.dart';

const _home =
    '<script id="data-preloaded" type="application/json">'
    '{"siteSettings":{"title":"FluxDO"}}</script>';

class _HomeAdapter implements HttpClientAdapter {
  _HomeAdapter({this.adapterName});

  final String? adapterName;
  final requests = <RequestOptions>[];
  int status = 200;
  String body = _home;
  final headers = <String, List<String>>{
    Headers.contentTypeHeader: ['text/html; charset=utf-8'],
  };
  Object? Function(RequestOptions options)? errorForRequest;
  FutureOr<void> Function(RequestOptions options)? onFetch;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (adapterName != null) {
      setRequestAdapterLogName(options, adapterName!);
    }
    requests.add(options);
    await onFetch?.call(options);
    final error = errorForRequest?.call(options);
    if (error != null) throw error;
    return ResponseBody.fromString(body, status, headers: headers);
  }

  @override
  void close({bool force = false}) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = CfTestPlatform();
  final settings = WebViewAdapterSettingsService.instance;
  late final BrowserTrustCoordinator startup;
  late final PreloadedDataService preload;
  late final HttpClientAdapter originalAdapter;
  late final io.Directory cookieDirectory;
  late _HomeAdapter http;
  final stages = <BrowserTrustPreloadStage?>[];
  void record() => stages.add(startup.preloadStage.value);

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await settings.initialize(await SharedPreferences.getInstance());
    cookieDirectory = await io.Directory.systemTemp.createTemp(
      'browser-trust-preload-test-',
    );
    await platform.initialize(cookieDirectory: cookieDirectory.path);
    await AppConstants.initUserAgent();
    preload = PreloadedDataService();
    startup = BrowserTrustCoordinator.instance;
    originalAdapter = preload.dioForTesting.httpClientAdapter;
    startup.preloadStage.addListener(record);
  });
  setUp(() async {
    await CfClearanceRefreshService().resetForTest();
    await platform.reset();
    preload.reset();
    http = _HomeAdapter(adapterName: AdapterType.core.name);
    preload.dioForTesting.httpClientAdapter = http;
    stages.clear();
  });
  tearDown(() async {
    startup.compatPreloadSettleDelayForTest = const Duration(milliseconds: 800);
    await CfClearanceRefreshService().resetForTest();
  });
  tearDownAll(() async {
    await CfClearanceRefreshService().resetForTest();
    startup.preloadStage.removeListener(record);
    preload.dioForTesting.httpClientAdapter = originalAdapter;
    preload.reset();
    settings.resetForTest();
    await platform.reset();
    if (await cookieDirectory.exists()) {
      await cookieDirectory.delete(recursive: true);
    }
  });

  for (final ttl in [null, const Duration(minutes: 9)]) {
    test('首页${ttl == null ? '缺少' : '仅剩 9 分钟的'}通行 Cookie 时优先原生请求', () async {
      if (ttl != null) {
        await CookieJarService().setCookie(
          'cf_clearance',
          'test-clearance',
          expires: DateTime.now().toUtc().add(ttl),
        );
      }

      final first = startup.ensurePreloaded(reason: 'startup');
      expect(startup.ensurePreloaded(reason: 'preheat_gate'), same(first));
      await first;

      expect(stages, [BrowserTrustPreloadStage.native, null]);
      final request = http.requests.single;
      expect(request.method, 'GET');
      expect(request.extra['requestTag'], 'preload-home');
      expect(
        request.extra[WebViewHttpAdapter.resourceKindExtraKey],
        WebViewHttpAdapter.resourceKindHtml,
      );
      expect(requestCanUseWebViewAdapter(request), isTrue);
      expect(preload.siteSettingsSync?['title'], 'FluxDO');
    });
  }

  for (final windows in [false, true]) {
    final expected = windows ? 'Windows 不启动常驻续期' : '其他平台请求续期预热';
    test('未登录首页预加载提取到 sitekey 后，$expected', () async {
      // 只验证预加载是否请求启动，避免测试中真正创建后台网页。
      final refresh = CfClearanceRefreshService()
        ..debugIsWindowsOverride = windows
        ..setForeground(false);
      const sitekey = '0x-test-sitekey';
      http.body =
          '$_home<div class="cf-turnstile" data-sitekey="$sitekey"></div>';
      await startup.ensurePreloaded(reason: 'startup_anon');

      expect(preload.currentUserSync, isNull);
      expect(refresh.sitekey, sitekey);
      expect(refresh.shouldBeRunningForTest, !windows);
    });
  }

  test('首页权限 403 保留响应并可由用户重新加载', () async {
    http.status = 403;
    await expectLater(
      startup.ensurePreloaded(),
      throwsA(
        isA<DioException>().having((e) => e.response?.statusCode, 'HTTP', 403),
      ),
    );
    expect(http.requests, hasLength(1));
    expect(stages, [BrowserTrustPreloadStage.native, null]);

    http.status = 200;
    await startup.ensurePreloaded();
    expect(preload.isLoaded, isTrue);
    expect(http.requests, hasLength(2));
  });

  test('首页返回 HTML 但缺少预加载数据时保留解析错误', () async {
    http.body = '<html><title>站点维护</title></html>';
    await expectLater(startup.ensurePreloaded(), throwsFormatException);
    expect(preload.isLoaded, isFalse);
    expect(http.requests, hasLength(1));
    expect(stages, [BrowserTrustPreloadStage.native, null]);
  });

  test('首帧前遇到挑战且自动验证关闭时保留验证错误', () async {
    final cf = CfChallengeService();
    final autoVerify = cf.autoVerifyEnabled;
    cf.autoVerifyEnabled = false;
    addTearDown(() {
      cf.autoVerifyEnabled = autoVerify;
      SystemProxyService.instance.resetForTest();
    });
    http.status = 403;
    http.headers['cf-mitigated'] = ['challenge'];
    await expectLater(
      startup.ensurePreloaded(),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          '验证错误',
          isA<CfChallengeException>().having(
            (e) => e.autoVerifyDisabled,
            '自动验证已关闭',
            isTrue,
          ),
        ),
      ),
    );
    expect(http.requests, hasLength(1));
    expect(stages, [BrowserTrustPreloadStage.native, null]);
  });

  for (final persistent in [true, false]) {
    final modeLabel = persistent ? '设置开启' : '本次会话启用';
    Future<void> enableCompat() async {
      if (persistent) {
        await settings.setEnabled(true);
        addTearDown(() => settings.setEnabled(false));
      } else {
        settings.enableSessionFallback();
        addTearDown(settings.disableSessionFallback);
      }
    }

    test('$modeLabel兼容模式时穿过真实分流层派发到 WebView 适配器', () async {
      await enableCompat();
      final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name);
      final webViewTransport = _HomeAdapter();
      preload.dioForTesting.httpClientAdapter =
          createWebViewAwareAdapterForTesting(
            inner: nativeTransport,
            createWebViewAdapter: () => webViewTransport,
          );

      await startup.ensurePreloaded();
      expect(stages, [BrowserTrustPreloadStage.webView, null]);
      expect(startup.lastPreloadPath, BrowserTrustPreloadPath.webView);
      expect(webViewTransport.requests, hasLength(1));
      expect(nativeTransport.requests, isEmpty);
      expect(
        getRequestAdapterLogName(webViewTransport.requests.single),
        AdapterType.webview.name,
      );
      expect(preload.isLoaded, isTrue);
    });

    test('$modeLabel兼容模式且浏览器通道不可用时回退原生栈', () async {
      await enableCompat();
      final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name);
      final webViewTransport = _HomeAdapter()
        ..errorForRequest = (_) => StateError('浏览器任务已取消');
      preload.dioForTesting.httpClientAdapter =
          createWebViewAwareAdapterForTesting(
            inner: nativeTransport,
            createWebViewAdapter: () => webViewTransport,
          );

      await startup.ensurePreloaded();
      expect(stages, [
        BrowserTrustPreloadStage.webView,
        BrowserTrustPreloadStage.fallback,
        null,
      ]);
      expect(startup.lastPreloadPath, BrowserTrustPreloadPath.native);
      expect(webViewTransport.requests, hasLength(1));
      expect(nativeTransport.requests, hasLength(1));
      expect(
        nativeTransport.requests.single.extra[FluxRequestKeys.skipWebViewAdapter],
        isTrue,
      );
      expect(requestCanUseWebViewAdapter(nativeTransport.requests.single), isFalse);
      expect(preload.isLoaded, isTrue);
    });
  }

  test('兼容模式首页响应轮换 _t 和 _forum_session 后，在适配器返回前已写回 jar', () async {
    await settings.setEnabled(true);
    addTearDown(() => settings.setEnabled(false));
    startup.compatPreloadSettleDelayForTest = const Duration(hours: 1);

    final jar = CookieJarService();
    final enhanced = jar.cookieJar as EnhancedPersistCookieJar;
    final uri = Uri.parse(AppConstants.baseUrl);
    await enhanced.saveFromResponseTrusted(uri, [
      io.Cookie('_t', 'token_A')
        ..path = '/'
        ..httpOnly = true
        ..secure = true
        ..expires = DateTime.now().add(const Duration(days: 30)),
      io.Cookie('_forum_session', 'session_A')
        ..path = '/'
        ..httpOnly = true
        ..secure = true,
    ], trusted: true);

    const loggedInHtml =
        '<script id="data-preloaded" type="application/json">'
        '{"currentUser":"{\\"id\\":42,\\"username\\":\\"alice\\"}",'
        '"siteSettings":"{\\"title\\":\\"FluxDO\\"}"}</script>';

    final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name);
    final webViewTransport = _HomeAdapter()..body = loggedInHtml;
    webViewTransport.onFetch = (options) async {
      // 模拟首页响应在 WebView CookieStore 中轮换了 _t 与 _forum_session，
      // 且 WebViewHttpAdapter 在持有租约返回前按响应正文判定并回写 jar。
      platform.cookies.values = [
        Cookie(
          name: '_t',
          value: 'token_B',
          domain: 'linux.do',
          path: '/',
          isSecure: true,
          isHttpOnly: true,
          expiresDate: DateTime.now()
              .add(const Duration(days: 60))
              .millisecondsSinceEpoch,
        ),
        Cookie(
          name: '_forum_session',
          value: 'session_B',
          domain: 'linux.do',
          path: '/',
          isSecure: true,
          isHttpOnly: true,
        ),
      ];
      final trustsSession =
          WebViewHttpAdapter.trustsWebViewSessionFromResponseForTesting(
            options,
            200,
            webViewTransport.headers,
            bodyContent: webViewTransport.body,
          );
      expect(trustsSession, isTrue);
      await BoundarySyncService.instance.syncFromWebView(
        currentUrl: options.uri.toString(),
        cookieNames: CookieJarService.criticalCookieNames,
        excludeCookieNames: trustsSession
            ? null
            : CookieJarService.authCookieNames,
        trustAuthCookies: trustsSession,
        requestGeneration: AuthSession().generation,
      );
    };
    preload.dioForTesting.httpClientAdapter =
        createWebViewAwareAdapterForTesting(
          inner: nativeTransport,
          createWebViewAdapter: () => webViewTransport,
        );

    await startup.ensurePreloaded();
    expect(preload.isLoaded, isTrue);
    expect(await jar.getTToken(), 'token_B');
    final syncedSession = await jar.getCanonicalCookie('_forum_session');
    expect(syncedSession?.value, 'session_B');

    // CookieJar 中的权威快照与后续请求的 Cookie 头均已更新为轮换后的 B，
    // 后续 priming（jar -> WebView）或下一次请求不会再用旧值 A 覆盖浏览器。
    final cookieHeader = await jar.getCookieHeaderForRequest(uri);
    expect(cookieHeader, contains('_t=token_B'));
    expect(cookieHeader, contains('_forum_session=session_B'));
    expect(cookieHeader, isNot(contains('token_A')));
    expect(cookieHeader, isNot(contains('session_A')));
  });

  test('预加载期间发生登出/重置时，不会把过期用户数据标成已加载', () async {
    final responseReset = Completer<void>();
    http
      ..body =
          '<script id="data-preloaded" type="application/json">'
          '{"currentUser":"{\\"id\\":7,\\"username\\":\\"bob\\"}",'
          '"siteSettings":"{\\"title\\":\\"FluxDO\\"}"}</script>'
      ..onFetch = (_) {
        // 请求返回后进入 isolate 解析期间，模拟登出推进会话代并重置预加载缓存。
        Timer(Duration.zero, () {
          AuthSession().advance();
          preload.reset();
          if (!responseReset.isCompleted) responseReset.complete();
        });
      };

    try {
      await preload.ensureLoaded();
    } on DioException catch (e) {
      expect(e.type, DioExceptionType.cancel);
    }
    await responseReset.future;
    expect(preload.isLoaded, isFalse);
    expect(preload.currentUserSync, isNull);
    expect(preload.siteSettingsSync, isNull);
  });

  test('兼容模式收到截断的 200 application/json（FormatException）时不回退原生栈', () async {
    await settings.setEnabled(true);
    addTearDown(() => settings.setEnabled(false));
    final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name);
    final webViewTransport = _HomeAdapter()
      ..status = 200
      ..body = '{"broken'
      ..headers[Headers.contentTypeHeader] = ['application/json'];
    preload.dioForTesting.httpClientAdapter =
        createWebViewAwareAdapterForTesting(
          inner: nativeTransport,
          createWebViewAdapter: () => webViewTransport,
        );

    await expectLater(
      startup.ensurePreloaded(),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          'JSON 解析异常',
          isA<FormatException>(),
        ),
      ),
    );
    expect(webViewTransport.requests, hasLength(1));
    expect(nativeTransport.requests, isEmpty);
    expect(preload.isLoaded, isFalse);
    expect(stages, [BrowserTrustPreloadStage.webView, null]);
  });

  test('RecoveryCoordinator 重放前会清理上一跳残留的 webview 适配器标记，派发前失败不误回退', () async {
    await settings.setEnabled(true);
    addTearDown(() => settings.setEnabled(false));

    final dio = Dio(BaseOptions(baseUrl: AppConstants.baseUrl));
    var attempts = 0;
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          attempts++;
          if (attempts == 2) {
            expect(getRequestAdapterLogName(options), isNull);
            return handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.unknown,
                error: StateError('cookie interceptor failed before dispatch'),
              ),
            );
          }
          handler.next(options);
        },
      ),
    );
    dio.interceptors.add(
      RecoveryCoordinator(
        dio: dio,
        policies: [
          _SingleRetryPolicy(),
        ],
      ),
    );
    dio.httpClientAdapter = _HomeAdapter(adapterName: AdapterType.webview.name)
      ..errorForRequest = (options) => DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        error: 'first attempt webview transport failed',
      );

    DioException? finalError;
    try {
      await dio.get<String>('/');
    } on DioException catch (e) {
      finalError = e;
    }

    expect(attempts, 2);
    expect(finalError, isNotNull);
    expect(getRequestAdapterLogName(finalError!.requestOptions), isNull);
  });

  test('旧 HTTP 预加载在途时发生 reset + hydrateFromHtml，旧响应返回不会清空新用户缓存', () async {
    final releaseOldFetch = Completer<void>();
    http
      ..body =
          '<script id="data-preloaded" type="application/json">'
          '{"currentUser":"{\\"id\\":1,\\"username\\":\\"old_user\\"}",'
          '"siteSettings":"{\\"title\\":\\"Old\\"}"}</script>'
      ..onFetch = (_) => releaseOldFetch.future;

    final oldLoad = preload.ensureLoaded();
    await Future<void>.delayed(Duration.zero);

    preload.reset();
    const newSnapshot =
        '<meta id="data-discourse-setup" data-cdn="https://cdn.linux.do">'
        '<script id="data-preloaded" type="application/json">'
        '{"currentUser":"{\\"id\\":2,\\"username\\":\\"new_user\\"}",'
        '"site":"{\\"categories\\":[]}",'
        '"siteSettings":"{\\"title\\":\\"New\\"}"}</script>';
    expect(await preload.hydrateFromHtml(newSnapshot), isTrue);

    releaseOldFetch.complete();
    await oldLoad;

    expect(preload.isLoaded, isTrue);
    expect(preload.currentUserSync?['username'], 'new_user');
    expect(preload.siteSettingsSync?['title'], 'New');
  });

  test('reset 后旧后台 topic_list 解析完成不会把 hasInitialTopicList 改回 true', () async {
    const htmlWithTopics =
        '<meta id="data-discourse-setup" data-cdn="https://cdn.linux.do">'
        '<script id="data-preloaded" type="application/json">'
        '{"currentUser":"{\\"id\\":2,\\"username\\":\\"alice\\"}",'
        '"site":"{\\"categories\\":[]}",'
        '"siteSettings":"{\\"title\\":\\"FluxDO\\"}",'
        '"topic_list":"{\\"topic_list\\":{\\"topics\\":[]}}"}</script>';
    expect(await preload.hydrateFromHtml(htmlWithTopics), isTrue);
    preload.reset();
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(preload.isLoaded, isFalse);
    expect(preload.hasInitialTopicList, isFalse);
  });

  test('旧首页请求在途时 refresh() 真正发起新一轮请求，不会被旧 _loading 静默跳过', () async {
    final firstFetchStarted = Completer<void>();
    final releaseOldFetch = Completer<void>();
    addTearDown(() {
      if (!releaseOldFetch.isCompleted) releaseOldFetch.complete();
    });
    var calls = 0;
    http
      ..body =
          '<meta id="data-discourse-setup" data-cdn="https://cdn.linux.do">'
          '<script id="data-preloaded" type="application/json">'
          '{"currentUser":"{\\"id\\":10,\\"username\\":\\"new_user\\"}",'
          '"site":"{\\"categories\\":[]}",'
          '"siteSettings":"{\\"title\\":\\"FluxDO\\"}"}</script>'
      ..onFetch = (_) async {
        calls++;
        if (calls == 1) {
          if (!firstFetchStarted.isCompleted) firstFetchStarted.complete();
          await releaseOldFetch.future;
        }
      };

    final oldLoad = preload.ensureLoaded();
    await firstFetchStarted.future;
    expect(calls, 1);

    // 模拟登录页拿到不完整快照后由 LoginReadyCoordinator 触发 refresh()。
    const incompleteSnapshot =
        '<meta id="data-discourse-setup" data-cdn="https://cdn.linux.do">'
        '<script id="data-preloaded" type="application/json">'
        '{"siteSettings":"{\\"title\\":\\"FluxDO\\"}"}</script>';
    expect(await preload.hydrateFromHtml(incompleteSnapshot), isFalse);

    await preload.refresh();
    expect(calls, 2);
    expect(preload.isLoaded, isTrue);
    expect(preload.currentUserSync?['id'], 10);

    // 旧请求迟到返回，直接退出且不覆盖已刷新的状态。
    releaseOldFetch.complete();
    await oldLoad;
    expect(preload.isLoaded, isTrue);
    expect(preload.currentUserSync?['id'], 10);
  });

  test('不完整快照带 topic_list 时 hydrateFromHtml 返回 false 且后台解析不写入脏状态', () async {
    const incompleteWithTopics =
        '<meta id="data-discourse-setup" data-cdn="https://cdn.linux.do">'
        '<script id="data-preloaded" type="application/json">'
        '{"siteSettings":"{\\"title\\":\\"FluxDO\\"}",'
        '"topic_list":"{\\"topic_list\\":{\\"topics\\":[]}}"}</script>';
    expect(await preload.hydrateFromHtml(incompleteWithTopics), isFalse);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(preload.isLoaded, isFalse);
    expect(preload.hasInitialTopicList, isFalse);
  });

  test('被拒绝的登录快照不会污染既有 CSRF token 和 sharedSessionKey，空 currentUser 也会被拒绝', () async {
    // 先加载一份有效会话，写入既有 CSRF 与 sharedSessionKey。
    const validHtml =
        '<meta name="csrf-token" content="csrf-original">'
        '<meta name="shared_session_key" content="session-original">'
        '<meta id="data-discourse-setup" data-cdn="https://cdn.linux.do">'
        '<script id="data-preloaded" type="application/json">'
        '{"currentUser":"{\\"id\\":5,\\"username\\":\\"orig\\"}",'
        '"site":"{\\"categories\\":[]}",'
        '"siteSettings":"{\\"title\\":\\"Original\\"}"}</script>';
    expect(await preload.hydrateFromHtml(validHtml), isTrue);
    expect(preload.sharedSessionKey, 'session-original');
    expect(CsrfTokenService().csrfToken, 'csrf-original');

    // 尝试用缺少 site 且带有新 csrf / shared_session_key 的快照恢复，必须拒绝且不污染旧值。
    const rejectedSnapshot =
        '<meta name="csrf-token" content="csrf-poison">'
        '<meta name="shared_session_key" content="session-poison">'
        '<meta id="data-discourse-setup" data-cdn="https://cdn.linux.do">'
        '<script id="data-preloaded" type="application/json">'
        '{"currentUser":"{}","site":"{\\"categories\\":[]}",'
        '"siteSettings":"{\\"title\\":\\"Poison\\"}"}</script>';
    expect(await preload.hydrateFromHtml(rejectedSnapshot), isFalse);
    expect(preload.sharedSessionKey, 'session-original');
    expect(CsrfTokenService().csrfToken, 'csrf-original');
  });

  test('hydrateFromHtml 与并发 ensureLoaded 不会把登录用户和匿名站点设置混合写入缓存', () async {
    final releaseAnonFetch = Completer<void>();
    addTearDown(() {
      if (!releaseAnonFetch.isCompleted) releaseAnonFetch.complete();
    });
    http
      ..body =
          '<meta id="data-discourse-setup" data-cdn="https://cdn.linux.do">'
          '<script id="data-preloaded" type="application/json">'
          '{"site":"{\\"categories\\":[]}",'
          '"siteSettings":"{\\"title\\":\\"Anonymous\\"}"}</script>'
      ..onFetch = (_) async {
        await releaseAnonFetch.future;
      };

    const user7Html =
        '<meta id="data-discourse-setup" data-cdn="https://cdn.linux.do">'
        '<script id="data-preloaded" type="application/json">'
        '{"currentUser":"{\\"id\\":7,\\"username\\":\\"user7\\"}",'
        '"site":"{\\"categories\\":[]}",'
        '"siteSettings":"{\\"title\\":\\"LoggedInTitle\\"}"}</script>';

    final hydrateFuture = preload.hydrateFromHtml(user7Html);
    final loadFuture = preload.ensureLoaded();

    expect(await hydrateFuture, isTrue);
    releaseAnonFetch.complete();
    await loadFuture;

    expect(preload.isLoaded, isTrue);
    expect(preload.currentUserSync?['id'], 7);
    expect(preload.siteSettingsSync?['title'], 'LoggedInTitle');
  });

  test('DeadlineDio 重放派发前耗尽总时限时，异常携带当前尝试已清理的适配器标记而不误回退', () async {
    final dio = DeadlineDio(
      BaseOptions(baseUrl: AppConstants.baseUrl),
      const Duration(milliseconds: 60),
    );
    var attempts = 0;
    final stallAttempt2 = Completer<void>();
    dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          attempts++;
          if (attempts == 2) {
            expect(getRequestAdapterLogName(options), isNull);
            await stallAttempt2.future;
          }
          handler.next(options);
        },
      ),
    );
    dio.interceptors.add(
      RecoveryCoordinator(dio: dio, policies: [_SingleRetryPolicy()]),
    );
    dio.httpClientAdapter = _HomeAdapter(adapterName: AdapterType.webview.name)
      ..errorForRequest = (options) => DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        error: 'first attempt webview transport failed',
      );

    DioException? caught;
    try {
      await dio.get<String>('/');
    } on DioException catch (e) {
      caught = e;
    } finally {
      if (!stallAttempt2.isCompleted) stallAttempt2.complete();
      dio.close(force: true);
    }

    expect(attempts, 2);
    expect(caught, isNotNull);
    expect(caught!.error, isA<CallDeadlineExceeded>());
    expect(getRequestAdapterLogName(caught.requestOptions), isNull);
  });

  test('登录页预加载快照脚本按恢复所需完整字段与对象类型打分，拒绝空对象和非法类型覆盖缓存', () {
    expect(loginPreloadedSnapshotScript, contains('parseJsonObjectField'));
    expect(loginPreloadedSnapshotScript, contains('scoreSnapshot'));
    expect(loginPreloadedSnapshotScript, contains('window.__rawPreloadedScore'));
    expect(
      loginPreloadedSnapshotScript,
      contains('hasSetup && hasCurrentUser && hasSite && hasSiteSettings'),
    );
    expect(readLoginPreloadedSnapshotScript, contains('parseJsonObjectField'));
    expect(readLoginPreloadedSnapshotScript, contains('liveScore >= cachedScore'));
    expect(
      readLoginPreloadedSnapshotScript,
      contains('hasSetup && hasCurrentUser && hasSite && hasSiteSettings'),
    );
  });

  test('兼容模式收到服务端 403、JSON 200 或空预加载对象时不回退且保持未加载', () async {
    await settings.setEnabled(true);
    addTearDown(() => settings.setEnabled(false));
    final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name);
    final webViewTransport = _HomeAdapter();
    preload.dioForTesting.httpClientAdapter =
        createWebViewAwareAdapterForTesting(
          inner: nativeTransport,
          createWebViewAdapter: () => webViewTransport,
        );

    webViewTransport.status = 403;
    await expectLater(
      startup.ensurePreloaded(),
      throwsA(
        isA<DioException>().having((e) => e.response?.statusCode, 'HTTP', 403),
      ),
    );
    expect(webViewTransport.requests, hasLength(1));
    expect(nativeTransport.requests, isEmpty);
    expect(stages, [BrowserTrustPreloadStage.webView, null]);

    stages.clear();
    webViewTransport.requests.clear();
    webViewTransport.status = 200;
    webViewTransport.headers[Headers.contentTypeHeader] = ['application/json'];
    webViewTransport.body = '{"ok":true}';
    await expectLater(startup.ensurePreloaded(), throwsFormatException);
    expect(webViewTransport.requests, hasLength(1));
    expect(nativeTransport.requests, isEmpty);
    expect(preload.isLoaded, isFalse);

    stages.clear();
    webViewTransport.requests.clear();
    webViewTransport.headers[Headers.contentTypeHeader] = [
      'text/html; charset=utf-8',
    ];
    webViewTransport.body =
        '<script id="data-preloaded" type="application/json">{}</script>';
    await expectLater(startup.ensurePreloaded(), throwsFormatException);
    expect(webViewTransport.requests, hasLength(1));
    expect(nativeTransport.requests, isEmpty);
    expect(preload.isLoaded, isFalse);

    // 恢复正常 HTML 后可以再次预加载成功。
    webViewTransport.body = _home;
    await startup.ensurePreloaded();
    expect(preload.isLoaded, isTrue);
  });

  test('兼容模式派发前失败（未进入 WebView 适配器）时不误触发原生回退', () async {
    await settings.setEnabled(true);
    addTearDown(() => settings.setEnabled(false));
    final preDispatchError = _HomeAdapter()
      ..errorForRequest = (_) => StateError('local cookie storage error');
    preload.dioForTesting.httpClientAdapter = preDispatchError;

    await expectLater(startup.ensurePreloaded(), throwsA(isA<DioException>()));
    expect(preDispatchError.requests, hasLength(1));
    expect(stages, [BrowserTrustPreloadStage.webView, null]);
  });

  test('兼容模式遇到 CF 挑战且自动验证关闭时直接保留验证错误不回退', () async {
    await settings.setEnabled(true);
    addTearDown(() => settings.setEnabled(false));
    final cf = CfChallengeService();
    final autoVerify = cf.autoVerifyEnabled;
    cf.autoVerifyEnabled = false;
    addTearDown(() {
      cf.autoVerifyEnabled = autoVerify;
      SystemProxyService.instance.resetForTest();
    });
    final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name);
    final webViewTransport = _HomeAdapter()
      ..status = 403
      ..headers['cf-mitigated'] = ['challenge'];
    preload.dioForTesting.httpClientAdapter =
        createWebViewAwareAdapterForTesting(
          inner: nativeTransport,
          createWebViewAdapter: () => webViewTransport,
        );
    await expectLater(
      startup.ensurePreloaded(),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          '验证错误',
          isA<CfChallengeException>().having(
            (e) => e.autoVerifyDisabled,
            '自动验证已关闭',
            isTrue,
          ),
        ),
      ),
    );
    expect(webViewTransport.requests, hasLength(1));
    expect(nativeTransport.requests, isEmpty);
    expect(stages, [BrowserTrustPreloadStage.webView, null]);
  });

  testWidgets('兼容模式等待 CF 验证超过 2 分钟窗口时直接结束预加载，不回退原生栈', (tester) async {
    await settings.setEnabled(true);
    final prevMaxPerWindow = RequestSchedulerConfig.maxPerWindow;
    RequestSchedulerConfig.maxPerWindow = 1000;
    addTearDown(() async {
      RequestSchedulerConfig.maxPerWindow = prevMaxPerWindow;
      await settings.setEnabled(false);
    });

    final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name);
    final enteredCfWait = Completer<void>();
    final cfPending = Completer<void>();
    addTearDown(() {
      if (!cfPending.isCompleted) cfPending.complete();
    });
    final webViewTransport = _HomeAdapter()
      ..onFetch = (options) async {
        final wait = DeadlineDio.waitForCfVerification(
          options,
          cfPending.future,
        );
        if (!enteredCfWait.isCompleted) enteredCfWait.complete();
        await wait;
      };
    preload.dioForTesting.httpClientAdapter =
        createWebViewAwareAdapterForTesting(
          inner: nativeTransport,
          createWebViewAdapter: () => webViewTransport,
        );

    DioException? caught;
    final preloadFuture = startup.ensurePreloaded().then<void>(
      (_) {},
      onError: (Object error) {
        if (error is DioException) caught = error;
      },
    );

    // Dio.fetch 通过 Future(() => ...)（Timer.run）启动拦截器链；
    // 推进 1ms FakeAsync 时钟确保派发进入 CF 验证等待窗口，再推进 2 分钟。
    for (var i = 0; i < 20 && !enteredCfWait.isCompleted; i++) {
      await tester.pump(const Duration(milliseconds: 1));
    }
    expect(enteredCfWait.isCompleted, isTrue);

    await tester.pump(const Duration(minutes: 2, seconds: 1));
    await preloadFuture;

    expect(caught, isNotNull);
    expect(caught!.error, isA<CallDeadlineExceeded>());
    expect(DeadlineDio.exceededCfWait(caught!.requestOptions), isTrue);
    expect(webViewTransport.requests, hasLength(1));
    expect(nativeTransport.requests, isEmpty);
    expect(stages, [BrowserTrustPreloadStage.webView, null]);

    // 结束悬挂的模拟验证 future，避免测试退出残留。
    cfPending.complete();
    await tester.pump();
  });

  test('登录态首页回读认证 Cookie 超时时，恢复层不重试、不回退原生匿名启动', () async {
    await settings.setEnabled(true);
    final prevReadTimeout = BoundarySyncService.instance.readTimeoutForTesting;
    BoundarySyncService.instance.readTimeoutForTesting = const Duration(
      milliseconds: 40,
    );
    addTearDown(() async {
      BoundarySyncService.instance.readTimeoutForTesting = prevReadTimeout;
      WebViewCookiePriming.instance.resetForTest();
      await settings.setEnabled(false);
    });

    const loggedInHtml =
        '<script id="data-preloaded" type="application/json">'
        '{"currentUser":"{\\"id\\":42,\\"username\\":\\"alice\\"}",'
        '"siteSettings":"{\\"title\\":\\"FluxDO\\"}"}</script>';

    final runtime = _ImmediateHtmlRuntime(
      platform.cookies,
      body: loggedInHtml,
      stallCookieBackSync: true,
    );
    final realWebViewAdapter = WebViewHttpAdapter(runtime: runtime);
    addTearDown(() => realWebViewAdapter.close(force: true));
    final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name)
      ..body = _home;

    final dio = preload.dioForTesting;
    final originalInterceptors = List<Interceptor>.of(dio.interceptors);
    dio.interceptors
      ..clear()
      ..add(
        RecoveryCoordinator(
          dio: dio,
          policies: const [
            TransientRetryPolicy(
              delays: [Duration.zero, Duration.zero, Duration.zero],
            ),
          ],
        ),
      );
    addTearDown(() {
      dio.interceptors
        ..clear()
        ..addAll(originalInterceptors);
    });
    dio.httpClientAdapter = createWebViewAwareAdapterForTesting(
      inner: nativeTransport,
      createWebViewAdapter: () => realWebViewAdapter,
    );

    await expectLater(
      startup.ensurePreloaded(),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          '认证回写异常',
          isA<WebViewAuthCookieBackSyncException>(),
        ),
      ),
    );
    // 响应已到达浏览器后，TransientRetryPolicy 不得重放 4 次，也不得回退原生拿匿名页。
    expect(runtime.dispatchCount, 1);
    expect(runtime.didReadCookiesAfterResponse, isTrue);
    expect(nativeTransport.requests, isEmpty);
    expect(preload.isLoaded, isFalse);
    expect(preload.currentUserSync, isNull);
    expect(WebViewCookiePriming.instance.isAuthForwardSyncBlocked, isTrue);
  });

  test('登录态首页回读 Cookie 挂起且整次请求 DeadlineDio 总时限先到期时，不回退原生匿名启动', () async {
    await settings.setEnabled(true);
    final prevReadTimeout = BoundarySyncService.instance.readTimeoutForTesting;
    BoundarySyncService.instance.readTimeoutForTesting = const Duration(
      seconds: 10,
    );
    addTearDown(() async {
      BoundarySyncService.instance.readTimeoutForTesting = prevReadTimeout;
      WebViewCookiePriming.instance.resetForTest();
      await settings.setEnabled(false);
    });

    const loggedInHtml =
        '<script id="data-preloaded" type="application/json">'
        '{"currentUser":"{\\"id\\":42,\\"username\\":\\"alice\\"}",'
        '"siteSettings":"{\\"title\\":\\"FluxDO\\"}"}</script>';

    final runtime = _ImmediateHtmlRuntime(
      platform.cookies,
      body: loggedInHtml,
      stallCookieBackSync: true,
    );
    final realWebViewAdapter = WebViewHttpAdapter(runtime: runtime);
    addTearDown(() => realWebViewAdapter.close(force: true));
    final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name)
      ..body = _home;

    final dio = preload.dioForTesting;
    final previousCallTimeout =
        dio.options.extra[FluxRequestKeys.callTimeoutMillis];
    dio.options.extra[FluxRequestKeys.callTimeoutMillis] = 150;
    dio.httpClientAdapter = createWebViewAwareAdapterForTesting(
      inner: nativeTransport,
      createWebViewAdapter: () => realWebViewAdapter,
    );
    addTearDown(() {
      if (previousCallTimeout == null) {
        dio.options.extra.remove(FluxRequestKeys.callTimeoutMillis);
      } else {
        dio.options.extra[FluxRequestKeys.callTimeoutMillis] =
            previousCallTimeout;
      }
    });

    await expectLater(
      startup.ensurePreloaded(),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          '总时限异常',
          isA<CallDeadlineExceeded>(),
        ),
      ),
    );
    expect(runtime.dispatchCount, 1);
    expect(runtime.didReadCookiesAfterResponse, isTrue);
    expect(nativeTransport.requests, isEmpty);
    expect(preload.isLoaded, isFalse);
    expect(preload.currentUserSync, isNull);
  });

  test('已持有登录 _t 时首页正文仍在接收且总时限先到期，不回退原生携带旧 _t 降级为匿名页', () async {
    await settings.setEnabled(true);
    addTearDown(() async {
      WebViewCookiePriming.instance.resetForTest();
      await settings.setEnabled(false);
    });

    final jar = CookieJarService();
    final enhanced = jar.cookieJar as EnhancedPersistCookieJar;
    final uri = Uri.parse(AppConstants.baseUrl);
    final expiresAt = DateTime.now().add(const Duration(days: 30));
    await enhanced.saveFromResponseTrusted(uri, [
      io.Cookie('_t', 'token_old_jar')
        ..path = '/'
        ..httpOnly = true
        ..secure = true
        ..expires = expiresAt,
    ], trusted: true);
    final canonical = (await jar.getCanonicalCookie('_t'))!;
    final memWriter = MemoryWriter()..cookies = [info(canonical)];
    WebViewCookiePriming.instance.replaceDependenciesForTest(
      writer: memWriter,
      jar: jar,
      sentinel: SessionCookieSentinel.instance,
    );
    SessionCookieSentinel.instance.replaceDependenciesForTest(
      writer: memWriter,
      jar: jar,
    );
    addTearDown(() {
      WebViewCookiePriming.instance.replaceDependenciesForTest(
        writer: RawCookieWriter.instance,
        jar: CookieJarService(),
        sentinel: SessionCookieSentinel.instance,
      );
      SessionCookieSentinel.instance.replaceDependenciesForTest(
        writer: RawCookieWriter.instance,
        jar: CookieJarService(),
      );
    });

    // 模拟首页 JS fetch 已派发（响应头可能已轮换 _t），但 response.text() 迟迟未返回，
    // 在 150ms 总时限到期时仍未回调 fetchResult。
    final runtime = _ImmediateHtmlRuntime(
      platform.cookies,
      body: '',
      autoRespond: false,
    );
    final realWebViewAdapter = WebViewHttpAdapter(runtime: runtime);
    addTearDown(() => realWebViewAdapter.close(force: true));
    final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name)
      ..body = _home;

    final dio = preload.dioForTesting;
    final previousCallTimeout =
        dio.options.extra[FluxRequestKeys.callTimeoutMillis];
    dio.options.extra[FluxRequestKeys.callTimeoutMillis] = 150;
    dio.httpClientAdapter = createWebViewAwareAdapterForTesting(
      inner: nativeTransport,
      createWebViewAdapter: () => realWebViewAdapter,
    );
    addTearDown(() {
      if (previousCallTimeout == null) {
        dio.options.extra.remove(FluxRequestKeys.callTimeoutMillis);
      } else {
        dio.options.extra[FluxRequestKeys.callTimeoutMillis] =
            previousCallTimeout;
      }
    });

    await expectLater(
      startup.ensurePreloaded(),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          '总时限异常',
          isA<CallDeadlineExceeded>(),
        ),
      ),
    );
    expect(runtime.dispatchCount, 1);
    expect(nativeTransport.requests, isEmpty);
    expect(preload.isLoaded, isFalse);
    expect(preload.currentUserSync, isNull);
  });

  test('已派发登录态首页首次超时后触发重试，重放阶段总时限到期仍保留待回写标记不回退原生', () async {
    await settings.setEnabled(true);
    addTearDown(() async {
      WebViewCookiePriming.instance.resetForTest();
      await settings.setEnabled(false);
    });

    final jar = CookieJarService();
    final enhanced = jar.cookieJar as EnhancedPersistCookieJar;
    final uri = Uri.parse(AppConstants.baseUrl);
    final expiresAt = DateTime.now().add(const Duration(days: 30));
    await enhanced.saveFromResponseTrusted(uri, [
      io.Cookie('_t', 'token_old_jar')
        ..path = '/'
        ..httpOnly = true
        ..secure = true
        ..expires = expiresAt,
    ], trusted: true);
    final canonical = (await jar.getCanonicalCookie('_t'))!;
    final memWriter = MemoryWriter()..cookies = [info(canonical)];
    WebViewCookiePriming.instance.replaceDependenciesForTest(
      writer: memWriter,
      jar: jar,
      sentinel: SessionCookieSentinel.instance,
    );
    SessionCookieSentinel.instance.replaceDependenciesForTest(
      writer: memWriter,
      jar: jar,
    );
    addTearDown(() {
      WebViewCookiePriming.instance.replaceDependenciesForTest(
        writer: RawCookieWriter.instance,
        jar: CookieJarService(),
        sentinel: SessionCookieSentinel.instance,
      );
      SessionCookieSentinel.instance.replaceDependenciesForTest(
        writer: RawCookieWriter.instance,
        jar: CookieJarService(),
      );
    });

    // 首次 WebView 首页派发后 40ms 触发单次 receiveTimeout 进入恢复重放，
    // 第二次重放期间 120ms 逻辑总时限到期；重试不得清除 authBackSyncPendingExtraKey。
    final runtime = _ImmediateHtmlRuntime(
      platform.cookies,
      body: '',
      autoRespond: false,
    );
    final realWebViewAdapter = WebViewHttpAdapter(runtime: runtime);
    addTearDown(() => realWebViewAdapter.close(force: true));
    final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name)
      ..body = _home;

    final dio = preload.dioForTesting;
    final previousCallTimeout =
        dio.options.extra[FluxRequestKeys.callTimeoutMillis];
    final previousReceiveTimeout = dio.options.receiveTimeout;
    final originalInterceptors = List<Interceptor>.of(dio.interceptors);
    dio.options.extra[FluxRequestKeys.callTimeoutMillis] = 120;
    dio.options.receiveTimeout = const Duration(milliseconds: 40);
    dio.interceptors
      ..clear()
      ..add(
        RecoveryCoordinator(
          dio: dio,
          policies: const [TransientRetryPolicy(delays: [Duration.zero])],
        ),
      );
    dio.httpClientAdapter = createWebViewAwareAdapterForTesting(
      inner: nativeTransport,
      createWebViewAdapter: () => realWebViewAdapter,
    );
    addTearDown(() {
      if (previousCallTimeout == null) {
        dio.options.extra.remove(FluxRequestKeys.callTimeoutMillis);
      } else {
        dio.options.extra[FluxRequestKeys.callTimeoutMillis] =
            previousCallTimeout;
      }
      dio.options.receiveTimeout = previousReceiveTimeout;
      dio.interceptors
        ..clear()
        ..addAll(originalInterceptors);
    });

    await expectLater(
      startup.ensurePreloaded(),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          '总时限异常',
          isA<CallDeadlineExceeded>(),
        ),
      ),
    );
    expect(runtime.dispatchCount, greaterThanOrEqualTo(1));
    expect(nativeTransport.requests, isEmpty);
    expect(preload.isLoaded, isFalse);
    expect(preload.currentUserSync, isNull);
  });

  test('登录态首页回读到空 Cookie 列表时，适配器不得返回 200 并阻断正向同步', () async {
    await settings.setEnabled(true);
    addTearDown(() async {
      WebViewCookiePriming.instance.resetForTest();
      await settings.setEnabled(false);
    });

    const loggedInHtml =
        '<script id="data-preloaded" type="application/json">'
        '{"currentUser":"{\\"id\\":42,\\"username\\":\\"alice\\"}",'
        '"siteSettings":"{\\"title\\":\\"FluxDO\\"}"}</script>';

    final runtime = _ImmediateHtmlRuntime(platform.cookies, body: loggedInHtml);
    final realWebViewAdapter = WebViewHttpAdapter(runtime: runtime);
    addTearDown(() => realWebViewAdapter.close(force: true));

    // 浏览器返回空 Cookie 列表，未能核实 _t。
    platform.cookies.values = [];
    final nativeTransport = _HomeAdapter(adapterName: AdapterType.core.name);
    preload.dioForTesting.httpClientAdapter =
        createWebViewAwareAdapterForTesting(
          inner: nativeTransport,
          createWebViewAdapter: () => realWebViewAdapter,
        );

    await expectLater(
      startup.ensurePreloaded(),
      throwsA(
        isA<DioException>().having(
          (e) => e.error,
          '认证回写异常',
          isA<WebViewAuthCookieBackSyncException>(),
        ),
      ),
    );
    expect(runtime.dispatchCount, 1);
    expect(runtime.didReadCookiesAfterResponse, isTrue);
    expect(nativeTransport.requests, isEmpty);
    expect(preload.isLoaded, isFalse);
    expect(WebViewCookiePriming.instance.isAuthForwardSyncBlocked, isTrue);
  });

  test('并发 HTTP 在登录快照解析期间先提交时，快照提交不会混入 HTTP 的会话字段', () async {
    const httpHtml =
        '<meta name="shared_session_key" content="http-shared-key">'
        '<script id="data-preloaded" type="application/json">'
        '{"siteSettings":"{\\"title\\":\\"Anon\\",\\"long_polling_base_url\\":\\"https://http-ping.linux.do\\"}"}'
        '</script>';
    const loginSnapshotHtml =
        '<meta id="data-discourse-setup" data-cdn="https://cdn.linux.do">'
        '<script id="data-preloaded" type="application/json">'
        '{"currentUser":"{\\"id\\":7,\\"username\\":\\"alice\\"}",'
        '"siteSettings":"{\\"title\\":\\"FluxDO\\"}",'
        '"site":"{\\"categories\\":[]}"}</script>';

    http.body = httpHtml;

    // 先触发 hydrateFromHtml 进入后台 isolate 解析，同时立刻发并发 ensureLoaded()
    // 让 HTTP 响应在快照提交之前先完成写入 sharedSessionKey 与 longPollingBaseUrl。
    final hydrateFuture = preload.hydrateFromHtml(loginSnapshotHtml);
    final httpFuture = preload.ensureLoaded();

    final results = await Future.wait<dynamic>([hydrateFuture, httpFuture]);
    expect(results[0], isTrue);
    expect(preload.isLoaded, isTrue);
    expect(preload.currentUserSync?['id'], 7);
    expect(preload.sharedSessionKey, isNull);
    expect(preload.longPollingBaseUrl, isNull);
  });
}

class _ImmediateHtmlRuntime implements SiteWebViewRuntime {
  _ImmediateHtmlRuntime(
    CfTestCookieManager cookies, {
    required this.body,
    this.autoRespond = true,
    this.stallCookieBackSync = false,
  }) {
    pool = SharedBrowserResource<SiteWebView>(
      create: () async =>
          SiteWebView()..controller = _ImmediateHtmlController(this, cookies),
      destroy: (_) async {},
    );
  }

  final String body;
  final bool autoRespond;
  final bool stallCookieBackSync;
  late final SharedBrowserResource<SiteWebView> pool;
  final callbacks = <String, void Function(String)>{};
  final _interrupted = Completer<void>();
  int dispatchCount = 0;
  bool didReadCookiesAfterResponse = false;
  int _id = 0;

  @override
  Future<void> get interrupted => _interrupted.future;

  @override
  String nextRequestId() => 'html_req_${++_id}';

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

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

// Windows 通过控制器读取浏览器 Cookie，其他平台通过 CookieManager 读取。
class _ImmediateHtmlController extends CfTestController {
  _ImmediateHtmlController(this.runtime, super.cookies);

  final _ImmediateHtmlRuntime runtime;

  @override
  Future<dynamic> evaluateJavascript({required String source}) async {
    final match = RegExp(r'const requestId = "(html_req_\d+)"')
        .firstMatch(source);
    if (match != null) {
      final id = match.group(1)!;
      runtime.dispatchCount++;
      if (runtime.autoRespond) {
        scheduleMicrotask(() {
          // 请求前的预热照常读取，响应返回后才记录回读并按需模拟挂起。
          cookies.readSnapshot = () async {
            runtime.didReadCookiesAfterResponse = true;
            if (runtime.stallCookieBackSync) {
              return Completer<List<Cookie>>().future;
            }
            return [...cookies.values];
          };
          runtime.callbacks[id]?.call(
            jsonEncode({
              'ok': true,
              'status': 200,
              'body': runtime.body,
              'headers': <String, String>{'content-type': 'text/html'},
            }),
          );
        });
      }
    }
    return null;
  }
}

class _SingleRetryPolicy implements RecoveryPolicy {
  @override
  String get name => 'single_retry_test';

  @override
  bool canHandle(AttemptOutcome outcome) =>
      outcome.attemptIndex == 0 && outcome.error != null;

  @override
  Future<RecoveryDecision> decide(AttemptOutcome outcome) async =>
      const RecoveryRetry(delay: Duration.zero);
}
