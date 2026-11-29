import 'package:common_ui/common_ui.dart';

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:app_icons/app_icons.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:pro_image_editor/pro_image_editor.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/toast_service.dart';
import '../../utils/dialog_utils.dart';
import '../common/app_bottom_sheet.dart';
import '../media_player/live_photo.dart';
import 'image_compression_strategy.dart';
import 'app_image_editor.dart';
import 'image_privacy_mask_page.dart';
import '../../../../../l10n/s.dart';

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

/// 图片上传确认弹框结果
class ImageUploadResult {
  /// 处理后的图片路径
  final String path;

  /// 原始文件名
  final String originalName;

  /// 选择静态上传、编辑或打码后为空，不携带原视频。
  final String? motionPath;

  ImageUploadResult({
    required this.path,
    required this.originalName,
    this.motionPath,
  });
}

/// 图片上传确认弹框
class ImageUploadDialog extends StatefulWidget {
  final String imagePath;
  final String? imageName;
  final String? motionPath;
  final bool allowMotion;

  const ImageUploadDialog({
    super.key,
    required this.imagePath,
    this.imageName,
    this.motionPath,
    this.allowMotion = true,
  });

  @override
  State<ImageUploadDialog> createState() => _ImageUploadDialogState();
}

class _ImageUploadDialogState extends State<ImageUploadDialog> {
  static const _qualityPreferenceKey = 'markdown_editor.image_upload_quality';

  late String _currentImagePath;
  late ImageCompressionStrategy _compressionStrategy;
  int _quality = 85;
  int? _originalSize;
  int? _estimatedSize;
  bool _isProcessing = false;
  bool _uploadAsLive = true;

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
    final result = await showImagePrivacyMaskPage(
      context,
      bytes: bytes,
      encodePng: _editorOutputFormat == OutputFormat.png,
    );

    if (result != null && mounted) {
      final tempDir = await getTemporaryDirectory();
      final maskedPath = p.join(
        tempDir.path,
        'masked_${DateTime.now().millisecondsSinceEpoch}.$_editorExtension',
      );
      await File(maskedPath).writeAsBytes(result);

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
    final result = await showAppImageEditor(
      context,
      bytes: bytes,
      outputFormat: _editorOutputFormat,
    );

    if (result != null && mounted) {
      // 保存编辑后的图片到临时文件
      final tempDir = await getTemporaryDirectory();
      final editedPath = p.join(
        tempDir.path,
        'edited_${DateTime.now().millisecondsSinceEpoch}.$_editorExtension',
      );
      await File(editedPath).writeAsBytes(result);

      setState(() {
        _currentImagePath = editedPath;
        _compressionStrategy = ImageCompressionStrategyFactory.fromPath(
          editedPath,
        );
      });
      await _loadImageInfo();
    }
  }

  OutputFormat get _editorOutputFormat {
    if (p.extension(_currentImagePath).toLowerCase() == '.png') {
      return OutputFormat.png;
    }
    return OutputFormat.jpg;
  }

  String get _editorExtension =>
      _editorOutputFormat == OutputFormat.png ? 'png' : 'jpg';

  Future<String> _compressImage() async {
    return _compressionStrategy.compress(_currentImagePath, _quality);
  }

