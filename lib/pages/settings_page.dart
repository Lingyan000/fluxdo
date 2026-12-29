import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../l10n/s.dart';
import '../models/shortcut_binding.dart';
import '../providers/preferences_provider.dart';
import '../providers/shortcut_provider.dart';
import '../providers/theme_provider.dart';
import '../settings/search/settings_search_index.dart';
import '../utils/appearance_warmup.dart';
import '../utils/dialog_utils.dart';
import '../utils/idle_task.dart';
import '../utils/platform_utils.dart';
import '../utils/responsive.dart';

import '../widgets/common/directory_row.dart';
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
        builder: (dialog) => FluxDialog(
          insetPadding: const EdgeInsets.all(20),
          shape: RoundedSuperellipseBorder(
            borderRadius: dialog.shapes.borderRadius(24),
          ),
          backgroundColor: FluxTheme.of(dialog).colorScheme.surface,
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
  late final _dialogRoot = ValueNotifier(
    _dialogTarget(SettingsCategory.values.first),
  );

  // 分类首页沿用原有状态。每次提交搜索都要重新定位，即使目标与上次相同。
  static ({SettingsCategory category, String? highlightId, Key key})
  _dialogTarget(SettingsCategory category, [String? highlightId]) => (
    category: category,
    highlightId: highlightId,
    key: highlightId == null ? ValueKey(category) : UniqueKey(),
  );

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
          brightness: FluxTheme.of(context).brightness,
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
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    final wide = widget._inDialog || SettingsPage.canShowParallelFor(context);
    final layout = LayoutBuilder(
      builder: (context, constraints) {
        // 根弹窗不占用主界面的导航栏宽度，只看弹窗本身的可用空间。
        final both =
            wide &&
            FluxAdaptive.of(context, viewport: constraints.biggest).canSplit(
              masterWidth: SettingsPage.parallelMasterWidth,
              minDetailWidth: SettingsPage.parallelMinDetailWidth,
            );
        _hasParallelNavigator = both;
        if (widget._inDialog) {
          if (both) _showDirectory = false;
          return PopScope(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _closeDialog();
            },
            child: FluxBarTheme(
              data: FluxBarTheme.of(context).copyWith(
                // 固定面板的左右栏各自跟随滚动显示分隔线，不继承阅读页的模糊。
                backgroundMode: FluxBarBackground.solid,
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
                            AppBackButton(onPressed: _returnToDirectory),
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
    if (!PlatformUtils.isDesktop) return layout;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _focusSearch,
        if (defaultTargetPlatform == TargetPlatform.macOS)
          const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
              _focusSearch,
      },
      // 目录刚打开时没有输入焦点，也允许用平台查找键开始搜索。
      child: Focus(autofocus: _active, skipTraversal: true, child: layout),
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
    FluxThemeData theme,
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
      return FluxScaffold(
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
          key: target.key,
          child: destination.pageBuilder(highlightId: target.highlightId),
        );
      },
    );
  }

  Widget _buildSettingsScaffold(FluxThemeData theme, AppLocalizations l10n) =>
      Consumer(
        builder: (context, ref, _) {
          // 目录可能在布局阶段才挂载。用目录自身的 ref 监听匹配项的前置开关。
          final query = _search.query.toLowerCase();
          final results = query.isEmpty
              ? null
              : buildSearchIndex(context)
                    .where(
                      (r) =>
                          r.model.matchesQuery(query) && r.model.isVisible(ref),
                    )
                    .toList();
          return _buildDirectory(theme, l10n, results);
        },
      );

  Widget _buildDirectory(
    FluxThemeData theme,
    AppLocalizations l10n,
    List<SettingsSearchResult>? results,
  ) {
    // 嵌入面板只有在宿主提供回退动作时才显示返回按钮。
    final leading = widget.embeddedMode && widget.onEmbeddedBack != null
        ? AppBackButton(
            onPressed: _backToDetail
                ? () => _detailNavigatorKey.currentState?.maybePop()
                : widget.onEmbeddedBack,
          )
        : null;
    final touch = !widget._inDialog && !PlatformUtils.isDesktop;
    final clear = results == null
        ? null
        : FluxIconButton(
            label: l10n.common_clear,
            icon: touch
                ? AppIcon(AppIcons.cancelCircle, size: 20, fill: 1)
                : AppIcon(AppIcons.close, size: 18),
            onPressed: () {
              if (!touch) return setState(_search.clear);
              setState(() {
                _search.controller.clear();
                _search.reset();
                _search.focusNode.requestFocus();
              });
            },
          );
    final searchColor = _sidebar
        ? theme.colorScheme.surfaceContainerLowest
        : theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.4);
    if (touch) {
      return _TouchDirectory(
        title: l10n.settings_pathRoot,
        leading: leading,
        implyLeading: !widget.embeddedMode,
        search: FluxSearchBar(
          controller: _search.controller,
          focusNode: _search.focusNode,
          constraints: const BoxConstraints.tightFor(
            height: _TouchDirectory.extent,
          ),
          hintText: l10n.settings_searchHint,
          leading: AppIcon(
            AppIcons.magnifier,
            size: 22,
            color: theme.colors.secondary,
          ),
          trailing: [?clear],
          backgroundColor: searchColor,
          onChanged: (_) => setState(_search.reset),
        ),
        focus: _search.focusNode,
        onClose: () => setState(_search.clear),
        hasResults: results?.isNotEmpty ?? false,
        results: results == null
            ? null
            : (inset) => _buildSearchResults(theme, results, inset: inset),
        categories: results == null
            ? _categoryGroups(compactNames: true)
            : const [],
      );
    }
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
    final search = FluxScrollDivider(
      enabled: dialogSidebar && (results == null || results.isNotEmpty),
      child: Padding(
        padding: dialogSidebar
            ? const EdgeInsets.all(_searchInset)
            : const EdgeInsets.fromLTRB(12, 4, 12, 12),
        child: FluxInputShell(
          height: dialogSidebar ? _sidebarSearchHeight : null,
          radius: _sidebar ? 12 : 24,
          color: searchColor,
          child: _search.field(
            results: results,
            onSelect: _openResult,
            builder: (submit) => FluxTextField(
              controller: _search.controller,
              focusNode: _search.focusNode,
              onChanged: (_) => setState(_search.reset),
              onSubmitted: PlatformUtils.isDesktop && results != null
                  ? submit
                  : null,
              textAlignVertical: TextAlignVertical.center,
              decoration: FluxInputDecoration(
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
                suffixIcon:
                    clear ??
                    (_sidebar
                        ? ListenableBuilder(
                            listenable: _search.focusNode,
                            builder: (_, hint) => _search.focusNode.hasFocus
                                ? const SizedBox.shrink()
                                : hint!,
                            child: const _SearchShortcutHint(),
                          )
                        : null),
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
    );
    return FluxScaffold(
      backgroundColor: background,
      appBar: widget._inDialog
          ? null
          : FluxPageBar(
              backgroundColor: background,
              centerTitle: _sidebar ? false : null,
              title: Text(l10n.settings_title),
              automaticallyImplyLeading: !widget.embeddedMode,
              leading: leading,
            ),
      body: Column(
        children: [
          search,
          Expanded(
            child: results != null
                ? _buildSearchResults(theme, results)
                : ListView(
                    padding: EdgeInsets.fromLTRB(
                      12,
                      dialogSidebar ? 0 : 4,
                      12,
                      4,
                    ),
                    children: _categoryGroups(compactNames: widget._inDialog),
                  ),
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
      _dialogRoot.value = _dialogTarget(destination.category, highlightId);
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
        _dialogRoot.value == _dialogTarget(destination.category) &&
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
      _dialogRoot.value = _dialogTarget(destination.category, highlightId);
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
    FluxThemeData theme,
    List<SettingsSearchResult> filtered, {
    double inset = 0,
  }) {
    if (filtered.isEmpty) {
      return Center(
        child: SingleChildScrollView(
          primary: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(
                AppIcons.searchEmpty,
                size: 48,
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: 0.4,
                ),
              ),
              const SizedBox(height: 12),
              Text(
                context.l10n.settings_searchEmpty,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return _search.list(
      padding: EdgeInsets.only(
        left: 12,
        right: 12,
        top: widget._inDialog && _sidebar ? 0 : 4 + inset,
        bottom: 4 + MediaQuery.paddingOf(context).bottom,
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
        return FluxListItem(
          index: index,
          count: filtered.length,
          gap: FluxListGroup.defaultGap,
          selected: selected,
          child: DirectoryRow(
            selected: selected,
            role: result.destination.category.role,
            icon: result.categoryIcon,
            title: result.model.title,
            value: result.destination.displayName,
            onTap: () => _openResult(result),
          ),
        );
      },
    );
  }

  List<Widget> _categoryGroups({required bool compactNames}) {
    final destinations = buildSettingsDestinations(context)
      ..sort((a, b) => a.category.index.compareTo(b.category.index));
    if (_sidebar) return destinations.map(_sidebarRow).toList();
    final grouped = <DirectoryRole, List<Widget>>{};
    for (final item in destinations) {
      (grouped[item.category.role] ??= []).add(
        _CategoryRow(
          destination: item,
          compactNames: compactNames,
          onTap: () => _openSettingsPage(item),
        ),
      );
    }
    return [
      for (final children in grouped.values)
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: FluxListGroup(children: children),
        ),
    ];
  }

  Widget _sidebarRow(
    SettingsDestination destination, {
    SettingsSearchResult? result,
    bool highlighted = false,
  }) {
    final theme = FluxTheme.of(context);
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
            color: selected ? theme.colors.tonal : FluxSwatches.transparent,
            child: SettingsPresentation.withDensity(
              context,
              FluxListRow(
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
}

class _CategoryRow extends ConsumerWidget {
  const _CategoryRow({
    required this.destination,
    required this.compactNames,
    required this.onTap,
  });
  final SettingsDestination destination;
  final bool compactNames;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = context.l10n;
    final category = destination.category;
    final value = switch (category) {
      SettingsCategory.appearance => switch (ref.watch(
        themeProvider.select((s) => s.mode),
      )) {
        FluxThemeMode.light => t.appearance_modeLight,
        FluxThemeMode.dark => t.appearance_modeDark,
        FluxThemeMode.system => t.appearance_languageSystem,
      },
      SettingsCategory.reading => t.settings_readingSize(
        (ref.watch(preferencesProvider.select((s) => s.contentFontScale)) * 100)
            .round(),
      ),
      SettingsCategory.bottomNav =>
        ref.watch(preferencesProvider.select((s) => s.bottomNavFloating))
            ? t.settings_floating
            : t.settings_docked,
      _ => null,
    };
    return DirectoryRow(
      icon: destination.icon,
      role: category.role,
      title: compactNames ? destination.displayName : destination.name,
      value: value,
      onTap: onTap,
    );
  }
}

/// 搜索框始终是同一个输入节点，切换结果或收起大标题时保留输入法和选区。
class _TouchDirectory extends StatefulWidget {
  static const extent = 44.0;

  const _TouchDirectory({
    required this.title,
    required this.leading,
    required this.implyLeading,
    required this.search,
    required this.focus,
    required this.onClose,
    required this.hasResults,
    required this.results,
    required this.categories,
  });

  final String title;
  final Widget? leading;
  final bool implyLeading;
  final Widget search;
  final FocusNode focus;
  final VoidCallback onClose;
  final bool hasResults;
  final Widget Function(double inset)? results;
  final List<Widget> categories;

  @override
  State<_TouchDirectory> createState() => _TouchDirectoryState();
}

class _TouchDirectoryState extends State<_TouchDirectory>
    with TickerProviderStateMixin {
  late final _scroll = SettingsHeadingController(this);
  final _field = GlobalKey();
  late final _action = AnimationController(vsync: this);
  late bool _searching = widget.focus.hasFocus || widget.results != null;
  late final _expand = AnimationController(
    vsync: this,
    duration: FluxMotion.controlDuration,
    value: _searching ? 1 : 0,
  );
  late final _rest = ReverseAnimation(_expand);
  late final _directoryOpacity = _rest.drive(
    CurveTween(curve: const Interval(.35, 1)),
  );

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_syncBar);
    widget.focus.addListener(_onFocus);
    _expand.addStatusListener((status) {
      if (status == AnimationStatus.completed) setState(() {});
    });
  }

  void _onFocus() {
    if (!widget.focus.hasFocus || _searching) return;
    _setSearching(true);
  }

  void _setSearching(bool active) {
    setState(() => _searching = active);
    _scrollToTop();
    if (isReducedMotionEnabled(context)) {
      _expand.value = active ? 1 : 0;
    } else if (active) {
      _expand.animateTo(1, curve: FluxMotion.controlCurve);
    } else {
      _expand.animateBack(0, curve: FluxMotion.controlCurve);
    }
  }

  void _closeSearch() {
    if (!_searching) return;
    widget.onClose();
    _scroll.resetTitle();
    _action.value = 0;
    _setSearching(false);
  }

  void _syncBar() {
    if (!_scroll.hasClients || _searching) return;
    final field = _field.currentContext?.size?.height;
    if (field == null) return;
    _scroll.scrolledUnder.value = _scroll.offset > _scroll.headingExtent;
    // 搜索入口只跟随输入框离场，不跟随标题交接。
    final distance = _scroll.offset - _scroll.headingExtent - field;
    final action = ((distance + 32) / 20).clamp(0.0, 1.0);
    final next = isReducedMotionEnabled(context)
        ? action.roundToDouble()
        : action;
    if (_action.value != next) _action.value = next;
  }

  Future<void> _scrollToTop() async {
    if (!_scroll.hasClients || _scroll.offset == 0) return;
    if (isReducedMotionEnabled(context)) {
      _scroll.jumpTo(0);
    } else {
      await _scroll.animateTo(
        0,
        duration: FluxMotion.controlDuration,
        curve: FluxMotion.controlCurve,
      );
    }
  }

  Future<void> _revealSearch() async {
    await _scrollToTop();
    if (mounted && _scroll.hasClients && _scroll.offset <= 1) {
      widget.focus.requestFocus();
    }
  }

  @override
  void didUpdateWidget(_TouchDirectory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focus != widget.focus) {
      oldWidget.focus.removeListener(_onFocus);
      widget.focus.addListener(_onFocus);
    }
  }

  @override
  void dispose() {
    widget.focus.removeListener(_onFocus);
    _scroll.dispose();
    _action.dispose();
    _expand.dispose();
    super.dispose();
  }

  // 保持文字整行淡出，收起过程中只改变占位，不裁去半行字。
  Widget _collapse(Widget child, AlignmentGeometry alignment) =>
      AnimatedBuilder(
        animation: _rest,
        child: FadeTransition(opacity: _directoryOpacity, child: child),
        builder: (context, content) => Align(
          alignment: alignment,
          heightFactor: _rest.value,
          child: content,
        ),
      );

  static const _barInset =
      (FluxPageBar.standardHeight - _TouchDirectory.extent) / 2;

  Widget _searchRow(double safeTop, {bool pinned = false}) {
    final close = SizedBox.square(
      dimension: _TouchDirectory.extent,
      child: FluxBarActionGroup(
        extent: _TouchDirectory.extent,
        child: FluxIconButton(
          label: context.l10n.common_close,
          icon: AppIcon(AppIcons.close),
          onPressed: _closeSearch,
        ),
      ),
    );
    return AnimatedBuilder(
      animation: _expand,
      child: widget.search,
      builder: (context, field) {
        final t = _expand.value;
        return Padding(
          key: _field,
          padding: EdgeInsets.fromLTRB(
            12,
            4 + t * (safeTop + _barInset - 4),
            12,
            pinned ? _barInset : 12,
          ),
          child: Row(
            children: [
              Expanded(child: field!),
              if (t > 0)
                SizedBox(
                  width: t * (_TouchDirectory.extent + 8),
                  height: _TouchDirectory.extent,
                  child: FadeTransition(
                    opacity: _expand,
                    child: FittedBox(
                      alignment: AlignmentDirectional.centerEnd,
                      child: Padding(
                        padding: const EdgeInsetsDirectional.only(start: 8),
                        child: close,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  // 搜索框属于正文。短目录只给大标题留出折叠行程，不额外撑出一段空白。
  Widget _directoryBody(Widget search, double availableHeight) {
    return ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: availableHeight.clamp(0.0, double.infinity),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          search,
          if (widget.results == null)
            FadeTransition(
              opacity: _directoryOpacity,
              child: IgnorePointer(
                ignoring: _searching,
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    12,
                    0,
                    12,
                    MediaQuery.paddingOf(context).bottom,
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: widget.categories,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final results = widget.results;
    final pinned = _searching && _expand.isCompleted;
    final search = _searchRow(
      pinned ? 0 : MediaQuery.paddingOf(context).top,
      pinned: pinned,
    );
    final bar = FluxPageBar(
      leading: widget.leading,
      automaticallyImplyLeading: widget.implyLeading,
      backgroundMode: _searching ? FluxBarBackground.solid : null,
      scrolledUnderElevation: _searching ? 0 : null,
      scrolledUnder: _scroll.scrolledUnder,
      title: _scroll.compactTitle(context, widget.title),
      actionsOpacity: _action,
      actions: [
        FluxIconButton(
          label: context.l10n.common_search,
          icon: AppIcon(AppIcons.magnifier),
          onPressed: _revealSearch,
        ),
      ],
    );
    // 顶栏让出的高度逐帧交给同一个输入框，键盘改变可用高度时选区也不跳动。
    return PopScope(
      canPop: !_searching,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && _searching) _closeSearch();
      },
      child: FluxScaffold(
        // 展开完成后把同一输入节点交给顶栏，避免结果列表和目录各采样一次。
        appBar: pinned
            ? FluxPageBar(
                mode: FluxPageBarMode.search,
                toolbarHeight: FluxPageBar.standardHeight,
                automaticallyImplyLeading: false,
                backgroundMode: widget.hasResults
                    ? null
                    : FluxBarBackground.solid,
                toolbarBuilder: (_, _) => search,
              )
            : PreferredSize(
                preferredSize: bar.preferredSize,
                child: IgnorePointer(
                  ignoring: _searching,
                  child: ExcludeFocus(
                    excluding: _searching,
                    child: _collapse(bar, Alignment.topCenter),
                  ),
                ),
              ),
        scrollBody: (topInset) => pinned
            ? results?.call(topInset + 12 - _barInset) ??
                  const SizedBox.shrink()
            : LayoutBuilder(
                builder: (context, viewport) => CustomScrollView(
                  controller: _scroll,
                  physics: _searching
                      ? const NeverScrollableScrollPhysics()
                      : _scroll.physics,
                  slivers: [
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: EdgeInsets.only(top: topInset),
                        child: _collapse(
                          _scroll.largeTitle(context, widget.title),
                          AlignmentDirectional.bottomStart,
                        ),
                      ),
                    ),
                    SliverToBoxAdapter(
                      child: _directoryBody(
                        search,
                        results == null ? viewport.maxHeight - topInset : 0,
                      ),
                    ),
                    if (results != null) SliverFillRemaining(child: results(0)),
                  ],
                ),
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
    final theme = FluxTheme.of(context);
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
