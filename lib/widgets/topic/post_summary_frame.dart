import 'package:common_ui/common_ui.dart' show UiShapesContext;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../common/skeleton.dart';
import '../layout/constrained_content.dart';
import 'topic_card.dart' show TopicCardInteractiveSurface;
import 'topic_card_appearance.dart';

/// 草稿和待审核内容共用列表外壳。类型、操作和状态由各自页面提供。
class PostSummaryFrame extends StatelessWidget {
  const PostSummaryFrame({
    super.key,
    required this.index,
    this.selected = false,
    this.onTap,
    required this.child,
  });

  final int index;
  final bool selected;
  final VoidCallback? onTap;
  final Widget child;

  @override
  Widget build(BuildContext context) => ConstrainedContent(
    child: FeedCardFrame(
      first: index == 0,
      inset: false,
      selected: selected,
      interactive: onTap == null
          ? null
          : (face) => TopicCardInteractiveSurface(
              borderRadius: context.shapes.borderRadius(
                TopicCardAppearance.of(FluxTheme.of(context)).radius,
              ),
              onTap: onTap,
              child: face,
            ),
      child: child,
    ),
  );
}

/// 首行按类型和操作的实际布局占位，标题与摘要跟随实卡留白。
class PostSummaryListSkeleton extends StatelessWidget {
  const PostSummaryListSkeleton({
    super.key,
    required this.topInset,
    required this.itemCount,
    required this.header,
  });

  final double topInset;
  final int itemCount;
  final Widget header;

  @override
  Widget build(BuildContext context) => Skeleton(
    child: ListView.builder(
      padding: FeedCardFrame.listPadding(context, topInset),
      itemCount: itemCount,
      itemBuilder: (context, index) => PostSummaryFrame(
        index: index,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            header,
            const SizedBox(height: 12),
            SkeletonBox(width: double.infinity, height: 18),
            const SizedBox(height: 8),
            SkeletonBox(width: double.infinity, height: 14),
            const SizedBox(height: 4),
            SkeletonBox(width: 200, height: 14),
          ],
        ),
      ),
    ),
  );
}
