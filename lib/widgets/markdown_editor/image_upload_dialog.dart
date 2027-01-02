import 'package:common_ui/common_ui.dart';

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:app_icons/app_icons.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/live_photo/live_photo_picker.dart';
import '../../services/media_transcoder/media_compressor.dart';
import '../../services/media_transcoder/media_transcoder.dart';
import '../../services/toast_service.dart';
import '../../services/uploads/media_upload_limits.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/platform_utils.dart';
import '../common/app_bottom_sheet.dart';
import '../media_player/live_photo.dart';
import 'image_compression_strategy.dart';
import 'app_image_editor.dart';
import '../../../../../l10n/s.dart';

/// 本地预览图片的比例自适应下采样模式。
enum AdaptiveImageDownsampleMode {
  /// 面向 `BoxFit.cover` 容器：按 `scale = max(targetWidth / srcW, targetHeight / srcH)`
  /// 等比下采样，仅当 `0 < scale < 1.0` 时缩小，确保裁切可见区像素不缩水。
  cover,

  /// 面向 `BoxFit.contain` 固定框：按 `scale = min(targetWidth / srcW, targetHeight / srcH)`
  /// 等比下采样，仅当 `0 < scale < 1.0` 时同时约束宽高，防止超高/超宽图过解码。
  contain,
}

/// 面向本地文件预览的比例自适应下采样 [ImageProvider]。
///
/// 通过引擎 [ImageDecoderCallback] 的 `getTargetSize` 回调读取源图固有宽高，
/// 按 [mode] 计算不失真、不过解码的目标解码尺寸，并在前置阶段异常时兜底释放 `buffer`。
@immutable
class AdaptiveFileImage extends ImageProvider<AdaptiveFileImage> {
  const AdaptiveFileImage(
    this.file, {
    required this.targetWidth,
    required this.targetHeight,
    required this.mode,
    this.scale = 1.0,
  }) : assert(targetWidth > 0 && targetHeight > 0);

  final File file;
  final int targetWidth;
  final int targetHeight;
  final AdaptiveImageDownsampleMode mode;
  final double scale;

  /// 根据源图固有宽高与 [mode] 计算目标解码尺寸；无需下采样时返回空的 [ui.TargetImageSize]。
  @visibleForTesting
  ui.TargetImageSize computeTargetSize(int srcWidth, int srcHeight) {
    if (srcWidth <= 0 || srcHeight <= 0) {
      return const ui.TargetImageSize();
    }
    final widthRatio = targetWidth / srcWidth;
    final heightRatio = targetHeight / srcHeight;
    final downsampleScale = switch (mode) {
      AdaptiveImageDownsampleMode.cover => math.max(widthRatio, heightRatio),
      AdaptiveImageDownsampleMode.contain => math.min(widthRatio, heightRatio),
    };
    if (downsampleScale <= 0 || downsampleScale >= 1.0) {
      return const ui.TargetImageSize();
    }
    final decodedWidth = (srcWidth * downsampleScale).round().clamp(
      1,
      srcWidth,
    );
    final decodedHeight = (srcHeight * downsampleScale).round().clamp(
      1,
      srcHeight,
    );
    return ui.TargetImageSize(width: decodedWidth, height: decodedHeight);
  }

  @override
  Future<AdaptiveFileImage> obtainKey(ImageConfiguration configuration) {
    return SynchronousFuture<AdaptiveFileImage>(this);
  }

  @override
  ImageStreamCompleter loadImage(
    AdaptiveFileImage key,
    ImageDecoderCallback decode,
  ) {
    final completer = MultiFrameImageStreamCompleter(
      codec: _loadAsync(key, decode),
      scale: key.scale,
      debugLabel:
          '${key.file.path} - Adaptive(${key.mode.name}:${key.targetWidth}×${key.targetHeight})',
      informationCollector: () => <DiagnosticsNode>[
        ErrorDescription('Path: ${file.path}'),
      ],
    );
    completer.addEphemeralErrorListener((_, _) {
      scheduleMicrotask(() {
        PaintingBinding.instance.imageCache.evict(key);
      });
    });
    return completer;
  }

  Future<ui.Codec> _loadAsync(
    AdaptiveFileImage key,
    ImageDecoderCallback decode,
  ) async {
    assert(key == this);
    final lengthInBytes = await file.length();
    if (lengthInBytes == 0) {
      PaintingBinding.instance.imageCache.evict(key);
      throw StateError('$file is empty and cannot be loaded as an image.');
    }
    final buffer = file.runtimeType == File
        ? await ui.ImmutableBuffer.fromFilePath(file.path)
        : await ui.ImmutableBuffer.fromUint8List(await file.readAsBytes());
    var bufferOwnedByDecode = false;
    try {
      return await decode(
        buffer,
        getTargetSize: (srcWidth, srcHeight) {
          bufferOwnedByDecode = true;
          return computeTargetSize(srcWidth, srcHeight);
        },
      );
    } catch (_) {
      var alreadyDisposed = false;
      assert(() {
        alreadyDisposed = buffer.debugDisposed;
        return true;
      }());
      if (!bufferOwnedByDecode && !alreadyDisposed) {
        buffer.dispose();
      }
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other.runtimeType != runtimeType) return false;
    return other is AdaptiveFileImage &&
        other.file.path == file.path &&
        other.targetWidth == targetWidth &&
        other.targetHeight == targetHeight &&
        other.mode == mode &&
        other.scale == scale;
  }

  @override
  int get hashCode =>
      Object.hash(file.path, targetWidth, targetHeight, mode, scale);

  @override
  String toString() =>
      'AdaptiveFileImage("${file.path}", mode: ${mode.name}, target: ${targetWidth}x$targetHeight, scale: ${scale.toStringAsFixed(1)})';
}

/// 回车 = 按当前设置直接上传(桌面端一键确认;移动端软键盘回车不经这条
/// 路径,不受影响)。
///
/// [onSubmit] 为 null(处理中)时不响应,避免重复提交。
///
/// 用 Focus.onKeyEvent 而不是 CallbackShortcuts:后者包住整个弹框时,
/// Tab 把焦点移到「取消」等按钮上后回车仍会被截走触发上传 —— 这里只在
/// 焦点还停留在弹框级节点(没 Tab 到任何按钮)时才吃回车,焦点在按钮上
/// 时放行给按钮自己的激活动作。
Widget _enterToSubmit({
  required VoidCallback? onSubmit,
  required Widget child,
}) {
  return Focus(
    // autofocus:弹框刚出来焦点还没落到任何按钮上,不抢焦点就收不到按键
    autofocus: true,
    onKeyEvent: (node, event) {
      if (onSubmit == null) return KeyEventResult.ignored;
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      final key = event.logicalKey;
      if (key != LogicalKeyboardKey.enter &&
          key != LogicalKeyboardKey.numpadEnter) {
        return KeyEventResult.ignored;
      }
      // 焦点已在按钮等子节点上 → 回车属于那个控件,不做一键上传
      if (FocusManager.instance.primaryFocus != node) {
        return KeyEventResult.ignored;
      }
      onSubmit();
      return KeyEventResult.handled;
    },
    child: child,
  );
}

int _nextDialogTempSeq = 0;

Future<void> _deleteTempPathsQuietly(Iterable<String> paths) async {
  for (final path in paths) {
    if (path.isEmpty) continue;
    final file = File(path);
    final maxAttempts = Platform.isWindows ? 5 : 1;
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      try {
        if (!await file.exists()) break;
        await file.delete();
        break;
      } on FileSystemException {
        // Windows 缩略图解码可能短时占用文件句柄，做有限次退避重试后释放。
        if (attempt + 1 >= maxAttempts) break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      } catch (_) {
        break;
      }
    }
  }
}

/// 写入派生临时文件；若写入部分字节后抛错，立即清理残件再向上抛出。
Future<void> _writeOwnedTempBytes(
  String path,
  Uint8List bytes, {
  Future<void> Function(String path, Uint8List bytes)? writer,
}) async {
  try {
    if (writer != null) {
      await writer(path, bytes);
    } else {
      await File(path).writeAsBytes(bytes);
    }
  } catch (_) {
    await _deleteTempPathsQuietly(<String>[path]);
    rethrow;
  }
}

