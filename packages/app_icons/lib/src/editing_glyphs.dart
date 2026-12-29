part of 'icon_painters.dart';

/// 文字编辑、附件和绘图操作。叠加标记时沿用评论、照片等已有轮廓。
abstract final class EditingGlyph {
  static final addCommentBubble = IconGlyph._(
    ContentGlyph.comment._shape,
    stroke: ContentGlyph.comment._stroke,
    detail: Path()
      ..moveTo(8.52, 10.94)
      ..lineTo(15.84, 10.94)
      ..moveTo(12.18, 7.28)
      ..lineTo(12.18, 14.6),
    inside: 1.74,
  );

  // 两态共用较低的右峰，为角标留出空间。相框与太阳沿用普通照片。
  static final _markedPhoto = IconGlyph.figure(
    SettingsGlyph.photo._shape!,
    inlay: SettingsGlyph._photoSun,
    detail: Path()
      ..moveTo(2.95, 18.49)
      ..lineTo(7.28, 14.1)
      ..quadraticBezierTo(8.38, 13, 9.47, 14.09)
      ..lineTo(11.52, 16.12)
      ..lineTo(15.9, 13.65)
      ..quadraticBezierTo(17.07, 13, 18.1, 13.88)
      ..lineTo(21.37, 16.64),
  );
  static final addPhoto = _markedPhoto.withStrokeBadge(const [
    (Offset(14.84, 5.19), Offset(22.08, 5.19)),
    (Offset(18.46, 1.57), Offset(18.46, 8.81)),
  ], width: 1.76);

  static final alignCenter = IconGlyph.outline(
    Path()
      ..moveTo(3.28, 4.92)
      ..lineTo(20.72, 4.92)
      ..moveTo(6.58, 9.64)
      ..lineTo(17.42, 9.64)
      ..moveTo(3.28, 14.36)
      ..lineTo(20.72, 14.36)
      ..moveTo(6.58, 19.08)
      ..lineTo(17.42, 19.08),
    width: MediaGlyph.alignLeft._lineWeight,
  );
  static final alignRight = IconGlyph.outline(
    MediaGlyph._mirror(MediaGlyph.alignLeft._line!),
    width: MediaGlyph.alignLeft._lineWeight,
  );
  static final backspace = IconGlyph._(
    Path()
      ..moveTo(2.55, 10.93)
      ..lineTo(7.24, 5.32)
      ..quadraticBezierTo(8.02, 4.38, 9.34, 4.38)
      ..lineTo(19.02, 4.38)
      ..quadraticBezierTo(21.75, 4.38, 21.75, 7.11)
      ..lineTo(21.75, 16.89)
      ..quadraticBezierTo(21.75, 19.62, 19.02, 19.62)
      ..lineTo(9.34, 19.62)
      ..quadraticBezierTo(8.02, 19.62, 7.24, 18.68)
      ..lineTo(2.55, 13.07)
      ..quadraticBezierTo(1.65, 12, 2.55, 10.93)
      ..close(),
    detail: Path()
      ..moveTo(10.66, 9.12)
      ..lineTo(16.42, 14.88)
      ..moveTo(16.42, 9.12)
      ..lineTo(10.66, 14.88),
    inside: 1.72,
  );

