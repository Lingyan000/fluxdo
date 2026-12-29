import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/cf_challenge_service.dart';
import 'package:fluxdo/services/cf_clearance_refresh_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/network/adapters/adapter_log_metadata.dart';
import 'package:fluxdo/services/network/adapters/platform_adapter.dart';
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
        child: AppWindow(
          navigatorKey: navigatorKey,
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: FluxScaffold(
            body: error == null
                ? null
                : ErrorView(error: error, onRetry: onRetry ?? () {}),
          ),
        ),
      ),
    ),
  );

  Dio client(HttpClientAdapter adapter) {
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
    platform.webView!.params.onWebViewCreated!(platform.controller);
    await tester.pump();
  }

  void finishVerification() {
    platform.webView!.params.onReceivedHttpError!(
      platform.controller,
      WebResourceRequest(
        url: Uri.parse('https://linux.do/challenge'),
        isForMainFrame: true,
      ),
      WebResourceResponse(statusCode: 404),
    );
  }

  // Windows 切回 WebView 适配器前要等待验证页的 1.2 秒销毁冷却。
  // 先让验证完成并注册计时器，再推进虚拟时钟，重试本身的时限仍单独检查。
  Future<void> pumpWebViewTeardown(WidgetTester tester) async {
    if (!io.Platform.isWindows) return;
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 1200));
  }

  void requireInteraction() {
    platform.controller.documentHtml =
        '<html><div class="cf-turnstile"></div></html>';
    platform.webView!.params.onPageCommitVisible!(
      platform.controller,
      Uri.parse('https://linux.do/challenge'),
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
      if (useCompat) await pumpWebViewTeardown(tester);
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

  testWidgets('排队请求取消后立即解除验证监听，不影响其他等待者', (tester) async {
    await mount(tester);
    final page = cfService.verifyPage(presentation: CfVerifyPresentation.pill);
    await openVerification(tester);
    final adapter = _ChallengeAdapter([ok]);
    final dio = client(adapter)
      ..interceptors.insert(0, RequestSchedulerInterceptor());
    final first = CancelToken();
    final second = CancelToken();
    Future<void> wait(CancelToken token) => expectLater(
      dio.get<dynamic>('/queued', cancelToken: token),
      throwsA(
        isA<DioException>().having(
          (e) => e.type,
          'type',
          DioExceptionType.cancel,
        ),
      ),
    );
    // 测试宿主没有其他进度订阅，直接核对全局通知器是否还留着请求的监听。
    // ignore: invalid_use_of_protected_member
    bool listening() => cfService.inProgressNotifier.hasListeners;
    expect(listening(), isFalse);
    final one = wait(first);
    final two = wait(second);
    await tester.pump(const Duration(milliseconds: 20));
    final queued = listening();
    first.cancel();
    await tester.pump(const Duration(milliseconds: 20));
    final stillWaiting = listening();
    second.cancel();
    await tester.pump(const Duration(milliseconds: 20));
    await Future.wait([one, two]);
    expect(queued, isTrue);
    expect(stillWaiting, isTrue);
    expect(listening(), isFalse);
    expect(cfService.isVerifying, isTrue);
    expect(adapter.requests, 0);

    finishVerification();
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await page;
    expect(cfService.isVerifying, isFalse);
    expect(adapter.requests, 0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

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
    await pumpWebViewTeardown(tester);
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
    await pumpWebViewTeardown(tester);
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
    final cancelLabel = ControlLocalizations.of(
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
    await pumpWebViewTeardown(tester);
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

  for (final windows in [false, true]) {
    final expected = windows ? 'Windows 保持静默续期关闭' : '其他平台延后恢复静默续期';
    testWidgets('验证放行后按生产冷却处理，$expected', (tester) async {
      await mount(tester);
      final refresh = CfClearanceRefreshService();
      await refresh.resetForTest();
      refresh.debugIsWindowsOverride = windows;
      final previousDelay = cfService.refreshRestartCooldownForTesting;
      cfService.refreshRestartCooldownForTesting = null;
      addTearDown(() async {
        cfService.refreshRestartCooldownForTesting = previousDelay;
        cfService.cancelPendingRefreshRestartForTesting();
        await refresh.resetForTest();
      });

      final dio = client(_ChallengeAdapter([ok]));
      final request = dio.get<dynamic>('/latest.json');
      await openVerification(tester);
      finishVerification();
      await tester.pump(const Duration(milliseconds: 200));
      expect((await request).statusCode, 200);

      await tester.pump(const Duration(seconds: 5));
      expect(refresh.shouldBeRunningForTest, isFalse);

      // 经过验证页销毁和续期冷却。没有 sitekey 时仅检查运行意图。
      await tester.pump(const Duration(seconds: 17));
      expect(refresh.shouldBeRunningForTest, !windows);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('已处于临时兼容模式且重试仍遇挑战时，不重复重放且不关闭临时兼容模式', (tester) async {
    await mount(tester);
    final webViewSettings = WebViewAdapterSettingsService.instance;
    await webViewSettings.initialize(prefs);
    webViewSettings.enableSessionFallback();

    final adapter = _ChallengeAdapter(
      [(403, true), (403, true)],
      adapterName: AdapterType.webview.name,
    );
    final dio = client(adapter);
    Object? failure;
    final request = dio.get<dynamic>('/latest.json').then<void>(
      (_) {},
      onError: (Object error) => failure = error,
    );
    await openVerification(tester);
    finishVerification();
    await tester.pump(const Duration(seconds: 2));
    await request;

    expect(
      failure,
      isA<DioException>().having(
        (e) => e.error,
        '验证无效异常',
        isA<CfVerificationIneffectiveException>(),
      ),
    );
    // 仅初始请求 + 验证后 1 次重试，不再做第 3 次冗余兼容重放。
    expect(adapter.requests, 2);
    expect(webViewSettings.sessionFallbackEnabled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('并发请求同时触发临时兼容模式时，后失败的一方不会关闭先成功一方的临时兼容模式', (tester) async {
    await mount(tester);
    final webViewSettings = WebViewAdapterSettingsService.instance;
    await webViewSettings.initialize(prefs);
    await webViewSettings.setAutoFallbackEnabled(true);

    final compatAGate = Completer<void>();
    final compatBGate = Completer<void>();
    final adapter = _ConcurrentCompatFallbackAdapter(
      onCompatFetch: (path) async {
        if (path == '/a.json') {
          await compatAGate.future;
          return true;
        }
        await compatBGate.future;
        return false;
      },
    );
    final dio = client(adapter);
    Response<dynamic>? responseA;
    Object? errorB;
    final reqA = dio.get<dynamic>('/a.json').then<void>((r) => responseA = r);
    final reqB = dio
        .get<dynamic>('/b.json')
        .then<void>((_) {}, onError: (Object e) => errorB = e);

    await openVerification(tester);
    finishVerification();
    await tester.pump(const Duration(seconds: 2));
    compatAGate.complete();
    await tester.pump();
    compatBGate.complete();
    await tester.pump(const Duration(seconds: 2));
    await Future.wait([reqA, reqB]);

    expect(responseA?.statusCode, 200);
    expect(errorB, isA<DioException>());
    expect(webViewSettings.sessionFallbackEnabled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('并发请求中同伴先成功确认兼容模式后，原激活者失败也不会回滚关闭临时兼容模式', (tester) async {
    await mount(tester);
    final webViewSettings = WebViewAdapterSettingsService.instance;
    await webViewSettings.initialize(prefs);
    await webViewSettings.setAutoFallbackEnabled(true);

    final activateFirst = Completer<void>();
    final failActivatorAfterPeerSucceeds = Completer<void>();
    final adapter = _ConcurrentCompatFallbackAdapter(
      onCompatFetch: (path) async {
        if (path == '/activator.json') {
          if (!activateFirst.isCompleted) activateFirst.complete();
          await failActivatorAfterPeerSucceeds.future;
          return false;
        }
        await activateFirst.future;
        return true;
      },
    );
    final dio = client(adapter);
    Object? activatorError;
    Response<dynamic>? peerResponse;
    final reqActivator = dio
        .get<dynamic>('/activator.json')
        .then<void>((_) {}, onError: (Object e) => activatorError = e);
    final reqPeer = dio
        .get<dynamic>('/peer.json')
        .then<void>((r) => peerResponse = r);

    await openVerification(tester);
    finishVerification();
    await tester.pump(const Duration(seconds: 2));
    await reqPeer;
    expect(peerResponse?.statusCode, 200);
    expect(webViewSettings.sessionFallbackEnabled, isTrue);

    failActivatorAfterPeerSucceeds.complete();
    await tester.pump(const Duration(seconds: 2));
    await reqActivator;

    expect(activatorError, isA<DioException>());
    expect(webViewSettings.sessionFallbackEnabled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('并发请求中激活者先失败、同伴后成功时，保留临时兼容模式并展示关闭操作提示', (tester) async {
    await mount(tester);
    final webViewSettings = WebViewAdapterSettingsService.instance;
    await webViewSettings.initialize(prefs);
    await webViewSettings.setAutoFallbackEnabled(true);

    final activatorEntered = Completer<void>();
    final peerEntered = Completer<void>();
    final releasePeer = Completer<void>();
    final adapter = _ConcurrentCompatFallbackAdapter(
      onCompatFetch: (path) async {
        if (path == '/activator.json') {
          if (!activatorEntered.isCompleted) activatorEntered.complete();
          await peerEntered.future;
          return false;
        }
        await activatorEntered.future;
        if (!peerEntered.isCompleted) peerEntered.complete();
        await releasePeer.future;
        return true;
      },
    );
    final dio = client(adapter);
    Object? activatorError;
    Response<dynamic>? peerResponse;
    final reqActivator = dio
        .get<dynamic>('/activator.json')
        .then<void>((_) {}, onError: (Object e) => activatorError = e);
    final reqPeer = dio
        .get<dynamic>('/peer.json')
        .then<void>((r) => peerResponse = r);

    await openVerification(tester);
    finishVerification();
    await tester.pump(const Duration(seconds: 2));
    await reqActivator;
    // 激活者先失败，但同代同伴仍在途，临时兼容模式不能被提前关闭。
    expect(activatorError, isA<DioException>());
    expect(webViewSettings.sessionFallbackEnabled, isTrue);

    releasePeer.complete();
    await tester.pump(const Duration(seconds: 2));
    await reqPeer;

    expect(peerResponse?.statusCode, 200);
    expect(webViewSettings.sessionFallbackEnabled, isTrue);
    expect(find.text(S.current.cf_sessionCompatCloseAction), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('旧波次迟到的确认不能锁住新一代临时兼容模式的失败回滚', () {
    final settings = WebViewAdapterSettingsService.instance;
    addTearDown(settings.resetForTest);

    final gen1A = settings.joinOrActivateSessionFallback(autoFallback: true);
    final gen1B = settings.joinOrActivateSessionFallback(autoFallback: true);
    expect(gen1A, isNotNull);
    expect(gen1B, gen1A);

    // 用户手动关闭第 1 代，随后新波次开启第 2 代。
    settings.disableSessionFallback();
    final gen2 = settings.joinOrActivateSessionFallback(autoFallback: false);
    expect(gen2, isNotNull);
    expect(gen2, isNot(gen1A));

    // 第 1 代迟到的同伴调用 confirm，不得确认第 2 代也不得弹提示。
    final staleConfirm = settings.confirmSessionFallback(gen1B);
    expect(staleConfirm.shouldPrompt, isFalse);

    // 第 2 代唯一参与者失败后仍能正常回滚关闭。
    expect(settings.releaseFailedSessionFallback(gen2), isTrue);
    expect(settings.sessionFallbackEnabled, isFalse);
  });

  testWidgets('同伴首次重试在派发瞬间命中激活者刚开启的未确认临时兼容并成功，激活者随后失败不误关且展示关闭提示', (
    tester,
  ) async {
    await mount(tester);
    final webViewSettings = WebViewAdapterSettingsService.instance;
    await webViewSettings.initialize(prefs);
    await webViewSettings.setAutoFallbackEnabled(true);

    final activatorInCompat = Completer<void>();
    final releaseActivator = Completer<void>();
    final peerSucceededFirstRetry = Completer<void>();
    final nativeInner = _FirstRetryPeersWebViewAdapter(
      activatorInCompat: activatorInCompat,
      releaseActivator: releaseActivator,
      peerSucceededFirstRetry: peerSucceededFirstRetry,
      isWebViewLane: false,
    );
    final webViewLane = _FirstRetryPeersWebViewAdapter(
      activatorInCompat: activatorInCompat,
      releaseActivator: releaseActivator,
      peerSucceededFirstRetry: peerSucceededFirstRetry,
      isWebViewLane: true,
    );
    final adapter = createWebViewAwareAdapterForTesting(
      inner: nativeInner,
      createWebViewAdapter: () => webViewLane,
    );
    final dio = client(adapter);
    Object? activatorError;
    Response<dynamic>? peerResponse;
    final reqActivator = dio
        .get<dynamic>('/activator.json')
        .then<void>((_) {}, onError: (Object e) => activatorError = e);
    final reqPeer = dio
        .get<dynamic>('/peer.json')
        .then<void>((r) => peerResponse = r);

    await openVerification(tester);
    finishVerification();
    await tester.pump(const Duration(seconds: 2));
    await peerSucceededFirstRetry.future;

    // 激活者随后失败，同伴首次重试在派发期已绑定并确认该代，模式保持开启且展示关闭提示。
    releaseActivator.complete();
    await tester.pump(const Duration(seconds: 2));
    await Future.wait([reqActivator, reqPeer]);

    expect(activatorError, isA<DioException>());
    expect(peerResponse?.statusCode, 200);
    expect(webViewSettings.sessionFallbackEnabled, isTrue);
    expect(find.text(S.current.cf_sessionCompatCloseAction), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('旧代首次重试在派发期已绑定旧代，旧代关闭并开启新代后迟到返回 200 不得误确认新代', (tester) async {
    await mount(tester);
    final webViewSettings = WebViewAdapterSettingsService.instance;
    await webViewSettings.initialize(prefs);
    await webViewSettings.setAutoFallbackEnabled(true);

    final activatorInCompat = Completer<void>();
    final releasePeer = Completer<void>();
    final peerEnteredWebView = Completer<void>();
    final nativeInner = _FirstRetryPeersWebViewAdapter(
      activatorInCompat: activatorInCompat,
      releaseActivator: Completer<void>()..complete(),
      peerSucceededFirstRetry: Completer<void>(),
      isWebViewLane: false,
    );
    final webViewLane = _FirstRetryPeersWebViewAdapter(
      activatorInCompat: activatorInCompat,
      releaseActivator: Completer<void>()..complete(),
      peerSucceededFirstRetry: peerEnteredWebView,
      releasePeerResponse: releasePeer,
      isWebViewLane: true,
    );
    final adapter = createWebViewAwareAdapterForTesting(
      inner: nativeInner,
      createWebViewAdapter: () => webViewLane,
    );
    final dio = client(adapter);
    final reqActivator = dio
        .get<dynamic>('/activator.json')
        .then<void>((_) {}, onError: (_) {});
    Response<dynamic>? peerResponse;
    final reqPeer = dio
        .get<dynamic>('/peer.json')
        .then<void>((r) => peerResponse = r);

    await openVerification(tester);
    finishVerification();
    await tester.pump(const Duration(seconds: 2));
    await peerEnteredWebView.future;
    await reqActivator;

    // 模拟用户手动关闭旧代后，新一轮激活了第 2 代临时兼容。
    webViewSettings.disableSessionFallback();
    final gen2 = webViewSettings.joinOrActivateSessionFallback(
      autoFallback: false,
    );
    expect(gen2, isNotNull);

    // 放行旧代同伴的 200 响应：其派发期绑定的旧代号与 gen2 不匹配，不得确认 gen2。
    releasePeer.complete();
    await tester.pump(const Duration(seconds: 2));
    await reqPeer;
    expect(peerResponse?.statusCode, 200);

    // gen2 自己的参与者失败后应正常回滚关闭。
    expect(webViewSettings.releaseFailedSessionFallback(gen2), isTrue);
    expect(webViewSettings.sessionFallbackEnabled, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('试用期间开启持久兼容后失败释放，随后关闭持久开关不会残留临时兼容态', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final settings = WebViewAdapterSettingsService.instance;
    settings.resetForTest();
    await settings.initialize(prefs);
    addTearDown(settings.resetForTest);

    final gen = settings.joinOrActivateSessionFallback(autoFallback: true);
    expect(gen, isNotNull);
    expect(settings.sessionFallbackEnabled, isTrue);

    // 试用期间用户打开持久化兼容开关。
    await settings.setEnabled(true);
    expect(settings.effectiveEnabled, isTrue);

    // 试用失败释放应清理内部未确认的临时兼容标志，不影响持久开关。
    expect(settings.releaseFailedSessionFallback(gen), isTrue);
    expect(settings.sessionFallbackEnabled, isFalse);
    expect(settings.effectiveEnabled, isTrue);

    // 随后用户关闭持久化开关，effectiveEnabled 立即归零。
    await settings.setEnabled(false);
    expect(settings.effectiveEnabled, isFalse);
  });

  testWidgets('首次重试预登记 A 代后、实际派发前换代为 B，走 WebView 成功时重绑并确认 B 代', (tester) async {
    await mount(tester);
    final webViewSettings = WebViewAdapterSettingsService.instance;
    await webViewSettings.initialize(prefs);

    int? genA;
    int? genB;
    int? preDispatchGen;
    var switchedGeneration = false;
    var webViewRequests = 0;
    final nativeInner = _AlwaysChallengedAdapter();
    final webViewLane = _ClosureAdapter((options) async {
      webViewRequests++;
      setRequestAdapterLogName(options, AdapterType.webview.name);
      return ResponseBody.fromString(
        '{"ok":true}',
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    });
    final aware = createWebViewAwareAdapterForTesting(
      inner: nativeInner,
      createWebViewAdapter: () => webViewLane,
    );
    final dio = DeadlineDio(
      BaseOptions(baseUrl: 'https://linux.do'),
      const Duration(seconds: 30),
    )..httpClientAdapter = aware;
    dio.interceptors.addAll([
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (!switchedGeneration &&
              options.extra[WebViewAdapterSettingsService
                      .bindSessionFallbackOnDispatchExtraKey] ==
                  true) {
            switchedGeneration = true;
            // 记录首次重试准备阶段已预登记的 A 代，随后模拟排队期间 A 代关闭、B 代开启。
            preDispatchGen =
                options.extra[WebViewAdapterSettingsService
                        .sessionFallbackGenerationExtraKey]
                    as int?;
            webViewSettings.disableSessionFallback();
            genB = webViewSettings.joinOrActivateSessionFallback(
              autoFallback: true,
            );
          }
          handler.next(options);
        },
      ),
      ErrorInterceptor(),
      CfChallengeInterceptor(dio: dio, cookieJarService: jar),
    ]);
    addTearDown(() => dio.close(force: true));

    // 首请求走原生触发 CF 403，进入验证等待。
    final request = dio.get<dynamic>('/rebind-on-dispatch.json');
    await openVerification(tester);

    // 验证结束前，模拟并发同伴激活尚未确认的 A 代临时兼容，使本请求首次重试预登记 A 代。
    genA = webViewSettings.joinOrActivateSessionFallback(autoFallback: true);
    expect(genA, isNotNull);

    finishVerification();
    await tester.pump(const Duration(seconds: 2));

    final response = await request;
    expect(response.statusCode, 200);
    expect(switchedGeneration, isTrue);
    expect(preDispatchGen, genA);
    expect(genB, isNotNull);
    expect(genB, isNot(genA));
    expect(webViewRequests, 1);

    // 派发期应已重绑到 B 代并由本次成功确认 B 代；因此 B 代的另一参与者失败后，
    // B 代不得被回滚关闭。
    expect(webViewSettings.releaseFailedSessionFallback(genB), isFalse);
    expect(webViewSettings.sessionFallbackEnabled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('二次重放进入临时兼容 A 代后、实际派发前换代为 B，走 WebView 成功时重绑并确认 B 代', (
    tester,
  ) async {
    await mount(tester);
    final webViewSettings = WebViewAdapterSettingsService.instance;
    await webViewSettings.initialize(prefs);
    await webViewSettings.setAutoFallbackEnabled(true);

    int? preDispatchGenA;
    int? genB;
    var switchedOnSecondReplay = false;
    var webViewRequests = 0;
    final nativeInner = _AlwaysChallengedAdapter();
    final webViewLane = _ClosureAdapter((options) async {
      webViewRequests++;
      setRequestAdapterLogName(options, AdapterType.webview.name);
      return ResponseBody.fromString(
        '{"ok":true}',
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
    });
    final aware = createWebViewAwareAdapterForTesting(
      inner: nativeInner,
      createWebViewAdapter: () => webViewLane,
    );
    final dio = DeadlineDio(
      BaseOptions(baseUrl: 'https://linux.do'),
      const Duration(seconds: 30),
    )..httpClientAdapter = aware;
    dio.interceptors.addAll([
      InterceptorsWrapper(
        onRequest: (options, handler) {
          // 首次原生重试仍返回 403 后，二次重放会激活 A 代并携带
          // sessionFallbackGenerationExtraKey + bindSessionFallbackOnDispatchExtraKey。
          final gen =
              options.extra[WebViewAdapterSettingsService
                      .sessionFallbackGenerationExtraKey]
                  as int?;
          if (!switchedOnSecondReplay &&
              gen != null &&
              options.extra[WebViewAdapterSettingsService
                      .bindSessionFallbackOnDispatchExtraKey] ==
                  true) {
            switchedOnSecondReplay = true;
            preDispatchGenA = gen;
            webViewSettings.disableSessionFallback();
            genB = webViewSettings.joinOrActivateSessionFallback(
              autoFallback: true,
            );
          }
          handler.next(options);
        },
      ),
      ErrorInterceptor(),
      CfChallengeInterceptor(dio: dio, cookieJarService: jar),
    ]);
    addTearDown(() => dio.close(force: true));

    final request = dio.get<dynamic>('/rebind-second-replay.json');
    await openVerification(tester);
    finishVerification();
    await tester.pump(const Duration(seconds: 2));

    final response = await request;
    expect(response.statusCode, 200);
    expect(switchedOnSecondReplay, isTrue);
    expect(preDispatchGenA, isNotNull);
    expect(genB, isNotNull);
    expect(genB, isNot(preDispatchGenA));
    expect(webViewRequests, 1);

    // 二次重放派发时已重绑到 B 代并由 200 响应确认 B 代；B 代另一参与者失败后不关闭 B 代。
    expect(webViewSettings.releaseFailedSessionFallback(genB), isFalse);
    expect(webViewSettings.sessionFallbackEnabled, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _ClosureAdapter implements HttpClientAdapter {
  _ClosureAdapter(this._onFetch);

  final Future<ResponseBody> Function(RequestOptions options) _onFetch;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => _onFetch(options);

  @override
  void close({bool force = false}) {}
}

class _FirstRetryPeersWebViewAdapter implements HttpClientAdapter {
  _FirstRetryPeersWebViewAdapter({
    required this.activatorInCompat,
    required this.releaseActivator,
    required this.peerSucceededFirstRetry,
    required this.isWebViewLane,
    this.releasePeerResponse,
  });

  final Completer<void> activatorInCompat;
  final Completer<void> releaseActivator;
  final Completer<void> peerSucceededFirstRetry;
  final Completer<void>? releasePeerResponse;
  final bool isWebViewLane;
  final Map<String, int> _counts = {};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final path = options.uri.path;
    final count = (_counts[path] ?? 0) + 1;
    _counts[path] = count;

    if (!isWebViewLane) {
      // 原生通道：首轮和激活者首次重试均返回 CF 挑战，促使激活者切入临时兼容模式。
      setRequestAdapterLogName(options, AdapterType.core.name);
      return ResponseBody.fromString(
        '<html>challenge</html>',
        403,
        headers: {
          Headers.contentTypeHeader: ['text/html'],
          'cf-mitigated': ['challenge'],
        },
      );
    }

    if (path == '/activator.json') {
      // 激活者进入兼容重放，等同伴首次重试走 WebView 后自己失败。
      if (!activatorInCompat.isCompleted) activatorInCompat.complete();
      await releaseActivator.future;
      return ResponseBody.fromString(
        '<html>challenge</html>',
        403,
        headers: {
          Headers.contentTypeHeader: ['text/html'],
          'cf-mitigated': ['challenge'],
        },
      );
    }

    // 同伴首次重试命中 WebView 通道。
    await activatorInCompat.future;
    if (!peerSucceededFirstRetry.isCompleted) {
      peerSucceededFirstRetry.complete();
    }
    if (releasePeerResponse != null) {
      await releasePeerResponse!.future;
    }
    return ResponseBody.fromString(
      '{"ok":true}',
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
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
  _ChallengeAdapter(this.retries, {this.adapterName});

  final List<(int, bool)> retries;
  final String? adapterName;
  int requests = 0;
  String? lastCookieHeader;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (adapterName != null) {
      setRequestAdapterLogName(options, adapterName!);
    }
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

class _ConcurrentCompatFallbackAdapter implements HttpClientAdapter {
  _ConcurrentCompatFallbackAdapter({required this.onCompatFetch});

  final Future<bool> Function(String path) onCompatFetch;
  final Map<String, int> _attemptsByPath = {};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final attempt = (_attemptsByPath[options.path] ?? 0) + 1;
    _attemptsByPath[options.path] = attempt;
    // 第 1 次初始请求与第 2 次原生重试均模拟 CF 403；第 3 次为兼容重放。
    if (attempt <= 2) {
      setRequestAdapterLogName(options, AdapterType.core.name);
      return ResponseBody.fromString(
        '<html>challenge</html>',
        403,
        headers: {
          Headers.contentTypeHeader: ['text/html'],
          'cf-mitigated': ['challenge'],
        },
      );
    }
    setRequestAdapterLogName(options, AdapterType.webview.name);
    final ok = await onCompatFetch(options.path);
    return ResponseBody.fromString(
      ok ? '{}' : '<html>challenge</html>',
      ok ? 200 : 403,
      headers: {
        Headers.contentTypeHeader: [ok ? 'application/json' : 'text/html'],
        if (!ok) 'cf-mitigated': ['challenge'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}
