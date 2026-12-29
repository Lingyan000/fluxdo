part of 'icon_painters.dart';

/// 编辑工具使用相同的字高、横线与端点。字母保留各自的字重和倾角。
abstract final class EditorGlyph {
  // 模式入口用排版符号和 Markdown 标记，把代码括号留给行内代码。
  static final richText = IconGlyph.outline(
    Path()
      ..moveTo(2.08, 19.3)
      ..lineTo(7.37, 4.7)
      ..lineTo(12.66, 19.3)
      ..moveTo(3.9, 14.33)
      ..lineTo(10.84, 14.33)
      ..moveTo(13.15, 5.75)
      ..lineTo(21.92, 5.75)
      ..moveTo(14.65, 12)
      ..lineTo(21.92, 12)
      ..moveTo(16.5, 18.25)
      ..lineTo(21.92, 18.25),
    width: 1.84,
  );
  // M 的右竖同时作为向下箭头的主干。
  static final markdownMode = IconGlyph.outline(
    Path()
      ..moveTo(3.24, 19.14)
      ..lineTo(3.24, 5.47)
      ..quadraticBezierTo(3.24, 4.46, 4.04, 5.46)
      ..lineTo(10.4, 13.2)
      ..lineTo(16.76, 5.46)
      ..quadraticBezierTo(17.56, 4.46, 17.56, 5.47)
      ..lineTo(17.56, 19.3)
      ..moveTo(13.86, 15.57)
      ..lineTo(17.56, 19.3)
      ..lineTo(21.26, 15.57),
    width: 1.99,
  );

  static final bold = IconGlyph.outline(
    Path()
      ..moveTo(6.65, 3.95)
      ..lineTo(12.6, 3.95)
      ..cubicTo(18.73, 3.95, 18.73, 11.54, 12.6, 11.54)
      ..lineTo(6.65, 11.54)
      ..moveTo(12.6, 11.54)
      ..cubicTo(20.14, 11.54, 20.14, 20.05, 12.6, 20.05)
      ..lineTo(6.65, 20.05)
      ..lineTo(6.65, 3.95),
    width: 2.54,
  );
  static final italic = IconGlyph.outline(
    Path()
      ..moveTo(10.47, 4.05)
      ..lineTo(18.08, 4.05)
      ..moveTo(5.92, 19.95)
      ..lineTo(13.53, 19.95)
      ..moveTo(14.27, 4.05)
      ..lineTo(9.73, 19.95),
    width: 2.02,
  );
  static final underline = IconGlyph.outline(
    Path()
      ..moveTo(6.27, 3.55)
      ..lineTo(6.27, 10.45)
      ..cubicTo(6.27, 18.1, 17.73, 18.1, 17.73, 10.45)
      ..lineTo(17.73, 3.55)
      ..moveTo(4.73, 20.43)
      ..lineTo(19.27, 20.43),
    width: 1.92,
  );
  static final strikethrough = IconGlyph.outline(
    Path()
      ..moveTo(17.41, 6.48)
      ..cubicTo(15.2, 2.4, 6.56, 2.91, 6.56, 7.52)
      ..quadraticBezierTo(6.56, 8.42, 7.21, 9.14)
      ..moveTo(2.75, 12)
      ..lineTo(21.25, 12)
      ..moveTo(16.8, 14.87)
      ..cubicTo(20.07, 19.51, 9.65, 22.78, 6.11, 17.41),
    width: 1.92,
  );
  static final heading = IconGlyph.outline(
    Path()
      ..moveTo(5.37, 4.1)
      ..lineTo(5.37, 19.9)
      ..moveTo(18.63, 4.1)
      ..lineTo(18.63, 19.9)
      ..moveTo(5.37, 12)
      ..lineTo(18.63, 12),
    width: 2.08,
  );
  static final quote = IconGlyph.figure(
    _group([
      for (final x in [3.04, 13.67])
        Path()
          ..moveTo(x + 1.86, 5.33)
          ..lineTo(x + 5.43, 5.33)
          ..quadraticBezierTo(x + 7.29, 5.33, x + 7.29, 7.19)
          ..lineTo(x + 7.29, 11.48)
          ..quadraticBezierTo(x + 7.29, 16.19, x + 2.03, 18.67)
          ..quadraticBezierTo(x + 4.09, 15.69, x + 4.09, 12.72)
          ..lineTo(x + 1.86, 12.72)
          ..quadraticBezierTo(x, 12.72, x, 10.86)
          ..lineTo(x, 7.19)
          ..quadraticBezierTo(x, 5.33, x + 1.86, 5.33)
          ..close(),
    ]),
    width: 1.72,
  );
  static final clearFormat = IconGlyph.figure(
    Path()
      ..moveTo(8.21, 20.12)
      ..lineTo(3.1, 15.01)
      ..quadraticBezierTo(1.78, 13.69, 3.1, 12.37)
      ..lineTo(11.96, 3.51)
      ..quadraticBezierTo(13.28, 2.19, 14.6, 3.51)
      ..lineTo(20.03, 8.94)
      ..quadraticBezierTo(21.35, 10.26, 20.03, 11.58)
      ..lineTo(11.49, 20.12),
    detail: Path()
      ..moveTo(6.54, 8.93)
      ..lineTo(14.61, 17),
    line: Path()
      ..moveTo(8.21, 20.12)
      ..lineTo(21.38, 20.12),
  );
  // 同一组斜纹放在文字行内或边框里，区分遮住几个字和遮住整块内容。
  static final inlineSpoiler = _spoiler(
    text: Path()
      ..moveTo(3.2, 5.36)
      ..lineTo(20.8, 5.36)
      ..moveTo(3.2, 12)
      ..lineTo(7.1, 12)
      ..moveTo(3.2, 18.64)
      ..lineTo(15.1, 18.64),
    centerX: 15.91,
    height: 4.19,
    spacing: 3.96,
  );
  static final blockSpoiler = _spoiler(centerX: 12, height: 6.11, spacing: 4);

