import 'dart:io';

import 'package:common_ui/common_ui.dart';
import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:app_icons/app_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show FluxdoRenderIcons;
import 'package:path_provider/path_provider.dart';

import '../../providers/preferences_provider.dart';
import '../../services/discourse/discourse_service.dart';
import '../../l10n/s.dart';
import '../../services/toast_service.dart';
import 'share_preview_sheet.dart';
import '../../utils/screenshot_utils.dart';
import 'ai_share_image_widget.dart';
import 'share_image_preview.dart';

/// AI 图片预览沿用分享面板，另提供回复话题操作。
class AiShareImagePreview extends ConsumerStatefulWidget {
  /// AI 消息列表（按时间正序）
  final List<AiChatMessage> messages;

  /// 话题标题
  final String topicTitle;

  /// 话题 ID
  final int topicId;

  /// 话题 slug
  final String? topicSlug;

  /// 回复话题回调（传入上传后的图片 markdown）
  final void Function(String imageMarkdown)? onReplyToTopic;

  const AiShareImagePreview({
    super.key,
    required this.messages,
    required this.topicTitle,
    required this.topicId,
    this.topicSlug,
    this.onReplyToTopic,
  });

  /// 显示预览 Sheet（单条消息）
  static Future<void> show(
    BuildContext context, {
    required AiChatMessage message,
    required String topicTitle,
    required int topicId,
    String? topicSlug,
    void Function(String imageMarkdown)? onReplyToTopic,
  }) {
    return showMessages(
      context,
      messages: [message],
      topicTitle: topicTitle,
      topicId: topicId,
      topicSlug: topicSlug,
      onReplyToTopic: onReplyToTopic,
    );
  }

  /// 显示预览 Sheet（多条消息）
  static Future<void> showMessages(
    BuildContext context, {
    required List<AiChatMessage> messages,
    required String topicTitle,
    required int topicId,
    String? topicSlug,
    void Function(String imageMarkdown)? onReplyToTopic,
  }) {
    return showSharePreview<void>(
      context,
      (_) => AiShareImagePreview(
        messages: messages,
        topicTitle: topicTitle,
        topicId: topicId,
        topicSlug: topicSlug,
        onReplyToTopic: onReplyToTopic,
      ),
    );
  }

  @override
  ConsumerState<AiShareImagePreview> createState() =>
      _AiShareImagePreviewState();
}

class _AiShareImagePreviewState extends ConsumerState<AiShareImagePreview> {
  final GlobalKey _repaintBoundaryKey = GlobalKey();
  SharePreviewAction? _action;
  bool _isReplying = false;
  late ShareImageTheme _selectedTheme;

  @override
  void initState() {
    super.initState();
    final savedIndex = ref.read(preferencesProvider).shareImageThemeIndex;
    _selectedTheme = ShareImageTheme.fromIndex(savedIndex);
  }

  void _selectTheme(ShareImageTheme theme) {
    setState(() => _selectedTheme = theme);
    ref.read(preferencesProvider.notifier).setShareImageThemeIndex(theme.index);
  }

  FluxThemeData _buildThemeData(FluxThemeData currentTheme) {
    final brightness = _selectedTheme.isDark
        ? Brightness.dark
        : Brightness.light;
    return FluxThemeData.standard(
      brightness: brightness,
      extensions: [?currentTheme.extension<FluxdoRenderIcons>()],
      colorScheme: buildSeedPalette(
        seedColor: currentTheme.colorScheme.primary,
        brightness: brightness,
      ),
    );
  }

  Future<Uint8List?> _captureImage() async {
    await Future.delayed(const Duration(milliseconds: 50));
    return ScreenshotUtils.captureWidget(_repaintBoundaryKey);
  }

  Future<void> _export(SharePreviewAction action) async {
    if (_anyLoading) return;
    final l10n = context.l10n;
    setState(() => _action = action);
    try {
      final bytes = await _captureImage();
      if (!mounted || ModalRoute.isCurrentOf(context) == false) return;
      if (bytes == null) {
        ToastService.showError(l10n.share_screenshotFailed);
        return;
      }
      await action.exportImage(bytes, l10n);
    } catch (e) {
      debugPrint('[AiShareImagePreview] $action error: $e');
      if (mounted) ToastService.showError(action.failureMessage(l10n));
    } finally {
      if (mounted) setState(() => _action = null);
    }
  }

