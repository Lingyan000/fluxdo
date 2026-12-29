/// 语音消息录音面板(底部弹层):录制 → 试听/重录 → 发送。
///
/// 录音规格:AAC-LC 32kbps / 16kHz / 单声道(语音清晰度足够;10 分钟
/// 上限 ≈ 2.4MB,天然低于站点 4MB 上传上限,无需压缩)。产物 `.m4a`
/// 经改名 `.xz` 上传,标签 type 写 `audio/mp4`(AVFoundation / 浏览器
/// 通吃)。
library;

import 'dart:async';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../../l10n/s.dart';
import '../../services/media_transcoder/media_transcoder.dart';
import '../../utils/dialog_utils.dart';
import 'debug_voice_sample.dart';

/// 弹出录音面板;完成返回录音文件路径(m4a),取消返回 null。
///
/// 禁止遮罩和下拉误关，系统返回和显式关闭共同检查有无未发送录音。
Future<String?> showVoiceRecorderSheet(BuildContext context) {
  return showAppBottomSheet<String>(
    context: context,
    isDismissible: false,
    isScrollControlled: true,
    enableDrag: false,
    useSafeArea: true,
    backgroundColor: FluxSwatches.transparent,
    builder: (_) => const _VoiceRecorderSheet(),
  );
}

/// 仅供单测注入录音器、播放器和临时目录。
@visibleForTesting
Widget buildVoiceRecorderSheetForTest({
  AudioRecorder Function()? recorderFactory,
  AudioPlayer Function()? playerFactory,
  Future<Directory> Function()? tempDirProvider,
}) => _VoiceRecorderSheet(
  recorderFactory: recorderFactory,
  playerFactory: playerFactory,
  tempDirProvider: tempDirProvider,
);

/// 录制时长上限(32kbps 下 ≈ 2.4MB,留足 4MB 余量)。
const _kMaxRecordDuration = Duration(minutes: 10);

class _VoiceRecorderSheet extends StatefulWidget {
  const _VoiceRecorderSheet({
    this.recorderFactory,
    this.playerFactory,
    this.tempDirProvider,
  });

  final AudioRecorder Function()? recorderFactory;
  final AudioPlayer Function()? playerFactory;
  final Future<Directory> Function()? tempDirProvider;

  @override
  State<_VoiceRecorderSheet> createState() => _VoiceRecorderSheetState();
}

enum _Phase { idle, recording, recorded }

class _VoiceRecorderSheetState extends State<_VoiceRecorderSheet> {
  /// 懒构造:点「录制」才建(打开面板即建会在插件缺失/热重启场景
  /// 白抛异常;debug 合成路径完全不碰录音插件)。
  AudioRecorder? _recorder;
  AudioPlayer? _player;

  _Phase _phase = _Phase.idle;
  String? _path;
  Duration _elapsed = Duration.zero;
  Timer? _ticker;
  final _levels = _VoiceLevels();
  bool _confirming = false;
  StreamSubscription<Amplitude>? _ampSub;
  String? _error;
  String? _activeTranscodeTaskId;
  bool _closing = false;
  bool _disposed = false;
  bool _delivered = false;
  bool _starting = false;
  bool _stopRequested = false;
  int _startGeneration = 0;
  Future<void>? _pendingCleanup;

  bool get _isInactive => _disposed || _closing || !mounted;

  /// 点击取消或路由确认 pop（进入退场动画前）立即失效，
  /// 防止退场动画期间挂起的 recorder.start() 续体创建订阅、Timer 并写入 _path。
  void _beginClosing() {
    if (_closing) return;
    _closing = true;
    _startGeneration++;
    _ticker?.cancel();
    _ticker = null;
    final ampSub = _ampSub;
    _ampSub = null;
    if (ampSub != null) {
      unawaited(ampSub.cancel().catchError((_) {}));
    }
    final taskId = _activeTranscodeTaskId;
    _activeTranscodeTaskId = null;
    if (taskId != null) {
      final transcoder = MediaTranscoder.forCurrentPlatform();
      if (transcoder != null) {
        unawaited(transcoder.cancel(taskId: taskId).catchError((_) {}));
      }
    }
  }

