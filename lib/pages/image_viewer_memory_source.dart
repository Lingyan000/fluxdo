part of 'image_viewer_page.dart';

/// 查看器只持有字节。SVG 转为位图后走同一套缩放、拖动与导出逻辑，
/// 不启用脚本、动画引擎或外链资源加载。
class _ViewerMemoryImage {
  const _ViewerMemoryImage(this.bytes);
  final Uint8List bytes;

  static Future<_ViewerMemoryImage> prepare(
    Uint8List bytes,
    int maxDimension,
  ) async {
    if (bytes.isEmpty) throw const FormatException('图片为空');
    if (!SvgUtils.isSvgBytes(bytes)) return _ViewerMemoryImage(bytes);

    final svg = await PreparedSvg.fromBytes(bytes);
    final image = await svg.rasterize(
      outputSize: (size) => size * (maxDimension / size.longestSide),
    );
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw const FormatException('图片转换失败');
      return _ViewerMemoryImage(data.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  }

  String get extension {
    if (bytesLookLikeAvif(bytes)) return 'avif';
    final mime = lookupMimeType('', headerBytes: bytes);
    return (mime == null ? null : extensionFromMime(mime)) ?? 'png';
  }

  /// 剪贴板图片使用 PNG；保存和分享仍保留原始容器及动图帧。
  Future<Uint8List> clipboardPng() async {
    if (extension == 'png') return bytes;
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final frame = await codec.getNextFrame();
      try {
        final png = await frame.image.toByteData(
          format: ui.ImageByteFormat.png,
        );
        if (png == null) throw const FormatException('图片转换失败');
        return png.buffer.asUint8List();
      } finally {
        frame.image.dispose();
      }
    } finally {
      codec.dispose();
    }
  }
}
