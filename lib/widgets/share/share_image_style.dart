import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';

enum ShareImageLayout {
  mountain,
  ticket,
  orbit,
  notebook,
  chat,
  film,
  terminal,
  journal,
  timeline,
  card;

  String label(AppLocalizations l10n) => switch (this) {
    mountain => l10n.share_layoutMountain,
    ticket => l10n.share_layoutTicket,
    orbit => l10n.share_layoutOrbit,
    notebook => l10n.share_layoutNotebook,
    chat => l10n.share_layoutChat,
    film => l10n.share_layoutFilm,
    terminal => l10n.share_layoutTerminal,
    card => l10n.share_layoutCard,
    timeline => l10n.share_layoutTimeline,
    journal => l10n.share_layoutJournal,
  };
}

/// 预设的分享图片主题
enum ShareImageTheme {
  /// 经典米黄色（浅色）
  classic(bgColor: Color(0xFFF9F1E4), cardColor: FluxSwatches.white, isDark: false),

  /// 纯白色（浅色）
  light(
    bgColor: Color(0xFFFFFFFF),
    cardColor: Color(0xFFF5F5F5),
    isDark: false,
  ),

  /// 深灰色（深色）
  dark(bgColor: Color(0xFF1E1E1E), cardColor: Color(0xFF2D2D2D), isDark: true),

  /// 纯黑色（深色）
  black(bgColor: Color(0xFF000000), cardColor: Color(0xFF1A1A1A), isDark: true),

  /// 蓝色调（浅色）
  blue(bgColor: Color(0xFFE8F4FC), cardColor: FluxSwatches.white, isDark: false),

  /// 绿色调（浅色）
  green(bgColor: Color(0xFFE8F5E9), cardColor: FluxSwatches.white, isDark: false);

  const ShareImageTheme({
    required this.bgColor,
    required this.cardColor,
    required this.isDark,
  });

  String get name => switch (this) {
    classic => S.current.share_themeClassic,
    light => S.current.share_themeWhite,
    dark => S.current.share_themeDark,
    black => S.current.share_themeBlack,
    blue => S.current.share_themeBlue,
    green => S.current.share_themeGreen,
  };

  final Color bgColor;
  final Color cardColor;
  final bool isDark;

  /// 根据索引获取主题
  static ShareImageTheme fromIndex(int index) {
    if (index >= 0 && index < values.length) {
      return values[index];
    }
    return classic;
  }
}

/// 海报和样式缩略图共用同一组纸色、墨色、装饰色。原色跟随版式，其余沿用用户配色。
class SharePosterColors {
  SharePosterColors(this.layout, this.palette);

  final ShareImageLayout layout;
  final ShareImageTheme palette;
  bool get original => palette == ShareImageTheme.classic;

  late final Color paper = original
      ? switch (layout) {
          ShareImageLayout.mountain => const Color(0xfff8f4e9),
          ShareImageLayout.orbit => const Color(0xff16162f),
          ShareImageLayout.ticket => const Color(0xfffff6de),
          ShareImageLayout.notebook => const Color(0xfffffcf0),
          ShareImageLayout.chat => const Color(0xfff0edfc),
          ShareImageLayout.film => const Color(0xff20201f),
          ShareImageLayout.terminal => const Color(0xff101c23),
          ShareImageLayout.journal => const Color(0xfff5f1e5),
          ShareImageLayout.timeline => const Color(0xffeff5f7),
          ShareImageLayout.card => palette.bgColor,
        }
      : palette.bgColor;

  late final bool dark =
      AdaptiveSurfaceColors.brightnessOf(paper) == Brightness.dark;

  late final Color accent = switch (layout) {
    ShareImageLayout.mountain =>
      dark ? const Color(0xff9cdbc9) : const Color(0xff205b53),
    ShareImageLayout.orbit =>
      dark ? const Color(0xffc7baff) : const Color(0xff5843a2),
    ShareImageLayout.ticket =>
      dark ? const Color(0xffff997e) : const Color(0xffb43221),
    ShareImageLayout.notebook =>
      dark ? const Color(0xffacd1ff) : const Color(0xff225b93),
    ShareImageLayout.chat =>
      dark ? const Color(0xffc8b9ff) : const Color(0xff6553ad),
    ShareImageLayout.film =>
      dark ? const Color(0xffffc057) : const Color(0xff915012),
    ShareImageLayout.terminal =>
      dark ? const Color(0xff74eaba) : const Color(0xff09614d),
    ShareImageLayout.journal =>
      dark ? const Color(0xfff2a08d) : const Color(0xff932d20),
    ShareImageLayout.timeline =>
      dark ? const Color(0xff81d6e7) : const Color(0xff12617a),
    ShareImageLayout.card =>
      dark ? const Color(0xfff4c78d) : const Color(0xff835937),
  };

  late final Color ink = Color.lerp(
    dark ? FluxSwatches.white : const Color(0xff151515),
    accent,
    .16,
  )!;
  late final Color muted = mix(paper, ink, .70);
  late final Color hairline = mix(paper, ink, .21);
  late final Color panel = original
      ? (dark ? mix(paper, accent, .11) : mix(paper, FluxSwatches.white, .85))
      : palette.cardColor;

  Color mix(Color a, Color b, double amount) => Color.lerp(a, b, amount)!;
}
