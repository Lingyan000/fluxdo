import 'dart:ui' as ui;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/widgets/common/positioned_stream_list.dart';
import 'package:positioned_sliver_list/positioned_sliver_list.dart';

void main() {
  testWidgets('列表只在顶栏区域补画缓存行，跨行滚动不露白，不改变可见位置与命中', (tester) async {
    final scroll = ScrollController();
    final list = ListController();
    addTearDown(scroll.dispose);
    addTearDown(list.dispose);
    const white = Color(0xffffffff);
    const ink = Color(0xff14243a);
    final key = GlobalKey();
    int taps = 0;
    int builds = 0;
    await tester.pumpWidget(
      AppWindow(
        home: Center(
          child: RepaintBoundary(
            key: key,
            child: SizedBox(
              width: 200,
              height: 320,
              child: ColoredBox(
                color: white,
                child: Padding(
                  padding: const EdgeInsets.only(top: 80),
                  child: FluxRefreshIndicator(
                    onRefresh: () async {},
                    child: PositionedStreamList(
                      scrollController: scroll,
                      listController: list,
                      positionKey: 1,
                      cacheExtent: 300,
                      initialIndex: 0,
                      leadingPaintExtent: 56,
                      itemKeys: [for (var i = 0; i < 100; i++) 'row-$i'],
                      itemBuilder: (_, i) {
                        builds++;
                        return GestureDetector(
                          onTap: () => taps++,
                          child: SizedBox(
                            height: 40,
                            child: ColoredBox(
                              key: ValueKey(i),
                              color: i < 2 ? ink : white,
                            ),
                          ),
                        );
                      },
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
    final origin = tester.getTopLeft(find.byKey(key));
    final viewport = scroll.position.viewportDimension;
    expect(viewport, 240);
    scroll.jumpTo(80);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byKey(const ValueKey(2))).dy, origin.dy + 80);
    expect(builds, lessThan(25));
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(key),
    );
    final pixels = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final pixels = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
      image.dispose();
      return pixels;
    });
    int redAt(int y) => pixels!.getUint8(4 * (200 * y + 100));
    expect(redAt(23), 255);
    expect(redAt(24), 20);
    expect(redAt(79), 20);
    expect(redAt(80), 255);
    await tester.tapAt(origin + const Offset(100, 60));
    expect(taps, 0);
    await tester.tapAt(origin + const Offset(100, 90));
    expect(taps, 1);
    expect(scroll.offset, 80);
  });
}
