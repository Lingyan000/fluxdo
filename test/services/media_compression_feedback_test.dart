import 'dart:async';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/media_transcoder/media_compressor.dart';
import 'package:fluxdo/services/media_transcoder/media_transcoder.dart';
import 'package:fluxdo/widgets/markdown_editor/media_upload_helper.dart';
import 'package:fluxdo/widgets/markdown_editor/voice_recorder_sheet.dart';
import 'package:just_audio/just_audio.dart';
import 'package:record/record.dart';

import '../helpers/app_icon_finder.dart';

class _FakeAudioRecorder implements AudioRecorder {
  _FakeAudioRecorder({
    this.permissionCompleter,
    this.startCompleter,
    this.failStartPredicate,
  });

  final Completer<bool>? permissionCompleter;
  final Completer<void>? startCompleter;
  final bool Function()? failStartPredicate;

  final Completer<void> permissionEntered = Completer<void>();
  final Completer<void> startEntered = Completer<void>();
  final Completer<void> disposedSignal = Completer<void>();

  String? startedPath;
  final List<String> startedPaths = [];
  int stopCalls = 0;
  int disposeCalls = 0;
  int amplitudeStreamCalls = 0;

  @override
  Future<bool> hasPermission({bool request = true}) async {
    if (!permissionEntered.isCompleted) permissionEntered.complete();
    if (permissionCompleter != null) {
      return permissionCompleter!.future;
    }
    return true;
  }

  @override
  Future<void> start(RecordConfig config, {required String path}) async {
    startedPath = path;
    startedPaths.add(path);
    // 模拟原生录音器在磁盘创建临时录音文件
    File(path).writeAsBytesSync(const [1, 2, 3, 4]);
    if (failStartPredicate?.call() == true) {
      throw StateError('simulated recorder start failure');
    }
    if (!startEntered.isCompleted) startEntered.complete();
    if (startCompleter != null) {
      await startCompleter!.future;
    }
  }

  @override
  Future<String?> stop() async {
    stopCalls++;
    return startedPath;
  }

  @override
  Stream<Amplitude> onAmplitudeChanged(Duration interval) {
    amplitudeStreamCalls++;
    return StreamController<Amplitude>(onCancel: () => Future<void>.value())
        .stream;
  }

  @override
  Future<void> dispose() async {
    disposeCalls++;
    if (!disposedSignal.isCompleted) disposedSignal.complete();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PreviewPlayer extends Fake implements AudioPlayer {
  final _states = StreamController<PlayerState>.broadcast();
  String? loaded;
  bool disposed = false;

  @override
  bool playing = false;
  @override
  ProcessingState processingState = ProcessingState.ready;

  @override
  PlayerState get playerState => PlayerState(playing, processingState);

  @override
  Stream<PlayerState> get playerStateStream => _states.stream;

  @override
  Future<Duration?> setFilePath(
    String filePath, {
    Duration? initialPosition,
    bool preload = true,
    dynamic tag,
  }) async {
    loaded = filePath;
    return const Duration(seconds: 1);
  }

  @override
  Future<void> play() async {
    playing = true;
    _states.add(playerState);
  }

  @override
  Future<void> pause() async {
    playing = false;
    _states.add(playerState);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
    await _states.close();
  }
}

class FakeTranscoder extends MediaTranscoder {
  final specs = <TranscodeSpec>[];
  List<int> sizes = [12000, 8000];
  bool invalid = false;
  bool failProbe = false;
  MediaCompressionCancellation? cancelOnProbe;
  bool failHevc = false;
  double? sourceFps;
  int? channels;
  int? sampleRate;
  @override
  Future<MediaProbeInfo?> probe(String path) async {
    if (failProbe) throw StateError("probe failure");
    cancelOnProbe?.cancel();
    return MediaProbeInfo(
      duration: Duration(seconds: invalid && specs.isNotEmpty ? 0 : 2),
      hasVideo: true,
      fps: sourceFps,
      audioChannels: channels,
      audioSampleRate: sampleRate,
      width: 160,
      height: 240,
    );
  }

  @override
  Future<bool> transcode(TranscodeSpec spec) async {
    specs.add(spec);
    if (failHevc && spec.videoCodec == "hevc") throw StateError("unsupported");
    await File(spec.output).writeAsBytes(List.filled(sizes.removeAt(0), 0));
    return true;
  }

  @override
  Future<double> progress({String? taskId}) async => 0;
  @override
  Future<void> cancel({String? taskId}) async {}
}

void main() {
  late Directory dir;
  late File input;
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('media-feedback');
    input = File('${dir.path}/input.mp4');
    await input.writeAsBytes(List.filled(30000, 0));
  });
  tearDown(() => dir.delete(recursive: true));
  test('体积反馈降码率且每次从原片重试，尺寸不放大', () async {
    final transcoder = FakeTranscoder()..sizes = [22000, 16000];
    final result = await compressMediaToFit(
      transcoder,
      input.path,
      isAudio: false,
      outputDir: dir.path,
      maxBytes: 20000,
    );
    expect(result.isOk, true);
    expect(transcoder.specs, hasLength(2));
    expect(
      transcoder.specs.last.videoBitrate!,
      lessThan(transcoder.specs.first.videoBitrate!),
    );
    expect(
      transcoder.specs.every(
        (s) =>
            s.input == input.path &&
            s.maxHeight == 240 &&
            s.fps == null &&
            s.videoCodec == 'h264',
      ),
      true,
    );
  });
  test('源视频低帧率、单声道和低采样率不会被提高', () async {
    final transcoder = FakeTranscoder()
      ..sourceFps = 12
      ..channels = 1
      ..sampleRate = 22050
      ..sizes = [8000];
    await compressMediaToFit(
      transcoder,
      input.path,
      isAudio: false,
      outputDir: dir.path,
      maxBytes: 20000,
    );
    expect(transcoder.specs.single.fps, 12);
    expect(transcoder.specs.single.audioChannels, 1);
    expect(transcoder.specs.single.audioSampleRate, 22050);
  });

