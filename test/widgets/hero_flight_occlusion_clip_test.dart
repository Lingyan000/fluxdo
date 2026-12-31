import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/widgets/common/hero_image.dart';

void main() {
  testWidgets('中途吸顶的工具栏和折叠顶栏共同遮挡图片时按实际下沿裁剪', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final heroKey = GlobalKey();
    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: CustomScrollView(
            controller: controller,
            slivers: [
              const FluxSliverBar.large(expandedHeight: 140, toolbarHeight: 56),
              const SliverToBoxAdapter(child: SizedBox(height: 80)),
              const FluxPinnedHeader(child: SizedBox(height: 44)),
              SliverToBoxAdapter(child: SizedBox(key: heroKey, height: 200)),
              const SliverToBoxAdapter(child: SizedBox(height: 1200)),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(resolveHeroSourceClipRect(heroKey.currentContext!), isNull);
    controller.jumpTo(200);
    await tester.pump();
    final clip = resolveHeroSourceClipRect(heroKey.currentContext!);
    expect(clip?.top, closeTo(100, 0.5));
  });

  testWidgets('标准 Scaffold.appBar 遮挡图片顶部时自动推导顶栏下沿及局部内缩比例', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);

    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    final heroKey = GlobalKey();

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          appBar: FluxPageBar(toolbarHeight: 56, title: const Text('Title')),
          body: ListView(
            controller: scrollController,
            children: [
              const SizedBox(height: 100),
              HeroImage(
                key: heroKey,
                heroTag: 'top-occluded',
                child: const SizedBox(height: 200, width: 300),
              ),
              const SizedBox(height: 1200),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 初始完全在 AppBar 下方（未遮挡）：走零裁剪快路径返回 null。
    expect(resolveHeroSourceClipRect(heroKey.currentContext!), isNull);
    expect(resolveHeroSourceClipFractions(heroKey.currentContext!), isNull);

    // 向上滚 150px，使 200px 高的图片顶部 50px（25%）滑入 AppBar 背后。
    scrollController.jumpTo(150);
    await tester.pump();

    final clip = resolveHeroSourceClipRect(heroKey.currentContext!);
    expect(clip, isNotNull);
    expect(clip!.top, closeTo(56, 0.5));
    expect(clip.bottom, closeTo(800, 0.5));

    final fractions = resolveHeroSourceClipFractions(heroKey.currentContext!);
    expect(fractions, isNotNull);
    expect(fractions!.top, closeTo(0.25, 0.01));
    expect(fractions.bottom, closeTo(0.0, 0.01));
    expect(fractions.left, closeTo(0.0, 0.01));
    expect(fractions.right, closeTo(0.0, 0.01));
  });

  testWidgets('CustomScrollView + SliverAppBar(pinned: true) 吸顶时自动扣减顶栏高度', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);

    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);
    final heroKey = GlobalKey();

    await tester.pumpWidget(
      AppWindow(
        home: FluxScaffold(
          body: CustomScrollView(
            controller: scrollController,
            slivers: [
              const FluxSliverBar(
                pinned: true,
                expandedHeight: 160,
                toolbarHeight: 56,
                title: Text('Pinned'),
              ),
              SliverToBoxAdapter(
                child: Column(
                  children: [
                    const SizedBox(height: 80),
                    HeroImage(
                      key: heroKey,
                      heroTag: 'sliver-occluded',
                      child: const SizedBox(height: 200, width: 320),
                    ),
                    const SizedBox(height: 1200),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 滚动 220px：SliverAppBar 折叠到 56px 吸顶，图片顶部进入 56px 之下被遮挡。
    scrollController.jumpTo(220);
    await tester.pump();

    final clip = resolveHeroSourceClipRect(heroKey.currentContext!);
    expect(clip, isNotNull);
    expect(clip!.top, closeTo(56, 0.5));
    final fractions = resolveHeroSourceClipFractions(heroKey.currentContext!);
    expect(fractions, isNotNull);
    expect(fractions!.top, greaterThan(0.1));
  });

  testWidgets('HeroClipInsetsScope 显式声明悬浮底栏/顶栏，收起后自动归零走无裁剪路径', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);

    final heroKey = GlobalKey();
    var bottomInset = 64.0;

    await tester.pumpWidget(
      AppWindow(
        home: HeroClipInsetsScope(
          insetsBuilder: () => EdgeInsets.only(bottom: bottomInset),
          child: FluxScaffold(
            appBar: FluxPageBar(toolbarHeight: 56, title: const Text('Topic')),
            body: ListView(
              children: [
                // 视口高 744（56..800）；图片 y: 636..786，底部 50px 被 64px 底栏遮挡。
                const SizedBox(height: 580),
                HeroImage(
                  key: heroKey,
                  heroTag: 'scope-bottom-occluded',
                  child: const SizedBox(height: 150, width: 360),
                ),
                const SizedBox(height: 300),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final clipShown = resolveHeroSourceClipRect(heroKey.currentContext!);
    expect(clipShown, isNotNull);
    expect(clipShown!.bottom, closeTo(736, 0.5));
    final fractions = resolveHeroSourceClipFractions(heroKey.currentContext!);
    expect(fractions, isNotNull);
    expect(fractions!.bottom, closeTo(50 / 150, 0.01));

    // 底栏收起（bottomInset 归零）后：图片完整可见，自动走零裁剪快路径。
    bottomInset = 0.0;
    expect(resolveHeroSourceClipRect(heroKey.currentContext!), isNull);
    expect(resolveHeroSourceClipFractions(heroKey.currentContext!), isNull);
  });

  testWidgets('端到端 Hero 飞行：源图被顶栏遮挡时 pop 飞行中按进度对图像层施加局部内缩裁剪', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    addTearDown(tester.view.reset);

    final nav = GlobalKey<NavigatorState>();
    final scrollController = ScrollController();
    addTearDown(scrollController.dispose);

    await tester.pumpWidget(
      AppWindow(
        navigatorKey: nav,
        home: FluxScaffold(
          appBar: FluxPageBar(toolbarHeight: 56, title: const Text('Title')),
          body: ListView(
            controller: scrollController,
            children: const [
              SizedBox(height: 100),
              HeroImage(
                heroTag: 'e2e-occluded',
                child: SizedBox(
                  height: 200,
                  width: 320,
                  child: ColoredBox(color: FluxSwatches.red),
                ),
              ),
              SizedBox(height: 1200),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 让 200px 高的图片顶部 50px（25%）滚到 AppBar(56px) 背后。
    scrollController.jumpTo(150);
    await tester.pump();

    nav.currentState!.push(
      PageRouteBuilder<void>(
        opaque: false,
        transitionDuration: const Duration(milliseconds: 280),
        reverseTransitionDuration: const Duration(milliseconds: 250),
        pageBuilder: (_, _, _) => FluxScaffold(
          backgroundColor: FluxSwatches.black,
          body: Center(
            child: Hero(
              tag: 'e2e-occluded',
              curve: Curves.easeInQuad,
              reverseCurve: Curves.easeInQuad,
              flightShuttleBuilder: ViewerHeroForeground.wrapFlight(
                (_, _, _, _, _) => const ColoredBox(color: FluxSwatches.red),
              ),
              child: const SizedBox(width: 400, height: 250),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // 触发 pop 推进至中段（t = 0.50，Curves.easeInQuad(0.5) = 0.25，remain = 0.75）：
    // 飞行体自身必须施加局部顶部内缩裁剪（而非全尺寸无裁剪）。
    nav.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 125));

    final shuttleFinder = find
        .descendant(
          of: find.byType(Overlay),
          matching: find.byWidgetPredicate(
            (w) => w is ColoredBox && w.color == FluxSwatches.red,
          ),
        )
        .last;
    RenderObject? clipRenderObject = tester.renderObject(shuttleFinder).parent;
    while (clipRenderObject != null &&
        clipRenderObject.runtimeType.toString() !=
            '_RenderHeroFlightInsetClip') {
      clipRenderObject = clipRenderObject.parent;
    }
    expect(clipRenderObject, isNotNull);
    final shuttleBox = tester.renderObject<RenderBox>(shuttleFinder);
    final remain = 1.0 - Curves.easeInQuad.transform(0.5);
    final expectedTopInset = shuttleBox.size.height * 0.25 * remain;
    expect(
      clipRenderObject!,
      paints..clipRect(
        rect: Rect.fromLTRB(
          0,
          expectedTopInset,
          shuttleBox.size.width,
          shuttleBox.size.height,
        ),
      ),
    );

    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
