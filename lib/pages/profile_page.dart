import 'package:common_ui/common_ui.dart';
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../modules/mini_apps/mini_app_navigation.dart';
import '../providers/discourse_providers.dart';
import '../providers/selected_topic_provider.dart';
import '../providers/shortcut_provider.dart';
import '../widgets/desktop_refresh_indicator.dart';
import 'forum_preferences/forum_preferences_page.dart';
import 'groups_page.dart';
import 'forum_preferences/status_dialog.dart';
import '../services/preloaded_data_service.dart';
import '../services/network/exceptions/oauth_exception.dart';
import '../services/browser_tabs.dart';
import '../widgets/browser/browser_entry_scope.dart';
import 'login_page.dart';
import '../widgets/auth/qr_login_sheet.dart';
import 'browsing_history_page.dart';
import 'bookmarks_page.dart';
import 'export_history_page.dart';
import 'webview_page.dart';
import 'download_list_page.dart';
import '../models/download_item.dart';
import '../providers/download_provider.dart';
import 'my_topics_page.dart';
import 'my_badges_page.dart';
import 'user_profile_page.dart';
import 'trust_level_requirements_page.dart';

import 'package:m3e_ui/m3e_ui.dart';

import '../widgets/common/loading_dialog.dart';
import '../widgets/common/notification_icon_button.dart';
import '../widgets/common/flair_badge.dart';
import '../widgets/common/smart_avatar.dart';
import '../providers/app_state_refresher.dart';
import '../modules/metaverse/metaverse_registry.dart';
import 'metaverse_page.dart';

import 'package:ai_model_manager/ai_model_manager.dart';

import 'topic_detail_page/topic_detail_page.dart';
import 'drafts_page.dart';
import 'following_feed_page.dart';
import 'pending_posts_page.dart';
import 'private_messages_page.dart';
import 'chat/chat_list_page.dart';
import 'invite_links_page.dart';
import '../providers/ldc_providers.dart';
import '../widgets/ldc_balance_card.dart';
import '../providers/cdk_providers.dart';
import '../widgets/cdk_balance_card.dart';
import '../models/profile_stats_config.dart';
import '../providers/directory_providers.dart';
import '../providers/profile_stats_provider.dart';
import '../widgets/profile_stats_card.dart';
import '../widgets/common/spotlight_overlay.dart';
import 'profile_stats_edit_page.dart';
import '../l10n/s.dart';
import '../navigation/nav_action_bus.dart';
import '../services/toast_service.dart';
import '../utils/dialog_utils.dart';
import '../utils/responsive.dart';
import '../services/log/log_writer.dart';
import '../providers/theme_provider.dart';
import '../widgets/layout/master_detail_layout.dart';
import '../theme/app_colors.dart';
import '../widgets/common/emoji_text.dart';

/// 个人页面
class ProfilePage extends ConsumerStatefulWidget {
  final bool isActive;
  const ProfilePage({super.key, this.isActive = false});

  @override
  ConsumerState<ProfilePage> createState() => _ProfilePageState();
}

class _ProfilePageState extends ConsumerState<ProfilePage> {
  late ScrollController _scrollController;
  late ScrollController _rightScrollController;
  bool _showTitle = false;
  bool _isRefreshing = false;
  bool _ldcProcessing = false;
  bool _cdkProcessing = false;

  // 子域卡片（CDK/LDC 余额、connect.linux.do 统计）是否已允许请求:
  // 仅在本页首次成为活跃 tab 后置 true，避免 IndexedStack 冷启动预构建本页时
  // 提前触发子域请求（撞上冷启动 CF 挑战窗口 / SSO 限流）。
  bool _everActive = false;

  // 统计卡片引导
  static const String _guideKey = 'profile_stats_card_guide_shown';
  final GlobalKey _statsCardKey = GlobalKey();
  bool _guideShown = false;

  @override
  void initState() {
    super.initState();
    _scrollController = ScrollController();
    _scrollController.addListener(_onScroll);
    _rightScrollController = ScrollController();
    // 启动即为活跃 tab(如默认进入本页)时允许立即请求;否则等首次切入。
    _everActive = widget.isActive;
  }

