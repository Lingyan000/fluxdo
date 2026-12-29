/// 音视频改名上传公共链路：检查站点大小限制，使用 `.xz` 名称上传，
/// 再生成 `<audio>/<video>` HTML 插入正文。
///
/// 标签声明真实 MIME；HTML 使用站内短链路由，不能使用 upload://。
/// 附件路径的服务器响应可能影响 Safari，声明 source type 不改变响应头。
library;

import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../services/uploads/upload_progress.dart';

import 'package:file_picker/file_picker.dart';
import 'package:common_ui/common_ui.dart' show showInteractionDialog;
import 'package:flutter/widgets.dart';
import 'package:mime/mime.dart' show lookupMimeType;
import 'package:path_provider/path_provider.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../services/app_error_handler.dart';
import '../../services/discourse/discourse_service.dart';
import '../../services/media_transcoder/media_compressor.dart';
import '../../services/media_transcoder/media_transcoder.dart';
import '../../services/preloaded_data_service.dart';
import '../../services/uploads/media_upload_limits.dart';
import '../../l10n/s.dart';

/// 站点允许上传的扩展名 —— 从 preloaded siteSettings 的
/// `authorized_extensions`(staff 追加 `authorized_extensions_for_staff`)
/// 动态派生,与网页端 `lib/uploads.js` 的 authorizedExtensions 同口径:
/// 小写、剥空白与点、按 `|` 拆、滤掉带 `*` 的通配项。
/// 音视频沿用 `.xz` 附件上传，不走这里。
///
/// 返回 null = 不设限(任一名单含 `*`,官方 authorizesAllExtensions
/// 同款判定;或 siteSettings 未加载 —— 此时让服务端裁决,好过拿一份
/// 写死的列表两头错:站点允许的选不了、列表里有的选完照样 422)。
List<String>? attachmentAllowedExtensions() {
  final preloaded = PreloadedDataService();
  final base = preloaded.siteSettingsSync?['authorized_extensions'] as String?;
  if (base == null) return null;
  final user = preloaded.currentUserSync;
  final isStaff = user?['admin'] == true || user?['moderator'] == true;
  final staffExtra = isStaff
      ? (preloaded.siteSettingsSync?['authorized_extensions_for_staff']
            as String?)
      : null;

  if (base.contains('*') || (staffExtra?.contains('*') ?? false)) {
    return null;
  }
  final exts = {
    ..._extensionsToList(base),
    if (staffExtra != null) ..._extensionsToList(staffExtra),
  }.toList();
  return exts.isEmpty ? null : exts;
}

List<String> _extensionsToList(String raw) => raw
    .toLowerCase()
    .replaceAll(RegExp(r'[\s.]+'), '')
    .split('|')
    .where((ext) => ext.isNotEmpty && !ext.contains('*'))
    .toList();

/// `upload://<base62>.<ext>` → `/uploads/short-url/<base62>.xz` 播放路径。
String mediaShortUrlToXzPath(String shortUrl) {
  if (shortUrl.startsWith('upload://')) {
    final token = shortUrl.substring('upload://'.length);
    final dot = token.lastIndexOf('.');
    final stem = dot > 0 ? token.substring(0, dot) : token;
    return '/uploads/short-url/$stem.xz';
  }
  // 兜底:服务端未返回短链(直返 url)时仅换扩展
  final dot = shortUrl.lastIndexOf('.');
  return dot > 0 ? '${shortUrl.substring(0, dot)}.xz' : shortUrl;
}

/// 生成插入 raw 的媒体 HTML 标签。[voice] = 语音消息(包 `[wrap=voice]`
/// 壳,本 app 渲染语音条,网页端无样式影响)。
String buildMediaTag({
  required bool isAudio,
  required String srcPath,
  required String mime,
  bool voice = false,
}) {
  if (isAudio) {
    final tag =
        '<audio controls>\n  <source src="$srcPath" type="$mime">\n</audio>';
    return voice ? '[wrap=voice]\n$tag\n[/wrap]' : tag;
  }
  return '<video width="640" height="360" controls>\n'
      '  <source src="$srcPath" type="$mime">\n'
      '</video>';
}

