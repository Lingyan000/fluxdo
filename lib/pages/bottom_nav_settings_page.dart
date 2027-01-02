import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/layout/navigation_preview_slots.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_section_header.dart';
import '../l10n/s.dart';
import '../navigation/nav_action_bus.dart';
import '../navigation/nav_entry.dart';
import '../navigation/nav_entry_registry.dart';
import '../navigation/nav_entries_provider.dart';
import '../providers/discourse_providers.dart';
import '../providers/preferences_provider.dart';
import '../services/toast_service.dart';
import '../settings/definitions/bottom_nav_defs.dart';
import '../settings/settings_model.dart';
import '../settings/settings_renderer.dart';
import '../utils/dialog_utils.dart';
import '../utils/responsive.dart';

/// 入口布局与外观共用实时预览。首页固定在首位，其他必备入口可移动。
class BottomNavSettingsPage extends ConsumerStatefulWidget {
  final String? highlightId;

  const BottomNavSettingsPage({super.key, this.highlightId});

  @override
  ConsumerState<BottomNavSettingsPage> createState() =>
      _BottomNavSettingsPageState();
}

class _BottomNavSettingsPageState extends ConsumerState<BottomNavSettingsPage> {
  static const int _minCount = 2;

  /// 搜索跳转定位:手势分组条目的锚点与高亮(与 SettingsGroupPage 同机制;
  /// 本页布局手写,不走 SettingsGroupPage,只能自备一份)
  final Map<String, GlobalKey> _itemKeys = {};
  String? _highlightedId;

  /// 手机横向底栏容易被挤,上限保守;平板竖排 rail 空间宽裕给到 7;
  /// 桌面宽屏干脆不设人为上限,放开到当前全部已注册入口数。
  int get _maxCount {
    switch (Responsive.getDeviceType(context)) {
      case DeviceType.mobile:
        return 5;
      case DeviceType.tablet:
        return 7;
      case DeviceType.desktop:
        return ref.read(navEntriesProvider).length;
    }
  }

  late List<String> _enabledIds;
  String _selectedId = NavEntryIds.home;
  String? _dragging;

  @override
  void initState() {
    super.initState();
    _enabledIds = List<String>.from(ref.read(preferencesProvider).bottomNavIds);
    _sanitize();
    if (widget.highlightId != null) {
      _highlightedId = widget.highlightId;
      WidgetsBinding.instance.addPostFrameCallback((_) => _scrollToHighlight());
    }
  }

  void _scrollToHighlight() {
    SettingsPresentation.revealItem(_itemKeys[_highlightedId]?.currentContext);
    Future.delayed(const Duration(seconds: 2), () {
      if (mounted) setState(() => _highlightedId = null);
    });
  }

  /// 校验 + 首页锁 0 位
  void _sanitize() {
    final all = ref.read(navEntriesProvider);
    final byId = {for (final e in all) e.id: e};
    final locked = NavEntryRegistry.lockedIds();

    final cleaned = <String>[];
    final seen = <String>{};

    // 首页永远第一位
    const homeId = NavEntryIds.home;
    if (byId.containsKey(homeId)) {
      cleaned.add(homeId);
      seen.add(homeId);
    }

    for (final id in _enabledIds) {
      if (id == homeId) continue;
      if (!byId.containsKey(id) && !isPluginNavigationId(id)) continue;
      if (seen.contains(id)) continue;
      cleaned.add(id);
      seen.add(id);
    }

    // 补 locked（profile 等）
    for (final id in locked) {
      if (seen.contains(id)) continue;
      cleaned.add(id);
      seen.add(id);
    }

    _enabledIds = cleaned;
  }

  Future<void> _persist() async {
    await ref
        .read(preferencesProvider.notifier)
        .setBottomNavIds(List<String>.from(_enabledIds));
  }

  void _onReorder(int oldIndex, int newIndex) {
    if (oldIndex == 0 || newIndex == 0) return;
    setState(() {
      final item = _enabledIds.removeAt(oldIndex);
      _enabledIds.insert(newIndex, item);
      _selectedId = item;
      _dragging = null;
    });
    if (oldIndex != newIndex) _persist();
  }

