import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../../helpers/flux_button_finder.dart';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/chat/channel/chat_channel_page.dart';
import 'package:fluxdo/pages/chat/channel/chat_composer_controller.dart';
import 'package:fluxdo/providers/discourse_providers.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/services/live_photo/live_photo_picker.dart';
import 'package:fluxdo/services/local_notification_service.dart'
    show navigatorKey;
import 'package:fluxdo/utils/url_helper.dart';
import 'package:fluxdo/widgets/markdown_editor/image_upload_dialog.dart';
import 'package:fluxdo/widgets/markdown_editor/live_photo_upload.dart';
import 'package:fluxdo/widgets/markdown_editor/markdown_toolbar.dart';
import 'package:fluxdo/widgets/markdown_editor/media_upload_helper.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/task_controller.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_media_upload_coordinator.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/app_icon_finder.dart';
import '../../helpers/discourse_cook_node.dart';

class _TestTempPathProvider extends PathProviderPlatform {
  _TestTempPathProvider(this.path);
  final String path;
  @override
  Future<String?> getTemporaryPath() async => path;
}

final _testPng1x1 = Uint8List.fromList(const <int>[
  0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a,
  0x00, 0x00, 0x00, 0x0d, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1f, 0x15, 0xc4,
  0x89, 0x00, 0x00, 0x00, 0x0a, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9c, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0d, 0x0a, 0x2d, 0xb4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4e, 0x44, 0xae,
  0x42, 0x60, 0x82,
]);

Future<void> _pumpUntilAsync(
  WidgetTester tester,
  Future<bool> Function() condition, {
  int maxSteps = 200,
  String? timeoutMessage,
}) async {
  for (var i = 0; i < maxSteps; i++) {
    final matched = await tester.runAsync(condition);
    if (matched == true) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 10));
  }
  throw StateError(timeoutMessage ?? '等待异步条件超时');
}

Future<File?> _findNewTempFileOnce(
  Directory dir,
  String prefix,
  Set<String> seenPaths,
) async {
  if (!await dir.exists()) return null;
  await for (final entity in dir.list(followLinks: false)) {
    if (entity is! File) continue;
    final name = entity.uri.pathSegments.isEmpty
        ? ''
        : entity.uri.pathSegments.last;
    if (name.startsWith(prefix) &&
        !seenPaths.contains(entity.path) &&
        await entity.length() > 0) {
      seenPaths.add(entity.path);
      return entity;
    }
  }
  return null;
}

Future<File> _pumpUntilNewTempFile(
  WidgetTester tester,
  Directory dir,
  String prefix,
  Set<String> seenPaths,
) async {
  File? found;
  await _pumpUntilAsync(
    tester,
    () async {
      found = await _findNewTempFileOnce(dir, prefix, seenPaths);
      return found != null;
    },
    timeoutMessage: '未在临时目录发现前缀为 $prefix 的新派生文件',
  );
  // 交替推进确保 writeAsBytes 后的微任务（_replaceDerivedPath / setState）落盘。
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump();
  }
  return found!;
}

Future<void> _waitForControllerPhase(
  UploadTaskController controller,
  UploadTaskPhase target,
) async {
  if (controller.tasks.isNotEmpty && controller.tasks.single.phase == target) {
    return;
  }
  final done = Completer<void>();
  void listener() {
    if (controller.tasks.isNotEmpty &&
        controller.tasks.single.phase == target &&
        !done.isCompleted) {
      done.complete();
    }
  }

  controller.addListener(listener);
  try {
    await done.future.timeout(const Duration(seconds: 5));
  } finally {
    controller.removeListener(listener);
  }
}

Uint8List _testJpegWithXmp(String xmp) {
  final data = utf8.encode('http://ns.adobe.com/xap/1.0/\u0000$xmp');
  final size = data.length + 2;
  return Uint8List.fromList([
    0xff,
    0xd8,
    0xff,
    0xe1,
    size >> 8,
    size & 255,
    ...data,
    0xff,
    0xd9,
  ]);
}

class _FakeChatDiscourseService implements DiscourseService {
  _FakeChatDiscourseService(this.onUploadFile);

  final Future<UploadResult> Function(String filePath) onUploadFile;

