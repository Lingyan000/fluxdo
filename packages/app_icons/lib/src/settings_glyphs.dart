part of 'icon_painters.dart';

// 齿顶留短平面，齿根顺着转动方向过渡。
Path _gear() {
  final p = Path();
  for (int i = 0; i < 8; i++) {
    Offset at(double degree, double r) {
      final a = (45 * i + degree - 90) * math.pi / 180;
      return Offset(12 + math.cos(a) * r, 12 + math.sin(a) * r);
    }

    void link(double a, double r) {
      final t = at(a, r);
      p.lineTo(t.dx, t.dy);
    }

    void q(double a, double r, double b, double s) {
      final t = at(a, r), u = at(b, s);
      p.quadraticBezierTo(t.dx, t.dy, u.dx, u.dy);
    }

    if (i == 0) {
      final t = at(-5.3, 9.65);
      p.moveTo(t.dx, t.dy);
    }
    link(5.3, 9.65);
    q(8.1, 9.68, 8.9, 9.17);
    link(10.9, 7.99);
    q(11.4, 7.7, 14.1, 7.63);
    q(22.5, 7.72, 30.9, 7.63);
    q(33.6, 7.7, 34.1, 7.99);
    link(36.1, 9.17);
    q(36.9, 9.68, 39.7, 9.65);
  }
  return p..close();
}

Path _shield() => Path()
  ..moveTo(11.39, 2.73)
  ..quadraticBezierTo(12, 2.45, 12.61, 2.73)
  ..lineTo(19.27, 5.48)
  ..quadraticBezierTo(20.04, 5.81, 20.04, 6.75)
  ..lineTo(20.04, 11.59)
  ..cubicTo(20.04, 16.18, 17.48, 18.86, 12.7, 21.28)
  ..quadraticBezierTo(12, 21.64, 11.3, 21.28)
  ..cubicTo(6.52, 18.86, 3.96, 16.18, 3.96, 11.59)
  ..lineTo(3.96, 6.75)
  ..quadraticBezierTo(3.96, 5.81, 4.73, 5.48)
  ..close();

IconGlyph _privacy() {
  final shield = _shield();
  return IconGlyph.figure(
    shield,
    reveal: Path()
      ..moveTo(12, 5.48)
      ..lineTo(12, 18.12),
    solid: Path.combine(
      ui.PathOperation.intersect,
      shield,
      Path()..addRect(const Rect.fromLTWH(0, 0, 12, 24)),
    ),
    width: 1.6,
  );
}

/// 个人中心、设置入口和分组标题的静态图形。
abstract final class SettingsGlyph {
  static final privacy = _privacy();

  static final anonymousShare = IconGlyph.figure(
    Path()
      ..moveTo(5.28, 10.88)
      ..lineTo(7.14, 5.69)
      ..cubicTo(8.08, 2.91, 9.67, 4.86, 12, 4.86)
      ..cubicTo(14.33, 4.86, 15.92, 2.91, 16.86, 5.69)
      ..lineTo(18.72, 10.88),
    line: Path()
      ..moveTo(2.39, 10.93)
      ..lineTo(21.61, 10.93)
      ..addPath(_disc(7.5, 17.22, 2.71), Offset.zero)
      ..addPath(_disc(16.5, 17.22, 2.71), Offset.zero)
      ..moveTo(10.21, 16.92)
      ..quadraticBezierTo(12, 15.6, 13.79, 16.92),
  );

  static final settings = IconGlyph._(
    _group([_gear(), _disc(12, 12, 3.28)])..fillType = PathFillType.evenOdd,
    stroke: 1.53,
  );

  static final magnifier = IconGlyph.figure(
    _disc(10.37, 10.39, 7.54),
    line: Path()
      ..moveTo(15.77, 15.79)
      ..lineTo(21.1, 21.12),
    reveal: Path()
      ..moveTo(6.06, 10.39)
      ..cubicTo(6.06, 8.01, 7.99, 6.08, 10.37, 6.08),
    width: 1.75,
  );

  static final reading = IconGlyph._(
    Path()
      ..moveTo(12, 6.11)
      ..cubicTo(9.71, 4.39, 6.12, 3.96, 2.48, 4.36)
      ..lineTo(2.48, 18.38)
      ..cubicTo(6.17, 17.88, 9.4, 18.35, 12, 20.25)
      ..cubicTo(14.6, 18.35, 17.83, 17.88, 21.52, 18.38)
      ..lineTo(21.52, 4.36)
      ..cubicTo(17.88, 3.96, 14.29, 4.39, 12, 6.11)
      ..close(),
    detail: Path()
      ..moveTo(12, 6.08)
      ..lineTo(12, 20.22),
    stroke: 1.62,
  );

  static final tune = IconGlyph._(
    _group([_disc(8.57, 7.06, 2.78), _disc(15.43, 16.94, 2.78)]),
    line: Path()
      ..moveTo(2.48, 7.06)
      ..lineTo(5.79, 7.06)
      ..moveTo(11.35, 7.06)
      ..lineTo(21.52, 7.06)
      ..moveTo(2.48, 16.94)
      ..lineTo(12.65, 16.94)
      ..moveTo(18.21, 16.94)
      ..lineTo(21.52, 16.94),
    stroke: 1.68,
  );

  static final speed = IconGlyph._(
    Path()
      ..moveTo(4.41, 18.83)
      ..cubicTo(.13, 13.24, 3.71, 4.17, 12, 4.17)
      ..cubicTo(20.29, 4.17, 23.87, 13.24, 19.59, 18.83)
      ..close(),
    detail: Path()
      ..moveTo(12, 14.22)
      ..lineTo(16.65, 9.22)
      ..moveTo(5.6, 13.45)
      ..lineTo(6.64, 13.45)
      ..moveTo(7.31, 9.16)
      ..lineTo(8.04, 9.89)
      ..moveTo(12, 7.17)
      ..lineTo(12, 8.21),
    inlay: _disc(12, 14.22, 1.53),
    inside: 1.47,
  );

