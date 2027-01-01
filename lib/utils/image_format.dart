import 'dart:convert';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:mime/mime.dart';

import 'svg_utils.dart';

/// 帖子和剪贴板里的内嵌图片。构建组件时只读头部，实际取图时才解码。
abstract final class ImageDataUri {
  // 限制的是含头部的编码文本长度，解码后的数据最多约 18 MiB。
  static const _maxLength = 24 << 20;
  static const _isolateThreshold = 64 << 10;
  // HTML 属性可能保留前导空白，引用、取图和导出时要识别同一地址。
  static final _scheme = RegExp(r'^\s*data:', caseSensitive: false);
  static final _header = RegExp(
    r'^\s*data:(image/[\w.+-]+)(?:;[^;,=]+=[^;,]*)*;base64,',
    caseSensitive: false,
  );
  static final _whitespace = RegExp(r'[ \t\r\n\f]');

  /// 非图片及损坏的 data URI 也不能交给网络层。
  static bool hasScheme(String url) => url.startsWith(_scheme);

  /// 内嵌数据不进入诊断信息，普通地址沿用各加载器自己的标签。
  static String? debugLabel(String url) => hasScheme(url) ? 'data:…' : null;

  static String? extension(String url) {
    final mime = _header.firstMatch(url)?.group(1)?.toLowerCase();
    return switch (mime) {
      null => null,
      'image/jpg' => 'jpg',
      'image/apng' => 'apng',
      _ => extensionFromMime(mime),
    };
  }

  /// 限制不可信正文的单图内存开销，小图避免频繁创建 isolate。
  static Future<Uint8List> decode(String url) async {
    if (url.length > _maxLength) throw const FormatException('内嵌图片过大');
    if (url.length > _isolateThreshold) return Isolate.run(() => _decode(url));
    return _decode(url);
  }

  static Uint8List _decode(String url) {
    final ext = extension(url);
    if (ext == null) throw const FormatException('不是 Base64 图片');
    final Uint8List bytes;
    try {
      // 兼容剪贴板换行、百分号转义及缺失的填充位。
      final payload = url.substring(url.indexOf(',') + 1);
      bytes = base64.decode(
        base64.normalize(payload.replaceAll(_whitespace, '')),
      );
    } on FormatException {
      // 原始异常会携带图片内容。
      throw const FormatException('内嵌图片编码无效');
    }
    final mime = lookupMimeType('', headerBytes: bytes);
    final matches = switch (ext) {
      'svg' => SvgUtils.isSvgContentBytes(bytes),
      'avif' => bytesLookLikeAvif(bytes),
      'apng' => mime == 'image/png',
      'bmp' => bytes.length >= 2 && bytes[0] == 0x42 && bytes[1] == 0x4d,
      _ =>
        mime != null &&
            mime.startsWith('image/') &&
            extensionFromMime(mime) == ext,
    };
    if (!matches) throw const FormatException('内嵌图片格式与内容不符');
    return bytes;
  }
}

/// 需要经过原生动图管线的 URL 类型。WebP 也可能是静态图，
/// 仍沿用原生管线的内容嗅探；此处不把文件后缀当作实际动画证明。
bool isNativeAnimatedUrl(String url) {
  if (ImageDataUri.hasScheme(url)) {
    final ext = ImageDataUri.extension(url);
    return ext == 'gif' || ext == 'apng' || ext == 'webp';
  }
  try {
    final path = Uri.parse(url).path.toLowerCase();
    return path.endsWith('.gif') ||
        path.endsWith('.apng') ||
        path.endsWith('.webp');
  } catch (_) {
    return false;
  }
}

/// 按文件头判断是否为 AVIF(ISO BMFF `ftyp`,品牌 avif/avis/mif1/msf1)。
///
/// 必须看内容而不是后缀:CDN 可能用 `.webp`/`.gif` 等后缀返回 AVIF。
bool bytesLookLikeAvif(List<int> bytes) {
  if (bytes.length < 12) return false;
  if (bytes[4] != 0x66 ||
      bytes[5] != 0x74 ||
      bytes[6] != 0x79 ||
      bytes[7] != 0x70) {
    return false;
  }
  final brand = String.fromCharCodes(bytes.sublist(8, 12));
  return brand == 'avif' ||
      brand == 'avis' ||
      brand == 'mif1' ||
      brand == 'msf1';
}

/// AVIF 是否带动画品牌(avis/msf1,主品牌或兼容品牌)。
bool avifLooksAnimated(List<int> bytes) {
  if (!bytesLookLikeAvif(bytes) || bytes.length < 16) return false;
  final boxSize =
      (bytes[0] << 24) | (bytes[1] << 16) | (bytes[2] << 8) | bytes[3];
  final end = boxSize.clamp(16, bytes.length);
  for (var o = 8; o + 4 <= end; o += 4) {
    if (o == 12) continue; // minor_version
    final brand = String.fromCharCodes(bytes.sublist(o, o + 4));
    if (brand == 'avis' || brand == 'msf1') return true;
  }
  return false;
}

/// 从 AVIF 的 `ispe`(图像空间尺寸)属性读出宽高,只扫描文件头附近;
/// 读不到返回 null。用于不经解码器就拿到尺寸。
(int, int)? avifIntrinsicSize(List<int> bytes) {
  if (!bytesLookLikeAvif(bytes)) return null;
  final limit = bytes.length < 64 * 1024 ? bytes.length : 64 * 1024;
  for (var i = 4; i + 16 <= limit; i++) {
    // 'ispe' 后紧跟 version/flags(4)、width(4)、height(4)
    if (bytes[i] == 0x69 &&
        bytes[i + 1] == 0x73 &&
        bytes[i + 2] == 0x70 &&
        bytes[i + 3] == 0x65) {
      int u32(int o) =>
          (bytes[o] << 24) |
          (bytes[o + 1] << 16) |
          (bytes[o + 2] << 8) |
          bytes[o + 3];
      final width = u32(i + 8);
      final height = u32(i + 12);
      if (width > 0 && height > 0) return (width, height);
    }
  }
  return null;
}

// 按约 32 MiB 的 RGBA 预算限制预览。单限长边会让 8192 方图占用 256 MiB。
const _avifPreviewPixels = 8 << 20;

/// 长图尽量保留查看器请求的长边。无法确认比例时按方图估算。
int avifPreviewDimension(List<int> bytes, int requested) {
  if (requested * requested <= _avifPreviewPixels) return requested;
  final (w, h) = avifIntrinsicSize(bytes) ?? (1, 1);
  final ratio = math.max(w, h) / math.min(w, h);
  final limit = math.sqrt(_avifPreviewPixels * ratio).floor();
  return math.min(requested, limit);
}

/// 命中像素预算时仍需允许放大补清。长短边各自取整可能相差两行像素。
bool atAvifPreviewBudget(double width, double height) =>
    (width * height - _avifPreviewPixels).abs() <= 3 * math.max(width, height);
