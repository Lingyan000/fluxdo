import 'package:flutter/painting.dart';

/// 主题色阶，支持稀疏色表。深浅档位缺失时回到主色。
class FluxSwatch extends ColorSwatch<int> {
  const FluxSwatch(super.primary, super.swatch);

  Color get shade50 => this[50] ?? this;
  Color get shade100 => this[100] ?? this;
  Color get shade200 => this[200] ?? this;
  Color get shade300 => this[300] ?? this;
  Color get shade400 => this[400] ?? this;
  Color get shade500 => this[500] ?? this;
  Color get shade600 => this[600] ?? this;
  Color get shade700 => this[700] ?? this;
  Color get shade800 => this[800] ?? this;
  Color get shade900 => this[900] ?? this;
}

/// 固定中性色与应用的默认色表，主题装配后由语义色接管。
abstract final class FluxSwatches {
  static const transparent = Color(0x00000000);
  static const white = Color(0xffffffff);
  static const black = Color(0xff000000);

  /// 全屏媒体控件常用浅色前景，在深浅两种主题中保持相同的暗底。
  static const mediaOverlay = Color(0xff26282e);

  static const black87 = Color(0xdd000000);
  static const white70 = Color(0xb3ffffff);
  static const white38 = Color(0x62ffffff);
  static const white24 = Color(0x3dffffff);
  static const white54 = Color(0x8affffff);
  static const black54 = Color(0x8a000000);
  static const white10 = Color(0x1affffff);
  static const black12 = Color(0x1f000000);
  static const black26 = Color(0x42000000);
  static const black38 = Color(0x61000000);
  static const black45 = Color(0x73000000);