/// 图片上传确认弹框结果
class ImageUploadResult {
  /// 处理后的图片路径
  final String path;

  /// 原始文件名
  final String originalName;

  /// 选择静态上传、编辑或打码后为空，不携带原视频。
  final String? motionPath;

  /// 对应的输入来源索引（多图确认框用于精准关联原租约，避免同名照片串单）。
  final int sourceIndex;

  /// 本次确认框内打码、编辑或压缩新创建的派生临时文件路径（绝不含用户原始照片路径）。
  final List<String> ownedTempPaths;

  ImageUploadResult({
    required this.path,
    required this.originalName,
    this.motionPath,
    this.sourceIndex = 0,
    List<String> ownedTempPaths = const <String>[],
  }) : ownedTempPaths = List.unmodifiable(ownedTempPaths);

  /// 幂等清理本次确认流程派生的临时文件（绝不删除用户原文件）。
  Future<void> releaseOwnedFiles() => _deleteTempPathsQuietly(ownedTempPaths);
}

/// 图片上传确认弹框
class ImageUploadDialog extends StatefulWidget {
  final String imagePath;
  final String? imageName;
  final String? motionPath;
  final bool allowMotion;
  @visibleForTesting
  final Future<Uint8List?> Function(BuildContext context, Uint8List bytes)?
  debugEditImage;
  @visibleForTesting
  final Future<String> Function(String sourcePath, int quality)? debugCompress;
  @visibleForTesting
  final Future<void> Function(String path, Uint8List bytes)? debugWriteTempFile;

  const ImageUploadDialog({
    super.key,
    required this.imagePath,
    this.imageName,
    this.motionPath,
    this.allowMotion = true,
    this.debugEditImage,
    this.debugCompress,
    this.debugWriteTempFile,
  });

  @override
  State<ImageUploadDialog> createState() => _ImageUploadDialogState();
}

class _ImageUploadDialogState extends State<ImageUploadDialog> {
  static const _qualityPreferenceKey = 'markdown_editor.image_upload_quality';

  late String _currentImagePath;
  late ImageCompressionStrategy _compressionStrategy;
  final Set<String> _ownedTempPaths = {};
  int _quality = 85;
  int? _originalSize;
  int? _estimatedSize;
  bool _isProcessing = false;
  bool _uploadAsLive = true;
  bool _submitted = false;
  bool _disposed = false;

  bool get _canUploadLive =>
      widget.motionPath != null &&
      widget.allowMotion &&
      _currentImagePath == widget.imagePath;

  bool get _hasMotion => _canUploadLive && _uploadAsLive;

  @override
  void initState() {
    super.initState();
    _currentImagePath = widget.imagePath;
    _compressionStrategy = ImageCompressionStrategyFactory.fromPath(
      widget.imagePath,
    );
    _restoreQualityPreference();
  }

  @override
  void dispose() {
    _disposed = true;
    if (!_submitted && _ownedTempPaths.isNotEmpty) {
      final stale = _ownedTempPaths.toList();
      _ownedTempPaths.clear();
      unawaited(_deleteTempPathsQuietly(stale));
    }
    super.dispose();
  }

  void _replaceDerivedPath(String newPath) {
    final previous = _currentImagePath;
    _ownedTempPaths.add(newPath);
    if (previous != newPath &&
        previous != widget.imagePath &&
        _ownedTempPaths.remove(previous)) {
      unawaited(_deleteTempPathsQuietly([previous]));
    }
  }

  Future<void> _restoreQualityPreference() async {
    final prefs = await SharedPreferences.getInstance();
    final savedQuality = prefs.getInt(_qualityPreferenceKey);
    if (!mounted) return;
    if (savedQuality != null) {
      setState(() {
        _quality = savedQuality.clamp(10, 100).toInt();
      });
    }
    await _loadImageInfo();
  }

