import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';

import '../../l10n/s.dart';
import '../../pages/image_viewer_page.dart';
import '../../services/app_error_handler.dart';
import '../../services/app_logger.dart';
import '../../services/discourse_cache_manager.dart';
import '../../services/image_decode_spec_memo.dart';
import 'live_photo_playback.dart';

export 'live_photo_playback.dart' show LivePhotoPlayButton;

/// 点击照片打开现有图片查看器；只有播放按钮启动动态片段。
class LivePhoto extends StatefulWidget {
  const LivePhoto({
    super.key,
    required this.poster,
    required this.motion,
    this.width,
    this.height,
    this.maxHeight,
    this.expandOnTap = true,
  }) : motionEnabled = true,
       _local = false;

  /// 只由选图入口传入本地文件，帖子中的地址不能访问本地文件系统。
  const LivePhoto.file({
    super.key,
    required this.poster,
    required this.motion,
    this.width,
    this.height,
    this.maxHeight,
    this.expandOnTap = false,
    this.motionEnabled = true,
  }) : _local = true;

  final String poster;
  final String motion;
  final double? width;
  final double? height;
  final double? maxHeight;
  final bool expandOnTap;
  final bool motionEnabled;
  final bool _local;

  static Future<void> openViewer(
    BuildContext context, {
    required String poster,
    required String motion,
  }) async {
    try {
      final url = await resolveLivePhotoUrl(poster);
      if (!context.mounted) return;
      await ImageViewerPage.open(
        context,
        url,
        thumbnailUrl: url,
        enableShare: true,
        livePhotos: {url: LivePhotoSource.network(motion)},
      );
    } catch (error, stack) {
      AppErrorHandler.handleUnexpected(error, stack);
    }
  }

  @override
  State<LivePhoto> createState() => _LivePhotoState();
}

class _LivePhotoState extends State<LivePhoto> {
  late Future<String> _poster;

  void _logFailure(String stage, Object error, StackTrace? stack) {
    AppLogger.error(
      'Live 图片封面加载失败',
      tag: 'LivePhoto',
      error: error,
      stackTrace: stack,
      fields: {
        'type': 'media',
        'event': 'live_photo_failed',
        'stage': stage,
        'local': widget._local,
        if (!widget._local) 'poster': widget.poster,
      },
    );
  }

  Future<String> _resolvePoster() async {
    try {
      return widget._local
          ? File(widget.poster).uri.toString()
          : await resolveLivePhotoUrl(widget.poster);
    } catch (error, stack) {
      _logFailure('poster_resolve', error, stack);
      rethrow;
    }
  }

  @override
  void initState() {
    super.initState();
    _poster = _resolvePoster();
  }

