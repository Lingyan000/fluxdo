import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/rendering.dart' show ImageFilterLayer, RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _items = [
  FluxDropdownItem(value: 1, label: '当前'),
  FluxDropdownItem(value: 2, label: '其他'),
];

Widget _host(
  Widget child, {
  TextDirection direction = TextDirection.ltr,
  double scale = 1,
  bool reducedMotion = false,
}) => WidgetsApp(
  color: testTheme.colors.surface,
  pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
    settings: settings,
    pageBuilder: (context, _, _) => builder(context),
  ),
  builder: (context, content) => Directionality(
    textDirection: direction,
    child: MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(scale),
        disableAnimations: reducedMotion,
      ),
      child: FluxTheme(data: testTheme, child: content!),
    ),
  ),
  home: Center(child: SizedBox(width: 220, child: child)),
);

void main() {
  final arrow = find.byWidgetPredicate(
    (widget) => widget is FluxGlyph && widget.kind == FluxGlyphKind.unfold,
  );

  testWidgets(
    '触摸展开和确认各反馈一次，禁用、取消、鼠标和键盘不误触发',
    (tester) async {
      final feedback = <Object?>[];
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'HapticFeedback.vibrate') {
          feedback.add(call.arguments);
        }
        return null;
      });
      addTearDown(
        () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
      );
      final android = defaultTargetPlatform == TargetPlatform.android;
      final open = android
          ? 'HapticFeedbackType.heavyImpact'
          : 'HapticFeedbackType.lightImpact';
      final confirm = android
          ? 'HapticFeedbackType.successNotification'
          : 'HapticFeedbackType.selectionClick';
      final choices = <int?>[];
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await tester.pumpWidget(
        _host(
          FluxDropdown<int>(
            focusNode: focus,
            value: 1,
            items: const [
              ..._items,
              FluxDropdownItem(value: 3, label: '禁用', enabled: false),
            ],
            onChanged: choices.add,
          ),
        ),
      );
      final trigger = find.byType(FluxDropdown<int>);
      Future<void> tap(
        Finder target, {
        PointerDeviceKind kind = PointerDeviceKind.touch,
      }) async {
        await tester.tap(target, kind: kind);
        await tester.pumpAndSettle();
      }

      await tap(trigger);
      expect(feedback, [open]);
      await tap(find.text('禁用'));
      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();
      expect(feedback, [open]);
      expect(choices, isEmpty);
      feedback.clear();
      await tap(trigger);
      await tap(find.text('其他'));
      expect(feedback, [open, confirm]);
      expect(choices, [2]);
      feedback.clear();
      await tap(trigger, kind: PointerDeviceKind.mouse);
      await tap(find.text('其他'), kind: PointerDeviceKind.mouse);
      expect(feedback, isEmpty);
      focus.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(feedback, isEmpty);
      expect(choices, [2, 2, 2]);
      await tap(trigger, kind: PointerDeviceKind.mouse);
      await tap(find.text('其他'));
      expect(feedback, [confirm]);
      feedback.clear();
      await tap(trigger);
      await tap(find.text('其他'), kind: PointerDeviceKind.mouse);
      expect(feedback, [open]);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  testWidgets('带图标、说明的混排选项文字对齐，勾跟随阅读方向位于末端', (tester) async {
    for (final direction in TextDirection.values) {
      await tester.pumpWidget(
        _host(
          FluxDropdown<int>(
            value: 1,
            selectedItemBuilder: (_, _) => const Text('入口'),
            items: const [
              FluxDropdownItem(
                value: 1,
                label: '已选',
                leading: SizedBox.square(dimension: 16),
                subtitle: '说明',
              ),
              FluxDropdownItem(value: 2, label: '第二项'),
            ],
            onChanged: (_) {},
          ),
          direction: direction,
        ),
      );
      await tester.tap(find.text('入口'));
      await tester.pumpAndSettle();
      final check = tester.getRect(
        find.byWidgetPredicate(
          (w) => w is FluxGlyph && w.kind == FluxGlyphKind.check,
        ),
      );
      final first = tester.getRect(find.text('已选'));
      final second = tester.getRect(find.text('第二项'));
      if (direction == TextDirection.ltr) {
        expect(first.left, second.left);
        expect(check.left, greaterThan(first.right));
      } else {
        expect(first.right, second.right);
        expect(check.right, lessThan(first.left));
      }
      final row = find
          .ancestor(of: find.text('已选'), matching: find.byType(FluxPressable))
          .first;
      expect(check.center.dy, closeTo(tester.getCenter(row).dy, .5));
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
    }
  });

  testWidgets('独立、紧凑与表单下拉框均显示上下箭头，跟随布局方向和尺寸', (tester) async {
    for (final direction in TextDirection.values) {
      await tester.pumpWidget(
        _host(
          Directionality(
            textDirection: direction,
            child: Column(
              children: [
                FluxDropdown<int>(value: 1, items: _items, onChanged: (_) {}),
                const FluxDropdown<int>(value: 1, items: _items, compact: true),
                FluxDropdownFormField<int>(
                  label: '状态',
                  items: _items,
                  initialValue: 1,
                  onChanged: (_) {},
                ),
              ],
            ),
          ),
        ),
      );
      expect(arrow, findsNWidgets(3));
      final labels = find.text('当前');
      for (var i = 0; i < 3; i++) {
        final icon = tester.getRect(arrow.at(i));
        final label = tester.getRect(labels.at(i));
        expect(icon.size, Size.square(i == 1 ? 18 : 20));
        if (direction == TextDirection.ltr) {
          expect(icon.left, greaterThan(label.right));
        } else {
          expect(icon.right, lessThan(label.left));
        }
      }
    }
  });

  testWidgets('开合过程中默认双箭头不旋转，点击图标仍可切换当前值', (tester) async {
    final changes = <int?>[];
    await tester.pumpWidget(
      _host(FluxDropdown<int>(value: 1, items: _items, onChanged: changes.add)),
    );
    final before = tester.getRect(arrow);
    await tester.tap(arrow);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 80));
    expect(tester.getRect(arrow), before);
    await tester.pumpAndSettle();
    await tester.tap(find.text('其他'));
    await tester.pumpAndSettle();
    expect(changes, [2]);
    expect(tester.getRect(arrow), before);
  });

  testWidgets('行尾菜单向行内展开，窄屏大字可完整阅读选项说明', (tester) async {
    const subtitle = '离线时也可使用本地下载的模型进行识别，跨平台结果一致。';
    final panel = find.byType(FluxMenuPanel);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    for (final direction in TextDirection.values) {
      for (final narrow in [false, true]) {
        tester.view.physicalSize = Size(narrow ? 280 : 840, 620);
        await tester.pumpWidget(
          _host(
            FluxDropdown<int>(
              value: 1,
              items: const [
                FluxDropdownItem(value: 1, label: '系统'),
                FluxDropdownItem(value: 2, label: '本地模型', subtitle: subtitle),
              ],
              onChanged: (_) {},
              rowBuilder: (context, onTap, focusNode, indicator, wrapValue) =>
                  FluxPressable(
                    onTap: onTap,
                    focusNode: focusNode,
                    child: Row(
                      children: [const Text('选择'), const Spacer(), indicator],
                    ),
                  ),
            ),
            direction: direction,
            scale: narrow ? 2 : 1,
          ),
        );
        final icon = tester.getRect(arrow);
        await tester.tap(find.text('选择'));
        await tester.pumpAndSettle();
        final rect = tester.getRect(panel);
        if (narrow) {
          expect(rect.left, greaterThan(0));
          expect(rect.right, lessThan(280));
          final note = tester.renderObject<RenderParagraph>(
            find.text(subtitle),
          );
          expect(note.didExceedMaxLines, isFalse);
          expect(note.size.height, greaterThan(75));
        } else if (direction == TextDirection.ltr) {
          expect(rect.right, closeTo(icon.right, 1));
        } else {
          expect(rect.left, closeTo(icon.left, 1));
        }
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }
    }
  });

  testWidgets('选择行按压时标题、错误和当前值保持原位，禁用时不可打开', (tester) async {
    Widget field(bool enabled) => _host(
      FluxDropdownFormField<int>(
        label: '状态',
        items: _items,
        initialValue: 1,
        forceErrorText: '请更改状态',
        onChanged: (_) {},
        enabled: enabled,
      ),
    );
    await tester.pumpWidget(field(true));
    expect(find.byType(FluxInputDecorator), findsNothing);
    final title = tester.getRect(find.text('状态'));
    final error = tester.getRect(find.text('请更改状态'));
    final value = tester.getRect(find.text('当前'));
    expect(error.top, greaterThanOrEqualTo(title.bottom));
    expect(value.left, greaterThan(title.right));
    final press = await tester.startGesture(title.center);
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.getRect(find.text('状态')), title);
    expect(tester.getRect(find.text('请更改状态')), error);
    expect(tester.getRect(find.text('当前')), value);
    await press.cancel();
    await tester.pumpAndSettle();
    await tester.pumpWidget(field(false));
    await tester.tap(find.text('状态'));
    await tester.pumpAndSettle();
    expect(find.byType(FluxMenuPanel), findsNothing);
  });

  testWidgets('触摸行头从行尾弹出内容宽菜单，选项整体缩放且选中项对齐当前值', (tester) async {
    final changes = <String?>[];
    await tester.pumpWidget(
      _host(
        FluxDropdownFormField<String?>(
          label: '状态',
          items: const [
            FluxDropdownItem(value: null, label: '未设置'),
            FluxDropdownItem(value: 'active', label: '进行中'),
            FluxDropdownItem(value: 'done', label: '完成'),
          ],
          onChanged: changes.add,
        ),
      ),
    );
    final row = tester.getRect(find.byType(FluxListRow));
    final icon = tester.getRect(arrow);
    final panel = find.byType(FluxMenuPanel);
    await tester.tap(find.text('状态'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final entering = tester.getRect(find.text('进行中'));
    await tester.pumpAndSettle();
    final bounds = tester.getRect(panel);
    final active = tester.getRect(find.text('进行中'));
    expect(bounds.width, lessThan(row.width));
    expect(bounds.right, closeTo(icon.right, 1));
    expect(
      tester.getCenter(find.text('未设置').last).dy,
      closeTo(icon.center.dy, 1),
    );
    // 从面板宽度的 69% 起步，60 ms 时约为 79%，文字按同一比例缩放。
    expect(entering.width / active.width, closeTo(.79, .01));
    expect(
      entering.height / active.height,
      closeTo(entering.width / active.width, .001),
    );
    await tester.tap(find.text('进行中'));
    await tester.pumpAndSettle();
    expect(changes, ['active']);
    expect(find.text('进行中'), findsOneWidget);
    await tester.tapAt(row.center);
    await tester.pumpAndSettle();
    expect(
      tester.getCenter(find.text('进行中').last).dy,
      closeTo(icon.center.dy, 1),
    );
    await tester.tap(find.text('未设置'));
    await tester.pumpAndSettle();
    expect(changes, ['active', null]);
  });

  testWidgets('触控和鼠标从行尾原位展开，原值让位，退场恢复且只提交一次', (tester) async {
    for (final (direction, kind) in [
      for (final direction in TextDirection.values) ...[
        (direction, PointerDeviceKind.touch),
        (direction, PointerDeviceKind.mouse),
      ],
    ]) {
      final changes = <int?>[];
      await tester.pumpWidget(
        _host(
          FluxDropdown<int>(
            label: '状态',
            value: 1,
            selectedItemBuilder: (_, _) => const Text('原值'),
            items: const [
              FluxDropdownItem(value: 0, label: '新建'),
              FluxDropdownItem(value: 1, label: '处理'),
              FluxDropdownItem(value: 2, label: '结束'),
            ],
            onChanged: changes.add,
          ),
          direction: direction,
        ),
      );
      final handoff = find.descendant(
        of: find.byType(FluxListRow),
        matching: find.byType(FadeTransition),
      );
      expect(handoff, findsNothing);
      final pivot = tester.getRect(arrow);
      await tester.tap(find.text('状态'), kind: kind);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.layers.whereType<ImageFilterLayer>(), isEmpty);
      expect(tester.widget<FadeTransition>(handoff).opacity.value, 0);
      final label = find.text('处理');
      final entering = tester.getRect(label);
      final before = tester.getCenter(find.text('新建'));
      final after = tester.getCenter(find.text('结束'));
      expect(entering.center.dy, closeTo(pivot.center.dy, 1));
      expect(before.dy, lessThan(pivot.center.dy));
      expect(after.dy, greaterThan(pivot.center.dy));
      await tester.pumpAndSettle();
      final target = tester.getRect(label);
      final edge = direction == TextDirection.ltr ? pivot.right : pivot.left;
      final scale = entering.width / target.width;
      expect(scale, closeTo(.837, .01));
      // 中心比轮廓尺寸更早靠近目标，不能退化为固定一角的等比缩放。
      final pinned = edge + (target.center.dx - edge) * scale;
      expect(
        (entering.center.dx - pinned) *
            (direction == TextDirection.ltr ? 1 : -1),
        lessThan(-1),
      );
      expect(tester.layers.whereType<ImageFilterLayer>(), isEmpty);
      await tester.tap(find.text('结束'), kind: kind);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 80));
      expect(changes, [2]);
      expect(tester.getRect(label).width / target.width, closeTo(.765, .01));
      expect(tester.layers.whereType<ImageFilterLayer>(), hasLength(1));
      expect(tester.widget<FadeTransition>(handoff).opacity.value, 0);
      await tester.pump(const Duration(milliseconds: 125));
      await tester.pump();
      expect(label, findsNothing);
      expect(handoff, findsNothing);
      expect(tester.layers.whereType<ImageFilterLayer>(), isEmpty);
      expect(find.text('原值').hitTestable(), findsOneWidget);
      expect(changes, [2]);
    }
  });

  testWidgets('菜单外的点按和滑动只关闭菜单，下一次点击才交给下层', (tester) async {
    for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
      var downs = 0;
      var taps = 0;
      var drags = 0;
      final changes = <int?>[];
      await tester.pumpWidget(
        _host(
          Column(
            children: [
              Listener(
                onPointerDown: (_) => downs++,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => taps++,
                  onVerticalDragUpdate: (_) => drags++,
                  child: const SizedBox(
                    height: 80,
                    width: 220,
                    child: Center(child: Text('下层开关')),
                  ),
                ),
              ),
              const SizedBox(height: 180),
              FluxDropdown<int>(
                value: 1,
                label: '状态',
                items: _items,
                onChanged: changes.add,
              ),
            ],
          ),
        ),
      );
      final target = find.text('下层开关');
      for (final drag in [false, true]) {
        await tester.tap(find.text('状态'), kind: kind);
        await tester.pumpAndSettle();
        expect(find.byType(FluxMenuPanel), findsOneWidget);
        final offset = tester.getCenter(target);
        if (drag) {
          await tester.dragFrom(offset, const Offset(0, 52), kind: kind);
        } else {
          await tester.tapAt(offset, kind: kind);
        }
        await tester.pumpAndSettle();
        expect(find.byType(FluxMenuPanel), findsNothing);
        expect(changes, isEmpty);
        expect((downs, taps, drags), (0, 0, 0));
      }
      await tester.tap(target, kind: kind);
      await tester.pumpAndSettle();
      expect((downs, taps, drags), (1, 1, 0));
    }
  });

  testWidgets('展开中取消沿原轨迹收起，不回写、不留下遮罩', (tester) async {
    final changes = <int?>[];
    await tester.pumpWidget(
      _host(
        FluxDropdown<int>(
          value: 1,
          label: '状态',
          items: _items,
          onChanged: changes.add,
        ),
      ),
    );
    await tester.tap(find.text('状态'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 85));
    final label = find.text('其他');
    final before = tester.getRect(label);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(tester.getRect(label), before);
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.getRect(label).width, lessThan(before.width));
    await tester.pumpAndSettle();
    expect(changes, isEmpty);
    expect(label, findsNothing);
    expect(find.text('状态').hitTestable(), findsOneWidget);
  });

  testWidgets('减少动态时菜单首帧即完整展开，选择后即刻关闭', (tester) async {
    final changes = <int?>[];
    await tester.pumpWidget(
      _host(
        FluxDropdown<int>(
          value: 1,
          label: '状态',
          items: _items,
          onChanged: changes.add,
        ),
        reducedMotion: true,
      ),
    );
    await tester.tap(find.text('状态'));
    await tester.pump();
    final label = find.text('其他');
    expect(label.hitTestable(), findsOneWidget);
    final initial = tester.getRect(label);
    await tester.pumpAndSettle();
    expect(tester.getRect(label), initial);
    await tester.tap(label);
    await tester.pump();
    await tester.pump();
    expect(changes, [2]);
    expect(label, findsNothing);
  });

  testWidgets('大字下整组换行，方向键打开后可通过 Escape 返回选择行', (tester) async {
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      _host(
        FluxDropdownFormField<int>(
          label: '状态（可选）',
          items: _items,
          initialValue: 1,
          focusNode: focus,
          onChanged: (_) => fail('取消不应回写'),
        ),
        scale: 1.8,
      ),
    );
    expect(
      tester.getRect(arrow).top,
      greaterThan(tester.getRect(find.text('状态（可选）')).bottom),
    );
    focus.requestFocus();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    expect(find.byType(FluxMenuPanel), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.byType(FluxMenuPanel), findsNothing);
    expect(focus.hasFocus, isTrue);
  });

  testWidgets('独立等宽菜单从字段上下边缘揭开，收起时末项保持原位', (tester) async {
    for (final above in [false, true]) {
      await tester.pumpWidget(
        _host(
          Align(
            alignment: above ? Alignment.bottomCenter : Alignment.topCenter,
            child: FluxDropdown<int>(
              items: _items,
              value: 1,
              isExpanded: true,
              onChanged: (_) {},
            ),
          ),
        ),
      );
      final bounds = tester.getRect(find.byType(FluxDropdown<int>));
      await tester.tap(find.text('当前'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 40));
      final opening = tester.getRect(find.text('其他'));
      await tester.pumpAndSettle();
      final target = tester.getRect(find.text('其他'));
      expect(opening, target);
      if (above) {
        expect(target.bottom, lessThan(bounds.top));
      } else {
        expect(target.top, greaterThan(bounds.bottom));
      }
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 70));
      expect(tester.getRect(find.text('其他')), target);
      await tester.pumpAndSettle();
      expect(find.text('其他'), findsNothing);
    }
  });

  testWidgets('传入自定义单箭头时不叠加双箭头，保留开合翻转', (tester) async {
    const icon = FluxGlyph(FluxGlyphKind.chevronDown);
    await tester.pumpWidget(
      _host(
        FluxDropdown<int>(
          value: 1,
          items: _items,
          icon: icon,
          onChanged: (_) {},
        ),
      ),
    );
    expect(arrow, findsNothing);
    final custom = find.byWidget(icon);
    final rotation = find.ancestor(
      of: custom,
      matching: find.byType(AnimatedRotation),
    );
    await tester.tap(custom);
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedRotation>(rotation).turns, .5);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<AnimatedRotation>(rotation).turns, 0);
  });
}
