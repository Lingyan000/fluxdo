import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/services.dart';
import 'package:material_color_utilities/material_color_utilities.dart'
    show Blend;

import '../utils/seed_color_scheme.dart';

/// 系统只提供强调色，明暗配色都交给主题解析器生成。
Future<Color?> readSystemAccent() async {
  try {
    final palette = await DynamicColorPlugin.getCorePalette();
    if (palette != null) return Color(palette.primary.get(40));
  } on PlatformException {
    // 没有系统调色板时，继续尝试桌面强调色。
  }

  try {
    final accent = await DynamicColorPlugin.getAccentColor();
    if (accent == null) return null;
    return SeedColorScheme.from(seedColor: accent).primary;
  } on PlatformException {
    return null;
  }
}

extension ThemeColorHarmony on Color {
  Color harmonizeWith(Color primary) {
    if (this == primary) return this;
    return Color(Blend.harmonize(toARGB32(), primary.toARGB32()));
  }
}
