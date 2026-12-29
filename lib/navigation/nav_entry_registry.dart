import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/s.dart';
import '../models/user.dart';
import '../modules/mini_apps/mini_app_gallery_page.dart';
import '../pages/bookmarks_page.dart';
import '../pages/metaverse_page.dart';
import '../pages/browsing_history_page.dart';
import '../pages/chat/chat_list_page.dart';
import '../pages/drafts_page.dart';
import '../pages/private_messages_page.dart';
import '../pages/profile_page.dart';
import '../pages/following_feed_page.dart';
import '../pages/topics_screen.dart';
import '../providers/discourse_providers.dart';
import '../providers/chat/chat_channels_provider.dart';
import '../widgets/common/smart_avatar.dart';
import '../widgets/notification/notification_quick_panel.dart';
import 'nav_action_bus.dart';
import 'nav_entry.dart';

/// 注册所有可选底栏入口
///
/// 用户在底栏布局编辑器里从这些里挑选显示哪些、顺序如何。
/// 增加新入口时在 [buildAll] 里追加一条即可。
class NavEntryRegistry {
  NavEntryRegistry._();

  /// 构建完整候选列表
  static List<NavEntry> buildAll() {
    return [
      NavEntry(
        id: NavEntryIds.home,
        kind: NavEntryKind.page,
        icon: AppIcons.home,
        label: (ctx) => ctx.l10n.nav_home,
        pageBuilder: (ctx, isActive) => TopicsScreen(isActive: isActive),
        locked: true,
        defaultInBottomNav: true,
      ),
      NavEntry(
        id: NavEntryIds.miniApps,
        kind: NavEntryKind.page,
        icon: AppIcons.miniApps,
        label: (ctx) => ctx.l10n.miniApp_title,
        pageBuilder: (ctx, isActive) =>
            MiniAppGalleryPage(active: isActive, workspace: true),
      ),
      NavEntry(
        id: NavEntryIds.metaverse,
        kind: NavEntryKind.page,
        icon: AppIcons.metaverse,
        label: (ctx) => ctx.l10n.metaverse_title,
        lazy: true,
        pageBuilder: (ctx, active) => const MetaversePage(workspace: true),
      ),
      NavEntry(
        id: NavEntryIds.profile,
        kind: NavEntryKind.page,
        icon: AppIcons.profile,
        label: (ctx) => ctx.l10n.nav_mine,
        pageBuilder: (ctx, isActive) => ProfilePage(isActive: isActive),
        locked: true,
        defaultInBottomNav: true,
        // 已登录时用用户头像替代默认图标
        iconBuilder: _profileIcon,
      ),
      NavEntry(
        id: NavEntryIds.bookmarks,
        kind: NavEntryKind.page,
        icon: AppIcons.bookmark,
        label: (ctx) => ctx.l10n.nav_bookmarks,
        pageBuilder: (ctx, isActive) => BookmarksPage(isActive: isActive),
        requiresLogin: true,
      ),
      NavEntry(
        id: NavEntryIds.history,
        kind: NavEntryKind.page,
        icon: AppIcons.history,
        label: (ctx) => ctx.l10n.nav_history,
        pageBuilder: (ctx, isActive) => BrowsingHistoryPage(isActive: isActive),
        requiresLogin: true,
      ),
      NavEntry(
        id: NavEntryIds.drafts,
        kind: NavEntryKind.page,
        icon: AppIcons.draft,
        label: (ctx) => ctx.l10n.nav_drafts,
        pageBuilder: (ctx, isActive) => DraftsPage(isActive: isActive),
        requiresLogin: true,
      ),
      NavEntry(
        id: NavEntryIds.messages,
        kind: NavEntryKind.page,
        icon: AppIcons.mail,
        label: (ctx) => ctx.l10n.nav_messages,
        pageBuilder: (ctx, isActive) => PrivateMessagesPage(isActive: isActive),
        requiresLogin: true,
      ),
      NavEntry(
        id: NavEntryIds.chat,
        kind: NavEntryKind.page,
        icon: AppIcons.chat,
        label: (ctx) => ctx.l10n.chat_title,
        pageBuilder: (ctx, isActive) => ChatListPage(isActive: isActive),
        requiresLogin: true,
        // 未读徽章:watch 即激活 chatChannelsProvider(全局非 autoDispose),
        // 使 new-channel/user-tracking-state 订阅随底栏常驻
        iconBuilder: _chatIcon,
      ),
      NavEntry(
        id: NavEntryIds.followingFeed,
        kind: NavEntryKind.page,
        icon: AppIcons.followingFeed,
        label: (ctx) => ctx.l10n.followingFeed_title,
        pageBuilder: (ctx, isActive) => FollowingFeedPage(isActive: isActive),
        requiresLogin: true,
      ),
      NavEntry(
        id: NavEntryIds.notifications,
        kind: NavEntryKind.panel,
        icon: AppIcons.notification,
        label: (ctx) => ctx.l10n.nav_notifications,
        onPanelTap: (ctx, ref) => NotificationQuickPanel.show(ctx),
        requiresLogin: true,
      ),
    ];
  }

  /// 按 id 查找 entry
  static NavEntry? byId(String id) {
    for (final e in buildAll()) {
      if (e.id == id) return e;
    }
    return null;
  }

  /// 根据用户登录状态过滤可用 entry
  static bool isAvailable(NavEntry entry, User? user) {
    if (!entry.available) return false;
    if (!entry.requiresLogin) return true;
    return user != null;
  }

  /// 默认底栏 id 列表
  static List<String> defaultBottomNavIds() {
    return buildAll()
        .where((e) => e.defaultInBottomNav)
        .map((e) => e.id)
        .toList();
  }

  /// 必须包含的 locked id 列表
  static List<String> lockedIds() {
    return buildAll().where((e) => e.locked).map((e) => e.id).toList();
  }

  /// 桌面固定首页和广场，其余沿用用户导航配置，不回写移动端底栏偏好。
  static List<NavEntry> desktopEntries(List<NavEntry> entries) => [
    byId(NavEntryIds.home)!,
    byId(NavEntryIds.miniApps)!,
    ...entries.where(
      (entry) =>
          entry.id != NavEntryIds.home && entry.id != NavEntryIds.miniApps,
    ),
  ];
}

Widget _chatIcon(WidgetRef ref, bool _, Widget icon) {
  final unread = ref.watch(chatTotalUnreadProvider);
  if (unread <= 0) return icon;
  return FluxBadge.count(count: unread, maxCount: 99, child: icon);
}

Widget _profileIcon(WidgetRef ref, bool selected, Widget icon) {
  final user = ref.watch(currentUserProvider).value;
  final avatarUrl = user?.getAvatarUrl();
  if (avatarUrl == null || avatarUrl.isEmpty) return icon;
  final avatar = SmartAvatar(
    imageUrl: avatarUrl,
    radius: 12,
    fallbackText: user?.username,
  );
  // 头像没有填充态。底栏只在选中时沿头像外圈描边，保持原始尺寸。
  final context = ref.context;
  if (!selected ||
      context.findAncestorWidgetOfExactType<FluxNavigationBar>() == null) {
    return avatar;
  }
  return DecoratedBox(
    decoration: ShapeDecoration(
      shape: CircleBorder(
        side: BorderSide(
          color: context.emphasis.selected,
          width: 1.5,
          strokeAlign: BorderSide.strokeAlignOutside,
        ),
      ),
    ),
    child: avatar,
  );
}
