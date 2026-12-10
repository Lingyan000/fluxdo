import 'package:material_ui/material_ui.dart';
import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/s.dart';
import '../models/shortcut_binding.dart';
import '../providers/shortcut_provider.dart';
import '../providers/theme_provider.dart';
import '../settings/search/settings_search_index.dart';
import '../utils/appearance_warmup.dart';
import '../utils/platform_utils.dart';
import '../utils/responsive.dart';

import 'package:m3e_ui/m3e_ui.dart';

import '../widgets/esc_fallback_observer.dart';
import '../widgets/layout/master_detail_layout.dart';
import 'about_page.dart';
import 'appearance_page.dart';
import 'bottom_nav_settings_page.dart';
import 'cloud_bookmark_settings_page.dart';
import 'data_management_page.dart';
import 'network_settings_page/network_settings_page.dart';
import 'preferences_page.dart';
import 'reading_settings_page.dart';
import 'shortcut_settings_page.dart';
import '../theme/app_colors.dart';

class SettingsPage extends ConsumerStatefulWidget {
  static const double parallelMasterWidth = PaneBreakpoints.settingsMasterWidth;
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

  const SettingsPage({
    super.key,
    this.embeddedMode = false,
    this.onEmbeddedBack,
    this.parentActive = true,
  });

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
  final _routeInteractionObserver = RouteInteractionObserver();
  final _escFallbackObserver = EscFallbackObserver();
  final _searchController = TextEditingController();
  final _focusNode = FocusNode();
  final _detailNavigatorKey = GlobalKey<NavigatorState>();
  bool _hasParallelNavigator = false;
  late final ShortcutSurfaceBinding _shortcutSurfaceBinding =
      ShortcutSurfaceBinding(
        ref: ref,
        id: ShortcutSurfaceIds.settings,
        triggerAction: ShortcutAction.openSettings,
        kind: ShortcutSurfaceKind.route,
        repeatBehavior: ShortcutSurfaceRepeatBehavior.reveal,
        passthroughActions: ShortcutSurfaceActionSets.globalRoutePassthrough,
        // 嵌入在 IndexedStack 常驻 tab 里时,宿主不活跃则本 surface 不
        // 参与分发(否则 blocksShortcuts 会拦掉其他 tab 的按键)。
        enabled: () => !widget.embeddedMode || widget.parentActive,
      );
  ModalRoute<dynamic>? _route;
  String _query = '';

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 趁界面静止把外观页首帧的一次性开销（主题与种子配色计算）
    // 提前做掉，否则首次进入外观页会明显顿一下。
    AppearanceWarmup.schedule(
      themeState: ref.read(themeProvider),
      brightness: Theme.of(context).brightness,
    );
    final route = ModalRoute.of(context);
    if (route == null || identical(route, _route)) return;
    _route = route;
    _shortcutSurfaceBinding.registerDeferred(
      context,
      onClose: () => Navigator.of(context).maybePop(),
      onFocus: _revealSelf,
    );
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
    _shortcutSurfaceBinding.disposeDeferred();
    _searchController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = context.l10n;
    final isSearching = _query.isNotEmpty;

    final master = _buildSettingsScaffold(theme, l10n, isSearching);
    final canShowParallel = SettingsPage.canShowParallelFor(context);
    if (!canShowParallel) {
      if (_hasParallelNavigator) {
        _hasParallelNavigator = false;
        _cleanupDetailEscFallbackEntries();
      }
      return master;
    }
    _hasParallelNavigator = true;