  Future<void> _addEntry(NavEntry entry) async {
    if (_enabledIds.length >= _maxCount) {
      ToastService.showInfo(S.current.bottomNav_editorMaxReached(_maxCount));
      return;
    }
    setState(() {
      _enabledIds.add(entry.id);
      _selectedId = entry.id;
    });
    await _persist();
  }

  Future<void> _removeEntry(NavEntry entry) async {
    if (entry.locked) return;
    if (_enabledIds.length <= _minCount) {
      ToastService.showInfo(S.current.bottomNav_editorMinReached(_minCount));
      return;
    }
    setState(() {
      final index = _enabledIds.indexOf(entry.id);
      _enabledIds.removeAt(index);
      _selectedId = _enabledIds[index.clamp(0, _enabledIds.length - 1)];
    });
    await _persist();
  }

  Future<void> _restoreDefault() async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (ctx) => FluxAlertDialog(
        title: Text(ctx.l10n.bottomNav_editorRestoreDefault),
        content: Text(ctx.l10n.bottomNav_editorRestoreDefaultConfirm),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(ctx.l10n.common_cancel),
          ),
          FluxButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ctx.l10n.common_confirm),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _enabledIds = NavEntryRegistry.defaultBottomNavIds();
      _selectedId = NavEntryIds.home;
    });
    await _persist();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = FluxTheme.of(context);
    final user = ref.watch(currentUserProvider).value;

    final registered = ref.watch(navEntriesProvider);
    final all = [
      ...registered,
      for (final id in _enabledIds)
        if (isPluginNavigationId(id) &&
            !registered.any((entry) => entry.id == id))
          NavEntry(
            id: id,
            kind: NavEntryKind.page,
            icon: AppIcons.plugin,
            label: (_) => l10n.metaverse_navigationUnavailable,
            description: (_) => id,
            available: false,
          ),
    ];
    final byId = {for (final e in all) e.id: e};
    final enabled = _enabledIds
        .map((id) => byId[id])
        .whereType<NavEntry>()
        .toList();
    final available = all.where((e) => !_enabledIds.contains(e.id)).toList();
    final inset = SettingsPresentation.pageInsetOf(context);
    final gap = SettingsPresentation.groupGapOf(context);
    final groups = buildBottomNavGroups(context);

    return SettingsScaffold(
      title: l10n.bottomNav_title,
      actions: [
        SettingsPresentation.restoreAction(
          context,
          label: l10n.bottomNav_editorRestoreDefault,
          onPressed: _restoreDefault,
        ),
      ],
      scrollBody: (topInset) => ListView(
        padding: EdgeInsets.only(top: topInset + 12, bottom: 12),
        // 搜索定位目标(手势分组)在页尾,懒加载不挂载会导致 ensureVisible
        // 拿不到 context;带 highlightId 时强制全量布局(与 SettingsGroupPage 同策)
        scrollCacheExtent: widget.highlightId != null
            ? const ScrollCacheExtent.pixels(double.maxFinite)
            : null,
        children: [
          _PreviewBar(
            inset: inset,
            count: Text(
              '${enabled.length} / $_maxCount',
              semanticsLabel: l10n.bottomNav_editorEnabledHint(
                enabled.length,
                _minCount,
                _maxCount,
              ),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colors.secondary,
              ),
            ),
            entries: enabled,
            selectedId: _selectedId,
            draggedId: _dragging,
            onDragChanged: (id) {
              if (mounted) setState(() => _dragging = id);
            },
            onSelect: (id) => setState(() => _selectedId = id),
            onReorder: _onReorder,
            onRemove: _removeEntry,
          ),
          SizedBox(height: gap),
          _PreferenceGroup(
            group: groups.first,
            itemKeys: _itemKeys,
            highlightedId: _highlightedId,
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(inset, 0, inset, 8),
            child: SettingsSectionHeader(title: l10n.bottomNav_editorAvailable),
          ),
          if (available.isEmpty)
            Padding(
              padding: EdgeInsets.symmetric(
                horizontal: inset + FluxSpacing.medium,
              ),
              child: Text(
                l10n.bottomNav_editorEmptyAvailable,
                style: theme.textTheme.bodySmall?.copyWith(
                  color: theme.colors.secondary,
                ),
              ),
            ),
          if (available.isNotEmpty)
            Padding(
              padding: EdgeInsets.symmetric(horizontal: inset),
              child: FluxListGroup(
                children: [
                  for (final entry in available)
                    _AvailableTile(
                      entry: entry,
                      canAdd:
                          NavEntryRegistry.isAvailable(entry, user) &&
                          enabled.length < _maxCount,
                      needsLogin: entry.requiresLogin && user == null,
                      onAdd: () => _addEntry(entry),
                    ),
                ],
              ),
            ),
          SizedBox(height: gap),
          for (final group in groups.skip(1))
            _PreferenceGroup(
              group: group,
              itemKeys: _itemKeys,
              highlightedId: _highlightedId,
            ),
        ],
      ),
    );
  }
}

