import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/semantic_composer_codec.dart';
import 'package:fluxdo_render/editor.dart';
import 'package:fluxdo_render/fluxdo_render.dart' show HorizontalRuleNode;
import 'package:fluxdo_render/semantic_editor.dart';

import '../../helpers/discourse_cook_node.dart';

const _lotteryTemplate =
    '<!-- \n'
    'LINUX DO 社区抽奖规则：https://linux.do/t/topic/211016\n\n'
    '⚠️注意：以下内容为提示性文本，仅在编辑区可见，请在发布话题前阅读并删除。⚠️\n'
    '（发布后自动隐藏，不删除也可，建议删除）\n'
    '1. 请添加 #抽奖 标签，并确保板块为福利羊毛或其子版块；积分抽奖（Credit）仅限发布于积分乐园或其子版块。\n'
    '2. 发布话题后需要申请自我管理，并全程启用慢速模式，操作方式请查看LINUX DO 社区抽奖规则的使用方法第2条。\n'
    '3. 抽奖结束时需确保即时关闭话题，如果不能按时关闭，你可以联系[管理人员](/about)协助设置自动关闭。\n'
    '4. 请使用 @lottery_bot 将抽奖结果自动发布在抽奖话题末尾，发布按钮位于LINUX DO抽奖工具结果页右上角。\n\n'
    '-->\n\n\n\n'
    '抽奖主题：[请输入抽奖主题]\n\n'
    '**🏆 奖品详情：**\n\n'
    '[奖品1]：[描述奖品内容]\n'
    '[奖品2]：[描述奖品内容]\n\n'
    '**🕒 活动时间：**\n\n'
    '开始时间：[请插入开始日期和时间(你可以使用 <kbd>Ctrl</kbd><kbd>Shift</kbd><kbd>.</kbd>快速插入当前时间)]\n'
    '截止时间：[请插入截止日期和时间]\n\n'
    '**📝 参与方式：**\n\n'
    '在本贴下回复“XXXXXXX”即可参与。\n\n'
    '**🔍 抽奖规则：**\n\n'
    '每位用户仅允许参与一次。\n'
    '将使用 [LINUX DO 抽奖工具](https://lottery.linux.do)在所有回复中随机抽取中奖者。\n\n\n'
    '**⚠️ 注意事项：**\n\n'
    '本活动将在活动截止时间后关闭回帖，以确保公正性。\n'
    '中奖者将在活动结束后在本帖公布，并通过论坛站内信由发起人通知领奖方式。\n'
    '所有规则及抽奖结果由 @%{my_username,fallback:活动发起人} 及论坛[管理团队](/about)最终解释。\n\n'
    '**🛡️ 发起人承诺：**\n\n'
    '作为本次抽奖的发起人 @%{my_username}，我承诺本话题的抽奖活动严格遵守 [LINUX DO 社区抽奖规则](https://linux.do/t/topic/211016)。因违反上述规定引发的公平性争议或其他问题，均由我独立承担相应的道德与法律责任。\n\n'
    '---\n'
    '**期待您的积极参与，祝您好运！如有任何疑问，欢迎随时联系 @%{my_username,fallback:活动发起人} 或论坛[管理团队](/about)。**';

const _welfareTemplate =
    '#### 本帖使用社区公益推广，符合推广要求。我申明并遵循社区要求的以下内容：\n'
    '* **我的项目是免费使用的，无收费（变相收费、赞助）部分：** 是 / 否\n'
    '* **我的帖子已经打上 #公益推广 标签：** 是 / 否\n'
    '* **我的项目属于个人项目，与公司或商业机构无关：** 是 / 否\n'
    '* **我的项目不存在QQ、TG等群组引流：** 是 / 否\n'
    '* **我的项目不存在非运营必要的网站引流：** 是 / 否\n'
    '* **我的项目不存在为他人推广、AFF：** 是 / 否\n'
    '* **我的项目无关联的商业项目：** 是 / 否\n'
    '* **我的站点存在登录，并已接入 LINUX DO Connect：** 是 / 否\n'
    '* **我帖子内的项目介绍，AI生成、润色内容部分已截图发出：** 是 / 否\n'
    '* **以上选择我承诺是永久有效的，接受社区和佬友监督：** 是 / 否\n\n'
    '*以下为项目介绍正文内容，AI生成、润色内容已使用截图方式发出*\n\n'
    '---';