/// 准备与上传分离，失败重试只重传处理后的文件，不重新压缩。
class PreparedMediaUpload {
  const PreparedMediaUpload({
    required this.path,
    required this.name,
    required this.isAudio,
    required this.voice,
    this.ownedTempPaths = const <String>[],
  });
  final String path;
  final String name;
  final bool isAudio;
  final bool voice;

  /// 本次准备阶段新生成的派生临时文件路径（不含用户原始文件）。
  final List<String> ownedTempPaths;

  /// 幂等清理本次准备阶段拥有的临时文件（忽略不存在的文件，绝不删用户原件）。
  Future<void> releaseOwnedFiles() async {
    for (final tempPath in ownedTempPaths) {
      await _deleteOwnedTempFile(tempPath);
    }
  }

  Future<UploadResult> execute(
    CancelToken cancelToken,
    UploadProgressCallback onProgress,
  ) => DiscourseService().uploadMediaAsXz(
    path,
    cancelToken: cancelToken,
    onProgress: onProgress,
  );

  String markdown(UploadResult result) => buildMediaTag(
    isAudio: isAudio,
    voice: voice,
    srcPath: mediaShortUrlToXzPath(result.shortUrl),
    mime: lookupMimeType(path) ?? (isAudio ? 'audio/mpeg' : 'video/mp4'),
  );
}

Future<void> _deleteOwnedTempFile(String tempPath) async {
  if (tempPath.isEmpty) return;
  try {
    final file = File(tempPath);
    if (await file.exists()) {
      await file.delete();
    }
  } catch (_) {}
}

typedef MediaCompressHandler =
    Future<String?> Function(
      BuildContext context, {
      required String path,
      required bool isAudio,
      required int maxBytes,
      bool voice,
    });

Future<PreparedMediaUpload?> prepareMediaUpload(
  BuildContext context, {
  required String path,
  required String name,
  required bool isAudio,
  bool voice = false,
}) => _prepareMediaUploadImpl(
  context,
  path: path,
  name: name,
  isAudio: isAudio,
  voice: voice,
  loadMaxBytes: MediaUploadLimits.load,
  compressMedia: compressMediaWithDialog,
);

@visibleForTesting
Future<PreparedMediaUpload?> prepareMediaUploadForTest(
  BuildContext context, {
  required String path,
  required String name,
  required bool isAudio,
  bool voice = false,
  required Future<int?> Function() loadMaxBytes,
  required MediaCompressHandler compressMedia,
}) => _prepareMediaUploadImpl(
  context,
  path: path,
  name: name,
  isAudio: isAudio,
  voice: voice,
  loadMaxBytes: loadMaxBytes,
  compressMedia: compressMedia,
);

Future<PreparedMediaUpload?> _prepareMediaUploadImpl(
  BuildContext context, {
  required String path,
  required String name,
  required bool isAudio,
  required bool voice,
  required Future<int?> Function() loadMaxBytes,
  required MediaCompressHandler compressMedia,
}) async {
  final size = await File(path).length();
  final maxBytes = await loadMaxBytes();
  if (!context.mounted) return null;
  var preparedPath = path;
  var ownedTempPaths = const <String>[];
  if (maxBytes != null && size >= maxBytes) {
    final compressed = await compressMedia(
      context,
      path: path,
      isAudio: isAudio,
      voice: voice,
      maxBytes: maxBytes,
    );
    if (compressed == null) return null;
    final isOwnedTemp = compressed != path;
    if (!context.mounted) {
      if (isOwnedTemp) {
        await _deleteOwnedTempFile(compressed);
      }
      return null;
    }
    preparedPath = compressed;
    if (isOwnedTemp) {
      ownedTempPaths = <String>[compressed];
    }
  }
  return PreparedMediaUpload(
    path: preparedPath,
    name: name,
    isAudio: isAudio,
    voice: voice,
    ownedTempPaths: ownedTempPaths,
  );
}