  static final _boxFrame = _box(3.84, 3.84, 20.16, 20.16, 2.92);
  static final boxUnchecked = IconGlyph.symbol(_boxFrame);
  static final boxChecked = IconGlyph._(
    _boxFrame,
    stroke: 1.68,
    detail: Path()
      ..moveTo(7.64, 12.35)
      ..lineTo(10.49, 15.2)
      ..lineTo(16.52, 8.85),
    inside: 1.85,
  );
  static final calendarDone = SettingsGlyph._calendar(
    mark: Path()
      ..moveTo(8.45, 15.31)
      ..lineTo(10.94, 17.8)
      ..lineTo(15.83, 12.91),
  );
  static final carousel = IconGlyph.figure(
    _box(6.41, 4.04, 17.59, 19.96, 2.52),
    line: Path()
      ..moveTo(2.49, 6.52)
      ..lineTo(2.49, 17.48)
      ..moveTo(21.51, 6.52)
      ..lineTo(21.51, 17.48),
  );
  // 两态共用箭头轮廓留白，保留剪贴板的第二行和箭杆下方的底边。
  static final clipboardGo = EditorGlyph.clipboard.withStrokeBadge(const [
    (Offset(14.92, 18.6), Offset(21.87, 18.6)),
    (Offset(18.65, 15.38), Offset(21.87, 18.6)),
    (Offset(21.87, 18.6), Offset(18.65, 21.82)),
  ], width: 1.78);

  static final colorPicker = IconGlyph.figure(
    Path()
      ..moveTo(12.06, 9.72)
      ..lineTo(16.36, 3.96)
      ..cubicTo(18.94, .58, 23.32, 4.96, 19.94, 7.54)
      ..lineTo(14.18, 11.84),
    line: Path()
      ..moveTo(11.38, 9.04)
      ..lineTo(4.45, 15.97)
      ..quadraticBezierTo(3.69, 16.73, 3.69, 18.1)
      ..lineTo(3.69, 18.8)
      ..lineTo(2.91, 20.99)
      ..lineTo(5.1, 20.21)
      ..lineTo(5.8, 20.21)
      ..quadraticBezierTo(7.17, 20.21, 7.93, 19.45)
      ..lineTo(14.86, 12.52)
      ..moveTo(10.09, 7.75)
      ..lineTo(16.15, 13.81),
  );
  static final columns = IconGlyph.figure(
    _box(2.54, 3.76, 21.46, 20.24, 2.82),
    detail: Path()
      ..moveTo(8.85, 3.76)
      ..lineTo(8.85, 20.24)
      ..moveTo(15.15, 3.76)
      ..lineTo(15.15, 20.24),
  );
  static final cursor = IconGlyph.outline(
    Path()
      ..moveTo(8.21, 3.18)
      ..quadraticBezierTo(12, 3.18, 12, 6.22)
      ..lineTo(12, 17.78)
      ..quadraticBezierTo(12, 20.82, 8.21, 20.82)
      ..moveTo(15.79, 3.18)
      ..quadraticBezierTo(12, 3.18, 12, 6.22)
      ..moveTo(15.79, 20.82)
      ..quadraticBezierTo(12, 20.82, 12, 17.78),
    width: 1.93,
  );
  static final deselect = MediaGlyph.selectAll.slashed(inset: 2.49);
  static final dragHandle = IconGlyph.outline(
    Path(),
    solid: _group([
      for (final x in [8.72, 15.28])
        for (final y in [5.31, 12.0, 18.69]) _disc(x, y, 1.68),
    ]),
  );

  static final droplet = IconGlyph._(
    Path()
      ..moveTo(11.33, 2.96)
      ..quadraticBezierTo(12, 2.06, 12.67, 2.96)
      ..cubicTo(15.71, 6.86, 19.05, 10.81, 19.05, 14.35)
      ..cubicTo(19.05, 18.36, 16.03, 21.48, 12, 21.48)
      ..cubicTo(7.97, 21.48, 4.95, 18.36, 4.95, 14.35)
      ..cubicTo(4.95, 10.81, 8.29, 6.86, 11.33, 2.96)
      ..close(),
    detail: Path()
      ..moveTo(8.72, 14.45)
      ..quadraticBezierTo(8.98, 17.2, 11.72, 17.66),
  );

