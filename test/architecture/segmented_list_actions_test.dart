import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

final _surface = RegExp(
  r'\b(FluxListGroup|FluxListItem|FluxListItemSurface)\b',
);

String? _call(AstNode? node) => switch (node) {
  InstanceCreationExpression n => n.constructorName.toSource(),
  MethodInvocation n =>
    n.target == null
        ? n.methodName.name
        : '${n.target!.toSource()}.${n.methodName.name}',
  _ => null,
};

/// 只追踪直接占据整行的操作。经过子列表、复合布局、尾部按钮或弹层时停止。
class _Actions extends RecursiveAstVisitor<void> {
  final offsets = <int>[];

  @override
  void visitArgumentList(ArgumentList node) {
    super.visitArgumentList(node);
    final name = _call(node.parent)?.split('.');
    if (name == null) return;
    final type = name.last == 'adaptive' && name.length > 1
        ? name[name.length - 2]
        : name.last;
    final actions = switch (type) {
      'ListTile' ||
      'FluxPressable' ||
      'FluxActionSurface' ||
      'InkWell' ||
      'InkResponse' ||
      'GestureDetector' => const ['onTap', 'onLongPress', 'onDoubleTap'],
      'SwitchListTile' ||
      'CheckboxListTile' ||
      'RadioListTile' => const ['onChanged'],
      'ExpansionTile' => const <String>[],
      _ => null,
    };
    if (actions == null) return;
    final args = {
      for (final a in node.arguments.whereType<NamedArgument>())
        a.name.lexeme: a.argumentExpression,
    };
    if (actions.isNotEmpty &&
        !actions.any((key) => args[key] != null && args[key] is! NullLiteral)) {
      return;
    }
    for (var p = node.parent?.parent; p != null; p = p.parent) {
      if (p is Statement && p is! ReturnStatement && p is! Block) return;
      if (p is! NamedArgument) continue;
      final owner = _call(p.parent?.parent);
      final slot = p.name.lexeme;
      if (owner?.endsWith('FluxListItemSurface.independent') == true) return;
      if (owner != null && _surface.hasMatch(owner)) {
        if (slot == 'children' || slot == 'child') {
          offsets.add(node.parent!.offset);
        }
        return;
      }
      if (slot != 'child' && slot != 'builder') return;
    }
  }
}

List<int> _unbound(String source) {
  if (!_surface.hasMatch(source)) return [];
  final result = parseString(content: source, throwIfDiagnostics: false);
  final visitor = _Actions();
  result.unit.accept(visitor);
  return [
    for (final offset in visitor.offsets)
      result.lineInfo.getLocation(offset).lineNumber,
  ];
}

void main() {
  test('直接整行操作需要传递状态，包含条件、循环、包装、前缀和命名构造', () {
    expect(
      _unbound('''
Widget build() => FluxListGroup(children: [
  if (show) ListTile(onTap: open),
  for (final row in rows) Padding(child: host.FluxPressable(onTap: row.tap)),
  ...[host.SwitchListTile.adaptive(onChanged: toggle)],
  Builder(builder: (_) => FluxActionSurface(onTap: open, child: label)),
]);
Widget item() => FluxListItem(child: const ListTile(onLongPress: open));
'''),
      [2, 3, 4, 5, 7],
    );
  });

  test('说明、独立操作和已连接的主操作保持各自语义', () {
    expect(
      _unbound('''
Widget build() => FluxListGroup(children: [
  ListTile(title: label, onTap: null, trailing: InkWell(onTap: clear)),
  Row(children: [InkWell(onTap: a), InkWell(onTap: b)]),
  FluxCheckboxRow(onChanged: toggle),
  FluxListAction(onTap: open, child: label),
  FluxListRow(onTap: () => showAppDialog(builder: (_) => ListTile(onTap: open))),
  FluxListItemSurface.independent(child: InkWell(onTap: clear)),
]);
'''),
      isEmpty,
    );
  });

  test('分段列表的直接主操作接入行反馈', () {
    final violations = <String>[];
    final roots = [
      Directory('lib'),
      for (final package in Directory(
        'packages',
      ).listSync().whereType<Directory>())
        if (Directory('${package.path}/lib').existsSync())
          Directory('${package.path}/lib'),
    ];
    for (final root in roots) {
      for (final file
          in root
              .listSync(recursive: true, followLinks: false)
              .whereType<File>()) {
        if (!file.path.endsWith('.dart')) continue;
        for (final line in _unbound(file.readAsStringSync())) {
          violations.add('${file.path}:$line');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '整行使用 FluxListRow 等公共行。自定义布局用 FluxListAction 连接行反馈。',
    );
  });
}
