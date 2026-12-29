import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:jovial_svg/jovial_svg.dart';

import '../metaverse_plugin_icons.dart';

/// 统一的插件静态 SVG 图标渲染器。
///
/// 显式继承 [IconTheme] 的尺寸、颜色和透明度，确保在按钮禁用态、
/// 选中态（`@filled` 变体）、底栏导航与明暗主题下的表现与 [AppIcon] 一致；
/// 未提供图标资源时统一回退 [AppIcons.plugin]。
class MetaversePluginIcon extends StatelessWidget {
  const MetaversePluginIcon({
    super.key,
    this.asset,
    this.icons,
    this.name,
    this.size,
    this.color,
    this.filled = false,
  });

  final MetaversePluginIconAsset? asset;
  final MetaversePluginIconSet? icons;
  final String? name;
  final double? size;
  final Color? color;
  final bool filled;

  @override
  Widget build(BuildContext context) {
    final resolved = asset ?? icons?.resolve(name);
    final iconTheme = IconTheme.of(context);
    final effectiveSize = size ?? iconTheme.size ?? 24.0;
    final opacity = iconTheme.opacity ?? 1.0;
    final baseColor =
        color ?? iconTheme.color ?? FluxTheme.of(context).colorScheme.onSurface;

    if (resolved == null) {
      return AppIcon(
        AppIcons.plugin,
        size: effectiveSize,
        color: baseColor,
        fill: filled ? 1 : 0,
      );
    }

    final effectiveColor = opacity < 1.0
        ? baseColor.withValues(alpha: baseColor.a * opacity)
        : baseColor;
    final rawImage = resolved.resolveImage(filled: filled);
    final image = resolved.monochrome
        ? rawImage.modifyCurrentColor(effectiveColor)
        : rawImage;

    Widget child = Center(
      widthFactor: 1,
      heightFactor: 1,
      child: SizedBox.square(
        dimension: effectiveSize,
        child: ScalableImageWidget(si: image, fit: BoxFit.contain),
      ),
    );
    if (!resolved.monochrome && opacity < 1.0) {
      child = Opacity(opacity: opacity, child: child);
    }
    return child;
  }
}
