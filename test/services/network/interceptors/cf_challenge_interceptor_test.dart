import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/cf_challenge_service.dart';
import 'package:fluxdo/services/cf_clearance_refresh_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/network/cf_channel_trace_probe.dart';
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';
import 'package:fluxdo/services/network/deadline_dio.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:fluxdo/services/network/exceptions/api_exception.dart';
import 'package:fluxdo/services/network/flux_request_spec.dart';
import 'package:fluxdo/services/network/interceptors/cf_challenge_interceptor.dart';
import 'package:fluxdo/services/network/interceptors/error_interceptor.dart';
import 'package:fluxdo/services/network/interceptors/request_scheduler_interceptor.dart';
import 'package:fluxdo/services/network/system_proxy_service.dart';
import 'package:fluxdo/services/network/webview/session_compat_activator.dart';
import 'package:fluxdo/services/network/webview/webview_adapter_settings_service.dart';
import 'package:fluxdo/widgets/common/error_view.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/cf_test_platform.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = CfTestPlatform();
  final jar = CookieJarService();
  final cfService = CfChallengeService();
  late SharedPreferences prefs;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    prefs = await SharedPreferences.getInstance();
    await platform.initialize();
  });
  setUp(() async {
    await platform.reset();
    cfService.resetCooldown();
    cfService.autoVerifyEnabled = true;
    cfService.clearanceResolvedAt.value = null;
  });
  tearDown(() async {
    cfService.resetCooldown();
    cfService.resetSessionCompatibilityDecision();
    cfService.resetHostConnectionsForTesting = null;
    ensureWindowsCertTrustedForTesting = null;
    CfChallengeInterceptor.resetMismatchPromptsForTesting();
    CfChannelTraceProbe.instance.resetForTesting();
    WebViewAdapterSettingsService.instance.resetSessionFallback();
    SystemProxyService.instance.resetForTest();
    await platform.reset();
  });

  Future<void> mount(
    WidgetTester tester, {
    Object? error,
    VoidCallback? onRetry,
  }) => tester.pumpWidget(
    ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: Scaffold(
            body: error == null
                ? null
                : ErrorView(error: error, onRetry: onRetry ?? () {}),
          ),
        ),
      ),
    ),
  );

  Dio client(_ChallengeAdapter adapter) {
    final dio = DeadlineDio(
      BaseOptions(baseUrl: 'https://linux.do'),
      const Duration(seconds: 30),
    )..httpClientAdapter = adapter;
    dio.interceptors.addAll([
      ErrorInterceptor(),
      CfChallengeInterceptor(dio: dio, cookieJarService: jar),
    ]);
    addTearDown(() => dio.close(force: true));
    return dio;
  }

  Future<void> openVerification(WidgetTester tester) async {
    for (var i = 0; i < 20 && platform.webView == null; i++) {
      await tester.pump(const Duration(milliseconds: 10));
    }
    expect(platform.webView, isNotNull);
    platform.webView!.params.onWebViewCreated!(platform.controller.wrapped);
    await tester.pump();
  }

  void finishVerification() {
    platform.webView!.params.onReceivedHttpError!(
      platform.controller.wrapped,
      WebResourceRequest(
        url: WebUri('https://linux.do/challenge'),
        isForMainFrame: true,
      ),
      WebResourceResponse(statusCode: 404),
    );
  }

  void requireInteraction() {
    platform.controller.documentHtml =
        '<html><div class="cf-turnstile"></div></html>';
    platform.webView!.params.onPageCommitVisible!(
      platform.controller.wrapped,
      WebUri('https://linux.do/challenge'),
    );
    unawaited(platform.controller.widgetEvent('interactiveBegin'));
  }

  testWidgets('错误页手动验证直达源站时说明没有出现挑战，并重试原页面', (tester) async {
    var retries = 0;
    await mount(
      tester,
      error: CfChallengeException(),
      onRetry: () => retries++,
    );
    await tester.tap(find.text(S.current.cf_manualVerifyAction));
    await openVerification(tester);
    final snapshot = Completer<List<Cookie>>();
    platform.cookies.readSnapshot = () => snapshot.future;
    finishVerification();
    await tester.pump(const Duration(milliseconds: 200));
    expect(retries, 0);
    expect(find.text(S.current.cf_noChallengeTitle), findsOneWidget);
    expect(find.text(S.current.cfVerify_success), findsNothing);
    snapshot.complete([]);
    await tester.pump();
    expect(retries, 1);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  const ok = (200, false);
  const challenged = (403, true);
  const challenged429 = (429, true);
  const forbidden = (403, false);
  const rateLimited = (429, false);
  for (final (retries, delayedSnapshot) in [
    ([ok], false),
    ([challenged], false),
    ([challenged429], false),
    ([forbidden], false),
    ([rateLimited], false),
    ([challenged, challenged429], false),
    ([challenged, forbidden], false),
    ([ok], true),
  ]) {
    testWidgets('验证后按最后一次重试 $retries 判断恢复（快照延迟=$delayedSnapshot）', (
      tester,
    ) async {
      await mount(tester);
      final adapter = _ChallengeAdapter(retries);
      final dio = client(adapter);
      final useCompat = retries.length > 1;
      if (useCompat) {
        WebViewAdapterSettingsService.instance.enableSessionFallback();
      }

      Response<dynamic>? result;
      Object? failure;
      var completed = false;
      final request = dio
          .get<dynamic>(
            useCompat ? '/latest.json' : '/',
            options: Options(
              headers: {'Accept': useCompat ? 'application/json' : 'text/html'},
            ),
          )
          .then<void>(
            (response) {
              result = response;
              completed = true;
            },
            onError: (Object error) {
              failure = error;
              completed = true;
            },
          );

      await openVerification(tester);
      // 同时等待本轮页面的调用方应拿到与原请求对应的结果。
      final pageResult = cfService.verifyPage(
        presentation: CfVerifyPresentation.blocking,
      );
      Completer<List<Cookie>>? pendingSnapshot;
      if (delayedSnapshot) {
        requireInteraction();
        await tester.pump(const Duration(seconds: 31));
        expect(completed, isFalse, reason: '前台请求应等待人工操作');
        // 验证期间另一路先写回了副本，验证页的 Cookie 快照此刻尚在读取。
        await jar.cookieJar.saveFromResponse(Uri.parse('https://linux.do'), [
          io.Cookie('cf_clearance', 'bootstrap-copy')
            ..domain = '.linux.do'
            ..path = '/',
        ]);
        pendingSnapshot = Completer<List<Cookie>>();
        platform.cookies.readSnapshot = () => pendingSnapshot!.future;
        platform.cookies.values = [cfTestCookie('current-webview-value')];
      }
      finishVerification();
      if (pendingSnapshot != null) {
        await tester.pump(const Duration(seconds: 31));
        expect(
          cfService.clearanceResolvedAt.value,
          isNotNull,
          reason: '入口无盾即可结束页面，不被当前快照读取阻塞',
        );
        expect(adapter.requests, 1, reason: '原生重试需复用当前快照，不能抢发旧 jar');
        expect(completed, isFalse, reason: '同步仍在本轮验证预算内');
        pendingSnapshot.complete(platform.cookies.values);
      }
      for (var i = 0; i < 20 && !completed; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }

      expect(completed, isTrue, reason: '不能再等待 1.5 秒或轮询新 Cookie 才重试');
      await request;
      final page = (await pageResult)!;
      expect(page.round, cfService.verifyRound);
      expect(
        page.stage,
        delayedSnapshot
            ? CfVerificationStage.challengeCleared
            : CfVerificationStage.noChallengeObserved,
      );
      expect(page.interactionRequested, delayedSnapshot);
      expect(adapter.requests, 1 + retries.length);
      expect(
        await jar.getCfClearance(),
        delayedSnapshot ? 'current-webview-value' : isNull,
      );
      if (delayedSnapshot) {
        expect(
          adapter.lastCookieHeader,
          contains('cf_clearance=current-webview-value'),
        );
      }
      final (retryStatus, isChallenge) = retries.last;
      if (retryStatus == 200) {
        expect(result?.statusCode, 200);
        expect(failure, isNull);
        expect(cfService.consecutiveFailures, 0);
        expect(cfService.isInCooldown, isFalse);
      } else {
        expect(result, isNull);
        expect(failure, isA<DioException>());
        final err = failure as DioException;
        expect(err.response?.statusCode, retryStatus);
        expect(err.error is CfChallengeException, isChallenge);
        if (isChallenge) {
          expect((err.error as CfChallengeException).verification, same(page));
        }
        if (retries.last == rateLimited) {
          expect(err.error, isA<RateLimitException>());
        }
        expect(
          err.response?.headers.value('cf-mitigated'),
          isChallenge ? 'challenge' : isNull,
        );
        if (!useCompat) expect(cfService.isInCooldown, isChallenge);
        await mount(tester, error: err);
        expect(
          find.text(S.current.cf_manualVerifyAction),
          isChallenge ? findsOneWidget : findsNothing,
        );
        final message = switch (retries.last) {
          (_, true) => S.current.cf_challengeNotEffective,
          (429, false) => S.current.error_rateLimitedRetryLater,
          _ => S.current.error_forbiddenAccess,
        };
        expect(find.text(message), findsOneWidget);
      }

      // 清理验证页面的原生析构冷却和续期服务启动定时器。
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('并发前台请求独立计算验证时限，等待面板和快照共用两分钟', (tester) async {
    await mount(tester);
    final adapter = _ChallengeAdapter([ok, ok]);
    final dio = client(adapter)
      ..interceptors.insert(0, RequestSchedulerInterceptor());
    final timeout = throwsA(
      isA<DioException>().having(
        (e) => e.error,
        'deadline',
        isA<CallDeadlineExceeded>().having(
          (e) => e.limit,
          'limit',
          const Duration(minutes: 2),
        ),
      ),
    );
    var expired = 0;
    final first = expectLater(
      dio.get<dynamic>('/'),
      timeout,
    ).then((_) => expired++);
    await openVerification(tester);
    requireInteraction();
    final early = expectLater(
      dio.get<dynamic>('/early'),
      timeout,
    ).then((_) => expired++);
    await tester.pump(const Duration(seconds: 60));
    expect(expired, 0);
    expect(adapter.requests, 1);

    final late = dio.get<dynamic>('/late');
    await tester.pump(const Duration(seconds: 5));
    final snapshot = Completer<List<Cookie>>();
    platform.cookies.readSnapshot = () => snapshot.future;
    finishVerification();
    await tester.pump(const Duration(seconds: 2));
    expect(cfService.isVerifying, isFalse);
    final afterClose = dio.get<dynamic>('/after-close');
    await tester.pump(const Duration(seconds: 55));
    expect(expired, 2);
    await Future.wait([first, early]);
    expect(adapter.requests, 1);

    snapshot.complete([]);
    await tester.pump(const Duration(milliseconds: 10));
    expect(adapter.requests, 3);
    expect((await late).statusCode, 200);
    expect((await afterClose).statusCode, 200);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final (description, explicitLimit, isSilent) in [
    ('显式总时限到期', const Duration(seconds: 5), false),
    ('静默请求的显式总时限到期', const Duration(seconds: 5), true),
    ('调用方取消', null, false),
  ]) {
    testWidgets('$description，已结束的请求不会重发', (tester) async {
      await mount(tester);
      final adapter = _ChallengeAdapter([ok]);
      final dio = client(adapter);
      final token = CancelToken();
      final request = dio.get<dynamic>(
        '/',
        cancelToken: token,
        options: Options(
          extra: {
            if (isSilent) FluxRequestKeys.isSilent: true,
            if (explicitLimit != null)
              FluxRequestKeys.callTimeoutMillis: explicitLimit.inMilliseconds,
          },
        ),
      );
      final expected = expectLater(
        request,
        throwsA(
          explicitLimit == null
              ? isA<DioException>().having(
                  (e) => e.type,
                  'type',
                  DioExceptionType.cancel,
                )
              : isA<DioException>().having(
                  (e) => e.error,
                  'deadline',
                  isA<CallDeadlineExceeded>().having(
                    (e) => e.limit,
                    'limit',
                    explicitLimit,
                  ),
                ),
        ),
      );
      await openVerification(tester);
      final snapshot = Completer<List<Cookie>>();
      platform.cookies.readSnapshot = () => snapshot.future;
      finishVerification();
      await tester.pump(explicitLimit ?? const Duration(seconds: 1));
      if (explicitLimit == null) token.cancel();
      await tester.pump();
      await expected;
      snapshot.complete([]);
      await tester.pump(const Duration(seconds: 2));
      expect(adapter.requests, 1);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('开启自动切换开关后，验证无效时免弹窗自动切换并弹出带关闭操作的提示', (tester) async {
    await mount(tester);
    final webViewSettings = WebViewAdapterSettingsService.instance;
    webViewSettings.resetForTest();
    await webViewSettings.initialize(prefs);
    expect(webViewSettings.autoFallbackEnabled, isFalse);
    await webViewSettings.setAutoFallbackEnabled(true);
    addTearDown(() async {
      await webViewSettings.setAutoFallbackEnabled(false);
      webViewSettings.resetForTest();
    });

    // 第 1 次原始请求 403 CF，第 2 次原生重试仍 403 CF，第 3 次自动切换兼容模式后 200
    final adapter = _ChallengeAdapter([challenged, ok]);
    final dio = client(adapter);

    Response<dynamic>? result;
    var completed = false;
    final request = dio
        .get<dynamic>(
          '/latest.json',
          options: Options(headers: {'Accept': 'application/json'}),
        )
        .then<void>((response) {
          result = response;
          completed = true;
        });

    await openVerification(tester);
    finishVerification();
    for (var i = 0; i < 30 && !completed; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(completed, isTrue);
    await request;
    expect(result?.statusCode, 200);
    expect(adapter.requests, 3);
    expect(webViewSettings.sessionFallbackEnabled, isTrue);
    expect(find.text(S.current.cf_sessionCompatTitle), findsNothing);
    // 等待顶部灵动胶囊展开动画完成，按钮进入可点击区域
    await tester.pump(const Duration(milliseconds: 650));
    expect(find.text(S.current.cf_sessionCompatAutoEnabled), findsOneWidget);
    expect(find.text(S.current.cf_sessionCompatCloseAction), findsOneWidget);

    // 点击提示中的关闭按钮：立即退出临时兼容模式并暂停本会话再次自动切换
    await tester.tap(find.text(S.current.cf_sessionCompatCloseAction));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 650));

    expect(webViewSettings.sessionFallbackEnabled, isFalse);
    expect(webViewSettings.canAutoFallbackThisSession, isFalse);
    expect(find.text(S.current.cf_sessionCompatDisabled), findsOneWidget);

    await tester.pump(const Duration(seconds: 7));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('CF 验证完成后在原生重试前仅驱逐主站连接池，多并发请求只驱逐一次并清除出口分裂提醒', (
    tester,
  ) async {
    await mount(tester);
    final events = <String>[];
    final evictedHosts = <String>[];
    cfService.resetHostConnectionsForTesting =
        ({required String host, required String reason}) {
          evictedHosts.add(host);
          events.add('reset:$host');
        };
    CfChannelTraceProbe.instance.exitIpMismatchNotifier.value =
        const CfChannelTraceReport(
          triggerPath: '/',
          triggerStatusCode: 403,
          core: CfTraceChannelSummary(ok: true, statusCode: 200),
          webview: CfTraceChannelSummary(ok: true, statusCode: 200),
          sameIp: false,
          sameColo: true,
          sameHttp: true,
          sameTls: true,
          sameKex: true,
        );

    final adapter = _ConcurrentChallengeAdapter(
      initialChallenges: 2,
      onRetryFetch: () => events.add('retry'),
    );
    final dio = DeadlineDio(
      BaseOptions(baseUrl: 'https://linux.do'),
      const Duration(seconds: 30),
    )..httpClientAdapter = adapter;
    dio.interceptors.addAll([
      ErrorInterceptor(),
      CfChallengeInterceptor(dio: dio, cookieJarService: jar),
    ]);
    addTearDown(() => dio.close(force: true));

    final r1 = dio.get<dynamic>('/latest.json');
    final r2 = dio.get<dynamic>('/top.json');

    await openVerification(tester);
    finishVerification();
    for (var i = 0; i < 30 && adapter.retryCount < 2; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    final responses = await Future.wait([r1, r2]);
    expect(responses[0].statusCode, 200);
    expect(responses[1].statusCode, 200);
    expect(evictedHosts, ['linux.do']);
    expect(events, ['reset:linux.do', 'retry', 'retry']);
    expect(CfChannelTraceProbe.instance.exitIpMismatchNotifier.value, isNull);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('已处于 WebView 兼容模式时，CF 验证完成不驱逐原生连接池', (tester) async {
    await mount(tester);
    final evictedHosts = <String>[];
    cfService.resetHostConnectionsForTesting =
        ({required String host, required String reason}) {
          evictedHosts.add(host);
        };
    WebViewAdapterSettingsService.instance.enableSessionFallback();

    final adapter = _ChallengeAdapter([ok]);
    final dio = client(adapter);
    final request = dio.get<dynamic>(
      '/latest.json',
      options: Options(headers: {'Accept': 'application/json'}),
    );

    await openVerification(tester);
    finishVerification();
    for (var i = 0; i < 30 && adapter.requests < 2; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    final response = await request;
    expect(response.statusCode, 200);
    expect(evictedHosts, isEmpty);

    await tester.pump(const Duration(seconds: 2));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('手动检查直达源站无挑战且无新 Cookie，或 Cookie 同步抛错时，不驱逐站点连接池', (
    tester,
  ) async {
    await mount(tester, error: CfChallengeException(), onRetry: () {});
    final evictedHosts = <String>[];
    cfService.resetHostConnectionsForTesting =
        ({required String host, required String reason}) {
          evictedHosts.add(host);
        };

    // 场景 1：手动检查直接到达源站，无挑战且无新 Cookie
    await tester.tap(find.text(S.current.cf_manualVerifyAction));
    await openVerification(tester);
    finishVerification();
    await tester.pump(const Duration(milliseconds: 200));
    expect(evictedHosts, isEmpty);
    await tester.pump(const Duration(seconds: 5));

    // 场景 2：出现过挑战但 Cookie 同步读取抛错
    await tester.tap(find.text(S.current.cf_manualVerifyAction));
    await openVerification(tester);
    requireInteraction();
    platform.cookies.readSnapshot = () => Future.error(StateError('sync boom'));
    finishVerification();
    await tester.pump(const Duration(milliseconds: 200));
    expect(evictedHosts, isEmpty);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('兼容确认弹窗打开期间不重复弹出口提示条，弹窗取消后才展示出口提示条', (tester) async {
    await mount(tester);
    final settings = NetworkSettingsService.instance;
    final previous = settings.current;
    settings.notifier.value = previous.copyWith(webViewSiteTunnelEnabled: false);
    addTearDown(() => settings.notifier.value = previous);

    final expectSiteTunnel =
        NetworkSettingsService.supportsWebViewSiteTunnel &&
        !settings.webViewUsesCoreMitm;
    final expectedHint = expectSiteTunnel
        ? S.current.cf_exitIpMismatchUseSiteTunnelHint
        : S.current.cf_exitIpMismatchHint;
    final expectedAction = expectSiteTunnel
        ? S.current.cf_exitIpMismatchEnableSiteTunnelAction
        : S.current.cf_exitIpMismatchEnableCompatAction;

    const report = CfChannelTraceReport(
      triggerPath: '/',
      triggerStatusCode: 403,
      core: CfTraceChannelSummary(ok: true, statusCode: 200),
      webview: CfTraceChannelSummary(ok: true, statusCode: 200),
      sameIp: false,
      sameColo: true,
      sameHttp: true,
      sameTls: true,
      sameKex: true,
    );
    CfChannelTraceProbe.instance.exitIpMismatchNotifier.value = report;

    // 弹窗打开期间，触发出口告警不应同时弹出竞争的提示条
    final dialogFuture = cfService.confirmSessionCompatibilityMode();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(S.current.cf_sessionCompatTitle), findsOneWidget);

    CfChallengeInterceptor.notifyChannelMismatchForTesting(report);
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text(expectedHint), findsNothing);

    // 用户点击取消关闭弹窗后，再展示出口不一致提示条
    final cancelLabel = MaterialLocalizations.of(
      tester.element(find.text(S.current.cf_sessionCompatTitle)),
    ).cancelButtonLabel;
    await tester.tap(find.text(cancelLabel));
    await tester.pump();
    expect(await dialogFuture, isFalse);
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text(expectedHint), findsOneWidget);
    expect(find.text(expectedAction), findsOneWidget);

    await tester.pump(const Duration(seconds: 9));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('已开启共用出口后仍检出出口 IP 不一致时，提示条降级推荐开启兼容模式', (tester) async {
    await mount(tester);
    final settings = NetworkSettingsService.instance;
    final previous = settings.current;
    settings.notifier.value = previous.copyWith(webViewSiteTunnelEnabled: true);
    addTearDown(() => settings.notifier.value = previous);

    const report = CfChannelTraceReport(
      triggerPath: '/',
      triggerStatusCode: 403,
      core: CfTraceChannelSummary(ok: true, statusCode: 200),
      webview: CfTraceChannelSummary(ok: true, statusCode: 200),
      sameIp: false,
      sameColo: true,
      sameHttp: true,
      sameTls: true,
      sameKex: true,
    );
    CfChannelTraceProbe.instance.exitIpMismatchNotifier.value = report;

    CfChallengeInterceptor.notifyChannelMismatchForTesting(report);
    await tester.pump(const Duration(milliseconds: 700));
    expect(find.text(S.current.cf_exitIpMismatchHint), findsOneWidget);
    expect(
      find.text(S.current.cf_exitIpMismatchEnableCompatAction),
      findsOneWidget,
    );
    expect(
      find.text(S.current.cf_exitIpMismatchUseSiteTunnelHint),
      findsNothing,
    );

    await tester.pump(const Duration(seconds: 9));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('开启 DoH 且 Windows 证书校验未通过时，统一开启入口不切换兼容模式也不清除告警', (
    tester,
  ) async {
    await mount(tester);
    final settings = NetworkSettingsService.instance;
    final previous = settings.current;
    settings.notifier.value = previous.copyWith(dohEnabled: true);
    addTearDown(() => settings.notifier.value = previous);

    const report = CfChannelTraceReport(
      triggerPath: '/',
      triggerStatusCode: 403,
      core: CfTraceChannelSummary(ok: true, statusCode: 200),
      webview: CfTraceChannelSummary(ok: true, statusCode: 200),
      sameIp: false,
      sameColo: true,
      sameHttp: true,
      sameTls: true,
      sameKex: true,
    );
    CfChannelTraceProbe.instance.exitIpMismatchNotifier.value = report;
    var certChecks = 0;
    ensureWindowsCertTrustedForTesting = (_) async {
      certChecks++;
      return false;
    };

    final enabled = await enableSessionCompatFromExitIpNotice();
    expect(enabled, isFalse);
    expect(certChecks, 1);
    expect(WebViewAdapterSettingsService.instance.sessionFallbackEnabled, isFalse);
    expect(CfChannelTraceProbe.instance.exitIpMismatchNotifier.value, same(report));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('开启 DoH 且 Windows 证书校验未通过时，前台确认弹窗点确定也不会开启兼容模式', (
    tester,
  ) async {
    await mount(tester);
    final settings = NetworkSettingsService.instance;
    final previous = settings.current;
    settings.notifier.value = previous.copyWith(dohEnabled: true);
    addTearDown(() => settings.notifier.value = previous);

    var certChecks = 0;
    ensureWindowsCertTrustedForTesting = (_) async {
      certChecks++;
      return false;
    };

    // 第 1 次 403 CF，第 2 次原生重试仍 403 CF，弹窗确认后被证书检查拦下
    final adapter = _ChallengeAdapter([challenged, ok]);
    final dio = client(adapter);
    Object? failure;
    var completed = false;
    final request = dio
        .get<dynamic>(
          '/latest.json',
          options: Options(headers: {'Accept': 'application/json'}),
        )
        .then<void>(
          (_) => completed = true,
          onError: (Object error) {
            failure = error;
            completed = true;
          },
        );

    await openVerification(tester);
    finishVerification();
    for (
      var i = 0;
      i < 30 && find.text(S.current.cf_sessionCompatTitle).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(find.text(S.current.cf_sessionCompatTitle), findsOneWidget);

    await tester.tap(find.text(S.current.cf_sessionCompatEnable));
    for (var i = 0; i < 30 && !completed; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await request;

    expect(certChecks, 1);
    expect(WebViewAdapterSettingsService.instance.sessionFallbackEnabled, isFalse);
    expect(adapter.requests, 2);
    expect(failure, isA<DioException>());

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('开启 DoH 且 Windows 证书校验未通过时，自动切换开关也不会开启兼容模式', (
    tester,
  ) async {
    await mount(tester);
    final settings = NetworkSettingsService.instance;
    final previous = settings.current;
    settings.notifier.value = previous.copyWith(dohEnabled: true);
    final webViewSettings = WebViewAdapterSettingsService.instance;
    webViewSettings.resetForTest();
    await webViewSettings.initialize(prefs);
    await webViewSettings.setAutoFallbackEnabled(true);
    addTearDown(() async {
      settings.notifier.value = previous;
      await webViewSettings.setAutoFallbackEnabled(false);
      webViewSettings.resetForTest();
    });

    var certChecks = 0;
    ensureWindowsCertTrustedForTesting = (_) async {
      certChecks++;
      return false;
    };

    // 第 1 次 403 CF，第 2 次原生重试仍 403 CF，自动切换前被证书检查拦下
    final adapter = _ChallengeAdapter([challenged, ok]);
    final dio = client(adapter);
    Object? failure;
    var completed = false;
    final request = dio
        .get<dynamic>(
          '/latest.json',
          options: Options(headers: {'Accept': 'application/json'}),
        )
        .then<void>(
          (_) => completed = true,
          onError: (Object error) {
            failure = error;
            completed = true;
          },
        );

    await openVerification(tester);
    finishVerification();
    for (var i = 0; i < 30 && !completed; i++) {
      await tester.pump(const Duration(milliseconds: 20));
    }
    await request;

    expect(certChecks, 1);
    expect(webViewSettings.sessionFallbackEnabled, isFalse);
    expect(adapter.requests, 2);
    expect(failure, isA<DioException>());

    await tester.pump(const Duration(seconds: 5));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final autoFallback in [false, true]) {
    testWidgets(
      '开启 DoH 时，两条并发请求共用同一次 Windows 证书检查（autoFallback=$autoFallback）',
      (tester) async {
        await mount(tester);
        final settings = NetworkSettingsService.instance;
        final previous = settings.current;
        settings.notifier.value = previous.copyWith(dohEnabled: true);
        final webViewSettings = WebViewAdapterSettingsService.instance;
        webViewSettings.resetForTest();
        await webViewSettings.initialize(prefs);
        if (autoFallback) {
          await webViewSettings.setAutoFallbackEnabled(true);
        }
        addTearDown(() async {
          settings.notifier.value = previous;
          await webViewSettings.setAutoFallbackEnabled(false);
          webViewSettings.resetForTest();
        });

        var certChecks = 0;
        final certGate = Completer<bool>();
        ensureWindowsCertTrustedForTesting = (_) {
          certChecks++;
          return certGate.future;
        };

        // 两条并发请求：首次均 403 CF，共用验证后重试仍均 403 CF
        final adapter = _AlwaysChallengedAdapter();
        final dio = DeadlineDio(
          BaseOptions(baseUrl: 'https://linux.do'),
          const Duration(seconds: 30),
        )..httpClientAdapter = adapter;
        dio.interceptors.addAll([
          ErrorInterceptor(),
          CfChallengeInterceptor(dio: dio, cookieJarService: jar),
        ]);
        addTearDown(() => dio.close(force: true));

        final failures = <Object>[];
        final r1 = dio
            .get<dynamic>(
              '/latest.json',
              options: Options(headers: {'Accept': 'application/json'}),
            )
            .then<void>((_) {}, onError: failures.add);
        final r2 = dio
            .get<dynamic>(
              '/top.json',
              options: Options(headers: {'Accept': 'application/json'}),
            )
            .then<void>((_) {}, onError: failures.add);

        await openVerification(tester);
        finishVerification();

        if (!autoFallback) {
          for (
            var i = 0;
            i < 30 &&
                find.text(S.current.cf_sessionCompatTitle).evaluate().isEmpty;
            i++
          ) {
            await tester.pump(const Duration(milliseconds: 20));
          }
          expect(find.text(S.current.cf_sessionCompatTitle), findsOneWidget);
          await tester.tap(find.text(S.current.cf_sessionCompatEnable));
        }

        for (var i = 0; i < 30 && certChecks == 0; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        // 再多推进几帧，确认两条并发请求只触发一次证书检查
        await tester.pump(const Duration(milliseconds: 100));
        expect(certChecks, 1);
        expect(failures, isEmpty);

        certGate.complete(false);
        for (var i = 0; i < 30 && failures.length < 2; i++) {
          await tester.pump(const Duration(milliseconds: 20));
        }
        await Future.wait([r1, r2]);

        expect(certChecks, 1);
        expect(failures, hasLength(2));
        expect(webViewSettings.sessionFallbackEnabled, isFalse);

        await tester.pump(const Duration(seconds: 5));
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  testWidgets('静默请求短窗口连续复发时保留胶囊，并提示开启兼容模式且可一键生效', (
    tester,
  ) async {
    await mount(tester);
    var probeCalls = 0;
    CfChannelTraceProbe.instance.configureForTesting(
      canProbeCore: () => true,
      coreFetcher: (_) async {
        probeCalls++;
        return const CfTraceRawResult(
          ok: true,
          statusCode: 200,
          body: 'ip=212.107.30.206\ncolo=NRT\nhttp=http/2\ntls=TLSv1.3\nkex=X25519\n',
        );
      },
      webViewFetcher: (_) async => const CfTraceRawResult(
        ok: true,
        statusCode: 200,
        body: 'ip=212.107.30.206\ncolo=NRT\nhttp=http/2\ntls=TLSv1.3\nkex=X25519\n',
      ),
    );

    // 预置前 1 次短窗口复发（模拟刚过完两轮验证，紧接着第 2 次短窗口复发）
    final now = DateTime.now();
    cfService.noteVerificationResolved(round: 101, now: now);
    cfService.noteChallengeDetected(now: now.add(const Duration(seconds: 2)));
    cfService.noteVerificationResolved(
      round: 102,
      now: now.add(const Duration(seconds: 5)),
    );

    final dio = client(_ChallengeAdapter([ok]));
    final request = dio.post<dynamic>(
      '/topics/timings',
      options: Options(extra: {FluxRequestKeys.isSilent: true}),
    );

    await openVerification(tester);
    expect(cfService.presentationNotifier.value, CfVerifyPresentation.pill);
    for (
      var i = 0;
      i < 30 && find.text(S.current.cf_rapidRechallengeHint).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(probeCalls, 1);
    expect(find.text(S.current.cf_rapidRechallengeHint), findsOneWidget);
    expect(
      find.text(S.current.cf_exitIpMismatchEnableCompatAction),
      findsOneWidget,
    );

    // 等待提示条入场动画完成后再点击「开启兼容」，验证可一键切入临时兼容模式并重置复发计数
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text(S.current.cf_exitIpMismatchEnableCompatAction));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(WebViewAdapterSettingsService.instance.sessionFallbackEnabled, isTrue);
    expect(cfService.rapidRechallengeCount, 0);

    finishVerification();
    await tester.pump(const Duration(milliseconds: 200));
    final response = await request;
    expect(response.statusCode, 200);

    await tester.pump(const Duration(seconds: 9));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('短窗口连续复发时若双通道探测检出出口不一致，优先展示出口告警不重复弹复发提示', (
    tester,
  ) async {
    await mount(tester);
    CfChannelTraceProbe.instance.configureForTesting(
      canProbeCore: () => true,
      coreFetcher: (_) async => const CfTraceRawResult(
        ok: true,
        statusCode: 200,
        body: 'ip=212.107.30.206\ncolo=NRT\nhttp=http/2\ntls=TLSv1.3\nkex=X25519\n',
      ),
      webViewFetcher: (_) async => const CfTraceRawResult(
        ok: true,
        statusCode: 200,
        body: 'ip=212.107.30.198\ncolo=NRT\nhttp=http/2\ntls=TLSv1.3\nkex=X25519\n',
      ),
    );

    final now = DateTime.now();
    cfService.noteVerificationResolved(round: 201, now: now);
    cfService.noteChallengeDetected(now: now.add(const Duration(seconds: 2)));
    cfService.noteVerificationResolved(
      round: 202,
      now: now.add(const Duration(seconds: 5)),
    );

    final dio = client(_ChallengeAdapter([ok]));
    final request = dio.post<dynamic>(
      '/topics/timings',
      options: Options(extra: {FluxRequestKeys.isSilent: true}),
    );

    final settings = NetworkSettingsService.instance;
    final expectedHint =
        NetworkSettingsService.supportsWebViewSiteTunnel &&
            !settings.current.webViewSiteTunnelEnabled &&
            !settings.webViewUsesCoreMitm
        ? S.current.cf_exitIpMismatchUseSiteTunnelHint
        : S.current.cf_exitIpMismatchHint;

    await openVerification(tester);
    for (
      var i = 0;
      i < 30 && find.text(expectedHint).evaluate().isEmpty;
      i++
    ) {
      await tester.pump(const Duration(milliseconds: 20));
    }

    expect(find.text(expectedHint), findsOneWidget);
    expect(find.text(S.current.cf_rapidRechallengeHint), findsNothing);

    finishVerification();
    await tester.pump(const Duration(milliseconds: 200));
    await request;

    await tester.pump(const Duration(seconds: 9));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('验证放行后按生产冷却延后重启 CfClearanceRefreshService，且可被新一轮验证取消', (
    tester,
  ) async {
    await mount(tester);
    await CfClearanceRefreshService().resetForTest();
    final previousDelay = cfService.refreshRestartCooldownForTesting;
    cfService.refreshRestartCooldownForTesting = null;
    addTearDown(() async {
      cfService.refreshRestartCooldownForTesting = previousDelay;
      cfService.cancelPendingRefreshRestartForTesting();
      await CfClearanceRefreshService().resetForTest();
    });

    final dio = client(_ChallengeAdapter([ok]));
    final request = dio.get<dynamic>('/latest.json');
    await openVerification(tester);
    finishVerification();
    await tester.pump(const Duration(milliseconds: 200));
    expect((await request).statusCode, 200);

    // 5 秒内不应急于重建续期 WebView
    await tester.pump(const Duration(seconds: 5));
    expect(CfClearanceRefreshService().shouldBeRunningForTest, isFalse);

    // 超过 21.2s 后自动恢复期望运行态（无 sitekey 时不会触碰 HeadlessWebView）
    await tester.pump(const Duration(seconds: 17));
    expect(CfClearanceRefreshService().shouldBeRunningForTest, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _AlwaysChallengedAdapter implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    return ResponseBody.fromString(
      '<html>challenge</html>',
      403,
      headers: {
        Headers.contentTypeHeader: ['text/html'],
        'cf-mitigated': ['challenge'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ConcurrentChallengeAdapter implements HttpClientAdapter {
  _ConcurrentChallengeAdapter({
    required this.initialChallenges,
    required this.onRetryFetch,
  });

  final int initialChallenges;
  final VoidCallback onRetryFetch;
  int _requests = 0;
  int retryCount = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    _requests++;
    if (_requests <= initialChallenges) {
      return ResponseBody.fromString(
        '<html>challenge</html>',
        403,
        headers: {
          Headers.contentTypeHeader: ['text/html'],
          'cf-mitigated': ['challenge'],
        },
      );
    }
    retryCount++;
    onRetryFetch();
    return ResponseBody.fromString(
      '{}',
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _ChallengeAdapter implements HttpClientAdapter {
  _ChallengeAdapter(this.retries);

  final List<(int, bool)> retries;
  int requests = 0;
  String? lastCookieHeader;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    lastCookieHeader = options.headers['Cookie']?.toString();
    final (status, challenge) = ++requests == 1
        ? (403, true)
        : retries[requests - 2];
    return ResponseBody.fromString(
      challenge ? '<html>challenge</html>' : '{}',
      status,
      headers: {
        Headers.contentTypeHeader: [
          challenge ? 'text/html' : 'application/json',
        ],
        if (challenge) 'cf-mitigated': ['challenge'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
