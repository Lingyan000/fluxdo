import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/draft.dart';
import '../navigation/nav_action_bus.dart';
import '../navigation/navigation_activity_scope.dart';
import '../providers/discourse_providers.dart';
import '../widgets/desktop_refresh_indicator.dart';
import '../services/discourse/discourse_service.dart';
import '../widgets/common/skeleton.dart';
import '../widgets/common/empty_list_view.dart';
import '../widgets/common/error_view.dart';
import '../widgets/common/paged_list_footer.dart';
import '../widgets/layout/master_detail_layout.dart';
import '../widgets/layout/master_detail_pane_host.dart';
import '../widgets/post/reply_sheet.dart';
import '../services/toast_service.dart';
import '../widgets/common/relative_time_text.dart';
import '../l10n/s.dart';
import '../utils/dialog_utils.dart';
import '../utils/paged_async_notifier.dart';
import '../services/drafts_signal.dart';
import '../services/local_draft_store.dart';
import '../services/connectivity_service.dart';
import '../providers/connectivity_provider.dart';
import '../providers/draft_store_provider.dart';
import '../providers/selected_topic_provider.dart';
import 'create_topic_page.dart';
import 'topic_detail_page/topic_detail_page.dart';
import '../widgets/common/emoji_text.dart';

final draftsProvider =
    AsyncNotifierProvider.autoDispose<DraftsNotifier, List<Draft>>(
      DraftsNotifier.new,
    );

class DraftsNotifier extends AsyncNotifier<List<Draft>>
    with PagedAsyncNotifierMixin<Draft> {
  final _remote = <String, Draft>{};
  int _offset = 0;
  String? _account;
  Map<String, LocalDraftEntry> _local = {};

  @override
  Future<List<Draft>> build() async {
    final request = ref;
    final service = ref.watch(discourseServiceProvider);
    final store = ref.watch(localDraftStoreProvider);
    final online = ref.watch(
      isConnectedProvider.select(
        (value) => value.value ?? ConnectivityService().isConnected,
      ),
    );
    final (known, username) = ref.watch(
      currentUserProvider.select(
        (value) => (value.hasValue, value.value?.username),
      ),
    );
    resetPagingState(hasMore: false);
    _offset = 0;
    _remote.clear();
    _local = {};
    _account = null;
    if (known && username == null) return const [];
    try {
      // 离线启动时用户资料可能还未就绪，仍可按登录名读缓存。
      final account = username ?? await service.getUsername();
      if (!request.mounted) return const [];
      _account = account;
      if (account != null) {
        final local = await store.list(account);
        if (!request.mounted) return const [];
        _local = local;
      }
    } catch (e) {
      debugPrint('[DraftsPage] local drafts unavailable: $e');
    }
    if (!request.mounted) return const [];
    if (online) {
      try {
        final page = await _loadPage();
        if (!request.mounted) return const [];
        return completePagedRefresh(page);
      } catch (_) {
        if (!request.mounted) return const [];
        if (_local.isEmpty) rethrow;
      }
    }
    return mergeLocalDrafts([], _local, serverAvailable: false);
  }

  Future<PagedPage<Draft>> _loadPage() async {
    final request = ref;
    final page = await ref
        .read(discourseServiceProvider)
        .getDrafts(offset: _offset);
    const end = PagedPage<Draft>(items: [], hasMore: false);
    if (!request.mounted) return end;
    final fresh = {
      for (final draft in page.drafts)
        if (!_remote.containsKey(draft.draftKey)) draft.draftKey: draft,
    };
    final account = _account;
    if (account != null && fresh.isNotEmpty) {
      final store = ref.read(localDraftStoreProvider);
      try {
        await store.cacheRemoteDrafts(account, fresh.values.toList());
        final local = await store.list(account);
        if (!request.mounted) return end;
        _local = local;
      } catch (e) {
        debugPrint('[DraftsPage] caching server drafts failed: $e');
      }
    }
    if (!request.mounted) return end;
    // 偏移只计服务端原始条数，不受本地新稿、删除标记和跨页重复影响。
    _offset += page.drafts.length;
    _remote.addAll(fresh);
    return PagedPage(
      items: mergeLocalDrafts(
        _remote.values.toList(),
        _local,
        serverAvailable: true,
      ),
      hasMore: page.hasMore && fresh.isNotEmpty,
    );
  }

  Future<void> loadMore() => runPagedLoadMore((_, _) => _loadPage());

  Future<void> retryLoadMore() => retryPagedLoadMore(loadMore);
}

