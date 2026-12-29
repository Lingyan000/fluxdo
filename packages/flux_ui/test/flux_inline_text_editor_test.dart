import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

Widget _host(Widget child) => WidgetsApp(
  color: const Color(0xff4579bd),
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  home: FluxTheme(
    data: FluxThemeData.standard(),
    child: Center(child: SizedBox(width: 284, child: child)),
  ),
);

void main() {
  testWidgets('重置、输入和失焦只更新草稿，Esc 取消，输入法组字优先', (tester) async {
    var saves = 0;
    var closes = 0;
    final target = FocusNode();
    addTearDown(target.dispose);
    await tester.pumpWidget(
      _host(
        Column(
          children: [
            FluxInlineTextEditor(
              label: '地址',
              initialValue: 'foo',
              resetLabel: '恢复默认',
              resetValue: 'bar',
              saveLabel: '保存',
              cancelLabel: '取消',
              onClose: () => closes++,
              onSave: (text) async {
                saves++;
                return true;
              },
            ),
            FluxButton(
              focusNode: target,
              onPressed: () {},
              child: const Text('其他'),
            ),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();
    final input = tester.widget<EditableText>(find.byType(EditableText));
    expect(input.focusNode.hasFocus, isTrue);
    await tester.tap(find.text('恢复默认'));
    await tester.pumpAndSettle();
    expect(input.controller.text, 'bar');
    target.requestFocus();
    await tester.pumpAndSettle();
    expect(closes, 0);
    expect(saves, 0);
    input.focusNode.requestFocus();
    await tester.pumpAndSettle();
    input.controller.value = const TextEditingValue(
      text: 'pin',
      selection: TextSelection.collapsed(offset: 3),
      composing: TextRange(start: 0, end: 3),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(closes, 0);
    expect(saves, 0);
    input.controller.clearComposing();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(closes, 1);
    expect(saves, 0);
  });

  testWidgets('校验失败及异步失败不收起，等待期间不重复提交，重试保留输入', (tester) async {
    final calls = <String>[];
    final pending = Completer<bool>();
    int closes = 0;
    await tester.pumpWidget(
      _host(
        FluxInlineTextEditor(
          label: '名称',
          initialValue: '',
          saveLabel: '保存',
          cancelLabel: '取消',
          failureMessage: '保存失败',
          validator: (value) => value.trim().isEmpty ? '必填' : null,
          onSave: (text) async {
            calls.add(text);
            return calls.length == 1 ? pending.future : true;
          },
          onClose: () => closes++,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('必填'), findsOneWidget);
    expect(calls, isEmpty);
    final field = find.byType(EditableText);
    await tester.enterText(field, '名称 A');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(find.byType(FluxSpinner), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(calls, ['名称 A']);
    expect(closes, 0);
    pending.complete(false);
    await tester.pumpAndSettle();
    expect(find.text('保存失败'), findsOneWidget);
    expect(tester.widget<EditableText>(field).controller.text, '名称 A');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(calls, ['名称 A', '名称 A']);
    expect(closes, 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('大字号窄窗内重置、取消与保存都可点击', (tester) async {
    await tester.pumpWidget(
      _host(
        MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(2)),
          child: FluxInlineTextEditor(
            label: '地址',
            initialValue: 'https://example.org',
            resetLabel: '恢复默认',
            saveLabel: '保存',
            cancelLabel: '取消',
            onSave: (_) async => true,
            onClose: () {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    for (final label in ['恢复默认', '保存', '取消']) {
      expect(find.text(label).hitTestable(), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
  });
}
