import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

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
    editorial ? 15 : (standalone ? 12 : 10);

/// 普通卡、预排版、骨架和长按预览共用同一份卡身尺寸。圆角在绘制时按主题换算。
@immutable
class TopicCardAppearance {
  const TopicCardAppearance._({
    required this.radius,
    required this.gap,
    required this.verticalPadding,
    required this.color,
  });

  factory TopicCardAppearance.of(
    FluxThemeData theme, {
    bool messageStyle = false,
  }) {
    final style = theme.extension<ThemeStyle>() ?? ThemeStyle.material;
    final standalone = !messageStyle && style.surfaces != SurfaceStyle.flat;
    final base = theme.cardTheme.color ?? theme.colorScheme.surface;
    // 深色填充卡稍微靠近页面底色，描边、浮起和通铺背景沿用各自的材质。
    final soften =
        !messageStyle &&
        style.surfaces == SurfaceStyle.filled &&
        theme.brightness == Brightness.dark;
    return TopicCardAppearance._(
      radius: standalone ? 18 : 10,
      gap: standalone ? 6 : 8,
      verticalPadding: topicVerticalPadding(
        !messageStyle && style.detail == DetailStyle.editorial,
        standalone: standalone,
      ),
      color: soften ? Color.lerp(theme.colors.page, base, .82)! : base,
    );
  }

  final double radius;
  final double gap;
  final double verticalPadding;
  final Color color;

  Color background(BuildContext context) =>
      PageBackgroundScope.contentColor(context, color);
}

/// 书签提醒过期时仍以错误色提示，优先于主题装饰。
(Color, Color) bookmarkBandColors(
  FluxThemeData theme, {
  required bool expired,
}) {
  final scheme = theme.colorScheme;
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

/// 平铺列表的分隔线位于卡片下方 8px 间距正中，左右与标题对齐。
class TopicDividerPainter extends CustomPainter {
  const TopicDividerPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.width <= 24) return;
    final y = size.height - 4;
    final paint = Paint()
      ..color = color
      ..strokeWidth = .6;
    canvas.drawLine(Offset(12, y), Offset(size.width - 12, y), paint);
  }

  @override
  bool shouldRepaint(TopicDividerPainter oldDelegate) =>
      oldDelegate.color != color;
}
