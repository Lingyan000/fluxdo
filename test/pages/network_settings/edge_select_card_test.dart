import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/network_settings_page/network_settings_page.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/edge_select_card.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/network/core/net_core_service.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:fluxdo/services/network/edge_select/edge_select_models.dart';
import 'package:fluxdo/services/network/edge_select/edge_select_service.dart';
import 'package:fluxdo/settings/definitions/network_defs.dart';
import 'package:fluxdo/settings/search/settings_search_index.dart';
import 'package:fluxdo/utils/time_utils.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeControlExecutor implements NetCoreControlExecutor {
  @override
  Future<int> readHostGeneration() async => 1;

  @override
  Future<NetCoreStartResult> start(
    String configJson, {
    required bool forceRestart,
  }) async {
    return (
      port: 18123,
      statusJson: jsonEncode({'running': true, 'port': 18123}),
    );
  }

  @override
  Future<NetCoreShutdownResult> shutdown({int? expectedHostGeneration}) async =>
      NetCoreShutdownResult.stopped;

  @override
  Future<String?> statusJson() async =>
      jsonEncode({'running': true, 'port': 18123});

  @override
  Future<String?> generateCa() async => null;

  @override
  Future<String?> dnsCacheJson() async => null;

  @override
  Future<void> dispose() async {}
}