  @override
  Future<UploadResult> uploadFile(
    String filePath, {
    String uploadType = 'composer',
    String? filenameOverride,
    DioMediaType? contentTypeOverride,
    CancelToken? cancelToken,
    UploadProgressCallback? onProgress,
  }) => onUploadFile(filePath);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _MotionUpload extends PreparedMediaUpload {
  _MotionUpload(this.upload)
    : super(
        path: 'motion.mp4',
        name: 'motion.mp4',
        isAudio: false,
        voice: false,
      );
  final UploadExecutor upload;
  @override
  Future<UploadResult> execute(
    CancelToken token,
    UploadProgressCallback progress,
  ) => upload(token, progress);
}

UploadResult result(String name) =>
    UploadResult(shortUrl: 'upload://$name', originalFilename: name);

void main() {
  tearDown(UrlHelper.debugClearOverrides);

  test('配对上传失败后保留已成功封面，取消阻止下一份上传', () async {
    var covers = 0, videos = 0;
    final prepared = PreparedLivePhotoUpload(
      coverPath: 'cover.jpg',
      name: 'live.jpg',
      uploadCover: (_, _) async {
        covers++;
        return UploadResult(
          shortUrl: 'upload://cover.jpg',
          url: '//images.example.test/original/3X/c/cover.jpeg',
          originalFilename: 'cover.jpg',
        );
      },
      motion: _MotionUpload((_, _) async {
        if (++videos == 1) throw StateError('网络失败');
        return result('motion.xz');
      }),
    );
    await expectLater(
      prepared.execute(CancelToken(), (_) {}),
      throwsStateError,
    );
    final uploaded = await prepared.execute(CancelToken(), (_) {});
    expect(covers, 1);
    expect(videos, 2);
    expect(
      prepared.markdown(uploaded),
      contains('poster="https://images.example.test/original/3X/c/cover.jpeg"'),
    );
    expect(
      prepared.markdown(uploaded),
      contains('src="/uploads/short-url/motion.xz"'),
    );

    final token = CancelToken();
    final cancelled = PreparedLivePhotoUpload(
      coverPath: 'cover.jpg',
      name: 'live.jpg',
      uploadCover: (_, _) async {
        token.cancel();
        return result('cover.jpg');
      },
      motion: _MotionUpload((_, _) async {
        fail('取消后不能上传视频');
      }),
    );
    await expectLater(
      cancelled.execute(token, (_) {}),
      throwsA(isA<DioException>()),
    );
  });

  for (final (url, expected) in [
    (
      'https://images.example.test/original/3X/c/cover.jpeg',
      'https://images.example.test/original/3X/c/cover.jpeg',
    ),
    (
      '//images.example.test/original/3X/c/cover.jpeg',
      'https://images.example.test/original/3X/c/cover.jpeg',
    ),
    (
      '/uploads/default/original/3X/c/cover.jpeg',
      'https://cdn.example.test/uploads/default/original/3X/c/cover.jpeg',
    ),
    (
      '/secure-uploads/original/3X/c/cover.jpeg',
      'https://linux.do/secure-uploads/original/3X/c/cover.jpeg',
    ),
  ]) {
    test('Live poster 使用普通图片展示地址：$url', () async {
      UrlHelper.debugSetOverrides(cdnUrl: 'https://cdn.example.test');
      final cover = UploadResult(
        shortUrl: 'upload://cover.jpg',
        url: url,
        originalFilename: 'cover.jpg',
      );
      final prepared = PreparedLivePhotoUpload(
        coverPath: 'cover.jpg',
        name: 'live.jpg',
        uploadCover: (_, _) async => cover,
        motion: _MotionUpload((_, _) async => result('motion.xz')),
      );
      final uploaded = await prepared.execute(CancelToken(), (_) {});
      final cooked = await cookWithNode(prepared.markdown(uploaded));
      final video = ParagraphParser()
          .parse(cooked)
          .whereType<VideoNode>()
          .single;
      expect(video.livePhoto, isTrue);
      expect(video.poster, expected);
      expect(video.src, '/uploads/short-url/motion.xz');
      expect(cooked, isNot(contains('<a ')));
      expect(cooked, isNot(contains('<img ')));
      expect(cover.toMarkdown(), '![cover.jpg](upload://cover.jpg)');
    });
  }

  test('旧上传响应缺少 url 时保留可用短链兜底', () async {
    final prepared = PreparedLivePhotoUpload(
      coverPath: 'cover.jpg',
      name: 'live.jpg',
      uploadCover: (_, _) async => result('cover.jpg'),
      motion: _MotionUpload((_, _) async => result('motion.xz')),
    );
    final uploaded = await prepared.execute(CancelToken(), (_) {});
    expect(
      prepared.markdown(uploaded),
      contains('poster="/uploads/short-url/cover.jpg"'),
    );
  });

  test('HTML 属性转义，不生成隐藏原图链接、重复大图和固定尺寸', () {
    final raw = buildLivePhotoTag(
      poster: 'https://example.test/a?x="&y=1',
      video: 'upload://motion.mp4',
    );
    expect(raw, contains('x=&quot;&amp;y=1'));
    expect(raw, isNot(contains('<a ')));
    expect(raw, isNot(contains('<img')));
    expect(raw, isNot(contains('height=')));
  });

  test('真实 Discourse cook 与富文本编辑往返保留 Live 配对', () async {
    const poster = 'https://images.example.test/original/3X/c/cover.jpeg';
    final raw = buildLivePhotoTag(poster: poster, video: 'upload://motion.mp4');
    final cooked = await cookWithNode(raw);
    final nodes = ParagraphParser().parse(cooked);
    final video = nodes.whereType<VideoNode>().single;
    expect(video.livePhoto, true);
    expect(video.poster, poster);
    expect(video.width, isNull);
    expect(video.height, isNull);
    expect(
      nodes.whereType<ParagraphNode>(),
      isEmpty,
      reason: 'Live 只生成带封面的视频，不额外插入链接或图片',
    );
    final codec = SemanticComposerCodec(
      cook: cookWithNode,
      tokenize: parseWithNode,
    );
    final imported = await codec.import(
      raw,
      guarded: true,
      timeout: const Duration(seconds: 20),
    );
    expect(imported.failure, isNull);
    final projection = SemanticEditorProjection.project(imported.document!);
    expect(
      projection.blocks
          .whereType<IslandBlock>()
          .map((block) => block.node)
          .whereType<VideoNode>()
          .single
          .livePhoto,
      true,
    );
    final session = SemanticEditorSession(imported.document!);
    addTearDown(session.dispose);
    expect(await cookWithNode(codec.export(session.exportTree())), cooked);
    expect(codec.export(session.exportTree()), isNot(contains('查看原图')));
    final text = session.editor.blocks.whereType<TextBlock>().first;
    session.editor.imeReplace(text.id, 0, 0, '说明', caretOffset: 2);
    final edited = await cookWithNode(codec.export(session.exportTree()));
    final editedVideo = ParagraphParser()
        .parse(edited)
        .whereType<VideoNode>()
        .single;
    expect(editedVideo.livePhoto, isTrue);
    expect(editedVideo.poster, poster);
    expect(edited, contains('说明'));
    session.editor.undo();
    expect(await cookWithNode(codec.export(session.exportTree())), cooked);
  });

  test('重新编辑 wrap 属性写法和 xz 短链时仍保留 Live 配对', () async {
    const poster = '/uploads/short-url/pEIU5JqlKDlJHeOCrdJMGFEGDXS.jpeg';
    const motion = '/uploads/short-url/inxR7zDe3oadFia7umasqiZ4kyn.xz';
    const raw =
        '[wrap wrap="live-photo"]\n'
        '<video controls playsinline preload="none" poster="$poster">\n'
        '  <source src="$motion" type="video/mp4">\n'
        '  <a href="$poster">查看原图</a>\n'
        '</video>\n\n'
        '[/wrap]';
    final codec = SemanticComposerCodec(
      cook: cookWithNode,
      tokenize: parseWithNode,
    );
    var current = raw;
    for (var edit = 0; edit < 2; edit++) {
      final imported = await codec.import(current);
      expect(imported.failure, isNull);
      final session = SemanticEditorSession(imported.document!);
      addTearDown(session.dispose);
      final video = session.editor.blocks
          .whereType<IslandBlock>()
          .map((block) => block.node)
          .whereType<VideoNode>()
          .single;
      expect(video.livePhoto, isTrue);
      expect(video.poster, poster);
      expect(video.src, motion);
      final text = session.editor.blocks.whereType<TextBlock>().first;
      session.editor.imeReplace(text.id, 0, 0, '说明', caretOffset: 2);
      current = codec.export(session.exportTree());
      final cooked = await cookWithNode(current);
      final savedVideo = ParagraphParser()
          .parse(cooked)
          .whereType<VideoNode>()
          .single;
      expect(savedVideo.livePhoto, isTrue);
      expect(savedVideo.poster, poster);
      expect(savedVideo.src, motion);
    }
  });

  group('LivePhotoPicker 所有权租约与释放生命周期 (L-P2-10)', () {
    setUp(TestWidgetsFlutterBinding.ensureInitialized);

    tearDown(() {
      LivePhotoPicker.debugResetForTest();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(LivePhotoPicker.channel, null);
    });

    test('普通图片 fromPath 不持有临时所有权，release 与伪造外部路径均绝不误删用户原文件', () async {
      final root = await Directory.systemTemp.createTemp('live_photo_guard_');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final userPhoto = File('${root.path}/user.jpg');
      await userPhoto.writeAsBytes([0xff, 0xd8, 0xff, 0xd9]);

      final picked = await LivePhotoPicker.fromPath(userPhoto.path, 'user.jpg');
      expect(picked.motionPath, isNull);
      expect(picked.hasOwnedTemp, isFalse);

      final lease = PickedPhotoLease(picked);
      await lease.release();
      expect(await userPhoto.exists(), isTrue);

      // 即使外部手动构造指向外部目录的 ownedDirectoryPath，未在专属表登记也绝不删除。
      await LivePhotoPicker.release(
        PickedPhoto(
          path: userPhoto.path,
          name: 'user.jpg',
          ownedDirectoryPath: root.path,
        ),
      );
      expect(await root.exists(), isTrue);
      expect(await userPhoto.exists(), isTrue);
    });

    test('Motion Photo 拆分目录随任务生命周期释放：重试与卡片保留期可读，清除后删专属目录且保留原文件', () async {
      final tempRoot = await Directory.systemTemp.createTemp(
        'live_photo_motion_owned_',
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestTempPathProvider(tempRoot.path);
      addTearDown(() async {
        PathProviderPlatform.instance = previous;
        if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
      });

      final image = _testJpegWithXmp(
        '<rdf:Description GCamera:MicroVideoOffset="24"/>',
      );
      final movie = [
        0,
        0,
        0,
        24,
        ...ascii.encode('ftypisom'),
        ...List.filled(12, 0),
      ];
      final original = File('${tempRoot.path}/origin_motion.jpg');
      await original.writeAsBytes([...image, ...movie]);

      final picked = await LivePhotoPicker.fromPath(
        original.path,
        'origin_motion.jpg',
      );
      expect(picked.hasOwnedTemp, isTrue);
      expect(picked.ownedDirectoryPath, isNotNull);
      final ownedDir = Directory(picked.ownedDirectoryPath!);
      expect(await ownedDir.exists(), isTrue);

      final lease = PickedPhotoLease(picked);
      final controller = UploadTaskController();
      addTearDown(controller.dispose);

      Future<void> waitForPhase(UploadTaskPhase target) async {
        if (controller.tasks.isNotEmpty &&
            controller.tasks.single.phase == target) {
          return;
        }
        final done = Completer<void>();
        void listener() {
          if (controller.tasks.isNotEmpty &&
              controller.tasks.single.phase == target &&
              !done.isCompleted) {
            done.complete();
          }
        }

        controller.addListener(listener);
        try {
          await done.future.timeout(const Duration(seconds: 5));
        } finally {
          controller.removeListener(listener);
        }
      }

      final releaseDone = Completer<void>();
      var attempts = 0;
      final taskId = controller.add(
        UploadTaskRequest(
          path: picked.path,
          name: picked.name,
          isImage: true,
          onDispose: () async {
            await lease.release();
            if (!releaseDone.isCompleted) releaseDone.complete();
          },
          execute: (_, _) async {
            expect(await File(picked.path).exists(), isTrue);
            expect(await File(picked.motionPath!).exists(), isTrue);
            if (++attempts == 1) throw StateError('首次失败');
            return result('motion.jpg');
          },
        ),
      );
      lease.markClaimed();
      await LivePhotoPicker.releaseUnclaimed([lease]);
      await waitForPhase(UploadTaskPhase.failed);
      expect(controller.tasks.single.phase, UploadTaskPhase.failed);
      expect(await ownedDir.exists(), isTrue);

      controller.retry(taskId);
      await waitForPhase(UploadTaskPhase.succeeded);
      expect(controller.tasks.single.phase, UploadTaskPhase.succeeded);
      expect(await ownedDir.exists(), isTrue, reason: '成功卡片清除前缩略图仍可读');

      controller.clearSucceeded();
      await releaseDone.future.timeout(const Duration(seconds: 5));
      expect(await ownedDir.exists(), isFalse);
      expect(await original.exists(), isTrue, reason: '原文件绝不可被误删');
    });

    test('iOS 选图透传 token：未入队项在 finally 释放，已入队项待任务移除且在途退出后释放', () async {
      LivePhotoPicker.debugIsIOSOverride = true;
      final releasedBatches = <List<String>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(LivePhotoPicker.channel, (call) async {
            if (call.method == 'pickImages') {
              return [
                {'path': '/tmp/batch/item0/cover.jpg', 'name': 'a.jpg', 'token': 'tok-1'},
                {'path': '/tmp/batch/item1/cover.jpg', 'name': 'b.jpg', 'token': 'tok-2'},
              ];
            }
            if (call.method == 'releaseItems') {
              releasedBatches.add((call.arguments as List).cast<String>());
              return null;
            }
            return null;
          });

      final picked = await LivePhotoPicker.pickImages();
      expect(picked.map((e) => e.ownershipToken).toList(), ['tok-1', 'tok-2']);

      final leases = [for (final item in picked) PickedPhotoLease(item)];
      final controller = UploadTaskController();
      addTearDown(controller.dispose);
      final inFlight = Completer<UploadResult>();
      final firstReleaseDone = Completer<void>();

      final taskId = controller.add(
        UploadTaskRequest(
          path: leases[0].photo.path,
          name: leases[0].photo.name,
          isImage: true,
          onDispose: () async {
            await leases[0].release();
            if (!firstReleaseDone.isCompleted) firstReleaseDone.complete();
          },
          execute: (_, _) => inFlight.future,
        ),
      );
      leases[0].markClaimed();

      // 选图流程 finally 只释放未入队的 tok-2。
      await LivePhotoPicker.releaseUnclaimed(leases);
      expect(releasedBatches, [
        ['tok-2'],
      ]);

      // 移除在途任务：执行器尚未退出时不释放 tok-1。
      controller.remove(taskId);
      await Future<void>.delayed(Duration.zero);
      expect(releasedBatches, [
        ['tok-2'],
      ]);

      // 在途执行器退出后才释放 tok-1。
      inFlight.completeError(StateError('已取消'));
      await firstReleaseDone.future.timeout(const Duration(seconds: 5));
      expect(releasedBatches, [
        ['tok-2'],
        ['tok-1'],
      ]);
    });

    test('PreparedLivePhotoUpload.dispose 幂等清理新建的转码短片且不删原文件', () async {
      final root = await Directory.systemTemp.createTemp('live_photo_prep_');
      addTearDown(() async {
        if (await root.exists()) await root.delete(recursive: true);
      });
      final cover = File('${root.path}/cover.jpg')..writeAsBytesSync([1]);
      final transcoded = File('${root.path}/transcoded.mp4')
        ..writeAsBytesSync([2]);
      var extraDisposed = 0;

      final prepared = PreparedLivePhotoUpload(
        coverPath: cover.path,
        name: 'live.jpg',
        motion: PreparedMediaUpload(
          path: transcoded.path,
          name: 'live.jpg',
          isAudio: false,
          voice: false,
        ),
        ownedMotionPath: transcoded.path,
        onDispose: () => extraDisposed++,
      );

      await prepared.dispose();
      await prepared.dispose();
      expect(await transcoded.exists(), isFalse);
      expect(await cover.exists(), isTrue);
      expect(extraDisposed, 1);
    });

    test('普通视频压缩产物纳入所有权闭环：未入队即清理，入队后重试期保留、退场后清理且原件完好', () async {
      final root = await Directory.systemTemp.createTemp('media_owned_temp_');
      addTearDown(() async {
        try {
          if (await root.exists()) await root.delete(recursive: true);
        } catch (_) {}
      });
      final userVideo = File('${root.path}/user_video.mp4')
        ..writeAsBytesSync([0, 1, 2, 3]);
      final compressedUnqueued = File('${root.path}/compressed_unqueued.mp4')
        ..writeAsBytesSync([4, 5]);

      // 1. 预处理后未入队提前退出，立即释放派生压缩文件，不伤用户原视频。
      final unqueued = PreparedMediaUpload(
        path: compressedUnqueued.path,
        name: 'user_video.mp4',
        isAudio: false,
        voice: false,
        ownedTempPaths: <String>[compressedUnqueued.path],
      );
      await unqueued.releaseOwnedFiles();
      expect(await compressedUnqueued.exists(), isFalse);
      expect(await userVideo.exists(), isTrue);

      // 2. 入队后失败重试与成功卡片保留期间可读，清除后释放派生文件且原件完好。
      final compressedQueued = File('${root.path}/compressed_queued.mp4')
        ..writeAsBytesSync([6, 7]);
      final queued = PreparedMediaUpload(
        path: compressedQueued.path,
        name: 'user_video.mp4',
        isAudio: false,
        voice: false,
        ownedTempPaths: <String>[compressedQueued.path],
      );
      final controller = UploadTaskController();
      addTearDown(controller.dispose);
      final releaseDone = Completer<void>();
      var attempts = 0;

      final taskId = controller.add(
        UploadTaskRequest(
          path: queued.path,
          name: queued.name,
          onDispose: () async {
            await queued.releaseOwnedFiles();
            if (!releaseDone.isCompleted) releaseDone.complete();
          },
          execute: (_, _) async {
            expect(await compressedQueued.exists(), isTrue);
            if (++attempts == 1) throw StateError('模拟上传失败');
            return result('video.xz');
          },
        ),
      );
      await _waitForControllerPhase(controller, UploadTaskPhase.failed);
      expect(await compressedQueued.exists(), isTrue);

      controller.retry(taskId);
      await _waitForControllerPhase(controller, UploadTaskPhase.succeeded);
      expect(await compressedQueued.exists(), isTrue);

      controller.clearSucceeded();
      await releaseDone.future.timeout(const Duration(seconds: 5));
      expect(await compressedQueued.exists(), isFalse);
      expect(await userVideo.exists(), isTrue);
    });

    test('Live Photo 封面派生图与转码短片经 PreparedLivePhotoUpload 统一收口清理，不删原件', () async {
      final root = await Directory.systemTemp.createTemp('live_cover_owned_');
      addTearDown(() async {
        try {
          if (await root.exists()) await root.delete(recursive: true);
        } catch (_) {}
      });
      final userCover = File('${root.path}/user_cover.jpg')
        ..writeAsBytesSync([1]);
      final derivedCover = File('${root.path}/compressed_cover.jpg')
        ..writeAsBytesSync([2]);
      final originalMotion = File('${root.path}/user_motion.mov')
        ..writeAsBytesSync([3]);
      final transcodedMotion = File('${root.path}/transcoded_motion.mp4')
        ..writeAsBytesSync([4]);

      var extraDisposed = 0;
      final prepared = PreparedLivePhotoUpload(
        coverPath: derivedCover.path,
        name: 'live.jpg',
        ownedTempPaths: <String>[derivedCover.path],
        motion: PreparedMediaUpload(
          path: transcodedMotion.path,
          name: 'live.jpg',
          isAudio: false,
          voice: false,
          ownedTempPaths: <String>[transcodedMotion.path],
        ),
        ownedMotionPath: transcodedMotion.path,
        onDispose: () => extraDisposed++,
      );

      final controller = UploadTaskController();
      addTearDown(controller.dispose);
      final releaseDone = Completer<void>();
      final taskId = controller.add(
        UploadTaskRequest(
          path: prepared.path,
          name: prepared.name,
          isImage: true,
          onDispose: () async {
            await prepared.releaseOwnedFiles();
            if (!releaseDone.isCompleted) releaseDone.complete();
          },
          execute: (_, _) async {
            expect(await derivedCover.exists(), isTrue);
            expect(await transcodedMotion.exists(), isTrue);
            throw StateError('模拟首次失败');
          },
        ),
      );
      await _waitForControllerPhase(controller, UploadTaskPhase.failed);
      expect(await derivedCover.exists(), isTrue);
      expect(await transcodedMotion.exists(), isTrue);

      controller.remove(taskId);
      await releaseDone.future.timeout(const Duration(seconds: 5));
      expect(await derivedCover.exists(), isFalse);
      expect(await transcodedMotion.exists(), isFalse);
      expect(await userCover.exists(), isTrue);
      expect(await originalMotion.exists(), isTrue);
      expect(extraDisposed, 1);
    });

    test('非 iOS Motion Photo 冷启清理陈旧临时目录，同时保护当前活跃租约与用户原文件', () async {
      LivePhotoPicker.debugResetForTest();
      final tempRoot = await Directory.systemTemp.createTemp(
        'live_photo_cold_sweep_',
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestTempPathProvider(tempRoot.path);
      addTearDown(() async {
        PathProviderPlatform.instance = previous;
        try {
          if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
        } catch (_) {}
      });

      final staleNewDir = Directory(
        '${tempRoot.path}/live_photo_motion_exports/motion_photo_stale_old',
      )..createSync(recursive: true);
      File('${staleNewDir.path}/motion.mp4').writeAsBytesSync([1, 2]);
      final staleLegacyDir = Directory('${tempRoot.path}/motion_photo_legacy')
        ..createSync(recursive: true);
      File('${staleLegacyDir.path}/motion.mp4').writeAsBytesSync([3, 4]);
      final unrelatedDir = Directory('${tempRoot.path}/unrelated_cache')
        ..createSync(recursive: true);

      final image = _testJpegWithXmp(
        '<rdf:Description GCamera:MicroVideoOffset="24"/>',
      );
      final movie = [
        0,
        0,
        0,
        24,
        ...ascii.encode('ftypisom'),
        ...List.filled(12, 0),
      ];
      final original = File('${tempRoot.path}/origin_cold.jpg');
      await original.writeAsBytes([...image, ...movie]);

      // 模拟新进程冷启时间晚于旧版遗留目录宽限期（5s）。
      LivePhotoPicker.debugNowProvider = () =>
          DateTime.now().add(const Duration(seconds: 10));

      // 首次拆分自动触发冷启清理：陈旧新/旧版目录删除，无关目录与原图保留，新建活跃目录完好。
      final active = await LivePhotoPicker.fromPath(
        original.path,
        'origin_cold.jpg',
      );
      expect(await staleNewDir.exists(), isFalse);
      expect(await staleLegacyDir.exists(), isFalse);
      expect(await unrelatedDir.exists(), isTrue);
      expect(await original.exists(), isTrue);
      final activeDir = Directory(active.ownedDirectoryPath!);
      expect(await activeDir.exists(), isTrue);

      // 再次触发清理时，仍能清掉其他未登记陈旧目录，且严格保护当前活跃目录。
      final staleExtraDir = Directory(
        '${tempRoot.path}/live_photo_motion_exports/motion_photo_stale_extra',
      )..createSync(recursive: true);
      await LivePhotoPicker.debugRunStaleMotionCleanupForTest();
      expect(await staleExtraDir.exists(), isFalse);
      expect(await activeDir.exists(), isTrue);

      await LivePhotoPicker.release(active);
      expect(await activeDir.exists(), isFalse);
      expect(await original.exists(), isTrue);
    });

    testWidgets('单图确认框编辑后取消删除派生文件；连续编辑并压缩提交移交所有权且不删原图', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues(const {});
      final tempRoot = await tester.runAsync(
        () => Directory.systemTemp.createTemp('image_dialog_owned_'),
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestTempPathProvider(tempRoot!.path);
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PathProviderPlatform.instance = previous;
        try {
          if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
        } catch (_) {}
      });

      final userOrigin = File('${tempRoot.path}/user_origin.png');
      await tester.runAsync(() => userOrigin.writeAsBytes(_testPng1x1));
      final seenDerived = <String>{};

      var dialogDone = false;
      ImageUploadResult? dialogResult;
      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: FluxScaffold(
              body: Builder(
                builder: (ctx) => Column(
                  children: [
                    FluxButton(
                      onPressed: () {
                        dialogDone = false;
                        dialogResult = null;
                        unawaited(
                          showInteractionDialog<ImageUploadResult>(
                            context: ctx,
                            builder: (_) => ImageUploadDialog(
                              imagePath: userOrigin.path,
                              imageName: 'user_origin.png',
                              debugEditImage: (_, _) async => _testPng1x1,
                              debugCompress: (sourcePath, _) async {
                                final out = File(
                                  '${tempRoot.path}/compressed_${DateTime.now().microsecondsSinceEpoch}.png',
                                );
                                await out.writeAsBytes(_testPng1x1);
                                return out.path;
                              },
                            ),
                          ).then((value) {
                            dialogResult = value;
                            dialogDone = true;
                          }),
                        );
                      },
                      child: const Text('open_dialog'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );

      // 场景 A：编辑一次后点击取消，派生文件必须立即清理且原图完好。
      await tester.tap(find.text('open_dialog'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }

      await tester.tap(find.text(S.current.imageUpload_editImage));
      await tester.pump();
      final cancelledEdited = await _pumpUntilNewTempFile(
        tester,
        tempRoot,
        'edited_',
        seenDerived,
      );
      expect(await tester.runAsync(() => cancelledEdited.exists()), isTrue);

      await tester.tap(find.text(S.current.common_cancel));
      await _pumpUntilAsync(
        tester,
        () async => dialogDone,
        timeoutMessage: '取消单图确认框超时',
      );
      await tester.pumpAndSettle();
      expect(dialogResult, isNull);
      await _pumpUntilAsync(
        tester,
        () async => !await cancelledEdited.exists(),
        timeoutMessage: '取消后编辑派生文件未被清理',
      );
      expect(await tester.runAsync(() => cancelledEdited.exists()), isFalse);
      expect(await tester.runAsync(() => userOrigin.exists()), isTrue);

      // 场景 B：连续编辑两次后压缩提交，旧中间产物自动清理，最终压缩图移交结果并可释放。
      await tester.tap(find.text('open_dialog'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }

      await tester.tap(find.text(S.current.imageUpload_editImage));
      await tester.pump();
      final editedFirst = await _pumpUntilNewTempFile(
        tester,
        tempRoot,
        'edited_',
        seenDerived,
      );
      expect(await tester.runAsync(() => editedFirst.exists()), isTrue);

      await tester.tap(find.text(S.current.imageUpload_editImage));
      await tester.pump();
      final editedSecond = await _pumpUntilNewTempFile(
        tester,
        tempRoot,
        'edited_',
        seenDerived,
      );
      await _pumpUntilAsync(
        tester,
        () async => !await editedFirst.exists(),
        timeoutMessage: '第二次编辑后第一次中间产物未被清理',
      );
      expect(await tester.runAsync(() => editedFirst.exists()), isFalse);
      expect(await tester.runAsync(() => editedSecond.exists()), isTrue);

      await tester.tap(find.text(S.current.common_upload));
      await tester.pump();
      await _pumpUntilAsync(
        tester,
        () async => dialogDone,
        timeoutMessage: '提交单图确认框超时',
      );
      await tester.pumpAndSettle();
      final submitted = dialogResult;
      expect(submitted, isNotNull);
      expect(submitted!.path, isNot(userOrigin.path));
      expect(submitted.ownedTempPaths, [submitted.path]);
      await _pumpUntilAsync(
        tester,
        () async => !await editedSecond.exists(),
        timeoutMessage: '压缩提交后旧编辑派生文件未被清理',
      );
      expect(await tester.runAsync(() => editedSecond.exists()), isFalse);
      expect(
        await tester.runAsync(() => File(submitted.path).exists()),
        isTrue,
      );

      await tester.runAsync(() => submitted.releaseOwnedFiles());
      expect(
        await tester.runAsync(() => File(submitted.path).exists()),
        isFalse,
      );
      expect(await tester.runAsync(() => userOrigin.exists()), isTrue);
    });

    testWidgets('多图确认框同名双图删第 0 张并压缩第 1 张后按 sourceIndex 精准匹配租约，绝不串单', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues(const {});
      LivePhotoPicker.debugResetForTest();
      LivePhotoPicker.debugIsIOSOverride = true;

      final tempRoot = await tester.runAsync(
        () => Directory.systemTemp.createTemp('multi_same_name_'),
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestTempPathProvider(tempRoot!.path);
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PathProviderPlatform.instance = previous;
        try {
          if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
        } catch (_) {}
      });

      final dir0 = Directory('${tempRoot.path}/item0')..createSync();
      final dir1 = Directory('${tempRoot.path}/item1')..createSync();
      final img0 = File('${dir0.path}/IMG_0001.png');
      final img1 = File('${dir1.path}/IMG_0001.png');
      await tester.runAsync(() async {
        await img0.writeAsBytes(_testPng1x1);
        await img1.writeAsBytes(_testPng1x1);
      });

      final releasedBatches = <List<String>>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(LivePhotoPicker.channel, (call) async {
            if (call.method == 'pickImages') {
              return [
                {'path': img0.path, 'name': 'IMG_0001.png', 'token': 'tok-0'},
                {'path': img1.path, 'name': 'IMG_0001.png', 'token': 'tok-1'},
              ];
            }
            if (call.method == 'releaseItems') {
              releasedBatches.add((call.arguments as List).cast<String>());
              return null;
            }
            return null;
          });

      final picked = (await tester.runAsync(LivePhotoPicker.pickImages))!;
      final leases = [for (final item in picked) PickedPhotoLease(item)];

      var multiDone = false;
      List<ImageUploadResult>? results;
      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: FluxScaffold(
              body: Builder(
                builder: (ctx) => FluxButton(
                  onPressed: () {
                    multiDone = false;
                    results = null;
                    unawaited(
                      showInteractionDialog<List<ImageUploadResult>>(
                        context: ctx,
                        builder: (_) => MultiImageUploadDialog(
                          imagePaths: leases.map((e) => e.photo.path).toList(),
                          imageNames: leases.map((e) => e.photo.name).toList(),
                          debugCompress: (sourcePath, _) async {
                            final out = File(
                              '${tempRoot.path}/compressed_multi_${DateTime.now().microsecondsSinceEpoch}.png',
                            );
                            await out.writeAsBytes(_testPng1x1);
                            return out.path;
                          },
                        ),
                      ).then((value) {
                        results = value;
                        multiDone = true;
                      }),
                    );
                  },
                  child: const Text('open_multi'),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('open_multi'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }

      // 删除第 0 张同名图，仅保留第 1 张并压缩改路径后提交。
      expect(findAppIcon(AppIcons.close), findsNWidgets(2));
      await tester.tap(findAppIcon(AppIcons.close).first);
      await tester.pumpAndSettle();
      expect(findAppIcon(AppIcons.close), findsOneWidget);

      await tester.tap(
        find.descendant(
          of: find.byType(FluxAlertDialog),
          matching: findFluxButton(FluxButtonVariant.filled),
        ),
      );
      await tester.pump();
      await _pumpUntilAsync(
        tester,
        () async => multiDone,
        timeoutMessage: '提交多图确认框超时',
      );
      await tester.pumpAndSettle();

      expect(results, isNotNull);
      expect(results, hasLength(1));
      final kept = results!.single;
      expect(kept.sourceIndex, 1, reason: '必须精准映射到原索引 1，绝不按同名串到索引 0');
      expect(kept.originalName, 'IMG_0001.png');
      expect(kept.path, isNot(img1.path));
      expect(kept.ownedTempPaths, [kept.path]);

      // 模拟选图消费方按 sourceIndex 认领租约并释放未入队项。
      final matchedLease = leases[kept.sourceIndex];

      await tester.runAsync(() async {
        final controller = UploadTaskController();
        final releaseDone = Completer<void>();
        try {
          final taskId = controller.add(
            UploadTaskRequest(
              path: kept.path,
              name: kept.originalName,
              isImage: true,
              onDispose: () async {
                await matchedLease.release();
                await kept.releaseOwnedFiles();
                if (!releaseDone.isCompleted) releaseDone.complete();
              },
              execute: (_, _) async {
                expect(await File(kept.path).exists(), isTrue);
                throw StateError('模拟首次上传失败');
              },
            ),
          );
          matchedLease.markClaimed();

          await LivePhotoPicker.releaseUnclaimed(leases);
          expect(
            releasedBatches,
            [
              ['tok-0'],
            ],
            reason: '未入队的第 0 张被精准释放，第 1 张 tok-1 不得被误释放',
          );

          await _waitForControllerPhase(controller, UploadTaskPhase.failed);
          expect(await File(kept.path).exists(), isTrue);

          controller.remove(taskId);
          await releaseDone.future.timeout(const Duration(seconds: 5));
          expect(releasedBatches, [
            ['tok-0'],
            ['tok-1'],
          ]);
          expect(await File(kept.path).exists(), isFalse);
          expect(await img0.exists(), isTrue);
          expect(await img1.exists(), isTrue);
        } finally {
          controller.dispose();
        }
      });
    });

    test('非 iOS 两个独立租约持有方共享同一临时根目录互不误删，且准确清扫历史进程残留', () async {
      LivePhotoPicker.debugResetForTest();
      final tempRoot = await Directory.systemTemp.createTemp(
        'live_photo_cross_holder_',
      );
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestTempPathProvider(tempRoot.path);
      addTearDown(() async {
        PathProviderPlatform.instance = previous;
        try {
          if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
        } catch (_) {}
      });

      // 模拟历史已退出进程（不同 PID）遗留的 Motion Photo 临时目录。
      final stalePreviousPid = pid + 9999;
      final staleOtherPidDir = Directory(
        '${tempRoot.path}/live_photo_motion_exports/motion_photo_p${stalePreviousPid}_old_1',
      )..createSync(recursive: true);
      File('${staleOtherPidDir.path}/motion.mp4').writeAsBytesSync([9, 9]);

      final image = _testJpegWithXmp(
        '<rdf:Description GCamera:MicroVideoOffset="24"/>',
      );
      final movie = [
        0,
        0,
        0,
        24,
        ...ascii.encode('ftypisom'),
        ...List.filled(12, 0),
      ];
      final original = File('${tempRoot.path}/origin_shared.jpg');
      await original.writeAsBytes([...image, ...movie]);

      // 持有方 A 创建活跃目录 dirA。
      final pickedA = await LivePhotoPicker.fromPath(
        original.path,
        'origin_shared.jpg',
      );
      final dirA = Directory(pickedA.ownedDirectoryPath!);
      expect(await dirA.exists(), isTrue);
      expect(await staleOtherPidDir.exists(), isFalse);

      // 模拟同 PID 下 A 持有 >10s 后才启动的独立 isolate B：
      // B 拥有空白本地 _ownedMotionDirs，并使用晚于 A 创建时间 15s 的独立时间基准执行清扫。
      final isolateADirs = LivePhotoPicker.debugSwapOwnedMotionDirsForTest(
        <String>{},
      );
      LivePhotoPicker.debugNowProvider = () =>
          DateTime.now().add(const Duration(seconds: 15));
      final staleOtherPidDir2 = Directory(
        '${tempRoot.path}/live_photo_motion_exports/motion_photo_p${stalePreviousPid}_old_2',
      )..createSync(recursive: true);

      final pickedB = await LivePhotoPicker.fromPath(
        original.path,
        'origin_shared.jpg',
      );
      final dirB = Directory(pickedB.ownedDirectoryPath!);

      // 持有方 B 的冷启清扫必须清掉其他进程残留，且即使晚于 A 超过 10s 仍 100% 保护同 PID 下 A 的封面与短片。
      expect(await staleOtherPidDir2.exists(), isFalse);
      expect(await dirA.exists(), isTrue);
      expect(await File(pickedA.path).exists(), isTrue);
      expect(await File(pickedA.path).readAsBytes(), isNotEmpty);
      expect(await File(pickedA.motionPath!).exists(), isTrue);
      expect(await File(pickedA.motionPath!).readAsBytes(), isNotEmpty);
      expect(await dirB.exists(), isTrue);

      // 持有方 B 未登记 dirA，试图释放 pickedA 不得误删 dirA；释放自己的 pickedB 精准删 dirB。
      await LivePhotoPicker.release(pickedA);
      expect(await dirA.exists(), isTrue);
      await LivePhotoPicker.release(pickedB);
      expect(await dirB.exists(), isFalse);
      expect(await dirA.exists(), isTrue);

      // 切回持有方 A 主动释放其租约后，dirA 才精确消失，且用户原图完好。
      LivePhotoPicker.debugSwapOwnedMotionDirsForTest(isolateADirs);
      await LivePhotoPicker.release(pickedA);
      expect(await dirA.exists(), isFalse);
      expect(await original.exists(), isTrue);
    });

    testWidgets('聊天入口单图与多图接管派生文件所有权：覆盖失败重试、发送、移除、销毁与确认后卸载', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(1000, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final tempRoot = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('chat_composer_owned_'),
      ))!;
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        try {
          if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
        } catch (_) {}
      });

      final originSingle = File('${tempRoot.path}/origin_single.png');
      final derivedSingle = File('${tempRoot.path}/derived_single.png');
      final originMulti0 = File('${tempRoot.path}/origin_multi_0.png');
      final derivedMulti0 = File('${tempRoot.path}/derived_multi_0.png');
      final originMulti1 = File('${tempRoot.path}/origin_multi_1.png');
      final derivedMulti1 = File('${tempRoot.path}/derived_multi_1.png');
      final originUnmounted = File('${tempRoot.path}/origin_unmounted.png');
      final derivedUnmounted = File('${tempRoot.path}/derived_unmounted.png');
      await tester.runAsync(() async {
        for (final f in [
          originSingle,
          derivedSingle,
          originMulti0,
          derivedMulti0,
          originMulti1,
          derivedMulti1,
          originUnmounted,
          derivedUnmounted,
        ]) {
          await f.writeAsBytes(_testPng1x1);
        }
      });

      final attemptsByPath = <String, int>{};
      final uploadFileExistedByPath = <String, List<bool>>{};
      final fakeService = _FakeChatDiscourseService((filePath) async {
        uploadFileExistedByPath
            .putIfAbsent(filePath, () => <bool>[])
            .add(File(filePath).existsSync());
        final count = (attemptsByPath[filePath] ?? 0) + 1;
        attemptsByPath[filePath] = count;
        if (filePath == derivedSingle.path && count == 1) {
          throw StateError('模拟聊天单图首次上传失败');
        }
        return UploadResult(
          id: 100 + count + attemptsByPath.length,
          shortUrl: 'upload://chat_$count.png',
          originalFilename: 'chat.png',
        );
      });

      final sentBatches = <List<int>>[];
      final harness = ChatComposerTestHarness();
      final controller = ChatComposerController();
      final focusNode = FocusNode();
      addTearDown(() {
        controller.dispose();
        focusNode.dispose();
      });

      Completer<ImageUploadResult?>? pendingUnmountedConfirm;
      var usePendingUnmountedConfirm = false;

      Widget buildApp() => ProviderScope(
        overrides: [discourseServiceProvider.overrideWithValue(fakeService)],
        child: TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: FluxScaffold(
              body: Align(
                alignment: Alignment.bottomCenter,
                child: buildChatComposerForTest(
                  harness: harness,
                  controller: controller,
                  focusNode: focusNode,
                  onSend: (uploadIds) async {
                    sentBatches.add(uploadIds);
                  },
                  confirmSingleImage: (_, imagePath, imageName) {
                    if (usePendingUnmountedConfirm) {
                      pendingUnmountedConfirm = Completer<ImageUploadResult?>();
                      return pendingUnmountedConfirm!.future;
                    }
                    return Future.value(
                      ImageUploadResult(
                        path: derivedSingle.path,
                        originalName: imageName,
                        ownedTempPaths: <String>[derivedSingle.path],
                      ),
                    );
                  },
                  confirmMultiImages: (_, imagePaths, imageNames) =>
                      Future.value([
                        ImageUploadResult(
                          path: derivedMulti0.path,
                          originalName: imageNames[0],
                          sourceIndex: 0,
                          ownedTempPaths: <String>[derivedMulti0.path],
                        ),
                        ImageUploadResult(
                          path: derivedMulti1.path,
                          originalName: imageNames[1],
                          sourceIndex: 1,
                          ownedTempPaths: <String>[derivedMulti1.path],
                        ),
                      ]),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.pumpWidget(buildApp());
      await tester.pump();

      // 1. 聊天单图：首次失败 -> 重试期派生文件保留 -> 重试成功 -> 发送后自动清理，原图完好。
      var singleConfirmDone = false;
      unawaited(
        harness
            .confirmAndUploadImages([originSingle.path], ['origin_single.png'])
            .whenComplete(() => singleConfirmDone = true),
      );
      await _pumpUntilAsync(
        tester,
        () async =>
            singleConfirmDone &&
            harness.uploads.tasks.length == 1 &&
            harness.uploads.tasks.single.phase == UploadTaskPhase.failed,
        timeoutMessage: '聊天单图未进入失败态',
      );
      expect(await tester.runAsync(() => derivedSingle.exists()), isTrue);

      final singleTaskId = harness.uploads.tasks.single.id;
      harness.uploads.retry(singleTaskId);
      await _pumpUntilAsync(
        tester,
        () async =>
            harness.uploads.tasks.single.phase == UploadTaskPhase.succeeded,
        timeoutMessage: '聊天单图重试未成功',
      );
      expect(await tester.runAsync(() => derivedSingle.exists()), isTrue);

      var sendDone = false;
      unawaited(harness.send().whenComplete(() => sendDone = true));
      await _pumpUntilAsync(
        tester,
        () async => sendDone && !await derivedSingle.exists(),
        timeoutMessage: '发送后聊天单图派生文件未被清理',
      );
      expect(sentBatches, hasLength(1));
      expect(sentBatches.single, hasLength(1));
      expect(await tester.runAsync(() => derivedSingle.exists()), isFalse);
      expect(await tester.runAsync(() => originSingle.exists()), isTrue);

      // 2. 聊天多图：移除第 0 张立即清理第 0 张派生文件；卸载组件触发 dispose 清理第 1 张派生文件。
      var multiConfirmDone = false;
      unawaited(
        harness
            .confirmAndUploadImages(
              [originMulti0.path, originMulti1.path],
              ['origin_multi_0.png', 'origin_multi_1.png'],
            )
            .whenComplete(() => multiConfirmDone = true),
      );
      await _pumpUntilAsync(
        tester,
        () async =>
            multiConfirmDone &&
            harness.uploads.tasks.length == 2 &&
            harness.uploads.tasks.every(
              (t) => t.phase == UploadTaskPhase.succeeded,
            ),
        timeoutMessage: '聊天多图上传未完成',
      );
      expect(await tester.runAsync(() => derivedMulti0.exists()), isTrue);
      expect(await tester.runAsync(() => derivedMulti1.exists()), isTrue);

      final firstMultiTaskId = harness.uploads.tasks.first.id;
      harness.uploads.remove(firstMultiTaskId);
      await _pumpUntilAsync(
        tester,
        () async => !await derivedMulti0.exists(),
        timeoutMessage: '移除多图第 0 项后其派生文件未被清理',
      );
      expect(await tester.runAsync(() => derivedMulti1.exists()), isTrue);

      // 3. 确认弹框挂起期间卸载页面：卸载同时触发多图剩余项 dispose 清理 + 挂起确认返回后 finally 清理。
      usePendingUnmountedConfirm = true;
      var unmountedConfirmDone = false;
      unawaited(
        harness
            .confirmAndUploadImages(
              [originUnmounted.path],
              ['origin_unmounted.png'],
            )
            .whenComplete(() => unmountedConfirmDone = true),
      );
      await tester.pump();
      expect(pendingUnmountedConfirm, isNotNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();

      pendingUnmountedConfirm!.complete(
        ImageUploadResult(
          path: derivedUnmounted.path,
          originalName: 'origin_unmounted.png',
          ownedTempPaths: <String>[derivedUnmounted.path],
        ),
      );
      await _pumpUntilAsync(
        tester,
        () async =>
            unmountedConfirmDone &&
            !await derivedMulti1.exists() &&
            !await derivedUnmounted.exists(),
        timeoutMessage: '卸载组件及确认后卸载派生文件未被清理',
      );
      expect(await tester.runAsync(() => derivedMulti1.exists()), isFalse);
      expect(await tester.runAsync(() => derivedUnmounted.exists()), isFalse);
      expect(await tester.runAsync(() => originMulti0.exists()), isTrue);
      expect(await tester.runAsync(() => originMulti1.exists()), isTrue);
      expect(await tester.runAsync(() => originUnmounted.exists()), isTrue);
      expect(uploadFileExistedByPath[derivedSingle.path], [true, true]);
      expect(uploadFileExistedByPath[derivedMulti0.path], [true]);
      expect(uploadFileExistedByPath[derivedMulti1.path], [true]);
    });

    testWidgets('临时文件写入部分字节后抛错立即清理半成品残件且不删原图', (tester) async {
      tester.view.physicalSize = const Size(1000, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      SharedPreferences.setMockInitialValues(const {});
      final tempRoot = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('partial_write_cleanup_'),
      ))!;
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _TestTempPathProvider(tempRoot.path);
      addTearDown(() async {
        PaintingBinding.instance.imageCache.clear();
        PathProviderPlatform.instance = previous;
        try {
          if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
        } catch (_) {}
      });

      final userOrigin = File('${tempRoot.path}/user_origin.png');
      await tester.runAsync(() => userOrigin.writeAsBytes(_testPng1x1));

      // 场景 A：ImageUploadDialog 编辑写盘先写入部分字节再抛错，半成品立即删除且原图完好。
      String? dialogPartialPath;
      var dialogWriteAttempted = false;
      var dialogPartialExistedBeforeThrow = false;
      final toolbarKey = GlobalKey<MarkdownToolbarState>();
      final textController = TextEditingController();
      addTearDown(textController.dispose);

      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            navigatorKey: navigatorKey,
            home: FluxScaffold(
              body: Column(
                children: [
                  Builder(
                    builder: (ctx) => FluxButton(
                      onPressed: () {
                        unawaited(
                          showInteractionDialog<ImageUploadResult>(
                            context: ctx,
                            builder: (_) => ImageUploadDialog(
                              imagePath: userOrigin.path,
                              imageName: 'user_origin.png',
                              debugEditImage: (_, _) async => _testPng1x1,
                              debugWriteTempFile: (path, bytes) async {
                                dialogPartialPath = path;
                                await File(path).writeAsBytes(bytes.sublist(0, 8));
                                dialogPartialExistedBeforeThrow =
                                    File(path).existsSync();
                                dialogWriteAttempted = true;
                                throw const FileSystemException('模拟磁盘已满');
                              },
                            ),
                          ),
                        );
                      },
                      child: const Text('open_partial_dialog'),
                    ),
                  ),
                  MarkdownToolbar(
                    key: toolbarKey,
                    controller: textController,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      await tester.tap(find.text('open_partial_dialog'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 4; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump();
      }

      await tester.tap(find.text(S.current.imageUpload_editImage));
      await tester.pump();
      await _pumpUntilAsync(
        tester,
        () async =>
            dialogWriteAttempted &&
            dialogPartialPath != null &&
            !await File(dialogPartialPath!).exists(),
        timeoutMessage: '编辑写入部分字节失败后半成品未被清理',
      );
      expect(dialogPartialExistedBeforeThrow, isTrue);
      expect(await tester.runAsync(() => File(dialogPartialPath!).exists()), isFalse);
      expect(await tester.runAsync(() => userOrigin.exists()), isTrue);

      await tester.tap(find.text(S.current.common_cancel));
      await tester.pumpAndSettle();

      // 场景 B：MarkdownToolbar.uploadImageFromBytes 先写入部分字节再抛错，半成品立即清理。
      String? toolbarPartialPath;
      var toolbarUploadDone = false;
      var toolbarPartialExistedBeforeThrow = false;
      unawaited(
        toolbarKey.currentState!
            .uploadImageFromBytes(
              bytes: _testPng1x1,
              fileName: 'pasted.png',
              debugWriteBytes: (file, bytes) async {
                toolbarPartialPath = file.path;
                await file.writeAsBytes(bytes.sublist(0, 8));
                toolbarPartialExistedBeforeThrow = file.existsSync();
                throw const FileSystemException('模拟写入中断');
              },
            )
            .whenComplete(() => toolbarUploadDone = true),
      );
      await _pumpUntilAsync(
        tester,
        () async =>
            toolbarUploadDone &&
            toolbarPartialPath != null &&
            !await File(toolbarPartialPath!).exists(),
        timeoutMessage: '字节上传写入部分字节失败后半成品未被清理',
      );
      expect(toolbarPartialExistedBeforeThrow, isTrue);
      expect(await tester.runAsync(() => File(toolbarPartialPath!).exists()), isFalse);
      expect(await tester.runAsync(() => userOrigin.exists()), isTrue);

      // 场景 C：ComposerMediaUploadCoordinator.uploadPastedImage 写入 8 字节后抛错，
      // 残件立即消失、无新增上传任务且原图完好。
      final richSession = SemanticEditorSession(
        SemanticNode('doc', content: [SemanticNode('paragraph')]),
      );
      addTearDown(richSession.dispose);
      final coordinator = ComposerMediaUploadCoordinator(
        context: () => tester.element(find.byType(FluxScaffold)),
        editor: () => richSession.editor,
        session: () => richSession,
        semanticCodec: () => SemanticComposerCodec(),
        isDocumentReplaced: () => false,
        sessionEpoch: () => 1,
        isSessionLive: (_, _) => true,
        isMounted: () => true,
        onStateChanged: () {},
      );
      addTearDown(coordinator.dispose);

      String? coordinatorPartialPath;
      var coordinatorPasteDone = false;
      var coordinatorPartialExistedBeforeThrow = false;
      unawaited(
        coordinator
            .uploadPastedImage(
              _testPng1x1,
              'png',
              debugWriteBytes: (file, bytes) async {
                coordinatorPartialPath = file.path;
                await file.writeAsBytes(bytes.sublist(0, 8));
                coordinatorPartialExistedBeforeThrow = file.existsSync();
                throw const FileSystemException('模拟富文本粘贴写盘中断');
              },
            )
            .whenComplete(() => coordinatorPasteDone = true),
      );
      await _pumpUntilAsync(
        tester,
        () async =>
            coordinatorPasteDone &&
            coordinatorPartialPath != null &&
            !await File(coordinatorPartialPath!).exists(),
        timeoutMessage: '富文本粘贴写入部分字节失败后半成品未被清理',
      );
      expect(coordinatorPartialExistedBeforeThrow, isTrue);
      expect(
        await tester.runAsync(() => File(coordinatorPartialPath!).exists()),
        isFalse,
      );
      expect(coordinator.uploads.tasks, isEmpty);
      expect(await tester.runAsync(() => userOrigin.exists()), isTrue);
    });
  });
}
