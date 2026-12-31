import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:jovial_svg/jovial_svg.dart';

import '../../services/blob_image_cache.dart' show SvgImageResponse;
import '../../services/prepared_svg.dart';
import '../../services/static_svg_cache.dart';
import '../../services/svg_image_cache.dart';
import '../content/svg_view.dart';
import 'animated_image_boundary.dart';
import 'image_capture_scope.dart';
import 'scroll_image_loader.dart';

/// 只展示静态图。沿用外层的占位、失败、尺寸和裁切，不创建播放器或发起网络请求。
class StaticSvgImage extends StatefulWidget {
  const StaticSvgImage({
    super.key,
    this.bytes,
    this.document,
    this.bucket,
    this.url,
    this.width,
    this.height,
    required this.fit,
    required this.fallback,
    this.placeholder = const SizedBox.shrink(),
  }) : assert((bytes == null) != (document == null)),
       assert((bucket == null) == (url == null));

  /// 头像和徽章共用一次内容识别。普通位图仍由 Image 处理滚动延迟和解码缓存。
  static Widget network({
    required String url,
    required String bucket,
    required double size,
    required BoxFit fit,
    required ImageProvider Function() provider,
    required Widget Function() fallback,
    ImageFrameBuilder? frameBuilder,
    bool gaplessPlayback = false,
  }) {
    final known = StaticSvgCache.peek(bucket, url);
    Widget svg([Uint8List? bytes]) => SizedBox.square(
      dimension: size,
      child: StaticSvgImage(
        document: known,
        bytes: bytes,
        bucket: bucket,
        url: url,
        width: size,
        height: size,
        fit: fit,
        fallback: fallback(),
      ),
    );
    if (known != null) return svg();
    final image = Image(
      image: provider(),
      width: size,
      height: size,
      fit: fit,
      gaplessPlayback: gaplessPlayback,
      frameBuilder: (context, child, frame, sync) {
        if (frame == null) ScrollImageLoader.pending(context);
        // 截图时给头像和徽章留出首帧加载时间，跳过普通头像的淡入动画。
        if (!sync && ImageCaptureScope.active(context)) {
          return frame == null
              ? ImageCaptureScope.placeholder(context, fallback())
              : child;
        }
        return frameBuilder?.call(context, child, frame, sync) ?? child;
      },
      errorBuilder: (_, error, _) =>
          error is SvgImageResponse ? svg(error.bytes) : fallback(),
    );
    return AnimatedImageBoundary.wrap(image);
  }

  final Uint8List? bytes;
  final PreparedSvg? document;
  final String? bucket;
  final String? url;
  final double? width;
  final double? height;
  final BoxFit fit;
  final Widget fallback;
  final Widget placeholder;

  @override
  State<StaticSvgImage> createState() => _StaticSvgImageState();
}

class _StaticSvgImageState extends State<StaticSvgImage> {
  late Future<PreparedSvg> _source = _load();

  Future<PreparedSvg> _load() {
    if (widget.document case final known?) return SynchronousFuture(known);
    if (widget.url == null) return PreparedSvg.fromBytes(widget.bytes!);
    return StaticSvgCache.load(
      widget.bytes!,
      bucket: widget.bucket!,
      url: widget.url!,
    );
  }

  @override
  void didUpdateWidget(StaticSvgImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.bytes != oldWidget.bytes ||
        widget.document != oldWidget.document ||
        widget.bucket != oldWidget.bucket ||
        widget.url != oldWidget.url) {
      _source = _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    Widget pending(BuildContext context) =>
        ImageCaptureScope.placeholder(context, widget.placeholder);

    return FutureBuilder<PreparedSvg>(
      future: _source,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return pending(context);
        }
        final doc = snapshot.data;
        if (doc == null) return widget.fallback;
        if (doc.useResvg) {
          return StaticSvgView(
            svgSource: doc.source,
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            alignment: Alignment.center,
            allowStretch: false,
            placeholderBuilder: pending,
            errorBuilder: (_) => widget.fallback,
          );
        }
        return FutureBuilder<ScalableImage>(
          future: SvgImageCache.load(doc.source),
          builder: (context, vector) {
            if (vector.connectionState != ConnectionState.done) {
              return pending(context);
            }
            final si = vector.data;
            return si == null
                ? widget.fallback
                : ScalableImageWidget(si: si, fit: widget.fit);
          },
        );
      },
    );
  }
}
