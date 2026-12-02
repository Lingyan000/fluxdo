import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show Rect, TextAlign;

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/models/translation_engine.dart';
import 'package:fluxdo/services/ocr/image_translation_service.dart';
import 'package:fluxdo/services/ocr/local_ocr_service.dart';
import 'package:fluxdo/services/ocr/picture_text_layout.dart';
import 'package:fluxdo/services/translation_service.dart';
import 'package:image/image.dart' as img;

class _FakeTranslationService extends TranslationService {
  _FakeTranslationService(this._handler) : super(dio: Dio());
  final Stream<String> Function(TranslationEngine, String, String) _handler;
  final payloads = <String>[];

  @override
  Stream<String> translate({
    required TranslationEngine engine,
    required String text,
    required String targetCode,
    required String targetName,
    required CancelToken cancelToken,
  }) {
    payloads.add(text);
    return _handler(engine, text, targetCode);
  }
}

OcrTextLine _line(
  String text, {
  required double left,
  required double top,
  required double width,
  double height = 24,
  int rowIndex = 0,
}) {
  final charW = text.isEmpty ? width : width / text.length;
  return OcrTextLine(
    text: text,
    bounds: Rect.fromLTWH(left, top, width, height),
    charBounds: [
      for (var i = 0; i < text.length; i++)
        Rect.fromLTWH(left + i * charW, top, charW, height),
    ],
    rowIndex: rowIndex,
  );
}

