import 'package:app_icons/app_icons.dart';
import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget child, {bool reduced = false}) => AppWindow(
  home: FluxScaffold(
    body: MediaQuery(
      data: MediaQueryData(reduceMotion: reduced),
      child: SizedBox(width: 320, child: child),
    ),
  ),
);

BorderRadius _radius(WidgetTester tester, int index) {
  final clip = find.descendant(
    of: find.byType(FluxListItem).at(index),
    matching: find.byType(ClipRSuperellipse),
  );
  final shape = tester
      .widget<ClipRSuperellipse>(clip.first)
      .clipper!
      .getClip(tester.getSize(clip.first));
  return BorderRadius.only(
    topLeft: shape.tlRadius,
    topRight: shape.trRadius,
    bottomLeft: shape.blRadius,
    bottomRight: shape.brRadius,
  );
}

void main() {
  testWidgets('自定义布局共用分段轮廓，取消、右键和长按都不提交点击', (tester) async {
    final events = <String>[];
    await tester.pumpWidget(
      _host(
        FluxListGroup(
          children: [
            const SizedBox(height: 50),
            FluxListAction(
              onTap: () => events.add('点击'),
              onLongPress: () => events.add('长按'),
              onSecondaryTap: () => events.add('右键'),
              child: const SizedBox(
                height: 50,
                child: Center(child: Text('自定义')),
              ),
            ),
            const SizedBox(height: 50),
          ],
        ),
      ),
    );
    final target = find.text('自定义');
    final center = tester.getCenter(target);
    final finger = await tester.startGesture(center);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pump(const Duration(milliseconds: 180));
    expect(_radius(tester, 1).topLeft.x, greaterThan(5));
    await finger.cancel();
    await tester.pumpAndSettle();
    expect(_radius(tester, 1), BorderRadius.circular(5));
    await tester.longPress(target);
    await tester.pumpAndSettle();
    await tester.tap(
      target,
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await tester.pumpAndSettle();
    expect(events, ['长按', '右键']);
    await tester.tap(target);
    await tester.pumpAndSettle();
    expect(events, ['长按', '右键', '点击']);
  });

  testWidgets('鼠标停在角落仍命中，按下、移出和取消不挤动列表或重建内容', (tester) async {
    var builds = 0;
    var calls = 0;
    await tester.pumpWidget(
      _host(
        FluxListGroup(
          children: [
            const FluxListRow(title: Text('说明')),
            FluxListRow(
              title: Builder(
                builder: (_) {
                  builds++;
                  return const Text('主操作');
                },
              ),
              onTap: () => calls++,
            ),
            FluxListRow(title: const Text('禁用'), enabled: false, onTap: () {}),
          ],
        ),
      ),
    );
    final items = find.byType(FluxListItem);
    final bounds = tester.getRect(items.at(1));
    final label = tester.getRect(find.text('主操作'));
    final next = tester.getRect(items.last);
    final initialBuilds = builds;
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(items.first));
    await tester.pumpAndSettle();
    expect(_radius(tester, 0).bottomLeft.x, 5);
    final corner = bounds.topLeft + const Offset(2, 2);
    await mouse.moveTo(corner);
    await tester.pumpAndSettle(
      const Duration(milliseconds: 16),
      EnginePhase.sendSemanticsUpdate,
      const Duration(seconds: 2),
    );
    expect(_radius(tester, 1), BorderRadius.circular(15));
    await mouse.down(corner);
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(_radius(tester, 1), BorderRadius.circular(20));
    expect(tester.getRect(items.at(1)), bounds);
    expect(tester.getRect(find.text('主操作')), label);
    expect(tester.getRect(items.last), next);
    await mouse.cancel();
    await tester.pumpAndSettle();
    expect(_radius(tester, 1), BorderRadius.circular(15));
    await mouse.moveTo(next.center);
    await tester.pumpAndSettle();
    expect(_radius(tester, 1), BorderRadius.circular(5));
    expect(_radius(tester, 2).topLeft.x, 5);
    expect(builds, initialBuilds);
    expect(calls, 0);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('触摸按住后改为滚动，撤去反馈并把纵向手势交给外层', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    var taps = 0;
    await tester.pumpWidget(
      _host(
        ListView(
          controller: scroll,
          children: [
            const SizedBox(height: 180),
            FluxListGroup(
              children: [
                FluxListRow(title: const Text('操作'), onTap: () => taps++),
                const FluxListRow(title: Text('说明')),
              ],
            ),
            const SizedBox(height: 900),
          ],
        ),
      ),
    );
    final finger = await tester.startGesture(tester.getCenter(find.text('操作')));
    await tester.pump(const Duration(milliseconds: 120));
    await tester.pumpAndSettle();
    expect(_radius(tester, 0), BorderRadius.circular(20));
    await finger.moveBy(const Offset(0, -30));
    await tester.pump();
    await finger.moveBy(const Offset(0, -50));
    await tester.pumpAndSettle();
    expect(scroll.offset, greaterThan(0));
    expect(_radius(tester, 0).bottomLeft.x, 5);
    await finger.up();
    await tester.pumpAndSettle();
    expect(taps, 0);
  });

  testWidgets('内嵌平铺和描边组独立响应，子项不改变外层分段轮廓', (tester) async {
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(500, 500));
    addTearDown(mouse.removePointer);
    for (final mode in [FluxListMode.flat, FluxListMode.outlined]) {
      var calls = 0;
      await tester.pumpWidget(
        _host(
          FluxListGroup(
            children: [
              FluxListGroupStyleScope(
                style: FluxListGroupStyle(mode: mode),
                child: FluxListGroup(
                  children: [
                    FluxListRow(title: const Text('子操作'), onTap: () => calls++),
                    FluxSwitchRow(
                      title: const Text('子开关'),
                      value: false,
                      onChanged: (_) => calls++,
                    ),
                  ],
                ),
              ),
              const FluxListRow(title: Text('下一行')),
            ],
          ),
        ),
      );
      final outer = _radius(tester, 0);
      expect(outer.bottomLeft.x, 5);
      for (final label in ['子操作', '子开关']) {
        final target = find.text(label);
        await mouse.moveTo(tester.getCenter(target));
        await tester.pumpAndSettle();
        expect(_radius(tester, 0), outer);
        await tester.tap(target);
        await tester.pumpAndSettle();
      }
      expect(calls, 2);
    }
  });

  testWidgets('键盘聚焦开关行时沿轮廓描边，开关值不充当整行选择', (tester) async {
    final changes = <bool>[];
    await tester.pumpWidget(
      _host(
        FluxListGroup(
          children: [
            FluxSwitchRow(
              title: const Text('开关'),
              value: true,
              onChanged: changes.add,
            ),
            const FluxListRow(title: Text('说明')),
          ],
        ),
      ),
    );
    expect(_radius(tester, 0).bottomLeft.x, 5);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(_radius(tester, 0), BorderRadius.circular(20));
    expect(changes, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(changes, [false]);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pumpAndSettle();
    expect(_radius(tester, 0).bottomLeft.x, 5);
  });

  testWidgets('选中单选项不随悬停收小，切换和移除操作后旧行恢复', (tester) async {
    Widget host(int value) => _host(
      RadioGroup<int>(
        groupValue: value,
        onChanged: (_) {},
        child: FluxListGroup(
          children: [
            const FluxRadioRow(value: 0, title: Text('甲')),
            if (value >= 0)
              const FluxRadioRow(value: 1, title: Text('乙'))
            else
              const FluxListRow(title: Text('说明')),
          ],
        ),
      ),
    );
    await tester.pumpWidget(host(0));
    await tester.pumpAndSettle();
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('甲')));
    await tester.pumpAndSettle();
    expect(_radius(tester, 0), BorderRadius.circular(20));
    await tester.pumpWidget(host(1));
    await tester.pumpAndSettle();
    expect(_radius(tester, 0), BorderRadius.circular(15));
    expect(_radius(tester, 1), BorderRadius.circular(20));
    await tester.pumpWidget(host(-1));
    await tester.pumpAndSettle();
    expect(_radius(tester, 1).topLeft.x, 5);
  });

  testWidgets('宿主动作行保留选择、独立尾部操作和取消语义，换成说明后清空状态', (tester) async {
    var open = 0;
    var clear = 0;
    Widget host({bool selected = false, bool action = true}) => _host(
      FluxListGroup(
        children: [
          const FluxListRow(title: Text('第一项')),
          if (action)
            FluxListRow(
              title: const Text('详情'),
              selected: selected,
              onTap: () => open++,
              trailing: FluxIconButton(
                icon: const Icon(Symbols.clear),
                label: '清空',
                onPressed: () => clear++,
              ),
            )
          else
            const FluxListRow(title: Text('静态说明')),
        ],
      ),
    );
    await tester.pumpWidget(host());
    await tester.tap(find.byTooltip('清空'));
    await tester.pumpAndSettle();
    expect(clear, 1);
    expect(open, 0);
    await tester.tap(find.text('详情'));
    await tester.pumpAndSettle();
    expect(open, 1);
    await tester.pumpWidget(host(selected: true));
    await tester.pumpAndSettle();
    expect(_radius(tester, 1), BorderRadius.circular(20));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(500, 500));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('详情')));
    await tester.pumpAndSettle();
    expect(_radius(tester, 1), BorderRadius.circular(20));
    await tester.pumpWidget(host());
    await tester.pumpAndSettle();
    expect(_radius(tester, 1), BorderRadius.circular(15));
    await tester.pumpWidget(host(action: false));
    await tester.pumpAndSettle();
    expect(_radius(tester, 1).topLeft.x, 5);
    expect(open, 1);
  });

  testWidgets('懒加载条目复用主操作状态，减少动态时直接切换，尾部操作不联动', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _host(
        ListView.builder(
          itemCount: 2,
          itemBuilder: (_, index) => FluxListItem(
            index: index,
            count: 2,
            gap: 3,
            child: index == 0
                ? FluxListRow(title: const Text('打开'), onTap: () => taps++)
                : FluxListRow(
                    title: const Text('只读'),
                    trailing: FluxButton(
                      onPressed: () {},
                      child: const Text('更多'),
                    ),
                  ),
          ),
        ),
        reduced: true,
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(500, 500));
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('打开')));
    await tester.pump();
    expect(_radius(tester, 0), BorderRadius.circular(15));
    await tester.tap(find.text('打开'));
    await tester.pumpAndSettle();
    expect(taps, 1);
    await mouse.moveTo(tester.getCenter(find.text('更多')));
    await tester.pumpAndSettle();
    expect(_radius(tester, 0).bottomLeft.x, 5);
    expect(_radius(tester, 1).topLeft.x, 5);
  });
}
