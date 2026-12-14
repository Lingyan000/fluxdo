import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/content/discourse_html_content/builders/android_iframe_mount.dart';

void main() {
  Widget list(ScrollController controller, List<int> created) => Directionality(
    textDirection: TextDirection.ltr,
    child: ListView.builder(
      controller: controller,
      physics: const ClampingScrollPhysics(),
      scrollCacheExtent: const ScrollCacheExtent.pixels(0),
      itemExtent: 600,
      itemCount: 50,
      itemBuilder: (_, index) => AndroidIframeMount(
        key: ValueKey(index),
        builder: (_) => _Probe(onMount: () => created.add(index)),
      ),
    ),
  );

  testWidgets('高速惯性滚动跳过沿途实例，减速时自动加载仍在列表中的卡片', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final created = <int>[];
    await tester.pumpWidget(list(controller, created));
    expect(created, [0]);
    (controller.position as ScrollPositionWithSingleContext).goBallistic(10000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 150));
    expect(controller.offset, greaterThan(600));
    expect(created, [0]);
    await tester.pump(const Duration(milliseconds: 100));
    expect(created, [0]);
    await tester.pumpAndSettle();
    final top = (controller.offset / 600).floor();
    expect(created, isNot(contains(1)));
    expect(created, contains(top));
  });

  testWidgets('手指快速拖动时跳过新实例，拖慢后无需松手就开始加载', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);
    final created = <int>[];
    await tester.pumpWidget(list(controller, created));
    final finger = await tester.startGesture(const Offset(200, 500));
    await finger.moveBy(const Offset(0, -40));
    await tester.pump(const Duration(milliseconds: 10));
    for (var i = 0; i < 4; i++) {
      await finger.moveBy(const Offset(0, -70));
      await tester.pump(const Duration(milliseconds: 10));
      expect(created, [0]);
    }
    expect(controller.offset, greaterThan(200));
    await finger.moveBy(const Offset(0, -2));
    await tester.pump(const Duration(milliseconds: 10));
    expect(created, [0, 1]);
    await finger.up();
    await tester.pumpAndSettle();
  });

  testWidgets('同一帧只创建一个，已挂载的实例不因滚动退回占位', (tester) async {
    final controller = ScrollController(initialScrollOffset: 300);
    addTearDown(controller.dispose);
    final created = <int>[];
    await tester.pumpWidget(list(controller, created));
    expect(created, [0]);
    await tester.pump();
    expect(created, [0, 1]);
    final first = tester.state(find.byType(_Probe).first);
    (controller.position as ScrollPositionWithSingleContext).goBallistic(6000);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.state(find.byType(_Probe).first), same(first));
    expect(created, [0, 1]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('等待中的卡片卸载后取消下一帧的创建', (tester) async {
    final controller = ScrollController(initialScrollOffset: 300);
    addTearDown(controller.dispose);
    final created = <int>[];
    await tester.pumpWidget(list(controller, created));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(created, [0]);
    expect(tester.takeException(), isNull);
  });
}

class _Probe extends StatefulWidget {
  const _Probe({required this.onMount});
  final VoidCallback onMount;

  @override
  State<_Probe> createState() => _ProbeState();
}

class _ProbeState extends State<_Probe> {
  @override
  void initState() {
    super.initState();
    widget.onMount();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.expand();
}