  Future<void> _stopAndCleanupUndelivered({
    required AudioRecorder? recorder,
    required String? undeliveredPath,
    required bool stopRecorder,
    required bool disposeRecorder,
  }) async {
    final prev = _pendingCleanup;
    Future<void> run() async {
      if (prev != null) {
        try {
          await prev;
        } catch (_) {}
      }
      String? stoppedPath;
      if (recorder != null && stopRecorder && !_stopRequested) {
        _stopRequested = true;
        try {
          stoppedPath = await recorder.stop();
        } catch (_) {}
      }
      if (undeliveredPath != null && undeliveredPath.isNotEmpty) {
        await _deleteVoiceTempFile(undeliveredPath);
      }
      if (stoppedPath != null &&
          stoppedPath.isNotEmpty &&
          stoppedPath != undeliveredPath) {
        await _deleteVoiceTempFile(stoppedPath);
      }
      if (recorder != null && disposeRecorder) {
        try {
          await recorder.dispose();
        } catch (_) {}
      }
    }

    final future = run();
    _pendingCleanup = future;
    await future;
  }

  @override
  void dispose() {
    _disposed = true;
    _beginClosing();
    final undeliveredPath = _delivered ? null : _path;
    _path = null;
    final wasRecording = _phase == _Phase.recording;
    if (!_starting) {
      final recorder = _recorder;
      _recorder = null;
      if (recorder != null || undeliveredPath != null) {
        unawaited(
          _stopAndCleanupUndelivered(
            recorder: recorder,
            undeliveredPath: undeliveredPath,
            // Android record 插件 dispose(delete=false) 不会删除临时文件，
            // 未交付时须先 stop() 再显式删除磁盘文件后 dispose。
            stopRecorder: wasRecording || undeliveredPath != null,
            disposeRecorder: true,
          ),
        );
      }
    } else if (undeliveredPath != null) {
      unawaited(_deleteVoiceTempFile(undeliveredPath));
    }
    _player?.dispose();
    _levels.dispose();
    super.dispose();
  }

  Future<void> _deleteVoiceTempFile(String filePath) async {
    if (filePath.isEmpty) return;
    try {
      final file = File(filePath);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  Future<void> _cleanupAbortedStart(
    AudioRecorder recorder, {
    String? filePath,
    bool stopRecorder = false,
  }) async {
    String? stoppedPath;
    if (stopRecorder) {
      try {
        stoppedPath = await recorder.stop();
      } catch (_) {}
    }
    if (filePath != null && filePath.isNotEmpty) {
      await _deleteVoiceTempFile(filePath);
    }
    if (stoppedPath != null &&
        stoppedPath.isNotEmpty &&
        stoppedPath != filePath) {
      await _deleteVoiceTempFile(stoppedPath);
    }
    if (_disposed) {
      if (identical(_recorder, recorder)) {
        _recorder = null;
      }
      try {
        await recorder.dispose();
      } catch (_) {}
    }
  }

  Future<void> _start() async {
    if (_isInactive || _phase != _Phase.idle || _starting) return;
    final l10n = context.l10n;
    final gen = ++_startGeneration;
    _starting = true;
    final recorder = _recorder ??=
        widget.recorderFactory?.call() ?? AudioRecorder();
    String? startedPath;
    var recorderStarted = false;
    try {
      try {
        if (!await recorder.hasPermission()) {
          if (_isInactive || gen != _startGeneration) {
            await _cleanupAbortedStart(recorder);
            return;
          }
          setState(() => _error = l10n.editor_voicePermission);
          return;
        }
      } on MissingPluginException {
        if (_isInactive || gen != _startGeneration) {
          await _cleanupAbortedStart(recorder);
          return;
        }
        // 新加的原生插件,热重启不注册平台实现 —— 只能完整冷启动
        setState(() => _error = l10n.editor_voiceUnavailable);
        return;
      } catch (e) {
        if (_isInactive || gen != _startGeneration) {
          await _cleanupAbortedStart(recorder);
          return;
        }
        debugPrint('[VoiceRecorder] 初始化失败 $e');
        setState(() => _error = l10n.editor_voiceInitFailed);
        return;
      }
      if (_isInactive || gen != _startGeneration) {
        await _cleanupAbortedStart(recorder);
        return;
      }
      final dir =
          await (widget.tempDirProvider?.call() ?? getTemporaryDirectory());
      if (_isInactive || gen != _startGeneration) {
        await _cleanupAbortedStart(recorder);
        return;
      }
      final path = p.join(
        dir.path,
        'voice_${DateTime.now().millisecondsSinceEpoch}.m4a',
      );
      startedPath = path;
      try {
        await recorder.start(
          const RecordConfig(
            encoder: AudioEncoder.aacLc,
            bitRate: 32000,
            sampleRate: 16000,
            numChannels: 1,
          ),
          path: path,
        );
        recorderStarted = true;
      } catch (e) {
        // recorder.start() 可能先建档或部分启动后抛错：无论面板是否仍活跃，
        // 一律兜底 stop() 并删除 startedPath 临时残件，保证可干净重试。
        await _cleanupAbortedStart(
          recorder,
          filePath: path,
          stopRecorder: true,
        );
        if (!_isInactive && gen == _startGeneration) {
          debugPrint('[VoiceRecorder] 启动失败 $e');
          setState(() => _error = l10n.editor_voiceStartFailed);
        }
        return;
      }
      if (_isInactive || gen != _startGeneration) {
        await _cleanupAbortedStart(
          recorder,
          filePath: path,
          stopRecorder: recorderStarted,
        );
        return;
      }
      _ampSub = recorder
          .onAmplitudeChanged(const Duration(milliseconds: 120))
          .listen((a) {
            // dBFS(约 -45..0)→ 0..1
            final norm = ((a.current + 45) / 45).clamp(0.0, 1.0);
            if (!_isInactive) _levels.add(norm);
          });
      _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
        if (_isInactive) return;
        setState(() => _elapsed += const Duration(seconds: 1));
        if (_elapsed >= _kMaxRecordDuration) _stop();
      });
      setState(() {
        _phase = _Phase.recording;
        _path = path;
        _elapsed = Duration.zero;
        _error = null;
      });
    } finally {
      _starting = false;
      if (_disposed && identical(_recorder, recorder)) {
        _recorder = null;
        if (startedPath != null && !recorderStarted) {
          unawaited(_deleteVoiceTempFile(startedPath));
        }
        unawaited(recorder.dispose().catchError((_) {}));
      }
    }
  }

