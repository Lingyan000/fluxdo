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
import '../../utils/chat_action_feedback.dart';
import '../../widgets/common/empty_list_view.dart';
import '../../widgets/common/error_view.dart';
import '../../widgets/common/paged_list_footer.dart';
import '../../widgets/desktop_refresh_indicator.dart';
import 'channel/chat_channel_page.dart';
import 'chat_list_page.dart' show ChatChannelAvatar, ChatChannelRowLayout;
import '../../widgets/common/emoji_text.dart';

/// 频道浏览器:全部公共频道(含未加入),搜索 + 加入/进入
class ChatBrowseChannelsPage extends ConsumerStatefulWidget {
  const ChatBrowseChannelsPage({super.key});

  @override
  ConsumerState<ChatBrowseChannelsPage> createState() =>
      _ChatBrowseChannelsPageState();
}

sealed class _JoinState {}

enum _JoinProgress implements _JoinState { joining, joined }

final class _JoinFailure implements _JoinState {
  _JoinFailure(this.message, this.retryDelay, VoidCallback onReady) {
    if (retryDelay case final delay? when delay > Duration.zero) {
      _cooldown = Timer(delay, onReady);
    }
  }

  final String message;
  final Duration? retryDelay;
  Timer? _cooldown;

  bool get canRetry => retryDelay == Duration.zero;

  void dispose() => _cooldown?.cancel();
}