/// 草稿页:邮件式独立双栏。
///
/// 所有入口(首页 FAB 菜单/「我的」页/底栏 tab)打开的都是同一形态:
/// 宽屏左栏草稿列表、右栏点开的话题+自动弹草稿回复框,列表始终可见,
/// 处理完一条直接点下一条;窄屏纯列表,点开全屏话题。
/// 双栏组装/ESC 两段式/宽窄切换由 [MasterDetailPaneHost] 统一承担。
class DraftsPage extends ConsumerStatefulWidget {
  const DraftsPage({super.key, this.isActive = true});

  /// 是否为当前活跃的 tab（嵌入底栏时用于决定是否响应 NavActionBus）
  final bool isActive;

  @override
  ConsumerState<DraftsPage> createState() => _DraftsPageState();
}

class _DraftsPageState extends ConsumerState<DraftsPage> {
  final ScrollController _scrollController = ScrollController();

  /// 当前是否有右栏可用（宽屏双栏）。
  ///
  /// **必须在 build 里取**:`canShowBothPanesFor` 内部是
  /// `MediaQuery.sizeOf(context)`,会注册 InheritedWidget 依赖,不能在
  /// 点击回调里调用。
  bool _canShowBothPanes = false;

  /// 左栏高亮:最近点开的那条草稿的 key。是否真的显示高亮还要看右栏
  /// 有没有选中(ESC 清空右栏后高亮跟着消失)。
  String? _selectedDraftKey;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_publishScrollProgress);
    _scrollController.addListener(_loadMoreIfNeeded);
    // 发送/舍弃都会删草稿 → 服务层 bump 信号 → 这里刷新，那一条自动
    // 消失。页面自己看不到回复框里发生了什么，只能靠这个信号。
    DraftsSignal.revision.addListener(_onDraftsChanged);
  }

  @override
  void didUpdateWidget(DraftsPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    // 重新变成活跃 tab → 刷一次。草稿可能是在**别的 tab** 里产生的
    // （典型：跑去私信回了一半），本页一直挂在 IndexedStack 里没重建，
    // 不主动刷就永远停在切走之前那份列表。
    if (!oldWidget.isActive && widget.isActive) {
      // didUpdateWidget 跑在 **build 阶段**，这里直接 ref.invalidate 会在
      // 构建途中改 provider，把元素树搞成不一致状态（实测红屏：
      // `_dependents.isEmpty is not true`）。挪到帧后。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onDraftsChanged();
      });
    }
  }

  @override
  void dispose() {
    DraftsSignal.revision.removeListener(_onDraftsChanged);
    _scrollController.dispose();
    super.dispose();
  }

  void _onDraftsChanged() {
    if (!mounted) return;
    ref.invalidate(draftsProvider);
  }

  void _loadMoreIfNeeded() {
    if (!mounted || !widget.isActive || !_scrollController.hasClients) return;
    if (_scrollController.position.extentAfter < 200) {
      ref.read(draftsProvider.notifier).loadMore();
    }
  }

  /// 发布"距顶进度"给底栏图标（NavActionBus 的 progress provider）
  void _publishScrollProgress() {
    if (!_scrollController.hasClients) return;
    final raw = _scrollController.offset;
    final progress = raw < 0 ? 0.0 : raw;
    final current = ref.read(navScrollProgressProvider(NavEntryIds.drafts));
    final atZero = progress == 0 && current != 0;
    final crossed =
        (progress >= navScrollIconThreshold) !=
        (current >= navScrollIconThreshold);
    if (!atZero && !crossed && (progress - current).abs() < 4.0) return;
    ref.read(navScrollProgressProvider(NavEntryIds.drafts).notifier).state =
        progress;
  }

  Future<void> _onRefresh() async {
    ref.invalidate(draftsProvider);
    await ref.read(draftsProvider.future);
  }

  @override
  Widget build(BuildContext context) {
    final draftsAsync = ref.watch(draftsProvider);
    final selected = ref.watch(selectedDraftPaneProvider);
    // 在 build 里取（见字段注释：不能在点击回调里读 MediaQuery）
    _canShowBothPanes = MasterDetailLayout.canShowBothPanesFor(context);
    final paneOpen = _canShowBothPanes && selected.hasSelection;

    // 嵌入底栏时响应快捷动作（仅活跃 tab 响应）
    ref.listen(navActionBusProvider, (_, event) {
      if (event == null || event.targetId != NavEntryIds.drafts) return;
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
          _onRefresh();
          ref.resetNavScrollProgress(NavEntryIds.drafts);
          break;
      }
    });

    final list = FluxScaffold(
      appBar: FluxPageBar(
        title: Text(context.l10n.drafts_title),
        centerTitle: NavigationActivityScope.isTabRoot(context) ? false : null,
      ),
      scrollBody: (topInset) => DesktopRefreshIndicator(
        edgeOffset: topInset,
        onRefresh: _onRefresh,
        child: draftsAsync.when(
          data: (drafts) {
            final notifier = ref.read(draftsProvider.notifier);
            final hasMore = notifier.hasMore;
            if (drafts.isEmpty && !hasMore) {
              return EmptyListView(
                padding: EdgeInsets.only(top: topInset),
                state: FluxEmptyState(
                  icon: AppEmptyIcon(AppIcons.draft),
                  title: context.l10n.drafts_empty,
                ),
              );
            }

            // 短列表、或整页都被本地删除标记遮掉时，等布局完成再检查余量。
            if (hasMore &&
                !notifier.isLoadingMore &&
                !notifier.isLoadMoreFailed) {
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => _loadMoreIfNeeded(),
              );
            }
            return ListView.builder(
              controller: _scrollController,
              // 底部让出 extendBody 注入的底栏高度
              padding: EdgeInsets.fromLTRB(
                12,
                12 + topInset,
                12,
                12 + MediaQuery.paddingOf(context).bottom,
              ),
              itemCount: drafts.length + (hasMore ? 1 : 0),
              itemBuilder: (context, index) {
                if (index == drafts.length) {
                  return PagedListFooter(
                    hasMore: hasMore,
                    isLoadingMore: notifier.isLoadingMore,
                    isLoadMoreFailed: notifier.isLoadMoreFailed,
                    onRetry: notifier.retryLoadMore,
                  );
                }
                final draft = drafts[index];
                return _DraftCard(
                  draft: draft,
                  selected: paneOpen && draft.draftKey == _selectedDraftKey,
                  onTap: () => _onDraftTap(draft),
                  onDelete: () => _onDraftDelete(draft),
                );
              },
            );
          },
          loading: () => _DraftsListSkeleton(topInset: topInset),
          error: (error, stack) => Padding(
            padding: EdgeInsets.only(top: topInset),
            child: ErrorView(
              error: error,
              stackTrace: stack,
              onRetry: () => ref.invalidate(draftsProvider),
            ),
          ),
        ),
      ),
    );

    return MasterDetailPaneHost(
      stackProvider: selectedDraftPaneProvider,
      isActive: widget.isActive,
      master: list,
      showSelectionHint:
          draftsAsync.whenOrNull(data: (items) => items.isNotEmpty) == true,
      emptyDetail: MasterDetailEmptyState(
        icon: AppIcons.draft,
        message: context.l10n.drafts_selectHint,
      ),
    );
  }

  /// 点击草稿
  Future<void> _onDraftTap(Draft draft) async {
    final draftKey = draft.draftKey;

    if (draft.isNewTopicDraft) {
      // 新话题草稿：直接带入草稿内容首帧恢复，不再重复弹恢复提示
      await Navigator.push(
        context,
        InteractionPageRoute(
          builder: (_) =>
              CreateTopicPage(draftKey: draft.draftKey, initialDraft: draft),
        ),
      );
    } else if (Draft.isNewPrivateMessageKey(draftKey)) {
      // 私信草稿：沿用原草稿 key 弹出回复框恢复（网页端 key 带时间戳后缀）
      final recipients = draft.data.recipients;
      if (recipients != null && recipients.isNotEmpty) {
        await showReplySheet(
          context: context,
          targetUsername: recipients.first,
          draftKey: draftKey,
        );
      } else {
        ToastService.showInfo(S.current.drafts_pmIncomplete);
        return; // 不刷新
      }
    } else if (draftKey.startsWith('topic_')) {
      // 解析话题 ID 和帖子编号
      int? topicId;
      int? replyToPostNumber;

      if (draft.isPostReply) {
        // 帖子回复草稿：topic_{topicId}_post_{postNumber}
        final match = RegExp(r'^topic_(\d+)_post_(\d+)$').firstMatch(draftKey);
        if (match != null) {
          topicId = int.tryParse(match.group(1)!);
          replyToPostNumber = int.tryParse(match.group(2)!);
        }
      } else {
        // 话题回复草稿：topic_{topicId}
        topicId =
            draft.topicId ?? int.tryParse(draftKey.replaceFirst('topic_', ''));
      }

      if (topicId == null) return; // 不刷新

      // 宽屏:右栏打开话题+自动弹草稿回复框,列表留在左边接着处理下一条
      if (_canShowBothPanes) {
        setState(() => _selectedDraftKey = draftKey);
        ref
            .read(selectedDraftPaneProvider.notifier)
            .select(
              topicId: topicId,
              scrollToPostNumber: replyToPostNumber,
              autoOpenReply: true,
              autoReplyToPostNumber: replyToPostNumber,
            );
        return;
      }
      // 窄屏:全屏打开,回来再刷新
      await Navigator.push(
        context,
        InteractionPageRoute(
          builder: (_) => TopicDetailPage(
            topicId: topicId!,
            scrollToPostNumber: replyToPostNumber,
            autoOpenReply: true,
            autoReplyToPostNumber: replyToPostNumber,
          ),
        ),
      );
    } else {
      return; // 不刷新
    }

    // 返回后刷新草稿列表
    if (mounted) {
      ref.invalidate(draftsProvider);
    }
  }

  /// 删除草稿
  Future<void> _onDraftDelete(Draft draft) async {
    final confirm = await showAppDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        bool isDeleting = false;
        return StatefulBuilder(
          builder: (dialogContext, setState) => FluxAlertDialog(
            title: Text(dialogContext.l10n.drafts_deleteTitle),
            content: Text(dialogContext.l10n.drafts_deleteContent),
            actions: [
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: isDeleting
                    ? null
                    : () => Navigator.pop(dialogContext, false),
                child: Text(dialogContext.l10n.common_cancel),
              ),
              FluxButton(
                onPressed: isDeleting
                    ? null
                    : () async {
                        setState(() => isDeleting = true);
                        try {
                          await DiscourseService().deleteDraft(
                            draft.draftKey,
                            sequence: draft.sequence,
                          );
                          final account = await DiscourseService()
                              .getUsername();
                          if (account != null) {
                            await ref
                                .read(localDraftStoreProvider)
                                .delete(account, draft.draftKey);
                          }
                          if (dialogContext.mounted) {
                            Navigator.pop(dialogContext, true);
                          }
                        } catch (e) {
                          if (dialogContext.mounted) {
                            setState(() => isDeleting = false);
                            ToastService.showError(
                              S.current.drafts_deleteFailed(e.toString()),
                            );
                          }
                        }
                      },
                child: isDeleting
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: FluxCircularProgress(size: 36, strokeWidth: 2),
                      )
                    : Text(dialogContext.l10n.common_delete),
              ),
            ],
          ),
        );
      },
    );

    if (confirm == true && mounted) {
      ref.invalidate(draftsProvider);
      ToastService.showSuccess(S.current.drafts_deleted);
    }
  }
}

