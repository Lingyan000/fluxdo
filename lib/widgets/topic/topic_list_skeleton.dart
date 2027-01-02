import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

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
    final body = _TopicCardSkeleton(
      messageStyle: messageStyle,
      continuous: continuous,
    );
    return Skeleton(
      child: ListView.builder(
        primary: false,
        physics: const NeverScrollableScrollPhysics(),
        padding: padding,
        itemCount: 8,
        itemBuilder: (context, index) {
          final row = continuous
              ? withTopicRowDivider(context, body, first: index == 0)
              : body;
          return mobile ? row : ConstrainedContent(child: row);
        },
      ),
    );
  }
}

/// 共用实卡的内外边距，私信和普通话题只区分内容排列。
class _TopicCardSkeleton extends StatelessWidget {
  const _TopicCardSkeleton({
    required this.messageStyle,
    required this.continuous,
  });

  final bool messageStyle;
  final bool continuous;

  @override
  Widget build(BuildContext context) {
    final appearance = TopicCardAppearance.of(
      FluxTheme.of(context),
      messageStyle: messageStyle,
      continuous: continuous,
    );
    final content = Padding(
      padding: appearance.padding,
      child: messageStyle ? _message() : _topic(),
    );
    return continuous ? content : appearance.frame(context, child: content);
  }

  Widget _topic() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      // 标题满宽两行(次行部分宽)
      SkeletonBox(width: double.infinity, height: 16),
      const SizedBox(height: 4),
      SkeletonBox(width: 180, height: 16),
      const SizedBox(height: 8),
      // 署名块:头像 32 跨两行,右侧昵称/时间、分类/统计
      Row(
        children: [
          const SkeletonCircle(size: 32),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    SkeletonBox(width: 72, height: 11),
                    const Spacer(),
                    SkeletonBox(width: 44, height: 11),
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    SkeletonBox(width: 110, height: 11),
                    const Spacer(),
                    SkeletonBox(width: 32, height: 11),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    ],
  );

  Widget _message() => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      const SkeletonCircle(size: 40),
      const SizedBox(width: 10),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // 发件人 ······ 时间
            Row(
              children: [
                SkeletonBox(width: 96, height: 14),
                const Spacer(),
                SkeletonBox(width: 44, height: 11),
              ],
            ),
            const SizedBox(height: 6),
            // 会话主题
            SkeletonBox(width: double.infinity, height: 14),
          ],
        ),
      ),
    ],
  );
}