  Future<void> _submit() async {
    setState(() => _isProcessing = true);

    try {
      await _saveQualityPreference(_quality);
      final compressedPath = await _compressImage();

      if (!mounted) return;

      Navigator.of(context).pop(
        ImageUploadResult(
          path: compressedPath,
          originalName: widget.imageName ?? p.basename(widget.imagePath),
          motionPath: _hasMotion ? widget.motionPath : null,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ToastService.showError(S.current.imageUpload_processFailed(e.toString()));
      setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return _enterToSubmit(
      onSubmit: _isProcessing ? null : _submit,
      child: AlertDialog(
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        title: Text(S.current.imageUpload_confirmTitle),
        content: SizedBox(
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
                    child: Image.file(
                      File(_currentImagePath),
                      fit: BoxFit.contain,
                      errorBuilder: (context, error, stackTrace) {
                        return Center(
                          child: Icon(
                            Symbols.broken_image_rounded,
                            size: 48,
                            color: theme.colorScheme.outline,
                          ),
                        );
                      },
                    ),
                  ),
                const SizedBox(height: 16),

                if (_canUploadLive)
                  M3eSwitchListTile(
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
                      child: Slider(
                        value: _quality.toDouble(),
                        min: 10,
                        max: 100,
                        divisions: 18,
                        label: '$_quality%',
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
                        Icon(
                          Symbols.photo_size_select_large_rounded,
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
                          Icon(
                            Symbols.arrow_forward_rounded,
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
                        child: FilledButton.tonalIcon(
                          onPressed: _isProcessing ? null : _maskPrivacy,
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          icon: const Icon(
                            Symbols.shield_lock_rounded,
                            size: 18,
                          ),
                          label: Text(S.current.imageMask_entryButton),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: OutlinedButton.icon(
                          onPressed: _isProcessing ? null : _editImage,
                          style: OutlinedButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                          ),
                          icon: const Icon(Symbols.edit_rounded, size: 18),
                          label: Text(S.current.imageUpload_editImage),
                        ),
                      ),
                    ],
                  )
                else
                  OutlinedButton.icon(
                    onPressed: null,
                    icon: const Icon(Symbols.edit_rounded),
                    label: Text(S.current.imageUpload_editNotSupportedLabel),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: _isProcessing ? null : () => Navigator.of(context).pop(),
            child: Text(S.current.common_cancel),
          ),
          FilledButton(
            onPressed: _isProcessing ? null : _submit,
            child: _isProcessing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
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
  String path;
  final String name;
  ImageCompressionStrategy strategy;
  int? size;
  bool masked = false;

  _MultiImageItem({
    required this.path,
    required this.name,
    required this.strategy,
  });
}

/// 多图上传确认弹框
class MultiImageUploadDialog extends StatefulWidget {
  final List<String> imagePaths;
  final List<String> imageNames;

  const MultiImageUploadDialog({
    super.key,
    required this.imagePaths,
    required this.imageNames,
  });

  @override
  State<MultiImageUploadDialog> createState() => _MultiImageUploadDialogState();
}

class _MultiImageUploadDialogState extends State<MultiImageUploadDialog> {
  static const _qualityPreferenceKey = 'markdown_editor.image_upload_quality';

  final List<_MultiImageItem> _items = [];
  int _quality = 85;
  bool _isProcessing = false;

  @override
  void initState() {
    super.initState();
    for (int i = 0; i < widget.imagePaths.length; i++) {
      final path = widget.imagePaths[i];
      _items.add(
        _MultiImageItem(
          path: path,
          name: widget.imageNames[i],
          strategy: ImageCompressionStrategyFactory.fromPath(path),
        ),
      );
    }
    _restoreQualityPreference();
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
    for (final item in _items) {
      final file = File(item.path);
      if (await file.exists()) {
        item.size = await file.length();
      }
    }
    if (mounted) setState(() {});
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
    setState(() => _items.removeAt(index));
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
          ListTile(
            leading: const Icon(Symbols.shield_lock_rounded),
            title: Text(S.current.imageMask_entryButton),
            onTap: () => Navigator.pop(ctx, 'mask'),
          ),
          ListTile(
            leading: const Icon(Symbols.edit_rounded),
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
            outputFormat: isPng ? OutputFormat.png : OutputFormat.jpg,
          );
    if (result == null || !mounted) return;

    final tempDir = await getTemporaryDirectory();
    final ext = isPng ? 'png' : 'jpg';
    final prefix = isMask ? 'masked' : 'edited';
    final outPath = p.join(
      tempDir.path,
      '${prefix}_${DateTime.now().millisecondsSinceEpoch}_$index.$ext',
    );
    await File(outPath).writeAsBytes(result);
    final newSize = await File(outPath).length();
    if (!mounted) return;
    setState(() {
      item.path = outPath;
      item.strategy = ImageCompressionStrategyFactory.fromPath(outPath);
      item.size = newSize;
      if (isMask) item.masked = true;
    });
  }

  Future<void> _submit() async {
    setState(() => _isProcessing = true);

    try {
      await _saveQualityPreference(_quality);

      final results = <ImageUploadResult>[];
      for (final item in _items) {
        final compressedPath = await item.strategy.compress(
          item.path,
          _quality,
        );
        results.add(
          ImageUploadResult(path: compressedPath, originalName: item.name),
        );
      }

      if (!mounted) return;
      Navigator.of(context).pop(results);
    } catch (e) {
      if (!mounted) return;
      ToastService.showError(S.current.imageUpload_processFailed(e.toString()));
      setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return _enterToSubmit(
      onSubmit: _isProcessing ? null : _submit,
      child: AlertDialog(
        title: Text(S.current.imageUpload_multiTitle(_items.length)),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // 缩略图网格
                GridView.builder(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: 3,
                    crossAxisSpacing: 8,
                    mainAxisSpacing: 8,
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
                              color: theme.colorScheme.surfaceContainerHighest,
                              shape: RoundedSuperellipseBorder(
                                borderRadius: context.shapes.borderRadius(8),
                              ),
                            ),
                            clipBehavior: Clip.antiAlias,
                            child: Image.file(
                              File(item.path),
                              fit: BoxFit.cover,
                              errorBuilder: (context, error, stackTrace) {
                                return Center(
                                  child: Icon(
                                    Symbols.broken_image_rounded,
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
                                  borderRadius: context.shapes.borderRadius(8),
                                ),
                              ),
                              child: Icon(
                                Symbols.shield_lock_rounded,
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
                                color: Colors.black54,
                                shape: RoundedSuperellipseBorder(
                                  borderRadius: context.shapes.borderRadius(12),
                                ),
                              ),
                              child: const Icon(
                                Symbols.close_rounded,
                                size: 16,
                                color: Colors.white,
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
                                color: Colors.black54,
                                shape: RoundedSuperellipseBorder(
                                  borderRadius: context.shapes.borderRadius(4),
                                ),
                              ),
                              child: Text(
                                _formatFileSize(item.size!),
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                ),
                              ),
                            ),
                          ),
                      ],
                    );
                  },
                ),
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
                    Text(
                      S.current.imageUpload_compressionQuality,
                      style: theme.textTheme.bodyMedium,
                    ),
                    Expanded(
                      child: Slider(
                        value: _quality.toDouble(),
                        min: 10,
                        max: 100,
                        divisions: 18,
                        label: '$_quality%',
                        onChangeEnd: _isProcessing
                            ? null
                            : (value) => _saveQualityPreference(value.round()),
                        onChanged: _isProcessing
                            ? null
                            : (value) {
                                setState(() {
                                  _quality = value.round();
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

                // 总大小信息
                if (_totalOriginalSize > 0)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Row(
                      children: [
                        Icon(
                          Symbols.photo_size_select_large_rounded,
                          size: 16,
                          color: theme.colorScheme.outline,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          S.current.imageUpload_totalOriginalSize(
                            _formatFileSize(_totalOriginalSize),
                          ),
                          style: theme.textTheme.bodySmall?.copyWith(
                            color: theme.colorScheme.outline,
                          ),
                        ),
                        if (_quality < 100) ...[
                          const SizedBox(width: 8),
                          Icon(
                            Symbols.arrow_forward_rounded,
                            size: 14,
                            color: theme.colorScheme.outline,
                          ),
                          const SizedBox(width: 8),
                          Text(
                            S.current.imageUpload_totalEstimatedSize(
                              _formatFileSize(_totalEstimatedSize),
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

                // ≥3 张自动 grid 提示
                if (_items.length >= 3)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Row(
                      children: [
                        Icon(
                          Symbols.grid_view_rounded,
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
          ),
        ),
        actions: [
          TextButton(
            onPressed: _isProcessing ? null : () => Navigator.of(context).pop(),
            child: Text(S.current.common_cancel),
          ),
          FilledButton(
            onPressed: _isProcessing ? null : _submit,
            child: _isProcessing
                ? const SizedBox(
                    width: 16,
                    height: 16,
                    child: CircularProgressIndicator(strokeWidth: 2),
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
