import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';

import '../../services/discourse/discourse_service.dart';
import '../../services/live_photo/live_photo_picker.dart';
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

/// 剪贴板或文件入口提供的初始图片，临时文件只随这一张图片转移。
typedef EditorPhotoInput = ({PickedPhotoLease lease, List<String> tempPaths});

/// 确认后的图片与原始选图租约绑定，移除、同名或压缩改名都不影响对应关系。
class EditorPhotoUpload {
  EditorPhotoUpload._(this.image, this._lease, this._inputPaths);

  final ImageUploadResult image;
  final PickedPhotoLease _lease;
  final List<String> _inputPaths;

  // 当前面板已经完成实况转码，直接复用结果，不再弹第二次确认。
  late final PreparedLivePhotoUpload? live = switch (image.motionPath) {
    null => null,
    final motion => PreparedLivePhotoUpload(
      coverPath: image.path,
      name: image.originalName,
      ownedTempPaths: image.ownedTempPaths,
      motion: PreparedMediaUpload(
        path: motion,
        name: image.originalName,
        isAudio: false,
        voice: false,
      ),
    ),
  };

  void markEnqueued() => _lease.markClaimed();

  Future<void> release() async {
    await _lease.release();
    await (live?.releaseOwnedFiles() ?? image.releaseOwnedFiles());
    for (final path in _inputPaths) {
      await _deleteFileQuietly(path);
    }
  }
}

/// 富文本和源码共用选图、确认与资源移交。只有真正入队的任务才持有临时文件。
Future<void> pickEditorPhotos(
  BuildContext context, {
  required bool Function() isCurrent,
  required void Function(List<EditorPhotoUpload> uploads) enqueue,
  Future<EditorPhotoInput> Function()? loadInitial,
  bool allowMotion = true,
  bool showGridHint = false,
}) async {
  final initial = loadInitial == null ? null : await loadInitial();
  final leases = initial == null
      ? (await LivePhotoPicker.pickImages()).map(PickedPhotoLease.new).toList()
      : [initial.lease];
  final uploads = <EditorPhotoUpload>[];
  try {
    if (leases.isEmpty || !context.mounted || !isCurrent()) return;
    final results = await confirmEditorImages(
      context,
      [for (final lease in leases) lease.photo],
      allowMotion: allowMotion,
      showGridHint: showGridHint,
      // 只追加，不随预览列表删除或重排，确保 sourceIndex 始终对应原始文件。
      onPhotosAdded: (added) => leases.addAll(added.map(PickedPhotoLease.new)),
    );
    for (final result in results) {
      uploads.add(
        EditorPhotoUpload._(
          result,
          leases[result.sourceIndex],
          result.sourceIndex == 0 && initial != null
              ? initial.tempPaths
              : const [],
        ),
      );
    }
    if (uploads.isEmpty || !context.mounted || !isCurrent()) return;
    enqueue(uploads);
  } finally {
    for (final upload in uploads) {
      if (!upload._lease.isClaimed) unawaited(upload.image.releaseOwnedFiles());
    }
    unawaited(LivePhotoPicker.releaseUnclaimed(leases));
    if (initial != null && !initial.lease.isClaimed) {
      for (final path in initial.tempPaths) {
        unawaited(_deleteFileQuietly(path));
      }
    }
  }
}

/// 一个任务负责两份资源；失败重试只发送尚未成功的部分。
class PreparedLivePhotoUpload extends PreparedMediaUpload {
  PreparedLivePhotoUpload({
    required String coverPath,
    required super.name,
    required this.motion,
    super.ownedTempPaths = const <String>[],
    this.uploadCover,
    this.ownedMotionPath,
    this.onDispose,
  }) : super(path: coverPath, isAudio: false, voice: false);

  final PreparedMediaUpload motion;
  final UploadExecutor? uploadCover;

  /// 由预处理流程新建的兼容转码短片路径，退场时幂等清理；绝不指向用户原文件。
  final String? ownedMotionPath;
  final FutureOr<void> Function()? onDispose;
  UploadResult? _cover;
  UploadResult? _video;
  bool _disposed = false;

  /// 任务退场或预处理结果未被入队时，清理本次流程产出的封面派生图、转码短片与额外资源。
  @override
  Future<void> releaseOwnedFiles() async {
    if (_disposed) return;
    _disposed = true;
    await super.releaseOwnedFiles();
    await motion.releaseOwnedFiles();
    final tempMotion = ownedMotionPath;
    if (tempMotion != null && tempMotion.isNotEmpty) {
      await _deleteFileQuietly(tempMotion);
    }
    try {
      await onDispose?.call();
    } catch (_) {}
  }

  /// [releaseOwnedFiles] 的兼容别名。
  Future<void> dispose() => releaseOwnedFiles();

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

Future<void> _deleteFileQuietly(String path) async {
  if (path.isEmpty) return;
  final file = File(path);
  final maxAttempts = Platform.isWindows ? 5 : 1;
  for (var attempt = 0; attempt < maxAttempts; attempt++) {
    try {
      if (!await file.exists()) break;
      await file.delete();
      break;
    } on FileSystemException {
      if (attempt + 1 >= maxAttempts) break;
      await Future<void>.delayed(const Duration(milliseconds: 25));
    } catch (_) {
      break;
    }
  }
}