  @override
  void didUpdateWidget(ProfilePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // tab 切换时 isActive 变化
    if (widget.isActive && !oldWidget.isActive) {
      // 首次切入本页才触发余额与 connect 统计请求,避免冷启动预构建即请求。
      // didUpdateWidget 后 framework 会自动 rebuild,无需 setState。
      _everActive = true;
      if (!_guideShown) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _tryShowStatsGuide();
        });
      }
    }
  }

  /// 刷新页面数据。
  ///
  /// [showAppBarIndicator] 为 false 时不点亮 AppBar 的刷新指示:
  /// 下拉/快捷键刷新自带圆片 spinner,再亮 AppBar 就是同屏双 loading;
  /// AppBar 指示只留给无下拉指示器的静默刷新(tab 切回等)。
  Future<void> _refreshData({bool showAppBarIndicator = true}) async {
    if (!mounted) return;
    if (showAppBarIndicator) setState(() => _isRefreshing = true);
    try {
      // LDC/CDK 与 connectStats 现在都只 watch currentUser.username，
      // refreshSilently 不会再连带触发它们 rebuild，需要显式刷新
      final prefs = ref.read(sharedPreferencesProvider);
      final ldcEnabled = prefs.getBool(LdcUserInfoNotifier.enabledKey) ?? false;
      final cdkEnabled = prefs.getBool(CdkUserInfoNotifier.enabledKey) ?? false;
      final useConnectStats =
          ref.read(profileStatsConfigProvider).dataSource ==
          StatsDataSource.connect;
      await Future.wait([
        ref.read(currentUserProvider.notifier).refreshSilently(force: true),
        ref.read(userSummaryProvider.notifier).refresh(),
        if (useConnectStats) ref.read(connectStatsProvider.notifier).refresh(),
        if (ldcEnabled && !_ldcProcessing)
          ref.read(ldcUserInfoProvider.notifier).refresh(),
        if (cdkEnabled && !_cdkProcessing)
          ref.read(cdkUserInfoProvider.notifier).refresh(),
      ]);
    } finally {
      if (mounted && showAppBarIndicator) {
        setState(() => _isRefreshing = false);
      }
    }
  }

  @override
  void dispose() {
    SpotlightOverlay.dismiss();
    _scrollController.dispose();
    _rightScrollController.dispose();
    super.dispose();
  }

  /// 统计卡片引导：页面可见且卡片已渲染时触发（仅一次）
  Future<void> _tryShowStatsGuide() async {
    if (_guideShown) return;
    if (!widget.isActive) return;

    final renderObj =
        _statsCardKey.currentContext?.findRenderObject() as RenderBox?;
    if (renderObj == null || !renderObj.hasSize) return;

    _guideShown = true;

    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_guideKey) == true) return;
    await prefs.setBool(_guideKey, true);

    if (!mounted) return;
    SpotlightOverlay.show(
      context,
      targetKey: _statsCardKey,
      message: S.current.profileStats_guideMessage,
    );
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;

    // 发布"距顶进度"给底栏图标（NavActionBus 的 progress provider）
    _publishProfileScrollProgress();

    // 双栏模式下头像始终可见，无需标题动画
    if (MasterDetailLayout.canShowBothPanesFor(context)) {
      if (_showTitle) setState(() => _showTitle = false);
      return;
    }

    // 当滚动超过一定距离（例如头像区域的高度）时显示标题
    // 头像(72) + padding(大概20)
    final show = _scrollController.offset > 80;
    if (show != _showTitle) {
      setState(() {
        _showTitle = show;
      });
    }
  }

  void _publishProfileScrollProgress() {
    final raw = _scrollController.offset;
    final progress = raw < 0 ? 0.0 : raw;
    final current = ref.read(navScrollProgressProvider(NavEntryIds.profile));
    final atZero = progress == 0 && current != 0;
    final crossed =
        (progress >= navScrollIconThreshold) !=
        (current >= navScrollIconThreshold);
    if (!atZero && !crossed && (progress - current).abs() < 4.0) return;
    ref.read(navScrollProgressProvider(NavEntryIds.profile).notifier).state =
        progress;
  }

  Future<void> _goToLogin() async {
    // 提前捕获 container:登录路由弹出/平行视界重挂载可能让本元素短暂
    // deactivate(此时 mounted 仍为 true),任何祖先查找(context.l10n、
    // Navigator.of、containerOf)都会抛错;曾因此把 refreshAll 整段掐死,
    // 表现为扫码登录成功后 UI 无登录态、要重启才恢复。
    final container = ProviderScope.containerOf(context, listen: false);
    final result = await Navigator.of(context)
        .push<bool>(InteractionPageRoute(builder: (_) => const LoginPage()));
    if (result != true) return;

    // 等一帧让路由弹出与重挂载稳定;deactivate 未复活的元素此刻已 unmount,
    // mounted 重新可信。刷新在任何分支都必须执行,不依赖本元素存活。
    await WidgetsBinding.instance.endOfFrame;
    AppStateRefresher.refreshAll(container);

    if (!mounted) return;
    final loading = LoadingDialog.show(
      context,
      message: S.current.profile_loadingData,
    );
    try {
      await Future.wait([
        container.read(currentUserProvider.future),
        container.read(userSummaryProvider.future),
      ]).timeout(const Duration(seconds: 10));
    } catch (e) {
      debugPrint('[ProfilePage] 登录后刷新失败/超时: $e');
      // 超时或错误时继续
    } finally {
      loading.hide();
    }
  }

  Future<void> _logout() async {
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.l10n.profile_confirmLogout),
        content: Text(context.l10n.profile_logoutContent),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(context.l10n.common_cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(context.l10n.common_exit),
          ),
        ],
      ),
    );

    if (confirmed == true && mounted) {
      // provider 容器要在 widget 销毁前取好:resetForLogout 执行时本页可能
      // 已经不在树上,那时再 ProviderScope.containerOf(context) 会失败。
      final container = ProviderScope.containerOf(context, listen: false);

      // 用 controller 而非静态 hide(context):resetForLogout 会 invalidate
      // 整棵 provider 树,本页 widget 随之销毁,mounted 变 false —— 若用
      // `if (mounted) LoadingDialog.hide(context)`,这段会被整体跳过,弹窗
      // 永久留在根 navigator 上(现象:一直卡「正在退出…」)。
      // controller 持有 NavigatorState,不依赖本 widget 的生命周期。
      final loading = LoadingDialog.show(
        context,
        message: context.l10n.profile_loggingOut,
      );

      // 记录主动退出日志
      LogWriter.instance.write({
        'timestamp': DateTime.now().toIso8601String(),
        'level': 'info',
        'type': 'lifecycle',
        'event': 'logout_active',
        'message': '用户主动退出登录',
      });

      try {
        await ref.read(discourseServiceProvider).logout(callApi: true);
        // 这里刻意不判 mounted:provider 容器的生命周期与本 widget 无关,
        // 状态重置必须执行完(否则登出后残留上一个账号的缓存)。
        await AppStateRefresher.resetForLogout(container);
      } catch (e) {
        debugPrint('[ProfilePage] 退出登录异常: $e');
        LogWriter.instance.write({
          'timestamp': DateTime.now().toIso8601String(),
          'level': 'warning',
          'type': 'lifecycle',
          'event': 'logout_error',
          'message': '退出登录过程出错，本地状态已尽力清理',
          'error': e.toString(),
        });
      } finally {
        loading.hide();
      }
    }
  }

  Future<void> _reauthorizeLdc() async {
    if (!mounted || _ldcProcessing) return;
    await _reauthorizeBuiltin('ldc', (value) => _ldcProcessing = value);
  }

  Future<void> _reauthorizeCdk() async {
    if (!mounted || _cdkProcessing) return;
    await _reauthorizeBuiltin('cdk', (value) => _cdkProcessing = value);
  }

  /// 重新授权内置服务。
  ///
  /// 授权流程、会话刷新与提示文案都由服务自己提供，个人页只管转圈和提示，
  /// 与元宇宙页共用同一套 [MetaverseService] 实现。
  Future<void> _reauthorizeBuiltin(
    String id,
    void Function(bool value) setProcessing,
  ) async {
    final service = builtinMetaverseServices.firstWhere((s) => s.id == id);
    setState(() => setProcessing(true));
    try {
      final done = await service.reauthorize(
        context,
        ProviderScope.containerOf(context, listen: false),
      );
      if (done && mounted) {
        ToastService.showSuccess(service.reauthorizedMessage());
      }
    } catch (e) {
      if (mounted) {
        if (OAuthErrorPolicy.isCfChallenge(e)) {
          ToastService.showInfo(S.current.cf_dataBlockedByChallenge);
        } else {
          ToastService.showError(S.current.metaverse_authFailed(e.toString()));
        }
      }
    } finally {
      if (mounted) setState(() => setProcessing(false));
    }
  }

  Future<void> _openProfileEdit() async {
    final username = ref.read(currentUserProvider).value?.username;
    if (username == null || username.isEmpty) return;
    final changed = await Navigator.of(context).push<String>(
      InteractionPageRoute(
        builder: (_) => ForumPreferencesPage(
          username: username,
          initialSection: ForumPreferenceSection.account,
        ),
      ),
    );
    if (changed != null && mounted) {
      await ref
          .read(currentUserProvider.notifier)
          .refreshSilently(force: true, preserveStatus: true);
      if (mounted) await ref.read(userSummaryProvider.notifier).refresh();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final userState = ref.watch(currentUserProvider);
    final isLoggedIn = userState.value != null;
    final user = userState.value;
    final displayName = user?.name ?? user?.username ?? '';

    final isOffline =
        userState.hasError && userState.hasValue && userState.value != null;
    final showWideLayout = MasterDetailLayout.canShowBothPanesFor(context);

    // 监听底栏派发的快捷动作（仅活跃 tab 响应）
    ref.listen(navActionBusProvider, (_, event) {
      if (event == null) return;
      if (event.targetId != NavEntryIds.profile) return;
      if (!widget.isActive) return;
      switch (event.action) {
        case NavAction.scrollToTop:
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              0,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOut,
            );
          }
          break;
        case NavAction.refresh:
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              0,
              duration: const Duration(milliseconds: 300),
              curve: Curves.easeOut,
            );
          }
          _refreshData();
          ref.resetNavScrollProgress(NavEntryIds.profile);
          break;
      }
    });

    final scaffold = Scaffold(
      appBar: AppBar(
        title: !showWideLayout && _showTitle && displayName.isNotEmpty
            ? GestureDetector(
                onTap: () {
                  _scrollController.animateTo(
                    0,
                    duration: const Duration(milliseconds: 300),
                    curve: Curves.easeOut,
                  );
                },
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SmartAvatar(
                      imageUrl: user?.getAvatarUrl(),
                      radius: 14,
                      fallbackText: displayName,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      displayName,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 16,
                      ),
                    ),
                  ],
                ),
              )
            : null,
        centerTitle: false,
        actions: isLoggedIn
            ? [
                // 状态指示（固定占位，避免后方图标闪烁）
                AnimatedSwitcher(
                  duration: const Duration(milliseconds: 200),
                  child: _isRefreshing
                      ? const SizedBox(
                          key: ValueKey('refreshing'),
                          width: 48,
                          height: 48,
                          child: Center(child: LoadingSpinner(size: 18)),
                        )
                      : isOffline
                      ? SizedBox(
                          key: const ValueKey('offline'),
                          width: 48,
                          height: 48,
                          child: Icon(
                            Symbols.cloud_off_rounded,
                            color: theme.colorScheme.outline,
                          ),
                        )
                      : const SizedBox(key: ValueKey('idle'), width: 0),
                ),
                IconButton(
                  icon: const Icon(Symbols.manage_accounts_rounded),
                  tooltip: context.l10n.profile_editProfile,
                  onPressed: _openProfileEdit,
                ),
                // 侧栏模式下通知角标已在侧栏头像上显示
                if (!Responsive.showNavigationRail(context))
                  const Padding(
                    padding: EdgeInsets.only(right: 8.0),
                    child: NotificationIconButton(),
                  ),
              ]
            : null,
      ),
      // 「我的」页是**导航枢纽**:所有入口(话题/设置/资料…)一律开
      // 新页面,不做右栏平行视界(曾接过 panes 宿主,用户拍板退役:
      // 本页不存在"切换别的页面"的语义)。宽屏纯静态双栏(左资料卡
      // 右功能卡),窄屏单列。
      body: showWideLayout
          ? MasterDetailLayout(
              // 左栏是定宽资料卡,保持固定 360:不可拖拽、不随窗口
              // 比例放宽。
              masterWidth: 360,
              resizableMaster: false,
              master: _buildLeftPanel(theme),
              emptyDetail: _buildRightPanel(theme),
            )
          : _buildMobileBody(theme),
    );
    return scaffold;
  }

  /// 手机端：保持原有单列布局
  Widget _buildMobileBody(ThemeData theme) {
    final userState = ref.watch(currentUserProvider);
    final isLoggedIn = userState.value != null;
    final user = userState.value;
    final isLoadingInitial = userState.isLoading && !userState.hasValue;
    final hasError = userState.hasError && !userState.hasValue;
    final errorMessage = userState.error?.toString() ?? '';

    return DesktopRefreshIndicator(
      refreshNotifier: masterRefreshNotifier,
      shouldRefresh: () => widget.isActive,
      onRefresh: () => _refreshData(showAppBarIndicator: false),
      child: ListView(
        controller: _scrollController,
        // 底部让出 extendBody 注入的底栏高度
        padding: EdgeInsets.only(
          left: 16,
          right: 16,
          top: 12,
          bottom: 12 + MediaQuery.paddingOf(context).bottom,
        ),
        children: [
          const _ProfileHeader(),
          const SizedBox(height: 24),

          if (isLoadingInitial)
            const Center(
              child: Padding(
                padding: EdgeInsets.all(64),
                child: LoadingSpinner(),
              ),
            )
          else if (hasError)
            _buildError(theme, errorMessage)
          else if (isLoggedIn)
            _buildStatsCardWithGuide(),

          _buildBalanceCards(),

          if (isLoggedIn) ...[
            _buildContentCard(theme),
            const SizedBox(height: 20),
            _buildCommunityCard(
              theme,
              canAccessInviteLinks: (user?.trustLevel ?? 0) >= 3,
            ),
            const SizedBox(height: 20),
          ],

          _buildSystemAndToolsCard(theme),
          const SizedBox(height: 32),
          _buildAuthButton(theme, isLoggedIn),
          const SizedBox(height: 48),
        ],
      ),
    );
  }

  /// 左面板：资料卡 + 统计 + 余额卡片 + 登录/退出按钮固定底部
  Widget _buildLeftPanel(ThemeData theme) {
    final userState = ref.watch(currentUserProvider);
    final isLoggedIn = userState.value != null;
    final isLoadingInitial = userState.isLoading && !userState.hasValue;
    final hasError = userState.hasError && !userState.hasValue;
    final errorMessage = userState.error?.toString() ?? '';

    return Column(
      children: [
        Expanded(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Column(
              children: [
                const _ProfileHeader(),
                const SizedBox(height: 24),

                if (isLoadingInitial)
                  const Center(
                    child: Padding(
                      padding: EdgeInsets.all(64),
                      child: LoadingSpinner(),
                    ),
                  )
                else if (hasError)
                  _buildError(theme, errorMessage)
                else if (isLoggedIn)
                  _buildStatsCardWithGuide(),

                _buildBalanceCards(),

                if (isLoggedIn) ...[
                  _buildContentCard(theme),
                  const SizedBox(height: 24),
                ],
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: _buildAuthButton(theme, isLoggedIn),
        ),
      ],
    );
  }

  /// 右面板：功能菜单卡片
  Widget _buildRightPanel(ThemeData theme) {
    final userState = ref.watch(currentUserProvider);
    final isLoggedIn = userState.value != null;
    final user = userState.value;

    return DesktopRefreshIndicator(
      refreshNotifier: masterRefreshNotifier,
      shouldRefresh: () => widget.isActive,
      onRefresh: () => _refreshData(showAppBarIndicator: false),
      child: ListView(
        controller: _rightScrollController,
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        children: [
          if (isLoggedIn) ...[
            _buildCommunityCard(
              theme,
              canAccessInviteLinks: (user?.trustLevel ?? 0) >= 3,
            ),
            const SizedBox(height: 20),
          ],
          _buildSystemAndToolsCard(theme),
          const SizedBox(height: 48),
        ],
      ),
    );
  }

  /// LDC/CDK 余额卡片（共用组件）
  Widget _buildBalanceCards() {
    // 仅本页首次成为活跃 tab 后才渲染余额卡片;未激活时返回空,不建 Consumer、
    // 不 watch provider,从而不触发 cdk/ldc user-info 请求。
    if (!_everActive) return const SizedBox.shrink();
    return Consumer(
      builder: (context, ref, _) {
        final prefs = ref.watch(sharedPreferencesProvider);
        final ldcEnabled = prefs.getBool(LdcUserInfoNotifier.enabledKey) ?? false;
        final cdkEnabled = prefs.getBool(CdkUserInfoNotifier.enabledKey) ?? false;

        if (!ldcEnabled && !cdkEnabled) return const SizedBox.shrink();

        return Column(
          children: [
            SegmentedCardGroup(
              children: [
                if (ldcEnabled)
                  LdcBalanceCard(
                    inline: true,
                    isProcessing: _ldcProcessing,
                    onReauthorize: () => _reauthorizeLdc(),
                  ),
                if (cdkEnabled)
                  CdkBalanceCard(
                    inline: true,
                    isProcessing: _cdkProcessing,
                    onReauthorize: () => _reauthorizeCdk(),
                  ),
              ],
            ),
            const SizedBox(height: 24),
          ],
        );
      },
    );
  }

  Widget _buildError(ThemeData theme, String error) {
    return Card(
      color: theme.colorScheme.errorContainer.withValues(alpha: 0.3),
      shape: RoundedSuperellipseBorder(borderRadius: context.shapes.borderRadius(20)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          children: [
            Icon(Symbols.error_rounded, color: theme.colorScheme.error),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                '${context.l10n.common_loadFailed}: $error',
                style: theme.textTheme.bodySmall,
              ),
            ),
            TextButton(
              onPressed: () => ref.invalidate(currentUserProvider),
              child: Text(context.l10n.common_retry),
            ),
          ],
        ),
      ),
    );
  }

  /// 统计卡片 + 引导触发
  Widget _buildStatsCardWithGuide() {
    return Column(
      children: [
        ProfileStatsCard(
          statsCardKey: _statsCardKey,
          enableConnectFetch: _everActive,
          onEdit: () => Navigator.push(
            context,
            InteractionPageRoute(builder: (_) => const ProfileStatsEditPage()),
          ),
        ),
        const SizedBox(height: 24),
      ],
    );
  }

  void _openDrafts() {
    // 草稿页是独立的双栏页(宽屏自带"左列表右话题"),所有入口统一
    // 全屏打开,不再往「我的」页右栏塞草稿层。
    Navigator.push(
      context,
      InteractionPageRoute(builder: (_) => const DraftsPage()),
    );
  }

  Widget _buildContentCard(ThemeData theme) {
    final actions = [
      (
        icon: Symbols.article_rounded,
        iconColor: context.appColors.blue,
        title: context.l10n.profile_myTopics,
        onTap: () => Navigator.push(
          context,
          InteractionPageRoute(builder: (_) => const MyTopicsPage()),
        ),
      ),
      (
        icon: Symbols.bookmark_rounded,
        iconColor: context.appColors.orange,
        title: context.l10n.profile_myBookmarks,
        onTap: () => Navigator.push(
          context,
          InteractionPageRoute(builder: (_) => const BookmarksPage()),
        ),
      ),
      (
        icon: Symbols.drafts_rounded,
        iconColor: context.appColors.teal,
        title: context.l10n.profile_myDrafts,
        onTap: _openDrafts,
      ),
      (
        icon: Symbols.history_rounded,
        iconColor: context.appColors.purple,
        title: context.l10n.profile_browsingHistory,
        onTap: () => Navigator.push(
          context,
          InteractionPageRoute(builder: (_) => const BrowsingHistoryPage()),
        ),
      ),
    ];

    return Card(
      shape: RoundedSuperellipseBorder(borderRadius: context.shapes.borderRadius(20)),
      clipBehavior: Clip.antiAlias,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            const spacing = 8.0;
            final columns = constraints.maxWidth < 220
                ? 1
                : constraints.maxWidth < 300
                ? 2
                : 4;
            final itemWidth =
                (constraints.maxWidth - spacing * (columns - 1)) / columns;

            return Wrap(
              spacing: spacing,
              runSpacing: spacing,
              children: [
                for (final action in actions)
                  SizedBox(
                    width: itemWidth,
                    child: _buildCompactActionItem(
                      theme,
                      action.icon,
                      action.iconColor,
                      action.title,
                      action.onTap,
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildCompactActionItem(
    ThemeData theme,
    IconData icon,
    Color iconColor,
    String title,
    VoidCallback onTap,
  ) {
    return InkWell(
      onTap: onTap,
      customBorder: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(12),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        child: SizedBox(
          width: double.infinity,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: ShapeDecoration(
                  color: iconColor.withValues(alpha: 0.1),
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(12),
                  ),
                ),
                child: Icon(icon, color: iconColor, size: 22),
              ),
              const SizedBox(height: 6),
              Text(
                title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                  fontSize: 12,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildCommunityCard(
    ThemeData theme, {
    required bool canAccessInviteLinks,
  }) {
    return SegmentedCardGroup(
      children: [
        _buildOptionTile(
          icon: Symbols.mail_rounded,
          iconColor: context.appColors.indigo,
          title: context.l10n.profile_privateMessages,
          onTap: () => Navigator.push(
            context,
            InteractionPageRoute(builder: (_) => const PrivateMessagesPage()),
          ),
        ),
        _buildOptionTile(
          icon: Symbols.forum_rounded,
          iconColor: context.appColors.teal,
          title: context.l10n.chat_title,
          onTap: () => Navigator.push(
            context,
            InteractionPageRoute(builder: (_) => const ChatListPage()),
          ),
        ),
        _buildOptionTile(
          icon: Symbols.rss_feed_rounded,
          title: context.l10n.followingFeed_profileEntry,
          onTap: () => Navigator.push(
            context,
            InteractionPageRoute(builder: (_) => const FollowingFeedPage()),
          ),
        ),
        _buildOptionTile(
          icon: Symbols.groups_rounded,
          title: context.l10n.userProfile_groups,
          onTap: () => Navigator.push(
            context,
            InteractionPageRoute(builder: (_) => const GroupsPage()),
          ),
        ),
        _buildOptionTile(
          icon: Symbols.pending_actions_rounded,
          iconColor: context.appColors.amber,
          title: context.l10n.review_myPending,
          onTap: () => Navigator.push(
            context,
            InteractionPageRoute(builder: (_) => const PendingPostsPage()),
          ),
        ),
        _buildOptionTile(
          icon: Symbols.military_tech_rounded,
          iconColor: context.appColors.amber[700]!,
          title: context.l10n.profile_myBadges,
          onTap: () => Navigator.push(
            context,
            InteractionPageRoute(builder: (_) => const MyBadgesPage()),
          ),
        ),
        _buildOptionTile(
          icon: Symbols.verified_user_rounded,
          iconColor: context.appColors.green,
          title: context.l10n.profile_trustRequirements,
          onTap: () => Navigator.push(
            context,
            InteractionPageRoute(
              builder: (_) => const TrustLevelRequirementsPage(),
            ),
          ),
        ),
        if (canAccessInviteLinks)
          _buildOptionTile(
            icon: Symbols.link_rounded,
            iconColor: context.appColors.cyan,
            title: context.l10n.profile_inviteLinks,
            onTap: () => Navigator.push(
              context,
              InteractionPageRoute(builder: (_) => const InviteLinksPage()),
            ),
          ),
        _buildOptionTile(
          icon: Symbols.history_edu_rounded,
          iconColor: context.appColors.pink,
          title: context.l10n.exportHistory_title,
          onTap: () => Navigator.push(
            context,
            InteractionPageRoute(builder: (_) => const ExportHistoryPage()),
          ),
        ),
        _buildOptionTile(
          icon: Symbols.explore_rounded,
          iconColor: context.appColors.deepOrange,
          title: context.l10n.profile_metaverse,
          onTap: () => Navigator.push(
            context,
            InteractionPageRoute(builder: (_) => const MetaversePage()),
          ),
        ),
      ],
    );
  }

  Widget _buildSystemAndToolsCard(ThemeData theme) {
    final browserTabs = ref.watch(browserTabsProvider);
    final activeDownloads = ref.watch(
      downloadProvider.select(
        (items) => items
            .where((item) => item.status == DownloadItemStatus.downloading)
            .length,
      ),
    );
    return SegmentedCardGroup(
      children: [
        _buildOptionTile(
          icon: Symbols.apps_rounded,
          title: context.l10n.miniApp_title,
          onTap: () => openMiniAppGallery(context),
        ),
        ListenableBuilder(
          listenable: browserTabs,
          builder: (context, _) {
            final count = browserTabs.minimizedBrowserPageCount;
            return _buildOptionTile(
              icon: Symbols.language_rounded,
              iconColor: context.appColors.blue,
              title: context.l10n.profile_myBrowser,
              subtitle: count > 0
                  ? context.l10n.webview_continueBrowsing
                  : null,
              status: count > 0
                  ? context.l10n.webview_minimizedCount(count)
                  : null,
              onTap: () => WebViewPage.openBrowser(
                context, entry: BrowserEntry.profile,
              ),
            );
          },
        ),
        _buildOptionTile(
          icon: Symbols.download_rounded,
          iconColor: context.appColors.teal,
          title: context.l10n.webview_downloadEntry,
          status: activeDownloads > 0
              ? context.l10n.webview_downloadActiveCount(activeDownloads)
              : null,
          onTap: () => Navigator.push(
            context,
            InteractionPageRoute(builder: (_) => const DownloadListPage()),
          ),
        ),
        _buildOptionTile(
          icon: Symbols.smart_toy_rounded,
          iconColor: context.appColors.cyan,
          title: context.l10n.profile_aiModelService,
          onTap: () => Navigator.push(
            context,
            InteractionPageRoute(
              builder: (_) => AiProvidersPage(
                onOpenSession: (ctx, topicId, sessionId) {
                  Navigator.push(
                    ctx,
                    InteractionPageRoute(
                      builder: (_) => TopicDetailPage(
                        topicId: topicId,
                        autoOpenAiChat: true,
                        initialSessionId: sessionId,
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
        _buildOptionTile(
          icon: Symbols.settings_rounded,
          iconColor: context.appColors.blueGrey,
          title: context.l10n.profile_settings,
          // 导航枢纽语义:开新页面(本页无 EmbeddedStackScope,
          // openSettings 自然走全屏 push,与其他入口一致)。
          onTap: () => EmbeddedStackScope.openSettings(context),
        ),
      ],
    );
  }

  Widget _buildOptionTile({
    required IconData icon,
    Color? iconColor,
    required String title,
    String? subtitle,
    String? status,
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
            // iOS 风格的图标容器保留，因为这不违和且好看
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
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontSize: 15,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  if (subtitle != null)
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                ],
              ),
            ),
            if (status != null)
              Expanded(
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(end: 8),
                  child: Text(
                    status,
                    textAlign: TextAlign.end,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      color: context.emphasis.accent,
                    ),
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

  Widget _buildAuthButton(ThemeData theme, bool isLoggedIn) {
    if (isLoggedIn) {
      return Center(
        child: TextButton.icon(
          onPressed: _logout,
          icon: Icon(
            Symbols.logout_rounded,
            size: 18,
            color: theme.colorScheme.error.withValues(alpha: 0.8),
          ),
          label: Text(
            context.l10n.profile_logoutCurrentAccount,
            style: TextStyle(
              color: theme.colorScheme.error.withValues(alpha: 0.8),
              fontWeight: FontWeight.w500,
            ),
          ),
          style: TextButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
            backgroundColor: theme.colorScheme.errorContainer.withValues(
              alpha: 0.1,
            ),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(20),
            ),
          ),
        ),
      );
    } else {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: FilledButton.icon(
          onPressed: _goToLogin,
          icon: const Icon(Symbols.login_rounded, size: 20),
          label: Text(
            context.l10n.profile_loginLinuxDo,
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
          ),
          style: FilledButton.styleFrom(
            minimumSize: const Size(double.infinity, 52),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(16),
            ),
          ),
        ),
      );
    }
  }
}

class _ProfileHeader extends ConsumerWidget {
  const _ProfileHeader();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final userId = ref.watch(
      currentUserProvider.select((value) => value.value?.id),
    );
    final username = ref.watch(
      currentUserProvider.select((value) => value.value?.username),
    );
    final isLoggedIn = ref.watch(
      currentUserProvider.select((value) => value.value != null),
    );
    final canNavigate = username != null && username.isNotEmpty;

    return GestureDetector(
      onTap: canNavigate
          ? () => Navigator.push(
              context,
              InteractionPageRoute(
                builder: (_) => UserProfilePage(username: username),
              ),
            )
          : null,
      behavior: HitTestBehavior.opaque,
      child: Row(
        children: [
          _ProfileAvatarSection(userId: userId, isLoggedIn: isLoggedIn),
          const SizedBox(width: 16),
          const Expanded(child: _ProfileInfoSection()),
          if (isLoggedIn) ...[
            const SizedBox(width: 4),
            IconButton(
              tooltip: context.l10n.login_qrShowCode,
              onPressed: () => showQrLoginSheet(context, username: username),
              icon: const Icon(Symbols.qr_code_rounded, size: 20),
            ),
            Icon(
              Symbols.chevron_right_rounded,
              size: 16,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ],
        ],
      ),
    );
  }
}

class _ProfileAvatarSection extends ConsumerWidget {
  final int? userId;
  final bool isLoggedIn;

  const _ProfileAvatarSection({required this.userId, required this.isLoggedIn});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final avatarUrl = ref.watch(
      currentUserProvider.select((value) => value.value?.getAvatarUrl() ?? ''),
    );
    final flairUrl = ref.watch(
      currentUserProvider.select((value) => value.value?.flairUrl),
    );
    final flairName = ref.watch(
      currentUserProvider.select((value) => value.value?.flairName),
    );
    final flairBgColor = ref.watch(
      currentUserProvider.select((value) => value.value?.flairBgColor),
    );
    final flairColor = ref.watch(
      currentUserProvider.select((value) => value.value?.flairColor),
    );

    return _ProfileAvatar(
      key: ValueKey('profile-avatar-$userId'),
      userId: userId,
      avatarUrl: avatarUrl,
      isLoggedIn: isLoggedIn,
      flairUrl: flairUrl,
      flairName: flairName,
      flairBgColor: flairBgColor,
      flairColor: flairColor,
    );
  }
}

class _ProfileInfoSection extends ConsumerWidget {
  const _ProfileInfoSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final name = ref.watch(
      currentUserProvider.select((value) => value.value?.name),
    );
    final username = ref.watch(
      currentUserProvider.select((value) => value.value?.username),
    );
    final trustLevel = ref.watch(
      currentUserProvider.select((value) => value.value?.trustLevel ?? 0),
    );
    final isLoggedIn = ref.watch(
      currentUserProvider.select((value) => value.value != null),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                name?.trim().isNotEmpty == true
                    ? name!
                    : username ??
                          (isLoggedIn
                              ? context.l10n.common_loading
                              : context.l10n.profile_notLoggedIn),
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w600,
                  fontSize: 22,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (isLoggedIn) ...[
              const SizedBox(width: 8),
              Tooltip(
                message: _getTrustLevelLabel(trustLevel),
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 2,
                  ),
                  decoration: ShapeDecoration(
                    color: theme.colorScheme.secondaryContainer,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(4),
                    ),
                  ),
                  child: Text(
                    context.l10n.user_trustLevelShort(trustLevel),
                    key: const ValueKey('my-profile-level'),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSecondaryContainer,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ],
          ],
        ),
        if (isLoggedIn) ...[
          const SizedBox(height: 4),
          Text(
            '@${username ?? ''}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const _ProfileStatusSection(),
        ] else ...[
          const SizedBox(height: 4),
          Text(
            context.l10n.profile_loginForMore,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ],
    );
  }
}

class _ProfileStatusSection extends ConsumerWidget {
  const _ProfileStatusSection();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final status = ref.watch(
      currentUserProvider.select((value) => value.value?.status),
    );
    final canEdit =
        PreloadedDataService().siteSettingsSync?['enable_user_status'] == true;
    if (!canEdit &&
        !(status?.description?.isNotEmpty ?? false) &&
        !(status?.emoji?.isNotEmpty ?? false)) {
      return const SizedBox.shrink();
    }
    final content = _ProfileStatusContent(
      text:
          status?.description ??
          (canEdit ? context.l10n.forumPrefs_statusPrompt : ''),
      emoji: status?.emoji ?? (canEdit ? 'speech_balloon' : null),
    );
    if (!canEdit) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: DefaultTextStyle.merge(
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
          child: content,
        ),
      );
    }
    return TextButton(
      key: const ValueKey('my-profile-status'),
      style: TextButton.styleFrom(
        foregroundColor: theme.colorScheme.onSurfaceVariant,
        textStyle: theme.textTheme.bodyMedium,
        alignment: AlignmentDirectional.centerStart,
        padding: EdgeInsets.zero,
        minimumSize: const Size(0, 40),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(6),
        ),
      ),
      onPressed: () =>
          editUserStatus(context, ref, ref.read(currentUserProvider).value!),
      child: content,
    );
  }
}

/// 独立的头像组件，使用 AutomaticKeepAliveClientMixin 避免重建
class _ProfileAvatar extends StatefulWidget {
  final int? userId;
  final String avatarUrl;
  final bool isLoggedIn;
  final String? flairUrl;
  final String? flairName;
  final String? flairBgColor;
  final String? flairColor;

  const _ProfileAvatar({
    super.key,
    required this.userId,
    required this.avatarUrl,
    required this.isLoggedIn,
    this.flairUrl,
    this.flairName,
    this.flairBgColor,
    this.flairColor,
  });

  @override
  State<_ProfileAvatar> createState() => _ProfileAvatarState();
}

class _ProfileAvatarState extends State<_ProfileAvatar>
    with AutomaticKeepAliveClientMixin {
  Widget? _cachedAvatarWithFlair;
  String _cachedSignature = '';

  @override
  bool get wantKeepAlive => true;

  String _buildCacheSignature() {
    return '${widget.avatarUrl}_${widget.flairUrl}_${widget.flairName}_${widget.flairBgColor}_${widget.flairColor}';
  }

  @override
  void didUpdateWidget(_ProfileAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    final newSignature = _buildCacheSignature();
    if (newSignature != _cachedSignature) {
      _cachedAvatarWithFlair = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context); // 必须调用以支持 AutomaticKeepAliveClientMixin

    final signature = _buildCacheSignature();
    if (_cachedAvatarWithFlair != null && signature == _cachedSignature) {
      return _cachedAvatarWithFlair!;
    }
    _cachedSignature = signature;

    final theme = Theme.of(context);

    _cachedAvatarWithFlair = AvatarWithFlair(
      key: ValueKey('profile-avatar-flair-${widget.userId}-${widget.flairUrl}'),
      flairSize: 24,
      flairRight: -2,
      flairBottom: -2,
      flairUrl: widget.flairUrl,
      flairName: widget.flairName,
      flairBgColor: widget.flairBgColor,
      flairColor: widget.flairColor,
      avatar: SmartAvatar(
        imageUrl: widget.avatarUrl.isNotEmpty ? widget.avatarUrl : null,
        radius: 36,
        fallbackText: widget.isLoggedIn ? null : '',
        backgroundColor: theme.colorScheme.surfaceContainerHighest,
        border: Border.all(
          color: theme.colorScheme.surfaceContainerHighest,
          width: 1,
        ),
      ),
    );

    return _cachedAvatarWithFlair!;
  }
}

String _getTrustLevelLabel(int level) {
  switch (level) {
    case 0:
      return S.current.user_trustLevel0;
    case 1:
      return S.current.user_trustLevel1;
    case 2:
      return S.current.user_trustLevel2;
    case 3:
      return S.current.user_trustLevel3;
    case 4:
      return S.current.user_trustLevel4;
    default:
      return 'L$level';
  }
}

/// 状态文字和表情共用中线，点击范围随内容宽度收拢。
class _ProfileStatusContent extends StatelessWidget {
  const _ProfileStatusContent({required this.text, this.emoji});

  final String text;
  final String? emoji;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(
      minHeight: MediaQuery.textScalerOf(context).scale(20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (emoji?.isNotEmpty ?? false) ...[
          PreferenceStatusEmoji(emoji!, size: 18),
          if (text.isNotEmpty) const SizedBox(width: 6),
        ],
        if (text.isNotEmpty)
          Flexible(
            child: EmojiText(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
      ],
    ),
  );
}
