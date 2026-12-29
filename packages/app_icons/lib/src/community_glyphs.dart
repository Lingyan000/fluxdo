part of 'icon_painters.dart';

/// 话题、成员与社区互动。操作标记沿用普通态主体的轮廓。
abstract final class CommunityGlyph {
  static final unpin = ContentGlyph.pin.slashed(inset: 3.25);
  static final unreadMail = NavigationGlyph.mail.withDot(
    const Offset(19.3, 5),
    radius: 3.03,
  );
  static final chatRead = ContentGlyph.comment.withStrokeBadge(
    const [
      (Offset(13.96, 17.44), Offset(16.54, 20.02)),
      (Offset(16.54, 20.02), Offset(22.14, 14.42)),
    ],
    width: 1.88,
    cutout: _box(11.94, 12.36, 24, 22.14, 3.8),
  );

  static IconGlyph _bookmark({required bool add}) {
    final mark = Path()
      ..moveTo(9.12, 9.59)
      ..lineTo(14.88, 9.59);
    if (add) {
      mark
        ..moveTo(12, 6.71)
        ..lineTo(12, 12.47);
    }
    return IconGlyph._(
      NavigationGlyph.bookmark._shape,
      stroke: NavigationGlyph.bookmark._stroke,
      detail: mark,
      inside: 1.67,
    );
  }

  static final bookmarkAdd = _bookmark(add: true);
  static final bookmarkRemove = _bookmark(add: false);
  // 书脊保留线条，保存后仅填充封面，并镂空书签。
  static final readLater = IconGlyph._(
    Path()
      ..moveTo(4.44, 19.14)
      ..lineTo(4.44, 5.76)
      ..quadraticBezierTo(4.44, 2.83, 7.37, 2.83)
      ..lineTo(18.65, 2.83)
      ..quadraticBezierTo(19.65, 2.83, 19.65, 3.83)
      ..lineTo(19.65, 17.02)
      ..lineTo(7.06, 17.02)
      ..quadraticBezierTo(4.44, 17.02, 4.44, 19.14)
      ..close(),
    line: Path()
      ..moveTo(4.44, 19.14)
      ..quadraticBezierTo(4.44, 21.26, 7.06, 21.26)
      ..lineTo(19.65, 21.26),
    detail: Path()
      ..moveTo(10.14, 2.83)
      ..lineTo(10.14, 11.83)
      ..lineTo(12.94, 9.83)
      ..lineTo(15.74, 11.83)
      ..lineTo(15.74, 2.83),
  );

  static final discussion = IconGlyph.figure(
    Path()
      ..moveTo(2.44, 15.9)
      ..lineTo(2.44, 6.82)
      ..quadraticBezierTo(2.44, 3.64, 5.62, 3.64)
      ..lineTo(13.44, 3.64)
      ..quadraticBezierTo(16.62, 3.64, 16.62, 6.82)
      ..lineTo(16.62, 10.34)
      ..quadraticBezierTo(16.62, 13.52, 13.44, 13.52)
      ..lineTo(6.62, 13.52)
      ..lineTo(3.14, 16.21)
      ..quadraticBezierTo(2.44, 16.73, 2.44, 15.9)
      ..close(),
    line: Path()
      ..moveTo(8.65, 16.33)
      ..quadraticBezierTo(9.25, 18.01, 11.68, 18.01)
      ..lineTo(17.38, 18.01)
      ..lineTo(20.86, 20.7)
      ..quadraticBezierTo(21.56, 21.22, 21.56, 20.39)
      ..lineTo(21.56, 11.31)
      ..quadraticBezierTo(21.56, 8.93, 19.58, 8.36),
  );
  static final nestedReply = IconGlyph.outline(
    Path()
      ..moveTo(4.13, 4.75)
      ..lineTo(4.13, 11.87)
      ..quadraticBezierTo(4.13, 15.04, 7.3, 15.04)
      ..lineTo(20.34, 15.04)
      ..moveTo(15.24, 9.94)
      ..lineTo(20.34, 15.04)
      ..lineTo(15.24, 20.14),
    width: 1.84,
  );

  static final removeUser = InterfaceGlyph._userAction(
    Path()
      ..moveTo(16.51, 10.59)
      ..lineTo(21.99, 10.59),
  );