  static IconGlyph _spoiler({
    Path? text,
    required double centerX,
    required double height,
    required double spacing,
  }) {
    final stripes = Path();
    for (var i = -1; i <= 1; i++) {
      final x = centerX + i * spacing;
      stripes
        ..moveTo(x - height / 4, 12 + height / 2)
        ..lineTo(x + height / 4, 12 - height / 2);
    }
    // 行内只填充遮挡文字的部分，整块剧透填满外框。两种状态都保留斜纹。
    return IconGlyph._(
      text == null ? _box(2.35, 4.08, 21.65, 19.92, 3.52) : null,
      stroke: 1.68,
      line: text,
      selectedLineWeight: 1.68,
      fillShape: text == null ? null : _box(9.02, 8.12, 22.8, 15.88, 1.8),
      detail: stripes,
      inside: 1.69,
    );
  }

  static final highlight = IconGlyph.figure(
    Path()
      ..moveTo(4.86, 14.09)
      ..lineTo(15.92, 3.03)
      ..quadraticBezierTo(17.06, 1.89, 18.2, 3.03)
      ..lineTo(21, 5.83)
      ..quadraticBezierTo(22.14, 6.97, 21, 8.11)
      ..lineTo(9.94, 19.17)
      ..close(),
    detail: Path()
      ..moveTo(7.61, 11.34)
      ..lineTo(12.69, 16.42),
    line: Path()
      ..moveTo(6.07, 15.3)
      ..lineTo(2.69, 18.68)
      ..lineTo(5.34, 21.33)
      ..lineTo(8.72, 17.95)
      ..moveTo(12, 21)
      ..lineTo(21, 21),
  );
  static final attachment = IconGlyph.outline(
    Path()
      ..moveTo(20.78, 10.97)
      ..lineTo(12.71, 19.04)
      ..cubicTo(7.4, 24.35, -.26, 16.69, 5.05, 11.38)
      ..lineTo(13.01, 3.42)
      ..cubicTo(16.74, -.31, 22.05, 5, 18.32, 8.73)
      ..lineTo(10.33, 16.72)
      ..cubicTo(8.36, 18.69, 5.59, 15.92, 7.56, 13.95)
      ..lineTo(14.86, 6.65),
  );
  static final video = IconGlyph.figure(
    _box(2.27, 5.05, 15.82, 18.95, 3.12),
    line: Path()
      ..moveTo(15.82, 9.81)
      ..lineTo(20.34, 6.75)
      ..quadraticBezierTo(21.74, 5.8, 21.74, 7.49)
      ..lineTo(21.74, 16.51)
      ..quadraticBezierTo(21.74, 18.2, 20.34, 17.25)
      ..lineTo(15.82, 14.19),
  );
  static final audio = IconGlyph.outline(
    Path()
      ..moveTo(2.97, 10.02)
      ..lineTo(2.97, 13.98)
      ..moveTo(7.49, 6.81)
      ..lineTo(7.49, 17.19)
      ..moveTo(12, 3.17)
      ..lineTo(12, 20.83)
      ..moveTo(16.51, 7.78)
      ..lineTo(16.51, 16.22)
      ..moveTo(21.03, 10.02)
      ..lineTo(21.03, 13.98),
    width: 2.06,
  );
  static final microphone = IconGlyph.figure(
    _box(8.49, 2.26, 15.51, 14.49, 3.51),
    line: Path()
      ..moveTo(4.92, 10.66)
      ..cubicTo(4.92, 20.09, 19.08, 20.09, 19.08, 10.66)
      ..moveTo(12, 17.75)
      ..lineTo(12, 21.84),
  );
  static final numberedList = IconGlyph.outline(
    Path()
      ..moveTo(3.08, 5.63)
      ..lineTo(5.05, 4.06)
      ..lineTo(5.05, 9.81)
      ..moveTo(2.73, 15.47)
      ..cubicTo(3.2, 13.29, 7.21, 13.71, 6.34, 16.3)
      ..quadraticBezierTo(6.1, 17.17, 2.72, 20.04)
      ..lineTo(6.85, 20.04)
      ..moveTo(10.86, 6.96)
      ..lineTo(21.44, 6.96)
      ..moveTo(10.86, 17.08)
      ..lineTo(21.44, 17.08),
  );
  static final indent = _indent(true);
  static final outdent = _indent(false);
  static IconGlyph _indent(bool inward) => IconGlyph.outline(
    Path()
      ..moveTo(3, 4.37)
      ..lineTo(21, 4.37)
      ..moveTo(3, 19.63)
      ..lineTo(21, 19.63)
      ..moveTo(11.3, 9.46)
      ..lineTo(21, 9.46)
      ..moveTo(11.3, 14.54)
      ..lineTo(21, 14.54)
      ..moveTo(inward ? 3.36 : 6.71, 8.84)
      ..lineTo(inward ? 6.71 : 3.36, 12)
      ..lineTo(inward ? 3.36 : 6.71, 15.16),
  );
  static final superscript = _script(0);
  static final subscript = _script(11.24);
  static IconGlyph _script(double dy) => IconGlyph.outline(
    Path()
      ..moveTo(3.23, 7.35)
      ..lineTo(12.18, 18.5)
      ..moveTo(12.18, 7.35)
      ..lineTo(3.23, 18.5)
      ..moveTo(15.93, 4.74 + dy)
      ..cubicTo(16.36, 2.06 + dy, 21.91, 2.29 + dy, 20.33, 5.73 + dy)
      ..lineTo(15.9, 9.69 + dy)
      ..lineTo(20.83, 9.69 + dy),
  );
  static final textSmall = _fontSize(false);
  static final textLarge = _fontSize(true);
  static IconGlyph _fontSize(bool increase) {
    final path = Path()
      ..moveTo(2.04, 19.54)
      ..lineTo(8.22, 4.54)
      ..lineTo(14.4, 19.54)
      ..moveTo(4.21, 14.26)
      ..lineTo(12.23, 14.26)
      ..moveTo(15.09, 8.46)
      ..lineTo(21.85, 8.46);
    if (increase) {
      path
        ..moveTo(18.47, 5.08)
        ..lineTo(18.47, 11.84);
    }
    return IconGlyph.outline(path, width: 1.8);
  }

