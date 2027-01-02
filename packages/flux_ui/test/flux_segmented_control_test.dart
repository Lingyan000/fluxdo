import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flux_ui/src/segment_track.dart';

import 'support.dart';

Widget _host({
  int selected = 0,
  ValueChanged<int>? onSelected,
  double width = 240,
  double scale = 1,
  bool reduced = false,
  TextDirection direction = TextDirection.ltr,
  List<String> options = const ['轻松', '标准', '紧凑'],
  int maxSegments = 4,
  WidgetBuilder? fallbackBuilder,
  ScrollController? scroll,
}) {
  final control = FluxSegmentedControl<int>(
    selected: selected,
    onSelected: onSelected,
    maxSegments: maxSegments,
    fallbackBuilder: fallbackBuilder,
    items: [
      for (final (index, label) in options.indexed)
        FluxSegment(value: index, label: label, enabled: index != 1),
    ],
  );
  return WidgetsApp(
    color: testTheme.colors.surface,
    builder: (context, _) => Directionality(
      textDirection: direction,
      child: MediaQuery(
        data: MediaQueryData(
          textScaler: TextScaler.linear(scale),
          reduceMotion: reduced,
          gestureSettings: const DeviceGestureSettings(touchSlop: 8),
        ),
        child: FluxTheme(
          data: testTheme,
          child: Center(
            child: SizedBox(
              width: width,
              child: scroll == null
                  ? control
                  : SingleChildScrollView(
                      controller: scroll,
                      child: Column(
                        children: [
                          const SizedBox(height: 150),
                          control,
                          const SizedBox(height: 1000),
                        ],
                      ),
                    ),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  final track = find.byType(SegmentTrack);
  final menu = find.byType(FluxDropdown<int>);
  double position(WidgetTester tester) =>
      tester.widget<SegmentTrack>(track).position.value;

  testWidgets('宽桌面的设置分段共用宽度，窄窗、长文案和触屏按实际空间布局', (tester) async {
    Future<Rect> show(
      double width, {
      bool desktop = true,
      List<String> labels = const ['a', 'b', 'c'],
    }) async {
      await tester.pumpWidget(
        FluxAdaptiveScope(
          platform: desktop ? TargetPlatform.windows : TargetPlatform.android,
          input: desktop ? FluxInput.desktop : FluxInput.touchOnly,
          child: _host(options: labels, width: width),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      return tester.getRect(track);
    }

    final three = await show(720);
    expect(three.width, 360);
    expect(three.center.dx, 400);
    expect((await show(720, labels: const ['x', 'y'])).width, three.width);
    expect(
      (await show(720, labels: const ['abcdefghijklm', 'b', 'c'])).width,
      greaterThan(360),
    );
    expect((await show(270)).width, 270);
    expect((await show(720, desktop: false)).width, 720);
  });

  testWidgets('单选仅跟随宿主确认，连续切换从当前位置折返，减少动态时直接定位', (tester) async {
    final calls = <int>[];
    Widget build(int index, {bool reduced = false}) =>
        _host(selected: index, onSelected: calls.add, reduced: reduced);
    await tester.pumpWidget(build(0));
    expect(tester.getSize(track), const Size(240, 48));
    await tester.tap(find.text('轻松'));
    await tester.tap(find.text('标准'));
    await tester.tap(find.text('紧凑'));
    await tester.pumpAndSettle();
    expect(calls, [2]);
    expect(position(tester), 0);
    await tester.pumpWidget(build(2));
    await tester.pump(const Duration(milliseconds: 50));
    final midway = position(tester);
    expect(midway, inExclusiveRange(0, 2));
    await tester.pumpWidget(build(0));
    expect(position(tester), closeTo(midway, .001));
    await tester.pumpAndSettle();
    expect(position(tester), 0);
    await tester.pumpWidget(build(2, reduced: true));
    expect(position(tester), 2);
    expect(calls, [2]);
  });

  for (final direction in TextDirection.values) {
    testWidgets('横拖时只跟手，松手后仅请求一次，宿主拒绝时从原处收回 $direction', (tester) async {
      final calls = <int>[];
      await tester.pumpWidget(
        _host(direction: direction, onSelected: calls.add),
      );
      final sign = direction == TextDirection.ltr ? 1.0 : -1.0;
      final drag = await tester.startGesture(tester.getCenter(find.text('轻松')));
      await drag.moveBy(Offset(sign * 32, 0));
      await tester.pump();
      expect(position(tester), closeTo(.4, .001));
      await drag.moveBy(Offset(sign * 104, 0));
      await tester.pump();
      expect(position(tester), closeTo(1.7, .001));
      expect(calls, isEmpty);
      await drag.up();
      await tester.pump();
      expect(calls, [2]);
      expect(position(tester), closeTo(1.7, .001));
      await tester.pumpAndSettle();
      expect(position(tester), 0);
      expect(calls, [2]);
    });

    testWidgets('左右键按视觉方向跳过禁用项，回车只确认一次 $direction', (tester) async {
      final calls = <int>[];
      await tester.pumpWidget(
        _host(direction: direction, onSelected: calls.add),
      );
      FocusNode focus(String label) =>
          Focus.of(tester.element(find.text(label)));
      focus('轻松').requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(
        direction == TextDirection.ltr
            ? LogicalKeyboardKey.arrowRight
            : LogicalKeyboardKey.arrowLeft,
      );
      await tester.pump();
      expect(focus('紧凑').hasFocus, isTrue);
      expect(calls, isEmpty);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(calls, [2]);
      await tester.pumpWidget(_host(direction: direction));
      await tester.tap(find.text('紧凑'));
      await tester.pumpAndSettle();
      expect(calls, [2]);
    });
  }

  testWidgets('宿主接纳拖动时从预览位置吸附，确认后才反馈一次', (tester) async {
    final calls = <int>[];
    final feedback = <Object?>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'HapticFeedback.vibrate') feedback.add(call.arguments);
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await tester.pumpWidget(_host(onSelected: calls.add));
    final drag = await tester.startGesture(tester.getCenter(find.text('轻松')));
    await drag.moveBy(const Offset(140, 0));
    await tester.pump();
    expect(position(tester), closeTo(1.75, .001));
    expect(feedback, isEmpty);
    await drag.up();
    expect(calls, [2]);
    expect(feedback, isEmpty);
    await tester.pumpWidget(_host(selected: 2, onSelected: calls.add));
    expect(position(tester), closeTo(1.75, .001));
    await tester.pump(const Duration(milliseconds: 40));
    expect(position(tester), inInclusiveRange(1.75, 2));
    await tester.pumpAndSettle();
    expect(position(tester), 2);
    expect(feedback, ['HapticFeedbackType.selectionClick']);
  });

  testWidgets('禁用项、取消和中途禁用均不提交，减少动态时松手即复位', (tester) async {
    final calls = <int>[];
    await tester.pumpWidget(_host(onSelected: calls.add, reduced: true));
    Future<TestGesture> move(String label, double dx) async {
      final drag = await tester.startGesture(
        tester.getCenter(find.text(label)),
      );
      await drag.moveBy(Offset(dx, 0));
      await tester.pump();
      return drag;
    }

    final disabled = await move('轻松', 80);
    await disabled.up();
    await tester.pump();
    expect(position(tester), 0);
    final disabledStart = await move('标准', 80);
    expect(position(tester), 0);
    await disabledStart.up();
    final cancelled = await move('轻松', 160);
    expect(position(tester), 2);
    await cancelled.cancel();
    await tester.pump();
    expect(position(tester), 0);
    final interrupted = await move('轻松', 160);
    await tester.pumpWidget(_host(reduced: true));
    await interrupted.up();
    await tester.pumpAndSettle();
    expect(position(tester), 0);
    expect(calls, isEmpty);
  });

  testWidgets('按住另一项就预览，滚动取消后恢复，松手才请求确认', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final calls = <int>[];
    await tester.pumpWidget(_host(scroll: scroll, onSelected: calls.add));
    final last = find.text('紧凑');
    final drag = await tester.startGesture(tester.getCenter(last));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(position(tester), inExclusiveRange(0, 2));
    await tester.pumpAndSettle();
    expect(position(tester), 2);
    expect(tester.widget<SegmentTrack>(track).squeeze!.value, 1);
    expect(calls, isEmpty);
    await drag.moveBy(const Offset(0, -34));
    await drag.moveBy(const Offset(0, -42));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    expect(position(tester), 0);
    expect(tester.widget<SegmentTrack>(track).squeeze!.value, 0);
    await drag.up();
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    await tester.pumpWidget(_host(onSelected: calls.add, reduced: true));
    final tap = await tester.startGesture(tester.getCenter(last));
    await tester.pump();
    expect(position(tester), 2);
    expect(tester.widget<SegmentTrack>(track).squeeze!.value, 0);
    expect(calls, isEmpty);
    await tap.up();
    await tester.pump();
    expect(calls, [2]);
    expect(position(tester), 0);
  });

  testWidgets('纵向先越过设备阈值时由外层滚动，后续横移不切换', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final calls = <int>[];
    await tester.pumpWidget(_host(scroll: scroll, onSelected: calls.add));
    final drag = await tester.startGesture(tester.getCenter(find.text('轻松')));
    await drag.moveBy(const Offset(16, -10));
    await drag.moveBy(const Offset(28, -30));
    await drag.moveBy(const Offset(110, -65));
    await tester.pump();
    expect(scroll.offset, greaterThan(40));
    expect(position(tester), 0);
    await drag.up();
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
  });

  testWidgets('常显选择可以在宽度或项数不满足时替换菜单，恢复后仍显示当前项', (tester) async {
    Widget alternative(BuildContext _) => const Text('全部选项');
    for (final page in [
      _host(width: 140, fallbackBuilder: alternative),
      _host(width: 180, scale: 2, fallbackBuilder: alternative),
      _host(options: ['a', 'b', 'c', 'd', 'e'], fallbackBuilder: alternative),
    ]) {
      await tester.pumpWidget(page);
      expect(find.text('全部选项'), findsOneWidget);
      expect(menu, findsNothing);
      expect(track, findsNothing);
    }
    await tester.pumpWidget(
      _host(
        options: ['a', 'b', 'c', 'd', 'e'],
        width: 280,
        selected: 2,
        maxSegments: 5,
        fallbackBuilder: alternative,
      ),
    );
    expect(find.text('全部选项'), findsNothing);
    expect(position(tester), 2);
    expect(tester.widget<SegmentTrack>(track).count, 5);
  });

  testWidgets('大字号、翻译长标签和选项增多时用菜单，恢复后不丢值', (tester) async {
    for (final page in [
      _host(width: 138, selected: 2),
      _host(width: 176, scale: 2, selected: 2),
      _host(options: ['A', 'Longest option in the group', 'B'], selected: 2),
      _host(width: 640, options: ['a', 'b', 'c', 'd', 'e'], selected: 2),
    ]) {
      await tester.pumpWidget(page);
      expect(track, findsNothing);
      final dropdown = tester.widget<FluxDropdown<int>>(menu);
      expect(dropdown.value, 2);
      expect(dropdown.items[1].enabled, isFalse);
      expect(tester.getSize(menu).height, greaterThanOrEqualTo(48));
      expect(tester.takeException(), isNull);
    }
    await tester.pumpWidget(_host(selected: 2));
    expect(menu, findsNothing);
    expect(position(tester), 2);
  });
}
