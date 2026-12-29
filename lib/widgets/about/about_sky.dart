// Copyright 2026, compose-miuix-ui contributors
// SPDX-License-Identifier: Apache-2.0
// 由 BgEffectPainter.kt 和 BgEffectBackground.kt 改编，背景与字标共用时钟。
// 来源及许可见 assets/licenses/miuix.txt。
part of 'about_header.dart';

/// 桌面横幅和全屏页头共用同一套光色与时钟。
class _SkyField extends CustomPainter {
  _SkyField({
    required this.shader,
    required this.seconds,
    required this.theme,
    required this.palette,
  }) : super(repaint: seconds);

  final ui.FragmentShader? shader;
  final ValueNotifier<double> seconds;
  final FluxThemeData theme;
  final AboutSkyPalette palette;

  static const _anchors = [
    Offset(.8, .2),
    Offset(.8, .9),
    Offset(.2, .9),
    Offset(.2, .2),
  ];

  // 主色、暖色、主色、冷色。位置独立运动，换色时不会回到起点。
  List<Color> _stage(int index) => switch (index % 4) {
    1 => palette.warm,
    3 => palette.cool,
    _ => palette.main,
  };

  // 阻尼比 0.9、刚度 35。只在两组颜色交接时计算。
  static double _blend(double elapsed) {
    if (elapsed <= 0) return 0;
    const damping = 5.32447;
    const frequency = 2.57876;
    final angle = frequency * elapsed;
    return (1 -
            math.exp(-damping * elapsed) *
                (math.cos(angle) + damping / frequency * math.sin(angle)))
        .clamp(0.0, 1.0);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final sky = Offset.zero & size;
    final effect = shader;
    if (effect == null) {
      // 着色器加载期间或不可用时，保持全屏渐变。
      canvas.drawRect(
        sky,
        Paint()
          ..shader = ui.Gradient.linear(
            sky.topLeft,
            sky.bottomRight,
            [palette.main[2], palette.main[1], palette.main[0]],
            const [0, .52, 1],
          ),
      );
      return;
    }

    final t = seconds.value;
    final dark = theme.brightness == Brightness.dark;
    final hold = dark ? 4.0 : 2.5;
    final period = hold + 1.4;
    final stage = t ~/ period;
    final fraction = _blend(t % period - hold);
    final from = _stage(stage);
    final to = _stage(stage + 1);
    // 冷色阶段稍微降低亮度，避免绿色盖过其余色相。
    final cool = switch (stage % 4) {
      2 => fraction,
      3 => 1 - fraction,
      _ => 0.0,
    };
    effect
      ..setFloat(0, sky.width)
      ..setFloat(1, sky.height)
      ..setFloat(2, t)
      ..setFloat(3, dark ? 0 : 1)
      ..setFloat(4, .26 * math.sin(.76 * t + .38))
      ..setFloat(5, .64 - .25 * cool);

    var index = 6;
    void writeColor(Color color) {
      effect
        ..setFloat(index++, color.r)
        ..setFloat(index++, color.g)
        ..setFloat(index++, color.b);
    }

    void writePoint(Offset anchor, double phase, double span) {
      final x = anchor.dx + math.sin(phase + anchor.dy) * span;
      effect
        ..setFloat(index++, x)
        ..setFloat(index++, anchor.dy + math.cos(phase + x) * span);
    }

    writeColor(palette.base);
    writeColor(palette.highlight);
    writePoint(const Offset(.44, .93), t * .78, .31);
    final span = (dark ? .36 : .23) * (sky.width > sky.height ? .7 : 1);
    for (var i = 0; i < _anchors.length; i++) {
      writePoint(_anchors[i], t * .86 + .75, span);
      writeColor(
        fraction == 0 ? from[i] : Color.lerp(from[i], to[i], fraction)!,
      );
    }
    canvas.drawRect(sky, Paint()..shader = effect);
  }

  @override
  bool shouldRepaint(_SkyField old) =>
      old.palette != palette || old.theme != theme || old.shader != shader;
}

/// 全屏背景始终随视口铺开，字标与背景采样相同的画面。关掉特效时字标使用主题文字色。
class _SkyPainter extends CustomPainter {
  _SkyPainter({
    required this.field,
    required this.word,
    required this.scroll,
    required this.extent,
    required this.logoY,
    required this.compact,
    required this.blur,
  }) : super(repaint: Listenable.merge([field, scroll]));

  final _SkyField field;
  final TextPainter word;
  final ScrollController scroll;
  final double extent;
  final double logoY;
  double get wordY => logoY + 89;
  final bool compact;
  final bool blur;

  @override
  void paint(Canvas canvas, Size size) {
    final theme = field.theme;
    final shader = field.shader;
    final progress = AboutHeader.collapse(scroll, extent);
    final base = theme.colors.page;
    final sky = Offset.zero & size;
    final dark = theme.brightness == Brightness.dark;
    final center = size.width / 2;
    canvas.save();
    canvas.clipRect(sky);
    field.paint(canvas, size);
    canvas.restore();
    final opacity = 1 - const Interval(.20, .35).transform(progress);
    if (opacity == 0) return;
    final scale =
        (.95 + .05 * opacity) *
        math.min(
          1.0,
          (size.width - 16).clamp(1.0, double.infinity) / word.width,
        );
    final offset = Offset(
      center - word.width * scale / 2,
      wordY - word.height * scale / 2 - (compact ? progress * extent : 0),
    );
    void drawWord() {
      canvas.save();
      canvas.translate(offset.dx, offset.dy);
      canvas.scale(scale);
      word.paint(canvas, Offset.zero);
      canvas.restore();
    }

    final region = (offset & (word.size * scale)).inflate(16);
    if (opacity < 1) {
      canvas.saveLayer(
        region,
        Paint()..color = base.withValues(alpha: opacity),
      );
    }
    if (blur && shader != null) {
      canvas.save();
      canvas.clipRect(region);
      canvas.saveLayer(region, Paint());
      drawWord();
      // 提亮暗底、压暗亮底，让原有的色差留在清晰的笔画中。
      final gain = dark ? 1.32 : 1.25;
      final lift = dark ? 123.0 : -222.0;
      canvas.saveLayer(
        region,
        Paint()
          ..blendMode = BlendMode.srcIn
          ..imageFilter = ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10)
          ..colorFilter = ColorFilter.matrix([
            gain,
            0,
            0,
            0,
            lift,
            0,
            gain,
            0,
            0,
            lift,
            0,
            0,
            gain,
            0,
            lift,
            0,
            0,
            0,
            1,
            0,
          ]),
      );
      canvas.drawRect(sky, Paint()..shader = shader);

      canvas.restore();
      canvas.restore();
      canvas.restore();
    } else {
      drawWord();
    }
    if (opacity < 1) canvas.restore();
  }

  @override
  bool shouldRepaint(_SkyPainter old) =>
      field.shouldRepaint(old.field) ||
      old.logoY != logoY ||
      old.extent != extent ||
      old.compact != compact ||
      old.scroll != scroll ||
      old.blur != blur;
}
