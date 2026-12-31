import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../services/discourse_cache_manager.dart';
import '../../services/image_decode_spec_memo.dart';
import 'animated_image_boundary.dart';
import 'first_paint_probe.dart';
import 'image_capture_scope.dart';
import 'static_svg_image.dart';

/// 智能头像组件
///
/// 静态头像走 [BlobImageProvider](Telegram 式 MD5 直寻址,零 sqlite
/// 索引,且不再与正文大图挤 DiscourseCacheManager 的 500 条 LRU);
/// 动图头像走 discourseImageProvider 的 Rust pipeline。
/// 静态头像会先检测内容是否为 SVG，避免伪装成 PNG 的 SVG 进入位图解码器。
class SmartAvatar extends StatefulWidget {
  final String? imageUrl;
  final double radius;
  final String? fallbackText;
  final Color? backgroundColor;
  final Color? foregroundColor;
  final BoxBorder? border;

  const SmartAvatar({
    super.key,
    this.imageUrl,
    required this.radius,
    this.fallbackText,
    this.backgroundColor,
    this.foregroundColor,
    this.border,
  });

  @override
  State<SmartAvatar> createState() => _SmartAvatarState();
}

/// linux.do 站点定制:该账号头像方形化(站点主题 CSS 规则:
/// `img.avatar[src^=".../user_avatar/linux.do/neo/"]{border-radius:10% !important}`,
/// 只精确针对这一个用户名,不是站点级/AI persona 通用规则)。
/// 头像 URL 路径本身带用户名(`/user_avatar/<site>/<username>/...`),
/// 不需要额外传 username 参数,直接从 URL 判断即可对齐。
///
/// 公开(而非 [SmartAvatar] 内部私有判断):凡是自己另起炉灶画头像、不走
/// [SmartAvatar] 的地方(画布直绘的话题卡片、头像外层单独套边框/背景的
/// 容器)都得调这个同一份判断，不然会出现"图是方的、外层裁切/边框还是圆
/// 的"这种两层对不上的错位。
final RegExp _avatarUsernamePattern = RegExp(r'/user_avatar/[^/]+/([^/]+)/');
const Set<String> _squareAvatarUsernames = {'neo'};

bool isSquareAvatarUrl(String? url) {
  if (url == null || url.isEmpty) return false;
  final username = _avatarUsernamePattern
      .firstMatch(url)
      ?.group(1)
      ?.toLowerCase();
  return username != null && _squareAvatarUsernames.contains(username);
}

class _SmartAvatarState extends State<SmartAvatar> {
  VoidCallback? _releaseForeground;

  void _onFirstPaint() {
    final url = widget.imageUrl;
    if (url != null && url.isNotEmpty) {
      _releaseForeground ??= BlobImageCache.retainForeground(
        BlobImageCache.avatarBucket,
        url,
      );
    }
  }

  @override
  void dispose() {
    _releaseForeground?.call();
    super.dispose();
  }