const _openSourceTemplate =
    '#### 本帖使用社区开源推广，符合推广要求。我申明并遵循社区要求的以下内容：\n'
    '* **我的帖子已经打上 #开源推广 标签：** 是 / 否\n'
    '* **我的开源项目完整开源，无未开源部分：** 是 / 否\n'
    '* **我的开源项目已链接认可 LINUX DO 社区：** 是 / 否\n'
    '* **我的帖子内的项目介绍，AI生成、润色内容部分已截图发出：** 是 / 否\n'
    '* **以上选择我承诺是永久有效的，接受社区和佬友监督：** 是 / 否\n\n'
    '*以下为项目介绍正文内容，AI生成、润色内容已使用截图方式发出*\n\n'
    '---';

const _productionSiteSettings = <String, dynamic>{
  'discourse_math_enabled': true,
  'discourse_math_enable_latex_delimiters': true,
  'enable_markdown_typographer': true,
};

const _productionTagNames = <String>['抽奖', '公益推广', '开源推广'];

void main() {
  final codec = SemanticComposerCodec(
    cook: (raw) => cookWithNode(
      raw,
      siteSettings: _productionSiteSettings,
      tagNames: _productionTagNames,
    ),
    tokenize: (raw) => parseWithNode(
      raw,
      siteSettings: _productionSiteSettings,
      tagNames: _productionTagNames,
    ),
  );

  final templates = <String, String>{
    'LINUX DO 抽奖模板': _lotteryTemplate,
    '公益推广发帖模板': _welfareTemplate,
    '开源推广发帖模板': _openSourceTemplate,
  };

  for (final entry in templates.entries) {
    test('真实模板端到端插入、分割线保留、切源码后再切回富文本：${entry.key}', () async {
      final raw = entry.value;

      // 1. 首次语义导入门禁通过
      final imported = await codec.import(
        raw,
        timeout: const Duration(seconds: 20),
      );
      expect(imported.failure, isNull, reason: '模板首次导入失败：${imported.failure}');
      expect(imported.document, isNotNull);

      // 2. 模拟在空富文本编辑器中插入模板片段（对应 insertMarkdownSnippet 流程）
      final empty = await codec.import(
        '',
        timeout: const Duration(seconds: 20),
      );
      final session = SemanticEditorSession(empty.document!);
      addTearDown(session.dispose);
      final firstId = session.editor.blocks.first.id;
      session.editor.updateSelection(
        EditorSelection.collapsed(EditorPosition(blockId: firstId, offset: 0)),
      );
      session.insertFragmentAtSelection(imported.document!);

      // 3. 验证富文本中确实存在分割线岛（没有被降级或转义为 \---）
      final hasHr = session.editor.blocks.any(
        (b) => b is IslandBlock && b.node is HorizontalRuleNode,
      );
      expect(hasHr, isTrue, reason: '模板分割线应渲染为 HorizontalRuleNode');

      // 4. 导出到源码模式：不包含 \--- 误转义，且保留 --- 分割线
      final exported = codec.export(session.exportTree());
      expect(exported, isNot(contains(r'\---')));
      expect(exported, contains('---'));
      expect(exported, isNot(contains(r'\[奖品1\]')));

      // 5. 模拟从源码模式切回富文本：再次导入门禁必须通过
      final reimported = await codec.import(
        exported,
        timeout: const Duration(seconds: 20),
      );
      expect(
        reimported.failure,
        isNull,
        reason: '模板切源码后再切回富文本失败：${reimported.failure}',
      );

      // 6. 最终 cook 结果中存在 <hr>，且不存在把 [奖品1] 误解析成的 math 块
      final cooked = await cookWithNode(
        exported,
        siteSettings: _productionSiteSettings,
        tagNames: _productionTagNames,
      );
      expect(cooked, contains('<hr>'));
      expect(cooked, isNot(contains('class="math"')));
    });
  }

  test('checklist 空行偏移不影响门禁往返', () async {
    const raw = '前段\n\n\n* [ ] 任务一\n* [x] 任务二';
    final imported = await codec.import(
      raw,
      timeout: const Duration(seconds: 20),
    );
    expect(imported.failure, isNull);
    final exported = codec.export(imported.document!);
    final reimported = await codec.import(
      exported,
      timeout: const Duration(seconds: 20),
    );
    expect(reimported.failure, isNull);
  });
}
