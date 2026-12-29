import 'dart:ui' show GestureSettings;

import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/s.dart';
import 'package:fluxdo/pages/table_viewer_page.dart';
import 'package:fluxdo/providers/theme_provider.dart';
import 'package:fluxdo/theme/app_theme.dart';
import 'package:fluxdo/theme/theme_resolver.dart';
import 'package:fluxdo_render/fluxdo_render.dart';

FluxThemeData _theme() {
  const state = ThemeState(mode: FluxThemeMode.light, seedColor: FluxSwatches.blue);
  final resolved = ThemeResolver.resolve(
    spec: state.themeSpec,
    mode: state.mode,
    black: false,
    seed: state.seedColor,
    variant: state.schemeVariant,
  );
  return buildAppTheme(
    resolved.light,
    resolved.lightColors,
    state.effectiveShapes,
    state,
    fullscreenSwipeBack: false,
    pageBackground: false,
  );
}

void main() {
  for (final fullscreen in [false, true]) {
    testWidgets('${fullscreen ? "全屏" : "分段正文"}表格让出斜滑，明确横滑可以反向拖回', (
      tester,
    ) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(390, 680);
      tester.view.gestureSettings = const GestureSettings(physicalTouchSlop: 8);
      addTearDown(tester.view.reset);
      final table =
          ParagraphParser()
                  .parse(
                    '<table>${'<tr>${'<td><b>12345</b>67890</td>' * 9}</tr>' * 30}</table>',
                  )
                  .single
              as TableNode;
      var horizontalStarts = 0;
      await tester.pumpWidget(
        TranslationProvider(
          child: AppWindow(
            theme: _theme(),
            scrollBehavior: const DesktopScrollInteractionBehavior(),
            home: NotificationListener<ScrollStartNotification>(
              onNotification: (event) {
                if (event.metrics.axis == Axis.horizontal) horizontalStarts++;
                return false;
              },
              child: fullscreen
                  ? TableViewerPage(
                      node: table,
                      cellFactory: NodeFactory(compact: true),
                    )
                  : FluxScaffold(
                      body: SingleChildScrollView(
                        child: Column(
                          children: [
                            for (int i = 0; i < 10; i++)
                              FluxdoRender(
                                cookedHtml: '',
                                parsedNodes: [
                                  TableSliceNode(table, 3 * i, 3 * i + 3),
                                ],
                                selectionScopeId: 'table',
                                chunkIndex: i,
                                chunkCount: 10,
                              ),
                          ],
                        ),
                      ),
                    ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final positions = tester
          .stateList<ScrollableState>(find.byType(Scrollable))
          .map((s) => s.position)
          .where((p) => p.maxScrollExtent > 0);
      final vertical = positions.singleWhere((p) => p.axis == Axis.vertical);
      final rows = positions.where((p) => p.axis == Axis.horizontal).toList();
      expect(rows, hasLength(fullscreen ? 1 : 10));
      const point = Offset(285, 280);
      final diagonal = await tester.startGesture(point);
      await diagonal.moveBy(const Offset(-12, -5));
      await diagonal.moveBy(const Offset(-12, -5));
      await diagonal.moveBy(const Offset(0, -100));
      await tester.pump();
      expect(horizontalStarts, 0);
      expect(vertical.pixels, greaterThan(60));
      expect(rows.map((p) => p.pixels), everyElement(0));
      await diagonal.cancel();
      await tester.pumpAndSettle();

      final before = vertical.pixels;
      final drag = await tester.startGesture(point);
      await drag.moveBy(const Offset(-22, -4));
      await drag.moveBy(const Offset(-100, -10));
      await tester.pump();
      expect(horizontalStarts, 1);
      final offset = rows.first.pixels;
      expect(offset, greaterThan(70));
      expect(rows.map((p) => p.pixels), everyElement(offset));
      await drag.moveBy(const Offset(30, -10));
      await tester.pump();
      expect(
        rows.map((p) => p.pixels),
        everyElement(closeTo(offset - 30, 0.1)),
      );
      expect(vertical.pixels, before);
      await drag.cancel();
      await tester.pumpAndSettle();
    });
  }
}
