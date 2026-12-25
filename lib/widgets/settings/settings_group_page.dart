import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, ScrollCacheExtent;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import '../../providers/settings_list_style_provider.dart';
import '../../settings/settings_model.dart';
import '../../settings/settings_renderer.dart';
import 'settings_detail_guard.dart';
import 'settings_list_style.dart';
import 'settings_presentation.dart';
import 'settings_search_navigation.dart';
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
    this.isSubpage = false,
  });

  @override
  ConsumerState<SettingsGroupPage> createState() => _SettingsGroupPageState();
}

class _SettingsGroupPageState extends ConsumerState<SettingsGroupPage> {
  final Map<String, GlobalKey> _itemKeys = {};
  String? _highlightedId;
  bool _restoringPosition = false;
  Timer? _highlightTimer;

  /// 切换说明会改变上方各行的高度。按首个可见设置项的位置恢复视口，
  /// 不用固定的行高估算，也不影响搜索定位。
  void _preservePosition() {
    if (!mounted || _restoringPosition) return;
    for (final key in _itemKeys.values) {
      final box = key.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.attached || !box.hasSize) continue;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport == null) continue;
      final position = Scrollable.of(key.currentContext!).position;
      if (!position.hasContentDimensions || position.pixels <= 0) return;
      final top = viewport.getOffsetToReveal(box, 0).offset - position.pixels;
      if (top < 0 || top >= position.viewportDimension) continue;
      _restoringPosition = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        setState(() => _restoringPosition = false);
        final current = key.currentContext?.findRenderObject();
        if (current is! RenderBox || !current.attached || !current.hasSize) {
          return;
        }
        final view = RenderAbstractViewport.maybeOf(current);
        if (view == null) return;
        final scroll = Scrollable.of(key.currentContext!).position;
        final target = view.getOffsetToReveal(current, 0).offset - top;
        scroll.jumpTo(
          target.clamp(scroll.minScrollExtent, scroll.maxScrollExtent),
        );
      });
      return;
    }
  }

  Future<void> _search(List<SettingsModel> items) async {
    final id = await SettingsPresentation.showPanel<String>(
      context: context,
      title: widget.title,
      builder: (_) => _SearchSettings(items: items),
    );
    if (id == null || !mounted) return;
    _highlightTimer?.cancel();
    setState(() => _highlightedId = id);
    WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToHighlight());
  }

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
    final visible = [
      for (final group in groups)
        (group, group.items.where((item) => item.isVisible(ref)).toList()),
    ];
    final items = [for (final (_, rows) in visible) ...rows];
    final hasDescriptions = items.any((item) => item.subtitle != null);
    final detailed = hasDescriptions && ref.watch(settingsDescriptionsProvider);
    if (hasDescriptions) {
      ref.listen(settingsDescriptionsProvider, (_, _) => _preservePosition());
    }
    final listView = ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      // 搜索跳转定位依赖 GlobalKey.currentContext,而懒加载列表不会为视口外
      // 的条目挂载 Element,ensureVisible 拿不到 context 会静默失败。带
      // highlightId 进来时强制全量布局(设置页条目有限,代价可控)保证可达。
      scrollCacheExtent:
          widget.highlightId != null ||
              _highlightedId != null ||
              _restoringPosition
          ? const ScrollCacheExtent.pixels(double.maxFinite)
          : null,
      children: [
        for (final (group, rows) in visible)
          if (rows.isNotEmpty) ...[
            if (group.title.isNotEmpty) ...[
              SettingsSectionHeader(
                title: group.title,
                icon: group.icon,
                trailing: group.trailing,
                fontWeight: FontWeight.w600,
              ),
              const SizedBox(height: 8),
            ],
            _buildGroupItems(theme, group, rows),
            const SizedBox(height: 18),
          ],
      ],
    );

    final surface = SettingsPresentation.of(context);
    final maxWidth =
        widget.maxContentWidth ??
        (surface.preciseInput ? SettingsPresentation.maxContentWidth : null);
    final body = SettingsListScope(
      showDescriptions: detailed,
      child: maxWidth == null
          ? listView
          : Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: maxWidth),
                child: listView,
              ),
            ),
    );
    final content = surface.preciseInput
        ? FluxTheme(
            data: FluxThemeBridge.of(context)
                .copyWith(density: FluxDensity.compact),
            child: body,
          )
        : body;
    if (widget.embedded) return content;
    return Scaffold(
      appBar: SettingsPresentation.appBar(
        context,
        title: widget.title,
        isSubpage: widget.isSubpage,
        actions: [
          ...?widget.actions,
          if (items.length > 1 &&
              SettingsDetailScope.maybeOf(context)?.hasSidebarSearch != true)
            IconButton(
              tooltip: MaterialLocalizations.of(context).searchFieldLabel,
              onPressed: () => _search(items),
              icon: AppIcon(AppIcons.magnifier),
            ),
          if (hasDescriptions) const SettingsListStyleButton(),
        ],
      ),
      body: content,
    );
  }

  Widget _buildGroupItems(
    ThemeData theme,
    SettingsGroup group,
    List<SettingsModel> effectiveItems,
  ) {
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
      gap: 2,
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
}

/// 复用设置定义的匹配逻辑，说明收起时也能搜到正文中的关键词。
class _SearchSettings extends StatefulWidget {
  const _SearchSettings({required this.items});
  final List<SettingsModel> items;

  @override
  State<_SearchSettings> createState() => _SearchSettingsState();
}

class _SearchSettingsState extends State<_SearchSettings> {
  final _search = SettingsSearchNavigation();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final query = _search.query;
    final results = widget.items.where((m) => m.matchesQuery(query)).toList();
    void select(SettingsModel item) => Navigator.of(context).pop(item.id);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InputFieldShell(
          radius: 16,
          child: _search.field(
            results: results,
            onSelect: select,
            builder: (submit) => TextField(
              controller: _search.controller,
              focusNode: _search.focusNode,
              autofocus: true,
              onChanged: (_) => setState(_search.reset),
              onSubmitted: submit,
              textInputAction: TextInputAction.search,
              decoration: InputDecoration(
                hintText: context.l10n.settings_searchHint,
                prefixIcon: AppIcon(AppIcons.magnifier),
              ),
            ),
          ),
        ),
        const SizedBox(height: 8),
        if (results.isEmpty)
          Padding(
            padding: const EdgeInsets.all(24),
            child: Text(context.l10n.settings_searchEmpty),
          )
        else
          Flexible(
            child: _search.list(
              shrinkWrap: true,
              count: results.length,
              itemBuilder: (index, selected) {
                final item = results[index];
                final colors = Theme.of(context).colorScheme;
                return ListTile(
                  selected: selected,
                  selectedColor: colors.onSecondaryContainer,
                  selectedTileColor: colors.secondaryContainer,
                  title: Text(item.title),
                  subtitle: item.subtitle == null
                      ? null
                      : Text(
                          item.subtitle!,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                  trailing: AppIcon(AppIcons.chevronRight),
                  onTap: () => select(item),
                );
              },
            ),
          ),
      ],
    );
  }
}
