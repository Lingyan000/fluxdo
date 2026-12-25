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
import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart' show MissingPluginException;
import 'package:just_audio/just_audio.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import '../../services/media_transcoder/media_transcoder.dart';
import '../../utils/dialog_utils.dart';
import 'debug_voice_sample.dart';

/// 弹出录音面板;完成返回录音文件路径(m4a),取消返回 null。
///
/// isDismissible/enableDrag 均为 false:录音在途误关会丢录音。
///
/// 注意这两个参数**不影响** popGestureEnabled(实测:两者为 false 时它
/// 仍为 true,手势照样能把面板拖走)—— 想挡住预测返回手势得靠 PopScope。
/// 故内层用 PopScope(canPop: 非录音/试听态) 让「有内容可丢」时否决手势,
/// 与 reply_sheet 的做法同构。
Future<String?> showVoiceRecorderSheet(BuildContext context) {
  return showAppBottomSheet<String>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    showDragHandle: true,
    builder: (_) => const _VoiceRecorderSheet(),
  );
}

/// 仅供单测注入可控录音器与临时目录，验证异步启动期间关闭面板时的清理。
@visibleForTesting
Widget buildVoiceRecorderSheetForTest({
  AudioRecorder Function()? recorderFactory,
  Future<Directory> Function()? tempDirProvider,
}) => _VoiceRecorderSheet(
  recorderFactory: recorderFactory,
  tempDirProvider: tempDirProvider,
);

/// 录制时长上限(32kbps 下 ≈ 2.4MB,留足 4MB 余量)。
const _kMaxRecordDuration = Duration(minutes: 10);

class _VoiceRecorderSheet extends StatefulWidget {
  const _VoiceRecorderSheet({
    this.recorderFactory,
    this.tempDirProvider,
  });

