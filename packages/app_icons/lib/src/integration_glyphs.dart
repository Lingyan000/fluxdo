part of 'icon_painters.dart';

// 更新与历史只翻转回转箭头和表盘的缺口，指针始终朝向右下。
IconGlyph _clockWithArrow({required bool clockwise}) {
  const width = 1.68;
  const end = Offset(16.32, 6.88);
  const radius = 2.42;
  final arrow = Path()
    ..addArc(const Rect.fromLTRB(2.34, 2.34, 21.66, 21.66), .19, 5.54)
    ..moveTo(end.dx, end.dy)
    ..lineTo(20.26, end.dy)
    ..lineTo(20.26, 2.73);
  final dial = Path.combine(
    ui.PathOperation.difference,
    _disc(12, 12, 6.85),
    _box(end.dx - radius, end.dy - radius, 24, end.dy + radius, radius),
  );
  return IconGlyph._(
    null,
    line: clockwise ? arrow : MediaGlyph._mirror(arrow),
    fillShape: clockwise ? dial : MediaGlyph._mirror(dial),
    detail: Path()
      ..moveTo(12, 8.68)
      ..lineTo(12, 12)
      ..lineTo(14.79, 13.63),
    stroke: width,
    selectedLineWeight: width,
    inside: width,
  );
}

/// 元宇宙、设备与支付。相同设备和服务在不同入口共用主体。
abstract final class IntegrationGlyph {
  // 插件的外凸卡榫与内凹槽分居两侧，填充后仍可从剪影辨认。
  static final plugin = IconGlyph._(
    Path()
      ..moveTo(4.05, 7.75)
      ..quadraticBezierTo(4.05, 5.8, 6, 5.8)
      ..lineTo(9.22, 5.8)
      ..cubicTo(8.16, .73, 15.23, .73, 14.18, 5.8)
      ..lineTo(16.65, 5.8)
      ..quadraticBezierTo(18.6, 5.8, 18.6, 7.75)
      ..lineTo(18.6, 10.7)
      ..cubicTo(23.55, 9.57, 23.55, 16.75, 18.6, 15.62)
      ..lineTo(18.6, 18.45)
      ..quadraticBezierTo(18.6, 20.4, 16.65, 20.4)
      ..lineTo(13.78, 20.4)
      ..cubicTo(14.81, 15.28, 7.84, 15.28, 8.88, 20.4)
      ..lineTo(6, 20.4)
      ..quadraticBezierTo(4.05, 20.4, 4.05, 18.45)
      ..lineTo(4.05, 15.62)
      ..cubicTo(9.17, 16.75, 9.17, 9.57, 4.05, 10.7)
      ..close(),
  );

  static final plug = IconGlyph._(
    Path()
      ..moveTo(5.8, 7.6)
      ..lineTo(18.2, 7.6)
      ..lineTo(18.2, 11)
      ..cubicTo(18.2, 19.7, 5.8, 19.7, 5.8, 11)
      ..close(),
    line: Path()
      ..moveTo(8.68, 2.8)
      ..lineTo(8.68, 7.6)
      ..moveTo(15.32, 2.8)
      ..lineTo(15.32, 7.6)
      ..moveTo(4.55, 7.6)
      ..lineTo(19.45, 7.6)
      ..moveTo(12, 17.52)
      ..lineTo(12, 21.2),
  );

  // 电源是开口符号，保留顶部缺口和竖杆的原始线宽。
  static final power = IconGlyph.outline(
    Path()
      ..addArc(
        const Rect.fromLTRB(3.7, 4.62, 20.3, 21.22),
        -.96,
        math.pi + 1.92,
      )
      ..moveTo(12, 2.75)
      ..lineTo(12, 11.55),
    width: 1.8,
  );

