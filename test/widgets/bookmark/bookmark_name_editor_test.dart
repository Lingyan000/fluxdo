import '../../helpers/flux_button_finder.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/slang/strings.g.dart';
import 'package:fluxdo/widgets/bookmark/bookmark_name_editor.dart';

void main() {
  testWidgets('带保存按钮模式下可以直接修改标签名并保存', (tester) async {
    final controller = TextEditingController(text: 'image');
    String? savedValue;
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: FluxScaffold(
            body: BookmarkNameEditor(
              controller: controller,
              suggestions: const ['image', 'icon', 'beta'],
              onSave: (value) async {
                savedValue = value;
              },
            ),
          ),
        ),
      ),
    );

    await tester.enterText(find.byType(FluxTextFormField), 'icon');
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();

    expect(savedValue, 'icon');
  });

  testWidgets('窄屏下保存按钮会移到输入框下方', (tester) async {
    final controller = TextEditingController(text: 'image');
    addTearDown(controller.dispose);
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.binding.setSurfaceSize(const Size(320, 640));

    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(
          locale: const Locale('zh'),
          supportedLocales: AppLocaleUtils.supportedLocales,
          home: FluxScaffold(
            body: BookmarkNameEditor(
              controller: controller,
              suggestions: const ['image', 'icon', 'beta'],
              onSave: (_) async {},
            ),
          ),
        ),
      ),
    );

    await tester.pumpAndSettle();

    final fieldTop = tester.getTopLeft(find.byType(FluxTextFormField)).dy;
    final saveTop = tester
        .getTopLeft(findFluxButton(FluxButtonVariant.filled, '保存'))
        .dy;

    expect(saveTop, greaterThan(fieldTop + 40));
    expect(tester.takeException(), isNull);
  });
}
