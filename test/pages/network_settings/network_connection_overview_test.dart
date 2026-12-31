import 'dart:async';

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/network_connection_overview.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:fluxdo/pages/network_settings_page/network_settings_page.dart';
import 'package:fluxdo/pages/network_settings_page/network_connections_page.dart';
import 'package:fluxdo/pages/network_settings_page/doh_detail_settings_page.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/doh_settings_card.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/http_proxy_card.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/network_status_banner.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/network/core/net_core_service.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:fluxdo/services/network/proxy/proxy_settings_service.dart';
import 'package:fluxdo/utils/platform_utils.dart';
import 'package:fluxdo/widgets/settings/settings_group_page.dart';
import 'package:fluxdo/widgets/settings/settings_tiles.dart';

import 'ech_settings_card_test.dart' show host;

class _DnsCore extends Fake implements NetCoreService {
  List<NetCoreDnsRecord> records = [];

  @override
  Future<NetCoreDnsCache> dnsCache({bool includeRecords = true}) async =>
      NetCoreDnsCache(
        entryCount: records.length,
        records: includeRecords ? records : const [],
      );
}

Widget overview({
  ConnectionPhase phase = ConnectionPhase.running,
  bool compatibility = false,
  bool viaCore = false,
  FutureOr<void> Function()? restart,
  ValueChanged<String>? configure,
  String? connectivity,
  bool failed = false,
}) => NetworkConnectionOverview(
  phase: phase,
  engine: phase == ConnectionPhase.fallback ? '应急路径（Dart IO）' : '网络核心',
  connectivitySummary: connectivity,
  connectivityFailed: failed,
  dns: phase == ConnectionPhase.fallback ? '系统 DNS' : '阿里云 · DoH',
  outbound: phase == ConnectionPhase.fallback ? '系统网络' : '直连',
  webViewOutbound: '应用代理',
  compatibility: compatibility,
  webViewViaCore: viaCore,
  templateName: '自动',
  templateDetail: '当前生效：浏览器采样缓存',
  onRestart: restart ?? () {},
  onTemplate: () => configure?.call('core'),
  onDns: () => configure?.call('dns'),
  onProxy: () => configure?.call('outbound'),
  onCompatibility: () => configure?.call('webview'),
);

