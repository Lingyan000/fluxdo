import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:app_icons/app_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../l10n/s.dart';
import '../../../models/chat/chat_channel.dart';
import '../../../models/chat/chat_message.dart';
import '../../../services/discourse/discourse_service.dart';
import '../../../services/discourse_cache_manager.dart';
import '../../../services/emoji_handler.dart';
import '../../../services/toast_service.dart';
import '../../../utils/time_utils.dart';
import '../../../widgets/common/smart_avatar.dart';
import '../../../widgets/common/app_bottom_sheet.dart';
import '../../../widgets/common/app_context_menu.dart';
import '../../../widgets/markdown_editor/emoji_picker.dart';

import 'package:common_ui/common_ui.dart';

/// 菜单动作(对齐网页版 chat-message-interactor 的 secondaryActions)
enum ChatMessageAction {
  reply,
  copyText,
  copyLink,
  select,
  edit,
  flag,
  delete,
  restore,
  bookmark,
  pin,
  unpin,
}

/// 菜单结果:reaction 与动作二选一
typedef ChatMessageMenuResult = (ChatMessageAction?, String?);

/// 消息能力位(网页版 canEdit/canDelete/canRestore 语义)
class ChatMessageCaps {
  final bool canReply;
  final bool canEdit;
  final bool canFlag;
  final bool canDelete;
  final bool canRestore;

  /// 当前收藏态(bookmark 菜单项文案/图标切换)
  final bool bookmarked;

  /// 置顶管理(频道 can_manage_pins;站点关 chat_pinned_messages 时
  /// 服务端不下发该能力位,自然为 false)
  final bool canManagePins;
  final bool pinned;

  const ChatMessageCaps({
    required this.canReply,
    required this.canEdit,
    required this.canFlag,
    required this.canDelete,
    required this.canRestore,
    this.bookmarked = false,
    this.canManagePins = false,
    this.pinned = false,
  });

  factory ChatMessageCaps.compute({
    required ChatMessage message,
    required bool isSelf,
    required ChatChannel? channel,
  }) {
    final deleted = message.isDeleted;
    return ChatMessageCaps(
      canReply: !deleted,
      canEdit: !deleted && isSelf,
      // 服务端 available_flags 已按 本人/DM/权限/已举报 过滤,空即不可举报
      canFlag: !deleted && !isSelf && message.availableFlags.isNotEmpty,
      canDelete:
          !deleted &&
          ((isSelf && (channel?.canDeleteSelf ?? true)) ||
              (!isSelf && (channel?.canDeleteOthers ?? false))),
      canRestore: deleted && (isSelf || (channel?.canModerate ?? false)),
      bookmarked: message.bookmark != null,
      canManagePins: !deleted && (channel?.canManagePins ?? false),
      pinned: message.pinned,
    );
  }
}

// ============================ 快速 reaction ============================

const String _kRecentReactionsKey = 'chat_recent_reactions';

/// 站点默认快速 reaction(default_emoji_reactions 的通用值)
const List<String> _kDefaultReactions = ['heart', '+1', 'laughing'];

/// 快速 reaction 序列:最近使用优先 + 默认兜底去重(对齐网页版
/// "自定义 > 常用 > 默认"的合成顺序,自定义档暂无用户配置入口)
Future<List<String>> loadQuickReactions({int limit = 7}) async {
  final prefs = await SharedPreferences.getInstance();
  final recent = prefs.getStringList(_kRecentReactionsKey) ?? const [];
  final merged = <String>[...recent, ..._kDefaultReactions];
  final seen = <String>{};
  return [
    for (final e in merged)
      if (seen.add(e)) e,
  ].take(limit).toList();
}

/// 记录一次 reaction 使用(供快速行排序)
Future<void> bumpRecentReaction(String emoji) async {
  final prefs = await SharedPreferences.getInstance();
  final recent = prefs.getStringList(_kRecentReactionsKey) ?? [];
  recent.remove(emoji);
  recent.insert(0, emoji);
  await prefs.setStringList(_kRecentReactionsKey, recent.take(12).toList());
}

