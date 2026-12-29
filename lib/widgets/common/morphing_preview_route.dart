import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../utils/dialog_utils.dart';
import 'morphing_dialog_anchor.dart';
import 'morphing_dialog_shell.dart';

/// 所有卡片预览共用转场、快照生命周期和无动画降级。
Future<void> showMorphingPreviewDialog(
  BuildContext context, {
  required WidgetBuilder builder,
  BuildContext? sourceContext,
  Rect? anchorRect,
  Color? anchorColor,
  double anchorRadius = 10,
}) {
  final reducedMotion =
      (MediaQuery.disableAnimationsOf(context) ||
      MediaQuery.reduceMotionOf(context));
  final source = sourceContext == null || reducedMotion
      ? null
      : MorphingDialogAnchor.capture(sourceContext);
  final anchor =
      source?.rect ??
      anchorRect ??
      (sourceContext == null
          ? null
          : MorphingDialogAnchor.rectOf(sourceContext));
  var opened = 0.0;
  try {
    return showAppGeneralDialog<void>(
      context: context,
      predictiveBackStyle: anchor == null
          ? PredictiveBackModalStyle.dialog
          : PredictiveBackModalStyle.anchoredDialog,
      barrierDismissible: true,
      barrierLabel: S.current.common_closePreview,
      barrierColor: FluxSwatches.transparent,
      barrierBuilder: (_, details, barrier) => AnimatedBuilder(
        animation: details.animation,
        child: barrier,
        builder: (_, child) {
          final animation = details.animation;
          if (animation.status != AnimationStatus.reverse) {
            opened = animation.value;
          }
          final progress = animation.status == AnimationStatus.reverse
              ? opened *
                    MorphingDialogShell.returnFraction(animation.value, opened)
              : animation.value;
          return Stack(
            fit: StackFit.expand,
            children: [
              FluxPreviewBackdrop(progress: progress),
              child!,
            ],
          );
        },
      ),
      transitionDuration: reducedMotion
          ? Duration.zero
          : anchor == null
          ? const Duration(milliseconds: 200)
          : MorphingDialogShell.enterDuration,
      reverseTransitionDuration: reducedMotion
          ? Duration.zero
          : MorphingDialogShell.exitDuration,
      transitionBuilder: (context, animation, secondaryAnimation, child) =>
          child,
      pageBuilder: (context, animation, secondaryAnimation) =>
          MorphingDialogShell(
            animation: animation,
            anchorRect: anchor,
            source: source,
            anchorColor: anchorColor,
            anchorRadius: anchorRadius,
            child: builder(context),
          ),
      // Navigator.pop 的 Future 在退场开始时就完成，图片必须留到路由销毁。
      onDisposed: source?.dispose,
    );
  } catch (_) {
    source?.dispose();
    rethrow;
  }
}
