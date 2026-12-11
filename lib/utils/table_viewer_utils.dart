import 'package:flutter/painting.dart' show TextAlign;
import 'package:fluxdo_render/fluxdo_render.dart'
    show TableCellData, TableNode, extractTableCellPlainText;

/// 全屏表格列排序方向。
enum TableSortDirection { none, ascending, descending }

/// 全屏表格中一行数据的轻量快照（缓存纯文本供搜索、排序与导出复用）。
class TableRowEntry {
  const TableRowEntry({
    required this.originalIndex,
    required this.cells,
    required this.plainTexts,
  });

  final int originalIndex;
  final List<TableCellData> cells;
  final List<String> plainTexts;

  String textAt(int col) =>
      col >= 0 && col < plainTexts.length ? plainTexts[col] : '';
}

/// 从 [TableNode] 提取各数据行纯文本快照。
List<TableRowEntry> buildTableRowEntries(
  List<List<TableCellData>> rows,
  int columnCount,
) {
  return List<TableRowEntry>.generate(rows.length, (i) {
    final row = rows[i];
    final texts = List<String>.generate(
      columnCount,
      (col) => col < row.length ? extractTableCellPlainText(row[col]) : '',
      growable: false,
    );
    return TableRowEntry(originalIndex: i, cells: row, plainTexts: texts);
  }, growable: false);
}

/// 按关键词过滤并对指定列进行稳定排序。
///
/// 搜索不区分大小写，任意单元格包含关键词即保留该行；
/// 排序优先识别带符号/货币/百分比/数量级后缀的数值，其余回退字典序，空值恒排末尾。
List<TableRowEntry> filterAndSortTableRows(
  List<TableRowEntry> entries, {
  required String query,
  required int? sortColumn,
  required TableSortDirection sortDirection,
}) {
  final normalizedQuery = query.trim().toLowerCase();
  final filtered = normalizedQuery.isEmpty
      ? List<TableRowEntry>.of(entries)
      : [
          for (final entry in entries)
            if (entry.plainTexts.any(
              (text) => text.toLowerCase().contains(normalizedQuery),
            ))
              entry,
        ];

  if (sortColumn == null || sortDirection == TableSortDirection.none) {
    return filtered;
  }

  final ascending = sortDirection == TableSortDirection.ascending;
  filtered.sort((a, b) {
    final cmp = compareTableCellValues(
      a.textAt(sortColumn),
      b.textAt(sortColumn),
      ascending: ascending,
    );
    return cmp != 0 ? cmp : a.originalIndex.compareTo(b.originalIndex);
  });
  return filtered;
}

/// 智能比较两个表格单元格文本值。
///
/// - 空单元格在升序和降序下都排在末尾；
/// - 两者都可解析为数值时按数值大小比较；
/// - 否则按不区分大小写的字典序比较。
int compareTableCellValues(String a, String b, {required bool ascending}) {
  final ta = a.trim();
  final tb = b.trim();
  if (ta.isEmpty && tb.isEmpty) return 0;
  if (ta.isEmpty) return 1;
  if (tb.isEmpty) return -1;

  final na = tryParseSortableNumber(ta);
  final nb = tryParseSortableNumber(tb);
  final int rawCmp;
  if (na != null && nb != null) {
    rawCmp = na.compareTo(nb);
  } else {
    rawCmp = ta.toLowerCase().compareTo(tb.toLowerCase());
  }
  return ascending ? rawCmp : -rawCmp;
}

final RegExp _kSortableNumberRe = RegExp(
  r'^[¥$€£￥]?\s*([+-]?\d[\d,]*(?:\.\d+)?)\s*(%|k|m|g|t|kb|mb|gb|tb|万|亿)?$',
  caseSensitive: false,
);

/// 尝试将单元格文本解析为可排序数值。
///
/// 支持 `+50`、`-3.5`、`1,234`、`50%`、`¥9.9`、`128K`、`2.5GB`、`1.2万` 等常见写法；
/// 日期（`2025-01-01`）、版本号（`v1.2.3`）等不会误判为数值。
double? tryParseSortableNumber(String raw) {
  final trimmed = raw.trim();
  if (trimmed.isEmpty) return null;
  final match = _kSortableNumberRe.firstMatch(trimmed);
  if (match == null) return null;

  final numPart = match.group(1)!.replaceAll(',', '');
  final value = double.tryParse(numPart);
  if (value == null) return null;

  final unit = match.group(2)?.toLowerCase();
  final multiplier = switch (unit) {
    'k' || 'kb' => 1e3,
    'm' || 'mb' => 1e6,
    'g' || 'gb' => 1e9,
    't' || 'tb' => 1e12,
    '万' => 1e4,
    '亿' => 1e8,
    _ => 1.0,
  };
  return value * multiplier;
}

/// 数值列自动汇总统计结果。
class TableColumnStats {
  const TableColumnStats({
    required this.count,
    required this.sum,
    required this.average,
    required this.min,
    required this.max,
  });

