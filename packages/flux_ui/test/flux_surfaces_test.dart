import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

void main() {
  testWidgets('透明角区不拦截下层输入，尺寸更新后命中轮廓与绘制同步', (tester) async {
    var back = 0;
    var front = 0;
    Widget host(double side, {bool clear = false}) => progressHost(
      Stack(
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => back++,
            child: const SizedBox.square(dimension: 180),
          ),
          GestureDetector(
            onTap: () => front++,
            child: FluxSurface(
              kind: clear ? FluxSurfaceKind.clear : FluxSurfaceKind.solid,
              shape: const CircleBorder(),
              child: SizedBox.square(dimension: side),
            ),
          ),
        ],
      ),
    );
    await tester.pumpWidget(host(160));
    final origin = tester.getTopLeft(find.byType(FluxSurface));
    await tester.tapAt(origin + const Offset(6, 6));
    await tester.tapAt(origin + const Offset(72, 72));
    expect((front, back), (1, 1));
    await tester.pumpWidget(host(80));
    await tester.tapAt(origin + const Offset(72, 72));
    await tester.tapAt(origin + const Offset(40, 40));
    expect((front, back), (2, 2));
    await tester.pumpWidget(host(80, clear: true));
    await tester.tapAt(origin + const Offset(40, 40));
    expect((front, back), (2, 3));
  });

  testWidgets('页面底色与模糊降级色分别来自对应主题角色，降级时保留内容', (tester) async {
    const frame = FluxBlurSurface(
      radius: 20,
      child: SizedBox(width: 180, height: 48, child: Text('操作区')),
    );
    await tester.pumpWidget(
      progressHost(
        const BlurSettingsScope(
          settings: BlurSettings(enabled: false),
          child: PageBackdrop(child: frame),
        ),
      ),
    );
    expect(
      tester.widget<ColoredBox>(find.byType(ColoredBox).first).color,
      testTheme.colors.page,
    );
    final tint = tester.widget<ColoredBox>(
      find.descendant(
        of: find.byWidget(frame),
        matching: find.byType(ColoredBox),
      ),
    );
    expect(tint.color, testTheme.colors.blurTint);
    expect(find.byType(BackdropFilter), findsNothing);
    expect(tester.getSize(find.byWidget(frame)), const Size(180, 48));
    expect(find.text('操作区'), findsOneWidget);
  });

  testWidgets('空态在没有宿主主题或路由的树中保留说明和操作', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      progressHost(
        FluxEmptyState(
          icon: const SizedBox.shrink(),
          title: '没有结果',
          message: '请调整条件',
          animate: false,
          action: FluxButton(onPressed: () => taps++, child: const Text('重试')),
        ),
      ),
    );
    expect(find.text('没有结果'), findsOneWidget);
    expect(find.text('请调整条件'), findsOneWidget);
    await tester.tap(find.text('重试'));
    expect(taps, 1);
  });
}
