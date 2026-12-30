import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/chat/chat_channel.dart';
import '../../providers/chat/chat_channels_provider.dart';
import '../../utils/chat_action_feedback.dart';
import '../../utils/dialog_utils.dart';

/// 取消关注私信频道不会退出群成员关系。
String chatLeaveLabel(AppLocalizations labels, ChatChannel channel) {
  if (!channel.isDirectMessage) return labels.chat_leaveChannel;
  return channel.isGroupDm ? labels.chat_hideGroup : labels.chat_leave;
}

Future<bool> showLeaveChatDialog(
  BuildContext context,
  ChatChannel channel,
) async {
  final owner = ModalRoute.of(context);
  final result = await showAppDialog<bool>(
    context: context,
    builder: (_) => _LeaveChatDialog(channel),
  );
  return result == true && context.mounted && owner?.isCurrent != false;
}

class _LeaveChatDialog extends ConsumerStatefulWidget {
  const _LeaveChatDialog(this.channel);

  final ChatChannel channel;

  @override
  ConsumerState<_LeaveChatDialog> createState() => _LeaveChatDialogState();
}

class _LeaveChatDialogState extends ConsumerState<_LeaveChatDialog> {
  bool _busy = false;

  Future<void> _leave() async {
    if (_busy) return;
    final dialog = ModalRoute.of<bool>(context)!;
    if (!dialog.isCurrent) return;
    setState(() => _busy = true);
    try {
      await ref
          .read(chatChannelsProvider.notifier)
          .leaveChannel(widget.channel.id);
    } catch (error) {
      if (!mounted || !dialog.isActive) return;
      setState(() => _busy = false);
      showChatActionError(
        error,
        widget.channel.isDirectMessage
            ? context.l10n.chat_hideConversationFailed
            : context.l10n.chat_leaveChannelFailed,
      );
      return;
    }
    if (!mounted || !dialog.isActive) return;
    if (dialog.isCurrent) {
      Navigator.of(context).pop(true);
    } else {
      // 列表已更新。仅移除原确认框，不触发调用页继续返回。
      Navigator.of(context).removeRoute(dialog);
    }
  }

  @override
  Widget build(BuildContext context) {
    final channel = widget.channel;
    final labels = context.l10n;
    final name = channel.title?.trim() ?? '';
    final (title, hint) = switch (channel) {
      ChatChannel(isDirectMessage: false) => (
        name.isEmpty
            ? labels.chat_leaveChannelConfirm
            : labels.chat_leaveNamedChannelConfirm(name),
        labels.chat_leaveChannelHint,
      ),
      ChatChannel(isGroupDm: true) => (
        labels.chat_hideGroupConfirm,
        labels.chat_hideGroupHint,
      ),
      _ => (labels.chat_leaveConfirm, labels.chat_leaveHint),
    };
    return PopScope<bool>(
      canPop: !_busy,
      child: FluxAlertDialog(
        title: Text(title),
        content: Text(hint),
        actions: [
          FluxDialogAction.cancel(
            child: FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: _busy ? null : () => Navigator.of(context).pop(false),
              child: Text(labels.common_cancel),
            ),
          ),
          FluxButton(
            variant: FluxButtonVariant.plain,
            style: FluxButtonStyle.fixed(
              foregroundColor: FluxTheme.of(context).colors.danger,
            ),
            onPressed: _busy ? null : _leave,
            icon: _busy ? const FluxSpinner(size: 16) : null,
            child: Text(chatLeaveLabel(labels, channel)),
          ),
        ],
      ),
    );
  }
}
