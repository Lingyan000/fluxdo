import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/src/segment_track.dart';

import 'support.dart';

void main() {
  testWidgets('导航分段跟随主题标记，高对比度和表单分段保留原滑块', (tester) async {
    final tabs = FluxTabController(length: 2, vsync: tester);
    addTearDown(tabs.dispose);
    final theme = testTheme.copyWith(
      extensions: [
        FluxNavigationStyle(
          indicatorColor: testTheme.colors.accent,
          indicatorShape: const CircleBorder(),
        ),
      ],
    );
    Future<SegmentIndicatorPainter> show(
      Widget child, {
      bool highContrast = false,
    }) async {
      await tester.pumpWidget(
        progressHost(
          MediaQuery(
            data: MediaQueryData(highContrast: highContrast),
            child: FluxTheme(data: theme, child: child),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final track = find.byWidgetPredicate(
        (w) => w is CustomPaint && w.painter is SegmentIndicatorPainter,
      );
      return tester.widget<CustomPaint>(track).painter!
          as SegmentIndicatorPainter;
    }

    final bar = FluxTabBar.segmented(
      controller: tabs,
      tabs: const [
        FluxTab(text: '最新'),
        FluxTab(text: '热门'),
      ],
    );
    final marker = await show(bar);
    expect(marker.shape, isA<CircleBorder>());
    expect(marker.color, testTheme.colors.accent);
    final accessible = await show(bar, highContrast: true);
    expect(
      (accessible.shape as RoundedSuperellipseBorder).side,
      isNot(BorderSide.none),
    );
    final control = await show(
      FluxSegmentedControl<int>(
        selected: 0,
        onSelected: (_) {},
        items: const [
          FluxSegment(value: 0, label: '浅色'),
          FluxSegment(value: 1, label: '深色'),
        ],
      ),
    );
    expect(control.shape, isA<RoundedSuperellipseBorder>());
    expect(control.color, isNot(testTheme.colors.accent));
  });

  testWidgets('桌面分段按内容收窄并居中，长标题、计数与菜单仍有足够空间', (tester) async {
    final tabs = FluxTabController(length: 4, vsync: tester);
    addTearDown(tabs.dispose);
    Future<Rect> show(TargetPlatform platform, {List<double>? minimum}) async {
      await tester.pumpWidget(
        progressHost(
          FluxAdaptiveScope(
            platform: platform,
            input: FluxInput.desktop,
            child: SizedBox(
              width: 760,
              child: FluxTabBar.segmented(
                controller: tabs,
                minimumSegmentWidths: minimum,
                tabs: const [
                  FluxTab(text: '概览'),
                  FluxTab(text: '动态'),
                  FluxTab(text: '徽章'),
                  FluxTab(text: '关于'),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      return tester.getRect(find.byType(SegmentTrack));
    }

    for (final platform in [
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.macOS,
    ]) {
      final rect = await show(platform, minimum: [60, 94, 60, 60]);
      expect(rect.width, 448);
      expect(rect.center.dx, 400);
      expect(
        tester.getCenter(find.text('动态')).dx -
            tester.getCenter(find.text('概览')).dx,
        112,
      );
    }
    expect((await show(TargetPlatform.windows)).width, 448);
    final wide = await show(
      TargetPlatform.windows,
      minimum: [100, 210, 100, 100],
    );
    expect(wide.width, greaterThanOrEqualTo(510));
    expect(find.byType(SingleChildScrollView), findsNothing);
    await tester.tap(find.text('关于'));
    await tester.pumpAndSettle();
    expect(tabs.index, 3);
    expect((await show(TargetPlatform.iOS)).width, 736);
  });

  testWidgets('滑动栏目按文字预留宽度，胶囊与翻页同步且可以反向拖回', (tester) async {
    final tabs = FluxTabController(length: 2, vsync: tester);
    addTearDown(tabs.dispose);
    final radius = testTheme.shapes.borderRadius(FluxShapes.fullThreshold);
    await tester.pumpWidget(
      progressHost(
        FluxTabBar.sliding(
          controller: tabs,
          labels: const ['全部', '文档共建'],
          indicatorColor: testTheme.colors.tonal,
          indicatorShape: RoundedSuperellipseBorder(borderRadius: radius),
        ),
      ),
    );
    final track = find.byWidgetPredicate(
      (widget) =>
          widget is CustomPaint && widget.painter is SegmentIndicatorPainter,
    );
    final paint =
        tester.widget<CustomPaint>(track).painter! as SegmentIndicatorPainter;
    final edges = paint.edges!;
    expect(edges[1], lessThan(edges[2] - edges[1]));
    final first = Rect.fromLTRB(0, 4, edges[1], 36);
    final second = Rect.fromLTRB(edges[1], 4, edges[2], 36);
    final origin = tester.getTopLeft(find.text('文档共建'));
    for (final offset in [0.0, .25, .75, .5, 0.0]) {
      tabs.offset = offset;
      await tester.pump();
      expect(tester.getTopLeft(find.text('文档共建')), origin);
      expect(
        track,
        paints..rsuperellipse(
          rsuperellipse: radius.toRSuperellipse(
            Rect.lerp(first, second, offset)!,
          ),
          color: testTheme.colors.tonal,
        ),
      );
    }
  });

  testWidgets('图文分页按实际栏宽和字号横滚，切页和窗口缩窄时选中项仍可见', (tester) async {
    final tabs = FluxTabController(length: 3, initialIndex: 2, vsync: tester);
    addTearDown(tabs.dispose);
    Future<void> show(double width, {double scale = 1}) async {
      await tester.pumpWidget(
        progressHost(
          MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(scale)),
            child: SizedBox(
              width: width,
              child: FluxTabBar.segmented(
                controller: tabs,
                tabs: const [
                  FluxTab(text: '成员', icon: FluxGlyph(FluxGlyphKind.check)),
                  FluxTab(text: '动态'),
                  FluxTab(text: '权限管理', icon: FluxGlyph(FluxGlyphKind.more)),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(SegmentTrack), findsOneWidget);
      expect(tester.takeException(), isNull);
    }

    final scroll = find.byType(SingleChildScrollView);
    final last = find.text('权限管理');
    await show(420);
    expect(scroll, findsNothing);
    await show(420, scale: 2);
    expect(scroll, findsOneWidget);
    expect(last.hitTestable(), findsOneWidget);
    await show(250, scale: 2);
    expect(
      tester.getRect(last).right,
      lessThanOrEqualTo(tester.getRect(scroll).right),
    );
    await tester.drag(scroll, const Offset(480, 0));
    await tester.pumpAndSettle();
    expect(tabs.index, 2);
    expect(find.text('成员').hitTestable(), findsOneWidget);
    await tester.tap(find.text('成员'));
    await tester.pumpAndSettle();
    expect(tabs.index, 0);
    tabs.index = 2;
    await tester.pumpAndSettle();
    expect(last.hitTestable(), findsOneWidget);
    expect(
      tester.widget<SegmentTrack>(find.byType(SegmentTrack)).position.value,
      2,
    );
    await show(420);
    expect(scroll, findsNothing);
    expect(tabs.index, 2);
  });

  testWidgets('分段标签只在松手后切页，滑块从当前位置吸附，之后仍跟随分页', (tester) async {
    final tabs = FluxTabController(length: 3, vsync: tester);
    addTearDown(tabs.dispose);
    final switches = <int>[];
    tabs.addListener(() {
      if (tabs.indexIsChanging) switches.add(tabs.index);
    });
    await tester.pumpWidget(
      progressHost(
        SizedBox(
          width: 324,
          child: Column(
            children: [
              FluxTabBar.segmented(
                controller: tabs,
                tabs: const [
                  FluxTab(text: '日'),
                  FluxTab(text: '周'),
                  FluxTab(text: '月'),
                ],
              ),
              Expanded(
                child: DirectionalTabBarView(
                  controller: tabs,
                  children: const [Text('本日'), Text('本周'), Text('本月')],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    double position() =>
        tester.widget<SegmentTrack>(find.byType(SegmentTrack)).position.value;
    double? fill() => IconTheme.of(tester.element(find.text('周'))).fill;
    final start = tester.getCenter(find.text('日'));
    final drag = await tester.startGesture(start);
    await drag.moveBy(const Offset(30, 0));
    await drag.moveBy(const Offset(50, 0));
    await tester.pump();
    expect(position(), closeTo(.8, .001));
    expect(fill(), closeTo(.8, .001));
    expect(tabs.index, 0);
    expect(tabs.animation!.value, 0);
    expect(switches, isEmpty);
    final firstPage = tester.getTopLeft(find.text('本日'));
    await drag.up();
    await tester.pump();
    expect(tabs.index, 1);
    expect(position(), closeTo(.8, .001));
    await tester.pump(const Duration(milliseconds: 40));
    expect(position(), inInclusiveRange(.8, 1));
    expect(fill(), closeTo(position(), .001));
    await tester.pumpAndSettle();
    expect(position(), 1);
    expect(switches, [1]);
    expect(tester.getTopLeft(find.text('本周')), firstPage);

    final cancel = await tester.startGesture(tester.getCenter(find.text('周')));
    await cancel.moveBy(const Offset(75, 0));
    await tester.pump();
    expect(position(), closeTo(1.75, .001));
    await cancel.cancel();
    await tester.pumpAndSettle();
    expect(position(), 1);
    expect(switches, [1]);
    tabs.offset = .4;
    await tester.pump();
    expect(position(), closeTo(1.4, .001));
    await tester.tap(find.text('月'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(position(), closeTo(tabs.animation!.value, .001));
    await tester.pumpAndSettle();
    expect(position(), 2);
    expect(switches, [1, 2]);
  });

  testWidgets('标签图标跟随分页进度填充，图文组合和局部覆盖均生效', (tester) async {
    final controller = FluxTabController(length: 3, vsync: tester);
    addTearDown(controller.dispose);
    const first = FluxGlyph(FluxGlyphKind.check);
    const second = FluxGlyph(FluxGlyphKind.more);
    const fixed = FluxGlyph(FluxGlyphKind.check, key: ValueKey('fixed'));
    await tester.pumpWidget(
      progressHost(
        FluxTabBar(
          controller: controller,
          tabs: [
            const FluxTab(child: first),
            const FluxTab(
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  ExcludeSemantics(child: second),
                  Text('动态'),
                ],
              ),
            ),
            FluxTab(
              child: IconTheme.merge(
                data: const IconThemeData(fill: .5),
                child: fixed,
              ),
            ),
          ],
        ),
      ),
    );

    double? fill(Widget icon) =>
        IconTheme.of(tester.element(find.byWidget(icon))).fill;
    expect(fill(first), 1);
    expect(fill(second), 0);
    expect(fill(fixed), .5);

    controller.offset = .25;
    await tester.pump();
    expect(fill(first), .75);
    expect(fill(second), .25);

    controller.index = 1;
    await tester.pump();
    expect(fill(first), 0);
    expect(fill(second), 1);
    expect(fill(fixed), .5);
  });
}