  static final note = IconGlyph.figure(
    Path()
      ..moveTo(3.22, 6.24)
      ..quadraticBezierTo(3.22, 3.22, 6.24, 3.22)
      ..lineTo(17.76, 3.22)
      ..quadraticBezierTo(20.78, 3.22, 20.78, 6.24)
      ..lineTo(20.78, 14.12)
      ..lineTo(14.12, 20.78)
      ..lineTo(6.24, 20.78)
      ..quadraticBezierTo(3.22, 20.78, 3.22, 17.76)
      ..close(),
    detail: Path()
      ..moveTo(14.12, 20.78)
      ..lineTo(14.12, 16.26)
      ..quadraticBezierTo(14.12, 14.12, 16.26, 14.12)
      ..lineTo(20.78, 14.12)
      ..moveTo(7.41, 8.04)
      ..lineTo(16.49, 8.04)
      ..moveTo(7.41, 12.36)
      ..lineTo(11.42, 12.36),
  );
  static IconGlyph _clipboard({Path? detail}) => IconGlyph.figure(
    Path()
      ..moveTo(8.25, 4.35)
      ..lineTo(6.67, 4.35)
      ..quadraticBezierTo(4.12, 4.35, 4.12, 6.9)
      ..lineTo(4.12, 18.97)
      ..quadraticBezierTo(4.12, 21.52, 6.67, 21.52)
      ..lineTo(17.33, 21.52)
      ..quadraticBezierTo(19.88, 21.52, 19.88, 18.97)
      ..lineTo(19.88, 6.9)
      ..quadraticBezierTo(19.88, 4.35, 17.33, 4.35)
      ..lineTo(15.75, 4.35),
    line: _box(8.25, 2.23, 15.75, 6.48, 1.95),
    detail: detail,
  );
  static final clipboard = _clipboard(
    detail: Path()
      ..moveTo(8.45, 11.27)
      ..lineTo(15.55, 11.27)
      ..moveTo(8.45, 15.55)
      ..lineTo(13.6, 15.55),
  );
  static final poll = IconGlyph.figure(
    _box(2.87, 2.87, 21.13, 21.13, 3.92),
    detail: Path()
      ..moveTo(7.69, 16.23)
      ..lineTo(7.69, 12.23)
      ..moveTo(12, 16.23)
      ..lineTo(12, 7.12)
      ..moveTo(16.31, 16.23)
      ..lineTo(16.31, 10.06),
    width: 1.76,
  );
  static final insertBlock = IconGlyph.figure(
    _box(2.87, 2.87, 21.13, 21.13, 3.92),
    detail: Path()
      ..moveTo(7.56, 12)
      ..lineTo(16.44, 12)
      ..moveTo(12, 7.56)
      ..lineTo(12, 16.44),
  );
  static final table = IconGlyph.figure(
    _box(2.54, 3.76, 21.46, 20.24, 2.82),
    detail: Path()
      ..moveTo(2.54, 9.03)
      ..lineTo(21.46, 9.03)
      ..moveTo(8.85, 9.03)
      ..lineTo(8.85, 20.24)
      ..moveTo(15.15, 9.03)
      ..lineTo(15.15, 20.24),
  );
  static final tableRows = IconGlyph.figure(
    _box(2.54, 3.76, 21.46, 20.24, 2.82),
    detail: Path()
      ..moveTo(2.54, 9.24)
      ..lineTo(21.46, 9.24)
      ..moveTo(2.54, 14.76)
      ..lineTo(21.46, 14.76),
  );
  static final formula = IconGlyph.outline(
    Path()
      ..moveTo(18.84, 7.04)
      ..lineTo(18.84, 4.08)
      ..lineTo(5.52, 4.08)
      ..lineTo(12.73, 12)
      ..lineTo(5.52, 19.92)
      ..lineTo(18.84, 19.92)
      ..lineTo(18.84, 16.96),
    width: 1.86,
  );
  static final braces = IconGlyph.outline(
    _group([
      for (final d in [-1.0, 1.0])
        Path()
          ..moveTo(12 + d * 3.04, 3.46)
          ..cubicTo(12 + d * 10, 3.46, 12 + d * 3.38, 12, 12 + d * 9.58, 12)
          ..cubicTo(
            12 + d * 3.38,
            12,
            12 + d * 10,
            20.54,
            12 + d * 3.04,
            20.54,
          ),
    ]),
    width: 1.86,
  );
  static final horizontalRule = IconGlyph.outline(
    Path()
      ..moveTo(2.28, 12)
      ..lineTo(21.72, 12)
      ..moveTo(5.65, 5.2)
      ..lineTo(18.35, 5.2)
      ..moveTo(5.65, 18.8)
      ..lineTo(18.35, 18.8),
  );
  static final details = IconGlyph.figure(
    _disc(12, 12, 9.11),
    detail: Path()
      ..moveTo(8.15, 10.79)
      ..lineTo(12, 14.52)
      ..lineTo(15.85, 10.79),
  );
  static final flowchart = IconGlyph.figure(
    _group([
      _box(2.28, 3.61, 9.31, 10.05, 1.56),
      _box(14.69, 3.61, 21.72, 10.05, 1.56),
      _box(14.69, 13.95, 21.72, 20.39, 1.56),
    ]),
    line: Path()
      ..moveTo(9.31, 6.83)
      ..lineTo(14.69, 6.83)
      ..moveTo(5.8, 10.05)
      ..lineTo(5.8, 14.63)
      ..quadraticBezierTo(5.8, 17.17, 8.34, 17.17)
      ..lineTo(14.69, 17.17),
  );