/// 草稿卡片
class _DraftCard extends StatelessWidget {
  final Draft draft;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onDelete;

  const _DraftCard({
    required this.draft,
    this.selected = false,
    required this.onTap,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final data = draft.data;

    // 确定草稿类型
    String typeLabel;
    AppIconSpec typeIcon;

    if (draft.isNewTopicDraft) {
      typeLabel = context.l10n.drafts_newTopic;
      typeIcon = AppIcons.plusCircle;
    } else if (Draft.isNewPrivateMessageKey(draft.draftKey)) {
      typeLabel = context.l10n.drafts_privateMessage;
      typeIcon = AppIcons.mail;
    } else if (draft.draftKey.startsWith('topic_')) {
      // 区分回复话题和回复帖子
      if (data.replyToPostNumber != null && data.replyToPostNumber! > 0) {
        typeLabel = context.l10n.drafts_replyToPost(data.replyToPostNumber!);
      } else {
        typeLabel = context.l10n.common_reply;
      }
      typeIcon = AppIcons.reply;
    } else {
      typeLabel = context.l10n.drafts_draft;
      typeIcon = AppIcons.draft;
    }

    // 使用 displayTitle 获取标题
    final title = draft.displayTitle;
    final content = data.reply;

    return FluxCard(
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      // 双栏下标记"正在右栏处理的这条"。只有选中/未选中两档。
      color: selected ? theme.colorScheme.surfaceContainerHighest : null,
      child: FluxPressable(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // 类型标签、时间和删除按钮
              Row(
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 4,
                    ),
                    decoration: ShapeDecoration(
                      color: theme.colorScheme.primaryContainer,
                      shape: RoundedSuperellipseBorder(
                        borderRadius: context.shapes.borderRadius(6),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppIcon(
                          typeIcon,
                          size: 14,
                          color: theme.colorScheme.onPrimaryContainer,
                        ),
                        const SizedBox(width: 4),
                        Text(
                          typeLabel,
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: theme.colorScheme.onPrimaryContainer,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 8),
                  // 更新时间
                  if (draft.updatedAt != null)
                    RelativeTimeText(
                      dateTime: draft.updatedAt,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  const Spacer(),
                  FluxIconButton(
                    icon: AppIcon(
                      AppIcons.trash,
                      size: 20,
                      color: theme.colorScheme.error,
                    ),
                    onPressed: onDelete,
                    density: FluxDensity.compact,
                    label: context.l10n.drafts_deleteDraft,
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // 标题
              EmojiText(
                title,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w500,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),

              // 内容预览
              if (content != null && content.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text(
                  content,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 草稿列表骨架屏
class _DraftsListSkeleton extends StatelessWidget {
  const _DraftsListSkeleton({required this.topInset});

  final double topInset;

  @override
  Widget build(BuildContext context) {
    return Skeleton(
      child: ListView.builder(
        padding: EdgeInsets.fromLTRB(12, 12 + topInset, 12, 12),
        itemCount: 5,
        itemBuilder: (context, index) => const _DraftCardSkeleton(),
      ),
    );
  }
}

/// 单个草稿卡片骨架屏
class _DraftCardSkeleton extends StatelessWidget {
  const _DraftCardSkeleton();

  @override
  Widget build(BuildContext context) {
    return FluxCard(
      margin: const EdgeInsets.only(bottom: 8),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 类型标签和时间
            Row(
              children: [
                SkeletonBox(width: 60, height: 22, borderRadius: 6),
                const SizedBox(width: 8),
                SkeletonBox(width: 50, height: 14),
                const Spacer(),
                SkeletonBox(width: 24, height: 24, borderRadius: 12),
              ],
            ),
            const SizedBox(height: 12),
            // 标题
            SkeletonBox(width: double.infinity, height: 18),
            const SizedBox(height: 8),
            // 内容预览
            SkeletonBox(width: double.infinity, height: 14),
            const SizedBox(height: 4),
            SkeletonBox(width: 200, height: 14),
          ],
        ),
      ),
    );
  }
}
