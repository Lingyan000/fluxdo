import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/log/log_policy.dart';
import 'package:fluxdo/services/log/log_writer.dart';
import 'package:fluxdo/services/network/core/net_core_bindings.dart';
import 'package:fluxdo/services/network/core/net_core_diagnostics.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';
import 'package:fluxdo/services/network/edge_select/edge_select_models.dart';
import 'package:fluxdo/services/network/edge_select/edge_select_service.dart';
import 'package:fluxdo/utils/time_utils.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/edge_select_preferences.dart';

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
    return NetCoreStartResult(
      port: 18080 + startCount,
      status: NetCoreStatus(running: true, port: 18080 + startCount),
    );
  }

  @override
  Future<NetCoreShutdownResult> shutdown({int? expectedHostGeneration}) async =>
      NetCoreShutdownResult.stopped;

  @override
  Future<NetCoreStatus> readStatus() async =>
      NetCoreStatus(running: true, port: 18080 + startCount);

  @override
  Future<NetCoreDiagnosticSnapshot> readDiagnostics() async =>
      const NetCoreDiagnosticSnapshot.unavailable();

  @override
  Future<String?> generateCa() async => null;

  @override
  Future<int?> readRouteKey() async => null;

  @override
  Future<EdgeSelectStatus?> readEdgeSelectStatus() async => null;

  @override
  Future<NetCoreDnsCache> readDnsCache({required bool includeRecords}) async =>
      const NetCoreDnsCache.empty();

  @override
  Future<void> dispose() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('EdgeSelectConstants.parseValidAtlasUrl 两端一致表驱动校验', () {
    const cases = <(String input, bool expectedValid, String reason)>[
      // 接受用例（与 Rust deserialize_atlas_url 逐条对齐）
      ('https://atlas.test/v1/routes', true, '标准 https 路径'),
      ('https://atlas.test', true, '无路径 https'),
      ('https://atlas.test:8443/v1/routes?key=abc', true, '带合法端口与查询参数'),
      ('https://ATLAS.test/V1/Routes', true, '主机与路径含大写字母'),
      ('https://192.0.2.1/v1/routes', true, 'IPv4 主机'),
      ('https://[2001:db8::1]:8443/v1/routes', true, 'IPv6 主机与合法端口'),
      ('  https://atlas.test/v1/routes  ', true, '首尾空白去除后合法'),
      // 拒绝用例
      ('http://atlas.test/v1/routes', false, '不是 https'),
      ('ftp://atlas.test/v1/routes', false, 'ftp 协议'),
      ('atlas.test/v1/routes', false, '缺少 scheme'),
      ('https:///v1/routes', false, '缺少主机'),
      ('https://user@atlas.test/v1/routes', false, '带用户名'),
      ('https://user:pass@atlas.test/v1/routes', false, '带用户名与密码'),
      ('https://atlas.test:65536/v1/routes', false, '端口超范围 65536'),
      ('https://atlas.test:0/v1/routes', false, '端口 0'),
      ('https://atlas.test:/v1/routes', false, '端口为空'),
      ('https://atlas.test:abc/v1/routes', false, '端口不是数字'),
      ('https://atlas.test/v1/routes#frag', false, '带 fragment'),
      ('https://atlas.test/v1/ routes', false, '中间含空白'),
      ('https://例子.test/v1/routes', false, '非 ASCII 字符'),
    ];

    test('逐条匹配约定校验用例表', () {
      for (final (input, expectedValid, reason) in cases) {
        final parsed = EdgeSelectConstants.parseValidAtlasUrl(input);
        expect(
          parsed != null,
          expectedValid,
          reason: '$reason: $input (parsed=$parsed)',
        );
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
        setEdgeSelectHandler: (_) => 0,
        edgeSelectStatusHandler: () => null,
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
      var currentStatus = EdgeSelectStatus(
        enabled: true,
        phase: EdgeSelectPhase.ready,
        winner: EdgeSelectWinner(
          ip: '104.16.1.2',
          family: 'v4',
          rttMs: 88,
          selectedAt: TimeUtils.parseUtcTime('2026-12-18T09:00:00Z'),
        ),
        tested: 16,
        passed: 4,
        lastRaceAt: TimeUtils.parseUtcTime('2026-12-18T09:00:00Z'),
        state: {'epoch': 1, 'best': '104.16.1.2'},
      );

      final core = NetCoreService.forTesting(
        controlExecutor: executor,
        setEdgeSelectHandler: (configJson) {
          pushedConfigs.add(
            (jsonDecode(configJson) as Map).cast<String, dynamic>(),
          );
          return 0;
        },
        edgeSelectStatusHandler: () => currentStatus,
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
      currentStatus = const EdgeSelectStatus(
        enabled: true,
        phase: EdgeSelectPhase.ready,
        tested: 20,
        passed: 6,
        state: {'epoch': 2, 'best': '104.17.2.3'},
      );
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
        setEdgeSelectHandler: (configJson) {
          pushedAfterReboot.add(
            (jsonDecode(configJson) as Map).cast<String, dynamic>(),
          );
          return 0;
        },
        edgeSelectStatusHandler: () => currentStatus,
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
        setEdgeSelectHandler: (_) => 0,
        edgeSelectStatusHandler: () {
          pollCount++;
          return EdgeSelectStatus(
            enabled: true,
            phase: EdgeSelectPhase.ready,
            tested: pollCount,
            passed: 1,
          );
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
        setEdgeSelectHandler: (_) => 0,
        edgeSelectStatusHandler: () => const EdgeSelectStatus(
          enabled: true,
          phase: EdgeSelectPhase.racing,
        ),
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
        setEdgeSelectHandler: (configJson) {
          pushedConfigs.add(
            (jsonDecode(configJson) as Map).cast<String, dynamic>(),
          );
          return 0;
        },
        edgeSelectStatusHandler: () =>
            const EdgeSelectStatus(enabled: true, phase: EdgeSelectPhase.ready),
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
        'https://atlas.example.com:65536/v1/routes',
        'https://atlas.example.com:0/v1/routes',
        'https://atlas.example.com:/v1/routes',
        'https://atlas.example.com/v1/routes with space',
        'https://atlas.example.com/v1/routes#section',
      ]) {
        expect(
          await service.setAtlasRoutesUrl(invalid),
          EdgeSelectAtlasUrlResult.invalidUrl,
          reason: invalid,
        );
      }
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), isNull);
      expect(service.current.customAtlasUrl, isNull);
      expect(pushedConfigs.length, pushCountBeforeInvalid);

      // 保存合法的 https:// 自定义地址并下发给核心
      const customUrl = 'https://mirror.example.com/v1/routes';
      expect(
        await service.setAtlasRoutesUrl('  $customUrl  '),
        EdgeSelectAtlasUrlResult.saved,
      );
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
        setEdgeSelectHandler: (configJson) {
          restoredPushes.add(
            (jsonDecode(configJson) as Map).cast<String, dynamic>(),
          );
          return 0;
        },
        edgeSelectStatusHandler: () =>
            const EdgeSelectStatus(enabled: true, phase: EdgeSelectPhase.ready),
        edgeSelectReselectHandler: (_) => 0,
      );
      final restored = EdgeSelectService.forTesting(coreService: core2);
      addTearDown(restored.disposeForTesting);
      await restored.initialize(prefs);
      await core2.start(const NetCoreConfig());
      expect(restored.current.customAtlasUrl, customUrl);
      expect(restoredPushes.last['atlasRoutesUrl'], customUrl);

      // 恢复默认后清除持久化键并回推默认地址
      expect(
        await service.resetAtlasRoutesUrl(),
        EdgeSelectAtlasUrlResult.saved,
      );
      expect(service.current.customAtlasUrl, isNull);
      expect(service.current.isUsingDefaultAtlasUrl, isTrue);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), isNull);
      expect(
        pushedConfigs.last['atlasRoutesUrl'],
        EdgeSelectConstants.atlasRoutesUrl,
      );

      // 自定义地址损坏时暂停 Atlas，修正或明确恢复默认后再发送。
      SharedPreferences.setMockInitialValues({
        EdgeSelectConstants.enabledKey: true,
        EdgeSelectConstants.atlasUrlKey: 'http://corrupted.example.com',
      });
      final corruptedPrefs = await SharedPreferences.getInstance();
      final received = <String?>[];
      final core3 = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        setEdgeSelectHandler: (config) {
          received.add(jsonDecode(config)['atlasRoutesUrl'] as String?);
          return 0;
        },
        edgeSelectStatusHandler: () => null,
        edgeSelectReselectHandler: (_) => 0,
      );
      final fallbackService = EdgeSelectService.forTesting(coreService: core3);
      addTearDown(fallbackService.disposeForTesting);
      await fallbackService.initialize(corruptedPrefs);
      await core3.start(const NetCoreConfig());
      expect(fallbackService.current.isUsingDefaultAtlasUrl, isFalse);
      expect(fallbackService.current.effectiveAtlasUrl, isNull);
      await fallbackService.setCommunityEnabled(false);
      expect(received, [null, null]);
      await fallbackService.resetAtlasRoutesUrl();
      expect(received.last, EdgeSelectConstants.atlasRoutesUrl);
      expect(corruptedPrefs.getString(EdgeSelectConstants.atlasUrlKey), isNull);
    });

    test('轮询间隔在测速中与触发操作后缩短，稳定后回到常规间隔且后台停表', () async {
      SharedPreferences.setMockInitialValues({
        EdgeSelectConstants.enabledKey: true,
      });
      final prefs = await SharedPreferences.getInstance();
      const steadyInterval = Duration(milliseconds: 240);
      const fastInterval = Duration(milliseconds: 30);
      var phase = EdgeSelectPhase.ready;
      var pollCount = 0;

      final core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        setEdgeSelectHandler: (_) => 0,
        edgeSelectStatusHandler: () {
          pollCount++;
          return EdgeSelectStatus(
            enabled: true,
            phase: phase,
            tested: pollCount,
            passed: phase == EdgeSelectPhase.ready ? 2 : 0,
          );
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
      phase = EdgeSelectPhase.racing;
      await service.refreshStatus();
      expect(service.currentPollInterval, fastInterval);
      final countAtRaceStart = pollCount;
      await Future<void>.delayed(const Duration(milliseconds: 110));
      expect(pollCount, greaterThanOrEqualTo(countAtRaceStart + 2));

      // 稳定到 ready 后自动恢复常规间隔
      phase = EdgeSelectPhase.ready;
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(service.currentPollInterval, steadyInterval);

      // 触发重新优选后进入短间隔，稳定到 failed 后恢复常规间隔
      expect(await service.reselect(), EdgeSelectReselectResult.started);
      expect(service.currentPollInterval, fastInterval);
      phase = EdgeSelectPhase.failed;
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(service.currentPollInterval, steadyInterval);

      // 修改来源或地址后进入短间隔，稳定到 idle 后恢复常规间隔
      await service.setAtlasRoutesUrl('https://custom.example.com/v1/routes');
      expect(service.currentPollInterval, fastInterval);
      phase = EdgeSelectPhase.idle;
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(service.currentPollInterval, steadyInterval);

      await service.setCommunityEnabled(false);
      expect(service.currentPollInterval, fastInterval);
      await Future<void>.delayed(const Duration(milliseconds: 55));
      expect(service.currentPollInterval, steadyInterval);

      // 测速中退后台立即停表，回前台恢复短间隔
      phase = EdgeSelectPhase.racing;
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

    test('核心拒绝配置时不落盘且保留原配置，区分格式非法与核心拒绝', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var rejectAll = false;
      String? rejectedUrl;

      final core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        setEdgeSelectHandler: (configJson) {
          final decoded = (jsonDecode(configJson) as Map)
              .cast<String, dynamic>();
          if (rejectAll) return -1;
          if (rejectedUrl != null && decoded['atlasRoutesUrl'] == rejectedUrl) {
            return -1;
          }
          return 0;
        },
        edgeSelectStatusHandler: () =>
            const EdgeSelectStatus(enabled: true, phase: EdgeSelectPhase.ready),
        edgeSelectReselectHandler: (_) => 0,
      );
      final service = EdgeSelectService.forTesting(coreService: core);
      addTearDown(service.disposeForTesting);

      await service.initialize(prefs);
      await core.start(const NetCoreConfig());
      expect(await service.setEnabled(true), isTrue);

      // 先成功切到合法自定义地址 A
      const urlA = 'https://accepted.atlas.test/v1/routes';
      expect(
        await service.setAtlasRoutesUrl(urlA),
        EdgeSelectAtlasUrlResult.saved,
      );
      expect(service.current.customAtlasUrl, urlA);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), urlA);

      // 格式不合法返回 invalidUrl，不改变原值
      expect(
        await service.setAtlasRoutesUrl('https://bad.test:65536/v1/routes'),
        EdgeSelectAtlasUrlResult.invalidUrl,
      );
      expect(service.current.customAtlasUrl, urlA);

      // 核心拒绝合法格式地址 B -> 返回 coreRejected，不落盘，保留旧地址 A
      const urlB = 'https://rejected.atlas.test/v1/routes';
      rejectedUrl = urlB;
      expect(
        await service.setAtlasRoutesUrl(urlB),
        EdgeSelectAtlasUrlResult.coreRejected,
      );
      expect(service.current.customAtlasUrl, urlA);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), urlA);

      // 核心拒绝恢复默认、关闭 Atlas、关闭社区域名、关闭总开关 -> 均不落盘、保持原状态
      rejectAll = true;
      expect(
        await service.resetAtlasRoutesUrl(),
        EdgeSelectAtlasUrlResult.coreRejected,
      );
      expect(service.current.customAtlasUrl, urlA);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), urlA);

      expect(await service.setAtlasEnabled(false), isFalse);
      expect(service.current.atlasEnabled, isTrue);
      expect(prefs.getBool(EdgeSelectConstants.atlasKey), isNot(false));

      expect(await service.setCommunityEnabled(false), isFalse);
      expect(service.current.communityEnabled, isTrue);
      expect(prefs.getBool(EdgeSelectConstants.communityKey), isNot(false));

      expect(await service.setEnabled(false), isFalse);
      expect(service.current.enabled, isTrue);
      expect(prefs.getBool(EdgeSelectConstants.enabledKey), isTrue);
      expect(service.configSyncFailed, isTrue);

      // 核心恢复接受后正常生效并清除失败状态
      rejectAll = false;
      rejectedUrl = null;
      expect(
        await service.setAtlasRoutesUrl(urlB),
        EdgeSelectAtlasUrlResult.saved,
      );
      expect(service.current.customAtlasUrl, urlB);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), urlB);
      expect(service.configSyncFailed, isFalse);
    });

    test('未开启或核心未运行时先保存，之后开启或核心启动下发失败时标记同步失败', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var rejectEnabledPush = true;

      final core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        setEdgeSelectHandler: (configJson) {
          final decoded = (jsonDecode(configJson) as Map)
              .cast<String, dynamic>();
          if (rejectEnabledPush && decoded['enabled'] == true) {
            return -1;
          }
          return 0;
        },
        edgeSelectStatusHandler: () =>
            const EdgeSelectStatus(enabled: true, phase: EdgeSelectPhase.ready),
        edgeSelectReselectHandler: (_) => 0,
      );
      final service = EdgeSelectService.forTesting(coreService: core);
      addTearDown(service.disposeForTesting);

      await service.initialize(prefs);
      await core.start(const NetCoreConfig());

      // 未开启时保存自定义地址：先按 Dart 校验落盘，暂不报失败
      const customUrl = 'https://deferred.atlas.test/v1/routes';
      expect(
        await service.setAtlasRoutesUrl(customUrl),
        EdgeSelectAtlasUrlResult.saved,
      );
      expect(service.current.customAtlasUrl, customUrl);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), customUrl);
      expect(service.configSyncFailed, isFalse);

      // 之后尝试开启，核心拒绝 -> 不开启、不落盘 enabled=true，并标记 configSyncFailed
      expect(await service.setEnabled(true), isFalse);
      expect(service.current.enabled, isFalse);
      expect(prefs.getBool(EdgeSelectConstants.enabledKey), isNot(true));
      expect(service.configSyncFailed, isTrue);

      // 核心接受后再次开启成功，失败标记清除
      rejectEnabledPush = false;
      expect(await service.setEnabled(true), isTrue);
      expect(service.current.enabled, isTrue);
      expect(service.configSyncFailed, isFalse);

      // 模拟核心未运行时已保存 enabled=true，核心启动后拒绝 -> 标记 configSyncFailed 且不轮询
      final core2 = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        setEdgeSelectHandler: (_) => -1,
        edgeSelectStatusHandler: () => null,
        edgeSelectReselectHandler: (_) => 0,
      );
      final startupService = EdgeSelectService.forTesting(coreService: core2);
      addTearDown(startupService.disposeForTesting);
      await startupService.initialize(prefs);
      expect(startupService.configSyncFailed, isFalse);

      await core2.start(const NetCoreConfig());
      expect(startupService.configSyncFailed, isTrue);
      expect(startupService.isPolling, isFalse);
      startupService.setForeground(false);
      startupService.setForeground(true);
      expect(startupService.isPolling, isFalse);
    });

    test('设置自定义 Atlas 地址与恢复默认均不会将域名或路径写入日志', () async {
      final tempDir = await Directory.systemTemp.createTemp(
        'edge_select_log_test_',
      );
      addTearDown(() async {
        await LogWriter.resetForTesting();
        if (tempDir.existsSync()) {
          await tempDir.delete(recursive: true);
        }
      });
      await LogWriter.initForTesting(tempDir);

      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      final core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        setEdgeSelectHandler: (_) => 0,
        edgeSelectStatusHandler: () =>
            const EdgeSelectStatus(enabled: true, phase: EdgeSelectPhase.ready),
        edgeSelectReselectHandler: (_) => 0,
      );
      final service = EdgeSelectService.forTesting(coreService: core);
      addTearDown(service.disposeForTesting);

      await service.initialize(prefs);
      await core.start(const NetCoreConfig());
      await service.setEnabled(true);

      const secretDomain = 'private-atlas.example.test';
      const secretPath = 'PRIVATE-PATH-TOKEN-9981';
      const secretQuery = 'api_secret_xyz';
      const secretUrl = 'https://$secretDomain/$secretPath/v1/routes?key=$secretQuery';

      expect(
        await service.setAtlasRoutesUrl(secretUrl),
        EdgeSelectAtlasUrlResult.saved,
      );
      expect(
        await service.resetAtlasRoutesUrl(),
        EdgeSelectAtlasUrlResult.saved,
      );

      await LogWriter.instance.flushNow();
      final rawLog = await LogWriter.readAllContent();
      final exportedLog = LogPolicy.export(rawLog);

      for (final content in [rawLog, exportedLog]) {
        expect(content, isNot(contains(secretDomain)));
        expect(content, isNot(contains(secretPath)));
        expect(content, isNot(contains(secretQuery)));
      }

      final atlasEntries = const LineSplitter()
          .convert(rawLog)
          .where((line) => line.trim().isNotEmpty)
          .map((line) => jsonDecode(line) as Map<String, dynamic>)
          .where((row) => row['setting'] == EdgeSelectConstants.atlasUrlKey)
          .toList();

      expect(atlasEntries, hasLength(2));
      expect(atlasEntries[0]['previousValue'], 'default');
      expect(atlasEntries[0]['value'], 'custom');
      expect(atlasEntries[1]['previousValue'], 'custom');
      expect(atlasEntries[1]['value'], 'default');
    });
  });

  group('配置更新与核心同步串行化', () {
    Future<
      (
        EdgeSelectService,
        NetCoreService,
        List<Map<String, dynamic>>,
        SharedPreferences,
      )
    >
    setUpService({
      Duration delay = const Duration(milliseconds: 400),
      Map<String, Object> initial = const {
        EdgeSelectConstants.enabledKey: true,
      },
      int Function(Map<String, dynamic> decoded)? onPush,
      bool Function(String key)? onWrite,
      EdgeSelectStatus? Function()? readStatus,
    }) async {
      SharedPreferences.setMockInitialValues(initial);
      final prefs = await SharedPreferences.getInstance();
      final pushed = <Map<String, dynamic>>[];
      final core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        setEdgeSelectHandler: (configJson) {
          final decoded = (jsonDecode(configJson) as Map)
              .cast<String, dynamic>();
          final code = onPush?.call(decoded) ?? 0;
          if (code == 0) {
            pushed.add(decoded);
          }
          return code;
        },
        edgeSelectStatusHandler: readStatus ?? () => null,
        edgeSelectReselectHandler: (_) => 0,
      );
      final service = EdgeSelectService.forTesting(coreService: core);
      addTearDown(service.disposeForTesting);
      await service.initialize(
        EdgeSelectTestPreferences(prefs, delay: delay, onWrite: onWrite),
      );
      await core.start(const NetCoreConfig());
      return (service, core, pushed, prefs);
    }

    const custom = 'https://self.atlas.test/v1/routes';
    for (final badKey in [
      EdgeSelectConstants.atlasUrlKey,
      EdgeSelectConstants.communityKey,
      EdgeSelectConstants.enabledKey,
    ]) {
      test('首次确认写入 $badKey 失败时撤销整批设置，重启后也不访问默认服务', () async {
        var fail = true;
        final (service, core, pushed, prefs) = await setUpService(
          initial: {},
          delay: Duration.zero,
          onWrite: (key) {
            if (key != badKey || !fail) return true;
            fail = false;
            if (key == EdgeSelectConstants.communityKey) {
              throw StateError('磁盘异常');
            }
            return false;
          },
        );
        Future<EdgeSelectAtlasUrlResult> enable() => service.enableWithSources(
          atlasEnabled: true,
          communityEnabled: false,
          rawAtlasUrl: custom,
          updateAtlasUrl: true,
        );

        expect(await enable(), EdgeSelectAtlasUrlResult.saveFailed);
        expect(service.configSaveFailed, isTrue);
        expect(service.configSyncFailed, isFalse);
        expect(service.current, const EdgeSelectSettings());
        expect(service.isPolling, isFalse);
        expect(prefs.getKeys(), isEmpty);
        expect(pushed.last['enabled'], isFalse);
        await core.start(const NetCoreConfig(), forceRestart: true);
        await pumpEventQueue();
        expect(pushed.last['enabled'], isFalse);
        expect(
          pushed.map((v) => v['atlasRoutesUrl']),
          isNot(contains(EdgeSelectConstants.atlasRoutesUrl)),
        );

        expect(await enable(), EdgeSelectAtlasUrlResult.saved);
        expect(service.configSaveFailed, isFalse);
        expect(pushed.last['atlasRoutesUrl'], custom);
        expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), custom);
        expect(prefs.getBool(EdgeSelectConstants.enabledKey), isTrue);
      });
    }

    test('替换默认地址失败时停用 Atlas，修改其他来源或重启都不重新访问默认地址', () async {
      var fail = true;
      final (service, core, pushed, prefs) = await setUpService(
        delay: Duration.zero,
        onWrite: (key) {
          if (key != EdgeSelectConstants.atlasUrlKey || !fail) return true;
          fail = false;
          throw StateError('写入异常');
        },
      );
      pushed.clear();
      expect(
        await service.setAtlasRoutesUrl(custom),
        EdgeSelectAtlasUrlResult.saveFailed,
      );
      expect(service.current.enabled, isTrue);
      expect(service.current.atlasEnabled, isFalse);
      expect(prefs.getBool(EdgeSelectConstants.atlasKey), isFalse);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), isNull);
      expect(pushed.last['atlasRoutesUrl'], isNull);
      expect(pushed.last['communityDomains'], isTrue);
      await service.setCommunityEnabled(false);
      await core.start(const NetCoreConfig(), forceRestart: true);
      await pumpEventQueue();
      expect(
        pushed.map((v) => v['atlasRoutesUrl']),
        isNot(contains(EdgeSelectConstants.atlasRoutesUrl)),
      );
    });

    test('关闭默认 Atlas 持续写入失败时停用优选，存储恢复后重写未保存的开关', () async {
      var blocked = true;
      var writes = 0;
      final (service, _, pushed, prefs) = await setUpService(
        delay: Duration.zero,
        onWrite: (key) {
          if (key != EdgeSelectConstants.atlasKey) return true;
          writes++;
          return !blocked;
        },
      );
      pushed.clear();
      expect(await service.setAtlasEnabled(false), isFalse);
      expect(service.configSaveFailed, isTrue);
      expect(service.current.atlasEnabled, isFalse);
      expect(service.current.enabled, isFalse);
      expect(prefs.getBool(EdgeSelectConstants.enabledKey), isFalse);
      expect(pushed.last['enabled'], isFalse);
      expect(service.isPolling, isFalse);
      final attempts = writes;
      blocked = false;
      expect(await service.setEnabled(true), isTrue);
      expect(writes, greaterThan(attempts));
      expect(service.configSaveFailed, isFalse);
      expect(prefs.getBool(EdgeSelectConstants.atlasKey), isFalse);
      expect(pushed.every((v) => v['atlasRoutesUrl'] == null), isTrue);
    });

    test('关闭总开关写入失败时不重新启用默认来源，重试写入关闭状态', () async {
      var attempts = 0;
      final (service, core, pushed, prefs) = await setUpService(
        delay: Duration.zero,
        onWrite: (key) =>
            key != EdgeSelectConstants.enabledKey || ++attempts > 1,
      );
      pushed.clear();
      expect(await service.setEnabled(false), isFalse);
      expect(service.configSaveFailed, isTrue);
      expect(service.current.enabled, isFalse);
      expect(service.isPolling, isFalse);
      expect(attempts, 2);
      expect(prefs.getBool(EdgeSelectConstants.enabledKey), isFalse);
      await core.start(const NetCoreConfig(), forceRestart: true);
      await pumpEventQueue();
      expect(pushed.every((v) => v['enabled'] == false), isTrue);
    });

    test('删除自定义地址失败时，核心、界面和缓存均恢复用户原来的地址', () async {
      var first = true;
      final (service, _, pushed, prefs) = await setUpService(
        initial: {
          EdgeSelectConstants.enabledKey: true,
          EdgeSelectConstants.atlasUrlKey: custom,
        },
        delay: Duration.zero,
        onWrite: (key) {
          if (!first) return true;
          first = false;
          return false;
        },
      );
      expect(
        await service.resetAtlasRoutesUrl(),
        EdgeSelectAtlasUrlResult.saveFailed,
      );
      expect(service.current.customAtlasUrl, custom);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), custom);
      expect(pushed.last['atlasRoutesUrl'], custom);
      expect(
        await service.resetAtlasRoutesUrl(),
        EdgeSelectAtlasUrlResult.saved,
      );
      expect(pushed.last['atlasRoutesUrl'], EdgeSelectConstants.atlasRoutesUrl);
    });

    test('核心拒绝恢复旧配置时明确标记同步失败，重试成功后恢复轮询', () async {
      var rejectRestore = false;
      final (service, _, _, _) = await setUpService(
        delay: Duration.zero,
        onWrite: (key) {
          if (rejectRestore) return true;
          rejectRestore = true;
          return false;
        },
        onPush: (config) => rejectRestore ? -1 : 0,
      );
      expect(await service.setCommunityEnabled(false), isFalse);
      expect(service.configSyncFailed, isTrue);
      expect(service.isPolling, isFalse);
      rejectRestore = false;
      expect(await service.setCommunityEnabled(true), isTrue);
      expect(service.configSyncFailed, isFalse);
      expect(service.isPolling, isTrue);
    });

    test('运行状态写入失败不影响配置，下次读取相同状态会重试', () async {
      var writes = 0;
      EdgeSelectStatus? status;
      final (service, _, _, _) = await setUpService(
        delay: Duration.zero,
        readStatus: () => status,
        onWrite: (key) {
          if (key == EdgeSelectConstants.stateKey && ++writes == 1) {
            throw StateError('缓存写入失败');
          }
          return true;
        },
      );
      status = const EdgeSelectStatus(
        enabled: true,
        phase: EdgeSelectPhase.ready,
        state: {'v': 1},
      );
      expect(await service.setCommunityEnabled(false), isTrue);
      expect(service.configSaveFailed, isFalse);
      expect(writes, 1);
      await service.refreshStatus();
      await service.refreshStatus();
      expect(writes, 2);
    });

    test('慢写入下间隔 120ms 依次关闭 Atlas 和社区域名不会互相覆盖', () async {
      final (service, _, pushed, prefs) = await setUpService();
      expect(pushed, hasLength(1));
      expect(pushed.last['atlasRoutesUrl'], isNotNull);
      expect(pushed.last['communityDomains'], isTrue);

      final first = service.setAtlasEnabled(false);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      final second = service.setCommunityEnabled(false);
      expect(await Future.wait([first, second]), [true, true]);

      // 下发序列依次为：初始(开/开) -> 关/开 -> 关/关
      expect(
        pushed
            .map((c) => (c['atlasRoutesUrl'] != null, c['communityDomains']))
            .toList(),
        [(true, true), (false, true), (false, false)],
      );
      expect(service.current.atlasEnabled, isFalse);
      expect(service.current.communityEnabled, isFalse);
      expect(prefs.getBool(EdgeSelectConstants.atlasKey), isFalse);
      expect(prefs.getBool(EdgeSelectConstants.communityKey), isFalse);
    });

    test('保存自定义 Atlas 地址期间重启，新核心收到新地址和原有缓存', () async {
      var configured = false;
      final (service, core, pushed, prefs) = await setUpService(
        initial: {
          EdgeSelectConstants.enabledKey: true,
          EdgeSelectConstants.stateKey: '{"id":1}',
        },
        onPush: (_) {
          configured = true;
          return 0;
        },
        readStatus: () => configured
            ? const EdgeSelectStatus(
                enabled: true,
                phase: EdgeSelectPhase.ready,
                state: {'id': 1},
              )
            : const EdgeSelectStatus(
                enabled: false,
                phase: EdgeSelectPhase.idle,
                state: {},
              ),
      );
      const custom = 'https://atlas.test/custom/routes';

      final save = service.setAtlasRoutesUrl(custom);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      configured = false;
      await core.start(const NetCoreConfig(), forceRestart: true);
      expect(await save, EdgeSelectAtlasUrlResult.saved);
      await pumpEventQueue();

      expect(service.current.customAtlasUrl, custom);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), custom);
      expect(pushed.last['atlasRoutesUrl'], custom);
      expect(pushed.last['state'], {'id': 1});
      expect(
        pushed.map((c) => c['atlasRoutesUrl']).toList(),
        [EdgeSelectConstants.atlasRoutesUrl, custom, custom],
      );
    });

    test('队列中前一个操作被核心拒绝或落盘抛异常后，后续操作仍按正确状态执行', () async {
      var rejectAtlasDisable = false;
      var throwOnAtlasWrite = false;
      final (service, _, pushed, prefs) = await setUpService(
        delay: const Duration(milliseconds: 150),
        onPush: (decoded) {
          if (rejectAtlasDisable && decoded['atlasRoutesUrl'] == null) {
            return -1;
          }
          return 0;
        },
        onWrite: (key) {
          if (throwOnAtlasWrite && key == EdgeSelectConstants.atlasKey) {
            throwOnAtlasWrite = false;
            throw StateError('模拟写入失败');
          }
          return true;
        },
      );

      // 场景 A：排队中的操作被核心拒绝，后续操作仍基于前一次已生效的最新状态执行
      const customUrl = 'https://queued.atlas.test/v1/routes';
      rejectAtlasDisable = true;
      final updateUrl = service.setAtlasRoutesUrl(customUrl);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final rejectedAtlas = service.setAtlasEnabled(false);
      final disableCommunity = service.setCommunityEnabled(false);

      expect(await updateUrl, EdgeSelectAtlasUrlResult.saved);
      expect(await rejectedAtlas, isFalse);
      expect(await disableCommunity, isTrue);

      expect(service.current.customAtlasUrl, customUrl);
      expect(service.current.atlasEnabled, isTrue);
      expect(service.current.communityEnabled, isFalse);
      expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), customUrl);
      expect(prefs.getBool(EdgeSelectConstants.atlasKey), isNot(false));
      expect(prefs.getBool(EdgeSelectConstants.communityKey), isFalse);
      expect(pushed.last['atlasRoutesUrl'], customUrl);
      expect(pushed.last['communityDomains'], isFalse);

      // 场景 B：写入异常转为保存失败，回滚完成后才执行后续操作。
      rejectAtlasDisable = false;
      throwOnAtlasWrite = true;
      final throwingAtlas = service.setAtlasEnabled(false);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final reenableCommunity = service.setCommunityEnabled(true);

      expect(await throwingAtlas, isFalse);
      expect(await reenableCommunity, isTrue);
      expect(service.configSaveFailed, isFalse);

      expect(service.current.atlasEnabled, isTrue);
      expect(service.current.communityEnabled, isTrue);
      expect(prefs.getBool(EdgeSelectConstants.atlasKey), isNot(false));
      expect(prefs.getBool(EdgeSelectConstants.communityKey), isTrue);
      expect(pushed.last['atlasRoutesUrl'], customUrl);
      expect(pushed.last['communityDomains'], isTrue);
    });
  });

  group('异步状态查询的时序', () {
    const ready = EdgeSelectStatus(
      enabled: true,
      phase: EdgeSelectPhase.ready,
      state: {'id': 1},
    );
    const stale = EdgeSelectStatus(
      enabled: true,
      phase: EdgeSelectPhase.racing,
      state: {'id': 0},
    );
    late SharedPreferences prefs;
    late NetCoreService core;
    late EdgeSelectService service;
    late FutureOr<EdgeSelectStatus?> Function() read;

    Future<void> initialize({
      Duration interval = const Duration(minutes: 1),
    }) async {
      SharedPreferences.setMockInitialValues({
        EdgeSelectConstants.enabledKey: true,
      });
      prefs = await SharedPreferences.getInstance();
      read = () => ready;
      core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        setEdgeSelectHandler: (_) => 0,
        edgeSelectStatusHandler: () => read(),
        edgeSelectReselectHandler: (_) => 0,
      );
      await core.start(const NetCoreConfig());
      service = EdgeSelectService.forTesting(
        coreService: core,
        pollInterval: interval,
      );
      await service.initialize(prefs);
    }

    test('停用后迟到的结果不能覆盖清空后的缓存或重启轮询', () async {
      await initialize();
      addTearDown(service.disposeForTesting);
      final pending = Completer<EdgeSelectStatus?>();
      read = () => pending.future;
      final query = service.refreshStatus();
      read = () => const EdgeSelectStatus(
        enabled: false,
        phase: EdgeSelectPhase.idle,
        state: {},
      );
      expect(await service.setEnabled(false), isTrue);
      pending.complete(stale);
      expect(await query, isNull);
      expect(service.status!.enabled, isFalse);
      expect(service.isPolling, isFalse);
      expect(service.persistedState, isEmpty);
      expect(prefs.getString(EdgeSelectConstants.stateKey), '{}');
    });

    test('手动重新优选和核心重启各自废弃之前的快照', () async {
      await initialize();
      addTearDown(service.disposeForTesting);
      final first = Completer<EdgeSelectStatus?>();
      read = () => first.future;
      final beforeReselect = service.refreshStatus();
      read = () => const EdgeSelectStatus(
        enabled: true,
        phase: EdgeSelectPhase.racing,
        state: {'id': 2},
      );
      expect(await service.reselect(), EdgeSelectReselectResult.started);
      first.complete(ready);
      expect(await beforeReselect, isNull);
      expect(service.status!.phase, EdgeSelectPhase.racing);
      expect(service.persistedState, {'id': 2});

      final second = Completer<EdgeSelectStatus?>();
      read = () => second.future;
      final beforeRestart = service.refreshStatus();
      read = () => ready;
      await core.start(const NetCoreConfig(), forceRestart: true);
      second.complete(stale);
      expect(await beforeRestart, isNull);
      expect(service.status!.phase, EdgeSelectPhase.ready);
      expect(service.persistedState, {'id': 1});
    });

    testWidgets('定时器跳过未完成的查询，回到前台立即获取新状态', (tester) async {
      await initialize(interval: const Duration(seconds: 1));
      try {
        final slow = Completer<EdgeSelectStatus?>();
        var calls = 0;
        read = () {
          calls++;
          return slow.future;
        };
        await tester.pump(const Duration(seconds: 5));
        expect(calls, 1);
        service.setForeground(false);
        read = () => ready;
        service.setForeground(true);
        await tester.pump();
        slow.complete(stale);
        await tester.pump();
        expect(service.status!.phase, EdgeSelectPhase.ready);
        expect(service.persistedState, {'id': 1});
      } finally {
        service.disposeForTesting();
      }
    });

    test('宿主分离或服务销毁后不发布旧结果', () async {
      await initialize();
      final first = Completer<EdgeSelectStatus?>();
      read = () => first.future;
      final beforeDetach = service.refreshStatus();
      await core.detachControlHost();
      first.complete(stale);
      expect(await beforeDetach, isNull);
      expect(service.persistedState, {'id': 1});

      final second = Completer<EdgeSelectStatus?>();
      read = () => second.future;
      final beforeDispose = service.refreshStatus();
      service.disposeForTesting();
      second.complete(stale);
      expect(await beforeDispose, isNull);
      expect(prefs.getString(EdgeSelectConstants.stateKey), '{"id":1}');
    });
  });

  group('网络核心不可用', () {
    test('所有操作安全降级且不开启轮询', () async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      var setCalled = false;
      var statusCalled = false;
      var reselectCalled = false;

      final core = NetCoreService.forTesting(
        controlExecutor: _FakeControlExecutor(),
        isAvailable: false,
        setEdgeSelectHandler: (_) {
          setCalled = true;
          return 0;
        },
        edgeSelectStatusHandler: () {
          statusCalled = true;
          return null;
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

      expect(core.setEdgeSelect('{}'), NetCoreBindings.edgeSelectUnsupported);
      expect(core.reselectEdge('manual'), NetCoreBindings.edgeSelectUnsupported);
      expect(await core.readEdgeSelectStatus(), isNull);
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
  });
}
