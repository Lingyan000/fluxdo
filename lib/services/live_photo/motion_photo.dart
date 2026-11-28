import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

class MotionPhotoRange {
  const MotionPhotoRange(this.start, this.end);
  final int start;
  final int end;
}

/// 只读取 JPEG 头部的 XMP 和媒体边界，不把整张大图载入内存。
/// 支持 MicroVideoOffset 以及 Motion Photo Container 的尾部视频条目。
Future<MotionPhotoRange?> findMotionPhoto(File file) async {
  final input = await file.open();
  try {
    final size = await input.length();
    final head = await input.read(math.min(size, 1024 * 1024));
    final length = motionPhotoVideoLength(head);
    if (length == null || length < 16 || length >= size) return null;
    final start = size - length;
    await input.setPosition(start);
    final box = await input.read(16);
    // 偏移必须指向真实 ISO BMFF 头，拒绝损坏或伪造的 XMP。
    if (box.length != 16 ||
        ascii.decode(box.sublist(4, 8), allowInvalid: true) != 'ftyp') {
      return null;
    }
    final boxSize = ByteData.sublistView(box).getUint32(0);
    if (boxSize < 16 || boxSize > length) return null;
    return MotionPhotoRange(start, size);
  } finally {
    await input.close();
  }
}

int? motionPhotoVideoLength(Uint8List head) {
  if (head.length < 4 || head[0] != 0xff || head[1] != 0xd8) return null;
  var offset = 2;
  while (offset + 4 <= head.length && head[offset] == 0xff) {
    final marker = head[offset + 1];
    if (marker == 0xda || marker == 0xd9) break;
    final length = (head[offset + 2] << 8) | head[offset + 3];
    if (length < 2 || offset + 2 + length > head.length) break;
    if (marker == 0xe1) {
      final text = utf8.decode(
        head.sublist(offset + 4, offset + 2 + length),
        allowMalformed: true,
      );
      if (text.startsWith('http://ns.adobe.com/xap/1.0/\u0000')) {
        final legacy = RegExp(r'''\b\w+:MicroVideoOffset\s*=\s*["'](\d+)["']''')
            .firstMatch(text);
        final legacyLength = int.tryParse(legacy?[1] ?? '');
        if (legacyLength != null && legacyLength > 0) return legacyLength;
        final legacyElement = RegExp(
          r'<(\w+:MicroVideoOffset)\b[^>]*>\s*(\d+)\s*</\1\s*>',
        ).firstMatch(text);
        final elementLength = int.tryParse(legacyElement?[2] ?? '');
        if (elementLength != null && elementLength > 0) return elementLength;
        // Container 中的视频必须是最后一项；后续还有资源时不能按文件尾推算。
        // RDF 可把 Item 属性直接写在 rdf:li 或 rdf:Description 上。
        final items = RegExp(r'<[\w:.-]+\b[^>]*>')
            .allMatches(text)
            .where((item) => RegExp(r'\b\w+:Semantic\s*=').hasMatch(item[0]!))
            .toList();
        if (items.isNotEmpty) {
          final item = items.last[0]!;
          String? attr(String key) =>
              RegExp('\\b\\w+:$key\\s*=\\s*["\x27]([^"\x27]+)["\x27]')
                  .firstMatch(item)?[1];
          if (attr('Semantic') == 'MotionPhoto' &&
              attr('Mime') == 'video/mp4' &&
              (int.tryParse(attr('Padding') ?? '0') ?? -1) == 0) {
            return int.tryParse(attr('Length') ?? '');
          }
        }
      }
    }
    offset += 2 + length;
  }
  return null;
}
