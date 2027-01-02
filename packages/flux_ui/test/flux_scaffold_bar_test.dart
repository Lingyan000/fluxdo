import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flux_ui/src/bar_blur_host.dart';
import 'package:flux_ui/src/bar_menu_anchor.dart';
import 'package:flux_ui/src/bar_variable_blur.dart';

import 'support.dart';

class _KeptTab extends StatefulWidget {
  const _KeptTab({required this.child});

  final Widget child;

  @override
  State<_KeptTab> createState() => _KeptTabState();
}

class _KeptTabState extends State<_KeptTab> with AutomaticKeepAliveClientMixin {
  @override
  bool get wantKeepAlive => true;

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return widget.child;
  }
}

void main() {
  for (final platform in [
    TargetPlatform.windows,
    TargetPlatform.macOS,
    TargetPlatform.linux,
  ]) {
    testWidgets('$platform 窄栏保持左对齐和实色，滚动只改变底线', (tester) async {
      final controller = ScrollController();
      addTearDown(controller.dispose);
      const label = Text('章节');
      double? inset;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: const MediaQueryData(size: Size(360, 720)),
            child: FluxTheme(
              data: testTheme,
              child: FluxAdaptiveScope(
                platform: platform,
                input: FluxInput.desktop,
                child: FluxScaffold(
                  appBar: const FluxPageBar(title: label),
                  scrollBody: (top) {
                    inset = top;
                    return ListView(
                      controller: controller,
                      children: const [SizedBox(height: 2000)],
                    );
                  },
                ),
              ),
            ),
          ),
        ),
      );
      final bar = find.byType(FluxBarSurface);
      final line = find.descendant(
        of: bar,
        matching: find.byWidgetPredicate(
          (w) =>
              w is DecoratedBox &&
              w.decoration is BoxDecoration &&
              (w.decoration as BoxDecoration).border != null,
        ),
      );
      final initial = tester.getTopLeft(find.byWidget(label));
      expect(initial.dx, lessThan(40));
      for (final y in [0.0, 120.0, 0.0]) {
        controller.jumpTo(y);
        await tester.pumpAndSettle();
        expect(inset, 0);
        expect(tester.getTopLeft(find.byWidget(label)), initial);
        expect(line, y == 0 ? findsNothing : findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
        final surface = tester.widget<FluxBarSurface>(bar);
        expect(surface.mode, FluxBarBackground.solid);
        expect(surface.elevation, 0);
      }
    });
  }

  testWidgets('桌面插画随主题切换，只给首层操作组半强度高光，滚动不改变栏底', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    const title = Text('最新');
    const detail = Text('详情');
    Future<void> show({
      bool scene = true,
      bool contrast = false,
      bool primary = true,
      Color? color,
      TargetPlatform platform = TargetPlatform.windows,
    }) async {
      await tester.pumpWidget(
        progressHost(
          MediaQuery(
            data: MediaQueryData(
              size: const Size(800, 600),
              highContrast: contrast,
            ),
            child: FluxAdaptiveScope(
              platform: platform,
              input: FluxInput.desktop,
              child: PageBackgroundScope(
                backgroundBuilder: (_) =>
                    ColoredBox(color: testTheme.colors.page),
                transparentContent: false,
                child: FluxPageBarScene(
                  enabled: scene,
                  child: FluxScaffold(
                    appBar: FluxPageBar(
                      primary: primary,
                      backgroundMode: FluxBarBackground.solid,
                      backgroundColor: color,
                      leading: const Text('返回'),
                      title: title,
                      actions: const [Text('搜索'), Text('更多')],
                    ),
                    body: ListView(
                      controller: controller,
                      children: const [
                        SizedBox(
                          height: 1200,
                          child: FluxScaffold(
                            appBar: FluxPageBar(title: detail),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show();
    final anchor = find.byType(BarMenuAnchor);
    final groups = tester
        .renderObjectList<RenderBarMenuAnchor>(anchor)
        .toList();
    expect(groups, hasLength(2));
    final context = tester.element(find.byWidget(title));
    final line = find.descendant(
      of: find.byWidgetPredicate((w) => w is FluxPageBar && w.title == title),
      matching: find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).border != null,
      ),
    );
    for (final offset in [0.0, 80.0, 0.0]) {
      controller.jumpTo(offset);
      await tester.pumpAndSettle();
      expect(line, offset == 0 ? findsNothing : findsOneWidget);
      expect(find.byType(PageBackdrop), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
      expect(FluxBarSurface.edgeProgressOf(context), 0);
      expect(
        FluxBarSurface.edgeProgressOf(
          tester.element(find.byWidget(detail)),
          action: true,
        ),
        0,
      );
      for (final group in groups) {
        final edge = group.surface.shape as FluxEdgeBorder;
        final full = FluxEdgeBorder.resolve(
          context,
          borderRadius: edge.borderRadius,
        );
        expect(edge.side.color.a, closeTo(full.side.color.a / 2, .001));
      }
    }
    await show(scene: false);
    expect(find.byType(PageBackdrop), findsNothing);
    expect(
      tester.renderObjectList<RenderBarMenuAnchor>(anchor),
      orderedEquals(groups),
    );
    for (final group in groups) {
      expect((group.surface.shape as FluxEdgeBorder).side.color.a, 0);
    }
    await show(color: testTheme.colors.panel);
    expect(find.byType(PageBackdrop), findsNothing);
    await show(contrast: true);
    expect(find.byType(PageBackdrop), findsNothing);
    await show(primary: false);
    expect(find.byType(PageBackdrop), findsNothing);
    await show(platform: TargetPlatform.android);
    expect(find.byType(PageBackdrop), findsNothing);
  });

  testWidgets('无着色器与非全宽视口沿用相同的栏底渐隐范围，首行仍可点击', (tester) async {
    for (final enabled in [false, true]) {
      for (final bar in <PreferredSizeWidget>[
        const FluxPageBar(title: Text('通知')),
        const FluxAppBar(title: Text('日志')),
      ]) {
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        var tapped = false;
        await tester.pumpWidget(
          progressHost(
            BarBlurScope(
              enabled: enabled,
              program: null,
              child: SizedBox(
                width: 340,
                height: 500,
                child: FluxScaffold(
                  key: ObjectKey(scroll),
                  appBar: bar,
                  scrollBody: (top) => ListView(
                    controller: scroll,
                    padding: EdgeInsets.only(top: top),
                    children: [
                      GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => tapped = true,
                        child: const SizedBox(height: 1000),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
        scroll.jumpTo(60);
        await tester.pumpAndSettle();
        final edge = tester.getRect(find.byWidget(bar)).bottomCenter;
        final filter = find.byType(BackdropFilter);
        expect(filter, findsOneWidget, reason: '${bar.runtimeType}, host=$enabled');
        expect(
          tester.getRect(filter).bottom - edge.dy,
          BarVariableBlur.extensionBelow,
        );
        await tester.tapAt(edge + const Offset(0, 2));
        expect(tapped, isTrue);
      }
    }
  });

  testWidgets('首页切换透明和模糊时，普通顶栏高光随材质进退，底色和操作组不变', (tester) async {
    Future<void> show(FluxBarBackground? mode) => tester.pumpWidget(
      progressHost(
        FluxPageBar(
          backgroundColor: FluxSwatches.transparent,
          backgroundMode: mode,
          actions: const [Text('搜索'), Text('更多')],
        ),
      ),
    );

    await show(null);
    final anchor = find.byType(BarMenuAnchor);
    final group = tester.renderObject<RenderBarMenuAnchor>(anchor);
    final color = group.surface.color;
    double alpha() => (group.surface.shape as FluxEdgeBorder).side.color.a;
    expect(color!.a, greaterThan(0));
    expect(alpha(), 0);
    await show(FluxBarBackground.blur);
    await tester.pump(const Duration(milliseconds: 48));
    final rising = alpha();
    expect(rising, greaterThan(0));
    await tester.pumpAndSettle();
    expect(alpha(), greaterThan(rising));
    await show(null);
    await tester.pumpAndSettle();
    expect(alpha(), 0);
    expect(tester.renderObject(anchor), same(group));
    expect(group.surface.color, color);
  });

  testWidgets('折叠栏透明内层同步外层高光，实色内层独立，移出栏位后不常亮', (tester) async {
    const action = FluxBarActionGroup(child: Text('更多'));
    Future<void> show(FluxBarBackground mode) => tester.pumpWidget(
      progressHost(
        FluxBarSurface(
          mode: mode,
          child: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              action,
              FluxPageBar(
                backgroundColor: FluxSwatches.transparent,
                actions: [Text('更多')],
              ),
              FluxAppBar(
                backgroundMode: FluxBarBackground.solid,
                title: Text('标题'),
                actions: [Text('更多')],
              ),
            ],
          ),
        ),
      ),
    );

    List<double> edges() => [
      for (final group in tester.renderObjectList<RenderBarMenuAnchor>(
        find.byType(BarMenuAnchor),
      ))
        (group.surface.shape as FluxEdgeBorder).side.color.a,
    ];
    await show(FluxBarBackground.solid);
    expect(edges(), [0, 0, 0]);
    await show(FluxBarBackground.blur);
    for (final ms in [38, 77, 140]) {
      await tester.pump(Duration(milliseconds: ms));
      final values = edges();
      expect(values.first, greaterThan(0));
      expect(values, [values.first, values.first, 0]);
    }
    await tester.pumpWidget(progressHost(action));
    expect(edges(), [0]);
  });

  testWidgets('分段吸顶只采样一次，切页后按各列表位置恢复轨道和模糊', (tester) async {
    final controller = FluxTabController(length: 2, vsync: tester);
    addTearDown(controller.dispose);
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final storage = PageStorageBucket();
    await tester.pumpWidget(
      progressHost(
        PageStorage(
          bucket: storage,
          child: SizedBox(
            width: 390,
            height: 500,
            child: FluxScaffold(
              appBar: FluxPageBar(
                title: const Text('设置'),
                leading: const Text('返回'),
                actions: const [Text('搜索'), Text('更多')],
                bottom: FluxTabBar.segmented(
                  controller: controller,
                  tabs: const [
                    FluxTab(text: '连接'),
                    FluxTab(text: '诊断'),
                  ],
                ),
              ),
              scrollBody: (top) => DirectionalTabBarView(
                controller: controller,
                children: [
                  for (int i = 0; i < 2; i++)
                    ListView(
                      key: PageStorageKey(i),
                      controller: i == 0 ? scroll : null,
                      padding: EdgeInsets.only(top: top + 12),
                      children: const [SizedBox(height: 1200)],
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final track = find.descendant(
      of: find.byType(FluxTabBar),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is DecoratedBox &&
            widget.decoration is ShapeDecoration &&
            (widget.decoration as ShapeDecoration).shape is FluxEdgeBorder,
      ),
    );
    double edge() {
      final decoration = tester.widget<DecoratedBox>(track).decoration;
      final alpha = ((decoration as ShapeDecoration).shape as FluxEdgeBorder)
          .side
          .color
          .a;
      final groups = tester.renderObjectList<RenderBarMenuAnchor>(
        find.byType(BarMenuAnchor),
      );
      expect(groups, hasLength(2));
      for (final group in groups) {
        expect((group.surface.shape as FluxEdgeBorder).side.color.a, alpha);
        expect(group.surface.color!.a, greaterThan(0));
      }
      return alpha;
    }

    final bounds = tester.getRect(track);
    expect(bounds.size, const Size(366, 40));
    expect(tester.getSize(find.byType(FluxTabBar)).height, 48);
    expect(edge(), 0);
    expect(find.byType(BackdropFilter), findsNothing);
    scroll.jumpTo(160);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 64));
    final opening = edge();
    expect(opening, greaterThan(0));
    scroll.jumpTo(0);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(edge(), inExclusiveRange(0, opening));
    scroll.jumpTo(160);
    await tester.pumpAndSettle();
    expect(tester.getRect(track), bounds);
    expect(edge(), greaterThan(opening));
    expect(find.byType(BackdropFilter), findsOneWidget);
    // 轨道外侧的留白也属于该段热区。
    await tester.tapAt(bounds.topRight + const Offset(-5, -2));
    await tester.pumpAndSettle();
    expect(controller.index, 1);
    expect(edge(), 0);
    expect(find.byType(BackdropFilter), findsNothing);
    final drag = await tester.startGesture(
      tester.getCenter(find.byType(DirectionalTabBarView)),
    );
    for (final dx in [12.0, 24.0, 90.0, 140.0]) {
      await drag.moveBy(Offset(dx, 0));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await drag.up();
    await tester.pumpAndSettle();
    expect(controller.index, 0);
    expect(scroll.offset, 160);
    expect(tester.getRect(track), bounds);
    expect(find.byType(BackdropFilter), findsOneWidget);
    scroll.jumpTo(0);
    await tester.pumpAndSettle();
    expect(edge(), 0);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  for (final reduceMotion in [false, true]) {
    testWidgets('跨栏直达保留各页位置，后台滚动不改变当前顶栏，减少动态=$reduceMotion', (tester) async {
      final tabs = FluxTabController(length: 3, vsync: tester, initialIndex: 2);
      addTearDown(tabs.dispose);
      final first = ScrollController();
      final last = ScrollController(initialScrollOffset: 120);
      addTearDown(first.dispose);
      addTearDown(last.dispose);
      final storage = PageStorageBucket();
      final contentHeight = ValueNotifier(1200.0);
      addTearDown(contentHeight.dispose);
      await tester.pumpWidget(
        progressHost(
          MediaQuery(
            data: MediaQueryData(disableAnimations: reduceMotion),
            child: PageStorage(
              bucket: storage,
              child: SizedBox(
                width: 390,
                height: 500,
                child: FluxScaffold(
                  appBar: const FluxPageBar(title: Text('通知')),
                  scrollBody: (top) => DirectionalTabBarView(
                    controller: tabs,
                    children: [
                      for (final scroll in [first, null, last])
                        _KeptTab(
                          child: scroll == null
                              ? const SizedBox.shrink()
                              : ListView(
                                  controller: scroll,
                                  padding: EdgeInsets.only(top: top),
                                  children: [
                                    ValueListenableBuilder<double>(
                                      valueListenable: contentHeight,
                                      builder: (_, height, _) =>
                                          SizedBox(height: height),
                                    ),
                                  ],
                                ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      final blur = find.byType(BackdropFilter);
      await tester.pumpAndSettle();
      expect(blur, findsOneWidget);
      tabs.animateTo(0);
      await tester.pumpAndSettle();
      expect(blur, findsNothing);
      tabs.animateTo(2);
      await tester.pumpAndSettle();
      expect(last.offset, 120);
      expect(blur, findsOneWidget);
      tabs.animateTo(1);
      await tester.pumpAndSettle();
      expect(blur, findsNothing);
      // 保活页仍会发出滚动通知，更新各自的记录，空页不受影响。
      first.jumpTo(80);
      await tester.pumpAndSettle();
      expect(blur, findsNothing);
      tabs.index = 0;
      await tester.pumpAndSettle();
      expect(blur, findsOneWidget);
      last.jumpTo(0);
      await tester.pumpAndSettle();
      expect(blur, findsOneWidget);
      tabs.index = 2;
      await tester.pumpAndSettle();
      expect(blur, findsNothing);
      tabs.index = 0;
      await tester.pumpAndSettle();
      expect(blur, findsOneWidget);
      contentHeight.value = 40;
      await tester.pumpAndSettle();
      expect(first.offset, 0);
      expect(blur, findsNothing);
    });
  }

  testWidgets('普通横向分页和搜索各自保留顶栏状态', (tester) async {
    final pages = PageController(initialPage: 1, keepPage: false);
    final list = ScrollController(initialScrollOffset: 90);
    final results = ScrollController();
    addTearDown(pages.dispose);
    addTearDown(list.dispose);
    addTearDown(results.dispose);
    Future<void> show(bool searching) async {
      await tester.pumpWidget(
        progressHost(
          FluxScaffold(
            appBar: FluxPageBar(
              mode: searching
                  ? FluxPageBarMode.search
                  : FluxPageBarMode.standard,
              title: const Text('搜索'),
            ),
            scrollBody: (top) => Stack(
              children: [
                Offstage(
                  offstage: searching,
                  child: DirectionalPageView(
                    controller: pages,
                    children: [
                      const SizedBox.shrink(),
                      _KeptTab(
                        child: ListView(
                          controller: list,
                          padding: EdgeInsets.only(top: top),
                          children: const [SizedBox(height: 1500)],
                        ),
                      ),
                    ],
                  ),
                ),
                if (searching)
                  ListView(
                    controller: results,
                    padding: EdgeInsets.only(top: top),
                    children: const [SizedBox(height: 1500)],
                  ),
              ],
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    final blur = find.byType(BackdropFilter);
    await show(false);
    expect(blur, findsOneWidget);
    await show(true);
    expect(blur, findsNothing);
    results.jumpTo(80);
    await tester.pumpAndSettle();
    expect(blur, findsOneWidget);
    results.jumpTo(0);
    await show(false);
    expect(blur, findsOneWidget);
    pages.jumpToPage(0);
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    pages.jumpToPage(1);
    await tester.pumpAndSettle();
    expect(blur, findsOneWidget);
  });

  testWidgets('滚动顶栏只在有内容时采样，首项、刷新起点和末项不随材质变化', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var hits = 0;
    var builds = 0;
    double? offset;
    const item = ValueKey('first');
    Future<void> show({
      bool enabled = true,
      bool highContrast = false,
      FluxBarBackground? mode,
      bool paged = false,
      bool bare = false,
    }) async {
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: MediaQuery(
            data: MediaQueryData(
              padding: const EdgeInsets.only(top: 27),
              highContrast: highContrast,
            ),
            child: BlurSettingsScope(
              settings: BlurSettings(enabled: enabled),
              child: FluxTheme(
                data: testTheme,
                child: FluxBarTheme(
                  data: FluxBarStyle(backgroundMode: mode),
                  child: FluxScaffold(
                    appBar: bare
                        ? null
                        : const FluxPageBar(
                            title: Text('标题'),
                            actions: [Text('操作')],
                            bottom: PreferredSize(
                              preferredSize: Size.fromHeight(32),
                              child: SizedBox(height: 32),
                            ),
                          ),
                    scrollBody: (top) {
                      builds++;
                      offset = top;
                      final list = ListView.builder(
                        controller: controller,
                        itemExtent: 64,
                        padding: EdgeInsets.only(top: top + 12),
                        itemCount: 32,
                        itemBuilder: (_, index) => GestureDetector(
                          key: index == 0 ? item : null,
                          behavior: HitTestBehavior.opaque,
                          onTap: () => hits++,
                          child: Text('row $index'),
                        ),
                      );
                      return paged
                          ? DirectionalPageView(children: [list])
                          : list;
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    const top = 27.0 + 56 + 32;
    double alpha() {
      final group = tester.renderObject<RenderBarMenuAnchor>(
        find.byType(BarMenuAnchor),
      );
      return (group.surface.shape as FluxEdgeBorder).side.color.a;
    }

    await show();
    expect(alpha(), 0);
    expect(offset, top);
    expect(tester.getTopLeft(find.byKey(item)).dy, top + 12);
    expect(find.byType(BackdropFilter), findsNothing);
    final last = controller.position.maxScrollExtent;
    final before = builds;
    controller.jumpTo(50);
    await tester.pumpAndSettle();
    expect(alpha(), greaterThan(0));
    expect(find.byType(BackdropFilter), findsOneWidget);
    expect(tester.getTopLeft(find.byKey(item)).dy, top + 12 - 50);
    await tester.tapAt(const Offset(30, top - 6));
    expect(hits, 0);
    await tester.tapAt(const Offset(30, top + 10));
    expect(hits, 1);
    controller.jumpTo(55);
    await tester.pumpAndSettle();
    expect(builds, before);
    for (final option in [0, 1, 2]) {
      await show(
        enabled: option != 0,
        highContrast: option == 1,
        mode: option == 2 ? FluxBarBackground.solid : null,
      );
      expect(offset, 0);
      expect(controller.offset, 55);
      expect(controller.position.maxScrollExtent, last);
      expect(find.byType(BackdropFilter), findsNothing);
      if (option != 1) expect(alpha(), 0);
    }
    controller.jumpTo(0);
    await show(mode: FluxBarBackground.translucent);
    expect(alpha(), 0);
    expect(offset, top);
    expect(find.byType(BackdropFilter), findsNothing);
    await show(paged: true);
    controller.jumpTo(120);
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
    controller.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);
    await show(bare: true);
    expect(offset, 0);
    expect(tester.getTopLeft(find.byKey(item)).dy, 12);
  });
}
