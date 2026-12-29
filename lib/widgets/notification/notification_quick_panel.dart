import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/shortcut_binding.dart';
import '../../l10n/s.dart';
import '../../providers/discourse_providers.dart';
import '../../providers/message_bus_providers.dart';
import '../../providers/shortcut_provider.dart';
import '../../providers/preferences_provider.dart';
import '../../pages/notifications_page.dart';
import '../../services/dynamic_content_suspension_service.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/responsive.dart';
import '../../utils/notification_navigation.dart';
import '../../utils/blocked_user_filter.dart';
import '../common/error_view.dart';
import '../common/predictive_back_overlay_handler.dart';
import '../layout/master_detail_layout.dart';
import 'notification_item.dart';
import 'notification_list_skeleton.dart';

/// 通知快捷面板控制器
/// 侧栏模式：在 widget 树中渲染（低于路由层，新页面自然覆盖）
/// 手机通过底部弹层路由展示，直接展开。
class NotificationQuickPanel {
  NotificationQuickPanel._();

  /// 侧栏模式面板可见性
  static final ValueNotifier<bool> _visible = ValueNotifier(false);
  static ValueNotifier<bool> get visible => _visible;
  static bool get isVisible => _visible.value;
  static Future<void>? _mobileFuture;
  static bool _mobileDismissPending = false;

  /// 手机 sheet 自身的路由,由 [_MobileNotificationPanelState] 在挂载后
  /// 回填。dismiss 必须锚定这条路由而非「navigator 栈顶」:通知条目的
  /// 点击顺序是「先 push 详情页再关面板」,此刻栈顶是详情页,盲目 pop
  /// 会把刚打开的详情页弹掉。
  static ModalRoute<dynamic>? _mobileRoute;

  /// 弹出或关闭快捷面板(重复触发 = 收起,两种模式同语义)
  static Future<void> show(BuildContext context) {
    // 打开后窗口可能跨过分栏断点，重复触发始终先关闭当前宿主。
    final existing = _mobileFuture;
    if (existing != null || isVisible) {
      dismiss();
      return existing ?? Future.value();
    }
    if (!Responsive.showNavigationRail(context)) {
      _mobileDismissPending = false;
      final future = showAppBottomSheet<void>(
        context: context,
        useRootNavigator: true,
        isScrollControlled: true,
        enableDrag: false,
        useSafeArea: true,
        backgroundColor: FluxSwatches.transparent,
        shortcutSurface: const ShortcutSurfaceConfig(
          id: ShortcutSurfaceIds.notifications,
          triggerAction: ShortcutAction.toggleNotifications,
          repeatBehavior: ShortcutSurfaceRepeatBehavior.toggle,
        ),
        builder: (_) => const _MobileNotificationPanel(),
      ).then<void>((_) {});
      _mobileFuture = future;
      future.whenComplete(() {
        if (identical(_mobileFuture, future)) {
          _mobileFuture = null;
          _mobileRoute = null;
          _mobileDismissPending = false;
        }
      }).ignore();
      return future;
    }

    _visible.value = true;
    return Future.value();
  }

  /// 关闭当前通知面板
  static void dismiss() {
    final route = _mobileRoute;
    if (route == null && _mobileFuture != null) {
      // show() 已 push 路由、但 sheet 子树还没挂载。记住这次关闭，
      // 避免首帧前快速二次触发被吞掉。
      _mobileDismissPending = true;
      return;
    }
    if (route != null) {
      final navigator = route.navigator;
      if (navigator != null && route.isActive) {
        if (route.isCurrent) {
          navigator.pop();
        } else {
          // 上面已经盖了别的路由(点通知先 push 详情页):无动画抽掉
          // sheet,详情页保持在原位。
          navigator.removeRoute(route);
        }
      }
      return;
    }
    _visible.value = false;
  }
}

/// 侧栏模式通知面板（嵌入 widget 树，低于路由层）
/// 放在 AdaptiveScaffold 的 body Stack 中
class SidebarNotificationPanel extends ConsumerStatefulWidget {
  const SidebarNotificationPanel({super.key});

  @override
  ConsumerState<SidebarNotificationPanel> createState() =>
      _SidebarNotificationPanelState();
}

