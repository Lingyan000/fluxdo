import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import '../../services/discourse_cache_manager.dart';
import '../../services/emoji_handler.dart';
import '../../utils/font_awesome_helper.dart';
import '../../utils/url_helper.dart';
import '../../theme/app_colors.dart';
import 'static_svg_image.dart';

/// Flair 徽章组件
/// 用于在头像右下角显示用户的群组/身份标识
class FlairBadge extends StatelessWidget {
  final String? flairUrl;
  final String? flairName;
  final String? flairBgColor;
  final String? flairColor;
  final double size;

  const FlairBadge({
    super.key,
    this.flairUrl,
    this.flairName,
    this.flairBgColor,
    this.flairColor,
    this.size = 24,
  });

  /// 检查是否有有效的 flair 数据
  bool get hasFlair => flairUrl != null && flairUrl!.isNotEmpty;

  /// 检查是否是图片 URL
  bool get _isImageUrl {
    if (flairUrl == null) return false;
    // 完整 URL、相对路径、emoji 名称都是图片
    return flairUrl!.startsWith('http://') ||
           flairUrl!.startsWith('https://') ||
           flairUrl!.startsWith('/') ||
           (flairUrl!.startsWith(':') && flairUrl!.endsWith(':'));
  }

  /// 检查是否是 SVG 图片
  bool get _isSvg {
    if (flairUrl == null) return false;
    final url = flairUrl!.toLowerCase();
    return url.endsWith('.svg') || url.contains('.svg?');
  }

  /// 获取 FA 图标名称（不是 URL 的就是图标名称）
  String? get _faIconName {
    if (flairUrl == null || _isImageUrl) return null;
    return flairUrl;
  }

  /// 解析颜色字符串（支持 hex 格式）
  Color? _parseColor(String? colorStr) {
    if (colorStr == null || colorStr.isEmpty) return null;

    // 移除可能的 # 前缀
    String hex = colorStr.replaceFirst('#', '');

    // 补全 alpha 通道
    if (hex.length == 6) {
      hex = 'FF$hex';
    } else if (hex.length == 3) {
      hex = 'FF${hex[0]}${hex[0]}${hex[1]}${hex[1]}${hex[2]}${hex[2]}';
    }

    try {
      return Color(int.parse(hex, radix: 16));
    } catch (e) {
      return null;
    }
  }

  /// 获取完整的 flair URL
  String _getFullFlairUrl() {
    if (flairUrl == null || flairUrl!.isEmpty) return '';

    // 检查是否是 emoji 名称（如 :heart:）
    if (flairUrl!.startsWith(':') && flairUrl!.endsWith(':')) {
      final emojiName = flairUrl!.substring(1, flairUrl!.length - 1);
      return EmojiHandler().getEmojiUrl(emojiName);
    }

    return UrlHelper.resolveUrlWithCdn(flairUrl!);
  }

  @override
  Widget build(BuildContext context) {
    if (!hasFlair) return const SizedBox.shrink();

    final bgColor = _parseColor(flairBgColor);
    final fgColor = _parseColor(flairColor);
    final hasBgColor = bgColor != null;

    // 如果是图标名称（不是 URL）
    final iconName = _faIconName;
    if (iconName != null) {
      final iconData = FontAwesomeHelper.getIcon(iconName);

      // 如果没有匹配到图标，不显示
      if (iconData == null) return const SizedBox.shrink();

      // 有背景时图标缩小一点，留出内边距
      final iconSize = hasBgColor ? size * 0.6 : size * 0.8;
      // 图标颜色：优先使用 flairColor，否则有背景用白色，无背景用主题色
      final iconColor = fgColor ?? (hasBgColor ? FluxSwatches.white : FluxTheme.of(context).colorScheme.onSurface);

      return FluxTooltip(
        message: flairName ?? '',
        child: Container(
          width: size,
          height: size,
          decoration: hasBgColor
              ? BoxDecoration(
                  color: bgColor,
                  shape: BoxShape.circle,
                )
              : null,
          child: Center(
            child: FaIcon(
              iconData,
              size: iconSize,
              color: iconColor,
            ),
          ),
        ),
      );
    }

    // 有背景时图片缩小一点，留出内边距
    final imageSize = hasBgColor ? size * 0.7 : size;
    final fullUrl = _getFullFlairUrl();

    final bucket = _isSvg
        ? BlobImageCache.avatarBucket
        : BlobImageCache.contentBucket;
    Widget fallback() {
      if (_isSvg) {
        return AppIcon(
          AppIcons.imageBroken,
          size: imageSize * 0.8,
          color: FluxTheme.of(context).colorScheme.outline,
        );
      }
      return Text(
        (flairName ?? '').isNotEmpty ? flairName![0].toUpperCase() : '?',
        style: TextStyle(
          fontSize: size * 0.6,
          fontWeight: FontWeight.w600,
          color: context.appColors.grey,
        ),
      );
    }

    return FluxTooltip(
      message: flairName ?? '',
      child: Container(
        width: size,
        height: size,
        decoration: hasBgColor
            ? BoxDecoration(
                color: bgColor,
                shape: BoxShape.circle,
              )
            : null,
        child: Center(
          child: StaticSvgImage.network(
            url: fullUrl,
            bucket: bucket,
            size: imageSize,
            fit: BoxFit.contain,
            provider: () => discourseImageProvider(fullUrl, bucket: bucket),
            fallback: () => Center(child: fallback()),
          ),
        ),
      ),
    );
  }
}

/// 带 Flair 的头像组件
/// 在头像右下角叠加 Flair 徽章
class AvatarWithFlair extends StatelessWidget {
  final Widget avatar;
  final String? flairUrl;
  final String? flairName;
  final String? flairBgColor;
  final String? flairColor;
  /// Flair 徽章大小，需要调用方根据头像大小自行设置
  final double flairSize;
  /// Flair 徽章右偏移，需要调用方根据头像大小自行设置
  final double flairRight;
  /// Flair 徽章下偏移，需要调用方根据头像大小自行设置
  final double flairBottom;

  const AvatarWithFlair({
    super.key,
    required this.avatar,
    this.flairUrl,
    this.flairName,
    this.flairBgColor,
    this.flairColor,
    required this.flairSize,
    this.flairRight = 0,
    this.flairBottom = 0,
  });

  bool get _hasFlair => flairUrl != null && flairUrl!.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    if (!_hasFlair) return avatar;

    return Stack(
      clipBehavior: Clip.none,
      children: [
        avatar,
        Positioned(
          right: flairRight,
          bottom: flairBottom,
          child: FlairBadge(
            flairUrl: flairUrl,
            flairName: flairName,
            flairBgColor: flairBgColor,
            flairColor: flairColor,
            size: flairSize,
          ),
        ),
      ],
    );
  }
}
