import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../providers/read_later_provider.dart';
import '../../utils/responsive.dart';
import '../common/emoji_text.dart';
import '../topic/pinned_topics_header.dart';
import 'read_later_overlay.dart';

/// 最近加入的话题可直接续读，右侧独立打开完整清单。
class ReadLaterFeedEntry extends ConsumerWidget {
  const ReadLaterFeedEntry({super.key, this.groupCount = 1});

  final int groupCount;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(readLaterProvider);
    if (items.isEmpty) return const SizedBox.shrink();
    final item = items.first;
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final accent = context.emphasis.accent;
    final l10n = context.l10n;
    final title = item.title.trim().isEmpty
        ? l10n.userProfile_topicHash('${item.topicId}')
        : item.title;
    final number = item.scrollToPostNumber;
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: Breakpoints.maxContentWidth,
        ),
        child: PinnedTopicsGroup.item(
          context,
          index: 0,
          count: groupCount,
          child: Row(
            children: [
              Expanded(
                child: FluxPressable(
                  key: const ValueKey('read-later-resume'),
                  onTap: () => ReadLaterOverlay.openTopic(item, fromFeed: true),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 9, 6, 9),
                    child: Row(
                      children: [
                        AppIcon(AppIcons.readLater, color: accent, size: 17),
                        const SizedBox(width: 9),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Wrap(
                                spacing: 8,
                                children: [
                                  Text(
                                    l10n.readLater_title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelMedium
                                        ?.copyWith(
                                          color: colors.onSurfaceVariant,
                                        ),
                                  ),
                                  if (number != null)
                                    Text(
                                      l10n.readLater_readAt(number),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelMedium
                                          ?.copyWith(
                                            color: colors.onSurfaceVariant,
                                          ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 2),
                              EmojiText(
                                title,
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.titleSmall?.copyWith(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              FluxButton(
                variant: FluxButtonVariant.plain,
                key: const ValueKey('read-later-all'),
                onPressed: () => ReadLaterOverlay.show(fromFeed: true),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(l10n.common_all),
                    const SizedBox(width: 5),
                    Text('${items.length}'),
                    AppIcon(AppIcons.chevronRight, size: 18),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
