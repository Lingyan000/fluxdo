import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

void main() {
  testWidgets('错误字段随折叠区挂载时再聚焦，已关闭的字段不会抢焦点', (tester) async {
    final focus = FocusNode();
    final other = FocusNode();
    addTearDown(focus.dispose);
    addTearDown(other.dispose);
    Widget panel(bool expanded) => Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        children: [
          Focus(focusNode: other, child: const SizedBox()),
          if (expanded) Focus(focusNode: focus, child: const SizedBox()),
        ],
      ),
    );
    await tester.pumpWidget(panel(false));
    fluxFocusInvalidField(focus);
    await tester.pumpWidget(panel(true));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    other.requestFocus();
    await tester.pumpAndSettle();
    await tester.pumpWidget(panel(false));
    await tester.pumpAndSettle();
    fluxFocusInvalidField(focus);
    await tester.pump();
    await tester.pumpWidget(panel(true));
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isFalse);
    expect(other.hasFocus, isTrue);
    fluxFocusInvalidField(focus);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
  });

  testWidgets('提交后让输入框和新增的错误提示都滚入视口，焦点变化时不抢回', (tester) async {
    final focus = FocusNode();
    final scroll = ScrollController();
    final field = GlobalKey<FormFieldState<String>>();
    addTearDown(focus.dispose);
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      WidgetsApp(
        color: const Color(0xff456789),
        pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
          settings: settings,
          pageBuilder: (context, _, _) => builder(context),
        ),
        home: FluxTheme(
          data: FluxThemeData.standard(),
          child: Center(
            child: SizedBox(
              width: 280,
              height: 132,
              child: SingleChildScrollView(
                controller: scroll,
                child: Column(
                  children: [
                    const SizedBox(height: 300),
                    FluxTextFormField(
                      key: field,
                      focusNode: focus,
                      validator: (_) => '请补充网址',
                    ),
                    const SizedBox(height: 300),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
    field.currentState!.validate();
    fluxFocusInvalidField(focus);
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isTrue);
    final viewport = tester.getRect(find.byType(SingleChildScrollView).first);
    expect(
      tester.getTopLeft(find.byKey(field)).dy,
      greaterThanOrEqualTo(viewport.top),
    );
    expect(
      tester.getBottomLeft(find.text('请补充网址')).dy,
      lessThanOrEqualTo(viewport.bottom),
    );
    final offset = scroll.offset;
    fluxFocusInvalidField(focus);
    await tester.pumpAndSettle();
    expect(scroll.offset, closeTo(offset, 0.1));
    focus.unfocus();
    await tester.pumpAndSettle();
    scroll.jumpTo(0);
    fluxFocusInvalidField(focus);
    focus.unfocus();
    await tester.pumpAndSettle();
    expect(focus.hasFocus, isFalse);
    expect(scroll.offset, 0);
  });
}
