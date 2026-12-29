import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../settings/settings_model.dart';
import '../../settings/settings_renderer.dart';
import 'settings_presentation.dart';
import 'settings_section_header.dart';

/// 通用数据驱动设置页
///
/// 接收 [SettingsGroup] 列表，渲染为 section header + 分段卡片 + SettingsRenderer 列表。
/// 支持通过 [highlightId] 滚动定位到指定设置项并高亮。
class SettingsGroupPage extends ConsumerStatefulWidget {
  final String title;
  final List<SettingsGroup> Function(BuildContext context) groupsBuilder;

  /// 搜索跳转时传入，用于定位高亮
  final String? highlightId;

  /// AppBar 右侧操作按钮
  final List<Widget>? actions;

  /// 内容最大宽度。桌面默认限制阅读行长。
  final double? maxContentWidth;

  /// 嵌入已有表单外壳，沿用分组、搜索定位和设置项渲染。
  final bool embedded;

  /// 嵌入分页时由外层传入顶栏实测高度，只作为列表开头的留白。
  final double topInset;

  /// 搜索可直达某个子页，侧栏分类名无法完整表达当前位置。
  final bool isSubpage;

  const SettingsGroupPage({
    super.key,
    required this.title,
    required this.groupsBuilder,
    this.highlightId,
    this.actions,
    this.maxContentWidth,
    this.embedded = false,
    this.topInset = 0,
    this.isSubpage = false,
  });

  /// 内嵌组合项沿用所在分组的外框，也可以在独立表单中自行提供外框。
  static SettingsGroupPage? maybeOf(BuildContext context) =>
      context.findAncestorWidgetOfExactType<SettingsGroupPage>();

  @override
  ConsumerState<SettingsGroupPage> createState() => _SettingsGroupPageState();
}

class _SettingsGroupPageState extends ConsumerState<SettingsGroupPage> {
  final Map<String, GlobalKey> _itemKeys = {};
  String? _highlightedId;
  Timer? _highlightTimer;

  @override
  void initState() {
    super.initState();
    if (widget.highlightId != null) {
      _highlightedId = widget.highlightId;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToHighlight());
    }
  }

  void _scrollToHighlight() {
    if (!mounted) return;
    SettingsPresentation.revealItem(_itemKeys[_highlightedId]?.currentContext);
    // 2 秒后清除高亮
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightedId = null);
    });
  }

  @override
  void dispose() {
    _highlightTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final groups = widget.groupsBuilder(context);
    final theme = FluxTheme.of(context);
    final defaultWidth = SettingsPresentation.defaultContentWidthOf(context);
    final desktop = defaultWidth != null;
    final inset = SettingsPresentation.pageInsetOf(context);
    final gap = SettingsPresentation.groupGapOf(context);
    final visible = [
      for (final group in groups)
        (group, group.items.where((item) => item.isVisible(ref)).toList()),
    ];
    final children = <Widget>[
      for (final (group, rows) in visible)
        if (rows.isNotEmpty) ...[
          if (_hasHeading(group, rows)) ...[
            SettingsSectionHeader(
              title: group.title,
              trailing: group.trailing,
              wrapActions: true,
            ),
            if (group.trailing == null) const SizedBox(height: 8),
          ],
          _buildGroupItems(theme, group, rows, desktop: desktop),
          if (group.footnote case final note? when note.isNotEmpty) ...[
            const SizedBox(height: 6),
            SettingsSectionNote(note),
          ],
          SizedBox(height: gap),
        ],
    ];
    Widget content(double topInset) {
      final listView = ListView(
        padding: EdgeInsets.fromLTRB(inset, 12 + topInset, inset, 12),
        // 搜索跳转定位依赖 GlobalKey.currentContext,而懒加载列表不会为视口外
        // 的条目挂载 Element,ensureVisible 拿不到 context 会静默失败。带
        // highlightId 进来时强制全量布局(设置页条目有限,代价可控)保证可达。
        scrollCacheExtent: _highlightedId != null
            ? const ScrollCacheExtent.pixels(double.maxFinite)
            : null,
        children: children,
      );

      final maxWidth = widget.maxContentWidth ?? defaultWidth;
      final body = maxWidth == null
          ? listView
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: listView,
              ),
            );
      return SettingsPresentation.withDensity(context, body);
    }

    if (widget.embedded) return content(widget.topInset);
    return SettingsScaffold(
      title: widget.title,
      maxContentWidth: widget.maxContentWidth,
      isSubpage: widget.isSubpage,
      actions: widget.actions ?? const [],
      scrollBody: content,
    );
  }

  bool _hasHeading(SettingsGroup group, List<SettingsModel> rows) {
    if (group.trailing != null) return true;
    if (group.title.isEmpty || group.title == widget.title) return false;
    if (rows.length != 1) return true;
    final row = rows.single;
    final item = row is PlatformConditionalModel ? row.inner : row;
    // 自定义项的搜索名称不一定呈现在页面上，不能用它推断标题重复。
    return item is CustomModel || item.title != group.title;
  }

  Widget _buildGroupItems(
    FluxThemeData theme,
    SettingsGroup group,
    List<SettingsModel> effectiveItems, {
    required bool desktop,
  }) {
    if (!group.wrapInCard) {
      final rows = [for (final item in effectiveItems) _buildItem(theme, item)];
      final columnWidth = group.desktopColumnMinWidth;
      final column = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 12,
        children: rows,
      );
      if (!desktop || columnWidth == null || rows.length < 2) return column;
      return LayoutBuilder(
        builder: (context, constraints) {
          const gap = 16.0;
          final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
          final width =
              (constraints.maxWidth - gap * (rows.length - 1)) / rows.length;
          if (width < columnWidth || width < columnWidth * scale) return column;
          return Row(
            spacing: gap,
            children: [for (final row in rows) Expanded(child: row)],
          );
        },
      );
    }

    return FluxListGroup(
      gap: desktop ? 2 : FluxListGroup.defaultGap,
      children: [for (final item in effectiveItems) _buildItem(theme, item)],
    );
  }

  Widget _buildItem(FluxThemeData theme, SettingsModel item) {
    final model = item is PlatformConditionalModel ? item.inner : item;
    final key = _itemKeys.putIfAbsent(model.id, () => GlobalKey());
    final isHighlighted = _highlightedId == model.id;

    // 高亮底色与 ListTile 的 ink 由同一层 Material 绘制，避免底色遮住水波。
    return FluxSurface(
      key: key,
      animationDuration: const Duration(milliseconds: 500),
      color: isHighlighted
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.4)
          : FluxSwatches.transparent,
      child: SettingsRenderer(model: model, visibilityChecked: true),
    );
  }
}
