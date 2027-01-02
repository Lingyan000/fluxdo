import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../../services/app_error_handler.dart';
import '../../services/notion/notion_bookmark_auto_sync.dart';

import 'package:flutter/services.dart';

import '../../utils/idle_task.dart';
import '../../widgets/browser/browser_entry_scope.dart';

import 'package:app_icons/app_icons.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:scroll_to_index/scroll_to_index.dart';
import 'package:share_plus/share_plus.dart';

import '../../l10n/s.dart';
import '../../utils/frame_jank_monitor.dart';
import '../../utils/html_text_mapper.dart';
import '../../utils/html_to_markdown.dart';
import '../../utils/code_selection_context.dart';
import '../../utils/link_launcher.dart';
import '../../utils/quote_builder.dart';

import 'package:fluxdo_render/fluxdo_render.dart'
    show SelectionCoordinator, SelectionViewportInsetsScope, TocEntry;
import 'package:uuid/uuid.dart';

import 'dart:async';
import 'dart:ui' as ui;
import 'dart:math' as math;

import '../../models/draft.dart';
import '../../models/nested_topic.dart';
import '../../models/nested_reading_position.dart';
import '../../providers/nested_reading_provider.dart';
import '../../models/topic.dart';
import '../../models/pending_post.dart';
import '../../utils/blocked_user_filter.dart';
import '../../utils/responsive.dart';
import '../../providers/app_state_refresher.dart';
import '../login_page.dart';
import '../topic_reader_page/topic_reader_page.dart';
import '../../utils/share_utils.dart';
import '../../widgets/common/hero_image.dart';
import '../../widgets/common/predictive_back_overlay_handler.dart';
import '../../widgets/layout/pane_projection_back_scope.dart';
import '../../providers/preferences_provider.dart';
import '../../providers/theme_provider.dart';
import '../reading_settings_page.dart';
import '../../providers/selected_topic_provider.dart';
import '../../providers/discourse_providers.dart';
import '../../providers/message_bus_providers.dart';
import '../../providers/pinned_categories_provider.dart';
import '../../services/discourse/discourse_service.dart';
import '../../services/drafts_signal.dart';
import '../../providers/draft_store_provider.dart';
import '../../widgets/post/inline_posts_scope.dart';
import '../../widgets/post/quote_navigation_scope.dart';
import '../../widgets/post/reply_submission.dart';
import '../../utils/markdown_block_format.dart';
import '../../services/preloaded_data_service.dart';
import '../../services/screen_track.dart';
import '../../services/toast_service.dart';
import '../../services/log/log_writer.dart';
import '../../services/log/bookmark_edit_trace.dart';
import '../../services/navigation/app_route_observer.dart';
import '../../utils/hero_visibility_controller.dart';
import '../../widgets/content/lazy_load_scope.dart';
import '../../widgets/content/calendar/calendar_post_scope.dart';
import '../../widgets/post/post_item_skeleton.dart';
import '../../widgets/post/post_item/widgets/post_flag_sheet.dart';
import '../../widgets/post/post_replies_sheet.dart';
import '../../widgets/post/post_revision/revision_modal.dart';
import '../../widgets/post/reply_sheet.dart';
import '../../widgets/topic/topic_notification_button.dart';

import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../widgets/common/compact_title_transition.dart';
import '../../widgets/common/emoji_text.dart';
import '../../widgets/common/error_view.dart';
import '../../widgets/common/theme_scene_background.dart';
import '../../providers/nested_topic_provider.dart';
import 'controllers/topic_detail_controller.dart';
import 'controllers/topic_toc_controller.dart';
import 'controllers/topic_position_info.dart';
import 'controllers/topic_reply_session.dart';
import 'controllers/topic_jump_history.dart';
import 'widgets/nested_post_list.dart';
import 'widgets/private_message_participants.dart';
import 'widgets/topic_detail_overlay.dart';
import 'widgets/topic_bottom_bar.dart';
import 'widgets/topic_bottom_menu_layer.dart';
import 'widgets/topic_filter_controls.dart';
import 'widgets/topic_reading_rail.dart';
import 'widgets/topic_return_button.dart';
import 'widgets/topic_quick_reply.dart';
import 'widgets/topic_docked_composer.dart';
import 'widgets/topic_timeline.dart';
import 'widgets/topic_post_list.dart';
import 'widgets/topic_toc_panel.dart';
import 'widgets/topic_detail_header.dart';
import '../../widgets/layout/master_detail_layout.dart';
import '../../widgets/share/share_image_preview.dart';
import '../../widgets/share/share_post_selection.dart';
import '../../widgets/share/export_sheet.dart';
import '../../widgets/bookmark/bookmark_edit_sheet_launcher.dart';
import '../../widgets/bookmark/mobile_topic_workspace_app_bar.dart';
import '../../widgets/search/inline_search_bar.dart';
import '../../widgets/search/topic_search_view.dart';
import '../../providers/read_later_provider.dart';
import '../../models/read_later_item.dart';
import '../../widgets/read_later/read_later_actions.dart';
import '../../providers/topic_search_provider.dart';
import '../../providers/topic_toc_provider.dart';
import '../edit_topic_page.dart';
import 'topic_bookmark_edit_target.dart';
import 'topic_more_menu_actions.dart';
import 'widgets/ai_chat_page.dart';
import 'widgets/ai_chat_guide.dart';
import '../../utils/dialog_utils.dart';
import '../../widgets/common/app_bottom_sheet.dart';
import '../../utils/platform_utils.dart';
import '../../models/shortcut_binding.dart';
import '../../providers/shortcut_provider.dart';
import '../../widgets/desktop_refresh_indicator.dart';
import '../../widgets/content/image_refresh_scope.dart';
import '../../widgets/topic/assign_sheet.dart';
import '../../theme/app_colors.dart';

part 'actions/_scroll_actions.dart';
part 'actions/_jump_history_actions.dart';
part 'actions/_user_actions.dart';
part 'actions/_filter_actions.dart';

/// 话题详情页面
class TopicDetailPage extends ConsumerStatefulWidget {
  // 按窗口登记实例。详情可能嵌在标签或双栏中，单看根路由或缓存无法判断可见性。
  static final _mountedPages = Provider((ref) => <_TopicDetailPageState>{});

  /// 仅让前台话题接管续读，保留当前实例的滚动位置和跳转历史。
  static bool resumeIfCurrent(
    NavigatorState root, {
    required int topicId,
    int? postNumber,
  }) {
    final container = ProviderScope.containerOf(root.context, listen: false);
    for (final page in container.read(_mountedPages)) {
      if (!page._isCurrentDetail(root, topicId)) continue;
      page._resumeReading(postNumber);
      return true;
    }
    return false;
  }

  final int topicId;
  final String? initialTitle;
  final int? scrollToPostNumber; // 外部控制的跳转位置（如从通知跳转到指定楼层）
  final bool embeddedMode; // 嵌入模式（双栏布局中使用，不显示返回按钮）
  final bool parentActive; // 父容器是否可见（IndexedStack/双栏切 tab 时用）
  final bool autoSwitchToMasterDetail; // 仅在从首页进入时允许自动切换
  final bool restoreExistingPaneStack; // 宽屏缩窄产生的临时路由，恢复时保留原栈
  final VoidCallback? restoreParentPaneStack; // 恢复前先还原下层临时路由的平行视界栈
  final bool autoOpenReply; // 自动打开回复框（从草稿进入时使用）

  /// 自动回复意图**已消费**：调用方应把它从状态源头清掉。
  ///
  /// [_autoOpenReplyHandled] 只是 State 字段，面板一重建就重置，拦不住
  /// 重复弹出（实测发完私信回复框又弹一次）。
  final VoidCallback? onAutoReplyConsumed;
  final int? autoReplyToPostNumber; // 自动回复的帖子编号（从草稿进入时使用）
  final String? instanceId; // 外部指定的 provider 实例 ID（布局切换时复用）
  final bool autoOpenAiChat; // 自动打开 AI 聊天面板
  final String? initialSessionId; // AI 聊天初始会话 ID
  final String? highlightBoostUsername; // 高亮指定用户的 boost（从 boost 通知跳转时使用）
  final int? initialBookmarkId;
  final String? initialBookmarkName;
  final DateTime? initialBookmarkReminderAt;
  final String? initialBookmarkableType;

  /// 从「编辑通知」跳转时,带上目标帖子的编号 + revision number,
  /// 加载完成并滚动到位后自动弹出历史 modal 到对应版本。
  final int? initialRevisionPostNumber;
  final int? initialRevisionNumber;
  final VoidCallback? onEmbeddedBack;
  final VoidCallback? onEmbeddedClose;
  final int? embeddedTabCount;
  final VoidCallback? onEmbeddedShowTabs;
  final bool hideInlineHeaderTitle;

  /// 平行视界导航栈：内部链接点击或全屏路由恢复时使用的目标 provider。
  /// 默认 [selectedTopicProvider]（首页话题列表）；私信详情面板传
  /// [selectedMessageProvider]，保证两套历史互不干扰。
  final SelectedTopicProvider? stackProvider;

  /// master 面板显示"上一层预览"时传 true：这层内容不是当前可交互的
  /// 栈顶，内部链接点击应该"替换右侧正显示的那层"（截断栈顶后压入），
  /// 而不是在已经很深的栈上继续叠层——见
  /// [EmbeddedStackScope.truncateOnPush] 的注释。
  final bool truncateOnPush;

  const TopicDetailPage({
    super.key,
    required this.topicId,
    this.initialTitle,
    this.scrollToPostNumber,
    this.embeddedMode = false,
    this.truncateOnPush = false,
    this.parentActive = true,
    this.autoSwitchToMasterDetail = false,
    this.restoreExistingPaneStack = false,
    this.restoreParentPaneStack,
    this.autoOpenReply = false,
    this.onAutoReplyConsumed,
    this.autoReplyToPostNumber,
    this.instanceId,
    this.stackProvider,
    this.autoOpenAiChat = false,
    this.initialSessionId,
    this.highlightBoostUsername,
    this.initialBookmarkId,
    this.initialBookmarkName,
    this.initialBookmarkReminderAt,
    this.initialBookmarkableType,
    this.initialRevisionPostNumber,
    this.initialRevisionNumber,
    this.onEmbeddedBack,
    this.onEmbeddedClose,
    this.embeddedTabCount,
    this.onEmbeddedShowTabs,
    this.hideInlineHeaderTitle = false,
  });

  @override
  ConsumerState<TopicDetailPage> createState() => _TopicDetailPageState();
}

enum _TopicTitlePosition { visible, partial, hidden }

class _TopicDetailPageState extends ConsumerState<TopicDetailPage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin, RouteAware {
  late final _mountedPages = ref.read(TopicDetailPage._mountedPages);
  late ProviderContainer _providerContainer;
  final _imageRefreshRevision = ValueNotifier<int>(0);
  final _shareSelection = SharePostSelection();
  bool _selectingForShare = false;

  /// 唯一实例 ID，确保每次打开页面都创建新的 provider 实例
  /// 支持外部传入以在布局切换时复用同一个 provider
  late final String _instanceId = widget.instanceId ?? const Uuid().v4();

  /// 帖子内联展开(父帖/回复)的快照,按实例 id 登记:布局切换重建本页时
  /// 续用,关掉页面后释放
  late final InlinePostsStore _inlinePostsStore;

  late final int? _providerPostNumber;

  /// Provider 参数只携带首次构建所需的定位信息，运行时浏览位置由 controller 单独维护。
  TopicDetailParams get _params => TopicDetailParams(
    widget.topicId,
    postNumber: _providerPostNumber,
    instanceId: _instanceId,
  );

  // Controller
  late final TopicDetailController _controller;
  late final TopicTocController _tocController;
  final TopicJumpHistory _jumpHistory = TopicJumpHistory();
  Completer<bool>? _nestedJumpCompletion;
  double? _lastObservedScrollPixels;

  late final Widget _returnButton = TopicReturnButton(
    history: _jumpHistory,
    onReturn: () => unawaited(_returnToReadingPosition()),
    onClear: _clearJumpHistory,
  );

  late final Widget _railReturnButton = TopicReturnButton(
    history: _jumpHistory,
    style: TopicReturnButtonStyle.rail,
    onReturn: () => unawaited(_returnToReadingPosition()),
    onClear: _clearJumpHistory,
  );

  /// 任意楼层的日期与摘要(底栏拖动气泡、时间线共用)
  late final TopicPositionInfoSource _positionInfo;

  /// 话题页唯一的回复会话(底栏快捷回复);宽屏阅读栏形态仍走完整编辑器
  late final TopicReplySession _replySession;

  /// 最近一次构建时是否为宽屏阅读栏形态
  bool _railMode = false;

  /// 底栏回复入口胶囊:快捷回复面板与完整编辑器的变形起点
  final GlobalKey _replyEntryKey = GlobalKey();

  /// 底栏原地展开的宫格菜单会话与右侧锚点
  final TopicBottomMenuSession _bottomMenuSession = TopicBottomMenuSession();
  final GlobalKey _bottomMenuSourceKey = GlobalKey();

  /// 宽屏停靠编辑器(阅读栏形态下的回复编辑器,非模态)
  late final TopicDockedComposerController _dockedComposer =
      TopicDockedComposerController(confirmSwitch: _confirmReplyTargetSwitch)
        ..addListener(_syncDockedInset);

  /// 停靠编辑器占用的高度:帖子列表末尾按它补留白,编辑器开着也能读到最后
  final ValueNotifier<double> _dockedInset = ValueNotifier<double>(0);
  double _pageHeight = 0;

  void _syncDockedInset() {
    final c = _dockedComposer;
    _dockedInset.value = !c.isOpen
        ? 0
        : c.minimized
        ? 48
        : (c.height ??
                  _pageHeight *
                      TopicDockedComposerController.defaultHeightFactor)
              .clamp(
                TopicDockedComposerController.minHeight,
                _pageHeight * TopicDockedComposerController.maxHeightFactor,
              );
  }

  /// 宽屏阅读栏形态下回复走停靠编辑器
  bool get _dockedComposerEnabled {
    if (!_usesDockedComposer(_railMode)) return false;
    if (ref.read(currentUserProvider).value == null) return false;
    final detail = ref.read(topicDetailProvider(_params)).value;
    return detail != null && detail.canCreatePost;
  }

  /// 本话题未发出的回复草稿摘要(底栏回复入口展示),null = 无草稿
  final ValueNotifier<String?> _replyDraftPreview = ValueNotifier<String?>(
    null,
  );
  int _replyDraftReadSeq = 0;
  late final ScreenTrack _screenTrack;

  // UI State
  final GlobalKey _headerKey = GlobalKey();
  bool _isCheckTitleVisibilityScheduled = false;
  bool _isRefreshing = false;
  bool _isBookmarking = false;
  ModalRoute<bool>? _membersRoute;
  int? _removedPrivateMessageId;
  bool _isTogglingArchiveMessage = false;

  /// 本地屏蔽名单过滤缓存：provider 状态与名单实例都未变时复用同一份
  /// 过滤结果，保证同一帧内多处读取拿到 identical 的 posts 列表
  TopicDetail? _blockedFilterInput;
  Set<String>? _blockedFilterBlocked;
  TopicDetail? _blockedFilterOutput;

  // 一次更新同时决定背景和标题，滚动中只有跨过两条边界才通知顶栏。
  late final _titlePosition = ValueNotifier(
    (widget.scrollToPostNumber ?? 1) <= 1
        ? _TopicTitlePosition.visible
        : _TopicTitlePosition.hidden,
  );

  /// 展开头部是否可见（用 ValueNotifier 隔离 UI 更新）
  final ValueNotifier<bool> _isOverlayVisibleNotifier = ValueNotifier<bool>(
    false,
  );
  bool _isSwitchingMode = false; // 切换热门回复模式
  bool _isNestedView = false; // 嵌套视图模式
  final _nestedPostListController = NestedPostListController();
  bool _defaultNestedViewApplied = false; // 默认嵌套视图配置是否已应用（依赖 detail 加载后判定）
  int? _nestedTargetPostNumber; // 树形 context 定位的目标楼层（通知等带楼层进入）
  int _nestedRelocateToken = 0; // 同目标重跳令牌:递增触发 NestedPostList 重新滚动定位+高亮重播
  bool _nestedAutoEnabled = false; // 树形视图是否为默认配置自动开启（失败时静默回落平铺）
  late NestedReadingStore _nestedReadingStore;
  late NestedReadingSession _nestedReadingSession;
  NestedReadingPosition? _nestedResumePosition;
  NestedReadingPosition? _nestedRestorePosition;
  List<int>? _nestedFullTargetPath;
  NestedReadingPosition? get _nestedBrowsePosition =>
      _nestedReadingSession.browsePosition;
  set _nestedBrowsePosition(NestedReadingPosition? value) =>
      _nestedReadingSession.browsePosition = value;
  int? _nestedFullTarget;
  bool _hadNestedSession = false;
  bool _nestedFallbackNotified = false; // 回落提示只弹一次
  // 搜索相关
  final TextEditingController _searchController = TextEditingController();
  late final FocusNode _searchFocusNode;
  late final AnimationController _expandController;
  late final Animation<Offset> _animation;
  Set<int> _lastReadPostNumbers = {};

  /// 滚动中推迟的 msgbus 帖子更新(滚停后回放,防滚动路径上方高度跳变)
  final List<PostUpdate> _deferredPostUpdates = [];
  bool? _lastCanShowDetailPane;
  bool _isAutoSwitching = false;
  bool _autoOpenReplyHandled = false; // 是否已处理自动打开回复框
  bool _autoOpenRevisionHandled = false; // 是否已处理自动打开编辑历史 modal
  bool _autoOpenAiChatHandled = false; // 是否已处理自动打开 AI 聊天
  late final TopicSearchNotifier _topicSearchNotifier;
  // AI 滑动入口相关
  late final PageController _pageController;
  final ValueNotifier<int> _currentPageNotifier = ValueNotifier<int>(0);
  late final PredictiveBackOverlayHandler _aiPageBackHandler;
  bool _aiGuideChecked = false;
  late final ShortcutScopeBinding _shortcutScopeBinding = ShortcutScopeBinding(
    ref: ref,
    scope: widget.embeddedMode ? ShortcutScope.detail : ShortcutScope.context,
    // 嵌入面板挂在 IndexedStack 常驻 tab 里(首页/私信/草稿…各自的
    // detail),切走 tab 后 State 仍存活、注册仍在——不按宿主活跃状态
    // 失效的话,先注册的那个 tab 会一直霸占 detail scope,其他 tab 的
    // ESC/快捷键全部被截胡(实测:私信 ESC 失效,被首页详情吃掉)。
    enabled: () => !widget.embeddedMode || widget.parentActive,
  );
  late int? _fallbackBookmarkId = widget.initialBookmarkId;
  late String? _fallbackBookmarkName = widget.initialBookmarkName;
  late DateTime? _fallbackBookmarkReminderAt = widget.initialBookmarkReminderAt;
  late String? _fallbackBookmarkableType = widget.initialBookmarkableType;
  // 用户在本页内编辑/删除过书签后置为 true：阻止 didUpdateWidget 把父级
  // 传入的旧 initialBookmark* 写回 fallback，避免已删除的书签被"复活"。
  bool _userMutatedFallback = false;
  ModalRoute<dynamic>? _route;
  bool _isRouteVisible = true;

  /// 进入转场是否已完成。转场期间物化真实帖子列表(缓存命中时首屏多个
  /// PostItem 的构建 + 中文排版)会把大 build 帧砸在动画中间 —— 换什么
  /// 转场曲线都掉帧。未完成前一律先渲染骨架(与首次加载视觉一致),
  /// completed 后下一帧再物化,把成本挪出动画窗口。无转场进入(动画
  /// 初始即 completed)时保持 true,零影响。
  bool _routeTransitionDone = true;
  bool _isParentActive = true;
  bool _isAppForeground = true;
  bool _isRoutePopped = false;
  bool _isScreenTrackRunning = false;

  /// 初始定位期间被抑制的 eyeline 上报楼层（定位完成后回放）
  int? _suppressedEyelinePostNumber;

  /// 是否已向 topicChannelProvider 同步过首屏位点（缓存命中兜底用）
  bool _topicChannelSynced = false;

  late final ({int id, String username})? _visitAccount;
  bool _visitRecorded = false;
  void Function(int)? _saveVisitPosition;

  bool get _visitVisible =>
      _isRouteVisible && _isParentActive && _isAppForeground && !_isRoutePopped;

  // 只记录实际显示的正文，预览、后台标签和未完成的转场不算浏览。
  void _recordVisit(TopicDetail detail) {
    if (_visitRecorded ||
        !_visitVisible ||
        _visitAccount == null ||
        widget.topicId != detail.id ||
        ref.read(browsingAccount) != _visitAccount) {
      return;
    }
    _visitRecorded = true;
    _saveVisitPosition = ref
        .read(recentlyViewedTopicsProvider.notifier)
        .record(detail, postNumber: _resolvedViewportPostNumber);
  }