  // 箭尖穿过云底开口。只给云身填色，箭杆和箭尖两侧始终透出背景。
  static final cloudDownload = IconGlyph._(
    null,
    line: Path.from(SettingsGlyph._cloud)
      ..moveTo(12, 10.7)
      ..lineTo(12, 20.82)
      ..moveTo(8.27, 17.09)
      ..lineTo(12, 20.82)
      ..lineTo(15.73, 17.09),
    fillShape: Path.combine(
      ui.PathOperation.difference,
      SettingsGlyph._cloud,
      _box(10, 8.7, 14, 20, 2)
        ..addRRect(RRect.fromLTRBXY(6.42, 15.21, 17.58, 21, 1.88, 1.88)),
    ),
    stroke: 1.68,
    selectedLineWeight: 1.68,
  );
  static final cloudError = IconGlyph.figure(
    SettingsGlyph.cloud._shape!,
    detail: Path()
      ..moveTo(12, 7.9)
      ..lineTo(12, 11.7),
    inlay: _disc(12, 14.85, 1.03),
  );
  static final cloudDone = IconGlyph.figure(
    SettingsGlyph.cloud._shape!,
    detail: Path()
      ..moveTo(8.48, 12.08)
      ..lineTo(10.91, 14.51)
      ..lineTo(15.66, 9.76),
  );
  static final syncError = IconGlyph.outline(
    Path.from(SettingsGlyph.sync._line!)
      ..moveTo(12, 8.7)
      ..lineTo(12, 12.28),
    solid: _disc(12, 15.49, 1.04),
  );
  static final update = _clockWithArrow(clockwise: true);

  // 手机上的动作和状态沿用设置页的机身、底线和边距。
  static final _phone = SettingsGlyph.phone._shape!;
  static final _phoneBar = SettingsGlyph.phone._detail!;
  static final install = IconGlyph.figure(
    _phone,
    detail: Path.from(_phoneBar)
      ..moveTo(12, 6.48)
      ..lineTo(12, 14)
      ..moveTo(8.85, 10.85)
      ..lineTo(12, 14)
      ..lineTo(15.15, 10.85),
  );
  static final developer = IconGlyph.figure(
    _phone,
    detail: Path.from(_phoneBar)
      ..moveTo(10.5, 7.75)
      ..lineTo(8.12, 10.4)
      ..lineTo(10.5, 13.05)
      ..moveTo(13.5, 7.75)
      ..lineTo(15.88, 10.4)
      ..lineTo(13.5, 13.05),
    width: 1.58,
  );
  static final screenLock = IconGlyph._(
    _box(8.9, 9.7, 15.1, 14.36, 1.02),
    line: _group([_phone, _phoneBar])
      ..moveTo(10.1, 9.7)
      ..lineTo(10.1, 8.54)
      ..cubicTo(10.1, 5.73, 13.9, 5.73, 13.9, 8.54)
      ..lineTo(13.9, 9.7),
    stroke: 1.47,
    lineWeight: 1.61,
  );
  static final devices = IconGlyph.figure(
    _box(14.09, 8.4, 21.62, 20.42, 1.75),
    line: Path()
      ..moveTo(11.12, 16.3)
      ..lineTo(4.47, 16.3)
      ..quadraticBezierTo(2.38, 16.3, 2.38, 14.2)
      ..lineTo(2.38, 5.68)
      ..quadraticBezierTo(2.38, 3.58, 4.47, 3.58)
      ..lineTo(16.72, 3.58)
      ..quadraticBezierTo(18.82, 3.58, 18.82, 5.58)
      ..moveTo(8.03, 16.3)
      ..lineTo(8.03, 20.04)
      ..moveTo(5.06, 20.04)
      ..lineTo(11, 20.04),
    detail: Path()
      ..moveTo(17.14, 17.76)
      ..lineTo(18.57, 17.76),
    width: 1.58,
  );
  static final chip = IconGlyph._(
    _box(5.59, 5.59, 18.41, 18.41, 2.57),
    detail: _box(9.47, 9.47, 14.53, 14.53, .86),
    line: _group([
      for (final p in [8.05, 12.0, 15.95])
        Path()
          ..moveTo(p, 2.74)
          ..lineTo(p, 5.59)
          ..moveTo(p, 18.41)
          ..lineTo(p, 21.26)
          ..moveTo(2.74, p)
          ..lineTo(5.59, p)
          ..moveTo(18.41, p)
          ..lineTo(21.26, p),
    ]),
  );
  static final robot = IconGlyph._(
    _box(4.12, 6.93, 19.88, 19.85, 3.75),
    line: Path()
      ..moveTo(12, 3.74)
      ..lineTo(12, 6.93)
      ..moveTo(1.98, 11.92)
      ..lineTo(1.98, 14.86)
      ..moveTo(22.02, 11.92)
      ..lineTo(22.02, 14.86),
    solid: _disc(12, 3.47, 1.47),
    detail: Path()
      ..moveTo(8.97, 12.25)
      ..lineTo(8.97, 14.53)
      ..moveTo(15.03, 12.25)
      ..lineTo(15.03, 14.53),
    inside: 2.03,
  );

