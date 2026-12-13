import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:fluxdo/widgets/common/recent_items_list_view.dart';

void main() {
  testWidgets('只复用最近离屏且允许保留的条目，数据刷新不重建已淘汰的卡片', (tester) async {
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    final built = <int>[];
    Widget list(int version, {int count = 90}) => Directionality(
      textDirection: TextDirection.ltr,
      child: RecentItemsListView(
        controller: scroll,
        padding: EdgeInsets.zero,
        itemCount: count,
        capacity: 3,
        canRetain: (i) => i.isEven,
        itemBuilder: (_, i) {
          built.add(i);
          return SizedBox(key: ValueKey((version, i)), height: 100);
        },
      ),
    );
    Finder item(int version, int index) =>
        find.byKey(ValueKey((version, index)), skipOffstage: false);

    await tester.pumpWidget(list(0));
    final original = tester.element(item(0, 6));
    scroll.jumpTo(1075);
    await tester.pump();
    for (var i = 0; i < 8; i++) {
      expect(item(0, i), i > 0 && i.isEven ? findsOneWidget : findsNothing);
    }
    scroll.jumpTo(0);
    await tester.pump();
    expect(tester.element(item(0, 6)), same(original));
    scroll.jumpTo(1075);
    await tester.pump();
    built.clear();
    await tester.pumpWidget(list(1));
    expect(scroll.offset, 1075);
    expect(built, everyElement(greaterThanOrEqualTo(8)));
    expect(item(0, 6), findsNothing);
    expect(item(1, 10), findsOneWidget);
    scroll.jumpTo(0);
    await tester.pump();
    expect(item(1, 6), findsOneWidget);
    expect(tester.element(item(1, 6)), isNot(same(original)));

    // 筛选和回顶同帧发生，之前离屏的索引立即变成可见项。
    scroll.jumpTo(1075);
    await tester.pump();
    scroll.jumpTo(0);
    await tester.pumpWidget(list(2, count: 3));
    await tester.pumpAndSettle();
    expect(item(2, 2), findsOneWidget);
    expect(item(1, 2), findsNothing);
    expect(item(1, 6), findsNothing);
    await tester.pumpWidget(list(3));
    await tester.pumpAndSettle();
    expect(item(3, 6), findsOneWidget);
  });
}
