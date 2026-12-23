import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

const _webViewConstructors = {'InAppWebView', 'HeadlessInAppWebView'};
const _enabledSettingGetters = {'visible', 'headless', 'headlessCf'};

void main() {
  test('WebViewSettings 公共预设必须启用 useOnRenderProcessGone', () {
    final file = File('lib/services/webview_settings.dart');
    final parsed = parseString(
      content: file.readAsStringSync(),
      throwIfDiagnostics: false,
    );
    final found = <String, bool>{};
    parsed.unit.visitChildren(
      _WebViewSettingsVisitor((name, enabled) => found[name] = enabled),
    );
    for (final getter in _enabledSettingGetters) {
      expect(
        found[getter],
        isTrue,
        reason:
            'WebViewSettings.$getter 必须设置 useOnRenderProcessGone: true，'
            '否则 Android 渲染进程退出会连带终止应用。',
      );
    }
  });

  test('lib/ 下每处 InAppWebView / HeadlessInAppWebView 都必须处理渲染进程退出', () {
    final violations = <String>[];
    var totalCreations = 0;

    for (final file
        in Directory('lib').listSync(recursive: true).whereType<File>()) {
      if (!file.path.endsWith('.dart') || file.path.endsWith('.g.dart')) {
        continue;
      }
      final source = file.readAsStringSync();
      if (!source.contains('InAppWebView')) continue;

      final parsed = parseString(content: source, throwIfDiagnostics: false);
      final visitor = _WebViewCreationVisitor(file.path, parsed.lineInfo);
      parsed.unit.visitChildren(visitor);
      totalCreations += visitor.creations;
      violations.addAll(visitor.violations);
    }

    expect(totalCreations, greaterThan(0));
    expect(
      violations,
      isEmpty,
      reason:
          'Android 上每个 InAppWebView / HeadlessInAppWebView 必须同时开启 '
          'useOnRenderProcessGone（通过 WebViewSettings.visible/headless/'
          'headlessCf、WebViewRenderGone.enable 或显式设置）并提供 '
          'onRenderProcessGone 回调，否则渲染进程崩溃时系统会连带终止整个 App。',
    );
  });

  test('守卫能拦截遗漏 onRenderProcessGone 或 useOnRenderProcessGone 的新建 WebView', () {
    final parsed = parseString(
      content: '''
void bad() {
  InAppWebView(initialSettings: WebViewSettings.visible);
  HeadlessInAppWebView(
    initialSettings: InAppWebViewSettings(javaScriptEnabled: true),
    onRenderProcessGone: (_, _) {},
  );
}
void good() {
  InAppWebView(
    initialSettings: WebViewSettings.visible,
    onRenderProcessGone: (_, _) {},
  );
  HeadlessInAppWebView(
    initialSettings: WebViewRenderGone.enable(InAppWebViewSettings()),
    onRenderProcessGone: (_, _) {},
  );
}
''',
      throwIfDiagnostics: false,
    );
    final visitor = _WebViewCreationVisitor('sample.dart', parsed.lineInfo);
    parsed.unit.visitChildren(visitor);
    expect(visitor.creations, 4);
    expect(visitor.violations, [
      'sample.dart:2 InAppWebView 缺少 onRenderProcessGone 回调',
      'sample.dart:3 HeadlessInAppWebView 的 initialSettings 未开启 useOnRenderProcessGone',
    ]);
  });
}

class _WebViewSettingsVisitor extends RecursiveAstVisitor<void> {
  _WebViewSettingsVisitor(this.onGetter);

  final void Function(String name, bool enabled) onGetter;

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (node.isGetter && _enabledSettingGetters.contains(node.name.lexeme)) {
      onGetter(node.name.lexeme, _enablesRenderProcessGone(node.body));
    }
    super.visitMethodDeclaration(node);
  }
}

class _WebViewCreationVisitor extends RecursiveAstVisitor<void> {
  _WebViewCreationVisitor(this.path, this.lineInfo);