  Future<void> _stop() async {
    if (_isInactive || _ticker == null) return;
    final l10n = context.l10n;
    _ticker?.cancel();
    _ticker = null;
    final ampSub = _ampSub;
    _ampSub = null;
    await ampSub?.cancel();
    String? path;
    try {
      path = await _recorder?.stop();
    } catch (e) {
      debugPrint('[VoiceRecorder] 结束录音失败 $e');
    }
    if (_isInactive) {
      if (!_delivered && path != null && path.isNotEmpty) {
        await _deleteVoiceTempFile(path);
      }
      return;
    }
    if (path == null || path.isEmpty) {
      final failedPath = _path;
      if (failedPath != null) unawaited(_deleteVoiceTempFile(failedPath));
      _levels.clear();
      setState(() {
        _phase = _Phase.idle;
        _elapsed = Duration.zero;
        _path = null;
        _error = l10n.editor_voiceFailed;
      });
      return;
    }
    setState(() {
      _phase = _Phase.recorded;
      _path = path;
    });
  }

  /// debug:合成测试音频代替真实录音(不碰麦克风/录音插件)。
  /// 优先经转码腿转成与真实录音同规格的 m4a(顺带真验转码链);
  /// 转码不可用(热重启/无 ffmpeg)降级直接用 wav —— 播放端两种都认。
  Future<void> _debugSynthesize() async {
    final l10n = context.l10n;
    setState(() => _error = null);
    const duration = Duration(seconds: 8);
    String path;
    try {
      path = await synthesizeTestVoiceWav(duration: duration);
    } catch (e) {
      debugPrint('[VoiceRecorder] 合成失败 $e');
      if (!_isInactive) setState(() => _error = l10n.editor_voiceDebugFailed);
      return;
    }
    final wavPath = path;
    final transcoder = MediaTranscoder.forCurrentPlatform();
    if (transcoder != null && await transcoder.ensureReady() == null) {
      if (!mounted) {
        unawaited(File(wavPath).delete().catchError((_) => File(wavPath)));
        return;
      }
      final taskId = MediaTranscoder.nextTaskId();
      _activeTranscodeTaskId = taskId;
      final m4a = wavPath.endsWith('.wav')
          ? '${wavPath.substring(0, wavPath.length - 4)}_$taskId.m4a'
          : '${wavPath}_$taskId.m4a';
      try {
        final ok = await transcoder.transcode(
          TranscodeSpec(
            taskId: taskId,
            input: wavPath,
            output: m4a,
            audioOnly: true,
            audioBitrate: 32000,
            audioSampleRate: 16000,
            audioChannels: 1,
          ),
        );
        if (ok) path = m4a;
      } catch (_) {
        // 转码腿不可用(如热重启后通道缺失):wav 直用
      } finally {
        if (_activeTranscodeTaskId == taskId) {
          _activeTranscodeTaskId = null;
        }
      }
    }
    if (_isInactive) {
      unawaited(File(path).delete().catchError((_) => File(path)));
      if (path != wavPath) {
        unawaited(File(wavPath).delete().catchError((_) => File(wavPath)));
      }
      return;
    }
    setState(() {
      _phase = _Phase.recorded;
      _path = path;
      _elapsed = duration;
    });
  }

