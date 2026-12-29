import 'dart:async';
import 'dart:convert';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/modules/mini_apps/mini_app.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_engine.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_host_adapter.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_host_events.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_launch_report.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_runtime_cache.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_runner_page.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_tab_session.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_window_session.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cf_test_platform.dart';
import '../support/webview_test_resources.dart';

const _id = '01a1b3ac-b68b-7d49-883d-51d49c784168';
final _entry = Uri.parse('https://linux.do/apps/$_id?embed_mode=true');
final _details = MiniAppDetails(
  const MiniApp(id: _id, name: 'Test'),
  _entry.toString(),
);
const _ready = {
  'compatible': true,
  'engineMounted': true,
  'ready': true,
  'loading': false,
  'muted': true,
  'soundAvailable': true,
};

class _Guest extends CurrentUserNotifier {
  @override
  User? build() => null;
}

class _Platform extends CfTestPlatform {
  late final _controller = _Controller(cookies);
  @override
  _Controller get controller => _controller;
}

class _Controller extends CfTestController {
  _Controller(super.cookies);
  Completer<Object?>? pending;
  int reads = 0;
  bool eventsEnabled = false;
  Map installedState = _ready;
  String? eventToken;
  int soundProbes = 0;

  Future<Object?> readRuntime() async => handlers[MiniAppRuntimeCache.handler]!(
    JavaScriptHandlerFunctionData(
      isMainFrame: true,
      origin: Uri.parse('https://linux.do'),
      requestUrl: Uri.parse(_entry.toString()),
      args: [
        {'action': 'read', 'hash': 'a' * 64},
      ],
    ),
  );

  @override
  Future<CallAsyncJavaScriptResult?> callAsyncJavaScript({
    required String functionBody,
    Map<String, dynamic> arguments = const {},
  }) async {
    soundProbes++;
    return CallAsyncJavaScriptResult(value: {'available': true, 'muted': true});
  }

  bool sendState(
    Map state, {
    int sequence = 1,
    String? token,
    bool mainFrame = true,
    String origin = 'https://linux.do',
    String? requestUrl,
  }) {
    final callback = handlers[MiniAppHostEvents.handler]!;
    return callback(
      JavaScriptHandlerFunctionData(
        isMainFrame: mainFrame,
        origin: Uri.parse(origin),
        requestUrl: Uri.parse(requestUrl ?? _entry.toString()),
        args: [
          {'token': token ?? eventToken, 'sequence': sequence, 'state': state},
        ],
      ),
    ) as bool;
  }

  @override
  Future<Uri?> getUrl() async => Uri.parse(_entry.toString());

  @override
  Future<void> injectCSSCode({required String source}) async {}

  @override
  Future<void> disposeKeepAlive(WebViewKeepAlive keepAlive) async {}

  @override
  Future<dynamic> evaluateJavascript({required String source}) async {
    if (eventsEnabled && source.contains('const token = ')) {
      eventToken = RegExp('const token = "([^"]+)"')
          .firstMatch(source)!
          .group(1);
      return installedState;
    }
    if (source == MiniAppHostAdapter.snapshot) {
      reads++;
      return pending == null ? _ready : pending!.future;
    }
    return super.evaluateJavascript(source: source);
  }
}

class _RefreshPlatform extends _Platform {
  late _RefreshController _current = _RefreshController(cookies);
  final views = <CfTestWebView>[];
  @override
  _RefreshController get controller => _current;

  @override
  TestView createView(WebViewConfig params) {
    _current = _RefreshController(cookies)..viewParams = params;
    final view = webView = CfTestWebView(params, _current.pointers.add);
    views.add(view);
    return view;
  }
}

class _RefreshController extends _Controller {
  _RefreshController(super.cookies) {
    eventsEnabled = true;
  }
  late WebViewConfig viewParams;
  final released = <WebViewKeepAlive>[];
  bool stopped = false;
  Uri? loadedUrl;
  String? html;