Future<void> _pumpSettings(
  WidgetTester tester, {
  bool desktop = false,
  Widget page = const NetworkSettingsPage(),
}) async {
  final previous = PlatformUtils.debugDesktopOverride;
  PlatformUtils.debugDesktopOverride = desktop;
  addTearDown(() => PlatformUtils.debugDesktopOverride = previous);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = desktop
      ? const Size(960, 820)
      : const Size(390, 816);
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
          home: page,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  for (final desktop in [false, true]) {
    testWidgets('状态文字不可点，关闭详情保留位置，点击解析行定位设置 desktop=$desktop', (tester) async {
      await _pumpSettings(tester, desktop: desktop);
      final banner = tester.widget<NetworkStatusBanner>(
        find.byType(NetworkStatusBanner),
      );
      final context = tester.element(find.byType(NetworkStatusBanner));
      final l = context.l10n;
      final position = tester.getTopLeft(
        find.text(l.networkSettings_encryptedDns),
      );
      expect(
        tester.getSemantics(find.text(banner.title)),
        isSemantics(hasTapAction: false),
      );
      expect(
        tester.getSemantics(find.text(l.networkMap_title)),
        isSemantics(hasTapAction: true),
      );
      await tester.tap(find.text(banner.title));
      await tester.pumpAndSettle();
      expect(navigatorKey.currentState!.canPop(), isFalse);
      expect(find.byType(NetworkConnectionOverview), findsNothing);
      await tester.tap(find.text(l.networkMap_title));
      await tester.pumpAndSettle();
      expect(navigatorKey.currentState!.canPop(), isTrue);
      expect(find.byType(NetworkConnectionOverview), findsOneWidget);
      expect(
        find.byType(NetworkStatusBanner, skipOffstage: false),
        findsNWidgets(2),
      );
      expect(find.byKey(const ValueKey('network-detail-core')), findsOneWidget);
      expect(
        find.byType(desktop ? FluxDialog : FluxSheetScaffold),
        findsOneWidget,
      );
      navigatorKey.currentState!.pop();
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text(l.networkSettings_encryptedDns)),
        position,
      );
      await tester.tap(find.text(l.networkMap_title));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l.networkSettings_dnsTitle).hitTestable());
      await tester.pumpAndSettle();
      expect(find.byType(NetworkConnectionOverview), findsNothing);
      expect(navigatorKey.currentState!.canPop(), isFalse);
      expect(
        tester
            .widget<SettingsGroupPage>(find.byType(SettingsGroupPage))
            .highlightId,
        DohSettingsCard.settingId,
      );
      expect(
        find.text(l.networkSettings_encryptedDns).hitTestable(),
        findsOneWidget,
      );
    });
  }

  testWidgets('连接详情正文从标题下方滚入整条顶栏，回顶后关闭模糊', (tester) async {
    await _pumpSettings(tester);
    final l = tester.element(find.byType(NetworkSettingsPage)).l10n;
    await tester.tap(find.text(l.networkMap_title));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(360, 320);
    await tester.pumpAndSettle();

    final sheet = find.byType(FluxSheetScaffold);
    final header = find.descendant(
      of: sheet,
      matching: find.byType(FluxSheetHeader),
    );
    final content = find.byType(NetworkConnectionOverview);
    final filter = find.descendant(
      of: sheet,
      matching: find.byType(BackdropFilter),
    );
    final bar = tester.getRect(header);
    final position = Scrollable.of(tester.element(content)).position;
    expect(tester.getTopLeft(content).dy, closeTo(bar.bottom, .01));
    expect(filter, findsNothing);
    expect(position.maxScrollExtent, greaterThan(bar.height));
    position.jumpTo(bar.height);
    await tester.pumpAndSettle();
    expect(tester.getRect(header), bar);
    expect(tester.getTopLeft(content).dy, closeTo(bar.top, .01));
    expect(tester.getRect(filter).top, closeTo(bar.top, .01));
    expect(tester.getRect(filter).bottom, greaterThan(bar.bottom));
    position.jumpTo(0);
    await tester.pumpAndSettle();
    expect(filter, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('详情内查看分组说明后仍可返回同一份连接详情', (tester) async {
    await _pumpSettings(tester);
    final l = tester.element(find.byType(NetworkSettingsPage)).l10n;
    await tester.tap(find.text(l.networkMap_title));
    await tester.pumpAndSettle();
    await tester.tap(
      find.descendant(
        of: find.byType(NetworkConnectionOverview),
        matching: find.text(l.settings_explanation),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(l.networkStatus_splitNote), findsOneWidget);
    await tester.tap(find.text(l.common_gotIt));
    await tester.pumpAndSettle();
    expect(find.text(l.networkStatus_splitNote), findsNothing);
    expect(
      find.byKey(const ValueKey('network-detail-dns')).hitTestable(),
      findsOneWidget,
    );
  });

  testWidgets('兼容模式未开启时，连接详情中的内置浏览器仍定位到兼容开关', (tester) async {
    await _pumpSettings(tester);
    final l = tester.element(find.byType(NetworkSettingsPage)).l10n;
    await tester.tap(find.text(l.networkMap_title));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('network-detail-webview')));
    await tester.pumpAndSettle();
    expect(find.byType(NetworkConnectionOverview), findsNothing);
    expect(
      tester
          .widget<SettingsGroupPage>(find.byType(SettingsGroupPage))
          .highlightId,
      'webviewCompatibility',
    );
    expect(find.text(l.webviewAdapter_title).hitTestable(), findsOneWidget);
  });

  testWidgets('常见问题先显示建议，再定位连接或高级设置', (tester) async {
    await _pumpSettings(tester);
    final l = tester.element(find.byType(NetworkSettingsPage)).l10n;
    for (final (problem, hint, setting, id) in [
      (
        l.networkSettings_unreachable,
        l.networkSettings_unreachableHelp,
        l.networkSettings_encryptedDns,
        'doh',
      ),
      (
        l.networkSettings_repeatedCheck,
        l.networkSettings_repeatedCheckHelp,
        l.webviewAdapter_title,
        'webviewCompatibility',
      ),
      (
        l.networkSettings_uploadFailed,
        l.networkSettings_uploadFailedHelp,
        l.networkSettings_forceDisableMultipart,
        'forceDisableMultipartUpload',
      ),
    ]) {
      await tester.tap(find.text(l.networkHub_toolsTitle));
      await tester.pumpAndSettle();
      await tester.tap(find.text(problem));
      await tester.pumpAndSettle();
      expect(find.text(hint), findsOneWidget);
      await tester.tap(find.text(setting).hitTestable());
      await tester.pumpAndSettle();
      expect(find.text(hint), findsNothing);
      expect(find.text(setting).hitTestable(), findsOneWidget);
      expect(
        tester
            .widget<SettingsGroupPage>(find.byType(SettingsGroupPage))
            .highlightId,
        id,
      );
    }
  });

  testWidgets('诊断工具可以直接进入 DNS 缓存', (tester) async {
    await _pumpSettings(tester);
    final l = tester.element(find.byType(NetworkSettingsPage)).l10n;
    await tester.tap(find.text(l.networkHub_toolsTitle));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.networkService_dnsCache));
    // DNS 缓存等待原生异步查询时有持续动画，这里只等待路由转场完成。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pump();
    expect(
      tester
          .widget<NetworkConnectionsPage>(find.byType(NetworkConnectionsPage))
          .initialTab,
      NetworkConnectionsTab.dns,
    );
    expect(
      tester
          .widget<FluxTabBar>(
            find.descendant(
              of: find.byType(NetworkConnectionsPage),
              matching: find.byType(FluxTabBar),
            ),
          )
          .controller!
          .index,
      NetworkConnectionsTab.dns.index,
    );
  });

  testWidgets('列表区分备用连接和已保存代理，DNS 与代理直接显示开关', (tester) async {
    final proxy = ProxySettingsService.instance;
    final original = proxy.current;
    addTearDown(() => proxy.notifier.value = original);
    proxy.notifier.value = const ProxySettings(
      enabled: true,
      protocol: UpstreamProxyProtocol.socks5,
      host: 'localhost',
      port: 1080,
    );
    await _pumpSettings(tester);
    final l = tester.element(find.byType(NetworkSettingsPage)).l10n;
    expect(
      find.text(
        '${l.networkStatus_dnsSystem} · ${l.networkStatus_systemNetwork}',
      ),
      findsOneWidget,
    );
    expect(find.text(l.networkSettings_connectionGroup), findsOneWidget);
    expect(find.text(l.networkStatus_fallbackScope), findsNothing);
    expect(find.textContaining('SOCKS5 · localhost:1080'), findsOneWidget);
    expect(find.byTooltip(l.networkStatus_restart), findsOneWidget);
    for (final (title, type) in [
      (l.networkSettings_encryptedDns, DohSettingsCard),
      (l.networkStatus_proxyApp, HttpProxyCard),
    ]) {
      final row = find.ancestor(
        of: find.text(title),
        matching: find.byType(FluxSwitchRow),
      );
      expect(
        find.ancestor(of: row, matching: find.byType(type)),
        findsOneWidget,
      );
      expect(tester.widget<FluxSwitchRow>(row).onChanged, isNotNull);
    }
    proxy.notifier.value = proxy.current.copyWith(enabled: false);
    await tester.pumpAndSettle();
    expect(find.text(l.httpProxy_server), findsOneWidget);
    expect(find.text(l.httpProxy_testAvailability), findsOneWidget);
  });

  testWidgets('首次启用代理直接填写服务器，取消不启用也不残留面板', (tester) async {
    final proxy = ProxySettingsService.instance;
    final original = proxy.current;
    addTearDown(() => proxy.notifier.value = original);
    proxy.notifier.value = const ProxySettings();
    await _pumpSettings(tester);
    final l = tester.element(find.byType(NetworkSettingsPage)).l10n;
    await tester.tap(find.text(l.networkStatus_proxyApp));
    await tester.pumpAndSettle();
    expect(find.text(l.httpProxy_configTitle), findsOneWidget);
    expect(find.byType(FluxAlertDialog), findsNothing);
    expect(find.byType(FluxSheetScaffold), findsNothing);
    expect(find.byType(FluxInlineEditActions), findsOneWidget);
    expect(proxy.current.enabled, isFalse);
    await tester.tap(find.text(l.common_cancel));
    await tester.pumpAndSettle();
    expect(proxy.current.enabled, isFalse);
    expect(find.text(l.httpProxy_server), findsNothing);
    expect(navigatorKey.currentState!.canPop(), isFalse);
  });

  testWidgets(
    '桌面代理整组编辑时，Esc 丢弃地址与认证草稿，不改当前代理',
    (tester) async {
      final proxy = ProxySettingsService.instance;
      final original = proxy.current;
      addTearDown(() => proxy.notifier.value = original);
      const saved = ProxySettings(host: 'proxy.example.com', port: 8080);
      proxy.notifier.value = saved;
      await _pumpSettings(tester, desktop: true);
      final l = tester.element(find.byType(HttpProxyCard)).l10n;
      await tester.tap(find.text(l.httpProxy_server));
      await tester.pumpAndSettle();
      expect(find.byType(FluxAlertDialog), findsNothing);
      final inputs = find.byType(EditableText);
      expect(inputs, findsNWidgets(2));
      await tester.enterText(inputs.first, 'changed.example.com');
      await tester.tap(find.text(l.httpProxy_requireAuth));
      await tester.pumpAndSettle();
      expect(inputs, findsNWidgets(4));
      await tester.enterText(inputs.last, 'draft');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(FluxInlineEditActions), findsNothing);
      expect(proxy.current, same(saved));
      expect(find.text(l.httpProxy_server), findsOneWidget);
      expect(navigatorKey.currentState!.canPop(), isFalse);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets(
    '桌面服务端 IP 清除只改草稿，取消保留原值',
    (tester) async {
      final network = NetworkSettingsService.instance;
      final original = network.current;
      addTearDown(() => network.notifier.value = original);
      const ip = '192.0.2.22';
      network.notifier.value = original.copyWith(serverIp: () => ip);
      await _pumpSettings(
        tester,
        desktop: true,
        page: const DohDetailSettingsPage(),
      );
      final l = tester.element(find.byType(DohDetailSettingsPage)).l10n;
      await tester.tap(find.text(l.dohDetail_serverIp));
      await tester.pumpAndSettle();
      expect(find.byType(FluxInlineTextEditor), findsOneWidget);
      expect(find.byType(FluxAlertDialog), findsNothing);
      await tester.tap(find.text(l.common_clear));
      await tester.pumpAndSettle();
      final editor = tester.widget<EditableText>(find.byType(EditableText));
      expect(editor.controller.text, isEmpty);
      await tester.tap(find.text(l.common_cancel));
      await tester.pumpAndSettle();
      expect(find.text(ip), findsOneWidget);
      expect(network.current.serverIp, ip);
    },
    variant: const TargetPlatformVariant({TargetPlatform.windows}),
  );

  testWidgets('DNS 缓存无记录时隐藏搜索，筛选无结果时允许清空并恢复记录', (tester) async {
    final core = _DnsCore();
    final service = NetworkSettingsService.forTesting(coreService: core);
    addTearDown(service.disposeForTesting);
    await _pumpSettings(tester, page: DohDetailSettingsPage(service: service));
    final l = tester.element(find.byType(DohDetailSettingsPage)).l10n;
    final open = find.byTooltip(l.dohDetail_viewDnsRecords);
    await tester.dragUntilVisible(
      open,
      find.byType(ListView).first,
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    await tester.tap(open);
    await tester.pumpAndSettle();
    final empty = find.widgetWithText(AppEmptyState, l.dohDetail_noDnsRecords);
    expect(
      tester.widget<AppEmptyState>(empty).layout,
      FluxEmptyStateLayout.standard,
    );
    final search = find.byWidgetPredicate(
      (widget) =>
          widget is FluxTextField &&
          widget.decoration?.hintText == l.dohDetail_searchHosts,
    );
    expect(search, findsNothing);
    navigatorKey.currentState!.pop();
    await tester.pumpAndSettle();

    core.records = const [
      NetCoreDnsRecord(
        host: 'example.org',
        kind: 'ip',
        values: ['192.0.2.1'],
        ttl: Duration(minutes: 1),
      ),
    ];
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(find.text('example.org'), findsOneWidget);
    expect(search, findsOneWidget);
    await tester.enterText(search, 'missing');
    await tester.pumpAndSettle();
    final noMatch = find.widgetWithText(
      AppEmptyState,
      l.dohDetail_hostsSearchEmpty,
    );
    expect(
      tester.widget<AppEmptyState>(noMatch).layout,
      FluxEmptyStateLayout.standard,
    );
    expect(find.text('example.org'), findsNothing);
    await tester.tap(
      find.descendant(of: search, matching: find.byType(FluxIconButton)),
    );
    await tester.pumpAndSettle();
    expect(noMatch, findsNothing);
    expect(find.text('example.org'), findsOneWidget);
  });

  testWidgets('移动端服务端 IP 保留单项弹框，自定义 DNS 同时编辑三个字段', (tester) async {
    await _pumpSettings(tester, page: const DohDetailSettingsPage());
    final l = tester.element(find.byType(DohDetailSettingsPage)).l10n;
    await tester.tap(find.text(l.dohDetail_serverIp));
    await tester.pumpAndSettle();
    expect(find.byType(FluxAlertDialog), findsOneWidget);
    expect(find.text(l.dohDetail_ipAddress), findsOneWidget);
    expect(find.byType(EditableText), findsOneWidget);
    await tester.tap(find.text(l.common_cancel));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.common_add));
    await tester.pumpAndSettle();
    final fields = find.descendant(
      of: find.byType(FluxAlertDialog),
      matching: find.byType(FluxTextField),
    );
    expect(fields, findsNWidgets(3));
    for (final field in tester.widgetList<FluxTextField>(fields)) {
      expect(field.decoration?.floatingLabelBehavior, FluxLabelBehavior.inside);
    }
    await tester.tap(find.text(l.common_cancel));
    await tester.pumpAndSettle();
    expect(find.byType(FluxAlertDialog), findsNothing);
  });

  testWidgets('代理地址和端口就地校验，纠正端口后保留其余草稿', (tester) async {
    final proxy = ProxySettingsService.instance;
    final original = proxy.current;
    addTearDown(() => proxy.notifier.value = original);
    proxy.notifier.value = const ProxySettings();
    await _pumpSettings(tester);
    final l = tester.element(find.byType(NetworkSettingsPage)).l10n;
    await tester.tap(find.text(l.networkStatus_proxyApp));
    await tester.pumpAndSettle();
    final port = find.byType(EditableText).last;
    await tester.enterText(port, '65536');
    await tester.tap(find.text(l.common_save));
    await tester.pumpAndSettle();
    expect(find.text(l.settings_requiredField), findsOneWidget);
    expect(find.text(l.httpProxy_portRange), findsOneWidget);
    await tester.enterText(port, '8080');
    await tester.pumpAndSettle();
    expect(find.text(l.httpProxy_portRange), findsNothing);
    expect(find.text(l.settings_requiredField), findsOneWidget);
    expect(tester.widget<EditableText>(port).controller.text, '8080');
    expect(proxy.current.hasServer, isFalse);
    await tester.tap(find.text(l.common_cancel));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('应用期间保留设置行与禁用的操作，隐藏未生效路径', (tester) async {
    final applying = NetworkSettingsService.instance.isApplying;
    final original = applying.value;
    addTearDown(() => applying.value = original);
    applying.value = true;
    await _pumpSettings(tester);
    final l = tester.element(find.byType(NetworkSettingsPage)).l10n;
    final banner = tester.widget<NetworkStatusBanner>(
      find.byType(NetworkStatusBanner),
    );
    expect(banner.title, l.networkStatus_applying);
    expect(banner.summary, isNull);
    for (final title in [
      l.networkSettings_encryptedDns,
      l.networkStatus_proxyApp,
      l.networkMap_title,
    ]) {
      expect(
        tester.getSemantics(find.text(title)),
        isSemantics(hasTapAction: false),
      );
    }
  });

  testWidgets('窄屏大字号保留请求失败与直接重启入口', (tester) async {
    var restarted = false;
    const failure = 'very-long-image-host.example.com 请求失败 · 12 次';
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 290,
          child: SingleChildScrollView(
            child: overview(
              failed: true,
              connectivity: failure,
              restart: () => restarted = true,
            ),
          ),
        ),
        dark: true,
        scale: 2,
      ),
    );
    expect(find.text(failure), findsOneWidget);
    await tester.tap(find.byTooltip('重启网络核心'));
    await tester.pumpAndSettle();
    expect(restarted, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('请求失败与核心运行分别展示，重启仍可直接使用', (tester) async {
    var restarted = false;
    await tester.pumpWidget(
      host(
        overview(
          connectivity: 'forum.test 请求失败 · 12 次',
          failed: true,
          restart: () => restarted = true,
        ),
      ),
    );
    expect(find.text('网络核心运行中'), findsOneWidget);
    expect(find.text('forum.test 请求失败 · 12 次'), findsOneWidget);
    await tester.tap(find.byTooltip('重启网络核心'));
    await tester.pumpAndSettle();
    expect(restarted, isTrue);
    expect(find.text('forum.test 请求失败 · 12 次'), findsOneWidget);
  });
  testWidgets('重启期间保持列表高度、禁止连点并在完成后恢复', (tester) async {
    final completion = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      host(
        SingleChildScrollView(
          child: overview(
            restart: () {
              calls++;
              return completion.future;
            },
          ),
        ),
      ),
    );
    final before = tester.getSize(find.byType(NetworkConnectionOverview));
    await tester.tap(find.byTooltip('重启网络核心'));
    await tester.pump();
    expect(find.text('正在重启网络核心…'), findsOneWidget);
    expect(tester.getSize(find.byType(NetworkConnectionOverview)), before);
    expect(find.text('域名解析').hitTestable(), findsNothing);
    await tester.tap(find.byTooltip('重启网络核心'));
    expect(calls, 1);
    completion.complete();
    await tester.pumpAndSettle();
    expect(find.text('域名解析').hitTestable(), findsOneWidget);
  });

  testWidgets('四个设置行都显示当前值并支持读屏操作和点击', (tester) async {
    final actions = <String>[];
    await tester.pumpWidget(
      host(
        overview(configure: actions.add, restart: () => actions.add('restart')),
      ),
    );
    expect(
      find.descendant(
        of: find.byType(FluxListGroup),
        matching: find.byType(SettingsActionTile),
      ),
      findsNWidgets(4),
    );
    for (final (name, title, value) in [
      ('core', '连接模板', '自动'),
      ('dns', '域名解析', '阿里云 · DoH'),
      ('outbound', '出口', '直连'),
      ('webview', '内置浏览器', '已关闭'),
    ]) {
      final row = find.byKey(ValueKey('network-detail-$name'));
      final label = find.descendant(of: row, matching: find.text(title));
      expect(
        find.descendant(of: row, matching: find.text(value)),
        findsOneWidget,
      );
      expect(tester.getSemantics(label), isSemantics(hasTapAction: true));
      await tester.tap(label);
      await tester.pump();
    }
    await tester.tap(find.byTooltip('重启网络核心'));
    expect(actions, ['core', 'dns', 'outbound', 'webview', 'restart']);
  });

  testWidgets('兼容分流与独立出口随快照更新', (tester) async {
    var compatibility = false;
    var viaCore = false;
    late StateSetter update;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, setState) {
            update = setState;
            return overview(compatibility: compatibility, viaCore: viaCore);
          },
        ),
      ),
    );
    expect(find.text('已关闭'), findsOneWidget);
    update(() => compatibility = true);
    await tester.pumpAndSettle();
    expect(find.text('系统网络'), findsOneWidget);
    update(() => viaCore = true);
    await tester.pumpAndSettle();
    expect(find.text('WebView 经核心'), findsOneWidget);
    expect(find.text('系统网络'), findsNothing);
  });

  testWidgets('设置应用中不展示未生效路径且禁用重启', (tester) async {
    await tester.pumpWidget(host(overview(phase: ConnectionPhase.applying)));
    expect(find.text('阿里云 · DoH'), findsNothing);
    expect(find.byType(SettingsActionTile), findsNothing);
    expect(
      tester
          .widget<FluxIconButton>(
            find.byWidgetPredicate(
              (w) => w is FluxIconButton && w.label == '重启网络核心',
            ),
          )
          .onPressed,
      isNull,
    );
  });

  testWidgets('备用连接与 WebView 核心出口独立展示', (tester) async {
    await tester.pumpWidget(
      host(
        overview(
          phase: ConnectionPhase.fallback,
          compatibility: true,
          viaCore: true,
        ),
      ),
    );
    expect(find.text('正在使用备用连接'), findsOneWidget);
    expect(find.text('系统网络'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('network-detail-webview')),
        matching: find.text('WebView 经核心 · 应用代理'),
      ),
      findsOneWidget,
    );
    expect(find.text('应急路径（Dart IO）'), findsOneWidget);
  });

  for (final size in [
    const Size(320, 820),
    const Size(375, 812),
    const Size(812, 375),
    const Size(768, 1024),
  ]) {
    for (final dark in [false, true]) {
      testWidgets('窄屏/横屏/平板大字体无溢出 $size dark=$dark', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          host(
            SingleChildScrollView(
              child: overview(
                compatibility: true,
                viaCore: true,
                connectivity: 'very-long-image-host.example.com 请求失败 · 12 次',
                failed: true,
              ),
            ),
            dark: dark,
            scale: 2,
          ),
        );
        await tester.pumpAndSettle();
        await tester.ensureVisible(
          find.byKey(const ValueKey('network-detail-webview')),
        );
        expect(tester.takeException(), isNull);
        expect(tester.binding.transientCallbackCount, 0);
      });
    }
  }
}
