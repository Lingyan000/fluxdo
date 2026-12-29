import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:common_ui/common_ui.dart';
import 'package:ai_model_manager/ai_model_manager.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart';
import 'package:app_icons/app_icons.dart';
import 'package:image_picker/image_picker.dart';

import '../../../l10n/s.dart';
import 'ai_chat_message_item.dart'
    show
        AiAdaptiveResizeImage,
        AiBase64ImageCache,
        AiBase64ImageView,
        AiImageResizeMode;

/// 输入框 onSend 回调，携带文本和可选附件
typedef AiChatInputSend = void Function(
  String text,
  List<AiChatAttachment> attachments,
);

/// AI 聊天输入框
///
/// 设计参考 Kelivo：输入框上方一行附件预览，下方一行只剩 + 号 / 发送按钮。
/// 拍照、相册、切生图全部收纳到 + 号点击后**内嵌展开**的工具区（不弹 sheet）。
class AiChatInput extends StatefulWidget {
  final bool isGenerating;
  final AiChatInputSend onSend;
  final VoidCallback onStop;
  final VoidCallback? onEscape;

  /// 是否启用图片附件功能（取决于当前模型是否支持多模态）
  ///
  /// false 时 + 号菜单里的「拍照」「相册」会 dim/不可用
  final bool allowAttachments;

  /// 是否当前在图像生成模式（用于 + 号菜单的"切生图"卡片激活态）
  final bool isImageMode;

  /// 用户配了图像模型时为 true
  final bool canEnterImageMode;

  /// 点击 + 号菜单中"切生图"卡片时的回调
  final VoidCallback? onToggleImageMode;

  /// 底部行最左侧的模型按钮（圆形 logo），父级传入
  final Widget? modelButton;

  /// 思考深度按钮（灯泡图标），父级传入
  final Widget? thinkingButton;

  /// 仅供单测注入初始待发送附件以验证预览缩略图缓存与下采样行为。
  @visibleForTesting
  final List<AiChatAttachment> debugInitialAttachments;

  const AiChatInput({
    super.key,
    required this.isGenerating,
    required this.onSend,
    required this.onStop,
    this.onEscape,
    this.allowAttachments = true,
    this.isImageMode = false,
    this.canEnterImageMode = false,
    this.onToggleImageMode,
    this.modelButton,
    this.thinkingButton,
    this.debugInitialAttachments = const [],
  });

  @override
  State<AiChatInput> createState() => _AiChatInputState();
}

class _AiChatInputState extends State<AiChatInput> {
  final _controller = TextEditingController();
  late final FocusNode _focusNode;
  final _picker = ImagePicker();

  final List<AiChatAttachment> _pendingAttachments = [];

  /// 工具区是否展开（+ 号点击切换）
  bool _toolsExpanded = false;

  bool get _canSend =>
      _controller.text.trim().isNotEmpty || _pendingAttachments.isNotEmpty;

  @override
  void initState() {
    super.initState();
    _focusNode = FocusNode(onKeyEvent: _handleKeyEvent);
    if (widget.debugInitialAttachments.isNotEmpty) {
      _pendingAttachments.addAll(widget.debugInitialAttachments);
    }
  }

