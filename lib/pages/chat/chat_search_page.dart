import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../widgets/search/inline_search_bar.dart';
import '../../models/chat/chat_message.dart';
import '../../providers/discourse_providers.dart';
import '../../widgets/common/emoji_text.dart';
import '../../widgets/common/error_view.dart';
import '../../widgets/common/paged_list_footer.dart';
import '../../widgets/common/relative_time_text.dart';
import '../../widgets/common/smart_avatar.dart';
import 'channel/chat_channel_page.dart';
import 'chat_list_page.dart' show chatPreviewText;

/// 聊天消息搜索:[channelId] 非空=会话内搜索,空=全部会话
class ChatSearchPage extends ConsumerStatefulWidget {
  final int? channelId;

  const ChatSearchPage({super.key, this.channelId});

  @override
  ConsumerState<ChatSearchPage> createState() => _ChatSearchPageState();
}

class _ChatSearchPageState extends ConsumerState<ChatSearchPage> {
  final TextEditingController _queryController = TextEditingController();
  Timer? _debounce;
  List<ChatMessage> _results = [];
  bool _hasMore = false;
  bool _loading = false;
  bool _loadingMore = false;
  bool _loadMoreFailed = false;
  int _offset = 0;
  Object? _error;
  String _activeQuery = '';

  @override
  void dispose() {
    _debounce?.cancel();
    _queryController.dispose();
    super.dispose();
  }

  void _onQueryChanged(String term) {
    _debounce?.cancel();
    // 输入变化时立即废弃旧查询，包括等待防抖的时间。
    _searchVersion++;
    final query = term.trim();
    if (query.isEmpty) {
      setState(() {
        _results = [];
        _activeQuery = '';
        _error = null;
        _hasMore = _loading = _loadingMore = false;
      });
      return;
    }
    _debounce = Timer(const Duration(milliseconds: 350), () => _search(query));
  }

  // 清空再搜索同一个词时，旧分页请求也不能覆盖新结果。
  int _searchVersion = 0;

  Future<void> _search(String query) async {
    _debounce?.cancel();
    final version = ++_searchVersion;
    setState(() {
      _hasMore = _loadingMore = _loadMoreFailed = false;
      _loading = true;
      _error = null;
      _activeQuery = query;
    });
    try {
      final result = await ref
          .read(discourseServiceProvider)
          .searchChatMessages(query, channelId: widget.channelId);
      if (mounted && version == _searchVersion) {
        setState(() {
          _results = [...result.messages];
          _offset = _results.length;
          _hasMore = result.hasMore;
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

  Future<void> _loadMore() async {
    if (_loadingMore ||
        !_hasMore ||
        _activeQuery.isEmpty ||
        (_debounce?.isActive ?? false)) {
      return;
    }
    final version = _searchVersion;
    setState(() {
      _loadingMore = true;
      _loadMoreFailed = false;
    });
    try {
      final result = await ref
          .read(discourseServiceProvider)
          .searchChatMessages(
            _activeQuery,
            channelId: widget.channelId,
            offset: _offset,
          );
      if (mounted && version == _searchVersion) {
        setState(() {
          final existing = _results.map((m) => m.id).toSet();
          _offset += result.messages.length;
          _results.addAll(result.messages.where((m) => existing.add(m.id)));
          _hasMore = result.hasMore && result.messages.isNotEmpty;
          _loadingMore = false;
        });
      }
    } catch (_) {
      if (mounted && version == _searchVersion) {
        setState(() {
          _loadingMore = false;
          _loadMoreFailed = true;
        });
      }
    }
  }

  void _openResult(ChatMessage message) {
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) => ChatChannelPage(
          channelId: message.channelId,
          threadId: message.threadId,
          initialMessageId: message.id,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return FluxScaffold(
      appBar: InlineSearchBar.pageBar(
        context,
        controller: _queryController,
        hintText: widget.channelId != null
            ? context.l10n.chat_searchInChannelHint
            : context.l10n.chat_searchAllHint,
        scrollResults: true,
        onClose: () => Navigator.of(context).maybePop(),
        onChanged: _onQueryChanged,
        onSubmitted: (value) {
          _debounce?.cancel();
          final query = value.trim();
          if (query.isNotEmpty) _search(query);
        },
      ),
      scrollBody: (topInset) => _buildBody(theme, topInset),
    );
  }

  Widget _buildBody(FluxThemeData theme, double topInset) {
    if (_loading) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: const Center(child: FluxSpinner()),
      );
    }
    if (_error != null) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: ErrorView(
          error: _error!,
          onRetry: () => _search(_queryController.text.trim()),
        ),
      );
    }
    if (_activeQuery.isEmpty || _results.isEmpty) {
      return Padding(
        padding: EdgeInsets.only(top: topInset),
        child: FluxEmptyState(
          icon: AppEmptyIcon(
            _activeQuery.isEmpty ? AppIcons.magnifier : AppIcons.searchEmpty,
          ),
          title: _activeQuery.isEmpty
              ? context.l10n.chat_searchPrompt
              : context.l10n.chat_searchNoResults,
        ),
      );
    }
    return NotificationListener<ScrollNotification>(
      onNotification: (n) {
        if (n.depth == 0 && !_loadMoreFailed && n.metrics.extentAfter < 300) {
          _loadMore();
        }
        return false;
      },
      child: ListView.builder(
        padding: EdgeInsets.fromLTRB(
          12,
          8 + topInset,
          12,
          16 + MediaQuery.paddingOf(context).bottom,
        ),
        itemCount: _results.length + 1,
        itemBuilder: (context, index) {
          if (index >= _results.length) {
            return PagedListFooter(
              hasMore: _hasMore,
              isLoadingMore: _loadingMore,
              isLoadMoreFailed: _loadMoreFailed,
              onRetry: _loadMore,
            );
          }
          final message = _results[index];
          return FluxListItem(
            index: index,
            count: _results.length,
            gap: 3,
            child: FluxListAction(
              onTap: () => _openResult(message),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SmartAvatar(
                      imageUrl: message.user?.getAvatarUrl(size: 64),
                      radius: 16,
                      fallbackText: message.user?.username,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  message.user?.username ?? '',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (message.createdAt != null)
                                RelativeTimeText(
                                  dateTime: message.createdAt!,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: theme.colorScheme.outline,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 2),
                          EmojiText(
                            chatPreviewText(
                              context,
                              message.excerpt?.isNotEmpty == true
                                  ? message.excerpt!
                                  : message.message,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
