import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';

import 'support.dart';

void main() {
  testWidgets('任务名称独立于读数，未知、零、越界和恢复时进度环与进度条一致', (tester) async {
    for (final (value, reading) in <(double?, String)>[
      (null, ''),
      (0, '0%'),
      (.375, '38%'),
      (1.2, '100%'),
      (-.1, '0%'),
      (null, ''),
    ]) {
      await tester.pumpWidget(
        progressHost(
          Column(
            children: [
              FluxCircularProgress(value: value, semanticLabel: '下载附件'),
              FluxLinearProgress(value: value, semanticLabel: '同步收藏'),
            ],
          ),
        ),
      );
      for (final label in ['下载附件', '同步收藏']) {
        final task = find.bySemanticsLabel(label);
        expect(task, findsOneWidget);
        expect(tester.getSemantics(task).value, reading);
      }
    }
  });

  testWidgets('运行中关闭动画会停掉波形和旋转，恢复后只驱动未完成的任务', (tester) async {
    Future<void> render(MediaQueryData data, double? value) =>
        tester.pumpWidget(
          progressHost(
            MediaQuery(
              data: data,
              child: Column(
                children: [
                  FluxCircularProgress(value: value),
                  FluxLinearProgress(value: value),
                ],
              ),
            ),
          ),
        );

    for (final data in const [
      MediaQueryData(reduceMotion: true),
      MediaQueryData(disableAnimations: true),
    ]) {
      await render(const MediaQueryData(), null);
      await tester.pump(const Duration(milliseconds: 80));
      expect(tester.hasRunningAnimations, isTrue);
      await render(data, null);
      expect(tester.hasRunningAnimations, isFalse);
      await render(data, .5);
      expect(tester.hasRunningAnimations, isFalse);
      await render(const MediaQueryData(), .5);
      expect(tester.hasRunningAnimations, isTrue);
      await render(const MediaQueryData(), 1);
      await tester.pump(const Duration(milliseconds: 600));
      expect(tester.hasRunningAnimations, isFalse);
    }
  });

  testWidgets('减少动态时进度可跨越振幅阈值且不触发过渡', (tester) async {
    for (final value in [0.0, 0.5, 1.0]) {
      await tester.pumpWidget(
        progressHost(
          MediaQuery(
            data: const MediaQueryData(reduceMotion: true),
            child: Column(
              children: [
                FluxCircularProgress(value: value),
                FluxLinearProgress(value: value),
              ],
            ),
          ),
        ),
      );
      for (final type in [FluxCircularProgress, FluxLinearProgress]) {
        expect(
          tester.getSemantics(find.byType(type)).value,
          '${(value * 100).round()}%',
        );
      }
      expect(tester.hasRunningAnimations, isFalse);
    }
  });

  testWidgets('确定态进度推进与振幅开合不抛错', (tester) async {
    for (final v in [0.0, 0.05, 0.5, 0.96, 1.0]) {
      await tester.pumpWidget(progressHost(FluxCircularProgress(value: v)));
      expect(
        tester.getSemantics(find.byType(FluxCircularProgress)).value,
        '${(v * 100).round()}%',
      );
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('不定态弧追逐多周期不抛错', (tester) async {
    await tester.pumpWidget(progressHost(const FluxCircularProgress()));
    // 覆盖多个 1333ms 弧节拍与 2222ms 旋转节拍。
    for (var i = 0; i < 40; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('不定态→确定态切换连续(toast 场景)', (tester) async {
    double? value;
    late StateSetter setter;
    await tester.pumpWidget(
      progressHost(
        StatefulBuilder(
          builder: (context, setState) {
            setter = setState;
            return Center(child: FluxCircularProgress(value: value));
          },
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));
    setter(() => value = 0.3);
    await tester.pump(const Duration(milliseconds: 300));
    setter(() => value = 0.97);
    await tester.pump(const Duration(milliseconds: 600));
    expect(tester.takeException(), isNull);
  });
}