  // 代码块、引用卡和公式块共用外框，在固定工具栏中与行内操作区分。
  static Path _blockFrame() => _box(2.19, 4.14, 21.81, 19.86, 3.02);

  static final codeBlock = IconGlyph.figure(
    _blockFrame(),
    detail: Path()
      ..moveTo(9.7, 8.95)
      ..lineTo(6.63, 12)
      ..lineTo(9.7, 15.05)
      ..moveTo(14.3, 8.95)
      ..lineTo(17.37, 12)
      ..lineTo(14.3, 15.05),
    width: 1.64,
  );

  static final quoteCard = IconGlyph.figure(
    _blockFrame(),
    width: 1.64,
    inlay: _group([
      for (final x in [6.64, 12.84])
        Path()
          ..moveTo(x + 1.1, 8.19)
          ..lineTo(x + 3.46, 8.19)
          ..quadraticBezierTo(x + 4.49, 8.19, x + 4.49, 9.26)
          ..lineTo(x + 4.49, 11.48)
          ..cubicTo(x + 4.49, 13.67, x + 3.29, 15.02, x + 1.7, 15.9)
          ..cubicTo(x + 1.24, 16.14, x + .75, 15.69, x + 1.03, 15.22)
          ..quadraticBezierTo(x + 2.13, 13.75, x + 2.13, 12.65)
          ..lineTo(x + 1.11, 12.65)
          ..quadraticBezierTo(x, 12.65, x, 11.54)
          ..lineTo(x, 9.3)
          ..quadraticBezierTo(x, 8.19, x + 1.1, 8.19)
          ..close(),
    ]),
  );