  static final layers = IconGlyph._(
    _diamond(12, 7.72, 10.03, 4.99, .63),
    line: Path()
      ..moveTo(2.43, 12.12)
      ..lineTo(12, 16.92)
      ..lineTo(21.57, 12.12)
      ..moveTo(2.43, 16.65)
      ..lineTo(12, 21.45)
      ..lineTo(21.57, 16.65),
    stroke: 1.58,
  );

  static final nodes = IconGlyph._(
    _group([
      _box(8.7, 2.94, 15.3, 8.18, 1.27),
      _box(2.35, 15.82, 8.95, 21.06, 1.27),
      _box(15.05, 15.82, 21.65, 21.06, 1.27),
    ]),
    line: Path()
      ..moveTo(12, 8.18)
      ..lineTo(12, 12)
      ..moveTo(5.65, 15.82)
      ..lineTo(5.65, 13.05)
      ..quadraticBezierTo(5.65, 12, 6.7, 12)
      ..lineTo(17.3, 12)
      ..quadraticBezierTo(18.35, 12, 18.35, 13.05)
      ..lineTo(18.35, 15.82),
    stroke: 1.53,
  );

  static final network = IconGlyph._(
    _disc(12, 12, 9.29),
    detail: Path()
      ..addOval(const Rect.fromLTRB(8.2, 2.94, 15.8, 21.06))
      ..moveTo(2.75, 12)
      ..lineTo(21.25, 12),
    inside: 1.43,
  );

  static final traffic = IconGlyph.figure(
    Path()
      ..moveTo(7.62, 20.88)
      ..lineTo(7.62, 3.12)
      ..moveTo(3.16, 7.59)
      ..lineTo(7.62, 3.12)
      ..lineTo(12.08, 7.59)
      ..moveTo(16.38, 3.12)
      ..lineTo(16.38, 20.88)
      ..moveTo(11.92, 16.41)
      ..lineTo(16.38, 20.88)
      ..lineTo(20.84, 16.41),
    width: 1.74,
  );

  static final darkMode = IconGlyph._(
    Path()
      ..moveTo(10.53, 2.78)
      ..cubicTo(6.11, 3.43, 2.91, 7.18, 2.91, 11.86)
      ..cubicTo(2.91, 17.02, 6.98, 21.12, 12.17, 21.12)
      ..cubicTo(16.58, 21.12, 20.3, 18.11, 21.23, 13.9)
      ..cubicTo(12.77, 17.09, 7.16, 9.91, 10.53, 2.78)
      ..close(),
    stroke: 1.73,
  );

  // 设置首页与个人中心
  static final palette = IconGlyph.figure(
    Path()
      ..moveTo(12.4, 21.35)
      ..cubicTo(6.76, 21.35, 2.35, 17.38, 2.35, 12.07)
      ..cubicTo(2.35, 6.81, 6.8, 2.65, 12.4, 2.65)
      ..cubicTo(17.58, 2.65, 21.65, 6.43, 21.65, 10.95)
      ..cubicTo(21.65, 13.9, 19.97, 15.42, 17.35, 15.42)
      ..lineTo(15.38, 15.42)
      ..cubicTo(13.55, 15.42, 13.13, 16.72, 14.06, 18.03)
      ..cubicTo(15.52, 20.08, 14.42, 21.35, 12.4, 21.35)
      ..close(),
    inlay: _group([
      _disc(6.85, 12.58, 1.26),
      _disc(9.01, 8.02, 1.26),
      _disc(14.04, 7.05, 1.26),
      _disc(17.55, 10.75, 1.26),
    ]),
  );

  static final bottomBar = IconGlyph.figure(
    _box(2.45, 3.75, 21.55, 20.25, 3.6),
    detail: Path()
      ..moveTo(2.45, 13)
      ..lineTo(21.55, 13),
    inlay: _group([
      for (final x in [6.7, 12.0, 17.3]) _disc(x, 16.62, 1.12),
    ]),
  );

  static final storage = IconGlyph.figure(
    _group([
      _box(2.75, 3.34, 21.25, 10.3, 2.38),
      _box(2.75, 13.7, 21.25, 20.66, 2.38),
    ]),
    inlay: _group([_disc(6.71, 6.82, 1.15), _disc(6.71, 17.18, 1.15)]),
  );

  static final bookmarkSync = IconGlyph.figure(
    Path()
      ..moveTo(4.06, 20.52)
      ..lineTo(4.06, 8.71)
      ..quadraticBezierTo(4.06, 6.7, 6.17, 6.7)
      ..lineTo(13.51, 6.7)
      ..quadraticBezierTo(15.56, 6.7, 15.56, 8.71)
      ..lineTo(15.56, 20.53)
      ..quadraticBezierTo(15.56, 21.65, 14.54, 21.03)
      ..lineTo(9.79, 17.97)
      ..lineTo(5.07, 21.03)
      ..quadraticBezierTo(4.06, 21.65, 4.06, 20.52)
      ..close(),
    line: Path()
      ..moveTo(7.94, 2.84)
      ..lineTo(17.03, 2.84)
      ..quadraticBezierTo(19.93, 2.84, 19.93, 5.68)
      ..lineTo(19.93, 16.54),
  );

  static final keyboard = IconGlyph.figure(
    _box(1.85, 4.82, 22.15, 19.18, 3),
    detail: Path()
      ..moveTo(8.16, 15.8)
      ..lineTo(15.84, 15.8),
    inlay: _group([
      for (final y in [8.58, 12.1])
        for (final x in [5.47, 9.82, 14.18, 18.53]) _disc(x, y, .93),
    ]),
    width: 1.56,
  );

  static final about = IconGlyph.figure(
    _disc(12, 12, 9.32),
    detail: Path()
      ..moveTo(11.02, 11.25)
      ..lineTo(12.18, 11.25)
      ..lineTo(12.18, 16.72),
    inlay: _disc(12, 7.42, 1.34),
  );

