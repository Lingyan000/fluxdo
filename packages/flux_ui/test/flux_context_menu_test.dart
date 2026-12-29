import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

final _theme = testTheme.copyWith(shapes: const FluxShapes(scale: .5));
final _source = find.byType(FluxContextMenuSource);
final _preview = find.text('笔记预览');

Widget _host(
  List<String> events, {
  bool reduced = false,
  bool blur = true,
  bool highContrast = false,
  double textScale = 1,
  Size sourceSize = const Size(160, 64),
  Alignment alignment = Alignment.center,
  FluxContextMenuPreviewFit fit = FluxContextMenuPreviewFit.source,
  WidgetBuilder? preview,
  double minPreviewWidth = 0,
  FluxContextMenuAccessoryBuilder? accessoryBuilder,
  VoidCallback? onCancel,
  VoidCallback Function(FluxContextMenuController controller)? onAttach,
}) => WidgetsApp(
  color: testTheme.colors.surface,
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(
      reduceMotion: reduced,
      highContrast: highContrast,
      textScaler: TextScaler.linear(textScale),
    ),
    child: BlurSettingsScope(
      settings: BlurSettings(enabled: blur),
      child: child!,
    ),
  ),
  home: FluxTheme(
    data: _theme,
    child: Align(
      alignment: alignment,
      child: FluxContextMenuSource(
        onShowMenu: (context, press) => FluxContextMenu.show(
          context: context,
          press: press,
          sourceRadius: 20,
          previewFit: fit,
          minPreviewWidth: minPreviewWidth,
          accessoryBuilder: accessoryBuilder,
          onCancel: onCancel,
          onAttach: onAttach,
          previewBuilder: preview ?? (_) => const Text('笔记预览'),
          onPreviewTap: () => events.add('打开'),
          actions: [
            FluxContextMenuAction(label: '复制', onTap: () => events.add('复制')),
            FluxContextMenuAction(
              label: '删除',
              destructive: true,
              onTap: () => events.add('删除'),
            ),
          ],
        ),
        child: SizedBox.fromSize(size: sourceSize, child: const Text('笔记')),
      ),
    ),
  ),
);

