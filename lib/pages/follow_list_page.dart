import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/user.dart';
import '../providers/discourse_providers.dart';
import '../providers/following_feed_migration_provider.dart';
import '../providers/selected_topic_provider.dart';
import '../widgets/common/error_view.dart';
import '../widgets/common/smart_avatar.dart';
import '../widgets/layout/master_detail_layout.dart';
import '../widgets/layout/master_detail_pane_host.dart';
import '../widgets/user/following_feed_migration_sheet.dart';
import 'user_profile_page.dart';
import '../l10n/s.dart';
import '../theme/app_colors.dart';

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
      _isLoading = true;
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
    final theme = FluxTheme.of(context);
    final ownFollowing =
        widget.isFollowing &&
        ref.watch(currentUserProvider).value?.username.toLowerCase() ==
            widget.username.toLowerCase();
    final legacyUsers = ownFollowing
        ? ref.watch(followingFeedMigrationProvider).users
        : const <String>[];
    final hasUsers = _users?.isNotEmpty ?? false;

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
          if (_isLoading || _error != null || !hasUsers)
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
            child: _isLoading
                ? const Center(child: FluxSpinner())
                : _error != null
                ? ErrorView(
                    error: _error!,
                    stackTrace: _errorStack,
                    onRetry: _loadUsers,
                  )
                : !hasUsers
                ? Center(
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        AppIcon(
                          AppIcons.people,
                          size: 48,
                          color: context.appColors.grey[400],
                        ),
                        const SizedBox(height: 8),
                        Text(
                          context.l10n.common_noData,
                          style: TextStyle(color: context.appColors.grey[600]),
                        ),
                      ],
                    ),
                  )
                : FluxRefreshIndicator(
                    edgeOffset: topInset,
                    onRefresh: _loadUsers,
                    child: ListView.builder(
                      padding: EdgeInsets.fromLTRB(16, 16 + topInset, 16, 16),
                      itemCount: _users!.length,
                      itemBuilder: (context, index) {
                        final user = _users![index];
                        return FluxCard(
                          margin: const EdgeInsets.only(bottom: 12),
                          clipBehavior: Clip.antiAlias,
                          child: FluxListRow(
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 8,
                            ),
                            leading: SmartAvatar(
                              imageUrl: user.avatarTemplate != null
                                  ? user.getAvatarUrl(size: 96)
                                  : null,
                              radius: 24,
                              fallbackText: user.username,
                            ),
                            title: Text(
                              user.name?.isNotEmpty == true
                                  ? user.name!
                                  : user.username,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            subtitle: Text(
                              '@${user.username}',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            onTap: () {
                              // 宽屏进右栏,窄屏全屏 push。
                              if (MasterDetailLayout.canShowBothPanesFor(
                                context,
                              )) {
                                ref
                                    .read(selectedFollowPaneProvider.notifier)
                                    .selectProfile(user.username);
                                return;
                              }
                              Navigator.push(
                                context,
                                InteractionPageRoute(
                                  builder: (_) =>
                                      UserProfilePage(username: user.username),
                                ),
                              );
                            },
                          ),
                        );
                      },
                    ),
                  ),
          ),
        ],
      ),
    );

    return MasterDetailPaneHost(
      stackProvider: selectedFollowPaneProvider,
      master: list,
    );
  }
}
