import 'dart:async';
import 'dart:io' as io;

import 'package:enhanced_cookie_jar/enhanced_cookie_jar.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/auth_session.dart';
import 'package:fluxdo/services/cf_clearance_authority.dart';
import 'package:fluxdo/services/network/cookie/boundary_sync_service.dart';
import 'package:fluxdo/services/network/cookie/cookie_full_info.dart';
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';
import 'package:fluxdo/services/network/cookie/raw_cookie_writer.dart';
import 'package:fluxdo/services/network/cookie/session_cookie_sentinel.dart';
import 'package:fluxdo/services/network/cookie/webview_cookie_priming.dart';

import '../../../support/cf_test_platform.dart';
import '../../../support/cookie_sync_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final platform = CfTestPlatform();
  final jar = CookieJarService();
  final sync = BoundarySyncService.instance;

  late io.Directory cookieDirectory;
  setUpAll(() async {
    cookieDirectory = await io.Directory.systemTemp.createTemp(
      'cf-boundary-test-',
    );
    await platform.initialize(cookieDirectory: cookieDirectory.path);
  });
  setUp(platform.reset);
  tearDown(platform.reset);
  tearDownAll(() => cookieDirectory.delete(recursive: true));

  Future<void> seed(String value) =>
      jar.cookieJar.saveFromResponse(Uri.parse('https://linux.do'), [
        io.Cookie('cf_clearance', value)
          ..domain = '.linux.do'
          ..path = '/',
      ]);

  test('验证前快照包含 WebView 中并存的所有旧值', () async {
    platform.cookies.values = [cfTestCookie('old-a'), cfTestCookie('old-b')];

    expect(await sync.readCookieValuesFromWebView(name: 'cf_clearance'), {
      'old-a',
      'old-b',
    });
    expect(await jar.getCfClearance(), isNull);
  });

  test('trusted 普通同步仍不能替换健康值', () async {
    await seed('verified');
    platform.cookies.values = [cfTestCookie('residue')];

    await sync.syncFromWebView(cookieNames: {'cf_clearance'}, trusted: true);

    expect(await jar.getCfClearance(), 'verified');
  });

  test('关键同步向调用方报告读取异常，普通同步仍允许 best-effort', () async {
    platform.cookies.readSnapshot = () async => throw StateError('read failed');
    await expectLater(
      sync.syncFromWebView(cookieNames: {'cf_clearance'}, throwOnError: true),
      throwsStateError,
    );
    await sync.syncFromWebView(cookieNames: {'cf_clearance'});
    expect(await jar.getCfClearance(), isNull);
  });

  test('确认值与在位值相同时也移除其他分区副本', () async {
    final enhanced = jar.cookieJar as EnhancedPersistCookieJar;
    await enhanced.saveCanonicalCookies(Uri.parse('https://linux.do'), [
      CanonicalCookie(
        name: 'cf_clearance',
        value: 'fresh',
        domain: '.linux.do',
        hostOnly: false,
        expiresAt: DateTime.now().add(const Duration(days: 30)),
      ),
      CanonicalCookie(
        name: 'cf_clearance',
        value: 'residue',
        domain: '.linux.do',
        hostOnly: false,
        expiresAt: DateTime.now().add(const Duration(days: 7)),
        partitionKey: 'old-partition',
        partitioned: true,
      ),
    ]);
    expect(await jar.getCfClearance(), 'fresh');
    platform.cookies.values = [cfTestCookie('fresh')];
    await sync.syncFromWebView(
      cookieNames: {'cf_clearance'},
      trusted: true,
      acceptValues: {'cf_clearance': 'fresh'},
      throwOnError: true,
    );
    final remaining = (await enhanced.readAllCookies()).where(
      (cookie) => cookie.name == 'cf_clearance',
    );
    expect(remaining.map((cookie) => cookie.value), ['fresh']);
  });

  test('验证确认值可替换抢先写入的副本，后续普通同步不能覆盖', () async {
    await seed('bootstrap-residue');
    platform.cookies.values = [cfTestCookie('residue'), cfTestCookie('fresh')];

    await sync.syncFromWebView(
      cookieNames: {'cf_clearance'},
      trusted: true,
      acceptValues: {'cf_clearance': 'fresh'},
    );
    expect(await jar.getCfClearance(), 'fresh');

    platform.cookies.values = [cfTestCookie('residue')];
    await sync.syncFromWebView(cookieNames: {'cf_clearance'}, trusted: true);
    expect(await jar.getCfClearance(), 'fresh');
  });

  test('在位判定与写入串行，较慢的旧同步不能覆盖新验证值', () async {
    final readStarted = Completer<void>();
    final oldRead = Completer<CanonicalCookie?>();
    var reads = 0;
    CfClearanceAuthority.instance.debugCookieReader = () {
      if (++reads == 1) {
        readStarted.complete();
        return oldRead.future;
      }
      return jar.getCanonicalCookie('cf_clearance');
    };

    platform.cookies.values = [cfTestCookie('slow-residue')];
    final ordinary = sync.syncFromWebView(
      cookieNames: {'cf_clearance'},
      trusted: true,
    );
    await readStarted.future;

    platform.cookies.values = [cfTestCookie('fresh')];
    final verified = sync.syncFromWebView(
      cookieNames: {'cf_clearance'},
      trusted: true,
      acceptValues: {'cf_clearance': 'fresh'},
    );
    await Future<void>.delayed(Duration.zero);
    final readsBeforeRelease = reads;
    oldRead.complete(null);
    await Future.wait([ordinary, verified]);

    expect(readsBeforeRelease, 1, reason: '后续同步必须等前一轮判定与写入完成');
    expect(await jar.getCfClearance(), 'fresh');
  });

  for (final viaCdp in [false, true]) {
    test(
      '${viaCdp ? 'CDP' : 'CookieManager'} 确认值淘汰 expires 更晚的旧分区副本',
      () async {
        final enhanced = jar.cookieJar as EnhancedPersistCookieJar;
        await enhanced.saveCanonicalCookies(Uri.parse('https://linux.do'), [
          CanonicalCookie(
            name: 'cf_clearance',
            value: 'long-lived-residue',
            domain: '.linux.do',
            hostOnly: false,
            expiresAt: DateTime.now().add(const Duration(days: 30)),
            partitionKey: 'old-partition',
            partitioned: true,
          ),
        ]);
        platform.cookies.values = [cfTestCookie('fresh')];
        if (viaCdp) platform.controller.partitionKey = 'new-partition';

        await sync.syncFromWebView(
          controller: viaCdp ? platform.controller.wrapped : null,
          cookieNames: {'cf_clearance'},
          trusted: true,
          acceptValues: {'cf_clearance': 'fresh'},
        );

        expect(await jar.getCfClearance(), 'fresh');
        final remaining = (await enhanced.readAllCookies()).where(
          (cookie) => cookie.name == 'cf_clearance',
        );
        expect(remaining.map((cookie) => cookie.value), ['fresh']);
      },
      skip: viaCdp && !io.Platform.isWindows,
    );
  }

  test('Windows CDP 快路径也保护已验证值', () async {
    await seed('verified');
    platform.cookies.values = [cfTestCookie('cdp-residue')];

    await sync.syncFromWebView(
      controller: platform.controller.wrapped,
      cookieNames: {'cf_clearance'},
      trusted: true,
    );

    expect(await jar.getCfClearance(), 'verified');
  }, skip: !io.Platform.isWindows);

  test('Windows CDP 只接受本轮确认值', () async {
    await seed('bootstrap-residue');
    platform.cookies.values = [cfTestCookie('residue'), cfTestCookie('fresh')];

    await sync.syncFromWebView(
      controller: platform.controller.wrapped,
      cookieNames: {'cf_clearance'},
      trusted: true,
      acceptValues: {'cf_clearance': 'fresh'},
    );

    expect(await jar.getCfClearance(), 'fresh');
  }, skip: !io.Platform.isWindows);

  test('普通 CookieManager 返回秒级时间戳或 -1 时不会把认证 Cookie 误判为已过期', () async {
    final futureSeconds =
        DateTime.now().add(const Duration(days: 30)).millisecondsSinceEpoch ~/
        1000;
    platform.cookies.values = [
      Cookie(
        name: '_t',
        value: 'token_win_sec',
        domain: 'linux.do',
        path: '/',
        isSecure: true,
        isHttpOnly: true,
        expiresDate: futureSeconds,
      ),
      Cookie(
        name: '_forum_session',
        value: 'session_win_neg1',
        domain: 'linux.do',
        path: '/',
        isSecure: true,
        isHttpOnly: true,
        expiresDate: -1,
      ),
    ];

    await sync.syncFromWebView(
      cookieNames: CookieJarService.authCookieNames,
      trustAuthCookies: true,
    );

    final tokenCookie = await jar.getCanonicalCookie('_t');
    final sessionCookie = await jar.getCanonicalCookie('_forum_session');
    expect(tokenCookie?.value, 'token_win_sec');
    expect(tokenCookie?.expiresAt, isNotNull);
    expect(tokenCookie!.expiresAt!.isAfter(DateTime.now()), isTrue);
    expect(sessionCookie?.value, 'session_win_neg1');
    expect(sessionCookie?.expiresAt, isNull);
  });

  test('旧 Android 低置信度快照在 trustAuthCookies 下接受轮换值并保留持久化有效期与属性，非信任路径仍跳过', () async {
    final uri = Uri.parse('https://linux.do');
    final enhanced = jar.cookieJar as EnhancedPersistCookieJar;
    final originalExpiry = DateTime.now().add(const Duration(days: 30));
    await enhanced.saveFromResponseTrusted(uri, [
      io.Cookie('_t', 'token_v1')
        ..path = '/'
        ..httpOnly = true
        ..secure = true
        ..expires = originalExpiry,
    ], trusted: true);
    await seed('verified-clearance');

    // 非信任路径（trustAuthCookies=false 且 allowLowConfidenceSessionCookies=false）：
    // 低置信度快照仍被跳过，不覆写 jar。
    platform.cookies.values = [
      Cookie(name: '_t', value: 'token_untrusted_low_conf'),
    ];
    await sync.syncFromWebView(
      cookieNames: CookieJarService.criticalCookieNames,
    );
    expect((await jar.getCanonicalCookie('_t'))?.value, 'token_v1');

    // 已确认登录态路径（trustAuthCookies=true）：
    // 旧 Android 退化快照（仅 name+value）既要更新轮换值 B，也要继承原有持久化有效期与安全属性，
    // 防止重进应用或后续 prime() 把浏览器里的 B 改回旧值 A。
    platform.cookies.values = [
      Cookie(name: '_t', value: 'token_rotated_low_conf'),
    ];
    await sync.syncFromWebView(
      cookieNames: CookieJarService.criticalCookieNames,
      trustAuthCookies: true,
    );
    final rotatedLowConf = await jar.getCanonicalCookie('_t');
    expect(rotatedLowConf?.value, 'token_rotated_low_conf');
    expect(rotatedLowConf?.hostOnly, isTrue);
    expect(rotatedLowConf?.secure, isTrue);
    expect(rotatedLowConf?.httpOnly, isTrue);
    expect(rotatedLowConf?.expiresAt, isNotNull);
    expect(rotatedLowConf!.expiresAt!.isAfter(DateTime.now()), isTrue);

    // 完整属性的轮换 _t 通过 trustAuthCookies 可覆盖既有 trusted 记录，
    // 同时同批里的 cf_clearance 仍受权威闸门保护不被异值覆盖。
    final rotatedExpiry = DateTime.now().add(const Duration(days: 60));
    platform.cookies.values = [
      Cookie(
        name: '_t',
        value: 'token_v2',
        domain: 'linux.do',
        path: '/',
        isSecure: true,
        isHttpOnly: true,
        expiresDate: rotatedExpiry.millisecondsSinceEpoch,
      ),
      cfTestCookie('untrusted-clearance'),
    ];
    await sync.syncFromWebView(
      cookieNames: CookieJarService.criticalCookieNames,
      trustAuthCookies: true,
    );
    final rotated = await jar.getCanonicalCookie('_t');
    expect(rotated?.value, 'token_v2');
    expect(rotated?.expiresAt, isNotNull);
    expect(await jar.getCfClearance(), 'verified-clearance');
  });

  test('请求超时取消后，平台回调迟到返回的旧快照不会覆盖已更新的 jar', () async {
    final uri = Uri.parse('https://linux.do');
    final enhanced = jar.cookieJar as EnhancedPersistCookieJar;
    await enhanced.saveFromResponseTrusted(uri, [
      io.Cookie('_t', 'token_A')
        ..path = '/'
        ..httpOnly = true
        ..secure = true
        ..expires = DateTime.now().add(const Duration(days: 30)),
    ], trusted: true);

    var cancelled = false;
    final stalledRead = Completer<List<Cookie>>();
    platform.cookies.readSnapshot = () => stalledRead.future;

    final pendingSync = sync.syncFromWebView(
      cookieNames: CookieJarService.authCookieNames,
      trustAuthCookies: true,
      isCancelled: () => cancelled,
    );

    // 模拟请求总时限到期取消，随后更新的请求已把 jar 推进到 token_C。
    cancelled = true;
    await enhanced.saveFromResponseTrusted(uri, [
      io.Cookie('_t', 'token_C')
        ..path = '/'
        ..httpOnly = true
        ..secure = true
        ..expires = DateTime.now().add(const Duration(days: 60)),
    ], trusted: true);

    // 放行旧回调返回过期值 token_B，应被 isCancelled 丢弃。
    stalledRead.complete([
      Cookie(
        name: '_t',
        value: 'token_B',
        domain: 'linux.do',
        path: '/',
        isSecure: true,
        isHttpOnly: true,
        expiresDate: DateTime.now()
            .add(const Duration(days: 90))
            .millisecondsSinceEpoch,
      ),
    ]);
    await pendingSync;

    expect((await jar.getCanonicalCookie('_t'))?.value, 'token_C');
  });

  test('首页反向同步窗口期间，并发认证 Cookie priming 会等待回写完成再继续', () async {
    final priming = WebViewCookiePriming.instance;
    addTearDown(priming.resetForTest);

    final release = priming.enterAuthBackSyncWindow();
    var primeFinished = false;
    final primeFuture = priming
        .prime('https://linux.do')
        .then((_) => primeFinished = true, onError: (_) => primeFinished = true);

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(primeFinished, isFalse);

    release();
    await primeFuture;
    expect(primeFinished, isTrue);
  });

  test('primeAndEnterAuthBackSyncWindow 会排空已排队的同源异路径 priming 后才返回屏障', () async {
    final priming = WebViewCookiePriming.instance;
    addTearDown(priming.resetForTest);

    // 1. 首个相同 URL 的 priming 正在执行时，同时排队：
    //    - 一个不同路径的同源 prime('/other')
    //    - 首页 primeAndEnterAuthBackSyncWindow('/')
    final firstRead = Completer<List<Cookie>>();
    final secondRead = Completer<List<Cookie>>();
    var readCount = 0;
    platform.cookies.readSnapshot = () {
      readCount++;
      if (readCount == 1) return firstRead.future;
      if (readCount == 2) return secondRead.future;
      return Future.value(const <Cookie>[]);
    };

    final leader = priming.prime('https://linux.do');
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final otherPath = priming.prime('https://linux.do/other');
    var barrierReady = false;
    late void Function() releaseBarrier;
    final homeBarrier = priming
        .primeAndEnterAuthBackSyncWindow('https://linux.do')
        .then((release) {
          releaseBarrier = release;
          barrierReady = true;
        });

    // 释放第一个读取，若 /other 抢先进入 _primeInternal，首页屏障必须等它结束。
    firstRead.complete(const <Cookie>[]);
    await leader;
    await Future<void>.delayed(const Duration(milliseconds: 20));
    if (readCount >= 2) {
      expect(barrierReady, isFalse);
      secondRead.complete(const <Cookie>[]);
    }
    await homeBarrier;
    expect(barrierReady, isTrue);

    // 屏障持有期间，新的同源认证 priming 必须阻塞。
    var thirdStarted = false;
    final thirdPrime = priming
        .prime('https://linux.do/third')
        .then((_) => thirdStarted = true);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(thirdStarted, isFalse);

    releaseBarrier();
    if (!secondRead.isCompleted) secondRead.complete(const <Cookie>[]);
    await Future.wait([otherPath, thirdPrime]);
    expect(thirdStarted, isTrue);
  });

  test('平台读取永久挂起时，取消信号立即释放 _syncLock，后续同步不被阻塞', () async {
    final uri = Uri.parse('https://linux.do');
    final enhanced = jar.cookieJar as EnhancedPersistCookieJar;
    await enhanced.saveFromResponseTrusted(uri, [
      io.Cookie('_t', 'token_initial')
        ..path = '/'
        ..httpOnly = true
        ..secure = true
        ..expires = DateTime.now().add(const Duration(days: 30)),
    ], trusted: true);

    final neverCompletingRead = Completer<List<Cookie>>();
    var calls = 0;
    platform.cookies.readSnapshot = () {
      calls++;
      if (calls == 1) return neverCompletingRead.future;
      return Future.value([
        Cookie(
          name: '_t',
          value: 'token_fresh',
          domain: 'linux.do',
          path: '/',
          isSecure: true,
          isHttpOnly: true,
          expiresDate: DateTime.now()
              .add(const Duration(days: 60))
              .millisecondsSinceEpoch,
        ),
      ]);
    };

    var cancelled = false;
    final cancelCompleter = Completer<void>();
    final hungSync = sync.syncFromWebView(
      cookieNames: CookieJarService.authCookieNames,
      trustAuthCookies: true,
      isCancelled: () => cancelled,
      cancelFuture: cancelCompleter.future,
    );
    final nextSync = sync.syncFromWebView(
      cookieNames: CookieJarService.authCookieNames,
      trustAuthCookies: true,
    );

    await Future<void>.delayed(const Duration(milliseconds: 10));
    cancelled = true;
    cancelCompleter.complete();

    // 挂起的旧读取未返回，但取消信号立即释放 _syncLock，后续同步可立即落库。
    await Future.wait([hungSync, nextSync]).timeout(const Duration(seconds: 2));
    expect((await jar.getCanonicalCookie('_t'))?.value, 'token_fresh');
  });

  test('primeAndEnterAuthBackSyncWindow 会排空同主机不同端口的在途认证 priming', () async {
    final releaseAltPort = Completer<void>();
    final memJar = MemoryJar()..cookies = [token('token_A')];
    final memWriter = MemoryWriter()..holdRead = releaseAltPort;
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
      if (!releaseAltPort.isCompleted) {
        releaseAltPort.complete();
      }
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

    // 另一端口的认证 priming 先启动并停在平台读取处。
    final altPortPrime = priming.prime('https://linux.do:8443/other');
    await memWriter.readStarted.future;

    var barrierEntered = false;
    late void Function() releaseBarrier;
    final homeBarrier = priming
        .primeAndEnterAuthBackSyncWindow('https://linux.do')
        .then((release) {
          releaseBarrier = release;
          barrierEntered = true;
        });

    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(barrierEntered, isFalse);

    releaseAltPort.complete();
    await Future.wait([altPortPrime, homeBarrier]);
    expect(barrierEntered, isTrue);
    releaseBarrier();
  });

  test('认证回写失败阻断正向同步后，后续 prime 不把 Jar 旧 _t 回灌覆盖浏览器新值，直到再次权威回写解除', () async {
    final uri = Uri.parse('https://linux.do');
    final enhanced = jar.cookieJar as EnhancedPersistCookieJar;
    await enhanced.saveFromResponseTrusted(uri, [
      io.Cookie('_t', 'token_old_jar')
        ..path = '/'
        ..httpOnly = true
        ..secure = true
        ..expires = DateTime.now().add(const Duration(days: 30)),
    ], trusted: true);

    final priming = WebViewCookiePriming.instance;
    addTearDown(priming.resetForTest);

    // 模拟浏览器刚轮换到 token_new_browser，但首页回写超时失败，触发阻断。
    platform.cookies.values = [
      Cookie(
        name: '_t',
        value: 'token_new_browser',
        domain: 'linux.do',
        path: '/',
        isSecure: true,
        isHttpOnly: true,
        expiresDate: DateTime.now()
            .add(const Duration(days: 60))
            .millisecondsSinceEpoch,
      ),
    ];
    priming.blockAuthForwardSyncUntilBackSynced(AuthSession().generation);

    // 后续普通请求触发 prime('/latest')，浏览器里的 token_new_browser 不得被旧值覆盖。
    await priming.prime('https://linux.do/latest');
    final browserTokenAfterPrime = platform.cookies.values
        .where((c) => c.name == '_t')
        .map((c) => c.value)
        .toList();
    expect(browserTokenAfterPrime, ['token_new_browser']);

    // 当后续权威回写成功把浏览器新值同步回 Jar 后，阻断自动解除。
    await sync.syncFromWebView(
      cookieNames: CookieJarService.authCookieNames,
      trustAuthCookies: true,
    );
    expect((await jar.getCanonicalCookie('_t'))?.value, 'token_new_browser');
    expect(priming.isAuthForwardSyncBlocked, isFalse);
  });

  test('回读成功与解除阻断判据：空列表抛错、仅非认证 Cookie 不解锁、值已一致的认证 Cookie 可解锁', () async {
    final uri = Uri.parse('https://linux.do');
    final enhanced = jar.cookieJar as EnhancedPersistCookieJar;
    await enhanced.saveFromResponseTrusted(uri, [
      io.Cookie('_t', 'token_same')
        ..path = '/'
        ..httpOnly = true
        ..secure = true
        ..expires = DateTime.now().add(const Duration(days: 30)),
      io.Cookie('_forum_session', 'session_same')
        ..path = '/'
        ..httpOnly = true
        ..secure = true,
    ], trusted: true);

    final priming = WebViewCookiePriming.instance;
    addTearDown(priming.resetForTest);
    priming.blockAuthForwardSyncUntilBackSynced(AuthSession().generation);

    // 1. 要求核实认证 Cookie 时读取到空列表，必须抛错且保持阻断。
    platform.cookies.values = [];
    await expectLater(
      sync.syncFromWebView(
        cookieNames: CookieJarService.criticalCookieNames,
        trustAuthCookies: true,
        requireAuthCookies: true,
        throwOnError: true,
      ),
      throwsA(isA<StateError>()),
    );
    expect(priming.isAuthForwardSyncBlocked, isTrue);

    // 2. 仅同步非认证 Cookie（cf_clearance）不得解除认证正向阻断。
    platform.cookies.values = [
      Cookie(
        name: 'cf_clearance',
        value: 'cf_only_val',
        domain: '.linux.do',
        path: '/',
        isSecure: true,
        isHttpOnly: true,
      ),
    ];
    await sync.syncFromWebView(
      cookieNames: CookieJarService.criticalCookieNames,
      trustAuthCookies: true,
      throwOnError: true,
    );
    expect((await jar.getCanonicalCookie('cf_clearance'))?.value, 'cf_only_val');
    expect(priming.isAuthForwardSyncBlocked, isTrue);

    // 3. 浏览器内两枚认证 Cookie 与 Jar 完全一致（toSave 为空）时，核实通过并解除阻断。
    platform.cookies.values = [
      Cookie(
        name: '_t',
        value: 'token_same',
        domain: 'linux.do',
        path: '/',
        isSecure: true,
        isHttpOnly: true,
        expiresDate: DateTime.now()
            .add(const Duration(days: 30))
            .millisecondsSinceEpoch,
      ),
      Cookie(
        name: '_forum_session',
        value: 'session_same',
        domain: 'linux.do',
        path: '/',
        isSecure: true,
        isHttpOnly: true,
      ),
    ];
    await sync.syncFromWebView(
      cookieNames: CookieJarService.criticalCookieNames,
      trustAuthCookies: true,
      requireAuthCookies: true,
      throwOnError: true,
    );
    expect(priming.isAuthForwardSyncBlocked, isFalse);
  });

  test('认证正向同步阻断期间，SessionCookieSentinel.sweepAll 不得因同名双变体覆盖浏览器新 _t', () async {
    final memJar = MemoryJar()..cookies = [token('token_old_jar')];
    final memWriter = MemoryWriter()
      ..cookies = [
        info(token('token_old_jar')),
        CookieFullInfo(
          name: '_t',
          value: 'token_new_browser',
          domain: '.linux.do',
          path: '/',
          isSecure: true,
          isHttpOnly: true,
        ),
      ];
    final sentinel = SessionCookieSentinel.instance;
    final priming = WebViewCookiePriming.instance;
    sentinel.replaceDependenciesForTest(writer: memWriter, jar: memJar);
    priming.replaceDependenciesForTest(
      writer: memWriter,
      jar: memJar,
      sentinel: sentinel,
    );
    addTearDown(() {
      priming.resetForTest();
      sentinel.resetForTest();
      sentinel.replaceDependenciesForTest(
        writer: RawCookieWriter.instance,
        jar: CookieJarService(),
      );
      priming.replaceDependenciesForTest(
        writer: RawCookieWriter.instance,
        jar: CookieJarService(),
        sentinel: SessionCookieSentinel.instance,
      );
    });

    priming.blockAuthForwardSyncUntilBackSynced(AuthSession().generation);
    final results = await sentinel.sweepAll('https://linux.do/latest');
    final tokenResult = results.firstWhere((r) => r.name == '_t');
    expect(tokenResult.status, SweepStatus.noop);
    expect(
      memWriter.cookies.where((c) => c.name == '_t').map((c) => c.value),
      contains('token_new_browser'),
    );
  });
}