    return MasterDetailLayout(
      masterWidth: SettingsPage.parallelMasterWidth,
      minDetailWidth: SettingsPage.parallelMinDetailWidth,
      minMasterRatio: 0.28,
      maxMasterRatio: 0.48,
      preferredMasterRatio: 0.34,
      master: master,
      detail: Navigator(
        key: _detailNavigatorKey,
        // 内栏子页登记 ESC 兜底(共享全局登记表):有子页时 ESC 先退
        // 子页;退到内栏基层(isFirst 不登记)后落回设置页自身 surface
        // 关整页——修掉"宽屏设置 ESC 直接关整页"的旧行为。
        observers: [_routeInteractionObserver, _escFallbackObserver],
        onGenerateRoute: (_) => InteractionPageRoute(
          settings: const RouteSettings(name: 'settings-detail-empty'),
          builder: (_) => _buildDetailEmptyState(theme),
        ),
      ),
    );
  }

  Widget _buildSettingsScaffold(
    ThemeData theme,
    AppLocalizations l10n,
    bool isSearching,
  ) {
    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.settings_title),
        // embeddedMode 但 onEmbeddedBack 为空（master 面板"上一层预览"，
        // 非当前可交互栈顶）时不能塞 BackButton——BackButton(onPressed:
        // null) 会退化成默认 Navigator.maybePop()，直接捅穿到应用根导航
        // 栈（见 user_profile_page.dart 同类修复的注释）。
        automaticallyImplyLeading: !widget.embeddedMode,
        leading: widget.embeddedMode && widget.onEmbeddedBack != null
            ? BackButton(onPressed: widget.onEmbeddedBack)
            : null,
      ),
      body: Column(
        children: [
          // 搜索栏
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: InputFieldShell(
              radius: 24,
              color: theme.colorScheme.surfaceContainerHighest.withValues(
                alpha: 0.4,
              ),
              child: TextField(
                controller: _searchController,
                focusNode: _focusNode,
                onChanged: (value) => setState(() => _query = value.trim()),
                textAlignVertical: TextAlignVertical.center,
                decoration: InputDecoration(
                  hintText: l10n.settings_searchHint,
                  prefixIcon: const Icon(Symbols.search_rounded, size: 20),
                  suffixIcon: _query.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Symbols.clear_rounded, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                            _focusNode.unfocus();
                          },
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
          // 内容区域
          Expanded(
            child: isSearching
                ? _buildSearchResults(theme)
                : _buildCategoryList(theme, l10n),
          ),
        ],
      ),
    );
  }

  Widget _buildDetailEmptyState(ThemeData theme) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Symbols.settings_rounded,
              size: 56,
              color: theme.colorScheme.outlineVariant,
            ),
            const SizedBox(height: 12),
            Text(
              context.l10n.settings_selectHint,
              style: theme.textTheme.bodyLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _openSettingsPage(WidgetBuilder builder) {
    final canShowParallel = SettingsPage.canShowParallelFor(context);
    if (!canShowParallel) {
      Navigator.push(context, InteractionPageRoute(builder: builder));
      return;
    }

    void pushIntoDetail() {
      final navigator = _detailNavigatorKey.currentState;
      if (navigator == null) return;
      navigator.pushAndRemoveUntil(
        InteractionPageRoute(builder: builder),
        (route) => route.isFirst,
      );
    }

    if (_detailNavigatorKey.currentState == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) pushIntoDetail();
      });
    } else {
      pushIntoDetail();
    }
  }

  /// 搜索结果（自动从数据声明派生）
  Widget _buildSearchResults(ThemeData theme) {
    final allResults = buildSearchIndex(context);
    final q = _query.toLowerCase();
    final filtered = allResults.where((r) => r.model.matchesQuery(q)).toList();

    if (filtered.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Symbols.search_off_rounded,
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

    return ListView.builder(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      itemCount: filtered.length,
      itemBuilder: (context, index) {
        final result = filtered[index];
        return SegmentedCardItem(
          index: index,
          count: filtered.length,
          gap: 3,
          child: ListTile(
            leading: Container(
              padding: const EdgeInsets.all(6),
              decoration: ShapeDecoration(
                color: result.categoryColor.withValues(alpha: 0.1),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(8),
                ),
              ),
              child: Icon(
                result.categoryIcon,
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
            trailing: Icon(
              Symbols.chevron_right_rounded,
              color: theme.colorScheme.outline.withValues(alpha: 0.4),
              size: 18,
            ),
            dense: true,
            onTap: () => _openSettingsPage(
              (_) => result.pageBuilder(highlightId: result.model.id),
            ),
          ),
        );
      },
    );
  }

  /// 默认分类列表
  Widget _buildCategoryList(ThemeData theme, AppLocalizations l10n) {
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      children: [
        SegmentedCardGroup(
          children: [
            _buildOptionTile(
              icon: Symbols.color_lens_rounded,
              iconColor: context.appColors.teal,
              title: l10n.settings_appearance,
              onTap: () => _openSettingsPage((_) => const AppearancePage()),
            ),
            _buildOptionTile(
              icon: Symbols.auto_stories_rounded,
              iconColor: context.appColors.deepOrange,
              title: l10n.settings_reading,
              onTap: () =>
                  _openSettingsPage((_) => const ReadingSettingsPage()),
            ),
            _buildOptionTile(
              icon: Symbols.network_check_rounded,
              iconColor: context.appColors.blueGrey,
              title: l10n.settings_network,
              onTap: () =>
                  _openSettingsPage((_) => const NetworkSettingsPage()),
            ),
            _buildOptionTile(
              icon: Symbols.tune_rounded,
              iconColor: context.appColors.deepPurple,
              title: l10n.settings_preferences,
              onTap: () => _openSettingsPage((_) => const PreferencesPage()),
            ),
            _buildOptionTile(
              icon: Symbols.view_day_rounded,
              iconColor: context.appColors.amber,
              title: l10n.settings_bottomNav,
              onTap: () =>
                  _openSettingsPage((_) => const BottomNavSettingsPage()),
            ),
            _buildOptionTile(
              icon: Symbols.storage_rounded,
              iconColor: context.appColors.brown,
              title: l10n.settings_dataManagement,
              onTap: () => _openSettingsPage((_) => const DataManagementPage()),
            ),
            _buildOptionTile(
              icon: Symbols.bookmarks_rounded,
              iconColor: context.appColors.deepPurple,
              title: l10n.bookmarkSync_settingsTitle,
              onTap: () => _openSettingsPage(
                (_) => const CloudBookmarkSettingsPage(),
              ),
            ),
            // 快捷键（仅桌面端）
            if (PlatformUtils.isDesktop)
              _buildOptionTile(
                icon: Symbols.keyboard_rounded,
                iconColor: context.appColors.cyan,
                title: l10n.settings_shortcuts,
                onTap: () =>
                    _openSettingsPage((_) => const ShortcutSettingsPage()),
              ),
            _buildOptionTile(
              icon: Symbols.info_rounded,
              iconColor: context.appColors.indigo,
              title: l10n.settings_about,
              onTap: () => _openSettingsPage((_) => const AboutPage()),
            ),
          ],
        ),
      ],
    );
  }

  Widget _buildOptionTile({
    required IconData icon,
    Color? iconColor,
    required String title,
    required VoidCallback onTap,
  }) {
    final theme = Theme.of(context);
    final finalIconColor = iconColor ?? theme.colorScheme.primary;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
        child: Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: ShapeDecoration(
                color: finalIconColor.withValues(alpha: 0.1),
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(10),
                ),
              ),
              child: Icon(icon, color: finalIconColor, size: 20),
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
            Icon(
              Symbols.chevron_right_rounded,
              color: theme.colorScheme.outline.withValues(alpha: 0.4),
              size: 20,
            ),
          ],
        ),
      ),
    );
  }
}
