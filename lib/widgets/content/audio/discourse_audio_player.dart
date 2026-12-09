import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:just_audio/just_audio.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';

import '../../../l10n/s.dart';
import '../../../services/media_compat_service.dart';
import '../../../theme/theme_style.dart';
import '../../media_player/controls/playback_speed_menu.dart';
import 'audio_progress_bar.dart';

/// 格式化音频时长（mm:ss 或 h:mm:ss，空时长显示 --:--）。
String formatAudioDuration(Duration? d) {
  if (d == null) return '--:--';
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  final h = d.inHours;
  return h > 0 ? '$h:$m:$s' : '$m:$s';
}

/// Discourse 上传音频播放条(替代 legacy 的 fwfh_just_audio 默认条)。
///
/// 用 just_audio 加载 [url],显示 播放/暂停 按钮 + 进度条 + 当前/总时长。
/// 视觉:灰底圆角卡,横排紧凑(高约 56)。
///
/// 由主项目 FluxdoRenderCallbacks.forPost 的 audioBuilder 注入;子包不绑
/// just_audio(平台插件 + 体积)。
class DiscourseAudioPlayer extends StatefulWidget {
  const DiscourseAudioPlayer({
    super.key,
    required this.url,
    this.voice = false,
  });

  /// 已解析好的真实音频 URL(非 upload:// 短链)。
  final String url;

  /// 语音消息形态([wrap=voice] 帖):紧凑胶囊条(整条点按播放 +
  /// 伪波形进度 + 时长),替代通用播放条。
  final bool voice;

  @override
  State<DiscourseAudioPlayer> createState() => _DiscourseAudioPlayerState();
}

class _DiscourseAudioPlayerState extends State<DiscourseAudioPlayer> {
  final AudioPlayer _player = AudioPlayer();
  MediaCompatFallback? _fallback;
  CancelToken? _fallbackCancel;
  int _loadGeneration = 0;
  bool _ready = false;
  Object? _error;

  /// 当前倍速(just_audio 三后端 —— 官方/media_kit/JustAudioGst 均实现
  /// setSpeed)。换 url 重载后 just_audio 保持 speed,不需要重设。
  double _speed = 1.0;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  void _releaseFallback() {
    _fallbackCancel?.cancel('audio-player-reload');
    _fallbackCancel = null;
    final fallback = _fallback;
    _fallback = null;
    if (fallback != null) {
      unawaited(fallback.dispose());
    }
  }

  Future<void> _loadUri(Uri uri) {
    if (uri.isScheme('file')) {
      return _player.setFilePath(uri.toFilePath());
    }
    return _player.setUrl(uri.toString());
  }

  Future<void> _init() async {
    final generation = ++_loadGeneration;
    _releaseFallback();

    final compat = MediaCompatService.instance;
    final cachedUri = compat.cachedFallbackFileUri(widget.url);
    try {
      if (cachedUri != null) {
        await _loadUri(cachedUri);
      } else {
        final parsed = Uri.tryParse(widget.url);
        if (parsed != null && parsed.isScheme('file')) {
          await _player.setFilePath(parsed.toFilePath());
        } else {
          await _player.setUrl(widget.url);
        }
      }
      if (mounted && generation == _loadGeneration) {
        setState(() => _ready = true);
      }
    } catch (e) {
      if (!mounted || generation != _loadGeneration) return;
      // AVFoundation 平台直连失败时，按需探测服务端是否不支持 HTTP Byte-Range；
      // 确认为 200 OK 音频流时切到本机回环流式 Range 代理重试一次。
      if (cachedUri == null && compat.canFallbackNoRange(widget.url)) {
        final cancel = _fallbackCancel = CancelToken();
        final fallback = await compat.resolveNoRangeFallback(
          widget.url,
          cancelToken: cancel,
        );
        if (!mounted || generation != _loadGeneration) {
          unawaited(fallback?.dispose());
          return;
        }
        if (fallback != null) {
          _fallback = fallback;
          try {
            await _loadUri(fallback.uri);
            if (mounted && generation == _loadGeneration) {
              setState(() => _ready = true);
            }
            return;
          } catch (fallbackError) {
            _releaseFallback();
            debugPrint(
              '[Audio] 无 Range 回退加载仍失败 url=${widget.url} '
              'fallback=${fallback.uri} error=$fallbackError',
            );
            if (mounted && generation == _loadGeneration) {
              setState(() => _error = fallbackError);
            }
            return;
          }
        }
      }
      // 平台差异排查的关键线索:AVFoundation 对容器/扩展名远比
      // ExoPlayer 挑剔,失败原因只在这里可见(对齐 DiscourseVideoPlayer)
      debugPrint('[Audio] 加载失败 url=${widget.url} error=$e');
      if (mounted && generation == _loadGeneration) {
        setState(() => _error = e);
      }
    }
  }