  static final editNote = IconGlyph.figure(
    Path()
      ..moveTo(10.84, 16.84)
      ..lineTo(18.03, 9.65)
      ..quadraticBezierTo(18.98, 8.7, 19.96, 9.65)
      ..lineTo(20.84, 10.53)
      ..quadraticBezierTo(21.79, 11.48, 20.84, 12.43)
      ..lineTo(13.65, 19.62)
      ..lineTo(10.12, 20.35)
      ..close(),
    line: Path()
      ..moveTo(3.06, 5.16)
      ..lineTo(17.09, 5.16)
      ..moveTo(3.06, 10.09)
      ..lineTo(12.11, 10.09)
      ..moveTo(3.06, 15.02)
      ..lineTo(7.2, 15.02),
  );
  static final enter = IconGlyph.outline(
    Path()
      ..moveTo(20.87, 5.32)
      ..lineTo(20.87, 11.24)
      ..quadraticBezierTo(20.87, 13.95, 18.16, 13.95)
      ..lineTo(3.13, 13.95)
      ..moveTo(8.08, 9)
      ..lineTo(3.13, 13.95)
      ..lineTo(8.08, 18.9),
    width: 1.82,
  );

  static final file = IconGlyph.figure(
    Path()
      ..moveTo(20.11, 9.08)
      ..lineTo(13.7, 2.65)
      ..lineTo(6.78, 2.65)
      ..quadraticBezierTo(3.89, 2.65, 3.89, 5.54)
      ..lineTo(3.89, 18.46)
      ..quadraticBezierTo(3.89, 21.35, 6.78, 21.35)
      ..lineTo(17.22, 21.35)
      ..quadraticBezierTo(20.11, 21.35, 20.11, 18.46)
      ..close(),
    detail: Path()
      ..moveTo(13.43, 2.85)
      ..lineTo(13.43, 7.18)
      ..quadraticBezierTo(13.43, 9.36, 15.61, 9.36)
      ..lineTo(19.93, 9.36),
  );
  static final film = IconGlyph.figure(
    _box(2.74, 4.05, 21.26, 19.95, 2.65),
    detail: Path()
      ..moveTo(2.74, 9.22)
      ..lineTo(21.26, 9.22)
      ..moveTo(6.05, 9.22)
      ..lineTo(9.69, 4.05)
      ..moveTo(12.55, 9.22)
      ..lineTo(16.19, 4.05),
  );
  static final grabBar = IconGlyph.outline(
    Path()
      ..moveTo(4.31, 9.54)
      ..lineTo(19.69, 9.54)
      ..moveTo(4.31, 14.46)
      ..lineTo(19.69, 14.46),
    width: 1.92,
  );

  static final hand = IconGlyph._(
    Path()
      ..moveTo(7.34, 12.94)
      ..lineTo(7.34, 5.71)
      ..cubicTo(7.34, 3.45, 10.59, 3.45, 10.59, 5.71)
      ..lineTo(10.59, 3.86)
      ..cubicTo(10.59, 1.54, 13.94, 1.54, 13.94, 3.86)
      ..lineTo(13.94, 5.07)
      ..cubicTo(13.94, 2.85, 17.2, 2.85, 17.2, 5.07)
      ..lineTo(17.2, 7.78)
      ..cubicTo(17.2, 5.71, 20.24, 5.71, 20.24, 7.78)
      ..lineTo(20.24, 14.4)
      ..cubicTo(20.24, 18.76, 17.84, 21.6, 13.75, 21.6)
      ..cubicTo(10.46, 21.6, 8.81, 20.87, 6.83, 18.23)
      ..lineTo(3.01, 12.85)
      ..cubicTo(1.64, 10.8, 3.87, 9.32, 5.54, 11.05)
      ..close(),
    stroke: 1.52,
    detail: Path()
      ..moveTo(10.59, 5.71)
      ..lineTo(10.59, 10.13)
      ..moveTo(13.94, 5.07)
      ..lineTo(13.94, 10.13)
      ..moveTo(17.2, 7.78)
      ..lineTo(17.2, 10.91),
    inside: 1.46,
  );
  static final hash = IconGlyph.outline(
    Path()
      ..moveTo(10.33, 3.41)
      ..lineTo(6.65, 20.59)
      ..moveTo(17.35, 3.41)
      ..lineTo(13.67, 20.59)
      ..moveTo(4.47, 8.52)
      ..lineTo(21.02, 8.52)
      ..moveTo(2.98, 15.48)
      ..lineTo(19.53, 15.48),
    width: 1.88,
  );

