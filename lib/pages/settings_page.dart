import 'package:material_ui/material_ui.dart';
import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:m3e_ui/m3e_ui.dart';

import '../l10n/s.dart';
import '../models/shortcut_binding.dart';
import '../providers/shortcut_provider.dart';
import '../providers/theme_provider.dart';
import '../settings/search/settings_search_index.dart';
import '../utils/appearance_warmup.dart';
import '../utils/dialog_utils.dart';
import '../utils/idle_task.dart';
import '../utils/platform_utils.dart';
import '../utils/responsive.dart';

import '../widgets/esc_fallback_observer.dart';
import '../widgets/layout/master_detail_layout.dart';
import '../widgets/settings/settings_detail_guard.dart';
import '../widgets/settings/settings_presentation.dart';
import '../widgets/settings/settings_search_navigation.dart';

class SettingsPage extends ConsumerStatefulWidget {
  static double get parallelMasterWidth => PlatformUtils.isDesktop
      ? PaneBreakpoints.desktopSettingsMasterWidth
      : PaneBreakpoints.settingsMasterWidth;
  static const double parallelMinDetailWidth =
      PaneBreakpoints.settingsMinDetailWidth;

  /// 平行视界嵌入模式：AppBar 用 [onEmbeddedBack] 关闭当前层，而不是
  /// Navigator pop（嵌入面板不在 Navigator 路由栈里）。页面自身宽度
  /// 足够时，子设置页会进入右侧的独立 Navigator；窄屏仍全屏 push。
  final bool embeddedMode;
  final VoidCallback? onEmbeddedBack;

  /// 宿主 tab 是否活跃(嵌入模式下用于 surface 注册失活:IndexedStack
  /// 常驻页共享根路由,非活跃 tab 的注册会截胡活跃 tab 的按键)。
  final bool parentActive;

  final bool _inDialog;

  const SettingsPage({
    super.key,
    this.embeddedMode = false,
    this.onEmbeddedBack,
    this.parentActive = true,
  }) : _inDialog = false;

  const SettingsPage._dialog()
    : _inDialog = true,
      parentActive = true,
      embeddedMode = false,
      onEmbeddedBack = null;

  /// 个人页和快捷键共用根弹窗，设置内部导航不改动背后的页面栈。
  static Future<void> showDesktopDialog(BuildContext context) =>
      showAppDialog<void>(
        context: context,
        routeSettings: const RouteSettings(name: 'settings'),
        builder: (dialog) => Dialog(
          insetPadding: const EdgeInsets.all(20),
          shape: RoundedSuperellipseBorder(
            borderRadius: dialog.shapes.borderRadius(24),
          ),
          backgroundColor: Theme.of(dialog).colorScheme.surface,
          clipBehavior: Clip.antiAlias,
          child: const SizedBox(
            width: 980,
            height: 740,
            child: SettingsPage._dialog(),
          ),
        ),
      );

  @visibleForTesting
  static bool canShowParallelFor(BuildContext context) {
    return MasterDetailLayout.canShowBothPanesFor(
      context,
      masterWidth: parallelMasterWidth,
      minDetailWidth: parallelMinDetailWidth,
    );
  }

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  static const _searchInset = 12.0;
  static const _sidebarSearchHeight =
      SettingsPresentation.barHeight - 2 * _searchInset;

