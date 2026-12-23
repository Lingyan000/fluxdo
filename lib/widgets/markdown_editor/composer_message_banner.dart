import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:share_plus/share_plus.dart';

import '../../l10n/s.dart';
import '../../models/composer_message.dart';
import '../../providers/preferences_provider.dart';
import '../../services/composer_message_controller.dart';
import '../../services/preloaded_data_service.dart';
import '../../services/toast_service.dart';
import '../../theme/app_colors.dart';
import '../../utils/fluxdo_render_callbacks.dart';
import '../../utils/share_utils.dart';
import '../user/avatar_action_menu.dart' show composeMessageToUser;

/// 提示与正文一起滚动。无消息时连外间距也不保留。
class ComposerMessageBanner extends StatelessWidget {
  const ComposerMessageBanner({
    super.key,
    required this.controller,
    required this.margin,
    this.compact = false,
  });

  final ComposerMessageController controller;
  final EdgeInsets margin;
  final bool compact;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: controller,
    builder: (context, message, _) {
      if (message == null) return const SizedBox.shrink();
      return Padding(
        padding: margin,
        child: TextFieldTapRegion(
          child: _MessageContent(
            key: ObjectKey(message),
            message: message,
            topicId: controller.topicId,
            compact: compact,
            onClose: controller.dismiss,
          ),
        ),
      );
    },
  );
}

class _MessageContent extends ConsumerStatefulWidget {
  const _MessageContent({
    super.key,
    required this.message,
    required this.topicId,
    required this.compact,
    required this.onClose,
  });

  final ComposerMessage message;
  final int? topicId;
  final bool compact;
  final VoidCallback onClose;

  @override
  ConsumerState<_MessageContent> createState() => _MessageContentState();
}

class _MessageContentState extends ConsumerState<_MessageContent> {
  bool _expanded = false;

  void _toggle() => setState(() => _expanded = !_expanded);

  String get _toggleLabel => _expanded
      ? context.l10n.post_foldFullText
      : context.l10n.post_unfoldFullText;

  IconData get _chevron =>
      _expanded ? Symbols.expand_less_rounded : Symbols.expand_more_rounded;

  Future<void> _shareTopic() async {
    final box = context.findRenderObject() as RenderBox;
    final url = ShareUtils.buildShareUrl(
      path: '/t/topic/${widget.topicId}',
      username: PreloadedDataService().currentUserSync?['username'] as String?,
      anonymousShare: ref.read(preferencesProvider).anonymousShare,
    );
    try {
      await SharePlus.instance.share(
        ShareParams(
          text: url,
          sharePositionOrigin: box.localToGlobal(Offset.zero) & box.size,
        ),
      );
    } catch (_) {
      if (mounted) ToastService.showError(context.l10n.common_shareFailed);
    }
  }

  Widget? _action() {
    final message = widget.message;
    final username = message.replyUsername;
    if (message.templateName == 'get-a-room' &&
        username != null &&
        username.isNotEmpty) {
      return IconButton(
        tooltip: context.l10n.post_sendPmTitle(username),
        icon: const Icon(Symbols.mail_rounded),
        onPressed: () => composeMessageToUser(
          context: context,
          username: username,
          topicId: widget.topicId,
        ),
      );
    }
    if (message.templateName == 'dominating-topic' &&
        widget.topicId != null &&
        PreloadedDataService().currentUserSync?['can_invite_to_forum'] ==
            true) {
      return IconButton(
        tooltip: context.l10n.common_share,
        icon: const Icon(Symbols.share_rounded),
        onPressed: _shareTopic,
      );
    }
    return null;
  }

