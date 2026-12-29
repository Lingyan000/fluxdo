import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:flux_ui/src/bar_region.dart';

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('顶栏随正文重绘切换局部合成，保留点击与滚动位置 ${brightness.name}', (tester) async {
      tester.view.devicePixelRatio = 3;
      tester.view.physicalSize = const Size(1200, 2580);
      addTearDown(tester.view.reset);
      final scroll = ScrollController();
      const first = ValueKey('first');
      addTearDown(scroll.dispose);
      final theme = FluxThemeData.standard(brightness: brightness);
      final supported = ui.ImageFilter.isShaderFilterSupported;
      BarRegionLayer? region() {
        final layers = tester.layers.whereType<BarRegionLayer>();
        return layers.isEmpty ? null : layers.single;
      }

      var actions = 0;
      var taps = 0;
      final firstRow = ClipRect(
        key: first,
        clipBehavior: Clip.none,
        child: RepaintBoundary(
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => taps++,
            child: const Text('首项'),
          ),
        ),
      );

      Future<void> show({FluxBarBackground? mode, bool enabled = true}) =>
          tester.pumpWidget(
            Directionality(
              textDirection: TextDirection.ltr,
              child: MediaQuery(
                data: MediaQueryData.fromView(
                  tester.view,
                ).copyWith(padding: const EdgeInsets.only(top: 28)),
                child: BlurSettingsScope(
                  settings: BlurSettings(enabled: enabled),
                  child: FluxTheme(
                    data: theme,
                    child: FluxScaffold(
                      appBar: FluxPageBar(
                        title: const Text('标题'),
                        backgroundMode: mode,
                        actions: [
                          FluxIconButton(
                            icon: const Text('+'),
                            onPressed: () => actions++,
                          ),
                        ],
                      ),
                      scrollBody: (top) => ListView.builder(
                        controller: scroll,
                        padding: EdgeInsets.only(top: top),
                        itemExtent: 64,
                        itemCount: 36,
                        itemBuilder: (_, i) =>
                            i == 0 ? firstRow : Text('第 $i 项'),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          );

      await show();
      final filter = find.byType(BackdropFilter);
      expect(filter, findsNothing);
      expect(region()?.sampled ?? false, isFalse);
      final position = scroll.position;
      scroll.jumpTo(40);
      await tester.pump();
      expect(filter, findsOneWidget);
      expect(region()?.sampled ?? false, supported);
      await tester.pumpAndSettle();
      final layer = region();
      expect(layer?.sampled ?? false, supported);

      // 直接更新裁剪只触发绘制，不让 LayoutBuilder 重新布局。首项仅覆盖部分取样区。
      final row = tester.renderObject<RenderClipRect>(find.byKey(first));
      for (final clip in [
        Clip.hardEdge,
        Clip.antiAliasWithSaveLayer,
        Clip.none,
      ]) {
        row.clipBehavior = clip;
        await tester.pump();
        expect(region(), same(layer));
        expect(
          layer?.sampled ?? false,
          supported && clip != Clip.antiAliasWithSaveLayer,
        );
        expect(filter, findsOneWidget);
      }
      await tester.tap(find.byType(FluxIconButton));
      final edge = tester.getBottomLeft(find.byType(FluxPageBar)).dy;
      await tester.tapAt(Offset(20, edge - 4));
      expect(taps, 0);
      await tester.tapAt(Offset(20, edge + 4));
      await tester.pumpAndSettle();
      expect(actions, 1);
      expect(taps, 1);

      for (final (mode, enabled) in [
        (FluxBarBackground.solid, true),
        (FluxBarBackground.blur, false),
      ]) {
        await show(mode: mode, enabled: enabled);
        expect(filter, findsNothing);
        expect(region(), isNull);
        expect(scroll.position, same(position));
        expect(scroll.offset, 40);
      }
      await show(mode: FluxBarBackground.blur);
      expect(filter, findsOneWidget);
      expect(region()?.sampled ?? false, supported);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }
}
