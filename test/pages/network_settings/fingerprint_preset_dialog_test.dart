import 'dart:convert';
import 'dart:io';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/pages/network_settings_page/widgets/engine_card.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/fingerprint_preset_dialog.dart';
import 'package:fluxdo/services/network/fingerprint/fingerprint_presets.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';

import 'ech_settings_card_test.dart' show host;

void main() {
  testWidgets('连接详情收到模板选择通知后立即更新，不保留旧档位', (tester) async {
    final settings = NetworkSettingsService.instance;
    final original = settings.current;
    addTearDown(() {
      settings.notifier.value = original;
    });
    settings.notifier.value = original.copyWith(fingerprintPreset: 'auto');
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          home: const FluxScaffold(
            body: SingleChildScrollView(child: EngineCard()),
          ),
        ),
      ),
    );
    final context = tester.element(find.byType(EngineCard));
    await tester.tap(find.text(context.l10n.networkMap_title));
    await tester.pumpAndSettle();
    final template = find.byKey(const ValueKey('network-detail-core'));
    Finder selected(String name) =>
        find.descendant(of: template, matching: find.text(name));
    expect(selected(context.l10n.fingerprintPreset_auto), findsOneWidget);
    settings.notifier.value = settings.current.copyWith(
      fingerprintPreset: 'android-chrome149',
    );
    await tester.pumpAndSettle();
    expect(selected('Android · Chrome 149'), findsOneWidget);
    expect(selected(context.l10n.fingerprintPreset_auto), findsNothing);
    settings.notifier.value = settings.current.copyWith(
      fingerprintPreset: 'auto',
    );
    await tester.pumpAndSettle();
    expect(selected(context.l10n.fingerprintPreset_auto), findsOneWidget);
    expect(selected('Android · Chrome 149'), findsNothing);
  });

  test('选项与原生模板清单一致，未知旧值回到自动，复制其他设置保留选择', () {
    final manifest = jsonDecode(
      File('core/net_core/presets/manifest.json').readAsStringSync(),
    ) as Map;
    expect(
      FingerprintPreset.values.map((p) => p.id).toSet(),
      (manifest['presets'] as List).map((p) => p['id']).toSet(),
    );
    expect(FingerprintPreset.normalize('missing'), FingerprintPreset.automatic);
    const settings = NetworkSettings(
      dohEnabled: false,
      selectedServerUrl: '',
      customServers: [],
      proxyPort: null,
      fingerprintPreset: 'ios-safari26',
    );
    expect(
      settings.copyWith(dohEnabled: true).fingerprintPreset,
      'ios-safari26',
    );
  });

  for (final size in [const Size(375, 812), const Size(812, 375)]) {
    for (final dark in [false, true]) {
      testWidgets('模板选择可滚动并返回精确 ID：$size dark=$dark', (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        String? result;
        await tester.pumpWidget(
          host(
            Builder(
              builder: (context) => FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () async {
                  result = await showInteractionDialog<String>(
                    context: context,
                    builder: (_) =>
                        const FingerprintPresetDialog(selected: 'auto'),
                  );
                },
                child: const Text('open'),
              ),
            ),
            dark: dark,
            scale: 2,
          ),
        );
        await tester.tap(find.text('open'));
        await tester.pumpAndSettle();
        final choices = tester.widgetList<FluxChoiceRow>(
          find.byType(FluxChoiceRow),
        );
        expect(choices.where((row) => row.selected), hasLength(1));
        expect(choices.first.selected, isTrue);
        await tester.ensureVisible(find.text('Windows'));
        await tester.tap(find.text('Windows'));
        await tester.pumpAndSettle();
        final last = find.text('Windows · Edge 154');
        await tester.ensureVisible(last);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await tester.tap(last);
        await tester.pumpAndSettle();
        expect(result, 'windows-edge154');
      });
    }
  }
  testWidgets('从指定档切回自动并返回 auto', (tester) async {
    String? result;
    await tester.pumpWidget(
      host(
        Builder(
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () async {
              result = await showInteractionDialog<String>(
                context: context,
                builder: (_) =>
                    const FingerprintPresetDialog(selected: 'ios-safari26'),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    final context = tester.element(find.byType(FingerprintPresetDialog));
    await tester.tap(find.text(context.l10n.fingerprintPreset_auto));
    await tester.pumpAndSettle();
    expect(result, 'auto');
  });
}
