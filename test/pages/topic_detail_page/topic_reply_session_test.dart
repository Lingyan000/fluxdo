import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/draft.dart';
import 'package:fluxdo/models/topic.dart';
import 'package:fluxdo/pages/topic_detail_page/controllers/topic_reply_session.dart';
import 'package:fluxdo/services/discourse/discourse_service.dart';

import '../../helpers/memory_draft_store.dart';

void main() {
  TextEditingValue at(String text, [int? offset]) => TextEditingValue(
    text: text,
    selection: TextSelection.collapsed(offset: offset ?? text.length),
  );

  const quote = '[quote="a, post:2, topic:1"]\nhi\n[/quote]';
  final post = Post.fromJson({'id': 12, 'post_number': 2, 'username': 'a'});

  TopicReplySession createSession({
    Future<Draft?>? remote,
    Future<String> Function(int? postId)? composerWarning,
    Future<ReplyTargetSwitch?> Function(Post?, Post?)? confirmSwitch,
    bool disposeAtTearDown = true,
  }) {
    FlutterSecureStorage.setMockInitialValues({'linux_do_username': 'tester'});
    final mock = InterceptorsWrapper(
      onRequest: (options, handler) async {
        if (options.path == '/composer_messages.json') {
          final body = await composerWarning?.call(
            options.queryParameters['post_id'] as int?,
          );
          handler.resolve(
            Response(
              requestOptions: options,
              data: {
                'composer_messages': [
                  if (body != null) {'body': body, 'extraClass': 'urgent'},
                ],
              },
            ),
          );
          return;
        }
        final draft = await remote;
        handler.resolve(
          Response(
            requestOptions: options,
            data: {
              'draft': draft?.data.toJsonString(),
              'draft_sequence': draft?.sequence ?? 0,
            },
          ),
        );
      },
    );
    final dio = DiscourseService().dio;
    dio.interceptors.insert(0, mock);
    addTearDown(() => dio.interceptors.remove(mock));
    final session = TopicReplySession(
      topicId: 1,
      localStore: MemoryDraftStore(),
      confirmSwitch: confirmSwitch ?? (_, _) async => fail('插入引用不应切换回复对象'),
    );
    if (disposeAtTearDown) addTearDown(session.dispose);
    return session;
  }

  testWidgets('快捷回复更换对象后忽略旧楼层提示，展开编辑器保留关闭状态', (tester) async {
    final previous = Completer<String>();
    final requests = <int?>[];
    final session = createSession(
      composerWarning: (id) async {
        requests.add(id);
        return id == null ? '话题提示' : previous.future;
      },
    );
    await session.open(target: post);
    await tester.pump(const Duration(milliseconds: 10));
    await session.clearTarget();
    await tester.pump(const Duration(milliseconds: 10));
    final message = session.composerMessage!;
    expect(message.value?.preview, '话题提示');
    previous.complete('楼层提示');
    await tester.pump(const Duration(milliseconds: 10));
    expect(message.value?.preview, '话题提示');
    message.dismiss();
    session.insertText('带入完整编辑器');
    final handed = session.prepareHandOff();
    session.finishHandOff();
    expect(handed.composerMessage, same(message));
    expect(handed.composerMessage!.value, isNull);
    expect(requests, [12, null]);
    handed.composerMessage!.dispose();
    await tester.pump(const Duration(milliseconds: 10));
    await handed.released;
  });

  testWidgets('收起话题快捷回复后引用其他楼，完整编辑器保留回复对象和光标两侧的内容', (tester) async {
    final session = createSession();
    await session.open();
    await tester.pump(const Duration(milliseconds: 10));
    session.text.value = at('前文后文', 2);
    session.close();
    final handed = (await session.releaseForFullEditor(
      target: post,
      quote: quote,
    ))!;
    expect(handed.target, isNull);
    expect(handed.complete, isTrue);
    expect(handed.content, '前文\n\n$quote\n\n后文');
    expect(session.draftKey, Draft.topicReplyKey(1));
    await tester.pump(const Duration(milliseconds: 10));
    await handed.released;
  });

  testWidgets('快捷引用立刻可见，楼层草稿稍晚返回时保留正文并且只插入一次', (tester) async {
    final load = Completer<Draft?>();
    final session = createSession(remote: load.future);
    final inserted = session.insertQuote(quote, target: post);
    await tester.pump(const Duration(milliseconds: 10));
    expect(session.active, isTrue);
    expect(session.text.text, '$quote\n\n');
    load.complete(
      const Draft(
        draftKey: 'topic_1_post_2',
        data: DraftData(reply: '全屏留下的草稿', replyToPostNumber: 2),
      ),
    );
    await tester.pump(const Duration(milliseconds: 10));
    await inserted;
    expect(session.target, post);
    expect(session.text.text, '$quote\n\n全屏留下的草稿');
    session.close();
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('完整编辑器清空或发送后，底栏不再续写原楼层', (tester) async {
    final session = createSession();
    await session.releaseForFullEditor(target: post, quote: quote);
    session.resumeFromFullEditor('', Future.value());
    expect(session.resumeTarget, isNull);
    expect(session.hasContent, isFalse);
    expect(session.draftKey, Draft.topicReplyKey(1));
  });

  testWidgets('引用主帖与回复话题共用草稿，引用本身仍指向第一楼', (tester) async {
    final first = Post.fromJson({'id': 11, 'post_number': 1, 'username': 'a'});
    final firstQuote = quote.replaceFirst('post:2', 'post:1');
    final session = createSession();
    final handed = (await session.releaseForFullEditor(
      target: first,
      quote: firstQuote,
    ))!;
    expect(handed.target, isNull);
    expect(handed.content, firstQuote);
    expect(session.draftKey, Draft.topicReplyKey(1));
    session.resumeFromFullEditor('', Future.value());
    await session.insertQuote(firstQuote, target: first);
    expect(session.target, isNull);
    expect(session.text.text, '$firstQuote\n\n');
    await tester.pump(const Duration(milliseconds: 50));
    session.close();
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('全屏删除楼层草稿期间重开同一楼，不读取删除前的快照', (tester) async {
    final session = createSession();
    final store = session.localStore as MemoryDraftStore;
    await store.write(
      accountId: 'tester',
      draftKey: Draft.postReplyKey(1, 2),
      data: const DraftData(reply: '已清空', replyToPostNumber: 2),
      sequence: 1,
    );
    final deleted = Completer<void>();
    await session.releaseForFullEditor(target: post);
    session.resumeFromFullEditor('', deleted.future);
    expect(session.resumeTarget, isNull);
    await session.open(target: post);
    await tester.pump(const Duration(milliseconds: 50));
    expect(session.text.text, isEmpty);
    await store.delete('tester', Draft.postReplyKey(1, 2));
    deleted.complete();
    await tester.pump(const Duration(milliseconds: 50));
    expect(session.text.text, isEmpty);
    session.close();
  });

  testWidgets('全屏保存成功但缺少本地快照，快捷回复认得刚写入的云端版本', (tester) async {
    final session = createSession(
      remote: Future.value(
        const Draft(
          draftKey: 'topic_1',
          data: DraftData(reply: 'A'),
          sequence: 1,
        ),
      ),
    );
    final saved = Completer<void>();
    await session.releaseForFullEditor(target: null);
    session.resumeFromFullEditor('A', saved.future);
    await session.open();
    session.insertText('B');
    saved.complete();
    await tester.pump(const Duration(milliseconds: 50));
    await session.submit((content, target, controller) async {
      expect(content, 'AB');
      expect(controller?.hasConflict, isFalse);
      return false;
    });
    session.close();
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('全屏交接期间另一设备也改过草稿，仍能识别真实冲突', (tester) async {
    final session = createSession(
      remote: Future.value(
        const Draft(
          draftKey: 'topic_1',
          data: DraftData(reply: '另一设备'),
          sequence: 2,
        ),
      ),
    );
    final saved = Completer<void>();
    await session.releaseForFullEditor(target: null);
    session.resumeFromFullEditor('A', saved.future);
    await session.open();
    session.insertText('B');
    await session.localStore.write(
      accountId: 'tester',
      draftKey: 'topic_1',
      data: const DraftData(reply: 'A'),
      sequence: 1,
      synced: true,
    );
    saved.complete();
    await tester.pump(const Duration(milliseconds: 50));
    await session.submit((content, target, controller) async {
      expect(content, 'AB');
      expect(controller?.hasConflict, isTrue);
      return false;
    });
    session.close();
    await tester.pump(const Duration(milliseconds: 50));
  });

  testWidgets('全屏加载期间关闭提及，原稿到达后保留提及末尾的空格', (tester) async {
    final session = createSession(
      remote: Future.value(
        const Draft(
          draftKey: 'topic_1',
          data: DraftData(reply: '原稿'),
        ),
      ),
    );
    final handed = (await session.releaseForFullEditor(
      target: null,
      initialContent: '@a ',
    ))!;
    session.resumeFromFullEditor(handed.content!, null);
    await tester.pump(const Duration(milliseconds: 50));
    expect(session.text.text, '@a 原稿');
  });

  testWidgets('Boost 预填按指定楼层确认切换，提及前缀保留空格', (tester) async {
    var switched = false;
    final session = createSession(
      confirmSwitch: (from, to) async {
        expect(from, isNull);
        expect(to, post);
        switched = true;
        return null;
      },
    );
    await session.open(initialContent: '@a ');
    await tester.pump(const Duration(milliseconds: 30));
    expect(session.text.text, '@a ');
    final cancelled = await session.releaseForFullEditor(
      target: post,
      initialContent: 'Boost 原文\n\n',
    );
    expect(cancelled, isNull);
    expect(switched, isTrue);
    expect(session.active, isTrue);
    expect(session.text.text, '@a ');
    final handed = (await session.releaseForFullEditor(
      target: null,
      initialContent: '待审原文\n',
    ))!;
    expect(session.active, isFalse);
    expect(handed.content, '待审原文\n@a ');
    await tester.pump(const Duration(milliseconds: 30));
    await handed.released;
  });

  testWidgets('直接引用后快速关闭全屏，切回快捷回复时保留抢先输入和晚到的原稿', (tester) async {
    final load = Completer<Draft?>();
    final session = createSession(remote: load.future);
    await session.releaseForFullEditor(target: post, quote: quote);
    session.resumeFromFullEditor('$quote\n\n', null);
    await session.open(target: session.resumeTarget);
    session.insertText('新增');
    load.complete(
      const Draft(
        draftKey: 'topic_1_post_2',
        data: DraftData(reply: '原稿', replyToPostNumber: 2),
      ),
    );
    await tester.pump(const Duration(milliseconds: 10));
    expect(session.target, post);
    expect(session.text.text, '$quote\n\n新增\n\n原稿');
    session.close();
    await tester.pump(const Duration(milliseconds: 10));
  });

  testWidgets('引用后立即展开，草稿仍在读取时把引用作为前缀交接', (tester) async {
    final load = Completer<Draft?>();
    final session = createSession(remote: load.future);
    await session.insertQuote(quote, target: post);
    await tester.pump(const Duration(milliseconds: 10));
    final handed = session.prepareHandOff();
    expect(handed.target, post);
    expect(handed.content, '$quote\n\n');
    expect(handed.complete, isFalse);
    session.finishHandOff();
    session.resumeFromFullEditor('${handed.content}全屏新增', Future.value());
    load.complete(
      const Draft(
        draftKey: 'topic_1_post_2',
        data: DraftData(reply: '原控制器晚到的草稿', replyToPostNumber: 2),
      ),
    );
    await tester.pump(const Duration(milliseconds: 10));
    expect(session.text.text, '$quote\n\n全屏新增');
    expect(session.resumeTarget, post);
  });

  testWidgets('草稿返回前离开话题页，后台仍会合并并保存引用和原稿', (tester) async {
    final load = Completer<Draft?>();
    final session = createSession(
      remote: load.future,
      disposeAtTearDown: false,
    );
    final store = session.localStore as MemoryDraftStore;
    await session.insertQuote(quote, target: post);
    session.insertText('刚刚输入');
    await tester.pump(const Duration(milliseconds: 10));
    session.dispose();
    load.complete(
      const Draft(
        draftKey: 'topic_1_post_2',
        data: DraftData(reply: '原稿', replyToPostNumber: 2),
      ),
    );
    await tester.pump(const Duration(milliseconds: 10));
    expect(store.entry?.data.reply, '$quote\n\n刚刚输入\n\n原稿');
    expect(store.entry?.data.replyToPostNumber, 2);
  });

  testWidgets('全屏尚未保存完成时继续引用保留原楼层，主动切换可取消', (tester) async {
    final other = Post.fromJson({'id': 13, 'post_number': 3, 'username': 'b'});
    var confirmations = 0;
    final session = createSession(
      confirmSwitch: (from, to) async {
        expect(from, post);
        expect(to, other);
        confirmations++;
        return null;
      },
    );
    await session.releaseForFullEditor(target: post);
    final save = Completer<void>();
    session.resumeFromFullEditor('正文', save.future);
    expect(await session.releaseForFullEditor(target: other), isNull);
    expect(session.text.text, '正文');
    final handed = (await session.releaseForFullEditor(
      target: other,
      quote: quote,
    ))!;
    expect(confirmations, 1);
    expect(handed.target, post);
    expect(handed.content, '正文\n\n$quote\n\n');
    expect(handed.complete, isTrue);
    expect(handed.released, same(save.future));
    save.complete();
  });

  test('空编辑器直接插入引用，后留空行，光标在其后', () {
    final v = TopicReplySession.withQuoteInserted(at(''), quote);
    expect(v.text, '$quote\n\n');
    expect(v.selection.baseOffset, v.text.length);
  });

  test('正文末尾插入时与正文隔一个空行', () {
    final v = TopicReplySession.withQuoteInserted(at('我觉得'), quote);
    expect(v.text, '我觉得\n\n$quote\n\n');
  });

  test('已有换行只补足到一个空行', () {
    expect(
      TopicReplySession.withQuoteInserted(at('我觉得\n'), quote).text,
      '我觉得\n\n$quote\n\n',
    );
    expect(
      TopicReplySession.withQuoteInserted(at('我觉得\n\n'), quote).text,
      '我觉得\n\n$quote\n\n',
    );
  });

  test('光标在中间时插在光标处，后文保留', () {
    final v = TopicReplySession.withQuoteInserted(at('前文后文', 2), quote);
    expect(v.text, '前文\n\n$quote\n\n后文');
    expect(v.selection.baseOffset, '前文\n\n$quote\n\n'.length);
  });

  test('引用自身多余的尾部空白被收掉', () {
    final v = TopicReplySession.withQuoteInserted(at(''), '$quote\n\n\n');
    expect(v.text, '$quote\n\n');
  });
}