  @override
  Future<void> disposeKeepAlive(WebViewKeepAlive keepAlive) async {
    released.add(keepAlive);
  }

  @override
  Future<dynamic> evaluateJavascript({required String source}) async {
    if (source.startsWith('window.fluxdoMiniAppEvents?.dispose();')) {
      stopped = true;
      return null;
    }
    return super.evaluateJavascript(source: source);
  }

  @override
  Future<void> loadUrl({
    required URLRequest urlRequest,
    Uri? allowingReadAccessTo,
    Uri? iosAllowingReadAccessTo,
  }) async {
    loadedUrl = urlRequest.url;
    viewParams.onLoadStart!(this, loadedUrl);
    if (viewParams.initialSettings.useShouldInterceptRequest == true) {
      final response = await viewParams.shouldInterceptRequest!(
        this,
        WebResourceRequest(
          url: loadedUrl!,
          method: 'GET',
          isForMainFrame: true,
          headers: {'Sec-Fetch-Dest': 'document'},
        ),
      );
      html = response?.data == null ? null : utf8.decode(response!.data!);
    }
  }

  @override
  Future<void> loadData({
    required String data,
    String mimeType = 'text/html',
    String encoding = 'utf8',
    Uri? baseUrl,
    Uri? historyUrl,
    Uri? allowingReadAccessTo,
    Uri? androidHistoryUrl,
    Uri? iosAllowingReadAccessTo,
  }) async {
    html = data;
    loadedUrl = baseUrl;
    viewParams.onLoadStart!(this, loadedUrl);
  }
}

