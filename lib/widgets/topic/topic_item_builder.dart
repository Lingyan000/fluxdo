import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../models/category.dart';
import '../../models/topic.dart';
import '../../models/topic_card_style.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/discourse_providers.dart';
import '../../services/topic_preview_preloader.dart';
import '../../utils/responsive.dart';
import '../common/morphing_dialog_anchor.dart';
import 'painted_topic_card.dart';
import 'topic_card.dart';
import 'topic_card_appearance.dart';
import 'topic_card_layout.dart';
import 'topic_expandable_excerpt.dart';
import 'topic_preview_dialog.dart';
import 'pinned_topics_header.dart';

/// 卡片和预热层共用同一宽度，扣除列表两侧内边距后再限制桌面最大宽度。
double topicCardWidthFor(
  BuildContext context, {
  double horizontalPadding = TopicCardAppearance.listInset * 2,
}) {
  final viewportWidth = MediaQuery.sizeOf(context).width - horizontalPadding;
  if (Responsive.isMobile(context)) return viewportWidth;
  return viewportWidth > Breakpoints.maxContentWidth
      ? Breakpoints.maxContentWidth
      : viewportWidth;
}

/// 话题卡自绘路径总开关:false 一键回退 widget 版 TopicCard
/// (验收期保险丝;稳定后与 widget 分支一并清理)
const bool kUsePaintedTopicCard = true;

/// 展示形态由列表选择，不由话题的站点置顶状态决定。
enum TopicItemStyle { standard, compact }

/// 话题在分组（如置顶分组）中的位置：[index] 从 0 起，[count] 含分组标题行。
typedef TopicGroupSlot = ({int index, int count});

/// 普通/私信话题卡的排版取用单一入口:[buildTopicItem] 挂载路径与
/// [TopicCardPrewarmer] 空闲预热路径共用,保证 identity/宽度/theme/
/// category/statsAvailableWidth 全部同源 —— 预热建的缓存挂载帧必命中
/// (任一参数口径不一致,stamp 对不上就是白热)。
TopicCardLayout obtainTopicItemLayout({
  required BuildContext context,
  required Topic topic,
  Map<int, Category>? categoryMap,
  double? availableWidth,
  double? statsAvailableWidth,
  bool messageStyle = false,
  bool continuous = true,
}) {
  final cardWidth = availableWidth ?? topicCardWidthFor(context);
  final categoryId = int.tryParse(topic.categoryId);
  return TopicCardLayout.obtain(
    identity: 'feed:${topic.id}',
    topic: topic,
    width: cardWidth,
    theme: FluxTheme.of(context),
    category: categoryMap?[categoryId],
    emojiUrlOf: topicCardEmojiUrlResolver,
    statsAvailableWidth:
        statsAvailableWidth ??
        TopicCardAppearance.metadataWidth(
          cardWidth,
          continuous: continuous,
          avatarLayout: messageStyle ? TopicCardAvatarLayout.column : null,
        ),
    messageStyle: messageStyle,
    continuous: continuous,
  );
}