  // 离开或切后台时才保存最终楼层，避免滚动过程中反复写盘。
  void _rememberVisitPosition() {
    final save = _saveVisitPosition;
    final position = _resolvedViewportPostNumber;
    if (save != null && position != null) {
      scheduleMicrotask(() => save(position));
    }
  }

  bool get _usesEmbeddedMobileWorkspaceChrome {
    return widget.embeddedMode &&
        PlatformUtils.isMobile &&
        widget.onEmbeddedBack != null &&
        widget.onEmbeddedClose != null &&
        widget.embeddedTabCount != null &&
        widget.onEmbeddedShowTabs != null;
  }

  int? get _resolvedViewportPostNumber =>
      _controller.viewportPostNumber ?? widget.scrollToPostNumber;

  int? get _resolvedShortcutPostNumber =>
      _controller.effectivePostNumberForActions ?? _resolvedViewportPostNumber;

  bool _isCurrentDetail(NavigatorState root, int topicId) {
    if (!mounted ||
        widget.topicId != topicId ||
        !_isParentActive ||
        widget.truncateOnPush ||
        _isRoutePopped) {
      return false;
    }
    // 内层导航的栈顶仍可能被根导航上的其他页面覆盖。
    var route = _route;
    while (route != null && route.isCurrent) {
      final navigator = route.navigator;
      if (navigator == root) return true;
      if (navigator == null || !navigator.mounted) return false;
      route = ModalRoute.of(navigator.context);
    }
    return false;
  }

  void _resumeReading(int? postNumber) {
    _bottomMenuSession.close();
    if (_currentPageNotifier.value != 0 && _pageController.hasClients) {
      _returnFromAiPage();
    }
    if (postNumber == null || postNumber <= 0) return;
    final current = _isNestedView
        ? _nestedReadingSession.position?.postNumber ?? _nestedTargetPostNumber
        : _resolvedViewportPostNumber;
    if (current == postNumber ||
        (!_isNestedView &&
            _controller.visiblePostNumbers.contains(postNumber))) {
      return;
    }
    unawaited(_handleExternalScrollTargetUpdate(postNumber));
  }

