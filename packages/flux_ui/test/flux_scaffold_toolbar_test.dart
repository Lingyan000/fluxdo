import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

const _toolbar = SizedBox(width: 160, height: 56);
const _body = SizedBox.expand();
const _action = SizedBox.square(dimension: 56);
const _safe = EdgeInsets.fromLTRB(12, 24, 20, 30);

Widget _host(
  FluxScaffold page, {
  Size size = const Size(400, 560),
  double keyboard = 0,
  TextDirection direction = TextDirection.ltr,
}) => progressHost(
  Directionality(
    textDirection: direction,
    child: MediaQuery(
      data: MediaQueryData(
        size: size,
        viewPadding: _safe,
        padding: keyboard == 0 ? _safe : _safe.copyWith(bottom: 0),
        viewInsets: EdgeInsets.only(bottom: keyboard),
      ),
      child: SizedBox.fromSize(size: size, child: page),
    ),
  ),
);

void main() {
  testWidgets('工具栏切换时保留滚动位置，末项能滚到工具栏上方并点击', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var taps = 0;
    const last = ValueKey('末项');
    final list = ListView.builder(
      controller: controller,
      itemCount: 40,
      itemExtent: 52,
      itemBuilder: (_, index) => GestureDetector(
        key: index == 39 ? last : null,
        behavior: HitTestBehavior.opaque,
        onTap: () => taps++,
      ),
    );
    Future<void> show(Widget? toolbar) => tester.pumpWidget(
      _host(FluxScaffold(body: list, floatingToolbar: toolbar)),
    );
    await show(null);
    final position = controller.position;
    final extent = position.maxScrollExtent;
    position.jumpTo(150);
    await show(_toolbar);
    expect(controller.position, same(position));
    expect(position.pixels, 150);
    expect(position.viewportDimension, 560);
    final bar = tester.getRect(find.byWidget(_toolbar));
    final viewport = tester.getRect(find.byWidget(list));
    expect(bar.bottom, viewport.bottom - _safe.bottom - FluxSpacing.small);
    expect(bar.center.dx, _safe.deflateRect(viewport).center.dx);
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    expect(tester.getRect(find.byKey(last)).bottom, bar.top);
    await tester.tap(find.byKey(last));
    expect(taps, 1);
    for (final toolbar in [const SizedBox.shrink(), null]) {
      await show(toolbar);
      expect(controller.position, same(position));
      expect(position.maxScrollExtent, extent);
    }
  });

  testWidgets('键盘、底栏与安全区按最大遮挡定位，正文只收到视口内的占位', (tester) async {
    for (final extend in [false, true]) {
      for (final resize in [true, false]) {
        for (final keyboard in [0.0, 220.0]) {
          await tester.pumpWidget(
            _host(
              FluxScaffold(
                extendBody: extend,
                resizeToAvoidBottomInset: resize,
                bottomNavigationBar: const SizedBox(height: 72),
                floatingToolbar: _toolbar,
                scrollBody: (_) => _body,
              ),
              keyboard: keyboard,
            ),
          );
          final page = tester.getRect(find.byType(FluxScaffold));
          final bar = tester.getRect(find.byWidget(_toolbar));
          final body = tester.getRect(find.byWidget(_body));
          final padding = MediaQuery.paddingOf(
            tester.element(find.byWidget(_body)),
          );
          final inset = keyboard > 0 ? keyboard : 72.0;
          expect(bar.bottom, page.bottom - inset - FluxSpacing.small);
          expect(body.bottom - padding.bottom, bar.top);
          final outside = extend ? 0.0 : 72.0;
          expect(
            body.height,
            560 - (resize && keyboard > 0 ? keyboard : outside),
          );
        }
      }
    }
  });

  testWidgets('顶栏显式渐变覆盖实色主题，图文工具栏退场结束后释放占位', (tester) async {
    double? top;
    Future<void> show(bool visible) => tester.pumpWidget(
      FluxBarTheme(
        data: const FluxBarStyle(backgroundMode: FluxBarBackground.solid),
        child: _host(
          FluxScaffold(
            appBar: const FluxAppBar(
              title: Text('已选 2 项'),
              backgroundMode: FluxBarBackground.gradient,
            ),
            scrollBody: (inset) {
              top = inset;
              return _body;
            },
            floatingToolbar: FluxFloatingToolbar(
              visible: visible,
              showLabels: true,
              moreLabel: '更多',
              actions: [
                for (final label in ['分享', '删除'])
                  FluxToolbarAction(
                    label: label,
                    icon: const SizedBox.square(dimension: 24),
                    onPressed: () {},
                  ),
              ],
            ),
          ),
          size: const Size(288, 360),
        ),
      ),
    );
    double padding() =>
        MediaQuery.paddingOf(tester.element(find.byWidget(_body))).bottom;
    await show(true);
    expect(top, tester.getSize(find.byType(FluxAppBar)).height);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(find.text('分享'), findsOneWidget);
    expect(find.text('删除'), findsOneWidget);
    final occupied = padding();
    expect(occupied, _safe.bottom + 8 + 54);
    await show(false);
    expect(padding(), occupied);
    await tester.pumpAndSettle();
    expect(padding(), _safe.bottom);
  });

  testWidgets('侧边工具栏按阅读方向定位在实测上下栏之间，不增加底部占位', (tester) async {
    const top = SizedBox(height: 50);
    const bottom = SizedBox(height: 76);
    for (final direction in TextDirection.values) {
      await tester.pumpWidget(
        _host(
          const FluxScaffold(
            appBar: PreferredSize(
              preferredSize: Size.fromHeight(90),
              child: top,
            ),
            extendBodyBehindAppBar: true,
            bottomNavigationBar: bottom,
            extendBody: true,
            floatingToolbarAlignment: AlignmentDirectional.centerEnd,
            floatingToolbar: _toolbar,
            body: _body,
          ),
          direction: direction,
        ),
      );
      final bar = tester.getRect(find.byWidget(_toolbar));
      final page = tester.getRect(find.byType(FluxScaffold));
      final body = tester.element(find.byWidget(_body));
      final start = tester.getRect(find.byWidget(top)).bottom;
      final end = tester.getRect(find.byWidget(bottom)).top;
      expect(bar.center.dy, (start + end) / 2);
      if (direction == TextDirection.ltr) {
        expect(bar.right, page.right - _safe.right - FluxSpacing.medium);
      } else {
        expect(bar.left, page.left + _safe.left + FluxSpacing.medium);
      }
      expect(MediaQuery.paddingOf(body).bottom, 76);
    }
  });

  testWidgets('工具栏与悬浮按钮可同时操作，窄窗和横屏都在安全区内', (tester) async {
    for (final size in [
      const Size(400, 560),
      const Size(220, 320),
      const Size(360, 150),
    ]) {
      for (final direction in TextDirection.values) {
        await tester.pumpWidget(
          _host(
            const FluxScaffold(
              floatingActionButton: _action,
              floatingToolbar: _toolbar,
              body: _body,
            ),
            size: size,
            direction: direction,
          ),
        );
        final bar = tester.getRect(find.byWidget(_toolbar));
        final button = tester.getRect(find.byWidget(_action));
        final safe = _safe.deflateRect(
          tester.getRect(find.byType(FluxScaffold)),
        );
        expect(bar.isEmpty, isFalse);
        expect(bar.intersect(safe), bar);
        expect(bar.overlaps(button), isFalse);
        if (size.width == 400) expect(bar.bottom, button.bottom);
        if (size.width == 220) expect(bar.bottom, lessThan(button.top));
      }
    }
  });
}