  static IconGlyph _groupAction({required bool add}) {
    const width = 1.77;
    // 角标取代后排人物的肩膀，前排人物的肩线只沿角标笔画留白。
    final segments = [
      (const Offset(15.98, 17.84), const Offset(22.24, 17.84)),
      if (add) (const Offset(19.11, 14.71), const Offset(19.11, 20.97)),
    ];
    return SettingsGlyph.people.withBadge(
      IconGlyph._segments(segments),
      cutout: _box(14, 12.93, 24, 23, 2.46),
      filledCutout: Path.combine(
        ui.PathOperation.union,
        IconGlyph._strokeGap(segments, width),
        _box(16.6, 13, 24, 23, 1),
      ),
      width: width,
    );
  }

  static final groupAdd = _groupAction(add: true);
  static final groupRemove = _groupAction(add: false);

  static Path _lens() => _disc(16.96, 14.82, 3.48)
    ..moveTo(19.45, 17.31)
    ..lineTo(22.06, 19.92);
  static final searchUser = InterfaceGlyph._userBody.withBadge(
    _lens(),
    // 镜片下方延伸到肩线末端，避免留下孤立的圆头。
    cutout: Path.combine(
      ui.PathOperation.union,
      _disc(16.96, 14.82, 3.48 + 1.68 / 2 + IconGlyph._markGap),
      _box(14, 17, 20, 22, 1),
    ),
    width: 1.68,
  );
  static final searchList = IconGlyph.figure(
    _lens(),
    line: Path()
      ..moveTo(2.43, 5.61)
      ..lineTo(19.1, 5.61)
      ..moveTo(2.43, 11.49)
      ..lineTo(9.76, 11.49)
      ..moveTo(2.43, 17.37)
      ..lineTo(8.09, 17.37),
    width: 1.78,
  );

  static final assignUser = IconGlyph.figure(
    Path()
      ..moveTo(8.52, 4.14)
      ..lineTo(6.94, 4.14)
      ..quadraticBezierTo(4.52, 4.14, 4.52, 6.56)
      ..lineTo(4.52, 18.96)
      ..quadraticBezierTo(4.52, 21.38, 6.94, 21.38)
      ..lineTo(17.06, 21.38)
      ..quadraticBezierTo(19.48, 21.38, 19.48, 18.96)
      ..lineTo(19.48, 6.56)
      ..quadraticBezierTo(19.48, 4.14, 17.06, 4.14)
      ..lineTo(15.48, 4.14),
    line: _box(8.52, 2.41, 15.48, 5.9, 1.35),
    detail: _disc(12, 11.06, 2.13)
      ..moveTo(8.19, 17.83)
      ..cubicTo(8.66, 14.66, 15.34, 14.66, 15.81, 17.83),
    width: 1.59,
  );

  // 板身与人像一起左移，给右下方的减号角标留出完整的圆弧。
  static final unassignUser =
      IconGlyph.figure(
        Path()
          ..moveTo(7.43, 4.05)
          ..lineTo(5.8, 4.05)
          ..quadraticBezierTo(3.33, 4.05, 3.33, 6.52)
          ..lineTo(3.33, 18.65)
          ..quadraticBezierTo(3.33, 21.12, 5.8, 21.12)
          ..lineTo(15.7, 21.12)
          ..quadraticBezierTo(18.17, 21.12, 18.17, 18.65)
          ..lineTo(18.17, 6.52)
          ..quadraticBezierTo(18.17, 4.05, 15.7, 4.05)
          ..lineTo(14.07, 4.05),
        line: _box(7.43, 2.29, 14.07, 5.81, 1.35),
        inlay: _disc(10.75, 10.5, 2.1)
          ..moveTo(6.98, 17.1)
          ..cubicTo(7.6, 13.1, 13.9, 13.1, 14.52, 17.1)
          ..quadraticBezierTo(14.64, 17.65, 14.02, 17.65)
          ..lineTo(7.48, 17.65)
          ..quadraticBezierTo(6.86, 17.65, 6.98, 17.1)
          ..close(),
        width: 1.64,
      ).withBadge(
        Path.combine(
          ui.PathOperation.difference,
          _disc(19.13, 18.48, 3.84),
          _box(16.84, 17.8, 21.42, 19.16, .68),
        ),
        cutout: _disc(19.13, 18.48, 4.98),
      );
  static final idCard = IconGlyph.figure(
    _box(2.29, 4.75, 21.71, 19.25, 2.4),
    detail: _disc(8.28, 10.12, 1.95)
      ..moveTo(5.15, 15.78)
      ..cubicTo(5.52, 13.15, 11.04, 13.15, 11.41, 15.78)
      ..moveTo(14.19, 10.3)
      ..lineTo(18.4, 10.3)
      ..moveTo(14.19, 14)
      ..lineTo(17.17, 14),
    width: 1.58,
  );

