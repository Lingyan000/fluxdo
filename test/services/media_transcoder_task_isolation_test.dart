import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/services/media_transcoder/ffmpeg_process_transcoder.dart';
import 'package:fluxdo/services/media_transcoder/media_compressor.dart';
import 'package:fluxdo/services/media_transcoder/media_transcoder.dart';
import 'package:fluxdo/widgets/markdown_editor/media_upload_helper.dart';

/// 可控的假进程实现，用于精确验证 FFmpeg 迟到 stdout、取消、非零退出与排队行为。
class _FakeProcess implements Process {
  _FakeProcess({required this.outputPath, this.onKill});

  final String outputPath;
  final void Function(_FakeProcess proc)? onKill;

  final Completer<int> exitCodeCompleter = Completer<int>();
  final StreamController<List<int>> stdoutController =
      StreamController<List<int>>();
  final StreamController<List<int>> stderrController =
      StreamController<List<int>>();
  bool killed = false;

  void emitStdoutLine(String line) {
    if (!stdoutController.isClosed) {
      stdoutController.add(utf8.encode('$line\n'));
    }
  }

  Future<void> closeStreams() async {
    if (!stdoutController.isClosed) {
      await stdoutController.close();
    }
    if (!stderrController.isClosed) {
      await stderrController.close();
    }
  }

  @override
  Future<int> get exitCode => exitCodeCompleter.future;

  @override
  Stream<List<int>> get stdout => stdoutController.stream;

  @override
  Stream<List<int>> get stderr => stderrController.stream;

  @override
  IOSink get stdin => throw UnimplementedError();

  @override
  int get pid => 4242;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    onKill?.call(this);
    return true;
  }
}

/// 模拟原生端（Android / Apple）按 taskId 排队隔离契约的测试转码器。
class _TaskAwareMockTranscoder extends MediaTranscoder {
  final List<TranscodeSpec> startedSpecs = [];
  final List<String?> progressTaskIds = [];
  final List<String?> cancelTaskIds = [];

  final Map<String, Completer<MediaProbeInfo?>> pendingProbes = {};

  String? activeTaskId;
  Completer<bool>? activeTranscodeCompleter;
  Completer<void>? _nextStartSignal;
  Completer<void>? _nextQueuedSignal;
  String? activeOutputPath;
  double activeProgress = 0.0;
  int outputSizeBytes = 8000;

  final List<({TranscodeSpec spec, Completer<bool> completer})> _queue = [];
  final Set<String> _activeIds = {};

  Future<void> waitForNextTranscodeStart() {
    if (activeTranscodeCompleter != null) {
      return Future<void>.value();
    }
    _nextStartSignal ??= Completer<void>();
    return _nextStartSignal!.future;
  }

  Future<void> waitForNextQueued() {
    if (_queue.isNotEmpty) {
      return Future<void>.value();
    }
    _nextQueuedSignal ??= Completer<void>();
    return _nextQueuedSignal!.future;
  }

  @override
  Future<MediaProbeInfo?> probe(String path) async {
    final pending = pendingProbes.remove(path);
    if (pending != null) {
      return pending.future;
    }
    return const MediaProbeInfo(
      duration: Duration(seconds: 2),
      hasVideo: true,
      hasAudio: true,
      audioChannels: 2,
      audioSampleRate: 44100,
      width: 320,
      height: 240,
    );
  }

  @override
  Future<bool> transcode(TranscodeSpec spec) {
    final taskId = spec.taskId;
    if (taskId != null && taskId.isNotEmpty && _activeIds.contains(taskId)) {
      return Future<bool>.error(
        PlatformException(code: 'BUSY', message: '同一转码任务已在进行中'),
      );
    }
    if (taskId != null && taskId.isNotEmpty) {
      _activeIds.add(taskId);
    }
    final completer = Completer<bool>();
    if (activeTranscodeCompleter == null) {
      _start(spec, completer);
    } else {
      _queue.add((spec: spec, completer: completer));
      final queuedSignal = _nextQueuedSignal;
      _nextQueuedSignal = null;
      if (queuedSignal != null && !queuedSignal.isCompleted) {
        queuedSignal.complete();
      }
    }
    return completer.future;
  }

  void _start(TranscodeSpec spec, Completer<bool> completer) {
    startedSpecs.add(spec);
    activeTaskId = spec.taskId;
    activeOutputPath = spec.output;
    activeTranscodeCompleter = completer;
    final startSignal = _nextStartSignal;
    _nextStartSignal = null;
    if (startSignal != null && !startSignal.isCompleted) {
      startSignal.complete();
    }
    completer.future.whenComplete(() {
      if (spec.taskId != null) {
        _activeIds.remove(spec.taskId);
      }
      if (identical(activeTranscodeCompleter, completer)) {
        activeTranscodeCompleter = null;
        activeTaskId = null;
        activeOutputPath = null;
        activeProgress = 0.0;
      }
      if (_queue.isNotEmpty && activeTranscodeCompleter == null) {
        final next = _queue.removeAt(0);
        _start(next.spec, next.completer);
      }
    });
  }

  Future<void> completeActiveTranscode() async {
    final completer = activeTranscodeCompleter;
    final outputPath = activeOutputPath;
    if (completer != null && !completer.isCompleted && outputPath != null) {
      await File(outputPath).writeAsBytes(List.filled(outputSizeBytes, 1));
      completer.complete(true);
    }
  }