  static final article = IconGlyph.figure(
    _box(4.43, 2.87, 19.57, 21.13, 2.47),
    detail: Path()
      ..moveTo(8.36, 7.97)
      ..lineTo(15.64, 7.97)
      ..moveTo(8.36, 12)
      ..lineTo(15.64, 12)
      ..moveTo(8.36, 16.03)
      ..lineTo(12.51, 16.03),
    width: 1.57,
  );

  static final manageAccount = IconGlyph.figure(
    _disc(9.32, 7.11, 3.93)
      ..moveTo(10.55, 20.12)
      ..lineTo(4.17, 20.12)
      ..cubicTo(1.56, 20.12, 1.72, 17.87, 3.23, 16.14)
      ..quadraticBezierTo(6.01, 12.97, 11.42, 13.97),
    line: _disc(17.75, 16.27, 3.28)
      ..moveTo(17.75, 11.52)
      ..lineTo(17.75, 12.98)
      ..moveTo(17.75, 19.55)
      ..lineTo(17.75, 21.02)
      ..moveTo(13.64, 13.89)
      ..lineTo(14.91, 14.63)
      ..moveTo(20.59, 17.91)
      ..lineTo(21.86, 18.65)
      ..moveTo(13.64, 18.65)
      ..lineTo(14.91, 17.91)
      ..moveTo(20.59, 14.63)
      ..lineTo(21.86, 13.89),
    width: 1.61,
  );

  static final people = IconGlyph.figure(
    _disc(8.95, 7.57, 3.75)
      ..moveTo(4.03, 20.05)
      ..cubicTo(1.53, 20.05, 1.91, 17.23, 3.69, 15.84)
      ..cubicTo(6.29, 13.74, 11.61, 13.74, 14.21, 15.84)
      ..cubicTo(15.99, 17.23, 16.37, 20.05, 13.87, 20.05)
      ..close(),
    line: Path()
      ..moveTo(14.87, 4.46)
      ..cubicTo(19.21, 4.49, 19.18, 10.73, 15.27, 11.15)
      ..moveTo(17.67, 14.71)
      ..cubicTo(21.32, 15.36, 23.6, 20.05, 19.53, 20.05)
      ..lineTo(18.7, 20.05),
  );

  static final pending = IconGlyph.figure(
    _group([_box(7.99, 2.5, 15.02, 6.13, 1.45), _disc(16.77, 16.62, 4.92)]),
    line: Path()
      ..moveTo(8, 4.27)
      ..lineTo(6.11, 4.27)
      ..quadraticBezierTo(3.51, 4.27, 3.51, 6.93)
      ..lineTo(3.51, 18.13)
      ..quadraticBezierTo(3.51, 20.73, 6.11, 20.73)
      ..lineTo(9.27, 20.73)
      ..moveTo(15, 4.27)
      ..lineTo(16.87, 4.27)
      ..quadraticBezierTo(19.48, 4.27, 19.48, 6.93)
      ..lineTo(19.48, 8.79),
    detail: Path()
      ..moveTo(16.77, 14.3)
      ..lineTo(16.77, 16.62)
      ..lineTo(18.28, 17.7),
    width: 1.57,
  );

  static final medal = IconGlyph.figure(
    _disc(12, 9.06, 6.58),
    line: Path()
      ..moveTo(7.35, 13.75)
      ..lineTo(5.6, 20.53)
      ..quadraticBezierTo(5.3, 21.98, 6.65, 21.23)
      ..lineTo(12, 18.34)
      ..lineTo(17.35, 21.23)
      ..quadraticBezierTo(18.7, 21.98, 18.4, 20.53)
      ..lineTo(16.65, 13.75),
    inlay: Path()
      ..moveTo(12, 5.44)
      ..lineTo(13.14, 7.75)
      ..lineTo(15.71, 8.14)
      ..lineTo(13.85, 9.94)
      ..lineTo(14.29, 12.47)
      ..lineTo(12, 11.28)
      ..lineTo(9.71, 12.47)
      ..lineTo(10.15, 9.94)
      ..lineTo(8.29, 8.14)
      ..lineTo(10.86, 7.75)
      ..close(),
  );

  static final verifiedUser = IconGlyph.figure(
    _shield(),
    detail: Path()
      ..moveTo(8.34, 11.47)
      ..lineTo(10.97, 14.11)
      ..lineTo(15.99, 9.11),
  );

  static final link = _chain();

  // 斜线穿过的两个短端收回到弧顶，避免切出两个孤立的小点。
  static IconGlyph _chain({bool trimTips = false}) {
    final ends = Path()
      ..moveTo(trimTips ? 7.21 : 9.56, 7.38)
      ..lineTo(7.21, 7.38)
      ..cubicTo(.92, 7.38, .92, 16.62, 7.21, 16.62)
      ..lineTo(9.56, 16.62)
      ..moveTo(14.44, 7.38)
      ..lineTo(16.79, 7.38)
      ..cubicTo(23.08, 7.38, 23.08, 16.62, 16.79, 16.62)
      ..lineTo(trimTips ? 16.79 : 14.44, 16.62);
    // 保留两端的开口，中间连接线两侧要能透出背景。
    final sides = Path.combine(
      ui.PathOperation.difference,
      ends,
      _box(6.04, 9.85, 17.96, 14.15, 2.15),
    );
    return IconGlyph._(
      null,
      line: ends
        ..moveTo(8, 12)
        ..lineTo(16, 12),
      fillShape: sides,
      stroke: 1.68,
      selectedLineWeight: 1.68,
    );
  }

  // 箭头穿过开口时，外侧保留实线，落在主体内的部分透出背景。
  static IconGlyph _crossingArrow(Path body, Path arrow) =>
      IconGlyph.figure(body, line: arrow, reveal: arrow);

  static final exportHistory = _crossingArrow(
    Path()
      ..moveTo(8.2, 4.62)
      ..lineTo(6.43, 4.62)
      ..quadraticBezierTo(3.18, 4.62, 3.18, 7.88)
      ..lineTo(3.18, 17.74)
      ..quadraticBezierTo(3.18, 21, 6.43, 21)
      ..lineTo(16.3, 21)
      ..quadraticBezierTo(19.54, 21, 19.54, 17.74)
      ..lineTo(19.54, 15.93),
    Path()
      ..moveTo(11, 13)
      ..lineTo(21.02, 2.98)
      ..moveTo(13.55, 2.98)
      ..lineTo(21.02, 2.98)
      ..lineTo(21.02, 10.45),
  );

