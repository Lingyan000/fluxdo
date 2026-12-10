/// 进程 ffmpeg 转码腿(Windows / Linux)。
///
/// ffmpeg 二进制**随安装包分发**(windows/linux 的 CMakeLists 构建期
/// 下载打入,开发机缓存一次)—— 运行时零下载(终端用户网络不可控,
/// 曾试过运行时下载被否)。查找顺序:①主程序同目录随包版 → ②系统
/// PATH → ③不可用提示。pubspec 无任何 ffmpeg 依赖,移动端构建完全
/// 不感知(平台选择在各端原生构建系统里完成,不在 Dart 依赖层)。
///
/// 进度:`-progress pipe:1 -nostats` 输出 `out_time_ms=` 行 ÷ 总时长
/// (该字段实为微秒,ffmpeg 历史命名坑)。
/// probe:ffmpeg-static 不带 ffprobe —— 用 `ffmpeg -i` 的 stderr 解析
/// `Duration:` 行与 `Stream ... Video:` 行(经典兜底,格式多年稳定)。
///
/// 并发与隔离模型:
/// - 每次转码绑定独立任务对象，进程/进度/staging 文件彼此彻底隔离；
/// - 同一活跃 taskId 重复提交抛 `BUSY`，不同 taskId 按 FIFO 队列有序执行；
/// - 排队中任务可按 taskId 独立取消，绝不影响当前正在编码的任务；
/// - 等待 `exitCode` 与 stdout/stderr 订阅全部收尾后再释放任务并推进下一项，
///   消除迟到 stdout 污染下一次任务进度；
/// - 写入任务独享 staging 临时文件，成功后替换目标，失败/取消时清理 staging 残件。
library;

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show PlatformException;
import 'package:path/path.dart' as p;

import 'media_transcoder.dart';

typedef FfmpegProcessStarter =
    Future<Process> Function(String executable, List<String> arguments);

typedef FfmpegRenameHandler =
    Future<void> Function(File source, String destinationPath);

typedef FfmpegPublishHook =
    Future<void> Function(String? taskId, String outputPath);

class _FfmpegTranscodeTask {
  _FfmpegTranscodeTask({
    required this.internalId,
    required this.taskId,
    required this.spec,
    required this.completer,
  });

  final int internalId;
  final String? taskId;
  final TranscodeSpec spec;
  final Completer<bool> completer;

  Process? process;
  File? stagingFile;
  Duration totalDuration = Duration.zero;
  double progress = 0.0;
  bool cancelled = false;
  bool published = false;
  bool finished = false;
  Object? lastStdoutError;
}

class FfmpegProcessTranscoder extends MediaTranscoder {
  FfmpegProcessTranscoder._()
    : _processStarter = Process.start,
      _probeOverride = null,
      _renameOverride = null,
      _beforePublishHook = null,
      _beforeExdevCommitHook = null,
      _afterPublishHook = null;

  /// 仅供单测注入可控进程、探针与发布钩子，验证并发排队、迟到 stdout、发布提交点与残件清理。
  @visibleForTesting
  FfmpegProcessTranscoder.forTest({
    required this._ffmpegPath,
    required this._processStarter,
    this._probeOverride,
    this._renameOverride,
    this._beforePublishHook,
    this._beforeExdevCommitHook,
    this._afterPublishHook,
  });

  static final instance = FfmpegProcessTranscoder._();

  final FfmpegProcessStarter _processStarter;
  final Future<MediaProbeInfo?> Function(String path)? _probeOverride;
  final FfmpegRenameHandler? _renameOverride;
  final FfmpegPublishHook? _beforePublishHook;
  final FfmpegPublishHook? _beforeExdevCommitHook;
  final FfmpegPublishHook? _afterPublishHook;

  String? _ffmpegPath;
  int _nextInternalId = 0;
  _FfmpegTranscodeTask? _runningTask;
  final Queue<_FfmpegTranscodeTask> _queue = Queue<_FfmpegTranscodeTask>();
  final Map<String, _FfmpegTranscodeTask> _activeTasksById = {};

