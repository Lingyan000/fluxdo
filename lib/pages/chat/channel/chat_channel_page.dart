import 'package:flutter/widgets.dart';
import 'package:fluxdo/utils/avatar_url.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:app_icons/app_icons.dart';
import 'package:chat_bottom_container/chat_bottom_container.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';
import 'package:positioned_sliver_list/positioned_sliver_list.dart';

import '../../../l10n/s.dart';
import '../../../models/chat/chat_channel.dart';
import '../../../models/chat/chat_message.dart';
import '../../../models/mention_user.dart';
import '../../../models/template.dart';
import '../../../providers/chat/chat_channels_provider.dart';
import '../../../providers/chat/chat_messages_provider.dart';
import '../../../providers/chat/chat_typing_provider.dart';
import '../../../providers/discourse_providers.dart';
import '../../../providers/download_provider.dart';
import '../../../providers/message_bus/models.dart' show TypingUser;
import '../../../services/discourse_cache_manager.dart';
import '../../../services/emoji_handler.dart';
import '../../../services/toast_service.dart';
import '../../../utils/chat_action_feedback.dart';
import '../../../utils/adaptive_menu.dart';
import '../../../utils/dialog_utils.dart';
import '../../../utils/fluxdo_render_callbacks.dart';
import '../../../utils/platform_utils.dart';
import '../../../utils/emoji_shortcodes.dart';
import '../../../utils/time_utils.dart';
import '../../../utils/url_helper.dart';
import '../../../widgets/common/app_bottom_sheet.dart';
import '../../../widgets/common/hero_image.dart';
import '../../../widgets/common/emoji_text.dart';
import '../../../widgets/common/error_view.dart';
import '../../../widgets/post/post_item/render_parse_cache.dart';
import '../../../widgets/common/height_reporter.dart';
import '../../../widgets/common/positioned_stream_list.dart';
import '../../../widgets/common/relative_time_text.dart';
import '../../../widgets/common/radial_long_press_menu.dart';
import '../../../widgets/common/smart_avatar.dart';
import '../../../widgets/common/scroll_image_loader.dart';
import '../../../widgets/layout/fab_appearance.dart';
import '../../../widgets/user/avatar_action_menu.dart';
import '../../../widgets/user/user_card.dart';
import '../../../widgets/markdown_editor/emoji_popover.dart';
import '../../../widgets/markdown_editor/emoji_sticker_panel.dart';
import '../../../widgets/markdown_editor/markdown_renderer.dart';
import '../../../widgets/markdown_editor/image_upload_dialog.dart';
import '../../../widgets/markdown_editor/composer_submit_button.dart';
import '../../../widgets/markdown_editor/uploads/task_controller.dart';
import '../../../widgets/markdown_editor/uploads/upload_task_panel.dart';
import '../../image_viewer_page.dart';
import '../chat_list_page.dart' show ChatChannelAvatar, chatPreviewText;
import '../chat_channel_info_page.dart';
import '../chat_flag_sheet.dart';
import 'chat_composer_controller.dart';
import '../chat_search_page.dart';

import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';

import 'chat_message_menu.dart';

part '_chat_composer.dart';
part '_chat_widgets.dart';
part '_message_bubble.dart';
part '_message_rows.dart';
part '_message_list.dart';

/// 聊天窗:气泡流 + 底部常驻输入条
///
/// 视觉对齐 AiChatMessageItem(气泡)与 AiChatInput(输入条)。
/// [threadId] 非空时为 thread 面板形态:同一套气泡流,数据/订阅/发送
/// 全走 thread 维度,标题显示"消息串"。
class ChatChannelPage extends ConsumerStatefulWidget {
  final int channelId;

  /// 刚从浏览页进入时，频道列表与首屏消息可能都还在同步。
  final ChatChannel? initialChannel;
  final int? threadId;

  /// 非空:首屏锚点定位到这条消息并高亮(通知/链接直达)
  final int? initialMessageId;

  /// 桌面双栏嵌入形态:返回键走 [onEmbeddedBack] 而非 Navigator pop
  final bool embeddedMode;
  final VoidCallback? onEmbeddedBack;

  const ChatChannelPage({
    super.key,
    required this.channelId,
    this.initialChannel,
    this.threadId,
    this.initialMessageId,
    this.embeddedMode = false,
    this.onEmbeddedBack,
  });

  @override
  ConsumerState<ChatChannelPage> createState() => _ChatChannelPageState();
}

