import 'dart:async';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:flutter/widgets.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart' show Cookie;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/constants.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/network/cookie/boundary_sync_service.dart';
import 'package:fluxdo/services/network/cookie/cookie_full_info.dart';
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';
import 'package:fluxdo/services/network/cookie/session_cookie_sentinel.dart';
import 'package:fluxdo/services/network/cookie/webview_cookie_priming.dart';
import 'package:fluxdo/services/network/webview/webview_adapter_settings_service.dart';
import 'package:fluxdo/services/preloaded_data_service.dart';
import 'package:fluxdo/services/user_api_key_service.dart';
import 'package:fluxdo/services/webview_session_cookie_refresh_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/cf_test_platform.dart';
import '../support/cookie_sync_fakes.dart';

// 模拟 WebView 和 HTTP，只使用测试目录中的 Cookie。
class _Cookies extends CfTestCookieManager {
  @override
  Future<bool> deleteAllCookies() async {
    values = [];
    return true;
  }
}

class _Platform extends CfTestPlatform {
  final _testCookies = _Cookies();

  @override
  CfTestCookieManager get cookies => _testCookies;
}

class _MockServer implements HttpClientAdapter {
  final calls = <String>[];
  late String path;
  late ResponseBody Function(String token) respond;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? body,
    Future<void>? cancel,
  ) async {
    final header = options.headers[io.HttpHeaders.cookieHeader] ?? '';
    final token = RegExp(r'_t=([^;]+)').firstMatch(header)?.group(1) ?? '-';
    if (options.uri.path.isEmpty || options.uri.path == '/') {
      return ResponseBody.fromString(
        '<script id="data-preloaded" type="application/json">{"siteSettings":{"title":"FluxDO"}}</script>',
        200,
        headers: {
          'content-type': ['text/html; charset=utf-8'],
        },
      );
    }
    path = options.uri.path;
    calls.add(token);
    return respond(token);
  }

  @override
  void close({bool force = false}) {}
}

ResponseBody reply(int status, [String data = '{}', String? cookie]) =>
    ResponseBody.fromString(
      data,
      status,
      headers: {
        'content-type': ['application/json'],
        if (cookie != null) 'set-cookie': [cookie],
      },
    );
ResponseBody accepted([String user = 'alice']) => reply(
  200,
  '{"current_user":{"username":"$user","id":${user == "alice" ? 1 : 2}}}',
);

