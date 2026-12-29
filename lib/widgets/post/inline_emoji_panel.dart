import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../models/emoji.dart';
import '../../utils/platform_utils.dart';
import '../markdown_editor/emoji_backspace_repeat.dart';
import '../markdown_editor/emoji_picker.dart';

/// 短输入面板共用的表情和退格区。移动端由它替代键盘，桌面仍可用物理退格。
class InlineEmojiPanel extends StatelessWidget {
  const InlineEmojiPanel({
    super.key,
    required this.height,
    required this.onEmojiSelected,
    required this.onDelete,
  });

  final double height;
  final ValueChanged<Emoji> onEmojiSelected;
  final VoidCallback? onDelete;

  @override
  Widget build(BuildContext context) {
    final safeBottom = MediaQuery.viewPaddingOf(context).bottom;
    final colors = FluxTheme.of(context).colorScheme;
    final mobile = PlatformUtils.isMobile;
    final shape = context.shapes.circle();
    return SizedBox(
      height: height,
      child: Stack(
        children: [
          EmojiPicker(
            onEmojiSelected: onEmojiSelected,
            bottomPadding: safeBottom + (mobile ? 48 : 0),
          ),
          if (mobile)
            Positioned(
              right: 12,
              bottom: safeBottom + 8,
              child: FluxSurface(
                color: colors.surfaceContainerHighest,
                shape: shape,
                elevation: 1,
                child: EmojiBackspaceRepeat(
                  onDelete: onDelete,
                  child: FluxPressable(
                    shape: shape,
                    onTap: onDelete,
                    child: SizedBox.square(
                      dimension: 40,
                      child: Center(
                        // 字形视觉重心偏右，向左补偿一个逻辑像素。
                        child: Transform.translate(
                          offset: const Offset(-1, 0),
                          child: AppIcon(
                            AppIcons.backspace,
                            size: 20,
                            color: onDelete == null
                                ? colors.onSurfaceVariant.withValues(alpha: 0.3)
                                : colors.onSurfaceVariant,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
