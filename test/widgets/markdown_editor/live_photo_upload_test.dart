import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';
import 'package:fluxdo/utils/url_helper.dart';
import 'package:fluxdo/widgets/markdown_editor/live_photo_upload.dart';
import 'package:fluxdo/widgets/markdown_editor/media_upload_helper.dart';
import 'package:fluxdo/widgets/markdown_editor/uploads/task_controller.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart';
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';

import '../../helpers/discourse_cook_node.dart';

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
}
