import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../models/chat/chat_message.dart';
import '../../models/topic.dart';
import '../../services/discourse/discourse_service.dart';
import '../../services/preloaded_data_service.dart';
import '../../services/toast_service.dart';
import '../../utils/chat_action_feedback.dart';
import '../../utils/dialog_utils.dart';
import '../../widgets/common/flag_reason_list.dart';

/// 举报聊天消息(结构对齐 PostFlagSheet;类型按消息 available_flags 过滤)
Future<void> showChatFlagSheet({
  required BuildContext context,
  required ChatMessage message,
}) {
  return showAppBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: FluxSwatches.transparent,
    enableDrag: false, // 举报表单:禁止下滑误关丢失输入
    builder: (context) => _ChatFlagSheet(message: message),
  );
}

class _ChatFlagSheet extends StatefulWidget {
  final ChatMessage message;

  const _ChatFlagSheet({required this.message});

  @override
  State<_ChatFlagSheet> createState() => _ChatFlagSheetState();
}

class _ChatFlagSheetState extends State<_ChatFlagSheet> {
  FlagType? _selectedType;
  final _messageController = TextEditingController();
  bool _isSubmitting = false;
  List<FlagType> _flagTypes = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _loadFlagTypes();
    // 补充说明必填时,输入变化要实时解禁提交按钮
    _messageController.addListener(() {
      if (_selectedType?.requireMessage == true) setState(() {});
    });
  }

  @override
  void dispose() {
    _messageController.dispose();
    super.dispose();
  }

  Future<void> _loadFlagTypes() async {
    final preloaded = PreloadedDataService();
    final types = await preloaded.getPostActionTypes();
    if (!mounted) return;
    final allowed = widget.message.availableFlags.toSet();
    setState(() {
      final source = types != null && types.isNotEmpty
          ? types.map((t) => FlagType.fromJson(t)).toList()
          : FlagType.defaultTypes;
      // 服务端 available_flags 是权威口径(已按 DM/权限/是否本人过滤)
      _flagTypes =
          source
              .where(
                (f) => f.isFlag && f.enabled && allowed.contains(f.nameKey),
              )
              .toList()
            ..sort((a, b) => a.position.compareTo(b.position));
      _isLoading = false;
    });
  }

  Future<void> _submit() async {
    final type = _selectedType;
    if (type == null || _isSubmitting) return;
    setState(() => _isSubmitting = true);
    try {
      await DiscourseService().flagChatMessage(
        widget.message.channelId,
        widget.message.id,
        flagTypeId: type.id,
        message: _messageController.text.isNotEmpty
            ? _messageController.text
            : null,
      );
      if (mounted) {
        Navigator.pop(context);
        ToastService.showSuccess(S.current.chat_flagSuccess);
      }
    } catch (e) {
      if (!mounted) return;
      setState(() => _isSubmitting = false);
      showChatActionError(e, context.l10n.chat_flagFailed);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final needMessage = _selectedType?.requireMessage == true;

    return FluxSheetScaffold(
      style: FluxSheetVariant.card,
      maxHeightFactor: 0.7,
      contentPadding: EdgeInsets.zero,
      titleWidget: Row(
        children: [
          AppIcon(AppIcons.report, color: theme.colorScheme.error),
          const SizedBox(width: 8),
          Text(
            context.l10n.chat_flagTitle,
            style: theme.textTheme.titleMedium?.copyWith(
              fontWeight: FontWeight.w600,
            ),
          ),
        ],
      ),
      footer: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: SizedBox(
          width: double.infinity,
          child: FluxButton(
            onPressed:
                _selectedType == null ||
                    _isSubmitting ||
                    _isLoading ||
                    (needMessage && _messageController.text.trim().isEmpty)
                ? null
                : _submit,
            child: _isSubmitting
                ? const FluxSpinner(size: 20)
                : Text(context.l10n.chat_flagSubmit),
          ),
        ),
      ),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (_isLoading)
              const Center(
                child: Padding(
                  padding: EdgeInsets.all(20),
                  child: FluxSpinner(),
                ),
              )
            else if (_flagTypes.isEmpty)
              Text(
                context.l10n.chat_flagNoTypes,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              )
            else
              FlagReasonList(
                namespace: 'chat',
                username: widget.message.user?.username ?? '',
                types: _flagTypes,
                selected: _selectedType,
                onChanged: (type) => setState(() => _selectedType = type),
              ),
            if (needMessage) ...[
              const SizedBox(height: 16),
              FluxTextField(
                controller: _messageController,
                minLines: 2,
                maxLines: 4,
                decoration: FluxInputDecoration(
                  hintText: context.l10n.chat_flagMessageHint,
                  contentPadding: const EdgeInsets.all(12),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
