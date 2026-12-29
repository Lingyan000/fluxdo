import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

Widget host(
  Widget child, {
  TextDirection direction = TextDirection.ltr,
  FluxInputBorder? edge,
  double width = 310,
}) => WidgetsApp(
  color: const Color(0xff456789),
  debugShowCheckedModeBanner: false,
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  home: Directionality(
    textDirection: direction,
    child: FluxTheme(
      data: FluxThemeData.standard(
        extensions: [
          FluxInputStyle(
            filled: true,
            border: edge,
            focusedBorder: edge?.copyWith(
              borderSide: const BorderSide(width: 2),
            ),
          ),
        ],
      ),
      child: Center(
        child: SizedBox(width: width, child: child),
      ),
    ),
  ),
);

void main() {
  testWidgets('框内标签只在输入后缩小，聚焦不染色，清空后回到原位', (tester) async {
    final controller = TextEditingController();
    addTearDown(controller.dispose);
    const resting = Color(0xff768192);
    const accent = Color(0xff3460e5);
    const error = Color(0xffc93721);
    const disabled = Color(0xff969799);
    Widget field({bool enabled = true, String? errorText}) => host(
      FluxTextField(
        controller: controller,
        enabled: enabled,
        decoration: FluxInputDecoration(
          floatingLabelBehavior: FluxLabelBehavior.inside,
          labelText: '用户名',
          errorText: errorText,
          floatingLabelStyle: WidgetStateTextStyle.resolveWith(
            (states) => TextStyle(
              color: states.contains(WidgetState.disabled)
                  ? disabled
                  : states.contains(WidgetState.error)
                  ? error
                  : states.contains(WidgetState.focused)
                  ? accent
                  : resting,
            ),
          ),
        ),
      ),
    );
    final label = find.text('用户名');
    final editor = find.byType(EditableText);
    final surface = find.byType(FluxTextField);
    Color? labelColor() => tester.widget<Text>(label).style?.color;
    await tester.pumpWidget(field());
    final initial = tester.getRect(label);
    final bounds = tester.getRect(surface);
    final state = tester.state<EditableTextState>(editor);
    expect(labelColor(), resting);
    await tester.tap(editor);
    await tester.pumpAndSettle();
    expect(labelColor(), resting);
    expect(tester.getRect(label), initial);
    controller.value = const TextEditingValue(
      text: 'moon',
      selection: TextSelection.collapsed(offset: 4),
      composing: TextRange(start: 0, end: 4),
    );
    await tester.pumpAndSettle();
    final raised = tester.getRect(label);
    expect(raised.height / initial.height, closeTo(10 / 17, .01));
    expect(raised.top, greaterThan(bounds.top));
    expect(raised.bottom, lessThanOrEqualTo(tester.getTopLeft(editor).dy));
    expect(tester.getRect(surface), bounds);
    expect(labelColor(), resting);
    expect(tester.state<EditableTextState>(editor), same(state));
    expect(controller.value.composing, const TextRange(start: 0, end: 4));
    controller.clear();
    await tester.pumpAndSettle();
    expect(tester.getRect(label), initial);
    await tester.pumpWidget(field(errorText: '不能为空'));
    expect(labelColor(), error);
    await tester.pumpWidget(field(enabled: false));
    expect(labelColor(), disabled);
  });

  for (final direction in TextDirection.values) {
    testWidgets('框内标签给示例和尾部按钮留出空间，减弱动态时立即就位 $direction', (tester) async {
      const suffix = ValueKey('toggle');
      await tester.pumpWidget(
        host(
          MediaQuery(
            data: const MediaQueryData(
              textScaler: TextScaler.linear(1.6),
              disableAnimations: true,
            ),
            child: const FluxTextField(
              decoration: FluxInputDecoration(
                floatingLabelBehavior: FluxLabelBehavior.inside,
                labelText: '地址',
                hintText: 'https://',
                suffixIcon: SizedBox.square(key: suffix, dimension: 20),
              ),
            ),
          ),
          direction: direction,
          width: 270,
        ),
      );
      final field = find.byType(FluxTextField);
      final label = find.text('地址');
      final bounds = tester.getRect(field);
      final icon = tester.getRect(find.byKey(suffix));
      expect(find.text('https://'), findsNothing);
      // 标签忽略指针，验证在其文本范围按下时能命中下方的编辑器。
      await tester.tapAt(tester.getCenter(label));
      await tester.pump();
      final raised = tester.getRect(label);
      final hint = tester.getRect(find.text('https://'));
      expect(tester.getRect(field), bounds);
      expect(raised.top, greaterThan(bounds.top));
      expect(raised.bottom, lessThanOrEqualTo(hint.top));
      expect(hint.bottom, lessThan(bounds.bottom));
      expect(raised.overlaps(icon), isFalse);
      expect(tester.getRect(find.byKey(suffix)), icon);
      if (direction == TextDirection.ltr) {
        expect(raised.left, closeTo(hint.left, .1));
      } else {
        expect(raised.right, closeTo(hint.right, .1));
      }
    });

    testWidgets('搜索栏起始留白可唤起输入，图标间距随方向翻转 $direction', (tester) async {
      const icon = ValueKey('searchIcon');
      await tester.pumpWidget(
        host(
          const FluxSearchBar(
            leading: SizedBox.square(key: icon, dimension: 22),
          ),
          direction: direction,
        ),
      );
      final bar = tester.getRect(find.byType(FluxSearchBar));
      final input = tester.getRect(find.byType(EditableText));
      final glyph = tester.getRect(find.byKey(icon));
      final ltr = direction == TextDirection.ltr;
      expect(bar.height, greaterThanOrEqualTo(48));
      expect(ltr ? glyph.left - bar.left : bar.right - glyph.right, 16);
      expect(ltr ? input.left - glyph.right : glyph.left - input.right, 12);
      await tester.tapAt(
        Offset(ltr ? bar.left + 8 : bar.right - 8, bar.center.dy),
      );
      await tester.pump();
      expect(tester.testTextInput.isVisible, isTrue);
    });

    testWidgets('尾缀与输入内容共用方向性内边距 $direction', (tester) async {
      await tester.pumpWidget(
        host(
          const FluxTextField(
            decoration: FluxInputDecoration(
              contentPadding: EdgeInsetsDirectional.fromSTEB(16, 10, 12, 10),
              suffixText: '0/16',
            ),
          ),
          direction: direction,
        ),
      );
      final field = tester.getRect(find.byType(FluxTextField));
      final input = tester.getRect(find.byType(EditableText));
      final suffix = tester.getRect(find.text('0/16'));
      final ltr = direction == TextDirection.ltr;
      expect(ltr ? input.left - field.left : field.right - input.right, 16);
      expect(ltr ? field.right - suffix.right : suffix.left - field.left, 12);
      expect(
        ltr ? suffix.left - input.right : input.left - suffix.right,
        FluxSpacing.small,
      );
    });
  }

  testWidgets('编辑、移动选区和清空时持续使用原来的输入连接，尾部操作不提交', (tester) async {
    final controller = TextEditingController();
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    final values = <String>[];
    final submits = <String>[];
    await tester.pumpWidget(
      host(
        FluxTextField(
          controller: controller,
          focusNode: focus,
          onChanged: values.add,
          onSubmitted: submits.add,
          textInputAction: TextInputAction.search,
          decoration: FluxInputDecoration(
            hintText: '搜索',
            labelText: '关键词',
            suffixIcon: FluxButton(
              onPressed: controller.clear,
              child: const Text('清空'),
            ),
          ),
        ),
        edge: const FluxOutlineBorder(),
      ),
    );
    final finder = find.byType(FluxTextField);
    final state = tester.state<EditableTextState>(find.byType(EditableText));
    await tester.tap(finder);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    expect(find.text('搜索'), findsOneWidget);
    await tester.enterText(finder, '关键词1');
    await tester.pump();
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
    await tester.pump();
    expect(controller.selection.textInside(controller.text), '关键');
    expect(
      state,
      same(tester.state<EditableTextState>(find.byType(EditableText))),
    );
    await tester.tap(find.text('清空'));
    await tester.pumpAndSettle();
    expect(controller.text, isEmpty);
    expect(values, ['关键词1']);
    expect(submits, isEmpty);
    await tester.enterText(finder, '再次编辑');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    expect(submits, ['再次编辑']);
  });

  testWidgets('表单校验、程序修改、重置和字素长度限制', (tester) async {
    final key = GlobalKey<FormState>();
    final controller = TextEditingController(text: 'A');
    addTearDown(controller.dispose);
    final changes = <String>[];
    await tester.pumpWidget(
      host(
        Form(
          key: key,
          child: FluxTextFormField(
            controller: controller,
            maxLength: 2,
            onChanged: changes.add,
            validator: (s) => s == null || s.isEmpty ? '必填' : null,
            decoration: const FluxInputDecoration(
              labelText: '标题',
              helperText: '填入标题',
            ),
          ),
        ),
        direction: TextDirection.rtl,
        edge: const FluxUnderlineBorder(),
      ),
    );
    final field = find.byType(FluxTextField);
    await tester.enterText(field, '🧑‍💻同行');
    await tester.pump();
    expect(controller.text, '🧑‍💻同');
    expect(find.text('2/2'), findsOneWidget);
    expect(changes, ['🧑‍💻同']);
    controller.clear();
    expect(key.currentState!.validate(), isFalse);
    await tester.pump();
    expect(find.text('必填'), findsOneWidget);
    key.currentState!.reset();
    await tester.pumpAndSettle();
    expect(controller.text, 'A');
    expect(changes, ['🧑‍💻同', 'A']);
    expect(find.text('填入标题'), findsOneWidget);
    expect(key.currentState!.validate(), isTrue);
  });

  testWidgets('选项启用时响应键盘，禁用标签不激活，删除动作可独立聚焦', (tester) async {
    var selected = false;
    var deleted = 0;
    await tester.pumpWidget(
      host(
        StatefulBuilder(
          builder: (context, update) => Wrap(
            children: [
              FluxFilterChip(
                label: const Text('筛选'),
                selected: selected,
                onSelected: (v) => update(() => selected = v),
              ),
              const FluxChoiceChip(label: Text('已锁定'), selected: true),
              FluxInputChip(
                label: const Text('收件人'),
                onDeleted: () => deleted++,
              ),
            ],
          ),
        ),
      ),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(selected, isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await tester.pump();
    expect(deleted, 1);
  });

  testWidgets('只读富文本保留样式和选区，替换为短文本时不越界', (tester) async {
    Widget build(String text) => host(
      FluxSelectableText.rich(
        TextSpan(
          children: [
            TextSpan(
              text: text,
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
          ],
        ),
      ),
    );
    await tester.pumpWidget(build('abcdef'));
    final edit = tester.widget<EditableText>(find.byType(EditableText));
    expect(edit.readOnly, isTrue);
    edit.controller.selection = const TextSelection(
      baseOffset: 2,
      extentOffset: 5,
    );
    await tester.pumpWidget(build('abcde'));
    expect(edit.controller.selection.textInside(edit.controller.text), 'cde');
    await tester.pumpWidget(build('a'));
    expect(edit.controller.selection.isValid, isFalse);
  });

  testWidgets('只读文本不占用表单的 Tab 顺序，主动选择后切换焦点会清除高亮', (tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final first = FocusNode();
    final last = FocusNode();
    addTearDown(first.dispose);
    addTearDown(last.dispose);
    await tester.pumpWidget(
      host(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            FluxTextField(focusNode: first),
            const FluxSelectableText('selectable'),
            FluxTextField(focusNode: last),
          ],
        ),
      ),
    );
    final editable = tester.widget<EditableText>(
      find.byType(EditableText).at(1),
    );
    first.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(last.hasFocus, isTrue);
    editable.focusNode.requestFocus();
    await tester.pumpAndSettle();
    editable.controller.selection = const TextSelection(
      baseOffset: 0,
      extentOffset: 4,
    );
    await tester.pump();
    expect(editable.focusNode.hasFocus, isTrue);
    expect(
      editable.controller.selection.textInside(editable.controller.text),
      'sele',
    );
    last.requestFocus();
    await tester.pumpAndSettle();
    expect(last.hasFocus, isTrue);
    expect(editable.controller.selection.isValid, isFalse);
  });

  testWidgets('只读标题按段落根样式度量，两行行高、选区和文字缩放一致', (tester) async {
    const title = TextStyle(
      fontSize: 22,
      height: 1.4,
      fontWeight: FontWeight.w600,
    );
    const span = TextSpan(
      style: title,
      children: [TextSpan(text: 'Title\nText')],
    );
    for (final scale in [1.0, 1.6]) {
      Widget build(Widget child) => host(
        MediaQuery(
          data: MediaQueryData(textScaler: TextScaler.linear(scale)),
          child: DefaultTextStyle(
            style: const TextStyle(fontSize: 14, height: 1.43),
            textAlign: TextAlign.end,
            child: child,
          ),
        ),
      );
      await tester.pumpWidget(build(const Text.rich(span)));
      const range = TextSelection(baseOffset: 1, extentOffset: 8);
      final paragraph = tester.renderObject<RenderParagraph>(
        find.byType(RichText),
      );
      final expected = paragraph.size.height;
      final boxes = paragraph.getBoxesForSelection(
        range,
        boxHeightStyle: EditableText.defaultSelectionHeightStyle,
      );
      await tester.pumpWidget(build(const FluxSelectableText.rich(span)));
      final state = tester.state<EditableTextState>(find.byType(EditableText));
      final edit = state.widget;
      expect(edit.style.fontSize, 22);
      expect(edit.style.height, 1.4);
      expect(edit.textAlign, TextAlign.end);
      expect(edit.strutStyle.forceStrutHeight, isNot(isTrue));
      expect(state.renderEditable.size.height, closeTo(expected, 1));
      final before = state.renderEditable.size;
      edit.controller.selection = range;
      await tester.pump();
      final points = state.renderEditable.getEndpointsForSelection(
        edit.controller.selection,
      );
      expect(points.first.point.dy, closeTo(boxes.first.bottom, 1));
      expect(points.last.point.dy, closeTo(boxes.last.bottom, 1));
      expect(state.renderEditable.size, before);
    }
  });

  testWidgets('富文本里的大字与行内图标能撑高行，输入框仍保留原有行高策略', (tester) async {
    const span = TextSpan(
      children: [
        TextSpan(text: 'A', style: TextStyle(fontSize: 30, height: 1.3)),
        TextSpan(text: '\n'),
        WidgetSpan(
          alignment: PlaceholderAlignment.middle,
          child: SizedBox(width: 24, height: 48),
        ),
        TextSpan(text: 'B'),
      ],
    );
    const base = TextStyle(fontSize: 14, height: 1.3);
    await tester.pumpWidget(host(const Text.rich(span, style: base)));
    final expected = tester.getSize(find.byType(RichText));
    await tester.pumpWidget(
      host(const FluxSelectableText.rich(span, style: base)),
    );
    final state = tester.state<EditableTextState>(find.byType(EditableText));
    expect(state.renderEditable.size.height, closeTo(expected.height, 1));
    expect(state.renderEditable.size.height, greaterThanOrEqualTo(87));
    await tester.pumpWidget(host(const FluxTextField(style: base)));
    expect(
      tester
          .widget<EditableText>(find.byType(EditableText))
          .strutStyle
          .forceStrutHeight,
      isTrue,
    );
  });
}