  static const blue = FluxSwatch(0xff2196f3, {
    50: Color(0xffe3f2fd),
    100: Color(0xffbbdefb),
    200: Color(0xff90caf9),
    300: Color(0xff64b5f6),
    400: Color(0xff42a5f5),
    500: Color(0xff2196f3),
    600: Color(0xff1e88e5),
    700: Color(0xff1976d2),
    800: Color(0xff1565c0),
    900: Color(0xff0d47a1),
  });
  static const red = FluxSwatch(0xfff44336, {
    50: Color(0xffffebee),
    100: Color(0xffffcdd2),
    200: Color(0xffef9a9a),
    300: Color(0xffe57373),
    400: Color(0xffef5350),
    500: Color(0xfff44336),
    600: Color(0xffe53935),
    700: Color(0xffd32f2f),
    800: Color(0xffc62828),
    900: Color(0xffb71c1c),
  });
  static const pink = FluxSwatch(0xffe91e63, {
    50: Color(0xfffce4ec),
    100: Color(0xfff8bbd0),
    200: Color(0xfff48fb1),
    300: Color(0xfff06292),
    400: Color(0xffec407a),
    500: Color(0xffe91e63),
    600: Color(0xffd81b60),
    700: Color(0xffc2185b),
    800: Color(0xffad1457),
    900: Color(0xff880e4f),
  });
  static const purple = FluxSwatch(0xff9c27b0, {
    50: Color(0xfff3e5f5),
    100: Color(0xffe1bee7),
    200: Color(0xffce93d8),
    300: Color(0xffba68c8),
    400: Color(0xffab47bc),
    500: Color(0xff9c27b0),
    600: Color(0xff8e24aa),
    700: Color(0xff7b1fa2),
    800: Color(0xff6a1b9a),
    900: Color(0xff4a148c),
  });
  static const deepPurple = FluxSwatch(0xff673ab7, {
    50: Color(0xffede7f6),
    100: Color(0xffd1c4e9),
    200: Color(0xffb39ddb),
    300: Color(0xff9575cd),
    400: Color(0xff7e57c2),
    500: Color(0xff673ab7),
    600: Color(0xff5e35b1),
    700: Color(0xff512da8),
    800: Color(0xff4527a0),
    900: Color(0xff311b92),
  });
  static const indigo = FluxSwatch(0xff3f51b5, {
    50: Color(0xffe8eaf6),
    100: Color(0xffc5cae9),
    200: Color(0xff9fa8da),
    300: Color(0xff7986cb),
    400: Color(0xff5c6bc0),
    500: Color(0xff3f51b5),
    600: Color(0xff3949ab),
    700: Color(0xff303f9f),
    800: Color(0xff283593),
    900: Color(0xff1a237e),
  });
  static const lightBlue = FluxSwatch(0xff03a9f4, {
    50: Color(0xffe1f5fe),
    100: Color(0xffb3e5fc),
    200: Color(0xff81d4fa),
    300: Color(0xff4fc3f7),
    400: Color(0xff29b6f6),
    500: Color(0xff03a9f4),
    600: Color(0xff039be5),
    700: Color(0xff0288d1),
    800: Color(0xff0277bd),
    900: Color(0xff01579b),
  });
  static const cyan = FluxSwatch(0xff00bcd4, {
    50: Color(0xffe0f7fa),
    100: Color(0xffb2ebf2),
    200: Color(0xff80deea),
    300: Color(0xff4dd0e1),
    400: Color(0xff26c6da),
    500: Color(0xff00bcd4),
    600: Color(0xff00acc1),
    700: Color(0xff0097a7),
    800: Color(0xff00838f),
    900: Color(0xff006064),
  });
  static const teal = FluxSwatch(0xff009688, {
    50: Color(0xffe0f2f1),
    100: Color(0xffb2dfdb),
    200: Color(0xff80cbc4),
    300: Color(0xff4db6ac),
    400: Color(0xff26a69a),
    500: Color(0xff009688),
    600: Color(0xff00897b),
    700: Color(0xff00796b),
    800: Color(0xff00695c),
    900: Color(0xff004d40),
  });
  static const green = FluxSwatch(0xff4caf50, {
    50: Color(0xffe8f5e9),
    100: Color(0xffc8e6c9),
    200: Color(0xffa5d6a7),
    300: Color(0xff81c784),
    400: Color(0xff66bb6a),
    500: Color(0xff4caf50),
    600: Color(0xff43a047),
    700: Color(0xff388e3c),
    800: Color(0xff2e7d32),
    900: Color(0xff1b5e20),
  });
  static const lightGreen = FluxSwatch(0xff8bc34a, {
    50: Color(0xfff1f8e9),
    100: Color(0xffdcedc8),
    200: Color(0xffc5e1a5),
    300: Color(0xffaed581),
    400: Color(0xff9ccc65),
    500: Color(0xff8bc34a),
    600: Color(0xff7cb342),
    700: Color(0xff689f38),
    800: Color(0xff558b2f),
    900: Color(0xff33691e),
  });
  static const lime = FluxSwatch(0xffcddc39, {
    50: Color(0xfff9fbe7),
    100: Color(0xfff0f4c3),
    200: Color(0xffe6ee9c),
    300: Color(0xffdce775),
    400: Color(0xffd4e157),
    500: Color(0xffcddc39),
    600: Color(0xffc0ca33),
    700: Color(0xffafb42b),
    800: Color(0xff9e9d24),
    900: Color(0xff827717),
  });
  static const yellow = FluxSwatch(0xffffeb3b, {
    50: Color(0xfffffde7),
    100: Color(0xfffff9c4),
    200: Color(0xfffff59d),
    300: Color(0xfffff176),
    400: Color(0xffffee58),
    500: Color(0xffffeb3b),
    600: Color(0xfffdd835),
    700: Color(0xfffbc02d),
    800: Color(0xfff9a825),
    900: Color(0xfff57f17),
  });
  static const amber = FluxSwatch(0xffffc107, {
    50: Color(0xfffff8e1),
    100: Color(0xffffecb3),
    200: Color(0xffffe082),
    300: Color(0xffffd54f),
    400: Color(0xffffca28),
    500: Color(0xffffc107),
    600: Color(0xffffb300),
    700: Color(0xffffa000),
    800: Color(0xffff8f00),
    900: Color(0xffff6f00),
  });
  static const orange = FluxSwatch(0xffff9800, {
    50: Color(0xfffff3e0),
    100: Color(0xffffe0b2),
    200: Color(0xffffcc80),
    300: Color(0xffffb74d),
    400: Color(0xffffa726),
    500: Color(0xffff9800),
    600: Color(0xfffb8c00),
    700: Color(0xfff57c00),
    800: Color(0xffef6c00),
    900: Color(0xffe65100),
  });
  static const deepOrange = FluxSwatch(0xffff5722, {
    50: Color(0xfffbe9e7),
    100: Color(0xffffccbc),
    200: Color(0xffffab91),
    300: Color(0xffff8a65),
    400: Color(0xffff7043),
    500: Color(0xffff5722),
    600: Color(0xfff4511e),
    700: Color(0xffe64a19),
    800: Color(0xffd84315),
    900: Color(0xffbf360c),
  });
  static const brown = FluxSwatch(0xff795548, {
    50: Color(0xffefebe9),
    100: Color(0xffd7ccc8),
    200: Color(0xffbcaaa4),
    300: Color(0xffa1887f),
    400: Color(0xff8d6e63),
    500: Color(0xff795548),
    600: Color(0xff6d4c41),
    700: Color(0xff5d4037),
    800: Color(0xff4e342e),
    900: Color(0xff3e2723),
  });
  static const grey = FluxSwatch(0xff9e9e9e, {
    50: Color(0xfffafafa),
    100: Color(0xfff5f5f5),
    200: Color(0xffeeeeee),
    300: Color(0xffe0e0e0),
    350: Color(0xffd6d6d6),
    400: Color(0xffbdbdbd),
    500: Color(0xff9e9e9e),
    600: Color(0xff757575),
    700: Color(0xff616161),
    800: Color(0xff424242),
    850: Color(0xff303030),
    900: Color(0xff212121),
  });
  static const blueGrey = FluxSwatch(0xff607d8b, {
    50: Color(0xffeceff1),
    100: Color(0xffcfd8dc),
    200: Color(0xffb0bec5),
    300: Color(0xff90a4ae),
    400: Color(0xff78909c),
    500: Color(0xff607d8b),
    600: Color(0xff546e7a),
    700: Color(0xff455a64),
    800: Color(0xff37474f),
    900: Color(0xff263238),
  });
  static const redAccent = FluxSwatch(0xffff5252, {
    100: Color(0xffff8a80),
    200: Color(0xffff5252),
    400: Color(0xffff1744),
    700: Color(0xffd50000),
  });
  static const orangeAccent = FluxSwatch(0xffffab40, {
    100: Color(0xffffd180),
    200: Color(0xffffab40),
    400: Color(0xffff9100),
    700: Color(0xffff6d00),
  });
  static const greenAccent = FluxSwatch(0xff69f0ae, {
    100: Color(0xffb9f6ca),
    200: Color(0xff69f0ae),
    400: Color(0xff00e676),
    700: Color(0xff00c853),
  });
  static const lightGreenAccent = FluxSwatch(0xffb2ff59, {
    100: Color(0xffccff90),
    200: Color(0xffb2ff59),
    400: Color(0xff76ff03),
    700: Color(0xff64dd17),
  });
}
