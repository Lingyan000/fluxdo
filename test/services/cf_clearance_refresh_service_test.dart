import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/cf_clearance_authority.dart';
import 'package:fluxdo/services/cf_clearance_refresh_service.dart';
import 'package:fluxdo/services/network/cookie/cookie_jar_service.dart';

import '../support/cf_test_platform.dart';

class _HeadlessTestPlatform extends CfTestPlatform {
  final List<_FakeHeadlessWebView> headlessViews = [];
  final List<String> loadedHtmls = [];
  final Queue<Completer<void>> runGates = Queue<Completer<void>>();
  final Queue<Completer<void>> disposeGates = Queue<Completer<void>>();
  void Function(_FakeHeadlessWebView view)? onRunStarted;
  void Function(_FakeHeadlessWebView view)? onDisposeStarted;
  Object? nextRunError;
  bool registerMethodChannelsOnRun = false;
  int _nextId = 0;

  @override
  PlatformHeadlessInAppWebView createPlatformHeadlessInAppWebView(
    PlatformHeadlessInAppWebViewCreationParams params,
  ) {
    final view = _FakeHeadlessWebView(params, this, 'fake-headless-${++_nextId}');
    headlessViews.add(view);
    return view;
  }
}

class _FakeHeadlessWebView extends PlatformHeadlessInAppWebView {
  _FakeHeadlessWebView(super.params, this.platform, this._id)
    : super.implementation();

  final _HeadlessTestPlatform platform;
  final String _id;
  bool _initialized = false;
  bool _running = false;
  bool disposed = false;
  int disposeCalls = 0;
  int disposeSuccessCount = 0;
  int headlessChannelCalls = 0;
  int controllerChannelCalls = 0;
  late final _FakeHeadlessController _controller = _FakeHeadlessController(
    platform,
  );

  @override
  String get id => _id;

  @override
  PlatformInAppWebViewController? get webViewController =>
      (_running || _initialized) && !_controller.disposed ? _controller : null;

  @override
  Future<void> run() async {
    _initialized = true;
    if (platform.registerMethodChannelsOnRun) {
      MethodChannel(
        'com.pichillilorenzo/flutter_headless_inappwebview_$_id',
      ).setMethodCallHandler((_) async {
        headlessChannelCalls++;
        return null;
      });
      MethodChannel(
        'com.pichillilorenzo/flutter_inappwebview_$_id',
      ).setMethodCallHandler((_) async {
        controllerChannelCalls++;
        return null;
      });
    }
    final gate = platform.runGates.isNotEmpty
        ? platform.runGates.removeFirst()
        : null;
    platform.onRunStarted?.call(this);
    if (gate != null) {
      await gate.future;
    }
    final err = platform.nextRunError;
    if (err != null) {
      platform.nextRunError = null;
      throw err;
    }
    _running = true;
    params.onWebViewCreated?.call(
      InAppWebViewController.fromPlatform(platform: _controller),
    );
  }

  @override
  bool isRunning() => _running;

  @override
  Future<void> dispose() async {
    // 复现五端 flutter_inappwebview 真实行为：
    // 1. !_running 时静默 no-op；
    // 2. _running 在异步 channel.invokeMethod('dispose') 之后才置 false。
    if (!_running) return;
    disposeCalls++;
    final gate = platform.disposeGates.isNotEmpty
        ? platform.disposeGates.removeFirst()
        : null;
    platform.onDisposeStarted?.call(this);
    if (gate != null) {
      await gate.future;
    } else {
      await Future<void>.delayed(Duration.zero);
    }
    _running = false;
    disposed = true;
    disposeSuccessCount++;
  }
}

class _FakeHeadlessController extends CfTestController {
  _FakeHeadlessController(this.platform) : super(platform.cookies);

  final _HeadlessTestPlatform platform;
  bool disposed = false;

