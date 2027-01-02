import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../common/smart_avatar.dart';
import 'nested_post_gutter.dart';

/// 折叠态的帖子条（纯 UI 组件）
///
/// 显示：[⊕] username · N 条回复
/// 点击展开帖子及子树
///
/// 对应 Discourse CSS: `nested-post__collapsed-bar`
class NestedCollapsedBar extends StatelessWidget {
  final String username;
  final int replyCount;
  final VoidCallback onTap;

  const NestedCollapsedBar({
    super.key,
    required this.username,
    required this.replyCount,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);

    return FluxPressable(
      borderRadius: context.shapes.borderRadius(8),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            AppIcon(
              AppIcons.plusCircle,
              size: 16,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            const SizedBox(width: 6),
            Text(
              username,
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
                fontWeight: FontWeight.w500,
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Text(
                '·',
                style: TextStyle(
                  color: theme.colorScheme.onSurfaceVariant.withValues(
                    alpha: 0.5,
                  ),
                ),
              ),
            ),
            Text(
              context.l10n.nested_repliesCount(replyCount),
              style: theme.textTheme.labelSmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 折叠子回复胶囊里的回复者头像摘要。
typedef NestedReplierAvatar = ({String username, String avatarTemplate});

/// 子回复折叠胶囊：叠放前 3 位不同回复者的头像 + 「N 条回复 ⌄」。
///
/// 点击原地展开子回复；尚未预加载子回复时自动省略头像堆叠，只展示数量与图标。
class NestedRepliesCapsule extends StatelessWidget {
  final List<NestedReplierAvatar> repliers;
  final int replyCount;
  final VoidCallback onTap;
  final bool isLoading;

  static const double _avatarSize = 20.0;
  static const double _avatarOverlap = 6.0;

  const NestedRepliesCapsule({
    super.key,
    required this.repliers,
    required this.replyCount,
    required this.onTap,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final pillShape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(9999),
    );
    final ringColor = PageBackgroundScope.isActive(context)
        ? Color.alphaBlend(
            PageBackgroundScope.contentColor(context, theme.colorScheme.surface),
            theme.colorScheme.surface,
          )
        : theme.colorScheme.surface;
    final shownRepliers = repliers.take(3).toList(growable: false);

    return FluxElasticPress(
      child: FluxSurface(
        color: theme.colorScheme.surfaceContainerHighest.withValues(
          alpha: isDark ? 0.65 : 0.72,
        ),
        shape: pillShape,
        clipBehavior: Clip.antiAlias,
        child: FluxPressable(
          onTap: isLoading ? null : onTap,
          shape: pillShape,
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 30),
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: shownRepliers.isEmpty ? 12 : 5,
                end: 8,
                top: 4,
                bottom: 4,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (shownRepliers.isNotEmpty) ...[
                    _buildAvatarStack(shownRepliers, ringColor),
                    const SizedBox(width: 6),
                  ],
                  Text(
                    context.l10n.nested_repliesCount(replyCount),
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(width: 2),
                  if (isLoading)
                    const Padding(
                      padding: EdgeInsets.symmetric(horizontal: 2),
                      child: SizedBox(
                        width: 12,
                        height: 12,
                        child: FluxCircularProgress(size: 36, strokeWidth: 1.8),
                      ),
                    )
                  else
                    AppIcon(
                      AppIcons.chevronDown,
                      size: 16,
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildAvatarStack(
    List<NestedReplierAvatar> avatars,
    Color ringColor,
  ) {
    final step = _avatarSize - _avatarOverlap;
    final totalWidth = _avatarSize + (avatars.length - 1) * step;
    return SizedBox(
      width: totalWidth,
      height: _avatarSize,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          for (var i = 0; i < avatars.length; i++)
            Positioned(
              left: i * step,
              top: 0,
              child: SmartAvatar(
                imageUrl: avatars[i].avatarTemplate.isNotEmpty
                    ? NestedPostAvatar.resolveUrl(avatars[i].avatarTemplate)
                    : null,
                radius: _avatarSize / 2,
                fallbackText: avatars[i].username,
                border: Border.all(color: ringColor, width: 1.5),
              ),
            ),
        ],
      ),
    );
  }
}
