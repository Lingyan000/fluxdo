part of 'icon_painters.dart';

/// 页面操作、弹层和反馈共用的轮廓。箭头和折角沿画布中心旋转。
abstract final class InterfaceGlyph {
  static Path _turn(Path path, int quarters) {
    final matrix = Matrix4.identity()
      ..translateByDouble(12, 12, 0, 1)
      ..rotateZ(math.pi * quarters / 2)
      ..translateByDouble(-12, -12, 0, 1);
    return path.transform(matrix.storage);
  }

  static final close = IconGlyph.outline(
    Path()
      ..moveTo(5.34, 5.34)
      ..lineTo(18.66, 18.66)
      ..moveTo(18.66, 5.34)
      ..lineTo(5.34, 18.66),
    width: 1.98,
  );
  static final add = IconGlyph.outline(
    Path()
      ..moveTo(3.9, 12)
      ..lineTo(20.1, 12)
      ..moveTo(12, 3.9)
      ..lineTo(12, 20.1),
    width: 1.92,
  );
  static final remove = IconGlyph.outline(
    Path()
      ..moveTo(3.9, 12)
      ..lineTo(20.1, 12),
    width: 1.92,
  );
  static final check = IconGlyph.outline(
    Path()
      ..moveTo(3.83, 12.36)
      ..lineTo(9.39, 17.92)
      ..lineTo(20.31, 6.62),
    width: 1.99,
  );
  static final checkAll = IconGlyph.outline(
    Path()
      ..moveTo(1.77, 12.13)
      ..lineTo(7.23, 17.69)
      ..lineTo(17.25, 6.31)
      ..moveTo(11.48, 16.29)
      ..lineTo(12.98, 17.79)
      ..lineTo(22.52, 6.86),
    width: 1.79,
  );
  static final moreVert = IconGlyph.outline(
    Path(),
    solid: _group([
      for (final y in [4.7, 12.0, 19.3]) _disc(12, y, 1.72),
    ]),
  );
  static final menu = IconGlyph.outline(
    Path()
      ..moveTo(3.12, 5.64)
      ..lineTo(20.88, 5.64)
      ..moveTo(3.12, 12)
      ..lineTo(20.88, 12)
      ..moveTo(3.12, 18.36)
      ..lineTo(20.88, 18.36),
    width: 1.81,
  );
  static final sort = IconGlyph.outline(
    Path()
      ..moveTo(3.12, 5.64)
      ..lineTo(20.88, 5.64)
      ..moveTo(3.12, 12)
      ..lineTo(16.33, 12)
      ..moveTo(3.12, 18.36)
      ..lineTo(11.78, 18.36),
    width: 1.81,
  );

  static final _arrow = Path()
    ..moveTo(3.1, 12)
    ..lineTo(20.9, 12)
    ..moveTo(10.57, 4.53)
    ..lineTo(3.1, 12)
    ..lineTo(10.57, 19.47);
  static final back = IconGlyph.outline(_arrow, width: 1.87);
  static final forward = IconGlyph.outline(_turn(_arrow, 2), width: 1.87);
  static final up = IconGlyph.outline(_turn(_arrow, 1), width: 1.87);
  static final down = IconGlyph.outline(_turn(_arrow, 3), width: 1.87);
  static final useSearchTerm = IconGlyph.outline(
    Path()
      ..moveTo(5.04, 5.04)
      ..lineTo(18.96, 18.96)
      ..moveTo(5.04, 15.38)
      ..lineTo(5.04, 5.04)
      ..lineTo(15.38, 5.04),
    width: 1.84,
  );
  static final chevronLeft = IconGlyph.outline(
    _turn(ContentGlyph._chevron, 1),
    width: 1.88,
  );
  static final chevronRight = IconGlyph.outline(
    _turn(ContentGlyph._chevron, 3),
    width: 1.88,
  );
  static final chevronUp = IconGlyph.outline(
    _turn(ContentGlyph._chevron, 2),
    width: 1.88,
  );
  static final expand = IconGlyph.outline(
    Path()
      ..moveTo(13.86, 3.24)
      ..lineTo(20.76, 3.24)
      ..lineTo(20.76, 10.14)
      ..moveTo(20.76, 3.24)
      ..lineTo(13.58, 10.42)
      ..moveTo(10.14, 20.76)
      ..lineTo(3.24, 20.76)
      ..lineTo(3.24, 13.86)
      ..moveTo(3.24, 20.76)
      ..lineTo(10.42, 13.58),
    width: 1.8,
  );
  static final collapse = IconGlyph.outline(
    Path()
      ..moveTo(3.14, 20.86)
      ..lineTo(10.18, 13.82)
      ..moveTo(3.8, 13.82)
      ..lineTo(10.18, 13.82)
      ..lineTo(10.18, 20.2)
      ..moveTo(20.86, 3.14)
      ..lineTo(13.82, 10.18)
      ..moveTo(20.2, 10.18)
      ..lineTo(13.82, 10.18)
      ..lineTo(13.82, 3.8),
    width: 1.8,
  );
  static final openInNew = SettingsGlyph._crossingArrow(
    Path()
      ..moveTo(10.8, 3.69)
      ..lineTo(6.58, 3.69)
      ..quadraticBezierTo(3.2, 3.69, 3.2, 7.07)
      ..lineTo(3.2, 17.42)
      ..quadraticBezierTo(3.2, 20.8, 6.58, 20.8)
      ..lineTo(16.93, 20.8)
      ..quadraticBezierTo(20.31, 20.8, 20.31, 17.42)
      ..lineTo(20.31, 13.2),
    const [
      (Offset(13.74, 3.18), Offset(20.82, 3.18)),
      (Offset(20.82, 3.18), Offset(20.82, 10.26)),
      (Offset(20.55, 3.45), Offset(10.28, 13.72)),
    ],
    width: 1.74,
  );
  static final _page = _box(7.45, 7.46, 21, 21.45, 3);
  static final _backPage = Path()
    ..moveTo(3.01, 15.43)
    ..lineTo(3.01, 5.71)
    ..quadraticBezierTo(3.01, 2.61, 6.11, 2.61)
    ..lineTo(15.27, 2.61);

