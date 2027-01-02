import 'dart:convert';
import 'dart:io';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/network_settings_page/network_connections_page.dart';
import 'package:fluxdo/pages/network_settings_page/network_diagnostics_page.dart';
import 'package:fluxdo/pages/network_settings_page/network_settings_page.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/engine_card.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/fingerprint_preset_dialog.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/network_connection_overview.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/protocol_advanced_card.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/network/cf_channel_trace_probe.dart';
import 'package:fluxdo/services/network/core/net_core_service.dart';
import 'package:fluxdo/services/network/core/net_core_transport_error.dart';
import 'package:fluxdo/services/network/core/network_health_monitor.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:fluxdo/services/network/system_proxy_service.dart';
import 'package:fluxdo/settings/definitions/network_defs.dart';
import 'package:fluxdo/settings/settings_renderer.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/festival_calendar.dart';
import 'package:fluxdo/theme/scene/theme_scene.dart';
import 'package:fluxdo/theme/theme_registry.dart';
import 'package:fluxdo/theme/theme_resolver.dart';
import 'package:fluxdo/theme/theme_spec.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/common/theme_scene_background.dart';
import 'package:fluxdo/widgets/settings/settings_group_page.dart';

import 'ech_settings_card_test.dart' show host;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // 监控页读取真实控制 isolate 的 DNS 缓存，先在真实事件循环启动它。
  setUpAll(() async {
    await NetCoreService.instance.dnsCache();
  });

  testWidgets('搜索进入高级网络设置直接定位，连接与诊断项目只索引一次', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const NetworkSettingsPage(highlightId: 'forceHttp3'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(SettingsGroupPage), findsOneWidget);
    expect(find.byType(ProtocolAdvancedCard).hitTestable(), findsOneWidget);
    expect(find.byType(EngineCard), findsNothing);

    final context = tester.element(find.byType(NetworkSettingsPage));
    final groups = buildNetworkGroups(context, NetworkSection.connection);
    expect(groups.map((group) => group.title), [
      context.l10n.networkSettings_proxy,
      context.l10n.networkSettings_optimization,
      context.l10n.networkHub_webviewChannelGroup,
      '',
    ]);
    expect(groups.map((group) => group.items.map((item) => item.id)), [
      ['doh', 'httpProxy'],
      ['edgeSelect', 'vpnAutoToggle'],
      [
        'webviewCompatibility',
        'webviewAutoFallback',
        if (NetworkSettingsService.supportsWebViewSiteTunnel) 'webviewChannel',
        'network.verification',
      ],
      ['network.advanced'],
    ]);
    final compatibility = groups[2].items.first;
    expect(compatibility.matchesQuery('WebView'), isTrue);
    expect(
      compatibility.matchesQuery(context.l10n.networkSettings_repeatedCheck),
      isTrue,
    );
    expect(
      find.bySemanticsLabel(context.l10n.networkSettings_advanced),
      findsOneWidget,
    );
    final searchItems = buildNetworkSearchGroups(context)
        .expand((g) => g.items);
    final searchIds = searchItems.map((i) => i.id).toSet();
    expect(searchIds, hasLength(searchItems.length));
    expect(
      searchItems.singleWhere((i) => i.id == 'doh').matchesQuery('DoH'),
      isTrue,
    );
    expect(
      searchItems
          .singleWhere((i) => i.id == 'httpProxy')
          .matchesQuery(context.l10n.httpProxy_title),
      isTrue,
    );
    expect(
      searchIds,
      containsAll([
        'doh',
        'webviewCompatibility',
        'webviewAutoFallback',
        if (NetworkSettingsService.supportsWebViewSiteTunnel) 'webviewChannel',
        'httpProxy',
        'fingerprintPreset',
        'engine',
        'vpnAutoToggle',
        'cfVerify',
        'forceDisableMultipartUpload',
        'rateLimit',
        'ipPreference',
        'forceHttp3',
        'networkDiagnostics',
        'networkConnections',
        'networkDnsCache',
        'debugTools',
        'erudaConsole',
      ]),
    );
  });

  testWidgets('关闭 DoH 时搜索 IPv4 或 IPv6 均定位到高级 IP 协议选项', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final service = NetworkSettingsService.instance;
    final original = service.current;
    addTearDown(() => service.notifier.value = original);
    service.notifier.value = original.copyWith(dohEnabled: false);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const NetworkSettingsPage(highlightId: 'ipPreference'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(IpPreferenceCard));
    final item = buildNetworkSearchGroups(context)
        .expand((g) => g.items)
        .singleWhere((i) => i.id == 'ipPreference');
    expect(item.matchesQuery('IPv4'), isTrue);
    expect(item.matchesQuery('IPv6'), isTrue);
    expect(
      find.text(context.l10n.networkSettings_ipProtocol).hitTestable(),
      findsOneWidget,
    );
    for (final (value, label) in [
      (IpPreference.auto, context.l10n.networkSettings_ipAuto),
      (IpPreference.preferIpv4, context.l10n.networkSettings_ipV4),
      (IpPreference.preferIpv6, context.l10n.networkSettings_ipV6),
    ]) {
      service.notifier.value = service.current.copyWith(ipPreference: value);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(IpPreferenceCard),
          matching: find.text(label),
        ),
        findsOneWidget,
      );
    }
  });

  for (final id in [
    'doh',
    'httpProxy',
    'webviewCompatibility',
    'webviewAutoFallback',
    if (NetworkSettingsService.supportsWebViewSiteTunnel) 'webviewChannel',
    'fingerprintPreset',
    'networkDiagnostics',
    'networkConnections',
    'networkDnsCache',
    'erudaConsole',
    'forceDisableMultipartUpload',
    'cfVerify',
  ]) {
    testWidgets('全局搜索 $id 直接定位到列表中的设置项，不打开连接详情', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(360, 440);
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
          child: TranslationProvider(
            child: AppWindow(
              navigatorKey: navigatorKey,
              locale: const Locale('zh'),
              supportedLocales: AppLocaleUtils.supportedLocales,
              home: NetworkSettingsPage(highlightId: id),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final row = find.byWidgetPredicate(
        (w) => w is SettingsRenderer && w.model.id == id,
      );
      expect(row.hitTestable(), findsOneWidget);
      expect(find.byType(NetworkConnectionOverview), findsNothing);
      expect(
        tester
            .widget<SettingsGroupPage>(find.byType(SettingsGroupPage))
            .highlightId,
        id,
      );
      await tester.pump(const Duration(seconds: 3));
    });
  }

  testWidgets('EngineCard 出口 IP 不一致提示条优先推荐开启共用出口，已开启时降级推荐兼容模式', (tester) async {
    final settings = NetworkSettingsService.instance;
    final original = settings.current;
    final probe = CfChannelTraceProbe.instance;
    addTearDown(() {
      settings.notifier.value = original;
      probe.exitIpMismatchNotifier.value = null;
    });

    settings.notifier.value = original.copyWith(
      webViewSiteTunnelEnabled: false,
    );
    probe.exitIpMismatchNotifier.value = const CfChannelTraceReport(
      triggerPath: '/',
      triggerStatusCode: 403,
      core: CfTraceChannelSummary(ok: true, statusCode: 200),
      webview: CfTraceChannelSummary(ok: true, statusCode: 200),
      sameIp: false,
      sameColo: true,
      sameHttp: true,
      sameTls: true,
      sameKex: true,
    );

    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: const FluxScaffold(
            body: SingleChildScrollView(child: EngineCard()),
          ),
        ),
      ),
    );

    final context = tester.element(find.byType(EngineCard));
    if (NetworkSettingsService.supportsWebViewSiteTunnel &&
        !settings.webViewUsesCoreMitm) {
      expect(
        find.text(context.l10n.cf_exitIpMismatchUseSiteTunnelHint),
        findsOneWidget,
      );
      expect(
        find.text(context.l10n.cf_exitIpMismatchEnableSiteTunnelAction),
        findsOneWidget,
      );
    }

    settings.notifier.value = original.copyWith(webViewSiteTunnelEnabled: true);
    await tester.pumpAndSettle();
    expect(find.text(context.l10n.cf_exitIpMismatchHint), findsOneWidget);
    expect(
      find.text(context.l10n.cf_exitIpMismatchEnableSiteTunnelAction),
      findsNothing,
    );
  });

  testWidgets('NetworkDiagnosticsPage 界面直显明文出口 IP，复制报告严格脱敏', (tester) async {
    final probe = CfChannelTraceProbe.instance;
    probe.resetForTesting();
    addTearDown(probe.resetForTesting);

    String? copiedText;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            copiedText = (call.arguments as Map)['text'] as String?;
          }
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null),
    );

    probe.configureForTesting(
      canProbeCore: () => true,
      coreFetcher: (_) async => const CfTraceRawResult(
        ok: true,
        statusCode: 200,
        body: 'ip=212.107.30.206\ncolo=NRT\nhttp=http/2\ntls=TLSv1.3\nkex=X25519\n',
      ),
      webViewFetcher: (_) async => const CfTraceRawResult(
        ok: true,
        statusCode: 200,
        body: 'ip=104.28.198.12\ncolo=NRT\nhttp=http/3\ntls=TLSv1.3\nkex=X25519\n',
      ),
    );

    try {
      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const NetworkDiagnosticsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final context = tester.element(find.byType(NetworkDiagnosticsPage));
      await tester.tap(find.text(context.l10n.networkTools_runCheck));
      await tester.pumpAndSettle();

      expect(find.text('212.107.30.206'), findsOneWidget);
      expect(find.text('104.28.198.12'), findsOneWidget);

      await tester.tap(find.byTooltip(context.l10n.networkTools_copySanitized));
      await tester.pump();
      expect(copiedText, isNotNull);
      expect(copiedText, contains('ipHash'));
      expect(copiedText, contains('[ExitTrace]'));
      expect(copiedText, isNot(contains('212.107.30.206')));
      expect(copiedText, isNot(contains('104.28.198.12')));
    } finally {
      // Windows 诊断页会启动代理轮询，需在测试框架检查定时器之前取消。
      SystemProxyService.instance.resetForTest();
    }
  });

  testWidgets('从首页进入连接页使用全宽雪景，切换搜索和明暗主题时状态栏保持可读', (tester) async {
    PlatformUtils.debugDesktopOverride = false;
    addTearDown(() => PlatformUtils.debugDesktopOverride = null);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(398, 866);
    tester.view.viewPadding = tester.view.padding = const FakeViewPadding(
      top: 47,
    );
    addTearDown(tester.view.reset);
    FestivalCalendar.setAll(
      FestivalCalendar.parse(
        File(FestivalCalendar.assetPath).readAsStringSync(),
      ),
    );
    final winter = FestivalCalendar.all.firstWhere((f) => f.id == 'winter');
    ThemeRegistry.setFixed([
      ThemeSpec.fromJson(
        jsonDecode(
          File('assets/themes/${winter.themeId}.json').readAsStringSync(),
        ),
      ),
    ]);
    addTearDown(() {
      ThemeRegistry.setFixed(const []);
      FestivalCalendar.setAll(const []);
    });
    final state = ThemeState(
      mode: FluxThemeMode.system,
      seedColor: FluxSwatches.blue,
      debugFestivalId: winter.id,
    );
    final colors = ThemeResolver.resolve(
      spec: state.effectiveColorSpec,
      mode: state.mode,
      black: false,
      seed: state.effectiveSeedColor,
      variant: state.schemeVariant,
    );
    FluxThemeData theme(bool dark) => buildAppTheme(
      dark ? colors.dark : colors.light,
      dark ? colors.darkColors : colors.lightColors,
      state.effectiveShapes,
      state,
      fullscreenSwipeBack: false,
      pageBackground: state.hasPageBackground,
      style: state.effectiveStyle,
    );
    final nav = GlobalKey<NavigatorState>();
    final home = ValueNotifier(true);
    addTearDown(home.dispose);
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          navigatorKey: nav,
          theme: theme(false),
          darkTheme: theme(true),
          builder: (context, child) => PageBackgroundScope(
            backgroundBuilder: (context) => ThemeSceneBackground(
              scene: state.pageScene!,
              scheme: FluxTheme.of(context).colorScheme,
            ),
            transparentContent: state.transparentContent,
            child: child!,
          ),
          home: ValueListenableBuilder(
            valueListenable: home,
            builder: (_, active, child) => HomeSceneScope(
              active: active,
              child: const RoutePageBackground(
                independent: true,
                child: PageBackdrop(),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    Iterable<ThemeSceneView> views() => tester
        .widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((w) => w.painter)
        .whereType<ThemeScenePainter>()
        .map((p) => p.view);
    // 首页前景和吸顶条都沿用原画，底栏其他入口使用远景。
    expect(views().where((view) => view == ThemeSceneView.home), hasLength(2));
    home.value = false;
    await tester.pumpAndSettle();
    expect(views(), isNotEmpty);
    expect(views(), everyElement(ThemeSceneView.panorama));
    home.value = true;
    await tester.pumpAndSettle();
    nav.currentState!.push(
      InteractionPageRoute<void>(
        builder: (_) => const NetworkConnectionsPage(),
      ),
    );
    await tester.pumpAndSettle();
    void checkBar(Brightness brightness) {
      expect(views(), [ThemeSceneView.panorama]);
      final overlay = SystemChrome.latestStyle!;
      expect(overlay.statusBarColor, FluxSwatches.transparent);
      expect(overlay.statusBarBrightness, brightness);
      expect(
        overlay.statusBarIconBrightness,
        brightness == Brightness.light ? Brightness.dark : Brightness.light,
      );
    }

    checkBar(Brightness.light);
    final context = tester.element(find.byType(NetworkConnectionsPage));
    await tester.tap(find.byTooltip(context.l10n.networkCenter_connSearchHint));
    await tester.pumpAndSettle();
    expect(find.byType(FluxTextField), findsOneWidget);
    checkBar(Brightness.light);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpAndSettle();
    checkBar(Brightness.dark);
    nav.currentState!.pop();
    await tester.pumpAndSettle();
    expect(views().where((view) => view == ThemeSceneView.home), hasLength(2));
  });

  testWidgets('NetworkConnectionsPage 展示在途与已完成请求，支持筛选与点击查看连接详情', (
    tester,
  ) async {
    final monitor = NetworkHealthMonitor.instance;
    monitor.clearRecentRequests();

    final activeObs = monitor.begin(
      Uri.parse('https://linux.do/message-bus/poll'),
      method: 'POST',
    );
    addTearDown(() => monitor.failed(activeObs, kind: 'cancelled'));

    final doneObs = monitor.begin(
      Uri.parse('https://linux.do/latest.json'),
      method: 'GET',
    );
    monitor.headers(
      doneObs,
      statusCode: 200,
      protocol: 'h2',
      connectMs: 18,
      ttfbMs: 65,
      connectionId: 7,
      reused: true,
      remoteAddr: '[2606:4700::1]:443',
    );
    monitor.received(doneObs, 12800);
    monitor.completed(doneObs);

    final errObs = monitor.begin(
      Uri.parse('https://linux.do/topics/timings'),
      method: 'POST',
    );
    errObs.transportError = NetCoreTransportError.fromJson({
      'kind': 'timeout',
      'message': 'Connect linux.do:443: Timeout',
      'transport': {
        'reused': false,
        'connection_evicted': false,
        'remote_addr': '104.18.32.7:443',
      },
    });
    monitor.failed(
      errObs,
      kind: 'connectionTimeout',
      coreErrorKind: 'timeout',
      error: 'Connect linux.do:443: Timeout',
    );

    final proxyObs = monitor.begin(
      Uri.parse('https://cdn.ldstatic.com/avatar.png'),
      method: 'GET',
    );
    monitor.headers(
      proxyObs,
      statusCode: 200,
      protocol: 'h2',
      reused: false,
      viaProxy: true,
      proxyAddr: '127.0.0.1:7890',
    );
    monitor.completed(proxyObs);

    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            locale: const Locale('zh'),
            supportedLocales: AppLocaleUtils.supportedLocales,
            home: const NetworkConnectionsPage(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('/message-bus/poll'), findsOneWidget);
    expect(find.text('/latest.json'), findsOneWidget);
    expect(find.text('/topics/timings'), findsOneWidget);
    expect(find.text('/avatar.png'), findsOneWidget);
    final lines = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(FluxDivider),
    );
    expect(lines, findsNWidgets(3));
    for (final line in tester.widgetList<FluxDivider>(lines)) {
      expect(line.indent, FluxSpacing.medium);
      expect(line.endIndent, FluxSpacing.medium);
      expect(line.color, isNull);
    }
    // 列表行展示轻量协议族/代理标识，不塞入完整长 IPv6
    expect(find.textContaining('IPv6'), findsOneWidget);
    expect(find.textContaining('IPv4'), findsOneWidget);
    expect(find.textContaining('代理'), findsOneWidget);
    expect(find.textContaining('2606:4700::1'), findsNothing);

    // 点击条目弹出完整连接详情（含远端地址、连接 ID、建连耗时、TTFB）
    await tester.tap(find.text('/latest.json'));
    await tester.pumpAndSettle();
    expect(find.text('[2606:4700::1]:443 (IPv6)'), findsOneWidget);
    expect(find.text('#7'), findsOneWidget);
    expect(find.text('18 ms'), findsOneWidget);
    expect(find.text('65 ms'), findsOneWidget);
    await tester.tap(find.text(S.current.common_close));
    await tester.pumpAndSettle();

    // 点击失败请求同样展示尝试连接的远端地址
    await tester.tap(find.text('/topics/timings'));
    await tester.pumpAndSettle();
    expect(find.text('104.18.32.7:443 (IPv4)'), findsOneWidget);
    await tester.tap(find.text(S.current.common_close));
    await tester.pumpAndSettle();

    // 点击经代理请求展示代理端点
    await tester.tap(find.text('/avatar.png'));
    await tester.pumpAndSettle();
    expect(find.text('经代理 127.0.0.1:7890'), findsOneWidget);
    await tester.tap(find.text(S.current.common_close));
    await tester.pumpAndSettle();

    // 按异常筛选仅保留失败请求
    final context = tester.element(find.byType(NetworkConnectionsPage));
    await tester.tap(find.text(context.l10n.networkLogs_filterError));
    await tester.pumpAndSettle();
    expect(lines, findsNothing);
    expect(find.text('/topics/timings'), findsOneWidget);
    expect(find.text('/latest.json'), findsNothing);
    expect(find.text('/message-bus/poll'), findsNothing);

    // 恢复全部并通过 AppBar 原生搜索框按 IP 筛选
    await tester.tap(find.text(context.l10n.networkLogs_filterAll));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(context.l10n.networkCenter_connSearchHint));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(FluxTextField), '2606:4700');
    await tester.pumpAndSettle();
    expect(find.text('/latest.json'), findsOneWidget);
    expect(find.text('/topics/timings'), findsNothing);
    expect(find.text('/avatar.png'), findsNothing);

    // 切换到 DNS 缓存标签页（无异常且显示空态）
    await tester.tap(find.text('${context.l10n.networkService_dnsCache} (0)'));
    final emptyDns = find.text('没有匹配的 DNS 缓存');
    // 缓存统计与明细各有一次 isolate 往返，推进帧时也让真实端口交付回复。
    for (var i = 0; i < 20 && emptyDns.evaluate().isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(emptyDns, findsOneWidget);
  });

  testWidgets('FingerprintPresetDialog 不再混入强制尝试 HTTP/3 开关', (tester) async {
    await tester.pumpWidget(
      host(
        const SingleChildScrollView(
          child: FingerprintPresetDialog(selected: 'auto'),
        ),
      ),
    );
    final context = tester.element(find.byType(FingerprintPresetDialog));
    expect(find.text(context.l10n.networkCore_forceHttp3Title), findsNothing);
  });
}