  static final formulaBlock = IconGlyph.figure(
    _blockFrame(),
    detail: Path()
      ..moveTo(15.65, 7.99)
      ..lineTo(8.37, 7.99)
      ..lineTo(12.23, 12)
      ..lineTo(8.37, 16.01)
      ..lineTo(15.65, 16.01),
    width: 1.64,
  );

  static final footnote = IconGlyph.outline(
    Path()
      ..moveTo(7.28, 3.82)
      ..lineTo(4.79, 3.82)
      ..quadraticBezierTo(3.43, 3.82, 3.43, 5.18)
      ..lineTo(3.43, 18.82)
      ..quadraticBezierTo(3.43, 20.18, 4.79, 20.18)
      ..lineTo(7.28, 20.18)
      ..moveTo(16.72, 3.82)
      ..lineTo(19.21, 3.82)
      ..quadraticBezierTo(20.57, 3.82, 20.57, 5.18)
      ..lineTo(20.57, 18.82)
      ..quadraticBezierTo(20.57, 20.18, 19.21, 20.18)
      ..lineTo(16.72, 20.18)
      ..moveTo(9.13, 10.05)
      ..lineTo(12.42, 7.64)
      ..lineTo(12.42, 16.1)
      ..moveTo(9.64, 16.1)
      ..lineTo(15.1, 16.1),
    width: 1.73,
  );

