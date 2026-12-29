import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/widgets.dart' show Matrix4;
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/src/flux_motion.dart';
import 'package:material_new_shapes/material_new_shapes.dart';

/// 只在开发机配对轮廓并求旋转边界，避免新页面第一次显示时计算上百条路径。
/// 在 flux_ui 下执行 flutter test test/flux_spinner_geometry_test.dart
/// --dart-define=UPDATE_SPINNER_GEOMETRY=true 可重新生成数据。
void main() {
  test('形状加载的曲线端点和边界系数与原始几何一致', () {
    final file = File('lib/src/flux_spinner_geometry.g.dart');
    final source = _Geometry.generate();
    if (const bool.fromEnvironment('UPDATE_SPINNER_GEOMETRY')) {
      file.writeAsStringSync(source);
    }
    // 不同平台三角函数的末位精度可以不同，轮廓顺序和采样误差分别检查。
    final actual = file.readAsStringSync().replaceAll('\r\n', '\n');
    final decimal = RegExp(r'-?\d+\.\d+(?:e[+-]?\d+)?');
    expect(actual.replaceAll(decimal, '#'), source.replaceAll(decimal, '#'));
    final target = decimal.allMatches(source).iterator;
    for (final m in decimal.allMatches(actual)) {
      expect(target.moveNext(), isTrue);
      expect(
        double.parse(m[0]!),
        closeTo(double.parse(target.current[0]!), 1e-8),
      );
    }
    expect(target.moveNext(), isFalse);
  });
}

abstract final class _Geometry {
  static String generate() {
    final out = StringBuffer()
      ..writeln('// 此文件由 test/flux_spinner_geometry_test.dart 生成。')
      ..writeln(
        '// 轮廓数据来自 material_new_shapes，许可见 assets/licenses/material_new_shapes.txt。',
      )
      ..writeln("part of 'flux_spinner.dart';")
      ..writeln()
      ..writeln('// dart format off')
      ..writeln('const _tightScale = $scaleFactor;')
      ..writeln('const _standardScale = $standardScaleFactor;')
      ..writeln('const _progressScale = $determinateScaleFactor;');
    void path(Morph morph, double t) {
      final segments = morph.asCubics(t);
      out.writeln('    [');
      out.writeln(
        '      ${segments.first.anchor0X}, ${segments.first.anchor0Y},',
      );
      for (final c in segments) {
        out.writeln(
          '      ${c.control0X}, ${c.control0Y}, ${c.control1X}, ${c.control1Y}, ${c.anchor1X}, ${c.anchor1Y},',
        );
      }
      out.writeln('    ],');
    }

    out.writeln('const _steps = <_Step>[');
    for (final morph in morphs) {
      out.writeln('  _Step(');
      path(morph, 0);
      path(morph, 1);
      out.writeln('  ),');
    }
    out.writeln('];');
    out.writeln('const _progress = _Step(');
    path(determinateMorph, 0);
    path(determinateMorph, 1);
    out.writeln(');');
    return out.toString();
  }

  static final List<RoundedPolygon> _polygons = [
    MaterialShapes.softBurst,
    MaterialShapes.cookie9Sided,
    MaterialShapes.pentagon,
    MaterialShapes.pill,
    MaterialShapes.sunny,
    MaterialShapes.cookie4Sided,
    MaterialShapes.oval,
  ];

  /// 循环 morph 序列(含尾→首闭环),对应 morphSequence(circularSequence=true)。
  static final List<Morph> morphs = [
    for (var i = 0; i < _polygons.length; i++)
      Morph(
        _polygons[i].normalized(),
        _polygons[(i + 1) % _polygons.length].normalized(),
      ),
  ];

  /// 按弹簧过冲峰值取样，求以每帧控制点包围盒中心旋转时的最大半径。
  static final double scaleFactor =
      0.5 / _maxAnimatedRadius(morphs, FluxMotion.spinnerCurve.peakValue);

  /// 分页状态为图形保留固定比例的透明边距。
  static final double standardScaleFactor = _standardScaleFactor();

  static double _standardScaleFactor() {
    var scale = 1.0;
    for (final polygon in _polygons) {
      final bounds = polygon.calculateBounds();
      final maxBounds = polygon.calculateMaxBounds();
      final scaleX = (bounds[2] - bounds[0]) / (maxBounds[2] - maxBounds[0]);
      final scaleY = (bounds[3] - bounds[1]) / (maxBounds[3] - maxBounds[1]);
      scale = math.min(scale, math.max(scaleX, scaleY));
    }
    return scale * (38 / 48);
  }

  /// 先将圆形旋转 18°，使其对齐进度终点。
  static final Morph determinateMorph = Morph(
    MaterialShapes.circle
        .transformed(
          (Matrix4.identity()..rotateZ(math.pi * 2 / 20)).asPointTransformer(),
        )
        .normalized(),
    MaterialShapes.softBurst.normalized(),
  );

  /// 确定态进度不过冲,包络只需覆盖 0..1。
  static final double determinateScaleFactor =
      0.5 / _maxAnimatedRadius([determinateMorph], 1);

  static double _maxAnimatedRadius(List<Morph> morphs, double peak) {
    var worst = 0.0;
    const samples = 48;
    for (final morph in morphs) {
      for (var s = 0; s <= samples; s++) {
        final cubics = morph.asCubics(peak * s / samples);
        // 与 Path.getBounds 口径一致:包围盒含控制点;painter 每帧按该
        // 包围盒中心对齐画布中心后旋转,约束量即各点到该中心的最大距离。
        var minX = double.infinity, minY = double.infinity;
        var maxX = -double.infinity, maxY = -double.infinity;
        for (final c in cubics) {
          minX = math.min(minX, math.min(c.anchor0X, c.control0X));
          minX = math.min(minX, math.min(c.control1X, c.anchor1X));
          maxX = math.max(maxX, math.max(c.anchor0X, c.control0X));
          maxX = math.max(maxX, math.max(c.control1X, c.anchor1X));
          minY = math.min(minY, math.min(c.anchor0Y, c.control0Y));
          minY = math.min(minY, math.min(c.control1Y, c.anchor1Y));
          maxY = math.max(maxY, math.max(c.anchor0Y, c.control0Y));
          maxY = math.max(maxY, math.max(c.control1Y, c.anchor1Y));
        }
        final cx = (minX + maxX) / 2;
        final cy = (minY + maxY) / 2;
        for (final c in cubics) {
          for (final (x, y) in [
            (c.anchor0X, c.anchor0Y),
            (c.control0X, c.control0Y),
            (c.control1X, c.control1Y),
            (c.anchor1X, c.anchor1Y),
          ]) {
            final dx = x - cx;
            final dy = y - cy;
            worst = math.max(worst, math.sqrt(dx * dx + dy * dy));
          }
        }
      }
    }
    return worst;
  }
}