  static final copy = IconGlyph.figure(_page, line: _backPage, width: 1.75);
  static final copyQuote = IconGlyph.figure(
    _page,
    line: _backPage,
    width: 1.75,
    inlay: _group([
      for (final x in [10.48, 14.95])
        Path()
          ..moveTo(x + .78, 11.63)
          ..lineTo(x + 2.43, 11.63)
          ..quadraticBezierTo(x + 3.2, 11.63, x + 3.2, 12.39)
          ..lineTo(x + 3.2, 14.02)
          ..cubicTo(x + 3.2, 15.62, x + 2.25, 16.72, x + 1, 17.32)
          ..cubicTo(x + .53, 17.53, x + .18, 17.13, x + .41, 16.74)
          ..quadraticBezierTo(x + 1.31, 15.63, x + 1.31, 14.93)
          ..lineTo(x + .78, 14.93)
          ..quadraticBezierTo(x, 14.93, x, 14.15)
          ..lineTo(x, 12.4)
          ..quadraticBezierTo(x, 11.63, x + .78, 11.63)
          ..close(),
    ]),
  );
  static final closeAll = IconGlyph.figure(
    _page,
    line: _backPage,
    detail: Path()
      ..moveTo(11.94, 12.17)
      ..lineTo(16.51, 16.74)
      ..moveTo(16.51, 12.17)
      ..lineTo(11.94, 16.74),
    width: 1.75,
  );
  // 与浏览历史同时出现时，用窗口内的回箭头表示恢复已关闭的标签页。
  static final reopenTab = IconGlyph.figure(
    SettingsGlyph._browserFrame(),
    detail: Path()
      ..moveTo(2.52, 8.26)
      ..lineTo(21.48, 8.26)
      ..moveTo(9.8, 11.12)
      ..lineTo(7.04, 13.88)
      ..lineTo(9.8, 16.64)
      ..moveTo(7.04, 13.88)
      ..lineTo(13.44, 13.88)
      ..quadraticBezierTo(16.78, 13.88, 16.78, 17.07),
    width: 1.64,
  );
  static final star = IconGlyph._(
    Path()
      ..moveTo(11.08, 3.12)
      ..quadraticBezierTo(12, 1.31, 12.92, 3.12)
      ..lineTo(15.36, 8.07)
      ..lineTo(20.85, 8.93)
      ..quadraticBezierTo(22.84, 9.18, 21.42, 10.65)
      ..lineTo(17.44, 14.53)
      ..lineTo(18.37, 20.02)
      ..quadraticBezierTo(18.68, 21.96, 16.93, 21.04)
      ..lineTo(12, 18.43)
      ..lineTo(7.07, 21.04)
      ..quadraticBezierTo(5.32, 21.96, 5.63, 20.02)
      ..lineTo(6.56, 14.53)
      ..lineTo(2.58, 10.65)
      ..quadraticBezierTo(1.16, 9.18, 3.15, 8.93)
      ..lineTo(8.64, 8.07)
      ..close(),
    stroke: 1.72,
  );
  static final bookmarks = IconGlyph.figure(
    Path()
      ..moveTo(4.02, 20.58)
      ..lineTo(4.02, 8.99)
      ..quadraticBezierTo(4.02, 6.69, 6.32, 6.69)
      ..lineTo(13.49, 6.69)
      ..quadraticBezierTo(15.79, 6.69, 15.79, 8.99)
      ..lineTo(15.79, 20.58)
      ..quadraticBezierTo(15.79, 22.12, 14.49, 21.26)
      ..lineTo(9.91, 18.21)
      ..lineTo(5.32, 21.26)
      ..quadraticBezierTo(4.02, 22.12, 4.02, 20.58)
      ..close(),
    line: Path()
      ..moveTo(8.44, 2.69)
      ..lineTo(17.29, 2.69)
      ..quadraticBezierTo(19.98, 2.69, 19.98, 5.38)
      ..lineTo(19.98, 16.55),
    width: 1.71,
  );
  static final _tag = Path()
    ..moveTo(3.1, 5.31)
    ..quadraticBezierTo(3.1, 3.1, 5.31, 3.1)
    ..lineTo(11.43, 3.1)
    ..quadraticBezierTo(12.62, 3.1, 13.58, 4.06)
    ..lineTo(20.39, 10.87)
    ..quadraticBezierTo(22.14, 12.62, 20.39, 14.37)
    ..lineTo(14.37, 20.39)
    ..quadraticBezierTo(12.62, 22.14, 10.87, 20.39)
    ..lineTo(4.06, 13.58)
    ..quadraticBezierTo(3.1, 12.62, 3.1, 11.43)
    ..close();
  static final _tagHole = _disc(8.02, 8.02, 1.42);
  static final tag = IconGlyph.figure(_tag, inlay: _tagHole);
  // 内缩填充，外侧保留完整虚线，避免与普通标签混淆。
  static final tagUnset = IconGlyph._(
    null,
    line: _dashedTag(),
    lineWeight: 1.68,
    selectedLineWeight: 1.68,
    fillShape: _tag.transform(
      (Matrix4.identity()
            ..translateByDouble(3.6, 3.6, 0, 1)
            ..scaleByDouble(.68, .68, 1, 1))
          .storage,
    ),
    inlay: _tagHole,
  );

