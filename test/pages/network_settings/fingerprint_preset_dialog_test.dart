import 'dart:convert';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/pages/network_settings_page/widgets/engine_card.dart';
import 'package:fluxdo/pages/network_settings_page/widgets/fingerprint_preset_dialog.dart';
import 'package:fluxdo/services/network/fingerprint/fingerprint_presets.dart';
import 'package:fluxdo/services/network/doh/network_settings_service.dart';

import 'ech_settings_card_test.dart' show host;

import '../../helpers/app_icon_finder.dart';

void main() {
  testWidgets('状态卡收到模板选择通知后立即重建，不保留旧档位', (tester) async {
    final settings = NetworkSettingsService.instance;
    final original = settings.current;
    addTearDown(() {
      settings.notifier.value = original;
    });
    settings.notifier.value = original.copyWith(fingerprintPreset: 'auto');
    await tester.pumpWidget(
      TranslationProvider(
        child: MaterialApp(
          navigatorKey: navigatorKey,
          home: const Scaffold(
            body: SingleChildScrollView(child: EngineCard()),
          ),
        ),
      ),
    );
    final context = tester.element(find.byType(EngineCard));
    expect(find.text(context.l10n.fingerprintPreset_auto), findsOneWidget);
    settings.notifier.value = settings.current.copyWith(
      fingerprintPreset: 'android-chrome149',
    );
    await tester.pumpAndSettle();
    expect(find.text('Android · Chrome 149'), findsOneWidget);
    expect(find.text(context.l10n.fingerprintPreset_auto), findsNothing);
    settings.notifier.value = settings.current.copyWith(
      fingerprintPreset: 'auto',
    );
    await tester.pumpAndSettle();
    expect(find.text(context.l10n.fingerprintPreset_auto), findsOneWidget);
    expect(find.text('Android · Chrome 149'), findsNothing);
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
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showDialog<String>(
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
        expect(findAppIcon(AppIcons.radioButton), findsOneWidget);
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
          builder: (context) => TextButton(
            onPressed: () async {
              result = await showDialog<String>(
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
