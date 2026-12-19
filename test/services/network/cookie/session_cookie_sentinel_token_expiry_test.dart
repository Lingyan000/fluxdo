import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/network/cookie/cookie_full_info.dart';
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';
import 'package:fluxdo/services/network/cookie/session_cookie_sentinel.dart';

/// 只记录写入的假 jar：Sentinel 反向同步只会调 setCookie，`_t` 还会先问
/// 过期时间。
class _RecordingJar implements CookieJarService {
  _RecordingJar(this.fallbackExpiry);

  final DateTime fallbackExpiry;
  final List<Map<String, Object?>> setCookieCalls = [];

  @override
  Future<DateTime> resolveSessionTokenExpiryFor(DateTime? candidate) async =>
      candidate ?? fallbackExpiry;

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
    setCookieCalls.add({
      'name': name,
      'value': value,
      'expires': expires,
      'trusted': trusted,
    });
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Sentinel 把 WebView 的 winner 反向同步到 jar 时，`_t` 必须带过期时间。
///
/// 安卓 WebView 读不到 Cookie 的过期时间；以前这里直接写 expires: null，
/// `_t` 成了只活在内存里的会话 cookie，jar 不落盘，下次冷启动判未登录。
void main() {
  final sentinel = SessionCookieSentinel.instance;
  final fallback = DateTime.now().toUtc().add(const Duration(days: 60));
  late _RecordingJar jar;

  setUp(() {
    jar = _RecordingJar(fallback);
    sentinel.replaceDependenciesForTest(jar: jar);
  });

  tearDown(() {
    sentinel.replaceDependenciesForTest(jar: CookieJarService());
  });

  test('WebView 的 _t 没有过期时间：按 jar 原值 / 60 天兜底，仍可信写入', () async {
    await sentinel.syncWinnerToJarForTest(
      'https://linux.do',
      CookieFullInfo(name: '_t', value: 'token-v2', domain: 'linux.do'),
    );

    expect(jar.setCookieCalls, [
      {'name': '_t', 'value': 'token-v2', 'expires': fallback, 'trusted': true},
    ]);
  });

  test('WebView 的 _t 带过期时间：原样使用', () async {
    final expires = DateTime.fromMillisecondsSinceEpoch(
      DateTime.now().millisecondsSinceEpoch +
          const Duration(days: 1).inMilliseconds,
      isUtc: true,
    );
    await sentinel.syncWinnerToJarForTest(
      'https://linux.do',
      CookieFullInfo(
        name: '_t',
        value: 'token-v3',
        expiresMillis: expires.millisecondsSinceEpoch,
      ),
    );

    expect(jar.setCookieCalls.single['expires'], expires);
  });

  test('已经过期的 _t 不写回', () async {
    await sentinel.syncWinnerToJarForTest(
      'https://linux.do',
      CookieFullInfo(
        name: '_t',
        value: 'expired',
        expiresMillis: DateTime.now().millisecondsSinceEpoch - 1000,
      ),
    );
    expect(jar.setCookieCalls, isEmpty);
  });

  test('其他 cookie 不补过期时间：_forum_session 本来就是会话 cookie', () async {
    await sentinel.syncWinnerToJarForTest(
      'https://linux.do',
      CookieFullInfo(name: '_forum_session', value: 'fs'),
    );

    expect(jar.setCookieCalls, [
      {
        'name': '_forum_session',
        'value': 'fs',
        'expires': null,
        'trusted': true,
      },
    ]);
  });
}