  KeyEventResult _handleKeyEvent(FocusNode _, KeyEvent event) {
    if (event is KeyDownEvent &&
        event.logicalKey == LogicalKeyboardKey.escape &&
        widget.onEscape != null) {
      widget.onEscape!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _handleSend() {
    final text = _controller.text.trim();
    if (text.isEmpty && _pendingAttachments.isEmpty) return;
    final attachments = List<AiChatAttachment>.unmodifiable(
      _pendingAttachments,
    );
    widget.onSend(text, attachments);
    _controller.clear();
    setState(_pendingAttachments.clear);
  }

  /// 必须通过 static 方法调用 Isolate.run，避免实例方法闭包隐式捕获
  /// `_AiChatInputState`（含不可跨 Isolate 发送的控制器/节点字段）。
  static Future<String> _encodePickedImageBase64InIsolate(Uint8List bytes) =>
      Isolate.run(() => base64Encode(bytes));

  Future<void> _pickImage(ImageSource source) async {
    try {
      final picked = await _picker.pickImage(
        source: source,
        maxWidth: 2048,
        maxHeight: 2048,
        imageQuality: 85,
      );
      if (picked == null || !mounted) return;
      final bytes = await File(picked.path).readAsBytes();
      if (!mounted) return;
      final encoded = bytes.lengthInBytes >= 64 * 1024
          ? await _encodePickedImageBase64InIsolate(bytes)
          : base64Encode(bytes);
      if (!mounted) return;
      AiBase64ImageCache.instance.put(encoded, bytes);
      setState(() {
        _pendingAttachments.add(
          AiChatAttachment(
            mimeType: _inferMimeType(picked.path),
            base64Data: encoded,
          ),
        );
      });
    } catch (_) {
      // 用户取消或权限被拒，静默处理
    }
  }

  void _toggleTools() {
    setState(() => _toolsExpanded = !_toolsExpanded);
  }

  String _inferMimeType(String path) {
    final ext = path.toLowerCase().split('.').last;
    return switch (ext) {
      'png' => 'image/png',
      'gif' => 'image/gif',
      'webp' => 'image/webp',
      _ => 'image/jpeg',
    };
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final bottomPadding = MediaQuery.paddingOf(context).bottom;
    final canPickImage = widget.allowAttachments && !widget.isGenerating;

    return Container(
      padding: EdgeInsets.only(
        left: 12,
        right: 8,
        top: 8,
        bottom: 4 + bottomPadding,
      ),
      decoration: ShapeDecoration(
        color: theme.colorScheme.surfaceContainerLow,
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.vertical(top: context.shapes.radius(16)),
        ),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 待发送附件预览
          if (_pendingAttachments.isNotEmpty) ...[
            SizedBox(
              height: 64,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: _pendingAttachments.length,
                separatorBuilder: (_, _) => const SizedBox(width: 6),
                itemBuilder: (context, index) {
                  final att = _pendingAttachments[index];
                  return _PendingAttachmentTile(
                    attachment: att,
                    onRemove: () =>
                        setState(() => _pendingAttachments.removeAt(index)),
                  );
                },
              ),
            ),
            const SizedBox(height: 6),
          ],
          // 输入框
          FluxTextField(
            controller: _controller,
            focusNode: _focusNode,
            maxLines: 5,
            minLines: 1,
            textInputAction: TextInputAction.newline,
            decoration: FluxInputDecoration(
              hintText: context.l10n.ai_inputHint,
              hintStyle: TextStyle(
                color: theme.colorScheme.onSurfaceVariant.withValues(
                  alpha: 0.5,
                ),
              ),
              border: FluxOutlineBorder(
                borderRadius: context.shapes.borderRadius(20),
                borderSide: BorderSide.none,
              ),
              enabledBorder: FluxOutlineBorder(
                borderRadius: context.shapes.borderRadius(20),
                borderSide: BorderSide.none,
              ),
              focusedBorder: FluxOutlineBorder(
                borderRadius: context.shapes.borderRadius(20),
                borderSide: BorderSide.none,
              ),
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 16,
                vertical: 10,
              ),
              isDense: true,
              filled: true,
              fillColor: theme.colorScheme.surface,
              hoverColor: FluxSwatches.transparent,
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 4),
          // 底部栏：左侧模型 logo 按钮，右侧 [+] [发送/停止]
          Row(
            children: [
              if (widget.modelButton != null) widget.modelButton!,
              if (widget.thinkingButton != null) ...[
                const SizedBox(width: 4),
                widget.thinkingButton!,
              ],
              const Spacer(),
              // + 号：默认无背景，只 hover/按下时才有色调；展开时旋转成 ×。
              // 尺寸跟发送按钮对齐（36×36 + icon 20）
              FluxIconButton(
                onPressed: widget.isGenerating ? null : _toggleTools,
                icon: AnimatedRotation(
                  turns: _toolsExpanded ? 0.125 : 0,
                  duration: const Duration(milliseconds: 200),
                  child: AppIcon(AppIcons.add, size: 20),
                ),
                label: _toolsExpanded
                    ? context.l10n.common_close
                    : context.l10n.ai_toolsTooltip,
                style: FluxButtonStyle.fixed(
                  minimumSize: const Size(36, 36),
                  padding: EdgeInsets.zero,
                ),
                color: _toolsExpanded
                    ? theme.colorScheme.primary
                    : theme.colorScheme.onSurfaceVariant,
              ),
              const SizedBox(width: 6),
              widget.isGenerating
                  ? FluxIconButton(
                      variant: FluxButtonVariant.filled,
                      onPressed: widget.onStop,
                      icon: AppIcon(AppIcons.stop, size: 20),
                      style: FluxButtonStyle.fixed(
                        backgroundColor: theme.colorScheme.errorContainer,
                        foregroundColor: theme.colorScheme.onErrorContainer,
                        minimumSize: const Size(36, 36),
                        padding: EdgeInsets.zero,
                      ),
                      label: context.l10n.ai_stopGenerate,
                    )
                  : FluxIconButton(
                      variant: FluxButtonVariant.filled,
                      onPressed: _canSend ? _handleSend : null,
                      icon: AppIcon(AppIcons.up, size: 20),
                      style: FluxButtonStyle.fixed(
                        backgroundColor: _canSend
                            ? theme.colorScheme.primary
                            : theme.colorScheme.onSurface.withValues(
                                alpha: 0.1,
                              ),
                        foregroundColor: _canSend
                            ? theme.colorScheme.onPrimary
                            : theme.colorScheme.onSurfaceVariant.withValues(
                                alpha: 0.4,
                              ),
                        minimumSize: const Size(36, 36),
                        padding: EdgeInsets.zero,
                      ),
                      label: context.l10n.ai_sendTooltip,
                    ),
            ],
          ),
          // 工具区：默认折叠，+ 号点击展开 → 拍照 / 相册 / 切生图
          AnimatedSize(
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: _toolsExpanded
                ? Padding(
                    padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
                    child: Row(
                      children: [
                        _ToolCard(
                          icon: AppIcons.camera,
                          label: context.l10n.ai_toolsCamera,
                          onTap: canPickImage
                              ? () {
                                  setState(() => _toolsExpanded = false);
                                  _pickImage(ImageSource.camera);
                                }
                              : null,
                        ),
                        const SizedBox(width: 10),
                        _ToolCard(
                          icon: AppIcons.gallery,
                          label: context.l10n.ai_toolsPhotos,
                          onTap: canPickImage
                              ? () {
                                  setState(() => _toolsExpanded = false);
                                  _pickImage(ImageSource.gallery);
                                }
                              : null,
                        ),
                        const SizedBox(width: 10),
                        _ToolCard(
                          icon: AppIcons.paintBrush,
                          label: widget.isImageMode
                              ? context.l10n.ai_modeBackToChat
                              : context.l10n.ai_modeSwitchToImage,
                          active: widget.isImageMode,
                          // 没有图像模型时保留点击入口，引导用户去设置。
                          dimmed:
                              !widget.canEnterImageMode && !widget.isImageMode,
                          onTap: widget.onToggleImageMode == null
                              ? null
                              : () {
                                  setState(() => _toolsExpanded = false);
                                  widget.onToggleImageMode!();
                                },
                        ),
                      ],
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        ],
      ),
    );
  }
}

/// 内嵌工具区的圆角卡片（之前 BottomSheet 里的设计搬到 inline）
class _ToolCard extends StatelessWidget {
  const _ToolCard({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.dimmed = false,
  });

  final AppIconSpec icon;
  final String label;
  final VoidCallback? onTap;
  final bool active;
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final baseColor = active
        ? theme.colorScheme.primaryContainer
        : (isDark ? FluxSwatches.white10 : const Color(0xFFF2F3F5));
    final fg = active
        ? theme.colorScheme.onPrimaryContainer
        : (dimmed || onTap == null
              ? theme.colorScheme.onSurface.withValues(alpha: 0.4)
              : theme.colorScheme.onSurface);
    final shape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(14),
    );
    return Expanded(
      child: SizedBox(
        height: 72,
        child: FluxPressable(
          cardPress: true,
          onTap: onTap,
          shape: shape,
          child: FluxSurface(
            color: baseColor,
            shape: shape,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                AppIcon(icon, size: 24, color: fg, fill: active ? 1 : 0),
                const SizedBox(height: 6),
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 12,
                    color: fg,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 待发送附件的小卡片，右上角带删除按钮
class _PendingAttachmentTile extends StatelessWidget {
  final AiChatAttachment attachment;
  final VoidCallback onRemove;

  const _PendingAttachmentTile({
    required this.attachment,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        ClipRSuperellipse(
          borderRadius: context.shapes.borderRadius(6),
          child: _buildPreview(context, 64),
        ),
        Positioned(
          top: -4,
          right: -4,
          child: FluxSurface(
            color: FluxSwatches.black54,
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(9999),
            ),
            child: FluxPressable(
              onTap: onRemove,
              shape: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(9999),
              ),
              child: Padding(
                padding: EdgeInsets.all(2),
                child: AppIcon(AppIcons.close, size: 12, color: FluxSwatches.white),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPreview(BuildContext context, double size) {
    final targetPx = (size * MediaQuery.devicePixelRatioOf(context))
        .round()
        .clamp(1, 4096);
    final localPath = attachment.localPath;
    Widget buildLocalOrPlaceholder() {
      if (localPath != null && localPath.isNotEmpty) {
        return Image(
          image: AiAdaptiveResizeImage(
            FileImage(File(localPath)),
            targetWidth: targetPx,
            targetHeight: targetPx,
            mode: AiImageResizeMode.cover,
          ),
          width: size,
          height: size,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => _placeholder(size),
        );
      }
      return _placeholder(size);
    }

    final base64Data = attachment.base64Data;
    if (base64Data != null && base64Data.isNotEmpty) {
      return AiBase64ImageView(
        base64Data: base64Data,
        targetWidth: targetPx,
        targetHeight: targetPx,
        resizeMode: AiImageResizeMode.cover,
        width: size,
        height: size,
        fit: BoxFit.cover,
        loadingPlaceholder: _placeholder(size),
        errorPlaceholder: buildLocalOrPlaceholder(),
      );
    }
    return buildLocalOrPlaceholder();
  }

  Widget _placeholder(double size) => Container(
    width: size,
    height: size,
    color: FluxSwatches.black12,
    child: AppIcon(AppIcons.photo),
  );
}
