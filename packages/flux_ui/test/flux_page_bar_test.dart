import 'package:flux_ui/flux_ui.dart';
import 'package:flux_ui/src/bar_menu_anchor.dart';
import 'package:flux_ui/src/bar_variable_blur.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Widget _host(
  FluxPageBar bar, {
  TextDirection direction = TextDirection.ltr,
  bool reduceMotion = false,
  bool highContrast = false,
}) => Directionality(
  textDirection: direction,
  child: MediaQuery(
    data: MediaQueryData(
      padding: const EdgeInsets.only(top: 32),
      textScaler: const TextScaler.linear(1.6),
      reduceMotion: reduceMotion,
      highContrast: highContrast,
    ),
    child: FluxTheme(
      data: testTheme,
      child: Center(
        child: SizedBox(
          width: 300,
          height: 32 + bar.preferredSize.height,
          child: bar,
        ),
      ),
    ),
  ),
);

const _back = SizedBox.square(dimension: 48);
const _title = '长标题保留一行，左右操作的位置保持稳定';
const _key = ValueKey('操作');

List<ShapeDecoration> _groups(WidgetTester tester) => tester
    .widgetList<DecoratedBox>(find.bySubtype<DecoratedBox>())
    .map((widget) => widget.decoration)
    .whereType<ShapeDecoration>()
    .where((decoration) => decoration.shape is RoundedSuperellipseBorder)
    .toList();

