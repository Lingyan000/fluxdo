import 'package:flutter/painting.dart';
import 'package:native_animated_image/native_animated_image.dart'
    show NativeAnimatedImageProvider;

import 'android_avif_decoder.dart';
import 'avif_image_provider.dart';
export 'avif_image_provider.dart' show AvifImageProvider;
import 'blob_image_cache.dart';
import '../utils/image_format.dart';
export '../utils/image_format.dart' show isNativeAnimatedUrl;
export 'blob_image_cache.dart' show BlobImageCache, BlobImageProvider;
import 'dio_http_client.dart' show DownloadPriority;
export 'dio_http_client.dart' show DownloadPriority;
import 'emoji_handler.dart';

/// 旧 flutter_cache_manager 时代的缓存 cacheKey(2026-07 全量退役,
/// 仅供迁移 v7/v8/v9 清理旧目录与 db 引用)。
///
/// 当时每个 key 同时是 sqlite 索引库文件名(ApplicationSupport/{key}.db)
/// 与缓存文件目录名(Temporary/{key}/)。现全部图片走 [BlobImageCache]
/// 零索引寻址。
const List<String> kLegacyImageCacheKeys = [
  'discourseImageCache',
  kLegacyEmojiCacheKey,
  'externalImageCache',
  'stickerImageCache',
];

/// 旧 emoji 缓存的 cacheKey(仅供迁移/清理引用)。
const String kLegacyEmojiCacheKey = 'emojiImageCache';

/// 检查 URL 是否指向 AVIF 图片
bool _isAvifUrl(String url) {
  if (ImageDataUri.hasScheme(url)) return ImageDataUri.extension(url) == 'avif';
  try {
    final path = Uri.parse(url).path.toLowerCase();
    return path.endsWith('.avif');
  } catch (_) {
    return false;
  }
}

/// 创建 Discourse 图片 Provider
///
/// 用于需要 ImageProvider 的场景（CircleAvatar、DecorationImage 等）
/// - AVIF URL → AvifImageProvider (flutter_avif libavif + dav1d)
/// - GIF / APNG / 动画 WebP → NativeAnimatedImageProvider (Rust pipeline,
///   绕 Skia multi_frame_codec 的 #85831 bug)
/// - 其他静态格式 → BlobImageProvider(content bucket,零 sqlite 寻址)
///
/// 正文图通过 [resizeContentImage] 限制解码尺寸，AVIF 使用自身的尺寸上限。
/// [decodeAfter] 只推迟新下载或磁盘命中的字节进入解码器，下载和已解码缓存照常使用。
/// 动图加载器不调用 ResizeImage 的回调，查看器通过 [staticMaxDimension] 指定静图预览上限。
ImageProvider discourseImageProvider(
  String url, {
  double scale = 1.0,
  String bucket = BlobImageCache.contentBucket,
  DownloadPriority priority = DownloadPriority.normal,
  Future<void>? decodeAfter,
  int? staticMaxDimension,
  bool detectedAvif = false,
}) {
  if (detectedAvif || _isAvifUrl(url)) {
    return AvifImageProvider(
      url,
      scale: scale,
      bucket: bucket,
      decodeAfter: decodeAfter,
      priority: priority,
      staticMaxDimension: staticMaxDimension,
    );
  }
  if (isNativeAnimatedUrl(url)) {
    return NativeAnimatedImageProvider.fromBytesProvider(
      loader: () async {
        final bytes = await BlobImageCache.fetch(
          bucket,
          url,
          priority: priority,
        );
        if (decodeAfter != null) await decodeAfter;
        return bytes;
      },
      tag: url,
      debugLabel: ImageDataUri.debugLabel(url),
      staticMaxDimension: staticMaxDimension,
      scale: scale,
    );
  }
  return BlobImageProvider(
    url,
    bucket: bucket,
    scale: scale,
    priority: priority,
    decodeAfter: decodeAfter,
    // 只有 Android 的 AVIF 原生通道会绕过 ResizeImage 的解码回调。
    avifMaxDimension: AndroidAvifDecoder.isAvailable ? staticMaxDimension : null,
  );
}

/// 正文及缩略图按物理像素等比缩小。原生动图包自行解码，不消费
/// ResizeImage 的回调，传入边界让它仅在确认内容静态后应用。
ImageProvider resizeContentImage(
  ImageProvider image, {
  required int width,
  required int height,
}) {
  if (image is NativeAnimatedImageProvider) {
    return image.fitStaticImage(width: width, height: height);
  }
  return ResizeImage(
    image,
    width: width,
    height: height,
    policy: ResizeImagePolicy.fit,
  );
}

/// 创建 Emoji 图片 Provider
///
/// 走 [BlobImageCache](MD5 确定性寻址,零 sqlite 索引)。
/// emoji 全集实测 100% 静态 PNG,单一路径即可;64px 目标尺寸走解码
/// 闸门的小图旁路,由引擎 worker 池并行解码。
///
/// 标准 emoji 地址(含 cooked 里的站点表情集地址)统一改写到展示表情集
/// [EmojiHandler.displaySet],缺图 404 回退站点表情集。
ImageProvider emojiImageProvider(String url, {double scale = 1.0}) {
  final displayUrl = EmojiHandler.displayUrl(url);
  return BlobImageProvider(
    displayUrl,
    bucket: BlobImageCache.emojiBucket,
    scale: scale,
    fallbackUrl: EmojiHandler.fallbackUrl(displayUrl),
  );
}

/// 创建表情包（Sticker）图片 Provider
///
/// 原文件走 stickerOriginal bucket;AVIF URL 自动使用 AvifImageProvider 解码
ImageProvider stickerImageProvider(String url, {double scale = 1.0}) {
  if (_isAvifUrl(url)) {
    return AvifImageProvider(
      url,
      scale: scale,
      bucket: BlobImageCache.stickerOriginalBucket,
    );
  }
  return BlobImageProvider(
    url,
    bucket: BlobImageCache.stickerOriginalBucket,
    scale: scale,
  );
}
