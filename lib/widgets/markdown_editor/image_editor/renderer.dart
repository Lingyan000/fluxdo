import 'dart:async';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/foundation.dart' show ChangeNotifier, debugPrint;
import 'package:flutter/painting.dart';
import 'package:flutter/widgets.dart' show Matrix4;
import 'package:image/image.dart' as img;

import '../../../services/ocr/image_mask_renderer.dart';
import '../../../utils/image_tool_bytes.dart';
import 'correction.dart';
import 'document.dart';
import 'geometry.dart';
import 'look.dart';

enum PhotoOutput { png, jpg }

/// 预览和导出共享图片、滤镜与图层绘制逻辑。输出不包含控制点、背景和缩放平移。
class PhotoSource extends ChangeNotifier {
  PhotoSource(this.image);
  final ui.Image image;
  ui.Vertices? _mesh;
  PhotoFrame? _meshFrame;
  PhotoLook? _lastLook;
  Paint? _lastPaint;
  late final Size size = Size(image.width.toDouble(), image.height.toDouble());
  static const outputLimit = 1920;

  static Future<PhotoSource> decode(Uint8List data) async =>
      PhotoSource(await ImageToolBytes.decodeFrame(data));

  // 扫描与遮挡纹理共用编辑器实际解码的首帧，包含方向校正和大图缩放。
  late final Future<Uint8List> normalized = _png();
  Future<Uint8List> _png() async {
    final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
    if (bytes == null) throw const FormatException('无法读取打码图片');
    return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
  }

  late final Future<PrivacyMaskSampler> _sampler = normalized.then(
    PrivacyMaskSampler.prepare,
  );
  PhotoMasks _coverage = const PhotoMasks();
  PhotoSource? _covered;
  Future<void>? _pending;

  /// 先替换原始像素再做变形、模糊和缩放。仅保留当前的遮挡底图，拖动图层时复用。
  /// 异步纹理就绪前和生成失败时始终以实色覆盖，不能退回未处理的原图。
  PhotoSource protectedFor(PhotoMasks masks) {
    if (_coverage == masks) return _covered ?? this;
    final next = masks.isEmpty ? null : _compose(masks, const []);
    _covered?.dispose();
    _coverage = masks;
    _covered = next;
    _pending = next != null && masks.style != PrivacyMaskStyle.solid
        ? _prepare(masks, next)
        : null;
    return next ?? this;
  }

  Future<void> _prepare(PhotoMasks masks, PhotoSource placeholder) async {
    final images = <ui.Image>[];
    try {
      final sampler = await _sampler;
      if (_covered != placeholder) return;
      final textures = await ImageMaskRenderer.buildTextures(
        sampler.patterns(masks.boxes, masks.style),
      );
      if (_covered != placeholder) return;
      for (final t in textures) {
        final result = Completer<ui.Image>();
        ui.decodeImageFromPixels(
          t.rgba,
          t.width,
          t.height,
          ui.PixelFormat.rgba8888,
          result.complete,
        );
        images.add(await result.future);
        if (_covered != placeholder) return;
      }
      _covered = _compose(masks, images);
      placeholder.dispose();
      notifyListeners();
    } catch (error) {
      debugPrint('打码纹理未就绪，保留实色遮挡: $error');
    } finally {
      for (final t in images) {
        t.dispose();
      }
    }
  }

  PhotoSource _compose(PhotoMasks masks, List<ui.Image> textures) {
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(image, Offset.zero, Paint());
    final fill = Paint()
      ..isAntiAlias = false
      ..color = FluxSwatches.black
      ..blendMode = BlendMode.src
      ..filterQuality = masks.style == PrivacyMaskStyle.mosaic
          ? FilterQuality.none
          : FilterQuality.low;
    for (final (i, box) in masks.boxes.indexed) {
      final rect = ImageMaskRenderer.pixelBounds(
        box.intersect(Offset.zero & size),
      );
      if (rect.isEmpty) continue;
      if (textures.isEmpty) {
        canvas.drawRect(rect, fill);
      } else {
        final t = textures[i];
        canvas.drawImageRect(
          t,
          Rect.fromLTWH(0, 0, t.width.toDouble(), t.height.toDouble()),
          rect,
          fill,
        );
      }
    }
    final picture = recorder.endRecording();
    try {
      return PhotoSource(picture.toImageSync(image.width, image.height));
    } finally {
      picture.dispose();
    }
  }

  @override
  void dispose() {
    _covered?.dispose();
    _covered = null;
    _mesh?.dispose();
    image.dispose();
    super.dispose();
  }

  void drawPhoto(Canvas canvas, PhotoLook look, {PhotoFrame? frame}) {
    if (look != _lastLook) {
      _lastLook = look;
      _lastPaint = Paint()
        ..filterQuality = FilterQuality.medium
        ..colorFilter = look.buildFilter()
        ..imageFilter = look.blur <= 0 ? null : _blur(look.blur);
    }
    if (frame == null || frame.correction == const PhotoCorrection()) {
      canvas.drawImage(image, Offset.zero, _lastPaint!);
    } else {
      _drawCorrected(canvas, image, frame, _lastPaint!);
    }
  }

  // 规则网格只在变换参数变化时重建。缩放、改色、拖动文字均复用同一张网格。
  static const _steps = PhotoFrame.meshSteps;
  static final _indices = Uint16List.fromList([
    for (var y = 0; y < _steps; y++)
      for (var x = 0; x < _steps; x++)
        for (final offset in const [
          0,
          1,
          _steps + 1,
          1,
          _steps + 2,
          _steps + 1,
        ])
          y * (_steps + 1) + x + offset,
  ]);