  static Path _dashedTag() {
    // 沿原轮廓均分，给圆端点留出间隙，确保 16 dp 下仍能看清虚线。
    const count = 9;
    final contour = _tag.computeMetrics().single;
    final step = contour.length / count;
    return _group([
      for (var i = 0; i < count; i++)
        contour.extractPath(i * step + .09, (i + .53) * step),
    ]);
  }

  static final plusCircle = _ring(
    Path()
      ..moveTo(7.88, 12)
      ..lineTo(16.12, 12)
      ..moveTo(12, 7.88)
      ..lineTo(12, 16.12),
  );
  static final checkCircle = _ring(
    Path()
      ..moveTo(7.72, 12.17)
      ..lineTo(10.58, 15.08)
      ..lineTo(16.54, 8.98),
  );
  static final cancelCircle = _ring(
    Path()
      ..moveTo(8.8, 8.8)
      ..lineTo(15.2, 15.2)
      ..moveTo(15.2, 8.8)
      ..lineTo(8.8, 15.2),
  );
  static final block = _ring(
    Path()
      ..moveTo(5.52, 5.52)
      ..lineTo(18.48, 18.48),
  );
  static final radioButtonOff = IconGlyph.symbol(
    _disc(12, 12, 9.27),
    width: 1.75,
  );
  static final radioButton = IconGlyph.symbol(
    _disc(12, 12, 9.27),
    solid: _disc(12, 12, 4.85),
    width: 1.82,
  );
  static const _ringBounds = Rect.fromLTRB(2.68, 2.68, 21.32, 21.32);
  static IconGlyph _ring(Path inside) => IconGlyph._(
    Path()..addOval(_ringBounds),
    detail: inside,
    stroke: 1.7,
    inside: 1.8,
  );
  static final error = IconGlyph.figure(
    Path()..addOval(_ringBounds),
    detail: Path()
      ..moveTo(12, 7.05)
      ..lineTo(12, 12.75),
    inlay: _disc(12, 16.66, 1.34),
    width: 1.76,
  );
  static final warning = IconGlyph.figure(
    Path()
      ..moveTo(10.23, 4.22)
      ..quadraticBezierTo(12, 1.05, 13.77, 4.22)
      ..lineTo(21.37, 17.76)
      ..quadraticBezierTo(23.04, 20.82, 19.64, 20.82)
      ..lineTo(4.36, 20.82)
      ..quadraticBezierTo(.96, 20.82, 2.63, 17.76)
      ..close(),
    detail: Path()
      ..moveTo(12, 9)
      ..lineTo(12, 13.36),
    inlay: _disc(12, 16.84, 1.07),
    width: 1.74,
  );
  static final help = IconGlyph.figure(
    _disc(12, 12, 9.32),
    detail: Path()
      ..moveTo(9.03, 9.25)
      ..cubicTo(9.68, 5.51, 15.06, 5.74, 15.06, 9.25)
      ..cubicTo(15.06, 11.72, 12, 11.39, 12, 13.89),
    inlay: _disc(12, 17.24, 1.08),
    width: 1.72,
  );