  @override
  Future<String?> ensureReady({void Function(String status)? onStatus}) async {
    if (_ffmpegPath != null) return null;
    // ① 随包分发:与主程序同目录(CMake install 到 bundle 根)
    final exeDir = File(Platform.resolvedExecutable).parent.path;
    final name = Platform.isWindows ? 'ffmpeg.exe' : 'ffmpeg';
    final bundled = File('$exeDir${Platform.pathSeparator}$name');
    if (await bundled.exists()) {
      _ffmpegPath = bundled.path;
      return null;
    }
    // ② 系统 PATH(用户自装的 ffmpeg)
    final probe = await Process.run(Platform.isWindows ? 'where' : 'which', [
      'ffmpeg',
    ]);
    final found = (probe.stdout as String)
        .trim()
        .split(RegExp(r'[\r\n]+'))
        .first
        .trim();
    if (probe.exitCode == 0 && found.isNotEmpty) {
      _ffmpegPath = found;
      return null;
    }
    return Platform.isLinux
        ? '未检测到 ffmpeg,请安装(如 sudo apt install ffmpeg)后重试'
        : '安装包缺少 ffmpeg 组件,请重新安装应用';
  }

  @override
  Future<MediaProbeInfo?> probe(String path) async {
    final override = _probeOverride;
    if (override != null) return override(path);
    final ffmpeg = _ffmpegPath;
    if (ffmpeg == null) return null;
    // `ffmpeg -i` 无输出目标必然非零退出,信息全在 stderr
    final res = await Process.run(ffmpeg, ['-hide_banner', '-i', path]);
    final err = res.stderr as String;
    final dur = parseFfmpegDuration(err);
    if (dur == null) return null;
    final videoLine =
        err.split('\n').where((line) => line.contains('Video:')).firstOrNull ??
        '';
    final audioLine =
        err.split('\n').where((line) => line.contains('Audio:')).firstOrNull ??
        '';
    final dimensions = RegExp(r'\b(\d{2,5})x(\d{2,5})\b').firstMatch(videoLine);
    final fps = RegExp(r'([\d.]+) fps').firstMatch(videoLine);
    final sampleRate = RegExp(r'(\d+) Hz').firstMatch(audioLine);
    final rotation = RegExp(r'rotation of (-?[\d.]+)').firstMatch(err);
    final quarterTurn =
        ((double.tryParse(rotation?[1] ?? '') ?? 0).abs().round() % 180) == 90;
    final width = int.tryParse(dimensions?[1] ?? '');
    final height = int.tryParse(dimensions?[2] ?? '');
    return MediaProbeInfo(
      width: quarterTurn ? height : width,
      height: quarterTurn ? width : height,
      fps: double.tryParse(fps?[1] ?? ''),
      hasAudio: audioLine.isNotEmpty,
      audioSampleRate: int.tryParse(sampleRate?[1] ?? ''),
      audioChannels: audioLine.contains('mono')
          ? 1
          : audioLine.contains('stereo')
          ? 2
          : null,
      duration: dur,
      hasVideo: RegExp(r'Stream #\d+:\d+.*: Video:').hasMatch(err),
    );
  }

  /// `Duration: 00:01:23.45` → Duration。公开做单测。
  static Duration? parseFfmpegDuration(String stderr) {
    final m = RegExp(r'Duration:\s*(\d+):(\d\d):(\d\d)\.(\d\d)')
        .firstMatch(stderr);
    if (m == null) return null;
    return Duration(
      hours: int.parse(m[1]!),
      minutes: int.parse(m[2]!),
      seconds: int.parse(m[3]!),
      milliseconds: int.parse(m[4]!) * 10,
    );
  }

