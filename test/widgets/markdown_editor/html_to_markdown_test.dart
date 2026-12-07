/// 剪贴板 HTML → Markdown 清洗层（纯函数 DOM 管线）全场景回归测试：
/// 覆盖基础块与行内语法、高亮代码块/多 div 合并/动态围栏、Word 条件注释与列表/引用/审阅清洗、
/// DOM 级 img/a 净化与嵌套表格、精准 monospace 嗅探、Discourse 帖子 DOM 还原与无状态压测。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/markdown_editor/rich_composer/html_to_markdown.dart';

void main() {
  group('基础块与行内结构', () {
    test('标题/粗斜体/链接/列表/引用', () {
      final md = clipboardHtmlToMarkdown('''
<h2>标题二</h2>
<p>正文 <strong>加粗</strong> 与 <em>斜体</em>,<a href="https://example.com">链接</a>。</p>
<ul><li>甲</li><li>乙</li></ul>
<ol><li>一</li><li>二</li></ol>
<blockquote><p>引用行</p></blockquote>
''')!;
      expect(md, contains('## 标题二'));
      expect(md, contains('**加粗**'));
      expect(md, contains('*斜体*'));
      expect(md, contains('[链接](https://example.com)'));
      expect(md, matches(RegExp(r'-\s+甲')));
      expect(md, matches(RegExp(r'1\.\s+一')));
      expect(md, contains('> 引用行'));
    });

    test('嵌套 div 汤不产生大段空行，空标签返回 null', () {
      final md = clipboardHtmlToMarkdown(
        '<div><div><div><p>甲</p></div></div><div><div><p>乙</p></div></div></div>',
      )!;
      expect(md, isNot(contains('\n\n\n')));
      expect(md, contains('甲'));
      expect(md, contains('乙'));

      expect(clipboardHtmlToMarkdown(''), isNull);
      expect(clipboardHtmlToMarkdown('   \n\t  '), isNull);
      expect(clipboardHtmlToMarkdown('<div><span></span></div>'), isNull);
    });
  });

  group('P0-13 & Discourse 规则 ②⑥: 代码块高亮、动态围栏、多 div 合并与原始空白', () {
    test('基础 fenced 代码块与行内代码', () {
      final md = clipboardHtmlToMarkdown(
        '<pre><code>void main() {}\n</code></pre><p>行内 <code>x = 1</code></p>',
      )!;
      expect(md, contains('```\nvoid main() {}\n```'));
      expect(md, contains('`x = 1`'));
    });

    test('多层 span 高亮代码块完整保留全部文本、缩进、空行并探测多层语言 class', () {
      final md = clipboardHtmlToMarkdown('''
<div class="code-wrapper language-dart">
  <pre class="hljs"><code class="lang-auto"><span class="hljs-keyword">void</span> <span class="hljs-title">main</span>() {
  <span class="hljs-built_in">print</span>(<span class="hljs-string">'  hello  '</span>);

  <span class="hljs-comment">// 缩进保留</span>
}
</code></pre>
</div>
''')!;
      expect(md, startsWith('```dart\n'));
      expect(md, contains("void main() {\n  print('  hello  ');\n\n  // 缩进保留\n}"));
      expect(md, endsWith('\n```'));
    });

    test('代码内容含三反引号时动态升级四反引号围栏，空代码块安全输出不崩', () {
      final fenced = clipboardHtmlToMarkdown(
        '<pre><code class="language-markdown">示例:\n```\ncode\n```</code></pre>',
      )!;
      expect(fenced, startsWith('````markdown\n'));
      expect(fenced, endsWith('\n````'));
      expect(fenced, contains('```\ncode\n```'));

      final emptyCode = clipboardHtmlToMarkdown('<pre><code></code></pre>')!;
      expect(emptyCode, '```\n```');
    });

    test('多 <div><br></div> 代码块合并且末行不赘空行', () {
      final md = clipboardHtmlToMarkdown(
        '<pre><code class="language-js">'
        '<div><span>const</span> a = 1;<br></div>'
        '<div><br></div>'
        '<div><span>const</span> b = 2;<br></div>'
        '</code></pre>',
      )!;
      expect(md, '```js\nconst a = 1;\n\nconst b = 2;\n```');
    });
  });

  group('P0-14 & #C5 & Discourse 规则 ①: Word 条件注释、审阅标记、引用与 mso-list 嵌套列表', () {
    test('Word 垃圾与 downlevel-revealed 条件注释保留正文且支持 <!--[endif]--> / <![endif]-->', () {
      final md = clipboardHtmlToMarkdown('''
<html xmlns:o="urn:schemas-microsoft-com:office:office">
<head><style>p.MsoNormal { margin: 0; }</style></head>
<body>
<!--[if gte mso 9]><xml><o:OfficeDocumentSettings/></xml><![endif]-->
<!--[if mso]><span>隐藏内容</span><!--[endif]-->
<!--[if !mso]><!--><p>真实正文保留</p><!--<![endif]-->
<p class="MsoNormal">Word&nbsp;正文<o:p></o:p></p>
</body></html>
''')!;
      expect(md, contains('真实正文保留'));
      expect(md, contains('Word 正文'));
      expect(md, isNot(contains('隐藏内容')));
      expect(md, isNot(contains('MsoNormal')));
      expect(md, isNot(contains('\u00a0')));
    });

    test('超大未闭合 Word 条件注释线性完成（零 ReDoS）', () {
      final payload =
          '<p>安全正文</p>${'<!--[if gte mso 9]>' * 4000}';
      final watch = Stopwatch()..start();
      final md = clipboardHtmlToMarkdown(payload);
      watch.stop();
      expect(watch.elapsedMilliseconds, lessThan(1000));
      expect(md, contains('安全正文'));
    });

    test('Word 过滤 MsoCommentReference 与修订 <del>，合并连续 MsoQuote 与 WAC Quote', () {
      final md = clipboardHtmlToMarkdown('''
<html xmlns:o="urn:schemas-microsoft-com:office:office"><body>
<p class="MsoNormal">正常<del>已删修订</del><span class="MsoCommentReference"><a class="msocomanchor" href="#_msocom_1">[1]</a></span>文本</p>
<p class="MsoQuote">引用第一段</p>
<p class="MsoIntenseQuote">引用第二段</p>
<p><span data-ccp-parastyle="Quote">网页 Word 引用</span></p>
<div style="mso-element:comment-list"><p class="MsoCommentText">批注正文不应泄露</p></div>
</body></html>
''')!;
      expect(md, contains('正常文本'));
      expect(md, isNot(contains('已删修订')));
      expect(md, isNot(contains('[1]')));
      expect(md, isNot(contains('批注正文不应泄露')));
      expect(md, contains('> 引用第一段\n>\n> 引用第二段\n>\n> 网页 Word 引用'));

      // 非 Word 网页的 <del> 仍保留为 Markdown 删除线
      final webDel = clipboardHtmlToMarkdown('<p>网页 <del>删除线</del> 文本</p>')!;
      expect(webDel, '网页 ~~删除线~~ 文本');
    });

    test('Word mso-list 多级嵌套有序/无序列表重建与中间段落隔离', () {
      final md = clipboardHtmlToMarkdown('''
<html xmlns:o="urn:schemas-microsoft-com:office:office"><body>
<p class="MsoListParagraphCxSpFirst" style="mso-list:l0 level1 lfo1">
  <!--[if !supportLists]--><span style="mso-list:Ignore">1.<span>&nbsp;</span></span><!--[endif]-->父项一
</p>
<p class="MsoListParagraphCxSpMiddle" style="mso-list:l0 level2 lfo1">
  <![if !supportLists]><span style="mso-list:Ignore">·</span><![endif]>子项 A
</p>
<p class="MsoListParagraphCxSpLast" style="mso-list:l0 level1 lfo1">
  <!--[if !supportLists]--><span style="mso-list:Ignore">2.<span>&nbsp;</span></span><!--[endif]-->父项二
</p>
<p class="MsoNormal">中间段落</p>
<p class="MsoListParagraph" style="mso-list:l1 level1 lfo2">
  <span style="mso-list:Ignore">3.</span>新列表起始三
</p>
</body></html>
''')!;
      expect(md, contains('1. 父项一\n   - 子项 A\n2. 父项二'));
      expect(md, contains('中间段落'));
      expect(md, contains('3. 新列表起始三'));
    });
  });

  group('P1-47 & #C5 & Discourse 规则 ⑥: DOM 级 img/a 净化、mailto 与嵌套表格', () {
    test('img 仅放行 http/https/upload，其余协议安全降级 alt（含带括号本地路径无残留）', () {
      final md = clipboardHtmlToMarkdown(
        '<p>'
        '<img src="data:image/png;base64,iVBORw0KGgo" alt="截图"> '
        '<img src="file:///C:/Users/x/pic(1).png" alt="本地图"> '
        '<img src="file:///C:/Users/x/no_alt(2).png"> '
        '<img src="blob:https://example.com/uuid" alt="Blob图"> '
        '<img src="webkit-fake-url://abc/img.png" alt="Safari图"> '
        '<img src="cid:part1@mail" alt="邮件内嵌"> '
        '<img src="https://x.test/ok.png" alt="好图"> '
        '<img src="upload://abc123.png" alt="上传图">'
        '</p>',
      )!;
      expect(md, isNot(contains('data:')));
      expect(md, isNot(contains('file:')));
      expect(md, isNot(contains('blob:')));
      expect(md, isNot(contains('webkit-fake-url:')));
      expect(md, isNot(contains('cid:')));
      expect(md, isNot(contains('pic(1)')));
      expect(md, isNot(contains('no_alt')));
      expect(md, contains('截图'));
      expect(md, contains('本地图'));
      expect(md, contains('Blob图'));
      expect(md, contains('Safari图'));
      expect(md, contains('邮件内嵌'));
      expect(md, contains('![好图](https://x.test/ok.png)'));
      expect(md, contains('![上传图](upload://abc123.png)'));
    });

    test('a 净化危险协议与空白、保留 mailto: 及链接包裹图片', () {
      final md = clipboardHtmlToMarkdown(
        '<p>'
        '<a href="javascript:alert(1)">危险脚本</a> '
        '<a href="vbscript:msgbox(1)">VBS</a> '
        '<a href="data:text/html,hi">Data链</a> '
        '<a href="https://example.com/a b">含空格链</a> '
        '<a href="mailto:support@linux.do">联系支持</a> '
        '<a href="https://example.com/go"><img src="https://x.test/a.png" alt="徽章"></a>'
        '</p>',
      )!;
      expect(md, isNot(contains('javascript:')));
      expect(md, isNot(contains('vbscript:')));
      expect(md, isNot(contains('data:')));
      expect(md, contains('危险脚本'));
      expect(md, contains('[含空格链](https://example.com/a%20b)'));
      expect(md, contains('[联系支持](mailto:support@linux.do)'));
      expect(md, contains('[![徽章](https://x.test/a.png)](https://example.com/go)'));
    });

    test('嵌套表格安全展平不破坏外层 Markdown 表格', () {
      final md = clipboardHtmlToMarkdown('''
<table>
  <thead><tr><th>列A</th><th>列B</th></tr></thead>
  <tbody>
    <tr>
      <td>外1|带竖线</td>
      <td><table><tr><td>内1</td><td>内2</td></tr></table></td>
    </tr>
  </tbody>
</table>
''')!;
      expect(md, contains('| 列A | 列B |'));
      expect(md, contains(r'| 外1\|带竖线 | 内1 / 内2 |'));
    });
  });

  group('P2-11⑥: 精准 DOM 级 monospace 嗅探', () {
    test('VSCode 纯着色 div dump 返回 null；<style> 与正文行内 <code> 不误杀', () {
      expect(
        clipboardHtmlToMarkdown(
          '<meta charset=\'utf-8\'><div style="color: #d4d4d4;background-color:'
          ' #1e1e1e;font-family: Consolas, \'Courier New\', monospace;'
          'font-size: 14px;"><div><span style="color:#569cd6;">void</span>'
          '<span> main() {}</span></div></div>',
        ),
        isNull,
      );
      expect(
        clipboardHtmlToMarkdown(
          '<style>body { font-family: monospace; }</style><p>正常正文</p>',
        ),
        '正常正文',
      );
      expect(
        clipboardHtmlToMarkdown(
          '<p>在终端运行 <code style="font-family: Menlo, monospace">ls -la</code> 查看</p>',
        ),
        '在终端运行 `ls -la` 查看',
      );
      expect(
        clipboardHtmlToMarkdown('<p>Courier 是一种字体</p>'),
        contains('Courier'),
      );
    });
  });

  group('Discourse 规则 ③④⑤: font-weight、帖子 DOM、无 thead 表格与无状态压测', () {
    test('font-weight 600..1000/bold 转粗体，500/400/normal 不误加粗，NBSP 还原', () {
      final md = clipboardHtmlToMarkdown(
        '<p>'
        '<span style="font-weight: 700">七百</span> '
        '<span style="font-weight: 600">六百</span> '
        '<span style="font-weight: bold">粗体</span> '
        '<span style="font-weight: 500">中等</span> '
        '<span style="font-weight: 400">常规</span> '
        '<b style="font-weight: normal">伪粗体</b>&nbsp;结尾'
        '</p>',
      )!;
      expect(md, '**七百** **六百** **粗体** 中等 常规 伪粗体 结尾');
    });

    test('Discourse 帖子 DOM 还原（lightbox/attachment/emoji/mention/hashtag/math）', () {
      final md = clipboardHtmlToMarkdown('''
<p>
  <a class="lightbox" href="https://cdn.test/full.png" title="封面">
    <img src="https://cdn.test/thumb.png" data-orig-src="upload://img1.png" width="600" height="400" alt="封面">
  </a>
  <a class="attachment" href="https://cdn.test/a.pdf" data-orig-href="upload://doc1.pdf">[2026]报告.pdf</a>
  <img class="emoji" alt=":rocket:" src="https://cdn.test/rocket.png">
  <a class="mention" href="/u/alice">@alice<img class="user-status" src="https://cdn.test/s.png"></a>
  <a class="hashtag-cooked" data-ref="dev::category" href="/c/dev">#dev</a>
  <span class="mathjax-math">x+1</span><span class="math">x+1</span>
  <span class="asciimath">a/b</span>
</p>
<div class="math"><script type="math/tex; mode=display">E = mc^2</script></div>
''')!;
      expect(md, contains('![封面|600x400](upload://img1.png)'));
      expect(md, contains(r'[\[2026\]报告.pdf|attachment](upload://doc1.pdf)'));
      expect(md, contains(':rocket:'));
      expect(md, contains('@alice'));
      expect(md, contains('#dev::category'));
      expect(md, contains(r'$x+1$'));
      expect(md, contains('%a/b%'));
      expect(md, contains('\$\$\nE = mc^2\n\$\$'));
    });

    test('跳过全空表格，无 <thead> 表格自动将首行提升为表头并保留对齐', () {
      expect(
        clipboardHtmlToMarkdown(
          '<table><tr><td></td><td> &nbsp; </td></tr><tr><td></td><td></td></tr></table>',
        ),
        isNull,
      );

      final md = clipboardHtmlToMarkdown('''
<table>
  <tbody>
    <tr><td style="text-align: left">姓名</td><td style="text-align: right">分数</td></tr>
    <tr><td>甲</td><td>100</td></tr>
  </tbody>
</table>
''')!;
      expect(md, '| 姓名 | 分数 |\n| :--- | ---: |\n| 甲 | 100 |');
    });

    test('200 次连续调用纯函数无全局状态污染与退化', () {
      const htmlA = '<p><strong>标题</strong> <a href="https://a.test">链接</a></p>';
      const htmlB =
          '<html xmlns:o="urn:schemas-microsoft-com:office:office"><body>'
          '<!--[if gte mso 9]><xml/> <![endif]--><p class="MsoNormal">Word</p></body></html>';
      final firstA = clipboardHtmlToMarkdown(htmlA);
      final firstB = clipboardHtmlToMarkdown(htmlB);
      for (var i = 0; i < 200; i++) {
        expect(clipboardHtmlToMarkdown(htmlA), firstA);
        expect(clipboardHtmlToMarkdown(htmlB), firstB);
      }
      expect(firstA, '**标题** [链接](https://a.test)');
      expect(firstB, 'Word');
    });
  });
}
