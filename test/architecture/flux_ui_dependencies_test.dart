import 'dart:convert';
import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:yaml/yaml.dart';

const _foundations = ['flux_ui', 'app_icons'];
const _forbidden = {'material_ui', 'cupertino_ui', 'fluxdo', 'common_ui'};

Iterable<String> _forbiddenImports(File file, Directory lib) sync* {
  final parsed = parseString(content: file.readAsStringSync());
  for (final directive
      in parsed.unit.directives.whereType<NamespaceDirective>()) {
    for (final literal in [
      directive.uri,
      for (final option in directive.configurations) option.uri,
    ]) {
      final uri = Uri.parse(literal.stringValue!);
      if (uri.isScheme('package')) {
        // 普通的旧入口由 standalone_ui_imports_test 检查，这里补齐条件分支。
        final legacyBranch =
            literal != directive.uri &&
            (uri.path == 'flutter/material.dart' ||
                uri.path == 'flutter/cupertino.dart');
        if (!_forbidden.contains(uri.pathSegments.first) &&
            !legacyBranch &&
            !uri.path.startsWith('flutter/src/material/') &&
            !uri.path.startsWith('flutter/src/cupertino/')) {
          continue;
        }
      } else if (uri.isScheme('dart') ||
          file.absolute.uri
              .resolveUri(uri)
              .toString()
              .startsWith(lib.absolute.uri.toString())) {
        continue;
      }
      final line = parsed.lineInfo.getLocation(literal.offset).lineNumber;
      yield '${file.path}:$line → $uri';
    }
  }
}

void main() {
  test('基础组件和图标的运行时依赖不经过宿主或上层 UI 包', () {
    final graph = jsonDecode(
      File('.dart_tool/package_graph.json').readAsStringSync(),
    );
    final dependencies = {
      for (final package in graph['packages'] as List)
        package['name'] as String: (package['dependencies'] as List)
            .cast<String>(),
    };
    expect(
      dependencies['flux_ui'],
      ['flutter'],
      reason: '基础组件只依赖 Flutter。第三方 UI 和宿主主题的适配留在使用方。',
    );
    final violations = <String>[];
    for (final name in _foundations) {
      final spec = loadYaml(
        File('packages/$name/pubspec.yaml').readAsStringSync(),
      );
      final declared = (spec['dependencies'] as Map? ?? const {}).keys
          .cast<String>();
      expect(
        dependencies[name],
        unorderedEquals(declared),
        reason: '$name 的依赖图与声明不一致，请先执行 flutter pub get',
      );

      final visited = <String>{};
      void visit(String package, String path) {
        if (!visited.add(package)) return;
        if (_forbidden.contains(package)) {
          violations.add(path);
          return;
        }
        for (final next in dependencies[package]!) {
          visit(next, '$path → $next');
        }
      }

      visit(name, name);
    }
    expect(violations, isEmpty, reason: '请将上层 UI 的适配留在使用方。');
  });

  test('基础组件和图标的导入、导出不越过依赖边界', () {
    final violations = <String>[];
    for (final name in _foundations) {
      final lib = Directory('packages/$name/lib');
      for (final file
          in lib
              .listSync(recursive: true, followLinks: false)
              .whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        violations.addAll(_forbiddenImports(file, lib));
      }
    }
    expect(violations, isEmpty, reason: '请使用 Flutter 基础能力，包内相对路径应留在 lib 内。');
  });
}
