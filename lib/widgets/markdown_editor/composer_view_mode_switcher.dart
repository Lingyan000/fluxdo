import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:app_icons/app_icons.dart';

import '../../l10n/s.dart';
import 'composer_page_chrome.dart';

enum ComposerViewMode { rich, source, preview }

extension ComposerViewModeX on ComposerViewMode {
  Object get icon => switch (this) {
    ComposerViewMode.rich => Symbols.wysiwyg_rounded,
    ComposerViewMode.source => Symbols.code_rounded,
    ComposerViewMode.preview => AppIcons.openBook,
  };

  String get label => switch (this) {
    ComposerViewMode.rich => S.current.composerView_rich,
    ComposerViewMode.source => S.current.composerView_source,
    ComposerViewMode.preview => S.current.composerView_preview,
  };
}

/// 固定图标入口，图标和提示说明可切换至的编辑模式。
class ComposerModeButton extends StatelessWidget {
  const ComposerModeButton({super.key, required this.rich, this.onPressed});

  final bool rich;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip:
        '${S.current.composerView_switch}: '
        '${rich ? S.current.composerView_source : S.current.composerView_rich}',
    onPressed: onPressed,
    style: IconButton.styleFrom(
      minimumSize: const Size(36, 32),
      maximumSize: const Size(36, 36),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    icon: AnimatedSwitcher(
      duration: const Duration(milliseconds: 220),
      switchInCurve: Curves.easeOutCubic,
      switchOutCurve: Curves.easeInCubic,
      transitionBuilder: (child, animation) {
        final reduceMotion = MediaQuery.disableAnimationsOf(context);
        if (reduceMotion) {
          return FadeTransition(opacity: animation, child: child);
        }
        return AnimatedBuilder(
          animation: animation,
          builder: (context, child) {
            final t = animation.value.clamp(0.0, 1.0);
            final sigma = (1.0 - t) * 3.5;
            final scale = 0.86 + 0.14 * t;
            return Transform.scale(
              scale: scale,
              child: ImageFiltered(
                enabled: sigma > 0.25,
                imageFilter: ui.ImageFilter.blur(
                  sigmaX: sigma,
                  sigmaY: sigma,
                  tileMode: ui.TileMode.decal,
                ),
                child: Opacity(opacity: t, child: child),
              ),
            );
          },
          child: child,
        );
      },
      child: Icon(
        rich ? Symbols.code_rounded : Symbols.wysiwyg_rounded,
        key: ValueKey<bool>(rich),
        size: 19,
      ),
    ),
  );
}

/// 预览是独立开关，退出时不改变富文本/源码模式。
class ComposerPreviewButton extends StatelessWidget {
  const ComposerPreviewButton({
    super.key,
    required this.previewing,
    required this.onPressed,
  });

  final bool previewing;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => ComposerActionButton(
    label: previewing ? S.current.common_exitPreview : S.current.common_preview,
    onPressed: onPressed,
    color: previewing ? Theme.of(context).colorScheme.primary : null,
    icon: previewing ? AppIcons.edit : AppIcons.openBook,
  );
}
