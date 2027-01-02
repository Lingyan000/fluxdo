import 'package:common_ui/common_ui.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flux_ui/flux_ui.dart';
import 'package:fluxdo/l10n/app_localizations.dart';

import '../../tool/flux_ui_gallery/gallery.dart';

Finder _action(String label) => find.descendant(
  of: find.byType(FluxPageBar),
  matching: find.byWidgetPredicate(
    (w) => w is FluxIconButton && w.label == label,
  ),
);

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Widget _sample({bool enabled = true, bool loading = false}) =>
    TranslationProvider(
      child: AppWindow(
        theme: FluxThemeData.standard(platform: TargetPlatform.android),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context).copyWith(
            textScaler: TextScaler.linear(1.4),
            padding: const EdgeInsets.only(top: 26, bottom: 18),
            viewPadding: const EdgeInsets.only(top: 26, bottom: 18),
          ),
          child: child!,
        ),
        home: GallerySelection(enabled: enabled, loading: loading),
      ),
    );

void main() {
  testWidgets('从组件目录进入多选，置顶、取消、全选、移除和恢复只修改预览', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(1320, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(TranslationProvider(child: const FluxGallery()));
    await tester.pumpAndSettle();
    await _tap(tester, find.text(t.common_multiSelect).first);
    await _tap(tester, find.text(t.gallery_phone));
    expect(find.byType(GallerySelection), findsOneWidget);
    final rows = find.byType(FluxCheckboxRow);
    final count = rows.evaluate().length;
    final toolbar = find.byType(FluxFloatingToolbar);
    Finder row(String name) =>
        find.descendant(of: rows, matching: find.text(name));
    expect(find.text(t.forumPrefs_selectedCount(2)), findsOneWidget);
    expect(tester.widget<FluxFloatingToolbar>(toolbar).blurred, isTrue);
    await _tap(tester, find.text(t.bookmarks_pin));
    expect(tester.getSize(toolbar), Size.zero);
    expect(
      tester.getTopLeft(row(t.gallery_excerpt)).dy,
      lessThan(tester.getTopLeft(row(t.gallery_comparison)).dy),
    );
    await _tap(tester, row(t.gallery_excerpt));
    expect(find.text(t.bookmarks_unpin), findsOneWidget);
    await _tap(tester, _action(t.common_cancel));
    expect(tester.getSize(toolbar), Size.zero);
    await _tap(tester, _action(t.webview_selectAll));
    expect(find.text(t.forumPrefs_selectedCount(count)), findsOneWidget);
    await _tap(tester, _action(t.webview_deselectAll));
    expect(tester.getSize(toolbar), Size.zero);
    await _tap(tester, _action(t.webview_selectAll));
    await _tap(tester, find.text(t.common_remove));
    expect(rows, findsNothing);
    expect(find.byType(FluxEmptyState), findsOneWidget);
    await _tap(tester, find.text(t.common_restore));
    expect(rows, findsNWidgets(count));
    await _tap(tester, find.text(t.gallery_excerpt).first);
    expect(find.byType(GalleryExcerpt), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('滚动切换顶栏材质不跳动，首尾勾选行避让实测顶栏和图文工具栏', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(336, 580);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(_sample());
    await tester.pumpAndSettle();
    final header = find.byType(FluxPageBar);
    final list = find.byType(ListView);
    final bar = find.byType(FluxFloatingToolbar);
    final rows = find.byType(FluxCheckboxRow);
    final surface = find.descendant(
      of: header,
      matching: find.byType(FluxBarSurface),
    );
    FluxBarBackground? mode() => tester.widget<FluxBarSurface>(surface).mode;
    expect(tester.widget<FluxPageBar>(header).backgroundMode, isNull);
    expect(tester.getTopLeft(rows.first).dy, tester.getBottomLeft(header).dy);
    await tester.drag(list, const Offset(0, -156));
    await tester.pumpAndSettle();
    expect(mode(), FluxBarBackground.gradient);
    final position = tester.getTopLeft(rows.first);
    await _tap(tester, _action(t.appearance_bgBlur));
    expect(mode(), FluxBarBackground.blur);
    expect(tester.getTopLeft(rows.first), position);
    await _tap(tester, _action(t.appearance_bgBlur));
    expect(mode(), FluxBarBackground.gradient);
    await tester.drag(list, const Offset(0, -2600));
    await tester.pumpAndSettle();
    expect(
      tester.getBottomLeft(rows.last).dy,
      lessThanOrEqualTo(tester.getTopLeft(bar).dy),
    );
    await _tap(tester, rows.last);
    expect(find.text(t.forumPrefs_selectedCount(3)), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('禁用和加载阶段无法修改示例，恢复后仍有原先的两项', (tester) async {
    await tester.pumpWidget(_sample(enabled: false));
    await tester.pumpAndSettle();
    await _tap(tester, find.byType(FluxCheckboxRow).first);
    await _tap(tester, find.text(t.common_remove));
    expect(find.text(t.forumPrefs_selectedCount(2)), findsOneWidget);
    await tester.pumpWidget(_sample(loading: true));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(FluxSpinner), findsOneWidget);
    expect(find.byType(FluxCheckboxRow), findsNothing);
    expect(tester.getSize(find.byType(FluxFloatingToolbar)), Size.zero);
    await tester.pumpWidget(_sample());
    await tester.pumpAndSettle();
    expect(find.text(t.forumPrefs_selectedCount(2)), findsOneWidget);
  });
}