  static final hot = IconGlyph._(
    Path()
      ..moveTo(9.44, 2.65)
      ..cubicTo(9.35, 7.6, 4.41, 9.03, 4.41, 14.03)
      ..cubicTo(4.41, 18.62, 7.71, 21.4, 12.04, 21.4)
      ..cubicTo(16.42, 21.4, 19.59, 18.17, 19.59, 13.8)
      ..quadraticBezierTo(19.59, 10.22, 17, 7.44)
      ..quadraticBezierTo(16.39, 9.93, 14.92, 10.77)
      ..cubicTo(15.12, 7.2, 12.99, 4.09, 9.44, 2.65)
      ..close(),
    detail: Path()
      ..moveTo(9.28, 16.85)
      ..quadraticBezierTo(8.84, 14.74, 11.87, 11.93)
      ..quadraticBezierTo(15.03, 14.94, 14.7, 16.85),
    stroke: 1.69,
    inside: 1.58,
  );
  static final categories = IconGlyph._(
    _group([
      _box(3.1, 13.75, 10.28, 20.93, 1.38),
      _disc(17.42, 17.34, 3.79),
      Path()
        ..moveTo(11.34, 2.85)
        ..quadraticBezierTo(12, 1.76, 12.66, 2.85)
        ..lineTo(16.48, 9.32)
        ..quadraticBezierTo(17.02, 10.23, 15.97, 10.23)
        ..lineTo(8.03, 10.23)
        ..quadraticBezierTo(6.98, 10.23, 7.52, 9.32)
        ..close(),
    ]),
    stroke: 1.62,
  );
  // 入口和动态页共用信号源，选中时仅填充圆点。
  static final feed = IconGlyph._(
    _disc(5.95, 18.05, 1.96),
    line: Path()
      ..moveTo(4.22, 10.24)
      ..cubicTo(9.48, 10.24, 13.76, 14.52, 13.76, 19.78)
      ..moveTo(4.22, 3.8)
      ..cubicTo(13.04, 3.8, 20.2, 10.96, 20.2, 19.78),
    stroke: 1.68,
    lineWeight: 1.78,
    selectedLineWeight: 1.78,
  );

  static final cake = IconGlyph.figure(
    _box(3.6, 9.17, 20.4, 20.53, 2.03),
    detail: Path()
      ..moveTo(3.6, 13.14)
      ..quadraticBezierTo(5.7, 16.81, 7.8, 13.14)
      ..quadraticBezierTo(9.9, 16.81, 12, 13.14)
      ..quadraticBezierTo(14.1, 16.81, 16.2, 13.14)
      ..quadraticBezierTo(18.3, 16.81, 20.4, 13.14),
    line: Path()
      ..moveTo(2.06, 20.53)
      ..lineTo(21.94, 20.53)
      ..moveTo(7.05, 9.17)
      ..lineTo(7.05, 4.67)
      ..moveTo(12, 9.17)
      ..lineTo(12, 2.97)
      ..moveTo(16.95, 9.17)
      ..lineTo(16.95, 4.67),
    width: 1.59,
  );

  static final trophy = IconGlyph._(
    Path()
      ..moveTo(6.43, 3.2)
      ..lineTo(17.57, 3.2)
      ..lineTo(17.57, 8.51)
      ..cubicTo(17.57, 12.44, 15.22, 15.12, 12, 15.12)
      ..cubicTo(8.78, 15.12, 6.43, 12.44, 6.43, 8.51)
      ..close(),
    line: Path()
      ..moveTo(6.43, 5.21)
      ..lineTo(2.49, 5.21)
      ..cubicTo(2.49, 9.41, 3.62, 11.44, 7.49, 12.15)
      ..moveTo(17.57, 5.21)
      ..lineTo(21.51, 5.21)
      ..cubicTo(21.51, 9.41, 20.38, 11.44, 16.51, 12.15)
      ..moveTo(12, 15.12)
      ..lineTo(12, 20.83)
      ..moveTo(7.62, 20.83)
      ..lineTo(16.38, 20.83),
    stroke: 1.68,
  );

