import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

import '../../models/topic_card_style.dart';
import '../../utils/responsive.dart';
import '../common/skeleton.dart';
import '../layout/constrained_content.dart';
import 'topic_card_appearance.dart';

/// 话题列表骨架屏
class TopicListSkeleton extends StatelessWidget {
  final EdgeInsetsGeometry padding;

  /// 私信先展示发件人，再展示主题。
  final bool messageStyle;
  final bool continuous;

  const TopicListSkeleton({
    super.key,
    this.padding = const EdgeInsets.all(12),
    this.messageStyle = false,
    this.continuous = true,
  });

  @override
  Widget build(BuildContext context) {
    final mobile = Responsive.isMobile(context);
    final appearance = TopicCardAppearance.of(
      FluxTheme.of(context),
      messageStyle: messageStyle,
      leadingWidth: TopicCardAppearance.avatarIndent(
        TopicCardStyleScope.current.avatarLayout,
      ),
      continuous: continuous,
    );
    final content = Padding(
      padding: appearance.padding,
      child: TopicSkeletonBody(
        avatarColumn: appearance.leadingWidth > 0,
        showMetadata: !messageStyle,
        children: messageStyle
            ? const [
                Row(
                  children: [
                    SkeletonBox(width: 96, height: 14),
                    Spacer(),
                    SkeletonBox(width: 44, height: 11),
                  ],
                ),
                SizedBox(height: 6),
                SkeletonBox(width: double.infinity, height: 14),
              ]
            : const [
                SkeletonBox(width: double.infinity, height: 16),
                SizedBox(height: 4),
                SkeletonBox(width: 180, height: 16),
                SizedBox(height: 8),
              ],
      ),
    );
    return Skeleton(
      child: ListView.builder(
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        padding: padding,
        itemCount: 8,
        itemBuilder: (context, index) {
          final row = continuous
              ? appearance.withDivider(context, content, first: index == 0)
              : appearance.frame(context, child: content);
          return mobile ? row : ConstrainedContent(child: row);
        },
      ),
    );
  }
}

/// 话题与搜索占位复用实卡的头像位置。私信的发件人与主题已经占两行。
class TopicSkeletonBody extends StatelessWidget {
  const TopicSkeletonBody({
    super.key,
    required this.avatarColumn,
    required this.children,
    this.showMetadata = true,
    this.authorWidth = 72,
    this.categoryWidth = 110,
  });

  final bool avatarColumn;
  final List<Widget> children;
  final bool showMetadata;
  final double authorWidth;
  final double categoryWidth;

  @override
  Widget build(BuildContext context) {
    Widget line(double start, double end) => Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Flexible(child: SkeletonBox(width: start, height: 11)),
        const SizedBox(width: 8),
        SkeletonBox(width: end, height: 11),
      ],
    );
    Widget metadata() {
      final lines = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          line(authorWidth, 44),
          const SizedBox(height: 6),
          line(categoryWidth, 32),
        ],
      );
      if (avatarColumn) return lines;
      return Row(
        children: [
          const SkeletonCircle(size: 32),
          const SizedBox(width: 8),
          Expanded(child: lines),
        ],
      );
    }

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [...children, if (showMetadata) metadata()],
    );
    if (!avatarColumn) return body;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SkeletonCircle(size: TopicCardAppearance.columnAvatarSize),
        const SizedBox(width: TopicCardAppearance.columnGap),
        Expanded(child: body),
      ],
    );
  }
}
