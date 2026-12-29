part of 'icon_painters.dart';

/// 话题卡、帖子操作和回复编辑器共用的轮廓。
abstract final class ContentGlyph {
  static final heart = IconGlyph._(
    Path()
      ..moveTo(12, 6.35)
      ..lineTo(11.13, 5.47)
      ..cubicTo(7.93, 2.27, 2.57, 4.28, 2.57, 9.11)
      ..cubicTo(2.57, 12.91, 6, 15.77, 11.48, 20.13)
      ..quadraticBezierTo(12, 20.56, 12.52, 20.13)
      ..cubicTo(18, 15.77, 21.43, 12.91, 21.43, 9.11)
      ..cubicTo(21.43, 4.28, 16.07, 2.27, 12.87, 5.47)
      ..close(),
    stroke: 1.68,
  );

  static final reply = IconGlyph._(
    Path()
      ..moveTo(2.55, 11.35)
      ..lineTo(10.33, 4.51)
      ..quadraticBezierTo(10.97, 3.94, 10.97, 4.83)
      ..lineTo(10.97, 8.05)
      ..cubicTo(17.37, 8.36, 21.56, 11.87, 21.25, 19.43)
      ..quadraticBezierTo(21.2, 20.06, 20.74, 19.61)
      ..cubicTo(18.29, 16.18, 15.9, 14.41, 10.97, 14.28)
      ..lineTo(10.97, 17.94)
      ..quadraticBezierTo(10.97, 18.79, 10.33, 18.23)
      ..close(),
    stroke: 1.63,
  );

  static final share = IconGlyph._(
    _group([
      _disc(6.06, 12, 3.04),
      _disc(17.88, 5.53, 3.04),
      _disc(17.88, 18.47, 3.04),
    ]),
    line: Path()
      ..moveTo(8.86, 10.48)
      ..lineTo(15.12, 7.04)
      ..moveTo(8.86, 13.52)
      ..lineTo(15.12, 16.96),
    stroke: 1.72,
    selectedLineWeight: 1.96,
  );

  static final compose = IconGlyph._(
    Path()
      ..moveTo(8.64, 12.14)
      ..lineTo(17.52, 3.26)
      ..quadraticBezierTo(18.78, 2, 20.08, 3.26)
      ..lineTo(20.92, 4.1)
      ..quadraticBezierTo(22.19, 5.37, 20.92, 6.64)
      ..lineTo(12.04, 15.51)
      ..lineTo(7.76, 16.36)
      ..close(),
    detail: Path()
      ..moveTo(16.32, 4.69)
      ..lineTo(19.47, 7.84),
    line: Path()
      ..moveTo(11.42, 4.17)
      ..lineTo(5.57, 4.17)
      ..quadraticBezierTo(2.98, 4.17, 2.98, 6.76)
      ..lineTo(2.98, 18.45)
      ..quadraticBezierTo(2.98, 21.04, 5.57, 21.04)
      ..lineTo(17.26, 21.04)
      ..quadraticBezierTo(19.85, 21.04, 19.85, 18.45)
      ..lineTo(19.85, 12.61),
    stroke: 1.6,
  );

  // 舷窗始终透出背景，机身与两侧尾翼之间的接缝随填色镂空。
  static final boost = IconGlyph.figure(
    Path()
      ..fillType = PathFillType.evenOdd
      ..moveTo(5.92, 13.29)
      ..lineTo(2.36, 12.34)
      ..lineTo(5.82, 8.88)
      ..lineTo(8.75, 8.88)
      ..cubicTo(11.68, 5.21, 15.47, 3.18, 20.8, 2.92)
      ..quadraticBezierTo(21.12, 2.88, 21.08, 3.2)
      ..cubicTo(20.82, 8.53, 18.79, 12.32, 15.12, 15.25)
      ..lineTo(15.12, 18.18)
      ..lineTo(11.66, 21.64)
      ..lineTo(10.71, 18.08)
      ..close()
      ..addOval(const Rect.fromLTRB(13.11, 6.81, 17.19, 10.89)),
    detail: Path()
      ..moveTo(5.92, 13.29)
      ..quadraticBezierTo(7.07, 10.9, 8.75, 8.88)
      ..moveTo(15.12, 15.25)
      ..quadraticBezierTo(13.10, 16.93, 10.71, 18.08),
    line: Path()
      ..moveTo(6.39, 17.61)
      ..lineTo(3.1, 20.9),
    width: 1.6,
  );

  static final moreHoriz = IconGlyph.outline(
    Path(),
    solid: _group([
      for (final x in [4.7, 12.0, 19.3]) _disc(x, 12, 1.72),
    ]),
  );