class _ChatChannelPageState extends ConsumerState<ChatChannelPage>
    with WidgetsBindingObserver {
  late final ProviderContainer _providerContainer;
  final ScrollController _scrollController = ScrollController(
    keepScrollOffset: false,
  );
  final ListController _listController = ListController();
  bool _positioningMessage = false;
  int? _targetMessageId;
  int? _targetMessageIndex;
  Future<void>? _targetMessageDone;
  final ChatComposerController _inputController = ChatComposerController();
  final FocusNode _inputFocus = FocusNode();
  bool _canSend = false;

  /// 编辑态:非空表示输入条在编辑这条消息
  ChatMessage? _editing;

  /// 回复态:非空表示发送时带 in_reply_to_id
  ChatMessage? _replyingTo;

  /// 正在输入上报器(击键 enter presence,5s 静默/发送时 leave;
  /// hide_presence 用户完全静默)
  late final ChatTypingReporter _typingReporter = ChatTypingReporter(
    () => _providerContainer.read(discourseServiceProvider),
    widget.channelId,
    isEnabled: () => ref.read(currentUserProvider).value?.hidePresence != true,
  );

  /// 高亮的消息 id(定位跳转落点,3s 后淡出)
  int? _highlightedMessageId;

  /// 换窗口请求在途(盖整屏转圈;只在请求期间为 true,定位阶段已复位)
  bool _jumping = false;

  /// 跳转重入闸门(连点横幅时后一次直接忽略,不打断前一次)
  bool _jumpLock = false;

  /// 消息视口内的遮挡包含浮动顶栏和置顶横幅。实色栏已由页面布局避让。
  double _pinnedBannerHeight = 0;
  double _messageTopInset = 0;
  final _scrolledUnder = ValueNotifier(false);

  /// 首屏锚点是否已收尾(ref.listen 只在状态变化时 fire,provider 已有
  /// 数据时不会回调,故 build 里也补一次判定,由这个标志去重)
  bool _settledAnchor = false;

  /// 活动锚点(进入时=widget.initialMessageId;"回到最新"时清空并原地
  /// 换 provider key 重载,不再整页路由替换)
  int? _anchorMessageId;

  /// 频道置顶消息(站点开 chat_pinned_messages 才有;进频道拉一次,
  /// pin/unpin 广播增量维护);多条时横幅点击轮换
  List<ChatMessage> _pins = const [];
  int _pinCursor = 0;

  /// 已展开的删除消息 id(官方口径:连续删除段折叠成一行,点击整段展开)
  final Set<int> _expandedDeletedIds = {};
  Timer? _highlightTimer;

  /// 每次改选都保留独立快照，异步操作完成时只退出发起它的那次选择。
  Set<int> _selectedIds = const {};
  bool get _selecting => _selectedIds.isNotEmpty;
  bool _selectionBusy = false;

  /// 离开最新消息一侧时显示"回到底部"浮钮。
  /// 离底跟踪之外,滚动进行中标志:桌面 hover 工具条在滚动时抑制,
  /// 否则光标不动、气泡从下面划过,onEnter/onExit 连环触发 → 工具条
  /// 在不同消息上反复闪现(用户点名)。滚动停止 160ms 后复位。
  bool _awayFromBottom = false;
  final ValueNotifier<bool> _scrolling = ValueNotifier<bool>(false);
  Timer? _scrollIdleTimer;

  static const _pastLoadDistance = 300.0;
  static const _futureLoadDistance = 200.0;
  static const _paginationReleaseDistance = 100.0;

  bool _userScrolling = false;
  bool _pastLoadArmed = true;
  bool _futureLoadArmed = true;

  /// 跨双向请求互斥，并覆盖响应落地后的布局帧。
  bool _paginationInFlight = false;

  /// 悬浮输入条实占高度(卡 + 安全区 + 键盘/表情面板占位)。
  /// 输入条是浮在消息流之上的(TG 口径:内容能滚到它下面),父级量不到
  /// 这个数,由 HeightReporter 在输入条布局后回传;列表拿它做底部避让、
  /// "回到底部"浮钮拿它定位。
  ///
  /// 走 ValueNotifier 而非 setState:键盘弹出期间这个值逐帧在变,setState
  /// 会把整页(含列表 delegate)重建一遍。
  final ValueNotifier<double> _composerHeight = ValueNotifier<double>(0);

  /// 草稿:击键节流上报(对齐网页版 drafts 自动保存);进场回填
  Timer? _draftDebounce;
  String _lastSavedDraft = '';

  /// 已读上报去抖(官方 READ_INTERVAL_MS=1s:滚动/新消息触发都走它)
  Timer? _readDebounce;

  /// 前台判定(官方 userIsPresent):后台时不上报,回前台补报
  bool _userPresent = true;

  /// 列表 key:量各消息行相对视口的位置(可见已读口径)
  GlobalKey _listKey = GlobalKey();

  /// composer key:返回键先收表情面板再退页(编辑器同款拦截)
  final GlobalKey<_ChatComposerState> _composerKey = GlobalKey();

  /// composer 面板开合(canPop 驱动:必须是页面级状态,composer 内部
  /// setState 不重建页面,快照会失真导致返回键直接退页)
  bool _composerPanelOpen = false;

  @override
  void initState() {
    super.initState();
    // dispose 中的已读、草稿和输入状态收尾不能再通过 WidgetRef 读取。
    _providerContainer = ProviderScope.containerOf(context, listen: false);
    WidgetsBinding.instance.addObserver(this);
    _scrollController.addListener(_onScroll);
    _listController.itemPositions.addListener(_scheduleMarkRead);
    _inputController.addListener(() {
      final canSend = _inputController.text.trim().isNotEmpty;
      if (canSend != _canSend) setState(() => _canSend = canSend);
      if (_inputController.text.isNotEmpty) _typingReporter.onTyping();
      _scheduleDraftSave();
    });
    // 定位模式:锚点窗口由 provider key 带着首屏拉,滚动+高亮等首屏就绪
    // 后统一走 _settleOnMessage(高亮不在这里起,否则 3s 计时会在网络
    // 返回前就跑完,用户看不到落点)
    _anchorMessageId = widget.initialMessageId;
    if (widget.threadId == null) _loadPins();
    _restoreDraft();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // 离开频道立即补报一次(官方 teardown 同款;去抖窗口内的滚动不丢)
    _readDebounce?.cancel();
    _reportVisibleRead();
    _typingReporter.dispose();
    _highlightTimer?.cancel();
    _scrollIdleTimer?.cancel();
    _scrolling.dispose();
    _scrolledUnder.dispose();
    _composerHeight.dispose();
    _draftDebounce?.cancel();
    // 退出即存(不等节流窗口;编辑态不算草稿)
    if (_editing == null && _inputController.text != _lastSavedDraft) {
      _persistDraft(_inputController.text);
    }
    _listController.itemPositions.removeListener(_scheduleMarkRead);
    _listController.dispose();
    _scrollController.dispose();
    _inputController.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final present = state == AppLifecycleState.resumed;
    if (present && !_userPresent) {
      _userPresent = true;
      // 回前台补报(官方 onUserPresent 同款)
      _scheduleMarkRead();
    } else {
      _userPresent = present;
    }
  }

  /// 进场回填草稿:current_user.chat_drafts 只在登录时下发一次,
  /// 本会话内新存的草稿以服务端为准——这里只做冷启动回填,够用
  void _restoreDraft() {
    final drafts = ref.read(currentUserProvider).value?.chatDrafts;
    if (drafts == null) return;
    final match = drafts.where((d) {
      final sameChannel = d['channel_id'] == widget.channelId;
      final draftThreadId = d['thread_id'] as int?;
      return sameChannel && draftThreadId == widget.threadId;
    }).firstOrNull;
    final dataRaw = match?['data'];
    if (dataRaw is! String || dataRaw.isEmpty) return;
    try {
      final data = jsonDecode(dataRaw) as Map<String, dynamic>;
      final message = data['message'] as String?;
      if (message != null &&
          message.isNotEmpty &&
          _inputController.text.isEmpty) {
        _inputController.text = message;
        _lastSavedDraft = message;
      }
    } catch (_) {
      // 草稿损坏静默忽略
    }
  }

  void _scheduleDraftSave() {
    if (_editing != null) return; // 编辑态不覆盖草稿
    _draftDebounce?.cancel();
    _draftDebounce = Timer(const Duration(seconds: 2), () {
      final text = _inputController.text;
      if (text == _lastSavedDraft) return;
      _persistDraft(text);
    });
  }

  void _persistDraft(String text) {
    _lastSavedDraft = text;
    unawaited(
      _providerContainer
          .read(discourseServiceProvider)
          .saveChatDraft(
            widget.channelId,
            threadId: widget.threadId,
            data: text.trim().isEmpty ? null : {'message': text},
          ),
    );
  }

  void _flashHighlight(int messageId) {
    _highlightTimer?.cancel();
    setState(() => _highlightedMessageId = messageId);
    _highlightTimer = Timer(const Duration(seconds: 3), () {
      if (mounted) setState(() => _highlightedMessageId = null);
    });
  }

  /// 跳到某条消息:已在窗口内→滚动+高亮;窗口外→整页按锚点重进
  Future<void> _loadPins() async {
    try {
      final pins = await ref
          .read(discourseServiceProvider)
          .getChannelPins(widget.channelId);
      if (!mounted) return;
      setState(() {
        _pins = pins;
        _pinCursor = 0;
      });
      // 打开频道即视为看过置顶(顶栏徽记语义,静默失败无害)
      if (pins.isNotEmpty) {
        unawaited(
          ref
              .read(discourseServiceProvider)
              .markChannelPinsRead(widget.channelId)
              .catchError((_) {}),
        );
      }
    } catch (_) {
      // 站点未开 chat_pinned_messages 时 404,静默
    }
  }

  /// pin/unpin 广播落到消息流后,横幅列表跟着增删
  void _syncPinsFromMessages(List<ChatMessage> messages) {
    var changed = false;
    final pins = [..._pins];
    for (final m in messages) {
      final index = pins.indexWhere((p) => p.id == m.id);
      if (m.pinned && index < 0) {
        pins.add(m);
        changed = true;
      } else if (!m.pinned && index >= 0) {
        pins.removeAt(index);
        changed = true;
      } else if (index >= 0) {
        pins[index] = m;
      }
    }
    if (changed && mounted) {
      setState(() {
        _pins = pins;
        if (_pinCursor >= pins.length) _pinCursor = 0;
      });
    }
  }

  /// 在当前窗口按索引定位，跨窗口先加载目标附近的消息。
  Future<void> _jumpToMessage(int messageId) async {
    if (_jumpLock) return;
    setState(() => _jumpLock = true);
    try {
      final state = ref.read(chatMessagesProvider(_streamKey)).value;
      final inWindowNow =
          state?.messages.any((m) => m.id == messageId) ?? false;
      // 只有真要请求才盖转圈:已在窗口内时盖一下再撤是无谓闪烁
      if (!inWindowNow) setState(() => _jumping = true);
      try {
        final inWindow = await _notifier.loadWindowAround(messageId);
        if (!mounted) return;
        if (!inWindow) {
          // 服务端锚点窗口里没有它:多半已被删除
          ToastService.showError(S.current.error_notFoundOrDeleted);
          return;
        }
      } catch (_) {
        // 换窗口失败(网络等):旧窗口没动,提示一下即可
        if (mounted) ToastService.showError(S.current.error_loadFailed);
        return;
      } finally {
        // 撤转圈必须在定位之前:转圈盖着时列表是卸载状态,
        // 列表控制器尚未挂载，无法定位目标
        if (_jumping) {
          if (mounted) {
            setState(() => _jumping = false);
          } else {
            _jumping = false;
          }
        }
      }
      if (!inWindowNow) {
        setState(() {
          // 快请求可能没有绘制过 loading，同样需要重建滚动原点。
          _listKey = GlobalKey();
        });
      }
      await _settleOnMessage(messageId);
    } finally {
      if (mounted) setState(() => _jumpLock = false);
    }
  }

  /// 引擎直接物化目标行，并在绘制前完成定位。
  Future<void> _settleOnMessage(int messageId) async {
    await SchedulerBinding.instance.endOfFrame;
    if (!mounted || !_listController.isAttached) return;
    final messages = ref.read(chatMessagesProvider(_streamKey)).value?.messages;
    final index =
        messages?.indexWhere((message) => message.id == messageId) ?? -1;
    if (index < 0) return;
    setState(() => _positioningMessage = true);
    try {
      _targetMessageId = messageId;
      _remapTargetMessage(messages!);
      while (mounted && _targetMessageId == messageId) {
        final done = _targetMessageDone;
        await done;
        if (identical(done, _targetMessageDone)) break;
      }
      if (!mounted || _targetMessageId != messageId) return;
      _flashHighlight(messageId);
      _onScroll();
    } finally {
      _targetMessageId = null;
      _targetMessageIndex = null;
      _targetMessageDone = null;
      if (mounted) setState(() => _positioningMessage = false);
    }
  }

  void _remapTargetMessage(List<ChatMessage> messages) {
    final target = _targetMessageId;
    if (target == null || !_listController.isAttached) return;
    final messageIndex = messages.indexWhere((message) => message.id == target);
    if (messageIndex < 0) {
      _targetMessageId = null;
      _listController.cancelPositioning();
      return;
    }
    final index = messages.length - messageIndex;
    if (index == _targetMessageIndex) return;
    _targetMessageIndex = index;
    _targetMessageDone = _listController.jumpToIndex(
      index,
      alignment: 1,
      offset: -_messageTopInset,
      targetRectResolver: (_, item) => Rect.fromLTWH(0, 0, item.size.width, 0),
    );
  }

  /// 会话内搜索(channel_id 限定,点结果锚点跳转)
  void _openInChannelSearch() {
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) => ChatSearchPage(channelId: widget.channelId),
      ),
    );
  }

  /// AI 总结近期消息:选时间档 → 请求 → 弹层渲染 markdown
  Future<void> _summarize() async {
    const options = [1, 3, 6, 12, 24, 72, 168];
    final since = await AppBottomSheet.show<int>(
      context: context,
      title: S.current.chat_summarize,
      showCloseButton: false,
      contentPadding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
      builder: (sheetContext) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final h in options)
            FluxListRow(
              title: Text(
                h < 24
                    ? sheetContext.l10n.chat_summarizeHours(h)
                    : sheetContext.l10n.chat_summarizeDays(h ~/ 24),
              ),
              onTap: () => Navigator.pop(sheetContext, h),
            ),
        ],
      ),
    );
    if (since == null || !mounted) return;
    // 拖动弹层会重建内容，只在首次打开和主动重试时生成摘要。
    final service = ref.read(discourseServiceProvider);
    final channelId = widget.channelId;
    Future<String> summarize() =>
        service.summarizeChatChannel(channelId, sinceHours: since);
    Future<String>? future;
    unawaited(
      AppBottomSheet.showDraggable<void>(
        context: context,
        title: S.current.chat_summarize,
        initialSize: 0.6,
        scrollBody: (_, scrollController, topInset) => StatefulBuilder(
          builder: (_, update) => FutureBuilder<String>(
            future: future ??= summarize(),
            builder: (futureContext, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return FluxSheetPlaceholder(
                  controller: scrollController,
                  topInset: topInset,
                  child: const FluxSpinner(),
                );
              }
              final summary = snapshot.data ?? '';
              if (snapshot.hasError || summary.trim().isEmpty) {
                final l = futureContext.l10n;
                return FluxSheetPlaceholder(
                  controller: scrollController,
                  topInset: topInset,
                  child: FluxEmptyState(
                    icon: AppIcon(AppIcons.cloudOff),
                    title: snapshot.hasError
                        ? chatActionErrorMessage(
                            snapshot.error!,
                            l.chat_summaryFailed,
                          )
                        : l.chat_summaryFailed,
                    action: FluxButton(
                      onPressed: () => update(() => future = null),
                      child: Text(l.common_retry),
                    ),
                  ),
                );
              }
              return SingleChildScrollView(
                controller: scrollController,
                padding: EdgeInsets.fromLTRB(16, topInset + 4, 16, 24),
                child: MarkdownBody(data: summary),
              );
            },
          ),
        ),
      ),
    );
  }

  ChatChannel? get _initialChannel =>
      widget.initialChannel?.id == widget.channelId ? widget.initialChannel : null;

  /// 优先使用持续接收推送的列表，其次取本次消息流和打开页面时的快照。
  ChatChannel? _findChannel() {
    final channels = _providerContainer.read(chatChannelsProvider).value;
    return channels?.channelById(widget.channelId) ??
        _providerContainer.read(chatMessagesProvider(_streamKey)).value?.channel ??
        _initialChannel;
  }

  ChatStreamKey get _streamKey => (
    channelId: widget.channelId,
    threadId: widget.threadId,
    targetMessageId: _anchorMessageId,
  );

  ChatMessagesNotifier get _notifier =>
      _providerContainer.read(chatMessagesProvider(_streamKey).notifier);

  bool _onScrollNotification(ScrollNotification notification) {
    // 消息内的代码块、横向附件等滚动不参与聊天分页。
    if (notification.depth != 0 || notification.metrics.axis != Axis.vertical) {
      return false;
    }

    if ((notification is ScrollStartNotification &&
            notification.dragDetails != null) ||
        (notification is UserScrollNotification &&
            notification.direction != ScrollDirection.idle &&
            !_userScrolling)) {
      _userScrolling = true;
      _targetMessageId = null;
      _listController.cancelPositioning();
      _pastLoadArmed = true;
      _futureLoadArmed = true;
    } else if (notification is ScrollEndNotification) {
      _userScrolling = false;
    }

    if (!_userScrolling || _jumpLock || _jumping) return false;
    final delta = switch (notification) {
      ScrollUpdateNotification() => notification.scrollDelta ?? 0,
      OverscrollNotification() => notification.overscroll,
      _ => 0.0,
    };
    if (delta == 0) return false;

    // 回弹的像素位移会反向，但用户意图没有变，不能借此加载另一端。
    final direction = _scrollController.position.userScrollDirection;
    if ((delta > 0 && direction != ScrollDirection.reverse) ||
        (delta < 0 && direction != ScrollDirection.forward)) {
      return false;
    }

    final metrics = notification.metrics;
    // 离开边缘后才重新允许同一次手势加载；短页/失败时留在边缘，
    // 需下一次主动滚动重试，避免回弹或布局修正接连翻页。
    if (metrics.extentAfter > _pastLoadDistance + _paginationReleaseDistance) {
      _pastLoadArmed = true;
    }
    if (metrics.extentBefore >
        _futureLoadDistance + _paginationReleaseDistance) {
      _futureLoadArmed = true;
    }

    if (_paginationInFlight) return false;
    final state = ref.read(chatMessagesProvider(_streamKey)).value;
    if (state == null || state.loadingPast || state.loadingFuture) return false;

    // reverse:true：正向位移接近历史，负向位移接近最新。
    if (delta > 0 &&
        metrics.extentAfter < _pastLoadDistance &&
        _pastLoadArmed &&
        state.canLoadMorePast) {
      _pastLoadArmed = false;
      unawaited(_loadPage(past: true));
    } else if (delta < 0 &&
        metrics.extentBefore < _futureLoadDistance &&
        _futureLoadArmed &&
        state.canLoadMoreFuture) {
      _futureLoadArmed = false;
      unawaited(_loadPage(past: false));
    }
    return false;
  }

  Future<void> _loadPage({required bool past}) async {
    if (_paginationInFlight) return;
    _paginationInFlight = true;
    try {
      final notifier = _notifier;
      await (past ? notifier.loadPast() : notifier.loadFuture());
      // provider 的 loading 在响应返回时复位，此时新列表还未布局。
      // 等边界更新后再放开请求，防止沿用旧 maxScrollExtent 连翻。
      if (mounted) await SchedulerBinding.instance.endOfFrame;
    } finally {
      if (mounted) setState(() => _paginationInFlight = false);
    }
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    // 已读上报(官方口径:滚动即触发,1s 去抖,报视口内可见的最新消息
    // ——历史区渐进推进,不只贴底才报)
    _scheduleMarkRead();
    _updateScrollEdges(position);
    // 滚动进行中:抑制 hover 工具条;停止 160ms 后复位
    if (!_scrolling.value) _scrolling.value = true;
    _scrollIdleTimer?.cancel();
    _scrollIdleTimer = Timer(const Duration(milliseconds: 160), () {
      _scrolling.value = false;
    });
  }

  void _updateScrollEdges(ScrollMetrics metrics) {
    // 倒序列表首次贴底时没有滚动事件，首帧和内容增减也要从布局指标同步。
    _scrolledUnder.value = metrics.extentAboveViewport > 0;
    final away = metrics.extentBefore > 600;
    if (away != _awayFromBottom) {
      setState(() => _awayFromBottom = away);
    }
  }

  Future<void> _scrollToLatest({bool animate = false}) async {
    if (!_listController.isAttached) return;
    if (animate) {
      await _listController.scrollToIndex(
        0,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    } else {
      await _listController.jumpToIndex(0);
    }
  }

  /// 回到最新:窗口含最新页直接滚底;不含最新页(锚点定位/往新翻页
  /// 未到底)时清锚点原地重载——provider key 变化自动拉最新窗口,
  /// 页面路由不动(旧版整页 pushReplacement 有转场闪断)
  void _jumpToLatest() {
    if (_jumpLock) return;
    final state = ref.read(chatMessagesProvider(_streamKey)).value;
    if (state != null && !state.canLoadMoreFuture) {
      unawaited(_scrollToLatest(animate: true));
      return;
    }
    setState(() {
      _listKey = GlobalKey();
    });
    if (_anchorMessageId != null) {
      // key 变化 → 新 provider 按 fetchFromLastRead 拉最新窗口
      setState(() => _anchorMessageId = null);
    } else {
      // 无锚点但窗口不含最新页:同 key 强制重载
      ref.invalidate(chatMessagesProvider(_streamKey));
    }
  }

  Future<void> _send({List<int> uploadIds = const []}) async {
    final text = _inputController.text;
    if (text.trim().isEmpty && uploadIds.isEmpty) return;
    _typingReporter.stop();
    // 发送即清草稿意图:服务端发送成功会自动清 draft 记录,本地只需
    // 取消待发的节流保存并同步基线
    _draftDebounce?.cancel();
    _lastSavedDraft = '';

    // 编辑态:提交编辑而不是发新消息
    final editing = _editing;
    if (editing != null) {
      _inputController.clear();
      setState(() => _editing = null);
      try {
        await _notifier.edit(editing.id, text);
      } catch (e) {
        if (mounted) {
          // 编辑失败:恢复编辑态让用户重试,不丢草稿
          _inputController.text = text;
          setState(() => _editing = editing);
        }
      }
      return;
    }

    final replyTo = _replyingTo;
    _inputController.clear();
    if (replyTo != null) setState(() => _replyingTo = null);
    // 发送后滚回最新消息；双向列表的下边界会随较新页扩展。
    unawaited(_scrollToLatest(animate: true));
    await _notifier.send(text, inReplyToId: replyTo?.id, uploadIds: uploadIds);
  }

  /// 表情包直发:不经输入框,选中即独立成一条消息发出;
  /// 带回复上下文时作为回复发出并清除回复条
  Future<void> _sendSticker(String markdown) async {
    final replyTo = _replyingTo;
    if (replyTo != null) setState(() => _replyingTo = null);
    unawaited(_scrollToLatest(animate: true));
    await _notifier.send(markdown, inReplyToId: replyTo?.id);
  }

  /// 长按头像菜单的 @提及:光标处插入 @username ,聚焦输入框
  void _mentionUser(String username) {
    final controller = _inputController;
    final value = controller.value;
    final sel = value.selection;
    final start = sel.isValid ? sel.start : value.text.length;
    final end = sel.isValid ? sel.end : value.text.length;
    // 前一字符非空白时补个空格,避免粘连成无效提及
    final needLeadingSpace =
        start > 0 && value.text.substring(start - 1, start).trim().isNotEmpty;
    final insert = '${needLeadingSpace ? ' ' : ''}@$username ';
    controller.value = TextEditingValue(
      text: value.text.replaceRange(start, end, insert),
      selection: TextSelection.collapsed(offset: start + insert.length),
    );
    _inputFocus.requestFocus();
  }

  Future<void> _onMessageMenu(
    ChatMessage message,
    bool isSelf,
    BuildContext source,
    FluxContextMenuPress press,
    WidgetBuilder bubbleBuilder,
  ) async {
    if (message.isStaged) return;
    final channel = _findChannel();
    final caps = ChatMessageCaps.compute(
      message: message,
      isSelf: isSelf,
      channel: channel,
    );
    final quickReactions = message.isDeleted
        ? const <String>[]
        : await loadQuickReactions();
    if (!mounted ||
        !source.mounted ||
        ModalRoute.isCurrentOf(source) == false) {
      return;
    }

    // 关闭菜单后恢复表情面板，避免输入框重新获焦时切回键盘。
    final wasEmojiPanel = _composerKey.currentState?.isEmojiPanelOpen ?? false;
    final result = press.secondary
        ? await showChatMessageContextMenu(
            context: source,
            globalPosition: press.position!,
            message: message,
            caps: caps,
            quickReactions: quickReactions,
          )
        : await showChatMessageActionsOverlay(
            context: source,
            press: press,
            bubbleBuilder: bubbleBuilder,
            message: message,
            caps: caps,
            quickReactions: quickReactions,
          );
    if (result == null || !mounted) {
      // 取消浮层:恢复长按前的表情面板(不弹键盘)
      if (wasEmojiPanel && mounted) {
        _composerKey.currentState?.restoreEmojiPanel();
      }
      return;
    }
    final (action, emoji) = result;

    if (emoji != null) {
      await _onQuickReact(message, emoji);
      return;
    }
    switch (action) {
      case ChatMessageAction.reply:
        await _startReply(message);
      case ChatMessageAction.copyLink:
        copyChatMessageLink(message);
      case ChatMessageAction.copyText:
        copyChatMessageText(message);
      case ChatMessageAction.edit:
        setState(() {
          _replyingTo = null;
          _editing = message;
          _inputController.text = message.message;
        });
        _inputFocus.requestFocus();
      case ChatMessageAction.delete:
        final confirmed = await showAppConfirmation(
          context: context,
          title: context.l10n.chat_deleteConfirm,
          confirmText: context.l10n.chat_menuDelete,
          destructive: true,
        );
        if (confirmed && mounted) {
          await _notifier.delete(message.id);
        }
      case ChatMessageAction.flag:
        await showChatFlagSheet(context: context, message: message);
      case ChatMessageAction.select:
        setState(() {
          _composerPanelOpen = false;
          _selectedIds = {message.id};
        });
      case ChatMessageAction.restore:
        await _notifier.restore(message.id);
      case ChatMessageAction.bookmark:
        try {
          await _notifier.toggleBookmark(message.id);
        } catch (e) {
          if (mounted) showChatActionError(e, context.l10n.chat_bookmarkFailed);
        }
      case ChatMessageAction.pin:
      case ChatMessageAction.unpin:
        try {
          await _notifier.togglePin(
            message.id,
            pin: action == ChatMessageAction.pin,
          );
        } catch (e) {
          if (mounted) showChatActionError(e, context.l10n.chat_pinFailed);
        }
      case null:
        break;
    }
  }

  void _exitSelection() {
    setState(() {
      _selectedIds = const {};
      _selectionBusy = false;
    });
  }

  void _toggleSelected(int messageId) {
    if (_selectionBusy) return;
    final next = {..._selectedIds};
    if (!next.add(messageId)) next.remove(messageId);
    HapticFeedback.selectionClick();
    setState(() => _selectedIds = next);
  }

  Future<void> _runSelectionAction(
    Future<void> Function(List<int> ids) action,
    String errorMessage,
  ) async {
    if (!_selecting || _selectionBusy) return;
    final selected = _selectedIds;
    setState(() => _selectionBusy = true);
    try {
      await action(selected.toList()..sort());
      if (mounted && identical(selected, _selectedIds)) _exitSelection();
    } catch (e) {
      if (!mounted || !identical(selected, _selectedIds)) return;
      setState(() => _selectionBusy = false);
      showChatActionError(e, errorMessage);
    }
  }

  /// 引用所选:服务端生成 transcript markdown,复制到剪贴板
  Future<void> _quoteSelected() async {
    final selected = _selectedIds;
    await _runSelectionAction((ids) async {
      final markdown = await ref
          .read(discourseServiceProvider)
          .quoteChatMessages(widget.channelId, ids);
      if (!mounted || !identical(selected, _selectedIds) || markdown.isEmpty) {
        return;
      }
      await Clipboard.setData(ClipboardData(text: markdown));
      if (mounted) ToastService.showSuccess(S.current.chat_quoteCopied);
    }, context.l10n.chat_quoteFailed);
  }

  /// 复制所选原文(按 id 顺序拼接)
  void _copySelected() {
    final state = ref.read(chatMessagesProvider(_streamKey)).value;
    if (state == null || !_selecting || _selectionBusy) return;
    final texts = [
      for (final m in state.messages)
        if (_selectedIds.contains(m.id) && !m.isDeleted) m.message,
    ];
    Clipboard.setData(ClipboardData(text: texts.join('\n\n')));
    ToastService.showSuccess(S.current.common_copiedToClipboard);
    _exitSelection();
  }

  /// 确认期间消息或权限可能变化，只提交确认时的同一组消息。
  Future<void> _deleteSelected() async {
    if (!_canDeleteSelected() || _selectionBusy) return;
    final selected = _selectedIds;
    final confirmed = await showAppConfirmation(
      context: context,
      title: context.l10n.chat_deleteSelectedConfirm(selected.length),
      confirmText: context.l10n.chat_menuDelete,
      destructive: true,
    );
    if (!confirmed ||
        !mounted ||
        !identical(selected, _selectedIds) ||
        !_canDeleteSelected()) {
      return;
    }
    await _runSelectionAction(
      (ids) => ref
          .read(discourseServiceProvider)
          .deleteChatMessages(widget.channelId, ids),
      context.l10n.chat_deleteFailed,
    );
  }

  /// 所选是否全部可删(全是自己的,或频道允许删他人)
  bool _canDeleteSelected() {
    if (!_selecting) return false;
    final state = ref.read(chatMessagesProvider(_streamKey)).value;
    final channel = _findChannel();
    final currentUserId = ref.read(currentUserProvider).value?.id;
    if (state == null || currentUserId == null) return false;
    var available = 0;
    for (final m in state.messages) {
      if (!_selectedIds.contains(m.id)) continue;
      final caps = ChatMessageCaps.compute(
        message: m,
        isSelf: m.user?.id == currentUserId,
        channel: channel,
      );
      if (m.isStaged || !caps.canDelete) return false;
      available++;
    }
    return available == _selectedIds.length;
  }

  /// 打开 thread 面板(窄屏 push,宽屏也 push——thread 是临时查看面)
  void _openThread(int threadId) {
    final channel = _findChannel();
    Navigator.push(
      context,
      InteractionPageRoute(
        builder: (_) => ChatChannelPage(
          channelId: widget.channelId,
          initialChannel: channel,
          threadId: threadId,
        ),
      ),
    );
  }

  /// 回复语义分流(对齐网页版):
  /// - threading 频道 + 主流:回复 = 进消息串(已有串直接进,没有则建),
  ///   平面 in_reply_to 的 sent 广播只发 thread 子通道,主流对账不到
  /// - 非 threading 频道 / thread 面板内:平面 in_reply_to 回复态
  Future<void> _startReply(ChatMessage message) async {
    final channel = _findChannel();
    final threading = channel?.threadingEnabled ?? false;

    if (threading && widget.threadId == null && !message.isStaged) {
      try {
        final existingThreadId = message.thread?.id ?? message.threadId;
        final threadId =
            existingThreadId ??
            await ref
                .read(discourseServiceProvider)
                .createChatThread(
                  widget.channelId,
                  originalMessageId: message.id,
                );
        if (!mounted) return;
        _openThread(threadId);
      } catch (e) {
        if (mounted) showChatActionError(e, context.l10n.chat_threadFailed);
      }
      return;
    }

    setState(() {
      _editing = null;
      _replyingTo = message;
    });
    _inputFocus.requestFocus();
  }

  Future<void> _onQuickReact(ChatMessage message, String emoji) async {
    unawaited(bumpRecentReaction(emoji));
    await _notifier.toggleReaction(message.id, emoji);
  }

  /// 在窗口底部即把已读位推进到窗口内最新一条(渐进上报,服务端单调)。
  /// 不再要求窗口含全站最新页:锚点进入大量未读时那个条件永不满足,
  /// 已读永不上报,列表徽章永不清(网页版进一下频道才好=它替我们报了)。
  void _scheduleMarkRead() {
    _readDebounce?.cancel();
    _readDebounce = Timer(const Duration(seconds: 1), () {
      if (mounted) _reportVisibleRead();
    });
  }

  /// 按实际行位置上报已读，顶栏、置顶横幅与输入条覆盖部分不计入可见区域。
  int? _lastVisibleMessageId() {
    if (!_scrollController.hasClients || !_listController.isAttached) {
      return null;
    }
    final messages = _providerContainer
        .read(chatMessagesProvider(_streamKey))
        .value
        ?.messages;
    final positions = _listController.computeItemPositions();
    if (messages == null || positions == null) return null;
    final height = _scrollController.position.viewportDimension;
    final visibleBottom = height - _composerHeight.value;
    int? best;
    for (final item in positions) {
      final index = messages.length - item.index;
      if (index < 0 || index >= messages.length) continue;
      final bottom = height * (1 - item.itemLeadingEdge);
      if (bottom <= visibleBottom + 1 && bottom > _messageTopInset) {
        final message = messages[index];
        if (!message.isStaged && (best == null || message.id > best)) {
          best = message.id;
        }
      }
    }
    return best;
  }

  void _reportVisibleRead() {
    // 官方三道门:在场 + 已 follow 频道 + 有内容
    if (!_userPresent) return;
    final channel = _findChannel();
    if (channel?.currentUserMembership?.following != true) return;
    final state = _providerContainer
        .read(chatMessagesProvider(_streamKey))
        .value;
    if (state == null || state.messages.isEmpty) return;
    var visibleId = _lastVisibleMessageId();
    // 量不到(极端时序/行全在缓存外)退回贴底口径,不误报深处消息
    if (visibleId == null &&
        _scrollController.hasClients &&
        _scrollController.position.viewportDimension >
            _messageTopInset + _composerHeight.value &&
        _scrollController.position.extentBefore <= 100) {
      visibleId = state.messages.where((m) => !m.isStaged).lastOrNull?.id;
    }
    if (visibleId != null) _notifier.markReadUpTo(visibleId);
  }

  @override
  Widget build(BuildContext context) {
    final messagesAsync = ref.watch(chatMessagesProvider(_streamKey));
    final channels = ref.watch(chatChannelsProvider);
    final listed = channels.value?.channelById(widget.channelId);
    final channel = listed ?? messagesAsync.value?.channel ?? _initialChannel;
    final syncing = channels.isLoading && listed == null;

    ref.listen(chatMessagesProvider(_streamKey), (prev, next) {
      final state = next.value;
      if (state == null || next.isLoading) return;
      // 消息被其他端删除后，数量和可执行操作只对应屏幕上仍可选择的消息。
      if (_selecting && !identical(prev?.value?.messages, state.messages)) {
        final remaining = {
          for (final m in state.messages)
            if (_selectedIds.contains(m.id) && !m.isStaged && !m.isDeleted)
              m.id,
        };
        if (remaining.length != _selectedIds.length) {
          setState(() {
            _selectedIds = remaining;
            _selectionBusy = false;
          });
        }
      }
      // 锚点模式首屏就绪:滚到目标消息并高亮(仅一次,prev 无数据时)
      // 与跳转同源,走同一套落点收尾
      final target = _anchorMessageId;
      if (target != null && prev?.value == null && !_settledAnchor) {
        _settledAnchor = true;
        unawaited(_settleOnMessage(target));
      }
      _scheduleMarkRead();
      if (widget.threadId == null) _syncPinsFromMessages(state.messages);
    });

    // provider 已有数据时上面的 listen 不会 fire(它只在状态变化时回调),
    // 首屏锚点会永远等不到滚动 —— 这里补一次同样的判定。
    // _settleOnMessage 首句就 await endOfFrame,不会在 build 期间动状态
    final anchor = _anchorMessageId;
    if (anchor != null && !_settledAnchor && messagesAsync.value != null) {
      _settledAnchor = true;
      unawaited(_settleOnMessage(anchor));
    }

    // 换窗口和刷新期间不沿用旧列表的滚动状态。
    const loading = Center(child: FluxSpinner());
    final placeholder = messagesAsync.when<Widget?>(
      skipLoadingOnRefresh: false,
      data: (state) {
        if (_jumping) return loading;
        if (state.messages.isNotEmpty) return null;
        return FluxEmptyState(
          icon: AppEmptyIcon(AppIcons.chat),
          title: context.l10n.chat_noMessages,
        );
      },
      loading: () => loading,
      error: (error, stack) => ErrorView(
        error: error,
        stackTrace: stack,
        onRetry: () => ref.invalidate(chatMessagesProvider(_streamKey)),
      ),
    );
    final scrolledUnder = placeholder == null
        ? _scrolledUnder
        : const AlwaysStoppedAnimation(false);
    final currentUserId = placeholder == null
        ? ref.watch(currentUserProvider).value?.id
        : null;
    Widget buildMessages(double topInset) {
      _messageTopInset =
          topInset + (_pins.isNotEmpty ? _pinnedBannerHeight : 0);
      if (placeholder != null) {
        return Padding(
          padding: EdgeInsets.only(top: _messageTopInset),
          child: placeholder,
        );
      }
      return _buildMessageList(messagesAsync.requireValue, currentUserId);
    }

    // 先退出多选，再处理路由返回。
    final interceptBack =
        _selecting || (!PlatformUtils.isDesktop && _composerPanelOpen);
    final page = PopScope(
      canPop: !interceptBack,
      onPopInvokedWithResult: (didPop, _) {
        // 输入面板拦截返回时，路由不会自动消费菜单的本地历史。
        if (didPop ||
            FluxContextMenu.dismissForRoute(context)) {
          return;
        }
        if (_selecting) {
          _exitSelection();
          return;
        }
        _composerKey.currentState?.closePanel();
      },
      child: FluxScaffold(
        // 键盘让位由 ChatBottomPanelContainer 的占位承担(编辑器同款),
        // Scaffold 再 resize 会双重抬升
        resizeToAvoidBottomInset: false,
        floatingToolbar: _SelectionToolbar(
          visible: _selecting,
          onQuote: _selectionBusy ? null : _quoteSelected,
          onCopy: _selectionBusy ? null : _copySelected,
          onDelete: !_selectionBusy && _canDeleteSelected()
              ? _deleteSelected
              : null,
        ),
        appBar: _selecting
            ? FluxPageBar(
                scrolledUnder: scrolledUnder,
                leading: FluxIconButton(
                  label: context.l10n.common_cancel,
                  icon: AppIcon(AppIcons.close),
                  onPressed: _exitSelection,
                ),
                title: Text(
                  context.l10n.chat_selectedCount(_selectedIds.length),
                ),
              )
            : FluxPageBar(
                scrolledUnder: scrolledUnder,
                automaticallyImplyLeading: !widget.embeddedMode,
                leading: widget.embeddedMode && widget.onEmbeddedBack != null
                    ? AppBackButton(onPressed: widget.onEmbeddedBack)
                    : null,
                titleSpacing: 0,
                title: _buildTitle(channel, syncing: syncing),
                actions: [
                  FluxMenuButton<String>(
                    icon: AppIcon(AppIcons.moreVert),
                    onSelected: (value) {
                      switch (value) {
                        case 'search':
                          _openInChannelSearch();
                        case 'summarize':
                          _summarize();
                        case 'refresh':
                          // 整流重载:重拉频道详情+消息窗口+重订阅 bus
                          // (断连漏消息/漏事件时的手动兜底)
                          ref.invalidate(chatMessagesProvider(_streamKey));
                      }
                    },
                    itemBuilder: (menuContext) => [
                      FluxMenuItem(
                        value: 'search',
                        child: Row(
                          children: [
                            AppIcon(AppIcons.magnifier, size: 20),
                            const SizedBox(width: 12),
                            Text(menuContext.l10n.chat_searchInChannel),
                          ],
                        ),
                      ),
                      FluxMenuItem(
                        value: 'summarize',
                        child: Row(
                          children: [
                            AppIcon(AppIcons.article, size: 20),
                            const SizedBox(width: 12),
                            Text(menuContext.l10n.chat_summarize),
                          ],
                        ),
                      ),
                      FluxMenuItem(
                        value: 'refresh',
                        child: Row(
                          children: [
                            AppIcon(AppIcons.reload, size: 20),
                            const SizedBox(width: 12),
                            Text(menuContext.l10n.chat_refresh),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
        scrollBody: (topInset) => Stack(
          children: [
            // 消息流铺满视口，两端由列表占位，滚动时允许内容经过栏后。
            Positioned.fill(
              child: HeroClipInsetsScope(
                insetsBuilder: () => EdgeInsets.only(
                  top: _messageTopInset,
                  bottom: _composerHeight.value,
                ),
                child: NotificationListener<ScrollMetricsNotification>(
                  onNotification: (notification) {
                    if (notification.depth == 0 &&
                        notification.metrics.axis == Axis.vertical) {
                      _updateScrollEdges(notification.metrics);
                    }
                    return false;
                  },
                  child: NotificationListener<ScrollNotification>(
                    onNotification: _onScrollNotification,
                    child: buildMessages(topInset),
                  ),
                ),
              ),
            ),
            // 加载提示固定在视口边缘，提前加载时也可见；不占消息流高度，
            // 显隐不会改变滚动边界或把正在阅读的消息推开。
            if (_pins.isNotEmpty ||
                (!_jumping && messagesAsync.value?.loadingPast == true))
              Positioned(
                top: topInset,
                left: 0,
                right: 0,
                // 横幅浮在列表之上(列表铺满整页),跳转落点要扣掉它的
                // 高度才不会顶死在它下沿 —— 与输入条同一套量法
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_pins.isNotEmpty)
                      HeightReporter(
                        onHeight: (height) {
                          if (height != _pinnedBannerHeight) {
                            setState(() => _pinnedBannerHeight = height);
                          }
                        },
                        child: _PinnedBanner(
                          pins: _pins,
                          cursor: _pinCursor % _pins.length,
                          onTap: () async {
                            final pin = _pins[_pinCursor % _pins.length];
                            await _jumpToMessage(pin.id);
                            // 轮换放在跳转之后:跳失败时不该把指示器推到下一条
                            if (!mounted) return;
                            setState(
                              () =>
                                  _pinCursor = (_pinCursor + 1) % _pins.length,
                            );
                          },
                        ),
                      ),
                    if (!_jumping && messagesAsync.value?.loadingPast == true)
                      const _PaginationLoading(
                        key: ValueKey('chat_loading_past'),
                      ),
                  ],
                ),
              ),
            if (!_jumping && messagesAsync.value?.loadingFuture == true)
              ValueListenableBuilder<double>(
                valueListenable: _composerHeight,
                builder: (context, height, child) => Positioned(
                  left: 0,
                  right: 0,
                  bottom: height,
                  child: child!,
                ),
                child: const _PaginationLoading(
                  key: ValueKey('chat_loading_future'),
                ),
              ),
            // 多选时右侧留给勾选标记，避免点击末条消息却跳到最新位置。
            ValueListenableBuilder<double>(
              valueListenable: _composerHeight,
              builder: (context, composerHeight, child) => Positioned(
                right: 16,
                bottom: composerHeight + 12,
                child: child!,
              ),
              child: FabAppearance(
                visible:
                    !_selecting &&
                    (_awayFromBottom ||
                        (messagesAsync.value?.canLoadMoreFuture ?? false)),
                child: FluxFloatingButton.small(
                  heroTag: 'chatJumpBottom_${widget.channelId}',
                  onPressed: _jumpToLatest,
                  child: AppIcon(AppIcons.doubleDown),
                ),
              ),
            ),
            // 多选时复用布局测得的工具栏遮挡，列表、回底按钮和已读判断共用。
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: HeightReporter(
                onHeight: (height) => _composerHeight.value = height,
                child: _selecting
                    ? Builder(
                        builder: (context) => SizedBox(
                          height: MediaQuery.paddingOf(context).bottom,
                        ),
                      )
                    : _ChatComposer(
                        key: _composerKey,
                        onPanelOpenChanged: (open) {
                          if (mounted && _composerPanelOpen != open) {
                            setState(() => _composerPanelOpen = open);
                          }
                        },
                        controller: _inputController,
                        focusNode: _inputFocus,
                        canSend: _canSend,
                        editing: _editing,
                        replyingTo: _replyingTo,
                        onSend: (uploadIds) => _send(uploadIds: uploadIds),
                        onSendSticker: _sendSticker,
                        onCancelContext: () => setState(() {
                          if (_editing != null) _inputController.clear();
                          _editing = null;
                          _replyingTo = null;
                        }),
                      ),
              ),
            ),
          ],
        ),
      ),
    );
    return page;
  }

  Widget _buildTitle(ChatChannel? channel, {required bool syncing}) {
    final theme = FluxTheme.of(context);
    // thread 面板:标题固定"消息串",副标题带频道名
    if (widget.threadId != null) {
      final channelTitle = channel?.title?.isNotEmpty == true
          ? channel!.title!
          : channel?.dmUsers.map((u) => u.username).join(', ') ?? '';
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(context.l10n.chat_threadTitle),
            if (channelTitle.isNotEmpty)
              Text(
                channelTitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
          ],
        ),
      );
    }
    if (channel == null) return Text(context.l10n.chat_title);
    final title = channel.title?.isNotEmpty == true
        ? channel.title!
        : channel.dmUsers.map((u) => u.username).join(', ');
    return FluxPressable(
      // 标题统一进会话详情页(成员管理/退出;1:1 里再跳资料)
      onTap: () => Navigator.push(
        context,
        InteractionPageRoute(
          builder: (_) => ChatChannelInfoPage(
            channelId: widget.channelId,
            initialChannel: channel,
            streamKey: _streamKey,
          ),
        ),
      ),
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(10),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            ChatChannelAvatar(channel: channel, radius: 17),
            const SizedBox(width: 10),
            Flexible(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  EmojiText(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  _buildSubtitle(theme, channel, syncing: syncing),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 顶栏副标题:有人输入时显示"xxx 正在输入…"(主色+动画点),
  /// 空闲回落成员数;1:1 DM 空闲无副标题
  Widget _buildSubtitle(
    FluxThemeData theme,
    ChatChannel channel, {
    required bool syncing,
  }) {
    final typingUsers = widget.threadId == null
        ? ref.watch(chatTypingProvider(widget.channelId))
        : const <TypingUser>[];
    if (typingUsers.isNotEmpty) {
      return _TypingSubtitle(
        text: typingUsers.length == 1
            ? context.l10n.chat_typingOne(typingUsers.first.username)
            : context.l10n.chat_typingMany(typingUsers.length),
        style: theme.textTheme.labelSmall!.copyWith(
          color: theme.colorScheme.primary,
        ),
      );
    }
    if (syncing && channel.isPublicChannel) {
      return Text(
        context.l10n.chat_syncingChannel,
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    if ((channel.isGroupDm || channel.isPublicChannel) &&
        (channel.membershipsCount ?? 0) > 0) {
      return Text(
        context.l10n.chat_memberCount(channel.membershipsCount!),
        style: theme.textTheme.labelSmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    }
    return const SizedBox.shrink();
  }

  Widget _buildMessageList(ChatMessagesState state, int? currentUserId) {
    final messages = state.messages;
    _remapTargetMessage(messages);

    return _ChatMessageList(
      key: _listKey,
      controller: _scrollController,
      listController: _listController,
      followLatest:
          !state.canLoadMoreFuture &&
          !_paginationInFlight &&
          !_jumpLock &&
          !_positioningMessage,
      messages: messages,
      topInset: _messageTopInset,
      composerHeight: _composerHeight,
      itemBuilder: (context, i) {
        final message = messages[i];
        final prev = i > 0 ? messages[i - 1] : null;

        // 删除折叠(官方 shouldRender 口径):连续删除段里,只有最新一条
        // 渲染折叠入口,更早的同段消息不渲染;展开后逐条正常渲染
        bool collapsedDeleted(ChatMessage m) =>
            m.isDeleted && !_expandedDeletedIds.contains(m.id);
        final next = i + 1 < messages.length ? messages[i + 1] : null;
        if (collapsedDeleted(message) &&
            next != null &&
            collapsedDeleted(next)) {
          return SizedBox.shrink(key: ValueKey('chat_msg_${message.id}'));
        }
        var deletedRunCount = 0;
        if (collapsedDeleted(message)) {
          for (var j = i; j >= 0 && collapsedDeleted(messages[j]); j--) {
            deletedRunCount++;
          }
        }
        final isSelf =
            currentUserId != null && message.user?.id == currentUserId;
        // 同人 5 分钟内连续消息聚簇:只有簇首显示头像和名字
        final clustered =
            prev != null &&
            prev.user?.id == message.user?.id &&
            !prev.isDeleted &&
            message.createdAt != null &&
            prev.createdAt != null &&
            message.createdAt!.difference(prev.createdAt!).inMinutes < 5;
        final showDayDivider =
            prev == null ||
            (message.createdAt != null &&
                prev.createdAt != null &&
                !_sameDay(message.createdAt!, prev.createdAt!));
        final showUnreadDivider =
            state.initialLastReadId != null &&
            prev != null &&
            prev.id == state.initialLastReadId &&
            message.id > state.initialLastReadId! &&
            !isSelf;

        return KeyedSubtree(
          key: ValueKey('chat_msg_${message.id}'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (showDayDivider && message.createdAt != null)
                _DayDivider(date: message.createdAt!),
              if (showUnreadDivider) const _UnreadDivider(),
              _wrapSelectable(
                message,
                _MessageBubble(
                  message: message,
                  isSelf: isSelf,
                  clustered: clustered && !showDayDivider && !showUnreadDivider,
                  scrolling: _scrolling,
                  highlighted: _highlightedMessageId == message.id,
                  onMenuRequested: (source, press, bubbleBuilder) =>
                      _onMessageMenu(
                        message,
                        isSelf,
                        source,
                        press,
                        bubbleBuilder,
                      ),
                  onQuickReply: () => _startReply(message),
                  onQuickReact: (emoji) => _onQuickReact(message, emoji),
                  onReactionTap: (emoji) => _onQuickReact(message, emoji),
                  onReplyRefTap: message.inReplyTo != null
                      ? () => _jumpToMessage(message.inReplyTo!.id)
                      : null,
                  // thread 面板里不再嵌套入口
                  onOpenThread:
                      widget.threadId == null &&
                          message.thread != null &&
                          message.thread!.replyCount > 0
                      ? () => _openThread(message.thread!.id)
                      : null,
                  onRetry: message.sendState == ChatMessageSendState.failed
                      ? () => _notifier.resend(message.stagedId!)
                      : null,
                  onDiscard: message.sendState == ChatMessageSendState.failed
                      ? () => _notifier.removeStaged(message.stagedId!)
                      : null,
                  onMentionUser: _mentionUser,
                  onToggleBookmark: () async {
                    try {
                      await _notifier.toggleBookmark(message.id);
                    } catch (e) {
                      if (mounted) {
                        showChatActionError(e, S.current.chat_bookmarkFailed);
                      }
                    }
                  },
                  deletedRunCount: deletedRunCount,
                  deletedExpanded: message.isDeleted
                      ? _expandedDeletedIds.contains(message.id)
                      : false,
                  onExpandDeleted: deletedRunCount > 0
                      ? () => setState(() {
                          for (
                            var j = i;
                            j >= 0 && messages[j].isDeleted;
                            j--
                          ) {
                            _expandedDeletedIds.add(messages[j].id);
                          }
                        })
                      : null,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  /// 多选时由整行统一处理勾选、焦点和读屏，保留消息正文起始位置。
  Widget _wrapSelectable(ChatMessage message, Widget bubble) {
    if (!_selecting) return bubble;
    final selectable = !message.isStaged && !message.isDeleted;
    final selected = selectable && _selectedIds.contains(message.id);
    final onTap = selectable && !_selectionBusy
        ? () => _toggleSelected(message.id)
        : null;
    return Semantics(
      container: true,
      checked: selected,
      enabled: onTap != null,
      onTap: onTap,
      child: FluxPressable(
        onTap: onTap,
        excludeFromSemantics: true,
        child: ColoredBox(
          color: selected
              ? FluxTheme.of(context).colors.selected.withValues(alpha: .09)
              : FluxSwatches.transparent,
          child: Row(
            children: [
              Expanded(
                child: ExcludeFocus(child: IgnorePointer(child: bubble)),
              ),
              Padding(
                padding: const EdgeInsetsDirectional.only(end: 12),
                child: FluxCheckboxIndicator(
                  value: selected,
                  enabled: selectable,
                  size: 22,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  static bool _sameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }
}