  final int count;
  final double sum;
  final double average;
  final double min;
  final double max;
}

/// 统计指定列在当前可见数据行中的数值分布。
///
/// 至少存在 2 个可解析数值时返回统计结果，纯文本列或单值列返回 null。
TableColumnStats? computeNumericColumnStats(
  List<TableRowEntry> entries,
  int col,
) {
  var count = 0;
  var sum = 0.0;
  var minVal = double.infinity;
  var maxVal = double.negativeInfinity;

  for (final entry in entries) {
    final v = tryParseSortableNumber(entry.textAt(col));
    if (v == null || !v.isFinite) continue;
    count++;
    sum += v;
    if (v < minVal) minVal = v;
    if (v > maxVal) maxVal = v;
  }

  if (count < 2) return null;
  return TableColumnStats(
    count: count,
    sum: sum,
    average: sum / count,
    min: minVal,
    max: maxVal,
  );
}

/// 格式化统计数值（自动去多余 `.0`，大数以紧凑 K/M/B 显示）。
String formatCompactTableNumber(double value) {
  if (!value.isFinite) return '—';
  final abs = value.abs();
  String trim(double v, int decimals) {
    final s = v.toStringAsFixed(decimals);
    if (!s.contains('.')) return s;
    return s.replaceFirst(RegExp(r'\.?0+$'), '');
  }

  if (abs >= 1e9) return '${trim(value / 1e9, 2)}B';
  if (abs >= 1e6) return '${trim(value / 1e6, 2)}M';
  if (abs >= 1e4) return '${trim(value / 1e3, 2)}K';
  if ((value - value.roundToDouble()).abs() < 1e-9) {
    return value.round().toString();
  }
  return trim(value, 2);
}

/// 将表格导出为 Markdown 表格文本，保留表头与列对齐方式。
String exportTableAsMarkdown({
  required int columnCount,
  required List<String>? headerTexts,
  required List<List<String>> bodyTexts,
  List<TextAlign?>? columnAligns,
}) {
  if (columnCount <= 0) return '';

  String escapeCell(String text) => text
      .replaceAll('\r\n', '\n')
      .replaceAll('\r', '\n')
      .replaceAll('|', r'\|')
      .replaceAll('\n', '<br>');

  String formatRow(List<String> row) {
    final cells = List<String>.generate(
      columnCount,
      (col) => col < row.length ? escapeCell(row[col]) : '',
    );
    return '| ${cells.join(' | ')} |';
  }

  final lines = <String>[];
  final effectiveHeader =
      headerTexts ?? List<String>.filled(columnCount, '', growable: false);
  lines.add(formatRow(effectiveHeader));

  final separators = List<String>.generate(columnCount, (col) {
    final align =
        columnAligns != null && col < columnAligns.length ? columnAligns[col] : null;
    return switch (align) {
      TextAlign.center => ':---:',
      TextAlign.right || TextAlign.end => '---:',
      TextAlign.left || TextAlign.start => ':---',
      _ => '---',
    };
  });
  lines.add('| ${separators.join(' | ')} |');

  for (final row in bodyTexts) {
    lines.add(formatRow(row));
  }
  return lines.join('\n');
}

/// 将表格导出为 RFC 4180 CSV 文本。
String exportTableAsCsv({
  required int columnCount,
  required List<String>? headerTexts,
  required List<List<String>> bodyTexts,
}) {
  if (columnCount <= 0) return '';

  String escapeCsv(String text) {
    final normalized = text.replaceAll('\r\n', '\n').replaceAll('\r', '\n');
    final needsQuote =
        normalized.contains(',') ||
        normalized.contains('"') ||
        normalized.contains('\n');
    if (!needsQuote) return normalized;
    return '"${normalized.replaceAll('"', '""')}"';
  }

  final rows = <List<String>>[
    ?headerTexts,
    ...bodyTexts,
  ];
  return rows
      .map(
        (row) => List<String>.generate(
          columnCount,
          (col) => col < row.length ? escapeCsv(row[col]) : '',
        ).join(','),
      )
      .join('\n');
}

/// 将表格导出为制表符分隔（TSV）文本，便于直接粘贴至电子表格。
String exportTableAsTsv({
  required int columnCount,
  required List<String>? headerTexts,
  required List<List<String>> bodyTexts,
}) {
  if (columnCount <= 0) return '';

  String clean(String text) => text
      .replaceAll('\r\n', ' ')
      .replaceAll('\r', ' ')
      .replaceAll('\n', ' ')
      .replaceAll('\t', ' ');

  final rows = <List<String>>[
    ?headerTexts,
    ...bodyTexts,
  ];
  return rows
      .map(
        (row) => List<String>.generate(
          columnCount,
          (col) => col < row.length ? clean(row[col]) : '',
        ).join('\t'),
      )
      .join('\n');
}
