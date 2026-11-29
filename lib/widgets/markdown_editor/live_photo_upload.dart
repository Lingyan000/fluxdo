import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:material_ui/material_ui.dart';

import '../../services/discourse/discourse_service.dart';
import '../../services/uploads/media_upload_limits.dart';
import '../content/discourse_html_content/image_utils.dart';
import 'image_upload_dialog.dart';
import 'media_upload_helper.dart';
import 'uploads/task_controller.dart';

/// HTML 媒体属性不能直接使用 upload://，短链兜底保留上传后的扩展名。
String _livePhotoShortUrlToPath(String shortUrl) =>
    shortUrl.startsWith('upload://')
    ? '/uploads/short-url/${shortUrl.substring('upload://'.length)}'
    : shortUrl;

String buildLivePhotoTag({required String poster, required String video}) {
  const escape = HtmlEscape(HtmlEscapeMode.attribute);
  poster = escape.convert(_livePhotoShortUrlToPath(poster));
  video = escape.convert(_livePhotoShortUrlToPath(video));
  return '[wrap=live-photo]\n'
      '<video controls playsinline preload="none" poster="$poster">\n'
      '  <source src="$video" type="video/mp4">\n'
      '</video>\n'
      '[/wrap]';
}

/// 一个任务负责两份资源；失败重试只发送尚未成功的部分。
class PreparedLivePhotoUpload extends PreparedMediaUpload {
  PreparedLivePhotoUpload({
    required String coverPath,
    required super.name,
    required this.motion,
    this.uploadCover,
  }) : super(path: coverPath, isAudio: false, voice: false);

  final PreparedMediaUpload motion;
  final UploadExecutor? uploadCover;
  UploadResult? _cover;
  UploadResult? _video;

  @override
  Future<UploadResult> execute(
    CancelToken cancelToken,
    UploadProgressCallback onProgress,
  ) async {
    checkUploadCancelled(cancelToken);
    _cover ??=
        await (uploadCover?.call(cancelToken, onProgress) ??
            DiscourseService().uploadImage(
              path,
              cancelToken: cancelToken,
              onProgress: onProgress,
            ));
    checkUploadCancelled(cancelToken);
    _video ??= await motion.execute(cancelToken, onProgress);
    checkUploadCancelled(cancelToken);
    for (final result in [_cover!, _video!]) {
      if (result.url != null) {
        DiscourseImageUtils.seedUploadUrl(result.shortUrl, result.url!);
      }
    }
    return _video!;
  }

  @override
  String markdown(UploadResult result) {
    final cover = _cover!;
    final url = cover.url;
    // 普通 img 的 upload:// 会由 Discourse 替换成真实图片 URL，
    // video.poster 不会参与替换，因此直接使用上传响应中的图片地址。
    return buildLivePhotoTag(
      poster: url != null && url.isNotEmpty
          ? ResolvedUploadUrl(url: url).mediaUrl()
          : cover.shortUrl,
      video: result.shortUrl,
    );
  }
}

Future<PreparedLivePhotoUpload?> prepareLivePhotoUpload(
  BuildContext context,
  ImageUploadResult image,
) async {
  final motionPath = image.motionPath!;
  final size = await File(motionPath).length();
  final maxBytes = await MediaUploadLimits.load();
  if (!context.mounted) return null;
  // Live 短片需要兼容编码；普通视频继续按原有体积条件决定是否压缩。
  final preparedPath = await compressMediaWithDialog(
    context,
    path: motionPath,
    isAudio: false,
    maxBytes: maxBytes ?? size * 2,
    forceCompatible: true,
  );
  if (preparedPath == null || !context.mounted) return null;
  return PreparedLivePhotoUpload(
    coverPath: image.path,
    name: image.originalName,
    motion: PreparedMediaUpload(
      path: preparedPath,
      name: image.originalName,
      isAudio: false,
      voice: false,
    ),
  );
}
