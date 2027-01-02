import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

const _button = ValueKey('触发搜索');
const _leading = ValueKey('输入前缀');
const _close = ValueKey('退出搜索');

Widget _host({
  required bool searching,
  TextDirection direction = TextDirection.ltr,
  bool reduced = false,
  int trailing = 1,
  FocusNode? focusNode,
}) => WidgetsApp(
  color: const Color(0xff223344),
  debugShowCheckedModeBanner: false,
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  home: Directionality(
    textDirection: direction,
    child: MediaQuery(
      data: MediaQueryData(
        size: const Size(320, 720),
        reduceMotion: reduced,
        textScaler: const TextScaler.linear(1.4),
      ),
      child: FluxTheme(
        data: FluxThemeData.standard(),
        child: Center(
          child: SizedBox(
            width: 320,
            height: FluxPageBar.standardHeight,
            child: FluxPageBar(
              mode: searching
                  ? FluxPageBarMode.search
                  : FluxPageBarMode.standard,
              title: searching
                  ? FluxSearchBar(
                      autofocus: focusNode != null,
                      focusNode: focusNode,
                      leading: const SizedBox.square(
                        key: _leading,
                        dimension: 20,
                      ),
                      hintText: '请输入关键词',
                      constraints: const BoxConstraints.tightFor(height: 48),
                    )
                  : const Text('标题'),
              actions: [
                if (searching)
                  FluxIconButton(
                    key: _close,
                    icon: const SizedBox.square(dimension: 20),
                    onPressed: () {},
                  )
                else ...[
                  FluxSearchAnchor(
                    child: FluxIconButton(
                      key: _button,
                      icon: const SizedBox.square(dimension: 20),
                      onPressed: () {},
                    ),
                  ),
                  for (int i = 0; i < trailing; i++)
                    const SizedBox(width: 48, height: 48),
                ],
              ],
            ),
          ),
        ),
      ),
    ),
  ),
);

void main() {
  for (final direction in TextDirection.values) {
    testWidgets('从真实操作位置展开，中途反向保留同一个编辑器和当前位置 $direction', (tester) async {
      final trailing = direction == TextDirection.ltr ? 1 : 2;
      Future<void> show(bool searching) => tester.pumpWidget(
        _host(searching: searching, trailing: trailing, direction: direction),
      );
      await show(false);
      await tester.pumpAndSettle();
      final start = tester.getCenter(find.byKey(_button));
      final leading = find.byKey(_leading);
      await show(true);
      final editor = tester.element(find.byType(EditableText));
      expect(tester.getCenter(leading).dx, closeTo(start.dx, .1));
      expect(find.byKey(_button).hitTestable(), findsNothing);
      expect(find.byKey(_close).hitTestable(), findsNothing);
      await tester.pump(const Duration(milliseconds: 75));
      final intermediate = tester.getCenter(leading);
      expect((intermediate - start).distance, greaterThan(10));
      await show(false);
      expect(tester.getCenter(leading), intermediate);
      expect(find.byKey(_close).hitTestable(), findsNothing);
      expect(find.byKey(_button).hitTestable(), findsNothing);
      await tester.pump(const Duration(milliseconds: 30));
      final back = tester.getCenter(leading);
      expect(
        (back - start).distance,
        lessThan((intermediate - start).distance),
      );
      await show(true);
      expect(tester.getCenter(leading), back);
      await tester.pumpAndSettle();
      expect(tester.element(find.byType(EditableText)), same(editor));
      expect(find.byKey(_button), findsNothing);
      expect(find.byKey(_close).hitTestable(), findsOneWidget);
      expect(
        (tester.getCenter(leading) - start).distance,
        greaterThan((intermediate - start).distance),
      );
      await show(false);
      await tester.pumpAndSettle();
      expect(find.byType(EditableText), findsNothing);
      expect(tester.getCenter(find.byKey(_button)), start);
    });
  }

  testWidgets('退出中重新打开时恢复输入焦点，原按钮仍不可操作', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    Future<void> show(bool searching) =>
        tester.pumpWidget(_host(searching: searching, focusNode: focus));
    await show(false);
    await tester.pumpAndSettle();
    await show(true);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    await show(false);
    await tester.pump(const Duration(milliseconds: 34));
    expect(focus.hasFocus, isFalse);
    expect(find.byKey(_button).hitTestable(), findsNothing);
    await show(true);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
  });

  testWidgets('减少动态时立即交接，不残留旧顶栏和焦点', (tester) async {
    await tester.pumpWidget(_host(searching: false, reduced: true));
    await tester.pumpWidget(_host(searching: true, reduced: true));
    expect(find.byKey(_button), findsNothing);
    expect(find.byKey(_close).hitTestable(), findsOneWidget);
    await tester.pumpWidget(_host(searching: false, reduced: true));
    expect(find.byType(FluxSearchBar), findsNothing);
    expect(find.byKey(_button).hitTestable(), findsOneWidget);
  });
}
