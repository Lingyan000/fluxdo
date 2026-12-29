/// 桌面端轻量选区悬浮格式气泡条。
///
/// 仅在桌面端鼠标拖选正文松手后浮于选区上方安全区，提供 6 项高频行内格式动作：
/// 粗体 / 斜体 / 行内代码 / 删除线 / 插入链接 / 清除格式。
/// - 全部视觉遵循主题形状与强调 token；
/// - 包裹在 [TextFieldTapRegion] 中，点击后不丢选区、不抢编辑器焦点并即时刷新激活态；
/// - 移动端恒不显示。
library;

import 'dart:math' show max, min;

import 'package:common_ui/common_ui.dart'
    show UiShapesContext;

import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../../l10n/s.dart';
import '../composer_object_surface.dart';
import '../composer_shortcuts.dart' show composerShortcutHint;
import '../composer_tool_style.dart';
import 'rich_editor_tools.dart';

export 'rich_tool_context.dart' show selectionHasActiveLinkMark;

/// 选区格式气泡条的纯函数布局结果。
typedef SelectionFormatBarLayout = ({
  double left,
  double right,
  double top,
  double alignX,
  bool placedAbove,
});

/// 计算桌面端选区格式气泡条在屏幕安全区内的位置。
///
/// 优先悬浮于选区上方（留出 [gap] 呼吸距离），上方空间不足时自动翻至选区下方，
/// 并在窄窗下安全收敛边距与水平对齐系数，避免越界或 `clamp` 异常。
SelectionFormatBarLayout computeSelectionFormatBarLayout({
  required Size screenSize,
  required EdgeInsets viewPadding,
  required EdgeInsets viewInsets,
  required Rect boundsGlobal,
  double barHeight = 42.0,
  double gap = 8.0,
  double horizontalMargin = 12.0,
  double topSafeInset = FluxPageBar.standardHeight,
}) {
  final effectiveMargin = min(horizontalMargin, screenSize.width / 2);
  final minTop = max(8.0, viewPadding.top + 8.0);
  final bottomInset = max(viewInsets.bottom, viewPadding.bottom);
  final maxTop = max(minTop, screenSize.height - bottomInset - barHeight - 8.0);
  final preferAbove = boundsGlobal.top - barHeight - gap;
  final preferBelow = boundsGlobal.bottom + gap;
  final canPlaceAbove = preferAbove >= max(topSafeInset, minTop);
  final rawTop = canPlaceAbove ? preferAbove : preferBelow;
  final top = rawTop.clamp(minTop, maxTop);

  final availWidth = screenSize.width - effectiveMargin * 2;
  final maxAnchorX = max(effectiveMargin, screenSize.width - effectiveMargin);
  final anchorX = boundsGlobal.center.dx.clamp(effectiveMargin, maxAnchorX);
  final alignX = availWidth <= 0
      ? 0.0
      : (((anchorX - effectiveMargin) / availWidth) * 2 - 1).clamp(-1.0, 1.0);
  return (
    left: effectiveMargin,
    right: effectiveMargin,
    top: top,
    alignX: alignX,
    placedAbove: canPlaceAbove,
  );
}

/// 选区浮条保留独立的展示次序，命令、快捷键与激活判断来自工具定义。
class ComposerSelectionFormatBar extends StatelessWidget {
  const ComposerSelectionFormatBar({
    super.key,
    required this.host,
    this.onAfterAction,
  });

  final RichToolContext host;
  final VoidCallback? onAfterAction;

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final colors = theme.colorScheme;
    final selectedEmphasis = context.emphasis.selected;

    Widget buildButton(RichEditorTool tool, RichToolSnapshot snapshot) {
      final active =
          tool.selectionActive?.call(host.state) ??
          tool.isActive?.call(snapshot) ??
          false;
      final enabled = tool.isEnabled?.call(snapshot) ?? true;
      final baseStyle = composerToolButtonStyle(
        context,
        active: active,
        compact: true,
      );
      final style = baseStyle.copyWith(
        minimumSize: const WidgetStatePropertyAll(Size(34, 34)),
        maximumSize: const WidgetStatePropertyAll(Size(34, 34)),
        shape: WidgetStatePropertyAll(
          RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(8),
          ),
        ),
        foregroundColor: WidgetStatePropertyAll(
          active ? selectedEmphasis : colors.onSurfaceVariant,
        ),
      );
      return FluxIconButton(
        key: ValueKey('selection-format-${tool.id}'),
        label:
            '${tool.title(context.l10n)}${composerShortcutHint(tool.id) ?? ''}',
        selected: active,
        style: style,
        onPressed: enabled
            ? () {
                tool.run(host);
                onAfterAction?.call();
              }
            : null,
        icon: tool.leading(size: 14, active: active),
      );
    }

    return TextFieldTapRegion(
      child: ComposerObjectSurface(
        key: const ValueKey('composer-selection-format-bar'),
        compact: true,
        radius: 12,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
          child: ListenableBuilder(
            listenable: host.state,
            builder: (context, _) {
              final snapshot = RichToolSnapshot.fromEditor(host.state);
              return Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (final tool in selectionFormatTools)
                    if (tool.visible(context)) ...[
                      if (tool.selectionDivider)
                        const ComposerToolbarDivider(height: 16),
                      buildButton(tool, snapshot),
                    ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
