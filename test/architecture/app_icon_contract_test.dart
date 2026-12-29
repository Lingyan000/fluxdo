import 'dart:io';

import 'package:analyzer/dart/analysis/utilities.dart';
import 'package:analyzer/dart/ast/ast.dart';
import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/settings/search/settings_search_index.dart';
import 'package:fluxdo/settings/settings_model.dart';
import 'package:yaml/yaml.dart';

/// 从工作区声明找出使用界面组件的包，不维护页面或图标名清单。
Iterable<Directory> _uiRoots() sync* {
  yield Directory('lib');
  final workspace = loadYaml(File('pubspec.yaml').readAsStringSync());
  for (final path in workspace['workspace'] as List) {
    final spec = loadYaml(File('$path/pubspec.yaml').readAsStringSync());
    if (spec['name'] == 'app_icons') continue;
    final deps = spec['dependencies'] as Map? ?? const {};
    if (deps.containsKey('app_icons') ||
        deps.containsKey('common_ui') ||
        deps.containsKey('material_symbols_icons')) {
      yield Directory('$path/lib');
    }
  }
}

final _candidate = RegExp(
  r'material_symbols_icons/|app_icons/src/|\b(?:IconData|AppCustomIcon|Icons|Symbols|CupertinoIcons)\b',
);

/// 用语法树的 token 区分字面量、注释和真实引用，也覆盖带导入前缀的写法。
Iterable<(String, int)> _entries(String source) sync* {
  if (!_candidate.hasMatch(source)) return;
  final parsed = parseString(content: source, throwIfDiagnostics: false);
  int line(int offset) => parsed.lineInfo.getLocation(offset).lineNumber;

  for (final directive
      in parsed.unit.directives.whereType<NamespaceDirective>()) {
    final uri = directive.uri.stringValue ?? '';
    if (uri.startsWith('package:material_symbols_icons/') ||
        uri.startsWith('package:app_icons/src/')) {
      yield (uri, line(directive.offset));
    }
  }
  for (var token = parsed.unit.beginToken; !token.isEof; token = token.next!) {
    final name = token.lexeme;
    final next = token.next?.lexeme;
    if ((name == 'IconData' || name == 'AppCustomIcon') && next == '(') {
      yield (name, line(token.offset));
    }
    if ((name == 'Icons' || name == 'Symbols' || name == 'CupertinoIcons') &&
        next == '.') {
      yield (name, line(token.offset));
    }
  }
}

