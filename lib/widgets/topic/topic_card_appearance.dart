import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../models/topic_card_style.dart';
import '../../theme/style_decorations.dart';
import '../../theme/theme_style.dart';

/// 普通卡与自绘卡共用标题字形、行高和留白，字号始终沿用用户设置。
TextStyle topicHeadline(
  FluxThemeData theme, {
  required bool editorial,
  required bool read,
  required double fontSize,
  required Color color,
}) {
  final base = editorial
      ? theme.textTheme.titleMedium
      : theme.textTheme.bodyMedium;
  return (base ?? const TextStyle()).copyWith(
    fontSize: fontSize,
    fontWeight: read
        ? FontWeight.w500
        : editorial
        ? FontWeight.w700
        : FontWeight.w600,
    height: editorial ? 1.4 : 1.3,
    color: color,
  );
}

double topicVerticalPadding(bool editorial, {bool standalone = true}) =>
    editorial ? 15 : (standalone ? 11 : 10);

/// 深色主题的文字强调色提亮后，已有未读数字的行只突出徽章。
Color topicTimeColor(
  FluxThemeData theme,
  Color metaColor, {
  required bool isUnread,
  required bool hasUnreadBadge,
}) {
  if (!isUnread) return metaColor;
  final link = theme.colors.link;
  if (hasUnreadBadge &&
      theme.brightness == Brightness.dark &&
      link != theme.colorScheme.primary) {
    return metaColor;
  }
  return link;
}

/// 信息流、预排版、骨架和长按预览共用行尺寸。圆角在绘制时按主题换算。
/// 设计依据: docs/component-guidelines.md §列表与分段
@immutable
class TopicCardAppearance {
  const TopicCardAppearance._({
    required this.continuous,
    required this.leadingWidth,
    required this.radius,
    required this.gap,
    required this.verticalPadding,
    required this.color,
  });

  factory TopicCardAppearance.of(
    FluxThemeData theme, {
    bool messageStyle = false,
    bool continuous = false,
    double leadingWidth = 0,
  }) {
    final style = theme.extension<ThemeStyle>() ?? ThemeStyle.material;
    final leading = messageStyle ? columnWidth : leadingWidth;
    if (continuous) {
      return TopicCardAppearance._(
        continuous: true,
        leadingWidth: leading,
        // 静止时透出页面，圆角只用于按压、高亮与长按预览。
        radius: 10,
        gap: 0,
        verticalPadding: messageStyle
            ? 10
            : style.detail == DetailStyle.editorial
            ? 15
            : 12,
        color: FluxSwatches.transparent,
      );
    }
    final standalone = !messageStyle && style.surfaces != SurfaceStyle.flat;
    final base = theme.cardTheme.color ?? theme.colorScheme.surface;
    // 纹理和节日插画会让页面层透明。混色取实底，壁纸透出由 background 处理。
    final soften =
        !messageStyle &&
        style.surfaces == SurfaceStyle.filled &&
        theme.brightness == Brightness.dark;
    return TopicCardAppearance._(
      continuous: false,
      leadingWidth: leading,
      radius: standalone ? cardRadius : 10,
      gap: standalone ? cardGap : 8,
      verticalPadding: topicVerticalPadding(
        !messageStyle && style.detail == DetailStyle.editorial,
        standalone: standalone,
      ),
      color: soften ? Color.lerp(theme.colors.surface, base, .82)! : base,
    );
  }

  /// 列表外侧的 12dp 也供置顶分组与更新提示使用。
  static const double listInset = 12;
  static const double cardRadius = 16;
  static const double cardGap = 6;
  // 卡片左右各多 8dp 内边距，相同设备宽度下仍保留点赞和回复。
  static double likesMinWidth({required bool continuous}) =>
      continuous ? 300 : 300 - 2 * (_cardInset - rowInset);
  static const double rowInset = 16 - listInset;
  static const double _cardInset = 12;

