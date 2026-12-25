part of 'icon_painters.dart';

abstract final class NavigationGlyph {
  // 门洞属于外轮廓，填充后仍然透出背景。
  static final home = IconGlyph._(
    Path()
      ..moveTo(4.5, 9.0)
      ..lineTo(11.05, 3.34)
      ..quadraticBezierTo(12, 2.52, 12.95, 3.34)
      ..lineTo(19.5, 9.0)
      ..lineTo(19.5, 18.95)
      ..quadraticBezierTo(19.5, 20.65, 17.8, 20.65)
      ..lineTo(14.55, 20.65)
      ..lineTo(14.55, 14.63)
      ..quadraticBezierTo(14.55, 13.65, 13.57, 13.65)
      ..lineTo(10.43, 13.65)
      ..quadraticBezierTo(9.45, 13.65, 9.45, 14.63)
      ..lineTo(9.45, 20.65)
      ..lineTo(6.2, 20.65)
      ..quadraticBezierTo(4.5, 20.65, 4.5, 18.95)
      ..close(),
    line: Path()
      ..moveTo(2.04, 11.12)
      ..lineTo(5.52, 8.12)
      ..moveTo(18.48, 8.12)
      ..lineTo(21.96, 11.12),
    stroke: 1.68,
  );

  static final miniApps = IconGlyph._(
    _group([
      _box(3.64, 3.94, 9.96, 10.26, 1.36),
      _box(3.64, 14, 9.96, 20.32, 1.36),
      _box(13.7, 14, 20.02, 20.32, 1.36),
      _diamond(16.86, 7.1, 4.21, 4.21, .78),
    ]),
    stroke: 1.57,
  );

  // 星环只画可见的前半圈，球面内的部分在选中时镂空。
  static final metaverse = IconGlyph._(
    _disc(12, 12, 7.76),
    line: Path()
      ..moveTo(4.3, 11.02)
      ..cubicTo(2.42, 12.72, .95, 14.8, 1.88, 15.92)
      ..cubicTo(3.38, 17.73, 9.45, 16.11, 14.45, 13.61)
      ..cubicTo(19.18, 11.25, 23.29, 8.38, 22.05, 6.58)
      ..quadraticBezierTo(21.28, 5.42, 17.45, 6.4),
    reveal: Path()
      ..moveTo(4.15, 16.69)
      ..cubicTo(6.8, 16.78, 11.12, 15.28, 14.45, 13.61)
      ..quadraticBezierTo(17.92, 11.9, 20.02, 10.2),
    stroke: 1.59,
    inside: 1.56,
  );

  static final profile = IconGlyph._(
    _group([
      _disc(12, 6.87, 4.02),
      Path()
        ..moveTo(4.17, 19.53)
        ..cubicTo(4.17, 16.12, 7.65, 13.96, 12, 13.96)
        ..cubicTo(16.35, 13.96, 19.83, 16.12, 19.83, 19.53)
        ..quadraticBezierTo(19.83, 20.77, 18.36, 20.77)
        ..lineTo(5.64, 20.77)
        ..quadraticBezierTo(4.17, 20.77, 4.17, 19.53)
        ..close(),
    ]),
    stroke: 1.69,
  );

  static final bookmark = IconGlyph._(
    Path()
      ..moveTo(5.68, 5.16)
      ..quadraticBezierTo(5.68, 2.95, 7.89, 2.95)
      ..lineTo(16.11, 2.95)
      ..quadraticBezierTo(18.32, 2.95, 18.32, 5.16)
      ..lineTo(18.32, 20.63)
      ..quadraticBezierTo(18.32, 21.41, 17.7, 20.96)
      ..lineTo(12, 16.78)
      ..lineTo(6.3, 20.96)
      ..quadraticBezierTo(5.68, 21.41, 5.68, 20.63)
      ..close(),
    stroke: 1.7,
  );

  // 表盘保持开口，选中时只加粗箭头和指针。
  static final history = IconGlyph._(
    null,
    line: Path()
      ..moveTo(3.59, 8.38)
      ..cubicTo(5.03, 5.08, 8.31, 2.81, 12.13, 2.81)
      ..cubicTo(17.26, 2.81, 21.41, 6.96, 21.41, 12.09)
      ..cubicTo(21.41, 17.22, 17.26, 21.37, 12.13, 21.37)
      ..cubicTo(7.17, 21.37, 3.12, 17.48, 2.86, 12.58)
      ..moveTo(3.59, 4.22)
      ..lineTo(3.59, 8.38)
      ..lineTo(7.75, 8.38)
      ..moveTo(12.13, 7.33)
      ..lineTo(12.13, 12.09)
      ..lineTo(15.73, 14.2),
    lineWeight: 1.64,
    selectedLineWeight: 2.14,
  );

