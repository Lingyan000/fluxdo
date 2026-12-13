import 'dart:io';
import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show
        NodeFactory,
        ParagraphNode,
        TableCellData,
        TableNode,
        extractTableCellPlainText;
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/s.dart';
import '../providers/preferences_provider.dart';
import '../services/toast_service.dart';
import '../utils/responsive.dart';
import '../utils/table_viewer_utils.dart';
import '../widgets/common/app_bottom_sheet.dart';

enum _TableExportFormat { markdown, csv, tsv }

enum _TableViewMode { grid, cards }

/// 全屏表格查看页。
///
/// 采用极简顶栏 + 底部单手 `GlassSurfaceFrame` 悬浮胶囊布局，支持：
/// - 网格视图 ↔ 卡片视图一键切换（宽表在手机竖屏零横滑阅读）
/// - 冻结表头 + 可选冻结首列（两遍等高布局，无 IntrinsicHeight 风险）
/// - 列显示/隐藏筛选（只保留关心列同屏对比，联动导出与卡片视图）
/// - 单元格选中焦点框、行列十字联动高亮与底部详情操作卡
/// - 数值列自动统计汇总（计数 / 合计 / 均值 / 最小~最大）
/// - 点击表头智能排序、表内搜索高亮、斑马纹、字号缩放、移动端横屏切换与多格式导出
class TableViewerPage extends StatefulWidget {
  const TableViewerPage({
    super.key,
    required this.node,
    required this.cellFactory,
  });

  final TableNode node;
  final NodeFactory cellFactory;

  static void open(
    BuildContext context, {
    required TableNode node,
    required NodeFactory cellFactory,
  }) {
    Navigator.of(context).push(
      InteractionPageRoute(
        builder: (_) => TableViewerPage(node: node, cellFactory: cellFactory),
      ),
    );
  }

  @override
  State<TableViewerPage> createState() => _TableViewerPageState();
}

class _TableViewerPageState extends State<TableViewerPage> {
  static const double _kMinScale = 0.75;
  static const double _kMaxScale = 1.45;
  static const int _kScaleDivisions = 14;
  static const double _kMinColWidth = 68;
  static const double _kCellHorizontalPadding = 12;
  static const double _kCellVerticalPadding = 11;
  static const double _kSortIconReserve = 20;
  static const int _kMeasureSampleRows = 60;

  final ScrollController _hController = ScrollController();
  final ScrollController _vController = ScrollController();
  final ScrollController _cardsController = ScrollController();
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  late final List<TableCellData>? _headerRow;
  late final List<String>? _headerTexts;
  late final List<TableRowEntry> _allBodyEntries;
  late final List<TextAlign?> _columnAligns;

  late List<int> _visibleColumns;
  List<TableRowEntry> _visibleEntries = const [];
  _TableViewMode _viewMode = _TableViewMode.grid;
  bool _searchOpen = false;
  String _searchQuery = '';
  int? _sortColumn;
  TableSortDirection _sortDirection = TableSortDirection.none;
  late bool _freezeFirstColumn;
  bool _zebraStripes = true;
  double _fontScale = 1.0;
  ({int originalRow, int col})? _selectedCell;
  bool _landscapeForced = false;

  // 列自然宽测量缓存（按原始列索引存储，仅在样式或系统缩放变化时重算）
  TextStyle? _cachedMeasureStyle;
  TextScaler? _cachedTextScaler;
  List<double>? _cachedRawWidths;

  bool get _canFilterColumns => widget.node.columnCount >= 2;
  bool get _hasHiddenColumns =>
      _visibleColumns.length < widget.node.columnCount;
  bool get _canFreezeFirstColumn => _visibleColumns.length >= 2;
  bool get _canSort => _headerRow != null && _allBodyEntries.length >= 2;
  bool get _isMobilePlatform => Platform.isAndroid || Platform.isIOS;

  @override
  void initState() {
    super.initState();
    final rows = widget.node.rows;
    final hasHeader = widget.node.hasHeader && rows.isNotEmpty;
    _headerRow = hasHeader ? rows.first : null;
    _headerTexts = hasHeader
        ? List<String>.generate(
            widget.node.columnCount,
            (col) => col < rows.first.length
                ? extractTableCellPlainText(rows.first[col])
                : '',
            growable: false,
          )
        : null;
    final bodyRows = hasHeader ? rows.sublist(1) : rows;
    _allBodyEntries = buildTableRowEntries(bodyRows, widget.node.columnCount);
    _columnAligns = _extractColumnAligns(rows, widget.node.columnCount);
    _visibleColumns = List<int>.generate(widget.node.columnCount, (i) => i);
    _visibleEntries = _allBodyEntries;
    _freezeFirstColumn = widget.node.columnCount >= 3;
  }