  // 上传和下载只填到托盘圆角的起点，箭尖与托盘之间留空。
  static final _transferTray = Path()
    ..moveTo(3.16, 17.86)
    ..quadraticBezierTo(3.16, 20.94, 6.21, 20.94)
    ..lineTo(17.79, 20.94)
    ..quadraticBezierTo(20.84, 20.94, 20.84, 17.86);
  static final _transferSides = Path()
    ..moveTo(3.16, 14.91)
    ..lineTo(3.16, 17.86)
    ..moveTo(20.84, 17.86)
    ..lineTo(20.84, 14.91);

  static IconGlyph _transfer(Path arrow, {double width = 1.68}) =>
      IconGlyph.figure(
        _group([arrow, _transferTray]),
        line: _transferSides,
        width: width,
      );

  static final download = _transfer(
    Path()
      ..moveTo(12, 2.84)
      ..lineTo(12, 15.15)
      ..moveTo(6.98, 10.23)
      ..lineTo(12, 15.25)
      ..lineTo(17.02, 10.23),
  );

  static final assistant = IconGlyph.figure(
    _spark(10.17, 13.58, 7.93),
    solid: _spark(18.5, 5.67, 3.96),
  );

  static Path _spark(double x, double y, double r) => Path()
    ..moveTo(x, y - r)
    ..cubicTo(x + r * .15, y - r * .28, x + r * .28, y - r * .15, x + r, y)
    ..cubicTo(x + r * .28, y + r * .15, x + r * .15, y + r * .28, x, y + r)
    ..cubicTo(x - r * .15, y + r * .28, x - r * .28, y + r * .15, x - r, y)
    ..cubicTo(x - r * .28, y - r * .15, x - r * .15, y - r * .28, x, y - r)
    ..close();

  static final logout = _crossingArrow(
    Path()
      ..moveTo(11.44, 3.23)
      ..lineTo(6.12, 3.23)
      ..quadraticBezierTo(3.05, 3.23, 3.05, 6.3)
      ..lineTo(3.05, 17.7)
      ..quadraticBezierTo(3.05, 20.77, 6.12, 20.77)
      ..lineTo(11.44, 20.77),
    Path()
      ..moveTo(9.41, 12)
      ..lineTo(21.08, 12)
      ..moveTo(16.62, 7.54)
      ..lineTo(21.08, 12)
      ..lineTo(16.62, 16.46),
  );

  // 阅读、界面与手势
  static final listView = IconGlyph.outline(
    Path()
      ..moveTo(8.4, 5.64)
      ..lineTo(21, 5.64)
      ..moveTo(8.4, 12)
      ..lineTo(21, 12)
      ..moveTo(8.4, 18.36)
      ..lineTo(21, 18.36),
    solid: _group([
      for (final y in [5.64, 12.0, 18.36]) _disc(3.92, y, 1.24),
    ]),
  );
  static final detailedList = IconGlyph.outline(
    Path()
      ..moveTo(3.5, 4.37)
      ..lineTo(20.5, 4.37)
      ..moveTo(3.5, 8.65)
      ..lineTo(13.16, 8.65)
      ..moveTo(3.5, 15.35)
      ..lineTo(20.5, 15.35)
      ..moveTo(3.5, 19.63)
      ..lineTo(13.16, 19.63),
  );
  static final mouse = IconGlyph.figure(
    _box(5.14, 2.4, 18.86, 21.6, 6.86),
    detail: Path()
      ..moveTo(12, 6.47)
      ..lineTo(12, 9.54),
  );
  static final fingerTap = IconGlyph.figure(
    Path()
      ..moveTo(10.27, 21.2)
      ..lineTo(4.65, 15.42)
      ..cubicTo(3.18, 13.77, 5.13, 11.9, 6.8, 12.96)
      ..lineTo(9.16, 14.56)
      ..lineTo(9.16, 7.7)
      ..cubicTo(9.16, 5.55, 12.22, 5.55, 12.22, 7.7)
      ..lineTo(12.22, 11.01)
      ..lineTo(17.3, 12.11)
      ..quadraticBezierTo(20.65, 12.89, 19.66, 16.27)
      ..lineTo(18.29, 21.2)
      ..close(),
    line: Path()
      ..moveTo(6.26, 10.74)
      ..cubicTo(2.51, 3.62, 13.33, -.93, 15.36, 6.66),
    width: 1.59,
  );
  static final gesture = IconGlyph.outline(
    Path()
      ..moveTo(2.49, 14.99)
      ..cubicTo(6.29, 14.94, 14.44, 2.74, 9.04, 2.74)
      ..cubicTo(3.61, 2.74, 1.63, 23.74, 9.61, 20.86)
      ..cubicTo(14.67, 19.05, 18.51, 8.75, 14.86, 8.75)
      ..cubicTo(11.71, 8.75, 10.3, 19.74, 16.44, 17.31)
      ..lineTo(21.57, 15.18),
  );
  static final themeMode = IconGlyph.figure(
    Path()
      ..moveTo(9.12, 3.09)
      ..cubicTo(4.23, 4.68, 1.56, 9.91, 3.17, 14.88)
      ..cubicTo(5.89, 23.48, 18.09, 23.48, 20.91, 14.88)
      ..cubicTo(13.14, 17.13, 6.87, 10.86, 9.12, 3.09)
      ..close(),
    solid: _spark(16.4, 7.54, 4.89),
  );
  static final corner = IconGlyph.figure(
    Path()
      ..moveTo(3.21, 3.21)
      ..lineTo(11.62, 3.21)
      ..cubicTo(17.44, 3.21, 20.79, 6.56, 20.79, 12.38)
      ..lineTo(20.79, 20.79),
    line: Path()
      ..moveTo(3.21, 8.55)
      ..lineTo(3.21, 10.72)
      ..moveTo(3.21, 14.81)
      ..lineTo(3.21, 16.09)
      ..moveTo(3.21, 20.79)
      ..lineTo(4.05, 20.79)
      ..moveTo(8.55, 20.79)
      ..lineTo(10.72, 20.79)
      ..moveTo(14.81, 20.79)
      ..lineTo(15.8, 20.79),
  );
  static final contrast = IconGlyph.figure(
    _disc(12, 12, 9.28),
    solid: Path()
      ..arcTo(
        const Rect.fromLTRB(2.72, 2.72, 21.28, 21.28),
        -math.pi / 2,
        math.pi,
        true,
      )
      ..close(),
    cutout: Path()
      ..arcTo(
        const Rect.fromLTRB(5.56, 5.56, 18.44, 18.44),
        -math.pi / 2,
        -math.pi,
        true,
      )
      ..close(),
  );
  // 保留相框的四个圆角，破图只在上下两条直边留出断口。
  static Path _photoFrame({bool broken = false}) {
    const corner = Radius.circular(3.51);
    final frame = Path()
      ..moveTo(10.67, 3.56)
      ..lineTo(6.14, 3.56)
      ..arcToPoint(const Offset(2.63, 7.07), radius: corner, clockwise: false)
      ..lineTo(2.63, 16.93)
      ..arcToPoint(const Offset(6.14, 20.44), radius: corner, clockwise: false);
    if (broken) {
      frame
        ..lineTo(9.83, 20.44)
        ..lineTo(14.75, 12.28)
        ..lineTo(11.44, 11.82)
        ..lineTo(15.52, 3.56)
        ..moveTo(14.68, 20.44);
    }
    frame
      ..lineTo(17.86, 20.44)
      ..arcToPoint(const Offset(21.37, 16.93), radius: corner, clockwise: false)
      ..lineTo(21.37, 7.07)
      ..arcToPoint(const Offset(17.86, 3.56), radius: corner, clockwise: false)
      ..lineTo(15.52, 3.56);
    if (!broken) frame.close();
    return frame;
  }