void main() {
  double sourceOpacity(WidgetTester tester) => tester
      .widget<FadeTransition>(
        find.descendant(of: _source, matching: find.byType(FadeTransition)),
      )
      .opacity
      .value;

  double contentOpacity(WidgetTester tester) => tester
      .widget<Opacity>(
        find.ancestor(of: _preview, matching: find.byType(Opacity)).first,
      )
      .opacity;

  double backdrop(WidgetTester tester) => tester
      .widget<FluxPreviewBackdrop>(find.byType(FluxPreviewBackdrop))
      .progress;

  double panelOpacity(WidgetTester tester) => tester
      .widget<Opacity>(
        find
            .ancestor(of: find.text('复制'), matching: find.byType(Opacity))
            .first,
      )
      .opacity;

  testWidgets('短消息首帧保留原文，内容卡不缩成小字，返回中断后可继续滑回原位', (tester) async {
    final events = <String>[];
    late FluxContextMenuController menu;
    const card = ValueKey('内容卡');
    await tester.pumpWidget(
      _host(
        events,
        sourceSize: const Size(32, 18),
        fit: FluxContextMenuPreviewFit.content,
        minPreviewWidth: 232,
        preview: (_) =>
            const SizedBox(key: card, height: 96, child: Text('笔记预览')),
        onAttach: (controller) {
          menu = controller;
          return () {};
        },
        onCancel: () => events.add('取消'),
      ),
    );
    tester.semantics.longPress(find.semantics.byLabel('笔记'));
    await tester.pump();
    expect(sourceOpacity(tester), 1);
    expect(contentOpacity(tester), 0);
    expect(backdrop(tester), 0);
    final start = tester.getRect(find.byKey(card));
    expect(start.width, greaterThan(232 * .9));
    expect(start.height, greaterThan(96 * .9));
    expect((start.center - tester.getCenter(_source)).distance, lessThan(.01));
    await tester.pumpAndSettle();
    expect(sourceOpacity(tester), 0);
    expect(contentOpacity(tester), 1);
    expect(backdrop(tester), 1);

    menu.startBack();
    menu.updateBack(.9);
    await tester.pump();
    expect(backdrop(tester), closeTo(.1, .001));
    expect(sourceOpacity(tester), 1);
    expect(contentOpacity(tester), inExclusiveRange(0, .5));
    final position = tester.getRect(find.byKey(card));
    menu.cancelBack();
    await tester.pump();
    expect(tester.getRect(find.byKey(card)), position);
    await tester.pumpAndSettle();
    expect(sourceOpacity(tester), 0);
    expect(contentOpacity(tester), 1);
    expect(events, isEmpty);

    menu.startBack();
    menu.updateBack(1);
    await tester.pump();
    expect(backdrop(tester), 0);
    expect(sourceOpacity(tester), 1);
    expect(contentOpacity(tester), 0);
    menu.dismiss();
    await tester.pumpAndSettle();
    expect(events, ['取消']);
    expect(find.byType(FluxPreviewBackdrop), findsNothing);
    expect(sourceOpacity(tester), 1);
  });

  for (final select in [false, true]) {
    testWidgets('内容预览${select ? '点选' : '取消'}时逐帧交接，原内容与预览不会同时淡空', (
      tester,
    ) async {
      final events = <String>[];
      await tester.pumpWidget(
        _host(
          events,
          fit: FluxContextMenuPreviewFit.content,
          onCancel: () => events.add('取消'),
        ),
      );
      await tester.longPress(_source);
      await tester.pumpAndSettle();
      if (select) {
        await tester.tap(find.text('复制'));
      } else {
        await tester.tapAt(const Offset(8, 8));
      }
      await tester.pump();
      var previous = 0.0;
      var preview = 1.0;
      var panel = 1.0;
      var overlap = 0;
      for (
        var frame = 0;
        frame < 36 && _preview.evaluate().isNotEmpty;
        frame++
      ) {
        final source = sourceOpacity(tester);
        final content = contentOpacity(tester);
        final menu = panelOpacity(tester);
        expect(menu, lessThanOrEqualTo(panel));
        expect(menu, closeTo(backdrop(tester), .001));
        expect(source, greaterThanOrEqualTo(previous));
        expect(content, lessThanOrEqualTo(preview));
        expect(content + (1 - content) * source, greaterThan(.9));
        if (source == 1 && content > 0) overlap++;
        expect(events, isEmpty);
        previous = source;
        preview = content;
        panel = menu;
        await tester.pump(const Duration(microseconds: 8333));
      }
      expect(overlap, greaterThan(1));
      expect(previous, 1);
      expect(preview, lessThan(.02));
      expect(panel, lessThan(.02));
      expect(_preview, findsNothing);
      expect(events, [select ? '复制' : '取消']);
    });
  }

  testWidgets('菜单拖到底后松手，剩余预览继续淡出，不会随面板瞬间卸载', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final events = <String>[];
    await tester.pumpWidget(
      _host(events, fit: FluxContextMenuPreviewFit.content),
    );
    await tester.longPress(_source);
    await tester.pumpAndSettle();
    final drag = await tester.startGesture(tester.getCenter(find.text('复制')));
    await drag.moveBy(const Offset(0, 24));
    await tester.pump();
    await drag.moveBy(const Offset(0, 160));
    await tester.pump();
    final released = contentOpacity(tester);
    expect(released, inExclusiveRange(0, 1));
    expect(panelOpacity(tester), 0);
    await drag.up();
    await tester.pump();
    expect(contentOpacity(tester), closeTo(released, .001));
    await tester.pump(const Duration(milliseconds: 32));
    expect(contentOpacity(tester), inExclusiveRange(0, released));
    expect(panelOpacity(tester), 0);
    await tester.pumpAndSettle();
    expect(_preview, findsNothing);
    expect(sourceOpacity(tester), 1);
    expect(events, isEmpty);
  });

  testWidgets('操作退场时原文不会抢先出现，结束后才交付一次', (tester) async {
    final events = <String>[];
    await tester.pumpWidget(
      _host(events, fit: FluxContextMenuPreviewFit.content),
    );
    await tester.longPress(_source);
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    expect(events, isEmpty);
    expect(backdrop(tester), inExclusiveRange(0, 1));
    expect(sourceOpacity(tester), 0);
    expect(contentOpacity(tester), 1);
    await tester.pumpAndSettle();
    expect(events, ['复制']);
    expect(sourceOpacity(tester), 1);
    expect(FluxContextMenu.activeSource.value, isNull);
  });

  testWidgets('慢滑列表不会在拖动成立前触发菜单，原地按住仍能打开', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    var opens = 0;
    await tester.pumpWidget(
      progressHost(
        ListView(
          controller: controller,
          children: [
            FluxContextMenuSource(
              onShowMenu: (_, _) => opens++,
              child: const SizedBox(height: 120),
            ),
            const SizedBox(height: 1200),
          ],
        ),
      ),
    );
    await tester.timedDrag(
      _source,
      const Offset(0, -36),
      const Duration(milliseconds: 900),
    );
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(0));
    expect(opens, 0);
    await tester.longPress(_source);
    expect(opens, 1);
  });

  testWidgets('来源行的空白处可长按，短按仍交给原本的点击行为', (tester) async {
    final events = <String>[];
    await tester.pumpWidget(
      progressHost(
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => events.add('短按'),
          child: FluxContextMenuSource(
            onShowMenu: (_, _) => events.add('长按'),
            child: const SizedBox(
              width: 240,
              height: 56,
              child: Align(alignment: Alignment.centerLeft, child: Text('笔记')),
            ),
          ),
        ),
      ),
    );
    final point = tester.getRect(_source).centerRight - const Offset(8, 0);
    expect(tester.getRect(find.text('笔记')).contains(point), isFalse);
    await tester.tapAt(point);
    await tester.longPressAt(point);
    expect(events, ['短按', '长按']);
  });

  testWidgets('短内容上方允许更宽的附件，操作统一在退场后执行一次', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 750);
    addTearDown(tester.view.reset);
    final events = <String>[];
    const key = ValueKey('附件');
    await tester.pumpWidget(
      _host(
        events,
        sourceSize: const Size(76, 48),
        alignment: Alignment.bottomRight,
        fit: FluxContextMenuPreviewFit.content,
        minPreviewWidth: 176,
        preview: (_) => const SizedBox(height: 82, child: Text('笔记预览')),
        accessoryBuilder: (_, select) => GestureDetector(
          key: key,
          behavior: HitTestBehavior.opaque,
          onTap: () {
            select(() => events.add('标记'));
            select(() => events.add('重复'));
          },
          child: const SizedBox(width: 280, height: 54),
        ),
        onCancel: () => events.add('取消'),
      ),
    );
    await tester.longPress(_source);
    await tester.pumpAndSettle();
    final accessory = tester.getRect(find.byKey(key));
    final preview = tester.getRect(_preview);
    expect(preview.width, 176);
    expect(accessory.size, const Size(280, 54));
    expect(accessory.right, lessThanOrEqualTo(390 - 16));
    expect(accessory.bottom, lessThan(preview.top));
    expect(
      tester.getBottomLeft(find.byType(FluxListRow).last).dy,
      lessThan(accessory.top),
    );
    await tester.tap(find.byKey(key));
    await tester.pump();
    expect(events, isEmpty);
    await tester.pumpAndSettle();
    expect(events, ['标记']);
    expect(find.byKey(key), findsNothing);
    expect(FluxContextMenu.activeSource.value, isNull);
  });

  testWidgets('窄窗与矮横窗中附件和长预览都避让操作列表和安全区', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 440);
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 16);
    addTearDown(tester.view.reset);
    final events = <String>[];
    const key = ValueKey('附件');
    await tester.pumpWidget(
      _host(
        events,
        sourceSize: const Size(76, 48),
        alignment: Alignment.topLeft,
        fit: FluxContextMenuPreviewFit.content,
        minPreviewWidth: 340,
        preview: (_) => const SizedBox(height: 900, child: Text('笔记预览')),
        accessoryBuilder: (_, _) =>
            const SizedBox(key: key, width: 460, height: 48),
        onCancel: () => events.add('取消'),
      ),
    );
    await tester.longPress(_source);
    await tester.pumpAndSettle();
    final viewport = find
        .ancestor(of: _preview, matching: find.byType(SingleChildScrollView))
        .first;
    final menu = find
        .ancestor(
          of: find.text('复制'),
          matching: find.byType(SingleChildScrollView),
        )
        .first;
    for (final wide in [false, true]) {
      if (wide) {
        tester.view.physicalSize = const Size(720, 208);
        await tester.pumpAndSettle();
      }
      final accessory = tester.getRect(find.byKey(key));
      final preview = tester.getRect(viewport);
      final panel = tester.getRect(menu);
      expect(accessory.top, greaterThanOrEqualTo(24));
      expect(accessory.height, 48);
      expect(accessory.bottom, lessThan(preview.top));
      expect(preview.width, wide ? 340 : 288);
      expect(
        preview.bottom,
        lessThanOrEqualTo(tester.view.physicalSize.height - 16),
      );
      if (wide) {
        expect(accessory.right, lessThan(panel.left));
        expect(preview.right, lessThan(panel.left));
      } else {
        expect(accessory.width, 288);
        expect(preview.bottom, lessThan(panel.top));
      }
      expect(
        Scrollable.of(tester.element(_preview)).position.maxScrollExtent,
        greaterThan(0),
      );
    }
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(events, ['取消']);
  });

  testWidgets('普通操作、点击预览和未成功打开均不算取消', (tester) async {
    final events = <String>[];
    void cancel() => events.add('取消');
    await tester.pumpWidget(_host(events, onCancel: cancel));
    expect(
      FluxContextMenu.show(
        context: tester.element(_source),
        previewBuilder: (_) => const SizedBox(),
        actions: const [],
        onCancel: cancel,
      ),
      isFalse,
    );
    await tester.longPress(_source);
    await tester.pumpAndSettle();
    await tester.tap(find.text('复制'));
    await tester.pump();
    expect(events, isEmpty);
    await tester.pumpAndSettle();
    await tester.longPress(_source);
    await tester.pumpAndSettle();
    await tester.tapAt(tester.getCenter(_preview));
    await tester.pumpAndSettle();
    expect(events, ['复制', '打开']);
  });

  testWidgets('提前销毁宿主也只通知一次取消', (tester) async {
    final events = <String>[];
    for (final phase in ['挂载前', '展示中', '收回中', '选中操作退场中']) {
      await tester.pumpWidget(_host(events, onCancel: () => events.add(phase)));
      tester.semantics.longPress(find.semantics.byLabel('笔记'));
      expect(FluxContextMenu.activeSource.value, isNotNull);
      if (phase != '挂载前') await tester.pumpAndSettle();
      if (phase == '收回中') {
        await tester.tapAt(const Offset(8, 8));
        await tester.pump();
      }
      if (phase == '选中操作退场中') {
        await tester.tap(find.text('复制'));
        await tester.pump();
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      expect(events, [phase]);
      expect(FluxContextMenu.activeSource.value, isNull);
      events.clear();
    }
  });

  testWidgets('内容预览按来源宽度一次排版，随来源位置为操作列表留出上方或下方空间', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 780);
    addTearDown(tester.view.reset);
    for (final alignment in [Alignment.topCenter, Alignment.bottomCenter]) {
      var layouts = 0;
      final events = <String>[];
      await tester.pumpWidget(
        _host(
          events,
          fit: FluxContextMenuPreviewFit.content,
          alignment: alignment,
          sourceSize: const Size(340, 56),
          preview: (_) => LayoutBuilder(
            builder: (_, constraints) {
              layouts++;
              return const FluxContextMenuCard(
                title: '项目笔记',
                detail: '第一段内容\n第二段内容\n第三段内容',
              );
            },
          ),
        ),
      );
      final source = tester.getRect(_source);
      final press = await tester.startGesture(source.center);
      await tester.pump(const Duration(milliseconds: 400));
      final card = find.byType(FluxContextMenuCard);
      final size = tester.getSize(card);
      expect(size.width, source.width);
      expect(size.height, greaterThan(source.height));
      expect((tester.getCenter(card) - source.center).distance, lessThan(.01));
      await tester.pump(const Duration(milliseconds: 100));
      final midway = tester.getRect(card);
      expect(midway.width / midway.height, closeTo(size.aspectRatio, .01));
      expect(midway.height, inExclusiveRange(source.height, size.height));
      await press.up();
      await tester.pumpAndSettle();
      expect(layouts, 1);
      final preview = tester.getRect(card);
      final menu = tester.getRect(find.byType(FluxListRow).first);
      if (alignment == Alignment.topCenter) {
        expect(preview.top, greaterThanOrEqualTo(FluxMenuStyle.safeMargin));
        expect(preview.bottom, lessThan(menu.top));
      } else {
        expect(
          preview.bottom,
          lessThanOrEqualTo(780 - FluxMenuStyle.safeMargin),
        );
        expect(
          preview.top,
          greaterThan(tester.getBottomLeft(find.byType(FluxListRow).last).dy),
        );
      }
      await tester.tapAt(preview.center);
      await tester.pumpAndSettle();
      expect(events, ['打开']);
    }
  });

  testWidgets('极矮横窗的大字卡片可独立滚动，切到窄窗后重新避让', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(980, 160);
    addTearDown(tester.view.reset);
    final events = <String>[];
    await tester.pumpWidget(
      _host(
        events,
        fit: FluxContextMenuPreviewFit.content,
        sourceSize: const Size(620, 56),
        textScale: 2,
        preview: (_) => FluxContextMenuCard(
          title: '超长标题' * 10,
          detail: '正文内容' * 100,
          leading: const SizedBox.square(dimension: 36),
        ),
      ),
    );
    await tester.longPress(_source);
    await tester.pumpAndSettle();
    final card = find.byType(FluxContextMenuCard);
    final viewport = find
        .ancestor(of: card, matching: find.byType(SingleChildScrollView))
        .first;
    final menu = find
        .ancestor(
          of: find.text('复制'),
          matching: find.byType(SingleChildScrollView),
        )
        .first;
    expect(tester.getSize(viewport).width, 420);
    expect(tester.getRect(viewport).right, lessThan(tester.getRect(menu).left));
    expect(
      tester.getSize(card).height,
      greaterThan(tester.getSize(viewport).height),
    );
    await tester.drag(viewport, const Offset(0, -90));
    await tester.pumpAndSettle();
    expect(Scrollable.of(tester.element(card)).position.pixels, greaterThan(0));
    expect(Scrollable.of(tester.element(find.text('复制'))).position.pixels, 0);
    expect(events, isEmpty);
    tester.view.physicalSize = const Size(320, 410);
    await tester.pumpAndSettle();
    final narrow = tester.getRect(viewport);
    expect(narrow.width, 320 - 32);
    expect(narrow.overlaps(tester.getRect(menu)), isFalse);
    expect(tester.takeException(), isNull);
    await tester.tapAt(narrow.center);
    await tester.pumpAndSettle();
    expect(events, ['打开']);
  });

  testWidgets('等比适配模式仍可按来源比例放大', (tester) async {
    await tester.pumpWidget(_host([], fit: FluxContextMenuPreviewFit.contain));
    final size = tester.getSize(_source);
    tester.semantics.longPress(find.semantics.byLabel('笔记'));
    await tester.pump();
    expect(sourceOpacity(tester), 0);
    expect(tester.getRect(_preview), tester.getRect(_source));
    await tester.pumpAndSettle();
    final preview = tester.getSize(_preview);
    expect(preview.width, greaterThan(size.width));
    expect(preview.aspectRatio, closeTo(size.aspectRatio, .01));
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
  });

  testWidgets('文字预览默认保持源尺寸和局部圆角，无图标操作保留危险色', (tester) async {
    final events = <String>[];
    await tester.pumpWidget(_host(events));
    final sourceSize = tester.getSize(_source);
    await tester.longPress(_source);
    await tester.pumpAndSettle();

    expect(tester.getSize(_preview), sourceSize);
    final clip = find
        .ancestor(of: _preview, matching: find.byType(ClipRSuperellipse))
        .first;
    expect(
      tester.widget<ClipRSuperellipse>(clip).borderRadius,
      _theme.shapes.borderRadius(20),
    );
    expect(FluxTheme.of(tester.element(_preview)), same(_theme));
    final delete = find.text('删除');
    expect(FluxTheme.of(tester.element(delete)), same(_theme));
    expect(tester.widget<Text>(delete).style!.color, _theme.colors.danger);
    expect(
      tester.widget<Text>(find.text('复制')).style!.color,
      _theme.colors.foreground,
    );
    final rows = tester.widgetList<FluxListRow>(find.byType(FluxListRow));
    expect(rows, hasLength(2));
    expect(rows.map((row) => row.leading), everyElement(isNull));
    expect(rows.map((row) => row.trailing), everyElement(isNull));
    await tester.tap(delete);
    await tester.pumpAndSettle();
    expect(events, ['删除']);
    expect(_preview, findsNothing);
    expect(FluxContextMenu.activeSource.value, isNull);
  });

  testWidgets('仅遮罩模糊背景，高对比度或关闭模糊时改用更深的遮罩', (tester) async {
    final events = <String>[];
    await tester.pumpWidget(_host(events));
    await tester.longPress(_source);
    await tester.pumpAndSettle();
    final blur = find.byType(BackdropFilter);
    expect(blur, findsOneWidget);
    expect(find.descendant(of: blur, matching: _preview), findsNothing);
    expect(
      find.descendant(of: blur, matching: find.byType(FluxListRow)),
      findsNothing,
    );
    final scrim = find.byWidgetPredicate(
      (widget) =>
          widget is ColoredBox &&
          widget.color.a > 0 &&
          widget.color.a < 1 &&
          widget.color.withValues(alpha: 1) ==
              _theme.colorScheme.scrim.withValues(alpha: 1),
    );
    expect(find.descendant(of: blur, matching: scrim), findsOneWidget);
    final tint = tester.widget<ColoredBox>(scrim).color;
    for (final host in [
      _host(events, highContrast: true),
      _host(events, blur: false),
    ]) {
      await tester.pumpWidget(host);
      expect(blur, findsNothing);
      expect(tester.widget<ColoredBox>(scrim).color.a, greaterThan(tint.a));
      expect(find.text('复制').hitTestable(), findsOneWidget);
    }
    await tester.pumpWidget(_host(events));
    expect(blur, findsOneWidget);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(blur, findsNothing);
    expect(scrim, findsNothing);
    expect(events, isEmpty);
  });

  testWidgets('长按滑入操作后移出松手不提交，菜单仍可点选', (tester) async {
    final events = <String>[];
    await tester.pumpWidget(_host(events));
    final press = await tester.startGesture(tester.getCenter(_source));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pumpAndSettle();
    final copy = find.text('复制');
    await press.moveTo(tester.getCenter(copy));
    await tester.pump();
    final highlight = find
        .ancestor(
          of: find.byType(FluxListRow).first,
          matching: find.byType(DecoratedBox),
        )
        .first;
    Color? rowColor() =>
        (tester.widget<DecoratedBox>(highlight).decoration as ShapeDecoration)
            .color;
    expect(rowColor(), isNotNull);
    await press.moveTo(const Offset(8, 8));
    await tester.pump();
    expect(rowColor(), isNull);
    await press.up();
    await tester.pumpAndSettle();
    expect(events, isEmpty);
    expect(copy.hitTestable(), findsOneWidget);
    await tester.tap(copy);
    await tester.pumpAndSettle();
    expect(events, ['复制']);
  });

  testWidgets('开启减弱动态后，无障碍长按立即展示，点击预览只打开笔记', (tester) async {
    final events = <String>[];
    await tester.pumpWidget(_host(events, reduced: true));
    tester.semantics.longPress(find.semantics.byLabel('笔记'));
    await tester.pump();
    expect(find.text('复制').hitTestable(), findsOneWidget);
    await tester.tapAt(tester.getCenter(_preview));
    await tester.pump();
    expect(events, ['打开']);
    expect(_preview, findsNothing);
    expect(FluxContextMenu.activeSource.value, isNull);
  });

  testWidgets('无操作或已有菜单时不创建第二份预览', (tester) async {
    final events = <String>[];
    await tester.pumpWidget(_host(events));
    final source = tester.element(_source);
    bool show(List<FluxContextMenuAction> actions) => FluxContextMenu.show(
      context: source,
      previewBuilder: (_) => const Text('额外预览'),
      actions: actions,
    );
    expect(show(const []), isFalse);
    expect(FluxContextMenu.activeSource.value, isNull);
    await tester.longPress(_source);
    await tester.pumpAndSettle();
    expect(show([FluxContextMenuAction(label: '额外操作', onTap: () {})]), isFalse);
    await tester.pump();
    expect(_preview, findsOneWidget);
    expect(find.text('额外预览'), findsNothing);
    await tester.tapAt(const Offset(8, 8));
    await tester.pumpAndSettle();
    expect(events, isEmpty);
    expect(FluxContextMenu.activeSource.value, isNull);
  });
}
