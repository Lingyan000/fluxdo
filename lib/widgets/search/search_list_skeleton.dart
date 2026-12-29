import 'package:common_ui/common_ui.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../utils/responsive.dart';
import '../common/skeleton.dart';
import '../topic/topic_card_appearance.dart';
import '../topic/topic_item_builder.dart' show topicCardWidthFor;

/// 搜索结果列表骨架屏 — 匹配 SearchPostCard 的标题置顶布局:
/// 标题两行 / 摘要两行 / 头像跨两行 + 用户名·时间 / 分类·统计
class SearchListSkeleton extends StatelessWidget {
  final EdgeInsetsGeometry padding;

  const SearchListSkeleton({
    super.key,
    this.padding = const EdgeInsets.all(16),
  });

  static const _specs = <_SearchSkeletonSpec>[
    _SearchSkeletonSpec(
      titleLine2Factor: 0.72,
      blurbLine2Factor: 0.84,
      authorWidth: 76,
      categoryWidth: 116,
    ),
    _SearchSkeletonSpec(
      titleLine2Factor: 0.54,
      blurbLine2Factor: 0.68,
      authorWidth: 62,
      categoryWidth: 94,
    ),
    _SearchSkeletonSpec(
      titleLine2Factor: 0.84,
      blurbLine2Factor: 0.90,
      authorWidth: 88,
      categoryWidth: 128,
    ),
    _SearchSkeletonSpec(
      titleLine2Factor: 0.62,
      blurbLine2Factor: 0.74,
      authorWidth: 68,
      categoryWidth: 102,
    ),
    _SearchSkeletonSpec(
      titleLine2Factor: 0.78,
      blurbLine2Factor: 0.58,
      authorWidth: 82,
      categoryWidth: 86,
    ),
    _SearchSkeletonSpec(
      titleLine2Factor: 0.48,
      blurbLine2Factor: 0.80,
      authorWidth: 72,
      categoryWidth: 110,
    ),
  ];

  @override
  Widget build(BuildContext context) {
    final isMobile = Responsive.isMobile(context);
    final cardWidth = isMobile
        ? null
        : topicCardWidthFor(context, horizontalPadding: padding.horizontal);

    return Skeleton(
      child: ListView.builder(
        padding: padding,
        itemCount: _specs.length,
        itemBuilder: (context, index) {
          Widget card = _SearchPostCardSkeleton(spec: _specs[index]);
          if (cardWidth != null) {
            card = Center(
              child: SizedBox(width: cardWidth, child: card),
            );
          }
          return card;
        },
      ),
    );
  }
}

class _SearchSkeletonSpec {
  final double titleLine2Factor;
  final double blurbLine2Factor;
  final double authorWidth;
  final double categoryWidth;

  const _SearchSkeletonSpec({
    required this.titleLine2Factor,
    required this.blurbLine2Factor,
    required this.authorWidth,
    required this.categoryWidth,
  });
}

class _SearchPostCardSkeleton extends StatelessWidget {
  final _SearchSkeletonSpec spec;

  const _SearchPostCardSkeleton({required this.spec});

  @override
  Widget build(BuildContext context) {
    final appearance = TopicCardAppearance.of(FluxTheme.of(context));
    return FluxCard(
      color: appearance.background(context),
      margin: EdgeInsets.only(bottom: appearance.gap),
      clipBehavior: Clip.antiAlias,
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(appearance.radius),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 12,
          vertical: appearance.verticalPadding,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 标题满宽两行(次行错落宽度)
            const SkeletonBox(
              width: double.infinity,
              height: 15,
              borderRadius: 5,
            ),
            const SizedBox(height: 5),
            FractionallySizedBox(
              widthFactor: spec.titleLine2Factor,
              child: const SkeletonBox(
                width: double.infinity,
                height: 15,
                borderRadius: 5,
              ),
            ),
            const SizedBox(height: 8),
            // 摘要两行
            const SkeletonBox(width: double.infinity, height: 12),
            const SizedBox(height: 4),
            FractionallySizedBox(
              widthFactor: spec.blurbLine2Factor,
              child: const SkeletonBox(width: double.infinity, height: 12),
            ),
            const SizedBox(height: 10),
            // 署名块:头像 32 跨两行,右侧用户名/时间、分类/统计
            Row(
              children: [
                const SkeletonCircle(size: 32),
                const SizedBox(width: 8),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: SkeletonBox(
                              width: spec.authorWidth,
                              height: 11,
                            ),
                          ),
                          const SizedBox(width: 8),
                          const SkeletonBox(width: 44, height: 11),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Flexible(
                            child: SkeletonBox(
                              width: spec.categoryWidth,
                              height: 11,
                            ),
                          ),
                          const SizedBox(width: 8),
                          const SkeletonBox(width: 32, height: 11),
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// 最近搜索区域的轻量占位骨架（仅在首次无缓存且慢请求时展示）
class RecentSearchesSkeleton extends StatelessWidget {
  final EdgeInsetsGeometry padding;

  const RecentSearchesSkeleton({
    super.key,
    this.padding = const EdgeInsets.all(16),
  });

  @override
  Widget build(BuildContext context) {
    return Skeleton(
      child: ListView(
        padding: padding,
        physics: const NeverScrollableScrollPhysics(),
        children: const [
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 8, vertical: 16),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                SkeletonBox(width: 64, height: 14, borderRadius: 5),
                SkeletonBox(width: 32, height: 12),
              ],
            ),
          ),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            child: Wrap(
              spacing: 8,
              runSpacing: 12,
              children: [
                SkeletonBox(width: 108, height: 36, borderRadius: 18),
                SkeletonBox(width: 80, height: 36, borderRadius: 18),
                SkeletonBox(width: 104, height: 36, borderRadius: 18),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