  /// 组装 ffmpeg 参数(与社区脚本 profile 同款语义)。公开做单测。
  static List<String> buildArgs(TranscodeSpec spec) {
    final args = <String>['-y', '-hide_banner', '-i', spec.input];
    if (spec.audioOnly) {
      args.addAll(['-vn', '-c:a', 'aac', '-b:a', '${spec.audioBitrate}']);
      args.addAll(['-ac', '${spec.audioChannels}']);
      args.addAll(['-ar', '${spec.audioSampleRate}']);
    } else {
      args.addAll(['-map', '0:v:0', '-map', '0:a:0?']);
      // veryfast:x26x 速度/质量甜点(ultrafast 率失真最差,同码率
      // 明显更糊;桌面 CPU 扛得住)。HEVC 必须 -tag:v hvc1 ——
      // ffmpeg 默认写 hev1,Safari/AVFoundation 不认。
      if (spec.videoCodec == 'hevc') {
        args.addAll(['-c:v', 'libx265', '-preset', 'veryfast']);
        args.addAll(['-tag:v', 'hvc1']);
      } else {
        args.addAll(['-c:v', 'libx264', '-preset', 'veryfast']);
      }
      if (spec.maxHeight != null) {
        args.addAll(['-vf', 'scale=-2:${spec.maxHeight}']);
      }
      if (spec.fps != null) args.addAll(['-r', '${spec.fps}']);
      final v = spec.videoBitrate!;
      args.addAll(['-b:v', '$v', '-maxrate', '$v', '-bufsize', '${v * 2}']);
      args.addAll([
        '-c:a',
        'aac',
        '-b:a',
        '${spec.audioBitrate}',
        '-ac',
        '${spec.audioChannels}',
        '-ar',
        '${spec.audioSampleRate}',
      ]);
    }
    args.addAll(['-movflags', '+faststart']);
    args.addAll(['-progress', 'pipe:1', '-nostats']);
    args.add(spec.output);
    return args;
  }

  @override
  Future<bool> transcode(TranscodeSpec spec) {
    // 路径与参数校验必须先于 ffmpeg 就绪检查，避免未就绪时非法路径抛 StateError
    if (spec.input.trim().isEmpty || spec.output.trim().isEmpty) {
      return Future<bool>.error(
        PlatformException(code: 'ARGS', message: 'input/output 缺失'),
      );
    }
    if (isSameMediaFilePath(spec.input, spec.output)) {
      return Future<bool>.error(
        PlatformException(code: 'ARGS', message: 'input 与 output 不能相同'),
      );
    }
    final ffmpeg = _ffmpegPath;
    if (ffmpeg == null) {
      return Future<bool>.error(StateError('ffmpeg 未就绪(先 ensureReady)'));
    }
    final taskId =
        (spec.taskId != null && spec.taskId!.isNotEmpty) ? spec.taskId : null;
    if (taskId != null && _activeTasksById.containsKey(taskId)) {
      return Future<bool>.error(
        PlatformException(code: 'BUSY', message: '同一转码任务已在进行中'),
      );
    }

    final task = _FfmpegTranscodeTask(
      internalId: ++_nextInternalId,
      taskId: taskId,
      spec: spec,
      completer: Completer<bool>(),
    );
    if (taskId != null) {
      _activeTasksById[taskId] = task;
    }

    if (_runningTask == null) {
      _startTask(task, ffmpeg);
    } else {
      _queue.addLast(task);
    }
    return task.completer.future;
  }

  void _startTask(_FfmpegTranscodeTask task, String ffmpeg) {
    _runningTask = task;
    unawaited(_runTask(task, ffmpeg));
  }