  Future<void> _saveQualityPreference(int quality) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_qualityPreferenceKey, quality);
  }

  Future<void> _loadImageInfo() async {
    final file = File(_currentImagePath);
    if (await file.exists()) {
      final size = await file.length();
      final estimatedSize = _compressionStrategy.estimateCompressedSize(
        size,
        _quality,
      );
      if (!mounted) return;
      setState(() {
        _originalSize = size;
        _estimatedSize = estimatedSize;
      });
    }
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  Future<void> _editImage() async {
    if (!_compressionStrategy.canEdit) {
      ToastService.showError(
        S.current.imageUpload_editNotSupported(
          _compressionStrategy.displayName,
        ),
      );
      return;
    }

    final bytes = await File(_currentImagePath).readAsBytes();
    if (!mounted) return;
    final result = await (widget.debugEditImage != null
        ? widget.debugEditImage!(context, bytes)
        : showAppImageEditor(
            context,
            bytes: bytes,
            outputFormat: _editorOutputFormat,
          ));

    if (result != null && mounted) {
      // 保存编辑后的图片到临时文件
      final tempDir = await getTemporaryDirectory();
      final seq = ++_nextDialogTempSeq;
      final editedPath = p.join(
        tempDir.path,
        'edited_${DateTime.now().microsecondsSinceEpoch}_$seq.$_editorExtension',
      );
      try {
        await _writeOwnedTempBytes(
          editedPath,
          result,
          writer: widget.debugWriteTempFile,
        );
      } catch (e) {
        if (mounted) {
          ToastService.showError(
            S.current.imageUpload_processFailed(e.toString()),
          );
        }
        return;
      }
      if (!mounted || _disposed) {
        unawaited(_deleteTempPathsQuietly([editedPath]));
        return;
      }

      _replaceDerivedPath(editedPath);
      setState(() {
        _currentImagePath = editedPath;
        _compressionStrategy = ImageCompressionStrategyFactory.fromPath(
          editedPath,
        );
      });
      await _loadImageInfo();
    }
  }

  PhotoOutput get _editorOutputFormat {
    if (p.extension(_currentImagePath).toLowerCase() == '.png') {
      return PhotoOutput.png;
    }
    return PhotoOutput.jpg;
  }

  String get _editorExtension =>
      _editorOutputFormat == PhotoOutput.png ? 'png' : 'jpg';

  Future<String> _compressImage() async {
    if (widget.debugCompress != null) {
      return widget.debugCompress!(_currentImagePath, _quality);
    }
    return _compressionStrategy.compress(_currentImagePath, _quality);
  }

  Future<void> _submit() async {
    setState(() => _isProcessing = true);

    String? newlyCompressedPath;
    try {
      await _saveQualityPreference(_quality);
      final sourceBeforeCompress = _currentImagePath;
      final keepMotion = _hasMotion;
      final submitPath = await _compressImage();
      if (submitPath != sourceBeforeCompress &&
          submitPath != widget.imagePath) {
        newlyCompressedPath = submitPath;
      }

      if (!mounted || _disposed) {
        if (newlyCompressedPath != null) {
          unawaited(_deleteTempPathsQuietly([newlyCompressedPath]));
        }
        return;
      }

      if (newlyCompressedPath != null) {
        _replaceDerivedPath(newlyCompressedPath);
      }
      final handedOff = _ownedTempPaths.toList();
      _ownedTempPaths.clear();
      _submitted = true;

      Navigator.of(context).pop(
        ImageUploadResult(
          path: submitPath,
          originalName: widget.imageName ?? p.basename(widget.imagePath),
          motionPath: keepMotion ? widget.motionPath : null,
          sourceIndex: 0,
          ownedTempPaths: handedOff,
        ),
      );
    } catch (e) {
      if (newlyCompressedPath != null) {
        _ownedTempPaths.remove(newlyCompressedPath);
        unawaited(_deleteTempPathsQuietly([newlyCompressedPath]));
      }
      if (!mounted) return;
      ToastService.showError(S.current.imageUpload_processFailed(e.toString()));
      setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);

    return _enterToSubmit(
      onSubmit: _isProcessing ? null : _submit,
      child: FluxAlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        title: Text(S.current.imageUpload_confirmTitle),
        content: Center(
          heightFactor: 1,
          child: SizedBox(
            width: 400,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  // 图片预览
                  if (_canUploadLive)
                    Center(
                      child: LivePhoto.file(
                        key: ValueKey(_currentImagePath),
                        poster: _currentImagePath,
                        motion: widget.motionPath!,
                        maxHeight: 240,
                        motionEnabled: _uploadAsLive,
                      ),
                    )
                  else
                    Container(
                      height: 200,
                      decoration: ShapeDecoration(
                        color: theme.colorScheme.surfaceContainerHighest,
                        shape: RoundedSuperellipseBorder(
                          borderRadius: context.shapes.borderRadius(8),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          final previewWidth = constraints.maxWidth.isFinite
                              ? constraints.maxWidth
                              : 400.0;
                          final dpr = MediaQuery.devicePixelRatioOf(context);
                          final maxWidth = (previewWidth * dpr).round().clamp(
                            128,
                            1600,
                          );
                          final maxHeight = (200 * dpr).round().clamp(
                            128,
                            1200,
                          );
                          return Image(
                            image: AdaptiveFileImage(
                              File(_currentImagePath),
                              targetWidth: maxWidth,
                              targetHeight: maxHeight,
                              mode: AdaptiveImageDownsampleMode.contain,
                            ),
                            fit: BoxFit.contain,
                            errorBuilder: (context, error, stackTrace) {
                              return Center(
                                child: AppIcon(
                                  AppIcons.imageBroken,
                                  size: 48,
                                  color: theme.colorScheme.outline,
                                ),
                              );
                            },
                          );
                        },
                      ),
                    ),
                  const SizedBox(height: 16),

                  if (_canUploadLive)
                    FluxSwitchRow(
                      value: _uploadAsLive,
                      onChanged: _isProcessing
                          ? null
                          : (value) => setState(() => _uploadAsLive = value),
                      contentPadding: EdgeInsets.zero,
                      title: Text(context.l10n.livePhoto_uploadAsLive),
                    ),

                  if (widget.motionPath != null && !_canUploadLive)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        !widget.allowMotion
                            ? context.l10n.livePhoto_gridStill
                            : context.l10n.livePhoto_editedStill,
                        style: theme.textTheme.bodySmall,
                      ),
                    ),

                  if (!_compressionStrategy.supportsCompression)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        S.current.imageUpload_keepOriginal(
                          _compressionStrategy.displayName,
                        ),
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.outline,
                        ),
                      ),
                    ),

                  // 压缩质量滑块
                  Row(
                    children: [
                      Text(
                        S.current.imageUpload_compressionQuality,
                        style: theme.textTheme.bodyMedium,
                      ),
                      Expanded(
                        child: FluxSlider(
                          value: _quality.toDouble(),
                          min: 10,
                          max: 100,
                          divisions: 18,
                          formatValue: (v) => '${v.round()}%',
                          onChangeEnd:
                              _isProcessing ||
                                  !_compressionStrategy.supportsCompression
                              ? null
                              : (value) =>
                                    _saveQualityPreference(value.round()),
                          onChanged:
                              _isProcessing ||
                                  !_compressionStrategy.supportsCompression
                              ? null
                              : (value) {
                                  final nextQuality = value.round();
                                  setState(() {
                                    _quality = nextQuality;
                                    if (_originalSize != null) {
                                      _estimatedSize = _compressionStrategy
                                          .estimateCompressedSize(
                                            _originalSize!,
                                            nextQuality,
                                          );
                                    }
                                  });
                                },
                        ),
                      ),
                      SizedBox(
                        width: 48,
                        child: Text(
                          '$_quality%',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),

                  // 文件大小信息
                  if (_originalSize != null)
                    Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          AppIcon(
                            AppIcons.imageSize,
                            size: 16,
                            color: theme.colorScheme.outline,
                          ),
                          Text(
                            S.current.imageUpload_originalSize(
                              _formatFileSize(_originalSize!),
                            ),
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.outline,
                            ),
                          ),
                          if (_compressionStrategy.supportsCompression &&
                              _quality < 100 &&
                              _estimatedSize != null) ...[
                            AppIcon(
                              AppIcons.forward,
                              size: 14,
                              color: theme.colorScheme.outline,
                            ),
                            Text(
                              S.current.imageUpload_estimatedSize(
                                _formatFileSize(_estimatedSize!),
                              ),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.primary,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),

                  const SizedBox(height: 8),

                  if (_compressionStrategy.canEdit)
                    FluxButton(
                      variant: FluxButtonVariant.outlined,
                      onPressed: _isProcessing ? null : _editImage,
                      icon: AppIcon(AppIcons.compose, size: 18),
                      child: Text(context.l10n.imageUpload_editImage),
                    )
                  else
                    FluxButton(
                      variant: FluxButtonVariant.outlined,
                      onPressed: null,
                      icon: AppIcon(AppIcons.compose),
                      child: Text(S.current.imageUpload_editNotSupportedLabel),
                    ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: _isProcessing ? null : () => Navigator.of(context).pop(),
            child: Text(S.current.common_cancel),
          ),
          FluxButton(
            onPressed: _isProcessing ? null : _submit,
            child: _isProcessing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: FluxCircularProgress(size: 36, strokeWidth: 2),
                  )
                : Text(S.current.common_upload),
          ),
        ],
      ),
    );
  }
}

/// 显示图片上传确认弹框
Future<ImageUploadResult?> showImageUploadDialog(
  BuildContext context, {
  required String imagePath,
  String? imageName,
  String? motionPath,
  bool allowMotion = true,
}) {
  return showAppDialog<ImageUploadResult>(
    context: context,
    barrierDismissible: false,
    builder: (context) => ImageUploadDialog(
      imagePath: imagePath,
      imageName: imageName,
      motionPath: motionPath,
      allowMotion: allowMotion,
    ),
  );
}

/// 编辑器始终使用同一面板，追加、删除和排序都保留原始来源索引。
Future<List<ImageUploadResult>> confirmEditorImages(
  BuildContext context,
  List<PickedPhoto> photos, {
  bool allowMotion = true,
  bool showGridHint = false,
  ValueChanged<List<PickedPhoto>>? onPhotosAdded,
}) async {
  if (photos.isEmpty) return [];
  final panel = MultiImageUploadDialog(
    imagePaths: [for (final photo in photos) photo.path],
    imageNames: [for (final photo in photos) photo.name],
    motionPaths: [for (final photo in photos) photo.motionPath],
    allowMotion: allowMotion,
    gridHintThreshold: showGridHint ? 2 : null,
    editorLayout: true,
    onPhotosAdded: onPhotosAdded,
  );
  final result = PlatformUtils.isDesktop
      ? await showAppDialog<List<ImageUploadResult>>(
          context: context,
          barrierDismissible: false,
          builder: (_) => panel,
        )
      : await showAppBottomSheet<List<ImageUploadResult>>(
          context: context,
          useRootNavigator: true,
          isScrollControlled: true,
          isDismissible: false,
          enableDrag: false,
          backgroundColor: FluxSwatches.transparent,
          builder: (_) => panel,
        );
  return result ?? [];
}

/// 编辑提示和缩略图共用一个热区，移到提示上时仍能从原位置拖动排序。
class _DesktopImagePreview extends StatefulWidget {
  const _DesktopImagePreview({
    required this.onTap,
    required this.label,
    required this.canEdit,
    required this.radius,
    required this.child,
  });
  final VoidCallback? onTap;
  final String label;
  final bool canEdit;
  final BorderRadius radius;
  final Widget child;

  @override
  State<_DesktopImagePreview> createState() => _DesktopImagePreviewState();
}