  @override
  Future<double> progress({String? taskId}) async {
    progressTaskIds.add(taskId);
    if (activeTranscodeCompleter == null) return 0.0;
    if (taskId != null && taskId.isNotEmpty && taskId != activeTaskId) {
      return 0.0;
    }
    return activeProgress;
  }

  @override
  Future<void> cancel({String? taskId}) async {
    cancelTaskIds.add(taskId);
    if (taskId != null && taskId.isNotEmpty) {
      final queuedIndex = _queue.indexWhere((e) => e.spec.taskId == taskId);
      if (queuedIndex >= 0) {
        final item = _queue.removeAt(queuedIndex);
        _activeIds.remove(taskId);
        if (!item.completer.isCompleted) {
          item.completer.complete(false);
        }
        return;
      }
      if (taskId != activeTaskId) return;
    }
    final completer = activeTranscodeCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.complete(false);
    }
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.fluxdo/media_transcode');

  group('MethodChannel 公共协议编码、ARGS 校验与 taskId 隔离', () {
    tearDown(() {
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    });

    test('TranscodeSpec.toChannelMap 仅在非空时写入 taskId', () {
      const withoutId = TranscodeSpec(
        input: '/tmp/in.mp4',
        output: '/tmp/out.mp4',
        audioBitrate: 64000,
      );
      expect(withoutId.toChannelMap().containsKey('taskId'), isFalse);

      const withId = TranscodeSpec(
        taskId: 'task_42',
        input: '/tmp/in.mp4',
        output: '/tmp/out.mp4',
        audioBitrate: 64000,
      );
      expect(withId.toChannelMap()['taskId'], 'task_42');
    });

    test('_ChannelTranscoder 在缺参或 input==output 时直接抛 ARGS 且不触碰原生通道', () async {
      var channelCalls = 0;
      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        channelCalls++;
        return true;
      });

      final tempDir = await Directory.systemTemp.createTemp('ch-args-');
      addTearDown(() => tempDir.delete(recursive: true));
      final source = File('${tempDir.path}${Platform.pathSeparator}same.mp4')
        ..writeAsBytesSync([1, 2, 3, 4]);
      final transcoder = MediaTranscoder.channelInstanceForTest;

      await expectLater(
        transcoder.transcode(
          const TranscodeSpec(input: '', output: '/tmp/out.mp4', audioBitrate: 64000),
        ),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'ARGS')),
      );
      await expectLater(
        transcoder.transcode(
          TranscodeSpec(
            input: source.path,
            output: '${tempDir.path}${Platform.pathSeparator}.${Platform.pathSeparator}same.mp4',
            audioBitrate: 64000,
          ),
        ),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'ARGS')),
      );
      expect(channelCalls, 0);
      expect(source.existsSync(), isTrue);
      expect(source.readAsBytesSync(), [1, 2, 3, 4]);
    });

    test('_ChannelTranscoder 严格遵守 transcode/progress/cancel 协议格式与 FIFO 排队隔离语义', () async {
      final recorded = <(String, Object?)>[];
      final startedA = Completer<void>();
      final queuedB = Completer<void>();
      String? activeTaskId;
      Completer<bool>? activeCompleter;
      var activeProgress = 0.0;
      final queued = <({String? taskId, Completer<bool> completer})>[];
      final activeIds = <String>{};

      String? extractTaskId(Object? args) {
        if (args is String) return args.isEmpty ? null : args;
        if (args is Map) {
          final id = args['taskId'];
          if (id is String && id.isNotEmpty) return id;
        }
        return null;
      }

      void startTask(String? taskId, Completer<bool> completer) {
        activeTaskId = taskId;
        activeProgress = 0.65;
        activeCompleter = completer;
        if (taskId == 'taskA' && !startedA.isCompleted) {
          startedA.complete();
        }
        completer.future.whenComplete(() {
          if (taskId != null) activeIds.remove(taskId);
          if (identical(activeCompleter, completer)) {
            activeCompleter = null;
            activeTaskId = null;
            activeProgress = 0.0;
          }
          if (queued.isNotEmpty && activeCompleter == null) {
            final next = queued.removeAt(0);
            startTask(next.taskId, next.completer);
          }
        });
      }

      binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (
        call,
      ) async {
        recorded.add((call.method, call.arguments));
        switch (call.method) {
          case 'transcode':
            final args = Map<String, Object?>.from(call.arguments as Map);
            final taskId = args['taskId'] as String?;
            if (taskId != null &&
                taskId.isNotEmpty &&
                activeIds.contains(taskId)) {
              throw PlatformException(code: 'BUSY', message: 'busy');
            }
            if (taskId != null && taskId.isNotEmpty) {
              activeIds.add(taskId);
            }
            final completer = Completer<bool>();
            if (activeCompleter == null) {
              startTask(taskId, completer);
            } else {
              queued.add((taskId: taskId, completer: completer));
              if (taskId == 'taskB' && !queuedB.isCompleted) {
                queuedB.complete();
              }
            }
            return completer.future;
          case 'progress':
            final reqId = extractTaskId(call.arguments);
            if (activeCompleter == null) return 0.0;
            if (reqId != null && reqId != activeTaskId) return 0.0;
            return activeProgress;
          case 'cancel':
            final reqId = extractTaskId(call.arguments);
            if (reqId != null) {
              final idx = queued.indexWhere((e) => e.taskId == reqId);
              if (idx >= 0) {
                final item = queued.removeAt(idx);
                activeIds.remove(reqId);
                if (!item.completer.isCompleted) item.completer.complete(false);
                return null;
              }
            }
            if (activeCompleter != null &&
                !activeCompleter!.isCompleted &&
                (reqId == null || reqId == activeTaskId)) {
              activeCompleter!.complete(false);
            }
            return null;
          default:
            return null;
        }
      });

      final transcoder = MediaTranscoder.channelInstanceForTest;

      // 无参调用发送 null
      expect(await transcoder.progress(), 0.0);
      await transcoder.cancel();
      expect(recorded[0].$1, 'progress');
      expect(recorded[0].$2, isNull);
      expect(recorded[1].$1, 'cancel');
      expect(recorded[1].$2, isNull);

      // 启动 taskA，再并发提交不同 taskId 的 taskB 进入 FIFO 队列
      final futureA = transcoder.transcode(
        const TranscodeSpec(
          taskId: 'taskA',
          input: '/tmp/a.mp4',
          output: '/tmp/out_taskA.mp4',
          audioBitrate: 64000,
        ),
      );
      await startedA.future;

      final futureB = transcoder.transcode(
        const TranscodeSpec(
          taskId: 'taskB',
          input: '/tmp/b.mp4',
          output: '/tmp/out_taskB.mp4',
          audioBitrate: 64000,
        ),
      );
      await queuedB.future;

      // 重复提交同一活跃 taskId 才报 BUSY
      await expectLater(
        transcoder.transcode(
          const TranscodeSpec(
            taskId: 'taskA',
            input: '/tmp/a.mp4',
            output: '/tmp/out_taskA_dup.mp4',
            audioBitrate: 64000,
          ),
        ),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'BUSY')),
      );

      // 排队中 taskB 进度为 0.0，取消 taskB 直接移出队列结算 false 且不影响 taskA
      expect(await transcoder.progress(taskId: 'taskB'), 0.0);
      await transcoder.cancel(taskId: 'taskB');
      expect(await futureB, isFalse);
      expect(await transcoder.progress(taskId: 'taskA'), 0.65);

      // 验证线上参数为 {'taskId': ...}
      expect(recorded[5].$1, 'progress');
      expect(recorded[5].$2, {'taskId': 'taskB'});
      expect(recorded[6].$1, 'cancel');
      expect(recorded[6].$2, {'taskId': 'taskB'});
      expect(recorded[7].$1, 'progress');
      expect(recorded[7].$2, {'taskId': 'taskA'});

      // 匹配 taskId 精准取消 taskA，transcode 返回 false
      await transcoder.cancel(taskId: 'taskA');
      expect(await futureA, isFalse);
      expect(await transcoder.progress(taskId: 'taskA'), 0.0);
    });
  });

  group('FfmpegProcessTranscoder 排队隔离、迟到 stdout 与 staging 残件清理', () {
    late Directory tempDir;
    late File inputA;
    late File inputB;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('ffmpeg-isolation-');
      inputA = File('${tempDir.path}${Platform.pathSeparator}a.mp4')
        ..writeAsBytesSync(List.filled(1024, 3));
      inputB = File('${tempDir.path}${Platform.pathSeparator}b.mp4')
        ..writeAsBytesSync(List.filled(1024, 5));
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    List<File> listStagingFiles() => tempDir
        .listSync()
        .whereType<File>()
        .where((f) => f.path.contains('.fluxdo_ffmpeg_'))
        .toList();

    test('A/B 并发排队时取消 B 不影响 A，A 正常完成且按 staging 原子落盘', () async {
      final startedProcs = <_FakeProcess>[];
      final startedA = Completer<void>();

      final ffmpeg = FfmpegProcessTranscoder.forTest(
        ffmpegPath: 'fake-ffmpeg',
        probeOverride: (_) async => const MediaProbeInfo(
          duration: Duration(seconds: 2),
          hasVideo: true,
        ),
        processStarter: (_, args) async {
          final proc = _FakeProcess(outputPath: args.last);
          startedProcs.add(proc);
          if (!startedA.isCompleted) startedA.complete();
          return proc;
        },
      );

      final outA = '${tempDir.path}${Platform.pathSeparator}out_a.mp4';
      final outB = '${tempDir.path}${Platform.pathSeparator}out_b.mp4';

      final futureA = ffmpeg.transcode(
        TranscodeSpec(
          taskId: 'taskA',
          input: inputA.path,
          output: outA,
          audioBitrate: 64000,
          videoBitrate: 200000,
        ),
      );
      await startedA.future;

      // B 并发提交进入 FIFO 队列，不启动第二个进程
      final futureB = ffmpeg.transcode(
        TranscodeSpec(
          taskId: 'taskB',
          input: inputB.path,
          output: outB,
          audioBitrate: 64000,
          videoBitrate: 200000,
        ),
      );
      expect(startedProcs, hasLength(1));

      // A 推进进度，B 排队中进度保持 0.0
      startedProcs.single.emitStdoutLine('out_time_ms=1000000');
      await Future<void>.delayed(Duration.zero);
      expect(await ffmpeg.progress(taskId: 'taskA'), closeTo(0.5, 0.01));
      expect(await ffmpeg.progress(taskId: 'taskB'), 0.0);

      // 取消排队中的 B，不影响正在编码的 A
      await ffmpeg.cancel(taskId: 'taskB');
      expect(await futureB, isFalse);
      expect(startedProcs.single.killed, isFalse);
      expect(File(outB).existsSync(), isFalse);

      // 完成 A：写 staging 并关闭进程
      File(startedProcs.single.outputPath).writeAsBytesSync([11, 22, 33]);
      startedProcs.single.exitCodeCompleter.complete(0);
      await startedProcs.single.closeStreams();

      expect(await futureA, isTrue);
      expect(File(outA).readAsBytesSync(), [11, 22, 33]);
      expect(listStagingFiles(), isEmpty);
      expect(await ffmpeg.progress(taskId: 'taskA'), 0.0);
      expect(await ffmpeg.progress(), 0.0);
    });

    test('重复活跃 taskId、input==output、非零退出与已有目标文件均绝不误删原文件', () async {
      final startedProcs = <_FakeProcess>[];
      final started = Completer<void>();

      final ffmpeg = FfmpegProcessTranscoder.forTest(
        ffmpegPath: 'fake-ffmpeg',
        probeOverride: (_) async => const MediaProbeInfo(
          duration: Duration(seconds: 2),
          hasVideo: true,
        ),
        processStarter: (_, args) async {
          final proc = _FakeProcess(outputPath: args.last);
          startedProcs.add(proc);
          if (!started.isCompleted) started.complete();
          return proc;
        },
      );

      // 1) input == output 报 ARGS 且保留源文件
      await expectLater(
        ffmpeg.transcode(
          TranscodeSpec(
            taskId: 'samePath',
            input: inputA.path,
            output: '${tempDir.path}${Platform.pathSeparator}.${Platform.pathSeparator}a.mp4',
            audioBitrate: 64000,
            videoBitrate: 200000,
          ),
        ),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'ARGS')),
      );
      expect(inputA.existsSync(), isTrue);

      // 2) 预先存在的目标文件
      final existingTarget =
          File('${tempDir.path}${Platform.pathSeparator}existing.mp4')
            ..writeAsBytesSync([9, 8, 7]);

      final futureA = ffmpeg.transcode(
        TranscodeSpec(
          taskId: 'dupId',
          input: inputA.path,
          output: existingTarget.path,
          audioBitrate: 64000,
          videoBitrate: 200000,
        ),
      );
      await started.future;

      // 重复同一活跃 taskId 报 BUSY，原文件与运行中进程均完好
      await expectLater(
        ffmpeg.transcode(
          TranscodeSpec(
            taskId: 'dupId',
            input: inputB.path,
            output: existingTarget.path,
            audioBitrate: 64000,
            videoBitrate: 200000,
          ),
        ),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'BUSY')),
      );
      expect(existingTarget.readAsBytesSync(), [9, 8, 7]);

      // 模拟 staging 半成品 + 非零退出：仅删 staging，保留既有目标文件
      File(startedProcs.single.outputPath).writeAsBytesSync([1, 2]);
      startedProcs.single.exitCodeCompleter.complete(1);
      await startedProcs.single.closeStreams();

      await expectLater(futureA, throwsA(isA<Exception>()));
      expect(listStagingFiles(), isEmpty);
      expect(existingTarget.existsSync(), isTrue);
      expect(existingTarget.readAsBytesSync(), [9, 8, 7]);
    });

    test('exitCode 早于最后一行 stdout 时等订阅收尾，绝不污染下一任务进度且清理取消残件', () async {
      final startedProcs = <_FakeProcess>[];
      final startSignals = [Completer<void>(), Completer<void>()];
      var launchCount = 0;

      final ffmpeg = FfmpegProcessTranscoder.forTest(
        ffmpegPath: 'fake-ffmpeg',
        probeOverride: (_) async => const MediaProbeInfo(
          duration: Duration(seconds: 2),
          hasVideo: true,
        ),
        processStarter: (_, args) async {
          final index = launchCount++;
          final proc = _FakeProcess(
            outputPath: args.last,
            onKill: (p) {
              if (!p.exitCodeCompleter.isCompleted) {
                p.exitCodeCompleter.complete(137);
              }
              unawaited(p.closeStreams());
            },
          );
          startedProcs.add(proc);
          if (index < startSignals.length && !startSignals[index].isCompleted) {
            startSignals[index].complete();
          }
          return proc;
        },
      );

      final outA = '${tempDir.path}${Platform.pathSeparator}seq_a.mp4';
      final outB = '${tempDir.path}${Platform.pathSeparator}seq_b.mp4';

      final futureA = ffmpeg.transcode(
        TranscodeSpec(
          taskId: 'seqA',
          input: inputA.path,
          output: outA,
          audioBitrate: 64000,
          videoBitrate: 200000,
        ),
      );
      await startSignals[0].future;

      final futureB = ffmpeg.transcode(
        TranscodeSpec(
          taskId: 'seqB',
          input: inputB.path,
          output: outB,
          audioBitrate: 64000,
          videoBitrate: 200000,
        ),
      );

      // A 先写入 staging 并让 exitCode 提前完成，但 stdout 尚未发完/关闭
      final procA = startedProcs[0];
      File(procA.outputPath).writeAsBytesSync([42, 43]);
      procA.exitCodeCompleter.complete(0);
      await Future<void>.delayed(Duration.zero);

      // 此时 A 仍在等待 stdout 收尾，B 尚未启动
      expect(startSignals[1].isCompleted, isFalse);

      // A 发出迟到的最后一行进度并关闭 stdout
      procA.emitStdoutLine('out_time_ms=1900000');
      await procA.closeStreams();

      expect(await futureA, isTrue);
      await startSignals[1].future;

      // B 刚启动，进度必须为 0.0，绝不被 A 的 1900000us 迟到 stdout 污染
      expect(await ffmpeg.progress(taskId: 'seqB'), 0.0);
      expect(await ffmpeg.progress(taskId: 'seqA'), 0.0);

      // B 写出 staging 半成品后运行中取消：杀进程并清零 staging 残件
      final procB = startedProcs[1];
      File(procB.outputPath).writeAsBytesSync([99, 98, 97]);
      await ffmpeg.cancel(taskId: 'seqB');
      expect(await futureB, isFalse);
      expect(procB.killed, isTrue);
      expect(File(outB).existsSync(), isFalse);
      expect(listStagingFiles(), isEmpty);
      expect(await ffmpeg.progress(), 0.0);
    });

    test('未就绪时（ffmpegPath 为空）空路径与 input==output 仍优先返回 ARGS 且保留源文件', () async {
      final notReady = FfmpegProcessTranscoder.forTest(
        ffmpegPath: null,
        processStarter: (_, _) => throw StateError('不应启动进程'),
      );

      await expectLater(
        notReady.transcode(
          const TranscodeSpec(
            taskId: 'emptyArg',
            input: '',
            output: '/tmp/out.mp4',
            audioBitrate: 64000,
          ),
        ),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'ARGS')),
      );
      await expectLater(
        notReady.transcode(
          TranscodeSpec(
            taskId: 'sameNotReady',
            input: inputA.path,
            output: '${tempDir.path}${Platform.pathSeparator}.${Platform.pathSeparator}a.mp4',
            audioBitrate: 64000,
          ),
        ),
        throwsA(isA<PlatformException>().having((e) => e.code, 'code', 'ARGS')),
      );
      // 合法路径在未就绪时才抛 StateError
      await expectLater(
        notReady.transcode(
          TranscodeSpec(
            taskId: 'validNotReady',
            input: inputA.path,
            output: '${tempDir.path}${Platform.pathSeparator}valid_out.mp4',
            audioBitrate: 64000,
          ),
        ),
        throwsA(isA<StateError>()),
      );
      expect(inputA.existsSync(), isTrue);
    });

    test('唯一发布提交点：发布前取消不覆盖已有目标，发布后迟到取消不改写为 false', () async {
      final targetBefore =
          File('${tempDir.path}${Platform.pathSeparator}before_cancel.mp4')
            ..writeAsBytesSync([7, 7, 7]);
      final targetAfter =
          File('${tempDir.path}${Platform.pathSeparator}after_cancel.mp4')
            ..writeAsBytesSync([6, 6, 6]);

      late FfmpegProcessTranscoder ffmpeg;
      ffmpeg = FfmpegProcessTranscoder.forTest(
        ffmpegPath: 'fake-ffmpeg',
        probeOverride: (_) async => const MediaProbeInfo(
          duration: Duration(seconds: 2),
          hasVideo: true,
        ),
        processStarter: (_, args) async {
          final proc = _FakeProcess(outputPath: args.last);
          File(proc.outputPath).writeAsBytesSync([8, 8, 8]);
          proc.exitCodeCompleter.complete(0);
          unawaited(proc.closeStreams());
          return proc;
        },
        beforePublishHook: (taskId, _) async {
          if (taskId == 'preCancel') {
            await ffmpeg.cancel(taskId: 'preCancel');
          }
        },
        afterPublishHook: (taskId, _) async {
          if (taskId == 'postCancel') {
            await ffmpeg.cancel(taskId: 'postCancel');
          }
        },
      );

      // 1) 发布提交点前取消：保留旧目标原字节，清理 staging，返回 false
      final preOk = await ffmpeg.transcode(
        TranscodeSpec(
          taskId: 'preCancel',
          input: inputA.path,
          output: targetBefore.path,
          audioBitrate: 64000,
          videoBitrate: 200000,
        ),
      );
      expect(preOk, isFalse);
      expect(targetBefore.readAsBytesSync(), [7, 7, 7]);
      expect(listStagingFiles(), isEmpty);

      // 2) 发布提交点后迟到取消：绝不改写为 false，新目标完整保留
      final postOk = await ffmpeg.transcode(
        TranscodeSpec(
          taskId: 'postCancel',
          input: inputA.path,
          output: targetAfter.path,
          audioBitrate: 64000,
          videoBitrate: 200000,
        ),
      );
      expect(postOk, isTrue);
      expect(targetAfter.readAsBytesSync(), [8, 8, 8]);
      expect(listStagingFiles(), isEmpty);

      // 3) EXDEV 跨设备复制写完同目录副本后、发起最终 rename 紧前取消：
      // 返回 false、保留旧目标原字节、staging 与 publish 副本均清零
      final exdevTarget =
          File('${tempDir.path}${Platform.pathSeparator}exdev_keep.mp4')
            ..writeAsBytesSync([4, 5, 6]);
      final exdevCode = Platform.isWindows ? 17 : 18;
      var renameCalls = 0;
      late FfmpegProcessTranscoder exdevFfmpeg;
      exdevFfmpeg = FfmpegProcessTranscoder.forTest(
        ffmpegPath: 'fake-ffmpeg',
        probeOverride: (_) async => const MediaProbeInfo(
          duration: Duration(seconds: 2),
          hasVideo: true,
        ),
        processStarter: (_, args) async {
          final proc = _FakeProcess(outputPath: args.last);
          File(proc.outputPath).writeAsBytesSync([9, 9, 9]);
          proc.exitCodeCompleter.complete(0);
          unawaited(proc.closeStreams());
          return proc;
        },
        renameOverride: (src, dst) async {
          renameCalls++;
          if (renameCalls == 1) {
            throw FileSystemException(
              'cross-device link',
              dst,
              OSError('EXDEV', exdevCode),
            );
          }
          await src.rename(dst);
        },
        beforeExdevCommitHook: (taskId, _) async {
          // 此时副本已写入同目录，尚未发起第 2 次最终 rename
          expect(
            tempDir
                .listSync()
                .whereType<File>()
                .where((f) => f.path.contains('.fluxdo_ffmpeg_publish_')),
            isNotEmpty,
          );
          await exdevFfmpeg.cancel(taskId: taskId);
        },
      );

      final exdevOk = await exdevFfmpeg.transcode(
        TranscodeSpec(
          taskId: 'exdevCancel',
          input: inputA.path,
          output: exdevTarget.path,
          audioBitrate: 64000,
          videoBitrate: 200000,
        ),
      );
      expect(exdevOk, isFalse);
      expect(renameCalls, 1);
      expect(exdevTarget.readAsBytesSync(), [4, 5, 6]);
      expect(listStagingFiles(), isEmpty);
      expect(
        tempDir
            .listSync()
            .whereType<File>()
            .where((f) => f.path.contains('.fluxdo_ffmpeg_publish_')),
        isEmpty,
      );
    });

    test('目标替换失败保留旧目标原字节，空目录目标保持原状且清理 staging', () async {
      final existingTarget =
          File('${tempDir.path}${Platform.pathSeparator}keep_bytes.mp4')
            ..writeAsBytesSync([1, 2, 3, 4]);
      final emptyDirTarget = Directory(
        '${tempDir.path}${Platform.pathSeparator}empty_target_dir',
      )..createSync();

      final failingRenameFfmpeg = FfmpegProcessTranscoder.forTest(
        ffmpegPath: 'fake-ffmpeg',
        probeOverride: (_) async => const MediaProbeInfo(
          duration: Duration(seconds: 2),
          hasVideo: true,
        ),
        processStarter: (_, args) async {
          final proc = _FakeProcess(outputPath: args.last);
          File(proc.outputPath).writeAsBytesSync([9, 9, 9]);
          proc.exitCodeCompleter.complete(0);
          unawaited(proc.closeStreams());
          return proc;
        },
        renameOverride: (_, dst) async {
          throw FileSystemException(
            'rename rejected',
            dst,
            const OSError('EACCES', 13),
          );
        },
      );

      // 1) 非 EXDEV rename 失败：绝不无条件 copy 覆盖，旧目标原字节完好，staging 清理
      await expectLater(
        failingRenameFfmpeg.transcode(
          TranscodeSpec(
            taskId: 'renameFail',
            input: inputA.path,
            output: existingTarget.path,
            audioBitrate: 64000,
            videoBitrate: 200000,
          ),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(existingTarget.readAsBytesSync(), [1, 2, 3, 4]);
      expect(listStagingFiles(), isEmpty);

      // 2) 空目录目标：直接报错保留原空目录，staging 清理
      final normalFfmpeg = FfmpegProcessTranscoder.forTest(
        ffmpegPath: 'fake-ffmpeg',
        probeOverride: (_) async => const MediaProbeInfo(
          duration: Duration(seconds: 2),
          hasVideo: true,
        ),
        processStarter: (_, args) async {
          final proc = _FakeProcess(outputPath: args.last);
          File(proc.outputPath).writeAsBytesSync([5, 5, 5]);
          proc.exitCodeCompleter.complete(0);
          unawaited(proc.closeStreams());
          return proc;
        },
      );
      await expectLater(
        normalFfmpeg.transcode(
          TranscodeSpec(
            taskId: 'dirTarget',
            input: inputA.path,
            output: emptyDirTarget.path,
            audioBitrate: 64000,
            videoBitrate: 200000,
          ),
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(FileSystemEntity.isDirectorySync(emptyDirTarget.path), isTrue);
      expect(emptyDirTarget.listSync(), isEmpty);
      expect(listStagingFiles(), isEmpty);
    });

    test('stdout 报错不当成 EOF：任务 B 直到 A 的 stdout 真正关闭后才启动', () async {
      final startedProcs = <_FakeProcess>[];
      final startA = Completer<void>();
      final startB = Completer<void>();
      var launches = 0;

      final ffmpeg = FfmpegProcessTranscoder.forTest(
        ffmpegPath: 'fake-ffmpeg',
        probeOverride: (_) async => const MediaProbeInfo(
          duration: Duration(seconds: 2),
          hasVideo: true,
        ),
        processStarter: (_, args) async {
          final idx = launches++;
          final proc = _FakeProcess(outputPath: args.last);
          startedProcs.add(proc);
          if (idx == 0 && !startA.isCompleted) startA.complete();
          if (idx == 1 && !startB.isCompleted) startB.complete();
          return proc;
        },
      );

      final outA = '${tempDir.path}${Platform.pathSeparator}err_eof_a.mp4';
      final outB = '${tempDir.path}${Platform.pathSeparator}err_eof_b.mp4';

      var aCompleted = false;
      final futureA = ffmpeg
          .transcode(
            TranscodeSpec(
              taskId: 'errA',
              input: inputA.path,
              output: outA,
              audioBitrate: 64000,
              videoBitrate: 200000,
            ),
          )
          .whenComplete(() => aCompleted = true);
      await startA.future;

      final futureB = ffmpeg.transcode(
        TranscodeSpec(
          taskId: 'errB',
          input: inputB.path,
          output: outB,
          audioBitrate: 64000,
          videoBitrate: 200000,
        ),
      );

      // A 先发 stdout error，再完成 exitCode 与 stderr，但保持 stdout 不关闭
      final procA = startedProcs[0];
      File(procA.outputPath).writeAsBytesSync([10, 20]);
      procA.stdoutController.addError(StateError('simulated stdout error'));
      procA.exitCodeCompleter.complete(0);
      await procA.stderrController.close();
      await Future<void>.delayed(const Duration(milliseconds: 20));

      // stdout 尚未真正 onDone：A 未结束且 B 绝未提前启动
      expect(aCompleted, isFalse);
      expect(startB.isCompleted, isFalse);

      // 关闭 A 的 stdout（真实 EOF）后，A 才收尾并推进队列启动 B
      await procA.stdoutController.close();
      expect(await futureA, isTrue);
      expect(File(outA).readAsBytesSync(), [10, 20]);

      await startB.future;
      final procB = startedProcs[1];
      File(procB.outputPath).writeAsBytesSync([30, 40]);
      procB.exitCodeCompleter.complete(0);
      await procB.closeStreams();
      expect(await futureB, isTrue);
      expect(File(outB).readAsBytesSync(), [30, 40]);
      expect(listStagingFiles(), isEmpty);
    });
  });

  group('compressMediaToFit 唯一输出路径与并发隔离', () {
    late Directory tempDir;
    late File inputA;
    late File inputB;

    setUp(() async {
      tempDir = await Directory.systemTemp.createTemp('transcode-isolation-');
      inputA = File('${tempDir.path}${Platform.pathSeparator}a.mp4')
        ..writeAsBytesSync(List.filled(30000, 7));
      inputB = File('${tempDir.path}${Platform.pathSeparator}b.mp4')
        ..writeAsBytesSync(List.filled(30000, 9));
    });

    tearDown(() async {
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    });

    test('同显式 taskId 与同毫秒并发压缩输出路径带唯一 nonce 不碰撞，BUSY 绝不误删他人产物', () async {
      final transcoder = _TaskAwareMockTranscoder();
      final cancelA = MediaCompressionCancellation(taskId: 'shared_id');
      final cancelB = MediaCompressionCancellation(taskId: 'shared_id');

      final futureA = compressMediaToFit(
        transcoder,
        inputA.path,
        isAudio: false,
        outputDir: tempDir.path,
        maxBytes: 20000,
        cancellation: cancelA,
      );
      await transcoder.waitForNextTranscodeStart();

      final outputA = transcoder.activeOutputPath!;
      expect(outputA, contains('shared_id'));

      // 显式重复同 taskId 触发 BUSY，既不撞文件名，也绝不删除 A 的输出
      final resultB = await compressMediaToFit(
        transcoder,
        inputB.path,
        isAudio: false,
        outputDir: tempDir.path,
        maxBytes: 20000,
        cancellation: cancelB,
      );
      expect(resultB.isOk, isFalse);

      await transcoder.completeActiveTranscode();
      final resultA = await futureA;
      expect(resultA.isOk, isTrue);
      expect(resultA.path, outputA);
      expect(File(outputA).existsSync(), isTrue);

      // 再次用相同 taskId 执行，生成新的唯一 nonce 路径，不覆盖 A 产物
      final futureB2 = compressMediaToFit(
        transcoder,
        inputB.path,
        isAudio: false,
        outputDir: tempDir.path,
        maxBytes: 20000,
        cancellation: cancelB,
      );
      await transcoder.waitForNextTranscodeStart();
      final outputB = transcoder.activeOutputPath!;
      expect(outputB, isNot(outputA));

      await transcoder.completeActiveTranscode();
      final resultB2 = await futureB2;
      expect(resultB2.isOk, isTrue);
      expect(File(outputA).existsSync(), isTrue);
      expect(File(outputB).existsSync(), isTrue);
    });

    test('不同 taskId 并发提交时取消排队中的 B，A 正常完成且产物保留', () async {
      final transcoder = _TaskAwareMockTranscoder();
      final cancelA = MediaCompressionCancellation();
      final cancelB = MediaCompressionCancellation();

      final futureA = compressMediaToFit(
        transcoder,
        inputA.path,
        isAudio: false,
        outputDir: tempDir.path,
        maxBytes: 20000,
        cancellation: cancelA,
      );
      await transcoder.waitForNextTranscodeStart();

      final futureB = compressMediaToFit(
        transcoder,
        inputB.path,
        isAudio: false,
        outputDir: tempDir.path,
        maxBytes: 20000,
        cancellation: cancelB,
      );
      await transcoder.waitForNextQueued();

      await transcoder.cancel(taskId: cancelB.taskId);
      final resultB = await futureB;
      expect(resultB.cancelled, isTrue);

      // A 继续完成
      await transcoder.completeActiveTranscode();
      final resultA = await futureA;
      expect(resultA.isOk, isTrue);
      expect(File(resultA.path!).existsSync(), isTrue);
    });

    testWidgets('B 页面在 probe 期间 dispose 只携带自身 taskId 取消，绝不误杀 A 页面编码任务', (
      tester,
    ) async {
      final transcoder = _TaskAwareMockTranscoder()..activeProgress = 0.55;
      final probeCompleterB = Completer<MediaProbeInfo?>();
      transcoder.pendingProbes[inputB.path] = probeCompleterB;

      final cancelA = MediaCompressionCancellation();
      final cancelB = MediaCompressionCancellation();
      final statusA = ValueNotifier<String>('压缩 A…');
      final statusB = ValueNotifier<String>('准备 B…');
      addTearDown(statusA.dispose);
      addTearDown(statusB.dispose);

      late Future<CompressResult> resultFutureA;
      late Future<CompressResult> resultFutureB;
      await tester.runAsync(() async {
        resultFutureA = compressMediaToFit(
          transcoder,
          inputA.path,
          isAudio: false,
          outputDir: tempDir.path,
          maxBytes: 20000,
          cancellation: cancelA,
        );
        resultFutureB = compressMediaToFit(
          transcoder,
          inputB.path,
          isAudio: false,
          outputDir: tempDir.path,
          maxBytes: 20000,
          cancellation: cancelB,
        );
        await transcoder.waitForNextTranscodeStart();
      });
      expect(transcoder.activeTaskId, cancelA.taskId);

      final showB = ValueNotifier<bool>(true);
      addTearDown(showB.dispose);

      await tester.pumpWidget(
        AppWindow(
          home: FluxScaffold(
            body: Stack(
              children: [
                buildCompressProgressDialogForTest(
                  transcoder: transcoder,
                  cancellation: cancelA,
                  status: statusA,
                  resultFuture: resultFutureA,
                ),
                ValueListenableBuilder<bool>(
                  valueListenable: showB,
                  builder: (_, visible, _) => visible
                      ? buildCompressProgressDialogForTest(
                          transcoder: transcoder,
                          cancellation: cancelB,
                          status: statusB,
                          resultFuture: resultFutureB,
                        )
                      : const SizedBox.shrink(),
                ),
              ],
            ),
          ),
        ),
      );

      // 触发一轮 300ms 进度轮询，两者均须带上各自 taskId
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump();
      expect(transcoder.progressTaskIds, contains(cancelA.taskId));
      expect(transcoder.progressTaskIds, contains(cancelB.taskId));
      expect(await transcoder.progress(taskId: cancelB.taskId), 0.0);
      expect(await transcoder.progress(taskId: cancelA.taskId), 0.55);

      // B 页面在 probe 期间卸载，触发 dispose -> cancel(taskId: cancelB.taskId)
      showB.value = false;
      await tester.pump();

      expect(cancelB.cancelled, isTrue);
      expect(transcoder.cancelTaskIds, [cancelB.taskId]);
      // A 页面编码任务仍活跃未被误杀
      expect(cancelA.cancelled, isFalse);
      expect(transcoder.activeTaskId, cancelA.taskId);
      expect(transcoder.activeTranscodeCompleter?.isCompleted, isFalse);

      // B 的 probe 迟到返回后按 cancelled 结束，不启动转码
      probeCompleterB.complete(
        const MediaProbeInfo(duration: Duration(seconds: 2), hasVideo: true),
      );
      final resultB = await tester.runAsync(() => resultFutureB);
      expect(resultB!.cancelled, isTrue);
      expect(transcoder.startedSpecs.map((s) => s.taskId), [cancelA.taskId]);

      // A 正常完成，且始终未误发 A 的 cancel
      await tester.runAsync(() => transcoder.completeActiveTranscode());
      final resultA = await tester.runAsync(() => resultFutureA);
      await tester.pump();
      expect(resultA!.isOk, isTrue);
      expect(File(resultA.path!).existsSync(), isTrue);
      expect(transcoder.cancelTaskIds, [cancelB.taskId]);
    });

    test('FfmpegProcessTranscoder 单例在无匹配活动任务时安全处理 taskId 查询与取消', () async {
      final ffmpeg = FfmpegProcessTranscoder.instance;
      expect(await ffmpeg.progress(taskId: 'unknown_task'), 0.0);
      await ffmpeg.cancel(taskId: 'unknown_task');
      expect(await ffmpeg.progress(taskId: 'unknown_task'), 0.0);
    });
  });
}
