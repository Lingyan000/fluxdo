import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../models/chat/chat_channel.dart';
import '../../providers/chat/chat_channels_provider.dart';
import '../../providers/chat/chat_messages_provider.dart';
import '../../providers/discourse_providers.dart';
import '../../services/preloaded_data_service.dart';
import '../../services/toast_service.dart';
import '../../utils/chat_action_feedback.dart';
import '../../widgets/common/adaptive_text_edit.dart';
import '../../widgets/common/app_bottom_sheet.dart';
import '../../widgets/common/smart_avatar.dart';
import '../user_profile_page.dart';
import 'chat_list_page.dart' show ChatChannelAvatar;
import 'channel/chat_channel_page.dart';
import 'chat_channel_members_page.dart';
import 'chat_leave_dialog.dart';
import 'new_chat_sheet.dart' show showNewChatSheet, showAddChatMembersSheet;
import '../../widgets/common/emoji_text.dart';

/// 会话详情页:群聊=成员管理;1:1=对端资料入口。
/// 点聊天窗 AppBar 标题进入。
class ChatChannelInfoPage extends ConsumerStatefulWidget {
  final int channelId;
  final ChatChannel? initialChannel;
  final ChatStreamKey? streamKey;

  const ChatChannelInfoPage({
    super.key,
    required this.channelId,
    this.initialChannel,
    this.streamKey,
  });

  @override
  ConsumerState<ChatChannelInfoPage> createState() =>
      _ChatChannelInfoPageState();
}

class _ChatChannelInfoPageState extends ConsumerState<ChatChannelInfoPage> {
  static const _memberPageSize = 50;

  /// 前几位成员(详情页摘要行头像预览用;完整列表在成员页)
  List<ChatChannelMember>? _members;
  int _memberVersion = 0;
  ChatChannel? _updatedGroup;

  @override
  void initState() {
    super.initState();
    _loadMembers();
  }

  ChatChannel? get _channel {
    final channel = ref
        .read(chatChannelsProvider)
        .value
        ?.channelById(widget.channelId);
    if (channel != null) return channel;
    if (_updatedGroup?.id == widget.channelId) return _updatedGroup;
    final streamKey = widget.streamKey;
    if (streamKey != null && streamKey.channelId == widget.channelId) {
      final snapshot = ref.read(chatMessagesProvider(streamKey)).value?.channel;
      if (snapshot != null) return snapshot;
    }
    return widget.initialChannel?.id == widget.channelId
        ? widget.initialChannel
        : null;
  }

  Future<void> _loadMembers({bool changed = false}) async {
    final version = ++_memberVersion;
    final id = widget.channelId;
    final service = ref.read(discourseServiceProvider);
    final account = ref.read(currentUserProvider).value?.id;
    bool current() =>
        mounted &&
        version == _memberVersion &&
        widget.channelId == id &&
        account == ref.read(currentUserProvider).value?.id;
    List<ChatChannelMember>? members;
    try {
      members = await service.getChatChannelMembers(id, limit: _memberPageSize);
      if (!current()) return;
      setState(() => _members = members);
    } catch (_) {
      // 修改已经完成，头像加载失败时仍尝试核对总数。
    }
    if (!changed || !current()) return;
    // 满页只能说明还有更多成员的可能，不能把页长当总人数。
    final roster = members;
    if (roster != null && roster.length < _memberPageSize) {
      _updateGroup(
        (group) => group.copyWith(
          membershipsCount: roster.length,
          dmUsers: account == null
              ? null
              : [
                  for (final member in roster)
                    if (member.user.id != account) member.user,
                ],
        ),
      );
      return;
    }
    try {
      final fresh = await service.getChatChannel(id);
      if (!current() || fresh.id != id) return;
      _updateGroup(
        (group) => group.copyWith(
          membershipsCount: fresh.membershipsCount,
          dmUsers: fresh.dmUsers,
        ),
      );
    } catch (_) {
      // 分页摘要无法推导总数，等待频道列表下次同步。
    }
  }

  void _updateGroup(ChatChannel Function(ChatChannel) update) {
    final group = _channel;
    if (group == null || !group.isGroupDm) return;
    // 只合并成员字段，不覆盖同时收到的改名和新消息。列表同步前保留本页快照。
    setState(() => _updatedGroup = update(group));
    ref
        .read(chatChannelsProvider.notifier)
        .bumpChannel(group.id, update: update);
  }

  ValueChanged<int> _memberRemovalCallback() {
    final account = ref.read(currentUserProvider).value?.id;
    return (userId) {
      if (mounted && account == ref.read(currentUserProvider).value?.id) {
        _memberRemoved(userId);
      }
    };
  }

