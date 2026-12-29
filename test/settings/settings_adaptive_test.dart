import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/widgets/settings/settings_presentation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _window(TargetPlatform platform, FluxDensity targets) => AppWindow(
  theme: FluxThemeData.standard(platform: platform, density: targets),
  home: Builder(
    builder: (context) => SettingsPresentation.withDensity(
      context,
      ListView(
        children: const [
          SizedBox(height: 180),
          Center(child: FluxButton(onPressed: null, child: Text('测试'))),
          SizedBox(height: 1200),
        ],
      ),
    ),
  ),
);

void main() {
  for (final mode in FluxBarBackground.values) {
    testWidgets('设置分段随大标题滚到栏下，短页不额外滚走正文 · ${mode.name}', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 740);
      tester.view.padding = const FakeViewPadding(top: 32);
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        AppWindow(
          theme: FluxThemeData.standard(
            platform: TargetPlatform.android,
            extensions: [FluxBarStyle(backgroundMode: mode)],
          ),
          home: FluxDefaultTabController(
            length: 2,
            child: SettingsScaffold(
              title: '网络设置',
              bottom: const FluxTabBar.segmented(
                tabs: [
                  FluxTab(text: '连接'),
                  FluxTab(text: '诊断'),
                ],
              ),
              scrollBody: (inset) => DirectionalTabBarView(
                children: [
                  for (final name in ['甲', '乙'])
                    ListView(
                      key: PageStorageKey(name),
                      padding: EdgeInsets.only(top: inset + 12),
                      children: [
                        Text(name),
                        if (name == '乙') const SizedBox(height: 1200),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final bar = find.byType(FluxPageBar);
      final segment = find.byType(FluxTabBar);
      void expectUnifiedBar() {
        final surface = find.byType(FluxBarSurface);
        expect(surface, findsOneWidget);
        expect(find.semantics.byLabel('网络设置'), findsOne);
        expect(find.ancestor(of: segment, matching: bar), findsOneWidget);
        expect(
          tester.getBottomLeft(surface).dy,
          closeTo(tester.getBottomLeft(segment).dy, .01),
        );
      }

      expectUnifiedBar();
      const top = 32 + FluxPageBar.standardHeight;
      final start = tester.getTopLeft(segment).dy;
      expect(start, greaterThan(top));
      expect(
        tester.getTopLeft(find.text('甲')).dy,
        tester.getBottomLeft(segment).dy + 12,
      );
      await tester.drag(find.text('甲'), const Offset(0, -220));
      await tester.pumpAndSettle();
      expectUnifiedBar();
      expect(tester.widget<FluxPageBar>(bar).scrolledUnder!.value, isFalse);
      expect(tester.getTopLeft(segment).dy, closeTo(top, 1));
      expect(
        tester.getTopLeft(find.text('甲')).dy,
        closeTo(tester.getBottomLeft(segment).dy + 12, 1),
      );
      await tester.tap(find.text('诊断'));
      await tester.pumpAndSettle();
      expect(find.text('乙').hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(segment).dy, closeTo(top, 1));
      await tester.drag(find.text('乙'), const Offset(0, -160));
      await tester.pumpAndSettle();
      expectUnifiedBar();
      expect(
        tester.widget<FluxBarSurface>(find.byType(FluxBarSurface)).mode,
        mode,
      );
      expect(tester.widget<FluxPageBar>(bar).scrolledUnder!.value, isTrue);
      await tester.tap(find.text('连接'));
      await tester.pumpAndSettle();
      expect(tester.widget<FluxPageBar>(bar).scrolledUnder!.value, isFalse);
      await tester.tap(find.text('诊断'));
      await tester.pumpAndSettle();
      expect(tester.widget<FluxPageBar>(bar).scrolledUnder!.value, isTrue);
      await tester.dragFrom(const Offset(120, 300), const Offset(0, 350));
      await tester.pumpAndSettle();
      expectUnifiedBar();
      expect(tester.getTopLeft(segment).dy, closeTo(start, 1));
    });
  }

  testWidgets('固定正文的连接页在展开和吸顶时均可切换分段，正文只避让一次', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 740);
    tester.view.padding = const FakeViewPadding(top: 32);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      AppWindow(
        theme: FluxThemeData.standard(
          platform: TargetPlatform.android,
          extensions: const [FluxBarStyle(toolbarHeight: 60)],
        ),
        home: FluxDefaultTabController(
          length: 2,
          child: SettingsScaffold(
            title: '网络连接',
            bottom: const FluxTabBar.segmented(
              tabs: [
                FluxTab(text: '连接'),
                FluxTab(text: 'DNS'),
              ],
            ),
            body: DirectionalTabBarView(
              children: [
                for (final name in ['请求记录', '缓存记录'])
                  ListView(children: [Text(name)]),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final bar = find.byType(FluxPageBar);
    final tabs = find.byType(FluxTabBar);
    void checkBody(String label) {
      expect(find.ancestor(of: tabs, matching: bar), findsOneWidget);
      expect(
        tester.getTopLeft(find.text(label)).dy,
        tester.getBottomLeft(bar).dy,
      );
    }

    checkBody('请求记录');
    await tester.tap(find.text('DNS'));
    await tester.pumpAndSettle();
    checkBody('缓存记录');
    await tester.drag(find.text('缓存记录'), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(tabs).dy, 32 + 60);
    checkBody('缓存记录');
    await tester.tap(find.text('连接'));
    await tester.pumpAndSettle();
    checkBody('请求记录');
  });

  testWidgets('平板接入鼠标只增加锚点能力，移除后恢复，热区和正文宽度稳定', (tester) async {
    await tester.pumpWidget(_window(TargetPlatform.iOS, FluxDensity.touch));
    final context = tester.element(find.byType(FluxButton));
    expect(SettingsPresentation.defaultContentWidthOf(context), isNull);
    expect(SettingsPresentation.of(context).useAnchoredPanel, isFalse);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer();
    await tester.pump();
    expect(SettingsPresentation.of(context).useAnchoredPanel, isTrue);
    expect(FluxTheme.of(context).density, FluxDensity.touch);
    expect(SettingsPresentation.defaultContentWidthOf(context), isNull);
    expect(
      tester.getSize(find.byType(FluxButton)).height,
      greaterThanOrEqualTo(48),
    );
    await mouse.removePointer();
    await tester.pump();
    expect(SettingsPresentation.of(context).useAnchoredPanel, isFalse);
  });

  testWidgets('触摸窄桌面保留键鼠，主题和设置页同时扩大热区', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 740);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _window(TargetPlatform.windows, FluxDensity.compact),
    );
    final context = tester.element(find.byType(FluxButton));
    expect(
      SettingsPresentation.defaultContentWidthOf(context),
      SettingsPresentation.maxContentWidth,
    );
    final position = Scrollable.of(context).position;
    position.jumpTo(125);
    await tester.pump();
    expect(SettingsPresentation.of(context).useAnchoredPanel, isTrue);
    final finger = await tester.startGesture(const Offset(20, 20));
    await tester.pump();
    expect(FluxTheme.of(context).density, FluxDensity.compact);
    await finger.up();
    await tester.pump();
    expect(FluxAdaptive.of(context).input, FluxInput.mixed);
    expect(FluxTheme.of(context).density, FluxDensity.touch);
    expect(Scrollable.of(context).position, same(position));
    expect(position.pixels, 125);
    expect(SettingsPresentation.of(context).useAnchoredPanel, isTrue);
  });
}