// ============================ 共享动作执行 ============================

/// 复制消息链接(网页版 copyLink,路径口径 /chat/c/-/:channel/:message)
void copyChatMessageLink(ChatMessage message) {
  final url =
      '${DiscourseService.baseUrl}/chat/c/-/${message.channelId}/${message.id}';
  Clipboard.setData(ClipboardData(text: url));
  ToastService.showSuccess(S.current.common_copiedToClipboard);
}

/// 复制消息原文
void copyChatMessageText(ChatMessage message) {
  Clipboard.setData(ClipboardData(text: message.message));
  ToastService.showSuccess(S.current.common_copiedToClipboard);
}

/// 完整 emoji picker;移动走可拖拽弹层,桌面走居中紧凑弹窗
Future<String?> showChatEmojiPicker(
  BuildContext context, {
  required bool desktop,
}) {
  if (!desktop) {
    return AppBottomSheet.showDraggable<String>(
      context: context,
      initialSize: 0.55,
      bodyBuilder: (pickerContext, scrollController) => EmojiPicker(
        scrollController: scrollController,
        onEmojiSelected: (emoji) => Navigator.pop(pickerContext, emoji.name),
      ),
    );
  }
  return showInteractionDialog<String>(
    context: context,
    builder: (dialogContext) => FluxDialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: 380,
        height: 460,
        child: EmojiPicker(
          compact: true,
          inlineSearch: true,
          onEmojiSelected: (emoji) => Navigator.pop(dialogContext, emoji.name),
        ),
      ),
    ),
  );
}

/// 消息正文和可选的快捷表情分别交给通用菜单排版。
/// 所有动作都在退场后执行，打开完整表情选择器时不会叠加两层遮罩。
Future<ChatMessageMenuResult?> showChatMessageActionsOverlay({
  required BuildContext context,
  required FluxContextMenuPress press,
  required WidgetBuilder bubbleBuilder,
  required ChatMessage message,
  required ChatMessageCaps caps,
  required List<String> quickReactions,
}) async {
  final result = Completer<ChatMessageMenuResult?>();

  Future<ChatMessageMenuResult?> pickReaction() async {
    if (!context.mounted || ModalRoute.isCurrentOf(context) == false) {
      return null;
    }
    final emoji = await showChatEmojiPicker(context, desktop: false);
    return emoji == null ? null : (null, emoji);
  }

  final opened = showAppContextMenu(
    context: context,
    press: press,
    previewFit: FluxContextMenuPreviewFit.content,
    minPreviewWidth: 232,
    previewBuilder: (_) =>
        _MessagePreview(message: message, bubbleBuilder: bubbleBuilder),
    accessoryBuilder: message.isDeleted
        ? null
        : (context, select) {
            final theme = FluxTheme.of(context);
            return FluxSurface(
              kind: FluxSurfaceKind.panel,
              color: theme.colorScheme.surfaceContainerHigh,
              elevation: theme.popupMenuTheme.panelElevation,
              shadowColor: theme.popupMenuTheme.shadowColor,
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(9999),
                side: BorderSide(
                  color: theme.colorScheme.outlineVariant.withValues(
                    alpha: 0.25,
                  ),
                  width: 0.5,
                ),
              ),
              clipBehavior: Clip.antiAlias,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                child: _ReactionButtons(
                  message: message,
                  quickReactions: quickReactions,
                  onSelect: (emoji) =>
                      select(() => result.complete((null, emoji))),
                  onMore: () => select(() => result.complete(pickReaction())),
                ),
              ),
            );
          },
    actions: [
      for (final item in _buildChatMenuItems(
        context,
        caps: caps,
        deleted: message.isDeleted,
      ))
        FluxContextMenuAction(
          label: item.label,
          icon: AppIcon(item.icon),
          destructive: item.destructive,
          onTap: () => result.complete((item.action, null)),
        ),
    ],
    onCancel: () => result.complete(null),
  );
  if (!opened) return null;
  return result.future;
}

class _MessagePreview extends StatelessWidget {
  const _MessagePreview({required this.message, required this.bubbleBuilder});