  static final _photoSun = _disc(8.15, 8.84, 1.78);
  static final photo = IconGlyph.figure(
    _photoFrame(),
    detail: Path()
      ..moveTo(2.95, 18.49)
      ..lineTo(7.28, 14.1)
      ..quadraticBezierTo(8.38, 13, 9.47, 14.09)
      ..lineTo(11.2, 15.8)
      ..lineTo(16.03, 10.9)
      ..quadraticBezierTo(17.25, 9.67, 18.5, 10.9)
      ..lineTo(21.37, 13.82),
    inlay: _photoSun,
  );
  static final appBadge = IconGlyph.figure(
    _group([_box(2.56, 2.56, 21.44, 21.44, 5.5), _disc(12, 12, 4.59)])
      ..fillType = PathFillType.evenOdd,
  );
  static final textSize = IconGlyph.outline(
    Path()
      ..moveTo(2.46, 6.4)
      ..lineTo(2.46, 4.26)
      ..lineTo(15.22, 4.26)
      ..lineTo(15.22, 6.4)
      ..moveTo(8.84, 4.26)
      ..lineTo(8.84, 19.74)
      ..moveTo(6.25, 19.74)
      ..lineTo(11.43, 19.74)
      ..moveTo(13.21, 11.4)
      ..lineTo(13.21, 10.05)
      ..lineTo(21.56, 10.05)
      ..lineTo(21.56, 11.4)
      ..moveTo(17.39, 10.05)
      ..lineTo(17.39, 19.74)
      ..moveTo(15.81, 19.74)
      ..lineTo(18.97, 19.74),
  );
  static final smile = IconGlyph._(
    _disc(12, 12, 9.31),
    stroke: 1.68,
    detail: Path()
      ..moveTo(8.61, 9.38)
      ..lineTo(8.61, 9.75)
      ..moveTo(15.39, 9.38)
      ..lineTo(15.39, 9.75)
      ..moveTo(8.36, 14.59)
      ..cubicTo(9.84, 17.68, 14.16, 17.68, 15.64, 14.59),
    inside: 1.77,
  );

  static final display = IconGlyph.figure(
    _box(2.27, 3.66, 21.73, 16.68, 2.7),
    line: Path()
      ..moveTo(12, 16.68)
      ..lineTo(12, 20.49)
      ..moveTo(7.75, 20.49)
      ..lineTo(16.25, 20.49),
  );
  static final cards = IconGlyph.figure(
    _group([
      _box(2.88, 3.03, 21.12, 8.88, 1.87),
      _box(2.88, 12.33, 21.12, 20.97, 1.87),
    ]),
  );
  static final swipe = IconGlyph.outline(
    Path()
      ..moveTo(3.3, 17.61)
      ..cubicTo(3.3, 10.32, 9.25, 6.39, 19.92, 8.14)
      ..moveTo(16.04, 3.19)
      ..lineTo(20.9, 8.33)
      ..lineTo(15.5, 12.68),
    solid: _disc(3.3, 18.27, 1.84),
  );
  static final motion = IconGlyph.figure(
    _disc(15.13, 12, 6.53),
    line: Path()
      ..moveTo(9.32, 4.19)
      ..cubicTo(4.04, 7.94, 4.04, 16.06, 9.32, 19.81)
      ..moveTo(4.04, 5.34)
      ..cubicTo(1.39, 9.42, 1.39, 14.58, 4.04, 18.66),
  );
  static final blur = IconGlyph.outline(
    Path(),
    solid: _group([
      for (var i = -2; i <= 2; i++)
        for (var j = -2; j <= 2; j++)
          if (i.abs() + j.abs() <= 3)
            _disc(
              12 + 4.32 * i,
              12 + 4.32 * j,
              1.98 - .34 * (i.abs() + j.abs()),
            ),
    ]),
  );
  static final preview = IconGlyph.figure(
    Path()
      ..moveTo(2, 12)
      ..cubicTo(6.3, 3, 17.7, 3, 22, 12)
      ..cubicTo(17.7, 21, 6.3, 21, 2, 12)
      ..close(),
    detail: _disc(12, 12, 3.17),
  );
  static final _funnel = Path()
    ..moveTo(3.79, 3.72)
    ..lineTo(20.21, 3.72)
    ..quadraticBezierTo(22.41, 3.72, 20.9, 5.56)
    ..lineTo(14.28, 13.13)
    ..lineTo(14.28, 18.63)
    ..lineTo(9.72, 20.99)
    ..lineTo(9.72, 13.13)
    ..lineTo(3.1, 5.56)
    ..quadraticBezierTo(1.59, 3.72, 3.79, 3.72)
    ..close();
  static final filter = IconGlyph._(_funnel, stroke: 1.68);

