import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart' as webview;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/user.dart';
import 'package:fluxdo/modules/mini_apps/mini_app.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_engine.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_providers.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_service.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_window_bridge.dart';
import 'package:fluxdo/modules/mini_apps/mini_app_window_session.dart';
import 'package:fluxdo/providers/core_providers.dart';
import 'package:fluxdo/services/auth_session.dart';

import '../../support/cf_test_platform.dart';

const app = MiniApp(
  id: '01a1b3ac-b68b-7d49-883d-51d49c784168',
  name: '测试',
  releaseNotes: '当前版本说明',
  discussionTopicId: 42,
);
final launchDetails = MiniAppDetails(
  app,
  'https://linux.do/apps/${app.id}?embed_mode=true',
  configuration: const {'channel': 'production'},
  feedback: const {'release_id': 12, 'can_rate': true, 'can_tip': true},
);

class _Me extends CurrentUserNotifier {
  @override
  User? build() => User(id: 2, username: 'me', trustLevel: 1);
}

class _Service extends MiniAppService {
  _Service() : super(dio: Dio());
  final scores = <int>[];
  final tips = <(int, String)>[];
  @override
  Future<MiniAppDetails> details(String id) async => detailsForTest;
  MiniAppDetails get detailsForTest => launchDetails;
  @override
  Future<void> rate(MiniAppDetails details, int score) async {
    scores.add(score);
  }

  @override
  Future<Map<String, dynamic>> tip(
    MiniAppDetails details,
    int amount,
    String requestId,
  ) async {
    tips.add((amount, requestId));
    return {'success': true};
  }

  @override
  Future<bool> favorite(MiniAppDetails details, bool value) async => value;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const codec = StandardMethodCodec();
  const windows = MethodChannel('mixin.one/desktop_multi_window');
  const channels = MethodChannel('mixin.one/desktop_multi_window/channels');

