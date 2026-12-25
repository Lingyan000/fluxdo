import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/cf_auto_tap/cf_native_click.dart';
import 'package:fluxdo/services/cf_auto_tap/cf_tap_policy.dart';
import 'package:fluxdo/services/cf_challenge_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';
import 'package:fluxdo/widgets/draggable_floating_pill.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/cf_test_platform.dart';

/// 验证页接入自动点击后的时序：点击期间不升级展示，点不成按原路径交给用户。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = CfTestPlatform();
  const verifyUrl = 'https://linux.do/challenge';
  const challengeHtml =
      '<html><body><div id="challenge-stage"></div></body></html>';
  const nativeChannel = MethodChannel('com.fluxdo/cf_native_click');
  final checkbox = jsonEncode({
    'ok': true,
    'x': 40,
    'y': 300,
    'vw': 400,
    'vh': 800,
    'source': 'iframe',
  });

  /// 原生端收到的点按（viewId, nx, ny）；返回值由 [nativeReply] 决定
  final taps = <(Object?, double, double)>[];
  FutureOr<Map<String, Object?>> nativeReply = {'ok': true};

  setUpAll(platform.initialize);
  setUp(() async {
    await platform.reset();
    taps.clear();
    nativeReply = {'ok': true};
    CfAutoTap.debugSupportedOverride = true;
    CfAutoTap.enabled = true;
    CfTapPolicy.debugReactionDelayOverride = Duration.zero;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, (call) async {
          final args = Map<String, Object?>.from(call.arguments as Map);
          taps.add((
            args['viewId'],
            (args['nx'] as num).toDouble(),
            (args['ny'] as num).toDouble(),
          ));
          return nativeReply;
        });
  });
  tearDown(() async {
    CfAutoTap.enabled = false;
    CfAutoTap.debugSupportedOverride = null;
    CfTapPolicy.debugReactionDelayOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(nativeChannel, null);
    await platform.reset();
  });

  Future<void> mount(
    WidgetTester tester, {
    required List<bool> results,
    required CfVerifyPresentation presentation,
    VoidCallback? onPromote,
    ValueChanged<CfVerificationState>? onStateChanged,
    ValueChanged<CfVerificationState>? onPageResult,
  }) async {
    // 弹出面板时会加载偏好，保持与测试中设置的开关一致。
    SharedPreferences.setMockInitialValues({
      'pref_auto_tap_cf_checkbox': CfAutoTap.enabled,
    });
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: MaterialApp(
            navigatorKey: navigatorKey,
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: CfChallengePage(
              verifyUrl: verifyUrl,
              oldCfClearanceValue: 'old',
              presentation: ValueNotifier(presentation),
              onStateChanged: onStateChanged,
              onResult: results.add,
              onPageResult: onPageResult,
              onPromoteRequest: onPromote,
            ),
          ),
        ),
      ),
    );
    platform.webView!.params.onWebViewCreated!(platform.controller);
    await tester.pump();
  }

  Future<void> startChallenge(WidgetTester tester) async {
    platform.controller.documentHtml = challengeHtml;
    platform.webView!.params.onPageCommitVisible!(
      platform.controller,
      Uri.parse(verifyUrl),
    );
    await tester.pump();
  }

  void startNavigation() {
    platform.webView!.params.onLoadStart!(
      platform.controller,
      Uri.parse(verifyUrl),
    );
  }

  void blockedResponse({bool challengeHeader = true}) {
    platform.webView!.params.onReceivedHttpError!(
      platform.controller,
      WebResourceRequest(url: Uri.parse(verifyUrl), isForMainFrame: true),
      WebResourceResponse(
        statusCode: 403,
        headers: challengeHeader ? {'cf-mitigated': 'challenge'} : {},
      ),
    );
  }

  Future<void> reloadChallenge(WidgetTester tester) async {
    startNavigation();
    blockedResponse();
    await startChallenge(tester);
  }

  void reachOrigin() {
    platform.webView!.params.onReceivedHttpError!(
      platform.controller,
      WebResourceRequest(url: Uri.parse(verifyUrl), isForMainFrame: true),
      WebResourceResponse(
        statusCode: 404,
        headers: {'content-type': 'text/html'},
      ),
    );
  }

  Future<void> elapse(WidgetTester tester, Duration duration) async {
    const step = Duration(milliseconds: 100);
    for (var t = Duration.zero; t < duration; t += step) {
      await tester.pump(step);
    }
  }

  Future<void> unmount(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    // 让有界探测退出，并让点按后「等反馈」的计时器走完
    await tester.pump(CfTapPolicy.effectWindow);
  }

  testWidgets('设置关闭时不定位也不点，交互信号照旧立即交给用户', (tester) async {
    CfAutoTap.enabled = false;
    platform.controller.tapLocation = checkbox;
    var promoted = 0;
    await mount(
      tester,
      results: [],
      presentation: CfVerifyPresentation.blocking,
      onPromote: () => promoted++,
    );
    await startChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    expect(promoted, 1);
    expect(platform.controller.locateCalls, 0);
    expect(taps, isEmpty);
    await unmount(tester);
  });

  testWidgets('点中后拿到 clearance：全程不弹面板，只往验证页 WebView 点一次', (tester) async {
    platform.controller.tapLocation = checkbox;
    final results = <bool>[];
    final states = <CfVerificationState>[];
    var promoted = 0;
    await mount(
      tester,
      results: results,
      presentation: CfVerifyPresentation.blocking,
      onPromote: () => promoted++,
      onStateChanged: states.add,
    );
    await startChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    expect(taps, [(7, 0.1, 0.375)]);
    expect(promoted, 0);

    await platform.controller.widgetEvent('interactiveEnd');
    await elapse(tester, const Duration(seconds: 2));
    expect(promoted, 0);
    expect(
      states.map((s) => s.stage),
      isNot(contains(CfVerificationStage.interactionRequired)),
    );

    reachOrigin();
    await tester.pump();
    expect(results, [true]);
    expect(promoted, 0);
    expect(taps, hasLength(1));
    await unmount(tester);
  });

  testWidgets('定位不到勾选框：不点，重试完按原路径弹面板', (tester) async {
    platform.controller.tapLocation = jsonEncode({
      'ok': false,
      'reason': 'not_found',
    });
    final states = <CfVerificationState>[];
    var promoted = 0;
    await mount(
      tester,
      results: [],
      presentation: CfVerifyPresentation.blocking,
      onPromote: () => promoted++,
      onStateChanged: states.add,
    );
    await startChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    expect(promoted, 0);
    await elapse(tester, const Duration(seconds: 2));
    expect(platform.controller.locateCalls, CfTapPolicy.locateAttempts);
    expect(taps, isEmpty);
    expect(promoted, 1);
    expect(states.last.stage, CfVerificationStage.interactionRequired);
    await unmount(tester);
  });

  testWidgets('点了一直没反馈：有限次重试后弹面板', (tester) async {
    platform.controller.tapLocation = checkbox;
    var promoted = 0;
    await mount(
      tester,
      results: [],
      presentation: CfVerifyPresentation.blocking,
      onPromote: () => promoted++,
    );
    await startChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await elapse(tester, const Duration(seconds: 3));
    expect(promoted, 0);
    await elapse(tester, const Duration(seconds: 2));
    expect(taps, hasLength(CfTapPolicy.maxAttemptsPerRound));
    expect(promoted, 1);
    await unmount(tester);
  });

  testWidgets('原生端找不到目标 WebView：立即交给用户', (tester) async {
    platform.controller.tapLocation = checkbox;
    nativeReply = {'ok': false, 'reason': 'view_not_found'};
    var promoted = 0;
    await mount(
      tester,
      results: [],
      presentation: CfVerifyPresentation.blocking,
      onPromote: () => promoted++,
    );
    await startChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    await tester.pump();
    expect(taps, hasLength(1));
    expect(promoted, 1);
    await unmount(tester);
  });

  for (final native in [false, true]) {
    testWidgets('${native ? '原生点击' : '定位'}回调挂起：超时交给用户，迟到的结果不再触发点击', (
      tester,
    ) async {
      final pending = Completer<Map<String, Object?>>();
      platform.controller.tapLocation = native ? checkbox : pending.future;
      if (native) nativeReply = pending.future;
      final results = <bool>[];
      var promoted = 0;
      await mount(
        tester,
        results: results,
        presentation: CfVerifyPresentation.blocking,
        onPromote: () => promoted++,
      );
      await startChallenge(tester);
      await platform.controller.widgetEvent('interactiveBegin');
      await tester.pump();
      expect(promoted, 0);
      await elapse(tester, CfTapPolicy.platformTimeout);
      expect(promoted, 1);
      pending.complete(native ? {'ok': true} : jsonDecode(checkbox));
      await elapse(tester, CfTapPolicy.clearanceWait);
      expect(platform.controller.locateCalls, 1);
      expect(taps, hasLength(native ? 1 : 0));
      expect(promoted, 1);
      expect(results, isEmpty);
      await unmount(tester);
    });
  }

  testWidgets('定位时交互已经结束：不重复提示勾选，仍需等回源', (tester) async {
    final results = <bool>[];
    var promoted = 0;
    await mount(
      tester,
      results: results,
      presentation: CfVerifyPresentation.blocking,
      onPromote: () => promoted++,
    );
    await startChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    platform.cookies.values = [cfTestCookie('fresh')];
    await platform.controller.widgetEvent('interactiveEnd');
    await elapse(tester, CfTapPolicy.clearanceWait);
    expect(taps, isEmpty);
    expect(promoted, 0);
    expect(results, isEmpty);
    expect(CfChallengeService().autoTapSuspended(), isFalse);
    reachOrigin();
    expect(results, [true]);
    await unmount(tester);
  });

  testWidgets('点中后迟迟没有 clearance：等满窗口再弹面板', (tester) async {
    platform.controller.tapLocation = checkbox;
    var promoted = 0;
    await mount(
      tester,
      results: [],
      presentation: CfVerifyPresentation.blocking,
      onPromote: () => promoted++,
    );
    await startChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    await platform.controller.widgetEvent('interactiveEnd');
    await elapse(
      tester,
      CfTapPolicy.clearanceWait - const Duration(milliseconds: 300),
    );
    expect(promoted, 0);
    await elapse(tester, const Duration(milliseconds: 500));
    expect(promoted, 1);
    await unmount(tester);
  });

  testWidgets('pill 等级：点击与等 clearance 期间后台预算到点也不露「需要操作」胶囊', (
    tester,
  ) async {
    platform.controller.tapLocation = checkbox;
    final results = <bool>[];
    await mount(
      tester,
      results: results,
      presentation: CfVerifyPresentation.pill,
    );
    await startChallenge(tester);
    await elapse(tester, const Duration(seconds: 6));
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    await platform.controller.widgetEvent('interactiveEnd');
    // 后台预算 8 s 已过，仍在等 clearance
    await elapse(tester, const Duration(seconds: 4));
    expect(find.text(S.current.cf_backgroundNeedsAction), findsNothing);
    expect(results, isEmpty);

    reachOrigin();
    await tester.pump();
    expect(results, [true]);
    expect(find.byType(DraggableFloatingPill), findsNothing);
    await unmount(tester);
  });

  testWidgets('hidden 等级：点不成按原样静默放弃', (tester) async {
    platform.controller.tapLocation = jsonEncode({
      'ok': false,
      'reason': 'masked',
    });
    final results = <bool>[];
    await mount(
      tester,
      results: results,
      presentation: CfVerifyPresentation.hidden,
    );
    await startChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    expect(results, isEmpty);
    await elapse(tester, const Duration(seconds: 2));
    expect(results, [false]);
    expect(find.byType(DraggableFloatingPill), findsNothing);
    await unmount(tester);
  });

  testWidgets('点击期间页面跳走：作废这次点击，不再交给用户', (tester) async {
    platform.controller.tapLocation = jsonEncode({
      'ok': false,
      'reason': 'not_found',
    });
    var promoted = 0;
    await mount(
      tester,
      results: [],
      presentation: CfVerifyPresentation.blocking,
      onPromote: () => promoted++,
    );
    await startChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump(const Duration(milliseconds: 300));
    platform.webView!.params.onLoadStart!(
      platform.controller,
      Uri.parse(verifyUrl),
    );
    await elapse(tester, const Duration(seconds: 2));
    expect(promoted, 0);
    await unmount(tester);
  });

  for (final native in [false, true]) {
    Future<void> restartWhilePending(
      WidgetTester tester, {
      required bool reload,
    }) async {
      final pending = Completer<Map<String, Object?>>();
      platform.controller.tapLocation = native ? checkbox : pending.future;
      if (native) nativeReply = pending.future;
      final results = <bool>[];
      var promoted = 0;
      await mount(
        tester,
        results: results,
        presentation: CfVerifyPresentation.blocking,
        onPromote: () => promoted++,
      );
      await startChallenge(tester);
      await platform.controller.widgetEvent('interactiveBegin');
      await tester.pump();
      expect(platform.controller.locateCalls, 1);
      expect(taps, hasLength(native ? 1 : 0));

      if (reload) {
        await reloadChallenge(tester);
      } else {
        await platform.controller.widgetEvent('fail', code: '200500');
      }
      platform.controller.tapLocation = checkbox;
      nativeReply = {'ok': true};
      await platform.controller.widgetEvent('interactiveBegin');
      await tester.pump();
      // 旧定位无需等待，已送出的点按必须先结束。
      expect(taps, hasLength(1));
      final reply = reload ? {'ok': true} : {'ok': false, 'reason': 'detached'};
      pending.complete(native ? reply : jsonDecode(checkbox));
      await tester.pump();
      expect(promoted, 0);
      expect(taps, hasLength(native ? 2 : 1));
      // 旧任务收尾后，新一轮仍在等反馈。重复通知不能再启动一次。
      await platform.controller.widgetEvent('interactiveBegin');
      await tester.pump();
      expect(platform.controller.locateCalls, 2);
      expect(taps, hasLength(native ? 2 : 1));
      expect(promoted, 0);
      platform.cookies.values = [cfTestCookie('second')];
      await platform.controller.widgetEvent('interactiveEnd');
      await tester.pump();
      startNavigation();
      await elapse(tester, CfTapPolicy.clearancePollInterval);
      expect(results, [true]);
      expect(await CookieJarService().getCfClearance(), 'second');
      await unmount(tester);
    }

    for (final reload in [true, false]) {
      final action = native ? '点击' : '定位';
      final restart = reload ? '刷新' : '同页报错重试';
      testWidgets(
        '$action回调未返回时$restart：新一轮独立处理，不重复点击',
        (tester) => restartWhilePending(tester, reload: reload),
      );
    }
  }

  testWidgets('刷新时旧页点按未结束：沿用原超时，不能重复派发', (tester) async {
    final pending = Completer<Map<String, Object?>>();
    nativeReply = pending.future;
    platform.controller.tapLocation = checkbox;
    var promoted = 0;
    await mount(
      tester,
      results: [],
      presentation: CfVerifyPresentation.blocking,
      onPromote: () => promoted++,
    );
    await startChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    expect(taps, hasLength(1));
    const elapsed = Duration(seconds: 1);
    await elapse(tester, elapsed);
    await reloadChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    expect(promoted, 0);
    await elapse(tester, CfTapPolicy.platformTimeout - elapsed);
    expect(promoted, 1);
    await elapse(tester, const Duration(seconds: 1));
    expect(CfAutoTap.active, isTrue);
    nativeReply = {'ok': true};
    await platform.controller.widgetEvent('interactiveTimeout');
    await tester.pump();
    expect(taps, hasLength(1));
    pending.complete({'ok': true});
    await tester.pump();
    expect(taps, hasLength(1));
    expect(promoted, 1);
    await unmount(tester);
  });

  testWidgets('点击前的 Cookie 读取超时：交给用户，迟到的结果不能再触发点击', (tester) async {
    final pending = Completer<List<Cookie>>();
    platform.cookies.readSnapshot = () => pending.future;
    platform.controller.tapLocation = checkbox;
    final results = <bool>[];
    var promoted = 0;
    await mount(
      tester,
      results: results,
      presentation: CfVerifyPresentation.blocking,
      onPromote: () => promoted++,
    );
    await startChallenge(tester);
    await platform.controller.widgetEvent('interactiveBegin');
    await elapse(tester, CfTapPolicy.platformTimeout);
    expect(promoted, 1);
    pending.complete([cfTestCookie('prior')]);
    await tester.pump();
    expect(taps, isEmpty);
    expect(results, isEmpty);
    reachOrigin();
    await tester.pump();
    expect(results, [true]);
    await unmount(tester);
  });

  testWidgets('同页报错后，上一轮迟到的读取不能把本轮新 Cookie 当成旧值', (tester) async {
    final pending = Completer<List<Cookie>>();
    final results = <bool>[];
    final states = <CfVerificationState>[];
    platform.controller.tapLocation = checkbox;
    await mount(
      tester,
      results: results,
      presentation: CfVerifyPresentation.blocking,
      onStateChanged: states.add,
    );
    await startChallenge(tester);
    platform.cookies.readSnapshot = () => pending.future;
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    expect(taps, isEmpty);
    await platform.controller.widgetEvent('fail', code: '200500');
    expect(states.last.stage, CfVerificationStage.widgetError);
    platform.cookies.readSnapshot = null;
    await platform.controller.widgetEvent('interactiveBegin');
    await tester.pump();
    expect(states.last.stage, CfVerificationStage.checking);
    expect(taps, hasLength(1));

    platform.cookies.values = [cfTestCookie('current')];
    pending.complete(platform.cookies.values);
    await tester.pump();
    await platform.controller.widgetEvent('interactiveEnd');
    await tester.pump();
    startNavigation();
    await elapse(tester, CfTapPolicy.clearancePollInterval);
    expect(results, [true]);
    expect(await CookieJarService().getCfClearance(), 'current');
    expect(taps, hasLength(1));
    await unmount(tester);
  });

  group('勾选后按新的 cf_clearance 收场', () {
    Future<void> startInteraction(
      WidgetTester tester,
      List<bool> results, {
      bool automatic = true,
      VoidCallback? onPromote,
    }) async {
      CfAutoTap.enabled = automatic;
      platform.controller.tapLocation = checkbox;
      await mount(
        tester,
        results: results,
        presentation: CfVerifyPresentation.blocking,
        onPromote: onPromote,
      );
      await startChallenge(tester);
      await platform.controller.widgetEvent('interactiveBegin');
      await tester.pump();
      expect(taps, hasLength(automatic ? 1 : 0));
      if (!automatic) {
        // 从胶囊展开验证面板期间会屏蔽触摸，展开后用户才能操作。
        await tester.pump(const Duration(milliseconds: 350));
      }
    }

    Future<void> endInteraction(
      WidgetTester tester, {
      Duration feedbackDelay = Duration.zero,
      bool beginReturn = true,
    }) async {
      if (feedbackDelay > Duration.zero) {
        // 第一次点按后控件已经消失，结束通知还没到。
        platform.controller.tapLocation = null;
        await elapse(tester, feedbackDelay);
      }
      await platform.controller.widgetEvent('interactiveEnd');
      await tester.pump();
      if (beginReturn) {
        startNavigation();
        await tester.pump(CfTapPolicy.clearancePollInterval);
      }
    }

    for (final automatic in [false, true]) {
      final mode = automatic ? '自动' : '手动';
      testWidgets('$mode勾选后开始回跳：源站响应前即可按新 Cookie 结束', (tester) async {
        final results = <bool>[];
        await startInteraction(tester, results, automatic: automatic);
        await endInteraction(tester, beginReturn: false);
        platform.cookies.values = [cfTestCookie('current')];
        // 页面尚未回跳时，即使读到新 Cookie 也不提前关页。
        await elapse(tester, CfTapPolicy.clearancePollInterval);
        expect(results, isEmpty);
        // 新页面还没提交，WebView 仍然能读到上一页的挑战内容。
        startNavigation();
        await tester.pump();
        expect(results, isEmpty);
        await elapse(tester, CfTapPolicy.clearancePollInterval);
        expect(results, [true]);
        expect(await CookieJarService().getCfClearance(), 'current');
        expect(CfChallengeService().autoTapSuspended(), automatic);
        reachOrigin();
        await tester.pump();
        expect(results, [true]);
        expect(taps, hasLength(automatic ? 1 : 0));
        await unmount(tester);
      });
    }

    testWidgets('连续回跳沿用勾选前的快照和原时限，过期后只等回源', (tester) async {
      final results = <bool>[];
      var promoted = 0;
      platform.cookies.values = [cfTestCookie('previous')];
      await startInteraction(tester, results, onPromote: () => promoted++);
      await endInteraction(tester, beginReturn: false);
      await elapse(tester, const Duration(seconds: 4));
      startNavigation();
      await elapse(tester, const Duration(milliseconds: 500));
      startNavigation();
      await elapse(tester, const Duration(milliseconds: 500));
      platform.cookies.values = [cfTestCookie('late')];
      await elapse(tester, CfTapPolicy.clearancePollInterval);
      expect(results, isEmpty);
      expect(promoted, 0);
      expect(taps, hasLength(1));
      expect(await CookieJarService().getCfClearance(), isNull);
      reachOrigin();
      await tester.pump();
      expect(results, [true]);
      await unmount(tester);
    });

    final interruptions = <(String, Future<void> Function(WidgetTester))>[
      ('收到挑战响应', (_) async => blockedResponse()),
      ('收到普通 403', (_) async => blockedResponse(challengeHeader: false)),
      ('新页面出现挑战', startChallenge),
      ('控件报错', (_) => platform.controller.widgetEvent('fail', code: '200500')),
      (
        '用户主动刷新',
        (tester) =>
            tester.tap(find.byTooltip(S.current.common_refresh).hitTestable()),
      ),
    ];
    for (final (reason, interrupt) in interruptions) {
      testWidgets('回跳时$reason：取消正在同步的旧值', (tester) async {
        final results = <bool>[];
        await startInteraction(tester, results, automatic: false);
        final fresh = [cfTestCookie('first')];
        final pending = Completer<List<Cookie>>();
        var reads = 0;
        platform.cookies.readSnapshot = () async =>
            ++reads == 1 ? fresh : pending.future;
        await endInteraction(tester);
        expect(reads, 2);
        await interrupt(tester);
        await tester.pump();
        pending.complete(fresh);
        await elapse(tester, CfTapPolicy.clearancePollInterval);
        expect(results, isEmpty);
        expect(await CookieJarService().getCfClearance(), isNull);
        await unmount(tester);
      });
    }

    for (final (restart, reload, failed) in [
      ('刷新', true, false),
      ('同页超时', false, false),
      ('同页报错', false, true),
    ]) {
      testWidgets('$restart后再次出现挑战：上一次的 Cookie 不能结束新一轮', (tester) async {
        final results = <bool>[];
        var promoted = 0;
        await startInteraction(
          tester,
          results,
          onPromote: () => promoted++,
        );
        if (failed) {
          await platform.controller.widgetEvent('fail', code: '200500');
        } else {
          await endInteraction(tester, beginReturn: false);
        }
        // 上一轮已发新值，但还没回跳，页面又要求验证。
        platform.cookies.values = [cfTestCookie('first')];
        if (reload) await reloadChallenge(tester);
        await platform.controller.widgetEvent(
          reload || failed ? 'interactiveBegin' : 'interactiveTimeout',
        );
        await tester.pump();
        if (failed) {
          // 上一轮未收到 interactiveEnd（控件报错），仍可自动点一次
          expect(taps, hasLength(2));
        } else {
          // 上一轮已经自动点中但被 CF 重发挑战：不再重复自动点，立即交回用户
          expect(taps, hasLength(1));
          expect(promoted, 1);
          await tester.pump(const Duration(milliseconds: 350));
        }
        await endInteraction(tester);
        expect(results, isEmpty);
        expect(await CookieJarService().getCfClearance(), isNull);
        expect(CfChallengeService().autoTapSuspended(), isFalse);

        // 两个值共存时，单值接口仍可能选中旧值。
        platform.cookies.values.add(cfTestCookie('second'));
        platform.cookies.singleValue = 'first';
        await elapse(tester, CfTapPolicy.clearancePollInterval);
        expect(results, [true]);
        expect(await CookieJarService().getCfClearance(), 'second');
        await unmount(tester);
      });
    }

    testWidgets('同一轮补点沿用第一次点击前的快照', (tester) async {
      final results = <bool>[];
      await startInteraction(tester, results);
      platform.cookies.values = [cfTestCookie('fresh')];
      await elapse(tester, CfTapPolicy.effectWindow + CfTapPolicy.retryDelay);
      expect(taps, hasLength(2));
      await endInteraction(tester);
      expect(results, [true]);
      expect(await CookieJarService().getCfClearance(), 'fresh');
      await unmount(tester);
    });

    for (final ms in [2000, 2300, 2500]) {
      testWidgets('首次点击后第 $ms 毫秒收到反馈：不再点第二次，新值同步后直接结束', (tester) async {
        final results = <bool>[];
        var promoted = 0;
        await startInteraction(tester, results, onPromote: () => promoted++);
        await endInteraction(tester, feedbackDelay: Duration(milliseconds: ms));
        platform.cookies.values = [cfTestCookie('fresh')];
        await elapse(tester, CfTapPolicy.clearancePollInterval);
        expect(results, [true]);
        expect(await CookieJarService().getCfClearance(), 'fresh');
        expect(taps, hasLength(1));
        expect(promoted, 0);
        await unmount(tester);
      });
    }

    testWidgets('多个新值暂时冲突：等待期间只剩一个新值时重新同步', (tester) async {
      final results = <bool>[];
      await startInteraction(tester, results);
      platform.cookies.values = [cfTestCookie('a'), cfTestCookie('b')];
      platform.cookies.singleValue = 'old';
      await endInteraction(tester);
      await elapse(tester, const Duration(milliseconds: 500));
      expect(results, isEmpty);
      expect(await CookieJarService().getCfClearance(), isNull);
      expect(CfChallengeService().autoTapSuspended(), isFalse);

      platform.cookies.values = [cfTestCookie('b')];
      platform.cookies.singleValue = 'b';
      await elapse(tester, CfTapPolicy.clearancePollInterval);
      expect(results, [true]);
      expect(await CookieJarService().getCfClearance(), 'b');
      expect(taps, hasLength(1));
      await unmount(tester);
    });

    testWidgets('首次同步暂时读不到新值：下一次仍可同步同一枚 Cookie', (tester) async {
      final results = <bool>[];
      await startInteraction(tester, results);
      var reads = 0;
      var available = false;
      // 首次探测能看到新值，随后的同步暂时读不到。Windows 的 CDP
      // 读取为空时还会回退到普通接口，两个入口应看到相同的缺失状态。
      platform.cookies.readSnapshot = () async =>
          ++reads == 1 || available ? [cfTestCookie('fresh')] : [];
      await endInteraction(tester);
      expect(reads, greaterThanOrEqualTo(2));
      expect(results, isEmpty);
      expect(await CookieJarService().getCfClearance(), isNull);
      available = true;
      await elapse(tester, CfTapPolicy.clearancePollInterval);
      expect(results, [true]);
      expect(await CookieJarService().getCfClearance(), 'fresh');
      expect(taps, hasLength(1));
      await unmount(tester);
    });

    testWidgets('新值尚未同步到 CookieJar 时不结束，写入后才报告成功', (tester) async {
      final results = <bool>[];
      await startInteraction(tester, results);
      final fresh = [cfTestCookie('fresh')];
      final pending = Completer<List<Cookie>>();
      var reads = 0;
      platform.cookies.readSnapshot = () async =>
          ++reads == 1 ? fresh : pending.future;
      await endInteraction(tester);
      expect(results, isEmpty);
      expect(CfChallengeService().autoTapSuspended(), isFalse);
      pending.complete(fresh);
      await tester.pump();
      expect(await CookieJarService().getCfClearance(), 'fresh');
      expect(results, [true]);
      expect(CfChallengeService().autoTapSuspended(), isTrue);
      await unmount(tester);
    });

    testWidgets('多个新值无法确认：不报成功，回跳到期继续等回源', (tester) async {
      final results = <bool>[];
      var promoted = 0;
      await startInteraction(tester, results, onPromote: () => promoted++);
      platform.cookies.values = [cfTestCookie('a'), cfTestCookie('b')];
      platform.cookies.singleValue = 'old';
      await endInteraction(tester);
      await elapse(tester, CfTapPolicy.clearanceWait);
      expect(results, isEmpty);
      expect(promoted, 0);
      expect(await CookieJarService().getCfClearance(), isNull);
      expect(CfChallengeService().autoTapSuspended(), isFalse);
      reachOrigin();
      await tester.pump();
      expect(results, [true]);
      await unmount(tester);
    });

    testWidgets('同步时新值已经消失：不能把旧值当作同步成功', (tester) async {
      final results = <bool>[];
      var promoted = 0;
      await startInteraction(tester, results, onPromote: () => promoted++);
      var reads = 0;
      platform.cookies.readSnapshot = () async => [
        cfTestCookie(++reads == 1 ? 'fresh' : 'old'),
      ];
      await endInteraction(tester);
      await elapse(tester, CfTapPolicy.clearanceWait);
      expect(results, isEmpty);
      expect(promoted, 0);
      expect(CfChallengeService().autoTapSuspended(), isFalse);
      await unmount(tester);
    });

    testWidgets('同步期间页面回源：立即结束，迟到的结果不能重复收场', (tester) async {
      final results = <bool>[];
      await startInteraction(tester, results);
      final fresh = [cfTestCookie('fresh')];
      final pending = Completer<List<Cookie>>();
      var reads = 0;
      platform.cookies.readSnapshot = () async =>
          ++reads == 1 ? fresh : pending.future;
      await endInteraction(tester);
      reachOrigin();
      await tester.pump();
      expect(results, [true]);
      pending.complete(fresh);
      await tester.pump();
      expect(CfChallengeService().autoTapSuspended(), isFalse);
      expect(results, [true]);
      await unmount(tester);
    });

    testWidgets('出现本轮新签发的值但未回跳时不抢关，开始回跳后再同步到 CookieJar 结束', (tester) async {
      platform.controller.tapLocation = checkbox;
      final results = <bool>[];
      final reports = <CfVerificationState>[];
      var promoted = 0;
      await mount(
        tester,
        results: results,
        presentation: CfVerifyPresentation.blocking,
        onPromote: () => promoted++,
        onPageResult: reports.add,
      );
      // 页面内容读取较慢，勾选结果先到时也应记为已完成挑战。
      final document = Completer<String>();
      platform.controller.documentRead = document.future;
      await startChallenge(tester);
      await platform.controller.widgetEvent('interactiveBegin');
      await tester.pump();
      await platform.controller.widgetEvent('interactiveEnd');
      await elapse(tester, const Duration(milliseconds: 400));
      expect(results, isEmpty);

      platform.cookies.values = [cfTestCookie('fresh-after-tap')];
      await elapse(tester, const Duration(milliseconds: 600));
      // 页面停在挑战页未回跳时，不凭过渡态 Cookie 提前关页。
      expect(results, isEmpty);
      expect(promoted, 0);

      startNavigation();
      await elapse(tester, const Duration(milliseconds: 400));
      expect(results, [true]);
      expect(promoted, 0);
      expect(reports.single.stage, CfVerificationStage.challengeCleared);
      expect(reports.single.originEvidence, CfOriginEvidence.clearance);
      expect(reports.single.interactionRequested, isFalse);
      expect(reports.single.challengeObserved, isTrue);
      document.complete(
        jsonEncode({'url': verifyUrl, 'ready': true, 'html': challengeHtml}),
      );
      await CfChallengeService().waitForCompletionCookieSync();
      expect(await CookieJarService().getCfClearance(), 'fresh-after-tap');
      await unmount(tester);
    });

    testWidgets('勾选后出现新值但一直未回跳：不提前结束，到点交回用户', (tester) async {
      final results = <bool>[];
      var promoted = 0;
      await startInteraction(tester, results, onPromote: () => promoted++);
      platform.cookies.values = [cfTestCookie('stuck-after-tap')];
      await endInteraction(tester, beginReturn: false);
      await elapse(
        tester,
        CfTapPolicy.clearanceWait + const Duration(milliseconds: 300),
      );
      expect(results, isEmpty);
      expect(promoted, 1);
      expect(await CookieJarService().getCfClearance(), isNull);
      expect(CfChallengeService().autoTapSuspended(), isFalse);
      await unmount(tester);
    });

    testWidgets('WebView 里只有验证前的旧值：不收场，等满窗口交给用户', (tester) async {
      platform.controller.tapLocation = checkbox;
      platform.cookies.values = [cfTestCookie('old')];
      final results = <bool>[];
      var promoted = 0;
      await mount(
        tester,
        results: results,
        presentation: CfVerifyPresentation.blocking,
        onPromote: () => promoted++,
      );
      await startChallenge(tester);
      await platform.controller.widgetEvent('interactiveBegin');
      await tester.pump();
      await platform.controller.widgetEvent('interactiveEnd');
      await elapse(
        tester,
        CfTapPolicy.clearanceWait + const Duration(milliseconds: 300),
      );
      expect(results, isEmpty);
      expect(promoted, 1);
      await unmount(tester);
    });

    testWidgets('刚靠自动点击收场又开验证页：这一轮不再自动点，过了复发窗口恢复', (tester) async {
      platform.controller.tapLocation = checkbox;
      final results = <bool>[];
      await mount(
        tester,
        results: results,
        presentation: CfVerifyPresentation.blocking,
      );
      await startChallenge(tester);
      await platform.controller.widgetEvent('interactiveBegin');
      await tester.pump();
      await platform.controller.widgetEvent('interactiveEnd');
      await tester.pump();
      platform.cookies.values = [cfTestCookie('fresh-after-tap')];
      startNavigation();
      await elapse(tester, const Duration(milliseconds: 600));
      expect(results, [true]);
      await unmount(tester);

      final service = CfChallengeService();
      expect(service.autoTapSuspended(), isTrue);
      expect(
        service.autoTapSuspended(
          now: DateTime.now().add(
            CfChallengeService.rapidRechallengeWindow +
                const Duration(seconds: 1),
          ),
        ),
        isFalse,
      );

      // 新值没让请求过去，60 s 内又被挑战：勾选框直接交给用户
      taps.clear();
      platform.controller.locateCalls = 0;
      var promoted = 0;
      final retryResults = <bool>[];
      await mount(
        tester,
        results: retryResults,
        presentation: CfVerifyPresentation.blocking,
        onPromote: () => promoted++,
      );
      await startChallenge(tester);
      await platform.controller.widgetEvent('interactiveBegin');
      await tester.pump();
      expect(promoted, 1);
      expect(platform.controller.locateCalls, 0);
      expect(taps, isEmpty);
      await endInteraction(tester);
      expect(retryResults, isEmpty);
      platform.cookies.values = [cfTestCookie('manual-retry')];
      await elapse(tester, CfTapPolicy.clearancePollInterval);
      expect(retryResults, [true]);
      expect(await CookieJarService().getCfClearance(), 'manual-retry');
      await unmount(tester);
    });
  });

  for (final handoff in [false, true]) {
    final mode = handoff ? '自动失败转手动' : '关闭自动点击';
    testWidgets('$mode后手动勾选：新值同步后直接结束', (tester) async {
      CfAutoTap.enabled = handoff;
      platform.controller.tapLocation = checkbox;
      nativeReply = {'ok': false, 'reason': 'detached'};
      final results = <bool>[];
      final reports = <CfVerificationState>[];
      var promoted = 0;
      await mount(
        tester,
        results: results,
        presentation: CfVerifyPresentation.blocking,
        onPromote: () => promoted++,
        onPageResult: reports.add,
      );
      await startChallenge(tester);
      await platform.controller.widgetEvent('interactiveBegin');
      await tester.pump();
      expect(promoted, 1);
      expect(taps, hasLength(handoff ? 1 : 0));
      expect(platform.controller.locateCalls, handoff ? 1 : 0);

      // 重复通知不能重新派发自动点击。
      await platform.controller.widgetEvent('interactiveBegin');
      await tester.pump();
      expect(taps, hasLength(handoff ? 1 : 0));
      await platform.controller.widgetEvent('interactiveEnd');
      await tester.pump();
      expect(results, isEmpty);
      platform.cookies.values = [cfTestCookie('manual')];
      startNavigation();
      await elapse(tester, CfTapPolicy.clearancePollInterval);
      expect(results, [true]);
      expect(reports.single.stage, CfVerificationStage.challengeCleared);
      expect(reports.single.originEvidence, CfOriginEvidence.clearance);
      expect(reports.single.interactionRequested, isTrue);
      expect(await CookieJarService().getCfClearance(), 'manual');
      expect(CfChallengeService().autoTapSuspended(), isFalse);
      await unmount(tester);
    });
  }
}
