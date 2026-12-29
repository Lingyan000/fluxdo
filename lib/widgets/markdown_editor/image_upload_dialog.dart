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

import '../../services/toast_service.dart';
import '../../utils/dialog_utils.dart';
import '../common/app_bottom_sheet.dart';
import '../media_player/live_photo.dart';
import 'image_compression_strategy.dart';
import 'app_image_editor.dart';
import 'image_privacy_mask_page.dart';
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
  debugMaskPrivacy;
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
    this.debugMaskPrivacy,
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

  Future<void> _maskPrivacy() async {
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
    final result = await (widget.debugMaskPrivacy != null
        ? widget.debugMaskPrivacy!(context, bytes)
        : showImagePrivacyMaskPage(
            context,
            bytes: bytes,
            encodePng: _editorOutputFormat == PhotoOutput.png,
          ));

    if (result != null && mounted) {
      final tempDir = await getTemporaryDirectory();
      final seq = ++_nextDialogTempSeq;
      final maskedPath = p.join(
        tempDir.path,
        'masked_${DateTime.now().microsecondsSinceEpoch}_$seq.$_editorExtension',
      );
      try {
        await _writeOwnedTempBytes(
          maskedPath,
          result,
          writer: widget.debugWriteTempFile,
        );
      } catch (e) {
        if (mounted) {
          ToastService.showError(S.current.imageUpload_processFailed(e.toString()));
        }
        return;
      }
      if (!mounted || _disposed) {
        unawaited(_deleteTempPathsQuietly([maskedPath]));
        return;
      }

      _replaceDerivedPath(maskedPath);
      setState(() {
        _currentImagePath = maskedPath;
        _compressionStrategy = ImageCompressionStrategyFactory.fromPath(
          maskedPath,
        );
      });
      await _loadImageInfo();
    }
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
          ToastService.showError(S.current.imageUpload_processFailed(e.toString()));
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
                        final maxWidth = (previewWidth * dpr)
                            .round()
                            .clamp(128, 1600);
                        final maxHeight = (200 * dpr).round().clamp(128, 1200);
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
                            : (value) => _saveQualityPreference(value.round()),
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

                // 隐私打码与编辑图片按钮
                if (_compressionStrategy.canEdit)
                  Row(
                    children: [
                      Expanded(
                        child: FluxButton(
                          variant: FluxButtonVariant.tonal,
                          onPressed: _isProcessing ? null : _maskPrivacy,
                          style: FluxButtonStyle.fixed(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          icon: AppIcon(AppIcons.privacy, size: 18),
                          child: Text(S.current.imageMask_entryButton),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: FluxButton(
                          variant: FluxButtonVariant.outlined,
                          onPressed: _isProcessing ? null : _editImage,
                          style: FluxButtonStyle.fixed(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          icon: AppIcon(AppIcons.compose, size: 18),
                          child: Text(S.current.imageUpload_editImage),
                        ),
                      ),
                    ],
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

/// 多图上传确认弹框中的单张图片信息
class _MultiImageItem {
  final int sourceIndex;
  final String originalPath;
  String path;
  final String name;
  ImageCompressionStrategy strategy;
  final Set<String> ownedTempPaths = {};
  int? size;
  bool masked = false;

  _MultiImageItem({
    required this.sourceIndex,
    required this.originalPath,
    required this.path,
    required this.name,
    required this.strategy,
  });

  void replaceDerivedPath(String newPath) {
    final previous = path;
    ownedTempPaths.add(newPath);
    if (previous != newPath &&
        previous != originalPath &&
        ownedTempPaths.remove(previous)) {
      unawaited(_deleteTempPathsQuietly([previous]));
    }
  }

  void releaseAllDerived() {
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
  @visibleForTesting
  final Future<String> Function(String sourcePath, int quality)? debugCompress;
  @visibleForTesting
  final Future<void> Function(String path, Uint8List bytes)? debugWriteTempFile;

  const MultiImageUploadDialog({
    super.key,
    required this.imagePaths,
    required this.imageNames,
    this.debugCompress,
    this.debugWriteTempFile,
  });

  @override
  State<MultiImageUploadDialog> createState() => _MultiImageUploadDialogState();
}

class _MultiImageUploadDialogState extends State<MultiImageUploadDialog> {
  static const _qualityPreferenceKey = 'markdown_editor.image_upload_quality';

  final List<_MultiImageItem> _items = [];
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
    for (int i = 0; i < widget.imagePaths.length; i++) {
      final path = widget.imagePaths[i];
      _items.add(
        _MultiImageItem(
          sourceIndex: i,
          originalPath: path,
          path: path,
          name: widget.imageNames[i],
          strategy: ImageCompressionStrategyFactory.fromPath(path),
        ),
      );
    }
    _restoreQualityPreference();
  }

  @override
  void dispose() {
    _disposed = true;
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
      setState(() {
        _quality = savedQuality.clamp(10, 100).toInt();
      });
    }
    await _loadAllSizes();
  }

  Future<void> _loadAllSizes() async {
    for (final item in List.of(_items)) {
      if (!mounted || _disposed) return;
      final file = File(item.path);
      if (await file.exists()) {
        final size = await file.length();
        if (!mounted || _disposed) return;
        if (_items.contains(item)) {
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

  void _removeItem(int index) {
    if (_items.length <= 1) {
      ToastService.showInfo(S.current.imageUpload_keepAtLeastOne);
      return;
    }
    final removed = _items.removeAt(index);
    removed.releaseAllDerived();
    setState(() {});
  }

  Future<void> _showItemActions(int index) async {
    if (_isProcessing) return;
    final item = _items[index];
    if (!item.strategy.canEdit) {
      ToastService.showError(
        S.current.imageUpload_editNotSupported(item.strategy.displayName),
      );
      return;
    }
    final action = await AppBottomSheet.show<String>(
      context: context,
      contentPadding: EdgeInsets.zero,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FluxListRow(
            leading: AppIcon(AppIcons.privacy),
            title: Text(S.current.imageMask_entryButton),
            onTap: () => Navigator.pop(ctx, 'mask'),
          ),
          FluxListRow(
            leading: AppIcon(AppIcons.compose),
            title: Text(S.current.imageUpload_editImage),
            onTap: () => Navigator.pop(ctx, 'edit'),
          ),
        ],
      ),
    );
    if (!mounted || action == null) return;
    if (action == 'mask') {
      await _processItem(index, isMask: true);
    } else if (action == 'edit') {
      await _processItem(index, isMask: false);
    }
  }

  Future<void> _processItem(int index, {required bool isMask}) async {
    final item = _items[index];
    final isPng = p.extension(item.path).toLowerCase() == '.png';
    final bytes = await File(item.path).readAsBytes();
    if (!mounted) return;
    final Uint8List? result = isMask
        ? await showImagePrivacyMaskPage(
            context,
            bytes: bytes,
            encodePng: isPng,
          )
        : await showAppImageEditor(
            context,
            bytes: bytes,
            outputFormat: isPng ? PhotoOutput.png : PhotoOutput.jpg,
          );
    if (result == null || !mounted) return;

    final tempDir = await getTemporaryDirectory();
    final ext = isPng ? 'png' : 'jpg';
    final prefix = isMask ? 'masked' : 'edited';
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
        ToastService.showError(S.current.imageUpload_processFailed(e.toString()));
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
      if (isMask) item.masked = true;
    });
  }

  Future<void> _submit() async {
    setState(() => _isProcessing = true);

    final newlyCompressed = <String>[];
    final staged = <(_MultiImageItem item, String finalPath, String? compressed)>[];
    try {
      await _saveQualityPreference(_quality);

      for (final item in List.of(_items)) {
        final compressedPath = widget.debugCompress != null
            ? await widget.debugCompress!(item.path, _quality)
            : await item.strategy.compress(item.path, _quality);
        final created = compressedPath != item.path &&
                compressedPath != item.originalPath
            ? compressedPath
            : null;
        if (created != null) {
          newlyCompressed.add(created);
        }
        staged.add((item, compressedPath, created));
      }

      if (!mounted || _disposed) {
        if (newlyCompressed.isNotEmpty) {
          unawaited(_deleteTempPathsQuietly(newlyCompressed));
        }
        return;
      }

      final results = <ImageUploadResult>[];
      for (final (item, finalPath, created) in staged) {
        if (created != null) {
          item.replaceDerivedPath(created);
          item.path = created;
        }
        final handedOff = item.ownedTempPaths.toList();
        item.ownedTempPaths.clear();
        results.add(
          ImageUploadResult(
            path: finalPath,
            originalName: item.name,
            sourceIndex: item.sourceIndex,
            ownedTempPaths: handedOff,
          ),
        );
      }

      _submitted = true;
      Navigator.of(context).pop(results);
    } catch (e) {
      if (newlyCompressed.isNotEmpty) {
        unawaited(_deleteTempPathsQuietly(newlyCompressed));
      }
      if (!mounted) return;
      ToastService.showError(S.current.imageUpload_processFailed(e.toString()));
      setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final screenHeight = MediaQuery.sizeOf(context).height;
    final dpr = MediaQuery.devicePixelRatioOf(context);
    final textScale = MediaQuery.textScalerOf(context).scale(14) / 14;
    _scheduleFooterMeasure();

    return _enterToSubmit(
      onSubmit: _isProcessing ? null : _submit,
      child: FluxAlertDialog(
        title: Text(S.current.imageUpload_multiTitle(_items.length)),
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
                  (_items.length >= 3 ? 4.0 + 20.0 * textScale : 0.0);
              final footerHeight =
                  _measuredFooterHeight ?? estimatedFooterHeight;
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
              final thumbnailTargetExtent = (tileExtent * dpr).round().clamp(
                64,
                1024,
              );

              // 缩略图网格与下方质量/提示控件共享同一有界 CustomScrollView 视口：
              // 少图时按自然高度紧凑贴合，多图时 SliverGrid 按需虚拟化，
              // 低高度横屏与大字体下整体可平滑滚动且零溢出。
              return SizedBox(
                height: viewportHeight,
                child: CustomScrollView(
                  primary: false,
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
                      itemBuilder: (context, index) {
                        final item = _items[index];
                        return Stack(
                          fit: StackFit.expand,
                          children: [
                            GestureDetector(
                              onTap: _isProcessing
                                  ? null
                                  : () => _showItemActions(index),
                              child: Container(
                                decoration: ShapeDecoration(
                                  color:
                                      theme.colorScheme.surfaceContainerHighest,
                                  shape: RoundedSuperellipseBorder(
                                    borderRadius: context.shapes.borderRadius(
                                      8,
                                    ),
                                  ),
                                ),
                                clipBehavior: Clip.antiAlias,
                                child: Image(
                                  image: AdaptiveFileImage(
                                    File(item.path),
                                    targetWidth: thumbnailTargetExtent,
                                    targetHeight: thumbnailTargetExtent,
                                    mode: AdaptiveImageDownsampleMode.cover,
                                  ),
                                  fit: BoxFit.cover,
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
                            // 已打码角标
                            if (item.masked)
                              Positioned(
                                top: 2,
                                left: 2,
                                child: Container(
                                  padding: const EdgeInsets.all(3),
                                  decoration: ShapeDecoration(
                                    color: theme.colorScheme.primary,
                                    shape: RoundedSuperellipseBorder(
                                      borderRadius: context.shapes.borderRadius(
                                        8,
                                      ),
                                    ),
                                  ),
                                  child: AppIcon(
                                    AppIcons.privacy,
                                    size: 12,
                                    color: theme.colorScheme.onPrimary,
                                  ),
                                ),
                              ),
                            // 删除按钮
                            Positioned(
                              top: 2,
                              right: 2,
                              child: GestureDetector(
                                onTap: _isProcessing
                                    ? null
                                    : () => _removeItem(index),
                                child: Container(
                                  padding: const EdgeInsets.all(2),
                                  decoration: ShapeDecoration(
                                    color: FluxSwatches.black54,
                                    shape: RoundedSuperellipseBorder(
                                      borderRadius: context.shapes.borderRadius(
                                        12,
                                      ),
                                    ),
                                  ),
                                  child: AppIcon(
                                    AppIcons.close,
                                    size: 16,
                                    color: FluxSwatches.white,
                                  ),
                                ),
                              ),
                            ),
                            // 文件大小标签
                            if (item.size != null)
                              Positioned(
                                bottom: 2,
                                left: 2,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 4,
                                    vertical: 1,
                                  ),
                                  decoration: ShapeDecoration(
                                    color: FluxSwatches.black54,
                                    shape: RoundedSuperellipseBorder(
                                      borderRadius: context.shapes.borderRadius(
                                        4,
                                      ),
                                    ),
                                  ),
                                  child: Text(
                                    _formatFileSize(item.size!),
                                    style: const TextStyle(
                                      color: FluxSwatches.white,
                                      fontSize: 10,
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        );
                      },
                    ),
                    SliverToBoxAdapter(
                      child: KeyedSubtree(
                        key: _footerKey,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const SizedBox(height: 8),
                            Text(
                              S.current.imageMask_multiTapHint,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                            const SizedBox(height: 12),

                            // 压缩质量滑块
                            Row(
                              children: [
                                ConstrainedBox(
                                  constraints: BoxConstraints(
                                    maxWidth: gridWidth * 0.45,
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
                                    onChangeEnd: _isProcessing
                                        ? null
                                        : (value) => _saveQualityPreference(
                                            value.round(),
                                          ),
                                    onChanged: _isProcessing
                                        ? null
                                        : (value) {
                                            setState(() {
                                              _quality = value.round();
                                            });
                                          },
                                  ),
                                ),
                                ConstrainedBox(
                                  constraints: const BoxConstraints(
                                    minWidth: 48,
                                  ),
                                  child: Text(
                                    '$_quality%',
                                    style: theme.textTheme.bodyMedium?.copyWith(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),

                            // 总大小信息（大字体/窄屏自动折行避免横向溢出）
                            if (_totalOriginalSize > 0)
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  vertical: 8,
                                ),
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
                                      S.current.imageUpload_totalOriginalSize(
                                        _formatFileSize(_totalOriginalSize),
                                      ),
                                      style: theme.textTheme.bodySmall
                                          ?.copyWith(
                                            color: theme.colorScheme.outline,
                                          ),
                                    ),
                                    if (_quality < 100) ...[
                                      AppIcon(
                                        AppIcons.forward,
                                        size: 14,
                                        color: theme.colorScheme.outline,
                                      ),
                                      Text(
                                        S.current
                                            .imageUpload_totalEstimatedSize(
                                              _formatFileSize(
                                                _totalEstimatedSize,
                                              ),
                                            ),
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: theme.colorScheme.primary,
                                              fontWeight: FontWeight.w500,
                                            ),
                                      ),
                                    ],
                                  ],
                                ),
                              ),

                            // ≥3 张自动 grid 提示
                            if (_items.length >= 3)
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
                                        style: theme.textTheme.bodySmall
                                            ?.copyWith(
                                              color: context.emphasis.accent,
                                            ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              );
            },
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
                : Text(S.current.imageUpload_uploadCount(_items.length)),
          ),
        ],
      ),
    );
  }
}

/// 显示多图上传确认弹框
Future<List<ImageUploadResult>?> showMultiImageUploadDialog(
  BuildContext context, {
  required List<String> imagePaths,
  required List<String> imageNames,
}) {
  return showAppDialog<List<ImageUploadResult>>(
    context: context,
    barrierDismissible: false,
    builder: (context) =>
        MultiImageUploadDialog(imagePaths: imagePaths, imageNames: imageNames),
  );
}