/// 预览只编辑本地入口顺序，不派发真实导航、快捷动作或未读请求。
class _PreviewBar extends ConsumerWidget {
  const _PreviewBar({
    required this.inset,
    required this.count,
    required this.entries,
    required this.selectedId,
    required this.draggedId,
    required this.onDragChanged,
    required this.onSelect,
    required this.onReorder,
    required this.onRemove,
  });

  final double inset;
  final Widget count;
  final List<NavEntry> entries;
  final String selectedId;
  final String? draggedId;
  final ValueChanged<String?> onDragChanged;
  final ValueChanged<String> onSelect;
  final ReorderCallback onReorder;
  final ValueChanged<NavEntry> onRemove;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    final floating = ref.watch(
      preferencesProvider.select((p) => p.bottomNavFloating),
    );
    final labelMode = ref.watch(
      preferencesProvider.select((p) => p.bottomNavLabelMode),
    );
    // 拖动时只改变栏内预览，松手后再更新下方操作，取消则保留原来的选中项。
    final dragging = draggedId != null;
    final selected = entries.firstWhere((e) => e.id == selectedId);
    final previewId = draggedId ?? selectedId;
    final selectedIndex = entries.indexWhere((e) => e.id == previewId);
    Widget bar({bool scrollable = false}) => FluxNavigationBar(
      floating: floating,
      labelMode: labelMode,
      selectedIndex: selectedIndex,
      showIndicator: !dragging,
      onDestinationSelected: (index) {
        if (!dragging) onSelect(entries[index].id);
      },
      destinations: [
        for (final entry in entries)
          FluxDestination(
            id: entry.id,
            label: entry.label(context),
            icon: IconTheme.merge(
              data: IconThemeData(fill: entry.id == previewId ? 1 : 0),
              child: entry.baseIcon,
            ),
          ),
      ],
      destinationLayoutBuilder: (context, items) => NavigationPreviewSlots(
        ids: [for (final entry in entries) entry.id],
        scrollable: scrollable,
        onDragChanged: onDragChanged,
        onReorder: onReorder,
        children: items,
      ),
    );
    final hintStyle = theme.textTheme.bodySmall?.copyWith(
      color: theme.colors.secondary,
    );
    final showHint = selected.id == NavEntryIds.home;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.only(
            bottom: floating ? 0 : FluxNavigationBar.floatingMargin.bottom,
          ),
          child: MediaQuery.removePadding(
            context: context,
            removeLeft: true,
            removeTop: true,
            removeRight: true,
            removeBottom: true,
            child: LayoutBuilder(
              builder: (context, constraints) {
                // 在窄窗中打开来自宽屏的配置时保留全部入口和触控宽度。
                final width = floating
                    ? FluxNavigationBar.minimumFloatingWidth(
                            entries.length,
                            labelMode,
                          ) +
                          FluxNavigationBar.floatingMargin.horizontal
                    : entries.length * FluxSpacing.touchTarget;
                if (width <= constraints.maxWidth) return bar();
                return SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  clipBehavior: Clip.none,
                  child: SizedBox(width: width, child: bar(scrollable: true)),
                );
              },
            ),
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: inset + FluxSpacing.medium),
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              minHeight: FluxSpacing.touchTarget,
            ),
            // 为多行提示保留空间，切换入口时下方设置保持原位。
            child: Stack(
              alignment: AlignmentDirectional.centerStart,
              children: [
                Visibility(
                  visible: showHint,
                  maintainSize: true,
                  maintainAnimation: true,
                  maintainState: true,
                  child: Row(
                    spacing: FluxSpacing.small,
                    children: [
                      Expanded(
                        child: Text(
                          l10n.bottomNav_editorPreviewHint,
                          style: hintStyle,
                        ),
                      ),
                      count,
                    ],
                  ),
                ),
                if (!showHint)
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          selected.label(context),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium,
                        ),
                      ),
                      if (selected.locked)
                        Expanded(
                          child: Text(
                            l10n.bottomNav_editorLockedHint,
                            textAlign: TextAlign.end,
                            style: hintStyle,
                          ),
                        )
                      else
                        FluxButton(
                          variant: FluxButtonVariant.plain,
                          icon: AppIcon(AppIcons.minusCircle, size: 18),
                          onPressed: dragging ? null : () => onRemove(selected),
                          child: Text(l10n.common_remove),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _AvailableTile extends StatelessWidget {
  const _AvailableTile({
    required this.entry,
    required this.canAdd,
    required this.needsLogin,
    required this.onAdd,
  });

  final NavEntry entry;
  final bool canAdd;
  final bool needsLogin;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return FluxListRow(
      leading: IconTheme.merge(
        data: const IconThemeData(fill: 0),
        child: entry.baseIcon,
      ),
      title: Text(entry.label(context)),
      subtitle: needsLogin
          ? Text(
              context.l10n.bottomNav_editorRequiresLogin,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            )
          : entry.description == null
          ? null
          : Text(entry.description!(context)),
      trailing: FluxIconButton(
        icon: AppIcon(
          AppIcons.plusCircle,
          color: canAdd
              ? theme.colorScheme.primary
              : theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
        ),
        onPressed: canAdd ? onAdd : null,
      ),
      onTap: canAdd ? onAdd : null,
    );
  }
}