  @override
  void didUpdateWidget(covariant DiscourseAudioPlayer old) {
    super.didUpdateWidget(old);
    if (old.url != widget.url) {
      _ready = false;
      _error = null;
      unawaited(_init());
    }
  }

  @override
  void dispose() {
    ++_loadGeneration;
    _releaseFallback();
    _player.dispose();
    super.dispose();
  }

  String _fmt(Duration? d) => formatAudioDuration(d);

  Future<void> _togglePlayPause(PlayerState? state) async {
    if (!_ready) return;
    final completed = state?.processingState == ProcessingState.completed;
    final playing = (state?.playing ?? false) && !completed;
    if (completed) {
      await _player.seek(Duration.zero);
      await _player.play();
    } else if (playing) {
      await _player.pause();
    } else {
      await _player.play();
    }
  }

  void _retry() {
    setState(() {
      _ready = false;
      _error = null;
    });
    unawaited(_init());
  }

  Future<void> _setSpeed(double speed) async {
    if (!mounted) return;
    setState(() => _speed = speed);
    await _player.setSpeed(speed);
  }

  @override
  Widget build(BuildContext context) {
    if (widget.voice) return _buildVoice(context);
    return _buildRegular(context);
  }

  /// 语音条:胶囊气泡,整条可点(播/停),伪波形显进度(无真波形数据,
  /// 按 url 稳定伪随机生成条高 —— 同一条消息形状恒定)。
  Widget _buildVoice(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    if (_error != null) {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline_rounded, size: 18, color: scheme.error),
            const SizedBox(width: 6),
            Text(
              context.l10n.mediaPlayer_voiceLoadFailed,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: Material(
            color: scheme.primaryContainer,
            shape: RoundedSuperellipseBorder(
              borderRadius: context.shapes.borderRadius(22),
            ),
            child: InkWell(
              customBorder: RoundedSuperellipseBorder(
                borderRadius: context.shapes.borderRadius(22),
              ),
              onTap: !_ready
                  ? null
                  : () => _player.playing ? _player.pause() : _player.play(),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 14, 8),
                child: StreamBuilder<PlayerState>(
                  stream: _player.playerStateStream,
                  builder: (context, stateSnap) {
                    final playing = stateSnap.data?.playing ?? false;
                    return Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          size: 28,
                          color: scheme.onPrimaryContainer,
                        ),
                        const SizedBox(width: 6),
                        SizedBox(
                          width: 120,
                          height: 28,
                          child: StreamBuilder<Duration>(
                            stream: _player.positionStream,
                            builder: (context, posSnap) {
                              final pos = posSnap.data ?? Duration.zero;
                              final total = _player.duration;
                              final progress =
                                  (total == null || total.inMilliseconds == 0)
                                  ? 0.0
                                  : (pos.inMilliseconds / total.inMilliseconds)
                                        .clamp(0.0, 1.0);
                              return CustomPaint(
                                painter: _VoiceBarsPainter(
                                  seed: widget.url.hashCode,
                                  progress: progress,
                                  played: scheme.onPrimaryContainer,
                                  rest: scheme.onPrimaryContainer.withValues(
                                    alpha: 0.35,
                                  ),
                                ),
                              );
                            },
                          ),
                        ),
                        const SizedBox(width: 10),
                        StreamBuilder<Duration>(
                          stream: _player.positionStream,
                          builder: (context, posSnap) {
                            final total = _player.duration;
                            final pos = posSnap.data ?? Duration.zero;
                            // 未播显示总长;播放中显示当前进度
                            final show = (playing || pos > Duration.zero)
                                ? pos
                                : total;
                            return Text(
                              _fmt(show),
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onPrimaryContainer,
                                fontFeatures: const [
                                  FontFeature.tabularFigures(),
                                ],
                              ),
                            );
                          },
                        ),
                      ],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildRegular(BuildContext context) {
    if (_error != null) {
      return AudioPlayerCard(
        ready: false,
        hasError: true,
        isPlaying: false,
        isBuffering: false,
        isCompleted: false,
        position: Duration.zero,
        bufferedPosition: Duration.zero,
        duration: null,
        speed: _speed,
        onTogglePlay: null,
        onSeek: null,
        onSpeedChanged: null,
        onRetry: _retry,
      );
    }
    return StreamBuilder<PlayerState>(
      stream: _player.playerStateStream,
      initialData: _player.playerState,
      builder: (context, stateSnap) {
        final state = stateSnap.data;
        final processing = state?.processingState;
        final completed = processing == ProcessingState.completed;
        final playing = (state?.playing ?? false) && !completed;
        final buffering =
            !_ready ||
            processing == ProcessingState.loading ||
            processing == ProcessingState.buffering;

        return StreamBuilder<Duration?>(
          stream: _player.durationStream,
          initialData: _player.duration,
          builder: (context, durationSnap) {
            final duration = durationSnap.data ?? _player.duration;
            return StreamBuilder<Duration>(
              stream: _player.bufferedPositionStream,
              initialData: _player.bufferedPosition,
              builder: (context, bufferedSnap) {
                final buffered = bufferedSnap.data ?? Duration.zero;
                return StreamBuilder<Duration>(
                  stream: _player.positionStream,
                  initialData: _player.position,
                  builder: (context, posSnap) {
                    final rawPos = posSnap.data ?? Duration.zero;
                    final pos = (completed && duration != null)
                        ? duration
                        : rawPos;
                    return AudioPlayerCard(
                      ready: _ready,
                      hasError: false,
                      isPlaying: playing,
                      isBuffering: buffering,
                      isCompleted: completed,
                      position: pos,
                      bufferedPosition: buffered,
                      duration: duration,
                      speed: _speed,
                      onTogglePlay: () => unawaited(_togglePlayPause(state)),
                      onSeek: (target) => unawaited(_player.seek(target)),
                      onSpeedChanged: (speed) => unawaited(_setSpeed(speed)),
                    );
                  },
                );
              },
            );
          },
        );
      },
    );
  }
}

/// 帖内常规音频播放卡：左圆形播放钮 + 中间「自绘细进度条 / 两端对齐等宽时间」+ 右胶囊倍速。
class AudioPlayerCard extends StatefulWidget {
  const AudioPlayerCard({
    super.key,
    required this.ready,
    required this.hasError,
    required this.isPlaying,
    required this.isBuffering,
    required this.isCompleted,
    required this.position,
    required this.bufferedPosition,
    required this.duration,
    required this.speed,
    required this.onTogglePlay,
    required this.onSeek,
    required this.onSpeedChanged,
    this.onRetry,
  });

  final bool ready;
  final bool hasError;
  final bool isPlaying;
  final bool isBuffering;
  final bool isCompleted;
  final Duration position;
  final Duration bufferedPosition;
  final Duration? duration;
  final double speed;
  final VoidCallback? onTogglePlay;
  final ValueChanged<Duration>? onSeek;
  final ValueChanged<double>? onSpeedChanged;
  final VoidCallback? onRetry;

  @override
  State<AudioPlayerCard> createState() => _AudioPlayerCardState();
}

class _AudioPlayerCardState extends State<AudioPlayerCard> {
  /// 拖动进度条时的实时预览时间，非 null 时覆盖当前时间显示并高亮。
  Duration? _previewPosition;

  @override
  void didUpdateWidget(covariant AudioPlayerCard old) {
    super.didUpdateWidget(old);
    if (!widget.ready && _previewPosition != null) {
      _previewPosition = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final style = context.themeStyle;
    final emphasisColor = context.emphasis.accent;
    final onEmphasisColor = style.controls == ControlStyle.ink
        ? scheme.surface
        : scheme.onPrimary;

    final Color backgroundColor = switch (style.surfaces) {
      SurfaceStyle.filled => scheme.surfaceContainerHighest.withValues(
        alpha: 0.48,
      ),
      SurfaceStyle.outlined => scheme.surface,
      SurfaceStyle.flat => scheme.surfaceContainerLow.withValues(alpha: 0.5),
      SurfaceStyle.raised => raisedSurfaceColor(scheme),
    };
    final Color borderColor = switch (style.surfaces) {
      SurfaceStyle.filled => scheme.outlineVariant.withValues(alpha: 0.65),
      SurfaceStyle.outlined || SurfaceStyle.raised => scheme.outlineVariant,
      SurfaceStyle.flat => scheme.outlineVariant.withValues(alpha: 0.55),
    };

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        decoration: ShapeDecoration(
          color: backgroundColor,
          shape: RoundedSuperellipseBorder(
            borderRadius: context.shapes.borderRadius(12),
            side: BorderSide(color: borderColor, width: 1),
          ),
        ),
        child: widget.hasError
            ? _buildError(context, theme, scheme)
            : _buildControls(
                context,
                theme,
                scheme,
                emphasisColor,
                onEmphasisColor,
              ),
      ),
    );
  }

  Widget _buildError(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
  ) {
    final pillShape = RoundedSuperellipseBorder(
      borderRadius: context.shapes.borderRadius(100),
    );
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: 40),
      child: Row(
        children: [
          Icon(Icons.error_outline_rounded, size: 20, color: scheme.error),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              context.l10n.mediaPlayer_audioLoadFailed,
              style: theme.textTheme.bodySmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          if (widget.onRetry != null) ...[
            const SizedBox(width: 8),
            Material(
              color: scheme.onSurface.withValues(alpha: 0.06),
              shape: pillShape,
              child: InkWell(
                customBorder: pillShape,
                onTap: widget.onRetry,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 5,
                  ),
                  child: Text(
                    context.l10n.mediaPlayer_tapToRetry,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildControls(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    Color emphasisColor,
    Color onEmphasisColor,
  ) {
    final expressive = M3eFlags.of(context).enabled;
    final dragging = _previewPosition != null;
    final displayPosition = _previewPosition ?? widget.position;
    final timeStyle = theme.textTheme.labelSmall?.copyWith(
      fontSize: 11,
      height: 1.2,
      color: scheme.onSurfaceVariant,
      fontWeight: FontWeight.w500,
      fontFeatures: const [FontFeature.tabularFigures()],
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        _buildPlayButton(context, scheme, emphasisColor, onEmphasisColor),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AudioProgressBar(
                position: widget.position,
                bufferedPosition: widget.bufferedPosition,
                duration: widget.duration,
                isPlaying: widget.isPlaying,
                enabled: widget.ready,
                expressive: expressive,
                activeColor: emphasisColor,
                trackColor: scheme.onSurface.withValues(alpha: 0.14),
                bufferColor: scheme.onSurface.withValues(alpha: 0.24),
                onSeek: widget.onSeek,
                onPreviewPositionChanged: (preview) {
                  if (_previewPosition == preview) return;
                  setState(() => _previewPosition = preview);
                },
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Flexible(
                    child: Text(
                      formatAudioDuration(displayPosition),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: dragging
                          ? timeStyle?.copyWith(
                              color: emphasisColor,
                              fontWeight: FontWeight.w600,
                            )
                          : timeStyle,
                    ),
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      formatAudioDuration(widget.duration),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: timeStyle,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        _buildSpeedPill(context, theme, scheme, emphasisColor),
      ],
    );
  }

  Widget _buildPlayButton(
    BuildContext context,
    ColorScheme scheme,
    Color emphasisColor,
    Color onEmphasisColor,
  ) {
    final shape = context.shapes.circle();
    final isInitialLoading = !widget.ready;
    final fillColor = isInitialLoading
        ? scheme.surfaceContainerHigh
        : emphasisColor;
    final fgColor = isInitialLoading ? emphasisColor : onEmphasisColor;

    final tooltip = widget.isPlaying
        ? context.l10n.mediaPlayer_pause
        : widget.isCompleted
        ? context.l10n.mediaPlayer_replay
        : context.l10n.mediaPlayer_play;

    final Widget icon;
    if (widget.isBuffering) {
      icon = LoadingSpinner(
        key: const ValueKey('loading'),
        size: 18,
        color: fgColor,
      );
    } else if (widget.isPlaying) {
      icon = Icon(
        Icons.pause_rounded,
        key: const ValueKey('pause'),
        size: 22,
        color: fgColor,
      );
    } else if (widget.isCompleted) {
      icon = Icon(
        Icons.replay_rounded,
        key: const ValueKey('replay'),
        size: 20,
        color: fgColor,
      );
    } else {
      icon = Icon(
        Icons.play_arrow_rounded,
        key: const ValueKey('play'),
        size: 24,
        color: fgColor,
      );
    }

    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        enabled: widget.ready,
        label: tooltip,
        child: Material(
          color: fillColor,
          shape: shape,
          child: InkWell(
            customBorder: shape,
            onTap: widget.ready ? widget.onTogglePlay : null,
            child: SizedBox(
              width: 40,
              height: 40,
              child: Center(
                child: BlurReplaceSwitcher(
                  preset: BlurTransitionPreset.micro,
                  duration: const Duration(milliseconds: 180),
                  initialScale: 0.82,
                  child: icon,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildSpeedPill(
    BuildContext context,
    ThemeData theme,
    ColorScheme scheme,
    Color emphasisColor,
  ) {
    final isCustom = widget.speed != 1.0;
    final pillRadius = context.shapes.borderRadius(100);
    final pillShape = RoundedSuperellipseBorder(borderRadius: pillRadius);
    final bgColor = isCustom
        ? emphasisColor.withValues(alpha: 0.14)
        : scheme.onSurface.withValues(alpha: 0.06);
    final textColor = isCustom
        ? context.emphasis.selected
        : scheme.onSurfaceVariant;
    final enabled = widget.ready && widget.onSpeedChanged != null;

    return Opacity(
      opacity: widget.ready ? 1.0 : 0.45,
      child: Material(
        color: bgColor,
        shape: pillShape,
        clipBehavior: Clip.antiAlias,
        child: SwipeDismissiblePopupMenuButton<double>(
          enabled: enabled,
          initialValue: widget.speed,
          borderRadius: pillRadius,
          tooltip: context.l10n.mediaPlayer_playbackSpeed,
          onSelected: widget.onSpeedChanged,
          itemBuilder: (menuContext) => buildPlaybackSpeedMenuItems(
            menuContext,
            current: widget.speed,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 40, minHeight: 28),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Center(
                widthFactor: 1,
                child: Text(
                  formatPlaybackSpeed(widget.speed),
                  style: theme.textTheme.labelSmall?.copyWith(
                    fontSize: 12,
                    color: textColor,
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 伪波形竖条(语音条进度指示):[seed] 稳定伪随机条高(LCG),
/// [progress] 之前的条用 [played] 色,之后用 [rest] 色。
class _VoiceBarsPainter extends CustomPainter {
  const _VoiceBarsPainter({
    required this.seed,
    required this.progress,
    required this.played,
    required this.rest,
  });

  final int seed;
  final double progress;
  final Color played;
  final Color rest;

  static const _bars = 24;

  @override
  void paint(Canvas canvas, Size size) {
    final slot = size.width / _bars;
    final barW = slot * 0.55;
    var state = seed & 0x7fffffff;
    final paint = Paint()..strokeCap = StrokeCap.round;
    for (var i = 0; i < _bars; i++) {
      // LCG(数值恒定 → 同一 url 形状恒定,重建不闪变)
      state = (state * 1103515245 + 12345) & 0x7fffffff;
      final h = size.height * (0.25 + (state % 1000) / 1000 * 0.75);
      final x = slot * i + slot / 2;
      final done = (i + 0.5) / _bars <= progress;
      paint.color = done ? played : rest;
      paint.strokeWidth = barW;
      canvas.drawLine(
        Offset(x, (size.height - h) / 2),
        Offset(x, (size.height + h) / 2),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_VoiceBarsPainter old) =>
      old.progress != progress ||
      old.seed != seed ||
      old.played != played ||
      old.rest != rest;
}
