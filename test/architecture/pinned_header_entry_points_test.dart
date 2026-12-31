import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

final _header = RegExp(
  r'\b(PinnedHeaderSliver|SliverPersistentHeader|SliverResizingHeader)\b',
);

// 未解析的构造调用可能被解析为方法调用。
String? _name(AstNode? node) => switch (node) {
  InstanceCreationExpression n => n.constructorName.toSource().split('.').last,
  MethodInvocation n => n.methodName.name,
  _ => null,
};

Expression? _argument(AstNode? call, String name) {
  final args = switch (call) {
    InstanceCreationExpression n => n.argumentList,
    MethodInvocation n => n.argumentList,
    _ => null,
  };
  if (args == null) return null;
  for (final arg in args.arguments.whereType<NamedArgument>()) {
    if (arg.name.lexeme == name) return arg.argumentExpression;
  }
  return null;
}

// 只看包住这个标题的滚动域。子组件或相邻列表的配置不能作为豁免。
bool _stretchDisabled(AstNode header) {
  for (var p = header.parent; p != null; p = p.parent) {
    if (p is! NamedArgument) continue;
    final owner = p.parent?.parent;
    final name = _name(owner);
    final behavior = switch (name) {
      'ScrollConfiguration' when p.name.lexeme == 'child' => _argument(
        owner,
        'behavior',
      ),
      String s when s.endsWith('ScrollView') => _argument(
        owner,
        'scrollBehavior',
      ),
      _ => null,
    };
    if (behavior != null) {
      return _argument(behavior, 'overscroll')?.toSource() == 'false';
    }
  }
  return false;
}

class _Headers extends RecursiveAstVisitor<void> {
  final offsets = <int>[];

  @override
  void visitArgumentList(ArgumentList node) {
    super.visitArgumentList(node);
    final call = node.parent!;
    switch (_name(call)) {
      case 'PinnedHeaderSliver':
        // 面板用空盒子为 ensureVisible 保留栏高，没有需要隔离的内容。
        final child = _argument(call, 'child');
        if (_name(child) == 'SizedBox' && _argument(child, 'child') == null) {
          return;
        }
      case 'SliverPersistentHeader':
        final pinned = _argument(call, 'pinned');
        if (pinned == null || pinned.toSource() == 'false') return;
      case 'SliverResizingHeader':
        break;
      default:
        return;
    }
    if (!_stretchDisabled(call)) offsets.add(call.offset);
  }
}

List<int> _violations(String source) {
  if (!_header.hasMatch(source)) return [];
  final parsed = parseString(content: source, throwIfDiagnostics: false);
  final visitor = _Headers();
  parsed.unit.accept(visitor);
  return [
    for (final offset in visitor.offsets)
      parsed.lineInfo.getLocation(offset).lineNumber,
  ];
}

void main() {
  test('识别有内容的吸顶栏，忽略纯占位、非吸顶和公共组件', () {
    expect(
      _violations('''
void build() {
  const ui.PinnedHeaderSliver(child: SizedBox(height: 50, child: title));
  ui.SliverPersistentHeader(pinned: flag, delegate: header);
  SliverResizingHeader(child: child);
  PinnedHeaderSliver(child: const ui.SizedBox(height: 48));
  SliverPersistentHeader(delegate: header);
  SliverPersistentHeader(pinned: false, delegate: header);
  FluxPinnedHeader(child: title);
  FluxSliverBar.large(title: title);
}
'''),
      [2, 3, 4],
    );
  });

  test('仅豁免本滚动域已显式关闭拉伸的标题', () {
    expect(
      _violations('''
void build() {
  ScrollConfiguration(
    behavior: ScrollConfiguration.of(context).copyWith(overscroll: false),
    child: ExtendedNestedScrollView(headerSliverBuilder: (_, _) => [
      SliverPersistentHeader(pinned: true, delegate: header),
    ]),
  );
  CustomScrollView(scrollBehavior: behavior.copyWith(overscroll: false),
    slivers: [SliverResizingHeader(child: title)]);
  SliverResizingHeader(child: ScrollConfiguration(
    behavior: behavior.copyWith(overscroll: false), child: title));
  NestedScrollView(headerSliverBuilder: (_, _) => []);
}
'''),
      [10],
    );
  });

  test('应用层的吸顶内容统一走公共组件', () {
    final violations = <String>[];
    for (final root in ['lib', 'packages/ai_model_manager/lib']) {
      for (final file in Directory(
        root,
      ).listSync(recursive: true, followLinks: false).whereType<File>()) {
        if (!file.path.endsWith('.dart') || file.path.endsWith('.g.dart')) {
          continue;
        }
        for (final line in _violations(file.readAsStringSync())) {
          violations.add('${file.path}:$line');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '吸顶内容用 FluxPinnedHeader 或 FluxSliverBar，避免顶栏随正文回弹。',
    );
  });
}
