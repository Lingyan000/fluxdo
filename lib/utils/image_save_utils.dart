import 'dart:io';

import 'package:cross_file/cross_file.dart';
import 'package:flutter/foundation.dart';
import 'package:gal/gal.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../l10n/s.dart';
import '../services/toast_service.dart';
import 'platform_utils.dart';
import 'share_utils.dart';

/// 「把这张图交给用户」的统一出口。
///
/// 平台分工：
/// - 移动端 → 系统相册（gal）；
/// - 桌面端 → 另存为对话框存成文件。桌面用户对「保存图片」的预期是自己选
///   目录而不是塞进系统图片库；更关键的是 **gal 没有 Linux 实现**（pubspec
///   只声明 android/ios/macos/windows），在 Linux 上调用会抛
///   `MissingPluginException`，走文件对话框才能五端齐活。
///
/// 提示文案由本类统一给出（成功/失败/权限），各入口只需要拿返回值更新自己的
/// loading 状态，避免同一个动作在不同页面弹出不同措辞。
abstract final class ImageSaveUtils {
  /// 当前平台「保存图片」的动作文案：桌面「保存图片」/ 移动「保存到相册」。
  static String get actionLabel => PlatformUtils.isDesktop
      ? S.current.share_saveImageToFile
      : S.current.share_saveToGallery;

  /// 保存图片字节。返回是否成功落地（用户取消 = false，且不弹任何提示）。
  ///
  /// [fileName] 需带扩展名，如 `foo.png`；为空时用时间戳兜底。
  /// [galleryPosition] 在相册写入完成时读取，用户已经翻页才标注原图序号。
  static Future<bool> saveBytes(
    Uint8List bytes, {
    required String fileName,
    int? Function()? galleryPosition,
  }) async {
    if (bytes.isEmpty) {
      ToastService.showError(S.current.image_fetchFailed);
      return false;
    }
    final safeName = _resolveFileName(fileName, bytes);
    return PlatformUtils.isDesktop
        ? _saveAsFile(bytes, safeName)
        : _saveToGallery(bytes, safeName, galleryPosition);
  }

  /// 桌面：写临时文件再走另存为对话框（失败提示由 ShareUtils 给出）。
  static Future<bool> _saveAsFile(Uint8List bytes, String fileName) async {
    try {
      final tempDir = await getTemporaryDirectory();
      final file = File(p.join(tempDir.path, fileName));
      await file.writeAsBytes(bytes);
      final ext = p.extension(fileName).replaceFirst('.', '');
      final outcome = await ShareUtils.saveFile(
        XFile(file.path, mimeType: ShareUtils.imageMimeType(ext)),
      );
      if (outcome.shared) ToastService.showSuccess(S.current.share_fileSaved);
      return outcome.shared;
    } catch (e) {
      debugPrint('[ImageSaveUtils] saveAsFile failed: $e');
      ToastService.showError(S.current.share_saveFailed);
      return false;
    }
  }

  /// 移动端：存进系统相册。
  static Future<bool> _saveToGallery(
    Uint8List bytes,
    String fileName,
    int? Function()? galleryPosition,
  ) async {
    Directory? stagingDir;
    try {
      if (!await Gal.hasPermission() && !await Gal.requestPermission()) {
        ToastService.showInfo(S.current.imageViewer_grantPermission);
        return false;
      }
      if (defaultTargetPlatform == TargetPlatform.android) {
        // Android 的 bytes 接口依赖 Commons Imaging 猜格式，无法识别
        // 部分动图的实际容器（如 .gif URL 返回 AVIF）。文件接口直接复制
        // 原始数据，使用按内容确定的后缀，保留全部动画帧。
        final tempDir = await getTemporaryDirectory();
        stagingDir = await tempDir.createTemp('fluxdo_image_save_');
        final file = File(p.join(stagingDir.path, fileName));
        await file.writeAsBytes(bytes);
        await Gal.putImage(file.path);
      } else {
        await Gal.putImageBytes(bytes, name: fileName);
      }
      final position = galleryPosition?.call();
      ToastService.showSuccess(
        position == null
            ? S.current.share_imageSaved
            : S.current.imageViewer_gallerySaved(position),
      );
      return true;
    } on GalException catch (e) {
      debugPrint('[ImageSaveUtils] GalException: ${e.type.message}');
      ToastService.showError(S.current.imageViewer_saveFailed(e.type.message));
      return false;
    } catch (e) {
      debugPrint('[ImageSaveUtils] saveToGallery failed: $e');
      final position = galleryPosition?.call();
      ToastService.showError(
        position == null
            ? S.current.share_saveFailed
            : S.current.imageViewer_gallerySaveFailed(position),
      );
      return false;
    } finally {
      try {
        await stagingDir?.delete(recursive: true);
      } catch (e) {
        debugPrint('[ImageSaveUtils] staging cleanup failed: $e');
      }
    }
  }

  /// 后缀优先按文件头确定，避免 URL 后缀或内存图片的默认 PNG 名称失真。
  static String _resolveFileName(String fileName, Uint8List bytes) {
    final base =
        ShareUtils.safeFileBaseName(fileName) ??
        'fluxdo_${DateTime.now().millisecondsSinceEpoch}';
    final ext =
        _imageExtension(bytes) ??
        p.extension(fileName).replaceFirst('.', '').toLowerCase();
    return ext.isEmpty ? '$base.png' : '$base.$ext';
  }

  static String? _imageExtension(Uint8List bytes) {
    // mime 的文件头表未覆盖 AVIF；同时识别静态 avif 和序列 avis brand。
    if (bytes.length >= 12 &&
        String.fromCharCodes(bytes.sublist(4, 8)) == 'ftyp') {
      final brand = String.fromCharCodes(bytes.sublist(8, 12));
      if (brand == 'avif' || brand == 'avis') return 'avif';
    }
    return switch (lookupMimeType('', headerBytes: bytes)) {
      'image/gif' => 'gif',
      'image/jpeg' => 'jpg',
      'image/png' => 'png',
      'image/webp' => 'webp',
      'image/heic' => 'heic',
      'image/tiff' => 'tiff',
      _ => null,
    };
  }
}
