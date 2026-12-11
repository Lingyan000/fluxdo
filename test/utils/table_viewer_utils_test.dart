import 'package:flutter/painting.dart' show TextAlign;
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/utils/table_viewer_utils.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show ParagraphNode, TableCellData, TextRun;

void main() {
  group('tryParseSortableNumber & compareTableCellValues', () {
    test('识别正负号、千分位、货币、百分比与数量级单位', () {
      expect(tryParseSortableNumber('+50'), 50);
      expect(tryParseSortableNumber('-3.5'), -3.5);
      expect(tryParseSortableNumber('1,234.5'), 1234.5);
      expect(tryParseSortableNumber('¥9.9'), 9.9);
      expect(tryParseSortableNumber('50%'), 50);
      expect(tryParseSortableNumber('128K'), 128000);
      expect(tryParseSortableNumber('2.5GB'), 2.5e9);
      expect(tryParseSortableNumber('1.2万'), 12000);
      expect(tryParseSortableNumber('2025-01-01'), isNull);
      expect(tryParseSortableNumber('v1.2.3'), isNull);
    });

    test('数值排序与空值恒排末尾', () {
      expect(compareTableCellValues('9', '10', ascending: true), lessThan(0));
      expect(
        compareTableCellValues('128K', '1M', ascending: true),
        lessThan(0),
      );
      expect(
        compareTableCellValues('128K', '1M', ascending: false),
        greaterThan(0),
      );
      // 空单元格无论升序还是降序都排在非空之后
      expect(compareTableCellValues('', '1', ascending: true), greaterThan(0));
      expect(compareTableCellValues('', '1', ascending: false), greaterThan(0));
      expect(compareTableCellValues('1', '', ascending: false), lessThan(0));
    });
  });

  group('filterAndSortTableRows', () {
    TableCellData cell(String text) => TableCellData(
      children: [ParagraphNode(id: text, inlines: [TextRun(text)])],
    );

    final entries = buildTableRowEntries([
      [cell('Beta'), cell('+10'), cell('备注 B')],
      [cell('Alpha'), cell('+50'), cell('备注 A')],
      [cell('Gamma'), cell(''), cell('备注 C')],
      [cell('Delta'), cell('+2'), cell('备注 D')],
    ], 3);

    test('搜索过滤不区分大小写且命中任意列', () {
      final result = filterAndSortTableRows(
        entries,
        query: 'alpha',
        sortColumn: null,
        sortDirection: TableSortDirection.none,
      );
      expect(result.map((e) => e.textAt(0)).toList(), ['Alpha']);
    });

    test('按数值列降序排且空值垫底', () {
      final result = filterAndSortTableRows(
        entries,
        query: '',
        sortColumn: 1,
        sortDirection: TableSortDirection.descending,
      );
      expect(
        result.map((e) => e.textAt(0)).toList(),
        ['Alpha', 'Beta', 'Delta', 'Gamma'],
      );
    });
  });

  group('表格导出', () {
    test('Markdown 导出保留对齐方式并转义竖线与换行', () {
      final md = exportTableAsMarkdown(
        columnCount: 3,
        headerTexts: const ['名称', '分值', '说明'],
        bodyTexts: const [
          ['A|B', '100', '第一行\n第二行'],
        ],
        columnAligns: const [TextAlign.left, TextAlign.right, TextAlign.center],
      );
      expect(
        md,
        '| 名称 | 分值 | 说明 |\n'
        '| :--- | ---: | :---: |\n'
        r'| A\|B | 100 | 第一行<br>第二行 |',
      );
    });

    test('CSV 按 RFC 4180 正确转义逗号、引号与换行', () {
      final csv = exportTableAsCsv(
        columnCount: 2,
        headerTexts: const ['键', '值'],
        bodyTexts: const [
          ['a,b', 'say "hi"\nnow'],
        ],
      );
      expect(csv, '键,值\n"a,b","say ""hi""\nnow"');
    });

    test('TSV 用制表符分隔并清理内嵌换行和制表符', () {
      final tsv = exportTableAsTsv(
        columnCount: 2,
        headerTexts: const ['键', '值'],
        bodyTexts: const [
          ['k1', 'line1\nline2\tok'],
        ],
      );
      expect(tsv, '键\t值\nk1\tline1 line2 ok');
    });
  });

  group('computeNumericColumnStats & formatCompactTableNumber', () {
    TableCellData cell(String text) => TableCellData(
      children: [ParagraphNode(id: text, inlines: [TextRun(text)])],
    );

    test('数值列正确统计计数、合计、均值与最值，纯文本列返回 null', () {
      final entries = buildTableRowEntries([
        [cell('A'), cell('+10')],
        [cell('B'), cell('+50')],
        [cell('C'), cell('')],
        [cell('D'), cell('+30')],
      ], 2);

      expect(computeNumericColumnStats(entries, 0), isNull);
      final stats = computeNumericColumnStats(entries, 1);
      expect(stats, isNotNull);
      expect(stats!.count, 3);
      expect(stats.sum, 90);
      expect(stats.average, 30);
      expect(stats.min, 10);
      expect(stats.max, 50);
      expect(formatCompactTableNumber(stats.sum), '90');
      expect(formatCompactTableNumber(12500), '12.5K');
      expect(formatCompactTableNumber(3.14159), '3.14');
    });
  });
}
