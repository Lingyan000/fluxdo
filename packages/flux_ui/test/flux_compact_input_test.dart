import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

Widget _host(Widget field, {double scale = 1}) => WidgetsApp(
  color: const Color(0xff456789),
  debugShowCheckedModeBanner: false,
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  home: FluxTheme(
    data: FluxThemeData.standard(
      extensions: const [FluxInputStyle(contentPadding: EdgeInsets.all(13))],
    ),
    child: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(scale)),
      child: Center(child: SizedBox(width: 240, child: field)),
    ),
  ),
);

void main() {
  for (final sidebar in [true, false]) {
    final hint = sidebar ? '搜索设置项...' : '搜索日志';
    final height = sidebar ? 36.0 : 38.0;
    testWidgets('$hint 在紧凑外壳中完整显示提示和输入文字', (tester) async {
      final controller = TextEditingController();
      addTearDown(controller.dispose);
      final editor = find.byType(EditableText);
      final shell = find.byType(FluxInputShell);
      for (final scale in [1.0, 1.3, 1.5]) {
        final field = FluxTextField(
          controller: controller,
          style: sidebar
              ? const TextStyle(fontSize: 14, height: 1.43)
              : const TextStyle(fontSize: 16, height: 1.5),
          decoration: FluxInputDecoration(
            hintText: hint,
            isDense: true,
            contentPadding: sidebar ? const EdgeInsets.all(10) : null,
            prefixIcon: sidebar ? const SizedBox.square(dimension: 16) : null,
            suffixIcon: const SizedBox.square(dimension: 16),
          ).withoutBorder(),
        );
        await tester.pumpWidget(
          _host(FluxInputShell(child: field), scale: scale),
        );
        final line = tester.getSize(find.text(hint)).height;
        await tester.pumpWidget(
          _host(
            FluxInputShell(height: height, child: field),
            scale: scale,
          ),
        );
        final rect = tester.getRect(shell);
        expect(rect.height, height);
        expect(tester.getSize(find.text(hint)).height, line);
        expect(
          tester.getCenter(find.text(hint)).dy,
          closeTo(rect.center.dy, .01),
        );
        await tester.enterText(editor, '日志 Agjp 123');
        await tester.pumpAndSettle();
        final editable = tester.state<EditableTextState>(editor).renderEditable;
        expect(
          editable.size.height,
          greaterThanOrEqualTo(editable.preferredLineHeight),
        );
        expect(tester.getCenter(editor).dy, closeTo(rect.center.dy, .01));
        expect(tester.getRect(shell), rect);
        controller.clear();
        await tester.pump();
        expect(tester.getSize(find.text(hint)).height, line);
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('单行输入优先保留文字高度，空间充足时恢复上下留白比例', (tester) async {
    const field = FluxTextField(
      style: TextStyle(fontSize: 16, height: 1.5),
      decoration: FluxInputDecoration(
        hintText: '搜索书签',
        isDense: true,
        contentPadding: EdgeInsets.fromLTRB(10, 12, 10, 6),
      ),
    );
    final hint = find.text('搜索书签');
    final shell = find.byType(FluxInputShell);
    for (final height in <double?>[null, 33, 24, 42]) {
      await tester.pumpWidget(
        _host(FluxInputShell(height: height, child: field)),
      );
      final bounds = tester.getRect(shell);
      final text = tester.getRect(hint);
      expect(bounds.height, height ?? 42);
      expect(text.height, 24);
      expect(text.top - bounds.top, closeTo((bounds.height - 24) * 2 / 3, .01));
      expect(text.left - bounds.left, 10);
      expect(tester.takeException(), isNull);
    }
  });
}
