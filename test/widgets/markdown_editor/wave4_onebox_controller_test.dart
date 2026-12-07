import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show LinkRun, OneboxNode;
import 'package:fluxdo_render/semantic_editor.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart'
    show
        executeOneboxRequestWithRetry,
        isValidOneboxHtml,
        parseOneboxRetryDelay;
import 'package:fluxdo/services/discourse_cook_service.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/composer_onebox_controller.dart';

Response<T> _fakeResponse<T>(
  int statusCode, {
  T? data,
  Map<String, List<String>>? headers,
}) {
  return Response<T>(
    requestOptions: RequestOptions(path: '/onebox'),
    statusCode: statusCode,
    data: data,
    headers: Headers.fromMap(headers ?? const {}),
  );
}

SemanticNode _linkifyParagraph(
  String url, {
  String prefix = '',
  String suffix = '',
  List<SemanticMark> extraMarks = const [],
}) {
  return SemanticNode(
    'paragraph',
    content: [
      if (prefix.isNotEmpty) SemanticNode('text', text: prefix),
      SemanticNode(
        'text',
        text: url,
        marks: [
          ...extraMarks,
          SemanticMark('link', {'href': url, 'markup': 'linkify'}),
        ],
      ),
      if (suffix.isNotEmpty) SemanticNode('text', text: suffix),
    ],
  );
}

const String _validCardHtml =
    '<aside class="onebox allowlistedgeneric" data-onebox-src="https://example.com/post">'
    '<header class="source"><a href="https://example.com/post">example.com</a></header>'
    '<article class="onebox-body"><h3>Example Post</h3></article>'
    '</aside>';

