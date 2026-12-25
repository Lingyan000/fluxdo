import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/network_connection_overview.dart';
import 'package:fluxdo/widgets/settings/settings_list_style.dart';

import 'ech_settings_card_test.dart' show host;

Widget overview({
  ConnectionPhase phase = ConnectionPhase.running,
  bool compatibility = false,
  bool viaCore = false,
  FutureOr<void> Function()? restart,
  ValueChanged<String>? configure,
  String? connectivity,
  String? highlight,
  Widget? siteTunnelTile,
  bool failed = false,
}) => NetworkConnectionOverview(
  phase: phase,
  engine: phase == ConnectionPhase.fallback ? '应急路径（Dart IO）' : '网络核心',
  connectivitySummary: connectivity,
  connectivityFailed: failed,
  highlightedNodeId: highlight,
  siteTunnelTile: siteTunnelTile,
  proxyLabel: 'SOCKS5',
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

void main() {
  testWidgets('普通列表显示真实出口与代理配置，点击状态卡可往返拓扑', (tester) async {
    final actions = <String>[];
    await tester.pumpWidget(
      host(
        SettingsListScope(
          showDescriptions: false,
          child: overview(
            configure: actions.add,
            siteTunnelTile: const Text('WebView 主站共用出口'),
          ),
        ),
      ),
    );
    expect(find.text('阿里云 · DoH · 直连'), findsOneWidget);
    expect(find.text('连接设置'), findsOneWidget);
    expect(find.text('SOCKS5'), findsOneWidget);
    expect(find.text('WebView 主站共用出口'), findsOneWidget);
    expect(find.text('连接模板'), findsNothing);
    await tester.tap(find.text('DNS 与加密'));
    await tester.tap(find.text('应用代理'));
    expect(actions, ['dns', 'outbound']);
    await tester.tap(find.text('网络核心运行中'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('network-map-core')), findsOneWidget);
    expect(find.byTooltip('重启网络核心'), findsOneWidget);
    await tester.tap(find.byTooltip('切换普通展示'));
    await tester.pumpAndSettle();
    expect(find.text('阿里云 · DoH · 直连'), findsOneWidget);
  });

  testWidgets('搜索即使在手动收起拓扑后也能定位新节点', (tester) async {
    Widget page(String node) => host(
      SettingsListScope(
        showDescriptions: false,
        child: overview(highlight: node),
      ),
    );
    await tester.pumpWidget(page('dns'));
    await tester.tap(find.byTooltip('切换普通展示'));
    await tester.pumpAndSettle();
    expect(find.text('DNS 与加密'), findsOneWidget);
    await tester.pumpWidget(page('webview'));
    expect(find.byKey(const ValueKey('network-map-webview')), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('窄屏大字号保留请求失败与直接重启入口', (tester) async {
    var restarted = false;
    const failure = 'very-long-image-host.example.com 请求失败 · 12 次';
    await tester.pumpWidget(
      host(
        SizedBox(
          width: 290,
          child: SingleChildScrollView(
            child: SettingsListScope(
              showDescriptions: false,
              child: overview(
                failed: true,
                connectivity: failure,
                restart: () => restarted = true,
              ),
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
    await tester.tap(find.byTooltip('切换普通展示'));
    await tester.pumpAndSettle();
    expect(find.text('forum.test 请求失败 · 12 次'), findsOneWidget);
  });
  testWidgets('重启期间保持图形高度、禁止连点并在完成后恢复', (tester) async {
    final completion = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      host(
        overview(
          restart: () {
            calls++;
            return completion.future;
          },
        ),
      ),
    );
    final before = tester.getSize(find.byType(NetworkConnectionOverview));
    await tester.tap(find.byTooltip('重启网络核心'));
    await tester.pump();
    expect(find.text('正在重启网络核心…'), findsOneWidget);
    expect(tester.getSize(find.byType(NetworkConnectionOverview)), before);
    await tester.tap(find.byTooltip('重启网络核心'));
    expect(calls, 1);
    completion.complete();
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('network-map-core')), findsOneWidget);
  });

  testWidgets('可切回普通列表且两种展示共用配置入口', (tester) async {
    final actions = <String>[];
    await tester.pumpWidget(host(overview(configure: actions.add)));
    await tester.tap(find.byTooltip('切换普通展示'));
    await tester.pumpAndSettle();
    final l10n = tester.element(find.byType(NetworkConnectionOverview)).l10n;
    for (final title in [
      l10n.networkSettings_dnsTitle,
      l10n.networkStatus_proxyApp,
      'WebView',
      l10n.networkStatus_template,
    ]) {
      expect(
        tester.getSemantics(find.text(title)),
        isSemantics(hasTapAction: true),
      );
    }
    await tester.tap(find.text(l10n.networkSettings_dnsTitle));
    expect(actions, ['dns']);
    await tester.tap(find.byTooltip('切换图形展示'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('network-map-core')), findsOneWidget);
  });

  testWidgets('四个图节点可点击且有辅助功能动作，重启直接可用', (tester) async {
    final actions = <String>[];
    final semantics = tester.ensureSemantics();

    await tester.pumpWidget(
      host(
        overview(configure: actions.add, restart: () => actions.add('restart')),
      ),
    );
    for (final name in ['core', 'dns', 'outbound', 'webview']) {
      await tester.tap(find.byKey(ValueKey('network-map-$name')));
      await tester.pump();
    }
    await tester.tap(find.byTooltip('重启网络核心'));
    expect(actions, ['core', 'dns', 'outbound', 'webview', 'restart']);
    expect(find.bySemanticsLabel('网络核心，自动'), findsOneWidget);
    expect(find.text('DNS / ECH'), findsOneWidget);
    semantics.dispose();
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
    expect(find.byKey(const ValueKey('network-map-dns')), findsNothing);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (w) => w is IconButton && w.tooltip == '重启网络核心',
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
    expect(find.text('应用代理'), findsNothing);
    expect(find.text('论坛'), findsNothing);
    expect(find.text('CDN 图片'), findsNothing);
    expect(find.text('应急路径（Dart IO）'), findsOneWidget);
  });

  for (final size in [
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
          find.byKey(const ValueKey('network-map-outbound')),
        );
        expect(tester.takeException(), isNull);
        expect(tester.binding.transientCallbackCount, 0);
      });
    }
  }
}