  Future<void> _togglePreview() async {
    final path = _path;
    if (path == null || _isInactive || _phase != _Phase.recorded) return;
    final l10n = context.l10n;
    final existing = _player;
    try {
      final player = existing ?? widget.playerFactory?.call() ?? AudioPlayer();
      if (existing == null) {
        // 首次试听就让按钮订阅播放器的状态，暂停和播完后同步更新。
        setState(() {
          _player = player;
          _error = null;
        });
        await player.setFilePath(path);
      } else if (player.processingState == ProcessingState.completed) {
        await player.seek(Duration.zero);
      } else if (player.playing) {
        await player.pause();
        return;
      } else if (player.processingState == ProcessingState.loading) {
        return;
      }
      if (!_isInactive && _player == player && _path == path) {
        await player.play();
      }
    } catch (e) {
      if (_isInactive || _path != path) return;
      debugPrint('[VoiceRecorder] 试听失败 $e');
      final failed = _player;
      setState(() {
        _player = null;
        _error = l10n.editor_voicePlaybackFailed;
      });
      await failed?.dispose();
    }
  }

  Future<void> _retake() async {
    if (_isInactive || _phase != _Phase.recorded) return;
    final player = _player;
    final old = _path;
    _levels.clear();
    setState(() {
      _phase = _Phase.idle;
      _error = null;
      _player = null;
      _path = null;
      _elapsed = Duration.zero;
    });
    // 先释放试听文件，避免重录后继续播放上一段。
    try {
      await player?.dispose();
    } finally {
      if (old != null) await _deleteVoiceTempFile(old);
    }
  }

  Future<void> _requestClose() async {
    if (_isInactive || _confirming) return;
    if (_phase != _Phase.idle) {
      _confirming = true;
      try {
        final discard = await showAppDialog<bool>(
          context: context,
          builder: (ctx) => FluxAlertDialog(
            title: Text(ctx.l10n.editor_voiceDiscard),
            actions: [
              FluxButton(
                variant: FluxButtonVariant.plain,
                onPressed: () => Navigator.of(ctx).pop(false),
                child: Text(ctx.l10n.common_cancel),
              ),
              FluxButton(
                onPressed: () => Navigator.of(ctx).pop(true),
                child: Text(ctx.l10n.common_discard),
              ),
            ],
          ),
        );
        if (!mounted || _isInactive || discard != true) return;
      } finally {
        _confirming = false;
      }
    }
    _cancel();
  }

  void _cancel() {
    _beginClosing();
    final path = _path;
    _path = null;
    final wasRecording = _phase == _Phase.recording;
    if (!_starting) {
      final recorder = _recorder;
      if (recorder != null || path != null) {
        unawaited(
          _stopAndCleanupUndelivered(
            recorder: recorder,
            undeliveredPath: path,
            stopRecorder: wasRecording || path != null,
            disposeRecorder: false,
          ),
        );
      }
    } else if (path != null) {
      unawaited(_deleteVoiceTempFile(path));
    }
    Navigator.of(context).pop(null);
  }

  void _send() {
    final path = _path;
    _delivered = true;
    _path = null;
    _beginClosing();
    Navigator.of(context).pop(path);
  }

