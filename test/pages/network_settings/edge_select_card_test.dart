import 'dart:convert';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/widgets/settings/settings_section_header.dart';
import 'package:fluxdo/pages/network_settings_page/network_settings_page.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/edge_select_card.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/network/core/net_core_diagnostics.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:fluxdo/services/network/edge_select/edge_select_models.dart';
import 'package:fluxdo/services/network/edge_select/edge_select_service.dart';
import 'package:fluxdo/settings/definitions/network_defs.dart';
import 'package:fluxdo/settings/search/settings_search_index.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/utils/time_utils.dart';
import 'package:fluxdo/widgets/settings/settings_detail_guard.dart';
import 'package:fluxdo/widgets/settings/settings_group_page.dart';
import 'package:fluxdo/settings/settings_model.dart';
import 'package:fluxdo/widgets/settings/settings_tiles.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/edge_select_preferences.dart';

class _FakeControlExecutor implements NetCoreControlExecutor {
  @override
  Future<int> readHostGeneration() async => 1;

  @override
  Future<NetCoreStartResult> start(
    String configJson, {
    required bool forceRestart,
  }) async {
    return const NetCoreStartResult(
      port: 18123,
      status: NetCoreStatus(running: true, port: 18123),
    );
  }

  @override
  Future<NetCoreShutdownResult> shutdown({int? expectedHostGeneration}) async =>
      NetCoreShutdownResult.stopped;

  @override
  Future<NetCoreStatus> readStatus() async =>
      const NetCoreStatus(running: true, port: 18123);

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

Widget _wrapApp(SharedPreferences prefs, Widget child) {
  return ProviderScope(
    overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
    child: TranslationProvider(
      child: AppWindow(
        navigatorKey: navigatorKey,
        locale: const Locale('zh'),
        supportedLocales: AppLocaleUtils.supportedLocales,
        home: child,
      ),
    ),
  );
}

Widget _settingsPage(EdgeSelectService service, {bool groupedHelp = false}) =>
    SettingsGroupPage(
      title: '',
      groupsBuilder: (_) => [
        SettingsGroup(
          icon: AppIcons.speed,
          title: '',
          items: [
            CustomModel(
              id: EdgeSelectCard.settingId,
              title: '',
              builder: (_, _) => EdgeSelectCard(
                service: service,
                groupedHelp: groupedHelp,
                proxyActiveOverride: false,
                serverIpActiveOverride: false,
              ),
            ),
          ],
        ),
      ],
    );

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
    final networkItems = buildNetworkSearchGroups(context)
        .expand((g) => g.items)
        .toList();
    final networkEntry = networkItems.singleWhere((i) => i.id == 'edgeSelect');
    expect(networkEntry.matchesQuery('Cloudflare'), isTrue);
    expect(networkEntry.matchesQuery('节点优选'), isTrue);
    expect(networkEntry.matchesQuery('DNS'), isTrue);
    expect(networkEntry.matchesQuery('代理'), isTrue);
    expect(networkEntry.matchesQuery('Atlas'), isTrue);
    expect(
      networkEntry.matchesQuery(context.l10n.edgeSelect_communityTitle),
      isTrue,
    );

    final globalIndex = buildSearchIndex(context);
    expect(globalIndex.any((entry) => entry.model.id == 'edgeSelect'), isTrue);

