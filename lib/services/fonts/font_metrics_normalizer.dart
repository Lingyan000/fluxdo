import 'dart:math' as math;
import 'dart:typed_data';

/// 运行时归一化 OpenType 字体垂直度量（内存副本，不修改磁盘原文件）。
///
/// 部分开源 CJK 字体（如思源黑体 OTF）为容纳高音调拉丁字符，将
/// `hhea.ascender` 设到 `1.16 em` 以上，且未开启 `OS/2.USE_TYPO_METRICS`，
/// 而汉字仍绘于 `sTypoAscender ~ sTypoDescender`（如 `0.88 ~ -0.12 em`）。
/// 这会导致行盒顶部多出约 `0.28 em` 空白，在 Flutter 居中排布时文字整体
/// 下沉、与图标视觉错位。
///
/// 本工具按 OpenType 表数据自动判定此类虚高上沿，在送入 `FontLoader` 前
/// 将 `hhea` 与 `OS/2` 排版度量对称收紧到 `sTypo` 几何中心附近，并更新表
/// 校验和与 `head.checkSumAdjustment`，兼顾五端排版引擎且不写字体名白名单。
abstract final class FontMetricsNormalizer {
  static const int _kUseTypoMetricsBit = 0x0080;
  static const int _kHeadChecksumMagic = 0xB1B0AFBA;

  /// `hhea.ascender` 超出 `OS/2.sTypoAscender` 超过此比例（相对 unitsPerEm）
  /// 时视为上沿虚高。常见正常字体（OPPO Sans 0.078、MiSans 0.154、霞鹜文楷
  /// 0.048）均低于该阈值，思源黑体（0.280）会被精准识别。
  static const double _kAscenderInflationThreshold = 0.20;

  /// 以 `sTypo` 几何中心为基准，上下对称扩展的缓冲比例（相对 unitsPerEm），
  /// 在保持汉字视觉居中的同时为拉丁下延（g/p/q/y）与声调留出空间。
  static const double _kSymmetricPadRatio = 0.08;

