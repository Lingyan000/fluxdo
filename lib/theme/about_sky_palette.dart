// Copyright 2026, compose-miuix-ui contributors
// SPDX-License-Identifier: Apache-2.0
// 动态背景的明暗配色由 BgEffectConfig.kt 改编。
// 来源及许可见 assets/licenses/miuix.txt。
import 'dart:ui' show Brightness;

import 'package:flutter/painting.dart';

import 'system_accent.dart';

/// 背景的光色在墨绿和薄荷白之间随明暗主题切换，标志保留自己的三条色带。
class AboutSkyPalette {
  const AboutSkyPalette._({
    required this.base,
    required this.highlight,
    required this.main,
    required this.warm,
    required this.cool,
  });

  static const _gold = Color(0xffffb003);
  // 标志的三条色带在变形时保持水平，分界沿用矢量标志内圆的比例。
  static const logoRim = Color(0xfff0f0f0);
  static const _ink = Color(0xff1c1c1e);
  static const logo = LinearGradient(
    begin: Alignment.topCenter,
    end: Alignment.bottomCenter,
    colors: [_ink, _ink, logoRim, logoRim, _gold, _gold],
    stops: [0, 233 / 842, 233 / 842, 609 / 842, 609 / 842, 1],
  );

  final Color base;
  final Color highlight;
  final List<Color> main;
  final List<Color> warm;
  final List<Color> cool;

  static AboutSkyPalette resolve(Brightness mode, Color accent) {
    final dark = mode == Brightness.dark;
    // 色相小幅跟随强调色。相邻阶段共用颜色，换色时保留绿色基调。
    Color tint(Color color) =>
        Color.lerp(color, color.harmonizeWith(accent), .2)!;
    final teal = tint(dark ? const Color(0xff013238) : const Color(0xff86e2d1));
    final sea = tint(dark ? const Color(0xff054756) : const Color(0xff96d5f7));
    final jade = tint(dark ? const Color(0xff02693a) : const Color(0xffb1f8cd));
    final leaf = tint(dark ? const Color(0xff346b26) : const Color(0xffffeab1));
    final dusk = tint(dark ? const Color(0xff402746) : const Color(0xffffd4ce));
    return AboutSkyPalette._(
      base: dark ? const Color(0xff060c12) : const Color(0xfff8faf9),
      highlight: tint(dark ? const Color(0xff189465) : const Color(0xfffffcd1)),
      // 从右下开始，依次为右下、右上、左上、左下。
      main: [teal, sea, jade, sea],
      warm: [jade, teal, leaf, teal],
      cool: [sea, dusk, jade, teal],
    );
  }
}
