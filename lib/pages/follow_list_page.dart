import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/user.dart';
import '../providers/discourse_providers.dart';
import '../providers/following_feed_migration_provider.dart';
import '../providers/selected_topic_provider.dart';
import '../widgets/common/empty_list_view.dart';
import '../widgets/common/error_view.dart';
import '../widgets/common/skeleton.dart';
import '../widgets/common/smart_avatar.dart';
import '../widgets/layout/master_detail_layout.dart';
import '../widgets/layout/master_detail_pane_host.dart';
import '../widgets/user/following_feed_migration_sheet.dart';
import 'user_profile_page.dart';
import '../l10n/s.dart';

/// 关注/粉丝列表页面
class FollowListPage extends ConsumerStatefulWidget {
  final String username;
  final bool isFollowing; // true=关注列表, false=粉丝列表

  const FollowListPage({
    super.key,
    required this.username,
    required this.isFollowing,
  });

  @override
  ConsumerState<FollowListPage> createState() => _FollowListPageState();
}

class _FollowListPageState extends ConsumerState<FollowListPage> {
  List<FollowUser>? _users;
  bool _isLoading = true;
  Object? _error;
  StackTrace? _errorStack;

  @override
  void initState() {
    super.initState();
    _loadUsers();
  }

  Future<void> _loadUsers() async {
    setState(() {
      _isLoading = _users == null;
      _error = null;
      _errorStack = null;
    });

    try {
      final service = ref.read(discourseServiceProvider);
      final users = widget.isFollowing
          ? await service.getFollowing(widget.username)
          : await service.getFollowers(widget.username);

      if (mounted) {
        setState(() {
          _users = users;
          _isLoading = false;
        });
      }
    } catch (e, s) {
      if (mounted) {
        setState(() {
          _error = e;
          _errorStack = s;
          _isLoading = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final ownFollowing =
        widget.isFollowing &&
        ref.watch(currentUserProvider).value?.username.toLowerCase() ==
            widget.username.toLowerCase();
    final legacyUsers = ownFollowing
        ? ref.watch(followingFeedMigrationProvider).users
        : const <String>[];
    final hasUsers = _users?.isNotEmpty ?? false;
    final selectedUser = ref.watch(
      selectedFollowPaneProvider.select((state) => state.stack.firstOrNull?.username),
    );

    final list = FluxScaffold(
      appBar: FluxPageBar(
        // 旧名单入口固定在顶栏与列表之间，此时列表不会经过顶栏下方。
        backgroundMode: legacyUsers.isEmpty ? null : FluxBarBackground.solid,
        title: Text(
          widget.isFollowing
              ? context.l10n.followList_following
              : context.l10n.followList_followers,
        ),
      ),
      scrollBody: (topInset) => Column(
        children: [
          if (!_isLoading && (_error != null || !hasUsers))
            SizedBox(height: topInset),
          if (legacyUsers.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () =>
                      showFollowingFeedLegacyUsers(context, legacyUsers),
                  icon: AppIcon(AppIcons.history),
                  child: Text(context.l10n.followingFeed_legacyUsers),
                ),
              ),
            ),
          Expanded(
            child: _error != null
                ? ErrorView(
                    error: _error!,
                    stackTrace: _errorStack,
                    onRetry: _loadUsers,
                  )
                : !_isLoading && !hasUsers
                ? FluxRefreshIndicator(
                    onRefresh: _loadUsers,
                    child: EmptyListView(
                      state: FluxEmptyState(
                        icon: AppEmptyIcon(AppIcons.people),
                        title: context.l10n.common_noData,
                      ),
                    ),
                  )
                : FluxLoadingSwitcher(
                    loading: _isLoading,
                    identity: (widget.username, widget.isFollowing),
                    loadingBuilder: (_) =>
                        Skeleton(child: _buildUsers(topInset, selectedUser)),
                    child: FluxRefreshIndicator(
                      edgeOffset: topInset,
                      onRefresh: _loadUsers,
                      child: _buildUsers(topInset, selectedUser),
                    ),
                  ),
          ),
        ],
      ),
    );

    return MasterDetailPaneHost(
      stackProvider: selectedFollowPaneProvider,
      master: list,
      showSelectionHint: !_isLoading && _error == null && hasUsers,
      emptyDetail: MasterDetailEmptyState(
        icon: AppIcons.people,
        message: context.l10n.userCard_viewProfile,
      ),
    );
  }

  Widget _buildUsers(double topInset, String? selectedUser) {
    const avatarSize = 36.0;
    final users = _users;
    final count = users?.length ?? 10;
    return ListView.builder(
      physics: users == null
          ? const NeverScrollableScrollPhysics()
          : const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
      itemCount: count,
      itemBuilder: (context, index) {
        final user = users?[index];
        final selected = user != null && selectedUser == user.username;
        return FluxListItem(
          index: index,
          count: count,
          gap: FluxListGroup.defaultGap,
          dividerInsets: FluxListGroup.dividerAfterLeading(avatarSize),
          selected: selected,
          child: FluxListRow(
            dense: true,
            selected: selected,
            contentPadding: const EdgeInsets.symmetric(
              horizontal: FluxSpacing.medium,
            ),
            leading: user == null
                ? const SkeletonCircle(size: avatarSize)
                : SmartAvatar(
                    imageUrl: user.avatarTemplate != null
                        ? user.getAvatarUrl(size: 96)
                        : null,
                    radius: avatarSize / 2,
                    fallbackText: user.username,
                  ),
            title: user == null
                ? const SkeletonBox(width: 120, height: 14)
                : Text(
                    user.name?.isNotEmpty == true ? user.name! : user.username,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
            subtitle: user == null
                ? const SkeletonBox(width: 84, height: 12)
                : Text(
                    '@${user.username}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
            onTap: user == null ? null : () => _openUser(context, user),
          ),
        );
      },
    );
  }

  void _openUser(BuildContext context, FollowUser user) {
    if (MasterDetailLayout.canShowBothPanesFor(context)) {
      ref.read(selectedFollowPaneProvider.notifier).selectProfile(user.username);
      return;
    }
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) => UserProfilePage(username: user.username),
      ),
    );
  }
}
