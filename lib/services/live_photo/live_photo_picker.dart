import 'dart:io';

import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'motion_photo.dart';

/// 选图时保留静态资源和配套短片，必须在图片压缩之前提取。
class PickedPhoto {
  const PickedPhoto({required this.path, required this.name, this.motionPath});
  final String path;
  final String name;
  final String? motionPath;
}

abstract final class LivePhotoPicker {
  static const channel = MethodChannel('com.fluxdo/live_photo');

  static Future<List<PickedPhoto>> pickImages() async {
    if (Platform.isIOS) {
      final items = await channel.invokeListMethod<dynamic>('pickImages');
      return [
        for (final item in items ?? [])
          PickedPhoto(
            path: item['path'] as String,
            name: item['name'] as String,
            motionPath: item['motionPath'] as String?,
          ),
      ];
    }
    final images = await ImagePicker().pickMultiImage();
    return [for (final image in images) await fromPath(image.path, image.name)];
  }

  /// 支持保留了 XMP 和尾部视频的 JPEG Motion Photo；普通图片原样返回。
  static Future<PickedPhoto> fromPath(String path, String name) async {
    final file = File(path);
    final motion = await findMotionPhoto(file);
    if (motion == null) return PickedPhoto(path: path, name: name);
    final root = await getTemporaryDirectory();
    final dir = await root.createTemp('motion_photo_');
    final still = File(p.join(dir.path, 'cover.jpg'));
    final video = File(p.join(dir.path, 'motion.mp4'));
    await file.openRead(0, motion.start).pipe(still.openWrite());
    await file.openRead(motion.start, motion.end).pipe(video.openWrite());
    return PickedPhoto(path: still.path, name: name, motionPath: video.path);
  }
}
