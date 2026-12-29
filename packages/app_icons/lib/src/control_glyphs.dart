part of 'icon_painters.dart';

/// 方向、状态和文件操作。反向操作共用一条路径，关闭态保留原轮廓。
abstract final class ControlGlyph {
  static final cameraOff = InterfaceGlyph.camera.slashed(inset: 3.45);
  static final videoOff = EditorGlyph.video.slashed(inset: 3.45);
  static final microphoneOff = EditorGlyph.microphone.slashed(inset: 3.45);
  static final folderOff = SettingsGlyph.folder.slashed(inset: 3.45);
  static final gridOff = InterfaceGlyph.grid.slashed(inset: 3.4);
  static final layersOff = SettingsGlyph.layers.slashed(inset: 3.45);
  static final dot = IconGlyph.outline(Path(), solid: _disc(12, 12, 9.7));
  static final minusCircle = InterfaceGlyph._ring(
    Path()
      ..moveTo(7.88, 12)
      ..lineTo(16.12, 12),
  );

  static final _pair = Path()
    ..moveTo(5.95, 5.91)
    ..lineTo(12, 11.81)
    ..lineTo(18.05, 5.91)
    ..moveTo(5.95, 12.24)
    ..lineTo(12, 18.14)
    ..lineTo(18.05, 12.24);
  static final doubleDown = IconGlyph.outline(_pair, width: 1.83);
  static final doubleUp = IconGlyph.outline(
    InterfaceGlyph._turn(_pair, 2),
    width: 1.83,
  );
  static final doubleRight = IconGlyph.outline(
    InterfaceGlyph._turn(_pair, 3),
    width: 1.83,
  );
  static final _page = Path()
    ..moveTo(5.55, 4.83)
    ..lineTo(5.55, 19.17)
    ..moveTo(18.54, 5.02)
    ..lineTo(11.45, 12)
    ..lineTo(18.54, 18.98);
  static final firstPage = IconGlyph.outline(_page, width: 1.85);
  static final lastPage = IconGlyph.outline(
    MediaGlyph._mirror(_page),
    width: 1.85,
  );

  static final _top = Path()
    ..moveTo(4.12, 3.5)
    ..lineTo(19.88, 3.5)
    ..moveTo(12, 20.85)
    ..lineTo(12, 7.67)
    ..moveTo(6.48, 13.19)
    ..lineTo(12, 7.67)
    ..lineTo(17.52, 13.19);
  static final toTop = IconGlyph.outline(_top, width: 1.78);
  static final toBottom = IconGlyph.outline(
    InterfaceGlyph._turn(_top, 2),
    width: 1.78,
  );
  static final arrowOut = IconGlyph.outline(
    Path()
      ..moveTo(5.1, 18.9)
      ..lineTo(18.9, 5.1)
      ..moveTo(7.95, 5.1)
      ..lineTo(18.9, 5.1)
      ..lineTo(18.9, 16.05),
    width: 1.87,
  );
  static final returnToSource = IconGlyph.outline(
    Path()
      ..moveTo(21.2, 12)
      ..lineTo(2.8, 12)
      ..moveTo(9.24, 5.56)
      ..lineTo(2.8, 12)
      ..lineTo(9.24, 18.44),
    width: 1.87,
  );

  static IconGlyph _fold(bool inward) {
    final half = Path()
      ..moveTo(6.83, inward ? 3.74 : 8.72)
      ..lineTo(12, inward ? 8.74 : 3.72)
      ..lineTo(17.17, inward ? 3.74 : 8.72);
    return IconGlyph.outline(
      _group([half, InterfaceGlyph._turn(half, 2)]),
      width: 1.82,
    );
  }

  static final fold = _fold(true);
  static final unfold = _fold(false);
  static final reset = IconGlyph.outline(
    MediaGlyph._mirror(SettingsGlyph.reload._line!),
  );
  static final _loop = Path()
    ..moveTo(3.25, 12.15)
    ..lineTo(3.25, 10.42)
    ..quadraticBezierTo(3.25, 6.18, 7.5, 6.18)
    ..lineTo(19.62, 6.18)
    ..moveTo(16.22, 2.78)
    ..lineTo(19.62, 6.18)
    ..lineTo(16.22, 9.58);
  static final repeat = IconGlyph.outline(
    _group([_loop, InterfaceGlyph._turn(_loop, 2)]),
  );
  static final infinity = IconGlyph.symbol(
    Path()
      ..moveTo(12, 12)
      ..cubicTo(14.43, 8.71, 15.79, 6.97, 17.96, 6.97)
      ..cubicTo(23.62, 6.97, 23.62, 17.03, 17.96, 17.03)
      ..cubicTo(13.7, 17.03, 10.3, 6.97, 6.04, 6.97)
      ..cubicTo(.38, 6.97, .38, 17.03, 6.04, 17.03)
      ..cubicTo(8.21, 17.03, 9.57, 15.29, 12, 12)
      ..close(),
    width: 1.83,
  );
  static final steps = IconGlyph.figure(
    _disc(12, 12, 3.1),
    line: Path()
      ..moveTo(4, 12)
      ..lineTo(8.9, 12)
      ..moveTo(15.1, 12)
      ..lineTo(20, 12),
    solid: _group([_disc(3.6, 12, 1.85), _disc(20.4, 12, 1.85)]),
  );