  // 标题行右下角留给屏蔽标记，减号镂空透出背景。
  static final keywordFilter = IconGlyph.outline(
    Path()
      ..moveTo(3.05, 5.16)
      ..lineTo(20.95, 5.16)
      ..moveTo(3.05, 11.04)
      ..lineTo(13.1, 11.04)
      ..moveTo(3.05, 16.92)
      ..lineTo(9.7, 16.92),
    solid: _disc(17.45, 16.92, 4.87)
      ..fillType = PathFillType.evenOdd
      ..addPath(_box(14.68, 16.12, 20.22, 17.72, .8), Offset.zero),
  );

  static final key = IconGlyph.figure(
    Path()
      ..moveTo(10.97, 15.15)
      ..lineTo(10.97, 17.92)
      ..lineTo(7.95, 17.92)
      ..lineTo(7.95, 21.05)
      ..lineTo(3.16, 21.05)
      ..lineTo(3.16, 16.89)
      ..lineTo(10.06, 9.99)
      ..cubicTo(8.38, 2, 18.13, -.18, 20.74, 6.28)
      ..cubicTo(22.42, 10.86, 18.45, 15.19, 14.16, 13.96)
      ..lineTo(12.96, 15.15)
      ..close(),
    inlay: _disc(16.8, 7.08, 1.32),
  );
  static final compass = IconGlyph.figure(
    _disc(12, 12, 9.3),
    detail: Path()
      ..moveTo(16.58, 7.42)
      ..lineTo(13.69, 13.69)
      ..lineTo(7.42, 16.58)
      ..lineTo(10.31, 10.31)
      ..close(),
  );
  static final folder = IconGlyph.figure(
    Path()
      ..moveTo(2.44, 6.46)
      ..quadraticBezierTo(2.44, 3.59, 5.31, 3.59)
      ..lineTo(9.18, 3.59)
      ..lineTo(12.26, 6.68)
      ..lineTo(18.69, 6.68)
      ..quadraticBezierTo(21.56, 6.68, 21.56, 9.55)
      ..lineTo(21.56, 17.54)
      ..quadraticBezierTo(21.56, 20.41, 18.69, 20.41)
      ..lineTo(5.31, 20.41)
      ..quadraticBezierTo(2.44, 20.41, 2.44, 17.54)
      ..close(),
  );
  static IconGlyph _calendar({Path? mark, Path? dots}) => IconGlyph.figure(
    _box(3.12, 4.68, 20.88, 21.14, 3.19),
    line: Path()
      ..moveTo(7.82, 2.47)
      ..lineTo(7.82, 6.34)
      ..moveTo(16.18, 2.47)
      ..lineTo(16.18, 6.34),
    detail: _group([
      Path()
        ..moveTo(3.12, 9.45)
        ..lineTo(20.88, 9.45),
      ?mark,
    ]),
    inlay: dots,
  );

  static final calendar = _calendar(
    dots: _group([
      for (final y in [13.25, 17.25])
        for (final x in [7.67, 12.0, 16.33]) _disc(x, y, .96),
    ]),
  );
  static final checklist = IconGlyph.outline(
    Path()
      ..moveTo(2.62, 6.76)
      ..lineTo(4.88, 9.02)
      ..lineTo(9.04, 4.86)
      ..moveTo(12.55, 6.94)
      ..lineTo(21.36, 6.94)
      ..moveTo(2.62, 16.73)
      ..lineTo(4.88, 18.99)
      ..lineTo(9.04, 14.83)
      ..moveTo(12.55, 16.91)
      ..lineTo(21.36, 16.91),
  );

  // 网络、数据管理与诊断
  static final reload = IconGlyph.outline(
    Path()
      ..moveTo(20.18, 9.06)
      ..cubicTo(17.34, .68, 5.36, 1.96, 3.57, 10.05)
      ..cubicTo(1.19, 20.66, 16.35, 25.26, 20.32, 14.9)
      ..moveTo(14.94, 9.06)
      ..lineTo(20.18, 9.06)
      ..lineTo(20.18, 3.82),
  );
  static Path _browserFrame() => _box(2.41, 3.73, 21.59, 20.27, 3.04);

