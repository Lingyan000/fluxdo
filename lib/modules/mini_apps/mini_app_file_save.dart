import 'dart:convert';
import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../../services/download_service.dart';
import '../../utils/share_utils.dart';
import 'mini_app_host_events.dart';

/// 官方宿主把所有导出内容标为二进制流。保留文件名和原始字节，由用户选择落点。
Future<bool> saveMiniAppFile(
  Object? payload, {
  required bool Function() isCurrent,
  required Future<Object?> Function(int offset) readChunk,
}) async {
  if (payload is! Map || payload['name'] is! String) {
    throw const FormatException('无效的小程序文件');
  }
  final name = DownloadService.sanitizeFileName(payload['name'] as String);
  // 平台通道可能用 double 表示 JavaScript 的整数字节数。
  final size = payload['size'];
  if (name == null ||
      utf8.encode(name).length > 255 ||
      RegExp(r'[\u202a-\u202e\u2066-\u2069]').hasMatch(name) ||
      (size != null && (size is! num || size <= 0 || size % 1 != 0))) {
    throw const FormatException('无效的小程序文件');
  }

  if (!isCurrent()) return false;
  // 各小程序窗口可同时导出同名文件，临时目录必须相互独立。
  final directory = await (await getTemporaryDirectory()).createTemp(
    'mini_app_save_',
  );
  try {
    final file = File(p.join(directory.path, name));
    final output = await file.open(mode: FileMode.write);
    try {
      var offset = 0;
      while (true) {
        if (!isCurrent()) return false;
        final part = await readChunk(offset);
        if (!isCurrent()) return false;
        if (part is! Map || part['offset'] != offset) {
          throw const FormatException('小程序文件分块错位');
        }
        if (part['done'] == true) {
          if (offset == 0 || (size != null && offset != size)) {
            throw const FormatException('小程序文件不完整');
          }
          break;
        }
        final data = part['base64'];
        const limit = MiniAppHostEvents.fileChunkBytes;
        if (part['done'] != false ||
            data is! String ||
            data.isEmpty ||
            data.length > (limit + 2) ~/ 3 * 4) {
          throw const FormatException('无效的小程序文件分块');
        }
        final bytes = base64Decode(data);
        if (bytes.isEmpty ||
            bytes.length > limit ||
            (size is num && offset + bytes.length > size)) {
          throw const FormatException('小程序文件分块大小异常');
        }
        await output.writeFrom(bytes);
        offset += bytes.length;
      }
    } finally {
      await output.close();
    }
    if (!isCurrent()) return false;
    final outcome = await ShareUtils.saveFileAs(
      XFile(file.path),
      allowInMemoryFallback: false,
    );
    return outcome.shared;
  } finally {
    try {
      await directory.delete(recursive: true);
    } on FileSystemException {
      // 清理失败不改变系统面板的保存结果。
    }
  }
}