void main() {
  testWidgets('页面、面板和弹层中的常规图标、菜单与文字跟随标题，保留操作状态色', (tester) async {
    final colors = testTheme.colors;
    const title = Text('已选 2 项');
    Widget glyph(String name) =>
        SizedBox.square(key: ValueKey(name), dimension: 16);
    final actions = [
      FluxIconButton(icon: glyph('全选'), onPressed: () {}),
      FluxMenuButton<int>(icon: glyph('菜单'), itemBuilder: (_) => const []),
      FluxIconButton(icon: glyph('筛选'), selected: true, onPressed: () {}),
      FluxIconButton(icon: glyph('禁用'), selected: true, onPressed: null),
      FluxIconButton(icon: glyph('删除'), color: colors.danger, onPressed: () {}),
      FluxButton(
        variant: FluxButtonVariant.plain,
        onPressed: () {},
        child: const Text('编辑'),
      ),
      FluxButton(
        variant: FluxButtonVariant.plain,
        style: FluxButtonStyle.fixed(density: FluxDensity.compact),
        onPressed: () {},
        child: const Text('完成'),
      ),
      const FluxButton(
        variant: FluxButtonVariant.plain,
        onPressed: null,
        child: Text('保存'),
      ),
    ];
    Color? ink(String name) =>
        IconTheme.of(tester.element(find.byKey(ValueKey(name)))).color;
    Color? text(String name) =>
        DefaultTextStyle.of(tester.element(find.text(name))).style.color;
    for (final bar in [
      FluxPageBar(title: title, actions: actions),
      FluxPageBar(title: title, actions: actions, groupActions: false),
      FluxAppBar(title: title, actions: actions),
      FluxSheetHeader(
        title: title,
        actions: actions,
        showCloseButton: true,
        showDragHandle: true,
      ),
    ]) {
      await tester.pumpWidget(progressHost(bar));
      expect(text('已选 2 项'), colors.foreground);
      expect(ink('全选'), colors.foreground);
      expect(ink('菜单'), colors.foreground);
      expect(text('编辑'), colors.foreground);
      expect(ink('筛选'), colors.selected);
      expect(ink('禁用'), colors.disabled);
      expect(ink('删除'), colors.danger);
      expect(text('完成'), colors.foreground);
      expect(text('保存'), colors.disabled);
    }
  });

  testWidgets('局部顶栏前景优先，实底操作和正文保留自己的前景色', (tester) async {
    final colors = testTheme.colors;
    const glyph = SizedBox.square(dimension: 20, key: ValueKey('返回'));
    await tester.pumpWidget(
      progressHost(
        FluxBarTheme(
          data: FluxBarStyle(iconTheme: IconThemeData(color: colors.accent)),
          child: Column(
            children: [
              FluxPageBar(
                foregroundColor: colors.inverseSurface,
                leading: FluxIconButton(icon: glyph, onPressed: () {}),
                actions: [
                  FluxButton(onPressed: () {}, child: const Text('提交')),
                ],
              ),
              FluxIconButton(
                icon: const SizedBox.square(dimension: 20, key: ValueKey('正文')),
                onPressed: () {},
              ),
            ],
          ),
        ),
      ),
    );
    Color? ink(String name) =>
        IconTheme.of(tester.element(find.byKey(ValueKey(name)))).color;
    expect(ink('返回'), colors.inverseSurface);
    expect(ink('正文'), colors.secondary);
    expect(
      DefaultTextStyle.of(tester.element(find.text('提交'))).style.color,
      colors.onAccent,
    );
  });

  for (final direction in TextDirection.values) {
    test('操作组可逆地连接移动按钮，间距过大时不拉出长线 $direction', () {
      const group = Rect.fromLTWH(2, 2, 92, 44);
      final rtl = direction == TextDirection.rtl;
      final center = Offset(rtl ? 72 : 24, 24);
      final other = Offset(rtl ? 24 : 72, 24);
      Path outline(double progress, double dy) {
        final frame = FluxBarDockFrame(
          extent: 48,
          bounds: Rect.fromCenter(center: Offset(0, dy), width: 48, height: 48),
          progress: progress,
        );
        final path = frame.outline(group, direction);
        expect(path.contains(center + Offset(0, dy)), isTrue);
        expect(path.contains(other), isTrue);
        return path;
      }

      expect(outline(.3, 80).computeMetrics().length, 2);
      var last = 0;
      for (final t in [.2, .4, .6, .8, 1.0]) {
        final path = outline(t, 0);
        expect(path.computeMetrics().length, 1);
        final neck = [
          for (var y = 2.5; y < 46; y++)
            if (path.contains(Offset(48, y))) y,
        ].length;
        expect(neck, greaterThan(last));
        last = neck;
      }
      expect(outline(1, 0).getBounds(), group);
      expect(outline(.6, 12).contains(const Offset(48, 30)), isTrue);
      expect(outline(0, 26).computeMetrics().length, 2);
    });
  }

  testWidgets('阅读栏只在实色吸顶时画分隔线，模糊和分隔线互斥', (tester) async {
    for (final (mode, background, enabled, contrast, line, blur) in [
      (
        FluxPageBarMode.pinned,
        FluxBarBackground.blur,
        true,
        false,
        false,
        true,
      ),
      (
        FluxPageBarMode.pinned,
        FluxBarBackground.blur,
        false,
        false,
        true,
        false,
      ),
      (FluxPageBarMode.pinned, FluxBarBackground.blur, true, true, true, false),
      (
        FluxPageBarMode.pinned,
        FluxBarBackground.solid,
        true,
        false,
        true,
        false,
      ),
      (
        FluxPageBarMode.floating,
        FluxBarBackground.solid,
        true,
        false,
        false,
        false,
      ),
    ]) {
      await tester.pumpWidget(
        BlurSettingsScope(
          settings: BlurSettings(enabled: enabled),
          child: _host(
            FluxPageBar(mode: mode, backgroundMode: background),
            highContrast: contrast,
          ),
        ),
      );
      final surface = tester.widget<FluxBarSurface>(
        find.byType(FluxBarSurface),
      );
      final decoration =
          (surface.child as DecoratedBox).decoration as BoxDecoration;
      expect(
        decoration.border?.bottom,
        line
            ? FluxDivider.regionSideOf(
                tester.element(find.byType(FluxBarSurface)),
              )
            : null,
      );
      expect(find.byType(BackdropFilter), blur ? findsOneWidget : findsNothing);
    }
  });

  testWidgets('同页选择模式只交接前景，快速返回不叠加滤镜，减弱动态时立即切换', (tester) async {
    Future<void> show(bool selecting, {bool reduced = false}) =>
        tester.pumpWidget(
          _host(
            FluxPageBar(
              backgroundMode: FluxBarBackground.blur,
              leading: _back,
              title: const Text('浏览'),
              actions: const [_back],
              toolbarBuilder: (_, line) => FluxBarModeSwitcher(
                child: selecting
                    ? const FluxAppBar(
                        backgroundColor: FluxSwatches.transparent,
                        leading: _back,
                        title: Text('已选'),
                        actions: [_back],
                      )
                    : line,
              ),
            ),
            reduceMotion: reduced,
          ),
        );
    await show(false);
    final filter = tester.element(find.byType(BackdropFilter));
    await show(true);
    await tester.pump(const Duration(milliseconds: 64));
    expect(find.text('浏览'), findsOneWidget);
    expect(find.text('已选'), findsOneWidget);
    expect(tester.element(find.byType(BackdropFilter)), same(filter));
    await show(false);
    await tester.pumpAndSettle();
    expect(find.text('浏览'), findsOneWidget);
    expect(find.text('已选'), findsNothing);
    expect(tester.element(find.byType(BackdropFilter)), same(filter));

    await show(true, reduced: true);
    expect(find.text('浏览'), findsNothing);
    expect(find.text('已选'), findsOneWidget);
    await show(false, reduced: true);
    expect(find.text('已选'), findsNothing);
  });

  testWidgets('两端操作宽度不同时，普通页、阅读页、工具栏和弹框的短标题仍按整栏居中', (tester) async {
    const title = Text('布局');
    const actions = [_back, _back, _back];
    for (final bar in [
      for (final mode in FluxPageBarMode.values)
        if (mode != FluxPageBarMode.search)
          FluxPageBar(
            mode: mode,
            title: title,
            leading: _back,
            actions: actions,
          ),
      const FluxPageBar(title: title, actions: actions),
      const FluxAppBar(title: title, leading: _back, actions: actions),
      const FluxSheetHeader(
        title: title,
        actions: actions,
        showCloseButton: true,
        showDragHandle: true,
      ),
    ]) {
      await tester.pumpWidget(progressHost(SizedBox(width: 400, child: bar)));
      final text = find.text('布局');
      final style = DefaultTextStyle.of(tester.element(text)).style;
      expect(style.fontSize, 17);
      expect(style.fontWeight, FontWeight.w600);
      expect(
        tester.getCenter(text).dx,
        tester.getCenter(find.byWidget(bar)).dx,
      );
    }
  });

  for (final direction in TextDirection.values) {
    ({double start, double end}) gaps(WidgetTester tester, Rect text) {
      final groups = find.byType(FluxBarActionGroup);
      final start = tester.getRect(groups.first);
      final end = tester.getRect(groups.last);
      return direction == TextDirection.rtl
          ? (start: start.left - text.right, end: text.left - end.right)
          : (start: text.left - start.right, end: end.left - text.right);
    }

    const fullWidth = (start: FluxSpacing.small, end: FluxSpacing.small);

    testWidgets('长标题用满两侧操作之间的宽度后才省略 $direction', (tester) async {
      const title = Text(_title);
      const actions = [_back, _back, _back];
      for (final bar in [
        for (final mode in FluxPageBarMode.values)
          if (mode != FluxPageBarMode.search)
            FluxPageBar(
              mode: mode,
              title: title,
              leading: _back,
              actions: actions,
            ),
        const FluxAppBar(title: title, leading: _back, actions: actions),
        const FluxSheetHeader(
          title: title,
          actions: actions,
          showCloseButton: true,
          showDragHandle: true,
        ),
      ]) {
        await tester.pumpWidget(
          progressHost(
            Directionality(
              textDirection: direction,
              child: SizedBox(width: 400, child: bar),
            ),
          ),
        );
        final label = find.byWidget(title);
        expect(gaps(tester, tester.getRect(label)), fullWidth);
        expect(
          tester.renderObject<RenderParagraph>(label).didExceedMaxLines,
          isTrue,
        );
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('同宽页面与底部弹框的标题和两组操作水平对齐 $direction', (tester) async {
      const actions = [_back, _back, _back];
      for (final label in ['布局', '最近浏览', '话题详情页', '最近浏览过的话题', _title]) {
        await tester.pumpWidget(
          progressHost(
            Directionality(
              textDirection: direction,
              child: SizedBox(
                width: 400,
                child: Column(
                  children: [
                    FluxPageBar(
                      leading: _back,
                      title: Text(label),
                      actions: actions,
                    ),
                    FluxSheetScaffold(
                      title: label,
                      actions: actions,
                      showDragHandle: true,
                      child: const SizedBox(height: 40),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
        final headings = find.text(label);
        expect(headings, findsNWidgets(2));
        final page = tester.getRect(headings.first);
        final sheet = tester.getRect(headings.last);
        expect(sheet.left, closeTo(page.left, .01));
        expect(sheet.right, closeTo(page.right, .01));
        expect(sheet.height, closeTo(page.height, .01));
        for (final text in [headings.first, headings.last]) {
          final paragraph = tester.renderObject<RenderParagraph>(text);
          expect(paragraph.maxLines, 1);
          expect(paragraph.softWrap, isFalse);
          expect(paragraph.overflow, TextOverflow.ellipsis);
          if (label == _title) expect(paragraph.didExceedMaxLines, isTrue);
        }
        final groups = find.byType(FluxBarActionGroup);
        for (final i in [0, 1]) {
          expect(
            tester.getCenter(groups.at(i)).dx,
            tester.getCenter(groups.at(i + 2)).dx,
          );
        }
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('短标题居中，中等标题只移动到刚好避开操作组 $direction', (tester) async {
      Future<Rect> show(double width, String title, {double scale = 1}) async {
        await tester.pumpWidget(
          progressHost(
            Directionality(
              textDirection: direction,
              child: MediaQuery(
                data: MediaQueryData(textScaler: TextScaler.linear(scale)),
                child: SizedBox(
                  width: width,
                  child: FluxPageBar(
                    title: Text(title),
                    leading: _back,
                    actions: const [_back, _back, _back],
                  ),
                ),
              ),
            ),
          ),
        );
        return tester.getRect(find.text(title));
      }

      final center =
          tester.view.physicalSize.width / tester.view.devicePixelRatio / 2;
      expect((await show(390, '布局')).center.dx, center);
      const medium = '话题详情页';
      for (final scale in [1.0, 1.6]) {
        final text = await show(400, medium, scale: scale);
        final space = gaps(tester, text);
        expect(
          tester
              .renderObject<RenderParagraph>(find.text(medium))
              .didExceedMaxLines,
          isFalse,
        );
        expect(space.start, greaterThan(FluxSpacing.small));
        expect(space.end, closeTo(FluxSpacing.small, .01));
      }
      for (final (width, scale) in [(390.0, 1.0), (320.0, 1.0), (400.0, 1.6)]) {
        final text = await show(width, _title, scale: scale);
        expect(gaps(tester, text), fullWidth);
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('操作显式预留末端空位时短标题仍居中，长标题用满净宽', (tester) async {
    Future<Rect> show(String title) async {
      await tester.pumpWidget(
        progressHost(
          SizedBox(
            width: 400,
            child: FluxPageBar(
              title: Text(title),
              leading: _back,
              actions: const [_back, _back],
              actionsPadding: const EdgeInsetsDirectional.only(end: 48),
            ),
          ),
        ),
      );
      return tester.getRect(find.text(title));
    }

    final short = await show('布局');
    final bar = tester.getRect(find.byType(FluxPageBar));
    expect(short.center.dx, bar.center.dx);
    final text = await show(_title);
    final groups = find.byType(FluxBarActionGroup);
    expect(bar.right - tester.getRect(groups.last).right, 48);
    expect(text.left - tester.getRect(groups.first).right, FluxSpacing.small);
    expect(tester.getRect(groups.last).left - text.right, FluxSpacing.small);
  });

  testWidgets('按钮外沿保留触控热区，圆形底色收在里面', (tester) async {
    var pressed = false;
    await tester.pumpWidget(
      progressHost(
        FluxPageBar(
          leading: FluxIconButton(
            icon: const FluxGlyph(FluxGlyphKind.back),
            onPressed: () => pressed = true,
          ),
        ),
      ),
    );
    final button = tester.getRect(find.byType(FluxIconButton));
    expect(button.size, const Size.square(48));
    await tester.tapAt(button.centerLeft + const Offset(1, 0));
    await tester.pumpAndSettle();
    expect(pressed, isTrue);
  });

  Finder feedbackOf(Finder button) => find.descendant(
    of: button,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is DecoratedBox &&
          widget.position == DecorationPosition.foreground &&
          widget.decoration is ShapeDecoration,
    ),
  );

  double opacityOf(WidgetTester tester, Finder button) {
    final box = tester.widget<DecoratedBox>(feedbackOf(button));
    return (box.decoration as ShapeDecoration).color!.a;
  }

  testWidgets('顶栏指尖落下立即反馈，快点不延迟操作，取消和禁用不留状态', (tester) async {
    var taps = 0;
    Future<void> show({bool enabled = true, bool reduced = false}) =>
        tester.pumpWidget(
          GestureDetector(
            onHorizontalDragUpdate: (_) {},
            child: _host(
              FluxPageBar(
                actions: [
                  FluxIconButton(
                    icon: const FluxGlyph(FluxGlyphKind.close),
                    onPressed: enabled ? () => taps++ : null,
                  ),
                  FluxIconButton(
                    icon: const FluxGlyph(FluxGlyphKind.more),
                    onPressed: () {},
                  ),
                ],
              ),
              reduceMotion: reduced,
            ),
          ),
        );
    await show();
    final icon = find.byType(FluxIconButton).first;
    final next = find.byType(FluxIconButton).last;
    final rect = tester.getRect(icon);
    final edge = rect.centerLeft + const Offset(1, 0);
    final hold = await tester.startGesture(edge);
    await tester.pump();
    expect(opacityOf(tester, icon), .12);
    expect(opacityOf(tester, next), 0);
    expect(tester.getRect(feedbackOf(icon)), rect.deflate(4));
    expect(taps, 0);
    await tester.pump(const Duration(milliseconds: 250));
    expect(opacityOf(tester, icon), .12);
    await hold.cancel();
    await tester.pump();
    expect(opacityOf(tester, icon), 0);
    expect(taps, 0);

    await tester.tapAt(edge);
    expect(taps, 1);
    await tester.pump();
    expect(opacityOf(tester, icon), .12);
    await tester.pump(const Duration(milliseconds: 40));
    expect(opacityOf(tester, icon), inExclusiveRange(0, .12));
    final drag = await tester.startGesture(edge);
    await tester.pump();
    expect(opacityOf(tester, icon), .12);
    await drag.moveBy(const Offset(36, 0));
    await tester.pump();
    expect(opacityOf(tester, icon), 0);
    await drag.up();
    final again = await tester.startGesture(edge);
    await tester.pump();
    await show(enabled: false);
    expect(opacityOf(tester, icon), 0);
    await again.up();
    await tester.tapAt(edge);
    await tester.pumpAndSettle();
    expect(taps, 1);
    expect(opacityOf(tester, icon), 0);

    await show(reduced: true);
    final reduced = await tester.startGesture(edge);
    await tester.pump();
    expect(opacityOf(tester, icon), .12);
    await reduced.up();
    await tester.pump();
    expect(opacityOf(tester, icon), 0);
    expect(taps, 2);
    expect(tester.getRect(icon), rect);
  });

  testWidgets('弹框文字按钮反馈收在操作组内，热区与文字保持原位', (tester) async {
    await tester.pumpWidget(
      progressHost(
        FluxSheetHeader(
          title: const Text('筛选'),
          showCloseButton: true,
          showDragHandle: true,
          actions: [
            FluxButton(
              variant: FluxButtonVariant.plain,
              onPressed: () {},
              child: const Text('重置'),
            ),
          ],
        ),
      ),
    );
    final button = find.byType(FluxButton);
    final rect = tester.getRect(button);
    await tester.tap(button);
    await tester.pump();
    expect(tester.getRect(button), rect);
    expect(tester.getCenter(find.text('重置')), rect.center);
    expect(
      feedbackOf(button),
      paints..rsuperellipse(
        rsuperellipse: testTheme.shapes
            .borderRadius(FluxShapes.fullThreshold)
            .toRSuperellipse((Offset.zero & rect.size).deflate(2)),
        color: testTheme.colors.foreground.withValues(alpha: .12),
      ),
    );
    await tester.pumpAndSettle();
    expect(opacityOf(tester, button), 0);
  });

  for (final density in FluxDensity.values) {
    testWidgets('同一密度的页面、工具行、弹框共用操作高度和图标间距 $density', (tester) async {
      Widget button() => FluxIconButton(
        icon: const FluxGlyph(FluxGlyphKind.close),
        onPressed: () {},
      );
      final size = density.minTarget;
      for (final bar in [
        for (final mode in FluxPageBarMode.values)
          FluxPageBar(
            mode: mode,
            leading: button(),
            actions: [button(), button()],
          ),
        FluxAppBar(
          title: const Text('布局'),
          leading: button(),
          actions: [button(), button()],
        ),
        FluxSheetHeader(
          title: const Text('布局'),
          actions: [button(), button()],
          showCloseButton: true,
          showDragHandle: true,
        ),
      ]) {
        await tester.pumpWidget(
          progressHost(
            FluxTheme(
              data: testTheme.copyWith(density: density),
              child: SizedBox(width: 320, child: bar),
            ),
          ),
        );
        final groups = find.byType(FluxBarActionGroup);
        expect(groups, findsNWidgets(2));
        final left = tester.getRect(groups.first);
        final right = tester.getRect(groups.last);
        expect(left.size, Size.square(size));
        expect(right.size, Size(size * 2, size));
        expect(left.center.dy, right.center.dy);
        final anchors = find.byType(BarMenuAnchor);
        final diameter = density == FluxDensity.touch ? 44.0 : size;
        final single = tester.renderObject<RenderBarMenuAnchor>(anchors.first);
        final group = tester.renderObject<RenderBarMenuAnchor>(anchors.last);
        expect(single.surface.shape, isA<FluxEdgeBorder>());
        expect(group.surface.shape, single.surface.shape);
        expect((group.surface.shape as FluxEdgeBorder).side.width, .8);
        expect(single.surfaceRect.size, Size.square(diameter));
        expect(group.surfaceRect.size, Size(diameter + size, diameter));
        final icons = find.byType(FluxIconButton);
        expect(tester.getRect(icons.first), left);
        expect(tester.getRect(icons.at(1)), right.topLeft & Size.square(size));
        expect(tester.getRect(icons.last).right, right.right);
        expect(tester.takeException(), isNull);
      }
    });

    testWidgets('单个文字操作随密度留白，禁用不改变热区和文字位置 $density', (tester) async {
      final size = density.minTarget;
      final label = find.text('重置');
      for (final enabled in [true, false]) {
        await tester.pumpWidget(
          progressHost(
            FluxTheme(
              data: testTheme.copyWith(density: density),
              child: SizedBox(
                width: 320,
                child: FluxSheetHeader(
                  title: const Text('筛选话题'),
                  actions: [
                    FluxButton(
                      variant: FluxButtonVariant.plain,
                      onPressed: enabled ? () {} : null,
                      child: const Text('重置'),
                    ),
                  ],
                  showCloseButton: true,
                  showDragHandle: true,
                ),
              ),
            ),
          ),
        );
        final groups = find.byType(FluxBarActionGroup);
        final left = tester.getRect(groups.first);
        final action = tester.getRect(groups.last);
        expect(left.size, Size.square(size));
        expect(action.size, Size(size * 1.5, size));
        expect(tester.getRect(find.byType(FluxButton)), action);
        expect(tester.getCenter(label), action.center);
        expect(action.center.dy, left.center.dy);
        final style = DefaultTextStyle.of(tester.element(label)).style;
        expect(style.fontSize, testTheme.text.rowTitle.fontSize);
        expect(style.fontWeight, FontWeight.normal);
        expect(
          style.color,
          enabled ? testTheme.colors.foreground : testTheme.colors.disabled,
        );
      }
    });
  }

  testWidgets('顶栏文字操作按内容加宽，保留显式样式与混合操作原有密度', (tester) async {
    FluxButton button({FluxButtonStyle? style}) => FluxButton(
      variant: FluxButtonVariant.plain,
      onPressed: () {},
      style: style,
      child: const Text('恢复默认值'),
    );
    Future<void> show(List<Widget> actions) => tester.pumpWidget(
      progressHost(SizedBox(width: 320, child: FluxPageBar(actions: actions))),
    );
    final label = find.text('恢复默认值');
    final group = find.byType(FluxBarActionGroup);
    TextStyle style() => DefaultTextStyle.of(tester.element(label)).style;
    await show([button()]);
    final action = tester.getRect(group);
    final text = tester.getRect(label);
    expect(action.width, greaterThan(action.height * 1.5));
    expect(action.center, text.center);
    expect(text.left - action.left, closeTo(action.height / 3, .01));
    await show([
      button(
        style: FluxButtonStyle.fixed(
          textStyle: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold),
          foregroundColor: testTheme.colors.danger,
          minimumSize: const Size(112, 48),
        ),
      ),
    ]);
    expect(tester.getSize(group).width, 112);
    expect(style().color, testTheme.colors.danger);
    expect(style().fontSize, 12);
    expect(style().fontWeight, FontWeight.bold);
    await show([button(), _back]);
    expect(style().fontSize, testTheme.text.label.fontSize);
    expect(style().color, testTheme.colors.foreground);
    expect(tester.takeException(), isNull);
  });

  testWidgets('仅预留宿主关闭区时不画空胶囊，独立主操作只保留自己的底色', (tester) async {
    await tester.pumpWidget(
      _host(
        const FluxPageBar(actionsPadding: EdgeInsetsDirectional.only(end: 48)),
      ),
    );
    expect(find.byType(FluxBarActionGroup), findsNothing);
    await tester.pumpWidget(
      _host(
        FluxPageBar(
          actions: [FluxButton(onPressed: () {}, child: const Text('完成'))],
        ),
      ),
    );
    expect(_groups(tester).where((d) => (d.color?.a ?? 0) > 0), hasLength(1));
  });

  testWidgets('实色顶栏可以独立开启按钮高光，不采样背景', (tester) async {
    for (final highlight in [false, true, false]) {
      await tester.pumpWidget(
        _host(
          FluxPageBar(
            backgroundMode: FluxBarBackground.solid,
            highlightActions: highlight,
            leading: _back,
          ),
        ),
      );
      await tester.pumpAndSettle();
      final context = tester.element(find.byWidget(_back));
      expect(find.byType(BackdropFilter), findsNothing);
      expect(FluxBarSurface.blurActiveOf(context), isFalse);
      expect(FluxBarSurface.edgeProgressOf(context), highlight ? 1 : 0);
    }
  });

  testWidgets('三种材质保持输入状态，磨砂延伸至栏下渐隐区且不采样前景', (tester) async {
    const field = FluxTextField(key: ValueKey('栏内输入'));
    final scrolled = ValueNotifier(false);
    addTearDown(scrolled.dispose);
    Future<void> show(
      FluxBarBackground mode, {
      bool enabled = true,
      bool contrast = false,
    }) => tester.pumpWidget(
      WidgetsApp(
        color: testTheme.colors.page,
        builder: (_, _) => BlurSettingsScope(
          settings: BlurSettings(enabled: enabled),
          child: _host(
            FluxPageBar(
              backgroundMode: mode,
              mode: FluxPageBarMode.search,
              scrolledUnder: scrolled,
              leading: _back,
              title: field,
              actions: const [SizedBox.square(key: _key, dimension: 48)],
            ),
            highContrast: contrast,
          ),
        ),
      ),
    );
    await show(FluxBarBackground.solid);
    final title = tester.element(find.byWidget(field));
    final bounds = tester.getRect(find.byWidget(_back));
    final bar = tester.getRect(find.byType(FluxPageBar));
    final blur = find.byType(BackdropFilter);
    expect(blur, findsNothing);
    await show(FluxBarBackground.blur);
    expect(blur, findsNothing);
    scrolled.value = true;
    await tester.pump();
    expect(blur, findsOneWidget);
    expect(tester.getRect(find.byType(FluxPageBar)), bar);
    expect(
      tester.getRect(blur),
      Rect.fromLTRB(
        bar.left,
        bar.top,
        bar.right,
        bar.bottom + BarVariableBlur.extensionBelow,
      ),
    );
    expect(
      find.descendant(of: blur, matching: find.byWidget(_back)),
      findsNothing,
    );
    expect(
      find.descendant(of: blur, matching: find.byWidget(field)),
      findsNothing,
    );
    for (final pair in [(false, false), (true, true)]) {
      await show(FluxBarBackground.blur, enabled: pair.$1, contrast: pair.$2);
      expect(blur, findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is ColoredBox && w.color == testTheme.colors.surface,
        ),
        findsWidgets,
      );
    }
    await show(FluxBarBackground.translucent);
    expect(blur, findsNothing);
    final tint = find.byWidgetPredicate(
      (w) => w is ColoredBox && w.color.a > 0 && w.color.a < 1,
    );
    expect(
      find.descendant(of: find.byType(FluxBarSurface), matching: tint),
      findsOneWidget,
    );
    await show(FluxBarBackground.translucent, contrast: true);
    expect(
      find.descendant(of: find.byType(FluxBarSurface), matching: tint),
      findsNothing,
    );
    expect(tester.element(find.byWidget(field)), same(title));
    expect(tester.getRect(find.byWidget(_back)), bounds);
    expect(find.byType(FluxBarActionGroup), findsNWidgets(2));
  });

  for (final direction in TextDirection.values) {
    testWidgets('阅读顶栏切换时命中范围、操作顺序和安全区稳定 $direction', (tester) async {
      var count = 0;
      final action = GestureDetector(
        key: _key,
        behavior: HitTestBehavior.opaque,
        onTap: () => count++,
        child: const SizedBox.square(key: ValueKey('操作内容'), dimension: 48),
      );
      Future<void> show(FluxPageBarMode mode) => tester.pumpWidget(
        _host(
          FluxPageBar(
            mode: mode,
            leading: _back,
            title: const Text(_title),
            actions: [action, const SizedBox(width: 96, height: 48)],
          ),
          direction: direction,
        ),
      );
      await show(FluxPageBarMode.floating);
      final bar = tester.getRect(find.byType(FluxPageBar));
      final back = tester.getRect(find.byWidget(_back));
      final button = tester.getRect(find.byKey(_key));
      expect(back.size, const Size.square(48));
      expect(button.size, back.size);
      expect(back.top, bar.top + 32 + (FluxPageBar.standardHeight - 48) / 2);
      expect(button.top, back.top);
      expect(
        direction == TextDirection.ltr
            ? back.left - bar.left
            : bar.right - back.right,
        12,
      );
      expect(button.center.dx > back.center.dx, direction == TextDirection.ltr);
      expect(
        tester
            .renderObject<RenderParagraph>(find.text(_title))
            .didExceedMaxLines,
        isTrue,
      );
      expect(_groups(tester), hasLength(2));
      final alpha = _groups(tester).first.color!.a;
      expect(alpha, greaterThan(0));
      await show(FluxPageBarMode.pinned);
      await tester.pump(const Duration(milliseconds: 60));
      expect(_groups(tester).first.color!.a, alpha);
      await tester.tapAt(button.topLeft + const Offset(1, 1));
      await tester.pumpAndSettle();
      expect(_groups(tester).first.color!.a, alpha);
      expect(tester.getRect(find.byWidget(_back)), back);
      expect(tester.getRect(find.byKey(_key)), button);
      await tester.tapAt(button.bottomRight - const Offset(1, 1));
      expect(count, 2);
      expect(find.byType(BackdropFilter), findsNothing);
    });
  }

  testWidgets('高对比度加深轮廓，吸顶与普通顶栏保留操作底色', (tester) async {
    Future<void> show(FluxPageBarMode mode) => tester.pumpWidget(
      _host(
        FluxPageBar(mode: mode, leading: _back),
        reduceMotion: true,
        highContrast: true,
      ),
    );
    await show(FluxPageBarMode.floating);
    final group = _groups(tester).single;
    expect(group.color!.a, 1);
    expect((group.shape as RoundedSuperellipseBorder).side.width, 1);
    await show(FluxPageBarMode.pinned);
    expect(_groups(tester).single, group);
    await show(FluxPageBarMode.standard);
    expect(_groups(tester).single, group);
  });

  testWidgets('搜索占用剩余宽度，保留独立关闭操作并移除标题语义', (tester) async {
    const field = SizedBox.expand(key: ValueKey('输入'));
    const close = SizedBox.square(dimension: 48);
    await tester.pumpWidget(
      _host(
        const FluxPageBar(
          mode: FluxPageBarMode.search,
          automaticallyImplyLeading: false,
          title: field,
          actions: [close],
        ),
      ),
    );
    final input = tester.getRect(find.byWidget(field));
    final exit = tester.getRect(find.byWidget(close));
    expect(input.right, exit.left - FluxSpacing.small);
    expect(input.width, greaterThan(210));
    expect(
      find.ancestor(
        of: find.byWidget(field),
        matching: find.byWidgetPredicate(
          (w) => w is Semantics && w.properties.header == true,
        ),
      ),
      findsNothing,
    );
  });
}