  static final idea = IconGlyph._(
    Path()
      ..moveTo(9.04, 17.26)
      ..cubicTo(9.04, 14.02, 5.36, 13.67, 5.36, 9.24)
      ..cubicTo(5.36, 5.57, 8.33, 2.6, 12, 2.6)
      ..cubicTo(15.67, 2.6, 18.64, 5.57, 18.64, 9.24)
      ..cubicTo(18.64, 13.67, 14.96, 14.02, 14.96, 17.26)
      ..close(),
    line: Path()
      ..moveTo(9.84, 21.06)
      ..lineTo(14.16, 21.06),
    detail: Path()
      ..moveTo(9.59, 9.81)
      ..lineTo(12, 12.08)
      ..lineTo(14.41, 9.81)
      ..moveTo(12, 12.08)
      ..lineTo(12, 17.26),
    stroke: 1.7,
  );

  static final _thoughtDots = _group([
    for (final x in [8.33, 12.0, 15.67]) _disc(x, 10.11, .98),
  ]);
  static final thinking = IconGlyph.figure(
    Path()
      ..moveTo(6.71, 15.92)
      ..cubicTo(1.01, 15.72, .88, 8.1, 5.93, 7.24)
      ..cubicTo(6.74, 1.52, 15, .82, 17.2, 6.26)
      ..cubicTo(23.3, 6.65, 23.53, 15.92, 17, 15.92)
      ..close(),
    cutout: _thoughtDots,
    solid: _group([
      _thoughtDots,
      _disc(8.04, 19.4, 1.36),
      _disc(4.58, 21.64, .93),
    ]),
  );

  static final map = IconGlyph.figure(
    Path()
      ..moveTo(2.59, 6.25)
      ..lineTo(8.98, 3.57)
      ..lineTo(15.02, 6.25)
      ..lineTo(21.41, 3.57)
      ..lineTo(21.41, 17.75)
      ..lineTo(15.02, 20.43)
      ..lineTo(8.98, 17.75)
      ..lineTo(2.59, 20.43)
      ..close(),
    detail: Path()
      ..moveTo(8.98, 3.57)
      ..lineTo(8.98, 17.75)
      ..moveTo(15.02, 6.25)
      ..lineTo(15.02, 20.43),
  );
  static final location = IconGlyph._(
    Path()
      ..moveTo(12, 21.55)
      ..cubicTo(10.15, 19.94, 4.48, 14.26, 4.48, 9.92)
      ..cubicTo(4.48, 5.78, 7.86, 2.53, 12, 2.53)
      ..cubicTo(16.14, 2.53, 19.52, 5.78, 19.52, 9.92)
      ..cubicTo(19.52, 14.26, 13.85, 19.94, 12, 21.55)
      ..close(),
    detail: _disc(12, 9.94, 2.94),
    stroke: 1.69,
    inside: 1.64,
  );

  static final like = IconGlyph._(
    Path()
      ..moveTo(7.12, 9.82)
      ..cubicTo(10.12, 7.93, 10.69, 5.72, 11.36, 3.24)
      ..cubicTo(11.9, 1.4, 15.91, 2.94, 14.59, 7.09)
      ..lineTo(13.92, 9.16)
      ..lineTo(18.84, 9.16)
      ..cubicTo(20.99, 9.16, 21.83, 10.44, 21.35, 12.47)
      ..lineTo(19.87, 18.68)
      ..quadraticBezierTo(19.41, 20.61, 17.07, 20.61)
      ..lineTo(11.07, 20.61)
      ..quadraticBezierTo(9.58, 20.61, 7.12, 19.78)
      ..lineTo(3.94, 19.78)
      ..quadraticBezierTo(2.66, 19.78, 2.66, 18.5)
      ..lineTo(2.66, 11.1)
      ..quadraticBezierTo(2.66, 9.82, 3.94, 9.82)
      ..close(),
    detail: Path()
      ..moveTo(7.12, 9.82)
      ..lineTo(7.12, 19.78),
    stroke: 1.67,
  );

