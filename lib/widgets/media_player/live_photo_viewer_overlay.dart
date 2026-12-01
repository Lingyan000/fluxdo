import 'package:extended_image_lite/extended_image_lite.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'live_photo_playback.dart';

/// 在现有图片画布上播放短片，缩放、平移和关闭手势仍交给图片查看器。
class LivePhotoViewerOverlay extends StatelessWidget {
  const LivePhotoViewerOverlay({
    super.key,
    required this.source,
    required this.gestureController,
    required this.chromeVisible,
    required this.buttonPadding,
    this.viewportChanges,
    this.dismissOffset,
    this.dismissOpacity,
    this.zoomScale,
    this.quarterTurns = 0,
    this.enabled = true,
  });

  final LivePhotoSource source;
  final ImageGestureController? gestureController;
  final ValueListenable<bool> chromeVisible;
  final EdgeInsets buttonPadding;
  final Listenable? viewportChanges;
  final ValueListenable<Offset>? dismissOffset;
  final double Function(Offset)? dismissOpacity;
  final ValueListenable<double>? zoomScale;
  final int quarterTurns;
  final bool enabled;

  @override
  Widget build(BuildContext context) => LivePhotoPlayback(
    source: source,
    enabled: enabled,
    prepareOnVisible: true,
    builder: (context, playback) => Stack(
      fit: StackFit.expand,
      children: [
        if (playback.controller?.value.isInitialized ?? false)
          Positioned.fill(
            child: IgnorePointer(
              child: ClipRect(
                child: AnimatedBuilder(
                  animation: Listenable.merge([
                    ?gestureController,
                    ?viewportChanges,
                  ]),
                  builder: (context, _) => LayoutBuilder(
                    builder: (context, constraints) {
                      final box = playback.context.findRenderObject();
                      final rect = box is RenderBox && box.hasSize
                          ? gestureController?.imageRectIn(box)
                          : null;
                      if (rect == null || rect.isEmpty || !rect.isFinite) {
                        return const SizedBox.shrink();
                      }
                      return Stack(
                        children: [
                          Positioned.fromRect(
                            rect: rect,
                            child: RotatedBox(
                              quarterTurns: quarterTurns,
                              child: LivePhotoVideoSurface(
                                controller: playback.controller!,
                                visible: playback.playing,
                              ),
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        Positioned(
          top: buttonPadding.top,
          left: buttonPadding.left,
          child: ListenableBuilder(
            listenable: Listenable.merge([
              chromeVisible,
              ?dismissOffset,
              ?zoomScale,
            ]),
            builder: (context, child) {
              final visible =
                  chromeVisible.value &&
                  (zoomScale?.value ?? 1) <= 1.02 &&
                  enabled;
              final opacity =
                  dismissOpacity?.call(dismissOffset?.value ?? Offset.zero) ??
                  1;
              return IgnorePointer(
                ignoring: !visible || opacity < 1,
                child: Opacity(
                  opacity: opacity,
                  child: AnimatedOpacity(
                    opacity: visible ? 1 : 0,
                    duration: const Duration(milliseconds: 180),
                    child: child,
                  ),
                ),
              );
            },
            child: LivePhotoPlayButton(
              playback: playback,
              style: LivePhotoControlStyle.viewer,
            ),
          ),
        ),
      ],
    ),
  );
}