void main() {
  group('Onebox HTTP 工具：假 200 裸 <a> 过滤与 429 指数退避', () {
    test('isValidOneboxHtml 放行真正卡片并过滤纯裸 <a> 降级响应', () {
      expect(isValidOneboxHtml(_validCardHtml), isTrue);
      expect(
        isValidOneboxHtml('<div class="lazy-video-container"></div>'),
        isTrue,
      );
      expect(
        isValidOneboxHtml('<iframe src="https://example.com/embed"></iframe>'),
        isTrue,
      );
      expect(
        isValidOneboxHtml('<a href="https://a.com"><img src="https://a.com/1.png"></a>'),
        isTrue,
      );

      // 服务端 200 降级裸 <a> 一律拦截
      expect(
        isValidOneboxHtml(
          '<a href="https://a.com" class="onebox" target="_blank">https://a.com</a>',
          url: 'https://a.com',
        ),
        isFalse,
      );
      expect(
        isValidOneboxHtml('<a href="https://a.com">Example</a>'),
        isFalse,
      );
      expect(isValidOneboxHtml('   '), isFalse);
      expect(isValidOneboxHtml('plain text'), isFalse);
    });

    test('parseOneboxRetryDelay 解析 Retry-After / wait_seconds 与上下界钳制', () {
      expect(
        parseOneboxRetryDelay(
          _fakeResponse<String>(429, headers: {'retry-after': ['3']}),
          0,
        ),
        const Duration(seconds: 3),
      );
      expect(
        parseOneboxRetryDelay(
          _fakeResponse<Map<String, dynamic>>(429, data: {'wait_seconds': 1.5}),
          0,
        ),
        const Duration(milliseconds: 1500),
      );
      expect(
        parseOneboxRetryDelay(
          _fakeResponse<String>(429, data: '{"wait_seconds": 99}'),
          0,
        ),
        const Duration(seconds: 10),
        reason: '超大退避必须钳制上限 10s 防卡死',
      );
      expect(
        parseOneboxRetryDelay(
          _fakeResponse<String>(429, headers: {'retry-after': ['0.01']}),
          0,
        ),
        const Duration(milliseconds: 200),
        reason: '极小退避钳制下限 200ms',
      );
      // 缺省指数退避：attempt 0 -> 2s, attempt 1 -> 4s
      expect(
        parseOneboxRetryDelay(_fakeResponse<String>(429), 0),
        const Duration(seconds: 2),
      );
      expect(
        parseOneboxRetryDelay(_fakeResponse<String>(429), 1),
        const Duration(seconds: 4),
      );
    });

    test('executeOneboxRequestWithRetry：429 退避重试成功、耗尽返回 null、404 不重试', () async {
      final sleeps = <Duration>[];
      var calls = 0;
      final res = await executeOneboxRequestWithRetry<String>(
        () async {
          calls++;
          if (calls == 1) {
            return _fakeResponse<String>(429, headers: {'retry-after': ['1']});
          }
          if (calls == 2) {
            return _fakeResponse<String>(429, data: '{"wait_seconds": 2}');
          }
          return _fakeResponse<String>(200, data: _validCardHtml);
        },
        maxRetries: 2,
        sleep: (d) async => sleeps.add(d),
      );
      expect(res?.statusCode, 200);
      expect(calls, 3);
      expect(sleeps, const [Duration(seconds: 1), Duration(seconds: 2)]);

      // 耗尽重试返回 null
      var exhaustedCalls = 0;
      final exhausted = await executeOneboxRequestWithRetry<String>(
        () async {
          exhaustedCalls++;
          return _fakeResponse<String>(429);
        },
        maxRetries: 2,
        sleep: (_) async {},
      );
      expect(exhausted, isNull);
      expect(exhaustedCalls, 3);

      // 404 不重试
      var notFoundCalls = 0;
      final notFound = await executeOneboxRequestWithRetry<String>(
        () async {
          notFoundCalls++;
          return _fakeResponse<String>(404);
        },
        maxRetries: 2,
        sleep: (_) async {},
      );
      expect(notFound, isNull);
      expect(notFoundCalls, 1);
    });
  });

  group('DiscourseCookService：leading_space token 校验与成功 LRU 缓存', () {
    tearDown(() {
      DiscourseCookService().resetOneboxCachesForTest();
    });

    test('isValidEditorToken 放行可选 bool leading_space 并拒绝非法类型', () {
      Map<String, dynamic> baseToken([Map<String, dynamic> extra = const {}]) =>
          {
            'type': 'inline',
            'tag': '',
            'nesting': 0,
            'attrs': null,
            'content': 'https://example.com',
            'markup': '',
            'info': '',
            'children': null,
            'meta': null,
            'map': [0, 1],
            'block': true,
            'hidden': false,
            ...extra,
          };

      expect(DiscourseCookService.isValidEditorToken(baseToken()), isTrue);
      expect(
        DiscourseCookService.isValidEditorToken(
          baseToken({'leading_space': true}),
        ),
        isTrue,
      );
      expect(
        DiscourseCookService.isValidEditorToken(
          baseToken({'leading_space': false}),
        ),
        isTrue,
      );
      expect(
        DiscourseCookService.isValidEditorToken(
          baseToken({'leading_space': 'true'}),
        ),
        isFalse,
      );
    });

    test('fetchOneboxHtml 与 fetchInlineOneboxTitles 仅缓存成功、失败不缓存、refresh 绕过缓存', () async {
      final cook = DiscourseCookService();
      var fullCalls = 0;
      var failFirst = true;
      final inlineBatches = <List<String>>[];

      cook.resetOneboxCachesForTest(
        oneboxPreviewFetcher: (url, {categoryId, topicId, refresh = false}) async {
          fullCalls++;
          if (url.contains('bare')) {
            return '<a href="$url" class="onebox">$url</a>';
          }
          if (failFirst) {
            failFirst = false;
            return null;
          }
          return _validCardHtml;
        },
        inlineOneboxFetcher: (urls, {categoryId, topicId}) async {
          inlineBatches.add(List.of(urls));
          return {
            for (final u in urls)
              if (!u.contains('miss'))
                u: (title: '标题:$u', cssClass: 'inline-ok'),
          };
        },
      );

      // 首次失败不缓存，二次请求可成功
      expect(await cook.fetchOneboxHtml('https://example.com/post'), isNull);
      expect(
        await cook.fetchOneboxHtml('https://example.com/post'),
        _validCardHtml,
      );
      expect(fullCalls, 2);

      // 命中缓存不再发请求
      expect(
        await cook.fetchOneboxHtml('https://example.com/post'),
        _validCardHtml,
      );
      expect(fullCalls, 2);

      // refresh: true 绕过缓存重新请求
      expect(
        await cook.fetchOneboxHtml('https://example.com/post', refresh: true),
        _validCardHtml,
      );
      expect(fullCalls, 3);

      // 假 200 裸 <a> 返回 null 且不缓存
      expect(await cook.fetchOneboxHtml('https://example.com/bare'), isNull);

      // inline 缓存：miss 不缓存，ok 命中缓存只查缺失项
      final firstInline = await cook.fetchInlineOneboxTitles([
        'https://example.com/a',
        'https://example.com/miss',
      ]);
      expect(firstInline.keys, ['https://example.com/a']);
      expect(inlineBatches.length, 1);

      final secondInline = await cook.fetchInlineOneboxTitles([
        'https://example.com/a',
        'https://example.com/miss',
      ]);
      expect(secondInline.keys, ['https://example.com/a']);
      expect(inlineBatches.length, 2);
      expect(inlineBatches[1], ['https://example.com/miss']);

      // LRU 容量驱逐：填满 100 条后再加第 101 条，最老条目被驱逐触发重拉
      var lruCalls = 0;
      cook.resetOneboxCachesForTest(
        oneboxPreviewFetcher: (url, {categoryId, topicId, refresh = false}) async {
          lruCalls++;
          return _validCardHtml;
        },
      );
      for (var i = 0; i < 101; i++) {
        await cook.fetchOneboxHtml('https://example.com/item/$i');
      }
      expect(lruCalls, 101);
      // 最新条目（100）仍命中缓存，不发请求
      await cook.fetchOneboxHtml('https://example.com/item/100');
      expect(lruCalls, 101);
      // 最老条目（0）已被驱逐，重拉 +1
      await cook.fetchOneboxHtml('https://example.com/item/0');
      expect(lruCalls, 102);
    });
  });

  group('ComposerOneboxController 纯判定规则', () {
    test('isTopLevelOneboxUrl 对齐 Discourse 官方口径', () {
      expect(isTopLevelOneboxUrl('https://google.com'), isTrue);
      expect(isTopLevelOneboxUrl('https://google.com/'), isTrue);
      expect(isTopLevelOneboxUrl('https://google.com?'), isTrue);
      expect(isTopLevelOneboxUrl('http://example.org'), isTrue);
      expect(isTopLevelOneboxUrl('https://google.com/search?q=1'), isFalse);
      expect(isTopLevelOneboxUrl('https://linux.do/t/topic/123'), isFalse);
      expect(isTopLevelOneboxUrl('https://example.com?a=1'), isFalse);
      expect(isTopLevelOneboxUrl('mailto:a@b.com'), isTrue);
    });

    test('oneboxKindAtLink / canShowLinkPreview：前导空格抑制、尾随空格暂留与顶级域名规则', () {
      // 1. 独行顶级域名 -> full，可显示加载预览
      final s1 = EditorState(blocks: [
        TextBlock(
          id: 'b0',
          content: EditableTextContent(
            text: 'https://google.com',
            marks: const [
              MarkSpan(
                start: 0,
                end: 18,
                kind: MarkKind.link,
                attr: 'https://google.com',
                isAutoLink: true,
              ),
            ],
          ),
        ),
      ]);
      addTearDown(s1.dispose);
      expect(
        oneboxKindAtLink(s1, blockId: 'b0', start: 0, end: 18),
        ComposerOneboxKind.full,
      );
      expect(
        canShowLinkPreview(
          s1,
          blockId: 'b0',
          start: 0,
          end: 18,
          href: 'https://google.com',
          isAutoOrAngleLink: true,
        ),
        isTrue,
      );
      expect(
        canShowLinkPreview(
          s1,
          blockId: 'b0',
          start: 0,
          end: 18,
          href: 'https://google.com',
          isAutoOrAngleLink: false,
        ),
        isFalse,
        reason: '显式 [文字](url) 永不显示加载预览',
      );

      // 2. 前导空格抑制块级展开：顶级域名降级为 inline 后整体抑制
      final sLead = EditorState(blocks: [
        TextBlock(
          id: 'b0',
          content: EditableTextContent(
            text: ' https://google.com',
            marks: const [
              MarkSpan(
                start: 1,
                end: 19,
                kind: MarkKind.link,
                attr: 'https://google.com',
                isAutoLink: true,
              ),
            ],
          ),
        ),
      ]);
      addTearDown(sLead.dispose);
      expect(
        oneboxKindAtLink(sLead, blockId: 'b0', start: 1, end: 19),
        ComposerOneboxKind.inline,
      );
      expect(
        canShowLinkPreview(
          sLead,
          blockId: 'b0',
          start: 1,
          end: 19,
          href: 'https://google.com',
          isAutoOrAngleLink: true,
        ),
        isFalse,
      );

      // 3. 尾随空格且光标在同块 -> holdTrailingWhitespaceInline 暂留 inline；光标离开 -> full
      final sTrail = EditorState(blocks: [
        TextBlock(
          id: 'b0',
          content: EditableTextContent(
            text: 'https://example.com/a ',
            marks: const [
              MarkSpan(
                start: 0,
                end: 21,
                kind: MarkKind.link,
                attr: 'https://example.com/a',
                isAutoLink: true,
              ),
            ],
          ),
        ),
        TextBlock(id: 'b1', content: EditableTextContent(text: '下一段')),
      ]);
      addTearDown(sTrail.dispose);
      sTrail.updateSelection(
        const EditorSelection.collapsed(
          EditorPosition(blockId: 'b0', offset: 22),
        ),
      );
      expect(
        oneboxKindAtLink(
          sTrail,
          blockId: 'b0',
          start: 0,
          end: 21,
          holdTrailingWhitespaceInline: true,
        ),
        ComposerOneboxKind.inline,
      );
      sTrail.updateSelection(
        const EditorSelection.collapsed(
          EditorPosition(blockId: 'b1', offset: 0),
        ),
      );
      expect(
        oneboxKindAtLink(
          sTrail,
          blockId: 'b0',
          start: 0,
          end: 21,
          holdTrailingWhitespaceInline: true,
        ),
        ComposerOneboxKind.full,
      );
    });
  });

  group('ComposerOneboxController 端到端语义协同', () {
    test('自动展开不入撤销栈且回调 onAutoMutated；尾随空格暂留 inline 离开块后自动升级为块级卡片', () async {
      const url = 'https://example.com/post';
      final session = SemanticEditorSession(
        SemanticNode('doc', content: [
          _linkifyParagraph(url, suffix: ' '),
          SemanticNode('paragraph', content: [SemanticNode('text', text: '下方')]),
        ]),
      );
      addTearDown(session.dispose);
      final editor = session.editor;
      // 光标停在尾随空格后（同块内）-> 暂留 inline 展开为 onebox_inline
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks[0].id, offset: url.length + 1),
        ),
      );

      var autoMutateCount = 0;
      var fullFetches = 0;
      var inlineFetches = 0;
      final controller = ComposerOneboxController(
        debounceDuration: Duration.zero,
        fetchOneboxHtml: (u, {refresh = false, categoryId, topicId}) async {
          fullFetches++;
          return _validCardHtml;
        },
        fetchInlineOneboxTitles: (urls, {categoryId, topicId}) async {
          inlineFetches++;
          return {
            for (final u in urls) u: (title: '文章标题', cssClass: null),
          };
        },
      );
      addTearDown(controller.dispose);

      controller.scheduleScan(
        session: session,
        editor: editor,
        sessionEpoch: 1,
        isSessionLive: () => true,
        onAutoMutated: () => autoMutateCount++,
      );
      await Future<void>.delayed(Duration.zero);

      expect(inlineFetches, 1);
      expect(fullFetches, 0);
      expect(autoMutateCount, greaterThan(0));
      expect(editor.canUndo, isFalse, reason: '自动展开绝不污染撤销栈');
      final inlineAtom =
          (editor.blocks[0] as TextBlock).content.atoms[0] as LinkRun;
      expect(inlineAtom.isOneboxLink, isTrue);
      expect(inlineAtom.href, url);

      // 光标离开该块落到第二段 -> 自动退回 linkify 并升级为块级 OneboxNode
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks[1].id, offset: 1),
        ),
      );
      controller.scheduleScan(
        session: session,
        editor: editor,
        sessionEpoch: 1,
        isSessionLive: () => true,
        onAutoMutated: () => autoMutateCount++,
      );
      await Future<void>.delayed(Duration.zero);

      expect(fullFetches, 1);
      expect(editor.canUndo, isFalse, reason: '自动升级同样不污染撤销栈');
      expect(editor.blocks[0], isA<IslandBlock>());
      expect((editor.blocks[0] as IslandBlock).node, isA<OneboxNode>());
    });

    test('配额超限自动退回多余卡片并保留外层 marks（不入撤销栈）', () async {
      final session = SemanticEditorSession(
        SemanticNode('doc', content: [
          SemanticNode('onebox', attrs: {
            'url': 'https://example.com/1',
            'html': _validCardHtml,
          }),
          SemanticNode('paragraph', content: [
            SemanticNode('text', text: '前 '),
            SemanticNode(
              'onebox_inline',
              attrs: {
                'url': 'https://example.com/2',
                'title': '第二个',
              },
              marks: [SemanticMark('strong')],
            ),
            SemanticNode('text', text: ' 后'),
          ]),
        ]),
      );
      addTearDown(session.dispose);
      final editor = session.editor;
      var autoMutated = 0;

      final controller = ComposerOneboxController(
        maxOneboxesPerPost: 1,
        debounceDuration: Duration.zero,
        fetchOneboxHtml: (_, {refresh = false, categoryId, topicId}) async =>
            null,
        fetchInlineOneboxTitles: (_, {categoryId, topicId}) async => const {},
      );
      addTearDown(controller.dispose);

      controller.scheduleScan(
        session: session,
        editor: editor,
        sessionEpoch: 1,
        isSessionLive: () => true,
        onAutoMutated: () => autoMutated++,
      );
      await Future<void>.delayed(Duration.zero);

      expect(autoMutated, 1);
      expect(editor.canUndo, isFalse);
      // 第 1 个卡片保留，第 2 个行内卡片退回为带外层 strong 的 linkify 裸链
      expect((editor.blocks[0] as IslandBlock).node, isA<OneboxNode>());
      final p = editor.blocks[1] as TextBlock;
      expect(p.content.atoms, isEmpty);
      expect(p.content.text, contains('https://example.com/2'));
      expect(
        p.content.marks.any((m) => m.kind == MarkKind.strong),
        isTrue,
        reason: '超限退回必须保留外层粗体样式',
      );
      expect(
        p.content.marks.any(
          (m) =>
              m.kind == MarkKind.link &&
              m.attr == 'https://example.com/2' &&
              m.isAutoLink == true,
        ),
        isTrue,
      );
    });

    test('forceLoadPreview：失败保原链、清失败缓存 refresh 强拉、移除预览转 <url> 后可再次展开、超限与竞态取消', () async {
      const url = 'https://example.com/post';
      final session = SemanticEditorSession(
        SemanticNode('doc', content: [_linkifyParagraph(url)]),
      );
      addTearDown(session.dispose);
      final editor = session.editor;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks.first.id, offset: 5),
        ),
      );

      var shouldFail = true;
      var lastRefresh = false;
      final controller = ComposerOneboxController(
        maxOneboxesPerPost: 2,
        debounceDuration: Duration.zero,
        fetchOneboxHtml: (u, {refresh = false, categoryId, topicId}) async {
          lastRefresh = refresh;
          if (shouldFail) return null;
          return _validCardHtml;
        },
        fetchInlineOneboxTitles: (_, {categoryId, topicId}) async => const {},
      );
      addTearDown(controller.dispose);

      // 1. 首次手动强拉失败 -> 返 failed，记录失败集合，原链接保持不变
      final failRes = await controller.forceLoadPreview(
        session: session,
        editor: editor,
        sessionEpoch: 1,
        isSessionLive: () => true,
        blockId: editor.blocks.first.id,
        start: 0,
        end: url.length,
        href: url,
      );
      expect(failRes, OneboxLoadResult.failed);
      expect(lastRefresh, isTrue);
      expect(controller.failedFullUrls, contains(url));
      expect(editor.blocks.first, isA<TextBlock>());

      // 2. 服务端恢复后再次手动强拉 -> 绕过失败缓存成功展开并文末补空段（可撤销）
      shouldFail = false;
      final okRes = await controller.forceLoadPreview(
        session: session,
        editor: editor,
        sessionEpoch: 1,
        isSessionLive: () => true,
        blockId: editor.blocks.first.id,
        start: 0,
        end: url.length,
        href: url,
      );
      expect(okRes, OneboxLoadResult.loaded);
      expect(controller.failedFullUrls, isEmpty);
      expect(editor.blocks.first, isA<IslandBlock>());
      expect((editor.blocks.first as IslandBlock).node, isA<OneboxNode>());
      expect(editor.blocks.length, 2, reason: '文末卡片后自动追加空段');
      expect(editor.canUndo, isTrue);

      // 3. 移除预览转为尖括号 <url>（autolink），再次手动强拉成功重新展开闭环
      final demoted = session.demoteOneboxToLink(
        editor.blocks.first.id,
        url: url,
        autolink: true,
        recordHistory: true,
      );
      expect(demoted, isTrue);
      final angleBlock = editor.blocks.first as TextBlock;
      final angleAtom = angleBlock.content.atoms[0] as LinkRun;
      expect(angleAtom.editorAngleLink, isTrue);
      expect(editor.exportMarkdown().trim(), '<$url>');

      final reExpanded = await controller.forceLoadPreview(
        session: session,
        editor: editor,
        sessionEpoch: 1,
        isSessionLive: () => true,
        blockId: angleBlock.id,
        start: 0,
        end: 1,
        href: url,
      );
      expect(reExpanded, OneboxLoadResult.loaded);
      expect((editor.blocks.first as IslandBlock).node, isA<OneboxNode>());

      // 4. 配额为 0 返回 limitReached
      controller.maxOneboxesPerPost = 0;
      final sLimit = SemanticEditorSession(
        SemanticNode('doc', content: [_linkifyParagraph(url)]),
      );
      addTearDown(sLimit.dispose);
      final limitRes = await controller.forceLoadPreview(
        session: sLimit,
        editor: sLimit.editor,
        sessionEpoch: 2,
        isSessionLive: () => true,
        blockId: sLimit.editor.blocks.first.id,
        start: 0,
        end: url.length,
        href: url,
      );
      expect(limitRes, OneboxLoadResult.limitReached);

      // 5. 异步挂起期间 session 失效 -> 返回 cancelled 不污染文档
      final completer = Completer<String?>();
      final raceController = ComposerOneboxController(
        debounceDuration: Duration.zero,
        fetchOneboxHtml: (_, {refresh = false, categoryId, topicId}) =>
            completer.future,
        fetchInlineOneboxTitles: (_, {categoryId, topicId}) async => const {},
      );
      addTearDown(raceController.dispose);
      var live = true;
      final sRace = SemanticEditorSession(
        SemanticNode('doc', content: [_linkifyParagraph(url)]),
      );
      addTearDown(sRace.dispose);
      final pending = raceController.forceLoadPreview(
        session: sRace,
        editor: sRace.editor,
        sessionEpoch: 1,
        isSessionLive: () => live,
        blockId: sRace.editor.blocks.first.id,
        start: 0,
        end: url.length,
        href: url,
      );
      live = false;
      completer.complete(_validCardHtml);
      expect(await pending, OneboxLoadResult.cancelled);
      expect(sRace.editor.blocks.first, isA<TextBlock>());
    });

    test('scheduleScan：前导空格顶级域名不发请求、失败 URL 缓存防并发风暴、resetForSession 清空重试', () async {
      final fullUrls = <String>[];
      final inlineUrls = <String>[];
      final session = SemanticEditorSession(
        SemanticNode('doc', content: [
          _linkifyParagraph('https://google.com', prefix: ' '),
          _linkifyParagraph('https://example.com/fail-me'),
          SemanticNode('paragraph', content: [SemanticNode('text', text: '底')]),
        ]),
      );
      addTearDown(session.dispose);
      final editor = session.editor;
      editor.updateSelection(
        EditorSelection.collapsed(
          EditorPosition(blockId: editor.blocks.last.id, offset: 0),
        ),
      );

      final controller = ComposerOneboxController(
        debounceDuration: Duration.zero,
        fetchOneboxHtml: (u, {refresh = false, categoryId, topicId}) async {
          fullUrls.add(u);
          return '<a href="$u" class="onebox">$u</a>'; // 假 200 裸 <a>
        },
        fetchInlineOneboxTitles: (urls, {categoryId, topicId}) async {
          inlineUrls.addAll(urls);
          return const {};
        },
      );
      addTearDown(controller.dispose);

      controller.scheduleScan(
        session: session,
        editor: editor,
        sessionEpoch: 1,
        isSessionLive: () => true,
      );
      await Future<void>.delayed(Duration.zero);
      // 前导空格顶级域名被彻底抑制（既不走 full 也不走 inline）
      expect(inlineUrls, isEmpty);
      expect(fullUrls, ['https://example.com/fail-me']);
      expect(controller.failedFullUrls, contains('https://example.com/fail-me'));

      // 再次扫描不再重复请求同一失败 URL（防风暴）
      controller.scheduleScan(
        session: session,
        editor: editor,
        sessionEpoch: 1,
        isSessionLive: () => true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(fullUrls, hasLength(1));

      // resetForSession 清空失败集后可重新扫描
      controller.resetForSession();
      expect(controller.failedFullUrls, isEmpty);
      controller.scheduleScan(
        session: session,
        editor: editor,
        sessionEpoch: 2,
        isSessionLive: () => true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(fullUrls, hasLength(2));
    });
  });
}
