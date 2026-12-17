import 'dart:typed_data';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/ocr/image_mask_renderer.dart';
import 'package:fluxdo/services/ocr/local_ocr_service.dart';
import 'package:fluxdo/services/ocr/privacy_detector.dart';
import 'package:image/image.dart' as img;
import 'package:zxing2/qrcode.dart';

OcrTextLine _makeLine(
  String text, {
  required double left,
  required double top,
  required double charWidth,
  double height = 24,
  int rowIndex = 0,
}) {
  final charBounds = <Rect>[
    for (var i = 0; i < text.length; i++)
      Rect.fromLTWH(left + i * charWidth, top, charWidth, height),
  ];
  return OcrTextLine(
    text: text,
    bounds: Rect.fromLTWH(left, top, text.length * charWidth, height),
    charBounds: charBounds,
    rowIndex: rowIndex,
  );
}

void main() {
  group('OcrResult 行拼合与字符定位', () {
    test('同一视觉行用空格连接，跨行换行', () {
      final result = OcrResult(
        imageWidth: 800,
        imageHeight: 400,
        lines: [
          _makeLine('手机号', left: 20, top: 20, charWidth: 20, rowIndex: 0),
          _makeLine('13800138000', left: 200, top: 20, charWidth: 12, rowIndex: 0),
          _makeLine('第二行内容', left: 20, top: 70, charWidth: 20, rowIndex: 1),
        ],
      );
      expect(result.plainText, '手机号 13800138000\n第二行内容');
    });

    test('boundsForRange 精确返回子串像素框', () {
      final line = _makeLine('电话:13800138000', left: 10, top: 40, charWidth: 10);
      final phoneRect = line.boundsForRange(3, 14);
      expect(phoneRect.left, closeTo(40, 0.01));
      expect(phoneRect.right, closeTo(150, 0.01));
      expect(phoneRect.top, 40);
      expect(phoneRect.bottom, 64);
    });
  });

  group('PrivacyDetector 文本隐私规则', () {
    test('准确识别手机号、邮箱、密钥、IP 与有效身份证号并精确定位子串', () {
      final line1 = _makeLine(
        '联系 138-0013-8000 或 alice@example.com',
        left: 20,
        top: 20,
        charWidth: 10,
        rowIndex: 0,
      );
      final line2 = _makeLine(
        'Authorization: Bearer sk-proj-AbCdEf1234567890XyZ',
        left: 20,
        top: 60,
        charWidth: 10,
        rowIndex: 1,
      );
      // 合法 18 位校验位身份证（11010519491231002X）
      final line3 = _makeLine(
        '证件 11010519491231002X 无效 110105194912310021',
        left: 20,
        top: 100,
        charWidth: 10,
        rowIndex: 2,
      );
      final line4 = _makeLine(
        '节点 198.51.100.42 本地 127.0.0.1 版本 v1.2.3.4',
        left: 20,
        top: 140,
        charWidth: 10,
        rowIndex: 3,
      );
      final ocr = OcrResult(
        imageWidth: 900,
        imageHeight: 300,
        lines: [line1, line2, line3, line4],
      );

      final regions = PrivacyDetector.detectText(ocr);
      final byCategory = {
        for (final r in regions) r.category: r.preview,
      };
      expect(byCategory[PrivacyCategory.phone], '138-0013-8000');
      expect(byCategory[PrivacyCategory.email], 'alice@example.com');
      expect(byCategory[PrivacyCategory.secret], 'sk-proj-AbCdEf1234567890XyZ');
      expect(byCategory[PrivacyCategory.idCard], '11010519491231002X');
      expect(byCategory[PrivacyCategory.ipAddress], '198.51.100.42');
      // 无效校验位身份证、127.0.0.1 和 v1.2.3.4 不应误报
      expect(regions.where((r) => r.category == PrivacyCategory.idCard), hasLength(1));
      expect(regions.where((r) => r.category == PrivacyCategory.ipAddress), hasLength(1));

      // 手机号打码框只覆盖手机号子串，不会吞掉左侧的「联系 」
      final phoneRegion = regions.firstWhere((r) => r.category == PrivacyCategory.phone);
      expect(phoneRegion.bounds.left, greaterThan(40));
    });

    test('支持表格同行相邻两段的上下文标签识别', () {
      final ocr = OcrResult(
        imageWidth: 800,
        imageHeight: 200,
        lines: [
          _makeLine('收货地址', left: 20, top: 30, charWidth: 16, rowIndex: 0),
          _makeLine('北京市朝阳区测试路88号', left: 200, top: 30, charWidth: 14, rowIndex: 0),
        ],
      );
      final regions = PrivacyDetector.detectText(ocr);
      expect(regions, hasLength(1));
      expect(regions.first.category, PrivacyCategory.account);
      expect(regions.first.preview, '北京市朝阳区测试路88号');
      expect(regions.first.bounds.left, greaterThan(180));
    });

    test('Luhn 与身份证校验工具函数准确判别真假号段', () {
      expect(PrivacyDetector.isValidChineseIdCard('11010519491231002X'), isTrue);
      expect(PrivacyDetector.isValidChineseIdCard('110105194912310020'), isFalse);
      expect(PrivacyDetector.passesLuhn('4111111111111111'), isTrue);
      expect(PrivacyDetector.passesLuhn('4111111111111112'), isFalse);
      expect(PrivacyDetector.passesLuhn('0000000000000000'), isFalse);
    });
  });

  group('PrivacyDetector 二维码检测与 ImageMaskRenderer 渲染', () {
    const syntheticStyles = [PrivacyMaskStyle.mosaic, PrivacyMaskStyle.blur];

    // 24 像素的模块曾与马赛克网格完全重合，35 像素的模块曾在模糊后仍可识别。
    for (final (payload, scale) in [
      ('https://linux.do/t/topic/12345', 6),
      ('MASKTEST', 24),
      ('MASKTEST', 35),
    ]) {
      test('自动定位二维码并覆盖完整范围，导出后不可识别（模块宽 $scale）', () async {
        final qr = Encoder.encode(payload, ErrorCorrectionLevel.m);
        final matrix = qr.matrix!;
        final offsetX = 4 * scale;
        final offsetY = 4 * scale;
        final size = (matrix.width + 8) * scale;
        final canvas = img.Image(width: size, height: size);
        img.fill(canvas, color: img.ColorRgb8(255, 255, 255));
        for (var y = 0; y < matrix.height; y++) {
          for (var x = 0; x < matrix.width; x++) {
            if (matrix.get(x, y) == 1) {
              img.fillRect(
                canvas,
                x1: offsetX + x * scale,
                y1: offsetY + y * scale,
                x2: offsetX + (x + 1) * scale - 1,
                y2: offsetY + (y + 1) * scale - 1,
                color: img.ColorRgb8(0, 0, 0),
              );
            }
          }
        }
        final png = img.encodePng(canvas);

        final regions = await PrivacyDetector.detectQrCodes(png);
        expect(regions, hasLength(1));
        final rect = regions.single.bounds;
        expect(rect.left, lessThanOrEqualTo(offsetX));
        expect(rect.top, lessThanOrEqualTo(offsetY));
        expect(
          rect.right,
          greaterThanOrEqualTo(offsetX + matrix.width * scale),
        );
        expect(
          rect.bottom,
          greaterThanOrEqualTo(offsetY + matrix.height * scale),
        );

        for (final style in syntheticStyles) {
          final out = await ImageMaskRenderer.render(
            imageBytes: png,
            rects: [rect],
            style: style,
          );
          expect(
            await PrivacyDetector.detectQrCodes(out),
            isEmpty,
            reason: '$style',
          );
        }
      });
    }

    test('三种打码样式均只修改目标区域，区域外像素保持不变', () async {
      final base = img.Image(width: 120, height: 120);
      for (var y = 0; y < 120; y++) {
        for (var x = 0; x < 120; x++) {
          base.setPixelRgb(x, y, (x * 2) % 256, (y * 2) % 256, ((x + y) * 3) % 256);
        }
      }
      final sourcePng = Uint8List.fromList(img.encodePng(base));
      const maskRect = Rect.fromLTWH(30, 30, 50, 40);

      for (final style in PrivacyMaskStyle.values) {
        final out = await ImageMaskRenderer.render(
          imageBytes: sourcePng,
          rects: const [maskRect],
          style: style,
        );
        final decoded = img.decodeImage(out)!;
        // 区域外像素完全不变
        final outsideBefore = base.getPixel(5, 5);
        final outsideAfter = decoded.getPixel(5, 5);
        expect(outsideAfter.r, outsideBefore.r);
        expect(outsideAfter.g, outsideBefore.g);
        expect(outsideAfter.b, outsideBefore.b);

        // 区域内至少存在像素被修改
        var changed = 0;
        for (var y = 32; y < 68; y++) {
          for (var x = 32; x < 78; x++) {
            final a = base.getPixel(x, y);
            final b = decoded.getPixel(x, y);
            if (a.r != b.r || a.g != b.g || a.b != b.b) changed++;
          }
        }
        expect(changed, greaterThan(100), reason: '样式 $style 应实际遮挡目标区域');
      }
    });

    test('纯色按像素向外取整，四角和透明像素都完全覆盖', () async {
      final source = img.Image(width: 52, height: 44, numChannels: 4);
      for (final p in source) {
        p.setRgba(p.x, p.y, 120, p.x.isEven ? 0 : 255);
      }
      final out = await ImageMaskRenderer.render(
        imageBytes: img.encodePng(source),
        rects: const [Rect.fromLTRB(2.8, 2.5, 49.1, 41.3)],
        style: PrivacyMaskStyle.solid,
      );
      final image = img.decodeImage(out)!;
      final center = image.getPixel(26, 22);
      for (final p in image) {
        final inside = p.x >= 2 && p.x < 50 && p.y >= 2 && p.y < 42;
        final expected = inside ? center : source.getPixel(p.x, p.y);
        expect(
          (p.r, p.g, p.b, p.a),
          (expected.r, expected.g, expected.b, inside ? 255 : expected.a),
          reason: '像素 (${p.x}, ${p.y})',
        );
      }
    });

    test('16-bit PNG（Format.uint16）马赛克预览不变纯白、导出不变纯黑', () async {
      final u16 = img.Image(
        width: 120,
        height: 80,
        format: img.Format.uint16,
        numChannels: 4,
      );
      // 暗底 (~24) + 亮字笔画 (~210)
      for (var y = 0; y < 80; y++) {
        for (var x = 0; x < 120; x++) {
          final isStroke = y >= 25 && y <= 55 && (x % 12 < 3);
          final v = isStroke ? 210 * 257 : 24 * 257;
          u16.setPixelRgba(x, y, v, v, v, 65535);
        }
      }
      final png16 = Uint8List.fromList(img.encodePng(u16));

      const rects = [Rect.fromLTWH(10, 15, 100, 50)];
      final sampler = await PrivacyMaskSampler.prepare(png16);
      final patterns = sampler.patterns(rects, PrivacyMaskStyle.mosaic);
      final grid = (await ImageMaskRenderer.buildTextures(patterns)).single;
      var hasDarkTile = false;
      var hasBrightTile = false;
      for (var i = 0; i < grid.rgba.length; i += 4) {
        final r = grid.rgba[i];
        if (r < 60) hasDarkTile = true;
        if (r > 70 && r < 250) hasBrightTile = true;
      }
      expect(hasDarkTile, isTrue, reason: '预览网格不应全被截断成纯白');
      expect(hasBrightTile, isTrue, reason: '预览网格应有明暗反差');

      final out = await ImageMaskRenderer.render(
        imageBytes: png16,
        rects: rects,
        style: PrivacyMaskStyle.mosaic,
        encodePng: false,
      );
      final decoded = img.decodeImage(out)!;
      var minR = 255;
      var maxR = 0;
      for (var y = 20; y < 60; y++) {
        for (var x = 15; x < 105; x++) {
          final r = decoded.getPixel(x, y).r.toInt();
          if (r < minR) minR = r;
          if (r > maxR) maxR = r;
        }
      }
      expect(minR, greaterThan(10), reason: '导出马赛克不应坍缩成纯黑 0');
      expect(maxR, greaterThan(70), reason: '导出马赛克应保留清晰亮暗像素颗粒');
    });

    for (final style in syntheticStyles) {
      test('$style 完整覆盖透明度、四角、相邻和嵌套选区，选区外不变', () async {
        const rects = [
          Rect.fromLTRB(-1, 4.8, 80.2, 40.1),
          Rect.fromLTRB(10, 10, 70, 34),
          Rect.fromLTRB(81, 4, 120, 41),
          Rect.fromLTRB(119, 46, 121, 47),
        ];
        bool inside(int x, int y) =>
            (y >= 4 && y < 41) || (x == 119 && y == 46);
        Uint8List sample(bool alt) {
          final image = img.Image(width: 120, height: 48, numChannels: 4);
          for (final p in image) {
            if (!inside(p.x, p.y)) {
              p.setRgba(25, 35, 40, 255);
            } else if (alt) {
              p.setRgba(245, 220, 210, 255);
            } else {
              p.setRgba(p.x, p.y, 40, p.x.isEven ? 255 : 0);
            }
          }
          return img.encodePng(image);
        }

        final a = sample(false);
        final b = sample(true);
        final first = (await PrivacyMaskSampler.prepare(a))
            .patterns(rects, style);
        final second = (await PrivacyMaskSampler.prepare(b))
            .patterns(rects, style);
        expect(first, second);
        expect(first, hasLength(4));

        for (final png in [true, false]) {
          Future<Uint8List> render(Uint8List bytes) => ImageMaskRenderer.render(
            imageBytes: bytes,
            rects: rects,
            style: style,
            encodePng: png,
          );
          final out = await render(a);
          expect(out, orderedEquals(await render(b)));
          if (!png) continue;
          final image = img.decodeImage(out)!;
          for (final p in image) {
            expect(p.a, 255, reason: '像素 (${p.x}, ${p.y}) 仍透明');
            if (!inside(p.x, p.y)) expect((p.r, p.g, p.b), (25, 35, 40));
          }
        }
      });

      test('$style 长截图取色避开重叠选区，预览纹理与导出一致', () async {
        final image = img.Image(width: 320, height: 3200);
        img.fill(image, color: img.ColorRgb8(24, 36, 48));
        // 白块占下框上边和左右各一半。若采样点落在上框内，底色会变白。
        img.fillRect(
          image,
          x1: 0,
          y1: 3000,
          x2: 159,
          y2: 3026,
          color: img.ColorRgb8(255, 255, 255),
        );
        final png = img.encodePng(image);
        const rects = [
          Rect.fromLTWH(0, 3000, 160, 27),
          Rect.fromLTWH(9, 3011, 128, 32),
        ];
        final patterns = (await PrivacyMaskSampler.prepare(png))
            .patterns(rects, style);
        expect(patterns.last.background, (24, 36, 48));
        final texture = (await ImageMaskRenderer.buildTextures(patterns)).last;
        final out = await ImageMaskRenderer.render(
          imageBytes: png,
          rects: rects,
          style: style,
        );
        final decoded = img.decodeImage(out)!;
        final shades = <num>{};
        for (var y = 0; y < 32; y++) {
          for (var x = 0; x < 128; x++) {
            final offset =
                ((y * texture.height ~/ 32) * texture.width +
                    x * texture.width ~/ 128) *
                4;
            final p = decoded.getPixel(9 + x, 3011 + y);
            expect(
              (p.r, p.g, p.b, p.a),
              (
                texture.rgba[offset],
                texture.rgba[offset + 1],
                texture.rgba[offset + 2],
                255,
              ),
            );
            shades.add(p.r);
          }
        }
        if (style == PrivacyMaskStyle.mosaic) {
          expect(shades.length, inInclusiveRange(3, 16));
        } else {
          expect(shades.length, greaterThan(16));
        }
      });
    }
  });
}
