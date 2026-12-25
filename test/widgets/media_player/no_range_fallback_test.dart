import 'dart:async';
import 'dart:io';

import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:m3e_ui/m3e_ui.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
// 测试替换视频播放器平台后端，验证失败后自动切到本机 Range 代理。
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'package:fluxdo/constants.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/media_compat_service.dart';
import 'package:fluxdo/theme/theme_style.dart';
import 'package:fluxdo/utils/url_helper.dart';
import 'package:fluxdo/widgets/content/audio/discourse_audio_player.dart';
import 'package:fluxdo/widgets/media_player/video/discourse_video_player.dart';
import 'package:fluxdo/widgets/media_player/video/video_player_session.dart';

import '../../helpers/app_icon_finder.dart';

/// 模拟 AVFoundation：拒收远程直连 URL（返回 200 无 Range），接受 127.0.0.1 代理或 file://。
class _AvFoundationSimVideoPlatform extends VideoPlayerPlatform {
  final events = <int, StreamController<VideoEvent>>{};
  final requestedUris = <String>[];
  final requestedHeaders = <Map<String, String>>[];
  int _nextId = 1;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final uri = options.dataSource.uri ?? '';
    requestedUris.add(uri);
    requestedHeaders.add(options.dataSource.httpHeaders);
    final id = _nextId++;
    final controller = StreamController<VideoEvent>();
    events[id] = controller;

    final parsed = Uri.tryParse(uri);
    final isLocalProxyOrFile = parsed != null &&
        (parsed.isScheme('file') || parsed.host == '127.0.0.1');
    if (!isLocalProxyOrFile) {
      controller.addError(
        PlatformException(
          code: 'VideoError',
          message: 'Failed to load video: Operation Stopped (no byte range)',
        ),
      );
    } else {
      controller.add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          size: const Size(1920, 1080),
          duration: const Duration(seconds: 27),
        ),
      );
    }
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => events[playerId]!.stream;

  @override
  Future<void> dispose(int playerId) async {
    await events.remove(playerId)?.close();
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> play(int playerId) async {}

  @override
  Future<void> pause(int playerId) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox(key: ValueKey('fake-video-surface'));
}

/// 模拟 just_audio 的 AVFoundation 后端：拒收远程直连 URL，接受回环代理或本地文件。
class _AvFoundationSimAudioPlatform extends JustAudioPlatform {
  final loadedUris = <String>[];
  final players = <String, _FakeAudioPlayer>{};

  @override
  Future<AudioPlayerPlatform> init(InitRequest request) async {
    final player = _FakeAudioPlayer(request.id, this);
    players[request.id] = player;
    return player;
  }

  @override
  Future<DisposePlayerResponse> disposePlayer(DisposePlayerRequest request) async {
    await players.remove(request.id)?.close();
    return DisposePlayerResponse();
  }

  @override
  Future<DisposeAllPlayersResponse> disposeAllPlayers(
    DisposeAllPlayersRequest request,
  ) async {
    for (final p in players.values.toList()) {
      await p.close();
    }
    players.clear();
    return DisposeAllPlayersResponse();
  }
}

class _FakeAudioPlayer extends AudioPlayerPlatform {
  _FakeAudioPlayer(super.id, this.owner);

  final _AvFoundationSimAudioPlatform owner;
  final _events = StreamController<PlaybackEventMessage>.broadcast();

  @override
  Stream<PlaybackEventMessage> get playbackEventMessageStream => _events.stream;

  String _extractUri(AudioSourceMessage msg) {
    if (msg is UriAudioSourceMessage) return msg.uri;
    if (msg is ConcatenatingAudioSourceMessage && msg.children.isNotEmpty) {
      return _extractUri(msg.children.first);
    }
    return '';
  }

  @override
  Future<LoadResponse> load(LoadRequest request) async {
    final uri = _extractUri(request.audioSourceMessage);
    owner.loadedUris.add(uri);
    final parsed = Uri.tryParse(uri);
    final isLocalProxyOrFile = parsed != null &&
        (parsed.isScheme('file') || parsed.host == '127.0.0.1');
    if (!isLocalProxyOrFile) {
      throw PlatformException(
        code: '-11800',
        message: 'AVFoundation rejected 200 OK without byte-range',
      );
    }
    const duration = Duration(seconds: 42);
    _events.add(
      PlaybackEventMessage(
        processingState: ProcessingStateMessage.ready,
        updateTime: DateTime.now(),
        updatePosition: Duration.zero,
        bufferedPosition: duration,
        duration: duration,
        icyMetadata: null,
        currentIndex: 0,
        androidAudioSessionId: null,
      ),
    );
    return LoadResponse(duration: duration);
  }

  @override
  Future<SetVolumeResponse> setVolume(SetVolumeRequest request) async =>
      SetVolumeResponse();

