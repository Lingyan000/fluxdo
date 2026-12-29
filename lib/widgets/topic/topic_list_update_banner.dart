import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../providers/topic_list/filter_provider.dart';

class TopicListUpdateBanner extends StatelessWidget {
  const TopicListUpdateBanner({
    super.key,
    required this.count,
    required this.filter,
    required this.newNewView,
    required this.loading,
    required this.onTap,
  });

  final int count;
  final TopicListFilter filter;
  final bool newNewView;
  final bool loading;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = FluxTheme.of(context).colorScheme;
    final label = switch (filter) {
      TopicListFilter.unread => context.l10n.topics_viewUnreadTopics(count),
      TopicListFilter.newTopics when !newNewView =>
        context.l10n.topics_viewNewOnlyTopics(count),
      _ => context.l10n.topics_viewNewTopics(count),
    };
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      child: FluxSurface(
        color: colors.primaryContainer.withValues(alpha: 0.2),
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
        ),
        child: FluxPressable(
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
          onTap: loading ? null : onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Center(
              child: loading
                  ? SizedBox(
                      width: 16,
                      height: 16,
                      child: FluxCircularProgress(
                        size: 36,
                        strokeWidth: 2,
                        color: context.emphasis.accent,
                      ),
                    )
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        AppIcon(
                          AppIcons.up,
                          size: 14,
                          color: context.emphasis.accent,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          label,
                          style: TextStyle(
                            color: context.emphasis.accent,
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
      ),
    );
  }
}
