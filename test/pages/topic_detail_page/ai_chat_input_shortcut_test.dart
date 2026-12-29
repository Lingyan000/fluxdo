import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/topic_detail_page/widgets/ai_chat_input.dart';

import '../../helpers/app_icon_finder.dart';

void main() {
  testWidgets('工具区展开时发送，生成期间拍照和相册同时禁用变淡，结束后恢复', (tester) async {
    final generating = ValueNotifier(false);
    addTearDown(generating.dispose);
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          home: FluxScaffold(
            body: ValueListenableBuilder<bool>(
              valueListenable: generating,
              builder: (_, busy, _) => AiChatInput(
                isGenerating: busy,
                onSend: (_, _) => generating.value = true,
                onStop: () => generating.value = false,
              ),
            ),
          ),
        ),
      ),
    );
    await tester.enterText(find.byType(FluxTextField), 'test');
    await tester.pump();
    await tester.tap(findAppIcon(AppIcons.add));
    await tester.pumpAndSettle();

    void expectTools({required bool enabled}) {
      for (final icon in [AppIcons.camera, AppIcons.gallery]) {
        final finder = findAppIcon(icon);
        final tool = find.ancestor(of: finder, matching: find.byType(FluxPressable));
        expect(tester.widget<FluxPressable>(tool).onTap != null, enabled);
        final color = FluxTheme.of(tester.element(finder)).colorScheme.onSurface;
        expect(
          tester.widget<AppIcon>(finder).color,
          enabled ? color : color.withValues(alpha: 0.4),
        );
      }
    }

    expectTools(enabled: true);
    await tester.tap(findAppIcon(AppIcons.up));
    await tester.pumpAndSettle();
    expectTools(enabled: false);
    generating.value = false;
    await tester.pumpAndSettle();
    expectTools(enabled: true);
  });

  testWidgets('AI 输入框聚焦时 Esc 只触发页内返回', (tester) async {
    var escapeCalls = 0;

    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: FluxScaffold(
            body: AiChatInput(
              isGenerating: false,
              onSend: (_, _) {},
              onStop: () {},
              onEscape: () => escapeCalls++,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(FluxTextField));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(escapeCalls, 1);
  });
}