  static final hierarchy = IconGlyph._(
    _group([
      _box(2.56, 9.12, 9.1, 14.88, 1.44),
      _box(14.9, 3.48, 21.44, 9.24, 1.44),
      _box(14.9, 14.76, 21.44, 20.52, 1.44),
    ]),
    line: Path()
      ..moveTo(9.1, 12)
      ..lineTo(12, 12)
      ..moveTo(14.9, 6.36)
      ..lineTo(13.21, 6.36)
      ..quadraticBezierTo(12, 6.36, 12, 7.57)
      ..lineTo(12, 16.43)
      ..quadraticBezierTo(12, 17.64, 13.21, 17.64)
      ..lineTo(14.9, 17.64),
    stroke: 1.53,
  );
  static final joinBranches = IconGlyph.outline(
    Path()
      ..moveTo(5.08, 20.66)
      ..lineTo(5.08, 18.3)
      ..cubicTo(5.08, 14.3, 12, 13.89, 12, 9.84)
      ..lineTo(12, 3.34)
      ..moveTo(18.92, 20.66)
      ..lineTo(18.92, 18.3)
      ..cubicTo(18.92, 14.3, 12, 13.89, 12, 9.84)
      ..moveTo(7.92, 7.42)
      ..lineTo(12, 3.34)
      ..lineTo(16.08, 7.42),
  );
  static final cube = IconGlyph._(
    Path()
      ..moveTo(11.14, 2.93)
      ..quadraticBezierTo(12, 2.46, 12.86, 2.93)
      ..lineTo(19.7, 6.69)
      ..quadraticBezierTo(20.52, 7.14, 20.52, 8.12)
      ..lineTo(20.52, 15.88)
      ..quadraticBezierTo(20.52, 16.86, 19.7, 17.31)
      ..lineTo(12.86, 21.07)
      ..quadraticBezierTo(12, 21.54, 11.14, 21.07)
      ..lineTo(4.3, 17.31)
      ..quadraticBezierTo(3.48, 16.86, 3.48, 15.88)
      ..lineTo(3.48, 8.12)
      ..quadraticBezierTo(3.48, 7.14, 4.3, 6.69)
      ..close(),
    detail: Path()
      ..moveTo(3.95, 7.08)
      ..lineTo(12, 11.66)
      ..lineTo(20.05, 7.08)
      ..moveTo(12, 11.66)
      ..lineTo(12, 21.13),
  );

  // 复用闭锁轮廓，状态标记取代锁孔，避免在最小尺寸挤成一团。
  static final _lock = ContentGlyph.topicClosed;
  static final secureLock = IconGlyph._(
    _lock._shape,
    line: _lock._line,
    stroke: _lock._stroke,
    detail: Path()
      ..moveTo(9.64, 15.47)
      ..lineTo(14.36, 15.47)
      ..moveTo(12, 13.11)
      ..lineTo(12, 17.83),
  );
  static final balanceLocked =
      IconGlyph._(
        _lock._shape,
        line: _lock._line,
        stroke: _lock._stroke,
      ).withBadge(
        _disc(17.86, 17.75, 4.48)
          ..moveTo(17.86, 15.44)
          ..lineTo(17.86, 17.75)
          ..lineTo(19.41, 18.66),
        cutout: _disc(17.86, 17.75, 6.29),
        width: 1.44,
      );

