import 'dart:async';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../models/shortcut_binding.dart';
import '../../navigation/nav_action_bus.dart';
import '../../providers/core_providers.dart';
import '../../providers/shortcut_provider.dart';
import '../../services/auth_session.dart';
import '../../services/toast_service.dart';
import '../../utils/platform_utils.dart';
import '../../widgets/common/error_view.dart';
import '../../widgets/common/paged_list_footer.dart';
import '../../widgets/desktop_refresh_indicator.dart';
import '../../widgets/search/inline_search_bar.dart';
import 'mini_app.dart';
import 'mini_app_directory_controller.dart';
import 'mini_app_detail_page.dart';
import 'mini_app_gallery_widgets.dart';
import 'mini_app_launch_shelf.dart';
import 'mini_app_providers.dart';
import 'mini_app_runner_page.dart';
import 'mini_app_window_bridge.dart';

/// Native directory. In the home layer this keeps its search and scroll state
/// while the community sheet covers it; only direct links push a route.
class MiniAppGalleryPage extends ConsumerStatefulWidget {
  const MiniAppGalleryPage({
    super.key,
    this.onClose,
    this.active = true,
    this.activity,
    this.workspace = false,
  });
  final VoidCallback? onClose;
  final bool active;

  /// 优先于 [active]。首页层在下拉显隐时频繁切换，经此传入可避免整页重建。
  final ValueListenable<bool>? activity;
  final bool workspace;
  static Future<void> open(BuildContext context) => Navigator.of(context)
      .push<void>(
        InteractionPageRoute(builder: (_) => const MiniAppGalleryPage()),
      );
  @override
  ConsumerState<MiniAppGalleryPage> createState() => _MiniAppGalleryPageState();
}

class _MiniAppGalleryPageState extends ConsumerState<MiniAppGalleryPage> {
  late final MiniAppDirectoryController _directory;
  bool _searching = false;
  final _search = TextEditingController();
  final _searchFocus = FocusNode();
  final _scroll = ScrollController();
  ShortcutScopeBinding? _shortcuts;
  Timer? _debounce;
  String? _openingAppId;
  bool _showingInfo = false;
  bool _reloadOnActivate = false;
  bool _windowUpdatesPending = false;
  StreamSubscription<String>? _windowUpdates;
  Timer? _windowRefresh;
  final _cards = <String, ({MiniApp app, bool opening, Widget widget})>{};
  List<MiniApp>? _cardApps;

