import 'dart:typed_data';

import 'package:app_icons/app_icons.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:super_clipboard/super_clipboard.dart';

import '../../l10n/s.dart';
import '../../services/toast_service.dart';
import '../../utils/dialog_utils.dart';
import '../../utils/image_save_utils.dart';
import '../../utils/screenshot_utils.dart';

/// 分享操作始终在截图边界之外，桌面窗口与平板使用居中预览。
Future<T?> showSharePreview<T>(BuildContext context, WidgetBuilder builder) {
  final viewport = FluxAdaptive.of(context);
  if (viewport.platform.isDesktopPlatform || viewport.presentation.useDialog) {
    return showAppDialog<T>(
      context: context,
      builder: (ctx) => SafeArea(
        minimum: const EdgeInsets.all(16),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 920, maxHeight: 800),
            child: builder(ctx),
          ),
        ),
      ),
    );
  }
  return showAppBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: FluxSwatches.transparent,
    constraints: const BoxConstraints(maxWidth: 920),
    builder: (ctx) =>
        FractionallySizedBox(heightFactor: .97, child: builder(ctx)),
  );
}

/// 两种海报共用导出操作，具体的图片就绪条件由海报负责。
enum SharePreviewAction {
  copy,
  save,
  share;

  String failureMessage(AppLocalizations l10n) => switch (this) {
    copy => l10n.share_copyFailed,
    save => l10n.share_saveFailed,
    share => l10n.common_shareFailed,
  };

  Future<void> exportImage(Uint8List bytes, AppLocalizations l10n) async {
    switch (this) {
      case copy:
        final clipboard = SystemClipboard.instance;
        if (clipboard == null) {
          ToastService.showError(l10n.common_clipboardUnavailable);
          return;
        }
        final item = DataWriterItem()..add(Formats.png(bytes));
        await clipboard.write([item]);
        ToastService.showSuccess(l10n.share_imageCopied);
      case save:
        await ScreenshotUtils.saveToGallery(bytes);
      case share:
        await ScreenshotUtils.shareImage(bytes);
    }
  }
}

class SharePreviewSheet extends StatelessWidget {
  const SharePreviewSheet({
    super.key,
    required this.title,
    required this.preview,
    required this.options,
    required this.onExport,
    this.onClose,
    this.actions = const [],
    this.busy,
    this.reply,
  });

  final Widget title;
  final VoidCallback? onClose;
  final List<Widget> actions;
  final Widget preview;
  final Widget Function(bool side, bool compact) options;
  final ValueChanged<SharePreviewAction>? onExport;
  final SharePreviewAction? busy;
  final Widget? reply;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    return FluxSheetScaffold(
      titleWidget: title,
      onClose: onClose,
      actions: actions,
      showDragHandle: false,
      contentPadding: EdgeInsets.zero,
      expandToFill: true,
      borderRadius: FluxAdaptive.isPortraitPhone(context)
          ? null
          : theme.shapes.borderRadius(28),
      child: LayoutBuilder(
        builder: (context, box) {
          final side =
              box.maxWidth >= 680 ||
              (box.maxWidth >= 520 && box.maxHeight < 450);
          final compact = box.maxHeight < 460;
          final toolsWidth = side
              ? (box.maxWidth * .42).clamp(248.0, 356.0)
              : box.maxWidth;
          final tools = Column(
            mainAxisSize: side ? MainAxisSize.max : MainAxisSize.min,
            children: [
              if (side) const SizedBox(height: 6),
              Flexible(
                fit: side ? FlexFit.tight : FlexFit.loose,
                child: options(side, compact),
              ),
              _buttons(context, compact, toolsWidth),
            ],
          );
          if (side) {
            return Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Expanded(child: preview),
                SizedBox(width: toolsWidth, child: tools),
              ],
            );
          }
          return Column(
            children: [
              Expanded(child: preview),
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: box.maxHeight * .58),
                child: tools,
              ),
            ],
          );
        },
      ),
    );
  }

  Widget _buttons(BuildContext context, bool compact, double width) {
    final l10n = context.l10n;
    final export = onExport;
    // 先给动作名和按压轮廓留空间，窄栏和大字号下省略前导图标。
    final font = MediaQuery.textScalerOf(context)
        .scale(FluxTheme.of(context).text.label.fontSize!);
    final icons = (width - 48) / 3 >= 54 + font * 3;
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: 12, vertical: compact ? 6 : 12),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          FluxActionButtonGroup(
            children: [
              for (final action in SharePreviewAction.values)
                FluxButton(
                  variant: action == SharePreviewAction.share
                      ? FluxButtonVariant.filled
                      : FluxButtonVariant.tonal,
                  style: FluxButtonStyle.fixed(
                    padding: EdgeInsets.symmetric(
                      horizontal: icons ? 14 : 10,
                      vertical: 8,
                    ),
                  ),
                  onPressed: export == null ? null : () => export(action),
                  icon: busy == action
                      ? const FluxSpinner(size: 18)
                      : !icons
                      ? null
                      : AppIcon(switch (action) {
                          SharePreviewAction.copy => AppIcons.copy,
                          SharePreviewAction.save => AppIcons.download,
                          SharePreviewAction.share => AppIcons.share,
                        }, size: 18),
                  child: Text(
                    switch (action) {
                      SharePreviewAction.copy => l10n.common_copy,
                      SharePreviewAction.save => l10n.common_save,
                      SharePreviewAction.share => l10n.common_share,
                    },
                    semanticsLabel: switch (action) {
                      SharePreviewAction.copy => l10n.common_copy,
                      SharePreviewAction.save => ImageSaveUtils.actionLabel,
                      SharePreviewAction.share => l10n.common_shareImage,
                    },
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
            ],
          ),
          if (reply case final reply?) ...[
            const SizedBox(height: 8),
            SizedBox(width: double.infinity, child: reply),
          ],
        ],
      ),
    );
  }
}
