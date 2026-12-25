import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/cf_challenge_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cf_test_platform.dart';

/// 验证页打不开时的自愈行为（10s 主文档未提交自动重载、2s 主框架加载出错重试）
/// 以及「页面没打开」收场不计入连续失败次数与冷却期的回归测试。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = CfTestPlatform();
  const verifyUrl = 'https://linux.do/challenge';
  const challengeHtml =
      '<html><body><div id="challenge-stage"></div></body></html>';

  setUpAll(platform.initialize);
  setUp(() async {
    await platform.reset();
    CfChallengeService().resetCooldown();
  });
  tearDown(() async {
    CfChallengeService().resetCooldown();
    await platform.reset();
  });

  Future<BuildContext> mountHost(WidgetTester tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    late BuildContext hostContext;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: Builder(
              builder: (context) {
                hostContext = context;
                return const Scaffold(body: SizedBox.expand());
              },
            ),
          ),
        ),
      ),
    );
    return hostContext;
  }

  Future<Future<CfVerificationState?>> startVerifyRound(
    WidgetTester tester, {
    required BuildContext context,
    CfVerifyPresentation presentation = CfVerifyPresentation.blocking,
  }) async {
    final future = CfChallengeService().verifyPage(
      context: context,
      presentation: presentation,
    );
    // 不推进假时钟，仅排空微任务直到验证页插入 Overlay 并创建 WebView。
    for (var i = 0; i < 10 && platform.webView == null; i++) {
      await tester.pump();
    }
    expect(platform.webView, isNotNull);
    platform.webView!.params.onWebViewCreated!(platform.controller.wrapped);
    await tester.pump();
    return future;
  }

  Future<void> drainRoundCooldown(WidgetTester tester) async {
    // 排空 _postCleanupCooldown（1200ms），让 _isVerifying 回到 false。
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
  }

  Future<void> unmount(WidgetTester tester) async {
    await drainRoundCooldown(tester);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  }

  Future<void> elapseSeconds(WidgetTester tester, int seconds) async {
    for (var i = 0; i < seconds; i++) {
      await tester.pump(const Duration(seconds: 1));
    }
  }

  void emitLoadError({
    required bool isMainFrame,
    String url = verifyUrl,
    WebResourceErrorType? type,
    String description = 'lookup failed',
  }) {
    platform.webView!.params.onReceivedError!(
      platform.controller.wrapped,
      WebResourceRequest(url: WebUri(url), isForMainFrame: isMainFrame),
      WebResourceError(
        type: type ?? WebResourceErrorType.HOST_LOOKUP,
        description: description,
      ),
    );
  }

  void commitChallengeDocument() {
    platform.controller.documentHtml = challengeHtml;
    platform.webView!.params.onPageCommitVisible!(
      platform.controller.wrapped,
      WebUri(verifyUrl),
    );
  }

  testWidgets('主文档 10 秒未提交重载一次，再 10 秒仍未提交按加载失败收场且不计失败次数', (tester) async {
    final service = CfChallengeService();
    final context = await mountHost(tester);
    final roundFuture = await startVerifyRound(
      tester,
      context: context,
      presentation: CfVerifyPresentation.blocking,
    );

    // 9 秒时还未到点，不重载也不报错。
    await elapseSeconds(tester, 9);
    expect(platform.controller.reloadCalls, 0);
    expect(service.pageState.value?.stage, CfVerificationStage.opening);

    // 满 10 秒自动重载恰好一次，期间不闪错误态。
    await elapseSeconds(tester, 1);
    expect(platform.controller.reloadCalls, 1);
    expect(service.pageState.value?.stage, CfVerificationStage.opening);

    // 重载后 9 秒仍未提交：仍不触发第二次重载，也不提前收场。
    await elapseSeconds(tester, 9);
    expect(platform.controller.reloadCalls, 1);
    expect(service.pageState.value?.stage, CfVerificationStage.opening);

    // 重载后再满 10 秒仍未提交：按现有加载失败路径收场，连续失败次数与冷却期均未变化。
    await elapseSeconds(tester, 1);
    final result = await roundFuture;
    expect(result, isNotNull);
    expect(result!.stage, CfVerificationStage.loadFailed);
    expect(result.pageReady, isFalse);
    expect(result.failedBeforeReady, isTrue);
    expect(platform.controller.reloadCalls, 1);
    expect(service.consecutiveFailures, 0);
    expect(service.isInCooldown, isFalse);

    await unmount(tester);
  });

  testWidgets('自动重载取消在途加载时补发的 onLoadStop 不算页面已打开，第二个 10 秒照样兜底', (tester) async {
    final service = CfChallengeService();
    final context = await mountHost(tester);
    final roundFuture = await startVerifyRound(
      tester,
      context: context,
      presentation: CfVerifyPresentation.blocking,
    );

    await elapseSeconds(tester, 10);
    expect(platform.controller.reloadCalls, 1);
    // 自动重载是重新打开验证入口，而不是 reload()。
    expect(platform.controller.lastLoadedUrl, verifyUrl);

    // 真机上重新打开入口会取消还没提交的那次加载，WebView 随即为它补发 onLoadStop。
    platform.webView!.params.onLoadStop!(
      platform.controller.wrapped,
      WebUri(verifyUrl),
    );
    await tester.pump();
    expect(service.pageState.value?.pageReady, isFalse);

    // 新的加载仍然没提交：再过 10 秒按加载失败收场，不计入失败次数。
    await elapseSeconds(tester, 10);
    final result = await roundFuture;
    expect(result!.stage, CfVerificationStage.loadFailed);
    expect(result.pageReady, isFalse);
    expect(platform.controller.reloadCalls, 1);
    expect(service.consecutiveFailures, 0);
    expect(service.isInCooldown, isFalse);

    await unmount(tester);
  });

  testWidgets('自动重载后新文档正常提交，随后的 onLoadStop 照常处理', (tester) async {
    final service = CfChallengeService();
    final context = await mountHost(tester);
    final roundFuture = await startVerifyRound(
      tester,
      context: context,
      presentation: CfVerifyPresentation.foreground,
    );

    await elapseSeconds(tester, 10);
    expect(platform.controller.reloadCalls, 1);
    platform.webView!.params.onLoadStop!(
      platform.controller.wrapped,
      WebUri(verifyUrl),
    );
    await tester.pump();
    expect(service.pageState.value?.pageReady, isFalse);

    commitChallengeDocument();
    await tester.pump();
    expect(service.pageState.value?.pageReady, isTrue);

    // 提交之后计时器已取消：再过 10 秒不会重载，也不会按加载失败收场。
    await elapseSeconds(tester, 10);
    expect(platform.controller.reloadCalls, 1);
    expect(
      service.pageState.value?.stage,
      isNot(CfVerificationStage.loadFailed),
    );

    // 到达源站正常结束。
    platform.webView!.params.onReceivedHttpError!(
      platform.controller.wrapped,
      WebResourceRequest(url: WebUri(verifyUrl), isForMainFrame: true),
      WebResourceResponse(
        statusCode: 404,
        headers: {'content-type': 'text/html'},
      ),
    );
    await tester.pump();
    final result = await roundFuture;
    expect(result?.reachedOrigin, isTrue);

    await unmount(tester);
  });

  testWidgets('主框架加载出错 2 秒后自动重载一次，重载后再出错收场且不计失败次数', (tester) async {
    final service = CfChallengeService();
    final context = await mountHost(tester);
    final roundFuture = await startVerifyRound(
      tester,
      context: context,
      presentation: CfVerifyPresentation.blocking,
    );

    emitLoadError(isMainFrame: true, description: 'ERR_CONNECTION_RESET');
    await tester.pump();
    // 2 秒等待期内保持「打开中/检查中」，不闪错误态，也未触发重载。
    expect(platform.controller.reloadCalls, 0);
    expect(service.pageState.value?.stage, CfVerificationStage.opening);

    // 等待期内浏览器上报的错误页提交回调与重复错误不能打断重试或误判页面已就绪。
    platform.webView!.params.onPageCommitVisible!(
      platform.controller.wrapped,
      WebUri(verifyUrl),
    );
    emitLoadError(isMainFrame: true, description: 'ERR_CONNECTION_RESET');
    await tester.pump(const Duration(seconds: 1));
    expect(platform.controller.reloadCalls, 0);
    expect(service.pageState.value?.stage, CfVerificationStage.opening);

    // 满 2 秒后自动重载恰好一次。
    await tester.pump(const Duration(seconds: 1));
    expect(platform.controller.reloadCalls, 1);
    expect(service.pageState.value?.stage, CfVerificationStage.opening);

    // 重载后再次主框架出错：不再重载，按现有路径收场，且不计入失败次数。
    emitLoadError(isMainFrame: true, description: 'ERR_CONNECTION_REFUSED');
    await tester.pump();
    final result = await roundFuture;
    expect(result, isNotNull);
    expect(result!.stage, CfVerificationStage.loadFailed);
    expect(result.loadErrorDescription, 'ERR_CONNECTION_REFUSED');
    expect(result.pageReady, isFalse);
    expect(platform.controller.reloadCalls, 1);
    expect(service.consecutiveFailures, 0);
    expect(service.isInCooldown, isFalse);

    await unmount(tester);
  });

  testWidgets('子框架加载出错不触发自动重载，也不提前报错', (tester) async {
    final service = CfChallengeService();
    final context = await mountHost(tester);
    final roundFuture = await startVerifyRound(
      tester,
      context: context,
      presentation: CfVerifyPresentation.blocking,
    );

    emitLoadError(
      isMainFrame: false,
      url: 'https://challenges.cloudflare.com/cdn-cgi/challenge-platform/h/b',
      description: 'ERR_CONNECTION_TIMED_OUT',
    );
    await elapseSeconds(tester, 5);
    expect(platform.controller.reloadCalls, 0);
    expect(service.pageState.value?.stage, CfVerificationStage.opening);

    // 之后主文档正常到达源站结束验证。
    platform.webView!.params.onReceivedHttpError!(
      platform.controller.wrapped,
      WebResourceRequest(url: WebUri(verifyUrl), isForMainFrame: true),
      WebResourceResponse(
        statusCode: 404,
        headers: {'content-type': 'text/html'},
      ),
    );
    await tester.pump();
    final result = await roundFuture;
    expect(result?.reachedOrigin, isTrue);
    expect(platform.controller.reloadCalls, 0);

    await unmount(tester);
  });

  testWidgets('主文档超时重载过一次后，主框架再出错不再二次重载', (tester) async {
    final service = CfChallengeService();
    final context = await mountHost(tester);
    final roundFuture = await startVerifyRound(
      tester,
      context: context,
      presentation: CfVerifyPresentation.blocking,
    );

    await elapseSeconds(tester, 10);
    expect(platform.controller.reloadCalls, 1);

    emitLoadError(isMainFrame: true, description: 'ERR_NAME_NOT_RESOLVED');
    await tester.pump();
    final result = await roundFuture;
    expect(result, isNotNull);
    expect(result!.stage, CfVerificationStage.loadFailed);
    expect(platform.controller.reloadCalls, 1);
    expect(service.consecutiveFailures, 0);

    await unmount(tester);
  });

  testWidgets('主框架出错重载过一次后，10 秒未提交不再二次重载', (tester) async {
    final service = CfChallengeService();
    final context = await mountHost(tester);
    final roundFuture = await startVerifyRound(
      tester,
      context: context,
      presentation: CfVerifyPresentation.blocking,
    );

    emitLoadError(isMainFrame: true, description: 'ERR_CONNECTION_ABORTED');
    await elapseSeconds(tester, 2);
    expect(platform.controller.reloadCalls, 1);

    // 重载后 10 秒仍未提交：不再自动重载第二次，直接加载失败收场。
    await elapseSeconds(tester, 10);
    final result = await roundFuture;
    expect(result, isNotNull);
    expect(result!.stage, CfVerificationStage.loadFailed);
    expect(platform.controller.reloadCalls, 1);
    expect(service.consecutiveFailures, 0);

    await unmount(tester);
  });

  testWidgets('挑战页正常打开但未通过仍计入连续失败次数并触发冷却，页面未打开连续失败不触发冷却', (tester) async {
    final service = CfChallengeService();
    final context = await mountHost(tester);

    // 连续 3 轮页面都没打开：不计失败次数，不进冷却。
    for (var i = 0; i < 3; i++) {
      platform.webView = null;
      final roundFuture = await startVerifyRound(
        tester,
        context: context,
        presentation: CfVerifyPresentation.blocking,
      );
      await elapseSeconds(tester, 20);
      final result = await roundFuture;
      expect(result?.stage, CfVerificationStage.loadFailed);
      expect(service.consecutiveFailures, 0);
      expect(service.isInCooldown, isFalse);
      await drainRoundCooldown(tester);
    }

    // 挑战页正常打开后在 pill 模式下超时未通过：每轮都计入失败次数，满 3 次进入冷却。
    for (var expected = 1; expected <= 3; expected++) {
      platform.webView = null;
      final roundFuture = await startVerifyRound(
        tester,
        context: context,
        presentation: CfVerifyPresentation.pill,
      );
      commitChallengeDocument();
      await tester.pump();
      // 8s 后台检查超时 -> 胶囊切到等待点按，60s 后放弃收场。
      await elapseSeconds(tester, 9);
      await elapseSeconds(tester, 61);
      final result = await roundFuture;
      expect(result, isNotNull);
      expect(result!.stage, CfVerificationStage.timedOut);
      expect(result.pageReady, isTrue);
      expect(result.failedBeforeReady, isFalse);
      expect(service.consecutiveFailures, expected);
      expect(service.isInCooldown, expected >= 3);
      await drainRoundCooldown(tester);
    }

    await unmount(tester);
  });

  testWidgets('主文档在 10 秒内正常提交后取消计时器，不会误重载', (tester) async {
    final context = await mountHost(tester);
    final roundFuture = await startVerifyRound(
      tester,
      context: context,
      presentation: CfVerifyPresentation.foreground,
    );

    await elapseSeconds(tester, 4);
    commitChallengeDocument();
    await tester.pump();

    // 超过最初的 10 秒以及更长时间，均不会误触发自动重载。
    await elapseSeconds(tester, 15);
    expect(platform.controller.reloadCalls, 0);

    // 到达源站正常结束。
    platform.webView!.params.onReceivedHttpError!(
      platform.controller.wrapped,
      WebResourceRequest(url: WebUri(verifyUrl), isForMainFrame: true),
      WebResourceResponse(
        statusCode: 404,
        headers: {'content-type': 'text/html'},
      ),
    );
    await tester.pump();
    final result = await roundFuture;
    expect(result?.reachedOrigin, isTrue);
    expect(platform.controller.reloadCalls, 0);

    await unmount(tester);
  });

  testWidgets('用户手动点重新加载不占用自动重载名额，并重新开始 10 秒计时', (tester) async {
    final service = CfChallengeService();
    final context = await mountHost(tester);
    final roundFuture = await startVerifyRound(
      tester,
      context: context,
      presentation: CfVerifyPresentation.foreground,
    );

    // 6 秒时用户手动点「重新加载」。
    await elapseSeconds(tester, 6);
    expect(platform.controller.reloadCalls, 0);
    await tester.tap(find.byTooltip(S.current.common_refresh));
    await tester.pump();
    expect(platform.controller.reloadCalls, 1);

    // 距最初创建满 10 秒（距手动重载仅 4 秒）：不能触发自动重载。
    await elapseSeconds(tester, 4);
    expect(platform.controller.reloadCalls, 1);

    // 距手动重载满 10 秒：自动重载名额仍在，触发自动重载一次。
    await elapseSeconds(tester, 6);
    expect(platform.controller.reloadCalls, 2);
    expect(find.text(S.current.cf_cannotOpenVerifyPage), findsNothing);

    // 自动重载后再满 10 秒仍未提交：前台展示加载失败并允许退出，退出不计失败次数。
    await elapseSeconds(tester, 10);
    expect(platform.controller.reloadCalls, 2);
    expect(find.text(S.current.cf_cannotOpenVerifyPage), findsOneWidget);

    // 真机上 WebView 自带的错误页这时还会回调提交与加载结束，不能把它当成验证页已打开。
    platform.webView!.params.onPageCommitVisible!(
      platform.controller.wrapped,
      WebUri(verifyUrl),
    );
    platform.webView!.params.onLoadStop!(
      platform.controller.wrapped,
      WebUri(verifyUrl),
    );
    await tester.pump();
    expect(service.pageState.value?.pageReady, isFalse);
    expect(find.text(S.current.cf_cannotOpenVerifyPage), findsOneWidget);

    await tester.tap(find.byTooltip(S.current.common_exit));
    await tester.pump();
    await tester.tap(find.widgetWithText(TextButton, S.current.common_exit));
    await tester.pump();
    final result = await roundFuture;
    expect(result?.stage, CfVerificationStage.cancelled);
    expect(result?.pageReady, isFalse);
    expect(service.consecutiveFailures, 0);
    expect(service.isInCooldown, isFalse);

    await unmount(tester);
  });

  test('整轮超时但页面从未进入可验证状态时判定为 failedBeforeReady', () {
    final neverReadyTimeout = const CfVerificationState.opening(
      1,
    ).withStage(CfVerificationStage.timedOut);
    expect(neverReadyTimeout.pageReady, isFalse);
    expect(neverReadyTimeout.failedBeforeReady, isTrue);

    final readyTimeout = const CfVerificationState.opening(
      1,
    ).withStage(CfVerificationStage.timedOut, pageReady: true);
    expect(readyTimeout.pageReady, isTrue);
    expect(readyTimeout.failedBeforeReady, isFalse);

    final readyLoadFailed = const CfVerificationState.opening(
      1,
    ).withStage(CfVerificationStage.loadFailed, pageReady: true);
    expect(readyLoadFailed.failedBeforeReady, isTrue);
  });
}