void main() {
  test('识别直接依赖、构造与字体字形，不误报语义图标、类型和示例', () {
    final entries = _entries('''
import 'package:material_symbols_icons/symbols.dart' as ms;
export 'package:app_icons/src/app_icons.dart';
final raw = ms.Symbols.home_rounded;
const other = ui.Icons.close;
final data = ui.IconData(42);
final custom = const AppCustomIcon(builder);
final IconData allowed = AppIcons.info;
final app = AppIcon(AppIcons.bookmark, fill: 1);
final text = 'Icons.send';
// Symbols.close_rounded
/* IconData(42) */
''');
    expect(entries, [
      ('package:material_symbols_icons/symbols.dart', 1),
      ('package:app_icons/src/app_icons.dart', 2),
      ('Symbols', 3),
      ('Icons', 4),
      ('IconData', 5),
      ('AppCustomIcon', 6),
    ]);
  });

  test('界面图标统一由 app_icons 提供', () {
    final violations = <String>[];
    for (final root in _uiRoots()) {
      for (final file
          in root
              .listSync(recursive: true, followLinks: false)
              .whereType<File>()) {
        final path = file.path.replaceAll(r'\', '/');
        if (!path.endsWith('.dart') || path.endsWith('.g.dart')) continue;
        for (final (kind, line) in _entries(file.readAsStringSync())) {
          violations.add('$path:$line $kind');
        }
      }
    }
    expect(
      violations,
      isEmpty,
      reason: '新图标通过 AppIcons 注册和复用。见 docs/icon-guidelines.md',
    );
  });

  testWidgets('设置搜索与话题、编辑器共用操作图标，阅读与偏好分类可区分', (tester) async {
    await tester.pumpWidget(
      TranslationProvider(child: const AppWindow(home: SizedBox.shrink())),
    );
    final index = buildSearchIndex(tester.element(find.byType(Navigator)));
    final nested = index.singleWhere((e) => e.model.id == 'defaultNestedView');
    final spacing = index.singleWhere((e) => e.model.id == 'autoPanguSpacing');
    expect((nested.model as SwitchModel).icon, same(AppIcons.nestedView));
    expect((spacing.model as SwitchModel).icon, same(AppIcons.mixOptimize));
    expect(nested.categoryIcon, same(AppIcons.readingSettings));
    expect(spacing.categoryIcon, same(AppIcons.preferences));
    expect(nested.categoryIcon, isNot(same(spacing.categoryIcon)));
  });

  testWidgets('父级留出更大的点击区域时，自绘图标保持指定尺寸并居中', (tester) async {
    for (final (slot, size) in [(48.0, 20.0), (54.0, 28.0), (16.0, 20.0)]) {
      await tester.pumpWidget(
        Center(
          child: SizedBox.square(
            dimension: slot,
            child: AppIcon(AppIcons.magnifier, size: size),
          ),
        ),
      );
      final icon = find.byType(AppIcon);
      final paint = find.descendant(
        of: icon,
        matching: find.byType(CustomPaint),
      );
      expect(tester.getSize(icon), Size.square(slot));
      expect(tester.getSize(paint), Size.square(size < slot ? size : slot));
      expect(tester.getCenter(paint), tester.getCenter(icon));
    }
  });

  testWidgets('独立图标保留读屏名称，只有方向相关的图标随阅读方向翻转', (tester) async {
    for (final direction in TextDirection.values) {
      await tester.pumpWidget(
        Directionality(
          textDirection: direction,
          child: Row(
            children: [
              AppIcon(AppIcons.back, semanticLabel: '返回'),
              AppIcon(AppIcons.forward, semanticLabel: '前进'),
              AppIcon(AppIcons.useSearchTerm),
            ],
          ),
        ),
      );
      expect(find.bySemanticsLabel('返回'), findsOneWidget);
      expect(find.bySemanticsLabel('前进'), findsOneWidget);
      final paints = find.byType(CustomPaint);
      expect(paints, findsNWidgets(3));
      for (var index = 0; index < 3; index++) {
        final box = tester.renderObject<RenderBox>(paints.at(index));
        final left = box.localToGlobal(Offset.zero);
        final right = box.localToGlobal(Offset(box.size.width, 0));
        expect(left.dx > right.dx, index < 2 && direction == TextDirection.rtl);
      }
    }
  });

  testWidgets('自绘图标在禁用菜单中只叠加一次主题透明度', (tester) async {
    const color = Color(0x80426282);
    for (final brightness in Brightness.values) {
      await tester.pumpWidget(
        AppWindow(
          key: ValueKey(brightness),
          theme: FluxThemeData.standard(brightness: brightness),
          home: FluxScaffold(
            body: FluxMenuButton<bool>(
              itemBuilder: (_) => [
                for (final enabled in [true, false])
                  FluxMenuItem(
                    value: enabled,
                    enabled: enabled,
                    child: AppIcon(AppIcons.smileyOutline, color: color),
                  ),
              ],
              child: const Text('打开菜单'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('打开菜单'));
      await tester.pumpAndSettle();
      final icons = find.byType(AppIcon);
      expect(icons, findsNWidgets(2));
      final paints = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is SmileyPainter,
      );
      final enabled =
          tester.widget<CustomPaint>(paints.first).painter! as SmileyPainter;
      final disabled =
          tester.widget<CustomPaint>(paints.last).painter! as SmileyPainter;
      final opacity = IconTheme.of(tester.element(icons.last)).opacity!;
      expect(opacity, inExclusiveRange(0, 1));
      expect(enabled.color, color);
      expect(disabled.color.a, closeTo(color.a * opacity, .0001));
    }
  });

  testWidgets('字体和自绘图标共用主题尺寸、颜色和填充状态', (tester) async {
    const color = Color(0xff426282);
    for (final fill in [0.0, 0.5, 1.0]) {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: IconTheme(
            data: appIconThemeDefaults.copyWith(
              size: 20,
              color: color,
              fill: fill,
            ),
            child: Row(
              children: [
                // 固定字体分支，业务图标改成自绘后仍然能覆盖兼容路径。
                const AppIcon(Symbols.bookmark_rounded),
                AppIcon(AppIcons.smileyOutline),
              ],
            ),
          ),
        ),
      );
      final font = tester.widget<Icon>(find.byType(Icon));
      final paint = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is SmileyPainter,
      );
      final custom =
          tester.widget<CustomPaint>(paint).painter! as SmileyPainter;
      expect(tester.getSize(paint), const Size.square(20));
      expect(tester.getSize(find.byType(Icon)), const Size.square(20));
      expect([font.color, custom.color], [color, color]);
      expect([font.fill, custom.fill], [fill, fill]);
    }
  });
}
