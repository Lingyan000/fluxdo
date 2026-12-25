part of 'icon_painters.dart';

/// 图片工具和播放控制。左右旋转与快进快退分别共用轮廓，方向不随文字改变。
abstract final class MediaGlyph {
  static Path _mirror(Path path) {
    final matrix = Matrix4.identity()
      ..translateByDouble(24, 0, 0, 1)
      ..scaleByDouble(-1, 1, 1, 1);
    return path.transform(matrix.storage);
  }

  // 识字框中保留三行文字，与扫码的实物轮廓区分。
  static final scanText = IconGlyph._(
    null,
    stroke: 1.68,
    selectedLineWeight: 1.68,
    inside: 1.68,
    fillShape: _box(4.96, 5.78, 19.04, 18.22, 1.84),
    line: Path()
      ..moveTo(7.2, 3.72)
      ..lineTo(5.12, 3.72)
      ..quadraticBezierTo(2.76, 3.72, 2.76, 6.08)
      ..lineTo(2.76, 8.16)
      ..moveTo(16.8, 3.72)
      ..lineTo(18.88, 3.72)
      ..quadraticBezierTo(21.24, 3.72, 21.24, 6.08)
      ..lineTo(21.24, 8.16)
      ..moveTo(7.2, 20.28)
      ..lineTo(5.12, 20.28)
      ..quadraticBezierTo(2.76, 20.28, 2.76, 17.92)
      ..lineTo(2.76, 15.84)
      ..moveTo(16.8, 20.28)
      ..lineTo(18.88, 20.28)
      ..quadraticBezierTo(21.24, 20.28, 21.24, 17.92)
      ..lineTo(21.24, 15.84),
    detail: Path()
      ..moveTo(7.4, 8.4)
      ..lineTo(16.6, 8.4)
      ..moveTo(7.4, 12)
      ..lineTo(16.6, 12)
      ..moveTo(7.4, 15.6)
      ..lineTo(13.5, 15.6),
  );

  static final selectText = IconGlyph.outline(
    Path()
      ..moveTo(2.88, 7.84)
      ..lineTo(2.88, 5.84)
      ..lineTo(13.62, 5.84)
      ..lineTo(13.62, 7.84)
      ..moveTo(8.25, 5.84)
      ..lineTo(8.25, 18.16)
      ..moveTo(5.85, 18.16)
      ..lineTo(10.65, 18.16)
      ..moveTo(16.64, 3.18)
      ..quadraticBezierTo(19, 3.18, 19, 5.52)
      ..lineTo(19, 18.48)
      ..quadraticBezierTo(19, 20.82, 16.64, 20.82)
      ..moveTo(21.36, 3.18)
      ..quadraticBezierTo(19, 3.18, 19, 5.52)
      ..moveTo(21.36, 20.82)
      ..quadraticBezierTo(19, 20.82, 19, 18.48),
  );

  static final _tile = _box(3.26, 10.22, 14.14, 21.1, 2.08);
  static final _rotate = Path()
    ..moveTo(8.92, 4.73)
    ..lineTo(12.27, 4.73)
    ..cubicTo(18.37, 4.73, 20.76, 7.41, 20.76, 13.7)
    ..moveTo(11.64, 2.01)
    ..lineTo(8.92, 4.73)
    ..lineTo(11.64, 7.45);
  static final rotateLeft = IconGlyph.figure(_tile, line: _rotate);
  static final rotateRight = IconGlyph.figure(
    _mirror(_tile),
    line: _mirror(_rotate),
  );

  // 两端竖线表示可用宽度，区别于沿对角线展开的全屏操作。
  static final fitWidth = IconGlyph.outline(
    Path()
      ..moveTo(2.6, 4.7)
      ..lineTo(2.6, 19.3)
      ..moveTo(21.4, 4.7)
      ..lineTo(21.4, 19.3)
      ..moveTo(6.06, 12)
      ..lineTo(17.94, 12)
      ..moveTo(9.36, 8.64)
      ..lineTo(6, 12)
      ..lineTo(9.36, 15.36)
      ..moveTo(14.64, 8.64)
      ..lineTo(18, 12)
      ..lineTo(14.64, 15.36),
    width: 1.75,
  );

  static final compare = IconGlyph.figure(
    Path()
      ..moveTo(12, 5.12)
      ..lineTo(18.42, 5.12)
      ..quadraticBezierTo(21.18, 5.12, 21.18, 7.88)
      ..lineTo(21.18, 16.12)
      ..quadraticBezierTo(21.18, 18.88, 18.42, 18.88)
      ..lineTo(12, 18.88),
    line: Path()
      ..moveTo(12, 2.18)
      ..lineTo(12, 21.82)
      ..moveTo(8.1, 5.12)
      ..lineTo(5.58, 5.12)
      ..quadraticBezierTo(2.82, 5.12, 2.82, 7.88)
      ..lineTo(2.82, 16.12)
      ..quadraticBezierTo(2.82, 18.88, 5.58, 18.88)
      ..lineTo(8.1, 18.88),
    detail: Path()
      ..moveTo(12, 15.72)
      ..lineTo(16.28, 11.44)
      ..quadraticBezierTo(17.2, 10.52, 18.12, 11.44)
      ..lineTo(21.18, 14.5),
  );

