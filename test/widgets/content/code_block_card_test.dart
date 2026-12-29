import 'dart:typed_data';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/highlighter_service.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/utils/fluxdo_render_callbacks.dart';
import 'package:fluxdo/widgets/content/code_block_card.dart';
import 'package:fluxdo/widgets/content/virtualized_code_view.dart';
import 'package:fluxdo_render/fluxdo_render.dart';

import '../../helpers/app_icon_finder.dart';

Widget _wrapApp(Widget child) {
  LocaleSettings.setLocaleRawSync('zh');
  return TranslationProvider(
    child: AppWindow(
      theme: FluxThemeData.standard(
        extensions: [AppColors.material(Brightness.light)],
      ),
      home: FluxScaffold(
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
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('代码正文和行号使用 FiraCode，块内不叠加外间距', (tester) async {
    await tester.pumpWidget(
      _wrapApp(
        FluxdoRenderCallbacks.generic(heroTagNamespace: 'code-test').render(
          cookedHtml: '<pre><code>line one\nline two</code></pre>',
        ),
      ),
    );
    await tester.pumpAndSettle();

    final code = tester.widget<VirtualizedCodeView>(
      find.byType(VirtualizedCodeView),
    );
    final gutter = tester.widget<VirtualizedLineNumberGutter>(
      find.byType(VirtualizedLineNumberGutter),
    );
    expect(code.baseStyle.fontFamily, 'FiraCode');
    expect(gutter.textStyle.fontFamily, 'FiraCode');
    expect(code.baseStyle.fontVariations, isNull);
    expect(gutter.textStyle.fontVariations, isNull);

    final card = find.byType(CodeBlockCard);
    final surface = find
        .descendant(of: card, matching: find.byType(ClipRSuperellipse))
        .first;
    // 描边占 1dp，代码卡片边缘没有额外外间距。
    expect(tester.getRect(surface), tester.getRect(card).deflate(1));
  });

  test('代码高亮粗体槽位沿用标准粗体字重，不注入额外 fontVariations', () {
    final syntax = AppColors.material(Brightness.light).syntax;
    const baseStyle = TextStyle(
      fontFamily: 'FiraCode',
      fontSize: 13,
      height: 1.5,
    );

    const code = '# Title\n**bold** plain';
    final spans = Uint32List.fromList([
      0, 7, HighlightSlot.section,
      8, 8, HighlightSlot.strong,
    ]);
    final root = HighlighterService.instance.spansToTextSpan(
      code,
      spans,
      syntax: syntax,
      baseStyle: baseStyle,
    );
    final children = root.children!.cast<TextSpan>();
    final sectionSpan = children.firstWhere((s) => s.text == '# Title');
    final strongSpan = children.firstWhere((s) => s.text == '**bold**');
    expect(sectionSpan.style?.fontWeight, FontWeight.bold);
    expect(sectionSpan.style?.fontVariations, isNull);
    expect(strongSpan.style?.fontWeight, FontWeight.bold);
    expect(strongSpan.style?.fontVariations, isNull);
  });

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
    expect(findAppIcon(AppIcons.copy), findsOneWidget);
    expect(find.byType(BlurReplaceSwitcher), findsWidgets);

    // 点击图标复制 → 切换为 check 图标，1.6s 后自动复位
    await tester.tap(findAppIcon(AppIcons.copy));
    await tester.pump();
    expect(copiedText, node.code);
    await tester.pump(const Duration(milliseconds: 260));
    expect(findAppIcon(AppIcons.check), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 1700));
    await tester.pumpAndSettle();
    expect(findAppIcon(AppIcons.copy), findsOneWidget);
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
    expect(findAppIcon(AppIcons.unfold), findsOneWidget);

    // 点击「展开全部」后底部遮罩消失、顶栏切为收起图标
    await tester.tap(find.text('展开全部'));
    await tester.pumpAndSettle();
    expect(find.text('展开全部'), findsNothing);
    expect(findAppIcon(AppIcons.fold), findsOneWidget);

    // 切换自动换行不崩溃且保持内容完整
    await tester.tap(findAppIcon(AppIcons.wrapText));
    await tester.pumpAndSettle();
    expect(findAppIcon(AppIcons.wrapText), findsOneWidget);
  });
}