  static final webView = IconGlyph.figure(
    _browserFrame(),
    detail: Path()
      ..moveTo(2.41, 9.92)
      ..lineTo(21.59, 9.92),
    inlay: _group([_disc(6.16, 6.89, .96), _disc(9.57, 6.89, .96)]),
  );
  static final fingerprint = IconGlyph.outline(
    Path()
      ..moveTo(2.93, 12.35)
      ..cubicTo(2.26, .26, 19.25, -1.16, 21.04, 10.32)
      ..moveTo(4.66, 17.39)
      ..cubicTo(7.44, 14.16, 5.47, 11.95, 6.96, 9.08)
      ..cubicTo(9.71, 3.96, 17.03, 6.19, 17.53, 11.35)
      ..quadraticBezierTo(17.74, 14.65, 19.86, 16.56)
      ..moveTo(7.65, 20.11)
      ..cubicTo(11.4, 15.93, 8.1, 10.11, 11.87, 10.11)
      ..cubicTo(15.52, 10.11, 12.19, 15.16, 17.34, 19.57)
      ..moveTo(11.44, 17.53)
      ..quadraticBezierTo(11.71, 19.61, 13.48, 21.44),
    width: 1.52,
  );
  static final swap = IconGlyph.outline(
    Path()
      ..moveTo(2.86, 7.46)
      ..lineTo(20.97, 7.46)
      ..lineTo(16.81, 3.31)
      ..moveTo(21.14, 16.54)
      ..lineTo(3.03, 16.54)
      ..lineTo(7.19, 20.69),
  );
  static final timer = IconGlyph.figure(
    _disc(12, 13.45, 8.03),
    line: Path()
      ..moveTo(9.42, 2.23)
      ..lineTo(14.58, 2.23)
      ..moveTo(17.99, 7.91)
      ..lineTo(19.87, 6.03),
    detail: Path()
      ..moveTo(12, 13.45)
      ..lineTo(15.2, 10.25),
  );
  static final _cloud = Path()
    ..moveTo(6.09, 18.51)
    ..cubicTo(.96, 18.51, .18, 11.07, 5.55, 9.81)
    ..cubicTo(5.87, 1.58, 17.63, 1.13, 18.24, 9.67)
    ..cubicTo(23.7, 10.39, 23.48, 18.51, 17.86, 18.51);
  static final cloud = IconGlyph.figure(Path.from(_cloud)..close());
  static final cloudUpload = _crossingArrow(
    _cloud,
    Path()
      ..moveTo(12, 20.82)
      ..lineTo(12, 10.7)
      ..moveTo(8.27, 14.43)
      ..lineTo(12, 10.7)
      ..lineTo(15.73, 14.43),
  );
  static final diagnose = IconGlyph.figure(
    _disc(10.44, 10.44, 7.75),
    line: Path()
      ..moveTo(16.11, 16.11)
      ..lineTo(21.32, 21.32),
    detail: Path()
      ..moveTo(5.77, 10.59)
      ..lineTo(8.04, 10.59)
      ..lineTo(9.4, 7.33)
      ..lineTo(11.46, 13.52)
      ..lineTo(12.98, 10.59)
      ..lineTo(15.21, 10.59),
    width: 1.59,
  );
  static final debug = IconGlyph.figure(
    _box(6.43, 5.19, 17.57, 21.18, 5.57),
    line: Path()
      ..moveTo(9.3, 5.72)
      ..lineTo(6.97, 2.74)
      ..moveTo(14.7, 5.72)
      ..lineTo(17.03, 2.74)
      ..moveTo(3.17, 7.77)
      ..lineTo(6.55, 10.8)
      ..moveTo(20.83, 7.77)
      ..lineTo(17.45, 10.8)
      ..moveTo(2.49, 14.01)
      ..lineTo(6.43, 14.01)
      ..moveTo(21.51, 14.01)
      ..lineTo(17.57, 14.01)
      ..moveTo(3.17, 20.05)
      ..lineTo(6.91, 17.71)
      ..moveTo(20.83, 20.05)
      ..lineTo(17.09, 17.71),
    detail: Path()
      ..moveTo(6.6, 10.8)
      ..lineTo(17.4, 10.8)
      ..moveTo(12, 10.8)
      ..lineTo(12, 16.47),
    width: 1.56,
  );
  static final clean = IconGlyph.figure(
    Path()
      ..moveTo(17.61, 12.12)
      ..lineTo(10.86, 5.37)
      ..quadraticBezierTo(9.98, 4.49, 9.05, 5.42)
      ..lineTo(6.47, 8)
      ..quadraticBezierTo(4.83, 10.05, 2.49, 10.65)
      ..quadraticBezierTo(4.67, 19.73, 14.39, 21.47)
      ..quadraticBezierTo(14.89, 18.37, 17.66, 15.21)
      ..quadraticBezierTo(19.16, 13.67, 17.61, 12.12)
      ..close(),
    detail: Path()
      ..moveTo(6.47, 8)
      ..lineTo(15.92, 17.45)
      ..moveTo(6.14, 17.38)
      ..lineTo(8.44, 15.08),
    line: Path()
      ..moveTo(12.16, 7.28)
      ..lineTo(17.16, 2.42),
  );
  static final _databaseTop = Path()
    ..addOval(const Rect.fromLTRB(3.84, 2.72, 20.16, 9.97));
  static final database = IconGlyph._(
    Path()
      ..moveTo(3.84, 6.34)
      ..lineTo(3.84, 17.68)
      ..cubicTo(3.84, 22.51, 20.16, 22.51, 20.16, 17.68)
      ..lineTo(20.16, 6.34),
    line: _databaseTop,
    fillShape: _databaseTop,
    reveal: _databaseTop,
    detail: Path()
      ..moveTo(3.84, 12)
      ..cubicTo(3.84, 16.83, 20.16, 16.83, 20.16, 12),
    stroke: 1.68,
    inside: 1.68,
    selectedLineWeight: 1.68,
  );
  static final sourceCode = IconGlyph.outline(
    Path()
      ..moveTo(7.23, 7.18)
      ..lineTo(2.34, 12)
      ..lineTo(7.23, 16.82)
      ..moveTo(16.77, 7.18)
      ..lineTo(21.66, 12)
      ..lineTo(16.77, 16.82)
      ..moveTo(14.2, 3.72)
      ..lineTo(9.8, 20.28),
  );
  static final cookie = IconGlyph.figure(
    Path()
      ..moveTo(13.94, 2.78)
      ..cubicTo(6.91, 1.34, 1.88, 7.14, 2.77, 13.43)
      ..cubicTo(4.56, 24.7, 20.47, 23.61, 21.41, 12.98)
      ..quadraticBezierTo(17.21, 12.76, 17.27, 8.63)
      ..quadraticBezierTo(12.94, 7.44, 13.94, 2.78)
      ..close(),
    inlay: _group([
      _disc(8.38, 9.14, 1.41),
      _disc(8.79, 15.36, 1.11),
      _disc(14.49, 14.26, 1.46),
    ]),
  );
  static final scan = IconGlyph.figure(
    _box(7.08, 6.34, 16.92, 17.66, 1.56),
    line: Path()
      ..moveTo(3, 7)
      ..lineTo(3, 4.64)
      ..quadraticBezierTo(3, 2.91, 4.77, 2.91)
      ..lineTo(7.13, 2.91)
      ..moveTo(21, 7)
      ..lineTo(21, 4.64)
      ..quadraticBezierTo(21, 2.91, 19.23, 2.91)
      ..lineTo(16.87, 2.91)
      ..moveTo(3, 17)
      ..lineTo(3, 19.36)
      ..quadraticBezierTo(3, 21.09, 4.77, 21.09)
      ..lineTo(7.13, 21.09)
      ..moveTo(21, 17)
      ..lineTo(21, 19.36)
      ..quadraticBezierTo(21, 21.09, 19.23, 21.09)
      ..lineTo(16.87, 21.09),
  );