  /// 私信与头像独占一列的话题共用这段宽度。行内署名不影响标题起点。
  static const columnAvatarSize = 40.0;
  static const columnGap = 10.0;
  static const columnWidth = columnAvatarSize + columnGap;
  static double avatarIndent(TopicCardAvatarLayout layout) =>
      layout == TopicCardAvatarLayout.column ? columnWidth : 0;

  /// 书签信息与标题共用左边缘，间距与摘要一致。
  static const double bookmarkCaptionGap = 4;
  static const double reminderSpacing = 6;

  /// 提醒优先排版，至少给左侧的书签标记和省略号留一个位置。
  static double bookmarkReminderMaxWidth(double width) =>
      (width - 28).clamp(0.0, double.infinity);

  /// 卡身宽度已扣除列表外距。头像与文字间的间距也要计入统计栏预算。
  static double metadataWidth(
    double cardWidth, {
    required bool continuous,
    TopicCardAvatarLayout? avatarLayout,
  }) {
    final inset = continuous ? rowInset : _cardInset;
    final layout = avatarLayout ?? TopicCardStyleScope.current.avatarLayout;
    final avatar = layout == TopicCardAvatarLayout.column
        ? columnWidth
        : 32 + 8;
    return cardWidth - 2 * inset - avatar;
  }

  final bool continuous;
  final double leadingWidth;
  double get horizontalPadding => continuous ? rowInset : _cardInset;
  final double radius;
  final double gap;
  final double verticalPadding;
  final Color color;

  Color background(BuildContext context) =>
      PageBackgroundScope.contentColor(context, color);

  EdgeInsets get padding => EdgeInsets.symmetric(
    horizontal: horizontalPadding,
    vertical: verticalPadding,
  );

  /// 连续行在下条上沿画线，平铺卡片沿用底部间距，不占用额外行高。
  Widget withDivider(BuildContext context, Widget child, {bool? first}) {
    final atTop = first != null;
    final insets = EdgeInsetsDirectional.only(
      start: horizontalPadding + leadingWidth,
      end: horizontalPadding,
    ).resolve(Directionality.of(context));
    return CustomPaint(
      foregroundPainter: first == true
          ? null
          : TopicDividerPainter(
              FluxDivider.listSideOf(context),
              atTop: atTop,
              insets: insets,
            ),
      child: child,
    );
  }

  /// 交互层由各内容组件管理。选中、定位高亮和主题描边共用这一层表面。
  Widget frame(
    BuildContext context, {
    required Widget child,
    bool selected = false,
    Color? highlightColor,
    bool clipBand = false,
    bool? first,
    Widget Function(Widget face)? interactive,
  }) {
    final theme = FluxTheme.of(context);
    final corners = theme.shapes.borderRadius(radius);
    Widget card = DecoratedBox(
      decoration: ShapeDecoration(
        color: selected
            ? theme.colorScheme.primaryContainer.withValues(alpha: .4)
            : highlightColor ?? background(context),
        shape: continuous
            ? RoundedSuperellipseBorder(borderRadius: corners)
            : topicCardBorder(
                theme,
                corners,
                selected: selected,
                outlined: context.themeStyle.surfaces.hasOutline,
              ),
      ),
      child: child,
    );
    if (clipBand) card = ClipRSuperellipse(borderRadius: corners, child: card);
    // 卡底、描边和内容一起回应，分隔线和外边距留在原位。
    if (interactive != null) card = interactive(card);
    if (continuous) return card;
    card = Padding(
      padding: EdgeInsets.only(bottom: gap),
      child: card,
    );
    if (context.themeStyle.surfaces != SurfaceStyle.flat) return card;
    return withDivider(context, card, first: first);
  }
}