class _ChatBrowseChannelsPageState
    extends ConsumerState<ChatBrowseChannelsPage> {
  static const _avatarRadius = 22.0;
  static final _dividerInsets = ChatChannelRowLayout.dividerInsets(_avatarRadius);

  static const _pageSize = 25;
  final TextEditingController _searchController = TextEditingController();
  Timer? _debounce;
  List<ChatChannel>? _channels;
  Object? _error;
  bool _loading = true;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  bool _hasMore = false;
  int _offset = 0;
  String _query = '';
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
    for (final error in _joinStates.values.whereType<_JoinFailure>()) {
      error.dispose();
    }
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _load({bool more = false, bool refresh = false}) async {
    if (more) {
      if (_loading ||
          _loadingMore ||
          !_hasMore ||
          _channels == null ||
          (_debounce?.isActive ?? false)) {
        return;
      }
    } else {
      _debounce?.cancel();
      _searchVersion++;
    }
    final version = _searchVersion;
    final term = _searchController.text.trim();
    final offset = more ? _offset : 0;
    final keepList = refresh && term == _query && _channels != null;
    setState(() {
      _loading = !more;
      _loadingMore = more;
      if (!keepList) _loadMoreFailed = false;
      _error = null;
      if (!more && !keepList) _channels = null;
    });
    try {
      final page = await ref
          .read(discourseServiceProvider)
          .browseChatChannels(
            filter: term.isEmpty ? null : term,
            offset: offset,
            limit: _pageSize,
          );
      if (!mounted || version != _searchVersion) return;
      setState(() {
        if (!more) {
          // 搜索和刷新后再检查权限，翻页不重置其他频道的失败与限流状态。
          _joinStates.removeWhere(
            (_, state) => state is _JoinFailure && state.retryDelay == null,
          );
          _channels = [];
          _query = term;
        }
        final channels = _channels!;
        final existing = channels.map((channel) => channel.id).toSet();
        final before = channels.length;
        channels.addAll(page.where((channel) => existing.add(channel.id)));
        // 偏移按服务端返回条数推进，整页重复时停止以免循环请求。
        _offset = offset + page.length;
        _hasMore = page.length >= _pageSize && channels.length > before;
        _loading = _loadingMore = _loadMoreFailed = false;
      });
    } catch (error) {
      if (!mounted || version != _searchVersion) return;
      setState(() {
        if (more) {
          _loadMoreFailed = true;
        } else if (!keepList) {
          _error = error;
        }
        _loading = _loadingMore = false;
      });
      if (keepList) {
        showChatActionError(error, context.l10n.common_loadFailedRetry);
      }
    }
  }

  bool _onScroll(Notification notification) {
    final metrics = switch (notification) {
      ScrollUpdateNotification(depth: 0, :final metrics) => metrics,
      ScrollMetricsNotification(depth: 0, :final metrics) => metrics,
      _ => null,
    };
    if (metrics != null && !_loadMoreFailed && metrics.extentAfter < 300) {
      _load(more: true);
    }
    return false;
  }

  void _onSearchChanged(String term) {
    _debounce?.cancel();
    _searchVersion++;
    _debounce = Timer(const Duration(milliseconds: 300), _load);
  }

  bool _isFollowing(ChatChannel channel) {
    if (_joinStates[channel.id] == _JoinProgress.joined) return true;
    if (channel.currentUserMembership?.following == true) return true;
    // 已在我的频道列表里也算已加入
    final mine = ref.read(chatChannelsProvider).value?.publicChannels;
    return mine?.any((c) => c.id == channel.id) ?? false;
  }

  Future<void> _join(ChatChannel channel) async {
    final id = channel.id;
    final state = _joinStates[id];
    if (state == _JoinProgress.joining ||
        state is _JoinFailure && !state.canRetry ||
        _isFollowing(channel)) {
      return;
    }
    setState(() => _joinStates[id] = _JoinProgress.joining);
    try {
      await ref.read(chatChannelsProvider.notifier).joinChannel(id);
    } catch (error) {
      if (!mounted) return;
      final failure = _JoinFailure(
        chatActionErrorMessage(error, context.l10n.chat_joinChannelFailed),
        chatActionRetryDelay(error),
        () => setState(() => _joinStates.remove(id)),
      );
      setState(() => _joinStates[id] = failure);
      return;
    }
    if (!mounted) return;
    setState(() => _joinStates[id] = _JoinProgress.joined);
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
    if (_loading && _channels == null) {
      return state(const Center(child: FluxSpinner()));
    }
    if (_error != null) {
      return state(ErrorView(error: _error!, onRetry: _load));
    }
    final channels = _channels!;
    return DesktopRefreshIndicator(
      edgeOffset: topInset,
      onRefresh: () => _load(refresh: true),
      child: channels.isEmpty
          ? EmptyListView(
              padding: EdgeInsets.only(top: topInset),
              state: FluxEmptyState(
                icon: AppEmptyIcon(
                  _query.isEmpty ? AppIcons.compass : AppIcons.searchEmpty,
                ),
                title: context.l10n.chat_noChannelsFound,
              ),
            )
          : NotificationListener<Notification>(
              onNotification: _onScroll,
              child: _channelList(theme, topInset, channels),
            ),
    );
  }

  Widget _channelList(
    FluxThemeData theme,
    double topInset,
    List<ChatChannel> channels,
  ) {
    return ListView.builder(
      key: ValueKey(_query),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(
        12,
        4 + topInset,
        12,
        16 + MediaQuery.paddingOf(context).bottom,
      ),
      itemCount: channels.length + 1,
      itemBuilder: (context, index) {
        if (index == channels.length) {
          return PagedListFooter(
            hasMore: _hasMore,
            isLoadingMore: _loadingMore,
            isLoadMoreFailed: _loadMoreFailed,
            onRetry: () => _load(more: true),
          );
        }
        final channel = channels[index];
        final following = _isFollowing(channel);
        final progress = _joinStates[channel.id];
        final joining = progress == _JoinProgress.joining;
        final failure = !following && progress is _JoinFailure
            ? progress
            : null;
        return FluxListItem(
          key: ValueKey(channel.id),
          index: index,
          count: channels.length,
          gap: FluxListGroup.defaultGap,
          dividerInsets: _dividerInsets,
          child: FluxListAction(
            onTap: following ? () => _open(channel) : null,
            child: Padding(
              padding: ChatChannelRowLayout.padding,
              child: Row(
                children: [
                  ChatChannelAvatar(channel: channel, radius: _avatarRadius),
                  const SizedBox(width: ChatChannelRowLayout.avatarGap),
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
                          liveRegion: failure != null,
                          child: Text(
                            failure?.message ??
                                context.l10n.chat_memberCount(
                                  channel.membershipsCount ?? 0,
                                ),
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: failure != null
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
                          onPressed: joining || failure?.canRetry == false
                              ? null
                              : () => _join(channel),
                          child: Text(
                            joining
                                ? context.l10n.chat_joiningChannel
                                : failure?.canRetry == true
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