  static final login = _crossingArrow(
    Path()
      ..moveTo(12.56, 3.23)
      ..lineTo(17.88, 3.23)
      ..quadraticBezierTo(20.95, 3.23, 20.95, 6.3)
      ..lineTo(20.95, 17.7)
      ..quadraticBezierTo(20.95, 20.77, 17.88, 20.77)
      ..lineTo(12.56, 20.77),
    Path()
      ..moveTo(2.92, 12)
      ..lineTo(14.59, 12)
      ..moveTo(10.13, 7.54)
      ..lineTo(14.59, 12)
      ..lineTo(10.13, 16.46),
  );
  static final _qrCenters = _group([
    _disc(6.5, 6.5, 1.04),
    _disc(17.5, 6.5, 1.04),
    _disc(6.5, 17.5, 1.04),
  ]);
  static final qrCode = IconGlyph.figure(
    _group([
      _box(3.1, 3.1, 9.9, 9.9, 1.35),
      _box(14.1, 3.1, 20.9, 9.9, 1.35),
      _box(3.1, 14.1, 9.9, 20.9, 1.35),
    ]),
    line: Path()
      ..moveTo(14.1, 17.02)
      ..lineTo(14.1, 14.1)
      ..lineTo(17.1, 14.1)
      ..moveTo(20.9, 14.1)
      ..lineTo(20.9, 16.94)
      ..lineTo(17.92, 16.94)
      ..lineTo(17.92, 20.9)
      ..lineTo(20.9, 20.9),
    solid: _group([_qrCenters, _disc(14.1, 20.9, 1.04)]),
    cutout: _qrCenters,
    width: 1.56,
  );
  static final account = IconGlyph.figure(
    _disc(12, 12, 9.36),
    detail: _disc(12, 9.34, 3.11)
      ..moveTo(5.61, 18.49)
      ..cubicTo(7.45, 13.42, 16.55, 13.42, 18.39, 18.49),
  );
  static final sync = IconGlyph.outline(
    Path()
      ..moveTo(2.82, 10.23)
      ..cubicTo(4.84, 1.96, 15.08, .9, 20.55, 8.29)
      ..moveTo(15.35, 8.29)
      ..lineTo(20.55, 8.29)
      ..lineTo(20.55, 3.07)
      ..moveTo(21.18, 13.77)
      ..cubicTo(19.16, 22.04, 8.92, 23.1, 3.45, 15.71)
      ..moveTo(8.65, 15.71)
      ..lineTo(3.45, 15.71)
      ..lineTo(3.45, 20.93),
  );
  static final backup = IconGlyph.figure(
    _box(2.92, 7.53, 21.08, 21.09, 2.93),
    line: Path()
      ..moveTo(4.87, 3.08)
      ..lineTo(19.13, 3.08),
    detail: Path()
      ..moveTo(9.3, 12.32)
      ..lineTo(14.7, 12.32),
  );
  static final festival = IconGlyph.figure(
    Path()
      ..moveTo(3.1, 19.94)
      ..lineTo(7.21, 7.74)
      ..quadraticBezierTo(7.72, 6.22, 8.85, 7.35)
      ..lineTo(16.63, 15.13)
      ..quadraticBezierTo(17.76, 16.26, 16.24, 16.77)
      ..lineTo(4.05, 20.9)
      ..quadraticBezierTo(2.51, 21.47, 3.1, 19.94),
    detail: Path()
      ..moveTo(6.2, 11.69)
      ..lineTo(12.31, 17.8),
    line: Path()
      ..moveTo(12.24, 5.7)
      ..lineTo(12.85, 2.69)
      ..moveTo(15.75, 8.25)
      ..lineTo(19.25, 4.75)
      ..moveTo(18.3, 11.76)
      ..lineTo(21.31, 11.15),
  );

  static final lightMode = IconGlyph.figure(
    _disc(12, 12, 5.47),
    line: Path()
      ..moveTo(12, 1.88)
      ..lineTo(12, 3.58)
      ..moveTo(12, 20.42)
      ..lineTo(12, 22.12)
      ..moveTo(1.88, 12)
      ..lineTo(3.58, 12)
      ..moveTo(20.42, 12)
      ..lineTo(22.12, 12)
      ..moveTo(4.83, 4.83)
      ..lineTo(6.04, 6.04)
      ..moveTo(17.96, 17.96)
      ..lineTo(19.17, 19.17)
      ..moveTo(4.83, 19.17)
      ..lineTo(6.04, 17.96)
      ..moveTo(17.96, 6.04)
      ..lineTo(19.17, 4.83),
  );

  static final routeSplit = IconGlyph.outline(
    Path()
      ..moveTo(12, 21.22)
      ..lineTo(12, 15.1)
      ..lineTo(4.28, 7.38)
      ..lineTo(4.28, 2.78)
      ..moveTo(12, 15.1)
      ..lineTo(19.72, 7.38)
      ..lineTo(19.72, 2.78)
      ..moveTo(1.48, 5.58)
      ..lineTo(4.28, 2.78)
      ..lineTo(7.08, 5.58)
      ..moveTo(16.92, 5.58)
      ..lineTo(19.72, 2.78)
      ..lineTo(22.52, 5.58),
  );
  static final phone = IconGlyph.figure(
    _box(5.4, 2.34, 18.6, 21.66, 2.98),
    detail: Path()
      ..moveTo(10.15, 18.23)
      ..lineTo(13.85, 18.23),
  );
}