  test('完整 Flutter 窗口复用入口，通过宿主执行反馈并在账户撤销后拒绝请求', () async {
    final folder = await Directory.systemTemp.createTemp(
      'mini-app-window-test',
    );
    final platform = CfTestPlatform();
    await platform.initialize(cookieDirectory: folder.path);
    final service = _Service();
    final container = ProviderContainer(
      overrides: [
        miniAppServiceProvider.overrideWithValue(service),
        currentUserProvider.overrideWith(_Me.new),
      ],
    );
    addTearDown(container.dispose);
    final definitions = <Map<String, dynamic>>[];
    final controls = <String>[];
    binding.defaultBinaryMessenger.setMockMethodCallHandler(windows, (
      call,
    ) async {
      if (call.method == 'createWindow') {
        definitions.add(Map<String, dynamic>.from(call.arguments as Map));
        return 'child';
      }
      if (call.method == 'getAllWindows') return [];
      return null;
    });
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channels, (
      call,
    ) async {
      if (call.method == 'invokeMethod') {
        controls.add((call.arguments as Map)['method'] as String);
      }
      return null;
    });
    addTearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(windows, null);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channels, null);
    });
    final launch = Uri.parse('${launchDetails.embedUrl}&room=42');
    final cookiesReady = Completer<List<webview.Cookie>>();
    final cookieReadStarted = Completer<void>();
    var cookieReads = 0;
    platform.cookies.readSnapshot = () {
      cookieReads++;
      if (!cookieReadStarted.isCompleted) cookieReadStarted.complete();
      return cookiesReady.future;
    };
    const rawCookies = MethodChannel('com.fluxdo/raw_cookie');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(rawCookies, (
      call,
    ) async {
      if (call.method == 'getAllCookieInfos') {
        await platform.cookies.snapshot();
        return [];
      }
      return null;
    });
    addTearDown(() {
      if (!cookiesReady.isCompleted) cookiesReady.complete([]);
      binding.defaultBinaryMessenger.setMockMethodCallHandler(rawCookies, null);
    });
    await MiniAppWindowBridge.open(
      launchDetails,
      launch,
      engine: MiniAppEngine.lightweight,
      container: container,
      community: (_) async {},
    ).timeout(const Duration(seconds: 3));
    expect(cookieReads, 0, reason: '创建窗口不能等待 Cookie 同步');
    final arguments =
        jsonDecode(definitions.single['arguments'] as String) as Map;
    expect(arguments['type'], 'miniApp');
    expect(arguments.keys, unorderedEquals(['type', 'key']));

    Future<Object?> request(
      String method,
      Map<String, dynamic> args, {
      String? key,
    }) async {
      final done = Completer<Object?>();
      binding.defaultBinaryMessenger.handlePlatformMessage(
        channels.name,
        codec.encodeMethodCall(
          MethodCall('methodCall', {
            'channel': 'com.fluxdo/mini_app_host',
            'method': method,
            'arguments': {'key': key ?? arguments['key'], 'args': args},
          }),
        ),
        (reply) {
          try {
            done.complete(codec.decodeEnvelope(reply!));
          } catch (e, st) {
            done.completeError(e, st);
          }
        },
      );
      return done.future.timeout(
        const Duration(seconds: 3),
        onTimeout: () => throw StateError('窗口请求未完成: $method'),
      );
    }

    final bootstrap = miniAppWindowMap(await request('bootstrap', {}));
    expect(bootstrap['engine'], 'lightweight');
    var primed = false;
    final priming = request('prime', {}).then((_) => primed = true);
    await cookieReadStarted.future.timeout(const Duration(seconds: 3));
    expect(cookieReads, greaterThan(0));
    expect(primed, isFalse, reason: '运行页加载仍须等待 Cookie 对齐');
    cookiesReady.complete([]);
    await priming;
    platform.cookies.readSnapshot = null;
    const source = 'export const runtimeVersion = 1;';
    final hash = sha256.convert(utf8.encode(source)).toString();
    expect(
      await request('runtimeAsset', {
        'action': 'write',
        'hash': hash,
        'source': source,
      }),
      true,
    );
    expect(
      await request('runtimeAsset', {'action': 'read', 'hash': hash}),
      source,
    );
    await request('launchReport', {
      'appId': app.id,
      'engine': 'lightweight',
      'status': 'ready',
      'loaderStartMs': 40,
      'loaderDurationMs': 320,
      'packageSource': 'persistent',
    });
    await expectLater(
      request('launchReport', {
        'appId': 'other',
        'engine': 'lightweight',
        'status': 'ready',
        'loaderStartMs': 40,
        'loaderDurationMs': 320,
      }),
      throwsA(isA<PlatformException>()),
    );
    await MiniAppWindowBridge.open(
      launchDetails,
      launch,
      container: container,
      community: (_) async {},
    );
    expect(definitions, hasLength(1));
    expect(controls, contains('activate'));
    expect(bootstrap['entry'], launch.toString());
    final restored = MiniAppDetails.fromJson(
      miniAppWindowMap(bootstrap['details']),
    );
    expect(restored.app.releaseNotes, app.releaseNotes);
    expect(restored.app.discussionTopicId, 42);
    expect(restored.feedback['can_tip'], true);
    final client = MiniAppWindowService(MiniAppWindowSession(request));
    final changed = MiniAppWindowBridge.updates.stream.first;
    await client.rate(restored, 4);
    expect(await changed, app.id);
    expect(service.scores, [4]);
    await client.tip(restored, 3, 'stable-request-id');
    expect(service.tips.single, (3, 'stable-request-id'));
    expect(await client.favorite(restored, true), true);
    await expectLater(
      request('bootstrap', {}, key: 'another-window'),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(
      request('details', {'id': 'another-app'}),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(
      request('http', {'url': 'https://example.com'}),
      throwsA(anything),
    );
    await expectLater(
      request('report', {'releaseId': 99}),
      throwsA(isA<PlatformException>()),
    );
    // 关闭后立即撤销旧能力；再次打开必须建立新会话，不能复用旧版本资料。
    await request('closed', {});
    await expectLater(
      request('runtimeAsset', {'action': 'read', 'hash': hash}),
      throwsA(isA<PlatformException>()),
    );
    await expectLater(
      request('bootstrap', {}),
      throwsA(isA<PlatformException>()),
    );
    await MiniAppWindowBridge.open(
      launchDetails,
      launch,
      container: container,
      community: (_) async {},
    );
    expect(definitions, hasLength(2));
    expect(
      (jsonDecode(definitions.last['arguments'] as String) as Map)['key'],
      isNot(arguments['key']),
    );
    AuthSession().advance();
    await Future<void>.delayed(Duration.zero);
    expect(controls, contains('revoke'));
    await expectLater(
      request('rate', {'score': 5}),
      throwsA(isA<PlatformException>()),
    );
    expect(service.scores, [4]);
  }, skip: Platform.isAndroid || Platform.isIOS);

  test('独立窗口保留反馈业务错误与打赏请求 ID，不自动重试写操作', () async {
    var calls = 0;
    final client = MiniAppWindowService(
      MiniAppWindowSession((method, args) async {
        calls++;
        expect(args['requestId'], 'same-id');
        return {
          'error': {
            'status': 429,
            'data': {'error': 'cooldown'},
            'message': '请稍后重试',
          },
        };
      }),
    );
    await expectLater(
      client.tip(launchDetails, 3, 'same-id'),
      throwsA(
        isA<DioException>()
            .having((e) => e.response?.statusCode, '状态码', 429)
            .having((e) => e.response?.data, '业务错误', {'error': 'cooldown'}),
      ),
    );
    expect(calls, 1);
  });

  group('移动端/iPadOS 桥接生命周期与积压关闭 key (L-P1-12)', () {
    tearDown(() {
      MiniAppWindowBridge.debugResetForTest();
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MiniAppWindowBridge.channel,
        null,
      );
    });

    Future<Object?> invokeFromNative(String method, Object? arguments) {
      final done = Completer<Object?>();
      binding.defaultBinaryMessenger.handlePlatformMessage(
        MiniAppWindowBridge.channel.name,
        codec.encodeMethodCall(MethodCall(method, arguments)),
        (reply) {
          try {
            done.complete(codec.decodeEnvelope(reply!));
          } catch (error, stack) {
            done.completeError(error, stack);
          }
        },
      );
      return done.future.timeout(const Duration(seconds: 3));
    }

    test('初始化发送 ready 拉取并去重确认积压关闭 key；closed 对未知 key 幂等，需认证调用仍拒绝', () async {
      MiniAppWindowBridge.debugResetForTest();
      MiniAppWindowBridge.debugDesktopOverride = false;
      final service = _Service();
      final container = ProviderContainer(
        overrides: [
          miniAppServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(_Me.new),
        ],
      );
      addTearDown(container.dispose);

      final ackedBatches = <List<Object?>>[];
      final openedKeys = <String>[];
      var readyCalls = 0;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MiniAppWindowBridge.channel,
        (call) async {
          switch (call.method) {
            case 'ready':
              readyCalls++;
              return ['cold-stale-1', 'cold-stale-1', 'cold-stale-2'];
            case 'ackClosedKeys':
              ackedBatches.add(List<Object?>.from(call.arguments as List));
              return null;
            case 'open':
              final args = Map<String, dynamic>.from(call.arguments as Map);
              openedKeys.add(args['key'] as String);
              return true;
            case 'invalidate':
              return null;
          }
          return null;
        },
      );

      final launch = Uri.parse(launchDetails.embedUrl);
      expect(
        await MiniAppWindowBridge.open(
          launchDetails,
          launch,
          container: container,
          community: (_) async {},
        ),
        isTrue,
      );
      expect(readyCalls, 1);
      expect(ackedBatches, [
        ['cold-stale-1', 'cold-stale-2'],
      ]);
      expect(openedKeys, hasLength(1));

      // 冷启动无法匹配的旧 key 或未知 key 触发 closed 必须幂等成功且不误关新窗。
      expect(
        await invokeFromNative('closed', {'key': 'unknown-stale-key'}),
        isNull,
      );
      final bootstrap = miniAppWindowMap(
        await invokeFromNative('bootstrap', {
          'key': openedKeys.single,
          'args': <String, Object?>{},
        }),
      );
      expect(bootstrap['engine'], 'lightweight');

      // 需认证调用对未知 key 仍必须拒绝。
      await expectLater(
        invokeFromNative('bootstrap', {
          'key': 'unknown-stale-key',
          'args': <String, Object?>{},
        }),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'SESSION_REVOKED'),
        ),
      );

      // 真实 key 关闭后撤销会话，重复 closed 保持幂等成功。
      final updated = MiniAppWindowBridge.updates.stream.first;
      expect(
        await invokeFromNative('closed', {'key': openedKeys.single}),
        isNull,
      );
      expect(await updated, app.id);
      expect(
        await invokeFromNative('closed', {'key': openedKeys.single}),
        isNull,
      );
      await expectLater(
        invokeFromNative('bootstrap', {
          'key': openedKeys.single,
          'args': <String, Object?>{},
        }),
        throwsA(
          isA<PlatformException>().having((e) => e.code, 'code', 'SESSION_REVOKED'),
        ),
      );
    });

    test('open 挂起期间切号或提前关闭时重验 generation 与 session，不误删新会话且必清理 _opening', () async {
      MiniAppWindowBridge.debugResetForTest();
      MiniAppWindowBridge.debugDesktopOverride = false;
      final service = _Service();
      final container = ProviderContainer(
        overrides: [
          miniAppServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(_Me.new),
        ],
      );
      addTearDown(container.dispose);

      final pendingOpens = <Completer<bool>>[];
      final openedKeys = <String>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MiniAppWindowBridge.channel,
        (call) async {
          switch (call.method) {
            case 'ready':
              return <String>[];
            case 'open':
              final args = Map<String, dynamic>.from(call.arguments as Map);
              openedKeys.add(args['key'] as String);
              final completer = Completer<bool>();
              pendingOpens.add(completer);
              return completer.future;
            case 'invalidate':
              return null;
          }
          return null;
        },
      );

      final launch = Uri.parse(launchDetails.embedUrl);
      // 1. 挂起期间被原生 closed 提前关闭，随后迟到返回 true 必须重验并返回 false，且释放 _opening。
      final firstOpen = MiniAppWindowBridge.open(
        launchDetails,
        launch,
        container: container,
        community: (_) async {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(openedKeys, hasLength(1));
      await invokeFromNative('closed', {'key': openedKeys.first});
      pendingOpens.first.complete(true);
      expect(await firstOpen, isFalse);

      // 2. 再次 open 不会被旧 _opening 卡住；挂起期间切号后返回 true 必须返回 false。
      final secondOpen = MiniAppWindowBridge.open(
        launchDetails,
        launch,
        container: container,
        community: (_) async {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(openedKeys, hasLength(2));
      expect(openedKeys[1], isNot(openedKeys[0]));
      AuthSession().advance();
      pendingOpens[1].complete(true);
      expect(await secondOpen, isFalse);

      // 3. 切号后再开新会话正常成功。
      final thirdOpen = MiniAppWindowBridge.open(
        launchDetails,
        launch,
        container: container,
        community: (_) async {},
      );
      await Future<void>.delayed(Duration.zero);
      pendingOpens[2].complete(true);
      expect(await thirdOpen, isTrue);
      final bootstrap = miniAppWindowMap(
        await invokeFromNative('bootstrap', {
          'key': openedKeys[2],
          'args': <String, Object?>{},
        }),
      );
      expect(bootstrap['engine'], 'lightweight');
    });

    test('已打开的既有窗口再次激活被拒绝或失败时保留原会话与 URL，随后原生 closed 精确关闭一次', () async {
      MiniAppWindowBridge.debugResetForTest();
      MiniAppWindowBridge.debugDesktopOverride = false;
      final service = _Service();
      final container = ProviderContainer(
        overrides: [
          miniAppServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(_Me.new),
        ],
      );
      addTearDown(container.dispose);

      var openCount = 0;
      final openedKeys = <String>[];
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MiniAppWindowBridge.channel,
        (call) async {
          switch (call.method) {
            case 'ready':
              return <String>[];
            case 'open':
              openCount++;
              final args = Map<String, dynamic>.from(call.arguments as Map);
              openedKeys.add(args['key'] as String);
              if (openCount == 1) return true;
              if (openCount == 2) return false;
              throw PlatformException(
                code: 'SCENE_BUSY',
                message: '系统拒绝再次激活',
              );
            case 'invalidate':
              return null;
          }
          return null;
        },
      );

      final firstLaunch = Uri.parse('${launchDetails.embedUrl}&room=first');
      final secondLaunch = Uri.parse('${launchDetails.embedUrl}&room=second');
      final thirdLaunch = Uri.parse('${launchDetails.embedUrl}&room=third');

      // 1. 首次打开成功。
      expect(
        await MiniAppWindowBridge.open(
          launchDetails,
          firstLaunch,
          container: container,
          community: (_) async {},
        ),
        isTrue,
      );
      expect(openedKeys, hasLength(1));
      final activeKey = openedKeys.single;

      // 2. 第二次对同一小程序激活返回 false（模拟 iPad UIKit 拒绝再次激活）。
      expect(
        await MiniAppWindowBridge.open(
          launchDetails,
          secondLaunch,
          container: container,
          community: (_) async {},
        ),
        isFalse,
      );
      expect(openedKeys, [activeKey, activeKey]);

      // 原窗口仍存活：bootstrap 与 rate 使用原 key 必须继续成功，且 entry 恢复为原 URL。
      final bootstrapAfterFalse = miniAppWindowMap(
        await invokeFromNative('bootstrap', {
          'key': activeKey,
          'args': <String, Object?>{},
        }),
      );
      expect(bootstrapAfterFalse['entry'], firstLaunch.toString());
      expect(
        await invokeFromNative('rate', {
          'key': activeKey,
          'args': <String, Object?>{'score': 5},
        }),
        {'value': null},
      );
      expect(service.scores, [5]);

      // 3. 第三次再次激活抛异常同样不得误删既有存活会话。
      await expectLater(
        MiniAppWindowBridge.open(
          launchDetails,
          thirdLaunch,
          container: container,
          community: (_) async {},
        ),
        throwsA(isA<PlatformException>()),
      );
      final bootstrapAfterError = miniAppWindowMap(
        await invokeFromNative('bootstrap', {
          'key': activeKey,
          'args': <String, Object?>{},
        }),
      );
      expect(bootstrapAfterError['entry'], firstLaunch.toString());

      // 4. 原生随后发 closed(key) 精确关闭一次并撤销会话，重复 closed 幂等不再广播。
      final updatedEvents = <String>[];
      final sub = MiniAppWindowBridge.updates.stream.listen(updatedEvents.add);
      addTearDown(sub.cancel);

      expect(await invokeFromNative('closed', {'key': activeKey}), isNull);
      await Future<void>.delayed(Duration.zero);
      expect(updatedEvents, [app.id]);

      expect(await invokeFromNative('closed', {'key': activeKey}), isNull);
      await Future<void>.delayed(Duration.zero);
      expect(updatedEvents, [app.id]);

      await expectLater(
        invokeFromNative('bootstrap', {
          'key': activeKey,
          'args': <String, Object?>{},
        }),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'SESSION_REVOKED',
          ),
        ),
      );
    });

    test('既有窗口再次激活挂起期间收到原生 closed 后，迟到的激活失败绝不恢复旧会话或旧 URL', () async {
      MiniAppWindowBridge.debugResetForTest();
      MiniAppWindowBridge.debugDesktopOverride = false;
      final service = _Service();
      final container = ProviderContainer(
        overrides: [
          miniAppServiceProvider.overrideWithValue(service),
          currentUserProvider.overrideWith(_Me.new),
        ],
      );
      addTearDown(container.dispose);

      final pendingReopens = <Completer<bool>>[];
      final openedKeys = <String>[];
      var openCount = 0;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(
        MiniAppWindowBridge.channel,
        (call) async {
          switch (call.method) {
            case 'ready':
              return <String>[];
            case 'open':
              openCount++;
              final args = Map<String, dynamic>.from(call.arguments as Map);
              openedKeys.add(args['key'] as String);
              // 第 1、3、5 次为新建窗口直接成功；第 2、4 次为既有窗口再激活，挂起等待并发 closed。
              if (openCount == 2 || openCount == 4) {
                final completer = Completer<bool>();
                pendingReopens.add(completer);
                return completer.future;
              }
              return true;
            case 'invalidate':
              return null;
          }
          return null;
        },
      );

      final firstLaunch = Uri.parse('${launchDetails.embedUrl}&room=first');
      final secondLaunch = Uri.parse('${launchDetails.embedUrl}&room=second');
      final thirdLaunch = Uri.parse('${launchDetails.embedUrl}&room=third');

      // 场景 A：再激活挂起期间收到 closed，随后再激活返回 false，绝不恢复已关闭会话。
      expect(
        await MiniAppWindowBridge.open(
          launchDetails,
          firstLaunch,
          container: container,
          community: (_) async {},
        ),
        isTrue,
      );
      final keyA = openedKeys.last;
      final reopenFalseFuture = MiniAppWindowBridge.open(
        launchDetails,
        secondLaunch,
        container: container,
        community: (_) async {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(pendingReopens, hasLength(1));

      expect(await invokeFromNative('closed', {'key': keyA}), isNull);
      pendingReopens.last.complete(false);
      expect(await reopenFalseFuture, isFalse);
      await expectLater(
        invokeFromNative('bootstrap', {
          'key': keyA,
          'args': <String, Object?>{},
        }),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'SESSION_REVOKED',
          ),
        ),
      );

      // 场景 B：再激活挂起期间收到 closed，随后再激活抛异常，同样绝不恢复旧会话。
      expect(
        await MiniAppWindowBridge.open(
          launchDetails,
          firstLaunch,
          container: container,
          community: (_) async {},
        ),
        isTrue,
      );
      final keyB = openedKeys.last;
      expect(keyB, isNot(keyA));
      final reopenErrorFuture = MiniAppWindowBridge.open(
        launchDetails,
        secondLaunch,
        container: container,
        community: (_) async {},
      );
      await Future<void>.delayed(Duration.zero);
      expect(pendingReopens, hasLength(2));

      expect(await invokeFromNative('closed', {'key': keyB}), isNull);
      pendingReopens.last.completeError(
        PlatformException(code: 'SCENE_CLOSED', message: '场景已关闭'),
      );
      await expectLater(reopenErrorFuture, throwsA(isA<PlatformException>()));
      await expectLater(
        invokeFromNative('bootstrap', {
          'key': keyB,
          'args': <String, Object?>{},
        }),
        throwsA(
          isA<PlatformException>().having(
            (e) => e.code,
            'code',
            'SESSION_REVOKED',
          ),
        ),
      );

      // 场景 C：随后新开会话拿到全新 key 与最新 URL 正常可用。
      expect(
        await MiniAppWindowBridge.open(
          launchDetails,
          thirdLaunch,
          container: container,
          community: (_) async {},
        ),
        isTrue,
      );
      final keyC = openedKeys.last;
      expect(keyC, isNot(keyB));
      final bootstrapC = miniAppWindowMap(
        await invokeFromNative('bootstrap', {
          'key': keyC,
          'args': <String, Object?>{},
        }),
      );
      expect(bootstrapC['entry'], thirdLaunch.toString());
    });
  });
}
