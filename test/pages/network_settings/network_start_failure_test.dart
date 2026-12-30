// 使用本机核心和回环监听验证设置页，未指定测试库时跳过。
@TestOn('mac-os || linux || windows')
library;

import 'dart:io';

import 'package:common_ui/common_ui.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/engine_card.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/services/network/doh/network_settings_service.dart';
import 'package:fluxdo/services/network/vpn_auto_toggle_service.dart';
import 'package:fluxdo/services/windows_webview_environment_service.dart';
import 'package:fluxdo_webview/fluxdo_webview.dart' show WebViewEnvironment;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final skip = (Platform.environment['FLUXDO_TEST_CORE'] ?? '').isEmpty;
  const limit = Duration(seconds: 10);
  late NetworkSettingsService settings;
  late SharedPreferences prefs;
  late ServerSocket busy;
  late int port;

  // 在真实事件循环中创建控制队列，避免由 widget 测试的虚拟时钟持有待完成的任务。
  setUp(() async {
    if (skip) return;
    settings = NetworkSettingsService.instance;
    busy = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    port = busy.port;
    SharedPreferences.setMockInitialValues({
      'doh_proxy_port': port,
      // 只测试恢复开关，不配置外部代理地址，避免触发真实证书安装流程。
      'vpn_suppressed_proxy': true,
      'http_proxy_enabled': false,
      NetworkSettingsService.fingerprintPresetKey: 'android-chrome149',
    });
    prefs = await SharedPreferences.getInstance();
    // 已创建的 WebView2 只能使用原端口，冲突时仍需显示错误并允许重试。
    final environment = WindowsWebViewEnvironmentService.instance;
    environment.resetForTesting();
    addTearDown(environment.resetForTesting);
    environment.debugForceSupportedForTesting = true;
    environment.debugUserDataFolderOverride = () async => 'C:/fake/webview2';
    environment.debugCreateEnvironmentOverride = (_) async =>
        WebViewEnvironment();
    await environment.setProxy('http://127.0.0.1:$port');
    expect(environment.activeLocalProxyPort, port);
    await settings
        .initialize(prefs, deferWebViewEnvironmentStart: true)
        .timeout(limit);
  });

  tearDown(() async {
    if (skip) return;
    await busy.close();
    await settings.coreService.stop().timeout(limit);
    await settings.coreService.detachControlHost().timeout(limit);
  });

  testWidgets('启动错误详情区分 WebView 固定端口冲突和指纹设置失败，修正后清除提示', (tester) async {
    final core = settings.coreService;
    Future<void> applySettings() => settings
        .flushPendingProxySync(deferWebViewEnvironment: true)
        .timeout(limit);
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
    await tester.pumpAndSettle();
    final l10n = tester.element(find.byType(EngineCard)).l10n;
    VoidCallback retryAction() => tester
        .widget<FluxButton>(find.widgetWithText(FluxButton, l10n.common_retry))
        .onPressed!;

    Future<String> openDetails() async {
      final details = find.text(l10n.common_details);
      await tester.ensureVisible(details);
      await tester.tap(details);
      await tester.pumpAndSettle();
      final text = tester
          .widget<FluxSelectableText>(find.byType(FluxSelectableText))
          .data!;
      await tester.tap(find.text(l10n.common_close));
      await tester.pumpAndSettle();
      return text;
    }

    expect(find.text(l10n.networkStatus_startFailed), findsOneWidget);
    expect(retryAction(), settings.restartProxy);
    final portDetails = await openDetails();
    expect(portDetails, contains(l10n.networkStatus_startPortInUse));
    expect(portDetails, contains(l10n.networkStatus_startRetry));
    expect(portDetails, contains('listener / portInUse'));
    final vpn = VpnAutoToggleService.instance;
    vpn.debugWindowsVpnActiveOverride = () async => false;
    addTearDown(() => vpn.debugWindowsVpnActiveOverride = null);
    await tester.runAsync(() async {
      await settings.setServerIp('127.0.0.1');
      await applySettings();
      await prefs.reload();
      expect(prefs.containsKey('doh_server_ip'), isFalse);
      vpn.initialize(prefs);
      await vpn.syncInitialState(const [
        ConnectivityResult.wifi,
      ], deferWebViewEnvironment: true);
      expect(vpn.isProxySuppressed, isTrue);
    });
    await tester.pumpAndSettle();
    final retry = retryAction();
    expect(retry, vpn.retrySwitch);
    await tester.runAsync(() async {
      await busy.close();
      final environment = WindowsWebViewEnvironmentService.instance;
      environment.beginStartupProxyDecision();
      try {
        // 在真实事件循环中调用按钮绑定的异步操作，等待原生控制队列完成。
        await (retry as Future<void> Function())().timeout(limit);
      } finally {
        environment.completeStartupProxyDecision();
      }
      await prefs.reload();
      expect(prefs.getBool('http_proxy_enabled'), isTrue);
      expect(prefs.containsKey('vpn_suppressed_proxy'), isFalse);
      expect(prefs.containsKey('doh_server_ip'), isFalse);
      await applySettings();
      await prefs.reload();
      expect(prefs.getString('doh_server_ip'), '127.0.0.1');
    });
    await tester.pumpAndSettle();
    expect(core.port, port);
    expect(find.text(l10n.networkStatus_startFailed), findsNothing);
    expect(find.text(l10n.common_details), findsNothing);

    // 模拟宿主选择了本机核心没有收录的预设，详情不回显配置中的原始值。
    settings.notifier.value = settings.current.copyWith(
      fingerprintPreset: 'private-missing-preset',
    );
    await tester.runAsync(() async {
      await settings.setServerIp(null);
      await applySettings();
      await prefs.reload();
      expect(prefs.getString('doh_server_ip'), '127.0.0.1');
      expect(
        prefs.getString(NetworkSettingsService.fingerprintPresetKey),
        'android-chrome149',
      );
    });
    await tester.pumpAndSettle();
    expect(core.port, port);
    expect(find.text(l10n.networkStatus_reconfigureFailed), findsOneWidget);
    expect(retryAction(), settings.restartProxy);
    final presetDetails = await openDetails();
    expect(presetDetails, contains(l10n.networkStatus_startUnknownPreset));
    expect(presetDetails, isNot(contains('private-missing-preset')));
    expect(presetDetails, isNot(contains(l10n.networkStatus_startRetry)));
  }, skip: skip);
}