  @override
  void dispose() {
    if (_landscapeForced) {
      _restoreOrientation();
    }
    _hController.dispose();
    _vController.dispose();
    _cardsController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  static List<TextAlign?> _extractColumnAligns(
    List<List<TableCellData>> rows,
    int columnCount,
  ) {
    final aligns = List<TextAlign?>.filled(columnCount, null);
    for (final row in rows) {
      var allFound = true;
      for (var col = 0; col < columnCount; col++) {
        if (aligns[col] != null) continue;
        if (col < row.length) {
          for (final block in row[col].children) {
            if (block is ParagraphNode && block.textAlign != null) {
              aligns[col] = block.textAlign;
              break;
            }
          }
        }
        if (aligns[col] == null) allFound = false;
      }
      if (allFound) break;
    }
    return aligns;
  }

  String _columnLabel(int col) {
    final headers = _headerTexts;
    if (headers != null && col < headers.length && headers[col].isNotEmpty) {
      return headers[col];
    }
    return '#${col + 1}';
  }

  void _rebuildVisibleEntries() {
    _visibleEntries = filterAndSortTableRows(
      _allBodyEntries,
      query: _searchQuery,
      sortColumn: _sortColumn,
      sortDirection: _sortDirection,
    );
    final selected = _selectedCell;
    if (selected != null &&
        (!_visibleColumns.contains(selected.col) ||
            !_visibleEntries.any(
              (e) => e.originalIndex == selected.originalRow,
            ))) {
      _selectedCell = null;
    }
  }

  void _toggleViewMode() {
    setState(() {
      _viewMode = _viewMode == _TableViewMode.grid
          ? _TableViewMode.cards
          : _TableViewMode.grid;
      if (_viewMode == _TableViewMode.cards) {
        _selectedCell = null;
      }
    });
  }

  void _toggleSearch() {
    setState(() {
      _searchOpen = !_searchOpen;
      if (!_searchOpen && _searchQuery.isNotEmpty) {
        _searchController.clear();
        _searchQuery = '';
        _rebuildVisibleEntries();
      }
    });
    if (_searchOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _searchFocusNode.requestFocus();
      });
    }
  }

  void _onSearchChanged(String value) {
    setState(() {
      _searchQuery = value;
      _rebuildVisibleEntries();
    });
  }

  void _onHeaderTap(int originalCol) {
    if (!_canSort) return;
    setState(() {
      if (_sortColumn != originalCol) {
        _sortColumn = originalCol;
        _sortDirection = TableSortDirection.ascending;
      } else {
        _sortDirection = switch (_sortDirection) {
          TableSortDirection.none => TableSortDirection.ascending,
          TableSortDirection.ascending => TableSortDirection.descending,
          TableSortDirection.descending => TableSortDirection.none,
        };
        if (_sortDirection == TableSortDirection.none) {
          _sortColumn = null;
        }
      }
      _rebuildVisibleEntries();
    });
    if (_vController.hasClients) {
      _vController.jumpTo(0);
    }
  }

  void _clearSort() {
    setState(() {
      _sortColumn = null;
      _sortDirection = TableSortDirection.none;
      _rebuildVisibleEntries();
    });
  }

  void _setVisibleColumns(Set<int> nextSet) {
    if (nextSet.isEmpty) return;
    final sorted = nextSet.toList()..sort();
    setState(() {
      _visibleColumns = sorted;
      if (_sortColumn != null && !nextSet.contains(_sortColumn)) {
        _sortColumn = null;
        _sortDirection = TableSortDirection.none;
      }
      _rebuildVisibleEntries();
    });
  }

  Future<void> _toggleLandscape() async {
    if (!_isMobilePlatform) return;
    final next = !_landscapeForced;
    setState(() => _landscapeForced = next);
    if (next) {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    } else {
      await _restoreOrientation();
    }
  }

  Future<void> _restoreOrientation() async {
    if (PreferencesNotifier.isPortraitLocked) {
      await PreferencesNotifier.restoreOrientationLock();
    } else {
      await SystemChrome.setPreferredOrientations(const []);
    }
  }

  Future<void> _exportTable(_TableExportFormat format) async {
    final l10n = context.l10n;
    final cols = _visibleColumns;
    final headerTexts = _headerTexts == null
        ? null
        : [for (final c in cols) c < _headerTexts.length ? _headerTexts[c] : ''];
    final bodyTexts = [
      for (final entry in _visibleEntries)
        [for (final c in cols) entry.textAt(c)],
    ];
    final aligns = [
      for (final c in cols) c < _columnAligns.length ? _columnAligns[c] : null,
    ];
    final content = switch (format) {
      _TableExportFormat.markdown => exportTableAsMarkdown(
        columnCount: cols.length,
        headerTexts: headerTexts,
        bodyTexts: bodyTexts,
        columnAligns: aligns,
      ),
      _TableExportFormat.csv => exportTableAsCsv(
        columnCount: cols.length,
        headerTexts: headerTexts,
        bodyTexts: bodyTexts,
      ),
      _TableExportFormat.tsv => exportTableAsTsv(
        columnCount: cols.length,
        headerTexts: headerTexts,
        bodyTexts: bodyTexts,
      ),
    };
    await Clipboard.setData(ClipboardData(text: content));
    if (!mounted) return;
    final label = switch (format) {
      _TableExportFormat.markdown => l10n.tableViewer_copiedMarkdown,
      _TableExportFormat.csv => l10n.tableViewer_copiedCsv,
      _TableExportFormat.tsv => l10n.tableViewer_copiedTsv,
    };
    ToastService.showSuccess(label);
  }

  Future<void> _copyCellText(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: trimmed));
    if (!mounted) return;
    ToastService.showSuccess(context.l10n.tableViewer_cellCopied);
  }

  Future<void> _copyRowText(TableRowEntry entry) async {
    final text = _visibleColumns
        .map(
          (c) =>
              entry.textAt(c).replaceAll('\r\n', ' ').replaceAll('\n', ' ').trim(),
        )
        .join('\t')
        .trim();
    if (text.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    ToastService.showSuccess(context.l10n.tableViewer_rowCopied);
  }

  void _toggleCellSelection(int originalRow, int originalCol) {
    setState(() {
      final current = _selectedCell;
      if (current != null &&
          current.originalRow == originalRow &&
          current.col == originalCol) {
        _selectedCell = null;
      } else {
        _selectedCell = (originalRow: originalRow, col: originalCol);
      }
    });
  }

  void _showColumnFilterSheet() {
    final l10n = context.l10n;
    final selectedSet = _visibleColumns.toSet();
    AppBottomSheet.show<void>(
      context: context,
      title: l10n.tableViewer_columns,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final allSelected = selectedSet.length == widget.node.columnCount;
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    l10n.tableViewer_columnsHint,
                    style: Theme.of(sheetCtx).textTheme.bodySmall?.copyWith(
                      color: Theme.of(sheetCtx).colorScheme.onSurfaceVariant,
                    ),
                  ),
                  TextButton(
                    onPressed: allSelected
                        ? null
                        : () {
                            selectedSet
                              ..clear()
                              ..addAll(
                                List<int>.generate(
                                  widget.node.columnCount,
                                  (i) => i,
                                ),
                              );
                            _setVisibleColumns(selectedSet);
                            setSheetState(() {});
                          },
                    child: Text(l10n.tableViewer_showAllColumns),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              SegmentedCardGroup(
                children: [
                  for (var col = 0; col < widget.node.columnCount; col++)
                    CheckboxListTile(
                      value: selectedSet.contains(col),
                      title: Text(
                        _columnLabel(col),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onChanged: (checked) {
                        if (checked == null) return;
                        if (!checked && selectedSet.length <= 1) {
                          ToastService.showInfo(
                            l10n.tableViewer_keepOneColumn,
                          );
                          return;
                        }
                        if (checked) {
                          selectedSet.add(col);
                        } else {
                          selectedSet.remove(col);
                        }
                        _setVisibleColumns(selectedSet);
                        setSheetState(() {});
                      },
                    ),
                ],
              ),
              const SizedBox(height: 8),
            ],
          );
        },
      ),
    );
  }

  void _showDisplayOptionsSheet() {
    final l10n = context.l10n;
    AppBottomSheet.show<void>(
      context: context,
      title: l10n.tableViewer_displayOptions,
      builder: (sheetCtx) => StatefulBuilder(
        builder: (sheetCtx, setSheetState) {
          final theme = Theme.of(sheetCtx);
          final scheme = theme.colorScheme;
          final pct = (_fontScale * 100).round();
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SegmentedCardGroup(
                children: [
                  if (_canFreezeFirstColumn && _viewMode == _TableViewMode.grid)
                    M3eSwitchListTile(
                      title: Text(l10n.tableViewer_freezeFirstColumn),
                      secondary: Icon(
                        Symbols.push_pin_rounded,
                        color: _freezeFirstColumn
                            ? sheetCtx.emphasis.accent
                            : scheme.onSurfaceVariant,
                      ),
                      value: _freezeFirstColumn,
                      onChanged: (v) {
                        setState(() => _freezeFirstColumn = v);
                        setSheetState(() {});
                      },
                    ),
                  M3eSwitchListTile(
                    title: Text(l10n.tableViewer_zebraStripes),
                    secondary: Icon(
                      Symbols.view_headline_rounded,
                      color: _zebraStripes
                          ? sheetCtx.emphasis.accent
                          : scheme.onSurfaceVariant,
                    ),
                    value: _zebraStripes,
                    onChanged: (v) {
                      setState(() => _zebraStripes = v);
                      setSheetState(() {});
                    },
                  ),
                ],
              ),
              const SizedBox(height: 12),
              SegmentedCardGroup(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 14, 16, 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Icon(
                              Symbols.format_size_rounded,
                              color: sheetCtx.emphasis.accent,
                            ),
                            const SizedBox(width: 16),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    l10n.tableViewer_fontSize,
                                    style: theme.textTheme.bodyLarge,
                                  ),
                                  Text(
                                    '$pct%',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: scheme.onSurfaceVariant,
                                      fontFeatures: const [
                                        FontFeature.tabularFigures(),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            TextButton(
                              onPressed: (_fontScale - 1.0).abs() > 0.005
                                  ? () {
                                      setState(() => _fontScale = 1.0);
                                      setSheetState(() {});
                                    }
                                  : null,
                              child: Text(l10n.common_reset),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Slider(
                          value: _fontScale.clamp(_kMinScale, _kMaxScale),
                          min: _kMinScale,
                          max: _kMaxScale,
                          divisions: _kScaleDivisions,
                          label: '$pct%',
                          onChanged: (v) {
                            final snapped = (v * 100).round() / 100;
                            setState(() => _fontScale = snapped);
                            setSheetState(() {});
                          },
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
          );
        },
      ),
    );
  }

  List<double> _computeRawNaturalWidths(
    TextStyle baseStyle,
    TextScaler textScaler,
  ) {
    if (_cachedRawWidths != null &&
        _cachedMeasureStyle == baseStyle &&
        _cachedTextScaler == textScaler) {
      return _cachedRawWidths!;
    }

    final count = widget.node.columnCount;
    final widths = List<double>.filled(count, _kMinColWidth);
    final headerStyle = baseStyle.copyWith(fontWeight: FontWeight.bold);
    final rows = widget.node.rows;
    final sampleCount = math.min(rows.length, _kMeasureSampleRows);

    for (var i = 0; i < sampleCount; i++) {
      final row = rows[i];
      final isHeaderRow = widget.node.hasHeader && i == 0;
      for (var col = 0; col < row.length && col < count; col++) {
        final cell = row[col];
        final text = extractTableCellPlainText(
          cell,
          normalizeEmojiToChar: true,
        );
        if (text.isEmpty) continue;
        final isHeaderCell = isHeaderRow || cell.isHeader;
        final painter = TextPainter(
          text: TextSpan(
            text: text,
            style: isHeaderCell ? headerStyle : baseStyle,
          ),
          textDirection: TextDirection.ltr,
          textScaler: textScaler,
        )..layout();
        final extra =
            _kCellHorizontalPadding * 2 +
            (isHeaderRow && _canSort ? _kSortIconReserve : 0);
        final w = painter.maxIntrinsicWidth + extra;
        painter.dispose();
        if (w > widths[col]) widths[col] = w;
      }
    }

    _cachedMeasureStyle = baseStyle;
    _cachedTextScaler = textScaler;
    _cachedRawWidths = List<double>.unmodifiable(widths);
    return _cachedRawWidths!;
  }

  /// 按视口宽度自适应限制可见单列最大宽，避免手机竖屏下首列占满整屏把其余列挤出。
  List<double> _resolveDisplayWidths(
    List<double> allRawWidths,
    double viewportWidth,
  ) {
    final cols = _visibleColumns;
    final count = cols.length;
    if (count == 0) return const [];
    final double maxColWidth;
    if (!viewportWidth.isFinite) {
      maxColWidth = 320;
    } else if (viewportWidth < 600) {
      maxColWidth = count == 1
          ? viewportWidth
          : (count == 2
                ? viewportWidth * 0.62
                : math.min(200.0, viewportWidth * 0.46));
    } else {
      maxColWidth = math.min(320.0, viewportWidth * 0.42);
    }
    final clamped = <double>[
      for (final c in cols)
        allRawWidths[c]
            .clamp(_kMinColWidth, math.max(_kMinColWidth, maxColWidth))
            .toDouble(),
    ];
    final total = clamped.fold<double>(0, (s, w) => s + w);
    if (!viewportWidth.isFinite || total <= 0 || total >= viewportWidth) {
      return clamped;
    }
    final ratio = viewportWidth / total;
    return [for (final w in clamped) w * ratio];
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final bottomInset = MediaQuery.paddingOf(context).bottom;

    final rawBaseStyle =
        widget.cellFactory.baseTextStyle ??
        theme.textTheme.bodyMedium ??
        const TextStyle(fontSize: 14);
    final scaledFontSize = (rawBaseStyle.fontSize ?? 14) * _fontScale;
    final scaledBaseStyle = rawBaseStyle.copyWith(fontSize: scaledFontSize);
    final scaledBodyFactory = widget.cellFactory.withBaseTextStyle(
      scaledBaseStyle,
    );
    final scaledHeaderFactory = widget.cellFactory.withBaseTextStyle(
      scaledBaseStyle.copyWith(fontWeight: FontWeight.bold),
    );
    final textScaler = MediaQuery.textScalerOf(context);
    final allRawWidths = _computeRawNaturalWidths(scaledBaseStyle, textScaler);

    final totalDataRows = _allBodyEntries.length;
    final String subtitleText;
    if (_searchQuery.trim().isNotEmpty) {
      subtitleText = l10n.tableViewer_matchedCount(
        _visibleEntries.length,
        totalDataRows,
      );
    } else if (_hasHiddenColumns) {
      subtitleText = l10n.tableViewer_filteredColumnsDimensions(
        widget.node.rows.length,
        _visibleColumns.length,
        widget.node.columnCount,
      );
    } else {
      subtitleText = l10n.tableViewer_dimensions(
        widget.node.rows.length,
        widget.node.columnCount,
      );
    }
    final isSorted =
        _sortColumn != null && _sortDirection != TableSortDirection.none;

    return Scaffold(
      appBar: AppBar(
        titleSpacing: 4,
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              l10n.tableViewer_title,
              style: theme.textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w600,
              ),
            ),
            Text(
              subtitleText,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          if (_isMobilePlatform)
            IconButton(
              tooltip: _landscapeForced
                  ? l10n.tableViewer_exitLandscape
                  : l10n.tableViewer_landscape,
              icon: Icon(
                _landscapeForced
                    ? Symbols.screen_lock_portrait_rounded
                    : Symbols.screen_rotation_rounded,
              ),
              onPressed: _toggleLandscape,
            ),
        ],
      ),
      body: Stack(
        children: [
          Column(
            children: [
              AnimatedSize(
                duration: const Duration(milliseconds: 220),
                curve: Curves.easeOutCubic,
                alignment: Alignment.topCenter,
                child: _searchOpen
                    ? _buildSearchBar(l10n)
                    : const SizedBox.shrink(),
              ),
              if (isSorted) _buildSortStatusBar(theme, scheme, l10n),
              Divider(height: 1, thickness: 1, color: scheme.outlineVariant),
              Expanded(
                child: _visibleEntries.isEmpty && _searchQuery.trim().isNotEmpty
                    ? AppEmptyState(
                        icon: Icon(
                          Symbols.search_off_rounded,
                          size: 40,
                          color: scheme.onSurfaceVariant,
                        ),
                        title: l10n.tableViewer_noMatches,
                        action: TextButton(
                          onPressed: () {
                            _searchController.clear();
                            _onSearchChanged('');
                          },
                          child: Text(l10n.tableViewer_clearSearch),
                        ),
                      )
                    : BlurReplaceSwitcher(
                        preset: BlurTransitionPreset.content,
                        child: _viewMode == _TableViewMode.grid
                            ? _buildGridBody(
                                key: const ValueKey(_TableViewMode.grid),
                                scheme: scheme,
                                allRawWidths: allRawWidths,
                                scaledBodyFactory: scaledBodyFactory,
                                scaledHeaderFactory: scaledHeaderFactory,
                                bottomPadding: bottomInset + 96,
                              )
                            : _buildCardsBody(
                                key: const ValueKey(_TableViewMode.cards),
                                theme: theme,
                                scheme: scheme,
                                l10n: l10n,
                                scaledBodyFactory: scaledBodyFactory,
                                scaledHeaderFactory: scaledHeaderFactory,
                                bottomPadding: bottomInset + 96,
                              ),
                      ),
              ),
            ],
          ),
          // 底部单手区域：复用单一玻璃外壳，避免双层折射框叠层重影与尺寸突跳。
          Positioned(
            left: 16,
            right: 16,
            bottom: bottomInset + 14,
            child: _buildBottomGlassDock(
              theme: theme,
              scheme: scheme,
              l10n: l10n,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGridBody({
    required Key key,
    required ColorScheme scheme,
    required List<double> allRawWidths,
    required NodeFactory scaledBodyFactory,
    required NodeFactory scaledHeaderFactory,
    required double bottomPadding,
  }) {
    return LayoutBuilder(
      key: key,
      builder: (context, constraints) {
        final columnWidths = _resolveDisplayWidths(
          allRawWidths,
          constraints.maxWidth,
        );
        final totalWidth = columnWidths.fold<double>(0, (s, w) => s + w);
        return Scrollbar(
          controller: _hController,
          child: SingleChildScrollView(
            controller: _hController,
            scrollDirection: Axis.horizontal,
            physics: directionalHorizontalScrollPhysics,
            child: SizedBox(
              width: totalWidth,
              height: constraints.maxHeight,
              child: Column(
                children: [
                  if (_headerRow != null)
                    _buildHeaderRow(
                      context,
                      scheme,
                      columnWidths,
                      scaledHeaderFactory,
                    ),
                  Expanded(
                    child: Scrollbar(
                      controller: _vController,
                      child: ListView.builder(
                        controller: _vController,
                        padding: EdgeInsets.only(bottom: bottomPadding),
                        itemCount: _visibleEntries.length,
                        itemBuilder: (ctx, i) => _buildBodyRow(
                          ctx,
                          scheme,
                          _visibleEntries[i],
                          i,
                          columnWidths,
                          scaledBodyFactory,
                          scaledHeaderFactory,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildCardsBody({
    required Key key,
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations l10n,
    required NodeFactory scaledBodyFactory,
    required NodeFactory scaledHeaderFactory,
    required double bottomPadding,
  }) {
    final queryLower = _searchQuery.trim().toLowerCase();
    final cols = _visibleColumns;
    final cardRadius = context.shapes.borderRadius(14);

    return Align(
      key: key,
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: Breakpoints.maxContentWidth,
        ),
        child: Scrollbar(
          controller: _cardsController,
          child: ListView.separated(
            controller: _cardsController,
            padding: EdgeInsets.fromLTRB(16, 12, 16, bottomPadding),
            itemCount: _visibleEntries.length,
            separatorBuilder: (_, _) => const SizedBox(height: 10),
            itemBuilder: (ctx, index) {
              final entry = _visibleEntries[index];
              final titleCol = cols.first;
              final titleCell = titleCol < entry.cells.length
                  ? entry.cells[titleCol]
                  : null;
              final titleText = entry.textAt(titleCol);
              final titleHit =
                  queryLower.isNotEmpty &&
                  titleText.toLowerCase().contains(queryLower);

              final detailCols = <int>[
                for (var i = 1; i < cols.length; i++)
                  if (entry.textAt(cols[i]).isNotEmpty ||
                      (cols[i] < entry.cells.length &&
                          entry.cells[cols[i]].children.isNotEmpty &&
                          entry.textAt(cols[i]).isEmpty))
                    cols[i],
              ];
              // 仅保留非空字段，宽表稀疏勾选列在卡片视图下极度清爽。
              final nonEmptyDetails = <int>[
                for (final c in detailCols)
                  if (entry.textAt(c).isNotEmpty) c,
              ];

              final cardBg = _zebraStripes && index.isOdd
                  ? scheme.surfaceContainerLow
                  : PageBackgroundScope.contentColor(
                      ctx,
                      scheme.surfaceContainerLowest,
                    );

              return Material(
                color: cardBg,
                shape: RoundedSuperellipseBorder(
                  borderRadius: cardRadius,
                  side: BorderSide(
                    color: scheme.outlineVariant.withValues(alpha: 0.65),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            margin: const EdgeInsets.only(top: 2, right: 8),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 1.5,
                            ),
                            decoration: ShapeDecoration(
                              color: scheme.surfaceContainerHigh,
                              shape: RoundedSuperellipseBorder(
                                borderRadius: ctx.shapes.borderRadius(6),
                              ),
                            ),
                            child: Text(
                              '#${index + 1}',
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            ),
                          ),
                          Expanded(
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              onLongPress: () => _copyCellText(titleText),
                              child: DecoratedBox(
                                decoration: titleHit
                                    ? BoxDecoration(
                                        color: scheme.primaryContainer
                                            .withValues(alpha: 0.45),
                                        borderRadius: ctx.shapes.borderRadius(
                                          6,
                                        ),
                                      )
                                    : const BoxDecoration(),
                                child: DefaultTextStyle.merge(
                                  style: const TextStyle(
                                    fontWeight: FontWeight.w600,
                                  ),
                                  child: titleCell == null
                                      ? const SizedBox.shrink()
                                      : Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.stretch,
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            for (final b in titleCell.children)
                                              scaledHeaderFactory.build(ctx, b),
                                          ],
                                        ),
                                ),
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: l10n.tableViewer_copyRow,
                            visualDensity: VisualDensity.compact,
                            constraints: const BoxConstraints(
                              minWidth: 32,
                              minHeight: 32,
                            ),
                            padding: EdgeInsets.zero,
                            icon: Icon(
                              Symbols.content_copy_rounded,
                              size: 16,
                              color: scheme.onSurfaceVariant,
                            ),
                            onPressed: () => _copyRowText(entry),
                          ),
                        ],
                      ),
                      if (nonEmptyDetails.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 8),
                          child: Divider(
                            height: 1,
                            color: scheme.outlineVariant.withValues(
                              alpha: 0.45,
                            ),
                          ),
                        ),
                        for (var i = 0; i < nonEmptyDetails.length; i++) ...[
                          if (i > 0) const SizedBox(height: 6),
                          _buildCardDetailField(
                            ctx,
                            theme,
                            scheme,
                            entry,
                            nonEmptyDetails[i],
                            queryLower,
                            scaledBodyFactory,
                          ),
                        ],
                      ],
                    ],
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  Widget _buildCardDetailField(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    TableRowEntry entry,
    int col,
    String queryLower,
    NodeFactory bodyFactory,
  ) {
    final cell = col < entry.cells.length ? entry.cells[col] : null;
    final text = entry.textAt(col);
    final isHit =
        queryLower.isNotEmpty && text.toLowerCase().contains(queryLower);

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onLongPress: () => _copyCellText(text),
      child: Container(
        padding: isHit
            ? const EdgeInsets.symmetric(horizontal: 6, vertical: 3)
            : const EdgeInsets.symmetric(vertical: 1),
        decoration: isHit
            ? BoxDecoration(
                color: scheme.primaryContainer.withValues(alpha: 0.42),
                borderRadius: context.shapes.borderRadius(6),
              )
            : null,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 72, maxWidth: 132),
              child: Text(
                _columnLabel(col),
                style: theme.textTheme.bodySmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: cell == null
                  ? const SizedBox.shrink()
                  : Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (final b in cell.children)
                          bodyFactory.build(context, b),
                      ],
                    ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBottomGlassDock({
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations l10n,
  }) {
    final selected = _selectedCell;
    int selectedVisualIndex = -1;
    if (selected != null) {
      selectedVisualIndex = _visibleEntries.indexWhere(
        (e) => e.originalIndex == selected.originalRow,
      );
    }
    final hasSelected = selected != null && selectedVisualIndex >= 0;

    return Center(
      heightFactor: 1,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: GlassSurfaceFrame(
          radius: 22,
          recipe: GlassRecipe.navigation,
          child: AnimatedSize(
            duration: const Duration(milliseconds: 200),
            curve: Curves.easeOutCubic,
            alignment: Alignment.bottomCenter,
            child: BlurReplaceSwitcher(
              preset: BlurTransitionPreset.micro,
              child: hasSelected
                  ? _buildSelectedCellContent(
                      key: const ValueKey('selected_cell_detail'),
                      selected: selected,
                      visualIndex: selectedVisualIndex,
                      theme: theme,
                      scheme: scheme,
                      l10n: l10n,
                    )
                  : _buildBottomCapsuleContent(
                      key: const ValueKey('bottom_capsule_actions'),
                      scheme: scheme,
                      l10n: l10n,
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildBottomCapsuleContent({
    required Key key,
    required ColorScheme scheme,
    required AppLocalizations l10n,
  }) {
    final isCards = _viewMode == _TableViewMode.cards;
    return Padding(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _CapsuleIconAction(
            tooltip: isCards
                ? l10n.tableViewer_viewGrid
                : l10n.tableViewer_viewCards,
            active: isCards,
            onTap: _toggleViewMode,
            child: BlurReplaceSwitcher(
              preset: BlurTransitionPreset.micro,
              child: Icon(
                isCards
                    ? Symbols.table_chart_rounded
                    : Symbols.view_agenda_rounded,
                key: ValueKey(isCards),
                size: 20,
                color: isCards ? context.emphasis.selected : scheme.onSurface,
              ),
            ),
          ),
          _CapsuleIconAction(
            tooltip: l10n.tableViewer_search,
            active: _searchOpen || _searchQuery.trim().isNotEmpty,
            onTap: _toggleSearch,
            child: Icon(
              _searchOpen ? Symbols.search_off_rounded : Symbols.search_rounded,
              size: 20,
              color: (_searchOpen || _searchQuery.trim().isNotEmpty)
                  ? context.emphasis.selected
                  : scheme.onSurface,
            ),
          ),
          if (_canFilterColumns)
            _CapsuleIconAction(
              tooltip: l10n.tableViewer_columns,
              active: _hasHiddenColumns,
              onTap: _showColumnFilterSheet,
              child: Icon(
                Symbols.view_column_rounded,
                size: 20,
                color: _hasHiddenColumns
                    ? context.emphasis.selected
                    : scheme.onSurface,
              ),
            ),
          _CapsuleIconAction(
            tooltip: l10n.tableViewer_displayOptions,
            active: false,
            onTap: _showDisplayOptionsSheet,
            child: Icon(
              Symbols.tune_rounded,
              size: 20,
              color: scheme.onSurface,
            ),
          ),
          Container(
            width: 1,
            height: 20,
            margin: const EdgeInsets.symmetric(horizontal: 4),
            color: scheme.outlineVariant.withValues(alpha: 0.55),
          ),
          SwipeDismissiblePopupMenuButton<_TableExportFormat>(
            tooltip: l10n.tableViewer_export,
            position: PopupMenuPosition.over,
            onSelected: _exportTable,
            itemBuilder: (context) => [
              PopupMenuItem(
                value: _TableExportFormat.markdown,
                child: Row(
                  children: [
                    const Icon(Symbols.markdown_rounded, size: 20),
                    const SizedBox(width: 12),
                    Text(l10n.tableViewer_copyMarkdown),
                  ],
                ),
              ),
              PopupMenuItem(
                value: _TableExportFormat.csv,
                child: Row(
                  children: [
                    const Icon(Symbols.table_view_rounded, size: 20),
                    const SizedBox(width: 12),
                    Text(l10n.tableViewer_copyCsv),
                  ],
                ),
              ),
              PopupMenuItem(
                value: _TableExportFormat.tsv,
                child: Row(
                  children: [
                    const Icon(Symbols.grid_on_rounded, size: 20),
                    const SizedBox(width: 12),
                    Text(l10n.tableViewer_copyTsv),
                  ],
                ),
              ),
            ],
            child: SizedBox(
              width: 40,
              height: 40,
              child: Icon(
                Symbols.content_copy_rounded,
                size: 20,
                color: scheme.onSurface,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSelectedCellContent({
    required Key key,
    required ({int originalRow, int col}) selected,
    required int visualIndex,
    required ThemeData theme,
    required ColorScheme scheme,
    required AppLocalizations l10n,
  }) {
    final entry = _visibleEntries[visualIndex];
    final cellText = entry.textAt(selected.col);
    final colName = _columnLabel(selected.col);
    final stats = computeNumericColumnStats(_visibleEntries, selected.col);

    return Padding(
      key: key,
      padding: const EdgeInsets.fromLTRB(14, 10, 6, 10),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      l10n.tableViewer_cellCoord(visualIndex + 1, colName),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: context.emphasis.selected,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      cellText.isEmpty ? '—' : cellText,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cellText.isEmpty
                            ? scheme.onSurfaceVariant
                            : scheme.onSurface,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              IconButton(
                tooltip: l10n.tableViewer_copyCell,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Symbols.content_copy_rounded, size: 18),
                onPressed: cellText.isEmpty
                    ? null
                    : () => _copyCellText(cellText),
              ),
              IconButton(
                tooltip: l10n.tableViewer_copyRow,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Symbols.table_rows_rounded, size: 18),
                onPressed: () => _copyRowText(entry),
              ),
              IconButton(
                tooltip: l10n.tableViewer_clearSelection,
                visualDensity: VisualDensity.compact,
                icon: const Icon(Symbols.close_rounded, size: 18),
                onPressed: () => setState(() => _selectedCell = null),
              ),
            ],
          ),
          if (stats != null) ...[
            Padding(
              padding: const EdgeInsets.only(top: 6, right: 8, bottom: 4),
              child: Divider(
                height: 1,
                color: scheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Text(
                l10n.tableViewer_numericSummary(
                  stats.count,
                  formatCompactTableNumber(stats.sum),
                  formatCompactTableNumber(stats.average),
                  formatCompactTableNumber(stats.min),
                  formatCompactTableNumber(stats.max),
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: scheme.onSurfaceVariant,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSearchBar(AppLocalizations l10n) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: InputFieldShell(
        child: TextField(
          controller: _searchController,
          focusNode: _searchFocusNode,
          onChanged: _onSearchChanged,
          textInputAction: TextInputAction.search,
          textAlignVertical: TextAlignVertical.center,
          decoration: InputDecoration(
            visualDensity: VisualDensity.standard,
            hintText: l10n.tableViewer_searchHint,
            prefixIcon: const Icon(Symbols.search_rounded),
            suffixIcon: _searchQuery.isEmpty
                ? null
                : IconButton(
                    tooltip: l10n.tableViewer_clearSearch,
                    icon: const Icon(Symbols.close_rounded),
                    onPressed: () {
                      _searchController.clear();
                      _onSearchChanged('');
                    },
                  ),
          ),
        ),
      ),
    );
  }

  Widget _buildSortStatusBar(
    ThemeData theme,
    ColorScheme scheme,
    AppLocalizations l10n,
  ) {
    final sortCol = _sortColumn!;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      color: scheme.surfaceContainerLow,
      child: Row(
        children: [
          Icon(
            _sortDirection == TableSortDirection.ascending
                ? Symbols.arrow_upward_rounded
                : Symbols.arrow_downward_rounded,
            size: 16,
            color: context.emphasis.selected,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              _columnLabel(sortCol),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelMedium?.copyWith(
                color: scheme.onSurface,
              ),
            ),
          ),
          TextButton(
            style: TextButton.styleFrom(
              visualDensity: VisualDensity.compact,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              minimumSize: const Size(0, 28),
            ),
            onPressed: _clearSort,
            child: Text(l10n.tableViewer_clearSort),
          ),
        ],
      ),
    );
  }

  Widget _buildHeaderRow(
    BuildContext context,
    ColorScheme scheme,
    List<double> columnWidths,
    NodeFactory headerFactory,
  ) {
    final row = _headerRow!;
    final cols = _visibleColumns;
    final headerBg = scheme.surfaceContainerHigh;
    final borderColor = scheme.outlineVariant;
    final colDividerColor = borderColor.withValues(alpha: 0.32);
    final freeze = _freezeFirstColumn && _canFreezeFirstColumn;

    Widget buildHeaderCell(int visibleIdx, {required bool drawLeftDivider}) {
      final col = cols[visibleIdx];
      final cell = col < row.length ? row[col] : null;
      final isSorted = _sortColumn == col;
      final isSelectedCol = _selectedCell?.col == col;
      final accent = context.emphasis.selected;
      final cellText =
          _headerTexts != null && col < _headerTexts.length
          ? _headerTexts[col]
          : '';
      Widget content = cell == null
          ? const SizedBox.shrink()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final b in cell.children) headerFactory.build(context, b),
              ],
            );
      content = DefaultTextStyle.merge(
        style: TextStyle(
          fontWeight: FontWeight.w600,
          color: (isSorted || isSelectedCol) ? accent : scheme.onSurface,
        ),
        child: content,
      );

      final Widget inner = Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Expanded(child: content),
          if (isSorted)
            Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Icon(
                _sortDirection == TableSortDirection.ascending
                    ? Symbols.arrow_upward_rounded
                    : Symbols.arrow_downward_rounded,
                size: 16,
                color: accent,
              ),
            ),
        ],
      );

      final Color? headerCellBg = isSelectedCol
          ? Color.alphaBlend(accent.withValues(alpha: 0.08), headerBg)
          : null;

      return InkWell(
        onTap: _canSort ? () => _onHeaderTap(col) : null,
        onLongPress: () => _copyCellText(cellText),
        child: DecoratedBox(
          // 选中列底线放前景绘制，绝不占据布局高度，避免选中切换时整表上下跳动 2dp。
          position: DecorationPosition.foreground,
          decoration: isSelectedCol
              ? BoxDecoration(
                  border: Border(
                    bottom: BorderSide(color: accent, width: 2),
                  ),
                )
              : const BoxDecoration(),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: headerCellBg,
              border: drawLeftDivider
                  ? Border(left: BorderSide(color: colDividerColor, width: 1))
                  : null,
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: _kCellHorizontalPadding,
                  vertical: _kCellVerticalPadding,
                ),
                child: inner,
              ),
            ),
          ),
        ),
      );
    }

    return Material(
      color: headerBg,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: borderColor, width: 1)),
        ),
        child: _TableViewerRow(
          horizontalScroll: _hController,
          columnWidths: columnWidths,
          freezeFirstColumn: freeze,
          pinnedBackgroundColor: headerBg,
          dividerColor: borderColor,
          shadowColor: scheme.shadow,
          children: [
            for (var i = 0; i < cols.length; i++)
              buildHeaderCell(i, drawLeftDivider: freeze ? i > 1 : i > 0),
          ],
        ),
      ),
    );
  }

  Widget _buildBodyRow(
    BuildContext context,
    ColorScheme scheme,
    TableRowEntry entry,
    int visualIndex,
    List<double> columnWidths,
    NodeFactory bodyFactory,
    NodeFactory headerFactory,
  ) {
    final cols = _visibleColumns;
    final selected = _selectedCell;
    final isSelectedRow =
        selected != null && selected.originalRow == entry.originalIndex;
    final accent = context.emphasis.selected;
    final queryLower = _searchQuery.trim().toLowerCase();
    final borderColor = scheme.outlineVariant;
    final colDividerColor = borderColor.withValues(alpha: 0.28);
    final freeze = _freezeFirstColumn && _canFreezeFirstColumn;

    final Color baseSolidRowBg = (_zebraStripes && visualIndex.isOdd)
        ? scheme.surfaceContainerLow
        : scheme.surface;
    final Color rowBg = isSelectedRow
        ? Color.alphaBlend(accent.withValues(alpha: 0.06), baseSolidRowBg)
        : ((_zebraStripes && visualIndex.isOdd)
              ? scheme.surfaceContainerLow
              : PageBackgroundScope.contentColor(context, scheme.surface));
    final Color pinnedBg = isSelectedRow
        ? Color.alphaBlend(accent.withValues(alpha: 0.06), baseSolidRowBg)
        : baseSolidRowBg;

    Widget buildDataCell(int visibleIdx, {required bool drawLeftDivider}) {
      final col = cols[visibleIdx];
      final cell = col < entry.cells.length ? entry.cells[col] : null;
      final plainText = entry.textAt(col);
      final isSelectedCol = selected != null && selected.col == col;
      final isSelectedCell = isSelectedRow && isSelectedCol;
      final isSearchHit =
          queryLower.isNotEmpty && plainText.toLowerCase().contains(queryLower);
      final useHeaderStyle = cell?.isHeader == true;
      final factory = useHeaderStyle ? headerFactory : bodyFactory;

      Widget content = cell == null
          ? const SizedBox.shrink()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final b in cell.children) factory.build(context, b),
              ],
            );
      if (useHeaderStyle) {
        content = DefaultTextStyle.merge(
          style: const TextStyle(fontWeight: FontWeight.w600),
          child: content,
        );
      }

      final Color? cellBg;
      if (isSelectedCell) {
        cellBg = Color.alphaBlend(
          accent.withValues(alpha: 0.14),
          baseSolidRowBg,
        );
      } else if (isSearchHit) {
        cellBg = scheme.primaryContainer.withValues(alpha: 0.45);
      } else if (isSelectedCol && !isSelectedRow) {
        cellBg = Color.alphaBlend(
          accent.withValues(alpha: 0.06),
          baseSolidRowBg,
        );
      } else {
        cellBg = null;
      }

      // 保持固定两层 DecoratedBox 拓扑，选中/取消选中时零 reparent，仅触发重绘。
      return DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: isSelectedCell
            ? BoxDecoration(border: Border.all(color: accent, width: 1.5))
            : const BoxDecoration(),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: cellBg,
            border: drawLeftDivider
                ? Border(left: BorderSide(color: colDividerColor, width: 1))
                : null,
          ),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _toggleCellSelection(entry.originalIndex, col),
            onLongPress: () => _copyCellText(plainText),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: _kCellHorizontalPadding,
                  vertical: _kCellVerticalPadding,
                ),
                child: content,
              ),
            ),
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: rowBg,
        border: Border(
          bottom: BorderSide(
            color: borderColor.withValues(alpha: 0.55),
            width: 1,
          ),
        ),
      ),
      child: _TableViewerRow(
        horizontalScroll: _hController,
        columnWidths: columnWidths,
        freezeFirstColumn: freeze,
        pinnedBackgroundColor: pinnedBg,
        dividerColor: borderColor,
        shadowColor: scheme.shadow,
        children: [
          for (var i = 0; i < cols.length; i++)
            buildDataCell(i, drawLeftDivider: freeze ? i > 1 : i > 0),
        ],
      ),
    );
  }
}

/// 底部玻璃胶囊里的单图标动作按钮。
class _CapsuleIconAction extends StatelessWidget {
  const _CapsuleIconAction({
    required this.tooltip,
    required this.active,
    required this.onTap,
    required this.child,
  });

  final String tooltip;
  final bool active;
  final VoidCallback onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final radius = context.shapes.borderRadius(20);
    return Tooltip(
      message: tooltip,
      child: Material(
        color: active
            ? context.emphasis.selected.withValues(alpha: 0.14)
            : Colors.transparent,
        shape: RoundedSuperellipseBorder(borderRadius: radius),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          customBorder: RoundedSuperellipseBorder(borderRadius: radius),
          child: SizedBox(width: 40, height: 40, child: Center(child: child)),
        ),
      ),
    );
  }
}

/// 等高表格行渲染容器，内置可选首列冻结。
class _TableViewerRow extends MultiChildRenderObjectWidget {
  const _TableViewerRow({
    required this.horizontalScroll,
    required this.columnWidths,
    required this.freezeFirstColumn,
    required this.pinnedBackgroundColor,
    required this.dividerColor,
    required this.shadowColor,
    required super.children,
  });

  final ScrollController horizontalScroll;
  final List<double> columnWidths;
  final bool freezeFirstColumn;
  final Color pinnedBackgroundColor;
  final Color dividerColor;
  final Color shadowColor;

  @override
  _RenderTableViewerRow createRenderObject(BuildContext context) =>
      _RenderTableViewerRow(
        horizontalScroll: horizontalScroll,
        columnWidths: columnWidths,
        freezeFirstColumn: freezeFirstColumn,
        pinnedBackgroundColor: pinnedBackgroundColor,
        dividerColor: dividerColor,
        shadowColor: shadowColor,
      );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderTableViewerRow renderObject,
  ) {
    renderObject
      ..horizontalScroll = horizontalScroll
      ..columnWidths = columnWidths
      ..freezeFirstColumn = freezeFirstColumn
      ..pinnedBackgroundColor = pinnedBackgroundColor
      ..dividerColor = dividerColor
      ..shadowColor = shadowColor;
  }
}

class _TableViewerRowParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderTableViewerRow extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _TableViewerRowParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _TableViewerRowParentData> {
  _RenderTableViewerRow({
    required ScrollController horizontalScroll,
    required List<double> columnWidths,
    required bool freezeFirstColumn,
    required Color pinnedBackgroundColor,
    required Color dividerColor,
    required Color shadowColor,
  }) : this._(
         horizontalScroll,
         columnWidths,
         freezeFirstColumn,
         pinnedBackgroundColor,
         dividerColor,
         shadowColor,
       );

  _RenderTableViewerRow._(
    this._horizontalScroll,
    this._columnWidths,
    this._freezeFirstColumn,
    this._pinnedBackgroundColor,
    this._dividerColor,
    this._shadowColor,
  );

  ScrollController _horizontalScroll;
  set horizontalScroll(ScrollController value) {
    if (identical(_horizontalScroll, value)) return;
    if (attached && _freezeFirstColumn) {
      _horizontalScroll.removeListener(_onHorizontalScroll);
    }
    _horizontalScroll = value;
    if (attached && _freezeFirstColumn) {
      _horizontalScroll.addListener(_onHorizontalScroll);
    }
    markNeedsPaint();
  }

  List<double> _columnWidths;
  set columnWidths(List<double> value) {
    if (_listEquals(_columnWidths, value)) return;
    _columnWidths = value;
    markNeedsLayout();
  }

  bool _freezeFirstColumn;
  set freezeFirstColumn(bool value) {
    if (_freezeFirstColumn == value) return;
    if (attached) {
      if (value) {
        _horizontalScroll.addListener(_onHorizontalScroll);
      } else {
        _horizontalScroll.removeListener(_onHorizontalScroll);
      }
    }
    _freezeFirstColumn = value;
    markNeedsPaint();
  }

  Color _pinnedBackgroundColor;
  set pinnedBackgroundColor(Color value) {
    if (_pinnedBackgroundColor == value) return;
    _pinnedBackgroundColor = value;
    markNeedsPaint();
  }

  Color _dividerColor;
  set dividerColor(Color value) {
    if (_dividerColor == value) return;
    _dividerColor = value;
    markNeedsPaint();
  }

  Color _shadowColor;
  set shadowColor(Color value) {
    if (_shadowColor == value) return;
    _shadowColor = value;
    markNeedsPaint();
  }

  static bool _listEquals(List<double> a, List<double> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _TableViewerRowParentData) {
      child.parentData = _TableViewerRowParentData();
    }
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    if (_freezeFirstColumn) {
      _horizontalScroll.addListener(_onHorizontalScroll);
    }
  }

  @override
  void detach() {
    if (_freezeFirstColumn) {
      _horizontalScroll.removeListener(_onHorizontalScroll);
    }
    super.detach();
  }

  void _onHorizontalScroll() => markNeedsPaint();

  bool get _isStickyActive =>
      _freezeFirstColumn && childCount >= 2 && _columnWidths.isNotEmpty;

  double get _pinnedDx {
    if (!_isStickyActive || !_horizontalScroll.hasClients) return 0;
    final pos = _horizontalScroll.position;
    if (!pos.hasPixels) return 0;
    final maxDx = math.max(0.0, size.width - _columnWidths.first);
    return pos.pixels.clamp(0.0, maxDx);
  }

  @override
  void performLayout() {
    if (childCount == 0 || _columnWidths.isEmpty) {
      size = constraints.constrain(Size.zero);
      return;
    }

    var maxHeight = 0.0;
    var totalWidth = 0.0;
    var col = 0;
    var child = firstChild;
    while (child != null && col < _columnWidths.length) {
      final w = _columnWidths[col];
      child.layout(BoxConstraints.tightFor(width: w), parentUsesSize: true);
      if (child.size.height > maxHeight) maxHeight = child.size.height;
      totalWidth += w;
      col++;
      child = childAfter(child);
    }

    var x = 0.0;
    col = 0;
    child = firstChild;
    while (child != null && col < _columnWidths.length) {
      final w = _columnWidths[col];
      if ((child.size.height - maxHeight).abs() > 0.5) {
        child.layout(BoxConstraints.tight(Size(w, maxHeight)));
      }
      (child.parentData! as _TableViewerRowParentData).offset = Offset(x, 0);
      x += w;
      col++;
      child = childAfter(child);
    }

    size = constraints.constrain(Size(totalWidth, maxHeight));
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final first = firstChild;
    if (first == null) return;

    if (!_isStickyActive) {
      defaultPaint(context, offset);
      return;
    }

    var child = childAfter(first);
    while (child != null) {
      final data = child.parentData! as _TableViewerRowParentData;
      context.paintChild(child, offset + data.offset);
      child = childAfter(child);
    }

    final firstW = _columnWidths.first;
    final dx = _pinnedDx;
    final pinnedRect = Rect.fromLTWH(
      offset.dx + dx,
      offset.dy,
      firstW,
      size.height,
    );
    context.canvas.drawRect(
      pinnedRect,
      Paint()..color = _pinnedBackgroundColor,
    );
    context.paintChild(first, offset + Offset(dx, 0));

    final dividerX = offset.dx + dx + firstW;
    context.canvas.drawLine(
      Offset(dividerX - 0.5, offset.dy),
      Offset(dividerX - 0.5, offset.dy + size.height),
      Paint()
        ..color = _dividerColor
        ..strokeWidth = 1,
    );
    if (dx > 0.5) {
      final shadowRect = Rect.fromLTWH(dividerX, offset.dy, 10, size.height);
      final shadowPaint = Paint()
        ..shader = LinearGradient(
          colors: [
            _shadowColor.withValues(alpha: 0.16),
            _shadowColor.withValues(alpha: 0),
          ],
        ).createShader(shadowRect);
      context.canvas.drawRect(shadowRect, shadowPaint);
    }
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    if (_isStickyActive && identical(child, firstChild)) {
      transform.translateByDouble(_pinnedDx, 0.0, 0.0, 1.0);
      return;
    }
    super.applyPaintTransform(child, transform);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final first = firstChild;
    if (first == null) return false;

    if (!_isStickyActive) {
      return defaultHitTestChildren(result, position: position);
    }

    final firstW = _columnWidths.first;
    final dx = _pinnedDx;
    if (position.dx >= dx && position.dx <= dx + firstW) {
      result.addWithPaintOffset(
        offset: Offset(dx, 0),
        position: position,
        hitTest: (BoxHitTestResult res, Offset transformed) =>
            first.hitTest(res, position: transformed),
      );
      return true;
    }

    var child = lastChild;
    while (child != null && !identical(child, first)) {
      final data = child.parentData! as _TableViewerRowParentData;
      final hit = result.addWithPaintOffset(
        offset: data.offset,
        position: position,
        hitTest: (BoxHitTestResult res, Offset transformed) =>
            child!.hitTest(res, position: transformed),
      );
      if (hit) return true;
      child = childBefore(child);
    }
    return false;
  }
}