  static final tableOfContents = IconGlyph.outline(
    Path()
      ..moveTo(3.14, 4.66)
      ..lineTo(19.43, 4.66)
      ..moveTo(4.05, 9.01)
      ..lineTo(4.05, 16.89)
      ..quadraticBezierTo(4.05, 19.05, 6.21, 19.05)
      ..lineTo(8.22, 19.05)
      ..moveTo(4.05, 11.83)
      ..lineTo(8.22, 11.83)
      ..moveTo(12.38, 11.83)
      ..lineTo(20.94, 11.83)
      ..moveTo(12.38, 19.05)
      ..lineTo(18.98, 19.05),
  );

  static final dateTime =
      IconGlyph.figure(
        _box(2.54, 4.53, 19.72, 20.18, 3.05),
        detail: Path()
          ..moveTo(2.54, 9.21)
          ..lineTo(19.72, 9.21),
        line: Path()
          ..moveTo(7.3, 2.31)
          ..lineTo(7.3, 5.85)
          ..moveTo(15.16, 2.31)
          ..lineTo(15.16, 5.85),
        width: 1.63,
      ).withBadge(
        _disc(16.72, 16.89, 5.07)
          ..moveTo(16.72, 14.23)
          ..lineTo(16.72, 17.06)
          ..lineTo(18.58, 18.16),
        width: 1.56,
        cutout: _disc(16.72, 16.89, 6.95),
      );

  static final graphviz = IconGlyph.figure(
    _group([
      _disc(5.08, 11.94, 2.89),
      _disc(17.46, 5.35, 2.95),
      _disc(18.86, 18.16, 2.96),
    ]),
    line: Path()
      ..moveTo(7.66, 10.61)
      ..lineTo(14.82, 6.78)
      ..moveTo(7.74, 13.1)
      ..lineTo(16.2, 16.96)
      ..moveTo(17.77, 8.34)
      ..lineTo(18.53, 15.13),
    width: 1.67,
  );

  static final markdownSnippet = IconGlyph.figure(
    Path()
      ..moveTo(13.38, 2.63)
      ..lineTo(6.92, 2.63)
      ..quadraticBezierTo(4.01, 2.63, 4.01, 5.54)
      ..lineTo(4.01, 18.46)
      ..quadraticBezierTo(4.01, 21.37, 6.92, 21.37)
      ..lineTo(17.08, 21.37)
      ..quadraticBezierTo(19.99, 21.37, 19.99, 18.46)
      ..lineTo(19.99, 9.05)
      ..quadraticBezierTo(19.99, 8.04, 19.27, 7.32)
      ..lineTo(15.24, 3.31)
      ..quadraticBezierTo(14.56, 2.63, 13.38, 2.63)
      ..close(),
    detail: Path()
      ..moveTo(13.91, 2.96)
      ..lineTo(13.91, 7.11)
      ..quadraticBezierTo(13.91, 8.64, 15.44, 8.64)
      ..lineTo(19.58, 8.64)
      ..moveTo(8.26, 17.03)
      ..lineTo(8.26, 10.96)
      ..lineTo(11.98, 14.83)
      ..lineTo(15.7, 10.96)
      ..lineTo(15.7, 17.03),
    width: 1.57,
  );

  static final undoAction = _history(-1);
  static final redoAction = _history(1);
  static IconGlyph _history(double d) => IconGlyph.outline(
    Path()
      ..moveTo(12 + d * 3.08, 4.93)
      ..lineTo(12 + d * 9, 10.85)
      ..lineTo(12 + d * 3.08, 16.77)
      ..moveTo(12 + d * 9, 10.85)
      ..lineTo(12 - d * 1.67, 10.85)
      ..quadraticBezierTo(12 - d * 9, 10.85, 12 - d * 9, 18.98),
    width: 1.85,
  );
}
