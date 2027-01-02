import 'package:common_ui/common_ui.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../widgets/search/inline_search_bar.dart';
import '../../models/chat/chat_channel.dart';
import '../../providers/discourse_providers.dart';
import '../../utils/chat_action_feedback.dart';
import '../../utils/dialog_utils.dart';
import '../../widgets/common/error_view.dart';
import '../../widgets/common/paged_list_footer.dart';
import '../../widgets/common/smart_avatar.dart';
import '../user_profile_page.dart';

/// 成员列表页:搜索 + offset 分页 + 群聊管理(踢人)
///
/// 从详情页"成员"摘要行进入;详情页不再内嵌大列表
/// (4 万人频道内嵌是灾难,分页/搜索也没地方放)。
class ChatChannelMembersPage extends ConsumerStatefulWidget {
  final int channelId;

  /// 群聊且有权限时可踢人;公共频道只读
  final bool canRemoveMembers;
  final ValueChanged<int>? onMemberRemoved;

  const ChatChannelMembersPage({
    super.key,
    required this.channelId,
    this.canRemoveMembers = false,
    this.onMemberRemoved,
  });

  @override
  ConsumerState<ChatChannelMembersPage> createState() =>
      _ChatChannelMembersPageState();
}

class _ChatChannelMembersPageState
    extends ConsumerState<ChatChannelMembersPage> {
  static const _avatarRadius = 18.0;
  static final _dividerInsets = FluxListGroup.dividerAfterLeading(
    _avatarRadius * 2,
  );

  static const _pageSize = 50;

  final TextEditingController _searchController = TextEditingController();
  Timer? _debounce;
  final List<ChatChannelMember> _members = [];
  bool _loading = true;
  bool _loadingMore = false;
  bool _hasMore = true;
  int _version = 0;
  int _offset = 0;
  Object? _error;
  bool _loadMoreFailed = false;
  String _filter = '';
  final _removing = <int>{};

  @override
  void initState() {
    super.initState();
    _load(reset: true);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load({required bool reset}) async {
    if (reset) {
      _debounce?.cancel();
      _version++;
      setState(() {
        _loading = true;
        _loadingMore = _loadMoreFailed = false;
        _error = null;
        _offset = 0;
        _members.clear();
        _hasMore = true;
      });
    }
    final version = _version;
    try {
      final page = await ref
          .read(discourseServiceProvider)
          .getChatChannelMembers(
            widget.channelId,
            offset: _offset,
            limit: _pageSize,
            username: _filter.isEmpty ? null : _filter,
          );
      if (!mounted || version != _version) return;
      setState(() {
        final existing = _members.map((m) => m.user.id).toSet();
        _members.addAll(page.where((m) => existing.add(m.user.id)));
        _offset += page.length;
        _hasMore = page.length >= _pageSize;
        _loading = false;
        _loadingMore = false;
      });
    } catch (e) {
      if (mounted && version == _version) {
        setState(() {
          if (reset) _error = e;
          _loadMoreFailed = !reset;
          _loading = false;
          _loadingMore = false;
        });
      }
    }
  }

  void _onSearchChanged(String term) {
    _version++;
    _debounce?.cancel();
    _filter = term.trim();
    _debounce = Timer(const Duration(milliseconds: 300), () {
      _load(reset: true);
    });
  }

  void _loadMore() {
    if (_loadingMore ||
        !_hasMore ||
        _loading ||
        (_debounce?.isActive ?? false)) {
      return;
    }
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    _load(reset: false);
  }

  Future<void> _removeMember(ChatChannelMember member) async {
    final userId = member.user.id;
    if (_removing.contains(userId)) return;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (dialogContext) => FluxAlertDialog(
        title: Text(
          dialogContext.l10n.chat_removeMemberConfirm(member.user.username),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(dialogContext.l10n.common_cancel),
          ),
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(
              dialogContext.l10n.chat_removeMember,
              style: TextStyle(
                color: FluxTheme.of(dialogContext).colorScheme.error,
              ),
            ),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    if (!_removing.add(userId)) return;
    final onRemoved = widget.onMemberRemoved;
    try {
      await ref
          .read(discourseServiceProvider)
          .removeChatChannelMember(widget.channelId, userId);
    } catch (e) {
      if (mounted) showChatActionError(e, context.l10n.chat_removeMemberFailed);
      return;
    } finally {
      _removing.remove(userId);
    }
    // 请求期间可能已返回详情页，仍需通知发起这次管理操作的会话。
    onRemoved?.call(userId);
    if (!mounted) return;
    if (_loading) {
      // 正在搜索时旧响应仍可能包含刚移除的人。
      unawaited(_load(reset: true));
      return;
    }
    final reloadPage = _loadingMore;
    setState(() {
      if (reloadPage) {
        _version++;
        _loadingMore = false;
      }
      final count = _members.length;
      _members.removeWhere((m) => m.user.id == userId);
      _offset -= count - _members.length;
    });
    // 删除后服务端后续页前移；旧偏移的在途结果会遗漏第一条。
    if (reloadPage) _loadMore();
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final currentUserId = ref.watch(currentUserProvider).value?.id;
    // 我置顶,其余按服务端顺序
    final selfIndex = currentUserId == null
        ? -1
        : _members.indexWhere((m) => m.user.id == currentUserId);

    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(context.l10n.chat_members),
        bottom: InlineSearchBar.bottom(
          context,
          controller: _searchController,
          hintText: context.l10n.chat_searchUserHint,
          onChanged: _onSearchChanged,
        ),
      ),
      scrollBody: (topInset) {
        Widget state(Widget child) => Padding(
          padding: EdgeInsets.only(top: topInset),
          child: child,
        );
        if (_loading) return state(const Center(child: FluxSpinner()));
        if (_error != null) {
          return state(
            ErrorView(error: _error!, onRetry: () => _load(reset: true)),
          );
        }
        if (_members.isEmpty) {
          return state(
            FluxEmptyState(
              icon: AppEmptyIcon(
                _filter.isEmpty ? AppIcons.people : AppIcons.searchEmpty,
              ),
              title: context.l10n.chat_noMatchingMembers,
            ),
          );
        }
        final hasSelf = selfIndex >= 0;
        final otherCount = _members.length - (hasSelf ? 1 : 0);
        return NotificationListener<ScrollNotification>(
          onNotification: (n) {
            if (n.depth == 0 &&
                !_loadMoreFailed &&
                n.metrics.extentAfter < 300) {
              _loadMore();
            }
            return false;
          },
          child: ListView.builder(
            padding: EdgeInsets.fromLTRB(
              12,
              4 + topInset,
              12,
              16 + MediaQuery.paddingOf(context).bottom,
            ),
            itemCount: _members.length + 1,
            itemBuilder: (context, index) {
              if (index == _members.length) {
                return PagedListFooter(
                  hasMore: _hasMore,
                  isLoadingMore: _loadingMore,
                  isLoadMoreFailed: _loadMoreFailed,
                  onRetry: _loadMore,
                );
              }
              if (hasSelf && index == 0) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _sectionLabel(theme, context.l10n.chat_memberSelf),
                    FluxListGroup(
                      children: [
                        _memberTile(_members[selfIndex], isSelf: true),
                      ],
                    ),
                    if (otherCount > 0) ...[
                      const SizedBox(height: 12),
                      _sectionLabel(theme, context.l10n.chat_members),
                    ],
                  ],
                );
              }
              final row = hasSelf ? index - 1 : index;
              final member =
                  _members[hasSelf && row >= selfIndex ? row + 1 : row];
              return FluxListItem(
                key: ValueKey(member.user.id),
                index: row,
                count: otherCount,
                gap: FluxListGroup.defaultGap,
                dividerInsets: _dividerInsets,
                child: _memberTile(member, isSelf: false),
              );
            },
          ),
        );
      },
    );
  }

  Widget _sectionLabel(FluxThemeData theme, String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 8),
      child: Text(
        label,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Widget _memberTile(ChatChannelMember member, {required bool isSelf}) {
    final theme = FluxTheme.of(context);
    return FluxListRow(
      leading: SmartAvatar(
        imageUrl: member.user.getAvatarUrl(size: 96),
        radius: _avatarRadius,
        fallbackText: member.user.username,
      ),
      title: Text(member.user.username),
      subtitle: member.user.name?.isNotEmpty == true
          ? Text(member.user.name!)
          : null,
      trailing: !isSelf && widget.canRemoveMembers
          ? FluxIconButton(
              icon: AppIcon(
                AppIcons.removeUser,
                size: 20,
                color: theme.colorScheme.error,
              ),
              onPressed: () => _removeMember(member),
              label: context.l10n.chat_removeMember,
            )
          : null,
      onTap: isSelf
          ? null
          : () => Navigator.push(
              context,
              InteractionPageRoute(
                builder: (_) => UserProfilePage(username: member.user.username),
              ),
            ),
    );
  }
}