class _SidebarNotificationPanelState
    extends ConsumerState<SidebarNotificationPanel>
    with SingleTickerProviderStateMixin {
  late AnimationController _animController;
  late Animation<double> _animation;
  late final ShortcutSurfaceBinding _shortcutSurfaceBinding;
  late final PredictiveBackOverlayHandler _predictiveBackHandler;
  bool _wasVisible = false;
  DynamicContentSuspensionLease? _dynamicContentLease;

  @override
  void initState() {
    super.initState();
    _animController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 250),
    );
    _animation = CurvedAnimation(
      parent: _animController,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    _predictiveBackHandler = PredictiveBackOverlayHandler(
      // 低于分类抽屉（order: 20），同开时由仲裁器自动让抽屉认领。
      order: 10,
      isEnabled: () =>
          (ModalRoute.of(context)?.isCurrent ?? false) &&
          NotificationQuickPanel.isVisible,
      onStart: _onPredictiveBackStart,
      onUpdate: _onPredictiveBackUpdate,
      onCancel: _onPredictiveBackCancel,
      onCommit: NotificationQuickPanel.dismiss,
    )..attach();
    _shortcutSurfaceBinding = ShortcutSurfaceBinding(
      ref: ref,
      id: ShortcutSurfaceIds.notifications,
      triggerAction: ShortcutAction.toggleNotifications,
      repeatBehavior: ShortcutSurfaceRepeatBehavior.toggle,
    );
    _wasVisible = NotificationQuickPanel._visible.value;
    if (_wasVisible) {
      _acquireDynamicContentSuspension();
      _animController.value = 1;
      _shortcutSurfaceBinding.registerDeferred(
        context,
        onClose: NotificationQuickPanel.dismiss,
      );
    }
    NotificationQuickPanel._visible.addListener(_onVisibilityChanged);
    _animController.addStatusListener(_onAnimationStatusChanged);
  }

  @override
  void dispose() {
    _predictiveBackHandler.dispose();
    NotificationQuickPanel._visible.removeListener(_onVisibilityChanged);
    _animController.removeStatusListener(_onAnimationStatusChanged);
    _shortcutSurfaceBinding.disposeDeferred();
    _releaseDynamicContentSuspension();
    _animController.dispose();
    super.dispose();
  }

  void _onPredictiveBackStart() {
    _animController.stop();
  }

  void _onPredictiveBackUpdate(double progress) {
    _animController.value = 1.0 - progress;
  }

  void _onPredictiveBackCancel() {
    if (NotificationQuickPanel.isVisible) {
      _animController.animateTo(
        1.0,
        duration: const Duration(milliseconds: 180),
        curve: Curves.easeOutCubic,
      );
    }
  }

  void _onAnimationStatusChanged(AnimationStatus status) {
    if (status != AnimationStatus.dismissed) return;

    // 退场结束后再恢复底层的动画和网页。
    _releaseDynamicContentSuspension();
  }

  void _acquireDynamicContentSuspension() {
    _dynamicContentLease ??= DynamicContentSuspensionService.instance.acquire(
      reason: 'notification_quick_panel',
    );
  }

  void _releaseDynamicContentSuspension() {
    _dynamicContentLease?.release();
    _dynamicContentLease = null;
  }

  void _onVisibilityChanged() {
    final isVisible = NotificationQuickPanel._visible.value;
    if (isVisible && !_wasVisible) {
      // 提前暂停底层动态内容，减少入场时的绘制开销。
      _acquireDynamicContentSuspension();
      _animController.forward();
      _shortcutSurfaceBinding.register(
        context,
        onClose: NotificationQuickPanel.dismiss,
      );
    } else if (!isVisible && _wasVisible) {
      _animController.reverse();
      _shortcutSurfaceBinding.clear();
    }
    _wasVisible = isVisible;
  }

  final _contentKey = GlobalKey();

  @override
  Widget build(BuildContext context) {
    final showRail = Responsive.showNavigationRail(context);
    final theme = FluxTheme.of(context);
    final screen = MediaQuery.sizeOf(context);

    // 窗口缩窄时复用手机面板，保留原来的分类与各列表滚动位置。
    final panel = showRail
        ? FluxSurface(
            color: theme.colorScheme.surface,
            clipBehavior: Clip.antiAlias,
            elevation: 8,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.only(
                topRight: context.shapes.radius(20),
              ),
            ),
            child: Column(
              children: [
                _NotificationHeader(
                  builder: (title, actions) => Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: FluxBarActionGroup.inset,
                    ),
                    child: FluxSheetHeader(
                      title: title,
                      actions: actions,
                      showCloseButton: true,
                      showDragHandle: false,
                      onClose: NotificationQuickPanel.dismiss,
                    ),
                  ),
                ),
                Expanded(
                  child: _NotificationBody(key: _contentKey, sidebar: true),
                ),
              ],
            ),
          )
        : SafeArea(
            bottom: false,
            child: Align(
              alignment: Alignment.bottomCenter,
              child: _NotificationBody(
                key: _contentKey,
                onClose: NotificationQuickPanel.dismiss,
              ),
            ),
          );

    return AnimatedBuilder(
      animation: _animation,
      child: panel,
      builder: (context, child) {
        if (_animation.value == 0 && !_animController.isAnimating) {
          return const SizedBox.shrink();
        }
        final scrim = theme.modalScrim;
        final progress = _animation.value;
        return InteractionGate(
          enabled: NotificationQuickPanel.visible,
          child: Stack(
            children: [
              Positioned.fill(
                child: GestureDetector(
                  onTap: NotificationQuickPanel.dismiss,
                  child: ColoredBox(
                    color: scrim.withValues(alpha: scrim.a * progress),
                  ),
                ),
              ),
              if (showRail)
                Positioned(
                  left: 0,
                  bottom: 0,
                  width: screen.width.clamp(0.0, 420.0),
                  height: (screen.height * .9).clamp(0.0, 900.0),
                  child: ClipRect(
                    child: FractionalTranslation(
                      translation: Offset(progress - 1, 0),
                      child: child,
                    ),
                  ),
                )
              else
                Positioned.fill(
                  child: FractionalTranslation(
                    translation: Offset(0, 1 - progress),
                    child: child,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}

/// 记录手机面板的实际路由，确保切换页面或重复触发时能准确关闭。
class _MobileNotificationPanel extends StatefulWidget {
  const _MobileNotificationPanel();

  @override
  State<_MobileNotificationPanel> createState() =>
      _MobileNotificationPanelState();
}

class _MobileNotificationPanelState extends State<_MobileNotificationPanel> {
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 回填 sheet 自身路由,供 dismiss 精确锚定(而非盲 pop 栈顶)
    final route = ModalRoute.of(context);
    NotificationQuickPanel._mobileRoute = route;
    if (route != null && NotificationQuickPanel._mobileDismissPending) {
      NotificationQuickPanel._mobileDismissPending = false;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (identical(NotificationQuickPanel._mobileRoute, route)) {
          NotificationQuickPanel.dismiss();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) => const _NotificationBody();
}

/// 窄窗和侧栏共享同一套未读统计和操作，布局由各自的宿主提供。
class _NotificationHeader extends ConsumerWidget {
  const _NotificationHeader({required this.builder});

  final Widget Function(Widget title, List<Widget> actions) builder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = FluxTheme.of(context);
    final tab = ref.watch(notificationPanelTabProvider);
    final countState = ref.watch(notificationCountStateProvider);
    final siteTypes =
        ref.watch(siteNotificationTypesProvider).value ?? const {};
    final listAsync = ref.watch(
      tab == NotificationPanelTab.all
          ? recentNotificationsProvider
          : categorizedNotificationsProvider(tab),
    );
    final listUnread = listAsync.value?.where((n) => !n.read).length ?? 0;
    final badgeUnread = tab == NotificationPanelTab.all
        ? countState.totalUnread
        : (tab.unreadCount(siteTypes, countState.grouped) ?? 0);
    final unreadCount = badgeUnread > 0 ? badgeUnread : listUnread;
    final canMarkRead = unreadCount > 0;
    final selectedColor = context.emphasis.selected;

    final title = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(
            context.l10n.common_notification,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (unreadCount > 0) ...[
          const SizedBox(width: 8),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
            decoration: ShapeDecoration(
              color: selectedColor.withValues(alpha: 0.12),
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(9999),
              ),
            ),
            child: Text(
              unreadCount > 99 ? '99+' : '$unreadCount',
              style: theme.textTheme.labelSmall?.copyWith(
                color: selectedColor,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ],
    );
    final actions = [
      FluxIconButton(
        onPressed: canMarkRead
            ? () async {
                // 分类下只标记本分类，与网页通知面板一致
                final currentTab = ref.read(notificationPanelTabProvider);
                if (currentTab == NotificationPanelTab.all) {
                  await ref
                      .read(notificationCountStateProvider.notifier)
                      .markAllNotificationsRead();
                } else {
                  await ref
                      .read(
                        categorizedNotificationsProvider(currentTab).notifier,
                      )
                      .markAllAsRead();
                }
              }
            : null,
        icon: AppIcon(AppIcons.checkAll, size: 20),
        label: context.l10n.notification_markAllRead,
      ),
      FluxIconButton(
        onPressed: () {
          final navigator = Navigator.of(context, rootNavigator: true);
          NotificationQuickPanel.dismiss();
          navigator.push(
            InteractionPageRoute(builder: (_) => const NotificationsPage()),
          );
        },
        icon: AppIcon(AppIcons.expand, size: 20),
        label: context.l10n.notification_viewAll,
      ),
    ];
    return builder(title, actions);
  }
}

/// 共用通知列表：顶部文字分类带未读数，左右滑动或点按切换
class _NotificationBody extends ConsumerStatefulWidget {
  const _NotificationBody({super.key, this.sidebar = false, this.onClose});
  final bool sidebar;
  final VoidCallback? onClose;

  @override
  ConsumerState<_NotificationBody> createState() => _NotificationBodyState();
}

class _NotificationBodyState extends ConsumerState<_NotificationBody>
    with SingleTickerProviderStateMixin {
  // 侧栏与面板之间切换时，保留分页视口和各分类的滚动位置。
  final _pagesKey = GlobalKey();
  late final FluxTabController _tabController = FluxTabController(
    length: NotificationPanelTab.values.length,
    vsync: this,
  );

  @override
  void initState() {
    super.initState();
    _tabController.addListener(() {
      ref
          .read(notificationPanelTabProvider.notifier)
          .select(NotificationPanelTab.values[_tabController.index]);
    });
    final hadCachedRecent = ref.read(recentNotificationsProvider.exists);
    Future.microtask(() {
      if (!mounted) return;
      ref
          .read(notificationPanelTabProvider.notifier)
          .select(NotificationPanelTab.all);
      // 首次打开面板时，首帧 ref.watch(recentNotificationsProvider) 已触发首次加载，
      // 仅在已有缓存且当前不在加载中时刷新，避免 10ms 内连发两次 GET /notifications。
      if (hadCachedRecent && !ref.read(recentNotificationsProvider).isLoading) {
        ref.invalidate(recentNotificationsProvider);
      }
    });
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  String _label(NotificationPanelTab tab) => switch (tab) {
    NotificationPanelTab.all => context.l10n.common_all,
    NotificationPanelTab.replies => context.l10n.notification_tabReplies,
    NotificationPanelTab.likes => context.l10n.notification_tabLikes,
    NotificationPanelTab.messages =>
      context.l10n.notification_typePrivateMessage,
    NotificationPanelTab.bookmarks => context.l10n.notification_tabBookmarks,
    NotificationPanelTab.other => context.l10n.notification_tabOther,
  };

  @override
  Widget build(BuildContext context) {
    final siteTypes =
        ref.watch(siteNotificationTypesProvider).value ?? const {};
    final grouped = ref.watch(
      notificationCountStateProvider.select((state) => state.grouped),
    );

    final tabs = FluxMenuTabBar<Never>(
      controller: _tabController,
      items: [
        for (final tab in NotificationPanelTab.values)
          FluxMenuTabItem(
            label: _label(tab),
            badgeCount: tab.unreadCount(siteTypes, grouped),
          ),
      ],
    );
    final active = widget.sidebar
        ? null
        : ref.watch(notificationPanelTabProvider);
    Widget pages(ScrollController? scroll, double topInset) =>
        DirectionalTabBarView(
          key: _pagesKey,
          controller: _tabController,
          children: [
            for (final tab in NotificationPanelTab.values)
              _PanelNotificationList(
                tab: tab,
                topInset: topInset,
                // 只让当前分类接管面板。保活的其它视口独立保存滚动位置。
                scroll: active == tab ? scroll : null,
              ),
          ],
        );
    if (widget.sidebar) {
      return Column(
        children: [
          tabs,
          Expanded(child: pages(null, 0)),
        ],
      );
    }
    // 通知只有展开档。活动列表回到顶部后继续下拉，整张面板跟手退出。
    return _NotificationHeader(
      builder: (title, actions) => FluxResizableSheet.scrollable(
        title: title,
        actions: actions,
        initialSize: 1,
        onClose: widget.onClose,
        headerBottom: tabs,
        scrollBody: (_, scroll, topInset) => pages(scroll, topInset),
      ),
    );
  }
}

/// 单个分类的通知列表，滑走后保留滚动位置
class _PanelNotificationList extends ConsumerStatefulWidget {
  const _PanelNotificationList({
    required this.tab,
    required this.topInset,
    this.scroll,
  });
  final ScrollController? scroll;
  final double topInset;

  final NotificationPanelTab tab;

  @override
  ConsumerState<_PanelNotificationList> createState() =>
      _PanelNotificationListState();
}

class _PanelNotificationListState extends ConsumerState<_PanelNotificationList>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final provider = widget.tab == NotificationPanelTab.all
        ? recentNotificationsProvider
        : categorizedNotificationsProvider(widget.tab);
    final systemAvatarTemplate = ref
        .watch(systemUserAvatarTemplateProvider)
        .value;
    final scroll = widget.scroll;
    final topInset = widget.topInset;
    Widget placeholder(Widget child) => scroll == null
        ? Padding(
            padding: EdgeInsets.only(top: topInset),
            child: child,
          )
        : FluxSheetPlaceholder(
            controller: scroll,
            topInset: topInset,
            child: child,
          );
    return ref
        .watch(provider)
        .when(
          data: (notifications) {
            final blockedUsernames = ref.watch(
              preferencesProvider.select((p) => p.normalizedBlockedUsernames),
            );
            final visibleNotifications = notifications
                .where(
                  (notification) => !BlockedUserFilter.isBlockedNotification(
                    notification,
                    blockedUsernames,
                  ),
                )
                .toList(growable: false);
            if (visibleNotifications.isEmpty) {
              return placeholder(
                FluxEmptyState(
                  icon: AppEmptyIcon(AppIcons.notification),
                  title: context.l10n.notification_empty,
                ),
              );
            }
            return ListView.builder(
              controller: scroll,
              primary: false,
              padding: EdgeInsets.only(
                top: topInset + 4,
                bottom: topInset == 0
                    ? MediaQuery.viewPaddingOf(context).bottom + 8
                    : 8,
              ),
              itemCount: visibleNotifications.length,
              itemBuilder: (context, index) {
                final notification = visibleNotifications[index];
                return NotificationItem(
                  notification: notification,
                  systemAvatarTemplate: systemAvatarTemplate,
                  showTopDivider: index > 0,
                  onTap: () {
                    // 先派发跳转再处理面板:跳转在本帧同步读取
                    // context/provider。siblings = 当前可见列表,大屏弹窗
                    // 内可上一条/下一条快速切换。
                    handleNotificationTap(
                      context,
                      ref,
                      notification,
                      siblings: visibleNotifications,
                    );
                    // 大屏(弹窗落点,自带通知列表侧栏)关面板;窄屏推的
                    // 是全屏详情路由,sheet 留在栈里垫底——返回即回到
                    // 面板继续看下一条,不用重新拉开。
                    if (MasterDetailLayout.canShowBothPanesFor(context)) {
                      NotificationQuickPanel.dismiss();
                    }
                  },
                );
              },
            );
          },
          loading: () =>
              NotificationListSkeleton(controller: scroll, topInset: topInset),
          error: (error, stack) => placeholder(
            ErrorView(
              error: error,
              stackTrace: stack,
              onRetry: () => ref.invalidate(provider),
            ),
          ),
        );
  }
}