  Future<void> _runTask(_FfmpegTranscodeTask task, String ffmpeg) async {
    Object? failure;
    StackTrace? failureStack;
    try {
      if (task.cancelled) return;
      task.totalDuration = (await probe(task.spec.input))?.duration ??
          Duration.zero;
      if (task.cancelled) return;

      final stagingFile = await _allocateStagingFile(task);
      task.stagingFile = stagingFile;
      final stagingSpec = TranscodeSpec(
        taskId: task.spec.taskId,
        input: task.spec.input,
        output: stagingFile.path,
        audioOnly: task.spec.audioOnly,
        audioBitrate: task.spec.audioBitrate,
        videoBitrate: task.spec.videoBitrate,
        videoCodec: task.spec.videoCodec,
        maxHeight: task.spec.maxHeight,
        fps: task.spec.fps,
        audioSampleRate: task.spec.audioSampleRate,
        audioChannels: task.spec.audioChannels,
      );

      final proc = await _processStarter(ffmpeg, buildArgs(stagingSpec));
      task.process = proc;

      final stdoutDone = Completer<void>();
      final stdoutSub = proc.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen(
            (line) {
              if (task.finished || task.totalDuration == Duration.zero) {
                return;
              }
              final m = RegExp(r'^out_time_ms=(\d+)').firstMatch(line);
              if (m != null) {
                final us = int.parse(m[1]!);
                task.progress = (us / 1000 / task.totalDuration.inMilliseconds)
                    .clamp(0.0, 1.0);
              }
            },
            onError: (Object error, StackTrace _) {
              // stdout 报错不是 EOF，仅记录错误，等待真正 onDone 后才推进队列
              task.lastStdoutError ??= error;
            },
            onDone: () {
              if (!stdoutDone.isCompleted) stdoutDone.complete();
            },
            cancelOnError: false,
          );
      // stderr 必须排空(不排 ffmpeg 写满管道会卡死)
      final stderrDone = proc.stderr.drain<void>().catchError((Object _) {});

      if (task.cancelled) {
        proc.kill();
      }

      final code = await proc.exitCode;
      // 必须等 stdout(真实 onDone) 与 stderr 订阅彻底收尾后再结束本任务，杜绝迟到 stdout 串味
      await Future.wait<void>([
        stdoutDone.future.catchError((Object _) {}),
        stderrDone,
      ]);
      await stdoutSub.cancel().catchError((Object _) {});

      if (task.cancelled) return;
      if (code != 0) {
        throw Exception('ffmpeg 转码失败(exit $code)');
      }

      if (!await stagingFile.exists()) {
        throw Exception('ffmpeg 转码输出文件缺失');
      }
      if (_beforePublishHook != null) {
        await _beforePublishHook(task.taskId, task.spec.output);
      }
      // 唯一发布提交点前最后一次取消拦截：未提交前取消直接删 staging 返回 false
      if (task.cancelled) return;
      final committed = await _publishStagingToFinal(task, stagingFile);
      if (!committed) return;
      // 发布提交点已落定：此后迟到的 cancel 绝不得把成功结果改写成 false
      task.stagingFile = null;
      task.published = true;
      task.progress = 1.0;
      if (_afterPublishHook != null) {
        await _afterPublishHook(task.taskId, task.spec.output);
      }
    } catch (error, stackTrace) {
      failure = error;
      failureStack = stackTrace;
    } finally {
      final leftover = task.stagingFile;
      task.stagingFile = null;
      if (leftover != null) {
        await _deleteQuietly(leftover);
      }
      task.finished = true;
      task.process = null;
      if (task.taskId != null &&
          identical(_activeTasksById[task.taskId], task)) {
        _activeTasksById.remove(task.taskId);
      }
      if (identical(_runningTask, task)) {
        _runningTask = null;
      }

      // 先推进队列中的下一个任务，再结算当前 Future
      _pumpQueue();

      if (!task.completer.isCompleted) {
        if (task.published) {
          task.completer.complete(true);
        } else if (task.cancelled) {
          task.completer.complete(false);
        } else if (failure != null) {
          task.completer.completeError(failure, failureStack);
        } else {
          task.completer.complete(false);
        }
      }
    }
  }

  void _pumpQueue() {
    if (_runningTask != null) return;
    final ffmpeg = _ffmpegPath;
    while (_queue.isNotEmpty && _runningTask == null) {
      final next = _queue.removeFirst();
      if (next.finished) continue;
      if (next.cancelled || ffmpeg == null) {
        next.finished = true;
        if (next.taskId != null &&
            identical(_activeTasksById[next.taskId], next)) {
          _activeTasksById.remove(next.taskId);
        }
        if (!next.completer.isCompleted) {
          if (next.cancelled) {
            next.completer.complete(false);
          } else {
            next.completer.completeError(StateError('ffmpeg 未就绪(先 ensureReady)'));
          }
        }
        continue;
      }
      _startTask(next, ffmpeg);
    }
  }