  /// 回复话题：截图 → 上传 → 回调
  Future<void> _replyToTopic() async {
    if (_anyLoading || widget.onReplyToTopic == null) return;
    setState(() => _isReplying = true);

    try {
      final bytes = await _captureImage();
      if (bytes == null) throw Exception(S.current.share_screenshotFailed);

      // 保存到临时文件
      final tempDir = await getTemporaryDirectory();
      final fileName = 'ai_reply_${DateTime.now().millisecondsSinceEpoch}.png';
      final tempFile = File('${tempDir.path}/$fileName');
      await tempFile.writeAsBytes(bytes);

      // 上传到 Discourse
      final service = DiscourseService();
      final uploadResult = await service.uploadImage(tempFile.path);
      final imageMarkdown = uploadResult.toMarkdown(
        alt: S.current.share_aiReplyAlt,
      );

      if (mounted) {
        // 关闭预览页
        Navigator.pop(context);
        // 通过回调传递图片 markdown
        widget.onReplyToTopic!(imageMarkdown);
      }
    } catch (e) {
      debugPrint('[AiShareImagePreview] replyToTopic error: $e');
      if (mounted) {
        ToastService.showError(S.current.share_uploadFailed);
      }
    } finally {
      if (mounted) setState(() => _isReplying = false);
    }
  }

  bool get _anyLoading => _action != null || _isReplying;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final l10n = context.l10n;
    return SharePreviewSheet(
      title: Text(
        widget.messages.length > 1
            ? l10n.share_exportChatImage
            : l10n.share_exportImage,
      ),
      busy: _action,
      onExport: _anyLoading ? null : _export,
      reply: widget.onReplyToTopic == null
          ? null
          : FluxButton(
              variant: FluxButtonVariant.tonal,
              onPressed: _anyLoading ? null : _replyToTopic,
              icon: _isReplying
                  ? const FluxSpinner(size: 18)
                  : AppIcon(AppIcons.reply, size: 18),
              child: Text(
                _isReplying ? l10n.share_uploading : l10n.share_replyToTopic,
              ),
            ),
      preview: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Container(
            decoration: ShapeDecoration(
              shadows: [
                BoxShadow(
                  color: FluxSwatches.black.withValues(alpha: 0.1),
                  blurRadius: 20,
                  offset: const Offset(0, 4),
                ),
              ],
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(12),
              ),
            ),
            clipBehavior: Clip.antiAlias,
            child: FluxTheme(
              data: _buildThemeData(theme),
              child: AiShareImageWidget(
                messages: widget.messages,
                topicTitle: widget.topicTitle,
                topicId: widget.topicId,
                topicSlug: widget.topicSlug,
                repaintBoundaryKey: _repaintBoundaryKey,
                shareTheme: _selectedTheme,
              ),
            ),
          ),
        ),
      ),
      options: (side, compact) => SingleChildScrollView(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest.withValues(
              alpha: 0.5,
            ),
          ),
          child: Wrap(
            alignment: WrapAlignment.spaceEvenly,
            runSpacing: 8,
            spacing: 8,
            children: ShareImageTheme.values.map((t) {
              final isSelected = t == _selectedTheme;
              return GestureDetector(
                onTap: _anyLoading ? null : () => _selectTheme(t),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 36,
                      height: 36,
                      decoration: BoxDecoration(
                        color: t.bgColor,
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: isSelected
                              ? theme.colorScheme.primary
                              : theme.colorScheme.outline.withValues(
                                  alpha: 0.3,
                                ),
                          width: isSelected ? 2.5 : 1,
                        ),
                        boxShadow: isSelected
                            ? [
                                BoxShadow(
                                  color: theme.colorScheme.primary.withValues(
                                    alpha: 0.3,
                                  ),
                                  blurRadius: 8,
                                ),
                              ]
                            : null,
                      ),
                      child: isSelected
                          ? AppIcon(
                              AppIcons.check,
                              size: 18,
                              color: t.isDark
                                  ? FluxSwatches.white
                                  : FluxSwatches.black87,
                            )
                          : null,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      t.name,
                      style: TextStyle(
                        fontSize: 10,
                        color: isSelected
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurfaceVariant,
                        fontWeight: isSelected
                            ? FontWeight.w500
                            : FontWeight.normal,
                      ),
                    ),
                  ],
                ),
              );
            }).toList(),
          ),
        ),
      ),
    );
  }
}
