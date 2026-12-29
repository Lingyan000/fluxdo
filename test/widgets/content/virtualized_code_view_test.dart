import 'dart:typed_data';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/highlighter_service.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/widgets/content/code_block_card.dart';
import 'package:fluxdo/widgets/content/virtualized_code_view.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import '../../helpers/app_icon_finder.dart';

Widget _wrapApp(Widget child, {ScrollController? outerController}) {
  LocaleSettings.setLocaleRawSync('zh');
  return TranslationProvider(
    child: AppWindow(
      theme: FluxThemeData.standard(
        extensions: [AppColors.material(Brightness.light)],
      ),
      home: FluxScaffold(
        body: SingleChildScrollView(
          controller: outerController,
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
  group('CodeLineIndex', () {
    test('处理空文本、末尾换行与 CRLF 并精确映射偏移到行号', () {
      final empty = CodeLineIndex.build('');
      expect(empty.lineCount, 1);
      expect(empty.lineStarts, [0]);
      expect(empty.lineEnds, [0]);
      expect(empty.lineForOffset(0), 0);

      final trailing = CodeLineIndex.build('a\nb\n');
      expect(trailing.lineCount, 3);
      expect(trailing.lineStarts, [0, 2, 4]);
      expect(trailing.lineEnds, [1, 3, 4]);
      expect(trailing.lineForOffset(0), 0);
      expect(trailing.lineForOffset(1), 0);
      expect(trailing.lineForOffset(2), 1);
      expect(trailing.lineForOffset(4), 2);

      final crlf = CodeLineIndex.build('hello\r\nworld');
      expect(crlf.lineCount, 2);
      expect(crlf.lineStarts, [0, 7]);
      expect(crlf.lineEnds, [5, 12]);
      expect(crlf.lineForOffset(5), 0);
      expect(crlf.lineForOffset(6), 0);
      expect(crlf.lineForOffset(7), 1);
    });

    test('跨多行高亮区间索引在每一行都能命中首交 span', () {
      const code = '/* line0\nline1\nline2 */\nint x = 1;';
      final index = CodeLineIndex.build(code);
      // 跨 0..23 的多行注释 + 第 4 行的关键字 int [24, 3)
      final spans = Uint32List.fromList([
        0, 23, HighlightSlot.comment,
        24, 3, HighlightSlot.keyword,
      ]);
      final spanIndex = index.buildLineSpanIndex(spans);
      expect(spanIndex, [0, 0, 0, 3]);
    });

    test('从长代码中识别最宽候选行', () {
      final lines = List.generate(
        500,
        (i) => i == 321
            ? 'const veryLongLine = "${'x' * 180}";'
            : 'final v$i = $i;',
      );
      final index = CodeLineIndex.build(lines.join('\n'));
      expect(index.lineCount, 500);
      expect(index.widestLineCandidates.first, 321);
    });
  });

  group('VirtualizedCodeView 虚拟化与 BlockTextGeometry', () {
    testWidgets('1000 行代码在收起与展开态均仅按视口按需排版（非全量排版）', (
      tester,
    ) async {
      final outerController = ScrollController();
      addTearDown(outerController.dispose);

      final code = List.generate(
        1000,
        (i) => 'final item$i = computeValue($i, "row_$i");',
      ).join('\n');
      final node = CodeBlockNode(id: 'big-1', code: code, language: 'text');

      await tester.pumpWidget(
        _wrapApp(
          CodeBlockCard(
            node: node,
            wrapSelectable: ({clipBoundsKey, required child}) => child,
          ),
          outerController: outerController,
        ),
      );
      await tester.pumpAndSettle();

      final codeFinder = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_VirtualizedCodeLeaf',
      );
      expect(codeFinder, findsOneWidget);

      final collapsedRender = tester.renderObject<RenderVirtualizedCode>(
        codeFinder,
      );
      expect(collapsedRender.plainText, code);
      // 1000 行代码在 400px 视口内：仅排版候选宽行 + 视口可见行 + 缓冲，远小于 1000
      final initialLayouts = collapsedRender.totalLineLayoutsForTesting;
      expect(initialLayouts, greaterThan(0));
      expect(initialLayouts, lessThan(80));
      expect(collapsedRender.cachedLineCountForTesting, lessThanOrEqualTo(160));

      // 盒内纵向拖动（从可视卡片中心起手，而非 19500px 全高子节点的中心）：
      // 按需排版新进入视口的行，缓存仍受上限约束
      await tester.drag(find.byType(CodeBlockCard), const Offset(0, -1200));
      await tester.pump();
      expect(
        collapsedRender.totalLineLayoutsForTesting,
        greaterThan(initialLayouts),
      );
      expect(collapsedRender.totalLineLayoutsForTesting, lessThan(180));
      expect(collapsedRender.cachedLineCountForTesting, lessThanOrEqualTo(160));

      // 展开到全高（~19500px）并随外层列表滚动，依然按外层视口虚拟化
      await tester.tap(find.text('展开全部'));
      await tester.pumpAndSettle();
      final expandedRender = tester.renderObject<RenderVirtualizedCode>(
        codeFinder,
      );
      final expandedInitialLayouts = expandedRender.totalLineLayoutsForTesting;
      expect(expandedInitialLayouts, greaterThan(0));
      expect(expandedInitialLayouts, lessThan(100));

      outerController.jumpTo(5000);
      await tester.pump();
      expect(
        expandedRender.totalLineLayoutsForTesting,
        greaterThan(expandedInitialLayouts),
      );
      expect(expandedRender.totalLineLayoutsForTesting, lessThan(220));
      expect(expandedRender.cachedLineCountForTesting, lessThanOrEqualTo(160));
    });

    testWidgets('BlockTextGeometry 坐标映射、选词与 1000 行全选盒保持 O(可见行)', (
      tester,
    ) async {
      final code = List.generate(
        1000,
        (i) => 'const alpha_$i = ${i + 1};',
      ).join('\n');
      final node = CodeBlockNode(id: 'big-2', code: code, language: 'text');

      await tester.pumpWidget(
        _wrapApp(
          CodeBlockCard(
            node: node,
            wrapSelectable: ({clipBoundsKey, required child}) => child,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final codeFinder = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_VirtualizedCodeLeaf',
      );
      final renderCode = tester.renderObject<RenderVirtualizedCode>(codeFinder);

      // 首行坐标命中
      final pos0 = renderCode.getPositionForOffset(const Offset(2, 4));
      expect(pos0.offset, inInclusiveRange(0, 5));

      // 选词边界（"const"）
      final word = renderCode.getWordBoundary(const TextPosition(offset: 2));
      expect(code.substring(word.start, word.end), 'const');

      // 光标矩形非空且高度为行高
      final caret = renderCode.caretRectAt(6);
      expect(caret.height, greaterThan(0));
      expect(caret.top, 0);

      // 1000 行全选：只返回首行 + 可见缓冲行 + 末行，不触发 1000 行全量排版
      final beforeSelLayouts = renderCode.totalLineLayoutsForTesting;
      final boxes = renderCode.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: code.length),
      );
      expect(boxes, isNotEmpty);
      expect(boxes.first.top, closeTo(0, 0.1));
      expect(boxes.last.bottom, closeTo(renderCode.size.height, 1.0));
      expect(boxes.length, lessThan(120));
      expect(
        renderCode.totalLineLayoutsForTesting - beforeSelLayouts,
        lessThan(80),
      );
    });

    testWidgets('接入 FluxdoRender 选区后可正常发现 BlockTextGeometry 并按行号展示', (
      tester,
    ) async {
      const sample = 'fn main() {\n    println!("hello");\n}';
      final html = '<pre><code class="lang-rust">$sample</code></pre>';

      await tester.pumpWidget(
        _wrapApp(
          FluxdoRender(
            cookedHtml: html,
            codeBlockCardBuilder: (ctx, node, wrapSelectable, highlighter) =>
                CodeBlockCard(node: node, wrapSelectable: wrapSelectable),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(VirtualizedCodeView), findsOneWidget);
      expect(find.byType(VirtualizedLineNumberGutter), findsOneWidget);
      expect(find.text('3 行'), findsOneWidget);
    });

    testWidgets('开启与关闭自动换行均保留行号栏，且切回非换行后数字立即绘制无需滚动', (
      tester,
    ) async {
      final code = List.generate(
        60,
        (i) => i == 0
            ? 'const veryLongLine = "${'abcdef0123456789' * 14}";'
            : 'final item$i = $i;',
      ).join('\n');
      final node = CodeBlockNode(id: 'wrap-1', code: code, language: 'text');

      await tester.pumpWidget(
        _wrapApp(
          CodeBlockCard(
            node: node,
            wrapSelectable: ({clipBoundsKey, required child}) => child,
          ),
        ),
      );
      await tester.pumpAndSettle();

      final gutterFinder = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_VirtualizedLineNumberLeaf',
      );
      final codeFinder = find.byWidgetPredicate(
        (w) => w.runtimeType.toString() == '_VirtualizedCodeLeaf',
      );

      expect(gutterFinder, findsOneWidget);
      final gutterBefore = tester
          .renderObject<RenderVirtualizedLineNumberGutter>(gutterFinder);
      final codeBefore = tester.renderObject<RenderVirtualizedCode>(codeFinder);
      final unwrappedHeight = codeBefore.size.height;
      expect(gutterBefore.lastPaintedLineCountForTesting, greaterThan(0));

      // 开启自动换行：行号栏不消失、数字正常绘制，且折行后内容总高度大于非换行高度
      await tester.tap(findAppIcon(AppIcons.wrapText));
      await tester.pumpAndSettle();
      expect(find.byType(VirtualizedLineNumberGutter), findsOneWidget);
      final gutterWrapped = tester
          .renderObject<RenderVirtualizedLineNumberGutter>(gutterFinder);
      final codeWrapped = tester.renderObject<RenderVirtualizedCode>(
        codeFinder,
      );
      expect(gutterWrapped.lastPaintedLineCountForTesting, greaterThan(0));
      expect(codeWrapped.size.height, greaterThan(unwrappedHeight));

      // 自动换行下第一行跨多视觉行，选区盒也返回多视觉行矩形
      final firstLineEnd = code.indexOf('\n');
      final wrapBoxes = codeWrapped.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: firstLineEnd),
      );
      expect(wrapBoxes.length, greaterThan(1));

      // 关闭自动换行：无需滚动，行号数字当帧立即恢复绘制且无 ScrollController 异常
      await tester.tap(findAppIcon(AppIcons.wrapText));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final gutterRestored = tester
          .renderObject<RenderVirtualizedLineNumberGutter>(gutterFinder);
      expect(gutterRestored.lastPaintedLineCountForTesting, greaterThan(0));
    });
  });
}