  @override
  void didUpdateWidget(SmartAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.imageUrl != widget.imageUrl) {
      _releaseForeground?.call();
      _releaseForeground = null;
    }
  }

  Widget _buildStaticImage(
    Color fgColor,
    double innerRadius,
    double innerSize,
  ) {
    final url = widget.imageUrl!;
    const bucket = BlobImageCache.avatarBucket;
    // 解码尺寸约束:头像显示直径 innerSize(常见 32~72dp),但服务端
    // 返回的头像位图可能远大于显示尺寸,不约束就按原图解码上传 —— 快滚
    // 多头像同帧首绘时纹理上传叠加成 raster 尖峰(书签/话题列表 raster
    // 大帧的头像份额)。按显示直径 × dpr 解码,单张纹理量降一到两个
    // 数量级;× 2 留一档清晰度余量,cover 裁切不糊。
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final decodeSide = (innerSize * dpr * 2).round().clamp(1, 512);
    late final provider = ImageDecodeSpecMemo.remember(
      url,
      ResizeImage(
        BlobImageProvider(url, bucket: bucket),
        width: decodeSide,
        height: decodeSide,
        policy: ResizeImagePolicy.fit,
      ),
    );
    return StaticSvgImage.network(
      url: url,
      bucket: bucket,
      size: innerSize,
      fit: BoxFit.cover,
      fallback: () => _buildFallback(fgColor, innerRadius),
      provider: () => provider,
      gaplessPlayback: true,
      // 复刻 CachedNetworkImage 时代的 150ms 淡入(视觉不变);
      // AnimatedOpacity 比 OctoImage 的 2 FadeWidget + 2 controller 轻得多。
      frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
        if (wasSynchronouslyLoaded) return child;
        return Stack(
          fit: StackFit.passthrough,
          children: [
            if (frame == null) _buildLoading(fgColor, innerRadius),
            AnimatedOpacity(
              opacity: frame == null ? 0 : 1,
              duration: const Duration(milliseconds: 150),
              curve: Curves.easeOut,
              child: child,
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    // 默认透明背景，只有在需要 fallback 时才用主题色
    final bgColor = widget.backgroundColor ?? FluxSwatches.transparent;
    final fgColor =
        widget.foregroundColor ?? theme.colorScheme.onPrimaryContainer;

    // 计算边框宽度，边框包含在 radius 内部
    double borderWidth = 0;
    if (widget.border is Border) {
      borderWidth = (widget.border as Border).top.width;
    }
    final innerRadius = widget.radius - borderWidth;
    final innerSize = innerRadius * 2;

    Widget child;
    if (widget.imageUrl == null || widget.imageUrl!.isEmpty) {
      child = _buildFallback(fgColor, innerRadius);
    } else if (isNativeAnimatedUrl(widget.imageUrl!)) {
      // 动图(GIF/APNG/动画 WebP)走 native_animated_image Rust pipeline,
      // 绕开 Flutter Skia multi_frame_codec 的 #85831 bug。
      // RepaintBoundary 将每帧 setImage 触发的重绘限制在头像区域内,
      // 避免列表中多个动图头像同时连累整个 list item 重绘。
      child = AnimatedImageBoundary(
        child: Image(
          image: ImageDecodeSpecMemo.remember(
            widget.imageUrl!,
            discourseImageProvider(
              widget.imageUrl!,
              bucket: BlobImageCache.avatarBucket,
            ),
          ),
          width: innerSize,
          height: innerSize,
          fit: BoxFit.cover,
          gaplessPlayback: true,
          frameBuilder: (context, displayChild, frame, wasSynchronouslyLoaded) {
            if (wasSynchronouslyLoaded || frame != null) return displayChild;
            if (ImageCaptureScope.active(context)) {
              return ImageCaptureScope.placeholder(
                context,
                _buildFallback(fgColor, innerRadius),
              );
            }
            return _buildLoading(fgColor, innerRadius);
          },
          errorBuilder: (context, error, stack) {
            // 动图链路出错(网络 / Rust 解码失败),退化到字母 fallback
            return _buildFallback(fgColor, innerRadius);
          },
        ),
      );
    } else {
      child = _buildStaticImage(fgColor, innerRadius, innerSize);
    }

    final isSquare = isSquareAvatarUrl(widget.imageUrl);
    final innerDecoration = isSquare
        ? ShapeDecoration(
            color: bgColor,
            shape: RoundedSuperellipseBorder(
              borderRadius: BorderRadius.circular(innerRadius * 0.2),
            ),
          )
        : BoxDecoration(color: bgColor, shape: BoxShape.circle);

    // 使用 BoxDecoration + shape: circle 确保 Hero 动画时保持圆形
    // ClipOval 在 Hero 飞行时不会被正确应用
    Widget avatar = Container(
      width: innerRadius * 2,
      height: innerRadius * 2,
      decoration: innerDecoration,
      clipBehavior: Clip.antiAlias,
      child: child,
    );

    // 如果有边框，在外层添加，总尺寸保持 radius * 2
    if (widget.border != null) {
      final outerDecoration = isSquare
          ? ShapeDecoration(
              shape: RoundedSuperellipseBorder(
                borderRadius: BorderRadius.circular(widget.radius * 0.2),
                side: widget.border!.top,
              ),
            )
          : BoxDecoration(shape: BoxShape.circle, border: widget.border);
      avatar = Container(
        width: widget.radius * 2,
        height: widget.radius * 2,
        decoration: outerDecoration,
        alignment: Alignment.center,
        child: avatar,
      );
    }

    return FirstPaintProbe(
      key: ValueKey(widget.imageUrl),
      onFirstPaint: _onFirstPaint,
      child: avatar,
    );
  }

  Widget _buildLoading(Color fgColor, double radius) {
    // 静态灰底占位 — 头像 loading 时间极短,
    // 用 CircularProgressIndicator 会带来 60fps 自转 + InheritedTheme 查询,
    // 在列表多头像同时占位时是热点开销。
    // 不在这里加自己的 shape:外层 Container 已经按圆形/方形裁切,这里
    // 铺满矩形即可,否则方形头像 loading 时会露出"圆形补丁"的错位。
    return Container(color: fgColor.withValues(alpha: 0.08));
  }

  Widget _buildFallback(Color fgColor, double radius) {
    if (widget.fallbackText != null && widget.fallbackText!.isNotEmpty) {
      return Center(
        child: Text(
          widget.fallbackText![0].toUpperCase(),
          style: TextStyle(
            color: fgColor,
            fontWeight: FontWeight.w600,
            fontSize: radius * 0.8,
          ),
        ),
      );
    }
    return Center(
      child: AppIcon(AppIcons.profile, size: radius, color: fgColor),
    );
  }
}