/// 已有本地媒体文件 → 上传 → 标签文本。失败弹 SnackBar 并返回 null
/// (站点大小超限的提示文案来自 [uploadMediaAsXz] 的异常信息)。
Future<String?> uploadMediaFileAsTag(
  BuildContext context, {
  required String path,
  required String name,
  required bool isAudio,
  bool voice = false,
}) async {
  String? ownedCompressedPath;
  try {
    var uploadPath = path;
    var uploadName = name;
    // 超站点上限先压缩(原生转码,进度对话框可取消);压缩产物换用
    // 新文件名算 MIME(m4a/mp4)。取消/失败返回 null(已提示)。
    final size = await File(path).length();
    final maxBytes = await MediaUploadLimits.load();
    if (maxBytes != null && size >= maxBytes) {
      if (!context.mounted) return null;
      final compressed = await compressMediaWithDialog(
        context,
        path: path,
        isAudio: isAudio,
        maxBytes: maxBytes,
        voice: voice,
      );
      if (compressed == null) return null;
      if (compressed != path) {
        ownedCompressedPath = compressed;
      }
      uploadPath = compressed;
      uploadName = compressed.split(Platform.pathSeparator).last;
    }
    final mime =
        lookupMimeType(uploadName) ?? (isAudio ? 'audio/mpeg' : 'video/mp4');
    final result = await DiscourseService().uploadMediaAsXz(uploadPath);
    return buildMediaTag(
      isAudio: isAudio,
      srcPath: mediaShortUrlToXzPath(result.shortUrl),
      mime: mime,
      voice: voice,
    );
  } catch (e, s) {
    if (context.mounted) {
      final msg = e is Exception
          ? e.toString().replaceFirst('Exception: ', '')
          : '媒体上传失败';
      FluxMessenger.maybeOf(context)
          ?.show(FluxMessage(content: Text(msg)));
    } else {
      AppErrorHandler.handleUnexpected(e, s);
    }
    return null;
  } finally {
    if (ownedCompressedPath != null) {
      await _deleteOwnedTempFile(ownedCompressedPath);
    }
  }
}

/// 选择音/视频文件并上传,返回标签文本;取消/失败返回 null。
Future<String?> pickAndUploadMediaTag(
  BuildContext context, {
  required bool isAudio,
}) async {
  final file = await FilePicker.pickFile(
    type: isAudio ? FileType.audio : FileType.video,
  );
  final path = file?.path;
  if (file == null || path == null || !context.mounted) return null;
  return uploadMediaFileAsTag(
    context,
    path: path,
    name: file.name,
    isAudio: isAudio,
  );
}

