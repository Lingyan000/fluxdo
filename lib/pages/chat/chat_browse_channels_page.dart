import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../widgets/search/inline_search_bar.dart';
import '../../models/chat/chat_channel.dart';
import '../../providers/chat/chat_channels_provider.dart';
import '../../providers/discourse_providers.dart';
import '../../widgets/common/error_view.dart';
import 'channel/chat_channel_page.dart';
import 'chat_list_page.dart' show ChatChannelAvatar;
import '../../widgets/common/emoji_text.dart';

/// 频道浏览器:全部公共频道(含未加入),搜索 + 加入/进入
class ChatBrowseChannelsPage extends ConsumerStatefulWidget {
  const ChatBrowseChannelsPage({super.key});

  @override
  ConsumerState<ChatBrowseChannelsPage> createState() =>
      _ChatBrowseChannelsPageState();
}

enum _JoinState { joining, joined, failed }

class _ChatBrowseChannelsPageState
    extends ConsumerState<ChatBrowseChannelsPage> {
  final TextEditingController _searchController = TextEditingController();
  Timer? _debounce;
  List<ChatChannel>? _channels;
  Object? _error;
  bool _loading = true;
  int _searchVersion = 0;

  // 搜索和刷新会重排列表，同一频道的请求和重试状态跟随频道 ID。
  final _joinStates = <int, _JoinState>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _debounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    _debounce?.cancel();
    final version = ++_searchVersion;
    final term = _searchController.text.trim();
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = ref.read(discourseServiceProvider);
      final channels = await service.browseChatChannels(
        filter: term.isEmpty ? null : term,
      );
      if (mounted && version == _searchVersion) {
        setState(() {
          _channels = channels;
          _loading = false;
        });
      }
    } catch (e) {
      if (mounted && version == _searchVersion) {
        setState(() {
          _error = e;
          _loading = false;
        });
      }
    }
  }

  void _onSearchChanged(String term) {
    _debounce?.cancel();
    _searchVersion++;
    _debounce = Timer(const Duration(milliseconds: 300), _load);
  }

  bool _isFollowing(ChatChannel channel) {
    if (_joinStates[channel.id] == _JoinState.joined) return true;
    if (channel.currentUserMembership?.following == true) return true;
    // 已在我的频道列表里也算已加入
    final mine = ref.read(chatChannelsProvider).value?.publicChannels;
    return mine?.any((c) => c.id == channel.id) ?? false;
  }

  Future<void> _join(ChatChannel channel) async {
    final id = channel.id;
    if (_joinStates[id] == _JoinState.joining || _isFollowing(channel)) return;
    setState(() => _joinStates[id] = _JoinState.joining);
    try {
      await ref.read(chatChannelsProvider.notifier).joinChannel(id);
    } catch (_) {
      if (mounted) setState(() => _joinStates[id] = _JoinState.failed);
      return;
    }
    if (!mounted) return;
    setState(() => _joinStates[id] = _JoinState.joined);
  }

  void _open(ChatChannel channel) {
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) => ChatChannelPage(
          channelId: channel.id,
          initialChannel: channel,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return FluxScaffold(
      appBar: FluxPageBar(
        title: Text(context.l10n.chat_browseChannels),
        bottom: InlineSearchBar.bottom(
          context,
          controller: _searchController,
          hintText: context.l10n.chat_searchChannelHint,
          onChanged: _onSearchChanged,
        ),
      ),
      scrollBody: (topInset) => _buildBody(theme, topInset),
    );
  }

  Widget _buildBody(FluxThemeData theme, double topInset) {
    Widget state(Widget child) => Padding(
      padding: EdgeInsets.only(top: topInset),
      child: child,
    );
    if (_loading) return state(const Center(child: FluxSpinner()));
    if (_error != null) {
      return state(ErrorView(error: _error!, onRetry: _load));
    }
    final channels = _channels ?? const [];
    if (channels.isEmpty) {
      return state(
        FluxEmptyState(
          icon: AppEmptyIcon(
            _searchController.text.trim().isEmpty
                ? AppIcons.compass
                : AppIcons.searchEmpty,
          ),
          title: context.l10n.chat_noChannelsFound,
        ),
      );
    }
    return ListView.builder(
      padding: EdgeInsets.fromLTRB(
        12,
        4 + topInset,
        12,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      itemCount: channels.length,
      itemBuilder: (context, index) {
        final channel = channels[index];
        final following = _isFollowing(channel);
        final joining = _joinStates[channel.id] == _JoinState.joining;
        final failed = !following && _joinStates[channel.id] == _JoinState.failed;
        return FluxListItem(
          index: index,
          count: channels.length,
          gap: 3,
          child: FluxListAction(
            onTap: following ? () => _open(channel) : null,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              child: Row(
                children: [
                  ChatChannelAvatar(channel: channel, radius: 22),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        EmojiText(
                          channel.title ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        if (channel.description?.isNotEmpty == true) ...[
                          const SizedBox(height: 2),
                          EmojiText(
                            channel.description!,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(height: 2),
                        Semantics(
                          liveRegion: failed,
                          child: Text(
                            failed
                                ? context.l10n.chat_joinChannelFailed
                                : context.l10n.chat_memberCount(
                                    channel.membershipsCount ?? 0,
                                  ),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: failed
                                  ? theme.colorScheme.error
                                  : theme.colorScheme.outline,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  following
                      ? FluxButton(
                          variant: FluxButtonVariant.tonal,
                          onPressed: () => _open(channel),
                          child: Text(context.l10n.chat_enterChannel),
                        )
                      : FluxButton(
                          onPressed: joining ? null : () => _join(channel),
                          child: Text(
                            joining
                                ? context.l10n.chat_joiningChannel
                                : failed
                                ? context.l10n.common_retry
                                : context.l10n.chat_joinChannel,
                          ),
                        ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