/// 设置分组：读取 [buildBottomNavGroups] 的 SettingsGroup，
/// 用 SettingsRenderer 渲染 items（先按可见性过滤，避免隐藏项零高占位
/// 顶掉分段卡片组尾的大圆角）
class _PreferenceGroup extends ConsumerWidget {
  const _PreferenceGroup({
    required this.group,
    required this.itemKeys,
    required this.highlightedId,
  });
  final SettingsGroup group;
  final Map<String, GlobalKey> itemKeys;
  final String? highlightedId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = FluxTheme.of(context);
    // 隐藏项（如依赖前置开关的条目）不进卡片组，否则零高占位会顶掉
    // 组尾的大圆角（FluxListGroup 按位置分配圆角）
    final visibleItems = group.items
        .where((item) => item.isVisible(ref))
        .toList();
    if (visibleItems.isEmpty) return const SizedBox.shrink();
    final inset = SettingsPresentation.pageInsetOf(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(
            inset,
            0,
            inset,
            group.trailing == null ? 8 : 0,
          ),
          child: SettingsSectionHeader(
            title: group.title,
            trailing: group.trailing,
          ),
        ),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: inset),
          child: FluxListGroup(
            children: [
              for (final item in visibleItems)
                AnimatedContainer(
                  key: itemKeys.putIfAbsent(item.id, () => GlobalKey()),
                  duration: const Duration(milliseconds: 500),
                  color: highlightedId == item.id
                      ? theme.colorScheme.primaryContainer.withValues(
                          alpha: 0.4,
                        )
                      : FluxSwatches.transparent,
                  child: SettingsRenderer(model: item),
                ),
            ],
          ),
        ),
        SizedBox(height: SettingsPresentation.groupGapOf(context)),
      ],
    );
  }
}