  @override
  void didUpdateWidget(covariant LivePhoto oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.poster != widget.poster ||
        oldWidget._local != widget._local) {
      _poster = _resolvePoster();
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<String>(
    future: _poster,
    builder: (context, snapshot) {
      final url = snapshot.data;
      if (url == null) {
        return SizedBox(
          height: 160,
          child: Center(
            child: snapshot.hasError
                ? FluxButton(
                    variant: FluxButtonVariant.plain,
                    onPressed: () => setState(() => _poster = _resolvePoster()),
                    child: Text(context.l10n.common_retry),
                  )
                : const FluxSpinner(size: 24),
          ),
        );
      }
      final ImageProvider provider = widget._local
          ? FileImage(File(widget.poster))
          : ImageDecodeSpecMemo.remember(
              url,
              ResizeImage(
                discourseImageProvider(url),
                width:
                    (MediaQuery.sizeOf(context).width *
                            MediaQuery.devicePixelRatioOf(context))
                        .round(),
              ),
            );
      return LivePhotoPlayback(
        enabled: widget.motionEnabled,
        source: widget._local
            ? LivePhotoSource.file(widget.motion)
            : LivePhotoSource.network(widget.motion),
        builder: (context, playback) => _LivePhotoFrame(
          provider: provider,
          onError: (error, stack) => _logFailure('poster_load', error, stack),
          width: widget.width,
          height: widget.height,
          maxHeight:
              widget.maxHeight ??
              math.min(480, MediaQuery.sizeOf(context).height * 0.65),
          builder: (context, cover) => ClipRSuperellipse(
            borderRadius: context.shapes.borderRadius(8),
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: widget.expandOnTap && !widget._local
                  ? () {
                      playback.stop();
                      unawaited(
                        LivePhoto.openViewer(
                          context,
                          poster: widget.poster,
                          motion: widget.motion,
                        ),
                      );
                    }
                  : null,
              child: LayoutBuilder(
                builder: (context, constraints) => Stack(
                  fit: StackFit.expand,
                  children: [
                    cover,
                    if (playback.controller?.value.isInitialized ?? false)
                      Positioned.fill(
                        child: LivePhotoVideoSurface(
                          controller: playback.controller!,
                          visible: playback.playing,
                        ),
                      ),
                    if (widget.motionEnabled)
                      Positioned(
                        top: 0,
                        left: 8,
                        child: LivePhotoPlayButton(
                          playback: playback,
                          style:
                              widget._local ||
                                  constraints.maxWidth <
                                      MediaQuery.textScalerOf(context)
                                          .scale(160)
                              ? LivePhotoControlStyle.icon
                              : LivePhotoControlStyle.badge,
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

/// 用封面实际尺寸约束整张照片，播放前后保持同一布局；竖图不撑满长帖。
class _LivePhotoFrame extends StatefulWidget {
  const _LivePhotoFrame({
    required this.provider,
    required this.maxHeight,
    required this.builder,
    required this.onError,
    this.width,
    this.height,
  });
  final ImageProvider provider;
  final double? width;
  final double? height;
  final double maxHeight;
  final Widget Function(BuildContext, Widget) builder;
  final void Function(Object, StackTrace?) onError;

  @override
  State<_LivePhotoFrame> createState() => _LivePhotoFrameState();
}

class _LivePhotoFrameState extends State<_LivePhotoFrame> {
  ImageStream? _stream;
  Size? _size;
  late final _listener = ImageStreamListener(
    (info, synchronous) {
      if (mounted) {
        setState(
          () => _size = Size(
            info.image.width.toDouble(),
            info.image.height.toDouble(),
          ),
        );
      }
      info.dispose();
    },
    onError: (Object error, StackTrace? stack) => widget.onError(error, stack),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _listen();
  }

  @override
  void didUpdateWidget(covariant _LivePhotoFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.provider != widget.provider) {
      _size = null;
      _listen();
    }
  }

  void _listen() {
    final stream = widget.provider.resolve(
      createLocalImageConfiguration(context),
    );
    if (_stream?.key == stream.key) return;
    _stream?.removeListener(_listener);
    _stream = stream..addListener(_listener);
  }

  @override
  void dispose() {
    _stream?.removeListener(_listener);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final ratio =
          widget.width != null &&
              widget.height != null &&
              widget.width! > 0 &&
              widget.height! > 0
          ? widget.width! / widget.height!
          : _size != null
          ? _size!.width / _size!.height
          : 4 / 3;
      final maxWidth = constraints.hasBoundedWidth
          ? constraints.maxWidth
          : MediaQuery.sizeOf(context).width;
      final maxHeight = math.min(widget.maxHeight, constraints.maxHeight);
      final width = math.min(maxWidth, maxHeight * ratio);
      return Align(
        alignment: Alignment.centerLeft,
        widthFactor: 1,
        heightFactor: 1,
        child: SizedBox(
          width: width,
          height: width / ratio,
          child: widget.builder(
            context,
            Image(
              image: widget.provider,
              fit: BoxFit.contain,
              gaplessPlayback: true,
              frameBuilder: (context, child, frame, synchronous) =>
                  frame != null || synchronous
                  ? child
                  : const Center(child: FluxSpinner(size: 24)),
              errorBuilder: (context, error, stack) => Center(
                child: AppIcon(
                  AppIcons.imageBroken,
                  color: FluxTheme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