  final ChatMessage message;
  final WidgetBuilder bubbleBuilder;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final user = message.user;
    return ColoredBox(
      color: theme.colors.surface,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                SmartAvatar(
                  imageUrl: user?.getAvatarUrl(size: 64),
                  radius: 11,
                  fallbackText: user?.username,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    user?.name?.isNotEmpty == true
                        ? user!.name!
                        : (user?.username ?? ''),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    TimeUtils.formatDetailTime(message.createdAt),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.outline,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            bubbleBuilder(context),
          ],
        ),
      ),
    );
  }
}

/// 常用表情允许横向滚动，更多入口始终留在可见区域。
class _ReactionButtons extends StatelessWidget {
  const _ReactionButtons({
    required this.message,
    required this.quickReactions,
    required this.onSelect,
    required this.onMore,
  });

  final ChatMessage message;
  final Iterable<String> quickReactions;
  final ValueChanged<String> onSelect;
  final VoidCallback onMore;

  @override
  Widget build(BuildContext context) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: SingleChildScrollView(
            primary: false,
            scrollDirection: Axis.horizontal,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final emoji in quickReactions)
                  _ReactionBarButton(
                    emoji: emoji,
                    reacted: message.reactions.any(
                      (r) => r.emoji == emoji && r.reacted,
                    ),
                    onTap: () => onSelect(emoji),
                  ),
              ],
            ),
          ),
        ),
        FluxPressable(
          onTap: onMore,
          semanticLabel: context.l10n.chat_moreReactions,
          shape: context.shapes.circle(),
          child: SizedBox.square(
            dimension: 40,
            child: Center(
              child: AppIcon(
                AppIcons.add,
                size: 22,
                color: FluxTheme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _ReactionBarButton extends StatelessWidget {
  const _ReactionBarButton({
    required this.emoji,
    required this.reacted,
    required this.onTap,
  });

  final String emoji;
  final bool reacted;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final url = EmojiHandler().getEmojiUrl(emoji);
    final shape = context.shapes.circle();
    return Semantics(
      selected: reacted,
      child: FluxPressable(
        semanticLabel: emoji,
        onTap: onTap,
        shape: shape,
        child: Container(
          width: 40,
          height: 40,
          padding: const EdgeInsets.all(7),
          decoration: reacted
              ? ShapeDecoration(
                  color: theme.colorScheme.primaryContainer,
                  shape: shape,
                )
              : null,
          child: Image(
            image: emojiImageProvider(url),
            errorBuilder: (_, _, _) =>
                FittedBox(fit: BoxFit.scaleDown, child: Text(emoji)),
          ),
        ),
      ),
    );
  }
}

// ======================= 桌面端:右键/更多 锚点菜单 =======================

/// 桌面锚点菜单(右键、hover 工具条"更多"共用):
/// 首行 reaction 条 + 动作项,showFluxMenu 外壳。
Future<ChatMessageMenuResult?> showChatMessageContextMenu({
  required BuildContext context,
  required Offset globalPosition,
  required ChatMessage message,
  required ChatMessageCaps caps,
  required List<String> quickReactions,
}) {
  final overlay =
      Navigator.of(context).overlay!.context.findRenderObject() as RenderBox;
  final anchor = overlay.globalToLocal(globalPosition);
  final position = RelativeRect.fromRect(
    anchor & Size.zero,
    Offset.zero & overlay.size,
  );
  final items = _buildChatMenuItems(
    context,
    caps: caps,
    deleted: message.isDeleted,
  );
  return showFluxMenu<ChatMessageMenuResult>(
    context: context,
    position: position,
    items: [
      if (!message.isDeleted)
        _ReactionRowEntry(message: message, quickReactions: quickReactions),
      for (final item in items)
        FluxMenuItem<ChatMessageMenuResult>(
          value: (item.action, null),
          height: 42,
          child: Row(
            children: [
              AppIcon(
                item.icon,
                size: 20,
                color: item.destructive
                    ? FluxTheme.of(context).colorScheme.error
                    : FluxTheme.of(context).colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Text(
                item.label,
                style: item.destructive
                    ? TextStyle(color: FluxTheme.of(context).colorScheme.error)
                    : null,
              ),
            ],
          ),
        ),
    ],
  );
}

/// 弹出菜单首行:快速 reaction 行(自绘 entry,点击带值收起菜单)
class _ReactionRowEntry extends FluxMenuEntry<ChatMessageMenuResult> {
  final ChatMessage message;
  final List<String> quickReactions;

  const _ReactionRowEntry({
    required this.message,
    required this.quickReactions,
  });

  @override
  double get height => 48;

  @override
  bool represents(ChatMessageMenuResult? value) => false;

  @override
  State<_ReactionRowEntry> createState() => _ReactionRowEntryState();
}

class _ReactionRowEntryState extends State<_ReactionRowEntry> {
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      child: _ReactionButtons(
        message: widget.message,
        quickReactions: widget.quickReactions.take(5),
        onSelect: (emoji) => Navigator.pop(context, (null, emoji)),
        onMore: () async {
          final selected = await showChatEmojiPicker(context, desktop: true);
          if (selected != null && context.mounted) {
            Navigator.pop(context, (null, selected));
          }
        },
      ),
    );
  }
}

// ============================ 菜单项定义 ============================

/// 长按预览和桌面右键共用同一份可用操作。
class _ChatMenuItemSpec {
  final ChatMessageAction action;
  final AppIconSpec icon;
  final String label;
  final bool destructive;

  const _ChatMenuItemSpec(
    this.action,
    this.icon,
    this.label, {
    this.destructive = false,
  });
}

/// 菜单项(顺序与网页版 secondaryActions 一致:链接/文本/回复/编辑/删除/恢复)
List<_ChatMenuItemSpec> _buildChatMenuItems(
  BuildContext context, {
  required ChatMessageCaps caps,
  required bool deleted,
}) {
  final l10n = context.l10n;
  return [
    if (caps.canReply)
      _ChatMenuItemSpec(
        ChatMessageAction.reply,
        AppIcons.reply,
        l10n.chat_menuReply,
      ),
    _ChatMenuItemSpec(
      ChatMessageAction.copyLink,
      AppIcons.link,
      l10n.chat_menuCopyLink,
    ),
    _ChatMenuItemSpec(
      ChatMessageAction.bookmark,
      caps.bookmarked ? AppIcons.bookmarkRemove : AppIcons.bookmarkAdd,
      caps.bookmarked ? l10n.chat_menuRemoveBookmark : l10n.chat_menuBookmark,
    ),
    if (!deleted)
      _ChatMenuItemSpec(
        ChatMessageAction.copyText,
        AppIcons.copy,
        l10n.chat_menuCopy,
      ),
    if (!deleted)
      _ChatMenuItemSpec(
        ChatMessageAction.select,
        AppIcons.checklist,
        l10n.chat_menuSelect,
      ),
    if (caps.canEdit)
      _ChatMenuItemSpec(
        ChatMessageAction.edit,
        AppIcons.compose,
        l10n.chat_menuEdit,
      ),
    if (caps.canManagePins)
      caps.pinned
          ? _ChatMenuItemSpec(
              ChatMessageAction.unpin,
              AppIcons.unpin,
              l10n.chat_menuUnpin,
            )
          : _ChatMenuItemSpec(
              ChatMessageAction.pin,
              AppIcons.pin,
              l10n.chat_menuPin,
            ),
    if (caps.canFlag)
      _ChatMenuItemSpec(
        ChatMessageAction.flag,
        AppIcons.report,
        l10n.chat_menuFlag,
      ),
    if (caps.canDelete)
      _ChatMenuItemSpec(
        ChatMessageAction.delete,
        AppIcons.trash,
        l10n.chat_menuDelete,
        destructive: true,
      ),
    if (caps.canRestore)
      _ChatMenuItemSpec(
        ChatMessageAction.restore,
        AppIcons.restoreTrash,
        l10n.chat_menuRestore,
      ),
  ];
}
