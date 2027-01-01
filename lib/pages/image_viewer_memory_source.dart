part of 'image_viewer_page.dart';

/// 查看器的本地图片。原始文件保留容器，已绘制的内容仅在工具需要时导出 PNG。
final class ViewerMemoryImage {
  ViewerMemoryImage._bytes(Uint8List data)
    : bytes = data,
      decoded = null,
      vector = null,
      _export = null;

  ViewerMemoryImage._decoded(ui.Image decoded)
    : bytes = null,
      decoded = decoded,
      vector = null,
      _export = (() => _encode(decoded.clone()));

  ViewerMemoryImage._vector(this.vector, this._export)
    : bytes = null,
      decoded = null;

  final Uint8List? bytes;
  final ui.Image? decoded;
  final GesturePicture? vector;
  final Future<Uint8List> Function()? _export;
  Future<Uint8List>? _pending;
  AvifImageProvider? _avifPreview;

  ImageProvider _preview(int maxDimension) {
    final data = bytes!;
    if (bytesLookLikeAvif(data)) {
      if (_avifPreview?.staticMaxDimension != maxDimension) {
        _evictAvifPreview();
        _avifPreview = AvifImageProvider.memory(
          data,
          staticMaxDimension: maxDimension,
        );
      }
      return _avifPreview!;
    }
    return ResizeImage(
      MemoryImage(data),
      width: maxDimension,
      height: maxDimension,
      policy: ResizeImagePolicy.fit,
    );
  }

  void _evictAvifPreview() {
    unawaited(_avifPreview?.evict());
    _avifPreview = null;
  }

  Size? get size {
    final bitmap = decoded;
    return bitmap == null
        ? vector?.size
        : Size(bitmap.width.toDouble(), bitmap.height.toDouble());
  }

  void _dispose() {
    decoded?.dispose();
    vector?.picture.dispose();
    _pending = null;
  }

  /// 多个操作共用一次导出。失败后允许再次尝试，关闭查看器即释放缓存。
  Future<Uint8List> readBytes() {
    final data = bytes;
    if (data != null) return Future.value(data);
    return _pending ??= Future.sync(_export!)
        .then((png) {
          if (png.isEmpty) throw const FormatException('图片为空');
          return png;
        })
        .catchError((Object e, StackTrace stack) {
          _pending = null;
          Error.throwWithStackTrace(e, stack);
        });
  }

  static Future<Uint8List> _encode(ui.Image image) async {
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      if (data == null) throw const FormatException('图片转换失败');
      return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image.dispose();
    }
  }

  static Future<ViewerMemoryImage> _prepare(
    Uint8List bytes,
    int maxDimension,
  ) async {
    if (bytes.isEmpty) throw const FormatException('图片为空');
    if (!SvgUtils.isSvgBytes(bytes)) return ViewerMemoryImage._bytes(bytes);

    final svg = await PreparedSvg.fromBytes(bytes);
    final image = await svg.rasterize(
      outputSize: (size) => size * (maxDimension / size.longestSide),
    );
    return ViewerMemoryImage._bytes(await _encode(image));
  }

  String get extension {
    final bytes = this.bytes;
    if (bytes == null) return 'png';
    if (bytesLookLikeAvif(bytes)) return 'avif';
    final mime = lookupMimeType('', headerBytes: bytes);
    return (mime == null ? null : extensionFromMime(mime)) ?? 'png';
  }

  /// 剪贴板图片使用 PNG；保存和分享仍保留原始容器及动图帧。
  Future<Uint8List> clipboardPng() async {
    if (extension == 'png') return readBytes();
    final bytes = await readBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    try {
      final frame = await codec.getNextFrame();
      return await _encode(frame.image);
    } finally {
      codec.dispose();
    }
  }
}