  void _memberRemoved(int userId) {
    _members = _members?.where((member) => member.user.id != userId).toList();
    _updateGroup((group) {
      final count = group.membershipsCount;
      return group.copyWith(
        membershipsCount: count != null && count > 0 ? count - 1 : count,
        dmUsers: group.dmUsers.where((user) => user.id != userId).toList(),
      );
    });
    _loadMembers(changed: true);
  }

  Future<bool> _rename(String value) async {
    if (_channel?.isGroupDm != true) return false;
    final service = ref.read(discourseServiceProvider);
    final name = value.trim();
    final id = widget.channelId;
    final account = ref.read(chatChannelsProvider).value?.accountKey;
    await service.updateChatChannel(id, name: name);
    // 与改名广播使用同一条更新路径，避免二次拉取失败让用户重复改名。
    if (mounted &&
        ref.read(chatChannelsProvider).value?.accountKey == account) {
      ref
          .read(chatChannelsProvider.notifier)
          .bumpChannel(id, update: (channel) => channel.copyWith(title: name));
    }
    return true;
  }

  Future<void> _addMembers() async {
    final account = ref.read(currentUserProvider).value?.id;
    final added = await showAddChatMembersSheet(context, widget.channelId);
    if (added != true || !mounted) return;
    if (account != ref.read(currentUserProvider).value?.id) return;
    ToastService.showSuccess(S.current.chat_membersAdded);
    await _loadMembers(changed: true);
  }


  /// 1:1 升级群聊:官方语义是"创建一个新的群 DM 频道"(原对端 + 新人),
  /// 原 1:1 历史不迁移;成功后直接进新群
  Future<void> _upgradeToGroup() async {
    final channel = _channel;
    final peer = channel?.dmUsers.firstOrNull;
    if (peer == null) return;
    final newChannel = await showNewChatSheet(
      context,
      existingPeer: peer.username,
    );
    if (!mounted || newChannel == null) return;
    ref.read(chatChannelsProvider.notifier).upsertChannel(newChannel);
    if (ModalRoute.isCurrentOf(context) == false) return;
    Navigator.pushReplacement(
      context,
      InteractionPageRoute(
        builder: (_) => ChatChannelPage(
          channelId: newChannel.id,
          initialChannel: newChannel,
        ),
      ),
    );
  }

  /// 历史保留时长:DM 走 chat_dm_retention_days,频道走
  /// chat_channel_retention_days(client 可见站点设置);0=永久
  String _retentionLabel(BuildContext context, ChatChannel channel) {
    final settings = PreloadedDataService().siteSettingsSync;
    final key = channel.isDirectMessage
        ? 'chat_dm_retention_days'
        : 'chat_channel_retention_days';
    final raw = settings?[key];
    final days = raw is int ? raw : int.tryParse(raw?.toString() ?? '') ?? 0;
    return days <= 0
        ? context.l10n.chat_retentionForever
        : context.l10n.chat_retentionDays(days);
  }

