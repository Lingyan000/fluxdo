import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';

import '../../models/badge.dart';
import '../../utils/font_awesome_helper.dart';
import '../../../../../l10n/s.dart';

class BadgeUIUtils {
  // 徽章列表与加载占位共用内容边界，各页面的顶部和底部按所在区域留白。
  static const profileListPadding = EdgeInsets.symmetric(
    horizontal: FluxSpacing.medium,
    vertical: 20,
  );
  static const myBadgesPadding = EdgeInsets.fromLTRB(
    FluxSpacing.medium,
    10,
    FluxSpacing.medium,
    32,
  );

  static bool _isDark(BuildContext context) {
    return FluxTheme.of(context).brightness == Brightness.dark;
  }

  // ---------------------------------------------------------------------------
  // Colors - Refined for "Premium" feel
  // ---------------------------------------------------------------------------

  static Color getBadgeColor(BuildContext context, BadgeType type) {
    final isDark = _isDark(context);
    switch (type) {
      case BadgeType.gold:
        return isDark
            ? const Color(0xFFFFD700) // Gold (Bright)
            : const Color(0xFFF59E0B); // Amber 600
      case BadgeType.silver:
        return isDark
            ? const Color(0xFFE0E0E0) // Grey 300
            : const Color(0xFF78909C); // Blue Grey 400
      case BadgeType.bronze:
        return isDark
            ? const Color(0xFFFFAB91) // Deep Orange 200
            : const Color(0xFFA1887F); // Brown 300
    }
  }

  static Color getSectionColor(BuildContext context, BadgeType type) {
    return getBadgeColor(context, type);
  }

  // ---------------------------------------------------------------------------
  // Gradients - Softer, diagonal, luxurious
  // ---------------------------------------------------------------------------

  static LinearGradient getBadgeGradient(
    BuildContext context,
    BadgeType type, {
    Color? background,
  }) {
    final baseColor = getBadgeColor(context, type);
    final isDark = _isDark(context);

    // ShapeDecoration 的底色和渐变互斥，卡片预先合成底色，个人页保留透明度。
    Color stop(double alpha) {
      final color = baseColor.withValues(alpha: alpha);
      return background == null ? color : Color.alphaBlend(color, background);
    }

    return LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [
        stop(isDark ? 0.25 : 0.15),
        stop(isDark ? 0.10 : 0.05),
        stop(isDark ? 0.02 : 0.01),
      ],
      stops: const [0.0, 0.6, 1.0],
    );
  }

  static LinearGradient getHeaderGradient(
    BuildContext context,
    BadgeType type,
  ) {
    final baseColor = getBadgeColor(context, type);
    final isDark = _isDark(context);

    return LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [
        baseColor.withValues(alpha: isDark ? 0.3 : 0.2),
        baseColor.withValues(alpha: isDark ? 0.05 : 0.02),
      ],
    );
  }

  // ---------------------------------------------------------------------------
  // Card Decoration - Unified "Soft UI" Style
  // ---------------------------------------------------------------------------

  static ShapeDecoration getCardDecoration(
    BuildContext context,
    BadgeType type,
  ) {
    final theme = FluxTheme.of(context);
    final isDark = _isDark(context);
    final borderColor = getBadgeColor(context, type);

    return ShapeDecoration(
      gradient: getBadgeGradient(context, type, background: theme.cardTheme.color ?? theme.colorScheme.surfaceContainerLow),
      shadows: [
        BoxShadow(
          color: borderColor.withValues(alpha: isDark ? 0.1 : 0.08),
          blurRadius: 16,
          offset: const Offset(0, 8), // Soft spread shadow
          spreadRadius: -4,
        ),
      ],
      shape: RoundedSuperellipseBorder(
        borderRadius: context.shapes.borderRadius(20),
        side: BorderSide(
          color: borderColor.withValues(alpha: isDark ? 0.3 : 0.2),
          width: 1.5,
        ),
      ),
    );
  }

  // ---------------------------------------------------------------------------
  // Icons & Text
  // ---------------------------------------------------------------------------

  /// 优先展示站点指定的字形，未指定或无法识别时使用应用的奖章。
  static Widget buildBadgeIcon(
    String? name, {
    required double size,
    required Color color,
  }) {
    final icon = FontAwesomeHelper.getIcon(name);
    return icon == null
        ? AppIcon(AppIcons.medal, size: size, color: color)
        : FaIcon(icon, size: size, color: color);
  }

  static String getBadgeTypeName(BadgeType type) {
    switch (type) {
      case BadgeType.gold:
        return S.current.badge_goldBadge;
      case BadgeType.silver:
        return S.current.badge_silverBadge;
      case BadgeType.bronze:
        return S.current.badge_bronzeBadge;
    }
  }
}
