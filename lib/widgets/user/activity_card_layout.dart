import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../utils/responsive.dart';
import '../topic/topic_card.dart' show TopicCardInteractiveSurface;
import '../topic/topic_card_appearance.dart';

/// 活动列表与骨架按实际分栏宽度留白，滚动区域仍覆盖整栏。
class ActivityCardList extends StatelessWidget {
  const ActivityCardList({super.key, required this.builder});

  final Widget Function(BuildContext context, EdgeInsets padding) builder;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final extra = constraints.maxWidth - Breakpoints.maxContentWidth;
      return builder(
        context,
        EdgeInsets.symmetric(
          horizontal: constraints.hasBoundedWidth && extra > 0 ? extra / 2 : 0,
          vertical: 12,
        ),
      );
    },
  );
}

/// 通知、动态与加载占位共用卡面，整张卡响应点击与长按。
class ActivityCardFrame extends StatelessWidget {
  const ActivityCardFrame({
    super.key,
    required this.position,
    required this.child,
    this.leadingWidth = 0,
    this.inset = true,
    this.highlighted = false,
    this.onTap,
    this.onLongPress,
    this.onPreviewIntent,
  });

  final ({int index, int count}) position;
  final double leadingWidth;
  final bool inset;
  final Widget child;
  final bool highlighted;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final VoidCallback? onPreviewIntent;

  @override
  Widget build(BuildContext context) {
    final appearance = TopicCardAppearance.of(FluxTheme.of(context));
    final content = Padding(padding: appearance.padding, child: child);
    return FeedCardFrame(
      first: position.index == 0,
      leadingWidth: leadingWidth,
      inset: inset,
      padded: false,
      selected: highlighted,
      interactive: onTap == null
          ? null
          : (face) => TopicCardInteractiveSurface(
              onTap: onTap!,
              onLongPress: onLongPress,
              onPreviewIntent: onPreviewIntent,
              borderRadius: context.shapes.borderRadius(appearance.radius),
              child: face,
            ),
      child: content,
    );
  }
}

/// 头部按实际栏宽和字号排版，大字号下时间回到动作行自然换行。
class ActivityCardHeader extends StatelessWidget {
  const ActivityCardHeader({
    super.key,
    this.avatar,
    this.identity,
    required this.metadata,
    this.timestamp,
  });

  final Widget? avatar;
  final Widget? identity;
  final Widget metadata;
  final Widget? timestamp;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final inlineTime =
          constraints.maxWidth >=
          MediaQuery.textScalerOf(context).scale(14) * 17;
      // 只有头像加单行动作时，时间与该行一起在头像高度内居中
      final centered = avatar != null && identity == null;
      return Row(
        crossAxisAlignment: centered
            ? CrossAxisAlignment.center
            : CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                // 36dp 头像左对齐于 44dp 触控区，补足到 12dp 视觉间距。
                if (avatar != null) ...[avatar!, const SizedBox(width: 4)],
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (identity != null) ...[
                        identity!,
                        const SizedBox(height: 2),
                      ],
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          metadata,
                          if (!inlineTime && timestamp != null) timestamp!,
                        ],
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (inlineTime && timestamp != null) ...[
            const SizedBox(width: 8),
            ConstrainedBox(
              constraints: BoxConstraints(maxWidth: constraints.maxWidth * .28),
              child: Padding(
                padding: EdgeInsets.only(top: identity == null ? 0 : 2),
                child: timestamp!,
              ),
            ),
          ],
        ],
      );
    },
  );
}