  static final walletBalance = IconGlyph.figure(
    Path()
      ..moveTo(2.81, 8.28)
      ..lineTo(2.81, 17.72)
      ..quadraticBezierTo(2.81, 20.5, 5.58, 20.5)
      ..lineTo(18.42, 20.5)
      ..quadraticBezierTo(21.19, 20.5, 21.19, 17.72)
      ..lineTo(21.19, 10.22)
      ..quadraticBezierTo(21.19, 7.45, 18.42, 7.45)
      ..lineTo(3.07, 7.45),
    line: Path()
      ..moveTo(18.46, 7.18)
      ..lineTo(18.46, 4.94)
      ..quadraticBezierTo(18.46, 3.02, 16.47, 3.35)
      ..lineTo(5.02, 5.29)
      ..quadraticBezierTo(2.81, 5.64, 2.81, 8.28),
    detail: Path()
      ..moveTo(21.19, 11.61)
      ..lineTo(16.27, 11.61)
      ..cubicTo(13.01, 11.61, 13.01, 16.36, 16.27, 16.36)
      ..lineTo(21.19, 16.36),
    width: 1.61,
  );
  static final coin = IconGlyph._(
    _disc(12, 12, 9.13),
    detail: _diamond(12, 12, 4.56, 4.56, .85),
  );
  static final payment = IconGlyph._(
    _box(2.76, 5.11, 21.24, 18.89, 2.82),
    detail: Path()
      ..moveTo(3.06, 9.56)
      ..lineTo(20.94, 9.56)
      ..moveTo(6.47, 14.74)
      ..lineTo(10.29, 14.74),
  );
  static final receipt = IconGlyph._(
    Path()
      ..moveTo(5, 20.99)
      ..lineTo(5, 5.34)
      ..quadraticBezierTo(5, 2.97, 7.37, 2.97)
      ..lineTo(16.63, 2.97)
      ..quadraticBezierTo(19, 2.97, 19, 5.34)
      ..lineTo(19, 20.99)
      ..lineTo(15.5, 18.83)
      ..lineTo(12, 20.99)
      ..lineTo(8.5, 18.83)
      ..close(),
    detail: Path()
      ..moveTo(8.65, 7.27)
      ..lineTo(15.35, 7.27)
      ..moveTo(8.65, 11.02)
      ..lineTo(15.35, 11.02)
      ..moveTo(8.65, 14.77)
      ..lineTo(12.58, 14.77),
  );
  static final shoppingBag = IconGlyph._(
    Path()
      ..moveTo(6.64, 7.35)
      ..lineTo(17.36, 7.35)
      ..quadraticBezierTo(19.26, 7.35, 19.42, 9.28)
      ..lineTo(20.21, 18.13)
      ..quadraticBezierTo(20.47, 21.12, 17.31, 21.12)
      ..lineTo(6.69, 21.12)
      ..quadraticBezierTo(3.53, 21.12, 3.79, 18.13)
      ..lineTo(4.58, 9.28)
      ..quadraticBezierTo(4.74, 7.35, 6.64, 7.35)
      ..close(),
    line: Path()
      ..moveTo(8.35, 7.35)
      ..lineTo(8.35, 6.46)
      ..cubicTo(8.35, 1.49, 15.65, 1.49, 15.65, 6.46)
      ..lineTo(15.65, 7.35),
    detail: Path()
      ..moveTo(8.35, 7.35)
      ..lineTo(8.35, 10.22)
      ..moveTo(15.65, 7.35)
      ..lineTo(15.65, 10.22),
  );
  static final store = IconGlyph._(
    Path()
      ..moveTo(2.83, 8.66)
      ..lineTo(4.38, 4.93)
      ..quadraticBezierTo(4.91, 3.59, 6.3, 3.59)
      ..lineTo(17.7, 3.59)
      ..quadraticBezierTo(19.09, 3.59, 19.62, 4.93)
      ..lineTo(21.17, 8.66)
      ..cubicTo(21.66, 12.8, 15.57, 12.92, 15.08, 9.32)
      ..cubicTo(14.8, 12.72, 9.2, 12.72, 8.92, 9.32)
      ..cubicTo(8.43, 12.92, 2.34, 12.8, 2.83, 8.66)
      ..close(),
    line: Path()
      ..moveTo(4.16, 11.04)
      ..lineTo(4.16, 18.41)
      ..quadraticBezierTo(4.16, 20.45, 6.2, 20.45)
      ..lineTo(17.8, 20.45)
      ..quadraticBezierTo(19.84, 20.45, 19.84, 18.41)
      ..lineTo(19.84, 11.04)
      ..moveTo(9.54, 20.45)
      ..lineTo(9.54, 15.08)
      ..lineTo(14.46, 15.08)
      ..lineTo(14.46, 20.45),
    detail: Path()
      ..moveTo(8.92, 9.32)
      ..lineTo(9.61, 3.59)
      ..moveTo(15.08, 9.32)
      ..lineTo(14.39, 3.59),
  );

