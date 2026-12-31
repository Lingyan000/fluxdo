import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

Widget _host(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(
      size: Size(800, 600),
      padding: EdgeInsets.only(top: 24),
    ),
    child: FluxTheme(
      data: testTheme.copyWith(platform: TargetPlatform.android),
      child: ScrollConfiguration(
        behavior: const FluxScrollBehavior(),
        child: Navigator(
          initialRoute: '/detail',
          onGenerateRoute: (settings) => PageRouteBuilder<void>(
            settings: settings,
            pageBuilder: (_, _, _) =>
                settings.name == '/' ? const Text('首页') : child,
          ),
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('恢复折叠位置时立即启用顶栏模糊，切换偏好不改变滚动位置', (tester) async {
    final controller = ScrollController(initialScrollOffset: 160);
    addTearDown(controller.dispose);
    final enabled = ValueNotifier(true);
    addTearDown(enabled.dispose);
    await tester.pumpWidget(
      _host(
        ValueListenableBuilder<bool>(
          valueListenable: enabled,
          builder: (context, blur, child) => BlurSettingsScope(
            settings: BlurSettings(enabled: blur),
            child: child!,
          ),
          child: CustomScrollView(
            controller: controller,
            slivers: const [
              FluxSliverBar.large(
                backgroundMode: FluxBarBackground.blur,
                title: Text('标题'),
                expandedContent: Text('摘要'),
              ),
              SliverToBoxAdapter(child: SizedBox(height: 1800)),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final filter = find.byType(BackdropFilter);
    final back = find.byType(FluxIconButton);
    final initial = tester.getRect(back);
    expect(find.text('标题'), findsOneWidget);
    expect(filter, findsOneWidget);
    for (final blur in [false, true]) {
      enabled.value = blur;
      await tester.pumpAndSettle();
      expect(filter, blur ? findsOneWidget : findsNothing);
      expect(tester.getRect(back), initial);
      expect(controller.offset, 160);
    }
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('首页'), findsOneWidget);
  });

  testWidgets('Android 触底时只拉伸正文，吸顶标题和工具栏保持原位', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    await tester.pumpWidget(
      _host(
        CustomScrollView(
          controller: controller,
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: const [
            FluxSliverBar.large(title: Text('徽章')),
            SliverToBoxAdapter(child: SizedBox(height: 1800)),
            SliverToBoxAdapter(
              child: SizedBox(key: ValueKey('tail'), height: 60),
            ),
          ],
        ),
      ),
    );
    controller.jumpTo(controller.position.maxScrollExtent);
    await tester.pumpAndSettle();
    final title = find.text('徽章');
    final bar = find.byType(FluxPageBar);
    final back = find.byType(FluxIconButton);
    final button = tester.getRect(back);
    final before = tester.getRect(bar);
    final label = tester.getCenter(title);
    final tail = find.byKey(const ValueKey('tail'));
    final end = tester.getRect(tail);
    final drag = await tester.startGesture(const Offset(320, 500));
    await drag.moveBy(const Offset(0, -48));
    await drag.moveBy(const Offset(0, -180));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getRect(bar), before);
    expect(tester.getCenter(title), label);
    expect(tester.getRect(back), button);
    expect(tester.getRect(tail).top, lessThan(end.top));
    await drag.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(bar), before);
    expect(tester.getRect(tail), end);
  });

  testWidgets('在展开区起手可折叠和刷新，吸顶后返回按钮仍可点击', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var refreshes = 0;
    var tapped = false;
    final page = FluxRefreshIndicator(
      triggerDistance: 100,
      onRefresh: () async {
        refreshes++;
      },
      child: CustomScrollView(
        controller: controller,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          const FluxSliverBar.large(
            title: Text('标题'),
            expandedContent: Center(child: Text('摘要')),
          ),
          SliverToBoxAdapter(
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => tapped = true,
              child: const SizedBox(height: 1800),
            ),
          ),
        ],
      ),
    );
    await tester.pumpWidget(_host(page));
    await tester.pumpAndSettle();
    expect(find.byType(Scrollable), findsOneWidget);
    final back = find.byType(FluxIconButton);
    final initial = tester.getRect(back);
    final summary = find.text('摘要');
    await tester.drag(summary, const Offset(0, 180));
    await tester.pumpAndSettle();
    expect(refreshes, 1);
    await tester.drag(summary, const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(100));
    expect(summary, findsNothing);
    expect(tester.getRect(back), initial);
    await tester.tap(find.text('标题'));
    await tester.pumpAndSettle();
    expect(tapped, isFalse);
    await tester.tap(back);
    await tester.pumpAndSettle();
    expect(find.text('首页'), findsOneWidget);
    expect(tapped, isFalse);
  });
}