  @override
  Future<SetSpeedResponse> setSpeed(SetSpeedRequest request) async =>
      SetSpeedResponse();

  @override
  Future<SetLoopModeResponse> setLoopMode(SetLoopModeRequest request) async =>
      SetLoopModeResponse();

  @override
  Future<SetShuffleModeResponse> setShuffleMode(
    SetShuffleModeRequest request,
  ) async =>
      SetShuffleModeResponse();

  @override
  Future<SetAutomaticallyWaitsToMinimizeStallingResponse>
      setAutomaticallyWaitsToMinimizeStalling(
    SetAutomaticallyWaitsToMinimizeStallingRequest request,
  ) async =>
      SetAutomaticallyWaitsToMinimizeStallingResponse();

  @override
  Future<SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse>
      setCanUseNetworkResourcesForLiveStreamingWhilePaused(
    SetCanUseNetworkResourcesForLiveStreamingWhilePausedRequest request,
  ) async =>
      SetCanUseNetworkResourcesForLiveStreamingWhilePausedResponse();

  @override
  Future<SetPreferredPeakBitRateResponse> setPreferredPeakBitRate(
    SetPreferredPeakBitRateRequest request,
  ) async =>
      SetPreferredPeakBitRateResponse();

  @override
  Future<PauseResponse> pause(PauseRequest request) async => PauseResponse();

  Future<void> close() => _events.close();
}

Widget _wrapApp(Widget child) {
  final scheme = ColorScheme.fromSeed(
    seedColor: const Color(0xFF4C8DFF),
    brightness: Brightness.dark,
  );
  return TranslationProvider(
    child: MaterialApp(
      navigatorKey: navigatorKey,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: scheme,
        extensions: [
          const M3eFlags(enabled: false),
          UiShapes.standard,
          UiEmphasis(accent: scheme.primary, selected: scheme.primary),
          ThemeStyle.material,
        ],
      ),
      home: Scaffold(body: Center(child: SizedBox(width: 360, child: child))),
    ),
  );
}

Uint8List _mp4Payload(int length) {
  final out = Uint8List(length);
  const head = [
    0x00, 0x00, 0x00, 0x20, 0x66, 0x74, 0x79, 0x70, // ....ftyp
    0x69, 0x73, 0x6F, 0x6D, // isom
  ];
  out.setRange(0, head.length, head);
  return out;
}

