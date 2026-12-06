import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';
import 'package:visibility_detector/visibility_detector.dart';

/// 视频画面展示壳。全平台纹理路径直接渲染 Flutter Texture；
/// 若显式使用 platformView，则在屏外卸载 SurfaceView 以避开 flutter/flutter#164899。
class VideoPlaybackSurface extends StatefulWidget {
  const VideoPlaybackSurface({super.key, required this.controller});
  final VideoPlayerController controller;

  @override
  State<VideoPlaybackSurface> createState() => _VideoPlaybackSurfaceState();
}

class _VideoPlaybackSurfaceState extends State<VideoPlaybackSurface> {
  final _visibilityKey = UniqueKey();
  bool _visible = true;

  @override
  Widget build(BuildContext context) {
    if (widget.controller.viewType != VideoViewType.platformView) {
      return VideoPlayer(widget.controller);
    }
    return VisibilityDetector(
      key: _visibilityKey,
      onVisibilityChanged: (info) {
        final visible = info.visibleFraction > 0;
        if (mounted && visible != _visible) {
          setState(() => _visible = visible);
          if (!visible && widget.controller.value.isPlaying) {
            widget.controller.pause();
          }
        }
      },
      child: ClipRect(
        child: _visible
            ? VideoPlayer(widget.controller)
            : const SizedBox.expand(),
      ),
    );
  }
}