  Widget _sectionLabel(FluxThemeData theme, String label) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
      child: Text(
        label,
        style: theme.textTheme.titleSmall?.copyWith(
          color: theme.colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  Future<void> _setThreading(bool enabled) async {
    // 乐观:channel-edits 广播不带 threading_enabled,等 refresh 有可视延迟;
    // 先本地 patch 立即生效(开关/回复分流马上按新值走),失败回滚
    final notifier = ref.read(chatChannelsProvider.notifier);
    notifier.bumpChannel(
      widget.channelId,
      update: (ch) => ch.copyWith(threadingEnabled: enabled),
    );
    if (mounted) setState(() {});
    try {
      await ref
          .read(discourseServiceProvider)
          .updateChatChannel(widget.channelId, threadingEnabled: enabled);
      // threading 改变消息组织形态(回复归串/平铺),已加载的消息窗口
      // 是旧形态——整流重载,返回聊天窗立即是新形态,不用退出重进
      if (mounted) ref.invalidate(chatMessagesProvider);
    } catch (e) {
      notifier.bumpChannel(
        widget.channelId,
        update: (ch) => ch.copyWith(threadingEnabled: !enabled),
      );
      if (!mounted) return;
      setState(() {});
      showChatActionError(e, context.l10n.chat_settingsFailed);
    }
  }

  Future<void> _setMuted(bool muted) async {
    try {
      await ref
          .read(discourseServiceProvider)
          .updateChatChannelNotificationsSettings(
            widget.channelId,
            muted: muted,
          );
      if (mounted) ref.invalidate(chatChannelsProvider);
    } catch (e) {
      if (mounted) {
        showChatActionError(e, context.l10n.chat_notificationSettingsFailed);
      }
    }
  }

  String _levelLabel(BuildContext context, String? level) {
    return switch (level) {
      'never' => context.l10n.chat_levelNever,
      'mention' => context.l10n.chat_levelMention,
      'always' => context.l10n.chat_levelAlways,
      _ => context.l10n.chat_levelMention,
    };
  }

  Future<void> _pickNotificationLevel() async {
    final current = _channel?.currentUserMembership?.notificationLevel;
    final picked = await AppBottomSheet.show<String>(
      context: context,
      title: S.current.chat_notificationLevel,
      showCloseButton: false,
      contentPadding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final level in const ['never', 'mention', 'always'])
            FluxListRow(
              title: Text(_levelLabel(sheetContext, level)),
              trailing: current == level
                  ? AppIcon(
                      AppIcons.check,
                      color: sheetContext.emphasis.selected,
                    )
                  : null,
              onTap: () => Navigator.pop(sheetContext, level),
            ),
        ],
      ),
    );
    if (picked == null || !mounted) return;
    try {
      await ref
          .read(discourseServiceProvider)
          .updateChatChannelNotificationsSettings(
            widget.channelId,
            notificationLevel: picked,
          );
      if (mounted) ref.invalidate(chatChannelsProvider);
    } catch (e) {
      if (mounted) {
        showChatActionError(e, context.l10n.chat_notificationSettingsFailed);
      }
    }
  }

  Future<void> _leave(ChatChannel channel) async {
    final left = await showLeaveChatDialog(context, channel);
    if (!left || !mounted) return;
    Navigator.of(context).popUntil((route) => route.isFirst);
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    // watch 列表使改名/成员数变化实时反映
    ref.watch(chatChannelsProvider);
    if (widget.streamKey case final key?) {
      ref.watch(
        chatMessagesProvider(key).select((messages) => messages.value?.channel),
      );
    }
    final channel = _channel;

    if (channel == null) {
      return FluxScaffold(
        appBar: FluxPageBar(),
        body: const Center(child: FluxSpinner()),
      );
    }

    final title = channel.title?.isNotEmpty == true
        ? channel.title!
        : channel.dmUsers.map((u) => u.username).join(', ');
    final memberCount =
        channel.membershipsCount ??
        (_members != null && _members!.length < _memberPageSize
            ? _members!.length
            : null);
    final name = EmojiText(
      title,
      textAlign: TextAlign.center,
      style: theme.textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w600),
    );

    return FluxScaffold(
      appBar: FluxPageBar(title: Text(context.l10n.chat_channelInfo)),
      scrollBody: (topInset) => ListView(
        padding: EdgeInsets.fromLTRB(12, 8 + topInset, 12, 24),
        children: [
          // 头部:头像 + 标题
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 20),
            child: Column(
              children: [
                ChatChannelAvatar(channel: channel, radius: 40),
                const SizedBox(height: 12),
                if (channel.isGroupDm)
                  AdaptiveTextEdit(
                    key: ValueKey(channel.id),
                    label: context.l10n.chat_groupNameHint,
                    dialogTitle: context.l10n.chat_renameGroup,
                    initialValue: channel.title ?? '',
                    maxLength: 100,
                    validator: (value) => value.trim().isEmpty
                        ? context.l10n.settings_requiredField
                        : null,
                    onSave: _rename,
                    builder: (edit, editor) => editor != null
                        ? ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 420),
                            child: editor,
                          )
                        : Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Flexible(child: name),
                              const SizedBox(width: 4),
                              FluxIconButton(
                                icon: AppIcon(AppIcons.compose, size: 18),
                                density: FluxDensity.compact,
                                onPressed: edit,
                                label: context.l10n.chat_renameGroup,
                              ),
                            ],
                          ),
                  )
                else
                  name,
                if ((channel.isGroupDm || channel.isPublicChannel) &&
                    memberCount != null)
                  Text(
                    context.l10n.chat_memberCount(memberCount),
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                // 公共频道描述
                if (channel.isPublicChannel &&
                    channel.description?.isNotEmpty == true)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(24, 8, 24, 0),
                    child: EmojiText(
                      channel.description!,
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          // 频道信息:所属类别(公共频道) + 历史保留时长
          FluxListGroup(
            children: [
              if (channel.isPublicChannel &&
                  channel.categoryName?.isNotEmpty == true)
                FluxListRow(
                  leading: AppIcon(AppIcons.layers),
                  title: Text(context.l10n.chat_infoCategory),
                  trailing: Text(
                    channel.categoryName!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              FluxListRow(
                leading: AppIcon(AppIcons.history),
                title: Text(context.l10n.chat_infoRetention),
                trailing: Text(
                  _retentionLabel(context, channel),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 16),
          // 成员区:摘要行进完整成员页(搜索/分页/踢人在里面),
          // 管理动作独立成行 —— 不再内嵌大列表
          if (channel.isGroupDm || channel.isPublicChannel) ...[
            _sectionLabel(theme, context.l10n.chat_members),
            FluxListGroup(
              children: [
                FluxListRow(
                  leading: AppIcon(AppIcons.people),
                  title: Text(context.l10n.chat_viewMembers),
                  subtitle: memberCount == null
                      ? null
                      : Text(context.l10n.chat_memberCount(memberCount)),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // 前几位成员头像预览(叠排)
                      if (_members?.isNotEmpty == true)
                        SizedBox(
                          width: 20.0 * (_members!.take(4).length + 1),
                          height: 28,
                          child: Stack(
                            children: [
                              for (var i = 0; i < _members!.take(4).length; i++)
                                Positioned(
                                  left: i * 20.0,
                                  child: Container(
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: theme
                                            .colorScheme
                                            .surfaceContainerLow,
                                        width: 2,
                                      ),
                                    ),
                                    child: SmartAvatar(
                                      imageUrl: _members![i].user.getAvatarUrl(
                                        size: 64,
                                      ),
                                      radius: 12,
                                      fallbackText: _members![i].user.username,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ),
                      AppIcon(AppIcons.chevronRight, size: 20),
                    ],
                  ),
                  onTap: () => Navigator.push(
                    context,
                    InteractionPageRoute(
                      builder: (_) => ChatChannelMembersPage(
                        channelId: widget.channelId,
                        onMemberRemoved: _memberRemovalCallback(),
                        canRemoveMembers:
                            channel.isGroupDm && channel.canRemoveMembers,
                      ),
                    ),
                  ),
                ),
                if (channel.isGroupDm)
                  FluxListRow(
                    leading: AppIcon(AppIcons.addUser),
                    title: Text(context.l10n.chat_addMembers),
                    onTap: _addMembers,
                  ),
              ],
            ),
          ] else if (channel.dmUsers.isNotEmpty) ...[
            // 1:1:对端资料入口 + 拉人升级群
            FluxListGroup(
              children: [
                FluxListRow(
                  leading: SmartAvatar(
                    imageUrl: channel.dmUsers.first.getAvatarUrl(size: 96),
                    radius: 20,
                    fallbackText: channel.dmUsers.first.username,
                  ),
                  title: Text(channel.dmUsers.first.username),
                  subtitle: channel.dmUsers.first.name?.isNotEmpty == true
                      ? Text(channel.dmUsers.first.name!)
                      : null,
                  trailing: AppIcon(AppIcons.chevronRight),
                  onTap: () => Navigator.push(
                    context,
                    InteractionPageRoute(
                      builder: (_) => UserProfilePage(
                        username: channel.dmUsers.first.username,
                      ),
                    ),
                  ),
                ),
                FluxListRow(
                  leading: AppIcon(AppIcons.groupAdd),
                  title: Text(context.l10n.chat_upgradeToGroup),
                  subtitle: Text(
                    context.l10n.chat_upgradeToGroupHint,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                  onTap: _upgradeToGroup,
                ),
              ],
            ),
          ],
          const SizedBox(height: 16),
          // 对话设置(网页版同款:免打扰 + 通知级别)
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
            child: Text(
              context.l10n.chat_settingsSection,
              style: theme.textTheme.titleSmall?.copyWith(
                color: theme.colorScheme.primary,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          FluxListGroup(
            children: [
              FluxSwitchRow(
                leading: AppIcon(AppIcons.notificationOff),
                title: Text(context.l10n.chat_muteChannel),
                value: channel.currentUserMembership?.muted == true,
                onChanged: (v) => _setMuted(v),
              ),
              // 消息串开关(DM 成员可改;公共频道需管理权限,失败弹错)
              FluxSwitchRow(
                leading: AppIcon(AppIcons.chat),
                title: Text(context.l10n.chat_threadingEnabled),
                subtitle: Text(
                  context.l10n.chat_threadingHint,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
                value: channel.threadingEnabled,
                onChanged: (v) => _setThreading(v),
              ),
              FluxListRow(
                leading: AppIcon(AppIcons.notification),
                title: Text(context.l10n.chat_notificationLevel),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _levelLabel(
                        context,
                        channel.currentUserMembership?.notificationLevel,
                      ),
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    AppIcon(AppIcons.chevronRight, size: 20),
                  ],
                ),
                onTap: _pickNotificationLevel,
              ),
            ],
          ),
          const SizedBox(height: 16),
          // 危险区:退出会话
          FluxListGroup(
            children: [
              FluxListRow(
                leading: AppIcon(
                  AppIcons.logout,
                  color: theme.colorScheme.error,
                ),
                title: Text(
                  chatLeaveLabel(context.l10n, channel),
                  style: TextStyle(color: theme.colorScheme.error),
                ),
                onTap: () => _leave(channel),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
