import 'dart:async';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../settings/settings_model.dart';
import '../../settings/settings_renderer.dart';

import 'package:m3e_ui/m3e_ui.dart';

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

  /// 内容最大宽度。为 null 时铺满页面。
  final double? maxContentWidth;

  /// 嵌入已有表单外壳，沿用分组、搜索定位和设置项渲染。
  final bool embedded;

  const SettingsGroupPage({
    super.key,
    required this.title,
    required this.groupsBuilder,
    this.highlightId,
    this.actions,
    this.maxContentWidth,
    this.embedded = false,
  });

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
    final key = _itemKeys[_highlightedId];
    if (key?.currentContext != null) {
      Scrollable.ensureVisible(
        key!.currentContext!,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeInOut,
        alignment: 0.3,
      );
    }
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
    final theme = Theme.of(context);
    final listView = ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      // 搜索跳转定位依赖 GlobalKey.currentContext,而懒加载列表不会为视口外
      // 的条目挂载 Element,ensureVisible 拿不到 context 会静默失败。带
      // highlightId 进来时强制全量布局(设置页条目有限,代价可控)保证可达。
      scrollCacheExtent: widget.highlightId != null
          ? const ScrollCacheExtent.pixels(double.maxFinite)
          : null,
      children: [
        for (final group in groups)
          if (_hasVisibleItems(group)) ...[
            if (group.title.isNotEmpty) ...[
              _buildSectionHeader(
                theme,
                group.title,
                group.icon,
                group.trailing,
              ),
              const SizedBox(height: 12),
            ],
            _buildGroupItems(theme, group),
            const SizedBox(height: 24),
          ],
      ],
    );

    final body = widget.maxContentWidth == null
        ? listView
        : Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: widget.maxContentWidth!),
              child: listView,
            ),
          );
    if (widget.embedded) return body;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title), actions: widget.actions),
      body: body,
    );
  }

  Widget _buildGroupItems(ThemeData theme, SettingsGroup group) {
    // 先按 isVisible 过滤（含 SwitchModel.enabledWhen / PlatformConditionalModel）：
    // 隐藏项若留在分段卡片组里会以零高占位，顶掉组尾的大圆角。
    final effectiveItems = group.items
        .where((item) => item.isVisible(ref))
        .toList();
    if (!group.wrapInCard) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (int i = 0; i < effectiveItems.length; i++) ...[
            if (i > 0) const SizedBox(height: 12),
            _buildItem(theme, effectiveItems[i]),
          ],
        ],
      );
    }

    return SegmentedCardGroup(
      children: [for (final item in effectiveItems) _buildItem(theme, item)],
    );
  }

  Widget _buildItem(ThemeData theme, SettingsModel item) {
    final model = item is PlatformConditionalModel ? item.inner : item;
    final key = _itemKeys.putIfAbsent(model.id, () => GlobalKey());
    final isHighlighted = _highlightedId == model.id;

    // 高亮底色与 ListTile 的 ink 由同一层 Material 绘制，避免底色遮住水波。
    return Material(
      key: key,
      animationDuration: const Duration(milliseconds: 500),
      color: isHighlighted
          ? theme.colorScheme.primaryContainer.withValues(alpha: 0.4)
          : Colors.transparent,
      child: SettingsRenderer(model: model, visibilityChecked: true),
    );
  }

  bool _hasVisibleItems(SettingsGroup group) {
    return group.items.any((item) => item.isVisible(ref));
  }

  Widget _buildSectionHeader(
    ThemeData theme,
    String title,
    AppIconSpec icon,
    Widget? trailing,
  ) {
    return Row(
      children: [
        AppIcon(icon, size: 18, color: context.emphasis.accent),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            title,
            style: theme.textTheme.titleSmall?.copyWith(
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        ?trailing,
      ],
    );
  }
}
