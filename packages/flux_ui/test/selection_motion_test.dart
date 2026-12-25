import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('连续切换沿用当前位置，系统减弱动效后立即就位并停止调度', (tester) async {
    late double current;
    late double velocity;
    Future<void> show(int index, {bool reduced = false}) => tester.pumpWidget(
      MediaQuery(
        data: MediaQueryData(reduceMotion: reduced),
        child: FluxSelectionMotion(
          index: index,
          spring: SpringDescription.withDampingRatio(
            mass: 1,
            stiffness: 800,
            ratio: .6,
          ),
          builder: (_, position, speed) {
            current = position;
            velocity = speed;
            return const SizedBox();
          },
        ),
      ),
    );
    await show(0);
    expect(current, 0);
    await show(2);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    final mid = current;
    expect(mid, inExclusiveRange(0, 2));
    expect(velocity, greaterThan(0));
    await show(0);
    expect(current, mid);
    await show(0, reduced: true);
    expect(current, 0);
    expect(velocity, 0);
    expect(tester.hasRunningAnimations, isFalse);
    await show(1, reduced: true);
    expect(current, 1);
    await show(1);
    await show(2);
    expect(tester.hasRunningAnimations, isTrue);
    await tester.pumpAndSettle();
    expect(current, 2);
  });
}
