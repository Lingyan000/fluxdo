import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../../l10n/s.dart';
import '../../../../models/topic.dart';
import '../../../../utils/fluxdo_render_callbacks.dart';
import '../../../../utils/time_utils.dart';
import '../../../../theme/app_colors.dart';

/// 帖子提示横条（新用户首发帖、回归用户、自定义通知）
class PostNoticeWidget extends StatelessWidget {
  final PostNotice notice;
  final String username;

  const PostNoticeWidget({
    super.key,
    required this.notice,
    required this.username,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final isCustom = notice.type == 'custom';

    // custom 类型用浅红色，其他用浅蓝色
    final bgColor = isCustom
        ? (isDark
              ? context.appColors.red.withValues(alpha: 0.1)
              : context.appColors.red.withValues(alpha: 0.06))
        : (isDark
              ? context.appColors.blue.withValues(alpha: 0.1)
              : context.appColors.blue.withValues(alpha: 0.06));
    final borderColor = isCustom
        ? context.appColors.red.withValues(alpha: 0.2)
        : context.appColors.blue.withValues(alpha: 0.2);
    final iconColor = isCustom
        ? (isDark ? context.appColors.red.shade300 : context.appColors.red.shade600)
        : (isDark ? context.appColors.blue.shade300 : context.appColors.blue.shade600);

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: ShapeDecoration(
        color: bgColor,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(8),
          side: BorderSide(color: borderColor, width: 0.5),
        ),
      ),
      child: _buildContent(theme, iconColor),
    );
  }

  Widget _buildContent(FluxThemeData theme, Color iconColor) {
    switch (notice.type) {
      case 'new_user':
        return _buildTextNotice(
          theme,
          icon: AppIcons.applause,
          iconColor: iconColor,
          text: S.current.post_firstPostNotice(username),
        );
      case 'returning_user':
        final lastTime = TimeUtils.parseUtcTime(notice.lastPostedAt);
        final timeText = lastTime != null
            ? TimeUtils.formatRelativeTime(lastTime)
            : S.current.post_longTimeAgo;
        return _buildTextNotice(
          theme,
          icon: AppIcons.pointRight,
          iconColor: iconColor,
          text: S.current.post_returningUserNotice(username, timeText),
        );
      case 'custom':
        if (notice.cooked != null && notice.cooked!.isNotEmpty) {
          return Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: AppIcon(
                  AppIcons.warning,
                  size: 14,
                  color: iconColor,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child:
                    FluxdoRenderCallbacks.generic(
                      heroTagNamespace: 'post_notice',
                    ).render(
                      cookedHtml: notice.cooked!,
                      baseTextStyle: theme.textTheme.bodySmall?.copyWith(
                        height: 1.5,
                      ),
                      selectionEnabled: false,
                      // 提示框已提供留白，去掉首尾段落外边距以对齐图标。
                      trimTopMargin: true,
                      trimBottomMargin: true,
                    ),
              ),
            ],
          );
        }
        return const SizedBox.shrink();
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildTextNotice(
    FluxThemeData theme, {
    required AppIconSpec icon,
    required Color iconColor,
    required String text,
  }) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2),
          child: AppIcon(icon, size: 14, color: iconColor),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: theme.textTheme.bodySmall?.copyWith(height: 1.5),
          ),
        ),
      ],
    );
  }
}
