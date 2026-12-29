import 'package:app_icons/app_icons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

void main() {
  const slot = ValueKey('slot');

  Widget action(
    int token, {
    bool liked = false,
    bool boost = false,
    bool enabled = true,
    MediaQueryData media = const MediaQueryData(),
  }) => MediaQuery(
    data: media,
    child: TickerMode(
      enabled: enabled,
      child: Center(
        child: SizedBox.square(
          key: slot,
          dimension: 36,
          child: boost
              ? AppActionIcon.boost(
                  playToken: token,
                  size: 18,
                  color: FluxSwatches.black,
                )
              : AppActionIcon.like(
                  playToken: token,
                  selected: liked,
                  size: 18,
                  color: FluxSwatches.black,
                ),
        ),
      ),
    ),
  );

  double fill(WidgetTester tester) =>
      tester.widget<AppIcon>(find.byType(AppIcon)).fill!;

  testWidgets('挂载、同步和滚回列表只显示当前状态，不补播点赞', (tester) async {
    await tester.pumpWidget(action(0));
    expect(fill(tester), 0);
    await tester.pumpWidget(action(0, liked: true));
    expect(fill(tester), 1);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(action(2, liked: true));
    expect(fill(tester), 1);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('主动点赞只播放一次，回滚立即恢复线框且占位稳定', (tester) async {
    await tester.pumpWidget(action(0));
    final rect = tester.getRect(find.byKey(slot));
    await tester.pumpWidget(action(1, liked: true));
    await tester.pump(const Duration(milliseconds: 42));
    final progress = fill(tester);
    expect(progress, inExclusiveRange(0, 1));
    await tester.pumpWidget(action(1, liked: true));
    expect(fill(tester), progress);
    await tester.pumpWidget(action(1));
    expect(fill(tester), 0);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.pumpWidget(action(2, liked: true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(fill(tester), 1);
    expect(tester.getRect(find.byKey(slot)), rect);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('Boost 向右上推进后归位，连点不叠加，不变为已发送', (tester) async {
    await tester.pumpWidget(action(0, boost: true));
    final glyph = find.byType(AppIcon);
    final origin = tester.getCenter(glyph);
    final rect = tester.getRect(find.byKey(slot));
    await tester.pumpWidget(action(1, boost: true));
    await tester.pump(const Duration(milliseconds: 130));
    expect(tester.getCenter(glyph).dx, greaterThan(origin.dx));
    expect(tester.getCenter(glyph).dy, lessThan(origin.dy));
    expect(fill(tester), 0);
    expect(tester.getRect(find.byKey(slot)), rect);
    await tester.pumpWidget(action(2, boost: true));
    await tester.pump(const Duration(milliseconds: 135));
    expect(tester.getCenter(glyph), origin);
    expect(fill(tester), 0);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('减少动态效果、关闭动画或隐藏时立即展示最终状态', (tester) async {
    for (final (media, enabled) in const [
      (MediaQueryData(reduceMotion: true), true),
      (MediaQueryData(disableAnimations: true), true),
      (MediaQueryData(), false),
    ]) {
      await tester.pumpWidget(action(0, media: media, enabled: enabled));
      await tester.pumpWidget(
        action(1, liked: true, media: media, enabled: enabled),
      );
      expect(fill(tester), 1);
      expect(tester.binding.transientCallbackCount, 0);
      await tester.pumpWidget(action(1, liked: true));
      expect(fill(tester), 1);
      expect(tester.binding.transientCallbackCount, 0);
    }
  });
}
