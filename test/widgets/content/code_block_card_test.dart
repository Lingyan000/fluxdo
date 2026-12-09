import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/widgets/content/code_block_card.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:material_ui/material_ui.dart';

Widget _wrapApp(Widget child) {
  LocaleSettings.setLocaleRawSync('zh');
  return TranslationProvider(
    child: MaterialApp(
      theme: ThemeData(
        extensions: [AppColors.material(Brightness.light)],
      ),
      home: Scaffold(
        body: SingleChildScrollView(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: child,
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('代码卡片使用纯图标复制按钮并经 BlurReplaceSwitcher 切换已复制态', (
    tester,
  ) async {
    String? copiedText;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copiedText = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      );
    });

    const node = CodeBlockNode(
      id: 'code-1',
      code: 'void main() {\n  print("hi");\n}',
      language: 'dart',
    );

    await tester.pumpWidget(
      _wrapApp(
        CodeBlockCard(
          node: node,
          wrapSelectable: ({clipBoundsKey, required child}) => child,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 不再显示固定的英文 "Copy" / "Copied" 按钮文案
    expect(find.text('Copy'), findsNothing);
    expect(find.text('Copied'), findsNothing);
    expect(find.byIcon(AppIcons.copy), findsOneWidget);
    expect(find.byType(BlurReplaceSwitcher), findsWidgets);

    // 点击图标复制 → 切换为 check 图标，1.6s 后自动复位
    await tester.tap(find.byIcon(AppIcons.copy));
    await tester.pump();
    expect(copiedText, node.code);
    await tester.pump(const Duration(milliseconds: 260));
    expect(find.byIcon(AppIcons.check), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1700));
    await tester.pumpAndSettle();
    expect(find.byIcon(AppIcons.copy), findsOneWidget);
  });

  testWidgets('长代码块支持自动换行切换与展开/收起交互', (tester) async {
    final longCode = List.generate(
      40,
      (i) => 'final value$i = ${i * 2}; // line ${i + 1}',
    ).join('\n');
    final node = CodeBlockNode(id: 'code-2', code: longCode, language: 'dart');

    await tester.pumpWidget(
      _wrapApp(
        CodeBlockCard(
          node: node,
          wrapSelectable: ({clipBoundsKey, required child}) => child,
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 40 行超 400px 限高：显示行数提示、底部展开全部按钮与顶栏展开图标
    expect(find.text('40 行'), findsOneWidget);
    expect(find.text('展开全部'), findsOneWidget);
    expect(find.byIcon(Symbols.unfold_more_rounded), findsOneWidget);

    // 点击「展开全部」后底部遮罩消失、顶栏切为收起图标
    await tester.tap(find.text('展开全部'));
    await tester.pumpAndSettle();
    expect(find.text('展开全部'), findsNothing);
    expect(find.byIcon(Symbols.unfold_less_rounded), findsOneWidget);

    // 切换自动换行不崩溃且保持内容完整
    await tester.tap(find.byIcon(Symbols.wrap_text_rounded));
    await tester.pumpAndSettle();
    expect(find.byIcon(Symbols.wrap_text_rounded), findsOneWidget);
  });
}
