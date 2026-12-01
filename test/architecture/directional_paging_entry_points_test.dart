import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:analyzer/dart/ast/visitor.dart';
import 'package:flutter_test/flutter_test.dart';

final _rawPager = RegExp(r'^(?:\w+\.)?(PageView|TabBarView)(?:\.\w+)?$');
final _verticalAxis = RegExp(r'^(?:\w+\.)?Axis\.vertical$');
final _disabledPhysics = RegExp(
  r'^(?:(?:const|new)\s+)?(?:\w+\.)?NeverScrollableScrollPhysics\(',
);
final _directionalBehavior = RegExp(
  r'^(?:(?:const|new)\s+)?(?:\w+\.)?DirectionalPageScrollBehavior\(',
);

class _PagingVisitor extends RecursiveAstVisitor<void> {
  final entries = <(String, int)>[];

  void _check(String name, ArgumentList arguments, int offset) {
    final pager = _rawPager.firstMatch(name)?[1];
    if (pager == null) return;
    final named = {
      for (final argument in arguments.arguments.whereType<NamedArgument>())
        argument.name.lexeme: argument.argumentExpression.toSource(),
    };
    if (_disabledPhysics.hasMatch(named['physics'] ?? '')) return;
    if (pager == 'PageView' &&
        (_verticalAxis.hasMatch(named['scrollDirection'] ?? '') ||
            _directionalBehavior.hasMatch(named['scrollBehavior'] ?? ''))) {
      return;
    }
    entries.add((pager, offset));
  }

  @override
  void visitInstanceCreationExpression(InstanceCreationExpression node) {
    _check(node.constructorName.toSource(), node.argumentList, node.offset);
    super.visitInstanceCreationExpression(node);
  }

  @override
  void visitMethodInvocation(MethodInvocation node) {
    // 未解析的语法树可能把省略 const/new 的构造调用表示为方法调用。
    final target = node.target;
    final name = target == null
        ? node.methodName.name
        : '${target.toSource()}.${node.methodName.name}';
    _check(name, node.argumentList, node.offset);
    super.visitMethodInvocation(node);
  }
}

List<String> _rawHorizontalPaging(String source) {
  final parsed = parseString(content: source, throwIfDiagnostics: false);
  final visitor = _PagingVisitor();
  parsed.unit.accept(visitor);
  return [
    for (final (name, offset) in visitor.entries)
      '${parsed.lineInfo.getLocation(offset).lineNumber} $name',
  ];
}

void main() {
  test('识别普通、具名和带导入前缀的原生横向分页', () {
    expect(
      _rawHorizontalPaging('''
void build() {
  PageView(children: []);
  const TabBarView(children: []);
  ui.PageView.builder(itemBuilder: builder);
  const ui.PageView.custom(childrenDelegate: delegate);
  ui.TabBarView(children: []);
}
'''),
      [
        '2 PageView',
        '3 TabBarView',
        '4 PageView',
        '5 PageView',
        '6 TabBarView',
      ],
    );
  });

  test('注释、字符串、公共入口及显式不参与横拖的分页不报错', () {
    expect(
      _rawHorizontalPaging('''
void build() {
  // PageView(children: []);
  /* TabBarView(children: []); */
  final example = 'PageView.builder(itemBuilder: builder)';
  DirectionalPageView(children: []);
  DirectionalTabBarView(children: []);
  ExtendedImageGesturePageView.builder(itemBuilder: builder);
  PageView(scrollDirection: Axis.vertical, children: []);
  ui.PageView.builder(scrollDirection: ui.Axis.vertical, itemBuilder: builder);
  PageView(physics: const NeverScrollableScrollPhysics(), children: []);
  TabBarView(physics: const ui.NeverScrollableScrollPhysics(), children: []);
  PageView.builder(
    scrollBehavior: DirectionalPageScrollBehavior(delegate: behavior),
    itemBuilder: builder,
  );
}
'''),
      isEmpty,
    );
  });

  test('子组件的纵向或禁用配置不能掩盖外层横向分页', () {
    expect(
      _rawHorizontalPaging('''
void build() {
  PageView(children: [
    PageView(scrollDirection: Axis.vertical, children: []),
    ListView(physics: const NeverScrollableScrollPhysics()),
  ]);
  TabBarView(
    physics: disabled ? const NeverScrollableScrollPhysics() : null,
    children: [],
  );
}
'''),
      ['2 PageView', '6 TabBarView'],
    );
  });

  test('应用与 AI 管理模块的原生横向分页按文件只减不增', () {
    // 存量迁移计数，不是整文件豁免；新增文件默认零处，迁移后下调。
    // 通用分页之外的专用手势由各自组件处理，不机械替换图片查看器等入口。
    const baseline = {
      'lib/modules/cdk/ui/cdk_home_page.dart': 1,
      'lib/modules/metaverse/developer/metaverse_developer_page.dart': 1,
      'lib/pages/bookmarks_page.dart': 1,
      'lib/pages/chat/chat_list_page.dart': 1,
      'lib/pages/metaverse_page.dart': 1,
      'lib/pages/notifications_page.dart': 1,
      'lib/pages/private_messages_page.dart': 1,
      'lib/pages/user_profile_page.dart': 1,
      'lib/widgets/content/discourse_html_content/builders/image_carousel_builder.dart':
          1,
      'lib/widgets/markdown_editor/emoji_sticker_panel.dart': 1,
      'lib/widgets/notification/notification_quick_panel.dart': 1,
      'packages/ai_model_manager/lib/pages/ai_provider_edit_page.dart': 1,
      'packages/ai_model_manager/lib/widgets/icon_emoji_picker.dart': 1,
    };
    // 与路由入口守卫保持相同的应用边界；common_ui 负责框架适配。
    final sources = [
      Directory('lib'),
      Directory('packages/ai_model_manager/lib'),
    ];
    final actual = <String, List<String>>{};
    for (final file
        in sources
            .expand(
              (root) => root.listSync(recursive: true, followLinks: false),
            )
            .whereType<File>()) {
      final path = file.path.replaceAll(r'\', '/');
      if (!path.endsWith('.dart') || path.endsWith('.g.dart')) continue;
      final source = file.readAsStringSync();
      if (!source.contains('PageView') && !source.contains('TabBarView')) {
        continue;
      }
      final entries = _rawHorizontalPaging(source);
      if (entries.isNotEmpty) actual[path] = entries;
    }
    final violations = <String>[];
    for (final path in {...baseline.keys, ...actual.keys}) {
      final entries = actual[path] ?? const <String>[];
      final allowed = baseline[path] ?? 0;
      if (entries.length > allowed) {
        violations.add(
          '$path：${entries.length} 处，基线 $allowed；${entries.join(', ')}',
        );
      } else if (entries.length < allowed) {
        violations.add('$path：已减少到 ${entries.length} 处，请同步下调基线 $allowed');
      }
    }
    expect(
      violations,
      isEmpty,
      reason:
          '页面级横向分页使用 DirectionalPageView / DirectionalTabBarView，'
          '需要新的分页能力时先扩展 common_ui；存量基线只减不增。'
          '\n${violations.join('\n')}',
    );
  });
}
