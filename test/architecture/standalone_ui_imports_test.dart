import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

const _retired = {'material_ui', 'cupertino_ui', 'm3e_ui'};
const _localizations =
    'package:flutter_localizations/flutter_localizations.dart';

Iterable<String> _violations(String source, {required bool labels}) sync* {
  if (!source.contains('package:')) return;
  final parsed = parseString(content: source, throwIfDiagnostics: false);
  for (final directive
      in parsed.unit.directives.whereType<NamespaceDirective>()) {
    for (final literal in [
      directive.uri,
      for (final option in directive.configurations) option.uri,
    ]) {
      final uri = Uri.tryParse(literal.stringValue ?? '');
      if (uri == null || !uri.isScheme('package') || uri.pathSegments.isEmpty) {
        continue;
      }
      if (uri.pathSegments.first == 'flutter_localizations') {
        if (labels &&
            directive is ImportDirective &&
            uri.toString() == _localizations) {
          if (directive.combinators case [
            ShowCombinator(
              shownNames: [
                SimpleIdentifier(name: 'GlobalWidgetsLocalizations'),
              ],
            ),
          ]) {
            continue;
          }
        }
      } else if (!_retired.contains(uri.pathSegments.first) &&
          !RegExp(r'^flutter/(?:src/)?(?:material|cupertino)(?:\.dart|/)')
              .hasMatch(uri.path)) {
        continue;
      }
      yield '${parsed.lineInfo.getLocation(literal.offset).lineNumber} → $uri';
    }
  }
}

void main() {
  test('工作区的依赖解析结果不再引入已移除的 UI 包', () {
    final lock = loadYaml(File('pubspec.lock').readAsStringSync());
    final graph = jsonDecode(
      File('.dart_tool/package_graph.json').readAsStringSync(),
    );
    final packages = <String>{
      ...(lock['packages'] as Map).keys.cast<String>(),
      for (final package in graph['packages']) package['name'] as String,
    };
    expect(
      packages.intersection(_retired),
      isEmpty,
      reason: '检查间接依赖和本地补丁并同步锁文件。',
    );
  });

  test('检查条件分支、导出和私有入口，忽略注释与字符串', () {
    const code = """
// import 'package:flutter/material.dart';
import 'package:flutter/widgets.dart' if (dart.library.io) 'package:flutter/src/cupertino/button.dart';
export 'package:material_ui/material_ui.dart' hide Theme;
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_localizations/flutter_localizations.dart' show GlobalMaterialLocalizations;
import 'package:flutter_localizations/flutter_localizations.dart' show GlobalWidgetsLocalizations;
const note = 'package:cupertino_ui/cupertino_ui.dart';
""";
    expect(_violations(code, labels: true), hasLength(4));
    expect(_violations(code, labels: false), hasLength(5));
  });

  test('组件、应用和测试统一使用 Widgets 与自研 UI 入口', () {
    final violations = <String>[];
    final workspace = loadYaml(File('pubspec.yaml').readAsStringSync());
    final roots = [
      for (final root in [
        '.',
        ...(workspace['workspace'] as List).cast<String>(),
      ])
        for (final name in ['lib', 'test', 'tool', 'example/lib'])
          Directory('$root/$name'),
    ];
    for (final root in roots) {
      if (!root.existsSync()) continue;
      for (final file
          in root
              .listSync(recursive: true, followLinks: false)
              .whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        final source = file.readAsStringSync();
        if (!source.contains('flutter_localizations') &&
            !source.contains('flutter/src/') &&
            !source.contains('flutter/material') &&
            !source.contains('flutter/cupertino') &&
            !_retired.any(source.contains)) {
          continue;
        }
        final path = file.path.replaceAll('\\', '/');
        final labels =
            path == 'packages/common_ui/lib/src/control_localizations.dart';
        for (final issue in _violations(source, labels: labels)) {
          violations.add('$path:$issue');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '共享组件使用 flux_ui，系统本地化委托和通用操作名通过 ControlLocalizations 提供。',
    );
  });
}