  Future<File> _allocateStagingFile(_FfmpegTranscodeTask task) async {
    final targetDir = Directory(p.dirname(task.spec.output));
    if (!await targetDir.exists()) {
      await targetDir.create(recursive: true);
    }
    final rawExt = p.extension(task.spec.output);
    final ext = rawExt.isNotEmpty
        ? rawExt
        : (task.spec.audioOnly ? '.m4a' : '.mp4');
    var attempt = 0;
    while (true) {
      final candidate = File(
        p.join(
          targetDir.path,
          '.fluxdo_ffmpeg_${task.internalId}_${DateTime.now().microsecondsSinceEpoch}_$attempt$ext',
        ),
      );
      if (!await candidate.exists()) {
        return candidate;
      }
      attempt++;
    }
  }

  Future<void> _renameFile(File source, String destinationPath) async {
    final override = _renameOverride;
    if (override != null) {
      await override(source, destinationPath);
      return;
    }
    await source.rename(destinationPath);
  }

  bool _isCrossDeviceError(FileSystemException error) {
    final code = error.osError?.errorCode;
    if (code == null) return false;
    return Platform.isWindows ? code == 17 : code == 18;
  }

  Future<bool> _publishStagingToFinal(
    _FfmpegTranscodeTask task,
    File staging,
  ) async {
    final outputPath = task.spec.output;
    final targetType = await FileSystemEntity.type(
      outputPath,
      followLinks: false,
    );
    if (targetType == FileSystemEntityType.directory) {
      throw FileSystemException('目标路径是目录，无法覆盖', outputPath);
    }
    if (task.cancelled) return false;
    try {
      await _renameFile(staging, outputPath);
      return true;
    } on FileSystemException catch (error) {
      // 仅在明确跨设备移动(EXDEV)且目标非目录时允许经同目录副本安全替换，
      // 其他 rename 错误直接失败以保留已有目标原始字节。
      if (!_isCrossDeviceError(error)) rethrow;
      if (task.cancelled) return false;
      final recheckedType = await FileSystemEntity.type(
        outputPath,
        followLinks: false,
      );
      if (recheckedType == FileSystemEntityType.directory) {
        throw FileSystemException('目标路径是目录，无法覆盖', outputPath);
      }
      final targetDir = Directory(p.dirname(outputPath));
      final siblingTemp = File(
        p.join(
          targetDir.path,
          '.fluxdo_ffmpeg_publish_${task.internalId}_${DateTime.now().microsecondsSinceEpoch}.tmp',
        ),
      );
      try {
        await staging.copy(siblingTemp.path);
        if (_beforeExdevCommitHook != null) {
          await _beforeExdevCommitHook(task.taskId, outputPath);
        }
        // 跨设备副本写完后、发起最终 rename 覆盖目标紧前的最终取消仲裁：
        // 若复制期间已取消，立刻清理副本并返回 false（外层清理 staging），绝不覆盖旧目标。
        if (task.cancelled) {
          await _deleteQuietly(siblingTemp);
          return false;
        }
        await _renameFile(siblingTemp, outputPath);
        await _deleteQuietly(staging);
        return true;
      } catch (_) {
        await _deleteQuietly(siblingTemp);
        rethrow;
      }
    }
  }

  Future<void> _deleteQuietly(File file) async {
    try {
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  @override
  Future<double> progress({String? taskId}) async {
    if (taskId != null && taskId.isNotEmpty) {
      final task = _activeTasksById[taskId];
      if (task == null || task.finished || !identical(task, _runningTask)) {
        return 0;
      }
      return task.progress;
    }
    final running = _runningTask;
    if (running == null || running.finished) return 0;
    return running.progress;
  }

  @override
  Future<void> cancel({String? taskId}) async {
    if (taskId != null && taskId.isNotEmpty) {
      final task = _activeTasksById[taskId];
      if (task == null || task.finished) return;
      task.cancelled = true;
      if (identical(task, _runningTask)) {
        task.process?.kill();
        return;
      }
      // 排队中的任务立即移出队列并结算取消，绝不影响当前正在编码的任务
      _queue.remove(task);
      task.finished = true;
      if (identical(_activeTasksById[taskId], task)) {
        _activeTasksById.remove(taskId);
      }
      if (!task.completer.isCompleted) {
        task.completer.complete(false);
      }
      return;
    }
    final running = _runningTask;
    if (running == null || running.finished) return;
    running.cancelled = true;
    running.process?.kill();
  }
}