  @override
  void initState() {
    super.initState();
    _directory = MiniAppDirectoryController(({
      required sort,
      required query,
      required favorites,
      required page,
    }) async {
      final result = await ref
          .read(miniAppServiceProvider)
          .directory(
            sort: sort,
            query: query,
            favorites: favorites,
            page: page,
          );
      if (mounted) {
        ref.read(miniAppMetadataCacheProvider).rememberAll(result.apps);
      }
      return result;
    });
    _wasActive = _active;
    widget.activity?.addListener(_activityChanged);
    if (_active) _directory.refresh();
    AuthSession().generationChanges.addListener(_accountChanged);
    _windowUpdates = MiniAppWindowBridge.updates.stream.listen((_) {
      _windowUpdatesPending = true;
      _windowRefresh?.cancel();
      _windowRefresh = Timer(const Duration(milliseconds: 250), () {
        if (mounted && _active) {
          _windowUpdatesPending = false;
          _directory.refresh();
        }
      });
    });
    _scroll.addListener(_nearEnd);
    if (PlatformUtils.isDesktop) {
      _shortcuts = ShortcutScopeBinding(
        ref: ref,
        scope: ShortcutScope.context,
        enabled: () => mounted && _active,
      );
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _shortcuts?.register(context, {
          ShortcutAction.refresh: _refresh,
          ShortcutAction.openSearch: _openSearch,
          ShortcutAction.closeOverlay: _leaveSearchOrPage,
        });
      });
    }
  }

  // 退场时编辑器仍在绘制旧文字，列表和请求立即恢复为空查询。
  String get _query => _searching ? _search.text.trim() : '';

  Future<void> _refresh() {
    _debounce?.cancel();
    final query = _query;
    if (query != _directory.query) return _directory.update(query: query);
    // 相同条件刷新保留现有卡片和滚动位置，避免桌面刷新时整页闪空。
    return _directory.refresh();
  }

  void _openSearch() {
    if (!_searching) {
      _search.clear();
      setState(() => _searching = true);
    }
    _searchFocus.requestFocus();
  }

  void _closeSearch() {
    _searchFocus.unfocus();
    _debounce?.cancel();
    setState(() => _searching = false);
    if (_directory.query.isNotEmpty) _filter();
  }

  void _leaveSearchOrPage() {
    if (_searching && _search.text.isNotEmpty) {
      _search.clear();
      _filter();
    } else if (_searching) {
      _closeSearch();
    } else if (widget.workspace) {
      ref.requestNavDestination(NavEntryIds.home);
    } else {
      Navigator.of(context).maybePop();
    }
  }

  Widget _refreshArea({required double topInset, required Widget child}) {
    if (PlatformUtils.isDesktop) {
      return ScrollConfiguration(
        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
        child: FluxScrollbar(
          controller: _scroll,
          thumbVisibility: true,
          child: child,
        ),
      );
    }
    return DesktopRefreshIndicator(
      edgeOffset: topInset,
      shouldRefresh: () => _active,
      onRefresh: _refresh,
      child: child,
    );
  }

  bool get _active => widget.activity?.value ?? widget.active;
  late bool _wasActive;

  @override
  void didUpdateWidget(MiniAppGalleryPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.activity != oldWidget.activity) {
      oldWidget.activity?.removeListener(_activityChanged);
      widget.activity?.addListener(_activityChanged);
    }
    _activityChanged();
  }

  void _activityChanged() {
    final wasActive = _wasActive;
    _wasActive = _active;
    if (_active &&
        !wasActive &&
        (_directory.apps.isEmpty ||
            _reloadOnActivate ||
            _windowUpdatesPending) &&
        !_directory.loading) {
      _windowUpdatesPending = false;
      if (_reloadOnActivate) {
        _reloadOnActivate = false;
        _filter(favorites: false);
      } else {
        _directory.refresh();
      }
    }
  }

  void _accountChanged() {
    _debounce?.cancel();
    if (!_active) {
      _directory.invalidate();
      _reloadOnActivate = true;
      return;
    }
    _filter(favorites: false);
  }

  void _nearEnd() {
    if (_active &&
        _scroll.hasClients &&
        _scroll.position.extentAfter < 400 &&
        _directory.error == null) {
      _directory.loadMore();
    }
  }

  void _queryChanged(String value) {
    if (value.isEmpty) {
      _filter();
      return;
    }
    _debounce?.cancel();
    _directory.invalidate();
    _debounce = Timer(const Duration(milliseconds: 350), () => _filter());
  }

  void _filter({String? sort, bool? favorites}) {
    _debounce?.cancel();
    if (_scroll.hasClients) _scroll.jumpTo(0);
    _directory.update(sort: sort, query: _query, favorites: favorites);
  }

  @override
  void dispose() {
    widget.activity?.removeListener(_activityChanged);
    _windowUpdates?.cancel();
    _windowRefresh?.cancel();
    AuthSession().generationChanges.removeListener(_accountChanged);
    _debounce?.cancel();
    _search.dispose();
    _searchFocus.dispose();
    _shortcuts?.disposeDeferred();
    _scroll.dispose();
    _directory.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(navActionBusProvider, (_, event) {
      if (!widget.workspace ||
          !_active ||
          event?.targetId != NavEntryIds.miniApps) {
        return;
      }
      if (event!.action == NavAction.refresh) {
        _refresh();
      } else if (_scroll.hasClients) {
        _scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        );
      }
    });
    ref.listen(currentUserProvider.select((v) => v.value?.id), (
      previous,
      next,
    ) {
      if (previous != next) _accountChanged();
    });
    final loggedIn = ref.watch(currentUserProvider).value != null;
    final recents = ref.watch(miniAppRecentsProvider);
    // 首页下拉层独立管理返回和页面保活，隐藏时不能拦截首页返回。
    final interceptBack = widget.onClose == null && _active && _searching;
    return PopScope(
      canPop: !interceptBack,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && interceptBack) _closeSearch();
      },
      child: FluxScaffold(
        appBar: _buildAppBar(context),
        scrollBody: (topInset) => SafeArea(
          top: false,
          bottom: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 960),
              child: _refreshArea(
                topInset: topInset,
                child: CustomScrollView(
                  controller: _scroll,
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  physics: const AlwaysScrollableScrollPhysics(),
                  slivers: [
                    SliverToBoxAdapter(child: SizedBox(height: topInset)),
                    _DirectorySelector(
                      directory: _directory,
                      select: (d) => d.favorites,
                      builder: (context) => ListenableBuilder(
                        listenable: recents,
                        builder: (context, _) => SliverToBoxAdapter(
                          child:
                              recents.apps.isNotEmpty &&
                                  !_searching &&
                                  !_directory.favorites
                              ? MiniAppRecentSection(
                                  apps: recents.apps,
                                  openingId: _openingAppId,
                                  onOpen: _open,
                                  onInfo: _info,
                                )
                              : null,
                        ),
                      ),
                    ),
                    _DirectorySelector(
                      directory: _directory,
                      select: (d) => (loggedIn ? d.favorites : d.total, d.sort),
                      builder: (context) => SliverToBoxAdapter(
                        child: MiniAppDirectoryFilters(
                          favorites: _directory.favorites,
                          onFavoritesChanged: loggedIn
                              ? (value) => _filter(favorites: value)
                              : null,
                          total: _directory.total,
                          sort: _directory.sort,
                          onSort: (value) => _filter(sort: value),
                        ),
                      ),
                    ),
                    _DirectorySelector(
                      directory: _directory,
                      select: (d) => (
                        d.apps,
                        d.favorites,
                        d.apps.isEmpty && d.loading,
                        d.apps.isEmpty ? d.error : null,
                      ),
                      builder: _buildDirectoryContent,
                    ),
                    _DirectorySelector(
                      directory: _directory,
                      select: (d) => (
                        d.apps.isEmpty,
                        d.loading || d.loadingMore,
                        d.error != null,
                        d.hasMore,
                      ),
                      builder: _buildDirectoryFooter,
                    ),
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: MediaQuery.paddingOf(context).bottom + 12,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  FluxPageBar _buildAppBar(BuildContext context) {
    final l = context.l10n;
    final actions = [
      if (PlatformUtils.isDesktop)
        _DirectorySelector(
          directory: _directory,
          select: (d) => d.loading,
          builder: (context) => FluxIconButton(
            label: l.common_refresh,
            onPressed: _directory.loading ? null : _refresh,
            icon: _directory.loading
                ? const FluxSpinner(size: 20)
                : AppIcon(AppIcons.reload),
          ),
        ),
    ];
    if (_searching) {
      return InlineSearchBar.pageBar(
        context,
        controller: _search,
        focusNode: _searchFocus,
        hintText: l.miniApp_search,
        scrollResults: true,
        onChanged: _queryChanged,
        onSubmitted: (_) {
          _searchFocus.unfocus();
          _filter();
        },
        onClose: _closeSearch,
        actions: actions,
      );
    }
    final layer = widget.onClose != null && !PlatformUtils.isDesktop;
    return FluxPageBar(
      automaticallyImplyLeading: false,
      centerTitle: widget.workspace ? false : null,
      leading: widget.workspace
          ? null
          : FluxIconButton(
              label: layer ? l.miniApp_backToCommunity : l.common_back,
              icon: AppIcon(layer ? AppIcons.chevronUp : AppIcons.back),
              onPressed: widget.onClose ?? () => Navigator.maybePop(context),
            ),
      title: Text(l.miniApp_title),
      actions: [
        FluxIconButton(
          label: l.miniApp_search,
          icon: AppIcon(AppIcons.magnifier),
          onPressed: _openSearch,
        ),
        ...actions,
      ],
    );
  }

  Widget _buildDirectoryFooter(BuildContext context) {
    if (_directory.apps.isEmpty) return const SliverToBoxAdapter();
    final loading = _directory.loadingMore || _directory.loading;
    final failed = _directory.error != null;
    // 宽屏首批结果可能未占满一屏，保留主动加载下一页的入口。
    if (_directory.hasMore && !loading && !failed) {
      return SliverToBoxAdapter(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Center(
            child: FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: _directory.loadMore,
              child: Text(context.l10n.miniApp_loadMore),
            ),
          ),
        ),
      );
    }
    return SliverToBoxAdapter(
      child: PagedListFooter(
        hasMore: _directory.hasMore,
        isLoadingMore: loading,
        isLoadMoreFailed: failed,
        onRetry: _directory.hasMore ? _directory.loadMore : _directory.refresh,
      ),
    );
  }

  Widget _buildDirectoryContent(BuildContext context) {
    final apps = _directory.apps;
    if (_directory.loading && apps.isEmpty) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: FluxSpinner()),
      );
    }
    if (apps.isEmpty && _directory.error != null) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: ErrorView(
          error: _directory.error!,
          onRetry: () => _directory.refresh(),
        ),
      );
    }
    if (apps.isEmpty) {
      return SliverFillRemaining(
        hasScrollBody: false,
        child: MiniAppDirectoryEmpty(
          favorites: _directory.favorites && _directory.query.isEmpty,
          onDiscover: () {
            _searchFocus.unfocus();
            setState(() => _searching = false);
            _filter(favorites: false);
          },
        ),
      );
    }
    if (!identical(apps, _cardApps)) {
      _cardApps = apps;
      final ids = {for (final app in apps) app.id};
      _cards.removeWhere((id, _) => !ids.contains(id));
    }
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      sliver: SliverLayoutBuilder(
        builder: (context, constraints) {
          final scale = MediaQuery.textScalerOf(context);
          // 给标题和统计留足宽度，窄屏及大字号使用单列。
          final minCardWidth = 264 * (scale.scale(14) / 14).clamp(1.0, 2.0);
          final columns =
              ((constraints.crossAxisExtent + 10) / (minCardWidth + 10))
                  .floor()
                  .clamp(1, 3);
          if (columns == 1) {
            return SliverPadding(
              padding: const EdgeInsets.only(bottom: 3),
              sliver: SliverList.builder(
                itemCount: apps.length,
                itemBuilder: (context, index) => FluxListItem(
                  index: index,
                  count: apps.length,
                  gap: FluxListGroup.defaultGap,
                  child: _card(apps[index]),
                ),
              ),
            );
          }
          return SliverList.builder(
            itemCount: (apps.length + columns - 1) ~/ columns,
            itemBuilder: (context, row) {
              final start = row * columns;
              final end = (start + columns).clamp(0, apps.length);
              final rowApps = apps.sublist(start, end);
              // 每次只布局可见行的两到三张卡片，行高由实际内容决定。
              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: IntrinsicHeight(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      for (final (index, app) in rowApps.indexed) ...[
                        if (index > 0) const SizedBox(width: 10),
                        Expanded(
                          child: RepaintBoundary(
                            child: FluxListItem(
                              index: 0,
                              count: 1,
                              child: _card(app),
                            ),
                          ),
                        ),
                      ],
                      for (
                        var index = rowApps.length;
                        index < columns;
                        index++
                      ) ...[
                        const SizedBox(width: 10),
                        const Expanded(child: SizedBox.shrink()),
                      ],
                    ],
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  /// 追加分页后已有卡片返回同一实例，框架跳过它们的重建，只构建新增卡片。
  Widget _card(MiniApp app) {
    final opening = _openingAppId == app.id;
    final cached = _cards[app.id];
    if (cached != null &&
        identical(cached.app, app) &&
        cached.opening == opening) {
      return cached.widget;
    }
    final card = MiniAppDiscoveryRow(
      key: ValueKey(app.id),
      app: app,
      opening: opening,
      onOpen: () => _open(app),
      onInfo: () => _info(app),
    );
    _cards[app.id] = (app: app, opening: opening, widget: card);
    return card;
  }

  Future<void> _info(MiniApp app) async {
    if (_showingInfo || _openingAppId != null || !_active) return;
    _showingInfo = true;
    FocusScope.of(context).unfocus();
    if (!PlatformUtils.isDesktop) unawaited(HapticFeedback.selectionClick());
    final generation = AuthSession().generation;
    try {
      final launched = await MiniAppDetailPage.show(context, app.id);
      if (launched && mounted && AuthSession().isValid(generation)) {
        _directory.refresh();
      }
    } finally {
      _showingInfo = false;
    }
  }

  Future<void> _open(MiniApp app) async {
    if (_openingAppId != null || _showingInfo) return;
    FocusScope.of(context).unfocus();
    final generation = AuthSession().generation;
    setState(() => _openingAppId = app.id);
    try {
      final details = await ref.read(miniAppServiceProvider).details(app.id);
      if (!mounted || !_active || !AuthSession().isValid(generation)) {
        return;
      }
      await MiniAppRunnerPage.open(context, details);
      if (mounted && AuthSession().isValid(generation)) _directory.refresh();
    } catch (_) {
      if (mounted) {
        ToastService.showError(context.l10n.miniApp_unavailable);
      }
    } finally {
      if (mounted) setState(() => _openingAppId = null);
    }
  }
}

/// 只在选取的目录状态变化时重建；页面自身 setState 时随父级正常重建。
class _DirectorySelector extends StatefulWidget {
  const _DirectorySelector({
    required this.directory,
    required this.select,
    required this.builder,
  });
  final MiniAppDirectoryController directory;
  final Object? Function(MiniAppDirectoryController directory) select;
  final WidgetBuilder builder;

  @override
  State<_DirectorySelector> createState() => _DirectorySelectorState();
}

class _DirectorySelectorState extends State<_DirectorySelector> {
  late Object? _selected;

  @override
  void initState() {
    super.initState();
    _selected = widget.select(widget.directory);
    widget.directory.addListener(_changed);
  }

  @override
  void didUpdateWidget(_DirectorySelector oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.directory != widget.directory) {
      oldWidget.directory.removeListener(_changed);
      widget.directory.addListener(_changed);
    }
    _selected = widget.select(widget.directory);
  }

  void _changed() {
    final selected = widget.select(widget.directory);
    if (selected == _selected) return;
    setState(() => _selected = selected);
  }

  @override
  void dispose() {
    widget.directory.removeListener(_changed);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context);
}
