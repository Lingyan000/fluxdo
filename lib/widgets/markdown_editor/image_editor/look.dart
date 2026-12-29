import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter/foundation.dart';

enum PhotoFilter {
  none,
  mono,
  warm,
  cool,
  vivid,
  muted,
  sepia,
  cinema,
  negative,
}

enum PhotoTune {
  brightness,
  contrast,
  saturation,
  exposure,
  hue,
  temperature,
  fade,
}

/// 所有调色操作都是仿射变换，合成一份矩阵交给引擎。拖动滑杆时不在 Dart 遍历像素。
@immutable
class PhotoLook {
  const PhotoLook({
    this.tuning = const {},
    this.filter = PhotoFilter.none,
    this.strength = 1,
    this.blur = 0,
  });

  final Map<PhotoTune, double> tuning;
  final PhotoFilter filter;
  final double strength;
  final double blur;

  PhotoLook adjust(PhotoTune key, double amount) {
    final next = {...tuning};
    if (amount == 0) {
      next.remove(key);
    } else {
      next[key] = amount;
    }
    return copyWith(tuning: Map.unmodifiable(next));
  }

  PhotoLook copyWith({
    Map<PhotoTune, double>? tuning,
    PhotoFilter? filter,
    double? strength,
    double? blur,
  }) => PhotoLook(
    tuning: tuning ?? this.tuning,
    filter: filter ?? this.filter,
    strength: strength ?? this.strength,
    blur: blur ?? this.blur,
  );

  @override
  bool operator ==(Object other) =>
      other is PhotoLook &&
      mapEquals(other.tuning, tuning) &&
      other.filter == filter &&
      other.strength == strength &&
      other.blur == blur;

  @override
  int get hashCode => Object.hash(
    Object.hashAllUnordered(
      tuning.entries.map((e) => Object.hash(e.key, e.value)),
    ),
    filter,
    strength,
    blur,
  );

  ColorFilter? buildFilter() {
    if (tuning.isEmpty && (filter == PhotoFilter.none || strength == 0)) {
      return null;
    }
    final exposure = math
        .pow(2.0, (tuning[PhotoTune.exposure] ?? 0) * 2)
        .toDouble();
    final brightness = (tuning[PhotoTune.brightness] ?? 0) * .5;
    final contrast = 1 + (tuning[PhotoTune.contrast] ?? 0);
    final saturation = 1 + (tuning[PhotoTune.saturation] ?? 0);
    final temperature = (tuning[PhotoTune.temperature] ?? 0) * .18;
    final hue = (tuning[PhotoTune.hue] ?? 0) * math.pi;
    final fade = (tuning[PhotoTune.fade] ?? 0) * .55;
    final c = math.cos(hue), s = math.sin(hue) / math.sqrt(3);

    _Rgb sample(double r, double g, double b) {
      final mean = (r + g + b) / 3;
      final red = mean + (r - mean) * c + (b - g) * s;
      final green = mean + (g - mean) * c + (r - b) * s;
      final blue = mean + (b - mean) * c + (g - r) * s;
      final grey = .2126 * red + .7152 * green + .0722 * blue;
      double channel(double value, double shift) {
        final light = (value * saturation + grey * (1 - saturation)) * exposure;
        return ((light - .5) * contrast + .5 + brightness + shift) *
                (1 - fade) +
            .75 * fade;
      }

      final original = _Rgb(
        channel(red, temperature),
        channel(green, 0),
        channel(blue, -temperature),
      );
      return original.mix(original.withFilter(filter), strength);
    }

    final zero = sample(0, 0, 0),
        x = sample(1, 0, 0),
        y = sample(0, 1, 0),
        z = sample(0, 0, 1);
    return ColorFilter.matrix(<double>[
      x.r - zero.r,
      y.r - zero.r,
      z.r - zero.r,
      0,
      zero.r * 255,
      x.g - zero.g,
      y.g - zero.g,
      z.g - zero.g,
      0,
      zero.g * 255,
      x.b - zero.b,
      y.b - zero.b,
      z.b - zero.b,
      0,
      zero.b * 255,
      0,
      0,
      0,
      1,
      0,
    ]);
  }
}

class _Rgb {
  const _Rgb(this.r, this.g, this.b);
  final double r, g, b;
  double get luminance => .2126 * r + .7152 * g + .0722 * b;

  _Rgb mix(_Rgb other, double t) =>
      _Rgb(r + (other.r - r) * t, g + (other.g - g) * t, b + (other.b - b) * t);

  _Rgb withFilter(PhotoFilter effect) => switch (effect) {
    PhotoFilter.none => this,
    PhotoFilter.mono => _Rgb(luminance, luminance, luminance),
    PhotoFilter.warm => _Rgb(1.08 * r + .035, 1.02 * g, .89 * b),
    PhotoFilter.cool => _Rgb(.9 * r, 1.02 * g, 1.08 * b + .035),
    PhotoFilter.vivid => _Rgb(
      1.4 * r - .32 * luminance - .04,
      1.4 * g - .32 * luminance - .04,
      1.4 * b - .32 * luminance - .04,
    ),
    PhotoFilter.muted => _Rgb(
      .68 * r + .16 * luminance + .11,
      .68 * g + .16 * luminance + .1,
      .68 * b + .16 * luminance + .1,
    ),
    PhotoFilter.sepia => _Rgb(
      .393 * r + .769 * g + .189 * b,
      .349 * r + .686 * g + .168 * b,
      .272 * r + .534 * g + .131 * b,
    ),
    PhotoFilter.cinema => _Rgb(1.24 * r - .13, 1.05 * g + .01, .94 * b + .085),
    PhotoFilter.negative => _Rgb(1 - r, 1 - g, 1 - b),
  };
}