  @override
  void initState() {
    super.initState();
    _mountedPages.add(this);
    _inlinePostsStore = InlinePostsStore.acquire(_instanceId);
    WidgetsBinding.instance.addObserver(this);
    _isParentActive = widget.parentActive;
    _providerPostNumber = widget.scrollToPostNumber;
    _nestedReadingStore = ref.read(nestedReadingStoreProvider);
    _hadNestedSession =
        _nestedReadingStore.existingSession(_instanceId) != null;
    _nestedReadingSession = _nestedReadingStore.session(_instanceId);
    if (!_hadNestedSession) {
      _nestedReadingSession.sort = _nestedReadingStore.sort;
    }
    _nestedResumePosition = _nestedReadingStore.position(widget.topicId);
    if (_hadNestedSession) {
      _nestedRestorePosition = _nestedReadingSession.position;
    }
    _isNestedView = _hadNestedSession
        ? _nestedReadingSession.enabled
        : ref.read(preferencesProvider).defaultNestedView;
    _nestedReadingSession.enabled = _isNestedView;
    _nestedAutoEnabled = _isNestedView;
    _nestedTargetPostNumber = _hadNestedSession
        ? _nestedReadingSession.contextTarget
        : (_isNestedView &&
                  widget.scrollToPostNumber != null &&
                  widget.scrollToPostNumber! > 1
              ? widget.scrollToPostNumber
              : null);
    _searchFocusNode = FocusNode(onKeyEvent: _handleSearchKeyEvent);

    _expandController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 300),
    );

    _animation =
        Tween<Offset>(begin: const Offset(0, -1), end: Offset.zero).animate(
          CurvedAnimation(
            parent: _expandController,
            curve: Curves.easeOutCubic,
          ),
        )..addStatusListener((status) {
          if (status == AnimationStatus.forward) {
            _isOverlayVisibleNotifier.value = true;
          } else if (status == AnimationStatus.dismissed) {
            _isOverlayVisibleNotifier.value = false;
          }
        });

    _visitAccount = ref.read(browsingAccount);
    final trackEnabled = _visitAccount != null;
    _topicSearchNotifier = ref.read(
      topicSearchProvider(widget.topicId).notifier,
    );

    _screenTrack = ScreenTrack(
      DiscourseService(),
      debugSourceId: _instanceId,
      onTimingsSent: (topicId, postNumbers, highestSeen) {
        debugPrint(
          '[TopicDetail] onTimingsSent callback triggered: topicId=$topicId, highestSeen=$highestSeen',
        );
        final container = _providerContainer;
        // 更新会话已读状态，触发 PostItem 消除未读圆点
        container
            .read(topicSessionProvider(topicId).notifier)
            .markAsRead(postNumbers);
        // 先只更新一份全局追踪状态。之前在每个分类列表的 updateSeen 内
        // 重复写一次，还会因为 ref.read(notifier) 初始化从未打开过的
        // provider，导致一次阅读上报并发加载全部置顶分类。
        scheduleIdleTask(() {
          if (!mounted) return;
          final tracked = container.read(topicTrackingStateProvider)[topicId];
          if (tracked != null) {
            container
                .read(topicTrackingStateProvider.notifier)
                .updateTopicRead(
                  topicId,
                  highestSeen,
                  tracked.highestPostNumber,
                );
          }

          // 只更新已经存在的列表 provider；未打开的分类没有 UI 状态需要
          // 同步，绝不能为了一次本地字段更新触发网络初始化。
          final pinnedIds = container.read(pinnedCategoriesProvider);
          final categoryIds = [null, ...pinnedIds];
          for (final categoryId in categoryIds) {
            final provider = topicListProvider(categoryId);
            if (!container.exists(provider)) continue;
            container
                .read(provider.notifier)
                .updateSeen(topicId, highestSeen, updateTracking: false);
          }
        });
      },
    );

    _controller = TopicDetailController(
      scrollController: AutoScrollController(),
      screenTrack: _screenTrack,
      trackEnabled: trackEnabled,
      initialPostNumber: widget.scrollToPostNumber,
      onScrolled: () {
        if (_controller.trackEnabled) {
          _screenTrack.scrolled();
        }
      },
      onUserScroll: _markUserScrolledForJumpHistory,
    );

    _controller.autoHideBottomBar = ref
        .read(preferencesProvider)
        .topicBarAutoHide;

    _positionInfo = TopicPositionInfoSource(
      topicId: widget.topicId,
      detailGetter: () {
        final detail = ref.read(topicDetailProvider(_params)).value;
        // 与列表渲染同口径(屏蔽用户过滤后),stream 索引才对得上
        return detail == null ? null : _filteredDetail(detail);
      },
      fetchExcerpts: DiscourseService().getPostExcerpts,
    );
    _replySession = TopicReplySession(
      topicId: widget.topicId,
      localStore: ref.read(localDraftStoreProvider),
      confirmSwitch: _confirmReplyTargetSwitch,
    );
    _replySession.activeNotifier.addListener(_onReplySessionActiveChanged);
    _bottomMenuSession.activeNotifier.addListener(_onBottomMenuActiveChanged);
    DraftsSignal.localRevision.addListener(_refreshReplyDraftPreview);
    _refreshReplyDraftPreview();

    // 话题目录(TOC):依赖 detailController 的段映射做标题级跳转
    _tocController = TopicTocController(detailController: _controller);
    _tocController.addListener(_syncTocVisible);
    _controller.viewportPostNumberNotifier.addListener(_syncTocVisible);

    _controller.scrollController.addListener(_onScroll);
    // 滚动停止 → 回放滚动期间推迟的 msgbus 帖子更新
    // (isScrollingNotifier 在 position attach 后才有,帧后挂)
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _attachScrollIdleFlush();
    });
    _pageController = PageController(initialPage: 0);
    _aiPageBackHandler = PredictiveBackOverlayHandler(
      order: 15,
      isEnabled: () =>
          mounted &&
          _currentPageNotifier.value != 0 &&
          _pageController.positions.length == 1 &&
          (ModalRoute.of(context)?.isCurrent ?? false),
      onStart: () {},
      onUpdate: (progress) {
        if (!mounted || _pageController.positions.length != 1) return;
        final pos = _pageController.position;
        final extent = pos.viewportDimension;
        if (extent <= 0) return;
        _pageController.jumpTo(extent * (1.0 - progress).clamp(0.0, 1.0));
      },
      onCancel: () {
        if (!mounted || _pageController.positions.length != 1) return;
        _pageController.animateToPage(
          1,
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOutCubic,
        );
      },
      onCommit: () {
        if (mounted && _pageController.positions.length == 1) {
          _returnFromAiPage();
        }
      },
    )..attach();

    // 桌面端：注册 J/K 帖子导航 + AI 面板切换
    if (PlatformUtils.isDesktop) {
      toggleAiPanelNotifier.addListener(_onToggleAiPanel);
      _schedulePostShortcutRegistration();
    }

    // 注册"按 heroTag 段级滚动"能力:图片查看器翻页时把源缩略图所在
    // 楼层滚进可视区,保证关闭时 Hero 能飞回原位(缩略图被列表回收时
    // 的粗定位,精确化由 HeroVisibilityController 二次 ensureVisible)
    _heroScrollResolver = _scrollToHeroTagSource;
    HeroVisibilityController.instance.sourceScrollResolver =
        _heroScrollResolver;
  }

  /// 本实例注册的 resolver(dispose 时按 identity 注销,避免叠栈的
  /// 详情页互相覆盖后误清)
  Future<void> Function(String heroTag)? _heroScrollResolver;

  /// 解析 heroTag(`post_<postId>_img_<idx>`)→ 滚动到对应楼层。
  Future<void> _scrollToHeroTagSource(String heroTag) async {
    if (!mounted) return;
    final match = RegExp(r'^post_(\d+)_img_\d+$').firstMatch(heroTag);
    if (match == null) return;
    final postId = int.tryParse(match.group(1)!);
    if (postId == null) return;

    // 树形视图:平铺流窗口未必含该帖,改为在嵌套树里查楼层号后走统一跳转
    if (_isNestedView) {
      final postNumber = _findPostNumberInNestedTree(postId);
      if (postNumber == null) return;
      await _jumpToPostInTopic(postNumber, recordHistory: false);
      await WidgetsBinding.instance.endOfFrame;
      await WidgetsBinding.instance.endOfFrame;
      return;
    }

    final detail = ref.read(topicDetailProvider(_params)).value;
    final posts = detail?.postStream.posts;
    if (posts == null) return;
    final post = posts.where((p) => p.id == postId).firstOrNull;
    if (post == null) return;

    await _controller.scrollToPost(post.postNumber, posts);
    // 等两帧:让目标段构建、其中的 HeroImage 完成注册,
    // 调用方随后二次 ensureVisible 精确到图片
    await WidgetsBinding.instance.endOfFrame;
    await WidgetsBinding.instance.endOfFrame;
  }

  /// 在嵌套树（根列表 / context 单链）里按 postId 查帖子。
  /// 懒加载的子节点挂在各卡片本地状态里、不在 provider 状态中,查不到属正常。
  Post? _findPostInNestedTree(int postId) {
    final state = ref.read(nestedTopicProvider(_activeNestedParams)).value;
    if (state == null) return null;

    Post? dfs(List<NestedNode> nodes) {
      for (final node in nodes) {
        if (node.post.id == postId) return node.post;
        final hit = dfs(node.children);
        if (hit != null) return hit;
      }
      return null;
    }

    final chain = state.contextChain;
    if (state.contextMode && chain != null) return dfs([chain]);
    return dfs(state.roots);
  }

  /// 在嵌套树里按 postId 查楼层号
  int? _findPostNumberInNestedTree(int postId) =>
      _findPostInNestedTree(postId)?.postNumber;

  bool _isAiSheetOpen = false;

  /// 已挂 idle-flush 监听的 ScrollPosition(attach/detach 时换绑)
  ScrollPosition? _idleFlushPosition;

  void _attachScrollIdleFlush() {
    final sc = _controller.scrollController;
    if (!sc.hasClients) {
      // position 尚未 attach(骨架屏期),下一帧再试
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _attachScrollIdleFlush();
      });
      return;
    }
    final position = sc.position;
    if (identical(_idleFlushPosition, position)) return;
    _idleFlushPosition?.isScrollingNotifier.removeListener(_onScrollIdle);
    _idleFlushPosition = position;
    position.isScrollingNotifier.addListener(_onScrollIdle);
  }

  void _onScrollIdle() {
    if (!mounted) return;
    final scrolling = _idleFlushPosition?.isScrollingNotifier.value ?? true;
    if (scrolling) return;
    if (_deferredPostUpdates.isEmpty) return;
    // 在滚动通知结束后的下一帧合并回放更新。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // 帧间隙内可能又开始滚动:保持冻结,等下一次滚停
      if (_idleFlushPosition?.isScrollingNotifier.value ?? true) return;
      if (_deferredPostUpdates.isEmpty) return;
      final notifier = ref.read(topicDetailProvider(_params).notifier);
      _flushDeferredPostUpdates(notifier);
    });
  }

  void _onToggleAiPanel() {
    if (!mounted) return;
    final swipeMode = ref.read(preferencesProvider).aiSwipeEntry;
    if (swipeMode) {
      // 滑动模式：PageView 切换
      final target = _currentPageNotifier.value == 0 ? 1 : 0;
      _pageController.animateToPage(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    } else {
      // 弹窗模式：切换开关
      if (_isAiSheetOpen) {
        Navigator.of(context).pop();
        _isAiSheetOpen = false;
      } else {
        final detail = ref.read(topicDetailProvider(_params)).value;
        if (detail == null) return;
        _isAiSheetOpen = true;
        _showAiAssistantSheet(detail);
      }
    }
  }

  void _registerPostShortcuts() {
    // 闭包内用 mounted 保护，防止 disposed 后被调用
    final shortcuts = <ShortcutAction, VoidCallback>{
      ShortcutAction.nextItem: () {
        if (mounted) _scrollToNextPost();
      },
      ShortcutAction.previousItem: () {
        if (mounted) _scrollToPreviousPost();
      },
      ShortcutAction.jumpToPost: () {
        if (mounted) _showJumpToPostDialog();
      },
      ShortcutAction.goToUnreadPost: () {
        if (mounted) unawaited(_jumpToUnreadPost());
      },
      ShortcutAction.replyTopic: () {
        if (mounted) unawaited(_handleReply(null));
      },
      ShortcutAction.shareTopic: () {
        if (mounted) _shareTopic();
      },
      ShortcutAction.bookmarkTopic: () {
        if (!mounted) return;
        final traceId = createBookmarkEditTraceId();
        writeBookmarkEditTrace(
          phase: 'shortcut_triggered',
          traceId: traceId,
          source: 'topic_detail_topic_shortcut',
          message: '详情页快捷键触发编辑书签',
          topicId: widget.topicId,
          selectedAction: 'bookmark',
        );
        _handleBookmark(
          ref.read(topicDetailProvider(_params).notifier),
          traceId: traceId,
          source: 'topic_detail_topic_shortcut',
        );
      },
      ShortcutAction.replyPost: () {
        if (!mounted) return;
        final replyTarget = _currentReplyTargetPost();
        unawaited(_handleReply(replyTarget));
      },
      ShortcutAction.quotePost: () {
        if (!mounted) return;
        final post = _currentShortcutPost();
        if (post == null) return;
        unawaited(_handleQuotePost(post));
      },
      ShortcutAction.likePost: () {
        if (!mounted) return;
        final post = _currentShortcutPost();
        if (post == null) return;
        unawaited(_togglePostLike(post));
      },
      ShortcutAction.sharePost: () {
        if (!mounted) return;
        final post = _currentShortcutPost();
        if (post == null) return;
        _sharePost(post);
      },
      ShortcutAction.bookmarkPost: () {
        if (!mounted) return;
        final post = _currentShortcutPost();
        if (post == null) return;
        unawaited(_handlePostBookmark(post));
      },
      ShortcutAction.editPost: () {
        if (!mounted) return;
        final post = _currentShortcutPost();
        if (post == null || !post.canEdit) return;
        unawaited(_handleEdit(post));
      },
      ShortcutAction.flagPost: () {
        if (!mounted) return;
        final post = _currentShortcutPost();
        if (post == null) return;
        _showFlagPostSheet(post);
      },
      ShortcutAction.deletePost: () {
        if (!mounted) return;
        final post = _currentShortcutPost();
        if (post == null || !post.canDelete || post.deletedAt != null) return;
        unawaited(_handleDeletePost(post));
      },
    };
    // Esc 优先退出页内搜索/AI，再按当前布局执行嵌入返回或路由返回。
    // （_handleCloseShortcut 的嵌入分支会调 onEmbeddedBack——压栈时退回
    // 上一层,基础层清空右栏回空态,与返回按钮一致。）
    //
    // 预览位例外:master 槽里的"上一层预览"(embeddedMode 且
    // onEmbeddedBack 为 null)不注册 closeOverlay——嵌入分支的关闭动作
    // 就是 onEmbeddedBack,为 null 时回调是空操作,却会在 detail scope
    // 合并时以更晚的注册序(本页滚动等事件会反复重注册)盖掉真正 detail
    // 面板的关闭回调,表现为 ESC 被吃掉但什么都不发生(时灵时不灵取决
    // 于两个面板谁后注册)。
    final registeredShortcuts = {
      ...shortcuts,
      if (!widget.embeddedMode || widget.onEmbeddedBack != null)
        ShortcutAction.closeOverlay: _handleCloseShortcut,
    };
    _shortcutScopeBinding.registerForRoute(_route, registeredShortcuts);
  }

  void _enterSearchMode() {
    // 搜索会替换整条顶栏，退出搜索时不应再恢复原来的详情浮层。
    if (_isOverlayVisibleNotifier.value) _expandController.reset();
    ref.read(topicSearchProvider(widget.topicId).notifier).enterSearchMode();
  }

  void _exitSearchMode() {
    _searchController.clear();
    ref.read(topicSearchProvider(widget.topicId).notifier).exitSearchMode();
  }

  void _handleSearchBack() {
    if (ref.read(topicSearchProvider(widget.topicId)).readingIndex == null) {
      _exitSearchMode();
      return;
    }
    if (_jumpHistory.hasPending) _cancelReadingJump();
    _topicSearchNotifier.enterSearchMode();
  }

  Future<void> _stepSearchResult({required bool forward}) async {
    final number = await _topicSearchNotifier.stepResult(forward: forward);
    if (mounted && number != null) {
      await _jumpToPostInTopic(number, coalesceExplore: true);
    }
  }

  void _returnFromAiPage() {
    _pageController.animateToPage(
      0,
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutCubic,
    );
  }

  void _handleCloseShortcut() {
    if (!mounted) return;
    // 回复编辑器优先:Esc 先收起它(未发内容留作草稿),不能直接退出话题页
    if (_replySession.active) {
      _replySession.close();
      return;
    }
    if (_bottomMenuSession.active) {
      _bottomMenuSession.close();
      return;
    }
    if (_dockedComposer.isOpen && !_dockedComposer.minimized) {
      _dockedComposer.toggleMinimized();
      return;
    }
    if (ref.read(topicSearchProvider(widget.topicId)).isSearchMode) {
      _handleSearchBack();
      return;
    }
    if (_selectingForShare) {
      _cancelShareSelection();
      return;
    }
    if (_currentPageNotifier.value != 0) {
      _returnFromAiPage();
      return;
    }
    if (_isOverlayVisibleNotifier.value) {
      _dismissExpandedHeader();
      return;
    }
    if (widget.embeddedMode) {
      // 嵌入模式统一走宿主传入的 onEmbeddedBack:压栈时 pop 一层,基础层
      // clear 清空右栏回空态(首页/私信/搜索/追觅四家现已统一为恒非
      // null)。不能落到 maybePop:嵌入面板不是独立路由,pop 的会是宿主
      // 页面(如整个书签页)。
      widget.onEmbeddedBack?.call();
      return;
    }
    Navigator.of(context).maybePop();
  }

  /// 刷新三个私信列表（收件箱 / 已发送 / 归档）：成员变动与归档都会挪动
  /// 私信在这三档里的归属。
  void _invalidatePrivateMessageLists() {
    ref.invalidate(pmInboxProvider);
    ref.invalidate(pmSentProvider);
    ref.invalidate(pmArchiveProvider);
  }

  /// 退出当前话题页（兼容嵌入式平行视界与普通路由两种形态）。
  ///
  /// 不能复用 Esc 语义：后者会在搜索或 AI 页中只退出子模式，
  /// 仍把这条话题留在屏幕上。
  void _leaveTopicPage() {
    if (!mounted) return;
    if (widget.embeddedMode) {
      widget.onEmbeddedBack?.call();
      return;
    }
    Navigator.of(context).maybePop();
  }

  void _closeRemovedPrivateMessage() {
    if (_removedPrivateMessageId == widget.topicId) return;
    _removedPrivateMessageId = widget.topicId;
    final members = _membersRoute;
    if (members != null && members.isActive) {
      final navigator = members.navigator!;
      // 远端移除成员时，名单上面可能还开着行尾菜单或确认框。
      navigator.popUntil((route) => route == members || route is! PopupRoute);
      navigator.removeRoute(members);
    }
    _invalidatePrivateMessageLists();
    _leaveTopicPage();
  }

  /// 当前话题被彻底销毁：提示并退出详情页
  ///
  /// 对齐网页版 onDestroyMessage 的 redirectTo("/")，但这里只退一层：
  /// 移动端把用户一脚踢回首页会丢掉整个导航栈（比如从搜索结果进来的），
  /// 返回上一层更符合预期。复用 [_leaveTopicPage] 是因为它已经
  /// 处理了嵌入式（平行视界）与普通路由两种形态。
  void _handleTopicDestroyed() {
    if (!mounted) return;
    if (_saveVisitPosition != null &&
        ref.read(browsingAccount) == _visitAccount) {
      ref.read(recentlyViewedTopicsProvider.notifier).remove(widget.topicId);
    }
    ToastService.showInfo(S.current.topicDetail_topicDestroyed);
    _leaveTopicPage();
  }

  KeyEventResult _handleSearchKeyEvent(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    _exitSearchMode();
    return KeyEventResult.handled;
  }

  void _schedulePostShortcutRegistration() {
    if (!PlatformUtils.isDesktop) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _registerPostShortcuts();
    });
  }

  @override
  void didUpdateWidget(covariant TopicDetailPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_userMutatedFallback &&
        (oldWidget.initialBookmarkId != widget.initialBookmarkId ||
            oldWidget.initialBookmarkName != widget.initialBookmarkName ||
            oldWidget.initialBookmarkReminderAt !=
                widget.initialBookmarkReminderAt ||
            oldWidget.initialBookmarkableType !=
                widget.initialBookmarkableType)) {
      _fallbackBookmarkId = widget.initialBookmarkId;
      _fallbackBookmarkName = widget.initialBookmarkName;
      _fallbackBookmarkReminderAt = widget.initialBookmarkReminderAt;
      _fallbackBookmarkableType = widget.initialBookmarkableType;
    }
    if (oldWidget.parentActive != widget.parentActive) {
      _isParentActive = widget.parentActive;
      _syncScreenTrackState(
        reason: _isParentActive ? 'parent_active' : 'parent_inactive',
      );
    }
    if (oldWidget.topicId == widget.topicId &&
        oldWidget.scrollToPostNumber != widget.scrollToPostNumber &&
        widget.scrollToPostNumber != null &&
        widget.scrollToPostNumber! > 0 &&
        // 自回流守卫:双栏包装层每次 build 都把 detailScrollPositionProvider
        // (本页 eyeline 自己上报的浏览位置)现读回传为 scrollToPostNumber,
        // 用于面板槽位搬动重建时恢复位置。State 存活期间收到与上报值相同
        // 的参数变化只是这条恢复通道的回声,不是外部跳转指令 —— 不挡住的
        // 话,boost 弹层等任何 push 引发的外层 rebuild 都会在初次加载后
        // 触发一次假跳转 + 高亮。真正的外部跳转(搜索结果/通知点进同话题
        // 其他楼层)目标必不等于当前上报位置,不受影响。
        widget.scrollToPostNumber !=
            ref.read(
              detailScrollPositionProvider((
                topicId: widget.topicId,
                instanceId: _instanceId,
              )),
            )) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        unawaited(
          _handleExternalScrollTargetUpdate(widget.scrollToPostNumber!),
        );
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _providerContainer = ProviderScope.containerOf(context, listen: false);
    final route = ModalRoute.of(context);
    if (route == _route || route == null) return;

    if (_route != null) {
      appRouteObserver.unsubscribe(this);
    }

    _route = route;
    appRouteObserver.subscribe(this, route);
    _isRouteVisible = route.isCurrent;
    final enterAnim = route.animation;
    if (enterAnim != null && !enterAnim.isCompleted) {
      _routeTransitionDone = false;
      enterAnim.addStatusListener(_onRouteEnterAnimStatus);
    }
    _schedulePostShortcutRegistration();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _syncScreenTrackState(reason: 'route_subscribed');
    });
  }

  void _onRouteEnterAnimStatus(AnimationStatus status) {
    if (status != AnimationStatus.completed) return;
    _route?.animation?.removeStatusListener(_onRouteEnterAnimStatus);
    if (!mounted) return;
    setState(() => _routeTransitionDone = true);
  }


  @override
  void dispose() {
    _rememberVisitPosition();
    _mountedPages.remove(this);
    InlinePostsStore.release(_instanceId);
    _idleFlushPosition?.isScrollingNotifier.removeListener(_onScrollIdle);
    _idleFlushPosition = null;
    // 按 identity 注销:叠栈的详情页可能已覆盖注册,只清自己那份
    if (identical(
      HeroVisibilityController.instance.sourceScrollResolver,
      _heroScrollResolver,
    )) {
      HeroVisibilityController.instance.sourceScrollResolver = null;
    }
    _route?.animation?.removeStatusListener(_onRouteEnterAnimStatus);
    if (_route != null) {
      appRouteObserver.unsubscribe(this);
    }
    WidgetsBinding.instance.removeObserver(this);
    _shareSelection.dispose();
    _imageRefreshRevision.dispose();
    _expandController.dispose();
    _titlePosition.dispose();
    _isOverlayVisibleNotifier.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _aiPageBackHandler.dispose();
    _pageController.dispose();
    _currentPageNotifier.dispose();
    _controller.scrollController.removeListener(_onScroll);
    _screenTrack.stop();
    unawaited(_nestedReadingStore.flush());
    _tocController.removeListener(_syncTocVisible);
    _controller.viewportPostNumberNotifier.removeListener(_syncTocVisible);
    _nestedJumpCompletion?.complete(false);
    _nestedJumpCompletion = null;
    _jumpHistory.dispose();
    _controller.dispose();
    _nestedPostListController.dispose();
    _tocController.dispose();
    _tocVisible.dispose();
    _positionInfo.dispose();
    DraftsSignal.localRevision.removeListener(_refreshReplyDraftPreview);
    _replySession.activeNotifier.removeListener(_onReplySessionActiveChanged);
    _replySession.dispose();
    _bottomMenuSession.activeNotifier.removeListener(
      _onBottomMenuActiveChanged,
    );
    _bottomMenuSession.dispose();
    _dockedComposer.dispose();
    _dockedInset.dispose();
    _replyDraftPreview.dispose();
    if (PlatformUtils.isDesktop) {
      toggleAiPanelNotifier.removeListener(_onToggleAiPanel);
      _shortcutScopeBinding.disposeDeferred();
    }
    // 延迟清理搜索状态，避免在 widget tree finalizing 期间修改 provider
    Future(_topicSearchNotifier.exitSearchMode);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final hasFocus = state == AppLifecycleState.resumed;
    if (_isAppForeground != hasFocus) {
      _isAppForeground = hasFocus;
      _syncScreenTrackState(
        reason: hasFocus ? 'app_resumed' : 'app_backgrounded',
      );
    }
    if (!hasFocus) {
      unawaited(_nestedReadingStore.flush());
    }
  }

  @override
  void didPush() {
    _isRoutePopped = false;
    _setRouteVisible(true, 'did_push');
    _schedulePostShortcutRegistration();
  }

  @override
  void didPopNext() {
    _setRouteVisible(true, 'did_pop_next');
    _schedulePostShortcutRegistration();
    // 叠栈的详情页 pop 后,恢复本页的 heroTag 滚动能力
    HeroVisibilityController.instance.sourceScrollResolver =
        _heroScrollResolver;
  }

  @override
  void didPushNext() {
    _setRouteVisible(false, 'did_push_next');
    // 兜底清自研选区(工具栏/托柄是顶层 OverlayEntry,新 push 的页面路由
    // 压不住它们)。常规弹层靠选区层失焦监听自清,这里防御非焦点路径。
    SelectionCoordinator.instance.clearActive();
  }

  @override
  void didPop() {
    _isRoutePopped = true;
    if (_isRouteVisible) {
      _setRouteVisible(false, 'did_pop');
    } else {
      _syncScreenTrackState(reason: 'did_pop');
    }
  }

  void _setRouteVisible(bool visible, String reason) {
    if (_isRouteVisible == visible) return;
    _isRouteVisible = visible;
    if (mounted && _isNestedView) setState(() {});
    _syncScreenTrackState(reason: reason);
  }

  void _syncScreenTrackState({required String reason}) {
    // 仅在真正离开话题（didPop / dispose）或退出登录时 stop()+flush()+reset()；
    // 被图片查看器/弹窗/子路由临时覆盖（didPushNext）、父级切换或切后台时只暂停计时，
    // 保留 _totalTimings 与 _readPosts，避免反复开关图片高频发送 POST /topics/timings。
    final shouldTrack = _controller.trackEnabled && !_isRoutePopped;
    final shouldFocus = _controller.trackEnabled && _visitVisible;
    if (!shouldFocus) _rememberVisitPosition();

    final runningChanged = shouldTrack != _isScreenTrackRunning;
    final focusChanged = _screenTrack.hasFocus != shouldFocus;
    if (!runningChanged && !focusChanged) return;

    if (shouldTrack) {
      if (!_isScreenTrackRunning) {
        _screenTrack.start(widget.topicId);
        // start() 会 reset _onscreen，用 controller 当前已知的可见与已读帖子恢复，
        // 避免把已读楼层误判为未读并触发 rush 立即上报。
        if (_controller.visiblePostNumbers.isNotEmpty) {
          final readOnscreen = _controller.visiblePostNumbers.intersection(
            _controller.readPostNumbers,
          );
          _screenTrack.setOnscreen(
            _controller.visiblePostNumbers,
            readOnscreen: readOnscreen,
          );
          _screenTrack.scrolled();
        }
      }
      _screenTrack.setHasFocus(shouldFocus);
    } else {
      _screenTrack.stop();
    }
    _isScreenTrackRunning = shouldTrack;

    final message = runningChanged
        ? (shouldTrack ? 'ScreenTrack 启动' : 'ScreenTrack 停止')
        : (shouldFocus ? 'ScreenTrack 恢复' : 'ScreenTrack 暂停');

    LogWriter.instance.write({
      'timestamp': DateTime.now().toIso8601String(),
      'level': 'info',
      'type': 'lifecycle',
      'event': 'screen_track_state',
      'message': message,
      'topicId': widget.topicId,
      'screenTrackSourceId': _instanceId,
      'routeVisible': _isRouteVisible,
      'parentActive': _isParentActive,
      'appForeground': _isAppForeground,
      'hasFocus': shouldFocus,
      'reason': reason,
    });
  }

  void _scheduleCheckTitleVisibility() {
    if (_isCheckTitleVisibilityScheduled || !mounted) return;
    _isCheckTitleVisibilityScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _isCheckTitleVisibilityScheduled = false;
      if (mounted) {
        _checkTitleVisibility();
      }
    });
  }

  // Scaffold 已从正文的 MediaQuery 扣除顶部安全区，栏后补画仍需完整栏高。
  double get _appBarExtent =>
      FluxPageBar.standardHeight + MediaQuery.paddingOf(context).top;

  // 正文视口从顶栏下沿开始。栏后补画不改变布局，窗口装饰和分栏也不参与滚动。
  double? _topInReadingViewport(RenderBox box) {
    if (!box.attached || !box.hasSize) return null;
    final viewport = RenderAbstractViewport.maybeOf(box);
    if (viewport == null) return null;
    final top = box.localToGlobal(Offset.zero, ancestor: viewport).dy;
    return top.isFinite ? top : null;
  }

  void _checkTitleVisibility() {
    final scroll = _controller.scrollController;
    if (!scroll.hasClients || !scroll.position.hasContentDimensions) return;
    final position = scroll.position;
    // 短话题触底后，标题仍会随回弹越过栏底。只扣除底部越界量，保留负锚点和顶部下拉。
    final pixels = math.min(position.pixels, position.maxScrollExtent);
    final box = _headerKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null) {
      // 列表以进入楼层为锚，顶部偏移可能为负。首楼缺失时由顶栏直接显示标题。
      _titlePosition.value =
          pixels <= position.minScrollExtent + _appBarExtent
          ? _TopicTitlePosition.visible
          : _TopicTitlePosition.hidden;
      return;
    }
    final rawTop = _topInReadingViewport(box);
    if (rawTop == null) return;
    final top = rawTop + (position.pixels - pixels);
    _titlePosition.value = top >= 0
        ? _TopicTitlePosition.visible
        : top + box.size.height > 0
        ? _TopicTitlePosition.partial
        : _TopicTitlePosition.hidden;
  }

  void _toggleExpandedHeader() {
    if (_expandController.isDismissed) {
      _expandController.forward();
    } else {
      _dismissExpandedHeader();
    }
  }

  void _dismissExpandedHeader() {
    if (_expandController.isForwardOrCompleted) {
      _expandController.reverse();
    }
  }

  void _maybeSwitchToMasterDetail(bool canShowDetailPane) {
    if (widget.embeddedMode) {
      _lastCanShowDetailPane = canShowDetailPane;
      return;
    }

    if (!widget.autoSwitchToMasterDetail) {
      _lastCanShowDetailPane = canShowDetailPane;
      return;
    }

    if (_isAutoSwitching) return;

    // 当前页面不在栈顶时（有其他页面覆盖），不更新状态也不触发导航
    // 这样返回后能正确检测到布局变化并执行切换
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return;

    final previous = _lastCanShowDetailPane;
    _lastCanShowDetailPane = canShowDetailPane;

    if (previous == null) {
      if (canShowDetailPane) {
        _switchToMasterDetail();
      }
      return;
    }
    if (previous == canShowDetailPane) return;
    if (!previous && canShowDetailPane) {
      _switchToMasterDetail();
    }
  }

  void _switchToMasterDetail() {
    _isAutoSwitching = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final navigator = Navigator.of(context);
      if (!navigator.canPop()) {
        _isAutoSwitching = false;
        return;
      }

      final stackProvider = widget.stackProvider ?? selectedTopicProvider;
      final stackNotifier = ref.read(stackProvider.notifier);
      _syncTopicToPaneStack(stackNotifier);
      navigator.pop();
    });
  }

  void _syncTopicToPaneStack(SelectedTopicNotifier stackNotifier) {
    final currentPostNumber = _resolvedViewportPostNumber;
    // 切换瞬间现读即可,不需要 build 期持有 detail(顶层已不再
    // watch 完整 detail,见 build 内注释)
    final title =
        ref.read(topicDetailProvider(_params)).value?.title ??
        widget.initialTitle;
    if (widget.restoreParentPaneStack != null) {
      widget.restoreParentPaneStack!();
      stackNotifier.push(
        topicId: widget.topicId,
        initialTitle: title,
        scrollToPostNumber: currentPostNumber,
        instanceId: _instanceId,
      );
      return;
    }
    if (widget.restoreExistingPaneStack) {
      stackNotifier.updateTopTopic(
        topicId: widget.topicId,
        initialTitle: title,
        scrollToPostNumber: currentPostNumber,
        instanceId: _instanceId,
      );
    } else {
      stackNotifier.select(
        topicId: widget.topicId,
        initialTitle: title,
        scrollToPostNumber: currentPostNumber,
        instanceId: _instanceId,
      );
    }
  }

  void _restoreCurrentPaneToMasterDetail() {
    if (!mounted) return;
    final route = ModalRoute.of(context);
    if (route == null || !route.isActive) return;
    final navigator = Navigator.of(context);

    final stackProvider = widget.stackProvider ?? selectedTopicProvider;
    final stackNotifier = ref.read(stackProvider.notifier);
    _syncTopicToPaneStack(stackNotifier);

    // 当前路由上方可能还有资料页，不能 pop；精确移除本话题路由。
    if (route.isActive) navigator.removeRoute(route);
  }

  Future<void> _resumeNestedReading() async {
    final saved = _nestedResumePosition;
    if (saved == null) return;
    await _nestedReadingStore.setSort(saved.sort);
    if (!mounted) return;
    _nestedReadingSession.sort = saved.sort;
    _nestedReadingSession.expanded.addAll(saved.expanded);
    await _jumpToPostInTopic(
      saved.postNumber,
      restorePosition: saved,
      recordHistory: false,
    );
    _nestedBrowsePosition = null;
    final params = _activeNestedParams;
    try {
      final data = await ref.read(nestedTopicProvider(params).future);
      if (mounted &&
          _nestedTargetPostNumber == saved.postNumber &&
          data.sort != saved.sort) {
        await ref
            .read(nestedTopicProvider(params).notifier)
            .changeSort(saved.sort);
      }
    } catch (_) {
      // 定位接口失败由树形视图的错误/平铺回落入口处理。
    }
  }

  void _returnToFullNestedTopic() {
    _cancelReadingJump();
    final position = _nestedBrowsePosition ?? _nestedReadingSession.position;
    final target = position?.postNumber ?? _nestedTargetPostNumber;
    setState(() {
      _nestedRestorePosition = position;
      _nestedFullTargetPath = null;
      _nestedFullTarget = target;
      _nestedTargetPostNumber = null;
      _nestedReadingSession.contextTarget = null;
    });
  }

  /// 话题内跳转统一入口（对齐 Discourse nested 视图的路由层重定向思路：
  /// 网页版所有带楼层 URL 在 nested 话题下由 topic/from-params 统一
  /// replaceWith 到 nestedPost context 路由，各功能对视图模式零感知）。
  ///
  /// 树形视图下平铺滚动定位链路不可用（平铺列表未挂载），带楼层跳转
  /// 一律切 context 定位视图（祖先链+目标+子树）；平铺下走原滚动定位。
  Future<void> _jumpToPostInTopic(
    int postNumber, {
    NestedReadingPosition? restorePosition,
    bool recordHistory = true,
    bool coalesceExplore = false,
  }) async {
    if (_isNestedView) {
      await _runReadingJump(
        (attempt) => _positionInNestedTopic(
          postNumber,
          attempt,
          restorePosition: restorePosition,
        ),
        recordHistory: recordHistory,
        coalesceExplore: coalesceExplore,
      );
      return;
    }
    await _scrollToPost(
      postNumber,
      recordHistory: recordHistory,
      coalesceExplore: coalesceExplore,
    );
  }

  /// 底栏、侧栏和时间线共用过滤后的进度索引。
  Future<void> _jumpToStreamIndex(int streamIndex) async {
    final detail = _positionInfo.detail;
    if (detail == null ||
        streamIndex < 1 ||
        streamIndex > detail.postStream.stream.length) {
      return;
    }
    final postId = detail.postStream.stream[streamIndex - 1];
    if (!_isNestedView) {
      await _runReadingJump(
        (attempt) => _scrollToPostById(
          postId,
          streamIndex: streamIndex,
          attempt: attempt,
        ),
        coalesceExplore: true,
      );
      return;
    }
    // 树形视图按真实楼层号定位，平铺窗口中可能没有这篇帖子。
    final posts = detail.postStream.posts;
    final local = posts.where((p) => p.id == postId).firstOrNull;
    if (local != null) {
      await _jumpToPostInTopic(local.postNumber, coalesceExplore: true);
      return;
    }
    await _runReadingJump(
      (attempt) => _loadProgressWindow(detail, streamIndex, attempt),
      coalesceExplore: true,
    );
  }

  Future<void> _handleExternalScrollTargetUpdate(int postNumber) async {
    // 树形视图下不走平铺跳转,切到 context 定位视图
    if (_isNestedView) {
      await _jumpToPostInTopic(postNumber);
      return;
    }
    final detail = ref.read(topicDetailProvider(_params)).value;
    final notifier = ref.read(topicDetailProvider(_params).notifier);
    if (detail == null) {
      _controller.prepareJumpToPost(postNumber);
      if (mounted) setState(() {});
      await notifier.reloadWithPostNumber(postNumber);
      return;
    }
    await _scrollToPost(postNumber);
  }

  /// 在大屏上为内容添加宽度约束
  Widget _wrapWithConstraint(Widget child) {
    if (Responsive.isMobile(context)) return child;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: Breakpoints.maxContentWidth,
        ),
        child: child,
      ),
    );
  }

  FluxBarBackground get _readingBackground =>
      FluxBarTheme.of(context).backgroundMode ?? FluxBarBackground.blur;

  /// 构建带动画的 AppBar
  Widget _buildAppBar({
    required FluxThemeData theme,
    required TopicDetail? detail,
    required TopicDetailNotifier notifier,
    required Color? sceneSurface,
  }) {
    final searchState = ref.watch(topicSearchProvider(widget.topicId));

    // 桌面两栏共用一幅插画。搜索、定位和普通阅读沿用同一栏底。
    final illustrated = FluxPageBarScene.isActive(context);
    final barColor = illustrated ? null : sceneSurface;
    final reading =
        !widget.embeddedMode && FluxAdaptive.isPortraitPhone(context);
    if (searchState.readingIndex case final index?) {
      final count = searchState.results.length;
      final last = index + 1 == count;
      final retry = last && searchState.isLoadMoreFailed;
      return FluxPageBar(
        mode: reading ? FluxPageBarMode.pinned : FluxPageBarMode.standard,
        backgroundMode: reading ? _readingBackground : null,
        backgroundColor: barColor,
        centerTitle: false,
        leading: FluxIconButton(
          icon: AppIcon(AppIcons.back),
          label: context.l10n.search_backToResults,
          onPressed: _handleSearchBack,
        ),
        title: Row(
          children: [
            Flexible(child: Text(searchState.query)),
            const SizedBox(width: FluxSpacing.small),
            Text(
              '${index + 1}/$count${searchState.hasMore ? '+' : ''}',
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
        actions: [
          FluxIconButton(
            icon: AppIcon(AppIcons.chevronUp),
            label: context.l10n.search_previousResult,
            onPressed: index == 0
                ? null
                : () => _stepSearchResult(forward: false),
          ),
          FluxIconButton(
            icon: last && searchState.isLoading
                ? const FluxSpinner(size: 16)
                : AppIcon(retry ? AppIcons.reload : AppIcons.chevronDown),
            label: retry
                ? context.l10n.common_retry
                : context.l10n.search_nextResult,
            onPressed: last && (!searchState.hasMore || searchState.isLoading)
                ? null
                : () => _stepSearchResult(forward: true),
          ),
          FluxIconButton(
            icon: AppIcon(AppIcons.close),
            label: context.l10n.common_close,
            onPressed: _exitSearchMode,
          ),
        ],
      );
    }
    if (searchState.isSearchMode) {
      void submit(String query) {
        ref.read(topicSearchProvider(widget.topicId).notifier).search(query);
      }

      final hint = context.l10n.topicDetail_searchHint;
      if (reading) {
        return InlineSearchBar.pageBar(
          context,
          controller: _searchController,
          focusNode: _searchFocusNode,
          autofocus: searchState.query.isEmpty,
          hintText: hint,
          onSubmitted: submit,
          onClose: _exitSearchMode,
          scrollResults: searchState.results.isNotEmpty,
          backgroundColor: sceneSurface,
        );
      }
      return FluxPageBar(
        automaticallyImplyLeading: false,
        backgroundColor: barColor,
        title: FluxTextField(
          controller: _searchController,
          focusNode: _searchFocusNode,
          autofocus: searchState.query.isEmpty,
          decoration: FluxInputDecoration(
            hintText: hint,
            hintStyle: TextStyle(color: theme.colorScheme.onSurfaceVariant),
          ).withoutBorder(),
          style: theme.textTheme.bodyLarge,
          textInputAction: TextInputAction.search,
          onSubmitted: submit,
        ),
        actions: [
          FluxIconButton(
            icon: AppIcon(AppIcons.close),
            label: context.l10n.common_close,
            onPressed: _exitSearchMode,
          ),
        ],
      );
    }

    Widget toolbarBuilder(BuildContext context, Widget toolbar) =>
        ListenableBuilder(
          listenable: _shareSelection,
          child: toolbar,
          builder: (_, child) => FluxBarModeSwitcher(
            child: _selectingForShare
                ? ShareSelectionBar(
                    selection: _shareSelection,
                    onCancel: _cancelShareSelection,
                    onShareFirstPost: detail != null && !detail.isPrivateMessage
                        ? _shareFirstPostAsImage
                        : null,
                    onGenerate: _generateShareImage,
                  )
                : child!,
          ),
        );

    // 首帧先按入口和实际楼层决定标题，等待布局时不闪现相同的小标题。
    final hasHeading = detail == null
        ? (widget.scrollToPostNumber ?? 1) <= 1
        : _filteredDetail(detail).postStream.posts.firstOrNull?.postNumber == 1;
    if (detail != null) _scheduleCheckTitleVisibility();

    final workspace = _usesEmbeddedMobileWorkspaceChrome;
    // 会话标识和名称紧邻返回键，普通话题采用页面标题的默认对齐。
    final centerTitle = detail?.isPrivateMessage == true ? false : null;
    final actions = workspace
        ? null
        : _buildAppBarActions(detail: detail, notifier: notifier);
    final heading = Builder(
      builder: (context) =>
          _buildAppBarTitle(context, detail: detail, reading: reading),
    );
    final hasScene = widget.embeddedMode
        ? !widget.truncateOnPush &&
              ThemeSceneLayout.maybeOf(context)?.masterWidth != null
        : Responsive.isMobile(context);
    final revealScene =
        !FluxBarTheme.isDesktop(context) &&
        PageBackgroundScope.isActive(context) &&
        (sceneSurface == null || hasScene);
    return ValueListenableBuilder<_TopicTitlePosition>(
      valueListenable: _titlePosition,
      builder: (context, position, _) {
        final pinned = !hasHeading || position != _TopicTitlePosition.visible;
        if (workspace) {
          return AnimatedBuilder(
            animation: _expandController,
            builder: (context, _) => _buildEmbeddedMobileWorkspaceAppBar(
              toolbarBuilder: toolbarBuilder,
              theme: theme,
              detail: detail,
              notifier: notifier,
              elevation: pinned ? 3 * (1 - _expandController.value) : 0,
              sceneSurface: sceneSurface,
            ),
          );
        }

        // 首行被遮挡时先吸顶，末行完全离开后再交给单行标题。
        final showTitle = !hasHeading || position == _TopicTitlePosition.hidden;
        final compactTitle = IgnorePointer(
          ignoring: !showTitle,
          child: CompactTitleTransition(visible: showTitle, child: heading),
        );
        final sceneMode = !pinned && revealScene
            ? FluxBarBackground.translucent
            : null;
        // 露出场景时不叠加正文卡片的底色，由栏面单独提供主题遮罩。
        final background = sceneMode != null
            ? FluxSwatches.transparent
            : illustrated
            ? null
            : sceneSurface ?? theme.colorScheme.surface;
        if (reading) {
          // 详情和顶栏构成同一块表面。只在展开开始和收起结束时切换底色，
          // 避免滑入过程采样正文，或在两块表面之间残留吸顶分隔线。
          return ValueListenableBuilder<bool>(
            valueListenable: _isOverlayVisibleNotifier,
            child: AnimatedBuilder(
              animation: _expandController,
              child: compactTitle,
              builder: (context, child) {
                return ExcludeFocus(
                  excluding: !showTitle || _expandController.value > 0,
                  child: Opacity(
                    opacity: 1 - _expandController.value,
                    child: child,
                  ),
                );
              },
            ),
            builder: (context, expanded, title) {
              final pinnedBar = pinned && !expanded;
              return FluxPageBar(
                toolbarBuilder: toolbarBuilder,
                centerTitle: centerTitle,
                mode: pinnedBar
                    ? FluxPageBarMode.pinned
                    : FluxPageBarMode.floating,
                backgroundMode: expanded
                    ? FluxBarBackground.solid
                    : pinnedBar
                    ? _readingBackground
                    : sceneMode ?? FluxBarBackground.solid,
                backgroundColor: expanded
                    ? theme.colorScheme.surface
                    : background,
                title: title,
                actions: actions,
              );
            },
          );
        }
        return AnimatedBuilder(
          animation: _expandController,
          child: compactTitle,
          builder: (context, child) {
            final opacity = 1 - _expandController.value;
            final expanded = _isOverlayVisibleNotifier.value;
            final elevation = pinned && !expanded ? 3.0 : 0.0;
            return FluxPageBar(
              toolbarBuilder: toolbarBuilder,
              centerTitle: centerTitle,
              automaticallyImplyLeading: !widget.embeddedMode,
              // 双栏基础层无返回动作，内部链接压栈后只弹出当前层。
              leading: widget.embeddedMode && widget.onEmbeddedBack != null
                  ? AppBackButton(
                      onPressed: expanded
                          ? _dismissExpandedHeader
                          : widget.onEmbeddedBack,
                    )
                  : null,
              elevation: elevation,
              scrolledUnderElevation: elevation,
              shadowColor: FluxSwatches.transparent,
              surfaceTintColor: sceneSurface != null
                  ? FluxSwatches.transparent
                  : theme.colorScheme.surfaceTint.withValues(alpha: opacity),
              backgroundMode: expanded ? FluxBarBackground.solid : sceneMode,
              backgroundColor: expanded ? theme.colorScheme.surface : background,
              title: Opacity(opacity: opacity, child: child),
              actions: actions,
            );
          },
        );
      },
    );
  }

  Widget _buildAppBarTitle(
    BuildContext context, {
    required TopicDetail? detail,
    required bool reading,
  }) {
    final theme = FluxTheme.of(context);
    final style = DefaultTextStyle.of(context).style;
    final title = Text.rich(
      TextSpan(
        children: [
          if (detail?.isPrivateMessage ?? false)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(right: 4),
                child: AppIcon(
                  AppIcons.mail,
                  size: 18,
                  color: context.emphasis.accent,
                ),
              ),
            ),
          if (detail?.closed ?? false)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(right: 4),
                child: AppIcon(
                  AppIcons.topicClosed,
                  size: 18,
                  color: style.color ?? theme.colorScheme.onSurface,
                ),
              ),
            ),
          if (detail?.hasAcceptedAnswer ?? false)
            WidgetSpan(
              alignment: PlaceholderAlignment.middle,
              child: Padding(
                padding: const EdgeInsets.only(right: 4),
                child: AppIcon(
                  AppIcons.solved,
                  size: 18,
                  color: context.appColors.green,
                ),
              ),
            ),
          ...EmojiText.buildEmojiSpans(
            context,
            detail?.title ?? widget.initialTitle ?? '',
            style,
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    final toggle = detail == null ? null : _toggleExpandedHeader;
    if (!reading) return GestureDetector(onTap: toggle, child: title);
    return FluxPressable(
      onTap: toggle,
      borderRadius: theme.shapes.borderRadius(12),
      minimumTarget: FluxSpacing.touchTarget,
      child: title,
    );
  }

  bool _canEditTopic(TopicDetail detail) {
    final firstPost = detail.postStream.posts
        .where((p) => p.postNumber == 1)
        .firstOrNull;
    return detail.canEdit || (firstPost?.canEdit ?? false);
  }

  TopicBookmarkEditTarget? _bookmarkEditTarget(TopicDetail detail) {
    return resolveTopicBookmarkEditTarget(
      detail: detail,
      fallbackBookmarkId: _fallbackBookmarkId,
      fallbackBookmarkName: _fallbackBookmarkName,
      fallbackBookmarkReminderAt: _fallbackBookmarkReminderAt,
      fallbackBookmarkableType: _fallbackBookmarkableType,
      scrollToPostNumber: widget.scrollToPostNumber,
    );
  }

  PreferredSizeWidget _buildEmbeddedMobileWorkspaceAppBar({
    required Widget Function(BuildContext, Widget) toolbarBuilder,
    required FluxThemeData theme,
    required TopicDetail? detail,
    required TopicDetailNotifier notifier,
    required double elevation,
    required Color? sceneSurface,
  }) {
    return MobileTopicWorkspaceAppBar(
      toolbarBuilder: toolbarBuilder,
      backButtonKey: const ValueKey('bookmark-workspace-mobile-back'),
      closeButtonKey: const ValueKey('bookmark-workspace-mobile-close'),
      backgroundColor:
          sceneSurface ??
          (elevation > 0 || !PageBackgroundScope.isActive(context)
              ? theme.colorScheme.surface
              : FluxSwatches.transparent),
      elevation: elevation,
      scrolledUnderElevation: elevation,
      shadowColor: FluxSwatches.transparent,
      surfaceTintColor: sceneSurface != null
          ? FluxSwatches.transparent
          : theme.colorScheme.surfaceTint.withValues(alpha: 1),
      onBack: widget.onEmbeddedBack!,
      onClose: widget.onEmbeddedClose!,
      title: _buildEmbeddedMobileWorkspaceTitle(theme, detail),
      actions: [
        _buildSearchAction(),
        MobileWorkspaceCountButton(
          key: const ValueKey('bookmark-workspace-mobile-count-button'),
          count: widget.embeddedTabCount!,
          tooltip: S.current.bookmarks_workspaceOpenedCount(
            widget.embeddedTabCount!,
          ),
          onPressed: widget.onEmbeddedShowTabs,
        ),
        _buildMoreMenuAction(detail: detail, notifier: notifier),
      ],
    );
  }

  Widget _buildEmbeddedMobileWorkspaceTitle(
    FluxThemeData theme,
    TopicDetail? detail,
  ) {
    return GestureDetector(
      onTap: detail == null ? null : _toggleExpandedHeader,
      child: Text.rich(
        TextSpan(
          style: theme.textTheme.titleSmall?.copyWith(
            fontWeight: FontWeight.w500,
          ),
          children: [
            if (detail?.isPrivateMessage ?? false)
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: AppIcon(
                    AppIcons.mail,
                    size: 16,
                    color: context.emphasis.accent,
                  ),
                ),
              ),
            if (detail?.closed ?? false)
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: AppIcon(
                    AppIcons.topicClosed,
                    size: 16,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (detail?.hasAcceptedAnswer ?? false)
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: const EdgeInsets.only(right: 4),
                  child: AppIcon(
                    AppIcons.solved,
                    size: 16,
                    color: context.appColors.green,
                  ),
                ),
              ),
            ...EmojiText.buildEmojiSpans(
              context,
              detail?.title ?? widget.initialTitle ?? '',
              theme.textTheme.titleSmall?.copyWith(fontWeight: FontWeight.w500),
            ),
          ],
        ),
        key: const ValueKey('bookmark-workspace-mobile-title-text'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );
  }

  Widget _buildSearchAction({bool enabled = true}) {
    return FluxIconButton(
      key: _usesEmbeddedMobileWorkspaceChrome
          ? const ValueKey('bookmark-workspace-mobile-search')
          : null,
      icon: AppIcon(AppIcons.magnifier),
      label: context.l10n.topicDetail_searchTopic,
      onPressed: enabled ? _enterSearchMode : null,
    );
  }

  /// 构建 AppBar Actions
  List<Widget> _buildAppBarActions({
    required TopicDetail? detail,
    required TopicDetailNotifier notifier,
  }) {
    // 首帧按实际入口排好操作组。详情到达时只启用操作，不在转场中改变宽度。
    final showAi =
        ref.watch(hasAvailableAiModelProvider) &&
        !ref.watch(preferencesProvider.select((p) => p.aiSwipeEntry));

    return [
      if (showAi)
        FluxIconButton(
          icon: _AiAssistantActionIcon(
            isGenerating:
                detail != null &&
                ref.watch(
                  topicAiChatProvider(widget.topicId)
                      .select((state) => state.isGenerating),
                ),
          ),
          label: context.l10n.topicDetail_aiAssistant,
          onPressed: detail == null
              ? null
              : () => _showAiAssistantSheet(detail),
        ),
      _buildSearchAction(enabled: detail != null),
      _buildMoreMenuAction(detail: detail, notifier: notifier),
    ];
  }

  Widget _buildMoreMenuAction({
    required TopicDetail? detail,
    required TopicDetailNotifier notifier,
  }) {
    final key = _usesEmbeddedMobileWorkspaceChrome
        ? const ValueKey('bookmark-workspace-mobile-more')
        : null;
    final icon = AppIcon(AppIcons.moreVert);
    final tooltip = context.l10n.topicDetail_moreOptions;
    if (detail == null) {
      return FluxMenuButton<String>(
        key: key,
        icon: icon,
        tooltip: tooltip,
        enabled: false,
        itemBuilder: (_) => const [],
      );
    }
    final canEditTopic = _canEditTopic(detail);
    final bookmarkTarget = _bookmarkEditTarget(detail);
    final hasEditableBookmark = bookmarkTarget != null || detail.bookmarked;
    final isInReadLater = ref.watch(
      readLaterProvider.select(
        (items) => items.any((item) => item.topicId == widget.topicId),
      ),
    );
    // 指定入口双闸:assign_enabled 是插件总开关(未装插件时该键不存在),
    // can_assign 是当前用户权限——只看后者的话,没权限的人点了直接吃
    // 服务端 403;只看前者的话,普通用户会看到自己用不了的入口。
    final canAssignTopic =
        PreloadedDataService().assignEnabled &&
        (ref.read(currentUserProvider).value?.canAssign ?? false);
    final hasFilter =
        notifier.isSummaryMode ||
        notifier.isActivityMode ||
        notifier.isAuthorOnlyMode ||
        notifier.isTopLevelMode ||
        _isNestedView;
    // 用户过滤区分对象:楼主 → 「只看作者」项;其他参与者(用户卡片
    // 发起) → 单列一项显示具体用户名
    final userFilter = notifier.usernameFilter;
    final isAuthorFilter =
        userFilter != null && userFilter == detail.createdBy?.username;
    final isOtherUserFilter = userFilter != null && !isAuthorFilter;
    final bool subscribed =
        detail.notificationLevel.value >= TopicNotificationLevel.tracking.value;

    void doBookmark() {
      final traceTarget = _bookmarkEditTarget(detail);
      final traceId = createBookmarkEditTraceId();
      writeBookmarkEditTrace(
        phase: 'menu_selected',
        traceId: traceId,
        source: 'topic_detail_topic_menu',
        message: '详情页更多菜单已选中编辑书签',
        topicId: widget.topicId,
        postId: traceTarget?.postId,
        bookmarkId: traceTarget?.bookmarkId ?? detail.bookmarkId,
        bookmarkName: traceTarget?.initialName ?? detail.bookmarkName,
        bookmarked: detail.bookmarked,
        hasReminder:
            traceTarget?.initialReminderAt != null ||
            detail.bookmarkReminderAt != null,
        selectedAction: 'bookmark',
      );
      unawaited(
        _handleBookmark(
          notifier,
          traceId: traceId,
          source: 'topic_detail_topic_menu',
        ),
      );
    }

    void doSubscribe() {
      showNotificationLevelSheet(
        context,
        detail.notificationLevel,
        (level) => _handleNotificationLevelChanged(notifier, level),
      );
    }

    return FluxMenuButton<String>(
      key: key,
      icon: icon,
      tooltip: tooltip,
      headerActions: [
        FluxMenuAction(
          icon: AppIcon(AppIcons.bookmark),
          tooltip: hasEditableBookmark
              ? context.l10n.topicDetail_editBookmark
              : context.l10n.common_addBookmark,
          active: hasEditableBookmark,
          onTap: doBookmark,
        ),
        FluxMenuAction(
          icon: AppIcon(AppIcons.readLater),
          tooltip: isInReadLater
              ? context.l10n.topicDetail_removeFromReadLater
              : context.l10n.topicDetail_addToReadLater,
          active: isInReadLater,
          onTap: _handleReadLater,
        ),
        FluxMenuAction(
          icon: AppIcon(TopicNotificationButton.getIcon(detail.notificationLevel)),
          tooltip: context.l10n.topic_notificationSettings,
          active: subscribed,
          submenu: FluxMenuActionSubmenu(
            icon: AppIcon(TopicNotificationButton.getIcon(detail.notificationLevel)),
            label: context.l10n.topic_notificationSettings,
            iconColor: subscribed ? FluxTheme.of(context).colors.link : null,
            children: [
              for (final level in TopicNotificationLevel.values)
                FluxMenuActionItem(
                  icon: AppIcon(TopicNotificationButton.getIcon(level)),
                  label: level.label,
                  subtitle: level.description,
                  selected: level == detail.notificationLevel,
                  onTap: () => _handleNotificationLevelChanged(notifier, level),
                ),
            ],
          ),
        ),
        if (!detail.isPrivateMessage)
          FluxMenuAction(
            icon: AppIcon(AppIcons.link),
            tooltip: context.l10n.topicDetail_shareLink,
            onTap: _shareTopic,
          ),
        FluxMenuAction(
          icon: AppIcon(AppIcons.filter),
          tooltip: context.l10n.topicDetail_filter,
          active: hasFilter,
          submenu: FluxMenuActionSubmenu(
            icon: AppIcon(AppIcons.filter),
            label: context.l10n.topicDetail_filter,
            iconColor: hasFilter ? context.emphasis.selected : null,
            children: [
              // 问答话题:默认按票排序,可切按活动(时间流)
              if (detail.isPostVoting)
                FluxMenuActionItem(
                  icon: AppIcon(AppIcons.history),
                  label: context.l10n.topicDetail_sortByActivity,
                  selected: notifier.isActivityMode,
                  onTap: () {
                    if (notifier.isActivityMode) {
                      _handleCancelFilter();
                    } else {
                      _handleShowByActivity();
                    }
                  },
                ),
              if (detail.hasSummary)
                FluxMenuActionItem(
                  icon: AppIcon(AppIcons.hot),
                  label: context.l10n.topicDetail_hotOnly,
                  selected: notifier.isSummaryMode,
                  onTap: () {
                    if (notifier.isSummaryMode) {
                      _handleCancelFilter();
                    } else {
                      _handleShowTopReplies();
                    }
                  },
                ),
              FluxMenuActionItem(
                icon: AppIcon(AppIcons.profile),
                label: context.l10n.topicDetail_authorOnly,
                selected: isAuthorFilter,
                onTap: () {
                  if (isAuthorFilter) {
                    _handleCancelFilter();
                  } else {
                    _handleShowAuthorOnly();
                  }
                },
              ),
              if (isOtherUserFilter)
                FluxMenuActionItem(
                  icon: AppIcon(AppIcons.searchUser),
                  label: context.l10n.topicDetail_userOnly(userFilter),
                  selected: true,
                  onTap: _handleCancelFilter,
                ),
              FluxMenuActionItem(
                icon: AppIcon(AppIcons.topLevelOnly),
                label: context.l10n.topicDetail_topLevelOnly,
                selected: notifier.isTopLevelMode,
                onTap: () {
                  if (notifier.isTopLevelMode) {
                    _handleCancelFilter();
                  } else {
                    _handleShowTopLevelReplies();
                  }
                },
              ),
              FluxMenuActionItem(
                icon: AppIcon(AppIcons.nestedView),
                label: context.l10n.nested_title,
                selected: _isNestedView,
                onTap: _toggleNestedView,
              ),
              if (hasFilter)
                FluxMenuActionItem(
                  icon: AppIcon(AppIcons.filterOff),
                  label: context.l10n.common_cancel,
                  onTap: _handleCancelFilter,
                ),
            ],
          ),
        ),
      ],
      onSelected: (value) {
        // 行内展开的订阅子项：value 形如 'subscribe_level_<int>'
        const subscribePrefix = 'subscribe_level_';
        if (value.startsWith(subscribePrefix)) {
          final levelValue = int.tryParse(
            value.substring(subscribePrefix.length),
          );
          if (levelValue != null) {
            final level = TopicNotificationLevel.values.firstWhere(
              (e) => e.value == levelValue,
              orElse: () => detail.notificationLevel,
            );
            _handleNotificationLevelChanged(notifier, level);
          }
          return;
        }
        if (value == 'assign') {
          // 弹菜单本身的关闭动画(PopupMenuButton onSelected 触发时它还没
          // 收完)跟紧接着开的新 modal route 同一帧抢 GPU 合成——聊天那边
          // 悬浮面板同款场景(_runPanelAction)踩过一次原生层崩溃,靠隔一
          // 个 tick 再开新 UI 避开两段转场重叠,这里抄同样的套路。
          Future<void>.delayed(Duration.zero, () {
            if (!mounted) return;
            unawaited(showAssignSheet(context, ref, topicId: widget.topicId));
          });
          return;
        }
        final bookmarkTraceTarget = value == 'bookmark'
            ? _bookmarkEditTarget(detail)
            : null;
        final bookmarkTraceId = value == 'bookmark'
            ? createBookmarkEditTraceId()
            : null;
        if (bookmarkTraceId != null) {
          writeBookmarkEditTrace(
            phase: 'menu_selected',
            traceId: bookmarkTraceId,
            source: 'topic_detail_topic_menu',
            message: '详情页更多菜单已选中编辑书签',
            topicId: widget.topicId,
            postId: bookmarkTraceTarget?.postId,
            bookmarkId: bookmarkTraceTarget?.bookmarkId ?? detail.bookmarkId,
            bookmarkName:
                bookmarkTraceTarget?.initialName ?? detail.bookmarkName,
            bookmarked: detail.bookmarked,
            hasReminder:
                bookmarkTraceTarget?.initialReminderAt != null ||
                detail.bookmarkReminderAt != null,
            selectedAction: value,
          );
        }
        handleTopicDetailMoreMenuSelection(
          value,
          onEditTopic: () => unawaited(_handleEditTopic()),
          onBookmark: () => unawaited(
            _handleBookmark(
              notifier,
              traceId: bookmarkTraceId,
              source: 'topic_detail_topic_menu',
            ),
          ),
          onReadLater: _handleReadLater,
          onSubscribe: doSubscribe,
          onMarkUnread: () => unawaited(_handleMarkUnread(detail)),
          onMarkUnreadAll: () =>
              unawaited(_handleMarkUnread(detail, all: true)),
          onShareLink: _shareTopic,
          onShareImage: _shareAsImage,
          onExport: _showExportSheet,
          onOpenInBrowser: _openInBrowser,
          onFilter: _showFilterSheet,
          onShowMembers: _showPrivateMessageMembers,
          onToggleArchiveMessage: () =>
              unawaited(_handleToggleArchiveMessage(notifier)),
          onReadingSettings: () {
            Navigator.push(
              context,
              InteractionPageRoute(builder: (_) => const ReadingSettingsPage()),
            );
          },
          onReaderMode: _openReaderMode,
        );
      },
      itemBuilder: (context) => [
        if (!detail.isPrivateMessage)
          FluxMenuItem(
            value: 'reader_mode',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  AppIcons.readerMode,
                  size: 20,
                  color: FluxTheme.of(context).colorScheme.onSurface,
                ),
                const SizedBox(width: 12),
                Text(context.l10n.topicDetail_readerMode),
              ],
            ),
          ),
        if (canEditTopic)
          FluxMenuItem(
            value: 'edit_topic',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  AppIcons.compose,
                  size: 20,
                  color: FluxTheme.of(context).colorScheme.onSurface,
                ),
                const SizedBox(width: 12),
                Text(context.l10n.topicDetail_editTopic),
              ],
            ),
          ),
        if (!detail.isPrivateMessage)
          FluxMenuItem(
            value: 'share_image',
            replacesAnchor: true,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  AppIcons.photo,
                  size: 20,
                  color: FluxTheme.of(context).colorScheme.onSurface,
                ),
                const SizedBox(width: 12),
                Text(context.l10n.topicDetail_generateShareImage),
              ],
            ),
          ),
        if (PrivateMessageMemberSummary.isAvailable(detail))
          FluxMenuItem(
            value: 'members',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(AppIcons.people, size: 20),
                const SizedBox(width: 12),
                Text(context.l10n.pm_conversationMembers),
              ],
            ),
          ),
        // 私信归档双态入口:对齐官方 topic footer 的 archive 按钮
        // (message_archived 决定图标与文案)。
        if (detail.isPrivateMessage)
          FluxMenuItem(
            value: 'archive_message',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  detail.messageArchived
                      ? AppIcons.inbox
                      : AppIcons.archive,
                  size: 20,
                  color: FluxTheme.of(context).colorScheme.onSurface,
                ),
                const SizedBox(width: 12),
                Text(
                  detail.messageArchived
                      ? context.l10n.topicDetail_moveMessageToInbox
                      : context.l10n.topicDetail_archiveMessage,
                ),
              ],
            ),
          ),
        FluxMenuItem(
          value: 'export',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(
                AppIcons.download,
                size: 20,
                color: FluxTheme.of(context).colorScheme.onSurface,
              ),
              const SizedBox(width: 12),
              Text(context.l10n.topicDetail_exportArticle),
            ],
          ),
        ),
        FluxMenuItem(
          value: 'open_in_browser',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(
                AppIcons.network,
                size: 20,
                color: FluxTheme.of(context).colorScheme.onSurface,
              ),
              const SizedBox(width: 12),
              Text(context.l10n.topicDetail_openInBrowser),
            ],
          ),
        ),
        if (canAssignTopic)
          FluxMenuItem(
            value: 'assign',
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                AppIcon(
                  AppIcons.assignUser,
                  fill: detail.isAssigned ? 1 : 0,
                  size: 20,
                  color: detail.isAssigned
                      ? context.emphasis.selected
                      : FluxTheme.of(context).colorScheme.onSurface,
                ),
                const SizedBox(width: 12),
                Flexible(
                  child: Text(
                    detail.isAssigned
                        ? context.l10n.topicAssign_assignedTo(
                            detail.assignedToUser?.displayName ??
                                detail.assignedToGroupName ?? '',
                          )
                        : context.l10n.topicAssign_title,
                  ),
                ),
              ],
            ),
          ),
        if (ref.read(currentUserProvider).value != null)
          FluxSubmenuEntry<String>(
            icon: AppIcon(AppIcons.unreadMail),
            label: context.l10n.topicDetail_markUnread,
            children: [
              FluxSubmenuItem(
                value: 'mark_unread',
                icon: AppIcon(AppIcons.unread),
                label: context.l10n.topicDetail_markUnreadLast,
                subtitle: context.l10n.topicDetail_markUnreadLastDesc,
              ),
              FluxSubmenuItem(
                value: 'mark_unread_all',
                icon: AppIcon(AppIcons.reset),
                label: context.l10n.topicDetail_markUnreadAll,
                subtitle: context.l10n.topicDetail_markUnreadAllDesc,
              ),
            ],
          ),
        const FluxMenuDivider(),
        FluxMenuItem(
          value: 'reading_settings',
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(
                AppIcons.readingSettings,
                size: 20,
                color: FluxTheme.of(context).colorScheme.onSurface,
              ),
              const SizedBox(width: 12),
              Text(context.l10n.settings_reading),
            ],
          ),
        ),
      ],
    );
  }

  void _showTimelineSheet(TopicDetail detail) {
    showTopicTimelineSheet(
      context: context,
      infoSource: _positionInfo,
      currentIndex: _controller.streamIndexNotifier.value,
      onJumpToIndex: _jumpToStreamIndex,
      title: detail.title,
    );
  }

  /// 供缓存的 [TopicDetailOverlay] 实例回调:现取最新 detail,
  /// 避免闭包捕获构建时的旧 detail(实例缓存后闭包生命周期变长)。
  void _showTimelineSheetForCurrent() {
    final detail = ref.read(topicDetailProvider(_params)).value;
    if (detail != null) _showTimelineSheet(detail);
  }

  void _handleProgressGestureForCurrent(ProgressGestureAction action) {
    final detail = ref.read(topicDetailProvider(_params)).value;
    if (detail == null) return;
    final notifier = ref.read(topicDetailProvider(_params).notifier);
    _handleProgressGesture(action, detail, notifier);
  }

  /// 底栏书签按钮:与更多菜单同一条编辑书签链路
  void _handleBottomBarBookmark() {
    final detail = ref.read(topicDetailProvider(_params)).value;
    if (detail == null) return;
    final notifier = ref.read(topicDetailProvider(_params).notifier);
    final traceId = createBookmarkEditTraceId();
    writeBookmarkEditTrace(
      phase: 'bottom_bar_tapped',
      traceId: traceId,
      source: 'topic_detail_bottom_bar',
      message: '详情页底栏点击编辑书签',
      topicId: widget.topicId,
    );
    unawaited(
      _handleBookmark(
        notifier,
        traceId: traceId,
        source: 'topic_detail_bottom_bar',
      ),
    );
  }

  static String _draftPreviewOf(String text) {
    final collapsed = text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return collapsed.length > 80 ? collapsed.substring(0, 80) : collapsed;
  }

  /// 更新回复入口的草稿摘要。快捷回复收起后会话里的未发内容优先(即时、
  /// 免读盘);否则读当前回复对象的本地草稿快照。本地写入 / 删除都会经
  /// DraftsSignal.localRevision 触发
  void _refreshReplyDraftPreview() {
    final seq = ++_replyDraftReadSeq;
    if (_replySession.hasContent || _replySession.hasImages) {
      final text = _replySession.text.text;
      _replyDraftPreview.value = text.trim().isEmpty
          ? S.current.chat_previewImage
          : _draftPreviewOf(text);
      return;
    }
    final draftKey = _replySession.draftKey;
    final pending = _replySession.pendingWrite(draftKey);
    if (pending != null) _replyDraftPreview.value = null;
    final store = ref.read(localDraftStoreProvider);
    unawaited(() async {
      String? preview;
      try {
        if (pending != null) await pending;
        if (!mounted || seq != _replyDraftReadSeq) return;
        final account = await DiscourseService().getUsername();
        if (account != null) {
          final entry = await store.read(account, draftKey);
          final text = entry?.data.reply;
          if (entry != null && text != null && text.trim().isNotEmpty) {
            if (entry.hasLocalChanges) {
              // 本机未上传的修改:打开编辑器时草稿控制器同样保留它
              preview = _draftPreviewOf(text);
            } else {
              // 已同步快照可能已在别处发出或删除:打开编辑器时控制器以
              // 服务端为准,预览也先核对一次,避免「显示有草稿、点开为空」
              final remote = await DiscourseService().getDraft(draftKey);
              final remoteText = remote?.data.reply;
              if (remoteText != null && remoteText.trim().isNotEmpty) {
                preview = _draftPreviewOf(remoteText);
              }
            }
          }
        }
      } catch (e) {
        debugPrint('[TopicDetail] 读取回复草稿失败: $e');
      }
      // 只认最后一次读取,避免慢读覆盖新结果
      if (!mounted || seq != _replyDraftReadSeq) return;
      _replyDraftPreview.value = preview;
    }());
  }

  void _syncBottomBarHold() {
    _controller.holdBottomBar =
        _replySession.active || _bottomMenuSession.active;
  }

  void _onReplySessionActiveChanged() {
    if (_replySession.active && _bottomMenuSession.active) {
      _bottomMenuSession.close();
    }
    _syncBottomBarHold();
    _refreshReplyDraftPreview();
  }

  void _onReplyDraftClosed(String content, Future<void>? saved) {
    // 通常在路由退出时交接，直接卸载时也要避开当前帧的组件销毁过程。
    scheduleMicrotask(() {
      if (!mounted) return;
      _replySession.resumeFromFullEditor(content, saved);
      _refreshReplyDraftPreview();
    });
  }

  void _onBottomMenuActiveChanged() {
    if (_bottomMenuSession.active && _replySession.active) {
      _replySession.close();
    }
    _syncBottomBarHold();
  }

  /// 快捷回复可用:已登录、可回复,且不在宽屏阅读栏形态(那里用停靠编辑器)
  bool get _quickReplyEnabled {
    if (_railMode) return false;
    if (ref.read(currentUserProvider).value == null) return false;
    final detail = ref.read(topicDetailProvider(_params)).value;
    return detail != null && detail.canCreatePost;
  }

  /// 打开哪种编辑器(见设置「回复方式」)。自动模式下:开启了富文本编辑器,
  /// 且内容需要格式——引用、或已有草稿含块级格式(快捷回复里会露出源码)
  /// ——时直接打开完整编辑器,其余走快捷回复
  Future<bool> _prefersFullEditor({Post? target, String? quote}) async {
    final prefs = ref.read(preferencesProvider);
    switch (prefs.replyComposerMode) {
      case ReplyComposerMode.full:
        return true;
      case ReplyComposerMode.quick:
        return false;
      case ReplyComposerMode.auto:
        if (!prefs.useRichComposer) return false;
        if (quote != null) return true;
        final draft =
            _replySession.hasContent && target?.id == _replySession.target?.id
            ? _replySession.text.text
            : await _readLocalDraftText(
                Draft.replyKey(
                  widget.topicId,
                  replyToPostNumber: target?.postNumber,
                ),
              );
        return draft != null && markdownHasBlockFormatting(draft);
    }
  }

  Future<String?> _readLocalDraftText(String draftKey) async {
    // 正文仍在会话中时已直接读取，空白状态不要用删除前的快照判断编辑器类型。
    if (_replySession.pendingWrite(draftKey) != null) return null;
    try {
      final account = await DiscourseService().getUsername();
      if (account == null) return null;
      final entry = await ref
          .read(localDraftStoreProvider)
          .read(account, draftKey);
      return entry?.data.reply;
    } catch (_) {
      return null;
    }
  }

  /// 底栏回复胶囊当前的外形:直接打开完整编辑器时从它长出;底栏收起或
  /// 不在屏上时为 null(退回从屏幕底部滑入)
  MorphSheetAnchor? _replyEntryMorphSource() {
    if (!mounted || !_controller.showBottomBarNotifier.value) return null;
    final box = _replyEntryKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    final rect = box.localToGlobal(Offset.zero) & box.size;
    return (
      rect: rect,
      radius: rect.height / 2,
      color: FluxTheme.of(context).colorScheme.surfaceContainerHighest,
    );
  }

  /// 正在写的回复有内容时又要回复另一楼:保留内容改对象,或存草稿另写
  Future<ReplyTargetSwitch?> _confirmReplyTargetSwitch(Post? from, Post? to) {
    return showAppDialog<ReplyTargetSwitch>(
      context: context,
      builder: (dialogContext) {
        final l10n = dialogContext.l10n;
        return FluxAlertDialog(
          title: Text(l10n.topicDetail_quickReplySwitchTitle),
          content: Text(l10n.topicDetail_quickReplySwitchBody),
          actions: [
            FluxButton(
              onPressed: () =>
                  Navigator.of(dialogContext)
                      .pop(ReplyTargetSwitch.keepContent),
              child: Text(l10n.topicDetail_quickReplyKeepContent),
            ),
            FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () =>
                  Navigator.of(dialogContext)
                      .pop(ReplyTargetSwitch.saveAndStartNew),
              child: Text(l10n.topicDetail_quickReplySaveAndNew),
            ),
            FluxDialogAction.cancel(
              child: FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: Text(l10n.common_cancel),
              ),
            ),
          ],
        );
      },
    );
  }

  /// 底栏原地展开宫格菜单层（挂在 Scaffold 之外，切筛选重加载时保持挂载）
  Widget _buildBottomMenuLayer(TopicDetailParams params) {
    return Consumer(
      builder: (context, ref, _) {
        final detail = ref.watch(topicDetailProvider(params)).value;
        if (detail == null) return const SizedBox.shrink();
        final notifier = ref.read(topicDetailProvider(params).notifier);
        final isLoggedIn = ref.watch(currentUserProvider).value != null;
        final isInReadLater = ref.watch(
          readLaterProvider.select(
            (items) => items.any((item) => item.topicId == widget.topicId),
          ),
        );
        final replyEntryState = _replyEntryState(detail, isLoggedIn);
        final bookmarked =
            _bookmarkEditTarget(detail) != null || detail.bookmarked;
        return TopicBottomMenuLayer(
          session: _bottomMenuSession,
          sourceKey: _bottomMenuSourceKey,
          data: TopicBottomMenuData(
            filter: _filterControls(detail, notifier),
            showBookmark: replyEntryState != TopicReplyEntryState.login,
            bookmarked: bookmarked,
            isInReadLater: isInReadLater,
            isPrivateMessage: detail.isPrivateMessage,
            isLoggedIn: isLoggedIn,
            notificationLevel: detail.notificationLevel,
            onBookmark: _handleBottomBarBookmark,
            onToggleReadLater: _handleReadLater,
            onOpenFind: _enterSearchMode,
            onShareTopic: _shareTopic,
            onShowMembers: detail.isPrivateMessage
                ? _showPrivateMessageMembers
                : null,
            onOpenNotification: () {
              final latest = ref.read(topicDetailProvider(params)).value;
              if (latest == null) return;
              showNotificationLevelSheet(
                context,
                latest.notificationLevel,
                (level) => _handleNotificationLevelChanged(notifier, level),
              );
            },
            onOpenInBrowser: _openInBrowser,
            onOpenReadingSettings: () {
              Navigator.push(
                context,
                InteractionPageRoute(
                  builder: (_) => const ReadingSettingsPage(),
                ),
              );
            },
            onOpenReaderMode: detail.isPrivateMessage ? null : _openReaderMode,
          ),
        );
      },
    );
  }

  Future<void> _openReaderMode() async {
    final detail = ref.read(topicDetailProvider(_params)).value;
    if (detail == null || !mounted) return;
    await Navigator.push<void>(
      context,
      InteractionPageRoute<void>(
        builder: (_) => TopicReaderPage(initialDetail: detail),
      ),
    );
  }

  /// 快捷回复层(整页压暗 + 从底栏回复入口长出的面板);不可回复时不挂
  Widget _buildQuickReplyLayer(TopicDetailParams params) {
    return Consumer(
      builder: (context, ref, _) {
        final detail = ref.watch(topicDetailProvider(params)).value;
        final isLoggedIn = ref.watch(currentUserProvider).value != null;
        if (detail == null) return const SizedBox.shrink();
        final state = _replyEntryState(detail, isLoggedIn);
        if (state != TopicReplyEntryState.reply &&
            state != TopicReplyEntryState.replyPrivateMessage) {
          return const SizedBox.shrink();
        }
        return TopicQuickReplyLayer(
          session: _replySession,
          sourceKey: _replyEntryKey,
          hint: state == TopicReplyEntryState.replyPrivateMessage
              ? context.l10n.topicDetail_replyEntryPrivateHint
              : context.l10n.topicDetail_replyEntryHint,
          richEditorAvailable: ref.watch(
            preferencesProvider.select((p) => p.useRichComposer),
          ),
          resolveMinLength: () => ReplySubmission.resolveMinLength(
            ref,
            categoryId: detail.categoryId,
            isPrivateMessageContext: detail.isPrivateMessage,
            isPmWithNonHumanUser: detail.pmWithNonHumanUser,
          ),
          onSend: _sendQuickReply,
          onExpand: _expandQuickReply,
        );
      },
    );
  }

  /// 快捷回复发送:与完整编辑器共用 ReplySubmission 的校验与发送
  void _sendQuickReply() {
    unawaited(
      _replySession.submit((content, target, draft) async {
        final params = _params;
        final detail = ref.read(topicDetailProvider(params)).value;
        final notifier = ref.read(topicDetailProvider(params).notifier);
        final wasAtBottom = !notifier.hasMoreAfter;
        if (!await ReplySubmission.preflight(
          context: context,
          ref: ref,
          content: content,
          topicId: widget.topicId,
          categoryId: detail?.categoryId,
          isPrivateMessageContext: detail?.isPrivateMessage ?? false,
          isPmWithNonHumanUser: detail?.pmWithNonHumanUser ?? false,
          draftController: draft,
        )) {
          return false;
        }
        final result = await ReplySubmission.createReply(
          topicId: widget.topicId,
          raw: content,
          replyToPostNumber: target?.postNumber,
          draftController: draft,
          // 回复被送审:即时挂进帖子流底部的待审块(官方同款行为)
          onEnqueued: (pending) => notifier.addPendingPost(pending),
        );
        if (!result.succeeded) return false;
        final post = result.post;
        if (post != null && mounted) _afterReplyPosted(post, wasAtBottom);
        return true;
      }),
    );
  }

  /// 快捷回复展开成完整编辑器,一镜到底:编辑器从面板当前外形继续长大,
  /// 面板截图钉在原位随之淡出,面板本体在编辑器首帧同一帧隐藏——看起来
  /// 是面板自己长成了编辑器。交接期间快捷回复的输入框保持焦点,完整
  /// 编辑器挂载后直接接过焦点,键盘不会先收起再弹出
  Future<void> _expandQuickReply(QuickReplyExpansion from) async {
    if (!_replySession.canHandOff) {
      from.snapshot?.dispose();
      return;
    }
    // 草稿在后台交接:不等保存往返,编辑器立即展开
    final handed = _replySession.prepareHandOff();
    await _handleReply(
      handed.target,
      handoff: handed,
      morphFrom: from.rect,
      morphFromRadius: from.radius,
      morphFromColor: from.color,
      morphFromSnapshot: from.snapshot,
      onHandoffStart: from.onShown,
      onHandoffComplete: () {
        if (mounted) _replySession.finishHandOff();
      },
    );
  }

  TopicReplyEntryState _replyEntryState(TopicDetail detail, bool isLoggedIn) {
    if (!isLoggedIn) return TopicReplyEntryState.login;
    if (!detail.canCreatePost) {
      return detail.closed || detail.archived
          ? TopicReplyEntryState.closed
          : TopicReplyEntryState.noPermission;
    }
    return detail.isPrivateMessage
        ? TopicReplyEntryState.replyPrivateMessage
        : TopicReplyEntryState.reply;
  }

  void _handleReplyEntryTap() {
    final isLoggedIn = ref.read(currentUserProvider).value != null;
    if (isLoggedIn) {
      unawaited(_handleReply(_replySession.resumeTarget));
    } else {
      unawaited(_goToLoginFromBottomBar());
    }
  }

  Future<void> _goToLoginFromBottomBar() async {
    // 提前捕获 container:登录路由弹出/平行视界重挂载可能让本元素短暂
    // deactivate,此时任何祖先查找都会抛错(见 ProfilePage 同名流程)
    final container = ProviderScope.containerOf(context, listen: false);
    final result = await Navigator.of(context)
        .push<bool>(InteractionPageRoute(builder: (_) => const LoginPage()));
    if (result != true) return;
    await WidgetsBinding.instance.endOfFrame;
    AppStateRefresher.refreshAll(container);
  }

  TopicFilterControls _filterControls(
    TopicDetail detail,
    TopicDetailNotifier notifier,
  ) {
    final userFilter = notifier.usernameFilter;
    final isAuthorFilter =
        userFilter != null && userFilter == detail.createdBy?.username;
    final isOtherUserFilter = userFilter != null && !isAuthorFilter;
    return TopicFilterControls(
      hasSummary: detail.hasSummary,
      isPostVoting: detail.isPostVoting,
      isSummaryMode: notifier.isSummaryMode,
      isActivityMode: notifier.isActivityMode,
      isAuthorOnlyMode: notifier.isAuthorOnlyMode,
      usernameFilter: userFilter,
      isOtherUserFilter: isOtherUserFilter,
      isTopLevelMode: notifier.isTopLevelMode,
      isNestedMode: _isNestedView,
      isLoading: _isSwitchingMode,
      onShowTopReplies: _handleShowTopReplies,
      onShowByActivity: _handleShowByActivity,
      onShowAuthorOnly: _handleShowAuthorOnly,
      onShowTopLevelReplies: _handleShowTopLevelReplies,
      onCancelFilter: _handleCancelFilter,
      onShowNestedView: _toggleNestedView,
    );
  }

  /// [TopicDetailOverlay] 的实例缓存(输入签名比对):见调用处注释。
  ({Object signature, Widget widget})? _overlayCache;

  Widget _buildOverlayCached(
    TopicDetail detail,
    TopicDetailNotifier notifier,
    bool isLoggedIn,
  ) {
    final replyEntryState = _replyEntryState(detail, isLoggedIn);
    final bookmarked = _bookmarkEditTarget(detail) != null || detail.bookmarked;
    // Overlay 及其子树实际消费的全部低频输入;detail 对象本身不入签名
    // (它每次更新都是新实例),只取 Overlay 用到的字段。
    final signature = (
      replyEntryState: replyEntryState,
      bookmarked: bookmarked,
      totalCount: detail.postStream.stream.length,
      hasMoreBefore: notifier.hasMoreBefore,
      hasSummary: detail.hasSummary,
      isPostVoting: detail.isPostVoting,
      isSummaryMode: notifier.isSummaryMode,
      isActivityMode: notifier.isActivityMode,
      isAuthorOnlyMode: notifier.isAuthorOnlyMode,
      usernameFilter: notifier.usernameFilter,
      isTopLevelMode: notifier.isTopLevelMode,
      isNestedMode: _isNestedView,
      isLoading: _isSwitchingMode,
    );
    final cached = _overlayCache;
    if (cached != null && cached.signature == signature) {
      return cached.widget;
    }
    final overlay = TopicDetailOverlay(
      showBottomBarListenable: _controller.showBottomBarNotifier,
      showBackToTopListenable: _controller.showBackToTopNotifier,
      streamIndexListenable: _controller.streamIndexNotifier,
      readingPositionListenable: _controller.readingPositionNotifier,
      totalCount: detail.postStream.stream.length,
      hasMoreBefore: notifier.hasMoreBefore,
      replyEntryState: replyEntryState,
      replyDraftListenable: _replyDraftPreview,
      onReplyEntryTap: _handleReplyEntryTap,
      onScrollToTop: _scrollToTop,
      returnButton: _returnButton,
      jumpHistory: _jumpHistory,
      nextRootListenable: _isNestedView ? _nestedPostListController : null,
      tocButton: _isNestedView ? null : _tocFab,
      replySession:
          replyEntryState == TopicReplyEntryState.reply ||
              replyEntryState == TopicReplyEntryState.replyPrivateMessage
          ? _replySession
          : null,
      replyEntryKey: _replyEntryKey,
      menuSession: _bottomMenuSession,
      menuSourceKey: _bottomMenuSourceKey,
      tocVisibleListenable: _tocVisible,
      onOpenTimeline: _showTimelineSheetForCurrent,
      bookmarked: bookmarked,
      onBookmark: _handleBottomBarBookmark,
      onGestureAction: _handleProgressGestureForCurrent,
      onScrubCommit: _jumpToStreamIndex,
      infoSource: _positionInfo,
      filter: _filterControls(detail, notifier),
    );
    _overlayCache = (signature: signature, widget: overlay);
    return overlay;
  }

  /// 正文两侧目录和阅读栏的顶距。
  static const double _sidePanelTop = 88;

  bool _usesDockedComposer(bool railMode) => railMode;

  Widget _buildDockedComposer(
    TopicDetail detail,
    TopicDetailNotifier notifier,
    double pageWidth,
  ) {
    final columnWidth = math.min(pageWidth, Breakpoints.maxContentWidth);
    return Positioned(
      left: (pageWidth - columnWidth) / 2,
      width: columnWidth,
      top: 0,
      bottom: MediaQuery.paddingOf(context).bottom,
      child: ListenableBuilder(
        listenable: _dockedComposer,
        builder: (context, _) {
          if (!_dockedComposer.isOpen) return const SizedBox.shrink();
          return TopicDockedComposer(
            controller: _dockedComposer,
            topicId: widget.topicId,
            categoryId: detail.categoryId,
            topicTitle: detail.title,
            isPrivateMessageTopic: detail.isPrivateMessage,
            isPmWithNonHumanUser: detail.pmWithNonHumanUser,
            onEnqueued: (pending) => ref
                .read(topicDetailProvider(_params).notifier)
                .addPendingPost(pending),
            onPosted: (post) => _afterReplyPosted(
              post,
              !ref.read(topicDetailProvider(_params).notifier).hasMoreAfter,
            ),
          );
        },
      ),
    );
  }

  /// 宽屏阅读栏:放在帖子列右侧留白里
  Widget _buildReadingRail(
    TopicDetail detail,
    TopicDetailNotifier notifier,
    bool isLoggedIn,
    double pageWidth,
  ) {
    final quickActions = ref.watch(
      preferencesProvider.select((p) => p.progressGestureMenuActions),
    );
    final columnRight = (pageWidth + Breakpoints.maxContentWidth) / 2;
    return Positioned(
      left: columnRight + TopicReadingRail.gap,
      top: _sidePanelTop,
      bottom: MediaQuery.paddingOf(context).bottom + 24,
      width: TopicReadingRail.width,
      child: TopicReadingRail(
        streamIndexListenable: _controller.streamIndexNotifier,
        totalCount: detail.postStream.stream.length,
        infoSource: _positionInfo,
        lastReadIndex: _positionInfo.lastReadIndex,
        onJumpToIndex: _jumpToStreamIndex,
        replyEntryState: _replyEntryState(detail, isLoggedIn),
        replyDraftListenable: _replyDraftPreview,
        onReplyEntryTap: _handleReplyEntryTap,
        filter: _filterControls(detail, notifier),
        quickActions: quickActions,
        onAction: _handleProgressGestureForCurrent,
        returnButton: _railReturnButton,
        jumpHistory: _jumpHistory,
        nextRootListenable: _isNestedView ? _nestedPostListController : null,
        onOpenReaderMode: detail.isPrivateMessage ? null : _openReaderMode,
      ),
    );
  }

  static const double _tocColumnGap = 16;
  static const double _readingRailMinWidth =
      Breakpoints.maxContentWidth +
      2 * (TopicTocSidePanel.expandedWidth + _tocColumnGap + 12);

  Widget _buildTocLayer(double pageWidth, double pageHeight) {
    final expanded = ref.watch(topicTocVisibilityProvider) ?? true;
    final columnLeft = (pageWidth - Breakpoints.maxContentWidth) / 2;
    final availableHeight =
        pageHeight - MediaQuery.paddingOf(context).bottom - 24;
    final top = (availableHeight - FluxSpacing.touchTarget).clamp(
      0.0,
      _sidePanelTop,
    );
    final maxHeight = availableHeight - top;
    return Positioned(
      right: pageWidth - columnLeft + _tocColumnGap,
      top: top,
      child: ValueListenableBuilder<bool>(
        valueListenable: _tocVisible,
        builder: (context, visible, _) {
          if (!visible) return const SizedBox.shrink();
          // 极矮的窗格只够放一个入口，打开弹层仍能选到任意章节。
          if (maxHeight < 2 * FluxSpacing.touchTarget) return _tocFab;
          return TopicTocSidePanel(
            controller: _tocController,
            visible: expanded,
            maxHeight: maxHeight,
            onToggleVisible: () =>
                ref.read(topicTocVisibilityProvider.notifier).toggle(expanded),
            onEntryTap: _handleTocEntryTap,
          );
        },
      ),
    );
  }

  /// 目录只在阅读首帖或跳转章节途中显示，侧栏和浮动入口共用。
  final ValueNotifier<bool> _tocVisible = ValueNotifier<bool>(false);

  void _syncTocVisible() {
    _tocVisible.value =
        _tocController.hasToc &&
        (_controller.viewportPostNumberNotifier.value == 1 ||
            _tocController.isJumping);
  }

  late final Widget _tocFab = TopicTocFab(
    controller: _tocController,
    onEntryTap: _handleTocEntryTap,
  );

  /// 目录项点击:跳转到标题(长帖先段级定位再精确化,见 controller)。
  void _handleTocEntryTap(TocEntry entry) {
    final detail = ref.read(topicDetailProvider(_params)).value;
    if (detail == null) return;
    // 段映射基于过滤后列表,跳转目标必须同口径
    final posts = _filteredDetail(detail).postStream.posts;
    unawaited(
      _runReadingJump(
        (_) => _tocController.scrollToHeading(entry, posts),
        coalesceExplore: true,
      ),
    );
  }

  /// 路由进度悬浮条手势触发的 [ProgressGestureAction] 到对应业务方法
  void _handleProgressGesture(
    ProgressGestureAction action,
    TopicDetail detail,
    TopicDetailNotifier notifier,
  ) {
    switch (action) {
      case ProgressGestureAction.none:
        return;
      case ProgressGestureAction.openTimeline:
        _showTimelineSheet(detail);
      case ProgressGestureAction.scrollToTop:
        unawaited(_scrollToTop());
      case ProgressGestureAction.jumpToUnread:
        unawaited(_jumpToUnreadPost());
      case ProgressGestureAction.nextPost:
        _scrollToNextPost();
      case ProgressGestureAction.previousPost:
        _scrollToPreviousPost();
      case ProgressGestureAction.reply:
        unawaited(_handleReply(null));
      case ProgressGestureAction.share:
        _shareTopic();
      case ProgressGestureAction.shareImage:
        _shareAsImage();
      case ProgressGestureAction.exportArticle:
        _showExportSheet();
      case ProgressGestureAction.openInBrowser:
        _openInBrowser();
      case ProgressGestureAction.bookmark:
        final traceId = createBookmarkEditTraceId();
        writeBookmarkEditTrace(
          phase: 'gesture_triggered',
          traceId: traceId,
          source: 'topic_detail_progress_gesture',
          message: '进度悬浮条手势触发编辑书签',
          topicId: widget.topicId,
        );
        unawaited(
          _handleBookmark(
            notifier,
            traceId: traceId,
            source: 'topic_detail_progress_gesture',
          ),
        );
      case ProgressGestureAction.readLater:
        _handleReadLater();
      case ProgressGestureAction.notification:
        showNotificationLevelSheet(
          context,
          detail.notificationLevel,
          (level) => _handleNotificationLevelChanged(notifier, level),
        );
      case ProgressGestureAction.filter:
        if (_railMode) {
          _showFilterSheet();
        } else {
          _bottomMenuSession.open();
        }
      case ProgressGestureAction.toggleNestedView:
        _toggleNestedView();
      case ProgressGestureAction.aiAssistant:
        _onToggleAiPanel();
      case ProgressGestureAction.readingSettings:
        Navigator.push(
          context,
          InteractionPageRoute(builder: (_) => const ReadingSettingsPage()),
        );
      case ProgressGestureAction.search:
        _enterSearchMode();
      case ProgressGestureAction.refresh:
        unawaited(_handleRefresh());
      case ProgressGestureAction.goBack:
        if (mounted) {
          unawaited(Navigator.of(context).maybePop());
        }
    }
  }

  @override
  Widget build(BuildContext context) =>
      BrowserEntryScope.topic(child: _buildTopicPage(context));

  Widget _buildTopicPage(BuildContext context) {
    final theme = FluxTheme.of(context);
    final isLoggedIn = ref.watch(currentUserProvider).value != null;
    final canShowDetailPane = MasterDetailLayout.canShowBothPanesFor(context);

    ref.listen(preferencesProvider.select((p) => p.topicBarAutoHide), (
      _,
      autoHide,
    ) {
      _controller.autoHideBottomBar = autoHide;
    });

    ref.listen(nestedReadingStoreProvider, (previous, next) {
      _nestedReadingStore = next;
      _nestedReadingSession = next.session(_instanceId);
      _nestedReadingSession.enabled = _isNestedView;
      _nestedReadingSession.sort = next.sort;
      _nestedResumePosition = next.position(widget.topicId);
      _nestedRestorePosition = null;
      _nestedBrowsePosition = null;
      if (mounted) setState(() {});
    });

    ref.listen<AsyncValue<void>>(authStateProvider, (_, _) {
      if (!context.mounted) return;
      final stillLoggedIn = ref.read(currentUserProvider).value != null;
      if (_controller.trackEnabled != stillLoggedIn) {
        _controller.trackEnabled = stillLoggedIn;
        _syncScreenTrackState(
          reason: stillLoggedIn ? 'auth_logged_in' : 'auth_logged_out',
        );
      }
    });

    final params = _params;
    // 整页 rebuild 解耦:顶层不再 watch 完整 detail —— 生产 STALL-PROF
    // 定案,每次翻页落地/msgbus 更新都从 Scaffold 到浮层全链重建
    // (~60ms UI 阻塞,STALL 主力)。完整 detail 的 watch 下沉到
    // AppBar/body/AI 页各自的 Consumer 边界,落地帧只重建这三块,
    // 页面骨架(LazyLoadScope/PopScope/PageView/Scaffold)整体短路。
    // 顶层只保留"是否已有数据"布尔信号(null↔非null 边界才重建)。
    final hasDetail = ref.watch(
      topicDetailProvider(params).select((a) => a.value != null),
    );
    final notifier = ref.read(topicDetailProvider(params).notifier);

    if (hasDetail && !_topicChannelSynced) {
      _topicChannelSynced = true;
      final cachedLastId = ref
          .read(topicDetailProvider(params))
          .value
          ?.messageBusLastId;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        try {
          ref
              .read(topicChannelProvider(widget.topicId).notifier)
              .subscribeTopicChannel(messageBusLastId: cachedLastId);
        } catch (_) {}
      });
    }

    // 会话已读集合变化(timings 上报成功后 markAsRead)只需推给 controller
    // 供 screenTrack 计算 readOnscreen,不触发 rebuild —— 与
    // _buildPostListContent 里的 ref.read 配对(那里承担 detail 变化时的重算)。
    ref.listen(topicSessionProvider(widget.topicId), (_, next) {
      final currentDetail = ref.read(topicDetailProvider(params)).value;
      if (currentDetail == null) return;
      final readPostNumbers = <int>{
        for (final post in currentDetail.postStream.posts)
          if (post.read) post.postNumber,
        ...next.readPostNumbers,
      };
      _updateReadPostNumbers(readPostNumbers);
    });

    _maybeSwitchToMasterDetail(canShowDetailPane);

    // 监听 MessageBus 事件
    //
    // 平行视界：压栈/退栈会把话题面板从 detail 槽移到 master 槽（或反过
    // 来），这两个槽位是 widget 树里不同分支，没法用 GlobalKey 跨槽复用
    // （试过，会命中 Flutter 框架级 GlobalKey 断言崩溃，已回退——见
    // topics_screen.dart `_keyForTopic` 的注释），所以每次挪槽本面板都
    // 会被销毁重建。如果这个窗口期正好撞上一条实时推送到达，下面这些
    // ref.read 可能作用在已失效的 widget 上而报错（表现为点头像/内部
    // 链接后卡死不响应——实测复现过）。整个回调包一层 try-catch：面板
    // 反正要没了，跳过这次更新是安全的，比让异常直接把交互链路搅死强。
    // 当前话题被彻底销毁（/destroy 频道）：页面已没有存在的意义，直接退出。
    // 不走上面那个 topicChannel 监听：话题被销毁后 /topic/:id 不会再有消息，
    // 必须听全局的 /destroy。同样包 try-catch，理由见上方注释。
    ref.listen(destroyedTopicsProvider, (previous, next) {
      if (!context.mounted) return;
      if (!next.contains(widget.topicId)) return;
      if (previous?.contains(widget.topicId) ?? false) return;
      try {
        _handleTopicDestroyed();
      } catch (e) {
        debugPrint('[TopicDetail] 处理话题销毁失败: $e');
      }
    });

    ref.listen(topicChannelProvider(widget.topicId), (previous, next) {
      if (!context.mounted) return;
      try {
        // 1. reload_topic（话题状态变更：关闭/打开/固定等）
        if (next.reloadRequested && !(previous?.reloadRequested ?? false)) {
          ref
              .read(topicChannelProvider(widget.topicId).notifier)
              .clearReloadRequest();
          _handleReloadTopic(notifier, next.refreshStreamRequested);
        }

        if (next.removedFromPrivateMessage &&
            !(previous?.removedFromPrivateMessage ?? false)) {
          ref
              .read(topicChannelProvider(widget.topicId).notifier)
              .clearRemovedFromPrivateMessage();
          _closeRemovedPrivateMessage();
          return;
        }

        // 别的端归档/取消归档同一条私信时，把归档态同步进 detail，菜单里的
        // 双态入口跟着翻。只在 bus 状态真的变过时同步 —— 它初值恒为 false，
        // 首次回调就同步会把「进来时已归档」的私信错判成未归档。
        if (previous != null &&
            next.messageArchived != previous.messageArchived) {
          ref
              .read(topicDetailProvider(params).notifier)
              .applyMessageArchived(next.messageArchived);
          _invalidatePrivateMessageLists();
        }

        // 2. notification_level_change（通知级别变更）
        if (next.notificationLevelChange != null &&
            previous?.notificationLevelChange != next.notificationLevelChange) {
          final level = TopicNotificationLevel.fromValue(
            next.notificationLevelChange!,
          );
          ref
              .read(topicChannelProvider(widget.topicId).notifier)
              .clearNotificationLevelChange();
          notifier.updateNotificationLevelLocally(level);
        }

        // 3. stats 更新
        if (next.statsUpdate != null &&
            previous?.statsUpdate != next.statsUpdate) {
          notifier.applyStatsUpdate(next.statsUpdate!);
          ref
              .read(topicChannelProvider(widget.topicId).notifier)
              .clearStatsUpdate();
        }

        // 3.1 "俺也一样" (shared_issue) 计数更新
        //   - 服务端广播包含 `count` 与 *操作用户的* userCreated
        //   - 接收端只接受 count；userCreated 不能覆写本地状态(因为对所有订阅者一致)
        //   - 自己点击的 toggle 响应已直接写入 detail,所以即便回声也只是同值刷新,幂等
        if (next.sharedIssueUpdate != null &&
            previous?.sharedIssueUpdate != next.sharedIssueUpdate) {
          final currentDetail = ref.read(topicDetailProvider(params)).value;
          if (currentDetail != null) {
            notifier.updateSharedIssue(
              next.sharedIssueUpdate!.count,
              currentDetail.userCreatedSharedIssue,
            );
          }
          ref
              .read(topicChannelProvider(widget.topicId).notifier)
              .clearSharedIssueUpdate();
        }

        // 4. 帖子级别更新（created/revised/deleted/liked 等）:
        // generation 变化 = 新一批(postUpdates 即该批全量,由频道层在
        // 微任务边界攒批)。批入口统一做去重与积压坍缩。
        if (next.postUpdatesGeneration !=
            (previous?.postUpdatesGeneration ?? 0)) {
          _handlePostUpdateBatch(notifier, next.postUpdates);
        }
      } catch (_) {
        // 面板销毁重建窗口期撞上推送，跳过这次更新。
      }
    });

    // 用户卡片/头像长按菜单发起的「只看某用户」请求。同话题叠开多页时
    // 只有最近激活的实例消费,避免底下的实例跟着重载。
    ref.listen(topicUserFilterRequestProvider, (previous, next) {
      if (next == null || next.seq == (previous?.seq ?? 0)) return;
      if (next.topicId != widget.topicId) return;
      if (TopicDetailNotifier.activeParamsFor(widget.topicId) != params) return;
      if (!context.mounted) return;
      if (next.username != null) {
        _handleShowUserOnly(next.username!);
      } else {
        _handleCancelFilter();
      }
    });

    // 预解析帖子 HTML
    ref.listen(topicDetailProvider(params), (previous, next) {
      if (!context.mounted) return;
      final detail = next.value;
      if (detail == null && _isOverlayVisibleNotifier.value) {
        _expandController.reset();
      }
      if (_selectingForShare && detail != null) {
        _shareSelection.refresh(
          detail.postStream.posts,
          ref.read(preferencesProvider).normalizedBlockedUsernames,
        );
      }
      // 记录话题标题到会话状态，供用户卡片「基于话题的私信」预填标题
      //
      // 平行视界下这个话题面板可能在 listener 触发的同一拍被压栈顶替
      // （比如刚点了头像跳资料，本面板从 detail 槽移到 master 槽，
      // key 变化导致 Element 被销毁重建）——`context.mounted` 检查和
      // 这次 provider 读取之间存在极短窗口，命中过
      // "Looking up a deactivated widget's ancestor is unsafe"（见
      // app_log.jsonl）。这里只是写会话态标题，面板都要没了就跳过，
      // 用 try-catch 兜底避免这条竞态崩掉整个交互。
      if (detail != null) {
        try {
          ref
              .read(topicSessionProvider(widget.topicId).notifier)
              .setTopicTitle(detail.title);
          _topicChannelSynced = true;
          ref
              .read(topicChannelProvider(widget.topicId).notifier)
              .subscribeTopicChannel(messageBusLastId: detail.messageBusLastId);
        } catch (_) {}
      }
      // 默认树形在首屏即进入骨架，详情到达后只做适用性判断，避免先画平铺。
      if (!_defaultNestedViewApplied && detail != null) {
        _defaultNestedViewApplied = true;
        final target = widget.scrollToPostNumber;
        final fromTop = target == null || target <= 1;
        final posts = detail.postStream.posts;
        final opMissingOrDeleted =
            fromTop &&
            posts.isNotEmpty &&
            (posts.first.postNumber != 1 || posts.first.isDeleted);
        if (detail.isPrivateMessage || opMissingOrDeleted) {
          _isNestedView = false;
          _nestedReadingSession.enabled = false;
          _nestedAutoEnabled = false;
          _nestedTargetPostNumber = null;
        }
        if (_nestedResumePosition == null &&
            (detail.lastReadPostNumber ?? 0) > 1) {
          // 兼容尚未保存本地树形落点的历史话题，仍需用户主动选择续读。
          _nestedResumePosition = NestedReadingPosition(
            postNumber: detail.lastReadPostNumber!,
            rootPostNumber: detail.lastReadPostNumber!,
          );
        }
      }
      // 与 _buildPostListContent 一致，用过滤后列表判断 1 楼是否存在
      final posts = detail == null
          ? null
          : _filteredDetail(detail).postStream.posts;
      if (posts != null && posts.isNotEmpty) {
        // 自动打开回复框（从草稿进入时）
        if (widget.autoOpenReply && !_autoOpenReplyHandled) {
          _autoOpenReplyHandled = true;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted) {
              // 先从状态源头清掉意图,再弹框:清晚了这一帧的重建又会命中
              widget.onAutoReplyConsumed?.call();
              // 如果指定了回复帖子编号，找到对应的帖子
              Post? replyToPost;
              if (widget.autoReplyToPostNumber != null) {
                replyToPost = posts
                    .where((p) => p.postNumber == widget.autoReplyToPostNumber)
                    .firstOrNull;
              }
              _handleReply(replyToPost);
            }
          });
        }

        // 自动打开编辑历史 modal(从编辑通知点击进入时)
        if (widget.initialRevisionPostNumber != null &&
            widget.initialRevisionNumber != null &&
            !_autoOpenRevisionHandled) {
          final targetPost = posts
              .where((p) => p.postNumber == widget.initialRevisionPostNumber)
              .firstOrNull;
          if (targetPost != null) {
            _autoOpenRevisionHandled = true;
            WidgetsBinding.instance.addPostFrameCallback((_) async {
              if (!mounted) return;
              await _jumpToPostInTopic(
                widget.initialRevisionPostNumber!,
                recordHistory: false,
              );
              if (!mounted) return;
              if (!context.mounted) return;
              await showPostRevisionSheet(
                context: context,
                postId: targetPost.id,
                initialRevision: widget.initialRevisionNumber,
              );
            });
          }
        }

        // 自动打开 AI 聊天面板（从会话历史进入时）
        if (widget.autoOpenAiChat && !_autoOpenAiChatHandled) {
          _autoOpenAiChatHandled = true;
          final topicDetail = next.value!;
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted) return;
            // 如果指定了会话 ID，先切换到该会话
            if (widget.initialSessionId != null) {
              ref
                  .read(topicAiChatProvider(widget.topicId).notifier)
                  .switchSession(widget.initialSessionId!);
            }
            final swipeMode = ref.read(preferencesProvider).aiSwipeEntry;
            if (swipeMode) {
              _pageController.animateToPage(
                1,
                duration: const Duration(milliseconds: 300),
                curve: Curves.easeOutCubic,
              );
            } else {
              _showAiAssistantSheet(topicDetail);
            }
          });
        }
      }
    });

    final searchState = ref.watch(topicSearchProvider(widget.topicId));
    final isSearchMode = searchState.isSearchMode;
    final hasActiveToolbar = isSearchMode || _selectingForShare;
    void exitActiveToolbar() {
      if (isSearchMode) {
        _handleSearchBack();
      } else if (_selectingForShare) {
        _cancelShareSelection();
      }
    }

    final hasAiModel = ref.watch(hasAvailableAiModelProvider);
    final useSwipeEntry = ref.watch(
      preferencesProvider.select((p) => p.aiSwipeEntry),
    );

    // 保持当前话题页内的 AI 状态存活，避免 BottomSheet 关闭后丢失
    // 已选模型、文本/生图模式和消息列表。离开话题页后仍由 autoDispose 释放。
    if (hasAiModel) {
      ref.watch(topicAiChatProvider(widget.topicId));
      ref.watch(topicSelectedAiModelProvider(widget.topicId));
      ref.watch(topicChatModeProvider(widget.topicId));
    }

    // 首次引导检查（仅滑动入口模式）
    if (useSwipeEntry && hasAiModel && !_aiGuideChecked && hasDetail) {
      _aiGuideChecked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          final prefs = ref.read(sharedPreferencesProvider);
          AiChatGuide.checkAndShow(prefs);
        }
      });
    }

    final scene = ref.watch(themeProvider.select((state) => state.pageScene));

    // AppBar 两个分支高度恒为 kToolbarHeight(搜索 AppBar 无 bottom,
    // 正常分支自身就是 PreferredSize(kToolbarHeight)),外层声明恒定
    // 高度后,内部随 detail 重建不影响 Scaffold 布局
    final topicScaffold = FluxScaffold(
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(FluxPageBar.standardHeight),
        child: Consumer(
          builder: (context, ref, _) {
            final detail = ref.watch(topicDetailProvider(params)).value;
            return _buildAppBar(
              theme: theme,
              detail: detail,
              notifier: notifier,
              sceneSurface: scene != null
                  ? theme.colorScheme.surfaceContainerLow
                  : null,
            );
          },
        ),
      ),
      body: ImageRefreshScope(
        revision: _imageRefreshRevision,
        child: Consumer(
          builder: (context, ref, _) {
            final detailAsync = ref.watch(topicDetailProvider(params));
            // 按页面自身宽度分档(平行视界右栏、窗口缩放都以实际宽度为准)
            return LayoutBuilder(
              builder: (context, constraints) => _buildBody(
                context,
                detailAsync,
                detailAsync.value,
                notifier,
                isLoggedIn,
                pageWidth: constraints.maxWidth,
                pageHeight: constraints.maxHeight,
              ),
            );
          },
        ),
      ),
    );

    // 快捷回复层挂在 Scaffold 之外：遮罩盖住整页（含顶栏），而不只是 body
    final topicPage = Stack(
      children: [
        ValueListenableBuilder<bool>(
          valueListenable: _replySession.presentedNotifier,
          child: topicScaffold,
          builder: (context, presented, child) => KeyboardInsetIsolation(
            active: !presented,
            child: child!,
          ),
        ),
        Positioned.fill(child: _buildBottomMenuLayer(params)),
        Positioned.fill(child: _buildQuickReplyLayer(params)),
      ],
    );

    // 无 AI 模型或非滑动入口模式：普通布局
    //
    // 平行视界：这是绝大多数话题（尤其私信——基本不会挂 AI 模型）走的
    // 分支，之前 EmbeddedStackScope 只包在下面"AI 滑动入口"那条分支里，
    // 导致常规话题/私信内部链接点击永远找不到嵌入面板、一直全屏 push
    // （实测确认：私信打开话题分栏正常，但点内部链接 EmbeddedStackScope
    // 始终为 null——根因就是这条分支从没被 EmbeddedStackScope 包过）。
    if (!hasAiModel || !useSwipeEntry) {
      return _wrapEmbeddedStack(
        LazyLoadScope(
          child: PaneProjectionBackBlocker(
            blocking: hasActiveToolbar,
            child: PopScope(
              canPop: !hasActiveToolbar,
              onPopInvokedWithResult: (bool didPop, dynamic result) {
                if (!didPop) exitActiveToolbar();
              },
              child: topicPage,
            ),
          ),
        ),
      );
    }

    // 滑动入口模式：PageView 包裹话题详情和 AI 聊天
    final pageViewScope = LazyLoadScope(
      child: ValueListenableBuilder<int>(
        valueListenable: _currentPageNotifier,
        builder: (context, currentPage, _) {
          final isOnAiPage = currentPage != 0;
          return PaneProjectionBackBlocker(
            blocking: hasActiveToolbar || isOnAiPage,
            child: PopScope(
              canPop: !hasActiveToolbar && !isOnAiPage,
              onPopInvokedWithResult: (bool didPop, dynamic result) {
                if (!didPop) {
                  if (isOnAiPage) {
                    _returnFromAiPage();
                  } else {
                    exitActiveToolbar();
                  }
                }
              },
              child: DirectionalPageView(
                controller: _pageController,
                physics: hasActiveToolbar
                    ? const NeverScrollableScrollPhysics()
                    : const ClampingScrollPhysics(),
                onPageChanged: (page) {
                  _currentPageNotifier.value = page;
                  // 离开 AI 页面时取消输入框焦点，防止返回时键盘意外弹出
                  if (page != 1) {
                    FocusManager.instance.primaryFocus?.unfocus();
                  }
                },
                children: [
                  _KeepAlivePage(child: topicPage),
                  _KeepAlivePage(
                    child: Consumer(
                      builder: (context, ref, _) {
                        final detail = ref
                            .watch(topicDetailProvider(params))
                            .value;
                        return AiChatPage(
                          topicId: widget.topicId,
                          detail: detail,
                          embedded: true,
                          onEscape: _returnFromAiPage,
                          onReplyToTopic: detail == null
                              ? null
                              : (imageMarkdown) {
                                  _pageController.animateToPage(
                                    0,
                                    duration: const Duration(milliseconds: 300),
                                    curve: Curves.easeOutCubic,
                                  );
                                  _replyWithAiImage(imageMarkdown);
                                },
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    return _wrapEmbeddedStack(pageViewScope);
  }

  /// 平行视界导航栈：内部链接点击时该压到哪个栈（首页话题栈还是私信栈
  /// 等），用 InheritedWidget 按实际 widget 树最近祖先解析，而不是全局
  /// 可变状态——IndexedStack 里首页跟私信的嵌入面板可能同时挂载，全局
  /// "当前活跃面板"标记会被互相踩掉（这是更早一版的 bug）。
  ///
  /// 两条 return 分支（AI 滑动入口 / 普通布局）都要包——之前只包了
  /// "AI 滑动入口"那条分支，绝大多数话题（尤其私信，基本不会挂 AI
  /// 模型）走的是普通布局分支，从没被包过，导致这些话题内部链接点击
  /// 永远找不到 EmbeddedStackScope、一直全屏 push（实测确认：日志显示
  /// 分栏本身没问题，但链接点击时 stackProvider 始终为 null——根因就是
  /// 这个分支漏包）。
  Widget _wrapEmbeddedStack(Widget child) {
    child = TopicReplyScope(
      topicId: widget.topicId,
      onReply: (sheetContext, target, {initialContent, quote}) {
        if (!mounted) return;
        // 窄屏仍在楼层详情上方打开完整编辑器，宽屏先让出被遮挡的停靠区。
        if (_dockedComposerEnabled) Navigator.of(sheetContext).pop();
        unawaited(
          _handleReply(
            target,
            quote: quote,
            initialContent: initialContent,
            forceFullEditor: true,
          ),
        );
      },
      child: child,
    );
    child = QuoteNavigationScope(
      topicId: widget.topicId,
      onJump: _jumpToPostInTopic,
      child: child,
    );
    child = InlinePostsScope(store: _inlinePostsStore, child: child);
    if (widget.embeddedMode) {
      return EmbeddedStackScope(
        stackProvider: widget.stackProvider ?? selectedTopicProvider,
        truncateOnPush: widget.truncateOnPush,
        child: child,
      );
    }
    if (widget.autoSwitchToMasterDetail) {
      return FullScreenPaneRestoreScope(
        stackProvider: widget.stackProvider ?? selectedTopicProvider,
        restoreCurrentPane: _restoreCurrentPaneToMasterDetail,
        child: child,
      );
    }
    return child;
  }

  void _replyWithAiImage(String imageMarkdown) {
    if (!mounted) return;
    unawaited(
      _handleReply(
        null,
        initialContent: '$imageMarkdown\n',
        forceFullEditor: true,
      ),
    );
  }

  void _showAiAssistantSheet(TopicDetail detail) {
    _isAiSheetOpen = true;
    // 在 modal 外部获取状态栏高度，因为 showModalBottomSheet 会清零 padding.top
    final topPadding = MediaQuery.of(context).padding.top;
    showAppBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: FluxSwatches.transparent,
      shortcutSurface: const ShortcutSurfaceConfig(
        id: ShortcutSurfaceIds.topicAiAssistant,
        triggerAction: ShortcutAction.toggleAiPanel,
        repeatBehavior: ShortcutSurfaceRepeatBehavior.toggle,
      ),
      builder: (sheetContext) => AiChatPage(
        topicId: widget.topicId,
        detail: detail,
        topPadding: topPadding,
        onReplyToTopic: (imageMarkdown) {
          // 关闭 AI Sheet（预览页已在内部自行关闭）
          Navigator.pop(sheetContext);
          _replyWithAiImage(imageMarkdown);
        },
      ),
    ).then((_) => _isAiSheetOpen = false);
  }

  Widget _buildBody(
    BuildContext context,
    AsyncValue<TopicDetail> detailAsync,
    TopicDetail? detail,
    TopicDetailNotifier notifier,
    bool isLoggedIn, {
    required double pageWidth,
    required double pageHeight,
  }) {
    final params = _params;
    final searchState = ref.watch(topicSearchProvider(widget.topicId));
    final isSearchMode = searchState.showingResults;
    // 宽屏阅读栏:帖子列两侧留白够放下目录(左)与阅读栏(右)时,阅读工具
    // 移到右侧常驻,底部不再放任何东西
    final railMode = pageWidth >= _readingRailMinWidth;
    _railMode = railMode;
    if (railMode && _bottomMenuSession.active) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _bottomMenuSession.close();
      });
    }
    _pageHeight = pageHeight;
    // 初始加载或切换模式时显示骨架屏
    // 注意：当 hasError 为 true 时，即使 isLoading 也为 true（AsyncLoading.copyWithPrevious 语义），
    // 也应该优先显示错误页面而不是骨架屏
    if (_isSwitchingMode) {
      final showHeaderSkeleton =
          widget.scrollToPostNumber == null || widget.scrollToPostNumber == 0;
      return _wrapWithConstraint(
        PostListSkeleton(withHeader: showHeaderSkeleton),
      );
    }

    // 进入转场未完成:先骨架(缓存命中时首帧物化真实列表会把大 build 帧
    // 砸进转场动画,见 _routeTransitionDone),completed 后下一帧再物化。
    if (!_routeTransitionDone) {
      final showHeaderSkeleton =
          widget.scrollToPostNumber == null || widget.scrollToPostNumber == 0;
      return _wrapWithConstraint(
        PostListSkeleton(withHeader: showHeaderSkeleton),
      );
    }

    if (detailAsync.isLoading && detail == null) {
      final showHeaderSkeleton =
          widget.scrollToPostNumber == null || widget.scrollToPostNumber == 0;
      return _wrapWithConstraint(
        PostListSkeleton(withHeader: showHeaderSkeleton),
      );
    }

    // 跳转中：等待包含目标帖子的新数据 - 显示骨架屏
    final jumpTarget = _controller.jumpTargetPostNumber;
    if (!_isNestedView && jumpTarget != null && detail != null) {
      final posts = detail.postStream.posts;
      // 检查目标帖子是否在当前加载的范围内
      final hasTarget =
          posts.isNotEmpty &&
          ((posts.first.postNumber <= jumpTarget &&
                  posts.last.postNumber >= jumpTarget) ||
              posts.any((post) => post.postNumber == jumpTarget));
      if (!hasTarget) {
        return _wrapWithConstraint(const PostListSkeleton(withHeader: false));
      }
    }

    Widget content = const SizedBox();

    if (detailAsync.hasError && detail == null) {
      // 错误页面
      content = CustomScrollView(
        slivers: [
          SliverErrorView(
            error: detailAsync.error!,
            onRetry: () => ref.refresh(topicDetailProvider(params)),
          ),
        ],
      );
    } else if (detail != null) {
      // 仅在顶栏能透出正文时向上补画，阅读锚点和手势仍以正文边界为准。
      final leadingPaintExtent =
          !widget.embeddedMode &&
              FluxAdaptive.isPortraitPhone(context) &&
              _readingBackground.showsContentBehind(context)
          ? _appBarExtent
          : 0.0;
      content = ShareSelectionScope(
        topicId: widget.topicId,
        selection: _selectingForShare ? _shareSelection : null,
        onStart: _sharePostAsImage,
        blocked: ref.read(preferencesProvider).normalizedBlockedUsernames,
        child: CalendarPostScope(
          detail: detail,
          onJump: _jumpToPostInTopic,
          onEdit: isLoggedIn ? _handleEdit : null,
          onReply: isLoggedIn && detail.canCreatePost
              ? (content) => _handleReply(null, initialContent: content, forceFullEditor: true)
              : null,
          onSaved: notifier.updatePost,
          child: FluxPlatformViewRegion(
            topBackdropExtent: _readingBackground.usesBlur(context)
                ? leadingPaintExtent
                : 0,
            child: _buildPostListContent(
              context,
              detail,
              notifier,
              isLoggedIn,
              railMode: railMode,
              leadingPaintExtent: leadingPaintExtent,
            ),
          ),
        ),
      );
    }

    // 只扩展搜索结果的视口。后台的阅读列表保持原来尺寸和楼层锚点。
    final searchInset = isSearchMode &&
            searchState.results.isNotEmpty &&
            !widget.embeddedMode &&
            FluxAdaptive.isPortraitPhone(context) &&
            _readingBackground.showsContentBehind(context)
        ? _appBarExtent
        : 0.0;
    return Stack(
      clipBehavior: searchInset > 0 ? Clip.none : Clip.hardEdge,
      children: [
        // 使用 Offstage 保持帖子列表存在但在搜索模式下隐藏，保留滚动位置
        ValueListenableBuilder<TopicProgressLoad?>(
          valueListenable: _controller.progressLoad,
          child: HeroClipInsetsScope(
            insetsBuilder: () {
              if (!mounted ||
                  detail == null ||
                  isSearchMode ||
                  railMode ||
                  _dockedComposer.isOpen ||
                  !_controller.showBottomBarNotifier.value) {
                return EdgeInsets.zero;
              }
              return EdgeInsets.only(
                bottom: TopicBottomBarMetrics.occupiedHeight(context),
              );
            },
            child: SelectionViewportInsetsScope(
              insetsBuilder: () {
                if (!mounted || detail == null || isSearchMode) {
                  return EdgeInsets.zero;
                }
                if (_dockedComposer.isOpen) {
                  return EdgeInsets.only(bottom: _dockedInset.value);
                }
                if (!railMode && _controller.showBottomBarNotifier.value) {
                  return EdgeInsets.only(
                    bottom: TopicBottomBarMetrics.occupiedHeight(context),
                  );
                }
                return EdgeInsets.zero;
              },
              child: content,
            ),
          ),
          builder: (context, load, child) => Stack(
            fit: StackFit.expand,
            children: [
              Offstage(offstage: isSearchMode || load != null, child: child),
              if (load != null && !isSearchMode)
                _wrapWithConstraint(const PostListSkeleton(withHeader: false)),
            ],
          ),
        ),

        // 搜索视图
        if (isSearchMode)
          Positioned.fill(
            top: -searchInset,
            child: TopicSearchView(
              key: ValueKey((searchState.query, searchState.resultsOffset)),
              topicId: widget.topicId,
              topInset: searchInset,
              onJumpToPost: (postNumber) {
                _searchFocusNode.unfocus();
                unawaited(_jumpToPostInTopic(postNumber));
              },
            ),
          ),

        // TopicDetailOverlay (Bottom Bar)
        // 滚动中高频变化的状态(底栏显隐、楼层号)以 ValueListenable 传入
        // 并在 Overlay 内部细粒度下沉;此外整个 Overlay 实例按输入签名
        // 缓存 —— 帖子信息更新(message bus / 分页)触发的整页 rebuild
        // 中,Overlay 消费的字段一般没变,直接复用实例整棵短路
        // (实测全量重建一次 4.5~8ms)。
        if (detail != null && !isSearchMode && !railMode)
          ListenableBuilder(
            listenable: _dockedComposer,
            child: _buildOverlayCached(detail, notifier, isLoggedIn),
            // 停靠编辑器占据帖子列底部时底栏让开
            builder: (context, child) =>
                Offstage(offstage: _dockedComposer.isOpen, child: child),
          ),

        // 宽屏阅读栏:帖子列右侧
        if (detail != null && !isSearchMode && railMode)
          _buildReadingRail(detail, notifier, isLoggedIn, pageWidth),

        // 宽屏停靠编辑器:帖子列底部,后面的帖子照常可用
        if (detail != null && _usesDockedComposer(railMode))
          _buildDockedComposer(detail, notifier, pageWidth),

        // 左侧有足够空间才显示常驻大纲，其余宽度只使用底栏浮动入口。
        if (railMode && detail != null && !isSearchMode && !_isNestedView)
          _buildTocLayer(pageWidth, pageHeight),

        // 展开期间拦截当前窗格的返回，收起动画结束才释放点击遮罩。
        if (!isSearchMode && detail != null)
          ValueListenableBuilder<bool>(
            valueListenable: _isOverlayVisibleNotifier,
            builder: (context, visible, _) {
              if (!visible) return const SizedBox.shrink();
              return PaneProjectionBackBlocker(
                blocking: true,
                child: PopScope(
                  canPop: false,
                  onPopInvokedWithResult: (didPop, _) {
                    if (!didPop) _dismissExpandedHeader();
                  },
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: GestureDetector(
                          onTap: _dismissExpandedHeader,
                          child: FadeTransition(
                            opacity: _expandController,
                            child: const ColoredBox(color: FluxSwatches.black54),
                          ),
                        ),
                      ),
                      Positioned(
                        top: 0,
                        left: 0,
                        right: 0,
                        child: SlideTransition(
                          position: _animation,
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: math.min(
                                pageHeight,
                                MediaQuery.sizeOf(context).height * 0.7,
                              ),
                            ),
                            child: FluxSurface(
                              color: FluxTheme.of(context).colorScheme.surface,
                              elevation: 0,
                              shape: RoundedSuperellipseBorder(
                                borderRadius: BorderRadius.vertical(
                                  bottom: context.shapes.radius(16),
                                ),
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: SafeArea(
                                top: false,
                                bottom: false,
                                child: SingleChildScrollView(
                                  child: TopicDetailHeader(
                                    detail: detail,
                                    expanded: true,
                                    onShowMembers: _showPrivateMessageMembers,
                                    headerKey: null,
                                    onVoteChanged: _handleVoteChanged,
                                    onNotificationLevelChanged: (level) =>
                                        _handleNotificationLevelChanged(
                                          notifier,
                                          level,
                                        ),
                                    onJumpToPost: _jumpToPostInTopic,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  /// 对 detail 应用本地屏蔽名单（带身份缓存）。
  ///
  /// build 与各 action（跳楼、翻页判断等）都要基于同一份过滤后列表做
  /// postIndex 数学，riverpod 状态实例与名单实例都未变时直接复用上次
  /// 结果，避免每次 read 都重新过滤。
  TopicDetail _filteredDetail(TopicDetail detail) {
    final blocked = _providerContainer
        .read(preferencesProvider)
        .normalizedBlockedUsernames;
    if (identical(_blockedFilterInput, detail) &&
        identical(_blockedFilterBlocked, blocked)) {
      return _blockedFilterOutput!;
    }
    final filtered = BlockedUserFilter.filterTopicDetail(detail, blocked);
    _blockedFilterInput = detail;
    _blockedFilterBlocked = blocked;
    _blockedFilterOutput = filtered;
    return filtered;
  }

  Widget _buildPostListContent(
    BuildContext context,
    TopicDetail detail,
    TopicDetailNotifier notifier,
    bool isLoggedIn, {
    required double leadingPaintExtent,
    bool railMode = false,
  }) {
    // 本地屏蔽过滤统一在此出口完成：页面内所有 postIndex（initialPostIndex/
    // dividerPostIndex/滚动映射）都基于同一份过滤后列表，语义天然一致。
    // watch 保证名单变化时整页重建。
    final blockedUsernames = ref.watch(
      preferencesProvider.select((p) => p.normalizedBlockedUsernames),
    );
    detail = _filteredDetail(detail);
    final posts = detail.postStream.posts;
    final hasFirstPost = posts.isNotEmpty && posts.first.postNumber == 1;

    // TOC 提取:签名守卫,重复调度零成本;post-frame 避免 build 期
    // notifyListeners。用过滤后 detail —— 段映射与滚动目标都基于它。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _tocController.updateTopic(detail);
      if (posts.isNotEmpty) _recordVisit(detail);
    });
    // read 而非 watch：sessionState 只用于合成 readPostNumbers 推给 controller,
    // 不驱动任何 UI(未读圆点由 PostItem 内部细粒度 Consumer 自行监听)。
    // watch 会让每次 timings 上报成功(markAsRead)都整页 rebuild;
    // session 变化时的推送由 build() 里的 ref.listen 承担。
    final sessionState = ref.read(topicSessionProvider(widget.topicId));

    if (posts.isNotEmpty) {
      final readPostNumbers = <int>{};
      for (final post in posts) {
        if (post.read) {
          readPostNumbers.add(post.postNumber);
        }
      }
      readPostNumbers.addAll(sessionState.readPostNumbers);
      _updateReadPostNumbers(readPostNumbers);
    }

    // 计算分割线位置（热门回复模式下不显示）
    int? dividerPostIndex;
    if (!notifier.isSummaryMode) {
      final lastRead = detail.lastReadPostNumber;
      final totalPosts = detail.postsCount;
      if (lastRead != null && lastRead > 3 && (totalPosts - lastRead) > 1) {
        for (int i = 0; i < posts.length; i++) {
          if (posts[i].postNumber > lastRead) {
            dividerPostIndex = i;
            break;
          }
        }
      }
    }

    // 目标楼层转换为分块索引，列表引擎在首帧布局时完成精确定位。
    if (!_isNestedView && !_controller.hasInitialScrolled && posts.isNotEmpty) {
      final target = _resolveInitialTarget(posts, dividerPostIndex);
      _controller.markInitialScrolled(
        target != null
            ? posts[target.index].postNumber
            : posts.first.postNumber,
      );
      if (target == null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_controller.isPositioned) {
            _controller.markPositioned();
          }
        });
      } else {
        // 定位前先按目标楼层预置进度条，避免数字从低楼层爬升
        _primeStreamIndexForInitialTarget(detail, posts, dividerPostIndex);
        _finalizeInitialPosition(
          highlightPostNumber: target.shouldHighlight
              ? posts[target.index].postNumber
              : null,
        );
      }
    }

    final initialPostIndex = _controller.findInitialPostIndex(posts);

    // 嵌套视图模式
    if (_isNestedView) {
      final nestedParams = NestedTopicParams(
        instanceId: _instanceId,
        topicId: widget.topicId,
        targetPostNumber: _nestedTargetPostNumber,
      );
      final nestedAsync = ref.watch(nestedTopicProvider(nestedParams));

      // 默认配置自动开启的树形加载失败(如一楼被删的 500):静默回落平铺,
      // 平铺流本来就在底下加载着,scrollToPostNumber 定位链路自然接管。
      // 手动切换失败仍显示错误页可重试。
      if (nestedAsync.hasError && _nestedAutoEnabled) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || !_isNestedView || !_nestedAutoEnabled) return;
          // context 定位(通知进入/页内跳转)失败:保存目标,回落平铺后接力。
          // 平铺初始定位只在 hasInitialScrolled 前跑一次,时序上未必接管。
          final pendingTarget = _nestedTargetPostNumber;
          setState(() {
            _isNestedView = false;
            _nestedReadingSession.enabled = false;
            _nestedTargetPostNumber = null;
          });
          _scheduleCheckTitleVisibility();
          if (pendingTarget != null && pendingTarget > 1) {
            unawaited(_jumpToPostInTopic(pendingTarget, recordHistory: false));
          }
          if (!_nestedFallbackNotified) {
            _nestedFallbackNotified = true;
            FluxMessenger.maybeOf(context)?.show(
              FluxMessage(content: Text(context.l10n.nested_fallbackToFlat)),
            );
          }
        });
      }

      final relocateToken = _nestedRelocateToken;
      Widget nestedView = nestedAsync.when(
        loading: () => PostListSkeleton(withHeader: true),
        error: (e, s) => _nestedAutoEnabled
            ? PostListSkeleton(withHeader: true)
            : ErrorView(
                error: e,
                stackTrace: s,
                onRetry: () =>
                    ref.invalidate(nestedTopicProvider(nestedParams)),
              ),
        data: (nestedState) => NestedPostList(
          leadingPaintExtent: leadingPaintExtent,
          key: ValueKey('nested-$_instanceId-${_nestedReadingStore.sortKey}'),
          controller: _nestedPostListController,
          railMode: railMode,
          nestedState: nestedState,
          onWithdrawPendingPost: isLoggedIn ? _handleWithdrawPending : null,
          onWithdrawAndEditPendingPost:
              isLoggedIn ? _handleWithdrawAndEditPending : null,
          params: nestedParams,
          session: _nestedReadingSession,
          resumePosition: (_nestedResumePosition?.postNumber ?? 0) > 1
              ? _nestedResumePosition
              : null,
          restorePosition: _nestedRestorePosition,
          fullTargetPostNumber: _nestedFullTarget,
          fullTargetPath: _nestedFullTargetPath,
          active:
              _isRouteVisible &&
              _isParentActive &&
              !ref.read(topicSearchProvider(widget.topicId)).showingResults,
          onViewportPostChanged: (postNumber) {
            if (!_controller.isPositioned) _controller.markPositioned();
            _controller.updateViewportPostNumber(postNumber);
            _observeReadingForJumpHistory();
            ref
                    .read(
                      detailScrollPositionProvider((
                        topicId: widget.topicId,
                        instanceId: _instanceId,
                      )).notifier,
                    )
                    .state =
                postNumber;
          },
          onPositionChanged: (position) =>
              _nestedReadingStore.save(widget.topicId, position),
          onResume: _resumeNestedReading,
          onFullTargetConsumed: () {
            if (relocateToken != _nestedRelocateToken) return;
            _nestedFullTarget = null;
            _nestedFullTargetPath = null;
            _nestedRestorePosition = null;
          },
          onPositioned: (succeeded) {
            if (relocateToken == _nestedRelocateToken) {
              _completeNestedJump(succeeded);
            }
          },
          detail: detail,
          blockedUsernames: blockedUsernames,
          topicId: widget.topicId,
          scrollController: _controller.scrollController,
          headerKey: _headerKey,
          hideHeaderTitle: widget.hideInlineHeaderTitle,
          isLoggedIn: isLoggedIn,
          onShowMembers: _showPrivateMessageMembers,
          onReply: _handleReply,
          onEdit: _handleEdit,
          onRefreshPost: _handleRefreshPost,
          onJumpToPost: _jumpToPostInTopic,
          onVoteChanged: _handleVoteChanged,
          onSharedIssueChanged: _handleSharedIssueChanged,
          onNotificationLevelChanged: (level) =>
              _handleNotificationLevelChanged(notifier, level),
          onSolutionChanged: _handleSolutionChanged,
          onQuoteSelection: isLoggedIn ? _handleQuoteSelection : null,
          onScrollNotification: _controller.handleScrollNotification,
          onVisiblePostsChanged: _updateVisiblePosts,
          relocateToken: _nestedRelocateToken,
          onViewFullTopic: _nestedTargetPostNumber != null
              ? _returnToFullNestedTopic
              : null,
          onViewParentContext: (postNumber) =>
              unawaited(_jumpToPostInTopic(postNumber)),
        ),
      );

      return _wrapWithConstraint(nestedView);
    }

    // typingUsers 的监听已下沉到 TopicPostList 内部的打字指示器 sliver，
    // presence 消息不再触发整个列表重建
    Widget scrollView = ValueListenableBuilder<int?>(
      valueListenable: _controller.selectedPostNumberNotifier,
      builder: (context, selectedPostNumber, _) {
        return ValueListenableBuilder<int?>(
          valueListenable: _controller.highlightNotifier,
          builder: (context, highlightPostNumber, _) {
            return TopicPostList(
              leadingPaintExtent: leadingPaintExtent,
              tocVisibleListenable: railMode ? null : _tocVisible,
              extraBottomInset: _usesDockedComposer(railMode)
                  ? _dockedInset
                  : null,
              trailingReplyEntry: railMode
                  ? TopicReplyEntry(
                      state: _replyEntryState(detail, isLoggedIn),
                      draftListenable: _replyDraftPreview,
                      onTap: _handleReplyEntryTap,
                    )
                  : null,
              detail: detail,
              scrollController: _controller.scrollController,
              listController: _controller.postListController,
              positionRevision: _controller.positionRevision,
              headerKey: _headerKey,
              hideHeaderTitle: widget.hideInlineHeaderTitle,
              canAssignPost:
                  PreloadedDataService().assignEnabled &&
                  (ref.read(currentUserProvider).value?.canAssign ?? false),
              selectedPostNumber: selectedPostNumber,
              highlightPostNumber: highlightPostNumber,
              highlightBoostUsername: widget.highlightBoostUsername,
              isLoggedIn: isLoggedIn,
              isActivitySort: notifier.isActivityMode,
              onAnswerSortChanged: (byActivity) =>
                  byActivity ? _handleShowByActivity() : _handleCancelFilter(),
              headingAnchorRegistry: _tocController.registry,
              onShowMembers: _showPrivateMessageMembers,
              hasMoreBefore: notifier.hasMoreBefore,
              hasMoreAfter: notifier.hasMoreAfter,
              loadingPreviousListenable: notifier.loadingPreviousListenable,
              loadingMoreListenable: notifier.loadingMoreListenable,
              loadMoreFailedListenable: notifier.loadMoreFailedListenable,
              loadPreviousFailedListenable:
                  notifier.loadPreviousFailedListenable,
              onRetryLoadMore: () => notifier.retryLoadMore(),
              onRetryLoadPrevious: () => notifier.retryLoadPrevious(),
              initialPostIndex: initialPostIndex,
              dividerPostIndex: dividerPostIndex,
              onFirstVisiblePostChanged: _updateStreamIndexForPostNumber,
              onReadingProgress: _controller.updateReadingPosition,
              onVisiblePostsChanged: _updateVisiblePosts,
              onScrollIndexMappingChanged: (mapping) =>
                  _controller.updateScrollIndexMapping(mapping, posts),
              onScrollIndexToPostNumberChanged:
                  _controller.updateScrollIndexToPostNumber,
              onPostSegmentRangesChanged: _controller.updatePostSegmentRanges,
              onJumpToPost: _jumpToPostInTopic,
              onReply: _handleReply,
              onEdit: _handleEdit,
              onShareAsImage: _sharePostAsImage,
              onRefreshPost: _handleRefreshPost,
              onVoteChanged: _handleVoteChanged,
              onSharedIssueChanged: _handleSharedIssueChanged,
              onNotificationLevelChanged: (level) =>
                  _handleNotificationLevelChanged(notifier, level),
              onSolutionChanged: _handleSolutionChanged,
              onQuoteSelection: isLoggedIn ? _handleQuoteSelection : null,
              onQuoteImage: isLoggedIn ? _handleImageQuote : null,
              onScrollNotification: _controller.handleScrollNotification,
              onLayoutChanged: _onScroll,
              onPointerScroll: _controller.handlePointerScroll,
              onFillGapBefore: (postId) => notifier.fillGapBefore(postId),
              onFillGapAfter: (postId) => notifier.fillGapAfter(postId),
              onExpandHiddenPost: (postId) => notifier.expandHiddenPost(postId),
              useReplyDialog: notifier.isTopLevelMode,
              onShowPostDetail: (post) => showPostRepliesSheet(
                context: context,
                post: post,
                topicId: widget.topicId,
                topicTitle: detail.title,
                isPrivateMessageTopic: detail.isPrivateMessage,
                isPmWithNonHumanUser: detail.pmWithNonHumanUser,
                onJumpToPost: _jumpToPostInTopic,
              ),
              onWithdrawPendingPost: isLoggedIn ? _handleWithdrawPending : null,
              onWithdrawAndEditPendingPost: isLoggedIn
                  ? _handleWithdrawAndEditPending
                  : null,
            );
          },
        );
      },
    );

    scrollView = DesktopRefreshIndicator(
      refreshNotifier: widget.embeddedMode
          ? detailRefreshNotifier
          : desktopRefreshNotifier,
      onRefresh: _handleRefresh,
      notificationPredicate: (notification) {
        if (!hasFirstPost) return false;
        if (notification.depth != 0) return false;
        return true;
      },
      child: scrollView,
    );

    // 使用 ValueListenableBuilder 隔离定位状态变化，避免整页重建
    // 使用 child 参数避免 scrollView 重建
    return ValueListenableBuilder<bool>(
      valueListenable: _controller.isPositionedNotifier,
      builder: (context, isPositioned, child) {
        return Opacity(opacity: isPositioned ? 1.0 : 0.0, child: child);
      },
      child: scrollView,
    );
  }
}

class _AiAssistantActionIcon extends StatelessWidget {
  const _AiAssistantActionIcon({required this.isGenerating});

  final bool isGenerating;

  @override
  Widget build(BuildContext context) {
    if (!isGenerating) {
      return AppIcon(AppIcons.assistant);
    }

    final color = IconTheme.of(context).color;
    return SizedBox(
      width: 24,
      height: 24,
      child: Stack(
        alignment: Alignment.center,
        children: [
          FluxSpinner(size: 22, color: color),
          AppIcon(AppIcons.assistant, size: 13, color: color),
        ],
      ),
    );
  }
}

/// 保持 PageView 子页面存活，防止离屏时 state 被销毁导致滚动位置丢失
class _KeepAlivePage extends StatefulWidget {
  final Widget child;
  const _KeepAlivePage({required this.child});

  @override
  State<_KeepAlivePage> createState() => _KeepAlivePageState();
}

class _KeepAlivePageState extends State<_KeepAlivePage>
    with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}
