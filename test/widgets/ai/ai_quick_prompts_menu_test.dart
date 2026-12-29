import 'dart:async';

import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kSecondaryMouseButton;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/widgets/ai/ai_quick_prompts_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _builtIn = PromptPreset(
  id: 'built-in',
  type: PromptType.text,
  name: '提炼观点',
  iconRaw: 'auto_awesome_outlined',
  promptTemplate: '用三句话概括主要观点',
  builtIn: true,
);

const _custom = PromptPreset(
  id: 'custom',
  type: PromptType.text,
  name: '润色回复',
  iconRaw: 'brush_outlined',
  promptTemplate: '保留原意，改写以下回复',
  dimensions: [
    PromptDimension(
      id: 'tone',
      label: '语气',
      options: [
        DimensionOption(value: 'warm', label: '友好', promptFragment: '语气友好'),
      ],
    ),
  ],
);

typedef _Pick = (String, Map<String, String>?);

Future<({ProviderContainer container, List<_Pick> picks})> _openSheet(
  WidgetTester tester, {
  Size size = const Size(390, 844),
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  await PromptPresetStorage(prefs)
      .save(customizations: const [], userPresets: const [_custom]);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPreferencesProvider.overrideWithValue(prefs),
        aiSharedPreferencesProvider.overrideWithValue(prefs),
        builtInPresetsProvider.overrideWithValue(const [_builtIn]),
      ],
      child: TranslationProvider(
        child: AppWindow(
          navigatorKey: navigatorKey,
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: const FluxScaffold(body: SizedBox.shrink()),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  final context = tester.element(find.byType(FluxScaffold));
  final container = ProviderScope.containerOf(context, listen: false);
  final picks = <_Pick>[];
  unawaited(
    showAiQuickPromptsSheet(
      context: context,
      type: PromptType.text,
      onPick: (preset, options) => picks.add((preset.id, options)),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.text(S.current.ai_quickPromptsTitle), findsOneWidget);
  return (container: container, picks: picks);
}

Future<void> _tapText(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

Future<void> _preview(WidgetTester tester, PromptPreset preset) async {
  expect(find.text(preset.promptTemplate), findsNothing);
  await tester.longPress(find.text(preset.name));
  await tester.pumpAndSettle();
  expect(find.text(preset.promptTemplate), findsOneWidget);
}

Future<void> _pickPreview(WidgetTester tester, PromptPreset preset) async {
  await _preview(tester, preset);
  // 预览卡片由浮层统一接收点击，卡片内的文字不参与命中测试。
  await tester.tapAt(tester.getCenter(find.byType(FluxContextMenuCard)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('内置预设长按可置顶和隐藏，行尾图钉可独立取消置顶', (tester) async {
    final (:container, :picks) = await _openSheet(tester);
    final s = S.current;
    PromptPreset current() => container
        .read(promptPresetListProvider)
        .singleWhere((p) => p.id == _builtIn.id);

    await _preview(tester, _builtIn);
    expect(find.text(s.ai_quickPromptsHide), findsOneWidget);
    expect(find.text(s.common_edit), findsNothing);
    expect(find.text(s.ai_quickPromptsDelete), findsNothing);
    await _tapText(tester, s.ai_quickPromptsPin);
    expect(find.text(_builtIn.promptTemplate), findsNothing);
    expect(find.text(s.ai_quickPromptsTitle), findsOneWidget);
    expect(current().pinned, isTrue);

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is FluxIconButton && w.label == s.ai_quickPromptsUnpin,
      ),
    );
    await tester.pumpAndSettle();
    expect(current().pinned, isFalse);
    await _preview(tester, _builtIn);
    await _tapText(tester, s.ai_quickPromptsHide);
    expect(current().hidden, isTrue);
    expect(find.text(_builtIn.name), findsNothing);
    expect(find.text(_custom.name), findsOneWidget);
    expect(picks, isEmpty);
  });

  testWidgets('自建预设删除需要确认，取消保留，确认只删除目标预设', (tester) async {
    final (:container, :picks) = await _openSheet(tester);
    final s = S.current;
    for (final confirm in [false, true]) {
      await _preview(tester, _custom);
      expect(find.text(s.ai_quickPromptsHide), findsNothing);
      expect(find.text(s.common_edit), findsOneWidget);
      await _tapText(tester, s.ai_quickPromptsDelete);
      expect(find.text(_custom.promptTemplate), findsNothing);
      expect(
        find.text(s.ai_quickPromptsDeleteConfirm(_custom.name)),
        findsOneWidget,
      );
      expect(container.read(promptPresetListProvider), hasLength(2));
      await _tapText(
        tester,
        confirm ? s.ai_quickPromptsDelete : s.common_cancel,
      );
      expect(find.text(_custom.name), confirm ? findsNothing : findsOneWidget);
      expect(find.text(_builtIn.name), findsOneWidget);
    }
    expect(container.read(promptPresetListProvider).single.id, _builtIn.id);
    expect(picks, isEmpty);
  });

  testWidgets('宽屏右键预览可用 Esc 单独关闭，再次右键可编辑自建预设', (tester) async {
    final host = await _openSheet(tester, size: const Size(1280, 800));
    Future<void> rightClick() async {
      await tester.tap(
        find.text(_custom.name),
        kind: PointerDeviceKind.mouse,
        buttons: kSecondaryMouseButton,
      );
      await tester.pumpAndSettle();
      expect(find.text(_custom.promptTemplate), findsOneWidget);
    }

    await rightClick();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text(_custom.promptTemplate), findsNothing);
    expect(find.text(S.current.ai_quickPromptsTitle), findsOneWidget);
    await rightClick();
    await _tapText(tester, S.current.common_edit);
    final page = tester.widget<PromptPresetEditPage>(
      find.byType(PromptPresetEditPage),
    );
    expect(page.preset?.id, _custom.id);
    expect(host.picks, isEmpty);
  });

  for (final preview in [false, true]) {
    testWidgets('点击${preview ? '预览' : '预设行'}直接选择无维度预设，仅触发一次', (tester) async {
      final host = await _openSheet(tester);
      if (preview) {
        await _pickPreview(tester, _builtIn);
      } else {
        await _tapText(tester, _builtIn.name);
      }
      expect(host.picks, [(_builtIn.id, null)]);
      expect(find.text(S.current.ai_quickPromptsTitle), findsNothing);
      expect(find.text(_builtIn.promptTemplate), findsNothing);
    });
  }

  testWidgets('点击有维度的预览先配置选项，确认后再选择', (tester) async {
    final host = await _openSheet(tester);
    await _pickPreview(tester, _custom);
    expect(find.text(S.current.ai_quickPromptsTitle), findsNothing);
    expect(find.text(_custom.promptTemplate), findsNothing);
    expect(host.picks, isEmpty);
    await _tapText(tester, '友好');
    await _tapText(tester, S.current.common_confirm);
    expect(host.picks.single.$1, _custom.id);
    expect(host.picks.single.$2, {'tone': 'warm'});
  });
}