  // 账号、通知和空状态
  // @ 的内圈是字符的一部分，选中时仍需保留字腔。
  static final mention = IconGlyph.symbol(
    _disc(12, 11.86, 4.19)
      ..moveTo(16.19, 7.67)
      ..lineTo(16.19, 13.54)
      ..cubicTo(16.19, 17.26, 21.47, 16.22, 21.47, 11.78)
      ..cubicTo(21.47, 6.63, 17.34, 2.57, 12, 2.57)
      ..cubicTo(6.71, 2.57, 2.53, 6.76, 2.53, 12)
      ..cubicTo(2.53, 18.73, 9.04, 23.51, 15.97, 20.55),
    width: 1.71,
  );
  static final _user = _disc(9.31, 7.33, 4.18)
    ..moveTo(2.23, 20.26)
    ..cubicTo(2.23, 12.67, 16.39, 12.67, 16.39, 20.26);
  static IconGlyph _userAction(Path mark) =>
      IconGlyph.figure(_user, line: mark, width: 1.78);
  static final addUser = _userAction(
    Path()
      ..moveTo(16.51, 10.59)
      ..lineTo(21.99, 10.59)
      ..moveTo(19.25, 7.85)
      ..lineTo(19.25, 13.33),
  );
  static final followedUser = _userAction(
    Path()
      ..moveTo(16.07, 10.56)
      ..lineTo(18.25, 12.74)
      ..lineTo(22.42, 8.49),
  );
  // 关注动态和用户搜索沿用完整人像，仅在右肩与角标相交时留白。
  static final _userBody = IconGlyph.figure(_user, width: 1.78);
  static final followedUserTopic = _userBody.withBadge(
    Path()
      ..moveTo(13.11, 13.61)
      ..quadraticBezierTo(13.11, 11.49, 15.23, 11.49)
      ..lineTo(20.34, 11.49)
      ..quadraticBezierTo(22.46, 11.49, 22.46, 13.61)
      ..lineTo(22.46, 16.99)
      ..quadraticBezierTo(22.46, 19.11, 20.34, 19.11)
      ..lineTo(18.23, 19.11)
      ..lineTo(15.17, 21.26)
      ..quadraticBezierTo(14.62, 21.6, 14.62, 20.91)
      ..lineTo(14.62, 19.03)
      ..quadraticBezierTo(13.11, 18.87, 13.11, 16.99)
      ..close(),
    cutout: Path()
      ..moveTo(12.01, 13.61)
      ..lineTo(12.01, 16.99)
      ..quadraticBezierTo(12.01, 19.15, 13.52, 19.85)
      ..lineTo(13.52, 22)
      ..lineTo(20, 22)
      ..lineTo(20, 13.61)
      ..close(),
  );
  static final followedUserReply = _userBody.withBadge(
    Path()
      ..moveTo(12.63, 15.05)
      ..lineTo(17.18, 11.04)
      ..quadraticBezierTo(17.8, 10.54, 17.8, 11.35)
      ..lineTo(17.8, 13.32)
      ..cubicTo(20.96, 13.66, 22.68, 15.93, 22.68, 20.15)
      ..quadraticBezierTo(22.66, 20.93, 22.09, 20.34)
      ..cubicTo(21.05, 18.57, 19.75, 17.36, 17.8, 17.19)
      ..lineTo(17.8, 19.09)
      ..quadraticBezierTo(17.8, 19.84, 17.21, 19.41)
      ..lineTo(12.63, 15.64)
      ..quadraticBezierTo(12.3, 15.34, 12.63, 15.05)
      ..close(),
    cutout: Path()
      ..moveTo(18, 8.85)
      ..lineTo(11.89, 14.23)
      ..quadraticBezierTo(10.84, 15.34, 11.89, 16.46)
      ..lineTo(14.5, 18.68)
      ..lineTo(14.5, 22)
      ..lineTo(18, 22)
      ..close(),
  );
  static final ignoreUser = NavigationGlyph.profile.withBadge(
    _disc(18.19, 17.45, 4.54)
      ..fillType = PathFillType.evenOdd
      ..addPath(_box(15.62, 16.73, 20.76, 18.17, .72), Offset.zero),
    cutout: _disc(18.19, 17.45, 5.71),
  );
  // 只在实心笑脸上沿加号的笔画留空，保留右眼上方的面部。
  static final react =
      IconGlyph._(
        null,
        line: Path()
          ..addArc(const Rect.fromLTRB(2.3, 3.6, 20.4, 21.7), -.21, 5.13),
        fillShape: _disc(11.35, 12.65, 9.89),
        stroke: 1.68,
        selectedLineWeight: 1.68,
        inside: 1.68,
        detail: Path()
          ..moveTo(7.68, 14.7)
          ..cubicTo(9.53, 17.47, 13.17, 17.47, 15.02, 14.7),
        inlay: _group([_disc(8.22, 10.88, 1.12), _disc(14.48, 10.88, 1.12)]),
      ).withStrokeBadge(
        const [
          (Offset(16.5, 4.7), Offset(22.3, 4.7)),
          (Offset(19.4, 1.8), Offset(19.4, 7.6)),
        ],
        cutout: _disc(19.4, 4.7, 5.02),
        width: 1.74,
      );
  static final unread = NavigationGlyph.notification.withDot(
    const Offset(18.29, 5.46),
    radius: 2.88,
  );
  static final notificationNewTopic = NavigationGlyph.notification
      .withStrokeBadge(
        const [
          (Offset(16.3, 5.48), Offset(22.34, 5.48)),
          (Offset(19.32, 2.46), Offset(19.32, 8.5)),
        ],
        cutout: _disc(19.32, 5.48, 4.98),
        width: 1.68,
      );
  static final inbox = IconGlyph.figure(
    Path()
      ..moveTo(2.51, 12.64)
      ..lineTo(5.72, 5.31)
      ..quadraticBezierTo(6.34, 3.88, 8.12, 3.88)
      ..lineTo(15.88, 3.88)
      ..quadraticBezierTo(17.66, 3.88, 18.28, 5.31)
      ..lineTo(21.49, 12.64)
      ..lineTo(21.49, 17.13)
      ..quadraticBezierTo(21.49, 20.12, 18.5, 20.12)
      ..lineTo(5.5, 20.12)
      ..quadraticBezierTo(2.51, 20.12, 2.51, 17.13)
      ..close(),
    detail: Path()
      ..moveTo(2.72, 12.45)
      ..lineTo(8.13, 12.45)
      ..cubicTo(8.67, 16.72, 15.33, 16.72, 15.87, 12.45)
      ..lineTo(21.28, 12.45),
  );
  static final searchEmpty = IconGlyph.figure(
    _disc(10.39, 10.39, 7.55),
    line: Path()
      ..moveTo(15.75, 15.75)
      ..lineTo(21.14, 21.14),
    detail: Path()
      ..moveTo(8.13, 8.13)
      ..lineTo(12.65, 12.65)
      ..moveTo(12.65, 8.13)
      ..lineTo(8.13, 12.65),
    width: 1.75,
  );
  static final zoomIn = IconGlyph.figure(
    _disc(10.39, 10.39, 7.55),
    line: Path()
      ..moveTo(15.75, 15.75)
      ..lineTo(21.14, 21.14),
    detail: Path()
      ..moveTo(7.26, 10.39)
      ..lineTo(13.52, 10.39)
      ..moveTo(10.39, 7.26)
      ..lineTo(10.39, 13.52),
    width: 1.75,
  );
  // 用两道闭合轮廓限定虹膜的宽度，避免小尺寸下描边离散化吞掉斜线两侧的瞳孔。
  static final visibilityOff = IconGlyph.figure(
    SettingsGlyph.preview._shape!,
    inlay: _disc(12, 12, 4.96)
      ..fillType = PathFillType.evenOdd
      ..addPath(_disc(12, 12, 3.28), Offset.zero),
  ).slashed(inset: 4.38);
  static final notificationOff = NavigationGlyph.notification.slashed(
    inset: 3.54,
  );
  static final linkOff = SettingsGlyph._chain(
    trimTips: true,
  ).slashed(inset: 4.62);
  static final filterOff = IconGlyph.figure(
    SettingsGlyph._funnel,
    line: Path()
      ..moveTo(17.4, 14.81)
      ..lineTo(21.9, 19.31)
      ..moveTo(21.9, 14.81)
      ..lineTo(17.4, 19.31),
  );
  static final _shield = Path()
    ..moveTo(12, 2.37)
    ..lineTo(20.31, 5.46)
    ..lineTo(20.31, 10.15)
    ..cubicTo(20.31, 15.32, 17.1, 19.77, 12, 21.63)
    ..cubicTo(6.9, 19.77, 3.69, 15.32, 3.69, 10.15)
    ..lineTo(3.69, 5.46)
    ..close();
  static final shield = IconGlyph.figure(_shield, width: 1.76);
  static final securityAlert = IconGlyph.figure(
    _shield,
    detail: Path()
      ..moveTo(12, 7.37)
      ..lineTo(12, 11.61),
    inlay: _disc(12, 15.04, 1.08),
    width: 1.76,
  );
  static final lockOpen = IconGlyph._(
    _box(4.07, 9.84, 19.93, 21.1, 2.91),
    line: Path()
      ..moveTo(7.31, 9.84)
      ..lineTo(7.31, 7.51)
      ..cubicTo(7.31, 1.5, 15.62, 1.2, 16.52, 6.31),
    detail: Path()
      ..moveTo(12, 14.06)
      ..lineTo(12, 16.9),
    stroke: 1.78,
    inside: 1.96,
  );
  static final networkOff = SettingsGlyph.network.slashed(inset: 3.62);
  static final _signal = Path()
    ..moveTo(2.59, 9.14)
    ..cubicTo(7.84, 4.25, 16.16, 4.25, 21.41, 9.14)
    ..moveTo(6.16, 13.12)
    ..cubicTo(9.43, 10.13, 14.57, 10.13, 17.84, 13.12);
  static final wifi = IconGlyph._(
    null,
    line: _signal,
    lineWeight: 1.81,
    selectedLineWeight: 2.95,
    solid: _disc(12, 17.68, 1.61),
  );
  static final wifiOff = wifi.slashed(inset: 4.21);
  static final cloudOff = SettingsGlyph.cloud.slashed(inset: 4.29);
  static final _timeoutArc = Path()
    ..addArc(const Rect.fromLTRB(2.43, 2.96, 20.29, 20.82), 1.21, 4.89);
  static final _timeoutMark = Path()
    ..moveTo(19.39, 13.92)
    ..lineTo(19.39, 17.12);
  static final _timeoutHands = Path()
    ..moveTo(11.36, 6.87)
    ..lineTo(11.36, 11.89)
    ..lineTo(14.48, 13.81);
  static final timeout = IconGlyph._(
    null,
    stroke: 1.68,
    selectedLineWeight: 1.68,
    inside: 1.68,
    outline: _group([_timeoutArc, _timeoutMark, _timeoutHands]),
    line: _group([_timeoutArc, _timeoutMark]),
    fillShape: Path.combine(
      ui.PathOperation.difference,
      _disc(11.36, 11.89, 9.77),
      IconGlyph._strokeGap(const [
        (Offset(19.39, 13.92), Offset(19.39, 17.12)),
      ], 1.68),
    ),
    detail: _timeoutHands,
    solid: _disc(19.39, 20.47, 1.13),
  );