  final AudioRecorder Function()? recorderFactory;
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
  double _amplitude = 0; // 0..1 归一化(录制中脉冲指示)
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
    final gen = ++_startGeneration;
    _starting = true;
    final recorder =
        _recorder ??= widget.recorderFactory?.call() ?? AudioRecorder();
    String? startedPath;
    var recorderStarted = false;
    try {
      try {
        if (!await recorder.hasPermission()) {
          if (_isInactive || gen != _startGeneration) {
            await _cleanupAbortedStart(recorder);
            return;
          }
          setState(() => _error = '未获得麦克风权限,请在系统设置中允许');
          return;
        }
      } on MissingPluginException {
        if (_isInactive || gen != _startGeneration) {
          await _cleanupAbortedStart(recorder);
          return;
        }
        // 新加的原生插件,热重启不注册平台实现 —— 只能完整冷启动
        setState(() => _error = '录音组件未就绪,请完全退出并重新打开应用');
        return;
      } catch (e) {
        if (_isInactive || gen != _startGeneration) {
          await _cleanupAbortedStart(recorder);
          return;
        }
        setState(() => _error = '录音初始化失败:$e');
        return;
      }
      if (_isInactive || gen != _startGeneration) {
        await _cleanupAbortedStart(recorder);
        return;
      }
      final dir = await (widget.tempDirProvider?.call() ??
          getTemporaryDirectory());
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
          setState(() => _error = '录音启动失败:$e');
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
        if (!_isInactive) setState(() => _amplitude = norm);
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
    _ticker?.cancel();
    _ticker = null;
    final ampSub = _ampSub;
    _ampSub = null;
    await ampSub?.cancel();
    final path = await _recorder?.stop();
    if (_isInactive) {
      if (!_delivered && path != null && path.isNotEmpty) {
        await _deleteVoiceTempFile(path);
      }
      return;
    }
    if (path == null) {
      setState(() {
        _phase = _Phase.idle;
        _error = '录音失败,请重试';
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
    setState(() => _error = null);
    const duration = Duration(seconds: 8);
    String path;
    try {
      path = await synthesizeTestVoiceWav(duration: duration);
    } catch (e) {
      if (mounted) setState(() => _error = '合成失败:$e');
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
        final ok = await transcoder.transcode(TranscodeSpec(
          taskId: taskId,
          input: wavPath,
          output: m4a,
          audioOnly: true,
          audioBitrate: 32000,
          audioSampleRate: 16000,
          audioChannels: 1,
        ));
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
    if (path == null) return;
    final player = _player ??= AudioPlayer();
    if (player.playing) {
      await player.pause();
      return;
    }
    if (player.audioSource == null ||
        player.processingState == ProcessingState.completed) {
      await player.setFilePath(path);
    }
    unawaited(player.play());
  }

  Future<void> _retake() async {
    await _player?.stop();
    final old = _path;
    if (old != null) {
      unawaited(File(old).delete().catchError((_) => File(old)));
    }
    setState(() {
      _phase = _Phase.idle;
      _path = null;
      _elapsed = Duration.zero;
    });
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
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return PopScope(
      // 录制中/已录待发时否决返回:此时有内容可丢。isDismissible/enableDrag
      // 为 false 只挡点击遮罩与下拉,**挡不住预测返回手势**(实测两者为
      // false 时 popGestureEnabled 仍为 true),必须靠 PopScope。
      canPop: _phase == _Phase.idle,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop && !_delivered) {
          _beginClosing();
        }
      },
      child: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('语音消息', style: theme.textTheme.titleMedium),
              const SizedBox(height: 4),
              Text(
                switch (_phase) {
                  _Phase.idle => '点击开始录制(最长 10 分钟)',
                  _Phase.recording => '录制中…',
                  _Phase.recorded => '试听确认后发送',
                },
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
              if (_error != null) ...[
                const SizedBox(height: 8),
                Text(_error!,
                    style:
                        theme.textTheme.bodySmall?.copyWith(color: scheme.error)),
              ],
              const SizedBox(height: 20),
              Text(
                _fmt(_elapsed),
                style: theme.textTheme.displaySmall?.copyWith(
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
              const SizedBox(height: 20),
              // 主按钮:录制/停止(录制中带幅度脉冲圈)
              if (_phase != _Phase.recorded)
                GestureDetector(
                  onTap: _phase == _Phase.recording ? _stop : _start,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 120),
                    width: 76 + (_phase == _Phase.recording ? _amplitude * 14 : 0),
                    height: 76 + (_phase == _Phase.recording ? _amplitude * 14 : 0),
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: _phase == _Phase.recording
                          ? scheme.errorContainer
                          : scheme.primaryContainer,
                    ),
                    child: AppIcon(
                      _phase == _Phase.recording
                          ? AppIcons.stop
                          : AppIcons.microphone,
                      size: 34,
                      color: _phase == _Phase.recording
                          ? scheme.onErrorContainer
                          : scheme.onPrimaryContainer,
                    ),
                  ),
                )
              else
                // 试听行
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    StreamBuilder<PlayerState>(
                      stream: _player?.playerStateStream,
                      builder: (context, snap) {
                        final playing = (snap.data?.playing ?? false) &&
                            snap.data?.processingState !=
                                ProcessingState.completed;
                        return IconButton.filledTonal(
                          iconSize: 32,
                          icon: AppIcon(
                            playing ? AppIcons.pause : AppIcons.play,
                          ),
                          onPressed: _togglePreview,
                        );
                      },
                    ),
                  ],
                ),
              if (kDebugMode && _phase == _Phase.idle) ...[
                const SizedBox(height: 10),
                TextButton.icon(
                  icon: AppIcon(AppIcons.lab, size: 16),
                  label: const Text('生成测试音频(debug)',
                      style: TextStyle(fontSize: 12)),
                  onPressed: _debugSynthesize,
                ),
              ],
              const SizedBox(height: 24),
              Row(
                children: [
                  TextButton(onPressed: _cancel, child: const Text('取消')),
                  const Spacer(),
                  if (_phase == _Phase.recorded) ...[
                    TextButton(onPressed: _retake, child: const Text('重录')),
                    const SizedBox(width: 8),
                    FilledButton.icon(
                      icon: AppIcon(AppIcons.paperPlane, size: 18),
                      label: const Text('发送'),
                      onPressed: _send,
                    ),
                  ],
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