  /// 原地检查并归一化 [bytes] 中的垂直度量，返回是否发生了修改。
  static bool normalizeIfNeeded(Uint8List bytes) {
    if (bytes.length < 12) return false;
    final view = ByteData.sublistView(bytes);
    final sfnt = view.getUint32(0, Endian.big);
    // 仅处理单字体 TrueType / OpenType（0x00010000 / 'OTTO' / 'true'）。
    if (sfnt != 0x00010000 && sfnt != 0x4F54544F && sfnt != 0x74727565) {
      return false;
    }

    final numTables = view.getUint16(4, Endian.big);
    if (12 + numTables * 16 > bytes.length) return false;

    _TableRecord? head;
    _TableRecord? hhea;
    _TableRecord? os2;
    for (var i = 0; i < numTables; i++) {
      final recOff = 12 + i * 16;
      final tag = view.getUint32(recOff, Endian.big);
      final checksum = view.getUint32(recOff + 4, Endian.big);
      final offset = view.getUint32(recOff + 8, Endian.big);
      final length = view.getUint32(recOff + 12, Endian.big);
      if (offset + length > bytes.length) continue;
      if (tag == 0x68656164 /* head */ ) {
        head = _TableRecord(recOff, checksum, offset, length);
      } else if (tag == 0x68686561 /* hhea */ ) {
        hhea = _TableRecord(recOff, checksum, offset, length);
      } else if (tag == 0x4F532F32 /* OS/2 */ ) {
        os2 = _TableRecord(recOff, checksum, offset, length);
      }
    }

    if (head == null || hhea == null || os2 == null) return false;
    if (head.length < 54 || hhea.length < 36 || os2.length < 78) return false;

    final unitsPerEm = view.getUint16(head.offset + 18, Endian.big);
    if (unitsPerEm == 0) return false;

    final hheaAsc = view.getInt16(hhea.offset + 4, Endian.big);
    final hheaDesc = view.getInt16(hhea.offset + 6, Endian.big);

    final os2Version = view.getUint16(os2.offset, Endian.big);
    final fsSelection = view.getUint16(os2.offset + 62, Endian.big);
    final typoAsc = view.getInt16(os2.offset + 68, Endian.big);
    final typoDesc = view.getInt16(os2.offset + 70, Endian.big);

    // 已启用 USE_TYPO_METRICS（v4+）时，各现代排版引擎已采用 typo 度量。
    final usesTypoMetrics =
        os2Version >= 4 && (fsSelection & _kUseTypoMetricsBit) != 0;
    if (usesTypoMetrics) return false;
    if (typoAsc <= 0 || typoDesc >= 0) return false;

    final inflation = (hheaAsc - typoAsc) / unitsPerEm;
    if (inflation <= _kAscenderInflationThreshold) return false;

    final pad = (unitsPerEm * _kSymmetricPadRatio).round();
    final newAsc = math.min(hheaAsc, typoAsc + pad);
    final newDesc = math.max(hheaDesc, typoDesc - pad);

    var totalDelta = 0;

    // 1. 更新 hhea（CoreText 及未启用 USE_TYPO_METRICS 的 FreeType/Skia）。
    final oldHheaSum = _tableChecksum(bytes, hhea.offset, hhea.length);
    view.setInt16(hhea.offset + 4, newAsc, Endian.big);
    view.setInt16(hhea.offset + 6, newDesc, Endian.big);
    view.setInt16(hhea.offset + 8, 0, Endian.big); // lineGap
    final newHheaSum = _tableChecksum(bytes, hhea.offset, hhea.length);
    view.setUint32(hhea.recordOffset + 4, newHheaSum, Endian.big);
    totalDelta =
        (totalDelta +
            (newHheaSum - oldHheaSum) +
            (newHheaSum - hhea.checksum)) &
        0xFFFFFFFF;

    // 2. 更新 OS/2（DirectWrite 及启用 USE_TYPO_METRICS 的 FreeType/Skia）。
    // v3 与 v4 的 96 字节结构完全一致，v4 额外定义 fsSelection bit 7。
    final oldOs2Sum = _tableChecksum(bytes, os2.offset, os2.length);
    if (os2Version == 3 && os2.length >= 96) {
      view.setUint16(os2.offset, 4, Endian.big);
    }
    if (os2Version >= 3 && os2.length >= 96) {
      view.setUint16(
        os2.offset + 62,
        fsSelection | _kUseTypoMetricsBit,
        Endian.big,
      );
    }
    view.setInt16(os2.offset + 68, newAsc, Endian.big);
    view.setInt16(os2.offset + 70, newDesc, Endian.big);
    view.setInt16(os2.offset + 72, 0, Endian.big); // sTypoLineGap
    final newOs2Sum = _tableChecksum(bytes, os2.offset, os2.length);
    view.setUint32(os2.recordOffset + 4, newOs2Sum, Endian.big);
    totalDelta =
        (totalDelta +
            (newOs2Sum - oldOs2Sum) +
            (newOs2Sum - os2.checksum)) &
        0xFFFFFFFF;

    // 3. 增量更新 head.checkSumAdjustment（head 目录校验和按 adjustment=0 计算，无需改）。
    final oldAdj = view.getUint32(head.offset + 8, Endian.big);
    final newAdj = (oldAdj - totalDelta) & 0xFFFFFFFF;
    view.setUint32(head.offset + 8, newAdj, Endian.big);

    return true;
  }

  /// 计算 OpenType 表 32 位大端无符号和（末尾不足 4 字节按 0 填充）。
  static int _tableChecksum(Uint8List bytes, int offset, int length) {
    var sum = 0;
    final end = offset + length;
    var i = offset;
    while (i + 4 <= end) {
      final word =
          (bytes[i] << 24) |
          (bytes[i + 1] << 16) |
          (bytes[i + 2] << 8) |
          bytes[i + 3];
      sum = (sum + word) & 0xFFFFFFFF;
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

  /// 计算整文件校验和（有效 OpenType 文件应等于 `0xB1B0AFBA`），供测试验证。
  static int fullFileChecksum(Uint8List bytes) =>
      _tableChecksum(bytes, 0, bytes.length);

  static int get headChecksumMagic => _kHeadChecksumMagic;
}

class _TableRecord {
  const _TableRecord(this.recordOffset, this.checksum, this.offset, this.length);

  final int recordOffset;
  final int checksum;
  final int offset;
  final int length;
}
