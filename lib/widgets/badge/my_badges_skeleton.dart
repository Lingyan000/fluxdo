import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../common/skeleton.dart';
import '../../../../../l10n/s.dart';

/// 我的徽章页骨架屏
class MyBadgesSkeleton extends StatelessWidget {
  const MyBadgesSkeleton({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colorScheme = theme.colorScheme;

    return Skeleton(
      child: CustomScrollView(
        slivers: [
          // AppBar 骨架
          FluxSliverBar.large(
            title: Text(S.current.badge_myBadges),
            expandedHeight: 200,
            expandedContent: Align(
              alignment: Alignment.bottomLeft,
              child: Padding(
                padding: EdgeInsets.only(
                  left: 20 + MediaQuery.paddingOf(context).left,
                  right: 20 + MediaQuery.paddingOf(context).right,
                  bottom: 20,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SkeletonBox(width: 50, height: 14),
                    const SizedBox(height: 8),
                    SkeletonBox(width: 40, height: 36),
                    const SizedBox(height: 6),
                    SkeletonBox(width: 36, height: 14),
                  ],
                ),
              ),
            ),
            background: Container(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    colorScheme.surface,
                    colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
                  ],
                ),
              ),
            ),
          ),
          const SliverPadding(padding: EdgeInsets.only(top: 16)),
          // 徽章分类骨架
          _buildBadgeSectionSkeleton(context),
          _buildBadgeSectionSkeleton(context),
          const SliverPadding(padding: EdgeInsets.only(bottom: 48)),
        ],
      ),
    );
  }

  Widget _buildBadgeSectionSkeleton(BuildContext context) {
    return SliverMainAxisGroup(
      slivers: [
        // 分类标题骨架
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 12),
          sliver: SliverToBoxAdapter(
            child: Row(
              children: [
                SkeletonBox(width: 20, height: 20, borderRadius: 4),
                const SizedBox(width: 12),
                SkeletonBox(width: 60, height: 18),
                const Spacer(),
                SkeletonBox(width: 28, height: 22, borderRadius: 11),
              ],
            ),
          ),
        ),
        // 徽章网格骨架
        SliverPadding(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          sliver: SliverGrid(
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 220,
              childAspectRatio: 1.35,
              crossAxisSpacing: 16,
              mainAxisSpacing: 16,
            ),
            delegate: SliverChildBuilderDelegate(
              (context, index) => _buildBadgeItemSkeleton(context),
              childCount: 4,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildBadgeItemSkeleton(BuildContext context) {
    final theme = FluxTheme.of(context);

    return Container(
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        shape: RoundedSuperellipseBorder(
          borderRadius: context.shapes.borderRadius(20),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          // 图标骨架
          SkeletonCircle(size: 48),
          const SizedBox(height: 8),
          // 名称骨架
          SkeletonBox(width: 80, height: 14),
          const SizedBox(height: 4),
          SkeletonBox(width: 60, height: 14),
        ],
      ),
    );
  }
}
