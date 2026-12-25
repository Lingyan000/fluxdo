import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/s.dart';
import 'composer_page_chrome.dart';

enum ComposerViewMode {
  rich,
  source,
  preview;

  static ComposerViewMode switchTarget({required bool rich}) =>
      rich ? ComposerViewMode.source : ComposerViewMode.rich;
}

extension ComposerViewModeX on ComposerViewMode {
  AppCustomIcon get icon => switch (this) {
    ComposerViewMode.rich => AppIcons.richText,
    ComposerViewMode.source => AppIcons.markdownMode,
    ComposerViewMode.preview => AppIcons.preview,
  };

  String get label => switch (this) {
    ComposerViewMode.rich => S.current.composerView_rich,
    ComposerViewMode.source => S.current.composerView_source,
    ComposerViewMode.preview => S.current.composerView_preview,
  };
}

ButtonStyle get _toolbarButtonStyle => IconButton.styleFrom(
  minimumSize: const Size(36, 32),
  maximumSize: const Size(36, 36),
  padding: EdgeInsets.zero,
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

/// 固定图标入口，图标和提示说明可切换至的编辑模式。
class ComposerModeButton extends StatelessWidget {
  const ComposerModeButton({super.key, required this.rich, this.onPressed});

  final bool rich;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final target = ComposerViewMode.switchTarget(rich: rich);
    return IconButton(
      tooltip: '${S.current.composerView_switch}: ${target.label}',
      onPressed: onPressed,
      style: _toolbarButtonStyle,
      icon: BlurReplaceSwitcher(
        preset: BlurTransitionPreset.micro,
        child: AppIcon(target.icon, key: ValueKey(target), size: 19),
      ),
    );
  }
}

/// 预览是独立开关，退出时不改变富文本/源码模式。
class ComposerPreviewButton extends StatelessWidget {
  const ComposerPreviewButton({
    super.key,
    required this.previewing,
    required this.onPressed,
    this.inToolbar = false,
  });

  final bool previewing;
  final VoidCallback? onPressed;
  final bool inToolbar;

  static AppCustomIcon iconFor(bool previewing) =>
      previewing ? AppIcons.compose : ComposerViewMode.preview.icon;

  static String labelFor(bool previewing) =>
      previewing ? S.current.common_exitPreview : S.current.common_preview;

  @override
  Widget build(BuildContext context) {
    final color = previewing ? Theme.of(context).colorScheme.primary : null;
    if (inToolbar) {
      return IconButton(
        tooltip: labelFor(previewing),
        onPressed: onPressed,
        color: color,
        style: _toolbarButtonStyle,
        icon: AppIcon(iconFor(previewing), size: 19),
      );
    }
    return ComposerActionButton(
      label: labelFor(previewing),
      onPressed: onPressed,
      color: color,
      icon: iconFor(previewing),
    );
  }
}
