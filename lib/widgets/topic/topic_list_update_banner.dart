import 'package:common_ui/common_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../providers/topic_list/filter_provider.dart';

String _updateLabel(
  BuildContext context,
  TopicListFilter filter,
  bool newNewView,
  int count,
) => switch (filter) {
  TopicListFilter.unread => context.l10n.topics_viewUnreadTopics(count),
  TopicListFilter.newTopics when !newNewView =>
    context.l10n.topics_viewNewOnlyTopics(count),
  _ => context.l10n.topics_viewNewTopics(count),
};

/// 顶栏和分类行的更新入口。窄栏显示短计数，悬停和读屏保留完整说明。
class TopicListUpdateButton extends StatelessWidget {
  const TopicListUpdateButton({
    super.key,
    required this.count,
    required this.filter,
    required this.newNewView,
    required this.loading,
    required this.onTap,
    this.showArrow = false,
  });

  final int count;
  final TopicListFilter filter;
  final bool newNewView;
  final bool loading;
  final VoidCallback onTap;
  final bool showArrow;

  @override
  Widget build(BuildContext context) {
    final label = loading && count == 0
        ? context.l10n.common_loading
        : _updateLabel(context, filter, newNewView, count);
    final accent = context.emphasis.accent;
    final number = count > 99 ? '99+' : '$count';
    final text = context.l10n.topics_updateCount(number);
    return FluxTooltip(
      message: label,
      excludeFromSemantics: true,
      child: FluxButton(
        variant: FluxButtonVariant.plain,
        semanticLabel: label,
        onPressed: loading ? null : onTap,
        style: FluxButtonStyle.fixed(
          foregroundColor: accent,
          minimumSize: const Size(FluxSpacing.touchTarget, 40),
          padding: const EdgeInsets.symmetric(horizontal: FluxSpacing.small),
          textStyle: FluxTheme.of(context).text.detail
              .copyWith(fontSize: 13, fontWeight: FontWeight.w500),
        ),
        child: ExcludeSemantics(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final width = TextPainter.computeWidth(
                text: TextSpan(
                  text: text,
                  style: DefaultTextStyle.of(context).style,
                ),
                textDirection: Directionality.of(context),
                textScaler: MediaQuery.textScalerOf(context),
              );
              const arrowSize = 16.0;
              const gap = 4.0;
              final short = showArrow || count > 99 ? number : '+$number';
              final fullWidth = width + (showArrow ? arrowSize + gap : 0);
              return Stack(
                alignment: Alignment.center,
                children: [
                  // 进度覆盖原文字，加载时不改变分类前缀的可用宽度。
                  Opacity(
                    opacity: loading ? 0 : 1,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (showArrow) ...[
                            AppIcon(AppIcons.up, size: arrowSize, color: accent),
                            const SizedBox(width: gap),
                          ],
                          Text(
                            fullWidth > bounds.maxWidth ? short : text,
                            maxLines: 1,
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (loading)
                    FluxCircularProgress(
                      size: 16,
                      strokeWidth: 2,
                      color: accent,
                    ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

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
    final label = _updateLabel(context, filter, newNewView, count);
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