  test('体积优先编码失败只回退一次H264', () async {
    final transcoder = FakeTranscoder()
      ..failHevc = true
      ..sizes = [8000];
    final result = await compressMediaToFit(
      transcoder,
      input.path,
      isAudio: false,
      outputDir: dir.path,
      maxBytes: 20000,
      mode: MediaCompressionMode.efficient,
    );
    expect(result.isOk, true);
    expect(transcoder.specs.map((s) => s.videoCodec), ['hevc', 'h264']);
  });

  test('录屏模式降低帧率预算而不升帧', () async {
    final transcoder = FakeTranscoder()
      ..sourceFps = 24
      ..sizes = [8000];
    await compressMediaToFit(
      transcoder,
      input.path,
      isAudio: false,
      outputDir: dir.path,
      maxBytes: 20000,
      mode: MediaCompressionMode.screen,
    );
    expect(transcoder.specs.single.fps, 15);
    expect(transcoder.specs.single.videoCodec, 'h264');
  });

  test('初始探测失败返回错误结果，不悬挂进度框', () async {
    final transcoder = FakeTranscoder()..failProbe = true;
    final result = await compressMediaToFit(
      transcoder,
      input.path,
      isAudio: false,
      outputDir: dir.path,
      maxBytes: 20000,
    );
    expect(result.error, contains('probe failure'));
    expect(transcoder.specs, isEmpty);
  });

  test('探测期间取消不会启动编码或上传', () async {
    final token = MediaCompressionCancellation();
    final transcoder = FakeTranscoder()..cancelOnProbe = token;
    final result = await compressMediaToFit(
      transcoder,
      input.path,
      isAudio: false,
      outputDir: dir.path,
      maxBytes: 20000,
      cancellation: token,
    );
    expect(result.cancelled, true);
    expect(transcoder.specs, isEmpty);
  });