/// 超限媒体压缩(模态进度对话框,可取消)。返回压缩后文件路径;
/// null = 取消 / 失败 / 平台不支持(失败已 SnackBar 提示)。
Future<String?> compressMediaWithDialog(
  BuildContext context, {
  required String path,
  required bool isAudio,
  required int maxBytes,
  bool voice = false,
  bool forceCompatible = false,
}) async {
  final transcoder = MediaTranscoder.forCurrentPlatform();
  if (transcoder == null) {
    FluxMessenger.maybeOf(context)?.show(
      FluxMessage(
        content: Text(
          '当前平台不支持压缩，请压到 ${(maxBytes / 1048576).toStringAsFixed(1)} MiB 内再上传',
        ),
      ),
    );
    return null;
  }
  var mode = MediaCompressionMode.compatible;
  if (!isAudio && !forceCompatible) {
    final selected = await showInteractionDialog<MediaCompressionMode>(
      context: context,
      builder: (dialogContext) => FluxChoiceDialog(
        title: Text(dialogContext.l10n.mediaPlayer_compressionMode),
        children: [
          for (final option in MediaCompressionMode.values)
            FluxDialogOption(
              onPressed: () => Navigator.pop(dialogContext, option),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(switch (option) {
                      MediaCompressionMode.compatible =>
                        dialogContext.l10n.mediaPlayer_compressionCompatible,
                      MediaCompressionMode.screen =>
                        dialogContext.l10n.mediaPlayer_compressionScreen,
                      MediaCompressionMode.efficient =>
                        dialogContext.l10n.mediaPlayer_compressionEfficient,
                    }),
                    Text(switch (option) {
                      MediaCompressionMode.compatible =>
                        dialogContext
                            .l10n
                            .mediaPlayer_compressionCompatibleHint,
                      MediaCompressionMode.screen =>
                        dialogContext.l10n.mediaPlayer_compressionScreenHint,
                      MediaCompressionMode.efficient =>
                        dialogContext.l10n.mediaPlayer_compressionEfficientHint,
                    }, style: FluxTheme.of(dialogContext).textTheme.bodySmall),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
    if (selected == null || !context.mounted) return null;
    mode = selected;
  }
  final tempDir = await getTemporaryDirectory();
  if (!context.mounted) return null;

  final cancellation = MediaCompressionCancellation();
  final status = ValueNotifier<String>('准备压缩…');
  final resultFuture = compressMediaToFit(
    transcoder,
    path,
    isAudio: isAudio,
    outputDir: tempDir.path,
    maxBytes: maxBytes,
    voice: voice,
    mode: mode,
    forceTranscode: forceCompatible,
    cancellation: cancellation,
    onStatus: (s) => status.value = s,
  );

  final result = await showInteractionDialog<CompressResult>(
    context: context,
    barrierDismissible: false,
    builder: (dialogCtx) => _CompressProgressDialog(
      transcoder: transcoder,
      cancellation: cancellation,
      status: status,
      resultFuture: resultFuture,
    ),
  );
  // 意外关闭时等待任务结束后再释放状态，避免迟到进度写入已销毁 notifier。
  final r = result ?? await resultFuture;
  status.dispose();
  if (r.isOk) return r.path;
  if (!r.cancelled && r.error != null && context.mounted) {
    FluxMessenger.maybeOf(context)
        ?.show(FluxMessage(content: Text(r.error!)));
  }
  return null;
}

@visibleForTesting
Widget buildCompressProgressDialogForTest({
  required MediaTranscoder transcoder,
  required MediaCompressionCancellation cancellation,
  required ValueNotifier<String> status,
  required Future<CompressResult> resultFuture,
}) => _CompressProgressDialog(
  transcoder: transcoder,
  cancellation: cancellation,
  status: status,
  resultFuture: resultFuture,
);

class _CompressProgressDialog extends StatefulWidget {
  const _CompressProgressDialog({
    required this.transcoder,
    required this.cancellation,
    required this.status,
    required this.resultFuture,
  });

  final MediaTranscoder transcoder;
  final MediaCompressionCancellation cancellation;
  final ValueNotifier<String> status;
  final Future<CompressResult> resultFuture;

  @override
  State<_CompressProgressDialog> createState() =>
      _CompressProgressDialogState();
}

class _CompressProgressDialogState extends State<_CompressProgressDialog> {
  Timer? _timer;
  double _progress = 0;
  bool _completed = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(milliseconds: 300), (_) async {
      try {
        final p = await widget.transcoder.progress(
          taskId: widget.cancellation.taskId,
        );
        if (mounted) setState(() => _progress = p);
      } catch (_) {
        // 进度查询失败不应中断实际转码任务。
      }
    });
    widget.resultFuture.then((r) {
      _completed = true;
      if (mounted) Navigator.of(context).pop(r);
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    widget.cancellation.cancel();
    if (!_completed) {
      unawaited(
        widget.transcoder
            .cancel(taskId: widget.cancellation.taskId)
            .catchError((_) {}),
      );
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FluxAlertDialog(
      title: const Text('压缩媒体'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ValueListenableBuilder<String>(
            valueListenable: widget.status,
            builder: (_, s, _) => Align(
              alignment: Alignment.centerLeft,
              child: Text(s, style: FluxTheme.of(context).textTheme.bodySmall),
            ),
          ),
          const SizedBox(height: 12),
          FluxLinearProgress(
            value: _progress <= 0 ? null : _progress.clamp(0.0, 1.0),
          ),
        ],
      ),
      actions: [
        FluxButton(
          variant: FluxButtonVariant.plain,
          onPressed: () async {
            widget.cancellation.cancel();
            try {
              await widget.transcoder.cancel(
                taskId: widget.cancellation.taskId,
              );
            } catch (_) {}
          },
          child: const Text('取消'),
        ),
      ],
    );
  }
}
