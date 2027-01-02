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

/// 信息流、预排版、骨架和长按预览共用行尺寸。圆角在绘制时按主题换算。
/// 设计依据: docs/component-guidelines.md §列表与分段
@immutable
class TopicCardAppearance {
  const TopicCardAppearance._({
    required this.continuous,
    required this.radius,
    required this.gap,
    required this.verticalPadding,
    required this.color,
  });

  factory TopicCardAppearance.of(
    FluxThemeData theme, {
    bool messageStyle = false,
    bool continuous = false,
  }) {
    final style = theme.extension<ThemeStyle>() ?? ThemeStyle.material;
    if (continuous) {
      return TopicCardAppearance._(
        continuous: true,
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
    // 深色填充卡稍微靠近页面底色，描边、浮起和通铺背景沿用各自的材质。
    final soften =
        !messageStyle &&
        style.surfaces == SurfaceStyle.filled &&
        theme.brightness == Brightness.dark;
    return TopicCardAppearance._(
      continuous: false,
      radius: standalone ? cardRadius : 10,
      gap: standalone ? cardGap : 8,
      verticalPadding: topicVerticalPadding(
        !messageStyle && style.detail == DetailStyle.editorial,
        standalone: standalone,
      ),
      color: soften ? Color.lerp(theme.colors.page, base, .82)! : base,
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
    final avatar = layout == TopicCardAvatarLayout.column ? 40 + 10 : 32 + 8;
    return cardWidth - 2 * inset - avatar;
  }

  final bool continuous;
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
    if (first != null && context.themeStyle.surfaces == SurfaceStyle.flat) {
      return first
          ? card
          : CustomPaint(
              foregroundPainter: TopicDividerPainter(
                FluxDivider.listSideOf(context),
                atTop: true,
                inset: horizontalPadding,
              ),
              child: card,
            );
    }
    return withTopicDivider(context, card);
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
    this.inset = true,
    this.padded = true,
    this.selected = false,
    this.interactive,
  });

  final Widget child;
  final bool first;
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
    final appearance = TopicCardAppearance.of(FluxTheme.of(context));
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

/// 实卡和骨架沿用同一条平铺分隔线，画在原有底部留白中，不增加行高。
Widget withTopicDivider(BuildContext context, Widget card) {
  if (context.themeStyle.surfaces != SurfaceStyle.flat) return card;
  return CustomPaint(
    foregroundPainter: TopicDividerPainter(FluxDivider.listSideOf(context)),
    child: card,
  );
}

/// 连续列表把线画在下一条的上沿，位于长按预览锚点之外，不增加行高。
Widget withTopicRowDivider(
  BuildContext context,
  Widget child, {
  required bool first,
}) => CustomPaint(
  foregroundPainter: first
      ? null
      : TopicDividerPainter(FluxDivider.listSideOf(context), atTop: true),
  child: child,
);

/// 主题平铺使用原有 8dp 间距的中线，连续行则从内容左侧起笔。
class TopicDividerPainter extends CustomPainter {
  const TopicDividerPainter(this.side, {this.atTop = false, this.inset});

  final double? inset;

  final BorderSide side;
  final bool atTop;

  @override
  void paint(Canvas canvas, Size size) {
    final inset =
        this.inset ??
        (atTop ? TopicCardAppearance.rowInset : TopicCardAppearance._cardInset);
    if (size.width <= 2 * inset) return;
    final y = atTop ? side.width / 2 : size.height - 4;
    final paint = Paint()
      ..color = side.color
      ..isAntiAlias = false
      ..strokeWidth = side.width;
    canvas.drawLine(Offset(inset, y), Offset(size.width - inset, y), paint);
  }

  @override
  bool shouldRepaint(TopicDividerPainter oldDelegate) =>
      oldDelegate.side != side ||
      oldDelegate.atTop != atTop ||
      oldDelegate.inset != inset;
}