  test('未超限不转码', () async {
    final transcoder = FakeTranscoder();
    final result = await compressMediaToFit(
      transcoder,
      input.path,
      isAudio: false,
      outputDir: dir.path,
      maxBytes: 40000,
    );
    expect(result.path, input.path);
    expect(transcoder.specs, isEmpty);
  });
  test('异常产物不上传', () async {
    final transcoder = FakeTranscoder()..invalid = true;
    final result = await compressMediaToFit(
      transcoder,
      input.path,
      isAudio: false,
      outputDir: dir.path,
      maxBytes: 20000,
    );
    expect(result.isOk, false);
  });
  test('Live 兼容转换在未超限时仍输出 H264，允许比源文件大', () async {
    final transcoder = FakeTranscoder()..sizes = [35000];
    final result = await compressMediaToFit(
      transcoder,
      input.path,
      isAudio: false,
      outputDir: dir.path,
      maxBytes: 40000,
      forceTranscode: true,
    );
    expect(result.isOk, true);
    expect(result.path, isNot(input.path));
    expect(transcoder.specs.single.videoCodec, 'h264');
  });
  test('语音和普通音频使用不同参数', () async {
    for (final voice in [true, false]) {
      final transcoder = FakeTranscoder()..sizes = [8000];
      await compressMediaToFit(
        transcoder,
        input.path,
        isAudio: true,
        voice: voice,
        outputDir: dir.path,
        maxBytes: 20000,
      );
      expect(transcoder.specs.single.audioSampleRate, voice ? 16000 : 44100);
      expect(transcoder.specs.single.audioChannels, voice ? 1 : 2);
    }
  });

