import 'dart:async';

import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

Widget _host({
  required Future<void> Function() refresh,
  GlobalKey<FluxRefreshIndicatorState>? indicator,
  bool reduced = false,
  FluxRefreshBuilder? artwork,
}) {
  final list = FluxRefreshIndicator(
    key: indicator,
    semanticLabel: '更新内容',
    triggerDistance: 100,
    onRefresh: refresh,
    child: ListView(
      physics: const AlwaysScrollableScrollPhysics(
        parent: ClampingScrollPhysics(),
      ),
      children: const [SizedBox(height: 1200)],
    ),
  );
  return progressHost(
    MediaQuery(
      data: MediaQueryData(reduceMotion: reduced),
      child: artwork == null
          ? list
          : FluxRefreshTheme(builder: artwork, child: list),
    ),
  );
}

void main() {
  testWidgets('独立窗口下拉取消不中断列表，越过阈值后只提交一次', (tester) async {
    var requests = 0;
    final done = Completer<void>();
    final indicator = GlobalKey<FluxRefreshIndicatorState>();
    await tester.pumpWidget(
      _host(
        indicator: indicator,
        refresh: () {
          requests++;
          return done.future;
        },
      ),
    );
    final list = find.byType(Scrollable);
    final state = tester.state<ScrollableState>(list);
    final progress = find.byType(FluxCircularProgress);
    final first = await tester.startGesture(const Offset(100, 100));
    await first.moveBy(const Offset(0, 24));
    await first.moveBy(const Offset(0, 30));
    await tester.pump();
    expect(
      tester.widget<FluxCircularProgress>(progress).value,
      inExclusiveRange(0, 1),
    );
    await first.up();
    await tester.pumpAndSettle();
    expect(requests, 0);
    expect(progress, findsNothing);
    expect(tester.state<ScrollableState>(list), same(state));

    final second = await tester.startGesture(const Offset(100, 100));
    await second.moveBy(const Offset(0, 24));
    await second.moveBy(const Offset(0, 140));
    await tester.pump();
    await second.up();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    expect(requests, 1);
    expect(tester.widget<FluxCircularProgress>(progress).value, isNull);
    expect(find.bySemanticsLabel('更新内容'), findsOneWidget);
    final waiting = indicator.currentState!.show();
    expect(indicator.currentState!.show(), same(waiting));
    done.complete();
    await tester.pumpAndSettle();
    await waiting;
    expect(requests, 1);
    expect(progress, findsNothing);
    expect(tester.state<ScrollableState>(list), same(state));
  });

  testWidgets('宿主图案复用同一进度，减弱动态时立即进入等待并在完成后退出', (tester) async {
    final key = GlobalKey<FluxRefreshIndicatorState>();
    final done = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      _host(
        indicator: key,
        reduced: true,
        refresh: () {
          calls++;
          return done.future;
        },
        artwork:
            (
              _, {
              required progress,
              required refreshing,
              required size,
              required color,
            }) => SizedBox.square(key: ValueKey(refreshing), dimension: size),
      ),
    );
    final waiting = key.currentState!.show();
    await tester.pump();
    await tester.pump();
    expect(calls, 1);
    expect(find.byType(FluxCircularProgress), findsNothing);
    expect(
      tester.getSize(find.byKey(const ValueKey(true))),
      const Size.square(38),
    );
    done.complete();
    await tester.pump();
    await tester.pump();
    await waiting;
    expect(find.byKey(const ValueKey(true)), findsNothing);
    expect(find.byKey(const ValueKey(false)), findsNothing);
  });

  for (final synchronous in [true, false]) {
    testWidgets('刷新异常只上报一次，下一次可以重试，是否同步=$synchronous', (tester) async {
      final key = GlobalKey<FluxRefreshIndicatorState>();
      final error = StateError('未更新');
      var calls = 0;
      await tester.pumpWidget(
        _host(
          indicator: key,
          reduced: true,
          refresh: () {
            if (++calls > 1) return Future<void>.value();
            if (synchronous) throw error;
            return Future<void>.error(error);
          },
        ),
      );
      final done = key.currentState!.show();
      await tester.pumpAndSettle();
      await done;
      expect(tester.takeException(), same(error));
      expect(find.byType(FluxCircularProgress), findsNothing);
      final retry = key.currentState!.show();
      await tester.pumpAndSettle();
      await retry;
      expect(tester.takeException(), isNull);
      expect(calls, 2);
    });
  }

  testWidgets('等待期间关闭窗口会解除等待，迟到的回调不会更新已销毁的列表', (tester) async {
    final key = GlobalKey<FluxRefreshIndicatorState>();
    final done = Completer<void>();
    await tester.pumpWidget(_host(indicator: key, refresh: () => done.future));
    var returned = false;
    key.currentState!.show().then((_) {
      returned = true;
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 240));
    expect(returned, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(returned, isTrue);
    done.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });
}
