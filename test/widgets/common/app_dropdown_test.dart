import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_colors.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/seed_palette.dart';
import 'package:fluxdo/theme/theme_style.dart';

FluxThemeData _testTheme({
  ThemeStyle style = ThemeStyle.material,
  Brightness brightness = Brightness.light,
}) {
  final scheme = buildSeedPalette(
    seedColor: const Color(0xFF3366CC),
    brightness: brightness,
  );
  return buildAppTheme(
    scheme,
    AppColors.material(brightness),
    UiShapes.standard,
    const ThemeState(mode: FluxThemeMode.light, seedColor: Color(0xFF3366CC)),
    fullscreenSwipeBack: false,
    pageBackground: false,
    style: style,
  );
}

void main() {
  group('FluxDropdown', () {
    testWidgets('展开附着菜单、选择选项并关闭', (tester) async {
      String? selected = 'a';
      await tester.pumpWidget(
        AppWindow(
          theme: _testTheme(),
          home: FluxScaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) => SizedBox(
                  width: 240,
                  child: FluxDropdown<String>(
                    value: selected,
                    isExpanded: true,
                    items: const [
                      FluxDropdownItem(
                        value: 'a',
                        label: '选项 A',
                        leading: SizedBox(key: Key('icon-a')),
                      ),
                      FluxDropdownItem(
                        value: 'b',
                        label: '选项 B',
                        leading: SizedBox(key: Key('icon-b')),
                        subtitle: '辅助说明',
                      ),
                      FluxDropdownItem(
                        value: 'c',
                        label: '禁用项',
                        enabled: false,
                      ),
                    ],
                    onChanged: (v) => setState(() => selected = v),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      expect(find.text('选项 A'), findsOneWidget);
      await tester.tap(find.text('选项 A'));
      await tester.pumpAndSettle();

      Iterable<double?> fills(String key) => find
          .byKey(Key(key))
          .evaluate()
          .map((element) => IconTheme.of(element).fill);
      expect(fills('icon-a'), [1, 1]);
      expect(fills('icon-b'), [0]);

      // 菜单已展开，包含禁用项与副标题
      expect(find.text('选项 B'), findsOneWidget);
      expect(find.text('辅助说明'), findsOneWidget);
      expect(find.text('禁用项'), findsOneWidget);

      // 点击禁用项不关闭菜单也不更改值
      await tester.tap(find.text('禁用项'));
      await tester.pumpAndSettle();
      expect(selected, 'a');
      expect(find.text('选项 B'), findsOneWidget);

      // 点击选项 B 选中并关闭
      await tester.tap(find.text('选项 B'));
      await tester.pumpAndSettle();
      expect(selected, 'b');
      expect(fills('icon-b'), [1]);
      expect(find.text('辅助说明'), findsNothing);
    });

    testWidgets('compact 模式与空白处点击关闭正常工作', (tester) async {
      var selected = 'relevance';
      await tester.pumpWidget(
        AppWindow(
          theme: _testTheme(
            style: const ThemeStyle(
              surfaces: SurfaceStyle.flat,
              controls: ControlStyle.ink,
              inputs: InputStyle.underline,
              shadows: false,
            ),
          ),
          home: FluxScaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: StatefulBuilder(
                  builder: (context, setState) => FluxDropdown<String>(
                    value: selected,
                    compact: true,
                    items: const [
                      FluxDropdownItem(value: 'relevance', label: '相关性'),
                      FluxDropdownItem(value: 'latest', label: '最新发布'),
                    ],
                    onChanged: (v) {
                      if (v != null) setState(() => selected = v);
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('相关性'));
      await tester.pumpAndSettle();
      expect(find.text('最新发布'), findsOneWidget);

      // 点击空白区域取消关闭
      await tester.tapAt(const Offset(500, 500));
      await tester.pumpAndSettle();
      expect(find.text('最新发布'), findsNothing);
      expect(selected, 'relevance');
    });

    testWidgets('支持键盘方向键导航与回车确认', (tester) async {
      var selected = 'first';
      await tester.pumpWidget(
        AppWindow(
          theme: _testTheme(),
          home: FluxScaffold(
            body: Center(
              child: StatefulBuilder(
                builder: (context, setState) => FluxDropdown<String>(
                  value: selected,
                  items: const [
                    FluxDropdownItem(value: 'first', label: '第一项'),
                    FluxDropdownItem(value: 'second', label: '第二项'),
                  ],
                  onChanged: (v) {
                    if (v != null) setState(() => selected = v);
                  },
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('第一项'));
      await tester.pumpAndSettle();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();

      expect(selected, 'second');
    });

    testWidgets('展开与收起过程中触发器及自适应弹框尺寸零抖动', (tester) async {
      const sheetKey = ValueKey('sheet-box');
      const dropdownKey = ValueKey('engine-dropdown');
      const siblingKey = ValueKey('target-dropdown');
      var engine = 'ai';
      var target = 'zh';

      await tester.pumpWidget(
        AppWindow(
          theme: _testTheme(),
          home: FluxScaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: Container(
                key: sheetKey,
                padding: const EdgeInsets.all(16),
                child: StatefulBuilder(
                  builder: (context, setState) => Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 10,
                        runSpacing: 8,
                        children: [
                          FluxDropdown<String>(
                            key: dropdownKey,
                            value: engine,
                            isDense: true,
                            items: const [
                              FluxDropdownItem(value: 'ai', label: 'AI 翻译'),
                              FluxDropdownItem(
                                value: 'google',
                                label: 'Google',
                              ),
                            ],
                            onChanged: (v) {
                              if (v != null) setState(() => engine = v);
                            },
                          ),
                          FluxDropdown<String>(
                            key: siblingKey,
                            value: target,
                            isDense: true,
                            items: const [
                              FluxDropdownItem(value: 'zh', label: '简体中文'),
                              FluxDropdownItem(value: 'en', label: 'English'),
                            ],
                            onChanged: (v) {
                              if (v != null) setState(() => target = v);
                            },
                          ),
                        ],
                      ),
                      const SizedBox(height: 120),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      final initialSheet = tester.getRect(find.byKey(sheetKey));
      final initialDropdown = tester.getRect(find.byKey(dropdownKey));
      final initialSibling = tester.getRect(find.byKey(siblingKey));

      await tester.tap(find.byKey(dropdownKey));
      await tester.pump(const Duration(milliseconds: 70));
      expect(tester.getRect(find.byKey(sheetKey)), initialSheet);
      expect(tester.getRect(find.byKey(dropdownKey)), initialDropdown);
      expect(tester.getRect(find.byKey(siblingKey)), initialSibling);

      await tester.pumpAndSettle();
      expect(tester.getRect(find.byKey(sheetKey)), initialSheet);
      expect(tester.getRect(find.byKey(dropdownKey)), initialDropdown);
      expect(tester.getRect(find.byKey(siblingKey)), initialSibling);

      // 点击空白处收起，同样不得发生尺寸变化
      await tester.tapAt(const Offset(10, 10));
      await tester.pump(const Duration(milliseconds: 70));
      expect(tester.getRect(find.byKey(sheetKey)), initialSheet);
      expect(tester.getRect(find.byKey(dropdownKey)), initialDropdown);
      expect(tester.getRect(find.byKey(siblingKey)), initialSibling);

      await tester.pumpAndSettle();
      expect(tester.getRect(find.byKey(sheetKey)), initialSheet);
      expect(tester.getRect(find.byKey(dropdownKey)), initialDropdown);
      expect(tester.getRect(find.byKey(siblingKey)), initialSibling);
    });
  });

  group('FluxDropdownFormField', () {
    testWidgets('单选行支持可空值、表单校验和重置', (tester) async {
      final formKey = GlobalKey<FormState>();
      String? value;
      await tester.pumpWidget(
        AppWindow(
          theme: _testTheme(
            style: const ThemeStyle(inputs: InputStyle.outlined),
          ),
          home: FluxScaffold(
            body: Padding(
              padding: const EdgeInsets.all(24),
              child: Form(
                key: formKey,
                child: FluxDropdownFormField<String?>(
                  initialValue: value,
                  label: '指派状态',
                  items: const [
                    FluxDropdownItem(value: null, label: '未设置'),
                    FluxDropdownItem(value: 'open', label: '处理中'),
                  ],
                  validator: (v) => v == null ? '请选择状态' : null,
                  onChanged: (v) => value = v,
                ),
              ),
            ),
          ),
        ),
      );

      expect(formKey.currentState!.validate(), isFalse);
      await tester.pumpAndSettle();
      expect(find.text('请选择状态'), findsOneWidget);

      await tester.tap(find.text('未设置'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('处理中'));
      await tester.pumpAndSettle();

      expect(value, 'open');
      expect(formKey.currentState!.validate(), isTrue);
      formKey.currentState!.reset();
      await tester.pumpAndSettle();
      expect(find.text('未设置'), findsOneWidget);
      expect(find.text('请选择状态'), findsNothing);
    });
  });
}