/// 普通和自绘卡片共用选中描边。釉面和套印沿用主题边缘，圆角由列表决定。
RoundedSuperellipseBorder topicCardBorder(
  FluxThemeData theme,
  BorderRadius radius, {
  required bool selected,
  bool outlined = false,
}) {
  final shape = theme.cardTheme.shape;
  final style = theme.extension<ThemeStyle>() ?? ThemeStyle.material;
  final overprint =
      style.detail == DetailStyle.overprint && style.surfaces.hasOutline;
  final border =
      shape is RoundedSuperellipseBorder && (shape is GlazedBorder || overprint)
      ? shape
      : const RoundedSuperellipseBorder();
  final side = selected
      ? BorderSide(color: theme.colorScheme.primary.withValues(alpha: .5))
      : outlined
      ? BorderSide(color: theme.colorScheme.outlineVariant)
      : border.side;
  return border.copyWith(borderRadius: radius, side: side);
}

/// 通知、资料动态和摘要复用话题卡外形。列表已有外距或整卡交互时只包一次。
class FeedCardFrame extends StatelessWidget {
  const FeedCardFrame({
    super.key,
    required this.child,
    this.first = false,
    this.leadingWidth = 0,
    this.inset = true,
    this.padded = true,
    this.selected = false,
    this.interactive,
  });

  final Widget child;
  final bool first;
  final double leadingWidth;
  final bool inset;
  final bool padded;
  final bool selected;
  final Widget Function(Widget face)? interactive;

  /// 外距交给列表时，卡片使用 inset: false，底部让出导航栏和安全区。
  static EdgeInsets listPadding(BuildContext context, double topInset) =>
      EdgeInsets.fromLTRB(
        TopicCardAppearance.listInset,
        12 + topInset,
        TopicCardAppearance.listInset,
        12 + MediaQuery.paddingOf(context).bottom,
      );

  @override
  Widget build(BuildContext context) {
    final appearance = TopicCardAppearance.of(
      FluxTheme.of(context),
      leadingWidth: leadingWidth,
    );
    final card = appearance.frame(
      context,
      selected: selected,
      first: first,
      interactive: interactive,
      child: padded
          ? Padding(padding: appearance.padding, child: child)
          : child,
    );
    return inset
        ? Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: TopicCardAppearance.listInset,
            ),
            child: card,
          )
        : card;
  }
}

/// 书签提醒过期时仍以错误色提示，优先于主题装饰。
(Color, Color) bookmarkBandColors(
  FluxThemeData theme, {
  required bool expired,
  bool continuous = false,
}) {
  final scheme = theme.colorScheme;
  if (continuous) {
    return (
      FluxSwatches.transparent,
      expired ? scheme.error : scheme.onSurfaceVariant,
    );
  }
  if (expired) {
    return (scheme.errorContainer.withValues(alpha: .5), scheme.error);
  }
  if (theme.extension<ThemeStyle>()?.detail == DetailStyle.overprint) {
    return (scheme.onSurface, scheme.surface);
  }
  return (
    scheme.secondaryContainer.withValues(alpha: .6),
    scheme.onSecondaryContainer,
  );
}

/// 平铺卡片使用原有 8dp 间距的中线，连续行沿顶部绘制。
class TopicDividerPainter extends CustomPainter {
  const TopicDividerPainter(
    this.side, {
    this.atTop = false,
    this.insets = const EdgeInsets.symmetric(
      horizontal: TopicCardAppearance._cardInset,
    ),
  });

  final EdgeInsets insets;
  final BorderSide side;
  final bool atTop;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= insets.horizontal) return;
    final y = atTop ? side.width / 2 : size.height - 4;
    final paint = Paint()
      ..color = side.color
      ..isAntiAlias = false
      ..strokeWidth = side.width;
    canvas.drawLine(
      Offset(insets.left, y),
      Offset(size.width - insets.right, y),
      paint,
    );
  }

  @override
  bool shouldRepaint(TopicDividerPainter oldDelegate) =>
      oldDelegate.side != side ||
      oldDelegate.atTop != atTop ||
      oldDelegate.insets != insets;
}