  // 折角纸张与私信的信封区分开，折痕和两行文字共用镂空处理。
  static final draft = IconGlyph._(
    Path()
      ..moveTo(7.1, 2.65)
      ..lineTo(13.05, 2.65)
      ..quadraticBezierTo(13.8, 2.65, 14.36, 3.21)
      ..lineTo(18.96, 7.81)
      ..quadraticBezierTo(19.52, 8.37, 19.52, 9.12)
      ..lineTo(19.52, 18.6)
      ..quadraticBezierTo(19.52, 21.35, 16.77, 21.35)
      ..lineTo(7.1, 21.35)
      ..quadraticBezierTo(4.35, 21.35, 4.35, 18.6)
      ..lineTo(4.35, 5.4)
      ..quadraticBezierTo(4.35, 2.65, 7.1, 2.65)
      ..close(),
    detail: Path()
      ..moveTo(13.32, 3.2)
      ..lineTo(13.32, 7.24)
      ..quadraticBezierTo(13.32, 8.82, 14.9, 8.82)
      ..lineTo(18.98, 8.82)
      ..moveTo(8.15, 12.64)
      ..lineTo(15.72, 12.64)
      ..moveTo(8.15, 16.44)
      ..lineTo(12.69, 16.44),
    inside: 1.46,
  );

  static final mail = IconGlyph._(
    _box(2.23, 4.8, 21.77, 19.2, 2.0),
    detail: Path()
      ..moveTo(2.9, 5.65)
      ..lineTo(11.15, 12.54)
      ..quadraticBezierTo(12, 13.25, 12.85, 12.54)
      ..lineTo(21.1, 5.65),
    stroke: 1.59,
    inside: 1.52,
  );

  static final chat = IconGlyph._(
    Path()
      ..moveTo(6.84, 3.72)
      ..lineTo(17.16, 3.72)
      ..cubicTo(20.12, 3.72, 21.55, 5.15, 21.55, 8.11)
      ..lineTo(21.55, 13.37)
      ..cubicTo(21.55, 16.3, 20.12, 17.77, 17.16, 17.77)
      ..lineTo(10.64, 17.77)
      ..lineTo(5.91, 21.08)
      ..quadraticBezierTo(5.28, 21.51, 5.28, 20.74)
      ..lineTo(5.28, 17.53)
      ..cubicTo(3.33, 17.06, 2.45, 15.54, 2.45, 13.37)
      ..lineTo(2.45, 8.11)
      ..cubicTo(2.45, 5.15, 3.88, 3.72, 6.84, 3.72)
      ..close(),
    detail: Path()
      ..moveTo(7.58, 8.87)
      ..lineTo(16.42, 8.87)
      ..moveTo(7.58, 12.59)
      ..lineTo(12.85, 12.59),
    stroke: 1.57,
    inside: 1.44,
  );

  static final followingFeed = IconGlyph._(
    _disc(5.95, 18.05, 1.96),
    line: Path()
      ..moveTo(4.22, 10.24)
      ..cubicTo(9.48, 10.24, 13.76, 14.52, 13.76, 19.78)
      ..moveTo(4.22, 3.8)
      ..cubicTo(13.04, 3.8, 20.2, 10.96, 20.2, 19.78),
    stroke: 1.68,
    lineWeight: 1.78,
    selectedLineWeight: 2.35,
  );

  static final notification = _bell();
  // 跟踪显示未读计数。铃身内的圆点选中时镂空，和右上角未读角标区分。
  static final notificationTracking = _bell(detail: _disc(12, 10.86, .92));
  static final notificationWatching = _bell(ringing: true);
  static final _bellBody = Path()
    ..moveTo(6.12, 9.23)
    ..cubicTo(6.12, 5.75, 8.55, 3.37, 12, 3.37)
    ..cubicTo(15.45, 3.37, 17.88, 5.75, 17.88, 9.23)
    ..lineTo(17.88, 13.08)
    ..cubicTo(17.88, 14.3, 18.27, 14.88, 19.46, 16.35)
    ..quadraticBezierTo(20.08, 17.19, 18.93, 17.19)
    ..lineTo(5.07, 17.19)
    ..quadraticBezierTo(3.92, 17.19, 4.54, 16.35)
    ..cubicTo(5.73, 14.88, 6.12, 14.3, 6.12, 13.08)
    ..close();

  static IconGlyph _bell({Path? detail, bool ringing = false}) {
    final line = Path()
      ..moveTo(12, 2.03)
      ..lineTo(12, 3.28)
      ..moveTo(9.68, 20.1)
      ..cubicTo(10.64, 21.8, 13.36, 21.8, 14.32, 20.1);
    if (ringing) {
      line
        ..moveTo(4.56, 2.95)
        ..quadraticBezierTo(2.08, 5.6, 2.08, 9.46)
        ..moveTo(19.44, 2.95)
        ..quadraticBezierTo(21.92, 5.6, 21.92, 9.46);
    }
    return IconGlyph._(
      _bellBody,
      line: line,
      stroke: 1.64,
      lineWeight: 1.57,
      detail: detail,
      inside: 1.84,
    );
  }
}