ResponseBody loggedOut({int status = 404, bool delete = true}) =>
    ResponseBody.fromString(
      status == 404 ? '' : '{"topic_list":{"topics":[]}}',
      status,
      headers: {
        'content-type': [status == 404 ? 'text/html' : 'application/json'],
        'discourse-logged-out': ['1'],
        if (delete)
          'set-cookie': [
            '_t=; path=/; max-age=0; expires=Thu, 01 Jan 1970 00:00:00 GMT',
          ],
      },
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = _Platform();
  final jar = CookieJarService();
  late DiscourseService auth;
  late _MockServer server;
  final sentinel = SessionCookieSentinel.instance;
  late MemoryWriter writer;
  late io.Directory cookies;
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({'linux_do_username': 'alice'});
    await WebViewAdapterSettingsService.instance.initialize(
      await SharedPreferences.getInstance(),
    );
    cookies = await io.Directory.systemTemp.createTemp('session-recovery-');
    await platform.initialize(cookieDirectory: cookies.path);
    await AppConstants.initUserAgent();
    auth = DiscourseService();
  });
  setUp(() async {
    await platform.reset();
    await auth.saveUsername('alice');
    auth.setToken('');
    auth.currentUserNotifier.value = null;
    writer = MemoryWriter();
    sentinel.replaceDependenciesForTest(writer: writer);
    WebViewCookiePriming.instance.replaceDependenciesForTest(writer: writer);
    server = _MockServer();
    auth.dio.httpClientAdapter = server;
    PreloadedDataService().dioForTesting.httpClientAdapter = server;
    WebViewSessionCookieRefreshService.instance.markSynced();
  });
  tearDownAll(() async {
    await platform.reset();
    await cookies.delete(recursive: true);
  });
  Future<void> seed(String value) => jar.setCookie(
    '_t',
    value,
    trusted: true,
    httpOnly: true,
    expires: DateTime.now().add(const Duration(days: 20)),
  );
  void snapshot(String value) =>
      platform.cookies.values = [Cookie(name: '_t', value: value)];

  // 让 WebView 读取和后台同步共用一份数据，否则删除、覆盖对验证流程不可见。
  void sharedBrowser(String value) {
    writer.cookies = [info(token(value))];
    platform.cookies.readSnapshot = () async => [
      for (final c in writer.cookies)
        Cookie(
          name: c.name,
          value: c.value,
          domain: c.domain,
          path: c.path,
          isSecure: c.isSecure,
          isHttpOnly: c.isHttpOnly,
        ),
    ];
  }

  void check(String name, Future<void> Function() body) {
    testWidgets(name, (tester) async {
      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: const SizedBox(),
          ),
        ),
      );
      await tester.runAsync(body);
    });
  }

  Future<String?> disk() async {
    final stored = await FileCookieStore('${cookies.path}/.cookies').readAll();
    return stored.where((c) => c.name == '_t').firstOrNull?.value;
  }

  void full(String value) => platform.cookies.values = [
    Cookie(
      name: '_t',
      value: value,
      path: '/',
      domain: 'linux.do',
      isSecure: true,
      isHttpOnly: true,
      expiresDate: DateTime.now()
          .add(const Duration(days: 50))
          .millisecondsSinceEpoch,
    ),
  ];
  Future<void> trigger(
    ResponseBody Function(String token) onProbe, {
    bool deletion = false,
    ResponseBody Function()? onBusiness,
  }) async {
    auth.currentUserNotifier.value = null;
    final done = Completer<void>();
    void changed() {
      if (auth.currentUserNotifier.value != null && !done.isCompleted) {
        done.complete();
      }
    }

    auth.currentUserNotifier.addListener(changed);
    final sub = auth.authStateStream.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    server.calls.clear();
    server.respond = (v) {
      if (onBusiness != null && server.path == '/latest.json') {
        return onBusiness();
      }
      if (server.calls.length > 1) return onProbe(v);
      return deletion
          ? reply(200, '{}', '_t=; Path=/; Max-Age=0; HttpOnly')
          : reply(403, '{"error_type":"not_logged_in"}');
    };
    try {
      try {
        await auth.dio.get('/latest.json');
      } on DioException catch (e) {
        if (e.response?.statusCode != 403) rethrow;
      }
      await done.future.timeout(const Duration(seconds: 15));
      await Future<void>.delayed(Duration.zero);
    } finally {
      await sub.cancel();
      auth.currentUserNotifier.removeListener(changed);
    }
  }

  check('已验证的浏览器凭证可以覆盖高版本旧值并写盘', () async {
    await seed('initial');
    await seed('old');
    expect((await jar.getCanonicalCookie('_t'))!.version, 2);
    full('fresh');
    await trigger((v) => v == 'fresh' ? accepted() : reply(404));
    expect(server.calls, ['old', 'fresh']);
    expect(await disk(), 'fresh');
  });

  Future<void> rotate() async {
    await seed('previous');
    server.respond = (_) => accepted();
    expect(await auth.isLoggedIn(), isTrue);
    await seed('rotated');
  }

  check('业务与复查响应都带登出头和删除指令时仍可回退', () async {
    await rotate();
    sharedBrowser('rotated');
    await trigger(
      (v) => v == 'previous' ? accepted() : loggedOut(),
      onBusiness: () => loggedOut(status: 200),
    );
    expect(server.calls.last, 'previous');
    expect(await disk(), 'previous');
  });

  for (final deletion in [true, false]) {
    check(deletion ? '成功响应要求删除时仍可回退上一枚凭证' : '明确失效后恢复上一枚凭证并写盘', () async {
      await rotate();
      await trigger(
        (v) => v == 'previous' ? accepted() : reply(404),
        deletion: deletion,
      );
      expect(server.calls, ['rotated', 'rotated', 'previous']);
      expect(await disk(), 'previous');
    });
  }

  for (final status in [404, 200]) {
    check('业务响应和 $status 复查响应均删除当前凭证时仍可验证上一枚', () async {
      await rotate();
      await trigger(
        (v) => v == 'previous'
            ? accepted()
            : reply(status, '{}', '_t=; Path=/; Max-Age=0; HttpOnly'),
        deletion: true,
      );
      expect(server.calls, ['rotated', 'rotated', 'previous']);
      expect(await disk(), 'previous');
    });
  }

  check('复查时正常换发凭证仍能写盘，主动退出后不再恢复', () async {
    await seed('old');
    await trigger(
      (_) => accepted()
        ..headers['set-cookie'] = ['_t=fresh; Path=/; Max-Age=3600; HttpOnly'],
      deletion: true,
    );
    expect(server.calls, ['old', 'old']);
    expect(await disk(), 'fresh');
    await auth.logout(callApi: false, refreshPreload: false);
    expect(await auth.isLoggedIn(), isFalse);
    expect(await disk(), isNull);
    expect(server.calls, ['old', 'old']);
  });

  check('仓库为空且浏览器存在重名副本，未提供过期时间时写盘', () async {
    writer.cookies = [info(token('different')), info(token('short'))];
    await sentinel.sweep(origin, '_t', force: true);
    expect(await disk(), 'different');
  });
  check('浏览器汇报两个已过期副本时不应把过期凭证重新写盘', () async {
    writer.cookies = [
      for (final v in ['already-expired', 'old'])
        CookieFullInfo(
          name: '_t',
          value: v,
          domain: 'linux.do',
          path: '/',
          isSecure: true,
          isHttpOnly: true,
          expiresMillis: DateTime.now()
              .subtract(const Duration(days: 1))
              .millisecondsSinceEpoch,
        ),
    ];
    await sentinel.sweep(origin, '_t', force: true);
    expect(await jar.getTToken(), isNull);
    expect(await disk(), isNull);
  });
  check('401 且附登出头不能判已登录', () async {
    await seed('invalid');
    server.respond = (_) => ResponseBody.fromString(
      '{}',
      401,
      headers: {
        'content-type': ['application/json'],
        'discourse-logged-out': ['1'],
      },
    );
    final result = await auth.isLoggedIn();
    expect(result, isFalse);
  });
  check('502 后下次可重试同一枚凭证', () async {
    await seed('regular');
    full('candidate');
    await trigger((v) => v == 'candidate' ? reply(502) : accepted());
    expect(server.calls, ['regular', 'candidate', 'regular']);
    await trigger((v) => accepted());
    expect(server.calls, ['regular', 'candidate']);
    expect(await disk(), 'candidate');
  });
  check('404 后下次应跳过同一枚凭证', () async {
    await seed('regular');
    full('candidate404');
    await trigger((v) => v == 'candidate404' ? reply(404) : accepted());
    expect(server.calls, ['regular', 'candidate404', 'regular']);
    await trigger((v) => accepted());
    expect(server.calls, ['regular', 'regular']);
  });
  check('缺少本地凭证，同账号验证成功可恢复', () async {
    snapshot('valid');
    server.respond = (_) => accepted();
    final result = await auth.isLoggedIn();
    expect(result, isTrue);
    expect(await disk(), 'valid');
    expect(server.calls, ['valid']);
    expect(await auth.getUsername(), 'alice');
  });
  check('本地凭证缺失，连续 502，未经核实的浏览器值不应写盘', () async {
    snapshot('unconfirmed');
    server.respond = (_) => reply(502);
    expect(await auth.isLoggedIn(), isFalse);
    expect(server.calls, ['unconfirmed']);
    expect(await disk(), isNull);
  });
  check('200 删除时有效的本地值可以保住', () async {
    await seed('live');
    await trigger((_) => accepted(), deletion: true);
    expect(server.calls, ['live', 'live']);
    expect(await disk(), 'live');
  });
  check('200 删除时可恢复浏览器中有效的完整凭证', () async {
    await seed('dead');
    full('browser');
    await trigger(
      (v) => v == 'browser' ? accepted() : reply(404),
      deletion: true,
    );
    expect(server.calls, ['dead', 'browser']);
    expect(await disk(), 'browser');
  });
  check('已跳过认证检查的 csrf 刷新不会进行复查，删除不应被无条件吞掉', () async {
    await seed('obsolete');
    server.respond = (_) => reply(
      200,
      '{"csrf":"placeholder"}',
      '_t=; Path=/; Max-Age=0; HttpOnly',
    );
    await auth.dio.get(
      '/session/csrf',
      options: Options(
        extra: const {
          'skipAuthCheck': true,
          'skipCsrf': true,
          'isSilent': true,
          'skipScheduler': true,
        },
      ),
    );
    await sentinel.drain();
    expect(server.calls, ['obsolete']);
    expect(await jar.getTToken(), isNull);
  });
  check('明确拒绝的 403 不再被二次检查判为已登录', () async {
    await seed('denied');
    server.respond = (_) => reply(403, '{"error_type":"not_logged_in"}');
    expect(await auth.isLoggedIn(), isFalse);
    expect(server.calls, ['denied']);
    expect(await disk(), isNull);
  });

  check('未携带登出信号的 403 保留已有登录状态', () async {
    await seed('valid');
    server.respond = (_) => reply(403);
    expect(await auth.isLoggedIn(), isTrue);
    expect(await disk(), 'valid');
  });

  check('启动校验被拒绝后接受已验证的旧版 Android 简略快照', () async {
    await seed('old');
    snapshot('fresh');
    server.respond = (v) => v == 'fresh' ? accepted() : reply(404);
    expect(await auth.isLoggedIn(), isTrue);
    expect(server.calls, ['old', 'fresh']);
    expect(await disk(), 'fresh');
  });

  for (final delete in [true, false]) {
    final signal = delete ? '登出头和删除指令' : '登出头';
    check('启动收到$signal时保留浏览器凭证，直接验证一次', () async {
      await seed('dead');
      sharedBrowser('fresh');
      server.respond = (v) =>
          v == 'fresh' ? accepted() : loggedOut(delete: delete);
      expect(await auth.isLoggedIn(), isTrue);
      await sentinel.drain();
      expect(server.calls, ['dead', 'fresh']);
      expect(await disk(), 'fresh');
      expect(writer.cookies.single.value, 'fresh');
      expect(sentinel.isAuthBackSyncSuspended, isFalse);
    });
  }

  check('启动时两份凭证都被明确拒绝，正常退出并释放同步', () async {
    await seed('revoked-local');
    sharedBrowser('revoked-browser');
    server.respond = (_) => loggedOut();
    expect(await auth.isLoggedIn(), isFalse);
    await sentinel.drain();
    expect(server.calls, ['revoked-local', 'revoked-browser']);
    expect(auth.isAuthenticated, isFalse);
    expect(await disk(), isNull);
    expect(sentinel.isAuthBackSyncSuspended, isFalse);
    expect(sentinel.isAuthForwardSyncBlocked, isFalse);
  });

  check('启动时本地凭证有效且未换发，校验不读写浏览器凭证', () async {
    await seed('valid');
    sharedBrowser('other');
    var reads = 0;
    platform.cookies.readSnapshot = () async {
      reads++;
      return [];
    };
    server.respond = (_) => accepted();
    expect(await auth.isLoggedIn(), isTrue);
    await sentinel.drain();
    expect(server.calls, ['valid']);
    expect(reads, 0);
    expect(writer.reads, 0);
    expect(writer.writes, 0);
    expect(writer.deletes, 0);
    expect(sentinel.isAuthBackSyncSuspended, isFalse);
  });

  check('启动时本地凭证有效只请求一次，正常换发后同步浏览器', () async {
    await seed('valid');
    sharedBrowser('valid');
    server.respond = (_) =>
        accepted()
          ..headers['set-cookie'] = ['_t=new; Path=/; Max-Age=3600; HttpOnly'];
    expect(await auth.isLoggedIn(), isTrue);
    await sentinel.drain();
    expect(server.calls, ['valid']);
    expect(await disk(), 'new');
    expect(writer.cookies.single.value, 'new');
    expect(sentinel.isAuthBackSyncSuspended, isFalse);
  });

  check('启动收到删除指令后验证暂时失败，浏览器凭证可留到下次验证', () async {
    await seed('dead');
    sharedBrowser('maybe');
    server.respond = (v) => v == 'maybe' ? reply(502) : loggedOut();
    expect(await auth.isLoggedIn(), isFalse);
    await sentinel.drain();
    expect(server.calls, ['dead', 'maybe']);
    expect(sentinel.isAuthBackSyncSuspended, isFalse);
    // 首页预热会重放曾被拦住的同步，不能把未确认的候选当成待删除项。
    final release = await WebViewCookiePriming.instance
        .primeAndEnterAuthBackSyncWindow(origin);
    release();
    expect(writer.cookies.single.value, 'maybe');
    expect(await disk(), isNull);
    server.respond = (_) => accepted();
    expect(await auth.isLoggedIn(), isTrue);
    await sentinel.drain();
    expect(server.calls, ['dead', 'maybe', 'maybe']);
    expect(await disk(), 'maybe');
    expect(writer.cookies.single.value, 'maybe');
    expect(sentinel.isAuthForwardSyncBlocked, isFalse);
  });

  check('启动候选不属于当前账号，即使携带用户名响应头也不能采纳', () async {
    snapshot('bob-token');
    server.respond = (_) =>
        accepted('bob')..headers['x-discourse-username'] = ['bob'];
    expect(await auth.isLoggedIn(), isFalse);
    expect(await disk(), isNull);
    expect(auth.isAuthenticated, isFalse);
    expect(auth.currentUserNotifier.value, isNull);
    expect(server.calls, ['bob-token']);
  });

  check('启动候选暂时无法验证时不清理 WebView，下一次仍可恢复', () async {
    await seed('dead');
    snapshot('maybe');
    final generation = AuthSession().generation;
    server.respond = (v) => v == 'maybe' ? reply(502) : reply(404);
    expect(await auth.isLoggedIn(), isFalse);
    expect(auth.isAuthenticated, isFalse);
    expect(AuthSession().generation, generation);
    expect(platform.cookies.values.single.value, 'maybe');
    server.respond = (v) => v == 'maybe' ? accepted() : reply(404);
    expect(await auth.isLoggedIn(), isTrue);
    expect(await disk(), 'maybe');
  });

  check('普通可信回写可以补齐相同值的持久化期限', () async {
    await jar.setCookie('_t', 'valid', trusted: true, httpOnly: true);
    expect(await disk(), isNull);
    snapshot('valid');
    await BoundarySyncService.instance.syncFromWebView(
      cookieNames: {'_t'},
      trustAuthCookies: true,
    );
    expect(await disk(), 'valid');
  });

  check('获取 CSRF 时切换账号，不继续兑换上一账号的 OTP', () async {
    final dio = Dio(BaseOptions(baseUrl: origin))..httpClientAdapter = server;
    server.respond = (_) {
      AuthSession().advance();
      return reply(200, '{"csrf":"placeholder"}');
    };
    expect(await UserApiKeyService().redeemOtp(dio, 'abc123'), isNull);
    expect(server.calls, hasLength(1));
    dio.close();
  });

  check('验证通过后切换账号，旧快照不能覆盖新账号', () async {
    final syncing = Completer<void>();
    final pending = Completer<List<Cookie>>();
    platform.cookies.readSnapshot = () async {
      if (server.calls.isNotEmpty) {
        if (!syncing.isCompleted) syncing.complete();
        return pending.future;
      }
      return [Cookie(name: '_t', value: 'old-account')];
    };
    server.respond = (_) => accepted();
    final startup = auth.isLoggedIn();
    await syncing.future.timeout(const Duration(seconds: 5));
    expect(sentinel.isAuthBackSyncSuspended, isTrue);
    AuthSession().advance();
    expect(sentinel.isAuthBackSyncSuspended, isFalse);
    await seed('new-account');
    await auth.saveUsername('bob');
    auth.setToken('new-account');
    pending.complete([Cookie(name: '_t', value: 'old-account')]);
    expect(await startup, isFalse);
    expect(await disk(), 'new-account');
    expect(await auth.getUsername(), 'bob');
    expect(server.calls, ['old-account']);
  });
}
