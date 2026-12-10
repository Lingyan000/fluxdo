import 'package:flutter_test/flutter_test.dart';
import 'package:pangutext/pangutext.dart';

void main() {
  group('Pangu 无 CJK 快退与基础判定', () {
    test('空串、单字符及纯非 CJK 文本直接原样返回', () {
      const cases = <String>[
        '',
        '中',
        'a',
        'hello world',
        'func(1) foo.bar(2) C:\\Users\\Alice ( abc )',
        'a..b[0] /usr/local/bin/dart [b]bold[/b]',
      ];

      for (final input in cases) {
        expect(pangu.spacingText(input), input);
        expect(pangu.hasProperSpacing(input), isTrue);
      }

      expect(anyCjk.hasMatch('hello 123'), isFalse);
      expect(anyCjk.hasMatch('你好'), isTrue);
    });

    test('hasProperSpacing 与 spacingText 保持一致', () {
      expect(pangu.hasProperSpacing('中文 123'), isTrue);
      expect(pangu.hasProperSpacing('中文123'), isFalse);
      expect(pangu.hasProperSpacing('调用 foo.bar(1) 完成'), isTrue);
      expect(pangu.hasProperSpacing('调用 foo.bar(1)完成'), isFalse);
      expect(pangu.hasProperSpacing('调用 func (1) 完成'), isTrue);
      expect(pangu.hasProperSpacing('调用 func(1) 完成'), isFalse);
    });
  });

  group('Pangu 字母数字与左括号扫描等价性', () {
    test('点号方法调用在三种括号上均保持紧贴', () {
      const cases = <String, String>{
        '调用foo.bar(1)完成': '调用 foo.bar(1) 完成',
        '访问a.b.c[0]元素': '访问 a.b.c[0] 元素',
        '对象obj.map{k}结果': '对象 obj.map{k} 结果',
        '链式a.b(1).c[0].d{2}结束': '链式 a.b(1).c[0].d{2} 结束',
        '中文.fn(1)': '中文.fn(1)',
        '中文.(1)': '中文.(1)',
      };

      cases.forEach((input, expected) {
        expect(pangu.spacingText(input), expected, reason: '输入: $input');
        expect(pangu.hasProperSpacing(expected), isTrue, reason: '幂等: $expected');
      });
    });

    test('普通函数与嵌套括号按预期插入单个 ASCII 空格', () {
      const cases = <String, String>{
        '调用func(1)完成': '调用 func (1) 完成',
        '中文foo(bar)': '中文 foo (bar)',
        '中文arr[0]和map{k}': '中文 arr [0] 和 map {k}',
        '中文a.b(c(1))': '中文 a.b(c (1))',
      };

      cases.forEach((input, expected) {
        expect(pangu.spacingText(input), expected, reason: '输入: $input');
        expect(pangu.hasProperSpacing(input), isFalse, reason: '未格式化: $input');
        expect(pangu.hasProperSpacing(expected), isTrue, reason: '幂等: $expected');
      });
    });

    test('数字与连续点号场景逐码元等价', () {
      const cases = <String, String>{
        '中文a..b(1)': '中文 a..b(1)',
        '中文v2.0a1(9)': '中文 v2.0a1(9)',
        '中文123(456)': '中文 123 (456)',
        '中文a..b2[3]和c..d4{5}': '中文 a..b2[3] 和 c..d4{5}',
      };

      cases.forEach((input, expected) {
        expect(pangu.spacingText(input), expected, reason: '输入: $input');
        expect(pangu.hasProperSpacing(expected), isTrue, reason: '幂等: $expected');
      });
    });

    test('下划线、连字符、换行、全角点与非 ASCII 字符均打断连续字母数字段', () {
      const cases = <String, String>{
        '中文a.b_c(1)': '中文 a.b_c (1)',
        '中文a.b-c(1)': '中文 a.b-c (1)',
        '中文A.B-C(1)': '中文 A.B - C (1)',
        '中文a.\nb(1)': '中文 a.\nb (1)',
        '中文a\uFF0Eb(1)': '中文 a\uFF0Eb (1)',
        '中文a\u3002b(1)': '中文 a\u3002b (1)',
        '中文a.中b(1)': '中文 a. 中 b (1)',
        '中文a.\u{1F600}b(1)': '中文 a.\u{1F600}b (1)',
      };

      cases.forEach((input, expected) {
        expect(pangu.spacingText(input), expected, reason: '输入: $input');
        expect(pangu.hasProperSpacing(expected), isTrue, reason: '幂等: $expected');
      });
    });
  });

  group('Pangu 文件路径处理与 Windows 路径边界等价性', () {
    test('Windows 路径覆盖大小写盘符、根路径、多段、空格、尾反斜杠与双反斜杠', () {
      const cases = <String, String>{
        r'盘符C:\': r'盘符 C:\',
        r'盘符C:\\foo': r'盘符 C:\\foo',
        r'路径C:\Users': r'路径 C:\Users',
        r'查看C:\Users\Alice\file.txt完成': r'查看 C:\Users\Alice\file.txt 完成',
        r'打开C:\Program Files\My App\run.exe即可':
            r'打开 C:\Program Files\My App\run.exe 即可',
        r'目录D:\Projects\Demo\': r'目录 D:\Projects\Demo\',
        r'目录D:\Projects\Demo\结束': r'目录 D:\Projects\Demo\ 结束',
        r'目录C:\Users\\Alice': r'目录 C:\Users\\Alice',
        r'目录C:\Users\\中文': r'目录 C:\Users\\ 中文',
        r'路径c:\Users\Alice\a.txt完成': r'路径 c:\Users\Alice\a.txt 完成',
        r'中C:\a\b\中D:\c\d': r'中 C:\a\b\ 中 D:\c\d',
      };

      cases.forEach((input, expected) {
        expect(pangu.spacingText(input), expected, reason: '输入: $input');
        expect(pangu.hasProperSpacing(expected), isTrue, reason: '幂等: $expected');
      });
    });

    test('Windows 路径无歧义线性正则与原正则在短边界样本上匹配偏移与捕获组完全一致', () {
      const cjkClass =
          '\u2e80-\u2eff\u2f00-\u2fdf\u3040-\u309f\u30a0-\u30fa\u30fc-\u30ff\u3100-\u312f\u3200-\u32ff\u3400-\u4dbf\u4e00-\u9fff\uf900-\ufaff';
      final legacyPath = RegExp(r'[A-Z]:\\(?:[A-Za-z0-9_\-\. ]+\\?)+');
      final linearPath =
          RegExp(r'[A-Z]:\\[A-Za-z0-9_\-\. ]+(?:\\[A-Za-z0-9_\-\. ]+)*\\?');
      final legacyCjkPath = RegExp('([$cjkClass])(${legacyPath.pattern})');
      final linearCjkPath = RegExp('([$cjkClass])(${linearPath.pattern})');

      const samples = <String>[
        r'中文C:\',
        r'中文C:\ ',
        r'中文C:\\foo',
        r'中文C:\Users',
        r'中文C:\Users\',
        r'中文C:\Users\\Alice',
        r'中文C:\Users\\\Alice',
        r'中文C:\Program Files\My App\run.exe',
        r'中文C:\Program Files\My App\',
        r'中文D:\a_b-c.d\e.f',
        r'中文c:\Users\Alice',
        r'中文C:\Users\Alice\中文',
        r'中文C:\foo:bar',
        r'中C:\a中D:\b',
      ];

      for (final sample in samples) {
        final legacyMatches = legacyCjkPath.allMatches(sample).toList();
        final linearMatches = linearCjkPath.allMatches(sample).toList();

        expect(linearMatches.length, legacyMatches.length, reason: sample);
        for (var i = 0; i < legacyMatches.length; i++) {
          final a = legacyMatches[i];
          final b = linearMatches[i];
          expect(b.start, a.start, reason: '$sample #$i start');
          expect(b.end, a.end, reason: '$sample #$i end');
          expect(b.groupCount, a.groupCount, reason: '$sample #$i groupCount');
          expect(b.group(0), a.group(0), reason: '$sample #$i group(0)');
          expect(b.group(1), a.group(1), reason: '$sample #$i group(1)');
          expect(b.group(2), a.group(2), reason: '$sample #$i group(2)');
        }
      }
    });

    test('Unix 绝对路径、相对路径及单斜杠保护逻辑逐码元等价', () {
      const cases = <String, String>{
        '查看/usr/local/bin/dart工具': '查看 /usr/local/bin/dart 工具',
        '目录/home/user/中文': '目录 /home/user/ 中文',
        '编辑./src/main.dart文件': '编辑 ./src/main.dart 文件',
        '位于src/utils/中文': '位于 src/utils/ 中文',
        '单斜杠src/main.dart完成': '单斜杠 src/main.dart 完成',
        '支持中/英切换': '支持中 / 英切换',
        '中文a/b测试': '中文 a / b 测试',
      };

      cases.forEach((input, expected) {
        expect(pangu.spacingText(input), expected, reason: '输入: $input');
        expect(pangu.hasProperSpacing(expected), isTrue, reason: '幂等: $expected');
      });
    });
  });

  group('Pangu 保护内容与括号内空格裁剪', () {
    test('Markdown、BBCode、HTML、URL、Emoji 与实体保护顺序和结果等价', () {
      const cases = <String, String>{
        '代码\n```dart\nfinal a="中文123";\n```\n结束':
            '代码\n```dart\nfinal a="中文123";\n```\n结束',
        '说明\n~~~\n中文abc\n~~~\n完': '说明\n~~~\n中文abc\n~~~\n完',
        '执行`中文123`完成': '执行 `中文123` 完成',
        '参考[中文123](https://example.com/a_b)和![图1](https://example.com/1.png)完成':
            '参考[中文123](https://example.com/a_b)和![图1](https://example.com/1.png)完成',
        '访问<https://linux.do/t/123>即可': '访问<https://linux.do/t/123>即可',
        '开心:smile:测试123': '开心:smile:测试 123',
        '文字&nbsp;测试123': '文字&nbsp;测试 123',
        '这是***粗斜123***和**粗体abc**和*斜体def*和~~删除xyz~~结束':
            '这是***粗斜123***和**粗体abc**和*斜体def*和~~删除xyz~~结束',
        '中文[b]测试123[/b]和[color=red]abc[/color]结束':
            '中文[b]测试 123[/b]和[color=red]abc[/color]结束',
        '前<pre class="x">中文123</pre>中<CODE>abc456</CODE>后<span class="a">测试789</span>尾':
            '前<pre class="x">中文123</pre>中<CODE>abc456</CODE>后<span class="a">测试 789</span>尾',
        '脚本<script>var a="中文1";</script>样式<style>.a{content:"中文2"}</style>测试3':
            '脚本<script>var a="中文1";</script>样式<style>.a{content:"中文2"}</style>测试 3',
      };

      cases.forEach((input, expected) {
        expect(pangu.spacingText(input), expected, reason: '输入: $input');
        expect(pangu.hasProperSpacing(expected), isTrue, reason: '幂等: $expected');
      });
    });

    test('未完成 Markdown 链接草稿与嵌套/空白/转义边界与原正则逐码元等价', () {
      const cases = <String, String>{
        '中文[a[b[c测试123': '中文 [a [b [c 测试 123',
        '中文[text测试123': '中文 [text 测试 123',
        '中文[中文123](unclosed测试456': '中文 [中文 123](unclosed 测试 456',
        '中文[中文1][中文2](https://example.com/a1)完成':
            '中文 [中文 1][中文2](https://example.com/a1)完成',
        '中文![图1](https://a.test/1.png)完成': '中文![图1](https://a.test/1.png)完成',
        '中文![](https://a.test/2.png)完成': '中文![](https://a.test/2.png)完成',
        '中文!![图1](https://a.test/1.png)完成':
            '中文!![图1](https://a.test/1.png)完成',
        '中文[中文1]![图1](https://a.test/1.png)完成':
            '中文 [中文 1]![图1](https://a.test/1.png)完成',
        '参考[中文1[中文2](https://a.test/1)完': '参考[中文1[中文2](https://a.test/1)完',
        '参考[中文1]()和[中文2]( https://a.test)和[中文3](\u3000https://a.test)和[中文4](https://a.test 标题1)完':
            '参考 [中文 1]() 和 [中文 2](https://a.test) 和 [中文 3](\u3000https://a.test) 和[中文4](https://a.test 标题1)完',
        '前[中文1]( [中文2](https://a.test/2)完': '前 [中文 1]( [中文2](https://a.test/2)完',
        r'前[中文1\]b](https://a.test)完': r'前 [中文 1\] b](https://a.test) 完',
      };

      final legacyMarkdownLink = RegExp(
        r'!?\[[^\]]*\]\([^\)\s]+(?:\s+[^\)]*)?\)',
      );

      cases.forEach((input, expected) {
        final actual = pangu.spacingText(input);
        expect(actual, expected, reason: '输入: $input');
        expect(pangu.hasProperSpacing(expected), isTrue, reason: '幂等: $expected');

        // 核对原正则匹配到的所有完整 Markdown 链接子串均原样保留在输出中
        for (final match in legacyMarkdownLink.allMatches(input)) {
          final protectedLink = match.group(0)!;
          expect(
            actual,
            contains(protectedLink),
            reason: '原正则保护链接应原样保留: $protectedLink (输入: $input)',
          );
        }
      });
    });

    test('末段括号空白修复仅裁 ASCII 空格，保留制表符、换行与全角空格', () {
      const cases = <String, String>{
        '中文( abc )和[ def ]和{ ghi }和< 123 >': '中文 (abc) 和 [def] 和 {ghi} 和 <123>',
        '中文(\tabc\t)和(\u3000def\u3000)和( \nghi\n )':
            '中文 (\tabc\t) 和 (\u3000def\u3000) 和 (\nghi\n)',
        '中文()和(   )结束': '中文 () 和 () 结束',
      };

      cases.forEach((input, expected) {
        expect(pangu.spacingText(input), expected, reason: '输入: $input');
        expect(pangu.hasProperSpacing(expected), isTrue, reason: '幂等: $expected');
      });
    });

    test('重复调用之间占位符状态完全隔离，不跨调用串味或泄漏', () {
      final instance = Pangu();
      const samples = <MapEntry<String, String>>[
        MapEntry(
          '代码```dart\nfinal first="中文1";\n```与:smile:和`行内1`结束',
          '代码```dart\nfinal first="中文1";\n```与:smile:和 `行内1` 结束',
        ),
        MapEntry(
          '链接[第二](https://example.com/2)和[b]标签2[/b]与<b>HTML2</b>完',
          '链接[第二](https://example.com/2)和[b]标签 2[/b]与<b>HTML2</b>完',
        ),
        MapEntry(
          '文本foo-bar和src/app.dart以及**粗体3**和&amp;结束',
          '文本 foo-bar 和 src/app.dart 以及**粗体3**和&amp;结束',
        ),
      ];

      for (var round = 0; round < 20; round++) {
        for (final entry in samples) {
          expect(instance.spacingText(entry.key), entry.value);
        }
      }

      // 先让同一实例经历各类保护内容存储，再输入不含对应保护结构但带字面私有区占位符的文本，
      // 验证不会把前次调用的 _items 泄漏出来。
      instance.spacingText(
        '中文 ```SECRET_FENCE``` [SECRET_LINK](https://a.test) :secret_emoji: **SECRET_FMT** <span>SECRET_TAG</span>',
      );
      expect(instance.spacingText('中文\uE006FENCE_CODE_0\uE007测试'), '中文测试');
      expect(instance.spacingText('中文\uE008MD_LINK_0\uE009测试'), '中文测试');
      expect(instance.spacingText('中文\uE00CEMOJI_0\uE00D测试'), '中文测试');
      expect(instance.spacingText('中文\uE014MD_FMT_0\uE015测试'), '中文测试');
      expect(
        instance.spacingText('中文<\uE000HTML_TAG_PLACEHOLDER_0\uE001测试'),
        '中文 <测试',
      );
    });

    test('复合词、非复合连字符、中点与省略号边界逐码元等价', () {
      const idempotentCases = <String, String>{
        '中文foo-bar和ABC-123和v2-beta和A1-2B和FOO-bar和foo-BAR和A-B完成':
            '中文 foo-bar 和 ABC-123 和 v2-beta 和 A1-2B 和 FOO-bar 和 foo-BAR 和 A - B 完成',
        '中文_A-BC1-2_完成': '中文_A - BC1 - 2_完成',
        '中文_A1-2B-C_完成': '中文_A1 - 2B - C_完成',
        '中文_a-b_和_A-b_和_1-a_和_1-2_完': '中文_a-b_和_A-b_和_1-a_和_1-2_完',
        '中文张三  \u00b7  李四': '中文张三\u30FB李四',
        '中文a  \u00b7  \u2022  \u2027  b': '中文 a\u30FB\u30FB\u30FBb',
        '中文\t\u00b7\u3000结束': '中文\t\u30FB\u3000结束',
        '中文...测试..结束…完成': '中文... 测试.. 结束… 完成',
      };

      idempotentCases.forEach((input, expected) {
        expect(pangu.spacingText(input), expected, reason: '输入: $input');
        expect(pangu.hasProperSpacing(expected), isTrue, reason: '幂等: $expected');
      });

      // 连续相邻连字符共享中间字符时，原正则首轮消费左段、次轮才继续展开右段，
      // 此处验证单轮结果、二次收敛结果，并与原版正则逐码元比对一致。
      const twoPassCases = <String, (String, String)>{
        '中文_A-B1-2_完成': ('中文_A - B1-2_完成', '中文_A - B1 - 2_完成'),
        '中文_A-B-C_完成': ('中文_A - B-C_完成', '中文_A - B - C_完成'),
        '中文_A1-2-B_完成': ('中文_A1 - 2-B_完成', '中文_A1 - 2 - B_完成'),
        '中文_A1-B-C_完成': ('中文_A1 - B-C_完成', '中文_A1 - B - C_完成'),
      };

      final legacyHyphenRegex = RegExp(
        '([A-Za-z])(-(?![a-z]))([A-Za-z0-9])|([A-Za-z]+[0-9]+)(-(?![a-z]))([0-9])|([0-9])(-(?![a-z0-9]))([A-Za-z])',
      );
      String runLegacyHyphen(String text) {
        return text.replaceAllMapped(legacyHyphenRegex, (match) {
          if (match.group(1) != null &&
              match.group(2) != null &&
              match.group(3) != null) {
            return '${match.group(1)} ${match.group(2)} ${match.group(3)}';
          }
          if (match.group(4) != null &&
              match.group(5) != null &&
              match.group(6) != null) {
            return '${match.group(4)} ${match.group(5)} ${match.group(6)}';
          }
          if (match.group(7) != null &&
              match.group(8) != null &&
              match.group(9) != null) {
            return '${match.group(7)} ${match.group(8)} ${match.group(9)}';
          }
          return match.group(0) ?? '';
        });
      }

      twoPassCases.forEach((input, expectedPair) {
        final (firstPassExpected, secondPassExpected) = expectedPair;
        final firstPass = pangu.spacingText(input);
        expect(firstPass, firstPassExpected, reason: '首轮: $input');
        expect(firstPass, runLegacyHyphen(input), reason: '对照原正则首轮: $input');
        expect(pangu.hasProperSpacing(firstPass), isFalse, reason: '首轮未收敛: $input');

        final secondPass = pangu.spacingText(firstPass);
        expect(secondPass, secondPassExpected, reason: '次轮: $input');
        expect(
          secondPass,
          runLegacyHyphen(firstPass),
          reason: '对照原正则次轮: $input',
        );
        expect(pangu.hasProperSpacing(secondPass), isTrue, reason: '次轮收敛: $input');
      });

      for (final sample in const <String>[
        '中文_A-BC1-2_完成',
        '中文_A1-2B-C_完成',
        '中文_a-b_和_A-b_和_1-a_和_1-2_完',
      ]) {
        expect(
          pangu.spacingText(sample),
          runLegacyHyphen(sample),
          reason: '对照原正则: $sample',
        );
      }
    });
  });

  group('Pangu 病理输入线性度与性能验证', () {
    test('超长 Windows 路径无反斜杠与多段反斜杠病理输入毫秒级完成且无 ReDoS', () {
      // 预热静态正则编译
      pangu.spacingText('预热abc');

      final longNoSlash = '检查C:\\${'a' * 20000}!';
      final sw1 = Stopwatch()..start();
      final out1 = pangu.spacingText(longNoSlash);
      sw1.stop();
      expect(out1, '检查 C:\\${'a' * 20000}!');
      expect(sw1.elapsedMilliseconds, lessThan(2000));

      final multiSegments = List<String>.filled(5000, 'abc').join('\\');
      final longMultiSlash = '检查C:\\$multiSegments!';
      final sw2 = Stopwatch()..start();
      final out2 = pangu.spacingText(longMultiSlash);
      sw2.stop();
      expect(out2, '检查 C:\\$multiSegments!');
      expect(sw2.elapsedMilliseconds, lessThan(2000));
    });

    test('超长连续字母数字与密集左括号病理输入保持线性时间完成', () {
      pangu.spacingText('预热abc');

      final longPlain = '中文${'a' * 20000}(1)';
      final sw1 = Stopwatch()..start();
      final out1 = pangu.spacingText(longPlain);
      sw1.stop();
      expect(out1, '中文 ${'a' * 20000} (1)');
      expect(sw1.elapsedMilliseconds, lessThan(2000));

      final longDotted = '中文.${'a' * 20000}(1)';
      final sw2 = Stopwatch()..start();
      final out2 = pangu.spacingText(longDotted);
      sw2.stop();
      expect(out2, '中文.${'a' * 20000}(1)');
      expect(sw2.elapsedMilliseconds, lessThan(2000));

      final repeatedFuncs = '中文${List<String>.filled(5000, 'foo(1)').join(' ')}';
      final sw3 = Stopwatch()..start();
      final out3 = pangu.spacingText(repeatedFuncs);
      sw3.stop();
      expect(out3, '中文 ${List<String>.filled(5000, 'foo (1)').join(' ')}');
      expect(sw3.elapsedMilliseconds, lessThan(2000));

      final repeatedMethods =
          '中文${List<String>.filled(5000, 'a.b(1)').join(' ')}';
      final sw4 = Stopwatch()..start();
      final out4 = pangu.spacingText(repeatedMethods);
      sw4.stop();
      expect(out4, '中文 ${List<String>.filled(5000, 'a.b(1)').join(' ')}');
      expect(sw4.elapsedMilliseconds, lessThan(2000));
    });

    test('含连字符长字母串、超长连续空格与超长连续点号病理输入保持线性时间完成', () {
      pangu.spacingText('预热abc');

      final longLettersWithHyphen = '中文${'a' * 20000} -b';
      final sw1 = Stopwatch()..start();
      final out1 = pangu.spacingText(longLettersWithHyphen);
      sw1.stop();
      expect(out1, '中文 ${'a' * 20000} -b');
      expect(sw1.elapsedMilliseconds, lessThan(2000));

      final longNonCompoundMatch = '中文_${'a' * 20000}1-2_';
      final sw2 = Stopwatch()..start();
      final out2 = pangu.spacingText(longNonCompoundMatch);
      sw2.stop();
      expect(out2, '中文_${'a' * 20000}1 - 2_');
      expect(sw2.elapsedMilliseconds, lessThan(2000));

      final longNonCompoundMismatch = '中文_${'a' * 10000}${'1' * 10000}-a_';
      final sw3 = Stopwatch()..start();
      final out3 = pangu.spacingText(longNonCompoundMismatch);
      sw3.stop();
      expect(out3, longNonCompoundMismatch);
      expect(sw3.elapsedMilliseconds, lessThan(2000));

      final longSpacesWithDot = '中文${' ' * 20000}\u00b7测试';
      final sw4 = Stopwatch()..start();
      final out4 = pangu.spacingText(longSpacesWithDot);
      sw4.stop();
      expect(out4, '中文\u30FB测试');
      expect(sw4.elapsedMilliseconds, lessThan(2000));

      final longSpacesOnly = '中文${' ' * 20000}测试';
      final sw5 = Stopwatch()..start();
      final out5 = pangu.spacingText(longSpacesOnly);
      sw5.stop();
      expect(out5, longSpacesOnly);
      expect(sw5.elapsedMilliseconds, lessThan(2000));

      final longDots = '中文${'.' * 20000}a';
      final sw6 = Stopwatch()..start();
      final out6 = pangu.spacingText(longDots);
      sw6.stop();
      expect(out6, longDots);
      expect(sw6.elapsedMilliseconds, lessThan(2000));
    });

    test('未闭合方括号/圆括号 Markdown 草稿端到端多档规模保持线性增长', () {
      const smallN = 2000;
      const largeN = 20000;
      const smallRepeats = 10;

      final smallDraft = '中文${'[a' * smallN}';
      final largeDraft = '中文${'[a' * largeN}';
      final expectedLargeDraft =
          '中文 ${List<String>.filled(largeN, '[a').join(' ')}';

      // 充分预热 JIT 与静态正则，避免冷启动噪声干扰比例判定
      for (var i = 0; i < 3; i++) {
        pangu.spacingText(smallDraft);
      }
      expect(pangu.spacingText(largeDraft), expectedLargeDraft);

      int measureBestUs(void Function() action) {
        var bestUs = 1 << 30;
        for (var round = 0; round < 3; round++) {
          final sw = Stopwatch()..start();
          action();
          sw.stop();
          if (sw.elapsedMicroseconds < bestUs) {
            bestUs = sw.elapsedMicroseconds;
          }
        }
        return bestUs;
      }

      // 10 次 N=2000 与 1 次 N=20000 处理的总字符数完全相等：
      // 线性算法下 growthRatio = T(20000) / T(2000) ≈ 10x，远低于平方算法的 ~100x。
      final smallBatchBestUs = measureBestUs(() {
        for (var i = 0; i < smallRepeats; i++) {
          pangu.spacingText(smallDraft);
        }
      });
      var lastLargeOut = '';
      final largeSingleBestUs = measureBestUs(() {
        lastLargeOut = pangu.spacingText(largeDraft);
      });
      expect(lastLargeOut, expectedLargeDraft);

      expect(largeSingleBestUs, lessThan(2000 * 1000));
      final growthRatio =
          (largeSingleBestUs * smallRepeats) /
          (smallBatchBestUs > 0 ? smallBatchBestUs : 1);
      expect(
        growthRatio,
        lessThanOrEqualTo(15.0),
        reason:
            'N=20000 ($largeSingleBestUs us) vs ${smallRepeats}x N=2000 ($smallBatchBestUs us), growthRatio=$growthRatio',
      );

      // 补充覆盖带 '=' 的未闭合 '['、未闭合 '('、以及大量 '( ' + 末尾单个 ')' 病理草稿
      final unclosedAttr = '中文${'[a=' * 20000}';
      final swAttr = Stopwatch()..start();
      expect(pangu.spacingText(unclosedAttr), '中文 ${'[a=' * 20000}');
      swAttr.stop();
      expect(swAttr.elapsedMilliseconds, lessThan(2000));

      final unclosedParen = '中文${'[1](x ' * 10000}';
      final swParen = Stopwatch()..start();
      expect(pangu.spacingText(unclosedParen), '中文 ${'[1](x ' * 10000}');
      swParen.stop();
      expect(swParen.elapsedMilliseconds, lessThan(2000));

      final spaceParenTailClose = '中文${'[1]( ' * 10000})';
      final swTail = Stopwatch()..start();
      expect(
        pangu.spacingText(spaceParenTailClose),
        '中文 ${'[1]( ' * 9999}[1]()',
      );
      swTail.stop();
      expect(swTail.elapsedMilliseconds, lessThan(2000));
    });
  });
}
