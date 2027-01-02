import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

final _divider = RegExp(
  r'^(?:\w+\.)?(Divider|VerticalDivider|FluxDivider)(?:\.(\w+))?$',
);
final _neutralColor = RegExp(
  r'\.(?:outlineVariant|outline|border|dividerColor)\b',
);

class _DividerVisitor extends RecursiveAstVisitor<void> {
  final violations = <int>[];
  final customColors = <int>[];

  void _check(String name, ArgumentList args, int offset) {
    final match = _divider.firstMatch(name);
    if (match == null) {
      // 边框也可以用来画区域线。只检查直接用中性主题色画的上下边，
      // 不把整框、引用竖线、图表和数据网格误判为页面分隔线。
      if (name != 'BorderSide' && !name.endsWith('.BorderSide')) return;
      final parent = args.parent?.parent;
      if (parent is! NamedArgument ||
          !const {'top', 'bottom'}.contains(parent.name.lexeme)) {
        return;
      }
      final named = args.arguments.whereType<NamedArgument>();
      // 键帽下缘等加厚的造型边不属于细分隔线。
      for (final arg in named) {
        if (arg.name.lexeme == 'width' &&
            (double.tryParse(arg.argumentExpression.toSource()) ?? 0) > 1) {
          return;
        }
      }
      for (final arg in named) {
        if (arg.name.lexeme == 'color' &&
            _neutralColor.hasMatch(arg.argumentExpression.toSource())) {
          violations.add(offset);
        }
      }
      return;
    }
    final keys = args.arguments.whereType<NamedArgument>().map(
      (a) => a.name.lexeme,
    );
    if (match[1] != 'FluxDivider' ||
        match[2] == null ||
        keys.contains('thickness')) {
      violations.add(offset);
    } else if (keys.contains('color')) {
      customColors.add(offset);
    }
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _check(node.constructorName.toSource(), node.argumentList, node.offset);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    // 省略 const/new 的构造调用在未解析语法树中也可能是方法调用。
    final target = node.target;
    final name = target == null
        ? node.methodName.name
        : '${target.toSource()}.${node.methodName.name}';
    _check(name, node.argumentList, node.offset);
    super.visitMethodInvocation(node);
  }
}

void main() {
  test('区分分隔线、手动边框、注释和示例字符串', () {
    final parsed = parseString(
      content: '''
void build() {
  const Divider();
  ui.VerticalDivider();
  FluxDivider();
  const ui.FluxDivider.vertical(thickness: 1);
  Border(top: BorderSide(color: theme.colorScheme.outline.withValues(alpha: .5)));
  FluxDivider.list(color: special);
  ui.FluxDivider.listSideOf(context, color: special);
  const FluxDivider.list(indent: 64);
  const FluxDivider.group();
  const FluxDivider.region(axis: Axis.vertical);
  Border(bottom: FluxDivider.regionSideOf(context));
  Border.all(color: theme.colors.border);
  Border(left: BorderSide(color: theme.colors.outline, width: 3));
  // Divider()
  Border(bottom: BorderSide(color: theme.colors.outline, width: 1.7));
  final example = 'FluxDivider()';
}
''',
    );
    final visitor = _DividerVisitor();
    parsed.unit.accept(visitor);
    int line(int offset) => parsed.lineInfo.getLocation(offset).lineNumber;
    expect(visitor.violations.map(line), [2, 3, 4, 5, 6]);
    expect(visitor.customColors.map(line), [7, 8]);
  });

  test('应用分隔线统一入口、线宽和主题色，特殊前景配色只减不增', () {
    const baseline = {
      'lib/pages/chat/channel/_message_rows.dart': 4, // 日期和未读标记
      'lib/modules/mini_apps/mini_app_runner_chrome.dart': 1, // 跟随小程序前景
      'lib/widgets/share/share_image_widget.dart': 1, // 导出图片独立配色
    };
    final customColors = <String, int>{};
    final violations = <String>[];
    for (final root in [
      'lib',
      'packages/ai_model_manager/lib',
      'packages/common_ui/lib',
    ]) {
      for (final file in Directory(
        root,
      ).listSync(recursive: true, followLinks: false).whereType<File>()) {
        final path = file.path.replaceAll(r'\', '/');
        if (!path.endsWith('.dart') || path.endsWith('.g.dart')) continue;
        final source = file.readAsStringSync();
        if (!source.contains('Divider') && !source.contains('BorderSide')) {
          continue;
        }
        final parsed = parseString(content: source, throwIfDiagnostics: false);
        final visitor = _DividerVisitor();
        parsed.unit.accept(visitor);
        for (final offset in visitor.violations) {
          violations.add(
            '$path:${parsed.lineInfo.getLocation(offset).lineNumber}',
          );
        }
        if (visitor.customColors.isNotEmpty) {
          customColors[path] = visitor.customColors.length;
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '使用 FluxDivider.list / group / region 或对应的 SideOf 方法。',
    );
    expect(customColors, baseline, reason: '中性分隔线由主题提供颜色，移除特殊用法时同步下调基线。');
  });
}