  // 同一个 education 模板也用于回复限制、举报和已解决话题，需按消息 ID 区分。
  String? _summary(AppLocalizations l10n) => switch (widget.message.id) {
    'education' =>
      widget.topicId == null
          ? l10n.composer_postingTips
          : l10n.composer_replyTips,
    'too_many_replies' => l10n.composer_replyLimit,
    'dominating_topic' => l10n.composer_shareDiscussion,
    'get_a_room' => l10n.composer_suggestPm,
    'solved_topic' => l10n.post_topicSolved,
    'dont_feed_the_trolls' => l10n.composer_flaggedPostWarning,
    _ => null,
  };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final dark = theme.brightness == Brightness.dark;
    final flagged = widget.message.id == 'dont_feed_the_trolls';
    final warning = flagged || widget.message.urgent;
    final Color tint;
    final Color accent;
    final IconData icon;
    if (warning) {
      final orange = theme.appColors.orange;
      tint = orange;
      accent = dark
          ? orange.shade200
          : Color.alphaBlend(
              colors.onSurface.withValues(alpha: 0.33),
              orange.shade900,
            );
      icon = flagged ? Symbols.flag_rounded : Symbols.warning_rounded;
    } else {
      tint = context.emphasis.accent;
      accent = tint;
      icon = Symbols.info_rounded;
    }
    final body = theme.textTheme.bodyMedium!.copyWith(
      fontSize: 13.5,
      color: colors.onSurfaceVariant,
      height: 1.53,
      letterSpacing: 0,
    );
    final title = body.copyWith(
      fontWeight: FontWeight.w600,
      color: accent,
      height: 1.35,
    );

    return Semantics(
      liveRegion: true,
      child: Material(
        color: tint.withValues(alpha: dark ? 0.115 : 0.105),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(12),
        ),
        clipBehavior: Clip.antiAlias,
        child: IconButtonTheme(
          data: IconButtonThemeData(
            style: IconButton.styleFrom(
              foregroundColor: colors.onSurfaceVariant.withValues(alpha: 0.72),
              iconSize: 18,
              visualDensity: VisualDensity.compact,
            ),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(child: _headline(icon, title)),
                  ?_action(),
                  IconButton(
                    tooltip: context.l10n.common_close,
                    icon: const Icon(Symbols.close_rounded),
                    onPressed: widget.onClose,
                  ),
                ],
              ),
              if (_expanded)
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(12, 0, 12, 12),
                  child: _fullText(body),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _headline(IconData icon, TextStyle style) {
    final summary = _summary(context.l10n);
    final message = widget.message;
    const inset = 11.0;
    const iconSize = 17.0;
    const gap = 6.0;

    Widget line({required bool expandable}) {
      final label = Padding(
        padding: const EdgeInsetsDirectional.fromSTEB(inset, inset, 0, inset),
        child: Row(
          children: [
            Icon(icon, size: iconSize, color: style.color),
            const SizedBox(width: gap),
            Flexible(
              child: Text(
                summary ?? message.preview,
                style: style,
                maxLines: summary == null ? 1 : null,
                overflow: summary == null ? TextOverflow.ellipsis : null,
              ),
            ),
            if (expandable) ...[
              const SizedBox(width: 5),
              Icon(_chevron, size: 16, color: style.color),
            ],
          ],
        ),
      );
      if (!expandable) return label;
      return Semantics(
        expanded: _expanded,
        child: Tooltip(
          message: _toggleLabel,
          child: InkWell(onTap: _toggle, child: label),
        ),
      );
    }

    // 未知插件用原文首行。短文已完整显示时，只有带链接才需要展开。
    if (summary != null || message.hasLinks || _expanded) {
      return line(expandable: true);
    }
    return LayoutBuilder(
      builder: (context, bounds) {
        final width = bounds.maxWidth - inset - iconSize - gap;
        final painter = TextPainter(
          text: TextSpan(text: message.preview, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
          maxLines: 1,
          ellipsis: '…',
        )..layout(maxWidth: width > 0 ? width : 0);
        final expandable = painter.didExceedMaxLines;
        painter.dispose();
        return line(expandable: expandable);
      },
    );
  }

  Widget _fullText(TextStyle style) {
    final callbacks = FluxdoRenderCallbacks.generic(
      heroTagNamespace: 'composer_message_${widget.message.id}',
    );
    final body = callbacks.render(
      cookedHtml: widget.message.body,
      baseTextStyle: style,
      selectionEnabled: false,
      trimTopMargin: true,
      trimBottomMargin: true,
    );
    // 完整编辑器的头部已在正文滚动区，只有快捷回复需要限制高度。
    if (!widget.compact) return body;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 104),
      child: SingleChildScrollView(primary: false, child: body),
    );
  }
}