  final String path;
  final dynamic lineInfo;
  final List<String> violations = [];
  int creations = 0;

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    final name = node.constructorName.type.name.lexeme;
    if (_webViewConstructors.contains(name)) {
      _checkCreation(name, node.argumentList, node);
    }
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final name = node.methodName.name;
    if (node.target == null && _webViewConstructors.contains(name)) {
      _checkCreation(name, node.argumentList, node);
    }
    super.visitMethodInvocation(node);
  }

  void _checkCreation(String name, ArgumentList args, AstNode node) {
    creations++;
    final line = lineInfo.getLocation(node.offset).lineNumber;
    NamedArgument? onRenderGone;
    NamedArgument? initialSettings;

    for (final arg in args.arguments) {
      if (arg is! NamedArgument) continue;
      final label = arg.name.lexeme;
      if (label == 'onRenderProcessGone') onRenderGone = arg;
      if (label == 'initialSettings') initialSettings = arg;
    }

    if (onRenderGone == null || onRenderGone.argumentExpression is NullLiteral) {
      violations.add('$path:$line $name 缺少 onRenderProcessGone 回调');
    }

    if (initialSettings == null ||
        !_settingsEnablesRenderProcessGone(
          initialSettings.argumentExpression,
          node,
        )) {
      violations.add(
        '$path:$line $name 的 initialSettings 未开启 useOnRenderProcessGone',
      );
    }
  }

  bool _settingsEnablesRenderProcessGone(Expression expr, AstNode origin) {
    if (_enablesRenderProcessGone(expr)) return true;

    // 局部变量（如 `final settings = WebViewSettings.visible.. ...;`）
    if (expr is SimpleIdentifier) {
      final varName = expr.name;
      final scope = origin.thisOrAncestorOfType<FunctionBody>();
      if (scope != null) {
        final finder = _LocalVariableFinder(varName);
        scope.visitChildren(finder);
        for (final init in finder.initializers) {
          if (_enablesRenderProcessGone(init)) return true;
        }
      }
    }

    // 类内辅助方法（如 `_buildSettings(attrs)`）
    if (expr is MethodInvocation && expr.target == null) {
      final methodName = expr.methodName.name;
      final clazz = origin.thisOrAncestorOfType<ClassDeclaration>();
      if (clazz != null) {
        final finder = _MethodBodyFinder(methodName);
        clazz.visitChildren(finder);
        for (final body in finder.bodies) {
          if (_enablesRenderProcessGone(body)) return true;
        }
      }
    }

    return false;
  }
}

bool _enablesRenderProcessGone(AstNode node) {
  final checker = _RenderGoneSettingsChecker();
  node.accept(checker);
  return checker.enabled;
}

class _RenderGoneSettingsChecker extends RecursiveAstVisitor<void> {
  bool enabled = false;

  @override
  void visitNamedArgument(NamedArgument node) {
    if (node.name.lexeme == 'useOnRenderProcessGone' &&
        node.argumentExpression is BooleanLiteral &&
        (node.argumentExpression as BooleanLiteral).value) {
      enabled = true;
    }
    super.visitNamedArgument(node);
  }

  @override
  void visitAssignmentExpression(AssignmentExpression node) {
    final lhs = node.leftHandSide;
    final rhs = node.rightHandSide;
    final isProp =
        (lhs is PropertyAccess &&
            lhs.propertyName.name == 'useOnRenderProcessGone') ||
        (lhs is PrefixedIdentifier &&
            lhs.identifier.name == 'useOnRenderProcessGone');
    if (isProp && rhs is BooleanLiteral && rhs.value) {
      enabled = true;
    }
    super.visitAssignmentExpression(node);
  }

  @override
  void visitPrefixedIdentifier(PrefixedIdentifier node) {
    if (node.prefix.name == 'WebViewSettings' &&
        _enabledSettingGetters.contains(node.identifier.name)) {
      enabled = true;
    }
    super.visitPrefixedIdentifier(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    final target = node.target;
    if (target is SimpleIdentifier &&
        target.name == 'WebViewRenderGone' &&
        node.methodName.name == 'enable') {
      enabled = true;
    }
    super.visitMethodInvocation(node);
  }
}

class _LocalVariableFinder extends RecursiveAstVisitor<void> {
  _LocalVariableFinder(this.name);

  final String name;
  final List<Expression> initializers = [];

  @override
  void visitVariableDeclaration(VariableDeclaration node) {
    if (node.name.lexeme == name && node.initializer != null) {
      initializers.add(node.initializer!);
    }
    super.visitVariableDeclaration(node);
  }
}

class _MethodBodyFinder extends RecursiveAstVisitor<void> {
  _MethodBodyFinder(this.name);

  final String name;
  final List<FunctionBody> bodies = [];

  @override
  void visitMethodDeclaration(MethodDeclaration node) {
    if (node.name.lexeme == name) {
      bodies.add(node.body);
    }
    super.visitMethodDeclaration(node);
  }
}
