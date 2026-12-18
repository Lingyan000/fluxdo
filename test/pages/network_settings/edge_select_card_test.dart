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
            child: EdgeSelectCard(service: service, proxyActiveOverride: false),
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
            child: EdgeSelectCard(service: service, proxyActiveOverride: false),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final context = tester.element(find.byType(EdgeSelectCard));
    // 默认关闭：不显示两个子开关与状态行
    expect(find.text(context.l10n.edgeSelect_atlasTitle), findsNothing);
    expect(find.text(context.l10n.edgeSelect_communityTitle), findsNothing);

    // 打开总开关
    await tester.tap(find.text(context.l10n.edgeSelect_title));
    await tester.pumpAndSettle();

    expect(service.current.enabled, isTrue);
    expect(find.text(context.l10n.edgeSelect_atlasTitle), findsOneWidget);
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
}