class _DesktopImagePreviewState extends State<_DesktopImagePreview> {
  final _states = WidgetStatesController();

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final label = context.l10n.imageUpload_editImage;
    return FluxPressable(
      onTap: widget.onTap,
      onSecondaryTap: widget.onTap,
      statesController: _states,
      borderRadius: widget.radius,
      semanticLabel: widget.canEdit ? '$label ${widget.label}' : widget.label,
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          if (widget.canEdit && widget.onTap != null)
            ValueListenableBuilder(
              valueListenable: _states,
              builder: (context, states, _) {
                if (!states.contains(WidgetState.hovered) &&
                    !states.contains(WidgetState.focused)) {
                  return const SizedBox.shrink();
                }
                final theme = FluxTheme.of(context);
                return LayoutBuilder(
                  builder: (context, box) {
                    final compact =
                        box.maxWidth <
                        MediaQuery.textScalerOf(context).scale(145);
                    return Align(
                      alignment: box.maxHeight < 155
                          ? Alignment.center
                          : Alignment.bottomCenter,
                      child: Padding(
                        padding: EdgeInsets.only(
                          bottom: box.maxHeight < 155 ? 0 : 18,
                        ),
                        child: ExcludeSemantics(
                          child: IgnorePointer(
                            child: FluxBarActionGroup(
                              color: theme.colorScheme.surfaceContainerHigh,
                              child: Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal: compact ? 10 : 16,
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  spacing: 7,
                                  children: [
                                    AppIcon(
                                      AppIcons.compose,
                                      size: 18,
                                      color: theme.colors.selected,
                                    ),
                                    if (!compact)
                                      Flexible(
                                        child: Text(
                                          label,
                                          style: theme.text.body,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
        ],
      ),
    );
  }
}

/// 多图上传确认弹框中的单张图片信息
class _MultiImageItem {
  final int sourceIndex;
  final String originalPath;
  final String? motionPath;
  bool uploadAsLive = true;
  String path;
  final String name;
  ImageCompressionStrategy strategy;
  final Set<String> ownedTempPaths = {};
  int? size;
  bool masked = false;
  ImageUploadResult? prepared;

  _MultiImageItem({
    required this.sourceIndex,
    required this.originalPath,
    required this.motionPath,
    required this.path,
    required this.name,
    required this.strategy,
  });

  // 编辑或打码后绝不能携带包含原始画面的短片。单纯压缩封面不影响实况。
  bool get canUploadLive => motionPath != null && path == originalPath;
  bool get hasMotion => canUploadLive && uploadAsLive;

  // 重试时复用已经处理好的图片和短片。编辑、切换实况或调整质量时，
  // 只释放压缩产物，当前预览可能是用户刚刚打码的唯一副本。
  void discardPrepared() {
    final result = prepared;
    if (result == null) return;
    prepared = null;
    final stale = result.ownedTempPaths.where((file) => file != path).toList();
    unawaited(_deleteTempPathsQuietly(stale));
  }

  void replaceDerivedPath(String newPath) {
    discardPrepared();
    final previous = path;
    ownedTempPaths.add(newPath);
    if (previous != newPath &&
        previous != originalPath &&
        ownedTempPaths.remove(previous)) {
      unawaited(_deleteTempPathsQuietly([previous]));
    }
  }

  void releaseAllDerived() {
    discardPrepared();
    if (ownedTempPaths.isEmpty) return;
    final stale = ownedTempPaths.toList();
    ownedTempPaths.clear();
    unawaited(_deleteTempPathsQuietly(stale));
  }
}

/// 多图上传确认弹框
class MultiImageUploadDialog extends StatefulWidget {
  final List<String> imagePaths;
  final List<String> imageNames;
  final List<String?>? motionPaths;
  final bool allowMotion;
  final int? gridHintThreshold;
  final bool editorLayout;

  /// 选图入口接管新图片的原始文件。粘贴的图片与正文位置绑定，不能追加和排序。
  final ValueChanged<List<PickedPhoto>>? onPhotosAdded;
  @visibleForTesting
  final MediaTranscoder? debugTranscoder;
  @visibleForTesting
  final Future<String> Function(String sourcePath, int quality)? debugCompress;
  @visibleForTesting
  final Future<void> Function(String path, Uint8List bytes)? debugWriteTempFile;

  const MultiImageUploadDialog({
    super.key,
    required this.imagePaths,
    required this.imageNames,
    this.motionPaths,
    this.allowMotion = true,
    this.gridHintThreshold = 3,
    this.editorLayout = false,
    this.onPhotosAdded,
    this.debugTranscoder,
    this.debugCompress,
    this.debugWriteTempFile,
  }) : assert(imagePaths.length == imageNames.length),
       assert(motionPaths == null || motionPaths.length == imagePaths.length);

  @override
  State<MultiImageUploadDialog> createState() => _MultiImageUploadDialogState();
}

class _MultiImageUploadDialogState extends State<MultiImageUploadDialog> {
  static const _qualityPreferenceKey = 'markdown_editor.image_upload_quality';

  final List<_MultiImageItem> _items = [];
  final _gridController = ScrollController();
  EdgeDraggingAutoScroller? _dragScroller;
  KeepAliveHandle? _dragHandle;
  Rect? _dragRect;
  int _nextSourceIndex = 0;
  MediaCompressionCancellation? _motionCancellation;
  bool _editing = false;
  int _processingIndex = 0;
  _MultiImageItem? _failedItem;
  bool _revealFailure = false;
  final GlobalKey _footerKey = GlobalKey();
  double? _measuredFooterHeight;
  bool _footerMeasureScheduled = false;
  int _quality = 85;
  bool _isProcessing = false;
  bool _submitted = false;
  bool _disposed = false;

  void _scheduleFooterMeasure() {
    if (_footerMeasureScheduled) return;
    _footerMeasureScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _footerMeasureScheduled = false;
      if (!mounted || _disposed) return;
      final renderObject = _footerKey.currentContext?.findRenderObject();
      if (renderObject is! RenderBox || !renderObject.hasSize) return;
      final height = renderObject.size.height;
      if (_measuredFooterHeight == null ||
          (height - _measuredFooterHeight!).abs() > 0.5) {
        setState(() => _measuredFooterHeight = height);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    for (var i = 0; i < widget.imagePaths.length; i++) {
      _append(
        widget.imagePaths[i],
        widget.imageNames[i],
        widget.motionPaths?[i],
      );
    }
    _restoreQualityPreference();
  }

  void _append(String path, String name, String? motionPath) {
    _items.add(
      _MultiImageItem(
        sourceIndex: _nextSourceIndex++,
        originalPath: path,
        motionPath: motionPath,
        path: path,
        name: name,
        strategy: ImageCompressionStrategyFactory.fromPath(path),
      ),
    );
  }

  Future<void> _addPhotos() async {
    final takeOwnership = widget.onPhotosAdded;
    if (takeOwnership == null || _editing || _isProcessing) return;
    setState(() => _editing = true);
    try {
      final photos = await LivePhotoPicker.pickImages();
      if (photos.isEmpty) return;
      // 系统选择器可能在弹层关闭之后才返回，此时外层租约已经释放。
      if (!mounted || ModalRoute.of(context)?.isCurrent != true) {
        await LivePhotoPicker.releaseAll(photos);
        return;
      }
      takeOwnership(photos);
      final start = _items.length;
      for (final photo in photos) {
        _append(photo.path, photo.name, photo.motionPath);
      }
      unawaited(_loadSizes(_items.sublist(start)));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _gridController.hasClients) {
          _gridController.jumpTo(_gridController.position.maxScrollExtent);
        }
      });
    } catch (error) {
      if (mounted) {
        ToastService.showError(
          context.l10n.imageUpload_processFailed('$error'),
        );
      }
    } finally {
      if (mounted) setState(() => _editing = false);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _stopDrag();
    _gridController.dispose();
    _cancelMotion();
    if (!_submitted) {
      for (final item in _items) {
        item.releaseAllDerived();
      }
    }
    super.dispose();
  }

  Future<void> _restoreQualityPreference() async {
    final prefs = await SharedPreferences.getInstance();
    final savedQuality = prefs.getInt(_qualityPreferenceKey);
    if (!mounted) return;
    if (savedQuality != null) {
      _setQuality(savedQuality.clamp(10, 100));
    }
    await _loadSizes(List.of(_items));
  }

  void _setQuality(int quality) {
    if (_quality == quality || _isProcessing || _submitted) return;
    setState(() {
      _quality = quality;
      for (final item in _items) {
        if (item.strategy.supportsCompression) item.discardPrepared();
      }
    });
  }

  Future<void> _loadSizes(List<_MultiImageItem> items) async {
    for (final item in items) {
      if (!mounted || _disposed) return;
      final file = File(item.path);
      if (await file.exists()) {
        final size = await file.length();
        if (!mounted || _disposed) return;
        if (file.path == item.path) {
          item.size = size;
        }
      }
    }
    if (mounted && !_disposed) setState(() {});
  }

  Future<void> _saveQualityPreference(int quality) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(_qualityPreferenceKey, quality);
  }

  String _formatFileSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
  }

  int get _totalOriginalSize {
    int total = 0;
    for (final item in _items) {
      if (item.size != null) total += item.size!;
    }
    return total;
  }

  int get _totalEstimatedSize {
    int total = 0;
    for (final item in _items) {
      if (item.size != null) {
        total += item.strategy.estimateCompressedSize(item.size!, _quality);
      }
    }
    return total;
  }

  void _removeItem(_MultiImageItem item) {
    if (_busy || _submitted) return;
    if (_items.length <= 1) {
      ToastService.showInfo(S.current.imageUpload_keepAtLeastOne);
      return;
    }
    if (!_items.remove(item)) return;
    if (item == _failedItem) _failedItem = null;
    item.releaseAllDerived();
    setState(() {});
  }

  Future<void> _liveOptions(BuildContext anchor, _MultiImageItem item) async {
    if (_busy || !item.canUploadLive) return;
    Widget panel(BuildContext ctx) => StatefulBuilder(
      builder: (ctx, updatePanel) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          LivePhoto.file(
            poster: item.path,
            motion: item.motionPath!,
            maxHeight: 240,
            motionEnabled: item.uploadAsLive,
          ),
          FluxSwitchRow(
            value: item.uploadAsLive,
            title: Text(ctx.l10n.livePhoto_uploadAsLive),
            onChanged: (value) {
              if (!mounted || _busy) return;
              setState(() {
                item.discardPrepared();
                item.uploadAsLive = value;
              });
              updatePanel(() {});
            },
          ),
        ],
      ),
    );
    if (PlatformUtils.isDesktop) {
      await showFluxAnchoredPanel<void>(context: anchor, builder: panel);
    } else {
      await AppBottomSheet.show<void>(
        context: context,
        contentPadding: EdgeInsets.zero,
        builder: panel,
      );
    }
  }

  Future<void> _editItem(_MultiImageItem item) async {
    if (_busy || !_items.contains(item)) return;
    if (!item.strategy.canEdit) {
      ToastService.showError(
        context.l10n.imageUpload_editNotSupported(item.strategy.displayName),
      );
      return;
    }
    // 编辑页退出后还有写盘步骤，完成前禁止提交未经处理的原图。
    setState(() => _editing = true);
    try {
      await _processItem(item);
    } catch (e) {
      if (mounted) {
        ToastService.showError(context.l10n.imageUpload_processFailed('$e'));
      }
    } finally {
      if (mounted) setState(() => _editing = false);
    }
  }

  Future<void> _processItem(_MultiImageItem item) async {
    final isPng = p.extension(item.path).toLowerCase() == '.png';
    final bytes = await File(item.path).readAsBytes();
    if (!mounted) return;
    var masked = false;
    final result = await showAppImageEditor(
      context,
      bytes: bytes,
      outputFormat: isPng ? PhotoOutput.png : PhotoOutput.jpg,
      onMaskApplied: () => masked = true,
    );
    if (result == null || !mounted) return;

    final tempDir = await getTemporaryDirectory();
    final ext = isPng ? 'png' : 'jpg';
    final prefix = masked ? 'masked' : 'edited';
    final seq = ++_nextDialogTempSeq;
    final outPath = p.join(
      tempDir.path,
      '${prefix}_${DateTime.now().microsecondsSinceEpoch}_${item.sourceIndex}_$seq.$ext',
    );
    try {
      await _writeOwnedTempBytes(
        outPath,
        result,
        writer: widget.debugWriteTempFile,
      );
    } catch (e) {
      if (mounted) {
        ToastService.showError(
          S.current.imageUpload_processFailed(e.toString()),
        );
      }
      return;
    }
    if (!mounted || _disposed || !_items.contains(item)) {
      unawaited(_deleteTempPathsQuietly([outPath]));
      return;
    }
    final newSize = await File(outPath).length();
    if (!mounted || _disposed || !_items.contains(item)) {
      unawaited(_deleteTempPathsQuietly([outPath]));
      return;
    }
    item.replaceDerivedPath(outPath);
    setState(() {
      item.path = outPath;
      item.strategy = ImageCompressionStrategyFactory.fromPath(outPath);
      item.size = newSize;
      if (masked) item.masked = true;
    });
  }

  MediaTranscoder? get _transcoder =>
      widget.debugTranscoder ?? MediaTranscoder.forCurrentPlatform();

  void _cancelMotion() {
    final cancellation = _motionCancellation;
    if (cancellation == null || cancellation.cancelled) return;
    cancellation.cancel();
    unawaited(
      _transcoder?.cancel(taskId: cancellation.taskId).catchError((_) {}),
    );
  }

  // 原生编码器一次只处理一个短片。沿用站点限制和兼容编码，在当前弹框内依次处理。
  Future<String?> _compressMotion(String path) async {
    final transcoder = _transcoder;
    if (transcoder == null) throw UnsupportedError(S.current.common_failed);
    final limit =
        await MediaUploadLimits.load() ?? await File(path).length() * 2;
    final result = await compressMediaToFit(
      transcoder,
      path,
      isAudio: false,
      outputDir: (await getTemporaryDirectory()).path,
      maxBytes: limit,
      forceTranscode: true,
      cancellation: _motionCancellation,
    );
    if (result.error != null) throw StateError(result.error!);
    return result.path;
  }

  Future<void> _submit() async {
    if (_busy || _submitted) return;
    final hasLive = widget.allowMotion && _items.any((item) => item.hasMotion);
    final cancellation = hasLive ? MediaCompressionCancellation() : null;
    setState(() {
      _isProcessing = true;
      _processingIndex = 0;
      _failedItem = null;
      _motionCancellation = cancellation;
    });

    // 当前项未完成时由本次操作清理，完整结果随图片保留到提交或移除。
    final pendingPaths = <String>[];
    _MultiImageItem? processing;
    bool stopped() =>
        !mounted ||
        _disposed ||
        cancellation?.cancelled == true ||
        ModalRoute.of(context)?.isActive == false;
    try {
      await _saveQualityPreference(_quality);

      for (final item in List.of(_items)) {
        if (stopped()) return;
        setState(() => _processingIndex++);
        if (item.prepared != null) continue;
        processing = item;
        final compressedPath = widget.debugCompress != null
            ? await widget.debugCompress!(item.path, _quality)
            : await item.strategy.compress(item.path, _quality);
        if (compressedPath != item.path &&
            compressedPath != item.originalPath) {
          pendingPaths.add(compressedPath);
        }
        if (stopped()) return;
        String? motion;
        if (widget.allowMotion && item.hasMotion) {
          motion = await _compressMotion(item.motionPath!);
          if (motion == null) return;
          if (motion != item.motionPath) pendingPaths.add(motion);
        }
        if (stopped()) return;
        item.prepared = ImageUploadResult(
          path: compressedPath,
          originalName: item.name,
          motionPath: motion,
          sourceIndex: item.sourceIndex,
          ownedTempPaths: [
            if (compressedPath != item.originalPath) compressedPath,
            if (motion != null && motion != item.motionPath) motion,
          ],
        );
        pendingPaths.clear();
        processing = null;
      }

      if (!mounted || stopped()) return;
      // 整批准备成功才移交文件。失败或中止时保留本次编辑和打码结果以便重试。
      final results = [for (final item in _items) item.prepared!];
      for (final (index, item) in _items.indexed) {
        item.prepared = null;
        item.ownedTempPaths.remove(results[index].path);
        item.releaseAllDerived();
      }
      _submitted = true;
      Navigator.of(context).pop(results);
    } catch (e) {
      if (!stopped()) {
        if (processing == null) {
          ToastService.showError(S.current.imageUpload_processFailed('$e'));
        } else {
          _failedItem = processing;
          _revealFailure = true;
        }
      }
    } finally {
      _motionCancellation = null;
      if (!_submitted) {
        unawaited(_deleteTempPathsQuietly(pendingPaths));
        if (_failedItem == null) {
          for (final item in _items) {
            item.discardPrepared();
          }
        }
        if (mounted) setState(() => _isProcessing = false);
      }
    }
  }

  bool get _busy => _editing || _isProcessing || _dragScroller != null;

  // 网格按需构建，失败的缩略图可能尚未挂载。用本轮的实际行高定位，
  // 只在失败时滚动一次，之后允许用户自由浏览和调整顺序。
  void _revealFailedRow(int columns, double tileHeight, double spacing) {
    final failed = _failedItem;
    if (!_revealFailure || failed == null) return;
    _revealFailure = false;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _failedItem != failed || !_gridController.hasClients) {
        return;
      }
      final position = _gridController.position;
      final top = (_items.indexOf(failed) ~/ columns) * (tileHeight + spacing);
      final bottom = top + tileHeight;
      if (top >= position.pixels &&
          bottom <= position.pixels + position.viewportDimension) {
        return;
      }
      final target = ((top + bottom - position.viewportDimension) / 2).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (isReducedMotionEnabled(context)) {
        _gridController.jumpTo(target);
      } else {
        unawaited(
          _gridController.animateTo(
            target,
            duration: FluxMotion.controlDuration,
            curve: Curves.easeOutCubic,
          ),
        );
      }
    });
  }

  void _startDrag(BuildContext tileContext) {
    final scrollable = Scrollable.of(tileContext);
    // 拖过一屏后，起点仍要接收指针事件，以便调转滚动方向或结束拖动。
    final handle = _dragHandle = KeepAliveHandle();
    KeepAliveNotification(handle).dispatch(tileContext);
    setState(() {
      _dragScroller = EdgeDraggingAutoScroller(
        scrollable,
        velocityScalar: 20,
        onScrollViewScrolled: _updateAutoScroll,
      );
    });
  }

  // 手指停在边缘时，按新的滚动偏移重新换算拖动区域。
  void _updateAutoScroll() {
    final rect = _dragRect;
    if (rect != null) _dragScroller?.startAutoScrollIfNecessary(rect);
  }

  void _stopDrag() {
    _dragScroller?.stopAutoScroll();
    _dragScroller = null;
    _dragRect = null;
    _dragHandle?.dispose();
    _dragHandle = null;
    if (mounted && !_disposed) setState(() {});
  }

  Widget _thumbnailButton(_MultiImageItem item, Widget child) {
    final onTap = _busy ? null : () => _editItem(item);
    if (!PlatformUtils.isDesktop) {
      return GestureDetector(onTap: onTap, child: child);
    }
    return _DesktopImagePreview(
      onTap: onTap,
      label: item.name,
      canEdit: item.strategy.canEdit,
      radius: context.shapes.borderRadius(widget.editorLayout ? 12 : 8),
      child: child,
    );
  }

  Widget _thumbnail(
    BuildContext context,
    int index,
    double width,
    double height,
  ) {
    final theme = FluxTheme.of(context);
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final fullPreview = widget.editorLayout && _items.length == 1;
    final thumbnailTargetExtent = (width * dpr).round().clamp(
      64,
      fullPreview ? 1600 : 1024,
    );
    final targetHeight = (height * dpr).round().clamp(64, 1024);
    final item = _items[index];
    final failed = item == _failedItem;
    final tile = Stack(
      fit: StackFit.expand,
      children: [
        _thumbnailButton(
          item,
          Container(
            decoration: ShapeDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(
                  widget.editorLayout ? 12 : 8,
                ),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: Image(
              image: AdaptiveFileImage(
                File(item.path),
                targetWidth: thumbnailTargetExtent,
                targetHeight: targetHeight,
                mode: fullPreview
                    ? AdaptiveImageDownsampleMode.contain
                    : AdaptiveImageDownsampleMode.cover,
              ),
              fit: fullPreview ? BoxFit.contain : BoxFit.cover,
              errorBuilder: (context, error, stackTrace) {
                return Center(
                  child: AppIcon(
                    AppIcons.imageBroken,
                    size: 24,
                    color: theme.colorScheme.outline,
                  ),
                );
              },
            ),
          ),
        ),
        if (item.masked)
          Positioned(
            top: 5,
            left: 5,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: theme.colorScheme.primary,
                  shape: context.shapes.circle(),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(5),
                  child: AppIcon(
                    AppIcons.privacy,
                    size: 14,
                    color: theme.colorScheme.onPrimary,
                    semanticLabel: context.l10n.imageMask_title,
                  ),
                ),
              ),
            ),
          )
        else if (widget.allowMotion && item.canUploadLive)
          Positioned(
            top: 0,
            left: 0,
            child: Builder(
              builder: (anchor) => FluxIconButton(
                label: context.l10n.livePhoto_label,
                onPressed: _busy ? null : () => _liveOptions(anchor, item),
                icon: DecoratedBox(
                  decoration: ShapeDecoration(
                    color: item.hasMotion
                        ? theme.colorScheme.primary
                        : FluxSwatches.black54,
                    shape: context.shapes.circle(),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: AppIcon(
                      AppIcons.livePhoto,
                      size: 18,
                      fill: item.hasMotion ? 1 : 0,
                      color: item.hasMotion
                          ? theme.colorScheme.onPrimary
                          : FluxSwatches.white,
                    ),
                  ),
                ),
              ),
            ),
          ),
        if (!fullPreview)
          Positioned(
            top: 0,
            right: 0,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: _busy ? null : () => _removeItem(item),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(13, 5, 5, 13),
                child: Container(
                  padding: const EdgeInsets.all(3),
                  decoration: ShapeDecoration(
                    color: FluxSwatches.black54,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(12),
                    ),
                  ),
                  child: AppIcon(
                    AppIcons.close,
                    semanticLabel: context.l10n.common_remove,
                    size: 16,
                    color: FluxSwatches.white,
                  ),
                ),
              ),
            ),
          ),
        if (failed) ...[
          IgnorePointer(
            child: DecoratedBox(
              decoration: ShapeDecoration(
                shape: RoundedSuperellipseBorder(
                  borderRadius: context.shapes.borderRadius(
                    widget.editorLayout ? 12 : 8,
                  ),
                  side: BorderSide(color: theme.colorScheme.error, width: 2),
                ),
              ),
            ),
          ),
          PositionedDirectional(
            start: 6,
            bottom: 6,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: ShapeDecoration(
                  color: theme.colorScheme.errorContainer,
                  shape: context.shapes.circle(),
                ),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: AppIcon(
                    AppIcons.error,
                    size: 16,
                    color: theme.colorScheme.onErrorContainer,
                    semanticLabel: context.l10n.imageUpload_itemFailed(
                      index + 1,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ] else if (!fullPreview && item.size != null)
          Positioned(
            bottom: 5,
            left: 5,
            right: 5,
            child: IgnorePointer(
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 4,
                    vertical: 1,
                  ),
                  decoration: ShapeDecoration(
                    color: FluxSwatches.black54,
                    shape: RoundedSuperellipseBorder(
                      borderRadius: context.shapes.borderRadius(4),
                    ),
                  ),
                  child: Text(
                    _formatFileSize(item.size!),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: FluxSwatches.white,
                      fontSize: 10,
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );

    if (widget.onPhotosAdded == null ||
        _items.length < 2 ||
        _editing ||
        _isProcessing) {
      return tile;
    }

    // 只在放下时移动整项，编辑结果、实况设置与租约索引跟随图片。
    return DragTarget<_MultiImageItem>(
      onWillAcceptWithDetails: (details) => details.data != item,
      onAcceptWithDetails: (details) {
        final from = _items.indexOf(details.data);
        if (from < 0) return;
        setState(() => _items.insert(index, _items.removeAt(from)));
      },
      builder: (context, candidates, rejected) {
        final child = candidates.isEmpty
            ? tile
            : DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: ShapeDecoration(
                  shape: RoundedSuperellipseBorder(
                    borderRadius: context.shapes.borderRadius(12),
                    side: BorderSide(
                      color: context.emphasis.selected,
                      width: 3,
                    ),
                  ),
                ),
                child: tile,
              );
        final feedback = SizedBox(
          width: width,
          height: height,
          child: Opacity(opacity: .9, child: tile),
        );
        final placeholder = Opacity(opacity: .3, child: tile);
        void update(DragUpdateDetails details) {
          final scroller = _dragScroller;
          if (scroller == null) return;
          final viewport = scroller.scrollable.position.viewportDimension;
          _dragRect = Rect.fromCenter(
            center: details.globalPosition,
            width: 1,
            height: math.min(height, viewport / 2),
          );
          _updateAutoScroll();
        }

        if (PlatformUtils.isDesktop) {
          return Draggable<_MultiImageItem>(
            data: item,
            maxSimultaneousDrags: _dragScroller == null ? 1 : 0,
            feedback: feedback,
            childWhenDragging: placeholder,
            onDragStarted: () => _startDrag(context),
            onDragUpdate: update,
            onDragCompleted: _stopDrag,
            onDraggableCanceled: (_, _) => _stopDrag(),
            child: child,
          );
        }
        return LongPressDraggable<_MultiImageItem>(
          data: item,
          maxSimultaneousDrags: _dragScroller == null ? 1 : 0,
          feedback: feedback,
          childWhenDragging: placeholder,
          onDragStarted: () => _startDrag(context),
          onDragUpdate: update,
          onDragCompleted: _stopDrag,
          onDraggableCanceled: (_, _) => _stopDrag(),
          child: child,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final hasLive = _items.any((item) => item.motionPath != null);
    final canUploadLive =
        widget.allowMotion && _items.any((item) => item.canUploadLive);
    final showGridHint =
        widget.gridHintThreshold != null &&
        _items.length >= widget.gridHintThreshold! &&
        !(_items.any((item) => item.hasMotion) && widget.allowMotion);

    final failed = _failedItem;
    final removeFailed = failed != null && _items.length > 1
        ? FluxButton(
            variant: FluxButtonVariant.tonal,
            onPressed: _busy ? null : () => _removeItem(failed),
            child: Text(context.l10n.imageUpload_removeFailed),
          )
        : null;
    final submit = FluxButton(
      onPressed: _busy ? null : _submit,
      child: _isProcessing
          ? Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                const FluxCircularProgress(size: 16, strokeWidth: 2),
                const SizedBox(width: 8),
                Text('$_processingIndex/${_items.length}'),
              ],
            )
          : Text(
              failed == null
                  ? context.l10n.imageUpload_uploadCount(_items.length)
                  : context.l10n.imageUpload_retry,
            ),
    );
    final originalSize = _totalOriginalSize;
    final canCompress = _items.any((item) => item.strategy.supportsCompression);
    final hint = canUploadLive
        ? context.l10n.imageUpload_multiLiveHint
        : context.l10n.imageMask_multiTapHint;
    final settings = LayoutBuilder(
      builder: (context, constraints) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!widget.editorLayout) ...[
            const SizedBox(height: 8),
            Text(
              hint,
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
          ],
          if (hasLive && !widget.allowMotion)
            Text(
              context.l10n.livePhoto_gridStill,
              style: theme.textTheme.bodySmall,
            )
          else if (_items.any(
            (item) => item.motionPath != null && !item.canUploadLive,
          ))
            Text(
              context.l10n.livePhoto_editedStill,
              style: theme.textTheme.bodySmall,
            ),

          if (widget.editorLayout && !canCompress)
            Padding(
              padding: const EdgeInsets.only(top: 12, bottom: 4),
              child: Text(
                context.l10n.imageUpload_keepOriginal(
                  _items
                      .map((item) => item.strategy.displayName)
                      .toSet()
                      .join(' / '),
                ),
                style: theme.textTheme.bodySmall,
              ),
            )
          else
            Row(
              children: [
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: constraints.maxWidth * 0.40,
                  ),
                  child: Text(
                    S.current.imageUpload_compressionQuality,
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
                Expanded(
                  child: FluxSlider(
                    value: _quality.toDouble(),
                    min: 10,
                    max: 100,
                    divisions: 18,
                    formatValue: (v) => '${v.round()}%',
                    onChangeEnd: _busy
                        ? null
                        : (value) => _saveQualityPreference(value.round()),
                    onChanged: _busy
                        ? null
                        : (value) => _setQuality(value.round()),
                  ),
                ),
                ConstrainedBox(
                  constraints: const BoxConstraints(minWidth: 48),
                  child: Text(
                    '$_quality%',
                    style: theme.textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),

          if (originalSize > 0)
            _sizeSummary(
              originalSize,
              showEstimate: canCompress && _quality < 100,
              showGridHint: showGridHint && widget.editorLayout,
            ),
          if (showGridHint && !widget.editorLayout)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Row(
                children: [
                  AppIcon(
                    AppIcons.grid,
                    size: 16,
                    color: context.emphasis.accent,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      S.current.imageUpload_gridLayoutHint,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: context.emphasis.accent,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    return _enterToSubmit(
      onSubmit: _busy ? null : _submit,
      child: widget.editorLayout
          ? _editorPanel(
              hint:
                  !canUploadLive && !_items.any((item) => item.strategy.canEdit)
                  ? context.l10n.imageUpload_editNotSupportedLabel
                  : widget.onPhotosAdded == null || _items.length == 1
                  ? hint
                  : switch ((canUploadLive, PlatformUtils.isDesktop)) {
                      (true, true) => context.l10n.imageUpload_liveSortPointer,
                      (true, false) => context.l10n.imageUpload_liveSortTouch,
                      (false, true) => context.l10n.imageUpload_sortPointer,
                      (false, false) => context.l10n.imageUpload_sortTouch,
                    },
              settings: settings,
              submit: submit,
              removeFailed: removeFailed,
            )
          : _standardDialog(settings, submit, showGridHint, removeFailed),
    );
  }

  Widget _panelTitle(String normal) {
    final failed = _failedItem;
    if (failed == null) return Text(normal);
    return Semantics(
      liveRegion: true,
      child: Text(
        context.l10n.imageUpload_itemFailed(_items.indexOf(failed) + 1),
        style: TextStyle(color: FluxTheme.of(context).colorScheme.error),
      ),
    );
  }

  Widget _sizeSummary(
    int originalSize, {
    required bool showEstimate,
    required bool showGridHint,
  }) {
    final theme = FluxTheme.of(context);
    final secondary = theme.colorScheme.onSurfaceVariant;
    final style = theme.textTheme.bodySmall?.copyWith(color: secondary);
    final size = _formatFileSize(originalSize);
    final total = context.l10n.imageUpload_totalOriginalSize(size);
    final gap = widget.editorLayout ? 4.0 : 8.0;
    final sizes = Wrap(
      spacing: gap,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        if (!widget.editorLayout)
          AppIcon(AppIcons.imageSize, size: 16, color: secondary),
        Text(
          widget.editorLayout && showEstimate ? size : total,
          semanticsLabel: total,
          style: style,
        ),
        if (showEstimate)
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              AppIcon(AppIcons.forward, size: 14, color: secondary),
              SizedBox(width: gap),
              Flexible(
                child: Text(
                  context.l10n.imageUpload_totalEstimatedSize(
                    _formatFileSize(_totalEstimatedSize),
                  ),
                  style: style?.copyWith(
                    color: context.emphasis.accent,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
      ],
    );

    // 两组信息分居两端，窄屏或大字号时先让排版提示整组换行。
    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.editorLayout ? 8 : 4),
      child: showGridHint
          ? Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 20,
              runSpacing: 8,
              children: [
                sizes,
                Text(context.l10n.imageUpload_gridSummary, style: style),
              ],
            )
          : sizes,
    );
  }

  Widget _editorPanel({
    required String hint,
    required Widget settings,
    required Widget submit,
    required Widget? removeFailed,
  }) {
    final desktop = PlatformUtils.isDesktop;
    final title = context.l10n.imageUpload_selectedCount(_items.length);
    final actions = <Widget>[
      if (widget.onPhotosAdded != null)
        FluxIconButton(
          icon: AppIcon(AppIcons.add),
          label: context.l10n.imageUpload_addImages,
          onPressed: _busy ? null : _addPhotos,
        ),
    ];
    final canClose = !_isProcessing || _motionCancellation != null;
    void close() {
      if (_isProcessing) {
        _cancelMotion();
      } else {
        Navigator.of(context).pop();
      }
    }

    final submitActions = removeFailed == null
        ? submit
        : Row(
            spacing: 8,
            children: [
              Expanded(child: removeFailed),
              Expanded(child: submit),
            ],
          );
    final body = LayoutBuilder(
      builder: (context, constraints) {
        final theme = FluxTheme.of(context);
        final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
        // 横屏优先并排放置设置和提交。只有容不下网格时才让设置随图片滚动。
        final wide = constraints.maxWidth >= 600 && scale <= 1.3;
        final compact =
            constraints.maxHeight <
            (wide ? 120 + 60 * scale : 190 + 150 * scale);
        final instructions = Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 14),
          child: Text(
            hint,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        );
        final horizontal = desktop ? 24.0 : 16.0;
        return Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!compact && constraints.maxHeight >= 300) instructions,
            Flexible(
              child: _editorGrid(
                horizontal,
                scrollFooter: compact
                    ? Column(
                        children: [
                          const SizedBox(height: 12),
                          instructions,
                          settings,
                        ],
                      )
                    : null,
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(horizontal, 12, horizontal, 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  const FluxDivider.group(height: 1, indent: 0, endIndent: 0),
                  if (wide && !compact)
                    Padding(
                      padding: const EdgeInsets.only(top: 8),
                      child: Row(
                        children: [
                          Expanded(child: settings),
                          const SizedBox(width: 32),
                          if (removeFailed != null)
                            Expanded(child: submitActions)
                          else
                            SizedBox(width: 160, child: submit),
                        ],
                      ),
                    )
                  else ...[
                    if (!compact) settings,
                    const SizedBox(height: 10),
                    submitActions,
                  ],
                ],
              ),
            ),
          ],
        );
      },
    );
    // 固定工具栏与网格分开布局，避免滚动边缘的渐隐遮住首排图片的移除按钮。
    final content = Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Padding(
          padding: EdgeInsets.symmetric(
            horizontal: desktop ? 16 : FluxBarActionGroup.inset,
          ),
          child: FluxSheetHeader(
            title: _panelTitle(title),
            actions: actions,
            showCloseButton: canClose,
            onClose: close,
            showDragHandle: false,
          ),
        ),
        Flexible(child: body),
      ],
    );
    if (!desktop) {
      return FluxSheetScaffold(
        showDragHandle: false,
        contentPadding: EdgeInsets.zero,
        child: content,
      );
    }
    return FluxDialog(
      constraints: BoxConstraints(
        maxWidth: 720,
        maxHeight: MediaQuery.sizeOf(context).height * .9,
      ),
      child: content,
    );
  }

  Widget _editorGrid(double inset, {Widget? scrollFooter}) {
    return LayoutBuilder(
      builder: (context, constraints) {
        const spacing = 8.0;
        final width = math.max(1.0, constraints.maxWidth - inset * 2);
        // 同一个网格按可用宽度和实际张数分列，单张占满一行。
        final columns = math.min(
          _items.length,
          math.max(2, ((width + spacing) / 110).floor()),
        );
        final tileWidth = (width - spacing * (columns - 1)) / columns;
        final rows = (_items.length + columns - 1) ~/ columns;
        final available = constraints.maxHeight;
        var tileHeight = math.min(tileWidth, 240.0);
        if (rows == 1 && scrollFooter == null) {
          tileHeight = math.min(tileHeight, available);
        }
        final natural = rows * (tileHeight + spacing) - spacing;
        // 高度接近整行时微调缩略图比例，首屏和末屏都能显示完整的操作按钮。
        if (scrollFooter == null && natural > available) {
          final visibleRows = ((available + spacing) / (tileWidth + spacing))
              .round();
          if (visibleRows >= 2) {
            final fitted = (available + spacing) / visibleRows - spacing;
            if ((fitted - tileWidth).abs() < tileWidth * .2) {
              tileHeight = fitted;
            }
          }
        }
        final height = scrollFooter != null
            ? available
            : math.min(available, rows * (tileHeight + spacing) - spacing);
        _revealFailedRow(columns, tileHeight, spacing);
        return SizedBox(
          height: height,
          child: FluxScrollbar(
            controller: _gridController,
            thumbVisibility: true,
            child: CustomScrollView(
              controller: _gridController,
              scrollCacheExtent: ScrollCacheExtent.pixels(tileHeight),
              slivers: [
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: inset),
                  sliver: SliverGrid.builder(
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: columns,
                      mainAxisSpacing: spacing,
                      crossAxisSpacing: spacing,
                      mainAxisExtent: tileHeight,
                    ),
                    itemCount: _items.length,
                    itemBuilder: (context, index) =>
                        _thumbnail(context, index, tileWidth, tileHeight),
                  ),
                ),
                if (scrollFooter != null)
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: EdgeInsets.symmetric(horizontal: inset),
                      child: scrollFooter,
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _standardDialog(
    Widget settings,
    Widget submit,
    bool showGridHint,
    Widget? removeFailed,
  ) {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    _scheduleFooterMeasure();

    return FluxAlertDialog(
      title: _panelTitle(context.l10n.imageUpload_multiTitle(_items.length)),
      content: SizedBox(
        width: double.maxFinite,
        child: LayoutBuilder(
          builder: (context, constraints) {
            const crossAxisCount = 3;
            const spacing = 8.0;
            final gridWidth = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 300.0;
            final tileExtent = math.max(
              1.0,
              (gridWidth - spacing * (crossAxisCount - 1)) / crossAxisCount,
            );
            final rowCount =
                (_items.length + crossAxisCount - 1) ~/ crossAxisCount;
            final gridNaturalHeight = rowCount == 0
                ? 0.0
                : rowCount * tileExtent + (rowCount - 1) * spacing;
            final estimatedFooterHeight =
                8.0 +
                20.0 * textScale +
                12.0 +
                math.max(48.0, 24.0 * textScale) +
                (_totalOriginalSize > 0 ? 16.0 + 20.0 * textScale : 0.0) +
                (showGridHint ? 4.0 + 20.0 * textScale : 0.0);
            final footerHeight = _measuredFooterHeight ?? estimatedFooterHeight;
            final naturalTotalHeight = gridNaturalHeight + footerHeight;
            final preferredMaxHeight = math.min(
              screenHeight * 0.55,
              tileExtent * 3.5 + spacing * 3 + footerHeight,
            );
            final maxViewportHeight = constraints.maxHeight.isFinite
                ? math.min(constraints.maxHeight, preferredMaxHeight)
                : preferredMaxHeight;
            final viewportHeight = math.max(
              0.0,
              math.min(naturalTotalHeight, maxViewportHeight),
            );
            _revealFailedRow(crossAxisCount, tileExtent, spacing);
            // 缩略图网格与下方质量/提示控件共享同一有界 CustomScrollView 视口：
            // 少图时按自然高度紧凑贴合，多图时 SliverGrid 按需虚拟化，
            // 低高度横屏与大字体下整体可平滑滚动且零溢出。
            return SizedBox(
              height: viewportHeight,
              child: CustomScrollView(
                primary: false,
                controller: _gridController,
                scrollCacheExtent: ScrollCacheExtent.pixels(tileExtent),
                slivers: [
                  SliverGrid.builder(
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: crossAxisCount,
                          crossAxisSpacing: spacing,
                          mainAxisSpacing: spacing,
                        ),
                    itemCount: _items.length,

                    itemBuilder: (context, index) =>
                        _thumbnail(context, index, tileExtent, tileExtent),
                  ),
                  SliverToBoxAdapter(
                    child: KeyedSubtree(key: _footerKey, child: settings),
                  ),
                ],
              ),
            );
          },
        ),
      ),
      actions: [
        FluxDialogAction.cancel(
          child: FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: !_isProcessing
                ? () => Navigator.of(context).pop()
                : _motionCancellation == null
                ? null
                : _cancelMotion,
            child: Text(S.current.common_cancel),
          ),
        ),
        submit,
        ?removeFailed,
      ],
    );
  }
}

/// 显示多图上传确认弹框
Future<List<ImageUploadResult>?> showMultiImageUploadDialog(
  BuildContext context, {
  required List<String> imagePaths,
  required List<String> imageNames,
  List<String?>? motionPaths,
  bool allowMotion = true,
  int? gridHintThreshold = 3,
}) {
  return showAppDialog<List<ImageUploadResult>>(
    context: context,
    barrierDismissible: false,
    builder: (context) => MultiImageUploadDialog(
      imagePaths: imagePaths,
      imageNames: imageNames,
      motionPaths: motionPaths,
      allowMotion: allowMotion,
      gridHintThreshold: gridHintThreshold,
    ),
  );
}
