import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart'
    show EmojiRun, ImageRun, MentionRun;
import 'package:fluxdo_render/src/editor/semantic_editor/semantic_editor.dart';

import 'composer_token_codec_test.dart' show parseWithNode, cookWithNode;

void main() {
  const settings = {
    'emoji_set': 'twitter',
    'enable_inline_emoji_translation': true,
    'enable_mentions': true,
    'discourse_math_enabled': true,
    'discourse_math_provider': 'mathjax',
  };
  final inlineCodec = SemanticComposerCodec(
    cook: (raw) => cookWithNode(raw, siteSettings: settings),
    tokenize: (raw) => parseWithNode(raw, siteSettings: settings),
  );

  test('引用中紧贴文字的表情和引用后的提及可切换到富文本', () async {
    const raw = '[quote="mock_user"]\n原来如此:sob:\n[/quote]\n\n@mock_user ';
    final result = await inlineCodec.import(raw);
    expect(result.failure, isNull);
    final session = SemanticEditorSession(result.document!);
    addTearDown(session.dispose);
    final blocks = session.editor.blocks.whereType<TextBlock>();
    expect(blocks.first.content.atoms.values.single, isA<EmojiRun>());
    expect(blocks.last.content.atoms.values.single, isA<MentionRun>());
    final back = inlineCodec.export(session.exportTree());
    expect(back, contains('原来如此:sob:'));
    expect(
      await cookWithNode(back, siteSettings: settings),
      await cookWithNode(raw, siteSettings: settings),
    );
  });

  test('引用内相邻的行内元素在编辑后仍能切换模式且间距不变', () async {
    const content =
        '@mock_user:sob: @mock_user**粗体** '
        '#test[查看](https://example.com/link) [date=2027-03-12]`代码` '
        r'$x$*斜体* https://example.com/link[date=2027-03-12 time="09:30"]';
    const raw = '[quote="mock_user"]\n$content\n[/quote]\n\n@mock_user ';
    final result = await inlineCodec.import(raw);
    expect(result.failure, isNull);
    final session = SemanticEditorSession(result.document!);
    addTearDown(session.dispose);
    final paragraph = session.editor.blocks.whereType<TextBlock>().first;
    session.editor.imeReplace(paragraph.id, 0, 0, '补充 ', caretOffset: 3);
    final edited = inlineCodec.export(session.exportTree());
    expect(edited, contains('补充 $content'));
    expect((await inlineCodec.import(edited)).failure, isNull);
    expect(
      await cookWithNode(edited, siteSettings: settings),
      await cookWithNode(
        raw.replaceFirst(content, '补充 $content'),
        siteSettings: settings,
      ),
    );
  });

  final codec = SemanticComposerCodec(
    cook: cookWithNode,
    tokenize: parseWithNode,
  );
  for (final raw in [
    '[date=2026-05-01 time=12:30:00 timezone="Asia/Shanghai"]',
    '[date-range from=2026-05-01T12:30:00 to=2026-05-02T13:30:00 timezone="Asia/Shanghai"]',
    '[date=2026-05-01 timezone="UTC" displayedTimezone="Asia/Shanghai" countdown="true"]',
    '[b]模拟粗体[/b] [i]模拟斜体[/i]',
    '**[date=2026-05-01 timezone="UTC"]**',
    '**@mock_user**',
    '-\n- 文本',
    '[details=""]\n[/details]',
    '[details]\n[/details]',
    ':smile: @mock_user 文字',
    '前 :smile: ![模拟图|640x480, 50%](upload://mock.jpeg) @mock_user 后',
  ]) {
    test('正式扩展严格门禁 $raw', () async {
      final result = await codec.import(
        raw,
        timeout: const Duration(seconds: 20),
      );
      expect(result.failure, isNull);
      final session = SemanticEditorSession(result.document!);
      addTearDown(session.dispose);
      expect(
        await cookWithNode(codec.export(session.tree)),
        await cookWithNode(raw),
      );
      final text = session.editor.blocks.whereType<TextBlock>().firstOrNull;
      expect(text, isNotNull);
      final before = session.tree;
      session.editor.imeReplace(text!.id, 0, 0, '模拟新增 ', caretOffset: 5);
      final edited = codec.export(session.tree);
      expect(edited, contains('模拟新增'));
      expect(
        (await codec.import(
          edited,
          timeout: const Duration(seconds: 20),
        )).failure,
        isNull,
      );
      session.editor.undo();
      expect(session.tree, same(before));
      final image = text.content.atoms.entries
          .where((e) => e.value is ImageRun)
          .firstOrNull;
      if (image != null) {
        session.editor.replaceAtomAt(
          text.id,
          image.key,
          (image.value as ImageRun).copyWith(alt: '模拟修改图片'),
        );
        final changed = codec.export(session.tree);
        expect(changed, contains('模拟修改图片'));
        expect(
          (await codec.import(
            changed,
            timeout: const Duration(seconds: 20),
          )).failure,
          isNull,
        );
        session.editor.undo();
        expect(session.tree, same(before));
      }
    });
  }
}