  // 文件与媒体
  static final upload = SettingsGlyph._transfer(down: false);
  // 右下四个间隙和三段短弧各占 18°，完成后圆环在原位闭合。
  static const _downloadStep = math.pi / 10;
  static final downloading = IconGlyph._(
    null,
    line: Path()
      ..addArc(_ringBounds, 6 * _downloadStep, 13 * _downloadStep)
      ..addArc(_ringBounds, 0, _downloadStep)
      ..addArc(_ringBounds, 2 * _downloadStep, _downloadStep)
      ..addArc(_ringBounds, 4 * _downloadStep, _downloadStep),
    fillShape: _disc(12, 12, 6.72),
    detail: Path()
      ..moveTo(12, 7.16)
      ..lineTo(12, 16.34)
      ..moveTo(8.25, 12.66)
      ..lineTo(12, 16.34)
      ..lineTo(15.75, 12.66),
    stroke: 1.7,
    selectedLineWeight: 1.7,
    inside: 1.7,
  );
  static final clearList = IconGlyph.figure(
    Path()
      ..moveTo(3.52, 6.47)
      ..lineTo(4.26, 18.43)
      ..quadraticBezierTo(4.4, 20.47, 6.47, 20.47)
      ..lineTo(9.95, 20.47)
      ..quadraticBezierTo(12.02, 20.47, 12.16, 18.43)
      ..lineTo(12.9, 6.47),
    detail: Path()
      ..moveTo(8.21, 10.29)
      ..lineTo(8.21, 16.4),
    line: Path()
      ..moveTo(1.76, 6.47)
      ..lineTo(14.66, 6.47)
      ..moveTo(6.15, 3.54)
      ..lineTo(10.27, 3.54)
      ..moveTo(16.72, 9.29)
      ..lineTo(22.16, 9.29)
      ..moveTo(16.72, 13.42)
      ..lineTo(20.79, 13.42)
      ..moveTo(16.72, 17.55)
      ..lineTo(19.01, 17.55),
  );
  static final fileOpen =
      IconGlyph.figure(
        Path()
          ..moveTo(20.11, 10.99)
          ..lineTo(20.11, 9.08)
          ..lineTo(13.7, 2.65)
          ..lineTo(6.78, 2.65)
          ..quadraticBezierTo(3.89, 2.65, 3.89, 5.54)
          ..lineTo(3.89, 18.46)
          ..quadraticBezierTo(3.89, 21.35, 6.78, 21.35)
          ..lineTo(11.19, 21.35),
        filledCorner: const Offset(20.11, 21.35),
        detail: Path()
          ..moveTo(13.43, 2.85)
          ..lineTo(13.43, 7.18)
          ..quadraticBezierTo(13.43, 9.36, 15.61, 9.36)
          ..lineTo(19.93, 9.36),
      ).withStrokeBadge(
        const [
          (Offset(14.36, 14.42), Offset(20.82, 14.42)),
          (Offset(20.82, 14.42), Offset(20.82, 20.88)),
          (Offset(20.82, 14.42), Offset(14.14, 21.1)),
        ],
        trimCorner: true,
        cutout: _box(12.31, 12.26, 24, 24, 2.16),
        width: 1.68,
      );
  // 文件和文件夹都先闭合主体，再沿角标裁出两态共用的断口。
  static final newFile =
      IconGlyph.figure(
        Path()
          ..moveTo(20.05, 21.35)
          ..lineTo(20.05, 5.5)
          ..quadraticBezierTo(20.05, 2.65, 17.2, 2.65)
          ..lineTo(6.8, 2.65)
          ..quadraticBezierTo(3.95, 2.65, 3.95, 5.5)
          ..lineTo(3.95, 18.5)
          ..quadraticBezierTo(3.95, 21.35, 6.8, 21.35)
          ..close(),
        detail: Path()
          ..moveTo(8.04, 7.69)
          ..lineTo(15.96, 7.69)
          ..moveTo(8.04, 12.22)
          ..lineTo(11.71, 12.22),
      ).withStrokeBadge(
        const [
          (Offset(17.95, 13.61), Offset(17.95, 21.55)),
          (Offset(13.98, 17.58), Offset(21.92, 17.58)),
        ],
        trimCorner: true,
        width: 1.68,
      );
  static final moveFile =
      IconGlyph.figure(
        Path()
          ..moveTo(21.37, 20.28)
          ..lineTo(21.37, 9.04)
          ..quadraticBezierTo(21.37, 6.62, 18.95, 6.62)
          ..lineTo(12.54, 6.62)
          ..lineTo(9.65, 3.72)
          ..lineTo(5.47, 3.72)
          ..quadraticBezierTo(2.63, 3.72, 2.63, 6.56)
          ..lineTo(2.63, 17.46)
          ..quadraticBezierTo(2.63, 20.28, 5.47, 20.28)
          ..close(),
      ).withStrokeBadge(
        const [
          (Offset(12.74, 16.36), Offset(21.65, 16.36)),
          (Offset(17.94, 12.65), Offset(21.65, 16.36)),
          (Offset(21.65, 16.36), Offset(17.94, 20.07)),
        ],
        trimCorner: true,
        width: 1.68,
      );
  static final gallery = IconGlyph.figure(
    _box(2.5, 6.86, 21.5, 21, 3.05),
    line: Path()
      ..moveTo(6.14, 3.1)
      ..lineTo(17.86, 3.1),
    detail: Path()
      ..moveTo(3.31, 19.86)
      ..lineTo(8.26, 14.92)
      ..lineTo(11.21, 17.73)
      ..lineTo(16.51, 12.58)
      ..lineTo(21.4, 17.22),
    inlay: _disc(8.26, 11.17, 1.32),
  );
  // 裂缝从相框上沿贯通到下沿。山峰与裂缝分开，填充后仍能识别图片。
  static final imageBroken = IconGlyph.figure(
    SettingsGlyph.photo._shape!,
    detail: Path()
      ..moveTo(2.94, 17.36)
      ..lineTo(6.65, 13.65)
      ..quadraticBezierTo(7.4, 12.9, 8.15, 13.65)
      ..lineTo(10.67, 16.17)
      ..moveTo(16.4, 3.42)
      ..lineTo(13.8, 10.51)
      ..lineTo(17.04, 11.93)
      ..lineTo(12.64, 20.58),
    inlay: SettingsGlyph._photoSun,
  );
  static final camera = IconGlyph.figure(
    Path()
      ..moveTo(5.56, 6.02)
      ..lineTo(7.09, 6.02)
      ..lineTo(9.03, 3.43)
      ..lineTo(14.97, 3.43)
      ..lineTo(16.91, 6.02)
      ..lineTo(18.44, 6.02)
      ..quadraticBezierTo(21.84, 6.02, 21.84, 9.42)
      ..lineTo(21.84, 17.17)
      ..quadraticBezierTo(21.84, 20.57, 18.44, 20.57)
      ..lineTo(5.56, 20.57)
      ..quadraticBezierTo(2.16, 20.57, 2.16, 17.17)
      ..lineTo(2.16, 9.42)
      ..quadraticBezierTo(2.16, 6.02, 5.56, 6.02)
      ..close(),
    detail: _disc(12, 13.05, 4.09),
  );
  static final play = IconGlyph._(
    Path()
      ..moveTo(5.94, 5.14)
      ..quadraticBezierTo(5.94, 2.66, 8.1, 3.89)
      ..lineTo(20.11, 10.72)
      ..quadraticBezierTo(22.28, 12, 20.11, 13.28)
      ..lineTo(8.1, 20.11)
      ..quadraticBezierTo(5.94, 21.34, 5.94, 18.86)
      ..close(),
    stroke: 1.8,
  );
  static final pause = IconGlyph.outline(
    Path()
      ..moveTo(7.81, 4.93)
      ..lineTo(7.81, 19.07)
      ..moveTo(16.19, 4.93)
      ..lineTo(16.19, 19.07),
    width: 2.52,
  );
  static final playCircle = IconGlyph.figure(
    _disc(12, 12, 9.32),
    inlay: Path()
      ..moveTo(10.11, 8.02)
      ..lineTo(16.21, 11.46)
      ..quadraticBezierTo(17.12, 12, 16.21, 12.54)
      ..lineTo(10.11, 15.98)
      ..quadraticBezierTo(9.17, 16.52, 9.17, 15.41)
      ..lineTo(9.17, 8.59)
      ..quadraticBezierTo(9.17, 7.48, 10.11, 8.02)
      ..close(),
  );
  static final pauseCircle = IconGlyph.figure(
    _disc(12, 12, 9.32),
    inlay: _box(8.64, 8.08, 10.99, 15.92, .84)
      ..addPath(_box(13.01, 8.08, 15.36, 15.92, .84), Offset.zero),
  );
  static final grid = IconGlyph.figure(
    _group([
      for (final x in [2.85, 13.9])
        for (final y in [2.85, 13.9]) _box(x, y, x + 7.25, y + 7.25, 1.76),
    ]),
  );
  static final translate = IconGlyph.outline(
    Path()
      ..moveTo(2, 5.61)
      ..lineTo(14.35, 5.61)
      ..moveTo(8.2, 2.44)
      ..lineTo(8.2, 5.61)
      ..moveTo(12.32, 5.61)
      ..quadraticBezierTo(10.21, 14.31, 2.05, 17.63)
      ..moveTo(4.4, 8.86)
      ..quadraticBezierTo(6.48, 13.18, 10.14, 15.32)
      ..moveTo(12.28, 21.05)
      ..lineTo(17.07, 9.37)
      ..lineTo(21.86, 21.05)
      ..moveTo(13.68, 17.55)
      ..lineTo(20.46, 17.55),
  );
}
