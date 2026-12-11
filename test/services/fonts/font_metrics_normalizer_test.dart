import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/services/fonts/font_metrics_normalizer.dart';

/// 构造一个带合法表目录、表校验和与 `head.checkSumAdjustment` 的最小 OpenType 字体。
Uint8List _buildMinimalFont({
  int sfnt = 0x4F54544F, // 'OTTO'
  int unitsPerEm = 1000,
  required int hheaAsc,
  required int hheaDesc,
  int hheaGap = 0,
  int os2Version = 3,
  int fsSelection = 0,
  required int typoAsc,
  required int typoDesc,
  int typoGap = 0,
  int winAsc = 1160,
  int winDesc = 288,
}) {
  // 目录区：12 + 3 * 16 = 60 字节（4 字节对齐）
  // head: 54 字节 → 补齐到 56 字节（offset 60）
  // hhea: 36 字节（offset 116）
  // OS/2: 96 字节（offset 152）
  const headOff = 60;
  const headLen = 54;
  const hheaOff = 116;
  const hheaLen = 36;
  const os2Off = 152;
  const os2Len = 96;
  const totalLen = os2Off + os2Len;

  final bytes = Uint8List(totalLen);
  final view = ByteData.sublistView(bytes);

  // Offset table
  view.setUint32(0, sfnt, Endian.big);
  view.setUint16(4, 3, Endian.big); // numTables

  // head
  view.setUint16(headOff + 18, unitsPerEm, Endian.big);

  // hhea
  view.setInt16(hheaOff + 4, hheaAsc, Endian.big);
  view.setInt16(hheaOff + 6, hheaDesc, Endian.big);
  view.setInt16(hheaOff + 8, hheaGap, Endian.big);

  // OS/2
  view.setUint16(os2Off, os2Version, Endian.big);
  view.setUint16(os2Off + 62, fsSelection, Endian.big);
  view.setInt16(os2Off + 68, typoAsc, Endian.big);
  view.setInt16(os2Off + 70, typoDesc, Endian.big);
  view.setInt16(os2Off + 72, typoGap, Endian.big);
  view.setUint16(os2Off + 74, winAsc, Endian.big);
  view.setUint16(os2Off + 76, winDesc, Endian.big);

  int sumRange(int off, int len) {
    var sum = 0;
    final end = off + len;
    var i = off;
    while (i + 4 <= end) {
      final w =
          (bytes[i] << 24) |
          (bytes[i + 1] << 16) |
          (bytes[i + 2] << 8) |
          bytes[i + 3];
      sum = (sum + w) & 0xFFFFFFFF;
      i += 4;
    }
    if (i < end) {
      var tail = 0;
      for (var shift = 24; i < end; i++, shift -= 8) {
        tail |= bytes[i] << shift;
      }
      sum = (sum + tail) & 0xFFFFFFFF;
    }
    return sum;
  }

  void writeRecord(int index, int tag, int off, int len) {
    final r = 12 + index * 16;
    view.setUint32(r, tag, Endian.big);
    view.setUint32(r + 4, sumRange(off, len), Endian.big);
    view.setUint32(r + 8, off, Endian.big);
    view.setUint32(r + 12, len, Endian.big);
  }

  writeRecord(0, 0x4F532F32 /* OS/2 */, os2Off, os2Len);
  writeRecord(1, 0x68656164 /* head */, headOff, headLen);
  writeRecord(2, 0x68686561 /* hhea */, hheaOff, hheaLen);

  final rawTotal = FontMetricsNormalizer.fullFileChecksum(bytes);
  final adj = (FontMetricsNormalizer.headChecksumMagic - rawTotal) & 0xFFFFFFFF;
  view.setUint32(headOff + 8, adj, Endian.big);
  return bytes;
}

