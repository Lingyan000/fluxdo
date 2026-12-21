import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/network/core/net_core_bindings.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';
import 'package:fluxdo/services/network/edge_select/edge_select_models.dart';
import 'package:fluxdo/services/network/edge_select/edge_select_service.dart';
import 'package:fluxdo/utils/time_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeControlExecutor implements NetCoreControlExecutor {
  int startCount = 0;

  @override
  Future<int> readHostGeneration() async => 1;

  @override
  Future<NetCoreStartResult> start(
    String configJson, {
    required bool forceRestart,
  }) async {
    startCount++;
    return (
      port: 18080 + startCount,
      statusJson: jsonEncode({'running': true, 'port': 18080 + startCount}),
    );
  }

  @override
  Future<NetCoreShutdownResult> shutdown({int? expectedHostGeneration}) async =>
      NetCoreShutdownResult.stopped;

  @override
  Future<String?> statusJson() async =>
      jsonEncode({'running': true, 'port': 18080 + startCount});

  @override
  Future<String?> generateCa() async => null;

  @override
  Future<String?> dnsCacheJson() async => null;

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EdgeSelectStatus JSON 解析', () {
    test('完整 JSON 正确解析 winner、计数、UTC 时间与不透明 state', () {
      const raw = '''
      {
        "enabled": true,
        "phase": "ready",
        "winner": {
          "ip": "104.16.1.2",
          "family": "v4",
          "rttMs": 123,
          "selectedAt": "2026-12-18T09:00:00Z"
        },
        "tested": 24,
        "passed": 5,
        "lastError": null,
        "lastRaceAt": "2026-12-18T09:00:00Z",
        "state": {
          "version": 1,
          "cachedIps": ["104.16.1.2", "104.16.1.3"]
        }
      }
      ''';

      final status = EdgeSelectStatus.tryParseJson(raw);
      expect(status, isNotNull);
      expect(status!.enabled, isTrue);
      expect(status.phase, EdgeSelectPhase.ready);
      expect(status.tested, 24);
      expect(status.passed, 5);
      expect(status.lastError, isNull);
      expect(status.lastRaceAt, TimeUtils.parseUtcTime('2026-12-18T09:00:00Z'));

      final winner = status.winner;
      expect(winner, isNotNull);
      expect(winner!.ip, '104.16.1.2');
      expect(winner.family, 'v4');
      expect(winner.rttMs, 123);
      expect(winner.selectedAt, TimeUtils.parseUtcTime('2026-12-18T09:00:00Z'));
      expect(status.state, {
        'version': 1,
        'cachedIps': ['104.16.1.2', '104.16.1.3'],
      });
    });

    test('winner 为 null 或缺少 ip 时容错处理', () {
      final nullWinner = EdgeSelectStatus.tryParseJson(
        jsonEncode({
          'enabled': true,
          'phase': 'racing',
          'winner': null,
          'tested': 10,
          'passed': 0,
          'lastError': 'timeout',
        }),
      );
      expect(nullWinner, isNotNull);
      expect(nullWinner!.phase, EdgeSelectPhase.racing);
      expect(nullWinner.winner, isNull);
      expect(nullWinner.lastError, 'timeout');

      final emptyIpWinner = EdgeSelectStatus.tryParseJson(
        jsonEncode({
          'enabled': true,
          'phase': 'failed',
          'winner': {'ip': '   ', 'rttMs': 50},
        }),
      );
      expect(emptyIpWinner, isNotNull);
      expect(emptyIpWinner!.phase, EdgeSelectPhase.failed);
      expect(emptyIpWinner.winner, isNull);
    });

    test('字段缺失或含未知字段时安全容错，不抛异常', () {
      final minimal = EdgeSelectStatus.tryParseJson('{}');
      expect(minimal, isNotNull);
      expect(minimal!.enabled, isFalse);
      expect(minimal.phase, EdgeSelectPhase.unknown);
      expect(minimal.winner, isNull);
      expect(minimal.tested, 0);
      expect(minimal.passed, 0);
      expect(minimal.lastError, isNull);
      expect(minimal.lastRaceAt, isNull);
      expect(minimal.state, isNull);

      final withUnknown = EdgeSelectStatus.tryParseJson(
        jsonEncode({
          'enabled': true,
          'phase': 'ready',
          'tested': 8,
          'passed': 4,
          'unknownField': 'future-value',
          'nestedExtra': {'a': 1, 'b': [2, 3]},
        }),
      );
      expect(withUnknown, isNotNull);
      expect(withUnknown!.enabled, isTrue);
      expect(withUnknown.phase, EdgeSelectPhase.ready);
      expect(withUnknown.tested, 8);
      expect(withUnknown.passed, 4);
    });

    test('非法 JSON 或非对象载荷返回 null', () {
      for (final invalid in [null, '', '   ', '{broken', '[]', '"text"', '42']) {
        expect(EdgeSelectStatus.tryParseJson(invalid), isNull, reason: '$invalid');
      }
    });
  });

  group('EdgeSelectService 默认值、持久化与核心交互', () {
    test('默认总开关关闭、atlas 与社区域名子开关默认开启', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final executor = _FakeControlExecutor();
      final core = NetCoreService.forTesting(
        controlExecutor: executor,
        supportsEdgeSelect: true,
        setEdgeSelectHandler: (_) => 0,
        edgeSelectStatusJsonHandler: () => null,
        edgeSelectReselectHandler: (_) => 0,
      );
      final service = EdgeSelectService.forTesting(coreService: core);
      addTearDown(service.disposeForTesting);

      expect(service.current.enabled, isFalse);
      expect(service.current.atlasEnabled, isTrue);
      expect(service.current.communityEnabled, isTrue);

      await service.initialize(prefs);
      expect(service.current.enabled, isFalse);
      expect(service.current.atlasEnabled, isTrue);
      expect(service.current.communityEnabled, isTrue);
      expect(service.persistedState, isNull);
      expect(service.isPolling, isFalse);
    });

    test('核心启动、重建与设置变化均推送约定配置，且 state 变化落盘并原样回传', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final executor = _FakeControlExecutor();
      final pushedConfigs = <Map<String, dynamic>>[];
      var currentStatusJson = jsonEncode({
        'enabled': true,
        'phase': 'ready',
        'winner': {
          'ip': '104.16.1.2',
          'family': 'v4',
          'rttMs': 88,
          'selectedAt': '2026-12-18T09:00:00Z',
        },
        'tested': 16,
        'passed': 4,
        'lastError': null,
        'lastRaceAt': '2026-12-18T09:00:00Z',
        'state': {'epoch': 1, 'best': '104.16.1.2'},
      });

      final core = NetCoreService.forTesting(
        controlExecutor: executor,
        supportsEdgeSelect: true,
        setEdgeSelectHandler: (configJson) {
          pushedConfigs.add(
            (jsonDecode(configJson) as Map).cast<String, dynamic>(),
          );
          return 0;
        },
        edgeSelectStatusJsonHandler: () => currentStatusJson,
        edgeSelectReselectHandler: (_) => 0,
      );

      final service = EdgeSelectService.forTesting(
        coreService: core,
        pollInterval: const Duration(milliseconds: 50),
      );
      addTearDown(service.disposeForTesting);

      await service.initialize(prefs);
      await core.start(const NetCoreConfig());

      // 核心首次启动后即下发一次初始配置（默认 enabled=false）
      expect(pushedConfigs, hasLength(1));
      expect(pushedConfigs.last['enabled'], isFalse);
      expect(pushedConfigs.last['hosts'], ['linux.do', 'ldstatic.com']);
      expect(pushedConfigs.last['probeHost'], 'linux.do');
      expect(pushedConfigs.last['state'], isNull);

      // 开启总开关：落盘、推送含 atlas 与 community 的配置，并立即拉取状态与持久化 state
      expect(await service.setEnabled(true), isTrue);
      expect(prefs.getBool(EdgeSelectConstants.enabledKey), isTrue);
      expect(pushedConfigs.last, {
        'enabled': true,
        'hosts': ['linux.do', 'ldstatic.com'],
        'probeHost': 'linux.do',
        'atlasRoutesUrl': 'https://atlas.1molchuan.top/v1/routes',
        'communityDomains': true,
        'state': null,
      });
      expect(service.isPolling, isTrue);
      expect(
        jsonDecode(prefs.getString(EdgeSelectConstants.stateKey)!),
        {'epoch': 1, 'best': '104.16.1.2'},
      );

      // 关闭 atlas 子开关 -> atlasRoutesUrl 变为 null
      await service.setAtlasEnabled(false);
      expect(prefs.getBool(EdgeSelectConstants.atlasKey), isFalse);
      expect(pushedConfigs.last['atlasRoutesUrl'], isNull);
      expect(pushedConfigs.last['communityDomains'], isTrue);
      expect(pushedConfigs.last['state'], {'epoch': 1, 'best': '104.16.1.2'});

      // 关闭社区域名子开关 -> communityDomains 变为 false
      await service.setCommunityEnabled(false);
      expect(prefs.getBool(EdgeSelectConstants.communityKey), isFalse);
      expect(pushedConfigs.last['communityDomains'], isFalse);

      // 核心重建（forceRestart）后自动再次下发并带上最新持久化 state
      currentStatusJson = jsonEncode({
        'enabled': true,
        'phase': 'ready',
        'tested': 20,
        'passed': 6,
        'state': {'epoch': 2, 'best': '104.17.2.3'},
      });
      await service.refreshStatus();
      expect(
        jsonDecode(prefs.getString(EdgeSelectConstants.stateKey)!),
        {'epoch': 2, 'best': '104.17.2.3'},
      );

      final beforeRestartCount = pushedConfigs.length;
      await core.start(const NetCoreConfig(), forceRestart: true);
      expect(pushedConfigs.length, greaterThan(beforeRestartCount));
      expect(pushedConfigs.last['enabled'], isTrue);
      expect(pushedConfigs.last['state'], {'epoch': 2, 'best': '104.17.2.3'});

      // 模拟重启应用：新实例从 SharedPreferences 恢复设置与 state 并回传核心
      final pushedAfterReboot = <Map<String, dynamic>>[];
      final core2 = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        supportsEdgeSelect: true,
        setEdgeSelectHandler: (configJson) {
          pushedAfterReboot.add(
            (jsonDecode(configJson) as Map).cast<String, dynamic>(),
          );
          return 0;
        },
        edgeSelectStatusJsonHandler: () => currentStatusJson,
        edgeSelectReselectHandler: (_) => 0,
      );
      final restored = EdgeSelectService.forTesting(coreService: core2);
      addTearDown(restored.disposeForTesting);

      await restored.initialize(prefs);
      await core2.start(const NetCoreConfig());
      expect(restored.current.enabled, isTrue);
      expect(restored.current.atlasEnabled, isFalse);
      expect(restored.current.communityEnabled, isFalse);
      expect(pushedAfterReboot.last, {
        'enabled': true,
        'hosts': ['linux.do', 'ldstatic.com'],
        'probeHost': 'linux.do',
        'atlasRoutesUrl': null,
        'communityDomains': false,
        'state': {'epoch': 2, 'best': '104.17.2.3'},
      });

      // 关闭总开关 -> 停止轮询并通知核心 enabled=false
      expect(await service.setEnabled(false), isTrue);
      expect(service.isPolling, isFalse);
      expect(pushedConfigs.last['enabled'], isFalse);
      expect(prefs.getBool(EdgeSelectConstants.enabledKey), isFalse);
    });

    test('退到后台停止轮询，回到前台恢复轮询并立即刷新状态', () async {
      SharedPreferences.setMockInitialValues({
        EdgeSelectConstants.enabledKey: true,
      });
      final prefs = await SharedPreferences.getInstance();
      var pollCount = 0;

      final core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        supportsEdgeSelect: true,
        setEdgeSelectHandler: (_) => 0,
        edgeSelectStatusJsonHandler: () {
          pollCount++;
          return jsonEncode({
            'enabled': true,
            'phase': 'ready',
            'tested': pollCount,
            'passed': 1,
          });
        },
        edgeSelectReselectHandler: (_) => 0,
      );
      final service = EdgeSelectService.forTesting(
        coreService: core,
        pollInterval: const Duration(milliseconds: 30),
      );
      addTearDown(service.disposeForTesting);

      await service.initialize(prefs);
      await core.start(const NetCoreConfig());
      expect(service.isPolling, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(pollCount, greaterThanOrEqualTo(2));

      // 退到后台：立即停表，不再增长
      service.setForeground(false);
      expect(service.isPolling, isFalse);
      final countAtBackground = pollCount;
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(pollCount, countAtBackground);

      // 回到前台：恢复轮询并立即拉取一次
      service.setForeground(true);
      expect(service.isPolling, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(pollCount, greaterThan(countAtBackground));
    });

    test('手动重新优选正确区分已开始、冷却中与失败', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var nextCode = 0;
      String? lastReason;

      final core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        supportsEdgeSelect: true,
        setEdgeSelectHandler: (_) => 0,
        edgeSelectStatusJsonHandler: () => jsonEncode({
          'enabled': true,
          'phase': 'racing',
        }),
        edgeSelectReselectHandler: (reason) {
          lastReason = reason;
          return nextCode;
        },
      );
      final service = EdgeSelectService.forTesting(coreService: core);
      addTearDown(service.disposeForTesting);
      await service.initialize(prefs);

      nextCode = 0;
      expect(await service.reselect(), EdgeSelectReselectResult.started);
      expect(lastReason, 'manual');
      expect(service.status?.phase, EdgeSelectPhase.racing);

      nextCode = 1;
      expect(await service.reselect(), EdgeSelectReselectResult.cooldown);

      nextCode = -2;
      expect(await service.reselect(), EdgeSelectReselectResult.failed);
    });

    test('自定义 Atlas 地址支持默认、保存、非法输入拦截、恢复默认与关闭时传 null', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final pushedConfigs = <Map<String, dynamic>>[];

      final core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        supportsEdgeSelect: true,
        setEdgeSelectHandler: (configJson) {
          pushedConfigs.add(
            (jsonDecode(configJson) as Map).cast<String, dynamic>(),
          );
          return 0;
        },
        edgeSelectStatusJsonHandler: () => jsonEncode({
          'enabled': true,
          'phase': 'ready',
        }),
        edgeSelectReselectHandler: (_) => 0,
      );
      final service = EdgeSelectService.forTesting(coreService: core);
      addTearDown(service.disposeForTesting);

      await service.initialize(prefs);
      await core.start(const NetCoreConfig());
      await service.setEnabled(true);

      // 默认状态使用默认 Atlas 地址
      expect(service.current.customAtlasUrl, isNull);
      expect(service.current.isUsingDefaultAtlasUrl, isTrue);
      expect(
        service.current.effectiveAtlasUrl,
        EdgeSelectConstants.atlasRoutesUrl,
      );
      expect(
        pushedConfigs.last['atlasRoutesUrl'],
        EdgeSelectConstants.atlasRoutesUrl,
      );

      // 非法地址均被拦截，不保存也不下发
      final pushCountBeforeInvalid = pushedConfigs.length;
      for (final invalid in [
        'http://atlas.example.com/v1/routes',
        'atlas.example.com/v1/routes',
        'https://',
        'https:///v1/routes',
        'https://user:pass@atlas.example.com/v1/routes',
        'https://atlas.example.com/v1/routes with space',
        'https://atlas.example.com/v1/routes#section',
      ]) {
        expect(
          await service.setAtlasRoutesUrl(invalid),
          isFalse,
          reason: invalid,
        );
      }
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), isNull);
      expect(service.current.customAtlasUrl, isNull);
      expect(pushedConfigs.length, pushCountBeforeInvalid);

      // 保存合法的 https:// 自定义地址并下发给核心
      const customUrl = 'https://mirror.example.com/v1/routes';
      expect(await service.setAtlasRoutesUrl('  $customUrl  '), isTrue);
      expect(service.current.customAtlasUrl, customUrl);
      expect(service.current.isUsingDefaultAtlasUrl, isFalse);
      expect(service.current.effectiveAtlasUrl, customUrl);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), customUrl);
      expect(pushedConfigs.last['atlasRoutesUrl'], customUrl);

      // 关闭 Atlas 开关时向核心传 null，重新开启后继续使用自定义地址
      await service.setAtlasEnabled(false);
      expect(pushedConfigs.last['atlasRoutesUrl'], isNull);
      await service.setAtlasEnabled(true);
      expect(pushedConfigs.last['atlasRoutesUrl'], customUrl);

      // 重启后从持久化恢复自定义地址
      final restoredPushes = <Map<String, dynamic>>[];
      final core2 = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        supportsEdgeSelect: true,
        setEdgeSelectHandler: (configJson) {
          restoredPushes.add(
            (jsonDecode(configJson) as Map).cast<String, dynamic>(),
          );
          return 0;
        },
        edgeSelectStatusJsonHandler: () => jsonEncode({
          'enabled': true,
          'phase': 'ready',
        }),
        edgeSelectReselectHandler: (_) => 0,
      );
      final restored = EdgeSelectService.forTesting(coreService: core2);
      addTearDown(restored.disposeForTesting);
      await restored.initialize(prefs);
      await core2.start(const NetCoreConfig());
      expect(restored.current.customAtlasUrl, customUrl);
      expect(restoredPushes.last['atlasRoutesUrl'], customUrl);

      // 恢复默认后清除持久化键并回推默认地址
      expect(await service.resetAtlasRoutesUrl(), isTrue);
      expect(service.current.customAtlasUrl, isNull);
      expect(service.current.isUsingDefaultAtlasUrl, isTrue);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), isNull);
      expect(
        pushedConfigs.last['atlasRoutesUrl'],
        EdgeSelectConstants.atlasRoutesUrl,
      );

      // 持久化中为空串或损坏地址时回退默认地址
      SharedPreferences.setMockInitialValues({
        EdgeSelectConstants.enabledKey: true,
        EdgeSelectConstants.atlasUrlKey: 'http://corrupted.example.com',
      });
      final corruptedPrefs = await SharedPreferences.getInstance();
      final core3 = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        supportsEdgeSelect: true,
        setEdgeSelectHandler: (_) => 0,
        edgeSelectStatusJsonHandler: () => null,
        edgeSelectReselectHandler: (_) => 0,
      );
      final fallbackService = EdgeSelectService.forTesting(coreService: core3);
      addTearDown(fallbackService.disposeForTesting);
      await fallbackService.initialize(corruptedPrefs);
      expect(fallbackService.current.isUsingDefaultAtlasUrl, isTrue);
      expect(
        fallbackService.current.effectiveAtlasUrl,
        EdgeSelectConstants.atlasRoutesUrl,
      );
    });

    test('轮询间隔在测速中与触发操作后缩短，稳定后回到常规间隔且后台停表', () async {
      SharedPreferences.setMockInitialValues({
        EdgeSelectConstants.enabledKey: true,
      });
      final prefs = await SharedPreferences.getInstance();
      const steadyInterval = Duration(milliseconds: 240);
      const fastInterval = Duration(milliseconds: 30);
      var phase = 'ready';
      var pollCount = 0;

      final core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        supportsEdgeSelect: true,
        setEdgeSelectHandler: (_) => 0,
        edgeSelectStatusJsonHandler: () {
          pollCount++;
          return jsonEncode({
            'enabled': true,
            'phase': phase,
            'tested': pollCount,
            'passed': phase == 'ready' ? 2 : 0,
          });
        },
        edgeSelectReselectHandler: (_) => 0,
      );
      final service = EdgeSelectService.forTesting(
        coreService: core,
        pollInterval: steadyInterval,
        fastPollInterval: fastInterval,
      );
      addTearDown(service.disposeForTesting);

      await service.initialize(prefs);
      await core.start(const NetCoreConfig());
      // 已处于稳定态 ready 时使用常规轮询间隔
      expect(service.currentPollInterval, steadyInterval);

      // 进入 racing 后自动切到短间隔并快速刷新
      phase = 'racing';
      await service.refreshStatus();
      expect(service.currentPollInterval, fastInterval);
      final countAtRaceStart = pollCount;
      await Future<void>.delayed(const Duration(milliseconds: 110));
      expect(pollCount, greaterThanOrEqualTo(countAtRaceStart + 2));

      // 稳定到 ready 后自动恢复常规间隔
      phase = 'ready';
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(service.currentPollInterval, steadyInterval);

      // 触发重新优选后进入短间隔，稳定到 failed 后恢复常规间隔
      expect(await service.reselect(), EdgeSelectReselectResult.started);
      expect(service.currentPollInterval, fastInterval);
      phase = 'failed';
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(service.currentPollInterval, steadyInterval);

      // 修改来源或地址后进入短间隔，稳定到 idle 后恢复常规间隔
      await service.setAtlasRoutesUrl('https://custom.example.com/v1/routes');
      expect(service.currentPollInterval, fastInterval);
      phase = 'idle';
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(service.currentPollInterval, steadyInterval);

      await service.setCommunityEnabled(false);
      expect(service.currentPollInterval, fastInterval);
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(service.currentPollInterval, steadyInterval);

      // 测速中退后台立即停表，回前台恢复短间隔
      phase = 'racing';
      await service.refreshStatus();
      expect(service.currentPollInterval, fastInterval);
      service.setForeground(false);
      expect(service.isPolling, isFalse);
      expect(service.currentPollInterval, isNull);
      final countAtBg = pollCount;
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(pollCount, countAtBg);

      service.setForeground(true);
      expect(service.isPolling, isTrue);
      expect(service.currentPollInterval, fastInterval);
    });
  });

  group('核心不支持（符号缺失）时的降级', () {
    test('supportsEdgeSelect 为 false 时所有操作安全降级且不开启轮询', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var setCalled = false;
      var statusCalled = false;
      var reselectCalled = false;

      final core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        supportsEdgeSelect: false,
        setEdgeSelectHandler: (_) {
          setCalled = true;
          return 0;
        },
        edgeSelectStatusJsonHandler: () {
          statusCalled = true;
          return '{}';
        },
        edgeSelectReselectHandler: (_) {
          reselectCalled = true;
          return 0;
        },
      );
      final service = EdgeSelectService.forTesting(coreService: core);
      addTearDown(service.disposeForTesting);

      await service.initialize(prefs);
      await core.start(const NetCoreConfig());

      expect(service.isSupported, isFalse);
      expect(await service.setEnabled(true), isFalse);
      expect(service.current.enabled, isFalse);
      expect(service.isPolling, isFalse);
      expect(await service.refreshStatus(), isNull);
      expect(await service.reselect(), EdgeSelectReselectResult.unsupported);
      expect(setCalled, isFalse);
      expect(statusCalled, isFalse);
      expect(reselectCalled, isFalse);
    });

    test('真实 NetCoreBindings 在缺少节点优选符号时不崩溃且返回不支持', () {
      final bindings = NetCoreBindings.instance;
      if (!bindings.supportsEdgeSelect) {
        expect(
          bindings.setEdgeSelect('{}'),
          NetCoreBindings.edgeSelectUnsupported,
        );
        expect(bindings.edgeSelectStatusJson(), isNull);
        expect(
          bindings.edgeSelectReselect('manual'),
          NetCoreBindings.edgeSelectUnsupported,
        );
      }
    });
  });
}