void main() {
  group('PictureTextLayout 排版与选区', () {
    test('同段落自动合并、分段换行且中英数字间自动补空格', () {
      final ocr = OcrResult(
        imageWidth: 600,
        imageHeight: 400,
        lines: [
          _line('使用FluxDO版本2', left: 20, top: 20, width: 220, height: 24),
          _line('继续同一段落', left: 22, top: 50, width: 160, height: 24),
          _line('下一段落标题', left: 20, top: 140, width: 160, height: 24),
        ],
      );
      final layout = PictureTextLayout.fromOcr(ocr);
      expect(layout.fullText, '使用 FluxDO 版本 2 继续同一段落\n下一段落标题');
    });

    test('相邻字符格无缝拼接且支持坐标命中与整行选取', () {
      final ocr = OcrResult(
        imageWidth: 400,
        imageHeight: 200,
        lines: [
          _line('Hello', left: 40, top: 30, width: 100, height: 24),
          _line('World', left: 40, top: 100, width: 100, height: 24),
        ],
      );
      final layout = PictureTextLayout.fromOcr(ocr);
      // 同一行内相邻字符格左右严丝合缝
      for (var i = 0; i < 4; i++) {
        expect(
          layout.glyphs[i].bounds.right,
          closeTo(layout.glyphs[i + 1].bounds.left, 0.001),
        );
      }
      final hit = layout.glyphAt(90, 42, reach: 10);
      expect(hit, isNotNull);
      final range = layout.lineRangeOf(hit!);
      expect(layout.extractText(range.start, range.end), 'Hello');
      // 跨行选区返回两段高亮矩形
      expect(layout.selectionRects(2, 7), hasLength(2));
    });

    test('双栏文档通过 XY-Cut 先读完左栏再读右栏，避免跨栏串行', () {
      final ocr = OcrResult(
        imageWidth: 900,
        imageHeight: 500,
        lines: [
          // 顶部通栏大标题
          _line('双栏技术文档标题', left: 260, top: 20, width: 380, height: 32),
          // 左栏（x: 30..360）
          _line('左栏第一行继续说明', left: 30, top: 100, width: 320, height: 22),
          _line('左栏第二行完整内容', left: 30, top: 130, width: 310, height: 22),
          _line('左栏第三行结束。', left: 30, top: 160, width: 200, height: 22),
          // 右栏（x: 470..800，间距 110px >> 22px）
          _line('右栏第一行独立段落', left: 470, top: 102, width: 320, height: 22),
          _line('右栏第二行接续正文', left: 470, top: 132, width: 310, height: 22),
        ],
      );
      final layout = PictureTextLayout.fromOcr(ocr);
      expect(
        layout.fullText,
        '双栏技术文档标题\n左栏第一行继续说明左栏第二行完整内容左栏第三行结束。\n右栏第一行独立段落右栏第二行接续正文',
      );
      expect(layout.paragraphs, hasLength(3));
    });

    test('识别中文首行缩进、列表独立换行与英文软连字符合并', () {
      final ocr = OcrResult(
        imageWidth: 600,
        imageHeight: 500,
        lines: [
          // 首行缩进 2 字（left: 68 vs 次行 left: 20）
          _line('这是首行缩进的中文段落', left: 68, top: 20, width: 332, height: 22),
          _line('第二行紧贴左边缘自然延续。', left: 20, top: 48, width: 380, height: 22),
          // 编号列表项应各自独立换行
          _line('1. 第一条列表说明', left: 20, top: 82, width: 220, height: 22),
          _line('2. 第二条列表说明', left: 20, top: 110, width: 220, height: 22),
          // 英文软换行连字符修复
          _line('High perfor-', left: 20, top: 170, width: 160, height: 22),
          _line('mance OCR engine', left: 20, top: 198, width: 220, height: 22),
        ],
      );
      final layout = PictureTextLayout.fromOcr(ocr);
      expect(
        layout.fullText,
        '这是首行缩进的中文段落第二行紧贴左边缘自然延续。\n'
        '1. 第一条列表说明\n'
        '2. 第二条列表说明\n'
        'High performance OCR engine',
      );
    });

    test('识别居中对齐多行段落与竖排文字从右到左阅读顺序', () {
      final centeredOcr = OcrResult(
        imageWidth: 600,
        imageHeight: 300,
        lines: [
          _line('欢迎使用智能排版系统', left: 150, top: 40, width: 300, height: 26),
          _line('支持自动对齐检测', left: 190, top: 72, width: 220, height: 26),
        ],
      );
      final centered = PictureTextLayout.fromOcr(centeredOcr);
      expect(centered.paragraphs, hasLength(1));
      expect(centered.paragraphs.single.alignment, TextAlign.center);
      expect(centered.fullText, '欢迎使用智能排版系统支持自动对齐检测');

      OcrTextLine verticalLine(String text, {required double left}) {
        const w = 28.0;
        const h = 120.0;
        final charH = h / text.length;
        return OcrTextLine(
          text: text,
          bounds: Rect.fromLTWH(left, 20, w, h),
          charBounds: [
            for (var i = 0; i < text.length; i++)
              Rect.fromLTWH(left, 20 + i * charH, w, charH),
          ],
          rowIndex: 0,
        );
      }

      final vertOcr = OcrResult(
        imageWidth: 300,
        imageHeight: 200,
        lines: [
          verticalLine('春眠不觉晓', left: 160),
          verticalLine('处处闻啼鸟', left: 110),
        ],
      );
      final vert = PictureTextLayout.fromOcr(vertOcr);
      expect(vert.lineDirections, everyElement(OcrTextDirection.vertical));
      // 竖排应从右到左先读右列「春眠不觉晓」，再读左列「处处闻啼鸟」
      expect(vert.fullText, '春眠不觉晓处处闻啼鸟');
    });
  });

  group('ImageTranslationService 区块聚合、解析与配色采样', () {
    test('表格多列和带徽章的下拉列表保持逐行独立，真段落合并，纯程序名和 IP 自动跳过', () {
      final ocr = OcrResult(
        imageWidth: 800,
        imageHeight: 500,
        lines: [
          // 菜单栏同一行两项：不合并
          _line('File', left: 20, top: 10, width: 40, height: 20),
          _line('Profile', left: 90, top: 10, width: 60, height: 20),
          // 带右侧徽章的下拉菜单项：每行独立，绝不合并成一大坨
          _line('Model Alpha', left: 20, top: 60, width: 130, height: 20),
          _line('New', left: 170, top: 60, width: 32, height: 20),
          _line('Model Beta', left: 20, top: 86, width: 120, height: 20),
          _line('Deprecated', left: 170, top: 86, width: 80, height: 20),
          // 真实宽行多行段落：合并为一块
          _line(
            'This is a long wrapped paragraph line',
            left: 360,
            top: 150,
            width: 300,
            height: 20,
          ),
          _line(
            'continuing onto the second line',
            left: 362,
            top: 175,
            width: 260,
            height: 20,
          ),
          // 技术标识：跳过
          _line('codex.exe', left: 40, top: 240, width: 90, height: 20),
          _line('127.0.0.1', left: 200, top: 240, width: 90, height: 20),
        ],
      );
      final blocks = ImageTranslationService.groupBlocks(ocr);
      expect(blocks.map((b) => b.originalText), [
        'File',
        'Profile',
        'Model Alpha',
        'New',
        'Model Beta',
        'Deprecated',
        'This is a long wrapped paragraph line continuing onto the second line',
      ]);
      expect(blocks.last.lineCount, 2);
      expect(blocks.last.sourceRows, hasLength(2));
      expect(blocks.last.sourceFontSize, closeTo(20 * 0.85, 0.01));
    });

    test('groupBlocks 识别居中段落对齐方式并保留各原行矩形', () {
      final ocr = OcrResult(
        imageWidth: 800,
        imageHeight: 300,
        lines: [
          _line(
            'Welcome to the next generation',
            left: 200,
            top: 40,
            width: 400,
            height: 24,
          ),
          _line(
            'image translation engine',
            left: 250,
            top: 72,
            width: 300,
            height: 24,
          ),
        ],
      );
      final blocks = ImageTranslationService.groupBlocks(ocr);
      expect(blocks, hasLength(1));
      expect(blocks.single.textAlign, TextAlign.center);
      expect(blocks.single.sourceRows, hasLength(2));
      expect(
        blocks.single.originalText,
        'Welcome to the next generation image translation engine',
      );
    });

    test('parseIndexedTranslations 正确解析带编号与全角括号译文', () {
      final parsed = ImageTranslationService.parseIndexedTranslations(
        '[0] 文件\n【1】 配置\n[2] 代理服务',
        [0, 1, 2],
      );
      expect(parsed, {0: '文件', 1: '配置', 2: '代理服务'});
    });

    test('sampleBlockColors 从彩色底块与 16-bit PNG 准确提取背景与高对比文字色', () async {
      // 构造 16-bit PNG：左块白底黑字，右块蓝底白字
      final canvas = img.Image(
        width: 240,
        height: 80,
        format: img.Format.uint16,
        numChannels: 4,
      );
      for (var y = 0; y < 80; y++) {
        for (var x = 0; x < 240; x++) {
          if (x < 120) {
            final isText = y >= 25 && y <= 55 && x >= 20 && x <= 100 && (x % 8 < 2);
            final v = isText ? 20 * 257 : 248 * 257;
            canvas.setPixelRgba(x, y, v, v, v, 65535);
          } else {
            final isText = y >= 25 && y <= 55 && x >= 140 && x <= 220 && (x % 8 < 2);
            if (isText) {
              canvas.setPixelRgba(x, y, 250 * 257, 250 * 257, 250 * 257, 65535);
            } else {
              canvas.setPixelRgba(x, y, 0, 120 * 257, 215 * 257, 65535);
            }
          }
        }
      }
      final png16 = Uint8List.fromList(img.encodePng(canvas));
      final colors = await ImageTranslationService.sampleBlockColors(
        png16,
        const [
          Rect.fromLTWH(15, 20, 90, 40),
          Rect.fromLTWH(135, 20, 90, 40),
        ],
      );
      expect(colors, hasLength(2));
      // 左块：浅白背景 + 深色前景
      expect(colors[0].bg.r, greaterThan(0.85));
      expect(colors[0].fg.r, lessThan(0.3));
      // 右块：蓝色背景 + 浅白前景
      expect(colors[1].bg.b, greaterThan(0.7));
      expect(colors[1].bg.r, lessThan(0.2));
      expect(colors[1].fg.r, greaterThan(0.8));
    });

    test('三种排版模式：智能分段、保留换行、合并单段按预期即时重排', () {
      final ocr = OcrResult(
        imageWidth: 600,
        imageHeight: 300,
        lines: [
          _line('第一段开头接续', left: 40, top: 20, width: 320, rowIndex: 0),
          _line('同段第二行结尾。', left: 40, top: 50, width: 220, rowIndex: 1),
          _line('Second implemen-', left: 40, top: 110, width: 320, rowIndex: 2),
          _line('tation paragraph', left: 40, top: 140, width: 260, rowIndex: 3),
        ],
      );
      final layout = PictureTextLayout.fromOcr(ocr);
      expect(
        layout.formatText(OcrTextLayoutMode.smartParagraph),
        '第一段开头接续同段第二行结尾。\nSecond implementation paragraph',
      );
      expect(
        layout.formatText(OcrTextLayoutMode.preserveLines),
        '第一段开头接续\n同段第二行结尾。\nSecond implemen-\ntation paragraph',
      );
      expect(
        layout.formatText(OcrTextLayoutMode.singleParagraph),
        '第一段开头接续同段第二行结尾。Second implementation paragraph',
      );
    });

    test('混排图跳过已是目标语言的块，命中块级 LRU 缓存且支持 SSE 逐行渐进渲染', () async {
      ImageTranslationService.clearCache();
      final png = Uint8List.fromList(
        img.encodePng(img.Image(width: 400, height: 300)),
      );
      final ocr = OcrResult(
        imageWidth: 400,
        imageHeight: 300,
        lines: [
          _line('这是纯中文标题', left: 20, top: 20, width: 200, rowIndex: 0),
          _line('Hello world', left: 20, top: 90, width: 220, rowIndex: 1),
          _line('Fast streaming', left: 20, top: 160, width: 240, rowIndex: 2),
        ],
        paragraphGroups: const [
          [0],
          [1],
          [2],
        ],
      );

      final fakeService = _FakeTranslationService((engine, payload, target) async* {
        // 中英混排图翻简体中文时，纯中文标题不应被送翻。
        expect(payload, isNot(contains('这是纯中文标题')));
        expect(payload, contains('[0] Hello world'));
        expect(payload, contains('[1] Fast streaming'));
        await Future<void>.delayed(const Duration(milliseconds: 20));
        yield '[0] 你好世界\n';
        await Future<void>.delayed(const Duration(milliseconds: 20));
        yield '[1] 快速流式\n';
      });
      addTearDown(fakeService.dispose);

      final partials = <int>[];
      final result = await ImageTranslationService.translateImage(
        imageBytes: png,
        ocr: ocr,
        engine: TranslationEngine.bilibili,
        targetCode: 'zh-CN',
        targetName: '简体中文',
        translationService: fakeService,
        cancelToken: CancelToken(),
        onPartialBlocks: (blocks) => partials.add(blocks.length),
      );
      expect(result.map((b) => b.translatedText), ['你好世界', '快速流式']);
      expect(fakeService.payloads, hasLength(1));
      // 渐进回调先收到 1 块再收到 2 块。
      expect(partials, contains(1));
      expect(partials.last, 2);

      // 二次调用完全命中块级缓存，不再发起任何网络请求。
      final cachedResult = await ImageTranslationService.translateImage(
        imageBytes: png,
        ocr: ocr,
        engine: TranslationEngine.bilibili,
        targetCode: 'zh-CN',
        targetName: '简体中文',
        translationService: fakeService,
        cancelToken: CancelToken(),
      );
      expect(cachedResult.map((b) => b.translatedText), ['你好世界', '快速流式']);
      expect(fakeService.payloads, hasLength(1));
    });

    test('groupBlocks 支持按段翻译与逐行翻译两种模式切换', () {
      final ocr = OcrResult(
        imageWidth: 400,
        imageHeight: 260,
        lines: [
          _line('First line of paragraph', left: 20, top: 20, width: 320, rowIndex: 0),
          _line('second line continues.', left: 20, top: 50, width: 260, rowIndex: 1),
          _line('Standalone caption', left: 20, top: 120, width: 200, rowIndex: 2),
        ],
        paragraphGroups: const [
          [0, 1],
          [2],
        ],
      );

      final byParagraph = ImageTranslationService.groupBlocks(
        ocr,
        groupingMode: ImageTranslationGroupingMode.smartParagraph,
      );
      expect(byParagraph, hasLength(2));
      expect(byParagraph[0].lineCount, 2);
      expect(
        byParagraph[0].originalText,
        'First line of paragraph second line continues.',
      );

      final byLine = ImageTranslationService.groupBlocks(
        ocr,
        groupingMode: ImageTranslationGroupingMode.byLine,
      );
      expect(byLine, hasLength(3));
      expect(byLine.every((b) => b.lineCount == 1), isTrue);
      expect(byLine.map((b) => b.originalText), [
        'First line of paragraph',
        'second line continues.',
        'Standalone caption',
      ]);
    });

    test('detectParagraphAlignment 忽略满宽行并防止首行缩进误判右对齐', () {
      // 两行段落：首行缩进（右缘与次行齐平），次行满宽 -> 必须判定为左对齐而非右对齐。
      final indented = [
        _line('首行缩进测试内容', left: 80, top: 20, width: 320, rowIndex: 0),
        _line('第二行顶格写满整段宽度', left: 20, top: 50, width: 380, rowIndex: 1),
      ];
      expect(
        PictureTextLayout.detectParagraphAlignment(
          indented,
          regionLeft: 20,
          regionRight: 400,
        ),
        TextAlign.left,
      );

      // 居中段落：中间行满宽，首尾两行较短且中心对齐 -> 判定居中。
      final centered = [
        _line('Short Title', left: 130, top: 20, width: 140, rowIndex: 0),
        _line('A much longer middle line spanning full box', left: 20, top: 50, width: 360, rowIndex: 1),
        _line('Subtitle', left: 150, top: 80, width: 100, rowIndex: 2),
      ];
      expect(
        PictureTextLayout.detectParagraphAlignment(
          centered,
          regionLeft: 20,
          regionRight: 380,
        ),
        TextAlign.center,
      );

      // 真正的右对齐多行签名：多条短行均贴右缘。
      final rightAligned = [
        _line('Yours sincerely,', left: 240, top: 20, width: 140, rowIndex: 0),
        _line('FluxDO Team', left: 260, top: 50, width: 120, rowIndex: 1),
        _line('2026-12-02', left: 280, top: 80, width: 100, rowIndex: 2),
      ];
      expect(
        PictureTextLayout.detectParagraphAlignment(
          rightAligned,
          regionLeft: 20,
          regionRight: 380,
        ),
        TextAlign.right,
      );
    });

    test('标点全半角转换正确处理中英文与数字/时间/网址保护', () {
      expect(
        PictureTextLayout.transformPunctuation(
          '你好，世界！“测试”（1）；结尾……',
          OcrPunctuationMode.halfWidth,
        ),
        '你好,世界!"测试"(1);结尾...',
      );
      expect(
        PictureTextLayout.transformPunctuation(
          "Visit https://linux.do at 12:30, version 3.14, don't miss it!",
          OcrPunctuationMode.fullWidth,
        ),
        "Visit https://linux.do at 12:30， version 3.14， don't miss it！",
      );
    });

    test('paragraphRangeOf 与 expandableParagraphRange 准确覆盖逻辑段落边界', () {
      final ocr = OcrResult(
        imageWidth: 400,
        imageHeight: 260,
        lines: [
          _line('第一段第一行', left: 20, top: 20, width: 320, rowIndex: 0),
          _line('第一段第二行', left: 20, top: 50, width: 220, rowIndex: 1),
          _line('第二段单独行', left: 20, top: 120, width: 200, rowIndex: 2),
        ],
        paragraphGroups: const [
          [0, 1],
          [2],
        ],
      );
      final layout = PictureTextLayout.fromOcr(ocr);
      final line0 = layout.lineRangeOf(0);
      final para0 = layout.paragraphRangeOf(0);
      expect(layout.extractText(line0.start, line0.end), '第一段第一行');
      expect(layout.extractText(para0.start, para0.end), '第一段第一行第一段第二行');

      // 仅选第一行时可扩展到整段；选满整段后不再提示可扩展。
      expect(layout.expandableParagraphRange(line0), para0);
      expect(layout.expandableParagraphRange(para0), isNull);
    });
  });
}
