import 'dart:ui' as ui;

import 'package:flux_ui/flux_ui.dart';
import 'package:flux_ui/src/bar_menu_anchor.dart';
import 'package:flux_ui/src/bar_variable_blur.dart';
import 'package:flutter/rendering.dart'
    show BackdropFilterLayer, ClipRectLayer, RenderRepaintBoundary;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'support.dart';

Finder get _grip => find.byWidgetPredicate(
  (w) => w is SizedBox && w.width == 36 && w.height == 5,
);
Finder get _title => find.text('筛选话题');
Finder get _shell => find.byType(FluxSheetScaffold);

Widget _host({
  FluxBarBackground headerBackground = FluxBarBackground.blur,
  bool reduced = false,
  bool rtl = false,
  bool blur = true,
  bool highContrast = false,
  VoidCallback? onBuild,
  ValueChanged<bool>? onRevealChanged,
  Widget? sheet,
  BorderRadius? displayCorners,
  double scale = 1,
  double keyboard = 0,
  FluxShapes shapes = const FluxShapes(),
}) => WidgetsApp(
  color: testTheme.colors.surface,
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context)
        .copyWith(
          reduceMotion: reduced,
          highContrast: highContrast,
          textScaler: TextScaler.linear(scale),
          viewInsets: EdgeInsets.only(bottom: keyboard),
        )
        .applyDisplayCornerRadii(displayCorners),
    child: BlurSettingsScope(
      settings: BlurSettings(enabled: blur),
      child: FluxTheme(
        data: testTheme.copyWith(shapes: shapes),
        child: child!,
      ),
    ),
  ),
  home: Directionality(
    textDirection: rtl ? TextDirection.rtl : TextDirection.ltr,
    child: Align(
      alignment: Alignment.bottomCenter,
      child: SizedBox(
        width: 360,
        child:
            sheet ??
            FluxResizableSheet(
              title: '筛选话题',
              headerBackground: headerBackground,
              onRevealChanged: onRevealChanged,
              actions: [
                FluxButton(
                  variant: FluxButtonVariant.plain,
                  onPressed: () {},
                  child: const Text('重置'),
                ),
              ],
              footer: const SizedBox(
                height: 56,
                child: Center(child: Text('应用')),
              ),
              builder: (context, expand) {
                onBuild?.call();
                return Column(
                  children: [
                    FluxButton(onPressed: expand, child: const Text('更多')),
                    for (int i = 0; i < 20; i++)
                      SizedBox(height: 48, child: Text('条件 $i')),
                  ],
                );
              },
            ),
      ),
    ),
  ),
);

Color? _surface(WidgetTester tester) => tester
    .widget<FluxSurface>(
      find.descendant(of: _shell, matching: find.byType(FluxSurface)).first,
    )
    .color;