Widget _wrapApp(SharedPreferences prefs, Widget child) {
  return ProviderScope(
    overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    child: TranslationProvider(
      child: MaterialApp(
        navigatorKey: navigatorKey,
        locale: const Locale('zh'),
        supportedLocales: AppLocaleUtils.supportedLocales,
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: child,
      ),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('节点优选设置定义出现在网络设置与全局搜索索引中', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    await tester.pumpWidget(
      _wrapApp(prefs, const NetworkSettingsPage(highlightId: 'edgeSelect')),
    );
    await tester.pumpAndSettle();

    expect(find.byType(EdgeSelectCard), findsOneWidget);

    final context = tester.element(find.byType(NetworkSettingsPage));
    final networkItems = buildNetworkSearchGroups(
      context,
    ).expand((g) => g.items).toList();
    final networkEntry = networkItems.singleWhere((i) => i.id == 'edgeSelect');
    expect(networkEntry.matchesQuery('Cloudflare'), isTrue);
    expect(networkEntry.matchesQuery('节点优选'), isTrue);
    expect(networkEntry.matchesQuery('DNS'), isTrue);
    expect(networkEntry.matchesQuery('代理'), isTrue);

    final globalIndex = buildSearchIndex(context);
    expect(
      globalIndex.any((entry) => entry.model.id == 'edgeSelect'),
      isTrue,
    );
  });

  testWidgets('核心不支持时整组显示不可用并说明原因，且隐藏子开关', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      supportsEdgeSelect: false,
    );
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        Scaffold(
          body: SingleChildScrollView(
            child: EdgeSelectCard(
              service: service,
              proxyActiveOverride: false,
              serverIpActiveOverride: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final context = tester.element(find.byType(EdgeSelectCard));
    expect(find.text(context.l10n.edgeSelect_title), findsOneWidget);
    expect(
      find.text(context.l10n.edgeSelect_unsupportedReason),
      findsOneWidget,
    );
    expect(find.text(context.l10n.edgeSelect_atlasTitle), findsNothing);
    expect(find.text(context.l10n.edgeSelect_communityTitle), findsNothing);
    expect(find.text(context.l10n.edgeSelect_reselect), findsNothing);

    final tile = tester.widget<M3eSwitchListTile>(
      find.byType(M3eSwitchListTile),
    );
    expect(tile.onChanged, isNull);
    expect(tile.value, isFalse);
  });

  testWidgets('开启总开关后展示两个子开关、状态信息与重新优选按钮，冷却中给出提示', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final raceIso = '2026-12-18T09:00:00Z';
    var reselectCode = 1;

    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      supportsEdgeSelect: true,
      setEdgeSelectHandler: (_) => 0,
      edgeSelectStatusJsonHandler: () => jsonEncode({
        'enabled': true,
        'phase': 'ready',
        'winner': {
          'ip': '104.16.1.2',
          'family': 'v4',
          'rttMs': 64,
          'selectedAt': raceIso,
        },
        'tested': 20,
        'passed': 5,
        'lastError': null,
        'lastRaceAt': raceIso,
      }),
      edgeSelectReselectHandler: (_) => reselectCode,
    );
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        Scaffold(
          body: SingleChildScrollView(
            child: EdgeSelectCard(
              service: service,
              proxyActiveOverride: false,
              serverIpActiveOverride: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final context = tester.element(find.byType(EdgeSelectCard));
    // 默认关闭：不显示两个子开关与状态行
    expect(find.text(context.l10n.edgeSelect_atlasTitle), findsNothing);
    expect(find.text(context.l10n.edgeSelect_communityTitle), findsNothing);

    // 打开总开关：先弹确认说明，确认后才开启
    await tester.tap(find.text(context.l10n.edgeSelect_title));
    await tester.pumpAndSettle();
    expect(find.text(context.l10n.edgeSelect_enableConfirmTitle), findsOneWidget);
    await tester.tap(find.text(context.l10n.edgeSelect_enableConfirmAction));
    await tester.pumpAndSettle();

    expect(service.current.enabled, isTrue);
    expect(find.text(context.l10n.edgeSelect_atlasTitle), findsOneWidget);
    expect(find.text(context.l10n.edgeSelect_atlasUrlTitle), findsOneWidget);
    expect(
      find.text(
        context.l10n.edgeSelect_atlasUrlDefaultValue(
          EdgeSelectConstants.atlasRoutesUrl,
        ),
      ),
      findsOneWidget,
    );
    expect(find.text(context.l10n.edgeSelect_communityTitle), findsOneWidget);
    expect(find.textContaining('104.16.1.2 · 64 ms'), findsOneWidget);
    expect(
      find.textContaining(
        TimeUtils.formatDetailTime(TimeUtils.parseUtcTime(raceIso)),
      ),
      findsOneWidget,
    );
    expect(find.text(context.l10n.edgeSelect_reselect), findsOneWidget);

    // 切换子开关
    await tester.tap(find.text(context.l10n.edgeSelect_atlasTitle));
    await tester.pumpAndSettle();
    expect(service.current.atlasEnabled, isFalse);
    expect(prefs.getBool(EdgeSelectConstants.atlasKey), isFalse);
    expect(find.text(context.l10n.edgeSelect_atlasUrlTitle), findsNothing);

    // 点击「重新优选」触发冷却提示
    reselectCode = 1;
    await tester.tap(find.text(context.l10n.edgeSelect_reselect));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(
      find.text(context.l10n.edgeSelect_reselectCooldown),
      findsOneWidget,
    );
    // 等待 Toast 自动消失，避免测试结束残留 Timer
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  testWidgets('开启前弹出服务与流量说明：取消保持关闭，确认才开启，已开启不补弹', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      supportsEdgeSelect: true,
      setEdgeSelectHandler: (_) => 0,
      edgeSelectStatusJsonHandler: () => jsonEncode({
        'enabled': true,
        'phase': 'idle',
      }),
      edgeSelectReselectHandler: (_) => 0,
    );
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        Scaffold(
          body: SingleChildScrollView(
            child: EdgeSelectCard(
              service: service,
              proxyActiveOverride: false,
              serverIpActiveOverride: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final context = tester.element(find.byType(EdgeSelectCard));

    // 点击总开关弹出确认说明，包含各外部服务、公共 DoH 服务商与实测流量
    await tester.tap(find.text(context.l10n.edgeSelect_title));
    await tester.pumpAndSettle();

    expect(find.text(context.l10n.edgeSelect_enableConfirmTitle), findsOneWidget);
    expect(find.textContaining('atlas.1molchuan.top'), findsOneWidget);
    expect(find.textContaining('DNSPod'), findsOneWidget);
    expect(find.textContaining('阿里 DNS'), findsOneWidget);
    expect(find.textContaining('360 DNS'), findsOneWidget);
    expect(find.textContaining('Cloudflare'), findsWidgets);
    expect(find.textContaining('Google'), findsOneWidget);
    expect(find.textContaining('Quad9'), findsOneWidget);
    expect(find.textContaining('OpenDNS'), findsOneWidget);
    expect(find.textContaining('AdGuard DNS'), findsOneWidget);
    expect(find.textContaining('DNS.SB'), findsOneWidget);
    expect(find.textContaining('/cdn-cgi/trace'), findsOneWidget);
    expect(find.textContaining('169 KB'), findsOneWidget);
    expect(find.textContaining('78 KB'), findsOneWidget);

    // 点击取消 -> 保持关闭
    await tester.tap(find.text(context.l10n.common_cancel));
    await tester.pumpAndSettle();
    expect(service.current.enabled, isFalse);
    expect(prefs.getBool(EdgeSelectConstants.enabledKey), isNot(true));

    // 再次点击并确认 -> 真正开启
    await tester.tap(find.text(context.l10n.edgeSelect_title));
    await tester.pumpAndSettle();
    await tester.tap(find.text(context.l10n.edgeSelect_enableConfirmAction));
    await tester.pumpAndSettle();
    expect(service.current.enabled, isTrue);
    expect(prefs.getBool(EdgeSelectConstants.enabledKey), isTrue);

    // 已开启用户重新进入页面不补弹确认框
    final restoredService = EdgeSelectService.forTesting(coreService: core);
    addTearDown(restoredService.disposeForTesting);
    await restoredService.initialize(prefs);
    await tester.pumpWidget(
      _wrapApp(
        prefs,
        Scaffold(
          body: SingleChildScrollView(
            child: EdgeSelectCard(
              service: restoredService,
              proxyActiveOverride: false,
              serverIpActiveOverride: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(restoredService.current.enabled, isTrue);
    expect(find.text(context.l10n.edgeSelect_enableConfirmTitle), findsNothing);
    expect(find.text(context.l10n.edgeSelect_atlasTitle), findsOneWidget);
  });

  testWidgets('Atlas 地址支持默认展示、自定义编辑、非法输入就地提示与恢复默认', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      EdgeSelectConstants.enabledKey: true,
    });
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
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        Scaffold(
          body: SingleChildScrollView(
            child: EdgeSelectCard(
              service: service,
              proxyActiveOverride: false,
              serverIpActiveOverride: false,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final context = tester.element(find.byType(EdgeSelectCard));

    // 默认地址标明「默认」
    expect(
      find.text(
        context.l10n.edgeSelect_atlasUrlDefaultValue(
          EdgeSelectConstants.atlasRoutesUrl,
        ),
      ),
      findsOneWidget,
    );

    // 点开编辑，输入非 https 地址 -> 就地提示、不关闭弹窗、不保存
    await tester.tap(find.text(context.l10n.edgeSelect_atlasUrlTitle));
    await tester.pumpAndSettle();

    final pushCountBeforeInvalid = pushedConfigs.length;
    await tester.enterText(
      find.byType(TextField),
      'http://insecure.example.com/v1/routes',
    );
    await tester.tap(find.text(context.l10n.common_save));
    await tester.pumpAndSettle();

    expect(find.text(context.l10n.edgeSelect_atlasUrlInvalid), findsOneWidget);
    expect(service.current.customAtlasUrl, isNull);
    expect(pushedConfigs.length, pushCountBeforeInvalid);

    // 改为合法 https:// 地址 -> 保存并下发给核心
    const customUrl = 'https://custom-atlas.example.com/v1/routes';
    await tester.enterText(find.byType(TextField), customUrl);
    await tester.tap(find.text(context.l10n.common_save));
    await tester.pumpAndSettle();

    expect(service.current.customAtlasUrl, customUrl);
    expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), customUrl);
    expect(pushedConfigs.last['atlasRoutesUrl'], customUrl);
    expect(find.text(customUrl), findsOneWidget);

    // 再次点开并点击「恢复默认」-> 恢复默认地址并下发
    await tester.tap(find.text(context.l10n.edgeSelect_atlasUrlTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text(context.l10n.common_restoreDefault));
    await tester.pumpAndSettle();

    expect(service.current.isUsingDefaultAtlasUrl, isTrue);
    expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), isNull);
    expect(
      pushedConfigs.last['atlasRoutesUrl'],
      EdgeSelectConstants.atlasRoutesUrl,
    );
    expect(
      find.text(
        context.l10n.edgeSelect_atlasUrlDefaultValue(
          EdgeSelectConstants.atlasRoutesUrl,
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('设置固定服务端 IP 时在卡片上展示不生效提示', (tester) async {
    SharedPreferences.setMockInitialValues({
      EdgeSelectConstants.enabledKey: true,
    });
    final prefs = await SharedPreferences.getInstance();
    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      supportsEdgeSelect: true,
      setEdgeSelectHandler: (_) => 0,
      edgeSelectStatusJsonHandler: () => jsonEncode({
        'enabled': true,
        'phase': 'idle',
      }),
      edgeSelectReselectHandler: (_) => 0,
    );
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    final originalSettings = NetworkSettingsService.instance.notifier.value;
    addTearDown(() {
      NetworkSettingsService.instance.notifier.value = originalSettings;
    });

    // 未设置固定服务端 IP 时不展示提示
    NetworkSettingsService.instance.notifier.value = originalSettings.copyWith(
      serverIp: () => null,
    );
    await tester.pumpWidget(
      _wrapApp(
        prefs,
        Scaffold(
          body: SingleChildScrollView(
            child: EdgeSelectCard(service: service, proxyActiveOverride: false),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final context = tester.element(find.byType(EdgeSelectCard));
    expect(find.text(context.l10n.edgeSelect_serverIpBypassHint), findsNothing);
    expect(find.text(context.l10n.edgeSelect_proxyBypassHint), findsNothing);

    // 设置固定服务端 IP 后，卡片响应通知并展示不生效提示
    NetworkSettingsService.instance.notifier.value = originalSettings.copyWith(
      serverIp: () => '104.18.1.1',
    );
    await tester.pumpAndSettle();

    expect(
      find.text(context.l10n.edgeSelect_serverIpBypassHint),
      findsOneWidget,
    );
    expect(find.text(context.l10n.edgeSelect_proxyBypassHint), findsNothing);
  });
}
