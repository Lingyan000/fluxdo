import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive.dart' show getCrc32;

/// 从上到下读取 RGBA 像素。上一块压缩完才向 UI 请求下一块，避免长图的
/// 全量位图和待压缩队列同时驻留。只有最终的 PNG 需要完整保留。
Future<Uint8List> encodeLongScreenshot({
  required int width,
  required int height,
  required Stream<Uint8List> pixels,
}) async {
  final replies = ReceivePort();
  Isolate? worker;
  try {
    worker = await Isolate.spawn(
      _encodePng,
      (replies.sendPort, width, height),
      onError: replies.sendPort,
      onExit: replies.sendPort,
      debugName: 'share-image-png',
    );
    final chunks = StreamIterator(pixels);
    try {
      await for (final message in replies) {
        if (message is Uint8List) return message;
        if (message is! SendPort) {
          throw StateError('长图编码提前结束：$message');
        }
        if (!await chunks.moveNext()) throw StateError('长图像素不完整');
        message.send(TransferableTypedData.fromList([chunks.current]));
      }
      throw StateError('长图编码未返回结果');
    } finally {
      await chunks.cancel();
    }
  } finally {
    worker?.kill();
    replies.close();
  }
}

void _encodePng((SendPort, int, int) request) async {
  final (reply, width, height) = request;
  final png = BytesBuilder(copy: false);
  void writeUint32(int value) {
    png.add((ByteData(4)..setUint32(0, value)).buffer.asUint8List());
  }

  void writeChunk(String type, List<int> data) {
    writeUint32(data.length);
    png.add(type.codeUnits);
    png.add(data);
    writeUint32(getCrc32(data, getCrc32(type.codeUnits)));
  }

  png.add(const [137, 80, 78, 71, 13, 10, 26, 10]);
  final header = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // 每通道 8 位
    ..setUint8(9, 6); // RGBA
  writeChunk('IHDR', header.buffer.asUint8List());
  final encoder = ZLibEncoder(level: 6).startChunkedConversion(
    ByteConversionSink.withCallback((data) => writeChunk('IDAT', data)),
  );
  final input = ReceivePort();
  final stride = width * 4;
  var rowsLeft = height;
  reply.send(input.sendPort);
  await for (final chunk in input) {
    final bytes = (chunk as TransferableTypedData).materialize().asUint8List();
    final rows = bytes.length ~/ stride;
    if (rows == 0 || rows > rowsLeft || rows * stride != bytes.length) {
      throw StateError('长图分块尺寸错误');
    }
    // 每行预留一字节 PNG 滤镜标识 0（原样写入），整行复制，不逐像素转换。
    final scanlines = Uint8List((stride + 1) * rows);
    for (var row = 0; row < rows; row++) {
      final start = row * (stride + 1) + 1;
      scanlines.setRange(start, start + stride, bytes, row * stride);
    }
    encoder.add(scanlines);
    rowsLeft -= rows;
    if (rowsLeft == 0) break;
    reply.send(input.sendPort);
  }
  encoder.close();
  writeChunk('IEND', const []);
  Isolate.exit(reply, png.takeBytes());
}