void main() {
  testWidgets('面板顶栏下缘逐渐恢复条纹对比度，外溢区仍由正文接收点击', (tester) async {
    final key = GlobalKey();
    var taps = 0;
    await tester.pumpWidget(
      RepaintBoundary(
        key: key,
        child: _host(
          sheet: FluxResizableSheet(
            initiallyExpanded: true,
            title: '选择',
            builder: (_, _) => GestureDetector(
              onTap: () => taps++,
              child: SizedBox(
                height: 1400,
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: List.generate(
                    80,
                    (i) => Expanded(
                      child: ColoredBox(
                        color: i.isEven
                            ? FluxSwatches.black
                            : FluxSwatches.white,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final scroll = tester.widget<CustomScrollView>(
      find.byType(CustomScrollView),
    );
    scroll.controller!.jumpTo(168);
    await tester.pumpAndSettle();
    final header = tester.getRect(find.byType(FluxSheetHeader));
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final data = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final bytes = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return bytes!;
    });
    int contrast(int delta) {
      final y = header.bottom.floor() + delta;
      final start =
          y * boundary.size.width.toInt() + header.center.dx.floor() + 36;
      final red = [
        for (int i = 0; i < 24; i++) data!.getUint8((start + i) * 4),
      ];
      red.sort();
      return red.last - red.first;
    }

    expect(contrast(-9), lessThan(contrast(-2)));
    expect(contrast(-2), lessThan(contrast(4)));
    expect(contrast(7), closeTo(contrast(10), 5));
    expect(contrast(10), greaterThan(240));
    await tester.tapAt(header.bottomCenter + const Offset(0, 3));
    await tester.pump();
    expect(taps, 1);
  });

  testWidgets('滚入磨砂标题后上角仍透出背景，底边铺满且标题内侧不漏色', (tester) async {
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(key: key, child: _host()));
    await tester.pumpAndSettle();
    await tester.tap(_title);
    await tester.pumpAndSettle();
    final sheet = tester.getRect(_shell);
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    Future<void> checkCorners() async {
      expect(tester.getRect(_shell), sheet);
      final bytes = await tester.runAsync(() async {
        final image = await boundary.toImage();
        final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        image.dispose();
        return data!;
      });
      int pixel(double x, double y) => bytes!.getUint32(
        (y.floor() * boundary.size.width.toInt() + x.floor()) * 4,
      );
      final outer = pixel(sheet.left - 3, sheet.top + 1);
      for (final x in [sheet.left + 1, sheet.right - 2]) {
        expect(pixel(x, sheet.top + 1), outer);
        expect(pixel(x, sheet.top + 42), isNot(outer));
        expect(pixel(x, sheet.bottom - 2), isNot(outer));
      }
      expect(pixel(sheet.center.dx, sheet.top + 1), isNot(outer));
    }

    await checkCorners();
    final list = tester.widget<CustomScrollView>(find.byType(CustomScrollView));
    list.controller!.jumpTo(list.controller!.position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsOneWidget);
    // 软件渲染可能保留所有祖先裁切。另验滤镜自身的范围，以覆盖切换绘制目标的引擎。
    final filter = tester.widget<BackdropFilter>(find.byType(BackdropFilter));
    final clip = tester.widget<ClipRSuperellipse>(
      find.byWidgetPredicate(
        (w) => w is ClipRSuperellipse && w.child == filter,
      ),
    );
    final corners = tester
        .widget<FluxSheetScaffold>(_shell)
        .borderRadius!
        .resolve(TextDirection.ltr);
    expect(
      clip.borderRadius,
      BorderRadius.only(topLeft: corners.topLeft, topRight: corners.topRight),
    );
    await checkCorners();
    list.controller!.jumpTo(0);
    await tester.pumpAndSettle();
    expect(find.byType(BackdropFilter), findsNothing);
    await checkCorners();
  });

  testWidgets('半透明标题保留遮色和定位空间，不需要模糊或模糊开关', (tester) async {
    await tester.pumpWidget(
      _host(headerBackground: FluxBarBackground.translucent, blur: false),
    );
    await tester.pumpAndSettle();
    await tester.tap(_title);
    await tester.pumpAndSettle();
    final header = tester.getRect(find.byType(FluxSheetHeader));
    expect(
      tester.getTopLeft(find.text('更多')).dy,
      greaterThanOrEqualTo(header.bottom),
    );
    final target = find.text('条件 9');
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(target).dy,
      greaterThanOrEqualTo(header.bottom - .01),
    );
    expect(find.byType(BackdropFilter), findsNothing);
    final tint = find.descendant(
      of: find.byType(FluxBarSurface),
      matching: find.byWidgetPredicate(
        (w) => w is ColoredBox && w.color.a > 0 && w.color.a < 1,
      ),
    );
    // 标题预留两侧的操作边距，底色则覆盖整张面板的宽度。
    final sheet = tester.getRect(_shell);
    expect(
      tester.getRect(tint),
      Rect.fromLTRB(sheet.left, header.top, sheet.right, header.bottom),
    );
  });

  testWidgets('内容滚入标题后渐变延伸至栏下，自动定位避开吸顶区，回到顶部释放滤镜', (tester) async {
    void expectEdges(bool visible) {
      final groups = tester.renderObjectList<RenderBarMenuAnchor>(
        find.byType(BarMenuAnchor),
      );
      expect(groups, hasLength(2));
      for (final group in groups) {
        final edge = group.surface.shape as FluxEdgeBorder;
        expect(edge.side.color.a > 0, visible);
        expect(group.surface.color!.a, greaterThan(0));
      }
    }

    await tester.pumpWidget(_host(scale: 1.5));
    await tester.pumpAndSettle();
    await tester.tap(_title);
    await tester.pumpAndSettle();
    final background = find.byType(BackdropFilter);
    expect(background, findsNothing);
    expectEdges(false);
    final header = tester.getRect(find.byType(FluxSheetHeader));
    final target = find.text('条件 9');
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(target).dy,
      greaterThanOrEqualTo(header.bottom - .01),
    );
    expect(background, findsOneWidget);
    expectEdges(true);
    expect(
      tester.getRect(background).bottom,
      closeTo(header.bottom + BarVariableBlur.extensionBelow, .01),
    );
    final controller = tester
        .widget<CustomScrollView>(find.byType(CustomScrollView))
        .controller!;
    controller.jumpTo(0);
    await tester.pumpAndSettle();
    expect(background, findsNothing);
    expectEdges(false);
  });

  testWidgets('大圆角按主题缩放和封顶，仅全宽面板使用设备半径', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    tester.view.display.devicePixelRatio = 1;
    tester.view.display.size = tester.view.physicalSize;
    addTearDown(tester.view.reset);
    addTearDown(tester.view.display.reset);
    Future<BorderRadius> preview(FluxShapes shapes) async {
      await tester.pumpWidget(
        _host(shapes: shapes, displayCorners: BorderRadius.circular(58)),
      );
      await tester.pumpAndSettle();
      return tester
          .widget<FluxSheetScaffold>(_shell)
          .borderRadius!
          .resolve(TextDirection.ltr);
    }

    final regular = await preview(const FluxShapes());
    expect(regular.topLeft.x, 36);
    expect(regular.bottomLeft.x, 50);
    final compact = await preview(const FluxShapes(scale: .6));
    expect(compact.topLeft.x, closeTo(21.6, .001));
    expect(compact.bottomLeft.x, 30);
    expect(
      await preview(const FluxShapes(scale: .2, max: 3)),
      BorderRadius.circular(3),
    );
    tester.view.physicalSize = const Size(390, 780);
    tester.view.display.size = tester.view.physicalSize;
    expect(await preview(const FluxShapes()), BorderRadius.circular(36));
  });

  testWidgets('长列表直接接管滚动，来回切换高度保留阅读位置和按需构建', (tester) async {
    var built = 0;
    var listBuilds = 0;
    await tester.pumpWidget(
      _host(
        sheet: FluxResizableSheet.scrollable(
          title: const Text('目录'),
          builder: (_, scroll) {
            listBuilds++;
            return ListView.builder(
              controller: scroll,
              itemExtent: 48,
              itemCount: 1000,
              itemBuilder: (_, index) {
                built++;
                return Text('章节 $index');
              },
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    final list = find.byType(ListView);
    final controller = tester.widget<ListView>(list).controller!;
    final title = find.text('目录');
    final initial = tester.getRect(_shell);
    final count = listBuilds;
    expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
    expect(find.byType(Scrollable), findsOneWidget);
    expect(find.byType(SingleChildScrollView), findsNothing);
    expect(tester.getCenter(title).dx, closeTo(initial.center.dx, .01));
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(tester.getRect(_shell).height, greaterThan(initial.height));
    controller.jumpTo(48 * 150);
    await tester.pumpAndSettle();
    final filter = tester.layers.whereType<BackdropFilterLayer>().single;
    final clip = filter.parent! as ClipRectLayer;
    expect(clip.clipRect!.height, BarVariableBlur.detailSpan);
    expect(clip.clipRect!.width, tester.getSize(list).width);
    expect(find.text('章节 150'), findsOneWidget);
    await tester.tap(_grip);
    await tester.pumpAndSettle();
    expect(tester.getRect(_shell), initial);
    expect(controller.offset, 48 * 150);
    expect(listBuilds, count);
    expect(built, lessThan(100));
    controller.jumpTo(0);
    await tester.pumpAndSettle();
    expect(tester.layers.whereType<BackdropFilterLayer>(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('左右操作宽度不同时标题与拖柄仍然居中，反向布局镜像操作区', (tester) async {
    for (final rtl in [false, true]) {
      await tester.pumpWidget(_host(rtl: rtl));
      await tester.pumpAndSettle();
      final center = tester.getCenter(_shell).dx;
      expect(tester.getCenter(_title).dx, closeTo(center, .01));
      expect(tester.getCenter(_grip).dx, closeTo(center, .01));
      final start = tester.getCenter(find.byType(FluxIconButton)).dx;
      final end = tester.getCenter(find.text('重置')).dx;
      expect(start, rtl ? greaterThan(center) : lessThan(center));
      expect(end, rtl ? lessThan(center) : greaterThan(center));
    }
  });

  testWidgets('标题栏的次要操作共享底色，图标独立响应，正文按钮不受影响', (tester) async {
    const first = ValueKey('first');
    const last = ValueKey('last');
    final pressed = <int>[];
    await tester.pumpWidget(
      _host(
        sheet: FluxSheetScaffold(
          title: '通知',
          showDragHandle: false,
          expandToFill: true,
          actions: [
            FluxIconButton(
              key: first,
              icon: const Text('读'),
              onPressed: () => pressed.add(1),
            ),
            FluxIconButton(
              key: last,
              icon: const Text('全'),
              onPressed: () => pressed.add(2),
            ),
          ],
          child: FluxButton(
            variant: FluxButtonVariant.plain,
            onPressed: () {},
            child: const Text('正文'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final header = find.byType(FluxSheetHeader);
    final backgrounds = find.descendant(
      of: header,
      matching: find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is ShapeDecoration &&
            (w.decoration as ShapeDecoration).color ==
                testTheme.colorScheme.surfaceContainerHigh.withValues(
                  alpha: .8,
                ),
      ),
    );
    final a = tester.getRect(find.byKey(first));
    final b = tester.getRect(find.byKey(last));
    final group = backgrounds
        .evaluate()
        .map((e) => tester.getRect(find.byWidget(e.widget)))
        .singleWhere((r) => r.contains(a.center) && r.contains(b.center));
    expect(group.height, testTheme.density.minTarget);
    expect(
      group.height,
      tester.getSize(find.byType(FluxBarActionGroup).first).height,
    );
    expect(a.right, lessThanOrEqualTo(b.left));
    expect(tester.getCenter(find.text('通知')).dx, tester.getCenter(_shell).dx);
    await tester.tap(find.byKey(first));
    await tester.tap(find.byKey(last));
    expect(pressed, [1, 2]);
    final theme = FluxButtonTheme.maybeOf(tester.element(find.text('正文')));
    expect(theme?.plain?.backgroundColor, isNull);
  });

  testWidgets('预览内缩，大尺寸保留顶部留白、圆角和拖柄，底边平滑贴合', (tester) async {
    await tester.pumpWidget(_host(shapes: const FluxShapes(max: 12)));
    await tester.pumpAndSettle();
    FluxSheetScaffold shell() => tester.widget<FluxSheetScaffold>(_shell);
    BorderRadius corners() => shell().borderRadius!.resolve(TextDirection.ltr);
    final preview = tester.getRect(_shell);
    expect(_surface(tester), testTheme.colorScheme.surface);
    expect(corners(), BorderRadius.circular(12));
    final grip = tester.getRect(_grip);
    final titleOffset = tester.getCenter(_title).dy - preview.top;
    final gesture = await tester.startGesture(grip.center);
    await gesture.moveBy(const Offset(0, -120));
    await tester.pump();
    expect(corners().topLeft.x, 12);
    expect(corners().bottomRight.x, 12);
    expect(_surface(tester), testTheme.colorScheme.surface);
    expect(find.byType(BackdropFilter), findsNothing);
    await gesture.moveBy(const Offset(0, -200));
    await gesture.up();
    await tester.pumpAndSettle();
    final large = tester.getRect(_shell);
    expect(large.top, inExclusiveRange(0, preview.top));
    expect(large.left, lessThan(preview.left));
    expect(large.bottom, greaterThan(preview.bottom));
    expect(corners(), const BorderRadius.vertical(top: Radius.circular(12)));
    expect(_surface(tester), testTheme.colorScheme.surface);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(tester.getRect(_grip).size, grip.size);
    expect(tester.getCenter(_title).dy - large.top, titleOffset);
    await tester.tap(_grip);
    await tester.pumpAndSettle();
    expect(tester.getRect(_shell), preview);
    expect(corners(), BorderRadius.circular(12));
    expect(_surface(tester), testTheme.colorScheme.surface);
    expect(find.byType(BackdropFilter), findsNothing);
  });

  testWidgets('模糊开关与高对比度下预览均使用实色表面', (tester) async {
    for (final host in [
      _host(),
      _host(blur: false),
      _host(highContrast: true),
    ]) {
      await tester.pumpWidget(host);
      await tester.pumpAndSettle();
      expect(_surface(tester), testTheme.colorScheme.surface);
      expect(_grip.hitTestable(), findsOneWidget);
      expect(find.byType(BackdropFilter), findsNothing);
    }
  });

  testWidgets('拉出一行才请求后续内容，越过门槛后反向再上拉只请求一次', (tester) async {
    final reveals = <bool>[];
    await tester.pumpWidget(_host(onRevealChanged: reveals.add));
    await tester.pumpAndSettle();
    final g = await tester.startGesture(tester.getCenter(_grip));
    await g.moveBy(const Offset(0, -32));
    await tester.pump();
    expect(reveals, isEmpty);
    await g.moveBy(const Offset(0, -48));
    await tester.pump();
    expect(reveals, [true]);
    await g.moveBy(const Offset(0, 50));
    await tester.pump();
    await g.moveBy(const Offset(0, -100));
    await tester.pump();
    expect(reveals, [true]);
    await g.cancel();
    await tester.pumpAndSettle();
    await tester.tap(_grip);
    await tester.pumpAndSettle();
    expect(reveals, [true, false, true]);
  });

  testWidgets('中途反向和取消保留水平拖柄，正文不随帧重建', (tester) async {
    int builds = 0;
    await tester.pumpWidget(_host(onBuild: () => builds++));
    await tester.pumpAndSettle();
    final original = tester.getRect(_shell);
    final grip = tester.getRect(_grip);
    final count = builds;
    final g = await tester.startGesture(grip.center);
    await g.moveBy(const Offset(0, -28));
    await tester.pump();
    await g.moveBy(const Offset(0, -92));
    await tester.pump();
    final raised = tester.getTopLeft(_shell).dy;
    expect(raised, lessThan(original.top - 80));
    expect(tester.getRect(_grip).size, grip.size);
    await g.moveBy(const Offset(0, 35));
    await tester.pump();
    expect(tester.getTopLeft(_shell).dy, greaterThan(raised));
    expect(tester.getRect(_grip).size, grip.size);
    await g.cancel();
    await tester.pumpAndSettle();
    expect(tester.getRect(_shell), original);
    expect(tester.getRect(_grip), grip);
    expect(builds, count);
  });

  testWidgets('正文滚动不影响顶栏和拖柄，标题可通过键盘收起', (tester) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();
    final rect = tester.getRect(_shell);
    await tester.tap(find.text('更多'));
    await tester.pumpAndSettle();
    final grip = tester.getRect(_grip);
    expect(tester.getTopLeft(_shell).dy, lessThan(rect.top));
    final title = tester.getRect(_title);
    await tester.drag(find.text('条件 4'), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(tester.getRect(_title), title);
    expect(tester.getRect(_grip), grip);
    Focus.of(tester.element(_title)).requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(tester.getRect(_shell), rect);
  });

  testWidgets('从正文上划先展开，回拉时先滚动正文再收起面板', (tester) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();
    final preview = tester.getRect(_shell);
    await tester.drag(find.text('条件 0'), const Offset(0, -320));
    await tester.pumpAndSettle();
    final large = tester.getRect(_shell);
    expect(large.top, lessThan(preview.top));
    await tester.drag(find.text('条件 2'), const Offset(0, -140));
    await tester.pumpAndSettle();
    final scroller = tester
        .widget<CustomScrollView>(
          find.descendant(of: _shell, matching: find.byType(CustomScrollView)),
        )
        .controller!;
    expect(scroller.offset, greaterThan(60));
    final pull = await tester.startGesture(large.center);
    await pull.moveBy(const Offset(0, 35));
    await tester.pump();
    expect(tester.getRect(_shell), large);
    await pull.moveBy(Offset(0, scroller.offset));
    await tester.pump();
    await pull.moveBy(const Offset(0, 205));
    await tester.pump();
    expect(tester.getTopLeft(_shell).dy, greaterThan(large.top));
    await pull.up();
    await tester.pumpAndSettle();
    expect(tester.getRect(_shell), preview);
  });

  testWidgets('窄窗大字和键盘收紧高度后仍能用顶栏和底部操作', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 560);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(scale: 1.7, keyboard: 270));
    await tester.pumpAndSettle();
    final heading = tester.element(_title);
    expect(DefaultTextStyle.of(heading).maxLines, 1);
    expect(DefaultTextStyle.of(heading).softWrap, isFalse);
    final header = tester.getRect(find.byType(FluxSheetHeader));
    expect(
      header.height,
      lessThanOrEqualTo(
        FluxSheetHeader.heightOf(heading, showDragHandle: true),
      ),
    );
    expect(
      tester.getSize(_title).height,
      lessThanOrEqualTo(FluxSpacing.touchTarget),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('应用').hitTestable(), findsOneWidget);
    expect(_title.hitTestable(), findsOneWidget);
    expect(find.text('更多').hitTestable(), findsOneWidget);
    expect(tester.getBottomRight(_shell).dy, lessThanOrEqualTo(290));
  });

  testWidgets('键盘将两档合为一档时仍保留拖柄，停用切档，回收键盘后恢复原档', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 560);
    addTearDown(tester.view.reset);
    Future<void> show(double keyboard) async {
      await tester.pumpWidget(_host(keyboard: keyboard));
      await tester.pumpAndSettle();
      expect(_grip, findsOneWidget);
      final header = tester.getRect(find.byType(FluxSheetHeader));
      expect(
        tester.getTopLeft(find.text('更多')).dy,
        greaterThanOrEqualTo(header.bottom),
      );
    }

    await show(0);
    final preview = tester.getRect(_shell);
    await tester.tap(_grip);
    await tester.pumpAndSettle();
    final expanded = tester.getRect(_shell);
    final grip = tester.getRect(_grip);
    expect(expanded.top, lessThan(preview.top));
    await show(280);
    final single = tester.getRect(_shell);
    expect(single.top, expanded.top);
    expect(tester.getRect(_grip), grip);
    final header = tester.widget<FluxSheetHeader>(find.byType(FluxSheetHeader));
    expect(header.onToggle, isNull);
    expect(header.expanded, isNull);
    await tester.drag(_grip, const Offset(0, 42));
    await tester.pumpAndSettle();
    expect(tester.getRect(_shell), single);
    await show(0);
    expect(tester.getRect(_shell), expanded);
    await tester.tap(_grip);
    await tester.pumpAndSettle();
    await show(280);
    expect(tester.getRect(_shell), single);
    await show(0);
    expect(tester.getRect(_shell), preview);
  });

  testWidgets('横屏键盘只剩一小段可用空间时主操作可以随正文滚到', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(660, 390);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_host(keyboard: 225));
    await tester.pumpAndSettle();
    expect(_grip, findsOneWidget);
    expect(find.text('更多').hitTestable(), findsOneWidget);
    await tester.ensureVisible(find.text('应用'));
    await tester.pumpAndSettle();
    expect(find.text('应用').hitTestable(), findsOneWidget);
    expect(_title.hitTestable(), findsOneWidget);
  });

  testWidgets('空列表可拖动，手动收回预览后键盘开合不会裁掉操作区', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 560);
    addTearDown(tester.view.reset);
    Future<void> show(double keyboard) async {
      await tester.pumpWidget(
        _host(
          keyboard: keyboard,
          sheet: FluxResizableSheet.scrollable(
            title: const Text('标签'),
            footer: const SizedBox(
              height: 56,
              child: Center(child: Text('保存')),
            ),
            builder: (_, scroll) => FluxSheetPlaceholder(
              controller: scroll,
              child: const Text('暂无内容'),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    await show(0);
    final start = tester.getRect(_shell);
    await tester.drag(_grip, const Offset(0, -220));
    await tester.pumpAndSettle();
    expect(tester.getRect(_shell).top, lessThan(start.top));
    await tester.tap(_grip);
    await tester.pumpAndSettle();
    expect(tester.getRect(_shell), start);
    for (final inset in [120.0, 270.0, 300.0, 270.0, 120.0, 0.0]) {
      await show(inset);
      expect(find.text('保存').hitTestable(), findsOneWidget);
      expect(tester.getRect(_shell).bottom, lessThanOrEqualTo(560 - inset));
    }
    expect(tester.getRect(_shell), start);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自带滚动视口的面板在横屏键盘上方保留操作栏和列表', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(660, 390);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      _host(
        keyboard: 210,
        sheet: FluxResizableSheet.scrollable(
          title: const Text('模型'),
          footer: const SizedBox(height: 56, child: Center(child: Text('保存'))),
          builder: (_, scroll) => ListView.builder(
            controller: scroll,
            itemExtent: 48,
            itemCount: 100,
            itemBuilder: (_, index) => Text('条目 $index'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(Scrollable), findsOneWidget);
    expect(find.text('保存').hitTestable(), findsOneWidget);
    expect(tester.getBottomLeft(find.text('保存')).dy, lessThan(180));
    expect(
      tester.getSize(find.byType(ListView)).height,
      greaterThanOrEqualTo(48),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('减弱动态时，点按两档的拖柄直接切换高度', (tester) async {
    await tester.pumpWidget(_host(reduced: true));
    await tester.pumpAndSettle();
    final preview = tester.getRect(_shell);
    await tester.tap(_grip);
    await tester.pump();
    expect(tester.getTopLeft(_shell).dy, lessThan(preview.top));
    await tester.tap(_grip);
    await tester.pump();
    expect(tester.getRect(_shell), preview);
  });
}