  IdleTaskHandle? _warmup;
  final _routeInteractionObserver = RouteInteractionObserver();
  final _escFallbackObserver = EscFallbackObserver();
  final _search = SettingsSearchNavigation();
  final _detailNavigatorKey = GlobalKey<NavigatorState>();
  final _guards = SettingsDetailGuards();
  // 弹窗的分类本身就是右栏根页。切换分类无需经过一个空白页。
  late final _dialogRoot =
      ValueNotifier<({SettingsCategory category, String? highlightId})>((
        category: SettingsCategory.values.first,
        highlightId: null,
      ));
  bool _showDirectory = false;
  bool _focusOnReveal = false;
  bool _hasParallelNavigator = false;
  bool _switching = false;
  ({SettingsCategory category, Route<void> route, bool fromSearch})? _selection;
  bool get _sidebar => _hasParallelNavigator && PlatformUtils.isDesktop;
  bool get _active => !widget.embeddedMode || widget.parentActive;
  bool get _backToDetail =>
      _active && _selection != null && (_sidebar || !_hasParallelNavigator);
  ShortcutScopeBinding? _shortcuts;
  late final ShortcutSurfaceBinding _shortcutSurfaceBinding =
      ShortcutSurfaceBinding(
        ref: ref,
        id: ShortcutSurfaceIds.settings,
        triggerAction: ShortcutAction.openSettings,
        kind: widget._inDialog
            ? ShortcutSurfaceKind.overlay
            : ShortcutSurfaceKind.route,
        repeatBehavior: ShortcutSurfaceRepeatBehavior.reveal,
        passthroughActions: widget._inDialog
            ? const {ShortcutAction.openSearch}
            : ShortcutSurfaceActionSets.globalRoutePassthrough,
        // 嵌入在 IndexedStack 常驻 tab 里时,宿主不活跃则本 surface 不
        // 参与分发(否则 blocksShortcuts 会拦掉其他 tab 的按键)。
        enabled: () => _active,
      );
  ModalRoute<dynamic>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 弹窗已经直接展示外观页。触控端等入场结束再预热，避免转场中反复调度空闲任务。
    if (!widget._inDialog) {
      _warmup?.cancel();
      _warmup = scheduleIdleTask(() {
        if (!mounted) return;
        AppearanceWarmup.schedule(
          themeState: ref.read(themeProvider),
          brightness: Theme.of(context).brightness,
        );
      });
    }
    final route = ModalRoute.of(context);
    if (route == null || identical(route, _route)) return;
    _route = route;
    _registerSearchShortcut();
    _shortcutSurfaceBinding.registerDeferred(
      context,
      onClose: () => Navigator.of(context).maybePop(),
      onFocus: _revealSelf,
    );
  }

  @override
  void reassemble() {
    super.reassemble();
    // 热重载可能替换输入框的焦点节点，但保留弹窗路由与快捷键登记。
    _registerSearchShortcut();
  }

  void _registerSearchShortcut() {
    final route = _route;
    if (!PlatformUtils.isDesktop || route == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _route != route) return;
      _shortcuts ??= ShortcutScopeBinding(
        ref: ref,
        scope: ShortcutScope.context,
        enabled: () => mounted && _active && (_sidebar || widget._inDialog),
      );
      _shortcuts!.registerForRoute(route, {
        ShortcutAction.openSearch: _focusSearch,
      });
    });
  }

  void _focusSearch() {
    if (_switching) return;
    if (widget._inDialog && !_sidebar && !_showDirectory) {
      _showDirectoryIfAllowed(focusSearch: true);
      return;
    }
    _search.focusNode.requestFocus();
  }

  void _revealSelf() {
    final route = _route;
    final navigator = route?.navigator;
    if (route == null || navigator == null || route.isCurrent) return;
    navigator.popUntil((candidate) => identical(candidate, route));
  }

  void _cleanupDetailEscFallbackEntries() {
    EscFallbackObserver.removeAllForNavigator(_detailNavigatorKey.currentState);
    _escFallbackObserver.detach();
  }

  @override
  void dispose() {
    _cleanupDetailEscFallbackEntries();
    _warmup?.cancel();
    _shortcuts?.disposeDeferred();
    _shortcutSurfaceBinding.disposeDeferred();
    if (widget._inDialog) _dialogRoot.dispose();
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final wide = widget._inDialog || SettingsPage.canShowParallelFor(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        // 根弹窗不占用主界面的导航栏宽度，只看弹窗本身的可用空间。
        final both =
            wide &&
            constraints.maxWidth >=
                SettingsPage.parallelMasterWidth +
                    SettingsPage.parallelMinDetailWidth;
        _hasParallelNavigator = both;
        if (widget._inDialog) {
          if (both) _showDirectory = false;
          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _closeDialog();
            },
            child: AppBarTheme(
              data: theme.appBarTheme.copyWith(
                centerTitle: false,
                titleTextStyle: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                  color: theme.colorScheme.onSurface,
                ),
                // 含搜索、标签栏等自有工具栏的详情同样要让出关闭按钮的位置。
                toolbarHeight: both ? SettingsPresentation.barHeight : null,
                actionsPadding: both
                    ? const EdgeInsetsDirectional.only(
                        end: SettingsPresentation.closeExtent,
                      )
                    : null,
              ),
              child: Column(
                children: [
                  if (!both)
                    Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        16,
                        8,
                        12,
                        8,
                      ),
                      child: Row(
                        children: [
                          if (!_showDirectory)
                            BackButton(onPressed: _returnToDirectory),
                          Expanded(
                            child: SettingsPanelHeader(
                              title: l10n.settings_title,
                            ),
                          ),
                        ],
                      ),
                    ),
                  Expanded(
                    key: const ValueKey('settings-body'),
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        _panes(theme, l10n, both, !both && !_showDirectory),
                        // 关闭入口属于整窗，内层页面切换、返回或滚动时保持原位。
                        if (both)
                          const PositionedDirectional(
                            top: 0,
                            end: 0,
                            width: SettingsPresentation.closeExtent,
                            height: SettingsPresentation.barHeight,
                            child: Center(child: SettingsPanelCloseButton()),
                          ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        final projecting = !both && _selection != null;
        if (!both && !projecting) {
          if (_detailNavigatorKey.currentState != null) {
            _cleanupDetailEscFallbackEntries();
          }
          return _buildSettingsScaffold(theme, l10n);
        }
        return PopScope(
          canPop: !_backToDetail,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop && _backToDetail) {
              _detailNavigatorKey.currentState?.maybePop();
            }
          },
          child: _panes(theme, l10n, both, projecting),
        );
      },
    );
  }

  Future<void> _returnToDirectory() async {
    final nav = _detailNavigatorKey.currentState;
    if (nav != null && nav.canPop()) {
      await nav.maybePop();
      return;
    }
    await _showDirectoryIfAllowed();
  }

  Future<void> _showDirectoryIfAllowed({bool focusSearch = false}) async {
    if (await _guards.canLeave() && mounted && !_hasParallelNavigator) {
      _cleanupDetailEscFallbackEntries();
      setState(() {
        _showDirectory = true;
        _focusOnReveal = focusSearch;
      });
    }
  }

  Future<void> _closeDialog() async {
    if (_switching) return;
    _switching = true;
    try {
      if (await _guards.canLeave() && mounted && _route?.isCurrent == true) {
        Navigator.of(context).pop();
      }
    } finally {
      _switching = false;
    }
  }

  SettingsDestination get _dialogCategory =>
      buildSettingsDestinations(context)
          .firstWhere((item) => item.category == _dialogRoot.value.category);

  void _openDialogCategory() => _openSettingsPage(_dialogCategory);

  Widget _panes(
    ThemeData theme,
    AppLocalizations l10n,
    bool both,
    bool projecting,
  ) {
    return MasterDetailLayout(
      showBothPanes: both,
      projectDetailWhenNarrow: projecting,
      masterWidth: SettingsPage.parallelMasterWidth,
      minDetailWidth: SettingsPage.parallelMinDetailWidth,
      resizableMaster: false,
      showDivider: !widget._inDialog,
      master: Builder(
        builder: (context) {
          // 目录刚滑回时仍被分栏禁止聚焦。等它可交互后再处理这一次快捷键。
          if (_focusOnReveal && TickerMode.valuesOf(context).enabled) {
            _focusOnReveal = false;
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted &&
                  _route?.isCurrent == true &&
                  (_showDirectory || _sidebar)) {
                _search.focusNode.requestFocus();
              }
            });
          }
          return _buildSettingsScaffold(theme, l10n);
        },
      ),
      // 内栏的遮罩只屏蔽右侧语义，左侧分类仍可供读屏访问。
      detail: Semantics(
        container: true,
        explicitChildNodes: true,
        child: SettingsDetailScope(
          guards: _guards,
          hasSidebarSearch: _sidebar,
          dialogCategory: widget._inDialog && _sidebar
              ? (name: _dialogCategory.displayName, open: _openDialogCategory)
              : null,
          child: Navigator(
            key: _detailNavigatorKey,
            observers: [_routeInteractionObserver, _escFallbackObserver],
            onGenerateRoute: (_) => InteractionPageRoute(
              settings: RouteSettings(
                name: widget._inDialog
                    ? 'settings-category'
                    : 'settings-detail-empty',
              ),
              builder: _buildDetailRoot,
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildDetailRoot(BuildContext context) {
    if (!widget._inDialog) {
      return Scaffold(
        body: MasterDetailEmptyState(
          icon: AppIcons.settings,
          iconSize: 56,
          iconSpacing: 12,
          message: context.l10n.settings_selectHint,
        ),
      );
    }
    return ValueListenableBuilder(
      valueListenable: _dialogRoot,
      builder: (context, target, _) {
        final destination = buildSettingsDestinations(context)
            .firstWhere((item) => item.category == target.category);
        return KeyedSubtree(
          key: ValueKey(target),
          child: destination.pageBuilder(highlightId: target.highlightId),
        );
      },
    );
  }

  Widget _buildSettingsScaffold(ThemeData theme, AppLocalizations l10n) {
    final dialogSidebar = widget._inDialog && _sidebar;
    final searchHeight = dialogSidebar ? _sidebarSearchHeight : 40.0;
    final background = widget._inDialog
        ? theme.colorScheme.surfaceContainerLow
        : _sidebar
        ? PageBackgroundScope.contentColor(
            context,
            theme.colorScheme.surfaceContainerLow,
          )
        : null;
    final q = _search.query.toLowerCase();
    final results = q.isEmpty
        ? null
        : buildSearchIndex(context)
              .where((r) => r.model.matchesQuery(q))
              .toList();
    return Scaffold(
      backgroundColor: background,
      appBar: widget._inDialog
          ? null
          : AppBar(
              backgroundColor: background,
              centerTitle: _sidebar ? false : null,
              title: Text(l10n.settings_title),
              // embeddedMode 但 onEmbeddedBack 为空（master 面板"上一层预览"，
              // 非当前可交互栈顶）时不能塞 BackButton——BackButton(onPressed:
              // null) 会退化成默认 Navigator.maybePop()，直接捅穿到应用根导航
              // 栈（见 user_profile_page.dart 同类修复的注释）。
              automaticallyImplyLeading: !widget.embeddedMode,
              leading: widget.embeddedMode && widget.onEmbeddedBack != null
                  ? BackButton(
                      onPressed: _backToDetail
                          ? () => _detailNavigatorKey.currentState?.maybePop()
                          : widget.onEmbeddedBack,
                    )
                  : null,
            ),
      body: Column(
        children: [
          // 搜索栏
          FluxScrollDivider(
            enabled: dialogSidebar && (results == null || results.isNotEmpty),
            child: Padding(
              padding: dialogSidebar
                  ? const EdgeInsets.all(_searchInset)
                  : _sidebar
                  ? const EdgeInsets.fromLTRB(12, 4, 12, 12)
                  : const EdgeInsets.fromLTRB(16, 4, 16, 8),
              child: InputFieldShell(
                height: dialogSidebar ? _sidebarSearchHeight : null,
                radius: _sidebar ? 12 : 24,
                color: _sidebar
                    ? theme.colorScheme.surfaceContainerLowest
                    : theme.colorScheme.surfaceContainerHighest.withValues(
                        alpha: 0.4,
                      ),
                child: _search.field(
                  results: results,
                  onSelect: _openResult,
                  builder: (submit) => TextField(
                    controller: _search.controller,
                    focusNode: _search.focusNode,
                    onChanged: (_) => setState(_search.reset),
                    onSubmitted: PlatformUtils.isDesktop && results != null
                        ? submit
                        : null,
                    textAlignVertical: TextAlignVertical.center,
                    decoration: InputDecoration(
                      hintText: l10n.settings_searchHint,
                      hintStyle: dialogSidebar
                          ? theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            )
                          : null,
                      prefixIcon: AppIcon(
                        AppIcons.magnifier,
                        size: _sidebar ? 18 : 20,
                        color: dialogSidebar
                            ? theme.colorScheme.onSurfaceVariant
                            : null,
                      ),
                      prefixIconConstraints: _sidebar
                          ? const BoxConstraints.tightFor(width: 38)
                          : null,
                      // 快捷键提示在聚焦时消失。保持尾部槽高度，避免桌面紧凑布局将整行上移。
                      suffixIconConstraints: _sidebar
                          ? BoxConstraints(
                              minWidth: 36,
                              maxWidth: 54,
                              minHeight: searchHeight,
                              maxHeight: searchHeight,
                            )
                          : null,
                      suffixIcon: q.isNotEmpty
                          ? IconButton(
                              icon: AppIcon(AppIcons.close, size: 18),
                              onPressed: () => setState(_search.clear),
                            )
                          : _sidebar
                          ? ListenableBuilder(
                              listenable: _search.focusNode,
                              builder: (_, hint) => _search.focusNode.hasFocus
                                  ? const SizedBox.shrink()
                                  : hint!,
                              child: const _SearchShortcutHint(),
                            )
                          : null,
                      contentPadding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 10,
                      ),
                      isDense: true,
                    ),
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
              ),
            ),
          ),
          // 内容区域
          Expanded(
            child: results == null
                ? _buildCategoryList()
                : _buildSearchResults(theme, results),
          ),
        ],
      ),
    );
  }

  void _openResult(SettingsSearchResult result) =>
      _openSettingsPage(result.destination, highlightId: result.model.id);

  Future<void> _openSettingsPage(
    SettingsDestination destination, {
    String? highlightId,
  }) async {
    Widget builder(BuildContext context) =>
        destination.pageBuilder(highlightId: highlightId);
    final navigator = _detailNavigatorKey.currentState;
    if (widget._inDialog && navigator == null) {
      if (highlightId != null) _search.clear();
      _dialogRoot.value = (
        category: destination.category,
        highlightId: highlightId,
      );
      setState(() => _showDirectory = false);
      return;
    }
    if (navigator == null || (!_hasParallelNavigator && !widget._inDialog)) {
      Navigator.push(context, InteractionPageRoute(builder: builder));
      return;
    }
    if (_switching) return;
    if (widget._inDialog &&
        highlightId == null &&
        _dialogRoot.value ==
            (category: destination.category, highlightId: null) &&
        !navigator.canPop()) {
      if (_showDirectory) setState(() => _showDirectory = false);
      return;
    }
    // 搜索可能直接进入分类下的二级页面，再点目录应能回到分类首页。
    if (_sidebar &&
        highlightId == null &&
        _selection?.fromSearch == false &&
        _selection?.category == destination.category &&
        _selection?.route.isCurrent == true) {
      return;
    }

    // 替换栈不会触发 PopScope，右栏有未保存的表单时先交给它决定。
    _switching = true;
    try {
      if (!await _guards.canLeave() ||
          !mounted ||
          (!_hasParallelNavigator && !widget._inDialog) ||
          navigator != _detailNavigatorKey.currentState) {
        return;
      }
    } finally {
      _switching = false;
    }

    if ((_sidebar || widget._inDialog) && highlightId != null) {
      _search.clear();
    }
    if (widget._inDialog) {
      navigator.popUntil((route) => route.isFirst);
      _dialogRoot.value = (
        category: destination.category,
        highlightId: highlightId,
      );
      setState(() => _showDirectory = false);
      return;
    }
    final route = InteractionPageRoute<void>(builder: builder);
    setState(
      () => _selection = (
        category: destination.category,
        route: route,
        fromSearch: highlightId != null,
      ),
    );
    await navigator.pushAndRemoveUntil(route, (r) => r.isFirst);
    // 替换分类时，旧路由也会结束，不能清掉新分类。
    if (mounted && identical(_selection?.route, route)) {
      setState(() => _selection = null);
    }
  }

  Widget _buildSearchResults(
    ThemeData theme,
    List<SettingsSearchResult> filtered,
  ) {
    if (filtered.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon(
              AppIcons.searchEmpty,
              size: 48,
              color: theme.colorScheme.onSurfaceVariant.withValues(alpha: 0.4),
            ),
            const SizedBox(height: 12),
            Text(
              context.l10n.settings_searchEmpty,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }

    return _search.list(
      padding: EdgeInsets.only(
        left: _sidebar ? 12 : 16,
        right: _sidebar ? 12 : 16,
        top: widget._inDialog && _sidebar ? 0 : 4,
        bottom: 4,
      ),
      count: filtered.length,
      itemBuilder: (index, selected) {
        final result = filtered[index];
        if (_sidebar) {
          return _sidebarRow(
            result.destination,
            result: result,
            highlighted: selected,
          );
        }
        return SegmentedCardItem(
          index: index,
          count: filtered.length,
          gap: 3,
          child: ListTile(
            selected: selected,
            selectedTileColor: theme.colorScheme.secondaryContainer,
            selectedColor: theme.colorScheme.onSecondaryContainer,
            leading: Container(
              padding: const EdgeInsets.all(6),
              decoration: ShapeDecoration(
                color: result.categoryColor.withValues(alpha: 0.1),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(8),
                ),
              ),
              child: AppIcon(
                result.categoryIcon,
                fill: selected ? 1 : 0,
                color: result.categoryColor,
                size: 18,
              ),
            ),
            title: Text(
              result.model.title,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontWeight: FontWeight.w500,
              ),
            ),
            subtitle: Text(
              result.categoryName,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontSize: 11,
              ),
            ),
            trailing: AppIcon(
              AppIcons.chevronRight,
              color: theme.colorScheme.outline.withValues(alpha: 0.4),
              size: 18,
            ),
            dense: true,
            onTap: () => _openResult(result),
          ),
        );
      },
    );
  }

  Widget _buildCategoryList() {
    final destinations = buildSettingsDestinations(context)
      ..sort((a, b) => a.category.index.compareTo(b.category.index));
    if (_sidebar) {
      return ListView(
        padding: EdgeInsets.fromLTRB(12, widget._inDialog ? 0 : 4, 12, 4),
        children: [
          for (final destination in destinations) _sidebarRow(destination),
        ],
      );
    }
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      children: [
        SegmentedCardGroup(
          children: [
            for (final destination in destinations)
              _buildOptionTile(
                icon: destination.icon,
                iconColor: destination.color,
                title: destination.name,
                onTap: () => _openSettingsPage(destination),
              ),
          ],
        ),
      ],
    );
  }

  Widget _sidebarRow(
    SettingsDestination destination, {
    SettingsSearchResult? result,
    bool highlighted = false,
  }) {
    final theme = FluxThemeBridge.of(context);
    final selected = result != null
        ? highlighted
        : (widget._inDialog
                  ? _dialogRoot.value.category
                  : _selection?.category) ==
              destination.category;
    final color = selected ? theme.colors.onTonal : theme.colors.foreground;
    return MergeSemantics(
      child: Semantics(
        selected: selected,
        child: ClipRSuperellipse(
          borderRadius: theme.shapes.borderRadius(12),
          child: ColoredBox(
            color: selected ? theme.colors.tonal : Colors.transparent,
            child: FluxTheme(
              data: theme.copyWith(density: FluxDensity.compact),
              child: FluxListRow(
                leading: AppIcon(
                  destination.icon,
                  size: 19,
                  color: color,
                  fill: selected ? 1 : 0,
                ),
                title: Text(
                  result?.model.title ??
                      (widget._inDialog
                          ? destination.displayName
                          : destination.name),
                  style: theme.text.body.copyWith(
                    fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
                    color: color,
                  ),
                ),
                subtitle: result != null ? Text(destination.name) : null,
                onTap: () => _openSettingsPage(
                  destination,
                  highlightId: result?.model.id,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildOptionTile({
    required AppIconSpec icon,
    required Color iconColor,
    required String title,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: ShapeDecoration(
                color: iconColor.withValues(alpha: 0.1),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(10),
                ),
              ),
              child: AppIcon(icon, color: iconColor, size: 20),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Text(
                title,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontSize: 15,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
            AppIcon(
              AppIcons.chevronRight,
              color: theme.colorScheme.outline.withValues(alpha: 0.4),
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}

class _SearchShortcutHint extends ConsumerWidget {
  const _SearchShortcutHint();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shortcut = ref.watch(
      shortcutProvider.select(
        (bindings) => bindings
            .firstWhere((b) => b.action == ShortcutAction.openSearch)
            .activator,
      ),
    );
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Padding(
      padding: const EdgeInsetsDirectional.only(end: 10),
      child: Center(
        widthFactor: 1,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Container(
            constraints: const BoxConstraints(minWidth: 20, minHeight: 20),
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
            decoration: ShapeDecoration(
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(5),
                side: BorderSide(
                  color: colors.onSurfaceVariant.withValues(alpha: .28),
                ),
              ),
            ),
            alignment: Alignment.center,
            child: Text(
              ShortcutBinding.formatActivator(shortcut),
              style: theme.textTheme.labelMedium?.copyWith(
                height: 1.15,
                color: colors.onSurfaceVariant,
                fontWeight: FontWeight.w400,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