/// 话题卡片渲染公共函数
///
/// 处理列表指定的卡片样式、自绘/widget 路由、长按预览、响应式
/// 宽度包装。普通/私信话题卡默认走自绘(单渲染对象,挂载帧纯绘制,
/// 见 [TopicCardLayout]);带自定义 topWidget/middleWidget 的调用方
/// (书签有专用自绘接线)与显式指定的紧凑卡走 widget 版。
/// 已统一页面宽度的调用方通过 LayoutBuilder 传入 [availableWidth]，
/// 排版使用该实际宽度，并跳过默认的桌面居中限宽。
Widget buildTopicItem({
  required BuildContext context,
  required Topic topic,
  required bool isSelected,
  required VoidCallback onTap,
  VoidCallback? onMiddleClick,
  required bool enableLongPress,
  TopicItemStyle style = TopicItemStyle.standard,
  TopicGroupSlot? group,
  Color? highlightColor,
  Widget? topWidget,
  Widget? middleWidget,
  bool messageStyle = false,
  bool continuous = true,
  bool firstInList = false,
  bool allowExcerptFetch = true,
  Map<int, Category>? categoryMap,
  double? availableWidth,
  double? statsAvailableWidth,
  List<PreviewAction>? previewActions,
  WidgetBuilder? previewCustomActionPanelBuilder,
}) {
  final isMobile = Responsive.isMobile(context);
  final grouped = group != null;
  final compact = style != TopicItemStyle.standard || grouped;
  final lastInGroup = grouped && group.index == group.count - 1;

  // 长按意图预加载(正文):移动端按住不动 250ms / 桌面右键按下即触发,
  // 弹窗打开时正文多已在路上。chat 类场景没有话题 id 的不适用(调用
  // 方会自带 firstPostLoader,不受预加载影响)
  final previewIntent = enableLongPress
      ? () => TopicPreviewPreloader.preload(
          ProviderScope.containerOf(
            context,
            listen: false,
          ).read(discourseServiceProvider),
          topic.id,
        )
      : null;

  // 检查是否启用了正文摘要展示（类 X/推特信息流风格）
  final currentStyle = messageStyle
      ? TopicCardStyle.defaults
      : TopicCardStyleScope.current;
  final isFullyRead =
      !topic.unseen && topic.unread == 0 && topic.lastReadPostNumber != null;
  final effectiveMiddleWidget =
      middleWidget ??
      (!messageStyle && (currentStyle.showExcerpt || currentStyle.showImages)
          ? TopicExpandableExcerpt(
              topic: topic,
              showText: currentStyle.showExcerpt,
              showImages: currentStyle.showImages,
              maxCollapsedLines: currentStyle.maxCollapsedLines,
              isFullyRead: isFullyRead,
              allowFetch: allowExcerptFetch && currentStyle.allowExcerptFetch,
            )
          : null);

  // 自绘路径的排版在 Builder 外先取好:入参(context/theme/宽度)与
  // Builder 内一致,避免逐分支重复。
  final usePainted =
      kUsePaintedTopicCard &&
      topWidget == null &&
      effectiveMiddleWidget == null;
  final paintedLayout = usePainted && !compact
      ? obtainTopicItemLayout(
          context: context,
          topic: topic,
          categoryMap: categoryMap,
          availableWidth: availableWidth,
          statsAvailableWidth: statsAvailableWidth,
          messageStyle: messageStyle,
          continuous: continuous,
        )
      : null;

  // 一镜到底锚点底色与卡片外壳一致，包含页面背景与落地高亮状态。
  final theme = FluxTheme.of(context);
  final appearance =
      paintedLayout?.appearance ??
      TopicCardAppearance.of(
        theme,
        messageStyle: messageStyle,
        leadingWidth: TopicCardAppearance.avatarIndent(
          currentStyle.avatarLayout,
        ),
        continuous: !compact && continuous,
      );
  final anchorColor = highlightColor ?? appearance.background(context);

  // 从实际卡身接管画面；桌面的居中约束留在来源外层。
  VoidCallback? longPressFor(BuildContext cardContext) => enableLongPress
      ? () => TopicPreviewDialog.show(
          context,
          topic: topic,
          onOpen: onTap,
          actions: previewActions,
          customActionPanelBuilder: previewCustomActionPanelBuilder,
          sourceContext: cardContext,
          anchorColor: anchorColor,
          anchorRadius: grouped ? 10 : appearance.radius,
        )
      : null;

  // 自绘路径:排版全局缓存 + 单渲染对象。宽度口径见
  // [topicCardWidthFor];分类表由调用方传入(未传时不查,分类行缺分
  // 类名 —— 各列表页均已传)
  Widget child = MorphingDialogAnchor(
    enabled: enableLongPress,
    bottomGap: grouped
        ? (lastInGroup ? PinnedTopicsGroup.trailingGap : 0)
        : appearance.gap,
    builder: (cardContext) {
      if (compact) {
        return CompactTopicCard(
          topic: topic,
          onTap: onTap,
          onMiddleClick: onMiddleClick,
          onLongPress: longPressFor(cardContext),
          onPreviewIntent: previewIntent,
          isSelected: isSelected,
          highlightColor: highlightColor,
          categoryMap: categoryMap,
          group: group,
        );
      }
      if (paintedLayout != null) {
        return PaintedTopicCard(
          layout: paintedLayout,
          onTap: onTap,
          onMiddleClick: onMiddleClick,
          onLongPress: longPressFor(cardContext),
          onPreviewIntent: previewIntent,
          isSelected: isSelected,
          highlightColor: highlightColor,
        );
      }
      return TopicCard(
        topic: topic,
        onTap: onTap,
        onMiddleClick: onMiddleClick,
        onLongPress: longPressFor(cardContext),
        onPreviewIntent: previewIntent,
        isSelected: isSelected,
        highlightColor: highlightColor,
        topWidget: topWidget,
        middleWidget: effectiveMiddleWidget,
        messageStyle: messageStyle,
        continuous: continuous,
        bookmarkCaption: topWidget != null,
        categoryMap: categoryMap,
        statsAvailableWidth: statsAvailableWidth,
      );
    },
  );

  if (!compact && continuous) {
    child = appearance.withDivider(context, child, first: firstInList);
  }
  if (!isMobile && availableWidth == null) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(
          maxWidth: Breakpoints.maxContentWidth,
        ),
        child: child,
      ),
    );
  }
  return child;
}
