import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

Future<EditableTextState> _openEditor(WidgetTester tester) async {
  await tester.pumpWidget(
    WidgetsApp(
      color: const Color(0xff4579bd),
      pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
        settings: settings,
        pageBuilder: (context, _, _) => builder(context),
      ),
      home: FluxTheme(
        data: FluxThemeData.standard(),
        child: Center(
          child: SizedBox(
            width: 320,
            child: FluxInlineTextEditor(
              label: '显示名称',
              initialValue: 'alpha beta',
              saveLabel: '保存',
              cancelLabel: '取消',
              onSave: (_) async => true,
              onClose: () {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return tester.state<EditableTextState>(find.byType(EditableText));
}

void main() {
  testWidgets('桌面原位编辑自动全选，鼠标拖选和键盘调整选区均无触控手柄', (tester) async {
    final field = await _openEditor(tester);
    expect(field.widget.focusNode.hasFocus, isTrue);
    expect(
      field.textEditingValue.selection,
      const TextSelection(baseOffset: 0, extentOffset: 10),
    );
    expect(field.widget.showSelectionHandles, isFalse);

    final editable = field.renderEditable;
    Offset at(int offset) => editable.localToGlobal(
      editable.getLocalRectForCaret(TextPosition(offset: offset)).center,
    );
    await tester.dragFrom(at(1), at(5) - at(1), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(field.textEditingValue.selection.textInside('alpha beta'), 'lpha');
    expect(field.widget.showSelectionHandles, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(field.textEditingValue.selection.isCollapsed, isTrue);
    expect(field.widget.showSelectionHandles, isFalse);
  }, variant: TargetPlatformVariant.desktop());

  testWidgets(
    '触摸文本仍可显示手柄，切回鼠标后隐藏',
    (tester) async {
      final field = await _openEditor(tester);
      final editable = field.renderEditable;
      final point = editable.localToGlobal(
        editable.getLocalRectForCaret(const TextPosition(offset: 2)).center,
      );
      await tester.tapAt(point);
      await tester.pumpAndSettle();
      expect(field.widget.showSelectionHandles, isTrue);
      await tester.tapAt(point, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      expect(field.widget.showSelectionHandles, isFalse);
    },
    variant: const TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
      TargetPlatform.windows,
    }),
  );
}