  static final selectAll = IconGlyph.figure(
    _box(7.62, 7.62, 16.38, 16.38, 1.2),
    line: _group([
      for (var i = 0; i < 4; i++)
        InterfaceGlyph._turn(
          Path()
            ..moveTo(3.2, 6.1)
            ..lineTo(3.2, 4.8)
            ..quadraticBezierTo(3.2, 3.2, 4.8, 3.2)
            ..lineTo(6.1, 3.2)
            ..moveTo(10.12, 3.2)
            ..lineTo(13.88, 3.2),
          i,
        ),
    ]),
  );

  static final alignLeft = IconGlyph.outline(
    Path()
      ..moveTo(3.28, 4.92)
      ..lineTo(20.72, 4.92)
      ..moveTo(3.28, 9.64)
      ..lineTo(14.12, 9.64)
      ..moveTo(3.28, 14.36)
      ..lineTo(20.72, 14.36)
      ..moveTo(3.28, 19.08)
      ..lineTo(14.12, 19.08),
    width: 1.78,
  );

  // 各档音量的喇叭和第一道声波保持原位。
  static final _speaker = Path()
    ..moveTo(2.64, 9.9)
    ..quadraticBezierTo(2.64, 8.44, 4.1, 8.44)
    ..lineTo(6.92, 8.44)
    ..lineTo(11.06, 4.98)
    ..quadraticBezierTo(12.48, 3.8, 12.48, 5.69)
    ..lineTo(12.48, 18.31)
    ..quadraticBezierTo(12.48, 20.2, 11.06, 19.02)
    ..lineTo(6.92, 15.56)
    ..lineTo(4.1, 15.56)
    ..quadraticBezierTo(2.64, 15.56, 2.64, 14.1)
    ..close();
  static final _wave = Path()
    ..moveTo(16.14, 8.78)
    ..quadraticBezierTo(18.6, 12, 16.14, 15.22);
  static final volumeLow = IconGlyph.figure(_speaker, line: _wave);
  static final volumeHigh = IconGlyph.figure(
    _speaker,
    line: Path.from(_wave)
      ..moveTo(18.88, 6.07)
      ..quadraticBezierTo(23.68, 12, 18.88, 17.93),
  );
  static final volumeOff = volumeHigh.slashed(inset: 3.56);

  static final _skip = Path()
    ..moveTo(2.91, 6.28)
    ..quadraticBezierTo(2.91, 4.7, 4.2, 5.62)
    ..lineTo(11.5, 11.1)
    ..quadraticBezierTo(12.7, 12, 11.5, 12.9)
    ..lineTo(4.2, 18.38)
    ..quadraticBezierTo(2.91, 19.3, 2.91, 17.72)
    ..close()
    ..moveTo(12.27, 5.52)
    ..lineTo(19.88, 11.02)
    ..quadraticBezierTo(21.24, 12, 19.88, 12.98)
    ..lineTo(12.27, 18.48);
  static final fastForward = IconGlyph.figure(_skip, width: 1.76);
  static final fastRewind = IconGlyph.figure(_mirror(_skip), width: 1.76);

  static final replay = IconGlyph._(
    null,
    stroke: 1.68,
    selectedLineWeight: 1.68,
    fillShape: _disc(12.2, 13.3, 5.9),
    line: Path()
      ..moveTo(8.02, 5.37)
      ..lineTo(12.4, 5.37)
      ..cubicTo(17.48, 5.37, 20.42, 8.83, 20.42, 13.28)
      ..cubicTo(20.42, 17.75, 16.89, 21.26, 12.2, 21.26)
      ..cubicTo(7.58, 21.26, 3.74, 17.85, 3.74, 13.28)
      ..quadraticBezierTo(3.74, 11.08, 4.67, 9.48)
      ..moveTo(11.08, 2.31)
      ..lineTo(8.02, 5.37)
      ..lineTo(11.08, 8.43),
    inlay: Path()
      ..moveTo(10.47, 11.03)
      ..quadraticBezierTo(10.47, 10.24, 11.16, 10.63)
      ..lineTo(15.17, 12.95)
      ..quadraticBezierTo(15.86, 13.35, 15.17, 13.75)
      ..lineTo(11.16, 16.07)
      ..quadraticBezierTo(10.47, 16.46, 10.47, 15.67)
      ..close(),
  );
}
