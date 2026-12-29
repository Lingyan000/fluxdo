import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../l10n/s.dart';
import '../../providers/read_later_provider.dart';
import '../../utils/responsive.dart';
import '../common/emoji_text.dart';
import 'read_later_overlay.dart';

/// 最近加入的话题可直接续读，右侧独立打开完整清单。
class ReadLaterFeedEntry extends ConsumerWidget {
  const ReadLaterFeedEntry({super.key});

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
        child: Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: FluxListItem(
            index: 0,
            count: 1,
            outerRadius: 16,
            color: PageBackgroundScope.contentColor(
              context,
              colors.surfaceContainerLow,
            ),
            child: Row(
              children: [
                Expanded(
                  child: FluxPressable(
                    key: const ValueKey('read-later-resume'),
                    onTap: () =>
                        ReadLaterOverlay.openTopic(item, fromFeed: true),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(14, 10, 8, 10),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  AppIcon(
                                    AppIcons.readLater,
                                    color: accent,
                                    size: 17,
                                  ),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      l10n.readLater_title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelLarge
                                          ?.copyWith(color: accent),
                                    ),
                                  ),
                                ],
                              ),
                              if (number != null)
                                Text(
                                  l10n.readLater_readAt(number),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelMedium?.copyWith(
                                    color: colors.onSurfaceVariant,
                                  ),
                                ),
                            ],
                          ),
                          const SizedBox(height: 3),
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
                  ),
                ),
                SizedBox(
                  height: 24,
                  child: FluxDivider.vertical(
                    width: 1,
                    color: colors.outlineVariant,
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
      ),
    );
  }
}