  ui.Vertices _meshFor(PhotoFrame frame) {
    if (_meshFrame == frame) return _mesh!;
    final sample = frame.correction.sampler();
    final origin = frame.toSource(Offset.zero);
    final ux = frame.toSource(frame.bounds.topRight) - origin;
    final uy = frame.toSource(frame.bounds.bottomLeft) - origin;
    final vertices = Float32List((_steps + 1) * (_steps + 1) * 2);
    final uv = Float32List(vertices.length);
    var i = 0;
    for (var y = 0; y <= _steps; y++) {
      for (var x = 0; x <= _steps; x++) {
        final u = x / _steps, v = y / _steps;
        final p = sample(u, v);
        vertices[i] = origin.dx + ux.dx * u + uy.dx * v;
        uv[i++] = origin.dx + ux.dx * p.dx + uy.dx * p.dy;
        vertices[i] = origin.dy + ux.dy * u + uy.dy * v;
        uv[i++] = origin.dy + ux.dy * p.dx + uy.dy * p.dy;
      }
    }
    _mesh?.dispose();
    _meshFrame = frame;
    return _mesh = ui.Vertices.raw(
      ui.VertexMode.triangles,
      vertices,
      textureCoordinates: uv,
      indices: _indices,
    );
  }

  void _drawCorrected(
    Canvas canvas,
    ui.Image texture,
    PhotoFrame frame,
    Paint paint,
  ) {
    final transform = Matrix4.diagonal3Values(
      size.width / texture.width,
      size.height / texture.height,
      1,
    );
    final shader = ui.ImageShader(
      texture,
      TileMode.clamp,
      TileMode.clamp,
      transform.storage,
      filterQuality: paint.filterQuality,
    );
    try {
      paint.shader = shader;
      canvas.drawVertices(_meshFor(frame), BlendMode.srcOver, paint);
    } finally {
      paint.shader = null;
      shader.dispose();
    }
  }

  // 选区描边也走同一张校正网格，避免扭曲后轮廓和实际像素错位。
  void drawGuides(
    Canvas canvas,
    PhotoFrame frame,
    void Function(Canvas) paint,
  ) {
    if (frame.correction == const PhotoCorrection()) {
      paint(canvas);
      return;
    }
    final recorder = ui.PictureRecorder();
    final scale = math.min(1.0, outputLimit / size.longestSide);
    final w = math.max(1, (image.width * scale).round()),
        h = math.max(1, (image.height * scale).round());
    paint(Canvas(recorder)..scale(w / size.width, h / size.height));
    final picture = recorder.endRecording();
    try {
      final overlay = picture.toImageSync(w, h);
      try {
        _drawCorrected(
          canvas,
          overlay,
          frame,
          Paint()..filterQuality = FilterQuality.low,
        );
      } finally {
        overlay.dispose();
      }
    } finally {
      picture.dispose();
    }
  }

  ui.ImageFilter _blur(double fraction) {
    final radius = (size.shortestSide * fraction * .024).clamp(.5, 48.0);
    return ui.ImageFilter.blur(
      sigmaX: radius,
      sigmaY: radius,
      tileMode: TileMode.clamp,
    );
  }

  void drawLayers(Canvas canvas, PhotoDocument document) {
    for (final layer in document.layers) {
      canvas.save();
      layer.apply(canvas);
      layer.graphic.paint(canvas);
      canvas.restore();
    }
  }

  Future<Uint8List> export(PhotoDocument document, PhotoOutput format) async {
    if (!document.masks.isEmpty) {
      protectedFor(document.masks);
      await _pending;
      if (_coverage != document.masks || _covered == null) {
        throw StateError('打码区域已改变');
      }
      return _covered!._render(document, format);
    }
    return _render(document, format);
  }

  Future<Uint8List> _render(PhotoDocument document, PhotoOutput format) async {
    final crop = document.frame.crop;
    final ratio = math.min(1.0, outputLimit / crop.longestSide);
    final w = math.max(1, (crop.width * ratio).round());
    final h = math.max(1, (crop.height * ratio).round());
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    if (format == PhotoOutput.jpg) {
      canvas.drawColor(FluxSwatches.white, BlendMode.src);
    }
    canvas.scale(w / crop.width, h / crop.height);
    canvas.translate(-crop.left, -crop.top);
    canvas.clipRect(crop);
    document.frame.apply(canvas);
    drawPhoto(canvas, document.look, frame: document.frame);
    drawLayers(canvas, document);
    final picture = recorder.endRecording();
    final ui.Image result;
    try {
      result = await picture.toImage(w, h);
    } finally {
      picture.dispose();
    }
    final ByteData? bytes;
    try {
      bytes = await result.toByteData(
        format: format == PhotoOutput.png
            ? ui.ImageByteFormat.png
            : ui.ImageByteFormat.rawRgba,
      );
    } finally {
      result.dispose();
    }
    if (bytes == null) throw const FormatException('无法编码编辑后的图片');
    final data = bytes.buffer.asUint8List(
      bytes.offsetInBytes,
      bytes.lengthInBytes,
    );
    return format == PhotoOutput.png ? data : _jpeg(data, w, h);
  }
}

// 只把字节传给工作 isolate，不捕获图像句柄和编辑历史。
Future<Uint8List> _jpeg(Uint8List bytes, int width, int height) {
  final transfer = TransferableTypedData.fromList([bytes]);
  return Isolate.run(
    () => img.encodeJpg(
      img.Image.fromBytes(
        width: width,
        height: height,
        bytes: transfer.materialize(),
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      ),
      quality: 92,
    ),
  );
}
