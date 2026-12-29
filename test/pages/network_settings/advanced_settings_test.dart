import '../../helpers/flux_button_finder.dart';

import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/network_settings_page/network_settings_page.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/protocol_advanced_card.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/rate_limit_card.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/vpn_auto_toggle_card.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/webview_channel_card.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:fluxdo/services/network/request_scheduler_config.dart';
import 'package:fluxdo/services/network/system_proxy_service.dart';
import 'package:fluxdo/services/network/vpn_auto_toggle_service.dart';
import 'package:fluxdo/services/network/webview/webview_adapter_settings_service.dart';
import 'package:fluxdo/widgets/settings/settings_tiles.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ech_settings_card_test.dart' show host;

Future<SharedPreferences> _pump(WidgetTester tester, Widget child) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: host(child),
    ),
  );
  await tester.pumpAndSettle();
  return prefs;
}

void main() {
  testWidgets('兼容策略可直接切换，临时回退不改变保存的开关', (tester) async {
    final webview = WebViewAdapterSettingsService.instance;
    webview.resetForTest();
    addTearDown(webview.resetForTest);
    final settings = NetworkSettingsService.instance;
    final original = settings.current;
    addTearDown(() => settings.notifier.value = original);
    settings.notifier.value = original.copyWith(dohEnabled: false);
    final prefs = await _pump(tester, const NetworkSettingsPage());
    await webview.initialize(prefs);
    webview.enableSessionFallback();
    await tester.pumpAndSettle();
    final l = tester.element(find.byType(NetworkSettingsPage)).l10n;
    expect(webview.effectiveEnabled, isTrue);
    final help = find.byWidgetPredicate(
      (w) =>
          w is SettingsHelpAction &&
          w.title == l.networkHub_webviewChannelGroup,
    );
    await tester.dragUntilVisible(
      help,
      find.byType(ListView).first,
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    expect(find.text(l.webviewAdapter_disabledDesc), findsNothing);
    expect(find.text(l.webviewAdapter_autoFallbackDesc), findsNothing);
    final rows = find.descendant(
      of: find.byType(WebViewCompatibilityTile),
      matching: find.byType(SettingsSwitchTile),
    );
    expect(rows, findsNWidgets(2));
    expect(tester.widget<SettingsSwitchTile>(rows.first).value, isFalse);

    await tester.tap(help);
    await tester.pumpAndSettle();
    final description = find.text(l.webviewAdapter_autoFallbackDesc);
    expect(description, findsOneWidget);
    expect(webview.autoFallbackEnabled, isFalse);
    Navigator.of(tester.element(description)).pop();
    await tester.pumpAndSettle();

    await tester.tap(find.text(l.webviewAdapter_title));
    await tester.pumpAndSettle();
    expect(webview.enabled, isTrue);
    expect(tester.widget<SettingsSwitchTile>(rows.first).value, isTrue);
    expect(webview.autoFallbackEnabled, isFalse);
    await tester.tap(find.text(l.webviewAdapter_autoFallbackTitle));
    await tester.pumpAndSettle();
    expect(webview.autoFallbackEnabled, isTrue);
    expect(tester.widget<SettingsSwitchTile>(rows.last).value, isTrue);
  });

  testWidgets('连接设置仅显示平台适用的浏览器开关，应用期间禁用', (tester) async {
    final applying = NetworkSettingsService.instance.isApplying;
    final original = applying.value;
    addTearDown(() => applying.value = original);
    applying.value = false;
    await _pump(tester, const NetworkSettingsPage());
    final l = tester.element(find.byType(NetworkSettingsPage)).l10n;
    // 浏览器组可能在列表预加载范围外，先滚动到目标项挂载。
    await tester.dragUntilVisible(
      find.text(l.webviewAdapter_title),
      find.byType(ListView).first,
      const Offset(0, -180),
    );
    await tester.pumpAndSettle();
    final tunnel = NetworkSettingsService.supportsWebViewSiteTunnel;
    expect(
      find.text(l.webviewAdapter_siteTunnelTitle),
      tunnel ? findsOneWidget : findsNothing,
    );
    expect(find.text(l.webviewAdapter_title).hitTestable(), findsOneWidget);
    expect(find.text(l.webviewAdapter_autoFallbackTitle), findsOneWidget);
    final rows = find.descendant(
      of: find.byWidgetPredicate(
        (w) => w is WebViewCompatibilityTile || w is WebViewSiteTunnelTile,
      ),
      matching: find.byType(SettingsSwitchTile),
    );
    expect(rows, findsNWidgets(tunnel ? 3 : 2));
    for (final busy in [true, false]) {
      applying.value = busy;
      await tester.pumpAndSettle();
      expect(rows, findsNWidgets(tunnel ? 3 : 2));
      for (final row in tester.widgetList<SettingsSwitchTile>(rows)) {
        expect(row.onChanged, busy ? isNull : isNotNull);
      }
    }
  });

  testWidgets('临时兼容说明共用出口暂停，退出后提示消失，已保存的选择保持不变', (tester) async {
    final settings = NetworkSettingsService.instance;
    final original = settings.current;
    final webview = WebViewAdapterSettingsService.instance;
    webview.resetForTest();
    addTearDown(webview.resetForTest);
    addTearDown(() => settings.notifier.value = original);
    settings.notifier.value = original.copyWith(webViewSiteTunnelEnabled: true);
    await _pump(tester, const WebViewSiteTunnelTile());
    final l = tester.element(find.byType(WebViewSiteTunnelTile)).l10n;
    final row = find.byType(SettingsSwitchTile);
    expect(find.text(l.webviewAdapter_siteTunnelPaused), findsNothing);
    webview.enableSessionFallback();
    await tester.pumpAndSettle();
    expect(find.text(l.webviewAdapter_siteTunnelPaused), findsOneWidget);
    expect(tester.widget<SettingsSwitchTile>(row).value, isTrue);
    webview.disableSessionFallback();
    await tester.pumpAndSettle();
    expect(find.text(l.webviewAdapter_siteTunnelPaused), findsNothing);
    expect(tester.widget<SettingsSwitchTile>(row).value, isTrue);
  });

  testWidgets('VPN 判定方式点行选择，点帮助查看规则，关闭自动切换后收起', (tester) async {
    final service = VpnAutoToggleService.instance;
    final prefs = await _pump(tester, const VpnAutoToggleCard());
    service.initialize(prefs);
    addTearDown(() => service.enabledNotifier.value = false);
    // Windows 切换判定方式会启动系统代理轮询。
    addTearDown(SystemProxyService.instance.resetForTest);
    await tester.pumpAndSettle();
    final l = tester.element(find.byType(VpnAutoToggleCard)).l10n;
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is FluxDropdown &&
            widget.value == VpnDetectionMode.automatic,
      ),
      findsOneWidget,
    );
    expect(find.text(l.vpnToggle_detectionAutomaticDesc), findsNothing);
    await tester.tap(find.byType(FluxIconButton));
    await tester.pumpAndSettle();
    expect(find.text(l.vpnToggle_detectionAutomaticDesc), findsOneWidget);
    expect(find.text(l.vpnToggle_detectionForceInactiveDesc), findsOneWidget);
    Navigator.of(tester.element(find.text(l.vpnToggle_detectionAutomaticDesc)))
        .pop();
    await tester.pumpAndSettle();
    expect(service.detectionMode, VpnDetectionMode.automatic);
    await tester.tap(find.text(l.vpnToggle_detectionMode));
    await tester.pumpAndSettle();
    expect(find.text(l.vpnToggle_detectionForceActive), findsOneWidget);
    expect(find.text(l.vpnToggle_detectionAutomaticDesc), findsNothing);
    expect(find.text(l.vpnToggle_detectionForceInactiveDesc), findsNothing);
    await tester.tap(find.text(l.vpnToggle_detectionForceInactive));
    await tester.pumpAndSettle();
    expect(service.detectionMode, VpnDetectionMode.forceInactive);
    expect(find.text(l.vpnToggle_detectionForceInactive), findsOneWidget);
    expect(find.text(l.vpnToggle_detectionForceInactiveDesc), findsNothing);
    expect(find.text(l.vpnToggle_disconnected), findsOneWidget);
    await tester.tap(find.text(l.networkSettings_vpnHint));
    await tester.pumpAndSettle();
    expect(service.enabled, isFalse);
    expect(find.text(l.vpnToggle_disconnected), findsNothing);
    expect(find.text(l.vpnToggle_detectionMode), findsNothing);
  });

  testWidgets('VPN 连接时只显示实际暂停的服务，恢复标记变化后立即刷新', (tester) async {
    final service = VpnAutoToggleService.instance;
    final prefs = await _pump(tester, const VpnAutoToggleCard());
    service.initialize(prefs);
    service.vpnActiveNotifier.value = true;
    addTearDown(() {
      service.vpnActiveNotifier.value = false;
      service.enabledNotifier.value = false;
    });
    await tester.pumpAndSettle();
    final l = tester.element(find.byType(VpnAutoToggleCard)).l10n;
    expect(find.text(l.vpnToggle_connected), findsOneWidget);
    await prefs.setBool(NetworkSettingsService.vpnRestoreDohKey, true);
    service.suppressionNotifier.value++;
    await tester.pump();
    expect(
      find.text(
        '${l.vpnToggle_connected} · ${l.networkSettings_vpnPaused('DoH')}',
      ),
      findsOneWidget,
    );
    await prefs.remove(NetworkSettingsService.vpnRestoreDohKey);
    service.suppressionNotifier.value++;
    await tester.pump();
    expect(find.text(l.vpnToggle_connected), findsOneWidget);
  });

  testWidgets('IP 协议菜单只显示名称，点帮助可查看各项规则', (tester) async {
    final service = NetworkSettingsService.instance;
    final previous = service.current;
    addTearDown(() => service.notifier.value = previous);
    service.notifier.value = previous.copyWith(ipPreference: IpPreference.auto);
    await _pump(tester, const IpPreferenceCard());
    final l10n = tester.element(find.byType(IpPreferenceCard)).l10n;
    expect(find.text(l10n.networkSettings_ipAuto), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is FluxDropdown && widget.value == IpPreference.auto,
      ),
      findsOneWidget,
    );
    expect(find.text(l10n.networkSettings_ipAutoDesc), findsNothing);
    expect(find.text(l10n.networkSettings_ipV4), findsNothing);
    expect(find.text(l10n.networkSettings_ipV6), findsNothing);

    await tester.tap(find.byType(FluxIconButton));
    await tester.pumpAndSettle();
    expect(find.text(l10n.networkSettings_ipAutoDesc), findsOneWidget);
    expect(find.text(l10n.networkSettings_ipV4Desc), findsOneWidget);
    expect(find.text(l10n.networkSettings_ipV6Desc), findsOneWidget);
    Navigator.of(tester.element(find.text(l10n.networkSettings_ipAutoDesc)))
        .pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.networkSettings_ipProtocol));
    await tester.pumpAndSettle();
    expect(find.text(l10n.networkSettings_ipV4), findsOneWidget);
    expect(find.text(l10n.networkSettings_ipV6), findsOneWidget);
    expect(find.text(l10n.networkSettings_ipAutoDesc), findsNothing);
    expect(find.text(l10n.networkSettings_ipV4Desc), findsNothing);
    expect(find.text(l10n.networkSettings_ipV6Desc), findsNothing);
    await tester.tap(find.text(l10n.networkSettings_ipAuto).last);
    await tester.pumpAndSettle();
    expect(find.text(l10n.networkSettings_ipV4), findsNothing);
    expect(service.current.ipPreference, IpPreference.auto);
  });

  testWidgets('限流二级页切换预设、微调与恢复默认均同步摘要和调度器', (tester) async {
    final initial = (
      RequestSchedulerConfig.maxConcurrent,
      RequestSchedulerConfig.maxPerWindow,
      RequestSchedulerConfig.windowSeconds,
    );
    addTearDown(() {
      RequestSchedulerConfig.maxConcurrent = initial.$1;
      RequestSchedulerConfig.maxPerWindow = initial.$2;
      RequestSchedulerConfig.windowSeconds = initial.$3;
    });
    final prefs = await _pump(tester, const RateLimitCard());
    final l10n = tester.element(find.byType(RateLimitCard)).l10n;
    Future<void> tap(Finder item) async {
      await tester.tap(item);
      await tester.pumpAndSettle();
    }

    void checkLimits(int concurrent, int perWindow, int seconds) {
      expect(
        (
          prefs.getInt('pref_max_concurrent'),
          prefs.getInt('pref_max_per_window'),
          prefs.getInt('pref_window_seconds'),
        ),
        (concurrent, perWindow, seconds),
      );
      expect(
        (
          RequestSchedulerConfig.maxConcurrent,
          RequestSchedulerConfig.maxPerWindow,
          RequestSchedulerConfig.windowSeconds,
        ),
        (concurrent, perWindow, seconds),
      );
    }

    final title = find.text(l10n.networkSettings_rateLimitTitle);
    final sliders = find.byType(FluxSlider);
    final concurrent = find.semantics.byLabel(
      l10n.networkSettings_maxConcurrent,
    );
    expect(
      find.text(l10n.networkSettings_rateLimitPresetBalanced),
      findsOneWidget,
    );
    expect(find.text(l10n.networkSettings_rateLimitPresetTurbo), findsNothing);
    expect(sliders, findsNothing);
    await tap(title);
    await tap(find.text(l10n.networkSettings_rateLimitPresetTurbo));
    checkLimits(6, 15, 3);
    expect(sliders, findsNothing);

    await tap(find.text(l10n.networkSettings_rateLimitPresetCustom));
    expect(sliders, findsNWidgets(3));
    tester.semantics.increase(concurrent);
    await tester.pumpAndSettle();
    checkLimits(7, 15, 3);
    Navigator.of(tester.element(sliders.first)).pop();
    await tester.pumpAndSettle();
    expect(
      find.text(l10n.networkSettings_rateLimitPresetCustom),
      findsOneWidget,
    );
    expect(sliders, findsNothing);

    await tap(title);
    expect(sliders, findsNWidgets(3));
    tester.semantics.decrease(concurrent);
    await tester.pumpAndSettle();
    expect(sliders, findsNWidgets(3));
    final reset = find.byTooltip(l10n.networkSettings_rateLimitReset);
    await tap(reset);
    await tap(
      find.descendant(
        of: find.byType(FluxAlertDialog),
        matching: findFluxButton(FluxButtonVariant.plain),
      ),
    );
    checkLimits(6, 15, 3);
    await tap(reset);
    await tap(
      find.descendant(
        of: find.byType(FluxAlertDialog),
        matching: findFluxButton(FluxButtonVariant.filled),
      ),
    );
    checkLimits(3, 6, 3);
    expect(sliders, findsNothing);
    expect(find.text(l10n.networkSettings_rateLimitResetDone), findsOneWidget);
  });
}
