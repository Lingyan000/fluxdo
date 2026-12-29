import 'package:common_ui/common_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

const _entry = ValueKey('entry');
const _content = ValueKey('content');

Widget _host({
  required WidgetBuilder builder,
  Alignment alignment = Alignment.center,
  TextDirection direction = TextDirection.ltr,
  bool alignToStart = false,
  FocusNode? focus,
  ValueChanged<int?>? result,
  VoidCallback? onBackground,
}) => AppWindow(
  home: FluxSurface(
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onBackground,
      child: Align(
        alignment: alignment,
        child: FluxTheme(
          data: FluxThemeData.standard(brightness: Brightness.dark, ),
          child: Directionality(
            textDirection: direction,
            child: Builder(
              builder: (context) => FluxButton(
                variant: FluxButtonVariant.plain,
                key: _entry,
                focusNode: focus,
                onPressed: () async {
                  final value = await showFluxAnchoredPanel<int>(
                    context: context,
                    alignToStart: alignToStart,
                    width: 220,
                    maxHeight: 160,
                    semanticLabel: '可用选项',
                    builder: builder,
                  );
                  result?.call(value);
                },
                child: const Text('打开'),
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('浮层跟随入口末端，跨导航层保留局部主题、书写方向和结果', (tester) async {
    for (final direction in TextDirection.values) {
      int? selected;
      await tester.pumpWidget(
        _host(
          direction: direction,
          result: (value) => selected = value,
          builder: (context) => FluxButton(
            variant: FluxButtonVariant.plain,
            key: _content,
            onPressed: () => Navigator.of(context).pop(42),
            child: const Text('选择'),
          ),
        ),
      );
      final entry = find.byKey(_entry);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      final content = find.byKey(_content);
      final source = tester.getRect(entry);
      final panel = tester.getRect(content);
      expect(panel.top, greaterThan(source.bottom));
      expect(panel.width, 220);
      if (direction == TextDirection.ltr) {
        expect(panel.right, source.right);
      } else {
        expect(panel.left, source.left);
      }
      expect(Directionality.of(tester.element(content)), direction);
      expect(FluxTheme.of(tester.element(content)).brightness, Brightness.dark);
      expect(find.bySemanticsLabel('可用选项'), findsOneWidget);
      await tester.tap(content);
      await tester.pumpAndSettle();
      expect(selected, 42);
      expect(entry, findsOneWidget);
    }
  });

  testWidgets('说明可对齐入口起始边，方向跟随文字，靠近屏幕边缘时收进视口', (tester) async {
    for (final direction in TextDirection.values) {
      final ltr = direction == TextDirection.ltr;
      for (final nearEdge in [false, true]) {
        await tester.pumpWidget(
          _host(
            direction: direction,
            alignToStart: true,
            alignment: !nearEdge
                ? Alignment.center
                : ltr
                ? Alignment.centerRight
                : Alignment.centerLeft,
            builder: (_) => const SizedBox(key: _content, height: 80),
          ),
        );
        final entry = find.byKey(_entry);
        final source = tester.getRect(entry);
        await tester.tap(entry);
        await tester.pumpAndSettle();
        final panel = tester.getRect(find.byKey(_content));
        if (nearEdge) {
          final screen = tester.getRect(find.byType(AppWindow));
          expect(
            ltr ? screen.right - panel.right : panel.left - screen.left,
            8,
          );
        } else {
          expect(
            ltr ? panel.left : panel.right,
            ltr ? source.left : source.right,
          );
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
      }
    }
  });

  testWidgets('底部入口向上翻转，窗口变窄后仍在可见区域，长内容在浮层内滚动', (tester) async {
    await tester.binding.setSurfaceSize(const Size(420, 340));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      _host(
        alignment: Alignment.bottomRight,
        builder: (_) => const SizedBox(key: _content, height: 500),
      ),
    );
    final entry = find.byKey(_entry);
    await tester.tap(entry);
    await tester.pumpAndSettle();
    final panel = find.byType(SingleChildScrollView);
    expect(tester.getRect(panel).bottom, lessThan(tester.getRect(entry).top));
    expect(tester.getSize(panel), const Size(220, 160));
    await tester.binding.setSurfaceSize(const Size(192, 300));
    await tester.pumpAndSettle();
    expect(tester.getRect(panel).left, 8);
    expect(tester.getRect(panel).right, 184);
    expect(tester.getRect(panel).bottom, lessThan(tester.getRect(entry).top));
    final before = tester.getTopLeft(find.byKey(_content));
    await tester.drag(panel, const Offset(0, -80));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(_content)).dy, lessThan(before.dy));
  });

  testWidgets('Esc 只关闭浮层并恢复焦点，点击外部不误触下层', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    var taps = 0;
    await tester.pumpWidget(
      _host(
        focus: focus,
        onBackground: () => taps++,
        builder: (_) => FluxButton(
          variant: FluxButtonVariant.plain,
          autofocus: true,
          onPressed: () {},
          child: const Text('选项'),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    for (final keyboard in [true, false]) {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(find.text('选项'), findsOneWidget);
      expect(focus.hasFocus, isFalse);
      if (keyboard) {
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      } else {
        await tester.tapAt(const Offset(40, 40));
      }
      await tester.pumpAndSettle();
      expect(find.text('选项'), findsNothing);
      expect(focus.hasFocus, isTrue);
      expect(taps, 0);
    }
  });
}