  String _fmt(Duration d) {
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final theme = FluxTheme.of(context);
    final scheme = theme.colorScheme;
    final l10n = context.l10n;
    final recording = _phase == _Phase.recording;
    final ready = _phase == _Phase.recorded;
    return PopScope(
      canPop: _phase == _Phase.idle,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _requestClose();
        } else if (!_delivered) {
          _beginClosing();
        }
      },
      child: FluxSheetScaffold(
        title: l10n.editor_voice,
        style: FluxSheetVariant.card,
        onClose: _requestClose,
        actions: [
          if (ready)
            FluxButton(onPressed: _send, child: Text(l10n.common_send)),
        ],
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                switch (_phase) {
                  _Phase.idle => l10n.editor_voiceHint,
                  _Phase.recording => l10n.editor_voiceRecording,
                  _Phase.recorded => l10n.editor_voiceReview,
                },
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: recording ? scheme.error : scheme.onSurfaceVariant,
                ),
              ),
              if (_error case final error?) ...[
                const SizedBox(height: 8),
                Text(
                  error,
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.error,
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Text(
                _fmt(_elapsed),
                style: theme.textTheme.displayMedium?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              RepaintBoundary(
                child: CustomPaint(
                  size: const Size(double.infinity, 84),
                  painter: _VoiceWaveform(_levels, scheme.primary),
                ),
              ),
              const SizedBox(height: 10),
              if (!ready)
                FluxIconButton(
                  label: recording
                      ? l10n.editor_voiceStop
                      : l10n.editor_voiceStart,
                  onPressed: recording ? _stop : _start,
                  iconSize: 32,
                  style: FluxButtonStyle.fixed(
                    fixedSize: const Size.square(68),
                    shape: theme.shapes.circle() as OutlinedBorder,
                    backgroundColor: recording
                        ? scheme.errorContainer
                        : scheme.primaryContainer,
                    foregroundColor: recording
                        ? scheme.onErrorContainer
                        : scheme.onPrimaryContainer,
                  ),
                  icon: AppIcon(
                    recording ? AppIcons.stop : AppIcons.microphone,
                  ),
                )
              else
                StreamBuilder<PlayerState>(
                  key: ObjectKey(_player),
                  stream: _player?.playerStateStream,
                  initialData: _player?.playerState,
                  builder: (context, snap) {
                    final state = snap.data;
                    final playing =
                        state?.playing == true &&
                        state?.processingState != ProcessingState.completed;
                    return FluxActionButtonGroup(
                      children: [
                        FluxButton(
                          variant: FluxButtonVariant.tonal,
                          onPressed: _retake,
                          child: Text(l10n.editor_voiceRetake),
                        ),
                        FluxButton(
                          variant: FluxButtonVariant.tonal,
                          icon: AppIcon(
                            playing ? AppIcons.pause : AppIcons.play,
                          ),
                          onPressed: _togglePreview,
                          child: Text(
                            playing
                                ? l10n.editor_voicePause
                                : l10n.editor_voicePlay,
                          ),
                        ),
                      ],
                    );
                  },
                ),
              if (kDebugMode && _phase == _Phase.idle) ...[
                const SizedBox(height: 10),
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  icon: AppIcon(AppIcons.lab, size: 16),
                  onPressed: _debugSynthesize,
                  child: Text(
                    l10n.editor_voiceDebug,
                    style: theme.textTheme.bodySmall,
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// 只保存最近一屏的幅度，更新时不触发布局或重建录音面板。
class _VoiceLevels extends ChangeNotifier {
  final _bars = List<double>.filled(56, 0);
  int _head = 0;
  int get length => _bars.length;
  double operator [](int index) => _bars[(_head + index) % length];

  void add(double value) {
    _bars[_head] = value;
    _head = (_head + 1) % length;
    notifyListeners();
  }

  void clear() {
    _bars.fillRange(0, length, 0);
    _head = 0;
    notifyListeners();
  }
}

class _VoiceWaveform extends CustomPainter {
  _VoiceWaveform(this.levels, this.color) : super(repaint: levels);
  final _VoiceLevels levels;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final step = size.width / levels.length;
    final center = size.height / 2;
    final paint = Paint()
      ..color = color
      ..strokeWidth = step.clamp(1.0, 6.0) * .58
      ..strokeCap = StrokeCap.round;
    for (var i = 0; i < levels.length; i++) {
      final x = step * (i + .5);
      final half = 1 + levels[i] * (center - 6);
      canvas.drawLine(
        Offset(x, center - half),
        Offset(x, center + half),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_VoiceWaveform old) =>
      levels != old.levels || color != old.color;
}