  // 两个方向标都是开放折线，选中时也不封口。
  static final votes = IconGlyph.outline(
    Path()
      ..moveTo(3.01, 8.36)
      ..lineTo(6.66, 4.71)
      ..lineTo(10.31, 8.36)
      ..moveTo(3.01, 15.64)
      ..lineTo(6.66, 19.29)
      ..lineTo(10.31, 15.64)
      ..moveTo(14.35, 6.84)
      ..lineTo(21, 6.84)
      ..moveTo(14.35, 17.16)
      ..lineTo(21, 17.16),
    width: 1.86,
  );

  static final tip = IconGlyph.figure(
    Path()
      ..moveTo(2.49, 12.86)
      ..lineTo(6.68, 12.86)
      ..quadraticBezierTo(8.33, 12.86, 9.29, 13.78)
      ..lineTo(10.09, 14.55)
      ..lineTo(13.83, 14.55)
      ..quadraticBezierTo(15.12, 14.55, 15.38, 15.68)
      ..lineTo(19.14, 13.62)
      ..cubicTo(21.45, 12.37, 22.8, 15.02, 20.92, 16.38)
      ..lineTo(15.41, 20.35)
      ..quadraticBezierTo(13.79, 21.49, 11.84, 21.02)
      ..lineTo(4.38, 19.16)
      ..lineTo(2.49, 19.16),
    detail: Path()
      ..moveTo(15.38, 15.68)
      ..quadraticBezierTo(15.98, 17.74, 13.83, 17.74)
      ..lineTo(9.81, 17.74),
    solid: ContentGlyph.heart._shape!.transform(
      (Matrix4.identity()
            ..translateByDouble(6.25, .56, 0, 1)
            ..scaleByDouble(.54, .54, 1, 1))
          .storage,
    ),
    width: 1.61,
  );

  // 问候与举手共用手掌的轮廓和指缝，旁边两段弧线表示挥动。
  static final wave = _wave();
  static IconGlyph _wave() {
    final transform = Matrix4.identity()
      ..translateByDouble(11.69, 12, 0, 1)
      ..rotateZ(-.45)
      ..scaleByDouble(.85, .85, 1, 1)
      ..translateByDouble(-12, -12, 0, 1);
    return IconGlyph._(
      EditingGlyph.hand._shape!.transform(transform.storage),
      detail: EditingGlyph.hand._detail!.transform(transform.storage),
      stroke: 1.46,
      inside: 1.35,
      line: Path()
        ..moveTo(15.78, 2.35)
        ..quadraticBezierTo(19.99, 3.08, 21.21, 7.42)
        ..moveTo(2.43, 16.76)
        ..quadraticBezierTo(3.65, 21.12, 7.87, 21.85),
      lineWeight: 1.6,
    );
  }

  static final applause = IconGlyph.figure(
    Path()
      ..moveTo(7.99, 12.23)
      ..lineTo(14.83, 5.39)
      ..cubicTo(16.51, 3.71, 18.33, 5.6, 16.77, 7.16)
      ..cubicTo(18.31, 5.62, 20.17, 7.48, 18.55, 9.1)
      ..cubicTo(20, 7.65, 21.91, 9.4, 20.26, 11.05)
      ..lineTo(19.2, 12.11)
      ..cubicTo(20.64, 10.67, 22.47, 12.47, 20.92, 14.02)
      ..lineTo(15.8, 19.14)
      ..cubicTo(11.02, 23.92, 4.78, 20.12, 5.62, 14.68)
      ..lineTo(6.44, 9.62)
      ..cubicTo(6.79, 7.49, 9.52, 7.98, 9.23, 10.9),
    detail: Path()
      ..moveTo(16.77, 7.16)
      ..lineTo(12.84, 11.09)
      ..moveTo(18.55, 9.1)
      ..lineTo(14.76, 12.89)
      ..moveTo(19.2, 12.11)
      ..lineTo(16.7, 14.61),
    line: Path()
      ..moveTo(3.5, 17.95)
      ..quadraticBezierTo(1.31, 15.43, 3.65, 9.04)
      ..moveTo(8.1, 5.09)
      ..lineTo(7.36, 3.18)
      ..moveTo(10.97, 5.14)
      ..lineTo(11.68, 3.1),
    width: 1.42,
  );
}