Future<void> _pumpRunner(
  WidgetTester tester,
  SharedPreferences prefs,
  MiniAppTabSession session, {
  Uri? launchUri,
  bool independentWindow = false,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        currentUserProvider.overrideWith(_Guest.new),
      ],
      child: TranslationProvider(
        child: AppWindow(
          builder: (_, child) => child!,
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: MiniAppRunnerPage(
            details: session.details,
            tabSession: session,
            initialEngine: session.engine,
            launchUri: launchUri,
            independentWindow: independentWindow,
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

void main() {
  setUp(prepareTestWebViewResources);

  testWidgets('只将当前隔离宿主的 HTTP 错误关联到缺少标记的启动报告', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final previous = WebViewPlatform.instance;
    final previousWindow = MiniAppWindowSession.current;
    final platform = _Platform();
    WebViewPlatform.instance = platform;
    final reports = <Map<String, dynamic>>[];
    MiniAppWindowSession.current = MiniAppWindowSession((method, args) async {
      if (method == 'launchReport') {
        reports.add(MiniAppLaunchReport.fromWindow(args, _id)!);
      }
      return null;
    });
    addTearDown(() {
      MiniAppWindowSession.current = previousWindow;
      WebViewPlatform.instance = previous;
    });
    const path = '/mini-app-api/frame-host';
    final details = MiniAppDetails(
      _details.app,
      _entry.toString(),
      configuration: const {'frameHostUrl': path},
    );
    final session =
        MiniAppTabSession(
            details: details,
            entry: _entry,
            engine: MiniAppEngine.lightweight,
          )
          ..initialLoadRequested = true
          ..lightweightHtml = '<html></html>'
          ..recorded = true;
    await _pumpRunner(tester, prefs, session);
    final controller = platform.controller..eventsEnabled = true;
    final params = platform.webView!.params;
    params.onWebViewCreated!(controller);
    await tester.pump();
    void httpError(
      Uri uri,
      int status, {
      bool challenge = false,
      bool main = false,
      String method = 'GET',
    }) {
      params.onReceivedHttpError!(
        controller,
        WebResourceRequest(url: uri, isForMainFrame: main, method: method),
        WebResourceResponse(
          statusCode: status,
          headers: {
            if (challenge) 'CF-Mitigated': ' Challenge ',
            'Set-Cookie': 'secret',
          },
        ),
      );
    }

    Future<void> fail() async {
      expect(
        controller.sendState({
          ..._ready,
          'bootFailure': {
            'appId': _id,
            'phase': 'runtime',
            'code': 'SANDBOX_UNAVAILABLE',
            'frameHost': 'invalid_marker',
            'runtime': 'not_started',
            'httpStatus': 599,
            'cfChallenge': true,
          },
        }),
        isTrue,
      );
      await tester.pump();
    }

    httpError(_entry.resolve(path), 403, challenge: true);
    httpError(_entry.resolve('/favicon.ico'), 404);
    await fail();
    expect(reports.single['httpStatus'], 403);
    expect(reports.single['cfChallenge'], isTrue);
    expect(jsonEncode(reports), isNot(contains('secret')));
    params.onLoadStart!(controller, _entry);
    await tester.pump();
    httpError(Uri.https('example.org', path), 403, challenge: true);
    httpError(_entry.resolve(path), 403, main: true);
    httpError(_entry.resolve(path), 403, method: 'POST');
    await fail();
    expect(reports, hasLength(2));
    expect(reports.last.containsKey('httpStatus'), isFalse);
    expect(reports.last.containsKey('cfChallenge'), isFalse);
    params.onLoadStart!(controller, _entry);
    await tester.pump();
    httpError(_entry.resolve(path), 403);
    await fail();
    expect(reports.last['cfChallenge'], isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('小程序创建回调到达前退出也释放原保活编号', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final previous = WebViewPlatform.instance;
    final platform = _RefreshPlatform();
    WebViewPlatform.instance = platform;
    addTearDown(() {
      WebViewPlatform.instance = previous;
    });
    final session = MiniAppTabSession(
      details: _details,
      entry: _entry,
      engine: MiniAppEngine.web,
    );
    final token = session.keepAlive;
    await _pumpRunner(tester, prefs, session);
    final view = platform.views.single;
    final controller = platform.controller;
    expect(view.params.keepAlive, same(token));
    expect(controller.released, isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(session.isClosed, isTrue);
    expect(controller.released, [token]);
    view.params.onWebViewCreated!(controller);
    await tester.pump();
    expect(session.hasWebView, isFalse);
    expect(controller.loadedUrl, isNull);
    expect(controller.released, [token]);
  });

  for (final engine in MiniAppEngine.values) {
    for (final desktop in [false, true]) {
      testWidgets('菜单刷新重新进入当前引擎并保留启动参数 (${engine.name}, $desktop)', (
        tester,
      ) async {
        SharedPreferences.setMockInitialValues({
          'pref_dialog_blur': false,
          'pref_mini_app_engine': MiniAppEngine.web.name,
        });
        final prefs = await SharedPreferences.getInstance();
        final previousPlatform = WebViewPlatform.instance;
        final previousSession = MiniAppWindowSession.current;
        final platform = _RefreshPlatform();
        WebViewPlatform.instance = platform;
        PlatformUtils.debugDesktopOverride = desktop;
        var primes = 0;
        MiniAppWindowSession.current = MiniAppWindowSession((
          method,
          args,
        ) async {
          if (method == 'prime') primes++;
          return null;
        });
        addTearDown(() {
          PlatformUtils.debugDesktopOverride = null;
          MiniAppWindowSession.current = previousSession;
          WebViewPlatform.instance = previousPlatform;
        });
        final entry = Uri.parse('$_entry&room=42');
        final details = MiniAppDetails(
          _details.app,
          _entry.toString(),
          configuration: {
            'appId': _id,
            'channel': 'production',
            'anonymous': true,
            'frameHostUrl': '/mini-app-api/frame-host',
            for (final action in ['launch', 'check', 'runtime', 'usage'])
              '${action}Url': '/mini-app-api/production/$_id/$action',
            'httpAuthorizationUrl':
                '/mini-app-api/production/$_id/http-authorization',
            'webSocketAuthorizationUrl':
                '/mini-app-api/production/$_id/websocket-authorization',
          },
        );
        final session =
            MiniAppTabSession(details: details, entry: entry, engine: engine)
              ..initialLoadRequested = true
              ..recorded = true;
        await _pumpRunner(
          tester,
          prefs,
          session,
          launchUri: entry,
          independentWindow: desktop,
        );
        final previous = platform.controller;
        final firstView = platform.views.single;
        firstView.params.onWebViewCreated!(previous);
        await tester.pumpAndSettle();
        expect(primes, 0);
        await tester.tap(find.byKey(const ValueKey('mini-app-menu-button')));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('刷新'));
        await tester.tap(find.text('刷新'));
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(platform.views, hasLength(2));
        final compat = MiniAppHostAdapter.abortSignalScript(
          Uri.parse(_entry.origin),
          _id,
        );
        for (final view in platform.views) {
          final script = view.params.initialUserScripts.singleWhere(
            (script) => script.source == compat,
          );
          expect(script.forMainFrameOnly, isFalse);
          expect(script.injectionTime, UserScriptInjectionTime.start);
        }
        expect(previous.stopped, true);
        expect(previous.released, [firstView.params.keepAlive]);
        expect(previous.sendState(_ready), false, reason: '重启后的旧文档回调失效');
        final current = platform.controller;
        expect(current, isNot(same(previous)));
        expect(
          platform.views.last.params.keepAlive,
          isNot(firstView.params.keepAlive),
        );
        platform.views.last.params.onWebViewCreated!(current);
        await tester.pumpAndSettle();
        expect(primes, 1);
        expect(current.loadedUrl.toString(), entry.toString());
        expect(current.html != null, engine == MiniAppEngine.lightweight);
        expect(session.engine, engine);
        expect(prefs.getString('pref_mini_app_engine'), MiniAppEngine.web.name);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
      });
    }
  }

  for (final engine in MiniAppEngine.values) {
    testWidgets('两套引擎共用状态事件，慢速兜底与旧文档隔离 (${engine.name})', (tester) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final previousPlatform = WebViewPlatform.instance;
      final platform = _Platform();
      platform.controller.eventsEnabled = true;
      platform.controller.installedState = {
        ..._ready,
        'ready': false,
        'loading': true,
        'stage': '首屏绘制',
      };
      WebViewPlatform.instance = platform;
      PlatformUtils.debugDesktopOverride = false;
      addTearDown(() {
        PlatformUtils.debugDesktopOverride = null;
        WebViewPlatform.instance = previousPlatform;
      });
      final session =
          MiniAppTabSession(details: _details, entry: _entry, engine: engine)
            ..initialLoadRequested = true
            ..recorded = true;
      await _pumpRunner(tester, prefs, session);
      final controller = platform.controller;
      platform.webView!.params.onWebViewCreated!(controller);
      await tester.pump();
      expect(controller.eventToken, isNotNull);
      expect(find.text('首屏绘制'), findsOneWidget, reason: '首次读取采用公共首屏等待状态');
      expect(controller.soundProbes, 0, reason: '已有声音状态时免去额外探测');
      final previousSession = MiniAppWindowSession.current;
      var runtimeRequests = 0;
      MiniAppWindowSession.current = MiniAppWindowSession((method, args) async {
        runtimeRequests++;
        return 'cached runtime';
      });
      try {
        expect(
          await controller.readRuntime(),
          engine == MiniAppEngine.lightweight ? 'cached runtime' : null,
        );
        expect(runtimeRequests, engine == MiniAppEngine.lightweight ? 1 : 0);
      } finally {
        MiniAppWindowSession.current = previousSession;
      }
      final loading = {
        ..._ready,
        'ready': false,
        'loading': true,
        'stage': '事件进度',
      };
      expect(controller.sendState(loading, mainFrame: false), false);
      expect(
        controller.sendState(loading, origin: 'https://other.test'),
        false,
      );
      expect(controller.sendState(loading, origin: 'null'), false);
      expect(controller.sendState(loading, requestUrl: 'about:blank'), false);
      expect(
        controller.sendState(loading, origin: 'https://linux.do:444'),
        false,
      );
      expect(controller.sendState(loading, token: 'old'), false);
      expect(controller.sendState(loading), true);
      await tester.pump();
      expect(find.text('事件进度'), findsOneWidget);
      final reads = controller.reads;
      await tester.pump(const Duration(seconds: 4));
      expect(controller.reads, reads, reason: '事件生效后停止每 250ms 读取');
      controller.pending = Completer<Object?>();
      await tester.pump(const Duration(seconds: 1));
      expect(controller.reads, reads + 1);
      expect(
        controller.sendState({...loading, 'stage': '最新进度'}, sequence: 2),
        true,
      );
      final pending = controller.pending!;
      controller.pending = null;
      pending.complete(_ready);
      await tester.pump();
      expect(find.text('最新进度'), findsOneWidget, reason: '迟到读取不能覆盖新事件');
      expect(controller.sendState(_ready, sequence: 1), false);
      final oldToken = controller.eventToken;
      platform.webView!.params.onLoadStart!(
        controller,
        Uri.parse(_entry.toString()),
      );
      await tester.pump();
      expect(controller.eventToken, isNot(oldToken));
      expect(
        controller.sendState(loading, token: oldToken, sequence: 3),
        false,
      );
      expect(controller.sendState(_ready), true);
      await tester.pumpWidget(const SizedBox());
      expect(controller.sendState(loading, sequence: 2), false);
      await tester.pump(const Duration(milliseconds: 1));
      expect(tester.takeException(), isNull);
    });
  }

  for (final closeBeforeCompletion in [false, true]) {
    testWidgets('慢状态读取保持单个在途调用且可安全恢复/关闭 ($closeBeforeCompletion)', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final previousPlatform = WebViewPlatform.instance;
      final platform = _Platform();
      WebViewPlatform.instance = platform;
      PlatformUtils.debugDesktopOverride = false;
      final messages = <String>[];
      final previousPrint = debugPrint;
      debugPrint = (message, {wrapWidth}) {
        if (message != null) messages.add(message);
        previousPrint(message, wrapWidth: wrapWidth);
      };
      addTearDown(() {
        debugPrint = previousPrint;
        PlatformUtils.debugDesktopOverride = null;
        WebViewPlatform.instance = previousPlatform;
      });
      try {
        final session =
            MiniAppTabSession(
                details: _details,
                entry: _entry,
                engine: MiniAppEngine.lightweight,
              )
              ..initialLoadRequested = true
              ..recorded = true;
        await _pumpRunner(tester, prefs, session);
        platform.webView!.params.onWebViewCreated!(platform.controller);
        await tester.pump();
        expect(platform.controller.reads, 1);

        final pending = platform.controller.pending = Completer<Object?>();
        await tester.pump(const Duration(milliseconds: 250));
        final reads = platform.controller.reads;
        await tester.pump(const Duration(seconds: 3));
        await tester.pump(const Duration(seconds: 4));
        expect(platform.controller.reads, reads, reason: '超时不能发起第二个尚未完成的 IPC');
        final reports = messages
            .where((message) => message.contains('mini_app_state_read_failed'))
            .toList();
        expect(reports, hasLength(1));
        expect(reports.single, contains('"hostReady":true'));
        expect(reports.single, contains('"operation":"evaluate_js"'));
        expect(
          messages.any(
            (message) => message.contains('mini_app_native_boot_failed'),
          ),
          false,
        );

        if (closeBeforeCompletion) await tester.pumpWidget(const SizedBox());
        platform.controller.pending = null;
        pending.complete(_ready);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
        if (!closeBeforeCompletion) {
          expect(platform.controller.reads, greaterThan(reads));
          await tester.pumpWidget(const SizedBox());
        }
        await tester.pump(const Duration(milliseconds: 1));
      } finally {
        debugPrint = previousPrint;
      }
    });
  }
}