  static final imageSize = _markedPhoto.withStrokeBadge(const [
    (Offset(13.61, 10.35), Offset(21.36, 2.6)),
    (Offset(15.61, 2.6), Offset(21.36, 2.6)),
    (Offset(21.36, 2.6), Offset(21.36, 8.35)),
  ], width: 1.72);
  static final magicWand = IconGlyph.figure(
    Path()
      ..moveTo(3.12, 17.88)
      ..lineTo(13.34, 7.66)
      ..quadraticBezierTo(14.2, 6.8, 15.06, 7.66)
      ..lineTo(16.34, 8.94)
      ..quadraticBezierTo(17.2, 9.8, 16.34, 10.66)
      ..lineTo(6.12, 20.88)
      ..quadraticBezierTo(5.26, 21.74, 4.4, 20.88)
      ..lineTo(3.12, 19.6)
      ..quadraticBezierTo(2.26, 18.74, 3.12, 17.88)
      ..close(),
    detail: Path()
      ..moveTo(10.18, 10.82)
      ..lineTo(13.18, 13.82),
    solid: _group([
      SettingsGlyph._spark(6.71, 5.81, 3.89),
      SettingsGlyph._spark(19.52, 4.24, 2.94),
      SettingsGlyph._spark(18.76, 17, 3.93),
    ]),
  );
  static final paintBrush = IconGlyph._(
    Path()
      ..moveTo(8.02, 12.46)
      ..cubicTo(10.18, 8.99, 15.31, 4.94, 18.58, 3.08)
      ..quadraticBezierTo(20.03, 2.23, 20.89, 3.09)
      ..quadraticBezierTo(21.75, 3.95, 20.9, 5.4)
      ..cubicTo(19.04, 8.67, 14.99, 13.8, 11.52, 15.96)
      ..cubicTo(11.46, 14.1, 9.98, 12.46, 8.02, 12.46)
      ..close()
      ..moveTo(8.02, 12.46)
      ..cubicTo(11.76, 12.46, 12.99, 17.45, 10.07, 19.74)
      ..cubicTo(8.04, 21.33, 4.44, 21.46, 2.38, 20.55)
      ..cubicTo(4.48, 19.73, 3.97, 17.43, 4.61, 15.35)
      ..quadraticBezierTo(5.51, 12.46, 8.02, 12.46)
      ..close(),
    reveal: Path()
      ..moveTo(7.35, 11.37)
      ..cubicTo(10.05, 11, 12.83, 13.84, 12.61, 16.77),
  );
  static final password = IconGlyph.outline(
    Path()
      ..moveTo(3.49, 16.67)
      ..lineTo(20.51, 16.67),
    solid: _group([
      for (final x in [5.11, 12.0, 18.89]) _disc(x, 9.31, 1.94),
    ]),
  );
  static final pen = IconGlyph._(
    Path()
      ..moveTo(3.32, 20.68)
      ..lineTo(4.31, 15.81)
      ..lineTo(16.67, 3.45)
      ..quadraticBezierTo(17.98, 2.14, 19.31, 3.45)
      ..lineTo(20.55, 4.69)
      ..quadraticBezierTo(21.86, 6.02, 20.55, 7.33)
      ..lineTo(8.19, 19.69)
      ..close(),
    detail: Path()
      ..moveTo(14.9, 5.22)
      ..lineTo(18.78, 9.1),
  );
  static final pointRight = IconGlyph.figure(
    Path()
      ..moveTo(9.97, 8.89)
      ..lineTo(19.84, 8.89)
      ..cubicTo(22.62, 8.89, 22.62, 12.48, 19.84, 12.48)
      ..lineTo(14.64, 12.48)
      ..cubicTo(16.51, 12.83, 16.47, 15.1, 15.04, 15.62)
      ..cubicTo(16.01, 16.4, 15.63, 17.98, 14.4, 18.36)
      ..quadraticBezierTo(14.72, 20.83, 11.52, 20.83)
      ..lineTo(8.85, 20.83)
      ..cubicTo(5.03, 20.83, 2.55, 18.39, 2.55, 14.68)
      ..lineTo(2.55, 12.33)
      ..quadraticBezierTo(2.55, 10.17, 4.02, 8.56)
      ..lineTo(8.45, 3.74)
      ..cubicTo(10.07, 2.02, 12.19, 3.5, 11.16, 5.86)
      ..lineTo(9.97, 8.89),
    width: 1.63,
  );
  static final saveFile = IconGlyph.figure(
    Path()
      ..moveTo(16.05, 3.41)
      ..lineTo(6.14, 3.41)
      ..quadraticBezierTo(3.41, 3.41, 3.41, 6.14)
      ..lineTo(3.41, 17.86)
      ..quadraticBezierTo(3.41, 20.59, 6.14, 20.59)
      ..lineTo(17.86, 20.59)
      ..quadraticBezierTo(20.59, 20.59, 20.59, 17.86)
      ..lineTo(20.59, 7.95)
      ..close(),
    detail: Path()
      ..moveTo(7.44, 3.41)
      ..lineTo(7.44, 7.93)
      ..lineTo(14.91, 7.93)
      ..lineTo(14.91, 3.41)
      ..moveTo(7.37, 20.59)
      ..lineTo(7.37, 14.39)
      ..quadraticBezierTo(7.37, 12.78, 8.98, 12.78)
      ..lineTo(15.02, 12.78)
      ..quadraticBezierTo(16.63, 12.78, 16.63, 14.39)
      ..lineTo(16.63, 20.59),
  );
  // 只加厚指环，选中动画中间帧也保留两个通透的指孔。
  static Path _fingerRings(double radius) =>
      _group([_disc(5.97, 6.33, radius), _disc(5.97, 17.67, radius)]);