void main() {
  test('思源黑体类上沿虚高字体触发对称归一化，并保持 OpenType 校验和合法', () {
    final font = _buildMinimalFont(
      hheaAsc: 1160,
      hheaDesc: -288,
      os2Version: 3,
      fsSelection: 0x0000,
      typoAsc: 880,
      typoDesc: -120,
      winAsc: 1160,
      winDesc: 288,
    );
    expect(
      FontMetricsNormalizer.fullFileChecksum(font),
      FontMetricsNormalizer.headChecksumMagic,
    );

    final changed = FontMetricsNormalizer.normalizeIfNeeded(font);
    expect(changed, isTrue);

    final view = ByteData.sublistView(font);
    // hhea 收紧为对称的 960 / -200 / 0（保持中心 +380 不变）
    expect(view.getInt16(116 + 4, Endian.big), 960);
    expect(view.getInt16(116 + 6, Endian.big), -200);
    expect(view.getInt16(116 + 8, Endian.big), 0);

    // OS/2 升至 v4 并开启 USE_TYPO_METRICS，同步 sTypo，保留 usWin 防裁切
    expect(view.getUint16(152, Endian.big), 4);
    expect(view.getUint16(152 + 62, Endian.big) & 0x0080, 0x0080);
    expect(view.getInt16(152 + 68, Endian.big), 960);
    expect(view.getInt16(152 + 70, Endian.big), -200);
    expect(view.getInt16(152 + 72, Endian.big), 0);
    expect(view.getUint16(152 + 74, Endian.big), 1160);
    expect(view.getUint16(152 + 76, Endian.big), 288);

    // 整文件校验和依然精确等于 0xB1B0AFBA
    expect(
      FontMetricsNormalizer.fullFileChecksum(font),
      FontMetricsNormalizer.headChecksumMagic,
    );

    // 幂等性：再次执行不重复修改
    expect(FontMetricsNormalizer.normalizeIfNeeded(font), isFalse);
  });

  test('垂直度量正常的字体（OPPO Sans / MiSans / 阿里妈妈方圆体）原样跳过', () {
    // OPPO Sans 4.0 / vivo Sans：0.928 - 0.850 = 0.078 <= 0.20
    final oppo = _buildMinimalFont(
      sfnt: 0x00010000,
      hheaAsc: 928,
      hheaDesc: -244,
      os2Version: 4,
      fsSelection: 0x0000,
      typoAsc: 850,
      typoDesc: -150,
    );
    final oppoSnapshot = Uint8List.fromList(oppo);
    expect(FontMetricsNormalizer.normalizeIfNeeded(oppo), isFalse);
    expect(oppo, oppoSnapshot);

    // MiSans VF：1.044 - 0.890 = 0.154 <= 0.20
    final miSans = _buildMinimalFont(
      sfnt: 0x00010000,
      hheaAsc: 1044,
      hheaDesc: -282,
      os2Version: 4,
      fsSelection: 0x0000,
      typoAsc: 890,
      typoDesc: -110,
    );
    expect(FontMetricsNormalizer.normalizeIfNeeded(miSans), isFalse);

    // 已启用 USE_TYPO_METRICS（v4+）的字体直接跳过
    final typoEnabled = _buildMinimalFont(
      sfnt: 0x00010000,
      hheaAsc: 1160,
      hheaDesc: -288,
      os2Version: 4,
      fsSelection: 0x0080,
      typoAsc: 850,
      typoDesc: -150,
    );
    expect(FontMetricsNormalizer.normalizeIfNeeded(typoEnabled), isFalse);
  });

  test('截断、损坏或非字体数据安全跳过不抛异常', () {
    expect(FontMetricsNormalizer.normalizeIfNeeded(Uint8List(0)), isFalse);
    expect(
      FontMetricsNormalizer.normalizeIfNeeded(Uint8List.fromList([1, 2, 3, 4])),
      isFalse,
    );
    final bogus = Uint8List(64);
    expect(FontMetricsNormalizer.normalizeIfNeeded(bogus), isFalse);
  });
}