  static final _swipeLeft = MediaGlyph._mirror(SettingsGlyph.swipe._line!);
  static final swipeLeft = IconGlyph.outline(
    _swipeLeft,
    solid: _disc(20.7, 18.27, 1.84),
  );
  static final swipeDown = IconGlyph.outline(
    InterfaceGlyph._turn(SettingsGlyph.swipe._line!, 1),
    solid: _disc(5.73, 3.3, 1.84),
  );

  static final newFolder = SettingsGlyph.folder.withStrokeBadge(
    const [
      (Offset(14.9, 18.45), Offset(22.1, 18.45)),
      (Offset(18.5, 14.85), Offset(18.5, 22.05)),
    ],
    trimCorner: true,
    width: 1.75,
  );
  static final folderOpen = IconGlyph.figure(
    Path()
      ..moveTo(2.44, 18.27)
      ..lineTo(4.52, 12.26)
      ..quadraticBezierTo(5.12, 10.54, 7.14, 10.54)
      ..lineTo(20.55, 10.54)
      ..quadraticBezierTo(22.96, 10.54, 22.21, 12.68)
      ..lineTo(20.1, 18.7)
      ..quadraticBezierTo(19.5, 20.41, 17.65, 20.41)
      ..lineTo(4.1, 20.41)
      ..quadraticBezierTo(1.7, 20.41, 2.44, 18.27)
      ..close(),
    line: Path()
      ..moveTo(2.44, 18.27)
      ..lineTo(2.44, 6.46)
      ..quadraticBezierTo(2.44, 3.59, 5.31, 3.59)
      ..lineTo(9.18, 3.59)
      ..lineTo(12.26, 6.68)
      ..lineTo(18.36, 6.68)
      ..quadraticBezierTo(20.75, 6.68, 20.75, 9.07)
      ..lineTo(20.75, 10.54),
  );
  static final restoreTrash = ContentGlyph.trash
      .withFillDetails(detail: Path())
      .withStrokeBadge(
        const [
          (Offset(9.19, 12.96), Offset(12, 10.15)),
          (Offset(12, 10.15), Offset(14.81, 12.96)),
          (Offset(12, 10.15), Offset(12, 17)),
        ],
        cutout: _box(8, 8, 16, 18.7, 1),
        width: 1.58,
      );

  static final tab = IconGlyph.figure(
    SettingsGlyph._browserFrame(),
    detail: Path()
      ..moveTo(12.7, 3.73)
      ..lineTo(12.7, 9.74)
      ..lineTo(21.59, 9.74),
  );
  static final tabs = IconGlyph.figure(
    _box(2.46, 7.88, 17.83, 20.98, 2.64),
    line: Path()
      ..moveTo(6.43, 4.54)
      ..quadraticBezierTo(7.22, 3.02, 9.27, 3.02)
      ..lineTo(18.18, 3.02)
      ..quadraticBezierTo(21.54, 3.02, 21.54, 6.4)
      ..lineTo(21.54, 14.05)
      ..quadraticBezierTo(21.54, 15.65, 20.69, 16.51),
  );
  static final _rotateCorner = Path()
    ..moveTo(2.11, 8.73)
    ..quadraticBezierTo(3.4, 3.75, 9.14, 2.62)
    ..moveTo(6.94, 1.24)
    ..lineTo(9.48, 2.55)
    ..lineTo(8.2, 5.14);
  static final rotateScreen = IconGlyph.figure(
    _box(6.94, 3.35, 17.06, 20.65, 2.16).transform(
      (Matrix4.identity()
            ..translateByDouble(12, 12, 0, 1)
            ..rotateZ(math.pi / 4)
            ..translateByDouble(-12, -12, 0, 1))
          .storage,
    ),
    line: _group([_rotateCorner, InterfaceGlyph._turn(_rotateCorner, 2)]),
    width: 1.56,
  );
  static final _cap = Path()
    ..moveTo(4.91, 2.86)
    ..lineTo(19.09, 2.86);
  static final _glassSide = Path()
    ..moveTo(6.18, 2.86)
    ..lineTo(6.18, 5.95)
    ..cubicTo(6.18, 9.21, 10.91, 10.2, 10.91, 12)
    ..cubicTo(10.91, 13.8, 6.18, 14.79, 6.18, 18.05)
    ..lineTo(6.18, 21.14);
  static final hourglass = IconGlyph.figure(
    Path.from(_glassSide)
      ..extendWithPath(InterfaceGlyph._turn(_glassSide, 2), Offset.zero)
      ..close(),
    line: _group([_cap, InterfaceGlyph._turn(_cap, 2)]),
    inlay: Path()
      ..moveTo(8.46, 19.24)
      ..lineTo(12, 16.1)
      ..lineTo(15.54, 19.24)
      ..close(),
  );
  static final skipNext = IconGlyph.figure(
    Path()
      ..moveTo(4.46, 5.68)
      ..quadraticBezierTo(4.46, 4.02, 5.88, 4.96)
      ..lineTo(15.65, 11.36)
      ..quadraticBezierTo(16.55, 12, 15.65, 12.64)
      ..lineTo(5.88, 19.04)
      ..quadraticBezierTo(4.46, 19.98, 4.46, 18.32)
      ..close(),
    line: Path()
      ..moveTo(19.56, 4.89)
      ..lineTo(19.56, 19.11),
    width: 1.8,
  );
  static final stop = IconGlyph.outline(
    Path(),
    solid: _box(4.33, 4.33, 19.67, 19.67, 2.67),
  );
}
