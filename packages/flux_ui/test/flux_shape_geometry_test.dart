import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_new_shapes/material_new_shapes.dart';

/// 在 packages/flux_ui 执行 flutter test test/flux_shape_geometry_test.dart
/// --dart-define=UPDATE_SHAPE_GEOMETRY=true 可更新。运行时不进行轮廓配对。
void main() {
  test('每个预设从圆形到目标的曲线都与几何源一致', () {
    final shapes = {
      'circle': MaterialShapes.circle,
      'square': MaterialShapes.square,
      'slanted': MaterialShapes.slanted,
      'arch': MaterialShapes.arch,
      'semiCircle': MaterialShapes.semiCircle,
      'oval': MaterialShapes.oval,
      'pill': MaterialShapes.pill,
      'triangle': MaterialShapes.triangle,
      'arrow': MaterialShapes.arrow,
      'fan': MaterialShapes.fan,
      'diamond': MaterialShapes.diamond,
      'clamShell': MaterialShapes.clamShell,
      'pentagon': MaterialShapes.pentagon,
      'gem': MaterialShapes.gem,
      'sunny': MaterialShapes.sunny,
      'verySunny': MaterialShapes.verySunny,
      'cookie4Sided': MaterialShapes.cookie4Sided,
      'cookie6Sided': MaterialShapes.cookie6Sided,
      'cookie7Sided': MaterialShapes.cookie7Sided,
      'cookie9Sided': MaterialShapes.cookie9Sided,
      'cookie12Sided': MaterialShapes.cookie12Sided,
      'clover4Leaf': MaterialShapes.clover4Leaf,
      'clover8Leaf': MaterialShapes.clover8Leaf,
      'burst': MaterialShapes.burst,
      'softBurst': MaterialShapes.softBurst,
      'boom': MaterialShapes.boom,
      'softBoom': MaterialShapes.softBoom,
      'flower': MaterialShapes.flower,
      'puffy': MaterialShapes.puffy,
      'puffyDiamond': MaterialShapes.puffyDiamond,
      'ghostish': MaterialShapes.ghostish,
      'pixelCircle': MaterialShapes.pixelCircle,
      'pixelTriangle': MaterialShapes.pixelTriangle,
      'bun': MaterialShapes.bun,
      'heart': MaterialShapes.heart,
    };
    expect(shapes.values, unorderedEquals(MaterialShapes.all));
    final output = StringBuffer()
      ..writeln('// 此文件由 test/flux_shape_geometry_test.dart 生成。')
      ..writeln(
        '// 轮廓数据来自 material_new_shapes，许可见 assets/licenses/material_new_shapes.txt。',
      )
      ..writeln("part of 'flux_shape.dart';")
      ..writeln()
      ..writeln('// dart format off')
      ..writeln('const _units = 10000;');
    for (final entry in shapes.entries) {
      final morph = Morph(MaterialShapes.circle, entry.value);
      output.writeln('const _${entry.key} = _Contour(');
      for (final progress in [0.0, 1.0]) {
        final segments = morph.asCubics(progress);
        // 坐标按万分之一存储，避免两套完整双精度数组。
        int q(double value) => (value * 10000).round();
        output.writeln(
          '  [${q(segments.first.anchor0X)}, ${q(segments.first.anchor0Y)},',
        );
        for (final c in segments) {
          output.writeln(
            '    ${q(c.control0X)}, ${q(c.control0Y)}, ${q(c.control1X)}, ${q(c.control1Y)}, ${q(c.anchor1X)}, ${q(c.anchor1Y)},',
          );
        }
        output.writeln('  ],');
      }
      output.writeln(');');
    }

    final file = File('lib/src/flux_shape_geometry.g.dart');
    if (const bool.fromEnvironment('UPDATE_SHAPE_GEOMETRY')) {
      file.writeAsStringSync(output.toString());
    }
    expect(file.readAsStringSync().replaceAll('\r\n', '\n'), output.toString());
  });
}
