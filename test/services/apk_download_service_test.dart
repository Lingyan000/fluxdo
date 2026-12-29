import 'dart:async';

import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/providers/apk_update_provider.dart';
import 'package:fluxdo/services/apk_download_service.dart';
import 'package:fluxdo/services/local_notification_service.dart';
import 'package:fluxdo/services/update_service.dart';
import 'package:ota_update/ota_update.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const streamChannel = MethodChannel('sk.fourq.ota_update/stream');
  const methodChannel = MethodChannel('sk.fourq.ota_update/method');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Completer<Map<Object?, Object?>> listening;
  late Completer<void> canceled;
  late List<String> methodCalls;

  Future<void> sendEvent(int code, [String value = '']) async {
    await messenger.handlePlatformMessage(
      streamChannel.name,
      codec.encodeSuccessEnvelope([code.toString(), value]),
      (_) {},
    );
  }

  Future<void> finish() async {
    await messenger.handlePlatformMessage(streamChannel.name, null, (_) {});
  }

  ApkAsset asset() => ApkAsset(
    downloadUrl: 'https://example.com/fluxdo.apk',
    architecture: 'arm64-v8a',
    size: 1024,
    name: 'fluxdo.apk',
  );

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    listening = Completer();
    canceled = Completer();
    methodCalls = [];
    messenger.setMockMethodCallHandler(streamChannel, (call) async {
      if (call.method == 'listen') {
        listening.complete(Map<Object?, Object?>.from(call.arguments as Map));
      } else if (call.method == 'cancel' && !canceled.isCompleted) {
        canceled.complete();
      }
      return null;
    });
    messenger.setMockMethodCallHandler(methodChannel, (call) async {
      methodCalls.add(call.method);
      if (call.method == 'cancel') {
        await sendEvent(9);
        await finish();
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(streamChannel, null);
    messenger.setMockMethodCallHandler(methodChannel, null);
  });

  testWidgets('启用安装会话，系统报告成功前不会把下载结束当作更新完成', (tester) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(navigatorKey: navigatorKey, home: const SizedBox()),
      ),
    );
    await tester.runAsync(() async {
      final events = <ApkDownloadProgress>[];
      final done = Completer<void>();
      final sub = ApkDownloadService()
          .downloadAndInstall(asset())
          .listen(events.add, onDone: done.complete);
      addTearDown(sub.cancel);
      final arguments = await listening.future;
      expect(arguments['usePackageInstaller'], 'true');
      expect(arguments['confirmationNotificationText'], isNotEmpty);
      await sendEvent(0, '100');
      await sendEvent(1);
      expect(
        events.map((e) => e.status),
        isNot(contains(ApkDownloadStatus.completed)),
      );
      await sendEvent(2);
      await finish();
      await done.future;
      expect(events.last.status, ApkDownloadStatus.completed);
      expect(events.last.progress, 100);
    });
  });

  testWidgets('安装失败保留系统错误信息并结束状态流，允许用户重试', (tester) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(navigatorKey: navigatorKey, home: const SizedBox()),
      ),
    );
    await tester.runAsync(() async {
      final result = ApkDownloadService().downloadAndInstall(asset()).toList();
      await listening.future;
      await messenger.handlePlatformMessage(
        streamChannel.name,
        codec.encodeErrorEnvelope(
          code: '4',
          message: 'INSTALL_FAILED_UPDATE_INCOMPATIBLE',
        ),
        (_) {},
      );
      await finish();
      final events = await result;
      expect(events.last.status, ApkDownloadStatus.error);
      expect(events.last.error, contains('INSTALL_FAILED_UPDATE_INCOMPATIBLE'));
      expect(events.last.error, isNot(S.current.download_alreadyInProgress));
    });
  });

  testWidgets('正在执行和安装失败使用不同的状态码', (tester) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(navigatorKey: navigatorKey, home: const SizedBox()),
      ),
    );
    await tester.runAsync(() async {
      final result = ApkDownloadService().downloadAndInstall(asset()).toList();
      await listening.future;
      await messenger.handlePlatformMessage(
        streamChannel.name,
        codec.encodeErrorEnvelope(code: '3', message: 'busy'),
        (_) {},
      );
      await finish();
      expect((await result).last.error, S.current.download_alreadyInProgress);
    });
  });

  testWidgets('取消下载会通知原生停止，取消后不会报告安装完成', (tester) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(navigatorKey: navigatorKey, home: const SizedBox()),
      ),
    );
    await tester.runAsync(() async {
      final service = ApkDownloadService();
      final result = service.downloadAndInstall(asset()).toList();
      await listening.future;
      await service.cancelDownload();
      final events = await result;
      expect(methodCalls, ['cancel']);
      expect(
        events.map((e) => e.status),
        isNot(contains(ApkDownloadStatus.completed)),
      );
    });
  });

  testWidgets('取消 Dart 订阅会释放原生事件通道', (tester) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(navigatorKey: navigatorKey, home: const SizedBox()),
      ),
    );
    await tester.runAsync(() async {
      final sub = OtaUpdate()
          .execute('https://example.com/fluxdo.apk')
          .listen((_) {});
      await listening.future;
      await sub.cancel();
      await canceled.future;
    });
  });

  testWidgets('ApkAsset 自带 sha256 时直接透传给原生且不额外请求校验文件', (tester) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(navigatorKey: navigatorKey, home: const SizedBox()),
      ),
    );
    const digest =
        'cfc1691e2d485435d44526b1c4e3c5fedb0a09f6dfa72f67f972e0d6a01277af';
    var dioCalled = false;
    final dio = Dio()
      ..interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            dioCalled = true;
            handler.reject(
              DioException(requestOptions: options, error: 'unexpected'),
            );
          },
        ),
      );
    final assetWithDigest = ApkAsset(
      downloadUrl: 'https://example.com/v2/fluxdo-arm64-v8a.apk',
      sha256Url: 'https://example.com/v2/fluxdo-arm64-v8a.apk.sha256',
      sha256: digest.toUpperCase(),
      architecture: 'arm64-v8a',
      size: 2048,
      name: 'fluxdo-arm64-v8a.apk',
    );
    await tester.runAsync(() async {
      final result = ApkDownloadService(dio: dio)
          .downloadAndInstall(assetWithDigest, usePackageInstaller: false)
          .toList();
      final arguments = await listening.future;
      expect(dioCalled, isFalse);
      expect(arguments['checksum'], digest);
      expect(arguments['usePackageInstaller'], 'false');
      await sendEvent(2);
      await finish();
      final events = await result;
      expect(events.last.status, ApkDownloadStatus.completed);
    });
  });

  test('ApkAsset 序列化保留 sha256 且同名不同版本拥有不同 identityKey', () {
    final a = ApkAsset(
      downloadUrl: 'https://example.com/v1/fluxdo-arm64-v8a.apk',
      sha256:
          'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
      architecture: 'arm64-v8a',
      size: 100,
      name: 'fluxdo-arm64-v8a.apk',
    );
    final b = ApkAsset(
      downloadUrl: 'https://example.com/v2/fluxdo-arm64-v8a.apk',
      sha256:
          'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb',
      architecture: 'arm64-v8a',
      size: 100,
      name: 'fluxdo-arm64-v8a.apk',
    );
    final roundTrip = ApkAsset.fromJson(a.toJson());
    expect(roundTrip.sha256, a.sha256);
    expect(roundTrip.identityKey, a.identityKey);
    expect(a.identityKey, isNot(b.identityKey));
  });

  testWidgets('ApkUpdateNotifier 并发重复 start 不会重复发起下载，且安装阶段失败后重试自动切换系统安装器', (
    tester,
  ) async {
    await tester.pumpWidget(
      TranslationProvider(
        child: AppWindow(navigatorKey: navigatorKey, home: const SizedBox()),
      ),
    );
    await tester.runAsync(() async {
      final fakeService = _FakeApkDownloadService();
      final fakeNotification = _NoopLocalNotificationService();
      final notifier = ApkUpdateNotifier(
        service: fakeService,
        notification: fakeNotification,
      );
      addTearDown(notifier.dispose);

      final target = ApkAsset(
        downloadUrl: 'https://example.com/v2/fluxdo-arm64-v8a.apk',
        sha256:
            'cfc1691e2d485435d44526b1c4e3c5fedb0a09f6dfa72f67f972e0d6a01277af',
        architecture: 'arm64-v8a',
        size: 4096,
        name: 'fluxdo-arm64-v8a.apk',
      );

      // 连续并发调用两次 start，第二次应直接复用，不能重复触发下载。
      await Future.wait([notifier.start(target), notifier.start(target)]);
      expect(fakeService.startedFlags, [true]);

      // 下载阶段失败：重试仍保留 usePackageInstaller=true。
      fakeService.emit(
        ApkDownloadProgress(
          status: ApkDownloadStatus.downloading,
          progress: 40,
        ),
      );
      fakeService.emit(
        ApkDownloadProgress(status: ApkDownloadStatus.error, error: 'network'),
      );
      await fakeService.closeCurrent();
      await Future<void>.delayed(Duration.zero);

      await notifier.start(target);
      expect(fakeService.startedFlags, [true, true]);

      // 进入安装阶段后失败（如系统拦截 PackageInstaller）：下次重试自动降级为系统安装器。
      fakeService.emit(
        ApkDownloadProgress(
          status: ApkDownloadStatus.downloading,
          progress: 100,
        ),
      );
      fakeService.emit(
        ApkDownloadProgress(
          status: ApkDownloadStatus.installing,
          progress: 100,
        ),
      );
      fakeService.emit(
        ApkDownloadProgress(
          status: ApkDownloadStatus.error,
          error: 'INSTALL_FAILED_ABORTED: User rejected permissions',
        ),
      );
      await fakeService.closeCurrent();
      await Future<void>.delayed(Duration.zero);

      await notifier.start(target);
      expect(fakeService.startedFlags, [true, true, false]);
    });
  });
}

class _FakeApkDownloadService extends ApkDownloadService {
  final List<bool> startedFlags = <bool>[];
  StreamController<ApkDownloadProgress>? _controller;

  @override
  Stream<ApkDownloadProgress> downloadAndInstall(
    ApkAsset asset, {
    bool usePackageInstaller = true,
  }) {
    startedFlags.add(usePackageInstaller);
    final controller = StreamController<ApkDownloadProgress>();
    _controller = controller;
    return controller.stream;
  }

  void emit(ApkDownloadProgress progress) {
    _controller?.add(progress);
  }

  Future<void> closeCurrent() async {
    final c = _controller;
    _controller = null;
    await c?.close();
  }

  @override
  Future<void> cancelDownload() async {
    await closeCurrent();
  }
}

class _NoopLocalNotificationService implements LocalNotificationService {
  @override
  Future<void> showApkProgress({
    required String title,
    String? body,
    int progress = 0,
    bool indeterminate = false,
    int id = apkUpdateNotificationId,
  }) async {}

  @override
  Future<void> showApkComplete({
    required String title,
    required String body,
    int id = apkUpdateNotificationId,
  }) async {}

  @override
  Future<void> cancelNotification(int id) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