  static final comment = IconGlyph._(
    Path()
      ..moveTo(3.18, 20.28)
      ..lineTo(3.18, 8.41)
      ..quadraticBezierTo(3.18, 3.96, 7.66, 3.96)
      ..lineTo(16.49, 3.96)
      ..quadraticBezierTo(21.18, 3.96, 21.18, 8.41)
      ..lineTo(21.18, 13.48)
      ..quadraticBezierTo(21.18, 17.92, 16.49, 17.92)
      ..lineTo(8.4, 17.92)
      ..lineTo(4.17, 20.82)
      ..quadraticBezierTo(3.18, 21.49, 3.18, 20.28)
      ..close(),
    stroke: 1.76,
  );
  static final whisper = comment.withBadge(
    Path()
      ..moveTo(17.9, 10.81)
      ..lineTo(21.87, 12.28)
      ..quadraticBezierTo(22.47, 12.49, 22.47, 13.08)
      ..lineTo(22.47, 15.32)
      ..quadraticBezierTo(22.47, 19.39, 18.35, 21.39)
      ..quadraticBezierTo(17.9, 21.61, 17.45, 21.39)
      ..quadraticBezierTo(13.33, 19.39, 13.33, 15.32)
      ..lineTo(13.33, 13.08)
      ..quadraticBezierTo(13.33, 12.49, 13.9, 12.28)
      ..close(),
    cutout: Path()
      ..moveTo(17.9, 9.44)
      ..lineTo(23.9, 11.7)
      ..lineTo(23.9, 23)
      ..lineTo(12.21, 23)
      ..lineTo(12.21, 11.58)
      ..close(),
  );
  static final topicClosed = IconGlyph._(
    _box(4.07, 9.84, 19.93, 21.1, 2.91),
    line: Path()
      ..moveTo(7.31, 9.84)
      ..lineTo(7.31, 7.51)
      ..cubicTo(7.31, 1.12, 16.69, 1.12, 16.69, 7.51)
      ..lineTo(16.69, 9.84),
    detail: Path()
      ..moveTo(12, 14.06)
      ..lineTo(12, 16.9),
    stroke: 1.78,
    inside: 1.96,
  );
  static final _checkBox = _box(3.05, 3.05, 20.95, 20.95, 3.83);
  static const _checkBoxStroke = 1.71;
  static final unanswered = IconGlyph.symbol(_checkBox, width: _checkBoxStroke);
  static final solved = _checked(
    Path()
      ..moveTo(7.36, 11.91)
      ..lineTo(10.58, 15.13)
      ..lineTo(16.73, 8.97),
  );
  static final indeterminateCheckBox = _checked(
    Path()
      ..moveTo(7.55, 12)
      ..lineTo(16.45, 12),
  );
  static IconGlyph _checked(Path mark) => IconGlyph._(
    _checkBox,
    detail: mark,
    stroke: _checkBoxStroke,
    inside: 1.87,
  );
  static final archive = IconGlyph.figure(
    Path()
      ..moveTo(4.06, 8.21)
      ..lineTo(4.06, 17.85)
      ..quadraticBezierTo(4.06, 20.49, 6.63, 20.49)
      ..lineTo(17.37, 20.49)
      ..quadraticBezierTo(19.94, 20.49, 19.94, 17.85)
      ..lineTo(19.94, 8.21),
    detail: Path()
      ..moveTo(9.32, 12.42)
      ..lineTo(14.68, 12.42),
    line: _box(2.51, 3.51, 21.49, 8.21, 1.52),
  );
  static final pin = IconGlyph._(
    Path()
      ..moveTo(7.07, 3.06)
      ..lineTo(16.93, 3.06)
      ..lineTo(16.19, 11.11)
      ..lineTo(19.16, 14.1)
      ..quadraticBezierTo(20.48, 15.42, 18.59, 15.42)
      ..lineTo(5.41, 15.42)
      ..quadraticBezierTo(3.52, 15.42, 4.84, 14.1)
      ..lineTo(7.81, 11.11)
      ..close(),
    line: Path()
      ..moveTo(12, 15.42)
      ..lineTo(12, 21.54),
    stroke: 1.74,
  );
  static final clock = IconGlyph.figure(
    _disc(12, 12, 9.11),
    detail: Path()
      ..moveTo(12, 6.72)
      ..lineTo(12, 12)
      ..lineTo(15.76, 14.49),
  );
  static final reminder = IconGlyph.figure(
    _disc(12, 13.04, 8.14),
    detail: Path()
      ..moveTo(12, 8.38)
      ..lineTo(12, 13.04)
      ..lineTo(15.18, 15.02),
    line: Path()
      ..moveTo(2.67, 6.21)
      ..lineTo(6.59, 2.73)
      ..moveTo(17.41, 2.73)
      ..lineTo(21.33, 6.21),
  );
  static final _chevron = Path()
    ..moveTo(5.99, 8.96)
    ..lineTo(12, 14.97)
    ..lineTo(18.01, 8.96);
  static final chevronDown = IconGlyph.outline(_chevron, width: 1.88);
  static final report = IconGlyph.figure(
    Path()
      ..moveTo(4.31, 21.55)
      ..lineTo(4.31, 4.23)
      ..cubicTo(10.94, -.52, 13.49, 8.12, 20.19, 3.67)
      ..lineTo(20.19, 14.44)
      ..cubicTo(13.49, 18.89, 10.94, 10.25, 4.31, 15),
  );
  static final trash = IconGlyph.figure(
    Path()
      ..moveTo(5.27, 5.8)
      ..lineTo(6.05, 18.97)
      ..quadraticBezierTo(6.22, 21.25, 8.67, 21.25)
      ..lineTo(15.33, 21.25)
      ..quadraticBezierTo(17.78, 21.25, 17.95, 18.97)
      ..lineTo(18.73, 5.8),
    detail: Path()
      ..moveTo(10.02, 10.1)
      ..lineTo(10.22, 16.94)
      ..moveTo(13.98, 10.1)
      ..lineTo(13.78, 16.94),
    line: Path()
      ..moveTo(2.94, 5.8)
      ..lineTo(21.06, 5.8)
      ..moveTo(9, 2.62)
      ..lineTo(15, 2.62),
  );
}