  static final stats = IconGlyph._(
    _group([
      _box(3.29, 12.63, 6.77, 20.36, 1.24),
      _box(10.26, 3.64, 13.74, 20.36, 1.24),
      _box(17.23, 8.52, 20.71, 20.36, 1.24),
    ]),
    stroke: 1.54,
  );
  static final trend = IconGlyph.outline(
    Path()
      ..moveTo(2.58, 17.82)
      ..lineTo(9.05, 11.35)
      ..lineTo(13.02, 15.32)
      ..lineTo(21.42, 6.92)
      ..moveTo(14.95, 6.92)
      ..lineTo(21.42, 6.92)
      ..lineTo(21.42, 13.39),
    width: 1.78,
  );
  static final pulse = IconGlyph.outline(
    Path()
      ..moveTo(2.2, 12.3)
      ..lineTo(6.73, 12.3)
      ..lineTo(9.6, 4.04)
      ..lineTo(14.4, 19.96)
      ..lineTo(17.27, 12.3)
      ..lineTo(21.8, 12.3),
    width: 1.79,
  );
  static final lightning = IconGlyph._(
    Path()
      ..moveTo(14.13, 2.44)
      ..lineTo(4.88, 13.56)
      ..lineTo(11.11, 13.56)
      ..lineTo(9.87, 21.56)
      ..lineTo(19.12, 10.44)
      ..lineTo(12.89, 10.44)
      ..close(),
  );
  static final lab = IconGlyph._(
    Path()
      ..moveTo(9.16, 3.19)
      ..lineTo(9.16, 9.15)
      ..lineTo(3.74, 17.72)
      ..quadraticBezierTo(1.88, 20.81, 5.47, 20.81)
      ..lineTo(18.53, 20.81)
      ..quadraticBezierTo(22.12, 20.81, 20.26, 17.72)
      ..lineTo(14.84, 9.15)
      ..lineTo(14.84, 3.19)
      ..close(),
    line: Path()
      ..moveTo(7.51, 3.19)
      ..lineTo(16.49, 3.19),
    detail: Path()
      ..moveTo(6.15, 14.01)
      ..cubicTo(10.19, 11.42, 13.81, 16.56, 17.85, 14.01),
  );
  static final wrench = IconGlyph._(
    Path()
      ..moveTo(20.83, 6.32)
      ..cubicTo(22.75, 10.98, 18.63, 15.77, 13.65, 14.34)
      ..lineTo(7.51, 20.48)
      ..cubicTo(4.92, 23.07, .93, 19.08, 3.52, 16.49)
      ..lineTo(9.66, 10.35)
      ..cubicTo(8.23, 5.37, 13.02, 1.25, 17.68, 3.17)
      ..lineTo(14.23, 6.62)
      ..lineTo(14.68, 9.32)
      ..lineTo(17.38, 9.77)
      ..close(),
  );
}