Uint8List _mp3Payload(int length) {
  final out = Uint8List(length);
  const head = [0x49, 0x44, 0x33, 0x04, 0x00]; // ID3v2
  out.setRange(0, head.length, head);
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer upstream;
  late List<String?> upstreamReferers;
  late Directory cacheDir;
  late Dio mockDio;
  late VideoPlayerPlatform originalVideoPlatform;
  late JustAudioPlatform originalAudioPlatform;
  HttpOverrides? originalHttpOverrides;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    originalHttpOverrides = HttpOverrides.current;
    // 允许本测试访问本机 127.0.0.1 mock 源站与回环 Range 代理。
    HttpOverrides.global = null;
    originalVideoPlatform = VideoPlayerPlatform.instance;
    originalAudioPlatform = JustAudioPlatform.instance;

    cacheDir = await Directory.systemTemp.createTemp('player_no_range_test_');
    upstream = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    upstreamReferers = [];
    upstream.listen((req) async {
      upstreamReferers.add(req.headers.value(HttpHeaders.refererHeader));
      final isAudio = req.uri.path.endsWith('.mp3');
      final data = isAudio ? _mp3Payload(24 * 1024) : _mp4Payload(24 * 1024);
      req.response.statusCode = HttpStatus.ok;
      req.response.headers.set(
        HttpHeaders.contentTypeHeader,
        isAudio ? 'audio/mpeg' : 'video/mp4',
      );
      req.response.contentLength = data.length;
      // 分块慢吐，模拟真实网络流并保持本机回环流式 Range 代理活跃。
      req.response.add(data.sublist(0, 1024));
      await req.response.flush();
      for (var i = 1024; i < data.length; i += 2048) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
        try {
          req.response.add(data.sublist(i, (i + 2048).clamp(0, data.length)));
          await req.response.flush();
        } catch (_) {
          break;
        }
      }
      try {
        await req.response.close();
      } catch (_) {}
    });

    mockDio = Dio(
      BaseOptions(validateStatus: (s) => s != null && s >= 200 && s < 400),
    );
    mockDio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) {
          final u = options.uri;
          if (u.host == 'no-range.example.test') {
            options.path = u
                .replace(scheme: 'http', host: '127.0.0.1', port: upstream.port)
                .toString();
          }
          handler.next(options);
        },
      ),
    );

    MediaCompatService.instance.resetForTesting();
    MediaCompatService.debugAvPlatformOverride = true;
    MediaCompatService.debugStreamDioOverride = mockDio;
    MediaCompatService.debugCacheDirOverride = () async => cacheDir;
  });

  tearDown(() async {
    HttpOverrides.global = originalHttpOverrides;
    VideoPlayerPlatform.instance = originalVideoPlatform;
    JustAudioPlatform.instance = originalAudioPlatform;
    MediaCompatService.debugAvPlatformOverride = null;
    MediaCompatService.debugStreamDioOverride = null;
    MediaCompatService.debugCacheDirOverride = null;
    MediaCompatService.instance.resetForTesting();
    mockDio.close(force: true);
    await upstream.close(force: true);
    if (await cacheDir.exists()) {
      await cacheDir.delete(recursive: true);
    }
  });

  test('站内视频、站点 CDN、本地文件和 HTTP 视频不附加来源', () {
    UrlHelper.debugSetOverrides(cdnUrl: '//cdn.example.test');
    addTearDown(UrlHelper.debugClearOverrides);
    for (final url in [
      '${AppConstants.baseUrl}/uploads/video.mp4',
      'https://cdn.example.test/video.mp4',
      'file:///cache/video.mp4',
      'http://external.example.test/video.mp4',
    ]) {
      final lease = VideoSessionRegistry.obtain(url).acquireLease();
      addTearDown(lease.release);
      expect(lease.session.controller.httpHeaders, isEmpty, reason: url);
    }
  });

  testWidgets('DiscourseVideoPlayer falls back to local 206 proxy and cleans up on dispose', (tester) async {
    final fakeVideo = _AvFoundationSimVideoPlatform();
    VideoPlayerPlatform.instance = fakeVideo;

    const url = 'https://no-range.example.test/media/afterglow.mp4?token=test';
    await tester.runAsync(() async {
      await tester.pumpWidget(
        _wrapApp(
          DiscourseVideoPlayer(
            url,
            aspectRatio: 16 / 9,
            errorBuilder: (_, _, e) => Text('ERROR:$e'),
          ),
        ),
      );
      // 等待真实 HttpServer 建连、代理启动与二次初始化完成。
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
        if (find.byKey(const ValueKey('fake-video-surface')).evaluate().isNotEmpty) {
          break;
        }
      }
    });

    expect(find.textContaining('ERROR:'), findsNothing);
    expect(find.byKey(const ValueKey('fake-video-surface')), findsOneWidget);
    expect(fakeVideo.requestedUris, hasLength(2));
    expect(fakeVideo.requestedUris[0], url);
    const referer = '${AppConstants.baseUrl}/';
    expect(fakeVideo.requestedHeaders.first, {'Referer': referer});
    expect(upstreamReferers, [referer]);
    expect(fakeVideo.requestedHeaders.last, isEmpty);
    final proxyUri = Uri.parse(fakeVideo.requestedUris[1]);
    expect(proxyUri.host, '127.0.0.1');

    // 卸载播放器后，代理端口应随 Session release 一起关闭。
    await tester.runAsync(() async {
      await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final client = HttpClient();
      try {
        await expectLater(
          client.getUrl(proxyUri),
          throwsA(isA<SocketException>()),
        );
      } finally {
        client.close(force: true);
      }
    });
  });

  testWidgets('DiscourseAudioPlayer falls back to local 206 proxy and cleans up on dispose', (tester) async {
    final fakeAudio = _AvFoundationSimAudioPlatform();
    JustAudioPlatform.instance = fakeAudio;

    const url = 'https://no-range.example.test/media/song.mp3';
    await tester.runAsync(() async {
      await tester.pumpWidget(
        _wrapApp(const DiscourseAudioPlayer(url: url)),
      );
      for (var i = 0; i < 40; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
        await tester.pump();
        if (findAppIcon(AppIcons.play).evaluate().isNotEmpty) {
          break;
        }
      }
    });

    expect(findAppIcon(AppIcons.play), findsOneWidget);
    expect(findAppIcon(AppIcons.error), findsNothing);
    expect(fakeAudio.loadedUris, hasLength(2));
    expect(fakeAudio.loadedUris[0], url);
    expect(upstreamReferers, [isNull]);
    final proxyUri = Uri.parse(fakeAudio.loadedUris[1]);
    expect(proxyUri.host, '127.0.0.1');

    await tester.runAsync(() async {
      await tester.pumpWidget(_wrapApp(const SizedBox.shrink()));
      await Future<void>.delayed(const Duration(milliseconds: 80));
      final client = HttpClient();
      try {
        await expectLater(
          client.getUrl(proxyUri),
          throwsA(isA<SocketException>()),
        );
      } finally {
        client.close(force: true);
      }
    });
  });
}