    final l = context.l10n;
    final help = find.descendant(
      of: find.widgetWithText(
        SettingsSectionHeader,
        l.networkSettings_optimization,
      ),
      matching: find.text(l.settings_explanation),
    );
    await tester.ensureVisible(help);
    await tester.tap(help);
    await tester.pumpAndSettle();
    expect(find.text(l.edgeSelect_helpTrafficBody), findsOneWidget);
    expect(find.text(l.edgeSelect_helpPrivacyBody), findsOneWidget);
    expect(find.text(l.vpnToggle_subtitle), findsOneWidget);
  });

  testWidgets('列表保留延迟和隐私，点击说明图标不切换开关，配置弹层可以切换来源', (tester) async {
    final desktop = PlatformUtils.debugDesktopOverride;
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = desktop);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 800);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    SharedPreferences.setMockInitialValues({
      EdgeSelectConstants.enabledKey: true,
    });
    final prefs = await SharedPreferences.getInstance();
    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      setEdgeSelectHandler: (_) => 0,
      edgeSelectStatusHandler: () => const EdgeSelectStatus(
        enabled: true,
        phase: EdgeSelectPhase.ready,
        winner: EdgeSelectWinner(ip: '104.16.1.2', family: 'v4', rttMs: 64),
      ),
    );
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);
    await tester.pumpWidget(_wrapApp(prefs, _settingsPage(service)));
    await tester.pumpAndSettle();
    final l = tester.element(find.byType(EdgeSelectCard)).l10n;
    await tester.pumpWidget(
      _wrapApp(prefs, _settingsPage(service, groupedHelp: true)),
    );
    await tester.pumpAndSettle();
    expect(find.text(l.edgeSelect_latency(64)), findsOneWidget);
    expect(find.text(l.edgeSelect_atlasPrivacy), findsOneWidget);
    expect(find.text(l.edgeSelect_usageHint), findsNothing);
    expect(find.text(l.edgeSelect_configSummary), findsNothing);
    await tester.pumpWidget(_wrapApp(prefs, _settingsPage(service)));
    await tester.pumpAndSettle();
    expect(find.text(l.edgeSelect_latency(64)), findsOneWidget);
    expect(find.text(l.edgeSelect_atlasPrivacy), findsOneWidget);
    expect(find.text(l.edgeSelect_atlasTitle), findsNothing);
    await tester.tap(
      find.descendant(
        of: find.byType(SettingsSwitchTile),
        matching: find.byTooltip(l.common_viewDetails),
      ),
    );
    await tester.pumpAndSettle();
    for (final text in [
      l.edgeSelect_helpSummary,
      l.edgeSelect_helpWhenTitle,
      l.edgeSelect_helpBypassTitle,
      l.edgeSelect_helpSourcesTitle,
      l.edgeSelect_helpPrivacyTitle,
      l.edgeSelect_helpTrafficTitle,
    ]) {
      expect(find.text(text), findsOneWidget);
    }
    expect(find.text(l.edgeSelect_desc), findsNothing);
    expect(find.text(l.edgeSelect_enableConfirmDohTitle), findsNothing);
    expect(find.text(l.edgeSelect_enableConfirmCustomizeSources), findsNothing);
    expect(service.current.enabled, isTrue);
    await tester.ensureVisible(find.text(l.common_gotIt));
    await tester.tap(find.text(l.common_gotIt));
    await tester.pumpAndSettle();
    expect(find.text(l.edgeSelect_helpSummary), findsNothing);
    await tester.tap(find.text(l.edgeSelect_configTitle));
    await tester.pumpAndSettle();
    expect(find.text(l.edgeSelect_atlasUrlTitle), findsOneWidget);
    expect(find.text(l.edgeSelect_communityTitle), findsOneWidget);
    expect(find.text(l.edgeSelect_reselect), findsOneWidget);
    await tester.tap(find.text(l.edgeSelect_atlasTitle));
    await tester.pumpAndSettle();
    expect(service.current.atlasEnabled, isFalse);
    expect(find.text(l.edgeSelect_atlasUrlTitle), findsNothing);
    Navigator.of(tester.element(find.text(l.edgeSelect_communityTitle))).pop();
    await tester.pumpAndSettle();
    expect(find.text(l.edgeSelect_atlasPrivacy), findsNothing);
    expect(find.text(l.edgeSelect_communitySource), findsOneWidget);
  });

  testWidgets('桌面优选配置使用就近导航，地址编辑支持校验、重试与离开保护', (tester) async {
    final desktop = PlatformUtils.debugDesktopOverride;
    PlatformUtils.debugDesktopOverride = true;
    addTearDown(() => PlatformUtils.debugDesktopOverride = desktop);
    const customUrl = 'https://private.example.org/v1/routes';
    SharedPreferences.setMockInitialValues({
      EdgeSelectConstants.enabledKey: true,
    });
    final prefs = await SharedPreferences.getInstance();
    var reject = true;
    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      setEdgeSelectHandler: (config) =>
          reject && jsonDecode(config)['atlasRoutesUrl'] == customUrl ? -1 : 0,
      edgeSelectStatusHandler: () =>
          const EdgeSelectStatus(enabled: true, phase: EdgeSelectPhase.idle),
    );
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    final guards = SettingsDetailGuards();
    final detail = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      _wrapApp(
        prefs,
        SettingsDetailScope(
          guards: guards,
          child: Navigator(
            key: detail,
            onGenerateRoute: (_) => InteractionPageRoute<void>(
              builder: (_) => _settingsPage(service),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final l = tester.element(find.byType(EdgeSelectCard)).l10n;
    Future<void> tap(String label) async {
      await tester.pump();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap(l.edgeSelect_configTitle);
    expect(detail.currentState!.canPop(), isTrue);
    expect(navigatorKey.currentState!.canPop(), isFalse);
    expect(find.byType(FluxSheetScaffold), findsNothing);
    final field = find.byType(FluxTextField);
    String url() => tester.widget<FluxTextField>(field).controller!.text;
    expect(url(), EdgeSelectConstants.atlasRoutesUrl);
    expect(
      tester.widget<FluxTextField>(field).decoration?.floatingLabelBehavior,
      FluxLabelBehavior.inside,
    );
    await tester.enterText(field, customUrl);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text(l.forumPrefs_leaveTitle), findsOneWidget);
    await tap(l.common_discard);
    expect(url(), EdgeSelectConstants.atlasRoutesUrl);
    expect(detail.currentState!.canPop(), isTrue);
    await tester.enterText(field, 'http://invalid.example.org');
    await tap(l.common_save);
    expect(find.text(l.edgeSelect_atlasUrlInvalid), findsOneWidget);

    await tester.enterText(field, customUrl);
    await tap(l.common_save);
    expect(find.text(l.edgeSelect_atlasUrlCoreRejected), findsOneWidget);
    expect(url(), customUrl);
    expect(service.current.customAtlasUrl, isNull);
    final switchPage = guards.canLeave();
    await tester.pumpAndSettle();
    expect(find.text(l.forumPrefs_leaveTitle), findsOneWidget);
    await tester.tap(
      find.descendant(
        of: find.byType(FluxAlertDialog),
        matching: find.text(l.common_cancel),
      ),
    );
    await tester.pumpAndSettle();
    expect(await switchPage, isFalse);
    expect(url(), customUrl);

    reject = false;
    await tap(l.common_save);
    expect(service.current.customAtlasUrl, customUrl);
    expect(await guards.canLeave(), isTrue);
    await tap(l.common_restoreDefault);
    expect(url(), EdgeSelectConstants.atlasRoutesUrl);
    expect(service.current.customAtlasUrl, customUrl);
    await tap(l.common_save);
    expect(service.current.isUsingDefaultAtlasUrl, isTrue);

    await tester.enterText(field, customUrl);
    await tap(l.edgeSelect_atlasTitle);
    expect(service.current.atlasEnabled, isTrue);
    await tap(l.common_discard);
    expect(service.current.atlasEnabled, isFalse);
    expect(field, findsNothing);
    await tap(l.edgeSelect_atlasTitle);
    expect(url(), EdgeSelectConstants.atlasRoutesUrl);
    await tester.enterText(field, customUrl);
    await tester.pump();
    await detail.currentState!.maybePop();
    await tester.pumpAndSettle();
    expect(find.text(l.forumPrefs_leaveTitle), findsOneWidget);
    await tap(l.common_discard);
    expect(detail.currentState!.canPop(), isFalse);
    expect(service.current.customAtlasUrl, isNull);
    expect(
      tester
          .widget<SettingsActionTile>(find.byType(SettingsActionTile))
          .focusNode!
          .hasFocus,
      isTrue,
    );
  });

  testWidgets('核心不支持时整组显示不可用并说明原因，且隐藏子开关', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      isAvailable: false,
    );
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        FluxScaffold(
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

    expect(
      tester.getSemantics(find.text(context.l10n.edgeSelect_title)),
      isSemantics(
        hasToggledState: true,
        isToggled: false,
        isEnabled: false,
        hasTapAction: false,
      ),
    );
  });

  testWidgets('开启总开关后展示两个子开关、状态信息与重新优选按钮，冷却中给出提示', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final raceIso = '2026-12-18T09:00:00Z';
    var reselectCode = 1;

    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      setEdgeSelectHandler: (_) => 0,
      edgeSelectStatusHandler: () => EdgeSelectStatus(
        enabled: true,
        phase: EdgeSelectPhase.ready,
        winner: EdgeSelectWinner(
          ip: '104.16.1.2',
          family: 'v4',
          rttMs: 64,
          selectedAt: TimeUtils.parseUtcTime(raceIso),
        ),
        tested: 20,
        passed: 5,
        lastRaceAt: TimeUtils.parseUtcTime(raceIso),
      ),
      edgeSelectReselectHandler: (_) => reselectCode,
    );
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        FluxScaffold(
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
    expect(
      find.text(context.l10n.edgeSelect_enableConfirmTitle),
      findsOneWidget,
    );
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
    expect(find.text(context.l10n.edgeSelect_reselectCooldown), findsOneWidget);
    // 等待 Toast 自动消失，避免测试结束残留 Timer
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  testWidgets('开启前弹出服务与流量说明：取消保持关闭，确认才开启，已开启不补弹', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      setEdgeSelectHandler: (_) => 0,
      edgeSelectStatusHandler: () =>
          const EdgeSelectStatus(enabled: true, phase: EdgeSelectPhase.idle),
      edgeSelectReselectHandler: (_) => 0,
    );
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        FluxScaffold(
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

    expect(
      find.text(context.l10n.edgeSelect_enableConfirmTitle),
      findsOneWidget,
    );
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
        FluxScaffold(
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

  testWidgets('Atlas 地址支持默认展示、自定义编辑、非法输入就地提示与恢复默认', (tester) async {
    SharedPreferences.setMockInitialValues({
      EdgeSelectConstants.enabledKey: true,
    });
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
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        FluxScaffold(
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
      find.byType(FluxTextField),
      'http://insecure.example.com/v1/routes',
    );
    await tester.tap(find.text(context.l10n.common_save));
    await tester.pumpAndSettle();

    expect(find.text(context.l10n.edgeSelect_atlasUrlInvalid), findsOneWidget);
    expect(service.current.customAtlasUrl, isNull);
    expect(pushedConfigs.length, pushCountBeforeInvalid);

    // 改为合法 https:// 地址 -> 保存并下发给核心
    const customUrl = 'https://custom-atlas.example.com/v1/routes';
    await tester.enterText(find.byType(FluxTextField), customUrl);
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
      setEdgeSelectHandler: (_) => 0,
      edgeSelectStatusHandler: () =>
          const EdgeSelectStatus(enabled: true, phase: EdgeSelectPhase.idle),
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
        FluxScaffold(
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

  testWidgets('自定义 Atlas 地址被核心拒绝时弹窗就地提示不关闭且保留旧地址，核心接受后正常保存', (tester) async {
    const initialUrl = 'https://old.atlas.test/v1/routes';
    const rejectedUrl = 'https://rejected.atlas.test/v1/routes';
    const acceptedUrl = 'https://new.atlas.test/v1/routes';
    SharedPreferences.setMockInitialValues({
      EdgeSelectConstants.enabledKey: true,
      EdgeSelectConstants.atlasUrlKey: initialUrl,
    });
    final prefs = await SharedPreferences.getInstance();

    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      setEdgeSelectHandler: (configJson) {
        final decoded = (jsonDecode(configJson) as Map).cast<String, dynamic>();
        if (decoded['atlasRoutesUrl'] == rejectedUrl) return -1;
        return 0;
      },
      edgeSelectStatusHandler: () =>
          const EdgeSelectStatus(enabled: true, phase: EdgeSelectPhase.ready),
      edgeSelectReselectHandler: (_) => 0,
    );
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        FluxScaffold(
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
    expect(find.text(initialUrl), findsOneWidget);

    // 打开编辑弹窗，输入合法格式但核心拒绝的地址 -> 就地提示核心拒绝、弹窗不关闭、保留旧地址
    await tester.tap(find.text(context.l10n.edgeSelect_atlasUrlTitle));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(FluxTextField), rejectedUrl);
    await tester.tap(find.text(context.l10n.common_save));
    await tester.pumpAndSettle();

    expect(
      find.text(context.l10n.edgeSelect_atlasUrlCoreRejected),
      findsOneWidget,
    );
    expect(find.byType(FluxAlertDialog), findsOneWidget);
    expect(service.current.customAtlasUrl, initialUrl);
    expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), initialUrl);

    // 改为端口越界地址 -> 区分显示格式不合法提示
    await tester.enterText(
      find.byType(FluxTextField),
      'https://atlas.test:65536/v1/routes',
    );
    await tester.tap(find.text(context.l10n.common_save));
    await tester.pumpAndSettle();
    expect(find.text(context.l10n.edgeSelect_atlasUrlInvalid), findsOneWidget);
    expect(find.byType(FluxAlertDialog), findsOneWidget);

    // 改为核心接受的地址 -> 正常落盘、关闭弹窗并更新界面
    await tester.enterText(find.byType(FluxTextField), acceptedUrl);
    await tester.tap(find.text(context.l10n.common_save));
    await tester.pumpAndSettle();

    expect(find.byType(FluxAlertDialog), findsNothing);
    expect(service.current.customAtlasUrl, acceptedUrl);
    expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), acceptedUrl);
    expect(find.text(acceptedUrl), findsOneWidget);
  });

  testWidgets('已存地址无效时显示暂停，修正地址保存失败可在弹窗内重试', (tester) async {
    const invalid = 'https://atlas.test:65536/v1/routes';
    const custom = 'https://self.atlas.test/v1/routes';
    SharedPreferences.setMockInitialValues({
      EdgeSelectConstants.enabledKey: true,
      EdgeSelectConstants.atlasUrlKey: invalid,
    });
    final prefs = await SharedPreferences.getInstance();
    final received = <String?>[];
    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      setEdgeSelectHandler: (config) {
        received.add(jsonDecode(config)['atlasRoutesUrl'] as String?);
        return 0;
      },
      edgeSelectStatusHandler: () => null,
      edgeSelectReselectHandler: (_) => 0,
    );
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    var first = true;
    await service.initialize(
      EdgeSelectTestPreferences(
        prefs,
        onWrite: (key) {
          if (!first) return true;
          first = false;
          throw StateError('存储异常');
        },
      ),
    );
    await tester.pumpWidget(
      _wrapApp(
        prefs,
        FluxScaffold(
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
    final l10n = tester.element(find.byType(EdgeSelectCard)).l10n;
    expect(find.text(l10n.edgeSelect_atlasUrlPaused), findsOneWidget);
    expect(received, [null]);
    await tester.tap(find.text(l10n.edgeSelect_atlasUrlTitle));
    await tester.pumpAndSettle();
    expect(
      tester.widget<FluxTextField>(find.byType(FluxTextField)).controller!.text,
      invalid,
    );
    await tester.enterText(find.byType(FluxTextField), custom);
    await tester.tap(find.text(l10n.common_save));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(FluxAlertDialog),
        matching: find.text(l10n.edgeSelect_saveFailed),
      ),
      findsOneWidget,
    );
    expect(find.text(l10n.edgeSelect_atlasUrlCoreRejected), findsNothing);
    expect(prefs.getString(EdgeSelectConstants.atlasUrlKey), invalid);
    expect(received.last, isNull);
    await tester.tap(find.text(l10n.common_save));
    await tester.pumpAndSettle();
    expect(find.byType(FluxAlertDialog), findsNothing);
    expect(find.text(l10n.edgeSelect_saveFailed), findsNothing);
    expect(find.text(custom), findsOneWidget);
    expect(received.last, custom);
    expect(received, isNot(contains(EdgeSelectConstants.atlasRoutesUrl)));
  });

  testWidgets('未开启时保存后开启下发失败、及子开关被核心拒绝时界面不误显示为已生效', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var rejectNext = true;

    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      setEdgeSelectHandler: (configJson) {
        final decoded = (jsonDecode(configJson) as Map).cast<String, dynamic>();
        if (rejectNext && decoded['enabled'] == true) return -1;
        return 0;
      },
      edgeSelectStatusHandler: () =>
          const EdgeSelectStatus(enabled: true, phase: EdgeSelectPhase.idle),
      edgeSelectReselectHandler: (_) => 0,
    );
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    // 未开启时先保存自定义地址
    expect(
      await service.setAtlasRoutesUrl('https://pending.atlas.test/v1/routes'),
      EdgeSelectAtlasUrlResult.saved,
    );

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        FluxScaffold(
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

    // 点击开启并确认，核心拒绝 -> 保持关闭且卡片显示配置未被核心接受提示
    await tester.tap(find.text(context.l10n.edgeSelect_title));
    await tester.pumpAndSettle();
    await tester.tap(find.text(context.l10n.edgeSelect_enableConfirmAction));
    await tester.pumpAndSettle();

    expect(service.current.enabled, isFalse);
    expect(find.text(context.l10n.edgeSelect_atlasTitle), findsNothing);
    expect(
      find.text(context.l10n.edgeSelect_configNotAccepted),
      findsOneWidget,
    );

    // 核心允许开启后重试 -> 成功开启，失败提示消失
    rejectNext = false;
    await tester.tap(find.text(context.l10n.edgeSelect_title));
    await tester.pumpAndSettle();
    await tester.tap(find.text(context.l10n.edgeSelect_enableConfirmAction));
    await tester.pumpAndSettle();

    expect(service.current.enabled, isTrue);
    expect(find.text(context.l10n.edgeSelect_configNotAccepted), findsNothing);

    // 开启后核心拒绝切换子开关 -> 保持原值并提示
    rejectNext = true;
    await tester.tap(find.text(context.l10n.edgeSelect_atlasTitle));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    expect(service.current.atlasEnabled, isTrue);
    expect(
      find.text(context.l10n.edgeSelect_configRejectedToast),
      findsOneWidget,
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });

  testWidgets('开启确认弹窗支持展开自定义来源：调整后首次下发即生效，取消则保持关闭且不保留临时改动', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final enabledPushes = <Map<String, dynamic>>[];

    final core = NetCoreService.forTesting(
      controlExecutor: _FakeControlExecutor(),
      setEdgeSelectHandler: (configJson) {
        final decoded = (jsonDecode(configJson) as Map).cast<String, dynamic>();
        if (decoded['enabled'] == true) {
          enabledPushes.add(decoded);
        }
        return 0;
      },
      edgeSelectStatusHandler: () =>
          const EdgeSelectStatus(enabled: true, phase: EdgeSelectPhase.idle),
      edgeSelectReselectHandler: (_) => 0,
    );
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(prefs);

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        FluxScaffold(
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

    // 1. 展开自定义来源、修改后点取消 -> 保持关闭，不下发，不保留弹窗内临时修改
    await tester.tap(find.text(context.l10n.edgeSelect_title));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.text(context.l10n.edgeSelect_enableConfirmCustomizeSources),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(context.l10n.edgeSelect_enableConfirmCustomizeSources),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text(context.l10n.edgeSelect_atlasTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text(context.l10n.common_cancel));
    await tester.pumpAndSettle();

    expect(service.current.enabled, isFalse);
    expect(service.current.atlasEnabled, isTrue);
    expect(enabledPushes, isEmpty);

    // 2. 再次打开弹窗，展开自定义来源，填入自定义地址并关闭社区域名后确认
    const customUrl = 'https://selfhosted.atlas.test/v1/routes';
    await tester.tap(find.text(context.l10n.edgeSelect_title));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.text(context.l10n.edgeSelect_enableConfirmCustomizeSources),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(context.l10n.edgeSelect_enableConfirmCustomizeSources),
    );
    await tester.pumpAndSettle();

    // 先验证非法地址在弹窗内被拦截
    await tester.enterText(
      find.byType(FluxTextField),
      'https://selfhosted.atlas.test:65536/v1/routes',
    );
    await tester.tap(find.text(context.l10n.edgeSelect_enableConfirmAction));
    await tester.pumpAndSettle();
    expect(find.text(context.l10n.edgeSelect_atlasUrlInvalid), findsOneWidget);
    expect(service.current.enabled, isFalse);
    expect(enabledPushes, isEmpty);

    // 改为合法自定义地址并关闭社区域名后再确认
    await tester.enterText(find.byType(FluxTextField), customUrl);
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.text(context.l10n.edgeSelect_communityTitle),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(context.l10n.edgeSelect_communityTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text(context.l10n.edgeSelect_enableConfirmAction));
    await tester.pumpAndSettle();

    // 下发给核心的第一份 enabled=true 配置即为调整后的自定义地址与社区域名关闭状态
    expect(enabledPushes, hasLength(1));
    expect(enabledPushes.first['enabled'], isTrue);
    expect(enabledPushes.first['atlasRoutesUrl'], customUrl);
    expect(enabledPushes.first['communityDomains'], isFalse);
    expect(service.current.enabled, isTrue);
    expect(service.current.customAtlasUrl, customUrl);
    expect(service.current.communityEnabled, isFalse);

    // 3. 关闭后重新开启并在弹窗里直接关掉 Atlas -> 首次开启配置中 atlasRoutesUrl 为 null
    await tester.tap(find.text(context.l10n.edgeSelect_title));
    await tester.pumpAndSettle();
    expect(service.current.enabled, isFalse);
    enabledPushes.clear();

    await tester.tap(find.text(context.l10n.edgeSelect_title));
    await tester.pumpAndSettle();
    await tester.ensureVisible(
      find.text(context.l10n.edgeSelect_enableConfirmCustomizeSources),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.text(context.l10n.edgeSelect_enableConfirmCustomizeSources),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(context.l10n.edgeSelect_atlasTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text(context.l10n.edgeSelect_enableConfirmAction));
    await tester.pumpAndSettle();

    expect(enabledPushes, hasLength(1));
    expect(enabledPushes.first['enabled'], isTrue);
    expect(enabledPushes.first['atlasRoutesUrl'], isNull);
    expect(service.current.atlasEnabled, isFalse);
  });

  testWidgets('慢写入下连续关闭两个子开关，最终界面两个开关均显示为关闭', (tester) async {
    SharedPreferences.setMockInitialValues({
      EdgeSelectConstants.enabledKey: true,
    });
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
    await core.start(const NetCoreConfig());
    final service = EdgeSelectService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await service.initialize(
      EdgeSelectTestPreferences(
        prefs,
        delay: const Duration(milliseconds: 400),
      ),
    );

    await tester.pumpWidget(
      _wrapApp(
        prefs,
        FluxScaffold(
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
    void expectSource(String title, bool enabled) {
      expect(
        tester.getSemantics(find.text(title)),
        isSemantics(hasToggledState: true, isToggled: enabled),
      );
    }

    expectSource(context.l10n.edgeSelect_atlasTitle, true);
    expectSource(context.l10n.edgeSelect_communityTitle, true);

    // 模拟 400ms 写入延迟下间隔 120ms 依次点击关闭 Atlas 和社区域名
    await tester.tap(find.text(context.l10n.edgeSelect_atlasTitle));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.tap(find.text(context.l10n.edgeSelect_communityTitle));

    // 等待两次串行写盘及界面切换动画全部完成
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();

    expectSource(context.l10n.edgeSelect_atlasTitle, false);
    expectSource(context.l10n.edgeSelect_communityTitle, false);
    expect(find.text(context.l10n.edgeSelect_atlasUrlTitle), findsNothing);
    expect(service.current.atlasEnabled, isFalse);
    expect(service.current.communityEnabled, isFalse);
    expect(prefs.getBool(EdgeSelectConstants.atlasKey), isFalse);
    expect(prefs.getBool(EdgeSelectConstants.communityKey), isFalse);
    expect(
      pushedConfigs
          .map((c) => (c['atlasRoutesUrl'] != null, c['communityDomains']))
          .toList(),
      [(true, true), (false, true), (false, false)],
    );
  });
}