  static final scissors = IconGlyph._(
    null,
    line: _fingerRings(3.1)
      ..moveTo(8.24, 8.44)
      ..lineTo(20.81, 20.12)
      ..moveTo(8.24, 15.56)
      ..lineTo(20.81, 3.88),
    fillShape: _fingerRings(3.1)
      ..fillType = PathFillType.evenOdd
      ..addPath(_fingerRings(1.47), Offset.zero),
    stroke: 1.75,
    selectedLineWeight: 1.75,
  );
  static final space = IconGlyph.outline(
    Path()
      ..moveTo(3.12, 9.24)
      ..lineTo(3.12, 14.76)
      ..lineTo(20.88, 14.76)
      ..lineTo(20.88, 9.24),
    width: 1.9,
  );
  static final textLines = IconGlyph.outline(
    Path()
      ..moveTo(3.47, 6.75)
      ..lineTo(20.53, 6.75)
      ..moveTo(3.47, 12)
      ..lineTo(20.53, 12)
      ..moveTo(3.47, 17.25)
      ..lineTo(14.48, 17.25),
    width: 1.76,
  );
  static final wrapText = IconGlyph.outline(
    Path()
      ..moveTo(3.04, 5.57)
      ..lineTo(20.96, 5.57)
      ..moveTo(3.04, 11.32)
      ..lineTo(17.62, 11.32)
      ..cubicTo(22.25, 11.32, 22.25, 18.06, 17.62, 18.06)
      ..lineTo(12.29, 18.06)
      ..moveTo(15.12, 15.23)
      ..lineTo(12.29, 18.06)
      ..lineTo(15.12, 20.89)
      ..moveTo(3.04, 18.06)
      ..lineTo(7.95, 18.06),
  );
}