  @override
  Future<void> loadData({
    required String data,
    String mimeType = 'text/html',
    String encoding = 'utf8',
    WebUri? baseUrl,
    @Deprecated('Use historyUrl instead') Uri? androidHistoryUrl,
    WebUri? historyUrl,
    @Deprecated('Use allowingReadAccessTo instead')
    Uri? iosAllowingReadAccessTo,
    WebUri? allowingReadAccessTo,
  }) async {
    platform.loadedHtmls.add(data);
  }

  @override
  Function? removeJavaScriptHandler({required String handlerName}) {
    return handlers.remove(handlerName);
  }

  @override
  void dispose({bool isKeepAlive = false}) {
    disposed = true;
    super.dispose(isKeepAlive: isKeepAlive);
  }
}

Future<void> _sendIncomingMethodCall(String channelName) async {
  final data = const StandardMethodCodec().encodeMethodCall(
    const MethodCall('ping'),
  );
  await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(channelName, data, (_) {});
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('CfClearanceRefreshService', () {
    late _HeadlessTestPlatform platform;
    late Directory cookieDir;

    setUpAll(() async {
      cookieDir = await Directory.systemTemp.createTemp('cf-refresh-test-');
      platform = _HeadlessTestPlatform();
      await platform.initialize(cookieDirectory: cookieDir.path);
    });

    setUp(() async {
      await CfClearanceRefreshService().resetForTest();
      await platform.reset();
      platform.headlessViews.clear();
      platform.loadedHtmls.clear();
      platform.runGates.clear();
      platform.disposeGates.clear();
      platform.onRunStarted = null;
      platform.onDisposeStarted = null;
      platform.nextRunError = null;
      platform.registerMethodChannelsOnRun = false;
    });

    tearDownAll(() async {
      await CfClearanceRefreshService().resetForTest();
      if (cookieDir.existsSync()) {
        await cookieDir.delete(recursive: true);
      }
    });

    test('isClearanceSnapshotAdvanced 允许从无到有铸造首枚 cf_clearance', () {
      expect(
        CfClearanceRefreshService.isClearanceSnapshotAdvanced(
          previousValue: null,
          previousExpires: null,
          currentValue: 'minted-first-value',
          currentExpires: null,
        ),
        isTrue,
      );
      expect(
        CfClearanceRefreshService.isClearanceSnapshotAdvanced(
          previousValue: 'old-value',
          previousExpires: null,
          currentValue: 'old-value',
          currentExpires: null,
        ),
        isFalse,
      );
      final base = DateTime(2026, 11, 26, 10, 0, 0);
      expect(
        CfClearanceRefreshService.isClearanceSnapshotAdvanced(
          previousValue: 'same-value',
          previousExpires: base,
          currentValue: 'same-value',
          currentExpires: base.add(const Duration(seconds: 60)),
        ),
        isTrue,
      );
    });

    test('无现存 cf_clearance 时只要有 sitekey 即可从 0 启动 Turnstile 预热', () async {
      if (Platform.isWindows) return;

      final service = CfClearanceRefreshService();
      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();

      // 等待异步 _startWebView 启动完成
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(service.shouldBeRunningForTest, isTrue);
      expect(service.isRunningForTest, isTrue);
      expect(platform.headlessViews, hasLength(1));
      expect(platform.loadedHtmls, hasLength(1));
      expect(platform.loadedHtmls.single, contains('0x4AAAAAAAc2BQjPEms9tKlM'));

      // 模拟 Turnstile 从 0 铸造出 cf_clearance 并触发 token 回调，验证落库到 jar
      platform.cookies.values = [cfTestCookie('minted-from-zero')];
      final controller = platform.headlessViews.single._controller;
      controller.handlers['onTurnstileToken']?.call([
        {'length': 128},
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final synced = await CookieJarService().getCfClearance();
      expect(synced, 'minted-from-zero');
    });

    test('Turnstile 现场新铸的 cf_clearance 立即替换健康在位值并忽略旧残留', () async {
      if (Platform.isWindows) return;

      await CookieJarService().setCookie(
        'cf_clearance',
        'healthy-incumbent',
        expires: DateTime.now().toUtc().add(const Duration(days: 7)),
      );
      // 启动前 WebView 里已存在的旧残留必须被记入基线，不能借同步覆盖在位值。
      platform.cookies.values = [cfTestCookie('preexisting-stale-residue')];
      final service = CfClearanceRefreshService();
      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final initialAnchor = service.latestActivityAnchorForTest;
      expect(initialAnchor, isNotNull);

      // 仅旧残留存在时，即使触发 token 回调也不得覆盖健康在位值。
      final controller = platform.headlessViews.single._controller;
      controller.handlers['onTurnstileToken']?.call([
        {'length': 256},
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await CookieJarService().getCfClearance(), 'healthy-incumbent');

      // Turnstile 现场铸出全新 cf_clearance（与旧残留并存），应立即替换 jar 在位值。
      await Future<void>.delayed(const Duration(milliseconds: 20));
      platform.cookies.values = [
        cfTestCookie('preexisting-stale-residue'),
        cfTestCookie('turnstile-rotated-value'),
      ];
      controller.handlers['onTurnstileToken']?.call([
        {'length': 256},
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(
        await CookieJarService().getCfClearance(),
        'turnstile-rotated-value',
      );
      expect(
        service.latestActivityAnchorForTest!.isAfter(initialAnchor!),
        isTrue,
      );
    });

    test('pickFreshlyMintedClearance 仅接受不在基线中的唯一新值', () {
      expect(
        CfClearanceRefreshService.pickFreshlyMintedClearance(
          knownValues: {'old-a', 'incumbent'},
          currentWebViewValues: {'old-a', 'fresh-b'},
        ),
        'fresh-b',
      );
      expect(
        CfClearanceRefreshService.pickFreshlyMintedClearance(
          knownValues: {'old-a'},
          currentWebViewValues: {'old-a'},
        ),
        isNull,
      );
      expect(
        CfClearanceRefreshService.pickFreshlyMintedClearance(
          knownValues: {'old-a'},
          currentWebViewValues: {'fresh-1', 'fresh-2'},
        ),
        isNull,
      );
    });

    test('启动基线读取失败时禁用本代新票晋升，防止误放旧残留', () async {
      if (Platform.isWindows) return;

      await CookieJarService().setCookie(
        'cf_clearance',
        'healthy-incumbent',
        expires: DateTime.now().toUtc().add(const Duration(days: 7)),
      );
      var readCount = 0;
      platform.cookies.readSnapshot = () async {
        readCount++;
        if (readCount == 1) {
          throw StateError('cookie store timeout');
        }
        return [cfTestCookie('untracked-old-residue')];
      };

      final service = CfClearanceRefreshService();
      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final controller = platform.headlessViews.single._controller;
      controller.handlers['onTurnstileToken']?.call([
        {'length': 256},
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(await CookieJarService().getCfClearance(), 'healthy-incumbent');
    });

    test('/challenge 短保护窗内保留高权重票，解除后 Turnstile 新票立刻生效', () async {
      if (Platform.isWindows) return;

      await CookieJarService().setCookie(
        'cf_clearance',
        'challenge-high-trust',
        expires: DateTime.now().toUtc().add(const Duration(days: 7)),
      );
      CfClearanceAuthority.instance.noteChallengeVerified(
        'challenge-high-trust',
      );
      platform.cookies.values = [cfTestCookie('challenge-high-trust')];

      final service = CfClearanceRefreshService();
      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // 保护窗内 Turnstile 首铸新票不顶替刚过完 /challenge 的高权重票
      platform.cookies.values = [cfTestCookie('turnstile-first-mint')];
      final controller = platform.headlessViews.single._controller;
      controller.handlers['onTurnstileToken']?.call([
        {'length': 256},
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await CookieJarService().getCfClearance(), 'challenge-high-trust');

      // 保护窗解除（如在位值被撞或超窗）后，下一次回调立刻晋升 Turnstile 新票
      CfClearanceAuthority.instance.noteIncumbentChallenged(
        'challenge-high-trust',
      );
      controller.handlers['onTurnstileToken']?.call([
        {'length': 256},
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(await CookieJarService().getCfClearance(), 'turnstile-first-mint');
    });

    test('run() 未返回时 await stop() 必须等待其启动收尾并销毁，不提前返回也不重复销毁', () async {
      final service = CfClearanceRefreshService()
        ..debugIsWindowsOverride = false;
      final runGate = Completer<void>();
      final runStarted = Completer<_FakeHeadlessWebView>();
      platform.runGates.add(runGate);
      platform.onRunStarted = (view) {
        if (!runStarted.isCompleted) runStarted.complete(view);
      };

      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();

      final view = await runStarted.future;
      expect(view.isRunning(), isFalse);

      var stopCompleted = false;
      final stopFuture = service.stop().then((_) => stopCompleted = true);

      // 超过 150ms 销毁宽限期后，只要 run() 尚未返回，stopFuture 仍不能提前完成
      await Future<void>.delayed(const Duration(milliseconds: 220));
      expect(stopCompleted, isFalse);
      expect(view.disposed, isFalse);
      expect(view.disposeCalls, 0);

      // 放行 run() 后，stopFuture 在完成单次销毁后才返回
      runGate.complete();
      await stopFuture;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(stopCompleted, isTrue);
      expect(view.disposed, isTrue);
      expect(view.disposeCalls, 1);
      expect(view.isRunning(), isFalse);
      expect(service.isRunningForTest, isFalse);
    });

    test('run() 在 stop() 宽限期内返回时单飞去重，不会二次 dispose', () async {
      final service = CfClearanceRefreshService()
        ..debugIsWindowsOverride = false;
      final runGate = Completer<void>();
      final runStarted = Completer<_FakeHeadlessWebView>();
      platform.runGates.add(runGate);
      platform.onRunStarted = (view) {
        if (!runStarted.isCompleted) runStarted.complete(view);
      };

      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();

      final view = await runStarted.future;
      final stopFuture = service.stop();

      // 在 150ms 宽限期内释放 run()，让 _createAndRunWebView 与 _disposeWebViewImpl 交汇
      await Future<void>.delayed(const Duration(milliseconds: 20));
      runGate.complete();
      await stopFuture;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(view.disposed, isTrue);
      expect(view.disposeCalls, 1);
      expect(view.isRunning(), isFalse);
    });

    test('run() 挂起期间 stop() 再 start() 排队重启，旧实例收尾销毁后才建新代际且绝不误杀新实例',
        () async {
      final service = CfClearanceRefreshService()
        ..debugIsWindowsOverride = false;
      final oldRunGate = Completer<void>();
      final firstStarted = Completer<_FakeHeadlessWebView>();
      final secondStarted = Completer<_FakeHeadlessWebView>();
      platform.runGates.add(oldRunGate);
      platform.onRunStarted = (view) {
        if (!firstStarted.isCompleted) {
          firstStarted.complete(view);
        } else if (!secondStarted.isCompleted) {
          secondStarted.complete(view);
        }
      };

      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();
      final oldView = await firstStarted.future;

      final stopFuture = service.stop();
      // stop 尚未完成前再次 start，应排队等待旧实例彻底销毁后再启动新代际
      service.start();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(secondStarted.isCompleted, isFalse);

      oldRunGate.complete();
      await stopFuture;
      final newView = await secondStarted.future;
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(oldView.disposed, isTrue);
      expect(oldView.disposeCalls, 1);
      expect(newView, isNot(same(oldView)));
      expect(newView.disposed, isFalse);
      expect(newView.disposeCalls, 0);
      expect(newView.isRunning(), isTrue);
      expect(service.isRunningForTest, isTrue);
    });

    test('run() 在注册通道处理器后抛错时，进入重试前回滚销毁 controller 并解绑平台通道处理器', () async {
      final service = CfClearanceRefreshService()
        ..debugIsWindowsOverride = false;
      final runGate = Completer<void>();
      final runStarted = Completer<_FakeHeadlessWebView>();
      platform
        ..registerMethodChannelsOnRun = true
        ..nextRunError = PlatformException(
          code: 'run_failed',
          message: 'native init failed',
        )
        ..runGates.add(runGate)
        ..onRunStarted = (view) {
          if (!runStarted.isCompleted) runStarted.complete(view);
        };

      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();

      final view = await runStarted.future;
      final headlessChannel =
          'com.pichillilorenzo/flutter_headless_inappwebview_${view.id}';
      final controllerChannel =
          'com.pichillilorenzo/flutter_inappwebview_${view.id}';

      // 抛错前确认两条平台通道处理器均已挂到 BinaryMessenger
      await _sendIncomingMethodCall(headlessChannel);
      await _sendIncomingMethodCall(controllerChannel);
      expect(view.headlessChannelCalls, 1);
      expect(view.controllerChannelCalls, 1);

      // 放行 runGate 触发平台 run() 抛错
      runGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(view.isRunning(), isFalse);
      expect(view.disposeCalls, 0);
      expect(view._controller.disposed, isTrue);

      // 再次向两条通道投递平台消息：处理器已被解绑归零，不再回调旧实例
      await _sendIncomingMethodCall(headlessChannel);
      await _sendIncomingMethodCall(controllerChannel);
      expect(view.headlessChannelCalls, 1);
      expect(view.controllerChannelCalls, 1);
    });

    test('旧 WebView 基线读取晚返回成功快照时不会覆盖新实例基线', () async {
      final service = CfClearanceRefreshService()
        ..debugIsWindowsOverride = false;
      final baselineGateA = Completer<void>();
      final baselineEnteredA = Completer<void>();
      final baselineDoneB = Completer<void>();
      var baselineReadCount = 0;

      platform.cookies.readSnapshot = () async {
        // 忽略 WebViewCookiePriming.prime 的前置读取，只按实例区分基线读取
        if (platform.headlessViews.isEmpty) return const [];
        // 第二次启动前的 prime 阶段（刚 stop 完）同样跳过
        if (!service.isRunningForTest) return const [];

        baselineReadCount++;
        if (baselineReadCount == 1) {
          if (!baselineEnteredA.isCompleted) baselineEnteredA.complete();
          await baselineGateA.future;
          return [cfTestCookie('stale-a')];
        }
        if (!baselineDoneB.isCompleted) baselineDoneB.complete();
        return [cfTestCookie('fresh-b')];
      };

      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();
      await baselineEnteredA.future;
      final viewA = platform.headlessViews.single;

      // 停 A 并启 B，B 读取并写入自己的基线 fresh-b
      await service.stop();
      service.start();
      await baselineDoneB.future;
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(platform.headlessViews, hasLength(2));
      final viewB = platform.headlessViews.last;
      expect(viewB.isRunning(), isTrue);
      expect(service.baselineCapturedForTest, isTrue);
      expect(service.knownWebViewValuesForTest, {'fresh-b'});

      // 放行迟到的 A：不得覆盖 B 的 _knownWebViewValues 或 _baselineCaptured
      baselineGateA.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(service.baselineCapturedForTest, isTrue);
      expect(service.knownWebViewValuesForTest, {'fresh-b'});
      expect(viewA.disposed, isTrue);
      expect(viewA.disposeCalls, 1);
      expect(viewB.disposed, isFalse);
      expect(viewB.isRunning(), isTrue);
    });

    test('旧 WebView 基线读取晚返回抛错时不会破坏新实例基线状态', () async {
      final service = CfClearanceRefreshService()
        ..debugIsWindowsOverride = false;
      final baselineGateA = Completer<void>();
      final baselineEnteredA = Completer<void>();
      final baselineDoneB = Completer<void>();
      var baselineReadCount = 0;

      platform.cookies.readSnapshot = () async {
        if (platform.headlessViews.isEmpty || !service.isRunningForTest) {
          return const [];
        }
        baselineReadCount++;
        if (baselineReadCount == 1) {
          if (!baselineEnteredA.isCompleted) baselineEnteredA.complete();
          await baselineGateA.future;
          throw StateError('stale baseline error');
        }
        if (!baselineDoneB.isCompleted) baselineDoneB.complete();
        return [cfTestCookie('fresh-b')];
      };

      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();
      await baselineEnteredA.future;

      await service.stop();
      service.start();
      await baselineDoneB.future;
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(service.baselineCapturedForTest, isTrue);
      expect(service.knownWebViewValuesForTest, {'fresh-b'});

      baselineGateA.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(service.baselineCapturedForTest, isTrue);
      expect(service.knownWebViewValuesForTest, {'fresh-b'});
    });

    test('run() 挂起期间 pause() 切后台，半成品销毁且 resume() 后正常重建', () async {
      final service = CfClearanceRefreshService()
        ..debugIsWindowsOverride = false;
      final runGate = Completer<void>();
      final firstStarted = Completer<_FakeHeadlessWebView>();
      final secondStarted = Completer<_FakeHeadlessWebView>();
      platform.runGates.add(runGate);
      platform.onRunStarted = (view) {
        if (!firstStarted.isCompleted) {
          firstStarted.complete(view);
        } else if (!secondStarted.isCompleted) {
          secondStarted.complete(view);
        }
      };

      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();
      final firstView = await firstStarted.future;

      service.pause();
      runGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(firstView.disposed, isTrue);
      expect(firstView.disposeCalls, 1);
      expect(service.isRunningForTest, isFalse);

      // 回前台 resume() 应重新启动新的健康实例，而不是复用已销毁的半成品
      service.resume();
      final secondView = await secondStarted.future;
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(secondView, isNot(same(firstView)));
      expect(secondView.isRunning(), isTrue);
      expect(secondView.disposed, isFalse);
      expect(service.isRunningForTest, isTrue);
    });

    test('pause()->run() 进入孤儿 dispose() 挂起期间，resume() 不得提前建新实例且 stop() 必须等销毁完成',
        () async {
      final service = CfClearanceRefreshService()
        ..debugIsWindowsOverride = false;
      final runGate = Completer<void>();
      final disposeGate = Completer<void>();
      final runStarted = Completer<_FakeHeadlessWebView>();
      final disposeStarted = Completer<_FakeHeadlessWebView>();
      platform
        ..runGates.add(runGate)
        ..disposeGates.add(disposeGate)
        ..onRunStarted = (view) {
          if (!runStarted.isCompleted) runStarted.complete(view);
        }
        ..onDisposeStarted = (view) {
          if (!disposeStarted.isCompleted) disposeStarted.complete(view);
        };

      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();
      final orphanView = await runStarted.future;

      // 启动期间先 pause()，再放行 run() 触发孤儿销毁并挂在原生 disposeGate 上
      service.pause();
      runGate.complete();
      final disposingView = await disposeStarted.future;
      expect(disposingView, same(orphanView));
      expect(service.isRunningForTest, isFalse);
      expect(platform.headlessViews, hasLength(1));

      // 孤儿原生 dispose 尚未完成前先调 resume()，不得提前创建第二个 WebView 实例
      service.resume();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(platform.headlessViews, hasLength(1));

      // 接着调用 stop()，在原生 dispose 放行前 stopFuture 绝不能提前完成
      var stopCompleted = false;
      final stopFuture = service.stop().then((_) => stopCompleted = true);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(stopCompleted, isFalse);
      expect(platform.headlessViews, hasLength(1));

      // 放行原生 disposeGate：stopFuture 完成，仅销毁一次且未创建新实例
      disposeGate.complete();
      await stopFuture;
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(stopCompleted, isTrue);
      expect(orphanView.disposed, isTrue);
      expect(orphanView.disposeCalls, 1);
      expect(platform.headlessViews, hasLength(1));
      expect(service.isRunningForTest, isFalse);
    });

    test('pause()->run() 孤儿 dispose() 挂起期间仅调 resume()，待销毁完成后再建新实例', () async {
      final service = CfClearanceRefreshService()
        ..debugIsWindowsOverride = false;
      final runGate = Completer<void>();
      final disposeGate = Completer<void>();
      final firstStarted = Completer<_FakeHeadlessWebView>();
      final secondStarted = Completer<_FakeHeadlessWebView>();
      final disposeStarted = Completer<_FakeHeadlessWebView>();
      platform
        ..runGates.add(runGate)
        ..disposeGates.add(disposeGate)
        ..onRunStarted = (view) {
          if (!firstStarted.isCompleted) {
            firstStarted.complete(view);
          } else if (!secondStarted.isCompleted) {
            secondStarted.complete(view);
          }
        }
        ..onDisposeStarted = (view) {
          if (!disposeStarted.isCompleted) disposeStarted.complete(view);
        };

      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();
      final firstView = await firstStarted.future;

      service.pause();
      runGate.complete();
      await disposeStarted.future;

      // 孤儿仍在原生 dispose 中时调用 resume()：必须等销毁结束后才创建 secondView
      service.resume();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(secondStarted.isCompleted, isFalse);
      expect(platform.headlessViews, hasLength(1));

      disposeGate.complete();
      final secondView = await secondStarted.future;
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(firstView.disposed, isTrue);
      expect(firstView.disposeCalls, 1);
      expect(secondView, isNot(same(firstView)));
      expect(secondView.isRunning(), isTrue);
      expect(service.isRunningForTest, isTrue);
    });

    test('原生孤儿 dispose() 抛错时 stop() 显式失败、resume() 不建双实例且无未捕获异常，恢复后重试清理成功',
        () async {
      final zoneErrors = <Object>[];
      Object? firstStopError;
      late _FakeHeadlessWebView orphanView;
      late _FakeHeadlessWebView recoveredView;

      await runZonedGuarded<Future<void>>(
        () async {
          final service = CfClearanceRefreshService()
            ..debugIsWindowsOverride = false;
          final runGate = Completer<void>();
          final disposeGate = Completer<void>();
          final firstStarted = Completer<_FakeHeadlessWebView>();
          final secondStarted = Completer<_FakeHeadlessWebView>();
          final disposeStarted = Completer<_FakeHeadlessWebView>();
          platform
            ..runGates.add(runGate)
            ..disposeGates.add(disposeGate)
            ..onRunStarted = (view) {
              if (!firstStarted.isCompleted) {
                firstStarted.complete(view);
              } else if (!secondStarted.isCompleted) {
                secondStarted.complete(view);
              }
            }
            ..onDisposeStarted = (view) {
              if (!disposeStarted.isCompleted) disposeStarted.complete(view);
            };

          service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
          service.start();
          orphanView = await firstStarted.future;

          // pause()->run() 触发孤儿 dispose() 挂起在 disposeGate
          service.pause();
          runGate.complete();
          await disposeStarted.future;

          // 挂起期间同时触发 resume() 与 stop()
          service.resume();
          final stopFuture = service.stop();
          await Future<void>.delayed(const Duration(milliseconds: 20));

          // 模拟原生 dispose() 失败
          disposeGate.completeError(StateError('native dispose failed'));
          try {
            await stopFuture;
          } catch (e) {
            firstStopError = e;
          }
          await Future<void>.delayed(const Duration(milliseconds: 30));

          // 验证失败态：stop 报错、未建第二个实例、orphanView 仍未标记已销毁
          expect(firstStopError, isA<StateError>());
          expect(platform.headlessViews, hasLength(1));
          expect(orphanView.disposed, isFalse);
          expect(orphanView.disposeCalls, 1);
          expect(orphanView.disposeSuccessCount, 0);
          expect(orphanView.isRunning(), isTrue);

          // 模拟原生恢复：再次 stop() 对保留的失败实例重试清理并成功收敛
          await service.stop();
          expect(orphanView.disposed, isTrue);
          expect(orphanView.disposeCalls, 2);
          expect(orphanView.disposeSuccessCount, 1);
          expect(orphanView.isRunning(), isFalse);
          expect(platform.headlessViews, hasLength(1));

          // 清理收敛后重新 start() 可正常创建唯一新实例
          service.start();
          recoveredView = await secondStarted.future;
          await Future<void>.delayed(const Duration(milliseconds: 30));
        },
        (error, _) => zoneErrors.add(error),
      );

      expect(zoneErrors, isEmpty);
      expect(firstStopError, isA<StateError>());
      expect(orphanView.disposed, isTrue);
      expect(orphanView.disposeSuccessCount, 1);
      expect(recoveredView, isNot(same(orphanView)));
      expect(recoveredView.isRunning(), isTrue);
      expect(CfClearanceRefreshService().isRunningForTest, isTrue);
    });

    test('stopInBackground 在原生 dispose() 失败时不向 Zone 泄漏异常且保留实例供后续重试收敛', () async {
      final zoneErrors = <Object>[];
      late _FakeHeadlessWebView orphanView;
      var retryCompleted = false;

      await runZonedGuarded<Future<void>>(
        () async {
          final service = CfClearanceRefreshService()
            ..debugIsWindowsOverride = false;
          final runGate = Completer<void>();
          final disposeGate = Completer<void>();
          final firstStarted = Completer<_FakeHeadlessWebView>();
          final disposeStarted = Completer<_FakeHeadlessWebView>();
          platform
            ..runGates.add(runGate)
            ..disposeGates.add(disposeGate)
            ..onRunStarted = (view) {
              if (!firstStarted.isCompleted) {
                firstStarted.complete(view);
              }
            }
            ..onDisposeStarted = (view) {
              if (!disposeStarted.isCompleted) disposeStarted.complete(view);
            };

          service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
          service.start();
          orphanView = await firstStarted.future;

          // 启动期间切后台并放行 run() 进入孤儿 dispose() 挂起
          service.pause();
          runGate.complete();
          await disposeStarted.future;

          // 模拟登出 / 403 拦截器触发后台停止，随后原生 dispose() 抛错
          service.stopInBackground(reason: 'logout');
          await Future<void>.delayed(const Duration(milliseconds: 20));
          disposeGate.completeError(StateError('native bg dispose boom'));
          await Future<void>.delayed(const Duration(milliseconds: 50));

          // 绝不向 Zone 泄漏异常，同时失败实例仍未被标记清理，resume() 绝不创建双实例
          expect(orphanView.disposed, isFalse);
          expect(orphanView.disposeCalls, 1);
          expect(orphanView.disposeSuccessCount, 0);
          service.resume();
          await Future<void>.delayed(const Duration(milliseconds: 50));
          expect(platform.headlessViews, hasLength(1));

          // 原生恢复后再次 await stop() 可对该残留实例重试清理并成功收敛
          await service.stop();
          retryCompleted = true;
        },
        (error, _) => zoneErrors.add(error),
      );

      expect(zoneErrors, isEmpty);
      expect(retryCompleted, isTrue);
      expect(orphanView.disposed, isTrue);
      expect(orphanView.disposeCalls, 2);
      expect(orphanView.disposeSuccessCount, 1);
    });

    test('采集基线阶段被 stop() 打断后不会二次 dispose 或残留孤儿', () async {
      final service = CfClearanceRefreshService()
        ..debugIsWindowsOverride = false;
      final baselineGate = Completer<void>();
      final baselineEntered = Completer<void>();
      platform.cookies.readSnapshot = () async {
        // WebViewCookiePriming.prime 在创建 WebView 前也会读一次 cookie；
        // 只在 HeadlessInAppWebView 创建并运行后拦截 _captureKnownWebViewValues 阶段。
        if (platform.headlessViews.isNotEmpty) {
          if (!baselineEntered.isCompleted) baselineEntered.complete();
          await baselineGate.future;
        }
        return const [];
      };

      service.updateSitekey('0x4AAAAAAAc2BQjPEms9tKlM');
      service.start();
      await baselineEntered.future;

      final view = platform.headlessViews.single;
      expect(view.isRunning(), isTrue);

      await service.stop();
      expect(view.disposed, isTrue);
      expect(view.disposeCalls, 1);

      baselineGate.complete();
      await Future<void>.delayed(const Duration(milliseconds: 30));

      expect(view.disposed, isTrue);
      expect(view.disposeCalls, 1);
      expect(service.isRunningForTest, isFalse);
    });
  });
}
