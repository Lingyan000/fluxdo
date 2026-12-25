import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/protocol_advanced_card.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/rate_limit_card.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/vpn_auto_toggle_card.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/webview_channel_card.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:fluxdo/services/network/request_scheduler_config.dart';
import 'package:fluxdo/services/network/vpn_auto_toggle_service.dart';
import 'package:fluxdo/services/network/webview/webview_adapter_settings_service.dart';
import 'package:fluxdo/widgets/settings/settings_list_style.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'ech_settings_card_test.dart' show host;

Future<SharedPreferences> _pump(WidgetTester tester, Widget child) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sharedPreferencesProvider.overrideWithValue(prefs)],
      child: host(SettingsListScope(showDescriptions: false, child: child)),
    ),
  );
  await tester.pumpAndSettle();
  return prefs;
}

void main() {
  testWidgets('临时兼容不会把保存的开关显示为开启，策略弹框不重复主站出口', (tester) async {
    final webview = WebViewAdapterSettingsService.instance;
    webview.resetForTest();
    addTearDown(webview.resetForTest);
    webview.enableSessionFallback();
    expect(webview.effectiveEnabled, isTrue);
    await _pump(tester, const WebViewCompatibilityTile());
    final l = tester.element(find.byType(WebViewCompatibilityTile)).l10n;
    expect(find.text(l.networkMap_bypassed), findsOneWidget);
    await tester.tap(find.text(l.webviewAdapter_title));
    await tester.pumpAndSettle();
    expect(find.text(l.webviewAdapter_siteTunnelTitle), findsNothing);
    expect(find.text(l.webviewAdapter_autoFallbackTitle), findsOneWidget);
  });

  testWidgets('VPN 判定方式整行可点击，关闭自动切换后收起', (tester) async {
    final service = VpnAutoToggleService.instance;
    final prefs = await _pump(tester, const VpnAutoToggleCard());
    service.initialize(prefs);
    addTearDown(() => service.enabledNotifier.value = false);
    await tester.pumpAndSettle();
    final l = tester.element(find.byType(VpnAutoToggleCard)).l10n;
    await tester.tap(find.text(l.vpnToggle_detectionMode));
    await tester.pumpAndSettle();
    expect(find.text(l.vpnToggle_detectionForceActive), findsOneWidget);
    await tester.tap(find.text(l.vpnToggle_detectionForceInactive));
    await tester.pumpAndSettle();
    expect(service.detectionMode, VpnDetectionMode.forceInactive);
    await tester.tap(find.text(l.vpnToggle_title));
    await tester.pumpAndSettle();
    expect(service.enabled, isFalse);
    expect(find.text(l.vpnToggle_detectionMode), findsNothing);
  });

  testWidgets('IP 协议精简模式只显示当前值，点击后才展开选项', (tester) async {
    final service = NetworkSettingsService.instance;
    final previous = service.current;
    addTearDown(() => service.notifier.value = previous);
    service.notifier.value = previous.copyWith(ipPreference: IpPreference.auto);
    await _pump(tester, const IpPreferenceCard());
    final l10n = tester.element(find.byType(IpPreferenceCard)).l10n;
    expect(find.text(l10n.networkSettings_ipAuto), findsOneWidget);
    expect(find.text(l10n.networkSettings_ipAutoDesc), findsNothing);
    expect(find.text(l10n.networkSettings_ipV4), findsNothing);
    expect(find.text(l10n.networkSettings_ipV6), findsNothing);

    await tester.tap(find.text(l10n.networkSettings_ipProtocol));
    await tester.pumpAndSettle();
    expect(find.text(l10n.networkSettings_ipV4), findsOneWidget);
    expect(find.text(l10n.networkSettings_ipV6), findsOneWidget);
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
    expect(
      find.text(l10n.networkSettings_rateLimitPresetBalanced),
      findsOneWidget,
    );
    expect(find.text(l10n.networkSettings_rateLimitPresetTurbo), findsNothing);
    expect(find.byType(Slider), findsNothing);
    await tap(title);
    await tap(find.text(l10n.networkSettings_rateLimitPresetTurbo));
    checkLimits(6, 15, 3);
    expect(find.byType(Slider), findsNothing);

    await tap(find.text(l10n.networkSettings_rateLimitPresetCustom));
    expect(find.byType(Slider), findsNWidgets(3));
    tester.widget<Slider>(find.byType(Slider).first).onChanged!(7);
    await tester.pumpAndSettle();
    checkLimits(7, 15, 3);
    Navigator.of(tester.element(find.byType(Slider).first)).pop();
    await tester.pumpAndSettle();
    expect(
      find.text(l10n.networkSettings_rateLimitPresetCustom),
      findsOneWidget,
    );
    expect(find.byType(Slider), findsNothing);

    await tap(title);
    expect(find.byType(Slider), findsNWidgets(3));
    tester.widget<Slider>(find.byType(Slider).first).onChanged!(6);
    await tester.pumpAndSettle();
    expect(find.byType(Slider), findsNWidgets(3));
    final reset = find.byTooltip(l10n.networkSettings_rateLimitReset);
    await tap(reset);
    await tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(TextButton),
      ),
    );
    checkLimits(6, 15, 3);
    await tap(reset);
    await tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      ),
    );
    checkLimits(3, 6, 3);
    expect(find.byType(Slider), findsNothing);
    expect(find.text(l10n.networkSettings_rateLimitResetDone), findsOneWidget);
  });
}