  testWidgets('prepareMediaUpload 返回 ownedTempPaths 且幂等释放，压缩期页面失活立即清理临时产物', (
    tester,
  ) async {
    final original = File('${dir.path}${Platform.pathSeparator}origin.mp4')
      ..writeAsBytesSync(List.filled(30000, 1));
    final compressedOk = File(
      '${dir.path}${Platform.pathSeparator}compressed_ok.mp4',
    )..writeAsBytesSync(List.filled(5000, 2));
    final compressedAborted = File(
      '${dir.path}${Platform.pathSeparator}compressed_aborted.mp4',
    )..writeAsBytesSync(List.filled(5000, 3));

    late BuildContext capturedContext;
    await tester.pumpWidget(
      AppWindow(
        home: Builder(
          builder: (context) {
            capturedContext = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    );

    // 1) 正常准备：返回 ownedTempPaths，调用 releaseOwnedFiles 幂等删除派生产物且保留原件
    final prepared = await tester.runAsync(
      () => prepareMediaUploadForTest(
        capturedContext,
        path: original.path,
        name: 'origin.mp4',
        isAudio: false,
        loadMaxBytes: () async => 20000,
        compressMedia: (
          context, {
          required path,
          required isAudio,
          required maxBytes,
          voice = false,
        }) async => compressedOk.path,
      ),
    );
    expect(prepared, isNotNull);
    expect(prepared!.path, compressedOk.path);
    expect(prepared.ownedTempPaths, [compressedOk.path]);
    expect(compressedOk.existsSync(), isTrue);

    await tester.runAsync(() => prepared.releaseOwnedFiles());
    await tester.runAsync(() => prepared.releaseOwnedFiles());
    expect(compressedOk.existsSync(), isFalse);
    expect(original.existsSync(), isTrue);

    // 2) 压缩挂起期间页面卸载（!context.mounted）：恢复后立即清理临时产物并返回 null
    late Completer<String?> compressCompleter;
    late Future<PreparedMediaUpload?> pendingPrepare;
    await tester.runAsync(() async {
      final compressEntered = Completer<void>();
      compressCompleter = Completer<String?>();
      pendingPrepare = prepareMediaUploadForTest(
        capturedContext,
        path: original.path,
        name: 'origin.mp4',
        isAudio: false,
        loadMaxBytes: () async => 20000,
        compressMedia:
            (
              context, {
              required path,
              required isAudio,
              required maxBytes,
              voice = false,
            }) {
              if (!compressEntered.isCompleted) compressEntered.complete();
              return compressCompleter.future;
            },
      );
      await compressEntered.future;
    });

    // 卸载宿主页面
    await tester.pumpWidget(const SizedBox.shrink());
    expect(capturedContext.mounted, isFalse);

    final aborted = await tester.runAsync(() async {
      compressCompleter.complete(compressedAborted.path);
      return pendingPrepare;
    });
    expect(aborted, isNull);
    expect(compressedAborted.existsSync(), isFalse);
    expect(original.existsSync(), isTrue);
  });

  testWidgets(
    'voice_recorder_sheet 在 _start() 挂起期关闭面板后放行，不残留 Timer/订阅/录音与临时文件',
    (tester) async {
      Future<void> pumpUntil(bool Function() condition) async {
        for (var i = 0; i < 100 && !condition(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump();
        }
      }

      // 场景 A：权限检查挂起期间关闭面板，放行后不启动录音、不残留订阅/Timer 且释放 recorder
      final permissionCompleter = Completer<bool>();
      final permRecorder = _FakeAudioRecorder(
        permissionCompleter: permissionCompleter,
      );
      await tester.pumpWidget(
        AppWindow(
          builder: (context, child) => TranslationProvider(child: child!),
          home: FluxScaffold(
            body: buildVoiceRecorderSheetForTest(
              recorderFactory: () => permRecorder,
              tempDirProvider: () async => dir,
            ),
          ),
        ),
      );
      await tester.tap(findAppIcon(AppIcons.microphone));
      await tester.pump();
      expect(permRecorder.permissionEntered.isCompleted, isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      permissionCompleter.complete(true);
      await tester.pump();
      await pumpUntil(() => permRecorder.disposedSignal.isCompleted);
      expect(permRecorder.disposedSignal.isCompleted, isTrue);
      expect(permRecorder.startedPath, isNull);
      expect(permRecorder.amplitudeStreamCalls, 0);
      expect(permRecorder.disposeCalls, 1);

      // 场景 B：recorder.start() 挂起期间关闭面板，放行后立刻 stop + 删除临时文件 + dispose
      final startCompleter = Completer<void>();
      final recorder = _FakeAudioRecorder(startCompleter: startCompleter);

      await tester.pumpWidget(
        AppWindow(
          builder: (context, child) => TranslationProvider(child: child!),
          home: FluxScaffold(
            body: buildVoiceRecorderSheetForTest(
              recorderFactory: () => recorder,
              tempDirProvider: () async => dir,
            ),
          ),
        ),
      );

      await tester.tap(findAppIcon(AppIcons.microphone));
      await tester.pump();
      expect(recorder.startEntered.isCompleted, isTrue);
      expect(recorder.startedPath, isNotNull);
      expect(File(recorder.startedPath!).existsSync(), isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      startCompleter.complete();
      await tester.pump();
      await pumpUntil(() => recorder.disposedSignal.isCompleted);
      await tester.pump(const Duration(seconds: 2));

      expect(recorder.disposedSignal.isCompleted, isTrue);
      expect(recorder.amplitudeStreamCalls, 0);
      expect(recorder.stopCalls, 1);
      expect(recorder.disposeCalls, 1);
      expect(File(recorder.startedPath!).existsSync(), isFalse);
    },
  );

  testWidgets(
    '真实 showInteractionBottomSheet 挂起 start() 点取消与路由 pop：反向退场动画中途放行不建订阅、停录并删文件',
    (tester) async {
      Future<void> pumpUntil(bool Function() condition) async {
        for (var i = 0; i < 100 && !condition(); i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 5)),
          );
          await tester.pump();
        }
      }

      Future<void> runExitAnimationCase({required bool useNavigatorPop}) async {
        final caseDir = dir.createTempSync('exit-case-');
        final startCompleter = Completer<void>();
        final recorder = _FakeAudioRecorder(startCompleter: startCompleter);
        late Future<String?> sheetFuture;
        late BuildContext hostContext;

        await tester.pumpWidget(
          AppWindow(
            builder: (context, child) => TranslationProvider(child: child!),
            home: FluxScaffold(
              body: Builder(
                builder: (context) {
                  hostContext = context;
                  return FluxButton(
                    variant: FluxButtonVariant.plain,
                    onPressed: () {
                      sheetFuture = showInteractionBottomSheet<String>(
                        context: context,
                        builder: (_) => buildVoiceRecorderSheetForTest(
                          recorderFactory: () => recorder,
                          tempDirProvider: () async => caseDir,
                        ),
                      );
                    },
                    child: const Text('OPEN_SHEET'),
                  );
                },
              ),
            ),
          ),
        );

        await tester.tap(find.text('OPEN_SHEET'));
        await tester.pumpAndSettle();

        // 启动录音并挂起在 recorder.start()
        await tester.tap(findAppIcon(AppIcons.microphone));
        await tester.pump();
        expect(recorder.startEntered.isCompleted, isTrue);
        expect(recorder.startedPath, isNotNull);
        expect(File(recorder.startedPath!).existsSync(), isTrue);

        // 触发取消或路由 pop，进入反向退场动画（尚未 dispose）
        if (useNavigatorPop) {
          Navigator.of(hostContext).pop();
        } else {
          await tester.tap(
            find.descendant(
              of: find.byType(FluxSheetHeader),
              matching: find.byType(FluxIconButton),
            ),
          );
        }
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 80));

        // 在反向退场动画中途放行 recorder.start()
        startCompleter.complete();
        await tester.pumpAndSettle();
        await pumpUntil(
          () =>
              recorder.disposedSignal.isCompleted &&
              !File(recorder.startedPath!).existsSync(),
        );

        expect(await sheetFuture, isNull);
        expect(recorder.amplitudeStreamCalls, 0);
        expect(recorder.stopCalls, 1);
        expect(recorder.disposeCalls, 1);
        expect(File(recorder.startedPath!).existsSync(), isFalse);
      }

      await runExitAnimationCase(useNavigatorPop: false);
      await runExitAnimationCase(useNavigatorPop: true);
    },
  );

  testWidgets('首次试听立即显示暂停，重录后打开新录音', (tester) async {
    final recorder = _FakeAudioRecorder();
    final players = <_PreviewPlayer>[];
    final dirs = [dir.createTempSync('a-'), dir.createTempSync('b-')];
    await tester.pumpWidget(
      AppWindow(
        builder: (context, child) => TranslationProvider(child: child!),
        home: FluxScaffold(
          body: buildVoiceRecorderSheetForTest(
            recorderFactory: () => recorder,
            playerFactory: () {
              final player = _PreviewPlayer();
              players.add(player);
              return player;
            },
            tempDirProvider: () async => dirs[players.length],
          ),
        ),
      ),
    );
    Future<void> recordAndPlay() async {
      await tester.tap(findAppIcon(AppIcons.microphone));
      await tester.pump();
      await tester.tap(findAppIcon(AppIcons.stop));
      await tester.pumpAndSettle();
      await tester.tap(find.text('试听'));
      await tester.pumpAndSettle();
      expect(find.text('暂停试听'), findsOneWidget);
      expect(players.last.loaded, recorder.startedPath);
    }

    await recordAndPlay();
    await tester.tap(find.text('暂停试听'));
    await tester.pumpAndSettle();
    expect(find.text('试听'), findsOneWidget);
    await tester.tap(find.text('重录'));
    await tester.pumpAndSettle();
    expect(players.single.disposed, isTrue);
    await recordAndPlay();
    expect(players.length, 2);
    expect(players.first.loaded, isNot(players.last.loaded));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(players.last.disposed, isTrue);
  });

  testWidgets('voice_recorder_sheet 保留录音文件所有权：未发送 dispose 删除文件，点击发送交付后保留文件', (
    tester,
  ) async {
    Future<void> pumpUntil(bool Function() condition) async {
      for (var i = 0; i < 100 && !condition(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
    }

    // 1) 录制完成后未点发送，直接销毁面板：dispose 清理未交付临时录音文件
    final undeliveredDir = dir.createTempSync('undelivered-');
    final undeliveredRecorder = _FakeAudioRecorder();
    await tester.pumpWidget(
      AppWindow(
        builder: (context, child) => TranslationProvider(child: child!),
        home: FluxScaffold(
          body: buildVoiceRecorderSheetForTest(
            recorderFactory: () => undeliveredRecorder,
            tempDirProvider: () async => undeliveredDir,
          ),
        ),
      ),
    );
    await tester.tap(findAppIcon(AppIcons.microphone));
    await tester.pump();
    final undeliveredPath = undeliveredRecorder.startedPath!;
    expect(File(undeliveredPath).existsSync(), isTrue);

    await tester.tap(findAppIcon(AppIcons.stop));
    await tester.pump();
    await pumpUntil(() => find.text('发送').evaluate().isNotEmpty);
    expect(find.text('发送'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await pumpUntil(
      () =>
          undeliveredRecorder.disposedSignal.isCompleted &&
          !File(undeliveredPath).existsSync(),
    );
    expect(File(undeliveredPath).existsSync(), isFalse);

    // 2) 录制完成后点发送交付：返回录音路径且退场 dispose 后文件完好保留
    final deliveredDir = dir.createTempSync('delivered-');
    final deliveredRecorder = _FakeAudioRecorder();
    late Future<String?> sheetFuture;
    await tester.pumpWidget(
      AppWindow(
        builder: (context, child) => TranslationProvider(child: child!),
        home: FluxScaffold(
          body: Builder(
            builder: (context) => FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () {
                sheetFuture = showInteractionBottomSheet<String>(
                  context: context,
                  builder: (_) => buildVoiceRecorderSheetForTest(
                    recorderFactory: () => deliveredRecorder,
                    tempDirProvider: () async => deliveredDir,
                  ),
                );
              },
              child: const Text('OPEN_DELIVER'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('OPEN_DELIVER'));
    await tester.pumpAndSettle();

    await tester.tap(findAppIcon(AppIcons.microphone));
    await tester.pump();
    final deliveredPath = deliveredRecorder.startedPath!;
    await tester.tap(findAppIcon(AppIcons.stop));
    await tester.pump();
    await pumpUntil(() => find.text('发送').evaluate().isNotEmpty);

    await tester.tap(find.text('发送'));
    await tester.pumpAndSettle();
    await pumpUntil(() => deliveredRecorder.disposedSignal.isCompleted);

    expect(await sheetFuture, deliveredPath);
    expect(File(deliveredPath).existsSync(), isTrue);
  });

  testWidgets('recorder.start() 先建档再抛错时清理磁盘残件，面板保持活跃且可重试录音成功', (tester) async {
    Future<void> pumpUntil(bool Function() condition) async {
      for (var i = 0; i < 100 && !condition(); i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }
    }

    var shouldFailStart = true;
    var attemptSeq = 0;
    final retryRecorder = _FakeAudioRecorder(
      failStartPredicate: () => shouldFailStart,
    );

    await tester.pumpWidget(
      AppWindow(
        builder: (context, child) => TranslationProvider(child: child!),
        home: FluxScaffold(
          body: buildVoiceRecorderSheetForTest(
            recorderFactory: () => retryRecorder,
            tempDirProvider: () async =>
                dir.createTempSync('retry-${attemptSeq++}-'),
          ),
        ),
      ),
    );

    // 第一次点击录制：start() 写入字节后抛错，应兜底 stop() 并删除磁盘残件且保持面板活跃
    await tester.tap(findAppIcon(AppIcons.microphone));
    await tester.pump();
    await pumpUntil(
      () =>
          find.textContaining('录音启动失败').evaluate().isNotEmpty &&
          retryRecorder.startedPaths.isNotEmpty &&
          !File(retryRecorder.startedPaths.first).existsSync(),
    );

    final failedPath = retryRecorder.startedPaths.first;
    expect(find.textContaining('录音启动失败'), findsOneWidget);
    expect(File(failedPath).existsSync(), isFalse);
    expect(retryRecorder.stopCalls, 1);
    expect(retryRecorder.amplitudeStreamCalls, 0);
    expect(retryRecorder.disposeCalls, 0);

    // 放行第二次点击录制：重新启动成功并可正常停录
    shouldFailStart = false;
    await tester.tap(findAppIcon(AppIcons.microphone));
    await tester.pump();
    await pumpUntil(() => findAppIcon(AppIcons.stop).evaluate().isNotEmpty);

    expect(retryRecorder.startedPaths, hasLength(2));
    final retryPath = retryRecorder.startedPaths.last;
    expect(File(retryPath).existsSync(), isTrue);

    await tester.tap(findAppIcon(AppIcons.stop));
    await tester.pump();
    await pumpUntil(() => find.text('发送').evaluate().isNotEmpty);
    expect(find.text('发送'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await pumpUntil(
      () =>
          retryRecorder.disposedSignal.isCompleted &&
          !File(retryPath).existsSync(),
    );
    expect(File(retryPath).existsSync(), isFalse);
  });
}
